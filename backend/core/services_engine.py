"""Ek hizmetler (yıkama, EV şarj vb.), abone aylık kotaları ve çıkış faturası entegrasyonu."""
from __future__ import annotations

import calendar
import logging
import threading
from datetime import date, datetime, timedelta
from decimal import Decimal
from typing import Any, Callable

from sqlalchemy import and_, delete, func, insert, or_, select, update

from core.anpr_engine import format_plate, normalize_plate
from core.parking_service import ServiceError, now_local
from core.settings_store import settings
from core import sms_service
from database import db

log = logging.getLogger("smartpark.services")

SC = db.service_catalog
SE = db.subscriber_entitlements
SO = db.service_orders
PS = db.parking_sessions


def _f(v) -> float:
    return float(v or 0)


def _month_bounds(day: date) -> tuple[datetime, datetime]:
    start = datetime(day.year, day.month, 1, 0, 0, 0)
    if day.month == 12:
        end = datetime(day.year + 1, 1, 1, 0, 0, 0)
    else:
        end = datetime(day.year, day.month + 1, 1, 0, 0, 0)
    return start, end


def _shift_months(anchor: date, months: int) -> date:
    """Abonelik başlangıç gününü koruyarak takvim ayı ekler (ay sonu güvenli)."""
    m_idx = (anchor.month - 1) + months
    year = anchor.year + (m_idx // 12)
    month = (m_idx % 12) + 1
    last_day = calendar.monthrange(year, month)[1]
    return date(year, month, min(anchor.day, last_day))


def _subscription_cycle_bounds(start_date: date | None, day: date) -> tuple[datetime, datetime]:
    """Abonenin start_date gününe göre aylık yenilenen [başlangıç, bitiş) dönemini döner."""
    if start_date is None or day < start_date:
        return _month_bounds(day)
    months_diff = (day.year - start_date.year) * 12 + (day.month - start_date.month)
    cycle_start = _shift_months(start_date, months_diff)
    if cycle_start > day:
        months_diff -= 1
        cycle_start = _shift_months(start_date, months_diff)
    cycle_end = _shift_months(start_date, months_diff + 1)
    return (
        datetime.combine(cycle_start, datetime.min.time()),
        datetime.combine(cycle_end, datetime.min.time()),
    )


def _order_dict(row) -> dict:
    m = dict(row._mapping) if hasattr(row, "_mapping") else dict(row)
    return {
        "id": int(m["id"]),
        "session_id": int(m["session_id"]) if m.get("session_id") is not None else None,
        "subscriber_id": int(m["subscriber_id"]) if m.get("subscriber_id") is not None else None,
        "plate_number": m["plate_number"],
        "plate_display": format_plate(m["plate_number"]),
        "service_id": int(m["service_id"]),
        "service_name": m["service_name"],
        "unit_price": _f(m.get("unit_price")),
        "discount_type": m.get("discount_type"),
        "amount_due": _f(m.get("amount_due")),
        "payment_status": m.get("payment_status"),
        "work_status": m.get("work_status"),
        "customer_phone": m.get("customer_phone"),
        "notify_sms": True if m.get("notify_sms") is None else bool(m.get("notify_sms")),
        "notify_channel": (m.get("notify_channel") or "SMS").upper(),
        "sms_sent": bool(m.get("sms_sent")),
        "sms_sent_at": m.get("sms_sent_at"),
        "sms_status": m.get("sms_status"),
        "sms_error": m.get("sms_error"),
        "wa_me_url": (
            sms_service.build_wa_me_url(
                m.get("customer_phone"),
                _render_wash_message(
                    {
                        "plate_display": format_plate(m["plate_number"]),
                        "plate_number": m["plate_number"],
                        "service_name": m["service_name"],
                        "amount_due": _f(m.get("amount_due")),
                        "notes": m.get("notes"),
                    },
                    "wash_sms_template",
                    "Sayin musterimiz, {plaka} plakali aracinizin {hizmet} islemi tamamlanmistir. Aracinizi teslim alabilirsiniz. - {otopark}",
                    rich_whatsapp=True,
                ),
            )
            if m.get("customer_phone")
            else ""
        ),
        "notes": m.get("notes"),
        "created_at": m["created_at"],
        "completed_at": m.get("completed_at"),
    }


def list_catalog(only_active: bool = False) -> list[dict]:
    stmt = select(SC).order_by(SC.c.id)
    if only_active:
        stmt = stmt.where(SC.c.is_active.is_(True))
    with db.get_engine().connect() as conn:
        rows = conn.execute(stmt).mappings().all()
    return [
        {
            "id": int(r["id"]),
            "name": r["name"],
            "category": r["category"],
            "guest_price": _f(r["guest_price"]),
            "subscriber_price": _f(r["subscriber_price"]),
            "is_active": bool(r["is_active"]),
        }
        for r in rows
    ]


def upsert_catalog_item(item_id: int | None, name: str, category: str,
                        guest_price: float, subscriber_price: float, is_active: bool = True) -> dict:
    values = {
        "name": name.strip(),
        "category": (category or "WASH").strip().upper()[:30],
        "guest_price": Decimal(str(guest_price)),
        "subscriber_price": Decimal(str(subscriber_price)),
        "is_active": is_active,
    }
    with db.get_engine().begin() as conn:
        if item_id is None:
            res = conn.execute(insert(SC).values(**values))
            item_id = int(res.inserted_primary_key[0])
        else:
            res = conn.execute(update(SC).where(SC.c.id == item_id).values(**values))
            if res.rowcount == 0:
                raise ServiceError("Hizmet bulunamadı.", 404)
        row = conn.execute(select(SC).where(SC.c.id == item_id)).mappings().first()
    return {
        "id": int(row["id"]),
        "name": row["name"],
        "category": row["category"],
        "guest_price": _f(row["guest_price"]),
        "subscriber_price": _f(row["subscriber_price"]),
        "is_active": bool(row["is_active"]),
    }


def delete_catalog_item(item_id: int) -> None:
    with db.get_engine().begin() as conn:
        conn.execute(delete(SE).where(SE.c.service_id == item_id))
        res = conn.execute(delete(SC).where(SC.c.id == item_id))
        if res.rowcount == 0:
            raise ServiceError("Hizmet bulunamadı.", 404)


def get_subscriber_quotas(conn, subscriber_id: int, day: date | None = None) -> list[dict]:
    today = day or date.today()
    sub_start = conn.execute(
        select(db.subscribers.c.start_date).where(db.subscribers.c.id == subscriber_id)
    ).scalar_one_or_none()
    m_start, m_end = _subscription_cycle_bounds(sub_start, today)
    catalog_rows = conn.execute(select(SC).where(SC.c.is_active.is_(True)).order_by(SC.c.id)).mappings().all()
    ent_rows = {
        int(r.service_id): r
        for r in conn.execute(select(SE).where(SE.c.subscriber_id == subscriber_id)).all()
    }
    used_rows = dict(
        conn.execute(
            select(SO.c.service_id, func.count())
            .where(
                and_(
                    SO.c.subscriber_id == subscriber_id,
                    SO.c.discount_type == "QUOTA_FREE",
                    SO.c.created_at >= m_start,
                    SO.c.created_at < m_end,
                )
            )
            .group_by(SO.c.service_id)
        ).all()
    )
    extra_rows = {
        int(sid): (int(cnt or 0), round(_f(tot), 2))
        for sid, cnt, tot in conn.execute(
            select(SO.c.service_id, func.count(), func.coalesce(func.sum(SO.c.amount_due), 0))
            .where(
                and_(
                    SO.c.subscriber_id == subscriber_id,
                    SO.c.discount_type != "QUOTA_FREE",
                    SO.c.amount_due > 0,
                    SO.c.created_at >= m_start,
                    SO.c.created_at < m_end,
                )
            )
            .group_by(SO.c.service_id)
        ).all()
    }
    period_start_iso = m_start.date().isoformat()
    period_end_iso = (m_end - timedelta(days=1)).date().isoformat()
    out = []
    for svc in catalog_rows:
        sid = int(svc["id"])
        ent = ent_rows.get(sid)
        quota = int(ent.monthly_quota) if (ent and ent.is_active) else 0
        used = int(used_rows.get(sid, 0))
        extra_cnt, extra_tot = extra_rows.get(sid, (0, 0.0))
        out.append(
            {
                "service_id": sid,
                "service_name": svc["name"],
                "monthly_quota": quota,
                "used_this_month": used,
                "remaining": max(0, quota - used),
                "extra_paid_this_month": extra_cnt,
                "extra_paid_total": extra_tot,
                "period_start": period_start_iso,
                "period_end": period_end_iso,
                "guest_price": _f(svc["guest_price"]),
                "subscriber_price": _f(svc["subscriber_price"]),
            }
        )
    return out


def set_entitlement(subscriber_id: int, service_id: int, monthly_quota: int) -> list[dict]:
    quota = max(0, int(monthly_quota))
    with db.get_engine().begin() as conn:
        sub = conn.execute(select(db.subscribers.c.id).where(db.subscribers.c.id == subscriber_id)).first()
        if sub is None:
            raise ServiceError("Abone bulunamadı.", 404)
        existing = conn.execute(
            select(SE).where(and_(SE.c.subscriber_id == subscriber_id, SE.c.service_id == service_id))
        ).first()
        if existing is None:
            conn.execute(
                insert(SE).values(
                    subscriber_id=subscriber_id, service_id=service_id, monthly_quota=quota, is_active=quota > 0
                )
            )
        else:
            conn.execute(
                update(SE)
                .where(SE.c.id == existing.id)
                .values(monthly_quota=quota, is_active=quota > 0)
            )
        return get_subscriber_quotas(conn, subscriber_id)


def resolve_plate_quotas(plate_text: str) -> dict:
    from core.parking_service import ParkingService

    plate = normalize_plate(plate_text) or "".join(ch for ch in (plate_text or "").upper() if ch.isalnum())
    if not plate:
        raise ServiceError("Plaka boş olamaz.")
    today = date.today()
    with db.get_engine().connect() as conn:
        sub = ParkingService._resolve_subscriber(conn, plate, today)
        if sub is None:
            return {"plate_number": plate, "is_subscriber": False, "quotas": []}
        quotas = get_subscriber_quotas(conn, sub["id"], today)
        return {
            "plate_number": plate,
            "is_subscriber": True,
            "subscriber_id": sub["id"],
            "owner_name": sub["owner_name"],
            "owner_phone": (sub.get("phone") or "").strip(),
            "owner_notify_channel": (sub.get("preferred_notify_channel") or "SMS").upper(),
            "quotas": quotas,
        }


def _validate_optional_phone(raw_phone: str | None) -> str | None:
    if raw_phone is None:
        return None
    stripped = str(raw_phone).strip()
    if not stripped:
        return None
    cleaned = sms_service._clean_phone(stripped)
    if not cleaned:
        raise ServiceError(f"Geçersiz telefon numarası: {raw_phone} (ör: 05xxxxxxxxx)")
    return cleaned


def _normalize_notify_channel(raw_ch: str | None, fallback: str | None = None) -> str:
    cand = (raw_ch or fallback or settings.get("notify_default_channel", "SMS") or "SMS").strip().upper()
    if cand not in db.NOTIFY_PREF_CHANNELS:
        raise ServiceError(f"Geçersiz bildirim kanalı: {raw_ch} (SMS, WHATSAPP veya BOTH olmalı)")
    return cand


def _render_wash_message(
    order_data: dict[str, Any],
    template_key: str,
    default_tpl: str,
    custom_message: str | None = None,
    *,
    rich_whatsapp: bool = False,
) -> str:
    tpl = (custom_message or settings.get(template_key, default_tpl) or default_tpl).strip()
    header = settings.get("receipt_header", "SMARTPARK OTOPARK").strip() or "SMARTPARK OTOPARK"
    amt = f"{float(order_data.get('amount_due') or 0):.2f} TL"
    loc_url = settings.get("wa_include_location_url", "").strip()
    notes_txt = str(order_data.get("notes") or "").strip()
    has_loc_placeholder = "{konum}" in tpl
    rendered = (
        tpl.replace("{plaka}", order_data.get("plate_display") or order_data.get("plate_number") or "")
        .replace("{hizmet}", str(order_data.get("service_name") or "Yıkama"))
        .replace("{tutar}", amt)
        .replace("{otopark}", header)
        .replace("{notlar}", notes_txt)
        .replace("{konum}", loc_url)
    ).strip()
    if rich_whatsapp and not custom_message:
        extra_lines = []
        if "{tutar}" not in tpl and float(order_data.get("amount_due") or 0) > 0:
            extra_lines.append(f"Hizmet Bedeli: {amt}")
        if loc_url and not has_loc_placeholder:
            extra_lines.append(f"Konum: {loc_url}")
        if extra_lines:
            rendered = f"{rendered}\n" + "\n".join(extra_lines)
    return rendered[: (1500 if rich_whatsapp else 500)]


def _send_order_sms_worker(
    order_id: int,
    phone: str,
    message: str,
    plate_number: str,
    category: str,
    mark_completion: bool,
    emit: Callable[[str, Any], None] | None,
    *,
    channel: str = "SMS",
    wa_template_name: str = "",
    wa_template_params: list[str] | None = None,
) -> dict[str, Any] | None:
    sms_res: dict[str, Any] | None = None
    try:
        sms_res = sms_service.send_single(
            phone,
            message,
            category=category,
            recipient_name=None,
            plate_number=plate_number,
            channel=channel,
            wa_template_name=wa_template_name,
            wa_template_params=wa_template_params,
        )
    except Exception as exc:  # noqa: BLE001
        log.warning("Yıkama bildirim gönderimi başarısız (order #%s): %s", order_id, exc)
        sms_res = {"status": "FAILED", "error": str(exc)}

    if mark_completion and sms_res is not None:
        is_sent = sms_res.get("status") == "SENT"
        with db.get_engine().begin() as conn:
            conn.execute(
                update(SO)
                .where(SO.c.id == order_id)
                .values(
                    sms_sent=is_sent,
                    sms_sent_at=now_local(),
                    sms_status=str(sms_res.get("status") or "FAILED"),
                    sms_error=(sms_res.get("error") or "")[:250] or None,
                )
            )
            row = conn.execute(select(SO).where(SO.c.id == order_id)).first()
        if row is not None and emit:
            emit("SERVICE_ORDER_CHANGED", _order_dict(row))
    return sms_res


def _dispatch_order_sms(
    order_data: dict[str, Any],
    *,
    template_key: str,
    default_tpl: str,
    category: str,
    mark_completion: bool,
    custom_message: str | None = None,
    force_sync: bool = False,
    channel_override: str | None = None,
    wa_template_setting_key: str = "",
    emit: Callable[[str, Any], None] | None = None,
) -> dict[str, Any] | None:
    phone = order_data.get("customer_phone")
    if not phone:
        return None
    channel = (channel_override or order_data.get("notify_channel") or "SMS").strip().upper()
    if channel not in db.NOTIFY_PREF_CHANNELS:
        channel = "SMS"
    is_rich = channel in ("WHATSAPP", "BOTH")
    msg = _render_wash_message(
        order_data,
        template_key,
        default_tpl,
        custom_message=custom_message,
        rich_whatsapp=is_rich,
    )
    wa_tpl_name = settings.get(wa_template_setting_key, "").strip() if wa_template_setting_key else ""
    header = settings.get("receipt_header", "SMARTPARK OTOPARK").strip() or "SMARTPARK OTOPARK"
    amt = f"{float(order_data.get('amount_due') or 0):.2f} TL"
    plate_disp = str(order_data.get("plate_display") or order_data.get("plate_number") or "")
    wa_params = [plate_disp, str(order_data.get("service_name") or "Yıkama"), amt, header]

    sms_prov = (settings.get("sms_provider", "MOCK") or "MOCK").strip().upper()
    wa_prov = (settings.get("wa_provider", "NONE") or "NONE").strip().upper()
    is_mock_only = (channel == "SMS" and sms_prov == "MOCK") or (
        channel == "WHATSAPP" and wa_prov in ("MOCK", "NONE") and sms_prov == "MOCK"
    ) or (channel == "BOTH" and sms_prov == "MOCK" and wa_prov in ("MOCK", "NONE"))

    order_id = int(order_data["id"])
    plate = str(order_data["plate_number"])
    if force_sync or is_mock_only:
        return _send_order_sms_worker(
            order_id,
            phone,
            msg,
            plate,
            category,
            mark_completion,
            emit,
            channel=channel,
            wa_template_name=wa_tpl_name,
            wa_template_params=wa_params,
        )
    t = threading.Thread(
        target=_send_order_sms_worker,
        args=(order_id, phone, msg, plate, category, mark_completion, emit),
        kwargs={"channel": channel, "wa_template_name": wa_tpl_name, "wa_template_params": wa_params},
        daemon=True,
    )
    t.start()
    return {"status": "QUEUED", "queued": True, "channel": channel}


def create_order(
    plate_text: str,
    service_id: int,
    paid_at_station: bool = False,
    notes: str | None = None,
    customer_phone: str | None = None,
    notify_sms: bool = True,
    send_welcome_sms: bool = False,
    notify_channel: str | None = None,
    defer_message: bool | None = None,
    emit: Callable[[str, Any], None] | None = None,
) -> dict:
    from core.parking_service import ParkingService

    plate = normalize_plate(plate_text) or "".join(ch for ch in (plate_text or "").upper() if ch.isalnum())
    if len(plate) < 3:
        raise ServiceError(f"Geçersiz plaka: {plate_text}")
    cleaned_phone = _validate_optional_phone(customer_phone)
    ts = now_local()
    with db.get_engine().begin() as conn:
        svc = conn.execute(select(SC).where(SC.c.id == service_id)).mappings().first()
        if svc is None:
            raise ServiceError("Hizmet bulunamadı.", 404)
        active_sess = conn.execute(
            select(PS).where(and_(PS.c.plate_number == plate, PS.c.status == "ACTIVE")).order_by(PS.c.id.desc())
        ).first()
        sess_id = int(active_sess.id) if active_sess is not None else None
        sess_sub_id = active_sess.subscriber_id if active_sess is not None else None
        sub = ParkingService._resolve_subscriber(conn, plate, ts.date(), sess_sub_id)
        sub_id = sub["id"] if sub else None

        discount_type = "NONE"
        unit_price = Decimal(str(svc["guest_price"]))
        amount_due = unit_price
        pay_status = "PAID_AT_STATION" if paid_at_station else "UNPAID_AT_EXIT"

        if sub is not None:
            if not cleaned_phone and sub.get("phone"):
                cleaned_phone = sms_service._clean_phone(sub.get("phone")) or None
            resolved_channel = _normalize_notify_channel(
                notify_channel, sub.get("preferred_notify_channel")
            )
        else:
            resolved_channel = _normalize_notify_channel(notify_channel)

        if sub is not None:
            quotas = {q["service_id"]: q for q in get_subscriber_quotas(conn, sub["id"], ts.date())}
            qinfo = quotas.get(service_id)
            if qinfo and qinfo["remaining"] > 0:
                discount_type = "QUOTA_FREE"
                unit_price = Decimal(str(svc["subscriber_price"]))
                amount_due = Decimal("0.00")
                pay_status = "WAIVED"
            else:
                discount_type = "SUBSCRIBER_RATE"
                unit_price = Decimal(str(svc["subscriber_price"]))
                amount_due = unit_price

        res = conn.execute(
            insert(SO).values(
                session_id=sess_id,
                subscriber_id=sub_id,
                plate_number=plate,
                service_id=service_id,
                service_name=svc["name"],
                unit_price=unit_price,
                discount_type=discount_type,
                amount_due=amount_due,
                payment_status=pay_status,
                work_status="PENDING",
                customer_phone=cleaned_phone,
                notify_sms=bool(notify_sms),
                notify_channel=resolved_channel,
                sms_sent=False,
                notes=(notes or "").strip()[:200] or None,
                created_at=ts,
            )
        )
        row = conn.execute(select(SO).where(SO.c.id == res.inserted_primary_key[0])).first()
    out = _order_dict(row)
    want_welcome = (not bool(defer_message)) and (
        bool(send_welcome_sms)
        or (bool(notify_sms) and settings.get("wash_sms_on_create_enabled", "0") == "1")
    )
    if want_welcome and out.get("customer_phone"):
        _dispatch_order_sms(
            out,
            template_key="wash_sms_create_template",
            default_tpl="Sayin musterimiz, {plaka} plakali araciniz {hizmet} icin teslim alinmistir. Tamamlandiginda bilgilendirileceksiniz. - {otopark}",
            category="CUSTOM",
            mark_completion=False,
            wa_template_setting_key="wa_template_wash_create",
            emit=emit,
        )
    if emit:
        emit("SERVICE_ORDER_CHANGED", out)
        emit("SESSIONS_CHANGED", {})
    return out


def update_order(
    order_id: int,
    work_status: str | None = None,
    payment_status: str | None = None,
    notes: str | None = None,
    customer_phone: str | None = None,
    notify_sms: bool | None = None,
    notify_channel: str | None = None,
    defer_message: bool | None = None,
    emit: Callable[[str, Any], None] | None = None,
) -> dict:
    values: dict[str, Any] = {}
    if work_status:
        ws = work_status.upper()
        if ws not in db.WORK_STATUSES:
            raise ServiceError(f"Geçersiz iş durumu: {work_status}")
        values["work_status"] = ws
        if ws in ("READY", "DELIVERED"):
            values["completed_at"] = now_local()
    if payment_status:
        ps = payment_status.upper()
        if ps not in db.SERVICE_PAY_STATUSES:
            raise ServiceError(f"Geçersiz ödeme durumu: {payment_status}")
        values["payment_status"] = ps
    if notes is not None:
        values["notes"] = notes.strip()[:200] or None
    if customer_phone is not None:
        values["customer_phone"] = _validate_optional_phone(customer_phone)
    if notify_sms is not None:
        values["notify_sms"] = bool(notify_sms)
    if notify_channel is not None:
        values["notify_channel"] = _normalize_notify_channel(notify_channel)
    if not values:
        raise ServiceError("Güncellenecek alan yok.")
    with db.get_engine().begin() as conn:
        res = conn.execute(update(SO).where(SO.c.id == order_id).values(**values))
        if res.rowcount == 0:
            raise ServiceError("İş emri bulunamadı.", 404)
        row = conn.execute(select(SO).where(SO.c.id == order_id)).first()
    out = _order_dict(row)
    if values.get("work_status") == "READY":
        dispatch_mode = (settings.get("wash_ready_dispatch_mode", "DEFER_TO_PC") or "DEFER_TO_PC").strip().upper()
        should_defer = defer_message if defer_message is not None else (dispatch_mode != "AUTO_SEND")
        can_send = (
            bool(out.get("notify_sms"))
            and not out.get("sms_sent")
            and bool(out.get("customer_phone"))
            and settings.get("wash_sms_enabled", "1") != "0"
        )
        if can_send and not should_defer:
            _dispatch_order_sms(
                out,
                template_key="wash_sms_template",
                default_tpl="Sayin musterimiz, {plaka} plakali aracinizin {hizmet} islemi tamamlanmistir. Aracinizi teslim alabilirsiniz. - {otopark}",
                category="REMINDER",
                mark_completion=True,
                wa_template_setting_key="wa_template_wash_ready",
                emit=emit,
            )
            with db.get_engine().connect() as conn:
                fresh = conn.execute(select(SO).where(SO.c.id == order_id)).first()
                if fresh is not None:
                    out = _order_dict(fresh)
        elif can_send and should_defer:
            with db.get_engine().begin() as conn:
                conn.execute(
                    update(SO)
                    .where(SO.c.id == order_id)
                    .values(sms_status="PENDING_PC", sms_error=None)
                )
                fresh = conn.execute(select(SO).where(SO.c.id == order_id)).first()
                if fresh is not None:
                    out = _order_dict(fresh)
        if emit:
            alert_payload = dict(out)
            alert_payload["deferred"] = bool(should_defer)
            emit("WASH_READY_ALERT", alert_payload)
    if emit:
        emit("SERVICE_ORDER_CHANGED", out)
        emit("SESSIONS_CHANGED", {})
    return out


def mark_order_wa_web_sent(
    order_id: int,
    *,
    customer_phone: str | None = None,
    notify_channel: str | None = None,
    emit: Callable[[str, Any], None] | None = None,
) -> dict:
    """Ana PC'de WhatsApp Web (wa.me) açıldığında siparişi gönderildi olarak işaretler."""
    with db.get_engine().begin() as conn:
        row = conn.execute(select(SO).where(SO.c.id == order_id)).first()
        if row is None:
            raise ServiceError("İş emri bulunamadı.", 404)
        vals: dict[str, Any] = {
            "sms_sent": True,
            "sms_sent_at": now_local(),
            "sms_status": "WA_WEB",
            "sms_error": None,
        }
        if customer_phone is not None:
            cleaned = _validate_optional_phone(customer_phone)
            if cleaned:
                vals["customer_phone"] = cleaned
                vals["notify_sms"] = True
        if notify_channel:
            vals["notify_channel"] = _normalize_notify_channel(notify_channel)
        elif not row.notify_channel:
            vals["notify_channel"] = "WHATSAPP"
        conn.execute(update(SO).where(SO.c.id == order_id).values(**vals))
        fresh = conn.execute(select(SO).where(SO.c.id == order_id)).first()
    out = _order_dict(fresh)
    if emit:
        emit("SERVICE_ORDER_CHANGED", out)
    return out


def resend_order_sms(
    order_id: int,
    *,
    customer_phone: str | None = None,
    custom_message: str | None = None,
    notify_channel: str | None = None,
    emit: Callable[[str, Any], None] | None = None,
) -> dict:
    with db.get_engine().begin() as conn:
        row = conn.execute(select(SO).where(SO.c.id == order_id)).first()
        if row is None:
            raise ServiceError("İş emri bulunamadı.", 404)
        upd: dict[str, Any] = {}
        if customer_phone is not None:
            upd["customer_phone"] = _validate_optional_phone(customer_phone)
            upd["notify_sms"] = True
        if notify_channel is not None:
            upd["notify_channel"] = _normalize_notify_channel(notify_channel)
        if upd:
            conn.execute(update(SO).where(SO.c.id == order_id).values(**upd))
            row = conn.execute(select(SO).where(SO.c.id == order_id)).first()
        out = _order_dict(row)
    if not out.get("customer_phone"):
        raise ServiceError("Bu iş emrinde kayıtlı müşteri telefonu bulunmuyor.", 400)
    sms_res = _dispatch_order_sms(
        out,
        template_key="wash_sms_template",
        default_tpl="Sayin musterimiz, {plaka} plakali aracinizin {hizmet} islemi tamamlanmistir. Aracinizi teslim alabilirsiniz. - {otopark}",
        category="REMINDER",
        mark_completion=True,
        custom_message=custom_message,
        force_sync=True,
        channel_override=notify_channel,
        wa_template_setting_key="wa_template_wash_ready",
        emit=emit,
    )
    with db.get_engine().connect() as conn:
        fresh = conn.execute(select(SO).where(SO.c.id == order_id)).first()
        order_out = _order_dict(fresh) if fresh is not None else out
    if emit:
        emit("SERVICE_ORDER_CHANGED", order_out)
    return {"ok": bool(sms_res and sms_res.get("status") == "SENT"), "sms": sms_res, "order": order_out}


def delete_order(order_id: int, emit: Callable[[str, Any], None] | None = None) -> None:
    with db.get_engine().begin() as conn:
        res = conn.execute(delete(SO).where(SO.c.id == order_id))
        if res.rowcount == 0:
            raise ServiceError("İş emri bulunamadı.", 404)
    if emit:
        emit("SERVICE_ORDER_CHANGED", {"deleted_id": order_id})
        emit("SESSIONS_CHANGED", {})


def list_orders(active_only: bool = False, plate: str | None = None, work_status: str | None = None, limit: int = 200) -> list[dict]:
    stmt = select(SO)
    if active_only:
        stmt = stmt.where(or_(SO.c.work_status != "DELIVERED", SO.c.payment_status == "UNPAID_AT_EXIT"))
    if plate:
        q = "".join(ch for ch in plate.upper() if ch.isalnum())
        stmt = stmt.where(SO.c.plate_number.like(f"%{q}%"))
    if work_status:
        stmt = stmt.where(SO.c.work_status == work_status.upper())
    with db.get_engine().connect() as conn:
        rows = conn.execute(stmt.order_by(SO.c.id.desc()).limit(limit)).all()
    return [_order_dict(r) for r in rows]


def pending_orders_for_session(conn, session_id: int, plate: str, entry_time: datetime) -> list[dict]:
    """Oturuma ait ödenmemiş veya teslim edilmemiş tüm hizmet iş emirlerini döndürür."""
    rows = conn.execute(
        select(SO)
        .where(
            and_(
                or_(
                    SO.c.session_id == session_id,
                    and_(SO.c.session_id.is_(None), SO.c.plate_number == plate, SO.c.created_at >= entry_time),
                ),
                or_(SO.c.payment_status == "UNPAID_AT_EXIT", SO.c.work_status.in_(("PENDING", "IN_PROGRESS", "READY"))),
            )
        )
        .order_by(SO.c.id.asc())
    ).all()
    return [_order_dict(r) for r in rows]
