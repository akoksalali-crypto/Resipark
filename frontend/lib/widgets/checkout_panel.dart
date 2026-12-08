import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/formatters.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../state/parking_provider.dart';
import 'capture_image.dart';
import 'pin_dialog.dart';
import 'plate_badge.dart';

/// Orta kolon: Aktif Çıkış & Tahsilat Kartı (odak noktası).
class CheckoutPanel extends StatefulWidget {
  final Widget? dragHandle;
  const CheckoutPanel({super.key, this.dragHandle});

  @override
  State<CheckoutPanel> createState() => _CheckoutPanelState();
}

class _CheckoutPanelState extends State<CheckoutPanel> {
  final TextEditingController _plateCtrl = TextEditingController();
  final TextEditingController _lookupCtrl = TextEditingController();
  int? _syncedSessionId;
  String? _syncedPlate;
  bool _showRearPhotos = false;

  @override
  void dispose() {
    _plateCtrl.dispose();
    _lookupCtrl.dispose();
    super.dispose();
  }

  void _syncPlateController(ExitPreview? exit) {
    if (exit == null) {
      _syncedSessionId = null;
      _syncedPlate = null;
      return;
    }
    if (_syncedSessionId != exit.sessionId || _syncedPlate != exit.plate) {
      _syncedSessionId = exit.sessionId;
      _syncedPlate = exit.plate;
      _plateCtrl.value = TextEditingValue(
        text: exit.plate,
        selection: TextSelection.collapsed(offset: exit.plate.length),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    final exit = p.currentExit;
    _syncPlateController(exit);

    final hasContent = exit != null ||
        p.fuzzyCandidates.isNotEmpty ||
        p.exitNoMatchPlate != null ||
        p.lastAutoExitBanner != null;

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
                if (widget.dragHandle != null) ...[
                  widget.dragHandle!,
                  const SizedBox(width: 4),
                ],
                Icon(
                  p.featurePaidTariffs ? Icons.point_of_sale : Icons.directions_car_outlined,
                  color: AppColors.amber,
                  size: 19,
                ),
                const SizedBox(width: 8),
                Text(
                  p.featurePaidTariffs ? 'AKTİF ÇIKIŞ & TAHSİLAT' : 'AKTİF ÇIKIŞ & BARİYER KONTROLÜ',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                ),
                const Spacer(),
                if (p.busy)
                  const Padding(
                    padding: EdgeInsets.only(right: 10),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                if (hasContent)
                  TextButton.icon(
                    onPressed: p.busy ? null : p.clearExitCard,
                    icon: const Icon(Icons.clear, size: 16),
                    label: const Text('Temizle'),
                  ),
              ],
            ),
          ),

          // Gövde
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (p.fuzzyCandidates.isNotEmpty) ...[
                    _FuzzyBanner(
                      readPlate: p.exitReadPlate ?? '',
                      exitReadImage: p.exitReadImage,
                      liveExitBytes: p.exitSnapshot,
                      candidates: p.fuzzyCandidates,
                      onSelect: p.selectFuzzyCandidate,
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (p.exitNoMatchPlate != null && exit == null) ...[
                    _NoMatchBanner(
                      plate: p.exitNoMatchPlate!,
                      onManualOpen: () => p.manualOpenBarrier(
                        'EXIT',
                        plate: p.exitNoMatchPlate,
                        notes: 'Çıkışta kayıt bulunamadı - manuel açılış',
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (p.lastAutoExitBanner != null && exit == null) ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.green.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppColors.green.withValues(alpha: 0.5)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.check_circle_outline, color: AppColors.green),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              p.lastAutoExitBanner!,
                              style: TextStyle(
                                color: AppColors.green,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (exit != null)
                    _buildActiveCheckout(context, p, exit)
                  else
                    _buildStandby(context, p),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveCheckout(
    BuildContext context,
    ParkingProvider p,
    ExitPreview exit,
  ) {
    final isGuestFree = exit.hasGuestPass && exit.fee == 0 && exit.serviceFee == 0;
    final isFree =
        (exit.isSubscriber && exit.serviceFee == 0) ||
        isGuestFree ||
        (exit.inGrace && exit.serviceFee == 0) ||
        exit.fee == 0;
    final tagLabel = exit.isSubscriber
        ? (exit.serviceFee > 0 ? 'ABONE + HİZMET' : 'ABONE')
        : (isGuestFree
            ? 'MİSAFİR / DOĞRULAMA'
            : (exit.hasGuestPass
                ? 'İNDİRİMLİ'
                : (exit.inGrace && exit.serviceFee == 0 ? 'CAYMA SÜRESİ' : 'ÜCRETLİ')));
    final tagColor = exit.isSubscriber
        ? AppColors.purple
        : ((isGuestFree || (exit.inGrace && exit.serviceFee == 0)) ? AppColors.green : AppColors.amber);

    final hasRearPhotos =
        exit.entryRearImage != null || exit.exitRearImage != null;
    final showRear = _showRearPhotos && hasRearPhotos;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (exit.dualVerified || hasRearPhotos)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                if (exit.dualVerified)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.green.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: AppColors.green),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.verified, size: 15, color: AppColors.green),
                        const SizedBox(width: 5),
                        Text(
                          'Ön + Arka Doğrulandı',
                          style: TextStyle(
                            color: AppColors.green,
                            fontWeight: FontWeight.w800,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                const Spacer(),
                if (hasRearPhotos)
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _showRearPhotos = !_showRearPhotos),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    ),
                    icon: const Icon(Icons.cameraswitch_outlined, size: 15),
                    label: Text(
                      showRear ? 'Ön Plaka Fotoğrafları' : 'Arka Plaka Fotoğrafları',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
              ],
            ),
          ),

        // Yan Yana Giriş ve Çıkış Fotoğrafları
        SizedBox(
          height: 175,
          child: Row(
            children: [
              Expanded(
                child: CaptureImage(
                  imagePath: showRear ? exit.entryRearImage : exit.entryImage,
                  placeholder: showRear ? 'Arka giriş fotoğrafı yok' : 'Giriş fotoğrafı yok',
                  badgeText: showRear ? 'GİRİŞ (ARKA)' : 'GİRİŞ FOTOĞRAFI',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: CaptureImage(
                  imagePath: showRear ? exit.exitRearImage : exit.exitImage,
                  placeholder: showRear ? 'Arka çıkış fotoğrafı yok' : 'Çıkış fotoğrafı yok',
                  badgeText: showRear ? 'ÇIKIŞ (ARKA)' : 'ÇIKIŞ FOTOĞRAFI',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Plaka Rozeti + Anında Düzenlenebilir Plaka Kutusu
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.surfaceAlt,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              PlateBadge(
                plate: exit.plate,
                countryCode: exit.countryCode,
                isForeign: exit.isForeignPlate,
                large: true,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _plateCtrl,
                  textCapitalization: TextCapitalization.characters,
                  style: const TextStyle(
                    fontFamily: 'Consolas',
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Plaka Düzelt (Gerekirse)',
                    hintText: '34ABC123',
                  ),
                ),
              ),
              const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: p.busy
                      ? null
                      : () => p.correctSessionPlate(exit.sessionId, _plateCtrl.text),
                  icon: const Icon(Icons.save_outlined, size: 16),
                  label: const Text('Güncelle'),
                ),
              ],
            ),
          ),
          if (!exit.isSubscriber || exit.subscriberName != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  if (exit.subscriberName != null)
                    Expanded(
                      child: Text(
                        'Abone: ${exit.subscriberName}',
                        style: TextStyle(
                          color: AppColors.purple,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
                    )
                  else
                    const Spacer(),
                  if (!exit.isSubscriber)
                    OutlinedButton.icon(
                      onPressed: p.busy
                          ? null
                          : () => _showAssignSubstituteDialog(context, p, exit),
                      icon: const Icon(Icons.swap_horiz, size: 16),
                      label: const Text('İkame Abone Eşleştir'),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 10),

        // Zaman & Süre Bilgileri
        Row(
          children: [
            Expanded(
              child: _InfoTile(
                label: 'GİRİŞ SAATİ',
                value: fmtDateTime(exit.entryTime),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _InfoTile(
                label: 'ÇIKIŞ SAATİ',
                value: fmtDateTime(exit.exitTime),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _InfoTile(
                label: 'KALINAN SÜRE',
                value: exit.durationText,
                highlight: AppColors.blue,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        if (exit.hasGuestPass) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: AppColors.green.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.green),
            ),
            child: Row(
              children: [
                Icon(Icons.card_membership_outlined, color: AppColors.green, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Misafir / AVM Doğrulama: ${exit.guestPassHost ?? '-'}${exit.breakdownText.isNotEmpty ? ' • ${exit.breakdownText}' : ''}',
                    style: TextStyle(
                      color: AppColors.green,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        if (exit.isPrepaid) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: (exit.fee == 0 ? AppColors.green : AppColors.red).withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: exit.fee == 0 ? AppColors.green : AppColors.red),
            ),
            child: Row(
              children: [
                Icon(
                  exit.fee == 0 ? Icons.check_circle_outline : Icons.timer_off_outlined,
                  color: exit.fee == 0 ? AppColors.green : AppColors.red,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    exit.fee == 0
                        ? 'İçeriden Ödendi: ${money(exit.alreadyPaid)} (${fmtHm(exit.paidAt)}) • Son çıkış: ${fmtHm(exit.exitDeadline)} (${exit.remainingExitMinutes} dk kaldı)'
                        : 'İçeriden ${money(exit.alreadyPaid)} ödenmişti (${fmtHm(exit.paidAt)}), ancak ${exit.exitGraceMinutes} dk çıkış süresi aşıldığı için ek fark (${money(exit.fee)}) tahsil edilmelidir.',
                    style: TextStyle(
                      color: exit.fee == 0 ? AppColors.green : AppColors.red,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        if (exit.unfinishedServices.isNotEmpty) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.amber.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.amber),
            ),
            child: Row(
              children: [
                Icon(Icons.local_car_wash, color: AppColors.amber, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'DİKKAT: Aracın ${exit.unfinishedServices.length} hizmet iş emri henüz HAZIR olarak işaretlenmedi (${exit.unfinishedServices.map((e) => e['service_name']).join(', ')}).',
                    style: TextStyle(
                      color: AppColors.amber,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        // Büyük Tahsilat Ücreti Kutusu
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: AppColors.bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isFree ? AppColors.green : AppColors.amber,
              width: 1.5,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.featurePaidTariffs ? 'TAHSİL EDİLECEK ÜCRET' : 'GEÇİŞ DURUMU',
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.6,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: tagColor.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: tagColor.withValues(alpha: 0.6)),
                          ),
                          child: Text(
                            tagLabel,
                            style: TextStyle(
                              color: tagColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(
                        p.featurePaidTariffs
                            ? (isFree ? '${money(0)} (ÜCRETSİZ)' : money(exit.fee))
                            : (isFree ? 'GEÇİŞ ONAYI' : 'MANUEL ONAY GEREKLİ'),
                        style: TextStyle(
                          color: isFree ? AppColors.green : AppColors.amber,
                          fontSize: p.featurePaidTariffs ? 32 : 22,
                          fontWeight: FontWeight.w900,
                          fontFamily: p.featurePaidTariffs ? 'Consolas' : null,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (exit.breakdownText.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceAlt,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.wb_twilight_outlined, size: 14, color: AppColors.blue),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          exit.breakdownText,
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (exit.serviceOrders.isNotEmpty || exit.serviceFee > 0) ...[
                const SizedBox(height: 8),
                const Divider(),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Otopark Ücreti', style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                    Text(money(exit.parkingFee), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                  ],
                ),
                ...exit.serviceOrders.map((ord) => Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Ek Hizmet: ${ord['service_name']}${ord['discount_type'] == 'QUOTA_FREE' ? ' (Abone Kotası)' : ''}',
                            style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                          ),
                          Text(
                            ord['payment_status'] == 'PAID_AT_STATION'
                                ? 'İstasyonda Ödendi'
                                : money(toDouble(ord['amount_due'])),
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                          ),
                        ],
                      ),
                    )),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),

        // Bariyerle Birlikte / Öncelikli Otomatik Fiş Yazdırma Anahtarı + Aksiyon Butonları
        if (p.featurePaidTariffs) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: p.printOnCheckout ? AppColors.blue.withValues(alpha: 0.65) : AppColors.border,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.receipt_long_outlined,
                  size: 16,
                  color: p.printOnCheckout ? AppColors.blue : AppColors.textSecondary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Tahsilatta Fişi Bariyerle Birlikte Yazdır (80mm)',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: p.printOnCheckout ? AppColors.textPrimary : AppColors.textSecondary,
                    ),
                  ),
                ),
                Switch(
                  value: p.printOnCheckout,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: p.setPrintOnCheckout,
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // Büyük Aksiyon Butonları
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 52,
                  child: ElevatedButton.icon(
                    onPressed: p.busy
                        ? null
                        : () => p.checkout(
                              method: 'CASH',
                              correctedPlate: _plateCtrl.text,
                            ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.green,
                      foregroundColor: const Color(0xFF041B0B),
                    ),
                    icon: const Icon(Icons.payments_rounded, size: 20),
                    label: const Text(
                      'NAKİT TAHSİL ET\n& BARİYERİ AÇ',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12.5, height: 1.15),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 52,
                  child: ElevatedButton.icon(
                    onPressed: p.busy
                        ? null
                        : () => p.checkout(
                              method: 'POS',
                              correctedPlate: _plateCtrl.text,
                            ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.blue,
                      foregroundColor: const Color(0xFF041421),
                    ),
                    icon: const Icon(Icons.credit_card_rounded, size: 20),
                    label: const Text(
                      'POS / KART\n& BARİYERİ AÇ',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12.5, height: 1.15),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 44,
            child: OutlinedButton.icon(
              onPressed: p.busy ? null : () => _handleFreePass(context, p, exit),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.amber,
                side: BorderSide(color: AppColors.amber),
              ),
              icon: const Icon(Icons.lock_open_rounded, size: 18),
              label: Text(
                exit.isSubscriber && exit.serviceFee == 0
                    ? 'ABONE ÜCRETSİZ GEÇİŞ & BARİYERİ AÇ'
                    : (exit.hasGuestPass && exit.fee == 0 && exit.serviceFee == 0
                        ? 'MİSAFİR / AVM DOĞRULAMA GEÇİŞİ & BARİYERİ AÇ'
                        : (exit.inGrace && exit.serviceFee == 0
                            ? 'CAYMA SÜRESİ ÜCRETSİZ GEÇİŞ & BARİYERİ AÇ'
                            : 'ÜCRETSİZ GEÇİŞ & BARİYERİ AÇ')),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => p.printReceipt(exit.sessionId),
                  icon: Icon(Icons.print_outlined, size: 17, color: AppColors.blue),
                  label: const Text('Bilgi Fişi Yazdır (80mm POS)'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => p.openExternalUrl(p.receiptUrl(exit.sessionId)),
                icon: const Icon(Icons.receipt_long_outlined, size: 17),
                label: const Text('Önizle'),
              ),
            ],
          ),
        ] else ...[
          SizedBox(
            height: 52,
            child: ElevatedButton.icon(
              onPressed: p.busy ? null : () => _handleFreePass(context, p, exit),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.green,
                foregroundColor: const Color(0xFF041B0B),
              ),
              icon: const Icon(Icons.lock_open_rounded, size: 20),
              label: Text(
                exit.isSubscriber && exit.serviceFee == 0
                    ? 'SAKİN GEÇİŞİ & BARİYERİ AÇ'
                    : (exit.hasGuestPass && exit.fee == 0 && exit.serviceFee == 0
                        ? 'MİSAFİR GEÇİŞİ & BARİYERİ AÇ'
                        : 'BARİYERİ AÇ & ÇIKIŞI ONAYLA'),
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _showAssignSubstituteDialog(
    BuildContext context,
    ParkingProvider p,
    ExitPreview exit,
  ) async {
    if (!await ensureAdminUnlocked(context) || !context.mounted) return;
    List<Map<String, dynamic>> subs = [];
    try {
      final res = await p.api.get('/api/admin/subscribers');
      if (res is List) {
        subs = res
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .where((s) => s['is_active'] == true)
            .toList();
      }
    } catch (_) {}
    if (!context.mounted) return;
    if (subs.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Aktif abone bulunamadı.')),
      );
      return;
    }

    int selectedSubId = toInt(subs.first['id']);
    final validCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('İkame Araç Eşleştir (${plateDisplay(exit.plate)})'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Seçilen aboneye bu plaka geçici ikame araç olarak eklenir ve otopark ücreti abone hakkından düşülür.',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                ),
                const SizedBox(height: 12),
                InputDecorator(
                  decoration: const InputDecoration(labelText: 'Abone Seçin'),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<int>(
                      isDense: true,
                      isExpanded: true,
                      value: selectedSubId,
                      items: subs
                          .map((s) => DropdownMenuItem<int>(
                                value: toInt(s['id']),
                                child: Text('${s['owner_name']} (${plateDisplay('${s['plate_number']}')})'),
                              ))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setS(() => selectedSubId = v);
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: validCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Bitiş Tarihi (YYYY-AA-GG, opsiyonel)',
                    hintText: 'Boş = Bugün geçerli',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('İptal')),
            ElevatedButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Eşleştir')),
          ],
        ),
      ),
    );
    if (ok == true) {
      await p.assignSubstitute(
        sessionId: exit.sessionId,
        subscriberId: selectedSubId,
        validUntil: validCtrl.text.trim().isEmpty ? null : validCtrl.text.trim(),
      );
    }
    validCtrl.dispose();
  }

  Future<void> _handleFreePass(
    BuildContext context,
    ParkingProvider p,
    ExitPreview exit,
  ) async {
    if (exit.isSubscriber && exit.serviceFee == 0) {
      await p.checkout(method: 'SUBSCRIBER', correctedPlate: _plateCtrl.text);
      return;
    }
    if (exit.hasGuestPass && exit.fee == 0 && exit.serviceFee == 0) {
      await p.checkout(method: 'GUEST_PASS', correctedPlate: _plateCtrl.text);
      return;
    }
    if ((exit.inGrace || exit.fee == 0) && exit.serviceFee == 0) {
      await p.checkout(method: 'FREE_GRACE', correctedPlate: _plateCtrl.text);
      return;
    }
    final noteCtrl = TextEditingController(text: 'Operatör ücretsiz muafiyet');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ücretsiz Geçiş Onayı'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${plateDisplay(exit.plate)} için ${money(exit.fee)} tutarındaki ücret muaf tutulup çıkış bariyeri açılacaktır.',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: noteCtrl,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Muafiyet Nedeni'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Vazgeç')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.amber,
              foregroundColor: const Color(0xFF1A1100),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Onayla & Bariyeri Aç'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await p.checkout(
        method: 'MANUAL_EXEMPT',
        correctedPlate: _plateCtrl.text,
        notes: noteCtrl.text,
      );
    }
    noteCtrl.dispose();
  }

  Widget _buildStandby(BuildContext context, ParkingProvider p) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AppColors.bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.directions_car_filled_outlined,
            size: 52,
            color: AppColors.textSecondary.withValues(alpha: 0.55),
          ),
          const SizedBox(height: 12),
          const Text(
            'Çıkış Kamerasında Araç Bekleniyor',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            p.featurePaidTariffs
                ? 'Çıkış kamerası bir plaka okuduğunda veya sağ listeden bir araç seçildiğinde tahsilat kartı burada otomatik açılır.'
                : 'Çıkış kamerası bir plaka okuduğunda veya sağ listeden bir araç seçildiğinde bariyer çıkış kontrolü burada otomatik açılır.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
          ),
          const SizedBox(height: 20),
          const Divider(),
          const SizedBox(height: 16),
          const Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Plaka ile Manuel Çıkış Başlat',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _lookupCtrl,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    hintText: 'Plaka girin (örn: 34KKS01)',
                    prefixIcon: Icon(Icons.search, size: 18),
                  ),
                  onSubmitted: (val) => p.lookupExitByPlate(val),
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: p.busy ? null : () => p.lookupExitByPlate(_lookupCtrl.text),
                child: const Text('Sorgula'),
              ),
            ],
          ),
          if (p.lastCheckoutSessionId != null) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                ElevatedButton.icon(
                  onPressed: () => p.printReceipt(p.lastCheckoutSessionId!),
                  icon: const Icon(Icons.print_outlined, size: 17),
                  label: Text(
                    'Son Fişi Yazdır (F9 • ${plateDisplay(p.lastCheckoutPlate)})',
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () => p.openExternalUrl(p.receiptUrl(p.lastCheckoutSessionId!)),
                  icon: const Icon(Icons.receipt_long_outlined, size: 17),
                  label: const Text('HTML Önizle'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _InfoTile extends StatelessWidget {
  final String label;
  final String value;
  final Color? highlight;

  const _InfoTile({required this.label, required this.value, this.highlight});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: AppColors.textSecondary,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              color: highlight ?? AppColors.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _FuzzyBanner extends StatefulWidget {
  final String readPlate;
  final String? exitReadImage;
  final dynamic liveExitBytes;
  final List<ExitPreview> candidates;
  final void Function(ExitPreview) onSelect;

  const _FuzzyBanner({
    required this.readPlate,
    this.exitReadImage,
    this.liveExitBytes,
    required this.candidates,
    required this.onSelect,
  });

  @override
  State<_FuzzyBanner> createState() => _FuzzyBannerState();
}

class _FuzzyBannerState extends State<_FuzzyBanner> {
  bool _showRear = false;

  @override
  Widget build(BuildContext context) {
    final hasAnyRear = widget.candidates.any(
      (c) => (c.entryRearImage ?? '').isNotEmpty || (c.exitRearImage ?? '').isNotEmpty,
    );
    final showRear = _showRear && hasAnyRear;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.amber.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.amber),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.auto_fix_high, color: AppColors.amber, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Yakın Plaka Eşleşmesi — Çıkışta Okunan: ${plateDisplay(widget.readPlate)}',
                  style: TextStyle(
                    color: AppColors.amber,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
              ),
              if (hasAnyRear)
                OutlinedButton.icon(
                  onPressed: () => setState(() => _showRear = !_showRear),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.cameraswitch_outlined, size: 14),
                  label: Text(
                    showRear ? 'Ön Kamera' : 'Arka Kamera',
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Aday aracın giriş ve çıkış fotoğraflarını karşılaştırıp doğru eşleşmeyi seçin (fotoğrafa tıklayarak büyütebilirsiniz):',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < widget.candidates.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            _buildCandidateCard(widget.candidates[i], isBest: i == 0, showRear: showRear),
          ],
        ],
      ),
    );
  }

  Widget _buildCandidateCard(ExitPreview c, {required bool isBest, required bool showRear}) {
    final entryImg = showRear ? c.entryRearImage : c.entryImage;
    final exitImg = showRear ? c.exitRearImage : (c.exitImage ?? widget.exitReadImage);
    final useLiveExit = !showRear && (exitImg == null || exitImg.isEmpty) ? widget.liveExitBytes : null;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isBest ? AppColors.green : AppColors.border,
          width: isBest ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PlateBadge(
                    plate: c.plate,
                    countryCode: c.countryCode,
                    isForeign: c.isForeignPlate,
                  ),
                  const SizedBox(width: 8),
                  _PlateDiffInline(
                    readPlate: widget.readPlate,
                    candidatePlate: c.plate,
                  ),
                ],
              ),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (isBest)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.green.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppColors.green),
                      ),
                      child: Text(
                        'EN GÜÇLÜ ADAY',
                        style: TextStyle(
                          color: AppColors.green,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppColors.bg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Text(
                      'Fark: ${c.distance ?? 1}',
                      style: TextStyle(
                        color: AppColors.amber,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 126,
            child: Row(
              children: [
                Expanded(
                  child: CaptureImage(
                    imagePath: entryImg,
                    placeholder: showRear ? 'Arka giriş fotoğrafı yok' : 'Giriş fotoğrafı yok',
                    badgeText: showRear ? 'ADAY GİRİŞ (ARKA)' : 'ADAY GİRİŞ FOTOĞRAFI',
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: CaptureImage(
                    imagePath: exitImg,
                    liveBytes: useLiveExit,
                    placeholder: showRear ? 'Arka çıkış fotoğrafı yok' : 'Çıkış fotoğrafı yok',
                    badgeText: showRear ? 'ÇIKIŞ ANLIK (ARKA)' : 'ÇIKIŞ ANLIK FOTOĞRAFI',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 10,
                  runSpacing: 2,
                  children: [
                    Text(
                      'Giriş: ${fmtDateTime(c.entryTime)}',
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
                    ),
                    Text(
                      'Süre: ${c.durationText}',
                      style: TextStyle(color: AppColors.blue, fontSize: 11.5, fontWeight: FontWeight.w700),
                    ),
                    Text(
                      c.isSubscriber ? 'Abone' : money(c.fee),
                      style: TextStyle(
                        color: c.isSubscriber ? AppColors.green : AppColors.amber,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                onPressed: () => widget.onSelect(c),
                style: ElevatedButton.styleFrom(
                  backgroundColor: isBest ? AppColors.green : AppColors.amber,
                  foregroundColor: const Color(0xFF0A140E),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                ),
                icon: const Icon(Icons.check_circle_outline, size: 16),
                label: const Text('Bu Aracı Seç', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlateDiffInline extends StatelessWidget {
  final String readPlate;
  final String candidatePlate;

  const _PlateDiffInline({
    required this.readPlate,
    required this.candidatePlate,
  });

  @override
  Widget build(BuildContext context) {
    final maxLen = readPlate.length > candidatePlate.length
        ? readPlate.length
        : candidatePlate.length;
    final spans = <InlineSpan>[];
    for (var i = 0; i < maxLen; i++) {
      final chCand = i < candidatePlate.length ? candidatePlate[i] : '';
      final chRead = i < readPlate.length ? readPlate[i] : '';
      if (chCand.isEmpty) continue;
      final isDiff = chCand != chRead;
      spans.add(
        TextSpan(
          text: chCand,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontWeight: FontWeight.w900,
            fontSize: 13,
            color: isDiff ? AppColors.amber : AppColors.textSecondary,
            backgroundColor: isDiff ? AppColors.amber.withValues(alpha: 0.22) : null,
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.bg,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: AppColors.border),
      ),
      child: RichText(text: TextSpan(children: spans)),
    );
  }
}

class _NoMatchBanner extends StatelessWidget {
  final String plate;
  final VoidCallback onManualOpen;

  const _NoMatchBanner({required this.plate, required this.onManualOpen});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.red.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.red),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: AppColors.red),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Kayıt Bulunamadı: ${plateDisplay(plate)}',
                  style: TextStyle(color: AppColors.red, fontWeight: FontWeight.w800),
                ),
                Text(
                  'Sağdaki listeden aracı seçebilir veya çıkış bariyerini manuel açabilirsiniz.',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: onManualOpen,
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.red,
              side: BorderSide(color: AppColors.red),
            ),
            child: const Text('Manuel Aç'),
          ),
        ],
      ),
    );
  }
}
