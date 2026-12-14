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
  // Centralized Google Mobile Ads Rewarded Ad Unit ID (Test ID by default)
  static String get rewardedTestAdUnitId => AdMobConfig.rewardedAdUnitId;

  // ValueNotifiers for reactive UI updates
  static final ValueNotifier<DateTime?> adFreeUntilNotifier =
      ValueNotifier<DateTime?>(null);
  static final ValueNotifier<String> remainingTimeNotifier =
      ValueNotifier<String>('');
  static final ValueNotifier<bool> isLoadingAdNotifier =
      ValueNotifier<bool>(false);

  Timer? _tickerTimer;
  bool _isInitialized = false;

  // Dedicated preloaded Rewarded Video Ad for post-Win-Proof upload triggers
  RewardedAd? _preloadedPostActionAd;
  bool _isPreloadingPostActionAd = false;
  bool _isShowingPostActionAd = false;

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

  /// Load and display rewarded ad on user button tap
  Future<void> showRewardedAd(BuildContext context) async {
    if (isLoadingAdNotifier.value) return;

    isLoadingAdNotifier.value = true;

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: const Color(0xFF1E1F28),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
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

    await AdMobConfig.ensureInitialized();

    RewardedAd.load(
      adUnitId: rewardedTestAdUnitId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (RewardedAd ad) {
          isLoadingAdNotifier.value = false;

          ad.fullScreenContentCallback = FullScreenContentCallback(
            onAdShowedFullScreenContent: (RewardedAd ad) {
              debugPrint('Rewarded ad showed full screen.');
            },
            onAdDismissedFullScreenContent: (RewardedAd ad) {
              debugPrint('Rewarded ad dismissed.');
              ad.dispose();
            },
            onAdFailedToShowFullScreenContent: (RewardedAd ad, AdError error) {
              debugPrint('Rewarded ad failed to show: $error');
              ad.dispose();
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

          ad.show(
            onUserEarnedReward: (AdWithoutView ad, RewardItem reward) async {
              debugPrint(
                  'User earned reward: ${reward.amount} ${reward.type}');
              await activateAdFree(duration: const Duration(hours: 1));

              if (context.mounted) {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    backgroundColor: const Color(0xFF1E1F28),
                    behavior: SnackBarBehavior.floating,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: const BorderSide(
                          color: Color(0xFF00FF88), width: 1.5),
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
        },
        onAdFailedToLoad: (LoadAdError error) {
          isLoadingAdNotifier.value = false;
          debugPrint('Rewarded ad failed to load: $error');
          if (context.mounted) {
            ScaffoldMessenger.of(context).hideCurrentSnackBar();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                backgroundColor: const Color(0xFF1E1F28),
                content: Text(
                  'ad_could_not_be_loaded'.tr(args: [error.message]),
                  style: const TextStyle(
                      color: Colors.redAccent, fontSize: 12),
                ),
              ),
            );
          }
        },
      ),
    );
  }

  /// =========================================================================
  /// FIXED: Show Rewarded Ad for Action (earn coins, join tournament, etc.)
  /// Guarantees reward via fallback if ad is skipped or fails
  /// =========================================================================
  Future<void> showRewardedAdForAction({
    required BuildContext context,
    required String actionTitle,
    required VoidCallback onRewardEarned,
  }) async {
    if (isLoadingAdNotifier.value) return;
    isLoadingAdNotifier.value = true;

    if (context.mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF1E1F28),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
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

    await AdMobConfig.ensureInitialized();

    RewardedAd.load(
      adUnitId: rewardedTestAdUnitId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (RewardedAd ad) {
          isLoadingAdNotifier.value = false;

          ad.fullScreenContentCallback = FullScreenContentCallback(
            onAdShowedFullScreenContent: (ad) {
              debugPrint('Rewarded ad showed for action: $actionTitle');
            },
            onAdDismissedFullScreenContent: (ad) {
              debugPrint('Rewarded ad dismissed.');
              ad.dispose();

              if (!rewardGiven && context.mounted) {
                _showFallbackAdDialog(context, actionTitle, () {
                  if (!rewardGiven) {
                    rewardGiven = true;
                    onRewardEarned();
                  }
                });
              }
            },
            onAdFailedToShowFullScreenContent: (ad, err) {
              debugPrint('Rewarded ad failed to show: $err');
              ad.dispose();
              if (!rewardGiven && context.mounted) {
                _showFallbackAdDialog(context, actionTitle, () {
                  if (!rewardGiven) {
                    rewardGiven = true;
                    onRewardEarned();
                  }
                });
              }
            },
          );

          ad.show(
            onUserEarnedReward: (AdWithoutView ad, RewardItem reward) {
              debugPrint('User earned reward for action: $actionTitle');
              if (!rewardGiven) {
                rewardGiven = true;
                onRewardEarned();
              }
            },
          );
        },
        onAdFailedToLoad: (LoadAdError error) {
          isLoadingAdNotifier.value = false;
          debugPrint('Rewarded ad failed to load: $error');
          if (!rewardGiven && context.mounted) {
            _showFallbackAdDialog(context, actionTitle, () {
              if (!rewardGiven) {
                rewardGiven = true;
                onRewardEarned();
              }
            });
          }
        },
      ),
    );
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

  /// Preloads a Rewarded Video Ad in the background so post-Win-Proof ads
  /// appear smoothly without delaying the user.
  Future<void> preloadPostActionVideoAd() async {
    if (!AdMobConfig.isSupportedPlatform ||
        _preloadedPostActionAd != null ||
        _isPreloadingPostActionAd) {
      return;
    }
    _isPreloadingPostActionAd = true;

    try {
      final bool sdkReady = await AdMobConfig.ensureInitialized();
      if (!sdkReady) {
        _isPreloadingPostActionAd = false;
        return;
      }

      RewardedAd.load(
        adUnitId: AdMobConfig.rewardedAdUnitId,
        request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (RewardedAd ad) {
            _isPreloadingPostActionAd = false;
            _preloadedPostActionAd?.dispose();
            _preloadedPostActionAd = ad;
          },
          onAdFailedToLoad: (LoadAdError error) {
            _isPreloadingPostActionAd = false;
            debugPrint(
              '[AdFreeService] Post-action rewarded video preload failed: $error',
            );
          },
        ),
      );
    } catch (e) {
      _isPreloadingPostActionAd = false;
      debugPrint('[AdFreeService] Post-action video preload exception: $e');
    }
  }

  /// Displays a Rewarded Video Ad immediately after a confirmed Win Proof upload.
  /// Handles ad dismissal, load failure, or timeout gracefully so the user's
  /// uploaded proof is never blocked or interrupted.
  Future<void> showPostWinProofVideoAd(
    BuildContext context, {
    String source = 'win_proof_upload',
  }) async {
    if (!AdMobConfig.isSupportedPlatform || _isShowingPostActionAd) {
      return;
    }
    _isShowingPostActionAd = true;

    try {
      // Brief pause so the Win Proof success confirmation SnackBar registers visibly first.
      await Future.delayed(const Duration(milliseconds: 550));
      if (!context.mounted) {
        _isShowingPostActionAd = false;
        return;
      }

      final bool sdkReady = await AdMobConfig.ensureInitialized();
      if (!sdkReady || !context.mounted) {
        _isShowingPostActionAd = false;
        return;
      }

      RewardedAd? adToShow = _preloadedPostActionAd;
      _preloadedPostActionAd = null;

      if (adToShow == null) {
        adToShow = await _loadSingleRewardedAdWithTimeout(
          timeout: const Duration(seconds: 4),
        );
      }

      if (adToShow == null || !context.mounted) {
        adToShow?.dispose();
        _isShowingPostActionAd = false;
        preloadPostActionVideoAd();
        return;
      }

      final completer = Completer<void>();
      adToShow.fullScreenContentCallback = FullScreenContentCallback(
        onAdShowedFullScreenContent: (RewardedAd ad) {
          debugPrint('[AdFreeService] Post-Win-Proof video ad shown ($source)');
        },
        onAdDismissedFullScreenContent: (RewardedAd ad) {
          debugPrint(
            '[AdFreeService] Post-Win-Proof video ad dismissed ($source)',
          );
          ad.dispose();
          if (!completer.isCompleted) completer.complete();
        },
        onAdFailedToShowFullScreenContent: (RewardedAd ad, AdError error) {
          debugPrint(
            '[AdFreeService] Post-Win-Proof video ad failed to show ($source): $error',
          );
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

      await completer.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () {},
      );
    } catch (e) {
      debugPrint(
        '[AdFreeService] Post-Win-Proof video ad error ($source): $e',
      );
    } finally {
      _isShowingPostActionAd = false;
      preloadPostActionVideoAd();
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
              // Keep it cached for the next upload rather than wasting it.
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
              '[AdFreeService] On-demand post-Win-Proof video load failed: $error',
            );
            if (!completer.isCompleted) completer.complete(null);
          },
        ),
      );
    } catch (e) {
      debugPrint(
        '[AdFreeService] On-demand post-Win-Proof video load exception: $e',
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
