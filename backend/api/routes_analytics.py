"""Gelişmiş analitik raporlama API uç noktaları (Yönetici korumalı)."""
from __future__ import annotations

import io
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import StreamingResponse

from core import analytics_engine
from core.auth import require_admin

router = APIRouter(
    prefix="/api/analytics",
    tags=["analytics"],
    dependencies=[Depends(require_admin)],
)


def _handle(fn, *args, **kwargs):
    try:
        return fn(*args, **kwargs)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.get("/summary")
def analytics_summary(
    start_date: Optional[str] = Query(default=None, description="YYYY-MM-DD"),
    end_date: Optional[str] = Query(default=None, description="YYYY-MM-DD"),
):
    return _handle(analytics_engine.get_analytics_summary, start_date, end_date)


@router.get("/hourly")
def analytics_hourly(
    start_date: Optional[str] = Query(default=None, description="YYYY-MM-DD"),
    end_date: Optional[str] = Query(default=None, description="YYYY-MM-DD"),
):
    return _handle(analytics_engine.get_hourly_occupancy_and_flow, start_date, end_date)


@router.get("/tariffs")
def analytics_tariffs(
    start_date: Optional[str] = Query(default=None, description="YYYY-MM-DD"),
    end_date: Optional[str] = Query(default=None, description="YYYY-MM-DD"),
):
    return _handle(analytics_engine.get_tariff_profitability, start_date, end_date)


@router.get("/shifts")
def analytics_shifts(
    start_date: Optional[str] = Query(default=None, description="YYYY-MM-DD"),
    end_date: Optional[str] = Query(default=None, description="YYYY-MM-DD"),
    limit: int = Query(default=20, ge=1, le=100),
):
    return _handle(analytics_engine.get_shift_comparison, start_date, end_date, limit=limit)


@router.get("/export-csv")
def analytics_export_csv(
    start_date: Optional[str] = Query(default=None, description="YYYY-MM-DD"),
    end_date: Optional[str] = Query(default=None, description="YYYY-MM-DD"),
):
    try:
        s, e = analytics_engine.parse_date_range(start_date, end_date)
        data = analytics_engine.export_analytics_csv(s, e)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    return StreamingResponse(
        io.BytesIO(data),
        media_type="text/csv; charset=utf-8",
        headers={
            "Content-Disposition": f'attachment; filename="smartpark_analitik_{s.isoformat()}_{e.isoformat()}.csv"'
        },
    )
