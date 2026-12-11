"""NVR kanal tarama, doğrudan PoE switch kamera keşfi (ONVIF + Port 554) ve RTSP test."""
from __future__ import annotations

import base64
import hashlib
import ipaddress
import logging
import os
import re
import socket
import time
import urllib.request
import uuid
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import quote, unquote, urlparse

from core.camera_worker import resolve_source

log = logging.getLogger("smartpark.discovery")

os.environ.setdefault(
    "OPENCV_FFMPEG_CAPTURE_OPTIONS",
    "rtsp_transport;tcp|stimeout;5000000|max_delay;500000",
)

try:
    import cv2  # type: ignore
except ImportError:  # pragma: no cover
    cv2 = None

BRAND_PRESETS = {
    "hikvision": {
        "label": "Hikvision / HiLook",
        "default_port": 554,
        "default_user": "admin",
        "supports_nvr": True,
    },
    "dahua": {
        "label": "Dahua",
        "default_port": 554,
        "default_user": "admin",
        "supports_nvr": True,
    },
    "uniview": {
        "label": "Uniview (UNV)",
        "default_port": 554,
        "default_user": "admin",
        "supports_nvr": True,
    },
    "xmeye": {
        "label": "XMeye / NetSurveillance",
        "default_port": 554,
        "default_user": "admin",
        "supports_nvr": True,
    },
    "tiandy": {
        "label": "Tiandy",
        "default_port": 554,
        "default_user": "admin",
        "supports_nvr": True,
    },
    "generic": {
        "label": "Genel ONVIF / RTSP",
        "default_port": 554,
        "default_user": "admin",
        "supports_nvr": False,
    },
}


def mask_rtsp_url(url: str) -> str:
    masked = re.sub(r"(rtsp://[^:/@]+:)[^@]+(@)", r"\1***\2", url or "", flags=re.IGNORECASE)
    return re.sub(r"(password=)[^&\s]+", r"\1***", masked, flags=re.IGNORECASE)


def build_rtsp_url(
    brand: str,
    host: str,
    port: int = 554,
    username: str = "admin",
    password: str = "",
    channel: int = 1,
    stream: str = "main",
) -> str:
    """Marka, IP ve kanal/alt akış bilgisine göre URL-encoded RTSP adresi üretir."""
    b = (brand or "hikvision").strip().lower()
    if b not in BRAND_PRESETS:
        b = "generic"
    clean_host = (host or "").strip()
    if not clean_host:
        raise ValueError("IP adresi veya sunucu adı boş olamaz.")
    p = int(port or 554)
    ch = max(1, int(channel or 1))
    is_sub = (stream or "main").strip().lower() == "sub"

    u = quote((username or "").strip(), safe="")
    pw = quote(password or "", safe="")
    if u and pw:
        auth = f"{u}:{pw}@"
    elif u:
        auth = f"{u}@"
    else:
        auth = ""

    if b == "hikvision":
        stream_id = f"{ch}02" if is_sub else f"{ch}01"
        return f"rtsp://{auth}{clean_host}:{p}/Streaming/Channels/{stream_id}"
    if b == "dahua":
        subtype = 1 if is_sub else 0
        return f"rtsp://{auth}{clean_host}:{p}/cam/realmonitor?channel={ch}&subtype={subtype}"
    if b == "uniview":
        s_idx = 1 if is_sub else 0
        return f"rtsp://{auth}{clean_host}:{p}/unicast/c{ch}/s{s_idx}/live"
    if b == "xmeye":
        s_idx = 1 if is_sub else 0
        return f"rtsp://{auth}{clean_host}:{p}/user={u}&password={pw}&channel={ch}&stream={s_idx}.sdp"
    if b == "tiandy":
        s_idx = 2 if is_sub else 1
        return f"rtsp://{auth}{clean_host}:{p}/{ch}/{s_idx}"

    # generic
    if ch == 1:
        suffix = "stream2" if is_sub else "stream1"
    else:
        suffix = f"stream{ch}"
    return f"rtsp://{auth}{clean_host}:{p}/{suffix}"


def _local_lan_ip() -> str:
    ip = ""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("8.8.8.8", 80))
            ip = s.getsockname()[0]
    except OSError:
        try:
            ip = socket.gethostbyname(socket.gethostname())
        except OSError:
            ip = ""
    return ip if ip and not ip.startswith("127.") else ""


def detect_local_subnet() -> str:
    """Aktif ağ arayüzünün /24 alt ağını döndürür (örn. 192.168.1.0/24)."""
    ip = _local_lan_ip()
    if ip:
        net = ipaddress.ip_network(f"{ip}/24", strict=False)
        return str(net)
    return "192.168.1.0/24"


# ---------------------------------------------------------------------- ONVIF
_WS_DISCOVERY_TEMPLATE = """<?xml version="1.0" encoding="UTF-8"?>
<e:Envelope xmlns:e="http://www.w3.org/2003/05/soap-envelope"
            xmlns:w="http://schemas.xmlsoap.org/ws/2004/08/addressing"
            xmlns:d="http://schemas.xmlsoap.org/ws/2005/04/discovery"
            xmlns:dn="http://www.onvif.org/ver10/network/wsdl"
            xmlns:tds="http://www.onvif.org/ver10/device/wsdl">
  <e:Header>
    <w:MessageID>uuid:{msg_id}</w:MessageID>
    <w:To e:mustUnderstand="true">urn:schemas-xmlsoap-org:ws:2005:04:discovery</w:To>
    <w:Action a:mustUnderstand="true" xmlns:a="http://schemas.xmlsoap.org/ws/2004/08/addressing">http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</w:Action>
  </e:Header>
  <e:Body>
    <d:Probe>
      <d:Types>{probe_type}</d:Types>
    </d:Probe>
  </e:Body>
</e:Envelope>"""


def _infer_brand(text: str, open_ports: list[int] | None = None) -> str:
    low = (text or "").lower()
    if any(k in low for k in ("hikvision", "hilook", "ds-")):
        return "hikvision"
    if any(k in low for k in ("dahua", "dh-", "nvr4", "ipc-hd")):
        return "dahua"
    if any(k in low for k in ("uniview", "unv")):
        return "uniview"
    if any(k in low for k in ("xmeye", "netsurveillance", "xiongmai", "h264dvr")):
        return "xmeye"
    if "tiandy" in low:
        return "tiandy"
    ports = set(open_ports or [])
    if 8000 in ports:
        return "hikvision"
    if 37777 in ports:
        return "dahua"
    if 34567 in ports:
        return "xmeye"
    return "generic"


def _parse_onvif_probe_match(xml_text: str, sender_ip: str) -> dict | None:
    try:
        root = ET.fromstring(xml_text)
    except ET.ParseError:
        return None

    has_probe_match = any(elem.tag.rsplit("}", 1)[-1].lower() == "probematch" for elem in root.iter())
    if not has_probe_match:
        return None

    xaddrs_text = ""
    scopes_text = ""
    types_text = ""
    for elem in root.iter():
        tag = elem.tag.rsplit("}", 1)[-1].lower()
        txt = (elem.text or "").strip()
        if not txt:
            continue
        if tag == "xaddrs":
            xaddrs_text = f"{xaddrs_text} {txt}".strip()
        elif tag == "scopes":
            scopes_text = f"{scopes_text} {txt}".strip()
        elif tag == "types":
            types_text = f"{types_text} {txt}".strip()

    xaddrs = xaddrs_text.split()
    ip = sender_ip
    for addr in xaddrs:
        parsed = urlparse(addr)
        if parsed.hostname:
            ip = parsed.hostname
            break

    if not ip or ip.startswith("127.") or ip == "::1":
        return None

    decoded_scopes = unquote(scopes_text)
    combined = f"{decoded_scopes} {types_text} {xaddrs_text}".lower()

    name = ""
    for scope in scopes_text.split():
        dec = unquote(scope)
        low = dec.lower()
        if "/name/" in low:
            name = dec.split("/name/", 1)[-1].split("/")[0]
            break
        if "/hardware/" in low and not name:
            name = dec.split("/hardware/", 1)[-1].split("/")[0]

    if any(k in combined for k in ("nvr", "dvr", "xvr", "recorder", "storage", "ds-7", "ds-8", "ds-9")):
        device_type = "NVR"
    elif any(k in combined for k in ("networkvideotransmitter", "ipc", "camera", "video")):
        device_type = "CAMERA"
    else:
        device_type = "RTSP_DEVICE"

    brand_hint = _infer_brand(f"{name} {combined}")
    return {
        "ip": ip,
        "device_type": device_type,
        "brand_hint": brand_hint,
        "brand_label": BRAND_PRESETS.get(brand_hint, BRAND_PRESETS["generic"])["label"],
        "name": name or f"ONVIF Cihaz ({ip})",
        "xaddrs": xaddrs,
        "open_ports": [554],
        "discovery": "ONVIF",
    }


def discover_onvif(timeout: float = 2.2) -> list[dict]:
    """239.255.255.250:3702 üzerinden ONVIF WS-Discovery taraması yapar."""
    found: dict[str, dict] = {}
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    try:
        lan_ip = _local_lan_ip()
        if lan_ip:
            try:
                sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(lan_ip))
            except OSError:
                pass
        sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 2)
        sock.settimeout(0.35)
        for ptype in ("dn:NetworkVideoTransmitter", "tds:Device"):
            payload = _WS_DISCOVERY_TEMPLATE.format(msg_id=uuid.uuid4(), probe_type=ptype).encode("utf-8")
            try:
                sock.sendto(payload, ("239.255.255.250", 3702))
            except OSError:
                break
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                data, addr = sock.recvfrom(65535)
            except socket.timeout:
                continue
            except OSError:
                break
            parsed = _parse_onvif_probe_match(data.decode("utf-8", errors="ignore"), addr[0])
            if parsed:
                found[parsed["ip"]] = parsed
    finally:
        sock.close()
    return list(found.values())


# ----------------------------------------------------------- Direct Switch 554
def _tcp_open(ip: str, port: int, timeout: float) -> bool:
    try:
        with socket.create_connection((ip, port), timeout=timeout):
            return True
    except OSError:
        return False


def _rtsp_server_banner(ip: str, port: int = 554, timeout: float = 0.8) -> str:
    try:
        with socket.create_connection((ip, port), timeout=timeout) as s:
            s.settimeout(timeout)
            s.sendall(f"OPTIONS rtsp://{ip}:{port}/ RTSP/1.0\r\nCSeq: 1\r\n\r\n".encode("ascii"))
            raw = s.recv(512).decode("latin1", errors="ignore")
        for line in raw.splitlines():
            if line.lower().startswith("server:"):
                return line.split(":", 1)[1].strip()
    except OSError:
        pass
    return ""


def _probe_host(ip: str, timeout: float) -> dict | None:
    if not _tcp_open(ip, 554, timeout):
        return None
    open_ports = [554]
    for extra in (80, 8000, 37777, 34567):
        if _tcp_open(ip, extra, 0.2):
            open_ports.append(extra)
    banner = _rtsp_server_banner(ip)
    brand_hint = _infer_brand(banner, open_ports)
    low_banner = banner.lower()
    is_nvr = (
        any(k in low_banner for k in ("h264dvr", "dvr", "nvr", "xvr"))
        or 34567 in open_ports
    )
    return {
        "ip": ip,
        "device_type": "NVR" if is_nvr else "RTSP_DEVICE",
        "brand_hint": brand_hint,
        "brand_label": BRAND_PRESETS.get(brand_hint, BRAND_PRESETS["generic"])["label"],
        "name": f"{banner} ({ip})" if banner else f"RTSP Cihaz ({ip})",
        "xaddrs": [],
        "open_ports": open_ports,
        "discovery": "PORT_SCAN",
    }


def scan_rtsp_subnet(subnet_cidr: str, timeout: float = 0.35) -> list[dict]:
    """Doğrudan PoE switch alt ağında TCP 554 açık cihazları tarar (en fazla /24)."""
    net = ipaddress.ip_network(subnet_cidr.strip(), strict=False)
    if net.version != 4 or net.prefixlen < 24:
        raise ValueError("Alt ağ en az /24 boyutunda IPv4 olmalıdır (örn: 192.168.1.0/24).")
    hosts = [str(ip) for ip in net.hosts()]
    devices: list[dict] = []
    with ThreadPoolExecutor(max_workers=64) as pool:
        for res in pool.map(lambda ip: _probe_host(ip, timeout), hosts):
            if res is not None:
                devices.append(res)
    return devices


def discover_network_devices(mode: str = "ALL", subnet: str | None = None) -> dict:
    m = (mode or "ALL").strip().upper()
    if m not in ("ALL", "ONVIF", "SUBNET"):
        raise ValueError("Keşif modu ALL, ONVIF veya SUBNET olmalıdır.")
    target_subnet = (subnet or "").strip() or detect_local_subnet()
    merged: dict[str, dict] = {}

    if m in ("ALL", "ONVIF"):
        for d in discover_onvif():
            merged[d["ip"]] = d

    if m in ("ALL", "SUBNET"):
        for d in scan_rtsp_subnet(target_subnet):
            existing = merged.get(d["ip"])
            if existing is None:
                merged[d["ip"]] = d
            else:
                ports = sorted(set(existing.get("open_ports", [])) | set(d.get("open_ports", [])))
                existing["open_ports"] = ports
                existing["discovery"] = "ONVIF + PORT_SCAN"
                if existing.get("brand_hint") == "generic" and d.get("brand_hint") != "generic":
                    existing["brand_hint"] = d["brand_hint"]
                    existing["brand_label"] = d["brand_label"]

    devices = sorted(merged.values(), key=lambda x: ipaddress.ip_address(x["ip"]))
    return {"local_subnet": target_subnet, "mode": m, "devices": devices}


# ------------------------------------------------------------------ RTSP Test
def _encode_frame(frame, max_width: int) -> tuple[int, int, str]:
    h, w = frame.shape[:2]
    out = frame
    if w > max_width:
        out = cv2.resize(frame, (max_width, max(1, int(h * max_width / w))))
    ok, buf = cv2.imencode(".jpg", out, [int(cv2.IMWRITE_JPEG_QUALITY), 80])
    b64 = base64.b64encode(buf.tobytes()).decode("ascii") if ok else ""
    return w, h, b64


def _open_rtsp_with_timeout(url: str, timeout_ms: int = 4000):
    params: list[int] = []
    for prop in ("CAP_PROP_OPEN_TIMEOUT_MSEC", "CAP_PROP_READ_TIMEOUT_MSEC"):
        if hasattr(cv2, prop):
            params.extend([int(getattr(cv2, prop)), int(timeout_ms)])
    try:
        cap = cv2.VideoCapture(url, cv2.CAP_FFMPEG, params) if params else cv2.VideoCapture(url, cv2.CAP_FFMPEG)
    except Exception:  # noqa: BLE001
        cap = cv2.VideoCapture(url, cv2.CAP_FFMPEG)
    try:
        cap.set(cv2.CAP_PROP_BUFFERSIZE, 1)
        for prop in ("CAP_PROP_OPEN_TIMEOUT_MSEC", "CAP_PROP_READ_TIMEOUT_MSEC"):
            if hasattr(cv2, prop):
                cap.set(getattr(cv2, prop), int(timeout_ms))
    except Exception:  # noqa: BLE001
        pass
    return cap


def test_source(source: str, max_width: int = 480, timeout_ms: int = 4000) -> dict:
    """RTSP/HTTP/webcam/video/MOCK_VIDEO kaynağından tek kare yakalayıp durumu döndürür."""
    if cv2 is None:
        return {"ok": False, "error": "OpenCV (cv2) kurulu değil."}
    src = (source or "").strip()
    kind, target = resolve_source("ENTRY", src)
    if kind == "disabled":
        return {"ok": False, "error": "Kamera kaynağı boş veya devre dışı."}
    if kind == "missing":
        return {"ok": False, "error": f"Dosya veya klasör bulunamadı: {target}"}

    t0 = time.monotonic()
    if kind == "folder":
        folder = Path(target)
        files = sorted(p for p in folder.iterdir() if p.is_file()) if folder.exists() else []
        if not files:
            return {"ok": False, "error": f"MOCK klasörü boş: {folder}"}
        frame = cv2.imread(str(files[0]))
        if frame is None:
            cap = cv2.VideoCapture(str(files[0]))
            ok, frame = cap.read()
            cap.release()
            if not ok or frame is None:
                return {"ok": False, "error": f"MOCK medyası okunamadı: {files[0].name}"}
        w, h, b64 = _encode_frame(frame, max_width)
        return {"ok": True, "width": w, "height": h, "latency_ms": int((time.monotonic() - t0) * 1000),
                "snapshot_base64": b64, "error": ""}

    if kind == "image":
        frame = cv2.imread(str(target))
        if frame is None:
            return {"ok": False, "error": "Görsel dosyası açılamadı."}
        w, h, b64 = _encode_frame(frame, max_width)
        return {"ok": True, "width": w, "height": h, "latency_ms": int((time.monotonic() - t0) * 1000),
                "snapshot_base64": b64, "error": ""}

    if isinstance(target, int):
        cap = cv2.VideoCapture(target, cv2.CAP_DSHOW)
    elif isinstance(target, str) and target.lower().startswith("rtsp"):
        cap = _open_rtsp_with_timeout(target, timeout_ms=timeout_ms)
    else:
        cap = cv2.VideoCapture(str(target))

    try:
        if not cap.isOpened():
            return {"ok": False, "latency_ms": int((time.monotonic() - t0) * 1000),
                    "error": f"Akış açılamadı ({mask_rtsp_url(src)}). IP, port, şifre veya NVR kanalını kontrol edin."}
        frame = None
        for _ in range(3):
            ok, candidate = cap.read()
            if ok and candidate is not None:
                frame = candidate
                break
        if frame is None:
            return {"ok": False, "latency_ms": int((time.monotonic() - t0) * 1000),
                    "error": "Bağlantı kuruldu ancak video karesi alınamadı."}
        w, h, b64 = _encode_frame(frame, max_width)
        return {
            "ok": True,
            "width": w,
            "height": h,
            "latency_ms": int((time.monotonic() - t0) * 1000),
            "snapshot_base64": b64,
            "error": "",
        }
    finally:
        cap.release()


def probe_nvr_channels(
    brand: str,
    host: str,
    port: int = 554,
    username: str = "admin",
    password: str = "",
    start_channel: int = 1,
    end_channel: int = 8,
    stream: str = "main",
    timeout_ms: int = 3500,
) -> list[dict]:
    """Belirtilen NVR kanal aralığını paralel test edip canlı önizlemeleri döndürür."""
    if end_channel < start_channel:
        raise ValueError("Bitiş kanalı başlangıç kanalından küçük olamaz.")
    if end_channel - start_channel >= 16:
        raise ValueError("Tek seferde en fazla 16 kanal taranabilir.")

    channels = list(range(start_channel, end_channel + 1))

    def _probe_one(ch: int) -> dict:
        url = build_rtsp_url(brand, host, port, username, password, ch, stream)
        res = test_source(url, max_width=360, timeout_ms=timeout_ms)
        return {"channel": ch, "rtsp_url": url, **res}

    with ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(_probe_one, channels))
    results.sort(key=lambda r: r["channel"])
    return results


def _wsse_header(username: str, password: str) -> str:
    if not username:
        return ""
    nonce = os.urandom(16)
    created = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    digest = hashlib.sha1(nonce + created.encode("utf-8") + (password or "").encode("utf-8")).digest()
    nonce_b64 = base64.b64encode(nonce).decode("ascii")
    digest_b64 = base64.b64encode(digest).decode("ascii")
    return (
        '<s:Header><wsse:Security xmlns:wsse="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd" '
        'xmlns:wsu="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-utility-1.0.xsd">'
        "<wsse:UsernameToken>"
        f"<wsse:Username>{username}</wsse:Username>"
        '<wsse:Password Type="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-username-token-profile-1.0#PasswordDigest">'
        f"{digest_b64}</wsse:Password>"
        f'<wsse:Nonce EncodingType="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0#Base64Binary">{nonce_b64}</wsse:Nonce>'
        f"<wsu:Created>{created}</wsu:Created>"
        "</wsse:UsernameToken></wsse:Security></s:Header>"
    )


def _soap_call(url: str, body: str, username: str = "", password: str = "", timeout: float = 3.0) -> str:
    attempts = [(username, password)] if username else [("", "")]
    if username and not password:
        attempts.append(("", ""))
    last_exc: Exception | None = None
    for u, pw in attempts:
        hdr = _wsse_header(u, pw) if u else ""
        env = f'<?xml version="1.0" encoding="UTF-8"?><s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope">{hdr}{body}</s:Envelope>'
        req = urllib.request.Request(
            url,
            data=env.encode("utf-8"),
            headers={"Content-Type": "application/soap+xml; charset=utf-8"},
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return resp.read().decode("utf-8", errors="ignore")
        except Exception as exc:
            last_exc = exc
    if last_exc:
        raise last_exc
    return ""


def resolve_onvif_stream_uris(
    xaddr: str,
    username: str = "",
    password: str = "",
    timeout: float = 3.0,
) -> list[dict]:
    """ONVIF Media servisinden kamera profil tokenlarını ve gerçek RTSP URI adreslerini çeker."""
    if not (xaddr or "").strip():
        return []
    try:
        caps_xml = _soap_call(
            xaddr.strip(),
            '<s:Body><GetCapabilities xmlns="http://www.onvif.org/ver10/device/wsdl"><Category>Media</Category></GetCapabilities></s:Body>',
            username,
            password,
            timeout=timeout,
        )
        croot = ET.fromstring(caps_xml)
        media_url = ""
        for el in croot.iter():
            if el.tag.endswith("XAddr") and el.text and el.text.strip():
                media_url = el.text.strip()
        if not media_url:
            media_url = xaddr.strip()

        prof_xml = _soap_call(
            media_url,
            '<s:Body><GetProfiles xmlns="http://www.onvif.org/ver10/media/wsdl"/></s:Body>',
            username,
            password,
            timeout=timeout,
        )
        proot = ET.fromstring(prof_xml)
        tokens: list[str] = []
        for el in proot.iter():
            if el.tag.endswith("Profiles") and el.attrib.get("token"):
                tok = el.attrib["token"]
                if tok not in tokens:
                    tokens.append(tok)

        out: list[dict] = []
        for idx, tok in enumerate(tokens[:2]):
            uri_xml = _soap_call(
                media_url,
                f'<s:Body><GetStreamUri xmlns="http://www.onvif.org/ver10/media/wsdl">'
                '<StreamSetup><Stream xmlns="http://www.onvif.org/ver10/schema">RTP-Unicast</Stream>'
                '<Transport xmlns="http://www.onvif.org/ver10/schema"><Protocol>RTSP</Protocol></Transport></StreamSetup>'
                f"<ProfileToken>{tok}</ProfileToken></GetStreamUri></s:Body>",
                username,
                password,
                timeout=timeout,
            )
            uroot = ET.fromstring(uri_xml)
            for el in uroot.iter():
                if el.tag.endswith("Uri") and el.text and el.text.strip():
                    raw_uri = el.text.strip()
                    if username and password and "@" not in raw_uri and raw_uri.lower().startswith("rtsp://"):
                        auth = f"{quote(username.strip(), safe='')}:{quote(password, safe='')}@"
                        raw_uri = "rtsp://" + auth + raw_uri[7:]
                    out.append(
                        {
                            "profile": tok,
                            "stream": "main" if idx == 0 else "sub",
                            "rtsp_url": raw_uri,
                        }
                    )
                    break
        return out
    except Exception as exc:
        log.debug("ONVIF GetStreamUri çözümlenemedi (%s): %s", xaddr, exc)
        return []


def probe_single_ip(ip: str, port: int = 554, timeout: float = 0.8) -> dict:
    """Tek bir IP adresinin RTSP erişilebilirliğini, açık portlarını ve marka ipucunu yoklar."""
    clean_ip = (ip or "").strip()
    if not clean_ip:
        return {"ok": False, "ip": "", "reachable": False, "error": "IP adresi boş olamaz."}
    p = int(port or 554)
    rtsp_open = _tcp_open(clean_ip, p, timeout)
    open_ports = [p] if rtsp_open else []
    for extra in (80, 8000, 8080, 8899, 37777, 34567):
        if extra != p and _tcp_open(clean_ip, extra, min(0.35, timeout)):
            open_ports.append(extra)
    if not open_ports:
        return {
            "ok": False,
            "ip": clean_ip,
            "port": p,
            "reachable": False,
            "brand_hint": "generic",
            "brand_label": BRAND_PRESETS["generic"]["label"],
            "device_type": "UNREACHABLE",
            "open_ports": [],
            "banner": "",
            "error": f"{clean_ip}:{p} adresine TCP bağlantısı kurulamadı.",
        }
    banner = _rtsp_server_banner(clean_ip, port=p, timeout=max(0.6, timeout)) if rtsp_open else ""
    brand_hint = _infer_brand(banner, open_ports)
    low_banner = banner.lower()
    is_nvr = any(k in low_banner for k in ("h264dvr", "dvr", "nvr", "xvr")) or 34567 in open_ports
    return {
        "ok": True,
        "ip": clean_ip,
        "port": p,
        "reachable": rtsp_open or bool(open_ports),
        "rtsp_open": rtsp_open,
        "brand_hint": brand_hint,
        "brand_label": BRAND_PRESETS.get(brand_hint, BRAND_PRESETS["generic"])["label"],
        "device_type": "NVR" if is_nvr else "RTSP_DEVICE",
        "open_ports": open_ports,
        "banner": banner,
        "error": "" if rtsp_open else f"Cihaz açık ancak RTSP portu ({p}) yanıt vermedi.",
    }


def _rtsp_check_auth(rtsp_url: str, timeout: float = 2.0) -> tuple[bool, int | None, str]:
    """RTSP DESCRIBE ile kimlik doğrulama durumunu (örn. 401 Yetkisiz) hızlıca kontrol eder."""
    try:
        parsed = urlparse(rtsp_url)
        host = parsed.hostname
        if not host:
            return False, None, "Geçersiz RTSP adresi"
        port = parsed.port or 554
        user = unquote(parsed.username or "")
        pw = unquote(parsed.password or "")
        path_q = parsed.path or "/"
        if parsed.query:
            path_q = f"{path_q}?{parsed.query}"
        clean_uri = f"rtsp://{host}:{port}{path_q}"

        def _send_describe(auth_header: str = "") -> tuple[int | None, str]:
            with socket.create_connection((host, port), timeout=timeout) as sock:
                sock.settimeout(timeout)
                req = (
                    f"DESCRIBE {clean_uri} RTSP/1.0\r\n"
                    "CSeq: 1\r\n"
                    "Accept: application/sdp\r\n"
                    f"{auth_header}"
                    "\r\n"
                )
                sock.sendall(req.encode("utf-8", errors="ignore"))
                raw = sock.recv(2048).decode("latin1", errors="ignore")
            lines = raw.splitlines()
            if not lines:
                return None, ""
            m = re.match(r"RTSP/\d\.\d\s+(\d{3})", lines[0])
            code = int(m.group(1)) if m else None
            return code, raw

        code, raw = _send_describe()
        if code == 401 and user:
            www_match = re.search(r"WWW-Authenticate:\s*(.+)", raw, re.IGNORECASE)
            www = www_match.group(1).strip() if www_match else ""
            if www.lower().startswith("digest"):
                realm_m = re.search(r'realm="([^"]*)"', www, re.IGNORECASE)
                nonce_m = re.search(r'nonce="([^"]*)"', www, re.IGNORECASE)
                if realm_m and nonce_m:
                    realm, nonce = realm_m.group(1), nonce_m.group(1)
                    ha1 = hashlib.md5(f"{user}:{realm}:{pw}".encode("utf-8")).hexdigest()
                    ha2 = hashlib.md5(f"DESCRIBE:{clean_uri}".encode("utf-8")).hexdigest()
                    resp = hashlib.md5(f"{ha1}:{nonce}:{ha2}".encode("utf-8")).hexdigest()
                    auth_h = (
                        f'Authorization: Digest username="{user}", realm="{realm}", '
                        f'nonce="{nonce}", uri="{clean_uri}", response="{resp}"\r\n'
                    )
                    code, raw = _send_describe(auth_h)
            else:
                tok = base64.b64encode(f"{user}:{pw}".encode("utf-8")).decode("ascii")
                code, raw = _send_describe(f"Authorization: Basic {tok}\r\n")

        if code == 401:
            return False, 401, "401 Yetkisiz: Kullanıcı adı veya şifre hatalı."
        return True, code, ""
    except OSError as exc:
        return True, None, str(exc)


def _with_rtsp_auth(host: str, port: int, path: str, username: str, password: str) -> str:
    u = quote((username or "").strip(), safe="")
    pw = quote(password or "", safe="")
    if u and pw:
        auth = f"{u}:{pw}@"
    elif u:
        auth = f"{u}@"
    else:
        auth = ""
    clean_path = path if path.startswith("/") else f"/{path}"
    return f"rtsp://{auth}{host}:{int(port or 554)}{clean_path}"


def auto_probe_camera_rtsp(
    host: str,
    port: int = 554,
    username: str = "admin",
    password: str = "",
    stream: str = "main",
    preferred_brand: str = "auto",
) -> dict:
    """ONVIF + marka şablonları + yaygın RTSP yollarını deneyerek çalışan ilk akışı bulur."""
    clean_host = (host or "").strip()
    if not clean_host:
        return {"ok": False, "auth_error": False, "error": "IP adresi boş olamaz."}

    p = int(port or 554)
    candidates: list[tuple[str, str]] = []
    seen_urls: set[str] = set()

    def _add(brand_name: str, url: str) -> None:
        if url and url not in seen_urls:
            seen_urls.add(url)
            candidates.append((brand_name, url))

    # 1. ONVIF cihaz servisleri
    for scheme_port in ("", ":8080", ":8899"):
        xaddr = f"http://{clean_host}{scheme_port}/onvif/device_service"
        try:
            uris = resolve_onvif_stream_uris(xaddr, username=username, password=password, timeout=1.6)
            for u in uris:
                if u.get("stream") == stream or len(uris) == 1:
                    _add("onvif", u["rtsp_url"])
        except Exception:
            pass

    # 2. Tercih edilen ve marka şablonları
    brand_order = list(BRAND_PRESETS.keys())
    pref = (preferred_brand or "auto").strip().lower()
    if pref in BRAND_PRESETS:
        brand_order = [pref] + [b for b in brand_order if b != pref]
    for b in brand_order:
        _add(b, build_rtsp_url(b, clean_host, p, username, password, channel=1, stream=stream))

    # 3. Yaygın bağımsız IP kamera RTSP yolları
    common_paths = (
        ["/12", "/11", "/live/ch1", "/live/ch0", "/h264Preview_01_sub", "/h264Preview_01_main"]
        if stream == "sub"
        else ["/11", "/12", "/live/ch0", "/live/ch1", "/h264Preview_01_main", "/h264Preview_01_sub", "/cam/realmonitor?channel=1&subtype=0"]
    )
    for cp in common_paths:
        _add("generic", _with_rtsp_auth(clean_host, p, cp, username, password))

    auth_401 = False
    last_err = "Çalışan RTSP akışı bulunamadı."
    for b_name, url in candidates:
        ok_auth, code, auth_msg = _rtsp_check_auth(url, timeout=1.8)
        if code == 401 and not ok_auth:
            auth_401 = True
            last_err = auth_msg
            continue
        res = test_source(url, max_width=360, timeout_ms=3200)
        if res.get("ok"):
            return {
                "ok": True,
                "brand": b_name,
                "rtsp_url": url,
                "masked_url": mask_rtsp_url(url),
                "auth_error": False,
                **res,
            }
        if res.get("error"):
            last_err = str(res["error"])

    return {
        "ok": False,
        "auth_error": auth_401,
        "error": "Kamera kullanıcı adı veya şifresi hatalı (401 Yetkisiz)." if auth_401 else last_err,
    }


def smart_connect_camera(
    host: str = "",
    port: int = 554,
    username: str = "admin",
    password: str = "",
    stream: str = "main",
    brand: str = "auto",
    start_channel: int = 1,
    end_channel: int = 8,
    raw_rtsp_url: str = "",
) -> dict:
    """Tek ekranlı akıllı kurulum: ham RTSP, tek IP kamera veya NVR kanallarını otomatik algılayıp test eder."""
    raw = (raw_rtsp_url or "").strip()
    if raw:
        ok_auth, code, auth_msg = _rtsp_check_auth(raw, timeout=2.0)
        if code == 401 and not ok_auth:
            return {
                "ok": False,
                "mode": "RAW_RTSP",
                "auth_error": True,
                "error": auth_msg,
                "channels": [],
                "active_count": 0,
                "total_probed": 1,
            }
        res = test_source(raw, max_width=360, timeout_ms=4000)
        ch_entry = {"channel": 1, "rtsp_url": raw, **res}
        return {
            "ok": bool(res.get("ok")),
            "mode": "RAW_RTSP",
            "brand": "generic",
            "brand_label": BRAND_PRESETS["generic"]["label"],
            "device_type": "RTSP_DEVICE",
            "auth_error": False,
            "error": res.get("error", ""),
            "channels": [ch_entry],
            "active_count": 1 if res.get("ok") else 0,
            "total_probed": 1,
        }

    clean_host = (host or "").strip()
    if not clean_host:
        return {"ok": False, "auth_error": False, "error": "IP adresi boş olamaz.", "channels": [], "active_count": 0, "total_probed": 0}

    p = int(port or 554)
    info = probe_single_ip(clean_host, port=p, timeout=0.9)
    if not info.get("reachable"):
        return {
            "ok": False,
            "mode": "UNREACHABLE",
            "ip": clean_host,
            "brand": "generic",
            "brand_label": BRAND_PRESETS["generic"]["label"],
            "device_type": "UNREACHABLE",
            "auth_error": False,
            "error": info.get("error", "Cihaza erişilemedi."),
            "channels": [],
            "active_count": 0,
            "total_probed": 0,
        }

    req_brand = (brand or "auto").strip().lower()
    detected_brand = info.get("brand_hint", "generic") if req_brand in ("", "auto") else req_brand
    if detected_brand not in BRAND_PRESETS:
        detected_brand = "generic"

    # Hızlı 401 kimlik doğrulama ön kontrolü
    sample_url = build_rtsp_url(
        detected_brand if detected_brand != "generic" else "hikvision",
        clean_host,
        p,
        username,
        password,
        channel=max(1, start_channel),
        stream=stream,
    )
    ok_auth, code, auth_msg = _rtsp_check_auth(sample_url, timeout=1.8)
    if code == 401 and not ok_auth:
        return {
            "ok": False,
            "mode": info.get("device_type", "RTSP_DEVICE"),
            "ip": clean_host,
            "brand": detected_brand,
            "brand_label": BRAND_PRESETS.get(detected_brand, BRAND_PRESETS["generic"])["label"],
            "device_type": info.get("device_type", "RTSP_DEVICE"),
            "auth_error": True,
            "error": "Cihaz kullanıcı adı veya şifresi hatalı (401 Yetkisiz).",
            "channels": [],
            "active_count": 0,
            "total_probed": 0,
        }

    is_nvr_hint = info.get("device_type") == "NVR"
    channels: list[dict] = []
    mode = "AUTO"

    # NVR veya açık marka/çoklu kanal istendiyse NVR kanallarını tara
    if is_nvr_hint or (req_brand not in ("", "auto") and BRAND_PRESETS.get(detected_brand, {}).get("supports_nvr")):
        mode = "NVR"
        channels = probe_nvr_channels(
            detected_brand,
            clean_host,
            port=p,
            username=username,
            password=password,
            start_channel=start_channel,
            end_channel=end_channel,
            stream=stream,
            timeout_ms=3000,
        )
        if any(c.get("ok") for c in channels):
            active = sum(1 for c in channels if c.get("ok"))
            return {
                "ok": True,
                "mode": mode,
                "ip": clean_host,
                "brand": detected_brand,
                "brand_label": BRAND_PRESETS.get(detected_brand, BRAND_PRESETS["generic"])["label"],
                "device_type": info.get("device_type", "NVR"),
                "auth_error": False,
                "error": "",
                "channels": channels,
                "active_count": active,
                "total_probed": len(channels),
            }

    # Tekil kamera / otomatik algılama (ONVIF + yaygın yollar)
    probe_res = auto_probe_camera_rtsp(
        clean_host,
        port=p,
        username=username,
        password=password,
        stream=stream,
        preferred_brand=detected_brand if detected_brand != "generic" else "auto",
    )
    if probe_res.get("ok"):
        found_brand = probe_res.get("brand", detected_brand)
        ch1 = {
            "channel": 1,
            "rtsp_url": probe_res["rtsp_url"],
            "ok": True,
            "width": probe_res.get("width", 0),
            "height": probe_res.get("height", 0),
            "latency_ms": probe_res.get("latency_ms", 0),
            "snapshot_base64": probe_res.get("snapshot_base64", ""),
            "error": "",
        }
        # Eğer marka NVR destekliyorsa ve end_channel > 1 ise diğer kanalları da hızlıca kontrol et
        extra_channels = [ch1]
        if end_channel > 1 and found_brand in BRAND_PRESETS and BRAND_PRESETS[found_brand].get("supports_nvr"):
            rest = probe_nvr_channels(
                found_brand,
                clean_host,
                port=p,
                username=username,
                password=password,
                start_channel=max(2, start_channel),
                end_channel=end_channel,
                stream=stream,
                timeout_ms=2800,
            )
            extra_channels.extend(rest)
        active = sum(1 for c in extra_channels if c.get("ok"))
        return {
            "ok": True,
            "mode": "NVR" if active > 1 else "CAMERA",
            "ip": clean_host,
            "brand": found_brand,
            "brand_label": BRAND_PRESETS.get(found_brand, BRAND_PRESETS["generic"])["label"],
            "device_type": "NVR" if active > 1 else info.get("device_type", "CAMERA"),
            "auth_error": False,
            "error": "",
            "channels": extra_channels,
            "active_count": active,
            "total_probed": len(extra_channels),
        }

    # Son çare: NVR kanallarını henüz taramadıysak Hikvision/Dahua şablonuyla tara
    if not channels and req_brand in ("", "auto"):
        fallback_brand = detected_brand if detected_brand != "generic" else "hikvision"
        channels = probe_nvr_channels(
            fallback_brand,
            clean_host,
            port=p,
            username=username,
            password=password,
            start_channel=start_channel,
            end_channel=end_channel,
            stream=stream,
            timeout_ms=2800,
        )
        active = sum(1 for c in channels if c.get("ok"))
        if active > 0:
            return {
                "ok": True,
                "mode": "NVR",
                "ip": clean_host,
                "brand": fallback_brand,
                "brand_label": BRAND_PRESETS.get(fallback_brand, BRAND_PRESETS["generic"])["label"],
                "device_type": "NVR",
                "auth_error": False,
                "error": "",
                "channels": channels,
                "active_count": active,
                "total_probed": len(channels),
            }

    return {
        "ok": False,
        "mode": mode,
        "ip": clean_host,
        "brand": detected_brand,
        "brand_label": BRAND_PRESETS.get(detected_brand, BRAND_PRESETS["generic"])["label"],
        "device_type": info.get("device_type", "RTSP_DEVICE"),
        "auth_error": bool(probe_res.get("auth_error")),
        "error": probe_res.get("error", "Cihazda canlı RTSP kanalı bulunamadı."),
        "channels": channels,
        "active_count": 0,
        "total_probed": len(channels),
    }
