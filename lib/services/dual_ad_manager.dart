import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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

/// Standardized outcome returned by rewarded/video ad triggers so callers,
/// logs, and QA overlays know the exact serving network ("AdMob" or "Unity")
/// and placement ID.
class VideoAdPlayResult {
  /// Exact serving network: `"AdMob"`, `"Unity"`, or `"None"`.
  final String network;

  /// Exact Ad Unit ID or Unity Placement ID that served the ad.
  final String placementId;

  /// Human-readable format label (`"Rewarded"`, `"Interstitial"`).
  final String formatLabel;

  /// True when an ad actually displayed on screen.
  final bool shown;

  /// True ONLY on verified completion (`onUserEarnedReward` or Unity `COMPLETED`).
  final bool earnedReward;

  /// Optional error code if the ad failed to load or show.
  final String? errorCode;

  /// Optional error/diagnostic message.
  final String? message;

  const VideoAdPlayResult({
    required this.network,
    required this.placementId,
    required this.formatLabel,
    required this.shown,
    required this.earnedReward,
    this.errorCode,
    this.message,
  });

  const VideoAdPlayResult.none({
    this.formatLabel = 'Rewarded',
    this.errorCode,
    this.message,
  })  : network = 'None',
        placementId = '',
        shown = false,
        earnedReward = false;

  @override
  String toString() =>
      'VideoAdPlayResult(network=$network, placementId=$placementId, format=$formatLabel, shown=$shown, earnedReward=$earnedReward, errorCode=$errorCode)';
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
///   `event`, and `errorCode`/`message`, plus a debug/QA-only overlay badge
///   showing which network ("AdMob" or "Unity") served each rewarded/video ad.
class DualAdManager {
  DualAdManager._();
  static final DualAdManager instance = DualAdManager._();
  factory DualAdManager() => instance;

  static const Duration _initialAdMobCooldown = Duration(seconds: 75);
  static const Duration _extendedAdMobCooldown = Duration(minutes: 3);

  /// Internal QA compile-time flag: pass
  /// `--dart-define=SHOW_AD_NETWORK_DEBUG_BADGE=true` to show the debug badge
  /// in profile/QA release APKs. Always enabled in `kDebugMode`.
  static const bool _qaBadgeEnvEnabled = bool.fromEnvironment(
    'SHOW_AD_NETWORK_DEBUG_BADGE',
    defaultValue: false,
  );

  bool _qaDebugBadgeOverride = false;

  /// True when debug/QA network indicator toast/badge should be shown.
  bool get showAdNetworkDebugBadge =>
      kDebugMode || _qaBadgeEnvEnabled || _qaDebugBadgeOverride;

  /// Allows internal QA tools/settings to toggle the ad-network badge at runtime.
  void setQaAdDebugBadgeEnabled(bool enabled) {
    _qaDebugBadgeOverride = enabled;
  }

  final Map<AdFormatType, int> _admobConsecutiveFailures =
      <AdFormatType, int>{};
  final Map<AdFormatType, DateTime> _admobCooldownUntil =
      <AdFormatType, DateTime>{};
  final Map<AdFormatType, bool> _admobVerifiedLive = <AdFormatType, bool>{};

  final ValueNotifier<int> healthVersionNotifier = ValueNotifier<int>(0);

  /// Exposes the most recently played rewarded/video ad outcome (serving
  /// network + placementId) for diagnostics and QA inspection.
  final ValueNotifier<VideoAdPlayResult?> lastServedVideoAdNotifier =
      ValueNotifier<VideoAdPlayResult?>(null);

  static OverlayEntry? _activeDebugBadgeEntry;
  static Timer? _activeDebugBadgeTimer;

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

  /// Records and logs the exact serving network (`"AdMob"` or `"Unity"`) and
  /// `placementId` for a rewarded/interstitial video ad, and displays a
  /// debug/QA-only toast badge when gated flag is active.
  void recordVideoAdServed(
    VideoAdPlayResult result, {
    BuildContext? context,
    String? slot,
  }) {
    lastServedVideoAdNotifier.value = result;
    logEvent(
      network: result.network,
      placementId: result.placementId,
      event: result.shown ? 'VIDEO_AD_SERVED' : 'VIDEO_AD_NOT_SERVED',
      slot: slot,
      errorCode: result.errorCode,
      message: result.message,
      extra: 'format=${result.formatLabel} earnedReward=${result.earnedReward}',
    );
    if (result.shown && showAdNetworkDebugBadge && context != null) {
      showDebugAdNetworkBadge(context, result);
    }
  }

  /// Displays a non-intrusive debug/QA-only top pill badge identifying which
  /// network (`"AdMob"` or `"Unity"`) and placement ID served the video ad.
  /// Strictly gated behind [showAdNetworkDebugBadge] (`kDebugMode` or QA flag).
  static void showDebugAdNetworkBadge(
    BuildContext context,
    VideoAdPlayResult result,
  ) {
    if (!instance.showAdNetworkDebugBadge || !context.mounted) return;

    _activeDebugBadgeTimer?.cancel();
    _activeDebugBadgeTimer = null;
    try {
      _activeDebugBadgeEntry?.remove();
    } catch (_) {}
    _activeDebugBadgeEntry = null;

    final String shortPlacement = result.placementId.contains('/')
        ? result.placementId.split('/').last
        : result.placementId;
    final bool isUnity = result.network.toLowerCase().contains('unity');
    final Color accentColor =
        isUnity ? const Color(0xFFFF7A00) : const Color(0xFF1877F2);
    final String label =
        'QA • ${result.formatLabel} served by ${result.network} ($shortPlacement)';

    final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 3),
          behavior: SnackBarBehavior.floating,
          backgroundColor: const Color(0xFF0F172A),
          content: Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
      return;
    }

    final entry = OverlayEntry(
      builder: (overlayCtx) => Positioned(
        top: MediaQuery.paddingOf(overlayCtx).top + 12,
        left: 16,
        right: 16,
        child: IgnorePointer(
          child: Center(
            child: Material(
              color: Colors.transparent,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xEE0F172A),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: accentColor, width: 1.5),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black38,
                      blurRadius: 10,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.ondemand_video_rounded,
                      color: accentColor,
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    _activeDebugBadgeEntry = entry;
    overlay.insert(entry);
    _activeDebugBadgeTimer = Timer(const Duration(milliseconds: 3600), () {
      try {
        entry.remove();
      } catch (_) {}
      if (identical(_activeDebugBadgeEntry, entry)) {
        _activeDebugBadgeEntry = null;
      }
    });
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
      network: 'Unity',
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
