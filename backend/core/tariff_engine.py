"""Dinamik Gündüz/Gece Zaman Dilimli (Time-Bucket) ve Kademeli Ücret Motoru.

Temel kurallar:
* Cayma süresi (`grace_period_minutes`): `total_minutes = ceil((exit - entry) / 60)`.
  `total_minutes <= grace_minutes` (grace > 0) ise 0.00 TL (`is_free_grace = True`).
* Aksi halde `[entry_time, exit_time)` zaman çizelgesi `DAY` (`06:00 - 20:00`) ve
  `NIGHT` (`20:00 - 06:00`) dilim bloklarına bölünür (gece yarısı `00:00` bloğu bölmez;
  çok günlük konaklamalarda her gündüz ve gece periyodu ayrı blok olarak ücretlendirilir).
* Her blok: profilde `is_flat_rate=True` ise `flat_price`, değilse `tariff_tiers`
  aralığından (aşarsa `daily_cap_price`) hesaplanır.
"""
from __future__ import annotations

import math
from datetime import date, datetime, time, timedelta
from decimal import ROUND_HALF_UP, Decimal
from typing import Any, Iterable, Mapping

from sqlalchemy import select

from database import db

MINUTES_PER_DAY = 24 * 60


def _d(value: Any) -> Decimal:
    return Decimal(str(value or 0)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)


def _fmt_duration_tr(minutes: int) -> str:
    minutes = max(0, int(minutes))
    days, rem = divmod(minutes, 1440)
    hours, mins = divmod(rem, 60)
    parts: list[str] = []
    if days:
        parts.append(f"{days} gün")
    if hours:
        parts.append(f"{hours} sa")
    if mins or not parts:
        parts.append(f"{mins} dk")
    return " ".join(parts)


def parse_time_value(value: Any, fallback: time = time(0, 0, 0)) -> time:
    if isinstance(value, time):
        return value.replace(microsecond=0)
    if isinstance(value, datetime):
        return value.time().replace(microsecond=0)
    if value is None:
        return fallback
    raw = str(value).strip()
    if not raw:
        return fallback
    for fmt in ("%H:%M:%S", "%H:%M"):
        try:
            return datetime.strptime(raw[:8], fmt).time()
        except ValueError:
            continue
    return fallback


# ------------------------------------------------------------------ eski API uyumluluğu
def _sorted(tariff_rows: Iterable[Mapping]) -> list[Mapping]:
    return sorted(tariff_rows, key=lambda t: (int(t["min_minutes"]), int(t["max_minutes"])))


def daily_cap_price(tariff_rows: Iterable[Mapping]) -> Decimal:
    rows = list(tariff_rows)
    if not rows:
        return Decimal("0.00")
    caps = [r for r in rows if bool(r["is_daily_cap"])]
    if caps:
        return max(_d(r["price"]) for r in caps)
    return max(_d(r["price"]) for r in rows)


def get_tariff_price(minutes: int, tariff_rows: Iterable[Mapping]) -> Decimal:
    """0..1440 dakika aralığı için eski tekil kademe fiyatı."""
    rows = _sorted(tariff_rows)
    if not rows:
        return Decimal("0.00")
    minutes = max(0, int(minutes))
    for r in rows:
        if int(r["min_minutes"]) <= minutes <= int(r["max_minutes"]):
            return _d(r["price"])
    for r in rows:
        if minutes < int(r["min_minutes"]):
            return _d(r["price"])
    return daily_cap_price(rows)


def min_paid_price(tariff_rows: Iterable[Mapping]) -> Decimal:
    paid = [r for r in _sorted(tariff_rows) if _d(r["price"]) > 0]
    return _d(paid[0]["price"]) if paid else Decimal("0.00")


def calculate_fee(total_minutes: int, tariff_rows: Iterable[Mapping], grace_minutes: int | None = None) -> Decimal:
    """Eski tekil kademe ücreti (geriye dönük uyumluluk)."""
    rows = list(tariff_rows)
    total_minutes = max(0, int(total_minutes))
    if total_minutes <= MINUTES_PER_DAY:
        price = get_tariff_price(total_minutes, rows)
        in_grace = grace_minutes is not None and grace_minutes > 0 and total_minutes <= grace_minutes
        if price == 0 and grace_minutes is not None and not in_grace:
            price = min_paid_price(rows)
        return price
    full_days = total_minutes // MINUTES_PER_DAY
    rem_minutes = total_minutes % MINUTES_PER_DAY
    return _d(full_days * daily_cap_price(rows) + get_tariff_price(rem_minutes, rows))


def load_tariffs() -> list[dict]:
    with db.get_engine().connect() as conn:
        rows = conn.execute(select(db.tariffs).order_by(db.tariffs.c.min_minutes)).mappings().all()
    return [dict(r) for r in rows]


def fee_for_minutes(total_minutes: int, tariff_rows: list[dict] | None = None, grace_minutes: int | None = None) -> Decimal:
    rows = tariff_rows if tariff_rows is not None else load_tariffs()
    return calculate_fee(total_minutes, rows, grace_minutes)


# ------------------------------------------------------------------ Time-Bucket motoru
def default_tariff_profiles() -> dict[str, dict[str, Any]]:
    """Seed yapısından varsayılan Gündüz / Gece profilleri sözlüğü üretir."""
    out: dict[str, dict[str, Any]] = {}
    for p in db.DEFAULT_TARIFF_PROFILES:
        code = p["code"]
        out[code] = {
            "id": 1 if code == "DAY" else 2,
            "code": code,
            "name": p["name"],
            "start_time": p["start_time"],
            "end_time": p["end_time"],
            "is_flat_rate": bool(p["is_flat_rate"]),
            "flat_price": float(p["flat_price"]),
            "daily_cap_price": float(p["daily_cap_price"]),
            "tiers": [
                {
                    "id": idx + 1,
                    "min_minutes": int(t["min_minutes"]),
                    "max_minutes": int(t["max_minutes"]),
                    "price": float(t["price"]),
                }
                for idx, t in enumerate(db.DEFAULT_TARIFF_TIERS.get(code, []))
            ],
        }
    return out


def _normalize_profiles(profiles: Mapping[str, Mapping] | Iterable[Mapping] | None) -> dict[str, dict[str, Any]]:
    defaults = default_tariff_profiles()
    if profiles is None:
        return defaults
    raw_map: dict[str, Mapping] = {}
    if isinstance(profiles, Mapping):
        for k, v in profiles.items():
            raw_map[str(k).upper()] = v
    else:
        for item in profiles:
            code = str(item.get("code", "")).upper()
            if code in ("DAY", "NIGHT"):
                raw_map[code] = item

    out: dict[str, dict[str, Any]] = {}
    for code in ("DAY", "NIGHT"):
        src = raw_map.get(code, defaults[code])
        d = defaults[code]
        tiers = sorted(
            [
                {
                    "id": int(t["id"]) if t.get("id") is not None else None,
                    "min_minutes": int(t["min_minutes"]),
                    "max_minutes": int(t["max_minutes"]),
                    "price": float(t["price"]),
                }
                for t in (src.get("tiers") if src.get("tiers") is not None else d["tiers"])
            ],
            key=lambda x: (x["min_minutes"], x["max_minutes"]),
        )
        out[code] = {
            "id": int(src.get("id") or d["id"]),
            "code": code,
            "name": str(src.get("name") or d["name"]),
            "start_time": parse_time_value(src.get("start_time"), d["start_time"]),
            "end_time": parse_time_value(src.get("end_time"), d["end_time"]),
            "is_flat_rate": bool(src.get("is_flat_rate", False)),
            "flat_price": float(src.get("flat_price") if src.get("flat_price") is not None else d["flat_price"]),
            "daily_cap_price": float(
                src.get("daily_cap_price") if src.get("daily_cap_price") is not None else d["daily_cap_price"]
            ),
            "tiers": tiers,
        }
    return out


def load_tariff_profiles(conn=None) -> dict[str, dict[str, Any]]:
    """Veritabanından Gündüz/Gece profillerini ve kademelerini yükler."""
    def _query(c) -> dict[str, dict[str, Any]]:
        p_rows = c.execute(select(db.tariff_profiles)).mappings().all()
        if not p_rows:
            return default_tariff_profiles()
        t_rows = c.execute(
            select(db.tariff_tiers).order_by(db.tariff_tiers.c.min_minutes, db.tariff_tiers.c.max_minutes)
        ).mappings().all()
        tiers_by_pid: dict[int, list[dict[str, Any]]] = {}
        for tr in t_rows:
            tiers_by_pid.setdefault(int(tr["profile_id"]), []).append(
                {
                    "id": int(tr["id"]),
                    "profile_id": int(tr["profile_id"]),
                    "min_minutes": int(tr["min_minutes"]),
                    "max_minutes": int(tr["max_minutes"]),
                    "price": float(tr["price"]),
                }
            )
        loaded: dict[str, dict[str, Any]] = {}
        for pr in p_rows:
            code = str(pr["code"]).upper()
            loaded[code] = {
                "id": int(pr["id"]),
                "code": code,
                "name": str(pr["name"]),
                "start_time": parse_time_value(pr["start_time"]),
                "end_time": parse_time_value(pr["end_time"]),
                "is_flat_rate": bool(pr["is_flat_rate"]),
                "flat_price": float(pr["flat_price"]),
                "daily_cap_price": float(pr["daily_cap_price"]),
                "tiers": tiers_by_pid.get(int(pr["id"]), []),
            }
        return _normalize_profiles(loaded)

    if conn is not None:
        return _query(conn)
    with db.get_engine().connect() as c:
        return _query(c)


def _is_day_time(tod: time, day_start: time, day_end: time) -> bool:
    if day_start == day_end:
        return True
    if day_start < day_end:
        return day_start <= tod < day_end
    return tod >= day_start or tod < day_end


def _split_time_buckets(
    entry_time: datetime,
    exit_time: datetime,
    day_start: time,
    day_end: time,
) -> tuple[int, list[tuple[str, int]]]:
    """[entry_time, exit_time) aralığını kesintisiz DAY / NIGHT bloklarına böler."""
    raw_secs = max(0.0, (exit_time - entry_time).total_seconds())
    total_minutes = int(math.ceil(raw_secs / 60.0))

    if total_minutes == 0:
        code = "DAY" if _is_day_time(entry_time.time(), day_start, day_end) else "NIGHT"
        return 0, [(code, 0)]

    eff_exit = entry_time + timedelta(minutes=total_minutes)
    boundaries: set[datetime] = set()
    cur_day: date = entry_time.date() - timedelta(days=1)
    last_day: date = eff_exit.date() + timedelta(days=1)
    while cur_day <= last_day:
        for t in (day_start, day_end):
            dt = datetime.combine(cur_day, t)
            if entry_time < dt < eff_exit:
                boundaries.add(dt)
        cur_day += timedelta(days=1)

    points = [entry_time, *sorted(boundaries), eff_exit]
    raw_segments: list[tuple[str, float]] = []
    for a, b in zip(points, points[1:]):
        secs = (b - a).total_seconds()
        if secs <= 0:
            continue
        code = "DAY" if _is_day_time(a.time(), day_start, day_end) else "NIGHT"
        if raw_segments and raw_segments[-1][0] == code:
            raw_segments[-1] = (code, raw_segments[-1][1] + secs)
        else:
            raw_segments.append((code, secs))

    # Tam dakika dağılımı (largest-remainder yöntemiyle toplam = total_minutes garanti)
    exact_mins = [secs / 60.0 for _, secs in raw_segments]
    floors = [int(math.floor(m + 1e-9)) for m in exact_mins]
    rem = total_minutes - sum(floors)
    if rem > 0:
        order = sorted(range(len(raw_segments)), key=lambda i: exact_mins[i] - floors[i], reverse=True)
        for idx in order[:rem]:
            floors[idx] += 1
    elif rem < 0:
        order = sorted(range(len(raw_segments)), key=lambda i: exact_mins[i] - floors[i])
        for idx in order[: abs(rem)]:
            if floors[idx] > 0:
                floors[idx] -= 1

    blocks: list[tuple[str, int]] = []
    for (code, _), mins in zip(raw_segments, floors):
        if mins > 0:
            if blocks and blocks[-1][0] == code:
                blocks[-1] = (code, blocks[-1][1] + mins)
            else:
                blocks.append((code, mins))

    if not blocks:
        code = "DAY" if _is_day_time(entry_time.time(), day_start, day_end) else "NIGHT"
        blocks = [(code, total_minutes)]
    return total_minutes, blocks


def _price_block(block_minutes: int, profile: Mapping[str, Any]) -> Decimal:
    if bool(profile.get("is_flat_rate")):
        return _d(profile.get("flat_price", 0))

    tiers = sorted(
        profile.get("tiers") or [],
        key=lambda t: (int(t["min_minutes"]), int(t["max_minutes"])),
    )
    cap = _d(profile.get("daily_cap_price", 0))
    if not tiers:
        return cap

    mins = max(0, int(block_minutes))
    for t in tiers:
        if int(t["min_minutes"]) <= mins <= int(t["max_minutes"]):
            return _d(t["price"])
    for t in tiers:
        if mins < int(t["min_minutes"]):
            return _d(t["price"])

    if cap > 0:
        return cap
    return max(_d(t["price"]) for t in tiers)


def calculate_parking_fee(
    entry_time: datetime,
    exit_time: datetime,
    profiles: Mapping[str, Mapping] | Iterable[Mapping] | None = None,
    grace_minutes: int | None = None,
) -> dict[str, Any]:
    """Giriş/çıkış zaman damgalarını Gündüz/Gece dilim bloklarına ayırıp toplam ücreti hesaplar."""
    prof_map = _normalize_profiles(profiles if profiles is not None else load_tariff_profiles())
    day_prof = prof_map["DAY"]
    night_prof = prof_map["NIGHT"]

    raw_secs = max(0.0, (exit_time - entry_time).total_seconds())
    total_minutes = int(math.ceil(raw_secs / 60.0))

    if grace_minutes is not None and grace_minutes > 0 and total_minutes <= grace_minutes:
        return {
            "total_minutes": total_minutes,
            "day_minutes": 0,
            "night_minutes": 0,
            "day_fee": 0.0,
            "night_fee": 0.0,
            "total_fee": 0.0,
            "is_free_grace": True,
            "breakdown_text": f"Cayma Süresi ({_fmt_duration_tr(total_minutes)}): 0.00 ₺",
            "blocks": [],
        }

    total_minutes, blocks = _split_time_buckets(
        entry_time,
        exit_time,
        day_prof["start_time"],
        day_prof["end_time"],
    )

    day_minutes = 0
    night_minutes = 0
    day_fee = Decimal("0.00")
    night_fee = Decimal("0.00")
    priced_blocks: list[dict[str, Any]] = []

    for code, mins in blocks:
        prof = day_prof if code == "DAY" else night_prof
        fee = _price_block(mins, prof)
        if code == "DAY":
            day_minutes += mins
            day_fee += fee
        else:
            night_minutes += mins
            night_fee += fee
        priced_blocks.append({"code": code, "minutes": mins, "fee": float(fee)})

    total_fee = _d(day_fee + night_fee)

    parts: list[str] = []
    if day_minutes > 0 or (day_fee > 0 and night_minutes == 0):
        parts.append(f"Gündüz ({_fmt_duration_tr(day_minutes)}): {float(day_fee):.2f} ₺")
    if night_minutes > 0 or (night_fee > 0 and day_minutes == 0):
        parts.append(f"Gece ({_fmt_duration_tr(night_minutes)}): {float(night_fee):.2f} ₺")
    if not parts:
        # 0 dakika ve grace=0 durumu
        code0 = blocks[0][0] if blocks else "DAY"
        lbl = "Gündüz" if code0 == "DAY" else "Gece"
        parts.append(f"{lbl} (0 dk): {float(total_fee):.2f} ₺")

    return {
        "total_minutes": total_minutes,
        "day_minutes": day_minutes,
        "night_minutes": night_minutes,
        "day_fee": float(_d(day_fee)),
        "night_fee": float(_d(night_fee)),
        "total_fee": float(total_fee),
        "is_free_grace": False,
        "breakdown_text": " + ".join(parts),
        "blocks": priced_blocks,
    }
