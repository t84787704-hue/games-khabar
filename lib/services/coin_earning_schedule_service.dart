// ===============================================================================
// COIN EARNING SCHEDULE SERVICE
// - Rewarded Video Ad 12-ad/calendar-date limit & 1-min / 5-min cooldowns
// - 7-Day Daily Check-in Streak (Day 1: 50 -> Day 7: 110, missing a day resets)
// - Persisted per user in SharedPreferences across restarts & backgrounding
// File: lib/services/coin_earning_schedule_service.dart
// ===============================================================================

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

class RewardedAdScheduleState {
  final int adsWatchedToday;
  final int maxDailyAds;
  final int standardAdsCount;
  final DateTime? cooldownUntil;
  final Duration cooldownRemaining;
  final Duration timeUntilNextDate;
  final String currentDateKey;

  const RewardedAdScheduleState({
    required this.adsWatchedToday,
    this.maxDailyAds = CoinEarningScheduleService.maxDailyAds,
    this.standardAdsCount = CoinEarningScheduleService.standardAdsCount,
    required this.cooldownUntil,
    required this.cooldownRemaining,
    required this.timeUntilNextDate,
    required this.currentDateKey,
  });

  bool get isDailyLimitReached => adsWatchedToday >= maxDailyAds;
  bool get isCoolingDown => !isDailyLimitReached && cooldownRemaining.inSeconds > 0;
  bool get canWatchNow => !isDailyLimitReached && !isCoolingDown;
  int get remainingAdsToday => (maxDailyAds - adsWatchedToday).clamp(0, maxDailyAds);
  int get nextAdNumber => (adsWatchedToday + 1).clamp(1, maxDailyAds);
  bool get isNextAdExtraTier => !isDailyLimitReached && adsWatchedToday >= standardAdsCount;
}

class DailyCheckInStreakState {
  /// Number of consecutive days already claimed in the active 7-day cycle (0..7).
  final int completedDaysInCycle;

  /// The day number (1..7) that will be rewarded on the next available claim.
  final int nextClaimDay;

  /// Exact coin amount for [nextClaimDay] (Day 1 = 50 ... Day 7 = 110).
  final int nextClaimRewardCoins;

  /// Whether the user has already claimed today's calendar-date check-in.
  final bool claimedToday;

  /// Day number (1..7) claimed today (null if not claimed today).
  final int? todayClaimedDay;

  /// Remaining time until tomorrow's local midnight (00:00).
  final Duration timeUntilTomorrow;

  const DailyCheckInStreakState({
    required this.completedDaysInCycle,
    required this.nextClaimDay,
    required this.nextClaimRewardCoins,
    required this.claimedToday,
    required this.todayClaimedDay,
    required this.timeUntilTomorrow,
  });

  bool get canClaimToday => !claimedToday;
}

class DailyCheckInClaimResult {
  final bool success;
  final int dayNumber;
  final int coinsAwarded;

  const DailyCheckInClaimResult({
    required this.success,
    required this.dayNumber,
    required this.coinsAwarded,
  });
}

class CoinEarningScheduleService extends ChangeNotifier {
  static final CoinEarningScheduleService _instance =
      CoinEarningScheduleService._internal();
  factory CoinEarningScheduleService() => _instance;
  CoinEarningScheduleService._internal();

  static const int coinsPerRewardedAd = 25;
  static const int standardAdsCount = 10;
  static const int extraAdsCount = 2;
  static const int maxDailyAds = standardAdsCount + extraAdsCount; // 12
  static const Duration standardCooldown = Duration(minutes: 1);
  static const Duration extraAdCooldown = Duration(minutes: 5);

  /// 7-day check-in streak rewards: Day 1 = 50 ... Day 7 = 110 (+10/day)
  static const List<int> dailyStreakRewards = <int>[
    50,
    60,
    70,
    80,
    90,
    100,
    110,
  ];

  static int rewardForDay(int dayNumber) {
    final idx = (dayNumber.clamp(1, dailyStreakRewards.length)) - 1;
    return dailyStreakRewards[idx];
  }

  static String _adDateKey(String uid) => 'rewarded_ad_calendar_date_v2_$uid';
  static String _adCountKey(String uid) => 'rewarded_ad_count_v2_$uid';
  static String _adCooldownUntilKey(String uid) =>
      'rewarded_ad_cooldown_until_ms_v2_$uid';

  static String _streakLastDateKey(String uid) =>
      'daily_checkin_last_date_v2_$uid';
  static String _streakDayKey(String uid) => 'daily_checkin_streak_day_v2_$uid';

  static String dateKeyFor(DateTime localDt) {
    final d = localDt.toLocal();
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  static DateTime? _parseDateKey(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parts = raw.trim().split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  static Duration _timeUntilNextMidnight(DateTime nowLocal) {
    final nextMidnight =
        DateTime(nowLocal.year, nowLocal.month, nowLocal.day + 1);
    final diff = nextMidnight.difference(nowLocal);
    return diff.isNegative ? Duration.zero : diff;
  }

  static String nextUnlockDateLabel([DateTime? now]) {
    final local = (now ?? DateTime.now()).toLocal();
    final tomorrow = DateTime(local.year, local.month, local.day + 1);
    return DateFormat('EEE, dd MMM').format(tomorrow);
  }

  static String formatMmSs(Duration d) {
    final totalSecs = d.inSeconds < 0 ? 0 : d.inSeconds;
    final mins = (totalSecs ~/ 60).toString().padLeft(2, '0');
    final secs = (totalSecs % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  static String formatHhMmSs(Duration d) {
    final totalSecs = d.inSeconds < 0 ? 0 : d.inSeconds;
    final hrs = (totalSecs ~/ 3600).toString().padLeft(2, '0');
    final mins = ((totalSecs % 3600) ~/ 60).toString().padLeft(2, '0');
    final secs = (totalSecs % 60).toString().padLeft(2, '0');
    return '$hrs:$mins:$secs';
  }

  // ───────────────────────────────────────────────────────────────────────────
  // REWARDED VIDEO AD COOLDOWN & CALENDAR-DATE LIMIT (12/DAY)
  // ───────────────────────────────────────────────────────────────────────────

  Future<RewardedAdScheduleState> getAdState(String userId) async {
    final uid = userId.trim();
    final nowLocal = DateTime.now();
    final todayKey = dateKeyFor(nowLocal);
    final timeUntilMidnight = _timeUntilNextMidnight(nowLocal);

    if (uid.isEmpty) {
      return RewardedAdScheduleState(
        adsWatchedToday: 0,
        cooldownUntil: null,
        cooldownRemaining: Duration.zero,
        timeUntilNextDate: timeUntilMidnight,
        currentDateKey: todayKey,
      );
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final savedDate = (prefs.getString(_adDateKey(uid)) ?? '').trim();

      // Automatic calendar-date reset (NOT a rolling 24h timer)
      if (savedDate != todayKey) {
        if (savedDate.isNotEmpty) {
          await prefs.setString(_adDateKey(uid), todayKey);
          await prefs.setInt(_adCountKey(uid), 0);
          await prefs.remove(_adCooldownUntilKey(uid));
        }
        return RewardedAdScheduleState(
          adsWatchedToday: 0,
          cooldownUntil: null,
          cooldownRemaining: Duration.zero,
          timeUntilNextDate: timeUntilMidnight,
          currentDateKey: todayKey,
        );
      }

      final int count = (prefs.getInt(_adCountKey(uid)) ?? 0).clamp(0, maxDailyAds);
      final int? cooldownMs = prefs.getInt(_adCooldownUntilKey(uid));
      DateTime? cooldownUntil;
      Duration cooldownRemaining = Duration.zero;

      if (count < maxDailyAds && cooldownMs != null && cooldownMs > 0) {
        final until = DateTime.fromMillisecondsSinceEpoch(cooldownMs);
        final diff = until.difference(nowLocal);
        if (!diff.isNegative && diff.inSeconds > 0) {
          cooldownUntil = until;
          cooldownRemaining = diff;
        } else {
          await prefs.remove(_adCooldownUntilKey(uid));
        }
      }

      return RewardedAdScheduleState(
        adsWatchedToday: count,
        cooldownUntil: cooldownUntil,
        cooldownRemaining: cooldownRemaining,
        timeUntilNextDate: timeUntilMidnight,
        currentDateKey: todayKey,
      );
    } catch (e) {
      debugPrint('[CoinEarningScheduleService] getAdState error: $e');
      return RewardedAdScheduleState(
        adsWatchedToday: 0,
        cooldownUntil: null,
        cooldownRemaining: Duration.zero,
        timeUntilNextDate: timeUntilMidnight,
        currentDateKey: todayKey,
      );
    }
  }

  /// Records a completed rewarded video ad for [userId] and applies the exact cooldown:
  /// - After Ads 1..9 (next ad 2..10): 1-minute cooldown
  /// - After Ads 10 & 11 (next extra ads 11 & 12): 5-minute cooldown each
  /// - After Ad 12: daily limit reached until the next calendar date
  Future<RewardedAdScheduleState> recordCompletedRewardedAd(
    String userId,
  ) async {
    final uid = userId.trim();
    final nowLocal = DateTime.now();
    final todayKey = dateKeyFor(nowLocal);

    if (uid.isEmpty) {
      return getAdState(uid);
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final savedDate = (prefs.getString(_adDateKey(uid)) ?? '').trim();
      final int prevCount =
          savedDate == todayKey ? (prefs.getInt(_adCountKey(uid)) ?? 0) : 0;
      final int nextCount = (prevCount + 1).clamp(0, maxDailyAds);

      await prefs.setString(_adDateKey(uid), todayKey);
      await prefs.setInt(_adCountKey(uid), nextCount);

      if (nextCount >= maxDailyAds) {
        // Daily limit reached — unlock on next calendar date
        await prefs.remove(_adCooldownUntilKey(uid));
      } else {
        // Ads 1..10 use 1-minute cooldown between ads;
        // Extra ads 11 and 12 use 5-minute cooldown each.
        final Duration cooldownDuration = nextCount >= standardAdsCount
            ? extraAdCooldown
            : standardCooldown;
        final until = nowLocal.add(cooldownDuration);
        await prefs.setInt(
          _adCooldownUntilKey(uid),
          until.millisecondsSinceEpoch,
        );
      }
    } catch (e) {
      debugPrint(
        '[CoinEarningScheduleService] recordCompletedRewardedAd error: $e',
      );
    }

    final updated = await getAdState(uid);
    notifyListeners();
    return updated;
  }

  // ───────────────────────────────────────────────────────────────────────────
  // 7-DAY DAILY CHECK-IN STREAK (50, 60, 70, 80, 90, 100, 110)
  // ───────────────────────────────────────────────────────────────────────────

  Future<DailyCheckInStreakState> getDailyCheckInState(String userId) async {
    final uid = userId.trim();
    final nowLocal = DateTime.now();
    final today = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
    final timeUntilTomorrow = _timeUntilNextMidnight(nowLocal);

    if (uid.isEmpty) {
      return DailyCheckInStreakState(
        completedDaysInCycle: 0,
        nextClaimDay: 1,
        nextClaimRewardCoins: rewardForDay(1),
        claimedToday: false,
        todayClaimedDay: null,
        timeUntilTomorrow: timeUntilTomorrow,
      );
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      String? lastDateStr = prefs.getString(_streakLastDateKey(uid));
      int savedDay = prefs.getInt(_streakDayKey(uid)) ?? 0;

      // Migrate gracefully from legacy `last_daily_bonus_claim_$uid` timestamp if present
      if ((lastDateStr == null || lastDateStr.isEmpty) && savedDay == 0) {
        final legacyIso = prefs.getString('last_daily_bonus_claim_$uid');
        if (legacyIso != null && legacyIso.trim().isNotEmpty) {
          final legacyDt = DateTime.tryParse(legacyIso.trim())?.toLocal();
          if (legacyDt != null) {
            lastDateStr = dateKeyFor(legacyDt);
            savedDay = 1;
          }
        }
      }

      final DateTime? lastClaimDate = _parseDateKey(lastDateStr);
      if (lastClaimDate == null || savedDay <= 0) {
        return DailyCheckInStreakState(
          completedDaysInCycle: 0,
          nextClaimDay: 1,
          nextClaimRewardCoins: rewardForDay(1),
          claimedToday: false,
          todayClaimedDay: null,
          timeUntilTomorrow: timeUntilTomorrow,
        );
      }

      final int dayDiff = today.difference(lastClaimDate).inDays;

      if (dayDiff == 0) {
        // Already claimed today
        final int clampedTodayDay = savedDay.clamp(1, dailyStreakRewards.length);
        final int tomorrowDay =
            clampedTodayDay >= dailyStreakRewards.length ? 1 : clampedTodayDay + 1;
        return DailyCheckInStreakState(
          completedDaysInCycle: clampedTodayDay,
          nextClaimDay: tomorrowDay,
          nextClaimRewardCoins: rewardForDay(tomorrowDay),
          claimedToday: true,
          todayClaimedDay: clampedTodayDay,
          timeUntilTomorrow: timeUntilTomorrow,
        );
      }

      if (dayDiff == 1) {
        // Claimed yesterday — streak continues!
        final int prevDay = savedDay.clamp(1, dailyStreakRewards.length);
        final bool startingFreshCycle = prevDay >= dailyStreakRewards.length;
        final int nextDay = startingFreshCycle ? 1 : prevDay + 1;
        return DailyCheckInStreakState(
          completedDaysInCycle: startingFreshCycle ? 0 : prevDay,
          nextClaimDay: nextDay,
          nextClaimRewardCoins: rewardForDay(nextDay),
          claimedToday: false,
          todayClaimedDay: null,
          timeUntilTomorrow: timeUntilTomorrow,
        );
      }

      // Missed 1+ calendar days (or clock moved backwards) -> reset streak back to Day 1 (50 coins)
      return DailyCheckInStreakState(
        completedDaysInCycle: 0,
        nextClaimDay: 1,
        nextClaimRewardCoins: rewardForDay(1),
        claimedToday: false,
        todayClaimedDay: null,
        timeUntilTomorrow: timeUntilTomorrow,
      );
    } catch (e) {
      debugPrint('[CoinEarningScheduleService] getDailyCheckInState error: $e');
      return DailyCheckInStreakState(
        completedDaysInCycle: 0,
        nextClaimDay: 1,
        nextClaimRewardCoins: rewardForDay(1),
        claimedToday: false,
        todayClaimedDay: null,
        timeUntilTomorrow: timeUntilTomorrow,
      );
    }
  }

  /// Marks today's check-in as claimed for [userId] and persists the new streak day.
  Future<DailyCheckInClaimResult> recordDailyCheckInClaim(String userId) async {
    final uid = userId.trim();
    if (uid.isEmpty) {
      return const DailyCheckInClaimResult(
        success: false,
        dayNumber: 1,
        coinsAwarded: 0,
      );
    }

    final currentState = await getDailyCheckInState(uid);
    if (currentState.claimedToday) {
      return DailyCheckInClaimResult(
        success: false,
        dayNumber: currentState.todayClaimedDay ?? currentState.nextClaimDay,
        coinsAwarded: 0,
      );
    }

    final int claimedDay = currentState.nextClaimDay;
    final int rewardCoins = rewardForDay(claimedDay);
    final nowLocal = DateTime.now();
    final todayKey = dateKeyFor(nowLocal);

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_streakLastDateKey(uid), todayKey);
      await prefs.setInt(_streakDayKey(uid), claimedDay);
      await prefs.setString(
        'last_daily_bonus_claim_$uid',
        nowLocal.toUtc().toIso8601String(),
      );
    } catch (e) {
      debugPrint(
        '[CoinEarningScheduleService] recordDailyCheckInClaim error: $e',
      );
    }

    notifyListeners();
    return DailyCheckInClaimResult(
      success: true,
      dayNumber: claimedDay,
      coinsAwarded: rewardCoins,
    );
  }
}
