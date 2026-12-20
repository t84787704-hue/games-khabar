// ═══════════════════════════════════════════════════════════════════════════════
// CLEAN COIN STORE SCREEN — Localized with easy_localization & Adaptive Theme
// - 7-Day Daily Check-in Streak (Day 1: 50 -> Day 7: 110, missing a day resets)
// - Rewarded Video Ads (+25 G-Coins, 12 ads/calendar date, 1m/5m blurred cooldowns)
// - Curved Flying Coin Animation + Crisp Coin-Collect Sound + Pulsing Wallet Badge
// - Live synced Personal G-Coins Balance, Referral & Reward History
// ═══════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:easy_localization/easy_localization.dart';
import '../constants/gamer_theme.dart';
import '../models/coin_wallet_model.dart';
import '../models/coin_transaction_model.dart';
import '../models/team_model.dart';
import '../services/ad_free_service.dart';
import '../services/app_share_service.dart';
import '../services/coin_earning_schedule_service.dart';
import '../services/coin_reward_service.dart';
import '../services/coin_wallet_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/supabase_service.dart';
import '../services/team_service.dart';
import '../services/theme_service.dart';
import '../services/wallet_repository.dart';
import '../widgets/coin_earning_cards.dart';
import '../widgets/flying_coin_overlay.dart';
import 'coin_wallet_screen.dart';
import 'teams_screen.dart';

class CoinStoreScreen extends StatefulWidget {
  const CoinStoreScreen({super.key});

  @override
  State<CoinStoreScreen> createState() => _CoinStoreScreenState();
}

class _CoinStoreScreenState extends State<CoinStoreScreen>
    with WidgetsBindingObserver {
  final CoinWalletService _walletService = CoinWalletService();
  final CoinEarningScheduleService _scheduleService =
      CoinEarningScheduleService();
  final GamerAuthService _authService = GamerAuthService();
  final TeamService _teamService = TeamService();

  final GlobalKey<PulsingWalletBadgeState> _walletPulseKey =
      GlobalKey<PulsingWalletBadgeState>();
  final GlobalKey _walletTargetKey = GlobalKey();
  final GlobalKey _dailyButtonKey = GlobalKey();
  final GlobalKey _watchAdButtonKey = GlobalKey();

  Timer? _countdownTimer;
  Timer? _adWatchSafetyTimer;

  bool _isClaimingDaily = false;
  bool _isWatchingAd = false;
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

  String _resolvedUserId = '';
  CoinWallet? _wallet;
  List<TeamModel> _userTeams = [];
  bool _isLoadingTeams = true;
  List<CoinTransaction> _transactions = [];
  bool _isLoadingTransactions = true;

  StreamSubscription<CoinWallet>? _walletSub;
  StreamSubscription<List<TeamModel>>? _teamsSub;
  StreamSubscription<List<CoinTransaction>>? _txSub;

  String get _userId {
    final authUid = _authService.currentUid;
    if (authUid != null && authUid.trim().isNotEmpty) return authUid.trim();
    final supaUid = SupabaseService.client.auth.currentUser?.id;
    if (supaUid != null && supaUid.trim().isNotEmpty) return supaUid.trim();
    final gamerUid = _authService.currentGamer?.uid;
    if (gamerUid != null && gamerUid.trim().isNotEmpty) return gamerUid.trim();
    return _resolvedUserId;
  }

  String _trSafe(String key, String fallback, {List<String>? args}) {
    try {
      final translated = args != null ? key.tr(args: args) : key.tr();
      if (translated.isEmpty || translated == key) {
        if (args != null && args.isNotEmpty) {
          var res = fallback;
          for (final a in args) {
            res = res.replaceFirst('{}', a);
          }
          return res;
        }
        return fallback;
      }
      return translated;
    } catch (_) {
      if (args != null && args.isNotEmpty) {
        var res = fallback;
        for (final a in args) {
          res = res.replaceFirst('{}', a);
        }
        return res;
      }
      return fallback;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _wallet = _walletService.currentWallet;

    final initialUid = _userId;
    if (initialUid.isNotEmpty) {
      final cachedTeams = _teamService.getCachedUserTeams(initialUid);
      if (cachedTeams != null) {
        _userTeams = cachedTeams;
        _isLoadingTeams = false;
      }
    }

    _walletService.addListener(_onExternalBalanceChanged);
    _scheduleService.addListener(_onScheduleChanged);
    _authService.currentGamerNotifier.addListener(_onExternalBalanceChanged);
    CoinRewardService().coinsNotifier.addListener(_onExternalBalanceChanged);
    WalletRepository.instance.gCoinsBalance
        .addListener(_onExternalBalanceChanged);
    WalletRepository.instance.walletNotifier
        .addListener(_onExternalBalanceChanged);

    _initStoreData();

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

  void _onExternalBalanceChanged() {
    if (!mounted) return;
    final currentW = _walletService.currentWallet;
    setState(() {
      if (currentW != null) {
        _wallet = currentW;
      }
    });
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

    // Calendar date rolled over -> automatically reset 12-ad limit and daily check-in!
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

  Future<void> _initStoreData() async {
    if (_userId.isEmpty) {
      try {
        final savedUid = await SupabaseService.getCurrentUserId();
        if (savedUid != null && savedUid.trim().isNotEmpty) {
          _resolvedUserId = savedUid.trim();
        }
      } catch (_) {}
    }

    final uid = _userId;
    await _refreshSchedules();

    if (uid.isEmpty) {
      if (mounted) {
        setState(() {
          _isLoadingTeams = false;
          _isLoadingTransactions = false;
        });
      }
      return;
    }

    final cachedTeams = _teamService.getCachedUserTeams(uid);
    if (cachedTeams != null && mounted) {
      setState(() {
        _userTeams = cachedTeams;
        _isLoadingTeams = false;
      });
    }

    _subscribeStreams(uid);

    try {
      final w = await _walletService.getOrCreateWallet(uid);
      if (mounted) {
        setState(() {
          _wallet = w;
        });
      }
    } catch (_) {}

    try {
      final teams = await _teamService.getUserTeams(uid);
      if (mounted) {
        setState(() {
          _userTeams = teams;
          _isLoadingTeams = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingTeams = false);
      }
    }
  }

  void _subscribeStreams(String uid) {
    _walletSub?.cancel();
    _teamsSub?.cancel();
    _txSub?.cancel();

    try {
      _walletSub = _walletService.walletStream(uid).listen((w) {
        if (!mounted) return;
        setState(() {
          _wallet = w;
        });
      }, onError: (_) {});
    } catch (_) {}

    try {
      _teamsSub = _teamService.getUserTeamsStream(uid).listen((teams) {
        if (!mounted) return;
        setState(() {
          _userTeams = teams;
          _isLoadingTeams = false;
        });
      }, onError: (_) {
        if (mounted && _isLoadingTeams) {
          setState(() => _isLoadingTeams = false);
        }
      });
    } catch (_) {
      if (mounted && _isLoadingTeams) {
        setState(() => _isLoadingTeams = false);
      }
    }

    try {
      _txSub = _walletService.transactionsStream(uid).listen((txs) {
        if (!mounted) return;
        setState(() {
          _transactions = txs;
          _isLoadingTransactions = false;
        });
      }, onError: (_) {
        if (mounted && _isLoadingTransactions) {
          setState(() => _isLoadingTransactions = false);
        }
      });
    } catch (_) {
      if (mounted && _isLoadingTransactions) {
        setState(() => _isLoadingTransactions = false);
      }
    }
  }

  int get _effectiveCoinBalance {
    final repoCoins = WalletRepository.instance.currentGCoins;
    final walletCoins = _wallet?.gCoins ?? 0;
    final cwCoins = _walletService.currentWallet?.gCoins ?? 0;
    final gamerCoins = _authService.currentGamer?.coins ?? 0;
    final rewardCoins = CoinRewardService().coinsNotifier.value;

    int raw;
    if (repoCoins > 0) {
      raw = repoCoins;
    } else if (walletCoins > 0) {
      raw = walletCoins;
    } else if (cwCoins > 0) {
      raw = cwCoins;
    } else if (gamerCoins > 0) {
      raw = gamerCoins;
    } else if (rewardCoins > 0) {
      raw = rewardCoins;
    } else {
      raw = _wallet?.gCoins ?? _walletService.currentWallet?.gCoins ?? 0;
    }
    return (raw - _pendingVisualCoins).clamp(0, 999999999);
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
    _countdownTimer?.cancel();
    _adWatchSafetyTimer?.cancel();
    _walletSub?.cancel();
    _teamsSub?.cancel();
    _txSub?.cancel();
    _walletService.removeListener(_onExternalBalanceChanged);
    _scheduleService.removeListener(_onScheduleChanged);
    _authService.currentGamerNotifier.removeListener(_onExternalBalanceChanged);
    CoinRewardService().coinsNotifier.removeListener(_onExternalBalanceChanged);
    WalletRepository.instance.gCoinsBalance
        .removeListener(_onExternalBalanceChanged);
    WalletRepository.instance.walletNotifier
        .removeListener(_onExternalBalanceChanged);
    super.dispose();
  }

  Future<void> _handleClaimDaily(String uid) async {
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
        _wallet = _walletService.currentWallet ?? _wallet;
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
            backgroundColor: GamerTheme.neonGreen,
            behavior: SnackBarBehavior.floating,
            content: Row(
              children: [
                const Text('🎁', style: TextStyle(fontSize: 18)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Day ${result.dayNumber} Check-in claimed! +${result.coinsAwarded} G-Coins added to your wallet!',
                    style: const TextStyle(
                      color: Colors.black,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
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
            backgroundColor: GamerTheme.redAccent,
            behavior: SnackBarBehavior.floating,
            content: Text('Failed to claim daily check-in: $e'),
          ),
        );
      }
    }
  }

  Future<void> _handleWatchAd(String uid) async {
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
            _wallet = _walletService.currentWallet ?? _wallet;
          });

          _triggerCoinFlight(
            sourceKey: _watchAdButtonKey,
            rewardAmount: CoinEarningScheduleService.coinsPerRewardedAd,
          );

          final String extraNotice = updatedAdState.isDailyLimitReached
              ? " Daily limit (12/12) complete — unlocks ${CoinEarningScheduleService.nextUnlockDateLabel()}!"
              : (updatedAdState.isNextAdExtraTier
                  ? ' Next extra ad unlocks in 5:00.'
                  : ' Next ad unlocks in 1:00.');

          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: GamerTheme.neonGreen,
              behavior: SnackBarBehavior.floating,
              content: Row(
                children: [
                  const Text('⚡', style: TextStyle(fontSize: 18)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '+25 G-Coins added! (${updatedAdState.adsWatchedToday}/${updatedAdState.maxDailyAds} today)$extraNotice',
                      style: const TextStyle(
                        color: Colors.black,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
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
            backgroundColor: GamerTheme.redAccent,
            behavior: SnackBarBehavior.floating,
            content: Text('Ad could not be loaded: $e'),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final uid = _userId;
    final currentBalance = _effectiveCoinBalance;

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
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
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.storefront_rounded,
                    color: GamerTheme.neonGreen, size: 22),
                const SizedBox(width: 8),
                Text(
                  _trSafe('title_coin_store', 'Coin Store'),
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 18,
                    letterSpacing: 1,
                  ),
                ),
              ],
            ),
            actions: [
              IconButton(
                icon: const Icon(
                  Icons.account_balance_wallet_rounded,
                  color: GamerTheme.neonGreen,
                ),
                tooltip: 'Coin Wallet',
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const CoinWalletScreen()),
                  );
                },
              ),
            ],
          ),
          body: Column(
            children: [
              _buildStoreHeader(currentBalance, uid),
              Expanded(
                child: RefreshIndicator(
                  color: GamerTheme.neonGreen,
                  backgroundColor: ThemeService.card,
                  onRefresh: _initStoreData,
                  child: _buildStoreContent(uid),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStoreHeader(int coinBalance, String uid) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: ThemeService.card,
        border: Border(bottom: BorderSide(color: ThemeService.border)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: PulsingWalletBadge(
              key: _walletPulseKey,
              borderRadius: BorderRadius.circular(14),
              child: Container(
                key: _walletTargetKey,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: const Color(0xFFFFD700).withOpacity(0.35),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: Colors.amber.withOpacity(0.22),
                        shape: BoxShape.circle,
                      ),
                      child: const Text('🪙', style: TextStyle(fontSize: 19)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _trSafe('balance_caps', 'BALANCE'),
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.8,
                            ),
                          ),
                          TweenAnimationBuilder<int>(
                            tween: IntTween(begin: coinBalance, end: coinBalance),
                            duration: const Duration(milliseconds: 420),
                            curve: Curves.easeOutCubic,
                            builder: (context, animatedValue, _) {
                              final formattedCoins =
                                  NumberFormat('#,###').format(animatedValue);
                              return Text(
                                _trSafe(
                                  'coins_formatted_gcoins',
                                  '$formattedCoins G-Coins',
                                  args: [formattedCoins],
                                ),
                                style: const TextStyle(
                                  color: Color(0xFFFFD700),
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStoreContent(String uid) {
    final inviteCode = _walletService.getReferralCode(uid);

    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildTeamStatusCard(),

          // 1. 7-Day Daily Check-in Streak (Day 1: 50 -> Day 7: 110)
          DailyCheckInStreakCard(
            state: _dailyCheckInState,
            isClaiming: _isClaimingDaily,
            buttonKey: _dailyButtonKey,
            onClaim: () => _handleClaimDaily(uid),
          ),
          const SizedBox(height: 14),

          // 2. Rewarded Video Ads (+25 G-Coins, 12 ads/day, 1m & 5m blurred cooldowns)
          RewardedAdCooldownCard(
            state: _adScheduleState,
            isWatchingAd: _isWatchingAd,
            buttonKey: _watchAdButtonKey,
            onWatchAd: () => _handleWatchAd(uid),
          ),
          const SizedBox(height: 14),

          // 3. Squad Referral Bonus
          _buildEarnActionCard(
            icon: Icons.people_alt_rounded,
            iconColor: GamerTheme.accentBlue,
            badge: '+200 G-Coins',
            badgeColor: GamerTheme.accentBlue,
            title:
                _trSafe('squad_referral_bonus_title', 'Squad Referral Bonus'),
            subtitle:
                '${_trSafe('squad_referral_bonus_sub', 'Invite your friends using your code and earn bonus G-Coins.')} ($inviteCode)',
            buttonText:
                '${_trSafe('btn_share_code', 'Share Invite Code')} ($inviteCode)',
            buttonColor: GamerTheme.accentBlue,
            textColor: Colors.white,
            onTap: () {
              AppShareService.shareInviteCode(inviteCode: inviteCode);
            },
          ),
          const SizedBox(height: 24),
          Text(
            _trSafe('store_reward_history_title', 'Reward History'),
            style: const TextStyle(
              color: GamerTheme.accentBlue,
              fontSize: 13,
              fontWeight: FontWeight.w900,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 12),
          _buildTransactionsSection(),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildTeamStatusCard() {
    if (_isLoadingTeams) {
      return Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: ThemeService.border),
        ),
        child: Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: GamerTheme.neonGreen,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Checking Active Team Membership...',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontWeight: FontWeight.w700,
                  fontSize: 12.5,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final isSolo = _userTeams.isEmpty;
    final activeTeam = isSolo ? null : _userTeams.first;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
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
                isSolo ? Icons.info_outline_rounded : Icons.groups_rounded,
                color: isSolo ? GamerTheme.accentOrange : GamerTheme.neonGreen,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isSolo
                      ? 'Solo User Notice • Team Required for Redemptions'
                      : 'Active 4-Member Team: ${activeTeam!.name} (${activeTeam.game})',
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
                ? 'Coins you earn from ads or daily check-in go directly into your Personal Wallet and remain safely stored across weekly resets. Join or create an active 4-member Free Fire or PUBG team to contribute coins and compete for the weekly 1,500 PKR equivalent #1 Team Prize.'
                : 'Coins you earn here go into your Personal Wallet first. Open your G-Coins Wallet to choose how many personal coins to contribute to ${activeTeam!.name} (${activeTeam.game} • ${activeTeam.memberCount}/${TeamModel.maxMembers} members) for the weekly 1,500 PKR equivalent #1 Team Prize.',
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
                  side: const BorderSide(color: GamerTheme.accentOrange),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const TeamsScreen()),
                  ).then((_) => _initStoreData());
                },
                icon: const Icon(Icons.group_add_rounded, size: 15),
                label: const Text(
                  'Join or Create a Team',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTransactionsSection() {
    if (_isLoadingTransactions && _transactions.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: ThemeService.border),
        ),
        child: const Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: GamerTheme.neonGreen,
            ),
          ),
        ),
      );
    }

    if (_transactions.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: ThemeService.border),
        ),
        child: Center(
          child: Text(
            _trSafe('no_store_transactions', 'No reward transactions yet.'),
            style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
          ),
        ),
      );
    }

    final displayList = _transactions.take(20).toList();
    return Column(
      children: displayList.map((tx) {
        final isPositive = tx.amount > 0;
        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: ThemeService.border),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: isPositive
                      ? GamerTheme.neonGreen.withOpacity(0.15)
                      : Colors.redAccent.withOpacity(0.15),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  isPositive
                      ? Icons.add_circle_rounded
                      : Icons.shopping_bag_rounded,
                  color: isPositive ? GamerTheme.neonGreen : Colors.redAccent,
                  size: 16,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tx.title,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      DateFormat('dd MMM, hh:mm a').format(tx.timestamp.toLocal()),
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${isPositive ? '+' : ''}${NumberFormat('#,###').format(tx.amount)}',
                style: TextStyle(
                  color: isPositive ? GamerTheme.neonGreen : Colors.redAccent,
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildEarnActionCard({
    required IconData icon,
    required Color iconColor,
    required String badge,
    required Color badgeColor,
    required String title,
    required String subtitle,
    required String buttonText,
    required Color buttonColor,
    required Color textColor,
    required VoidCallback? onTap,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: ThemeService.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: iconColor.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(icon, color: iconColor, size: 20),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: badgeColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: badgeColor.withOpacity(0.4)),
                ),
                child: Text(
                  badge,
                  style: TextStyle(
                    color: badgeColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 10,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            subtitle,
            style: TextStyle(color: ThemeService.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 42,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: buttonColor,
                foregroundColor: textColor,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: onTap,
              child: Text(
                buttonText,
                style:
                    const TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
