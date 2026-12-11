import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../core/api_client.dart';
import '../core/config.dart';
import '../core/formatters.dart';
import '../core/sound_service.dart';
import '../core/theme.dart';
import '../models/models.dart';

enum CenterPanel {
  checkout,
  tariffs,
  subscribers,
  pools,
  services,
  comms,
  reports,
  analytics,
  settings,
  server,
  media,
}

enum AnalyticsDatePreset { today, last7, last30, custom }

/// Medya Merkezi penceresine/paneline gönderilen otomasyon komutu.
class MediaCommand {
  final String type; // 'INTERRUPT', 'RESTORE', 'PERMISSION_REVOKED'
  final String? event;
  final bool mute;
  final bool pause;
  final bool minimize;
  final bool restore;
  final bool resume;
  final String? reason;

  const MediaCommand({
    required this.type,
    this.event,
    this.mute = false,
    this.pause = false,
    this.minimize = false,
    this.restore = false,
    this.resume = false,
    this.reason,
  });
}

const Map<String, String> mediaEventLabels = {
  'EXIT_PAYMENT_REQUIRED': 'Çıkışta Onay Bekleyen Araç',
  'EXIT_FUZZY_MATCH': 'Çıkışta Yakın Plaka Eşleşmesi',
  'EXIT_NO_MATCH': 'Çıkışta Kayıt Bulunamayan Araç',
  'BLACKLIST_ALERT': 'Kara Liste Alarmı',
  'ENTRY_EVENT': 'Giriş Bariyeri',
  'EXIT_EVENT': 'Otomatik Çıkış',
};

const String defaultMediaTriggerEventsRaw =
    'EXIT_PAYMENT_REQUIRED,EXIT_FUZZY_MATCH,EXIT_NO_MATCH,BLACKLIST_ALERT';

/// Ana bilgisayar bildirim zilinde listelenen olay/yıkama bildirimi kaydı.
class AppNotification {
  final String id;
  final String kind; // 'WASH_READY' | 'ALERT' | 'VALET_CALL'
  String title;
  String subtitle;
  String? plate;
  int? orderId;
  int? valetTicketId;
  String? valetTicketCode;
  String? valetStatus;
  String? keyHookNo;
  String? parkingZone;
  String? phone;
  String notifyChannel; // 'SMS' | 'WHATSAPP' | 'BOTH'
  String waMeUrl;
  double amountDue;
  String paymentStatus;
  bool notifyCustomer;
  bool messageSent;
  String? messageStatus;
  String? messageError;
  bool isRead;
  final DateTime createdAt;

  AppNotification({
    required this.id,
    required this.kind,
    required this.title,
    required this.subtitle,
    this.plate,
    this.orderId,
    this.valetTicketId,
    this.valetTicketCode,
    this.valetStatus,
    this.keyHookNo,
    this.parkingZone,
    this.phone,
    this.notifyChannel = 'SMS',
    this.waMeUrl = '',
    this.amountDue = 0,
    this.paymentStatus = '',
    this.notifyCustomer = true,
    this.messageSent = false,
    this.messageStatus,
    this.messageError,
    this.isRead = false,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  bool get needsDispatch =>
      (kind == 'WASH_READY' && notifyCustomer && !messageSent) ||
      (kind == 'VALET_CALL' && valetStatus != 'READY' && valetStatus != 'DELIVERED');
}

class ParkingProvider extends ChangeNotifier {
  final ApiClient api = ApiClient();

  ParkingProvider() {
    AppColors.apply(activeTheme);
    api.onUnauthorized = () {
      adminIsMaster = false;
      activeCenterPanel = CenterPanel.checkout;
      _emitNotice('Yönetici oturumu kilitlendi.', NoticeLevel.warning);
      _notify();
    };
  }

  bool _disposed = false;
  bool adminIsMaster = false;
  bool cashierMode = false;
  bool kioskModeActive = false;
  String? kioskModeOverride;
  String kioskId = 'KIOSK-1';
  Map<String, dynamic>? lastKioskAutoDetect;
  int kioskAutoDetectSeq = 0;
  Map<String, dynamic>? lastKioskTxUpdate;
  int subscribersRefreshSeq = 0;
  CenterPanel activeCenterPanel = CenterPanel.checkout;
  bool analyticsLoading = false;
  String? analyticsError;
  Map<String, dynamic>? analyticsData;
  AnalyticsDatePreset selectedDateRangePreset = AnalyticsDatePreset.last7;
  DateTime analyticsStartDate = DateTime.now().subtract(const Duration(days: 6));
  DateTime analyticsEndDate = DateTime.now();

  String get effectiveKioskMode {
    final m = (kioskModeOverride ?? settings['kiosk_mode'] ?? 'EXIT_LANE').toUpperCase();
    return m == 'PAY_ON_FOOT' ? 'PAY_ON_FOOT' : 'EXIT_LANE';
  }

  String get posProviderMode =>
      (settings['pos_provider_mode'] ?? 'MOCK_POS').toUpperCase();

  bool get exitLoopActive {
    final bits = relayIoStatus['di_bits'];
    final ch = int.tryParse(settings['di_exit_loop_channel'] ?? '2') ?? 2;
    if (bits is List && ch >= 1 && ch <= bits.length) {
      return bits[ch - 1] == true || bits[ch - 1] == 1;
    }
    return false;
  }
  bool get adminUnlocked => api.adminToken != null && api.adminToken!.isNotEmpty;
  String get serverUrl => AppConfig.apiBase;
  WebSocketChannel? _channel;
  StreamSubscription? _wsSub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  Timer? _refreshTimer;
  Timer? _snapshotTimer;
  Timer? _themeTimer;
  Timer? _autoCollapseTimer;
  bool _pollingSnapshots = false;

  // Bildirim Zili & Yüzer Pencere Durumu
  final List<AppNotification> notifications = [];
  bool notificationOpen = false;
  bool notificationFloating = false;
  double notificationRight = 14;
  double notificationTop = 10;
  bool autoFloatOnWashReady = true;
  bool autoCollapseAfterSend = true;

  int get unreadNotificationCount =>
      notifications.where((n) => !n.isRead).length;
  int get pendingWashNotifyCount =>
      notifications.where((n) => n.needsDispatch).length;

  // Yerel tema seçimi (her bilgisayar kendi tema tercihini server.json'da saklar)
  String themeId = AppConfig.themeId;
  bool autoDayNight = AppConfig.autoDayNight;
  int dayStartHour = AppConfig.dayStartHour;
  int nightStartHour = AppConfig.nightStartHour;
  String _lastAppliedThemeId = AppConfig.themeId;
  bool soundEnabled = AppConfig.soundEnabled;
  bool dualCameraSideBySide = AppConfig.dualCameraSideBySide;
  List<String> panelOrder = List<String>.from(AppConfig.panelOrder);
  Map<String, List<String>> columnWidgets = {
    for (final e in AppConfig.columnWidgets.entries) e.key: List<String>.from(e.value),
  };
  String panelLayoutPreset = AppConfig.panelLayoutPreset;
  bool printOnCheckout = AppConfig.printOnCheckout;

  AppThemePreset get activeTheme {
    final isRes = activeEdition == 'RESIDENCE';
    if (autoDayNight) {
      final h = DateTime.now().hour;
      final isDay = dayStartHour < nightStartHour
          ? (h >= dayStartHour && h < nightStartHour)
          : (dayStartHour > nightStartHour
              ? (h >= dayStartHour || h < nightStartHour)
              : false);
      if (isRes) {
        return AppTheme.byId(isDay ? 'warm_residence' : 'warm_night');
      }
      if (isDay) {
        return AppTheme.byId('daylight_clean');
      }
      return AppTheme.byId(themeId == 'daylight_clean' ? 'midnight_slate' : themeId);
    }
    if (isRes && themeId == 'midnight_slate') {
      return AppTheme.byId('warm_residence');
    }
    return AppTheme.byId(themeId);
  }

  // Bağlantı & sistem
  bool wsConnected = false;
  bool dbOk = true;
  String dbError = '';
  Map<String, String> settings = {};
  bool settingsLoaded = false;
  Map<String, dynamic> networkInfo = {};
  Map<String, dynamic> camerasStatus = {};
  Map<String, dynamic> anprInfo = {};
  Map<String, dynamic> relayIoStatus = {};
  bool demoEnabled = false;
  int? demoCooldownSeconds = 30;
  Map<String, dynamic>? pendingAttention;

  // İstatistikler
  int activeCount = 0;
  int prepaidWaitingCount = 0;
  int capacity = 200;
  double todayCash = 0;
  double todayPos = 0;
  double todayTotal = 0;
  int todayEntries = 0;
  int todayExits = 0;
  int todayManualOpens = 0;

  // Kapı / kamera görünümleri
  final GateView entryGate = GateView();
  final GateView exitGate = GateView();
  Uint8List? entrySnapshot;
  Uint8List? exitSnapshot;
  Uint8List? entryRearSnapshot;
  Uint8List? exitRearSnapshot;
  Uint8List? sideLeftSnapshot;
  Uint8List? sideRightSnapshot;
  bool swapEntryExitCards = false;

  // Listeler
  List<ActiveSession> activeSessions = [];
  List<Map<String, dynamic>> recentEvents = [];
  final List<Map<String, dynamic>> serverLogs = [];
  String searchQuery = '';

  // Orta kolon (aktif çıkış & tahsilat)
  ExitPreview? currentExit;
  List<ExitPreview> fuzzyCandidates = [];
  String? exitReadPlate;
  String? exitReadImage;
  String? exitNoMatchPlate;
  String? lastAutoExitBanner;
  int? lastCheckoutSessionId;
  String? lastCheckoutPlate;
  Map<String, dynamic>? currentShift;
  bool busy = false;

  final StreamController<UiNotice> _noticeController =
      StreamController<UiNotice>.broadcast();
  Stream<UiNotice> get notices => _noticeController.stream;

  final StreamController<MediaCommand> _mediaCommandController =
      StreamController<MediaCommand>.broadcast();
  Stream<MediaCommand> get mediaCommands => _mediaCommandController.stream;

  bool get mediaCenterEnabled => (settings['media_center_enabled'] ?? '0') == '1';
  bool get mediaAutomationEnabled => (settings['media_center_auto_mute'] ?? '1') != '0';
  bool get mediaAutoMuteOnVehicle => mediaAutomationEnabled;

  // Paket Profili (Edition Switcher) & Modül Özellik Bayrakları
  String get activeEdition {
    final code = (settings['active_edition'] ?? 'RESIDENCE').trim().toUpperCase();
    return code == 'RESIDENCE' ? 'RESIDENCE' : 'RESIDENCE';
  }

  String get activeEditionLabel => 'SİTE / REZİDANS';

  bool _flagEnabled(String key, bool fallback) {
    if (!settings.containsKey(key)) return fallback;
    final raw = (settings[key] ?? '').trim().toLowerCase();
    if (raw == 'true' || raw == '1' || raw == 'yes') return true;
    if (raw == 'false' || raw == '0' || raw == 'no') return false;
    return fallback;
  }

  bool get featurePaidTariffs => _flagEnabled('feature_paid_tariffs', false);
  bool get featureKiosk => _flagEnabled('feature_kiosk', false);
  bool get featurePoolQuotas => _flagEnabled('feature_pool_quotas', true);
  bool get featureGuestPasses => _flagEnabled('feature_guest_passes', true);
  bool get featureValet => _flagEnabled('feature_valet', false);
  bool get featureWash => _flagEnabled('feature_wash', false);

  bool isPanelAllowed(CenterPanel panel) => switch (panel) {
        CenterPanel.tariffs => featurePaidTariffs,
        CenterPanel.pools => featurePoolQuotas,
        CenterPanel.services => featureWash,
        _ => true,
      };

  void applyEditionStateMap(Map<String, dynamic> data) {
    final ed = (data['active_edition'] ?? '').toString().trim().toUpperCase();
    if (ed.isNotEmpty) {
      settings['active_edition'] = ed;
    }
    final feats = data['features'];
    if (feats is Map) {
      for (final e in feats.entries) {
        final v = e.value == true || '${e.value}'.toLowerCase() == 'true' || '${e.value}' == '1';
        settings['${e.key}'] = v ? 'true' : 'false';
      }
    }
    if (!featurePaidTariffs && cashierMode) {
      cashierMode = false;
    }
    if (!isPanelAllowed(activeCenterPanel)) {
      activeCenterPanel = CenterPanel.checkout;
    }
    final nextTheme = activeTheme;
    _lastAppliedThemeId = nextTheme.id;
    AppColors.apply(nextTheme);
  }

  Set<String> get mediaTriggerEvents {
    final raw = settings.containsKey('media_center_trigger_events')
        ? (settings['media_center_trigger_events'] ?? '')
        : defaultMediaTriggerEventsRaw;
    return raw
        .split(',')
        .map((e) => e.trim().toUpperCase())
        .where((e) => e.isNotEmpty)
        .toSet();
  }

  bool get mediaActionMute => (settings['media_center_action_mute'] ?? '1') != '0';
  bool get mediaActionPause => (settings['media_center_action_pause'] ?? '1') != '0';
  bool get mediaActionMinimize => (settings['media_center_action_minimize'] ?? '1') != '0';

  bool get mediaEntryActionMute => (settings['media_center_entry_action_mute'] ?? '1') != '0';
  bool get mediaEntryActionPause => (settings['media_center_entry_action_pause'] ?? '0') == '1';
  bool get mediaEntryActionMinimize => (settings['media_center_entry_action_minimize'] ?? '0') == '1';

  bool get mediaAutoRestoreOnExitComplete => (settings['media_center_auto_restore'] ?? '0') == '1';
  bool get mediaAutoResumeOnExitComplete => (settings['media_center_auto_resume'] ?? '0') == '1';

  List<String> get mediaAllowedDomains => (settings['media_center_allowed_domains'] ?? '')
      .split(RegExp(r'[,\s;]+'))
      .map((e) => e.trim().toLowerCase())
      .where((e) => e.isNotEmpty)
      .toList();

  void triggerMediaAutomationForEvent(String eventName, {bool forceTest = false}) {
    if (!forceTest) {
      if (!mediaCenterEnabled || !mediaAutomationEnabled) return;
      if (!mediaTriggerEvents.contains(eventName)) return;
    }
    final isEntry = eventName == 'ENTRY_EVENT';
    final mute = isEntry ? mediaEntryActionMute : mediaActionMute;
    final pause = isEntry ? mediaEntryActionPause : mediaActionPause;
    final minimize = isEntry ? mediaEntryActionMinimize : mediaActionMinimize;
    if (!mute && !pause && !minimize) return;

    if (minimize && activeCenterPanel == CenterPanel.media) {
      activeCenterPanel = CenterPanel.checkout;
      if (forceTest) _notify();
    }
    if (!_disposed && !_mediaCommandController.isClosed) {
      _mediaCommandController.add(
        MediaCommand(
          type: 'INTERRUPT',
          event: eventName,
          mute: mute,
          pause: pause,
          minimize: minimize,
          reason: eventName == 'TEST'
              ? 'Test otomasyonu'
              : (mediaEventLabels[eventName] ?? 'Araç olayı'),
        ),
      );
    }
  }

  void _triggerMediaRestoreOnExitComplete() {
    if (!mediaCenterEnabled || !mediaAutomationEnabled) return;
    if (!mediaAutoRestoreOnExitComplete && !mediaAutoResumeOnExitComplete) return;
    if (currentExit != null || fuzzyCandidates.isNotEmpty || exitNoMatchPlate != null) {
      return;
    }
    if (!_disposed && !_mediaCommandController.isClosed) {
      _mediaCommandController.add(
        MediaCommand(
          type: 'RESTORE',
          event: 'EXIT_EVENT',
          restore: mediaAutoRestoreOnExitComplete,
          resume: mediaAutoResumeOnExitComplete,
          reason: 'Çıkış işlemi tamamlandı',
        ),
      );
    }
  }

  int panelFlexFor(String panelId) {
    final base = switch (panelLayoutPreset) {
      'camera_focus' => {'cameras': 4, 'checkout': 4, 'active': 2},
      'list_focus' => {'cameras': 2, 'checkout': 4, 'active': 4},
      _ => {'cameras': 3, 'checkout': 4, 'active': 3},
    };
    var flex = base[panelId] ?? 3;
    if (panelId == 'cameras' && dualCameraSideBySide && flex < 4) {
      flex = 4;
    }
    return flex;
  }

  Future<void> swapOrMovePanel(String fromId, String toId) async {
    if (fromId == toId) return;
    final fromIdx = panelOrder.indexOf(fromId);
    final toIdx = panelOrder.indexOf(toId);
    if (fromIdx < 0 || toIdx < 0) return;
    final next = List<String>.from(panelOrder);
    next[fromIdx] = toId;
    next[toIdx] = fromId;
    panelOrder = next;
    _notify();
    await AppConfig.savePanelLayout(order: panelOrder);
  }

  Future<void> setPanelLayoutPreset(String preset) async {
    if (!{'balanced', 'camera_focus', 'list_focus'}.contains(preset)) return;
    panelLayoutPreset = preset;
    _notify();
    await AppConfig.savePanelLayout(preset: preset);
  }

  int moduleFlexFor(String moduleId) {
    return switch (moduleId) {
      'checkout' => 65,
      'active_vehicles' => 65,
      'entry_camera' => 50,
      'exit_camera' => 50,
      'recent_events' => 35,
      _ => 50,
    };
  }

  int columnFlexFor(String colId) {
    final items = columnWidgets[colId] ?? const [];
    final base = switch (panelLayoutPreset) {
      'camera_focus' => {'left': 4, 'center': 4, 'right': 2},
      'list_focus' => {'left': 2, 'center': 4, 'right': 4},
      _ => {'left': 3, 'center': 4, 'right': 3},
    };
    var flex = base[colId] ?? 3;
    if (items.contains('checkout') && flex < 4) {
      flex = 4;
    }
    if (dualCameraSideBySide &&
        (items.contains('entry_camera') || items.contains('exit_camera')) &&
        flex < 4) {
      flex = 4;
    }
    return flex;
  }

  Future<void> moveModuleTo({
    required String moduleId,
    required String targetColumn,
    required int targetIndex,
  }) async {
    if (!AppConfig.allPanelModules.contains(moduleId)) return;
    if (!const {'left', 'center', 'right'}.contains(targetColumn)) return;

    String? sourceCol;
    int oldIndex = -1;
    for (final col in const ['left', 'center', 'right']) {
      final list = columnWidgets[col] ?? const [];
      final idx = list.indexOf(moduleId);
      if (idx != -1) {
        sourceCol = col;
        oldIndex = idx;
        break;
      }
    }
    if (sourceCol == null) return;

    var insertIdx = targetIndex;
    if (sourceCol == targetColumn && oldIndex < insertIdx) {
      insertIdx--;
    }

    columnWidgets[sourceCol]!.removeAt(oldIndex);
    final dst = columnWidgets[targetColumn]!;
    insertIdx = insertIdx.clamp(0, dst.length);
    dst.insert(insertIdx, moduleId);
    _notify();
    await AppConfig.saveColumnWidgets(columnWidgets);
  }

  Future<void> applySplitCameraPreset() async {
    columnWidgets = {
      'left': ['entry_camera', 'active_vehicles'],
      'center': ['checkout', 'recent_events'],
      'right': ['exit_camera'],
    };
    panelLayoutPreset = 'balanced';
    _notify();
    await AppConfig.saveColumnWidgets(columnWidgets);
    await AppConfig.savePanelLayout(preset: panelLayoutPreset);
  }

  Future<void> resetPanelLayout() async {
    panelOrder = List<String>.from(AppConfig.defaultPanelOrder);
    columnWidgets = AppConfig.defaultColumnWidgets();
    panelLayoutPreset = 'balanced';
    _notify();
    await AppConfig.saveColumnWidgets(columnWidgets);
    await AppConfig.savePanelLayout(order: panelOrder, preset: panelLayoutPreset);
  }

  Future<void> setPrintOnCheckout(bool value) async {
    printOnCheckout = value;
    _notify();
    await AppConfig.savePrintOnCheckout(value);
  }

  String get relayMode => (settings['relay_mode'] ?? 'MOCK').toUpperCase();

  List<ActiveSession> get filteredActiveSessions {
    final q = normalizeInput(searchQuery);
    if (q.isEmpty) return activeSessions;
    return activeSessions.where((s) => s.plate.contains(q)).toList();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _emitNotice(String message, [NoticeLevel level = NoticeLevel.info]) {
    if (!_disposed && !_noticeController.isClosed) {
      _noticeController.add(UiNotice(message, level));
    }
  }

  Future<void> init() async {
    AppColors.apply(activeTheme);
    _lastAppliedThemeId = activeTheme.id;
    _themeTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      final next = activeTheme;
      if (!_disposed && next.id != _lastAppliedThemeId) {
        _lastAppliedThemeId = next.id;
        AppColors.apply(next);
        _notify();
      }
    });

    _connectWs();
    await refreshAll();

    _pingTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      try {
        _channel?.sink.add('ping');
      } catch (_) {}
    });

    _refreshTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!_disposed) {
        refreshActive();
        refreshStats();
      }
    });

    _snapshotTimer = Timer.periodic(const Duration(milliseconds: 1200), (_) {
      _pollSnapshots();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _themeTimer?.cancel();
    _pingTimer?.cancel();
    _reconnectTimer?.cancel();
    _refreshTimer?.cancel();
    _snapshotTimer?.cancel();
    _autoCollapseTimer?.cancel();
    _wsSub?.cancel();
    _channel?.sink.close();
    _noticeController.close();
    _mediaCommandController.close();
    super.dispose();
  }

  Future<void> setTheme(
    String newThemeId, {
    bool? auto,
    int? dayStart,
    int? nightStart,
  }) async {
    themeId = newThemeId;
    if (auto != null) autoDayNight = auto;
    if (dayStart != null) dayStartHour = dayStart.clamp(0, 23);
    if (nightStart != null) nightStartHour = nightStart.clamp(0, 23);
    final next = activeTheme;
    _lastAppliedThemeId = next.id;
    AppColors.apply(next);
    _notify();
    await AppConfig.saveTheme(
      newThemeId: themeId,
      newAutoDayNight: autoDayNight,
      newDayStartHour: dayStartHour,
      newNightStartHour: nightStartHour,
    );
  }

  /// Site & Rezidans profilinde Sıcak Gündüz / Sıcak Gece geçişi yapar.
  void toggleResidenceDayNight() {
    setTheme(activeTheme.isDark ? 'warm_residence' : 'warm_night', auto: false);
  }

  Future<void> setSoundEnabled(bool enabled) async {
    soundEnabled = enabled;
    _notify();
    await AppConfig.saveSoundEnabled(enabled);
  }

  Future<void> setDualCameraSideBySide(bool value) async {
    if (dualCameraSideBySide == value) return;
    dualCameraSideBySide = value;
    _notify();
    await AppConfig.saveDualCameraSideBySide(value);
  }

  void toggleEntryExitCards() {
    swapEntryExitCards = !swapEntryExitCards;
    _notify();
  }

  void dismissPendingAttention() {
    if (pendingAttention == null) return;
    pendingAttention = null;
    _notify();
  }

  Future<void> toggleDemoMode(bool enabled, {int? cooldownSeconds = 30}) async {
    try {
      final res = await api.post('/api/admin/demo/toggle', {
        'enabled': enabled,
        'cooldown_seconds': cooldownSeconds,
      });
      if (res is Map) {
        demoEnabled = res['enabled'] == true;
        demoCooldownSeconds = res['cooldown_seconds'] is num
            ? (res['cooldown_seconds'] as num).toInt()
            : null;
      }
      pendingAttention = null;
      _emitNotice(
        demoEnabled
            ? 'İzole Demo Modu başlatıldı (Gerçek verilere yazılmaz).'
            : 'Demo Modu kapatıldı, gerçek sisteme dönüldü.',
        demoEnabled ? NoticeLevel.warning : NoticeLevel.info,
      );
      _notify();
      await refreshAll();
    } catch (e) {
      _emitNotice('Demo modu değiştirilemedi: $e', NoticeLevel.error);
    }
  }

  Future<Map<String, dynamic>?> triggerCameraRead(String channel) async {
    try {
      final res = await api.post('/api/cameras/$channel/trigger-read', {});
      if (res is Map) {
        final map = Map<String, dynamic>.from(res);
        if (map['ok'] == true) {
          _emitNotice(
            'Anlık okuma: ${plateDisplay(map['plate'] as String?)} (%${(toDouble(map['confidence']) * 100).round()})',
            NoticeLevel.success,
          );
        } else {
          _emitNotice(
            (map['message'] ?? 'Plaka okunamadı.').toString(),
            NoticeLevel.warning,
          );
        }
        await _refreshCameras();
        return map;
      }
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
    }
    return null;
  }

  Future<bool> swapSpecificCameraChannels(String fromCh, String toCh) async {
    const channelKeys = {
      'ENTRY': 'entry_rtsp_url',
      'ENTRY_REAR': 'entry_rear_rtsp_url',
      'EXIT': 'exit_rtsp_url',
      'EXIT_REAR': 'exit_rear_rtsp_url',
      'SIDE_LEFT': 'side_left_rtsp_url',
      'SIDE_RIGHT': 'side_right_rtsp_url',
    };
    final f = fromCh.toUpperCase();
    final t = toCh.toUpperCase();
    final fk = channelKeys[f];
    final tk = channelKeys[t];
    if (fk == null || tk == null || f == t) return false;

    final fv = settings[fk] ?? '${camerasStatus[f]?['source'] ?? ''}';
    final tv = settings[tk] ?? '${camerasStatus[t]?['source'] ?? ''}';
    try {
      final res = await api.put('/api/admin/settings', {
        'values': {fk: tv, tk: fv},
      });
      if (res is Map) {
        settings = res.map((k, v) => MapEntry('$k', '${v ?? ''}'));
      } else {
        settings[fk] = tv;
        settings[tk] = fv;
      }
      void clearSnap(String ch) {
        if (ch == 'ENTRY') entrySnapshot = null;
        if (ch == 'ENTRY_REAR') entryRearSnapshot = null;
        if (ch == 'EXIT') exitSnapshot = null;
        if (ch == 'EXIT_REAR') exitRearSnapshot = null;
        if (ch == 'SIDE_LEFT') sideLeftSnapshot = null;
        if (ch == 'SIDE_RIGHT') sideRightSnapshot = null;
      }

      clearSnap(f);
      clearSnap(t);
      _notify();
      await _refreshCameras();
      _emitNotice('Kamera kaynakları takas edildi ($f ⇄ $t).', NoticeLevel.info);
      return true;
    } catch (e) {
      _emitNotice('Kamera takası başarısız: $e', NoticeLevel.error);
      return false;
    }
  }

  void playCue(SoundCue cue) {
    if (soundEnabled) {
      SoundService.play(cue);
    }
  }

  void playCueSequence(List<SoundCue> cues) {
    if (soundEnabled) {
      SoundService.playSequence(cues);
    }
  }

  void testSound(SoundCue cue) {
    SoundService.play(cue);
  }

  // ---------------------------------------------------------------- WebSocket
  void _connectWs() {
    if (_disposed) return;
    _wsSub?.cancel();
    _channel?.sink.close();
    try {
      final ch = WebSocketChannel.connect(Uri.parse(AppConfig.wsUrl));
      _channel = ch;
      _wsSub = ch.stream.listen(
        (raw) {
          if (!wsConnected) {
            wsConnected = true;
            _notify();
          }
          _handleWsMessage(raw);
        },
        onError: (_) => _onWsClosed(),
        onDone: _onWsClosed,
        cancelOnError: true,
      );
    } catch (_) {
      _onWsClosed();
    }
  }

  void _onWsClosed() {
    if (_disposed) return;
    if (wsConnected) {
      wsConnected = false;
      _notify();
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 3), _connectWs);
  }

  bool _isForeignFrom(Map data) {
    final sess = data['session'] is Map ? data['session'] as Map : null;
    return data['is_foreign_plate'] == true || sess?['is_foreign_plate'] == true;
  }

  String _countryFrom(Map data) {
    final sess = data['session'] is Map ? data['session'] as Map : null;
    final raw = (data['country_code'] ?? sess?['country_code'] ?? '').toString().trim().toUpperCase();
    if (raw.isNotEmpty) return raw;
    return _isForeignFrom(data) ? 'INT' : 'TR';
  }

  @visibleForTesting
  void handleWsMessageForTest(String raw) => _handleWsMessage(raw);

  void _handleWsMessage(dynamic raw) {
    if (raw is! String) return;
    Map<String, dynamic> msg;
    try {
      msg = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return;
    }
    final type = (msg['type'] ?? '').toString();
    final data = msg['data'] is Map
        ? Map<String, dynamic>.from(msg['data'] as Map)
        : <String, dynamic>{};

    switch (type) {
      case 'HELLO':
        wsConnected = true;
        dbOk = data['db_ok'] != false;
        dbError = (data['db_error'] ?? '').toString();
        if (data['stats'] is Map) {
          _applyStats(Map<String, dynamic>.from(data['stats'] as Map));
        }
        if (data['settings'] is Map) {
          settings = (data['settings'] as Map)
              .map((k, v) => MapEntry('$k', '${v ?? ''}'));
          settingsLoaded = true;
          if (!mediaCenterEnabled) {
            if (activeCenterPanel == CenterPanel.media) {
              activeCenterPanel = CenterPanel.checkout;
            }
            if (!_disposed && !_mediaCommandController.isClosed) {
              _mediaCommandController.add(const MediaCommand(type: 'PERMISSION_REVOKED'));
            }
          }
        }
        if (data['cameras'] is Map) {
          camerasStatus = Map<String, dynamic>.from(data['cameras'] as Map);
        }
        if (data['network'] is Map) {
          networkInfo = Map<String, dynamic>.from(data['network'] as Map);
        }
        if (data['anpr'] is Map) {
          anprInfo = Map<String, dynamic>.from(data['anpr'] as Map);
        }
        if (data['relay_io'] is Map) {
          relayIoStatus = Map<String, dynamic>.from(data['relay_io'] as Map);
        }
        if (data['demo'] is Map) {
          final dm = Map<String, dynamic>.from(data['demo'] as Map);
          demoEnabled = dm['enabled'] == true;
          demoCooldownSeconds = dm['cooldown_seconds'] is num
              ? (dm['cooldown_seconds'] as num).toInt()
              : null;
        }
        if (data['pending_attention'] is Map) {
          pendingAttention =
              Map<String, dynamic>.from(data['pending_attention'] as Map);
        } else {
          pendingAttention = null;
        }
        _notify();
        refreshAll();
        break;

      case 'ENTRY_EVENT':
        entryGate
          ..plate = data['plate_number'] as String?
          ..isForeign = _isForeignFrom(data)
          ..countryCode = _countryFrom(data)
          ..image = data['image_path'] as String?
          ..confidence =
              data['confidence'] == null ? null : toDouble(data['confidence'])
          ..at = DateTime.now()
          ..warning = data['duplicate'] == true
          ..ignored = false
          ..note = data['warning'] as String? ??
              (data['is_subscriber'] == true ? 'Abone girişi' : null);
        if (data['duplicate'] == true) {
          _emitNotice(
            (data['warning'] ?? '${plateDisplay(entryGate.plate)} zaten içeride')
                .toString(),
            NoticeLevel.warning,
          );
        } else {
          _emitNotice(
            'Giriş açıldı: ${plateDisplay(entryGate.plate)}',
            NoticeLevel.success,
          );
        }
        final entryBarrier = data['barrier'] is Map ? data['barrier'] as Map : null;
        final entryBarrierOpened = entryBarrier != null && entryBarrier['ok'] != false;
        playCueSequence([
          SoundCue.plateRead,
          if (entryBarrierOpened) SoundCue.barrierOpen,
          if (data['duplicate'] != true && entryBarrierOpened) SoundCue.success,
        ]);
        triggerMediaAutomationForEvent('ENTRY_EVENT');
        _notify();
        refreshActive();
        refreshStats();
        refreshRecent();
        break;

      case 'EXIT_PAYMENT_REQUIRED':
        final preview = ExitPreview.fromJson(data);
        exitGate
          ..plate = preview.plate
          ..isForeign = preview.isForeignPlate
          ..countryCode = preview.countryCode
          ..image = preview.exitImage
          ..confidence = preview.confidence
          ..at = DateTime.now()
          ..warning = false
          ..ignored = false
          ..note = 'Ödeme bekleniyor (${money(preview.fee)})';
        currentExit = preview;
        fuzzyCandidates = [];
        exitReadPlate = preview.plate;
        exitReadImage = preview.exitImage;
        exitNoMatchPlate = null;
        lastAutoExitBanner = null;
        playCue(SoundCue.plateRead);
        triggerMediaAutomationForEvent('EXIT_PAYMENT_REQUIRED');
        _emitNotice(
          'Çıkışta ödeme bekleniyor: ${plateDisplay(preview.plate)} — ${money(preview.fee)}',
          NoticeLevel.warning,
        );
        _notify();
        break;

      case 'EXIT_FUZZY_MATCH':
        final plate = data['plate_number'] as String?;
        final img = data['exit_image_path'] as String?;
        final rawList = (data['candidates'] as List?) ?? [];
        fuzzyCandidates = rawList
            .whereType<Map>()
            .map((e) => ExitPreview.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        exitGate
          ..plate = plate
          ..isForeign = _isForeignFrom(data)
          ..countryCode = _countryFrom(data)
          ..image = img
          ..confidence =
              data['confidence'] == null ? null : toDouble(data['confidence'])
          ..at = DateTime.now()
          ..warning = true
          ..ignored = false
          ..note = 'Yakın eşleşme bulundu (${fuzzyCandidates.length} öneri)';
        exitReadPlate = plate;
        exitReadImage = img;
        currentExit = null;
        exitNoMatchPlate = null;
        lastAutoExitBanner = null;
        playCue(SoundCue.plateRead);
        triggerMediaAutomationForEvent('EXIT_FUZZY_MATCH');
        _emitNotice(
          'Çıkışta yakın plaka eşleşmesi: ${plateDisplay(plate)}',
          NoticeLevel.warning,
        );
        _notify();
        break;

      case 'EXIT_NO_MATCH':
        final plate = data['plate_number'] as String?;
        final img = data['exit_image_path'] as String?;
        exitGate
          ..plate = plate
          ..isForeign = _isForeignFrom(data)
          ..countryCode = _countryFrom(data)
          ..image = img
          ..confidence =
              data['confidence'] == null ? null : toDouble(data['confidence'])
          ..at = DateTime.now()
          ..warning = true
          ..ignored = false
          ..note = 'İçeride eşleşen araç bulunamadı';
        exitReadPlate = plate;
        exitReadImage = img;
        exitNoMatchPlate = plate;
        currentExit = null;
        fuzzyCandidates = [];
        lastAutoExitBanner = null;
        playCue(SoundCue.plateRead);
        triggerMediaAutomationForEvent('EXIT_NO_MATCH');
        _emitNotice(
          'Çıkışta kayıt bulunamadı: ${plateDisplay(plate)}',
          NoticeLevel.warning,
        );
        _notify();
        break;

      case 'EXIT_EVENT':
        final plate = data['plate_number'] as String?;
        final img = data['exit_image_path'] as String?;
        final method = data['payment_method'] as String?;
        final sessMap = data['session'] is Map
            ? Map<String, dynamic>.from(data['session'] as Map)
            : null;
        final closedId = sessMap == null ? null : toInt(sessMap['id']);
        exitGate
          ..plate = plate
          ..isForeign = _isForeignFrom(data)
          ..countryCode = _countryFrom(data)
          ..image = img ?? exitGate.image
          ..at = DateTime.now()
          ..warning = false
          ..ignored = false
          ..note = methodLabels[method] ?? 'Çıkış yapıldı';
        if (currentExit != null &&
            closedId != null &&
            currentExit!.sessionId == closedId) {
          currentExit = null;
          fuzzyCandidates = [];
          exitNoMatchPlate = null;
        }
        if (data['auto_opened'] == true) {
          final isPrepaidExit = featurePaidTariffs && data['prepaid'] == true;
          final methodLabel = methodLabels[method] ?? '';
          lastAutoExitBanner = isPrepaidExit
              ? '${plateDisplay(plate)} — İçeriden ön ödemeli otomatik çıkış yapıldı'
              : (methodLabel.isEmpty || methodLabel == 'Otomatik Çıkış'
                  ? '${plateDisplay(plate)} — Otomatik çıkış yapıldı'
                  : '${plateDisplay(plate)} — $methodLabel ile otomatik çıkış yapıldı');
          currentExit = null;
          fuzzyCandidates = [];
          exitNoMatchPlate = null;
        }
        final exitBarrier = data['barrier'] is Map ? data['barrier'] as Map : null;
        final exitBarrierOpened = exitBarrier != null && exitBarrier['ok'] != false;
        final exitAutoOpened = data['auto_opened'] == true;
        playCueSequence([
          if (exitAutoOpened) SoundCue.plateRead,
          if (exitBarrierOpened) SoundCue.barrierOpen,
          SoundCue.success,
        ]);
        if (exitAutoOpened) {
          triggerMediaAutomationForEvent('EXIT_EVENT');
        } else {
          _triggerMediaRestoreOnExitComplete();
        }
        final exitMethodLabel = methodLabels[method] ?? '';
        _emitNotice(
          (featurePaidTariffs && data['prepaid'] == true)
              ? 'Ön ödemeli otomatik çıkış: ${plateDisplay(plate)}'
              : 'Çıkış tamamlandı: ${plateDisplay(plate)}${exitMethodLabel.isEmpty ? '' : ' ($exitMethodLabel)'}',
          NoticeLevel.success,
        );
        _notify();
        refreshActive();
        refreshStats();
        refreshRecent();
        break;

      case 'PREPAY_EVENT':
        final plate = data['plate_number'] as String?;
        final paidAmt = toDouble(data['incremental_paid'] ?? data['paid_amount']);
        playCue(SoundCue.success);
        _emitNotice(
          'İçeride tahsilat alındı: ${plateDisplay(plate)} (${money(paidAmt)})',
          NoticeLevel.success,
        );
        refreshActive();
        refreshStats();
        refreshShift();
        break;

      case 'BARRIER_EVENT':
        final ok = data['ok'] != false;
        final gate = gateLabels[data['gate']] ?? data['gate'];
        if (!ok) {
          playCue(SoundCue.alert);
          _emitNotice(
            '$gate bariyer röle hatası: ${data['error'] ?? 'Bilinmeyen hata'}',
            NoticeLevel.error,
          );
          _upsertAlertNotification(
            id: 'barrier_err_${gate}_${DateTime.now().millisecondsSinceEpoch}',
            title: '$gate Bariyer Röle Hatası',
            subtitle: '${data['error'] ?? 'Röle yanıt vermedi'}',
          );
        } else if (data['trigger_source'] == 'MANUAL_OVERRIDE') {
          playCue(SoundCue.barrierOpen);
          _emitNotice('$gate bariyeri manuel açıldı.', NoticeLevel.info);
        }
        refreshRecent();
        refreshStats();
        break;

      case 'SESSIONS_CHANGED':
        refreshActive();
        refreshStats();
        break;

      case 'SETTINGS_CHANGED':
        settings = data.map((k, v) => MapEntry(k, '${v ?? ''}'));
        settingsLoaded = true;
        if (!mediaCenterEnabled) {
          if (activeCenterPanel == CenterPanel.media) {
            activeCenterPanel = CenterPanel.checkout;
          }
          if (!_disposed && !_mediaCommandController.isClosed) {
            _mediaCommandController.add(const MediaCommand(type: 'PERMISSION_REVOKED'));
          }
        }
        _notify();
        refreshActive();
        refreshStats();
        refreshNetwork();
        break;

      case 'NETWORK_CHANGED':
        networkInfo = data;
        _notify();
        break;

      case 'CAMERA_STATUS':
        if (data['cameras'] is Map) {
          camerasStatus = Map<String, dynamic>.from(data['cameras'] as Map);
        }
        if (data['network'] is Map) {
          networkInfo = Map<String, dynamic>.from(data['network'] as Map);
        }
        if (data['anpr'] is Map) {
          anprInfo = Map<String, dynamic>.from(data['anpr'] as Map);
        }
        if (data['relay_io'] is Map) {
          relayIoStatus = Map<String, dynamic>.from(data['relay_io'] as Map);
        }
        _notify();
        break;

      case 'PLATE_IGNORED':
        if (data['reason'] == 'COOLDOWN') {
          final gate = data['gate'] == 'EXIT' ? exitGate : entryGate;
          final plate = data['plate_number'] as String?;
          final rem = data['remaining_seconds'];
          gate
            ..plate = plate ?? gate.plate
            ..ignored = true
            ..note = 'Çift tetik koruması (${rem}s)';
          _emitNotice(
            '${plateDisplay(plate)} bekleme süresinde (${rem}s)',
            NoticeLevel.info,
          );
          _notify();
        }
        break;

      case 'BLACKLIST_ALERT':
        final isExit = data['gate'] == 'EXIT';
        final gate = isExit ? exitGate : entryGate;
        final plate = data['plate_number'] as String?;
        final note = (data['notes'] ?? data['owner_label'] ?? 'KARA LİSTE').toString();
        gate
          ..plate = plate
          ..isForeign = _isForeignFrom(data)
          ..countryCode = _countryFrom(data)
          ..image = (isExit ? data['exit_image_path'] : data['entry_image_path']) as String? ?? gate.image
          ..at = DateTime.now()
          ..warning = true
          ..ignored = false
          ..note = 'KARA LİSTE: $note';
        playCue(SoundCue.alert);
        triggerMediaAutomationForEvent('BLACKLIST_ALERT');
        _emitNotice(
          'KARA LİSTE ALARMI (${isExit ? 'ÇIKIŞ' : 'GİRİŞ'}): ${plateDisplay(plate)} — $note',
          NoticeLevel.error,
        );
        _upsertAlertNotification(
          id: 'blacklist_${plate ?? 'unknown'}_${isExit ? 'EXIT' : 'ENTRY'}',
          title: 'Kara Liste Alarmı (${isExit ? 'Çıkış' : 'Giriş'})',
          subtitle: note,
          plate: plate,
        );
        _notify();
        refreshRecent();
        break;

      case 'WASH_READY_ALERT':
        _upsertWashNotification(data, fromAlert: true);
        playCue(SoundCue.alert);
        final wPlate = plateDisplay(data['plate_number'] as String?);
        final wSvc = (data['service_name'] ?? 'Yıkama').toString();
        _emitNotice('Yıkama Hazır: $wPlate ($wSvc)', NoticeLevel.success);
        if (autoFloatOnWashReady) {
          notificationOpen = true;
          notificationFloating = true;
        }
        _notify();
        refreshActive();
        if (currentExit != null) {
          _refreshCurrentExitPreview();
        }
        break;

      case 'SERVICE_ORDER_CHANGED':
        if (data['id'] != null) {
          final oid = toInt(data['id']);
          final ws = (data['work_status'] ?? '').toString().toUpperCase();
          if (ws == 'READY') {
            _upsertWashNotification(data, fromAlert: false);
            _notify();
          } else if (ws == 'DELIVERED') {
            final idx = notifications.indexWhere((n) => n.id == 'wash_$oid');
            if (idx >= 0) {
              notifications[idx]
                ..isRead = true
                ..subtitle = '${data['service_name'] ?? 'Hizmet'} • Teslim Edildi';
              _notify();
            }
          }
        }
        refreshActive();
        if (currentExit != null) {
          _refreshCurrentExitPreview();
        }
        break;

      case 'SHIFT_CHANGED':
        refreshShift();
        break;

      case 'ONLINE_RENEWAL_ALERT':
        final rPlate = data['plate_number'] as String?;
        final rDays = toInt(data['duration_days']);
        final rAmt = toDouble(data['amount']);
        final rEnd = '${data['new_end_date'] ?? ''}';
        final rTx = '${data['tx_id'] ?? DateTime.now().millisecondsSinceEpoch}';
        final dispPlate = plateDisplay(rPlate);
        playCue(SoundCue.success);
        _emitNotice(
          '$dispPlate plakalı abone online olarak $rDays günlük yenileme yaptı - ${money(rAmt)}',
          NoticeLevel.success,
        );
        _upsertAlertNotification(
          id: 'renewal_$rTx',
          title: 'Online Yenileme: $dispPlate',
          subtitle: '$rDays gün • ${money(rAmt)} • Yeni Bitiş: $rEnd',
          plate: rPlate,
        );
        subscribersRefreshSeq++;
        _notify();
        refreshActive();
        refreshStats();
        refreshShift();
        break;

      case 'DUAL_CAMERA_VERIFIED':
        final g = data['gate'] == 'EXIT' ? 'Çıkış' : 'Giriş';
        final pl = plateDisplay(data['plate_number'] as String?);
        final corrected = data['corrected'] == true;
        final verified = data['dual_verified'] == true;
        if (corrected) {
          final oldPl = plateDisplay(data['old_plate'] as String?);
          playCue(SoundCue.plateRead);
          _emitNotice(
            '$g Arka Kamera Düzeltmesi: $oldPl -> $pl (Çift Doğrulandı)',
            NoticeLevel.success,
          );
        } else if (verified) {
          playCue(SoundCue.plateRead);
          _emitNotice('$g Ön + Arka Kamera Doğrulandı: $pl', NoticeLevel.success);
        }
        refreshActive();
        if (currentExit != null && data['session_id'] != null) {
          if (toInt(data['session_id']) == currentExit!.sessionId) {
            _refreshCurrentExitPreview();
          }
        }
        break;

      case 'RELAY_IO_STATUS':
        if (data.isNotEmpty) {
          relayIoStatus = data;
          _notify();
        }
        break;

      case 'SERVER_LOG':
        if (data.isNotEmpty) {
          _appendServerLog(data);
          _notify();
        }
        break;

      case 'KIOSK_AUTO_DETECT':
        if (data.isNotEmpty) {
          lastKioskAutoDetect = data;
          kioskAutoDetectSeq++;
          _notify();
        }
        break;

      case 'KIOSK_TX_UPDATED':
        if (data.isNotEmpty) {
          lastKioskTxUpdate = data;
          _notify();
        }
        break;

      case 'EDITION_CHANGED':
        if (data.isNotEmpty) {
          applyEditionStateMap(data);
          _emitNotice('Paket profili güncellendi: $activeEditionLabel', NoticeLevel.info);
          _notify();
        }
        break;

      case 'DEMO_MODE_CHANGED':
        demoEnabled = data['enabled'] == true;
        demoCooldownSeconds = data['cooldown_seconds'] is num
            ? (data['cooldown_seconds'] as num).toInt()
            : null;
        pendingAttention = null;
        _notify();
        refreshAll();
        break;

      case 'GUEST_PASSES_CHANGED':
        refreshActive();
        if (currentExit != null) {
          _refreshCurrentExitPreview();
        }
        break;

      case 'POOL_QUOTA_BLOCKED':
        final plate = data['plate_number'] as String?;
        final reason = (data['reason'] ?? 'Grup Kotası Dolu').toString();
        final grp = (data['group_name'] ?? '').toString();
        entryGate
          ..plate = plate
          ..isForeign = _isForeignFrom(data)
          ..countryCode = _countryFrom(data)
          ..image = data['entry_image_path'] as String? ?? entryGate.image
          ..at = DateTime.now()
          ..warning = true
          ..ignored = false
          ..note = reason;
        playCue(SoundCue.alert);
        _emitNotice('${plateDisplay(plate)} — $reason', NoticeLevel.warning);
        _upsertAlertNotification(
          id: 'pool_${plate ?? 'unknown'}',
          title: grp.isEmpty ? 'Havuz Kotası Dolu' : 'Havuz Kotası Dolu ($grp)',
          subtitle: reason,
          plate: plate,
        );
        _notify();
        refreshRecent();
        break;

      case 'UNREGISTERED_BLOCKED':
        final plate = data['plate_number'] as String?;
        final reason =
            (data['reason'] ?? 'Kayıtsız araç girişine izin verilmedi')
                .toString();
        entryGate
          ..plate = plate
          ..isForeign = _isForeignFrom(data)
          ..countryCode = _countryFrom(data)
          ..image = data['entry_image_path'] as String? ?? entryGate.image
          ..at = DateTime.now()
          ..warning = true
          ..ignored = false
          ..note = reason;
        playCue(SoundCue.alert);
        _emitNotice('${plateDisplay(plate)} — $reason', NoticeLevel.warning);
        _upsertAlertNotification(
          id: 'unreg_${plate ?? 'unknown'}',
          title: 'Kayıtsız Araç Engellendi',
          subtitle: reason,
          plate: plate,
        );
        _notify();
        refreshRecent();
        break;

      case 'VALET_CALL_ALERT':
        _upsertValetNotification(data, urgent: true);
        playCue(SoundCue.alert);
        notificationOpen = true;
        final vPl = plateDisplay(data['plate_number'] as String?);
        final hk = (data['key_hook_no'] ?? '-').toString();
        _emitNotice('Vale Araç Çağırma: $vPl (Anahtar: $hk)', NoticeLevel.warning);
        _notify();
        break;

      case 'VALET_UPDATED':
        if (data.isNotEmpty) {
          final st = (data['status'] ?? '').toString().toUpperCase();
          if (st == 'REQUESTED' || st == 'PREPARING' || st == 'READY') {
            _upsertValetNotification(data, urgent: st == 'REQUESTED');
          } else if (st == 'DELIVERED') {
            final tid = toInt(data['id']);
            notifications.removeWhere((n) => n.id == 'valet_$tid');
          }
          _notify();
        }
        break;

      default:
        break;
    }
  }

  void _appendServerLog(Map<String, dynamic> entry) {
    final seq = entry['seq'];
    if (seq != null && serverLogs.any((e) => e['seq'] == seq)) {
      return;
    }
    serverLogs.add(entry);
    if (serverLogs.length > 600) {
      serverLogs.removeRange(0, serverLogs.length - 600);
    }
  }

  void mergeInitialServerLogs(List<Map<String, dynamic>> items) {
    final existingSeq = serverLogs.map((e) => e['seq']).whereType<int>().toSet();
    final incomingSeq = items.map((e) => e['seq']).whereType<int>().toSet();
    // Sunucu yeniden basladiysa eski seq numaralarini sifirla
    if (incomingSeq.isNotEmpty && existingSeq.isNotEmpty && existingSeq.last > incomingSeq.last) {
      serverLogs.clear();
    }
    for (final item in items) {
      _appendServerLog(item);
    }
    serverLogs.sort((a, b) => toInt(a['seq']).compareTo(toInt(b['seq'])));
    _notify();
  }

  void clearServerLogs() {
    serverLogs.clear();
    _notify();
  }

  Future<void> _refreshCurrentExitPreview() async {
    final pv = currentExit;
    if (pv == null) return;
    try {
      final res = await api.get(
        '/api/parking/sessions/${pv.sessionId}/preview',
        query: {'exit_image_path': pv.exitImage ?? exitReadImage},
      );
      if (res is Map) {
        currentExit = ExitPreview.fromJson(Map<String, dynamic>.from(res));
        _notify();
      }
    } catch (_) {}
  }

  // ---------------------------------------------------------------- REST load
  Future<void> refreshAll() async {
    await Future.wait([
      _refreshHealth(),
      refreshStats(),
      refreshActive(),
      refreshRecent(),
      refreshSettings(),
      _refreshCameras(),
      refreshShift(),
      refreshReadyWashNotifications(),
    ]);
  }

  // ------------------------------------------------------- Bildirim Zili & Yıkama
  void _upsertAlertNotification({
    required String id,
    required String title,
    required String subtitle,
    String? plate,
  }) {
    final existingIdx = notifications.indexWhere((n) => n.id == id);
    final item = AppNotification(
      id: id,
      kind: 'ALERT',
      title: title,
      subtitle: subtitle,
      plate: plate,
      notifyCustomer: false,
      isRead: false,
    );
    if (existingIdx >= 0) {
      notifications.removeAt(existingIdx);
    }
    notifications.insert(0, item);
    if (notifications.length > 60) {
      notifications.removeRange(60, notifications.length);
    }
  }

  void _upsertValetNotification(
    Map<String, dynamic> data, {
    required bool urgent,
  }) {
    final tid = toInt(data['id']);
    if (tid <= 0) return;
    final key = 'valet_$tid';
    final idx = notifications.indexWhere((n) => n.id == key);
    final existing = idx >= 0 ? notifications[idx] : null;
    final status = (data['status'] ?? 'REQUESTED').toString().toUpperCase();
    final hook = data['key_hook_no']?.toString();
    final zone = data['parking_zone']?.toString();
    final parts = <String>[
      if (hook != null && hook.isNotEmpty) 'Anahtar: $hook',
      if (zone != null && zone.isNotEmpty) 'Konum: $zone',
    ];
    final item = AppNotification(
      id: key,
      kind: 'VALET_CALL',
      title: switch (status) {
        'REQUESTED' => 'Vale Araç Çağırma Talebi',
        'PREPARING' => 'Vale Aracı Getiriyor',
        'READY' => 'Araç Çıkış Kapısında Hazır',
        _ => 'Vale Kaydı',
      },
      subtitle: parts.isEmpty ? 'Vale teslimat bekliyor' : parts.join(' • '),
      plate: data['plate_number']?.toString(),
      valetTicketId: tid,
      valetTicketCode: data['ticket_code']?.toString(),
      valetStatus: status,
      keyHookNo: hook,
      parkingZone: zone,
      phone: data['customer_phone']?.toString(),
      notifyCustomer: status == 'REQUESTED',
      isRead: !urgent && (status == 'READY'),
      createdAt: existing?.createdAt,
    );
    if (idx >= 0) {
      notifications.removeAt(idx);
    }
    notifications.insert(0, item);
    if (notifications.length > 60) {
      notifications.removeRange(60, notifications.length);
    }
  }

  void _upsertWashNotification(
    Map<String, dynamic> data, {
    required bool fromAlert,
  }) {
    final orderId = toInt(data['id']);
    if (orderId <= 0) return;
    final key = 'wash_$orderId';
    final idx = notifications.indexWhere((n) => n.id == key);
    final existing = idx >= 0 ? notifications[idx] : null;
    final sent = data['sms_sent'] == true;
    final notifyCust = data['notify_sms'] != false;
    final svcName = (data['service_name'] ?? 'Yıkama').toString();
    final amt = toDouble(data['amount_due']);
    final item = AppNotification(
      id: key,
      kind: 'WASH_READY',
      title: 'Yıkamadan Hazır',
      subtitle: '$svcName • ${money(amt)}',
      plate: data['plate_number']?.toString(),
      orderId: orderId,
      phone: data['customer_phone']?.toString().trim(),
      notifyChannel: (data['notify_channel'] ?? 'SMS').toString().toUpperCase(),
      waMeUrl: (data['wa_me_url'] ?? '').toString(),
      amountDue: amt,
      paymentStatus: (data['payment_status'] ?? '').toString(),
      notifyCustomer: notifyCust,
      messageSent: sent,
      messageStatus: data['sms_status']?.toString(),
      messageError: data['sms_error']?.toString(),
      isRead: fromAlert
          ? (sent || !notifyCust)
          : (existing?.isRead ?? (sent || !notifyCust)),
      createdAt: existing?.createdAt,
    );
    if (idx >= 0) {
      notifications[idx] = item;
      if (fromAlert) {
        notifications.removeAt(idx);
        notifications.insert(0, item);
      }
    } else {
      notifications.insert(0, item);
    }
    if (notifications.length > 60) {
      notifications.removeRange(60, notifications.length);
    }
  }

  Future<void> refreshReadyWashNotifications() async {
    try {
      final res = await api.get(
        '/api/services/orders',
        query: {'work_status': 'READY', 'limit': 40},
      );
      if (res is List && !_disposed) {
        for (final raw in res.whereType<Map>()) {
          _upsertWashNotification(Map<String, dynamic>.from(raw), fromAlert: false);
        }
        _notify();
      }
    } catch (_) {}
  }

  void toggleNotificationOpen([bool? force]) {
    _autoCollapseTimer?.cancel();
    notificationOpen = force ?? !notificationOpen;
    _notify();
  }

  void setNotificationFloating(bool floating) {
    notificationFloating = floating;
    _notify();
  }

  void moveNotificationFloat(double dx, double dy, double viewportWidth, double viewportHeight) {
    final maxR = (viewportWidth - 390).clamp(12.0, 2000.0);
    final maxT = (viewportHeight - 160).clamp(10.0, 2000.0);
    notificationRight = (notificationRight - dx).clamp(8.0, maxR);
    notificationTop = (notificationTop + dy).clamp(8.0, maxT);
    _notify();
  }

  void setAutoFloatOnWashReady(bool v) {
    autoFloatOnWashReady = v;
    _notify();
  }

  void setAutoCollapseAfterSend(bool v) {
    autoCollapseAfterSend = v;
    _notify();
  }

  void markNotificationRead(String id) {
    final idx = notifications.indexWhere((n) => n.id == id);
    if (idx >= 0 && !notifications[idx].isRead) {
      notifications[idx].isRead = true;
      _notify();
      _scheduleAutoCollapseIfClear();
    }
  }

  void markAllNotificationsRead() {
    for (final n in notifications) {
      n.isRead = true;
    }
    _notify();
    _scheduleAutoCollapseIfClear();
  }

  void dismissNotification(String id) {
    notifications.removeWhere((n) => n.id == id);
    _notify();
    _scheduleAutoCollapseIfClear();
  }

  void _scheduleAutoCollapseIfClear() {
    _autoCollapseTimer?.cancel();
    if (!autoCollapseAfterSend || !notificationOpen) return;
    if (unreadNotificationCount == 0 && pendingWashNotifyCount == 0) {
      _autoCollapseTimer = Timer(const Duration(seconds: 3), () {
        if (!_disposed &&
            notificationOpen &&
            unreadNotificationCount == 0 &&
            pendingWashNotifyCount == 0) {
          notificationOpen = false;
          _notify();
        }
      });
    }
  }

  Future<bool> sendWashOrderMessage(
    int orderId, {
    required String channel,
    String? phone,
  }) async {
    try {
      final res = await api.post('/api/services/orders/$orderId/send-sms', {
        'notify_channel': channel,
        if (phone != null && phone.trim().isNotEmpty) 'customer_phone': phone.trim(),
      });
      if (res is Map && res['order'] is Map) {
        _upsertWashNotification(
          Map<String, dynamic>.from(res['order'] as Map),
          fromAlert: false,
        );
      }
      final ok = res is Map && res['ok'] == true;
      if (ok) {
        final idx = notifications.indexWhere((n) => n.id == 'wash_$orderId');
        if (idx >= 0) notifications[idx].isRead = true;
        _emitNotice('Müşteriye bildirim gönderildi ($channel).', NoticeLevel.success);
        _scheduleAutoCollapseIfClear();
      } else {
        final err = (res is Map && res['sms'] is Map) ? '${res['sms']['error'] ?? 'Hata'}' : 'Gönderim hatası';
        _emitNotice('Bildirim gönderilemedi: $err', NoticeLevel.error);
      }
      _notify();
      return ok;
    } catch (e) {
      _emitNotice('Bildirim hatası: $e', NoticeLevel.error);
      return false;
    }
  }

  void enterKioskMode({String? mode, String? id}) {
    kioskModeActive = true;
    cashierMode = false;
    if (mode != null && (mode == 'EXIT_LANE' || mode == 'PAY_ON_FOOT')) {
      kioskModeOverride = mode;
    }
    if (id != null && id.trim().isNotEmpty) {
      kioskId = id.trim();
    }
    _notify();
  }

  void exitKioskMode() {
    kioskModeActive = false;
    lastKioskAutoDetect = null;
    _notify();
  }

  void clearKioskAutoDetect() {
    lastKioskAutoDetect = null;
  }

  Future<bool> openWashWhatsAppWeb(
    int orderId, {
    String? phone,
    String? waMeUrl,
  }) async {
    try {
      final res = await api.post('/api/services/orders/$orderId/mark-wa-sent', {
        'notify_channel': 'WHATSAPP',
        if (phone != null && phone.trim().isNotEmpty) 'customer_phone': phone.trim(),
      });
      String finalUrl = (waMeUrl ?? '').trim();
      if (res is Map) {
        _upsertWashNotification(Map<String, dynamic>.from(res), fromAlert: false);
        final serverUrl = (res['wa_me_url'] ?? '').toString().trim();
        if (serverUrl.isNotEmpty) finalUrl = serverUrl;
      }
      if (finalUrl.isNotEmpty) {
        await openExternalUrl(finalUrl);
      }
      final idx = notifications.indexWhere((n) => n.id == 'wash_$orderId');
      if (idx >= 0) notifications[idx].isRead = true;
      _emitNotice('WhatsApp Web açıldı ve gönderildi olarak işaretlendi.', NoticeLevel.success);
      _scheduleAutoCollapseIfClear();
      _notify();
      return true;
    } catch (e) {
      _emitNotice('WhatsApp Web işlemi başarısız: $e', NoticeLevel.error);
      return false;
    }
  }

  Future<void> refreshShift() async {
    try {
      final res = await api.get('/api/shifts/current');
      if (res is Map) {
        currentShift = res['active'] == true && res['shift'] is Map
            ? Map<String, dynamic>.from(res['shift'] as Map)
            : null;
        _notify();
      }
    } catch (_) {}
  }

  Future<void> _refreshHealth() async {
    try {
      final res = await api.get('/api/health');
      if (res is Map) {
        dbOk = res['db_ok'] != false;
        dbError = (res['db_error'] ?? '').toString();
        if (res['anpr'] is Map) {
          anprInfo = Map<String, dynamic>.from(res['anpr'] as Map);
        }
        if (res['edition'] is Map) {
          applyEditionStateMap(Map<String, dynamic>.from(res['edition'] as Map));
        }
        _notify();
      }
    } catch (_) {}
  }

  Future<void> _refreshCameras() async {
    try {
      final res = await api.get('/api/cameras/status');
      if (res is Map) {
        if (res['cameras'] is Map) {
          camerasStatus = Map<String, dynamic>.from(res['cameras'] as Map);
        }
        if (res['anpr'] is Map) {
          anprInfo = Map<String, dynamic>.from(res['anpr'] as Map);
        }
        if (res['edition'] is Map) {
          applyEditionStateMap(Map<String, dynamic>.from(res['edition'] as Map));
        }
        _notify();
      }
    } catch (_) {}
  }

  void _applyStats(Map<String, dynamic> data) {
    activeCount = toInt(data['active_count']);
    prepaidWaitingCount = toInt(data['prepaid_waiting_count']);
    capacity = toInt(data['capacity']);
    if (capacity <= 0) capacity = 200;
    final today = data['today'] is Map
        ? Map<String, dynamic>.from(data['today'] as Map)
        : <String, dynamic>{};
    todayCash = toDouble(today['cash']);
    todayPos = toDouble(today['pos']);
    todayTotal = toDouble(today['total']);
    todayEntries = toInt(today['entries']);
    todayExits = toInt(today['exits']);
    todayManualOpens = toInt(today['manual_opens']);
  }

  Future<void> refreshStats() async {
    try {
      final res = await api.get('/api/parking/stats');
      if (res is Map) {
        _applyStats(Map<String, dynamic>.from(res));
        _notify();
      }
    } catch (_) {}
  }

  Future<void> refreshActive() async {
    try {
      final res = await api.get('/api/parking/active');
      if (res is List) {
        activeSessions = res
            .whereType<Map>()
            .map((e) => ActiveSession.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        _notify();
      }
    } catch (_) {}
  }

  Future<void> refreshRecent() async {
    try {
      final res = await api.get('/api/parking/recent', query: {'limit': 30});
      if (res is List) {
        recentEvents = res
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _notify();
      }
    } catch (_) {}
  }

  Future<void> refreshSettings() async {
    try {
      final res = await api.get('/api/parking/settings');
      if (res is Map) {
        settings = res.map((k, v) => MapEntry('$k', '${v ?? ''}'));
        settingsLoaded = true;
        if (!mediaCenterEnabled && !_disposed && !_mediaCommandController.isClosed) {
          _mediaCommandController.add(const MediaCommand(type: 'PERMISSION_REVOKED'));
        }
        _notify();
      }
    } catch (_) {}
  }

  Future<void> refreshNetwork() async {
    try {
      final res = await api.get('/api/parking/network');
      if (res is Map) {
        networkInfo = Map<String, dynamic>.from(res);
        _notify();
      }
    } catch (_) {}
  }

  Future<void> _pollSnapshots() async {
    if (_disposed || _pollingSnapshots) return;
    _pollingSnapshots = true;
    try {
      final entryHas = camerasStatus['ENTRY']?['has_frame'] == true;
      final exitHas = camerasStatus['EXIT']?['has_frame'] == true;
      final entryRearHas = camerasStatus['ENTRY_REAR']?['has_frame'] == true;
      final exitRearHas = camerasStatus['EXIT_REAR']?['has_frame'] == true;
      final sideLeftHas = camerasStatus['SIDE_LEFT']?['has_frame'] == true;
      final sideRightHas = camerasStatus['SIDE_RIGHT']?['has_frame'] == true;
      Uint8List? eBytes;
      Uint8List? xBytes;
      Uint8List? erBytes;
      Uint8List? xrBytes;
      Uint8List? slBytes;
      Uint8List? srBytes;
      if (entryHas) eBytes = await api.getBytes('/api/cameras/ENTRY/snapshot');
      if (exitHas) xBytes = await api.getBytes('/api/cameras/EXIT/snapshot');
      if (entryRearHas) erBytes = await api.getBytes('/api/cameras/ENTRY_REAR/snapshot');
      if (exitRearHas) xrBytes = await api.getBytes('/api/cameras/EXIT_REAR/snapshot');
      if (sideLeftHas) slBytes = await api.getBytes('/api/cameras/SIDE_LEFT/snapshot');
      if (sideRightHas) srBytes = await api.getBytes('/api/cameras/SIDE_RIGHT/snapshot');
      if (!_disposed &&
          (eBytes != null ||
              xBytes != null ||
              erBytes != null ||
              xrBytes != null ||
              slBytes != null ||
              srBytes != null)) {
        if (eBytes != null) entrySnapshot = eBytes;
        if (xBytes != null) exitSnapshot = xBytes;
        if (erBytes != null) entryRearSnapshot = erBytes;
        if (xrBytes != null) exitRearSnapshot = xrBytes;
        if (slBytes != null) sideLeftSnapshot = slBytes;
        if (srBytes != null) sideRightSnapshot = srBytes;
        _notify();
      }
    } finally {
      _pollingSnapshots = false;
    }
  }

  // ---------------------------------------------------------------- actions
  void openCenterPanel(CenterPanel panel) {
    if (!isPanelAllowed(panel)) return;
    activeCenterPanel = panel;
    _notify();
  }

  void setCashierMode(bool value) {
    if (value && !featurePaidTariffs) return;
    if (cashierMode == value) return;
    cashierMode = value;
    _notify();
  }

  void toggleCenterPanel(CenterPanel panel) {
    if (!isPanelAllowed(panel)) return;
    activeCenterPanel = activeCenterPanel == panel ? CenterPanel.checkout : panel;
    _notify();
  }

  void closeCenterPanel() {
    if (activeCenterPanel != CenterPanel.checkout) {
      activeCenterPanel = CenterPanel.checkout;
      _notify();
    }
  }

  void setSearchQuery(String query) {
    searchQuery = query;
    _notify();
  }

  void clearExitCard() {
    currentExit = null;
    fuzzyCandidates = [];
    exitReadPlate = null;
    exitReadImage = null;
    exitNoMatchPlate = null;
    lastAutoExitBanner = null;
    _notify();
  }

  Future<void> selectActiveSession(ActiveSession s) async {
    activeCenterPanel = CenterPanel.checkout;
    busy = true;
    _notify();
    try {
      final res = await api.get(
        '/api/parking/sessions/${s.id}/preview',
        query: {'exit_image_path': exitReadImage},
      );
      if (res is Map) {
        currentExit = ExitPreview.fromJson(Map<String, dynamic>.from(res));
        fuzzyCandidates = [];
        exitNoMatchPlate = null;
        lastAutoExitBanner = null;
      }
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
    } finally {
      busy = false;
      _notify();
    }
  }

  void selectFuzzyCandidate(ExitPreview c) {
    currentExit = c.withExitImage(exitReadImage);
    fuzzyCandidates = [];
    exitNoMatchPlate = null;
    lastAutoExitBanner = null;
    _notify();
  }

  Future<void> lookupExitByPlate(String plate) async {
    final clean = normalizeInput(plate);
    if (clean.isEmpty) return;
    activeCenterPanel = CenterPanel.checkout;
    busy = true;
    _notify();
    try {
      final res = await api.post('/api/parking/exit/lookup', {
        'plate': clean,
        'exit_image_path': exitReadImage,
      });
      if (res is Map) {
        final match = res['match']?.toString();
        if (match == 'EXACT' && res['preview'] is Map) {
          currentExit =
              ExitPreview.fromJson(Map<String, dynamic>.from(res['preview'] as Map));
          fuzzyCandidates = [];
          exitNoMatchPlate = null;
          lastAutoExitBanner = null;
        } else if (match == 'FUZZY' && res['candidates'] is List) {
          exitReadPlate = res['plate_number'] as String? ?? clean;
          fuzzyCandidates = (res['candidates'] as List)
              .whereType<Map>()
              .map((e) => ExitPreview.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          currentExit = null;
          exitNoMatchPlate = null;
          _emitNotice('Yakın eşleşen araçlar listelendi.', NoticeLevel.warning);
        } else {
          exitNoMatchPlate = res['plate_number'] as String? ?? clean;
          currentExit = null;
          fuzzyCandidates = [];
          _emitNotice(
            'İçeride "${plateDisplay(exitNoMatchPlate)}" plakalı aktif araç bulunamadı.',
            NoticeLevel.warning,
          );
        }
      }
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<bool> checkout({
    required String method,
    String? correctedPlate,
    double? paidAmount,
    String? notes,
    bool? printReceipt,
  }) async {
    final pv = currentExit;
    if (pv == null) return false;
    busy = true;
    _notify();
    try {
      final cleanCorrected =
          correctedPlate == null ? null : normalizeInput(correctedPlate);
      final plateChanged =
          cleanCorrected != null && cleanCorrected.isNotEmpty && cleanCorrected != pv.plate;

      final body = <String, dynamic>{
        'method': method,
        if (pv.exitTimeRaw != null) 'exit_time': pv.exitTimeRaw,
        if ((pv.exitImage ?? exitReadImage) != null)
          'exit_image_path': pv.exitImage ?? exitReadImage,
        'paid_amount': ?paidAmount,
        if (plateChanged) 'plate_number': cleanCorrected,
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
        'print_receipt': printReceipt ?? printOnCheckout,
        'payment_source': 'EXIT_DESK',
      };
      await api.post('/api/parking/sessions/${pv.sessionId}/checkout', body);
      lastCheckoutSessionId = pv.sessionId;
      lastCheckoutPlate = plateChanged ? cleanCorrected : pv.plate;
      currentExit = null;
      fuzzyCandidates = [];
      exitReadPlate = null;
      exitReadImage = null;
      exitNoMatchPlate = null;
      await Future.wait([refreshActive(), refreshStats(), refreshRecent(), refreshShift()]);
      return true;
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
      return false;
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<Map<String, dynamic>?> prepaySession({
    required int sessionId,
    required String method,
    String? correctedPlate,
    double? paidAmount,
    String? notes,
    bool printReceipt = false,
  }) async {
    busy = true;
    _notify();
    try {
      final cleanCorrected =
          correctedPlate == null ? null : normalizeInput(correctedPlate);
      final body = <String, dynamic>{
        'method': method,
        'paid_amount': ?paidAmount,
        if (cleanCorrected != null && cleanCorrected.isNotEmpty)
          'plate_number': cleanCorrected,
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
        'print_receipt': printReceipt,
        'payment_source': 'DESKTOP_CASHIER',
      };
      final res = await api.post('/api/parking/sessions/$sessionId/prepay', body);
      lastCheckoutSessionId = sessionId;
      await Future.wait([refreshActive(), refreshStats(), refreshShift()]);
      if (res is Map) {
        return Map<String, dynamic>.from(res);
      }
      return {};
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
      return null;
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<bool> correctSessionPlate(int sessionId, String newPlate) async {
    final clean = normalizeInput(newPlate);
    if (clean.isEmpty) {
      _emitNotice('Geçerli bir plaka girin.', NoticeLevel.warning);
      return false;
    }
    busy = true;
    _notify();
    try {
      await api.patch('/api/parking/sessions/$sessionId', {'plate_number': clean});
      _emitNotice('Plaka güncellendi: ${plateDisplay(clean)}', NoticeLevel.success);
      if (currentExit?.sessionId == sessionId) {
        final preview = await api.get(
          '/api/parking/sessions/$sessionId/preview',
          query: {'exit_image_path': currentExit?.exitImage ?? exitReadImage},
        );
        if (preview is Map) {
          currentExit = ExitPreview.fromJson(Map<String, dynamic>.from(preview));
        }
      }
      await refreshActive();
      return true;
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
      return false;
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<void> cancelSession(int sessionId) async {
    try {
      await api.post('/api/parking/sessions/$sessionId/cancel');
      if (currentExit?.sessionId == sessionId) {
        currentExit = null;
      }
      _emitNotice('Oturum iptal edildi.', NoticeLevel.info);
      await Future.wait([refreshActive(), refreshStats()]);
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
    }
  }

  Future<bool> manualEntry(
    String plate, {
    bool isForeignPlate = false,
    String? keySlot,
    String? notes,
    int? visitGroupId,
    String? visitUnitLabel,
  }) async {
    final clean = isForeignPlate ? plate.trim().toUpperCase() : normalizeInput(plate);
    if (clean.length < 2) {
      _emitNotice('Plaka boş olamaz.', NoticeLevel.warning);
      return false;
    }
    try {
      await api.post('/api/parking/entry/manual', {
        'plate': clean,
        'is_foreign_plate': isForeignPlate,
        if (keySlot != null && keySlot.trim().isNotEmpty) 'key_slot': keySlot.trim(),
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
        'visit_group_id': ?visitGroupId,
        if (visitUnitLabel != null && visitUnitLabel.trim().isNotEmpty)
          'visit_unit_label': visitUnitLabel.trim(),
      });
      await Future.wait([refreshActive(), refreshStats(), refreshRecent()]);
      return true;
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
      return false;
    }
  }

  Future<bool> assignSubstitute({
    required int sessionId,
    required int subscriberId,
    String? validUntil,
  }) async {
    busy = true;
    _notify();
    try {
      await api.post('/api/parking/sessions/$sessionId/assign-substitute', {
        'subscriber_id': subscriberId,
        if (validUntil != null && validUntil.isNotEmpty) 'valid_until': validUntil,
      });
      _emitNotice('İkame araç abonelikle eşleştirildi.', NoticeLevel.success);
      await _refreshCurrentExitPreview();
      await refreshActive();
      return true;
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
      return false;
    } finally {
      busy = false;
      _notify();
    }
  }

  String get receiptPrinterIp => (settings['receipt_printer_ip'] ?? '').trim();

  Future<bool> printReceipt(int sessionId) async {
    try {
      final res = await api.post('/api/parking/sessions/$sessionId/print-receipt');
      if (res is Map) {
        _emitNotice(
          '80mm bilgi fişi yazıcıya gönderildi (${res['host']}:${res['port']}).',
          NoticeLevel.success,
        );
      } else {
        _emitNotice('80mm bilgi fişi yazdırıldı.', NoticeLevel.success);
      }
      playCue(SoundCue.success);
      return true;
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
      playCue(SoundCue.alert);
      return false;
    }
  }

  String receiptUrl(int sessionId) => '$serverUrl/receipt/$sessionId';
  String get cashierUrl => '$serverUrl/cashier';
  String get washUrl => '$serverUrl/wash';
  String get displayUrl => '$serverUrl/display';
  String get tariffsUrl => '$serverUrl/tariffs';
  String get portalUrl => '$serverUrl/portal';
  String get validationUrl => '$serverUrl/validation';

  String get lanBaseUrl {
    final base = '${networkInfo['base_url'] ?? ''}'.trim();
    return base.isNotEmpty ? base : serverUrl;
  }

  String get mdnsBaseUrl {
    final base = '${networkInfo['mdns_url'] ?? ''}'.trim();
    return base.isNotEmpty ? base : lanBaseUrl;
  }

  String get lanIp => '${networkInfo['lan_ip'] ?? ''}';
  List<String> get lanIps =>
      (networkInfo['lan_ips'] as List? ?? []).map((e) => '$e').where((e) => e.isNotEmpty).toList();
  String get lanCashierUrl => '$lanBaseUrl/cashier';
  String get lanWashUrl => '$lanBaseUrl/wash';
  String get lanDisplayUrl => '$lanBaseUrl/display';
  String get lanTariffsUrl => '$lanBaseUrl/tariffs';
  String get lanPortalUrl => '$lanBaseUrl/portal';
  String get lanValidationUrl => '$lanBaseUrl/validation';

  Future<bool> printLastReceipt() async {
    final targetId = currentExit?.sessionId ?? lastCheckoutSessionId;
    if (targetId == null) {
      _emitNotice('Yazdırılacak aktif veya son fiş bulunamadı.', NoticeLevel.warning);
      return false;
    }
    return printReceipt(targetId);
  }

  Future<void> openMediaWindow() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      openCenterPanel(CenterPanel.media);
      return;
    }
    try {
      await Process.start(Platform.resolvedExecutable, ['--media']);
    } catch (e) {
      _emitNotice('Medya penceresi açılamadı, iç panel açılıyor: $e', NoticeLevel.warning);
      openCenterPanel(CenterPanel.media);
    }
  }

  String? _resolveStandaloneKioskExe() {
    final candidates = <String>[
      'kiosk_app${Platform.pathSeparator}build${Platform.pathSeparator}windows${Platform.pathSeparator}x64${Platform.pathSeparator}runner${Platform.pathSeparator}Release${Platform.pathSeparator}smartpark_kiosk.exe',
    ];
    Directory dir = File(Platform.resolvedExecutable).parent;
    for (var i = 0; i < 6; i++) {
      candidates.add('${dir.path}${Platform.pathSeparator}smartpark_kiosk.exe');
      candidates.add(
        '${dir.path}${Platform.pathSeparator}kiosk_app${Platform.pathSeparator}build${Platform.pathSeparator}windows${Platform.pathSeparator}x64${Platform.pathSeparator}runner${Platform.pathSeparator}Release${Platform.pathSeparator}smartpark_kiosk.exe',
      );
      if (dir.parent.path == dir.path) break;
      dir = dir.parent;
    }
    for (final p in candidates) {
      if (File(p).existsSync()) return p;
    }
    return null;
  }

  Future<void> openKioskWindow() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      enterKioskMode();
      return;
    }
    try {
      final standalone = _resolveStandaloneKioskExe();
      if (standalone != null) {
        await Process.start(standalone, [
          '--server=$serverUrl',
          '--kiosk-mode=$effectiveKioskMode',
          '--kiosk-id=$kioskId',
        ]);
        return;
      }
      await Process.start(Platform.resolvedExecutable, [
        '--kiosk',
        '--kiosk-window',
        '--kiosk-mode=$effectiveKioskMode',
        '--kiosk-id=$kioskId',
      ]);
    } catch (e) {
      _emitNotice('Ayrı Kiosk penceresi açılamadı, aynı pencerede açılıyor: $e', NoticeLevel.warning);
      enterKioskMode();
    }
  }

  Future<void> openExternalUrl(String url) async {
    try {
      if (Platform.isWindows) {
        await Process.start('cmd', ['/c', 'start', '', url]);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', [url]);
      } else if (Platform.isMacOS) {
        await Process.start('open', [url]);
      }
    } catch (e) {
      _emitNotice('Bağlantı açılamadı ($url): $e', NoticeLevel.error);
    }
  }

  Future<void> manualOpenBarrier(
    String gate, {
    String? plate,
    String? notes,
    int? visitGroupId,
    String? visitUnitLabel,
  }) async {
    try {
      await api.post('/api/barrier/$gate/open', {
        if (plate != null && normalizeInput(plate).isNotEmpty)
          'plate_number': normalizeInput(plate),
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
        'visit_group_id': ?visitGroupId,
        if (visitUnitLabel != null && visitUnitLabel.trim().isNotEmpty)
          'visit_unit_label': visitUnitLabel.trim(),
      });
      await Future.wait([refreshRecent(), refreshStats()]);
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
    }
  }

  Future<Map<String, dynamic>> simulatePlate({
    required String gate,
    required String plate,
    bool ignoreCooldown = false,
    String cameraRole = 'FRONT',
  }) async {
    final res = await api.post('/api/test/simulate-plate', {
      'gate': gate,
      'camera_role': cameraRole,
      'plate': normalizeInput(plate),
      'ignore_cooldown': ignoreCooldown,
    });
    await Future.wait([refreshActive(), refreshStats(), refreshRecent()]);
    return res is Map<String, dynamic>
        ? res
        : (res is Map ? Map<String, dynamic>.from(res) : {});
  }

  Future<void> resetCooldown() async {
    try {
      await api.post('/api/test/reset-cooldown');
      _emitNotice('Çift tetikleme (cooldown) önbelleği sıfırlandı.', NoticeLevel.info);
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
    }
  }

  Future<void> updateSetting(String key, String value) async {
    try {
      final res = await api.put('/api/admin/settings', {
        'values': {key: value},
      });
      if (res is Map) {
        settings = res.map((k, v) => MapEntry('$k', '${v ?? ''}'));
      }
      _emitNotice('Ayar güncellendi ($key = $value).', NoticeLevel.success);
      _notify();
      await refreshActive();
    } catch (e) {
      _emitNotice('$e', NoticeLevel.error);
    }
  }

  Future<void> unlockAdmin(String pin) async {
    final res = await api.post('/api/auth/verify-pin', {'pin': pin});
    if (res is Map && res['token'] != null) {
      api.adminToken = res['token'].toString();
      adminIsMaster = res['is_master'] == true;
      _emitNotice(
        adminIsMaster ? 'Yönetici kilidi açıldı (Master PIN).' : 'Yönetici kilidi açıldı.',
        NoticeLevel.success,
      );
      _notify();
    }
  }

  Future<void> lockAdmin() async {
    try {
      await api.post('/api/auth/logout');
    } catch (_) {}
    api.adminToken = null;
    adminIsMaster = false;
    activeCenterPanel = CenterPanel.checkout;
    _emitNotice('Yönetici kilidi kapatıldı.', NoticeLevel.info);
    _notify();
  }

  Future<String> changeAdminPin({
    required String currentPin,
    required String newPin,
  }) async {
    final res = await api.post('/api/auth/change-pin', {
      'current_pin': currentPin,
      'new_pin': newPin,
    });
    if (res is Map && res['message'] != null) {
      return res['message'].toString();
    }
    return 'Yönetici PIN güncellendi.';
  }

  Future<void> selectAnalyticsPreset(
    AnalyticsDatePreset preset, {
    DateTime? customStart,
    DateTime? customEnd,
  }) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    selectedDateRangePreset = preset;
    switch (preset) {
      case AnalyticsDatePreset.today:
        analyticsStartDate = today;
        analyticsEndDate = today;
      case AnalyticsDatePreset.last7:
        analyticsStartDate = today.subtract(const Duration(days: 6));
        analyticsEndDate = today;
      case AnalyticsDatePreset.last30:
        analyticsStartDate = today.subtract(const Duration(days: 29));
        analyticsEndDate = today;
      case AnalyticsDatePreset.custom:
        analyticsStartDate = customStart ?? analyticsStartDate;
        analyticsEndDate = customEnd ?? analyticsEndDate;
    }
    _notify();
    await fetchAnalyticsSummary();
  }

  Future<void> fetchAnalyticsSummary({
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final s = startDate ?? analyticsStartDate;
    final e = endDate ?? analyticsEndDate;
    analyticsStartDate = s;
    analyticsEndDate = e;
    analyticsLoading = true;
    analyticsError = null;
    _notify();
    try {
      final res = await api.get(
        '/api/analytics/summary',
        query: {'start_date': isoDate(s), 'end_date': isoDate(e)},
      );
      if (res is Map<String, dynamic>) {
        analyticsData = res;
      } else if (res is Map) {
        analyticsData = Map<String, dynamic>.from(res);
      } else {
        analyticsError = 'Analitik verisi beklenen formatta değil.';
      }
    } catch (err) {
      analyticsError = '$err';
    } finally {
      analyticsLoading = false;
      _notify();
    }
  }

  Future<String> downloadAnalyticsCsv({
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final s = startDate ?? analyticsStartDate;
    final e = endDate ?? analyticsEndDate;
    final bytes = await api.downloadBytes(
      '/api/analytics/export-csv',
      query: {'start_date': isoDate(s), 'end_date': isoDate(e)},
    );
    final userHome = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
    final dir = (userHome != null && Directory('$userHome\\Downloads').existsSync())
        ? Directory('$userHome\\Downloads')
        : Directory.systemTemp;
    final filename = 'smartpark_analitik_${isoDate(s)}_${isoDate(e)}.csv';
    final outPath = '${dir.path}${Platform.pathSeparator}$filename';
    await File(outPath).writeAsBytes(bytes, flush: true);
    return outPath;
  }

  Future<bool> applyEdition(String edition, {Map<String, bool>? overrides}) async {
    try {
      final res = await api.post('/api/admin/edition/apply', {
        'edition': edition,
        if (overrides != null && overrides.isNotEmpty) 'overrides': overrides,
      });
      if (res is Map) {
        applyEditionStateMap(Map<String, dynamic>.from(res));
        _notify();
        return true;
      }
      return false;
    } catch (e) {
      _emitNotice('Paket profili uygulanamadı: $e', NoticeLevel.error);
      return false;
    }
  }

  Future<Map<String, dynamic>?> createValetTicket({
    required int sessionId,
    String? keyHookNo,
    String? parkingZone,
    String? customerPhone,
    String? valetStaff,
    bool sendSms = true,
  }) async {
    final res = await api.post('/api/valet/tickets', {
      'session_id': sessionId,
      if (keyHookNo != null && keyHookNo.trim().isNotEmpty) 'key_hook_no': keyHookNo.trim(),
      if (parkingZone != null && parkingZone.trim().isNotEmpty) 'parking_zone': parkingZone.trim(),
      if (customerPhone != null && customerPhone.trim().isNotEmpty) 'customer_phone': customerPhone.trim(),
      if (valetStaff != null && valetStaff.trim().isNotEmpty) 'valet_staff': valetStaff.trim(),
      'send_sms': sendSms,
    });
    if (res is Map) {
      final map = Map<String, dynamic>.from(res);
      await refreshActive();
      return map;
    }
    return null;
  }

  Future<bool> updateValetTicketStatus(int ticketId, String status) async {
    try {
      final res = await api.patch('/api/valet/tickets/$ticketId/status', {'status': status});
      if (res is Map) {
        final map = Map<String, dynamic>.from(res);
        final st = (map['status'] ?? status).toString().toUpperCase();
        if (st == 'DELIVERED') {
          notifications.removeWhere((n) => n.id == 'valet_$ticketId');
        } else {
          _upsertValetNotification(map, urgent: st == 'REQUESTED');
        }
        _notify();
        return true;
      }
      return false;
    } catch (e) {
      _emitNotice('Vale durumu güncellenemedi: $e', NoticeLevel.error);
      return false;
    }
  }

  Future<void> setServerUrl(String url) async {
    await AppConfig.saveApiBase(url);
    api.adminToken = null;
    adminIsMaster = false;
    wsConnected = false;
    _notify();
    _connectWs();
    await refreshAll();
    _emitNotice('Sunucu adresi güncellendi: ${AppConfig.apiBase}', NoticeLevel.info);
  }
}
