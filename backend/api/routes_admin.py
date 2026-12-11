"""Yönetim uç noktaları: tarifeler, aboneler, bariyer logları, sistem ayarları, raporlar."""
from __future__ import annotations

from datetime import date, datetime, time as dt_time, timedelta
from decimal import Decimal
from typing import Literal, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import Response
from pydantic import BaseModel, Field, model_validator
from sqlalchemy import and_, delete, insert, select, update
from sqlalchemy.exc import IntegrityError

from core import camera_discovery, contract_service, edition_manager, maintenance, receipt_printer, server_control, sms_service
from core.anpr_engine import format_plate, is_valid_plate, normalize_manual_plate, normalize_plate
from core.auth import require_admin
from core.hardware_relay import RelayController
from core.parking_service import ServiceError
from core.settings_store import SECRET_KEYS, settings
from database import db
from state import ctx

router = APIRouter(prefix="/api/admin", tags=["admin"], dependencies=[Depends(require_admin)])
INDEFINITE_END_DATE = date(2099, 12, 31)


def _engine():
    try:
        return db.get_engine()
    except RuntimeError as exc:
        raise HTTPException(503, str(exc)) from exc


def _row(r) -> dict:
    d = dict(r._mapping)
    for k, v in d.items():
        if isinstance(v, Decimal):
            d[k] = float(v)
    return d


# ================================================================== TARİFELER
class TariffIn(BaseModel):
    name: str = Field(..., min_length=1, max_length=50)
    min_minutes: int = Field(..., ge=0)
    max_minutes: int = Field(..., ge=0)
    price: float = Field(..., ge=0)
    is_daily_cap: bool = False

    @model_validator(mode="after")
    def _check(self):
        if self.max_minutes < self.min_minutes:
            raise ValueError("max_minutes, min_minutes değerinden küçük olamaz")
        return self


_tariff_deps = [Depends(edition_manager.require_feature("feature_paid_tariffs", "Ücretli Tarifeler"))]


def _tariffs_changed():
    if ctx.service:
        ctx.service.emit("SESSIONS_CHANGED", {})


@router.get("/tariffs", dependencies=_tariff_deps)
def list_tariffs():
    with _engine().connect() as conn:
        rows = conn.execute(select(db.tariffs).order_by(db.tariffs.c.min_minutes)).all()
    return [_row(r) for r in rows]


@router.post("/tariffs", dependencies=_tariff_deps)
def create_tariff(t: TariffIn):
    with _engine().begin() as conn:
        if t.is_daily_cap:
            conn.execute(update(db.tariffs).values(is_daily_cap=False))
        res = conn.execute(insert(db.tariffs).values(**t.model_dump()))
        row = conn.execute(select(db.tariffs).where(db.tariffs.c.id == res.inserted_primary_key[0])).first()
    _tariffs_changed()
    return _row(row)


@router.put("/tariffs/{tariff_id}", dependencies=_tariff_deps)
def update_tariff(tariff_id: int, t: TariffIn):
    with _engine().begin() as conn:
        if t.is_daily_cap:
            conn.execute(update(db.tariffs).where(db.tariffs.c.id != tariff_id).values(is_daily_cap=False))
        res = conn.execute(update(db.tariffs).where(db.tariffs.c.id == tariff_id).values(**t.model_dump()))
        if res.rowcount == 0:
            raise HTTPException(404, "Tarife bulunamadı")
        row = conn.execute(select(db.tariffs).where(db.tariffs.c.id == tariff_id)).first()
    _tariffs_changed()
    return _row(row)


@router.delete("/tariffs/{tariff_id}", dependencies=_tariff_deps)
def delete_tariff(tariff_id: int):
    with _engine().begin() as conn:
        res = conn.execute(delete(db.tariffs).where(db.tariffs.c.id == tariff_id))
    if res.rowcount == 0:
        raise HTTPException(404, "Tarife bulunamadı")
    _tariffs_changed()
    return {"ok": True}


@router.get("/tariffs/calculate", dependencies=_tariff_deps)
def calculate(minutes: int = Query(..., ge=0)):
    from core import tariff_engine
    from core.parking_service import now_local

    grace = settings.get_int("grace_period_minutes", 15)
    now = now_local()
    res = tariff_engine.calculate_parking_fee(now, now + timedelta(minutes=minutes), grace_minutes=grace)
    return {
        "minutes": minutes,
        "fee": float(res["total_fee"]),
        "in_grace": bool(res["is_free_grace"]),
        **res,
    }


# ------------------------------------------- Gündüz/Gece Zaman Dilimi Tarifeleri
class TariffProfileUpdate(BaseModel):
    name: Optional[str] = Field(None, min_length=1, max_length=50)
    start_time: str = Field(..., description="HH:MM veya HH:MM:SS")
    end_time: str = Field(..., description="HH:MM veya HH:MM:SS")
    is_flat_rate: bool = False
    flat_price: float = Field(0.0, ge=0)
    daily_cap_price: float = Field(0.0, ge=0)
    sync_complement: bool = True


class TariffTierIn(BaseModel):
    min_minutes: int = Field(..., ge=0)
    max_minutes: int = Field(..., ge=0)
    price: float = Field(..., ge=0)

    @model_validator(mode="after")
    def _check(self):
        if self.max_minutes < self.min_minutes:
            raise ValueError("max_minutes, min_minutes değerinden küçük olamaz")
        return self


class TariffSimulateIn(BaseModel):
    entry_time: str
    exit_time: str
    grace_minutes: Optional[int] = Field(None, ge=0)


def _parse_hhmm(raw: str) -> dt_time:
    txt = (raw or "").strip()
    for fmt in ("%H:%M:%S", "%H:%M"):
        try:
            return datetime.strptime(txt, fmt).time()
        except ValueError:
            continue
    raise HTTPException(400, f"Geçersiz saat formatı (HH:MM olmalı): {raw!r}")


def _serialize_profile_map(prof_map: dict) -> list[dict]:
    out = []
    for code in ("DAY", "NIGHT"):
        p = prof_map[code]
        out.append(
            {
                "id": p["id"],
                "code": p["code"],
                "name": p["name"],
                "start_time": p["start_time"].strftime("%H:%M"),
                "end_time": p["end_time"].strftime("%H:%M"),
                "is_flat_rate": bool(p["is_flat_rate"]),
                "flat_price": float(p["flat_price"]),
                "daily_cap_price": float(p["daily_cap_price"]),
                "tiers": [
                    {
                        "id": t["id"],
                        "min_minutes": int(t["min_minutes"]),
                        "max_minutes": int(t["max_minutes"]),
                        "price": float(t["price"]),
                    }
                    for t in p["tiers"]
                ],
            }
        )
    return out


@router.get("/tariff-profiles", dependencies=_tariff_deps)
def list_tariff_profiles():
    from core import tariff_engine

    with _engine().connect() as conn:
        prof_map = tariff_engine.load_tariff_profiles(conn)
    return {
        "profiles": _serialize_profile_map(prof_map),
        "grace_period_minutes": settings.get_int("grace_period_minutes", 15),
    }


@router.put("/tariff-profiles/{code}", dependencies=_tariff_deps)
def update_tariff_profile(code: str, body: TariffProfileUpdate):
    from core import tariff_engine

    code_u = (code or "").strip().upper()
    if code_u not in ("DAY", "NIGHT"):
        raise HTTPException(400, "Profil kodu DAY veya NIGHT olmalıdır")
    start_t = _parse_hhmm(body.start_time)
    end_t = _parse_hhmm(body.end_time)
    if start_t == end_t:
        raise HTTPException(400, "Başlangıç ve bitiş saati aynı olamaz")

    with _engine().begin() as conn:
        row = conn.execute(select(db.tariff_profiles).where(db.tariff_profiles.c.code == code_u)).first()
        if row is None:
            raise HTTPException(404, f"Tarife profili bulunamadı: {code_u}")
        upd = {
            "start_time": start_t,
            "end_time": end_t,
            "is_flat_rate": bool(body.is_flat_rate),
            "flat_price": Decimal(str(body.flat_price)),
            "daily_cap_price": Decimal(str(body.daily_cap_price)),
        }
        if body.name is not None:
            upd["name"] = body.name.strip()
        conn.execute(update(db.tariff_profiles).where(db.tariff_profiles.c.code == code_u).values(**upd))
        if body.sync_complement:
            other_code = "NIGHT" if code_u == "DAY" else "DAY"
            conn.execute(
                update(db.tariff_profiles)
                .where(db.tariff_profiles.c.code == other_code)
                .values(start_time=end_t, end_time=start_t)
            )
        prof_map = tariff_engine.load_tariff_profiles(conn)
    _tariffs_changed()
    return {"profiles": _serialize_profile_map(prof_map)}


@router.post("/tariff-profiles/{code}/tiers", dependencies=_tariff_deps)
def create_tariff_tier(code: str, body: TariffTierIn):
    code_u = (code or "").strip().upper()
    if code_u not in ("DAY", "NIGHT"):
        raise HTTPException(400, "Profil kodu DAY veya NIGHT olmalıdır")
    with _engine().begin() as conn:
        prof = conn.execute(select(db.tariff_profiles).where(db.tariff_profiles.c.code == code_u)).first()
        if prof is None:
            raise HTTPException(404, f"Tarife profili bulunamadı: {code_u}")
        res = conn.execute(
            insert(db.tariff_tiers).values(
                profile_id=int(prof.id),
                min_minutes=body.min_minutes,
                max_minutes=body.max_minutes,
                price=Decimal(str(body.price)),
            )
        )
        row = conn.execute(select(db.tariff_tiers).where(db.tariff_tiers.c.id == res.inserted_primary_key[0])).first()
    _tariffs_changed()
    return _row(row)


@router.put("/tariff-tiers/{tier_id}", dependencies=_tariff_deps)
def update_tariff_tier(tier_id: int, body: TariffTierIn):
    with _engine().begin() as conn:
        res = conn.execute(
            update(db.tariff_tiers)
            .where(db.tariff_tiers.c.id == tier_id)
            .values(
                min_minutes=body.min_minutes,
                max_minutes=body.max_minutes,
                price=Decimal(str(body.price)),
            )
        )
        if res.rowcount == 0:
            raise HTTPException(404, "Tarife kademesi bulunamadı")
        row = conn.execute(select(db.tariff_tiers).where(db.tariff_tiers.c.id == tier_id)).first()
    _tariffs_changed()
    return _row(row)


@router.delete("/tariff-tiers/{tier_id}", dependencies=_tariff_deps)
def delete_tariff_tier(tier_id: int):
    with _engine().begin() as conn:
        res = conn.execute(delete(db.tariff_tiers).where(db.tariff_tiers.c.id == tier_id))
    if res.rowcount == 0:
        raise HTTPException(404, "Tarife kademesi bulunamadı")
    _tariffs_changed()
    return {"ok": True}


@router.post("/tariffs/simulate", dependencies=_tariff_deps)
def simulate_tariff(body: TariffSimulateIn):
    from core import tariff_engine
    from core.parking_service import parse_dt

    entry_dt = parse_dt(body.entry_time)
    exit_dt = parse_dt(body.exit_time)
    if entry_dt is None or exit_dt is None:
        raise HTTPException(400, "Geçerli giriş ve çıkış tarih/saati girin")
    if exit_dt < entry_dt:
        raise HTTPException(400, "Çıkış zamanı giriş zamanından önce olamaz")
    grace = settings.get_int("grace_period_minutes", 15) if body.grace_minutes is None else body.grace_minutes
    res = tariff_engine.calculate_parking_fee(entry_dt, exit_dt, grace_minutes=grace)
    return {**res, "grace_minutes": grace}


# ================================================================== ABONELER
class SubscriberIn(BaseModel):
    plate_number: str = Field(..., min_length=3, max_length=20)
    owner_name: str = Field("", max_length=100)
    phone: str = Field("", max_length=20)
    start_date: date
    end_date: Optional[date] = None
    is_indefinite: bool = False
    is_active: bool = True
    max_concurrent_vehicles: int = Field(1, ge=1, le=20)
    sms_allowed: bool = True
    preferred_notify_channel: Literal["SMS", "WHATSAPP", "BOTH"] = "SMS"
    tax_id: Optional[str] = Field(default=None, max_length=11)
    contract_fee: Optional[float] = Field(default=None, ge=0)
    group_id: Optional[int] = Field(default=None, ge=1)

    @model_validator(mode="after")
    def _check(self):
        if self.is_indefinite:
            if self.end_date is None or self.end_date < self.start_date:
                self.end_date = max(self.start_date, INDEFINITE_END_DATE)
        else:
            if self.end_date is None:
                raise ValueError("Süreli abonelik için bitiş tarihi zorunludur")
            if self.end_date < self.start_date:
                raise ValueError("Bitiş tarihi başlangıçtan önce olamaz")
        plate = normalize_manual_plate(self.plate_number, allow_foreign=True)
        if plate is None:
            raise ValueError(f"Geçersiz plaka formatı (3-16 harf/rakam olmalıdır): {self.plate_number}")
        self.plate_number = plate
        if self.tax_id is not None:
            digits = "".join(ch for ch in self.tax_id.strip() if ch.isdigit())
            if not digits:
                self.tax_id = None
            elif len(digits) not in (10, 11):
                raise ValueError("TCKN 11 veya VKN 10 haneli olmalıdır.")
            else:
                self.tax_id = digits
        return self


class SubscriberPlateIn(BaseModel):
    plate_number: str = Field(..., min_length=3, max_length=20)
    plate_type: Literal["PRIMARY", "SUBSTITUTE", "SECONDARY"] = "SUBSTITUTE"
    valid_from: Optional[date] = None
    valid_until: Optional[date] = None
    notes: str = Field("", max_length=200)

    @model_validator(mode="after")
    def _check(self):
        plate = normalize_manual_plate(self.plate_number, allow_foreign=True)
        if plate is None:
            raise ValueError(f"Geçersiz plaka formatı (3-16 harf/rakam olmalıdır): {self.plate_number}")
        self.plate_number = plate
        if self.valid_from and self.valid_until and self.valid_until < self.valid_from:
            raise ValueError("Bitiş tarihi başlangıçtan önce olamaz")
        return self


class SpecialPlateIn(BaseModel):
    plate_number: str = Field(..., min_length=3, max_length=20)
    list_type: Literal["BLACKLIST", "WHITELIST"]
    reason: str = Field("", max_length=200)

    @model_validator(mode="after")
    def _check(self):
        cleaned = "".join(ch for ch in self.plate_number.upper() if ch.isalnum())
        plate = normalize_plate(self.plate_number) or (cleaned if len(cleaned) >= 3 else None)
        if plate is None:
            raise ValueError(f"Geçersiz plaka: {self.plate_number}")
        self.plate_number = plate
        return self


class ExtendRequest(BaseModel):
    days: Optional[int] = Field(None, ge=1, le=3660)
    months: Optional[int] = Field(None, ge=1, le=120)
    end_date: Optional[date] = None


def _sub_out(
    r,
    plates: list[dict] | None = None,
    quotas: list[dict] | None = None,
    group_name: str | None = None,
) -> dict:
    d = _row(r)
    today = date.today()
    is_indef = bool(d.get("is_indefinite", False))
    d["is_indefinite"] = is_indef
    d["plate_display"] = format_plate(d["plate_number"])
    d["is_foreign_plate"] = not is_valid_plate(d["plate_number"])
    d["is_valid_today"] = bool(d["is_active"]) and d["start_date"] <= today and (is_indef or today <= d["end_date"])
    d["days_left"] = None if is_indef else (d["end_date"] - today).days
    d["max_concurrent_vehicles"] = int(d.get("max_concurrent_vehicles") or 1)
    d["sms_allowed"] = bool(d.get("sms_allowed", True))
    pref = (d.get("preferred_notify_channel") or "SMS").upper()
    d["preferred_notify_channel"] = pref if pref in db.NOTIFY_PREF_CHANNELS else "SMS"
    d["group_id"] = int(d["group_id"]) if d.get("group_id") is not None else None
    if group_name is not None:
        d["group_name"] = group_name
    if d.get("contract_fee") is not None:
        d["contract_fee"] = round(float(d["contract_fee"]), 2)
    if plates is not None:
        d["plates"] = plates
    if quotas is not None:
        d["quotas"] = quotas
    return d


def _load_plates_by_sub(conn, sub_ids: list[int] | None = None) -> dict[int, list[dict]]:
    sp = db.subscriber_plates
    stmt = select(sp).order_by(sp.c.plate_type, sp.c.id)
    if sub_ids is not None:
        if not sub_ids:
            return {}
        stmt = stmt.where(sp.c.subscriber_id.in_(sub_ids))
    rows = conn.execute(stmt).all()
    grouped: dict[int, list[dict]] = {}
    for r in rows:
        d = _row(r)
        d["plate_display"] = format_plate(d["plate_number"])
        d["is_foreign_plate"] = not is_valid_plate(d["plate_number"])
        grouped.setdefault(int(d["subscriber_id"]), []).append(d)
    return grouped


def _add_months(day: date, months: int) -> date:
    month = day.month - 1 + months
    year = day.year + month // 12
    month = month % 12 + 1
    import calendar

    return date(year, month, min(day.day, calendar.monthrange(year, month)[1]))


@router.get("/subscribers")
def list_subscribers(q: Optional[str] = None):
    from core import services_engine

    stmt = select(db.subscribers).order_by(db.subscribers.c.plate_number)
    if q:
        term = "".join(ch for ch in q.upper() if ch.isalnum())
        stmt = stmt.where(
            db.subscribers.c.plate_number.like(f"%{term}%") | db.subscribers.c.owner_name.like(f"%{q}%")
        )
    with _engine().connect() as conn:
        rows = conn.execute(stmt).all()
        by_sub = _load_plates_by_sub(conn, [int(r.id) for r in rows])
        grp_ids = {int(r.group_id) for r in rows if getattr(r, "group_id", None) is not None}
        grp_names: dict[int, str] = {}
        if grp_ids:
            for gr in conn.execute(select(db.subscriber_groups.c.id, db.subscriber_groups.c.name).where(db.subscriber_groups.c.id.in_(grp_ids))):
                grp_names[int(gr.id)] = gr.name
        out = []
        for r in rows:
            sid = int(r.id)
            gid = getattr(r, "group_id", None)
            out.append(
                _sub_out(
                    r,
                    by_sub.get(sid, []),
                    services_engine.get_subscriber_quotas(conn, sid),
                    group_name=grp_names.get(int(gid)) if gid is not None else None,
                )
            )
    return out


@router.post("/subscribers")
def create_subscriber(s: SubscriberIn):
    payload = s.model_dump()
    if payload.get("contract_fee") is not None:
        payload["contract_fee"] = Decimal(f"{payload['contract_fee']:.2f}")
    try:
        with _engine().begin() as conn:
            grp_name = None
            if s.group_id is not None:
                grow = conn.execute(select(db.subscriber_groups).where(db.subscriber_groups.c.id == s.group_id)).first()
                if grow is None:
                    raise HTTPException(404, "Seçilen abone grubu/daire bulunamadı")
                grp_name = grow.name
            res = conn.execute(insert(db.subscribers).values(**payload))
            sub_id = int(res.inserted_primary_key[0])
            conn.execute(
                insert(db.subscriber_plates).values(
                    subscriber_id=sub_id,
                    plate_number=s.plate_number,
                    plate_type="PRIMARY",
                    is_active=s.is_active,
                )
            )
            row = conn.execute(select(db.subscribers).where(db.subscribers.c.id == sub_id)).first()
            plates = _load_plates_by_sub(conn, [sub_id]).get(sub_id, [])
    except IntegrityError as exc:
        raise HTTPException(409, f"{s.plate_number} plakası zaten abone olarak kayıtlı.") from exc
    return _sub_out(row, plates, group_name=grp_name)


@router.put("/subscribers/{sub_id}")
def update_subscriber(sub_id: int, s: SubscriberIn):
    payload = s.model_dump()
    if payload.get("contract_fee") is not None:
        payload["contract_fee"] = Decimal(f"{payload['contract_fee']:.2f}")
    try:
        with _engine().begin() as conn:
            grp_name = None
            if s.group_id is not None:
                grow = conn.execute(select(db.subscriber_groups).where(db.subscriber_groups.c.id == s.group_id)).first()
                if grow is None:
                    raise HTTPException(404, "Seçilen abone grubu/daire bulunamadı")
                grp_name = grow.name
            res = conn.execute(update(db.subscribers).where(db.subscribers.c.id == sub_id).values(**payload))
            if res.rowcount == 0:
                raise HTTPException(404, "Abone bulunamadı")
            existing_primary = conn.execute(
                select(db.subscriber_plates).where(
                    and_(db.subscriber_plates.c.subscriber_id == sub_id, db.subscriber_plates.c.plate_type == "PRIMARY")
                )
            ).first()
            if existing_primary is None:
                conn.execute(
                    insert(db.subscriber_plates).values(
                        subscriber_id=sub_id, plate_number=s.plate_number, plate_type="PRIMARY", is_active=s.is_active
                    )
                )
            else:
                conn.execute(
                    update(db.subscriber_plates)
                    .where(db.subscriber_plates.c.id == existing_primary.id)
                    .values(plate_number=s.plate_number, is_active=s.is_active)
                )
            row = conn.execute(select(db.subscribers).where(db.subscribers.c.id == sub_id)).first()
            plates = _load_plates_by_sub(conn, [sub_id]).get(sub_id, [])
    except IntegrityError as exc:
        raise HTTPException(409, f"{s.plate_number} plakası başka bir abonede kayıtlı.") from exc
    return _sub_out(row, plates, group_name=grp_name)


@router.get("/subscribers/{sub_id}/contract-data")
def get_subscriber_contract_data(sub_id: int, request: Request):
    try:
        base_url = str(request.base_url).rstrip("/")
        return contract_service.build_contract_data(sub_id, base_url=base_url)
    except ServiceError as exc:
        raise HTTPException(exc.status_code, exc.message) from exc


@router.post("/subscribers/{sub_id}/print-receipt")
def print_subscriber_receipt(sub_id: int, request: Request):
    raw_ip = settings.get("receipt_printer_ip", "").strip()
    raw_port = settings.get("receipt_printer_port", "9100").strip() or "9100"
    if not raw_ip:
        return {"ok": False, "error": "80mm POS yazıcı IP adresi ayarlı değil (Ayarlar'dan IP girin)."}
    try:
        data = contract_service.build_contract_data(sub_id, base_url=str(request.base_url).rstrip("/"))
    except ServiceError as exc:
        raise HTTPException(exc.status_code, exc.message) from exc
    payload = receipt_printer.build_subscriber_receipt_escpos(data)
    try:
        res = receipt_printer.send_raw_escpos(raw_ip, raw_port, payload)
        return {**res, "receipt_no": data["receipt_no"], "printer": f"{raw_ip}:{raw_port}"}
    except (ValueError, RuntimeError) as exc:
        return {"ok": False, "error": str(exc)}


@router.post("/subscribers/{sub_id}/extend")
def extend_subscriber(sub_id: int, req: ExtendRequest):
    with _engine().begin() as conn:
        row = conn.execute(select(db.subscribers).where(db.subscribers.c.id == sub_id)).first()
        if row is None:
            raise HTTPException(404, "Abone bulunamadı")
        is_indef = bool(getattr(row, "is_indefinite", False))
        if is_indef and req.end_date is None:
            raise HTTPException(400, "Süresiz abonelik için süre uzatma gerekmez.")
        base = max(row.end_date, date.today() - timedelta(days=1))
        if req.end_date:
            new_end = req.end_date
        elif req.days:
            new_end = base + timedelta(days=req.days)
        else:
            new_end = _add_months(base, req.months or 1)
        upd_vals = {"end_date": new_end, "is_active": True}
        if req.end_date is not None:
            upd_vals["is_indefinite"] = False
        conn.execute(update(db.subscribers).where(db.subscribers.c.id == sub_id).values(**upd_vals))
        row = conn.execute(select(db.subscribers).where(db.subscribers.c.id == sub_id)).first()
        plates = _load_plates_by_sub(conn, [sub_id]).get(sub_id, [])
    return _sub_out(row, plates)


@router.post("/subscribers/{sub_id}/toggle")
def toggle_subscriber(sub_id: int):
    with _engine().begin() as conn:
        row = conn.execute(select(db.subscribers).where(db.subscribers.c.id == sub_id)).first()
        if row is None:
            raise HTTPException(404, "Abone bulunamadı")
        conn.execute(update(db.subscribers).where(db.subscribers.c.id == sub_id).values(is_active=not row.is_active))
        row = conn.execute(select(db.subscribers).where(db.subscribers.c.id == sub_id)).first()
        plates = _load_plates_by_sub(conn, [sub_id]).get(sub_id, [])
    return _sub_out(row, plates)


@router.delete("/subscribers/{sub_id}")
def delete_subscriber(sub_id: int):
    with _engine().begin() as conn:
        conn.execute(delete(db.subscriber_plates).where(db.subscriber_plates.c.subscriber_id == sub_id))
        conn.execute(delete(db.subscriber_entitlements).where(db.subscriber_entitlements.c.subscriber_id == sub_id))
        res = conn.execute(delete(db.subscribers).where(db.subscribers.c.id == sub_id))
    if res.rowcount == 0:
        raise HTTPException(404, "Abone bulunamadı")
    return {"ok": True}


@router.get("/subscribers/{sub_id}/plates")
def list_subscriber_plates(sub_id: int):
    with _engine().connect() as conn:
        return _load_plates_by_sub(conn, [sub_id]).get(sub_id, [])


@router.post("/subscribers/{sub_id}/plates")
def add_subscriber_plate(sub_id: int, p: SubscriberPlateIn):
    with _engine().begin() as conn:
        sub = conn.execute(select(db.subscribers).where(db.subscribers.c.id == sub_id)).first()
        if sub is None:
            raise HTTPException(404, "Abone bulunamadı")
        res = conn.execute(
            insert(db.subscriber_plates).values(
                subscriber_id=sub_id,
                plate_number=p.plate_number,
                plate_type=p.plate_type,
                valid_from=p.valid_from,
                valid_until=p.valid_until,
                is_active=True,
                notes=p.notes or None,
            )
        )
        row = conn.execute(
            select(db.subscriber_plates).where(db.subscriber_plates.c.id == res.inserted_primary_key[0])
        ).first()
    d = _row(row)
    d["plate_display"] = format_plate(d["plate_number"])
    d["is_foreign_plate"] = not is_valid_plate(d["plate_number"])
    return d


@router.delete("/subscribers/plates/{plate_id}")
def delete_subscriber_plate(plate_id: int):
    with _engine().begin() as conn:
        row = conn.execute(select(db.subscriber_plates).where(db.subscriber_plates.c.id == plate_id)).first()
        if row is None:
            raise HTTPException(404, "Plaka kaydı bulunamadı")
        if row.plate_type == "PRIMARY":
            raise HTTPException(400, "Ana plaka doğrudan silinemez; abone kaydından düzenleyin.")
        conn.execute(delete(db.subscriber_plates).where(db.subscriber_plates.c.id == plate_id))
    return {"ok": True}


# ================================================================== KARA LİSTE / VIP
@router.get("/special-plates")
def list_special_plates():
    with _engine().connect() as conn:
        rows = conn.execute(select(db.special_plates).order_by(db.special_plates.c.id.desc())).all()
    out = []
    for r in rows:
        d = _row(r)
        d["plate_display"] = format_plate(d["plate_number"])
        out.append(d)
    return out


@router.post("/special-plates")
def upsert_special_plate(req: SpecialPlateIn):
    with _engine().begin() as conn:
        existing = conn.execute(
            select(db.special_plates).where(db.special_plates.c.plate_number == req.plate_number)
        ).first()
        if existing is None:
            res = conn.execute(
                insert(db.special_plates).values(
                    plate_number=req.plate_number,
                    list_type=req.list_type,
                    reason=req.reason or None,
                    is_active=True,
                    created_at=datetime.now().replace(microsecond=0),
                )
            )
            row_id = int(res.inserted_primary_key[0])
        else:
            row_id = int(existing.id)
            conn.execute(
                update(db.special_plates)
                .where(db.special_plates.c.id == row_id)
                .values(list_type=req.list_type, reason=req.reason or None, is_active=True)
            )
        row = conn.execute(select(db.special_plates).where(db.special_plates.c.id == row_id)).first()
    d = _row(row)
    d["plate_display"] = format_plate(d["plate_number"])
    return d


@router.delete("/special-plates/{item_id}")
def delete_special_plate(item_id: int):
    with _engine().begin() as conn:
        res = conn.execute(delete(db.special_plates).where(db.special_plates.c.id == item_id))
    if res.rowcount == 0:
        raise HTTPException(404, "Kayıt bulunamadı")
    return {"ok": True}


# ================================================================== LOGLAR & RAPORLAR
def _parse_day(value: Optional[str], default: date) -> date:
    if not value:
        return default
    try:
        return date.fromisoformat(value[:10])
    except ValueError as exc:
        raise HTTPException(400, f"Geçersiz tarih: {value} (YYYY-MM-DD)") from exc


@router.get("/barrier-logs")
def barrier_logs(
    start: Optional[str] = None,
    end: Optional[str] = None,
    gate: Optional[str] = None,
    source: Optional[str] = None,
    limit: int = Query(500, ge=1, le=5000),
):
    today = date.today()
    s = datetime.combine(_parse_day(start, today), datetime.min.time())
    e = datetime.combine(_parse_day(end, today), datetime.min.time()) + timedelta(days=1)
    bl = db.barrier_logs
    stmt = select(bl).where(and_(bl.c.created_at >= s, bl.c.created_at < e))
    if gate:
        stmt = stmt.where(bl.c.gate == gate.upper())
    if source:
        stmt = stmt.where(bl.c.trigger_source == source.upper())
    with _engine().connect() as conn:
        rows = conn.execute(stmt.order_by(bl.c.id.desc()).limit(limit)).all()
    return [_row(r) for r in rows]


@router.get("/reports/revenue")
def revenue(start: Optional[str] = None, end: Optional[str] = None):
    if ctx.service is None:
        raise HTTPException(503, "Servis hazır değil")
    today = date.today()
    s, e = _parse_day(start, today), _parse_day(end, today)
    if e < s:
        s, e = e, s
    return ctx.service.revenue_report(s, e)


@router.get("/reports/daily")
def daily(day: Optional[str] = None):
    if ctx.service is None:
        raise HTTPException(503, "Servis hazır değil")
    d = _parse_day(day, date.today())
    return ctx.service.revenue_report(d, d)


@router.get("/sessions")
def sessions(
    start: Optional[str] = None,
    end: Optional[str] = None,
    status: Optional[str] = None,
    plate: Optional[str] = None,
    limit: int = Query(500, ge=1, le=5000),
):
    if ctx.service is None:
        raise HTTPException(503, "Servis hazır değil")
    s = _parse_day(start, date.today()) if start else None
    e = _parse_day(end, date.today()) if end else None
    return ctx.service.session_history(s, e, status, plate, limit)


# ================================================================== AYARLAR
class SettingsUpdate(BaseModel):
    values: dict[str, str]


INT_SETTINGS = {
    "cooldown_seconds",
    "grace_period_minutes",
    "exit_grace_after_payment_minutes",
    "fuzzy_match_max_distance",
    "relay_pulse_ms",
    "relay_baudrate",
    "relay_modbus_port",
    "relay_modbus_unit_id",
    "entry_relay_channel",
    "exit_relay_channel",
    "di_entry_loop_channel",
    "di_exit_loop_channel",
    "di_entry_button_channel",
    "di_exit_button_channel",
    "di_entry_barrier_sensor_channel",
    "di_exit_barrier_sensor_channel",
    "total_capacity",
    "capture_retention_days",
    "dual_camera_fusion_window_seconds",
    "pos_timeout_seconds",
}


@router.get("/settings")
def get_settings():
    data = settings.public_all()
    data["sms_api_password_set"] = "1" if settings.get("sms_api_password", "").strip() else "0"
    data["wa_access_token_set"] = "1" if settings.get("wa_access_token", "").strip() else "0"
    data["kiosk_webhook_secret_set"] = "1" if settings.get("kiosk_webhook_secret", "").strip() else "0"
    data["portal_webhook_secret_set"] = "1" if settings.get("portal_webhook_secret", "").strip() else "0"
    data["portal_vpos_api_key_set"] = "1" if settings.get("portal_vpos_api_key", "").strip() else "0"
    data["contract_terms_text"] = contract_service.load_contract_terms()
    return data


@router.put("/settings")
def put_settings(req: SettingsUpdate):
    values: dict[str, str] = {}
    editable_secrets = (
        "sms_api_password",
        "wa_access_token",
        "kiosk_webhook_secret",
        "portal_webhook_secret",
        "portal_vpos_api_key",
    )
    contract_terms_incoming: Optional[str] = None
    for k, v in req.values.items():
        if k == "contract_terms_text":
            contract_terms_incoming = v
            continue
        if k == "admin_pin_hash" or (k in SECRET_KEYS and k not in editable_secrets):
            continue
        if k in editable_secrets:
            if (v or "").strip():
                values[k] = v.strip()
            continue
        values[k] = v
    for key in INT_SETTINGS & values.keys():
        try:
            ival = int(float(values[key]))
            if ival < 0:
                raise ValueError
            values[key] = str(ival)
        except ValueError as exc:
            raise HTTPException(400, f"'{key}' negatif olmayan bir sayı olmalı") from exc
    if "relay_mode" in values:
        values["relay_mode"] = values["relay_mode"].upper()
        if values["relay_mode"] not in ("MOCK", "SERIAL", "TCP", "MODBUS_TCP"):
            raise HTTPException(400, "relay_mode MOCK, SERIAL, TCP veya MODBUS_TCP olmalı")
    if "relay_modbus_port" in values and not (1 <= int(values["relay_modbus_port"]) <= 65535):
        raise HTTPException(400, "relay_modbus_port 1-65535 arasında olmalı")
    if "relay_modbus_unit_id" in values and not (1 <= int(values["relay_modbus_unit_id"]) <= 247):
        raise HTTPException(400, "relay_modbus_unit_id 1-247 arasında olmalı")
    for ch_key in ("entry_relay_channel", "exit_relay_channel"):
        if ch_key in values and not (1 <= int(values[ch_key]) <= 8):
            raise HTTPException(400, f"{ch_key} 1-8 arasında olmalı")
    for di_key in (
        "di_entry_loop_channel",
        "di_exit_loop_channel",
        "di_entry_button_channel",
        "di_exit_button_channel",
        "di_entry_barrier_sensor_channel",
        "di_exit_barrier_sensor_channel",
    ):
        if di_key in values and not (0 <= int(values[di_key]) <= 8):
            raise HTTPException(400, f"{di_key} 0-8 arasında olmalı (0 = kapalı)")
    if "sms_provider" in values:
        values["sms_provider"] = values["sms_provider"].upper()
        if values["sms_provider"] not in ("MOCK", "NETGSM", "ILETIMERKEZI", "GSM_MODEM"):
            raise HTTPException(400, "sms_provider MOCK, NETGSM, ILETIMERKEZI veya GSM_MODEM olmalı")
    if "wa_provider" in values:
        values["wa_provider"] = values["wa_provider"].upper()
        if values["wa_provider"] not in db.WA_PROVIDERS:
            raise HTTPException(400, f"wa_provider şunlarden biri olmalı: {', '.join(db.WA_PROVIDERS)}")
    if "notify_default_channel" in values:
        values["notify_default_channel"] = values["notify_default_channel"].upper()
        if values["notify_default_channel"] not in db.NOTIFY_PREF_CHANNELS:
            raise HTTPException(400, f"notify_default_channel şunlarden biri olmalı: {', '.join(db.NOTIFY_PREF_CHANNELS)}")
    if "wash_ready_dispatch_mode" in values:
        values["wash_ready_dispatch_mode"] = values["wash_ready_dispatch_mode"].upper()
        if values["wash_ready_dispatch_mode"] not in ("DEFER_TO_PC", "AUTO_SEND"):
            raise HTTPException(400, "wash_ready_dispatch_mode DEFER_TO_PC veya AUTO_SEND olmalı")
    if "kiosk_mode" in values:
        values["kiosk_mode"] = values["kiosk_mode"].upper()
        if values["kiosk_mode"] not in db.KIOSK_MODES:
            raise HTTPException(400, f"kiosk_mode şunlarden biri olmalı: {', '.join(db.KIOSK_MODES)}")
    if "pos_provider_mode" in values:
        values["pos_provider_mode"] = values["pos_provider_mode"].upper()
        if values["pos_provider_mode"] not in db.POS_PROVIDER_MODES:
            raise HTTPException(400, f"pos_provider_mode şunlarden biri olmalı: {', '.join(db.POS_PROVIDER_MODES)}")
    if "pos_timeout_seconds" in values and not (10 <= int(values["pos_timeout_seconds"]) <= 300):
        raise HTTPException(400, "pos_timeout_seconds 10-300 saniye arasında olmalı")
    if "portal_virtual_pos_mode" in values:
        values["portal_virtual_pos_mode"] = values["portal_virtual_pos_mode"].upper()
        if values["portal_virtual_pos_mode"] not in (
            "MOCK_POS",
            "IYZICO_REST",
            "PAYTR_REST",
            "CUSTOM_WEBHOOK",
            "ONLINE_VIRTUAL_POS",
        ):
            raise HTTPException(
                400,
                "portal_virtual_pos_mode MOCK_POS, IYZICO_REST, PAYTR_REST veya CUSTOM_WEBHOOK olmalı",
            )
    if "active_edition" in values:
        values["active_edition"] = values["active_edition"].strip().upper()
        if values["active_edition"] not in db.EDITIONS:
            raise HTTPException(400, f"active_edition şunlardan biri olmalı: {', '.join(db.EDITIONS)}")
    for fk in edition_manager.FEATURE_KEYS:
        if fk in values:
            values[fk] = edition_manager.bool_to_setting(values[fk])
    if contract_terms_incoming is not None:
        saved_terms = contract_service.save_contract_terms(contract_terms_incoming)
    else:
        saved_terms = contract_service.load_contract_terms()
    settings.update(values)
    public = settings.public_all()
    public["contract_terms_text"] = saved_terms
    public["sms_api_password_set"] = "1" if settings.get("sms_api_password", "").strip() else "0"
    public["wa_access_token_set"] = "1" if settings.get("wa_access_token", "").strip() else "0"
    public["kiosk_webhook_secret_set"] = "1" if settings.get("kiosk_webhook_secret", "").strip() else "0"
    public["portal_webhook_secret_set"] = "1" if settings.get("portal_webhook_secret", "").strip() else "0"
    public["portal_vpos_api_key_set"] = "1" if settings.get("portal_vpos_api_key", "").strip() else "0"
    if ctx.service:
        ctx.service.emit("SETTINGS_CHANGED", public)
        if "active_edition" in values or any(fk in values for fk in edition_manager.FEATURE_KEYS):
            ctx.service.emit("EDITION_CHANGED", edition_manager.get_edition_state(settings))
        ctx.service.emit("SESSIONS_CHANGED", {})
    if ctx.relay:
        ctx.service.emit("RELAY_IO_STATUS", ctx.relay.io_status()) if ctx.service else None
    return public


class EditionApplyIn(BaseModel):
    edition: str = Field(..., min_length=3, max_length=32)
    overrides: dict[str, bool] = Field(default_factory=dict)


@router.get("/edition")
def get_edition():
    return edition_manager.get_edition_state(settings)


@router.post("/edition/apply")
def apply_edition_profile(body: EditionApplyIn):
    try:
        state = edition_manager.apply_edition(settings, body.edition, body.overrides or None)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    if ctx.service:
        ctx.service.emit("EDITION_CHANGED", state)
        ctx.service.emit("SETTINGS_CHANGED", settings.public_all())
        ctx.service.emit("SESSIONS_CHANGED", {})
    return state


class WhatsAppTestRequest(BaseModel):
    phone: str = Field(..., min_length=7, max_length=25)
    message: Optional[str] = Field(default=None, max_length=1500)


@router.post("/whatsapp/test")
def test_whatsapp(req: WhatsAppTestRequest):
    header = settings.get("receipt_header", "SMARTPARK OTOPARK").strip() or "SMARTPARK OTOPARK"
    msg = (req.message or "").strip() or f"{header} — WhatsApp bildirim test mesajidir."
    try:
        res = sms_service.send_single(
            req.phone,
            msg,
            category="CUSTOM",
            channel="WHATSAPP",
            allow_wa_fallback=False,
        )
    except ServiceError as exc:
        raise HTTPException(exc.status_code, exc.message) from exc
    return {"ok": res.get("status") == "SENT", "result": res, "wa_me_url": sms_service.build_wa_me_url(req.phone, msg)}


@router.get("/serial-ports")
def serial_ports():
    return RelayController.available_ports()


@router.post("/relay/test/{gate}")
def relay_test(gate: str):
    if ctx.service is None:
        raise HTTPException(503, "Servis hazır değil")
    gate = gate.upper()
    if gate not in ("ENTRY", "EXIT"):
        raise HTTPException(400, "Kapı ENTRY veya EXIT olmalı")
    return ctx.service.open_barrier(gate, "MANUAL_OVERRIDE", None, "Röle testi (ayarlar ekranı)")


class RelayProbeRequest(BaseModel):
    host: Optional[str] = Field(default=None, max_length=255)
    port: Optional[int] = Field(default=None, ge=1, le=65535)
    unit_id: Optional[int] = Field(default=None, ge=1, le=247)


class RelayChannelPulseRequest(BaseModel):
    host: Optional[str] = Field(default=None, max_length=255)
    port: Optional[int] = Field(default=None, ge=1, le=65535)
    unit_id: Optional[int] = Field(default=None, ge=1, le=247)
    pulse_ms: Optional[int] = Field(default=None, ge=50, le=10000)


@router.get("/relay/status")
def relay_status(refresh: bool = False):
    if ctx.relay is None:
        raise HTTPException(503, "Röle servisi hazır değil")
    if refresh and settings.get("relay_mode", "MOCK").upper() == "MODBUS_TCP":
        ctx.relay.probe_modbus(update_cache=True)
    return ctx.relay.io_status()


@router.post("/relay/probe")
def relay_probe(req: RelayProbeRequest = RelayProbeRequest()):
    if ctx.relay is None:
        raise HTTPException(503, "Röle servisi hazır değil")
    return ctx.relay.probe_modbus(req.host, req.port, req.unit_id, update_cache=False)


@router.post("/relay/channel/{channel}/pulse")
def relay_channel_pulse(channel: int, req: RelayChannelPulseRequest = RelayChannelPulseRequest()):
    if ctx.relay is None:
        raise HTTPException(503, "Röle servisi hazır değil")
    if not (1 <= channel <= 8):
        raise HTTPException(400, "Kanal 1 ile 8 arasında olmalıdır.")
    try:
        return ctx.relay.pulse_channel(
            channel,
            host=req.host,
            port=req.port,
            unit_id=req.unit_id,
            duration_ms=req.pulse_ms,
        )
    except Exception as exc:  # noqa: BLE001
        return {"ok": False, "channel": channel, "error": str(exc)}


# ================================================================== KAMERA KEŞFİ & NVR
class BuildRtspRequest(BaseModel):
    brand: str = "hikvision"
    host: str = Field(..., min_length=1, max_length=255)
    port: int = Field(554, ge=1, le=65535)
    username: str = "admin"
    password: str = ""
    channel: int = Field(1, ge=1, le=64)
    stream: Literal["main", "sub"] = "main"
    xaddr: Optional[str] = Field(None, max_length=500)


class DiscoverCamerasRequest(BaseModel):
    mode: Literal["ALL", "ONVIF", "SUBNET"] = "ALL"
    subnet: Optional[str] = None


class TestCameraRequest(BaseModel):
    source: str = Field(..., min_length=1, max_length=500)


class ProbeNvrRequest(BaseModel):
    brand: str = "hikvision"
    host: str = Field(..., min_length=1, max_length=255)
    port: int = Field(554, ge=1, le=65535)
    username: str = "admin"
    password: str = ""
    start_channel: int = Field(1, ge=1, le=64)
    end_channel: int = Field(8, ge=1, le=64)
    stream: Literal["main", "sub"] = "main"

    @model_validator(mode="after")
    def _check_range(self):
        if self.end_channel < self.start_channel:
            raise ValueError("Bitiş kanalı başlangıç kanalından küçük olamaz.")
        if self.end_channel - self.start_channel >= 16:
            raise ValueError("Tek seferde en fazla 16 kanal taranabilir.")
        return self


class ProbeIpRequest(BaseModel):
    ip: str = Field(..., min_length=1, max_length=255)
    port: int = Field(554, ge=1, le=65535)


class AutoProbeRequest(BaseModel):
    host: str = Field(..., min_length=1, max_length=255)
    port: int = Field(554, ge=1, le=65535)
    username: str = "admin"
    password: str = ""
    stream: Literal["main", "sub"] = "main"
    preferred_brand: str = "auto"


class SmartConnectRequest(BaseModel):
    host: str = ""
    port: int = Field(554, ge=1, le=65535)
    username: str = "admin"
    password: str = ""
    stream: Literal["main", "sub"] = "main"
    brand: str = "auto"
    start_channel: int = Field(1, ge=1, le=64)
    end_channel: int = Field(8, ge=1, le=64)
    raw_rtsp_url: str = ""

    @model_validator(mode="after")
    def _check_input(self):
        if not (self.raw_rtsp_url or "").strip() and not (self.host or "").strip():
            raise ValueError("IP adresi veya ham RTSP URL girilmelidir.")
        if self.end_channel < self.start_channel:
            raise ValueError("Bitiş kanalı başlangıç kanalından küçük olamaz.")
        if self.end_channel - self.start_channel >= 16:
            raise ValueError("Tek seferde en fazla 16 kanal taranabilir.")
        return self


@router.get("/cameras/presets")
def camera_presets():
    return {
        "brands": [
            {"id": k, "label": v["label"], "default_port": v["default_port"], "supports_nvr": v["supports_nvr"]}
            for k, v in camera_discovery.BRAND_PRESETS.items()
        ],
        "local_subnet": camera_discovery.detect_local_subnet(),
    }


@router.post("/cameras/build-rtsp")
def camera_build_rtsp(req: BuildRtspRequest):
    try:
        if req.brand.lower() == "generic" and req.xaddr:
            uris = camera_discovery.resolve_onvif_stream_uris(req.xaddr, req.username, req.password)
            if uris:
                picked = uris[1] if (req.stream == "sub" and len(uris) > 1) else uris[0]
                url = picked["rtsp_url"]
                return {"rtsp_url": url, "masked_url": camera_discovery.mask_rtsp_url(url), "source": "ONVIF"}
        url = camera_discovery.build_rtsp_url(
            req.brand, req.host, req.port, req.username, req.password, req.channel, req.stream
        )
        return {"rtsp_url": url, "masked_url": camera_discovery.mask_rtsp_url(url), "source": "PRESET"}
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/cameras/discover")
def camera_discover(req: DiscoverCamerasRequest):
    try:
        return camera_discovery.discover_network_devices(req.mode, req.subnet)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/cameras/test")
def camera_test(req: TestCameraRequest):
    return camera_discovery.test_source(req.source)


@router.post("/cameras/probe-nvr")
def camera_probe_nvr(req: ProbeNvrRequest):
    try:
        channels = camera_discovery.probe_nvr_channels(
            req.brand, req.host, req.port, req.username, req.password,
            req.start_channel, req.end_channel, req.stream,
        )
        return {"channels": channels}
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/cameras/probe-ip")
def camera_probe_ip(req: ProbeIpRequest):
    return camera_discovery.probe_single_ip(req.ip, port=req.port)


@router.post("/cameras/auto-probe")
def camera_auto_probe(req: AutoProbeRequest):
    return camera_discovery.auto_probe_camera_rtsp(
        host=req.host,
        port=req.port,
        username=req.username,
        password=req.password,
        stream=req.stream,
        preferred_brand=req.preferred_brand,
    )


@router.post("/cameras/smart-connect")
def camera_smart_connect(req: SmartConnectRequest):
    try:
        return camera_discovery.smart_connect_camera(
            host=req.host,
            port=req.port,
            username=req.username,
            password=req.password,
            stream=req.stream,
            brand=req.brand,
            start_channel=req.start_channel,
            end_channel=req.end_channel,
            raw_rtsp_url=req.raw_rtsp_url,
        )
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


# ================================================================== ESKİ OTURUMLAR, BAKIM & CSV
@router.get("/sessions/stale")
def stale_sessions(hours: int = Query(48, ge=1, le=8760)):
    if ctx.service is None:
        raise HTTPException(503, "Servis hazır değil")
    return ctx.service.stale_sessions(hours)


@router.post("/sessions/stale/close")
def close_stale_sessions(hours: int = Query(48, ge=1, le=8760)):
    if ctx.service is None:
        raise HTTPException(503, "Servis hazır değil")
    return ctx.service.close_stale_sessions(hours)


@router.post("/maintenance/backup")
def run_backup():
    return maintenance.create_database_backup(settings.get("backup_dir"))


@router.post("/maintenance/cleanup-captures")
def run_cleanup():
    days = settings.get_int("capture_retention_days", 60)
    return maintenance.cleanup_old_captures(days)


@router.get("/export/revenue.csv")
def export_revenue_csv(start: Optional[str] = None, end: Optional[str] = None):
    if ctx.service is None:
        raise HTTPException(503, "Servis hazır değil")
    today = date.today()
    s, e = _parse_day(start, today), _parse_day(end, today)
    if e < s:
        s, e = e, s
    rep = ctx.service.revenue_report(s, e)
    rows = [
        [
            d["date"],
            f"{d['cash']:.2f}",
            f"{d['pos']:.2f}",
            f"{d['total']:.2f}",
            f"{d.get('web_cashier', 0.0):.2f}",
            f"{d.get('desktop_cashier', 0.0):.2f}",
            f"{d.get('exit_desk', 0.0):.2f}",
            d["exits"],
            d["free"],
        ]
        for d in rep["daily"]
    ]
    data = maintenance.export_csv(
        ["Tarih", "Nakit", "POS", "Toplam", "Web Kasa", "Masaustu Kasa", "Cikis Kapisi", "Cikis", "Ucretsiz"],
        rows,
    )
    return Response(
        content=data,
        media_type="text/csv; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="kasa_{s}_{e}.csv"'},
    )


@router.get("/export/barrier-logs.csv")
def export_barrier_logs_csv(start: Optional[str] = None, end: Optional[str] = None):
    logs = barrier_logs(start=start, end=end, limit=5000)
    rows = [
        [l["created_at"], l["gate"], l["trigger_source"], l.get("plate_number") or "", l.get("notes") or ""]
        for l in logs
    ]
    data = maintenance.export_csv(["Zaman", "Kapi", "Kaynak", "Plaka", "Notlar"], rows)
    return Response(
        content=data,
        media_type="text/csv; charset=utf-8",
        headers={"Content-Disposition": 'attachment; filename="bariyer_loglari.csv"'},
    )


@router.get("/export/subscribers.csv")
def export_subscribers_csv():
    subs = list_subscribers()
    rows = [
        [
            s["plate_number"],
            s.get("owner_name") or "",
            s.get("phone") or "",
            s["start_date"],
            s["end_date"],
            "Aktif" if s["is_valid_today"] else "Pasif",
            s["max_concurrent_vehicles"],
            ",".join(p["plate_number"] for p in s.get("plates", []) if p["plate_type"] != "PRIMARY"),
        ]
        for s in subs
    ]
    data = maintenance.export_csv(
        ["Plaka", "Sahip", "Telefon", "Baslangic", "Bitis", "Durum", "MaxArac", "IkamePlakalar"], rows
    )
    return Response(
        content=data,
        media_type="text/csv; charset=utf-8",
        headers={"Content-Disposition": 'attachment; filename="aboneler.csv"'},
    )


# ----------------------------------------------------------- Sunucu & Konsol
class ServerEnvUpdate(BaseModel):
    values: dict[str, str]


class ServerAutostartUpdate(BaseModel):
    enabled: bool


class ServerNetworkUpdate(BaseModel):
    preferred_host: str = ""


class ServerFirewallUpdate(BaseModel):
    port: Optional[int] = Field(None, ge=1024, le=65535)


@router.get("/server/info")
def server_info():
    from api.websocket import manager

    return server_control.get_server_info(ctx, settings, len(manager.active))


@router.get("/server/logs")
def server_logs(
    limit: int = Query(300, ge=10, le=800),
    hide_access: bool = Query(True),
    level: str = Query("ALL"),
    only_events: bool = Query(False),
):
    return {
        "logs": server_control.log_handler.get_logs(
            limit=limit,
            hide_access=hide_access,
            level=level,
            only_events=only_events,
        ),
        "log_file": str(server_control.resolve_log_path()),
    }


@router.put("/server/env")
def server_env_update(body: ServerEnvUpdate):
    try:
        updated = server_control.update_env_config(body.values)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"ok": True, "env": updated, "restart_required": True}


@router.post("/server/shutdown")
def server_shutdown():
    server_control.trigger_shutdown()
    return {"ok": True, "action": "shutdown"}


@router.post("/server/restart")
def server_restart():
    server_control.trigger_restart()
    return {"ok": True, "action": "restart"}


@router.put("/server/autostart")
def server_autostart_update(body: ServerAutostartUpdate):
    try:
        res = server_control.set_windows_autostart(body.enabled)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    if res.get("requires_admin"):
        raise HTTPException(403, res.get("message") or "Yönetici izni gerekli.")
    return res


@router.put("/server/network")
def server_network_update(body: ServerNetworkUpdate):
    host = (body.preferred_host or "").strip()
    if len(host) > 120 or any(ch.isspace() for ch in host):
        raise HTTPException(400, "Geçersiz tercih edilen sunucu adresi / IP.")
    settings.update({"lan_preferred_host": host})
    summary = server_control.get_network_summary(settings)
    if ctx.service is not None:
        ctx.service.emit("NETWORK_CHANGED", summary)
    return {"ok": True, "network": summary}


@router.post("/server/firewall-allow")
def server_firewall_allow(body: ServerFirewallUpdate | None = None):
    port = body.port if body and body.port else None
    return server_control.ensure_firewall_rule(port)


class DemoToggleRequest(BaseModel):
    enabled: bool
    cooldown_seconds: Optional[int] = Field(30, ge=0, le=3600)


@router.get("/demo/status")
def demo_status():
    if ctx.service is None:
        raise HTTPException(503, "Servis hazır değil")
    return ctx.service.demo_status()


@router.post("/demo/toggle")
def demo_toggle(body: DemoToggleRequest):
    if ctx.service is None:
        raise HTTPException(503, "Servis hazır değil")
    return ctx.service.set_demo_mode(body.enabled, cooldown_seconds=body.cooldown_seconds)
