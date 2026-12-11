"""Kamera atomik takas, 360° yan delil, akıllı kurulum, demo sandbox ve masaüstü uyandırma testleri."""
from __future__ import annotations

import unittest
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient
from sqlalchemy import select

from core import camera_discovery, tray_icon
from core.camera_worker import CameraManager, CameraWorker
from core.settings_store import settings
from database import db
from main import app
from state import ctx


class TestCameraEvidenceDemo(unittest.TestCase):
    def test_snapshot_only_worker_and_atomic_swap(self) -> None:
        w = CameraWorker("SIDE_LEFT", "", anpr=None, on_plate=lambda *a: None, lpr_enabled=lambda: False, snapshot_only=True)
        st = w.status()
        self.assertTrue(st["snapshot_only"])
        self.assertFalse(st["processor_alive"])
        self.assertIn("last_read_attempt_at", st)
        res = w.trigger_read_now()
        self.assertFalse(res["ok"])

        stopped_order: list[str] = []
        started_order: list[str] = []

        class _FakeWorker:
            def __init__(self, channel: str, source: str, anpr, on_plate, lpr_enabled, snapshot_only: bool = False):
                self.channel = channel
                self.source = source
                self.snapshot_only = snapshot_only
                self.kind = "stream"

            def start(self) -> None:
                started_order.append(f"{self.channel}:{self.source}")

            def request_stop(self) -> None:
                stopped_order.append(f"stop:{self.channel}:{self.source}")

            def join(self, timeout: float = 4.0) -> None:
                stopped_order.append(f"join:{self.channel}:{self.source}")

            def status(self) -> dict:
                return {"channel": self.channel, "source": self.source, "snapshot_only": self.snapshot_only}

        mgr = CameraManager(anpr=None, on_plate=lambda *a: None, lpr_enabled=lambda: False)
        with patch("core.camera_worker.CameraWorker", _FakeWorker):
            mgr.update_sources(
                {
                    "ENTRY": "rtsp://cam-a",
                    "EXIT": "rtsp://cam-b",
                    "SIDE_LEFT": "",
                }
            )
            started_order.clear()
            stopped_order.clear()
            # Swap ENTRY <-> EXIT atomically: all stops/joins complete BEFORE any new start!
            events: list[str] = []

            class _TrackingWorker(_FakeWorker):
                def start(self) -> None:
                    events.append(f"start:{self.channel}:{self.source}")

                def request_stop(self) -> None:
                    events.append(f"stop:{self.channel}:{self.source}")

                def join(self, timeout: float = 4.0) -> None:
                    events.append(f"join:{self.channel}:{self.source}")

            mgr2 = CameraManager(anpr=None, on_plate=lambda *a: None, lpr_enabled=lambda: False)
            with patch("core.camera_worker.CameraWorker", _TrackingWorker):
                mgr2.update_sources({"ENTRY": "rtsp://cam-a", "EXIT": "rtsp://cam-b"})
                events.clear()
                mgr2.update_sources({"ENTRY": "rtsp://cam-b", "EXIT": "rtsp://cam-a"})

            stop_indices = [i for i, e in enumerate(events) if e.startswith(("stop:", "join:"))]
            start_indices = [i for i, e in enumerate(events) if e.startswith("start:")]
            self.assertEqual(len(stop_indices), 4)
            self.assertEqual(len(start_indices), 2)
            self.assertLess(max(stop_indices), min(start_indices))

    def test_camera_discovery_helpers(self) -> None:
        empty_probe = camera_discovery.probe_single_ip("")
        self.assertFalse(empty_probe["ok"])
        self.assertFalse(empty_probe["reachable"])

        empty_smart = camera_discovery.smart_connect_camera()
        self.assertFalse(empty_smart["ok"])

        url = camera_discovery.build_rtsp_url("hikvision", "192.168.1.64", 554, "admin", "p@ss", 2, "sub")
        self.assertIn("Streaming/Channels/202", url)
        self.assertIn("192.168.1.64:554", url)

    def test_side_evidence_capture_and_endpoints(self) -> None:
        fake_jpg = b"\xff\xd8\xff\xe0MOCKJPEG"
        with TestClient(app) as client:
            settings.update(
                {
                    "entry_only_registered_plates": "0",
                    "side_cameras_enabled": "1",
                    "side_cameras_gate": "BOTH",
                }
            )
            ctx.service.set_snapshot_provider(lambda ch: fake_jpg if ch in ("SIDE_LEFT", "SIDE_RIGHT", "ENTRY", "EXIT") else None)
            try:
                entry = ctx.service.handle_detection("ENTRY", "34EVD360", 0.96, source="MANUAL")
                self.assertEqual(entry["status"], "ENTRY_OPENED")
                sid = int(entry["session"]["id"])

                detail = ctx.service.evidence_session_detail(sid)
                self.assertTrue(detail["side_cameras_enabled"])
                self.assertIsNotNone(detail.get("entry_left_image_path"))
                self.assertIsNotNone(detail.get("entry_right_image_path"))

                list_res = client.get("/api/parking/evidence/sessions", params={"plate": "34EVD360"})
                self.assertEqual(list_res.status_code, 200)
                self.assertTrue(any(r["id"] == sid for r in list_res.json()))

                cap_res = client.post(
                    f"/api/parking/evidence/sessions/{sid}/capture",
                    json={"scope": "ALL", "gate": "ENTRY"},
                )
                self.assertEqual(cap_res.status_code, 200)
                self.assertGreaterEqual(cap_res.json()["captured_count"], 2)

                html_res = client.get(f"/evidence/{sid}")
                self.assertEqual(html_res.status_code, 200)
                self.assertIn("34 EVD 360", html_res.text)
                self.assertIn("360°", html_res.text)

                exit_res = ctx.service.handle_detection("EXIT", "34EVD360", 0.95, source="MANUAL", ignore_cooldown=True)
                self.assertEqual(exit_res["status"], "EXIT_OPENED")
                after = ctx.service.evidence_session_detail(sid)
                self.assertIsNotNone(after.get("exit_left_image_path"))
                self.assertIsNotNone(after.get("exit_right_image_path"))
            finally:
                ctx.service.set_snapshot_provider(None)
                settings.update({"entry_only_registered_plates": "1", "side_cameras_enabled": "0"})

    def test_demo_sandbox_isolation_and_attention(self) -> None:
        with TestClient(app) as client:
            settings.update({"entry_only_registered_plates": "0"})
            login = client.post("/api/auth/verify-pin", json={"pin": "2411"})
            self.assertEqual(login.status_code, 200)
            hdr = {"X-Admin-Token": login.json()["token"]}
            # Üretim DB'deki başlangıç oturum sayısı
            with db.get_engine().connect() as conn:
                prod_before = {
                    r[0]
                    for r in conn.execute(select(db.parking_sessions.c.plate_number)).all()
                }

            res = client.post("/api/admin/demo/toggle", headers=hdr, json={"enabled": True, "cooldown_seconds": 30})
            self.assertEqual(res.status_code, 200)
            st = res.json()
            self.assertTrue(st["enabled"])
            self.assertEqual(st["effective_cooldown_seconds"], 30)
            demo_db_file = Path(st["db_file"])
            demo_cap_dir = Path(st["captures_dir"])
            self.assertTrue(demo_db_file.is_file())
            self.assertTrue(demo_cap_dir.is_dir())

            # Demo içinde giriş aç & plaka görseli _demo_<pid> altında üretilsin
            demo_entry = ctx.service.handle_detection("ENTRY", "34DMO99", 0.95, source="MANUAL")
            self.assertEqual(demo_entry["status"], "ENTRY_OPENED")
            img_path = demo_entry.get("image_path") or ""
            self.assertTrue(img_path.startswith("_demo_"))

            # Cooldown 15 sn seçeneği
            res15 = client.post("/api/admin/demo/toggle", headers=hdr, json={"enabled": True, "cooldown_seconds": 15})
            self.assertEqual(res15.json()["effective_cooldown_seconds"], 15)

            # Dikkat bildirimi ve PYTEST_CURRENT_TEST koruması
            ctx.service.record_attention(
                "BLACKLIST_ALERT",
                "Kara Liste Uyarısı",
                "Test uyarısı",
                {"plate_number": "34BLK01", "plate_display": "34 BLK 01", "gate": "ENTRY"},
            )
            att = ctx.service.get_pending_attention()
            self.assertIsNotNone(att)
            self.assertEqual(att["plate_number"], "34BLK01")
            self.assertFalse(tray_icon.wake_desktop_for_attention("T", "M"))

            # Demodan çık -> geçici DB & capture klasörü temizlenir, gerçek DB temiz kalır
            off_res = client.post("/api/admin/demo/toggle", headers=hdr, json={"enabled": False})
            self.assertEqual(off_res.status_code, 200)
            self.assertFalse(off_res.json()["enabled"])
            self.assertFalse(demo_db_file.exists())
            self.assertFalse(demo_cap_dir.exists())

            with db.get_engine().connect() as conn:
                prod_after = {
                    r[0]
                    for r in conn.execute(select(db.parking_sessions.c.plate_number)).all()
                }
            self.assertEqual(prod_before, prod_after)
            self.assertNotIn("34DMO99", prod_after)
            settings.update({"entry_only_registered_plates": "1"})


if __name__ == "__main__":
    unittest.main()
