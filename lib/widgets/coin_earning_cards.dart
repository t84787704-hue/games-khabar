// ===============================================================================
// COIN EARNING UI CARDS
// - DailyCheckInStreakCard: 7-day cycle (50..110), resets on missed day
// - RewardedAdCooldownCard: 12 ads/calendar date, 1m (1-10) & 5m (11-12) blurred cooldowns
// File: lib/widgets/coin_earning_cards.dart
// ===============================================================================

import 'dart:ui';
import 'package:flutter/material.dart';
import '../constants/gamer_theme.dart';
import '../services/coin_earning_schedule_service.dart';
import '../services/theme_service.dart';

/// Displays the 7-day Daily Check-in Streak (Day 1: 50 ... Day 7: 110 coins).
class DailyCheckInStreakCard extends StatelessWidget {
  final DailyCheckInStreakState state;
  final bool isClaiming;
  final GlobalKey buttonKey;
  final VoidCallback? onClaim;

  const DailyCheckInStreakCard({
    super.key,
    required this.state,
    required this.isClaiming,
    required this.buttonKey,
    required this.onClaim,
  });

  @override
  Widget build(BuildContext context) {
    final bool canClaim = state.canClaimToday && !isClaiming;
    final int activeDay =
        state.claimedToday ? (state.todayClaimedDay ?? 1) : state.nextClaimDay;
    final int todayReward = state.claimedToday
        ? CoinEarningScheduleService.rewardForDay(activeDay)
        : state.nextClaimRewardCoins;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: canClaim
              ? const Color(0xFFFFB800).withOpacity(0.55)
              : ThemeService.border,
          width: canClaim ? 1.4 : 1.0,
        ),
        boxShadow: canClaim
            ? [
                BoxShadow(
                  color: const Color(0xFFFFB800).withOpacity(0.10),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      const Color(0xFFFFD700).withOpacity(0.24),
                      const Color(0xFFFF8C00).withOpacity(0.18),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: const Color(0xFFFFB800).withOpacity(0.4),
                  ),
                ),
                child: const Icon(
                  Icons.local_fire_department_rounded,
                  color: Color(0xFFFFB800),
                  size: 22,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '7-Day Check-in Streak',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 14.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      state.claimedToday
                          ? 'Day $activeDay claimed (+$todayReward G-Coins)'
                          : 'Day ${state.nextClaimDay} ready • +${state.nextClaimRewardCoins} G-Coins',
                      style: TextStyle(
                        color: state.claimedToday
                            ? GamerTheme.neonGreen
                            : const Color(0xFFFFB800),
                        fontWeight: FontWeight.w700,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFB800).withOpacity(0.16),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0xFFFFB800).withOpacity(0.45),
                  ),
                ),
                child: Text(
                  'Day ${state.completedDaysInCycle}/7',
                  style: const TextStyle(
                    color: Color(0xFFFFB800),
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 7-day cycle strip (Day 1: 50 -> Day 7: 110)
          Row(
            children: List<Widget>.generate(7, (index) {
              final int dayNum = index + 1;
              final int coins = CoinEarningScheduleService.dailyStreakRewards[index];
              final bool isCompleted = dayNum <= state.completedDaysInCycle;
              final bool isTodayClaimable =
                  !state.claimedToday && dayNum == state.nextClaimDay;
              final bool isTodayClaimed =
                  state.claimedToday && dayNum == state.todayClaimedDay;

              Color bgColor;
              Color borderColor;
              Color dayLabelColor;
              Color coinTextColor;

              if (isTodayClaimable) {
                bgColor = const Color(0xFFFFB800).withOpacity(0.20);
                borderColor = const Color(0xFFFFB800);
                dayLabelColor = const Color(0xFFFFB800);
                coinTextColor = ThemeService.textPrimary;
              } else if (isCompleted || isTodayClaimed) {
                bgColor = GamerTheme.neonGreen.withOpacity(0.14);
                borderColor = GamerTheme.neonGreen.withOpacity(0.65);
                dayLabelColor = GamerTheme.neonGreen;
                coinTextColor = GamerTheme.neonGreen;
              } else {
                bgColor = ThemeService.cardSecondary;
                borderColor = ThemeService.border;
                dayLabelColor = ThemeService.textSecondary;
                coinTextColor = ThemeService.textPrimary;
              }

              return Expanded(
                child: Container(
                  margin: EdgeInsets.only(right: index < 6 ? 5 : 0),
                  padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: borderColor,
                      width: isTodayClaimable ? 1.5 : 1.0,
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'D$dayNum',
                        style: TextStyle(
                          color: dayLabelColor,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      if (isCompleted || isTodayClaimed)
                        const Icon(
                          Icons.check_circle_rounded,
                          color: GamerTheme.neonGreen,
                          size: 15,
                        )
                      else
                        Icon(
                          dayNum == 7
                              ? Icons.workspace_premium_rounded
                              : Icons.monetization_on_rounded,
                          color: isTodayClaimable
                              ? const Color(0xFFFFB800)
                              : const Color(0xFFFFB800).withOpacity(0.65),
                          size: 15,
                        ),
                      const SizedBox(height: 3),
                      Text(
                        '$coins',
                        style: TextStyle(
                          color: coinTextColor,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 13.5,
                color: ThemeService.textSecondary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Claim daily (+10/day up to 110). Missing a day resets streak to Day 1 (50 coins).',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11,
                    height: 1.25,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Action button (or blurred locked timer once claimed today)
          KeyedSubtree(
            key: buttonKey,
            child: state.claimedToday
                ? _BlurredCooldownButton(
                    baseColor: const Color(0xFF2E7D32),
                    baseLabel: 'Day $activeDay Claimed (+$todayReward)',
                    lockIcon: Icons.check_circle_rounded,
                    lockIconColor: GamerTheme.neonGreen,
                    overlayTitle:
                        'Claimed Today • Next in ${CoinEarningScheduleService.formatHhMmSs(state.timeUntilTomorrow)}',
                    overlaySubtitle:
                        'Tomorrow (${CoinEarningScheduleService.nextUnlockDateLabel()}): Day ${state.nextClaimDay} (+${state.nextClaimRewardCoins} G-Coins)',
                  )
                : SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFFB800),
                        foregroundColor: Colors.black,
                        elevation: 2,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: canClaim ? onClaim : null,
                      icon: isClaiming
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.black,
                              ),
                            )
                          : const Icon(Icons.card_giftcard_rounded, size: 18),
                      label: Text(
                        isClaiming
                            ? 'Claiming Reward...'
                            : 'Claim Day ${state.nextClaimDay} (+${state.nextClaimRewardCoins} G-Coins)',
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Displays the Rewarded Video Ad card with 12-ad calendar-date limit,
/// 1-minute cooldowns for Ads 1–10, 5-minute cooldowns for Extra Ads 11–12,
/// and blurred/disabled countdown lock states.
class RewardedAdCooldownCard extends StatelessWidget {
  final RewardedAdScheduleState state;
  final bool isWatchingAd;
  final GlobalKey buttonKey;
  final VoidCallback? onWatchAd;

  const RewardedAdCooldownCard({
    super.key,
    required this.state,
    required this.isWatchingAd,
    required this.buttonKey,
    required this.onWatchAd,
  });

  @override
  Widget build(BuildContext context) {
    final bool isLimitReached = state.isDailyLimitReached;
    final bool isCoolingDown = state.isCoolingDown;
    final bool isExtraTier = state.isNextAdExtraTier;
    final double progress =
        (state.adsWatchedToday / state.maxDailyAds).clamp(0.0, 1.0);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: state.canWatchNow
              ? GamerTheme.accentOrange.withOpacity(0.5)
              : ThemeService.border,
          width: state.canWatchNow ? 1.3 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: GamerTheme.accentOrange.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: GamerTheme.accentOrange.withOpacity(0.35),
                  ),
                ),
                child: const Icon(
                  Icons.play_circle_filled_rounded,
                  color: GamerTheme.accentOrange,
                  size: 22,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Watch Sponsored Video Ads',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 14.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Earn +${CoinEarningScheduleService.coinsPerRewardedAd} G-Coins per completed video',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: GamerTheme.accentOrange.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: GamerTheme.accentOrange.withOpacity(0.45),
                  ),
                ),
                child: const Text(
                  '+25 G-Coins',
                  style: TextStyle(
                    color: GamerTheme.accentOrange,
                    fontWeight: FontWeight.w900,
                    fontSize: 10.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Daily counter & tier status row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Ads Today: ${state.adsWatchedToday} / ${state.maxDailyAds}',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: isLimitReached
                      ? Colors.redAccent.withOpacity(0.14)
                      : (isExtraTier
                          ? Colors.deepPurpleAccent.withOpacity(0.16)
                          : GamerTheme.neonGreen.withOpacity(0.14)),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  isLimitReached
                      ? 'Daily Limit Reached'
                      : (isExtraTier
                          ? 'Extra Ad (${state.nextAdNumber}/12) • 5m cooldown'
                          : 'Ads 1–10 • 1m cooldown'),
                  style: TextStyle(
                    color: isLimitReached
                        ? Colors.redAccent
                        : (isExtraTier
                            ? Colors.deepPurpleAccent
                            : GamerTheme.neonGreen),
                    fontWeight: FontWeight.w800,
                    fontSize: 10.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 7,
              backgroundColor: ThemeService.cardSecondary,
              valueColor: AlwaysStoppedAnimation<Color>(
                isLimitReached
                    ? Colors.redAccent
                    : (isExtraTier
                        ? Colors.deepPurpleAccent
                        : GamerTheme.accentOrange),
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            isLimitReached
                ? "Today's 12-ad limit is reached. Resets automatically on ${CoinEarningScheduleService.nextUnlockDateLabel()}."
                : 'Ads 1–10 have a 1-minute cooldown. Extra Ads 11–12 have a 5-minute cooldown each.',
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 11,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 12),

          // Action button / blurred cooldown or daily-limit lock
          KeyedSubtree(
            key: buttonKey,
            child: isLimitReached
                ? _BlurredCooldownButton(
                    baseColor: GamerTheme.accentOrange,
                    baseLabel: 'Watch Ad (+25 G-Coins)',
                    lockIcon: Icons.lock_clock_rounded,
                    lockIconColor: Colors.amberAccent,
                    overlayTitle: "Today's 12-ad limit reached",
                    overlaySubtitle:
                        'Unlocks ${CoinEarningScheduleService.nextUnlockDateLabel()} • ${CoinEarningScheduleService.formatHhMmSs(state.timeUntilNextDate)}',
                  )
                : isCoolingDown
                    ? _BlurredCooldownButton(
                        baseColor: isExtraTier
                            ? Colors.deepPurpleAccent
                            : GamerTheme.accentOrange,
                        baseLabel: 'Watch Ad #${state.nextAdNumber} (+25)',
                        lockIcon: Icons.hourglass_bottom_rounded,
                        lockIconColor: Colors.amberAccent,
                        overlayTitle: isExtraTier
                            ? 'Extra Ad #${state.nextAdNumber} Cooldown • ${CoinEarningScheduleService.formatMmSs(state.cooldownRemaining)}'
                            : 'Next Ad Ready in ${CoinEarningScheduleService.formatMmSs(state.cooldownRemaining)}',
                        overlaySubtitle: isExtraTier
                            ? '5-minute cooldown between extra ads 11 & 12'
                            : '1-minute cooldown between ads 1–10',
                      )
                    : SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: isExtraTier
                                ? Colors.deepPurpleAccent
                                : GamerTheme.accentOrange,
                            foregroundColor: Colors.white,
                            elevation: 2,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: isWatchingAd ? null : onWatchAd,
                          icon: isWatchingAd
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.play_arrow_rounded, size: 20),
                          label: Text(
                            isWatchingAd
                                ? 'Loading Rewarded Ad...'
                                : (isExtraTier
                                    ? 'Watch Extra Ad #${state.nextAdNumber} (+25 G-Coins)'
                                    : 'Watch Ad #${state.nextAdNumber} (+25 G-Coins)'),
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}

/// Blurred & disabled button overlay used during cooldowns and calendar-date locks.
class _BlurredCooldownButton extends StatelessWidget {
  final Color baseColor;
  final String baseLabel;
  final IconData lockIcon;
  final Color lockIconColor;
  final String overlayTitle;
  final String overlaySubtitle;

  const _BlurredCooldownButton({
    required this.baseColor,
    required this.baseLabel,
    required this.lockIcon,
    required this.lockIconColor,
    required this.overlayTitle,
    required this.overlaySubtitle,
  });

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    return AbsorbPointer(
      absorbing: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: double.infinity,
          height: 54,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Underlying blurred button surface
              ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 3.2, sigmaY: 3.2),
                child: Container(
                  decoration: BoxDecoration(
                    color: baseColor.withOpacity(isDark ? 0.32 : 0.28),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    baseLabel,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
              // Frosted glass scrim with live countdown text
              BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 2.0, sigmaY: 2.0),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: (isDark ? Colors.black : const Color(0xFF101828))
                        .withOpacity(isDark ? 0.56 : 0.72),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: lockIconColor.withOpacity(0.45),
                      width: 1.1,
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(lockIcon, color: lockIconColor, size: 18),
                      const SizedBox(width: 9),
                      Flexible(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              overlayTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                                fontSize: 12,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              overlaySubtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white.withOpacity(0.82),
                                fontWeight: FontWeight.w600,
                                fontSize: 10.2,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
