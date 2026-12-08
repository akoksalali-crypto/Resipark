"""Yönetici PIN doğrulama, değiştirme ve oturum token yönetimi.

Kurallar:
- `MASTER_ADMIN_PIN` (varsayılan 2411) her zaman geçerlidir; özel PIN değiştirilse bile
  Master PIN ile yönetim ekranları ve PIN sıfırlama erişilebilir kalır.
- Özel PIN PBKDF2-HMAC-SHA256 + rastgele tuz (salt) ile `system_settings.admin_pin_hash`
  içinde saklanır.
"""
from __future__ import annotations

import hashlib
import hmac
import re
import secrets
import threading
import time
from typing import Optional

from fastapi import Header, HTTPException

import config
from core.settings_store import settings

_PIN_PATTERN = re.compile(r"^\d{4,12}$")
_HASH_ITERATIONS = 120_000

_tokens_lock = threading.Lock()
# token -> (expires_at_monotonic, is_master)
_tokens: dict[str, tuple[float, bool]] = {}


def hash_pin(pin: str) -> str:
    salt = secrets.token_bytes(16)
    digest = hashlib.pbkdf2_hmac("sha256", pin.encode("utf-8"), salt, _HASH_ITERATIONS)
    return f"pbkdf2_sha256${_HASH_ITERATIONS}${salt.hex()}${digest.hex()}"


def verify_pin_hash(pin: str, stored: str) -> bool:
    if not stored:
        return False
    try:
        algo, iters_s, salt_hex, hash_hex = stored.split("$", 3)
        if algo != "pbkdf2_sha256":
            return False
        digest = hashlib.pbkdf2_hmac(
            "sha256",
            pin.encode("utf-8"),
            bytes.fromhex(salt_hex),
            int(iters_s),
        )
        return hmac.compare_digest(digest.hex(), hash_hex)
    except (ValueError, TypeError):
        return False


def verify_pin(pin: str) -> tuple[bool, bool]:
    """(geçerli_mi, master_mı) döndürür."""
    cleaned = (pin or "").strip()
    if not cleaned:
        return False, False
    if config.MASTER_ADMIN_PIN and hmac.compare_digest(cleaned, config.MASTER_ADMIN_PIN):
        return True, True
    stored_hash = settings.get("admin_pin_hash", "")
    if stored_hash and verify_pin_hash(cleaned, stored_hash):
        return True, False
    return False, False


def change_pin(current_pin: str, new_pin: str) -> None:
    valid, _ = verify_pin(current_pin)
    if not valid:
        raise HTTPException(401, "Mevcut PIN hatalı.")
    cleaned_new = (new_pin or "").strip()
    if not _PIN_PATTERN.match(cleaned_new):
        raise HTTPException(400, "Yeni PIN 4 ile 12 arasında rakam olmalıdır.")
    settings.update({"admin_pin_hash": hash_pin(cleaned_new)})


def _prune_expired(now: float) -> None:
    expired = [tok for tok, (exp, _) in _tokens.items() if exp <= now]
    for tok in expired:
        _tokens.pop(tok, None)


def issue_token(is_master: bool) -> dict:
    token = secrets.token_urlsafe(32)
    ttl = max(60, config.ADMIN_TOKEN_TTL_SECONDS)
    now = time.monotonic()
    with _tokens_lock:
        _prune_expired(now)
        _tokens[token] = (now + ttl, is_master)
    return {
        "token": token,
        "is_master": is_master,
        "expires_in_seconds": ttl,
    }


def validate_token(token: Optional[str]) -> tuple[bool, bool]:
    if not token:
        return False, False
    now = time.monotonic()
    ttl = max(60, config.ADMIN_TOKEN_TTL_SECONDS)
    with _tokens_lock:
        _prune_expired(now)
        entry = _tokens.get(token)
        if entry is None:
            return False, False
        _, is_master = entry
        _tokens[token] = (now + ttl, is_master)
        return True, is_master


def revoke_token(token: Optional[str]) -> None:
    if not token:
        return
    with _tokens_lock:
        _tokens.pop(token, None)


def clear_tokens() -> None:
    with _tokens_lock:
        _tokens.clear()


def require_admin(
    x_admin_token: Optional[str] = Header(default=None, alias="X-Admin-Token"),
    x_admin_pin: Optional[str] = Header(default=None, alias="X-Admin-Pin"),
) -> dict:
    valid_tok, is_master = validate_token(x_admin_token)
    if valid_tok:
        return {"is_master": is_master}
    if x_admin_pin:
        valid_pin, pin_master = verify_pin(x_admin_pin)
        if valid_pin:
            return {"is_master": pin_master}
    raise HTTPException(401, "Yönetici PIN doğrulaması gerekli.")
