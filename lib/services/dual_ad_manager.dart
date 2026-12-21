import 'dart:async';
import 'package:flutter/foundation.dart';
import '../config/admob_config.dart';
import '../config/unity_ads_config.dart';
import 'unity_ads_service.dart';

/// Ad formats managed across the dual-network AdMob + Unity Ads setup.
enum AdFormatType {
  banner,
  native,
  rewarded,
  interstitial,
}

/// Unified dual-network coordinator for Google AdMob and Unity Ads
/// (Game ID `800535993`).
///
/// Responsibilities:
/// - Preserves AdMob as primary when verified and filling, while keeping Unity
///   Ads preloaded and ready for instant zero-delay failover.
/// - Tracks live per-format AdMob fill health so unverified/unfilled AdMob
///   placements do not cause repeated multi-second delays on every scroll/tap,
///   while periodically allowing background probes so AdMob automatically
///   resumes priority the moment it starts filling.
/// - Emits consistent diagnostic logs containing `network`, `placementId`,
///   `event`, and `errorCode`/`message`.
class DualAdManager {
  DualAdManager._();
  static final DualAdManager instance = DualAdManager._();
  factory DualAdManager() => instance;

  static const Duration _initialAdMobCooldown = Duration(seconds: 75);
  static const Duration _extendedAdMobCooldown = Duration(minutes: 3);

  final Map<AdFormatType, int> _admobConsecutiveFailures =
      <AdFormatType, int>{};
  final Map<AdFormatType, DateTime> _admobCooldownUntil =
      <AdFormatType, DateTime>{};
  final Map<AdFormatType, bool> _admobVerifiedLive = <AdFormatType, bool>{};

  final ValueNotifier<int> healthVersionNotifier = ValueNotifier<int>(0);

  /// Emits a structured diagnostic line for ad load, show, fallback, and error
  /// telemetry across both AdMob and Unity Ads.
  static void logEvent({
    required String network,
    required String placementId,
    required String event,
    String? slot,
    String? errorCode,
    String? message,
    String? extra,
  }) {
    final parts = <String>[
      'network=$network',
      'placementId=$placementId',
      'event=$event',
      if (slot != null && slot.isNotEmpty) 'slot=$slot',
      if (errorCode != null && errorCode.isNotEmpty) 'errorCode=$errorCode',
      if (message != null && message.isNotEmpty) 'message=$message',
      if (extra != null && extra.isNotEmpty) extra,
    ];
    debugPrint('[AdDiag] ${parts.join(' | ')}');
  }

  /// Whether AdMob has successfully filled at least once for [format] in this
  /// session.
  bool isAdMobVerifiedFor(AdFormatType format) =>
      _admobVerifiedLive[format] == true;

  /// Whether AdMob is currently in a bounded unfilled/unverified cooldown for
  /// [format], allowing Unity Ads to serve immediately with zero delay.
  bool isAdMobInCooldown(AdFormatType format) {
    final until = _admobCooldownUntil[format];
    if (until == null) return false;
    if (DateTime.now().isAfter(until)) {
      _admobCooldownUntil.remove(format);
      return false;
    }
    return true;
  }

  /// Records a verified AdMob fill/show for [format], immediately clearing any
  /// cooldown so AdMob retains primary priority.
  void recordAdMobSuccess(
    AdFormatType format, {
    required String placementId,
    String? slot,
    String event = 'load_success',
  }) {
    final wasInCooldown = _admobCooldownUntil.containsKey(format);
    _admobConsecutiveFailures[format] = 0;
    _admobCooldownUntil.remove(format);
    _admobVerifiedLive[format] = true;
    logEvent(
      network: 'AdMob',
      placementId: placementId,
      event: event,
      slot: slot,
    );
    if (wasInCooldown) {
      healthVersionNotifier.value = healthVersionNotifier.value + 1;
    }
  }

  /// Records an AdMob load/show failure or timeout for [format] and activates
  /// a bounded cooldown so subsequent slots immediately fall back to Unity Ads
  /// without stalling the UI.
  void recordAdMobFailure(
    AdFormatType format, {
    required String placementId,
    required String errorCode,
    String? message,
    String? slot,
    String event = 'load_failed',
  }) {
    final failures = (_admobConsecutiveFailures[format] ?? 0) + 1;
    _admobConsecutiveFailures[format] = failures;

    // AdMob error code 0 (INTERNAL_ERROR) or 3 (NO_FILL) typically indicates
    // account verification pending or no fill; enter immediate short cooldown
    // so Unity Ads handles the slot without multi-second waits.
    final bool isLikelyUnfilledOrUnverified = errorCode == '3' ||
        errorCode == '0' ||
        errorCode.toUpperCase().contains('NO_FILL') ||
        errorCode.toUpperCase().contains('TIMEOUT');

    if (failures >= 2 || isLikelyUnfilledOrUnverified) {
      final cooldown =
          failures >= 3 ? _extendedAdMobCooldown : _initialAdMobCooldown;
      _admobCooldownUntil[format] = DateTime.now().add(cooldown);
      healthVersionNotifier.value = healthVersionNotifier.value + 1;
    }

    logEvent(
      network: 'AdMob',
      placementId: placementId,
      event: event,
      slot: slot,
      errorCode: errorCode,
      message: message,
      extra:
          'consecutiveFailures=$failures inCooldown=${isAdMobInCooldown(format)}',
    );
  }

  void recordUnityEvent(
    AdFormatType format, {
    required String placementId,
    required String event,
    String? slot,
    String? errorCode,
    String? message,
    String? extra,
  }) {
    logEvent(
      network: 'UnityAds',
      placementId: placementId,
      event: event,
      slot: slot,
      errorCode: errorCode,
      message: message,
      extra: extra,
    );
  }

  /// Decides whether Unity Ads should be selected immediately for a slot.
  ///
  /// Selection policy (strictly single-network per slot, zero stacking):
  /// 1. If AdMob already has a ready cached ad -> prefer AdMob (`false`).
  /// 2. Else if Unity already has a ready cached ad -> prefer Unity (`true`)
  ///    so the user gets zero-delay instant display.
  /// 3. Else if AdMob is currently in unfilled/unverified cooldown -> prefer
  ///    Unity (`true`).
  /// 4. Otherwise -> try AdMob first (`false`) with fast fallback to Unity.
  bool shouldPreferUnityNow(
    AdFormatType format, {
    required bool admobReady,
    required bool unityReady,
  }) {
    if (!UnityAdsConfig.isSupportedPlatform) return false;
    if (!AdMobConfig.isSupportedPlatform) return true;
    if (admobReady) return false;
    if (unityReady) return true;
    if (isAdMobInCooldown(format)) return true;
    return false;
  }

  /// Ensures Unity Ads SDK is initialized and preloads `BP_Rewarded_Android`,
  /// `BP_Interstitial_Android`, and `BP_Banner_Android` in the background.
  Future<void> warmUpUnityAds() async {
    if (!UnityAdsConfig.isSupportedPlatform) return;
    final ok = await UnityAdsService.instance.initialize(autoPreload: true);
    if (ok) {
      unawaited(UnityAdsService.instance.preloadAll());
    }
  }
}
