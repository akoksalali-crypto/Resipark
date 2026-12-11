import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/formatters.dart';
import '../core/theme.dart';
import '../state/parking_provider.dart';
import 'capture_image.dart';
import 'expandable_panel_modal.dart';
import 'plate_badge.dart';

/// 360° Araç Görüş & Delil İnceleme modalını açar.
Future<void> openVehicle360Modal(
  BuildContext context, {
  int? initialSessionId,
  String? initialPlate,
}) {
  final provider = context.read<ParkingProvider>();
  return showExpandedPanelModal<void>(
    context: context,
    provider: provider,
    maxWidth: 1380,
    maxHeight: 900,
    builder: (dlgCtx) => Vehicle360Panel(
      initialSessionId: initialSessionId,
      initialPlate: initialPlate,
      onClose: () => Navigator.of(dlgCtx).pop(),
    ),
  );
}

enum _ViewMode360 { compare, entry, exit }

enum _DateFilter360 { all, today, days7, days30, range }

/// 360° Araç Görüş & Delil İnceleme Paneli (Ön, Arka, Sol Yan, Sağ Yan).
class Vehicle360Panel extends StatefulWidget {
  final int? initialSessionId;
  final String? initialPlate;
  final VoidCallback onClose;
  final bool isExpanded;

  const Vehicle360Panel({
    super.key,
    this.initialSessionId,
    this.initialPlate,
    required this.onClose,
    this.isExpanded = false,
  });

  @override
  State<Vehicle360Panel> createState() => _Vehicle360PanelState();
}

class _Vehicle360PanelState extends State<Vehicle360Panel> {
  final _plateCtrl = TextEditingController();
  _DateFilter360 _dateFilter = _DateFilter360.all;
  DateTimeRange? _customRange;
  _ViewMode360 _viewMode = _ViewMode360.compare;

  bool _loading = true;
  bool _capturing = false;
  String? _error;
  List<Map<String, dynamic>> _sessions = [];
  int _selectedIdx = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialPlate != null && widget.initialPlate!.trim().isNotEmpty) {
      _plateCtrl.text = widget.initialPlate!.trim().toUpperCase();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadSessions(preferSessionId: widget.initialSessionId);
    });
  }

  @override
  void dispose() {
    _plateCtrl.dispose();
    super.dispose();
  }

  Map<String, dynamic> _buildQuery() {
    final q = <String, dynamic>{'limit': 120};
    final plate = _plateCtrl.text.trim();
    if (plate.isNotEmpty) q['plate'] = plate;
    final now = DateTime.now();
    String isoDate(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    switch (_dateFilter) {
      case _DateFilter360.today:
        q['start_date'] = isoDate(now);
        q['end_date'] = isoDate(now);
        break;
      case _DateFilter360.days7:
        q['start_date'] = isoDate(now.subtract(const Duration(days: 6)));
        q['end_date'] = isoDate(now);
        break;
      case _DateFilter360.days30:
        q['start_date'] = isoDate(now.subtract(const Duration(days: 29)));
        q['end_date'] = isoDate(now);
        break;
      case _DateFilter360.range:
        if (_customRange != null) {
          q['start_date'] = isoDate(_customRange!.start);
          q['end_date'] = isoDate(_customRange!.end);
        }
        break;
      case _DateFilter360.all:
        break;
    }
    return q;
  }

  Future<void> _loadSessions({int? preferSessionId}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<ParkingProvider>().api;
      final res = await api.get('/api/parking/evidence/sessions', query: _buildQuery());
      if (!mounted) return;
      final list = (res is List ? res : const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      var idx = 0;
      if (preferSessionId != null) {
        final found = list.indexWhere((s) => toInt(s['id']) == preferSessionId);
        if (found >= 0) idx = found;
      } else if (_sessions.isNotEmpty && _selectedIdx < _sessions.length) {
        final curId = toInt(_sessions[_selectedIdx]['id']);
        final found = list.indexWhere((s) => toInt(s['id']) == curId);
        if (found >= 0) idx = found;
      }
      setState(() {
        _sessions = list;
        _selectedIdx = list.isEmpty ? 0 : idx.clamp(0, list.length - 1);
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Map<String, dynamic>? get _currentSession =>
      (_sessions.isNotEmpty && _selectedIdx >= 0 && _selectedIdx < _sessions.length)
          ? _sessions[_selectedIdx]
          : null;

  Future<void> _captureNow(String scope) async {
    final cur = _currentSession;
    if (cur == null || _capturing) return;
    final sid = toInt(cur['id']);
    setState(() {
      _capturing = true;
      _error = null;
    });
    try {
      final p = context.read<ParkingProvider>();
      final gate = _viewMode == _ViewMode360.entry
          ? 'ENTRY'
          : (_viewMode == _ViewMode360.exit ? 'EXIT' : null);
      final res = await p.api.post('/api/parking/evidence/sessions/$sid/capture', {
        'scope': scope,
        'gate': ?gate,
      });
      if (!mounted) return;
      if (res is Map && res['session'] is Map) {
        final updated = Map<String, dynamic>.from(res['session'] as Map);
        final cnt = toInt(res['captured_count']);
        setState(() {
          _sessions[_selectedIdx] = updated;
          if (cnt == 0) {
            _error = 'Aktif kameralardan yeni anlık kare alınamadı (kamera bağlantısını kontrol edin).';
          }
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 2),
      lastDate: now.add(const Duration(days: 1)),
      initialDateRange: _customRange ??
          DateTimeRange(
            start: now.subtract(const Duration(days: 6)),
            end: now,
          ),
    );
    if (picked != null && mounted) {
      setState(() {
        _customRange = picked;
        _dateFilter = _DateFilter360.range;
      });
      await _loadSessions();
    }
  }

  void _openZoomDialog(String title, String? imagePath) {
    if (imagePath == null || imagePath.isEmpty) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(20),
        child: SizedBox(
          width: 980,
          height: 680,
          child: Column(
            children: [
              Container(
                color: AppColors.surfaceAlt,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
                    const Spacer(),
                    Text(
                      'Fare tekerleği ile yakınlaştırın',
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: InteractiveViewer(
                  minScale: 0.8,
                  maxScale: 5.0,
                  child: Center(
                    child: CaptureImage(
                      imagePath: imagePath,
                      placeholder: title,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _photoTile(String title, String? path, Color accent) {
    return InkWell(
      onTap: (path != null && path.isNotEmpty) ? () => _openZoomDialog(title, path) : null,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.surfaceAlt,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: (path != null && path.isNotEmpty) ? accent.withValues(alpha: 0.55) : AppColors.border,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              color: AppColors.bg.withValues(alpha: 0.65),
              child: Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: (path != null && path.isNotEmpty) ? accent : AppColors.textSecondary,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (path != null && path.isNotEmpty)
                    Icon(Icons.zoom_in, size: 14, color: AppColors.textSecondary),
                ],
              ),
            ),
            Expanded(
              child: CaptureImage(
                imagePath: path,
                fit: BoxFit.contain,
                placeholder: 'Kayıtlı görüntü yok',
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    final cur = _currentSession;
    final sideEnabled = p.settings['side_cameras_enabled'] == '1';

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Üst başlık
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                Icon(Icons.threesixty_rounded, color: AppColors.blue, size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '360° Araç Görüş & Delil İnceleme',
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (!widget.isExpanded) ...[
                  IconButton(
                    tooltip: 'Tam Ekran / Geniş Görünüm',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.open_in_full, size: 17),
                    onPressed: () {
                      final sid = cur != null ? toInt(cur['id']) : widget.initialSessionId;
                      final pl = _plateCtrl.text.trim();
                      showExpandedPanelModal<void>(
                        context: context,
                        provider: p,
                        maxWidth: double.infinity,
                        maxHeight: double.infinity,
                        builder: (dlgCtx) => Vehicle360Panel(
                          initialSessionId: sid,
                          initialPlate: pl,
                          isExpanded: true,
                          onClose: () => Navigator.of(dlgCtx).pop(),
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 4),
                ],
                IconButton(
                  tooltip: 'Kapat',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(widget.isExpanded ? Icons.close_fullscreen : Icons.close, size: 18),
                  onPressed: widget.onClose,
                ),
              ],
            ),
          ),

          // Arama ve Tarih Filtresi
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 240,
                  child: TextField(
                    controller: _plateCtrl,
                    textCapitalization: TextCapitalization.characters,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: 'Plaka Ara',
                      hintText: 'Örn: 34ABC123',
                      prefixIcon: const Icon(Icons.search, size: 16),
                      suffixIcon: _plateCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 15),
                              onPressed: () {
                                _plateCtrl.clear();
                                _loadSessions();
                              },
                            )
                          : null,
                    ),
                    onSubmitted: (_) => _loadSessions(),
                  ),
                ),
                ElevatedButton.icon(
                  onPressed: _loading ? null : () => _loadSessions(),
                  icon: const Icon(Icons.search, size: 15),
                  label: const Text('Sorgula', style: TextStyle(fontSize: 12)),
                ),
                for (final item in const [
                  (_DateFilter360.all, 'Tüm Tarihler'),
                  (_DateFilter360.today, 'Bugün'),
                  (_DateFilter360.days7, '7 Gün'),
                  (_DateFilter360.days30, '30 Gün'),
                ])
                  ChoiceChip(
                    label: Text(item.$2, style: const TextStyle(fontSize: 11.5)),
                    selected: _dateFilter == item.$1,
                    onSelected: (_) {
                      setState(() => _dateFilter = item.$1);
                      _loadSessions();
                    },
                  ),
                ActionChip(
                  avatar: const Icon(Icons.date_range, size: 15),
                  label: Text(
                    _dateFilter == _DateFilter360.range && _customRange != null
                        ? '${fmtDateTime(_customRange!.start).split(' ').first} - ${fmtDateTime(_customRange!.end).split(' ').first}'
                        : 'Tarih Aralığı',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  onPressed: _pickDateRange,
                ),
              ],
            ),
          ),

          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Text(_error!, style: TextStyle(color: AppColors.red, fontSize: 12)),
            ),

          // Oturum seçici & aksiyon çubuğu
          if (cur != null)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.surfaceAlt,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.border),
              ),
              child: Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  PlateBadge(
                    plate: '${cur['plate_number'] ?? ''}',
                    isForeign: cur['is_foreign_plate'] == true,
                    countryCode: '${cur['country_code'] ?? 'TR'}',
                  ),
                  Text(
                    'Giriş: ${fmtDateTime(parseDt(cur['entry_time']))}  •  Çıkış: ${fmtDateTime(parseDt(cur['exit_time']))}',
                    style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppColors.bg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.chevron_left, size: 18),
                          onPressed: _selectedIdx > 0
                              ? () => setState(() => _selectedIdx--)
                              : null,
                        ),
                        Text(
                          '${_selectedIdx + 1}/${_sessions.length} oturum',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.chevron_right, size: 18),
                          onPressed: _selectedIdx < _sessions.length - 1
                              ? () => setState(() => _selectedIdx++)
                              : null,
                        ),
                      ],
                    ),
                  ),
                  SegmentedButton<_ViewMode360>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: _ViewMode360.compare, label: Text('Giriş ⇄ Çıkış')),
                      ButtonSegment(value: _ViewMode360.entry, label: Text('Giriş (4 Açı)')),
                      ButtonSegment(value: _ViewMode360.exit, label: Text('Çıkış (4 Açı)')),
                    ],
                    selected: {_viewMode},
                    onSelectionChanged: (s) => setState(() => _viewMode = s.first),
                  ),
                  OutlinedButton.icon(
                    onPressed: _capturing ? null : () => _captureNow('SIDE'),
                    icon: const Icon(Icons.photo_camera_outlined, size: 15),
                    label: const Text('Sol & Sağ Çek', style: TextStyle(fontSize: 11.5)),
                  ),
                  OutlinedButton.icon(
                    onPressed: _capturing ? null : () => _captureNow('ALL'),
                    icon: const Icon(Icons.cameraswitch_outlined, size: 15),
                    label: const Text('Tüm Açılardan Çek', style: TextStyle(fontSize: 11.5)),
                  ),
                  ElevatedButton.icon(
                    onPressed: () => p.openExternalUrl('${p.serverUrl}/evidence/${toInt(cur['id'])}'),
                    icon: const Icon(Icons.print_outlined, size: 15),
                    label: const Text('Delil Tutanağı Yazdır', style: TextStyle(fontSize: 11.5)),
                  ),
                ],
              ),
            ),

          // Fotoğraf Alanı
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : cur == null
                    ? Center(
                        child: Text(
                          'Eşleşen araç oturumu bulunamadı.',
                          style: TextStyle(color: AppColors.textSecondary),
                        ),
                      )
                    : Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          children: [
                            Expanded(
                              child: switch (_viewMode) {
                                _ViewMode360.entry => GridView.count(
                                    crossAxisCount: 2,
                                    mainAxisSpacing: 10,
                                    crossAxisSpacing: 10,
                                    childAspectRatio: 1.7,
                                    children: [
                                      _photoTile('Giriş Ön', cur['entry_image_path'] as String?, AppColors.green),
                                      _photoTile('Giriş Arka', cur['entry_rear_image_path'] as String?, AppColors.green),
                                      _photoTile('Giriş Sol Yan', cur['entry_left_image_path'] as String?, AppColors.green),
                                      _photoTile('Giriş Sağ Yan', cur['entry_right_image_path'] as String?, AppColors.green),
                                    ],
                                  ),
                                _ViewMode360.exit => GridView.count(
                                    crossAxisCount: 2,
                                    mainAxisSpacing: 10,
                                    crossAxisSpacing: 10,
                                    childAspectRatio: 1.7,
                                    children: [
                                      _photoTile('Çıkış Ön', cur['exit_image_path'] as String?, AppColors.blue),
                                      _photoTile('Çıkış Arka', cur['exit_rear_image_path'] as String?, AppColors.blue),
                                      _photoTile('Çıkış Sol Yan', cur['exit_left_image_path'] as String?, AppColors.blue),
                                      _photoTile('Çıkış Sağ Yan', cur['exit_right_image_path'] as String?, AppColors.blue),
                                    ],
                                  ),
                                _ViewMode360.compare => Row(
                                    children: [
                                      Expanded(
                                        child: GridView.count(
                                          crossAxisCount: 2,
                                          mainAxisSpacing: 8,
                                          crossAxisSpacing: 8,
                                          childAspectRatio: 1.35,
                                          children: [
                                            _photoTile('Giriş Ön', cur['entry_image_path'] as String?, AppColors.green),
                                            _photoTile('Giriş Arka', cur['entry_rear_image_path'] as String?, AppColors.green),
                                            _photoTile('Giriş Sol Yan', cur['entry_left_image_path'] as String?, AppColors.green),
                                            _photoTile('Giriş Sağ Yan', cur['entry_right_image_path'] as String?, AppColors.green),
                                          ],
                                        ),
                                      ),
                                      const VerticalDivider(width: 18),
                                      Expanded(
                                        child: GridView.count(
                                          crossAxisCount: 2,
                                          mainAxisSpacing: 8,
                                          crossAxisSpacing: 8,
                                          childAspectRatio: 1.35,
                                          children: [
                                            _photoTile('Çıkış Ön', cur['exit_image_path'] as String?, AppColors.blue),
                                            _photoTile('Çıkış Arka', cur['exit_rear_image_path'] as String?, AppColors.blue),
                                            _photoTile('Çıkış Sol Yan', cur['exit_left_image_path'] as String?, AppColors.blue),
                                            _photoTile('Çıkış Sağ Yan', cur['exit_right_image_path'] as String?, AppColors.blue),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                              },
                            ),
                            if (sideEnabled) ...[
                              const SizedBox(height: 8),
                              SizedBox(
                                height: 105,
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: _LiveSideMiniPreview(
                                        label: 'Canlı Sol Yan Kamera (SIDE_LEFT)',
                                        bytes: p.sideLeftSnapshot,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: _LiveSideMiniPreview(
                                        label: 'Canlı Sağ Yan Kamera (SIDE_RIGHT)',
                                        bytes: p.sideRightSnapshot,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}

class _LiveSideMiniPreview extends StatelessWidget {
  final String label;
  final dynamic bytes;

  const _LiveSideMiniPreview({required this.label, required this.bytes});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          SizedBox(
            width: 150,
            child: CaptureImage(
              liveBytes: bytes,
              fit: BoxFit.cover,
              placeholder: 'Canlı görüntü yok',
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
