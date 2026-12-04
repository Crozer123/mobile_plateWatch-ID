import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Layanan suara aplikasi: sirine alarm darurat, beep peringatan, dan suara TTS Bahasa Indonesia.
class AlarmSoundService {
  AlarmSoundService._();
  static final AlarmSoundService instance = AlarmSoundService._();

  static const _channel = MethodChannel('com.example.platewatch/alarm');
  static const String faceCoveredSpeech = 'Wajah anda tertutup, mohon untuk diperlihatkan wajahnya';

  final ValueNotifier<bool> isPlaying = ValueNotifier<bool>(false);
  final ValueNotifier<bool> isSpeakingWarning = ValueNotifier<bool>(false);
  DateTime _lastSpokenAt = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> startAlarm() async {
    if (isPlaying.value) return;
    isPlaying.value = true;
    isSpeakingWarning.value = false;
    try {
      await _channel.invokeMethod<bool>('startAlarm');
    } catch (_) {
      SystemSound.play(SystemSoundType.alert);
      HapticFeedback.heavyImpact();
    }
  }

  Future<void> stopAlarm() async {
    isPlaying.value = false;
    try {
      await _channel.invokeMethod<bool>('stopAlarm');
    } catch (_) {}
  }

  Future<void> playWarningBeep() async {
    try {
      await _channel.invokeMethod<bool>('playWarningBeep');
      HapticFeedback.mediumImpact();
    } catch (_) {
      SystemSound.play(SystemSoundType.alert);
      HapticFeedback.mediumImpact();
    }
  }

  /// Membunyikan pengumuman suara bila wajah tertutup, dengan jeda anti-spam (default 5 detik).
  Future<bool> speakFaceCoveredWarning({
    String text = faceCoveredSpeech,
    Duration cooldown = const Duration(seconds: 5),
    bool force = false,
  }) async {
    if (isPlaying.value) return false;
    final now = DateTime.now();
    if (!force && now.difference(_lastSpokenAt) < cooldown) return false;
    _lastSpokenAt = now;
    isSpeakingWarning.value = true;
    try {
      await _channel.invokeMethod<bool>('speakWarning', {'text': text});
      HapticFeedback.selectionClick();
    } catch (_) {
      SystemSound.play(SystemSoundType.alert);
      HapticFeedback.mediumImpact();
    }
    Future.delayed(const Duration(seconds: 3), () {
      isSpeakingWarning.value = false;
    });
    return true;
  }

  Future<void> stopSpeaking() async {
    isSpeakingWarning.value = false;
    try {
      await _channel.invokeMethod<bool>('stopSpeaking');
    } catch (_) {}
  }
}
