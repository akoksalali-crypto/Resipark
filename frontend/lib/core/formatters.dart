/// Biçimlendirme yardımcıları (TL, tarih, süre, plaka, etiketler).
library;

String _two(int v) => v.toString().padLeft(2, '0');

String money(num? value) {
  final v = (value ?? 0).toDouble();
  final negative = v < 0;
  final fixed = v.abs().toStringAsFixed(2);
  final parts = fixed.split('.');
  final intPart = parts[0];
  final buf = StringBuffer();
  for (var i = 0; i < intPart.length; i++) {
    if (i > 0 && (intPart.length - i) % 3 == 0) buf.write('.');
    buf.write(intPart[i]);
  }
  return '${negative ? '-' : ''}₺$buf,${parts[1]}';
}

DateTime? parseDt(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  return DateTime.tryParse(value.toString());
}

String fmtTime(DateTime? d) =>
    d == null ? '-' : '${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)}';

String fmtHm(DateTime? d) => d == null ? '-' : '${_two(d.hour)}:${_two(d.minute)}';

String fmtDate(DateTime? d) =>
    d == null ? '-' : '${_two(d.day)}.${_two(d.month)}.${d.year}';

String fmtDateTime(DateTime? d) => d == null ? '-' : '${fmtDate(d)} ${fmtHm(d)}';

String isoDate(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

String durationText(int minutes) {
  final m = minutes < 0 ? 0 : minutes;
  final days = m ~/ 1440;
  final hours = (m % 1440) ~/ 60;
  final mins = m % 60;
  final parts = <String>[];
  if (days > 0) parts.add('$days gün');
  if (hours > 0 || days > 0) parts.add('$hours sa');
  parts.add('$mins dk');
  return parts.join(' ');
}

final _plateRe = RegExp(r'^(\d{2})([A-Z]{1,3})(\d{2,4})$');
final _trStrictPlateRe = RegExp(r'^(0[1-9]|[1-7][0-9]|8[01])[A-Z]{1,3}\d{2,4}$');

bool isTurkishPlate(String? plate) {
  if (plate == null) return false;
  return _trStrictPlateRe.hasMatch(normalizeInput(plate));
}

String plateDisplay(String? plate) {
  if (plate == null) return '-';
  final m = _plateRe.firstMatch(plate);
  return m == null ? plate : '${m.group(1)} ${m.group(2)} ${m.group(3)}';
}

String normalizeInput(String text) =>
    text.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

const gateLabels = {'ENTRY': 'Giriş', 'EXIT': 'Çıkış'};

const sourceLabels = {
  'AUTO_LPR': 'Otomatik (LPR)',
  'AUTO_GRACE': 'Otomatik Çıkış',
  'AUTO_SUBSCRIBER': 'Sakin',
  'OPERATOR_PAID': 'Operatör Onayı',
  'MANUAL_OVERRIDE': 'Manuel Açma',
};

const methodLabels = {
  'CASH': 'Nakit',
  'POS': 'POS / Kart',
  'FREE_GRACE': 'Otomatik Çıkış',
  'SUBSCRIBER': 'Sakin',
  'MANUAL_EXEMPT': 'Operatör Çıkışı',
  'GUEST_PASS': 'Misafir Geçişi',
};

const paymentSourceLabels = {
  'WEB_CASHIER': 'Web Kasa',
  'DESKTOP_CASHIER': 'Masaüstü Kasa',
  'EXIT_DESK': 'Çıkış Kapısı',
  'KIOSK': 'Self-Servis Kiosk',
  'ONLINE_PORTAL': 'Online Portal',
};

String paymentSourceText(dynamic source, [dynamic collectorLabel]) {
  final srcKey = source?.toString().trim() ?? '';
  if (srcKey.isEmpty) return '-';
  final base = paymentSourceLabels[srcKey] ?? srcKey;
  final lbl = collectorLabel?.toString().trim() ?? '';
  if (lbl.isEmpty || lbl == base) return base;
  return '$base ($lbl)';
}

const statusLabels = {'ACTIVE': 'İçeride', 'COMPLETED': 'Tamamlandı', 'CANCELLED': 'İptal'};

double toDouble(dynamic v) => v == null ? 0 : (v is num ? v.toDouble() : double.tryParse('$v') ?? 0);

int toInt(dynamic v) => v == null ? 0 : (v is num ? v.toInt() : int.tryParse('$v') ?? 0);
