"""Disk bakımı (fotoğraf arşiv temizliği), veritabanı yedekleme ve CSV dışa aktarım."""
from __future__ import annotations

import csv
import io
import json
import logging
import shutil
from datetime import date, datetime, time, timedelta
from decimal import Decimal
from pathlib import Path

from sqlalchemy import select

import config
from database import db

log = logging.getLogger("smartpark.maintenance")


def cleanup_old_captures(retention_days: int) -> dict:
    """`CAPTURES_DIR` altındaki YYYY-MM-DD klasörlerinden `retention_days` günden eskileri siler."""
    days = int(retention_days or 0)
    if days <= 0 or not config.CAPTURES_DIR.exists():
        return {"deleted_dirs": 0, "deleted_files": 0, "freed_bytes": 0}
    cutoff = date.today() - timedelta(days=days)
    deleted_dirs = 0
    deleted_files = 0
    freed_bytes = 0
    for child in list(config.CAPTURES_DIR.iterdir()):
        if not child.is_dir():
            continue
        try:
            folder_day = date.fromisoformat(child.name)
        except ValueError:
            continue
        if folder_day < cutoff:
            for f in child.rglob("*"):
                if f.is_file():
                    deleted_files += 1
                    try:
                        freed_bytes += f.stat().st_size
                    except OSError:
                        pass
            shutil.rmtree(child, ignore_errors=True)
            deleted_dirs += 1
    if deleted_dirs:
        log.info("Fotoğraf temizliği: %d klasör, %d dosya silindi (%d KB)",
                 deleted_dirs, deleted_files, freed_bytes // 1024)
    return {"deleted_dirs": deleted_dirs, "deleted_files": deleted_files, "freed_bytes": freed_bytes}


def _json_conv(v):
    if isinstance(v, Decimal):
        return float(v)
    if isinstance(v, (datetime, date, time)):
        return v.isoformat()
    return v


def create_database_backup(target_dir: str | None = None) -> dict:
    """Tüm tabloları offline taşınabilir JSON yedeği olarak diske yazar."""
    out_dir = Path(target_dir.strip()) if (target_dir and target_dir.strip()) else (config.STORAGE_DIR / "backups")
    out_dir.mkdir(parents=True, exist_ok=True)
    ts = datetime.now().strftime("%Y%m%d_%H%M%S")
    out_file = out_dir / f"smartpark_backup_{ts}.json"

    snapshot: dict[str, list[dict]] = {}
    counts: dict[str, int] = {}
    with db.get_engine().connect() as conn:
        for tbl in db.metadata.sorted_tables:
            rows = conn.execute(select(tbl)).mappings().all()
            if tbl.name == "system_settings":
                rows_clean = [
                    {k: ("***" if r["setting_key"] in ("admin_pin_hash", "sms_api_password") else _json_conv(v))
                     for k, v in r.items()}
                    for r in rows
                ]
            else:
                rows_clean = [{k: _json_conv(v) for k, v in r.items()} for r in rows]
            snapshot[tbl.name] = rows_clean
            counts[tbl.name] = len(rows_clean)

    payload = {
        "created_at": datetime.now().isoformat(timespec="seconds"),
        "version": config.APP_VERSION,
        "counts": counts,
        "tables": snapshot,
    }
    out_file.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    size = out_file.stat().st_size
    log.info("Veritabanı yedeği alındı: %s (%d byte)", out_file, size)
    return {"path": str(out_file), "size_bytes": size, "counts": counts}


def export_csv(headers: list[str], rows: list[list]) -> bytes:
    """Türkçe Excel uyumlu UTF-8 BOM'lu CSV baytları üretir."""
    buf = io.StringIO()
    writer = csv.writer(buf, delimiter=";")
    writer.writerow(headers)
    writer.writerows(rows)
    return ("\ufeff" + buf.getvalue()).encode("utf-8")
