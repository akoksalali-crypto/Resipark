import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/backend_launcher.dart';
import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../state/parking_provider.dart';
import '../../widgets/qr_code_dialog.dart';

/// Sunucu yönetimi, canlı gömülü siyah konsol ve `.env` / bağlantı ayarları paneli.
class ServerPanel extends StatefulWidget {
  final VoidCallback onClose;
  const ServerPanel({super.key, required this.onClose});

  @override
  State<ServerPanel> createState() => _ServerPanelState();
}

class _ServerPanelState extends State<ServerPanel> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  final ScrollController _logScroll = ScrollController();

  // Konsol filtreleri
  String _logFilter = 'ALL'; // ALL | EVENTS | WARN
  bool _hideAccess = true;
  bool _autoScroll = true;
  bool _paused = false;
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchText = '';
  int _lastRenderedCount = 0;

  // Sunucu telemetri & çevrimdışı disk logu
  Map<String, dynamic>? _serverInfo;
  List<Map<String, dynamic>> _accessPolledLogs = [];
  List<String> _offlineDiskLogs = [];
  bool _loadingInfo = false;
  bool _busyLifecycle = false;
  bool _savingEnv = false;
  bool _testingConn = false;
  bool _restartRequired = false;
  String? _statusMsg;
  bool _statusErr = false;
  Timer? _pollTimer;

  // Bağlantı & .env form denetleyicileri
  final TextEditingController _serverUrlCtrl = TextEditingController();
  final TextEditingController _apiPortCtrl = TextEditingController(text: '8000');
  final TextEditingController _ocrMinConfCtrl = TextEditingController(text: '0.40');
  final TextEditingController _yoloConfCtrl = TextEditingController(text: '0.35');
  final TextEditingController _minVotesCtrl = TextEditingController(text: '2');
  final TextEditingController _procIntervalCtrl = TextEditingController(text: '0.25');
  final TextEditingController _preferredHostCtrl = TextEditingController();
  String _apiHost = '0.0.0.0';
  String _dbEngine = 'sqlite';
  String _ocrEngine = 'fast_plate_ocr';
  bool _ocrUseGpu = false;
  bool _envInitialized = false;
  bool _preferredHostInit = false;
  bool _savingNetwork = false;
  bool _applyingFirewall = false;
  String? _firewallManualCmd;
  bool _autostartSupported = Platform.isWindows;
  bool _autostartEnabled = false;
  String? _autostartScope;
  bool _savingAutostart = false;

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(() {
      if (mounted) setState(() => _searchText = _searchCtrl.text.trim().toLowerCase());
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final p = context.read<ParkingProvider>();
      _serverUrlCtrl.text = p.serverUrl;
      _refreshAll();
      _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        if (mounted && !_paused) _pollUpdate();
      });
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _tabs.dispose();
    _logScroll.dispose();
    _searchCtrl.dispose();
    _serverUrlCtrl.dispose();
    _apiPortCtrl.dispose();
    _ocrMinConfCtrl.dispose();
    _yoloConfCtrl.dispose();
    _minVotesCtrl.dispose();
    _procIntervalCtrl.dispose();
    _preferredHostCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshAll() async {
    if (!mounted) return;
    setState(() => _loadingInfo = true);
    await _pollUpdate(forceLogs: true);
    if (mounted) setState(() => _loadingInfo = false);
  }

  Future<void> _pollUpdate({bool forceLogs = false}) async {
    if (!mounted) return;
    final p = context.read<ParkingProvider>();
    if (!p.wsConnected && !p.adminUnlocked) {
      final diskLines = await BackendLauncher.readLocalLogTail(maxLines: 250);
      if (mounted) {
        setState(() {
          _serverInfo = null;
          _offlineDiskLogs = diskLines;
        });
      }
      return;
    }

    if (!p.adminUnlocked) {
      return;
    }

    try {
      final futures = <Future<dynamic>>[
        p.api.get('/api/admin/server/info'),
        if (forceLogs || !_hideAccess || p.serverLogs.isEmpty)
          p.api.get('/api/admin/server/logs', query: {
            'limit': 350,
            'hide_access': _hideAccess ? '1' : '0',
          }),
      ];
      final res = await Future.wait(futures);
      if (!mounted) return;
      final info = Map<String, dynamic>.from(res[0] as Map);
      setState(() {
        _serverInfo = info;
        _offlineDiskLogs = [];
        _applyAutostartFromInfo(info);
        _applyEnvFromInfo(info);
        if (info['network'] is Map) {
          p.networkInfo = Map<String, dynamic>.from(info['network'] as Map);
          if (!_preferredHostInit) {
            _preferredHostInit = true;
            _preferredHostCtrl.text = '${p.networkInfo['preferred_host'] ?? ''}';
          }
        }
      });
      if (res.length > 1 && res[1] is Map) {
        final rawLogs = ((res[1] as Map)['logs'] as List?) ?? [];
        final parsed = rawLogs
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        if (_hideAccess) {
          p.mergeInitialServerLogs(parsed);
        } else {
          setState(() => _accessPolledLogs = parsed);
        }
      }
    } catch (_) {
      if (!p.wsConnected && BackendLauncher.isLocalServerUrl(p.serverUrl)) {
        final diskLines = await BackendLauncher.readLocalLogTail(maxLines: 250);
        if (mounted) {
          setState(() {
            _serverInfo = null;
            _offlineDiskLogs = diskLines;
          });
        }
      }
    }
  }

  void _applyAutostartFromInfo(Map<String, dynamic> info) {
    final auto = info['autostart'];
    if (auto is! Map) return;
    _autostartSupported = auto['supported'] == true;
    _autostartEnabled = auto['enabled'] == true;
    _autostartScope = auto['scope']?.toString();
  }

  void _applyEnvFromInfo(Map<String, dynamic> info) {
    if (_envInitialized) return;
    final env = info['env'];
    if (env is! Map) return;
    _envInitialized = true;
    final host = '${env['API_HOST'] ?? '0.0.0.0'}'.trim();
    _apiHost = (host == '127.0.0.1' || host == '0.0.0.0') ? host : '0.0.0.0';
    _apiPortCtrl.text = '${env['API_PORT'] ?? '8000'}';
    final db = '${env['DB_ENGINE'] ?? 'sqlite'}'.toLowerCase();
    _dbEngine = (db == 'mysql' || db == 'sqlite') ? db : 'sqlite';
    final ocr = '${env['OCR_ENGINE'] ?? 'fast_plate_ocr'}'.toLowerCase();
    _ocrEngine = ({'fast_plate_ocr', 'easyocr', 'paddle', 'none'}.contains(ocr)) ? ocr : 'fast_plate_ocr';
    _ocrUseGpu = '${env['OCR_USE_GPU'] ?? '0'}' == '1';
    _ocrMinConfCtrl.text = '${env['OCR_MIN_CONFIDENCE'] ?? '0.40'}';
    _yoloConfCtrl.text = '${env['YOLO_CONFIDENCE'] ?? '0.35'}';
    _minVotesCtrl.text = '${env['PLATE_MIN_VOTES'] ?? '2'}';
    _procIntervalCtrl.text = '${env['PROCESS_INTERVAL'] ?? '0.25'}';
  }

  Future<void> _startLocalServer() async {
    setState(() {
      _busyLifecycle = true;
      _statusMsg = 'Yerel sunucu başlatılıyor...';
      _statusErr = false;
    });
    final res = await BackendLauncher.startLocalBackend();
    if (!mounted) return;
    setState(() {
      _busyLifecycle = false;
      _statusMsg = res.message;
      _statusErr = !res.ok;
    });
    if (res.ok) {
      final p = context.read<ParkingProvider>();
      await Future<void>.delayed(const Duration(milliseconds: 600));
      _preferredHostInit = false;
      await p.refreshAll();
      await _pollUpdate(forceLogs: true);
    }
  }

  Future<void> _restartServer() async {
    final p = context.read<ParkingProvider>();
    final isLocal = BackendLauncher.isLocalServerUrl(p.serverUrl) &&
        Platform.isWindows &&
        BackendLauncher.hasLocalBackendTarget;
    setState(() {
      _busyLifecycle = true;
      _statusMsg = 'Sunucu yeniden başlatılıyor...';
      _statusErr = false;
    });
    if (isLocal) {
      final res = await BackendLauncher.restartLocalBackend(
        gracefulApiStop: p.wsConnected
            ? () async {
                await p.api.post('/api/admin/server/shutdown');
              }
            : null,
      );
      if (!mounted) return;
      setState(() {
        _busyLifecycle = false;
        _statusMsg = res.message;
        _statusErr = !res.ok;
        if (res.ok) _restartRequired = false;
      });
      if (res.ok) {
        _envInitialized = false;
        await p.refreshAll();
        await _pollUpdate(forceLogs: true);
      }
      return;
    }

    try {
      await p.api.post('/api/admin/server/restart');
      if (!mounted) return;
      setState(() {
        _statusMsg = 'Uzak sunucuya yeniden başlatma komutu gönderildi (~3 sn)...';
        _statusErr = false;
        _restartRequired = false;
      });
      await Future<void>.delayed(const Duration(seconds: 4));
      if (!mounted) return;
      _envInitialized = false;
      await p.refreshAll();
      await _pollUpdate(forceLogs: true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusMsg = 'Yeniden başlatılamadı: $e';
          _statusErr = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busyLifecycle = false);
    }
  }

  Future<void> _confirmAndStopServer() async {
    final p = context.read<ParkingProvider>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.power_settings_new, color: AppColors.red),
            const SizedBox(width: 8),
            const Text('Sunucuyu Kapat'),
          ],
        ),
        content: const Text(
          'Yerel SmartPark LPR backend sunucusu kapatılacak.\n\n'
          'Sunucu kapatıldığında kamera plaka okuma ve bariyer otomasyonu durur. '
          'İstediğiniz zaman bu ekrandan "Başlat" düğmesiyle tekrar açabilirsiniz.\n\n'
          'Devam etmek istiyor musunuz?',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Vazgeç')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Sunucuyu Kapat'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() {
      _busyLifecycle = true;
      _statusMsg = 'Sunucu kapatılıyor...';
      _statusErr = false;
    });
    final res = await BackendLauncher.stopLocalBackend(
      gracefulApiStop: p.wsConnected
          ? () async {
              await p.api.post('/api/admin/server/shutdown');
            }
          : null,
    );
    if (!mounted) return;
    final diskLines = await BackendLauncher.readLocalLogTail(maxLines: 250);
    if (!mounted) return;
    setState(() {
      _busyLifecycle = false;
      _serverInfo = null;
      _offlineDiskLogs = diskLines;
      _statusMsg = res.message;
      _statusErr = !res.ok;
    });
  }

  Future<void> _saveEnvSettings() async {
    final p = context.read<ParkingProvider>();
    setState(() {
      _savingEnv = true;
      _statusMsg = null;
    });
    try {
      final res = await p.api.put('/api/admin/server/env', {
        'values': {
          'API_HOST': _apiHost,
          'API_PORT': _apiPortCtrl.text.trim(),
          'DB_ENGINE': _dbEngine,
          'OCR_ENGINE': _ocrEngine,
          'OCR_USE_GPU': _ocrUseGpu ? '1' : '0',
          'OCR_MIN_CONFIDENCE': _ocrMinConfCtrl.text.trim(),
          'YOLO_CONFIDENCE': _yoloConfCtrl.text.trim(),
          'PLATE_MIN_VOTES': _minVotesCtrl.text.trim(),
          'PROCESS_INTERVAL': _procIntervalCtrl.text.trim(),
        },
      });
      if (!mounted) return;
      if (res is Map && res['env'] is Map) {
        _envInitialized = false;
        _applyEnvFromInfo({'env': res['env']});
      }
      setState(() {
        _restartRequired = true;
        _statusErr = false;
        _statusMsg = '.env ayarları kaydedildi. Değişikliklerin geçerli olması için sunucuyu yeniden başlatın.';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusErr = true;
          _statusMsg = 'Ortam ayarları kaydedilemedi: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _savingEnv = false);
    }
  }

  Future<void> _testClientConnection() async {
    final url = _serverUrlCtrl.text.trim();
    setState(() {
      _testingConn = true;
      _statusMsg = null;
    });
    final ok = await BackendLauncher.isBackendHealthy(url);
    if (!mounted) return;
    setState(() {
      _testingConn = false;
      _statusErr = !ok;
      _statusMsg = ok
          ? 'Bağlantı başarılı: $url yanıt veriyor.'
          : 'Bağlantı kurulamadı: $url erişilebilir değil.';
    });
  }

  Future<void> _saveClientUrl() async {
    final raw = _serverUrlCtrl.text.trim();
    if (raw.isEmpty) return;
    await context.read<ParkingProvider>().setServerUrl(raw);
    if (!mounted) return;
    setState(() {
      _statusErr = false;
      _statusMsg = 'Sunucu adresi güncellendi: $raw';
    });
    await _pollUpdate(forceLogs: true);
  }

  Future<void> _saveNetworkPreference([String? overrideHost]) async {
    final p = context.read<ParkingProvider>();
    final hostVal = (overrideHost ?? _preferredHostCtrl.text).trim();
    if (overrideHost != null) {
      _preferredHostCtrl.text = hostVal;
    }
    setState(() {
      _savingNetwork = true;
      _statusMsg = null;
    });
    try {
      final res = await p.api.put('/api/admin/server/network', {'preferred_host': hostVal});
      if (!mounted) return;
      if (res is Map && res['network'] is Map) {
        final netMap = Map<String, dynamic>.from(res['network'] as Map);
        p.networkInfo = netMap;
        _serverInfo = {...?_serverInfo, 'network': netMap, 'lan_ip': netMap['lan_ip']};
      }
      setState(() {
        _statusErr = false;
        _statusMsg = hostVal.isEmpty
            ? 'Yayın adresi Otomatik Algılama moduna alındı (${p.lanBaseUrl}).'
            : 'Yayın adresi güncellendi: ${p.lanBaseUrl}';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusErr = true;
          _statusMsg = 'Ağ tercihi kaydedilemedi: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _savingNetwork = false);
    }
  }

  Future<void> _allowFirewallPort() async {
    final p = context.read<ParkingProvider>();
    setState(() {
      _applyingFirewall = true;
      _firewallManualCmd = null;
      _statusMsg = null;
    });
    try {
      final port = int.tryParse(_apiPortCtrl.text.trim());
      final res = await p.api.post('/api/admin/server/firewall-allow', {
        'port': ?port,
      });
      if (!mounted) return;
      if (res is Map) {
        if (res['firewall'] is Map) {
          _serverInfo = {...?_serverInfo, 'firewall': Map<String, dynamic>.from(res['firewall'] as Map)};
        }
        final ok = res['ok'] == true;
        setState(() {
          _statusErr = !ok;
          _statusMsg = '${res['message'] ?? (ok ? 'Güvenlik duvarı kuralı eklendi.' : 'Kural eklenemedi.')}';
          _firewallManualCmd = !ok ? res['command']?.toString() : null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusErr = true;
          _statusMsg = 'Güvenlik duvarı ayarlanamadı: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _applyingFirewall = false);
    }
  }

  void _copyText(String value, String label) {
    Clipboard.setData(ClipboardData(text: value));
    setState(() {
      _statusErr = false;
      _statusMsg = '$label kopyalandı: $value';
    });
  }

  Future<void> _showModuleQr(String path) async {
    await showDialog<void>(
      context: context,
      builder: (_) => QrCodeDialog(initialPath: path),
    );
  }

  Future<void> _toggleAutostart(bool value) async {
    final p = context.read<ParkingProvider>();
    setState(() {
      _savingAutostart = true;
      _statusMsg = null;
    });
    try {
      final res = await p.api.put('/api/admin/server/autostart', {'enabled': value});
      if (!mounted) return;
      if (res is Map) {
        if (res['autostart'] is Map) {
          _applyAutostartFromInfo({'autostart': res['autostart']});
        } else {
          _autostartEnabled = value;
        }
      }
      setState(() {
        _statusErr = false;
        _statusMsg = value
            ? 'Windows açılışında otomatik başlatma etkinleştirildi.'
            : 'Windows otomatik başlatma devre dışı bırakıldı.';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusErr = true;
          _statusMsg = 'Otomatik başlatma güncellenemedi: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _savingAutostart = false);
    }
  }

  List<_RenderedLogLine> _visibleLogLines(ParkingProvider p) {
    final online = p.wsConnected && _serverInfo != null;
    if (!online && _offlineDiskLogs.isNotEmpty) {
      return _offlineDiskLogs
          .where((raw) {
            if (_hideAccess && raw.contains('uvicorn.access')) return false;
            if (_logFilter == 'EVENTS' &&
                !raw.contains('Plaka:') &&
                !raw.contains('Bariyer') &&
                !raw.contains('Röle') &&
                !raw.contains('ANPR')) {
              return false;
            }
            if (_logFilter == 'WARN' &&
                !raw.contains('[WARNING]') &&
                !raw.contains('[ERROR]')) {
              return false;
            }
            if (_searchText.isNotEmpty && !raw.toLowerCase().contains(_searchText)) {
              return false;
            }
            return true;
          })
          .map((raw) {
            final level = raw.contains('[ERROR]')
                ? 'ERROR'
                : (raw.contains('[WARNING]') ? 'WARNING' : 'INFO');
            final isEvent = raw.contains('Plaka:') ||
                raw.contains('Bariyer') ||
                raw.contains('Röle');
            return _RenderedLogLine(
              ts: '',
              level: level,
              logger: '',
              message: raw,
              isEvent: isEvent,
            );
          })
          .toList();
    }

    final src = _hideAccess ? p.serverLogs : _accessPolledLogs;
    return src.where((e) {
      if (_hideAccess && e['is_access'] == true) return false;
      if (_logFilter == 'EVENTS' && e['is_event'] != true) return false;
      final lvl = (e['level'] ?? 'INFO').toString().toUpperCase();
      if (_logFilter == 'WARN' && lvl != 'WARNING' && lvl != 'ERROR' && lvl != 'CRITICAL') {
        return false;
      }
      if (_searchText.isNotEmpty) {
        final line = '${e['ts'] ?? ''} ${e['logger'] ?? ''} ${e['message'] ?? ''}'.toLowerCase();
        if (!line.contains(_searchText)) return false;
      }
      return true;
    }).map((e) {
      return _RenderedLogLine(
        ts: '${e['ts'] ?? ''}',
        level: '${e['level'] ?? 'INFO'}'.toUpperCase(),
        logger: '${e['logger'] ?? ''}',
        message: '${e['message'] ?? ''}',
        isEvent: e['is_event'] == true,
      );
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    final isLocal = BackendLauncher.isLocalServerUrl(p.serverUrl) && Platform.isWindows;
    final hasLocalTarget = isLocal && BackendLauncher.hasLocalBackendTarget;
    final online = p.wsConnected;
    final info = _serverInfo;

    final statusColor = _busyLifecycle
        ? AppColors.amber
        : (online ? AppColors.green : AppColors.red);
    final statusLabel = _busyLifecycle
        ? 'İşlem Yapılıyor...'
        : (online ? 'Çalışıyor' : 'Kapalı / Bağlı Değil');

    final lines = _visibleLogLines(p);
    if (_autoScroll && !_paused && lines.length != _lastRenderedCount) {
      _lastRenderedCount = lines.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _logScroll.hasClients) {
          _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
        }
      });
    }

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Üst Başlık & Yaşam Döngüsü Butonları
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.terminal_outlined, color: AppColors.blue, size: 20),
                        const SizedBox(width: 8),
                        const Flexible(
                          child: Text(
                            'Sunucu Yönetimi & Canlı Konsol',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5),
                          ),
                        ),
                      ],
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: statusColor),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            statusLabel,
                            style: TextStyle(
                              color: statusColor,
                              fontWeight: FontWeight.w700,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (hasLocalTarget && !online)
                      ElevatedButton.icon(
                        onPressed: _busyLifecycle ? null : _startLocalServer,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.green,
                          foregroundColor: const Color(0xFF06150E),
                        ),
                        icon: const Icon(Icons.play_arrow, size: 17),
                        label: const Text('Başlat'),
                      ),
                    if ((hasLocalTarget || online) && (online || hasLocalTarget))
                      OutlinedButton.icon(
                        onPressed: _busyLifecycle || (!online && !hasLocalTarget)
                            ? null
                            : _restartServer,
                        icon: Icon(Icons.restart_alt, size: 17, color: AppColors.amber),
                        label: const Text('Yeniden Başlat'),
                      ),
                    if (hasLocalTarget && online)
                      OutlinedButton.icon(
                        onPressed: _busyLifecycle ? null : _confirmAndStopServer,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.red,
                          side: BorderSide(color: AppColors.red),
                        ),
                        icon: const Icon(Icons.power_settings_new, size: 16),
                        label: const Text('Kapat'),
                      )
                    else if (!isLocal && online)
                      Tooltip(
                        message: 'Uzak sunucuyu tek başına kapatmak bağlantıyı keser; Yönetim PC sadece yeniden başlatabilir.',
                        child: OutlinedButton.icon(
                          onPressed: null,
                          icon: const Icon(Icons.lock_outline, size: 15),
                          label: const Text('Kapat (Yerel)'),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Yenile',
                      onPressed: _loadingInfo ? null : _refreshAll,
                      icon: const Icon(Icons.refresh, size: 18),
                    ),
                    IconButton(
                      tooltip: 'Paneli Kapat',
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ],
            ),
          ),

          if (_statusMsg != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              color: (_statusErr ? AppColors.red : AppColors.green).withValues(alpha: 0.14),
              child: Text(
                _statusMsg!,
                style: TextStyle(
                  color: _statusErr ? AppColors.red : AppColors.green,
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
            ),

          if (_restartRequired)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              color: AppColors.amber.withValues(alpha: 0.16),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 16, color: AppColors.amber),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '.env dosyasında değişiklik yapıldı. Yeni değerlerin uygulanması için sunucuyu yeniden başlatın.',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                  TextButton(
                    onPressed: _busyLifecycle ? null : _restartServer,
                    child: const Text('Şimdi Yeniden Başlat'),
                  ),
                ],
              ),
            ),

          // Özet Telemetri Kartları
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.bg,
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _InfoBadge(
                  label: 'PID / Sürüm',
                  value: info != null ? '${info['pid']} • v${info['version']}' : (online ? 'Bağlı' : 'Çevrimdışı'),
                ),
                _InfoBadge(
                  label: 'Çalışma Süresi',
                  value: info != null ? _fmtUptime(toInt(info['uptime_seconds'])) : '-',
                ),
                _InfoBadge(
                  label: 'Veritabanı',
                  value: info != null
                      ? '${'${info['db_engine'] ?? 'sqlite'}'.toUpperCase()}${info['db_size_bytes'] != null ? ' • ${_fmtSize(toInt(info['db_size_bytes']))}' : ''}'
                      : '-',
                  color: p.dbOk ? AppColors.green : AppColors.red,
                ),
                _InfoBadge(
                  label: 'Kameralar',
                  value: info != null
                      ? '${info['cameras_connected'] ?? 0} / ${info['cameras_total'] ?? 0} bağlı'
                      : '-',
                ),
                _InfoBadge(
                  label: 'ANPR',
                  value: (p.anprInfo['message'] ?? (info?['anpr']?['message']) ?? '-').toString(),
                ),
                _InfoBadge(
                  label: 'LAN Adresi',
                  value: info != null ? 'http://${info['lan_ip']}:${info['api_port']}' : p.serverUrl,
                  color: AppColors.blue,
                ),
              ],
            ),
          ),

          // Sekmeler
          TabBar(
            controller: _tabs,
            tabs: const [
              Tab(text: 'Canlı Konsol (Sunucu Hareketleri)'),
              Tab(text: 'Sunucu & Ortam Ayarları (.env)'),
            ],
          ),

          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _buildConsoleTab(p, lines, online),
                _buildSettingsTab(p, online),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConsoleTab(ParkingProvider p, List<_RenderedLogLine> lines, bool online) {
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Konsol Filtreleri & Araçlar
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _FilterPill(
                label: 'Tümü',
                selected: _logFilter == 'ALL',
                onTap: () => setState(() => _logFilter = 'ALL'),
              ),
              _FilterPill(
                label: 'Plaka & Bariyer',
                selected: _logFilter == 'EVENTS',
                onTap: () => setState(() => _logFilter = 'EVENTS'),
              ),
              _FilterPill(
                label: 'Uyarı & Hata',
                selected: _logFilter == 'WARN',
                onTap: () => setState(() => _logFilter = 'WARN'),
              ),
              FilterChip(
                selected: _hideAccess,
                label: const Text('Snapshot/HTTP gizle', style: TextStyle(fontSize: 11)),
                onSelected: (v) {
                  setState(() => _hideAccess = v);
                  _pollUpdate(forceLogs: true);
                },
              ),
              SizedBox(
                width: 170,
                height: 32,
                child: TextField(
                  controller: _searchCtrl,
                  style: const TextStyle(fontSize: 12),
                  decoration: const InputDecoration(
                    hintText: 'Loglarda ara...',
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    prefixIcon: Icon(Icons.search, size: 15),
                  ),
                ),
              ),
              _FilterPill(
                label: _autoScroll ? 'Oto-Kaydır Açık' : 'Oto-Kaydır Kapalı',
                selected: _autoScroll,
                onTap: () => setState(() => _autoScroll = !_autoScroll),
              ),
              _FilterPill(
                label: _paused ? 'Devam Et' : 'Duraklat',
                selected: _paused,
                onTap: () => setState(() => _paused = !_paused),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  final text = lines.map((e) => e.formatted).join('\n');
                  await Clipboard.setData(ClipboardData(text: text));
                  if (mounted) {
                    setState(() {
                      _statusErr = false;
                      _statusMsg = '${lines.length} log satırı panoya kopyalandı.';
                    });
                  }
                },
                icon: const Icon(Icons.copy, size: 14),
                label: const Text('Kopyala', style: TextStyle(fontSize: 11.5)),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  p.clearServerLogs();
                  setState(() {
                    _accessPolledLogs = [];
                    _offlineDiskLogs = [];
                  });
                },
                icon: const Icon(Icons.clear_all, size: 14),
                label: const Text('Temizle', style: TextStyle(fontSize: 11.5)),
              ),
              if (BackendLauncher.isLocalServerUrl(p.serverUrl) && Platform.isWindows)
                OutlinedButton.icon(
                  onPressed: BackendLauncher.openLocalLogsFolder,
                  icon: const Icon(Icons.folder_open, size: 14),
                  label: const Text('Log Klasörü', style: TextStyle(fontSize: 11.5)),
                ),
            ],
          ),
          const SizedBox(height: 8),

          // Siyah Terminal Alanı
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF0B0F14),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        online
                            ? 'CANLI AKIŞ (${lines.length} satır)'
                            : 'YEREL backend.log (Çevrimdışı • ${lines.length} satır)',
                        style: const TextStyle(
                          color: Color(0xFF64748B),
                          fontFamily: 'Consolas',
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      if (_paused)
                        const Text(
                          'DURAKLATILDI',
                          style: TextStyle(
                            color: Color(0xFFFBBF24),
                            fontFamily: 'Consolas',
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                    ],
                  ),
                  const Divider(color: Color(0xFF1E293B), height: 12),
                  Expanded(
                    child: lines.isEmpty
                        ? const Center(
                            child: Text(
                              'Henüz görüntülenecek sunucu hareketi yok.',
                              style: TextStyle(
                                color: Color(0xFF64748B),
                                fontFamily: 'Consolas',
                                fontSize: 12,
                              ),
                            ),
                          )
                        : ListView.builder(
                            controller: _logScroll,
                            itemCount: lines.length,
                            itemBuilder: (_, idx) {
                              final item = lines[idx];
                              final color = item.level == 'ERROR' || item.level == 'CRITICAL'
                                  ? const Color(0xFFF87171)
                                  : (item.level == 'WARNING'
                                      ? const Color(0xFFFBBF24)
                                      : (item.isEvent
                                          ? const Color(0xFF34D399)
                                          : const Color(0xFFCBD5E1)));
                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 1.5),
                                child: SelectableText(
                                  item.formatted,
                                  style: TextStyle(
                                    color: color,
                                    fontFamily: 'Consolas',
                                    fontSize: 11.5,
                                    height: 1.35,
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsTab(ParkingProvider p, bool online) {
    final net = (_serverInfo?['network'] is Map)
        ? Map<String, dynamic>.from(_serverInfo!['network'] as Map)
        : p.networkInfo;
    final fw = (_serverInfo?['firewall'] is Map)
        ? Map<String, dynamic>.from(_serverInfo!['firewall'] as Map)
        : const <String, dynamic>{};
    final lanIps = (net['lan_ips'] as List? ?? []).map((e) => '$e').where((e) => e.isNotEmpty).toList();
    final detectedIp = '${net['detected_lan_ip'] ?? net['lan_ip'] ?? ''}'.trim();
    final activeLanIp = '${net['lan_ip'] ?? ''}'.trim();
    final hostname = '${net['hostname'] ?? ''}'.trim();
    final apiPort = toInt(net['api_port'] ?? _serverInfo?['api_port'] ?? 8000);
    final effectivePort = apiPort > 0 ? apiPort : 8000;
    final lanBase = '${net['base_url'] ?? p.lanBaseUrl}'.trim();
    final mdnsBase = '${net['mdns_url'] ?? p.mdnsBaseUrl}'.trim();
    final lanListening = net['lan_listening'] == true || _apiHost == '0.0.0.0';
    final prefStale = net['preferred_stale'] == true;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Bu Bilgisayarın Bağlandığı Sunucu (server.json)',
            style: TextStyle(color: AppColors.blue, fontWeight: FontWeight.w800, fontSize: 13),
          ),
          const SizedBox(height: 8),
          Material(
            color: AppColors.surfaceAlt,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: AppColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: _serverUrlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Backend Sunucu Adresi',
                      hintText: 'http://127.0.0.1:8000',
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ElevatedButton.icon(
                        onPressed: _saveClientUrl,
                        icon: const Icon(Icons.save_outlined, size: 16),
                        label: const Text('Kaydet & Bağlan'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _testingConn ? null : _testClientConnection,
                        icon: const Icon(Icons.network_check, size: 16),
                        label: Text(_testingConn ? 'Test...' : 'Test Et'),
                      ),
                      ActionChip(
                        backgroundColor: AppColors.bg,
                        label: const Text('Lokal Gişe (127.0.0.1:8000)', style: TextStyle(fontSize: 11.5)),
                        onPressed: () => _serverUrlCtrl.text = 'http://127.0.0.1:8000',
                      ),
                      if (activeLanIp.isNotEmpty)
                        ActionChip(
                          backgroundColor: AppColors.bg,
                          label: Text('LAN ($activeLanIp:$effectivePort)', style: const TextStyle(fontSize: 11.5)),
                          onPressed: () => _serverUrlCtrl.text = 'http://$activeLanIp:$effectivePort',
                        ),
                      if (hostname.isNotEmpty)
                        ActionChip(
                          backgroundColor: AppColors.bg,
                          label: Text('PC Adı ($hostname:$effectivePort)', style: const TextStyle(fontSize: 11.5)),
                          onPressed: () => _serverUrlCtrl.text = 'http://$hostname:$effectivePort',
                        ),
                      OutlinedButton.icon(
                        onPressed: () => p.openExternalUrl('${p.serverUrl}/docs'),
                        icon: Icon(Icons.open_in_new, size: 15, color: AppColors.blue),
                        label: const Text('Swagger API (/docs)'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Ağ Erişimi, IP Değişikliği & Tablet Web Modülleri',
            style: TextStyle(color: AppColors.blue, fontWeight: FontWeight.w800, fontSize: 13),
          ),
          const SizedBox(height: 8),
          Material(
            color: AppColors.surfaceAlt,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: AppColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: !online
                  ? Text(
                      'Ağ kartı, güvenlik duvarı ve tablet QR linkleri sunucu çevrimiçiyken görüntülenir.',
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _InfoBadge(
                              label: 'Dinleme Modu (API_HOST)',
                              value: lanListening
                                  ? '${_serverInfo?['api_host'] ?? _apiHost}:$effectivePort (Ağa Açık)'
                                  : '127.0.0.1:$effectivePort (Yalnızca Lokal!)',
                              color: lanListening ? AppColors.green : AppColors.red,
                            ),
                            _InfoBadge(
                              label: 'Aktif Tablet / LAN IP',
                              value: lanBase,
                              color: AppColors.blue,
                            ),
                            if (fw['supported'] == true)
                              _InfoBadge(
                                label: 'Güvenlik Duvarı (TCP $effectivePort)',
                                value: fw['configured'] == true && fw['enabled'] == true
                                    ? (fw['allows_public'] == true ? 'Açık (Tüm Profiller)' : 'Açık (Yalnızca Özel Ağ)')
                                    : 'Kural Eksik / Kapalı',
                                color: fw['configured'] == true && fw['enabled'] == true
                                    ? (fw['allows_public'] == true ? AppColors.green : AppColors.amber)
                                    : AppColors.red,
                              ),
                            if (fw['supported'] == true)
                              OutlinedButton.icon(
                                onPressed: _applyingFirewall ? null : _allowFirewallPort,
                                icon: Icon(Icons.security, size: 16, color: AppColors.amber),
                                label: Text(_applyingFirewall ? 'Uygulanıyor...' : 'Güvenlik Duvarı İzni Aç'),
                              ),
                          ],
                        ),
                        if (!lanListening) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: AppColors.red.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: AppColors.red),
                            ),
                            child: Text(
                              'Uyarı: Sunucu şu an yalnızca 127.0.0.1 dinliyor; Android tabletler bağlanamaz. Aşağıdaki .env bölümünden API_HOST değerini 0.0.0.0 yapıp sunucuyu yeniden başlatın.',
                              style: TextStyle(color: AppColors.red, fontSize: 12, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                        if (prefStale) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: AppColors.amber.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: AppColors.amber),
                            ),
                            child: Text(
                              'Önceden seçili IP (${net['preferred_host']}) bu bilgisayarda artık bulunamadı. Tablet adresleri için güncel IP ($activeLanIp) kullanılıyor.',
                              style: TextStyle(color: AppColors.amber, fontSize: 12, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                        if (_firewallManualCmd != null) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: AppColors.bg,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: AppColors.amber),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: SelectableText(
                                    _firewallManualCmd!,
                                    style: const TextStyle(fontFamily: 'Consolas', fontSize: 11.5),
                                  ),
                                ),
                                TextButton.icon(
                                  onPressed: () => _copyText(_firewallManualCmd!, 'Firewall komutu'),
                                  icon: const Icon(Icons.copy, size: 15),
                                  label: const Text('Kopyala'),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _preferredHostCtrl,
                                decoration: InputDecoration(
                                  labelText: 'Tercih Edilen Yayın Adresi / IP (Boş = Otomatik)',
                                  hintText: detectedIp.isNotEmpty ? 'Örn: $detectedIp veya $hostname.local' : '192.168.1.197',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton.icon(
                              onPressed: _savingNetwork ? null : () => _saveNetworkPreference(),
                              icon: const Icon(Icons.check, size: 16),
                              label: Text(_savingNetwork ? 'Kaydediliyor...' : 'Yayın Adresini Uygula'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            ActionChip(
                              backgroundColor: AppColors.bg,
                              label: Text(
                                detectedIp.isNotEmpty ? 'Otomatik ($detectedIp)' : 'Otomatik Algıla',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              onPressed: _savingNetwork ? null : () => _saveNetworkPreference(''),
                            ),
                            for (final ip in lanIps)
                              ActionChip(
                                backgroundColor: AppColors.bg,
                                label: Text(ip, style: const TextStyle(fontSize: 11.5, fontFamily: 'Consolas')),
                                onPressed: _savingNetwork ? null : () => _saveNetworkPreference(ip),
                              ),
                            if (hostname.isNotEmpty)
                              ActionChip(
                                backgroundColor: AppColors.bg,
                                label: Text('$hostname.local', style: const TextStyle(fontSize: 11.5)),
                                onPressed: _savingNetwork ? null : () => _saveNetworkPreference('$hostname.local'),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Tablet Web Modülü Bağlantıları (IP değiştiğinde otomatik güncellenir)',
                          style: TextStyle(color: AppColors.textSecondary, fontWeight: FontWeight.w700, fontSize: 12),
                        ),
                        const SizedBox(height: 6),
                        for (final mod in [
                          ('Web Kasa (İçeride Tahsilat)', '/cashier', Icons.point_of_sale, AppColors.green),
                          ('Müşteri Ücret Ekranı', '/display', Icons.tv, AppColors.purple),
                          ('Yıkama & Ek Hizmet Tableti', '/wash', Icons.local_car_wash_outlined, AppColors.blue),
                          ('Fiyat Tarifesi Panosu', '/tariffs', Icons.payments_outlined, AppColors.amber),
                        ])
                          Container(
                            margin: const EdgeInsets.only(bottom: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              color: AppColors.bg,
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(color: AppColors.border),
                            ),
                            child: Row(
                              children: [
                                Icon(mod.$3, size: 17, color: mod.$4),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(mod.$1, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                                      SelectableText(
                                        '$lanBase${mod.$2}',
                                        style: TextStyle(
                                          color: AppColors.blue,
                                          fontFamily: 'Consolas',
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'URL Kopyala',
                                  onPressed: () => _copyText('$lanBase${mod.$2}', mod.$1),
                                  icon: const Icon(Icons.copy, size: 16),
                                ),
                                IconButton(
                                  tooltip: 'Tablet için QR Kod Göster',
                                  onPressed: () => _showModuleQr(mod.$2),
                                  icon: Icon(Icons.qr_code_2, size: 18, color: AppColors.blue),
                                ),
                                IconButton(
                                  tooltip: 'Tarayıcıda Aç',
                                  onPressed: () => p.openExternalUrl('$lanBase${mod.$2}'),
                                  icon: const Icon(Icons.open_in_new, size: 16),
                                ),
                              ],
                            ),
                          ),
                        Text(
                          'İpucu: Android tablet Chrome üzerinden açıp Menü → "Ana ekrana ekle" ile tam ekran uygulama (PWA) kurabilir; sabit duvar/bariyer tabletlerinde Fully Kiosk Browser kullanabilirsiniz. Başka PC kurulumunda adres değişirse $mdnsBase alternatifi de kullanılabilir.',
                          style: TextStyle(color: AppColors.textSecondary, fontSize: 11),
                        ),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Windows Otomatik Başlatma & Sistem Tepsisi',
            style: TextStyle(color: AppColors.blue, fontWeight: FontWeight.w800, fontSize: 13),
          ),
          const SizedBox(height: 8),
          Material(
            color: AppColors.surfaceAlt,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: AppColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: SwitchListTile(
              value: _autostartEnabled,
              onChanged: (!online || !_autostartSupported || _savingAutostart) ? null : _toggleAutostart,
              title: const Text(
                'Windows açılışında sunucuyu otomatik başlat',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              subtitle: Text(
                !online
                    ? 'Ayarlamak için önce sunucuyu başlatın.'
                    : (!_autostartSupported
                        ? 'Yalnızca Windows sunucu ortamında desteklenir.'
                        : (_autostartEnabled
                            ? 'Aktif (${_autostartScope ?? 'HKCU'}) — Windows açılışında tepsi ikonuyla başlar'
                            : 'Pasif — Sunucu yalnızca uygulama açıldığında veya manuel başlatılır')),
                style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Backend Ortam Ayarları (.env — Yeniden Başlatma Gerektirir)',
            style: TextStyle(color: AppColors.blue, fontWeight: FontWeight.w800, fontSize: 13),
          ),
          const SizedBox(height: 8),
          Material(
            color: AppColors.surfaceAlt,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: AppColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: !online
                  ? Text(
                      'Backend şu anda kapalı. .env ayarlarını düzenlemek için önce yukarıdan "Başlat" düğmesiyle sunucuyu açın.',
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: InputDecorator(
                                decoration: const InputDecoration(labelText: 'Ağ Dinleme Adresi (API_HOST)'),
                                child: DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    isDense: true,
                                    isExpanded: true,
                                    value: _apiHost,
                                    items: const [
                                      DropdownMenuItem(value: '0.0.0.0', child: Text('0.0.0.0 (Yerel Ağa Açık - LAN)')),
                                      DropdownMenuItem(value: '127.0.0.1', child: Text('127.0.0.1 (Yalnızca Bu Bilgisayar)')),
                                    ],
                                    onChanged: (v) {
                                      if (v != null) setState(() => _apiHost = v);
                                    },
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 120,
                              child: TextField(
                                controller: _apiPortCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: 'Port (API_PORT)'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: InputDecorator(
                                decoration: const InputDecoration(labelText: 'Veritabanı Motoru (DB_ENGINE)'),
                                child: DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    isDense: true,
                                    isExpanded: true,
                                    value: _dbEngine,
                                    items: const [
                                      DropdownMenuItem(value: 'sqlite', child: Text('sqlite (Yerleşik WAL)')),
                                      DropdownMenuItem(value: 'mysql', child: Text('mysql (Harici MySQL)')),
                                    ],
                                    onChanged: (v) {
                                      if (v != null) setState(() => _dbEngine = v);
                                    },
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: InputDecorator(
                                decoration: const InputDecoration(labelText: 'OCR Motoru (OCR_ENGINE)'),
                                child: DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    isDense: true,
                                    isExpanded: true,
                                    value: _ocrEngine,
                                    items: const [
                                      DropdownMenuItem(
                                          value: 'fast_plate_ocr',
                                          child: Text('FastPlateOCR (Önerilen - Çok Hızlı)')),
                                      DropdownMenuItem(value: 'easyocr', child: Text('EasyOCR (Yedek)')),
                                      DropdownMenuItem(value: 'paddle', child: Text('PaddleOCR')),
                                      DropdownMenuItem(value: 'none', child: Text('Kapalı (Sadece Manuel)')),
                                    ],
                                    onChanged: (v) {
                                      if (v != null) setState(() => _ocrEngine = v);
                                    },
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: _ocrUseGpu,
                          title: const Text('GPU Hızlandırma (CUDA / OCR_USE_GPU)', style: TextStyle(fontSize: 12.5)),
                          onChanged: (v) => setState(() => _ocrUseGpu = v),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _ocrMinConfCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(labelText: 'OCR Min Güven (0.10-0.95)'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _yoloConfCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(labelText: 'YOLO Eşiği (0.05-0.95)'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _minVotesCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: 'Oylama Kare (1-5)'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _procIntervalCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(labelText: 'İşlem Aralığı (sn)'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            if (_serverInfo?['env_file'] != null)
                              Expanded(
                                child: Text(
                                  'Dosya: ${_serverInfo!['env_file']}',
                                  style: TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              )
                            else
                              const Spacer(),
                            ElevatedButton.icon(
                              onPressed: _savingEnv ? null : _saveEnvSettings,
                              icon: const Icon(Icons.save_outlined, size: 17),
                              label: Text(_savingEnv ? 'Kaydediliyor...' : '.env Ayarlarını Kaydet'),
                            ),
                          ],
                        ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  static String _fmtUptime(int seconds) {
    if (seconds < 60) return '$seconds sn';
    final mins = seconds ~/ 60;
    final remS = seconds % 60;
    if (mins < 60) return '$mins dk $remS sn';
    final hrs = mins ~/ 60;
    final remM = mins % 60;
    return '$hrs sa $remM dk';
  }

  static String _fmtSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

class _RenderedLogLine {
  final String ts;
  final String level;
  final String logger;
  final String message;
  final bool isEvent;

  const _RenderedLogLine({
    required this.ts,
    required this.level,
    required this.logger,
    required this.message,
    required this.isEvent,
  });

  String get formatted {
    if (ts.isEmpty) return message;
    final shortLogger = logger.isEmpty ? '' : '$logger: ';
    return '$ts [$level] $shortLogger$message';
  }
}

class _InfoBadge extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;

  const _InfoBadge({required this.label, required this.value, this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(color: AppColors.textSecondary, fontSize: 10),
          ),
          Text(
            value,
            style: TextStyle(
              color: color ?? AppColors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 11.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _FilterPill({required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = selected ? AppColors.blue : AppColors.textSecondary;
    return Material(
      color: selected ? AppColors.blue.withValues(alpha: 0.16) : AppColors.surfaceAlt,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(7),
        side: BorderSide(color: selected ? AppColors.blue : AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          child: Text(
            label,
            style: TextStyle(
              color: c,
              fontWeight: FontWeight.w700,
              fontSize: 11.5,
            ),
          ),
        ),
      ),
    );
  }
}
