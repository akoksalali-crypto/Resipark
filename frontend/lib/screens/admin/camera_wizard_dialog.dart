import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme.dart';
import '../../state/parking_provider.dart';

/// NVR Kanal Tarama & Doğrudan Switch PoE Kamera Keşif Sihirbazı.
/// Seçilen giriş/çıkış URL'lerini `{'entry': ..., 'exit': ...}` olarak döndürür.
class CameraWizardDialog extends StatefulWidget {
  final String initialEntryUrl;
  final String initialEntryRearUrl;
  final String initialExitUrl;
  final String initialExitRearUrl;
  final void Function(Map<String, String> urls) onApply;
  final VoidCallback onCancel;

  const CameraWizardDialog({
    super.key,
    required this.initialEntryUrl,
    this.initialEntryRearUrl = '',
    required this.initialExitUrl,
    this.initialExitRearUrl = '',
    required this.onApply,
    required this.onCancel,
  });

  @override
  State<CameraWizardDialog> createState() => _CameraWizardDialogState();
}

class _CameraWizardDialogState extends State<CameraWizardDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  // NVR form
  String _brand = 'hikvision';
  final _nvrHost = TextEditingController(text: '192.168.1.200');
  final _nvrPort = TextEditingController(text: '554');
  final _nvrUser = TextEditingController(text: 'admin');
  final _nvrPass = TextEditingController();
  final _startCh = TextEditingController(text: '1');
  final _endCh = TextEditingController(text: '8');
  String _stream = 'main';
  bool _hidePass = true;

  // Ağ keşfi form
  String _discoverMode = 'ALL';
  final _subnetCtrl = TextEditingController(text: '192.168.1.0/24');

  // Seçimler
  String _selectedEntry = '';
  String _selectedEntryRear = '';
  String _selectedExit = '';
  String _selectedExitRear = '';

  // Durumlar
  List<Map<String, dynamic>> _brands = [
    {'id': 'hikvision', 'label': 'Hikvision / HiLook'},
    {'id': 'dahua', 'label': 'Dahua'},
    {'id': 'uniview', 'label': 'Uniview (UNV)'},
    {'id': 'xmeye', 'label': 'XMeye / NetSurveillance'},
    {'id': 'tiandy', 'label': 'Tiandy'},
    {'id': 'generic', 'label': 'Genel ONVIF / RTSP'},
  ];
  bool _probing = false;
  bool _discovering = false;
  String? _nvrError;
  String? _discoverError;
  List<Map<String, dynamic>> _probeResults = [];
  List<Map<String, dynamic>> _devices = [];

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _selectedEntry = widget.initialEntryUrl;
    _selectedEntryRear = widget.initialEntryRearUrl;
    _selectedExit = widget.initialExitUrl;
    _selectedExitRear = widget.initialExitRearUrl;
    _loadPresets();
  }

  @override
  void dispose() {
    _tabs.dispose();
    for (final c in [
      _nvrHost,
      _nvrPort,
      _nvrUser,
      _nvrPass,
      _startCh,
      _endCh,
      _subnetCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadPresets() async {
    try {
      final res = await context.read<ParkingProvider>().api.get(
        '/api/admin/cameras/presets',
      );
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

  Future<void> _probeNvr() async {
    final host = _nvrHost.text.trim();
    final port = int.tryParse(_nvrPort.text.trim()) ?? 554;
    final start = int.tryParse(_startCh.text.trim()) ?? 1;
    final end = int.tryParse(_endCh.text.trim()) ?? start;
    if (host.isEmpty) {
      setState(() => _nvrError = 'NVR IP adresi zorunludur.');
      return;
    }
    setState(() {
      _probing = true;
      _nvrError = null;
      _probeResults = [];
    });
    try {
      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/cameras/probe-nvr',
        {
          'brand': _brand,
          'host': host,
          'port': port,
          'username': _nvrUser.text.trim(),
          'password': _nvrPass.text,
          'start_channel': start,
          'end_channel': end,
          'stream': _stream,
        },
        const Duration(seconds: 75),
      );
      if (!mounted) return;
      if (res is Map && res['channels'] is List) {
        setState(() {
          _probeResults = (res['channels'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _nvrError = '$e');
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  Future<void> _testSingleNvrChannel() async {
    final host = _nvrHost.text.trim();
    final port = int.tryParse(_nvrPort.text.trim()) ?? 554;
    final ch = int.tryParse(_startCh.text.trim()) ?? 1;
    if (host.isEmpty) {
      setState(() => _nvrError = 'NVR IP adresi zorunludur.');
      return;
    }
    setState(() {
      _probing = true;
      _nvrError = null;
    });
    try {
      final api = context.read<ParkingProvider>().api;
      final built = await api.post('/api/admin/cameras/build-rtsp', {
        'brand': _brand,
        'host': host,
        'port': port,
        'username': _nvrUser.text.trim(),
        'password': _nvrPass.text,
        'channel': ch,
        'stream': _stream,
      });
      final url = (built as Map)['rtsp_url'].toString();
      final testRes = await api.post('/api/admin/cameras/test', {
        'source': url,
      }, const Duration(seconds: 20));
      if (!mounted) return;
      final item = {
        'channel': ch,
        'rtsp_url': url,
        ...Map<String, dynamic>.from(testRes as Map),
      };
      setState(() {
        _probeResults = [item];
      });
    } catch (e) {
      if (mounted) setState(() => _nvrError = '$e');
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  Future<void> _discoverNetwork() async {
    setState(() {
      _discovering = true;
      _discoverError = null;
      _devices = [];
    });
    try {
      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/cameras/discover',
        {'mode': _discoverMode, 'subnet': _subnetCtrl.text.trim()},
        const Duration(seconds: 45),
      );
      if (!mounted) return;
      if (res is Map && res['devices'] is List) {
        setState(() {
          _devices = (res['devices'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _discoverError = '$e');
    } finally {
      if (mounted) setState(() => _discovering = false);
    }
  }

  Future<void> _connectDirectCamera(Map<String, dynamic> device) async {
    final ip = '${device['ip']}';
    final xaddrs = device['xaddrs'] is List
        ? (device['xaddrs'] as List)
        : const [];
    final xaddr = xaddrs.isNotEmpty ? '${xaddrs.first}' : null;
    var camBrand = '${device['brand_hint'] ?? 'generic'}';
    if (!_brands.any((b) => b['id'] == camBrand)) camBrand = 'generic';
    final userCtrl = TextEditingController(text: 'admin');
    final passCtrl = TextEditingController();
    var stream = 'main';
    var testing = false;
    Map<String, dynamic>? result;
    String? builtUrl;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          Future<void> runTest() async {
            setS(() {
              testing = true;
              result = null;
            });
            try {
              final api = context.read<ParkingProvider>().api;
              final built = await api.post('/api/admin/cameras/build-rtsp', {
                'brand': camBrand,
                'host': ip,
                'port': 554,
                'username': userCtrl.text.trim(),
                'password': passCtrl.text,
                'channel': 1,
                'stream': stream,
                if (xaddr != null && xaddr.isNotEmpty) 'xaddr': xaddr,
              });
              builtUrl = (built as Map)['rtsp_url'].toString();
              final res = await api.post('/api/admin/cameras/test', {
                'source': builtUrl,
              }, const Duration(seconds: 20));
              if (ctx.mounted) {
                setS(() {
                  testing = false;
                  result = Map<String, dynamic>.from(res as Map);
                });
              }
            } catch (e) {
              if (ctx.mounted) {
                setS(() {
                  testing = false;
                  result = {'ok': false, 'error': '$e'};
                });
              }
            }
          }

          return AlertDialog(
            title: Text('Doğrudan Kamera Bağla ($ip)'),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: InputDecorator(
                            decoration: const InputDecoration(
                              labelText: 'Kamera Markası',
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                isDense: true,
                                value: camBrand,
                                items: _brands
                                    .map(
                                      (b) => DropdownMenuItem(
                                        value: '${b['id']}',
                                        child: Text('${b['label']}'),
                                      ),
                                    )
                                    .toList(),
                                onChanged: (v) =>
                                    setS(() => camBrand = v ?? 'generic'),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: InputDecorator(
                            decoration: const InputDecoration(
                              labelText: 'Akış',
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                isDense: true,
                                value: stream,
                                items: const [
                                  DropdownMenuItem(
                                    value: 'main',
                                    child: Text('Ana Akış (HD)'),
                                  ),
                                  DropdownMenuItem(
                                    value: 'sub',
                                    child: Text('Alt Akış'),
                                  ),
                                ],
                                onChanged: (v) =>
                                    setS(() => stream = v ?? 'main'),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: userCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Kullanıcı Adı',
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: passCtrl,
                            obscureText: true,
                            decoration: const InputDecoration(
                              labelText: 'Şifre',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      onPressed: testing ? null : runTest,
                      icon: const Icon(Icons.play_arrow, size: 18),
                      label: Text(
                        testing ? 'Bağlanıyor...' : 'Test Et & Önizle',
                      ),
                    ),
                    if (result != null) ...[
                      const SizedBox(height: 12),
                      _SnapshotResultBox(result: result!),
                    ],
                    if (builtUrl != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        'RTSP: ${_maskUrl(builtUrl!)}',
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 11.5,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          OutlinedButton(
                            onPressed: () {
                              setState(() => _selectedEntry = builtUrl!);
                              Navigator.of(ctx).pop();
                            },
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.green,
                              side: BorderSide(color: AppColors.green),
                            ),
                            child: const Text('Giriş Ön Seç'),
                          ),
                          OutlinedButton(
                            onPressed: () {
                              setState(() => _selectedEntryRear = builtUrl!);
                              Navigator.of(ctx).pop();
                            },
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.green,
                              side: BorderSide(color: AppColors.green),
                            ),
                            child: const Text('Giriş Arka Seç'),
                          ),
                          OutlinedButton(
                            onPressed: () {
                              setState(() => _selectedExit = builtUrl!);
                              Navigator.of(ctx).pop();
                            },
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.blue,
                              side: BorderSide(color: AppColors.blue),
                            ),
                            child: const Text('Çıkış Ön Seç'),
                          ),
                          OutlinedButton(
                            onPressed: () {
                              setState(() => _selectedExitRear = builtUrl!);
                              Navigator.of(ctx).pop();
                            },
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.blue,
                              side: BorderSide(color: AppColors.blue),
                            ),
                            child: const Text('Çıkış Arka Seç'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Kapat'),
              ),
            ],
          );
        },
      ),
    );
    userCtrl.dispose();
    passCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Başlık
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                Icon(Icons.videocam_outlined, color: AppColors.blue, size: 19),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'NVR & PoE Kamera Kurulum Sihirbazı',
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: 'Ayarlara Dön',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close),
                  onPressed: widget.onCancel,
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabs,
            tabs: const [
              Tab(text: 'NVR Kanal Kurulumu'),
              Tab(text: 'Switch & Ağ Keşfi (ONVIF / 554)'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [_buildNvrTab(), _buildDiscoverTab()],
            ),
          ),
          const Divider(),

          // Alt Seçim Özeti & Aktarım Çubuğu
          Container(
            color: AppColors.surfaceAlt,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Giriş Ön: ${_selectedEntry.isEmpty ? '-' : _maskUrl(_selectedEntry)}  •  Giriş Arka: ${_selectedEntryRear.isEmpty ? '-' : _maskUrl(_selectedEntryRear)}',
                  style: TextStyle(
                    color: AppColors.green,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  'Çıkış Ön: ${_selectedExit.isEmpty ? '-' : _maskUrl(_selectedExit)}  •  Çıkış Arka: ${_selectedExitRear.isEmpty ? '-' : _maskUrl(_selectedExitRear)}',
                  style: TextStyle(
                    color: AppColors.blue,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: widget.onCancel,
                      child: const Text('İptal'),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      onPressed: () => widget.onApply({
                        'entry': _selectedEntry,
                        'entry_rear': _selectedEntryRear,
                        'exit': _selectedExit,
                        'exit_rear': _selectedExitRear,
                      }),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.green,
                        foregroundColor: const Color(0xFF041B0B),
                      ),
                      icon: const Icon(Icons.check, size: 17),
                      label: const Text('Seçimleri Ayarlara Aktar'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNvrTab() {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                flex: 3,
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'NVR Markası'),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      isDense: true,
                      isExpanded: true,
                      value: _brand,
                      items: _brands
                          .map(
                            (b) => DropdownMenuItem(
                              value: '${b['id']}',
                              child: Text(
                                '${b['label']}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) =>
                          setState(() => _brand = v ?? 'hikvision'),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _nvrHost,
                  decoration: const InputDecoration(
                    labelText: 'NVR IP Adresi',
                    hintText: '192.168.1.150',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 78,
                child: TextField(
                  controller: _nvrPort,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Port'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _nvrUser,
                  decoration: const InputDecoration(labelText: 'Kullanıcı Adı'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _nvrPass,
                  obscureText: _hidePass,
                  decoration: InputDecoration(
                    labelText: 'NVR Şifresi',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _hidePass ? Icons.visibility : Icons.visibility_off,
                        size: 17,
                      ),
                      onPressed: () => setState(() => _hidePass = !_hidePass),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'Akış Kalitesi'),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      isDense: true,
                      isExpanded: true,
                      value: _stream,
                      items: const [
                        DropdownMenuItem(
                          value: 'main',
                          child: Text('Ana Akış (HD)'),
                        ),
                        DropdownMenuItem(value: 'sub', child: Text('Alt Akış')),
                      ],
                      onChanged: (v) => setState(() => _stream = v ?? 'main'),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 90,
                child: TextField(
                  controller: _startCh,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Baş. Kanal'),
                ),
              ),
              SizedBox(
                width: 90,
                child: TextField(
                  controller: _endCh,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Bit. Kanal'),
                ),
              ),
              ElevatedButton.icon(
                onPressed: _probing ? null : _probeNvr,
                icon: const Icon(Icons.grid_view_rounded, size: 17),
                label: Text(_probing ? 'Taranıyor...' : 'Kanalları Tara'),
              ),
              OutlinedButton(
                onPressed: _probing ? null : _testSingleNvrChannel,
                child: const Text('Tek Kanal Test'),
              ),
            ],
          ),
          if (_nvrError != null) ...[
            const SizedBox(height: 8),
            Text(
              _nvrError!,
              style: TextStyle(
                color: AppColors.red,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Expanded(
            child: _probing
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 10),
                        Text(
                          'NVR kanalları RTSP-over-TCP ile kontrol ediliyor...',
                          style: TextStyle(color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  )
                : _probeResults.isEmpty
                ? Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.bg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Text(
                      'NVR bilgilerini girip "Kanalları Tara" butonuna basın.\n'
                      'Aktif kanalların canlı önizlemeleri burada listelenir; Giriş/Çıkış olarak atayabilirsiniz.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  )
                : LayoutBuilder(
                    builder: (_, box) => GridView.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: box.maxWidth >= 680 ? 3 : 2,
                        crossAxisSpacing: 8,
                        mainAxisSpacing: 8,
                        childAspectRatio: 1.05,
                      ),
                      itemCount: _probeResults.length,
                      itemBuilder: (_, i) {
                        final item = _probeResults[i];
                        final ch = item['channel'];
                        final ok = item['ok'] == true;
                        final url = '${item['rtsp_url']}';
                        final isEntry = _selectedEntry == url;
                        final isEntryRear = _selectedEntryRear == url;
                        final isExit = _selectedExit == url;
                        final isExitRear = _selectedExitRear == url;
                        final b64 = item['snapshot_base64'] as String?;
                        final Uint8List? bytes = (b64 != null && b64.isNotEmpty)
                            ? base64Decode(b64)
                            : null;

                        return Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceAlt,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: (isEntry || isEntryRear)
                                  ? AppColors.green
                                  : ((isExit || isExitRear)
                                        ? AppColors.blue
                                        : AppColors.border),
                              width:
                                  (isEntry ||
                                      isEntryRear ||
                                      isExit ||
                                      isExitRear)
                                  ? 2
                                  : 1,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    'Kanal $ch',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 12,
                                    ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    ok
                                        ? '${item['width']}x${item['height']} • ${item['latency_ms']}ms'
                                        : 'Bağlantı Yok',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: ok
                                          ? AppColors.green
                                          : AppColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Expanded(
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: AppColors.bg,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: bytes != null
                                      ? Image.memory(bytes, fit: BoxFit.cover)
                                      : Center(
                                          child: Padding(
                                            padding: const EdgeInsets.all(6),
                                            child: Text(
                                              '${item['error'] ?? 'Sinyal yok'}',
                                              textAlign: TextAlign.center,
                                              maxLines: 3,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: AppColors.textSecondary,
                                                fontSize: 10.5,
                                              ),
                                            ),
                                          ),
                                        ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  Expanded(
                                    child: SizedBox(
                                      height: 26,
                                      child: OutlinedButton(
                                        onPressed: () => setState(
                                          () => _selectedEntry = url,
                                        ),
                                        style: OutlinedButton.styleFrom(
                                          padding: EdgeInsets.zero,
                                          backgroundColor: isEntry
                                              ? AppColors.green.withValues(
                                                  alpha: 0.2,
                                                )
                                              : null,
                                          foregroundColor: AppColors.green,
                                          side: BorderSide(
                                            color: AppColors.green,
                                          ),
                                        ),
                                        child: const Text(
                                          'G.Ön',
                                          style: TextStyle(fontSize: 10.5),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: SizedBox(
                                      height: 26,
                                      child: OutlinedButton(
                                        onPressed: () => setState(
                                          () => _selectedEntryRear = url,
                                        ),
                                        style: OutlinedButton.styleFrom(
                                          padding: EdgeInsets.zero,
                                          backgroundColor: isEntryRear
                                              ? AppColors.green.withValues(
                                                  alpha: 0.2,
                                                )
                                              : null,
                                          foregroundColor: AppColors.green,
                                          side: BorderSide(
                                            color: AppColors.green,
                                          ),
                                        ),
                                        child: const Text(
                                          'G.Arka',
                                          style: TextStyle(fontSize: 10.5),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: SizedBox(
                                      height: 26,
                                      child: OutlinedButton(
                                        onPressed: () =>
                                            setState(() => _selectedExit = url),
                                        style: OutlinedButton.styleFrom(
                                          padding: EdgeInsets.zero,
                                          backgroundColor: isExit
                                              ? AppColors.blue.withValues(
                                                  alpha: 0.2,
                                                )
                                              : null,
                                          foregroundColor: AppColors.blue,
                                          side: BorderSide(
                                            color: AppColors.blue,
                                          ),
                                        ),
                                        child: const Text(
                                          'Ç.Ön',
                                          style: TextStyle(fontSize: 10.5),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: SizedBox(
                                      height: 26,
                                      child: OutlinedButton(
                                        onPressed: () => setState(
                                          () => _selectedExitRear = url,
                                        ),
                                        style: OutlinedButton.styleFrom(
                                          padding: EdgeInsets.zero,
                                          backgroundColor: isExitRear
                                              ? AppColors.blue.withValues(
                                                  alpha: 0.2,
                                                )
                                              : null,
                                          foregroundColor: AppColors.blue,
                                          side: BorderSide(
                                            color: AppColors.blue,
                                          ),
                                        ),
                                        child: const Text(
                                          'Ç.Arka',
                                          style: TextStyle(fontSize: 10.5),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildDiscoverTab() {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InputDecorator(
            decoration: const InputDecoration(labelText: 'Keşif Yöntemi'),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                isDense: true,
                isExpanded: true,
                value: _discoverMode,
                items: const [
                  DropdownMenuItem(
                    value: 'ALL',
                    child: Text('Tümü (ONVIF + Switch Port 554)'),
                  ),
                  DropdownMenuItem(
                    value: 'ONVIF',
                    child: Text('Sadece ONVIF (Hızlı)'),
                  ),
                  DropdownMenuItem(
                    value: 'SUBNET',
                    child: Text('Doğrudan Switch Alt Ağ Taraması (Port 554)'),
                  ),
                ],
                onChanged: (v) => setState(() => _discoverMode = v ?? 'ALL'),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _subnetCtrl,
                  enabled: _discoverMode != 'ONVIF',
                  decoration: const InputDecoration(
                    labelText: 'Alt Ağ (CIDR)',
                    hintText: '192.168.1.0/24',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                onPressed: _discovering ? null : _discoverNetwork,
                icon: const Icon(Icons.radar, size: 18),
                label: Text(_discovering ? 'Taranıyor...' : 'Ağı Tara'),
              ),
            ],
          ),
          if (_discoverError != null) ...[
            const SizedBox(height: 8),
            Text(
              _discoverError!,
              style: TextStyle(
                color: AppColors.red,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Expanded(
            child: _discovering
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 10),
                        Text(
                          'Yerel ağdaki NVR ve PoE kameralar taranıyor...',
                          style: TextStyle(color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  )
                : _devices.isEmpty
                ? Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.bg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Text(
                      'Yerel ağınızdaki NVR cihazlarını ve doğrudan PoE switch\'e bağlı kameraları bulmak için "Ağı Tara"ya basın.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: _devices.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final d = _devices[i];
                      final type = '${d['device_type'] ?? 'RTSP_DEVICE'}';
                      final ports = ((d['open_ports'] as List?) ?? []).join(
                        ', ',
                      );
                      final isNvr = type == 'NVR';

                      return Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceAlt,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color:
                                        (isNvr
                                                ? AppColors.purple
                                                : AppColors.blue)
                                            .withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: isNvr
                                          ? AppColors.purple
                                          : AppColors.blue,
                                    ),
                                  ),
                                  child: Text(
                                    type == 'CAMERA' ? 'KAMERA' : type,
                                    style: TextStyle(
                                      color: isNvr
                                          ? AppColors.purple
                                          : AppColors.blue,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 10.5,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '${d['ip']}  •  ${d['name']}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Marka: ${d['brand_label']}  •  Portlar: $ports  •  ${d['discovery']}',
                              style: TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 11.5,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                OutlinedButton(
                                  onPressed: () {
                                    final hint =
                                        '${d['brand_hint'] ?? 'hikvision'}';
                                    setState(() {
                                      _nvrHost.text = '${d['ip']}';
                                      if (_brands.any((b) => b['id'] == hint)) {
                                        _brand = hint;
                                      }
                                    });
                                    _tabs.animateTo(0);
                                  },
                                  child: const Text('NVR Olarak Kullan'),
                                ),
                                ElevatedButton(
                                  onPressed: () => _connectDirectCamera(d),
                                  child: const Text('Doğrudan Kamera Bağla'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  String _maskUrl(String url) {
    final masked = url.replaceAllMapped(
      RegExp(r'(rtsp://[^:/@]+:)[^@]+(@)', caseSensitive: false),
      (m) => '${m[1]}***${m[2]}',
    );
    return masked.replaceAllMapped(
      RegExp(r'(password=)[^&\s]+', caseSensitive: false),
      (m) => '${m[1]}***',
    );
  }
}

class _SnapshotResultBox extends StatelessWidget {
  final Map<String, dynamic> result;
  const _SnapshotResultBox({required this.result});

  @override
  Widget build(BuildContext context) {
    final ok = result['ok'] == true;
    final b64 = result['snapshot_base64'] as String?;
    final bytes = (b64 != null && b64.isNotEmpty) ? base64Decode(b64) : null;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: ok ? AppColors.green : AppColors.red),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            ok
                ? 'Bağlandı • ${result['width']}x${result['height']} • ${result['latency_ms']}ms'
                : 'Hata: ${result['error']}',
            style: TextStyle(
              color: ok ? AppColors.green : AppColors.red,
              fontWeight: FontWeight.w700,
              fontSize: 12.5,
            ),
          ),
          if (bytes != null) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 170,
              width: double.infinity,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Image.memory(bytes, fit: BoxFit.contain),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
