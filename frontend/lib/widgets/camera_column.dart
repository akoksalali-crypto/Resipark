import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/formatters.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../state/parking_provider.dart';
import 'capture_image.dart';
import 'plate_badge.dart';

/// Kamera durum haritasındaki `width` / `height` alanlarından en-boy oranını hesaplar.
double cameraAspectRatioFromStatus(Map<String, dynamic> status) {
  final w = toDouble(status['width']);
  final h = toDouble(status['height']);
  if (w > 0 && h > 0) {
    return (w / h).clamp(1.1, 2.4).toDouble();
  }
  return 16 / 9;
}

/// Bağımsız Giriş Kamerası Kartı (sürükle-bırak ile sol/sağ/orta kolona taşınabilir).
class EntryCameraCard extends StatelessWidget {
  final Widget? dragHandle;
  final bool showManualBarrierButton;
  final bool showManualEntryButton;
  const EntryCameraCard({
    super.key,
    this.dragHandle,
    this.showManualBarrierButton = true,
    this.showManualEntryButton = true,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    return _GateCameraCard(
      gate: 'ENTRY',
      title: 'GİRİŞ KAMERASI',
      accent: AppColors.green,
      gateView: p.entryGate,
      liveBytes: p.entrySnapshot,
      camStatus: p.camerasStatus['ENTRY'] is Map
          ? Map<String, dynamic>.from(p.camerasStatus['ENTRY'] as Map)
          : const {},
      rearBytes: p.entryRearSnapshot,
      rearStatus: p.camerasStatus['ENTRY_REAR'] is Map
          ? Map<String, dynamic>.from(p.camerasStatus['ENTRY_REAR'] as Map)
          : const {},
      sideBySide: p.dualCameraSideBySide,
      onToggleSideBySide: () => p.setDualCameraSideBySide(!p.dualCameraSideBySide),
      dragHandle: dragHandle,
      onManualEntry: showManualEntryButton ? () => _showManualEntryDialog(context, p) : null,
      onManualBarrier: showManualBarrierButton ? () => _showManualBarrierDialog(context, p, 'ENTRY') : null,
    );
  }
}

/// Bağımsız Çıkış Kamerası Kartı (sürükle-bırak ile sol/sağ/orta kolona taşınabilir).
class ExitCameraCard extends StatelessWidget {
  final Widget? dragHandle;
  final bool showManualBarrierButton;
  const ExitCameraCard({
    super.key,
    this.dragHandle,
    this.showManualBarrierButton = true,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    return _GateCameraCard(
      gate: 'EXIT',
      title: 'ÇIKIŞ KAMERASI',
      accent: AppColors.blue,
      gateView: p.exitGate,
      liveBytes: p.exitSnapshot,
      camStatus: p.camerasStatus['EXIT'] is Map
          ? Map<String, dynamic>.from(p.camerasStatus['EXIT'] as Map)
          : const {},
      rearBytes: p.exitRearSnapshot,
      rearStatus: p.camerasStatus['EXIT_REAR'] is Map
          ? Map<String, dynamic>.from(p.camerasStatus['EXIT_REAR'] as Map)
          : const {},
      sideBySide: p.dualCameraSideBySide,
      onToggleSideBySide: () => p.setDualCameraSideBySide(!p.dualCameraSideBySide),
      dragHandle: dragHandle,
      onManualBarrier: showManualBarrierButton ? () => _showManualBarrierDialog(context, p, 'EXIT') : null,
    );
  }
}

/// Sol kolon sarmalayıcısı (geriye dönük uyumluluk için).
class CameraColumn extends StatelessWidget {
  final Widget? dragHandle;
  const CameraColumn({super.key, this.dragHandle});

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              if (dragHandle != null) ...[dragHandle!, const SizedBox(width: 4)],
              Icon(Icons.videocam_outlined, size: 15, color: AppColors.textSecondary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Kamera Görünümü',
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _CameraModePill(
                icon: Icons.crop_square_rounded,
                label: 'Tekil',
                selected: !p.dualCameraSideBySide,
                onTap: () => p.setDualCameraSideBySide(false),
              ),
              const SizedBox(width: 5),
              _CameraModePill(
                icon: Icons.view_column_rounded,
                label: 'Yan Yana',
                selected: p.dualCameraSideBySide,
                onTap: () => p.setDualCameraSideBySide(true),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        const Expanded(child: EntryCameraCard()),
        const SizedBox(height: 10),
        const Expanded(child: ExitCameraCard()),
      ],
    );
  }
}

Future<void> _showManualEntryDialog(BuildContext context, ParkingProvider p) async {
    final ctrl = TextEditingController(text: (p.entryGate.plate ?? '').trim());
    final keySlotCtrl = TextEditingController();
    var isForeign = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Manuel Araç Girişi'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Kamera plakayı okuyamadığında plakayı elle girerek giriş oturumu açar ve giriş bariyerini tetikler.',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Plaka',
                    hintText: 'Örn: 34ABC123 veya M-AB123',
                  ),
                  onSubmitted: (_) => Navigator.of(ctx).pop(true),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: keySlotCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Anahtar / Raf No (Vale - Opsiyonel)',
                    hintText: 'Örn: A12',
                  ),
                ),
                const SizedBox(height: 4),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: isForeign,
                  title: const Text('Yabancı / Özel Plaka Formatı', style: TextStyle(fontSize: 13)),
                  onChanged: (v) => setS(() => isForeign = v == true),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('İptal')),
            ElevatedButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Giriş Aç')),
          ],
        ),
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      await p.manualEntry(
        ctrl.text,
        isForeignPlate: isForeign,
        keySlot: keySlotCtrl.text,
      );
    }
    ctrl.dispose();
    keySlotCtrl.dispose();
  }

Future<void> _showManualBarrierDialog(
    BuildContext context,
    ParkingProvider p,
    String gate,
  ) async {
    final isEntry = gate == 'ENTRY';
    final plateCtrl = TextEditingController(
      text: isEntry ? (p.entryGate.plate ?? '').trim() : '',
    );
    final notesCtrl = TextEditingController(
      text: isEntry ? 'Güvenlik manuel giriş onayı' : 'Operatör manuel açma',
    );
    var isForeign = false;
    String? plateErr;

    void submit(BuildContext ctx, StateSetter setS) {
      if (isEntry) {
        final raw = plateCtrl.text.trim();
        final clean = isForeign
            ? raw.toUpperCase()
            : raw.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
        if (clean.length < 2) {
          setS(() => plateErr = 'Giriş için geçerli bir plaka girin.');
          return;
        }
      }
      Navigator.of(ctx).pop(true);
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Row(
            children: [
              Icon(
                isEntry ? Icons.login_rounded : Icons.warning_amber_rounded,
                color: isEntry ? AppColors.green : AppColors.red,
              ),
              const SizedBox(width: 8),
              Text(isEntry ? 'Giriş Bariyerini Aç' : 'Çıkış Bariyerini Manuel Aç'),
            ],
          ),
          content: SizedBox(
            width: 390,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isEntry
                      ? 'Plaka girildiğinde araç "İçerideki Araçlar" listesine eklenir, giriş bariyeri açılır ve çıkışta otomatik olarak çıkış yapılır.'
                      : 'Bu işlem oturum kapatmadan doğrudan çıkış bariyeri rölesine tetik gönderir ve denetim loguna kaydedilir.',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: plateCtrl,
                  autofocus: isEntry,
                  textCapitalization: TextCapitalization.characters,
                  decoration: InputDecoration(
                    labelText: isEntry ? 'Plaka (Zorunlu)' : 'Plaka (Opsiyonel)',
                    hintText: 'Örn: 34ABC123',
                    errorText: plateErr,
                  ),
                  onChanged: (_) {
                    if (plateErr != null) setS(() => plateErr = null);
                  },
                  onSubmitted: isEntry ? (_) => submit(ctx, setS) : null,
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: notesCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Açıklama / Neden',
                    hintText: 'Örn: Misafir / Kargo / Resmi araç',
                  ),
                ),
                if (isEntry) ...[
                  const SizedBox(height: 4),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: isForeign,
                    title: const Text(
                      'Yabancı / Özel Plaka Formatı',
                      style: TextStyle(fontSize: 13),
                    ),
                    onChanged: (v) => setS(() => isForeign = v == true),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Vazgeç')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: isEntry ? AppColors.green : AppColors.red,
                foregroundColor: Colors.white,
              ),
              onPressed: () => submit(ctx, setS),
              child: Text(isEntry ? 'GİRİŞİ AÇ & EKLE' : 'BARİYERİ AÇ'),
            ),
          ],
        ),
      ),
    );

    if (confirm == true) {
      if (isEntry) {
        await p.manualEntry(
          plateCtrl.text,
          isForeignPlate: isForeign,
          notes: notesCtrl.text,
        );
      } else {
        await p.manualOpenBarrier(
          gate,
          plate: plateCtrl.text,
          notes: notesCtrl.text,
        );
      }
    }
    plateCtrl.dispose();
    notesCtrl.dispose();
  }

class _CameraModePill extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _CameraModePill({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.blue : AppColors.textSecondary;
    return Material(
      color: selected ? AppColors.blue.withValues(alpha: 0.16) : AppColors.bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(7),
        side: BorderSide(color: selected ? AppColors.blue : AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: color),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GateCameraCard extends StatefulWidget {
  final String gate;
  final String title;
  final Color accent;
  final GateView gateView;
  final Uint8List? liveBytes;
  final Map<String, dynamic> camStatus;
  final Uint8List? rearBytes;
  final Map<String, dynamic> rearStatus;
  final bool sideBySide;
  final VoidCallback? onToggleSideBySide;
  final Widget? dragHandle;
  final VoidCallback? onManualEntry;
  final VoidCallback? onManualBarrier;

  const _GateCameraCard({
    required this.gate,
    required this.title,
    required this.accent,
    required this.gateView,
    required this.liveBytes,
    required this.camStatus,
    this.rearBytes,
    this.rearStatus = const {},
    this.sideBySide = false,
    this.onToggleSideBySide,
    this.dragHandle,
    this.onManualEntry,
    this.onManualBarrier,
  });

  @override
  State<_GateCameraCard> createState() => _GateCameraCardState();
}

class _GateCameraCardState extends State<_GateCameraCard> {
  bool _showRear = false;

  @override
  Widget build(BuildContext context) {
    final rearSrc = (widget.rearStatus['source'] ?? '').toString();
    final hasRear = rearSrc.isNotEmpty && rearSrc != 'DISABLED';
    final showSideBySide = widget.sideBySide && hasRear;
    final showingRear = _showRear && hasRear;

    final activeStatus = (!showSideBySide && showingRear) ? widget.rearStatus : widget.camStatus;
    final frontAspect = cameraAspectRatioFromStatus(widget.camStatus);
    final rearAspect = (toDouble(widget.rearStatus['width']) > 0 &&
            toDouble(widget.rearStatus['height']) > 0)
        ? cameraAspectRatioFromStatus(widget.rearStatus)
        : frontAspect;
    final activeAspect = showingRear ? rearAspect : frontAspect;
    final activeBytes = showingRear ? widget.rearBytes : widget.liveBytes;
    final frontConnected = widget.camStatus['connected'] == true;
    final rearConnected = widget.rearStatus['connected'] == true;
    final connected = showSideBySide ? (frontConnected || rearConnected) : (activeStatus['connected'] == true);
    final src = (activeStatus['source'] ?? '').toString();
    final fps = toDouble(activeStatus['fps']);
    final statusText = showSideBySide
        ? (frontConnected && rearConnected ? '2/2 Canlı' : (connected ? 'Canlı' : 'Beklemede'))
        : (connected
            ? (fps > 0 ? 'Canlı ${fps.toStringAsFixed(0)} FPS' : 'Bağlı')
            : (src == 'MOCK_VIDEO' ? 'MOCK Hazır' : 'Beklemede'));
    final dotColor = connected
        ? AppColors.green
        : (src == 'MOCK_VIDEO' ? AppColors.amber : AppColors.textSecondary);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Başlık
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (widget.dragHandle != null) ...[
                  widget.dragHandle!,
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 4,
                            height: 16,
                            decoration: BoxDecoration(
                              color: widget.accent,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              widget.title,
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.bg,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                statusText,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                                style: TextStyle(fontSize: 10.5, color: AppColors.textSecondary),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (hasRear && !showSideBySide)
                        Material(
                          color: (showingRear ? AppColors.purple : AppColors.blue).withValues(alpha: 0.16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                            side: BorderSide(color: showingRear ? AppColors.purple : AppColors.blue),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => setState(() => _showRear = !_showRear),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              child: Text(
                                showingRear ? 'Arka' : 'Ön',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  color: showingRear ? AppColors.purple : AppColors.blue,
                                ),
                              ),
                            ),
                          ),
                        )
                      else if (showSideBySide)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppColors.purple.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: AppColors.purple),
                          ),
                          child: Text(
                            'Ön + Arka',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: AppColors.purple,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (widget.onToggleSideBySide != null) ...[
                  const SizedBox(width: 4),
                  Tooltip(
                    message: widget.sideBySide
                        ? 'Tekil kamera görünümüne geç'
                        : 'Yan Yana (Ön + Arka) görünümüne geç',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: widget.onToggleSideBySide,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          widget.sideBySide ? Icons.view_column_rounded : Icons.crop_square_rounded,
                          size: 16,
                          color: widget.sideBySide ? AppColors.blue : AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
                if (widget.onManualEntry != null) ...[
                  const SizedBox(width: 6),
                  SizedBox(
                    height: 26,
                    child: OutlinedButton.icon(
                      onPressed: widget.onManualEntry,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      icon: Icon(Icons.add, size: 14, color: AppColors.green),
                      label: const Text('Manuel Giriş', style: TextStyle(fontSize: 11)),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),

            // Kamera Görüntüsü (en-boy oranı korunur, kırpma yapılmaz)
            Expanded(
              child: showSideBySide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: Center(
                            child: AspectRatio(
                              aspectRatio: frontAspect,
                              child: CaptureImage(
                                imagePath: widget.gateView.image,
                                liveBytes: widget.liveBytes,
                                fit: BoxFit.contain,
                                placeholder: 'Ön kamera bekleniyor',
                                badgeText: '${widget.gate == 'ENTRY' ? 'GİRİŞ' : 'ÇIKIŞ'} ÖN',
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Center(
                            child: AspectRatio(
                              aspectRatio: rearAspect,
                              child: CaptureImage(
                                imagePath: null,
                                liveBytes: widget.rearBytes,
                                fit: BoxFit.contain,
                                placeholder: 'Arka kamera bekleniyor',
                                badgeText: '${widget.gate == 'ENTRY' ? 'GİRİŞ' : 'ÇIKIŞ'} ARKA',
                              ),
                            ),
                          ),
                        ),
                      ],
                    )
                  : Center(
                      child: AspectRatio(
                        aspectRatio: activeAspect,
                        child: CaptureImage(
                          imagePath: showingRear ? null : widget.gateView.image,
                          liveBytes: activeBytes,
                          fit: BoxFit.contain,
                          placeholder: src == 'MOCK_VIDEO'
                              ? 'Kamera bağlantısı yapılandırılmadı\nSite Ayarları üzerinden kamera adresi girin'
                              : 'Kamera görüntüsü bekleniyor',
                          badgeText:
                              '${widget.gate == 'ENTRY' ? 'GİRİŞ' : 'ÇIKIŞ'} (${showingRear ? 'ARKA' : 'ÖN'})',
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 8),

            // Son Okunan Plaka Bilgisi
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.surfaceAlt,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(
                  color: widget.gateView.warning ? AppColors.amber : AppColors.border,
                ),
              ),
              child: Row(
                children: [
                  if (widget.gateView.plate != null)
                    PlateBadge(
                      plate: widget.gateView.plate!,
                      countryCode: widget.gateView.countryCode,
                      isForeign: widget.gateView.isForeign,
                    )
                  else
                    Text(
                      'Okuma bekleniyor',
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.gateView.at != null)
                          Text(
                            '${fmtTime(widget.gateView.at)}'
                            '${widget.gateView.confidence != null ? ' • %${(widget.gateView.confidence! * 100).round()}' : ''}',
                            style: TextStyle(
                              fontSize: 11,
                              color: AppColors.textSecondary,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        if (widget.gateView.note != null && widget.gateView.note!.isNotEmpty)
                          Text(
                            widget.gateView.note!,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: widget.gateView.warning
                                  ? AppColors.amber
                                  : (widget.gateView.ignored
                                      ? AppColors.blue
                                      : AppColors.textPrimary),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (widget.onManualBarrier != null) ...[
              const SizedBox(height: 8),

              // Kırmızı Onaylı Manuel Bariyer Aç Butonu
              SizedBox(
                height: 38,
                child: ElevatedButton.icon(
                  onPressed: widget.onManualBarrier,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.red.withValues(alpha: 0.16),
                    foregroundColor: AppColors.red,
                    side: BorderSide(color: AppColors.red),
                  ),
                  icon: const Icon(Icons.sensor_door_outlined, size: 17),
                  label: Text(
                    widget.gate == 'ENTRY'
                        ? 'Giriş Bariyerini Manuel Aç'
                        : 'Çıkış Bariyerini Manuel Aç',
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
