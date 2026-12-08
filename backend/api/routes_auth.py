"""Yönetici PIN doğrulama, oturum kilitleme ve PIN değiştirme uç noktaları."""
from __future__ import annotations

from typing import Optional

from fastapi import APIRouter, Depends, Header, HTTPException
from pydantic import BaseModel, Field

from core import auth
from core.settings_store import settings

router = APIRouter(prefix="/api/auth", tags=["auth"])


class PinVerifyRequest(BaseModel):
    pin: str = Field(..., min_length=1, max_length=32)


class PinChangeRequest(BaseModel):
    current_pin: str = Field(..., min_length=1, max_length=32)
    new_pin: str = Field(..., min_length=4, max_length=12)


@router.post("/verify-pin")
def verify_pin(req: PinVerifyRequest):
    valid, is_master = auth.verify_pin(req.pin)
    if not valid:
        raise HTTPException(401, "Hatalı PIN kodu.")
    return auth.issue_token(is_master)


@router.post("/logout")
def logout(x_admin_token: Optional[str] = Header(default=None, alias="X-Admin-Token")):
    auth.revoke_token(x_admin_token)
    return {"ok": True}


@router.get("/status")
def status(x_admin_token: Optional[str] = Header(default=None, alias="X-Admin-Token")):
    valid, is_master = auth.validate_token(x_admin_token)
    return {
        "unlocked": valid,
        "is_master": is_master,
        "custom_pin_set": bool(settings.get("admin_pin_hash", "")),
    }


@router.post("/change-pin")
def change_pin(req: PinChangeRequest, _admin: dict = Depends(auth.require_admin)):
    auth.change_pin(req.current_pin, req.new_pin)
    return {
        "ok": True,
        "message": "Yönetici PIN güncellendi. Master PIN her zaman geçerlidir.",
    }
