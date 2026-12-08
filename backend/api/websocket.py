"""WebSocket yayın yöneticisi: arayüze anlık plaka / bariyer / kamera olayları.

Mesaj biçimi: {"type": "ENTRY_EVENT", "data": {...}, "timestamp": "2026-01-01T10:00:00"}

Olay tipleri:
  HELLO, ENTRY_EVENT, EXIT_EVENT, EXIT_PAYMENT_REQUIRED, EXIT_FUZZY_MATCH, EXIT_NO_MATCH,
  PLATE_IGNORED, BARRIER_EVENT, SESSIONS_CHANGED, SETTINGS_CHANGED, CAMERA_STATUS, PONG
"""
from __future__ import annotations

import asyncio
import json
import logging
from datetime import date, datetime
from decimal import Decimal
from typing import Any, Callable

from fastapi import APIRouter, WebSocket, WebSocketDisconnect

log = logging.getLogger("smartpark.ws")


def json_default(obj: Any):
    if isinstance(obj, Decimal):
        return float(obj)
    if isinstance(obj, (datetime, date)):
        return obj.isoformat()
    if isinstance(obj, bytes):
        return None
    return str(obj)


def dumps(payload: Any) -> str:
    return json.dumps(payload, default=json_default, ensure_ascii=False)


class ConnectionManager:
    def __init__(self) -> None:
        self.active: set[WebSocket] = set()
        self.loop: asyncio.AbstractEventLoop | None = None
        self.hello_provider: Callable[[], dict] | None = None

    def bind_loop(self, loop: asyncio.AbstractEventLoop) -> None:
        self.loop = loop

    async def connect(self, ws: WebSocket) -> None:
        await ws.accept()
        self.active.add(ws)
        log.info("WebSocket istemcisi bağlandı (toplam %d)", len(self.active))
        hello = {}
        if self.hello_provider:
            try:
                hello = await asyncio.get_running_loop().run_in_executor(None, self.hello_provider)
            except Exception as exc:  # noqa: BLE001
                hello = {"error": str(exc)}
        await ws.send_text(dumps(self._envelope("HELLO", hello)))

    def disconnect(self, ws: WebSocket) -> None:
        self.active.discard(ws)
        log.info("WebSocket istemcisi ayrıldı (toplam %d)", len(self.active))

    @staticmethod
    def _envelope(event_type: str, data: Any) -> dict:
        return {"type": event_type, "data": data, "timestamp": datetime.now().isoformat(timespec="seconds")}

    async def broadcast(self, event_type: str, data: Any) -> None:
        if not self.active:
            return
        message = dumps(self._envelope(event_type, data))
        dead = []
        for ws in list(self.active):
            try:
                await ws.send_text(message)
            except Exception:  # noqa: BLE001
                dead.append(ws)
        for ws in dead:
            self.active.discard(ws)

    def emit(self, event_type: str, data: Any) -> None:
        """Herhangi bir thread'den güvenle olay yayınlar."""
        if self.loop is None or self.loop.is_closed():
            return
        try:
            asyncio.run_coroutine_threadsafe(self.broadcast(event_type, data), self.loop)
        except RuntimeError:
            pass

    async def close_all(self) -> None:
        """Kapanışta tüm aktif WebSocket bağlantılarını hızlıca kapatır."""
        for ws in list(self.active):
            try:
                await ws.close(code=1001)
            except Exception:  # noqa: BLE001
                pass
        self.active.clear()

    def emit_close_all(self) -> None:
        if self.loop is None or self.loop.is_closed():
            return
        try:
            asyncio.run_coroutine_threadsafe(self.close_all(), self.loop)
        except RuntimeError:
            pass


manager = ConnectionManager()
router = APIRouter()


@router.websocket("/ws")
async def websocket_endpoint(ws: WebSocket) -> None:
    await manager.connect(ws)
    try:
        while True:
            msg = await ws.receive_text()
            if msg.strip().lower() in ("ping", '{"type":"ping"}'):
                await ws.send_text(dumps(manager._envelope("PONG", {})))
    except WebSocketDisconnect:
        pass
    except Exception:  # noqa: BLE001
        pass
    finally:
        manager.disconnect(ws)
