// ===============================================================================
// EARN COINS SCREEN — Multi-Language Live Translation & Adaptive Day/Night Theme
// - 7-Day Daily Check-in Streak (Day 1: 50 -> Day 7: 110, missing a day resets)
// - Rewarded Video Ads (+25 G-Coins, 12 ads/calendar date, 1m/5m blurred cooldowns)
// - Curved Flying Coin Animation + Crisp Coin-Collect Sound + Pulsing Wallet Badge
// File: lib/screens/earn_coins_screen.dart
// ===============================================================================

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:easy_localization/easy_localization.dart';
import '../constants/gamer_theme.dart';
import '../models/coin_wallet_model.dart';
import '../models/team_model.dart';
import '../services/ad_free_service.dart';
import '../services/app_share_service.dart';
import '../services/coin_earning_schedule_service.dart';
import '../services/coin_wallet_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/supabase_service.dart';
import '../services/team_service.dart';
import '../services/theme_service.dart';
import '../services/wallet_repository.dart';
import '../widgets/coin_earning_cards.dart';
import '../widgets/flying_coin_overlay.dart';
import 'teams_screen.dart';

class EarnCoinsScreen extends StatefulWidget {
  const EarnCoinsScreen({Key? key}) : super(key: key);

  @override
  State<EarnCoinsScreen> createState() => _EarnCoinsScreenState();
}

class _EarnCoinsScreenState extends State<EarnCoinsScreen>
    with WidgetsBindingObserver {
  final CoinWalletService _walletService = CoinWalletService();
  final CoinEarningScheduleService _scheduleService =
      CoinEarningScheduleService();
  final TextEditingController _referralInputController =
      TextEditingController();

  final GlobalKey<PulsingWalletBadgeState> _walletPulseKey =
      GlobalKey<PulsingWalletBadgeState>();
  final GlobalKey _walletTargetKey = GlobalKey();
  final GlobalKey _watchAdButtonKey = GlobalKey();
  final GlobalKey _dailyButtonKey = GlobalKey();

  Timer? _countdownTimer;
  Timer? _adWatchSafetyTimer;

  bool _isWatchingAd = false;
  bool _isClaimingDaily = false;
  bool _isRegisteringReferral = false;
  int _pendingVisualCoins = 0;

  RewardedAdScheduleState _adScheduleState = RewardedAdScheduleState(
    adsWatchedToday: 0,
    cooldownUntil: null,
    cooldownRemaining: Duration.zero,
    timeUntilNextDate: Duration.zero,
    currentDateKey: CoinEarningScheduleService.dateKeyFor(DateTime.now()),
  );

  DailyCheckInStreakState _dailyCheckInState = const DailyCheckInStreakState(
    completedDaysInCycle: 0,
    nextClaimDay: 1,
    nextClaimRewardCoins: 50,
    claimedToday: false,
    todayClaimedDay: null,
    timeUntilTomorrow: Duration.zero,
  );

  Stream<CoinWallet>? _walletStream;
  Stream<List<TeamModel>>? _userTeamsStream;

  String get _userId {
    final authUid = GamerAuthService().currentUid;
    if (authUid != null && authUid.trim().isNotEmpty) return authUid.trim();
    final supaUid = SupabaseService.client.auth.currentUser?.id;
    if (supaUid != null && supaUid.trim().isNotEmpty) return supaUid.trim();
    return '';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleService.addListener(_onScheduleChanged);

    final uid = _userId;
    if (uid.isNotEmpty) {
      _walletStream = _walletService.walletStream(uid);
      _userTeamsStream = TeamService().getUserTeamsStream(uid);
      _walletService.getOrCreateWallet(uid);
    }

    _refreshSchedules();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        _tickLiveCountdowns();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _refreshSchedules();
    }
  }

  void _onScheduleChanged() {
    if (mounted) {
      _refreshSchedules();
    }
  }

  Future<void> _refreshSchedules() async {
    final uid = _userId;
    final adState = await _scheduleService.getAdState(uid);
    final streakState = await _scheduleService.getDailyCheckInState(uid);
    if (!mounted) return;
    setState(() {
      _adScheduleState = adState;
      _dailyCheckInState = streakState;
    });
  }

  void _tickLiveCountdowns() {
    final nowLocal = DateTime.now();
    final todayKey = CoinEarningScheduleService.dateKeyFor(nowLocal);

    if (_adScheduleState.currentDateKey != todayKey) {
      _refreshSchedules();
      return;
    }

    final nextMidnight =
        DateTime(nowLocal.year, nowLocal.month, nowLocal.day + 1);
    final rawUntilMidnight = nextMidnight.difference(nowLocal);
    final untilMidnight =
        rawUntilMidnight.isNegative ? Duration.zero : rawUntilMidnight;

    bool shouldRebuild = false;
    RewardedAdScheduleState nextAdState = _adScheduleState;
    DailyCheckInStreakState nextDailyState = _dailyCheckInState;

    if (_adScheduleState.cooldownUntil != null) {
      final diff = _adScheduleState.cooldownUntil!.difference(nowLocal);
      if (diff.isNegative || diff.inSeconds <= 0) {
        _refreshSchedules();
        return;
      }
      if (diff.inSeconds != _adScheduleState.cooldownRemaining.inSeconds) {
        nextAdState = RewardedAdScheduleState(
          adsWatchedToday: _adScheduleState.adsWatchedToday,
          maxDailyAds: _adScheduleState.maxDailyAds,
          standardAdsCount: _adScheduleState.standardAdsCount,
          cooldownUntil: _adScheduleState.cooldownUntil,
          cooldownRemaining: diff,
          timeUntilNextDate: untilMidnight,
          currentDateKey: todayKey,
        );
        shouldRebuild = true;
      }
    } else if (_adScheduleState.isDailyLimitReached &&
        untilMidnight.inSeconds !=
            _adScheduleState.timeUntilNextDate.inSeconds) {
      nextAdState = RewardedAdScheduleState(
        adsWatchedToday: _adScheduleState.adsWatchedToday,
        maxDailyAds: _adScheduleState.maxDailyAds,
        standardAdsCount: _adScheduleState.standardAdsCount,
        cooldownUntil: null,
        cooldownRemaining: Duration.zero,
        timeUntilNextDate: untilMidnight,
        currentDateKey: todayKey,
      );
      shouldRebuild = true;
    }

    if (_dailyCheckInState.claimedToday &&
        untilMidnight.inSeconds !=
            _dailyCheckInState.timeUntilTomorrow.inSeconds) {
      nextDailyState = DailyCheckInStreakState(
        completedDaysInCycle: _dailyCheckInState.completedDaysInCycle,
        nextClaimDay: _dailyCheckInState.nextClaimDay,
        nextClaimRewardCoins: _dailyCheckInState.nextClaimRewardCoins,
        claimedToday: _dailyCheckInState.claimedToday,
        todayClaimedDay: _dailyCheckInState.todayClaimedDay,
        timeUntilTomorrow: untilMidnight,
      );
      shouldRebuild = true;
    }

    if (shouldRebuild && mounted) {
      setState(() {
        _adScheduleState = nextAdState;
        _dailyCheckInState = nextDailyState;
      });
    }
  }

  void _triggerCoinFlight({
    required GlobalKey sourceKey,
    required int rewardAmount,
  }) {
    if (!mounted) return;
    FlyingCoinOverlay.launch(
      context: context,
      sourceKey: sourceKey,
      targetKey: _walletTargetKey,
      rewardAmount: rewardAmount,
      coinCount: rewardAmount >= 80 ? 12 : 10,
      onFirstCoinArrived: () {
        if (!mounted) return;
        setState(() {
          _pendingVisualCoins = 0;
        });
        _walletPulseKey.currentState?.pulse();
      },
      onAllCoinsArrived: () {
        if (!mounted) return;
        if (_pendingVisualCoins != 0) {
          setState(() => _pendingVisualCoins = 0);
        }
      },
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scheduleService.removeListener(_onScheduleChanged);
    _countdownTimer?.cancel();
    _adWatchSafetyTimer?.cancel();
    _referralInputController.dispose();
    super.dispose();
  }

  Future<void> _watchAd() async {
    final uid = _userId;
    if (_isWatchingAd || uid.isEmpty) return;

    final latestAdState = await _scheduleService.getAdState(uid);
    if (!latestAdState.canWatchNow) {
      if (mounted) {
        setState(() => _adScheduleState = latestAdState);
      }
      return;
    }

    setState(() => _isWatchingAd = true);
    _adWatchSafetyTimer?.cancel();
    _adWatchSafetyTimer = Timer(const Duration(seconds: 75), () {
      if (mounted && _isWatchingAd) {
        setState(() => _isWatchingAd = false);
      }
    });

    try {
      await AdFreeService().showRewardedAdForAction(
        context: context,
        actionTitle: 'Watch Ad (+25 G-Coins)',
        requireRewardEarned: true,
        onAdNotCompleted: () {
          _adWatchSafetyTimer?.cancel();
          if (mounted) {
            setState(() {
              _isWatchingAd = false;
              _pendingVisualCoins = 0;
            });
          }
        },
        onRewardEarned: () async {
          _adWatchSafetyTimer?.cancel();
          if (mounted) {
            setState(() {
              _pendingVisualCoins =
                  CoinEarningScheduleService.coinsPerRewardedAd;
            });
          }

          await _walletService.rewardAdCoins(uid);
          final updatedAdState =
              await _scheduleService.recordCompletedRewardedAd(uid);

          if (!mounted) return;
          setState(() {
            _isWatchingAd = false;
            _adScheduleState = updatedAdState;
          });

          _triggerCoinFlight(
            sourceKey: _watchAdButtonKey,
            rewardAmount: CoinEarningScheduleService.coinsPerRewardedAd,
          );

          final String extraNotice = updatedAdState.isDailyLimitReached
              ? " Today's 12-ad limit reached — unlocks ${CoinEarningScheduleService.nextUnlockDateLabel()}."
              : (updatedAdState.isNextAdExtraTier
                  ? ' Next extra ad ready in 5:00.'
                  : ' Next ad ready in 1:00.');

          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '🎉 +25 G-Coins added! (${updatedAdState.adsWatchedToday}/${updatedAdState.maxDailyAds} today)$extraNotice',
                style: const TextStyle(
                  color: Colors.black,
                  fontWeight: FontWeight.bold,
                ),
              ),
              backgroundColor: GamerTheme.neonGreen,
              behavior: SnackBarBehavior.floating,
            ),
          );
        },
      );
    } catch (e) {
      _adWatchSafetyTimer?.cancel();
      if (mounted) {
        setState(() {
          _isWatchingAd = false;
          _pendingVisualCoins = 0;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('err_ad_failed_load'.tr(args: [e.toString()])),
            backgroundColor: GamerTheme.redAccent,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _claimDailyBonus() async {
    final uid = _userId;
    if (_isClaimingDaily || uid.isEmpty) return;

    final latestStreak = await _scheduleService.getDailyCheckInState(uid);
    if (!latestStreak.canClaimToday) {
      if (mounted) {
        setState(() => _dailyCheckInState = latestStreak);
      }
      return;
    }

    setState(() {
      _isClaimingDaily = true;
      _pendingVisualCoins = latestStreak.nextClaimRewardCoins;
    });

    try {
      final result = await _walletService.claimDailyStreakBonus(uid);
      final updatedStreak = await _scheduleService.getDailyCheckInState(uid);

      if (!mounted) return;
      setState(() {
        _isClaimingDaily = false;
        _dailyCheckInState = updatedStreak;
        if (!result.success) {
          _pendingVisualCoins = 0;
        }
      });

      if (result.success) {
        _triggerCoinFlight(
          sourceKey: _dailyButtonKey,
          rewardAmount: result.coinsAwarded,
        );
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '🎁 Day ${result.dayNumber} check-in claimed! +${result.coinsAwarded} G-Coins added!',
              style: const TextStyle(
                color: Colors.black,
                fontWeight: FontWeight.bold,
              ),
            ),
            backgroundColor: GamerTheme.neonGreen,
            behavior: SnackBarBehavior.floating,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('msg_daily_bonus_already_claimed'.tr()),
            backgroundColor: GamerTheme.accentOrange,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isClaimingDaily = false;
          _pendingVisualCoins = 0;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('err_failed_to_claim_bonus'.tr(args: [e.toString()])),
            backgroundColor: GamerTheme.redAccent,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _applyReferralCode() async {
    final code = _referralInputController.text.trim();
    if (code.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('msg_enter_referral_code'.tr()),
          backgroundColor: GamerTheme.accentOrange,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    setState(() => _isRegisteringReferral = true);
    try {
      final result = await _walletService.claimReferralBonusWithResult(
        userId: _userId,
        explicitCode: code,
        allowClearPendingOnFailure: false,
        requireCompletedProfile: false,
      );
      if (!mounted) return;

      if (result.ok) {
        _referralInputController.clear();
        _walletPulseKey.currentState?.pulse();
      }
      setState(() {});

      debugPrint(
        '[EarnCoinsScreen] Manual referral RPC result -> ${result.formatSummary()}',
      );

      // If RPC is unavailable (e.g. PGRST202 schema cache / missing function),
      // show only a short friendly message instead of a red debug dump.
      if (result.isRpcUnavailable) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text(
                'Referral bonus is temporarily unavailable.',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              backgroundColor: GamerTheme.accentOrange,
              behavior: SnackBarBehavior.floating,
              duration: Duration(seconds: 4),
            ),
          );
        return;
      }

      final Color bannerColor = result.ok
          ? GamerTheme.neonGreen
          : (result.isBlockedDuplicateDevice
              ? GamerTheme.redAccent
              : GamerTheme.accentOrange);

      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              result.friendlyMessage,
              style: TextStyle(
                color: result.ok ? Colors.black : Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
            ),
            backgroundColor: bannerColor,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 4),
          ),
        );

      await _showReferralResultDialog(result);
    } catch (e, st) {
      debugPrint('[EarnCoinsScreen] _applyReferralCode uncaught error: $e\n$st');
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text(
                'Referral bonus is temporarily unavailable.',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              backgroundColor: GamerTheme.accentOrange,
              behavior: SnackBarBehavior.floating,
              duration: Duration(seconds: 4),
            ),
          );
      }
    } finally {
      if (mounted) setState(() => _isRegisteringReferral = false);
    }
  }

  Future<void> _showReferralResultDialog(ReferralClaimResult result) async {
    if (!mounted) return;
    final int liveBalance = WalletRepository.instance.currentGCoins;
    final String balanceLabel = result.balanceAfter != null
        ? NumberFormat('#,###').format(result.balanceAfter)
        : '${NumberFormat('#,###').format(liveBalance)} (wallet)';

    final Color accentColor = result.ok
        ? GamerTheme.neonGreen
        : (result.isBlockedDuplicateDevice || result.errorDetails != null
            ? GamerTheme.redAccent
            : GamerTheme.accentOrange);

    Widget buildRow(String label, String value) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 112,
              child: Text(
                label,
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Expanded(
              child: SelectableText(
                value,
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      );
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.cardElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: accentColor.withOpacity(0.55)),
        ),
        title: Row(
          children: [
            Icon(
              result.ok
                  ? Icons.check_circle_rounded
                  : Icons.info_outline_rounded,
              color: accentColor,
              size: 24,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                result.ok ? 'Referral Bonus Claimed' : 'Referral Claim Result',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                result.friendlyMessage,
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    buildRow('Status', result.status),
                    buildRow('Coins Awarded', '+${result.coinsAwarded} G-Coins'),
                    buildRow('Wallet Balance', balanceLabel),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: accentColor,
              foregroundColor: result.ok ? Colors.black : Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'OK',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        final isDark = ThemeService.isDarkMode;

        return Scaffold(
          backgroundColor: ThemeService.bg,
          appBar: AppBar(
            backgroundColor: ThemeService.appBarBg,
            elevation: 0,
            leading: IconButton(
              icon: Icon(Icons.arrow_back_rounded,
                  color: ThemeService.textPrimary),
              onPressed: () => Navigator.pop(context),
            ),
            title: Text(
              'title_earn_g_coins'.tr(),
              style: TextStyle(
                  color: ThemeService.textPrimary, fontWeight: FontWeight.bold),
            ),
          ),
          body: StreamBuilder<CoinWallet>(
            stream: _walletStream ?? _walletService.walletStream(_userId),
            builder: (context, snapshot) {
              final wallet = snapshot.data ??
                  _walletService.currentWallet ??
                  CoinWallet(
                    userId: _userId,
                    coins: GamerAuthService().currentGamer?.coins ?? 0,
                  );

              return SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ValueListenableBuilder<int>(
                      valueListenable: WalletRepository.instance.gCoinsBalance,
                      builder: (context, repoBalance, _) {
                        final int rawCoins =
                            repoBalance > 0 ? repoBalance : wallet.gCoins;
                        final int displayCoins =
                            (rawCoins - _pendingVisualCoins)
                                .clamp(0, 999999999);
                        return _buildBalanceBanner(displayCoins, isDark);
                      },
                    ),
                    const SizedBox(height: 14),
                    StreamBuilder<List<TeamModel>>(
                      stream: _userTeamsStream ??
                          TeamService().getUserTeamsStream(_userId),
                      builder: (context, teamSnap) {
                        final cachedTeams =
                            TeamService().getCachedUserTeams(_userId);
                        if (teamSnap.connectionState ==
                                ConnectionState.waiting &&
                            !teamSnap.hasData &&
                            cachedTeams == null) {
                          return const SizedBox.shrink();
                        }
                        final teams = teamSnap.data ?? cachedTeams ?? [];
                        final isSolo = teams.isEmpty;
                        final activeTeam = isSolo ? null : teams.first;
                        return Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: isSolo
                                ? GamerTheme.accentOrange.withOpacity(0.1)
                                : GamerTheme.neonGreen.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isSolo
                                  ? GamerTheme.accentOrange.withOpacity(0.45)
                                  : GamerTheme.neonGreen.withOpacity(0.35),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    isSolo
                                        ? Icons.info_outline_rounded
                                        : Icons.groups_rounded,
                                    color: isSolo
                                        ? GamerTheme.accentOrange
                                        : GamerTheme.neonGreen,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      isSolo
                                          ? 'Solo User Notice • Personal Coins Saved'
                                          : 'Active 4-Member Team: ${activeTeam!.name} (${TeamService.displayGameLabel(activeTeam.game)})',
                                      style: TextStyle(
                                        color: ThemeService.textPrimary,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                isSolo
                                    ? 'All coins you earn here go directly into your Personal Wallet and remain safely stored across weekly resets. Join or create an active 4-member Free Fire or PUBG Mobile team to contribute coins and compete for the weekly 1,500 PKR equivalent #1 Team Prize.'
                                    : 'Every coin you earn from ads or daily check-in goes into your Personal Wallet first. Open your G-Coins Wallet to choose how many personal coins to contribute to ${activeTeam!.name} (${TeamService.displayGameLabel(activeTeam.game)}) for the weekly #1 Team competition.',
                                style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontSize: 11.5,
                                  height: 1.35,
                                ),
                              ),
                              if (isSolo) ...[
                                const SizedBox(height: 10),
                                SizedBox(
                                  height: 32,
                                  child: OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: GamerTheme.accentOrange,
                                      side: const BorderSide(
                                          color: GamerTheme.accentOrange),
                                      shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(8)),
                                    ),
                                    onPressed: () {
                                      Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                            builder: (_) =>
                                                const TeamsScreen()),
                                      );
                                    },
                                    icon: const Icon(Icons.group_add_rounded,
                                        size: 15),
                                    label: const Text(
                                      'Join or Create a Team',
                                      style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'ways_to_earn_title'.tr(),
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),

                    // 1. 7-DAY DAILY CHECK-IN STREAK (50..110 G-COINS)
                    DailyCheckInStreakCard(
                      state: _dailyCheckInState,
                      isClaiming: _isClaimingDaily,
                      buttonKey: _dailyButtonKey,
                      onClaim: _claimDailyBonus,
                    ),
                    const SizedBox(height: 14),

                    // 2. WATCH REWARDED VIDEO ADS (+25 G-COINS, 12/DAY, 1m & 5m COOLDOWNS)
                    RewardedAdCooldownCard(
                      state: _adScheduleState,
                      isWatchingAd: _isWatchingAd,
                      buttonKey: _watchAdButtonKey,
                      onWatchAd: _watchAd,
                    ),
                    const SizedBox(height: 20),

                    // 3. REFERRAL SECTION (+100 COINS)
                    Text(
                      'refer_and_earn_title'.tr(),
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),
                    _buildReferralCard(),
                    const SizedBox(height: 100),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildBalanceBanner(int coins, bool isDark) {
    return PulsingWalletBadge(
      key: _walletPulseKey,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        key: _walletTargetKey,
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: isDark ? null : ThemeService.card,
          gradient: isDark
              ? const LinearGradient(
                  colors: [Color(0xFF141D2E), Color(0xFF0F1523)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                )
              : null,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: isDark
                ? GamerTheme.neonGreen.withOpacity(0.35)
                : const Color(0xFFFFD700).withOpacity(0.45),
          ),
          boxShadow: [
            BoxShadow(
              color: isDark
                  ? GamerTheme.neonGreen.withOpacity(0.08)
                  : Colors.black.withOpacity(0.04),
              blurRadius: 16,
              spreadRadius: 1,
            ),
          ],
        ),
        child: Row(
          children: [
            const Text('🪙', style: TextStyle(fontSize: 34)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'your_wallet_balance_caps'.tr(),
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1.2,
                    ),
                  ),
                  const SizedBox(height: 2),
                  TweenAnimationBuilder<int>(
                    tween: IntTween(begin: coins, end: coins),
                    duration: const Duration(milliseconds: 420),
                    curve: Curves.easeOutCubic,
                    builder: (context, animatedCoins, _) {
                      return Text(
                        'coins_formatted_gcoins'.tr(
                          args: [NumberFormat('#,###').format(animatedCoins)],
                        ),
                        style: const TextStyle(
                          color: Color(0xFFFFD700),
                          fontSize: 26,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.5,
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReferralCard() {
    final myCode = _walletService.getReferralCode(_userId);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ThemeService.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: GamerTheme.accentBlue.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.group_add_rounded,
                  color: GamerTheme.accentBlue,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'invite_earn_together_title'.tr(),
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'invite_earn_together_sub'.tr(),
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // User's own referral code
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: ThemeService.cardSecondary,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: GamerTheme.neonGreen.withOpacity(0.4)),
            ),
            child: Row(
              children: [
                Text(
                  'your_code_caps'.tr(),
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1,
                  ),
                ),
                const Spacer(),
                SelectableText(
                  myCode,
                  style: const TextStyle(
                    color: GamerTheme.neonGreen,
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 2,
                  ),
                ),
                const SizedBox(width: 10),
                InkWell(
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: myCode));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('msg_referral_code_copied'.tr()),
                        backgroundColor: GamerTheme.neonGreen,
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  },
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.copy_rounded,
                        color: GamerTheme.neonGreen, size: 18),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // Share button
          SizedBox(
            width: double.infinity,
            height: 38,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: GamerTheme.neonGreen,
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
              icon: const Icon(Icons.share_rounded, size: 16),
              label: Text(
                'btn_share_invite_code'.tr(),
                style:
                    const TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
              ),
              onPressed: () {
                AppShareService.shareInviteCode(inviteCode: myCode);
              },
            ),
          ),
          const SizedBox(height: 16),
          Divider(color: ThemeService.border, height: 1),
          const SizedBox(height: 14),

          // Friend's referral entry field
          Text(
            'have_friend_referral_title'.tr(),
            style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          Text(
            'have_friend_referral_sub'.tr(),
            style: TextStyle(color: ThemeService.textSecondary, fontSize: 11),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _referralInputController,
                  textCapitalization: TextCapitalization.characters,
                  style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.bold),
                  decoration: InputDecoration(
                    hintText: 'hint_enter_referral_code'.tr(),
                    hintStyle: TextStyle(
                        color: ThemeService.textSecondary, fontSize: 12),
                    filled: true,
                    fillColor: ThemeService.cardSecondary,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: ThemeService.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: ThemeService.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide:
                          const BorderSide(color: GamerTheme.accentBlue),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: GamerTheme.accentBlue,
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: _isRegisteringReferral ? null : _applyReferralCode,
                child: _isRegisteringReferral
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : Text(
                        'btn_apply'.tr(),
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 12),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
