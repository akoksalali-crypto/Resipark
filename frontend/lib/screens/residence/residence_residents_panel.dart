import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../state/parking_provider.dart';
import '../../widgets/plate_badge.dart';

/// Site & Rezidans moduna özel daire bazlı araç plakası ve sakin yönetim paneli.
/// Ticari abonelik paketleri, ücretsiz hizmet hakları, +1 ay uzatma ve makbuz içermez.
class ResidenceResidentsPanel extends StatefulWidget {
  final VoidCallback onClose;
  const ResidenceResidentsPanel({super.key, required this.onClose});

  @override
  State<ResidenceResidentsPanel> createState() => _ResidenceResidentsPanelState();
}

class _ResidenceResidentsPanelState extends State<ResidenceResidentsPanel>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final TextEditingController _searchCtrl = TextEditingController();

  List<Map<String, dynamic>> _blocks = [];
  List<Map<String, dynamic>> _groups = [];
  List<Map<String, dynamic>> _residents = [];
  List<Map<String, dynamic>> _specialPlates = [];

  int? _selectedBlockId; // null = Tümü, 0 = Dairesiz, >0 = block_id
  bool _onlyEmptyUnits = false;
  bool _loading = true;
  String? _error;

  ParkingProvider? _providerRef;
  int _lastRefreshSeq = 0;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final prov = context.read<ParkingProvider>();
    if (!identical(_providerRef, prov)) {
      _providerRef?.removeListener(_onProviderChanged);
      _providerRef = prov;
      _lastRefreshSeq = prov.subscribersRefreshSeq;
      prov.addListener(_onProviderChanged);
    }
  }

  void _onProviderChanged() {
    final prov = _providerRef;
    if (prov == null || !mounted) return;
    if (prov.subscribersRefreshSeq != _lastRefreshSeq) {
      _lastRefreshSeq = prov.subscribersRefreshSeq;
      _load();
    }
  }

  @override
  void dispose() {
    _providerRef?.removeListener(_onProviderChanged);
    _tabs.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if ((!_loading || _error != null) && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final api = context.read<ParkingProvider>().api;
      final res = await Future.wait([
        api.get('/api/blocks').catchError((_) => <dynamic>[]),
        api.get('/api/groups').catchError((_) => <dynamic>[]),
        api.get('/api/admin/subscribers'),
        api.get('/api/admin/special-plates'),
      ]);
      if (!mounted) return;
      setState(() {
        _blocks = (res[0] is List)
            ? (res[0] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
        _groups = (res[1] is List)
            ? (res[1] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
        _residents = (res[2] is List)
            ? (res[2] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
        _specialPlates = (res[3] is List)
            ? (res[3] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
        if (_selectedBlockId != null &&
            _selectedBlockId != 0 &&
            !_blocks.any((b) => toInt(b['id']) == _selectedBlockId)) {
          _selectedBlockId = null;
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openResidentForm({
    Map<String, dynamic>? existing,
    int? defaultGroupId,
  }) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _ResidencePlateFormDialog(
        existing: existing,
        blocks: _blocks,
        groups: _groups,
        defaultGroupId: defaultGroupId,
      ),
    );
    if (saved == true && mounted) {
      await _load();
      if (mounted) await context.read<ParkingProvider>().refreshActive();
    }
  }

  Future<void> _openPlatesManager(Map<String, dynamic> resident) async {
    final api = context.read<ParkingProvider>().api;
    final subId = toInt(resident['id']);
    List<Map<String, dynamic>> plates = [];
    try {
      final res = await api.get('/api/admin/subscribers/$subId/plates');
      plates = (res as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _ResidentExtraPlatesDialog(
        resident: resident,
        initialPlates: plates,
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _toggleResident(Map<String, dynamic> r) async {
    try {
      await context.read<ParkingProvider>().api.post('/api/admin/subscribers/${r['id']}/toggle');
      await _load();
      if (mounted) await context.read<ParkingProvider>().refreshActive();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _deleteResident(Map<String, dynamic> r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Daire Plakasını Sil'),
        content: Text('${plateDisplay(r['plate_number'] as String?)} plakasını daireden silmek istiyor musunuz?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Vazgeç')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Sil'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      try {
        await context.read<ParkingProvider>().api.delete('/api/admin/subscribers/${r['id']}');
        await _load();
        if (mounted) await context.read<ParkingProvider>().refreshActive();
      } catch (e) {
        if (mounted) setState(() => _error = '$e');
      }
    }
  }

  Future<void> _evacuateUnit(
    Map<String, dynamic> unit,
    List<Map<String, dynamic>> unitResidents,
  ) async {
    if (unitResidents.isEmpty) return;
    final activeCount = unitResidents.where((r) => r['is_active'] == true).length;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Daireyi Boşalt — ${unit['name']}'),
        content: Text(
          'Bu dairede ${unitResidents.length} plaka kaydı ($activeCount aktif) bulunuyor.\n'
          'Kiracı/sakin taşındıysa tüm plakaları pasife alabilir veya kalıcı olarak silebilirsiniz.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Vazgeç')),
          if (activeCount > 0)
            OutlinedButton(
              style: OutlinedButton.styleFrom(foregroundColor: AppColors.amber),
              onPressed: () => Navigator.of(ctx).pop('PASSIVE'),
              child: const Text('Tümünü Pasife Al'),
            ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop('DELETE'),
            child: const Text('Tamamını Sil'),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    try {
      final api = context.read<ParkingProvider>().api;
      for (final r in unitResidents) {
        final id = toInt(r['id']);
        if (choice == 'PASSIVE' && r['is_active'] == true) {
          await api.post('/api/admin/subscribers/$id/toggle');
        } else if (choice == 'DELETE') {
          await api.delete('/api/admin/subscribers/$id');
        }
      }
      await _load();
      if (mounted) await context.read<ParkingProvider>().refreshActive();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _openSpecialPlateForm() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => const _SpecialPlateFormDialog(),
    );
    if (saved == true && mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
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
              color: AppColors.surfaceAlt.withValues(alpha: 0.65),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                Icon(Icons.people_outline_rounded, color: AppColors.green, size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Daire Plakaları & Site Sakinleri',
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ElevatedButton.icon(
                  onPressed: () {
                    if (_tabs.index == 0) {
                      _openResidentForm();
                    } else {
                      _openSpecialPlateForm();
                    }
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.green,
                    foregroundColor: AppColors.onAccent,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(
                    _tabs.index == 0 ? '+ Plaka Tanımla' : 'Kara Liste / VIP',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: 'Yenile',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.refresh, size: 18),
                  onPressed: _load,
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
          TabBar(
            controller: _tabs,
            onTap: (_) => setState(() {}),
            tabs: [
              Tab(text: 'Daire Plakaları (${_residents.length})'),
              Tab(text: 'Kara Liste / VIP (${_specialPlates.length})'),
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
                : TabBarView(
                    controller: _tabs,
                    children: [
                      _buildUnitsPlatesTab(),
                      _buildSpecialPlatesTab(),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildUnitsPlatesTab() {
    final Map<int, List<Map<String, dynamic>>> residentsByGroup = {};
    final List<Map<String, dynamic>> ungroupedResidents = [];
    for (final r in _residents) {
      final gid = r['group_id'] != null ? toInt(r['group_id']) : null;
      if (gid != null && gid > 0) {
        residentsByGroup.putIfAbsent(gid, () => []).add(r);
      } else {
        ungroupedResidents.add(r);
      }
    }

    final q = _searchCtrl.text.trim().toLowerCase();
    final qNorm = normalizeInput(_searchCtrl.text.trim());

    final filteredUnits = _groups.where((g) {
      if (_selectedBlockId == 0) return false;
      if (_selectedBlockId != null && toInt(g['block_id']) != _selectedBlockId) return false;
      final gid = toInt(g['id']);
      final unitRes = residentsByGroup[gid] ?? const [];
      if (_onlyEmptyUnits && unitRes.isNotEmpty) return false;
      if (q.isNotEmpty) {
        final unitHay = '${g['name'] ?? ''} ${g['block_name'] ?? ''} ${g['contact_name'] ?? ''}'.toLowerCase();
        final unitMatches = unitHay.contains(q);
        final resMatches = unitRes.any((r) => _residentMatchesQuery(r, q, qNorm));
        if (!unitMatches && !resMatches) return false;
      }
      return true;
    }).toList();

    final filteredUngrouped = (!_onlyEmptyUnits && (_selectedBlockId == null || _selectedBlockId == 0))
        ? ungroupedResidents.where((r) => q.isEmpty || _residentMatchesQuery(r, q, qNorm)).toList()
        : const <Map<String, dynamic>>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Arama + Boş Daire Filtresi + Blok Çipleri
        Container(
          color: AppColors.bg.withValues(alpha: 0.6),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Daire, plaka veya sakin adı ara...',
                        prefixIcon: const Icon(Icons.search, size: 17),
                        suffixIcon: _searchCtrl.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear, size: 16),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() {});
                                },
                              )
                            : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilterChip(
                    label: const Text('Yalnızca Plakasız Daireler', style: TextStyle(fontSize: 12)),
                    selected: _onlyEmptyUnits,
                    onSelected: (v) => setState(() => _onlyEmptyUnits = v),
                  ),
                ],
              ),
              if (_blocks.isNotEmpty || ungroupedResidents.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      label: Text('Tümü (${_groups.length})'),
                      selected: _selectedBlockId == null,
                      onSelected: (_) => setState(() => _selectedBlockId = null),
                    ),
                    ..._blocks.map((b) {
                      final bid = toInt(b['id']);
                      return ChoiceChip(
                        label: Text('${b['name']} (${toInt(b['unit_count'])})'),
                        selected: _selectedBlockId == bid,
                        onSelected: (_) => setState(() => _selectedBlockId = bid),
                      );
                    }),
                    if (ungroupedResidents.isNotEmpty)
                      ChoiceChip(
                        label: Text('Dairesiz Plakalar (${ungroupedResidents.length})'),
                        selected: _selectedBlockId == 0,
                        onSelected: (_) => setState(() => _selectedBlockId = 0),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: (filteredUnits.isEmpty && filteredUngrouped.isEmpty)
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _groups.isEmpty
                            ? 'Henüz blok/daire tanımlanmamış.\n"Bloklar & Daireler" üzerinden daire açabilir veya yukarıdan plaka ekleyebilirsiniz.'
                            : 'Seçilen filtreye uygun daire veya plaka kaydı bulunamadı.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                    ],
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    ...filteredUnits.map((g) {
                      final gid = toInt(g['id']);
                      final unitResidents = residentsByGroup[gid] ?? const [];
                      final activePlateSet = ((g['active_plates'] as List? ?? [])
                              .whereType<Map>()
                              .map((ap) => '${ap['plate_number'] ?? ''}'.trim()))
                          .toSet();
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _buildUnitCard(
                          g,
                          unitResidents: unitResidents,
                          activePlateSet: activePlateSet,
                        ),
                      );
                    }),
                    if (filteredUngrouped.isNotEmpty)
                      _buildUngroupedCard(filteredUngrouped),
                  ],
                ),
        ),
      ],
    );
  }

  bool _residentMatchesQuery(Map<String, dynamic> r, String qLower, String qNorm) {
    final hay = '${r['owner_name'] ?? ''} ${r['phone'] ?? ''} ${r['group_name'] ?? ''}'.toLowerCase();
    if (hay.contains(qLower)) return true;
    final pl = '${r['plate_number'] ?? ''}';
    if (qNorm.isNotEmpty && pl.contains(qNorm)) return true;
    final extra = (r['plates'] as List? ?? []).whereType<Map>();
    return extra.any((e) => qNorm.isNotEmpty && '${e['plate_number'] ?? ''}'.contains(qNorm));
  }

  Widget _buildUnitCard(
    Map<String, dynamic> g, {
    required List<Map<String, dynamic>> unitResidents,
    required Set<String> activePlateSet,
  }) {
    final gid = toInt(g['id']);
    final rawMax = toInt(g['max_concurrent_vehicles']);
    final maxC = rawMax < 0 ? 0 : rawMax;
    final actC = toInt(g['active_count']);
    final blockName = (g['block_name'] ?? '').toString();
    final occColor = maxC == 0
        ? (actC > 0 ? AppColors.red : AppColors.textSecondary)
        : (actC >= maxC ? AppColors.red : (actC > 0 ? AppColors.amber : AppColors.green));

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.home_work_outlined, size: 17, color: AppColors.green),
              const SizedBox(width: 8),
              if (blockName.isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.blue.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppColors.blue.withValues(alpha: 0.4)),
                  ),
                  child: Text(
                    blockName,
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: AppColors.blue),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  '${g['name']}',
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: occColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: occColor.withValues(alpha: 0.5)),
                ),
                child: Text(
                  'Kota: $maxC araç  •  İçeride: $actC',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: occColor),
                ),
              ),
              if (unitResidents.isNotEmpty) ...[
                const SizedBox(width: 6),
                OutlinedButton.icon(
                  onPressed: () => _evacuateUnit(g, unitResidents),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.amber,
                    side: BorderSide(color: AppColors.amber.withValues(alpha: 0.6)),
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                  ),
                  icon: const Icon(Icons.cleaning_services_outlined, size: 14),
                  label: const Text('Daireyi Boşalt', style: TextStyle(fontSize: 11.5)),
                ),
              ],
              const SizedBox(width: 6),
              ElevatedButton.icon(
                onPressed: () => _openResidentForm(defaultGroupId: gid),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.green,
                  foregroundColor: AppColors.onAccent,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                ),
                icon: const Icon(Icons.add, size: 15),
                label: const Text('Plaka Ekle', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (unitResidents.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.bg.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.border.withValues(alpha: 0.7)),
              ),
              child: Text(
                'Bu daireye henüz araç plakası tanımlanmamış.',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
            )
          else
            ...unitResidents.map((r) => _buildPlateRow(r, activePlateSet: activePlateSet)),
        ],
      ),
    );
  }

  Widget _buildUngroupedCard(List<Map<String, dynamic>> residents) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.directions_car_outlined, size: 17, color: AppColors.amber),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Daireye Bağlı Olmayan Plakalar (${residents.length})',
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...residents.map((r) => _buildPlateRow(r, activePlateSet: const {})),
        ],
      ),
    );
  }

  Widget _buildPlateRow(
    Map<String, dynamic> r, {
    required Set<String> activePlateSet,
  }) {
    final active = r['is_active'] == true;
    final primaryPlate = '${r['plate_number'] ?? ''}';
    final extraPlatesList = (r['plates'] as List? ?? []).whereType<Map>().toList();
    final extraCount = extraPlatesList.length;
    final inLot = activePlateSet.contains(primaryPlate) ||
        extraPlatesList.any((e) => activePlateSet.contains('${e['plate_number'] ?? ''}'));
    final phone = (r['phone'] ?? '').toString().trim();

    return Container(
      margin: const EdgeInsets.only(bottom: 7),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          PlateBadge(plate: primaryPlate),
          if (extraCount > 1)
            Container(
              margin: const EdgeInsets.only(left: 6),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.blue.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.blue.withValues(alpha: 0.45)),
              ),
              child: Text(
                '+${extraCount - 1} Ek Plaka',
                style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: AppColors.blue),
              ),
            ),
          if (inLot)
            Container(
              margin: const EdgeInsets.only(left: 6),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.green.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: AppColors.green.withValues(alpha: 0.5)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: AppColors.green, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'İçeride',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: AppColors.green),
                  ),
                ],
              ),
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${(r['owner_name'] ?? '').toString().trim().isNotEmpty ? r['owner_name'] : 'Sakin'}',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '${phone.isNotEmpty ? phone : 'Telefon yok'}  •  ${active ? 'Otomatik Bariyer Açık' : 'Pasif'}',
                  style: TextStyle(
                    fontSize: 11,
                    color: active ? AppColors.textSecondary : AppColors.red,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Wrap(
            spacing: 4,
            children: [
              OutlinedButton.icon(
                onPressed: () => _openPlatesManager(r),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  foregroundColor: AppColors.blue,
                ),
                icon: const Icon(Icons.directions_car, size: 14),
                label: const Text('İkame / Ek Plaka', style: TextStyle(fontSize: 11)),
              ),
              IconButton(
                tooltip: 'Düzenle',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.edit_outlined, size: 17, color: AppColors.blue),
                onPressed: () => _openResidentForm(existing: r),
              ),
              IconButton(
                tooltip: active ? 'Pasife Al' : 'Aktif Et',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  active ? Icons.pause_circle_outline : Icons.play_circle_outline,
                  size: 18,
                  color: AppColors.amber,
                ),
                onPressed: () => _toggleResident(r),
              ),
              IconButton(
                tooltip: 'Sil',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.delete_outline, size: 18, color: AppColors.red),
                onPressed: () => _deleteResident(r),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSpecialPlatesTab() {
    if (_specialPlates.isEmpty) {
      return Center(
        child: Text(
          'Kara liste veya VIP plaka kaydı yok.',
          style: TextStyle(color: AppColors.textSecondary),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: _specialPlates.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        final item = _specialPlates[i];
        final isBlack = item['list_type'] == 'BLACKLIST';
        final c = isBlack ? AppColors.red : AppColors.green;
        final reason = (item['reason'] ?? '').toString().trim();
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.surfaceAlt,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.withValues(alpha: 0.45)),
          ),
          child: Row(
            children: [
              PlateBadge(plate: '${item['plate_number']}'),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isBlack ? 'KARA LİSTE (Bariyer Engelli)' : 'VIP / BEYAZ LİSTE',
                      style: TextStyle(color: c, fontWeight: FontWeight.w800, fontSize: 12.5),
                    ),
                    if (reason.isNotEmpty)
                      Text(reason, style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Sil',
                icon: Icon(Icons.delete_outline, color: AppColors.red, size: 19),
                onPressed: () async {
                  await context.read<ParkingProvider>().api.delete('/api/admin/special-plates/${item['id']}');
                  await _load();
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ResidencePlateFormDialog extends StatefulWidget {
  final Map<String, dynamic>? existing;
  final List<Map<String, dynamic>> blocks;
  final List<Map<String, dynamic>> groups;
  final int? defaultGroupId;

  const _ResidencePlateFormDialog({
    this.existing,
    this.blocks = const [],
    this.groups = const [],
    this.defaultGroupId,
  });

  @override
  State<_ResidencePlateFormDialog> createState() => _ResidencePlateFormDialogState();
}

class _ResidencePlateFormDialogState extends State<_ResidencePlateFormDialog> {
  late final TextEditingController _plateCtrl;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _phoneCtrl;
  int? _blockId;
  int? _groupId;
  bool _smsAllowed = true;
  String _prefChannel = 'SMS';
  bool _isActive = true;
  bool _saving = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    final ex = widget.existing;
    _plateCtrl = TextEditingController(text: '${ex?['plate_number'] ?? ''}');
    _nameCtrl = TextEditingController(text: '${ex?['owner_name'] ?? ''}');
    _phoneCtrl = TextEditingController(text: '${ex?['phone'] ?? ''}');
    _smsAllowed = ex == null ? true : ex['sms_allowed'] != false;
    _isActive = ex == null ? true : ex['is_active'] == true;
    _prefChannel = '${ex?['preferred_notify_channel'] ?? 'SMS'}'.toUpperCase();
    if (!{'SMS', 'WHATSAPP', 'BOTH'}.contains(_prefChannel)) _prefChannel = 'SMS';

    _groupId = ex != null
        ? (ex['group_id'] != null ? toInt(ex['group_id']) : null)
        : widget.defaultGroupId;
    if (_groupId != null && !widget.groups.any((g) => toInt(g['id']) == _groupId)) {
      _groupId = null;
    }
    if (_groupId != null) {
      final matched = widget.groups.where((g) => toInt(g['id']) == _groupId).firstOrNull;
      if (matched != null && matched['block_id'] != null) {
        _blockId = toInt(matched['block_id']);
      }
    }
  }

  @override
  void dispose() {
    _plateCtrl.dispose();
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_plateCtrl.text.trim().isEmpty) {
      setState(() => _err = 'Plaka zorunludur.');
      return;
    }
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      final api = context.read<ParkingProvider>().api;
      final existing = widget.existing;
      final payload = {
        'plate_number': _plateCtrl.text.trim(),
        'owner_name': _nameCtrl.text.trim(),
        'phone': _phoneCtrl.text.trim(),
        'start_date': existing?['start_date']?.toString() ?? isoDate(DateTime.now()),
        'end_date': existing?['end_date']?.toString() ?? '2099-12-31',
        'is_indefinite': existing != null ? (existing['is_indefinite'] == true) : true,
        'is_active': _isActive,
        'max_concurrent_vehicles': 1,
        'sms_allowed': _smsAllowed,
        'preferred_notify_channel': _prefChannel,
        'group_id': _groupId,
      };
      if (existing == null) {
        await api.post('/api/admin/subscribers', payload);
      } else {
        await api.put('/api/admin/subscribers/${existing['id']}', payload);
      }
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
      title: Text(widget.existing == null ? 'Yeni Daire Plakası Ekle' : 'Daire Plakasını Düzenle'),
      content: SizedBox(
        width: 450,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.blocks.isNotEmpty) ...[
                InputDecorator(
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
                        const DropdownMenuItem<int?>(value: 0, child: Text('Bloksuz')),
                      ],
                      onChanged: (v) {
                        setState(() {
                          _blockId = v;
                          if (_groupId != null) {
                            final ok = widget.groups.any((g) =>
                                toInt(g['id']) == _groupId &&
                                (v == null || (v == 0 ? g['block_id'] == null : toInt(g['block_id']) == v)));
                            if (!ok) _groupId = null;
                          }
                        });
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
              if (widget.groups.isNotEmpty) ...[
                InputDecorator(
                  decoration: const InputDecoration(labelText: 'Daire', isDense: true),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<int?>(
                      isDense: true,
                      isExpanded: true,
                      value: effectiveGroupId,
                      items: [
                        const DropdownMenuItem<int?>(value: null, child: Text('Daire seçiniz (Opsiyonel)')),
                        ...filteredGroups.map(
                          (g) => DropdownMenuItem<int?>(
                            value: toInt(g['id']),
                            child: Text('${g['name']} (${toInt(g['max_concurrent_vehicles'])} araç kotası)'),
                          ),
                        ),
                      ],
                      onChanged: (v) => setState(() => _groupId = v),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
              TextField(
                controller: _plateCtrl,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: 'Plaka *',
                  hintText: '34 ABC 123 veya yabancı (ör. DE M AB 1234)',
                  helperText: 'Türk veya yabancı plaka girebilirsiniz.',
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Sakin Ad Soyad',
                        hintText: 'Örn: Ahmet Yılmaz',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _phoneCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Telefon',
                        hintText: '05XX...',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                value: _isActive,
                contentPadding: EdgeInsets.zero,
                title: const Text('Plaka Aktif (Bariyer Otomatik Açsın)', style: TextStyle(fontSize: 13)),
                onChanged: (v) => setState(() => _isActive = v),
              ),
              SwitchListTile(
                value: _smsAllowed,
                contentPadding: EdgeInsets.zero,
                title: const Text('Acil Duyuru & Site Bildirim İzni', style: TextStyle(fontSize: 13)),
                onChanged: (v) => setState(() => _smsAllowed = v),
              ),
              const SizedBox(height: 6),
              InputDecorator(
                decoration: const InputDecoration(labelText: 'Tercih Edilen Bildirim Kanalı', isDense: true),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isDense: true,
                    isExpanded: true,
                    value: _prefChannel,
                    items: const [
                      DropdownMenuItem(value: 'SMS', child: Text('SMS')),
                      DropdownMenuItem(value: 'WHATSAPP', child: Text('WhatsApp')),
                      DropdownMenuItem(value: 'BOTH', child: Text('SMS + WhatsApp')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _prefChannel = v);
                    },
                  ),
                ),
              ),
              if (_err != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_err!, style: TextStyle(color: AppColors.red, fontSize: 12)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('İptal'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _submit,
          child: Text(_saving ? 'Kaydediliyor...' : 'Kaydet'),
        ),
      ],
    );
  }
}

class _ResidentExtraPlatesDialog extends StatefulWidget {
  final Map<String, dynamic> resident;
  final List<Map<String, dynamic>> initialPlates;

  const _ResidentExtraPlatesDialog({
    required this.resident,
    required this.initialPlates,
  });

  @override
  State<_ResidentExtraPlatesDialog> createState() => _ResidentExtraPlatesDialogState();
}

class _ResidentExtraPlatesDialogState extends State<_ResidentExtraPlatesDialog> {
  final _plateCtrl = TextEditingController();
  final _untilCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  String _pType = 'SUBSTITUTE';
  late List<Map<String, dynamic>> _plates;
  String? _err;

  @override
  void initState() {
    super.initState();
    _plates = List<Map<String, dynamic>>.from(widget.initialPlates);
  }

  @override
  void dispose() {
    _plateCtrl.dispose();
    _untilCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final subId = toInt(widget.resident['id']);
    final fresh = await context.read<ParkingProvider>().api.get('/api/admin/subscribers/$subId/plates');
    if (mounted) {
      setState(() {
        _plates = (fresh as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = context.read<ParkingProvider>().api;
    final subId = toInt(widget.resident['id']);
    return AlertDialog(
      title: Text('Ek & İkame Plakalar — ${widget.resident['owner_name'] ?? ''}'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ..._plates.map((pl) {
                final isPrimary = pl['plate_type'] == 'PRIMARY';
                return Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceAlt,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Row(
                    children: [
                      PlateBadge(plate: '${pl['plate_number']}'),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${pl['plate_type']}${pl['valid_until'] != null ? ' • Bitiş: ${pl['valid_until']}' : ''}',
                          style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                        ),
                      ),
                      if (!isPrimary)
                        IconButton(
                          icon: Icon(Icons.delete_outline, color: AppColors.red, size: 18),
                          onPressed: () async {
                            await api.delete('/api/admin/subscribers/plates/${pl['id']}');
                            await _reload();
                          },
                        ),
                    ],
                  ),
                );
              }),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _plateCtrl,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        labelText: 'Ek Plaka',
                        hintText: '34XYZ99 veya yabancı plaka',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: InputDecorator(
                      decoration: const InputDecoration(labelText: 'Tür', isDense: true),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          isDense: true,
                          isExpanded: true,
                          value: _pType,
                          items: const [
                            DropdownMenuItem(value: 'SUBSTITUTE', child: Text('İkame Araç')),
                            DropdownMenuItem(value: 'SECONDARY', child: Text('2. Araç (Aile)')),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _pType = v);
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _untilCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Bitiş (YYYY-AA-GG)',
                        hintText: 'Opsiyonel',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _noteCtrl,
                      decoration: const InputDecoration(labelText: 'Not'),
                    ),
                  ),
                ],
              ),
              if (_err != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_err!, style: TextStyle(color: AppColors.red, fontSize: 12)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Kapat')),
        ElevatedButton(
          onPressed: () async {
            try {
              await api.post('/api/admin/subscribers/$subId/plates', {
                'plate_number': _plateCtrl.text.trim(),
                'plate_type': _pType,
                if (_untilCtrl.text.trim().isNotEmpty) 'valid_until': _untilCtrl.text.trim(),
                if (_noteCtrl.text.trim().isNotEmpty) 'notes': _noteCtrl.text.trim(),
              });
              _plateCtrl.clear();
              _untilCtrl.clear();
              _noteCtrl.clear();
              setState(() => _err = null);
              await _reload();
            } catch (e) {
              if (mounted) setState(() => _err = '$e');
            }
          },
          child: const Text('Ekle'),
        ),
      ],
    );
  }
}

class _SpecialPlateFormDialog extends StatefulWidget {
  const _SpecialPlateFormDialog();

  @override
  State<_SpecialPlateFormDialog> createState() => _SpecialPlateFormDialogState();
}

class _SpecialPlateFormDialogState extends State<_SpecialPlateFormDialog> {
  final _plateCtrl = TextEditingController();
  final _reasonCtrl = TextEditingController();
  String _listType = 'BLACKLIST';
  bool _saving = false;
  String? _err;

  @override
  void dispose() {
    _plateCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Kara Liste / VIP Plaka Ekle'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _plateCtrl,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'Plaka', hintText: '34XYZ99'),
            ),
            const SizedBox(height: 8),
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Liste Türü', isDense: true),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  isDense: true,
                  isExpanded: true,
                  value: _listType,
                  items: const [
                    DropdownMenuItem(value: 'BLACKLIST', child: Text('KARA LİSTE (Bariyer Engelli)')),
                    DropdownMenuItem(value: 'WHITELIST', child: Text('VIP / BEYAZ LİSTE')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _listType = v);
                  },
                ),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _reasonCtrl,
              decoration: const InputDecoration(labelText: 'Açıklama / Sebep'),
            ),
            if (_err != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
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
          onPressed: _saving
              ? null
              : () async {
                  setState(() {
                    _saving = true;
                    _err = null;
                  });
                  try {
                    await context.read<ParkingProvider>().api.post('/api/admin/special-plates', {
                      'plate_number': _plateCtrl.text.trim(),
                      'list_type': _listType,
                      'reason': _reasonCtrl.text.trim(),
                    });
                    if (context.mounted) Navigator.of(context).pop(true);
                  } catch (e) {
                    if (mounted) {
                      setState(() {
                        _saving = false;
                        _err = '$e';
                      });
                    }
                  }
                },
          child: Text(_saving ? 'Kaydediliyor...' : 'Kaydet'),
        ),
      ],
    );
  }
}
