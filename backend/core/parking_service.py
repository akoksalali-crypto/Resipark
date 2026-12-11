"""Otopark iş kuralları: giriş/çıkış akışları, çift tetikleme koruması, tahsilat, bariyer."""
from __future__ import annotations

import logging
import re
import threading
import time
from datetime import date, datetime, timedelta
from decimal import Decimal
from typing import Any, Callable

from sqlalchemy import and_, func, insert, or_, select, update

import config
from core import edition_manager, fuzzy_matcher, tariff_engine, tray_icon
from core.anpr_engine import (
    decode_image,
    extract_foreign_country_code,
    format_plate,
    normalize_foreign_plate,
    normalize_manual_plate,
    normalize_plate,
    render_synthetic_frame,
)
from core.hardware_relay import RelayController, RelayError
from core.settings_store import SettingsStore
from database import db

log = logging.getLogger("smartpark.parking")

try:
    import cv2  # type: ignore
except ImportError:  # pragma: no cover
    cv2 = None

PS = db.parking_sessions

PAYMENT_SOURCES = ("WEB_CASHIER", "DESKTOP_CASHIER", "EXIT_DESK", "KIOSK", "ONLINE_PORTAL")


def normalize_payment_source(value: str | None, default: str | None = None) -> str | None:
    if value is None:
        return default
    cleaned = str(value).strip().upper()
    return cleaned if cleaned in PAYMENT_SOURCES else default


def empty_source_breakdown() -> dict[str, dict[str, Any]]:
    return {
        src: {"cash": 0.0, "pos": 0.0, "cash_count": 0, "pos_count": 0, "total": 0.0, "count": 0}
        for src in PAYMENT_SOURCES
    }


def session_channel_slices(
    *,
    status: str | None,
    paid_at: datetime | None,
    payment_method: str | None,
    paid_amount: Any,
    payment_source: str | None = None,
    prepay_amount: Any = 0,
    prepay_method: str | None = None,
    prepay_source: str | None = None,
) -> list[tuple[str, str, float]]:
    """Oturumdaki tahsilatı kanal (WEB_CASHIER / DESKTOP_CASHIER / EXIT_DESK) dilimlerine böler."""
    total_paid = _f(paid_amount)
    if total_paid <= 0:
        return []
    src = normalize_payment_source(payment_source)
    pre_src = normalize_payment_source(prepay_source)
    method = (payment_method or "CASH").upper()
    pre_amt = _f(prepay_amount)
    slices: list[tuple[str, str, float]] = []
    if pre_amt > 0:
        first_amt = round(min(total_paid, pre_amt), 2)
        first_src = pre_src or src or "DESKTOP_CASHIER"
        first_method = (prepay_method or method).upper()
        if first_amt > 0 and first_method in ("CASH", "POS"):
            slices.append((first_src, first_method, first_amt))
        rem = round(total_paid - first_amt, 2)
        if rem > 0 and method in ("CASH", "POS"):
            slices.append((src or "EXIT_DESK", method, rem))
        return slices
    default_src = "DESKTOP_CASHIER" if (status == "ACTIVE" and paid_at is not None) else "EXIT_DESK"
    if method in ("CASH", "POS"):
        slices.append((src or default_src, method, round(total_paid, 2)))
    return slices


def accumulate_source_breakdown(
    by_source: dict[str, dict[str, Any]],
    slices: list[tuple[str, str, float]],
) -> None:
    for src, method, amt in slices:
        bucket = by_source.setdefault(
            src, {"cash": 0.0, "pos": 0.0, "cash_count": 0, "pos_count": 0, "total": 0.0, "count": 0}
        )
        if method == "CASH":
            bucket["cash"] = round(bucket["cash"] + amt, 2)
            bucket["cash_count"] = int(bucket.get("cash_count") or 0) + 1
        elif method == "POS":
            bucket["pos"] = round(bucket["pos"] + amt, 2)
            bucket["pos_count"] = int(bucket.get("pos_count") or 0) + 1
        else:
            continue
        bucket["total"] = round(bucket["cash"] + bucket["pos"], 2)
        bucket["count"] += 1


def accumulate_portal_renewals(
    conn,
    by_source: dict[str, dict[str, Any]],
    *,
    start: datetime | None = None,
    end: datetime | None = None,
    shift_id: int | None = None,
    inclusive_end: bool = False,
) -> tuple[float, int, list[tuple[datetime, float]]]:
    """Onaylı ONLINE_PORTAL abonelik yenilemelerini kanal dağılımına işler."""
    SR = db.subscription_renewals
    conds = [SR.c.status == "APPROVED"]
    if shift_id is not None:
        conds.append(SR.c.shift_id == shift_id)
    if start is not None:
        conds.append(SR.c.updated_at >= start)
    if end is not None:
        conds.append(SR.c.updated_at <= end if inclusive_end else SR.c.updated_at < end)
    rows = conn.execute(select(SR.c.amount, SR.c.updated_at).where(and_(*conds))).all()
    total_amt = 0.0
    total_cnt = 0
    events: list[tuple[datetime, float]] = []
    bucket = by_source.setdefault(
        "ONLINE_PORTAL",
        {"cash": 0.0, "pos": 0.0, "cash_count": 0, "pos_count": 0, "total": 0.0, "count": 0},
    )
    for amt_raw, upd_dt in rows:
        amt = round(_f(amt_raw), 2)
        if amt <= 0:
            continue
        bucket["pos"] = round(bucket["pos"] + amt, 2)
        bucket["pos_count"] = int(bucket.get("pos_count") or 0) + 1
        bucket["total"] = round(bucket["cash"] + bucket["pos"], 2)
        bucket["count"] += 1
        total_amt = round(total_amt + amt, 2)
        total_cnt += 1
        if upd_dt is not None:
            events.append((upd_dt, amt))
    return total_amt, total_cnt, events


class ServiceError(Exception):
    def __init__(self, message: str, status_code: int = 400) -> None:
        super().__init__(message)
        self.message = message
        self.status_code = status_code


def dispatch_receipt_print_async(session_id: int, force: bool = False,
                                 printer_settings: SettingsStore | None = None) -> None:
    """80mm ESC/POS fiş yazdırmayı bariyer darbesini bekletmeden/öncesinde başlatır."""
    from core.settings_store import settings as global_settings

    cfg = printer_settings or global_settings
    raw_ip = cfg.get("receipt_printer_ip", "").strip()
    if not raw_ip:
        return
    if not force and cfg.get("receipt_auto_print", "0") != "1":
        return
    raw_port = cfg.get("receipt_printer_port", "9100")

    def _bg_print() -> None:
        try:
            from api.routes_comms import _build_receipt_data
            from core.receipt_printer import build_receipt_escpos, send_raw_escpos

            receipt = _build_receipt_data(session_id)
            send_raw_escpos(raw_ip, raw_port, build_receipt_escpos(receipt))
        except Exception as exc:  # noqa: BLE001
            log.warning("80mm fiş yazdırma başarısız (oturum=%s): %s", session_id, exc)

    threading.Thread(target=_bg_print, name=f"pos-print-{session_id}", daemon=True).start()


# --------------------------------------------------------------------- helpers
def now_local() -> datetime:
    return datetime.now().replace(microsecond=0)


def minutes_between(start: datetime, end: datetime) -> int:
    return max(0, int((end - start).total_seconds() // 60))


def duration_text(minutes: int) -> str:
    minutes = max(0, int(minutes))
    days, rem = divmod(minutes, 1440)
    hours, mins = divmod(rem, 60)
    parts = []
    if days:
        parts.append(f"{days} gün")
    if hours or days:
        parts.append(f"{hours} sa")
    parts.append(f"{mins} dk")
    return " ".join(parts)


def _f(value) -> float:
    return float(value or 0)


def session_dict(row) -> dict:
    m = dict(row._mapping) if hasattr(row, "_mapping") else dict(row)
    return {
        "id": int(m["id"]),
        "plate_number": m["plate_number"],
        "plate_display": format_plate(m["plate_number"]),
        "raw_ocr_text": m.get("raw_ocr_text"),
        "confidence": m.get("confidence"),
        "entry_time": m["entry_time"],
        "exit_time": m.get("exit_time"),
        "duration_minutes": int(m.get("duration_minutes") or 0),
        "day_minutes": int(m.get("day_minutes") or 0),
        "night_minutes": int(m.get("night_minutes") or 0),
        "day_fee": _f(m.get("day_fee")),
        "night_fee": _f(m.get("night_fee")),
        "calculated_fee": _f(m.get("calculated_fee")),
        "service_fee": _f(m.get("service_fee")),
        "paid_amount": _f(m.get("paid_amount")),
        "paid_at": m.get("paid_at"),
        "payment_status": (m.get("payment_status") or "UNPAID").upper(),
        "locked_by_kiosk": m.get("locked_by_kiosk"),
        "lock_expires_at": m.get("lock_expires_at"),
        "exit_deadline": m.get("exit_deadline"),
        "pos_tx_id": m.get("pos_tx_id"),
        "tax_id": m.get("tax_id"),
        "payment_method": m.get("payment_method"),
        "payment_source": m.get("payment_source"),
        "prepay_amount": _f(m.get("prepay_amount")),
        "prepay_method": m.get("prepay_method"),
        "prepay_source": m.get("prepay_source"),
        "collector_label": m.get("collector_label"),
        "entry_image_path": m.get("entry_image_path"),
        "exit_image_path": m.get("exit_image_path"),
        "entry_rear_image_path": m.get("entry_rear_image_path"),
        "exit_rear_image_path": m.get("exit_rear_image_path"),
        "entry_left_image_path": m.get("entry_left_image_path"),
        "entry_right_image_path": m.get("entry_right_image_path"),
        "exit_left_image_path": m.get("exit_left_image_path"),
        "exit_right_image_path": m.get("exit_right_image_path"),
        "entry_rear_plate": m.get("entry_rear_plate"),
        "exit_rear_plate": m.get("exit_rear_plate"),
        "dual_verified": bool(m.get("dual_verified")),
        "subscriber_id": m.get("subscriber_id"),
        "shift_id": m.get("shift_id"),
        "key_slot": m.get("key_slot"),
        "visit_group_id": m.get("visit_group_id"),
        "visit_unit_label": m.get("visit_unit_label"),
        "is_foreign_plate": bool(m.get("is_foreign_plate")),
        "country_code": (m.get("country_code") or ("INT" if m.get("is_foreign_plate") else "TR")),
        "status": m.get("status"),
    }


def parse_dt(value: str | datetime | None) -> datetime | None:
    if value is None or value == "":
        return None
    if isinstance(value, datetime):
        return value.replace(tzinfo=None, microsecond=0)
    try:
        return datetime.fromisoformat(str(value).replace("Z", "")).replace(tzinfo=None, microsecond=0)
    except ValueError as exc:
        raise ServiceError(f"Geçersiz tarih/saat: {value}") from exc


# --------------------------------------------------------------------- service
class ParkingService:
    def __init__(self, settings: SettingsStore, relay: RelayController, emit: Callable[[str, Any], None]) -> None:
        self.settings = settings
        self.relay = relay
        self.emit = emit
        self._lock = threading.RLock()
        self._last_seen: dict[tuple[str, str], float] = {}
        self._recent_gate_events: dict[str, dict[str, Any]] = {}
        self._pending_unregistered_entry: dict[str, Any] | None = None
        self._snapshot_provider: Callable[[str], bytes | None] | None = None
        self._demo_cooldown_override: int | None = 30
        self._pending_attention: dict[str, Any] | None = None

    def set_snapshot_provider(self, provider: Callable[[str], bytes | None] | None) -> None:
        self._snapshot_provider = provider

    # ------------------------------------------------------------ cooldown
    def _cooldown_remaining(self, gate: str, plate: str) -> float:
        if db.is_demo_mode() and self._demo_cooldown_override is not None:
            cooldown = max(0, int(self._demo_cooldown_override))
        else:
            cooldown = max(0, self.settings.get_int("cooldown_seconds", 60))
        last = self._last_seen.get((gate, plate))
        if last is None:
            return 0.0
        remaining = cooldown - (time.monotonic() - last)
        return remaining if remaining > 0 else 0.0

    def _mark_seen(self, gate: str, plate: str) -> None:
        self._last_seen[(gate, plate)] = time.monotonic()
        if len(self._last_seen) > 5000:  # bellek temizliği
            limit = time.monotonic() - 3600
            self._last_seen = {k: v for k, v in self._last_seen.items() if v > limit}

    def reset_cooldown(self) -> None:
        self._last_seen.clear()

    # ------------------------------------------------------------ images
    @staticmethod
    def _capture_target(folder_key: str, ts: datetime) -> tuple[Path, str]:
        sub_rel = f"{ts:%Y-%m-%d}/{folder_key.lower()}"
        demo_dir = db.demo_captures_dir()
        demo_prefix = db.demo_captures_rel_prefix()
        if demo_dir is not None and demo_prefix:
            folder = demo_dir / ts.strftime("%Y-%m-%d") / folder_key.lower()
            rel_dir = f"{demo_prefix}/{sub_rel}"
        else:
            folder = config.CAPTURES_DIR / ts.strftime("%Y-%m-%d") / folder_key.lower()
            rel_dir = sub_rel
        folder.mkdir(parents=True, exist_ok=True)
        return folder, rel_dir

    def save_capture(self, gate: str, plate: str, ts: datetime, frame=None, image_bytes: bytes | None = None) -> str | None:
        if cv2 is None:
            return None
        if frame is None and image_bytes:
            frame = decode_image(image_bytes)
        if frame is None:
            frame = render_synthetic_frame(plate, gate, ts.strftime("%d.%m.%Y %H:%M:%S"))
        if frame is None:
            return None
        folder, rel_dir = self._capture_target(gate, ts)
        name = f"{ts:%H%M%S}_{plate}_{int(time.time() * 1000) % 1000:03d}.jpg"
        ok = cv2.imwrite(str(folder / name), frame, [int(cv2.IMWRITE_JPEG_QUALITY), 88])
        return f"{rel_dir}/{name}" if ok else None

    def save_live_snapshot(self, folder_key: str, channel: str, label: str | None, ts: datetime) -> str | None:
        if self._snapshot_provider is None:
            return None
        try:
            raw = self._snapshot_provider(channel)
        except Exception as exc:  # noqa: BLE001
            log.debug("[%s] anlık kare alınamadı: %s", channel, exc)
            return None
        if not raw:
            return None
        safe_label = re.sub(r"[^A-Z0-9]", "", (label or "MANUAL").upper())[:16] or "MANUAL"
        folder, rel_dir = self._capture_target(folder_key, ts)
        name = f"{ts:%H%M%S}_{safe_label}_{int(time.time() * 1000) % 1000:03d}.jpg"
        try:
            (folder / name).write_bytes(raw)
            return f"{rel_dir}/{name}"
        except OSError as exc:
            log.warning("Kanıt fotoğrafı yazılamadı (%s): %s", folder / name, exc)
            return None

    # ------------------------------------------------------------ demo & dikkat bildirimleri
    def demo_status(self) -> dict[str, Any]:
        st = db.get_demo_state()
        normal_cd = max(0, self.settings.get_int("cooldown_seconds", 60))
        eff_cd = (
            max(0, int(self._demo_cooldown_override))
            if (st.get("enabled") and self._demo_cooldown_override is not None)
            else normal_cd
        )
        st["cooldown_seconds"] = self._demo_cooldown_override
        st["effective_cooldown_seconds"] = eff_cd
        return st

    def set_demo_mode(self, enabled: bool, cooldown_seconds: int | None = 30) -> dict[str, Any]:
        """İzole Demo modunu açar veya kapatır; gerçek veritabanına/fotoğraflara dokunmaz."""
        with self._lock:
            if enabled:
                db.enter_demo_sandbox(copy_settings=True)
                self._demo_cooldown_override = cooldown_seconds
            else:
                db.exit_demo_sandbox()
                self._demo_cooldown_override = 30
            self.settings.load()
            self.reset_cooldown()
            self._recent_gate_events.clear()
            self._pending_unregistered_entry = None
            self._pending_attention = None
            st = self.demo_status()
        self.emit("DEMO_MODE_CHANGED", st)
        self.emit("SESSIONS_CHANGED", {})
        return st

    def record_attention(self, event_type: str, title: str, message: str, payload: dict[str, Any]) -> None:
        self._pending_attention = {
            "event": event_type,
            "title": title,
            "message": message,
            "plate_number": payload.get("plate_number"),
            "plate_display": payload.get("plate_display"),
            "gate": payload.get("gate"),
            "created_at": now_local().isoformat(),
            "_mono": time.monotonic(),
        }
        tray_icon.wake_desktop_for_attention(title, message, debounce_seconds=10.0)

    def get_pending_attention(self, max_age_seconds: float = 180.0) -> dict[str, Any] | None:
        att = self._pending_attention
        if not att:
            return None
        if (time.monotonic() - float(att.get("_mono", 0.0))) > max_age_seconds:
            self._pending_attention = None
            return None
        return {k: v for k, v in att.items() if k != "_mono"}

    def clear_pending_attention(self) -> None:
        self._pending_attention = None

    def _capture_side_snapshots(self, gate: str, plate: str, ts: datetime, force: bool = False) -> tuple[str | None, str | None]:
        """Sol ve sağ yedek delil kameralarından anlık fotoğraf yakalar."""
        if not force:
            if self.settings.get("side_cameras_enabled", "0") != "1":
                return None, None
            scope = (self.settings.get("side_cameras_gate", "BOTH") or "BOTH").strip().upper()
            if scope not in ("BOTH", gate.upper()):
                return None, None
        prefix = "entry" if gate.upper() == "ENTRY" else "exit"
        left_img = self.save_live_snapshot(f"{prefix}_left", "SIDE_LEFT", plate, ts)
        right_img = self.save_live_snapshot(f"{prefix}_right", "SIDE_RIGHT", plate, ts)
        return left_img, right_img

    # ------------------------------------------------------------ barrier
    def open_barrier(self, gate: str, source: str, plate: str | None = None, notes: str | None = None,
                     image_path: str | None = None, rear_image_path: str | None = None) -> dict:
        gate = gate.upper()
        result: dict[str, Any] = {"gate": gate, "trigger_source": source, "plate_number": plate, "ok": True}
        try:
            result.update(self.relay.pulse(gate))
        except RelayError as exc:
            result.update(ok=False, error=str(exc))
            notes = f"{notes + ' ' if notes else ''}[RÖLE HATASI: {exc}]"
            log.error("Bariyer açılamadı (%s): %s", gate, exc)
        created = now_local()
        prefix = "manual_" if source == "MANUAL_OVERRIDE" else ""
        if image_path is None:
            image_path = self.save_live_snapshot(f"{prefix}{gate.lower()}", gate, plate or "MANUAL", created)
        if rear_image_path is None:
            rear_image_path = self.save_live_snapshot(
                f"{prefix}{gate.lower()}_rear", f"{gate}_REAR", plate or "MANUAL", created
            )
        with db.get_engine().begin() as conn:
            res = conn.execute(
                insert(db.barrier_logs).values(
                    gate=gate,
                    trigger_source=source,
                    plate_number=plate,
                    image_path=image_path,
                    rear_image_path=rear_image_path,
                    notes=(notes or None) and notes[:255],
                    created_at=created,
                )
            )
            result["log_id"] = int(res.inserted_primary_key[0])
        result["image_path"] = image_path
        result["rear_image_path"] = rear_image_path
        result["notes"] = notes
        result["created_at"] = created
        self.emit("BARRIER_EVENT", result)
        return result

    # ------------------------------------------------------------ queries
    @staticmethod
    def _resolve_subscriber(conn, plate: str, day: date, session_sub_id: int | None = None) -> dict | None:
        s = db.subscribers
        sp = db.subscriber_plates

        def _sub_dict(sub_id: int, r: Any, plate_type: str) -> dict:
            grp_id = getattr(r, "group_id", None)
            grp = None
            if grp_id is not None:
                grow = conn.execute(
                    select(db.subscriber_groups).where(
                        and_(db.subscriber_groups.c.id == int(grp_id), db.subscriber_groups.c.is_active.is_(True))
                    )
                ).first()
                if grow is not None:
                    raw_gmc = getattr(grow, "max_concurrent_vehicles", None)
                    grp = {
                        "group_id": int(grow.id),
                        "group_name": str(grow.name or ""),
                        "group_type": str(grow.group_type or "CORPORATE").upper(),
                        "group_max_concurrent": 1 if raw_gmc is None else max(0, int(raw_gmc)),
                        "group_overflow_policy": str(getattr(grow, "overflow_policy", "HOURLY_TARIFF") or "HOURLY_TARIFF").upper(),
                    }
            is_indef = bool(getattr(r, "is_indefinite", False))
            end_d = getattr(r, "end_date", None)
            days_left = None if (is_indef or end_d is None) else (end_d - day).days
            return {
                "id": sub_id,
                "owner_name": r.owner_name or "",
                "phone": (getattr(r, "phone", None) or "").strip(),
                "preferred_notify_channel": (getattr(r, "preferred_notify_channel", None) or "SMS").upper(),
                "max_concurrent_vehicles": int(getattr(r, "max_concurrent_vehicles", 1) or 1),
                "is_indefinite": is_indef,
                "end_date": end_d.isoformat() if end_d else None,
                "days_left": days_left,
                "plate_type": plate_type,
                "group_id": grp["group_id"] if grp else None,
                "group_name": grp["group_name"] if grp else None,
                "group_type": grp["group_type"] if grp else None,
                "group_max_concurrent": grp["group_max_concurrent"] if grp else None,
                "group_overflow_policy": grp["group_overflow_policy"] if grp else None,
            }

        valid_end_cond = or_(s.c.is_indefinite.is_(True), s.c.end_date >= day)
        if session_sub_id is not None:
            row = conn.execute(
                select(s).where(
                    and_(s.c.id == session_sub_id, s.c.is_active.is_(True), s.c.start_date <= day, valid_end_cond)
                )
            ).first()
            if row is not None:
                return _sub_dict(int(row.id), row, "SUBSTITUTE")
        row = conn.execute(
            select(s).where(
                and_(s.c.plate_number == plate, s.c.is_active.is_(True), s.c.start_date <= day, valid_end_cond)
            )
        ).first()
        if row is not None:
            return _sub_dict(int(row.id), row, "PRIMARY")
        prow = conn.execute(
            select(
                sp,
                s.c.owner_name,
                s.c.phone,
                s.c.max_concurrent_vehicles,
                s.c.preferred_notify_channel,
                s.c.end_date,
                s.c.is_indefinite,
                s.c.group_id,
            )
            .select_from(sp.join(s, sp.c.subscriber_id == s.c.id))
            .where(
                and_(
                    sp.c.plate_number == plate,
                    sp.c.is_active.is_(True),
                    s.c.is_active.is_(True),
                    s.c.start_date <= day,
                    valid_end_cond,
                    or_(sp.c.valid_from.is_(None), sp.c.valid_from <= day),
                    or_(sp.c.valid_until.is_(None), sp.c.valid_until >= day),
                )
            )
        ).first()
        if prow is not None:
            return _sub_dict(int(prow.subscriber_id), prow, str(prow.plate_type))
        return None

    @staticmethod
    def _active_subscriber_count(conn, subscriber_id: int, exclude_session_id: int | None = None) -> int:
        stmt = select(func.count()).select_from(PS).where(
            and_(PS.c.status == "ACTIVE", PS.c.subscriber_id == subscriber_id)
        )
        if exclude_session_id is not None:
            stmt = stmt.where(PS.c.id != exclude_session_id)
        return int(conn.execute(stmt).scalar_one())

    @staticmethod
    def _active_group_count(conn, group_id: int, exclude_session_id: int | None = None) -> int:
        sub_ids_stmt = select(db.subscribers.c.id).where(db.subscribers.c.group_id == group_id)
        stmt = select(func.count()).select_from(PS).where(
            and_(PS.c.status == "ACTIVE", PS.c.subscriber_id.in_(sub_ids_stmt))
        )
        if exclude_session_id is not None:
            stmt = stmt.where(PS.c.id != exclude_session_id)
        return int(conn.execute(stmt).scalar_one())

    def _resolve_guest_pass(self, conn, plate: str, at_time: datetime) -> dict | None:
        if not edition_manager.is_feature_enabled(self.settings, "feature_guest_passes", default=True):
            return None
        gp = db.guest_passes
        row = conn.execute(
            select(gp)
            .where(
                and_(
                    gp.c.plate_number == plate,
                    gp.c.is_used.is_(False),
                    gp.c.valid_from <= at_time + timedelta(seconds=60),
                    gp.c.valid_until >= at_time,
                )
            )
            .order_by(gp.c.id.desc())
        ).first()
        return dict(row._mapping) if row is not None else None

    @staticmethod
    def _special_plate(conn, plate: str) -> dict | None:
        sp = db.special_plates
        row = conn.execute(
            select(sp).where(and_(sp.c.plate_number == plate, sp.c.is_active.is_(True)))
        ).first()
        return dict(row._mapping) if row is not None else None

    @staticmethod
    def _active_subscriber(conn, plate: str, day: date):
        return ParkingService._resolve_subscriber(conn, plate, day)

    @staticmethod
    def _active_session(conn, plate: str):
        return conn.execute(
            select(PS).where(and_(PS.c.plate_number == plate, PS.c.status == "ACTIVE")).order_by(PS.c.entry_time.desc())
        ).first()

    @staticmethod
    def _get_session(conn, session_id: int):
        row = conn.execute(select(PS).where(PS.c.id == session_id)).first()
        if row is None:
            raise ServiceError("Oturum bulunamadı.", 404)
        return row

    def _grace(self) -> int:
        return max(0, self.settings.get_int("grace_period_minutes", 15))

    def _prepay_grace(self) -> int:
        return max(0, self.settings.get_int("exit_grace_after_payment_minutes", 15))

    @staticmethod
    def _normalize_session_plate(plate_text: str, is_foreign: bool = False) -> str:
        if is_foreign:
            norm = normalize_manual_plate(plate_text, allow_foreign=True)
            if norm is None:
                raise ServiceError("Yabancı/özel plaka 3-16 karakter (harf/rakam) olmalıdır.")
            return norm
        plate = normalize_plate(plate_text)
        if plate is None:
            raise ServiceError(f"Geçersiz plaka formatı: {plate_text}")
        return plate

    # ------------------------------------------------------------ preview
    def _build_preview(self, conn, session_row, exit_time: datetime, exit_image_path: str | None,
                       tariffs: list[dict] | None = None, profiles: dict | None = None) -> dict:
        sess = session_dict(session_row)
        grace = self._grace()
        prof_map = profiles if profiles is not None else tariff_engine.load_tariff_profiles(conn)
        sub_info = self._resolve_subscriber(conn, sess["plate_number"], exit_time.date(), sess.get("subscriber_id"))
        pool_enabled = edition_manager.is_feature_enabled(self.settings, "feature_pool_quotas", default=True)
        is_sub = False
        if sub_info is not None:
            if sess.get("subscriber_id") == sub_info["id"]:
                is_sub = True
            elif pool_enabled and sub_info.get("group_id") is not None:
                active_cnt = self._active_group_count(conn, sub_info["group_id"], exclude_session_id=sess["id"])
                raw_gmc = sub_info.get("group_max_concurrent")
                grp_limit = 1 if raw_gmc is None else max(0, int(raw_gmc))
                is_sub = active_cnt < grp_limit
            else:
                active_cnt = self._active_subscriber_count(conn, sub_info["id"], exclude_session_id=sess["id"])
                is_sub = active_cnt < sub_info["max_concurrent_vehicles"]

        guest_pass = None if is_sub else self._resolve_guest_pass(conn, sess["plate_number"], exit_time)
        eff_entry_for_fee = sess["entry_time"]
        if guest_pass is not None and (guest_pass.get("pass_type") or "").upper() == "DISCOUNT_MINUTES":
            disc_mins = max(0, int(guest_pass.get("discount_minutes") or 0))
            if disc_mins > 0:
                eff_entry_for_fee = min(exit_time, sess["entry_time"] + timedelta(minutes=disc_mins))

        raw_calc = tariff_engine.calculate_parking_fee(
            sess["entry_time"],
            exit_time,
            profiles=prof_map,
            grace_minutes=grace,
        )
        minutes = int(raw_calc["total_minutes"])
        calc = (
            raw_calc
            if eff_entry_for_fee == sess["entry_time"]
            else tariff_engine.calculate_parking_fee(
                eff_entry_for_fee,
                exit_time,
                profiles=prof_map,
                grace_minutes=grace,
            )
        )
        from core import services_engine

        paid_tariffs_enabled = edition_manager.is_feature_enabled(
            self.settings, "feature_paid_tariffs", default=False
        )
        if is_sub:
            parking_fee = Decimal("0.00")
            in_grace = False
            day_minutes = 0
            night_minutes = 0
            day_fee = 0.0
            night_fee = 0.0
            breakdown_text = (
                f"Havuz Sakin ({sub_info['group_name']})"
                if (sub_info and sub_info.get("group_name"))
                else "Sakin Geçişi"
            )
        elif guest_pass is not None and (guest_pass.get("pass_type") or "").upper() in ("FREE_WINDOW", "SINGLE_EXIT"):
            parking_fee = Decimal("0.00")
            in_grace = False
            day_minutes = 0
            night_minutes = 0
            day_fee = 0.0
            night_fee = 0.0
            breakdown_text = f"Misafir Geçişi ({guest_pass['host_name']})"
        elif not paid_tariffs_enabled:
            parking_fee = Decimal("0.00")
            in_grace = False
            day_minutes = 0
            night_minutes = 0
            day_fee = 0.0
            night_fee = 0.0
            breakdown_text = "Site / Rezidans Geçişi"
        else:
            in_grace = bool(calc["is_free_grace"])
            parking_fee = Decimal("0.00") if in_grace else Decimal(str(calc["total_fee"]))
            day_minutes = int(calc["day_minutes"])
            night_minutes = int(calc["night_minutes"])
            day_fee = float(calc["day_fee"])
            night_fee = float(calc["night_fee"])
            breakdown_text = str(calc["breakdown_text"])
            if guest_pass is not None and (guest_pass.get("pass_type") or "").upper() == "DISCOUNT_MINUTES":
                disc_m = int(guest_pass.get("discount_minutes") or 0)
                breakdown_text = f"Misafir İndirimi (-{disc_m} dk, {guest_pass['host_name']}) • {breakdown_text}"
        pending_orders = services_engine.pending_orders_for_session(
            conn, sess["id"], sess["plate_number"], sess["entry_time"]
        )
        unpaid_orders = [o for o in pending_orders if o["payment_status"] == "UNPAID_AT_EXIT"]
        service_fee = sum((Decimal(str(o["amount_due"])) for o in unpaid_orders), Decimal("0.00"))
        unfinished = [o for o in pending_orders if o["work_status"] in ("PENDING", "IN_PROGRESS")]

        paid_at = sess.get("paid_at")
        is_prepaid = paid_at is not None
        already_paid = Decimal(str(sess.get("paid_amount") or 0)) if is_prepaid else Decimal("0.00")
        already_paid_service = Decimal(str(sess.get("service_fee") or 0)) if is_prepaid else Decimal("0.00")
        already_paid_parking = max(Decimal("0.00"), already_paid - already_paid_service)
        prepay_grace = self._prepay_grace()
        computed_deadline = (paid_at + timedelta(minutes=prepay_grace)) if is_prepaid else None
        stored_deadline = sess.get("exit_deadline")
        exit_deadline = (
            min(stored_deadline, computed_deadline)
            if (computed_deadline is not None and stored_deadline is not None)
            else computed_deadline
        )
        within_prepay_grace = bool(exit_deadline is not None and exit_time <= exit_deadline)
        remaining_exit_minutes = (
            max(0, int(((exit_deadline - exit_time).total_seconds() + 59) // 60))
            if (exit_deadline is not None and exit_time < exit_deadline)
            else 0
        )

        total_fee = parking_fee + service_fee
        if is_prepaid:
            extra_parking = Decimal("0.00") if within_prepay_grace else max(Decimal("0.00"), parking_fee - already_paid_parking)
            fee = extra_parking + service_fee
            prepay_overtime = (not within_prepay_grace) and (extra_parking > 0)
        else:
            fee = total_fee
            prepay_overtime = False

        gp_type = (guest_pass.get("pass_type") or "").upper() if guest_pass else ""
        if is_prepaid and fee == 0 and not unfinished:
            suggested = "PREPAID"
        elif is_sub and service_fee == 0 and not unfinished:
            suggested = "SUBSCRIBER"
        elif guest_pass is not None and (gp_type in ("FREE_WINDOW", "SINGLE_EXIT") or fee == 0) and service_fee == 0 and not unfinished:
            suggested = "GUEST_PASS"
        elif (in_grace or fee == 0) and service_fee == 0 and not unfinished:
            suggested = "FREE_GRACE"
        else:
            suggested = None

        return {
            "gate": "EXIT",
            "session_id": sess["id"],
            "session": sess,
            "plate_number": sess["plate_number"],
            "plate_display": sess["plate_display"],
            "is_foreign_plate": bool(sess.get("is_foreign_plate")),
            "country_code": sess.get("country_code", "TR"),
            "entry_time": sess["entry_time"],
            "exit_time": exit_time,
            "duration_minutes": minutes,
            "duration_text": duration_text(minutes),
            "day_minutes": day_minutes,
            "night_minutes": night_minutes,
            "day_fee": day_fee,
            "night_fee": night_fee,
            "breakdown_text": breakdown_text,
            "parking_fee": float(parking_fee),
            "service_fee": float(service_fee),
            "total_fee": float(total_fee),
            "fee": float(fee),
            "is_prepaid": is_prepaid,
            "paid_at": paid_at,
            "already_paid": float(already_paid),
            "prepaid_method": sess.get("payment_method") if is_prepaid else None,
            "exit_deadline": exit_deadline,
            "exit_grace_minutes": prepay_grace,
            "within_prepay_grace": within_prepay_grace,
            "remaining_exit_minutes": remaining_exit_minutes,
            "prepay_overtime": prepay_overtime,
            "service_orders": pending_orders,
            "unfinished_services": unfinished,
            "is_subscriber": is_sub,
            "subscriber_name": sub_info["owner_name"] if (is_sub and sub_info) else None,
            "subscriber_is_indefinite": bool(sub_info.get("is_indefinite")) if (is_sub and sub_info) else False,
            "subscriber_end_date": sub_info.get("end_date") if (is_sub and sub_info) else None,
            "subscriber_days_left": sub_info.get("days_left") if (is_sub and sub_info) else None,
            "pool_group_name": sub_info.get("group_name") if (is_sub and sub_info) else None,
            "guest_pass": {
                "id": int(guest_pass["id"]),
                "host_name": guest_pass["host_name"],
                "pass_type": guest_pass["pass_type"],
                "discount_minutes": int(guest_pass.get("discount_minutes") or 0),
            } if guest_pass is not None else None,
            "in_grace": in_grace,
            "suggested_method": suggested,
            "entry_image_path": sess["entry_image_path"],
            "exit_image_path": exit_image_path,
            "entry_rear_image_path": sess.get("entry_rear_image_path"),
            "exit_rear_image_path": sess.get("exit_rear_image_path"),
            "entry_rear_plate": sess.get("entry_rear_plate"),
            "exit_rear_plate": sess.get("exit_rear_plate"),
            "dual_verified": bool(sess.get("dual_verified")),
        }

    # ------------------------------------------------------------ detection
    def handle_detection(self, gate: str, raw_text: str, confidence: float, frame=None,
                         image_bytes: bytes | None = None, source: str = "CAMERA",
                         ignore_cooldown: bool = False, camera_role: str = "FRONT",
                         allow_foreign: bool = False, country_code: str | None = None) -> dict:
        gate = gate.upper()
        if gate not in ("ENTRY", "EXIT"):
            raise ServiceError("Kapı ENTRY veya EXIT olmalı.")
        role = "REAR" if (camera_role or "").upper() == "REAR" else "FRONT"
        plate = normalize_plate(raw_text)
        is_foreign = False
        if plate is None and (allow_foreign or self.settings.get("foreign_plate_lpr_enabled", "1") != "0"):
            plate = normalize_foreign_plate(raw_text)
            is_foreign = plate is not None
        if plate is None:
            data = {"gate": gate, "raw_text": raw_text, "reason": "INVALID_FORMAT", "camera_role": role}
            self.emit("PLATE_IGNORED", data)
            return {"status": "IGNORED_INVALID", **data}
        if is_foreign:
            cc = (country_code or extract_foreign_country_code(raw_text) or "INT").strip().upper()[:6]
            if not cc or cc == "TR":
                cc = "INT"
        else:
            cc = "TR"
        with self._lock:
            ts = now_local()
            raw_clean = (raw_text or "")[:30]
            conf = float(confidence or 0)
            fusion_window = max(0, self.settings.get_int("dual_camera_fusion_window_seconds", 8))
            last = self._recent_gate_events.get(gate)
            if (
                fusion_window > 0
                and last is not None
                and last.get("role") != role
                and (time.monotonic() - last["at"]) <= fusion_window
                and last.get("session_id")
            ):
                fused = self._fuse_dual_camera(gate, role, plate, raw_clean, conf, ts, frame, image_bytes, last)
                if fused is not None:
                    return fused

            remaining = 0.0 if ignore_cooldown else self._cooldown_remaining(gate, plate)
            if remaining > 0:
                data = {"gate": gate, "plate_number": plate, "reason": "COOLDOWN",
                        "remaining_seconds": round(remaining), "camera_role": role}
                self.emit("PLATE_IGNORED", data)
                return {"status": "IGNORED_COOLDOWN", **data}
            if source == "CAMERA" and self.settings.get("di_require_loop_for_lpr", "0") == "1":
                if self.relay.is_loop_active(gate) is False:
                    data = {
                        "gate": gate,
                        "plate_number": plate,
                        "reason": "NO_VEHICLE_LOOP",
                        "camera_role": role,
                    }
                    log.debug("[%s/%s] Loop sensörü pasif, plaka atlandı: %s", gate, role, plate)
                    self.emit("PLATE_IGNORED", data)
                    return {"status": "IGNORED_NO_VEHICLE_LOOP", **data}
            self._mark_seen(gate, plate)
            capture_gate = f"{gate}_REAR" if role == "REAR" else gate
            image_path = self.save_capture(capture_gate, plate, ts, frame=frame, image_bytes=image_bytes)
            log.info("[%s/%s] Plaka: %s (ham=%r, güven=%.2f, kaynak=%s)", gate, role, plate, raw_clean, conf, source)
            if gate == "ENTRY":
                return self._process_entry(
                    plate, raw_clean, conf, image_path, ts,
                    is_foreign=is_foreign, camera_role=role, country_code=cc,
                )
            return self._process_exit(
                plate, raw_clean, conf, image_path, ts,
                camera_role=role, is_foreign=is_foreign, country_code=cc,
            )

    def _fuse_dual_camera(self, gate: str, role: str, plate: str, raw: str, conf: float, ts: datetime,
                          frame, image_bytes: bytes | None, last: dict[str, Any]) -> dict | None:
        dist = fuzzy_matcher.levenshtein(plate, last["plate"])
        if dist > 2:
            return None
        capture_gate = f"{gate}_REAR" if role == "REAR" else gate
        rear_img = self.save_capture(capture_gate, plate, ts, frame=frame, image_bytes=image_bytes)
        sid = int(last["session_id"])

        if gate == "ENTRY":
            with db.get_engine().begin() as conn:
                sess = conn.execute(select(PS).where(PS.c.id == sid)).first()
                if sess is None or sess.status != "ACTIVE":
                    return None
                if dist == 0:
                    vals: dict[str, Any] = {"dual_verified": True}
                    if role == "REAR":
                        vals["entry_rear_plate"] = plate
                        if rear_img:
                            vals["entry_rear_image_path"] = rear_img
                    else:
                        vals["entry_rear_plate"] = sess.entry_rear_plate or plate
                        if rear_img:
                            vals["entry_image_path"] = rear_img
                    conn.execute(update(PS).where(PS.c.id == sid).values(**vals))
                    last["at"] = time.monotonic()
                    self._mark_seen(gate, plate)
                    payload = {
                        "gate": "ENTRY", "session_id": sid, "plate_number": plate,
                        "plate_display": format_plate(plate), "dual_verified": True,
                        "corrected": False, "camera_role": role, "image_path": rear_img,
                    }
                    self.emit("DUAL_CAMERA_VERIFIED", payload)
                    self.emit("SESSIONS_CHANGED", {})
                    return {"status": "ENTRY_REAR_VERIFIED", **payload}

                # 1 <= dist <= 2: arka kamera güveni/abonelik durumu daha iyi ise otomatik düzelt
                old_plate = sess.plate_number
                auto_correct = self.settings.get("dual_camera_auto_correct", "1") != "0"
                new_sub = self._resolve_subscriber(conn, plate, ts.date())
                old_was_sub = sess.subscriber_id is not None
                other_active = conn.execute(
                    select(PS.c.id).where(and_(PS.c.plate_number == plate, PS.c.status == "ACTIVE", PS.c.id != sid))
                ).first()
                should_correct = (
                    auto_correct
                    and other_active is None
                    and ((new_sub is not None and not old_was_sub) or conf > float(last.get("confidence") or 0))
                )
                if should_correct:
                    assigned_sub_id: int | None = None
                    if new_sub is not None:
                        active_cnt = self._active_subscriber_count(conn, new_sub["id"], exclude_session_id=sid)
                        if active_cnt < new_sub["max_concurrent_vehicles"]:
                            assigned_sub_id = new_sub["id"]
                    vals = {
                        "plate_number": plate,
                        "raw_ocr_text": raw,
                        "confidence": conf,
                        "subscriber_id": assigned_sub_id,
                        "dual_verified": True,
                        "entry_rear_plate": plate if role == "REAR" else (sess.entry_rear_plate or old_plate),
                    }
                    if rear_img:
                        vals["entry_rear_image_path" if role == "REAR" else "entry_image_path"] = rear_img
                    conn.execute(update(PS).where(PS.c.id == sid).values(**vals))
                    conn.execute(
                        insert(db.barrier_logs).values(
                            gate="ENTRY",
                            trigger_source="AUTO_LPR",
                            plate_number=plate,
                            notes=f"[ÇİFT KAMERA DÜZELTME] {old_plate} -> {plate}"[:255],
                            created_at=ts,
                        )
                    )
                    last["plate"] = plate
                    last["confidence"] = conf
                    last["at"] = time.monotonic()
                    self._mark_seen(gate, plate)
                    payload = {
                        "gate": "ENTRY", "session_id": sid, "old_plate": old_plate,
                        "plate_number": plate, "plate_display": format_plate(plate),
                        "dual_verified": True, "corrected": True, "camera_role": role, "image_path": rear_img,
                    }
                    self.emit("DUAL_CAMERA_VERIFIED", payload)
                    self.emit("SESSIONS_CHANGED", {})
                    return {"status": "ENTRY_REAR_CORRECTED", **payload}

                vals = {"entry_rear_plate": plate if role == "REAR" else (sess.entry_rear_plate or plate)}
                if role == "REAR" and rear_img:
                    vals["entry_rear_image_path"] = rear_img
                conn.execute(update(PS).where(PS.c.id == sid).values(**vals))
                last["at"] = time.monotonic()
                payload = {
                    "gate": "ENTRY", "session_id": sid, "plate_number": old_plate,
                    "plate_display": format_plate(old_plate), "rear_plate": plate,
                    "dual_verified": False, "corrected": False, "camera_role": role, "image_path": rear_img,
                }
                self.emit("DUAL_CAMERA_VERIFIED", payload)
                return {"status": "ENTRY_REAR_ATTACHED", **payload}

        # EXIT: aktif ödeme kartı veya otomatik kapanmış çıkış oturumuna arka kanıt / doğrulama ekle
        updated_preview: dict | None = None
        with db.get_engine().begin() as conn:
            sess = conn.execute(select(PS).where(PS.c.id == sid)).first()
            if sess is None:
                return None
            vals: dict[str, Any] = {}
            if role == "REAR":
                vals["exit_rear_plate"] = plate
                if rear_img:
                    vals["exit_rear_image_path"] = rear_img
            else:
                vals["exit_rear_plate"] = sess.exit_rear_plate or plate
                if rear_img:
                    vals["exit_image_path"] = rear_img
            if dist == 0:
                vals["dual_verified"] = True
            conn.execute(update(PS).where(PS.c.id == sid).values(**vals))
            if sess.status == "ACTIVE":
                fresh = self._get_session(conn, sid)
                updated_preview = self._build_preview(conn, fresh, ts, fresh.exit_image_path)

        last["at"] = time.monotonic()
        self._mark_seen(gate, plate)
        payload = {
            "gate": "EXIT", "session_id": sid, "plate_number": sess.plate_number,
            "plate_display": format_plate(sess.plate_number), "rear_plate": plate,
            "dual_verified": dist == 0, "corrected": False, "camera_role": role, "image_path": rear_img,
        }
        if updated_preview is not None:
            self.emit("EXIT_PAYMENT_REQUIRED", updated_preview)
            payload["preview"] = updated_preview
        self.emit("DUAL_CAMERA_VERIFIED", payload)
        return {"status": "EXIT_REAR_VERIFIED" if dist == 0 else "EXIT_REAR_ATTACHED", **payload}

    def _process_entry(self, plate: str, raw: str, conf: float, image_path: str | None, ts: datetime,
                       key_slot: str | None = None, is_foreign: bool = False, camera_role: str = "FRONT",
                       rear_image_path: str | None = None, country_code: str = "TR",
                       allow_unregistered: bool = False, custom_notes: str | None = None,
                       trigger_barrier: bool = True, visit_group_id: int | None = None,
                       visit_unit_label: str | None = None) -> dict:
        quota_exceeded = False
        special = None
        sub_info = None
        cc = (country_code or ("INT" if is_foreign else "TR")).strip().upper()[:6] or "TR"
        with db.get_engine().begin() as conn:
            v_gid = int(visit_group_id) if visit_group_id is not None else None
            v_label = (visit_unit_label or "").strip()[:120] or None
            if v_gid is not None and not v_label:
                grow = conn.execute(
                    select(db.subscriber_groups.c.name).where(db.subscriber_groups.c.id == v_gid)
                ).first()
                if grow is not None:
                    v_label = str(grow.name or "").strip()[:120] or None
            special = self._special_plate(conn, plate)
            if special and special["list_type"] == "BLACKLIST":
                conn.execute(
                    insert(db.barrier_logs).values(
                        gate="ENTRY",
                        trigger_source="AUTO_LPR",
                        plate_number=plate,
                        notes=f"[KARA LİSTE ENGELLENDİ] {special.get('reason') or ''}"[:255],
                        created_at=ts,
                    )
                )
                alert = {
                    "gate": "ENTRY",
                    "plate_number": plate,
                    "plate_display": format_plate(plate),
                    "reason": special.get("reason") or "Kara listedeki araç",
                    "image_path": image_path,
                    "is_foreign_plate": is_foreign,
                    "country_code": cc,
                }
                self.emit("BLACKLIST_ALERT", alert)
                self.record_attention(
                    "BLACKLIST_ALERT",
                    f"Kara Liste Uyarısı: {alert['plate_display']}",
                    alert["reason"],
                    alert,
                )
                self.emit("BARRIER_EVENT", {"gate": "ENTRY", "ok": False, "plate_number": plate, "notes": alert["reason"]})
                return {"status": "ENTRY_BLOCKED_BLACKLIST", **alert}

            existing = self._active_session(conn, plate)
            sub_info = self._resolve_subscriber(conn, plate, ts.date())
            guest_pass = None if sub_info is not None else self._resolve_guest_pass(conn, plate, ts)
            is_vip = special is not None and special["list_type"] == "WHITELIST"
            only_registered = self.settings.get("entry_only_registered_plates", "1") != "0"
            is_authorized = (sub_info is not None) or is_vip or (guest_pass is not None)
            assigned_sub_id: int | None = None
            pool_block_info: dict | None = None
            unregistered_block_info: dict | None = None
            pool_quota_info: dict | None = None
            pool_enabled = edition_manager.is_feature_enabled(self.settings, "feature_pool_quotas", default=True)
            if sub_info is not None:
                if pool_enabled and sub_info.get("group_id") is not None:
                    raw_gmc = sub_info.get("group_max_concurrent")
                    grp_limit = 1 if raw_gmc is None else max(0, int(raw_gmc))
                    active_cnt = self._active_group_count(
                        conn, sub_info["group_id"], exclude_session_id=int(existing.id) if existing is not None else None
                    )
                    if active_cnt < grp_limit:
                        assigned_sub_id = sub_info["id"]
                    else:
                        quota_exceeded = True
                        pool_quota_info = {
                            "group_id": sub_info["group_id"],
                            "group_name": sub_info.get("group_name") or "",
                            "active_count": active_cnt,
                            "max_concurrent": grp_limit,
                            "overflow_policy": sub_info.get("group_overflow_policy") or "HOURLY_TARIFF",
                        }
                        if pool_quota_info["overflow_policy"] == "BLOCK_ENTRY" and existing is None:
                            reason = f"Grup Kotası Dolu ({active_cnt}/{grp_limit})"
                            conn.execute(
                                insert(db.barrier_logs).values(
                                    gate="ENTRY",
                                    trigger_source="AUTO_LPR",
                                    plate_number=plate,
                                    image_path=image_path,
                                    notes=f"[HAVUZ KOTASI ENGELLENDİ] {pool_quota_info['group_name']} ({active_cnt}/{grp_limit})"[:255],
                                    created_at=ts,
                                )
                            )
                            pool_block_info = {
                                "gate": "ENTRY",
                                "plate_number": plate,
                                "plate_display": format_plate(plate),
                                "entry_image_path": image_path,
                                "group_id": sub_info["group_id"],
                                "group_name": pool_quota_info["group_name"],
                                "active_count": active_cnt,
                                "max_concurrent": grp_limit,
                                "owner_name": sub_info["owner_name"],
                                "reason": reason,
                                "is_foreign_plate": is_foreign,
                                "country_code": cc,
                            }
                else:
                    active_cnt = self._active_subscriber_count(
                        conn, sub_info["id"], exclude_session_id=int(existing.id) if existing is not None else None
                    )
                    if active_cnt < sub_info["max_concurrent_vehicles"]:
                        assigned_sub_id = sub_info["id"]
                    else:
                        quota_exceeded = True

            if not allow_unregistered and only_registered and not is_authorized and existing is None:
                reason = "Kayıtsız araç — sadece kayıtlı plakalara giriş izni aktif"
                conn.execute(
                    insert(db.barrier_logs).values(
                        gate="ENTRY",
                        trigger_source="AUTO_LPR",
                        plate_number=plate,
                        image_path=image_path,
                        notes="[KAYITSIZ PLAKA ENGELLENDİ] Kayıtlı sakin/VIP/misafir değil"[:255],
                        created_at=ts,
                    )
                )
                unregistered_block_info = {
                    "gate": "ENTRY",
                    "plate_number": plate,
                    "plate_display": format_plate(plate),
                    "entry_image_path": image_path,
                    "reason": reason,
                    "is_foreign_plate": is_foreign,
                    "country_code": cc,
                }
            elif pool_block_info is not None:
                pass
            elif existing is not None:
                values: dict[str, Any] = {"raw_ocr_text": raw, "confidence": conf}
                if image_path:
                    values["entry_rear_image_path" if camera_role == "REAR" else "entry_image_path"] = image_path
                if rear_image_path:
                    values["entry_rear_image_path"] = rear_image_path
                if camera_role == "REAR":
                    values["entry_rear_plate"] = plate
                if key_slot:
                    values["key_slot"] = key_slot
                if v_gid is not None:
                    values["visit_group_id"] = v_gid
                if v_label:
                    values["visit_unit_label"] = v_label
                if is_foreign and cc != "INT":
                    values["country_code"] = cc
                conn.execute(update(PS).where(PS.c.id == existing.id).values(**values))
                session_id = int(existing.id)
                duplicate = True
            else:
                res = conn.execute(
                    insert(PS).values(
                        plate_number=plate,
                        raw_ocr_text=raw,
                        confidence=conf,
                        entry_time=ts,
                        entry_image_path=image_path,
                        entry_rear_image_path=rear_image_path or (image_path if camera_role == "REAR" else None),
                        entry_rear_plate=plate if camera_role == "REAR" else None,
                        subscriber_id=assigned_sub_id,
                        key_slot=key_slot,
                        visit_group_id=v_gid,
                        visit_unit_label=v_label,
                        is_foreign_plate=is_foreign,
                        country_code=cc,
                        status="ACTIVE",
                    )
                )
                session_id = int(res.inserted_primary_key[0])
                duplicate = False
            session = (
                None
                if (pool_block_info is not None or unregistered_block_info is not None)
                else session_dict(self._get_session(conn, session_id))
            )

        if unregistered_block_info is not None:
            self._pending_unregistered_entry = {
                "plate": plate,
                "raw": raw,
                "conf": conf,
                "image_path": image_path,
                "rear_image_path": rear_image_path,
                "camera_role": camera_role,
                "is_foreign": is_foreign,
                "country_code": cc,
                "at": time.monotonic(),
            }
            self.emit("UNREGISTERED_BLOCKED", unregistered_block_info)
            self.record_attention(
                "UNREGISTERED_BLOCKED",
                f"Kayıtsız Araç Bekliyor: {unregistered_block_info['plate_display']}",
                unregistered_block_info["reason"],
                unregistered_block_info,
            )
            self.emit(
                "BARRIER_EVENT",
                {"gate": "ENTRY", "ok": False, "plate_number": plate, "notes": unregistered_block_info["reason"]},
            )
            return {"status": "ENTRY_BLOCKED_UNREGISTERED", **unregistered_block_info}

        if pool_block_info is not None:
            self.emit("POOL_QUOTA_BLOCKED", pool_block_info)
            self.record_attention(
                "POOL_QUOTA_BLOCKED",
                f"Havuz Kotası Dolu: {pool_block_info['plate_display']}",
                pool_block_info["reason"],
                pool_block_info,
            )
            self.emit(
                "BARRIER_EVENT",
                {"gate": "ENTRY", "ok": False, "plate_number": plate, "notes": pool_block_info["reason"]},
            )
            return {"status": "ENTRY_BLOCKED_POOL_QUOTA", **pool_block_info}

        self._pending_unregistered_entry = None
        left_img, right_img = self._capture_side_snapshots("ENTRY", plate, ts)
        side_upd: dict[str, Any] = {}
        if left_img and not session.get("entry_left_image_path"):
            side_upd["entry_left_image_path"] = left_img
        if right_img and not session.get("entry_right_image_path"):
            side_upd["entry_right_image_path"] = right_img
        if side_upd:
            with db.get_engine().begin() as conn:
                conn.execute(update(PS).where(PS.c.id == session_id).values(**side_upd))
            session.update(side_upd)

        is_sub = assigned_sub_id is not None
        is_pool_sub = is_sub and bool(sub_info and sub_info.get("group_id") is not None)
        is_guest = (not is_sub) and (not is_vip) and (guest_pass is not None)
        paid_tariffs_enabled = edition_manager.is_feature_enabled(
            self.settings, "feature_paid_tariffs", default=False
        )
        warning = None
        if duplicate:
            warning = (
                f"{format_plate(plate)} zaten içeride görünüyor (giriş: {session['entry_time']:%d.%m %H:%M}). "
                "Mükerrer oturum açılmadı, mevcut oturum güncellendi."
            )
        elif quota_exceeded and pool_quota_info is not None:
            warning = (
                f"Grup Kotası Dolu ({pool_quota_info['group_name']}: "
                f"{pool_quota_info['active_count']}/{pool_quota_info['max_concurrent']}) — "
                + (
                    "Saatlik Tarife Uygulanıyor."
                    if paid_tariffs_enabled
                    else "Kota aşımıyla giriş yapıldı."
                )
            )
        elif quota_exceeded and sub_info is not None:
            warning = (
                f"Sakin kotası dolu ({sub_info['owner_name']}: max {sub_info['max_concurrent_vehicles']} araç)."
                if not paid_tariffs_enabled
                else f"Abone kotası dolu ({sub_info['owner_name']}: max {sub_info['max_concurrent_vehicles']} araç). "
                     "Bu giriş misafir tarifesinden ücretlendirilecektir."
            )

        source = (
            "AUTO_SUBSCRIBER"
            if (is_sub or is_vip)
            else ("MANUAL_OVERRIDE" if allow_unregistered else "AUTO_LPR")
        )
        custom_note = (custom_notes or "").strip()[:255]
        if duplicate:
            notes = "Mükerrer giriş - mevcut oturum güncellendi"
        elif custom_note:
            notes = custom_note
        elif is_vip:
            notes = f"[VIP] {special.get('reason') or 'VIP geçiş'}"
        elif quota_exceeded and pool_quota_info is not None:
            notes = (
                f"Kota Dolu ({pool_quota_info['group_name']}) - Saatlik Tarife Uygulanıyor"
                if paid_tariffs_enabled
                else f"Kota Dolu ({pool_quota_info['group_name']}) - Kota aşımı girişi"
            )
        elif quota_exceeded:
            notes = (
                "Sakin kotası dolu - ek araç girişi"
                if not paid_tariffs_enabled
                else "Abone kotası dolu - misafir girişi"
            )
        elif is_pool_sub and sub_info:
            notes = f"Havuz abone girişi ({sub_info.get('group_name') or sub_info['plate_type']})"
        elif is_sub and sub_info:
            notes = f"Abone girişi ({sub_info['plate_type']})"
        elif is_guest and guest_pass:
            notes = f"Misafir girişi ({guest_pass.get('host_name') or 'Misafir'})"
        else:
            notes = "Yabancı/Özel plaka" if is_foreign else None
        if v_label and v_label.lower() not in (notes or "").lower():
            notes = f"Birim: {v_label} • {notes}"[:255] if notes else f"Birim: {v_label}"[:255]

        if trigger_barrier:
            barrier = self.open_barrier(
                "ENTRY",
                source,
                plate,
                notes,
                image_path=session.get("entry_image_path"),
                rear_image_path=session.get("entry_rear_image_path"),
            )
        else:
            with db.get_engine().begin() as conn:
                conn.execute(
                    insert(db.barrier_logs).values(
                        gate="ENTRY",
                        trigger_source=source,
                        plate_number=plate,
                        image_path=session.get("entry_image_path"),
                        rear_image_path=session.get("entry_rear_image_path"),
                        notes=(notes or "")[:255] or None,
                        created_at=ts,
                    )
                )
            barrier = {
                "gate": "ENTRY",
                "trigger_source": source,
                "plate_number": plate,
                "ok": True,
                "sensor_detected": True,
            }
            self.emit("BARRIER_EVENT", barrier)
        self._recent_gate_events["ENTRY"] = {
            "session_id": session_id, "plate": plate, "confidence": conf,
            "role": camera_role, "at": time.monotonic(),
        }
        data = {
            "gate": "ENTRY", "plate_number": plate, "plate_display": format_plate(plate), "raw_text": raw,
            "confidence": conf, "session": session, "duplicate": duplicate, "warning": warning,
            "is_subscriber": is_sub, "is_pool_subscriber": is_pool_sub,
            "subscriber_name": sub_info["owner_name"] if (is_sub and sub_info) else None,
            "subscriber_is_indefinite": bool(sub_info.get("is_indefinite")) if (is_sub and sub_info) else False,
            "subscriber_end_date": sub_info.get("end_date") if (is_sub and sub_info) else None,
            "subscriber_days_left": sub_info.get("days_left") if (is_sub and sub_info) else None,
            "pool_group_name": sub_info.get("group_name") if (is_sub and sub_info) else None,
            "is_vip": is_vip, "is_guest": guest_pass is not None, "quota_exceeded": quota_exceeded,
            "is_foreign_plate": is_foreign, "country_code": session.get("country_code", cc),
            "visit_group_id": session.get("visit_group_id"),
            "visit_unit_label": session.get("visit_unit_label"),
            "image_path": image_path, "camera_role": camera_role, "barrier": barrier,
        }
        self.emit("ENTRY_EVENT", data)
        self.emit("SESSIONS_CHANGED", {})
        return {"status": "ENTRY_DUPLICATE" if duplicate else "ENTRY_OPENED", **data}

    def _process_exit(self, plate: str, raw: str, conf: float, image_path: str | None, ts: datetime,
                      camera_role: str = "FRONT", is_foreign: bool = False, country_code: str = "TR") -> dict:
        cc = (country_code or ("INT" if is_foreign else "TR")).strip().upper()[:6] or "TR"
        base = {"gate": "EXIT", "plate_number": plate, "plate_display": format_plate(plate), "raw_text": raw,
                "confidence": conf, "image_path": image_path, "exit_image_path": image_path,
                "exit_time": ts, "camera_role": camera_role, "is_foreign_plate": is_foreign, "country_code": cc}
        preview = None
        is_sub = False
        sub_info = None
        candidates: list[dict] = []
        with db.get_engine().begin() as conn:
            session = self._active_session(conn, plate)
            if session is not None:
                upd: dict[str, Any] = {}
                if camera_role == "REAR":
                    upd["exit_rear_plate"] = plate
                    if image_path:
                        upd["exit_rear_image_path"] = image_path
                    if not session.exit_image_path and image_path:
                        upd["exit_image_path"] = image_path
                if getattr(session, "is_foreign_plate", False) and (getattr(session, "country_code", "TR") in ("TR", "INT", None)) and cc not in ("TR", "INT"):
                    upd["country_code"] = cc
                if upd:
                    conn.execute(update(PS).where(PS.c.id == session.id).values(**upd))
                    session = self._get_session(conn, int(session.id))
                preview = self._build_preview(conn, session, ts, image_path or session.exit_image_path)
                preview.update(raw_text=raw, confidence=conf, image_path=image_path, camera_role=camera_role)
            else:
                sub_info = self._resolve_subscriber(conn, plate, ts.date())
                is_sub = sub_info is not None
                if not is_sub:
                    candidates = self._fuzzy_candidates(conn, plate, ts, image_path)

        self._recent_gate_events["EXIT"] = {
            "session_id": preview["session_id"] if preview is not None else None,
            "plate": plate, "confidence": conf, "role": camera_role, "at": time.monotonic(),
        }

        if preview is not None:
            if preview["suggested_method"] in ("SUBSCRIBER", "FREE_GRACE", "PREPAID", "GUEST_PASS"):
                return self._complete_auto(preview)
            self.emit("EXIT_PAYMENT_REQUIRED", preview)
            if (self.settings.get("kiosk_mode", "EXIT_LANE") or "EXIT_LANE").strip().upper() == "EXIT_LANE":
                self.emit("KIOSK_AUTO_DETECT", preview)
            return {"status": "EXIT_PAYMENT_REQUIRED", **preview}

        if is_sub and sub_info is not None:
            barrier = self.open_barrier("EXIT", "AUTO_SUBSCRIBER", plate, "Aktif oturum yok - abone çıkışı")
            data = {
                **base,
                "auto_opened": True,
                "payment_method": "SUBSCRIBER",
                "is_subscriber": True,
                "subscriber_name": sub_info.get("owner_name"),
                "subscriber_is_indefinite": bool(sub_info.get("is_indefinite")),
                "subscriber_end_date": sub_info.get("end_date"),
                "subscriber_days_left": sub_info.get("days_left"),
                "pool_group_name": sub_info.get("group_name"),
                "fee": 0.0,
                "barrier": barrier,
                "session": None,
                "warning": "Abone aracı için açık giriş kaydı bulunamadı.",
            }
            self.emit("EXIT_EVENT", data)
            return {"status": "EXIT_OPENED", **data}

        if candidates:
            data = {**base, "candidates": candidates}
            self.emit("EXIT_FUZZY_MATCH", data)
            return {"status": "EXIT_FUZZY_MATCH", **data}
        self.emit("EXIT_NO_MATCH", base)
        self.record_attention(
            "EXIT_NO_MATCH",
            f"Çıkışta Eşleşmeyen Plaka: {base.get('plate_display') or plate}",
            "İçeride açık giriş kaydı bulunamadı.",
            base,
        )
        return {"status": "EXIT_NO_MATCH", **base}

    def _fuzzy_candidates(self, conn, plate: str, ts: datetime, image_path: str | None) -> list[dict]:
        max_dist = max(0, self.settings.get_int("fuzzy_match_max_distance", 1))
        if max_dist == 0:
            return []
        rows = conn.execute(select(PS).where(PS.c.status == "ACTIVE")).all()
        by_plate = {}
        for r in rows:
            by_plate.setdefault(r.plate_number, r)
        matches = fuzzy_matcher.find_candidates(plate, list(by_plate), max_dist, limit=3)
        tariffs = tariff_engine.load_tariffs()
        profiles = tariff_engine.load_tariff_profiles(conn)
        out = []
        for cand_plate, dist in matches:
            pv = self._build_preview(conn, by_plate[cand_plate], ts, image_path, tariffs, profiles=profiles)
            pv["distance"] = dist
            out.append(pv)
        return out

    def _complete_auto(self, preview: dict) -> dict:
        method = preview["suggested_method"]
        if method == "PREPAID":
            return self._complete_prepaid_exit(preview)
        result = self.checkout(
            preview["session_id"], method,
            exit_time=preview["exit_time"], exit_image_path=preview["exit_image_path"],
            trigger_source="AUTO_SUBSCRIBER" if method == "SUBSCRIBER" else "AUTO_GRACE",
            auto=True,
        )
        return {"status": "EXIT_OPENED", **result}

    def _complete_prepaid_exit(self, preview: dict) -> dict:
        session_id = int(preview["session_id"])
        ts = parse_dt(preview.get("exit_time")) or now_local()
        exit_image_path = preview.get("exit_image_path")
        with self._lock:
            with db.get_engine().begin() as conn:
                row = self._get_session(conn, session_id)
                if row.status != "ACTIVE":
                    raise ServiceError("Oturum zaten kapatılmış.", 409)
                if row.paid_at is None:
                    raise ServiceError("Oturum ön ödemeli değil.", 400)
                if ts > now_local() + timedelta(minutes=1):
                    ts = now_local()
                if ts < row.entry_time:
                    ts = row.entry_time
                values: dict[str, Any] = {
                    "exit_time": ts,
                    "duration_minutes": preview["duration_minutes"],
                    "day_minutes": preview.get("day_minutes", 0),
                    "night_minutes": preview.get("night_minutes", 0),
                    "day_fee": Decimal(str(preview.get("day_fee") or 0)),
                    "night_fee": Decimal(str(preview.get("night_fee") or 0)),
                    "status": "COMPLETED",
                }
                if exit_image_path:
                    values["exit_image_path"] = exit_image_path
                conn.execute(update(PS).where(PS.c.id == session_id).values(**values))
                for ord_item in preview.get("service_orders", []):
                    if ord_item.get("work_status") == "READY":
                        conn.execute(
                            update(db.service_orders)
                            .where(db.service_orders.c.id == ord_item["id"])
                            .values(work_status="DELIVERED")
                        )
                session = session_dict(self._get_session(conn, session_id))
            plate = session["plate_number"]
            left_img, right_img = self._capture_side_snapshots("EXIT", plate, ts)
            side_upd: dict[str, Any] = {}
            if left_img:
                side_upd["exit_left_image_path"] = left_img
            if right_img:
                side_upd["exit_right_image_path"] = right_img
            if side_upd:
                with db.get_engine().begin() as conn:
                    conn.execute(update(PS).where(PS.c.id == session_id).values(**side_upd))
                session.update(side_upd)
            orig_method = session.get("payment_method") or "CASH"
            orig_paid = float(session.get("paid_amount") or 0.0)
            method_label = {"CASH": "Nakit", "POS": "POS", "MANUAL_EXEMPT": "Operatör Muaf"}.get(orig_method, orig_method)
            src_label = {
                "WEB_CASHIER": "Web Kasa",
                "DESKTOP_CASHIER": "Masaüstü Kasa",
                "KIOSK": "Self-Servis Kiosk",
            }.get(session.get("prepay_source") or session.get("payment_source") or "", "İçeriden ön ödemeli")
            lbl = session.get("collector_label")
            lbl_suffix = f" • {lbl}" if lbl else ""
            note = f"{src_label} ön ödemeli otomatik çıkış ({method_label} - {orig_paid:.2f} TL{lbl_suffix})"
            dispatch_receipt_print_async(session_id, force=False, printer_settings=self.settings)
            barrier = self.open_barrier(
                "EXIT",
                "OPERATOR_PAID",
                plate,
                note,
                image_path=session.get("exit_image_path"),
                rear_image_path=session.get("exit_rear_image_path"),
            )
            self._mark_seen("EXIT", plate)
        data = {
            "gate": "EXIT",
            "plate_number": plate,
            "plate_display": format_plate(plate),
            "session": session,
            "is_foreign_plate": bool(session.get("is_foreign_plate")),
            "country_code": session.get("country_code", "TR"),
            "payment_method": orig_method,
            "payment_source": session.get("payment_source"),
            "collector_label": session.get("collector_label"),
            "fee": 0.0,
            "paid_amount": orig_paid,
            "auto_opened": True,
            "prepaid": True,
            "duration_text": preview["duration_text"],
            "barrier": barrier,
            "image_path": exit_image_path,
            "exit_image_path": exit_image_path,
        }
        self.emit("EXIT_EVENT", data)
        self.emit("SESSIONS_CHANGED", {})
        return {"status": "EXIT_OPENED", **data}

    # ------------------------------------------------------------ operator actions
    def preview_session(self, session_id: int, exit_image_path: str | None = None) -> dict:
        with db.get_engine().connect() as conn:
            row = self._get_session(conn, session_id)
            if row.status != "ACTIVE":
                raise ServiceError("Bu oturum aktif değil.")
            return self._build_preview(conn, row, now_local(), exit_image_path)

    def exit_lookup(self, plate_text: str, exit_image_path: str | None = None) -> dict:
        plate = normalize_plate(plate_text) or "".join(ch for ch in (plate_text or "").upper() if ch.isalnum())
        if not plate:
            raise ServiceError("Plaka girilmedi.")
        ts = now_local()
        with db.get_engine().connect() as conn:
            row = self._active_session(conn, plate)
            if row is not None:
                return {"match": "EXACT", "plate_number": plate, "preview": self._build_preview(conn, row, ts, exit_image_path)}
            is_sub = self._active_subscriber(conn, plate, ts.date()) is not None
            max_dist = max(1, self.settings.get_int("fuzzy_match_max_distance", 1))
            rows = conn.execute(select(PS).where(PS.c.status == "ACTIVE")).all()
            by_plate = {}
            for r in rows:
                by_plate.setdefault(r.plate_number, r)
            # Operatör aramasında hem Levenshtein hem de kısmi eşleşme önerilir
            matches = fuzzy_matcher.find_candidates(plate, list(by_plate), max_dist, limit=3)
            names = {m[0] for m in matches}
            for p in by_plate:
                if len(matches) >= 3:
                    break
                if plate in p and p not in names:
                    matches.append((p, fuzzy_matcher.levenshtein(plate, p)))
            tariffs = tariff_engine.load_tariffs()
            profiles = tariff_engine.load_tariff_profiles(conn)
            candidates = []
            for cand_plate, dist in matches:
                pv = self._build_preview(conn, by_plate[cand_plate], ts, exit_image_path, tariffs, profiles=profiles)
                pv["distance"] = dist
                candidates.append(pv)
        return {
            "match": "FUZZY" if candidates else "NONE",
            "plate_number": plate,
            "is_subscriber": is_sub,
            "candidates": candidates,
        }

    @staticmethod
    def _ensure_not_kiosk_locked(row, ts: datetime, *, bypass: bool = False) -> None:
        if bypass:
            return
        lock_exp = getattr(row, "lock_expires_at", None)
        if (
            (getattr(row, "payment_status", "UNPAID") or "UNPAID").upper() == "PAYMENT_PENDING"
            and lock_exp is not None
            and lock_exp > ts
        ):
            k_id = getattr(row, "locked_by_kiosk", None) or "Kiosk"
            raise ServiceError(f"Bu araç şu anda {k_id} terminalinde kart ödemesi bekliyor.", 409)

    def prepay(
        self,
        session_id: int,
        method: str,
        paid_amount: float | None = None,
        plate_number: str | None = None,
        notes: str | None = None,
        payment_source: str | None = None,
        collector_label: str | None = None,
        *,
        bypass_kiosk_lock: bool = False,
        pos_tx_id: str | None = None,
        tax_id: str | None = None,
    ) -> dict:
        """İçeride ön ödeme alır; oturumu ACTIVE bırakıp paid_at ve exit_deadline yazar, bariyeri açmaz."""
        method = (method or "").upper()
        if method not in ("CASH", "POS", "MANUAL_EXEMPT"):
            raise ServiceError("İçeride tahsilat yalnızca CASH, POS veya MANUAL_EXEMPT olabilir.")
        eff_source = normalize_payment_source(payment_source, "DESKTOP_CASHIER") or "DESKTOP_CASHIER"
        clean_label = (collector_label or "").strip()[:60] or None
        with self._lock:
            ts = now_local()
            with db.get_engine().begin() as conn:
                row = self._get_session(conn, session_id)
                if row.status != "ACTIVE":
                    raise ServiceError("Oturum zaten kapatılmış.", 409)
                self._ensure_not_kiosk_locked(row, ts, bypass=bypass_kiosk_lock)
                plate = row.plate_number
                if plate_number:
                    corrected = self._normalize_session_plate(plate_number, bool(getattr(row, "is_foreign_plate", False)))
                    if corrected != row.plate_number:
                        plate = corrected
                preview = self._build_preview(conn, {**dict(row._mapping), "plate_number": plate}, ts, None)
                due_now = Decimal(str(preview["fee"]))
                if row.paid_at is not None and due_now == 0:
                    raise ServiceError("Bu araç için ödeme zaten alınmış; çıkış bariyeri otomatik açılacaktır.", 409)
                if row.paid_at is None:
                    if preview["is_subscriber"] and due_now == 0:
                        raise ServiceError("Bu araç aktif abonedir; ödeme gerekmeden otomatik çıkış yapabilir.", 400)
                    if preview["in_grace"] and due_now == 0:
                        raise ServiceError("Araç ücretsiz cayma süresi içindedir; ödeme gerekmeden otomatik çıkış yapabilir.", 400)

                already_paid = Decimal(str(row.paid_amount or 0)) if row.paid_at is not None else Decimal("0.00")
                already_srv = Decimal(str(row.service_fee or 0)) if row.paid_at is not None else Decimal("0.00")
                if method == "MANUAL_EXEMPT":
                    inc_paid = Decimal("0.00")
                else:
                    inc_paid = Decimal(str(paid_amount)) if paid_amount is not None else due_now

                total_paid = already_paid + inc_paid
                total_srv = already_srv + Decimal(str(preview["service_fee"]))
                total_calc = Decimal(str(preview["parking_fee"])) + total_srv

                open_shift = conn.execute(
                    select(db.shifts.c.id).where(db.shifts.c.status == "OPEN").order_by(db.shifts.c.id.desc())
                ).first()
                prev_prepay_amt = Decimal(str(getattr(row, "prepay_amount", 0) or 0))
                prev_prepay_src = normalize_payment_source(getattr(row, "prepay_source", None))
                prev_prepay_method = getattr(row, "prepay_method", None)
                prepay_grace = self._prepay_grace()
                exit_deadline = ts + timedelta(minutes=prepay_grace)
                values: dict[str, Any] = {
                    "plate_number": plate,
                    "duration_minutes": preview["duration_minutes"],
                    "day_minutes": preview.get("day_minutes", 0),
                    "night_minutes": preview.get("night_minutes", 0),
                    "day_fee": Decimal(str(preview.get("day_fee") or 0)),
                    "night_fee": Decimal(str(preview.get("night_fee") or 0)),
                    "calculated_fee": total_calc,
                    "service_fee": total_srv,
                    "paid_amount": total_paid,
                    "payment_method": method,
                    "payment_source": eff_source,
                    "payment_status": "PAID",
                    "locked_by_kiosk": None,
                    "lock_expires_at": None,
                    "paid_at": ts,
                    "exit_deadline": exit_deadline,
                    "status": "ACTIVE",
                }
                if pos_tx_id:
                    values["pos_tx_id"] = str(pos_tx_id).strip()[:64]
                if tax_id is not None and str(tax_id).strip():
                    values["tax_id"] = str(tax_id).strip()[:11]
                if prev_prepay_amt > 0 and prev_prepay_src and (
                    prev_prepay_src != eff_source or (prev_prepay_method or method) != method
                ):
                    pass
                else:
                    values["prepay_amount"] = total_paid
                    values["prepay_method"] = method
                    values["prepay_source"] = eff_source
                if clean_label is not None:
                    values["collector_label"] = clean_label
                if open_shift is not None:
                    values["shift_id"] = int(open_shift.id)
                conn.execute(update(PS).where(PS.c.id == session_id).values(**values))
                for ord_item in preview.get("service_orders", []):
                    so_vals: dict[str, Any] = {}
                    if ord_item.get("session_id") is None:
                        so_vals["session_id"] = session_id
                    if ord_item["payment_status"] == "UNPAID_AT_EXIT":
                        so_vals["payment_status"] = "WAIVED" if method == "MANUAL_EXEMPT" else "PAID_AT_EXIT"
                    if so_vals:
                        conn.execute(
                            update(db.service_orders).where(db.service_orders.c.id == ord_item["id"]).values(**so_vals)
                        )
                session = session_dict(self._get_session(conn, session_id))
            prepay_grace = self._prepay_grace()
            exit_deadline = ts + timedelta(minutes=prepay_grace)
        data = {
            "session_id": session_id,
            "session": session,
            "plate_number": plate,
            "plate_display": format_plate(plate),
            "is_foreign_plate": bool(session.get("is_foreign_plate")),
            "country_code": session.get("country_code", "TR"),
            "paid_amount": float(total_paid),
            "incremental_paid": float(inc_paid),
            "payment_method": method,
            "payment_source": eff_source,
            "collector_label": session.get("collector_label"),
            "paid_at": ts,
            "exit_deadline": exit_deadline,
            "exit_grace_minutes": prepay_grace,
            "duration_text": preview["duration_text"],
            "notes": notes,
        }
        self.emit("PREPAY_EVENT", data)
        self.emit("SESSIONS_CHANGED", {})
        return data

    def checkout(self, session_id: int, method: str, exit_time: datetime | str | None = None,
                 exit_image_path: str | None = None, paid_amount: float | None = None,
                 plate_number: str | None = None, notes: str | None = None,
                 trigger_source: str | None = None, auto: bool = False,
                 print_receipt: bool = False, payment_source: str | None = None,
                 collector_label: str | None = None,
                 bypass_kiosk_lock: bool = False, pos_tx_id: str | None = None,
                 tax_id: str | None = None) -> dict:
        method = (method or "").upper()
        if method not in db.PAYMENT_METHODS:
            raise ServiceError(f"Geçersiz ödeme yöntemi: {method}")
        eff_source = normalize_payment_source(payment_source, "EXIT_DESK") or "EXIT_DESK"
        clean_label = (collector_label or "").strip()[:60] or None
        with self._lock:
            ts = parse_dt(exit_time) or now_local()
            with db.get_engine().begin() as conn:
                row = self._get_session(conn, session_id)
                if row.status != "ACTIVE":
                    raise ServiceError("Oturum zaten kapatılmış.", 409)
                self._ensure_not_kiosk_locked(row, now_local(), bypass=bypass_kiosk_lock or auto)
                if ts > now_local() + timedelta(minutes=1):
                    ts = now_local()
                if ts < row.entry_time:
                    ts = row.entry_time
                plate = row.plate_number
                if plate_number:
                    plate = self._normalize_session_plate(plate_number, bool(getattr(row, "is_foreign_plate", False)))
                preview = self._build_preview(conn, {**dict(row._mapping), "plate_number": plate}, ts, exit_image_path)
                fee = Decimal(str(preview["fee"]))
                service_fee_dec = Decimal(str(preview["service_fee"]))
                if method == "SUBSCRIBER" and not preview["is_subscriber"]:
                    raise ServiceError("Bu plaka için aktif abonelik bulunamadı.")
                if method == "SUBSCRIBER" and service_fee_dec > 0:
                    raise ServiceError("Ödenmemiş hizmet ücreti bulunuyor; Nakit veya POS ile tahsil edilmelidir.")
                if method == "FREE_GRACE" and not (preview["in_grace"] or fee == 0):
                    raise ServiceError("Cayma süresi aşılmış; ücretsiz cayma geçişi yapılamaz.")
                if method == "GUEST_PASS":
                    if preview.get("guest_pass") is None:
                        raise ServiceError("Bu plaka için aktif misafir geçişi bulunamadı.")
                    if fee > 0:
                        raise ServiceError("İndirim sonrası kalan bakiye Nakit veya POS ile tahsil edilmelidir.")

                was_prepaid = row.paid_at is not None
                already_paid = Decimal(str(row.paid_amount or 0)) if was_prepaid else Decimal("0.00")
                already_srv = Decimal(str(row.service_fee or 0)) if was_prepaid else Decimal("0.00")

                overtime_collected = False
                if was_prepaid:
                    if fee == 0 and (paid_amount is None or Decimal(str(paid_amount)) == 0):
                        paid = already_paid
                        eff_method = row.payment_method or method
                        total_srv = already_srv
                        total_calc = Decimal(str(row.calculated_fee or preview["total_fee"]))
                        source = trigger_source or "OPERATOR_PAID"
                    else:
                        overtime_collected = True
                        if method in ("CASH", "POS"):
                            inc = Decimal(str(paid_amount)) if paid_amount is not None else fee
                            source = trigger_source or "OPERATOR_PAID"
                        elif method == "MANUAL_EXEMPT":
                            inc = Decimal("0.00")
                            source = trigger_source or "MANUAL_OVERRIDE"
                        else:
                            inc = Decimal("0.00")
                            source = trigger_source or "OPERATOR_PAID"
                        paid = already_paid + inc
                        eff_method = method
                        total_srv = already_srv + service_fee_dec
                        total_calc = Decimal(str(preview["parking_fee"])) + total_srv
                else:
                    if method in ("CASH", "POS"):
                        paid = Decimal(str(paid_amount)) if paid_amount is not None else fee
                        source = trigger_source or "OPERATOR_PAID"
                    elif method == "MANUAL_EXEMPT":
                        paid = Decimal("0.00")
                        source = trigger_source or "MANUAL_OVERRIDE"
                    else:
                        paid = Decimal("0.00")
                        source = trigger_source or ("AUTO_SUBSCRIBER" if method == "SUBSCRIBER" else "AUTO_GRACE")
                    eff_method = method
                    total_srv = service_fee_dec
                    total_calc = fee

                open_shift = conn.execute(
                    select(db.shifts.c.id).where(db.shifts.c.status == "OPEN").order_by(db.shifts.c.id.desc())
                ).first()
                values: dict[str, Any] = {
                    "plate_number": plate,
                    "exit_time": ts,
                    "duration_minutes": preview["duration_minutes"],
                    "day_minutes": preview.get("day_minutes", 0),
                    "night_minutes": preview.get("night_minutes", 0),
                    "day_fee": Decimal(str(preview.get("day_fee") or 0)),
                    "night_fee": Decimal(str(preview.get("night_fee") or 0)),
                    "calculated_fee": total_calc,
                    "service_fee": total_srv,
                    "paid_amount": paid,
                    "payment_method": eff_method,
                    "payment_status": "PAID",
                    "locked_by_kiosk": None,
                    "lock_expires_at": None,
                    "status": "COMPLETED",
                }
                if pos_tx_id:
                    values["pos_tx_id"] = str(pos_tx_id).strip()[:64]
                if tax_id is not None and str(tax_id).strip():
                    values["tax_id"] = str(tax_id).strip()[:11]
                if was_prepaid and overtime_collected:
                    values["paid_at"] = ts
                    values["payment_source"] = eff_source
                    if Decimal(str(getattr(row, "prepay_amount", 0) or 0)) <= 0 and already_paid > 0:
                        values["prepay_amount"] = already_paid
                        values["prepay_method"] = row.payment_method
                        values["prepay_source"] = normalize_payment_source(
                            getattr(row, "prepay_source", None),
                            normalize_payment_source(getattr(row, "payment_source", None), "DESKTOP_CASHIER"),
                        )
                    if clean_label is not None:
                        values["collector_label"] = clean_label
                elif was_prepaid:
                    existing_src = (
                        normalize_payment_source(getattr(row, "payment_source", None))
                        or normalize_payment_source(getattr(row, "prepay_source", None))
                        or "DESKTOP_CASHIER"
                    )
                    values["payment_source"] = existing_src
                elif method in ("CASH", "POS", "MANUAL_EXEMPT"):
                    values["payment_source"] = eff_source
                    if clean_label is not None:
                        values["collector_label"] = clean_label
                if open_shift is not None:
                    values["shift_id"] = int(open_shift.id)
                if exit_image_path:
                    values["exit_image_path"] = exit_image_path
                conn.execute(update(PS).where(PS.c.id == session_id).values(**values))
                for ord_item in preview.get("service_orders", []):
                    so_vals: dict[str, Any] = {}
                    if ord_item.get("session_id") is None:
                        so_vals["session_id"] = session_id
                    if ord_item["payment_status"] == "UNPAID_AT_EXIT":
                        so_vals["payment_status"] = "WAIVED" if eff_method == "MANUAL_EXEMPT" else "PAID_AT_EXIT"
                    if ord_item["work_status"] == "READY":
                        so_vals["work_status"] = "DELIVERED"
                    if so_vals:
                        conn.execute(
                            update(db.service_orders).where(db.service_orders.c.id == ord_item["id"]).values(**so_vals)
                        )
                gp_info = preview.get("guest_pass")
                if gp_info is not None:
                    conn.execute(
                        update(db.guest_passes)
                        .where(db.guest_passes.c.id == gp_info["id"])
                        .values(is_used=True)
                    )
                session = session_dict(self._get_session(conn, session_id))
            left_img, right_img = self._capture_side_snapshots("EXIT", plate, ts)
            side_upd: dict[str, Any] = {}
            if left_img and not session.get("exit_left_image_path"):
                side_upd["exit_left_image_path"] = left_img
            if right_img and not session.get("exit_right_image_path"):
                side_upd["exit_right_image_path"] = right_img
            if side_upd:
                with db.get_engine().begin() as conn:
                    conn.execute(update(PS).where(PS.c.id == session_id).values(**side_upd))
                session.update(side_upd)
            paid_tariffs_enabled = edition_manager.is_feature_enabled(
                self.settings, "feature_paid_tariffs", default=False
            )
            if not paid_tariffs_enabled:
                note = {
                    "FREE_GRACE": "Otomatik çıkış",
                    "SUBSCRIBER": "Sakin çıkışı",
                    "GUEST_PASS": "Misafir çıkışı",
                    "MANUAL_EXEMPT": "Operatör çıkışı",
                }.get(eff_method, "Otomatik çıkış")
            else:
                method_label = {"CASH": "Nakit", "POS": "POS", "MANUAL_EXEMPT": "Ücretsiz geçiş (operatör)",
                                "FREE_GRACE": "Cayma süresi", "SUBSCRIBER": "Abone",
                                "GUEST_PASS": "Misafir geçişi"}.get(eff_method, eff_method)
                if was_prepaid and fee > 0:
                    note = f"Ek süre farkı ({method_label} + {float(fee):.2f} TL, toplam: {float(paid):.2f} TL)"
                elif was_prepaid:
                    pre_src = session.get("prepay_source") or session.get("payment_source") or ""
                    pre_lbl = {
                        "WEB_CASHIER": "Web Kasa",
                        "DESKTOP_CASHIER": "Masaüstü Kasa",
                        "KIOSK": "Self-Servis Kiosk",
                    }.get(pre_src, "İçeriden")
                    c_lbl = session.get("collector_label")
                    c_sfx = f" • {c_lbl}" if c_lbl else ""
                    note = f"{pre_lbl} ön ödemeli çıkış ({method_label} - {float(paid):.2f} TL{c_sfx})"
                else:
                    note = f"{method_label} - {float(paid):.2f} TL"
            if notes:
                note += f" - {notes}"
            if plate != row.plate_number:
                note += f" (plaka düzeltildi: {row.plate_number} -> {plate})"
            # Bariyer röle darbesi ve anlık kamera kaydından hemen önce/eşzamanlı fişi gönder
            dispatch_receipt_print_async(session_id, force=print_receipt, printer_settings=self.settings)
            barrier = self.open_barrier(
                "EXIT",
                source,
                plate,
                note,
                image_path=session.get("exit_image_path"),
                rear_image_path=session.get("exit_rear_image_path"),
            )
            self._mark_seen("EXIT", plate)
        data = {
            "gate": "EXIT", "plate_number": plate, "plate_display": format_plate(plate), "session": session,
            "is_foreign_plate": bool(session.get("is_foreign_plate")),
            "country_code": session.get("country_code", "TR"),
            "is_subscriber": bool(preview.get("is_subscriber")),
            "subscriber_name": preview.get("subscriber_name"),
            "subscriber_is_indefinite": bool(preview.get("subscriber_is_indefinite")),
            "subscriber_end_date": preview.get("subscriber_end_date"),
            "subscriber_days_left": preview.get("subscriber_days_left"),
            "pool_group_name": preview.get("pool_group_name"),
            "payment_method": eff_method, "fee": float(fee), "paid_amount": float(paid), "auto_opened": auto,
            "duration_text": preview["duration_text"], "barrier": barrier,
            "image_path": exit_image_path, "exit_image_path": exit_image_path,
        }
        self.emit("EXIT_EVENT", data)
        self.emit("SESSIONS_CHANGED", {})
        return data

    def admit_pending_unregistered_entry(
        self,
        notes: str | None = None,
        trigger_barrier: bool = True,
        max_age_seconds: float = 120.0,
        visit_group_id: int | None = None,
        visit_unit_label: str | None = None,
    ) -> dict | None:
        """Son engellenen kayıtsız giriş plakasını bariyer açıldığında içerideki araçlara ekler."""
        with self._lock:
            pending = self._pending_unregistered_entry
            if pending is None:
                return None
            if (time.monotonic() - float(pending["at"])) > max_age_seconds:
                self._pending_unregistered_entry = None
                return None
            self._pending_unregistered_entry = None
            return self._process_entry(
                pending["plate"],
                pending["raw"],
                float(pending["conf"]),
                pending["image_path"],
                now_local(),
                is_foreign=bool(pending["is_foreign"]),
                camera_role=pending["camera_role"],
                rear_image_path=pending["rear_image_path"],
                country_code=pending["country_code"],
                allow_unregistered=True,
                custom_notes=notes or "Bariyer açıldı - kayıtsız araç kaydedildi",
                trigger_barrier=trigger_barrier,
                visit_group_id=visit_group_id,
                visit_unit_label=visit_unit_label,
            )

    def manual_open(
        self,
        gate: str,
        plate: str | None,
        notes: str | None,
        visit_group_id: int | None = None,
        visit_unit_label: str | None = None,
    ) -> dict:
        gate_u = gate.upper()
        text = notes or "Operatör manuel açma"
        if gate_u == "ENTRY":
            raw_plate = (plate or "").strip()
            if raw_plate:
                if normalize_plate(raw_plate) is not None:
                    return self.manual_entry(
                        raw_plate,
                        allow_foreign=False,
                        notes=text,
                        visit_group_id=visit_group_id,
                        visit_unit_label=visit_unit_label,
                    )
                cleaned = re.sub(r"[^A-Z0-9]", "", raw_plate.upper())
                if 3 <= len(cleaned) <= 16:
                    return self.manual_entry(
                        raw_plate,
                        allow_foreign=True,
                        notes=text,
                        visit_group_id=visit_group_id,
                        visit_unit_label=visit_unit_label,
                    )
            else:
                admitted = self.admit_pending_unregistered_entry(
                    notes=text,
                    trigger_barrier=True,
                    visit_group_id=visit_group_id,
                    visit_unit_label=visit_unit_label,
                )
                if admitted is not None:
                    return admitted
        v_label = (visit_unit_label or "").strip()[:120]
        if v_label and v_label.lower() not in text.lower():
            text = f"Birim: {v_label} • {text}"[:255]
        plate_n = normalize_plate(plate) if plate else None
        return self.open_barrier(gate_u, "MANUAL_OVERRIDE", plate_n or (plate or None), text)

    def manual_entry(self, plate_text: str, open_barrier: bool = True,
                     allow_foreign: bool = False, key_slot: str | None = None,
                     notes: str | None = None, visit_group_id: int | None = None,
                     visit_unit_label: str | None = None) -> dict:
        """Operatörün elle giriş kaydı açması (LPR okuyamadıysa veya yabancı/özel plaka)."""
        slot = (key_slot or "").strip()[:30] or None
        if allow_foreign:
            cleaned = re.sub(r"[^A-Z0-9]", "", (plate_text or "").upper())
            if len(cleaned) < 3 or len(cleaned) > 16:
                raise ServiceError("Yabancı/özel plaka 3-16 karakter (harf/rakam) olmalıdır.")
            cc = extract_foreign_country_code(plate_text) or "INT"
            plate_val = (normalize_foreign_plate(plate_text) if cc != "INT" else None) or cleaned
            with self._lock:
                ts = now_local()
                front_bytes = self._snapshot_provider("ENTRY") if self._snapshot_provider else None
                img = self.save_capture("ENTRY", plate_val, ts, image_bytes=front_bytes)
                rear_img = self.save_live_snapshot("entry_rear", "ENTRY_REAR", plate_val, ts)
                return self._process_entry(
                    plate_val, cleaned[:30], 1.0, img, ts,
                    key_slot=slot, is_foreign=True, rear_image_path=rear_img, country_code=cc,
                    allow_unregistered=True, custom_notes=notes,
                    visit_group_id=visit_group_id, visit_unit_label=visit_unit_label,
                )
        plate = normalize_plate(plate_text)
        if plate is None:
            raise ServiceError(f"Geçersiz plaka formatı: {plate_text}")
        with self._lock:
            ts = now_local()
            front_bytes = self._snapshot_provider("ENTRY") if self._snapshot_provider else None
            img = self.save_capture("ENTRY", plate, ts, image_bytes=front_bytes)
            rear_img = self.save_live_snapshot("entry_rear", "ENTRY_REAR", plate, ts)
            return self._process_entry(
                plate, plate[:30], 1.0, img, ts, key_slot=slot, is_foreign=False, rear_image_path=rear_img,
                allow_unregistered=True, custom_notes=notes,
                visit_group_id=visit_group_id, visit_unit_label=visit_unit_label,
            )

    def assign_substitute(self, session_id: int, subscriber_id: int,
                          days: int = 0, notes: str | None = None) -> dict:
        """Aktif oturumu geçici/ikame araç olarak bir aboneye bağlar."""
        today = date.today()
        with self._lock:
            with db.get_engine().begin() as conn:
                row = self._get_session(conn, session_id)
                if row.status != "ACTIVE":
                    raise ServiceError("Yalnızca aktif oturumlar ikame aboneye bağlanabilir.")
                sub = conn.execute(
                    select(db.subscribers).where(db.subscribers.c.id == subscriber_id)
                ).first()
                if sub is None:
                    raise ServiceError("Abone bulunamadı.", 404)
                if not sub.is_active or not (sub.start_date <= today and (bool(getattr(sub, "is_indefinite", False)) or today <= sub.end_date)):
                    raise ServiceError("Seçilen abone bugün aktif/geçerli değil.")
                max_cars = int(getattr(sub, "max_concurrent_vehicles", 1) or 1)
                active_cnt = self._active_subscriber_count(conn, subscriber_id, exclude_session_id=session_id)
                if active_cnt >= max_cars:
                    raise ServiceError(
                        f"{sub.owner_name or sub.plate_number} abonesinin eşzamanlı araç kotası dolu ({active_cnt}/{max_cars})."
                    )
                conn.execute(update(PS).where(PS.c.id == session_id).values(subscriber_id=subscriber_id))
                if days > 0:
                    existing_plate = conn.execute(
                        select(db.subscriber_plates).where(
                            and_(
                                db.subscriber_plates.c.subscriber_id == subscriber_id,
                                db.subscriber_plates.c.plate_number == row.plate_number,
                            )
                        )
                    ).first()
                    until = today + timedelta(days=days)
                    if existing_plate is None:
                        conn.execute(
                            insert(db.subscriber_plates).values(
                                subscriber_id=subscriber_id,
                                plate_number=row.plate_number,
                                plate_type="SUBSTITUTE",
                                valid_from=today,
                                valid_until=until,
                                is_active=True,
                                notes=(notes or "Çıkışta ikame araç tanımlandı")[:200],
                            )
                        )
                    else:
                        conn.execute(
                            update(db.subscriber_plates)
                            .where(db.subscriber_plates.c.id == existing_plate.id)
                            .values(valid_from=today, valid_until=until, is_active=True)
                        )
                conn.execute(
                    insert(db.barrier_logs).values(
                        gate="EXIT",
                        trigger_source="AUTO_SUBSCRIBER",
                        plate_number=row.plate_number,
                        notes=f"İkame abone eşleştirmesi -> {sub.owner_name or sub.plate_number}"
                        + (f" ({days} gün)" if days > 0 else ""),
                        created_at=now_local(),
                    )
                )
                preview = self._build_preview(conn, self._get_session(conn, session_id), now_local(), None)
        self.emit("SESSIONS_CHANGED", {})
        return preview

    def stale_sessions(self, hours: int = 48) -> list[dict]:
        cutoff = now_local() - timedelta(hours=max(1, hours))
        with db.get_engine().connect() as conn:
            rows = conn.execute(
                select(PS).where(and_(PS.c.status == "ACTIVE", PS.c.entry_time <= cutoff)).order_by(PS.c.entry_time.asc())
            ).all()
        ts = now_local()
        paid_tariffs_enabled = edition_manager.is_feature_enabled(
            self.settings, "feature_paid_tariffs", default=False
        )
        out = []
        for r in rows:
            d = session_dict(r)
            mins = minutes_between(d["entry_time"], ts)
            d["elapsed_minutes"] = mins
            d["elapsed_text"] = duration_text(mins)
            out.append(d)
        return out

    def close_stale_sessions(self, hours: int = 48, notes: str = "48+ saat eski oturum temizliği") -> dict:
        cutoff = now_local() - timedelta(hours=max(1, hours))
        ts = now_local()
        with db.get_engine().begin() as conn:
            rows = conn.execute(
                select(PS.c.id, PS.c.plate_number).where(and_(PS.c.status == "ACTIVE", PS.c.entry_time <= cutoff))
            ).all()
            if not rows:
                return {"closed": 0}
            ids = [int(r.id) for r in rows]
            conn.execute(update(PS).where(PS.c.id.in_(ids)).values(status="CANCELLED", exit_time=ts))
            conn.execute(
                insert(db.barrier_logs).values(
                    gate="EXIT",
                    trigger_source="MANUAL_OVERRIDE",
                    plate_number=None,
                    notes=f"{notes} ({len(ids)} kayıt kapatıldı)"[:255],
                    created_at=ts,
                )
            )
        self.emit("SESSIONS_CHANGED", {})
        return {"closed": len(ids)}

    def correct_plate(self, session_id: int, plate_text: str) -> dict:
        with db.get_engine().begin() as conn:
            row = self._get_session(conn, session_id)
            plate = self._normalize_session_plate(plate_text, bool(getattr(row, "is_foreign_plate", False)))
            conn.execute(update(PS).where(PS.c.id == session_id).values(plate_number=plate))
            session = session_dict(self._get_session(conn, session_id))
        self.emit("SESSIONS_CHANGED", {})
        return session

    def cancel_session(self, session_id: int) -> dict:
        with db.get_engine().begin() as conn:
            row = self._get_session(conn, session_id)
            if row.status != "ACTIVE":
                raise ServiceError("Yalnızca aktif oturumlar iptal edilebilir.")
            if row.paid_at is not None and _f(row.paid_amount) > 0:
                raise ServiceError("Ödemesi alınmış oturum iptal edilemez.", 409)
            conn.execute(update(PS).where(PS.c.id == session_id).values(status="CANCELLED", exit_time=now_local()))
            session = session_dict(self._get_session(conn, session_id))
        self.emit("SESSIONS_CHANGED", {})
        return session

    def active_sessions(self, query: str | None = None, limit: int = 500) -> list[dict]:
        stmt = select(PS).where(PS.c.status == "ACTIVE")
        q = "".join(ch for ch in (query or "").upper() if ch.isalnum())
        if q:
            stmt = stmt.where(PS.c.plate_number.like(f"%{q}%"))
        stmt = stmt.order_by(PS.c.entry_time.desc()).limit(limit)
        ts = now_local()
        grace = self._grace()
        prepay_grace = self._prepay_grace()
        gp_enabled = edition_manager.is_feature_enabled(self.settings, "feature_guest_passes", default=True)
        gp_by_plate: dict[str, Any] = {}
        with db.get_engine().connect() as conn:
            profiles = tariff_engine.load_tariff_profiles(conn)
            rows = conn.execute(stmt).all()
            if gp_enabled and rows:
                plate_set = list({r.plate_number for r in rows})
                gp_rows = conn.execute(
                    select(db.guest_passes)
                    .where(
                        and_(
                            db.guest_passes.c.plate_number.in_(plate_set),
                            db.guest_passes.c.is_used.is_(False),
                            db.guest_passes.c.valid_from <= ts + timedelta(seconds=60),
                            db.guest_passes.c.valid_until >= ts,
                        )
                    )
                    .order_by(db.guest_passes.c.id.asc())
                ).all()
                for gpr in gp_rows:
                    gp_by_plate[gpr.plate_number] = gpr
            subs_rows = conn.execute(
                select(db.subscribers.c.id, db.subscribers.c.plate_number).where(
                    and_(
                        db.subscribers.c.is_active.is_(True),
                        db.subscribers.c.start_date <= ts.date(),
                        or_(db.subscribers.c.is_indefinite.is_(True), db.subscribers.c.end_date >= ts.date()),
                    )
                )
            ).all()
            subs_primary = {r.plate_number for r in subs_rows}
            valid_sub_ids = {int(r.id) for r in subs_rows}
            sub_plates = {
                r.plate_number
                for r in conn.execute(
                    select(db.subscriber_plates).where(
                        and_(
                            db.subscriber_plates.c.is_active.is_(True),
                            db.subscriber_plates.c.subscriber_id.in_(valid_sub_ids) if valid_sub_ids else False,
                            or_(db.subscriber_plates.c.valid_from.is_(None), db.subscriber_plates.c.valid_from <= ts.date()),
                            or_(db.subscriber_plates.c.valid_until.is_(None), db.subscriber_plates.c.valid_until >= ts.date()),
                        )
                    )
                )
            } if valid_sub_ids else set()
            subs = subs_primary | sub_plates
            so_rows = conn.execute(
                select(db.service_orders).where(
                    or_(
                        db.service_orders.c.payment_status == "UNPAID_AT_EXIT",
                        db.service_orders.c.work_status.in_(("PENDING", "IN_PROGRESS", "READY")),
                    )
                )
            ).all()
        paid_tariffs_enabled = edition_manager.is_feature_enabled(
            self.settings, "feature_paid_tariffs", default=False
        )
        out = []
        for r in rows:
            d = session_dict(r)
            is_sub = (d.get("subscriber_id") in valid_sub_ids) or (d["plate_number"] in subs)
            gp = None if is_sub else gp_by_plate.get(d["plate_number"])
            raw_calc = tariff_engine.calculate_parking_fee(
                d["entry_time"], ts, profiles=profiles, grace_minutes=grace
            )
            minutes = int(raw_calc["total_minutes"])
            calc = raw_calc
            if gp is not None and (gp.pass_type or "").upper() == "DISCOUNT_MINUTES" and int(gp.discount_minutes or 0) > 0:
                eff_entry = min(ts, d["entry_time"] + timedelta(minutes=int(gp.discount_minutes)))
                calc = tariff_engine.calculate_parking_fee(
                    eff_entry, ts, profiles=profiles, grace_minutes=grace
                )
            in_grace = bool(calc["is_free_grace"])
            sess_orders = [
                so for so in so_rows
                if so.session_id == d["id"]
                or (so.session_id is None and so.plate_number == d["plate_number"] and so.created_at >= d["entry_time"])
            ]
            srv_due = sum(_f(so.amount_due) for so in sess_orders if so.payment_status == "UNPAID_AT_EXIT")
            gp_type = (gp.pass_type or "").upper() if gp is not None else ""
            if is_sub or (gp is not None and gp_type in ("FREE_WINDOW", "SINGLE_EXIT")) or in_grace or not paid_tariffs_enabled:
                park_est = 0.0
                d["day_minutes"] = 0
                d["night_minutes"] = 0
                d["day_fee"] = 0.0
                d["night_fee"] = 0.0
                if is_sub:
                    d["breakdown_text"] = "Sakin Geçişi"
                elif gp is not None and gp_type in ("FREE_WINDOW", "SINGLE_EXIT"):
                    d["breakdown_text"] = f"Misafir Geçişi ({gp.host_name})"
                elif not paid_tariffs_enabled:
                    d["breakdown_text"] = "Site / Rezidans Geçişi"
                else:
                    d["breakdown_text"] = str(calc["breakdown_text"])
            else:
                park_est = float(calc["total_fee"])
                d["day_minutes"] = int(calc["day_minutes"])
                d["night_minutes"] = int(calc["night_minutes"])
                d["day_fee"] = float(calc["day_fee"])
                d["night_fee"] = float(calc["night_fee"])
                d["breakdown_text"] = (
                    f"İndirim (-{int(gp.discount_minutes or 0)} dk, {gp.host_name}) • {calc['breakdown_text']}"
                    if (gp is not None and gp_type == "DISCOUNT_MINUTES")
                    else str(calc["breakdown_text"])
                )
            total_est = park_est + srv_due

            paid_at = d.get("paid_at")
            is_prepaid = paid_at is not None
            prepaid_amt = _f(d.get("paid_amount")) if is_prepaid else 0.0
            prepaid_srv = _f(d.get("service_fee")) if is_prepaid else 0.0
            prepaid_park = max(0.0, prepaid_amt - prepaid_srv)
            exit_deadline = (paid_at + timedelta(minutes=prepay_grace)) if is_prepaid else None
            within_prepay_grace = bool(exit_deadline is not None and ts <= exit_deadline)
            rem_mins = (
                max(0, int(((exit_deadline - ts).total_seconds() + 59) // 60))
                if (exit_deadline is not None and ts < exit_deadline)
                else 0
            )
            if is_prepaid:
                extra_park = 0.0 if within_prepay_grace else max(0.0, park_est - prepaid_park)
                remaining_due = extra_park + srv_due
                prepaid_expired = (not within_prepay_grace) and (remaining_due > 0)
            else:
                remaining_due = total_est
                prepaid_expired = False

            d["elapsed_minutes"] = minutes
            d["elapsed_text"] = duration_text(minutes)
            d["is_subscriber"] = is_sub
            d["has_guest_pass"] = gp is not None
            d["guest_pass_host"] = gp.host_name if gp is not None else None
            d["guest_pass_type"] = gp_type if gp is not None else None
            d["guest_pass_store"] = getattr(gp, "store_name", None) if gp is not None else None
            d["guest_discount_minutes"] = int(gp.discount_minutes or 0) if gp is not None else 0
            d["service_count"] = len(sess_orders)
            d["service_due"] = srv_due
            d["has_unfinished_service"] = any(so.work_status in ("PENDING", "IN_PROGRESS") for so in sess_orders)
            d["total_estimated_fee"] = total_est
            d["estimated_fee"] = remaining_due if is_prepaid else total_est
            d["is_prepaid"] = is_prepaid
            d["prepaid_amount"] = prepaid_amt
            d["prepaid_method"] = d.get("payment_method") if is_prepaid else None
            d["exit_deadline"] = exit_deadline
            d["remaining_exit_minutes"] = rem_mins
            d["prepaid_expired"] = prepaid_expired
            d["remaining_due"] = remaining_due
            out.append(d)
        return out

    def recent_events(self, limit: int = 30) -> list[dict]:
        bl = db.barrier_logs
        with db.get_engine().connect() as conn:
            rows = conn.execute(select(bl).order_by(bl.c.id.desc()).limit(limit)).mappings().all()
        return [dict(r) for r in rows]

    def stats(self) -> dict:
        today = date.today()
        start = datetime.combine(today, datetime.min.time())
        end = start + timedelta(days=1)
        payment_ts = func.coalesce(PS.c.exit_time, PS.c.paid_at)
        settled_cond = or_(PS.c.status == "COMPLETED", and_(PS.c.status == "ACTIVE", PS.c.paid_at.is_not(None)))
        with db.get_engine().connect() as conn:
            active = conn.execute(select(func.count()).select_from(PS).where(PS.c.status == "ACTIVE")).scalar_one()
            prepaid_waiting = conn.execute(
                select(func.count()).select_from(PS).where(and_(PS.c.status == "ACTIVE", PS.c.paid_at.is_not(None)))
            ).scalar_one()
            settled_rows = conn.execute(
                select(
                    PS.c.status,
                    PS.c.paid_at,
                    PS.c.payment_method,
                    PS.c.paid_amount,
                    PS.c.payment_source,
                    PS.c.prepay_amount,
                    PS.c.prepay_method,
                    PS.c.prepay_source,
                ).where(and_(settled_cond, payment_ts >= start, payment_ts < end))
            ).all()
            exits = conn.execute(
                select(func.count()).select_from(PS).where(
                    and_(PS.c.status == "COMPLETED", PS.c.exit_time >= start, PS.c.exit_time < end)
                )
            ).scalar_one()
            entries = conn.execute(
                select(func.count()).select_from(PS).where(and_(PS.c.entry_time >= start, PS.c.entry_time < end))
            ).scalar_one()
            manual = conn.execute(
                select(func.count()).select_from(db.barrier_logs).where(
                    and_(db.barrier_logs.c.trigger_source == "MANUAL_OVERRIDE",
                         db.barrier_logs.c.created_at >= start, db.barrier_logs.c.created_at < end)
                )
            ).scalar_one()
        by_method: dict[str, dict[str, Any]] = {}
        by_source = empty_source_breakdown()
        for r_status, r_paid_at, r_method, r_paid, r_src, r_pre_amt, r_pre_m, r_pre_src in settled_rows:
            slices = session_channel_slices(
                status=r_status,
                paid_at=r_paid_at,
                payment_method=r_method,
                paid_amount=r_paid,
                payment_source=r_src,
                prepay_amount=r_pre_amt,
                prepay_method=r_pre_m,
                prepay_source=r_pre_src,
            )
            if slices:
                for _s_src, s_method, s_amt in slices:
                    entry = by_method.setdefault(s_method, {"amount": 0.0, "count": 0})
                    entry["amount"] = round(entry["amount"] + s_amt, 2)
                    entry["count"] += 1
            elif r_method:
                entry = by_method.setdefault(r_method, {"amount": 0.0, "count": 0})
                entry["amount"] = round(entry["amount"] + _f(r_paid), 2)
                entry["count"] += 1
            accumulate_source_breakdown(by_source, slices)
        with db.get_engine().connect() as conn2:
            portal_amt, portal_cnt, _ = accumulate_portal_renewals(conn2, by_source, start=start, end=end)
        if portal_cnt > 0:
            pos_entry = by_method.setdefault("POS", {"amount": 0.0, "count": 0})
            pos_entry["amount"] = round(pos_entry["amount"] + portal_amt, 2)
            pos_entry["count"] += portal_cnt
        cash = by_method.get("CASH", {}).get("amount", 0.0)
        pos = by_method.get("POS", {}).get("amount", 0.0)
        return {
            "active_count": int(active),
            "prepaid_waiting_count": int(prepaid_waiting),
            "capacity": self.settings.get_int("total_capacity", 200),
            "today": {
                "date": today.isoformat(),
                "cash": cash,
                "pos": pos,
                "total": cash + pos,
                "entries": int(entries),
                "exits": int(exits),
                "manual_opens": int(manual),
                "by_method": by_method,
                "by_source": by_source,
            },
        }

    # ------------------------------------------------------------ reports
    def revenue_report(self, start_day: date, end_day: date) -> dict:
        start = datetime.combine(start_day, datetime.min.time())
        end = datetime.combine(end_day, datetime.min.time()) + timedelta(days=1)
        bl = db.barrier_logs
        payment_ts = func.coalesce(PS.c.exit_time, PS.c.paid_at)
        settled_cond = or_(PS.c.status == "COMPLETED", and_(PS.c.status == "ACTIVE", PS.c.paid_at.is_not(None)))
        with db.get_engine().connect() as conn:
            rows = conn.execute(
                select(
                    PS.c.status,
                    PS.c.exit_time,
                    PS.c.paid_at,
                    PS.c.payment_method,
                    PS.c.paid_amount,
                    PS.c.calculated_fee,
                    PS.c.service_fee,
                    PS.c.payment_source,
                    PS.c.prepay_amount,
                    PS.c.prepay_method,
                    PS.c.prepay_source,
                )
                .where(and_(settled_cond, payment_ts >= start, payment_ts < end))
            ).all()
            station_service_rev = conn.execute(
                select(func.coalesce(func.sum(db.service_orders.c.amount_due), 0)).where(
                    and_(
                        db.service_orders.c.payment_status == "PAID_AT_STATION",
                        db.service_orders.c.created_at >= start,
                        db.service_orders.c.created_at < end,
                    )
                )
            ).scalar_one()
            manual_rows = conn.execute(
                select(bl.c.gate, func.count()).where(
                    and_(bl.c.trigger_source == "MANUAL_OVERRIDE", bl.c.created_at >= start, bl.c.created_at < end)
                ).group_by(bl.c.gate)
            ).all()
            entries = conn.execute(
                select(func.count()).select_from(PS).where(and_(PS.c.entry_time >= start, PS.c.entry_time < end))
            ).scalar_one()
        daily: dict[str, dict] = {}
        totals = {m: 0.0 for m in db.PAYMENT_METHODS}
        counts = {m: 0 for m in db.PAYMENT_METHODS}
        by_source = empty_source_breakdown()
        exempt_value = 0.0
        exit_service_rev = 0.0
        parking_rev = 0.0
        completed_exits = 0
        for status, exit_time, paid_at, method, paid, calc, srv_fee, p_src, pre_amt, pre_m, pre_src in rows:
            event_dt = exit_time or paid_at
            key = event_dt.date().isoformat()
            d = daily.setdefault(
                key,
                {
                    "date": key,
                    "cash": 0.0,
                    "pos": 0.0,
                    "total": 0.0,
                    "web_cashier": 0.0,
                    "desktop_cashier": 0.0,
                    "exit_desk": 0.0,
                    "exits": 0,
                    "free": 0,
                },
            )
            if status == "COMPLETED":
                d["exits"] += 1
                completed_exits += 1
            amount = _f(paid)
            srv = min(amount, _f(srv_fee)) if amount > 0 else 0.0
            exit_service_rev += srv
            parking_rev += max(0.0, amount - srv)
            slices = session_channel_slices(
                status=status,
                paid_at=paid_at,
                payment_method=method,
                paid_amount=paid,
                payment_source=p_src,
                prepay_amount=pre_amt,
                prepay_method=pre_m,
                prepay_source=pre_src,
            )
            accumulate_source_breakdown(by_source, slices)
            for s_src, s_method, s_amt in slices:
                if s_method == "CASH":
                    d["cash"] = round(d["cash"] + s_amt, 2)
                elif s_method == "POS":
                    d["pos"] = round(d["pos"] + s_amt, 2)
                totals[s_method] = round(totals[s_method] + s_amt, 2)
                counts[s_method] += 1
                if s_src == "WEB_CASHIER":
                    d["web_cashier"] = round(d["web_cashier"] + s_amt, 2)
                elif s_src == "DESKTOP_CASHIER":
                    d["desktop_cashier"] = round(d["desktop_cashier"] + s_amt, 2)
                elif s_src == "EXIT_DESK":
                    d["exit_desk"] = round(d["exit_desk"] + s_amt, 2)
            if method not in ("CASH", "POS"):
                d["free"] += 1
                if method == "MANUAL_EXEMPT":
                    exempt_value += _f(calc)
                if method:
                    counts[method] += 1
            elif not slices and method:
                totals[method] += amount
                counts[method] += 1
            d["total"] = round(d["cash"] + d["pos"], 2)
        with db.get_engine().connect() as conn2:
            portal_amt, portal_cnt, portal_events = accumulate_portal_renewals(conn2, by_source, start=start, end=end)
        if portal_cnt > 0:
            totals["POS"] = round(totals["POS"] + portal_amt, 2)
            counts["POS"] += portal_cnt
            for ev_dt, ev_amt in portal_events:
                key = ev_dt.date().isoformat()
                d = daily.setdefault(
                    key,
                    {
                        "date": key,
                        "cash": 0.0,
                        "pos": 0.0,
                        "total": 0.0,
                        "web_cashier": 0.0,
                        "desktop_cashier": 0.0,
                        "exit_desk": 0.0,
                        "exits": 0,
                        "free": 0,
                    },
                )
                d["pos"] = round(d["pos"] + ev_amt, 2)
                d["total"] = round(d["cash"] + d["pos"], 2)
        station_srv = _f(station_service_rev)
        total_srv = exit_service_rev + station_srv
        return {
            "start": start_day.isoformat(),
            "end": end_day.isoformat(),
            "totals": {
                "cash": totals["CASH"],
                "pos": totals["POS"],
                "total": totals["CASH"] + totals["POS"],
                "web_cashier_total": by_source["WEB_CASHIER"]["total"],
                "desktop_cashier_total": by_source["DESKTOP_CASHIER"]["total"],
                "exit_desk_total": by_source["EXIT_DESK"]["total"],
                "kiosk_total": by_source["KIOSK"]["total"],
                "online_portal_total": by_source["ONLINE_PORTAL"]["total"],
                "by_source": by_source,
                "parking_revenue": parking_rev,
                "service_revenue": total_srv,
                "station_service_revenue": station_srv,
                "grand_total": totals["CASH"] + totals["POS"] + station_srv,
                "exits": completed_exits,
                "entries": int(entries),
                "counts": counts,
                "manual_exempt_value": exempt_value,
                "manual_opens": {g: int(c) for g, c in manual_rows},
            },
            "daily": [daily[k] for k in sorted(daily)],
        }

    def session_history(self, start_day: date | None, end_day: date | None, status: str | None,
                        plate: str | None, limit: int = 500) -> list[dict]:
        stmt = select(PS)
        if start_day:
            stmt = stmt.where(PS.c.entry_time >= datetime.combine(start_day, datetime.min.time()))
        if end_day:
            stmt = stmt.where(PS.c.entry_time < datetime.combine(end_day, datetime.min.time()) + timedelta(days=1))
        if status:
            stmt = stmt.where(PS.c.status == status.upper())
        if plate:
            q = "".join(ch for ch in plate.upper() if ch.isalnum())
            stmt = stmt.where(or_(PS.c.plate_number.like(f"%{q}%"), PS.c.raw_ocr_text.like(f"%{q}%")))
        with db.get_engine().connect() as conn:
            rows = conn.execute(stmt.order_by(PS.c.id.desc()).limit(limit)).all()
        return [session_dict(r) for r in rows]

    def evidence_sessions(
        self,
        plate: str | None = None,
        status: str | None = None,
        start_day: date | None = None,
        end_day: date | None = None,
        limit: int = 100,
    ) -> list[dict]:
        """360° delil inceleme ekranı için oturumları ve mevcut açı fotoğraflarını listeler."""
        stmt = select(PS)
        if start_day:
            stmt = stmt.where(PS.c.entry_time >= datetime.combine(start_day, datetime.min.time()))
        if end_day:
            stmt = stmt.where(PS.c.entry_time < datetime.combine(end_day, datetime.min.time()) + timedelta(days=1))
        if status and status.upper() != "ALL":
            stmt = stmt.where(PS.c.status == status.upper())
        if plate and plate.strip():
            q = "".join(ch for ch in plate.upper() if ch.isalnum())
            if q:
                stmt = stmt.where(or_(PS.c.plate_number.like(f"%{q}%"), PS.c.raw_ocr_text.like(f"%{q}%")))
        with db.get_engine().connect() as conn:
            rows = conn.execute(stmt.order_by(PS.c.id.desc()).limit(max(1, min(limit, 300)))).all()
        return [session_dict(r) for r in rows]

    def evidence_session_detail(self, session_id: int) -> dict:
        with db.get_engine().connect() as conn:
            row = self._get_session(conn, session_id)
            data = session_dict(row)
        data["side_cameras_enabled"] = self.settings.get("side_cameras_enabled", "0") == "1"
        data["side_cameras_gate"] = (self.settings.get("side_cameras_gate", "BOTH") or "BOTH").strip().upper()
        return data

    def capture_session_evidence(
        self,
        session_id: int,
        scope: str = "SIDE",
        gate: str | None = None,
    ) -> dict:
        """İlgili oturum için canlı kameralardan Sol/Sağ veya tüm açılardan manuel kanıt çeker."""
        with db.get_engine().connect() as conn:
            row = self._get_session(conn, session_id)
        target_gate = (gate or "").strip().upper()
        if target_gate not in ("ENTRY", "EXIT"):
            target_gate = "EXIT" if str(row.status).upper() == "COMPLETED" else "ENTRY"
        prefix = "entry" if target_gate == "ENTRY" else "exit"
        plate = str(row.plate_number)
        ts = now_local()
        eff_scope = (scope or "SIDE").strip().upper()

        updates: dict[str, Any] = {}
        left_img, right_img = self._capture_side_snapshots(target_gate, plate, ts, force=True)
        if left_img:
            updates[f"{prefix}_left_image_path"] = left_img
        if right_img:
            updates[f"{prefix}_right_image_path"] = right_img

        if eff_scope == "ALL":
            front_ch = "ENTRY" if target_gate == "ENTRY" else "EXIT"
            rear_ch = "ENTRY_REAR" if target_gate == "ENTRY" else "EXIT_REAR"
            front_img = self.save_live_snapshot(prefix, front_ch, plate, ts)
            rear_img = self.save_live_snapshot(f"{prefix}_rear", rear_ch, plate, ts)
            if front_img:
                updates[f"{prefix}_image_path"] = front_img
            if rear_img:
                updates[f"{prefix}_rear_image_path"] = rear_img

        if updates:
            with db.get_engine().begin() as conn:
                conn.execute(update(PS).where(PS.c.id == session_id).values(**updates))
                fresh = session_dict(self._get_session(conn, session_id))
            self.emit("SESSIONS_CHANGED", {})
        else:
            fresh = self.evidence_session_detail(session_id)
        return {
            "session": fresh,
            "gate": target_gate,
            "scope": eff_scope,
            "captured": updates,
            "captured_count": len(updates),
        }
