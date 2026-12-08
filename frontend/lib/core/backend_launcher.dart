import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'config.dart';

typedef BackendLaunchTarget = ({
  String executable,
  List<String> args,
  String workingDir,
});

/// Gişe PC kurulumunda veya geliştirme ortamında yerel backend yaşam döngüsünü
/// yönetir (başlat, yeniden başlat, durdur) ve çevrimdışı disk logunu okur.
class BackendLauncher {
  static bool isLocalServerUrl([String? url]) {
    final uri = Uri.tryParse((url ?? AppConfig.apiBase).trim());
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    return host == '127.0.0.1' || host == 'localhost';
  }

  static bool get hasLocalBackendTarget => _resolveLaunchTarget() != null;

  static Future<bool> isBackendHealthy([
    String? baseUrl,
    Duration timeout = const Duration(milliseconds: 900),
  ]) async {
    final target = (baseUrl ?? AppConfig.apiBase).trim();
    if (target.isEmpty) return false;
    try {
      final res = await http
          .get(Uri.parse('$target/api/health'))
          .timeout(timeout);
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _isBackendResponsiveBeforeLaunch() async {
    if (await isBackendHealthy(null, const Duration(milliseconds: 2000))) {
      return true;
    }
    await Future<void>.delayed(const Duration(milliseconds: 350));
    return isBackendHealthy(null, const Duration(milliseconds: 2000));
  }

  static Future<void> ensureLocalBackendRunning() async {
    if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    if (!isLocalServerUrl()) return;

    final target = _resolveLaunchTarget();
    if (target == null) return;
    if (await _isBackendResponsiveBeforeLaunch()) return;

    try {
      await Process.start(
        target.executable,
        [...target.args, '--quiet-dup'],
        workingDirectory: target.workingDir,
        mode: ProcessStartMode.detached,
      );
    } catch (_) {}
  }

  static Future<({bool ok, String message})> startLocalBackend() async {
    if (!Platform.isWindows) {
      return (ok: false, message: 'Yerel süreç yönetimi yalnızca Windows üzerinde desteklenir.');
    }
    if (!isLocalServerUrl()) {
      return (ok: false, message: 'Uzak sunucu adresi (${AppConfig.apiBase}) buradan başlatılamaz.');
    }
    if (await _isBackendResponsiveBeforeLaunch()) {
      return (ok: true, message: 'Yerel sunucu zaten çalışıyor.');
    }
    final target = _resolveLaunchTarget();
    if (target == null) {
      return (ok: false, message: 'Yerel backend yürütülebilir dosyası bulunamadı.');
    }

    try {
      await Process.start(
        target.executable,
        [...target.args, '--quiet-dup'],
        workingDirectory: target.workingDir,
        mode: ProcessStartMode.detached,
      );
    } catch (e) {
      return (ok: false, message: 'Sunucu başlatılamadı: $e');
    }

    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (await isBackendHealthy()) {
        return (ok: true, message: 'Yerel sunucu başlatıldı ve hazır.');
      }
    }
    return (ok: false, message: 'Sunucu başlatma zaman aşımına uğradı; logları kontrol edin.');
  }

  static Future<({bool ok, String message})> stopLocalBackend({
    Future<void> Function()? gracefulApiStop,
  }) async {
    if (!Platform.isWindows) {
      return (ok: false, message: 'Yerel süreç yönetimi yalnızca Windows üzerinde desteklenir.');
    }
    if (gracefulApiStop != null) {
      try {
        await gracefulApiStop();
      } catch (_) {}
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 450));
        if (!await isBackendHealthy()) {
          return (ok: true, message: 'Yerel sunucu güvenli şekilde kapatıldı.');
        }
      }
    }

    final target = _resolveLaunchTarget();
    if (target != null) {
      final wdPattern = target.workingDir.replaceAll("'", "''");
      final isExe = target.executable.toLowerCase().endsWith('smartpark_backend.exe');
      final psCmd = isExe
          ? "Get-Process -Name 'smartpark_backend' -ErrorAction SilentlyContinue | Stop-Process -Force"
          : "Get-CimInstance Win32_Process | Where-Object { (\$_.Name -eq 'pythonw.exe' -or \$_.Name -eq 'python.exe') -and \$_.CommandLine -like '*main.py*' -and \$_.ExecutablePath -like '$wdPattern*' } | ForEach-Object { Stop-Process -Id \$_.ProcessId -Force }";
      try {
        await Process.run('powershell', ['-NoProfile', '-Command', psCmd]);
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 700));
    }

    if (!await isBackendHealthy()) {
      return (ok: true, message: 'Yerel sunucu kapatıldı.');
    }
    return (ok: false, message: 'Sunucu kapatılamadı.');
  }

  static Future<({bool ok, String message})> restartLocalBackend({
    Future<void> Function()? gracefulApiStop,
  }) async {
    final stopped = await stopLocalBackend(gracefulApiStop: gracefulApiStop);
    if (!stopped.ok) return stopped;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    return startLocalBackend();
  }

  static File? findLocalLogFile() {
    final candidates = <File>[];
    final target = _resolveLaunchTarget();
    if (target != null) {
      candidates.add(
        File('${target.workingDir}${Platform.pathSeparator}storage${Platform.pathSeparator}logs${Platform.pathSeparator}backend.log'),
      );
    }
    final programData = Platform.environment['PROGRAMDATA'] ?? r'C:\ProgramData';
    candidates.add(
      File('$programData${Platform.pathSeparator}Resipark${Platform.pathSeparator}storage${Platform.pathSeparator}logs${Platform.pathSeparator}backend.log'),
    );
    for (final f in candidates) {
      if (f.existsSync()) return f;
    }
    return null;
  }

  static Future<List<String>> readLocalLogTail({int maxLines = 250}) async {
    try {
      final f = findLocalLogFile();
      if (f == null || !await f.exists()) return const [];
      final bytes = await f.readAsBytes();
      final slice = bytes.length > 65536 ? bytes.sublist(bytes.length - 65536) : bytes;
      final text = utf8.decode(slice, allowMalformed: true);
      final lines = const LineSplitter()
          .convert(text)
          .where((l) => l.trim().isNotEmpty)
          .toList();
      if (lines.length <= maxLines) return lines;
      return lines.sublist(lines.length - maxLines);
    } catch (_) {
      return const [];
    }
  }

  static Future<void> openLocalLogsFolder() async {
    if (!Platform.isWindows) return;
    final f = findLocalLogFile();
    final dir = f?.parent ?? Directory.current;
    try {
      await Process.start('explorer.exe', [dir.path]);
    } catch (_) {}
  }

  static BackendLaunchTarget? _resolveLaunchTarget() {
    final exe = _findBackendExe();
    if (exe != null) {
      return (executable: exe.path, args: const [], workingDir: exe.parent.path);
    }
    final exeDir = File(Platform.resolvedExecutable).parent;
    return findDevBackendFrom(exeDir) ?? findDevBackendFrom(Directory.current);
  }

  static File? _findBackendExe() {
    final exeDir = File(Platform.resolvedExecutable).parent;
    final candidates = [
      File('${exeDir.parent.path}${Platform.pathSeparator}backend${Platform.pathSeparator}resipark_backend.exe'),
      File('${exeDir.path}${Platform.pathSeparator}resipark_backend.exe'),
    ];
    for (final candidate in candidates) {
      if (candidate.existsSync()) return candidate;
    }
    return null;
  }

  /// Verilen klasörden yukarı doğru yürüyerek geliştirme ortamındaki
  /// `backend\main.py` ve `.venv\Scripts\pythonw.exe` (veya `python.exe`) yolunu bulur.
  @visibleForTesting
  static BackendLaunchTarget? findDevBackendFrom(Directory startDir) {
    var cur = startDir;
    for (var depth = 0; depth < 8; depth++) {
      final backendDir = Directory('${cur.path}${Platform.pathSeparator}backend');
      final mainPy = File('${backendDir.path}${Platform.pathSeparator}main.py');
      if (mainPy.existsSync()) {
        final pythonw = File(
          '${backendDir.path}${Platform.pathSeparator}.venv${Platform.pathSeparator}Scripts${Platform.pathSeparator}pythonw.exe',
        );
        final python = File(
          '${backendDir.path}${Platform.pathSeparator}.venv${Platform.pathSeparator}Scripts${Platform.pathSeparator}python.exe',
        );
        final interpreter = pythonw.existsSync() ? pythonw : (python.existsSync() ? python : null);
        if (interpreter != null) {
          return (
            executable: interpreter.path,
            args: const ['main.py'],
            workingDir: backendDir.path,
          );
        }
      }
      final parent = cur.parent;
      if (parent.path == cur.path) break;
      cur = parent;
    }
    return null;
  }
}
