"""Hedef kitle paket profilleri (Edition Switcher) ve özellik bayrağı yönetimi."""
from __future__ import annotations

from typing import Any, Callable

from fastapi import HTTPException

from core.settings_store import SettingsStore, settings as default_settings_store
from database import db

FEATURE_KEYS = (
    "feature_paid_tariffs",
    "feature_kiosk",
    "feature_pool_quotas",
    "feature_guest_passes",
    "feature_valet",
    "feature_wash",
)

EDITION_PROFILES: dict[str, dict[str, Any]] = {
    "RESIDENCE": {
        "label": "Site & Rezidans",
        "short_label": "SİTE / REZİDANS",
        "description": "Daire bazlı araç havuz kotası, blok/bariyer kontrolü ve sakin misafir kartı.",
        "features": {
            "feature_paid_tariffs": "false",
            "feature_kiosk": "false",
            "feature_pool_quotas": "true",
            "feature_guest_passes": "true",
            "feature_valet": "false",
            "feature_wash": "false",
        },
    },
}


def parse_bool_flag(raw: Any, default: bool = True) -> bool:
    if raw is None:
        return default
    if isinstance(raw, bool):
        return raw
    txt = str(raw).strip().lower()
    if txt in ("true", "1", "yes", "on", "evet"):
        return True
    if txt in ("false", "0", "no", "off", "hayir", "hayır"):
        return False
    return default


def bool_to_setting(val: Any) -> str:
    return "true" if parse_bool_flag(val, False) else "false"


def is_feature_enabled(settings_store: SettingsStore, key: str, default: bool = True) -> bool:
    return parse_bool_flag(settings_store.get(key, "true" if default else "false"), default)


def active_edition_code(settings_store: SettingsStore) -> str:
    code = (settings_store.get("active_edition", "RESIDENCE") or "RESIDENCE").strip().upper()
    return code if code in EDITION_PROFILES else "RESIDENCE"


def get_edition_state(settings_store: SettingsStore) -> dict[str, Any]:
    code = active_edition_code(settings_store)
    meta = EDITION_PROFILES[code]
    features = {
        k: parse_bool_flag(settings_store.get(k, meta["features"][k]), meta["features"][k] == "true")
        for k in FEATURE_KEYS
    }
    return {
        "active_edition": code,
        "edition_label": meta["label"],
        "short_label": meta["short_label"],
        "features": features,
        "profiles": [
            {
                "code": pcode,
                "label": info["label"],
                "short_label": info["short_label"],
                "description": info["description"],
                "features": {k: (v == "true") for k, v in info["features"].items()},
            }
            for pcode, info in EDITION_PROFILES.items()
        ],
    }


def apply_edition(
    settings_store: SettingsStore,
    edition: str,
    overrides: dict[str, bool] | None = None,
) -> dict[str, Any]:
    code = (edition or "").strip().upper()
    if code not in EDITION_PROFILES:
        raise ValueError(f"Geçersiz paket profili: {edition}. Seçenekler: {', '.join(db.EDITIONS)}")
    updates: dict[str, str] = {
        "active_edition": code,
        **EDITION_PROFILES[code]["features"],
    }
    if overrides:
        for k, v in overrides.items():
            if k in FEATURE_KEYS:
                updates[k] = bool_to_setting(v)
    settings_store.update(updates)
    return get_edition_state(settings_store)


def require_feature(feature_key: str, label: str = "") -> Callable[[], None]:
    """Aktif paket profilinde kapalı olan modül uç noktalarını 403 ile korur."""

    def _checker() -> None:
        code = active_edition_code(default_settings_store)
        default_flag = EDITION_PROFILES[code]["features"].get(feature_key, "true") == "true"
        if not is_feature_enabled(default_settings_store, feature_key, default=default_flag):
            title = label or feature_key
            raise HTTPException(
                status_code=403,
                detail=f"Bu modül aktif paket profilinde kapalı ({title}).",
            )

    return _checker
