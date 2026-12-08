"""Soyut ÖKC / POS ödeme geçidi adaptörleri (MOCK_POS, TSM_REST, GMP3_SERIAL).

İleride Ingenico / Beko / Hugin (GMP3 seri port) veya Pavo / inPOS (TSM REST)
terminalleri yalnızca bu katman üzerinden sisteme bağlanır.
"""
from __future__ import annotations

import json
import logging
import threading
import urllib.error
import urllib.request
from abc import ABC, abstractmethod
from decimal import Decimal
from typing import Any, Callable

from core.settings_store import settings

log = logging.getLogger("smartpark.pos_gateway")


class PosGatewayAdapter(ABC):
    """Tüm POS / ÖKC adaptörlerinin uyması gereken soyut arayüz."""

    @abstractmethod
    def initiate(
        self,
        tx_id: str,
        amount: Decimal,
        plate: str,
        tax_id: str | None = None,
        *,
        on_auto_result: Callable[[str, str, str | None, str | None], None] | None = None,
    ) -> dict[str, Any]:
        """Ödeme talebini POS terminaline iletir."""

    @abstractmethod
    def abort(self, tx_id: str) -> dict[str, Any]:
        """Bekleyen POS işlemini iptal eder."""


class MockPosAdapter(PosGatewayAdapter):
    """Test ve demo amaçlı dahili POS simülatörü."""

    def __init__(self, auto_approve_sec: float = 0.0) -> None:
        self.auto_approve_sec = max(0.0, float(auto_approve_sec or 0.0))

    def initiate(
        self,
        tx_id: str,
        amount: Decimal,
        plate: str,
        tax_id: str | None = None,
        *,
        on_auto_result: Callable[[str, str, str | None, str | None], None] | None = None,
    ) -> dict[str, Any]:
        log.info("MOCK_POS başlatıldı: tx=%s plate=%s amount=%.2f tax=%s", tx_id, plate, float(amount), tax_id or "-")
        if self.auto_approve_sec > 0 and on_auto_result is not None:
            t = threading.Timer(
                self.auto_approve_sec,
                on_auto_result,
                args=(tx_id, "APPROVED", f"MOCK{tx_id[-6:].upper()}", "0001"),
            )
            t.daemon = True
            t.start()
        return {"accepted": True, "provider": "MOCK_POS", "status": "WAITING_FOR_CARD"}

    def abort(self, tx_id: str) -> dict[str, Any]:
        log.info("MOCK_POS iptal edildi: tx=%s", tx_id)
        return {"aborted": True, "provider": "MOCK_POS"}


class TsmRestAdapter(PosGatewayAdapter):
    """Pavo / inPOS vb. ağ tabanlı TSM REST API POS terminal adaptörü."""

    def __init__(self, endpoint: str) -> None:
        raw = (endpoint or "").strip()
        if raw and not raw.startswith(("http://", "https://")):
            raw = f"http://{raw}"
        self.endpoint = raw.rstrip("/")

    def initiate(
        self,
        tx_id: str,
        amount: Decimal,
        plate: str,
        tax_id: str | None = None,
        *,
        on_auto_result: Callable[[str, str, str | None, str | None], None] | None = None,
    ) -> dict[str, Any]:
        if not self.endpoint:
            return {"accepted": False, "provider": "TSM_REST", "error": "POS REST uç noktası tanımlı değil"}
        url = self.endpoint if self.endpoint.endswith("/sale") else f"{self.endpoint}/sale"
        payload = {
            "tx_id": tx_id,
            "amount": float(amount),
            "currency": "TRY",
            "plate": plate,
            "tax_id": tax_id,
        }
        req = urllib.request.Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=8) as resp:
                body = resp.read().decode("utf-8", errors="ignore")
                return {"accepted": 200 <= getattr(resp, "status", 200) < 300, "provider": "TSM_REST", "raw": body[:500]}
        except urllib.error.HTTPError as exc:
            err_body = exc.read().decode("utf-8", errors="ignore")
            return {"accepted": False, "provider": "TSM_REST", "error": f"TSM HTTP {exc.code}: {err_body[:160]}"}
        except Exception as exc:
            return {"accepted": False, "provider": "TSM_REST", "error": f"TSM bağlantı hatası: {exc}"}

    def abort(self, tx_id: str) -> dict[str, Any]:
        if not self.endpoint:
            return {"aborted": False, "provider": "TSM_REST", "error": "POS REST uç noktası tanımlı değil"}
        url = f"{self.endpoint}/abort"
        req = urllib.request.Request(
            url,
            data=json.dumps({"tx_id": tx_id}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return {"aborted": 200 <= getattr(resp, "status", 200) < 300, "provider": "TSM_REST"}
        except Exception as exc:
            return {"aborted": False, "provider": "TSM_REST", "error": str(exc)}


class Gmp3SerialAdapter(PosGatewayAdapter):
    """Ingenico / Beko / Hugin ÖKC seri port (GMP3) çerçeve adaptörü."""

    def __init__(self, port: str, baudrate: int = 115200) -> None:
        self.port = (port or "").strip()
        self.baudrate = baudrate

    @staticmethod
    def _build_gmp3_frame(cmd: str, body: dict[str, Any]) -> bytes:
        payload = json.dumps({"cmd": cmd, **body}, ensure_ascii=True).encode("ascii")
        lrc = 0
        for b in payload:
            lrc ^= b
        return b"\x02" + payload + b"\x03" + bytes([lrc])

    def initiate(
        self,
        tx_id: str,
        amount: Decimal,
        plate: str,
        tax_id: str | None = None,
        *,
        on_auto_result: Callable[[str, str, str | None, str | None], None] | None = None,
    ) -> dict[str, Any]:
        if not self.port:
            return {"accepted": False, "provider": "GMP3_SERIAL", "error": "GMP3 COM portu tanımlı değil"}
        try:
            import serial  # type: ignore
        except ImportError:
            return {"accepted": False, "provider": "GMP3_SERIAL", "error": "pyserial modülü yüklü değil"}
        frame = self._build_gmp3_frame(
            "SALE",
            {"tx_id": tx_id, "amount_kurus": int(round(float(amount) * 100)), "plate": plate, "tax_id": tax_id},
        )
        try:
            with serial.Serial(self.port, self.baudrate, timeout=2) as ser:
                ser.write(frame)
            return {"accepted": True, "provider": "GMP3_SERIAL", "port": self.port}
        except Exception as exc:
            return {"accepted": False, "provider": "GMP3_SERIAL", "error": f"GMP3 seri port hatası: {exc}"}

    def abort(self, tx_id: str) -> dict[str, Any]:
        if not self.port:
            return {"aborted": False, "provider": "GMP3_SERIAL", "error": "GMP3 COM portu tanımlı değil"}
        try:
            import serial  # type: ignore
        except ImportError:
            return {"aborted": False, "provider": "GMP3_SERIAL", "error": "pyserial modülü yüklü değil"}
        frame = self._build_gmp3_frame("ABORT", {"tx_id": tx_id})
        try:
            with serial.Serial(self.port, self.baudrate, timeout=1.5) as ser:
                ser.write(frame)
            return {"aborted": True, "provider": "GMP3_SERIAL"}
        except Exception as exc:
            return {"aborted": False, "provider": "GMP3_SERIAL", "error": str(exc)}


def get_adapter(provider_mode: str | None = None, *, auto_approve_sec: float = 0.0) -> PosGatewayAdapter:
    mode = (provider_mode or settings.get("pos_provider_mode", "MOCK_POS") or "MOCK_POS").strip().upper()
    endpoint = settings.get("pos_endpoint_or_port", "127.0.0.1:9100").strip()
    if mode == "TSM_REST":
        return TsmRestAdapter(endpoint)
    if mode == "GMP3_SERIAL":
        return Gmp3SerialAdapter(endpoint)
    return MockPosAdapter(auto_approve_sec=auto_approve_sec)


def initiate_pos_payment(
    tx_id: str,
    amount: Decimal,
    plate: str,
    tax_id: str | None = None,
    *,
    provider_mode: str | None = None,
    auto_approve_sec: float = 0.0,
    on_auto_result: Callable[[str, str, str | None, str | None], None] | None = None,
) -> dict[str, Any]:
    adapter = get_adapter(provider_mode, auto_approve_sec=auto_approve_sec)
    return adapter.initiate(tx_id, amount, plate, tax_id, on_auto_result=on_auto_result)


def abort_pos_payment(tx_id: str, *, provider_mode: str | None = None) -> dict[str, Any]:
    adapter = get_adapter(provider_mode)
    return adapter.abort(tx_id)


def initiate_online_subscription_payment(
    tx_id: str,
    amount: Decimal,
    plate: str,
    subscriber_name: str,
    phone: str,
    return_url: str,
    *,
    provider_mode: str | None = None,
) -> dict[str, Any]:
    """Online abone portalı (Sanal POS / 3D Secure) ödeme oturumu başlatır."""
    raw_mode = provider_mode or settings.get("portal_virtual_pos_mode", "MOCK_POS") or "MOCK_POS"
    mode = raw_mode.strip().upper()
    if mode in ("MOCK_POS", "MOCK", ""):
        log.info("ONLINE MOCK_POS başlatıldı: tx=%s plate=%s amount=%.2f", tx_id, plate, float(amount))
        return {
            "accepted": True,
            "provider": "MOCK_POS",
            "provider_mode": "MOCK_POS",
            "checkout_url": f"/portal/mock-3ds/{tx_id}",
            "payment_token": tx_id,
            "requires_3ds": True,
        }

    if mode not in ("IYZICO_REST", "PAYTR_REST", "CUSTOM_WEBHOOK", "ONLINE_VIRTUAL_POS"):
        return {
            "accepted": False,
            "provider": mode,
            "provider_mode": mode,
            "error": f"Desteklenmeyen sanal POS modu: {mode}",
        }

    endpoint = settings.get("portal_vpos_endpoint", "").strip()
    api_key = settings.get("portal_vpos_api_key", "").strip()
    if not endpoint:
        return {
            "accepted": False,
            "provider": mode,
            "provider_mode": "ONLINE_VIRTUAL_POS",
            "error": f"{mode} sanal POS uç noktası tanımlı değil.",
        }

    payload = {
        "tx_id": tx_id,
        "amount": float(amount),
        "currency": "TRY",
        "plate": plate,
        "subscriber_name": subscriber_name,
        "phone": phone,
        "return_url": return_url,
        "provider": mode,
    }
    headers = {"Content-Type": "application/json"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"
    req = urllib.request.Request(
        endpoint,
        data=json.dumps(payload).encode("utf-8"),
        headers=headers,
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            raw_body = resp.read().decode("utf-8", errors="ignore")
            parsed = json.loads(raw_body) if raw_body.strip().startswith("{") else {}
            checkout_url = parsed.get("checkout_url") or parsed.get("paymentPageUrl") or return_url
            return {
                "accepted": True,
                "provider": mode,
                "provider_mode": "ONLINE_VIRTUAL_POS",
                "checkout_url": checkout_url,
                "payment_token": parsed.get("token") or parsed.get("payment_token") or tx_id,
                "requires_3ds": True,
                "raw": parsed,
            }
    except urllib.error.HTTPError as exc:
        err_body = exc.read().decode("utf-8", errors="ignore")
        return {
            "accepted": False,
            "provider": mode,
            "provider_mode": "ONLINE_VIRTUAL_POS",
            "error": f"Sanal POS HTTP {exc.code}: {err_body[:160]}",
        }
    except Exception as exc:
        return {
            "accepted": False,
            "provider": mode,
            "provider_mode": "ONLINE_VIRTUAL_POS",
            "error": f"Sanal POS bağlantı hatası: {exc}",
        }
