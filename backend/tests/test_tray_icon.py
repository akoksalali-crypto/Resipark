"""Sunucu sistem tepsisi (tray) 'R' ikonu üretimi ve menü testleri."""
from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from PIL import Image

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

import config  # noqa: E402
from core import tray_icon  # noqa: E402
from core.tray_icon import (  # noqa: E402
    CMD_OPEN_APP,
    ServerTrayIcon,
    _render_tray_icon_image,
    ensure_tray_icon_file,
    find_desktop_app_exe,
)


class TestTrayIcon(unittest.TestCase):
    def test_render_tray_icon_has_r_letter_and_status_dot(self) -> None:
        """256x256 tepsi ikonu 'R' harfi bacağını, iç boşluğunu ve yeşil durum noktasını içerir."""
        img = _render_tray_icon_image(256)
        self.assertEqual(img.mode, "RGBA")
        self.assertEqual(img.size, (256, 256))

        # 'R' harfinin sağ alt çapraz bacağı (beyaz)
        self.assertEqual(img.getpixel((140, 180)), (248, 250, 252, 255))
        # 'R' üst kase iç boşluğu (koyu arka plan)
        self.assertEqual(img.getpixel((105, 94)), (15, 23, 42, 255))
        # Sağ alt yeşil çalışma göstergesi
        self.assertEqual(img.getpixel((208, 208)), (16, 185, 129, 255))

    def test_ensure_tray_icon_file_writes_multisize_ico(self) -> None:
        """ensure_tray_icon_file() beklenen tüm ICO çözünürlükleriyle dosyayı oluşturur."""
        with tempfile.TemporaryDirectory() as tmp_dir:
            tmp_path = Path(tmp_dir)
            with patch.object(config, "STORAGE_DIR", tmp_path):
                ico_path = ensure_tray_icon_file()
                self.assertEqual(ico_path, tmp_path / "smartpark_tray.ico")
                self.assertIsNotNone(ico_path)
                self.assertTrue(ico_path.is_file())

                with Image.open(ico_path) as ico:
                    self.assertEqual(ico.format, "ICO")
                    self.assertEqual(
                        set(ico.info.get("sizes", ())),
                        {(16, 16), (24, 24), (32, 32), (48, 48), (64, 64)},
                    )

    def test_find_desktop_app_exe_finds_debug_and_prefers_release(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            root = Path(tmp_dir)
            backend_dir = root / "backend"
            bundle_dir = root / "bundle"
            runner_dir = root / "frontend" / "build" / "windows" / "x64" / "runner"
            (runner_dir / "Debug").mkdir(parents=True)
            debug_exe = runner_dir / "Debug" / "smartpark_lpr.exe"
            debug_exe.write_bytes(b"")

            with patch.object(config, "BASE_DIR", backend_dir), patch.object(config, "BUNDLE_DIR", bundle_dir):
                self.assertEqual(find_desktop_app_exe(), debug_exe)

                (runner_dir / "Release").mkdir(parents=True)
                rel_exe = runner_dir / "Release" / "smartpark_lpr.exe"
                rel_exe.write_bytes(b"")
                self.assertEqual(find_desktop_app_exe(), rel_exe)

    def test_tray_menu_contains_only_resipark_items_and_launch_app(self) -> None:
        tray = ServerTrayIcon(status_provider=lambda: {"db_ok": True, "active_count": 3, "port": 8001, "version": "2.0.1"})
        self.assertIn("Resipark Sunucu", tray._build_tooltip())

        appended: list[tuple[int, str | None]] = []
        fake_user32 = SimpleNamespace(
            CreatePopupMenu=lambda: 123,
            AppendMenuW=lambda _h, _flags, cmd_id, text: appended.append((int(cmd_id), text)),
            GetCursorPos=lambda _pt: 1,
            SetForegroundWindow=lambda _hwnd: 1,
            TrackPopupMenu=lambda *_args: 0,
            PostMessageW=lambda *_args: 1,
            DestroyMenu=lambda _h: 1,
        )
        with patch.object(tray_icon, "user32", fake_user32):
            tray._show_menu(1)

        labels = [text for _, text in appended if text]
        self.assertTrue(any("Resipark Sunucu" in t for t in labels))
        self.assertIn("Ana Programı Başlat", labels)
        self.assertIn("Log Klasörünü Aç", labels)
        self.assertIn("Sunucuyu Yeniden Başlat", labels)
        self.assertIn("Çıkış (Sunucuyu Durdur)", labels)
        for forbidden in ("/cashier", "/display", "/wash", "Kasiyer", "Oto Yıkama", "Müşteri Ekranı"):
            self.assertFalse(any(forbidden in t for t in labels), f"Yasaklı öğe menüde kaldı: {forbidden}")

        with patch.object(tray_icon, "launch_or_focus_desktop_app", return_value=True) as mock_launch:
            tray._handle_command(CMD_OPEN_APP)
            mock_launch.assert_called_once()


if __name__ == "__main__":
    unittest.main()
