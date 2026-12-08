"""Gelişmiş gelir, saatlik doluluk yoğunluğu, tarife kârlılığı ve vardiya analitik motoru.

Sadece SQLAlchemy Core kullanır; yeni tablo oluşturmaz ve hem SQLite WAL hem
MySQL 5.7+ / MariaDB ile tam uyumludur.
"""
from __future__ import annotations

import csv
import io
from datetime import date, datetime, time, timedelta
from typing import Any

from sqlalchemy import and_, func, or_, select

from core.parking_service import (
    PAYMENT_SOURCES,
    accumulate_portal_renewals,
    accumulate_source_breakdown,
    empty_source_breakdown,
    now_local,
    session_channel_slices,
)
from core.settings_store import settings
from database import db

PS = db.parking_sessions
SH = db.shifts
SO = db.service_orders
BL = db.barrier_logs

MAX_RANGE_DAYS = 366
WEEKDAY_LABELS_TR = ("Pzt", "Sal", "Çar", "Per", "Cum", "Cmt", "Paz")


def _f(val: Any) -> float:
    if val is None:
        return 0.0
    try:
        return round(float(val), 2)
    except (TypeError, ValueError):
        return 0.0


def _parse_date(raw: date | str | None) -> date | None:
    if raw is None:
        return None
    if isinstance(raw, datetime):
        return raw.date()
    if isinstance(raw, date):
        return raw
    txt = str(raw).strip()
    if not txt:
        return None
    try:
        return date.fromisoformat(txt[:10])
    except ValueError as exc:
        raise ValueError(f"Geçersiz tarih formatı (YYYY-MM-DD beklenir): {raw}") from exc


def parse_date_range(
    start_date: date | str | None = None,
    end_date: date | str | None = None,
) -> tuple[date, date]:
    """Tarih aralığını doğrular; varsayılan olarak son 7 günü (bugün dahil) döner."""
    s = _parse_date(start_date)
    e = _parse_date(end_date)
    today = now_local().date()
    if s is None and e is None:
        e = today
        s = e - timedelta(days=6)
    elif s is None:
        assert e is not None
        s = e - timedelta(days=6)
    elif e is None:
        e = today
    if s > e:
        raise ValueError("Başlangıç tarihi bitiş tarihinden büyük olamaz.")
    span = (e - s).days + 1
    if span > MAX_RANGE_DAYS:
        raise ValueError(f"Tarih aralığı en fazla {MAX_RANGE_DAYS} gün olabilir.")
    return s, e


def _delta_pct(current: float, previous: float) -> float:
    if abs(previous) < 1e-9:
        return 100.0 if current > 0 else 0.0
    return round(((current - previous) / abs(previous)) * 100.0, 1)


def _pct(part: float, whole: float) -> float:
    if whole <= 0:
        return 0.0
    return round((part / whole) * 100.0, 1)


def get_hourly_occupancy_and_flow(
    start_date: date | str | None = None,
    end_date: date | str | None = None,
) -> dict[str, Any]:
    """00:00 - 23:00 saatlik ortalama/zirve doluluk, akış ve hafta içi/sonu özeti."""
    s, e = parse_date_range(start_date, end_date)
    num_days = (e - s).days + 1
    range_start = datetime.combine(s, time.min)
    range_end = datetime.combine(e + timedelta(days=1), time.min)
    range_last_moment = range_end - timedelta(microseconds=1)
    now_ts = now_local()
    capacity = max(1, settings.get_int("total_capacity", 200))

    with db.get_engine().connect() as conn:
        rows = conn.execute(
            select(PS.c.entry_time, PS.c.exit_time, PS.c.status).where(
                and_(
                    PS.c.entry_time < range_end,
                    or_(PS.c.exit_time.is_(None), PS.c.exit_time >= range_start),
                )
            )
        ).all()

    total_slots = num_days * 24
    diff = [0] * (total_slots + 1)
    entries_by_hour = [0] * 24
    exits_by_hour = [0] * 24

    for entry_ts, exit_ts, status in rows:
        if entry_ts is None:
            continue

        if range_start <= entry_ts < range_end:
            entries_by_hour[entry_ts.hour] += 1

        if status == "COMPLETED" and exit_ts is not None and range_start <= exit_ts < range_end:
            exits_by_hour[exit_ts.hour] += 1

        eff_exit = exit_ts if exit_ts is not None else min(now_ts, range_last_moment)
        if eff_exit < range_start:
            continue

        s_start = entry_ts if entry_ts > range_start else range_start
        s_end = eff_exit if eff_exit < range_last_moment else range_last_moment
        if s_end < s_start:
            continue

        k_start = max(0, min(total_slots - 1, int((s_start - range_start).total_seconds() // 3600)))
        k_end = max(0, min(total_slots - 1, int((s_end - range_start).total_seconds() // 3600)))
        if k_start <= k_end:
            diff[k_start] += 1
            diff[k_end + 1] -= 1

    occ_matrix: list[list[int]] = [[0] * 24 for _ in range(num_days)]
    running = 0
    for idx in range(total_slots):
        running += diff[idx]
        d_idx, h_idx = divmod(idx, 24)
        occ_matrix[d_idx][h_idx] = max(0, running)

    hours: list[dict[str, Any]] = []
    for h in range(24):
        col = [occ_matrix[d][h] for d in range(num_days)]
        avg_occ = round(sum(col) / num_days, 2)
        peak_occ = max(col) if col else 0
        avg_en = round(entries_by_hour[h] / num_days, 2)
        avg_ex = round(exits_by_hour[h] / num_days, 2)
        hours.append(
            {
                "hour": h,
                "label": f"{h:02d}:00",
                "avg_occupancy": avg_occ,
                "peak_occupancy": int(peak_occ),
                "avg_entries": avg_en,
                "avg_exits": avg_ex,
                "entries_total": int(entries_by_hour[h]),
                "exits_total": int(exits_by_hour[h]),
                "occupancy_rate_pct": round(min(100.0, (avg_occ / capacity) * 100.0), 1),
                "peak_occupancy_rate_pct": round(min(100.0, (peak_occ / capacity) * 100.0), 1),
            }
        )

    peak_item = max(
        hours,
        key=lambda item: (item["peak_occupancy"], item["avg_occupancy"], -item["hour"]),
    )

    weekday_day_avgs: list[float] = []
    weekday_peaks: list[int] = []
    weekend_day_avgs: list[float] = []
    weekend_peaks: list[int] = []
    weekday_buckets: dict[int, list[tuple[float, int]]] = {w: [] for w in range(7)}

    for d in range(num_days):
        cur_day = s + timedelta(days=d)
        day_slots = occ_matrix[d]
        day_avg = sum(day_slots) / 24.0
        day_peak = max(day_slots) if day_slots else 0
        wd = cur_day.weekday()
        weekday_buckets[wd].append((day_avg, day_peak))
        if wd < 5:
            weekday_day_avgs.append(day_avg)
            weekday_peaks.append(day_peak)
        else:
            weekend_day_avgs.append(day_avg)
            weekend_peaks.append(day_peak)

    wd_avg = round(sum(weekday_day_avgs) / len(weekday_day_avgs), 2) if weekday_day_avgs else 0.0
    we_avg = round(sum(weekend_day_avgs) / len(weekend_day_avgs), 2) if weekend_day_avgs else 0.0
    wd_peak = max(weekday_peaks) if weekday_peaks else 0
    we_peak = max(weekend_peaks) if weekend_peaks else 0

    by_weekday: list[dict[str, Any]] = []
    for wd in range(7):
        items = weekday_buckets[wd]
        avg_w = round(sum(x[0] for x in items) / len(items), 2) if items else 0.0
        peak_w = max((x[1] for x in items), default=0)
        by_weekday.append(
            {
                "weekday": wd,
                "label": WEEKDAY_LABELS_TR[wd],
                "is_weekend": wd >= 5,
                "days_count": len(items),
                "avg_occupancy": avg_w,
                "occupancy_rate_pct": round(min(100.0, (avg_w / capacity) * 100.0), 1),
                "peak_occupancy": int(peak_w),
            }
        )

    return {
        "start_date": s.isoformat(),
        "end_date": e.isoformat(),
        "days": num_days,
        "capacity": capacity,
        "hours": hours,
        "peak_hour": {
            "hour": peak_item["hour"],
            "label": peak_item["label"],
            "peak_occupancy": peak_item["peak_occupancy"],
            "avg_occupancy": peak_item["avg_occupancy"],
            "occupancy_rate_pct": peak_item["peak_occupancy_rate_pct"],
        },
        "weekday_vs_weekend": {
            "weekday_days": len(weekday_day_avgs),
            "weekend_days": len(weekend_day_avgs),
            "weekday_avg_occupancy": wd_avg,
            "weekday_occupancy_rate_pct": round(min(100.0, (wd_avg / capacity) * 100.0), 1),
            "weekday_peak_occupancy": int(wd_peak),
            "weekend_avg_occupancy": we_avg,
            "weekend_occupancy_rate_pct": round(min(100.0, (we_avg / capacity) * 100.0), 1),
            "weekend_peak_occupancy": int(we_peak),
        },
        "by_weekday": by_weekday,
    }


def get_tariff_profitability(
    start_date: date | str | None = None,
    end_date: date | str | None = None,
) -> dict[str, Any]:
    """Gündüz/Gece tarife verimliliği, ek hizmet payı ve abone/saatlik oranlarını hesaplar."""
    s, e = parse_date_range(start_date, end_date)
    range_start = datetime.combine(s, time.min)
    range_end = datetime.combine(e + timedelta(days=1), time.min)
    payment_ts = func.coalesce(PS.c.exit_time, PS.c.paid_at)
    settled_cond = or_(PS.c.status == "COMPLETED", and_(PS.c.status == "ACTIVE", PS.c.paid_at.is_not(None)))

    with db.get_engine().connect() as conn:
        sess_rows = conn.execute(
            select(
                PS.c.duration_minutes,
                PS.c.day_minutes,
                PS.c.night_minutes,
                PS.c.day_fee,
                PS.c.night_fee,
                PS.c.calculated_fee,
                PS.c.service_fee,
                PS.c.paid_amount,
                PS.c.payment_method,
                PS.c.subscriber_id,
            ).where(and_(settled_cond, payment_ts >= range_start, payment_ts < range_end))
        ).all()

        svc_rows = conn.execute(
            select(
                SO.c.service_id,
                SO.c.service_name,
                SO.c.amount_due,
                SO.c.payment_status,
                SO.c.discount_type,
                SO.c.work_status,
            ).where(
                and_(
                    SO.c.created_at >= range_start,
                    SO.c.created_at < range_end,
                )
            )
        ).all()

    day_fee_total = 0.0
    night_fee_total = 0.0
    day_minutes_total = 0
    night_minutes_total = 0
    session_paid_total = 0.0
    session_exit_service_fee = 0.0
    total_stay_minutes = 0
    total_sessions = len(sess_rows)
    paid_sessions = 0
    subscriber_count = 0
    subscriber_revenue = 0.0
    casual_count = 0
    casual_revenue = 0.0

    for (
        dur_min,
        d_min,
        n_min,
        d_fee,
        n_fee,
        _calc_fee,
        srv_fee,
        paid_amt,
        pay_method,
        sub_id,
    ) in sess_rows:
        paid = _f(paid_amt)
        srv = _f(srv_fee)
        session_paid_total += paid
        session_exit_service_fee += min(paid, srv) if paid > 0 and srv > 0 else 0.0
        total_stay_minutes += max(0, int(dur_min or 0))

        day_minutes_total += max(0, int(d_min or 0))
        night_minutes_total += max(0, int(n_min or 0))
        day_fee_total += _f(d_fee)
        night_fee_total += _f(n_fee)

        if paid > 0:
            paid_sessions += 1

        is_sub = (sub_id is not None) or (str(pay_method or "").upper() == "SUBSCRIBER")
        if is_sub:
            subscriber_count += 1
            subscriber_revenue += paid
        else:
            casual_count += 1
            casual_revenue += paid

    day_fee_total = round(day_fee_total, 2)
    night_fee_total = round(night_fee_total, 2)
    day_hours = round(day_minutes_total / 60.0, 2)
    night_hours = round(night_minutes_total / 60.0, 2)
    day_hourly_yield = round(day_fee_total / (day_minutes_total / 60.0), 2) if day_minutes_total > 0 else 0.0
    night_hourly_yield = round(night_fee_total / (night_minutes_total / 60.0), 2) if night_minutes_total > 0 else 0.0

    service_buckets: dict[str, dict[str, Any]] = {}
    station_paid_total = 0.0
    exit_paid_total = 0.0
    for sid, sname, amt_due, pay_st, disc_type, _work_st in svc_rows:
        key = str(sname or f"Hizmet #{sid}")
        bucket = service_buckets.setdefault(
            key,
            {
                "service_id": int(sid or 0),
                "service_name": key,
                "count": 0,
                "revenue": 0.0,
                "station_paid_revenue": 0.0,
                "exit_paid_revenue": 0.0,
                "complimentary_count": 0,
            },
        )
        bucket["count"] += 1
        amt = _f(amt_due)
        st = str(pay_st or "").upper()
        if st == "PAID_AT_STATION":
            bucket["revenue"] = round(bucket["revenue"] + amt, 2)
            bucket["station_paid_revenue"] = round(bucket["station_paid_revenue"] + amt, 2)
            station_paid_total += amt
        elif st == "PAID_AT_EXIT":
            bucket["revenue"] = round(bucket["revenue"] + amt, 2)
            bucket["exit_paid_revenue"] = round(bucket["exit_paid_revenue"] + amt, 2)
            exit_paid_total += amt
        elif st == "WAIVED" or str(disc_type or "").upper() == "QUOTA_FREE":
            bucket["complimentary_count"] += 1

    station_paid_total = round(station_paid_total, 2)
    exit_paid_total = round(exit_paid_total, 2)
    session_paid_total = round(session_paid_total, 2)
    session_exit_service_fee = round(session_exit_service_fee, 2)

    # Çıkışta tahsil edilen hizmetler session.paid_amount içinde yer alır; çift sayımı önle.
    total_revenue = round(session_paid_total + station_paid_total, 2)
    services_total = round(max(station_paid_total + exit_paid_total, station_paid_total + session_exit_service_fee), 2)
    services_total = min(services_total, total_revenue) if total_revenue > 0 else 0.0
    parking_only_revenue = round(max(0.0, total_revenue - services_total), 2)
    services_share_pct = _pct(services_total, total_revenue)

    avg_ticket_value = round(session_paid_total / paid_sessions, 2) if paid_sessions > 0 else 0.0
    avg_stay_minutes = round(total_stay_minutes / total_sessions, 1) if total_sessions > 0 else 0.0

    service_items = sorted(service_buckets.values(), key=lambda x: (-x["revenue"], -x["count"], x["service_name"]))

    return {
        "start_date": s.isoformat(),
        "end_date": e.isoformat(),
        "total_revenue": total_revenue,
        "parking_only_revenue": parking_only_revenue,
        "services_share_pct": services_share_pct,
        "total_sessions": total_sessions,
        "paid_sessions": paid_sessions,
        "avg_ticket_value": avg_ticket_value,
        "avg_stay_minutes": avg_stay_minutes,
        "day_tariff": {
            "fee": day_fee_total,
            "minutes": day_minutes_total,
            "hours": day_hours,
            "hourly_yield": day_hourly_yield,
        },
        "night_tariff": {
            "fee": night_fee_total,
            "minutes": night_minutes_total,
            "hours": night_hours,
            "hourly_yield": night_hourly_yield,
        },
        "services_revenue": {
            "total": services_total,
            "station_paid_total": station_paid_total,
            "exit_paid_total": round(max(exit_paid_total, session_exit_service_fee), 2),
            "orders_count": len(svc_rows),
            "items": service_items,
        },
        "subscriber_vs_casual": {
            "subscriber_count": subscriber_count,
            "subscriber_revenue": round(subscriber_revenue, 2),
            "casual_count": casual_count,
            "casual_revenue": round(casual_revenue, 2),
            "total_count": total_sessions,
            "subscriber_pct": _pct(subscriber_count, total_sessions),
            "casual_pct": _pct(casual_count, total_sessions),
        },
    }


def get_shift_comparison(
    start_date: date | str | None = None,
    end_date: date | str | None = None,
    limit: int = 20,
) -> dict[str, Any]:
    """Vardiyaları kronolojik olarak kanallar (PAYMENT_SOURCES) ve manuel bariyer denetimiyle kıyaslar."""
    s, e = parse_date_range(start_date, end_date)
    range_start = datetime.combine(s, time.min)
    range_end = datetime.combine(e + timedelta(days=1), time.min)
    safe_limit = max(1, min(100, int(limit)))

    with db.get_engine().connect() as conn:
        shift_rows = conn.execute(
            select(SH)
            .where(
                and_(
                    SH.c.opened_at < range_end,
                    or_(SH.c.closed_at.is_(None), SH.c.closed_at >= range_start),
                )
            )
            .order_by(SH.c.opened_at.desc(), SH.c.id.desc())
            .limit(safe_limit)
        ).all()

        shift_rows = list(reversed(shift_rows))
        items: list[dict[str, Any]] = []
        agg_by_source = empty_source_breakdown()
        total_rev_all = 0.0
        total_manual_all = 0

        for sh in shift_rows:
            sid = int(sh.id)
            opened_at: datetime = sh.opened_at
            end_bound: datetime = sh.closed_at or now_local()

            sess_rows = conn.execute(
                select(
                    PS.c.status,
                    PS.c.paid_at,
                    PS.c.payment_method,
                    PS.c.paid_amount,
                    PS.c.service_fee,
                    PS.c.payment_source,
                    PS.c.prepay_amount,
                    PS.c.prepay_method,
                    PS.c.prepay_source,
                ).where(
                    and_(
                        PS.c.shift_id == sid,
                        or_(
                            PS.c.status == "COMPLETED",
                            and_(PS.c.status == "ACTIVE", PS.c.paid_at.is_not(None)),
                        ),
                    )
                )
            ).all()

            cash_total = 0.0
            pos_total = 0.0
            exit_srv_total = 0.0
            exits_count = 0
            by_source = empty_source_breakdown()

            for status, paid_at, method, paid, srv_fee, p_src, pre_amt, pre_m, pre_src in sess_rows:
                if status == "COMPLETED":
                    exits_count += 1
                amt = _f(paid)
                srv = _f(srv_fee)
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
                accumulate_source_breakdown(agg_by_source, slices)
                if slices:
                    for _s_src, s_method, s_amt in slices:
                        if s_method == "CASH":
                            cash_total += s_amt
                        elif s_method == "POS":
                            pos_total += s_amt
                    if amt > 0 and srv > 0:
                        exit_srv_total += min(amt, srv)
                elif str(method or "").upper() == "CASH":
                    cash_total += amt
                    exit_srv_total += min(amt, srv) if amt > 0 and srv > 0 else 0.0
                elif str(method or "").upper() == "POS":
                    pos_total += amt
                    exit_srv_total += min(amt, srv) if amt > 0 and srv > 0 else 0.0

            station_srv = conn.execute(
                select(func.coalesce(func.sum(SO.c.amount_due), 0)).where(
                    and_(
                        SO.c.payment_status == "PAID_AT_STATION",
                        SO.c.created_at >= opened_at,
                        SO.c.created_at <= end_bound,
                    )
                )
            ).scalar_one()
            station_srv_total = _f(station_srv)
            portal_amt, _portal_cnt, _ = accumulate_portal_renewals(conn, by_source, shift_id=sid)
            if portal_amt > 0:
                accumulate_portal_renewals(conn, agg_by_source, shift_id=sid)
                pos_total += portal_amt

            manual_opens = conn.execute(
                select(func.count())
                .select_from(BL)
                .where(
                    and_(
                        BL.c.trigger_source == "MANUAL_OVERRIDE",
                        BL.c.created_at >= opened_at,
                        BL.c.created_at <= end_bound,
                    )
                )
            ).scalar_one()
            manual_int = int(manual_opens or 0)

            cash_total = round(cash_total, 2)
            pos_total = round(pos_total, 2)
            services_total = round(exit_srv_total + station_srv_total, 2)
            total_revenue = round(cash_total + pos_total + station_srv_total, 2)
            parking_total = round(max(0.0, total_revenue - services_total), 2)
            duration_hours = round(max(0.01, (end_bound - opened_at).total_seconds() / 3600.0), 2)
            hourly_rate = round(total_revenue / duration_hours, 2)

            total_rev_all = round(total_rev_all + total_revenue, 2)
            total_manual_all += manual_int

            items.append(
                {
                    "shift_id": sid,
                    "operator_label": sh.operator_name,
                    "status": sh.status,
                    "opened_at": opened_at.isoformat(timespec="seconds"),
                    "closed_at": sh.closed_at.isoformat(timespec="seconds") if sh.closed_at else None,
                    "duration_hours": duration_hours,
                    "total_revenue": total_revenue,
                    "cash_total": cash_total,
                    "pos_total": pos_total,
                    "services_total": services_total,
                    "parking_total": parking_total,
                    "by_source": by_source,
                    "manual_barrier_opens": manual_int,
                    "hourly_revenue_rate": hourly_rate,
                    "exits_count": exits_count,
                }
            )

    return {
        "start_date": s.isoformat(),
        "end_date": e.isoformat(),
        "shifts": items,
        "totals": {
            "shift_count": len(items),
            "total_revenue": total_rev_all,
            "total_manual_opens": total_manual_all,
            "by_source": agg_by_source,
        },
    }


def get_analytics_summary(
    start_date: date | str | None = None,
    end_date: date | str | None = None,
) -> dict[str, Any]:
    """Özet KPI'lar (önceki dönem kıyaslamalı), saatlik doluluk, tarife ve vardiya verilerini döner."""
    s, e = parse_date_range(start_date, end_date)
    days = (e - s).days + 1
    prev_e = s - timedelta(days=1)
    prev_s = prev_e - timedelta(days=days - 1)

    hourly = get_hourly_occupancy_and_flow(s, e)
    tariffs = get_tariff_profitability(s, e)
    shifts = get_shift_comparison(s, e)

    prev_hourly = get_hourly_occupancy_and_flow(prev_s, prev_e)
    prev_tariffs = get_tariff_profitability(prev_s, prev_e)

    cur_rev = _f(tariffs["total_revenue"])
    prv_rev = _f(prev_tariffs["total_revenue"])
    cur_ticket = _f(tariffs["avg_ticket_value"])
    prv_ticket = _f(prev_tariffs["avg_ticket_value"])
    cur_peak_pct = float(hourly["peak_hour"]["occupancy_rate_pct"])
    prv_peak_pct = float(prev_hourly["peak_hour"]["occupancy_rate_pct"])
    cur_srv_pct = float(tariffs["services_share_pct"])
    prv_srv_pct = float(prev_tariffs["services_share_pct"])

    return {
        "period": {
            "start_date": s.isoformat(),
            "end_date": e.isoformat(),
            "days": days,
        },
        "previous_period": {
            "start_date": prev_s.isoformat(),
            "end_date": prev_e.isoformat(),
            "days": days,
        },
        "kpis": {
            "total_revenue": cur_rev,
            "total_revenue_prev": prv_rev,
            "total_revenue_delta_pct": _delta_pct(cur_rev, prv_rev),
            "avg_ticket_value": cur_ticket,
            "avg_ticket_value_prev": prv_ticket,
            "avg_ticket_value_delta_pct": _delta_pct(cur_ticket, prv_ticket),
            "peak_hour_label": hourly["peak_hour"]["label"],
            "peak_occupancy": hourly["peak_hour"]["peak_occupancy"],
            "peak_occupancy_rate_pct": cur_peak_pct,
            "peak_occupancy_rate_pct_prev": prv_peak_pct,
            "peak_occupancy_delta_pct": _delta_pct(cur_peak_pct, prv_peak_pct),
            "services_share_pct": cur_srv_pct,
            "services_share_pct_prev": prv_srv_pct,
            "services_share_delta_pct": round(cur_srv_pct - prv_srv_pct, 1),
            "services_total": _f(tariffs["services_revenue"]["total"]),
        },
        "hourly": hourly,
        "tariffs": tariffs,
        "shifts": shifts,
    }


def export_analytics_csv(
    start_date: date | str | None = None,
    end_date: date | str | None = None,
) -> bytes:
    """Seçilen aralığın KPI, tarife, saatlik doluluk ve kanal bazlı vardiya özetini UTF-8 BOM CSV olarak döner."""
    summary = get_analytics_summary(start_date, end_date)
    period = summary["period"]
    prev_period = summary["previous_period"]
    kpis = summary["kpis"]
    tariffs = summary["tariffs"]
    hourly = summary["hourly"]
    shifts = summary["shifts"]["shifts"]

    buf = io.StringIO()
    w = csv.writer(buf, delimiter=";", lineterminator="\n")

    w.writerow(["SMARTPARK LPR ANALİTİK RAPORU"])
    w.writerow(["Dönem", f"{period['start_date']} .. {period['end_date']} ({period['days']} gün)"])
    w.writerow(["Önceki Dönem", f"{prev_period['start_date']} .. {prev_period['end_date']}"])
    w.writerow([])

    w.writerow(["KPI ÖZETİ", "Bu Dönem", "Önceki Dönem", "Değişim (%)"])
    w.writerow(["Toplam Ciro (TL)", f"{kpis['total_revenue']:.2f}", f"{kpis['total_revenue_prev']:.2f}", f"{kpis['total_revenue_delta_pct']:+.1f}%"])
    w.writerow(["Araç Başı Ort. Gelir (TL)", f"{kpis['avg_ticket_value']:.2f}", f"{kpis['avg_ticket_value_prev']:.2f}", f"{kpis['avg_ticket_value_delta_pct']:+.1f}%"])
    w.writerow(["Zirve Doluluk Saati / Oranı (%)", f"{kpis['peak_hour_label']} (%{kpis['peak_occupancy_rate_pct']:.1f})", f"%{kpis['peak_occupancy_rate_pct_prev']:.1f}", f"{kpis['peak_occupancy_delta_pct']:+.1f}%"])
    w.writerow(["Ek Hizmet Ciro Payı (%)", f"%{kpis['services_share_pct']:.1f}", f"%{kpis['services_share_pct_prev']:.1f}", f"{kpis['services_share_delta_pct']:+.1f} puan"])
    w.writerow([])

    w.writerow(["TARİFE & EK HİZMET KÂRLILIĞI"])
    w.writerow(["Kalem", "Toplam Süre (Dakika)", "Gelir (TL)", "Saatlik Verimlilik (TL/sa)"])
    day_t = tariffs["day_tariff"]
    night_t = tariffs["night_tariff"]
    w.writerow(["Gündüz Tarifesi (DAY)", day_t["minutes"], f"{day_t['fee']:.2f}", f"{day_t['hourly_yield']:.2f}"])
    w.writerow(["Gece Tarifesi (NIGHT)", night_t["minutes"], f"{night_t['fee']:.2f}", f"{night_t['hourly_yield']:.2f}"])
    w.writerow(["Ek Hizmetler Toplamı", "-", f"{tariffs['services_revenue']['total']:.2f}", "-"])
    for item in tariffs["services_revenue"]["items"]:
        w.writerow([f"Hizmet: {item['service_name']} ({item['count']} adet)", "-", f"{item['revenue']:.2f}", "-"])
    w.writerow([])

    wd_we = hourly["weekday_vs_weekend"]
    w.writerow(["HAFTA İÇİ / HAFTA SONU DOLULUK ÖZETİ"])
    w.writerow(["Segment", "Gün Sayısı", "Ort. Araç", "Ort. Doluluk (%)", "Zirve Araç"])
    w.writerow(["Hafta İçi", wd_we["weekday_days"], f"{wd_we['weekday_avg_occupancy']:.2f}", f"%{wd_we['weekday_occupancy_rate_pct']:.1f}", wd_we["weekday_peak_occupancy"]])
    w.writerow(["Hafta Sonu", wd_we["weekend_days"], f"{wd_we['weekend_avg_occupancy']:.2f}", f"%{wd_we['weekend_occupancy_rate_pct']:.1f}", wd_we["weekend_peak_occupancy"]])
    w.writerow([])

    w.writerow(["SAATLİK DOLULUK YOĞUNLUĞU"])
    w.writerow(["Saat", "Ort. Doluluk", "Zirve Doluluk", "Doluluk (%)", "Ort. Giriş", "Ort. Çıkış"])
    for h in hourly["hours"]:
        w.writerow([
            h["label"],
            f"{h['avg_occupancy']:.2f}",
            h["peak_occupancy"],
            f"%{h['occupancy_rate_pct']:.1f}",
            f"{h['avg_entries']:.2f}",
            f"{h['avg_exits']:.2f}",
        ])
    w.writerow([])

    w.writerow(["VARDİYA & TAHSİLAT KANALI KARŞILAŞTIRMASI"])
    csv_channels = ("ONLINE_PORTAL", "KIOSK", "EXIT_DESK", "DESKTOP_CASHIER", "WEB_CASHIER")
    w.writerow([
        "Vardiya ID",
        "Operatör",
        "Durum",
        "Açılış",
        "Kapanış",
        "Süre (Saat)",
        "Toplam Ciro",
        "Nakit",
        "POS",
        "Ek Hizmet",
        "Saatlik Hız (TL/sa)",
        *csv_channels,
        "Manuel Bariyer",
    ])
    for sh in shifts:
        src = sh.get("by_source") or {}
        channel_vals = [f"{_f((src.get(s_name) or {}).get('total')):.2f}" for s_name in csv_channels]
        w.writerow([
            sh["shift_id"],
            sh["operator_label"],
            sh["status"],
            sh["opened_at"],
            sh["closed_at"] or "AÇIK",
            f"{sh['duration_hours']:.2f}",
            f"{sh['total_revenue']:.2f}",
            f"{sh['cash_total']:.2f}",
            f"{sh['pos_total']:.2f}",
            f"{sh['services_total']:.2f}",
            f"{sh['hourly_revenue_rate']:.2f}",
            *channel_vals,
            sh["manual_barrier_opens"],
        ])

    return ("\ufeff" + buf.getvalue()).encode("utf-8")
