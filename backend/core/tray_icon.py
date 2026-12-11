"""Resipark - Windows Sistem Tepsisi (Tray) Simgesi.

Sunucu arka planda çalışırken sağ alt bildirim alanında yeşil göstergeli
Resipark ('R') ikonu gösterir ve hızlı kontrol menüsü (ana programı başlat,
log klasörü, yeniden başlat, durdur) sunar. Ekstra paket gerektirmez (saf Win32 ctypes).
"""
from __future__ import annotations

import atexit
import logging
import os
import shutil
import subprocess
import sys
import threading
import uuid
from pathlib import Path
from typing import Any, Callable

import config
from core import server_control

log = logging.getLogger("smartpark.tray")

CMD_HEADER = 1001
CMD_STATUS = 1002
CMD_OPEN_APP = 1003
CMD_OPEN_LOGS = 1004
CMD_RESTART = 1005
CMD_STOP = 1006


def find_desktop_app_exe() -> Path | None:
    """Kurulu veya derlenmiş Resipark masaüstü uygulamasının (.exe) yolunu bulur."""
    runner_dir = config.BASE_DIR.parent / "frontend" / "build" / "windows" / "x64" / "runner"
    candidates = [
        config.BUNDLE_DIR.parent / "Resipark_lpr.exe",
        config.BUNDLE_DIR / "Resipark_lpr.exe",
        runner_dir / "Release" / "Resipark_lpr.exe",
        runner_dir / "Debug" / "Resipark_lpr.exe",
    ]
    for path in candidates:
        try:
            if path.is_file():
                return path
        except OSError:
            continue
    return None


def _render_tray_icon_image(size: int = 256):
    """4x süperörnekleme ile Resipark 'R' tepsi ikonunu RGBA Image olarak çizer."""
    from PIL import Image, ImageDraw  # type: ignore

    base_size = 256
    bg = (15, 23, 42, 255)
    border = (56, 189, 248, 255)
    letter = (248, 250, 252, 255)
    status_green = (16, 185, 129, 255)

    img = Image.new("RGBA", (base_size, base_size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    # Koyu lacivert yuvarlatılmış gövde + ince mavi çerçeve
    draw.rounded_rectangle(
        [8, 8, 247, 247],
        radius=56,
        fill=bg,
        outline=border,
        width=12,
    )

    # Kalın 'R' harfi (vektörel, font bağımsız)
    draw.rectangle([50, 48, 82, 204], fill=letter)
    draw.rectangle([78, 48, 120, 76], fill=letter)
    draw.rectangle([78, 112, 120, 140], fill=letter)
    draw.pieslice([74, 48, 166, 140], start=270, end=90, fill=letter)

    # İç kase boşluğu (cutout)
    draw.rectangle([82, 76, 120, 112], fill=bg)
    draw.pieslice([102, 76, 138, 112], start=270, end=90, fill=bg)

    # Sağ alt çapraz bacak
    draw.polygon([(104, 132), (136, 132), (166, 204), (132, 204)], fill=letter)

    # Sağ alt köşede canlı yeşil "çalışıyor" noktası
    draw.ellipse([170, 170, 246, 246], fill=bg)
    draw.ellipse([180, 180, 236, 236], fill=status_green)

    if size != base_size:
        resampling = getattr(Image, "Resampling", Image).LANCZOS
        img = img.resize((size, size), resampling)
    return img


def ensure_tray_icon_file() -> Path | None:
    """Tepsi için yeşil çalışma noktalı 'R' harfli Resipark .ico dosyasını üretir veya hazır ikonu döner."""
    target = config.STORAGE_DIR / "smartpark_tray.ico"
    try:
        img = _render_tray_icon_image(256)
        target.parent.mkdir(parents=True, exist_ok=True)
        img.save(str(target), format="ICO", sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64)])
        if target.is_file():
            return target
    except Exception as exc:  # noqa: BLE001
        log.debug("PIL tepsi ikonu oluşturulamadı, hazır ikon aranıyor: %s", exc)

    fallbacks = [
        config.RESOURCE_DIR / "app_icon.ico",
        config.BUNDLE_DIR / "app_icon.ico",
        config.BASE_DIR.parent / "frontend" / "windows" / "runner" / "resources" / "app_icon.ico",
    ]
    for path in fallbacks:
        try:
            if path.is_file():
                return path
        except OSError:
            continue
    return None


if sys.platform.startswith("win"):
    import ctypes
    from ctypes import wintypes

    user32 = ctypes.windll.user32
    shell32 = ctypes.windll.shell32
    kernel32 = ctypes.windll.kernel32

    LRESULT = ctypes.c_ssize_t
    HCURSOR = wintypes.HANDLE
    HBRUSH = wintypes.HANDLE
    HMENU = wintypes.HANDLE

    WNDPROC = ctypes.WINFUNCTYPE(LRESULT, wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM)

    WM_NULL = 0x0000
    WM_DESTROY = 0x0002
    WM_CLOSE = 0x0010
    WM_TIMER = 0x0113
    WM_LBUTTONDBLCLK = 0x0203
    WM_RBUTTONUP = 0x0205
    WM_USER = 0x0400
    WM_TRAYICON = WM_USER + 20

    NIM_ADD = 0x00000000
    NIM_MODIFY = 0x00000001
    NIM_DELETE = 0x00000002

    NIF_MESSAGE = 0x00000001
    NIF_ICON = 0x00000002
    NIF_TIP = 0x00000004
    NIF_INFO = 0x00000010
    NIF_GUID = 0x00000020

    NIIF_INFO = 0x00000001
    NIIF_WARNING = 0x00000002
    NIIF_ERROR = 0x00000003

    IMAGE_ICON = 1
    LR_LOADFROMFILE = 0x00000010
    LR_DEFAULTSIZE = 0x00000040
    IDI_APPLICATION = 32512

    MF_STRING = 0x00000000
    MF_SEPARATOR = 0x00000800
    MF_GRAYED = 0x00000001

    TPM_RIGHTBUTTON = 0x0002
    TPM_NONOTIFY = 0x0080
    TPM_RETURNCMD = 0x0100

    SW_SHOW = 5
    SW_RESTORE = 9

    HWND_TOPMOST = -1
    HWND_NOTOPMOST = -2
    SWP_NOSIZE = 0x0001
    SWP_NOMOVE = 0x0002
    SWP_SHOWWINDOW = 0x0040

    MB_OK = 0x00000000
    MB_YESNO = 0x00000004
    MB_ICONQUESTION = 0x00000020
    MB_ICONINFORMATION = 0x00000040
    MB_DEFBUTTON2 = 0x00000100
    MB_SETFOREGROUND = 0x00010000
    MB_TOPMOST = 0x00040000
    IDYES = 6
    PROCESS_QUERY_LIMITED_INFORMATION = 0x1000

    DESKTOP_WINDOW_TITLES = (
        "Resipark - Site & Rezidans Otopark Sistemi",
        "SmartPark LPR - Otopark Yönetim Sistemi",
    )

    class GUID(ctypes.Structure):
        _fields_ = [
            ("Data1", wintypes.DWORD),
            ("Data2", wintypes.WORD),
            ("Data3", wintypes.WORD),
            ("Data4", ctypes.c_ubyte * 8),
        ]

    class NOTIFYICONDATAW(ctypes.Structure):
        _fields_ = [
            ("cbSize", wintypes.DWORD),
            ("hWnd", wintypes.HWND),
            ("uID", wintypes.UINT),
            ("uFlags", wintypes.UINT),
            ("uCallbackMessage", wintypes.UINT),
            ("hIcon", wintypes.HICON),
            ("szTip", ctypes.c_wchar * 128),
            ("dwState", wintypes.DWORD),
            ("dwStateMask", wintypes.DWORD),
            ("szInfo", ctypes.c_wchar * 256),
            ("uTimeoutOrVersion", wintypes.UINT),
            ("szInfoTitle", ctypes.c_wchar * 64),
            ("dwInfoFlags", wintypes.DWORD),
            ("guidItem", GUID),
            ("hBalloonIcon", wintypes.HICON),
        ]

    class WNDCLASSEXW(ctypes.Structure):
        _fields_ = [
            ("cbSize", wintypes.UINT),
            ("style", wintypes.UINT),
            ("lpfnWndProc", WNDPROC),
            ("cbClsExtra", ctypes.c_int),
            ("cbWndExtra", ctypes.c_int),
            ("hInstance", wintypes.HINSTANCE),
            ("hIcon", wintypes.HICON),
            ("hCursor", HCURSOR),
            ("hbrBackground", HBRUSH),
            ("lpszMenuName", wintypes.LPCWSTR),
            ("lpszClassName", wintypes.LPCWSTR),
            ("hIconSm", wintypes.HICON),
        ]

    kernel32.GetModuleHandleW.argtypes = [wintypes.LPCWSTR]
    kernel32.GetModuleHandleW.restype = wintypes.HMODULE

    user32.RegisterClassExW.argtypes = [ctypes.POINTER(WNDCLASSEXW)]
    user32.RegisterClassExW.restype = wintypes.ATOM

    user32.UnregisterClassW.argtypes = [wintypes.LPCWSTR, wintypes.HINSTANCE]
    user32.UnregisterClassW.restype = wintypes.BOOL

    user32.CreateWindowExW.argtypes = [
        wintypes.DWORD,
        wintypes.LPCWSTR,
        wintypes.LPCWSTR,
        wintypes.DWORD,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        wintypes.HWND,
        HMENU,
        wintypes.HINSTANCE,
        wintypes.LPVOID,
    ]
    user32.CreateWindowExW.restype = wintypes.HWND

    user32.DestroyWindow.argtypes = [wintypes.HWND]
    user32.DestroyWindow.restype = wintypes.BOOL

    user32.DefWindowProcW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
    user32.DefWindowProcW.restype = LRESULT

    user32.PostMessageW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
    user32.PostMessageW.restype = wintypes.BOOL

    user32.PostQuitMessage.argtypes = [ctypes.c_int]
    user32.PostQuitMessage.restype = None

    user32.GetMessageW.argtypes = [ctypes.POINTER(wintypes.MSG), wintypes.HWND, wintypes.UINT, wintypes.UINT]
    user32.GetMessageW.restype = wintypes.BOOL

    user32.TranslateMessage.argtypes = [ctypes.POINTER(wintypes.MSG)]
    user32.TranslateMessage.restype = wintypes.BOOL

    user32.DispatchMessageW.argtypes = [ctypes.POINTER(wintypes.MSG)]
    user32.DispatchMessageW.restype = LRESULT

    user32.RegisterWindowMessageW.argtypes = [wintypes.LPCWSTR]
    user32.RegisterWindowMessageW.restype = wintypes.UINT

    user32.SetTimer.argtypes = [wintypes.HWND, ctypes.c_size_t, wintypes.UINT, wintypes.LPVOID]
    user32.SetTimer.restype = ctypes.c_size_t

    user32.KillTimer.argtypes = [wintypes.HWND, ctypes.c_size_t]
    user32.KillTimer.restype = wintypes.BOOL

    user32.SetForegroundWindow.argtypes = [wintypes.HWND]
    user32.SetForegroundWindow.restype = wintypes.BOOL

    user32.CreatePopupMenu.argtypes = []
    user32.CreatePopupMenu.restype = HMENU

    user32.DestroyMenu.argtypes = [HMENU]
    user32.DestroyMenu.restype = wintypes.BOOL

    user32.AppendMenuW.argtypes = [HMENU, wintypes.UINT, ctypes.c_size_t, wintypes.LPCWSTR]
    user32.AppendMenuW.restype = wintypes.BOOL

    user32.TrackPopupMenu.argtypes = [
        HMENU,
        wintypes.UINT,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        wintypes.HWND,
        ctypes.POINTER(wintypes.RECT),
    ]
    user32.TrackPopupMenu.restype = wintypes.BOOL

    user32.GetCursorPos.argtypes = [ctypes.POINTER(wintypes.POINT)]
    user32.GetCursorPos.restype = wintypes.BOOL

    user32.LoadImageW.argtypes = [
        wintypes.HINSTANCE,
        wintypes.LPCWSTR,
        wintypes.UINT,
        ctypes.c_int,
        ctypes.c_int,
        wintypes.UINT,
    ]
    user32.LoadImageW.restype = wintypes.HANDLE

    user32.LoadIconW.argtypes = [wintypes.HINSTANCE, wintypes.LPCWSTR]
    user32.LoadIconW.restype = wintypes.HICON

    user32.DestroyIcon.argtypes = [wintypes.HICON]
    user32.DestroyIcon.restype = wintypes.BOOL

    user32.FindWindowW.argtypes = [wintypes.LPCWSTR, wintypes.LPCWSTR]
    user32.FindWindowW.restype = wintypes.HWND

    user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
    user32.GetWindowThreadProcessId.restype = wintypes.DWORD

    kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    kernel32.OpenProcess.restype = wintypes.HANDLE

    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel32.CloseHandle.restype = wintypes.BOOL

    kernel32.QueryFullProcessImageNameW.argtypes = [
        wintypes.HANDLE,
        wintypes.DWORD,
        wintypes.LPWSTR,
        ctypes.POINTER(wintypes.DWORD),
    ]
    kernel32.QueryFullProcessImageNameW.restype = wintypes.BOOL

    user32.IsIconic.argtypes = [wintypes.HWND]
    user32.IsIconic.restype = wintypes.BOOL

    user32.IsWindowVisible.argtypes = [wintypes.HWND]
    user32.IsWindowVisible.restype = wintypes.BOOL

    user32.ShowWindow.argtypes = [wintypes.HWND, ctypes.c_int]
    user32.ShowWindow.restype = wintypes.BOOL

    user32.SetWindowPos.argtypes = [
        wintypes.HWND,
        wintypes.HWND,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        wintypes.UINT,
    ]
    user32.SetWindowPos.restype = wintypes.BOOL

    user32.MessageBoxW.argtypes = [wintypes.HWND, wintypes.LPCWSTR, wintypes.LPCWSTR, wintypes.UINT]
    user32.MessageBoxW.restype = ctypes.c_int

    shell32.Shell_NotifyIconW.argtypes = [wintypes.DWORD, ctypes.POINTER(NOTIFYICONDATAW)]
    shell32.Shell_NotifyIconW.restype = wintypes.BOOL


def _build_tray_guid(port: int) -> Any:
    """Explorer kalıntılarını ve çift ikonu önlemek için deterministik Win32 GUID üretir."""
    try:
        exe_key = str(Path(sys.executable).resolve()).lower()
    except OSError:
        exe_key = str(sys.executable).lower()
    u = uuid.uuid5(uuid.NAMESPACE_DNS, f"smartpark-lpr-tray:{int(port)}:{exe_key}")
    g = GUID()
    g.Data1 = u.fields[0]
    g.Data2 = u.fields[1]
    g.Data3 = u.fields[2]
    tail = u.bytes[8:]
    for i in range(8):
        g.Data4[i] = tail[i]
    return g


def _window_process_path(hwnd: int) -> Path | None:
    if not sys.platform.startswith("win") or not hwnd:
        return None
    pid = wintypes.DWORD(0)
    user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    if not pid.value:
        return None
    handle = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid.value)
    if not handle:
        return None
    try:
        buf = ctypes.create_unicode_buffer(520)
        size = wintypes.DWORD(len(buf))
        if not kernel32.QueryFullProcessImageNameW(handle, 0, buf, ctypes.byref(size)):
            return None
        return Path(buf.value).resolve()
    except OSError:
        return None
    finally:
        kernel32.CloseHandle(handle)


def _is_own_desktop_window(hwnd: int) -> bool:
    proc_path = _window_process_path(hwnd)
    if proc_path is None:
        return False
    expected = find_desktop_app_exe()
    if expected is not None:
        try:
            if proc_path == expected.resolve():
                return True
        except OSError:
            pass
    for root in (config.BASE_DIR.parent, config.BUNDLE_DIR.parent):
        try:
            proc_path.relative_to(root.resolve())
            return True
        except (ValueError, OSError):
            continue
    return False


def _focus_existing_desktop_window() -> bool:
    """Bu projeye ait açık Resipark masaüstü penceresini TOPMOST nudge ile öne getirir."""
    if not sys.platform.startswith("win"):
        return False
    try:
        for title in DESKTOP_WINDOW_TITLES:
            hwnd = int(user32.FindWindowW(None, title) or 0)
            if not hwnd or not _is_own_desktop_window(hwnd):
                continue
            if not user32.IsWindowVisible(hwnd):
                user32.ShowWindow(hwnd, SW_SHOW)
            if user32.IsIconic(hwnd):
                user32.ShowWindow(hwnd, SW_RESTORE)
            flags = SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW
            user32.SetWindowPos(hwnd, wintypes.HWND(HWND_TOPMOST), 0, 0, 0, 0, flags)
            user32.SetWindowPos(hwnd, wintypes.HWND(HWND_NOTOPMOST), 0, 0, 0, 0, flags)
            user32.SetForegroundWindow(hwnd)
            return True
        return False
    except Exception:  # noqa: BLE001
        return False


def launch_or_focus_desktop_app() -> bool:
    """Açık Resipark masaüstü penceresini öne getirir veya ana programı başlatır."""
    if _focus_existing_desktop_window():
        return True
    exe = find_desktop_app_exe()
    if exe is not None:
        try:
            subprocess.Popen([str(exe)], cwd=str(exe.parent), close_fds=True)
            return True
        except Exception as exc:  # noqa: BLE001
            log.warning("Resipark ana programı başlatılamadı (%s): %s", exe, exc)
    frontend_dir = config.BASE_DIR.parent / "frontend"
    flutter_bin = shutil.which("flutter")
    if (frontend_dir / "pubspec.yaml").is_file() and flutter_bin:
        try:
            subprocess.Popen([flutter_bin, "run", "-d", "windows"], cwd=str(frontend_dir), close_fds=True)
            return True
        except Exception as exc:  # noqa: BLE001
            log.warning("Flutter masaüstü uygulaması başlatılamadı: %s", exc)
    log.warning("Resipark ana programı (.exe) bulunamadı.")
    if sys.platform.startswith("win"):
        try:
            user32.MessageBoxW(
                0,
                "Resipark ana programı (.exe) bulunamadı.",
                "Resipark Sunucu",
                MB_OK | MB_ICONINFORMATION | MB_SETFOREGROUND | MB_TOPMOST,
            )
        except Exception:  # noqa: BLE001
            pass
    return False


def focus_existing_app_or_cashier() -> None:
    """İkinci sunucu açılışında yeni ikon eklemek yerine ana programı öne getirir/başlatır."""
    launch_or_focus_desktop_app()


_wake_lock = threading.Lock()
_last_wake_ts: float = 0.0


def wake_desktop_for_attention(
    title: str,
    message: str,
    *,
    debounce_seconds: float = 10.0,
    warning: bool = True,
) -> bool:
    """Kritik LPR bildirimlerinde masaüstü uygulamasını öne getirir/açar ve tepsi balonu gösterir."""
    if os.getenv("PYTEST_CURRENT_TEST"):
        return False
    global _last_wake_ts
    now = time.monotonic()
    with _wake_lock:
        if debounce_seconds > 0 and (now - _last_wake_ts) < debounce_seconds:
            return False
        _last_wake_ts = now

    inst = _active_tray_instance
    if inst is not None and inst.is_running:
        try:
            inst.show_balloon(title, message, warning=warning)
        except Exception:  # noqa: BLE001
            pass

    if sys.platform.startswith("win"):
        threading.Thread(
            target=launch_or_focus_desktop_app,
            name="resipark-wake-desktop",
            daemon=True,
        ).start()
    return True


_active_tray_instance: "ServerTrayIcon | None" = None


def _atexit_cleanup() -> None:
    inst = _active_tray_instance
    if inst is not None:
        inst._delete_icon()


atexit.register(_atexit_cleanup)


class ServerTrayIcon:
    """Backend süreci çalıştığı sürece Windows tepsisinde durum ikonu ve menüsü yönetir."""

    def __init__(
        self,
        status_provider: Callable[[], dict[str, Any]] | None = None,
        confirm_exit: Callable[[], bool] | None = None,
    ) -> None:
        self._status_provider = status_provider
        self._confirm_exit_cb = confirm_exit
        self._thread: threading.Thread | None = None
        self._ready = threading.Event()
        self._stop_requested = threading.Event()
        self._hwnd: int = 0
        self._hicon: int = 0
        self._owns_hicon: bool = False
        self._wm_taskbar_created: int = 0
        self._class_name = f"SmartParkTrayWindow_{os.getpid()}_{id(self)}"
        self._wndproc_ref = None
        self._running = False
        self._use_guid = sys.platform.startswith("win")
        self._guid = _build_tray_guid(config.API_PORT) if sys.platform.startswith("win") else None

    @property
    def is_running(self) -> bool:
        return bool(self._running and self._thread is not None and self._thread.is_alive())

    def _base_url(self) -> str:
        host = config.API_HOST
        if host in ("0.0.0.0", "::", ""):
            host = "127.0.0.1"
        return f"http://{host}:{config.API_PORT}"

    def _snapshot_status(self) -> dict[str, Any]:
        info: dict[str, Any] = {
            "db_ok": True,
            "active_count": None,
            "capacity": None,
            "port": config.API_PORT,
            "version": config.APP_VERSION,
        }
        if self._status_provider is not None:
            try:
                provided = self._status_provider() or {}
                info.update(provided)
            except Exception:  # noqa: BLE001
                pass
        return info

    def _build_tooltip(self) -> str:
        st = self._snapshot_status()
        port = st.get("port", config.API_PORT)
        if not st.get("db_ok", True):
            tip = f"Resipark Sunucu — VT Hatası (Port {port})"
        elif st.get("active_count") is not None:
            tip = f"Resipark Sunucu — Çalışıyor (Port {port} | İçeride: {st['active_count']})"
        else:
            tip = f"Resipark Sunucu — Çalışıyor (Port {port})"
        return tip[:127]

    def _make_nid(self, flags: int, with_guid: bool = True) -> Any:
        nid = NOTIFYICONDATAW()
        nid.cbSize = ctypes.sizeof(NOTIFYICONDATAW)
        nid.hWnd = self._hwnd
        nid.uID = 1
        eff_flags = flags
        if with_guid and self._use_guid and self._guid is not None:
            eff_flags |= NIF_GUID
            nid.guidItem = self._guid
        nid.uFlags = eff_flags
        return nid

    def _add_or_modify_icon(self, modify: bool = False) -> bool:
        if not self._hwnd:
            return False
        base_flags = NIF_MESSAGE | NIF_ICON | NIF_TIP
        tip = self._build_tooltip()
        if not modify and self._use_guid and self._guid is not None:
            # Önceki beklenmedik kapanıştan kalan aynı GUID'li hayalet ikonu temizle
            try:
                stale_nid = self._make_nid(NIF_GUID, with_guid=True)
                shell32.Shell_NotifyIconW(NIM_DELETE, ctypes.byref(stale_nid))
            except Exception:  # noqa: BLE001
                pass

        nid = self._make_nid(base_flags, with_guid=self._use_guid)
        nid.uCallbackMessage = WM_TRAYICON
        nid.hIcon = self._hicon
        nid.szTip = tip
        ok = bool(shell32.Shell_NotifyIconW(NIM_MODIFY if modify else NIM_ADD, ctypes.byref(nid)))
        if not ok and self._use_guid:
            # Eski shell/mock ortamlarda GUID başarısız olursa standart uID=1 ile devam et
            self._use_guid = False
            nid_fallback = self._make_nid(base_flags, with_guid=False)
            nid_fallback.uCallbackMessage = WM_TRAYICON
            nid_fallback.hIcon = self._hicon
            nid_fallback.szTip = tip
            ok = bool(shell32.Shell_NotifyIconW(NIM_MODIFY if modify else NIM_ADD, ctypes.byref(nid_fallback)))
        return ok

    def show_balloon(self, title: str, message: str, warning: bool = True) -> bool:
        """Windows sistem tepsisi üzerinden bildirim balonu gösterir (`NIF_INFO`)."""
        if not sys.platform.startswith("win") or not self._hwnd:
            return False
        try:
            nid = self._make_nid(NIF_INFO, with_guid=self._use_guid)
            nid.szInfoTitle = (title or "Resipark")[:63]
            nid.szInfo = (message or "")[:255]
            nid.uTimeoutOrVersion = 6000
            nid.dwInfoFlags = NIIF_WARNING if warning else NIIF_INFO
            return bool(shell32.Shell_NotifyIconW(NIM_MODIFY, ctypes.byref(nid)))
        except Exception:  # noqa: BLE001
            return False

    def _delete_icon(self) -> None:
        if not self._hwnd:
            return
        try:
            nid = self._make_nid(NIF_GUID if self._use_guid else 0, with_guid=self._use_guid)
            ok = bool(shell32.Shell_NotifyIconW(NIM_DELETE, ctypes.byref(nid)))
            if not ok and self._use_guid:
                nid2 = self._make_nid(0, with_guid=False)
                shell32.Shell_NotifyIconW(NIM_DELETE, ctypes.byref(nid2))
        except Exception:  # noqa: BLE001
            pass

    def _dismiss_tray_immediately(self) -> None:
        """Çıkış / yeniden başlatma seçildiğinde tepsi ikonunu gecikmeden kaldırır."""
        self._stop_requested.set()
        self._running = False
        if sys.platform.startswith("win") and self._hwnd:
            hwnd = self._hwnd
            try:
                user32.KillTimer(hwnd, 1)
            except Exception:  # noqa: BLE001
                pass
            self._delete_icon()
            try:
                user32.PostMessageW(hwnd, WM_CLOSE, 0, 0)
            except Exception:  # noqa: BLE001
                pass

    def _confirm_exit(self) -> bool:
        if self._confirm_exit_cb is not None:
            return bool(self._confirm_exit_cb())
        if not sys.platform.startswith("win"):
            return True
        res = user32.MessageBoxW(
            0,
            "Resipark sunucusunu durdurmak ve arka plan plaka tanımayı kapatmak istiyor musunuz?",
            "Resipark Sunucu — Çıkış",
            MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2 | MB_SETFOREGROUND | MB_TOPMOST,
        )
        return int(res) == IDYES

    def _open_desktop_app(self) -> None:
        launch_or_focus_desktop_app()

    def _handle_command(self, cmd_id: int) -> None:
        if cmd_id == CMD_OPEN_APP:
            self._open_desktop_app()
        elif cmd_id == CMD_OPEN_LOGS:
            try:
                config.LOGS_DIR.mkdir(parents=True, exist_ok=True)
                os.startfile(str(config.LOGS_DIR))
            except Exception as exc:  # noqa: BLE001
                log.warning("Log klasörü açılamadı: %s", exc)
        elif cmd_id == CMD_RESTART:
            self._dismiss_tray_immediately()
            server_control.trigger_restart(delay=0.1)
        elif cmd_id == CMD_STOP:
            if not self._confirm_exit():
                return
            self._dismiss_tray_immediately()
            server_control.trigger_shutdown(delay=0.05)

    def _show_menu(self, hwnd: int) -> None:
        st = self._snapshot_status()
        hmenu = user32.CreatePopupMenu()
        if not hmenu:
            return
        try:
            port = st.get("port", config.API_PORT)
            ver = st.get("version", config.APP_VERSION)
            if not st.get("db_ok", True):
                status_line = "Durum: Veritabanı Bağlantı Hatası"
            elif st.get("active_count") is not None:
                status_line = f"Durum: Çalışıyor • İçeride: {st['active_count']} araç"
            else:
                status_line = "Durum: Çalışıyor"

            user32.AppendMenuW(hmenu, MF_STRING | MF_GRAYED, CMD_HEADER, f"Resipark Sunucu v{ver} (Port {port})")
            user32.AppendMenuW(hmenu, MF_STRING | MF_GRAYED, CMD_STATUS, status_line)
            user32.AppendMenuW(hmenu, MF_SEPARATOR, 0, None)
            user32.AppendMenuW(hmenu, MF_STRING, CMD_OPEN_APP, "Ana Programı Başlat")
            user32.AppendMenuW(hmenu, MF_STRING, CMD_OPEN_LOGS, "Log Klasörünü Aç")
            user32.AppendMenuW(hmenu, MF_SEPARATOR, 0, None)
            user32.AppendMenuW(hmenu, MF_STRING, CMD_RESTART, "Sunucuyu Yeniden Başlat")
            user32.AppendMenuW(hmenu, MF_STRING, CMD_STOP, "Çıkış (Sunucuyu Durdur)")

            pt = wintypes.POINT()
            user32.GetCursorPos(ctypes.byref(pt))
            user32.SetForegroundWindow(hwnd)
            cmd = user32.TrackPopupMenu(
                hmenu,
                TPM_RIGHTBUTTON | TPM_NONOTIFY | TPM_RETURNCMD,
                pt.x,
                pt.y,
                0,
                hwnd,
                None,
            )
            user32.PostMessageW(hwnd, WM_NULL, 0, 0)
            if cmd:
                self._handle_command(int(cmd))
        finally:
            user32.DestroyMenu(hmenu)

    def _load_icon(self) -> tuple[int, bool]:
        icon_path = ensure_tray_icon_file()
        if icon_path is not None:
            hicon = user32.LoadImageW(
                None,
                str(icon_path),
                IMAGE_ICON,
                0,
                0,
                LR_LOADFROMFILE | LR_DEFAULTSIZE,
            )
            if hicon:
                return int(hicon), True
        hicon = user32.LoadIconW(None, ctypes.cast(ctypes.c_void_p(IDI_APPLICATION), wintypes.LPCWSTR))
        return int(hicon or 0), False

    def _run_loop(self) -> None:
        hinst = kernel32.GetModuleHandleW(None)
        self._wm_taskbar_created = int(user32.RegisterWindowMessageW("TaskbarCreated"))

        def _wndproc(hwnd, msg, wparam, lparam):
            if msg == WM_TRAYICON:
                event = int(lparam) & 0xFFFF
                if event == WM_RBUTTONUP:
                    self._show_menu(int(hwnd))
                    return 0
                if event == WM_LBUTTONDBLCLK:
                    self._open_desktop_app()
                    return 0
            elif msg == WM_TIMER:
                self._add_or_modify_icon(modify=True)
                return 0
            elif self._wm_taskbar_created and msg == self._wm_taskbar_created:
                self._add_or_modify_icon(modify=False)
                return 0
            elif msg == WM_CLOSE:
                user32.KillTimer(hwnd, 1)
                self._delete_icon()
                user32.DestroyWindow(hwnd)
                return 0
            elif msg == WM_DESTROY:
                user32.PostQuitMessage(0)
                return 0
            return user32.DefWindowProcW(hwnd, msg, wparam, lparam)

        self._wndproc_ref = WNDPROC(_wndproc)
        wc = WNDCLASSEXW()
        wc.cbSize = ctypes.sizeof(WNDCLASSEXW)
        wc.lpfnWndProc = self._wndproc_ref
        wc.hInstance = hinst
        wc.lpszClassName = self._class_name

        atom = user32.RegisterClassExW(ctypes.byref(wc))
        if not atom:
            log.warning("Tepsi pencere sınıfı kaydedilemedi.")
            self._ready.set()
            return

        try:
            hwnd = user32.CreateWindowExW(
                0,
                self._class_name,
                "SmartPark LPR Tray",
                0,
                0,
                0,
                0,
                0,
                None,
                None,
                hinst,
                None,
            )
            if not hwnd:
                log.warning("Tepsi mesaj penceresi oluşturulamadı.")
                self._ready.set()
                return

            self._hwnd = int(hwnd)
            self._hicon, self._owns_hicon = self._load_icon()
            added = self._add_or_modify_icon(modify=False)
            if not added:
                log.warning("Windows sistem tepsisi ikonu eklenemedi (oturum masaüstüsüz olabilir).")
                user32.DestroyWindow(self._hwnd)
                self._hwnd = 0
                self._ready.set()
                return

            self._running = True
            global _active_tray_instance
            _active_tray_instance = self
            user32.SetTimer(self._hwnd, 1, 5000, None)
            self._ready.set()

            msg = wintypes.MSG()
            while not self._stop_requested.is_set():
                ret = user32.GetMessageW(ctypes.byref(msg), None, 0, 0)
                if ret <= 0:
                    break
                user32.TranslateMessage(ctypes.byref(msg))
                user32.DispatchMessageW(ctypes.byref(msg))
        except Exception as exc:  # noqa: BLE001
            log.warning("Sistem tepsisi döngüsü hatası: %s", exc)
        finally:
            self._running = False
            self._delete_icon()
            if _active_tray_instance is self:
                _active_tray_instance = None
            if self._owns_hicon and self._hicon:
                try:
                    user32.DestroyIcon(self._hicon)
                except Exception:  # noqa: BLE001
                    pass
            self._hicon = 0
            self._hwnd = 0
            try:
                user32.UnregisterClassW(self._class_name, hinst)
            except Exception:  # noqa: BLE001
                pass
            self._ready.set()

    def start(self, wait_timeout: float = 2.0) -> bool:
        if not sys.platform.startswith("win"):
            return False
        if self._thread is not None and self._thread.is_alive():
            return self._running
        self._stop_requested.clear()
        self._ready.clear()
        self._thread = threading.Thread(target=self._run_loop, name="smartpark-tray", daemon=True)
        self._thread.start()
        self._ready.wait(timeout=wait_timeout)
        if not self._running:
            self._stop_requested.set()
            if self._thread is not None and self._thread.is_alive():
                self._thread.join(timeout=1.5)
            self._thread = None
        return self._running

    def stop(self) -> None:
        self._stop_requested.set()
        if sys.platform.startswith("win") and self._hwnd:
            try:
                user32.PostMessageW(self._hwnd, WM_CLOSE, 0, 0)
            except Exception:  # noqa: BLE001
                pass
        if self._thread is not None and self._thread.is_alive():
            self._thread.join(timeout=2.5)
        self._running = False
        self._thread = None
