"""Sunucu yaşam döngüsü, canlı log tamponu, .env yapılandırma editörü ve telemetri."""
from __future__ import annotations

import atexit
import base64
import ctypes
import ipaddress
import logging
import os
import re
import signal
import socket
import subprocess
import sys
import threading
import time
from collections import deque
from datetime import datetime
from pathlib import Path
from typing import Any, Callable

from sqlalchemy.engine import make_url

import config

log = logging.getLogger("smartpark.server")

SERVER_STARTED_AT = time.monotonic()
SERVER_STARTED_ISO = datetime.now().isoformat(timespec="seconds")

AUTOSTART_REG_PATH = r"Software\Microsoft\Windows\CurrentVersion\Run"
AUTOSTART_VALUE_NAME = "SmartParkLPRBackend"

ENV_EDITABLE_KEYS = (
    "API_HOST",
    "API_PORT",
    "DB_ENGINE",
    "OCR_ENGINE",
    "OCR_USE_GPU",
    "OCR_MIN_CONFIDENCE",
    "YOLO_CONFIDENCE",
    "PLATE_MIN_VOTES",
    "PROCESS_INTERVAL",
)


class ServerLogHandler(logging.Handler):
    """Son 800 sunucu logunu bellekte tutar ve non-access satırları canlı yayınlar."""

    def __init__(self, maxlen: int = 800) -> None:
        super().__init__(level=logging.INFO)
        self._lock = threading.Lock()
        self._seq = 0
        self._entries: deque[dict[str, Any]] = deque(maxlen=maxlen)
        self._broadcaster: Callable[[dict[str, Any]], None] | None = None
        self._local = threading.local()

    def set_broadcaster(self, fn: Callable[[dict[str, Any]], None] | None) -> None:
        self._broadcaster = fn

    def emit(self, record: logging.LogRecord) -> None:
        try:
            msg = record.getMessage()
            if record.exc_info and not msg.endswith("\n"):
                formatter = self.formatter or logging.Formatter()
                msg = f"{msg}\n{formatter.formatException(record.exc_info)}"
        except Exception:  # noqa: BLE001
            return

        logger_name = record.name or "smartpark"
        is_access = logger_name == "uvicorn.access"
        is_event = (
            logger_name in ("smartpark.parking", "smartpark.relay", "smartpark.camera", "smartpark.anpr")
            or any(tag in msg for tag in ("Plaka:", "Bariyer", "Röle", "ANPR", "ÇİFT KAMERA"))
        )
        ts = datetime.fromtimestamp(record.created).strftime("%H:%M:%S")
        with self._lock:
            self._seq += 1
            entry = {
                "seq": self._seq,
                "ts": ts,
                "level": record.levelname,
                "logger": logger_name,
                "message": msg,
                "is_access": is_access,
                "is_event": is_event,
            }
            self._entries.append(entry)

        if not is_access and self._broadcaster is not None and not getattr(self._local, "emitting", False):
            self._local.emitting = True
            try:
                self._broadcaster(entry)
            except Exception:  # noqa: BLE001
                pass
            finally:
                self._local.emitting = False

    def get_logs(
        self,
        limit: int = 300,
        hide_access: bool = True,
        level: str = "ALL",
        only_events: bool = False,
    ) -> list[dict[str, Any]]:
        lvl = (level or "ALL").upper()
        with self._lock:
            items = list(self._entries)
        out: list[dict[str, Any]] = []
        for item in items:
            if hide_access and item["is_access"]:
                continue
            if only_events and not item["is_event"]:
                continue
            if lvl == "WARNING" and item["level"] not in ("WARNING", "ERROR", "CRITICAL"):
                continue
            if lvl == "ERROR" and item["level"] not in ("ERROR", "CRITICAL"):
                continue
            out.append(item)
        if limit > 0 and len(out) > limit:
            return out[-limit:]
        return out


log_handler = ServerLogHandler(maxlen=800)
_uvicorn_server = None
_instance_mutex_handle: int = 0
_instance_mutex_lock = threading.Lock()


def _is_local_port_in_use(port: int) -> bool:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.settimeout(0.25)
            return s.connect_ex(("127.0.0.1", int(port))) == 0
    except OSError:
        return False


def acquire_single_instance_lock(port: int | None = None, wait_seconds: float = 0.0) -> bool:
    """Aynı port için yalnızca tek bir SmartPark backend örneğinin çalışmasını sağlar (Win32 Named Mutex)."""
    eff_port = int(port or config.API_PORT)
    deadline = time.monotonic() + max(0.0, float(wait_seconds))
    if not sys.platform.startswith("win"):
        while _is_local_port_in_use(eff_port):
            if time.monotonic() >= deadline:
                return False
            time.sleep(0.25)
        return True

    global _instance_mutex_handle
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.CreateMutexW.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_wchar_p]
    kernel32.CreateMutexW.restype = ctypes.c_void_p
    kernel32.CloseHandle.argtypes = [ctypes.c_void_p]
    kernel32.CloseHandle.restype = ctypes.c_int

    mutex_name = f"Local\\Resipark_Backend_Port{eff_port}"
    ERROR_ALREADY_EXISTS = 183

    while True:
        with _instance_mutex_lock:
            if _instance_mutex_handle:
                return True
            ctypes.set_last_error(0)
            handle = kernel32.CreateMutexW(None, 1, mutex_name)
            err = ctypes.get_last_error()
            if handle and err != ERROR_ALREADY_EXISTS:
                if wait_seconds > 0 and _is_local_port_in_use(eff_port) and time.monotonic() < deadline:
                    # Eski sürecin soketi bırakmasını bekle
                    kernel32.CloseHandle(handle)
                else:
                    _instance_mutex_handle = int(handle)
                    return True
            elif handle:
                kernel32.CloseHandle(handle)
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.25)


def release_single_instance_lock() -> None:
    """Tek-örnek Win32 mutex kilidini serbest bırakır."""
    global _instance_mutex_handle
    with _instance_mutex_lock:
        handle = _instance_mutex_handle
        _instance_mutex_handle = 0
    if handle and sys.platform.startswith("win"):
        try:
            ctypes.windll.kernel32.CloseHandle(ctypes.c_void_p(handle))
        except Exception:  # noqa: BLE001
            pass


atexit.register(release_single_instance_lock)


def bind_uvicorn_server(server: Any) -> None:
    global _uvicorn_server
    _uvicorn_server = server


def set_log_broadcaster(fn: Callable[[dict[str, Any]], None] | None) -> None:
    log_handler.set_broadcaster(fn)


def resolve_log_path() -> Path:
    return config.LOGS_DIR / "backend.log"


def resolve_env_path() -> Path:
    data_env = config.DATA_DIR / ".env"
    if config.IS_FROZEN or data_env.exists():
        return data_env
    return config.BASE_DIR / ".env"


def read_env_config() -> dict[str, str]:
    values: dict[str, str] = {
        "API_HOST": str(config.API_HOST),
        "API_PORT": str(config.API_PORT),
        "DB_ENGINE": str(config.DB_ENGINE),
        "OCR_ENGINE": str(config.OCR_ENGINE),
        "OCR_USE_GPU": "1" if config.OCR_USE_GPU else "0",
        "OCR_MIN_CONFIDENCE": f"{config.OCR_MIN_CONFIDENCE:.2f}",
        "YOLO_CONFIDENCE": f"{config.YOLO_CONFIDENCE:.2f}",
        "PLATE_MIN_VOTES": str(config.PLATE_MIN_VOTES),
        "PROCESS_INTERVAL": f"{config.PROCESS_INTERVAL:.2f}",
    }
    env_path = resolve_env_path()
    if env_path.is_file():
        for raw_line in env_path.read_text(encoding="utf-8", errors="ignore").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            key = k.strip()
            if key in ENV_EDITABLE_KEYS:
                values[key] = v.strip()
    return values


def _validate_env_updates(raw_updates: dict[str, Any]) -> dict[str, str]:
    clean: dict[str, str] = {}
    for k, v in raw_updates.items():
        if k not in ENV_EDITABLE_KEYS:
            continue
        val = str(v).strip()
        if k == "API_HOST":
            if not val or any(ch.isspace() for ch in val) or len(val) > 64:
                raise ValueError("Geçersiz API_HOST değeri (örn: 0.0.0.0 veya 127.0.0.1).")
            clean[k] = val
        elif k == "API_PORT":
            try:
                port = int(val)
            except ValueError as exc:
                raise ValueError(f"Geçersiz API_PORT değeri: {val}") from exc
            if not (1024 <= port <= 65535):
                raise ValueError("API_PORT 1024-65535 aralığında olmalıdır.")
            clean[k] = str(port)
        elif k == "DB_ENGINE":
            low = val.lower()
            if low not in ("sqlite", "mysql"):
                raise ValueError("DB_ENGINE yalnızca 'sqlite' veya 'mysql' olabilir.")
            clean[k] = low
        elif k == "OCR_ENGINE":
            low = val.lower()
            if low not in ("fast_plate_ocr", "easyocr", "paddle", "none"):
                raise ValueError("OCR_ENGINE yalnızca 'fast_plate_ocr', 'easyocr', 'paddle' veya 'none' olabilir.")
            clean[k] = low
        elif k == "OCR_USE_GPU":
            if val not in ("0", "1", "true", "false"):
                raise ValueError("OCR_USE_GPU 0 veya 1 olmalıdır.")
            clean[k] = "1" if val in ("1", "true") else "0"
        elif k in ("OCR_MIN_CONFIDENCE", "YOLO_CONFIDENCE"):
            try:
                f = float(val.replace(",", "."))
            except ValueError as exc:
                raise ValueError(f"{k} sayısal olmalıdır: {val}") from exc
            lo, hi = (0.10, 0.95) if k == "OCR_MIN_CONFIDENCE" else (0.05, 0.95)
            if not (lo <= f <= hi):
                raise ValueError(f"{k} {lo}-{hi} aralığında olmalıdır.")
            clean[k] = f"{f:.2f}"
        elif k == "PLATE_MIN_VOTES":
            try:
                n = int(val)
            except ValueError as exc:
                raise ValueError(f"PLATE_MIN_VOTES tam sayı olmalıdır: {val}") from exc
            if not (1 <= n <= 5):
                raise ValueError("PLATE_MIN_VOTES 1-5 aralığında olmalıdır.")
            clean[k] = str(n)
        elif k == "PROCESS_INTERVAL":
            try:
                f = float(val.replace(",", "."))
            except ValueError as exc:
                raise ValueError(f"PROCESS_INTERVAL sayısal olmalıdır: {val}") from exc
            if not (0.2 <= f <= 5.0):
                raise ValueError("PROCESS_INTERVAL 0.2-5.0 saniye aralığında olmalıdır.")
            clean[k] = f"{f:.2f}"
    return clean


def update_env_config(updates: dict[str, Any]) -> dict[str, str]:
    clean = _validate_env_updates(updates)
    if not clean:
        return read_env_config()

    env_path = resolve_env_path()
    env_path.parent.mkdir(parents=True, exist_ok=True)
    lines = (
        env_path.read_text(encoding="utf-8", errors="ignore").splitlines()
        if env_path.is_file()
        else ["# SmartPark LPR - Yerel Sunucu Ortam Ayarları"]
    )
    remaining = dict(clean)
    new_lines: list[str] = []
    key_re = re.compile(r"^([A-Za-z0-9_]+)\s*=")
    for line in lines:
        m = key_re.match(line.strip())
        if m and m.group(1) in remaining:
            k = m.group(1)
            new_lines.append(f"{k}={remaining.pop(k)}")
        else:
            new_lines.append(line)
    for k, v in remaining.items():
        new_lines.append(f"{k}={v}")

    env_path.write_text("\n".join(new_lines) + "\n", encoding="utf-8")
    return read_env_config()


def _is_usable_lan_ip(ip: str) -> bool:
    try:
        addr = ipaddress.IPv4Address(ip.strip())
    except ValueError:
        return False
    return not (addr.is_loopback or addr.is_link_local or addr.is_unspecified or addr.is_multicast)


def list_lan_ips() -> list[str]:
    """Bilgisayardaki tüm kullanılabilir yerel IPv4 adreslerini sırayla listeler."""
    found: list[str] = []

    def _add(ip: str) -> None:
        cleaned = (ip or "").strip()
        if cleaned and _is_usable_lan_ip(cleaned) and cleaned not in found:
            found.append(cleaned)

    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.settimeout(0.4)
            s.connect(("8.8.8.8", 80))
            _add(s.getsockname()[0])
    except OSError:
        pass

    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            if info and len(info) >= 5 and info[4]:
                _add(str(info[4][0]))
    except OSError:
        pass

    if not found and sys.platform.startswith("win"):
        try:
            flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
            res = subprocess.run(
                ["ipconfig"],
                capture_output=True,
                text=True,
                timeout=3,
                creationflags=flags,
            )
            for m in re.finditer(r"IPv4[^:\r\n]*:\s*([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)", res.stdout or ""):
                _add(m.group(1))
        except (OSError, subprocess.SubprocessError):
            pass

    return found


def _detect_lan_ip() -> str:
    ips = list_lan_ips()
    if ips:
        return ips[0]
    try:
        ip = socket.gethostbyname(socket.gethostname())
        if _is_usable_lan_ip(ip):
            return ip
    except OSError:
        pass
    return "127.0.0.1"


def get_network_summary(settings_store: Any = None) -> dict[str, Any]:
    """Aktif LAN IP listesini, tercih edilen adresi ve Web Modülü URL'lerini döner."""
    lan_ips = list_lan_ips()
    detected_ip = lan_ips[0] if lan_ips else _detect_lan_ip()
    raw_pref = ""
    if settings_store is not None:
        try:
            raw_pref = str(settings_store.get("lan_preferred_host", "") or "").strip()
        except Exception:  # noqa: BLE001
            raw_pref = ""

    preferred_stale = False
    effective_host = detected_ip
    if raw_pref:
        is_ipv4 = False
        try:
            ipaddress.IPv4Address(raw_pref)
            is_ipv4 = True
        except ValueError:
            is_ipv4 = False
        if is_ipv4:
            if not lan_ips or raw_pref in lan_ips:
                effective_host = raw_pref
            else:
                preferred_stale = True
                effective_host = detected_ip
        else:
            effective_host = raw_pref

    hostname = socket.gethostname() or "localhost"
    port = int(config.API_PORT)
    base_url = f"http://{effective_host}:{port}"
    return {
        "api_host": config.API_HOST,
        "api_port": port,
        "lan_listening": str(config.API_HOST).strip() in ("0.0.0.0", "::", "") or _is_usable_lan_ip(str(config.API_HOST)),
        "hostname": hostname,
        "lan_ips": lan_ips,
        "lan_ip": effective_host,
        "detected_lan_ip": detected_ip,
        "preferred_host": raw_pref,
        "preferred_stale": preferred_stale,
        "base_url": base_url,
        "hostname_url": f"http://{hostname}:{port}",
        "mdns_url": f"http://{hostname}.local:{port}",
        "module_urls": {
            "cashier": f"{base_url}/cashier",
            "display": f"{base_url}/display",
            "wash": f"{base_url}/wash",
            "tariffs": f"{base_url}/tariffs",
        },
    }


def _firewall_rule_name(port: int) -> str:
    return f"SmartPark LPR Backend (TCP {int(port)})"


def get_firewall_status(port: int | None = None) -> dict[str, Any]:
    target_port = int(port or config.API_PORT)
    rule_name = _firewall_rule_name(target_port)
    command = (
        f'netsh advfirewall firewall add rule name="{rule_name}" '
        f"dir=in action=allow protocol=TCP localport={target_port} profile=any"
    )
    if not sys.platform.startswith("win"):
        return {
            "supported": False,
            "rule_name": rule_name,
            "port": target_port,
            "configured": False,
            "enabled": False,
            "allows_public": False,
            "profiles": "",
            "command": command,
        }
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    try:
        res = subprocess.run(
            ["netsh", "advfirewall", "firewall", "show", "rule", f"name={rule_name}"],
            capture_output=True,
            text=True,
            timeout=4,
            creationflags=flags,
        )
        out = (res.stdout or "") + "\n" + (res.stderr or "")
        configured = res.returncode == 0 and rule_name.lower() in out.lower()
        low = out.lower()
        enabled = configured and bool(re.search(r"(enabled|etkin)\s*:\s*(yes|evet)", low))
        prof_match = re.search(r"(profiles|profiller|profil)\s*:\s*([^\r\n]+)", out, flags=re.IGNORECASE)
        profiles = prof_match.group(2).strip() if prof_match else ""
        allows_public = configured and any(tok in profiles.lower() for tok in ("public", "ortak", "any", "tümü", "all"))
        return {
            "supported": True,
            "rule_name": rule_name,
            "port": target_port,
            "configured": configured,
            "enabled": enabled,
            "allows_public": allows_public,
            "profiles": profiles,
            "command": command,
        }
    except (OSError, subprocess.SubprocessError) as exc:
        return {
            "supported": True,
            "rule_name": rule_name,
            "port": target_port,
            "configured": False,
            "enabled": False,
            "allows_public": False,
            "profiles": "",
            "error": str(exc),
            "command": command,
        }


def ensure_firewall_rule(port: int | None = None) -> dict[str, Any]:
    target_port = int(port or config.API_PORT)
    rule_name = _firewall_rule_name(target_port)
    add_cmd = (
        f'netsh advfirewall firewall add rule name="{rule_name}" '
        f"dir=in action=allow protocol=TCP localport={target_port} profile=any"
    )
    if not sys.platform.startswith("win"):
        return {"ok": False, "supported": False, "message": "Güvenlik duvarı kuralı yalnızca Windows üzerinde yönetilir."}
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    try:
        subprocess.run(
            ["netsh", "advfirewall", "firewall", "delete", "rule", f"name={rule_name}"],
            capture_output=True,
            text=True,
            timeout=4,
            creationflags=flags,
        )
        res = subprocess.run(
            [
                "netsh",
                "advfirewall",
                "firewall",
                "add",
                "rule",
                f"name={rule_name}",
                "dir=in",
                "action=allow",
                "protocol=TCP",
                f"localport={target_port}",
                "profile=any",
            ],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=flags,
        )
        out = ((res.stdout or "") + " " + (res.stderr or "")).strip()
        if res.returncode == 0:
            log.info("Windows Güvenlik Duvarı kuralı güncellendi: %s (TCP %d)", rule_name, target_port)
            return {
                "ok": True,
                "message": f"TCP {target_port} güvenlik duvarı izni tüm yerel ağ profilleri için açıldı.",
                "firewall": get_firewall_status(target_port),
            }
        requires_elev = any(
            k in out.lower()
            for k in ("elevation", "administrator", "yükseltme", "yönetici", "erişim engellendi", "access is denied")
        )
        return {
            "ok": False,
            "requires_elevation": requires_elev or res.returncode != 0,
            "message": "Kural eklemek için Yönetici (Administrator) yetkisi gerekiyor. Aşağıdaki komutu Yönetici PowerShell/CMD ile çalıştırabilir veya uygulamayı Yönetici olarak başlatabilirsiniz.",
            "detail": out,
            "command": add_cmd,
            "firewall": get_firewall_status(target_port),
        }
    except (OSError, subprocess.SubprocessError) as exc:
        return {
            "ok": False,
            "requires_elevation": True,
            "message": f"Güvenlik duvarı komutu çalıştırılamadı: {exc}",
            "command": add_cmd,
            "firewall": get_firewall_status(target_port),
        }


def _resolve_autostart_command() -> str:
    if config.IS_FROZEN:
        return f'"{sys.executable}"'
    py = Path(sys.executable)
    pyw = py.with_name("pythonw.exe")
    exe = pyw if pyw.is_file() else py
    return f'"{exe}" "{config.BASE_DIR / "main.py"}"'


def _read_reg_run_value(winreg_mod: Any, hive: Any) -> str | None:
    try:
        with winreg_mod.OpenKey(hive, AUTOSTART_REG_PATH, 0, winreg_mod.KEY_READ) as key:
            val, _ = winreg_mod.QueryValueEx(key, AUTOSTART_VALUE_NAME)
            text = str(val or "").strip()
            return text or None
    except FileNotFoundError:
        return None
    except OSError:
        return None


def get_windows_autostart() -> dict[str, Any]:
    """Windows açılışında backend otomatik başlatma (HKCU / HKLM Run) durumunu döner."""
    if not sys.platform.startswith("win"):
        return {
            "supported": False,
            "enabled": False,
            "scope": None,
            "hkcu_enabled": False,
            "hklm_enabled": False,
            "command": None,
        }
    import winreg

    hkcu_val = _read_reg_run_value(winreg, winreg.HKEY_CURRENT_USER)
    hklm_val = _read_reg_run_value(winreg, winreg.HKEY_LOCAL_MACHINE)
    if hkcu_val and hklm_val:
        scope = "HKCU+HKLM"
    elif hkcu_val:
        scope = "HKCU"
    elif hklm_val:
        scope = "HKLM"
    else:
        scope = None
    return {
        "supported": True,
        "enabled": bool(hkcu_val or hklm_val),
        "scope": scope,
        "hkcu_enabled": bool(hkcu_val),
        "hklm_enabled": bool(hklm_val),
        "command": hkcu_val or hklm_val or _resolve_autostart_command(),
    }


def set_windows_autostart(enabled: bool) -> dict[str, Any]:
    """Windows açılışında sunucuyu otomatik başlatma kaydını ekler veya kaldırır."""
    if not sys.platform.startswith("win"):
        raise ValueError("Windows otomatik başlatma yalnızca Windows üzerinde desteklenir.")
    import winreg

    if enabled:
        cmd = _resolve_autostart_command()
        with winreg.CreateKeyEx(
            winreg.HKEY_CURRENT_USER, AUTOSTART_REG_PATH, 0, winreg.KEY_SET_VALUE
        ) as key:
            winreg.SetValueEx(key, AUTOSTART_VALUE_NAME, 0, winreg.REG_SZ, cmd)
        log.info("Windows otomatik başlatma etkinleştirildi (HKCU): %s", cmd)
        return {"ok": True, "autostart": get_windows_autostart()}

    # Kapatma: HKCU varsa sil, HKLM varsa (kurulumdan gelen) onu da temizlemeye çalış
    for hive_name, hive in (
        ("HKCU", winreg.HKEY_CURRENT_USER),
        ("HKLM", winreg.HKEY_LOCAL_MACHINE),
    ):
        existing = _read_reg_run_value(winreg, hive)
        if existing is None:
            continue
        try:
            with winreg.OpenKey(hive, AUTOSTART_REG_PATH, 0, winreg.KEY_SET_VALUE) as key:
                winreg.DeleteValue(key, AUTOSTART_VALUE_NAME)
        except FileNotFoundError:
            continue
        except PermissionError:
            if hive_name == "HKLM":
                return {
                    "ok": False,
                    "requires_admin": True,
                    "message": "Kurulum (HKLM) başlangıç kaydını kaldırmak için uygulamayı Yönetici olarak çalıştırın.",
                    "autostart": get_windows_autostart(),
                }
            raise
    log.info("Windows otomatik başlatma devre dışı bırakıldı.")
    return {"ok": True, "autostart": get_windows_autostart()}


def get_server_info(ctx: Any, _settings: Any, ws_clients: int) -> dict[str, Any]:
    u = make_url(config.DATABASE_URL)
    db_path = None
    db_size_bytes = None
    if u.drivername.startswith("sqlite") and u.database and u.database != ":memory:":
        p = Path(u.database)
        db_path = str(p)
        if p.is_file():
            db_size_bytes = p.stat().st_size

    cams = ctx.cameras.status() if getattr(ctx, "cameras", None) else {}
    configured_cams = [c for c in cams.values() if c.get("source_type") != "disabled"]
    connected_cams = [c for c in configured_cams if c.get("connected") is True]

    net = get_network_summary(_settings)
    return {
        "pid": os.getpid(),
        "version": config.APP_VERSION,
        "started_at": SERVER_STARTED_ISO,
        "uptime_seconds": int(max(0.0, time.monotonic() - SERVER_STARTED_AT)),
        "is_frozen": config.IS_FROZEN,
        "api_host": config.API_HOST,
        "api_port": config.API_PORT,
        "lan_ip": net["lan_ip"],
        "lan_ips": net["lan_ips"],
        "hostname": net["hostname"],
        "network": net,
        "firewall": get_firewall_status(config.API_PORT),
        "db_engine": config.DB_ENGINE,
        "db_ok": bool(getattr(ctx, "db_ok", False)),
        "db_error": str(getattr(ctx, "db_error", "") or ""),
        "db_path": db_path,
        "db_size_bytes": db_size_bytes,
        "log_file": str(config.LOGS_DIR / "backend.log"),
        "env_file": str(resolve_env_path()),
        "ws_clients": ws_clients,
        "cameras_connected": len(connected_cams),
        "cameras_total": len(configured_cams),
        "anpr": ctx.anpr.info() if getattr(ctx, "anpr", None) else {},
        "env": read_env_config(),
        "autostart": get_windows_autostart(),
    }


def trigger_shutdown(delay: float = 0.25) -> None:
    def _stop() -> None:
        log.info("Sunucu kapatma isteği uygulanıyor...")
        try:
            from api.websocket import manager as ws_manager

            ws_manager.emit_close_all()
        except Exception:  # noqa: BLE001
            pass
        if _uvicorn_server is not None:
            _uvicorn_server.should_exit = True
        else:  # pragma: no cover
            os.kill(os.getpid(), signal.SIGINT)

    t = threading.Timer(delay, _stop)
    t.daemon = True
    t.start()


def _build_windows_restart_argv(
    target_exe: str, target_args: list[str], workdir: str, wait_seconds: int = 2
) -> list[str]:
    ps_exe = target_exe.replace("'", "''")
    ps_wd = workdir.replace("'", "''")
    arg_clause = ""
    if target_args:
        ps_args = ", ".join("'" + a.replace("'", "''") + "'" for a in target_args)
        arg_clause = f"-ArgumentList @({ps_args}) "
    script = (
        f"Start-Sleep -Seconds {max(1, int(wait_seconds))}; "
        f"Start-Process -FilePath '{ps_exe}' {arg_clause}"
        f"-WorkingDirectory '{ps_wd}' -WindowStyle Hidden"
    )
    encoded = base64.b64encode(script.encode("utf-16-le")).decode("ascii")
    return ["powershell.exe", "-NoProfile", "-WindowStyle", "Hidden", "-EncodedCommand", encoded]


def trigger_restart(delay: float = 0.35) -> None:
    """Port boşalmasını bekleyip yeni backend sürecini başlatır ve mevcut süreci kapatır."""
    if config.IS_FROZEN:
        target_exe = sys.executable
        target_args: list[str] = ["--wait-lock"]
        workdir = str(config.BUNDLE_DIR)
    else:
        py = Path(sys.executable)
        pyw = py.with_name("pythonw.exe")
        target_exe = str(pyw if pyw.is_file() else py)
        target_args = ["main.py", "--wait-lock"]
        workdir = str(config.BASE_DIR)

    def _spawn_and_exit() -> None:
        log.info("Sunucu yeniden başlatılıyor...")
        if sys.platform.startswith("win"):
            argv = _build_windows_restart_argv(target_exe, target_args, workdir, wait_seconds=1)
            flags = getattr(subprocess, "CREATE_NO_WINDOW", 0) | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
            subprocess.Popen(
                argv,
                cwd=workdir,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                creationflags=flags,
                close_fds=True,
            )
        else:  # pragma: no cover
            subprocess.Popen(
                ["sh", "-c", f'sleep 1 && exec "{target_exe}" ' + " ".join(f'"{a}"' for a in target_args)],
                cwd=workdir,
                start_new_session=True,
                close_fds=True,
            )
        try:
            from api.websocket import manager as ws_manager

            ws_manager.emit_close_all()
        except Exception:  # noqa: BLE001
            pass
        if _uvicorn_server is not None:
            _uvicorn_server.should_exit = True
        else:  # pragma: no cover
            os.kill(os.getpid(), signal.SIGINT)

    t = threading.Timer(delay, _spawn_and_exit)
    t.daemon = True
    t.start()
