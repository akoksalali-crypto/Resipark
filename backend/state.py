"""Uygulama genelinde paylaşılan servis örnekleri (main.py lifespan içinde doldurulur)."""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from core.anpr_engine import ANPREngine
    from core.camera_worker import CameraManager
    from core.hardware_relay import RelayController
    from core.parking_service import ParkingService


@dataclass
class AppContext:
    service: "ParkingService | None" = None
    relay: "RelayController | None" = None
    cameras: "CameraManager | None" = None
    anpr: "ANPREngine | None" = None
    db_ok: bool = False
    db_error: str = ""
    extra: dict = field(default_factory=dict)


ctx = AppContext()
