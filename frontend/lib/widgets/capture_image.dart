import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../core/config.dart';
import '../core/theme.dart';

/// Canlı kamera karesi veya yakalanan kanıt fotoğrafı kutusu (tıklanınca büyür).
class CaptureImage extends StatelessWidget {
  final String? imagePath;
  final Uint8List? liveBytes;
  final String placeholder;
  final double? height;
  final String? badgeText;
  final BoxFit fit;

  const CaptureImage({
    super.key,
    this.imagePath,
    this.liveBytes,
    required this.placeholder,
    this.height,
    this.badgeText,
    this.fit = BoxFit.cover,
  });

  @override
  Widget build(BuildContext context) {
    final url = AppConfig.imageUrl(imagePath);
    final hasImage = liveBytes != null || url.isNotEmpty;

    Widget content;
    if (liveBytes != null) {
      content = Image.memory(
        liveBytes!,
        fit: fit,
        gaplessPlayback: true,
        width: double.infinity,
        height: double.infinity,
      );
    } else if (url.isNotEmpty) {
      content = Image.network(
        url,
        fit: fit,
        width: double.infinity,
        height: double.infinity,
        errorBuilder: (_, _, _) => _placeholderWidget(),
      );
    } else {
      content = _placeholderWidget();
    }

    final box = Container(
      height: height,
      width: double.infinity,
      decoration: BoxDecoration(
        color: AppColors.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          content,
          if (badgeText != null && badgeText!.isNotEmpty)
            Positioned(
              left: 8,
              top: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: AppColors.border),
                ),
                child: Text(
                  badgeText!,
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          if (hasImage)
            Positioned(
              right: 8,
              bottom: 8,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Icon(Icons.zoom_in, size: 16, color: AppColors.textPrimary),
              ),
            ),
        ],
      ),
    );

    if (!hasImage) return box;

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => _openPreview(context, url),
      child: box,
    );
  }

  Widget _placeholderWidget() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.videocam_off_outlined, size: 30, color: AppColors.textSecondary),
            const SizedBox(height: 6),
            Text(
              placeholder,
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  void _openPreview(BuildContext context, String url) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: SizedBox(
          width: 900,
          height: 600,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                child: Row(
                  children: [
                    Text(
                      badgeText ?? 'Görüntü Önizleme',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
              ),
              const Divider(),
              Expanded(
                child: InteractiveViewer(
                  minScale: 0.8,
                  maxScale: 4.0,
                  child: Center(
                    child: liveBytes != null
                        ? Image.memory(liveBytes!, fit: BoxFit.contain)
                        : Image.network(url, fit: BoxFit.contain),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
