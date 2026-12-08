import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../state/parking_provider.dart';
import '../../widgets/pin_dialog.dart';

/// Tam yükseklikli orta kolon paneli: Vardiya & Z-Raporu + Acil Durum / Hatırlatma SMS.
class CommsShiftPanel extends StatefulWidget {
  final VoidCallback onClose;
  const CommsShiftPanel({super.key, required this.onClose});

  @override
  State<CommsShiftPanel> createState() => _CommsShiftPanelState();
}

class _CommsShiftPanelState extends State<CommsShiftPanel>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  late final bool _paidMode;

  // Vardiya
  final TextEditingController _opNameCtrl = TextEditingController(text: 'Kasa Operatörü');
  final TextEditingController _openingCashCtrl = TextEditingController(text: '0');
  final TextEditingController _countedCashCtrl = TextEditingController(text: '0');
  final TextEditingController _shiftNoteCtrl = TextEditingController();
  Map<String, dynamic>? _activeShift;
  Map<String, dynamic>? _lastZReport;
  List<Map<String, dynamic>> _shiftHistory = [];

  // SMS
  final TextEditingController _smsMsgCtrl = TextEditingController(
    text: 'Sayın {ad}, otoparkımızda acil bilgilendirme duyurusu yapılmıştır. ({plaka})',
  );
  final TextEditingController _extraPhonesCtrl = TextEditingController();
  String _targetGroup = 'ACTIVE_IN_LOT';
  String _smsCategory = 'EMERGENCY';
  String _broadcastChannel = 'SMS';
  List<Map<String, dynamic>> _smsPreview = [];
  List<Map<String, dynamic>> _smsLogs = [];
  Map<String, dynamic>? _lastBroadcastResult;

  bool _loading = true;
  bool _printingZ = false;
  String? _printNotice;
  bool _printErr = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _paidMode = context.read<ParkingProvider>().featurePaidTariffs;
    _tabs = TabController(length: _paidMode ? 2 : 1, vsync: this);
    _tabs.addListener(() {
      if (mounted && context.read<ParkingProvider>().adminUnlocked) {
        _loadAdminComms();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    _opNameCtrl.dispose();
    _openingCashCtrl.dispose();
    _countedCashCtrl.dispose();
    _shiftNoteCtrl.dispose();
    _smsMsgCtrl.dispose();
    _extraPhonesCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if ((!_loading || _error != null) && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final p = context.read<ParkingProvider>();
    try {
      if (_paidMode) {
        final cur = await p.api.get('/api/shifts/current');
        if (mounted && cur is Map) {
          _activeShift = cur['active'] == true && cur['shift'] is Map
              ? Map<String, dynamic>.from(cur['shift'] as Map)
              : null;
          if (_activeShift != null) {
            _countedCashCtrl.text =
                toDouble(_activeShift!['expected_drawer_cash']).toStringAsFixed(2);
          }
        }
      } else {
        _activeShift = null;
      }
      if (p.adminUnlocked) {
        await _loadAdminComms();
      }
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadAdminComms() async {
    final p = context.read<ParkingProvider>();
    if (!p.adminUnlocked) return;
    try {
      final results = await Future.wait([
        if (_paidMode) p.api.get('/api/admin/shifts', query: {'limit': 30}),
        p.api.post('/api/admin/sms/preview', {'target_group': _targetGroup}),
        p.api.get('/api/admin/sms/logs', query: {'limit': 100}),
      ]);
      if (!mounted) return;
      final offset = _paidMode ? 1 : 0;
      setState(() {
        _shiftHistory = _paidMode
            ? ((results[0] as List?) ?? [])
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
            : [];
        if (results[offset] is Map && results[offset]['recipients'] is List) {
          _smsPreview = (results[offset]['recipients'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        _smsLogs = ((results[offset + 1] as List?) ?? [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      });
    } catch (_) {}
  }

  Future<void> _openShift() async {
    final p = context.read<ParkingProvider>();
    setState(() => _error = null);
    try {
      await p.api.post('/api/shifts/open', {
        'operator_name': _opNameCtrl.text.trim(),
        'opening_cash': double.tryParse(_openingCashCtrl.text.trim()) ?? 0,
        if (_shiftNoteCtrl.text.trim().isNotEmpty) 'notes': _shiftNoteCtrl.text.trim(),
      });
      _shiftNoteCtrl.clear();
      _lastZReport = null;
      await p.refreshShift();
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _closeShift() async {
    final p = context.read<ParkingProvider>();
    final counted = double.tryParse(_countedCashCtrl.text.trim());
    if (counted == null || counted < 0) {
      setState(() => _error = 'Geçerli bir sayılan nakit tutarı girin.');
      return;
    }
    setState(() {
      _error = null;
      _printNotice = null;
      _printingZ = true;
    });
    try {
      final res = await p.api.post('/api/shifts/close', {
        'counted_cash': counted,
        'print_receipt': true,
        if (_shiftNoteCtrl.text.trim().isNotEmpty) 'notes': _shiftNoteCtrl.text.trim(),
      });
      if (res is Map) {
        _lastZReport = Map<String, dynamic>.from(res);
        final pr = res['print_result'];
        if (pr is Map) {
          if (pr['ok'] == true) {
            _printErr = false;
            _printNotice = 'Z-Raporu 80mm POS yazıcıdan yazdırıldı (${pr['host']}:${pr['port']}).';
          } else if (pr['error'] != null) {
            _printErr = true;
            _printNotice = 'Vardiya kapatıldı ancak Z-Raporu yazdırılamadı: ${pr['error']}';
          }
        }
      }
      _shiftNoteCtrl.clear();
      await p.refreshShift();
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _printingZ = false);
    }
  }

  Future<void> _printShiftZReport(int shiftId) async {
    final p = context.read<ParkingProvider>();
    setState(() {
      _printingZ = true;
      _error = null;
    });
    try {
      final res = await p.api.post('/api/shifts/$shiftId/print-z-report');
      if (!mounted) return;
      if (res is Map) {
        setState(() {
          _printErr = false;
          _printNotice = 'Z-Raporu (#$shiftId) 80mm POS yazıcıdan yazdırıldı (${res['host']}:${res['port']}).';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _printErr = true;
          _printNotice = 'Z-Raporu yazdırılamadı: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _printingZ = false);
    }
  }

  Future<void> _sendBroadcast() async {
    final msg = _smsMsgCtrl.text.trim();
    if (msg.length < 2) {
      setState(() => _error = 'SMS metni boş olamaz.');
      return;
    }
    final chTitle = switch (_broadcastChannel) {
      'WHATSAPP' => 'WhatsApp',
      'BOTH' => 'SMS + WhatsApp',
      _ => 'SMS',
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Toplu $chTitle Gönderimini Onayla'),
        content: Text(
          'Hedef kitlede ${_smsPreview.length} abone bulunuyor. $chTitle mesajını göndermek istediğinize emin misiniz?',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Vazgeç')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.amber, foregroundColor: Colors.black),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('$chTitle Gönder'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    final p = context.read<ParkingProvider>();
    final extras = _extraPhonesCtrl.text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    try {
      final res = await p.api.post('/api/admin/sms/broadcast', {
        'target_group': _targetGroup,
        'category': _smsCategory,
        'channel': _broadcastChannel,
        'message': msg,
        if (extras.isNotEmpty) 'extra_phones': extras,
      });
      if (res is Map) {
        _lastBroadcastResult = Map<String, dynamic>.from(res);
      }
      await _loadAdminComms();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                Icon(Icons.campaign_outlined, color: AppColors.amber, size: 19),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _paidMode
                        ? 'VARDİYA Z-RAPORU & TOPLU SMS'
                        : 'ACİL DURUM & TOPLU SMS',
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (_paidMode)
                  OutlinedButton.icon(
                    onPressed: () => p.openExternalUrl(p.displayUrl),
                    icon: const Icon(Icons.tv, size: 15),
                    label: const Text('Müşteri Ekranı'),
                  ),
                const SizedBox(width: 6),
                IconButton(tooltip: 'Yenile', onPressed: _load, icon: const Icon(Icons.refresh, size: 18)),
                IconButton(tooltip: 'Kapat', onPressed: widget.onClose, icon: const Icon(Icons.close, size: 19)),
              ],
            ),
          ),
          if (_paidMode)
            TabBar(
              controller: _tabs,
              tabs: const [
                Tab(text: 'Vardiya & Z-Raporu'),
                Tab(text: 'Acil Durum & Toplu SMS'),
              ],
            ),
          if (_error != null)
            Container(
              color: AppColors.red.withValues(alpha: 0.14),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Text(_error!, style: TextStyle(color: AppColors.red, fontSize: 12)),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _paidMode
                    ? TabBarView(
                        controller: _tabs,
                        children: [
                          _buildShiftTab(p),
                          _buildSmsTab(p),
                        ],
                      )
                    : _buildSmsTab(p),
          ),
        ],
      ),
    );
  }

  Widget _buildShiftTab(ParkingProvider p) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        if (_printNotice != null)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: (_printErr ? AppColors.amber : AppColors.blue).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: _printErr ? AppColors.amber : AppColors.blue),
            ),
            child: Row(
              children: [
                Icon(
                  _printErr ? Icons.print_disabled_outlined : Icons.print_outlined,
                  size: 16,
                  color: _printErr ? AppColors.amber : AppColors.blue,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _printNotice!,
                    style: TextStyle(
                      color: _printErr ? AppColors.amber : AppColors.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (_lastZReport != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.green.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.green),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'SON Z-RAPORU KESİLDİ',
                        style: TextStyle(color: AppColors.green, fontWeight: FontWeight.w800, fontSize: 12.5),
                      ),
                    ),
                    if (_lastZReport!['id'] != null)
                      OutlinedButton.icon(
                        onPressed: _printingZ ? null : () => _printShiftZReport(toInt(_lastZReport!['id'])),
                        icon: const Icon(Icons.print, size: 15),
                        label: const Text('Tekrar Yazdır'),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Operatör: ${_lastZReport!['operator_name']}  •  Beklenen Çekmece: ${money(toDouble(_lastZReport!['expected_drawer_cash']))}  •  Sayılan: ${money(toDouble(_lastZReport!['counted_cash']))}  •  Fark: ${money(toDouble(_lastZReport!['cash_diff']))}',
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
                if (_lastZReport!['by_source'] is Map) ...[
                  const SizedBox(height: 3),
                  Text(
                    _zReportChannelSummary(_lastZReport!['by_source'] as Map),
                    style: TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
                  ),
                ],
              ],
            ),
          ),
        if (_activeShift == null)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('YENİ VARDİYA BAŞLAT', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _opNameCtrl,
                        decoration: const InputDecoration(labelText: 'Operatör Adı'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _openingCashCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'Açılış Kasa Avansı (TL)'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _shiftNoteCtrl,
                  decoration: const InputDecoration(labelText: 'Açılış Notu (Opsiyonel)'),
                ),
                const SizedBox(height: 10),
                ElevatedButton.icon(
                  onPressed: _openShift,
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Vardiyayı Aç'),
                ),
              ],
            ),
          )
        else
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.green),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.badge_outlined, color: AppColors.green, size: 18),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'AÇIK VARDİYA: ${_activeShift!['operator_name']}',
                        style: TextStyle(color: AppColors.green, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _kpi('Avans', money(toDouble(_activeShift!['opening_cash']))),
                    _kpi('Nakit Tahsilat', money(toDouble(_activeShift!['expected_cash']))),
                    _kpi('POS Tahsilat', money(toDouble(_activeShift!['expected_pos']))),
                    _kpi('Beklenen Çekmece', money(toDouble(_activeShift!['expected_drawer_cash'])), AppColors.amber),
                    _kpi('Çıkış / Manuel / Muaf',
                        '${_activeShift!['exits_count'] ?? 0} / ${_activeShift!['manual_opens'] ?? 0} / ${_activeShift!['exempt_count'] ?? 0}'),
                    if (_activeShift!['by_source'] is Map) ...[
                      for (final ch in const [
                        ('WEB_CASHIER', 'Web Kasa', true),
                        ('DESKTOP_CASHIER', 'Masaüstü Kasa', false),
                        ('EXIT_DESK', 'Çıkış Kapısı', false),
                        ('KIOSK', 'Self-Servis Kiosk', false),
                      ])
                        _channelKpi(
                          ch.$2,
                          (_activeShift!['by_source'] as Map)[ch.$1] as Map?,
                          ch.$3 ? AppColors.blue : null,
                        ),
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _countedCashCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'Sayılan Fiziki Nakit (TL)'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _shiftNoteCtrl,
                        decoration: const InputDecoration(labelText: 'Kapanış Notu'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(backgroundColor: AppColors.amber, foregroundColor: Colors.black),
                  onPressed: _printingZ ? null : _closeShift,
                  icon: const Icon(Icons.receipt_long),
                  label: Text(_printingZ ? 'Z-Raporu Kesiliyor...' : 'Vardiyayı Kapat & Z-Raporu Kes'),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        Row(
          children: [
            const Text('GEÇMİŞ Z-RAPORLARI', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
            const Spacer(),
            if (!p.adminUnlocked)
              TextButton.icon(
                onPressed: () async {
                  if (await ensureAdminUnlocked(context) && mounted) await _loadAdminComms();
                },
                icon: const Icon(Icons.lock_open, size: 15),
                label: const Text('Geçmişi Aç (Yönetici)'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (p.adminUnlocked)
          ..._shiftHistory.map((sh) {
            final diff = toDouble(sh['cash_diff']);
            final diffColor = diff == 0 ? AppColors.green : (diff < 0 ? AppColors.red : AppColors.amber);
            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.surfaceAlt,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${sh['operator_name']} • ${sh['status']}',
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
                        Text(
                          'Nakit: ${money(toDouble(sh['expected_cash']))}  •  POS: ${money(toDouble(sh['expected_pos']))}  •  Manuel: ${sh['manual_opens']}',
                          style: TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                  if (sh['counted_cash'] != null)
                    Text(
                      'Fark: ${money(diff)}',
                      style: TextStyle(color: diffColor, fontWeight: FontWeight.w800, fontSize: 12),
                    ),
                  if (sh['status'] == 'CLOSED' && sh['id'] != null) ...[
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: '80mm POS Z-Raporu Yazdır',
                      onPressed: _printingZ ? null : () => _printShiftZReport(toInt(sh['id'])),
                      icon: Icon(Icons.print_outlined, size: 18, color: AppColors.blue),
                    ),
                  ],
                ],
              ),
            );
          }),
      ],
    );
  }

  String _zReportChannelSummary(Map bySource) {
    final parts = <String>[];
    for (final ch in const [
      ('WEB_CASHIER', 'Web Kasa'),
      ('DESKTOP_CASHIER', 'Masaüstü Kasa'),
      ('EXIT_DESK', 'Çıkış Kapısı'),
      ('KIOSK', 'Self-Servis Kiosk'),
    ]) {
      final b = bySource[ch.$1] as Map?;
      final tot = money(toDouble(b?['total']));
      final c = money(toDouble(b?['cash']));
      final p = money(toDouble(b?['pos']));
      final cnt = toInt(b?['count']);
      parts.add('${ch.$2}: $tot ($cnt ad | N:$c / K:$p)');
    }
    return 'Kanal Dağılımı — ${parts.join('  •  ')}';
  }

  Widget _channelKpi(String title, Map? bucket, [Color? color]) {
    final cnt = toInt(bucket?['count']);
    final tot = money(toDouble(bucket?['total']));
    final c = money(toDouble(bucket?['cash']));
    final p = money(toDouble(bucket?['pos']));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: AppColors.bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$title ($cnt ad)',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 10.5)),
          Text(tot,
              style: TextStyle(
                  color: color ?? AppColors.textPrimary, fontWeight: FontWeight.w800, fontSize: 13)),
          Text('Nakit: $c • Kart: $p',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 10)),
        ],
      ),
    );
  }

  Widget _kpi(String label, String val, [Color? color]) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: AppColors.bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(color: AppColors.textSecondary, fontSize: 10.5)),
          Text(val,
              style: TextStyle(
                  color: color ?? AppColors.textPrimary, fontWeight: FontWeight.w800, fontSize: 13)),
        ],
      ),
    );
  }

  Widget _buildSmsTab(ParkingProvider p) {
    if (!p.adminUnlocked) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_outline, size: 40, color: AppColors.amber),
            const SizedBox(height: 10),
            const Text('Acil durum / toplu SMS gönderimi yönetici PIN korumalıdır.'),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: () async {
                if (await ensureAdminUnlocked(context) && mounted) await _loadAdminComms();
              },
              icon: const Icon(Icons.lock_open),
              label: const Text('Yönetici Kilidini Aç'),
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        if (_lastBroadcastResult != null)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.green.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.green),
            ),
            child: Text(
              'Gönderim Özeti (${_lastBroadcastResult!['channel'] ?? 'SMS'}): ${_lastBroadcastResult!['sent']}/${_lastBroadcastResult!['total']} başarılı (${_lastBroadcastResult!['failed']} başarısız).',
              style: TextStyle(color: AppColors.green, fontWeight: FontWeight.w700),
            ),
          ),
        Row(
          children: [
            Expanded(
              flex: 2,
              child: InputDecorator(
                decoration: const InputDecoration(labelText: 'Hedef Kitle'),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isDense: true,
                    isExpanded: true,
                    value: _targetGroup,
                    items: const [
                      DropdownMenuItem(value: 'ACTIVE_IN_LOT', child: Text('Şu An İçerideki Aboneler')),
                      DropdownMenuItem(value: 'ALL_SUBSCRIBERS', child: Text('Tüm Aktif Aboneler')),
                      DropdownMenuItem(value: 'EXPIRING_SOON', child: Text('Süresi 7 Gün İçinde Bitenler')),
                    ],
                    onChanged: (v) async {
                      if (v == null) return;
                      setState(() => _targetGroup = v);
                      await _loadAdminComms();
                    },
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: InputDecorator(
                decoration: const InputDecoration(labelText: 'Kategori'),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isDense: true,
                    isExpanded: true,
                    value: _smsCategory,
                    items: const [
                      DropdownMenuItem(value: 'EMERGENCY', child: Text('Acil Durum')),
                      DropdownMenuItem(value: 'REMINDER', child: Text('Hatırlatma')),
                      DropdownMenuItem(value: 'CUSTOM', child: Text('Özel Duyuru')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _smsCategory = v);
                    },
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: InputDecorator(
                decoration: const InputDecoration(labelText: 'Kanal'),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isDense: true,
                    isExpanded: true,
                    value: _broadcastChannel,
                    items: const [
                      DropdownMenuItem(value: 'SMS', child: Text('SMS')),
                      DropdownMenuItem(value: 'WHATSAPP', child: Text('WhatsApp')),
                      DropdownMenuItem(value: 'BOTH', child: Text('SMS + WhatsApp')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _broadcastChannel = v);
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Hedef Önizleme: ${_smsPreview.length} alıcı (${_smsPreview.take(4).map((e) => e['owner_name']).join(', ')}${_smsPreview.length > 4 ? '...' : ''})',
          style: TextStyle(color: AppColors.blue, fontSize: 12, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            ActionChip(
              label: const Text('Şablon: Acil Tahliye'),
              onPressed: () {
                _smsCategory = 'EMERGENCY';
                _smsMsgCtrl.text =
                    'ACİL UYARI: Sayın {ad}, otoparkımızda teknik kontrol nedeniyle {plaka} aracınızı kısa sürede çekmeniz rica olunur.';
                setState(() {});
              },
            ),
            ActionChip(
              label: const Text('Şablon: Bakım / Kesinti'),
              onPressed: () {
                _smsCategory = 'CUSTOM';
                _smsMsgCtrl.text =
                    'BİLGİLENDİRME: Sayın {ad}, bu gece 01:00-03:00 arası otoparkta bakım çalışması yapılacaktır.';
                setState(() {});
              },
            ),
            ActionChip(
              label: const Text('Şablon: Abonelik Yenileme'),
              onPressed: () {
                _smsCategory = 'REMINDER';
                _smsMsgCtrl.text =
                    'HATIRLATMA: Sayın {ad}, {plaka} aboneliğiniz {bitis} tarihinde sona erecektir.';
                setState(() {});
              },
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _smsMsgCtrl,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'Mesaj Metni (Değişkenler: {ad}, {plaka}, {bitis}, {konum})',
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _extraPhonesCtrl,
          decoration: const InputDecoration(
            labelText: 'Ek Numaralar (Opsiyonel, virgülle: +90555...)',
          ),
        ),
        const SizedBox(height: 10),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(backgroundColor: AppColors.amber, foregroundColor: Colors.black),
          onPressed: _sendBroadcast,
          icon: const Icon(Icons.send),
          label: Text(
            'Seçili Kitleye ${_broadcastChannel == 'WHATSAPP' ? 'WhatsApp' : (_broadcastChannel == 'BOTH' ? 'SMS + WhatsApp' : 'SMS')} Gönder (${_smsPreview.length} abone)',
          ),
        ),
        const SizedBox(height: 16),
        const Text('SON BİLDİRİM LOGLARI', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
        const SizedBox(height: 8),
        ..._smsLogs.take(30).map((lg) {
          final ok = lg['status'] == 'SENT';
          return Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(ok ? Icons.check_circle : Icons.error,
                        size: 14, color: ok ? AppColors.green : AppColors.red),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${lg['recipient_phone']} (${lg['recipient_name'] ?? '-'}) • ${lg['channel']} • ${lg['category']}',
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text('${lg['message']}', style: TextStyle(color: AppColors.textSecondary, fontSize: 11.5)),
              ],
            ),
          );
        }),
      ],
    );
  }
}
