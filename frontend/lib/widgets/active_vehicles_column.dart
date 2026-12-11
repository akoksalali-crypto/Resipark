import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/formatters.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../state/parking_provider.dart';
import 'plate_badge.dart';
import 'vehicle_360_panel.dart';

/// Sağ kolon sarmalayıcısı (geriye dönük uyumluluk): İçerideki Araçlar & Son Hareketler.
class ActiveVehiclesColumn extends StatelessWidget {
  final Widget? dragHandle;
  const ActiveVehiclesColumn({super.key, this.dragHandle});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(flex: 68, child: ActiveVehiclesCard(dragHandle: dragHandle)),
        const SizedBox(height: 10),
        const Expanded(flex: 32, child: RecentEventsCard()),
      ],
    );
  }
}

/// Bağımsız İçerideki Araçlar Kartı (sürükle-bırak ile taşınabilir).
class ActiveVehiclesCard extends StatefulWidget {
  final Widget? dragHandle;
  const ActiveVehiclesCard({super.key, this.dragHandle});

  @override
  State<ActiveVehiclesCard> createState() => _ActiveVehiclesCardState();
}

class _ActiveVehiclesCardState extends State<ActiveVehiclesCard> {
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    final list = p.filteredActiveSessions;

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                if (widget.dragHandle != null) ...[
                  widget.dragHandle!,
                  const SizedBox(width: 4),
                ],
                Icon(Icons.directions_car_outlined,
                    color: AppColors.blue, size: 18),
                const SizedBox(width: 8),
                Text(
                  'İçerideki Araçlar (${list.length})',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Yenile',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.refresh, size: 17),
                  onPressed: p.refreshActive,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    textCapitalization: TextCapitalization.characters,
                    decoration: InputDecoration(
                      hintText: 'Plaka ara / manuel çıkış...',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      suffixIcon: _searchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.close, size: 16),
                              onPressed: () {
                                _searchCtrl.clear();
                                p.setSearchQuery('');
                                setState(() {});
                              },
                            )
                          : null,
                    ),
                    onChanged: (v) {
                      p.setSearchQuery(v);
                      setState(() {});
                    },
                    onSubmitted: (v) {
                      if (v.trim().isNotEmpty) p.lookupExitByPlate(v);
                    },
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  height: 36,
                  child: OutlinedButton(
                    onPressed: _searchCtrl.text.trim().isEmpty
                        ? null
                        : () => p.lookupExitByPlate(_searchCtrl.text),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    child: const Text('Çıkış', style: TextStyle(fontSize: 12)),
                  ),
                ),
              ],
            ),
          ),
          const Divider(),
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Text(
                      'İçeride eşleşen aktif araç yok',
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(8),
                    itemCount: list.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (_, i) {
                      final s = list[i];
                      final selected = p.currentExit?.sessionId == s.id;
                      return _ActiveVehicleTile(
                        session: s,
                        selected: selected,
                        showValetButton: p.featureValet,
                        onTap: () => p.selectActiveSession(s),
                        onCancel: () => _confirmCancel(context, p, s),
                        onAssignValet: () => showDialog<void>(
                          context: context,
                          builder: (_) => _ValetAssignDialog(session: s),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmCancel(
    BuildContext context,
    ParkingProvider p,
    ActiveSession s,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Oturumu İptal Et'),
        content: Text(
          '${plateDisplay(s.plate)} plakalı aracın aktif giriş kaydını iptal etmek istiyor musunuz?',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Vazgeç')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('İptal Et'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await p.cancelSession(s.id);
    }
  }
}

/// Bağımsız Son Bariyer Hareketleri Kartı (sürükle-bırak ile Tahsilat altına veya diğer kolonlara taşınabilir).
class RecentEventsCard extends StatelessWidget {
  final Widget? dragHandle;
  const RecentEventsCard({super.key, this.dragHandle});

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                if (dragHandle != null) ...[
                  dragHandle!,
                  const SizedBox(width: 4),
                ],
                Icon(Icons.history, color: AppColors.textSecondary, size: 17),
                const SizedBox(width: 8),
                const Text(
                  'Son Bariyer Hareketleri',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                ),
              ],
            ),
          ),
          Expanded(
            child: p.recentEvents.isEmpty
                ? Center(
                    child: Text(
                      'Henüz hareket kaydı yok',
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    itemCount: p.recentEvents.length,
                    separatorBuilder: (_, _) => const Divider(height: 8),
                    itemBuilder: (_, i) {
                      final ev = p.recentEvents[i];
                      final gate = ev['gate']?.toString() ?? '';
                      final source = ev['trigger_source']?.toString() ?? '';
                      final plate = ev['plate_number'] as String?;
                      final createdAt = parseDt(ev['created_at']);
                      final isManual = source == 'MANUAL_OVERRIDE';
                      return Row(
                        children: [
                          Text(
                            fmtTime(createdAt),
                            style: TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 11,
                              fontFamily: 'Consolas',
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                            decoration: BoxDecoration(
                              color: (gate == 'ENTRY' ? AppColors.green : AppColors.blue)
                                  .withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              gateLabels[gate] ?? gate,
                              style: TextStyle(
                                color: gate == 'ENTRY' ? AppColors.green : AppColors.blue,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            plate != null && plate.isNotEmpty ? plateDisplay(plate) : '-',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                              fontFamily: 'Consolas',
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              sourceLabels[source] ?? source,
                              textAlign: TextAlign.right,
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: isManual ? FontWeight.w700 : FontWeight.w500,
                                color: isManual ? AppColors.red : AppColors.textSecondary,
                              ),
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
}

class _ActiveVehicleTile extends StatelessWidget {
  final ActiveSession session;
  final bool selected;
  final bool showValetButton;
  final VoidCallback onTap;
  final VoidCallback onCancel;
  final VoidCallback? onAssignValet;

  const _ActiveVehicleTile({
    required this.session,
    required this.selected,
    this.showValetButton = false,
    required this.onTap,
    required this.onCancel,
    this.onAssignValet,
  });

  @override
  Widget build(BuildContext context) {
    final Widget feeWidget;
    if (session.isPrepaid && !session.prepaidExpired && session.remainingDue == 0) {
      feeWidget = Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: AppColors.green.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: AppColors.green.withValues(alpha: 0.7)),
        ),
        child: Text(
          'ÖDENDİ • ${session.remainingExitMinutes} dk',
          style: TextStyle(color: AppColors.green, fontSize: 10.5, fontWeight: FontWeight.w800),
        ),
      );
    } else if (session.isPrepaid) {
      feeWidget = Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: AppColors.red.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: AppColors.red.withValues(alpha: 0.7)),
        ),
        child: Text(
          'SÜRE AŞIMI +${money(session.remainingDue)}',
          style: TextStyle(
            color: AppColors.red,
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            fontFamily: 'Consolas',
          ),
        ),
      );
    } else if (session.isSubscriber) {
      feeWidget = Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: AppColors.purple.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: AppColors.purple.withValues(alpha: 0.6)),
        ),
        child: Text(
          'SAKİN',
          style: TextStyle(color: AppColors.purple, fontSize: 10.5, fontWeight: FontWeight.w800),
        ),
      );
    } else if (session.hasGuestPass && session.estimatedFee == 0) {
      feeWidget = Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: AppColors.green.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: AppColors.green.withValues(alpha: 0.7)),
        ),
        child: Text(
          'MİSAFİR',
          style: TextStyle(color: AppColors.green, fontSize: 10.5, fontWeight: FontWeight.w800),
        ),
      );
    } else if (session.hasGuestPass) {
      feeWidget = Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            money(session.estimatedFee),
            style: TextStyle(
              color: AppColors.amber,
              fontWeight: FontWeight.w800,
              fontSize: 12.5,
              fontFamily: 'Consolas',
            ),
          ),
          Text(
            'İNDİRİMLİ',
            style: TextStyle(color: AppColors.green, fontSize: 9.5, fontWeight: FontWeight.w800),
          ),
        ],
      );
    } else if (session.estimatedFee == 0) {
      feeWidget = Text(
        'İÇERİDE',
        style: TextStyle(color: AppColors.green, fontWeight: FontWeight.w800, fontSize: 11.5),
      );
    } else {
      feeWidget = Text(
        money(session.estimatedFee),
        style: TextStyle(
          color: AppColors.amber,
          fontWeight: FontWeight.w800,
          fontSize: 12.5,
          fontFamily: 'Consolas',
        ),
      );
    }

    return Material(
      color: selected ? AppColors.blue.withValues(alpha: 0.12) : AppColors.surfaceAlt,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: selected ? AppColors.blue : AppColors.border),
          ),
          child: Row(
            children: [
              PlateBadge(
                plate: session.plate,
                countryCode: session.countryCode,
                isForeign: session.isForeignPlate,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Giriş: ${fmtHm(session.entryTime)}',
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 11),
                    ),
                    Text(
                      durationText(session.liveMinutes),
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                    ),
                    if (session.keySlot != null ||
                        session.isForeignPlate ||
                        session.serviceCount > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 2,
                          children: [
                            if (session.keySlot != null)
                              Text(
                                'Anahtar:${session.keySlot}',
                                style: TextStyle(
                                    color: AppColors.blue, fontSize: 10.5, fontWeight: FontWeight.w700),
                              ),
                            if (session.isForeignPlate)
                              Text(
                                (session.countryCode != 'TR' && session.countryCode != 'INT')
                                    ? 'YABANCI (${session.countryCode})'
                                    : 'YABANCI',
                                style: TextStyle(
                                    color: AppColors.amber, fontSize: 10, fontWeight: FontWeight.w700),
                              ),
                            if (session.hasUnfinishedService)
                              Text(
                                'YIKAMADA',
                                style: TextStyle(
                                    color: AppColors.amber, fontSize: 10, fontWeight: FontWeight.w800),
                              )
                            else if (session.serviceDue > 0)
                              Text(
                                '+Hizmet ${money(session.serviceDue)}',
                                style: TextStyle(
                                    color: AppColors.green, fontSize: 10, fontWeight: FontWeight.w800),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              feeWidget,
              if (showValetButton && onAssignValet != null) ...[
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Vale Anahtar / Park Yeri Ata',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.vpn_key_outlined, size: 15, color: AppColors.blue),
                  onPressed: onAssignValet,
                ),
              ],
              const SizedBox(width: 4),
              IconButton(
                tooltip: '360° Delil Görünümü',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.threesixty_rounded, size: 16, color: AppColors.blue),
                onPressed: () => openVehicle360Modal(
                  context,
                  initialSessionId: session.id,
                  initialPlate: session.plate,
                ),
              ),
              IconButton(
                tooltip: 'Oturumu iptal et',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close, size: 15, color: AppColors.textSecondary),
                onPressed: onCancel,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ValetAssignDialog extends StatefulWidget {
  final ActiveSession session;
  const _ValetAssignDialog({required this.session});

  @override
  State<_ValetAssignDialog> createState() => _ValetAssignDialogState();
}

class _ValetAssignDialogState extends State<_ValetAssignDialog> {
  final _hookCtrl = TextEditingController();
  final _zoneCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _staffCtrl = TextEditingController();
  bool _saving = false;
  String? _err;
  Map<String, dynamic>? _saved;

  @override
  void dispose() {
    _hookCtrl.dispose();
    _zoneCtrl.dispose();
    _phoneCtrl.dispose();
    _staffCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      final res = await context.read<ParkingProvider>().createValetTicket(
            sessionId: widget.session.id,
            keyHookNo: _hookCtrl.text.trim(),
            parkingZone: _zoneCtrl.text.trim(),
            customerPhone: _phoneCtrl.text.trim(),
            valetStaff: _staffCtrl.text.trim(),
          );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saved = res;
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
      title: Row(
        children: [
          Icon(Icons.vpn_key_outlined, color: AppColors.blue, size: 19),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Vale Teslim Al: ${plateDisplay(widget.session.plate)}',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 390,
        child: _saved != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Vale fişi oluşturuldu (${_saved!['ticket_code']})',
                    style: TextStyle(color: AppColors.green, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    'Araç Çağırma Linki:\n${_saved!['track_url']}',
                    style: const TextStyle(fontSize: 12, fontFamily: 'Consolas'),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _saved!['sms_sent'] == true
                        ? 'Müşteriye WhatsApp/SMS takip linki gönderildi.'
                        : 'Telefon girilmediyse yukarıdaki link paylaşılabilir.',
                    style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _hookCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Anahtar Kanca No',
                            hintText: 'Örn: K-14',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _zoneCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Park Bölgesi',
                            hintText: 'Örn: B2-18',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _phoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'Müşteri Telefonu (WhatsApp / SMS)',
                      hintText: '05XX XXX XX XX',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _staffCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Vale Görevlisi (Opsiyonel)',
                      hintText: 'Örn: Ahmet',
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
          onPressed: () => Navigator.of(context).pop(),
          child: Text(_saved != null ? 'Kapat' : 'İptal'),
        ),
        if (_saved == null)
          ElevatedButton(
            onPressed: _saving ? null : _submit,
            child: Text(_saving ? 'Kaydediliyor...' : 'Kaydet & Link Gönder'),
          ),
      ],
    );
  }
}
