"""Daire/Şirket havuz kotaları (subscriber_groups) ve misafir araç geçişleri (guest_passes) API'leri."""
from __future__ import annotations

import re
from datetime import date, datetime, timedelta
from typing import Any, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field, model_validator
from sqlalchemy import and_, delete, insert, select, update
from sqlalchemy.exc import IntegrityError

from core import edition_manager
from core.anpr_engine import format_plate, is_valid_plate, normalize_foreign_plate, normalize_manual_plate, normalize_plate
from core.parking_service import now_local
from database import db
from state import ctx

router = APIRouter(prefix="/api", tags=["groups-guest-passes"])
_pool_deps = [Depends(edition_manager.require_feature("feature_pool_quotas", "Blok & Daire / Şirket Havuzu"))]
_guest_deps = [Depends(edition_manager.require_feature("feature_guest_passes", "Misafir Araç Geçişi"))]

SB = db.site_blocks
SG = db.subscriber_groups
GP = db.guest_passes
SUB = db.subscribers
SP = db.subscriber_plates
PS = db.parking_sessions
INDEFINITE_END_DATE = date(2099, 12, 31)


def _engine():
    try:
        return db.get_engine()
    except RuntimeError as exc:
        raise HTTPException(503, str(exc)) from exc


def _emit(event: str, data: Any):
    if ctx.service is not None:
        ctx.service.emit(event, data)


def _normalize_any_plate(raw: str) -> str:
    norm = normalize_manual_plate(raw, allow_foreign=True)
    if norm is None:
        raise ValueError(f"Geçersiz plaka formatı: {raw}")
    return norm


# ================================================================== BLOKLAR (Site / Plaza)
class BlockIn(BaseModel):
    name: str = Field(..., min_length=1, max_length=80)
    block_type: Literal["RESIDENCE", "COMMERCIAL"] = "RESIDENCE"
    default_quota: int = Field(1, ge=0, le=500)
    default_overflow_policy: Literal["HOURLY_TARIFF", "BLOCK_ENTRY"] = "BLOCK_ENTRY"
    sort_order: int = Field(0, ge=0, le=9999)
    is_active: bool = True

    @model_validator(mode="after")
    def _clean(self):
        self.name = self.name.strip()
        if not self.name:
            raise ValueError("Blok adı boş olamaz")
        return self


class BlockUpdateIn(BlockIn):
    apply_to_existing_units: bool = True


class BulkUnitsIn(BaseModel):
    prefix: str = Field("Daire", max_length=32)
    start_no: int = Field(1, ge=1, le=9999)
    end_no: int = Field(10, ge=1, le=9999)
    max_concurrent_vehicles: Optional[int] = Field(default=None, ge=0, le=500)
    overflow_policy: Optional[Literal["HOURLY_TARIFF", "BLOCK_ENTRY"]] = None

    @model_validator(mode="after")
    def _check(self):
        self.prefix = (self.prefix or "").strip()[:32]
        if self.end_no < self.start_no:
            raise ValueError("Bitiş numarası başlangıçtan küçük olamaz")
        if (self.end_no - self.start_no + 1) > 200:
            raise ValueError("Tek seferde en fazla 200 daire/ofis üretilebilir")
        return self


def _load_blocks_with_stats(conn) -> list[dict]:
    blocks = conn.execute(select(SB).order_by(SB.c.sort_order.asc(), SB.c.name.asc())).all()
    if not blocks:
        return []
    groups = _load_groups_with_occupancy(conn)
    by_block: dict[int, list[dict]] = {}
    for g in groups:
        bid = g.get("block_id")
        if bid is not None:
            by_block.setdefault(int(bid), []).append(g)

    out: list[dict] = []
    for b in blocks:
        bid = int(b.id)
        units = by_block.get(bid, [])
        d = dict(b._mapping)
        d["id"] = bid
        d["is_active"] = bool(d["is_active"])
        raw_dq = d.get("default_quota")
        d["default_quota"] = 1 if raw_dq is None else max(0, int(raw_dq))
        d["sort_order"] = int(d.get("sort_order") or 0)
        d["unit_count"] = len(units)
        d["member_count"] = sum(int(u.get("member_count") or 0) for u in units)
        d["active_count"] = sum(int(u.get("active_count") or 0) for u in units)
        d["total_quota"] = sum(int(u.get("max_concurrent_vehicles") or 0) for u in units)
        out.append(d)
    return out


@router.get("/blocks", dependencies=_pool_deps)
def list_blocks():
    with _engine().connect() as conn:
        return _load_blocks_with_stats(conn)


@router.post("/blocks", dependencies=_pool_deps)
def create_block(body: BlockIn):
    now_ts = now_local()
    try:
        with _engine().begin() as conn:
            res = conn.execute(insert(SB).values(**body.model_dump(), created_at=now_ts))
            bid = int(res.inserted_primary_key[0])
            created = next(b for b in _load_blocks_with_stats(conn) if b["id"] == bid)
    except IntegrityError as exc:
        raise HTTPException(409, f"'{body.name}' bloğu zaten kayıtlı.") from exc
    _emit("GROUPS_CHANGED", {"block_id": bid})
    return created


@router.put("/blocks/{block_id}", dependencies=_pool_deps)
def update_block(block_id: int, body: BlockUpdateIn):
    block_vals = body.model_dump(exclude={"apply_to_existing_units"})
    try:
        with _engine().begin() as conn:
            res = conn.execute(update(SB).where(SB.c.id == block_id).values(**block_vals))
            if res.rowcount == 0:
                raise HTTPException(404, "Blok bulunamadı")
            if body.apply_to_existing_units:
                conn.execute(
                    update(SG)
                    .where(SG.c.block_id == block_id)
                    .values(
                        max_concurrent_vehicles=body.default_quota,
                        overflow_policy=body.default_overflow_policy,
                    )
                )
            updated = next(b for b in _load_blocks_with_stats(conn) if b["id"] == block_id)
    except IntegrityError as exc:
        raise HTTPException(409, f"'{body.name}' bloğu zaten kayıtlı.") from exc
    _emit("GROUPS_CHANGED", {"block_id": block_id})
    return updated


@router.delete("/blocks/{block_id}", dependencies=_pool_deps)
def delete_block(block_id: int):
    with _engine().begin() as conn:
        conn.execute(update(SG).where(SG.c.block_id == block_id).values(block_id=None))
        res = conn.execute(delete(SB).where(SB.c.id == block_id))
        if res.rowcount == 0:
            raise HTTPException(404, "Blok bulunamadı")
    _emit("GROUPS_CHANGED", {"block_id": block_id})
    return {"deleted": True, "id": block_id}


@router.post("/blocks/{block_id}/bulk-units", dependencies=_pool_deps)
def bulk_create_units(block_id: int, body: BulkUnitsIn):
    now_ts = now_local()
    created = 0
    skipped = 0
    with _engine().begin() as conn:
        blk = conn.execute(select(SB).where(SB.c.id == block_id)).first()
        if blk is None:
            raise HTTPException(404, "Blok bulunamadı")
        existing_rows = conn.execute(
            select(SG.c.unit_no, SG.c.name).where(SG.c.block_id == block_id)
        ).all()
        existing_units = {(r.unit_no or "").strip().lower() for r in existing_rows if r.unit_no}
        existing_names = {(r.name or "").strip().lower() for r in existing_rows}

        g_type = "RESIDENCE_UNIT" if (blk.block_type or "").upper() == "RESIDENCE" else "CORPORATE"
        if body.max_concurrent_vehicles is not None:
            quota = int(body.max_concurrent_vehicles)
        elif blk.default_quota is not None:
            quota = int(blk.default_quota)
        else:
            quota = 1
        policy = (body.overflow_policy or blk.default_overflow_policy or "BLOCK_ENTRY").upper()

        rows_to_insert: list[dict[str, Any]] = []
        for num in range(body.start_no, body.end_no + 1):
            unit_lbl = f"{body.prefix} {num}".strip() if body.prefix else str(num)
            full_name = f"{blk.name} - {unit_lbl}"[:120]
            if unit_lbl.lower() in existing_units or full_name.lower() in existing_names:
                skipped += 1
                continue
            rows_to_insert.append(
                {
                    "block_id": block_id,
                    "unit_no": unit_lbl[:32],
                    "name": full_name,
                    "group_type": g_type,
                    "max_concurrent_vehicles": quota,
                    "overflow_policy": policy,
                    "is_active": True,
                    "created_at": now_ts,
                }
            )
            created += 1
        if rows_to_insert:
            conn.execute(insert(SG), rows_to_insert)

    _emit("GROUPS_CHANGED", {"block_id": block_id, "bulk_created": created})
    return {"block_id": block_id, "created": created, "skipped": skipped}


# ================================================================== HAVUZ GRUPLARI
class GroupIn(BaseModel):
    name: str = Field("", max_length=120)
    block_id: Optional[int] = Field(default=None, ge=1)
    unit_no: Optional[str] = Field(default=None, max_length=32)
    group_type: Literal["RESIDENCE_UNIT", "CORPORATE"] = "CORPORATE"
    max_concurrent_vehicles: int = Field(1, ge=0, le=500)
    overflow_policy: Literal["HOURLY_TARIFF", "BLOCK_ENTRY"] = "HOURLY_TARIFF"
    contact_name: Optional[str] = Field(default=None, max_length=100)
    contact_phone: Optional[str] = Field(default=None, max_length=25)
    tax_id: Optional[str] = Field(default=None, max_length=11)
    is_active: bool = True

    @model_validator(mode="after")
    def _clean(self):
        self.name = (self.name or "").strip()
        if self.unit_no is not None:
            self.unit_no = self.unit_no.strip()[:32] or None
        if not self.name and not (self.block_id is not None and self.unit_no):
            raise ValueError("Grup/Daire adı veya Blok + Daire No girilmelidir")
        if self.contact_name is not None:
            self.contact_name = self.contact_name.strip() or None
        if self.contact_phone is not None:
            self.contact_phone = self.contact_phone.strip() or None
        if self.tax_id is not None:
            digits = "".join(ch for ch in self.tax_id.strip() if ch.isdigit())
            self.tax_id = digits or None
        return self


def _load_groups_with_occupancy(
    conn,
    group_id: int | None = None,
    block_id: int | None = None,
) -> list[dict]:
    stmt = select(SG).order_by(SG.c.name)
    if group_id is not None:
        stmt = stmt.where(SG.c.id == group_id)
    elif block_id is not None:
        if block_id == 0:
            stmt = stmt.where(SG.c.block_id.is_(None))
        else:
            stmt = stmt.where(SG.c.block_id == block_id)
    groups = conn.execute(stmt).all()
    if not groups:
        return []

    block_names = {
        int(b.id): b.name
        for b in conn.execute(select(SB.c.id, SB.c.name)).all()
    }

    today = date.today()
    gids = [int(g.id) for g in groups]
    sub_rows = conn.execute(
        select(
            SUB.c.id,
            SUB.c.group_id,
            SUB.c.plate_number,
            SUB.c.owner_name,
            SUB.c.phone,
            SUB.c.is_active,
            SUB.c.is_indefinite,
            SUB.c.start_date,
            SUB.c.end_date,
        ).where(SUB.c.group_id.in_(gids))
    ).all()
    members_by_group: dict[int, list[dict]] = {gid: [] for gid in gids}
    sub_to_group: dict[int, int] = {}
    sub_ids_list = [int(sr.id) for sr in sub_rows]
    extra_by_sub: dict[int, list[dict]] = {}
    if sub_ids_list:
        extra_rows = conn.execute(
            select(
                SP.c.id,
                SP.c.subscriber_id,
                SP.c.plate_number,
                SP.c.plate_type,
                SP.c.is_active,
            )
            .where(and_(SP.c.subscriber_id.in_(sub_ids_list), SP.c.plate_type != "PRIMARY"))
            .order_by(SP.c.id)
        ).all()
        for er in extra_rows:
            extra_by_sub.setdefault(int(er.subscriber_id), []).append(
                {
                    "id": int(er.id),
                    "plate_number": er.plate_number,
                    "plate_display": format_plate(er.plate_number),
                    "plate_type": er.plate_type,
                    "is_active": bool(er.is_active),
                    "is_foreign_plate": not is_valid_plate(er.plate_number),
                }
            )
    for sr in sub_rows:
        gid = int(sr.group_id)
        sub_id = int(sr.id)
        sub_to_group[sub_id] = gid
        is_indef = bool(getattr(sr, "is_indefinite", False))
        members_by_group.setdefault(gid, []).append(
            {
                "id": sub_id,
                "plate_number": sr.plate_number,
                "plate_display": format_plate(sr.plate_number),
                "is_foreign_plate": not is_valid_plate(sr.plate_number),
                "extra_plates": extra_by_sub.get(sub_id, []),
                "owner_name": sr.owner_name or "",
                "phone": sr.phone or "",
                "is_active": bool(sr.is_active),
                "is_indefinite": is_indef,
                "start_date": sr.start_date.isoformat() if sr.start_date else None,
                "end_date": sr.end_date.isoformat() if sr.end_date else None,
                "days_left": None if (is_indef or sr.end_date is None) else (sr.end_date - today).days,
            }
        )

    active_by_group: dict[int, list[dict]] = {gid: [] for gid in gids}
    if sub_to_group:
        sess_rows = conn.execute(
            select(PS.c.id, PS.c.plate_number, PS.c.entry_time, PS.c.subscriber_id, PS.c.is_foreign_plate, PS.c.country_code)
            .where(and_(PS.c.status == "ACTIVE", PS.c.subscriber_id.in_(list(sub_to_group.keys()))))
            .order_by(PS.c.entry_time.desc())
        ).all()
        for ar in sess_rows:
            gid = sub_to_group.get(int(ar.subscriber_id))
            if gid is not None:
                is_for = bool(getattr(ar, "is_foreign_plate", False))
                cc = getattr(ar, "country_code", None) or ("INT" if is_for else "TR")
                active_by_group.setdefault(gid, []).append(
                    {
                        "session_id": int(ar.id),
                        "plate_number": ar.plate_number,
                        "plate_display": format_plate(ar.plate_number),
                        "is_foreign_plate": is_for,
                        "country_code": cc,
                        "entry_time": ar.entry_time.isoformat() if ar.entry_time else None,
                    }
                )

    out: list[dict] = []
    for g in groups:
        gid = int(g.id)
        active_list = active_by_group.get(gid, [])
        members = members_by_group.get(gid, [])
        d = dict(g._mapping)
        bid = getattr(g, "block_id", None)
        d["id"] = gid
        d["block_id"] = int(bid) if bid is not None else None
        d["block_name"] = block_names.get(int(bid)) if bid is not None else None
        d["unit_no"] = getattr(g, "unit_no", None)
        d["is_active"] = bool(d["is_active"])
        raw_mc = d.get("max_concurrent_vehicles")
        d["max_concurrent_vehicles"] = 1 if raw_mc is None else max(0, int(raw_mc))
        d["member_count"] = len(members)
        d["active_member_count"] = sum(1 for m in members if m.get("is_active"))
        d["members"] = members
        d["active_count"] = len(active_list)
        d["active_plates"] = active_list
        out.append(d)
    return out


@router.get("/groups", dependencies=_pool_deps)
def list_groups(block_id: Optional[int] = Query(None, ge=0)):
    with _engine().connect() as conn:
        return _load_groups_with_occupancy(conn, block_id=block_id)


def _prepare_group_payload(conn, body: GroupIn) -> dict[str, Any]:
    payload = body.model_dump()
    if body.block_id is not None:
        blk = conn.execute(select(SB).where(SB.c.id == body.block_id)).first()
        if blk is None:
            raise HTTPException(404, "Seçilen blok bulunamadı")
        if not payload["name"] and body.unit_no:
            payload["name"] = f"{blk.name} - {body.unit_no}"[:120]
    if not payload["name"]:
        raise HTTPException(400, "Daire / Grup adı boş olamaz")
    return payload


@router.post("/groups", dependencies=_pool_deps)
def create_group(body: GroupIn):
    now_ts = now_local()
    with _engine().begin() as conn:
        payload = _prepare_group_payload(conn, body)
        res = conn.execute(insert(SG).values(**payload, created_at=now_ts))
        gid = int(res.inserted_primary_key[0])
        created = _load_groups_with_occupancy(conn, gid)[0]
    _emit("GROUPS_CHANGED", {"id": gid})
    return created


@router.put("/groups/{group_id}", dependencies=_pool_deps)
def update_group(group_id: int, body: GroupIn):
    with _engine().begin() as conn:
        payload = _prepare_group_payload(conn, body)
        res = conn.execute(update(SG).where(SG.c.id == group_id).values(**payload))
        if res.rowcount == 0:
            raise HTTPException(404, "Havuz grubu bulunamadı")
        updated = _load_groups_with_occupancy(conn, group_id)[0]
    _emit("GROUPS_CHANGED", {"id": group_id})
    return updated


@router.delete("/groups/{group_id}", dependencies=_pool_deps)
def delete_group(group_id: int):
    with _engine().begin() as conn:
        conn.execute(update(SUB).where(SUB.c.group_id == group_id).values(group_id=None))
        res = conn.execute(delete(SG).where(SG.c.id == group_id))
        if res.rowcount == 0:
            raise HTTPException(404, "Havuz grubu bulunamadı")
    _emit("GROUPS_CHANGED", {"id": group_id})
    return {"deleted": True, "id": group_id}


class BulkGroupPlatesIn(BaseModel):
    plates_text: str = ""
    plates: list[str] = Field(default_factory=list)
    owner_name: str = Field("", max_length=100)
    phone: str = Field("", max_length=20)
    is_indefinite: bool = True
    start_date: Optional[date] = None
    end_date: Optional[date] = None


class GroupToggleActiveIn(BaseModel):
    is_active: Optional[bool] = None


@router.post("/groups/{group_id}/bulk-plates", dependencies=_pool_deps)
def bulk_add_group_plates(group_id: int, body: BulkGroupPlatesIn):
    raw_items: list[str] = list(body.plates or [])
    if body.plates_text.strip():
        raw_items.extend(re.split(r"[\r\n,;]+", body.plates_text))
    cleaned_raw = [x.strip() for x in raw_items if x and x.strip()]
    if not cleaned_raw:
        raise HTTPException(400, "En az bir plaka girmelisiniz.")

    invalid: list[str] = []
    normalized: list[str] = []
    seen_norm: set[str] = set()
    for item in cleaned_raw:
        norm = normalize_manual_plate(item, allow_foreign=True)
        if norm is None:
            invalid.append(item)
            continue
        if norm not in seen_norm:
            seen_norm.add(norm)
            normalized.append(norm)

    today = date.today()
    s_date = body.start_date or today
    if body.is_indefinite:
        e_date = max(s_date, INDEFINITE_END_DATE)
    else:
        e_date = body.end_date or (s_date + timedelta(days=30))
        if e_date < s_date:
            raise HTTPException(400, "Bitiş tarihi başlangıçtan önce olamaz.")

    created = 0
    skipped = 0
    conflicts: list[str] = []
    with _engine().begin() as conn:
        grow = conn.execute(select(SG).where(SG.c.id == group_id)).first()
        if grow is None:
            raise HTTPException(404, "Havuz grubu bulunamadı")
        eff_owner = body.owner_name.strip() or grow.name
        eff_phone = body.phone.strip() or (getattr(grow, "contact_phone", None) or "")
        grp_active = bool(grow.is_active)

        for plate in normalized:
            existing = conn.execute(select(SUB.c.id, SUB.c.group_id).where(SUB.c.plate_number == plate)).first()
            if existing is not None:
                if existing.group_id == group_id:
                    skipped += 1
                else:
                    conflicts.append(plate)
                continue
            res = conn.execute(
                insert(SUB).values(
                    plate_number=plate,
                    owner_name=eff_owner[:100],
                    phone=eff_phone[:20],
                    start_date=s_date,
                    end_date=e_date,
                    is_indefinite=bool(body.is_indefinite),
                    is_active=grp_active,
                    max_concurrent_vehicles=1,
                    sms_allowed=True,
                    preferred_notify_channel="SMS",
                    group_id=group_id,
                )
            )
            sub_id = int(res.inserted_primary_key[0])
            conn.execute(
                insert(SP).values(
                    subscriber_id=sub_id,
                    plate_number=plate,
                    plate_type="PRIMARY",
                    is_active=grp_active,
                )
            )
            created += 1

        updated_group = _load_groups_with_occupancy(conn, group_id)[0]

    _emit("GROUPS_CHANGED", {"id": group_id, "bulk_plates": created})
    return {
        "group_id": group_id,
        "created": created,
        "skipped": skipped,
        "invalid": invalid,
        "conflicts": conflicts,
        "group": updated_group,
    }


@router.post("/groups/{group_id}/toggle-active", dependencies=_pool_deps)
def toggle_group_active(group_id: int, body: Optional[GroupToggleActiveIn] = None):
    with _engine().begin() as conn:
        grow = conn.execute(select(SG).where(SG.c.id == group_id)).first()
        if grow is None:
            raise HTTPException(404, "Havuz grubu bulunamadı")
        target = (not bool(grow.is_active)) if (body is None or body.is_active is None) else bool(body.is_active)
        conn.execute(update(SG).where(SG.c.id == group_id).values(is_active=target))
        sub_rows = conn.execute(select(SUB.c.id).where(SUB.c.group_id == group_id)).all()
        sub_ids = [int(r.id) for r in sub_rows]
        if sub_ids:
            conn.execute(update(SUB).where(SUB.c.id.in_(sub_ids)).values(is_active=target))
            conn.execute(
                update(SP)
                .where(and_(SP.c.subscriber_id.in_(sub_ids), SP.c.plate_type == "PRIMARY"))
                .values(is_active=target)
            )
        updated_group = _load_groups_with_occupancy(conn, group_id)[0]
    _emit("GROUPS_CHANGED", {"id": group_id, "is_active": target})
    return {
        "group_id": group_id,
        "is_active": target,
        "affected_members": len(sub_ids),
        "group": updated_group,
    }


# ================================================================== MİSAFİR GEÇİŞLERİ
class GuestPassIn(BaseModel):
    plate_number: str = Field(..., min_length=4, max_length=20)
    host_name: str = Field(..., min_length=2, max_length=100)
    pass_type: Literal["FREE_WINDOW", "DISCOUNT_MINUTES", "SINGLE_EXIT"] = "FREE_WINDOW"
    discount_minutes: int = Field(0, ge=0, le=10080)
    hours: Optional[int] = Field(default=None, ge=1, le=720)
    valid_from: Optional[datetime] = None
    valid_until: Optional[datetime] = None
    created_by: str = Field("OPERATOR", max_length=64)

    @model_validator(mode="after")
    def _validate(self):
        self.plate_number = _normalize_any_plate(self.plate_number)
        self.host_name = self.host_name.strip()
        now_ts = now_local()
        if self.valid_from is not None:
            vf = self.valid_from.replace(tzinfo=None, microsecond=0)
            if abs((vf - now_ts).total_seconds()) <= 180:
                vf = now_ts - timedelta(seconds=5)
            self.valid_from = vf
        else:
            self.valid_from = now_ts - timedelta(seconds=5)

        if self.valid_until is not None and self.hours is None:
            self.valid_until = self.valid_until.replace(tzinfo=None, microsecond=0)
        else:
            hrs = int(self.hours or 24)
            self.valid_until = now_ts + timedelta(hours=hrs)

        if self.valid_until < self.valid_from:
            raise ValueError("Bitiş zamanı başlangıçtan önce olamaz")
        if self.pass_type == "DISCOUNT_MINUTES" and self.discount_minutes <= 0:
            raise ValueError("İndirim tipi için discount_minutes > 0 olmalıdır")
        if self.pass_type != "DISCOUNT_MINUTES":
            self.discount_minutes = 0
        self.created_by = (self.created_by or "OPERATOR").strip()[:64]
        return self


def _guest_pass_out(row, now_ts: datetime | None = None) -> dict:
    ref = now_ts or now_local()
    d = dict(row._mapping)
    d["plate_display"] = format_plate(d["plate_number"])
    d["is_used"] = bool(d["is_used"])
    if d.get("receipt_amount") is not None:
        d["receipt_amount"] = round(float(d["receipt_amount"]), 2)
    if d.get("waived_amount") is not None:
        d["waived_amount"] = round(float(d["waived_amount"]), 2)
    d["is_expired"] = bool(d["valid_until"] < ref)
    d["is_effective"] = (not d["is_used"]) and (d["valid_from"] <= ref + timedelta(seconds=60) <= d["valid_until"] + timedelta(seconds=60))
    return d


@router.get("/guest-passes", dependencies=_guest_deps)
def list_guest_passes(
    active_only: bool = Query(False),
    q: Optional[str] = Query(None),
    limit: int = Query(200, ge=1, le=1000),
):
    now_ts = now_local()
    stmt = select(GP).order_by(GP.c.id.desc()).limit(limit)
    if active_only:
        stmt = stmt.where(and_(GP.c.is_used.is_(False), GP.c.valid_until >= now_ts))
    if q:
        term = "".join(ch for ch in q.upper() if ch.isalnum())
        stmt = stmt.where(GP.c.plate_number.like(f"%{term}%") | GP.c.host_name.like(f"%{q}%"))
    with _engine().connect() as conn:
        rows = conn.execute(stmt).all()
    return [_guest_pass_out(r, now_ts) for r in rows]


@router.post("/guest-passes", dependencies=_guest_deps)
def create_guest_pass(body: GuestPassIn):
    now_ts = now_local()
    with _engine().begin() as conn:
        res = conn.execute(
            insert(GP).values(
                plate_number=body.plate_number,
                host_name=body.host_name,
                pass_type=body.pass_type,
                discount_minutes=body.discount_minutes,
                valid_from=body.valid_from,
                valid_until=body.valid_until,
                is_used=False,
                created_by=body.created_by,
                created_at=now_ts,
            )
        )
        pid = int(res.inserted_primary_key[0])
        row = conn.execute(select(GP).where(GP.c.id == pid)).first()
    _emit("GUEST_PASSES_CHANGED", {"id": pid, "plate_number": body.plate_number})
    _emit("SESSIONS_CHANGED", {})
    return _guest_pass_out(row, now_ts)


@router.delete("/guest-passes/{pass_id}", dependencies=_guest_deps)
def delete_guest_pass(pass_id: int):
    with _engine().begin() as conn:
        conn.execute(delete(db.validation_receipts).where(db.validation_receipts.c.guest_pass_id == pass_id))
        res = conn.execute(delete(GP).where(GP.c.id == pass_id))
        if res.rowcount == 0:
            raise HTTPException(404, "Misafir geçiş kaydı bulunamadı")
    _emit("GUEST_PASSES_CHANGED", {"id": pass_id})
    _emit("SESSIONS_CHANGED", {})
    return {"deleted": True, "id": pass_id}
