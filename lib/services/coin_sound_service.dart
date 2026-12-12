// ===============================================================================
// COIN SOUND SERVICE — Safe Native Coin-Collect Sound & Haptic Feedback
// File: lib/services/coin_sound_service.dart
// ===============================================================================

import 'package:flutter/services.dart';

class CoinSoundService {
  CoinSoundService._();

  static const MethodChannel _channel =
      MethodChannel('com.gameskhabar.games_khabar/sound_effects');

  /// Plays a crisp metallic arcade coin-collect chime safely.
  /// Fails silently without errors when device audio is muted or unavailable.
  static Future<void> playCoinCollectSound() async {
    try {
      await _channel.invokeMethod<void>('playCoinCollect');
    } catch (_) {
      try {
        await SystemSound.play(SystemSoundType.click);
      } catch (_) {}
    }
    try {
      await HapticFeedback.mediumImpact();
    } catch (_) {}
  }

  /// Plays a lighter coin-clink tick for rapid follow-up coin impacts.
  static Future<void> playCoinTick() async {
    try {
      await _channel.invokeMethod<void>('playCoinTick');
    } catch (_) {}
    try {
      await HapticFeedback.selectionClick();
    } catch (_) {}
  }
}
