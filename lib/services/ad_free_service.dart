import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:easy_localization/easy_localization.dart';
import '../config/admob_config.dart';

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

  /// True while the post-Win-Proof upload confirmation + rewarded video ad flow
  /// is active. Win-proof screens listen to this via PopScope to keep the screen
  /// from navigating back until the video ad completes and is closed via 'X'.
  static final ValueNotifier<bool> isPostWinProofAdFlowActiveNotifier =
      ValueNotifier<bool>(false);

  Timer? _tickerTimer;
  Timer? _preloadRetryTimer;
  bool _isInitialized = false;

  // Shared pre-buffered Rewarded Video Ad used across Sponsored Ad, Ad-Free,
  // and post-Win-Proof triggers to eliminate 4G/slow-network stuttering.
  RewardedAd? _preloadedPostActionAd;
  bool _isPreloadingPostActionAd = false;
  bool _isShowingPostActionAd = false;
  bool _isVideoAdPlaying = false;
  int _preloadRetryAttempt = 0;

  static const List<int> _preloadRetryDelaysSec = <int>[5, 12, 25, 45];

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

  /// Takes a pre-buffered RewardedAd if available, otherwise loads one with a
  /// generous slow-network timeout (and one automatic retry on slow 4G/3G).
  Future<RewardedAd?> _acquireBufferedOrLoadRewardedAd({
    Duration timeout = const Duration(seconds: 18),
  }) async {
    if (_preloadedPostActionAd != null) {
      final cached = _preloadedPostActionAd;
      _preloadedPostActionAd = null;
      return cached;
    }

    final bool sdkReady = await AdMobConfig.ensureInitialized();
    if (!sdkReady) return null;

    // First attempt
    final firstHalf = Duration(
      milliseconds: (timeout.inMilliseconds * 0.65).round().clamp(6000, 15000),
    );
    RewardedAd? ad = await _loadSingleRewardedAdWithTimeout(timeout: firstHalf);
    if (ad != null) return ad;

    // Second attempt for slow / fluctuating 4G connections
    final remainingMs = timeout.inMilliseconds - firstHalf.inMilliseconds;
    if (remainingMs >= 3500) {
      await Future.delayed(const Duration(milliseconds: 900));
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

  /// Load and display rewarded ad on user button tap (uses pre-buffered video
  /// ad when available to prevent 4G/slow-network stuttering).
  Future<void> showRewardedAd(BuildContext context) async {
    if (isLoadingAdNotifier.value || _isVideoAdPlaying) return;

    isLoadingAdNotifier.value = true;

    if (context.mounted && _preloadedPostActionAd == null) {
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

    try {
      final RewardedAd? ad = await _acquireBufferedOrLoadRewardedAd(
        timeout: const Duration(seconds: 18),
      );
      isLoadingAdNotifier.value = false;

      if (ad == null || !context.mounted) {
        ad?.dispose();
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
        _scheduleNextPreloadAfterPlayback();
        return;
      }

      _isVideoAdPlaying = true;
      // Pause background preload retries while video plays so 4G bandwidth is
      // dedicated strictly to smooth video playback.
      _preloadRetryTimer?.cancel();

      try {
        await ad.setImmersiveMode(true);
      } catch (_) {}

      ad.fullScreenContentCallback = FullScreenContentCallback(
        onAdShowedFullScreenContent: (RewardedAd shownAd) {
          debugPrint('Rewarded ad showed full screen.');
        },
        onAdDismissedFullScreenContent: (RewardedAd dismissedAd) {
          debugPrint('Rewarded ad dismissed.');
          _isVideoAdPlaying = false;
          dismissedAd.dispose();
          _scheduleNextPreloadAfterPlayback();
        },
        onAdFailedToShowFullScreenContent: (RewardedAd failedAd, AdError error) {
          debugPrint('Rewarded ad failed to show: $error');
          _isVideoAdPlaying = false;
          failedAd.dispose();
          _scheduleNextPreloadAfterPlayback();
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                backgroundColor: const Color(0xFF1E1F28),
                content: Text(
                  'failed_to_display_ad'.tr(args: [error.message]),
                  style: const TextStyle(color: Colors.redAccent),
                ),
              ),
            );
          }
        },
      );

      await ad.show(
        onUserEarnedReward: (AdWithoutView shownAd, RewardItem reward) async {
          debugPrint('User earned reward: ${reward.amount} ${reward.type}');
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
        },
      );
    } catch (e) {
      isLoadingAdNotifier.value = false;
      _isVideoAdPlaying = false;
      debugPrint('Rewarded ad error: $e');
      _scheduleNextPreloadAfterPlayback();
    }
  }

  /// =========================================================================
  /// Show Rewarded Ad for Action (earn coins, join tournament, etc.)
  /// Uses pre-buffered RewardedAd for smooth 4G/slow-network playback.
  /// When [requireRewardEarned] is true (e.g., 25-Coin rewards), [onRewardEarned]
  /// is invoked strictly when AdMob's `onUserEarnedReward` callback fires.
  /// =========================================================================
  Future<void> showRewardedAdForAction({
    required BuildContext context,
    required String actionTitle,
    required VoidCallback onRewardEarned,
    bool requireRewardEarned = false,
    VoidCallback? onAdNotCompleted,
  }) async {
    if (isLoadingAdNotifier.value || _isVideoAdPlaying) {
      onAdNotCompleted?.call();
      return;
    }
    isLoadingAdNotifier.value = true;

    if (context.mounted && _preloadedPostActionAd == null) {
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
      final RewardedAd? ad = await _acquireBufferedOrLoadRewardedAd(
        timeout: const Duration(seconds: 16),
      );
      isLoadingAdNotifier.value = false;

      if (ad == null) {
        _scheduleNextPreloadAfterPlayback();
        if (requireRewardEarned) {
          notifyIncomplete('No video ad available right now. Please try again shortly.');
        } else if (!rewardGiven && context.mounted) {
          _showFallbackAdDialog(context, actionTitle, () {
            if (!rewardGiven) {
              rewardGiven = true;
              onRewardEarned();
            }
          });
        }
        return;
      }

      if (!context.mounted) {
        // Return unused preloaded ad to cache instead of throwing it away.
        if (_preloadedPostActionAd == null) {
          _preloadedPostActionAd = ad;
        } else {
          ad.dispose();
        }
        notifyIncomplete(null);
        return;
      }

      _isVideoAdPlaying = true;
      _preloadRetryTimer?.cancel();

      try {
        await ad.setImmersiveMode(true);
      } catch (_) {}

      ad.fullScreenContentCallback = FullScreenContentCallback(
        onAdShowedFullScreenContent: (shownAd) {
          debugPrint('Rewarded ad showed for action: $actionTitle');
        },
        onAdDismissedFullScreenContent: (dismissedAd) {
          debugPrint('Rewarded ad dismissed (rewardGiven=$rewardGiven).');
          _isVideoAdPlaying = false;
          dismissedAd.dispose();
          _scheduleNextPreloadAfterPlayback();

          if (!rewardGiven) {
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
          }
        },
        onAdFailedToShowFullScreenContent: (failedAd, err) {
          debugPrint('Rewarded ad failed to show: $err');
          _isVideoAdPlaying = false;
          failedAd.dispose();
          _scheduleNextPreloadAfterPlayback();
          if (!rewardGiven) {
            if (requireRewardEarned) {
              notifyIncomplete('Video ad could not be displayed. Please try again.');
            } else if (context.mounted) {
              _showFallbackAdDialog(context, actionTitle, () {
                if (!rewardGiven) {
                  rewardGiven = true;
                  onRewardEarned();
                }
              });
            }
          }
        },
      );

      await ad.show(
        onUserEarnedReward: (AdWithoutView shownAd, RewardItem reward) {
          debugPrint(
            '[AdFreeService] User earned reward for action ($actionTitle): '
            '${reward.amount} ${reward.type}',
          );
          if (!rewardGiven) {
            rewardGiven = true;
            onRewardEarned();
          }
        },
      );
    } catch (e) {
      isLoadingAdNotifier.value = false;
      _isVideoAdPlaying = false;
      debugPrint('Rewarded ad for action error: $e');
      _scheduleNextPreloadAfterPlayback();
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
    if (!AdMobConfig.isSupportedPlatform) return;
    _preloadRetryTimer?.cancel();
    _preloadRetryTimer = Timer(const Duration(seconds: 2), () {
      if (!_isVideoAdPlaying && !_isShowingPostActionAd) {
        preloadPostActionVideoAd();
      }
    });
  }

  /// Preloads a Rewarded Video Ad in the background with exponential retry
  /// backoff so ads buffer ahead of time even on slow 4G/3G networks.
  Future<void> preloadPostActionVideoAd() async {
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

      RewardedAd.load(
        adUnitId: AdMobConfig.rewardedAdUnitId,
        request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (RewardedAd ad) {
            _isPreloadingPostActionAd = false;
            _preloadRetryAttempt = 0;
            _preloadedPostActionAd?.dispose();
            _preloadedPostActionAd = ad;
            debugPrint('[AdFreeService] Rewarded video pre-buffered and ready.');
          },
          onAdFailedToLoad: (LoadAdError error) {
            _isPreloadingPostActionAd = false;
            debugPrint(
              '[AdFreeService] Rewarded video preload failed (attempt $_preloadRetryAttempt): $error',
            );
            _schedulePreloadRetryOnFailure();
          },
        ),
      );
    } catch (e) {
      _isPreloadingPostActionAd = false;
      debugPrint('[AdFreeService] Post-action video preload exception: $e');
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
  /// user is assured their proof was saved, then plays the pre-buffered
  /// Rewarded Video Ad while locking back navigation until the video ad
  /// completes and is closed via the top 'X' button.
  Future<void> showPostWinProofVideoAd(
    BuildContext context, {
    String source = 'win_proof_upload',
    String? confirmationSubtitle,
  }) async {
    if (!AdMobConfig.isSupportedPlatform || _isShowingPostActionAd) {
      return;
    }
    if (!context.mounted) return;

    _isShowingPostActionAd = true;
    isPostWinProofAdFlowActiveNotifier.value = true;

    BuildContext? dialogContext;
    bool dialogOpen = false;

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
      // 1. Show a clear, unmistakable confirmation first so the user knows
      //    their win proof uploaded safely before the video ad starts.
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

      // 2. Simultaneously guarantee the "Your proof has been uploaded" message
      //    stays visible for at least 1.8s AND ensure the Rewarded Video Ad is
      //    fully buffered (allowing up to 15s on slow 4G/3G networks).
      final Future<void> minVisibilityFuture =
          Future<void>.delayed(const Duration(milliseconds: 1800));
      final Future<RewardedAd?> adLoadFuture = _acquireBufferedOrLoadRewardedAd(
        timeout: const Duration(seconds: 15),
      );

      await minVisibilityFuture;

      RewardedAd? adToShow;
      bool adAlreadyDone = false;
      adLoadFuture.then((_) => adAlreadyDone = true);
      if (!adAlreadyDone && dialogOpen) {
        statusText.value = 'Loading video ad...';
      }
      adToShow = await adLoadFuture;

      if (adToShow == null || !context.mounted) {
        adToShow?.dispose();
        // Keep confirmation briefly readable even if network had no ad fill
        await Future<void>.delayed(const Duration(milliseconds: 400));
        closeConfirmationDialogIfOpen();
        return;
      }

      // 3. Close the confirmation dialog right as the fullscreen video ad opens.
      //    Keep isPostWinProofAdFlowActiveNotifier = true until the video ad
      //    completes and the user taps the top 'X' close button.
      closeConfirmationDialogIfOpen();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      if (!context.mounted) {
        if (_preloadedPostActionAd == null) {
          _preloadedPostActionAd = adToShow;
        } else {
          adToShow.dispose();
        }
        return;
      }

      _isVideoAdPlaying = true;
      _preloadRetryTimer?.cancel();

      try {
        await adToShow.setImmersiveMode(true);
      } catch (_) {}

      final completer = Completer<void>();
      adToShow.fullScreenContentCallback = FullScreenContentCallback(
        onAdShowedFullScreenContent: (RewardedAd ad) {
          debugPrint('[AdFreeService] Post-Win-Proof video ad shown ($source)');
        },
        onAdDismissedFullScreenContent: (RewardedAd ad) {
          debugPrint(
            '[AdFreeService] Post-Win-Proof video ad dismissed via close button ($source)',
          );
          _isVideoAdPlaying = false;
          ad.dispose();
          if (!completer.isCompleted) completer.complete();
        },
        onAdFailedToShowFullScreenContent: (RewardedAd ad, AdError error) {
          debugPrint(
            '[AdFreeService] Post-Win-Proof video ad failed to show ($source): $error',
          );
          _isVideoAdPlaying = false;
          ad.dispose();
          if (!completer.isCompleted) completer.complete();
        },
      );

      await adToShow.show(
        onUserEarnedReward: (AdWithoutView ad, RewardItem reward) {
          debugPrint(
            '[AdFreeService] Post-Win-Proof video ad completed ($source): ${reward.amount} ${reward.type}',
          );
        },
      );

      // Hold the flow (and keep back-nav locked) until the user closes the
      // completed video ad via the top 'X' button.
      await completer.future.timeout(
        const Duration(seconds: 120),
        onTimeout: () {
          _isVideoAdPlaying = false;
        },
      );

      // Brief settle guard after closing the ad so stray back events don't pop
      // the underlying screen accidentally.
      await Future<void>.delayed(const Duration(milliseconds: 220));
    } catch (e) {
      debugPrint(
        '[AdFreeService] Post-Win-Proof video ad error ($source): $e',
      );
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
            debugPrint(
              '[AdFreeService] On-demand rewarded video load failed: $error',
            );
            if (!completer.isCompleted) completer.complete(null);
          },
        ),
      );
    } catch (e) {
      debugPrint(
        '[AdFreeService] On-demand rewarded video load exception: $e',
      );
      if (!completer.isCompleted) completer.complete(null);
    }

    return completer.future.timeout(
      timeout,
      onTimeout: () {
        timedOut = true;
        return null;
      },
    );
  }
}

/// Locks back navigation on win-proof screens while the "Your proof has been
/// uploaded" confirmation and Rewarded Video Ad flow are active, releasing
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

