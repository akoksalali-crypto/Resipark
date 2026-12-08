"""Giriş bariyeri plaka yetkilendirme (kayıtlı / kayıtsız / toggle) testleri."""
from __future__ import annotations

import sys
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from unittest.mock import MagicMock

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from sqlalchemy import insert, select, update  # noqa: E402

import config  # noqa: E402
from core.parking_service import ParkingService, now_local  # noqa: E402
from core.settings_store import settings  # noqa: E402
from database import db  # noqa: E402


class TestEntryAuthorization(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._tmp_dir = tempfile.TemporaryDirectory(prefix="resipark_auth_test_")
        tmp_root = Path(cls._tmp_dir.name)
        cls._test_db_path = (tmp_root / "auth_test.db").resolve()

        cls._orig_db_url = config.DATABASE_URL
        cls._orig_captures_dir = config.CAPTURES_DIR
        cls._orig_engine = db.engine
        with settings._lock:
            cls._orig_settings_cache = dict(settings._cache)

        config.DATABASE_URL = f"sqlite:///{cls._test_db_path.as_posix()}"
        config.CAPTURES_DIR = tmp_root / "captures"
        db.engine = None

        cls._test_engine = db.init_db()
        actual_db = Path(cls._test_engine.url.database).resolve()
        if actual_db != cls._test_db_path or actual_db == Path(config.SQLITE_DB_PATH).resolve():
            raise RuntimeError(f"Test veritabanı izolasyonu başarısız: {actual_db}")
        settings.load()

    @classmethod
    def tearDownClass(cls) -> None:
        try:
            cls._test_engine.dispose()
        finally:
            db.engine = cls._orig_engine
            config.DATABASE_URL = cls._orig_db_url
            config.CAPTURES_DIR = cls._orig_captures_dir
            with settings._lock:
                settings._cache.clear()
                settings._cache.update(cls._orig_settings_cache)
            cls._tmp_dir.cleanup()

    def setUp(self) -> None:
        self.assertIs(db.get_engine(), self._test_engine)
        with self._test_engine.begin() as conn:
            conn.execute(db.parking_sessions.delete())
            conn.execute(db.barrier_logs.delete())
            conn.execute(db.guest_passes.delete())
            conn.execute(db.special_plates.delete())
            conn.execute(db.subscriber_plates.delete())
            conn.execute(db.subscribers.delete())
            conn.execute(db.subscriber_groups.delete())
        settings.update({"entry_only_registered_plates": "1", "cooldown_seconds": "0"})

        self.relay = MagicMock()
        self.relay.pulse.return_value = {"mode": "MOCK", "pulse_ms": 500}
        self.relay.is_loop_active.return_value = True
        self.events: list[tuple[str, object]] = []
        self.service = ParkingService(settings, self.relay, lambda ev, data: self.events.append((ev, data)))

    def test_unregistered_plate_blocked_when_enabled(self) -> None:
        res = self.service.handle_detection("ENTRY", "34XYZ999", 0.96, source="CAMERA", ignore_cooldown=True)
        self.assertEqual(res["status"], "ENTRY_BLOCKED_UNREGISTERED")
        self.relay.pulse.assert_not_called()

        emitted_events = [ev for ev, _ in self.events]
        self.assertIn("UNREGISTERED_BLOCKED", emitted_events)

        with db.get_engine().connect() as conn:
            sessions = conn.execute(select(db.parking_sessions)).all()
            logs = conn.execute(select(db.barrier_logs)).all()
            self.assertEqual(len(sessions), 0)
            self.assertEqual(len(logs), 1)
            self.assertIn("KAYITSIZ PLAKA ENGELLENDİ", logs[0].notes or "")

    def test_registered_resident_vip_guest_and_manual_allowed_when_enabled(self) -> None:
        today = now_local().date()
        now = datetime.now()
        with db.get_engine().begin() as conn:
            sub_res = conn.execute(
                insert(db.subscribers).values(
                    plate_number="34RES100",
                    owner_name="Ali Yılmaz",
                    phone="05320001122",
                    start_date=today,
                    end_date=today + timedelta(days=365),
                    is_active=True,
                    max_concurrent_vehicles=1,
                )
            )
            sub_id = int(sub_res.inserted_primary_key[0])
            conn.execute(
                insert(db.subscriber_plates).values(
                    subscriber_id=sub_id,
                    plate_number="34RES100",
                    plate_type="PRIMARY",
                    is_active=True,
                )
            )
            conn.execute(
                insert(db.special_plates).values(
                    plate_number="34VIP200",
                    list_type="WHITELIST",
                    reason="Yönetim Aracı",
                    is_active=True,
                    created_at=now,
                )
            )
            conn.execute(
                insert(db.guest_passes).values(
                    plate_number="34GST300",
                    host_name="A Blok Daire 5",
                    pass_type="SINGLE_EXIT",
                    valid_from=now - timedelta(minutes=5),
                    valid_until=now + timedelta(hours=2),
                    is_used=False,
                    created_by="TEST",
                    created_at=now,
                )
            )

        r_sub = self.service.handle_detection("ENTRY", "34RES100", 0.98, source="CAMERA", ignore_cooldown=True)
        r_vip = self.service.handle_detection("ENTRY", "34VIP200", 0.98, source="CAMERA", ignore_cooldown=True)
        r_gst = self.service.handle_detection("ENTRY", "34GST300", 0.98, source="CAMERA", ignore_cooldown=True)
        r_man = self.service.manual_entry("34MAN400", open_barrier=True)

        self.assertEqual(r_sub["status"], "ENTRY_OPENED")
        self.assertEqual(r_vip["status"], "ENTRY_OPENED")
        self.assertEqual(r_gst["status"], "ENTRY_OPENED")
        self.assertTrue(r_gst["is_guest"])
        self.assertEqual(r_man["status"], "ENTRY_OPENED")
        self.assertEqual(self.relay.pulse.call_count, 4)

    def test_unregistered_plate_allowed_when_toggled_off(self) -> None:
        settings.update({"entry_only_registered_plates": "0"})
        res = self.service.handle_detection("ENTRY", "34XYZ888", 0.95, source="CAMERA", ignore_cooldown=True)
        self.assertEqual(res["status"], "ENTRY_OPENED")
        self.relay.pulse.assert_called_once_with("ENTRY")

    def test_manual_entry_adds_active_session_and_auto_exits_in_residence(self) -> None:
        settings.update({"entry_only_registered_plates": "1", "feature_paid_tariffs": "false"})
        entry = self.service.manual_entry("34VIS555", notes="Kargo aracı")
        self.assertEqual(entry["status"], "ENTRY_OPENED")
        sid = int(entry["session"]["id"])

        active = self.service.active_sessions()
        self.assertEqual(len(active), 1)
        self.assertEqual(active[0]["plate_number"], "34VIS555")
        self.assertEqual(active[0]["estimated_fee"], 0.0)
        self.assertNotIn("Ücretsiz", active[0]["breakdown_text"])

        with db.get_engine().begin() as conn:
            logs = conn.execute(select(db.barrier_logs)).all()
            self.assertEqual(len(logs), 1)
            self.assertEqual(logs[0].trigger_source, "MANUAL_OVERRIDE")
            self.assertEqual(logs[0].notes, "Kargo aracı")
            # 3 saat geriye çek: Residence modunda kalış süresinden bağımsız otomatik çıkmalı
            conn.execute(
                update(db.parking_sessions)
                .where(db.parking_sessions.c.id == sid)
                .values(entry_time=now_local() - timedelta(hours=3))
            )

        exit_res = self.service.handle_detection("EXIT", "34VIS555", 0.99, source="CAMERA", ignore_cooldown=True)
        self.assertEqual(exit_res["status"], "EXIT_OPENED")
        self.assertEqual(exit_res["fee"], 0.0)
        self.assertEqual(self.relay.pulse.call_count, 2)
        self.assertEqual(self.relay.pulse.call_args_list[0].args, ("ENTRY",))
        self.assertEqual(self.relay.pulse.call_args_list[1].args, ("EXIT",))
        self.assertEqual(len(self.service.active_sessions()), 0)

        with db.get_engine().connect() as conn:
            row = conn.execute(select(db.parking_sessions).where(db.parking_sessions.c.id == sid)).first()
            self.assertEqual(row.status, "COMPLETED")
            exit_logs = conn.execute(
                select(db.barrier_logs).where(db.barrier_logs.c.gate == "EXIT")
            ).all()
            self.assertEqual(len(exit_logs), 1)
            self.assertEqual(exit_logs[0].notes, "Otomatik çıkış")
            self.assertNotIn("Cayma", exit_logs[0].notes or "")
            self.assertNotIn("TL", exit_logs[0].notes or "")

    def test_blocked_unregistered_plate_recorded_when_manual_open_triggered(self) -> None:
        blocked = self.service.handle_detection("ENTRY", "34UNR777", 0.97, source="CAMERA", ignore_cooldown=True)
        self.assertEqual(blocked["status"], "ENTRY_BLOCKED_UNREGISTERED")
        self.relay.pulse.assert_not_called()
        self.assertEqual(len(self.service.active_sessions()), 0)

        opened = self.service.manual_open("ENTRY", None, "Güvenlik açtı")
        self.assertEqual(opened["status"], "ENTRY_OPENED")
        self.assertEqual(opened["plate_number"], "34UNR777")
        self.relay.pulse.assert_called_once_with("ENTRY")

        active = self.service.active_sessions()
        self.assertEqual(len(active), 1)
        self.assertEqual(active[0]["plate_number"], "34UNR777")

        exited = self.service.handle_detection("EXIT", "34UNR777", 0.98, source="CAMERA", ignore_cooldown=True)
        self.assertEqual(exited["status"], "EXIT_OPENED")
        self.assertEqual(self.relay.pulse.call_count, 2)
        self.assertEqual(len(self.service.active_sessions()), 0)

    def test_blocked_unregistered_plate_recorded_when_barrier_sensor_triggers(self) -> None:
        blocked = self.service.handle_detection("ENTRY", "34RF055", 0.96, source="CAMERA", ignore_cooldown=True)
        self.assertEqual(blocked["status"], "ENTRY_BLOCKED_UNREGISTERED")
        self.relay.pulse.assert_not_called()

        admitted = self.service.admit_pending_unregistered_entry(
            notes="Bariyer açıldı (DI5 sensör) - kayıtsız araç kaydedildi",
            trigger_barrier=False,
        )
        self.assertIsNotNone(admitted)
        self.assertEqual(admitted["status"], "ENTRY_OPENED")
        self.assertEqual(admitted["plate_number"], "34RF055")
        self.assertTrue(admitted["barrier"]["sensor_detected"])
        self.relay.pulse.assert_not_called()

        active = self.service.active_sessions()
        self.assertEqual(len(active), 1)
        self.assertEqual(active[0]["plate_number"], "34RF055")

        # İkinci sensör kenarında mükerrer kayıt oluşmamalı
        second = self.service.admit_pending_unregistered_entry(trigger_barrier=False)
        self.assertIsNone(second)


if __name__ == "__main__":
    unittest.main()
