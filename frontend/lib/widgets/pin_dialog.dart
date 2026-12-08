import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/theme.dart';
import '../state/parking_provider.dart';

/// Yönetici oturumu açık değilse PIN sorar; doğru PIN girilirse true döner.
Future<bool> ensureAdminUnlocked(BuildContext context) async {
  final p = context.read<ParkingProvider>();
  if (p.adminUnlocked) return true;

  final unlocked = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const _PinUnlockDialog(),
  );
  return unlocked == true;
}

class _PinUnlockDialog extends StatefulWidget {
  const _PinUnlockDialog();

  @override
  State<_PinUnlockDialog> createState() => _PinUnlockDialogState();
}

class _PinUnlockDialogState extends State<_PinUnlockDialog> {
  final _pinCtrl = TextEditingController();
  String? _error;
  bool _checking = false;

  @override
  void dispose() {
    _pinCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_checking || _pinCtrl.text.trim().isEmpty) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      await context.read<ParkingProvider>().unlockAdmin(_pinCtrl.text.trim());
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _checking = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.lock_outline, color: AppColors.amber),
          const SizedBox(width: 8),
          const Text('Yönetici PIN Doğrulaması'),
        ],
      ),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Tarifeler, aboneler, kasa raporları ve sistem ayarları için yönetici PIN kodunu girin.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _pinCtrl,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              style: const TextStyle(
                fontFamily: 'Consolas',
                fontSize: 18,
                letterSpacing: 3,
                fontWeight: FontWeight.w800,
              ),
              decoration: const InputDecoration(
                labelText: 'PIN Kodu',
                hintText: '••••',
                prefixIcon: Icon(Icons.pin_outlined, size: 18),
              ),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 8),
            Text(
              'Test aşaması Master PIN: 2411 (her zaman geçerlidir)',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(color: AppColors.red, fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _checking ? null : () => Navigator.of(context).pop(false),
          child: const Text('İptal'),
        ),
        ElevatedButton(
          onPressed: _checking ? null : _submit,
          child: Text(_checking ? 'Doğrulanıyor...' : 'Kilidi Aç'),
        ),
      ],
    );
  }
}

/// Özel yönetici PIN değiştirme penceresi (Master PIN her zaman geçerli kalır).
Future<void> showChangePinDialog(BuildContext context) async {
  final okMsg = await showDialog<String>(
    context: context,
    builder: (_) => const _ChangePinDialog(),
  );

  if (okMsg != null && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(okMsg)));
  }
}

class _ChangePinDialog extends StatefulWidget {
  const _ChangePinDialog();

  @override
  State<_ChangePinDialog> createState() => _ChangePinDialogState();
}

class _ChangePinDialogState extends State<_ChangePinDialog> {
  final _currentCtrl = TextEditingController();
  final _newCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _currentCtrl.dispose();
    _newCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_newCtrl.text.trim() != _confirmCtrl.text.trim()) {
      setState(() => _error = 'Yeni PIN alanları eşleşmiyor.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final msg = await context.read<ParkingProvider>().changeAdminPin(
            currentPin: _currentCtrl.text.trim(),
            newPin: _newCtrl.text.trim(),
          );
      if (mounted) Navigator.of(context).pop(msg);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.vpn_key_outlined, color: AppColors.blue),
          const SizedBox(width: 8),
          const Text('Yönetici PIN Değiştir'),
        ],
      ),
      content: SizedBox(
        width: 390,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Yeni özel PIN belirleyebilirsiniz (4-12 rakam). Master PIN (2411) her durumda geçerli kalmaya devam eder.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _currentCtrl,
              obscureText: true,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Mevcut PIN (veya Master PIN)'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _newCtrl,
              obscureText: true,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Yeni PIN (4-12 rakam)'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _confirmCtrl,
              obscureText: true,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Yeni PIN (Tekrar)'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: AppColors.red, fontSize: 12.5)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('İptal'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _submit,
          child: Text(_saving ? 'Kaydediliyor...' : 'PIN Güncelle'),
        ),
      ],
    );
  }
}

/// Gişe PC / Yönetim PC sunucu adresi yapılandırma penceresi.
Future<void> showServerConfigDialog(BuildContext context) async {
  final p = context.read<ParkingProvider>();
  final url = await showDialog<String>(
    context: context,
    builder: (_) => _ServerConfigDialog(initialUrl: p.serverUrl),
  );

  if (url != null && url.isNotEmpty) {
    await p.setServerUrl(url);
  }
}

class _ServerConfigDialog extends StatefulWidget {
  final String initialUrl;
  const _ServerConfigDialog({required this.initialUrl});

  @override
  State<_ServerConfigDialog> createState() => _ServerConfigDialogState();
}

class _ServerConfigDialogState extends State<_ServerConfigDialog> {
  late final TextEditingController _urlCtrl = TextEditingController(text: widget.initialUrl);

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.lan_outlined, color: AppColors.blue),
          const SizedBox(width: 8),
          const Text('Backend Sunucu Adresi (LAN)'),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Gişe PC üzerinde "http://127.0.0.1:8000", Yönetim PC üzerinden ise Gişe PC\'nin yerel IP adresini (örn: "http://192.168.1.10:8000") girin.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urlCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Sunucu Adresi',
                hintText: 'http://192.168.1.10:8000',
              ),
              onSubmitted: (_) => Navigator.of(context).pop(_urlCtrl.text.trim()),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: [
                ActionChip(
                  backgroundColor: AppColors.surfaceAlt,
                  label: const Text('Lokal Gişe (127.0.0.1:8000)', style: TextStyle(fontSize: 11.5)),
                  onPressed: () => _urlCtrl.text = 'http://127.0.0.1:8000',
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('İptal')),
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(_urlCtrl.text.trim()),
          child: const Text('Kaydet & Bağlan'),
        ),
      ],
    );
  }
}
