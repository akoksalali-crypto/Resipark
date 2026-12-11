import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme.dart';
import '../../state/parking_provider.dart';

/// Tek ekranlı akıllı NVR & IP Kamera kurulum sihirbazı (6 kanal destekli).
class CameraWizardDialog extends StatefulWidget {
  final String initialEntryUrl;
  final String initialEntryRearUrl;
  final String initialExitUrl;
  final String initialExitRearUrl;
  final String initialSideLeftUrl;
  final String initialSideRightUrl;
  final void Function(Map<String, String> urls) onApply;
  final VoidCallback onCancel;

  const CameraWizardDialog({
    super.key,
    required this.initialEntryUrl,
    this.initialEntryRearUrl = '',
    required this.initialExitUrl,
    this.initialExitRearUrl = '',
    this.initialSideLeftUrl = '',
    this.initialSideRightUrl = '',
    required this.onApply,
    required this.onCancel,
  });

  @override
  State<CameraWizardDialog> createState() => _CameraWizardDialogState();
}

class _CameraWizardDialogState extends State<CameraWizardDialog> {
  final _hostCtrl = TextEditingController();
  final _userCtrl = TextEditingController(text: 'admin');
  final _passCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '554');
  final _startChCtrl = TextEditingController(text: '1');
  final _endChCtrl = TextEditingController(text: '8');
  final _rawRtspCtrl = TextEditingController();
  final _subnetCtrl = TextEditingController();

  String _brand = 'auto';
  String _stream = 'main';
  bool _obscurePass = true;
  bool _showAdvanced = false;
  bool _showEmptyChannels = false;
  bool _connecting = false;
  bool _discovering = false;
  bool _authError = false;
  String? _errorText;
  String? _infoText;

  List<Map<String, dynamic>> _brands = const [
    {'id': 'hikvision', 'label': 'Hikvision / HiLook'},
    {'id': 'dahua', 'label': 'Dahua'},
    {'id': 'uniview', 'label': 'Uniview (UNV)'},
    {'id': 'xmeye', 'label': 'XMeye / NetSurveillance'},
    {'id': 'tiandy', 'label': 'Tiandy'},
    {'id': 'generic', 'label': 'Genel ONVIF / RTSP'},
  ];

  List<Map<String, dynamic>> _devices = [];
  List<Map<String, dynamic>> _channels = [];

  String _entryUrl = '';
  String _entryRearUrl = '';
  String _exitUrl = '';
  String _exitRearUrl = '';
  String _sideLeftUrl = '';
  String _sideRightUrl = '';

  @override
  void initState() {
    super.initState();
    _entryUrl = widget.initialEntryUrl;
    _entryRearUrl = widget.initialEntryRearUrl;
    _exitUrl = widget.initialExitUrl;
    _exitRearUrl = widget.initialExitRearUrl;
    _sideLeftUrl = widget.initialSideLeftUrl;
    _sideRightUrl = widget.initialSideRightUrl;
    _prefillHostFromInitial();
    _loadPresets();
  }

  void _prefillHostFromInitial() {
    for (final candidate in [
      widget.initialEntryUrl,
      widget.initialExitUrl,
      widget.initialEntryRearUrl,
      widget.initialExitRearUrl,
    ]) {
      final raw = candidate.trim();
      if (raw.toLowerCase().startsWith('rtsp://')) {
        try {
          final uri = Uri.parse(raw);
          if (uri.host.isNotEmpty) {
            _hostCtrl.text = uri.host;
            if (uri.port > 0) _portCtrl.text = '${uri.port}';
            if (uri.userInfo.isNotEmpty) {
              final parts = uri.userInfo.split(':');
              if (parts.isNotEmpty && parts[0].isNotEmpty) {
                _userCtrl.text = Uri.decodeComponent(parts[0]);
              }
            }
            break;
          }
        } catch (_) {}
      }
    }
  }

  @override
  void dispose() {
    for (final c in [
      _hostCtrl,
      _userCtrl,
      _passCtrl,
      _portCtrl,
      _startChCtrl,
      _endChCtrl,
      _rawRtspCtrl,
      _subnetCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadPresets() async {
    try {
      final res = await context
          .read<ParkingProvider>()
          .api
          .get('/api/admin/cameras/presets');
      if (!mounted || res is! Map) return;
      setState(() {
        if (res['brands'] is List && (res['brands'] as List).isNotEmpty) {
          _brands = (res['brands'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        if (res['local_subnet'] != null &&
            '${res['local_subnet']}'.isNotEmpty) {
          _subnetCtrl.text = '${res['local_subnet']}';
        }
      });
    } catch (_) {}
  }

  Future<void> _discoverNetwork() async {
    setState(() {
      _discovering = true;
      _errorText = null;
    });
    try {
      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/cameras/discover',
        {
          'mode': 'ALL',
          if (_subnetCtrl.text.trim().isNotEmpty)
            'subnet': _subnetCtrl.text.trim(),
        },
      );
      if (!mounted) return;
      final list = (res is Map && res['devices'] is List)
          ? (res['devices'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : <Map<String, dynamic>>[];
      setState(() {
        _devices = list;
        if (list.isEmpty) {
          _infoText =
              'Ağda otomatik ONVIF/RTSP cihazı bulunamadı. IP adresini elle girebilirsiniz.';
        } else {
          _infoText =
              '${list.length} ağ cihazı bulundu. Bir cihaza tıklayıp "Kameraları Bul" butonuna basın.';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorText = 'Ağ taraması başarısız: $e');
    } finally {
      if (mounted) setState(() => _discovering = false);
    }
  }

  Future<void> _smartConnect() async {
    final raw = _rawRtspCtrl.text.trim();
    final host = _hostCtrl.text.trim();
    if (raw.isEmpty && host.isEmpty) {
      setState(() {
        _errorText = 'IP adresi veya gelişmiş alanda ham RTSP URL girin.';
        _authError = false;
      });
      return;
    }

    setState(() {
      _connecting = true;
      _errorText = null;
      _infoText = null;
      _authError = false;
    });

    try {
      final port = int.tryParse(_portCtrl.text.trim()) ?? 554;
      final startCh = int.tryParse(_startChCtrl.text.trim()) ?? 1;
      final endCh = int.tryParse(_endChCtrl.text.trim()) ?? 8;

      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/cameras/smart-connect',
        {
          'host': host,
          'port': port.clamp(1, 65535),
          'username': _userCtrl.text.trim(),
          'password': _passCtrl.text,
          'stream': _stream,
          'brand': _brand,
          'start_channel': startCh.clamp(1, 64),
          'end_channel': endCh.clamp(startCh.clamp(1, 64), 64),
          'raw_rtsp_url': raw,
        },
      );
      if (!mounted) return;
      if (res is! Map) {
        setState(() => _errorText = 'Beklenmeyen sunucu yanıtı.');
        return;
      }

      final channels = (res['channels'] is List)
          ? (res['channels'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : <Map<String, dynamic>>[];

      final isAuthErr = res['auth_error'] == true;
      final activeCount = (res['active_count'] as num?)?.toInt() ??
          channels.where((c) => c['ok'] == true).length;
      final total = (res['total_probed'] as num?)?.toInt() ?? channels.length;
      final brandLabel = '${res['brand_label'] ?? res['brand'] ?? ''}';
      final mode = '${res['mode'] ?? ''}';

      setState(() {
        _channels = channels;
        _authError = isAuthErr;
        if (res['ok'] == true) {
          _infoText =
              '$brandLabel ($mode) — $activeCount/$total canlı akış bulundu. Kanalları kapılara atayın.';
          _errorText = null;
        } else {
          _errorText = '${res['error'] ?? 'Canlı akış bulunamadı.'}';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = 'Bağlantı hatası: $e';
        _authError = false;
      });
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  void _assignUrl(String slot, String url) {
    setState(() {
      switch (slot) {
        case 'entry':
          _entryUrl = _entryUrl == url ? '' : url;
          break;
        case 'entry_rear':
          _entryRearUrl = _entryRearUrl == url ? '' : url;
          break;
        case 'exit':
          _exitUrl = _exitUrl == url ? '' : url;
          break;
        case 'exit_rear':
          _exitRearUrl = _exitRearUrl == url ? '' : url;
          break;
        case 'side_left':
          _sideLeftUrl = _sideLeftUrl == url ? '' : url;
          break;
        case 'side_right':
          _sideRightUrl = _sideRightUrl == url ? '' : url;
          break;
      }
    });
  }

  void _emitApply({required bool saveImmediately}) {
    widget.onApply({
      'entry': _entryUrl,
      'entry_rear': _entryRearUrl,
      'exit': _exitUrl,
      'exit_rear': _exitRearUrl,
      'side_left': _sideLeftUrl,
      'side_right': _sideRightUrl,
      'save_immediately': saveImmediately ? '1' : '0',
    });
  }

  @override
  Widget build(BuildContext context) {
    final visibleChannels = _showEmptyChannels
        ? _channels
        : _channels.where((c) => c['ok'] == true).toList();
    final emptyCount = _channels.where((c) => c['ok'] != true).length;

    return Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
        // Üst başlık
        Row(
          children: [
            Icon(Icons.auto_fix_high_rounded,
                color: AppColors.blue, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Akıllı Kamera & NVR Kurulum Sihirbazı',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                  Text(
                    'IP, kullanıcı adı ve şifreyi girin; cihaz markası ve canlı kanallar otomatik algılansın.',
                    style:
                        TextStyle(fontSize: 12, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
            TextButton.icon(
              onPressed: widget.onCancel,
              icon: const Icon(Icons.arrow_back_rounded, size: 16),
              label: const Text('Ayarlara Dön'),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Ana bağlantı formu
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.surfaceAlt.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 200,
                    child: TextField(
                      controller: _hostCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Kamera / NVR IP Adresi',
                        hintText: '192.168.1.64',
                        isDense: true,
                        prefixIcon: Icon(Icons.lan_outlined, size: 18),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 140,
                    child: TextField(
                      controller: _userCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Kullanıcı Adı',
                        isDense: true,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 170,
                    child: TextField(
                      controller: _passCtrl,
                      obscureText: _obscurePass,
                      decoration: InputDecoration(
                        labelText: 'Şifre',
                        isDense: true,
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscurePass
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            size: 18,
                          ),
                          onPressed: () =>
                              setState(() => _obscurePass = !_obscurePass),
                        ),
                      ),
                    ),
                  ),
                  ElevatedButton.icon(
                    onPressed: _connecting ? null : _smartConnect,
                    icon: _connecting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.search_rounded, size: 18),
                    label: Text(
                        _connecting ? 'Taranıyor...' : 'Kameraları Bul'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _discovering ? null : _discoverNetwork,
                    icon: _discovering
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.radar_rounded, size: 18),
                    label: Text(_discovering ? 'Ağ Taranıyor...' : 'Ağı Tara'),
                  ),
                  TextButton.icon(
                    onPressed: () =>
                        setState(() => _showAdvanced = !_showAdvanced),
                    icon: Icon(
                      _showAdvanced
                          ? Icons.expand_less_rounded
                          : Icons.tune_rounded,
                      size: 16,
                    ),
                    label: Text(_showAdvanced
                        ? 'Gelişmişi Gizle'
                        : 'Gelişmiş Seçenekler'),
                  ),
                ],
              ),

              // Bulunan cihaz çipleri
              if (_devices.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  'Ağda Bulunan Cihazlar (Seçmek için tıklayın):',
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textSecondary),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: _devices.map((d) {
                    final ip = '${d['ip'] ?? ''}';
                    final label = '${d['brand_label'] ?? d['device_type'] ?? ''}';
                    final selected = _hostCtrl.text.trim() == ip;
                    return ActionChip(
                      avatar: Icon(
                        d['device_type'] == 'NVR'
                            ? Icons.dns_outlined
                            : Icons.videocam_outlined,
                        size: 15,
                        color: selected
                            ? AppColors.blue
                            : AppColors.textSecondary,
                      ),
                      label: Text('$ip • $label',
                          style: const TextStyle(fontSize: 11.5)),
                      backgroundColor: selected
                          ? AppColors.blue.withValues(alpha: 0.14)
                          : null,
                      onPressed: () {
                        setState(() {
                          _hostCtrl.text = ip;
                        });
                      },
                    );
                  }).toList(),
                ),
              ],

              // Açılır gelişmiş seçenekler
              if (_showAdvanced) ...[
                const SizedBox(height: 12),
                const Divider(height: 1),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: 245,
                      child: DropdownButtonFormField<String>(
                        initialValue: _brand,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Marka / Protokol',
                          isDense: true,
                        ),
                        items: [
                          const DropdownMenuItem(
                            value: 'auto',
                            child: Text(
                              'Otomatik Algıla (Önerilen)',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          ..._brands.map(
                            (b) => DropdownMenuItem(
                              value: '${b['id']}',
                              child: Text(
                                '${b['label']}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                        onChanged: (v) =>
                            setState(() => _brand = v ?? 'auto'),
                      ),
                    ),
                    SizedBox(
                      width: 90,
                      child: TextField(
                        controller: _portCtrl,
                        decoration: const InputDecoration(
                          labelText: 'RTSP Port',
                          isDense: true,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 170,
                      child: DropdownButtonFormField<String>(
                        initialValue: _stream,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Akış Kalitesi',
                          isDense: true,
                        ),
                        items: const [
                          DropdownMenuItem(
                              value: 'main',
                              child: Text('Ana Akış (HD)',
                                  overflow: TextOverflow.ellipsis)),
                          DropdownMenuItem(
                              value: 'sub',
                              child: Text('Alt Akış (Hızlı)',
                                  overflow: TextOverflow.ellipsis)),
                        ],
                        onChanged: (v) =>
                            setState(() => _stream = v ?? 'main'),
                      ),
                    ),
                    SizedBox(
                      width: 90,
                      child: TextField(
                        controller: _startChCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Baş. Kanal',
                          isDense: true,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 90,
                      child: TextField(
                        controller: _endChCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Bitiş Kanal',
                          isDense: true,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 160,
                      child: TextField(
                        controller: _subnetCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Ağ Alt Ağı (/24)',
                          isDense: true,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 360,
                      child: TextField(
                        controller: _rawRtspCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Özel Ham RTSP URL (İsteğe bağlı)',
                          hintText: 'rtsp://admin:sifre@192.168.1.64:554/stream1',
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),

        // Teşhis / 401 uyarısı
        if (_errorText != null || _infoText != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: (_errorText != null
                      ? (_authError ? AppColors.red : AppColors.amber)
                      : AppColors.green)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: (_errorText != null
                        ? (_authError ? AppColors.red : AppColors.amber)
                        : AppColors.green)
                    .withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _authError
                      ? Icons.lock_outline_rounded
                      : (_errorText != null
                          ? Icons.warning_amber_rounded
                          : Icons.check_circle_outline_rounded),
                  size: 18,
                  color: _errorText != null
                      ? (_authError ? AppColors.red : AppColors.amber)
                      : AppColors.green,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _errorText ?? _infoText ?? '',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: _errorText != null
                          ? (_authError ? AppColors.red : AppColors.amber)
                          : AppColors.green,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        // Kanal listesi başlığı + boş kanal anahtarı
        if (_channels.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Text(
                'Bulunan Kanallar (${visibleChannels.length} gösteriliyor)',
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              if (emptyCount > 0)
                Row(
                  children: [
                    Text(
                      'Boş kanalları göster ($emptyCount)',
                      style: TextStyle(
                          fontSize: 12, color: AppColors.textSecondary),
                    ),
                    Switch(
                      value: _showEmptyChannels,
                      onChanged: (v) =>
                          setState(() => _showEmptyChannels = v),
                    ),
                  ],
                ),
            ],
          ),
        ],

        const SizedBox(height: 6),

        // Kanal ızgarası
        Expanded(
          child: _channels.isEmpty
              ? Center(
                  child: Text(
                    'Kamera veya NVR IP bilgilerini girip "Kameraları Bul" butonuna tıklayın.',
                    style: TextStyle(
                        fontSize: 13, color: AppColors.textSecondary),
                  ),
                )
              : visibleChannels.isEmpty
                  ? Center(
                      child: Text(
                        'Aktif canlı kanal bulunamadı. Detay için "Boş kanalları göster" seçeneğini açabilirsiniz.',
                        style: TextStyle(
                            fontSize: 12.5, color: AppColors.textSecondary),
                      ),
                    )
                  : GridView.builder(
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 340,
                        mainAxisExtent: 258,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10,
                      ),
                      itemCount: visibleChannels.length,
                      itemBuilder: (ctx, idx) {
                        final ch = visibleChannels[idx];
                        return _buildChannelCard(ch);
                      },
                    ),
        ),

        // Alt atama özeti & aksiyonlar
        const Divider(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _slotSummaryBadge('G.Ön', _entryUrl, AppColors.green,
                () => setState(() => _entryUrl = '')),
            _slotSummaryBadge('G.Arka', _entryRearUrl, AppColors.green,
                () => setState(() => _entryRearUrl = '')),
            _slotSummaryBadge('Ç.Ön', _exitUrl, AppColors.blue,
                () => setState(() => _exitUrl = '')),
            _slotSummaryBadge('Ç.Arka', _exitRearUrl, AppColors.blue,
                () => setState(() => _exitRearUrl = '')),
            _slotSummaryBadge('Sol Yan', _sideLeftUrl, AppColors.purple,
                () => setState(() => _sideLeftUrl = '')),
            _slotSummaryBadge('Sağ Yan', _sideRightUrl, AppColors.purple,
                () => setState(() => _sideRightUrl = '')),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            OutlinedButton(
              onPressed: widget.onCancel,
              child: const Text('İptal'),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: () => _emitApply(saveImmediately: false),
              icon: const Icon(Icons.playlist_add_check_rounded, size: 18),
              label: const Text('Ayarlara Aktar'),
            ),
            const SizedBox(width: 8),
            ElevatedButton.icon(
              onPressed: () => _emitApply(saveImmediately: true),
              icon: const Icon(Icons.save_rounded, size: 18),
              label: const Text('Aktar ve Hemen Kaydet'),
            ),
          ],
        ),
          ],
        ),
      ),
    );
  }

  Widget _buildChannelCard(Map<String, dynamic> ch) {
    final ok = ch['ok'] == true;
    final url = '${ch['rtsp_url'] ?? ''}';
    final chNo = ch['channel'] ?? '-';
    final resStr = ok ? '${ch['width']}x${ch['height']} • ${ch['latency_ms']}ms' : 'Çevrimdışı';
    Uint8List? bytes;
    if (ok && ch['snapshot_base64'] is String && (ch['snapshot_base64'] as String).isNotEmpty) {
      try {
        bytes = base64Decode(ch['snapshot_base64'] as String);
      } catch (_) {}
    }

    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: ok ? AppColors.border : AppColors.red.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: (ok ? AppColors.green : AppColors.textSecondary)
                      .withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Kanal $chNo',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: ok ? AppColors.green : AppColors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  resStr,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11, color: AppColors.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                color: Colors.black,
                child: bytes != null
                    ? Image.memory(bytes, fit: BoxFit.cover)
                    : Center(
                        child: Text(
                          ok
                              ? 'Önizleme hazır'
                              : '${ch['error'] ?? 'Sinyal yok'}',
                          textAlign: TextAlign.center,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 11, color: Colors.white60),
                        ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              _assignChip('G.Ön', url, _entryUrl == url, AppColors.green,
                  () => _assignUrl('entry', url)),
              _assignChip('G.Arka', url, _entryRearUrl == url,
                  AppColors.green, () => _assignUrl('entry_rear', url)),
              _assignChip('Ç.Ön', url, _exitUrl == url, AppColors.blue,
                  () => _assignUrl('exit', url)),
              _assignChip('Ç.Arka', url, _exitRearUrl == url,
                  AppColors.blue, () => _assignUrl('exit_rear', url)),
              _assignChip('Sol Yan', url, _sideLeftUrl == url, AppColors.purple,
                  () => _assignUrl('side_left', url)),
              _assignChip('Sağ Yan', url, _sideRightUrl == url, AppColors.purple,
                  () => _assignUrl('side_right', url)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _assignChip(
    String label,
    String url,
    bool active,
    Color color,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: url.isEmpty ? null : onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: active ? color : AppColors.surfaceAlt,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: active ? color : AppColors.border),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            color: active ? Colors.white : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _slotSummaryBadge(
    String title,
    String url,
    Color color,
    VoidCallback onClear,
  ) {
    final assigned = url.trim().isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: assigned
            ? color.withValues(alpha: 0.12)
            : AppColors.surfaceAlt.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: assigned ? color.withValues(alpha: 0.45) : AppColors.border,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$title: ${assigned ? 'Atandı' : 'Boş'}',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: assigned ? color : AppColors.textSecondary,
            ),
          ),
          if (assigned) ...[
            const SizedBox(width: 4),
            InkWell(
              onTap: onClear,
              child: Icon(Icons.close, size: 13, color: color),
            ),
          ],
        ],
      ),
    );
  }
}
