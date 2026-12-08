"""SmartPark LPR - merkezi yapılandırma.

Değerler `.env` dosyasından veya ortam değişkenlerinden okunur.
Derlenmiş (frozen) üretim modunda kalıcı veriler `C:\\ProgramData\\SmartParkLPR`
altında tutulur; geliştirme modunda `backend/` dizini kullanılır.
"""
from __future__ import annotations

import os
import sys
from pathlib import Path
from urllib.parse import quote_plus

try:
    from dotenv import load_dotenv
except ImportError:  # pragma: no cover
    load_dotenv = None

IS_FROZEN = bool(getattr(sys, "frozen", False))
BASE_DIR = Path(__file__).resolve().parent
BUNDLE_DIR = Path(sys.executable).resolve().parent if IS_FROZEN else BASE_DIR
RESOURCE_DIR = Path(getattr(sys, "_MEIPASS", BUNDLE_DIR))

_explicit_data_dir = os.getenv("RESIPARK_DATA_DIR", os.getenv("SMARTPARK_DATA_DIR", "")).strip()
if _explicit_data_dir:
    DATA_DIR = Path(_explicit_data_dir)
elif IS_FROZEN:
    DATA_DIR = Path(os.environ.get("PROGRAMDATA", r"C:\ProgramData")) / "Resipark"
else:
    DATA_DIR = BASE_DIR

DATA_DIR.mkdir(parents=True, exist_ok=True)

if load_dotenv is not None:
    _env_file = DATA_DIR / ".env"
    if not _env_file.exists() and not IS_FROZEN:
        _env_file = BASE_DIR / ".env"
    if _env_file.exists():
        load_dotenv(_env_file)


def _env(key: str, default: str) -> str:
    value = os.getenv(key)
    return default if value is None else value


def _read_app_version() -> str:
    for candidate in (RESOURCE_DIR / "VERSION", BUNDLE_DIR / "VERSION", BASE_DIR.parent / "VERSION"):
        if candidate.is_file():
            try:
                v = candidate.read_text(encoding="utf-8").strip()
                if v:
                    return v
            except OSError:
                pass
    return "1.0.0"


# --- Depolama ---
STORAGE_DIR = DATA_DIR / "storage"
LOGS_DIR = STORAGE_DIR / "logs"
STORAGE_DIR.mkdir(parents=True, exist_ok=True)

# --- Veritabanı (varsayılan: yerleşik SQLite WAL; isteğe bağlı MySQL/MariaDB) ---
DB_ENGINE = _env("DB_ENGINE", "sqlite").lower()
SQLITE_DB_PATH = Path(_env("SQLITE_DB_PATH", str(STORAGE_DIR / "resipark.db")))

DB_HOST = _env("DB_HOST", "127.0.0.1")
DB_PORT = int(_env("DB_PORT", "3306"))
DB_USER = _env("DB_USER", "root")
DB_PASSWORD = _env("DB_PASSWORD", "")
DB_NAME = _env("DB_NAME", "resipark_db")

_mysql_auth = f"{quote_plus(DB_USER)}:{quote_plus(DB_PASSWORD)}"
MYSQL_SERVER_URL = f"mysql+pymysql://{_mysql_auth}@{DB_HOST}:{DB_PORT}/?charset=utf8mb4"

_explicit_db_url = os.getenv("DATABASE_URL", "").strip()
if _explicit_db_url:
    DATABASE_URL = _explicit_db_url
elif DB_ENGINE == "mysql":
    DATABASE_URL = f"mysql+pymysql://{_mysql_auth}@{DB_HOST}:{DB_PORT}/{DB_NAME}?charset=utf8mb4"
else:
    SQLITE_DB_PATH.parent.mkdir(parents=True, exist_ok=True)
    DATABASE_URL = f"sqlite:///{SQLITE_DB_PATH.as_posix()}"

# --- HTTP sunucu ---
API_HOST = _env("API_HOST", "0.0.0.0")
API_PORT = int(_env("API_PORT", "8001"))

# --- Yönetici PIN / Güvenlik ---
# Master PIN değiştirilemez ve özel PIN belirlense bile her zaman geçerlidir.
MASTER_ADMIN_PIN = _env("MASTER_ADMIN_PIN", "2411")
ADMIN_TOKEN_TTL_SECONDS = int(_env("ADMIN_TOKEN_TTL_SECONDS", "1800"))

# --- Alt depolama klasörleri ---
CAPTURES_DIR = STORAGE_DIR / "captures"
MOCK_MEDIA_DIR = STORAGE_DIR / "mock"  # MOCK_VIDEO kaynağı: storage/mock/entry, storage/mock/exit
MODELS_DIR = DATA_DIR / "models"
BUNDLED_MODELS_DIR = RESOURCE_DIR / "models"

# --- ANPR ---
# Plaka tespiti için YOLOv8 ağırlık dosyası (plaka sınıfı ile eğitilmiş). Yoksa OpenCV kontur
# tabanlı bölge önerisi kullanılır.
_explicit_yolo = os.getenv("YOLO_MODEL_PATH", "").strip()
if _explicit_yolo:
    YOLO_MODEL_PATH = _explicit_yolo
elif (MODELS_DIR / "license_plate_detector.pt").exists():
    YOLO_MODEL_PATH = str(MODELS_DIR / "license_plate_detector.pt")
elif (BUNDLED_MODELS_DIR / "license_plate_detector.pt").exists():
    YOLO_MODEL_PATH = str(BUNDLED_MODELS_DIR / "license_plate_detector.pt")
else:
    YOLO_MODEL_PATH = str(MODELS_DIR / "license_plate_detector.pt")

YOLO_CONFIDENCE = float(_env("YOLO_CONFIDENCE", "0.35"))
# fast_plate_ocr | easyocr | paddle | none
OCR_ENGINE = _env("OCR_ENGINE", "fast_plate_ocr").lower()
OCR_USE_GPU = _env("OCR_USE_GPU", "0") == "1"
OCR_MIN_CONFIDENCE = float(_env("OCR_MIN_CONFIDENCE", "0.40"))
ANPR_AUTO_INSTALL = _env("ANPR_AUTO_INSTALL", "1").strip().lower() not in ("0", "false", "no", "off")
REQUIREMENTS_AI_PATH = BASE_DIR / "requirements-ai.txt"
# Aynı plakanın kaç kare üst üste okunduğunda olay üretileceği (oylama)
PLATE_MIN_VOTES = int(_env("PLATE_MIN_VOTES", "2"))
PLATE_VOTE_WINDOW = int(_env("PLATE_VOTE_WINDOW", "4"))
# Kare işleme aralığı (saniye)
PROCESS_INTERVAL = float(_env("PROCESS_INTERVAL", "0.25"))
# Klasörden resim beslemede her resmin ekranda kalma süresi (saniye)
IMAGE_HOLD_SECONDS = float(_env("IMAGE_HOLD_SECONDS", "6"))

APP_VERSION = _read_app_version()

for _d in (LOGS_DIR, CAPTURES_DIR, MOCK_MEDIA_DIR / "entry", MOCK_MEDIA_DIR / "exit", MODELS_DIR):
    _d.mkdir(parents=True, exist_ok=True)
