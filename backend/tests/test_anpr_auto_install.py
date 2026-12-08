"""ANPR/OCR eksik paketlerinin otomatik kurulum davranışını test eder."""
from __future__ import annotations

import builtins
import importlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

import config  # noqa: E402
from core.anpr_engine import ANPREngine  # noqa: E402


def _make_import_blocker(missing_roots: set[str], loaded_modules: dict[str, object] | None = None):
    real_import = builtins.__import__

    def _custom_import(name, globals=None, locals=None, fromlist=(), level=0):
        root = name.split(".", 1)[0]
        if root in missing_roots:
            raise ModuleNotFoundError(f"No module named '{root}'", name=root)
        if loaded_modules and root in loaded_modules:
            return loaded_modules[root]
        return real_import(name, globals, locals, fromlist, level)

    return _custom_import


class TestAnprAutoInstall(unittest.TestCase):
    def test_auto_install_triggers_on_missing_ocr_and_retries_load(self) -> None:
        engine = ANPREngine()
        missing = {"fast_plate_ocr", "easyocr", "paddleocr", "ultralytics"}
        fake_fpo = SimpleNamespace(LicensePlateRecognizer=MagicMock(return_value="mock_ocr"))

        def fake_run(cmd, **kwargs):
            missing.clear()
            return subprocess.CompletedProcess(cmd, 0, stdout="Successfully installed", stderr="")

        with (
            patch.object(config, "ANPR_AUTO_INSTALL", True),
            patch.object(config, "IS_FROZEN", False),
            patch.object(config, "OCR_ENGINE", "fast_plate_ocr"),
            patch.object(config, "YOLO_MODEL_PATH", str(Path(tempfile.gettempdir()) / "nonexistent_yolo.pt")),
            patch("core.anpr_engine.subprocess.run", side_effect=fake_run) as mock_run,
            patch("core.anpr_engine.importlib.invalidate_caches", wraps=importlib.invalidate_caches) as mock_inv,
            patch("builtins.__import__", side_effect=_make_import_blocker(missing, {"fast_plate_ocr": fake_fpo})),
        ):
            engine.load()

        expected_cmd = [sys.executable, "-m", "pip", "install", "-r", str(config.REQUIREMENTS_AI_PATH)]
        mock_run.assert_called_once()
        self.assertEqual(mock_run.call_args[0][0], expected_cmd)
        mock_inv.assert_called_once()
        self.assertTrue(engine._auto_install_attempted)
        self.assertTrue(engine.ocr_available)
        self.assertEqual(engine._ocr_kind, "fast_plate_ocr")

    def test_skips_auto_install_when_disabled_or_frozen(self) -> None:
        missing = {"fast_plate_ocr", "easyocr", "paddleocr", "ultralytics"}
        for attr, val in (("ANPR_AUTO_INSTALL", False), ("IS_FROZEN", True)):
            with self.subTest(setting=attr, value=val):
                engine = ANPREngine()
                with (
                    patch.object(config, "ANPR_AUTO_INSTALL", True if attr != "ANPR_AUTO_INSTALL" else val),
                    patch.object(config, "IS_FROZEN", False if attr != "IS_FROZEN" else val),
                    patch.object(config, "OCR_ENGINE", "fast_plate_ocr"),
                    patch.object(config, "YOLO_MODEL_PATH", str(Path(tempfile.gettempdir()) / "nonexistent_yolo.pt")),
                    patch("core.anpr_engine.subprocess.run") as mock_run,
                    patch("builtins.__import__", side_effect=_make_import_blocker(missing)),
                ):
                    engine.load()

                mock_run.assert_not_called()
                self.assertFalse(engine.ocr_available)

    def test_failed_pip_install_falls_back_cleanly_to_manual_mode(self) -> None:
        engine = ANPREngine()
        missing = {"fast_plate_ocr", "easyocr", "paddleocr", "ultralytics"}
        failed = subprocess.CompletedProcess([], 1, stdout="", stderr="ERROR: No matching distribution found")

        with (
            patch.object(config, "ANPR_AUTO_INSTALL", True),
            patch.object(config, "IS_FROZEN", False),
            patch.object(config, "OCR_ENGINE", "fast_plate_ocr"),
            patch.object(config, "YOLO_MODEL_PATH", str(Path(tempfile.gettempdir()) / "nonexistent_yolo.pt")),
            patch("core.anpr_engine.subprocess.run", return_value=failed) as mock_run,
            patch("builtins.__import__", side_effect=_make_import_blocker(missing)),
        ):
            engine.load()

        mock_run.assert_called_once()
        self.assertTrue(engine._auto_install_attempted)
        self.assertFalse(engine.ocr_available)
        self.assertIn("manuel/simülasyon", engine.status_message)

    def test_paddle_engine_also_installs_paddle_packages(self) -> None:
        engine = ANPREngine()
        missing = {"fast_plate_ocr", "easyocr", "paddleocr", "ultralytics"}

        with (
            patch.object(config, "ANPR_AUTO_INSTALL", True),
            patch.object(config, "IS_FROZEN", False),
            patch.object(config, "OCR_ENGINE", "paddle"),
            patch.object(config, "YOLO_MODEL_PATH", str(Path(tempfile.gettempdir()) / "nonexistent_yolo.pt")),
            patch(
                "core.anpr_engine.subprocess.run",
                return_value=subprocess.CompletedProcess([], 0, stdout="", stderr=""),
            ) as mock_run,
            patch("builtins.__import__", side_effect=_make_import_blocker(missing)),
        ):
            engine.load()

        cmds = [call[0][0] for call in mock_run.call_args_list]
        self.assertEqual(len(cmds), 2)
        self.assertEqual(cmds[0], [sys.executable, "-m", "pip", "install", "-r", str(config.REQUIREMENTS_AI_PATH)])
        self.assertEqual(cmds[1], [sys.executable, "-m", "pip", "install", "paddlepaddle>=2.6", "paddleocr>=2.7"])

    def test_ocr_none_without_yolo_model_does_not_trigger_auto_install(self) -> None:
        engine = ANPREngine()
        with (
            patch.object(config, "ANPR_AUTO_INSTALL", True),
            patch.object(config, "IS_FROZEN", False),
            patch.object(config, "OCR_ENGINE", "none"),
            patch.object(config, "YOLO_MODEL_PATH", str(Path(tempfile.gettempdir()) / "nonexistent_yolo.pt")),
            patch("core.anpr_engine.subprocess.run") as mock_run,
        ):
            engine.load()

        mock_run.assert_not_called()
        self.assertFalse(engine._auto_install_attempted)


if __name__ == "__main__":
    unittest.main()
