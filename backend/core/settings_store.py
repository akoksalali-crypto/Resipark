"""system_settings tablosu için bellek içi önbellekli erişim katmanı."""
from __future__ import annotations

import threading
from typing import Callable

from sqlalchemy import insert, select, update

from database import db

SECRET_KEYS = frozenset({
    "admin_pin_hash",
    "sms_api_password",
    "wa_access_token",
    "kiosk_webhook_secret",
    "portal_webhook_secret",
    "portal_vpos_api_key",
})


class SettingsStore:
    def __init__(self) -> None:
        self._lock = threading.RLock()
        self._cache: dict[str, str] = {}
        self._listeners: list[Callable[[dict[str, str], dict[str, str]], None]] = []

    def load(self) -> None:
        with db.get_engine().connect() as conn:
            rows = conn.execute(select(db.system_settings)).all()
        with self._lock:
            self._cache = {r.setting_key: (r.setting_value or "") for r in rows}
            for k, v in db.DEFAULT_SETTINGS.items():
                self._cache.setdefault(k, v)

    def all(self) -> dict[str, str]:
        with self._lock:
            return dict(self._cache)

    def public_all(self) -> dict[str, str]:
        with self._lock:
            return {k: v for k, v in self._cache.items() if k not in SECRET_KEYS}

    def get(self, key: str, default: str = "") -> str:
        with self._lock:
            return self._cache.get(key, db.DEFAULT_SETTINGS.get(key, default))

    def get_int(self, key: str, default: int = 0) -> int:
        try:
            return int(float(self.get(key, str(default)).strip()))
        except (ValueError, AttributeError):
            return default

    def on_change(self, callback: Callable[[dict[str, str], dict[str, str]], None]) -> None:
        self._listeners.append(callback)

    def update(self, values: dict[str, str]) -> dict[str, str]:
        clean = {str(k).strip(): ("" if v is None else str(v).strip()) for k, v in values.items()}
        clean = {k: v for k, v in clean.items() if k}
        with db.get_engine().begin() as conn:
            existing = {r[0] for r in conn.execute(select(db.system_settings.c.setting_key))}
            for key, value in clean.items():
                if key in existing:
                    conn.execute(
                        update(db.system_settings)
                        .where(db.system_settings.c.setting_key == key)
                        .values(setting_value=value)
                    )
                else:
                    conn.execute(insert(db.system_settings).values(setting_key=key, setting_value=value))
        with self._lock:
            old = dict(self._cache)
            self._cache.update(clean)
            new = dict(self._cache)
        for cb in list(self._listeners):
            cb(old, new)
        return new


settings = SettingsStore()
