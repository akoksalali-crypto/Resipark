"""Faz 3 uç noktaları: Acil durum/hatırlatma SMS, vardiya/Z-raporu, 80mm makbuz ve müşteri ekranı."""
from __future__ import annotations

import html
import logging
from datetime import datetime, timedelta
from decimal import Decimal
from typing import Any, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import HTMLResponse
from sqlalchemy import and_, func, insert, or_, select, update
from pydantic import BaseModel, Field

from core import contract_service, edition_manager, sms_service
from core.anpr_engine import format_plate
from core.auth import require_admin
from core.parking_service import (
    ServiceError,
    accumulate_portal_renewals,
    accumulate_source_breakdown,
    duration_text,
    empty_source_breakdown,
    now_local,
    session_channel_slices,
)
from core.receipt_printer import (
    build_receipt_escpos,
    build_test_escpos,
    build_z_report_escpos,
    send_raw_escpos,
)
from core.settings_store import settings
from database import db
from state import ctx

log = logging.getLogger("smartpark.comms")

_shift_dep = Depends(edition_manager.require_feature("feature_paid_tariffs", "Vardiya & Z-Raporu"))
sms_router = APIRouter(prefix="/api/admin/sms", tags=["admin-sms"], dependencies=[Depends(require_admin)])
shift_router = APIRouter(prefix="/api/shifts", tags=["shifts"], dependencies=[_shift_dep])
admin_shift_router = APIRouter(
    prefix="/api/admin/shifts",
    tags=["admin-shifts"],
    dependencies=[Depends(require_admin), _shift_dep],
)
receipt_router = APIRouter(tags=["receipt-display"])


def _emit(event: str, data):
    if ctx.service is not None:
        ctx.service.emit(event, data)


def _wrap(fn, *args, **kwargs):
    try:
        return fn(*args, **kwargs)
    except ServiceError as exc:
        raise HTTPException(exc.status_code, exc.message) from exc


def _f(v) -> float:
    return float(v or 0)


# ---------------------------------------------------------------------- SMS
class SmsPreviewBody(BaseModel):
    target_group: Literal["ACTIVE_IN_LOT", "ALL_SUBSCRIBERS", "EXPIRING_SOON"] = "ACTIVE_IN_LOT"


class SmsBroadcastBody(BaseModel):
    target_group: Literal["ACTIVE_IN_LOT", "ALL_SUBSCRIBERS", "EXPIRING_SOON"] = "ACTIVE_IN_LOT"
    message: str = Field(..., min_length=2, max_length=1500)
    category: Literal["EMERGENCY", "REMINDER", "CUSTOM"] = "EMERGENCY"
    extra_phones: Optional[list[str]] = None
    channel: Literal["SMS", "WHATSAPP", "BOTH"] = "SMS"


@sms_router.post("/preview")
def sms_preview(body: SmsPreviewBody):
    rec = _wrap(sms_service.preview_targets, body.target_group)
    return {"target_group": body.target_group, "count": len(rec), "recipients": rec}


@sms_router.post("/broadcast")
def sms_broadcast(body: SmsBroadcastBody):
    return _wrap(
        sms_service.broadcast,
        body.target_group,
        body.message,
        body.category,
        body.extra_phones,
        channel=body.channel,
    )


@sms_router.get("/logs")
def sms_logs(limit: int = Query(200, ge=1, le=1000)):
    return sms_service.list_logs(limit=limit)


# ------------------------------------------------------------------ Vardiya
class ShiftOpenBody(BaseModel):
    operator_name: str = Field(..., min_length=2, max_length=80)
    opening_cash: float = Field(0.0, ge=0)
    notes: Optional[str] = Field(None, max_length=255)


class ShiftCloseBody(BaseModel):
    counted_cash: float = Field(..., ge=0)
    notes: Optional[str] = Field(None, max_length=255)
    print_receipt: bool = True


def _shift_dict(row) -> dict[str, Any]:
    d = dict(row._mapping)
    for k in ("opening_cash", "expected_cash", "expected_pos", "counted_cash", "cash_diff"):
        if d.get(k) is not None:
            d[k] = float(d[k])
    for k in ("opened_at", "closed_at"):
        if d.get(k):
            d[k] = d[k].isoformat()
    return d


def _compute_shift_metrics(conn, shift_row) -> dict[str, Any]:
    sid = int(shift_row.id)
    opened_at: datetime = shift_row.opened_at
    end_bound = shift_row.closed_at or now_local()
    sess_rows = conn.execute(
        select(
            db.parking_sessions.c.status,
            db.parking_sessions.c.paid_at,
            db.parking_sessions.c.payment_method,
            db.parking_sessions.c.paid_amount,
            db.parking_sessions.c.service_fee,
            db.parking_sessions.c.payment_source,
            db.parking_sessions.c.prepay_amount,
            db.parking_sessions.c.prepay_method,
            db.parking_sessions.c.prepay_source,
        ).where(
            and_(
                db.parking_sessions.c.shift_id == sid,
                or_(
                    db.parking_sessions.c.status == "COMPLETED",
                    and_(
                        db.parking_sessions.c.status == "ACTIVE",
                        db.parking_sessions.c.paid_at.is_not(None),
                    ),
                ),
            )
        )
    ).all()

    cash_sum = Decimal("0.00")
    pos_sum = Decimal("0.00")
    srv_sum = Decimal("0.00")
    cash_count = 0
    pos_count = 0
    subscriber_count = 0
    grace_count = 0
    exempt_count = 0
    exits_count = 0
    by_source = empty_source_breakdown()
    for status, paid_at, method, paid, srv_fee, p_src, pre_amt, pre_m, pre_src in sess_rows:
        if status == "COMPLETED":
            exits_count += 1
        amt = Decimal(str(paid or 0))
        srv = Decimal(str(srv_fee or 0))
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
        if slices:
            for _s_src, s_method, s_amt in slices:
                s_dec = Decimal(str(s_amt))
                if s_method == "CASH":
                    cash_sum += s_dec
                    cash_count += 1
                elif s_method == "POS":
                    pos_sum += s_dec
                    pos_count += 1
            if amt > 0 and srv > 0:
                srv_sum += min(amt, srv)
        elif method == "CASH":
            cash_sum += amt
            srv_sum += min(amt, srv)
            cash_count += 1
        elif method == "POS":
            pos_sum += amt
            srv_sum += min(amt, srv)
            pos_count += 1
        elif method == "SUBSCRIBER":
            subscriber_count += 1
        elif method == "FREE_GRACE":
            grace_count += 1
        elif method == "MANUAL_EXEMPT":
            exempt_count += 1

    portal_amt, portal_cnt, _ = accumulate_portal_renewals(conn, by_source, shift_id=sid)
    if portal_cnt > 0:
        pos_sum += Decimal(str(portal_amt))
        pos_count += portal_cnt

    manual_opens = conn.execute(
        select(func.count())
        .select_from(db.barrier_logs)
        .where(
            and_(
                db.barrier_logs.c.trigger_source == "MANUAL_OVERRIDE",
                db.barrier_logs.c.created_at >= opened_at,
                db.barrier_logs.c.created_at <= end_bound,
            )
        )
    ).scalar_one()

    active_in_lot = conn.execute(
        select(func.count()).select_from(db.parking_sessions).where(db.parking_sessions.c.status == "ACTIVE")
    ).scalar_one()

    return {
        "expected_cash": cash_sum,
        "expected_pos": pos_sum,
        "service_revenue": float(srv_sum),
        "cash_count": cash_count,
        "pos_count": pos_count,
        "subscriber_count": subscriber_count,
        "grace_count": grace_count,
        "exits_count": exits_count,
        "manual_opens": int(manual_opens),
        "exempt_count": exempt_count,
        "active_in_lot": int(active_in_lot),
        "by_source": by_source,
    }


def _build_z_report_data(conn, shift_row, metrics: dict[str, Any] | None = None) -> dict[str, Any]:
    m = metrics if metrics is not None else _compute_shift_metrics(conn, shift_row)
    out = _shift_dict(shift_row)
    is_closed = shift_row.status == "CLOSED"
    opening = Decimal(str(shift_row.opening_cash or 0))
    exp_cash = Decimal(str(shift_row.expected_cash)) if is_closed else m["expected_cash"]
    exp_pos = Decimal(str(shift_row.expected_pos)) if is_closed else m["expected_pos"]
    out["header"] = settings.get("receipt_header", "SMARTPARK OTOPARK")
    out["footer"] = settings.get("receipt_footer", "Iyi yolculuklar dileriz")
    out["expected_cash"] = float(exp_cash)
    out["expected_pos"] = float(exp_pos)
    out["expected_drawer_cash"] = float(opening + exp_cash)
    out["cash_count"] = m["cash_count"]
    out["pos_count"] = m["pos_count"]
    out["subscriber_count"] = m["subscriber_count"]
    out["grace_count"] = m["grace_count"]
    out["exits_count"] = m["exits_count"]
    out["service_revenue"] = m["service_revenue"]
    out["active_in_lot"] = m["active_in_lot"]
    out["by_source"] = m["by_source"]
    if not is_closed:
        out["manual_opens"] = m["manual_opens"]
        out["exempt_count"] = m["exempt_count"]
    return out


def _try_print_z_report(z_data: dict[str, Any]) -> dict[str, Any]:
    raw_ip = settings.get("receipt_printer_ip", "").strip()
    raw_port = settings.get("receipt_printer_port", "9100").strip() or "9100"
    if not raw_ip:
        return {"ok": False, "skipped": True, "error": "80mm POS yazıcı IP adresi ayarlı değil."}
    payload = build_z_report_escpos(z_data)
    try:
        return send_raw_escpos(raw_ip, raw_port, payload)
    except (ValueError, RuntimeError) as exc:
        log.warning("Vardiya Z-Raporu yazdırılamadı (%s:%s): %s", raw_ip, raw_port, exc)
        return {"ok": False, "error": str(exc)}


@shift_router.get("/current")
def current_shift():
    with db.get_engine().connect() as conn:
        row = conn.execute(
            select(db.shifts).where(db.shifts.c.status == "OPEN").order_by(db.shifts.c.id.desc())
        ).first()
        if row is None:
            return {"active": False, "shift": None}
        metrics = _compute_shift_metrics(conn, row)
        out = _build_z_report_data(conn, row, metrics)
        return {"active": True, "shift": out}


@shift_router.post("/open")
def open_shift(body: ShiftOpenBody):
    ts = now_local()
    with db.get_engine().begin() as conn:
        existing = conn.execute(select(db.shifts.c.id).where(db.shifts.c.status == "OPEN")).first()
        if existing is not None:
            raise HTTPException(400, "Zaten açık bir vardiya var; önce mevcut vardiyayı kapatın.")
        res = conn.execute(
            insert(db.shifts).values(
                operator_name=body.operator_name.strip(),
                opened_at=ts,
                opening_cash=Decimal(str(body.opening_cash)),
                expected_cash=Decimal("0.00"),
                expected_pos=Decimal("0.00"),
                manual_opens=0,
                exempt_count=0,
                notes=(body.notes or "").strip()[:255] or None,
                status="OPEN",
            )
        )
        row = conn.execute(select(db.shifts).where(db.shifts.c.id == res.inserted_primary_key[0])).first()
    out = _shift_dict(row)
    _emit("SHIFT_CHANGED", {"active": True, "shift": out})
    return out


@shift_router.post("/close")
def close_shift(body: ShiftCloseBody):
    ts = now_local()
    with db.get_engine().begin() as conn:
        row = conn.execute(
            select(db.shifts).where(db.shifts.c.status == "OPEN").order_by(db.shifts.c.id.desc())
        ).first()
        if row is None:
            raise HTTPException(400, "Açık vardiya bulunamadı.")
        metrics = _compute_shift_metrics(conn, row)
        counted = Decimal(str(body.counted_cash))
        opening = Decimal(str(row.opening_cash))
        expected_cash = metrics["expected_cash"]
        cash_diff = counted - (opening + expected_cash)
        note_text = (body.notes or "").strip()[:255] or row.notes
        conn.execute(
            update(db.shifts)
            .where(db.shifts.c.id == row.id)
            .values(
                closed_at=ts,
                expected_cash=expected_cash,
                expected_pos=metrics["expected_pos"],
                counted_cash=counted,
                cash_diff=cash_diff,
                manual_opens=metrics["manual_opens"],
                exempt_count=metrics["exempt_count"],
                notes=note_text,
                status="CLOSED",
            )
        )
        closed = conn.execute(select(db.shifts).where(db.shifts.c.id == row.id)).first()
        z_data = _build_z_report_data(conn, closed, metrics)
    out = _shift_dict(closed)
    for k in (
        "cash_count",
        "pos_count",
        "subscriber_count",
        "grace_count",
        "exits_count",
        "service_revenue",
        "expected_drawer_cash",
        "active_in_lot",
        "by_source",
    ):
        out[k] = z_data[k]
    out["print_result"] = _try_print_z_report(z_data) if body.print_receipt else {"ok": False, "skipped": True}
    _emit("SHIFT_CHANGED", {"active": False, "last_closed": out})
    return out


@shift_router.post("/{shift_id}/print-z-report")
def print_shift_z_report(shift_id: int):
    with db.get_engine().connect() as conn:
        row = conn.execute(select(db.shifts).where(db.shifts.c.id == shift_id)).first()
        if row is None:
            raise HTTPException(404, "Vardiya kaydı bulunamadı.")
        if row.status != "CLOSED":
            raise HTTPException(400, "Açık vardiya kapatılmadan Z-Raporu basılamaz.")
        z_data = _build_z_report_data(conn, row)
    raw_ip = settings.get("receipt_printer_ip", "").strip()
    raw_port = settings.get("receipt_printer_port", "9100").strip() or "9100"
    payload = build_z_report_escpos(z_data)
    try:
        res = send_raw_escpos(raw_ip, raw_port, payload)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    except RuntimeError as exc:
        raise HTTPException(502, str(exc)) from exc
    return {
        **res,
        "shift_id": int(row.id),
        "operator_name": row.operator_name,
    }


@shift_router.get("/history", dependencies=[Depends(require_admin)])
@admin_shift_router.get("")
def list_shifts(limit: int = Query(50, ge=1, le=200)):
    with db.get_engine().connect() as conn:
        rows = conn.execute(select(db.shifts).order_by(db.shifts.c.id.desc()).limit(limit)).all()
    return [_shift_dict(r) for r in rows]


# ----------------------------------------------------------- Makbuz & Ekran
def _build_receipt_data(session_id: int) -> dict[str, Any]:
    with db.get_engine().connect() as conn:
        row = conn.execute(select(db.parking_sessions).where(db.parking_sessions.c.id == session_id)).first()
        if row is None:
            raise HTTPException(404, "Oturum bulunamadı.")
        orders = conn.execute(
            select(db.service_orders)
            .where(
                or_(
                    db.service_orders.c.session_id == session_id,
                    and_(
                        db.service_orders.c.session_id.is_(None),
                        db.service_orders.c.plate_number == row.plate_number,
                        db.service_orders.c.created_at >= row.entry_time,
                    ),
                )
            )
            .order_by(db.service_orders.c.id.asc())
        ).all()

    service_fee = _f(row.service_fee)
    calc_fee = _f(row.calculated_fee)
    paid_amount = _f(row.paid_amount)
    day_minutes = int(getattr(row, "day_minutes", 0) or 0)
    night_minutes = int(getattr(row, "night_minutes", 0) or 0)
    day_fee = _f(getattr(row, "day_fee", 0))
    night_fee = _f(getattr(row, "night_fee", 0))
    breakdown_text = None
    paid_at = getattr(row, "paid_at", None)
    is_prepaid = row.status == "ACTIVE" and paid_at is not None
    prepay_grace = max(0, settings.get_int("exit_grace_after_payment_minutes", 15))
    exit_deadline = (paid_at + timedelta(minutes=prepay_grace)) if paid_at is not None else None
    dur_mins = int(row.duration_minutes or 0)
    dur_txt = duration_text(dur_mins)
    exit_iso = row.exit_time.isoformat() if row.exit_time else None

    # Ödenmemiş aktif oturum için çıkış öncesi bilgi fişi kesiliyorsa canlı tarife tutarını hesapla
    if row.status == "ACTIVE" and not is_prepaid and ctx.service is not None:
        try:
            pv = ctx.service.preview_session(session_id)
            dur_mins = int(pv.get("duration_minutes") or 0)
            dur_txt = str(pv.get("duration_text") or dur_txt)
            service_fee = _f(pv.get("service_fee"))
            calc_fee = _f(pv.get("fee"))
            day_minutes = int(pv.get("day_minutes") or 0)
            night_minutes = int(pv.get("night_minutes") or 0)
            day_fee = _f(pv.get("day_fee"))
            night_fee = _f(pv.get("night_fee"))
            breakdown_text = pv.get("breakdown_text")
            exit_iso = str(pv.get("exit_time")) if pv.get("exit_time") else exit_iso
        except Exception:
            pass

    if breakdown_text is None and (day_minutes > 0 or night_minutes > 0 or day_fee > 0 or night_fee > 0):
        parts = []
        if day_minutes > 0 or day_fee > 0:
            parts.append(f"Gündüz ({duration_text(day_minutes)}): {day_fee:.2f} ₺")
        if night_minutes > 0 or night_fee > 0:
            parts.append(f"Gece ({duration_text(night_minutes)}): {night_fee:.2f} ₺")
        breakdown_text = " + ".join(parts)

    parking_fee = max(0.0, calc_fee - service_fee)
    return {
        "receipt_no": f"SP-{int(row.id):06d}",
        "header": settings.get("receipt_header", "SMARTPARK OTOPARK"),
        "footer": settings.get("receipt_footer", "Iyi yolculuklar dileriz"),
        "session_id": int(row.id),
        "plate_number": row.plate_number,
        "plate_display": format_plate(row.plate_number),
        "entry_time": row.entry_time.isoformat() if row.entry_time else None,
        "exit_time": exit_iso,
        "paid_at": paid_at.isoformat() if paid_at is not None else None,
        "exit_deadline": exit_deadline.isoformat() if exit_deadline is not None else None,
        "exit_grace_minutes": prepay_grace,
        "is_prepaid": is_prepaid,
        "duration_minutes": dur_mins,
        "duration_text": dur_txt,
        "day_minutes": day_minutes,
        "night_minutes": night_minutes,
        "day_fee": day_fee,
        "night_fee": night_fee,
        "breakdown_text": breakdown_text,
        "parking_fee": parking_fee,
        "service_fee": service_fee,
        "calculated_fee": calc_fee,
        "paid_amount": paid_amount,
        "payment_method": row.payment_method,
        "status": row.status,
        "key_slot": row.key_slot,
        "is_foreign_plate": bool(row.is_foreign_plate),
        "service_orders": [
            {
                "id": int(o.id),
                "service_name": o.service_name,
                "amount_due": _f(o.amount_due),
                "discount_type": o.discount_type,
                "payment_status": o.payment_status,
                "work_status": o.work_status,
            }
            for o in orders
        ],
    }


class PrinterTestBody(BaseModel):
    ip: Optional[str] = None
    port: Optional[int] = Field(None, ge=1, le=65535)


@receipt_router.get("/api/parking/sessions/{session_id}/receipt")
def get_receipt_json(session_id: int):
    return _build_receipt_data(session_id)


@receipt_router.post("/api/parking/sessions/{session_id}/print-receipt")
def print_receipt_pos(session_id: int):
    receipt = _build_receipt_data(session_id)
    raw_ip = settings.get("receipt_printer_ip", "").strip()
    raw_port = settings.get("receipt_printer_port", "9100").strip() or "9100"
    payload = build_receipt_escpos(receipt)
    try:
        res = send_raw_escpos(raw_ip, raw_port, payload)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    except RuntimeError as exc:
        raise HTTPException(502, str(exc)) from exc
    return {
        **res,
        "receipt_no": receipt["receipt_no"],
        "plate_number": receipt["plate_number"],
    }


@receipt_router.post("/api/admin/printer/test", dependencies=[Depends(require_admin)])
def test_printer_pos(body: PrinterTestBody | None = None):
    raw_ip = ((body.ip if body else None) or settings.get("receipt_printer_ip", "")).strip()
    raw_port = (body.port if body and body.port is not None else settings.get("receipt_printer_port", "9100")) or "9100"
    try:
        from core.receipt_printer import parse_printer_endpoint

        host, port = parse_printer_endpoint(raw_ip, raw_port)
        payload = build_test_escpos(
            settings.get("receipt_header", "SMARTPARK OTOPARK"),
            settings.get("receipt_footer", "Iyi yolculuklar dileriz"),
            host,
            port,
        )
        res = send_raw_escpos(host, port, payload)
        return {**res, "message": f"Test fişi yazıcıya gönderildi ({host}:{port})"}
    except (ValueError, RuntimeError) as exc:
        return {"ok": False, "error": str(exc)}


@receipt_router.get("/receipt/{session_id}", response_class=HTMLResponse)
def get_receipt_html(session_id: int):
    r = _build_receipt_data(session_id)
    method_tr = {
        "CASH": "Nakit",
        "POS": "Kredi Karti / POS",
        "FREE_GRACE": "Ucretsiz Cayma",
        "SUBSCRIBER": "Abone Gecisi",
        "MANUAL_EXEMPT": "Operator Muaf",
    }.get(r["payment_method"] or "", r["payment_method"] or "-")

    items_html = "".join(
        f"<tr><td>{html.escape(o['service_name'])}</td><td class='r'>{o['amount_due']:.2f} TL</td></tr>"
        for o in r["service_orders"]
    )
    doc = f"""<!DOCTYPE html>
<html lang="tr">
<head>
  <meta charset="utf-8" />
  <title>Fiş {html.escape(r['receipt_no'])}</title>
  <style>
    @page {{ size: 80mm auto; margin: 4mm; }}
    body {{ font-family: 'Courier New', monospace; width: 72mm; margin: 12px auto; color: #111; font-size: 12px; }}
    h1 {{ text-align: center; font-size: 15px; margin: 0 0 4px; }}
    .c {{ text-align: center; }}
    .r {{ text-align: right; }}
    hr {{ border: 0; border-top: 1px dashed #444; margin: 8px 0; }}
    table {{ width: 100%; border-collapse: collapse; }}
    td {{ padding: 2px 0; vertical-align: top; }}
    .total {{ font-size: 15px; font-weight: bold; }}
    .no-print {{ margin-top: 14px; text-align: center; }}
    .no-print button {{ padding: 8px 16px; cursor: pointer; font-weight: bold; }}
    @media print {{ .no-print {{ display: none; }} body {{ margin: 0; }} }}
  </style>
</head>
<body>
  <h1>{html.escape(r['header'])}</h1>
  <div class="c">Fiş No: {html.escape(r['receipt_no'])}</div>
  <hr />
  <table>
    <tr><td>Plaka:</td><td class="r"><b>{html.escape(r['plate_display'])}</b></td></tr>
    <tr><td>Giriş:</td><td class="r">{html.escape((r['entry_time'] or '-')[:19].replace('T', ' '))}</td></tr>
    {"<tr><td>Ödeme Saati:</td><td class='r'>" + html.escape((r['paid_at'] or '-')[:19].replace('T', ' ')) + "</td></tr>" if r.get('is_prepaid') else ""}
    {"<tr><td>Son Çıkış (" + str(int(r.get('exit_grace_minutes') or 0)) + " dk):</td><td class='r'><b>" + html.escape((r['exit_deadline'] or '-')[:19].replace('T', ' ')) + "</b></td></tr>" if r.get('is_prepaid') and r.get('exit_deadline') else ""}
    <tr><td>Çıkış:</td><td class="r">{html.escape('Ön Ödendi — Çıkış Bekliyor' if r.get('is_prepaid') else ((r['exit_time'] or '-')[:19].replace('T', ' ')))}</td></tr>
    <tr><td>Süre:</td><td class="r">{html.escape(r['duration_text'])}</td></tr>
    <tr><td>Ödeme:</td><td class="r">{html.escape(method_tr)}</td></tr>
  </table>
  <hr />
  <table>
    <tr><td>Otopark Ücreti</td><td class="r">{r['parking_fee']:.2f} TL</td></tr>
    {"<tr><td colspan='2' style='font-size:11px;color:#444;'>" + html.escape(str(r.get('breakdown_text') or '')) + "</td></tr>" if r.get('breakdown_text') else ""}
    {items_html}
    <tr class="total"><td>ÖDENEN TOPLAM</td><td class="r">{r['paid_amount']:.2f} TL</td></tr>
  </table>
  {"<div class='c' style='margin-top:6px;font-weight:bold'>Çıkış bariyeri otomatik açılacaktır.</div>" if r.get('is_prepaid') else ""}
  <hr />
  <div class="c">{html.escape(r['footer'])}</div>
  <div class="no-print"><button onclick="window.print()">YAZDIR (80mm)</button></div>
</body>
</html>"""
    return HTMLResponse(doc)


@receipt_router.get("/contract/subscriber/{sub_id}", response_class=HTMLResponse)
def get_subscriber_contract_html(
    sub_id: int,
    request: Request,
    sig: Optional[str] = Query(default=None),
    autoprint: int = Query(default=0),
    format: str = Query(default="a5"),
):
    if not contract_service.verify_contract_sig(sub_id, sig):
        raise HTTPException(403, "Geçersiz veya eksik makbuz imzası (?sig=).")
    base_url = str(request.base_url).rstrip("/")
    try:
        data = contract_service.build_contract_data(sub_id, base_url=base_url)
    except ServiceError as exc:
        raise HTTPException(exc.status_code, exc.message) from exc
    return HTMLResponse(
        contract_service.render_contract_html(data, auto_print=bool(autoprint), fmt=format)
    )


_DISPLAY_HTML = """<!DOCTYPE html>
<html lang="tr">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <meta name="mobile-web-app-capable" content="yes" />
  <meta name="apple-mobile-web-app-capable" content="yes" />
  <meta name="theme-color" content="#060A12" />
  <link rel="manifest" href="/manifest/display.json" />
  <link rel="icon" href="/pwa-icon.svg" type="image/svg+xml" />
  <title>SmartPark LPR - Müşteri Ücret Ekranı</title>
  <style>
    :root { --bg:#060A12; --card:#0F172A; --accent:#2DD4BF; --amber:#F59E0B; --red:#EF4444; --green:#10B981; --text:#F8FAFC; --muted:#94A3B8; }
    * { box-sizing:border-box; font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif; }
    html, body { margin:0; height:100%; background:var(--bg); color:var(--text); }
    body { display:flex; align-items:center; justify-content:center; padding:32px; }
    .screen { width:100%; max-width:980px; background:var(--card); border:2px solid #1E293B; border-radius:24px; padding:36px 40px; text-align:center; box-shadow:0 24px 80px rgba(0,0,0,.6); }
    .topbar { display:flex; justify-content:space-between; align-items:center; gap:12px; margin-bottom:16px; }
    .brand { font-size:20px; letter-spacing:3px; color:var(--accent); font-weight:700; text-transform:uppercase; }
    .pill { display:inline-block; padding:5px 12px; border-radius:999px; font-size:12px; font-weight:700; background:#1E293B; color:var(--muted); }
    .pill.ok { background:#065F46; color:#A7F3D0; }
    .pill.warn { background:#78350F; color:#FDE68A; }
    .occ { font-size:15px; color:var(--muted); margin-bottom:10px; font-weight:600; }
    .plate { display:inline-block; margin:20px 0 12px; padding:12px 36px; border:3px solid #E2E8F0; border-radius:14px; background:#020617; font-size:64px; font-weight:900; letter-spacing:4px; }
    .status { font-size:32px; font-weight:700; margin:12px 0; }
    .fee { font-size:96px; font-weight:900; color:var(--amber); margin:8px 0; line-height:1; }
    .breakdown { font-size:22px; color:var(--muted); margin-top:12px; }
    .clock { margin-top:28px; font-size:16px; color:#64748B; }
  </style>
</head>
<body>
  <div class="screen">
    <div class="topbar">
      <div id="wsState" class="pill warn">Bağlanıyor...</div>
      <div class="brand" id="brand">SMARTPARK OTOPARK</div>
      <div id="occ" class="pill">Boş Yer: -</div>
    </div>
    <div id="plate" class="plate">HOŞ GELDİNİZ</div>
    <div id="status" class="status" style="color:var(--accent)">Lütfen kamera görüş alanında ilerleyiniz</div>
    <div id="fee" class="fee" style="display:none">0.00 TL</div>
    <div id="detail" class="breakdown"></div>
    <div id="clock" class="clock"></div>
  </div>
<script>
const pEl = document.getElementById('plate');
const sEl = document.getElementById('status');
const fEl = document.getElementById('fee');
const dEl = document.getElementById('detail');
const bEl = document.getElementById('brand');
const oEl = document.getElementById('occ');
const wsEl = document.getElementById('wsState');
let resetTimer = null;

function setIdle() {
  pEl.textContent = 'HOŞ GELDİNİZ';
  sEl.textContent = 'Lütfen kamera görüş alanında ilerleyiniz';
  sEl.style.color = 'var(--accent)';
  fEl.style.display = 'none';
  dEl.textContent = '';
}
function scheduleReset(ms=15000) { clearTimeout(resetTimer); resetTimer = setTimeout(setIdle, ms); }

function applyStats(stats) {
  if (!stats) return;
  const cap = Number(stats.capacity || 0);
  const act = Number(stats.active_count || 0);
  if (cap > 0) {
    const empty = Math.max(0, cap - act);
    oEl.textContent = `Boş Yer: ${empty} / ${cap}`;
  }
}

async function refreshMeta() {
  try {
    const [st, cfg] = await Promise.all([
      fetch('/api/parking/stats').then(r => r.ok ? r.json() : null),
      fetch('/api/parking/settings').then(r => r.ok ? r.json() : null),
    ]);
    applyStats(st);
    if (cfg && cfg.receipt_header) bEl.textContent = cfg.receipt_header;
  } catch {}
}

function showPreview(data) {
  const feeVal = Number(data.fee || 0);
  const srvFee = Number(data.service_fee || 0);
  const hasUnfinished = Array.isArray(data.unfinished_services) && data.unfinished_services.length > 0;
  pEl.textContent = data.plate_display || data.plate_number || '-';
  if (feeVal === 0 && !hasUnfinished) {
    sEl.textContent = data.is_subscriber ? 'ABONE GEÇİŞİ — ÜCRETSİZ' : 'CAYMA SÜRESİ — ÜCRETSİZ';
    sEl.style.color = 'var(--green)';
    fEl.style.color = 'var(--green)';
  } else {
    sEl.textContent = hasUnfinished ? 'HİZMET İŞLEMİ DEVAM EDİYOR' : 'ÇIKIŞ ÖDEMESİ BEKLENİYOR';
    sEl.style.color = 'var(--amber)';
    fEl.style.color = 'var(--amber)';
  }
  fEl.style.display = 'block';
  fEl.textContent = `${feeVal.toFixed(2)} TL`;
  let parts = [`Süre: ${data.duration_text || '-'}`];
  if (data.breakdown_text) {
    parts.push(data.breakdown_text);
  }
  if (srvFee > 0) {
    parts.push(`Otopark: ${Number(data.parking_fee || 0).toFixed(2)} TL + Ek Hizmet: ${srvFee.toFixed(2)} TL`);
  }
  dEl.textContent = parts.join('  •  ');
  scheduleReset(45000);
}

function connect() {
  const proto = location.protocol === 'https:' ? 'wss' : 'ws';
  const ws = new WebSocket(`${proto}://${location.host}/ws`);
  let pingTimer = null;
  ws.onopen = () => {
    wsEl.textContent = 'Canlı Bağlı';
    wsEl.className = 'pill ok';
    pingTimer = setInterval(() => {
      if (ws.readyState === WebSocket.OPEN) ws.send('ping');
    }, 25000);
  };
  ws.onclose = () => {
    clearInterval(pingTimer);
    wsEl.textContent = 'Bağlanıyor...';
    wsEl.className = 'pill warn';
    setTimeout(connect, 3000);
  };
  ws.onmessage = ev => {
    try {
      const msg = JSON.parse(ev.data);
      const type = msg.type || msg.event;
      const data = msg.data || {};
      if (type === 'HELLO') {
        applyStats(data.stats);
        if (data.settings && data.settings.receipt_header) bEl.textContent = data.settings.receipt_header;
      } else if (type === 'EXIT_PAYMENT_REQUIRED' || type === 'DISPLAY_PREVIEW') {
        showPreview(data);
      } else if (type === 'EXIT_EVENT') {
        pEl.textContent = data.plate_display || data.plate_number || 'İYİ YOLCULUKLAR';
        sEl.textContent = data.prepaid ? 'ÖN ÖDEME ONAYLANDI — İYİ YOLCULUKLAR' : 'İYİ YOLCULUKLAR — BARİYER AÇILDI';
        sEl.style.color = 'var(--green)';
        fEl.style.display = 'none';
        const paid = data.session ? Number(data.session.paid_amount || 0) : 0;
        const mMap = { SUBSCRIBER: 'Abone Geçişi', FREE_GRACE: 'Ücretsiz Cayma', CASH: `Ödenen (Nakit): ${paid.toFixed(2)} TL`, POS: `Ödenen (POS): ${paid.toFixed(2)} TL`, MANUAL_EXEMPT: 'Ücretsiz Muaf' };
        dEl.textContent = mMap[data.payment_method] || data.message || '';
        scheduleReset(10000);
        refreshMeta();
      } else if (type === 'ENTRY_EVENT') {
        pEl.textContent = data.plate_display || data.plate_number || 'HOŞ GELDİNİZ';
        sEl.textContent = data.is_subscriber ? 'HOŞ GELDİNİZ (ABONE) — BARİYER AÇILDI' : 'HOŞ GELDİNİZ — BARİYER AÇILDI';
        sEl.style.color = 'var(--accent)';
        fEl.style.display = 'none';
        dEl.textContent = data.subscriber_name ? `Sayın ${data.subscriber_name}` : 'Keyifli parklar dileriz';
        scheduleReset(10000);
        refreshMeta();
      } else if (type === 'BLACKLIST_ALERT') {
        pEl.textContent = data.plate_display || data.plate_number || 'UYARI';
        sEl.textContent = 'GEÇİŞ ONAYI BEKLENİYOR';
        sEl.style.color = 'var(--red)';
        fEl.style.display = 'none';
        dEl.textContent = 'Lütfen gişe görevlisi ile görüşünüz.';
        scheduleReset(15000);
      } else if (type === 'SESSIONS_CHANGED') {
        refreshMeta();
      } else if (type === 'SETTINGS_CHANGED' && data.receipt_header) {
        bEl.textContent = data.receipt_header;
      }
    } catch {}
  };
}
setInterval(() => { document.getElementById('clock').textContent = new Date().toLocaleString('tr-TR'); }, 1000);
refreshMeta();
connect();
async function keepAwake() {
  try {
    if ('wakeLock' in navigator && document.visibilityState === 'visible') {
      await navigator.wakeLock.request('screen');
    }
  } catch {}
}
document.addEventListener('visibilitychange', keepAwake);
keepAwake();
</script>
</body>
</html>"""


@receipt_router.get("/display", response_class=HTMLResponse)
def customer_display_page():
    return HTMLResponse(_DISPLAY_HTML)


# ------------------------------------------- Operasyonel Web Tarife Panosu (/tariffs)
class PublicTariffSimIn(BaseModel):
    entry_time: str
    exit_time: str
    grace_minutes: Optional[int] = Field(None, ge=0, le=180)


@receipt_router.get("/api/parking/tariffs-board")
def public_tariffs_board():
    from core import tariff_engine

    with db.get_engine().connect() as conn:
        profiles = tariff_engine.load_tariff_profiles(conn)
        svc_rows = conn.execute(
            select(db.service_catalog)
            .where(db.service_catalog.c.is_active.is_(True))
            .order_by(db.service_catalog.c.id.asc())
        ).fetchall()

    out_profiles: list[dict[str, Any]] = []
    for code in ("DAY", "NIGHT"):
        p = profiles[code]
        out_profiles.append(
            {
                "code": code,
                "name": p["name"],
                "start_time": p["start_time"].strftime("%H:%M") if hasattr(p["start_time"], "strftime") else str(p["start_time"])[:5],
                "end_time": p["end_time"].strftime("%H:%M") if hasattr(p["end_time"], "strftime") else str(p["end_time"])[:5],
                "is_flat_rate": bool(p["is_flat_rate"]),
                "flat_price": float(p["flat_price"]),
                "daily_cap_price": float(p["daily_cap_price"]),
                "tiers": [
                    {
                        "min_minutes": int(t["min_minutes"]),
                        "max_minutes": int(t["max_minutes"]),
                        "price": float(t["price"]),
                    }
                    for t in p.get("tiers", [])
                ],
            }
        )

    services_out = [
        {
            "id": int(r.id),
            "name": r.name,
            "category": r.category,
            "guest_price": _f(r.guest_price),
            "subscriber_price": _f(r.subscriber_price),
        }
        for r in svc_rows
    ]
    return {
        "facility_name": settings.get("receipt_header", "SMARTPARK OTOPARK"),
        "grace_period_minutes": settings.get_int("grace_period_minutes", 15),
        "profiles": out_profiles,
        "services": services_out,
        "updated_at": now_local().isoformat(timespec="seconds"),
    }


@receipt_router.post("/api/parking/tariffs/simulate")
def public_simulate_tariff(body: PublicTariffSimIn):
    from core import tariff_engine
    from core.parking_service import parse_dt

    entry_dt = parse_dt(body.entry_time)
    exit_dt = parse_dt(body.exit_time)
    if entry_dt is None or exit_dt is None:
        raise HTTPException(400, "Geçerli ISO tarih/saat girin.")
    if exit_dt < entry_dt:
        raise HTTPException(400, "Çıkış saati giriş saatinden önce olamaz.")
    grace = body.grace_minutes if body.grace_minutes is not None else settings.get_int("grace_period_minutes", 15)
    return tariff_engine.calculate_parking_fee(entry_dt, exit_dt, grace_minutes=grace)


_TARIFFS_HTML = """<!doctype html>
<html lang="tr">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="theme-color" content="#0b1019">
<link rel="manifest" href="/manifest/tariffs.json">
<link rel="icon" href="/pwa-icon.svg" type="image/svg+xml">
<title>SmartPark LPR - Fiyat Tarifesi</title>
<style>
  :root {
    --bg:#0b1019; --surface:#121927; --surface2:#172133; --border:#253349;
    --text:#eef2f8; --muted:#92a3bd; --amber:#f59e0b; --indigo:#6366f1;
    --blue:#38bdf8; --green:#22c55e; --red:#ef4444;
  }
  * { box-sizing:border-box; }
  body { margin:0; background:radial-gradient(circle at top left,#17253d 0%,#0b1019 55%); color:var(--text); font-family:"Segoe UI",system-ui,sans-serif; min-height:100vh; }
  .wrap { max-width:1180px; margin:0 auto; padding:20px; display:flex; flex-direction:column; gap:18px; }
  .topbar { display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:12px; background:var(--surface); border:1px solid var(--border); border-radius:14px; padding:16px 20px; }
  .brand h1 { margin:0; font-size:22px; letter-spacing:0.4px; }
  .brand small { color:var(--muted); font-size:13px; }
  .pills { display:flex; flex-wrap:wrap; gap:8px; align-items:center; }
  .pill { background:var(--surface2); border:1px solid var(--border); border-radius:999px; padding:7px 14px; font-size:13px; font-weight:700; display:inline-flex; align-items:center; gap:6px; }
  .pill.grace { border-color:rgba(34,197,94,0.5); color:var(--green); background:rgba(34,197,94,0.12); }
  .grid { display:grid; grid-template-columns:repeat(2,minmax(0,1fr)); gap:16px; }
  .card { background:var(--surface); border:1px solid var(--border); border-radius:16px; overflow:hidden; display:flex; flex-direction:column; }
  .card.is-active { box-shadow:0 0 0 1px rgba(34,197,94,0.45), 0 10px 28px rgba(0,0,0,0.28); }
  .card-head { padding:16px 20px; display:flex; justify-content:space-between; align-items:center; gap:12px; border-bottom:1px solid var(--border); }
  .card.day .card-head { background:linear-gradient(135deg,rgba(245,158,11,0.16),rgba(18,25,39,0.9)); border-top:3px solid var(--amber); }
  .card.night .card-head { background:linear-gradient(135deg,rgba(99,102,241,0.18),rgba(18,25,39,0.9)); border-top:3px solid var(--indigo); }
  .card-title-row { display:flex; align-items:center; flex-wrap:wrap; gap:8px; }
  .card-title { font-size:18px; font-weight:800; margin:0; }
  .active-badge { font-size:11px; font-weight:800; color:var(--green); background:rgba(34,197,94,0.15); border:1px solid rgba(34,197,94,0.55); border-radius:999px; padding:3px 9px; letter-spacing:0.4px; }
  .time-badge { font-family:Consolas,monospace; font-weight:800; font-size:14px; padding:5px 11px; border-radius:8px; background:rgba(11,16,25,0.65); border:1px solid var(--border); white-space:nowrap; }
  .card-body { padding:16px 20px; flex:1; display:flex; flex-direction:column; gap:12px; }
  .flat-box { background:rgba(99,102,241,0.14); border:1px solid rgba(99,102,241,0.5); border-radius:12px; padding:18px; text-align:center; }
  .flat-box .price { font-size:34px; font-weight:900; font-family:Consolas,monospace; color:var(--amber); margin-top:4px; }
  table { width:100%; border-collapse:collapse; }
  th, td { padding:10px 12px; border-bottom:1px solid rgba(37,51,73,0.7); text-align:left; font-size:14px; }
  th { color:var(--muted); font-size:11.5px; text-transform:uppercase; letter-spacing:0.6px; }
  tbody tr:last-child td { border-bottom:none; }
  td.price { text-align:right; font-family:Consolas,monospace; font-size:16px; font-weight:800; color:var(--amber); }
  td.price-sub { text-align:right; font-family:Consolas,monospace; font-size:15px; font-weight:800; color:var(--blue); }
  .cap-note { font-size:12.5px; color:var(--muted); display:flex; justify-content:space-between; background:var(--surface2); padding:9px 12px; border-radius:9px; border:1px solid var(--border); margin-top:auto; }
  @media (max-width:860px) { .grid { grid-template-columns:1fr; } }
</style>
</head>
<body>
<div class="wrap">
  <header class="topbar">
    <div class="brand">
      <h1 id="facility">SMARTPARK OTOPARK — FİYAT TARİFESİ</h1>
      <small id="subtitle">Gündüz &amp; Gece Zaman Dilimli Dinamik Tarife Panosu</small>
    </div>
    <div class="pills">
      <span class="pill grace" id="grace-pill">İlk 15 Dakika Ücretsiz</span>
      <span class="pill" id="clock">--:--:--</span>
    </div>
  </header>

  <section class="grid" id="profiles-grid"></section>

  <section class="card">
    <div class="card-head">
      <h2 class="card-title" style="font-size:16px;">Ek Hizmet Tarifeleri</h2>
      <span style="font-size:12px;color:var(--muted);">Yıkama, EV Şarj &amp; Ek Hizmetler</span>
    </div>
    <div class="card-body" id="services-list" style="padding:12px 20px;"></div>
  </section>
</div>

<script>
const fmtMoney = v => Number(v || 0).toFixed(2) + ' ₺';
function fmtMin(m) {
  m = Number(m || 0);
  const h = Math.floor(m / 60), r = m % 60;
  if (h && r) return `${h} sa ${r} dk`;
  if (h) return `${h} saat`;
  return `${r} dk`;
}
function toMinutes(hm) {
  const parts = String(hm || '00:00').split(':');
  return (Number(parts[0] || 0) * 60) + Number(parts[1] || 0);
}
function isProfileActiveNow(startHm, endHm) {
  const now = new Date();
  const cur = now.getHours() * 60 + now.getMinutes();
  const s = toMinutes(startHm);
  const e = toMinutes(endHm);
  if (s === e) return true;
  if (s < e) return cur >= s && cur < e;
  return cur >= s || cur < e;
}
async function loadBoard() {
  try {
    const res = await fetch('/api/parking/tariffs-board');
    const data = await res.json();
    document.getElementById('facility').textContent = (data.facility_name || 'SMARTPARK OTOPARK') + ' — FİYAT TARİFESİ';
    const gracePill = document.getElementById('grace-pill');
    const graceMin = Number(data.grace_period_minutes || 0);
    if (graceMin > 0) {
      gracePill.style.display = 'inline-flex';
      gracePill.textContent = `İlk ${graceMin} Dakika Ücretsiz`;
    } else {
      gracePill.style.display = 'none';
    }

    const grid = document.getElementById('profiles-grid');
    grid.innerHTML = (data.profiles || []).map(p => {
      const isDay = p.code === 'DAY';
      const icon = isDay ? '&#9728;&#65039;' : '&#127769;';
      const activeNow = isProfileActiveNow(p.start_time, p.end_time);
      const rows = (p.tiers || []).map(t =>
        `<tr><td>${t.min_minutes} – ${t.max_minutes} dk <span style="color:var(--muted);font-size:12px;">(${fmtMin(t.max_minutes)})</span></td><td class="price">${fmtMoney(t.price)}</td></tr>`
      ).join('');
      const body = p.is_flat_rate
        ? `<div class="flat-box"><div style="font-size:13px;font-weight:700;color:var(--muted);">BU DİLİMDE TEK SABİT ÜCRET</div><div class="price">${fmtMoney(p.flat_price)}</div><div style="font-size:12px;color:var(--muted);margin-top:4px;">Süreye bakılmaksızın dilim boyunca geçerlidir</div></div>`
        : `<table><thead><tr><th>Parklanma Süresi</th><th style="text-align:right;">Ücret</th></tr></thead><tbody>${rows}</tbody></table>`;
      return `
        <article class="card ${isDay ? 'day' : 'night'}${activeNow ? ' is-active' : ''}">
          <div class="card-head">
            <div>
              <div class="card-title-row">
                <h2 class="card-title">${icon} ${p.name}</h2>
                ${activeNow ? '<span class="active-badge">ŞU AN GEÇERLİ</span>' : ''}
              </div>
              <div style="font-size:12px;color:var(--muted);margin-top:2px;">${p.is_flat_rate ? 'Sabit Fiyat Modu' : 'Kademeli Tarife Modu'}</div>
            </div>
            <span class="time-badge">${p.start_time} – ${p.end_time}</span>
          </div>
          <div class="card-body">
            ${body}
            <div class="cap-note"><span>Periyot Tavan Ücreti</span><strong style="color:var(--text);font-family:Consolas,monospace;">${fmtMoney(p.daily_cap_price)}</strong></div>
          </div>
        </article>`;
    }).join('');

    const svcEl = document.getElementById('services-list');
    const svcs = data.services || [];
    svcEl.innerHTML = svcs.length
      ? `<table><thead><tr><th>Hizmet Adı</th><th style="text-align:right;">Misafir Ücreti</th><th style="text-align:right;">Abone Ücreti</th></tr></thead><tbody>${svcs.map(s => `<tr><td style="font-weight:700;">${s.name}</td><td class="price">${fmtMoney(s.guest_price)}</td><td class="price-sub">${fmtMoney(s.subscriber_price)}</td></tr>`).join('')}</tbody></table>`
      : '<div style="color:var(--muted);font-size:13px;">Tanımlı aktif ek hizmet yok.</div>';
  } catch (e) { console.error(e); }
}
function connectWs() {
  const proto = location.protocol === 'https:' ? 'wss' : 'ws';
  const ws = new WebSocket(`${proto}://${location.host}/ws`);
  ws.onclose = () => setTimeout(connectWs, 3000);
  ws.onmessage = ev => {
    try {
      const m = JSON.parse(ev.data);
      if (m.type === 'SESSIONS_CHANGED' || m.type === 'SETTINGS_CHANGED') { loadBoard(); }
    } catch {}
  };
}
setInterval(() => { document.getElementById('clock').textContent = new Date().toLocaleTimeString('tr-TR'); }, 1000);
loadBoard();
connectWs();
async function keepAwake() {
  try {
    if ('wakeLock' in navigator && document.visibilityState === 'visible') {
      await navigator.wakeLock.request('screen');
    }
  } catch {}
}
document.addEventListener('visibilitychange', keepAwake);
keepAwake();
</script>
</body>
</html>"""


@receipt_router.get("/tariffs", response_class=HTMLResponse)
def public_tariffs_page():
    return HTMLResponse(_TARIFFS_HTML)
