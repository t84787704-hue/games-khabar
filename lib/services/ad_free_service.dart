import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:easy_localization/easy_localization.dart';
import '../config/admob_config.dart';
import '../config/unity_ads_config.dart';
import 'dual_ad_manager.dart';
import 'unity_ads_service.dart';

class AdFreeService {
  static final AdFreeService _instance = AdFreeService._internal();
  factory AdFreeService() => _instance;
  AdFreeService._internal();

  static const String prefsKey = 'ad_free_until';
  // Centralized Google Mobile Ads production Rewarded Ad Unit ID
  static String get rewardedAdUnitId => AdMobConfig.rewardedAdUnitId;

  // ValueNotifiers for reactive UI updates
  static final ValueNotifier<DateTime?> adFreeUntilNotifier =
      ValueNotifier<DateTime?>(null);
  static final ValueNotifier<String> remainingTimeNotifier =
      ValueNotifier<String>('');
  static final ValueNotifier<bool> isLoadingAdNotifier =
      ValueNotifier<bool>(false);

  /// True while the post-Win-Proof upload confirmation + video ad flow
  /// is active. Win-proof screens listen to this via PopScope to keep the screen
  /// from navigating back until the video ad completes and is closed via 'X'.
  static final ValueNotifier<bool> isPostWinProofAdFlowActiveNotifier =
      ValueNotifier<bool>(false);

  Timer? _tickerTimer;
  Timer? _preloadRetryTimer;
  bool _isInitialized = false;

  // Shared pre-buffered AdMob Rewarded Video Ad used across Sponsored Ad,
  // Ad-Free, and post-Win-Proof triggers alongside Unity Ads preloaded placements.
  RewardedAd? _preloadedPostActionAd;
  bool _isPreloadingPostActionAd = false;
  bool _isShowingPostActionAd = false;
  bool _isVideoAdPlaying = false;
  int _preloadRetryAttempt = 0;

  static const List<int> _preloadRetryDelaysSec = <int>[5, 12, 25, 45];

  bool get hasPreloadedAdMobRewarded => _preloadedPostActionAd != null;
  bool get hasAnyPreloadedRewarded =>
      _preloadedPostActionAd != null ||
      UnityAdsService.instance.isRewardedLoaded;

  /// Initialize AdFreeService by reading stored timestamp from SharedPreferences
  Future<void> init() async {
    if (_isInitialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final timestamp = prefs.getInt(prefsKey);
      if (timestamp != null) {
        final savedDate = DateTime.fromMillisecondsSinceEpoch(timestamp);
        if (DateTime.now().isBefore(savedDate)) {
          adFreeUntilNotifier.value = savedDate;
          _updateRemainingTime();
          _startTicker();
        } else {
          await prefs.remove(prefsKey);
          adFreeUntilNotifier.value = null;
          remainingTimeNotifier.value = '';
        }
      }
      _isInitialized = true;
    } catch (e) {
      debugPrint('AdFreeService init error: $e');
    }
  }

  /// Check whether user currently has active ad-free status
  bool get isAdFree {
    final until = adFreeUntilNotifier.value;
    if (until == null) return false;
    return DateTime.now().isBefore(until);
  }

  /// Get remaining time string formatted
  String get remainingFormatted {
    final until = adFreeUntilNotifier.value;
    if (until == null) return '';
    final diff = until.difference(DateTime.now());
    if (diff.isNegative) return '';

    if (diff.inHours > 0) {
      final hours = diff.inHours;
      final minutes = diff.inMinutes % 60;
      return '${hours}h ${minutes}m left';
    } else if (diff.inMinutes > 0) {
      return '${diff.inMinutes}m left';
    } else {
      return '${diff.inSeconds}s left';
    }
  }

  void _updateRemainingTime() {
    if (!isAdFree) {
      remainingTimeNotifier.value = '';
      if (adFreeUntilNotifier.value != null) {
        adFreeUntilNotifier.value = null;
      }
      _tickerTimer?.cancel();
      _tickerTimer = null;
    } else {
      remainingTimeNotifier.value = remainingFormatted;
    }
  }

  void _startTicker() {
    _tickerTimer?.cancel();
    _tickerTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (isAdFree) {
        _updateRemainingTime();
      } else {
        _updateRemainingTime();
        timer.cancel();
      }
    });
  }

  /// Set ad-free duration and save to SharedPreferences
  Future<void> activateAdFree(
      {Duration duration = const Duration(hours: 1)}) async {
    final until = DateTime.now().add(duration);
    adFreeUntilNotifier.value = until;
    _updateRemainingTime();
    _startTicker();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(prefsKey, until.millisecondsSinceEpoch);
    } catch (e) {
      debugPrint('Error saving ad-free timestamp: $e');
    }
  }

  /// Takes a pre-buffered AdMob RewardedAd if available, otherwise loads one
  /// within [timeout] without blocking indefinitely.
  Future<RewardedAd?> _acquireBufferedOrLoadRewardedAd({
    Duration timeout = const Duration(seconds: 6),
    bool allowRetry = false,
  }) async {
    if (_preloadedPostActionAd != null) {
      final cached = _preloadedPostActionAd;
      _preloadedPostActionAd = null;
      return cached;
    }

    if (!AdMobConfig.isSupportedPlatform) return null;

    final bool sdkReady = await AdMobConfig.ensureInitialized();
    if (!sdkReady) {
      DualAdManager.instance.recordAdMobFailure(
        AdFormatType.rewarded,
        placementId: AdMobConfig.rewardedAdUnitId,
        errorCode: 'SDK_NOT_READY',
        message: 'AdMob SDK not initialized',
      );
      return null;
    }

    if (!allowRetry) {
      return _loadSingleRewardedAdWithTimeout(timeout: timeout);
    }

    // First attempt
    final firstHalf = Duration(
      milliseconds: (timeout.inMilliseconds * 0.65).round().clamp(3500, 10000),
    );
    RewardedAd? ad = await _loadSingleRewardedAdWithTimeout(timeout: firstHalf);
    if (ad != null) return ad;

    // Second attempt if time permits
    final remainingMs = timeout.inMilliseconds - firstHalf.inMilliseconds;
    if (remainingMs >= 2500) {
      await Future.delayed(const Duration(milliseconds: 600));
      if (_preloadedPostActionAd != null) {
        final lateCached = _preloadedPostActionAd;
        _preloadedPostActionAd = null;
        return lateCached;
      }
      ad = await _loadSingleRewardedAdWithTimeout(
        timeout: Duration(milliseconds: remainingMs),
      );
    }
    return ad;
  }

  /// Shows a cached AdMob [RewardedAd] and returns a record of
  /// `(shown, earnedReward)`. Never throws.
  Future<({bool shown, bool earnedReward})> _presentAdMobRewardedAd(
    RewardedAd ad, {
    required String slot,
  }) async {
    final completer = Completer<({bool shown, bool earnedReward})>();
    bool shown = false;
    bool earnedReward = false;

    _isVideoAdPlaying = true;
    _preloadRetryTimer?.cancel();

    try {
      await ad.setImmersiveMode(true);
    } catch (_) {}

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdShowedFullScreenContent: (RewardedAd shownAd) {
        shown = true;
        DualAdManager.instance.recordAdMobSuccess(
          AdFormatType.rewarded,
          placementId: AdMobConfig.rewardedAdUnitId,
          slot: slot,
          event: 'show_start',
        );
      },
      onAdDismissedFullScreenContent: (RewardedAd dismissedAd) {
        _isVideoAdPlaying = false;
        dismissedAd.dispose();
        DualAdManager.logEvent(
          network: 'AdMob',
          placementId: AdMobConfig.rewardedAdUnitId,
          event: 'show_complete',
          slot: slot,
          extra: 'earnedReward=$earnedReward',
        );
        if (!completer.isCompleted) {
          completer.complete((shown: true, earnedReward: earnedReward));
        }
      },
      onAdFailedToShowFullScreenContent: (RewardedAd failedAd, AdError error) {
        _isVideoAdPlaying = false;
        failedAd.dispose();
        DualAdManager.instance.recordAdMobFailure(
          AdFormatType.rewarded,
          placementId: AdMobConfig.rewardedAdUnitId,
          errorCode: '${error.code}',
          message: error.message,
          slot: slot,
          event: 'show_failed',
        );
        if (!completer.isCompleted) {
          completer.complete((shown: false, earnedReward: earnedReward));
        }
      },
    );

    try {
      await ad.show(
        onUserEarnedReward: (AdWithoutView shownAd, RewardItem reward) {
          earnedReward = true;
          DualAdManager.logEvent(
            network: 'AdMob',
            placementId: AdMobConfig.rewardedAdUnitId,
            event: 'reward_earned',
            slot: slot,
            extra: 'amount=${reward.amount} type=${reward.type}',
          );
        },
      );
    } catch (e) {
      _isVideoAdPlaying = false;
      ad.dispose();
      DualAdManager.instance.recordAdMobFailure(
        AdFormatType.rewarded,
        placementId: AdMobConfig.rewardedAdUnitId,
        errorCode: 'SHOW_EXCEPTION',
        message: e.toString(),
        slot: slot,
        event: 'show_exception',
      );
      if (!completer.isCompleted) {
        completer.complete((shown: shown, earnedReward: earnedReward));
      }
    }

    return completer.future.timeout(
      const Duration(seconds: 120),
      onTimeout: () {
        _isVideoAdPlaying = false;
        return (shown: shown, earnedReward: earnedReward);
      },
    );
  }

  /// Presents Unity `BP_Rewarded_Android` and returns its detailed result.
  Future<UnityAdShowResult> _presentUnityRewardedAd({
    required String slot,
    bool autoLoadIfNeeded = true,
    Duration loadTimeout = const Duration(seconds: 7),
  }) async {
    _isVideoAdPlaying = true;
    _preloadRetryTimer?.cancel();
    try {
      DualAdManager.instance.recordUnityEvent(
        AdFormatType.rewarded,
        placementId: UnityAdsConfig.rewardedPlacementId,
        event: 'select_show',
        slot: slot,
        extra: 'preloaded=${UnityAdsService.instance.isRewardedLoaded}',
      );
      final result = await UnityAdsService.instance.showRewardedAdDetailed(
        placementId: UnityAdsConfig.rewardedPlacementId,
        autoLoadIfNeeded: autoLoadIfNeeded,
        loadTimeout: loadTimeout,
      );
      DualAdManager.instance.recordUnityEvent(
        AdFormatType.rewarded,
        placementId: result.placementId,
        event: result.completed
            ? 'reward_earned'
            : (result.skipped ? 'show_skipped' : 'show_failed'),
        slot: slot,
        errorCode: result.errorCode,
        message: result.message,
      );
      return result;
    } finally {
      _isVideoAdPlaying = false;
    }
  }

  /// Presents Unity `BP_Interstitial_Android` (used as non-rewarded fallback
  /// for proof upload when rewarded placements are unavailable).
  Future<UnityAdShowResult> _presentUnityInterstitialAd({
    required String slot,
    bool autoLoadIfNeeded = true,
    Duration loadTimeout = const Duration(seconds: 4),
  }) async {
    _isVideoAdPlaying = true;
    _preloadRetryTimer?.cancel();
    try {
      DualAdManager.instance.recordUnityEvent(
        AdFormatType.interstitial,
        placementId: UnityAdsConfig.interstitialPlacementId,
        event: 'select_show',
        slot: slot,
        extra: 'preloaded=${UnityAdsService.instance.isInterstitialLoaded}',
      );
      final result = await UnityAdsService.instance.showInterstitialAdDetailed(
        placementId: UnityAdsConfig.interstitialPlacementId,
        autoLoadIfNeeded: autoLoadIfNeeded,
        loadTimeout: loadTimeout,
      );
      DualAdManager.instance.recordUnityEvent(
        AdFormatType.interstitial,
        placementId: result.placementId,
        event: result.shown ? 'show_closed' : 'show_failed',
        slot: slot,
        errorCode: result.errorCode,
        message: result.message,
      );
      return result;
    } finally {
      _isVideoAdPlaying = false;
    }
  }

  /// Dual-network Rewarded Ad execution (AdMob + Unity `BP_Rewarded_Android`).
  ///
  /// - Picks whichever network already has a ready preloaded ad (AdMob first
  ///   when both are ready; Unity immediately when AdMob is unverified/unfilled
  ///   or not yet cached).
  /// - Never shows two ads for the same trigger.
  /// - Returns [VideoAdPlayResult] containing the exact serving network
  ///   (`"AdMob"` or `"Unity"`), `placementId`, and `earnedReward` (true ONLY
  ///   on verified completion: `onUserEarnedReward` or Unity `COMPLETED`).
  Future<VideoAdPlayResult> _showDualNetworkRewarded({
    required String slot,
    Duration admobLoadTimeout = const Duration(seconds: 6),
    Duration unityLoadTimeout = const Duration(seconds: 7),
  }) async {
    final bool admobReady = _preloadedPostActionAd != null;
    final bool unityReady = UnityAdsService.instance.isRewardedLoaded;
    final bool preferUnityFirst = DualAdManager.instance.shouldPreferUnityNow(
      AdFormatType.rewarded,
      admobReady: admobReady,
      unityReady: unityReady,
    );

    String? lastErrorCode;
    String? lastErrorMessage;

    DualAdManager.logEvent(
      network: preferUnityFirst ? 'Unity' : 'AdMob',
      placementId: preferUnityFirst
          ? UnityAdsConfig.rewardedPlacementId
          : AdMobConfig.rewardedAdUnitId,
      event: 'dual_select',
      slot: slot,
      extra:
          'admobReady=$admobReady unityReady=$unityReady admobCooldown=${DualAdManager.instance.isAdMobInCooldown(AdFormatType.rewarded)}',
    );

    if (preferUnityFirst) {
      // 1. Try Unity BP_Rewarded_Android first (either already ready or AdMob in cooldown)
      final unityResult = await _presentUnityRewardedAd(
        slot: slot,
        autoLoadIfNeeded: true,
        loadTimeout: unityLoadTimeout,
      );
      if (unityResult.shown) {
        return VideoAdPlayResult(
          network: 'Unity',
          placementId: unityResult.placementId,
          formatLabel: 'Rewarded',
          shown: true,
          earnedReward: unityResult.completed,
          errorCode: unityResult.errorCode,
          message: unityResult.message,
        );
      }
      lastErrorCode = unityResult.errorCode;
      lastErrorMessage = unityResult.message;

      // 2. Unity did not fill/show -> fall back to AdMob
      if (AdMobConfig.isSupportedPlatform) {
        final admobAd = await _acquireBufferedOrLoadRewardedAd(
          timeout: admobLoadTimeout,
        );
        if (admobAd != null) {
          final res = await _presentAdMobRewardedAd(admobAd, slot: slot);
          if (res.shown) {
            return VideoAdPlayResult(
              network: 'AdMob',
              placementId: AdMobConfig.rewardedAdUnitId,
              formatLabel: 'Rewarded',
              shown: true,
              earnedReward: res.earnedReward,
            );
          }
        }
      }
      return VideoAdPlayResult.none(
        formatLabel: 'Rewarded',
        errorCode: lastErrorCode ?? 'NO_FILL',
        message:
            lastErrorMessage ?? 'No rewarded ad available from Unity or AdMob',
      );
    }

    // AdMob primary path (verified/ready or healthy)
    final admobAd = await _acquireBufferedOrLoadRewardedAd(
      timeout: admobLoadTimeout,
    );
    if (admobAd != null) {
      final res = await _presentAdMobRewardedAd(admobAd, slot: slot);
      if (res.shown) {
        return VideoAdPlayResult(
          network: 'AdMob',
          placementId: AdMobConfig.rewardedAdUnitId,
          formatLabel: 'Rewarded',
          shown: true,
          earnedReward: res.earnedReward,
        );
      }
    }

    // Immediate failover to Unity BP_Rewarded_Android when AdMob fails/unfilled
    if (UnityAdsConfig.isSupportedPlatform) {
      DualAdManager.logEvent(
        network: 'Unity',
        placementId: UnityAdsConfig.rewardedPlacementId,
        event: 'fallback_from_admob',
        slot: slot,
        extra: 'unityReady=${UnityAdsService.instance.isRewardedLoaded}',
      );
      final unityResult = await _presentUnityRewardedAd(
        slot: slot,
        autoLoadIfNeeded: true,
        loadTimeout: unityLoadTimeout,
      );
      if (unityResult.shown) {
        return VideoAdPlayResult(
          network: 'Unity',
          placementId: unityResult.placementId,
          formatLabel: 'Rewarded',
          shown: true,
          earnedReward: unityResult.completed,
          errorCode: unityResult.errorCode,
          message: unityResult.message,
        );
      }
      lastErrorCode = unityResult.errorCode;
      lastErrorMessage = unityResult.message;
    }

    return VideoAdPlayResult.none(
      formatLabel: 'Rewarded',
      errorCode: lastErrorCode ?? 'NO_FILL',
      message:
          lastErrorMessage ?? 'No rewarded ad available from AdMob or Unity',
    );
  }

  /// Load and display rewarded ad on user button tap (1-hour Ad-Free).
  /// Uses pre-buffered AdMob or Unity `BP_Rewarded_Android` for zero-delay UX.
  /// Returns [VideoAdPlayResult] indicating the exact serving network
  /// (`"AdMob"` or `"Unity"`) and `placementId`.
  Future<VideoAdPlayResult> showRewardedAd(BuildContext context) async {
    if (isLoadingAdNotifier.value || _isVideoAdPlaying) {
      return const VideoAdPlayResult.none(
        formatLabel: 'Rewarded',
        errorCode: 'BUSY',
        message: 'Another video ad is already loading or playing',
      );
    }

    isLoadingAdNotifier.value = true;

    if (context.mounted && !hasAnyPreloadedRewarded) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF1E1F28),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
          content: Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF00FF88)),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                'loading_rewarded_ad'.tr(),
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
      );
    }

    VideoAdPlayResult result = const VideoAdPlayResult.none(
      formatLabel: 'Rewarded',
      errorCode: 'UNKNOWN',
    );

    try {
      result = await _showDualNetworkRewarded(
        slot: 'ad_free_1h',
        admobLoadTimeout: const Duration(seconds: 6),
        unityLoadTimeout: const Duration(seconds: 7),
      );
      isLoadingAdNotifier.value = false;

      DualAdManager.instance.recordVideoAdServed(
        result,
        context: context.mounted ? context : null,
        slot: 'ad_free_1h',
      );

      if (!result.shown) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: const Color(0xFF1E1F28),
              content: Text(
                'ad_could_not_be_loaded'.tr(args: ['Slow network or no fill']),
                style: const TextStyle(color: Colors.redAccent, fontSize: 12),
              ),
            ),
          );
        }
        return result;
      }

      if (result.earnedReward) {
        await activateAdFree(duration: const Duration(hours: 1));
        if (context.mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: const Color(0xFF1E1F28),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: const BorderSide(color: Color(0xFF00FF88), width: 1.5),
              ),
              duration: const Duration(seconds: 4),
              content: Row(
                children: [
                  const Icon(Icons.bolt, color: Color(0xFF00FF88), size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'ad_free_active_one_hour'.tr(),
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }
      }
      return result;
    } catch (e) {
      debugPrint('Rewarded ad error: $e');
      result = VideoAdPlayResult.none(
        formatLabel: 'Rewarded',
        errorCode: 'EXCEPTION',
        message: e.toString(),
      );
      DualAdManager.instance.recordVideoAdServed(
        result,
        slot: 'ad_free_1h',
      );
      return result;
    } finally {
      isLoadingAdNotifier.value = false;
      _isVideoAdPlaying = false;
      _scheduleNextPreloadAfterPlayback();
    }
  }

  /// =========================================================================
  /// Show Rewarded Ad for Action (Watch Ad +25 Coins, join tournament, etc.)
  /// Uses dual-network pre-buffered Rewarded Ad (AdMob + Unity
  /// `BP_Rewarded_Android`) for zero-delay playback.
  /// When [requireRewardEarned] is true (e.g., 25-Coin rewards), [onRewardEarned]
  /// is invoked STRICTLY on verified completion (`onUserEarnedReward` for AdMob
  /// or `COMPLETED` for Unity `BP_Rewarded_Android`).
  /// Returns [VideoAdPlayResult] containing the exact serving network
  /// (`"AdMob"` or `"Unity"`) and `placementId`.
  /// =========================================================================
  Future<VideoAdPlayResult> showRewardedAdForAction({
    required BuildContext context,
    required String actionTitle,
    required VoidCallback onRewardEarned,
    bool requireRewardEarned = false,
    VoidCallback? onAdNotCompleted,
    void Function(String network, String placementId)? onAdServed,
  }) async {
    if (isLoadingAdNotifier.value || _isVideoAdPlaying) {
      onAdNotCompleted?.call();
      return const VideoAdPlayResult.none(
        formatLabel: 'Rewarded',
        errorCode: 'BUSY',
        message: 'Another video ad is already loading or playing',
      );
    }
    isLoadingAdNotifier.value = true;

    if (context.mounted && !hasAnyPreloadedRewarded) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF1E1F28),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
          content: Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor:
                      AlwaysStoppedAnimation<Color>(Color(0xFF00FF88)),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                'loading_ad'.tr(),
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
      );
    }

    bool rewardGiven = false;
    bool notifiedIncomplete = false;
    final String slotName = 'rewarded_action:$actionTitle';
    VideoAdPlayResult result = const VideoAdPlayResult.none(
      formatLabel: 'Rewarded',
      errorCode: 'UNKNOWN',
    );

    void notifyIncomplete(String? message) {
      if (rewardGiven || notifiedIncomplete) return;
      notifiedIncomplete = true;
      onAdNotCompleted?.call();
      if (message != null && context.mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: const Color(0xFF1E1F28),
            behavior: SnackBarBehavior.floating,
            content: Text(
              message,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
        );
      }
    }

    try {
      result = await _showDualNetworkRewarded(
        slot: slotName,
        admobLoadTimeout: const Duration(seconds: 6),
        unityLoadTimeout: const Duration(seconds: 7),
      );
      isLoadingAdNotifier.value = false;

      DualAdManager.instance.recordVideoAdServed(
        result,
        context: context.mounted ? context : null,
        slot: slotName,
      );
      if (result.shown) {
        onAdServed?.call(result.network, result.placementId);
      }

      if (result.earnedReward) {
        if (!rewardGiven) {
          rewardGiven = true;
          onRewardEarned();
        }
        return result;
      }

      if (result.shown && !result.earnedReward) {
        // User closed/skipped early before verified completion.
        if (requireRewardEarned) {
          notifyIncomplete('Watch the full video ad to earn your reward.');
        } else if (context.mounted) {
          _showFallbackAdDialog(context, actionTitle, () {
            if (!rewardGiven) {
              rewardGiven = true;
              onRewardEarned();
            }
          });
        }
        return result;
      }

      // Neither AdMob nor Unity Ads could load/show a rewarded ad.
      if (requireRewardEarned) {
        notifyIncomplete(
          'No video ad available right now. Please try again shortly.',
        );
      } else if (!rewardGiven && context.mounted) {
        _showFallbackAdDialog(context, actionTitle, () {
          if (!rewardGiven) {
            rewardGiven = true;
            onRewardEarned();
          }
        });
      }
      return result;
    } catch (e) {
      debugPrint('Rewarded ad for action error: $e');
      result = VideoAdPlayResult.none(
        formatLabel: 'Rewarded',
        errorCode: 'EXCEPTION',
        message: e.toString(),
      );
      DualAdManager.instance.recordVideoAdServed(
        result,
        slot: slotName,
      );
      if (!rewardGiven) {
        if (requireRewardEarned) {
          notifyIncomplete('Video ad failed to load. Please try again.');
        } else if (context.mounted) {
          _showFallbackAdDialog(context, actionTitle, () {
            if (!rewardGiven) {
              rewardGiven = true;
              onRewardEarned();
            }
          });
        }
      }
      return result;
    } finally {
      isLoadingAdNotifier.value = false;
      _isVideoAdPlaying = false;
      _scheduleNextPreloadAfterPlayback();
    }
  }

  void _showFallbackAdDialog(
      BuildContext context, String actionTitle, VoidCallback onRewardEarned) {
    if (!context.mounted) return;
    int remaining = 5;
    Timer? timer;
    bool completed = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (c, setState) {
          timer ??= Timer.periodic(const Duration(seconds: 1), (t) {
            if (remaining > 1) {
              setState(() => remaining--);
            } else {
              t.cancel();
              if (!completed) {
                completed = true;
                Navigator.pop(ctx);
                onRewardEarned();
              }
            }
          });

          return AlertDialog(
            backgroundColor: const Color(0xFF0F1523),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: const BorderSide(color: Color(0xFF00FF88), width: 1.5),
            ),
            title: Row(
              children: [
                const Icon(Icons.play_circle_filled_rounded,
                    color: Color(0xFF00FF88), size: 24),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    actionTitle.toUpperCase(),
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w900),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                      color: Colors.white10,
                      borderRadius: BorderRadius.circular(12)),
                  child: Text('${remaining}s',
                      style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 12)),
                ),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  height: 120,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: const Color(0xFF162032),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.tv_rounded,
                            color: Color(0xFF00FF88), size: 36),
                        const SizedBox(height: 8),
                        Text(
                          'sponsored'.tr(),
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 13),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'verifying_reward'.tr(),
                          style: const TextStyle(
                              color: Color(0xFF94A3B8), fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: (5 - remaining) / 5.0,
                  backgroundColor: Colors.white12,
                  color: const Color(0xFF00FF88),
                  minHeight: 5,
                ),
              ],
            ),
          );
        },
      ),
    ).then((_) {
      timer?.cancel();
      if (!completed) {
        completed = true;
        onRewardEarned();
      }
    });
  }

  /// Schedules a delayed background preload strictly AFTER video playback ends
  /// so background downloads never compete with active 4G video ad streaming.
  void _scheduleNextPreloadAfterPlayback() {
    _preloadRetryTimer?.cancel();
    _preloadRetryTimer = Timer(const Duration(seconds: 2), () {
      if (!_isVideoAdPlaying && !_isShowingPostActionAd) {
        preloadPostActionVideoAd();
      }
    });
  }

  /// Preloads BOTH AdMob Rewarded Video Ad and Unity Ads (`BP_Rewarded_Android`,
  /// `BP_Interstitial_Android`, `BP_Banner_Android`) in the background so ads
  /// are buffered ahead of time for zero-delay triggers.
  Future<void> preloadPostActionVideoAd() async {
    if (UnityAdsConfig.isSupportedPlatform) {
      unawaited(UnityAdsService.instance.preloadAll());
    }

    if (!AdMobConfig.isSupportedPlatform ||
        _preloadedPostActionAd != null ||
        _isPreloadingPostActionAd ||
        _isVideoAdPlaying) {
      return;
    }
    _isPreloadingPostActionAd = true;
    _preloadRetryTimer?.cancel();

    try {
      final bool sdkReady = await AdMobConfig.ensureInitialized();
      if (!sdkReady) {
        _isPreloadingPostActionAd = false;
        _schedulePreloadRetryOnFailure();
        return;
      }

      DualAdManager.logEvent(
        network: 'AdMob',
        placementId: AdMobConfig.rewardedAdUnitId,
        event: 'preload_start',
      );

      RewardedAd.load(
        adUnitId: AdMobConfig.rewardedAdUnitId,
        request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (RewardedAd ad) {
            _isPreloadingPostActionAd = false;
            _preloadRetryAttempt = 0;
            _preloadedPostActionAd?.dispose();
            _preloadedPostActionAd = ad;
            DualAdManager.instance.recordAdMobSuccess(
              AdFormatType.rewarded,
              placementId: AdMobConfig.rewardedAdUnitId,
              event: 'preload_success',
            );
          },
          onAdFailedToLoad: (LoadAdError error) {
            _isPreloadingPostActionAd = false;
            DualAdManager.instance.recordAdMobFailure(
              AdFormatType.rewarded,
              placementId: AdMobConfig.rewardedAdUnitId,
              errorCode: '${error.code}',
              message: error.message,
              event: 'preload_failed',
            );
            _schedulePreloadRetryOnFailure();
          },
        ),
      );
    } catch (e) {
      _isPreloadingPostActionAd = false;
      DualAdManager.instance.recordAdMobFailure(
        AdFormatType.rewarded,
        placementId: AdMobConfig.rewardedAdUnitId,
        errorCode: 'PRELOAD_EXCEPTION',
        message: e.toString(),
        event: 'preload_exception',
      );
      _schedulePreloadRetryOnFailure();
    }
  }

  void _schedulePreloadRetryOnFailure() {
    if (_isVideoAdPlaying || _preloadedPostActionAd != null) return;
    if (_preloadRetryAttempt >= _preloadRetryDelaysSec.length) return;
    final delaySec = _preloadRetryDelaysSec[_preloadRetryAttempt];
    _preloadRetryAttempt++;
    _preloadRetryTimer?.cancel();
    _preloadRetryTimer = Timer(Duration(seconds: delaySec), () {
      if (!_isVideoAdPlaying && _preloadedPostActionAd == null) {
        preloadPostActionVideoAd();
      }
    });
  }

  /// Displays a clear "Your proof has been uploaded" confirmation FIRST so the
  /// user is assured their proof was saved, then plays the highest-priority
  /// ready video ad:
  /// 1. AdMob RewardedAd (when verified & ready)
  /// 2. Unity `BP_Rewarded_Android`
  /// 3. Unity `BP_Interstitial_Android`
  ///
  /// Returns [VideoAdPlayResult] containing the exact serving network
  /// (`"AdMob"`, `"Unity"`, or `"None"`) and `placementId`.
  /// Never blocks or fails proof submission when ads are unavailable or slow.
  Future<VideoAdPlayResult> showPostWinProofVideoAd(
    BuildContext context, {
    String source = 'win_proof_upload',
    String? confirmationSubtitle,
    void Function(String network, String placementId)? onAdServed,
  }) async {
    if ((!AdMobConfig.isSupportedPlatform &&
            !UnityAdsConfig.isSupportedPlatform) ||
        _isShowingPostActionAd) {
      return const VideoAdPlayResult.none(
        formatLabel: 'Rewarded',
        errorCode: 'SKIPPED_OR_BUSY',
        message: 'Post-proof video skipped (unsupported platform or busy)',
      );
    }
    if (!context.mounted) {
      return const VideoAdPlayResult.none(
        formatLabel: 'Rewarded',
        errorCode: 'UNMOUNTED',
      );
    }

    _isShowingPostActionAd = true;
    isPostWinProofAdFlowActiveNotifier.value = true;

    BuildContext? dialogContext;
    bool dialogOpen = false;
    VideoAdPlayResult servedResult = const VideoAdPlayResult.none(
      formatLabel: 'Rewarded',
      errorCode: 'NO_FILL',
      message: 'No video ad available for post-proof slot',
    );

    void closeConfirmationDialogIfOpen() {
      if (dialogOpen && dialogContext != null) {
        try {
          if (dialogContext!.mounted) {
            Navigator.of(dialogContext!, rootNavigator: true).pop();
          }
        } catch (_) {}
      }
      dialogOpen = false;
      dialogContext = null;
    }

    try {
      // 1. Show clear confirmation immediately so the user knows their win
      //    proof uploaded safely before any video ad opens.
      final ValueNotifier<String> statusText =
          ValueNotifier<String>('Starting video ad...');

      dialogOpen = true;
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          useRootNavigator: true,
          builder: (ctx) {
            dialogContext = ctx;
            return PopScope(
              canPop: false,
              child: AlertDialog(
                backgroundColor: const Color(0xFF0F172A),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                  side: const BorderSide(
                    color: Color(0xFF00FF88),
                    width: 1.5,
                  ),
                ),
                contentPadding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: const Color(0xFF00FF88).withOpacity(0.15),
                        border: Border.all(
                          color: const Color(0xFF00FF88),
                          width: 2,
                        ),
                      ),
                      child: const Icon(
                        Icons.check_circle_rounded,
                        color: Color(0xFF00FF88),
                        size: 36,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Your proof has been uploaded',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      (confirmationSubtitle != null &&
                              confirmationSubtitle.trim().isNotEmpty)
                          ? confirmationSubtitle.trim()
                          : 'Your win proof has been submitted for review.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 12.5,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.06),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: ValueListenableBuilder<String>(
                        valueListenable: statusText,
                        builder: (_, label, __) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  Color(0xFF00FF88),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Flexible(
                              child: Text(
                                label,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ).whenComplete(() {
          dialogOpen = false;
          dialogContext = null;
          statusText.dispose();
        }),
      );

      // 2. Keep the confirmation visible for at least 1.4s while checking
      //    instant preloaded ads across AdMob, Unity Rewarded, and Unity
      //    Interstitial — capping any on-demand fetch to 3.5s so proof upload
      //    is NEVER stalled or blocked.
      final Future<void> minVisibilityFuture =
          Future<void>.delayed(const Duration(milliseconds: 1400));

      RewardedAd? readyAdMobAd;
      if (_preloadedPostActionAd != null) {
        readyAdMobAd = _preloadedPostActionAd;
        _preloadedPostActionAd = null;
      }

      final bool hasInstantUnityRewarded =
          UnityAdsService.instance.isRewardedLoaded;
      final bool hasInstantUnityInterstitial =
          UnityAdsService.instance.isInterstitialLoaded;

      if (readyAdMobAd == null &&
          !hasInstantUnityRewarded &&
          !hasInstantUnityInterstitial) {
        if (dialogOpen) {
          statusText.value = 'Preparing sponsored video...';
        }
        // Race fast non-blocking loads in parallel (max 3.5s)
        final List<Future<void>> warmFetches = <Future<void>>[];
        if (AdMobConfig.isSupportedPlatform &&
            !DualAdManager.instance.isAdMobInCooldown(AdFormatType.rewarded)) {
          warmFetches.add(
            _acquireBufferedOrLoadRewardedAd(
              timeout: const Duration(milliseconds: 3500),
            ).then((ad) {
              if (ad != null) {
                if (readyAdMobAd == null) {
                  readyAdMobAd = ad;
                } else if (_preloadedPostActionAd == null) {
                  _preloadedPostActionAd = ad;
                } else {
                  ad.dispose();
                }
              }
            }),
          );
        }
        if (UnityAdsConfig.isSupportedPlatform) {
          warmFetches.add(
            UnityAdsService.instance
                .loadRewardedAd(timeout: const Duration(milliseconds: 3500))
                .then((_) {}),
          );
          warmFetches.add(
            UnityAdsService.instance
                .loadInterstitialAd(
                    timeout: const Duration(milliseconds: 3500))
                .then((_) {}),
          );
        }
        if (warmFetches.isNotEmpty) {
          await Future.wait(warmFetches).timeout(
            const Duration(milliseconds: 3600),
            onTimeout: () => const <void>[],
          );
        }
      }

      await minVisibilityFuture;

      final bool unityRewardedNow = UnityAdsService.instance.isRewardedLoaded;
      final bool unityInterstitialNow =
          UnityAdsService.instance.isInterstitialLoaded;

      if (readyAdMobAd == null &&
          !unityRewardedNow &&
          !unityInterstitialNow) {
        DualAdManager.logEvent(
          network: 'None',
          placementId: 'BP_Rewarded_Android|BP_Interstitial_Android',
          event: 'post_proof_no_ad_proceed_cleanly',
          slot: source,
        );
        DualAdManager.instance.recordVideoAdServed(
          servedResult,
          slot: source,
        );
        closeConfirmationDialogIfOpen();
        return servedResult;
      }

      // 3. Close the confirmation dialog right as the fullscreen video ad opens.
      closeConfirmationDialogIfOpen();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!context.mounted) {
        if (readyAdMobAd != null) {
          if (_preloadedPostActionAd == null) {
            _preloadedPostActionAd = readyAdMobAd;
          } else {
            readyAdMobAd!.dispose();
          }
        }
        return servedResult;
      }

      bool adWasShown = false;

      // Priority 1: Ready AdMob RewardedAd (when verified & cached)
      if (readyAdMobAd != null) {
        final res = await _presentAdMobRewardedAd(readyAdMobAd!, slot: source);
        if (res.shown) {
          adWasShown = true;
          servedResult = VideoAdPlayResult(
            network: 'AdMob',
            placementId: AdMobConfig.rewardedAdUnitId,
            formatLabel: 'Rewarded',
            shown: true,
            earnedReward: res.earnedReward,
          );
        }
      }

      // Priority 2: Unity BP_Rewarded_Android
      if (!adWasShown &&
          UnityAdsConfig.isSupportedPlatform &&
          UnityAdsService.instance.isRewardedLoaded) {
        final res = await _presentUnityRewardedAd(
          slot: source,
          autoLoadIfNeeded: false,
        );
        if (res.shown) {
          adWasShown = true;
          servedResult = VideoAdPlayResult(
            network: 'Unity',
            placementId: res.placementId,
            formatLabel: 'Rewarded',
            shown: true,
            earnedReward: res.completed,
            errorCode: res.errorCode,
            message: res.message,
          );
        }
      }

      // Priority 3: Unity BP_Interstitial_Android fallback
      if (!adWasShown &&
          UnityAdsConfig.isSupportedPlatform &&
          UnityAdsService.instance.isInterstitialLoaded) {
        DualAdManager.logEvent(
          network: 'Unity',
          placementId: UnityAdsConfig.interstitialPlacementId,
          event: 'fallback_to_interstitial',
          slot: source,
        );
        final res = await _presentUnityInterstitialAd(
          slot: source,
          autoLoadIfNeeded: false,
        );
        if (res.shown) {
          adWasShown = true;
          servedResult = VideoAdPlayResult(
            network: 'Unity',
            placementId: res.placementId,
            formatLabel: 'Interstitial',
            shown: true,
            earnedReward: false,
            errorCode: res.errorCode,
            message: res.message,
          );
        }
      }

      DualAdManager.instance.recordVideoAdServed(
        servedResult,
        context: context.mounted ? context : null,
        slot: source,
      );
      if (servedResult.shown) {
        onAdServed?.call(servedResult.network, servedResult.placementId);
        // Brief settle guard after closing the ad so stray back events don't pop
        // the underlying screen accidentally.
        await Future<void>.delayed(const Duration(milliseconds: 220));
      }
      return servedResult;
    } catch (e) {
      DualAdManager.logEvent(
        network: 'None',
        placementId: 'post_win_proof',
        event: 'post_proof_error_proceed_cleanly',
        slot: source,
        errorCode: 'EXCEPTION',
        message: e.toString(),
      );
      servedResult = VideoAdPlayResult.none(
        formatLabel: 'Rewarded',
        errorCode: 'EXCEPTION',
        message: e.toString(),
      );
      DualAdManager.instance.recordVideoAdServed(
        servedResult,
        slot: source,
      );
      return servedResult;
    } finally {
      closeConfirmationDialogIfOpen();
      _isVideoAdPlaying = false;
      _isShowingPostActionAd = false;
      isPostWinProofAdFlowActiveNotifier.value = false;
      _scheduleNextPreloadAfterPlayback();
    }
  }

  Future<RewardedAd?> _loadSingleRewardedAdWithTimeout({
    required Duration timeout,
  }) async {
    final completer = Completer<RewardedAd?>();
    bool timedOut = false;

    try {
      RewardedAd.load(
        adUnitId: AdMobConfig.rewardedAdUnitId,
        request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (RewardedAd ad) {
            DualAdManager.instance.recordAdMobSuccess(
              AdFormatType.rewarded,
              placementId: AdMobConfig.rewardedAdUnitId,
              event: 'on_demand_load_success',
            );
            if (timedOut || completer.isCompleted) {
              // Keep it cached for the next ad playback rather than wasting it.
              if (_preloadedPostActionAd == null) {
                _preloadedPostActionAd = ad;
              } else {
                ad.dispose();
              }
              return;
            }
            completer.complete(ad);
          },
          onAdFailedToLoad: (LoadAdError error) {
            DualAdManager.instance.recordAdMobFailure(
              AdFormatType.rewarded,
              placementId: AdMobConfig.rewardedAdUnitId,
              errorCode: '${error.code}',
              message: error.message,
              event: 'on_demand_load_failed',
            );
            if (!completer.isCompleted) completer.complete(null);
          },
        ),
      );
    } catch (e) {
      DualAdManager.instance.recordAdMobFailure(
        AdFormatType.rewarded,
        placementId: AdMobConfig.rewardedAdUnitId,
        errorCode: 'LOAD_EXCEPTION',
        message: e.toString(),
        event: 'on_demand_load_exception',
      );
      if (!completer.isCompleted) completer.complete(null);
    }

    return completer.future.timeout(
      timeout,
      onTimeout: () {
        timedOut = true;
        DualAdManager.instance.recordAdMobFailure(
          AdFormatType.rewarded,
          placementId: AdMobConfig.rewardedAdUnitId,
          errorCode: 'TIMEOUT',
          message:
              'AdMob rewarded on-demand load timed out after ${timeout.inMilliseconds}ms',
          event: 'on_demand_load_timeout',
        );
        return null;
      },
    );
  }
}

/// Locks back navigation on win-proof screens while the "Your proof has been
/// uploaded" confirmation and Video Ad flow are active, releasing
/// only after the video ad completes and is closed via the top 'X' button.
class PostWinProofPopGuard extends StatelessWidget {
  final Widget child;
  const PostWinProofPopGuard({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: AdFreeService.isPostWinProofAdFlowActiveNotifier,
      builder: (_, isLocked, guardedChild) => PopScope(
        canPop: !isLocked,
        child: guardedChild!,
      ),
      child: child,
    );
  }
}
