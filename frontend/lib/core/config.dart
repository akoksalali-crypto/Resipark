import 'dart:convert';
import 'dart:io';

/// Uygulama yapılandırması ve çalışma zamanı sunucu adresi (`server.json`).
///
/// Resipark sunucusu varsayılan olarak `http://127.0.0.1:8001` kullanır.
class AppConfig {
  static const String _defaultApiBase =
      String.fromEnvironment('API_BASE', defaultValue: 'http://127.0.0.1:8001');

  static String apiBase = _defaultApiBase;
  static String themeId = 'warm_residence';
  static bool autoDayNight = false;
  static int dayStartHour = 7;
  static int nightStartHour = 19;
  static bool soundEnabled = true;
  static bool dualCameraSideBySide = false;
  static const List<String> defaultPanelOrder = ['cameras', 'checkout', 'active'];
  static List<String> panelOrder = List<String>.from(defaultPanelOrder);
  static const List<String> allPanelModules = [
    'entry_camera',
    'exit_camera',
    'checkout',
    'active_vehicles',
    'recent_events',
  ];
  static Map<String, List<String>> defaultColumnWidgets() => {
        'left': ['entry_camera', 'exit_camera'],
        'center': ['checkout'],
        'right': ['active_vehicles', 'recent_events'],
      };
  static Map<String, List<String>> columnWidgets = defaultColumnWidgets();
  static String panelLayoutPreset = 'balanced';
  static bool printOnCheckout = false;
  static String lastMediaUrl = 'https://www.youtube.com';

  static File _configFile() {
    final exeDir = File(Platform.resolvedExecutable).parent;
    if (exeDir.path.contains('flutter_tester') ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return File('server.json');
    }

    final exeCfg = File('${exeDir.path}${Platform.pathSeparator}server.json');
    final lowerPath = exeDir.path.toLowerCase();
    final inProgramFiles = lowerPath.contains('program files');

    if (inProgramFiles) {
      return _sharedDataConfigFile() ?? exeCfg;
    }

    if (exeCfg.existsSync()) return exeCfg;
    try {
      if (exeDir.existsSync() && _isDirWritable(exeDir)) {
        return exeCfg;
      }
    } catch (_) {}
    return _sharedDataConfigFile() ?? File('server.json');
  }

  static File? _sharedDataConfigFile() {
    final programData = Platform.environment['PROGRAMDATA'] ?? r'C:\ProgramData';
    final pdDir = Directory('$programData${Platform.pathSeparator}Resipark');
    final pdCfg = File('${pdDir.path}${Platform.pathSeparator}server.json');
    if (pdCfg.existsSync() || _ensureWritableDir(pdDir)) {
      return pdCfg;
    }

    final localAppData = Platform.environment['LOCALAPPDATA'];
    if (localAppData != null && localAppData.isNotEmpty) {
      final laDir = Directory('$localAppData${Platform.pathSeparator}Resipark');
      if (_ensureWritableDir(laDir)) {
        return File('${laDir.path}${Platform.pathSeparator}server.json');
      }
    }
    return null;
  }

  static bool _ensureWritableDir(Directory dir) {
    try {
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      return _isDirWritable(dir);
    } catch (_) {
      return false;
    }
  }

  static bool _isDirWritable(Directory dir) {
    try {
      final probe = File(
        '${dir.path}${Platform.pathSeparator}.write_test_${DateTime.now().microsecondsSinceEpoch}',
      );
      probe.writeAsStringSync('ok');
      probe.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }

  static String normalizeUrl(String raw) {
    var u = raw.trim();
    if (u.isEmpty) return _defaultApiBase;
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'http://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  static Future<void> load() async {
    try {
      final f = _configFile();
      if (await f.exists()) {
        final jsonMap = jsonDecode(await f.readAsString());
        if (jsonMap is Map) {
          if (jsonMap['api_base'] != null) {
            apiBase = normalizeUrl(jsonMap['api_base'].toString());
          }
          if (jsonMap['theme_id'] != null) {
            themeId = jsonMap['theme_id'].toString();
          }
          if (jsonMap['auto_day_night'] is bool) {
            autoDayNight = jsonMap['auto_day_night'] as bool;
          }
          if (jsonMap['day_start_hour'] is num) {
            dayStartHour = (jsonMap['day_start_hour'] as num).toInt().clamp(0, 23);
          }
          if (jsonMap['night_start_hour'] is num) {
            nightStartHour = (jsonMap['night_start_hour'] as num).toInt().clamp(0, 23);
          }
          if (jsonMap['sound_enabled'] is bool) {
            soundEnabled = jsonMap['sound_enabled'] as bool;
          }
          if (jsonMap['dual_camera_side_by_side'] is bool) {
            dualCameraSideBySide = jsonMap['dual_camera_side_by_side'] as bool;
          }
          if (jsonMap['panel_order'] is List) {
            final parsed = (jsonMap['panel_order'] as List)
                .map((e) => e.toString())
                .where((e) => defaultPanelOrder.contains(e))
                .toList();
            if (parsed.length == defaultPanelOrder.length &&
                parsed.toSet().length == defaultPanelOrder.length) {
              panelOrder = parsed;
            }
          }
          if (jsonMap['panel_layout_preset'] != null) {
            final p = jsonMap['panel_layout_preset'].toString();
            if ({'balanced', 'camera_focus', 'list_focus'}.contains(p)) {
              panelLayoutPreset = p;
            }
          }
          if (jsonMap['print_on_checkout'] is bool) {
            printOnCheckout = jsonMap['print_on_checkout'] as bool;
          }
          if (jsonMap['last_media_url'] != null &&
              jsonMap['last_media_url'].toString().trim().isNotEmpty) {
            lastMediaUrl = jsonMap['last_media_url'].toString().trim();
          }
          if (jsonMap['column_widgets'] is Map) {
            final raw = jsonMap['column_widgets'] as Map;
            final candidate = <String, List<String>>{};
            final seen = <String>{};
            for (final col in const ['left', 'center', 'right']) {
              final rawList = raw[col];
              final clean = <String>[];
              if (rawList is List) {
                for (final item in rawList) {
                  final id = item.toString();
                  if (allPanelModules.contains(id) && seen.add(id)) {
                    clean.add(id);
                  }
                }
              }
              candidate[col] = clean;
            }
            if (seen.length == allPanelModules.length) {
              columnWidgets = candidate;
            }
          }
        }
      }
    } catch (_) {}
  }

  static Future<void> _writeConfig() async {
    try {
      final f = _configFile();
      await f.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'api_base': apiBase,
          'theme_id': themeId,
          'auto_day_night': autoDayNight,
          'day_start_hour': dayStartHour,
          'night_start_hour': nightStartHour,
          'sound_enabled': soundEnabled,
          'dual_camera_side_by_side': dualCameraSideBySide,
          'panel_order': panelOrder,
          'column_widgets': columnWidgets,
          'panel_layout_preset': panelLayoutPreset,
          'print_on_checkout': printOnCheckout,
          'last_media_url': lastMediaUrl,
        }),
      );
    } catch (_) {}
  }

  static Future<void> saveApiBase(String rawUrl) async {
    apiBase = normalizeUrl(rawUrl);
    await _writeConfig();
  }

  static Future<void> saveSoundEnabled(bool enabled) async {
    soundEnabled = enabled;
    await _writeConfig();
  }

  static Future<void> saveDualCameraSideBySide(bool value) async {
    dualCameraSideBySide = value;
    await _writeConfig();
  }

  static Future<void> savePanelLayout({
    List<String>? order,
    String? preset,
  }) async {
    if (order != null &&
        order.length == defaultPanelOrder.length &&
        order.toSet().containsAll(defaultPanelOrder)) {
      panelOrder = List<String>.from(order);
    }
    if (preset != null && {'balanced', 'camera_focus', 'list_focus'}.contains(preset)) {
      panelLayoutPreset = preset;
    }
    await _writeConfig();
  }

  static Future<void> saveColumnWidgets(Map<String, List<String>> next) async {
    columnWidgets = {
      for (final col in const ['left', 'center', 'right'])
        col: List<String>.from(next[col] ?? const []),
    };
    await _writeConfig();
  }

  static Future<void> savePrintOnCheckout(bool value) async {
    printOnCheckout = value;
    await _writeConfig();
  }

  static Future<void> saveLastMediaUrl(String url) async {
    final u = url.trim();
    if (u.isEmpty || u == lastMediaUrl) return;
    lastMediaUrl = u;
    await _writeConfig();
  }

  static String webViewUserDataDir() {
    final la = Platform.environment['LOCALAPPDATA'];
    final base = (la != null && la.isNotEmpty) ? la : Directory.systemTemp.path;
    final dir = Directory(
      '$base${Platform.pathSeparator}SmartParkLPR${Platform.pathSeparator}WebView2',
    );
    try {
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      return dir.path;
    } catch (_) {
      return Directory.systemTemp.path;
    }
  }

  static Future<void> saveTheme({
    required String newThemeId,
    required bool newAutoDayNight,
    int? newDayStartHour,
    int? newNightStartHour,
  }) async {
    themeId = newThemeId;
    autoDayNight = newAutoDayNight;
    if (newDayStartHour != null) dayStartHour = newDayStartHour.clamp(0, 23);
    if (newNightStartHour != null) nightStartHour = newNightStartHour.clamp(0, 23);
    await _writeConfig();
  }

  static String get wsUrl {
    final uri = Uri.parse(apiBase);
    final scheme = uri.scheme == 'https' ? 'wss' : 'ws';
    return uri.replace(scheme: scheme, path: '/ws').toString();
  }

  static String imageUrl(String? relativePath) {
    if (relativePath == null || relativePath.isEmpty) return '';
    return '$apiBase/captures/$relativePath';
  }
}
