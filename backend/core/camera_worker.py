"""Kamera okuma ve kare işleme döngüsü.

Desteklenen kaynaklar (system_settings: entry_rtsp_url / exit_rtsp_url):
* `rtsp://...`, `http://...`     -> IP kamera akışı
* `0`, `1` ...                    -> USB webcam indeksi
* `C:\\videolar\\giris.mp4`        -> video dosyası (döngüsel)
* `C:\\resimler\\`                 -> klasördeki resim/videolar sırayla
* `MOCK_VIDEO`                    -> backend/storage/mock/entry|exit klasörü
* boş / `DISABLED`               -> kamera kapalı

Her kamera için iki thread çalışır: okuyucu (en güncel kareyi tutar, RTSP gecikmesini önler)
ve işleyici (ANPR + oylama ile plaka onayı).
"""
from __future__ import annotations

import logging
import os
import re
import threading
import time
from collections import Counter, deque
from datetime import datetime
from pathlib import Path
from typing import Callable

import config
from core.anpr_engine import ANPREngine, PlateRead

log = logging.getLogger("smartpark.camera")

# PoE/NVR ağlarında UDP paket kaybı kaynaklı gri/bozuk kareleri önlemek için TCP zorla
os.environ.setdefault(
    "OPENCV_FFMPEG_CAPTURE_OPTIONS",
    "rtsp_transport;tcp|stimeout;5000000|max_delay;500000",
)

try:
    import cv2  # type: ignore
except ImportError:  # pragma: no cover
    cv2 = None


def _mask_url(value: object) -> str:
    text = str(value or "")
    masked = re.sub(r"(rtsp://[^:/@]+:)[^@]+(@)", r"\1***\2", text, flags=re.IGNORECASE)
    return re.sub(r"(password=)[^&\s]+", r"\1***", masked, flags=re.IGNORECASE)

IMAGE_EXT = {".jpg", ".jpeg", ".png", ".bmp", ".webp"}
VIDEO_EXT = {".mp4", ".avi", ".mkv", ".mov", ".wmv", ".m4v"}

PlateCallback = Callable[[str, PlateRead, object], None]


def resolve_source(gate: str, value: str) -> tuple[str, object]:
    """(tür, hedef) -> tür: disabled|stream|webcam|video|folder."""
    v = (value or "").strip().strip('"')
    if not v or v.upper() in ("DISABLED", "NONE", "OFF"):
        return "disabled", None
    if v.upper() == "MOCK_VIDEO":
        folder = config.MOCK_MEDIA_DIR / gate.lower()
        if gate.upper().endswith("_REAR") and not folder.exists():
            return "disabled", None
        return "folder", folder
    if v.isdigit():
        return "webcam", int(v)
    if "://" in v:
        return "stream", v
    p = Path(v)
    if p.is_dir():
        return "folder", p
    if p.is_file():
        return ("video", p) if p.suffix.lower() in VIDEO_EXT else ("image", p)
    return "missing", v


def _open_video_capture(target, timeout_ms: int = 5000):
    if isinstance(target, int):
        return cv2.VideoCapture(target, cv2.CAP_DSHOW)
    if isinstance(target, str) and target.lower().startswith("rtsp"):
        params: list[int] = []
        for prop in ("CAP_PROP_OPEN_TIMEOUT_MSEC", "CAP_PROP_READ_TIMEOUT_MSEC"):
            if hasattr(cv2, prop):
                params.extend([int(getattr(cv2, prop)), int(timeout_ms)])
        try:
            cap = cv2.VideoCapture(target, cv2.CAP_FFMPEG, params) if params else cv2.VideoCapture(target, cv2.CAP_FFMPEG)
        except Exception:  # noqa: BLE001
            cap = cv2.VideoCapture(target, cv2.CAP_FFMPEG)
        try:
            cap.set(cv2.CAP_PROP_BUFFERSIZE, 1)
            for prop in ("CAP_PROP_OPEN_TIMEOUT_MSEC", "CAP_PROP_READ_TIMEOUT_MSEC"):
                if hasattr(cv2, prop):
                    cap.set(getattr(cv2, prop), int(timeout_ms))
        except Exception:  # noqa: BLE001
            pass
        return cap
    return cv2.VideoCapture(str(target))


class CameraWorker:
    def __init__(self, gate: str, source: str, anpr: ANPREngine, on_plate: PlateCallback,
                 lpr_enabled: Callable[[], bool], snapshot_only: bool = False) -> None:
        self.gate = gate
        self.source = source
        self.anpr = anpr
        self.on_plate = on_plate
        self.lpr_enabled = lpr_enabled
        self.snapshot_only = bool(snapshot_only)
        self._stop = threading.Event()
        self._frame_lock = threading.Lock()
        self._frame = None
        self._frame_id = 0
        self._jpeg: bytes | None = None
        self._jpeg_frame_id = -1
        self._votes: deque[str] = deque(maxlen=config.PLATE_VOTE_WINDOW)
        self._reads: dict[str, PlateRead] = {}
        self._last_emitted: tuple[str, float] | None = None
        self._last_read_attempt_at: str | None = None
        self.connected = False
        self.fps = 0.0
        self.frame_width = 0
        self.frame_height = 0
        self.last_error = ""
        self.last_plate: dict | None = None
        self.kind, self.target = resolve_source(gate, source)
        self._reader_thread: threading.Thread | None = None
        self._proc_thread: threading.Thread | None = None
        self._threads: list[threading.Thread] = []

    # ---------------------------------------------------------------- control
    def start(self) -> None:
        if self.kind == "disabled" or cv2 is None:
            self.last_error = "Kamera devre dışı" if cv2 is not None else "OpenCV kurulu değil"
            return
        self._reader_thread = threading.Thread(target=self._reader_loop, name=f"cam-read-{self.gate}", daemon=True)
        self._threads = [self._reader_thread]
        if not self.snapshot_only:
            self._proc_thread = threading.Thread(target=self._process_loop, name=f"cam-proc-{self.gate}", daemon=True)
            self._threads.append(self._proc_thread)
        for t in self._threads:
            t.start()

    def request_stop(self) -> None:
        self._stop.set()

    def join(self, timeout: float = 4.0) -> None:
        deadline = time.monotonic() + max(0.1, float(timeout))
        for t in list(self._threads):
            rem = max(0.05, deadline - time.monotonic())
            t.join(timeout=rem)

    def stop(self) -> None:
        self.request_stop()
        self.join(timeout=3.0)

    def status(self) -> dict:
        return {
            "gate": self.gate,
            "source": self.source,
            "source_type": self.kind,
            "snapshot_only": self.snapshot_only,
            "connected": self.connected,
            "fps": round(self.fps, 1),
            "last_error": self.last_error,
            "last_plate": self.last_plate,
            "has_frame": self._frame is not None,
            "width": self.frame_width,
            "height": self.frame_height,
            "processor_alive": bool(self._proc_thread is not None and self._proc_thread.is_alive()),
            "last_read_attempt_at": self._last_read_attempt_at,
        }

    # ---------------------------------------------------------------- frames
    def _set_frame(self, frame) -> None:
        h, w = (int(frame.shape[0]), int(frame.shape[1])) if frame is not None and hasattr(frame, "shape") and len(frame.shape) >= 2 else (0, 0)
        with self._frame_lock:
            self._frame = frame
            self._frame_id += 1
            if w > 0 and h > 0:
                self.frame_width = w
                self.frame_height = h

    def latest_frame(self):
        with self._frame_lock:
            return None if self._frame is None else self._frame.copy()

    def latest_jpeg(self, quality: int = 75) -> bytes | None:
        with self._frame_lock:
            frame, fid = self._frame, self._frame_id
            if frame is None:
                return None
            if fid == self._jpeg_frame_id and self._jpeg is not None:
                return self._jpeg
        h, w = frame.shape[:2]
        if w > 960:
            frame = cv2.resize(frame, (960, int(h * 960 / w)))
        ok, buf = cv2.imencode(".jpg", frame, [int(cv2.IMWRITE_JPEG_QUALITY), quality])
        if not ok:
            return None
        with self._frame_lock:
            self._jpeg, self._jpeg_frame_id = buf.tobytes(), fid
        return self._jpeg

    # ---------------------------------------------------------------- reader
    def _sleep(self, seconds: float) -> bool:
        return self._stop.wait(seconds)

    def _reader_loop(self) -> None:
        while not self._stop.is_set():
            try:
                if self.kind in ("stream", "webcam", "video"):
                    self._read_capture(self.target, loop_file=self.kind == "video")
                elif self.kind == "folder":
                    self._read_folder(Path(self.target))
                elif self.kind == "image":
                    self._show_image(Path(self.target), hold=3600)
                else:
                    self.connected = False
                    self.last_error = f"Kaynak bulunamadı: {self.target}"
                    self._sleep(5)
            except Exception as exc:  # noqa: BLE001
                self.connected = False
                self.last_error = str(exc)
                log.warning("[%s] kamera hatası: %s", self.gate, exc)
                self._sleep(3)

    def _read_capture(self, target, loop_file: bool) -> None:
        cap = _open_video_capture(target, timeout_ms=4000)
        if not cap.isOpened():
            self.connected = False
            self.last_error = f"Kaynak açılamadı: {_mask_url(target)}"
            cap.release()
            self._sleep(5)
            return
        self.connected = True
        self.last_error = ""
        src_fps = cap.get(cv2.CAP_PROP_FPS) or 25.0
        frame_delay = 1.0 / src_fps if loop_file and 0 < src_fps < 120 else 0.0
        counter, t0 = 0, time.time()
        failures = 0
        try:
            while not self._stop.is_set():
                ok, frame = cap.read()
                if not ok or frame is None:
                    if loop_file:
                        cap.set(cv2.CAP_PROP_POS_FRAMES, 0)
                        continue
                    failures += 1
                    if failures > 25:
                        self.connected = False
                        self.last_error = "Akış kesildi, yeniden bağlanılıyor"
                        break
                    self._sleep(0.04)
                    continue
                failures = 0
                self._set_frame(frame)
                counter += 1
                if time.time() - t0 >= 2:
                    self.fps = counter / (time.time() - t0)
                    counter, t0 = 0, time.time()
                if frame_delay:
                    self._sleep(frame_delay)
        finally:
            cap.release()
            self.connected = False
        self._sleep(2)

    def _show_image(self, path: Path, hold: float) -> None:
        frame = cv2.imread(str(path))
        if frame is None:
            return
        self.connected = True
        self.fps = 0.0
        end = time.time() + hold
        while time.time() < end and not self._stop.is_set():
            self._set_frame(frame)
            self._sleep(0.5)

    def _read_folder(self, folder: Path) -> None:
        folder.mkdir(parents=True, exist_ok=True)
        files = sorted(p for p in folder.iterdir() if p.suffix.lower() in IMAGE_EXT | VIDEO_EXT)
        if not files:
            self.connected = False
            self.last_error = f"MOCK klasörü boş: {folder}"
            self._sleep(5)
            return
        self.last_error = ""
        for f in files:
            if self._stop.is_set():
                return
            if f.suffix.lower() in IMAGE_EXT:
                self._show_image(f, config.IMAGE_HOLD_SECONDS)
            else:
                self._play_video_once(f)

    def _play_video_once(self, path: Path) -> None:
        cap = cv2.VideoCapture(str(path))
        if not cap.isOpened():
            return
        self.connected = True
        delay = 1.0 / (cap.get(cv2.CAP_PROP_FPS) or 25.0)
        try:
            while not self._stop.is_set():
                ok, frame = cap.read()
                if not ok:
                    break
                self._set_frame(frame)
                self._sleep(delay)
        finally:
            cap.release()

    def _invoke_on_plate(self, best: PlateRead, frame, ignore_cooldown: bool = False) -> None:
        if ignore_cooldown:
            try:
                self.on_plate(self.gate, best, frame, ignore_cooldown=True)  # type: ignore[call-arg]
                return
            except TypeError:
                pass
        self.on_plate(self.gate, best, frame)

    def trigger_read_now(self) -> dict:
        if self.snapshot_only:
            return {"ok": False, "plate": None, "message": "Yan delil kamerasında plaka okuma kapalı."}
        if not self.anpr.ocr_available:
            return {"ok": False, "plate": None, "message": "OCR motoru hazır değil."}
        frame = self.latest_frame()
        if frame is None:
            return {"ok": False, "plate": None, "message": "Kameradan henüz görüntü alınamadı."}
        self._last_read_attempt_at = datetime.now().isoformat(timespec="seconds")
        read = self.anpr.read(frame)
        if read is None:
            return {"ok": False, "plate": None, "message": "Mevcut görüntüde plaka okunamadı."}
        self.last_plate = {
            "plate": read.plate,
            "confidence": read.confidence,
            "at": datetime.now().isoformat(timespec="seconds"),
        }
        try:
            self._invoke_on_plate(read, frame, ignore_cooldown=True)
        except Exception as exc:  # noqa: BLE001
            log.exception("[%s] anlık plaka işleme hatası: %s", self.gate, exc)
            return {"ok": False, "plate": read.plate, "message": str(exc)}
        return {
            "ok": True,
            "plate": read.plate,
            "confidence": read.confidence,
            "is_foreign": bool(getattr(read, "is_foreign", False)),
            "country_code": getattr(read, "country_code", "TR"),
        }

    # ------------------------------------------------------------- processor
    def _process_loop(self) -> None:
        last_id = -1
        prev_thumb = None
        motion_until = 0.0
        warmup_until = time.monotonic() + 8.0
        last_probe_at = 0.0
        use_motion_gate = self.kind in ("stream", "webcam")
        next_sleep = config.PROCESS_INTERVAL
        while not self._stop.is_set():
            self._sleep(next_sleep)
            next_sleep = config.PROCESS_INTERVAL
            try:
                if not self.lpr_enabled() or not self.anpr.ocr_available:
                    continue
                with self._frame_lock:
                    fid = self._frame_id
                    frame = None if self._frame is None else self._frame.copy()
                if frame is None or fid == last_id:
                    continue
                last_id = fid
                now_m = time.monotonic()
                if use_motion_gate and cv2 is not None:
                    h = frame.shape[0]
                    y1, y2 = int(h * 0.12), int(h * 0.92)
                    band = frame[y1:y2, :] if y2 > y1 else frame
                    gray = cv2.cvtColor(cv2.resize(band, (160, 90)), cv2.COLOR_BGR2GRAY)
                    thumb = cv2.GaussianBlur(gray, (5, 5), 0)
                    if prev_thumb is not None:
                        diff_img = cv2.absdiff(thumb, prev_thumb)
                        mean_diff = float(diff_img.mean())
                        max_diff = float(diff_img.max())
                        if mean_diff >= 1.5 or max_diff >= 24.0:
                            motion_until = now_m + 5.0
                    prev_thumb = thumb
                    if now_m <= warmup_until:
                        pass
                    elif now_m <= motion_until:
                        pass
                    elif (now_m - last_probe_at) >= 2.5:
                        last_probe_at = now_m
                    else:
                        self._votes.clear()
                        self._reads.clear()
                        continue
                self._last_read_attempt_at = datetime.now().isoformat(timespec="seconds")
                result = self.anpr.read(frame)
                if result is None:
                    self._votes.append("")
                    continue
                if use_motion_gate:
                    motion_until = max(motion_until, time.monotonic() + 3.0)
                self._votes.append(result.plate)
                prev = self._reads.get(result.plate)
                if prev is None or result.confidence >= prev.confidence:
                    self._reads[result.plate] = result
                plate, votes = Counter(v for v in self._votes if v).most_common(1)[0]
                if votes < config.PLATE_MIN_VOTES:
                    next_sleep = min(config.PROCESS_INTERVAL, 0.12)
                    continue
                # Aynı araç kadrajda dururken sürekli tetiklemeyi engelle (asıl cooldown servis katmanında)
                now = time.time()
                if self._last_emitted and self._last_emitted[0] == plate and now - self._last_emitted[1] < 10:
                    continue
                best = self._reads.get(plate, result)
                self._last_emitted = (plate, now)
                self._votes.clear()
                self._reads.clear()
                self.last_plate = {
                    "plate": best.plate,
                    "confidence": best.confidence,
                    "at": datetime.now().isoformat(timespec="seconds"),
                }
                self._invoke_on_plate(best, frame, ignore_cooldown=False)
            except Exception as exc:  # noqa: BLE001
                log.exception("[%s] kare işleme döngüsü hatası: %s", self.gate, exc)


class CameraManager:
    def __init__(self, anpr: ANPREngine, on_plate: PlateCallback, lpr_enabled: Callable[[], bool]) -> None:
        self.anpr = anpr
        self.on_plate = on_plate
        self.lpr_enabled = lpr_enabled
        self.workers: dict[str, CameraWorker] = {}
        self._lock = threading.Lock()

    def start(self, sources: dict[str, str], snapshot_only_channels: set[str] | None = None) -> None:
        self.update_sources(sources, snapshot_only_channels=snapshot_only_channels)

    def _restart(self, gate: str, source: str, snapshot_only: bool = False) -> None:
        old = self.workers.pop(gate, None)
        if old:
            old.stop()
        if snapshot_only and resolve_source(gate, source)[0] == "disabled":
            return
        worker = CameraWorker(gate, source, self.anpr, self.on_plate, self.lpr_enabled, snapshot_only=snapshot_only)
        self.workers[gate] = worker
        worker.start()
        log.info("[%s] kamera başlatıldı: %s (%s)", gate, _mask_url(source) or "-", worker.kind)

    def update_source(self, gate: str, source: str, snapshot_only: bool = False) -> None:
        with self._lock:
            current = self.workers.get(gate)
            if current and current.source == source and current.snapshot_only == snapshot_only:
                return
            self._restart(gate, source, snapshot_only=snapshot_only)

    def update_sources(self, sources: dict[str, str], snapshot_only_channels: set[str] | None = None) -> None:
        """2 aşamalı atomik güncelleme: Faz 1 paralel durdur, Faz 2 yeni kaynakları başlat."""
        snap_set = {c.upper() for c in (snapshot_only_channels or set())}
        norm_sources = {str(k).upper(): ("" if v is None else str(v)) for k, v in sources.items()}
        with self._lock:
            to_stop: list[tuple[str, CameraWorker]] = []
            stopped_sources: set[str] = set()
            for ch in list(self.workers.keys()):
                w = self.workers[ch]
                if ch not in norm_sources:
                    to_stop.append((ch, self.workers.pop(ch)))
                    continue
                new_src = norm_sources[ch]
                new_snap = ch in snap_set
                if new_snap and resolve_source(ch, new_src)[0] == "disabled":
                    to_stop.append((ch, self.workers.pop(ch)))
                elif w.source != new_src or w.snapshot_only != new_snap:
                    to_stop.append((ch, self.workers.pop(ch)))

            # Faz 1: paralel durdur ve join et
            for _ch, old in to_stop:
                if old.source:
                    stopped_sources.add(old.source)
                old.request_stop()
            for _ch, old in to_stop:
                old.join(timeout=4.0)

            has_swap = any(
                (src in stopped_sources and src != "")
                for ch, src in norm_sources.items()
                if ch not in self.workers
            )
            if to_stop and (has_swap or len(to_stop) >= 2):
                time.sleep(0.25)

            # Faz 2: yeni kaynakları başlat
            for ch, src in norm_sources.items():
                is_snap = ch in snap_set
                if is_snap and resolve_source(ch, src)[0] == "disabled":
                    continue
                if ch in self.workers:
                    continue
                worker = CameraWorker(ch, src, self.anpr, self.on_plate, self.lpr_enabled, snapshot_only=is_snap)
                self.workers[ch] = worker
                worker.start()
                log.info("[%s] kamera başlatıldı: %s (%s)", ch, _mask_url(src) or "-", worker.kind)

    def stop_all(self) -> None:
        with self._lock:
            for w in self.workers.values():
                w.stop()
            self.workers.clear()

    def get(self, gate: str) -> CameraWorker | None:
        return self.workers.get(gate.upper())

    def status(self) -> dict:
        return {g: w.status() for g, w in self.workers.items()}
