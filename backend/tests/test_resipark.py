"""Resipark (Site & Rezidans) bağımsız backend test paketi."""
from __future__ import annotations

import os
import sys
import tempfile
from datetime import timedelta
from pathlib import Path

from fastapi.testclient import TestClient
from sqlalchemy import delete

_tmp = Path(tempfile.mkdtemp(prefix="resipark_test_"))
os.environ.setdefault("DATABASE_URL", f"sqlite:///{(_tmp / 'resipark_test.db').as_posix()}")
os.environ.setdefault("OCR_ENGINE", "none")

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

import config  # noqa: E402
from core.parking_service import now_local  # noqa: E402
from database import db  # noqa: E402
from main import app  # noqa: E402
from state import ctx  # noqa: E402


def _cleanup(plates: list[str], group_ids: list[int], sub_ids: list[int], block_ids: list[int]) -> None:
    with db.get_engine().begin() as conn:
        for pl in plates:
            conn.execute(delete(db.guest_passes).where(db.guest_passes.c.plate_number == pl))
            conn.execute(delete(db.special_plates).where(db.special_plates.c.plate_number == pl))
            conn.execute(delete(db.parking_sessions).where(db.parking_sessions.c.plate_number == pl))
            conn.execute(delete(db.barrier_logs).where(db.barrier_logs.c.plate_number == pl))
        if sub_ids:
            conn.execute(delete(db.subscriber_plates).where(db.subscriber_plates.c.subscriber_id.in_(sub_ids)))
            conn.execute(delete(db.subscribers).where(db.subscribers.c.id.in_(sub_ids)))
        if group_ids:
            conn.execute(delete(db.subscriber_groups).where(db.subscriber_groups.c.id.in_(group_ids)))
        if block_ids:
            conn.execute(delete(db.site_blocks).where(db.site_blocks.c.id.in_(block_ids)))


def test_resipark_port_8001_and_residence_profile_isolation():
    assert config.API_PORT == 8001
    assert db.EDITIONS == ("RESIDENCE",)

    with TestClient(app) as c:
        health = c.get("/api/health")
        assert health.status_code == 200
        ed = health.json()["edition"]
        assert ed["active_edition"] == "RESIDENCE"
        assert ed["features"]["feature_paid_tariffs"] is False
        assert ed["features"]["feature_pool_quotas"] is True
        assert ed["features"]["feature_guest_passes"] is True

        pin_res = c.post("/api/auth/verify-pin", json={"pin": "2411"})
        assert pin_res.status_code == 200
        hdr = {"X-Admin-Token": pin_res.json()["token"]}

        # Kaldırılmış ticari rotalar 404, ücretli tarife 403 dönmeli
        assert c.get("/api/kiosk/lookup/34A01").status_code == 404
        assert c.get("/api/validation/rules").status_code == 404
        assert c.get("/api/services/catalog").status_code == 404
        assert c.get("/api/shifts/current").status_code == 404
        assert c.post("/api/valet/tickets", json={"session_id": 1}).status_code == 404
        assert c.get("/api/admin/tariffs", headers=hdr).status_code == 403


def test_resipark_blocks_bulk_units_residents_guests_and_logs():
    plates = ["34RES101", "34RES102", "34RES901", "34RES999"]
    group_ids: list[int] = []
    sub_ids: list[int] = []
    block_ids: list[int] = []
    _cleanup(plates, [], [], [])

    with TestClient(app) as c:
        login = c.post("/api/auth/verify-pin", json={"pin": "2411"})
        assert login.status_code == 200
        hdr = {"X-Admin-Token": login.json()["token"]}

        try:
            # 1) Blok ve Toplu Daire oluşturma
            blk = c.post(
                "/api/blocks",
                json={
                    "name": "Papatya Blok",
                    "block_type": "RESIDENCE",
                    "default_quota": 1,
                    "default_overflow_policy": "BLOCK_ENTRY",
                    "sort_order": 1,
                },
                headers=hdr,
            )
            assert blk.status_code == 200, blk.text
            bid = int(blk.json()["id"])
            block_ids.append(bid)

            bulk = c.post(
                f"/api/blocks/{bid}/bulk-units",
                json={"prefix": "Daire ", "start_no": 1, "end_no": 3},
                headers=hdr,
            )
            assert bulk.status_code == 200
            assert bulk.json()["created"] == 3

            units = c.get(f"/api/groups?block_id={bid}").json()
            assert len(units) == 3
            unit_ids = [int(u["id"]) for u in units]
            group_ids.extend(unit_ids)

            # 2) Daire 1'e 2 sakin plakası ekle (kota = 1 -> 2. araç engellenmeli)
            today = now_local().date()
            for pl, name in [("34RES101", "Ayşe Demir"), ("34RES102", "Mehmet Demir")]:
                sr = c.post(
                    "/api/admin/subscribers",
                    json={
                        "plate_number": pl,
                        "owner_name": name,
                        "phone": "05321112233",
                        "start_date": today.isoformat(),
                        "end_date": "2099-12-31",
                        "is_active": True,
                        "max_concurrent_vehicles": 1,
                        "group_id": unit_ids[0],
                    },
                    headers=hdr,
                )
                assert sr.status_code == 200, sr.text
                sub_ids.append(int(sr.json()["id"]))

            e1 = ctx.service.handle_detection("ENTRY", "34RES101", 0.99, source="TEST", ignore_cooldown=True)
            assert e1["status"] == "ENTRY_OPENED"
            e2 = ctx.service.handle_detection("ENTRY", "34RES102", 0.99, source="TEST", ignore_cooldown=True)
            assert e2["status"] == "ENTRY_BLOCKED_POOL_QUOTA"

            # 3) Misafir aracı giriş & çıkış (otomatik ücretsiz geçiş)
            gp = c.post(
                "/api/guest-passes",
                json={
                    "plate_number": "34RES901",
                    "host_name": "Papatya Blok - Daire 2",
                    "pass_type": "SINGLE_EXIT",
                },
            )
            assert gp.status_code == 200
            eg = ctx.service.handle_detection("ENTRY", "34RES901", 0.98, source="TEST", ignore_cooldown=True)
            assert eg["status"] == "ENTRY_OPENED"
            ex = ctx.service.handle_detection("EXIT", "34RES901", 0.98, source="TEST", ignore_cooldown=True)
            assert ex["payment_method"] == "GUEST_PASS"
            assert ex["fee"] == 0.0

            # 4) Özel plaka (Kara Liste) + SMS + Bariyer Logu + Trafik Analitiği
            sp = c.post(
                "/api/admin/special-plates",
                json={"plate_number": "34RES999", "list_type": "BLACKLIST", "reason": "Yasaklı araç"},
                headers=hdr,
            )
            assert sp.status_code == 200
            eb = ctx.service.handle_detection("ENTRY", "34RES999", 0.98, source="TEST", ignore_cooldown=True)
            assert eb["status"] == "ENTRY_BLOCKED_BLACKLIST"

            assert c.post("/api/admin/sms/preview", json={"target_group": "ACTIVE_IN_LOT"}, headers=hdr).status_code == 200
            assert c.get("/api/admin/barrier-logs", headers=hdr).status_code == 200
            assert c.get("/api/analytics/summary", headers=hdr).status_code == 200

            # 5) Blok silme daireleri korur
            assert c.delete(f"/api/blocks/{bid}", headers=hdr).status_code == 200
            all_groups = c.get("/api/groups").json()
            for uid in unit_ids:
                g_after = next((g for g in all_groups if int(g["id"]) == uid), None)
                assert g_after is not None
                assert g_after["block_id"] is None
        finally:
            _cleanup(plates, group_ids, sub_ids, block_ids)


def test_resipark_indefinite_residents_bulk_plates_and_toggle_active():
    plates = ["34RES201", "34RES202"]
    group_ids: list[int] = []
    sub_ids: list[int] = []
    _cleanup(plates, [], [], [])

    with TestClient(app) as c:
        login = c.post("/api/auth/verify-pin", json={"pin": "2411"})
        assert login.status_code == 200
        hdr = {"X-Admin-Token": login.json()["token"]}

        try:
            gr = c.post(
                "/api/groups",
                json={
                    "name": "Gül Blok Daire 7",
                    "group_type": "RESIDENCE_UNIT",
                    "max_concurrent_vehicles": 2,
                    "overflow_policy": "BLOCK_ENTRY",
                },
                headers=hdr,
            )
            assert gr.status_code == 200
            gid = int(gr.json()["id"])
            group_ids.append(gid)

            bulk = c.post(
                f"/api/groups/{gid}/bulk-plates",
                json={"plates_text": "34RES201\n34RES202", "is_indefinite": True},
                headers=hdr,
            )
            assert bulk.status_code == 200, bulk.text
            assert bulk.json()["created"] == 2
            sub_ids.extend(int(m["id"]) for m in bulk.json()["group"]["members"])
            assert all(m["is_indefinite"] is True and m["days_left"] is None for m in bulk.json()["group"]["members"])

            t_off = c.post(f"/api/groups/{gid}/toggle-active", json={"is_active": False}, headers=hdr)
            assert t_off.status_code == 200
            assert t_off.json()["is_active"] is False

            t_on = c.post(f"/api/groups/{gid}/toggle-active", json={"is_active": True}, headers=hdr)
            assert t_on.status_code == 200
            assert t_on.json()["is_active"] is True
        finally:
            _cleanup(plates, group_ids, sub_ids, [])
