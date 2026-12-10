"""Çok kanallı bildirim servisi (SMS + WhatsApp + GSM fallback) ve hedef kitle yönetimi."""
from __future__ import annotations

import json
import logging
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, timedelta
from typing import Any

from sqlalchemy import and_, insert, select

from core.parking_service import ServiceError, now_local
from core.settings_store import settings
from database import db

log = logging.getLogger("smartpark.sms")

TARGET_GROUPS = ("ACTIVE_IN_LOT", "ALL_SUBSCRIBERS", "EXPIRING_SOON")


def _clean_phone(phone: str | None) -> str:
    if not phone:
        return ""
    raw = phone.strip()
    plus = "+" if raw.startswith("+") else ""
    digits = "".join(ch for ch in raw if ch.isdigit())
    if len(digits) < 7:
        return ""
    return f"{plus}{digits}"


def to_whatsapp_e164(phone: str | None) -> str:
    """Telefon numarasını WhatsApp API / wa.me için E.164 (başında + olmadan, ör: 905xxxxxxxxx) biçimine çevirir."""
    digits = "".join(ch for ch in (phone or "") if ch.isdigit())
    if len(digits) < 7:
        return ""
    if digits.startswith("00"):
        digits = digits[2:]
    if len(digits) == 11 and digits.startswith("05"):
        return f"90{digits[1:]}"
    if len(digits) == 10 and digits.startswith("5"):
        return f"90{digits}"
    return digits


def build_wa_me_url(phone: str | None, message: str = "") -> str:
    """Kurulumsuz WhatsApp Web / Masaüstü tek tık bağlantı URL'i üretir."""
    e164 = to_whatsapp_e164(phone)
    if not e164:
        return ""
    base = f"https://wa.me/{e164}"
    text_msg = (message or "").strip()
    if not text_msg:
        return base
    return f"{base}?text={urllib.parse.quote(text_msg)}"


def _log_dict(row) -> dict[str, Any]:
    d = dict(row._mapping)
    if d.get("created_at"):
        d["created_at"] = d["created_at"].isoformat()
    return d


def preview_targets(target_group: str) -> list[dict[str, Any]]:
    group = (target_group or "").upper()
    if group not in TARGET_GROUPS:
        raise ServiceError(f"Geçersiz hedef grup: {target_group}")
    today = date.today()
    out: list[dict[str, Any]] = []
    seen_phones: set[str] = set()

    with db.get_engine().connect() as conn:
        sub_stmt = select(db.subscribers).where(
            and_(db.subscribers.c.is_active.is_(True), db.subscribers.c.sms_allowed.is_(True))
        )
        if group == "EXPIRING_SOON":
            sub_stmt = sub_stmt.where(
                and_(
                    db.subscribers.c.is_indefinite.is_(False),
                    db.subscribers.c.end_date >= today,
                    db.subscribers.c.end_date <= today + timedelta(days=7),
                )
            )
        subs = conn.execute(sub_stmt.order_by(db.subscribers.c.id.desc())).all()

        if group == "ACTIVE_IN_LOT":
            active_rows = conn.execute(
                select(db.parking_sessions.c.plate_number, db.parking_sessions.c.subscriber_id).where(
                    db.parking_sessions.c.status == "ACTIVE"
                )
            ).all()
            active_sub_ids = {int(r.subscriber_id) for r in active_rows if r.subscriber_id is not None}
            active_plates = {r.plate_number for r in active_rows}
            valid_subs = [
                s
                for s in subs
                if s.start_date <= today and (bool(getattr(s, "is_indefinite", False)) or today <= s.end_date)
            ]
            sub_ids = {int(s.id) for s in valid_subs}
            sec_plates: dict[int, set[str]] = {}
            if sub_ids:
                for p in conn.execute(
                    select(db.subscriber_plates).where(
                        and_(
                            db.subscriber_plates.c.is_active.is_(True),
                            db.subscriber_plates.c.subscriber_id.in_(sub_ids),
                        )
                    )
                ):
                    sec_plates.setdefault(int(p.subscriber_id), set()).add(p.plate_number)

            matched_subs = [
                s for s in valid_subs
                if (int(s.id) in active_sub_ids)
                or (s.plate_number in active_plates)
                or bool(sec_plates.get(int(s.id), set()) & active_plates)
            ]
            subs = matched_subs

        for s in subs:
            phone = _clean_phone(s.phone)
            if not phone or phone in seen_phones:
                continue
            seen_phones.add(phone)
            out.append(
                {
                    "subscriber_id": int(s.id),
                    "owner_name": s.owner_name,
                    "phone": phone,
                    "plate_number": s.plate_number,
                    "end_date": (
                        "Süresiz"
                        if bool(getattr(s, "is_indefinite", False))
                        else (s.end_date.isoformat() if s.end_date else "")
                    ),
                    "preferred_notify_channel": (getattr(s, "preferred_notify_channel", None) or "SMS").upper(),
                }
            )
    return out


def _send_via_netgsm(phone: str, message: str) -> tuple[bool, str | None]:
    user = settings.get("sms_api_user", "").strip()
    pwd = settings.get("sms_api_password", "").strip()
    title = settings.get("sms_sender_title", "SMARTPARK").strip() or "SMARTPARK"
    if not user or not pwd:
        return False, "NetGSM kullanıcı adı/şifre tanımlı değil"
    qs = urllib.parse.urlencode(
        {"usercode": user, "password": pwd, "gsmno": phone.lstrip("+"), "message": message, "msgheader": title}
    )
    url = f"https://api.netgsm.com.tr/sms/send/get?{qs}"
    try:
        with urllib.request.urlopen(url, timeout=8) as resp:
            body = resp.read().decode("utf-8", errors="ignore").strip()
        code = body.split(" ")[0] if body else ""
        if code in ("00", "01", "02"):
            return True, None
        return False, f"NetGSM yanıtı: {body[:120]}"
    except Exception as exc:
        return False, f"NetGSM bağlantı hatası: {exc}"


def _send_via_iletimerkezi(phone: str, message: str) -> tuple[bool, str | None]:
    user = settings.get("sms_api_user", "").strip()
    pwd = settings.get("sms_api_password", "").strip()
    title = settings.get("sms_sender_title", "SMARTPARK").strip() or "SMARTPARK"
    if not user or not pwd:
        return False, "İletiMerkezi API bilgisi tanımlı değil"
    qs = urllib.parse.urlencode(
        {"username": user, "password": pwd, "text": message, "receipents": phone.lstrip("+"), "sender": title}
    )
    url = f"https://api.iletimerkezi.com/v1/send-sms/get/?{qs}"
    try:
        with urllib.request.urlopen(url, timeout=8) as resp:
            body = resp.read().decode("utf-8", errors="ignore").strip()
        if "200" in body or "OK" in body.upper():
            return True, None
        return False, f"İletiMerkezi yanıtı: {body[:120]}"
    except Exception as exc:
        return False, f"İletiMerkezi bağlantı hatası: {exc}"


def _send_via_gsm_modem(phone: str, message: str) -> tuple[bool, str | None]:
    port = settings.get("sms_gsm_port", "").strip()
    if not port:
        return False, "GSM modem COM portu tanımlı değil"
    try:
        import serial  # type: ignore
    except ImportError:
        return False, "pyserial modülü yüklü değil"
    try:
        with serial.Serial(port, 115200, timeout=2) as ser:
            ser.write(b"AT+CMGF=1\r")
            time.sleep(0.2)
            ser.write(f'AT+CMGS="{phone}"\r'.encode("ascii", errors="ignore"))
            time.sleep(0.2)
            ser.write(message.encode("latin-1", errors="ignore") + b"\x1a")
            time.sleep(0.6)
            resp = ser.read_all().decode("utf-8", errors="ignore")
        if "ERROR" in resp:
            return False, f"GSM modem hatası: {resp[:120]}"
        return True, None
    except Exception as exc:
        return False, f"GSM modem seri port hatası: {exc}"


def _send_via_whatsapp_cloud(
    phone: str,
    message: str,
    *,
    template_name: str = "",
    template_params: list[str] | None = None,
) -> tuple[bool, str | None]:
    e164 = to_whatsapp_e164(phone)
    if not e164:
        return False, f"WhatsApp için geçersiz numara: {phone}"
    pid = settings.get("wa_phone_number_id", "").strip()
    token = settings.get("wa_access_token", "").strip()
    if not pid or not token:
        return False, "Meta WhatsApp Phone Number ID veya Access Token tanımlı değil"
    base_url = (settings.get("wa_api_url", "").strip() or "https://graph.facebook.com/v20.0").rstrip("/")
    if base_url.endswith("/messages"):
        url = base_url
    elif base_url.endswith(f"/{pid}"):
        url = f"{base_url}/messages"
    else:
        url = f"{base_url}/{pid}/messages"

    tpl = (template_name or "").strip()
    if tpl:
        lang = (settings.get("wa_template_lang", "tr") or "tr").strip() or "tr"
        tpl_obj: dict[str, Any] = {"name": tpl, "language": {"code": lang}}
        if template_params:
            tpl_obj["components"] = [
                {
                    "type": "body",
                    "parameters": [{"type": "text", "text": str(p)[:300]} for p in template_params],
                }
            ]
        payload: dict[str, Any] = {
            "messaging_product": "whatsapp",
            "to": e164,
            "type": "template",
            "template": tpl_obj,
        }
    else:
        payload = {
            "messaging_product": "whatsapp",
            "recipient_type": "individual",
            "to": e164,
            "type": "text",
            "text": {"preview_url": False, "body": message[:1500]},
        }

    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {token}"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            body = resp.read().decode("utf-8", errors="ignore").strip()
            if 200 <= getattr(resp, "status", 200) < 300:
                return True, None
            return False, f"Meta Cloud API yanıtı: {body[:140]}"
    except urllib.error.HTTPError as exc:
        err_body = exc.read().decode("utf-8", errors="ignore").strip()
        return False, f"Meta Cloud HTTP {exc.code}: {err_body[:150]}"
    except Exception as exc:
        return False, f"Meta Cloud bağlantı hatası: {exc}"


def _send_via_whatsapp_gateway(phone: str, message: str) -> tuple[bool, str | None]:
    e164 = to_whatsapp_e164(phone)
    if not e164:
        return False, f"WhatsApp için geçersiz numara: {phone}"
    url = settings.get("wa_api_url", "").strip()
    if not url:
        return False, "WhatsApp HTTP Gateway URL tanımlı değil"
    token = settings.get("wa_access_token", "").strip()
    session_name = settings.get("wa_phone_number_id", "default").strip() or "default"
    payload = {
        "chatId": f"{e164}@c.us",
        "number": e164,
        "phone": e164,
        "text": message[:1500],
        "message": message[:1500],
        "session": session_name,
    }
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
        headers["X-Api-Key"] = token
        headers["apikey"] = token
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers=headers,
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            body = resp.read().decode("utf-8", errors="ignore").strip()
            if 200 <= getattr(resp, "status", 200) < 300:
                return True, None
            return False, f"WhatsApp Gateway yanıtı: {body[:140]}"
    except urllib.error.HTTPError as exc:
        err_body = exc.read().decode("utf-8", errors="ignore").strip()
        return False, f"WhatsApp Gateway HTTP {exc.code}: {err_body[:150]}"
    except Exception as exc:
        return False, f"WhatsApp Gateway bağlantı hatası: {exc}"


def _send_sms_only(clean: str, msg: str) -> tuple[bool, str | None, str]:
    provider = (settings.get("sms_provider", "MOCK") or "MOCK").upper()
    if provider not in ("MOCK", "NETGSM", "ILETIMERKEZI", "GSM_MODEM"):
        provider = "MOCK"

    used_channel = provider
    ok = False
    err: str | None = None

    if provider == "MOCK":
        ok, err = True, None
    elif provider == "NETGSM":
        ok, err = _send_via_netgsm(clean, msg)
    elif provider == "ILETIMERKEZI":
        ok, err = _send_via_iletimerkezi(clean, msg)
    elif provider == "GSM_MODEM":
        ok, err = _send_via_gsm_modem(clean, msg)

    if not ok and provider in ("NETGSM", "ILETIMERKEZI"):
        fallback = settings.get("sms_fallback_gsm", "0") == "1"
        gsm_port = settings.get("sms_gsm_port", "").strip()
        if fallback and gsm_port:
            ok2, err2 = _send_via_gsm_modem(clean, msg)
            used_channel = "GSM_MODEM"
            ok = ok2
            err = None if ok2 else f"{err}; GSM fallback: {err2}"
    return ok, err, used_channel


def _send_whatsapp_only(
    clean: str,
    msg: str,
    *,
    template_name: str = "",
    template_params: list[str] | None = None,
) -> tuple[bool, str | None, str]:
    wa_prov = (settings.get("wa_provider", "NONE") or "NONE").strip().upper()
    if wa_prov == "MOCK":
        return True, None, "WHATSAPP_MOCK"
    if wa_prov == "META_CLOUD":
        ok, err = _send_via_whatsapp_cloud(
            clean, msg, template_name=template_name, template_params=template_params
        )
        return ok, err, "WHATSAPP_CLOUD"
    if wa_prov == "HTTP_GATEWAY":
        ok, err = _send_via_whatsapp_gateway(clean, msg)
        return ok, err, "WHATSAPP_GATEWAY"
    return False, "WhatsApp sağlayıcısı kapalı (Ayarlar'dan seçin)", "WHATSAPP_GATEWAY"


def _record_log(
    clean: str,
    msg: str,
    category: str,
    channel: str,
    ok: bool,
    err: str | None,
    *,
    recipient_name: str | None = None,
    plate_number: str | None = None,
) -> dict[str, Any]:
    ts = now_local()
    with db.get_engine().begin() as conn:
        res = conn.execute(
            insert(db.sms_logs).values(
                recipient_phone=clean,
                recipient_name=recipient_name,
                plate_number=plate_number,
                category=category,
                channel=channel[:32],
                message=msg[:500],
                status="SENT" if ok else "FAILED",
                error=(err or "")[:250] or None,
                created_at=ts,
            )
        )
        row = conn.execute(select(db.sms_logs).where(db.sms_logs.c.id == res.inserted_primary_key[0])).first()
    return _log_dict(row)


def send_single(
    phone: str,
    message: str,
    category: str = "CUSTOM",
    recipient_name: str | None = None,
    plate_number: str | None = None,
    channel: str = "SMS",
    wa_template_name: str = "",
    wa_template_params: list[str] | None = None,
    allow_wa_fallback: bool = True,
) -> dict[str, Any]:
    clean = _clean_phone(phone)
    if not clean:
        raise ServiceError(f"Geçersiz telefon numarası: {phone}")
    cat = (category or "CUSTOM").upper()
    if cat not in db.SMS_CATEGORIES:
        raise ServiceError(f"Geçersiz SMS kategorisi: {category}")
    rich_msg = (message or "").strip()[:1500]
    if not rich_msg:
        raise ServiceError("Mesaj metni boş olamaz.")
    sms_msg = rich_msg[:500]

    req_ch = (channel or "SMS").strip().upper()
    if req_ch == "AUTO":
        req_ch = (settings.get("notify_default_channel", "SMS") or "SMS").strip().upper()
    if req_ch not in db.NOTIFY_PREF_CHANNELS:
        req_ch = "SMS"

    if req_ch == "SMS":
        ok, err, used = _send_sms_only(clean, sms_msg)
        return _record_log(
            clean, sms_msg, cat, used, ok, err, recipient_name=recipient_name, plate_number=plate_number
        )

    if req_ch == "WHATSAPP":
        wa_ok, wa_err, wa_ch = _send_whatsapp_only(
            clean, rich_msg, template_name=wa_template_name, template_params=wa_template_params
        )
        if wa_ok:
            return _record_log(
                clean, rich_msg, cat, wa_ch, True, None, recipient_name=recipient_name, plate_number=plate_number
            )
        if allow_wa_fallback and settings.get("wa_fallback_to_sms", "1") == "1":
            # WhatsApp başarısızlığını da logla, ardından SMS ile yeniden dene
            _record_log(
                clean, rich_msg, cat, wa_ch, False, wa_err, recipient_name=recipient_name, plate_number=plate_number
            )
            sms_ok, sms_err, sms_ch = _send_sms_only(clean, sms_msg)
            fb_err = None if sms_ok else f"WA: {wa_err}; SMS: {sms_err}"
            out = _record_log(
                clean, sms_msg, cat, sms_ch, sms_ok, fb_err, recipient_name=recipient_name, plate_number=plate_number
            )
            out["fallback_used"] = True
            out["wa_error"] = wa_err
            return out
        return _record_log(
            clean, rich_msg, cat, wa_ch, False, wa_err, recipient_name=recipient_name, plate_number=plate_number
        )

    # BOTH: hem WhatsApp hem SMS gönder, ikisini de logla
    wa_ok, wa_err, wa_ch = _send_whatsapp_only(
        clean, rich_msg, template_name=wa_template_name, template_params=wa_template_params
    )
    wa_log = _record_log(
        clean, rich_msg, cat, wa_ch, wa_ok, wa_err, recipient_name=recipient_name, plate_number=plate_number
    )
    sms_ok, sms_err, sms_ch = _send_sms_only(clean, sms_msg)
    sms_log = _record_log(
        clean, sms_msg, cat, sms_ch, sms_ok, sms_err, recipient_name=recipient_name, plate_number=plate_number
    )
    any_ok = wa_ok or sms_ok
    errs = [e for e in (f"WA: {wa_err}" if not wa_ok and wa_err else None, f"SMS: {sms_err}" if not sms_ok and sms_err else None) if e]
    summary = dict(wa_log if wa_ok else sms_log)
    summary["status"] = "SENT" if any_ok else "FAILED"
    summary["error"] = "; ".join(errs)[:250] or None
    summary["requested_channel"] = "BOTH"
    summary["attempts"] = [wa_log, sms_log]
    return summary


def broadcast(
    target_group: str,
    message: str,
    category: str = "EMERGENCY",
    extra_phones: list[str] | None = None,
    channel: str = "SMS",
) -> dict[str, Any]:
    msg_tpl = (message or "").strip()
    if not msg_tpl:
        raise ServiceError("Mesaj metni boş olamaz.")
    recipients = preview_targets(target_group)
    seen = {r["phone"] for r in recipients}
    for raw in extra_phones or []:
        p = _clean_phone(raw)
        if p and p not in seen:
            seen.add(p)
            recipients.append({"subscriber_id": None, "owner_name": "Ek Numara", "phone": p, "plate_number": "", "end_date": ""})

    req_ch = (channel or "SMS").strip().upper()
    if req_ch not in (*db.NOTIFY_PREF_CHANNELS, "AUTO"):
        req_ch = "SMS"
    loc_url = settings.get("wa_include_location_url", "").strip()

    logs = []
    sent = 0
    failed = 0
    for r in recipients:
        rendered = (
            msg_tpl.replace("{ad}", r.get("owner_name") or "")
            .replace("{plaka}", r.get("plate_number") or "")
            .replace("{bitis}", r.get("end_date") or "")
            .replace("{konum}", loc_url)
        )
        item = send_single(
            r["phone"],
            rendered,
            category=category,
            recipient_name=r.get("owner_name"),
            plate_number=r.get("plate_number") or None,
            channel=req_ch,
        )
        logs.append(item)
        if item["status"] == "SENT":
            sent += 1
        else:
            failed += 1
    return {
        "target_group": target_group.upper(),
        "channel": req_ch,
        "total": len(logs),
        "sent": sent,
        "failed": failed,
        "logs": logs,
    }


def list_logs(limit: int = 200) -> list[dict[str, Any]]:
    with db.get_engine().connect() as conn:
        rows = conn.execute(select(db.sms_logs).order_by(db.sms_logs.c.id.desc()).limit(limit)).all()
    return [_log_dict(r) for r in rows]
