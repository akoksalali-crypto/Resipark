import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/theme.dart';
import '../state/parking_provider.dart';
import 'pin_dialog.dart';

/// Donanım bağlamadan uçtan uca test için sağ çekmece.
class SimulationDrawer extends StatefulWidget {
  const SimulationDrawer({super.key});

  @override
  State<SimulationDrawer> createState() => _SimulationDrawerState();
}

class _SimulationDrawerState extends State<SimulationDrawer> {
  final TextEditingController _plateCtrl = TextEditingController(text: '34KKS01');
  bool _ignoreCooldown = false;
  String _cameraRole = 'FRONT';
  bool _running = false;
  Map<String, dynamic>? _lastResult;
  String? _error;

  static const _quickPlates = ['34KKS01', '06ABC123', '35AB777', '34KKS07'];

  @override
  void dispose() {
    _plateCtrl.dispose();
    super.dispose();
  }

  Future<void> _trigger(String gate) async {
    final p = context.read<ParkingProvider>();
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      final res = await p.simulatePlate(
        gate: gate,
        plate: _plateCtrl.text,
        ignoreCooldown: _ignoreCooldown,
        cameraRole: _cameraRole,
      );
      if (mounted) setState(() => _lastResult = res);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ParkingProvider>();
    final grace = p.settings['grace_period_minutes'] ?? '15';

    return Drawer(
      width: 390,
      backgroundColor: AppColors.surface,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: AppColors.surfaceAlt,
                border: Border(bottom: BorderSide(color: AppColors.border)),
              ),
              child: Row(
                children: [
                  Icon(Icons.science_outlined, color: AppColors.amber),
                  const SizedBox(width: 8),
                  const Text(
                    'Test / Plaka Simülasyonu',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Kamera ve bariyer donanımı olmadan MOCK modda giriş/çıkış akışını test edebilirsiniz.',
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _plateCtrl,
                      textCapitalization: TextCapitalization.characters,
                      style: const TextStyle(
                        fontFamily: 'Consolas',
                        fontWeight: FontWeight.w800,
                        fontSize: 17,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Test Plakası',
                        hintText: 'Örn: 34KKS01',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: _quickPlates
                          .map(
                            (pl) => ActionChip(
                              backgroundColor: AppColors.surfaceAlt,
                              label: Text(
                                pl,
                                style: const TextStyle(fontFamily: 'Consolas', fontSize: 12),
                              ),
                              onPressed: () => setState(() => _plateCtrl.text = pl),
                            ),
                          )
                          .toList(),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        const Text('Kamera Rolü:', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: const Text('Ön Kamera'),
                          selected: _cameraRole == 'FRONT',
                          onSelected: (_) => setState(() => _cameraRole = 'FRONT'),
                        ),
                        const SizedBox(width: 6),
                        ChoiceChip(
                          label: const Text('Arka Kamera'),
                          selected: _cameraRole == 'REAR',
                          onSelected: (_) => setState(() => _cameraRole = 'REAR'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    CheckboxListTile(
                      value: _ignoreCooldown,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text(
                        'Çift tetikleme (cooldown) yoksay',
                        style: TextStyle(fontSize: 13),
                      ),
                      onChanged: (v) => setState(() => _ignoreCooldown = v ?? false),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 44,
                            child: ElevatedButton.icon(
                              onPressed: _running ? null : () => _trigger('ENTRY'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.green,
                                foregroundColor: const Color(0xFF041B0B),
                              ),
                              icon: const Icon(Icons.login, size: 18),
                              label: const Text('GİRİŞ TETİKLE'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SizedBox(
                            height: 44,
                            child: ElevatedButton.icon(
                              onPressed: _running ? null : () => _trigger('EXIT'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.blue,
                                foregroundColor: const Color(0xFF041421),
                              ),
                              icon: const Icon(Icons.logout, size: 18),
                              label: const Text('ÇIKIŞ TETİKLE'),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    const Divider(),
                    const SizedBox(height: 12),

                    // Hızlı cayma süresi & cooldown yardımcıları
                    Text(
                      'Hızlı Test Ayarları (Mevcut Cayma: $grace dk)',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () async {
                              if (await ensureAdminUnlocked(context) && context.mounted) {
                                await p.updateSetting('grace_period_minutes', '0');
                              }
                            },
                            child: const Text('Cayma: 0 dk'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () async {
                              if (await ensureAdminUnlocked(context) && context.mounted) {
                                await p.updateSetting('grace_period_minutes', '15');
                              }
                            },
                            child: const Text('Cayma: 15 dk'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: p.resetCooldown,
                      icon: const Icon(Icons.restart_alt, size: 17),
                      label: const Text('Cooldown Önbelleğini Sıfırla'),
                    ),

                    if (_error != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.red.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppColors.red),
                        ),
                        child: Text(_error!, style: TextStyle(color: AppColors.red)),
                      ),
                    ],
                    if (_lastResult != null) ...[
                      const SizedBox(height: 14),
                      const Text(
                        'Son Simülasyon Yanıtı',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.bg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Durum: ${_lastResult!['status']}',
                              style: TextStyle(
                                color: AppColors.amber,
                                fontWeight: FontWeight.w800,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 4),
                            SelectableText(
                              const JsonEncoder.withIndent('  ').convert({
                                'plate': _lastResult!['plate_number'],
                                'fee': _lastResult!['fee'],
                                'payment_method': _lastResult!['payment_method'],
                                'barrier': _lastResult!['barrier'],
                              }),
                              style: TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 11.5,
                                color: AppColors.textSecondary,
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
      ),
    );
  }
}
