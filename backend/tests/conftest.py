"""Pytest oturum izolasyonu — testlerin gerçek resipark.db veya captures/ klasörüne dokunmasını önler."""
from __future__ import annotations

import os
import shutil
import sys
import tempfile
from pathlib import Path

_SESSION_TMP = Path(tempfile.mkdtemp(prefix="resipark_pytest_"))
_TEST_DB = _SESSION_TMP / "pytest_resipark.db"
_TEST_CAPTURES = _SESSION_TMP / "captures"
_TEST_CAPTURES.mkdir(parents=True, exist_ok=True)

os.environ["DATABASE_URL"] = f"sqlite:///{_TEST_DB.as_posix()}"
os.environ["CAPTURES_DIR"] = str(_TEST_CAPTURES)
os.environ.setdefault("OCR_ENGINE", "none")

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))


def pytest_sessionfinish(session, exitstatus):  # noqa: ARG001
    try:
        from database import db

        if db.is_demo_mode():
            db.exit_demo_sandbox()
        if db.engine is not None:
            db.engine.dispose()
    except Exception:
        pass
    shutil.rmtree(_SESSION_TMP, ignore_errors=True)
