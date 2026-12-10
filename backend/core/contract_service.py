"""Abonelik Makbuzu (80mm termal + kompakt A5) veri üretimi, HMAC imza kontrolü ve HTML şablonları."""
from __future__ import annotations

import hashlib
import hmac
import html
from datetime import datetime
from pathlib import Path
from typing import Any

from sqlalchemy import select

import config
from core import qr_code, services_engine
from core.anpr_engine import format_plate
from core.parking_service import ServiceError, now_local
from core.settings_store import settings
from database import db

DEFAULT_CONTRACT_TERMS = "\n".join(
    [
        "Abonelik yalnızca kayıtlı ana ve aktif ikame plakalar için geçerlidir; plaka tanıma ile otomatik geçiş sağlanır.",
        "Geçerlilik bitiminde yenilenmeyen araç çıkışları güncel saatlik otopark tarifesinden ücretlendirilir.",
        "Araç içinde bırakılan kıymetli eşyalardan işletme sorumlu değildir; veriler KVKK kapsamında işlenir.",
    ]
)


def _terms_file() -> Path:
    return config.DATA_DIR / "contract_terms.txt"


def load_contract_terms() -> str:
    p = _terms_file()
    try:
        if p.is_file():
            txt = p.read_text(encoding="utf-8").strip()
            if txt:
                return txt
    except OSError:
        pass
    return DEFAULT_CONTRACT_TERMS


def save_contract_terms(text: str | None) -> str:
    cleaned = (text or "").strip()
    p = _terms_file()
    p.parent.mkdir(parents=True, exist_ok=True)
    if not cleaned:
        try:
            if p.exists():
                p.unlink()
        except OSError:
            pass
        return DEFAULT_CONTRACT_TERMS
    p.write_text(cleaned, encoding="utf-8")
    return cleaned


def _signing_key() -> bytes:
    secret = "|".join(
        [
            settings.get("portal_webhook_secret", ""),
            settings.get("admin_pin_hash", ""),
            "smartpark-contract-v1",
        ]
    )
    return secret.encode("utf-8")


def sign_contract_id(sub_id: int) -> str:
    msg = f"smartpark:contract:{int(sub_id)}".encode("utf-8")
    return hmac.new(_signing_key(), msg, hashlib.sha256).hexdigest()[:24]


def verify_contract_sig(sub_id: int, sig: str | None) -> bool:
    if not sig:
        return False
    expected = sign_contract_id(sub_id)
    return hmac.compare_digest(expected, str(sig).strip())


def build_contract_data(sub_id: int, *, base_url: str = "") -> dict[str, Any]:
    with db.get_engine().connect() as conn:
        sub = conn.execute(select(db.subscribers).where(db.subscribers.c.id == sub_id)).first()
        if sub is None:
            raise ServiceError("Abone bulunamadı.", 404)
        plates = conn.execute(
            select(db.subscriber_plates)
            .where(db.subscriber_plates.c.subscriber_id == sub_id)
            .order_by(db.subscriber_plates.c.plate_type, db.subscriber_plates.c.id)
        ).all()
        quotas = services_engine.get_subscriber_quotas(conn, sub_id, now_local().date())

    substitutes = [
        {
            "plate_number": p.plate_number,
            "plate_display": format_plate(p.plate_number),
            "plate_type": p.plate_type,
            "is_active": bool(p.is_active),
        }
        for p in plates
        if p.plate_type != "PRIMARY" and bool(p.is_active)
    ]

    sig = sign_contract_id(sub_id)
    receipt_no = f"ABN-{int(sub.id):06d}"
    receipt_a5_url = f"/contract/subscriber/{sub_id}?sig={sig}&format=a5"
    print_a5_url = f"{receipt_a5_url}&autoprint=1"
    receipt_80mm_url = f"/contract/subscriber/{sub_id}?sig={sig}&format=80mm"
    print_80mm_url = f"{receipt_80mm_url}&autoprint=1"
    clean_base = (base_url or "").strip().rstrip("/")
    portal_url = f"{clean_base}/portal" if clean_base else "/portal"
    terms_text = load_contract_terms()
    terms_lines = [ln.strip() for ln in terms_text.splitlines() if ln.strip()]

    fee_val = getattr(sub, "contract_fee", None)
    tax_val = getattr(sub, "tax_id", None)

    is_indef = bool(getattr(sub, "is_indefinite", False))
    return {
        "receipt_no": receipt_no,
        "contract_no": receipt_no,
        "subscriber_id": int(sub.id),
        "company_name": settings.get("receipt_header", "SMARTPARK OTOPARK") or "SMARTPARK OTOPARK",
        "company_address": settings.get("contract_company_address", "").strip(),
        "company_phone": settings.get("contract_company_phone", "").strip(),
        "owner_name": (sub.owner_name or "").strip() or "-",
        "phone": (sub.phone or "").strip() or "-",
        "tax_id": (tax_val or "").strip() or None,
        "contract_fee": round(float(fee_val), 2) if fee_val is not None else None,
        "plate_number": sub.plate_number,
        "plate_display": format_plate(sub.plate_number),
        "substitute_plates": substitutes,
        "start_date": sub.start_date.isoformat(),
        "end_date": "Süresiz (Pasif edilene kadar)" if is_indef else sub.end_date.isoformat(),
        "is_indefinite": is_indef,
        "max_concurrent_vehicles": int(sub.max_concurrent_vehicles or 1),
        "preferred_notify_channel": (sub.preferred_notify_channel or "SMS").upper(),
        "is_active": bool(sub.is_active),
        "quotas": [q for q in quotas if int(q.get("monthly_quota") or 0) > 0],
        "terms_lines": terms_lines,
        "sig": sig,
        "contract_url": receipt_a5_url,
        "print_url": print_a5_url,
        "receipt_a5_url": receipt_a5_url,
        "print_a5_url": print_a5_url,
        "receipt_80mm_url": receipt_80mm_url,
        "print_80mm_url": print_80mm_url,
        "portal_url": portal_url,
        "generated_at": datetime.now().strftime("%d.%m.%Y %H:%M"),
    }


def _fmt_tl(val: Any) -> str:
    if val is None:
        return "Belirtilmedi"
    return f"{float(val):,.2f} TL".replace(",", "X").replace(".", ",").replace("X", ".")


def render_contract_html(
    data: dict[str, Any],
    *,
    auto_print: bool = False,
    fmt: str = "a5",
) -> str:
    norm_fmt = "80mm" if str(fmt).strip().lower() == "80mm" else "a5"
    subs_txt = ", ".join(s["plate_display"] for s in data.get("substitute_plates") or []) or "Yok"
    quotas = data.get("quotas") or []
    quotas_txt = (
        ", ".join(f"{q['service_name']} ({int(q['monthly_quota'])}/ay)" for q in quotas)
        if quotas
        else "Tanımlı değil"
    )
    fee_txt = _fmt_tl(data.get("contract_fee"))
    portal_qr_svg = qr_code.build_qr_svg(
        str(data.get("portal_url") or "/portal"),
        module_px=2 if norm_fmt == "80mm" else 3,
        margin=2,
    )
    auto_script = (
        "<script>window.addEventListener('load',function(){setTimeout(function(){window.print();},250);});</script>"
        if auto_print
        else ""
    )
    notes_html = "".join(f"<div>• {html.escape(line)}</div>" for line in (data.get("terms_lines") or []))
    tax_row = (
        f"<tr><th>TCKN / VKN</th><td>{html.escape(str(data['tax_id']))}</td></tr>"
        if data.get("tax_id")
        else ""
    )
    addr_line = html.escape(data["company_address"]) if data.get("company_address") else ""
    tel_line = f"Tel: {html.escape(data['company_phone'])}" if data.get("company_phone") else ""
    company_meta = " • ".join(x for x in (addr_line, tel_line) if x)
    rec_no = html.escape(data.get("receipt_no") or data["contract_no"])

    if norm_fmt == "80mm":
        a5_switch = html.escape(str(data.get("receipt_a5_url") or data["contract_url"]), quote=True)
        return f"""<!DOCTYPE html>
<html lang="tr">
<head>
  <meta charset="utf-8" />
  <title>Abonelik Makbuzu - {rec_no}</title>
  <style>
    @page {{ size: 80mm auto; margin: 4mm; }}
    body {{ font-family: 'Courier New', monospace; width: 72mm; margin: 12px auto; color: #111; font-size: 12px; }}
    h1 {{ text-align: center; font-size: 15px; margin: 0 0 2px; }}
    .c {{ text-align: center; }}
    hr {{ border: 0; border-top: 1px dashed #444; margin: 7px 0; }}
    table {{ width: 100%; border-collapse: collapse; }}
    th {{ text-align: left; font-weight: normal; padding: 2px 0; vertical-align: top; }}
    td {{ text-align: right; font-weight: bold; padding: 2px 0; vertical-align: top; }}
    .fee {{ font-size: 14px; font-weight: bold; }}
    .notes {{ font-size: 10px; line-height: 1.35; color: #222; }}
    .qr {{ text-align: center; margin-top: 8px; }}
    .qr svg {{ width: 88px; height: 88px; display: block; margin: 0 auto 3px; }}
    .no-print {{ margin-top: 12px; text-align: center; display: flex; flex-direction: column; gap: 6px; }}
    .no-print button, .no-print a {{ padding: 8px 12px; cursor: pointer; font-weight: bold; text-decoration: none; border-radius: 6px; border: 1px solid #333; background: #eee; color: #111; font-size: 12px; }}
    .no-print button.pri {{ background: #16a34a; color: #fff; border-color: #16a34a; }}
    @media print {{ .no-print {{ display: none !important; }} body {{ margin: 0; }} }}
  </style>
</head>
<body>
  <h1>{html.escape(data['company_name'])}</h1>
  {"<div class='c' style='font-size:10px;'>" + company_meta + "</div>" if company_meta else ""}
  <div class="c"><b>ABONELİK MAKBUZU</b></div>
  <div class="c">{rec_no} • {html.escape(data['generated_at'])}</div>
  <hr />
  <table>
    <tr><th>Abone:</th><td>{html.escape(data['owner_name'])}</td></tr>
    <tr><th>Telefon:</th><td>{html.escape(data['phone'])}</td></tr>
    {tax_row}
    <tr><th>Ana Plaka:</th><td>{html.escape(data['plate_display'])}</td></tr>
    <tr><th>İkame Plaka:</th><td>{html.escape(subs_txt)}</td></tr>
    <tr><th>Araç Hakkı:</th><td>{int(data['max_concurrent_vehicles'])} Araç</td></tr>
  </table>
  <hr />
  <table>
    <tr><th>Başlangıç:</th><td>{html.escape(data['start_date'])}</td></tr>
    <tr><th>Bitiş:</th><td>{html.escape(data['end_date'])}</td></tr>
    <tr class="fee"><th>Alınan Ücret:</th><td>{html.escape(fee_txt)}</td></tr>
    <tr><th>Verilen Haklar:</th><td>{html.escape(quotas_txt)}</td></tr>
  </table>
  <hr />
  <div class="notes">{notes_html}</div>
  <div class="qr">
    {portal_qr_svg}
    <div style="font-size:10px;">Online Yenileme: /portal</div>
  </div>
  <div class="no-print">
    <button class="pri" onclick="window.print()">YAZDIR (80mm Fiş)</button>
    <a href="{a5_switch}">Kompakt A5 Makbuza Geç</a>
  </div>
  {auto_script}
</body>
</html>"""

    switch_80mm = html.escape(str(data.get("receipt_80mm_url") or ""), quote=True)
    return f"""<!DOCTYPE html>
<html lang="tr">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>Abonelik Makbuzu - {rec_no}</title>
  <style>
    @page {{ size: A5 portrait; margin: 10mm; }}
    * {{ box-sizing: border-box; font-family: 'Segoe UI', Arial, sans-serif; }}
    body {{ margin: 0; background: #eef2f7; color: #0f172a; font-size: 11.5px; line-height: 1.4; }}
    .no-print {{ background: #0f172a; color: #f8fafc; padding: 9px 16px; display: flex; justify-content: space-between; align-items: center; gap: 8px; flex-wrap: wrap; }}
    .no-print .acts {{ display: flex; gap: 8px; align-items: center; }}
    .no-print button, .no-print a {{ border: none; border-radius: 7px; padding: 7px 13px; font-weight: 800; cursor: pointer; font-size: 12px; text-decoration: none; }}
    .no-print button.pri {{ background: #22c55e; color: #052e16; }}
    .no-print a.alt {{ background: #0284c7; color: #ffffff; }}
    .no-print button.sec {{ background: #334155; color: #f8fafc; }}
    .sheet {{ width: 148mm; min-height: 190mm; margin: 14px auto; background: #ffffff; padding: 11mm; box-shadow: 0 10px 28px rgba(15,23,42,.12); border-radius: 6px; }}
    .hdr {{ display: flex; justify-content: space-between; align-items: flex-start; border-bottom: 2px solid #0f172a; padding-bottom: 8px; margin-bottom: 10px; }}
    .hdr h1 {{ margin: 0; font-size: 16px; letter-spacing: .2px; }}
    .hdr .sub {{ color: #475569; font-size: 10.5px; margin-top: 2px; }}
    .hdr .meta {{ text-align: right; font-size: 10.5px; }}
    .hdr .no {{ font-size: 13px; font-weight: 800; color: #0369a1; }}
    h2 {{ font-size: 12px; margin: 9px 0 4px; padding: 3px 7px; background: #f1f5f9; border-left: 3px solid #0284c7; }}
    table.info {{ width: 100%; border-collapse: collapse; font-size: 11px; }}
    table.info th {{ text-align: left; color: #475569; width: 38%; padding: 4px 6px; border-bottom: 1px solid #e2e8f0; font-weight: 600; }}
    table.info td {{ padding: 4px 6px; border-bottom: 1px solid #e2e8f0; font-weight: 700; }}
    .fee-val {{ color: #15803d; font-size: 12.5px; font-weight: 900; }}
    .notes {{ margin-top: 9px; padding: 7px 9px; background: #f8fafc; border: 1px solid #e2e8f0; border-radius: 6px; font-size: 10px; color: #334155; }}
    .notes div {{ margin-bottom: 2px; }}
    .footer-row {{ display: flex; justify-content: space-between; align-items: flex-end; gap: 12px; margin-top: 14px; border-top: 1px dashed #94a3b8; padding-top: 10px; }}
    .sig-box {{ flex: 1; border: 1px solid #cbd5e1; border-radius: 6px; padding: 8px; min-height: 68px; font-size: 10px; color: #475569; }}
    .sig-box strong {{ display: block; color: #0f172a; margin-bottom: 18px; font-size: 10.5px; }}
    .qr-box {{ width: 112px; text-align: center; border: 1px solid #cbd5e1; border-radius: 6px; padding: 6px; background: #f8fafc; }}
    .qr-box svg {{ display: block; margin: 0 auto 3px; width: 76px; height: 76px; }}
    .qr-box .cap {{ font-size: 9px; color: #334155; font-weight: 700; }}
    @media print {{
      body {{ background: #ffffff; }}
      .no-print {{ display: none !important; }}
      .sheet {{ margin: 0; box-shadow: none; width: auto; min-height: auto; padding: 0; border-radius: 0; }}
    }}
  </style>
</head>
<body>
  <div class="no-print">
    <div><strong>{html.escape(data['company_name'])}</strong> — Abonelik Makbuzu ({rec_no})</div>
    <div class="acts">
      <button class="pri" onclick="window.print()">Yazdır / PDF (A5)</button>
      <a class="alt" href="{switch_80mm}">80mm Fiş Görünümü</a>
      <button class="sec" onclick="window.close()">Kapat</button>
    </div>
  </div>

  <div class="sheet">
    <div class="hdr">
      <div>
        <h1>ABONELİK BİLGİ &amp; TAHSİLAT MAKBUZU</h1>
        <div class="sub"><strong>{html.escape(data['company_name'])}</strong>{(' • ' + company_meta) if company_meta else ''}</div>
      </div>
      <div class="meta">
        <div class="no">{rec_no}</div>
        <div>{html.escape(data['generated_at'])}</div>
      </div>
    </div>

    <h2>Araç &amp; Sahiplik Bilgileri</h2>
    <table class="info">
      <tr><th>Abone / Firma</th><td>{html.escape(data['owner_name'])}</td></tr>
      <tr><th>Telefon</th><td>{html.escape(data['phone'])}</td></tr>
      {tax_row}
      <tr><th>Ana Plaka</th><td>{html.escape(data['plate_display'])}</td></tr>
      <tr><th>İkame / Ek Plaka</th><td>{html.escape(subs_txt)}</td></tr>
      <tr><th>Aynı Anda Araç Hakkı</th><td>{int(data['max_concurrent_vehicles'])} Araç</td></tr>
    </table>

    <h2>Geçerlilik Süresi, Ücret &amp; Verilen Haklar</h2>
    <table class="info">
      <tr><th>Geçerlilik Dönemi</th><td>{html.escape(data['start_date'])} — {html.escape(data['end_date'])}</td></tr>
      <tr><th>Alınan Ücret</th><td class="fee-val">{html.escape(fee_txt)}</td></tr>
      <tr><th>Verilen Haklar (Aylık)</th><td>{html.escape(quotas_txt)}</td></tr>
      <tr><th>Bildirim Kanalı</th><td>{html.escape(data['preferred_notify_channel'])}</td></tr>
    </table>

    <div class="notes">{notes_html}</div>

    <div class="footer-row">
      <div class="sig-box">
        <strong>TESLİM EDEN / İŞLETME YETKİLİSİ</strong>
        İmza / Kaşe:
      </div>
      <div class="sig-box">
        <strong>ABONE / TESLİM ALAN</strong>
        İmza:
      </div>
      <div class="qr-box">
        {portal_qr_svg}
        <div class="cap">Online Yenileme (/portal)</div>
      </div>
    </div>
  </div>
  {auto_script}
</body>
</html>"""
