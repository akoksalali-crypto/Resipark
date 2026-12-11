import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../state/parking_provider.dart';
import '../../widgets/capture_image.dart';
import '../../widgets/vehicle_360_panel.dart';

class ReportsLogsDialog extends StatefulWidget {
  final VoidCallback onClose;
  const ReportsLogsDialog({super.key, required this.onClose});

  @override
  State<ReportsLogsDialog> createState() => _ReportsLogsDialogState();
}

class _ReportsLogsDialogState extends State<ReportsLogsDialog> {
  DateTime _start = DateTime.now();
  DateTime _end = DateTime.now();
  String _gateFilter = '';
  String _sourceFilter = '';

  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _report;
  List<Map<String, dynamic>> _sessions = [];
  List<Map<String, dynamic>> _logs = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadAll();
    });
  }

  Future<void> _loadAll() async {
    if ((!_loading || _error != null) && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final prov = context.read<ParkingProvider>();
      final api = prov.api;
      final paidMode = prov.featurePaidTariffs;
      final qRange = {'start': isoDate(_start), 'end': isoDate(_end)};
      final logsFuture = api.get('/api/admin/barrier-logs', query: {
        ...qRange,
        if (_gateFilter.isNotEmpty) 'gate': _gateFilter,
        if (_sourceFilter.isNotEmpty) 'source': _sourceFilter,
        'limit': 500,
      });
      if (paidMode) {
        final results = await Future.wait([
          api.get('/api/admin/reports/revenue', query: qRange),
          api.get('/api/admin/sessions', query: {...qRange, 'limit': 200}),
          logsFuture,
        ]);
        if (!mounted) return;
        _report = results[0] is Map ? Map<String, dynamic>.from(results[0] as Map) : null;
        _sessions = (results[1] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _logs = (results[2] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      } else {
        final logsRes = await logsFuture;
        if (!mounted) return;
        _report = null;
        _sessions = [];
        _logs = (logsRes as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (e) {
      if (mounted) _error = '$e';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _applyPreset(int daysBack) {
    final now = DateTime.now();
    setState(() {
      _end = now;
      _start = daysBack == 0 ? now : now.subtract(Duration(days: daysBack - 1));
    });
    _loadAll();
  }

  Future<void> _downloadCsv(String endpoint, String filename, {Map<String, dynamic>? query}) async {
    try {
      final bytes = await context.read<ParkingProvider>().api.downloadBytes(endpoint, query: query);
      final userHome = Platform.environment['USERPROFILE'];
      final dir = (userHome != null && Directory('$userHome\\Downloads').existsSync())
          ? Directory('$userHome\\Downloads')
          : Directory.systemTemp;
      final outPath = '${dir.path}${Platform.pathSeparator}$filename';
      await File(outPath).writeAsBytes(bytes, flush: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('CSV kaydedildi: $outPath')),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'CSV indirilemedi: $e');
    }
  }

  Future<void> _cleanupStaleSessions() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('48+ Saat Eski Oturumları Kapat'),
        content: const Text(
          '48 saatten uzun süredir açık kalmış (çıkış kaydı düşmemiş) oturumlar İPTAL olarak kapatılacak. Onaylıyor musunuz?',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Vazgeç')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.amber, foregroundColor: Colors.black),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Temizle'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final p = context.read<ParkingProvider>();
      final res = await p.api.post('/api/admin/maintenance/cleanup-stale-sessions', {'older_than_hours': 48});
      await p.refreshActive();
      await _loadAll();
      if (mounted && res is Map) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Kapatılan eski oturum sayısı: ${res['closed_count'] ?? 0}')),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final paidMode = context.watch<ParkingProvider>().featurePaidTariffs;
    final bodyContent = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Üst Bar
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.surfaceAlt,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
            border: Border(bottom: BorderSide(color: AppColors.border)),
          ),
          child: Row(
            children: [
              Icon(
                paidMode ? Icons.analytics_outlined : Icons.security_outlined,
                color: AppColors.green,
                size: 19,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  paidMode
                      ? 'Kasa Raporları & Bariyer Denetim Logları'
                      : 'Bariyer Denetim Logları',
                  style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: 'Kapat',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close),
                onPressed: widget.onClose,
              ),
            ],
          ),
        ),

        // Tarih Preset & Aralık Seçimi
        Container(
          color: AppColors.bg,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton(
                onPressed: () => _applyPreset(0),
                child: const Text('Bugün'),
              ),
              OutlinedButton(
                onPressed: () => _applyPreset(7),
                child: const Text('7 Gün'),
              ),
              OutlinedButton(
                onPressed: () => _applyPreset(30),
                child: const Text('30 Gün'),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.date_range, size: 16),
                label: Text('${fmtDate(_start)} - ${fmtDate(_end)}'),
                onPressed: () async {
                  final range = await showDateRangePicker(
                    context: context,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2050),
                    initialDateRange: DateTimeRange(start: _start, end: _end),
                  );
                  if (range != null) {
                    setState(() {
                      _start = range.start;
                      _end = range.end;
                    });
                    _loadAll();
                  }
                },
              ),
              if (paidMode)
                OutlinedButton.icon(
                  icon: const Icon(Icons.download, size: 15),
                  label: const Text('Gelir CSV'),
                  onPressed: () => _downloadCsv(
                    '/api/admin/export/revenue.csv',
                    'smartpark_gelir_${isoDate(_start)}_${isoDate(_end)}.csv',
                    query: {'start': isoDate(_start), 'end': isoDate(_end)},
                  ),
                ),
              OutlinedButton.icon(
                icon: const Icon(Icons.download, size: 15),
                label: Text(paidMode ? 'Abone CSV' : 'Sakin CSV'),
                onPressed: () => _downloadCsv(
                  '/api/admin/export/subscribers.csv',
                  'smartpark_aboneler.csv',
                ),
              ),
              OutlinedButton.icon(
                icon: Icon(Icons.cleaning_services_outlined, size: 15, color: AppColors.amber),
                label: const Text('48s+ Eski Temizle'),
                onPressed: _cleanupStaleSessions,
              ),
            ],
          ),
        ),

        if (paidMode)
          const TabBar(
            tabs: [
              Tab(text: 'Kasa & Gelir Raporu'),
              Tab(text: 'Bariyer Denetim Logları'),
            ],
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(10),
            child: Text(_error!, style: TextStyle(color: AppColors.red)),
          ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : paidMode
                  ? TabBarView(
                      children: [
                        _buildRevenueTab(),
                        _buildLogsTab(),
                      ],
                    )
                  : _buildLogsTab(),
        ),
      ],
    );

    return Card(
      child: paidMode
          ? DefaultTabController(length: 2, child: bodyContent)
          : bodyContent,
    );
  }

  Widget _buildRevenueTab() {
    final paidMode = context.watch<ParkingProvider>().featurePaidTariffs;
    final totals = _report?['totals'] is Map
        ? Map<String, dynamic>.from(_report!['totals'] as Map)
        : <String, dynamic>{};
    final daily = (_report?['daily'] as List? ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final manualOpens = totals['manual_opens'] is Map
        ? Map<String, dynamic>.from(totals['manual_opens'] as Map)
        : <String, dynamic>{};
    final bySource = totals['by_source'] is Map
        ? Map<String, dynamic>.from(totals['by_source'] as Map)
        : <String, dynamic>{};
    final manualTotal = toInt(manualOpens['ENTRY']) + toInt(manualOpens['EXIT']);
    final channelSpecs = [
      ('WEB_CASHIER', 'WEB KASA', AppColors.blue),
      ('DESKTOP_CASHIER', 'MASAÜSTÜ KASA', AppColors.purple),
      ('EXIT_DESK', 'ÇIKIŞ KAPISI', AppColors.green),
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _KpiCard(title: 'TOPLAM TAHSİLAT', value: money(toDouble(totals['total'])), color: AppColors.green),
              _KpiCard(title: 'OTOPARK GELİRİ', value: money(toDouble(totals['parking_revenue'])), color: AppColors.blue),
              _KpiCard(title: 'EK HİZMET GELİRİ', value: money(toDouble(totals['service_revenue'])), color: AppColors.purple),
              _KpiCard(title: 'NAKİT', value: money(toDouble(totals['cash'])), color: AppColors.green),
              _KpiCard(title: 'POS / KART', value: money(toDouble(totals['pos'])), color: AppColors.blue),
              _KpiCard(
                title: 'GİRİŞ / ÇIKIŞ',
                value: '${toInt(totals['entries'])} / ${toInt(totals['exits'])}',
                color: AppColors.textPrimary,
              ),
              _KpiCard(
                title: 'MANUEL AÇMA',
                value: '$manualTotal (G:${toInt(manualOpens['ENTRY'])} Ç:${toInt(manualOpens['EXIT'])})',
                color: manualTotal > 0 ? AppColors.red : AppColors.textSecondary,
              ),
              _KpiCard(
                title: 'MUAF TUTAR',
                value: money(toDouble(totals['manual_exempt_value'])),
                color: AppColors.amber,
              ),
            ],
          ),
          if (bySource.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Text('Tahsilat Kanal Dağılımı', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: channelSpecs.map((spec) {
                final src = bySource[spec.$1] is Map
                    ? Map<String, dynamic>.from(bySource[spec.$1] as Map)
                    : const <String, dynamic>{};
                return _KpiCard(
                  title: '${spec.$2} (${toInt(src['count'])} ad)',
                  value: money(toDouble(src['total'])),
                  subtitle: 'Nakit: ${money(toDouble(src['cash']))} • POS: ${money(toDouble(src['pos']))}',
                  color: spec.$3,
                );
              }).toList(),
            ),
          ],
          const SizedBox(height: 16),
          const Text('Günlük Gelir Dağılımı', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.border),
            ),
            child: daily.isEmpty
                ? Padding(
                    padding: EdgeInsets.all(18),
                    child: Center(
                      child: Text('Seçili tarih aralığında tahsilat kaydı yok.',
                          style: TextStyle(color: AppColors.textSecondary)),
                    ),
                  )
                : LayoutBuilder(
                    builder: (_, box) => SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minWidth: box.maxWidth),
                        child: DataTable(
                          columnSpacing: 16,
                          columns: const [
                            DataColumn(label: Text('Tarih')),
                            DataColumn(label: Text('Nakit')),
                            DataColumn(label: Text('POS')),
                            DataColumn(label: Text('Web Kasa')),
                            DataColumn(label: Text('Toplam')),
                            DataColumn(label: Text('Çıkış')),
                            DataColumn(label: Text('Ücretsiz')),
                          ],
                          rows: daily
                              .map(
                                (d) => DataRow(cells: [
                                  DataCell(Text(fmtDate(parseDt(d['date'])))),
                                  DataCell(Text(money(toDouble(d['cash'])))),
                                  DataCell(Text(money(toDouble(d['pos'])))),
                                  DataCell(Text(
                                    money(toDouble(d['web_cashier'])),
                                    style: TextStyle(color: AppColors.blue, fontWeight: FontWeight.w700),
                                  )),
                                  DataCell(Text(
                                    money(toDouble(d['total'])),
                                    style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.green),
                                  )),
                                  DataCell(Text('${toInt(d['exits'])}')),
                                  DataCell(Text('${toInt(d['free'])}')),
                                ]),
                              )
                              .toList(),
                        ),
                      ),
                    ),
                  ),
          ),
          const SizedBox(height: 18),
          const Text('Son Araç Oturumları', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.border),
            ),
            child: _sessions.isEmpty
                ? Padding(
                    padding: EdgeInsets.all(18),
                    child: Center(
                      child: Text('Kayıt yok.', style: TextStyle(color: AppColors.textSecondary)),
                    ),
                  )
                : LayoutBuilder(
                    builder: (_, box) => SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minWidth: box.maxWidth),
                        child: DataTable(
                          columnSpacing: 16,
                          columns: [
                            const DataColumn(label: Text('Plaka')),
                            const DataColumn(label: Text('Birim / Hedef')),
                            const DataColumn(label: Text('Giriş')),
                            const DataColumn(label: Text('Çıkış')),
                            const DataColumn(label: Text('Süre')),
                            DataColumn(label: Text(paidMode ? 'Ödeme' : 'Geçiş Tipi')),
                            if (paidMode) ...const [
                              DataColumn(label: Text('Kanal')),
                              DataColumn(label: Text('Tahsilat')),
                            ],
                            const DataColumn(label: Text('Durum')),
                            const DataColumn(label: Text('360°')),
                          ],
                          rows: _sessions.take(50).map((s) {
                            final method = s['payment_method']?.toString();
                            final status = s['status']?.toString() ?? '';
                            final preSrc = s['prepay_source']?.toString();
                            final paySrc = s['payment_source']?.toString();
                            final preAmt = toDouble(s['prepay_amount']);
                            final srcText = (preAmt > 0 && preSrc != null && paySrc != null && preSrc != paySrc)
                                ? '${paymentSourceText(preSrc, s['collector_label'])} + ${paymentSourceText(paySrc)}'
                                : paymentSourceText(paySrc ?? preSrc, s['collector_label']);
                            return DataRow(cells: [
                              DataCell(Text(
                                plateDisplay(s['plate_number'] as String?),
                                style: const TextStyle(fontFamily: 'Consolas', fontWeight: FontWeight.w700),
                              )),
                              DataCell(Text(
                                (s['visit_unit_label'] ?? '').toString().trim().isNotEmpty
                                    ? '${s['visit_unit_label']}'
                                    : '-',
                              )),
                              DataCell(Text(fmtDateTime(parseDt(s['entry_time'])))),
                              DataCell(Text(fmtDateTime(parseDt(s['exit_time'])))),
                              DataCell(Text(durationText(toInt(s['duration_minutes'])))),
                              DataCell(Text(method == null ? '-' : (methodLabels[method] ?? method))),
                              if (paidMode) ...[
                                DataCell(Text(srcText)),
                                DataCell(Text(money(toDouble(s['paid_amount'])))),
                              ],
                              DataCell(Text(statusLabels[status] ?? status)),
                              DataCell(
                                IconButton(
                                  tooltip: '360° Delil Görünümü',
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(Icons.threesixty_rounded, size: 17, color: AppColors.blue),
                                  onPressed: () => openVehicle360Modal(
                                    context,
                                    initialSessionId: toInt(s['id']),
                                    initialPlate: s['plate_number']?.toString(),
                                  ),
                                ),
                              ),
                            ]);
                          }).toList(),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogsTab() {
    return Column(
      children: [
        Container(
          width: double.infinity,
          color: AppColors.surfaceAlt,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Kapı:', style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
                  const SizedBox(width: 6),
                  SizedBox(
                    width: 120,
                    child: InputDecorator(
                      decoration: const InputDecoration(),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          isDense: true,
                          value: _gateFilter,
                          items: const [
                            DropdownMenuItem(value: '', child: Text('Tümü')),
                            DropdownMenuItem(value: 'ENTRY', child: Text('Giriş')),
                            DropdownMenuItem(value: 'EXIT', child: Text('Çıkış')),
                          ],
                          onChanged: (v) {
                            setState(() => _gateFilter = v ?? '');
                            _loadAll();
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Kaynak:', style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
                  const SizedBox(width: 6),
                  SizedBox(
                    width: 195,
                    child: InputDecorator(
                      decoration: const InputDecoration(),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          isDense: true,
                          value: _sourceFilter,
                          items: [
                            const DropdownMenuItem(value: '', child: Text('Tümü')),
                            ...sourceLabels.entries.map(
                              (e) => DropdownMenuItem(value: e.key, child: Text(e.value)),
                            ),
                          ],
                          onChanged: (v) {
                            setState(() => _sourceFilter = v ?? '');
                            _loadAll();
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Text('${_logs.length} kayıt', style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: _logs.isEmpty
              ? Center(
                  child: Text('Bariyer logu bulunamadı.', style: TextStyle(color: AppColors.textSecondary)),
                )
              : LayoutBuilder(
                  builder: (_, box) => SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minWidth: box.maxWidth - 24),
                        child: DataTable(
                          columnSpacing: 16,
                          columns: const [
                            DataColumn(label: Text('Zaman')),
                            DataColumn(label: Text('Kapı')),
                            DataColumn(label: Text('Tetik Kaynağı')),
                            DataColumn(label: Text('Plaka')),
                            DataColumn(label: Text('Kanıt')),
                            DataColumn(label: Text('Notlar')),
                          ],
                          rows: _logs.map((l) {
                            final src = l['trigger_source']?.toString() ?? '';
                            final isManual = src == 'MANUAL_OVERRIDE';
                            final gate = l['gate']?.toString() ?? '';
                            final hasImg = l['image_path'] != null || l['rear_image_path'] != null;
                            return DataRow(
                              color: isManual
                                  ? WidgetStateProperty.all(AppColors.red.withValues(alpha: 0.08))
                                  : null,
                              cells: [
                                DataCell(Text(fmtDateTime(parseDt(l['created_at'])))),
                                DataCell(Text(gateLabels[gate] ?? gate)),
                                DataCell(Text(
                                  sourceLabels[src] ?? src,
                                  style: TextStyle(
                                    fontWeight: isManual ? FontWeight.w800 : FontWeight.w500,
                                    color: isManual ? AppColors.red : AppColors.textPrimary,
                                  ),
                                )),
                                DataCell(Text(
                                  l['plate_number'] == null
                                      ? '-'
                                      : plateDisplay(l['plate_number'] as String?),
                                  style: const TextStyle(fontFamily: 'Consolas'),
                                )),
                                DataCell(
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (hasImg)
                                        OutlinedButton.icon(
                                          onPressed: () => _showLogPhotoDialog(l),
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: isManual ? AppColors.amber : AppColors.blue,
                                            side: BorderSide(
                                              color: isManual ? AppColors.amber : AppColors.blue,
                                            ),
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                          ),
                                          icon: const Icon(Icons.photo_camera_outlined, size: 15),
                                          label: const Text('Fotoğraf', style: TextStyle(fontSize: 11.5)),
                                        )
                                      else
                                        Text('-', style: TextStyle(color: AppColors.textSecondary)),
                                      if ((l['plate_number'] ?? '').toString().isNotEmpty) ...[
                                        const SizedBox(width: 4),
                                        IconButton(
                                          tooltip: '360° Delil Görünümü',
                                          visualDensity: VisualDensity.compact,
                                          icon: Icon(Icons.threesixty_rounded, size: 16, color: AppColors.blue),
                                          onPressed: () => openVehicle360Modal(
                                            context,
                                            initialPlate: l['plate_number']?.toString(),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                DataCell(Text('${l['notes'] ?? '-'}')),
                              ],
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Future<void> _showLogPhotoDialog(Map<String, dynamic> log) async {
    final gate = log['gate']?.toString() ?? '';
    final src = log['trigger_source']?.toString() ?? '';
    final plate = log['plate_number'] as String?;
    final img = log['image_path'] as String?;
    final rearImg = log['rear_image_path'] as String?;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          'Bariyer Kanıtı — ${gateLabels[gate] ?? gate} (${sourceLabels[src] ?? src})',
        ),
        content: SizedBox(
          width: rearImg != null ? 720 : 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Zaman: ${fmtDateTime(parseDt(log['created_at']))}  •  Plaka: ${plate == null ? '-' : plateDisplay(plate)}',
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              if ((log['notes'] ?? '').toString().isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  'Not: ${log['notes']}',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                ),
              ],
              const SizedBox(height: 12),
              SizedBox(
                height: 260,
                child: Row(
                  children: [
                    Expanded(
                      child: CaptureImage(
                        imagePath: img,
                        placeholder: 'Ön kamera fotoğrafı yok',
                        badgeText: 'ÖN KAMERA KANITI',
                      ),
                    ),
                    if (rearImg != null) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: CaptureImage(
                          imagePath: rearImg,
                          placeholder: 'Arka kamera fotoğrafı yok',
                          badgeText: 'ARKA KAMERA KANITI',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          ElevatedButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Kapat')),
        ],
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  final String title;
  final String value;
  final String? subtitle;
  final Color color;

  const _KpiCard({required this.title, required this.value, this.subtitle, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: subtitle != null ? 230 : 162,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(color: AppColors.textSecondary, fontSize: 10.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(
            value,
            style: TextStyle(color: color, fontSize: 16, fontWeight: FontWeight.w900, fontFamily: 'Consolas'),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(subtitle!, style: TextStyle(color: AppColors.textSecondary, fontSize: 11)),
          ],
        ],
      ),
    );
  }
}
