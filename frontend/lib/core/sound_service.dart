import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

enum SoundCue {
  plateRead,
  barrierOpen,
  success,
  alert,
}

typedef _PlaySoundNative = Int32 Function(
  Pointer<Uint8> pszSound,
  IntPtr hmod,
  Uint32 fdwSound,
);
typedef _PlaySoundDart = int Function(
  Pointer<Uint8> pszSound,
  int hmod,
  int fdwSound,
);

typedef _MallocNative = Pointer<Uint8> Function(IntPtr size);
typedef _MallocDart = Pointer<Uint8> Function(int size);

/// Windows için sıfır bağımlılıklı (`dart:ffi` + `winmm.dll`) sesli doğrulama servisi.
///
/// Plaka okuma, bariyer açılma, işlem başarısı ve uyarı seslerini bellekte 16-bit
/// 44.1 kHz PCM WAV olarak sentezler ve `PlaySoundW(SND_MEMORY | SND_ASYNC)`
/// üzerinden ardışık kuyrukla çalar.
class SoundService {
  static const int _sndAsync = 0x0001;
  static const int _sndNoDefault = 0x0002;
  static const int _sndMemory = 0x0004;
  static const int _sndFlags = _sndAsync | _sndNoDefault | _sndMemory;

  static const int _interNoteGapMs = 18;
  static const int _maxQueueLength = 4;

  static bool _ffiInitialized = false;
  static _PlaySoundDart? _playSound;
  static _MallocDart? _malloc;
  static final Map<SoundCue, Pointer<Uint8>> _nativeBuffers = {};
  static final List<SoundCue> _queue = [];
  static bool _draining = false;

  static const Map<SoundCue, List<(double freqHz, int durationMs)>> _cueNotes = {
    SoundCue.plateRead: [(880.0, 55), (1174.66, 75)],
    SoundCue.barrierOpen: [(587.33, 85), (880.0, 120)],
    SoundCue.success: [(523.25, 75), (659.25, 75), (783.99, 150)],
    SoundCue.alert: [(440.0, 100), (349.23, 150)],
  };

  static String labelFor(SoundCue cue) {
    switch (cue) {
      case SoundCue.plateRead:
        return 'Plaka Okundu';
      case SoundCue.barrierOpen:
        return 'Bariyer Açıldı';
      case SoundCue.success:
        return 'İşlem Başarılı';
      case SoundCue.alert:
        return 'Uyarı / Alarm';
    }
  }

  static int _durationMsFor(SoundCue cue) {
    final notes = _cueNotes[cue]!;
    var total = 0;
    for (var i = 0; i < notes.length; i++) {
      total += notes[i].$2;
      if (i + 1 < notes.length) total += _interNoteGapMs;
    }
    return total;
  }

  /// Verilen frekans/süre listesinden 16-bit mono PCM WAV bayt dizisi üretir.
  static Uint8List buildToneWav(
    List<(double freqHz, int durationMs)> notes, {
    double volume = 0.28,
    int sampleRate = 44100,
  }) {
    final gapSamples = (_interNoteGapMs * sampleRate) ~/ 1000;
    final fadeInSamples = math.max(1, (8 * sampleRate) ~/ 1000);
    final fadeOutSamples = math.max(1, (14 * sampleRate) ~/ 1000);

    var totalSamples = 0;
    for (var i = 0; i < notes.length; i++) {
      totalSamples += (notes[i].$2 * sampleRate) ~/ 1000;
      if (i + 1 < notes.length) totalSamples += gapSamples;
    }

    final dataSize = totalSamples * 2;
    final byteData = ByteData(44 + dataSize);

    // RIFF header
    byteData.setUint8(0, 0x52); // 'R'
    byteData.setUint8(1, 0x49); // 'I'
    byteData.setUint8(2, 0x46); // 'F'
    byteData.setUint8(3, 0x46); // 'F'
    byteData.setUint32(4, 36 + dataSize, Endian.little);
    byteData.setUint8(8, 0x57); // 'W'
    byteData.setUint8(9, 0x41); // 'A'
    byteData.setUint8(10, 0x56); // 'V'
    byteData.setUint8(11, 0x45); // 'E'

    // fmt subchunk
    byteData.setUint8(12, 0x66); // 'f'
    byteData.setUint8(13, 0x6D); // 'm'
    byteData.setUint8(14, 0x74); // 't'
    byteData.setUint8(15, 0x20); // ' '
    byteData.setUint32(16, 16, Endian.little); // PCM chunk size
    byteData.setUint16(20, 1, Endian.little); // PCM format
    byteData.setUint16(22, 1, Endian.little); // Mono
    byteData.setUint32(24, sampleRate, Endian.little);
    byteData.setUint32(28, sampleRate * 2, Endian.little); // Byte rate
    byteData.setUint16(32, 2, Endian.little); // Block align
    byteData.setUint16(34, 16, Endian.little); // Bits per sample

    // data subchunk
    byteData.setUint8(36, 0x64); // 'd'
    byteData.setUint8(37, 0x61); // 'a'
    byteData.setUint8(38, 0x74); // 't'
    byteData.setUint8(39, 0x61); // 'a'
    byteData.setUint32(40, dataSize, Endian.little);

    var sampleIdx = 0;
    for (var n = 0; n < notes.length; n++) {
      final (freqHz, durationMs) = notes[n];
      final noteSamples = (durationMs * sampleRate) ~/ 1000;
      for (var i = 0; i < noteSamples; i++) {
        var env = 1.0;
        if (i < fadeInSamples) {
          env = i / fadeInSamples;
        } else if (i >= noteSamples - fadeOutSamples) {
          env = (noteSamples - 1 - i) / fadeOutSamples;
        }
        final t = i / sampleRate;
        final wave = math.sin(2.0 * math.pi * freqHz * t) +
            0.18 * math.sin(4.0 * math.pi * freqHz * t);
        final scaled = (wave * env * volume * 32767.0).round().clamp(-32768, 32767);
        byteData.setInt16(44 + sampleIdx * 2, scaled, Endian.little);
        sampleIdx++;
      }
      if (n + 1 < notes.length) {
        sampleIdx += gapSamples; // ByteData sıfır ile başlatıldığı için boşluk sessiz kalır.
      }
    }

    return byteData.buffer.asUint8List();
  }

  static void _ensureFfi() {
    if (_ffiInitialized) return;
    _ffiInitialized = true;
    try {
      final winmm = DynamicLibrary.open('winmm.dll');
      _playSound = winmm.lookupFunction<_PlaySoundNative, _PlaySoundDart>('PlaySoundW');

      DynamicLibrary? crt;
      try {
        crt = DynamicLibrary.open('msvcrt.dll');
      } catch (_) {
        crt = DynamicLibrary.open('ucrtbase.dll');
      }
      _malloc = crt.lookupFunction<_MallocNative, _MallocDart>('malloc');
    } catch (_) {
      _playSound = null;
      _malloc = null;
    }
  }

  static void _playNative(SoundCue cue) {
    if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      _ensureFfi();
      final playFn = _playSound;
      final mallocFn = _malloc;
      if (playFn == null || mallocFn == null) return;

      var ptr = _nativeBuffers[cue];
      if (ptr == null) {
        final wavBytes = buildToneWav(_cueNotes[cue]!);
        ptr = mallocFn(wavBytes.length);
        if (ptr.address == 0) return;
        ptr.asTypedList(wavBytes.length).setAll(0, wavBytes);
        _nativeBuffers[cue] = ptr;
      }
      playFn(ptr, 0, _sndFlags);
    } catch (_) {
      // Ses donanımı veya FFI hatası uygulamayı etkilememeli.
    }
  }

  static void play(SoundCue cue) {
    playSequence([cue]);
  }

  static void playSequence(List<SoundCue> cues) {
    if (cues.isEmpty) return;
    if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    for (final cue in cues) {
      if (_queue.length >= _maxQueueLength) {
        _queue.removeAt(0);
      }
      _queue.add(cue);
    }
    if (!_draining) {
      unawaited(_drainQueue());
    }
  }

  static Future<void> _drainQueue() async {
    if (_draining) return;
    _draining = true;
    try {
      while (_queue.isNotEmpty) {
        final cue = _queue.removeAt(0);
        _playNative(cue);
        await Future<void>.delayed(
          Duration(milliseconds: _durationMsFor(cue) + 55),
        );
      }
    } finally {
      _draining = false;
    }
  }
}
