"""Resipark - FastAPI giriş noktası.

Çalıştırma:  python main.py   (veya start_backend.bat)
Swagger:     http://127.0.0.1:8001/docs
WebSocket:   ws://127.0.0.1:8001/ws
"""
from __future__ import annotations

import argparse
import asyncio
import logging
import multiprocessing
import os
import sys
from contextlib import asynccontextmanager
from logging.handlers import RotatingFileHandler
from pathlib import Path

import uvicorn
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles

sys.path.insert(0, str(Path(__file__).resolve().parent))

import config  # noqa: E402
from api import routes_admin, routes_analytics, routes_auth, routes_comms, routes_groups, routes_parking  # noqa: E402
from api.websocket import manager, router as ws_router  # noqa: E402
from core import edition_manager, server_control  # noqa: E402
from core.anpr_engine import anpr_engine  # noqa: E402
from core.camera_worker import CameraManager  # noqa: E402
from core.hardware_relay import RelayController  # noqa: E402
from core.maintenance import cleanup_old_captures  # noqa: E402
from core.parking_service import ParkingService  # noqa: E402
from core.settings_store import settings  # noqa: E402
from database import db  # noqa: E402
from state import ctx  # noqa: E402

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    datefmt="%H:%M:%S",
)
_file_handler = RotatingFileHandler(
    config.LOGS_DIR / "backend.log",
    maxBytes=5 * 1024 * 1024,
    backupCount=5,
    encoding="utf-8",
)
_file_handler.setFormatter(logging.Formatter("%(asctime)s [%(levelname)s] %(name)s: %(message)s", "%Y-%m-%d %H:%M:%S"))
logging.getLogger().addHandler(_file_handler)
logging.getLogger().addHandler(server_control.log_handler)
log = logging.getLogger("resipark")


def _hello() -> dict:
    data = {
        "version": config.APP_VERSION,
        "db_ok": ctx.db_ok,
        "db_error": ctx.db_error,
        "network": server_control.get_network_summary(settings if ctx.db_ok else None),
    }
    if ctx.service:
        data["stats"] = ctx.service.stats()
        data["settings"] = settings.public_all()
        data["demo"] = ctx.service.demo_status()
        data["pending_attention"] = ctx.service.get_pending_attention()
    else:
        data["demo"] = db.get_demo_state()
        data["pending_attention"] = None
    if ctx.cameras:
        data["cameras"] = ctx.cameras.status()
    if ctx.anpr:
        data["anpr"] = ctx.anpr.info()
    if ctx.relay:
        data["relay_io"] = ctx.relay.io_status()
    return data


CAMERA_KEYS = (
    ("ENTRY", "entry_rtsp_url"),
    ("ENTRY_REAR", "entry_rear_rtsp_url"),
    ("EXIT", "exit_rtsp_url"),
    ("EXIT_REAR", "exit_rear_rtsp_url"),
)

SIDE_CAMERA_KEYS = (
    ("SIDE_LEFT", "side_left_rtsp_url"),
    ("SIDE_RIGHT", "side_right_rtsp_url"),
)

SIDE_CAMERA_CHANNELS = frozenset({"SIDE_LEFT", "SIDE_RIGHT"})


def _build_camera_sources(cfg: dict) -> dict[str, str]:
    sources = {ch: (cfg.get(key) or "") for ch, key in CAMERA_KEYS}
    side_on = (cfg.get("side_cameras_enabled", "0") or "0") == "1"
    for ch, key in SIDE_CAMERA_KEYS:
        sources[ch] = (cfg.get(key) or "") if side_on else ""
    return sources


def _on_settings_changed(old: dict, new: dict) -> None:
    anpr_engine.allow_foreign_plates = new.get("foreign_plate_lpr_enabled", "1") != "0"
    if ctx.relay is not None:
        ctx.relay.wake_monitor()
    if ctx.cameras is None:
        return
    watch_keys = [k for _, k in CAMERA_KEYS] + [k for _, k in SIDE_CAMERA_KEYS] + ["side_cameras_enabled"]
    if any(old.get(k) != new.get(k) for k in watch_keys):
        ctx.cameras.update_sources(_build_camera_sources(new), snapshot_only_channels=SIDE_CAMERA_CHANNELS)


async def _status_broadcaster() -> None:
    while True:
        await asyncio.sleep(3)
        if ctx.cameras is not None:
            await manager.broadcast(
                "CAMERA_STATUS",
                {"cameras": ctx.cameras.status(), "anpr": ctx.anpr.info() if ctx.anpr else {}},
            )


@asynccontextmanager
async def lifespan(app: FastAPI):
    manager.bind_loop(asyncio.get_running_loop())
    manager.hello_provider = _hello
    server_control.set_log_broadcaster(lambda entry: manager.emit("SERVER_LOG", entry))
    try:
        await asyncio.get_running_loop().run_in_executor(None, db.init_db)
        settings.load()
        ctx.db_ok = True
    except Exception as exc:  # noqa: BLE001
        ctx.db_ok = False
        ctx.db_error = str(exc)
        log.error("VERİTABANI BAĞLANTISI KURULAMADI: %s", exc)
        log.error("Veritabanı dosya izinlerini ve backend/.env ayarlarını kontrol edin.")

    if ctx.db_ok:
        ctx.relay = RelayController(settings)
        ctx.service = ParkingService(settings, ctx.relay, manager.emit)
        ctx.anpr = anpr_engine
        anpr_engine.allow_foreign_plates = settings.get("foreign_plate_lpr_enabled", "1") != "0"
        anpr_engine.load_async()

        def on_plate(channel, read, frame, ignore_cooldown: bool = False):
            ch = channel.upper()
            gate = "ENTRY" if ch.startswith("ENTRY") else "EXIT"
            role = "REAR" if ch.endswith("_REAR") else "FRONT"
            ctx.service.handle_detection(
                gate,
                read.raw_text or read.plate,
                read.confidence,
                frame=frame,
                source="CAMERA",
                ignore_cooldown=ignore_cooldown,
                camera_role=role,
                allow_foreign=bool(getattr(read, "is_foreign", False)),
                country_code=getattr(read, "country_code", None),
            )

        ctx.cameras = CameraManager(anpr_engine, on_plate, lambda: settings.get("lpr_enabled", "1") != "0")
        ctx.cameras.start(_build_camera_sources(settings.all()), snapshot_only_channels=SIDE_CAMERA_CHANNELS)
        ctx.service.set_snapshot_provider(
            lambda ch: w.latest_jpeg() if (ctx.cameras and (w := ctx.cameras.get(ch)) is not None) else None
        )
        settings.on_change(_on_settings_changed)

        def _on_di_edge(ch: int) -> None:
            if ctx.service is None:
                return
            entry_btn = settings.get_int("di_entry_button_channel", 3)
            exit_btn = settings.get_int("di_exit_button_channel", 4)
            entry_sensor = settings.get_int("di_entry_barrier_sensor_channel", 5)
            if entry_btn and ch == entry_btn:
                log.info("[DI%d] Fiziksel giriş butonu algılandı", ch)
                note = f"Fiziksel giriş butonu (DI{ch})"
                if ctx.service.admit_pending_unregistered_entry(notes=note, trigger_barrier=True) is None:
                    ctx.service.open_barrier("ENTRY", "MANUAL_OVERRIDE", None, note)
            elif entry_sensor and ch == entry_sensor:
                log.info("[DI%d] Giriş bariyeri açıldı sensörü algılandı", ch)
                ctx.service.admit_pending_unregistered_entry(
                    notes=f"Bariyer açıldı (DI{ch} sensör) - kayıtsız araç kaydedildi",
                    trigger_barrier=False,
                )
            elif exit_btn and ch == exit_btn:
                log.info("[DI%d] Fiziksel çıkış butonu algılandı", ch)
                ctx.service.open_barrier("EXIT", "MANUAL_OVERRIDE", None, f"Fiziksel çıkış butonu (DI{ch})")

        ctx.relay.start_io_monitor(
            on_status_change=lambda st: manager.emit("RELAY_IO_STATUS", st),
            on_di_rising_edge=_on_di_edge,
        )
        retention = settings.get_int("capture_retention_days", 60)
        if retention > 0:
            asyncio.get_running_loop().run_in_executor(None, cleanup_old_captures, retention)
        log.info("Röle modu: %s", settings.get("relay_mode"))

    task = asyncio.create_task(_status_broadcaster())
    log.info("Resipark hazır -> http://%s:%d/docs", config.API_HOST, config.API_PORT)
    try:
        yield
    finally:
        task.cancel()
        await manager.close_all()
        if ctx.relay:
            ctx.relay.stop_io_monitor()
        if ctx.cameras:
            ctx.cameras.stop_all()


app = FastAPI(
    title="Resipark",
    version=config.APP_VERSION,
    description="Site & Rezidans Plaka Tanımalı Giriş-Çıkış Yönetim Sistemi",
    lifespan=lifespan,
)
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"], allow_headers=["*"])
app.include_router(routes_auth.router)
app.include_router(routes_parking.router)
app.include_router(routes_parking.root_router)
app.include_router(routes_admin.router)
app.include_router(routes_comms.sms_router)
app.include_router(routes_analytics.router)
app.include_router(routes_groups.router)
app.include_router(ws_router)
app.mount("/captures", StaticFiles(directory=str(config.CAPTURES_DIR)), name="captures")


@app.get("/api/health", tags=["system"])
def health():
    return {
        "status": "ok" if ctx.db_ok else "degraded",
        "version": config.APP_VERSION,
        "db_ok": ctx.db_ok,
        "db_error": ctx.db_error,
        "relay_mode": settings.get("relay_mode") if ctx.db_ok else None,
        "edition": edition_manager.get_edition_state(settings) if ctx.db_ok else None,
        "demo": ctx.service.demo_status() if ctx.service else db.get_demo_state(),
        "anpr": ctx.anpr.info() if ctx.anpr else None,
        "ws_clients": len(manager.active),
    }


def _ensure_stdio() -> None:
    """PyInstaller --noconsole modunda stdout/stderr None olabileceği için güvenli yönlendirme sağlar."""
    if sys.stdout is None:
        sys.stdout = open(os.devnull, "w", encoding="utf-8")
    if sys.stderr is None:
        sys.stderr = open(os.devnull, "w", encoding="utf-8")


def _apply_first_install_settings(
    receipt_header: str | None,
    capacity: str | None,
    edition: str | None = None,
) -> None:
    updates: dict[str, str] = {}
    ed_code = (edition or "").strip().upper()
    if ed_code in edition_manager.EDITION_PROFILES:
        updates["active_edition"] = ed_code
        updates.update(edition_manager.EDITION_PROFILES[ed_code]["features"])
    if receipt_header and receipt_header.strip():
        updates["receipt_header"] = receipt_header.strip()
    if capacity and capacity.strip():
        try:
            cap_val = max(1, int(capacity.strip()))
            updates["total_capacity"] = str(cap_val)
        except ValueError:
            pass
    if not updates:
        return
    settings.update(updates)


if __name__ == "__main__":
    multiprocessing.freeze_support()
    _ensure_stdio()

    parser = argparse.ArgumentParser(description="Resipark Backend")
    parser.add_argument("--version", action="store_true", help="Uygulama sürümünü yazdır ve çık")
    parser.add_argument("--init-db", action="store_true", help="Veritabanını/tabloları başlat/migre et ve çık")
    parser.add_argument("--first-install", action="store_true", help="İlk kurulum ayarlarını uygula")
    parser.add_argument("--edition", default="RESIDENCE", help="Paket profili (RESIDENCE)")
    parser.add_argument("--receipt-header", default="", help="İlk kurulum fiş başlığı")
    parser.add_argument("--capacity", default="", help="İlk kurulum otopark kapasitesi")
    parser.add_argument("--backup-db", default="", help="SQLite veritabanı yedeğini belirtilen klasöre al ve çık")
    parser.add_argument("--no-tray", action="store_true", help="Windows sistem tepsisi (tray) ikonunu devre dışı bırak")
    parser.add_argument("--wait-lock", action="store_true", help="Yeniden başlatmada önceki örneğin kapanmasını bekle")
    parser.add_argument("--quiet-dup", action="store_true", help="Sunucu zaten çalışıyorsa arayüz açmadan sessizce çık")
    args = parser.parse_args()

    if args.version:
        print(config.APP_VERSION)
        raise SystemExit(0)

    if args.backup_db:
        out = db.backup_sqlite_db(Path(args.backup_db))
        print(str(out) if out else "NO_DB")
        raise SystemExit(0)

    if args.init_db:
        db.init_db()
        if args.first_install:
            _apply_first_install_settings(args.receipt_header, args.capacity, args.edition)
        print("DB_READY")
        raise SystemExit(0)

    wait_sec = 8.0 if args.wait_lock else 0.0
    if not server_control.acquire_single_instance_lock(config.API_PORT, wait_seconds=wait_sec):
        log.info("Resipark sunucusu zaten çalışıyor (Port %d); ikinci örnek başlatılmadı.", config.API_PORT)
        if not args.wait_lock and not args.quiet_dup and not args.no_tray and os.getenv("SMARTPARK_TRAY", "1") != "0":
            try:
                from core.tray_icon import focus_existing_app_or_cashier

                focus_existing_app_or_cashier()
            except Exception:  # noqa: BLE001
                pass
        raise SystemExit(0)

    uv_cfg = uvicorn.Config(
        app,
        host=config.API_HOST,
        port=config.API_PORT,
        log_level="info",
        log_config=None,
        timeout_graceful_shutdown=2,
    )
    uv_server = uvicorn.Server(uv_cfg)
    server_control.bind_uvicorn_server(uv_server)

    tray = None
    if sys.platform.startswith("win") and not args.no_tray and os.getenv("SMARTPARK_TRAY", "1") != "0":
        try:
            from core.tray_icon import ServerTrayIcon

            def _tray_status() -> dict:
                active = None
                if ctx.db_ok and ctx.service is not None:
                    try:
                        active = len(ctx.service.active_sessions(limit=500))
                    except Exception:
                        active = None
                return {
                    "db_ok": ctx.db_ok,
                    "active_count": active,
                    "port": config.API_PORT,
                    "version": config.APP_VERSION,
                }

            tray = ServerTrayIcon(status_provider=_tray_status)
            tray.start()
        except Exception as exc:  # noqa: BLE001
            log.warning("Sistem tepsisi başlatılamadı: %s", exc)
            tray = None

    try:
        uv_server.run()
    finally:
        if tray is not None:
            tray.stop()
        server_control.release_single_instance_lock()
