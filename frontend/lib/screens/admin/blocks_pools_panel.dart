import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../state/parking_provider.dart';
import '../../widgets/expandable_panel_modal.dart';
import '../../widgets/plate_badge.dart';

/// Site / Kurumsal B2B profilleri için bağımsız Blok → Daire / Şirket Havuzu yönetim paneli.
class BlocksPoolsPanel extends StatefulWidget {
  final VoidCallback onClose;
  final bool isExpandedModal;
  final int? initialSelectedBlockId;
  const BlocksPoolsPanel({
    super.key,
    required this.onClose,
    this.isExpandedModal = false,
    this.initialSelectedBlockId,
  });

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
  double _leftPaneWidth = 270.0;
  bool _draggingDivider = false;
  bool _hoveringDivider = false;

  @override
  void initState() {
    super.initState();
    _selectedBlockId = widget.initialSelectedBlockId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _openExpandedModal() async {
    await showExpandedPanelModal<void>(
      context: context,
      provider: context.read<ParkingProvider>(),
      builder: (dlgCtx) => BlocksPoolsPanel(
        isExpandedModal: true,
        initialSelectedBlockId: _selectedBlockId,
        onClose: () => Navigator.of(dlgCtx).pop(),
      ),
    );
    if (mounted) {
      await _load();
    }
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

  Future<void> _toggleGroupActive(Map<String, dynamic> g) async {
    final currentlyActive = g['is_active'] != false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(currentlyActive ? 'Şirket / Birim Askıya Alınsın mı?' : 'Şirket / Birim Aktifleştirilsin mi?'),
        content: Text(
          currentlyActive
              ? '"${g['name']}" ve bağlı tüm plakalar (${toInt(g['member_count'])} araç) tek tıkla pasife alınacak.'
              : '"${g['name']}" ve bağlı tüm plakalar (${toInt(g['member_count'])} araç) yeniden aktif edilecek.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Vazgeç')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: currentlyActive ? AppColors.amber : AppColors.green,
              foregroundColor: currentlyActive ? Colors.black : Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(currentlyActive ? 'Askıya Al' : 'Aktifleştir'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      try {
        await context.read<ParkingProvider>().api.post(
          '/api/groups/${g['id']}/toggle-active',
          {'is_active': !currentlyActive},
        );
        await _load();
      } catch (e) {
        if (mounted) setState(() => _error = '$e');
      }
    }
  }

  Future<void> _openBulkGroupPlates(Map<String, dynamic> g) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _BulkGroupPlatesDialog(group: g),
    );
    if (saved == true && mounted) {
      await _load();
    }
  }

  Future<void> _openGroupMembers(Map<String, dynamic> g) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _GroupMembersDialog(group: g),
    );
    if (mounted) {
      await _load();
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
        final qNorm = normalizeInput(q);
        final members = (g['members'] as List? ?? []).whereType<Map>();
        final memberText = members.map((m) {
          final extras = (m['extra_plates'] as List? ?? [])
              .whereType<Map>()
              .map((ep) => '${ep['plate_number'] ?? ''} ${ep['plate_display'] ?? ''}')
              .join(' ');
          return '${m['plate_number'] ?? ''} ${m['plate_display'] ?? ''} ${m['owner_name'] ?? ''} $extras';
        }).join(' ');
        final hay =
            '${g['name'] ?? ''} ${g['unit_no'] ?? ''} ${g['block_name'] ?? ''} ${g['contact_name'] ?? ''} $memberText'
                .toLowerCase();
        final hayNorm = normalizeInput(hay);
        if (!hay.contains(q) && (qNorm.isEmpty || !hayNorm.contains(qNorm))) return false;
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
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  ),
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Yeni Blok', style: TextStyle(fontSize: 12)),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Yenile',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.refresh, size: 18),
                  onPressed: _load,
                ),
                if (!widget.isExpandedModal)
                  IconButton(
                    tooltip: 'Geniş Görünüm',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.open_in_full, size: 18),
                    onPressed: _openExpandedModal,
                  ),
                IconButton(
                  tooltip: widget.isExpandedModal ? 'Tam Görünümden Çık' : 'Kapat',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(widget.isExpandedModal ? Icons.close_fullscreen : Icons.close, size: 19),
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
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final maxW = constraints.maxWidth;
                      final isCompact = maxW < 720;
                      if (isCompact) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildCompactBlocksBar(unassignedCount),
                            Expanded(
                              child: _buildGroupsPane(
                                selectedBlock: selectedBlock,
                                filteredGroups: filteredGroups,
                                paneWidth: maxW,
                              ),
                            ),
                          ],
                        );
                      }

                      final maxLeftW = math.max(220.0, math.min(440.0, maxW * 0.42));
                      final leftW = _leftPaneWidth.clamp(200.0, maxLeftW);
                      final rightW = math.max(260.0, maxW - leftW - 10.0);
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: leftW,
                            child: _buildBlocksSidebar(unassignedCount),
                          ),
                          Tooltip(
                            message: 'Sürükleyerek genişliği ayarla',
                            child: MouseRegion(
                              cursor: SystemMouseCursors.resizeColumn,
                              onEnter: (_) => setState(() => _hoveringDivider = true),
                              onExit: (_) => setState(() => _hoveringDivider = false),
                              child: GestureDetector(
                                key: const Key('blocks_pools_split_divider'),
                                behavior: HitTestBehavior.opaque,
                                onHorizontalDragStart: (_) => setState(() => _draggingDivider = true),
                                onHorizontalDragEnd: (_) => setState(() => _draggingDivider = false),
                                onHorizontalDragCancel: () => setState(() => _draggingDivider = false),
                                onHorizontalDragUpdate: (details) {
                                  setState(() {
                                    _leftPaneWidth = (_leftPaneWidth + details.delta.dx).clamp(200.0, maxLeftW);
                                  });
                                },
                                child: SizedBox(
                                  width: 10,
                                  child: Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      Container(width: 1, color: AppColors.border),
                                      AnimatedContainer(
                                        duration: const Duration(milliseconds: 120),
                                        width: (_draggingDivider || _hoveringDivider) ? 4 : 3,
                                        height: 36,
                                        decoration: BoxDecoration(
                                          color: (_draggingDivider || _hoveringDivider)
                                              ? AppColors.blue
                                              : AppColors.border,
                                          borderRadius: BorderRadius.circular(3),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Expanded(
                            child: _buildGroupsPane(
                              selectedBlock: selectedBlock,
                              filteredGroups: filteredGroups,
                              paneWidth: rightW,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildBlockCards(int unassignedCount) {
    return [
      _buildBlockTile(
        title: 'Tümü (${_groups.length})',
        icon: Icons.apps_outlined,
        selected: _selectedBlockId == null,
        subtitle: '${_blocks.length} blok • ${_groups.length} havuz',
        onTap: () => setState(() => _selectedBlockId = null),
      ),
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
        return _buildBlockTile(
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
        );
      }),
      _buildBlockTile(
        title: 'Bloksuz / Bağımsız ($unassignedCount)',
        icon: Icons.domain_disabled_outlined,
        selected: _selectedBlockId == 0,
        subtitle: 'Doğrudan eklenen daire ve kurumsal filolar',
        onTap: () => setState(() => _selectedBlockId = 0),
      ),
    ];
  }

  Widget _buildBlocksHeaderRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 10, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Bloklar (${_blocks.length})',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton.icon(
            onPressed: () => _openBlockForm(),
            icon: const Icon(Icons.add_business_outlined, size: 15),
            label: const Text('Blok Ekle', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
    );
  }

  Widget _buildBlocksSidebar(int unassignedCount) {
    final cards = _buildBlockCards(unassignedCount);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildBlocksHeaderRow(),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(10, 2, 10, 12),
            itemCount: cards.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, i) => cards[i],
          ),
        ),
      ],
    );
  }

  Widget _buildCompactBlocksBar(int unassignedCount) {
    final cards = _buildBlockCards(unassignedCount);
    return Container(
      decoration: BoxDecoration(
        color: AppColors.bg.withValues(alpha: 0.45),
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildBlocksHeaderRow(),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < cards.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 170, maxWidth: 225),
                      child: cards[i],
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

  Widget _buildGroupsPane({
    required Map<String, dynamic>? selectedBlock,
    required List<Map<String, dynamic>> filteredGroups,
    required double paneWidth,
  }) {
    final useTwoColumns = paneWidth >= 780;
    final searchMaxW = math.min(240.0, math.max(150.0, paneWidth - 24));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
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
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    'Varsayılan Kota: ${toInt(selectedBlock['default_quota'])} araç • Toplam İçeride: ${toInt(selectedBlock['active_count'])} / ${toInt(selectedBlock['total_quota'])}',
                    style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(minWidth: 150, maxWidth: searchMaxW),
                    child: TextField(
                      controller: _groupSearchCtrl,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Daire / Firma / Plaka ara...',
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
                  if (selectedBlock != null)
                    OutlinedButton.icon(
                      onPressed: () => _openBulkUnitsForm(selectedBlock),
                      icon: const Icon(Icons.playlist_add, size: 16),
                      label: const Text('Toplu Daire', style: TextStyle(fontSize: 12)),
                    ),
                  ElevatedButton.icon(
                    onPressed: () => _openGroupForm(),
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('Yeni Daire / Şirket', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: filteredGroups.isEmpty
              ? Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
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
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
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
                  ),
                )
              : useTwoColumns
                  ? ListView.separated(
                      padding: const EdgeInsets.all(12),
                      itemCount: (filteredGroups.length + 1) ~/ 2,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (_, rowIdx) {
                        final firstIdx = rowIdx * 2;
                        final secondIdx = firstIdx + 1;
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: _buildGroupCard(filteredGroups[firstIdx])),
                            const SizedBox(width: 10),
                            Expanded(
                              child: secondIdx < filteredGroups.length
                                  ? _buildGroupCard(filteredGroups[secondIdx])
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        );
                      },
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(12),
                      itemCount: filteredGroups.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (_, i) => _buildGroupCard(filteredGroups[i]),
                    ),
        ),
      ],
    );
  }

  Widget _buildGroupCard(Map<String, dynamic> g) {
    final isRes = (g['group_type'] ?? 'CORPORATE') == 'RESIDENCE_UNIT';
    final grpActive = g['is_active'] != false;
    final maxC = math.max(0, toInt(g['max_concurrent_vehicles']));
    final actC = toInt(g['active_count']);
    final occColor = maxC == 0
        ? (actC > 0 ? AppColors.red : AppColors.textSecondary)
        : (actC >= maxC ? AppColors.red : (actC > 0 ? AppColors.amber : AppColors.green));
    final policy = (g['overflow_policy'] ?? 'HOURLY_TARIFF') == 'BLOCK_ENTRY'
        ? 'Kota Dolunca Bariyeri Açma'
        : 'Kota Dolunca Geçişe İzin Ver';
    final activePlates = (g['active_plates'] as List? ?? []).whereType<Map>().toList();
    final members = (g['members'] as List? ?? []).whereType<Map>().toList();
    final inLotSet = activePlates
        .map((ap) => '${ap['plate_number'] ?? ''}'.trim())
        .where((s) => s.isNotEmpty)
        .toSet();
    final List<Map<String, dynamic>> definedPlates = [];
    final seenPlates = <String>{};
    for (final m in members) {
      final p = '${m['plate_number'] ?? ''}'.trim();
      final owner = '${m['owner_name'] ?? ''}'.trim();
      final mActive = m['is_active'] != false;
      if (p.isNotEmpty && seenPlates.add(p)) {
        definedPlates.add({
          'plate_number': p,
          'owner_name': owner,
          'is_active': mActive,
          'is_foreign_plate': m['is_foreign_plate'] == true,
          'is_extra': false,
        });
      }
      final extras = (m['extra_plates'] as List? ?? []).whereType<Map>();
      for (final ep in extras) {
        final epPlate = '${ep['plate_number'] ?? ''}'.trim();
        if (epPlate.isNotEmpty && seenPlates.add(epPlate)) {
          definedPlates.add({
            'plate_number': epPlate,
            'owner_name': owner,
            'is_active': mActive && (ep['is_active'] != false),
            'is_foreign_plate': ep['is_foreign_plate'] == true,
            'is_extra': true,
          });
        }
      }
    }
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
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: (isRes ? AppColors.green : AppColors.blue).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: (isRes ? AppColors.green : AppColors.blue).withValues(alpha: 0.5),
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
                    if (!grpActive)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.red.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(color: AppColors.red.withValues(alpha: 0.55)),
                        ),
                        child: Text(
                          'ASKIYA ALINDI',
                          style: TextStyle(
                            color: AppColors.red,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    if (blockName.isNotEmpty)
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
                    Text(
                      '${g['name']}',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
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
                  const SizedBox(width: 2),
                  IconButton(
                    tooltip: 'Grubu Düzenle',
                    constraints: const BoxConstraints(),
                    padding: const EdgeInsets.all(4),
                    icon: Icon(Icons.edit_outlined, size: 17, color: AppColors.blue),
                    onPressed: () => _openGroupForm(g),
                  ),
                  IconButton(
                    tooltip: 'Grubu Sil',
                    constraints: const BoxConstraints(),
                    padding: const EdgeInsets.all(4),
                    icon: Icon(Icons.delete_outline, size: 17, color: AppColors.red),
                    onPressed: () => _deleteGroup(g),
                  ),
                ],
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
                'Tanımlı Plakalar:',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textSecondary,
                ),
              ),
              if (definedPlates.isEmpty)
                Text(
                  'Henüz tanımlı plaka yok',
                  style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                )
              else
                ...definedPlates.map((dp) {
                  final plate = '${dp['plate_number'] ?? ''}';
                  final isActivePlate = dp['is_active'] != false;
                  final inLot = inLotSet.contains(plate);
                  final owner = '${dp['owner_name'] ?? ''}'.trim();
                  final isExtra = dp['is_extra'] == true;
                  final tipParts = <String>[
                    if (owner.isNotEmpty) owner,
                    if (isExtra) 'Ek / İkame Plaka',
                    if (!isActivePlate) 'Pasif',
                    if (inLot) 'Şu an içeride',
                  ];
                  Widget badge = PlateBadge(
                    plate: plate,
                    isForeign: dp['is_foreign_plate'] == true,
                  );
                  if (!isActivePlate) {
                    badge = Opacity(opacity: 0.45, child: badge);
                  }
                  if (inLot) {
                    badge = Container(
                      padding: const EdgeInsets.all(1.5),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(color: AppColors.green, width: 1.5),
                      ),
                      child: badge,
                    );
                  }
                  return tipParts.isEmpty
                      ? badge
                      : Tooltip(message: tipParts.join(' • '), child: badge);
                }),
            ],
          ),
          const SizedBox(height: 6),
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
                ...activePlates.map(
                  (ap) => PlateBadge(
                    plate: '${ap['plate_number'] ?? ''}',
                    isForeign: ap['is_foreign_plate'] == true,
                    countryCode: ap['country_code']?.toString(),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: () => _openGroupMembers(g),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                ),
                icon: Icon(Icons.directions_car_outlined, size: 15, color: AppColors.blue),
                label: Text('Plakalar (${toInt(g['member_count'])})', style: const TextStyle(fontSize: 11.5)),
              ),
              OutlinedButton.icon(
                onPressed: () => _openBulkGroupPlates(g),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.green,
                  side: BorderSide(color: AppColors.green.withValues(alpha: 0.6)),
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                ),
                icon: Icon(Icons.playlist_add, size: 15, color: AppColors.green),
                label: const Text('+ Plaka Ekle', style: TextStyle(fontSize: 11.5)),
              ),
              OutlinedButton.icon(
                onPressed: () => _toggleGroupActive(g),
                style: OutlinedButton.styleFrom(
                  foregroundColor: grpActive ? AppColors.amber : AppColors.green,
                  side: BorderSide(color: (grpActive ? AppColors.amber : AppColors.green).withValues(alpha: 0.6)),
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                ),
                icon: Icon(
                  grpActive ? Icons.pause_circle_outline : Icons.play_circle_outline,
                  size: 15,
                  color: grpActive ? AppColors.amber : AppColors.green,
                ),
                label: Text(
                  grpActive ? 'Askıya Al' : 'Aktifleştir',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
            ],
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
    final parsedMax = int.tryParse(_maxCtrl.text.trim());
    if (parsedMax == null || parsedMax < 0) {
      setState(() => _err = 'Kota 0 veya daha büyük bir sayı olmalıdır.');
      return;
    }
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
        'max_concurrent_vehicles': parsedMax,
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
                              _maxCtrl.text = '${math.max(0, toInt(b['default_quota']))}';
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
  bool _applyToExistingUnits = true;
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
    final parsedQuota = int.tryParse(_quotaCtrl.text.trim());
    if (parsedQuota == null || parsedQuota < 0) {
      setState(() => _err = 'Varsayılan kota 0 veya daha büyük bir sayı olmalıdır.');
      return;
    }
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      final api = context.read<ParkingProvider>().api;
      final payload = {
        'name': _nameCtrl.text.trim(),
        'block_type': _blockType,
        'default_quota': parsedQuota,
        'default_overflow_policy': _overflowPolicy,
        'sort_order': int.tryParse(_sortCtrl.text.trim()) ?? 0,
        'is_active': true,
      };
      if (widget.existing == null) {
        await api.post('/api/blocks', payload);
      } else {
        await api.put('/api/blocks/${widget.existing!['id']}', {
          ...payload,
          'apply_to_existing_units': _applyToExistingUnits,
        });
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
            if (widget.existing != null && toInt(widget.existing!['unit_count']) > 0) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                value: _applyToExistingUnits,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Mevcut dairelere de uygula (${toInt(widget.existing!['unit_count'])} birim)',
                  style: const TextStyle(fontSize: 13),
                ),
                subtitle: Text(
                  'Bloktaki mevcut dairelerin araç kotası ve taşma kuralı güncellenir',
                  style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
                ),
                onChanged: (v) => setState(() => _applyToExistingUnits = v),
              ),
            ],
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
    final parsedQuota = int.tryParse(_quotaCtrl.text.trim());
    if (parsedQuota == null || parsedQuota < 0) {
      setState(() => _err = 'Kota 0 veya daha büyük bir sayı olmalıdır.');
      return;
    }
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
        'max_concurrent_vehicles': parsedQuota,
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

class _BulkGroupPlatesDialog extends StatefulWidget {
  final Map<String, dynamic> group;
  const _BulkGroupPlatesDialog({required this.group});

  @override
  State<_BulkGroupPlatesDialog> createState() => _BulkGroupPlatesDialogState();
}

class _BulkGroupPlatesDialogState extends State<_BulkGroupPlatesDialog> {
  final TextEditingController _platesCtrl = TextEditingController();
  late final TextEditingController _ownerCtrl;
  late final TextEditingController _phoneCtrl;
  bool _isIndefinite = true;
  DateTime _endDate = DateTime.now().add(const Duration(days: 30));
  bool _saving = false;
  String? _err;
  String? _resultMsg;

  @override
  void initState() {
    super.initState();
    _ownerCtrl = TextEditingController(text: '${widget.group['name'] ?? ''}');
    _phoneCtrl = TextEditingController(text: '${widget.group['contact_phone'] ?? ''}');
  }

  @override
  void dispose() {
    _platesCtrl.dispose();
    _ownerCtrl.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_platesCtrl.text.trim().isEmpty) {
      setState(() => _err = 'En az bir plaka girmelisiniz.');
      return;
    }
    setState(() {
      _saving = true;
      _err = null;
      _resultMsg = null;
    });
    try {
      final api = context.read<ParkingProvider>().api;
      final res = await api.post('/api/groups/${widget.group['id']}/bulk-plates', {
        'plates_text': _platesCtrl.text,
        'owner_name': _ownerCtrl.text.trim(),
        'phone': _phoneCtrl.text.trim(),
        'is_indefinite': _isIndefinite,
        if (!_isIndefinite) 'end_date': isoDate(_endDate),
      });
      if (!mounted) return;
      final created = res is Map ? toInt(res['created']) : 0;
      final skipped = res is Map ? toInt(res['skipped']) : 0;
      final invalid = res is Map && res['invalid'] is List ? (res['invalid'] as List).length : 0;
      final conflicts = res is Map && res['conflicts'] is List ? (res['conflicts'] as List).length : 0;
      if (invalid == 0 && conflicts == 0) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() {
        _saving = false;
        _resultMsg = 'Eklenen: $created • Aynı grupta atlanan: $skipped • Geçersiz: $invalid • Başka abonede çakışan: $conflicts';
      });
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
      title: Text('"${widget.group['name']}" — Plaka Ekle'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _platesCtrl,
                maxLines: 5,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: 'Plakalar (Satır satır veya virgülle ayırın)',
                  hintText: '34ABC101\nDE M AB 1234\nBG CB 4521 KT',
                  helperText: 'Türk ve yabancı plakalar desteklenir.',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ownerCtrl,
                      decoration: const InputDecoration(labelText: 'Firma / Sürücü Etiketi', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _phoneCtrl,
                      decoration: const InputDecoration(labelText: 'Telefon (Opsiyonel)', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                value: _isIndefinite,
                contentPadding: EdgeInsets.zero,
                title: const Text('Süresiz (Pasif edilene kadar geçerli)', style: TextStyle(fontSize: 13)),
                subtitle: Text(
                  'Aylık bitiş takibi olmadan pasif edilene dek bariyeri açar',
                  style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
                ),
                onChanged: (v) => setState(() => _isIndefinite = v),
              ),
              if (!_isIndefinite)
                OutlinedButton.icon(
                  icon: const Icon(Icons.event, size: 15),
                  label: Text('Bitiş Tarihi: ${fmtDate(_endDate)}'),
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _endDate,
                      firstDate: DateTime.now(),
                      lastDate: DateTime(2050),
                    );
                    if (picked != null) setState(() => _endDate = picked);
                  },
                ),
              if (_resultMsg != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_resultMsg!, style: TextStyle(color: AppColors.amber, fontSize: 12)),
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
          onPressed: _saving ? null : () => Navigator.of(context).pop(_resultMsg != null),
          child: Text(_resultMsg != null ? 'Kapat' : 'İptal'),
        ),
        ElevatedButton.icon(
          onPressed: _saving ? null : _submit,
          icon: const Icon(Icons.playlist_add_check, size: 17),
          label: Text(_saving ? 'Kaydediliyor...' : 'Plakaları Kaydet'),
        ),
      ],
    );
  }
}

class _GroupMembersDialog extends StatefulWidget {
  final Map<String, dynamic> group;
  const _GroupMembersDialog({required this.group});

  @override
  State<_GroupMembersDialog> createState() => _GroupMembersDialogState();
}

class _GroupMembersDialogState extends State<_GroupMembersDialog> {
  late List<Map<String, dynamic>> _members;
  bool _busy = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    _members = (widget.group['members'] as List? ?? []).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
  }

  Future<void> _reload() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final api = context.read<ParkingProvider>().api;
      final res = await api.get('/api/groups');
      if (!mounted) return;
      final gid = toInt(widget.group['id']);
      final list = (res as List? ?? []).whereType<Map>().toList();
      final match = list.where((g) => toInt(g['id']) == gid).firstOrNull;
      setState(() {
        _members = (match?['members'] as List? ?? [])
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
        _busy = false;
      });
    } catch (e) {
      if (mounted) setState(() { _err = '$e'; _busy = false; });
    }
  }

  Future<void> _toggleMember(int subId) async {
    try {
      await context.read<ParkingProvider>().api.post('/api/admin/subscribers/$subId/toggle', {});
      await _reload();
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    }
  }

  Future<void> _deleteMember(Map<String, dynamic> m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Plakayı Kaldır'),
        content: Text('${m['plate_display'] ?? m['plate_number']} kaydını silmek istiyor musunuz?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('İptal')),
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
        await context.read<ParkingProvider>().api.delete('/api/admin/subscribers/${m['id']}');
        await _reload();
      } catch (e) {
        if (mounted) setState(() => _err = '$e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          Expanded(
            child: Text(
              '"${widget.group['name']}" — Plakalar (${_members.length})',
              overflow: TextOverflow.ellipsis,
            ),
          ),
          ElevatedButton.icon(
            onPressed: _busy
                ? null
                : () async {
                    final saved = await showDialog<bool>(
                      context: context,
                      builder: (_) => _BulkGroupPlatesDialog(group: widget.group),
                    );
                    if (saved == true && mounted) {
                      await _reload();
                    }
                  },
            icon: const Icon(Icons.add, size: 16),
            label: const Text('+ Plaka Ekle', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        height: 400,
        child: _busy
            ? const Center(child: CircularProgressIndicator())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_err != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(_err!, style: TextStyle(color: AppColors.red, fontSize: 12)),
                    ),
                  Expanded(
                    child: _members.isEmpty
                        ? Center(
                            child: Text(
                              'Bu grupta kayıtlı plaka yok. "+ Plaka Ekle" ile süresiz filo araçları ekleyebilirsiniz.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: AppColors.textSecondary),
                            ),
                          )
                        : ListView.separated(
                            itemCount: _members.length,
                            separatorBuilder: (_, _) => const SizedBox(height: 8),
                            itemBuilder: (_, i) {
                              final m = _members[i];
                              final active = m['is_active'] != false;
                              final isIndef = m['is_indefinite'] == true;
                              final daysLeft = toInt(m['days_left']);
                              final badgeText = !active
                                  ? 'Pasif'
                                  : (isIndef ? 'Süresiz • Aktif' : 'Aktif ($daysLeft gün)');
                              final badgeColor = !active
                                  ? AppColors.red
                                  : (isIndef ? AppColors.green : AppColors.blue);
                              return Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                decoration: BoxDecoration(
                                  color: AppColors.surfaceAlt,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: AppColors.border),
                                ),
                                child: Row(
                                  children: [
                                    PlateBadge(
                                      plate: '${m['plate_number'] ?? ''}',
                                      isForeign: m['is_foreign_plate'] == true,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '${(m['owner_name'] ?? '').toString().isNotEmpty ? m['owner_name'] : '-'}',
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: badgeColor.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(color: badgeColor.withValues(alpha: 0.5)),
                                      ),
                                      child: Text(
                                        badgeText,
                                        style: TextStyle(
                                          color: badgeColor,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: active ? 'Pasife Al' : 'Aktif Et',
                                      icon: Icon(
                                        active ? Icons.pause_circle_outline : Icons.play_circle_outline,
                                        size: 18,
                                        color: AppColors.amber,
                                      ),
                                      onPressed: () => _toggleMember(toInt(m['id'])),
                                    ),
                                    IconButton(
                                      tooltip: 'Sil',
                                      icon: Icon(Icons.delete_outline, size: 18, color: AppColors.red),
                                      onPressed: () => _deleteMember(m),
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
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Kapat'),
        ),
      ],
    );
  }
}
