import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../state/parking_provider.dart';
import '../../widgets/plate_badge.dart';

/// Site / Kurumsal B2B profilleri için bağımsız Blok → Daire / Şirket Havuzu yönetim paneli.
class BlocksPoolsPanel extends StatefulWidget {
  final VoidCallback onClose;
  const BlocksPoolsPanel({super.key, required this.onClose});

  @override
  State<BlocksPoolsPanel> createState() => _BlocksPoolsPanelState();
}

class _BlocksPoolsPanelState extends State<BlocksPoolsPanel> {
  final TextEditingController _groupSearchCtrl = TextEditingController();
  List<Map<String, dynamic>> _blocks = [];
  List<Map<String, dynamic>> _groups = [];
  int? _selectedBlockId; // null = Tümü, 0 = Bloksuz, >0 = site_blocks.id
  bool _loading = true;
  String? _error;
  ParkingProvider? _providerRef;
  int _lastRefreshSeq = 0;

  @override
  void initState() {
    super.initState();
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
    _groupSearchCtrl.dispose();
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
        api.get('/api/blocks'),
        api.get('/api/groups'),
      ]);
      if (!mounted) return;
      _blocks = (res[0] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      _groups = (res[1] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (_selectedBlockId != null &&
          _selectedBlockId != 0 &&
          !_blocks.any((b) => toInt(b['id']) == _selectedBlockId)) {
        _selectedBlockId = null;
      }
    } catch (e) {
      if (mounted) _error = '$e';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openBlockForm([Map<String, dynamic>? existing]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _BlockFormDialog(existing: existing),
    );
    if (saved == true && mounted) {
      await _load();
    }
  }

  Future<void> _openBulkUnitsForm(Map<String, dynamic> block) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _BulkUnitsDialog(block: block),
    );
    if (saved == true && mounted) {
      setState(() => _selectedBlockId = toInt(block['id']));
      await _load();
    }
  }

  Future<void> _deleteBlock(Map<String, dynamic> block) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Blok Kaydını Sil'),
        content: Text(
          '"${block['name']}" bloğunu silmek istiyor musunuz?\n'
          'İçindeki daireler silinmez; "Bloksuz / Bağımsız" listesine taşınır.',
        ),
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
        await context.read<ParkingProvider>().api.delete('/api/blocks/${block['id']}');
        if (_selectedBlockId == toInt(block['id'])) {
          _selectedBlockId = null;
        }
        await _load();
      } catch (e) {
        if (mounted) setState(() => _error = '$e');
      }
    }
  }

  Future<void> _openGroupForm([Map<String, dynamic>? existing, int? defaultBlockId]) async {
    final effectiveDefault = defaultBlockId ??
        (_selectedBlockId != null && _selectedBlockId! > 0 ? _selectedBlockId : null);
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _GroupFormDialog(
        existing: existing,
        blocks: _blocks,
        defaultBlockId: effectiveDefault,
      ),
    );
    if (saved == true && mounted) {
      await _load();
    }
  }

  Future<void> _deleteGroup(Map<String, dynamic> g) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Havuz Grubu Sil'),
        content: Text('"${g['name']}" grubunu silmek istiyor musunuz? Bağlı aboneler bireysel abone olur.'),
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
        await context.read<ParkingProvider>().api.delete('/api/groups/${g['id']}');
        await _load();
      } catch (e) {
        if (mounted) setState(() => _error = '$e');
      }
    }
  }

  Widget _buildBlockTile({
    required String title,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
    String? subtitle,
    double? progress,
    Color? progressColor,
    List<Widget>? actions,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: selected ? AppColors.blue.withValues(alpha: 0.14) : AppColors.surfaceAlt,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? AppColors.blue : AppColors.border,
            width: selected ? 1.4 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 16, color: selected ? AppColors.blue : AppColors.textSecondary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: selected ? AppColors.blue : AppColors.textPrimary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
              ),
            ],
            if (progress != null) ...[
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress.clamp(0.0, 1.0),
                  minHeight: 5,
                  backgroundColor: AppColors.border.withValues(alpha: 0.5),
                  valueColor: AlwaysStoppedAnimation<Color>(progressColor ?? AppColors.green),
                ),
              ),
            ],
            if (actions != null && actions.isNotEmpty) ...[
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: actions,
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isResidence = context.watch<ParkingProvider>().activeEdition == 'RESIDENCE';
    final q = _groupSearchCtrl.text.trim().toLowerCase();
    final unassignedCount = _groups.where((g) => g['block_id'] == null).length;
    final selectedBlock = (_selectedBlockId != null && _selectedBlockId! > 0)
        ? _blocks.where((b) => toInt(b['id']) == _selectedBlockId).firstOrNull
        : null;

    final filteredGroups = _groups.where((g) {
      if (_selectedBlockId == 0 && g['block_id'] != null) return false;
      if (_selectedBlockId != null && _selectedBlockId! > 0 && toInt(g['block_id']) != _selectedBlockId) {
        return false;
      }
      if (q.isNotEmpty) {
        final hay = '${g['name'] ?? ''} ${g['unit_no'] ?? ''} ${g['block_name'] ?? ''} ${g['contact_name'] ?? ''}'
            .toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                Icon(Icons.apartment_outlined, color: AppColors.blue, size: 19),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isResidence ? 'Blok & Daire Yönetimi' : 'Blok & Şirket Havuzu Yönetimi',
                    style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ElevatedButton.icon(
                  onPressed: () => _openBlockForm(),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Yeni Blok', style: TextStyle(fontSize: 12)),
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
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(10),
              child: Text(_error!, style: TextStyle(color: AppColors.red)),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Sol Kolon: Bloklar / Yapılar
                      SizedBox(
                        width: 280,
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border(right: BorderSide(color: AppColors.border)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(12, 10, 10, 6),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        'Bloklar (${_blocks.length})',
                                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                                      ),
                                    ),
                                    TextButton.icon(
                                      onPressed: () => _openBlockForm(),
                                      icon: const Icon(Icons.add_business_outlined, size: 15),
                                      label: const Text('Blok Ekle', style: TextStyle(fontSize: 11.5)),
                                    ),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: ListView(
                                  padding: const EdgeInsets.fromLTRB(10, 2, 10, 12),
                                  children: [
                                    _buildBlockTile(
                                      title: 'Tümü (${_groups.length})',
                                      icon: Icons.apps_outlined,
                                      selected: _selectedBlockId == null,
                                      subtitle: '${_blocks.length} blok • ${_groups.length} havuz',
                                      onTap: () => setState(() => _selectedBlockId = null),
                                    ),
                                    const SizedBox(height: 8),
                                    ..._blocks.map((b) {
                                      final bid = toInt(b['id']);
                                      final unitCount = toInt(b['unit_count']);
                                      final actC = toInt(b['active_count']);
                                      final totalQ = toInt(b['total_quota']);
                                      final ratio = totalQ > 0 ? (actC / totalQ) : 0.0;
                                      final barColor = ratio >= 1.0
                                          ? AppColors.red
                                          : (ratio >= 0.7 ? AppColors.amber : AppColors.green);
                                      final isComm = (b['block_type'] ?? 'RESIDENCE') == 'COMMERCIAL';
                                      return Padding(
                                        padding: const EdgeInsets.only(bottom: 8),
                                        child: _buildBlockTile(
                                          title: '${b['name']}',
                                          icon: isComm ? Icons.business_outlined : Icons.apartment_outlined,
                                          selected: _selectedBlockId == bid,
                                          subtitle: 'Daire: $unitCount  •  İçeride: $actC / $totalQ',
                                          progress: ratio,
                                          progressColor: barColor,
                                          onTap: () => setState(() => _selectedBlockId = bid),
                                          actions: [
                                            IconButton(
                                              tooltip: 'Toplu Daire Oluştur',
                                              constraints: const BoxConstraints(),
                                              padding: const EdgeInsets.all(4),
                                              icon: Icon(Icons.playlist_add, size: 17, color: AppColors.green),
                                              onPressed: () => _openBulkUnitsForm(b),
                                            ),
                                            IconButton(
                                              tooltip: 'Bloğu Düzenle',
                                              constraints: const BoxConstraints(),
                                              padding: const EdgeInsets.all(4),
                                              icon: Icon(Icons.edit_outlined, size: 16, color: AppColors.blue),
                                              onPressed: () => _openBlockForm(b),
                                            ),
                                            IconButton(
                                              tooltip: 'Bloğu Sil',
                                              constraints: const BoxConstraints(),
                                              padding: const EdgeInsets.all(4),
                                              icon: Icon(Icons.delete_outline, size: 16, color: AppColors.red),
                                              onPressed: () => _deleteBlock(b),
                                            ),
                                          ],
                                        ),
                                      );
                                    }),
                                    _buildBlockTile(
                                      title: 'Bloksuz / Bağımsız ($unassignedCount)',
                                      icon: Icons.domain_disabled_outlined,
                                      selected: _selectedBlockId == 0,
                                      subtitle: 'Doğrudan eklenen daire ve kurumsal filolar',
                                      onTap: () => setState(() => _selectedBlockId = 0),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      // Sağ Kolon: Seçili Bloğun Daire / Şirket Havuzları
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                              child: Row(
                                children: [
                                  Expanded(
                                    flex: 2,
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          selectedBlock != null
                                              ? '${selectedBlock['name']} — Birimler (${filteredGroups.length})'
                                              : (_selectedBlockId == 0
                                                  ? 'Bloksuz / Bağımsız Havuzlar (${filteredGroups.length})'
                                                  : 'Tüm Daire & Şirket Havuzları (${filteredGroups.length})'),
                                          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        if (selectedBlock != null)
                                          Text(
                                            'Varsayılan Kota: ${toInt(selectedBlock['default_quota'])} araç • Toplam İçeride: ${toInt(selectedBlock['active_count'])} / ${toInt(selectedBlock['total_quota'])}',
                                            style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
                                          ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  SizedBox(
                                    width: 200,
                                    child: TextField(
                                      controller: _groupSearchCtrl,
                                      onChanged: (_) => setState(() {}),
                                      decoration: InputDecoration(
                                        isDense: true,
                                        hintText: 'Daire / Firma ara...',
                                        prefixIcon: const Icon(Icons.search, size: 16),
                                        suffixIcon: _groupSearchCtrl.text.isNotEmpty
                                            ? IconButton(
                                                icon: const Icon(Icons.clear, size: 15),
                                                onPressed: () {
                                                  _groupSearchCtrl.clear();
                                                  setState(() {});
                                                },
                                              )
                                            : null,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  if (selectedBlock != null) ...[
                                    OutlinedButton.icon(
                                      onPressed: () => _openBulkUnitsForm(selectedBlock),
                                      icon: const Icon(Icons.playlist_add, size: 16),
                                      label: const Text('Toplu Daire', style: TextStyle(fontSize: 12)),
                                    ),
                                    const SizedBox(width: 6),
                                  ],
                                  ElevatedButton.icon(
                                    onPressed: () => _openGroupForm(),
                                    icon: const Icon(Icons.add, size: 16),
                                    label: const Text('Yeni Daire / Şirket', style: TextStyle(fontSize: 12)),
                                  ),
                                ],
                              ),
                            ),
                            const Divider(height: 1),
                            Expanded(
                              child: filteredGroups.isEmpty
                                  ? Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            selectedBlock != null
                                                ? '"${selectedBlock['name']}" içinde henüz daire kaydı yok.\n"Toplu Daire" ile 1..20 arası tek tıkla oluşturabilir veya tekli ekleyebilirsiniz.'
                                                : 'Eşleşen daire veya şirket havuz grubu bulunamadı.',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(color: AppColors.textSecondary),
                                          ),
                                          if (selectedBlock != null) ...[
                                            const SizedBox(height: 12),
                                            Wrap(
                                              spacing: 8,
                                              children: [
                                                ElevatedButton.icon(
                                                  onPressed: () => _openBulkUnitsForm(selectedBlock),
                                                  icon: const Icon(Icons.playlist_add, size: 16),
                                                  label: const Text('Toplu Daire Oluştur'),
                                                ),
                                                OutlinedButton.icon(
                                                  onPressed: () => _openGroupForm(null, toInt(selectedBlock['id'])),
                                                  icon: const Icon(Icons.add, size: 16),
                                                  label: const Text('Tekli Daire Ekle'),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ],
                                      ),
                                    )
                                  : ListView.separated(
                                      padding: const EdgeInsets.all(12),
                                      itemCount: filteredGroups.length,
                                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                                      itemBuilder: (_, i) {
                                        final g = filteredGroups[i];
                                        final isRes = (g['group_type'] ?? 'CORPORATE') == 'RESIDENCE_UNIT';
                                        final maxC = toInt(g['max_concurrent_vehicles']) <= 0
                                            ? 1
                                            : toInt(g['max_concurrent_vehicles']);
                                        final actC = toInt(g['active_count']);
                                        final full = actC >= maxC;
                                        final occColor =
                                            full ? AppColors.red : (actC > 0 ? AppColors.amber : AppColors.green);
                                        final policy = (g['overflow_policy'] ?? 'HOURLY_TARIFF') == 'BLOCK_ENTRY'
                                            ? 'Kota Dolunca Bariyeri Açma'
                                            : 'Kota Dolunca Geçişe İzin Ver';
                                        final activePlates =
                                            (g['active_plates'] as List? ?? []).whereType<Map>().toList();
                                        final blockName = (g['block_name'] ?? '').toString();

                                        return Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: AppColors.surfaceAlt,
                                            borderRadius: BorderRadius.circular(10),
                                            border: Border.all(color: AppColors.border),
                                          ),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                                    decoration: BoxDecoration(
                                                      color: (isRes ? AppColors.green : AppColors.blue)
                                                          .withValues(alpha: 0.16),
                                                      borderRadius: BorderRadius.circular(6),
                                                      border: Border.all(
                                                        color: (isRes ? AppColors.green : AppColors.blue)
                                                            .withValues(alpha: 0.5),
                                                      ),
                                                    ),
                                                    child: Text(
                                                      isRes ? 'DAİRE / KONUT' : 'KURUMSAL FİLO',
                                                      style: TextStyle(
                                                        color: isRes ? AppColors.green : AppColors.blue,
                                                        fontSize: 10.5,
                                                        fontWeight: FontWeight.w800,
                                                      ),
                                                    ),
                                                  ),
                                                  if (blockName.isNotEmpty) ...[
                                                    const SizedBox(width: 6),
                                                    Container(
                                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                      decoration: BoxDecoration(
                                                        color: AppColors.blue.withValues(alpha: 0.10),
                                                        borderRadius: BorderRadius.circular(5),
                                                        border: Border.all(
                                                          color: AppColors.blue.withValues(alpha: 0.35),
                                                        ),
                                                      ),
                                                      child: Text(
                                                        blockName,
                                                        style: TextStyle(
                                                          color: AppColors.blue,
                                                          fontSize: 10.5,
                                                          fontWeight: FontWeight.w700,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                  const SizedBox(width: 8),
                                                  Expanded(
                                                    child: Text(
                                                      '${g['name']}',
                                                      style: const TextStyle(
                                                        fontSize: 14,
                                                        fontWeight: FontWeight.w800,
                                                      ),
                                                      overflow: TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                                    decoration: BoxDecoration(
                                                      color: occColor.withValues(alpha: 0.14),
                                                      borderRadius: BorderRadius.circular(8),
                                                      border: Border.all(color: occColor.withValues(alpha: 0.6)),
                                                    ),
                                                    child: Text(
                                                      'İçeride: $actC / $maxC',
                                                      style: TextStyle(
                                                        color: occColor,
                                                        fontSize: 11.5,
                                                        fontWeight: FontWeight.w800,
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  IconButton(
                                                    tooltip: 'Grubu Düzenle',
                                                    icon: Icon(Icons.edit_outlined, size: 17, color: AppColors.blue),
                                                    onPressed: () => _openGroupForm(g),
                                                  ),
                                                  IconButton(
                                                    tooltip: 'Grubu Sil',
                                                    icon: Icon(Icons.delete_outline, size: 17, color: AppColors.red),
                                                    onPressed: () => _deleteGroup(g),
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 6),
                                              Text(
                                                'Üye Sayısı: ${toInt(g['member_count'])}  •  Taşma Kuralı: $policy'
                                                '${(g['contact_name'] ?? '').toString().isNotEmpty ? '  •  Yetkili: ${g['contact_name']}' : ''}',
                                                style: TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
                                              ),
                                              const SizedBox(height: 8),
                                              Wrap(
                                                spacing: 6,
                                                runSpacing: 6,
                                                crossAxisAlignment: WrapCrossAlignment.center,
                                                children: [
                                                  Text(
                                                    'Şu An İçeride:',
                                                    style: TextStyle(
                                                      fontSize: 11.5,
                                                      fontWeight: FontWeight.w700,
                                                      color: AppColors.textSecondary,
                                                    ),
                                                  ),
                                                  if (activePlates.isEmpty)
                                                    Text(
                                                      'İçeride aktif grup aracı yok',
                                                      style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                                                    )
                                                  else
                                                    ...activePlates
                                                        .map((ap) => PlateBadge(plate: '${ap['plate_number'] ?? ''}')),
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
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _GroupFormDialog extends StatefulWidget {
  final Map<String, dynamic>? existing;
  final List<Map<String, dynamic>> blocks;
  final int? defaultBlockId;
  const _GroupFormDialog({
    this.existing,
    this.blocks = const [],
    this.defaultBlockId,
  });

  @override
  State<_GroupFormDialog> createState() => _GroupFormDialogState();
}

class _GroupFormDialogState extends State<_GroupFormDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _unitNoCtrl;
  late final TextEditingController _maxCtrl;
  late final TextEditingController _contactCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _taxCtrl;
  int? _blockId;
  String _groupType = 'CORPORATE';
  String _overflowPolicy = 'HOURLY_TARIFF';
  bool _saving = false;
  bool _manualNameEdited = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    final ex = widget.existing;
    _nameCtrl = TextEditingController(text: '${ex?['name'] ?? ''}');
    _unitNoCtrl = TextEditingController(text: '${ex?['unit_no'] ?? ''}');
    _blockId = ex != null
        ? (ex['block_id'] != null ? toInt(ex['block_id']) : null)
        : widget.defaultBlockId;
    if (_blockId != null && !widget.blocks.any((b) => toInt(b['id']) == _blockId)) {
      _blockId = null;
    }

    final initBlock = _blockId != null
        ? widget.blocks.where((b) => toInt(b['id']) == _blockId).firstOrNull
        : null;

    _maxCtrl = TextEditingController(
      text: '${ex?['max_concurrent_vehicles'] ?? initBlock?['default_quota'] ?? 1}',
    );
    _contactCtrl = TextEditingController(text: '${ex?['contact_name'] ?? ''}');
    _phoneCtrl = TextEditingController(text: '${ex?['contact_phone'] ?? ''}');
    _taxCtrl = TextEditingController(text: '${ex?['tax_id'] ?? ''}');

    if (ex != null) {
      _groupType = '${ex['group_type'] ?? 'CORPORATE'}';
      _overflowPolicy = '${ex['overflow_policy'] ?? 'HOURLY_TARIFF'}';
      _manualNameEdited = true;
    } else if (initBlock != null) {
      _groupType = (initBlock['block_type'] ?? 'RESIDENCE') == 'RESIDENCE'
          ? 'RESIDENCE_UNIT'
          : 'CORPORATE';
      _overflowPolicy = '${initBlock['default_overflow_policy'] ?? 'HOURLY_TARIFF'}';
    }
    if (!{'RESIDENCE_UNIT', 'CORPORATE'}.contains(_groupType)) _groupType = 'CORPORATE';
    if (!{'HOURLY_TARIFF', 'BLOCK_ENTRY'}.contains(_overflowPolicy)) _overflowPolicy = 'HOURLY_TARIFF';
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _unitNoCtrl.dispose();
    _maxCtrl.dispose();
    _contactCtrl.dispose();
    _phoneCtrl.dispose();
    _taxCtrl.dispose();
    super.dispose();
  }

  void _syncComposedName() {
    if (_manualNameEdited || _blockId == null) return;
    final b = widget.blocks.where((e) => toInt(e['id']) == _blockId).firstOrNull;
    final u = _unitNoCtrl.text.trim();
    if (b != null && u.isNotEmpty) {
      _nameCtrl.text = '${b['name']} - $u';
    }
  }

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      final api = context.read<ParkingProvider>().api;
      final unitNo = _unitNoCtrl.text.trim();
      final payload = {
        'block_id': _blockId,
        'unit_no': unitNo.isEmpty ? null : unitNo,
        'name': _nameCtrl.text.trim(),
        'group_type': _groupType,
        'max_concurrent_vehicles': int.tryParse(_maxCtrl.text.trim()) ?? 1,
        'overflow_policy': _overflowPolicy,
        'contact_name': _contactCtrl.text.trim().isEmpty ? null : _contactCtrl.text.trim(),
        'contact_phone': _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
        'tax_id': _taxCtrl.text.trim().isEmpty ? null : _taxCtrl.text.trim(),
        'is_active': true,
      };
      if (widget.existing == null) {
        await api.post('/api/groups', payload);
      } else {
        await api.put('/api/groups/${widget.existing!['id']}', payload);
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
    return AlertDialog(
      title: Text(widget.existing == null ? 'Yeni Daire / Havuz Grubu' : 'Daire / Havuz Grubu Düzenle'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.blocks.isNotEmpty) ...[
                InputDecorator(
                  decoration: const InputDecoration(labelText: 'Bağlı Olduğu Blok (Opsiyonel)', isDense: true),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<int?>(
                      isDense: true,
                      isExpanded: true,
                      value: _blockId,
                      items: [
                        const DropdownMenuItem<int?>(
                          value: null,
                          child: Text('Bloksuz / Bağımsız (Şirket veya Özel)'),
                        ),
                        ...widget.blocks.map(
                          (b) => DropdownMenuItem<int?>(
                            value: toInt(b['id']),
                            child: Text('${b['name']}'),
                          ),
                        ),
                      ],
                      onChanged: (v) {
                        setState(() {
                          _blockId = v;
                          if (widget.existing == null && v != null) {
                            final b = widget.blocks.where((e) => toInt(e['id']) == v).firstOrNull;
                            if (b != null) {
                              _groupType = (b['block_type'] ?? 'RESIDENCE') == 'RESIDENCE'
                                  ? 'RESIDENCE_UNIT'
                                  : 'CORPORATE';
                              _maxCtrl.text = '${toInt(b['default_quota']) > 0 ? toInt(b['default_quota']) : 1}';
                              _overflowPolicy = '${b['default_overflow_policy'] ?? 'HOURLY_TARIFF'}';
                            }
                          }
                          _syncComposedName();
                        });
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
              if (_blockId != null) ...[
                TextField(
                  controller: _unitNoCtrl,
                  onChanged: (_) => _syncComposedName(),
                  decoration: const InputDecoration(
                    labelText: 'Daire / Ofis No *',
                    hintText: 'Örn: Daire 14 veya Kat 3 No 5',
                  ),
                ),
                const SizedBox(height: 8),
              ],
              TextField(
                controller: _nameCtrl,
                onChanged: (_) => _manualNameEdited = true,
                decoration: InputDecoration(
                  labelText: _blockId != null ? 'Tam Ad (Boşsa Blok + Daire birleşir)' : 'Grup / Şirket Adı *',
                  hintText: 'Örn: A Blok - Daire 14 veya ABC Teknoloji A.Ş.',
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: InputDecorator(
                      decoration: const InputDecoration(labelText: 'Grup Tipi', isDense: true),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          isDense: true,
                          isExpanded: true,
                          value: _groupType,
                          items: const [
                            DropdownMenuItem(value: 'CORPORATE', child: Text('Kurumsal B2B')),
                            DropdownMenuItem(value: 'RESIDENCE_UNIT', child: Text('Site / Daire')),
                          ],
                          onChanged: (v) => setState(() => _groupType = v ?? 'CORPORATE'),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 140,
                    child: TextField(
                      controller: _maxCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'İçeride Kota *'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              InputDecorator(
                decoration: const InputDecoration(labelText: 'Kota Doluysa Taşma Kuralı', isDense: true),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isDense: true,
                    isExpanded: true,
                    value: _overflowPolicy,
                    items: const [
                      DropdownMenuItem(value: 'HOURLY_TARIFF', child: Text('Geçişe İzin Ver (Uyarı ile)')),
                      DropdownMenuItem(value: 'BLOCK_ENTRY', child: Text('Bariyeri Açma (Uyarı Ver)')),
                    ],
                    onChanged: (v) => setState(() => _overflowPolicy = v ?? 'HOURLY_TARIFF'),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _contactCtrl,
                      decoration: const InputDecoration(labelText: 'Yetkili Adı'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _phoneCtrl,
                      decoration: const InputDecoration(labelText: 'Telefon'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _taxCtrl,
                maxLength: 11,
                decoration: const InputDecoration(labelText: 'TCKN / VKN (Opsiyonel)', counterText: ''),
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

class _BlockFormDialog extends StatefulWidget {
  final Map<String, dynamic>? existing;
  const _BlockFormDialog({this.existing});

  @override
  State<_BlockFormDialog> createState() => _BlockFormDialogState();
}

class _BlockFormDialogState extends State<_BlockFormDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _quotaCtrl;
  late final TextEditingController _sortCtrl;
  String _blockType = 'RESIDENCE';
  String _overflowPolicy = 'HOURLY_TARIFF';
  bool _saving = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    final ex = widget.existing;
    _nameCtrl = TextEditingController(text: '${ex?['name'] ?? ''}');
    _quotaCtrl = TextEditingController(text: '${ex?['default_quota'] ?? 2}');
    _sortCtrl = TextEditingController(text: '${ex?['sort_order'] ?? 0}');
    _blockType = '${ex?['block_type'] ?? 'RESIDENCE'}';
    if (!{'RESIDENCE', 'COMMERCIAL'}.contains(_blockType)) _blockType = 'RESIDENCE';
    _overflowPolicy = '${ex?['default_overflow_policy'] ?? 'HOURLY_TARIFF'}';
    if (!{'HOURLY_TARIFF', 'BLOCK_ENTRY'}.contains(_overflowPolicy)) {
      _overflowPolicy = 'HOURLY_TARIFF';
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _quotaCtrl.dispose();
    _sortCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      final api = context.read<ParkingProvider>().api;
      final payload = {
        'name': _nameCtrl.text.trim(),
        'block_type': _blockType,
        'default_quota': int.tryParse(_quotaCtrl.text.trim()) ?? 2,
        'default_overflow_policy': _overflowPolicy,
        'sort_order': int.tryParse(_sortCtrl.text.trim()) ?? 0,
        'is_active': true,
      };
      if (widget.existing == null) {
        await api.post('/api/blocks', payload);
      } else {
        await api.put('/api/blocks/${widget.existing!['id']}', payload);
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
    return AlertDialog(
      title: Text(widget.existing == null ? 'Yeni Blok Tanımla' : 'Blok Düzenle'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: 'Blok Adı *',
                hintText: 'Örn: A Blok, B Blok veya Plaza Kuzey Kule',
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Blok Tipi', isDense: true),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        isDense: true,
                        isExpanded: true,
                        value: _blockType,
                        items: const [
                          DropdownMenuItem(value: 'RESIDENCE', child: Text('Konut Bloğu')),
                          DropdownMenuItem(value: 'COMMERCIAL', child: Text('Ticari / Ofis Bloğu')),
                        ],
                        onChanged: (v) => setState(() => _blockType = v ?? 'RESIDENCE'),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 130,
                  child: TextField(
                    controller: _quotaCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Varsayılan Kota'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Varsayılan Taşma Kuralı', isDense: true),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        isDense: true,
                        isExpanded: true,
                        value: _overflowPolicy,
                        items: const [
                          DropdownMenuItem(value: 'HOURLY_TARIFF', child: Text('Geçişe İzin Ver (Uyarı ile)')),
                          DropdownMenuItem(value: 'BLOCK_ENTRY', child: Text('Bariyeri Açma (Uyarı Ver)')),
                        ],
                        onChanged: (v) => setState(() => _overflowPolicy = v ?? 'HOURLY_TARIFF'),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 90,
                  child: TextField(
                    controller: _sortCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Sıra No'),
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
          child: Text(_saving ? 'Kaydediliyor...' : 'Kaydet'),
        ),
      ],
    );
  }
}

class _BulkUnitsDialog extends StatefulWidget {
  final Map<String, dynamic> block;
  const _BulkUnitsDialog({required this.block});

  @override
  State<_BulkUnitsDialog> createState() => _BulkUnitsDialogState();
}

class _BulkUnitsDialogState extends State<_BulkUnitsDialog> {
  late final TextEditingController _prefixCtrl;
  late final TextEditingController _startCtrl;
  late final TextEditingController _endCtrl;
  late final TextEditingController _quotaCtrl;
  String _overflowPolicy = 'HOURLY_TARIFF';
  bool _saving = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    final isComm = (widget.block['block_type'] ?? 'RESIDENCE') == 'COMMERCIAL';
    _prefixCtrl = TextEditingController(text: isComm ? 'Ofis ' : 'Daire ');
    _startCtrl = TextEditingController(text: '1');
    _endCtrl = TextEditingController(text: '20');
    _quotaCtrl = TextEditingController(text: '${widget.block['default_quota'] ?? 2}');
    _overflowPolicy = '${widget.block['default_overflow_policy'] ?? 'HOURLY_TARIFF'}';
    if (!{'HOURLY_TARIFF', 'BLOCK_ENTRY'}.contains(_overflowPolicy)) {
      _overflowPolicy = 'HOURLY_TARIFF';
    }
  }

  @override
  void dispose() {
    _prefixCtrl.dispose();
    _startCtrl.dispose();
    _endCtrl.dispose();
    _quotaCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      final api = context.read<ParkingProvider>().api;
      final startNo = int.tryParse(_startCtrl.text.trim()) ?? 1;
      final endNo = int.tryParse(_endCtrl.text.trim()) ?? 1;
      await api.post('/api/blocks/${widget.block['id']}/bulk-units', {
        'prefix': _prefixCtrl.text,
        'start_no': startNo,
        'end_no': endNo,
        'max_concurrent_vehicles': int.tryParse(_quotaCtrl.text.trim()) ?? 2,
        'overflow_policy': _overflowPolicy,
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
    final s = int.tryParse(_startCtrl.text.trim()) ?? 1;
    final e = int.tryParse(_endCtrl.text.trim()) ?? 1;
    final count = e >= s ? (e - s + 1) : 0;
    final prefix = _prefixCtrl.text;

    return AlertDialog(
      title: Text('${widget.block['name']} — Toplu Daire / Ofis Oluştur'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _prefixCtrl,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Önek',
                      hintText: 'Daire  veya  Ofis ',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _startCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(labelText: 'Başlangıç'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _endCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(labelText: 'Bitiş'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                SizedBox(
                  width: 130,
                  child: TextField(
                    controller: _quotaCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Daire Başına Kota'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Taşma Kuralı', isDense: true),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        isDense: true,
                        isExpanded: true,
                        value: _overflowPolicy,
                        items: const [
                          DropdownMenuItem(value: 'HOURLY_TARIFF', child: Text('Geçişe İzin Ver (Uyarı ile)')),
                          DropdownMenuItem(value: 'BLOCK_ENTRY', child: Text('Bariyeri Açma (Uyarı Ver)')),
                        ],
                        onChanged: (v) => setState(() => _overflowPolicy = v ?? 'HOURLY_TARIFF'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.surfaceAlt,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.border),
              ),
              child: Text(
                count > 0
                    ? 'Önizleme ($count adet): "${widget.block['name']} - $prefix$s" ... "${widget.block['name']} - $prefix$e"\nMevcut aynı isimli kayıtlar otomatik atlanır.'
                    : 'Geçersiz aralık (Bitiş >= Başlangıç olmalıdır).',
                style: TextStyle(fontSize: 11.5, color: count > 0 ? AppColors.textSecondary : AppColors.red),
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
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('İptal'),
        ),
        ElevatedButton.icon(
          onPressed: (_saving || count <= 0 || count > 500) ? null : _submit,
          icon: const Icon(Icons.playlist_add_check, size: 17),
          label: Text(_saving ? 'Oluşturuluyor...' : '$count Adet Oluştur'),
        ),
      ],
    );
  }
}
