import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/formatters.dart';
import '../core/theme.dart';
import '../state/parking_provider.dart';

class AnalyticsScreen extends StatefulWidget {
  final VoidCallback? onClose;
  final bool isExpandedModal;

  const AnalyticsScreen({
    super.key,
    this.onClose,
    this.isExpandedModal = false,
  });

  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> {
  bool _downloadingCsv = false;
  List<Map<String, dynamic>> _blocks = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final p = context.read<ParkingProvider>();
      if (p.analyticsData == null && !p.analyticsLoading) {
        p.fetchAnalyticsSummary();
      }
      if (!p.featurePaidTariffs && p.featurePoolQuotas) {
        _loadBlocksOccupancy(p);
      }
    });
  }

  Future<void> _loadBlocksOccupancy(ParkingProvider p) async {
    try {
      final res = await p.api.get('/api/blocks');
      if (!mounted || res is! List) return;
      setState(() {
        _blocks = res.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      });
    } catch (_) {}
  }

  Future<void> _pickCustomRange(ParkingProvider p) async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(2050),
      initialDateRange: DateTimeRange(
        start: p.analyticsStartDate,
        end: p.analyticsEndDate,
      ),
    );
    if (range != null && mounted) {
      await p.selectAnalyticsPreset(
        AnalyticsDatePreset.custom,
        customStart: range.start,
        customEnd: range.end,
      );
    }
  }

  Future<void> _downloadCsv(ParkingProvider p) async {
    if (_downloadingCsv) return;
    setState(() => _downloadingCsv = true);
    try {
      final path = await p.downloadAnalyticsCsv();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Analitik CSV kaydedildi: $path')),
      );
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppColors.red,
          content: Text('CSV indirilemedi: $err'),
        ),
      );
    } finally {
      if (mounted) setState(() => _downloadingCsv = false);
    }
  }

  void _openExpandedModal(ParkingProvider p) {
    final size = MediaQuery.sizeOf(context);
    showDialog<void>(
      context: context,
      builder: (dlgCtx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(18),
        child: SizedBox(
          width: math.min(1560.0, size.width * 0.96),
          height: math.min(980.0, size.height * 0.94),
          child: ChangeNotifierProvider<ParkingProvider>.value(
            value: p,
            child: AnalyticsScreen(
              isExpandedModal: true,
              onClose: () => Navigator.of(dlgCtx).pop(),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    final data = p.analyticsData;
    final kpis = _asMap(data?['kpis']);
    final hourly = _asMap(data?['hourly']);
    final tariffs = _asMap(data?['tariffs']);
    final shifts = _asMap(data?['shifts']);
    final prevPeriod = _asMap(data?['previous_period']);

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Başlık çubuğu
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                Icon(Icons.insights_outlined, color: AppColors.blue, size: 19),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.featurePaidTariffs
                            ? 'Gelişmiş Gelir, Doluluk & Vardiya Analitiği'
                            : 'Araç Trafiği & Saatlik Doluluk Özeti',
                        style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        prevPeriod.isNotEmpty
                            ? 'Dönem: ${fmtDate(p.analyticsStartDate)} - ${fmtDate(p.analyticsEndDate)}  •  Kıyas: ${prevPeriod['start_date']} .. ${prevPeriod['end_date']}'
                            : 'Dönem: ${fmtDate(p.analyticsStartDate)} - ${fmtDate(p.analyticsEndDate)}',
                        style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Yenile',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.refresh, size: 18),
                  onPressed: p.analyticsLoading ? null : () => p.fetchAnalyticsSummary(),
                ),
                if (!widget.isExpandedModal)
                  IconButton(
                    tooltip: 'Geniş Görünüm',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.open_in_full, size: 18),
                    onPressed: () => _openExpandedModal(p),
                  ),
                if (widget.onClose != null)
                  IconButton(
                    tooltip: widget.isExpandedModal ? 'Tam Görünümden Çık' : 'Kapat',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(widget.isExpandedModal ? Icons.close_fullscreen : Icons.close, size: 19),
                    onPressed: widget.onClose,
                  ),
              ],
            ),
          ),

          // Filtre ve dışa aktarma şeridi
          Container(
            color: AppColors.bg,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _PresetBtn(
                  label: 'Bugün',
                  active: p.selectedDateRangePreset == AnalyticsDatePreset.today,
                  onTap: () => p.selectAnalyticsPreset(AnalyticsDatePreset.today),
                ),
                _PresetBtn(
                  label: 'Son 7 Gün',
                  active: p.selectedDateRangePreset == AnalyticsDatePreset.last7,
                  onTap: () => p.selectAnalyticsPreset(AnalyticsDatePreset.last7),
                ),
                _PresetBtn(
                  label: 'Son 30 Gün',
                  active: p.selectedDateRangePreset == AnalyticsDatePreset.last30,
                  onTap: () => p.selectAnalyticsPreset(AnalyticsDatePreset.last30),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.date_range, size: 15),
                  label: Text(
                    p.selectedDateRangePreset == AnalyticsDatePreset.custom
                        ? '${fmtDate(p.analyticsStartDate)} - ${fmtDate(p.analyticsEndDate)}'
                        : 'Tarih Seç',
                    style: const TextStyle(fontSize: 12),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: p.selectedDateRangePreset == AnalyticsDatePreset.custom
                        ? AppColors.blue
                        : AppColors.textPrimary,
                    side: BorderSide(
                      color: p.selectedDateRangePreset == AnalyticsDatePreset.custom
                          ? AppColors.blue
                          : AppColors.border,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                  onPressed: () => _pickCustomRange(p),
                ),
                ElevatedButton.icon(
                  icon: _downloadingCsv
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.download, size: 15),
                  label: const Text('CSV / Excel İndir', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.green,
                    foregroundColor: AppColors.onAccent,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  onPressed: _downloadingCsv ? null : () => _downloadCsv(p),
                ),
              ],
            ),
          ),

          if (p.analyticsError != null)
            Container(
              margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: AppColors.red.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.red.withValues(alpha: 0.5)),
              ),
              child: Text(
                p.analyticsError!,
                style: TextStyle(color: AppColors.red, fontSize: 12),
              ),
            ),

          Expanded(
            child: p.analyticsLoading && data == null
                ? const Center(child: CircularProgressIndicator())
                : data == null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.insights_outlined, size: 40, color: AppColors.textSecondary),
                            const SizedBox(height: 8),
                            Text(
                              p.featurePaidTariffs
                                  ? 'Analitik verisi henüz yüklenmedi.'
                                  : 'Trafik & doluluk verisi henüz yüklenmedi.',
                              style: TextStyle(color: AppColors.textSecondary),
                            ),
                            const SizedBox(height: 10),
                            OutlinedButton(
                              onPressed: () => p.fetchAnalyticsSummary(),
                              child: const Text('Verileri Yükle'),
                            ),
                          ],
                        ),
                      )
                    : SingleChildScrollView(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (p.analyticsLoading)
                              const Padding(
                                padding: EdgeInsets.only(bottom: 8),
                                child: LinearProgressIndicator(minHeight: 2),
                              ),
                            _buildKpiRow(kpis, hourly, paidMode: p.featurePaidTariffs),
                            const SizedBox(height: 12),
                            if (!p.featurePaidTariffs && p.featurePoolQuotas && _blocks.isNotEmpty) ...[
                              _buildBlocksOccupancyCard(),
                              const SizedBox(height: 12),
                            ],
                            HourlyOccupancyChart(hourly: hourly),
                            if (p.featurePaidTariffs) ...[
                              const SizedBox(height: 12),
                              TariffProfitabilityChart(tariffs: tariffs),
                              const SizedBox(height: 12),
                              ShiftComparisonChart(shiftsData: shifts),
                            ],
                          ],
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildBlocksOccupancyCard() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.apartment_outlined, size: 16, color: AppColors.blue),
              const SizedBox(width: 6),
              const Text(
                'Blok Bazlı Anlık Doluluk Özeti',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ..._blocks.map((b) {
            final actC = toInt(b['active_count']);
            final totalQ = toInt(b['total_quota']);
            final units = toInt(b['unit_count']);
            final ratio = totalQ > 0 ? (actC / totalQ) : 0.0;
            final barColor = ratio >= 1.0
                ? AppColors.red
                : (ratio >= 0.7 ? AppColors.amber : AppColors.green);
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${b['name']} ($units birim)',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                      Text(
                        'İçeride: $actC / $totalQ',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: barColor),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: ratio.clamp(0.0, 1.0),
                      minHeight: 6,
                      backgroundColor: AppColors.border.withValues(alpha: 0.45),
                      valueColor: AlwaysStoppedAnimation<Color>(barColor),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildKpiRow(
    Map<String, dynamic> kpis,
    Map<String, dynamic> hourly, {
    required bool paidMode,
  }) {
    final totalRev = toDouble(kpis['total_revenue']);
    final avgTicket = toDouble(kpis['avg_ticket_value']);
    final peakHour = (kpis['peak_hour_label'] ?? '00:00').toString();
    final peakPct = toDouble(kpis['peak_occupancy_rate_pct']);
    final srvShare = toDouble(kpis['services_share_pct']);

    final hoursList = (hourly['hours'] is List)
        ? (hourly['hours'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const <Map<String, dynamic>>[];
    final totalEntries = hoursList.fold<int>(0, (s, e) => s + toInt(e['entries_total']));
    final totalExits = hoursList.fold<int>(0, (s, e) => s + toInt(e['exits_total']));
    final wvw = _asMap(hourly['weekday_vs_weekend']);
    final wdAvg = toDouble(wvw['weekday_avg_occupancy']);
    final wdPct = toDouble(wvw['weekday_occupancy_rate_pct']);
    final wdPeak = toInt(wvw['weekday_peak_occupancy']);
    final weAvg = toDouble(wvw['weekend_avg_occupancy']);
    final wePct = toDouble(wvw['weekend_occupancy_rate_pct']);
    final wePeak = toInt(wvw['weekend_peak_occupancy']);

    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = constraints.maxWidth >= 820
            ? 4
            : constraints.maxWidth >= 460
                ? 2
                : 1;
        final cardWidth = (constraints.maxWidth - (cols - 1) * 8) / cols;
        final cards = paidMode
            ? [
                _AnalyticsKpiCard(
                  title: 'TOPLAM CİRO',
                  value: money(totalRev),
                  subtitle: 'Önceki: ${money(toDouble(kpis['total_revenue_prev']))}',
                  deltaPct: toDouble(kpis['total_revenue_delta_pct']),
                  accent: AppColors.green,
                  icon: Icons.payments_outlined,
                ),
                _AnalyticsKpiCard(
                  title: 'ARAÇ BAŞI ORT. GELİR',
                  value: money(avgTicket),
                  subtitle: 'Önceki: ${money(toDouble(kpis['avg_ticket_value_prev']))}',
                  deltaPct: toDouble(kpis['avg_ticket_value_delta_pct']),
                  accent: AppColors.blue,
                  icon: Icons.receipt_long_outlined,
                ),
                _AnalyticsKpiCard(
                  title: 'ZİRVE DOLULUK SAATİ',
                  value: '$peakHour • %${peakPct.toStringAsFixed(1)}',
                  subtitle: 'Anlık Zirve: ${toInt(kpis['peak_occupancy'])} araç',
                  deltaPct: toDouble(kpis['peak_occupancy_delta_pct']),
                  accent: AppColors.amber,
                  icon: Icons.directions_car_filled_outlined,
                ),
                _AnalyticsKpiCard(
                  title: 'EK HİZMET CİRO PAYI',
                  value: '%${srvShare.toStringAsFixed(1)}',
                  subtitle: 'Tutar: ${money(toDouble(kpis['services_total']))}',
                  deltaPct: toDouble(kpis['services_share_delta_pct']),
                  deltaSuffix: ' puan',
                  accent: AppColors.purple,
                  icon: Icons.local_car_wash_outlined,
                ),
              ]
            : [
                _AnalyticsKpiCard(
                  title: 'ZİRVE DOLULUK SAATİ',
                  value: '$peakHour • %${peakPct.toStringAsFixed(1)}',
                  subtitle: 'Anlık Zirve: ${toInt(kpis['peak_occupancy'])} araç',
                  deltaPct: toDouble(kpis['peak_occupancy_delta_pct']),
                  accent: AppColors.amber,
                  icon: Icons.directions_car_filled_outlined,
                ),
                _AnalyticsKpiCard(
                  title: 'DÖNEM TOPLAM GİRİŞ',
                  value: '$totalEntries araç',
                  subtitle: 'Tamamlanan Çıkış: $totalExits araç',
                  accent: AppColors.green,
                  icon: Icons.login_outlined,
                ),
                _AnalyticsKpiCard(
                  title: 'HAFTA İÇİ ORT. DOLULUK',
                  value: '${wdAvg.toStringAsFixed(1)} araç',
                  subtitle: '%${wdPct.toStringAsFixed(1)} kapasite • Zirve: $wdPeak',
                  accent: AppColors.blue,
                  icon: Icons.calendar_view_week_outlined,
                ),
                _AnalyticsKpiCard(
                  title: 'HAFTA SONU ORT. DOLULUK',
                  value: '${weAvg.toStringAsFixed(1)} araç',
                  subtitle: '%${wePct.toStringAsFixed(1)} kapasite • Zirve: $wePeak',
                  accent: AppColors.purple,
                  icon: Icons.weekend_outlined,
                ),
              ];
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: cards
              .map((c) => SizedBox(width: cardWidth, child: c))
              .toList(growable: false),
        );
      },
    );
  }
}

class _PresetBtn extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _PresetBtn({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        backgroundColor: active ? AppColors.blue.withValues(alpha: 0.16) : Colors.transparent,
        foregroundColor: active ? AppColors.blue : AppColors.textPrimary,
        side: BorderSide(color: active ? AppColors.blue : AppColors.border),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      ),
      onPressed: onTap,
      child: Text(
        label,
        style: TextStyle(fontSize: 12, fontWeight: active ? FontWeight.w800 : FontWeight.w600),
      ),
    );
  }
}

class _AnalyticsKpiCard extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final double? deltaPct;
  final String deltaSuffix;
  final Color accent;
  final IconData icon;

  const _AnalyticsKpiCard({
    required this.title,
    required this.value,
    required this.subtitle,
    this.deltaPct,
    this.deltaSuffix = '%',
    required this.accent,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final dp = deltaPct ?? 0.0;
    final positive = dp > 0.05;
    final negative = dp < -0.05;
    final badgeColor = positive
        ? AppColors.green
        : negative
            ? AppColors.red
            : AppColors.textSecondary;
    final sign = dp > 0 ? '+' : '';
    final badgeText = '$sign${dp.toStringAsFixed(1)}$deltaSuffix';

    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: accent),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textSecondary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (deltaPct != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: badgeColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: badgeColor.withValues(alpha: 0.5)),
                  ),
                  child: Text(
                    badgeText,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: badgeColor,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w900,
              color: accent,
            ),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: TextStyle(fontSize: 10.5, color: AppColors.textSecondary),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

// =========================================================================
// GRAFİK 1: SAATLİK DOLULUK YOĞUNLUĞU + HAFTA İÇİ / HAFTA SONU ŞERİDİ
// =========================================================================

class HourlyOccupancyChart extends StatefulWidget {
  final Map<String, dynamic> hourly;

  const HourlyOccupancyChart({super.key, required this.hourly});

  @override
  State<HourlyOccupancyChart> createState() => _HourlyOccupancyChartState();
}

class _HourlyOccupancyChartState extends State<HourlyOccupancyChart> {
  int? _hoveredHour;

  @override
  Widget build(BuildContext context) {
    final hours = _asMapList(widget.hourly['hours']);
    final capacity = math.max(1, toInt(widget.hourly['capacity']));
    final wdWe = _asMap(widget.hourly['weekday_vs_weekend']);
    final byWeekday = _asMapList(widget.hourly['by_weekday']);
    final hoveredItem = (_hoveredHour != null && _hoveredHour! >= 0 && _hoveredHour! < hours.length)
        ? hours[_hoveredHour!]
        : null;

    return _SectionCard(
      title: 'Saatlik Doluluk Yoğunluğu & Giriş/Çıkış Akışı (00:00 – 23:00)',
      icon: Icons.bar_chart_rounded,
      accent: AppColors.blue,
      trailing: Wrap(
        spacing: 10,
        children: [
          _LegendDot(color: AppColors.blue, label: 'Ort. Doluluk'),
          _LegendDot(color: AppColors.amber, label: 'Zirve Eğrisi'),
          Text(
            'Kapasite: $capacity',
            style: TextStyle(fontSize: 11, color: AppColors.textSecondary, fontWeight: FontWeight.w600),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 215,
            child: LayoutBuilder(
              builder: (context, constraints) {
                const leftPad = 36.0;
                const rightPad = 10.0;
                final plotW = math.max(1.0, constraints.maxWidth - leftPad - rightPad);

                return MouseRegion(
                  onExit: (_) {
                    if (_hoveredHour != null) setState(() => _hoveredHour = null);
                  },
                  onHover: (event) {
                    if (hours.isEmpty) return;
                    final relX = event.localPosition.dx - leftPad;
                    if (relX < 0 || relX > plotW) {
                      if (_hoveredHour != null) setState(() => _hoveredHour = null);
                      return;
                    }
                    final idx = (relX / plotW * 24).floor().clamp(0, hours.length - 1);
                    if (_hoveredHour != idx) setState(() => _hoveredHour = idx);
                  },
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _HourlyChartPainter(
                            hours: hours,
                            capacity: capacity,
                            hoveredIndex: _hoveredHour,
                            barColor: AppColors.blue,
                            peakColor: AppColors.amber,
                            gridColor: AppColors.border,
                            textColor: AppColors.textSecondary,
                            highlightColor: AppColors.textPrimary,
                          ),
                        ),
                      ),
                      if (hoveredItem != null)
                        Positioned(
                          top: 4,
                          right: 8,
                          child: IgnorePointer(
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                              decoration: BoxDecoration(
                                color: AppColors.surface.withValues(alpha: 0.96),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: AppColors.blue),
                              ),
                              child: DefaultTextStyle(
                                style: TextStyle(fontSize: 11, color: AppColors.textPrimary),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      'Saat ${hoveredItem['label'] ?? ''}',
                                      style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.blue),
                                    ),
                                    Text(
                                      'Ort. Doluluk: ${toDouble(hoveredItem['avg_occupancy']).toStringAsFixed(1)} araç (%${toDouble(hoveredItem['occupancy_rate_pct']).toStringAsFixed(1)})',
                                    ),
                                    Text(
                                      'Zirve: ${toInt(hoveredItem['peak_occupancy'])} araç  •  Giriş/Çıkış: ${toDouble(hoveredItem['avg_entries']).toStringAsFixed(1)} / ${toDouble(hoveredItem['avg_exits']).toStringAsFixed(1)}',
                                      style: TextStyle(color: AppColors.textSecondary),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          // Hafta İçi / Hafta Sonu Yoğunluk Özeti
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.bg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.date_range_outlined, size: 14, color: AppColors.blue),
                        const SizedBox(width: 5),
                        const Text(
                          'Hafta İçi / Hafta Sonu Yoğunluk:',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _MiniStatBadge(
                          label: 'Hafta İçi',
                          value:
                              'Ort. ${toDouble(wdWe['weekday_avg_occupancy']).toStringAsFixed(1)} (%${toDouble(wdWe['weekday_occupancy_rate_pct']).toStringAsFixed(1)}) • Zirve ${toInt(wdWe['weekday_peak_occupancy'])}',
                          color: AppColors.blue,
                        ),
                        _MiniStatBadge(
                          label: 'Hafta Sonu',
                          value:
                              'Ort. ${toDouble(wdWe['weekend_avg_occupancy']).toStringAsFixed(1)} (%${toDouble(wdWe['weekend_occupancy_rate_pct']).toStringAsFixed(1)}) • Zirve ${toInt(wdWe['weekend_peak_occupancy'])}',
                          color: AppColors.amber,
                        ),
                      ],
                    ),
                  ],
                ),
                if (byWeekday.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: byWeekday.map((d) {
                      final pct = toDouble(d['occupancy_rate_pct']).clamp(0.0, 100.0);
                      final isWeekend = d['is_weekend'] == true;
                      final col = isWeekend ? AppColors.amber : AppColors.blue;
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Column(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: Container(
                                  height: 8,
                                  color: AppColors.surfaceAlt,
                                  alignment: Alignment.centerLeft,
                                  child: FractionallySizedBox(
                                    widthFactor: pct <= 0 ? 0.02 : (pct / 100.0),
                                    child: Container(color: col),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '${d['label'] ?? ''} %${pct.toStringAsFixed(0)}',
                                style: TextStyle(fontSize: 9.5, color: AppColors.textSecondary),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      );
                    }).toList(growable: false),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HourlyChartPainter extends CustomPainter {
  final List<Map<String, dynamic>> hours;
  final int capacity;
  final int? hoveredIndex;
  final Color barColor;
  final Color peakColor;
  final Color gridColor;
  final Color textColor;
  final Color highlightColor;

  _HourlyChartPainter({
    required this.hours,
    required this.capacity,
    required this.hoveredIndex,
    required this.barColor,
    required this.peakColor,
    required this.gridColor,
    required this.textColor,
    required this.highlightColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 36.0;
    const rightPad = 10.0;
    const topPad = 14.0;
    const bottomPad = 24.0;

    final plotW = math.max(1.0, size.width - leftPad - rightPad);
    final plotH = math.max(1.0, size.height - topPad - bottomPad);

    double maxVal = 1.0;
    for (final h in hours) {
      maxVal = math.max(maxVal, toDouble(h['peak_occupancy']));
      maxVal = math.max(maxVal, toDouble(h['avg_occupancy']));
    }
    final yMax = math.max(4.0, (maxVal * 1.15).ceilToDouble());

    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.5)
      ..strokeWidth = 1;

    for (var i = 0; i <= 4; i++) {
      final frac = i / 4.0;
      final y = topPad + plotH * (1 - frac);
      canvas.drawLine(Offset(leftPad, y), Offset(leftPad + plotW, y), gridPaint);
      final labelVal = (yMax * frac).round();
      _drawText(
        canvas,
        '$labelVal',
        Offset(2, y - 6),
        TextStyle(color: textColor, fontSize: 9.5),
        maxWidth: leftPad - 6,
        align: TextAlign.right,
      );
    }

    if (hours.isEmpty) return;

    final slotW = plotW / 24.0;
    final barW = math.max(3.0, slotW * 0.56);
    final peakPoints = <Offset>[];

    for (var i = 0; i < hours.length && i < 24; i++) {
      final item = hours[i];
      final avg = toDouble(item['avg_occupancy']);
      final peak = toDouble(item['peak_occupancy']);
      final cx = leftPad + slotW * (i + 0.5);
      final isHover = hoveredIndex == i;

      if (isHover) {
        canvas.drawRect(
          Rect.fromLTWH(leftPad + slotW * i, topPad, slotW, plotH),
          Paint()..color = highlightColor.withValues(alpha: 0.06),
        );
      }

      final barH = (avg / yMax).clamp(0.0, 1.0) * plotH;
      final barRect = RRect.fromRectAndCorners(
        Rect.fromLTWH(cx - barW / 2, topPad + plotH - barH, barW, barH),
        topLeft: const Radius.circular(3),
        topRight: const Radius.circular(3),
      );
      canvas.drawRRect(
        barRect,
        Paint()..color = isHover ? barColor : barColor.withValues(alpha: 0.72),
      );

      final py = topPad + plotH - (peak / yMax).clamp(0.0, 1.0) * plotH;
      peakPoints.add(Offset(cx, py));

      if (i % 3 == 0 || isHover) {
        _drawText(
          canvas,
          '${i.toString().padLeft(2, '0')}:00',
          Offset(cx - 16, topPad + plotH + 5),
          TextStyle(
            color: isHover ? highlightColor : textColor,
            fontSize: 9,
            fontWeight: isHover ? FontWeight.w800 : FontWeight.w500,
          ),
          maxWidth: 34,
          align: TextAlign.center,
        );
      }
    }

    if (peakPoints.length >= 2) {
      final path = Path()..moveTo(peakPoints.first.dx, peakPoints.first.dy);
      for (var i = 1; i < peakPoints.length; i++) {
        path.lineTo(peakPoints[i].dx, peakPoints[i].dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = peakColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
    }

    for (var i = 0; i < peakPoints.length; i++) {
      final pt = peakPoints[i];
      final isHover = hoveredIndex == i;
      canvas.drawCircle(
        pt,
        isHover ? 4.2 : 2.5,
        Paint()..color = peakColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _HourlyChartPainter oldDelegate) {
    return oldDelegate.hours != hours ||
        oldDelegate.hoveredIndex != hoveredIndex ||
        oldDelegate.barColor != barColor ||
        oldDelegate.peakColor != peakColor;
  }
}

// =========================================================================
// GRAFİK 2: GÜNDÜZ vs GECE TARİFE & EK HİZMET KÂRLILIĞI
// =========================================================================

class TariffProfitabilityChart extends StatelessWidget {
  final Map<String, dynamic> tariffs;

  const TariffProfitabilityChart({super.key, required this.tariffs});

  @override
  Widget build(BuildContext context) {
    final dayT = _asMap(tariffs['day_tariff']);
    final nightT = _asMap(tariffs['night_tariff']);
    final srv = _asMap(tariffs['services_revenue']);
    final srvItems = _asMapList(srv['items']);
    final subVs = _asMap(tariffs['subscriber_vs_casual']);

    final dayFee = toDouble(dayT['fee']);
    final nightFee = toDouble(nightT['fee']);
    final srvTotal = toDouble(srv['total']);

    final dayYield = toDouble(dayT['hourly_yield']);
    final nightYield = toDouble(nightT['hourly_yield']);
    final dayWins = dayYield >= nightYield;

    final subCount = toInt(subVs['subscriber_count']);
    final casCount = toInt(subVs['casual_count']);
    final subPct = toDouble(subVs['subscriber_pct']);
    final casPct = toDouble(subVs['casual_pct']);
    final avgStayMin = toDouble(tariffs['avg_stay_minutes']);

    return _SectionCard(
      title: 'Gündüz / Gece Tarife & Ek Hizmet Kârlılığı',
      icon: Icons.pie_chart_outline_rounded,
      accent: AppColors.amber,
      trailing: Text(
        'Ort. Kalış: ${avgStayMin.toStringAsFixed(0)} dk',
        style: TextStyle(fontSize: 11, color: AppColors.textSecondary, fontWeight: FontWeight.w600),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final twoCols = constraints.maxWidth >= 680;
          final leftPane = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 155,
                child: CustomPaint(
                  painter: _TariffRevenueBarPainter(
                    entries: [
                      _BarMetric('Gündüz (DAY)', dayFee, AppColors.amber),
                      _BarMetric('Gece (NIGHT)', nightFee, AppColors.purple),
                      _BarMetric('Ek Hizmetler', srvTotal, AppColors.green),
                    ],
                    gridColor: AppColors.border,
                    textColor: AppColors.textSecondary,
                    valueColor: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              if (srvItems.isEmpty)
                Text(
                  'Seçilen aralıkta ek hizmet satışı bulunmuyor.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                )
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: srvItems.take(6).map((item) {
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                      decoration: BoxDecoration(
                        color: AppColors.bg,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Text(
                        '${item['service_name']}: ${toInt(item['count'])} ad • ${money(toDouble(item['revenue']))}',
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                      ),
                    );
                  }).toList(growable: false),
                ),
            ],
          );

          final rightPane = Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: AppColors.bg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Saatlik Verimlilik Karşılaştırma Kartı (₺/sa)',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _YieldBox(
                        label: 'GÜNDÜZ (DAY)',
                        yieldPerHour: dayYield,
                        minutes: toInt(dayT['minutes']),
                        accent: AppColors.amber,
                        highlighted: dayYield > 0 && dayWins,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _YieldBox(
                        label: 'GECE (NIGHT)',
                        yieldPerHour: nightYield,
                        minutes: toInt(nightT['minutes']),
                        accent: AppColors.purple,
                        highlighted: nightYield > 0 && !dayWins,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'Abone vs Saatlik Müşteri',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                    ),
                    Text(
                      '$subCount Abone (%${subPct.toStringAsFixed(0)}) • $casCount Saatlik (%${casPct.toStringAsFixed(0)})',
                      style: TextStyle(fontSize: 10.5, color: AppColors.textSecondary),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    height: 12,
                    child: (subCount + casCount) == 0
                        ? Container(color: AppColors.surfaceAlt)
                        : Row(
                            children: [
                              if (subCount > 0)
                                Expanded(
                                  flex: subCount,
                                  child: Container(color: AppColors.blue),
                                ),
                              if (casCount > 0)
                                Expanded(
                                  flex: casCount,
                                  child: Container(color: AppColors.green),
                                ),
                            ],
                          ),
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    _LegendDot(
                      color: AppColors.blue,
                      label: 'Abone: ${money(toDouble(subVs['subscriber_revenue']))}',
                    ),
                    _LegendDot(
                      color: AppColors.green,
                      label: 'Saatlik: ${money(toDouble(subVs['casual_revenue']))}',
                    ),
                  ],
                ),
              ],
            ),
          );

          if (twoCols) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 6, child: leftPane),
                const SizedBox(width: 12),
                Expanded(flex: 5, child: rightPane),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              leftPane,
              const SizedBox(height: 10),
              rightPane,
            ],
          );
        },
      ),
    );
  }
}

class _BarMetric {
  final String label;
  final double value;
  final Color color;

  const _BarMetric(this.label, this.value, this.color);
}

class _TariffRevenueBarPainter extends CustomPainter {
  final List<_BarMetric> entries;
  final Color gridColor;
  final Color textColor;
  final Color valueColor;

  _TariffRevenueBarPainter({
    required this.entries,
    required this.gridColor,
    required this.textColor,
    required this.valueColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 104.0;
    const rightPad = 84.0;
    const topPad = 10.0;
    const bottomPad = 10.0;

    final plotW = math.max(1.0, size.width - leftPad - rightPad);
    final plotH = math.max(1.0, size.height - topPad - bottomPad);
    double maxVal = 1.0;
    for (final e in entries) {
      maxVal = math.max(maxVal, e.value);
    }

    final rowH = plotH / math.max(1, entries.length);
    final barH = math.min(24.0, rowH * 0.58);

    for (var i = 0; i < entries.length; i++) {
      final item = entries[i];
      final cy = topPad + rowH * (i + 0.5);
      _drawText(
        canvas,
        item.label,
        Offset(2, cy - 7),
        TextStyle(color: textColor, fontSize: 11, fontWeight: FontWeight.w700),
        maxWidth: leftPad - 8,
      );

      final trackRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(leftPad, cy - barH / 2, plotW, barH),
        const Radius.circular(5),
      );
      canvas.drawRRect(trackRect, Paint()..color = gridColor.withValues(alpha: 0.25));

      final fillW = (item.value / maxVal).clamp(0.0, 1.0) * plotW;
      if (fillW > 0) {
        final fillRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(leftPad, cy - barH / 2, math.max(4.0, fillW), barH),
          const Radius.circular(5),
        );
        canvas.drawRRect(fillRect, Paint()..color = item.color);
      }

      _drawText(
        canvas,
        money(item.value),
        Offset(leftPad + plotW + 8, cy - 7),
        TextStyle(color: valueColor, fontSize: 11, fontWeight: FontWeight.w800),
        maxWidth: rightPad - 10,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _TariffRevenueBarPainter oldDelegate) => oldDelegate.entries != entries;
}

class _YieldBox extends StatelessWidget {
  final String label;
  final double yieldPerHour;
  final int minutes;
  final Color accent;
  final bool highlighted;

  const _YieldBox({
    required this.label,
    required this.yieldPerHour,
    required this.minutes,
    required this.accent,
    required this.highlighted,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: highlighted ? 0.14 : 0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: accent.withValues(alpha: highlighted ? 0.8 : 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: accent),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (highlighted)
                Icon(Icons.star_rounded, size: 14, color: accent),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${money(yieldPerHour)}/sa',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: accent),
          ),
          Text(
            '$minutes dk toplam',
            style: TextStyle(fontSize: 10, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }
}

// =========================================================================
// GRAFİK 3: VARDİYA & TAHSİLAT KANALI YIĞILMIŞ ÇUBUK GRAFİK + DENETİM TABLOSU
// =========================================================================

class ShiftComparisonChart extends StatefulWidget {
  final Map<String, dynamic> shiftsData;

  const ShiftComparisonChart({super.key, required this.shiftsData});

  @override
  State<ShiftComparisonChart> createState() => _ShiftComparisonChartState();
}

class _ShiftComparisonChartState extends State<ShiftComparisonChart> {
  int? _hoveredShift;

  @override
  Widget build(BuildContext context) {
    final shifts = _asMapList(widget.shiftsData['shifts']);
    final hoveredItem = (_hoveredShift != null && _hoveredShift! >= 0 && _hoveredShift! < shifts.length)
        ? shifts[_hoveredShift!]
        : null;

    return _SectionCard(
      title: 'Vardiya & Tahsilat Kanalı (PAYMENT_SOURCES) Performansı',
      icon: Icons.stacked_bar_chart_rounded,
      accent: AppColors.green,
      trailing: Wrap(
        spacing: 10,
        children: [
          _LegendDot(color: AppColors.green, label: 'Nakit'),
          _LegendDot(color: AppColors.blue, label: 'POS'),
          _LegendDot(color: AppColors.purple, label: 'Ek Hizmet'),
        ],
      ),
      child: shifts.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                'Seçilen tarih aralığında vardiya kaydı bulunamadı.',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                textAlign: TextAlign.center,
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 190,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      const leftPad = 56.0;
                      const rightPad = 10.0;
                      final plotW = math.max(1.0, constraints.maxWidth - leftPad - rightPad);

                      return MouseRegion(
                        onExit: (_) {
                          if (_hoveredShift != null) setState(() => _hoveredShift = null);
                        },
                        onHover: (event) {
                          final relX = event.localPosition.dx - leftPad;
                          if (relX < 0 || relX > plotW) {
                            if (_hoveredShift != null) setState(() => _hoveredShift = null);
                            return;
                          }
                          final idx = (relX / plotW * shifts.length).floor().clamp(0, shifts.length - 1);
                          if (_hoveredShift != idx) setState(() => _hoveredShift = idx);
                        },
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: CustomPaint(
                                painter: _ShiftStackedPainter(
                                  shifts: shifts,
                                  hoveredIndex: _hoveredShift,
                                  cashColor: AppColors.green,
                                  posColor: AppColors.blue,
                                  serviceColor: AppColors.purple,
                                  gridColor: AppColors.border,
                                  textColor: AppColors.textSecondary,
                                  highlightColor: AppColors.textPrimary,
                                ),
                              ),
                            ),
                            if (hoveredItem != null)
                              Positioned(
                                top: 4,
                                right: 8,
                                child: IgnorePointer(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                                    decoration: BoxDecoration(
                                      color: AppColors.surface.withValues(alpha: 0.96),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: AppColors.green),
                                    ),
                                    child: DefaultTextStyle(
                                      style: TextStyle(fontSize: 11, color: AppColors.textPrimary),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            '#${hoveredItem['shift_id']} • ${hoveredItem['operator_label'] ?? ''}',
                                            style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.green),
                                          ),
                                          Text(
                                            'Toplam: ${money(toDouble(hoveredItem['total_revenue']))} (${money(toDouble(hoveredItem['hourly_revenue_rate']))}/sa)',
                                          ),
                                          Text(
                                            'Nakit: ${money(toDouble(hoveredItem['cash_total']))}  •  POS: ${money(toDouble(hoveredItem['pos_total']))}  •  Hizmet: ${money(toDouble(hoveredItem['services_total']))}',
                                            style: TextStyle(color: AppColors.textSecondary),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 10),
                LayoutBuilder(
                  builder: (context, tableConstraints) {
                    final tableWidth = math.max(740.0, tableConstraints.maxWidth);
                    return SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: tableWidth,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                          decoration: BoxDecoration(
                            color: AppColors.bg,
                            borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Row(
                            children: [
                              _th('Vardiya / Operatör', 155),
                              _th('Süre', 64),
                              _th('Toplam Ciro', 92),
                              _th('Hız (₺/sa)', 84),
                              _th('Kanal Dağılımı (Kiosk / Çıkış / Kasa / Web)', 220),
                              _th('Manuel Bariyer', 100),
                            ],
                          ),
                        ),
                        ...shifts.map((sh) {
                          final manual = toInt(sh['manual_barrier_opens']);
                          final bySrc = _asMap(sh['by_source']);
                          final kioskTot = toDouble(_asMap(bySrc['KIOSK'])['total']);
                          final exitTot = toDouble(_asMap(bySrc['EXIT_DESK'])['total']);
                          final deskTot = toDouble(_asMap(bySrc['DESKTOP_CASHIER'])['total']);
                          final webTot = toDouble(_asMap(bySrc['WEB_CASHIER'])['total']);
                          final isWarn = manual >= 3;
                          final opDt = parseDt(sh['opened_at']);

                          return Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              border: Border(
                                left: BorderSide(color: AppColors.border),
                                right: BorderSide(color: AppColors.border),
                                bottom: BorderSide(color: AppColors.border),
                              ),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 155,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '#${sh['shift_id']} ${sh['operator_label'] ?? ''}',
                                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        fmtDateTime(opDt),
                                        style: TextStyle(fontSize: 10, color: AppColors.textSecondary),
                                      ),
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  width: 64,
                                  child: Text(
                                    '${toDouble(sh['duration_hours']).toStringAsFixed(1)} sa',
                                    style: const TextStyle(fontSize: 11.5),
                                  ),
                                ),
                                SizedBox(
                                  width: 92,
                                  child: Text(
                                    money(toDouble(sh['total_revenue'])),
                                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.green),
                                  ),
                                ),
                                SizedBox(
                                  width: 84,
                                  child: Text(
                                    '${money(toDouble(sh['hourly_revenue_rate']))}/sa',
                                    style: TextStyle(fontSize: 11, color: AppColors.blue, fontWeight: FontWeight.w700),
                                  ),
                                ),
                                SizedBox(
                                  width: 220,
                                  child: Wrap(
                                    spacing: 4,
                                    runSpacing: 3,
                                    children: [
                                      _srcChip('Kiosk', kioskTot, AppColors.purple),
                                      _srcChip('Çıkış', exitTot, AppColors.blue),
                                      _srcChip('Kasa', deskTot, AppColors.green),
                                      _srcChip('Web', webTot, AppColors.amber),
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  width: 100,
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: isWarn
                                            ? AppColors.amber.withValues(alpha: 0.20)
                                            : AppColors.surfaceAlt,
                                        borderRadius: BorderRadius.circular(999),
                                        border: Border.all(
                                          color: isWarn ? AppColors.amber : AppColors.border,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (isWarn) ...[
                                            Icon(Icons.warning_amber_rounded, size: 12, color: AppColors.amber),
                                            const SizedBox(width: 3),
                                          ],
                                          Text(
                                            '$manual açma',
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: isWarn ? FontWeight.w800 : FontWeight.w600,
                                              color: isWarn ? AppColors.amber : AppColors.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                );
                  },
                ),
              ],
            ),
    );
  }

  Widget _th(String text, double width) => SizedBox(
        width: width,
        child: Text(
          text,
          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: AppColors.textSecondary),
          overflow: TextOverflow.ellipsis,
        ),
      );

  Widget _srcChip(String label, double amount, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: amount > 0 ? 0.14 : 0.05),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: color.withValues(alpha: amount > 0 ? 0.45 : 0.18)),
        ),
        child: Text(
          '$label ${amount.toStringAsFixed(0)}₺',
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            color: amount > 0 ? color : AppColors.textSecondary,
          ),
        ),
      );
}

class _ShiftStackedPainter extends CustomPainter {
  final List<Map<String, dynamic>> shifts;
  final int? hoveredIndex;
  final Color cashColor;
  final Color posColor;
  final Color serviceColor;
  final Color gridColor;
  final Color textColor;
  final Color highlightColor;

  _ShiftStackedPainter({
    required this.shifts,
    required this.hoveredIndex,
    required this.cashColor,
    required this.posColor,
    required this.serviceColor,
    required this.gridColor,
    required this.textColor,
    required this.highlightColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 56.0;
    const rightPad = 10.0;
    const topPad = 12.0;
    const bottomPad = 24.0;

    final plotW = math.max(1.0, size.width - leftPad - rightPad);
    final plotH = math.max(1.0, size.height - topPad - bottomPad);

    double maxStack = 1.0;
    for (final sh in shifts) {
      final stackSum = toDouble(sh['cash_total']) +
          toDouble(sh['pos_total']) +
          toDouble(sh['services_total']);
      maxStack = math.max(maxStack, stackSum);
    }
    final yMax = math.max(10.0, maxStack * 1.15);

    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.5)
      ..strokeWidth = 1;

    for (var i = 0; i <= 4; i++) {
      final frac = i / 4.0;
      final y = topPad + plotH * (1 - frac);
      canvas.drawLine(Offset(leftPad, y), Offset(leftPad + plotW, y), gridPaint);
      _drawText(
        canvas,
        '₺${(yMax * frac).round()}',
        Offset(2, y - 6),
        TextStyle(color: textColor, fontSize: 9.5),
        maxWidth: leftPad - 6,
        align: TextAlign.right,
      );
    }

    if (shifts.isEmpty) return;

    final slotW = plotW / shifts.length;
    final barW = math.min(34.0, math.max(8.0, slotW * 0.52));

    for (var i = 0; i < shifts.length; i++) {
      final sh = shifts[i];
      final cash = math.max(0.0, toDouble(sh['cash_total']));
      final pos = math.max(0.0, toDouble(sh['pos_total']));
      final srv = math.max(0.0, toDouble(sh['services_total']));
      final cx = leftPad + slotW * (i + 0.5);
      final isHover = hoveredIndex == i;

      if (isHover) {
        canvas.drawRect(
          Rect.fromLTWH(leftPad + slotW * i, topPad, slotW, plotH),
          Paint()..color = highlightColor.withValues(alpha: 0.06),
        );
      }

      var curY = topPad + plotH;
      for (final seg in [
        (cash, cashColor),
        (pos, posColor),
        (srv, serviceColor),
      ]) {
        final h = (seg.$1 / yMax).clamp(0.0, 1.0) * plotH;
        if (h > 0.5) {
          canvas.drawRect(
            Rect.fromLTWH(cx - barW / 2, curY - h, barW, h),
            Paint()..color = isHover ? seg.$2 : seg.$2.withValues(alpha: 0.84),
          );
          curY -= h;
        }
      }

      _drawText(
        canvas,
        '#${sh['shift_id'] ?? ''}',
        Offset(cx - 18, topPad + plotH + 5),
        TextStyle(
          color: isHover ? highlightColor : textColor,
          fontSize: 9.5,
          fontWeight: isHover ? FontWeight.w800 : FontWeight.w600,
        ),
        maxWidth: 36,
        align: TextAlign.center,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ShiftStackedPainter oldDelegate) {
    return oldDelegate.shifts != shifts || oldDelegate.hoveredIndex != hoveredIndex;
  }
}

// =========================================================================
// PAYLAŞILAN KART & ÇİZİM YARDIMCILARI
// =========================================================================

class _SectionCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color accent;
  final Widget? trailing;
  final Widget child;

  const _SectionCard({
    required this.title,
    required this.icon,
    required this.accent,
    this.trailing,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          if (trailing != null) ...[
            const SizedBox(height: 6),
            trailing!,
          ],
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;

  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(fontSize: 10.5, color: AppColors.textSecondary, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

class _MiniStatBadge extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _MiniStatBadge({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        '$label: $value',
        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: color),
      ),
    );
  }
}

void _drawText(
  Canvas canvas,
  String text,
  Offset offset,
  TextStyle style, {
  required double maxWidth,
  TextAlign align = TextAlign.left,
}) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textAlign: align,
    maxLines: 1,
  )..layout(minWidth: maxWidth, maxWidth: maxWidth);
  tp.paint(canvas, offset);
}

Map<String, dynamic> _asMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  return const {};
}

List<Map<String, dynamic>> _asMapList(dynamic value) {
  if (value is! List) return const [];
  return value.map(_asMap).toList(growable: false);
}
