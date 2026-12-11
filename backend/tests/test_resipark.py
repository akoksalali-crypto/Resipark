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


def test_resipark_foreign_plates_for_apartments_and_group_members():
    plates = ["MAB1234", "CB4521KT", "BOAB1234", "ZH123456"]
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
                    "name": "Yabancı Plaka Daire 9",
                    "group_type": "RESIDENCE_UNIT",
                    "max_concurrent_vehicles": 3,
                    "overflow_policy": "BLOCK_ENTRY",
                },
                headers=hdr,
            )
            assert gr.status_code == 200
            gid = int(gr.json()["id"])
            group_ids.append(gid)

            today = now_local().date()
            sr = c.post(
                "/api/admin/subscribers",
                json={
                    "plate_number": "BO AB 1234",
                    "owner_name": "Hans Muller",
                    "phone": "05550001122",
                    "start_date": today.isoformat(),
                    "end_date": "2099-12-31",
                    "is_indefinite": True,
                    "is_active": True,
                    "max_concurrent_vehicles": 1,
                    "group_id": gid,
                },
                headers=hdr,
            )
            assert sr.status_code == 200, sr.text
            sub_data = sr.json()
            assert sub_data["plate_number"] == "BOAB1234"
            assert sub_data["is_foreign_plate"] is True
            sub_id = int(sub_data["id"])
            sub_ids.append(sub_id)

            ex_res = c.post(
                f"/api/admin/subscribers/{sub_id}/plates",
                json={"plate_number": "DE M AB 1234", "plate_type": "SECONDARY"},
                headers=hdr,
            )
            assert ex_res.status_code == 200, ex_res.text
            assert ex_res.json()["plate_number"] == "MAB1234"
            assert ex_res.json()["is_foreign_plate"] is True

            bulk = c.post(
                f"/api/groups/{gid}/bulk-plates",
                json={
                    "plates_text": "BG CB 4521 KT\nCH ZH 123456\nAB\n--",
                    "is_indefinite": True,
                },
                headers=hdr,
            )
            assert bulk.status_code == 200, bulk.text
            bdata = bulk.json()
            assert bdata["created"] == 2
            assert bdata["invalid"] == ["AB", "--"]
            members = bdata["group"]["members"]
            member_plates = {m["plate_number"]: m for m in members}
            assert "CB4521KT" in member_plates
            assert "ZH123456" in member_plates
            assert member_plates["CB4521KT"]["is_foreign_plate"] is True
            assert member_plates["BOAB1234"]["extra_plates"][0]["plate_number"] == "MAB1234"
            sub_ids.extend(int(m["id"]) for m in members if int(m["id"]) not in sub_ids)

            bad = c.post(
                "/api/admin/subscribers",
                json={
                    "plate_number": "AB",
                    "owner_name": "Kısa",
                    "start_date": today.isoformat(),
                    "end_date": "2099-12-31",
                    "is_indefinite": True,
                },
                headers=hdr,
            )
            assert bad.status_code == 422

            e_for = ctx.service.handle_detection(
                "ENTRY", "BG CB 4521 KT", 0.99, source="TEST", ignore_cooldown=True
            )
            assert e_for["status"] == "ENTRY_OPENED"

            groups = c.get("/api/groups").json()
            grp_match = next(g for g in groups if int(g["id"]) == gid)
            assert any(m["plate_number"] == "BOAB1234" and len(m["extra_plates"]) == 1 for m in grp_match["members"])
        finally:
            _cleanup(plates, group_ids, sub_ids, [])


def test_resipark_block_quota_update_propagates_to_existing_units():
    group_ids: list[int] = []
    block_ids: list[int] = []

    with TestClient(app) as c:
        login = c.post("/api/auth/verify-pin", json={"pin": "2411"})
        assert login.status_code == 200
        hdr = {"X-Admin-Token": login.json()["token"]}

        try:
            blk = c.post(
                "/api/blocks",
                json={
                    "name": "B Blok Test",
                    "block_type": "RESIDENCE",
                    "default_quota": 2,
                    "default_overflow_policy": "BLOCK_ENTRY",
                },
                headers=hdr,
            )
            assert blk.status_code == 200, blk.text
            bid = int(blk.json()["id"])
            block_ids.append(bid)

            bulk = c.post(
                f"/api/blocks/{bid}/bulk-units",
                json={"prefix": "Daire", "start_no": 1, "end_no": 3},
                headers=hdr,
            )
            assert bulk.status_code == 200, bulk.text
            units = c.get(f"/api/groups?block_id={bid}").json()
            assert len(units) == 3
            group_ids.extend(int(u["id"]) for u in units)
            assert all(u["max_concurrent_vehicles"] == 2 for u in units)

            blocks_before = c.get("/api/blocks").json()
            b_before = next(b for b in blocks_before if int(b["id"]) == bid)
            assert b_before["total_quota"] == 6

            upd_sync = c.put(
                f"/api/blocks/{bid}",
                json={
                    "name": "B Blok Test",
                    "block_type": "RESIDENCE",
                    "default_quota": 1,
                    "default_overflow_policy": "BLOCK_ENTRY",
                },
                headers=hdr,
            )
            assert upd_sync.status_code == 200, upd_sync.text
            assert upd_sync.json()["default_quota"] == 1
            assert upd_sync.json()["total_quota"] == 3

            units_after = c.get(f"/api/groups?block_id={bid}").json()
            assert all(u["max_concurrent_vehicles"] == 1 for u in units_after)

            upd_nosync = c.put(
                f"/api/blocks/{bid}",
                json={
                    "name": "B Blok Test",
                    "block_type": "RESIDENCE",
                    "default_quota": 3,
                    "default_overflow_policy": "BLOCK_ENTRY",
                    "apply_to_existing_units": False,
                },
                headers=hdr,
            )
            assert upd_nosync.status_code == 200, upd_nosync.text
            assert upd_nosync.json()["default_quota"] == 3
            assert upd_nosync.json()["total_quota"] == 3

            units_kept = c.get(f"/api/groups?block_id={bid}").json()
            assert all(u["max_concurrent_vehicles"] == 1 for u in units_kept)
        finally:
            _cleanup([], group_ids, [], block_ids)


def test_resipark_zero_quota_apartment_blocks_entry_and_updates_block_total():
    plates = ["34ZER01"]
    group_ids: list[int] = []
    sub_ids: list[int] = []
    block_ids: list[int] = []
    _cleanup(plates, [], [], [])

    with TestClient(app) as c:
        login = c.post("/api/auth/verify-pin", json={"pin": "2411"})
        assert login.status_code == 200
        hdr = {"X-Admin-Token": login.json()["token"]}

        try:
            blk = c.post(
                "/api/blocks",
                json={
                    "name": "C Blok Sıfır",
                    "block_type": "RESIDENCE",
                    "default_quota": 1,
                    "default_overflow_policy": "BLOCK_ENTRY",
                },
                headers=hdr,
            )
            assert blk.status_code == 200, blk.text
            bid = int(blk.json()["id"])
            block_ids.append(bid)

            gr = c.post(
                "/api/groups",
                json={
                    "name": "C Blok - Daire 1",
                    "block_id": bid,
                    "unit_no": "Daire 1",
                    "group_type": "RESIDENCE_UNIT",
                    "max_concurrent_vehicles": 0,
                    "overflow_policy": "BLOCK_ENTRY",
                },
                headers=hdr,
            )
            assert gr.status_code == 200, gr.text
            assert gr.json()["max_concurrent_vehicles"] == 0
            gid = int(gr.json()["id"])
            group_ids.append(gid)

            blocks_list = c.get("/api/blocks").json()
            b_item = next(b for b in blocks_list if int(b["id"]) == bid)
            assert b_item["total_quota"] == 0

            today = now_local().date()
            sr = c.post(
                "/api/admin/subscribers",
                json={
                    "plate_number": "34ZER01",
                    "owner_name": "Zero Kota Sakin",
                    "start_date": today.isoformat(),
                    "end_date": "2099-12-31",
                    "is_indefinite": True,
                    "is_active": True,
                    "group_id": gid,
                },
                headers=hdr,
            )
            assert sr.status_code == 200, sr.text
            sub_ids.append(int(sr.json()["id"]))

            blocked = ctx.service.handle_detection(
                "ENTRY", "34ZER01", 0.99, source="TEST", ignore_cooldown=True
            )
            assert blocked["status"] == "ENTRY_BLOCKED_POOL_QUOTA"
            assert blocked["max_concurrent"] == 0
            assert blocked["active_count"] == 0

            bulk = c.post(
                f"/api/blocks/{bid}/bulk-units",
                json={"prefix": "Daire", "start_no": 2, "end_no": 3, "max_concurrent_vehicles": 0},
                headers=hdr,
            )
            assert bulk.status_code == 200, bulk.text
            units = c.get(f"/api/groups?block_id={bid}").json()
            group_ids.extend(int(u["id"]) for u in units if int(u["id"]) not in group_ids)
            assert all(u["max_concurrent_vehicles"] == 0 for u in units)

            upd_zero = c.put(
                f"/api/blocks/{bid}",
                json={
                    "name": "C Blok Sıfır",
                    "block_type": "RESIDENCE",
                    "default_quota": 0,
                    "default_overflow_policy": "BLOCK_ENTRY",
                },
                headers=hdr,
            )
            assert upd_zero.status_code == 200, upd_zero.text
            assert upd_zero.json()["default_quota"] == 0
            assert upd_zero.json()["total_quota"] == 0
        finally:
            _cleanup(plates, group_ids, sub_ids, block_ids)


def test_resipark_unregistered_entry_optional_visit_unit():
    plates = ["34UNR101", "34UNR102", "34UNR103", "34UNR104"]
    group_ids: list[int] = []
    _cleanup(plates, [], [], [])

    with TestClient(app) as c:
        login = c.post("/api/auth/verify-pin", json={"pin": "2411"})
        assert login.status_code == 200
        hdr = {"X-Admin-Token": login.json()["token"]}

        try:
            gr = c.post(
                "/api/groups",
                json={
                    "name": "A Blok - Daire 5",
                    "group_type": "RESIDENCE_UNIT",
                    "max_concurrent_vehicles": 1,
                    "overflow_policy": "BLOCK_ENTRY",
                },
                headers=hdr,
            )
            assert gr.status_code == 200, gr.text
            gid = int(gr.json()["id"])
            group_ids.append(gid)

            # 1) Birim ID ile (etiket otomatik çözümlenir)
            r1 = c.post(
                "/api/parking/entry/manual",
                json={"plate": "34UNR101", "visit_group_id": gid},
            )
            assert r1.status_code == 200, r1.text
            s1 = r1.json()["session"]
            assert s1["visit_group_id"] == gid
            assert s1["visit_unit_label"] == "A Blok - Daire 5"

            # 2) Yalnızca serbest metin birim adı ile
            r2 = c.post(
                "/api/parking/entry/manual",
                json={"plate": "34UNR102", "visit_unit_label": "Yönetim Ofisi"},
            )
            assert r2.status_code == 200, r2.text
            s2 = r2.json()["session"]
            assert s2["visit_group_id"] is None
            assert s2["visit_unit_label"] == "Yönetim Ofisi"

            # 3) Opsiyonel: birim girilmeden giriş
            r3 = c.post("/api/parking/entry/manual", json={"plate": "34UNR103"})
            assert r3.status_code == 200, r3.text
            s3 = r3.json()["session"]
            assert s3["visit_group_id"] is None
            assert s3["visit_unit_label"] is None

            # 4) Engellenen kayıtsız araç -> /api/barrier/ENTRY/open ile birim seçilerek içeri alma
            blk = ctx.service.handle_detection(
                "ENTRY", "34UNR104", 0.99, source="TEST", ignore_cooldown=True
            )
            assert blk["status"] == "ENTRY_BLOCKED_UNREGISTERED"
            admit = c.post(
                "/api/barrier/ENTRY/open",
                json={"visit_group_id": gid, "notes": "Kurye girişi"},
            )
            assert admit.status_code == 200, admit.text
            s4 = admit.json()["session"]
            assert s4["plate_number"] == "34UNR104"
            assert s4["visit_group_id"] == gid
            assert s4["visit_unit_label"] == "A Blok - Daire 5"

            active = c.get("/api/parking/active").json()
            by_plate = {row["plate_number"]: row for row in active}
            assert by_plate["34UNR101"]["visit_unit_label"] == "A Blok - Daire 5"
            assert by_plate["34UNR102"]["visit_unit_label"] == "Yönetim Ofisi"
            assert by_plate["34UNR103"]["visit_unit_label"] is None

            hist = c.get("/api/admin/sessions", headers=hdr).json()
            h_by_plate = {row["plate_number"]: row for row in hist}
            assert h_by_plate["34UNR101"]["visit_unit_label"] == "A Blok - Daire 5"
            assert h_by_plate["34UNR104"]["visit_group_id"] == gid

            logs = c.get("/api/admin/barrier-logs", headers=hdr).json()
            assert any(
                l.get("plate_number") == "34UNR101" and "A Blok - Daire 5" in (l.get("notes") or "")
                for l in logs
            )
        finally:
            _cleanup(plates, group_ids, [], [])
