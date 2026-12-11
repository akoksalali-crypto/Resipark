"""Plaka tespiti (YOLOv8) + OCR (EasyOCR / PaddleOCR) + Türk plaka normalizasyonu.

Ağır bağımlılıklar (ultralytics, easyocr, paddleocr) isteğe bağlıdır ve tembel (lazy)
yüklenir. Kurulu değillerse sistem kamera önizleme + manuel/simülasyon modunda çalışmaya
devam eder.
"""
from __future__ import annotations

import importlib
import logging
import re
import shutil
import subprocess
import sys
import threading
import time
from dataclasses import dataclass
from pathlib import Path

import config

log = logging.getLogger("smartpark.anpr")

try:
    import cv2  # type: ignore
    import numpy as np  # type: ignore
except ImportError:  # pragma: no cover
    cv2 = None
    np = None

# ---------------------------------------------------------------------------
# Türk plaka normalizasyonu
# ---------------------------------------------------------------------------
PLATE_REGEX = re.compile(r"^(0[1-9]|[1-7][0-9]|8[01])[A-Z]{1,3}\d{2,4}$")
_DATE_RE = re.compile(r"\b20\d{2}[-/.]\d{1,2}[-/.]\d{1,2}\b")
_TIME_RE = re.compile(r"\b\d{1,2}:\d{2}(:\d{2})?\b")

_TR_CHAR_MAP = str.maketrans({"İ": "I", "I": "I", "ı": "I", "Ö": "O", "Ü": "U", "Ş": "S", "Ç": "C", "Ğ": "G"})

# Rakam beklenen konumlarda harf -> rakam
_TO_DIGIT_PROVINCE = {"O": "0", "Q": "0", "D": "0", "I": "1", "L": "1", "B": "8", "Z": "2", "S": "5", "G": "6"}
_TO_DIGIT_TAIL = {"O": "0", "Q": "0", "D": "0", "S": "5", "Z": "2", "I": "1", "L": "1", "B": "8", "G": "6", "T": "7"}
# Harf beklenen konumlarda rakam -> harf
_TO_LETTER = {"0": "O", "1": "I", "8": "B", "5": "S", "2": "Z", "6": "G", "4": "A", "7": "T"}

# Resmi Türk plaka harf/rakam kombinasyonları (harf sayısı -> izin verilen rakam sayıları)
_PREFERRED_COMBOS = {1: (4,), 2: (3, 4), 3: (2, 3)}

# Yabancı ülke plaka tespiti (AB / komşu ülkeler)
_FOREIGN_STRIP_UNAMBIGUOUS = {
    "D", "DE", "BG", "GR", "GE", "AZ", "NL", "F", "GB", "UK", "RO", "UA", "PL",
    "CH", "E", "P", "DK", "CZ", "SK", "HR", "SLO", "SRB", "BIH", "MK", "NMK", "AL",
    "MD", "BY", "RU", "RUS", "KZ", "UZ", "ARM", "AM", "IRQ", "IR", "SYR", "KSA", "UAE",
    "IRL", "FIN", "EST", "LV", "LT", "CY", "MNE", "USA", "EU", "TR",
}
_REGION_TO_CODE: dict[str, str] = {
    "Albania": "AL", "Andorra": "AND", "Argentina": "RA", "Armenia": "AM",
    "Australia": "AUS", "Austria": "A", "Azerbaijan": "AZ", "Bahrain": "BRN",
    "Belarus": "BY", "Belgium": "B", "Bosnia and Herzegovina": "BIH", "Brazil": "BR",
    "Bulgaria": "BG", "Cambodia": "KH", "Canada": "CDN", "Croatia": "HR",
    "Cyprus": "CY", "Czech Republic": "CZ", "Denmark": "DK", "Estonia": "EST",
    "Finland": "FIN", "France": "F", "Georgia": "GE", "Germany": "D",
    "Gibraltar": "GBZ", "Greece": "GR", "Guernsey": "GBG", "Hungary": "H",
    "Iceland": "IS", "Indonesia": "RI", "Ireland": "IRL", "Israel": "IL",
    "Italy": "I", "Latvia": "LV", "Liechtenstein": "FL", "Lithuania": "LT",
    "Luxembourg": "L", "Malaysia": "MAL", "Malta": "M", "Mexico": "MEX",
    "Moldova": "MD", "Monaco": "MC", "Montenegro": "MNE", "Netherlands": "NL",
    "New Zealand": "NZ", "North Macedonia": "NMK", "Norway": "N", "Poland": "PL",
    "Portugal": "P", "Qatar": "Q", "Romania": "RO", "San Marino": "RSM",
    "Serbia": "SRB", "Singapore": "SGP", "Slovakia": "SK", "Slovenia": "SLO",
    "Spain": "E", "Sweden": "S", "Switzerland": "CH", "Thailand": "T",
    "Turkey": "TR", "Ukraine": "UA", "United Kingdom": "UK", "United States": "USA",
    "Vietnam": "VN",
}


def region_to_country_code(region: str | None) -> str | None:
    return _REGION_TO_CODE.get((region or "").strip())


def extract_foreign_country_code(raw: str | None) -> str | None:
    """'D EF NY 036' veya 'BG CB 4521 KT' gibi ham metinden ilk ulus kodunu çıkarır."""
    upper = (raw or "").translate(_TR_CHAR_MAP).upper()
    tokens = [clean_text(t) for t in re.split(r"[\s\-]+", upper) if clean_text(t)]
    if len(tokens) >= 2 and tokens[0] in _FOREIGN_STRIP_UNAMBIGUOUS and tokens[0] not in ("TR", "EU"):
        tok = tokens[0]
        if tok == "DE":
            return "D"
        if tok == "GB":
            return "UK"
        return tok
    return None
_FOREIGN_STRIP_AMBIGUOUS = {"A", "B", "H", "I", "N", "S"}
_FOREIGN_NOISE_PREFIXES = (
    "CAM", "CH", "IPC", "DVR", "NVR", "REC", "FPS", "NET", "WIFI", "HTTP",
    "RTSP", "TEST", "DEMO", "MODEL", "SN", "VER", "REV", "FHD", "UHD", "HD",
    "ITRI", "TRI", "CAMERA", "VIDEO", "FRAME", "CHANNEL", "SMART", "STREAM",
    "IPCAM", "INPUT", "OUTPUT", "GATE", "EXIT", "ENTRY",
)
_FOREIGN_PATTERNS = (
    re.compile(r"^[A-Z]{1,5}\d{2,5}[A-Z]{0,3}$"),
    re.compile(r"^\d{1,3}[A-Z]{1,3}\d{2,4}[A-Z]{0,2}$"),
    re.compile(r"^[A-Z]\d{3}[A-Z]{2}\d{2,3}$"),
    re.compile(r"^[A-Z]{2}\d{2}[A-Z]{3}$"),
)


def clean_text(raw: str) -> str:
    text = (raw or "").translate(_TR_CHAR_MAP).upper()
    return re.sub(r"[^A-Z0-9]", "", text)


def _convert(segment: str, mapping: dict[str, str], want_digit: bool) -> tuple[str, int] | None:
    out = []
    changes = 0
    for ch in segment:
        ok = ch.isdigit() if want_digit else ch.isalpha()
        if ok:
            out.append(ch)
        elif ch in mapping:
            out.append(mapping[ch])
            changes += 1
        else:
            return None
    return "".join(out), changes


def _candidates(text: str) -> list[tuple[int, int, str]]:
    """(düzeltme_sayısı, tercih_cezası, plaka) adayları."""
    results: list[tuple[int, int, str]] = []
    if len(text) < 5 or len(text) > 9:
        return results
    province = _convert(text[:2], _TO_DIGIT_PROVINCE, want_digit=True)
    if province is None:
        return results
    prov, prov_changes = province
    rest = text[2:]
    for letters_len in (1, 2, 3):
        digits_len = len(rest) - letters_len
        if digits_len < 2 or digits_len > 4:
            continue
        if not any(ch.isalpha() for ch in rest[:letters_len]):
            continue
        letters = _convert(rest[:letters_len], _TO_LETTER, want_digit=False)
        digits = _convert(rest[letters_len:], _TO_DIGIT_TAIL, want_digit=True)
        if letters is None or digits is None:
            continue
        total_changes = prov_changes + letters[1] + digits[1]
        if total_changes > 2:
            continue
        plate = prov + letters[0] + digits[0]
        if not PLATE_REGEX.match(plate):
            continue
        penalty = 0 if digits_len in _PREFERRED_COMBOS[letters_len] else 1
        results.append((total_changes, penalty, plate))
    return results


def normalize_plate(raw: str) -> str | None:
    """Ham OCR metnini `34ABC123` biçimine normalize eder, geçersizse None döner."""
    raw_str = raw or ""
    if _DATE_RE.search(raw_str) or _TIME_RE.search(raw_str):
        return None
    text = clean_text(raw_str)
    if not text or not any(ch.isalpha() for ch in text):
        return None
    variants = [text]
    if text.startswith("TR") and len(text) > 7:
        variants.append(text[2:])  # mavi şeritteki "TR" ibaresi
    if len(text) > 9:
        # Kenarlardaki gürültüyü kırp: her 5-9 uzunluklu alt dizgeyi dene
        for size in range(9, 4, -1):
            for start in range(0, len(text) - size + 1):
                variants.append(text[start : start + size])
    best: tuple[int, int, int, str] | None = None
    for idx, variant in enumerate(variants):
        for changes, penalty, plate in _candidates(variant):
            key = (changes + (1 if idx else 0), penalty, -len(plate), plate)
            if best is None or key < best:
                best = key
    return best[3] if best else None


def is_valid_plate(plate: str) -> bool:
    return bool(PLATE_REGEX.match(plate or ""))


def _is_valid_foreign_token(cleaned: str) -> bool:
    if len(cleaned) < 5 or len(cleaned) > 10:
        return False
    if not any(ch.isalpha() for ch in cleaned):
        return False
    if sum(1 for ch in cleaned if ch.isdigit()) < 2:
        return False
    if any(cleaned.startswith(p) and cleaned[len(p) :].isdigit() for p in _FOREIGN_NOISE_PREFIXES):
        return False
    return any(pat.match(cleaned) for pat in _FOREIGN_PATTERNS)


def normalize_foreign_plate(raw: str) -> str | None:
    """Türk formatına uymayan AB/komşu ülke plakalarını normalize eder, gürültüyse None döner."""
    raw_str = raw or ""
    if _DATE_RE.search(raw_str) or _TIME_RE.search(raw_str):
        return None
    upper = raw_str.translate(_TR_CHAR_MAP).upper()
    raw_tokens = [clean_text(t) for t in re.split(r"[\s\-]+", upper) if clean_text(t)]
    full_cleaned = "".join(raw_tokens) if raw_tokens else clean_text(upper)

    # Türk plaka formatına uyuyorsa yabancı olarak sınıflandırma (kısmi alt-dize dilimleme hariç)
    if _candidates(full_cleaned):
        return None
    if len(raw_tokens) >= 2 and raw_tokens[0] == "TR" and _candidates("".join(raw_tokens[1:])):
        return None

    candidates: list[str] = []
    if len(raw_tokens) >= 2 and raw_tokens[0] in _FOREIGN_STRIP_UNAMBIGUOUS:
        stripped = "".join(raw_tokens[1:])
        if len(stripped) >= 5:
            candidates.append(stripped)
        candidates.append(full_cleaned)
    elif len(raw_tokens) >= 2 and raw_tokens[0] in _FOREIGN_STRIP_AMBIGUOUS:
        candidates.append(full_cleaned)
        stripped = "".join(raw_tokens[1:])
        if len(stripped) >= 5:
            candidates.append(stripped)
    else:
        candidates.append(full_cleaned)

    for cand in candidates:
        if _candidates(cand):
            continue
        if _is_valid_foreign_token(cand):
            return cand
    return None


def normalize_manual_plate(raw: str, allow_foreign: bool = True) -> str | None:
    """Manuel giriş için Türk veya yabancı/özel plakayı normalize eder."""
    raw_str = (raw or "").strip()
    if not raw_str:
        return None
    cleaned = clean_text(raw_str)
    if is_valid_plate(cleaned):
        return cleaned
    if cleaned.startswith("TR") and is_valid_plate(cleaned[2:]):
        return cleaned[2:]
    if not allow_foreign:
        return normalize_plate(raw_str)
    foreign = normalize_foreign_plate(raw_str)
    if foreign is not None:
        return foreign
    upper = raw_str.translate(_TR_CHAR_MAP).upper()
    tokens = [clean_text(t) for t in re.split(r"[\s\-]+", upper) if clean_text(t)]
    if len(tokens) >= 2 and tokens[0] in _FOREIGN_STRIP_UNAMBIGUOUS and tokens[0] != "TR":
        stripped = "".join(tokens[1:])
        if 3 <= len(stripped) <= 16:
            return stripped
    if 3 <= len(cleaned) <= 16:
        return cleaned
    return None


def format_plate(plate: str) -> str:
    """34ABC123 -> '34 ABC 123' (görüntüleme için)."""
    m = re.match(r"^(\d{2})([A-Z]{1,3})(\d{2,4})$", plate or "")
    return f"{m.group(1)} {m.group(2)} {m.group(3)}" if m else (plate or "")


# ---------------------------------------------------------------------------
# Tespit + OCR motoru
# ---------------------------------------------------------------------------
@dataclass
class PlateRead:
    plate: str
    raw_text: str
    confidence: float
    bbox: tuple[int, int, int, int] | None = None
    is_foreign: bool = False
    country_code: str = "TR"


class ANPREngine:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._infer_lock = threading.Lock()
        self._loaded = False
        self._loading = False
        self._yolo = None
        self._detector_kind = "OpenCV-Kontur"
        self._ocr = None
        self._ocr_kind = "none"
        self.allow_foreign_plates = True
        self.status_message = "Yüklenmedi"
        self._auto_install_attempted = False
        self._yolo_missing_pkg = False
        self._ocr_missing_pkg = False
        self._neg_blue_cache: dict[tuple[int, int, int, int, int, int], tuple[float, object]] = {}
        self._last_fast_region: tuple[str, float] | None = None

    # -------------------------- yükleme --------------------------
    @property
    def ocr_available(self) -> bool:
        return self._ocr is not None

    @property
    def detector_name(self) -> str:
        return self._detector_kind if self._yolo is not None else "OpenCV-Kontur"

    def info(self) -> dict:
        return {
            "loaded": self._loaded,
            "ocr_engine": self._ocr_kind,
            "ocr_available": self.ocr_available,
            "detector": self.detector_name,
            "foreign_plates_enabled": self.allow_foreign_plates,
            "message": self.status_message,
        }

    def _can_auto_install(self) -> bool:
        return bool(
            config.ANPR_AUTO_INSTALL
            and not config.IS_FROZEN
            and not self._auto_install_attempted
            and config.REQUIREMENTS_AI_PATH.is_file()
        )

    @staticmethod
    def _tail_output(stdout: str | None, stderr: str | None, max_lines: int = 8) -> str:
        combined = "\n".join(part.strip() for part in (stderr, stdout) if part and part.strip())
        if not combined:
            return "ayrıntı yok"
        lines = [ln.strip() for ln in combined.splitlines() if ln.strip()]
        return " | ".join(lines[-max_lines:])

    def _auto_install_ai_deps(self) -> bool:
        """Eksik ANPR/OCR bağımlılıklarını requirements-ai.txt üzerinden otomatik kurar."""
        self._auto_install_attempted = True
        self.status_message = "ANPR/OCR paketleri otomatik kuruluyor..."
        commands: list[list[str]] = [
            [sys.executable, "-m", "pip", "install", "-r", str(config.REQUIREMENTS_AI_PATH)]
        ]
        if config.OCR_ENGINE == "paddle":
            commands.append([sys.executable, "-m", "pip", "install", "paddlepaddle>=2.6", "paddleocr>=2.7"])

        log.info("ANPR: Eksik AI/OCR bağımlılıkları otomatik kuruluyor (%s)...", config.REQUIREMENTS_AI_PATH)
        ok = True
        try:
            for cmd in commands:
                res = subprocess.run(cmd, capture_output=True, text=True, timeout=900, check=False)
                if res.returncode != 0:
                    ok = False
                    detail = self._tail_output(res.stdout, res.stderr)
                    py_hint = (
                        " (Not: Python 3.13+ için hazır tekerlek yoksa Python 3.11/3.12 önerilir.)"
                        if sys.version_info >= (3, 13)
                        else ""
                    )
                    log.warning(
                        "ANPR: Otomatik paket kurulumu başarısız oldu (kod=%s): %s%s",
                        res.returncode,
                        detail,
                        py_hint,
                    )
                    break
        except (subprocess.SubprocessError, OSError) as exc:
            ok = False
            py_hint = (
                " (Not: Python 3.13+ için hazır tekerlek yoksa Python 3.11/3.12 önerilir.)"
                if sys.version_info >= (3, 13)
                else ""
            )
            log.warning("ANPR: Otomatik paket kurulumu çalıştırılamadı: %s%s", exc, py_hint)
        finally:
            importlib.invalidate_caches()

        if ok:
            log.info("ANPR: AI/OCR bağımlılıkları başarıyla kuruldu; motorlar yeniden yükleniyor.")
        return ok

    def load(self) -> None:
        with self._lock:
            if self._loaded or self._loading:
                return
            self._loading = True
        try:
            can_auto = self._can_auto_install()
            self._load_detector(quiet_missing=can_auto)
            self._load_ocr(quiet_missing=can_auto)
            if can_auto and (self._yolo_missing_pkg or self._ocr_missing_pkg):
                self._auto_install_ai_deps()
                if self._yolo is None:
                    self._load_detector(quiet_missing=False)
                if not self.ocr_available:
                    self._load_ocr(quiet_missing=False)
        finally:
            self._loaded = True
            self._loading = False
            self.status_message = (
                f"Hazır ({self.detector_name} + {self._ocr_kind})"
                if self.ocr_available
                else "OCR kullanılamıyor - yalnızca manuel/simülasyon modu"
            )
            log.info("ANPR: %s", self.status_message)

    def load_async(self) -> None:
        threading.Thread(target=self.load, name="anpr-loader", daemon=True).start()

    def _load_detector(self, *, quiet_missing: bool = False) -> None:
        self._yolo_missing_pkg = False
        path = Path(config.YOLO_MODEL_PATH)
        if not path.exists():
            log.warning("YOLO plaka modeli bulunamadı (%s); OpenCV kontur tespiti kullanılacak.", path)
            return
        try:
            from ultralytics import YOLO  # type: ignore

            ov_dir = path.with_name(f"{path.stem}_openvino_model")
            if ov_dir.is_dir():
                try:
                    import openvino  # noqa: F401  # type: ignore

                    self._yolo = YOLO(str(ov_dir), task="detect")
                    self._detector_kind = "YOLOv8-OpenVINO"
                    log.info("YOLOv8 OpenVINO plaka modeli yüklendi: %s", ov_dir)
                    return
                except Exception as ov_exc:  # noqa: BLE001
                    log.warning("OpenVINO modeli yüklenemedi (%s); standart .pt kullanılacak.", ov_exc)

            self._yolo = YOLO(str(path))
            self._detector_kind = "YOLOv8"
            log.info("YOLOv8 plaka modeli yüklendi: %s", path)
        except ModuleNotFoundError as exc:
            self._yolo_missing_pkg = True
            self._yolo = None
            self._detector_kind = "OpenCV-Kontur"
            if not quiet_missing:
                log.warning("YOLOv8 yüklenemedi (%s); OpenCV kontur tespiti kullanılacak.", exc)
        except Exception as exc:  # noqa: BLE001
            log.warning("YOLOv8 yüklenemedi (%s); OpenCV kontur tespiti kullanılacak.", exc)
            self._yolo = None
            self._detector_kind = "OpenCV-Kontur"

    def _load_ocr(self, *, quiet_missing: bool = False) -> None:
        self._ocr_missing_pkg = False
        kind = config.OCR_ENGINE
        if kind == "none" or cv2 is None:
            return
        saw_missing_pkg = False
        order = [kind] + [k for k in ("fast_plate_ocr", "easyocr", "paddle") if k != kind]
        for engine in order:
            try:
                if engine == "fast_plate_ocr":
                    from fast_plate_ocr import LicensePlateRecognizer  # type: ignore

                    device = "auto" if config.OCR_USE_GPU else "cpu"
                    bundled_fpo = config.BUNDLED_MODELS_DIR / "fast_plate_ocr" / "cct-s-v2-global-model"
                    onnx_p = bundled_fpo / "cct_s_v2_global.onnx"
                    cfg_p = bundled_fpo / "cct_s_v2_global_plate_config.yaml"
                    if onnx_p.is_file() and cfg_p.is_file():
                        self._ocr = LicensePlateRecognizer(
                            onnx_model_path=str(onnx_p),
                            plate_config_path=str(cfg_p),
                            device=device,
                        )
                    else:
                        self._ocr = LicensePlateRecognizer("cct-s-v2-global-model", device=device)
                    self._ocr_kind = "fast_plate_ocr"
                    return
                if engine == "easyocr":
                    import easyocr  # type: ignore

                    model_dir = config.MODELS_DIR / "easyocr"
                    model_dir.mkdir(parents=True, exist_ok=True)
                    bundled_easyocr = config.BUNDLED_MODELS_DIR / "easyocr"
                    if bundled_easyocr.is_dir():
                        for src_pth in bundled_easyocr.glob("*.pth"):
                            dst_pth = model_dir / src_pth.name
                            if not dst_pth.exists():
                                shutil.copy2(src_pth, dst_pth)
                    offline_ready = (model_dir / "craft_mlt_25k.pth").exists() and (
                        model_dir / "english_g2.pth"
                    ).exists()
                    self._ocr = easyocr.Reader(
                        ["en"],
                        gpu=config.OCR_USE_GPU,
                        model_storage_directory=str(model_dir),
                        download_enabled=not offline_ready,
                        verbose=False,
                    )
                    self._ocr_kind = "easyocr"
                    return
                if engine == "paddle":
                    from paddleocr import PaddleOCR  # type: ignore

                    try:
                        self._ocr = PaddleOCR(use_angle_cls=True, lang="en", show_log=False)
                    except Exception:  # PaddleOCR 3.x farklı argümanlar kullanır
                        self._ocr = PaddleOCR(lang="en")
                    self._ocr_kind = "paddle"
                    return
            except ModuleNotFoundError as exc:
                saw_missing_pkg = True
                if not quiet_missing:
                    log.warning("OCR motoru '%s' yüklenemedi: %s", engine, exc)
            except Exception as exc:  # noqa: BLE001
                log.warning("OCR motoru '%s' yüklenemedi: %s", engine, exc)
        self._ocr = None
        self._ocr_kind = "none"
        self._ocr_missing_pkg = saw_missing_pkg

    # -------------------------- tespit --------------------------
    def detect_plates(self, frame) -> list[tuple[int, int, int, int, float]]:
        if cv2 is None or frame is None:
            return []
        h, w = frame.shape[:2]
        boxes: list[tuple[int, int, int, int, float]] = []
        if self._yolo is not None:
            try:
                yolo_conf = min(config.YOLO_CONFIDENCE, 0.12)
                results = self._yolo.predict(frame, conf=yolo_conf, verbose=False)
                for res in results:
                    for b in res.boxes:
                        x1, y1, x2, y2 = (int(v) for v in b.xyxy[0].tolist())
                        if (y1 + y2) * 0.5 < h * 0.08:
                            continue  # Üst kamera OSD zaman/isim şeridini atla
                        pad_x = max(4, int((x2 - x1) * 0.04))
                        pad_y = max(4, int((y2 - y1) * 0.06))
                        boxes.append(
                            (
                                max(0, x1 - pad_x),
                                max(0, y1 - pad_y),
                                min(w, x2 + pad_x),
                                min(h, y2 + pad_y),
                                float(b.conf[0]),
                            )
                        )
            except Exception as exc:  # noqa: BLE001
                log.debug("YOLO tahmin hatası: %s", exc)
        else:
            boxes = self._contour_candidates(frame)
        boxes.sort(key=lambda b: b[4], reverse=True)
        return boxes[:3]

    @staticmethod
    def _blue_tr_candidates(frame) -> list[tuple[int, int, int, int, float]]:
        """Mavi TR/AB şeridine göre plaka gövdesini doğrulayıp 2 veya 1 satırlı aday üretir."""
        if cv2 is None or np is None or frame is None:
            return []
        h, w = frame.shape[:2]
        hsv = cv2.cvtColor(frame, cv2.COLOR_BGR2HSV)
        mask = cv2.inRange(hsv, np.array([95, 75, 45]), np.array([135, 255, 255]))
        # Üst/alt kamera OSD şeritlerini hariç tut
        mask[: int(h * 0.12), :] = 0
        mask[int(h * 0.92) :, :] = 0
        contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        strips: list[tuple[int, int, int, int]] = []
        for c in contours:
            x, y, bw, bh = cv2.boundingRect(c)
            if bh < 18 or bw < 4:
                continue
            ratio = bw / float(bh)
            if not (0.18 <= ratio <= 0.85 and (bw * bh) / float(w * h) >= 0.00015):
                continue
            fill_ratio = cv2.contourArea(c) / float(bw * bh)
            if fill_ratio < 0.55:
                continue
            # Şeridin hemen sağındaki plaka gövdesinde parlak zemin + koyu yazı kontrastını doğrula
            bx1 = min(w - 1, x + bw)
            bx2 = min(w, x + int(bw * 5.2))
            by1 = max(0, y - int(bh * 0.1))
            by2 = min(h, y + int(bh * 1.1))
            if bx2 - bx1 < 24 or by2 - by1 < 16:
                continue
            if float(mask[by1:by2, bx1:bx2].mean()) > 90.0:
                continue
            body = hsv[by1:by2, bx1:bx2]
            body_v = body[:, :, 2]
            p90 = float(np.percentile(body_v, 90))
            p15 = float(np.percentile(body_v, 15))
            if p90 < 120.0 or p15 > 145.0 or (p90 - p15) < 50.0:
                continue
            white_bg = float(((body[:, :, 1] < 80) & (body_v > 120)).mean())
            if white_bg < 0.22:
                continue
            strips.append((x, y, bw, bh))
        strips.sort(key=lambda s: s[3], reverse=True)

        candidates: list[tuple[int, int, int, int, float]] = []
        for x, y, bw, bh in strips[:2]:
            y1 = max(0, y - int(bh * 0.14))
            y2 = min(h, y + int(bh * 1.14))
            x1 = max(0, x - int(bw * 0.15))
            # 2 satırlı kare motosiklet plakası genişliği + tek satırlı otomobil plakası genişliği
            x2_square = min(w, x + int(bw * 6.0))
            x2_wide = min(w, x + int(bw * 11.5))
            if x2_square - x1 >= 30 and y2 - y1 >= 24:
                candidates.append((x1, y1, x2_square, y2, 0.7))
            if x2_wide - x1 >= 50 and x2_wide > x2_square + 20:
                candidates.append((x1, y1, x2_wide, y2, 0.5))
        return candidates[:2]

    @staticmethod
    def _contour_candidates(frame) -> list[tuple[int, int, int, int, float]]:
        h, w = frame.shape[:2]
        gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
        gray = cv2.bilateralFilter(gray, 11, 17, 17)
        edges = cv2.Canny(gray, 30, 200)
        contours, _ = cv2.findContours(edges, cv2.RETR_TREE, cv2.CHAIN_APPROX_SIMPLE)
        contours = sorted(contours, key=cv2.contourArea, reverse=True)[:40]
        found = []
        for c in contours:
            x, y, cw, ch = cv2.boundingRect(c)
            if ch == 0:
                continue
            yc = y + ch / 2.0
            # Üst (%12) ve alt (%8) kamera OSD tarih/saat şeritlerini dışla
            if yc < h * 0.12 or yc > h * 0.92:
                continue
            ratio = cw / ch
            area_ratio = (cw * ch) / float(w * h)
            if 1.15 <= ratio <= 6.5 and 0.002 <= area_ratio <= 0.25:
                target_ratio = 1.6 if ratio < 2.2 else 4.7
                score = 1.0 - abs(ratio - target_ratio) / target_ratio
                pad_x, pad_y = int(cw * 0.04), int(ch * 0.12)
                found.append(
                    (max(0, x - pad_x), max(0, y - pad_y), min(w, x + cw + pad_x), min(h, y + ch + pad_y), score)
                )
        return found

    # -------------------------- OCR --------------------------
    @staticmethod
    def _upscale_crop(crop):
        h, w = crop.shape[:2]
        if h <= 0 or w <= 0:
            return crop
        # 2 satırlı kare plakalarda her satır yüksekliği yarıya düştüğü için daha fazla büyüt;
        # çok büyük yakın çekimleri de hız için üst sınırda tut.
        is_square = (w / float(h)) < 2.4
        target_h = 130.0 if is_square else 64.0
        max_h = 150.0 if is_square else 110.0
        if h < target_h:
            scale = target_h / float(h)
            return cv2.resize(crop, None, fx=scale, fy=scale, interpolation=cv2.INTER_CUBIC)
        if h > max_h:
            scale = max_h / float(h)
            return cv2.resize(crop, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA)
        return crop

    @staticmethod
    def _has_colored_seal(crop) -> bool:
        """Alman/AB plakalarındaki renkli TÜV/eyalet mührünün varlığını hızlıca kontrol eder."""
        if cv2 is None or np is None or crop is None or crop.size == 0:
            return False
        h, w = crop.shape[:2]
        if h < 12 or w < 30:
            return False
        x1, x2 = int(w * 0.18), int(w * 0.72)
        y1, y2 = int(h * 0.12), int(h * 0.88)
        if x2 <= x1 or y2 <= y1:
            return False
        roi = crop[y1:y2, x1:x2]
        hsv = cv2.cvtColor(roi, cv2.COLOR_BGR2HSV)
        ratio = float(((hsv[:, :, 1] > 65) & (hsv[:, :, 2] > 70)).mean())
        return 0.008 <= ratio <= 0.28

    @staticmethod
    def _prep_seal_clean(crop):
        """Renkli TÜV/eyalet mührünü ve orta gri armaları beyazlatıp sadece siyah harfleri korur."""
        if cv2 is None or np is None or crop is None or crop.size == 0:
            return crop
        w = crop.shape[1]
        hsv = cv2.cvtColor(crop, cv2.COLOR_BGR2HSV)
        out = crop.copy()
        seal_mask = (hsv[:, :, 1] > 55) & (hsv[:, :, 2] > 65)
        seal_mask[:, : int(w * 0.13)] = False
        out[seal_mask] = (245, 245, 245)
        gray = cv2.cvtColor(out, cv2.COLOR_BGR2GRAY)
        inner = gray[:, int(w * 0.13) :]
        if inner.size > 0:
            p15 = float(np.percentile(inner, 15))
            p85 = float(np.percentile(inner, 85))
            if (p85 - p15) > 40.0:
                thr = min(155.0, p15 + (p85 - p15) * 0.44)
                gray = np.where(gray > thr, 250, gray).astype(np.uint8)
        return cv2.cvtColor(gray, cv2.COLOR_GRAY2BGR)

    @staticmethod
    def _prep_crop(crop):
        crop = ANPREngine._upscale_crop(crop)
        gray = cv2.cvtColor(crop, cv2.COLOR_BGR2GRAY)
        clahe = cv2.createCLAHE(clipLimit=2.0, tileGridSize=(8, 8))
        gray = clahe.apply(gray)
        return cv2.cvtColor(gray, cv2.COLOR_GRAY2BGR)

    def _ocr_image(self, image) -> list[tuple[str, float, float, float, float]]:
        """(metin, güven, x, y_merkez, yükseklik) listesi."""
        out: list[tuple[str, float, float, float, float]] = []
        self._last_fast_region = None
        if self._ocr is None:
            return out
        if self._ocr_kind == "fast_plate_ocr":
            rgb = (
                cv2.cvtColor(image, cv2.COLOR_BGR2RGB)
                if cv2 is not None and getattr(image, "ndim", 0) == 3 and image.shape[2] >= 3
                else image
            )
            preds = self._ocr.run(rgb, return_confidence=True)
            for pred in preds or []:
                raw_plate = getattr(pred, "plate", "") if not isinstance(pred, str) else pred
                plate_txt = raw_plate.replace("_", "").strip()
                if not plate_txt:
                    continue
                probs = getattr(pred, "char_probs", None)
                if probs is not None and len(probs) > 0:
                    valid_probs = [float(p) for p in probs[: max(1, len(plate_txt))]]
                    conf = sum(valid_probs) / len(valid_probs)
                else:
                    conf = 0.85
                reg = region_to_country_code(getattr(pred, "region", None))
                rprob = float(getattr(pred, "region_prob", 0.0) or 0.0)
                if reg and rprob >= 0.45:
                    if self._last_fast_region is None or rprob > self._last_fast_region[1]:
                        self._last_fast_region = (reg, rprob)
                out.append((plate_txt, conf, 0.0, 20.0, 40.0))
        elif self._ocr_kind == "easyocr":
            res = self._ocr.readtext(image, allowlist="ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ", detail=1, paragraph=False)
            for box, txt, conf in res:
                xs = [float(p[0]) for p in box]
                ys = [float(p[1]) for p in box]
                out.append((txt, float(conf), min(xs), (min(ys) + max(ys)) / 2.0, max(1.0, max(ys) - min(ys))))
        elif self._ocr_kind == "paddle":
            try:
                res = self._ocr.ocr(image, cls=True)
                for line in (res or [[]])[0] or []:
                    box, (txt, conf) = line[0], line[1]
                    xs = [float(p[0]) for p in box]
                    ys = [float(p[1]) for p in box]
                    out.append((txt, float(conf), min(xs), (min(ys) + max(ys)) / 2.0, max(1.0, max(ys) - min(ys))))
            except TypeError:
                res = self._ocr.predict(image)
                for item in res or []:
                    data = item if isinstance(item, dict) else getattr(item, "json", {}).get("res", {})
                    texts = data.get("rec_texts", [])
                    scores = data.get("rec_scores", [])
                    polys = data.get("rec_polys", data.get("dt_polys", [None] * len(texts)))
                    for i, txt in enumerate(texts):
                        if polys[i] is not None:
                            xs = [float(p[0]) for p in polys[i]]
                            ys = [float(p[1]) for p in polys[i]]
                            out.append((txt, float(scores[i]), min(xs), (min(ys) + max(ys)) / 2.0, max(1.0, max(ys) - min(ys))))
                        else:
                            out.append((txt, float(scores[i]), float(i), 0.0, 20.0))
        return out

    def _read_region(self, image, allow_multiline: bool = True, allow_foreign: bool = False) -> PlateRead | None:
        parts = self._ocr_image(image)
        if not parts:
            return None
        # Yatay satırlara ayır (iki satırlı motosiklet plakalarında üst/alt satırı koru)
        lines: list[list[tuple[str, float, float, float, float]]] = []
        for part in sorted(parts, key=lambda p: (p[3], p[2])):
            placed = False
            for line in lines:
                ref = line[0]
                tol = max(12.0, min(part[4], ref[4]) * 0.45)
                if abs(part[3] - ref[3]) <= tol:
                    line.append(part)
                    placed = True
                    break
            if not placed:
                lines.append([part])

        options: list[tuple[str, float]] = [(p[0], p[1]) for p in parts]
        foreign_options: list[tuple[str, float]] = [(p[0], p[1]) for p in parts]
        line_summaries: list[tuple[float, float, str, float]] = []
        max_char_h = max((p[4] for p in parts), default=20.0)
        tr_strip_tokens = {"TR", "TRI", "TR1", "IR", "TB", "T", "R"}
        img_shape = getattr(image, "shape", None)
        img_w = float(img_shape[1]) if img_shape is not None and len(img_shape) >= 2 else 0.0

        for line in lines:
            line.sort(key=lambda p: p[2])
            joined = "".join(p[0] for p in line)
            spaced = " ".join(p[0] for p in line)
            total_chars = sum(max(1, len(clean_text(p[0]))) for p in line)
            weighted_conf = sum(p[1] * max(1, len(clean_text(p[0]))) for p in line) / max(1, total_chars)
            if len(line) > 1:
                options.append((joined, weighted_conf))
                foreign_options.append((spaced, weighted_conf))
                if clean_text(line[0][0]) in _FOREIGN_STRIP_UNAMBIGUOUS:
                    rest = line[1:]
                    rest_chars = sum(max(1, len(clean_text(p[0]))) for p in rest)
                    rest_conf = sum(p[1] * max(1, len(clean_text(p[0]))) for p in rest) / max(1, rest_chars)
                    foreign_options.append((" ".join(p[0] for p in rest), rest_conf))

            # Başta ayrık okunan mavi TR/TRI şeridi varsa onsuz satır adayını da üret (rakam içeren parçaları asla silme)
            cleaned_tokens = [(p, clean_text(p[0])) for p in line]
            non_tr = [
                (p, c)
                for idx, (p, c) in enumerate(cleaned_tokens)
                if not (
                    idx == 0
                    and not any(ch.isdigit() for ch in c)
                    and (
                        c in tr_strip_tokens
                        or (len(c) <= 3 and img_w > 0 and p[2] < img_w * 0.22 and p[4] < max_char_h * 0.62)
                    )
                )
            ]
            if non_tr and len(non_tr) < len(line):
                sub_joined = "".join(p[0] for p, _ in non_tr)
                sub_chars = sum(max(1, len(c)) for _, c in non_tr)
                sub_conf = sum(p[1] * max(1, len(c)) for p, c in non_tr) / max(1, sub_chars)
                options.append((sub_joined, sub_conf))
                row_tokens = non_tr
            else:
                row_tokens = cleaned_tokens

            row_text = "".join(c for _, c in row_tokens)
            row_h = max((p[4] for p, _ in row_tokens), default=0.0)
            row_y = sum(p[3] for p, _ in row_tokens) / max(1, len(row_tokens))
            row_x = min((p[2] for p, _ in row_tokens), default=9999.0)
            is_left_strip_artifact = (
                row_text in tr_strip_tokens
                or (
                    not any(ch.isdigit() for ch in row_text)
                    and len(row_text) <= 3
                    and row_h < max_char_h * 0.62
                    and (img_w == 0.0 or row_x < img_w * 0.24)
                )
            )
            if row_text and not is_left_strip_artifact and row_h >= max_char_h * 0.45:
                row_chars = sum(max(1, len(c)) for _, c in row_tokens)
                row_conf = sum(p[1] * max(1, len(c)) for p, c in row_tokens) / max(1, row_chars)
                line_summaries.append((row_y, row_h, row_text, row_conf))

        if allow_multiline and len(line_summaries) >= 2:
            line_summaries.sort(key=lambda item: item[0])
            for i in range(len(line_summaries)):
                y1, h1, t1, c1 = line_summaries[i]
                for j in range(i + 1, len(line_summaries)):
                    y2, h2, t2, c2 = line_summaries[j]
                    if 0 < (y2 - y1) <= max(h1, h2) * 2.5:
                        w1, w2 = max(1, len(t1)), max(1, len(t2))
                        combo_conf = (c1 * w1 + c2 * w2) / (w1 + w2)
                        options.append((t1 + t2, combo_conf))
                        foreign_options.append((f"{t1} {t2}", combo_conf))
                        if len(t1) >= 4 and t1[-1] in ("I", "1", "L"):
                            options.append((t1[:-1] + t2, combo_conf * 0.92))
                        if len(t1) >= 4 and t1[0] in ("I", "1", "L"):
                            options.append((t1[1:] + t2, combo_conf * 0.92))

        best: PlateRead | None = None
        best_score = -1.0
        for raw, conf in options:
            plate = normalize_plate(raw)
            if not plate:
                continue
            cleaned_raw = clean_text(raw)
            eff_conf = conf if (cleaned_raw == plate or cleaned_raw == f"TR{plate}") else conf * 0.82
            if best is None or eff_conf > best_score:
                best_score = eff_conf
                best = PlateRead(plate=plate, raw_text=cleaned_raw[:30], confidence=round(eff_conf, 4))
        if best is not None or not allow_foreign:
            return best

        # Türk formatında okunamayan plakalar için yabancı ülke formatı yedeği (sıkı güven eşiği)
        best_rank = -1.0
        for raw, conf in foreign_options:
            if conf < 0.60:
                continue
            fplate = normalize_foreign_plate(raw)
            if not fplate:
                continue
            cc = extract_foreign_country_code(raw)
            if not cc and self._last_fast_region and self._last_fast_region[0] != "TR":
                cc = self._last_fast_region[0]
            if not cc:
                cc = "INT"
            rank = conf * (1.0 + 0.04 * min(len(fplate), 8))
            if best is None or rank > best_rank:
                best_rank = rank
                best = PlateRead(
                    plate=fplate,
                    raw_text=clean_text(raw)[:30],
                    confidence=round(conf, 4),
                    is_foreign=True,
                    country_code=cc,
                )
        return best

    def _read_crop_best(self, crop, allow_foreign: bool = False, fast_only: bool = False) -> PlateRead | None:
        if crop is None or crop.size == 0:
            return None
        if self._ocr_kind == "fast_plate_ocr":
            result = self._read_region(crop, allow_multiline=False, allow_foreign=allow_foreign)
            if fast_only or (result is not None and result.confidence >= 0.72):
                return result
            fb_res = self._read_region(
                self._prep_crop(crop), allow_multiline=False, allow_foreign=allow_foreign
            )
            if fb_res and (result is None or fb_res.confidence > result.confidence):
                result = fb_res
            if result is None and allow_foreign and self._has_colored_seal(crop):
                seal_res = self._read_region(
                    self._prep_seal_clean(crop), allow_multiline=False, allow_foreign=True
                )
                if seal_res:
                    result = seal_res
            return result

        upscaled = self._upscale_crop(crop)
        has_seal = allow_foreign and self._has_colored_seal(upscaled)
        primary = self._prep_seal_clean(upscaled) if has_seal else self._prep_crop(upscaled)
        result = self._read_region(primary, allow_multiline=True, allow_foreign=allow_foreign)
        if fast_only:
            return result
        if result is None or result.confidence < 0.72:
            fallback_img = self._prep_crop(upscaled) if has_seal else upscaled
            fb_res = self._read_region(fallback_img, allow_multiline=True, allow_foreign=allow_foreign)
            if fb_res and (result is None or fb_res.confidence > result.confidence):
                result = fb_res
            if result is None and allow_foreign and not has_seal:
                seal_res = self._read_region(
                    self._prep_seal_clean(upscaled), allow_multiline=True, allow_foreign=True
                )
                if seal_res:
                    result = seal_res
        return result

    def read(self, frame) -> PlateRead | None:
        """Bir karede en güvenilir plakayı döndürür."""
        if not self._loaded or self._ocr is None or cv2 is None or frame is None:
            return None
        best: PlateRead | None = None
        try:
            fh, fw = frame.shape[:2]
            with self._infer_lock:
                # Yalnızca kırpılmış tek plaka görseli verildiyse doğrudan oku (YOLO yarım kırpmasın)
                if fw / float(max(fh, 1)) >= 2.5 and fh <= 220:
                    tight_res = self._read_crop_best(frame, allow_foreign=self.allow_foreign_plates)
                    if tight_res is not None and tight_res.confidence >= config.OCR_MIN_CONFIDENCE:
                        tight_res.bbox = (0, 0, fw, fh)
                        best = tight_res

                if best is None or best.confidence < config.OCR_MIN_CONFIDENCE:
                    for x1, y1, x2, y2, score in self.detect_plates(frame):
                        allow_foreign = self.allow_foreign_plates and (score >= 0.16 or self._yolo is None)
                        result = self._read_crop_best(frame[y1:y2, x1:x2], allow_foreign=allow_foreign)
                        if result and (best is None or result.confidence > best.confidence):
                            result.bbox = (x1, y1, x2, y2)
                            best = result
                        if best is not None and best.confidence >= 0.75:
                            break

                if best is None or best.confidence < config.OCR_MIN_CONFIDENCE:
                    # YOLO kare/açılı veya şeritli plakayı kaçırdıysa gövde doğrulamalı mavi şerit adaylarını tara
                    blue_boxes = self._blue_tr_candidates(frame)[:2]
                    for x1, y1, x2, y2, _score in blue_boxes:
                        crop = frame[y1:y2, x1:x2]
                        key = None
                        thumb = None
                        now = 0.0
                        if self._yolo is not None and crop.size > 0:
                            key = (fh, fw, x1 // 32, y1 // 32, x2 // 32, y2 // 32)
                            thumb = cv2.resize(cv2.cvtColor(crop, cv2.COLOR_BGR2GRAY), (24, 12))
                            now = time.monotonic()
                            cached = self._neg_blue_cache.get(key)
                            if (
                                cached is not None
                                and (now - cached[0]) < 60.0
                                and float(cv2.absdiff(thumb, cached[1]).mean()) < 8.0
                            ):
                                continue
                        result = self._read_crop_best(
                            crop,
                            allow_foreign=self.allow_foreign_plates,
                            fast_only=(self._yolo is not None),
                        )
                        if result is None and key is not None and thumb is not None:
                            if len(self._neg_blue_cache) > 64:
                                self._neg_blue_cache.clear()
                            self._neg_blue_cache[key] = (now, thumb)
                        if result and (best is None or result.confidence > best.confidence):
                            result.bbox = (x1, y1, x2, y2)
                            best = result
                        if best is not None and best.confidence >= 0.72:
                            break

                if best is None and self._yolo is None:
                    # Kontur bulunamadıysa üst/alt OSD şeritlerini kırpıp orta alanı OCR'a ver
                    h, w = frame.shape[:2]
                    y1, y2 = int(h * 0.12), int(h * 0.92)
                    roi = frame[y1:y2, :] if y2 > y1 else frame
                    scale = min(1.0, 960.0 / max(w, 1))
                    small = cv2.resize(roi, None, fx=scale, fy=scale) if scale < 1.0 else roi
                    best = self._read_region(small, allow_multiline=False, allow_foreign=False)
        except Exception as exc:  # noqa: BLE001
            log.warning("ANPR okuma hatası: %s", exc)
            return None
        if best and best.confidence >= config.OCR_MIN_CONFIDENCE:
            return best
        return None

    def read_image_bytes(self, data: bytes) -> PlateRead | None:
        frame = decode_image(data)
        return self.read(frame) if frame is not None else None


def decode_image(data: bytes):
    if cv2 is None or not data:
        return None
    arr = np.frombuffer(data, dtype=np.uint8)
    return cv2.imdecode(arr, cv2.IMREAD_COLOR)


def render_synthetic_frame(plate: str, gate: str, timestamp_text: str):
    """Kamera yokken simülasyon için plaka içeren yapay bir kare üretir."""
    if cv2 is None:
        return None
    img = np.full((360, 640, 3), (38, 34, 30), dtype=np.uint8)
    cv2.rectangle(img, (0, 0), (640, 40), (20, 20, 20), -1)
    label = "GIRIS KAMERASI" if gate == "ENTRY" else "CIKIS KAMERASI"
    cv2.putText(img, f"SIMULASYON - {label}", (12, 27), cv2.FONT_HERSHEY_SIMPLEX, 0.7, (0, 200, 255), 2)
    cv2.putText(img, timestamp_text, (430, 27), cv2.FONT_HERSHEY_SIMPLEX, 0.55, (220, 220, 220), 1)
    # araç silueti
    cv2.rectangle(img, (150, 110), (490, 300), (70, 70, 80), -1)
    cv2.rectangle(img, (190, 70), (450, 130), (60, 60, 70), -1)
    # plaka
    cv2.rectangle(img, (200, 220), (440, 275), (255, 255, 255), -1)
    cv2.rectangle(img, (200, 220), (228, 275), (160, 60, 0), -1)
    cv2.putText(img, "TR", (203, 266), cv2.FONT_HERSHEY_SIMPLEX, 0.45, (255, 255, 255), 1)
    text = format_plate(plate) or plate
    cv2.putText(img, text, (236, 260), cv2.FONT_HERSHEY_DUPLEX, 1.0, (10, 10, 10), 2)
    return img


anpr_engine = ANPREngine()
