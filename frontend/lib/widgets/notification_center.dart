import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/theme.dart';
import '../state/parking_provider.dart';
import 'plate_badge.dart';

/// Üst bardaki bildirim zilinden açılan ve istenirse serbest sürüklenen (float)
/// pencereye dönüşebilen bildirim merkezi.
class NotificationCenterOverlay extends StatefulWidget {
  final Size viewport;
  const NotificationCenterOverlay({super.key, required this.viewport});

  @override
  State<NotificationCenterOverlay> createState() =>
      _NotificationCenterOverlayState();
}

class _NotificationCenterOverlayState extends State<NotificationCenterOverlay> {
  String _filter = 'ALL'; // ALL | VALET_CALL | WASH_READY | ALERT
  final Set<int> _busyOrders = {};

  Future<String?> _promptPhone(BuildContext context, String? initial) async {
    final ctrl = TextEditingController(text: initial ?? '');
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Müşteri Telefonu Girin'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.phone,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Telefon Numarası',
            hintText: '05XX XXX XX XX',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('İptal'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('Devam Et'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (res == null || res.isEmpty) return null;
    return res;
  }

  Future<void> _handleWaWeb(
    BuildContext context,
    ParkingProvider p,
    AppNotification n,
  ) async {
    final oid = n.orderId;
    if (oid == null) return;
    var phone = n.phone ?? '';
    if (phone.isEmpty) {
      final entered = await _promptPhone(context, null);
      if (entered == null || !mounted) return;
      phone = entered;
    }
    setState(() => _busyOrders.add(oid));
    try {
      await p.openWashWhatsAppWeb(oid, phone: phone, waMeUrl: n.waMeUrl);
    } finally {
      if (mounted) setState(() => _busyOrders.remove(oid));
    }
  }

  Future<void> _handleApiSend(
    BuildContext context,
    ParkingProvider p,
    AppNotification n,
    String channel,
  ) async {
    final oid = n.orderId;
    if (oid == null) return;
    var phone = n.phone ?? '';
    if (phone.isEmpty) {
      final entered = await _promptPhone(context, null);
      if (entered == null || !mounted) return;
      phone = entered;
    }
    setState(() => _busyOrders.add(oid));
    try {
      await p.sendWashOrderMessage(oid, channel: channel, phone: phone);
    } finally {
      if (mounted) setState(() => _busyOrders.remove(oid));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    final width = (widget.viewport.width - 24).clamp(300.0, 410.0);
    final maxH = (widget.viewport.height - 28).clamp(240.0, 560.0);
    final top = p.notificationFloating ? p.notificationTop : 8.0;
    final right = p.notificationFloating ? p.notificationRight : 12.0;

    final filtered = p.notifications.where((n) {
      if (_filter == 'VALET_CALL') return n.kind == 'VALET_CALL';
      if (_filter == 'WASH_READY') return n.kind == 'WASH_READY';
      if (_filter == 'ALERT') return n.kind == 'ALERT';
      return true;
    }).toList();
    if (_filter == 'ALL') {
      filtered.sort((a, b) {
        final ap = a.kind == 'VALET_CALL' ? 0 : 1;
        final bp = b.kind == 'VALET_CALL' ? 0 : 1;
        return ap.compareTo(bp);
      });
    }

    final valetCount =
        p.notifications.where((n) => n.kind == 'VALET_CALL').length;
    final washCount =
        p.notifications.where((n) => n.kind == 'WASH_READY').length;
    final alertCount = p.notifications.where((n) => n.kind == 'ALERT').length;

    final card = Material(
      color: AppColors.surface,
      elevation: p.notificationFloating ? 16 : 10,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: width,
        constraints: BoxConstraints(maxHeight: maxH),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: p.notificationFloating
                ? AppColors.blue.withValues(alpha: 0.8)
                : AppColors.border,
            width: p.notificationFloating ? 1.4 : 1.0,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Başlık (Float modda sürüklenebilir alan)
            GestureDetector(
              onPanUpdate: p.notificationFloating
                  ? (d) => p.moveNotificationFloat(
                        d.delta.dx,
                        d.delta.dy,
                        widget.viewport.width,
                        widget.viewport.height,
                      )
                  : null,
              child: MouseRegion(
                cursor: p.notificationFloating
                    ? SystemMouseCursors.grab
                    : SystemMouseCursors.basic,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceAlt,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(9),
                    ),
                    border: Border(
                      bottom: BorderSide(color: AppColors.border),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        p.notificationFloating
                            ? Icons.drag_indicator
                            : Icons.notifications_active_outlined,
                        size: 17,
                        color: p.pendingWashNotifyCount > 0
                            ? AppColors.amber
                            : AppColors.blue,
                      ),
                      const SizedBox(width: 6),
                      const Expanded(
                        child: Text(
                          'BİLDİRİM MERKEZİ',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 12.5,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (p.unreadNotificationCount > 0)
                        Container(
                          margin: const EdgeInsets.only(right: 4),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.amber.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${p.unreadNotificationCount} yeni',
                            style: TextStyle(
                              color: AppColors.amber,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      IconButton(
                        tooltip: 'Yıkamadan Hazırları Yenile',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.refresh, size: 16),
                        onPressed: p.refreshReadyWashNotifications,
                      ),
                      IconButton(
                        tooltip: p.notificationFloating
                            ? 'Zil Altına Sabitle'
                            : 'Float (Yüzer Pencere) Yap',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          p.notificationFloating
                              ? Icons.push_pin_outlined
                              : Icons.open_in_new,
                          size: 16,
                          color: p.notificationFloating
                              ? AppColors.blue
                              : AppColors.textSecondary,
                        ),
                        onPressed: () =>
                            p.setNotificationFloating(!p.notificationFloating),
                      ),
                      IconButton(
                        tooltip: 'Kapat',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close, size: 17),
                        onPressed: () => p.toggleNotificationOpen(false),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Filtre & Tümünü Oku satırı
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.bg,
                border: Border(bottom: BorderSide(color: AppColors.border)),
              ),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _filterPill(
                    label: 'Tümü (${p.notifications.length})',
                    selected: _filter == 'ALL',
                    onTap: () => setState(() => _filter = 'ALL'),
                  ),
                  if (valetCount > 0 || p.featureValet)
                    _filterPill(
                      label: 'Vale ($valetCount)',
                      selected: _filter == 'VALET_CALL',
                      onTap: () => setState(() => _filter = 'VALET_CALL'),
                    ),
                  _filterPill(
                    label: 'Yıkama ($washCount)',
                    selected: _filter == 'WASH_READY',
                    onTap: () => setState(() => _filter = 'WASH_READY'),
                  ),
                  _filterPill(
                    label: 'Alarmlar ($alertCount)',
                    selected: _filter == 'ALERT',
                    onTap: () => setState(() => _filter = 'ALERT'),
                  ),
                  if (p.unreadNotificationCount > 0)
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: p.markAllNotificationsRead,
                      child: const Text(
                        'Tümünü Oku',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                ],
              ),
            ),

            // Liste
            Flexible(
              child: filtered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 26,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.notifications_none,
                            size: 28,
                            color: AppColors.textSecondary,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Bekleyen bildirim bulunmuyor.',
                            style: TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.all(10),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (ctx, i) => _buildItemCard(ctx, p, filtered[i]),
                    ),
            ),

            // Alt tercih satırı (Oto-Float & Oto-Kapat)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.surfaceAlt,
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(9),
                ),
                border: Border(top: BorderSide(color: AppColors.border)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: () =>
                          p.setAutoFloatOnWashReady(!p.autoFloatOnWashReady),
                      child: Row(
                        children: [
                          Icon(
                            p.autoFloatOnWashReady
                                ? Icons.check_box
                                : Icons.check_box_outline_blank,
                            size: 15,
                            color: p.autoFloatOnWashReady
                                ? AppColors.blue
                                : AppColors.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          const Expanded(
                            child: Text(
                              'Bildirimde Oto-Float',
                              style: TextStyle(fontSize: 11),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: InkWell(
                      onTap: () =>
                          p.setAutoCollapseAfterSend(!p.autoCollapseAfterSend),
                      child: Row(
                        children: [
                          Icon(
                            p.autoCollapseAfterSend
                                ? Icons.check_box
                                : Icons.check_box_outline_blank,
                            size: 15,
                            color: p.autoCollapseAfterSend
                                ? AppColors.green
                                : AppColors.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          const Expanded(
                            child: Text(
                              'Gönderince Oto-Kapat',
                              style: TextStyle(fontSize: 11),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    return Positioned(top: top, right: right, child: card);
  }

  Widget _filterPill({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.blue.withValues(alpha: 0.2)
              : AppColors.surfaceAlt,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? AppColors.blue : AppColors.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
            color: selected ? AppColors.blue : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildItemCard(
    BuildContext context,
    ParkingProvider p,
    AppNotification n,
  ) {
    final hh = n.createdAt.hour.toString().padLeft(2, '0');
    final mm = n.createdAt.minute.toString().padLeft(2, '0');
    if (n.kind == 'VALET_CALL') {
      final tid = n.valetTicketId ?? 0;
      final st = (n.valetStatus ?? 'REQUESTED').toUpperCase();
      final accent = st == 'READY' ? AppColors.green : AppColors.amber;
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: accent, width: 1.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.vpn_key_outlined, color: accent, size: 16),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    n.title,
                    style: TextStyle(
                      color: accent,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    st,
                    style: TextStyle(color: accent, fontSize: 10, fontWeight: FontWeight.w900),
                  ),
                ),
                IconButton(
                  tooltip: 'Kapat',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                  icon: const Icon(Icons.close, size: 14),
                  onPressed: () => p.dismissNotification(n.id),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                if ((n.plate ?? '').isNotEmpty) ...[
                  PlateBadge(plate: n.plate!),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    n.subtitle,
                    style: TextStyle(color: AppColors.textPrimary, fontSize: 11.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            if (tid > 0) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (st == 'REQUESTED' || st == 'PARKED')
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.amber,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        minimumSize: const Size(0, 28),
                        textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                      ),
                      onPressed: () => p.updateValetTicketStatus(tid, 'PREPARING'),
                      icon: const Icon(Icons.directions_run, size: 13),
                      label: const Text('Hazırlanıyor'),
                    ),
                  if (st != 'READY' && st != 'DELIVERED')
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.green,
                        foregroundColor: const Color(0xFF041B0B),
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        minimumSize: const Size(0, 28),
                        textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
                      ),
                      onPressed: () => p.updateValetTicketStatus(tid, 'READY'),
                      icon: const Icon(Icons.check_circle_outline, size: 13),
                      label: const Text('Kapıda Hazır'),
                    ),
                ],
              ),
            ],
          ],
        ),
      );
    }

    if (n.kind == 'ALERT') {
      return Container(
        padding: const EdgeInsets.all(9),
        decoration: BoxDecoration(
          color: AppColors.red.withValues(alpha: n.isRead ? 0.06 : 0.12),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: AppColors.red.withValues(alpha: n.isRead ? 0.35 : 0.75),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.warning_amber_rounded,
                    size: 16, color: AppColors.red),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    n.title,
                    style: TextStyle(
                      color: AppColors.red,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
                Text(
                  '$hh:$mm',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 10.5,
                  ),
                ),
                IconButton(
                  tooltip: 'Kaldır',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                  icon: const Icon(Icons.close, size: 14),
                  onPressed: () => p.dismissNotification(n.id),
                ),
              ],
            ),
            const SizedBox(height: 4),
            if ((n.plate ?? '').isNotEmpty) ...[
              PlateBadge(plate: n.plate!),
              const SizedBox(height: 4),
            ],
            Text(
              n.subtitle,
              style: TextStyle(color: AppColors.textPrimary, fontSize: 11.5),
            ),
          ],
        ),
      );
    }

    final oid = n.orderId ?? 0;
    final busy = _busyOrders.contains(oid);
    final hasPhone = (n.phone ?? '').isNotEmpty;
    final statusColor = n.messageSent
        ? AppColors.green
        : (n.messageStatus == 'FAILED'
            ? AppColors.red
            : (hasPhone && n.notifyCustomer ? AppColors.amber : AppColors.blue));
    final statusLabel = n.messageSent
        ? (n.messageStatus == 'WA_WEB' ? 'WA Web Gönderildi' : 'Gönderildi')
        : (n.messageStatus == 'FAILED'
            ? 'Gönderim Hatası'
            : (hasPhone
                ? (n.notifyCustomer ? 'Mesaj Bekliyor' : 'Sadece Hazır')
                : 'Telefon Yok'));

    return Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: n.needsDispatch && !n.isRead
              ? AppColors.amber
              : AppColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if ((n.plate ?? '').isNotEmpty) PlateBadge(plate: n.plate!),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      n.title,
                      style: TextStyle(
                        color: AppColors.green,
                        fontWeight: FontWeight.w800,
                        fontSize: 11.5,
                      ),
                    ),
                    Text(
                      n.subtitle,
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 11,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  statusLabel,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              Icon(Icons.phone_outlined,
                  size: 13, color: AppColors.textSecondary),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  hasPhone
                      ? '${n.phone}  •  Tercih: ${n.notifyChannel}'
                      : 'Telefon kayıtlı değil  •  $hh:$mm',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (!n.isRead)
                IconButton(
                  tooltip: 'Okundu işaretle',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                  icon: Icon(Icons.done, size: 15, color: AppColors.blue),
                  onPressed: () => p.markNotificationRead(n.id),
                ),
              IconButton(
                tooltip: 'Kaldır',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                icon: const Icon(Icons.close, size: 14),
                onPressed: () => p.dismissNotification(n.id),
              ),
            ],
          ),
          if ((n.messageError ?? '').isNotEmpty && !n.messageSent)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                n.messageError!,
                style: TextStyle(color: AppColors.red, fontSize: 10.5),
              ),
            ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.green,
                  foregroundColor: const Color(0xFF041B0B),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  minimumSize: const Size(0, 28),
                  textStyle: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                onPressed: busy ? null : () => _handleWaWeb(context, p, n),
                icon: const Icon(Icons.chat_outlined, size: 13),
                label: Text(n.messageSent ? 'WA Web Aç' : 'WA Web (Tek Tık)'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  minimumSize: const Size(0, 28),
                  textStyle: const TextStyle(fontSize: 11),
                ),
                onPressed: busy
                    ? null
                    : () => _handleApiSend(context, p, n, 'WHATSAPP'),
                icon: const Icon(Icons.send_outlined, size: 13),
                label: const Text('WA API'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  minimumSize: const Size(0, 28),
                  textStyle: const TextStyle(fontSize: 11),
                ),
                onPressed:
                    busy ? null : () => _handleApiSend(context, p, n, 'SMS'),
                icon: const Icon(Icons.sms_outlined, size: 13),
                label: const Text('SMS'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
