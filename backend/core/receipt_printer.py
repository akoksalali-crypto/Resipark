"""80mm ag termal POS yazici (ESC/POS Raw TCP / port 9100) fiş üretici ve gönderici."""
from __future__ import annotations

import socket
from datetime import datetime
from typing import Any

LINE_WIDTH = 48

ESC_INIT = b"\x1b@"
ALIGN_LEFT = b"\x1ba\x00"
ALIGN_CENTER = b"\x1ba\x01"
BOLD_ON = b"\x1bE\x01"
BOLD_OFF = b"\x1bE\x00"
SIZE_NORMAL = b"\x1d!\x00"
SIZE_DOUBLE = b"\x1d!\x11"
SIZE_DOUBLE_H = b"\x1d!\x01"
PARTIAL_CUT = b"\x1dVB\x00"

_TR_ASCII = str.maketrans(
    {
        "ğ": "g",
        "Ğ": "G",
        "ü": "u",
        "Ü": "U",
        "ş": "s",
        "Ş": "S",
        "ı": "i",
        "İ": "I",
        "ö": "o",
        "Ö": "O",
        "ç": "c",
        "Ç": "C",
        "₺": "TL",
    }
)


def _ascii_safe(text: Any) -> str:
    raw = str(text or "").translate(_TR_ASCII)
    return "".join(ch if 32 <= ord(ch) <= 126 else " " for ch in raw).strip()


def _lr_line(left: str, right: str, width: int = LINE_WIDTH) -> str:
    l = _ascii_safe(left)
    r = _ascii_safe(right)
    if len(l) + len(r) + 1 <= width:
        return f"{l}{' ' * (width - len(l) - len(r))}{r}"
    max_left = max(4, width - len(r) - 1)
    l_trim = l[:max_left]
    return f"{l_trim} {r}"[:width]


def parse_printer_endpoint(raw_ip: str, raw_port: str | int = 9100) -> tuple[str, int]:
    """IP/host (veya host:port) bilgisini doğrular."""
    host = (raw_ip or "").strip()
    if not host:
        raise ValueError("80mm POS yazıcı IP adresi ayarlı değil (Ayarlar'dan IP girin).")
    port_val: int
    if ":" in host and not host.startswith("["):
        parts = host.rsplit(":", 1)
        host = parts[0].strip()
        try:
            port_val = int(parts[1].strip())
        except ValueError as exc:
            raise ValueError(f"Geçersiz yazıcı port numarası: {parts[1]}") from exc
    else:
        try:
            port_val = int(str(raw_port or 9100).strip())
        except ValueError as exc:
            raise ValueError(f"Geçersiz yazıcı port numarası: {raw_port}") from exc
    if not host:
        raise ValueError("80mm POS yazıcı IP adresi boş olamaz.")
    if not (1 <= port_val <= 65535):
        raise ValueError(f"Yazıcı portu 1-65535 aralığında olmalıdır (girilen: {port_val}).")
    return host, port_val


def _fmt_iso(val: Any) -> str:
    if not val:
        return "-"
    return str(val)[:19].replace("T", " ")


def build_receipt_escpos(receipt: dict[str, Any]) -> bytes:
    """80mm (48 kolon) ESC/POS bilgi fişi bayt dizisi üretir."""
    method_tr = {
        "CASH": "Nakit",
        "POS": "Kredi Karti / POS",
        "FREE_GRACE": "Ucretsiz Cayma",
        "SUBSCRIBER": "Abone Gecisi",
        "MANUAL_EXEMPT": "Operator Muaf",
    }.get(receipt.get("payment_method") or "", receipt.get("payment_method") or "Odeme Bekliyor")

    is_prepaid = bool(receipt.get("is_prepaid")) or (receipt.get("status") == "ACTIVE" and bool(receipt.get("paid_at")))
    is_unpaid_active = receipt.get("status") == "ACTIVE" and not is_prepaid
    sep = "-" * LINE_WIDTH
    out = bytearray(ESC_INIT)

    # Başlık
    out += ALIGN_CENTER + BOLD_ON + SIZE_DOUBLE
    out += (_ascii_safe(receipt.get("header") or "SMARTPARK OTOPARK") + "\n").encode("ascii")
    out += SIZE_NORMAL + BOLD_OFF
    out += ("ON ODEME / CIKIS FISI (80mm)\n" if is_prepaid else "BILGI FISI (80mm)\n").encode("ascii")
    out += (f"Fis No: {_ascii_safe(receipt.get('receipt_no'))}\n").encode("ascii")
    out += ALIGN_LEFT + (sep + "\n").encode("ascii")

    # Plaka (büyük)
    out += BOLD_ON + SIZE_DOUBLE_H
    out += (_lr_line("PLAKA:", str(receipt.get("plate_display") or receipt.get("plate_number") or "-")) + "\n").encode("ascii")
    out += SIZE_NORMAL + BOLD_OFF

    out += (_lr_line("Giris:", _fmt_iso(receipt.get("entry_time"))) + "\n").encode("ascii")
    if is_prepaid:
        out += (_lr_line("Odeme Saati:", _fmt_iso(receipt.get("paid_at"))) + "\n").encode("ascii")
        if receipt.get("exit_deadline"):
            grace_m = int(receipt.get("exit_grace_minutes") or 0)
            out += BOLD_ON + (_lr_line(f"Son Cikis ({grace_m} dk):", _fmt_iso(receipt.get("exit_deadline"))) + "\n").encode("ascii") + BOLD_OFF
        out += (_lr_line("Cikis:", "Otomatik Bariyer Bekliyor") + "\n").encode("ascii")
    else:
        exit_str = "Aktif / Cikis Bekliyor" if is_unpaid_active and not receipt.get("exit_time") else _fmt_iso(receipt.get("exit_time"))
        out += (_lr_line("Cikis:", exit_str) + "\n").encode("ascii")
    out += (_lr_line("Sure:", str(receipt.get("duration_text") or "-")) + "\n").encode("ascii")
    out += (_lr_line("Odeme:", method_tr) + "\n").encode("ascii")
    if receipt.get("key_slot"):
        out += (_lr_line("Anahtar / Slot:", str(receipt["key_slot"])) + "\n").encode("ascii")

    out += (sep + "\n").encode("ascii")

    # Ücret dökümü
    parking_fee = float(receipt.get("parking_fee") or 0.0)
    out += (_lr_line("Otopark Ucreti", f"{parking_fee:.2f} TL") + "\n").encode("ascii")
    day_mins = int(receipt.get("day_minutes") or 0)
    night_mins = int(receipt.get("night_minutes") or 0)
    day_fee = float(receipt.get("day_fee") or 0.0)
    night_fee = float(receipt.get("night_fee") or 0.0)
    if day_mins > 0 or day_fee > 0:
        out += (_lr_line(f"  Gunduz ({day_mins} dk)", f"{day_fee:.2f} TL") + "\n").encode("ascii")
    if night_mins > 0 or night_fee > 0:
        out += (_lr_line(f"  Gece ({night_mins} dk)", f"{night_fee:.2f} TL") + "\n").encode("ascii")
    for order in receipt.get("service_orders") or []:
        out += (_lr_line(str(order.get("service_name") or "Hizmet"), f"{float(order.get('amount_due') or 0.0):.2f} TL") + "\n").encode("ascii")

    out += (sep + "\n").encode("ascii")
    total_label = "TOPLAM TUTAR" if is_unpaid_active else "ODENEN TOPLAM"
    total_val = float(receipt.get("calculated_fee") or 0.0) if is_unpaid_active else float(receipt.get("paid_amount") or 0.0)
    out += BOLD_ON + SIZE_DOUBLE_H
    out += (_lr_line(total_label, f"{total_val:.2f} TL") + "\n").encode("ascii")
    out += SIZE_NORMAL + BOLD_OFF
    out += (sep + "\n").encode("ascii")
    if is_prepaid:
        out += ALIGN_CENTER + BOLD_ON + ("Cikis bariyeri otomatik acilacaktir.\n").encode("ascii") + BOLD_OFF

    # Alt bilgi
    footer = _ascii_safe(receipt.get("footer") or "Iyi yolculuklar dileriz")
    if footer:
        out += ALIGN_CENTER + (footer + "\n").encode("ascii")
    out += ALIGN_CENTER + (f"Yazdirma: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}\n").encode("ascii")
    out += b"\n\n\n\n" + PARTIAL_CUT
    return bytes(out)


def build_test_escpos(header: str, footer: str, host: str, port: int) -> bytes:
    """80mm POS yazıcı bağlantı test fişi üretir."""
    sep = "-" * LINE_WIDTH
    out = bytearray(ESC_INIT)
    out += ALIGN_CENTER + BOLD_ON + SIZE_DOUBLE
    out += (_ascii_safe(header or "SMARTPARK OTOPARK") + "\n").encode("ascii")
    out += SIZE_NORMAL + BOLD_OFF
    out += ("80mm YAZICI BAGLANTI TESTI\n").encode("ascii")
    out += ALIGN_LEFT + (sep + "\n").encode("ascii")
    out += (_lr_line("Yazici Adresi:", f"{host}:{port}") + "\n").encode("ascii")
    out += (_lr_line("Genislik:", "80mm (48 kolon ESC/POS)") + "\n").encode("ascii")
    out += (_lr_line("Tarih / Saat:", datetime.now().strftime("%Y-%m-%d %H:%M:%S")) + "\n").encode("ascii")
    out += (sep + "\n").encode("ascii")
    out += ALIGN_CENTER + BOLD_ON
    out += ("Baglanti basarili!\n").encode("ascii")
    out += BOLD_OFF
    f_txt = _ascii_safe(footer)
    if f_txt:
        out += (f_txt + "\n").encode("ascii")
    out += b"\n\n\n\n" + PARTIAL_CUT
    return bytes(out)


def build_z_report_escpos(report: dict[str, Any]) -> bytes:
    """80mm (48 kolon) vardiya kapanış / Z-Raporu kasa özet dökümü bayt dizisi üretir."""
    sep = "-" * LINE_WIDTH
    eq_sep = "=" * LINE_WIDTH
    out = bytearray(ESC_INIT)

    shift_id = int(report.get("id") or 0)
    opening_cash = float(report.get("opening_cash") or 0.0)
    expected_cash = float(report.get("expected_cash") or 0.0)
    expected_pos = float(report.get("expected_pos") or 0.0)
    expected_drawer = float(
        report.get("expected_drawer_cash")
        if report.get("expected_drawer_cash") is not None
        else (opening_cash + expected_cash)
    )
    counted_cash = float(report.get("counted_cash") or 0.0)
    cash_diff = float(
        report.get("cash_diff")
        if report.get("cash_diff") is not None
        else (counted_cash - expected_drawer)
    )
    service_rev = float(report.get("service_revenue") or 0.0)
    total_revenue = expected_cash + expected_pos

    # Başlık
    out += ALIGN_CENTER + BOLD_ON + SIZE_DOUBLE
    out += (_ascii_safe(report.get("header") or "SMARTPARK OTOPARK") + "\n").encode("ascii")
    out += SIZE_NORMAL + BOLD_OFF
    out += BOLD_ON + ("VARDIYA Z-RAPORU / KASA OZETI\n").encode("ascii") + BOLD_OFF
    out += (f"Rapor No: Z-{shift_id:06d}\n").encode("ascii")
    out += ALIGN_LEFT + (eq_sep + "\n").encode("ascii")

    # Vardiya bilgisi
    out += (_lr_line("Operator:", str(report.get("operator_name") or "-")) + "\n").encode("ascii")
    out += (_lr_line("Acilis:", _fmt_iso(report.get("opened_at"))) + "\n").encode("ascii")
    out += (_lr_line("Kapanis:", _fmt_iso(report.get("closed_at"))) + "\n").encode("ascii")
    out += (sep + "\n").encode("ascii")

    # Tahsilat özeti
    out += BOLD_ON + ("TAHSILAT OZETI\n").encode("ascii") + BOLD_OFF
    cash_cnt = report.get("cash_count")
    pos_cnt = report.get("pos_count")
    cash_lbl = f"Nakit Tahsilat ({int(cash_cnt)} ad)" if cash_cnt is not None else "Nakit Tahsilat"
    pos_lbl = f"Kredi Karti / POS ({int(pos_cnt)} ad)" if pos_cnt is not None else "Kredi Karti / POS"
    out += (_lr_line(cash_lbl, f"{expected_cash:.2f} TL") + "\n").encode("ascii")
    out += (_lr_line(pos_lbl, f"{expected_pos:.2f} TL") + "\n").encode("ascii")
    if service_rev > 0:
        out += (_lr_line("Hizmet / Yikama Geliri", f"{service_rev:.2f} TL") + "\n").encode("ascii")
    out += BOLD_ON + (_lr_line("TOPLAM CIRO", f"{total_revenue:.2f} TL") + "\n").encode("ascii") + BOLD_OFF
    by_source = report.get("by_source")
    if isinstance(by_source, dict):
        out += (sep + "\n").encode("ascii")
        out += BOLD_ON + ("KANAL DAGILIMI\n").encode("ascii") + BOLD_OFF
        ch_cash_sum = 0.0
        ch_pos_sum = 0.0
        for src_key, src_lbl in (
            ("WEB_CASHIER", "Web Kasa"),
            ("DESKTOP_CASHIER", "Masaustu Kasa"),
            ("EXIT_DESK", "Cikis Kapisi"),
            ("KIOSK", "Self-Servis Kiosk"),
            ("ONLINE_PORTAL", "Online Abone Portal"),
        ):
            item = by_source.get(src_key) or {}
            src_tot = float(item.get("total") or 0.0)
            src_cnt = int(item.get("count") or 0)
            src_cash = float(item.get("cash") or 0.0)
            src_pos = float(item.get("pos") or 0.0)
            ch_cash_sum += src_cash
            ch_pos_sum += src_pos
            out += (_lr_line(f"  {src_lbl} ({src_cnt} ad)", f"{src_tot:.2f} TL") + "\n").encode("ascii")
            # Sifir tutarli kanallari alt satirlarla uzatmadan yalnizca aktif kanallari detaylandir
            if src_cnt > 0 or src_tot > 0 or src_cash > 0 or src_pos > 0:
                c_cnt = item.get("cash_count")
                p_cnt = item.get("pos_count")
                c_lbl = f"    Nakit ({int(c_cnt)} ad)" if c_cnt is not None else "    Nakit"
                p_lbl = (
                    f"    Kredi Karti/POS ({int(p_cnt)} ad)"
                    if p_cnt is not None
                    else "    Kredi Karti / POS"
                )
                out += (_lr_line(c_lbl, f"{src_cash:.2f} TL") + "\n").encode("ascii")
                out += (_lr_line(p_lbl, f"{src_pos:.2f} TL") + "\n").encode("ascii")
        if ch_cash_sum > 0 or ch_pos_sum > 0:
            out += (_lr_line("  Kanal Nakit Toplam", f"{ch_cash_sum:.2f} TL") + "\n").encode("ascii")
            out += (_lr_line("  Kanal Kart/POS Toplam", f"{ch_pos_sum:.2f} TL") + "\n").encode("ascii")
    out += (sep + "\n").encode("ascii")

    # Kasa mutabakatı
    out += BOLD_ON + ("KASA MUTABAKATI\n").encode("ascii") + BOLD_OFF
    out += (_lr_line("Acilis Kasa Avansi", f"{opening_cash:.2f} TL") + "\n").encode("ascii")
    out += (_lr_line("Nakit Tahsilat", f"{expected_cash:.2f} TL") + "\n").encode("ascii")
    out += BOLD_ON + (_lr_line("Beklenen Cekmece", f"{expected_drawer:.2f} TL") + "\n").encode("ascii") + BOLD_OFF
    out += (_lr_line("Sayilan Fiziki Nakit", f"{counted_cash:.2f} TL") + "\n").encode("ascii")
    diff_sign = "+" if cash_diff > 0 else ""
    out += BOLD_ON + SIZE_DOUBLE_H
    out += (_lr_line("KASA FARKI", f"{diff_sign}{cash_diff:.2f} TL") + "\n").encode("ascii")
    out += SIZE_NORMAL + BOLD_OFF
    out += (sep + "\n").encode("ascii")

    # Operasyon özeti
    out += BOLD_ON + ("OPERASYON OZETI\n").encode("ascii") + BOLD_OFF
    out += (_lr_line("Toplam Cikis / Islem", str(int(report.get("exits_count") or 0))) + "\n").encode("ascii")
    if report.get("subscriber_count") is not None or report.get("grace_count") is not None:
        sub_cnt = int(report.get("subscriber_count") or 0)
        grace_cnt = int(report.get("grace_count") or 0)
        out += (_lr_line("Abone / Cayma Gecis", f"{sub_cnt} / {grace_cnt}") + "\n").encode("ascii")
    out += (_lr_line("Operator Muaf", str(int(report.get("exempt_count") or 0))) + "\n").encode("ascii")
    out += (_lr_line("Manuel Bariyer Acma", str(int(report.get("manual_opens") or 0))) + "\n").encode("ascii")
    if report.get("active_in_lot") is not None:
        out += (_lr_line("Icerideki Arac", str(int(report.get("active_in_lot") or 0))) + "\n").encode("ascii")
    notes = _ascii_safe(report.get("notes"))
    if notes:
        out += (f"Not: {notes[:LINE_WIDTH - 5]}\n").encode("ascii")

    out += (eq_sep + "\n").encode("ascii")
    footer = _ascii_safe(report.get("footer") or "Iyi yolculuklar dileriz")
    if footer:
        out += ALIGN_CENTER + (footer + "\n").encode("ascii")
    out += ALIGN_CENTER + (f"Yazdirma: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}\n").encode("ascii")
    out += ALIGN_LEFT + ("\nTeslim Eden / Alan: ..........................\n").encode("ascii")
    out += b"\n\n\n\n" + PARTIAL_CUT
    return bytes(out)


def build_subscriber_receipt_escpos(data: dict[str, Any]) -> bytes:
    """Abonelik kaydı için 80mm (48 kolon) termal Abonelik Makbuzu ESC/POS baytları üretir."""
    sep = "-" * LINE_WIDTH
    eq_sep = "=" * LINE_WIDTH
    out = bytearray(ESC_INIT)

    header = _ascii_safe(data.get("company_name") or "SMARTPARK OTOPARK")
    out += ALIGN_CENTER + BOLD_ON + SIZE_DOUBLE
    out += (header[:24] + "\n").encode("ascii")
    out += SIZE_NORMAL + BOLD_OFF
    addr = _ascii_safe(data.get("company_address") or "")
    phone = _ascii_safe(data.get("company_phone") or "")
    if addr:
        out += (addr[:LINE_WIDTH] + "\n").encode("ascii")
    if phone:
        out += (f"Tel: {phone}"[:LINE_WIDTH] + "\n").encode("ascii")

    rec_no = _ascii_safe(data.get("receipt_no") or data.get("contract_no") or "")
    out += BOLD_ON + ("ABONELIK MAKBUZU\n").encode("ascii") + BOLD_OFF
    out += (f"Makbuz No: {rec_no}  {data.get('generated_at') or ''}\n"[:LINE_WIDTH + 1]).encode("ascii")
    out += ALIGN_LEFT + (sep + "\n").encode("ascii")

    out += (_lr_line("Abone", str(data.get("owner_name") or "-")) + "\n").encode("ascii")
    out += (_lr_line("Telefon", str(data.get("phone") or "-")) + "\n").encode("ascii")
    if data.get("tax_id"):
        out += (_lr_line("TCKN/VKN", str(data.get("tax_id"))) + "\n").encode("ascii")
    out += (_lr_line("Ana Plaka", str(data.get("plate_display") or data.get("plate_number") or "-")) + "\n").encode("ascii")
    subs = ", ".join(str(s.get("plate_display") or s.get("plate_number") or "") for s in (data.get("substitute_plates") or []))
    if subs:
        out += (_lr_line("Ikame Plaka", subs) + "\n").encode("ascii")
    out += (_lr_line("Arac Hakki", f"{int(data.get('max_concurrent_vehicles') or 1)} Arac") + "\n").encode("ascii")
    out += (sep + "\n").encode("ascii")

    out += (_lr_line("Baslangic", str(data.get("start_date") or "-")) + "\n").encode("ascii")
    out += (_lr_line("Bitis", str(data.get("end_date") or "-")) + "\n").encode("ascii")
    fee_val = data.get("contract_fee")
    fee_str = f"{float(fee_val):.2f} TL" if fee_val is not None else "Belirtilmedi"
    out += BOLD_ON + (_lr_line("Alinan Ucret", fee_str) + "\n").encode("ascii") + BOLD_OFF

    quotas = data.get("quotas") or []
    out += (sep + "\n").encode("ascii")
    out += BOLD_ON + ("VERILEN HAKLAR (AYLIK)\n").encode("ascii") + BOLD_OFF
    if not quotas:
        out += ("  Tanimli ek hizmet hakki yok\n").encode("ascii")
    else:
        for q in quotas:
            q_name = _ascii_safe(q.get("service_name") or "Hizmet")
            q_cnt = int(q.get("monthly_quota") or 0)
            out += (_lr_line(f"  {q_name}", f"{q_cnt} Adet/Ay") + "\n").encode("ascii")

    out += (eq_sep + "\n").encode("ascii")
    for line in (data.get("terms_lines") or [])[:4]:
        clean = _ascii_safe(line)
        for i in range(0, len(clean), LINE_WIDTH):
            out += (clean[i : i + LINE_WIDTH] + "\n").encode("ascii")

    out += ALIGN_CENTER + ("Online Yenileme: /portal\n").encode("ascii")
    out += b"\n\n\n\n" + PARTIAL_CUT
    return bytes(out)


def send_raw_escpos(
    raw_ip: str,
    raw_port: str | int,
    payload: bytes,
    timeout: float = 3.5,
) -> dict[str, Any]:
    """ESC/POS ham baytlarını ağ yazıcısına TCP üzerinden gönderir."""
    host, port = parse_printer_endpoint(raw_ip, raw_port)
    try:
        with socket.create_connection((host, port), timeout=timeout) as sock:
            sock.settimeout(timeout)
            sock.sendall(payload)
    except OSError as exc:
        raise RuntimeError(
            f"80mm yazıcıya bağlanılamadı ({host}:{port}): {exc}. Yazıcının açık ve ağa bağlı olduğundan emin olun."
        ) from exc
    return {"ok": True, "host": host, "port": port, "bytes_sent": len(payload)}
