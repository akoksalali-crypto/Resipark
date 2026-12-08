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


def test_source(source: str, max_width: int = 480) -> dict:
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
        cap = cv2.VideoCapture(target, cv2.CAP_FFMPEG)
        cap.set(cv2.CAP_PROP_BUFFERSIZE, 1)
        for prop in ("CAP_PROP_OPEN_TIMEOUT_MSEC", "CAP_PROP_READ_TIMEOUT_MSEC"):
            if hasattr(cv2, prop):
                cap.set(getattr(cv2, prop), 5000)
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
) -> list[dict]:
    """Belirtilen NVR kanal aralığını paralel test edip canlı önizlemeleri döndürür."""
    if end_channel < start_channel:
        raise ValueError("Bitiş kanalı başlangıç kanalından küçük olamaz.")
    if end_channel - start_channel >= 16:
        raise ValueError("Tek seferde en fazla 16 kanal taranabilir.")

    channels = list(range(start_channel, end_channel + 1))

    def _probe_one(ch: int) -> dict:
        url = build_rtsp_url(brand, host, port, username, password, ch, stream)
        res = test_source(url, max_width=360)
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
