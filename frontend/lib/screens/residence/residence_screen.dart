import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../models/models.dart';
import '../../state/parking_provider.dart';
import '../../widgets/active_vehicles_column.dart';
import '../../widgets/camera_column.dart';
import '../../widgets/checkout_panel.dart';
import '../../widgets/notification_center.dart';
import '../../widgets/pin_dialog.dart';
import '../../widgets/plate_badge.dart';
import '../../widgets/vehicle_360_panel.dart';
import '../admin/blocks_pools_panel.dart';
import '../admin/comms_shift_panel.dart';
import '../admin/reports_logs_dialog.dart';
import '../admin/server_panel.dart';
import '../admin/settings_dialog.dart';
import 'residence_residents_panel.dart';
import '../analytics_screen.dart';

enum _ResidenceSection {
  overview,
  blocks,
  residents,
  guests,
  sms,
  logs,
  traffic,
  settings,
  server,
}

/// Site & Rezidans profiline özel sıcak, sade güvenlik ve yönetim arayüzü.
class ResidenceScreen extends StatefulWidget {
  const ResidenceScreen({super.key});

  @override
  State<ResidenceScreen> createState() => _ResidenceScreenState();
}

class _ResidenceScreenState extends State<ResidenceScreen> {
  final TextEditingController _quickPlateCtrl = TextEditingController();
  final TextEditingController _vehicleSearchCtrl = TextEditingController();

  _ResidenceSection _section = _ResidenceSection.overview;
  bool _showRecentEvents = false;
  int? _selectedBlockFilterId;

  List<Map<String, dynamic>> _blocks = [];
  List<Map<String, dynamic>> _groups = [];
  List<Map<String, dynamic>> _activeGuests = [];

  StreamSubscription<UiNotice>? _noticeSub;
  ParkingProvider? _providerRef;
  int _lastRefreshSeq = 0;
  int _lastActiveCount = -1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final p = context.read<ParkingProvider>();
      _noticeSub = p.notices.listen(_showNotice);
      _loadSummaryData();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final p = context.read<ParkingProvider>();
    if (!identical(_providerRef, p)) {
      _providerRef?.removeListener(_onProviderChanged);
      _providerRef = p;
      _lastRefreshSeq = p.subscribersRefreshSeq;
      _lastActiveCount = p.activeCount;
      p.addListener(_onProviderChanged);
    }
  }

  void _onProviderChanged() {
    final p = _providerRef;
    if (p == null || !mounted) return;
    if (p.subscribersRefreshSeq != _lastRefreshSeq || p.activeCount != _lastActiveCount) {
      _lastRefreshSeq = p.subscribersRefreshSeq;
      _lastActiveCount = p.activeCount;
      _loadSummaryData();
    }
  }

  @override
  void dispose() {
    _providerRef?.removeListener(_onProviderChanged);
    _noticeSub?.cancel();
    _quickPlateCtrl.dispose();
    _vehicleSearchCtrl.dispose();
    super.dispose();
  }

  void _showNotice(UiNotice n) {
    if (!mounted) return;
    final color = switch (n.level) {
      NoticeLevel.success => AppColors.green,
      NoticeLevel.warning => AppColors.amber,
      NoticeLevel.error => AppColors.red,
      NoticeLevel.info => AppColors.blue,
    };
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 3),
          content: Row(
            children: [
              Container(
                width: 4,
                height: 20,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(n.message)),
            ],
          ),
        ),
      );
  }

  Future<void> _loadSummaryData() async {
    try {
      final api = context.read<ParkingProvider>().api;
      final res = await Future.wait([
        api.get('/api/blocks').catchError((_) => <dynamic>[]),
        api.get('/api/groups').catchError((_) => <dynamic>[]),
        api.get('/api/guest-passes', query: {'active_only': 'true'}).catchError((_) => <dynamic>[]),
      ]);
      if (!mounted) return;
      setState(() {
        _blocks = (res[0] is List)
            ? (res[0] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
        _groups = (res[1] is List)
            ? (res[1] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
        _activeGuests = (res[2] is List)
            ? (res[2] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
        if (_selectedBlockFilterId != null &&
            !_blocks.any((b) => toInt(b['id']) == _selectedBlockFilterId)) {
          _selectedBlockFilterId = null;
        }
      });
    } catch (_) {}
  }

  Future<void> _selectSection(_ResidenceSection next, {bool requirePin = false}) async {
    if (requirePin) {
      final ok = await ensureAdminUnlocked(context);
      if (!ok || !mounted) return;
    }
    setState(() => _section = next);
    if (next == _ResidenceSection.overview) {
      await _loadSummaryData();
    }
  }

  Future<void> _openQuickGuestDialog() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _QuickResidenceGuestDialog(blocks: _blocks, groups: _groups),
    );
    if (saved == true && mounted) {
      await _loadSummaryData();
      if (mounted) await context.read<ParkingProvider>().refreshActive();
    }
  }

  Future<void> _confirmManualBarrier(ParkingProvider p, String gate) async {
    if (gate == 'ENTRY') {
      final prefill = _quickPlateCtrl.text.trim().isNotEmpty
          ? _quickPlateCtrl.text.trim()
          : (p.entryGate.plate ?? '').trim();
      final result = await showDialog<({
        String plate,
        bool isForeign,
        String note,
        int? visitGroupId,
        String? visitUnitLabel,
      })>(
        context: context,
        builder: (_) => _ManualEntryDialog(initialPlate: prefill, groups: _groups),
      );
      if (result != null && mounted) {
        final entered = await p.manualEntry(
          result.plate,
          isForeignPlate: result.isForeign,
          notes: result.note.isEmpty ? 'Güvenlik manuel giriş onayı' : result.note,
          visitGroupId: result.visitGroupId,
          visitUnitLabel: result.visitUnitLabel,
        );
        if (entered && mounted) {
          if (_quickPlateCtrl.text.trim().toUpperCase() == result.plate.toUpperCase()) {
            _quickPlateCtrl.clear();
          }
          await _loadSummaryData();
        }
      }
      return;
    }

    final noteCtrl = TextEditingController(text: 'Güvenlik manuel çıkış onayı');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Çıkış Bariyerini Aç'),
        content: SizedBox(
          width: 360,
          child: TextField(
            controller: noteCtrl,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Açıklama / Güvenlik Notu'),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Vazgeç')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.blue,
              foregroundColor: AppColors.onAccent,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Bariyeri Aç'),
          ),
        ],
      ),
    );
    final note = noteCtrl.text.trim();
    noteCtrl.dispose();
    if (ok == true && mounted) {
      await p.manualOpenBarrier(gate, notes: note.isEmpty ? 'Güvenlik manuel açma' : note);
    }
  }

  String _sectionTitle(_ResidenceSection s) => switch (s) {
        _ResidenceSection.overview => 'Kapı & Site Genel Bakış',
        _ResidenceSection.blocks => 'Bloklar & Daireler',
        _ResidenceSection.residents => 'Site Sakinleri',
        _ResidenceSection.guests => 'Misafir Araç Girişi',
        _ResidenceSection.sms => 'Acil Duyuru & Toplu SMS',
        _ResidenceSection.logs => 'Bariyer Geçiş Kayıtları',
        _ResidenceSection.traffic => 'Araç Trafiği & Doluluk',
        _ResidenceSection.settings => 'Site & Sistem Ayarları',
        _ResidenceSection.server => 'Sunucu Konsolu',
      };

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    final siteNameRaw = (p.settings['receipt_header'] ?? '').trim();
    final siteName = siteNameRaw.isNotEmpty ? siteNameRaw : 'Resipark Site';
    final isDark = p.activeTheme.isDark;
    final occRatio = p.capacity > 0 ? (p.activeCount / p.capacity).clamp(0.0, 1.0) : 0.0;
    final occColor = occRatio >= 0.9
        ? AppColors.red
        : (occRatio >= 0.7 ? AppColors.amber : AppColors.green);

    return Scaffold(
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Sol Sıcak Navigasyon Kenar Çubuğu
          Container(
            width: 224,
            decoration: BoxDecoration(
              color: AppColors.surface,
              border: Border(right: BorderSide(color: AppColors.border)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Marka / Site Başlığı
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceAlt.withValues(alpha: 0.55),
                    border: Border(bottom: BorderSide(color: AppColors.border)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: AppColors.green.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(color: AppColors.green.withValues(alpha: 0.45)),
                        ),
                        child: Icon(Icons.apartment_rounded, color: AppColors.green, size: 22),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              siteName,
                              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              'Site & Rezidans Yönetimi',
                              style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                // Ana Menü Kalemleri
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _SidebarItem(
                          icon: Icons.home_outlined,
                          label: 'Kapı & Genel Bakış',
                          selected: _section == _ResidenceSection.overview,
                          onTap: () => _selectSection(_ResidenceSection.overview),
                        ),
                        if (p.featurePoolQuotas)
                          _SidebarItem(
                            icon: Icons.domain_outlined,
                            label: 'Bloklar & Daireler',
                            selected: _section == _ResidenceSection.blocks,
                            badge: _blocks.isNotEmpty ? '${_blocks.length}' : null,
                            onTap: () => _selectSection(_ResidenceSection.blocks, requirePin: true),
                          ),
                        _SidebarItem(
                          icon: Icons.people_outline_rounded,
                          label: 'Site Sakinleri',
                          selected: _section == _ResidenceSection.residents,
                          onTap: () => _selectSection(_ResidenceSection.residents, requirePin: true),
                        ),
                        if (p.featureGuestPasses)
                          _SidebarItem(
                            icon: Icons.badge_outlined,
                            label: 'Misafir Girişi',
                            selected: _section == _ResidenceSection.guests,
                            badge: _activeGuests.isNotEmpty ? '${_activeGuests.length}' : null,
                            badgeColor: AppColors.amber,
                            onTap: () => _selectSection(_ResidenceSection.guests),
                          ),
                        _SidebarItem(
                          icon: Icons.campaign_outlined,
                          label: 'Acil Duyuru & SMS',
                          selected: _section == _ResidenceSection.sms,
                          onTap: () => _selectSection(_ResidenceSection.sms),
                        ),
                        _SidebarItem(
                          icon: Icons.fact_check_outlined,
                          label: 'Geçiş Kayıtları',
                          selected: _section == _ResidenceSection.logs,
                          onTap: () => _selectSection(_ResidenceSection.logs, requirePin: true),
                        ),
                        _SidebarItem(
                          icon: Icons.insights_outlined,
                          label: 'Trafik Özeti',
                          selected: _section == _ResidenceSection.traffic,
                          onTap: () => _selectSection(_ResidenceSection.traffic, requirePin: true),
                        ),
                      ],
                    ),
                  ),
                ),

                // Alt Yardımcı Araçlar (Tema, PIN, Ayarlar, Sunucu)
                Container(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceAlt.withValues(alpha: 0.45),
                    border: Border(top: BorderSide(color: AppColors.border)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _SidebarItem(
                        icon: isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                        label: isDark ? 'Sıcak Gündüz' : 'Sıcak Gece',
                        selected: false,
                        accent: AppColors.amber,
                        onTap: p.toggleResidenceDayNight,
                      ),
                      _SidebarItem(
                        icon: p.adminUnlocked ? Icons.lock_open_rounded : Icons.lock_outline_rounded,
                        label: p.adminUnlocked ? 'Yönetici Açık' : 'Yönetici Kilidi',
                        selected: false,
                        accent: p.adminUnlocked ? AppColors.green : AppColors.amber,
                        onTap: () => p.adminUnlocked ? p.lockAdmin() : ensureAdminUnlocked(context),
                      ),
                      _SidebarItem(
                        icon: Icons.tune_rounded,
                        label: 'Site Ayarları',
                        selected: _section == _ResidenceSection.settings,
                        onTap: () => _selectSection(_ResidenceSection.settings, requirePin: true),
                      ),
                      const SizedBox(height: 4),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          onPressed: () =>
                              _selectSection(_ResidenceSection.server, requirePin: p.wsConnected),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            minimumSize: const Size(0, 34),
                          ),
                          child: const Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.dns_outlined, size: 14),
                              SizedBox(width: 6),
                              Text(
                                'Sunucu Konsolu',
                                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Sağ Ana Çalışma Alanı
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Üst Karşılama & Özet Şeridi
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    border: Border(bottom: BorderSide(color: AppColors.border)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _sectionTitle(_section),
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 3),
                            Wrap(
                              spacing: 10,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                _DotLabel(
                                  color: p.wsConnected ? AppColors.green : AppColors.red,
                                  label: p.wsConnected ? 'Sistem Bağlı' : 'Bağlantı Yok',
                                ),
                                _DotLabel(
                                  color: p.relayMode == 'MOCK' ? AppColors.amber : AppColors.green,
                                  label: 'Röle: ${p.relayMode}',
                                ),
                                Text(
                                  'Bugün Giriş: ${p.todayEntries} • Çıkış: ${p.todayExits}',
                                  style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),

                      // Yumuşak Site Doluluk Göstergesi
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceAlt.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.directions_car_outlined, size: 16, color: occColor),
                            const SizedBox(width: 7),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'İçeride: ${p.activeCount} / ${p.capacity}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: occColor,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                SizedBox(
                                  width: 96,
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: LinearProgressIndicator(
                                      value: occRatio,
                                      minHeight: 4,
                                      backgroundColor: AppColors.border,
                                      valueColor: AlwaysStoppedAnimation<Color>(occColor),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (p.featureGuestPasses) ...[
                        const SizedBox(width: 10),
                        ElevatedButton.icon(
                          onPressed: _openQuickGuestDialog,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.green,
                            foregroundColor: AppColors.onAccent,
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          icon: const Icon(Icons.person_add_alt_1_outlined, size: 17),
                          label: const Text(
                            '+ Misafir Tanımla',
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
                          ),
                        ),
                      ],
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: () => openVehicle360Modal(context),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.blue,
                          side: BorderSide(color: AppColors.blue.withValues(alpha: 0.5)),
                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        icon: const Icon(Icons.threesixty_rounded, size: 17),
                        label: const Text(
                          '360° Delil',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: () => p.toggleDemoMode(
                          !p.demoEnabled,
                          cooldownSeconds: p.demoEnabled ? 30 : (p.demoCooldownSeconds ?? 30),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: p.demoEnabled ? AppColors.amber : AppColors.textSecondary,
                          backgroundColor: p.demoEnabled ? AppColors.amber.withValues(alpha: 0.14) : null,
                          side: BorderSide(
                            color: p.demoEnabled ? AppColors.amber : AppColors.border,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        icon: Icon(
                          p.demoEnabled ? Icons.science_rounded : Icons.science_outlined,
                          size: 16,
                        ),
                        label: Text(
                          p.demoEnabled ? 'Demo Açık' : 'Demo',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: 'Bildirim Merkezi',
                        onPressed: p.toggleNotificationOpen,
                        icon: Badge(
                          isLabelVisible: p.unreadNotificationCount > 0,
                          label: Text('${p.unreadNotificationCount}'),
                          child: Icon(
                            p.unreadNotificationCount > 0
                                ? Icons.notifications_active_outlined
                                : Icons.notifications_outlined,
                            color: p.notificationOpen ? AppColors.blue : AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                if (p.demoEnabled)
                  Container(
                    width: double.infinity,
                    color: AppColors.amber.withValues(alpha: 0.14),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Icon(Icons.science_rounded, size: 17, color: AppColors.amber),
                        Text(
                          'İZOLASYONLU DEMO MODU AKTİF — Gerçek veritabanı ve fotoğraflara yazılmaz',
                          style: TextStyle(
                            color: AppColors.amber,
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Text(
                          'Bekleme:',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                        ),
                        ChoiceChip(
                          label: const Text('15 sn', style: TextStyle(fontSize: 11)),
                          selected: p.demoCooldownSeconds == 15,
                          onSelected: (_) => p.toggleDemoMode(true, cooldownSeconds: 15),
                        ),
                        ChoiceChip(
                          label: const Text('30 sn', style: TextStyle(fontSize: 11)),
                          selected: p.demoCooldownSeconds == 30,
                          onSelected: (_) => p.toggleDemoMode(true, cooldownSeconds: 30),
                        ),
                        ChoiceChip(
                          label: const Text('Normal', style: TextStyle(fontSize: 11)),
                          selected: p.demoCooldownSeconds == null,
                          onSelected: (_) => p.toggleDemoMode(true, cooldownSeconds: null),
                        ),
                        TextButton.icon(
                          onPressed: () => p.toggleDemoMode(false),
                          icon: const Icon(Icons.close_rounded, size: 15),
                          label: const Text('Demodan Çık', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                        ),
                      ],
                    ),
                  ),

                if (p.pendingAttention != null)
                  Container(
                    width: double.infinity,
                    color: AppColors.red.withValues(alpha: 0.12),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, size: 18, color: AppColors.red),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${p.pendingAttention!['title'] ?? 'Dikkat'}: ${p.pendingAttention!['message'] ?? ''}',
                            style: TextStyle(
                              color: AppColors.red,
                              fontWeight: FontWeight.w800,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Bildirimi Kapat',
                          icon: Icon(Icons.close, size: 16, color: AppColors.red),
                          onPressed: p.dismissPendingAttention,
                        ),
                      ],
                    ),
                  ),

                if (!p.dbOk)
                  Container(
                    width: double.infinity,
                    color: AppColors.red.withValues(alpha: 0.14),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Text(
                      'Veritabanı bağlantısı kurulamadı: ${p.dbError.isEmpty ? 'Backend ayarlarını kontrol edin' : p.dbError}',
                      style: TextStyle(color: AppColors.red, fontWeight: FontWeight.w700, fontSize: 12.5),
                    ),
                  ),

                // Ana İçerik + Bildirim Overlay
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, viewport) => Stack(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(14),
                          child: _buildSectionBody(p),
                        ),
                        if (p.notificationOpen)
                          NotificationCenterOverlay(viewport: viewport.biggest),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionBody(ParkingProvider p) {
    return switch (_section) {
      _ResidenceSection.overview => _buildOverview(p),
      _ResidenceSection.blocks => BlocksPoolsPanel(
          onClose: () => _selectSection(_ResidenceSection.overview),
        ),
      _ResidenceSection.residents => ResidenceResidentsPanel(
          onClose: () => _selectSection(_ResidenceSection.overview),
        ),
      _ResidenceSection.guests => _ResidenceGuestsView(
          onChanged: _loadSummaryData,
        ),
      _ResidenceSection.sms => CommsShiftPanel(
          key: ValueKey('res_comms_${p.featurePaidTariffs}'),
          onClose: () => _selectSection(_ResidenceSection.overview),
        ),
      _ResidenceSection.logs => ReportsLogsDialog(
          key: ValueKey('res_rep_${p.featurePaidTariffs}'),
          onClose: () => _selectSection(_ResidenceSection.overview),
        ),
      _ResidenceSection.traffic => AnalyticsScreen(
          onClose: () => _selectSection(_ResidenceSection.overview),
        ),
      _ResidenceSection.settings => SettingsDialog(
          onClose: () => _selectSection(_ResidenceSection.overview),
        ),
      _ResidenceSection.server => ServerPanel(
          onClose: () => _selectSection(_ResidenceSection.overview),
        ),
    };
  }

  Widget _buildOverview(ParkingProvider p) {
    final hasExitAction = p.currentExit != null ||
        p.fuzzyCandidates.isNotEmpty ||
        p.exitNoMatchPlate != null ||
        p.lastAutoExitBanner != null;

    // Blok bazlı içerideki plaka kümesi (Hızlı Blok Filtresi için)
    final Map<int, Set<String>> blockPlates = {};
    final Map<int, int> groupToBlock = {};
    for (final g in _groups) {
      final rawBid = g['block_id'];
      if (rawBid == null) continue;
      final bid = toInt(rawBid);
      groupToBlock[toInt(g['id'])] = bid;
      final set = blockPlates.putIfAbsent(bid, () => <String>{});
      final activePlates = (g['active_plates'] as List? ?? []).whereType<Map>();
      for (final ap in activePlates) {
        final pl = '${ap['plate_number'] ?? ''}'.trim();
        if (pl.isNotEmpty) set.add(pl);
      }
    }

    final selectedBlock = _selectedBlockFilterId != null
        ? _blocks.where((b) => toInt(b['id']) == _selectedBlockFilterId).firstOrNull
        : null;
    final selectedBlockName = selectedBlock != null ? '${selectedBlock['name'] ?? ''}' : '';
    final filterPlateSet = _selectedBlockFilterId != null
        ? (blockPlates[_selectedBlockFilterId] ?? const <String>{})
        : null;

    final queryRaw = _vehicleSearchCtrl.text.trim();
    final queryNorm = normalizeInput(queryRaw);
    final queryLower = queryRaw.toLowerCase();

    final visibleSessions = p.activeSessions.where((s) {
      if (filterPlateSet != null && selectedBlock != null) {
        final hostMatch = (s.guestPassHost ?? '').toLowerCase().contains(selectedBlockName.toLowerCase());
        final visitGroupMatch = s.visitGroupId != null && groupToBlock[s.visitGroupId] == _selectedBlockFilterId;
        final visitLabelMatch = (s.visitUnitLabel ?? '').toLowerCase().contains(selectedBlockName.toLowerCase());
        if (!filterPlateSet.contains(s.plate) && !hostMatch && !visitGroupMatch && !visitLabelMatch) {
          return false;
        }
      }
      if (queryRaw.isNotEmpty) {
        final hostLower = (s.guestPassHost ?? '').toLowerCase();
        final visitLower = (s.visitUnitLabel ?? '').toLowerCase();
        if (!s.plate.contains(queryNorm) && !hostLower.contains(queryLower) && !visitLower.contains(queryLower)) {
          return false;
        }
      }
      return true;
    }).toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 1320;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Sol Kolon: Canlı Kameralar + Hızlı Kapı & Bariyer Kontrolü
            Expanded(
              flex: isWide ? 52 : 60,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 58,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: p.swapEntryExitCards
                          ? const [
                              Expanded(
                                child: ExitCameraCard(
                                  showManualBarrierButton: false,
                                ),
                              ),
                              SizedBox(width: 12),
                              Expanded(
                                child: EntryCameraCard(
                                  showManualBarrierButton: false,
                                  showManualEntryButton: false,
                                ),
                              ),
                            ]
                          : const [
                              Expanded(
                                child: EntryCameraCard(
                                  showManualBarrierButton: false,
                                  showManualEntryButton: false,
                                ),
                              ),
                              SizedBox(width: 12),
                              Expanded(
                                child: ExitCameraCard(
                                  showManualBarrierButton: false,
                                ),
                              ),
                            ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    flex: 42,
                    child: hasExitAction
                        ? const CheckoutPanel()
                        : _buildQuickGateControlCard(p),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),

            // Sağ Kolon: Blok Doluluk Özeti + Site İçindeki Araçlar / Son Hareketler
            Expanded(
              flex: isWide ? 48 : 40,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 38,
                    child: _buildBlocksSummaryCard(),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    flex: 62,
                    child: isWide
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                flex: 54,
                                child: _buildResidentVehiclesCard(
                                  p,
                                  visibleSessions: visibleSessions,
                                  selectedBlockName: selectedBlockName,
                                  showToggleHeader: false,
                                ),
                              ),
                              const SizedBox(width: 10),
                              const Expanded(
                                flex: 46,
                                child: RecentEventsCard(),
                              ),
                            ],
                          )
                        : (_showRecentEvents
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _buildRightToggleHeader(p.activeSessions.length),
                                  const SizedBox(height: 6),
                                  const Expanded(child: RecentEventsCard()),
                                ],
                              )
                            : _buildResidentVehiclesCard(
                                p,
                                visibleSessions: visibleSessions,
                                selectedBlockName: selectedBlockName,
                                showToggleHeader: true,
                              )),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildQuickGateControlCard(ParkingProvider p) {
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.shield_outlined, size: 18, color: AppColors.green),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Hızlı Kapı & Güvenlik Kontrolü',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                  if (p.featureGuestPasses)
                    InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () => _selectSection(_ResidenceSection.guests),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppColors.amber.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: AppColors.amber.withValues(alpha: 0.45)),
                        ),
                        child: Text(
                          'Aktif Misafir: ${_activeGuests.length}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: AppColors.amber,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _quickPlateCtrl,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        hintText: 'Plaka ile araç çıkış / durum sorgula (ör. 34ABC123)',
                        prefixIcon: Icon(Icons.search, size: 18),
                      ),
                      onSubmitted: (v) {
                        if (v.trim().isNotEmpty) p.lookupExitByPlate(v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () {
                      if (_quickPlateCtrl.text.trim().isNotEmpty) {
                        p.lookupExitByPlate(_quickPlateCtrl.text);
                      }
                    },
                    icon: const Icon(Icons.search, size: 16),
                    label: const Text('Sorgula'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 46,
                      child: ElevatedButton.icon(
                        onPressed: p.busy ? null : () => _confirmManualBarrier(p, 'ENTRY'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.green,
                          foregroundColor: AppColors.onAccent,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        icon: const Icon(Icons.login_rounded, size: 18),
                        label: const Text(
                          'Giriş Bariyeri Aç',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SizedBox(
                      height: 46,
                      child: ElevatedButton.icon(
                        onPressed: p.busy ? null : () => _confirmManualBarrier(p, 'EXIT'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.blue,
                          foregroundColor: AppColors.onAccent,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        icon: const Icon(Icons.logout_rounded, size: 18),
                        label: const Text(
                          'Çıkış Bariyeri Aç',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBlocksSummaryCard() {
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt.withValues(alpha: 0.6),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                Icon(Icons.apartment_outlined, size: 17, color: AppColors.green),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Blok Doluluk Durumu',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                  ),
                ),
                TextButton(
                  onPressed: () => _selectSection(_ResidenceSection.blocks, requirePin: true),
                  child: const Text('Yönet', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ),
          Expanded(
            child: _blocks.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Henüz blok tanımı eklenmemiş.',
                            style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: () => _selectSection(_ResidenceSection.blocks, requirePin: true),
                            icon: const Icon(Icons.add_business_outlined, size: 16),
                            label: const Text('Blok & Daire Ekle'),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(10),
                    itemCount: _blocks.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final b = _blocks[i];
                      final bid = toInt(b['id']);
                      final unitCount = toInt(b['unit_count']);
                      final actC = toInt(b['active_count']);
                      final totalQ = toInt(b['total_quota']);
                      final ratio = totalQ > 0 ? (actC / totalQ).clamp(0.0, 1.0) : 0.0;
                      final barColor = ratio >= 1.0
                          ? AppColors.red
                          : (ratio >= 0.7 ? AppColors.amber : AppColors.green);
                      final selected = _selectedBlockFilterId == bid;
                      return InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          setState(() {
                            _selectedBlockFilterId = selected ? null : bid;
                            _showRecentEvents = false;
                          });
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: selected
                                ? AppColors.green.withValues(alpha: 0.12)
                                : AppColors.bg.withValues(alpha: 0.75),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: selected ? AppColors.green : AppColors.border,
                              width: selected ? 1.5 : 1,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${b['name']} ($unitCount daire)',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w800,
                                        color: selected ? AppColors.green : AppColors.textPrimary,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  Text(
                                    '$actC / $totalQ',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      color: barColor,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 5),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: ratio,
                                  minHeight: 5,
                                  backgroundColor: AppColors.border.withValues(alpha: 0.55),
                                  valueColor: AlwaysStoppedAnimation<Color>(barColor),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildRightToggleHeader(int totalInLot) {
    return Row(
      children: [
        Expanded(
          child: OutlinedButton(
            onPressed: () => setState(() => _showRecentEvents = false),
            style: OutlinedButton.styleFrom(
              backgroundColor: !_showRecentEvents
                  ? AppColors.green.withValues(alpha: 0.14)
                  : AppColors.surface,
              foregroundColor: !_showRecentEvents ? AppColors.green : AppColors.textSecondary,
              side: BorderSide(color: !_showRecentEvents ? AppColors.green : AppColors.border),
              padding: const EdgeInsets.symmetric(vertical: 8),
            ),
            child: Text('İçerideki Araçlar ($totalInLot)', style: const TextStyle(fontSize: 12)),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton(
            onPressed: () => setState(() => _showRecentEvents = true),
            style: OutlinedButton.styleFrom(
              backgroundColor: _showRecentEvents
                  ? AppColors.blue.withValues(alpha: 0.14)
                  : AppColors.surface,
              foregroundColor: _showRecentEvents ? AppColors.blue : AppColors.textSecondary,
              side: BorderSide(color: _showRecentEvents ? AppColors.blue : AppColors.border),
              padding: const EdgeInsets.symmetric(vertical: 8),
            ),
            child: const Text('Son Hareketler', style: TextStyle(fontSize: 12)),
          ),
        ),
      ],
    );
  }

  Widget _buildResidentVehiclesCard(
    ParkingProvider p, {
    required List<ActiveSession> visibleSessions,
    required String selectedBlockName,
    bool showToggleHeader = true,
  }) {
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showToggleHeader)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
              child: _buildRightToggleHeader(p.activeSessions.length),
            )
          else ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.surfaceAlt,
                border: Border(bottom: BorderSide(color: AppColors.border)),
              ),
              child: Row(
                children: [
                  Icon(Icons.directions_car_outlined, color: AppColors.green, size: 17),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'İçerideki Araçlar (${p.activeSessions.length})',
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
            child: TextField(
              controller: _vehicleSearchCtrl,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Plaka veya daire / misafir ara...',
                prefixIcon: const Icon(Icons.search, size: 17),
                suffixIcon: _vehicleSearchCtrl.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 16),
                        onPressed: () {
                          _vehicleSearchCtrl.clear();
                          setState(() {});
                        },
                      )
                    : null,
              ),
            ),
          ),
          if (_selectedBlockFilterId != null && selectedBlockName.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: InputChip(
                  label: Text('Blok Filtresi: $selectedBlockName', style: const TextStyle(fontSize: 11.5)),
                  onDeleted: () => setState(() => _selectedBlockFilterId = null),
                ),
              ),
            ),
          const Divider(height: 1),
          Expanded(
            child: visibleSessions.isEmpty
                ? Center(
                    child: Text(
                      _selectedBlockFilterId != null
                          ? '"$selectedBlockName" bloğuna ait içeride araç görünmüyor.'
                          : 'Site otoparkında şu an araç bulunmuyor.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(10),
                    itemCount: visibleSessions.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 7),
                    itemBuilder: (_, i) {
                      final s = visibleSessions[i];
                      final visitLabel = (s.visitUnitLabel ?? '').trim();
                      final badgeLabel = s.isSubscriber
                          ? 'Sakin'
                          : (s.hasGuestPass
                              ? (s.guestPassHost?.isNotEmpty == true
                                  ? 'Misafir • ${s.guestPassHost}'
                                  : 'Misafir')
                              : (visitLabel.isNotEmpty ? 'Kayıtsız • $visitLabel' : 'Kayıtsız'));
                      final badgeColor = s.isSubscriber
                          ? AppColors.green
                          : (s.hasGuestPass
                              ? AppColors.amber
                              : (visitLabel.isNotEmpty ? AppColors.blue : AppColors.textSecondary));
                      return InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => p.selectActiveSession(s),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: AppColors.bg.withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Row(
                            children: [
                              PlateBadge(
                                plate: s.plate,
                                isForeign: s.isForeignPlate,
                                countryCode: s.countryCode,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: badgeColor.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    badgeLabel,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: badgeColor,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                durationText(s.elapsedMinutes),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                              const SizedBox(width: 2),
                              IconButton(
                                tooltip: '360° Delil Görünümü',
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                                icon: Icon(Icons.threesixty_rounded, size: 16, color: AppColors.blue),
                                onPressed: () => openVehicle360Modal(
                                  context,
                                  initialSessionId: s.id,
                                  initialPlate: s.plate,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;
  final Color? badgeColor;
  final Color? accent;

  const _SidebarItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
    this.badgeColor,
    this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final fg = selected
        ? AppColors.green
        : (accent ?? AppColors.textPrimary);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? AppColors.green.withValues(alpha: 0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                Icon(icon, size: 18, color: fg),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                      color: fg,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (badge != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: (badgeColor ?? AppColors.green).withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      badge!,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: badgeColor ?? AppColors.green,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DotLabel extends StatelessWidget {
  final Color color;
  final String label;
  const _DotLabel({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textSecondary),
        ),
      ],
    );
  }
}

/// Site moduna özel tam ekran Misafir Araç Tanımlama & Aktif Misafir Listesi görünümü.
class _ResidenceGuestsView extends StatefulWidget {
  final Future<void> Function() onChanged;
  const _ResidenceGuestsView({required this.onChanged});

  @override
  State<_ResidenceGuestsView> createState() => _ResidenceGuestsViewState();
}

class _ResidenceGuestsViewState extends State<_ResidenceGuestsView> {
  final _plateCtrl = TextEditingController();
  final _hostCtrl = TextEditingController();
  String _passType = 'FREE_WINDOW';
  int _hours = 24;
  bool _loading = true;
  bool _saving = false;
  String? _err;
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _blocks = [];
  List<Map<String, dynamic>> _groups = [];
  int? _selBlockId;
  int? _selGroupId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _plateCtrl.dispose();
    _hostCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      final prov = context.read<ParkingProvider>();
      final api = prov.api;
      final res = await Future.wait([
        api.get('/api/guest-passes', query: {'active_only': 'true'}),
        prov.featurePoolQuotas
            ? api.get('/api/blocks').catchError((_) => <dynamic>[])
            : Future.value(<dynamic>[]),
        prov.featurePoolQuotas
            ? api.get('/api/groups').catchError((_) => <dynamic>[])
            : Future.value(<dynamic>[]),
      ]);
      if (!mounted) return;
      setState(() {
        _items = (res[0] is List)
            ? (res[0] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
        _blocks = (res[1] is List)
            ? (res[1] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
        _groups = (res[2] is List)
            ? (res[2] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
      });
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _add() async {
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      final prov = context.read<ParkingProvider>();
      await prov.api.post('/api/guest-passes', {
        'plate_number': _plateCtrl.text.trim(),
        'host_name': _hostCtrl.text.trim(),
        'pass_type': _passType,
        'discount_minutes': 0,
        'hours': _hours,
        'created_by': 'SECURITY',
      });
      _plateCtrl.clear();
      _hostCtrl.clear();
      _selBlockId = null;
      _selGroupId = null;
      await prov.refreshActive();
      await _load();
      await widget.onChanged();
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete(int id) async {
    try {
      final prov = context.read<ParkingProvider>();
      await prov.api.delete('/api/guest-passes/$id');
      await prov.refreshActive();
      await _load();
      await widget.onChanged();
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final filteredGroups = _groups.where((g) {
      if (_selBlockId == null) return true;
      if (_selBlockId == 0) return g['block_id'] == null;
      return toInt(g['block_id']) == _selBlockId;
    }).toList();
    final effectiveGroupId =
        (_selGroupId != null && filteredGroups.any((g) => toInt(g['id']) == _selGroupId))
            ? _selGroupId
            : null;

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Güvenlik Misafir Kaydı',
              style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: AppColors.textPrimary),
            ),
            const SizedBox(height: 10),
            if (_groups.isNotEmpty) ...[
              Row(
                children: [
                  if (_blocks.isNotEmpty) ...[
                    SizedBox(
                      width: 210,
                      child: InputDecorator(
                        decoration: const InputDecoration(labelText: 'Blok Seç (Opsiyonel)', isDense: true),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<int?>(
                            isDense: true,
                            isExpanded: true,
                            value: _selBlockId,
                            items: [
                              const DropdownMenuItem<int?>(value: null, child: Text('Tüm Bloklar')),
                              ..._blocks.map(
                                (b) => DropdownMenuItem<int?>(
                                  value: toInt(b['id']),
                                  child: Text('${b['name']}'),
                                ),
                              ),
                              const DropdownMenuItem<int?>(value: 0, child: Text('Bloksuz')),
                            ],
                            onChanged: (v) => setState(() {
                              _selBlockId = v;
                              _selGroupId = null;
                            }),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Daire Seç (Davet Edeni Otomatik Doldurur)',
                        isDense: true,
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<int?>(
                          isDense: true,
                          isExpanded: true,
                          value: effectiveGroupId,
                          items: [
                            const DropdownMenuItem<int?>(
                              value: null,
                              child: Text('Listeden seçiniz veya aşağıya elle yazınız...'),
                            ),
                            ...filteredGroups.map(
                              (g) => DropdownMenuItem<int?>(
                                value: toInt(g['id']),
                                child: Text('${g['name']}'),
                              ),
                            ),
                          ],
                          onChanged: (v) {
                            setState(() {
                              _selGroupId = v;
                              if (v != null) {
                                final g = filteredGroups.where((e) => toInt(e['id']) == v).firstOrNull;
                                if (g != null) _hostCtrl.text = '${g['name'] ?? ''}';
                              }
                            });
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _plateCtrl,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'Misafir Plaka',
                      hintText: '34 MIS 01',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _hostCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Davet Eden (Daire / Sakin)',
                      hintText: 'Örn: A Blok - Daire 14',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 185,
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'İzin Tipi', isDense: true),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        isDense: true,
                        isExpanded: true,
                        value: _passType,
                        items: const [
                          DropdownMenuItem(value: 'FREE_WINDOW', child: Text('Süreli Geçiş')),
                          DropdownMenuItem(value: 'SINGLE_EXIT', child: Text('Tek Seferlik Çıkış')),
                        ],
                        onChanged: (v) => setState(() => _passType = v ?? 'FREE_WINDOW'),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 120,
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Süre', isDense: true),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<int>(
                        isDense: true,
                        isExpanded: true,
                        value: _hours,
                        items: const [
                          DropdownMenuItem(value: 4, child: Text('4 Saat')),
                          DropdownMenuItem(value: 12, child: Text('12 Saat')),
                          DropdownMenuItem(value: 24, child: Text('24 Saat')),
                          DropdownMenuItem(value: 72, child: Text('3 Gün')),
                        ],
                        onChanged: (v) => setState(() => _hours = v ?? 24),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                ElevatedButton.icon(
                  onPressed: _saving ? null : _add,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.green,
                    foregroundColor: AppColors.onAccent,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                  ),
                  icon: const Icon(Icons.add, size: 17),
                  label: Text(_saving ? '...' : 'Tanımla'),
                ),
              ],
            ),
            if (_err != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_err!, style: TextStyle(color: AppColors.red, fontSize: 12)),
              ),
            const Divider(height: 22),
            Text(
              'Aktif Misafir Araçlar (${_items.length})',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _items.isEmpty
                      ? Center(
                          child: Text(
                            'Aktif misafir kaydı bulunmuyor.',
                            style: TextStyle(color: AppColors.textSecondary),
                          ),
                        )
                      : ListView.separated(
                          itemCount: _items.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (_, i) {
                            final it = _items[i];
                            final id = toInt(it['id']);
                            final typeLbl = it['pass_type'] == 'SINGLE_EXIT'
                                ? 'Tek Seferlik'
                                : 'Süreli İzin';
                            return Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                              decoration: BoxDecoration(
                                color: AppColors.bg.withValues(alpha: 0.7),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: AppColors.border),
                              ),
                              child: Row(
                                children: [
                                  PlateBadge(plate: '${it['plate_number'] ?? ''}'),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      '${it['host_name'] ?? ''}  •  $typeLbl  •  Bitiş: ${it['valid_until'] ?? '-'}',
                                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Misafir İznini İptal Et',
                                    icon: Icon(Icons.delete_outline, size: 18, color: AppColors.red),
                                    onPressed: () => _delete(id),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickResidenceGuestDialog extends StatefulWidget {
  final List<Map<String, dynamic>> blocks;
  final List<Map<String, dynamic>> groups;

  const _QuickResidenceGuestDialog({
    required this.blocks,
    required this.groups,
  });

  @override
  State<_QuickResidenceGuestDialog> createState() => _QuickResidenceGuestDialogState();
}

class _QuickResidenceGuestDialogState extends State<_QuickResidenceGuestDialog> {
  final _plateCtrl = TextEditingController();
  final _hostCtrl = TextEditingController();
  String _passType = 'FREE_WINDOW';
  int _hours = 24;
  int? _blockId;
  int? _groupId;
  bool _saving = false;
  String? _err;

  @override
  void dispose() {
    _plateCtrl.dispose();
    _hostCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_plateCtrl.text.trim().isEmpty || _hostCtrl.text.trim().isEmpty) {
      setState(() => _err = 'Plaka ve davet eden daire zorunludur.');
      return;
    }
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      await context.read<ParkingProvider>().api.post('/api/guest-passes', {
        'plate_number': _plateCtrl.text.trim(),
        'host_name': _hostCtrl.text.trim(),
        'pass_type': _passType,
        'discount_minutes': 0,
        'hours': _hours,
        'created_by': 'SECURITY',
      });
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _err = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final filteredGroups = widget.groups.where((g) {
      if (_blockId == null) return true;
      if (_blockId == 0) return g['block_id'] == null;
      return toInt(g['block_id']) == _blockId;
    }).toList();
    final effectiveGroupId =
        (_groupId != null && filteredGroups.any((g) => toInt(g['id']) == _groupId))
            ? _groupId
            : null;

    return AlertDialog(
      title: const Text('Hızlı Misafir Araç Tanımla'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.groups.isNotEmpty) ...[
              Row(
                children: [
                  if (widget.blocks.isNotEmpty) ...[
                    SizedBox(
                      width: 165,
                      child: InputDecorator(
                        decoration: const InputDecoration(labelText: 'Blok', isDense: true),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<int?>(
                            isDense: true,
                            isExpanded: true,
                            value: _blockId,
                            items: [
                              const DropdownMenuItem<int?>(value: null, child: Text('Tüm Bloklar')),
                              ...widget.blocks.map(
                                (b) => DropdownMenuItem<int?>(
                                  value: toInt(b['id']),
                                  child: Text('${b['name']}'),
                                ),
                              ),
                            ],
                            onChanged: (v) => setState(() {
                              _blockId = v;
                              _groupId = null;
                            }),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: InputDecorator(
                      decoration: const InputDecoration(labelText: 'Daire Seç (Opsiyonel)', isDense: true),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<int?>(
                          isDense: true,
                          isExpanded: true,
                          value: effectiveGroupId,
                          items: [
                            const DropdownMenuItem<int?>(value: null, child: Text('Daire seçiniz...')),
                            ...filteredGroups.map(
                              (g) => DropdownMenuItem<int?>(
                                value: toInt(g['id']),
                                child: Text('${g['name']}'),
                              ),
                            ),
                          ],
                          onChanged: (v) {
                            setState(() {
                              _groupId = v;
                              if (v != null) {
                                final g = filteredGroups.where((e) => toInt(e['id']) == v).firstOrNull;
                                if (g != null) _hostCtrl.text = '${g['name'] ?? ''}';
                              }
                            });
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            TextField(
              controller: _plateCtrl,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'Misafir Plaka *', hintText: '34 MIS 01'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _hostCtrl,
              decoration: const InputDecoration(
                labelText: 'Davet Eden (Daire / Sakin) *',
                hintText: 'Örn: A Blok - Daire 14',
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'İzin Tipi', isDense: true),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        isDense: true,
                        isExpanded: true,
                        value: _passType,
                        items: const [
                          DropdownMenuItem(value: 'FREE_WINDOW', child: Text('Süreli Geçiş')),
                          DropdownMenuItem(value: 'SINGLE_EXIT', child: Text('Tek Seferlik Çıkış')),
                        ],
                        onChanged: (v) => setState(() => _passType = v ?? 'FREE_WINDOW'),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 130,
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Geçerlilik', isDense: true),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<int>(
                        isDense: true,
                        isExpanded: true,
                        value: _hours,
                        items: const [
                          DropdownMenuItem(value: 4, child: Text('4 Saat')),
                          DropdownMenuItem(value: 12, child: Text('12 Saat')),
                          DropdownMenuItem(value: 24, child: Text('24 Saat')),
                          DropdownMenuItem(value: 72, child: Text('3 Gün')),
                        ],
                        onChanged: (v) => setState(() => _hours = v ?? 24),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (_err != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_err!, style: TextStyle(color: AppColors.red, fontSize: 12)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('İptal'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _submit,
          child: Text(_saving ? 'Kaydediliyor...' : 'Tanımla'),
        ),
      ],
    );
  }
}

class _ManualEntryDialog extends StatefulWidget {
  final String initialPlate;
  final List<Map<String, dynamic>> groups;

  const _ManualEntryDialog({
    required this.initialPlate,
    required this.groups,
  });

  @override
  State<_ManualEntryDialog> createState() => _ManualEntryDialogState();
}

class _ManualEntryDialogState extends State<_ManualEntryDialog> {
  late final TextEditingController _plateCtrl;
  final TextEditingController _noteCtrl =
      TextEditingController(text: 'Güvenlik manuel giriş onayı');
  final TextEditingController _customUnitCtrl = TextEditingController();
  int? _selectedVisitGroupId;
  bool _isForeign = false;
  String? _plateErr;

  @override
  void initState() {
    super.initState();
    _plateCtrl = TextEditingController(text: widget.initialPlate);
  }

  @override
  void dispose() {
    _plateCtrl.dispose();
    _noteCtrl.dispose();
    _customUnitCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final raw = _plateCtrl.text.trim();
    final clean = _isForeign
        ? raw.toUpperCase()
        : raw.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
    if (clean.length < 2) {
      setState(() => _plateErr = 'Giriş için geçerli bir plaka girin.');
      return;
    }
    final selectedGroup = _selectedVisitGroupId != null
        ? widget.groups.where((g) => toInt(g['id']) == _selectedVisitGroupId).firstOrNull
        : null;
    final label = selectedGroup != null
        ? '${selectedGroup['name'] ?? ''}'.trim()
        : _customUnitCtrl.text.trim();
    Navigator.of(context).pop((
      plate: raw,
      isForeign: _isForeign,
      note: _noteCtrl.text.trim(),
      visitGroupId: _selectedVisitGroupId,
      visitUnitLabel: label.isEmpty ? null : label,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Giriş Bariyerini Aç'),
      content: SizedBox(
        width: 390,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Plaka girildiğinde araç "İçerideki Araçlar" listesine eklenir, giriş bariyeri açılır ve çıkışta otomatik olarak çıkış yapılır.',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _plateCtrl,
                autofocus: true,
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  labelText: 'Plaka (Zorunlu)',
                  hintText: 'Örn: 34ABC123',
                  errorText: _plateErr,
                ),
                onChanged: (_) {
                  if (_plateErr != null) setState(() => _plateErr = null);
                },
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 10),
              if (widget.groups.isNotEmpty) ...[
                InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Gidilecek Birim / Daire (Opsiyonel)',
                    isDense: true,
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<int?>(
                      isDense: true,
                      isExpanded: true,
                      value: _selectedVisitGroupId,
                      items: [
                        const DropdownMenuItem<int?>(
                          value: null,
                          child: Text('Belirtilmedi / Serbest Yaz'),
                        ),
                        ...widget.groups.map(
                          (g) => DropdownMenuItem<int?>(
                            value: toInt(g['id']),
                            child: Text('${g['name'] ?? ''}'),
                          ),
                        ),
                      ],
                      onChanged: (v) => setState(() => _selectedVisitGroupId = v),
                    ),
                  ),
                ),
                if (_selectedVisitGroupId == null) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _customUnitCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Birim / Daire (Opsiyonel)',
                      hintText: 'Örn: A Blok - Daire 5 veya Yönetim',
                      isDense: true,
                    ),
                  ),
                ],
              ] else
                TextField(
                  controller: _customUnitCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Gidilecek Birim / Daire (Opsiyonel)',
                    hintText: 'Örn: A Blok - Daire 5',
                  ),
                ),
              const SizedBox(height: 10),
              TextField(
                controller: _noteCtrl,
                decoration: const InputDecoration(
                  labelText: 'Açıklama / Güvenlik Notu',
                ),
              ),
              const SizedBox(height: 4),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _isForeign,
                title: const Text(
                  'Yabancı / Özel Plaka Formatı',
                  style: TextStyle(fontSize: 13),
                ),
                onChanged: (v) => setState(() => _isForeign = v == true),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Vazgeç'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.green,
            foregroundColor: AppColors.onAccent,
          ),
          onPressed: _submit,
          child: const Text('Girişi Aç & Ekle'),
        ),
      ],
    );
  }
}
