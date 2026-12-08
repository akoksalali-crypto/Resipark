import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/theme.dart';
import '../state/parking_provider.dart';

typedef _QrModuleSpec = ({
  String path,
  String shortTitle,
  String fullTitle,
  IconData icon,
  Color color,
});

/// Backend'in `/api/parking/qr` ucundan aldığı matrisi harici paket olmadan net çizen tek-seçimli QR merkezi.
class QrCodeDialog extends StatefulWidget {
  final String initialPath;
  final String? title;
  final String? url;
  final String? secondaryUrl;

  const QrCodeDialog({
    super.key,
    this.initialPath = '/cashier',
    this.title,
    this.url,
    this.secondaryUrl,
  });

  @override
  State<QrCodeDialog> createState() => _QrCodeDialogState();
}

class _QrCodeDialogState extends State<QrCodeDialog> {
  List<List<int>>? _matrix;
  String? _error;
  late String _selectedPath = widget.initialPath;
  bool _useMdns = false;
  String? _selectedLanIp;

  List<_QrModuleSpec> get _modules => [
        (
          path: '/cashier',
          shortTitle: 'Web Kasa',
          fullTitle: 'Web Kasa (İçeride Tahsilat)',
          icon: Icons.point_of_sale,
          color: AppColors.green,
        ),
        (
          path: '/display',
          shortTitle: 'Ücret Ekranı',
          fullTitle: 'Müşteri Ücret Ekranı',
          icon: Icons.tv,
          color: AppColors.purple,
        ),
        (
          path: '/wash',
          shortTitle: 'Yıkama',
          fullTitle: 'Yıkama & Ek Hizmet Tableti',
          icon: Icons.local_car_wash_outlined,
          color: AppColors.blue,
        ),
        (
          path: '/tariffs',
          shortTitle: 'Tarifeler',
          fullTitle: 'Fiyat Tarifesi Panosu',
          icon: Icons.payments_outlined,
          color: AppColors.amber,
        ),
        (
          path: '/portal',
          shortTitle: 'Abone Portalı',
          fullTitle: 'Online Abone Portalı (QR Yenileme)',
          icon: Icons.phone_iphone,
          color: AppColors.green,
        ),
      ];

  _QrModuleSpec get _currentModule => _modules.firstWhere(
        (m) => m.path == _selectedPath,
        orElse: () => _modules.first,
      );

  String _resolveBase(ParkingProvider p, {required bool mdns}) {
    if (mdns) return p.mdnsBaseUrl;
    if (_selectedLanIp != null && _selectedLanIp!.isNotEmpty) {
      final port = p.networkInfo['api_port'] ?? 8000;
      return 'http://$_selectedLanIp:$port';
    }
    return p.lanBaseUrl;
  }

  String _activeUrl(ParkingProvider p) {
    if (widget.url != null) {
      if (_useMdns && widget.secondaryUrl != null && widget.secondaryUrl!.isNotEmpty) {
        return widget.secondaryUrl!;
      }
      return widget.url!;
    }
    return '${_resolveBase(p, mdns: _useMdns)}$_selectedPath';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final p = context.read<ParkingProvider>();
      if (p.networkInfo.isEmpty && widget.url == null) {
        p.refreshNetwork().whenComplete(() {
          if (mounted) _load();
        });
      } else {
        _load();
      }
    });
  }

  Future<void> _load() async {
    final p = context.read<ParkingProvider>();
    final target = _activeUrl(p);
    setState(() {
      _matrix = null;
      _error = null;
    });
    try {
      final res = await p.api.get(
        '/api/parking/qr',
        query: {'text': target},
      );
      if (!mounted) return;
      if (res is Map && res['matrix'] is List) {
        final rows = (res['matrix'] as List)
            .whereType<List>()
            .map((r) => r.map((v) => v == 1 || v == true ? 1 : 0).toList())
            .toList();
        setState(() => _matrix = rows);
      } else {
        setState(() => _error = 'QR verisi okunamadı.');
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    final activeUrl = _activeUrl(p);
    final customMode = widget.url != null;
    final lanIps = customMode ? const <String>[] : p.lanIps;
    final hasMdnsAlt = customMode
        ? (widget.secondaryUrl != null && widget.secondaryUrl != widget.url)
        : (p.mdnsBaseUrl != p.lanBaseUrl);
    final lanDisabled = p.networkInfo.isNotEmpty && p.networkInfo['lan_listening'] == false;
    final current = _currentModule;

    return AlertDialog(
      title: Row(
        children: [
          Icon(customMode ? Icons.qr_code_2 : current.icon, color: customMode ? AppColors.blue : current.color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              customMode ? widget.title! : 'Tablet QR — ${current.fullTitle}',
              style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!customMode) ...[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: _modules.map((m) {
                    final selected = m.path == _selectedPath;
                    return ChoiceChip(
                      selected: selected,
                      avatar: Icon(m.icon, size: 15, color: selected ? m.color : AppColors.textSecondary),
                      label: Text(
                        m.shortTitle,
                        style: TextStyle(fontSize: 12, fontWeight: selected ? FontWeight.w800 : FontWeight.w600),
                      ),
                      onSelected: (_) {
                        if (m.path != _selectedPath) {
                          setState(() => _selectedPath = m.path);
                          _load();
                        }
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 10),
              ],
              if (lanDisabled) ...[
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.red.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.red),
                  ),
                  child: Text(
                    'Uyarı: Sunucu şu an 127.0.0.1 dinliyor. Tabletlerin bağlanabilmesi için Sunucu → Ayarlar içinden API_HOST=0.0.0.0 yapın.',
                    style: TextStyle(color: AppColors.red, fontSize: 11.5, fontWeight: FontWeight.w700),
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
              if (hasMdnsAlt) ...[
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'ip', label: Text('LAN IP')),
                    ButtonSegment(value: 'host', label: Text('Bilgisayar Adı')),
                  ],
                  selected: {_useMdns ? 'host' : 'ip'},
                  onSelectionChanged: (sel) {
                    final next = sel.first == 'host';
                    if (next != _useMdns) {
                      setState(() => _useMdns = next);
                      _load();
                    }
                  },
                ),
                const SizedBox(height: 8),
              ],
              if (!_useMdns && lanIps.length > 1) ...[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final ip in lanIps)
                      ChoiceChip(
                        selected: (_selectedLanIp ?? p.lanIp) == ip,
                        label: Text(ip, style: const TextStyle(fontSize: 11, fontFamily: 'Consolas')),
                        onSelected: (_) {
                          setState(() => _selectedLanIp = ip);
                          _load();
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 10),
              ] else
                const SizedBox(height: 4),
              Container(
                width: 232,
                height: 232,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.border),
                ),
                child: _error != null
                    ? Center(
                        child: Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: AppColors.red, fontSize: 12),
                        ),
                      )
                    : _matrix == null
                        ? const Center(child: CircularProgressIndicator())
                        : CustomPaint(
                            painter: _QrPainter(_matrix!),
                            size: const Size(204, 204),
                          ),
              ),
              const SizedBox(height: 12),
              SelectableText(
                activeUrl,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppColors.blue,
                  fontFamily: 'Consolas',
                  fontWeight: FontWeight.w700,
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Yalnızca seçili ekranın QR kodu gösterilir. Tabletten okutun; Chrome → "Ana ekrana ekle" ile tam ekran uygulama yapabilirsiniz.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: () {
            final svgUrl = '${p.serverUrl}/api/parking/qr.svg?text=${Uri.encodeComponent(activeUrl)}';
            p.openExternalUrl(svgUrl);
          },
          icon: const Icon(Icons.print_outlined, size: 16),
          label: const Text('Yazdır (SVG)'),
        ),
        TextButton.icon(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: activeUrl));
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              SnackBar(content: Text('Adres kopyalandı: $activeUrl')),
            );
          },
          icon: const Icon(Icons.copy, size: 16),
          label: const Text('Kopyala'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Kapat'),
        ),
      ],
    );
  }
}

class _QrPainter extends CustomPainter {
  final List<List<int>> matrix;
  const _QrPainter(this.matrix);

  @override
  void paint(Canvas canvas, Size size) {
    final n = matrix.length;
    if (n == 0) return;
    final cellW = size.width / n;
    final cellH = size.height / n;
    final paint = Paint()
      ..color = const Color(0xFF0B1019)
      ..style = PaintingStyle.fill;
    for (var r = 0; r < n; r++) {
      final row = matrix[r];
      for (var c = 0; c < row.length; c++) {
        if (row[c] == 1) {
          canvas.drawRect(
            Rect.fromLTWH(c * cellW, r * cellH, cellW + 0.35, cellH + 0.35),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) => oldDelegate.matrix != matrix;
}
