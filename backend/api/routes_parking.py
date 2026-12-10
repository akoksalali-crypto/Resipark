"""Giriş/çıkış, tahsilat, manuel düzeltme, aktif araçlar, bariyer, kamera ve test uç noktaları."""
from __future__ import annotations

import base64
import binascii
import logging
import threading
import time
from datetime import date
from typing import Literal, Optional

from fastapi import APIRouter, File, Form, HTTPException, Query, UploadFile
from fastapi.responses import Response, StreamingResponse
from pydantic import BaseModel, Field
from sqlalchemy import and_, or_, select

from core import server_control
from core.anpr_engine import format_plate, normalize_foreign_plate, normalize_plate
from core.parking_service import ServiceError
from core.qr_code import build_qr_matrix, build_qr_svg
from core.settings_store import settings
from database import db
from state import ctx

router = APIRouter(prefix="/api", tags=["parking"])
log = logging.getLogger("smartpark.api")

Gate = Literal["ENTRY", "EXIT"]
CameraChannel = Literal["ENTRY", "EXIT", "ENTRY_REAR", "EXIT_REAR"]


def _svc():
    if ctx.service is None:
        raise HTTPException(503, "Servis hazır değil (veritabanı bağlantısını kontrol edin).")
    return ctx.service


def _wrap(fn, *args, **kwargs):
    try:
        return fn(*args, **kwargs)
    except ServiceError as exc:
        raise HTTPException(exc.status_code, exc.message) from exc


# ----------------------------------------------------------------- modeller
class CheckoutRequest(BaseModel):
    method: Literal["CASH", "POS", "FREE_GRACE", "SUBSCRIBER", "MANUAL_EXEMPT"]
    exit_time: Optional[str] = Field(None, description="Önizlemede hesaplanan çıkış zamanı (ISO)")
    exit_image_path: Optional[str] = None
    paid_amount: Optional[float] = Field(None, ge=0)
    plate_number: Optional[str] = Field(None, description="Operatör düzeltmesi")
    notes: Optional[str] = Field(None, max_length=200)
    print_receipt: bool = False
    payment_source: Optional[Literal["WEB_CASHIER", "DESKTOP_CASHIER", "EXIT_DESK", "KIOSK"]] = None
    collector_label: Optional[str] = Field(None, max_length=60)


class PrepayRequest(BaseModel):
    method: Literal["CASH", "POS", "MANUAL_EXEMPT"]
    paid_amount: Optional[float] = Field(None, ge=0)
    plate_number: Optional[str] = Field(None, description="Kasiyer plaka düzeltmesi")
    notes: Optional[str] = Field(None, max_length=200)
    print_receipt: bool = False
    payment_source: Optional[Literal["WEB_CASHIER", "DESKTOP_CASHIER", "EXIT_DESK", "KIOSK"]] = None
    collector_label: Optional[str] = Field(None, max_length=60)


class ExitLookupRequest(BaseModel):
    plate: str
    exit_image_path: Optional[str] = None


class PlateCorrection(BaseModel):
    plate_number: str


class ManualEntryRequest(BaseModel):
    plate: str
    allow_foreign: bool = False
    is_foreign_plate: Optional[bool] = None
    key_slot: Optional[str] = Field(None, max_length=30)
    notes: Optional[str] = Field(None, max_length=255)


class AssignSubstituteRequest(BaseModel):
    subscriber_id: int
    days: int = Field(0, ge=0, le=365)
    valid_until: Optional[date] = None
    notes: Optional[str] = Field(None, max_length=200)


class BarrierOpenRequest(BaseModel):
    plate_number: Optional[str] = None
    notes: Optional[str] = Field(None, max_length=200)


class SimulatePlateRequest(BaseModel):
    gate: Gate = "ENTRY"
    camera_role: Literal["FRONT", "REAR"] = "FRONT"
    plate: Optional[str] = Field(None, description="Örn: 34KKS01 (boşsa image_base64 üzerinde ANPR çalışır)")
    confidence: float = Field(0.99, ge=0, le=1)
    image_base64: Optional[str] = None
    ignore_cooldown: bool = False


# ----------------------------------------------------------------- parking
@router.get("/parking/active")
def active_sessions(q: Optional[str] = Query(None, description="Plaka arama")):
    return _wrap(_svc().active_sessions, q)


@router.get("/parking/stats")
def stats():
    return _wrap(_svc().stats)


@router.get("/parking/recent")
def recent(limit: int = Query(30, ge=1, le=200)):
    return _wrap(_svc().recent_events, limit)


@router.get("/parking/settings")
def public_settings():
    return settings.public_all()


@router.get("/parking/network")
def public_network_info():
    return server_control.get_network_summary(settings)


@router.get("/parking/qr")
def qr_matrix(text: str = Query(..., min_length=1, max_length=130)):
    try:
        mat = build_qr_matrix(text)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"text": text, "size": len(mat), "matrix": mat}


@router.get("/parking/qr.svg")
def qr_svg(text: str = Query(..., min_length=1, max_length=130), module_px: int = Query(8, ge=2, le=20)):
    try:
        svg = build_qr_svg(text, module_px=module_px)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return Response(content=svg, media_type="image/svg+xml")


@router.post("/parking/entry/manual")
def manual_entry(req: ManualEntryRequest):
    return _wrap(
        _svc().manual_entry,
        req.plate,
        allow_foreign=bool(req.allow_foreign or req.is_foreign_plate),
        key_slot=req.key_slot,
        notes=req.notes,
    )


@router.get("/parking/subscribers/quick")
def quick_subscribers():
    from datetime import date

    today = date.today()
    s = db.subscribers
    with db.get_engine().connect() as conn:
        rows = conn.execute(
            select(s.c.id, s.c.plate_number, s.c.owner_name, s.c.max_concurrent_vehicles)
            .where(
                and_(
                    s.c.is_active.is_(True),
                    s.c.start_date <= today,
                    or_(s.c.is_indefinite.is_(True), s.c.end_date >= today),
                )
            )
            .order_by(s.c.owner_name, s.c.plate_number)
        ).all()
    return [
        {
            "id": int(r.id),
            "plate_number": r.plate_number,
            "plate_display": format_plate(r.plate_number),
            "owner_name": r.owner_name or "",
            "max_concurrent_vehicles": int(r.max_concurrent_vehicles or 1),
        }
        for r in rows
    ]


@router.post("/parking/sessions/{session_id}/assign-substitute")
def assign_substitute(session_id: int, req: AssignSubstituteRequest):
    eff_days = req.days
    if req.valid_until is not None and eff_days == 0:
        eff_days = max(1, (req.valid_until - date.today()).days + 1)
    return _wrap(_svc().assign_substitute, session_id, req.subscriber_id, eff_days, req.notes)


@router.post("/parking/exit/lookup")
def exit_lookup(req: ExitLookupRequest):
    res = _wrap(_svc().exit_lookup, req.plate, req.exit_image_path)
    if isinstance(res, dict) and res.get("match") == "EXACT" and isinstance(res.get("preview"), dict):
        _svc().emit("DISPLAY_PREVIEW", res["preview"])
    return res


@router.get("/parking/sessions/{session_id}/preview")
def preview(session_id: int, exit_image_path: Optional[str] = None):
    res = _wrap(_svc().preview_session, session_id, exit_image_path)
    if isinstance(res, dict):
        _svc().emit("DISPLAY_PREVIEW", res)
    return res


def _maybe_print_receipt_async(session_id: int, force: bool = False) -> None:
    from core.parking_service import dispatch_receipt_print_async

    dispatch_receipt_print_async(session_id, force=force, printer_settings=settings)


@router.post("/parking/sessions/{session_id}/prepay")
def prepay(session_id: int, req: PrepayRequest):
    res = _wrap(
        _svc().prepay,
        session_id,
        req.method,
        paid_amount=req.paid_amount,
        plate_number=req.plate_number,
        notes=req.notes,
        payment_source=req.payment_source,
        collector_label=req.collector_label,
    )
    _maybe_print_receipt_async(session_id, force=req.print_receipt)
    return res


@router.post("/parking/sessions/{session_id}/checkout")
def checkout(session_id: int, req: CheckoutRequest):
    return _wrap(
        _svc().checkout,
        session_id,
        req.method,
        exit_time=req.exit_time,
        exit_image_path=req.exit_image_path,
        paid_amount=req.paid_amount,
        plate_number=req.plate_number,
        notes=req.notes,
        print_receipt=req.print_receipt,
        payment_source=req.payment_source,
        collector_label=req.collector_label,
    )


@router.patch("/parking/sessions/{session_id}")
def correct_plate(session_id: int, req: PlateCorrection):
    return _wrap(_svc().correct_plate, session_id, req.plate_number)


@router.post("/parking/sessions/{session_id}/cancel")
def cancel(session_id: int):
    return _wrap(_svc().cancel_session, session_id)


# ----------------------------------------------------------------- bariyer
@router.post("/barrier/{gate}/open")
def open_barrier(gate: Gate, req: BarrierOpenRequest | None = None):
    req = req or BarrierOpenRequest()
    return _wrap(_svc().manual_open, gate, req.plate_number, req.notes)


# ----------------------------------------------------------------- kamera
@router.get("/cameras/status")
def cameras_status():
    return {
        "cameras": ctx.cameras.status() if ctx.cameras else {},
        "anpr": ctx.anpr.info() if ctx.anpr else {},
        "relay": ctx.relay.mock_state if ctx.relay else {},
    }


@router.get("/cameras/{gate}/snapshot")
def snapshot(gate: CameraChannel):
    worker = ctx.cameras.get(gate) if ctx.cameras else None
    data = worker.latest_jpeg() if worker else None
    if not data:
        return Response(status_code=204)
    return Response(content=data, media_type="image/jpeg", headers={"Cache-Control": "no-store"})


@router.get("/cameras/{gate}/stream")
def stream(gate: CameraChannel, fps: float = Query(8, ge=1, le=25)):
    worker = ctx.cameras.get(gate) if ctx.cameras else None
    if worker is None:
        raise HTTPException(404, "Kamera bulunamadı")

    def gen():
        delay = 1.0 / fps
        while True:
            data = worker.latest_jpeg()
            if data:
                yield b"--frame\r\nContent-Type: image/jpeg\r\n\r\n" + data + b"\r\n"
            time.sleep(delay)

    return StreamingResponse(gen(), media_type="multipart/x-mixed-replace; boundary=frame")


# ----------------------------------------------------------------- test / simülasyon
@router.post("/test/simulate-plate", tags=["test"])
def simulate_plate(req: SimulatePlateRequest):
    """Kamera olmadan giriş/çıkış tetikler. `plate` verilirse doğrudan, yoksa görsel üzerinde ANPR."""
    image_bytes = None
    if req.image_base64:
        payload = req.image_base64.split(",", 1)[-1]
        try:
            image_bytes = base64.b64decode(payload)
        except (binascii.Error, ValueError) as exc:
            raise HTTPException(400, "image_base64 çözülemedi") from exc
    raw, conf = req.plate, req.confidence
    detected_cc: str | None = None
    if not raw:
        if not image_bytes:
            raise HTTPException(400, "plate veya image_base64 alanlarından biri zorunlu.")
        if ctx.anpr is None or not ctx.anpr.ocr_available:
            raise HTTPException(503, "OCR motoru yüklü değil; plate alanını doldurarak test edin.")
        read = ctx.anpr.read_image_bytes(image_bytes)
        if read is None:
            raise HTTPException(422, "Görselde geçerli bir plaka okunamadı.")
        raw, conf = read.raw_text, read.confidence
        detected_cc = getattr(read, "country_code", None)
    allow_foreign = settings.get("foreign_plate_lpr_enabled", "1") != "0"
    is_foreign = normalize_plate(raw) is None and (allow_foreign and normalize_foreign_plate(raw) is not None)
    if normalize_plate(raw) is None and not is_foreign:
        raise HTTPException(422, f"Geçersiz plaka formatı: {raw}")
    return _wrap(
        _svc().handle_detection, req.gate, raw, conf, image_bytes=image_bytes, source="SIMULATION",
        ignore_cooldown=req.ignore_cooldown, camera_role=req.camera_role, allow_foreign=is_foreign,
        country_code=detected_cc,
    )


@router.post("/test/simulate-image", tags=["test"])
async def simulate_image(gate: Gate = Form("ENTRY"), file: UploadFile = File(...), ignore_cooldown: bool = Form(False)):
    """Bir araç fotoğrafı yükleyip ANPR + giriş/çıkış akışını uçtan uca test eder."""
    data = await file.read()
    if ctx.anpr is None or not ctx.anpr.ocr_available:
        raise HTTPException(503, "OCR motoru yüklü değil (requirements-ai.txt kurulumu gerekli).")
    from starlette.concurrency import run_in_threadpool

    read = await run_in_threadpool(ctx.anpr.read_image_bytes, data)
    if read is None:
        raise HTTPException(422, "Görselde geçerli bir plaka okunamadı.")
    return await run_in_threadpool(
        _wrap, _svc().handle_detection, gate, read.raw_text, read.confidence,
        image_bytes=data, source="SIMULATION_IMAGE", ignore_cooldown=ignore_cooldown,
        allow_foreign=bool(getattr(read, "is_foreign", False)),
        country_code=getattr(read, "country_code", None),
    )


@router.post("/test/reset-cooldown", tags=["test"])
def reset_cooldown():
    _svc().reset_cooldown()
    return {"ok": True}
