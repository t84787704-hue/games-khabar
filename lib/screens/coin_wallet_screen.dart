// ===============================================================================
// COIN WALLET & REWARDS SCREEN — Google Play Policy Compliant Setup
// - Weekly (7-Day) Cycle Focused on Free Fire & PUBG Mobile
// - 1,500 PKR Equivalent #1 Team Prize Divided Equally Among Up to 4 Members
// - Personal Wallet First + Manual Team Contribution (All/Max, Custom, or 0)
// - Winner-Only (#1 Team) Redemption, Personal Coin Safety & Weekly Reset to 0
// - Strict Privacy & Data Minimization (Public Gaming Handles Only)
// File: lib/screens/coin_wallet_screen.dart
// ===============================================================================

import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../constants/gamer_theme.dart';
import '../models/coin_transaction_model.dart';
import '../models/coin_wallet_model.dart';
import '../models/team_model.dart';
import '../services/ad_free_service.dart';
import '../services/coin_earning_schedule_service.dart';
import '../services/coin_wallet_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/milestone_rewards_service.dart';
import '../services/supabase_service.dart';
import '../services/team_service.dart';
import '../services/tournament_payout_service.dart';
import '../services/weekly_claim_tracker_service.dart';
import '../widgets/milestone_mission_rewards_section.dart';
import '../widgets/reward_currency_icon.dart';
import '../widgets/tournament_payout_banner.dart';
import '../services/theme_service.dart';
import '../widgets/admob_banner_bar.dart';
import '../widgets/coin_earning_cards.dart';
import '../widgets/coin_history_sheet.dart';
import '../widgets/flying_coin_overlay.dart';
import '../widgets/native_ad_widget.dart';
import '../widgets/topup_balance_coming_soon_section.dart';
import '../utils/local_time_utils.dart';
import 'coin_store_screen.dart';
import 'earn_coins_screen.dart';
import 'leaderboard_screen.dart';
import 'team_profile_screen.dart';
import 'teams_screen.dart';

class CoinWalletScreen extends StatefulWidget {
  final int initialPage;
  final String? userId;
  final String? initialGameTab;
  final String? initialTournamentGameTab;
  final bool openPassbookOnStart;

  const CoinWalletScreen({
    super.key,
    this.initialPage = 0,
    this.userId,
    this.initialGameTab,
    this.initialTournamentGameTab,
    this.openPassbookOnStart = false,
  });

  static final Set<String> _inFlightClaimDialogLocks = <String>{};
  static final Set<String> _inFlightClaimSubmissionLocks = <String>{};

  static String normalizeGameKeyForClaim(String gameName) {
    if (TeamService.normalizeGame(gameName) == 'pubg') {
      return 'pubg_mobile';
    }
    return 'free_fire';
  }

  static String getConsistentRewardLabelForShare(String gameName, int shareAmountPkr) {
    return TeamService.getConsistentRewardLabelForShare(gameName, shareAmountPkr);
  }

  /// Resolves the logged-in user's locked Game UID & default IGN directly from their Gamer Profile
  static Future<Map<String, String>> resolveLockedProfileGameIdentity({
    required String userId,
    required String gameName,
  }) async {
    final cleanUid = userId.trim();
    String lockedUid = '';
    String defaultIgn = '';

    final currentGamer = GamerAuthService().currentGamer;
    if (currentGamer != null) {
      if (currentGamer.gameId.trim().isNotEmpty &&
          currentGamer.gameId.trim().toLowerCase() != 'null' &&
          currentGamer.gameId.trim().toLowerCase() != 'id not set') {
        lockedUid = currentGamer.gameId.trim();
      }
      if (currentGamer.username.trim().isNotEmpty) {
        defaultIgn = currentGamer.username.trim();
      } else if (currentGamer.displayName.trim().isNotEmpty) {
        defaultIgn = currentGamer.displayName.trim();
      }
    }

    if ((lockedUid.isEmpty || defaultIgn.isEmpty) && cleanUid.isNotEmpty) {
      try {
        final userRow = await SupabaseService.client
            .from('users')
            .select()
            .or('id.eq.$cleanUid,uid.eq.$cleanUid')
            .maybeSingle();
        if (userRow != null) {
          for (final key in ['game_id', 'gamer_id', 'bgmiUid', 'gameId', 'inGameId']) {
            final v = (userRow[key] ?? '').toString().trim();
            if (lockedUid.isEmpty &&
                v.isNotEmpty &&
                v.toLowerCase() != 'null' &&
                v.toLowerCase() != 'id not set') {
              lockedUid = v;
              break;
            }
          }
          if (defaultIgn.isEmpty) {
            final un = (userRow['username'] ?? userRow['display_name'] ?? '').toString().trim();
            if (un.isNotEmpty && un.toLowerCase() != 'null') {
              defaultIgn = un;
            }
          }
        }
      } catch (_) {}
    }

    if ((lockedUid.isEmpty || defaultIgn.isEmpty) && cleanUid.isNotEmpty) {
      try {
        final profRow = await SupabaseService.client
            .from('profiles')
            .select()
            .eq('id', cleanUid)
            .maybeSingle();
        if (profRow != null) {
          for (final key in ['game_id', 'gamer_id', 'gameId']) {
            final v = (profRow[key] ?? '').toString().trim();
            if (lockedUid.isEmpty &&
                v.isNotEmpty &&
                v.toLowerCase() != 'null' &&
                v.toLowerCase() != 'id not set') {
              lockedUid = v;
              break;
            }
          }
          if (defaultIgn.isEmpty) {
            final un = (profRow['username'] ?? profRow['display_name'] ?? '').toString().trim();
            if (un.isNotEmpty && un.toLowerCase() != 'null') {
              defaultIgn = un;
            }
          }
        }
      } catch (_) {}
    }

    if ((lockedUid.isEmpty || defaultIgn.isEmpty) && cleanUid.isNotEmpty) {
      try {
        final gUser = await GamerAuthService().getUserProfile(cleanUid);
        if (gUser != null) {
          if (lockedUid.isEmpty &&
              gUser.gameId.trim().isNotEmpty &&
              gUser.gameId.trim().toLowerCase() != 'id not set') {
            lockedUid = gUser.gameId.trim();
          }
          if (defaultIgn.isEmpty) {
            if (gUser.username.trim().isNotEmpty) {
              defaultIgn = gUser.username.trim();
            } else if (gUser.displayName.trim().isNotEmpty) {
              defaultIgn = gUser.displayName.trim();
            }
          }
        }
      } catch (_) {}
    }

    final prefs = await SharedPreferences.getInstance();
    final savedUid =
        prefs.getString('saved_game_uid_${gameName.toLowerCase()}_$cleanUid')?.trim() ?? '';
    final savedIgn =
        prefs.getString('saved_game_ign_${gameName.toLowerCase()}_$cleanUid')?.trim() ?? '';

    bool isInvalidGameToken(String s) {
      final u = s.trim().toUpperCase();
      return u.isEmpty ||
          u == 'WIN_PROOF' ||
          u.startsWith('WIN_PROOF') ||
          u == 'UNCLAIMED' ||
          u == 'N/A' ||
          u == 'NULL' ||
          u.startsWith('HTTP://') ||
          u.startsWith('HTTPS://');
    }

    if (isInvalidGameToken(lockedUid)) {
      lockedUid = '';
    }
    if (isInvalidGameToken(defaultIgn)) {
      defaultIgn = '';
    }
    if (lockedUid.isEmpty && !isInvalidGameToken(savedUid)) {
      lockedUid = savedUid;
    }
    if (defaultIgn.isEmpty && !isInvalidGameToken(savedIgn)) {
      defaultIgn = savedIgn;
    }

    // Final profile fallback if user's account never set a separate numeric game_id
    if (lockedUid.isEmpty) {
      if (defaultIgn.isNotEmpty) {
        lockedUid = defaultIgn;
      } else if (cleanUid.isNotEmpty) {
        lockedUid = cleanUid.length > 10 ? cleanUid.substring(0, 10).toUpperCase() : cleanUid;
      } else {
        lockedUid = 'PROFILE-UID';
      }
    }

    return {
      'gameUid': lockedUid,
      'gameIgn': defaultIgn,
    };
  }

  /// Static helper so TeamProfileScreen and Rewards section can open the Locked-UID Winner Team Claim dialog
  /// for both Weekly #1 Team Rewards and Tournament Win Rewards (1,500-scale UC / Diamonds).
  static Future<void> openWinnerTeamMemberClaimDialog({
    required BuildContext context,
    required TeamModel activeTeam,
    required String userId,
    VoidCallback? onClaimSubmitted,
    Map<String, dynamic>? specificUnclaimedClaim,
    bool isTournamentReward = false,
    String? tournamentWeekKey,
    String? requestedGame,
  }) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;

    final List<TeamModel>? cachedUserTeams =
        TeamService().getCachedUserTeams(cleanUid);
    final String resolvedWinNormGame = TeamService.resolveClaimOrTournamentGame(
      specificUnclaimedClaim,
      team: activeTeam,
      userTeams: cachedUserTeams,
      fallback: requestedGame ?? activeTeam.game,
    );
    if (requestedGame != null &&
        requestedGame.trim().isNotEmpty &&
        !TeamService.isSameNormalizedGame(requestedGame, resolvedWinNormGame)) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                '⚠️ Game Mismatch: This win belongs to ${TeamService.displayGameLabel(resolvedWinNormGame)} (${TeamService.currencyForGame(resolvedWinNormGame)}). Please claim on the ${TeamService.displayGameLabel(resolvedWinNormGame)} tab.',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                ),
              ),
              backgroundColor: const Color(0xFFFF4655),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
      return;
    }

    final String gameName = TeamService.displayGameLabel(resolvedWinNormGame);
    final int memberCount = activeTeam.memberCount.clamp(1, TeamModel.maxMembers);
    final int equalPkrShare = TeamService.getEqualPkrShare(memberCount);
    final String currencyLabel = TeamService.getGameCurrencyLabel(gameName);
    final String weekLabel = TeamService.getWeekRangeLabel();
    final String weekKey = TeamService.getWeekCycleKey();
    final String concludedWeekKey = TeamService.getConcludedWeekKey();
    final String concludedWeekLabel = TeamService.getConcludedWeekRangeLabel();
    final String normalizedGameKey = normalizeGameKeyForClaim(gameName);
    final String consistentRewardLabel = getConsistentRewardLabelForShare(gameName, equalPkrShare);
    final String explicitTournKey = (tournamentWeekKey ??
            (specificUnclaimedClaim?['week_key'] ?? '').toString())
        .trim();
    final bool effectiveIsTournament =
        isTournamentReward || explicitTournKey.toLowerCase().startsWith('tourn_');
    final String targetClaimWeekKey = effectiveIsTournament
        ? (explicitTournKey.isNotEmpty
            ? explicitTournKey
            : 'tourn_${activeTeam.id}_w${activeTeam.wins > 0 ? activeTeam.wins : 1}')
        : (concludedWeekKey.isNotEmpty ? concludedWeekKey : weekKey);
    final String targetClaimWeekLabel = effectiveIsTournament
        ? 'Tournament Win Reward (+25 Pts • 1,500 Scale)'
        : (concludedWeekLabel.isNotEmpty ? concludedWeekLabel : weekLabel);

    final String dialogLockKey =
        '${cleanUid.toLowerCase()}|$normalizedGameKey|${effectiveIsTournament ? targetClaimWeekKey : 'weekly'}';
    if (_inFlightClaimDialogLocks.contains(dialogLockKey)) {
      return;
    }
    _inFlightClaimDialogLocks.add(dialogLockKey);

    try {
      // Check public.reward_claims in Supabase for any unclaimed rewards OR existing redeemed/delivered claims
      Map<String, dynamic>? targetUnclaimedClaim = specificUnclaimedClaim;
      Map<String, dynamic>? existingRedeemedClaim;
      final Set<String> redeemedExactWeeks = <String>{};
      try {
        final String cleanUuid = SupabaseService.toUuid(cleanUid);
        if (!effectiveIsTournament) {
          final qualifying = TeamService.evaluateQualifyingWeeklyRewardWin(
            team: activeTeam,
            allClaims: SupabaseService.cachedRewardClaims,
            userId: cleanUid,
          );
          if (qualifying['hasUnclaimed'] != true) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Weekly #1 Team Rewards unlock independently after finishing Rank #1 in a concluded weekly cycle.',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  backgroundColor: Color(0xFFB45309),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            }
            return;
          }
        }
        if (effectiveIsTournament) {
          final Map<String, dynamic> elig =
              await TeamService.verifyTournamentRewardClaimEligibility(
            targetClaimWeekKey,
          );
          if (elig['eligible'] != true) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    (elig['reason'] ??
                            'This tournament is not eligible for Redeem / Claim Reward.')
                        .toString(),
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  backgroundColor: const Color(0xFFB45309),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            }
            return;
          }
          await SupabaseService.fetchTournamentClaimLocks(userId: cleanUid);
        }
        final List<Map<String, dynamic>> candidateRows = [];
        try {
          final rows = await SupabaseService.client
              .from('reward_claims')
              .select()
              .order('created_at', ascending: false)
              .limit(120);
          for (final r in rows) {
            candidateRows.add(Map<String, dynamic>.from(r));
          }
        } catch (_) {}
        for (final cached in SupabaseService.cachedRewardClaims) {
          candidateRows.add(Map<String, dynamic>.from(cached));
        }

        final Map<String, dynamic> preCycleEval =
            TeamService.evaluateTeamRewardCycleReset(
          team: activeTeam,
          allClaims: candidateRows,
          weekKey: weekKey,
        );
        final bool isCycleResetComplete = preCycleEval['isResetComplete'] == true;
        final String activeCycleWeekFromEval =
            (preCycleEval['activeCycleWeekKey'] ?? '').toString().trim();

        // Collect all weeks already redeemed, delivered, or permanently locked by this user in this game
        // (ALWAYS include past delivered weeks and permanent locks so a stale unclaimed row is never picked again!)
        final Set<String> redeemedTournBaseWeeks = <String>{
          ...SupabaseService.getLockedTournamentBaseWeekKeysForUser(
            cleanUid,
            gameName: normalizedGameKey,
          ),
        };
        for (final lockedWk in redeemedTournBaseWeeks) {
          redeemedExactWeeks.add(lockedWk.toLowerCase());
        }
        for (final row in candidateRows) {
          final String rWeek = (row['week_key'] ?? '').toString().trim();
          if (rWeek.toLowerCase().startsWith('tourn_proof_') ||
              (row['player_uid'] ?? '').toString().trim().toUpperCase() ==
                  'WIN_PROOF') {
            continue;
          }
          final String rowUid = (row['user_id'] ?? '').toString().trim();
          final String rowUuid = rowUid.isNotEmpty ? SupabaseService.toUuid(rowUid) : '';
          final bool uidMatch = rowUid == cleanUid ||
              rowUid.toLowerCase() == cleanUid.toLowerCase() ||
              (cleanUuid.isNotEmpty && rowUuid.toLowerCase() == cleanUuid.toLowerCase());
          if (!uidMatch) continue;
          final String rNormGame = TeamService.resolveClaimOrTournamentGame(
            row,
            team: activeTeam,
            userTeams: cachedUserTeams,
            allowTeamGameFallback: false,
          );
          if (rNormGame != resolvedWinNormGame) continue;
          if (TeamService.isRedeemedOrSubmittedClaim(row)) {
            final bool isRowTourn = rWeek.toLowerCase().startsWith('tourn_');
            final String baseWeek = isRowTourn
                ? TeamService.normalizeBaseTournamentWeekKey(rWeek)
                : rWeek.split('_r').first.trim();
            if (rWeek.isNotEmpty) {
              redeemedExactWeeks.add(rWeek.toLowerCase());
            }
            if (baseWeek.isNotEmpty) {
              redeemedExactWeeks.add(baseWeek.toLowerCase());
              if (isRowTourn) {
                redeemedTournBaseWeeks.add(baseWeek.toLowerCase());
              }
            }
          }
        }

        final int effectiveTournWinQuota = activeTeam.wins > 0
            ? activeTeam.wins
            : (activeTeam.points >= 25 ? (activeTeam.points ~/ 25).clamp(1, 99) : 1);
        final bool reachedTournWinQuota = effectiveIsTournament &&
            redeemedTournBaseWeeks.length >= effectiveTournWinQuota;

        final String normalizedTargetBaseWeek = effectiveIsTournament
            ? TeamService.normalizeBaseTournamentWeekKey(targetClaimWeekKey).toLowerCase()
            : targetClaimWeekKey.split('_r').first.trim().toLowerCase();

        final bool isTargetSyntheticTournKey =
            effectiveIsTournament && normalizedTargetBaseWeek.contains('_w');

        // If specificUnclaimedClaim was passed in, verify it matches the requested reward type
        // and that this specific user hasn't already redeemed its base week
        if (targetUnclaimedClaim != null) {
          if (TeamService.isWinProofSubmissionRow(targetUnclaimedClaim) ||
              TeamService.isTournamentRewardClaimRow(targetUnclaimedClaim) !=
                  effectiveIsTournament) {
            targetUnclaimedClaim = null;
          }
        }
        if (targetUnclaimedClaim != null) {
          final String specWeek = (targetUnclaimedClaim['week_key'] ?? '').toString().trim();
          final bool specIsTourn = TeamService.isTournamentRewardClaimRow(targetUnclaimedClaim);
          final String specBase = specIsTourn
              ? TeamService.normalizeBaseTournamentWeekKey(specWeek).toLowerCase()
              : specWeek.split('_r').first.trim().toLowerCase();
          final bool specIsSynthetic = specBase.contains('_w');
          if ((!effectiveIsTournament && !TeamService.isConcludedWeeklyCycleKey(specWeek)) ||
              (specIsSynthetic && reachedTournWinQuota) ||
              (specWeek.isNotEmpty && redeemedExactWeeks.contains(specWeek.toLowerCase())) ||
              (specBase.isNotEmpty && redeemedExactWeeks.contains(specBase))) {
            targetUnclaimedClaim = null;
          }
        }

        // Prioritize any persistent 'unclaimed' reward for this user matching the reward type (weekly vs tournament)
        if (targetUnclaimedClaim == null) {
          for (final row in candidateRows) {
            if (TeamService.isWinProofSubmissionRow(row)) continue;
            final String rWeek = (row['week_key'] ?? '').toString().trim();
            final String rowUid = (row['user_id'] ?? '').toString().trim();
            final String rowUuid = rowUid.isNotEmpty ? SupabaseService.toUuid(rowUid) : '';
            final bool uidMatch = rowUid == cleanUid ||
                rowUid.toLowerCase() == cleanUid.toLowerCase() ||
                (cleanUuid.isNotEmpty && rowUuid.toLowerCase() == cleanUuid.toLowerCase());
            if (!uidMatch) continue;
            final String rNormGame = TeamService.resolveClaimOrTournamentGame(
              row,
              team: activeTeam,
              userTeams: cachedUserTeams,
              fallback: resolvedWinNormGame,
            );
            if (rNormGame != resolvedWinNormGame) continue;
            if (TeamService.isUnclaimedRewardClaim(row)) {
              final bool isRowTourn = TeamService.isTournamentRewardClaimRow(row);
              if (isRowTourn != effectiveIsTournament) continue;
              if (!effectiveIsTournament &&
                  !TeamService.isConcludedWeeklyCycleKey(rWeek)) {
                continue;
              }
              final String baseWeek = isRowTourn
                  ? TeamService.normalizeBaseTournamentWeekKey(rWeek)
                  : rWeek.split('_r').first.trim();
              if (isRowTourn && baseWeek.contains('_w') && reachedTournWinQuota) {
                continue;
              }
              if (effectiveIsTournament &&
                  explicitTournKey.isNotEmpty &&
                  !isTargetSyntheticTournKey &&
                  baseWeek.isNotEmpty &&
                  baseWeek.toLowerCase() != normalizedTargetBaseWeek) {
                continue;
              }
              if (rWeek.isEmpty ||
                  (!redeemedExactWeeks.contains(rWeek.toLowerCase()) &&
                      !redeemedExactWeeks.contains(baseWeek.toLowerCase()))) {
                targetUnclaimedClaim = row;
                break;
              }
            }
          }
        }

        // If no unclaimed reward exists, check if the target cycle (or user's tournament quota) is already redeemed by this user
        if (targetUnclaimedClaim == null) {
          for (final row in candidateRows) {
            if (TeamService.isWinProofSubmissionRow(row)) continue;
            final String rWeek = (row['week_key'] ?? '').toString().trim();
            final String rowUid = (row['user_id'] ?? '').toString().trim();
            final String rowUuid = rowUid.isNotEmpty ? SupabaseService.toUuid(rowUid) : '';
            final bool uidMatch = rowUid == cleanUid ||
                rowUid.toLowerCase() == cleanUid.toLowerCase() ||
                (cleanUuid.isNotEmpty && rowUuid.toLowerCase() == cleanUuid.toLowerCase());
            if (!uidMatch) continue;
            final String rNormGame = TeamService.resolveClaimOrTournamentGame(
              row,
              team: activeTeam,
              userTeams: cachedUserTeams,
              fallback: resolvedWinNormGame,
            );
            if (rNormGame != resolvedWinNormGame) continue;
            if (!TeamService.isRedeemedOrSubmittedClaim(row)) continue;
            final bool isRowTourn = TeamService.isTournamentRewardClaimRow(row);
            if (isRowTourn != effectiveIsTournament) continue;
            final String rBaseWeek = isRowTourn
                ? TeamService.normalizeBaseTournamentWeekKey(rWeek).toLowerCase()
                : rWeek.split('_r').first.trim().toLowerCase();
            final bool matchesTargetWeek = rWeek.toLowerCase() == targetClaimWeekKey.toLowerCase() ||
                rBaseWeek == normalizedTargetBaseWeek ||
                rWeek.startsWith('${targetClaimWeekKey}_r') ||
                (isTargetSyntheticTournKey && reachedTournWinQuota);
            final bool matchesCurrentOrConcluded = effectiveIsTournament
                ? matchesTargetWeek
                : (matchesTargetWeek ||
                    rWeek == weekKey ||
                    rWeek.startsWith('${weekKey}_r') ||
                    (concludedWeekKey.isNotEmpty &&
                        (rWeek == concludedWeekKey ||
                            rWeek.startsWith('${concludedWeekKey}_r'))));
            if (!matchesCurrentOrConcluded) continue;
            final String rStatus = (row['status'] ?? 'pending').toString().trim().toLowerCase();
            if (!effectiveIsTournament &&
                rStatus == 'delivered' &&
                (TeamService.isDeliveredClaimExpired24h(row) ||
                    (isCycleResetComplete && rWeek != activeCycleWeekFromEval))) {
              continue;
            }
            existingRedeemedClaim = row;
            break;
          }
          if (existingRedeemedClaim == null && effectiveIsTournament) {
            final Map<String, dynamic>? permanentLock =
                SupabaseService.getPermanentTournamentClaimLock(
                  userId: cleanUid,
                  weekKey: targetClaimWeekKey,
                  gameName: normalizedGameKey,
                ) ??
                (isTargetSyntheticTournKey && reachedTournWinQuota
                    ? SupabaseService.getPermanentTournamentClaimLock(
                        userId: cleanUid,
                        gameName: normalizedGameKey,
                      )
                    : null);
            if (permanentLock != null) {
              existingRedeemedClaim = {
                'claim_code': permanentLock['claim_code'] ?? '#TRW-LOCKED',
                'user_id': cleanUid,
                'team_id': permanentLock['team_id'] ?? activeTeam.id,
                'team_name':
                    permanentLock['team_name'] ?? '${activeTeam.name} [${activeTeam.tag}]',
                'week_key': permanentLock['week_key'] ?? targetClaimWeekKey,
                'game_name': normalizedGameKey,
                'player_uid': permanentLock['player_uid'] ?? 'N/A',
                'player_ign': permanentLock['player_ign'] ?? '',
                'reward_label':
                    permanentLock['reward_label'] ?? consistentRewardLabel,
                'share_amount_pkr':
                    permanentLock['share_amount_pkr'] ?? equalPkrShare,
                'status': permanentLock['status'] ?? 'delivered',
                'delivered_at': permanentLock['delivered_at'],
              };
            }
          }
        }
      } catch (_) {}

    final bool isDark = ThemeService.isDarkMode;
    final Color goldTextColor = isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E);
    final Color greenTextColor = isDark ? GamerTheme.neonGreen : const Color(0xFF065F46);
    final Color amberTextColor = isDark ? const Color(0xFFFFB800) : const Color(0xFFB45309);
    final Color strongBodyTextColor = isDark ? Colors.white : const Color(0xFF000000);

    if (targetUnclaimedClaim == null && existingRedeemedClaim != null) {
      final existingClaim = existingRedeemedClaim;
      SupabaseService.upsertCachedRewardClaim(existingClaim);
      if (!context.mounted) return;
      final String existingCode = (existingClaim['claim_code'] ?? '#RW').toString();
      final String existingUid = (existingClaim['player_uid'] ?? 'N/A').toString();
      final String existingIgn = (existingClaim['player_ign'] ?? '').toString();
      final String existingTeam =
          (existingClaim['team_name'] ?? '${activeTeam.name} [${activeTeam.tag}]').toString();
      final String existingStatus =
          (existingClaim['status'] ?? 'pending').toString().toLowerCase();
      final bool isDelivered = existingStatus == 'delivered';

      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: ThemeService.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: isDelivered
                  ? (isDark ? GamerTheme.neonGreen : const Color(0xFF059669))
                  : (isDark ? const Color(0xFFFFB800) : const Color(0xFFD97706)),
              width: 1.4,
            ),
          ),
          title: Row(
            children: [
              Icon(
                isDelivered ? Icons.verified_rounded : Icons.check_circle_rounded,
                color: isDelivered ? greenTextColor : amberTextColor,
                size: 24,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isDelivered ? 'Reward Delivered! 🎉' : 'Claim Done ✅',
                  style: TextStyle(
                    color: strongBodyTextColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 15.5,
                  ),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Claim ID: $existingCode',
                style: TextStyle(
                  color: goldTextColor,
                  fontWeight: FontWeight.w900,
                  fontSize: 13.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Game UID: $existingUid${existingIgn.isNotEmpty ? ' ($existingIgn)' : ''}',
                style: TextStyle(
                  color: greenTextColor,
                  fontWeight: FontWeight.w900,
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                'Team: $existingTeam',
                style: TextStyle(
                  color: strongBodyTextColor,
                  fontWeight: FontWeight.w800,
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 5),
              Row(
                children: [
                  RewardCurrencyIcon.fromGameOrText(gameName, size: 15),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Your Share: $consistentRewardLabel',
                      style: TextStyle(
                        color: goldTextColor,
                        fontWeight: FontWeight.w900,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: isDelivered
                      ? (isDark ? GamerTheme.neonGreen.withOpacity(0.15) : const Color(0xFFD1FAE5))
                      : (isDark ? const Color(0xFFFFB800).withOpacity(0.15) : const Color(0xFFFEF3C7)),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isDelivered
                        ? (isDark ? GamerTheme.neonGreen.withOpacity(0.5) : const Color(0xFF059669))
                        : (isDark ? const Color(0xFFFFB800).withOpacity(0.5) : const Color(0xFFD97706)),
                  ),
                ),
                child: Text(
                  isDelivered
                      ? '✅ Status: Claim Done (Delivered — آپ کا ریوارڈ بھیج دیا گیا ہے)'
                      : '✅ Status: Claim Done — Your reward will be delivered within 4 hours (under 4 hrs)',
                  style: TextStyle(
                    color: isDelivered ? greenTextColor : amberTextColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 11.8,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: GamerTheme.neonGreen,
                foregroundColor: Colors.black,
              ),
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK', style: TextStyle(color: Colors.black, fontWeight: FontWeight.w900)),
            ),
          ],
        ),
      );
      return;
    }

    // Evaluate eligibility: unlocked whenever user has an unclaimed reward, won a concluded week,
    // or another member of this team (e.g. leader) already has an active claim for this team's cycle.
    final Map<String, dynamic> teamStats =
        TeamService().getCachedTeamWeeklyStats(activeTeam.id) ??
            await TeamService().getTeamWeeklyCoinStats(activeTeam);
    final Map<String, dynamic> teamCycleEval =
        TeamService.evaluateTeamRewardCycleReset(
      team: activeTeam,
      allClaims: SupabaseService.cachedRewardClaims,
      weekKey: weekKey,
    );
    final String activeTeamCycleWeekKey =
        (teamCycleEval['activeCycleWeekKey'] ?? '').toString().trim();
    final String concludedCycleKey = TeamService.getConcludedWeekKey();
    final bool isWeeklyWindowOpen = TeamService.isWeeklyClaimWindowOpen();
    final bool isStrictTeamMember =
        TeamService.isUserStrictMemberOfTeam(activeTeam, cleanUid);
    final bool hasActiveTeamRewardCycle = isWeeklyWindowOpen &&
        isStrictTeamMember &&
        teamCycleEval['hasActiveTeamRewardCycle'] == true &&
        activeTeamCycleWeekKey == concludedCycleKey &&
        TeamService.isConcludedWeeklyCycleKey(activeTeamCycleWeekKey);
    final String targetUnclaimedBaseWeek = targetUnclaimedClaim != null
        ? (targetUnclaimedClaim['week_key'] ?? '').toString().trim().split('_r').first.trim()
        : '';
    final bool hasConcludedTargetWeekly = isWeeklyWindowOpen &&
        isStrictTeamMember &&
        targetUnclaimedClaim != null &&
        !TeamService.isTournamentRewardClaimRow(targetUnclaimedClaim) &&
        targetUnclaimedBaseWeek == concludedCycleKey &&
        TeamService.isConcludedWeeklyCycleKey(targetUnclaimedBaseWeek);
    final bool isClaimEligible = effectiveIsTournament
        ? (targetUnclaimedClaim != null ||
            (explicitTournKey.toLowerCase().startsWith('tourn_') &&
                !explicitTournKey.toLowerCase().contains('_w')))
        : (isWeeklyWindowOpen &&
            isStrictTeamMember &&
            (hasConcludedTargetWeekly ||
                (teamStats['isClaimEligible'] == true) ||
                hasActiveTeamRewardCycle));
    final int liveRank =
        (teamStats['weeklyRank'] as num?)?.toInt() ?? activeTeam.weeklyRank;
    final int liveCoins =
        (teamStats['weeklyCoins'] as num?)?.toInt() ?? activeTeam.weeklyCoins;
    final bool isLiveTopRank = liveRank == 1 && liveCoins > 0;

    if (!isClaimEligible) {
      if (!context.mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: ThemeService.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: isDark ? const Color(0xFFFFB800) : const Color(0xFFD97706),
              width: 1.4,
            ),
          ),
          title: Row(
            children: [
              Icon(Icons.lock_clock_rounded, color: goldTextColor, size: 24),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  effectiveIsTournament
                      ? 'Weekly Reward Tournament Win Required'
                      : 'Weekly Claim Unlocks at Week End (Monday)',
                  style: TextStyle(
                    color: strongBodyTextColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 15,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            effectiveIsTournament
                ? 'Win a Weekly Reward $gameName Tournament (1,500 PKR pool • 8,000 G-Coins/squad) to unlock the $currencyLabel reward claim for ${activeTeam.name} [${activeTeam.tag}]. Regular / Daily tournaments award leaderboard points/G-Coins only.'
                : (isLiveTopRank
                    ? 'Note: ${activeTeam.name} [${activeTeam.tag}] is currently Rank #1 in the active $gameName weekly cycle ($weekLabel) with ${NumberFormat('#,###').format(liveCoins)} G-Coins!\n\n'
                        'Weekly reward claims remain locked during the active weekly cycle and unlock at the end of the week if your team finishes at Rank #1 in $gameName. Once earned, your reward stays available until you redeem it.'
                    : 'Note: Weekly reward claims (${NumberFormat('#,###').format(TeamService.weeklyGameRewardPkr)} PKR in $currencyLabel, divided equally among active members) unlock at the end of the weekly cycle for the Rank #1 team in $gameName.\n\n'
                        'Contribute G-Coins from your Personal Wallet to help ${activeTeam.name} [${activeTeam.tag}] finish at Rank #1 by the end of the week ($weekLabel)!'),
            style: TextStyle(
              color: strongBodyTextColor,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              height: 1.45,
            ),
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: GamerTheme.neonGreen,
                foregroundColor: Colors.black,
              ),
              onPressed: () => Navigator.pop(ctx),
              child: const Text(
                'Got It',
                style: TextStyle(color: Colors.black, fontWeight: FontWeight.w900),
              ),
            ),
          ],
        ),
      );
      return;
    }

    // Use the specific unclaimed reward's week_key & share if redeeming an unclaimed record;
    // for Weekly #1 rewards, NEVER fall back to the active/in-progress `weekKey`!
    final String fallbackCycleWeek = (!effectiveIsTournament &&
            activeTeamCycleWeekKey.isNotEmpty &&
            activeTeamCycleWeekKey == concludedCycleKey &&
            !redeemedExactWeeks.contains(activeTeamCycleWeekKey))
        ? activeTeamCycleWeekKey
        : concludedCycleKey;
    final String activeRedeemWeekKey = targetUnclaimedClaim != null &&
            (targetUnclaimedClaim['week_key'] ?? '').toString().trim().isNotEmpty
        ? (targetUnclaimedClaim['week_key']).toString().trim()
        : (effectiveIsTournament ? targetClaimWeekKey : fallbackCycleWeek);

    if (!effectiveIsTournament) {
      final Map<String, dynamic> weeklyElig =
          await TeamService.verifyWeeklyRewardClaimEligibility(
        team: activeTeam,
        userId: cleanUid,
        weekKey: activeRedeemWeekKey,
        gameName: gameName,
      );
      if (weeklyElig['eligible'] != true) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                (weeklyElig['reason'] ??
                        'Weekly #1 rewards unlock only after the weekly cycle ends (Monday UTC) for the verified Rank #1 team.')
                    .toString(),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                ),
              ),
              backgroundColor: const Color(0xFFB45309),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }
    }
    final int activeRedeemSharePkr = targetUnclaimedClaim != null
        ? ((targetUnclaimedClaim['share_amount_pkr'] as num?)?.toInt() ?? equalPkrShare)
        : equalPkrShare;
    final String rawUnclaimedLabel = targetUnclaimedClaim != null
        ? (targetUnclaimedClaim['reward_label'] ?? '').toString().trim()
        : '';
    final String expectedCurrency = TeamService.currencyForGame(resolvedWinNormGame);
    final bool labelMatchesCurrency = resolvedWinNormGame == 'pubg'
        ? (rawUnclaimedLabel.toLowerCase().contains('uc') &&
            !rawUnclaimedLabel.toLowerCase().contains('diamond'))
        : (rawUnclaimedLabel.toLowerCase().contains('diamond') &&
            !rawUnclaimedLabel.toLowerCase().contains('uc'));
    final String activeRedeemRewardLabel =
        (rawUnclaimedLabel.isNotEmpty && labelMatchesCurrency)
            ? rawUnclaimedLabel
            : getConsistentRewardLabelForShare(gameName, activeRedeemSharePkr);
    if (!activeRedeemRewardLabel
        .toLowerCase()
        .contains(expectedCurrency.toLowerCase())) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '⚠️ Currency Mismatch: $gameName rewards must be in $expectedCurrency.',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
            ),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
      return;
    }

    final prefs = await SharedPreferences.getInstance();
    final identity = await resolveLockedProfileGameIdentity(
      userId: cleanUid,
      gameName: gameName,
    );
    final String lockedGameUid = identity['gameUid'] ?? '';
    final String defaultGameIgn = identity['gameIgn'] ?? '';
    final uidController = TextEditingController(text: lockedGameUid);
    final ignController = TextEditingController(text: defaultGameIgn);

    if (!context.mounted) return;
    final Map<String, String>? claimData = await showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: isDark ? GamerTheme.neonGreen.withOpacity(0.6) : const Color(0xFF059669),
            width: 1.3,
          ),
        ),
        title: Row(
          children: [
            Icon(Icons.emoji_events_rounded, color: goldTextColor, size: 24),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                effectiveIsTournament
                    ? 'Claim Tournament Win Reward (1,500 Scale)'
                    : 'Claim #1 Team Weekly Reward',
                style: TextStyle(
                  color: strongBodyTextColor,
                  fontWeight: FontWeight.w900,
                  fontSize: 15.5,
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
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isDark ? const Color(0xFFFFD700).withOpacity(0.4) : const Color(0xFFD97706),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        RewardCurrencyIcon.fromGameOrText(gameName, size: 16),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Reward: ${activeRedeemRewardLabel.replaceAll('(', '• ').replaceAll(')', '')} ($gameName)',
                            style: TextStyle(
                              color: strongBodyTextColor,
                              fontWeight: FontWeight.w900,
                              fontSize: 12.8,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      effectiveIsTournament
                          ? '🏆 Winning Team: ${activeTeam.name} [${activeTeam.tag}] ($memberCount/${TeamModel.maxMembers} active members)'
                          : '🥇 Rank #1 Team: ${activeTeam.name} [${activeTeam.tag}] ($memberCount/${TeamModel.maxMembers} active members)',
                      style: TextStyle(
                        color: goldTextColor,
                        fontWeight: FontWeight.w800,
                        fontSize: 11.5,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '💰 Your Current Share: ${NumberFormat('#,###').format(activeRedeemSharePkr)} PKR Equivalent in $currencyLabel',
                      style: TextStyle(
                        color: greenTextColor,
                        fontWeight: FontWeight.w800,
                        fontSize: 11.5,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      effectiveIsTournament
                          ? '🏆 Tournament Prize Pool: ${NumberFormat('#,###').format(TeamService.weeklyGameRewardPkr)} PKR Scale (+25 Pts)'
                          : '🏆 Total Team Prize: ${NumberFormat('#,###').format(TeamService.weeklyGameRewardPkr)} PKR (Week: $activeRedeemWeekKey)',
                      style: TextStyle(
                        color: strongBodyTextColor,
                        fontWeight: FontWeight.w700,
                        fontSize: 11.2,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Note: Your $gameName Player UID is automatically loaded from your Gamer Profile and locked for security:',
                style: TextStyle(
                  color: strongBodyTextColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: uidController,
                readOnly: lockedGameUid.isNotEmpty,
                enableInteractiveSelection: lockedGameUid.isEmpty,
                style: TextStyle(
                  color: greenTextColor,
                  fontWeight: FontWeight.w900,
                  fontSize: 13.5,
                ),
                decoration: InputDecoration(
                  labelText: '$gameName Player UID',
                  hintText: lockedGameUid.isEmpty ? 'Enter your $gameName UID' : null,
                  prefixIcon: Icon(
                    lockedGameUid.isNotEmpty ? Icons.lock_rounded : Icons.badge_rounded,
                    color: greenTextColor,
                    size: 18,
                  ),
                  suffixIcon: lockedGameUid.isNotEmpty
                      ? Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Chip(
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            backgroundColor: isDark
                                ? GamerTheme.neonGreen.withOpacity(0.16)
                                : const Color(0xFFD1FAE5),
                            side: BorderSide(
                              color: isDark
                                  ? GamerTheme.neonGreen.withOpacity(0.45)
                                  : const Color(0xFF059669),
                            ),
                            label: Text(
                              '🔒 Locked',
                              style: TextStyle(
                                color: greenTextColor,
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        )
                      : null,
                  helperText: lockedGameUid.isNotEmpty
                      ? '🔒 Auto-filled from profile • Read-only'
                      : 'Enter your $gameName Player UID to receive your reward',
                  helperMaxLines: 2,
                  helperStyle: TextStyle(
                    color: strongBodyTextColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                  filled: true,
                  fillColor: ThemeService.cardSecondary,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ignController,
                keyboardType: TextInputType.text,
                style: TextStyle(
                  color: strongBodyTextColor,
                  fontSize: 13,
                ),
                decoration: InputDecoration(
                  labelText: 'In-Game Name (IGN) (Optional)',
                  hintText: 'Your nickname in $gameName',
                  prefixIcon: Icon(Icons.person_rounded, color: ThemeService.textSecondary, size: 18),
                  filled: true,
                  fillColor: ThemeService.cardSecondary,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: Text('Cancel', style: TextStyle(color: strongBodyTextColor, fontWeight: FontWeight.w700)),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: GamerTheme.neonGreen,
              foregroundColor: Colors.black,
              iconColor: Colors.black,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            icon: const Icon(Icons.check_circle_outline_rounded, size: 16, color: Colors.black),
            label: const Text(
              'Submit Claim',
              style: TextStyle(color: Colors.black, fontWeight: FontWeight.w900),
            ),
            onPressed: () {
              final enteredUid = lockedGameUid.isNotEmpty
                  ? lockedGameUid
                  : uidController.text.trim();
              if (enteredUid.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Please enter your $gameName Player UID first.'),
                    backgroundColor: const Color(0xFFFF4655),
                  ),
                );
                return;
              }
              final enteredIgn = ignController.text.trim();
              Navigator.pop(ctx, {
                'gameUid': enteredUid,
                'gameIgn': enteredIgn,
              });
            },
          ),
        ],
      ),
    );

    if (claimData == null) return;
    final String playerGameUid = claimData['gameUid'] ?? '';
    final String playerGameIgn = claimData['gameIgn'] ?? '';
    if (playerGameUid.isEmpty) return;

    await prefs.setString('saved_game_uid_${gameName.toLowerCase()}_$cleanUid', playerGameUid);
    if (playerGameIgn.isNotEmpty) {
      await prefs.setString('saved_game_ign_${gameName.toLowerCase()}_$cleanUid', playerGameIgn);
    }

    final String claimCode =
        '#RW-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}';
    final String ignSuffix = playerGameIgn.isNotEmpty ? ' ($playerGameIgn)' : '';
    final String fullTeamName = '${activeTeam.name} [${activeTeam.tag}]';

    final String submissionLockKey =
        '${cleanUid.toLowerCase()}|$normalizedGameKey|$activeRedeemWeekKey';
    if (_inFlightClaimSubmissionLocks.contains(submissionLockKey)) {
      return;
    }
    _inFlightClaimSubmissionLocks.add(submissionLockKey);

    try {
      final String? authUid = await SupabaseService.ensureAuthenticatedUserId();
      if (authUid == null || authUid.isEmpty) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Your login session expired. Please sign in again before claiming your reward.',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
              ),
              backgroundColor: Color(0xFFFF4655),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      final rawDupRows = await SupabaseService.client
          .from('reward_claims')
          .select()
          .eq('user_id', authUid)
          .order('created_at', ascending: false);
      final List<Map<String, dynamic>> dupRows = <Map<String, dynamic>>[];
      for (final r in rawDupRows) {
        final rowMap = Map<String, dynamic>.from(r);
        final String rowNormGame = TeamService.resolveClaimOrTournamentGame(
          rowMap,
          team: activeTeam,
          userTeams: cachedUserTeams,
          allowTeamGameFallback: false,
        );
        if (rowNormGame == resolvedWinNormGame) {
          dupRows.add(rowMap);
        }
      }
      Map<String, dynamic>? activeOrDeliveredDup;
      Map<String, dynamic>? existingUnclaimedDbRow = targetUnclaimedClaim;
      bool hasRejectedSameWeekRow = false;
      final bool isRedeemTourn = activeRedeemWeekKey.toLowerCase().startsWith('tourn_');
      final String baseRedeemWeekKey = isRedeemTourn
          ? TeamService.normalizeBaseTournamentWeekKey(activeRedeemWeekKey)
          : activeRedeemWeekKey.split('_r').first.trim();
      final String shortMemberUid = SupabaseService.toUuid(cleanUid)
          .replaceAll('-', '')
          .toLowerCase();
      final String perMemberTournWeekKey = isRedeemTourn
          ? '${baseRedeemWeekKey}_u_${shortMemberUid.length >= 6 ? shortMemberUid.substring(0, 6) : shortMemberUid}'
          : activeRedeemWeekKey;

      final int effectiveTournWinQuotaForSubmit = activeTeam.wins > 0
          ? activeTeam.wins
          : (activeTeam.points >= 25 ? (activeTeam.points ~/ 25).clamp(1, 99) : 1);
      final Set<String> existingRedeemedTournBasesForUser = <String>{
        ...SupabaseService.getLockedTournamentBaseWeekKeysForUser(
          cleanUid,
          gameName: normalizedGameKey,
        ),
      };
      final List<String> allUnclaimedTournIdsForUser = <String>[];

      final bool isSyntheticRedeemTourn =
          isRedeemTourn && baseRedeemWeekKey.toLowerCase().contains('_w');

      if (isRedeemTourn) {
        final Map<String, dynamic> elig =
            await TeamService.verifyTournamentRewardClaimEligibility(
          baseRedeemWeekKey,
        );
        if (elig['eligible'] != true) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  (elig['reason'] ??
                          'Reward claims are only allowed for admin-enabled Reward Tournaments with uploaded Win Proof.')
                      .toString(),
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                backgroundColor: const Color(0xFFB45309),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }
      } else {
        final Map<String, dynamic> weeklyElig =
            await TeamService.verifyWeeklyRewardClaimEligibility(
          team: activeTeam,
          userId: cleanUid,
          weekKey: activeRedeemWeekKey,
          gameName: gameName,
        );
        if (weeklyElig['eligible'] != true) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  (weeklyElig['reason'] ??
                          'Weekly #1 rewards unlock only after the weekly cycle ends (Monday UTC) for the verified Rank #1 team.')
                      .toString(),
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                backgroundColor: const Color(0xFFB45309),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }
      }

      if (isRedeemTourn &&
          !isSyntheticRedeemTourn &&
          SupabaseService.isTournamentClaimLockedForUser(
            userId: cleanUid,
            weekKey: baseRedeemWeekKey,
            gameName: normalizedGameKey,
          )) {
        final Map<String, dynamic>? lockRec =
            SupabaseService.getPermanentTournamentClaimLock(
              userId: cleanUid,
              weekKey: baseRedeemWeekKey,
              gameName: normalizedGameKey,
            );
        final String lockSt =
            (lockRec?['status'] ?? '').toString().trim().toLowerCase();
        final String lockPuid =
            (lockRec?['player_uid'] ?? '').toString().trim().toUpperCase();
        if (lockRec != null &&
            lockSt != 'deleted' &&
            lockPuid != 'DELETED' &&
            lockPuid != 'DELETED_BY_ADMIN') {
          activeOrDeliveredDup = {
            'claim_code': lockRec['claim_code'] ?? claimCode,
            'user_id': cleanUid,
            'team_id': lockRec['team_id'] ?? activeTeam.id,
            'team_name': lockRec['team_name'] ?? fullTeamName,
            'week_key': lockRec['week_key'] ?? baseRedeemWeekKey,
            'game_name': normalizedGameKey,
            'player_uid': lockRec['player_uid'] ?? playerGameUid,
            'player_ign': lockRec['player_ign'] ?? playerGameIgn,
            'reward_label': lockRec['reward_label'] ?? activeRedeemRewardLabel,
            'share_amount_pkr':
                lockRec['share_amount_pkr'] ?? activeRedeemSharePkr,
            'status': lockRec['status'] ?? 'delivered',
            'delivered_at': lockRec['delivered_at'],
          };
        }
      }

      for (final rawDup in dupRows) {
        final d = Map<String, dynamic>.from(rawDup);
        if (TeamService.isWinProofSubmissionRow(d)) continue;
        if (SupabaseService.isRewardClaimDeletedInSession(d)) continue;
        final String dWeek = (d['week_key'] ?? '').toString().trim();
        final bool isRowTourn = dWeek.toLowerCase().startsWith('tourn_');
        final String dBase = isRowTourn
            ? TeamService.normalizeBaseTournamentWeekKey(dWeek)
            : dWeek.split('_r').first.trim();
        final String dStatus = (d['status'] ?? 'pending').toString().trim().toLowerCase();
        if (isRedeemTourn && isRowTourn) {
          if (TeamService.isRedeemedOrSubmittedClaim(d)) {
            existingRedeemedTournBasesForUser.add(dBase.toLowerCase());
            if (dWeek.toLowerCase() == activeRedeemWeekKey.toLowerCase() ||
                (!isSyntheticRedeemTourn &&
                    dBase.toLowerCase() == baseRedeemWeekKey.toLowerCase())) {
              activeOrDeliveredDup = d;
              break;
            }
          } else if (dStatus == 'unclaimed') {
            if (dBase.toLowerCase() == baseRedeemWeekKey.toLowerCase()) {
              existingUnclaimedDbRow = d;
              final String dId = (d['id'] ?? '').toString().trim();
              if (dId.isNotEmpty && !allUnclaimedTournIdsForUser.contains(dId)) {
                allUnclaimedTournIdsForUser.add(dId);
              }
            }
          } else if (dStatus == 'rejected') {
            hasRejectedSameWeekRow = true;
          }
          continue;
        }
        if (dWeek.toLowerCase() != activeRedeemWeekKey.toLowerCase() &&
            dBase.toLowerCase() != baseRedeemWeekKey.toLowerCase() &&
            !dWeek.startsWith('${activeRedeemWeekKey}_r')) {
          continue;
        }
        if (TeamService.isRedeemedOrSubmittedClaim(d)) {
          activeOrDeliveredDup = d;
          break;
        } else if (dStatus == 'unclaimed') {
          existingUnclaimedDbRow = d;
        } else if (dStatus == 'rejected') {
          hasRejectedSameWeekRow = true;
        }
      }
      if (activeOrDeliveredDup != null) {
        SupabaseService.upsertCachedRewardClaim(activeOrDeliveredDup);
        TeamService.markUserClaimedInSession(
          userId: cleanUid,
          gameKey: normalizedGameKey,
          weekKeys: [
            activeRedeemWeekKey,
            baseRedeemWeekKey,
            perMemberTournWeekKey,
            weekKey,
          ],
        );
        onClaimSubmitted?.call();
        if (!context.mounted) return;
        final String dupStatus =
            (activeOrDeliveredDup['status'] ?? 'pending').toString().toLowerCase();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              dupStatus == 'delivered'
                  ? 'Reward Delivered ✅ (${activeOrDeliveredDup['claim_code']}): Your $gameName reward has been delivered to your game account.'
                  : 'Claim Recorded ✅ (${activeOrDeliveredDup['claim_code']}): Your $gameName reward top-up is pending and will be delivered within 4 hours.',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
            ),
            backgroundColor: dupStatus == 'delivered'
                ? const Color(0xFF047857)
                : const Color(0xFFB45309),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }

      final String baseForInsert = isRedeemTourn ? perMemberTournWeekKey : activeRedeemWeekKey;
      final String effectiveWeekKey = hasRejectedSameWeekRow
          ? '${baseForInsert}_r${DateTime.now().millisecondsSinceEpoch.toString().substring(8)}'
          : baseForInsert;
      final String redeemedAtIso = DateTime.now().toUtc().toIso8601String();

      final Map<String, dynamic> newClaimPayload = {
        'claim_code': claimCode,
        'user_id': authUid,
        'team_id': activeTeam.id,
        'team_name': fullTeamName,
        'week_key': effectiveWeekKey,
        'game_name': normalizedGameKey,
        'player_uid': playerGameUid,
        'player_ign': playerGameIgn,
        'reward_label': activeRedeemRewardLabel,
        'share_amount_pkr': activeRedeemSharePkr,
        'status': 'pending',
        'proof_image_url': null,
        'delivered_at': null,
        'admin_note': null,
        'created_at': redeemedAtIso,
      };
      List<dynamic> insertedRows = const [];
      try {
        // If a persistent 'unclaimed' row exists in DB for THIS user, atomically transition its status
        // from 'unclaimed' -> 'pending' so the same user cannot claim twice while leaving teammates' rows untouched.
        final String unclaimedRowId =
            (existingUnclaimedDbRow?['id'] ?? '').toString().trim();
        final String unclaimedRowUid =
            (existingUnclaimedDbRow?['user_id'] ?? '').toString().trim();
        final bool belongsToThisUser = unclaimedRowUid.isEmpty ||
            unclaimedRowUid.toLowerCase() == authUid.toLowerCase() ||
            SupabaseService.toUuid(unclaimedRowUid).toLowerCase() ==
                SupabaseService.toUuid(authUid).toLowerCase();
        if (unclaimedRowId.isNotEmpty && belongsToThisUser) {
          insertedRows = await SupabaseService.client
              .from('reward_claims')
              .update(newClaimPayload)
              .eq('id', unclaimedRowId)
              .eq('user_id', authUid)
              .eq('status', 'unclaimed')
              .select();
        }
        if (insertedRows.isEmpty) {
          insertedRows = await SupabaseService.client
              .from('reward_claims')
              .insert(newClaimPayload)
              .select();
        }
        // Clean up any leftover duplicate 'unclaimed' tournament rows for THIS user in DB
        if (isRedeemTourn && allUnclaimedTournIdsForUser.isNotEmpty) {
          final String usedId = insertedRows.isNotEmpty
              ? (insertedRows.first['id'] ?? '').toString().trim()
              : unclaimedRowId;
          for (final extraId in allUnclaimedTournIdsForUser) {
            if (extraId.isNotEmpty && extraId != usedId) {
              try {
                await SupabaseService.client
                    .from('reward_claims')
                    .delete()
                    .eq('id', extraId)
                    .eq('user_id', authUid)
                    .eq('status', 'unclaimed');
              } catch (_) {}
            }
          }
        }
      } catch (insertErr) {
        final errStr = insertErr.toString().toLowerCase();
        if (errStr.contains('23505') || errStr.contains('duplicate') || errStr.contains('unique')) {
          // Try updating if the existing unique row for THIS user is still 'unclaimed'
          try {
            final updatedUnclaimed = await SupabaseService.client
                .from('reward_claims')
                .update(newClaimPayload)
                .eq('user_id', authUid)
                .eq('game_name', normalizedGameKey)
                .eq('week_key', effectiveWeekKey)
                .eq('status', 'unclaimed')
                .select();
            if (updatedUnclaimed.isNotEmpty) {
              insertedRows = updatedUnclaimed;
            }
          } catch (_) {}

          // If the unique constraint was caused by another row on the same week_key,
          // retry inserting with a per-user unique week_key suffix so this member's pending request is always saved independently.
          if (insertedRows.isEmpty) {
            try {
              final Map<String, dynamic> retryPayload = {
                ...newClaimPayload,
                'week_key':
                    '${baseForInsert}_r${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}',
              };
              final retried = await SupabaseService.client
                  .from('reward_claims')
                  .insert(retryPayload)
                  .select();
              if (retried.isNotEmpty) {
                insertedRows = retried;
              }
            } catch (_) {}
          }

          // If public.reward_claims has UNIQUE(user_id, game_name) on the database,
          // update this user's row for this game to the newly submitted pending claim payload.
          if (insertedRows.isEmpty) {
            try {
              final fallbackUpdated = await SupabaseService.client
                  .from('reward_claims')
                  .update({
                    ...newClaimPayload,
                    'delivered_at': null,
                    'proof_image_url': null,
                    'admin_note': null,
                  })
                  .eq('user_id', authUid)
                  .eq('game_name', normalizedGameKey)
                  .select();
              if (fallbackUpdated.isNotEmpty) {
                insertedRows = fallbackUpdated;
              }
            } catch (_) {}
          }

          if (insertedRows.isEmpty) {
            final existingRows = await SupabaseService.client
                .from('reward_claims')
                .select()
                .eq('user_id', authUid)
                .eq('game_name', normalizedGameKey)
                .order('created_at', ascending: false)
                .limit(5);
            Map<String, dynamic>? matchedExisting;
            for (final rawRow in existingRows) {
              final r = Map<String, dynamic>.from(rawRow);
              if (SupabaseService.isRewardClaimDeletedInSession(r)) continue;
              final String rWeek = (r['week_key'] ?? '').toString().trim();
              final String rStatus = (r['status'] ?? 'pending').toString().trim().toLowerCase();
              if ((rWeek == activeRedeemWeekKey || rWeek.startsWith('${activeRedeemWeekKey}_r')) &&
                  TeamService.isRedeemedOrSubmittedClaim(r) &&
                  rStatus != 'delivered') {
                matchedExisting = r;
                break;
              }
            }
            if (matchedExisting != null) {
              SupabaseService.upsertCachedRewardClaim(matchedExisting);
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Claim ${matchedExisting['claim_code']} is already recorded for $gameName ($activeRedeemWeekKey).',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                  ),
                  backgroundColor: const Color(0xFFB45309),
                  behavior: SnackBarBehavior.floating,
                ),
              );
              return;
            }
          }
        } else {
          rethrow;
        }
      }
      if (insertedRows.isNotEmpty) {
        final savedMap = Map<String, dynamic>.from(insertedRows.first);
        savedMap['status'] = 'pending';
        savedMap['proof_image_url'] = null;
        savedMap['delivery_proof_url'] = null;
        savedMap['delivered_at'] = null;
        savedMap['redeemed_at'] = redeemedAtIso;
        SupabaseService.upsertCachedRewardClaim(savedMap);
        unawaited(WeeklyClaimTrackerService.recordClaimSubmitted(savedMap));
      } else {
        final fallbackSaved = <String, dynamic>{
          if (existingUnclaimedDbRow != null) ...existingUnclaimedDbRow,
          ...newClaimPayload,
          'status': 'pending',
          'proof_image_url': null,
          'delivery_proof_url': null,
          'delivered_at': null,
          'redeemed_at': redeemedAtIso,
          'created_at': DateTime.now().toUtc().toIso8601String(),
        };
        SupabaseService.upsertCachedRewardClaim(fallbackSaved);
        unawaited(WeeklyClaimTrackerService.recordClaimSubmitted(fallbackSaved));
      }

      if (isRedeemTourn && baseRedeemWeekKey.isNotEmpty) {
        SupabaseService.recordPermanentTournamentClaimLockSync(
          userId: cleanUid,
          weekKey: baseRedeemWeekKey,
          gameName: normalizedGameKey,
          claimCode: claimCode,
          teamId: activeTeam.id,
          teamName: fullTeamName,
          playerUid: playerGameUid,
          playerIgn: playerGameIgn,
          rewardLabel: activeRedeemRewardLabel,
          shareAmountPkr: activeRedeemSharePkr,
          status: 'pending',
        );
      }

      TeamService.markUserClaimedInSession(
        userId: cleanUid,
        gameKey: normalizedGameKey,
        weekKeys: [
          activeRedeemWeekKey,
          baseRedeemWeekKey,
          perMemberTournWeekKey,
          effectiveWeekKey,
          if (!isRedeemTourn) TeamService.getWeekCycleKey(),
          if (!isRedeemTourn) TeamService.getConcludedWeekKey(),
        ],
      );

      // Refresh team weekly stats cache so the button state updates immediately
      TeamService().invalidateWeeklyCaches();

      try {
        await CoinWalletService.updateCoins(
          userId: cleanUid,
          amount: 0,
          type: 'game_currency_redemption',
          title: '🎁 #1 Team Claimed $gameName - $activeRedeemRewardLabel',
          description:
              'Claim $claimCode • Game UID: $playerGameUid$ignSuffix • Your Share: $activeRedeemSharePkr PKR / 1,500 PKR Total Team Prize • Team: $fullTeamName (Week: $activeRedeemWeekKey) • Status: Claim Done (Top-up within 4 hrs)',
        );
      } catch (_) {}

      onClaimSubmitted?.call();

      if (!context.mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: ThemeService.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: isDark ? GamerTheme.neonGreen : const Color(0xFF059669),
              width: 1.4,
            ),
          ),
          title: Row(
            children: [
              Icon(Icons.verified_rounded, color: greenTextColor, size: 26),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Claim Done ✅',
                  style: TextStyle(
                    color: strongBodyTextColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                  ),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Claim ID: $claimCode',
                style: TextStyle(
                  color: goldTextColor,
                  fontWeight: FontWeight.w900,
                  fontSize: 13.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Game UID: $playerGameUid$ignSuffix',
                style: TextStyle(
                  color: greenTextColor,
                  fontWeight: FontWeight.w900,
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                'Team: $fullTeamName ($memberCount/${TeamModel.maxMembers} members)',
                style: TextStyle(
                  color: strongBodyTextColor,
                  fontWeight: FontWeight.w800,
                  fontSize: 12.2,
                ),
              ),
              const SizedBox(height: 5),
              Row(
                children: [
                  RewardCurrencyIcon.fromGameOrText(gameName, size: 15),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Your Share: $consistentRewardLabel',
                      style: TextStyle(
                        color: goldTextColor,
                        fontWeight: FontWeight.w900,
                        fontSize: 12.2,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: isDark ? GamerTheme.neonGreen.withOpacity(0.15) : const Color(0xFFD1FAE5),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isDark ? GamerTheme.neonGreen.withOpacity(0.5) : const Color(0xFF059669),
                  ),
                ),
                child: Text(
                  '✅ Status: Claim Done — Your reward will be delivered within 4 hours (Top-up under 4 hrs)',
                  style: TextStyle(
                    color: greenTextColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 11.8,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: GamerTheme.neonGreen,
                foregroundColor: Colors.black,
              ),
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Done', style: TextStyle(color: Colors.black, fontWeight: FontWeight.w900)),
            ),
          ],
        ),
      );
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Error submitting claim: $e'),
              backgroundColor: const Color(0xFFFF4655),
            ),
          );
        }
      } finally {
        _inFlightClaimSubmissionLocks.remove(submissionLockKey);
      }
    } finally {
      _inFlightClaimDialogLocks.remove(dialogLockKey);
    }
  }

  @override
  State<CoinWalletScreen> createState() => _CoinWalletScreenState();
}

class _CoinWalletScreenState extends State<CoinWalletScreen>
    with WidgetsBindingObserver {
  final CoinWalletService _walletService = CoinWalletService();
  final CoinEarningScheduleService _scheduleService =
      CoinEarningScheduleService();
  final TeamService _teamService = TeamService();
  final TextEditingController _customContributionCtrl = TextEditingController();
  late final PageController _walletPageController;
  int _currentWalletPage = 0;

  final GlobalKey<PulsingWalletBadgeState> _walletPulseKey =
      GlobalKey<PulsingWalletBadgeState>();
  final GlobalKey _walletTargetKey = GlobalKey();
  final GlobalKey _watchAdButtonKey = GlobalKey();
  final GlobalKey _dailyButtonKey = GlobalKey();
  final Set<String> _locallyClaimedKeys = <String>{};

  Timer? _earnCountdownTimer;
  Timer? _adWatchSafetyTimer;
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

  bool _isClaimingDaily = false;
  bool _isWatchingAd = false;
  bool _isContributingCoins = false;
  String _selectedGameTab = 'Free Fire';
  String _selectedTournamentGameTab = 'Free Fire';
  bool _didUserManuallySwitchWeeklyTab = false;
  bool _didUserManuallySwitchTournTab = false;
  String _selectedContributionMode = 'custom'; // 'all', 'custom', 'zero'
  String? _selectedContributeTeamId;
  List<TeamModel> _userTeams = [];
  bool _isLoadingTeams = true;

  Stream<CoinWallet>? _walletStream;
  Stream<List<TeamModel>>? _userTeamsStream;
  Stream<List<CoinTransaction>>? _transactionsStream;
  Stream<List<Map<String, dynamic>>>? _rewardClaimsStream;
  Stream<List<Map<String, dynamic>>>? _allRewardClaimsStream;
  String? _cachedStatsTeamId;
  Future<Map<String, dynamic>>? _teamWeeklyStatsFuture;
  final Map<String, Future<List<Map<String, dynamic>>>> _gameLeaderboardFutures = {};
  final Map<String, String> _memberHandleCache = {};
  final Map<String, String> _tournamentTitleCache = {};
  final Set<String> _inFlightTournamentTitleLookups = {};

  String _resolvedUserId = '';

  String get _userId {
    final widgetUid = widget.userId?.trim();
    if (widgetUid != null && widgetUid.isNotEmpty) return widgetUid;
    final authUid = GamerAuthService().currentUid;
    if (authUid != null && authUid.trim().isNotEmpty) return authUid.trim();
    final supaUid = SupabaseService.client.auth.currentUser?.id;
    if (supaUid != null && supaUid.trim().isNotEmpty) return supaUid.trim();
    return _resolvedUserId;
  }

  void _syncSelectedGameTabsWithWinsAndTeams(
    List<TeamModel> activeTeams,
    List<Map<String, dynamic>> claims,
  ) {
    final String cleanUid = _userId.trim();
    final String cleanUidLower = cleanUid.toLowerCase();
    final String cleanUuidLower =
        cleanUid.isNotEmpty ? SupabaseService.toUuid(cleanUid).toLowerCase() : '';

    // 1. Auto-select Tournament Game Tab if user hasn't manually switched it
    if (!_didUserManuallySwitchTournTab) {
      String? resolvedTournTab;
      final String? initTournTab = widget.initialTournamentGameTab;
      if (initTournTab != null && initTournTab.trim().isNotEmpty) {
        resolvedTournTab = TeamService.displayGameLabel(initTournTab);
      }
      if (resolvedTournTab == null) {
        // Check unclaimed tournament claims for this user or their team
        for (final c in claims) {
          if (TeamService.isWinProofSubmissionRow(c)) continue;
          final String cWeek = (c['week_key'] ?? '').toString().trim();
          if (!cWeek.toLowerCase().startsWith('tourn_')) continue;
          if (!TeamService.isUnclaimedRewardClaim(c)) continue;
          final String cUid = (c['user_id'] ?? '').toString().trim();
          final bool isMyRow = cUid == cleanUid ||
              cUid.toLowerCase() == cleanUidLower ||
              (cleanUuidLower.isNotEmpty &&
                  cUid.isNotEmpty &&
                  SupabaseService.toUuid(cUid).toLowerCase() == cleanUuidLower);
          if (!isMyRow) continue;
          final String normG = TeamService.resolveClaimOrTournamentGame(
            c,
            userTeams: activeTeams,
          );
          resolvedTournTab = TeamService.displayGameLabel(normG);
          break;
        }
      }
      if (resolvedTournTab == null && activeTeams.isNotEmpty) {
        // Prefer any team with wins > 0 or points >= 25, otherwise primary team
        TeamModel? winningTeam;
        for (final t in activeTeams) {
          if (t.wins > 0 || t.points >= 25) {
            winningTeam = t;
            break;
          }
        }
        final TeamModel refTeam = winningTeam ?? activeTeams.first;
        resolvedTournTab = TeamService.displayGameLabel(refTeam.game);
      }
      if (resolvedTournTab != null &&
          TeamService.supportedGames.contains(resolvedTournTab)) {
        _selectedTournamentGameTab = resolvedTournTab;
      }
    }

    // 2. Auto-select Weekly #1 Game Tab if user hasn't manually switched it
    if (!_didUserManuallySwitchWeeklyTab) {
      String? resolvedWeeklyTab;
      final String? initWeeklyTab = widget.initialGameTab;
      if (initWeeklyTab != null && initWeeklyTab.trim().isNotEmpty) {
        resolvedWeeklyTab = TeamService.displayGameLabel(initWeeklyTab);
      }
      if (resolvedWeeklyTab == null) {
        for (final c in claims) {
          if (TeamService.isWinProofSubmissionRow(c) ||
              TeamService.isTournamentRewardClaimRow(c)) {
            continue;
          }
          final String cWeek = (c['week_key'] ?? '').toString().trim();
          if (!TeamService.isConcludedWeeklyCycleKey(cWeek)) continue;
          if (!TeamService.isUnclaimedRewardClaim(c)) continue;
          final String cUid = (c['user_id'] ?? '').toString().trim();
          final bool isMyRow = cUid == cleanUid ||
              cUid.toLowerCase() == cleanUidLower ||
              (cleanUuidLower.isNotEmpty &&
                  cUid.isNotEmpty &&
                  SupabaseService.toUuid(cUid).toLowerCase() == cleanUuidLower);
          if (!isMyRow) continue;
          final String normG = TeamService.resolveClaimOrTournamentGame(
            c,
            userTeams: activeTeams,
          );
          resolvedWeeklyTab = TeamService.displayGameLabel(normG);
          break;
        }
      }
      if (resolvedWeeklyTab == null && activeTeams.isNotEmpty) {
        TeamModel? rank1Team;
        for (final t in activeTeams) {
          if (t.weeklyRank == 1 && t.weeklyCoins > 0) {
            rank1Team = t;
            break;
          }
        }
        final TeamModel refTeam = rank1Team ?? activeTeams.first;
        resolvedWeeklyTab = TeamService.displayGameLabel(refTeam.game);
      }
      if (resolvedWeeklyTab != null &&
          TeamService.supportedGames.contains(resolvedWeeklyTab)) {
        _selectedGameTab = resolvedWeeklyTab;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(WeeklyClaimTrackerService.ensureLoaded());
    WidgetsBinding.instance.addObserver(this);
    _scheduleService.addListener(_onEarnScheduleChanged);
    TeamService.teamWalletRefreshTick.addListener(_onTeamWalletChanged);
    _currentWalletPage = widget.initialPage.clamp(0, 1);
    _walletPageController = PageController(initialPage: _currentWalletPage);
    NativeAdPreloadPool.instance.warmUp();
    final String? initWeeklyTab = widget.initialGameTab;
    if (initWeeklyTab != null && initWeeklyTab.trim().isNotEmpty) {
      _selectedGameTab = TeamService.displayGameLabel(initWeeklyTab);
    }
    final String? initTournTab = widget.initialTournamentGameTab;
    if (initTournTab != null && initTournTab.trim().isNotEmpty) {
      _selectedTournamentGameTab = TeamService.displayGameLabel(initTournTab);
    }
    final uid = _userId;
    final cachedTeams = uid.isNotEmpty ? _teamService.getCachedUserTeams(uid) : null;
    if (cachedTeams != null) {
      _userTeams = cachedTeams;
      _isLoadingTeams = false;
      _syncSelectedGameTabsWithWinsAndTeams(
        _userTeams,
        SupabaseService.cachedRewardClaims,
      );
    } else {
      _isLoadingTeams = true;
    }
    _initStreams();
    _initWalletAndTeamData();
    SupabaseService.warmTournamentsCache().then((_) {
      if (mounted) setState(() {});
    });
    _refreshEarnSchedules();
    _earnCountdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        _tickEarnCountdowns();
      }
    });
    if (widget.openPassbookOnStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        CoinHistorySheet.show(
          context,
          userId: _userId.isNotEmpty ? _userId : null,
        );
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _refreshEarnSchedules();
    }
  }

  void _onEarnScheduleChanged() {
    if (mounted) {
      _refreshEarnSchedules();
    }
  }

  Future<void> _refreshEarnSchedules() async {
    final uid = _userId;
    final adState = await _scheduleService.getAdState(uid);
    final streakState = await _scheduleService.getDailyCheckInState(uid);
    if (!mounted) return;
    setState(() {
      _adScheduleState = adState;
      _dailyCheckInState = streakState;
    });
  }

  void _tickEarnCountdowns() {
    final nowLocal = DateTime.now();
    final todayKey = CoinEarningScheduleService.dateKeyFor(nowLocal);

    if (_adScheduleState.currentDateKey != todayKey) {
      _refreshEarnSchedules();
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
        _refreshEarnSchedules();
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

  void _triggerWalletCoinFlight({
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

  void _initStreams() {
    final uid = _userId;
    _walletStream = _walletService.walletStream(uid);
    _userTeamsStream = uid.isNotEmpty
        ? _teamService.getUserTeamsStream(uid)
        : const Stream<List<TeamModel>>.empty();
    _transactionsStream = _walletService.transactionsStream(uid);
    _rewardClaimsStream = uid.isNotEmpty
        ? SupabaseService.getRealtimeRewardClaims(userId: uid)
        : Stream.value(const <Map<String, dynamic>>[]).asBroadcastStream();
    _allRewardClaimsStream = SupabaseService.getRealtimeRewardClaims();
  }

  Future<String> _fetchMemberHandle(
    String uid, {
    required bool isLeader,
    String? leaderName,
  }) async {
    final cleanUid = uid.trim();
    if (cleanUid.isEmpty) {
      return isLeader ? 'Leader' : 'Gamer';
    }
    if (_memberHandleCache.containsKey(cleanUid)) {
      return _memberHandleCache[cleanUid]!;
    }

    bool isGeneric(String s) {
      final l = s.trim().toLowerCase().replaceFirst(RegExp(r'^@+'), '');
      return l.isEmpty ||
          l == 'player' ||
          l == 'gamer' ||
          l == 'leader' ||
          l == 'member' ||
          l == 'null';
    }

    String resolved = '';
    if (cleanUid == _userId) {
      final cg = GamerAuthService().currentGamer;
      if (cg != null) {
        if (!isGeneric(cg.username)) {
          resolved = cg.username.trim();
        } else if (!isGeneric(cg.displayName)) {
          resolved = cg.displayName.trim();
        }
      }
    }

    if (isGeneric(resolved)) {
      try {
        final userRow = await SupabaseService.client
            .from('users')
            .select()
            .or('id.eq.$cleanUid,uid.eq.$cleanUid')
            .maybeSingle();
        if (userRow != null) {
          for (final candidate in [
            (userRow['username'] ?? '').toString().trim(),
            (userRow['display_name'] ?? '').toString().trim(),
            (userRow['game_id'] ?? userRow['gamer_id'] ?? '').toString().trim(),
          ]) {
            if (!isGeneric(candidate) && !candidate.toLowerCase().startsWith('user_')) {
              resolved = candidate;
              break;
            }
          }
          if (isGeneric(resolved)) {
            for (final candidate in [
              (userRow['username'] ?? '').toString().trim(),
              (userRow['display_name'] ?? '').toString().trim(),
            ]) {
              if (!isGeneric(candidate)) {
                resolved = candidate;
                break;
              }
            }
          }
        }
      } catch (_) {}
    }

    if (isGeneric(resolved)) {
      try {
        final sbProfile = await SupabaseService.client
            .from('profiles')
            .select()
            .eq('id', cleanUid)
            .maybeSingle();
        if (sbProfile != null) {
          for (final candidate in [
            (sbProfile['username'] ?? '').toString().trim(),
            (sbProfile['display_name'] ?? '').toString().trim(),
          ]) {
            if (!isGeneric(candidate)) {
              resolved = candidate;
              break;
            }
          }
        }
      } catch (_) {}
    }

    if (isGeneric(resolved)) {
      try {
        final gUser = await GamerAuthService().getUserProfile(cleanUid);
        if (gUser != null) {
          if (!isGeneric(gUser.username)) {
            resolved = gUser.username.trim();
          } else if (!isGeneric(gUser.displayName)) {
            resolved = gUser.displayName.trim();
          }
        }
      } catch (_) {}
    }

    if (isGeneric(resolved) && isLeader && leaderName != null && !isGeneric(leaderName)) {
      resolved = leaderName.trim();
    }

    final sanitized = TeamModel.sanitizePublicHandle(
      resolved,
      fallback: isLeader ? 'Leader' : 'Gamer',
    ).replaceFirst(RegExp(r'^@+'), '');
    _memberHandleCache[cleanUid] = sanitized;
    return sanitized;
  }

  String _normalizeGameNameForClaim(String gameName) {
    return CoinWalletScreen.normalizeGameKeyForClaim(gameName);
  }

  String _displayGameNameFromKey(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower == 'pubg_mobile' || lower.contains('pubg') || lower.contains('bgmi')) {
      return 'PUBG Mobile';
    }
    return 'Free Fire';
  }

  String _getConsistentRewardLabel(String gameName, int shareAmountPkr) {
    return CoinWalletScreen.getConsistentRewardLabelForShare(gameName, shareAmountPkr);
  }

  String _resolveTournamentNameForClaim(
    Map<String, dynamic> claimItem, {
    String? baseWeekKey,
  }) {
    bool isMeaningfulTournamentTitle(String raw) {
      final String cleaned = raw.trim();
      if (cleaned.isEmpty) return false;
      final String lower = cleaned.toLowerCase();
      if (lower == 'tournament' ||
          lower == 'tournament victory' ||
          lower == 'championship tournament' ||
          lower == 'tournament win' ||
          lower == 'null' ||
          lower == 'undefined') {
        return false;
      }
      if (RegExp(r'^\d+\s*(uc|diamonds?)\b', caseSensitive: false)
              .hasMatch(cleaned) &&
          !cleaned.contains('•')) {
        return false;
      }
      return true;
    }

    final String effectiveBaseWk = (baseWeekKey ??
            TeamService.normalizeBaseTournamentWeekKey(
              (claimItem['week_key'] ?? '').toString(),
            ))
        .trim();
    final String tId = SupabaseService.extractTournamentIdFromKey(
      effectiveBaseWk.isNotEmpty
          ? effectiveBaseWk
          : (claimItem['tournament_id'] ?? '').toString(),
    ).trim();
    final String tIdLower = tId.toLowerCase();

    if (tIdLower.isNotEmpty && _tournamentTitleCache.containsKey(tIdLower)) {
      final String cached = _tournamentTitleCache[tIdLower]!;
      if (cached.isNotEmpty) return cached;
    }

    // 1. Check direct tournament title fields on the claim map
    for (final key in const [
      'tournament_title',
      'tournamentTitle',
      'tournament_name',
      'tournamentName',
      'title',
    ]) {
      final String val = (claimItem[key] ?? '').toString().trim();
      if (isMeaningfulTournamentTitle(val)) {
        if (tIdLower.isNotEmpty) _tournamentTitleCache[tIdLower] = val;
        return val;
      }
    }

    // 2. Check cached tournaments in SupabaseService by exact ID
    if (tIdLower.isNotEmpty) {
      for (final t in SupabaseService.cachedTournaments) {
        final String candId = (t['id'] ?? '').toString().trim().toLowerCase();
        if (candId == tIdLower) {
          final String tTitle =
              (t['title'] ?? t['name'] ?? '').toString().trim();
          if (isMeaningfulTournamentTitle(tTitle)) {
            _tournamentTitleCache[tIdLower] = tTitle;
            return tTitle;
          }
        }
      }
    }

    // 3. Parse from reward_label ("310 Diamonds (750 PKR Share) • <Tournament Title>")
    final String rewardLabel = (claimItem['reward_label'] ?? '').toString().trim();
    if (rewardLabel.contains('•')) {
      final List<String> parts = rewardLabel
          .split('•')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      for (int i = parts.length - 1; i >= 1; i--) {
        final String candidate = parts[i];
        if (isMeaningfulTournamentTitle(candidate)) {
          if (tIdLower.isNotEmpty) _tournamentTitleCache[tIdLower] = candidate;
          return candidate;
        }
      }
    }

    // 4. Parse from admin_note if present ("🏆 Tournament: <Title>")
    final String adminNote = (claimItem['admin_note'] ?? '').toString().trim();
    if (adminNote.isNotEmpty) {
      final RegExpMatch? m =
          RegExp(r'Tournament:\s*(.+)$', caseSensitive: false)
              .firstMatch(adminNote);
      final String extracted = (m?.group(1) ?? '').trim();
      if (isMeaningfulTournamentTitle(extracted)) {
        if (tIdLower.isNotEmpty) _tournamentTitleCache[tIdLower] = extracted;
        return extracted;
      }
    }

    // 5. Check cached active matches (`tourn_<tId>_<teamUuid>` or `tourn_win_<tId>_<teamUuid>`)
    if (tIdLower.isNotEmpty) {
      for (final am in SupabaseService.cachedActiveMatches) {
        final String note = (am['admin_note'] ?? '').toString().trim();
        if (note.toLowerCase().contains('tournament:')) {
          final String amId = (am['id'] ?? '').toString().trim().toLowerCase();
          final String teamId =
              (claimItem['team_id'] ?? '').toString().trim();
          final String teamUuid =
              teamId.isNotEmpty ? SupabaseService.toUuid(teamId) : '';
          final String expectedId1 = teamUuid.isNotEmpty
              ? SupabaseService.toUuid('tourn_${tId}_$teamUuid').toLowerCase()
              : '';
          final String expectedId2 = teamUuid.isNotEmpty
              ? SupabaseService.toUuid('tourn_win_${tId}_$teamUuid')
                  .toLowerCase()
              : '';
          if ((expectedId1.isNotEmpty && amId == expectedId1) ||
              (expectedId2.isNotEmpty && amId == expectedId2)) {
            final String extracted = note
                .replaceFirst(
                    RegExp(r'^.*Tournament:\s*', caseSensitive: false), '')
                .trim();
            if (isMeaningfulTournamentTitle(extracted)) {
              _tournamentTitleCache[tIdLower] = extracted;
              return extracted;
            }
          }
        }
      }
    }

    // 6. Trigger a one-time background lookup on `public.tournaments` by ID if not yet fetched
    if (tIdLower.isNotEmpty &&
        !tIdLower.contains('_w') &&
        !_inFlightTournamentTitleLookups.contains(tIdLower) &&
        !_tournamentTitleCache.containsKey(tIdLower)) {
      _inFlightTournamentTitleLookups.add(tIdLower);
      SupabaseService.client
          .from('tournaments')
          .select('id, title')
          .eq('id', tId)
          .maybeSingle()
          .then((row) {
        final String fetched =
            (row?['title'] ?? '').toString().trim();
        _tournamentTitleCache[tIdLower] =
            isMeaningfulTournamentTitle(fetched) ? fetched : '';
        if (mounted && _tournamentTitleCache[tIdLower]!.isNotEmpty) {
          setState(() {});
        }
      }).catchError((_) {
        _tournamentTitleCache[tIdLower] = '';
      });
    }

    return '';
  }

  Future<void> _copyToClipboard(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label copied: $text'),
        backgroundColor: GamerTheme.neonGreen,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<Map<String, dynamic>> _getOrCreateTeamStatsFuture(TeamModel team) {
    final cached = _teamService.getCachedTeamWeeklyStats(team.id);
    if (_teamWeeklyStatsFuture == null || _cachedStatsTeamId != team.id) {
      _cachedStatsTeamId = team.id;
      _teamWeeklyStatsFuture = _teamService.getTeamWeeklyCoinStats(team);
    } else if (cached != null) {
      return Future.value(cached);
    }
    return _teamWeeklyStatsFuture!;
  }

  Future<List<Map<String, dynamic>>> _getOrCreateGameLeaderboardFuture(String game) {
    return _gameLeaderboardFutures.putIfAbsent(
      game,
      () => _teamService.getGameWeeklyLeaderboard(game),
    );
  }

  Future<void> _initWalletAndTeamData() async {
    if (_userId.isEmpty) {
      try {
        final fetchedUid = await SupabaseService.getCurrentUserId();
        if (fetchedUid != null && fetchedUid.trim().isNotEmpty) {
          _resolvedUserId = fetchedUid.trim();
          _initStreams();
          await _refreshEarnSchedules();
        }
      } catch (_) {}
    }

    if (_userId.isNotEmpty) {
      _walletService.getOrCreateWallet(_userId);
      await _loadUserTeams();
    } else {
      if (mounted) setState(() => _isLoadingTeams = false);
    }
    // Check and distribute concluded weekly cycle #1 team rewards per game
    await _teamService.checkAndDistributeWeeklyGameRewards();
  }

  Future<void> _loadUserTeams() async {
    final uid = _userId;
    if (uid.isEmpty) {
      if (mounted) {
        setState(() {
          _userTeams = [];
          _isLoadingTeams = false;
        });
      }
      return;
    }
    try {
      final teams = await _teamService.getUserTeams(uid);
      if (teams.isNotEmpty) {
        final bool hasValidSelected = _selectedContributeTeamId != null &&
            teams.any((t) => t.id == _selectedContributeTeamId);
        final primary = hasValidSelected
            ? teams.firstWhere((t) => t.id == _selectedContributeTeamId)
            : teams.first;
        _selectedContributeTeamId = primary.id;
        final stats = _teamService.getCachedTeamWeeklyStats(primary.id) ??
            await _teamService.getTeamWeeklyCoinStats(primary);
        _cachedStatsTeamId = primary.id;
        _teamWeeklyStatsFuture = Future.value(stats);
      }
      if (mounted) {
        setState(() {
          _userTeams = teams;
          _isLoadingTeams = false;
          _syncSelectedGameTabsWithWinsAndTeams(
            teams,
            SupabaseService.cachedRewardClaims,
          );
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingTeams = false);
    }
  }

  void _switchToWalletPage(int index) {
    if (_currentWalletPage != index) {
      setState(() => _currentWalletPage = index);
    }
    NativeAdPreloadPool.instance.warmUp();
    if (_walletPageController.hasClients) {
      _walletPageController.animateToPage(
        index,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _onTeamWalletChanged() {
    if (!mounted || _isContributingCoins) return;
    setState(() {
      _gameLeaderboardFutures.clear();
      _cachedStatsTeamId = null;
      _teamWeeklyStatsFuture = null;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scheduleService.removeListener(_onEarnScheduleChanged);
    TeamService.teamWalletRefreshTick.removeListener(_onTeamWalletChanged);
    _earnCountdownTimer?.cancel();
    _adWatchSafetyTimer?.cancel();
    _customContributionCtrl.dispose();
    _walletPageController.dispose();
    super.dispose();
  }

  Future<void> _watchAdFor25Coins() async {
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
        actionTitle: 'Watch Ad (+25 Coins)',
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
          await _loadUserTeams();
          if (mounted) {
            setState(() {
              _isWatchingAd = false;
              _adScheduleState = updatedAdState;
            });
            _triggerWalletCoinFlight(
              sourceKey: _watchAdButtonKey,
              rewardAmount: CoinEarningScheduleService.coinsPerRewardedAd,
            );
            final bool hasTeam = _userTeams.isNotEmpty;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  hasTeam
                      ? '🎉 +25 G-Coins added (${updatedAdState.adsWatchedToday}/${updatedAdState.maxDailyAds} today)! Choose how many to contribute to your Team Profile below.'
                      : '🎉 +25 G-Coins safely saved in your Personal Wallet (${updatedAdState.adsWatchedToday}/${updatedAdState.maxDailyAds} today)!',
                  style: const TextStyle(
                    color: Colors.black,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                backgroundColor: GamerTheme.neonGreen,
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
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
            content: Text('Ad failed to load: $e'),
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
      if (result.success) {
        await _loadUserTeams();
      }
      if (mounted) {
        setState(() {
          _isClaimingDaily = false;
          _dailyCheckInState = updatedStreak;
          if (!result.success) {
            _pendingVisualCoins = 0;
          }
        });
        if (result.success) {
          _triggerWalletCoinFlight(
            sourceKey: _dailyButtonKey,
            rewardAmount: result.coinsAwarded,
          );
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.success
                  ? (_userTeams.isNotEmpty
                      ? '🎁 Day ${result.dayNumber} check-in! +${result.coinsAwarded} G-Coins added to your Personal Wallet.'
                      : '🎁 Day ${result.dayNumber} check-in! +${result.coinsAwarded} G-Coins safely saved in your Personal Wallet!')
                  : ('daily_bonus_already_claimed'.tr() != 'daily_bonus_already_claimed'
                      ? 'daily_bonus_already_claimed'.tr()
                      : 'Already claimed today! Come back tomorrow.'),
              style: const TextStyle(
                color: Colors.black,
                fontWeight: FontWeight.bold,
              ),
            ),
            backgroundColor:
                result.success ? GamerTheme.neonGreen : GamerTheme.accentOrange,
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
            content: Text('Error: $e'),
            backgroundColor: GamerTheme.redAccent,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _handleContributeToTeam({
    required TeamModel team,
    required CoinWallet wallet,
    required int amount,
  }) async {
    if (_isContributingCoins) return;
    FocusScope.of(context).unfocus();

    if (amount < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter a valid contribution amount (0 or higher).'),
          backgroundColor: Color(0xFFFF4655),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    if (amount > wallet.coins) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Insufficient Personal Wallet balance! Available: ${NumberFormat('#,###').format(wallet.coins)} G-Coins.',
          ),
          backgroundColor: const Color(0xFFFF4655),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    setState(() => _isContributingCoins = true);
    try {
      final res = await _teamService
          .contributePersonalCoinsToTeam(
            userId: _userId,
            team: team,
            amount: amount,
          )
          .timeout(
            const Duration(seconds: 15),
            onTimeout: () => <String, dynamic>{
              'success': false,
              'contributed': 0,
              'message':
                  'Team Wallet transfer timed out while contacting the server. Please pull to refresh and check your balance before retrying.',
            },
          );

      final bool ok = res['success'] == true;
      if (ok) {
        _selectedContributeTeamId = team.id;
        _gameLeaderboardFutures.clear();
        _cachedStatsTeamId = team.id;
        final Map<String, dynamic>? verifiedStats = res['stats'] is Map
            ? Map<String, dynamic>.from(res['stats'] as Map)
            : _teamService.getCachedTeamWeeklyStats(team.id);
        _teamWeeklyStatsFuture = verifiedStats != null
            ? Future.value(verifiedStats)
            : _teamService.getTeamWeeklyCoinStats(team);
      }

      if (mounted) {
        if (ok && amount > 0) {
          _customContributionCtrl.clear();
          _selectedContributionMode = 'custom';
        }
        setState(() {
          _isContributingCoins = false;
        });
        final String msg = (res['message'] ??
                (ok
                    ? 'Contribution processed.'
                    : 'Could not transfer coins to Team Wallet.'))
            .toString();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              msg,
              style: TextStyle(
                color: ok ? Colors.black : Colors.white,
                fontWeight: FontWeight.w800,
              ),
            ),
            backgroundColor: ok ? GamerTheme.neonGreen : const Color(0xFFFF4655),
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: ok ? 4 : 5),
          ),
        );
      }

      if (ok) {
        // Refresh full team list & personal wallet stream cleanly in background
        Future<void>(() async {
          try {
            await _loadUserTeams();
            if (mounted) {
              setState(() {
                _gameLeaderboardFutures.clear();
                final latestCached = _teamService.getCachedTeamWeeklyStats(team.id);
                _cachedStatsTeamId = team.id;
                _teamWeeklyStatsFuture = latestCached != null
                    ? Future.value(latestCached)
                    : _teamService.getTeamWeeklyCoinStats(team);
              });
            }
          } catch (_) {}
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isContributingCoins = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Team Wallet transfer failed: $e',
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            backgroundColor: const Color(0xFFFF4655),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } finally {
      if (mounted && _isContributingCoins) {
        setState(() => _isContributingCoins = false);
      }
    }
  }

  Future<void> _refreshWallet() async {
    if (_userId.isNotEmpty) {
      _gameLeaderboardFutures.clear();
      _cachedStatsTeamId = null;
      _teamWeeklyStatsFuture = null;
      await _walletService.getOrCreateWallet(_userId);
      await _loadUserTeams();
      await _teamService.checkAndDistributeWeeklyGameRewards();
      await CoinWalletService.recalculateCoins(_userId);
      MilestoneRewardsService.invalidateProgressCache(_userId);
      TournamentPayoutService.invalidateCache(_userId);
    }
  }

  void _showWinnerOnlyRedemptionDialog({
    required String gameName,
    required bool hasTeam,
    int? currentRank,
    String? activeTeamName,
  }) {
    final bool isDark = ThemeService.isDarkMode;
    final Color noteTextColor = isDark ? Colors.white : const Color(0xFF000000);
    final Color goldTextColor = isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E);
    final currencyLabel = TeamService.getGameCurrencyLabel(gameName);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: isDark ? const Color(0xFFFFB800) : const Color(0xFFD97706),
            width: 1.4,
          ),
        ),
        title: Row(
          children: [
            Icon(
              hasTeam ? Icons.lock_clock_rounded : Icons.groups_rounded,
              color: goldTextColor,
              size: 26,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                hasTeam
                    ? 'Unlocks at Week End (Monday) for #1 Team'
                    : 'Active Team & Rank #1 at Week End Required',
                style: TextStyle(
                  color: noteTextColor,
                  fontWeight: FontWeight.w900,
                  fontSize: 15,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          hasTeam
              ? 'Note: Weekly game-currency reward redemption (${NumberFormat('#,###').format(TeamService.weeklyGameRewardPkr)} PKR equivalent in $currencyLabel, divided equally among up to 4 active members) remains locked during the active weekly cycle and unlocks strictly at the end of the week (Monday claim window) for members of the Rank #1 team in $gameName.\n\n'
                  'Your team (${activeTeamName ?? 'Active Team'}) is currently Rank #${currentRank ?? '-'} in the active $gameName cycle. Contribute G-Coins from your Personal Wallet to help your team finish at Rank #1 by week\'s end! All personal G-Coins in your Personal Wallet remain 100% safe across weekly resets.'
              : 'Note: Weekly game-currency reward redemption (${NumberFormat('#,###').format(TeamService.weeklyGameRewardPkr)} PKR equivalent in $currencyLabel, divided equally among up to 4 active members) unlocks strictly at the end of the weekly cycle (Monday claim window) for members of the Rank #1 team in $gameName.\n\n'
                  'All G-Coins in your Personal Wallet remain 100% safe in your balance and history. Join or create a 4-member Free Fire or PUBG team and contribute coins to compete for Rank #1!',
          style: TextStyle(
            color: noteTextColor,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            height: 1.45,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'Got It',
              style: TextStyle(
                color: noteTextColor,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: GamerTheme.neonGreen,
              foregroundColor: Colors.black,
              iconColor: Colors.black,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            icon: Icon(
              hasTeam ? Icons.leaderboard_rounded : Icons.shield_rounded,
              size: 16,
              color: Colors.black,
            ),
            label: Text(
              hasTeam ? 'View Weekly Leaderboard' : 'Join / Create Team',
              style: const TextStyle(
                color: Colors.black,
                fontWeight: FontWeight.w900,
                fontSize: 12.5,
              ),
            ),
            onPressed: () {
              Navigator.pop(ctx);
              if (hasTeam) {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const LeaderboardScreen()),
                ).then((_) => _loadUserTeams());
              } else {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const TeamsScreen()),
                ).then((_) => _loadUserTeams());
              }
            },
          ),
        ],
      ),
    );
  }

  /// Delegates winner team reward redemption to _redeemPack with locked profile UID
  Future<void> _handleRedeemItem(
    String gameName,
    String packTitle,
    int cost,
    CoinWallet wallet,
    List<TeamModel> activeTeams,
  ) =>
      _redeemPack(gameName, packTitle, cost, wallet, activeTeams);

  Future<void> _redeemPack(
    String gameName,
    String packTitle,
    int cost,
    CoinWallet wallet,
    List<TeamModel> activeTeams,
  ) async {
    // 1. Must belong to an active team
    if (activeTeams.isEmpty) {
      _showWinnerOnlyRedemptionDialog(
        gameName: gameName,
        hasTeam: false,
      );
      return;
    }

    // 2. Find user's team matching this game (or fallback to user's team if an unclaimed claim exists for this game)
    final String requestedNormGame = TeamService.normalizeGame(gameName);
    TeamModel? matchingTeam;
    for (final t in activeTeams) {
      if (TeamService.isSameNormalizedGame(t.game, requestedNormGame)) {
        matchingTeam = t;
        break;
      }
    }
    if (matchingTeam == null) {
      _showWinnerOnlyRedemptionDialog(
        gameName: gameName,
        hasTeam: false,
      );
      return;
    }
    final activeTeam = matchingTeam;
    const bool matchesSelectedGame = true;

    final stats = _teamService.getCachedTeamWeeklyStats(activeTeam.id) ??
        await _teamService.getTeamWeeklyCoinStats(activeTeam);
    final int weeklyRank = (stats['weeklyRank'] as num?)?.toInt() ??
        (activeTeam.weeklyRank > 0 ? activeTeam.weeklyRank : 2);
    final bool isClaimEligible =
        matchesSelectedGame &&
            TeamService.isWeeklyClaimWindowOpen() &&
            TeamService.isUserStrictMemberOfTeam(activeTeam, _userId) &&
            (stats['isClaimEligible'] == true);

    final int memberCount = activeTeam.memberCount.clamp(1, TeamModel.maxMembers);
    final int equalPkrShare = TeamService.getEqualPkrShare(memberCount);
    final String currencyLabel = TeamService.getGameCurrencyLabel(gameName);
    final String weekLabel = TeamService.getWeekRangeLabel();
    final String weekKey = TeamService.getWeekCycleKey();
    final String concludedWeekKey = TeamService.getConcludedWeekKey();
    final String concludedWeekLabel = TeamService.getConcludedWeekRangeLabel();
    final String normalizedGameKey = _normalizeGameNameForClaim(gameName);
    final String consistentRewardLabel = _getConsistentRewardLabel(gameName, equalPkrShare);
    final String targetClaimWeekKey = concludedWeekKey;
    final String targetClaimWeekLabel = concludedWeekLabel;

    final String cleanUid = _userId.trim();
    final String dialogLockKey = '${cleanUid.toLowerCase()}|$normalizedGameKey';
    if (CoinWalletScreen._inFlightClaimDialogLocks.contains(dialogLockKey)) {
      return;
    }
    CoinWalletScreen._inFlightClaimDialogLocks.add(dialogLockKey);

    try {
      // Check public.reward_claims in Supabase for any unclaimed rewards OR existing redeemed/delivered claims
      Map<String, dynamic>? targetUnclaimedClaim;
      Map<String, dynamic>? existingRedeemedClaim;
      try {
        final String cleanUuid = cleanUid.isNotEmpty ? SupabaseService.toUuid(cleanUid) : '';
        final List<Map<String, dynamic>> candidateRows = [];
        try {
          final rows = await SupabaseService.client
              .from('reward_claims')
              .select()
              .order('created_at', ascending: false)
              .limit(120);
          for (final r in rows) {
            candidateRows.add(Map<String, dynamic>.from(r));
          }
        } catch (_) {}
        for (final cached in SupabaseService.cachedRewardClaims) {
          candidateRows.add(Map<String, dynamic>.from(cached));
        }

        final Map<String, dynamic> preCycleEval =
            TeamService.evaluateTeamRewardCycleReset(
          team: activeTeam,
          allClaims: candidateRows,
          weekKey: weekKey,
        );
        final bool isCycleResetComplete = preCycleEval['isResetComplete'] == true;
        final String activeCycleWeekFromEval =
            (preCycleEval['activeCycleWeekKey'] ?? '').toString().trim();

        final Set<String> redeemedExactWeeks = {};
        for (final row in candidateRows) {
          if (TeamService.isWinProofSubmissionRow(row) ||
              TeamService.isTournamentRewardClaimRow(row)) {
            continue;
          }
          final String rowUid = (row['user_id'] ?? '').toString().trim();
          final String rowUuid = rowUid.isNotEmpty ? SupabaseService.toUuid(rowUid) : '';
          final bool uidMatch = rowUid == cleanUid ||
              rowUid.toLowerCase() == cleanUid.toLowerCase() ||
              (cleanUuid.isNotEmpty && rowUuid.toLowerCase() == cleanUuid.toLowerCase());
          if (!uidMatch) continue;
          final String rNormGame = TeamService.resolveClaimOrTournamentGame(
            row,
            team: activeTeam,
            userTeams: activeTeams,
            fallback: requestedNormGame,
          );
          if (rNormGame != requestedNormGame) continue;
          if (TeamService.isRedeemedOrSubmittedClaim(row)) {
            final String rWeek = (row['week_key'] ?? '').toString().trim();
            final String baseWeek = rWeek.split('_r').first.trim();
            if (rWeek.isNotEmpty) {
              redeemedExactWeeks.add(rWeek);
            }
            if (baseWeek.isNotEmpty) {
              redeemedExactWeeks.add(baseWeek);
            }
          }
        }

        for (final row in candidateRows) {
          if (TeamService.isWinProofSubmissionRow(row) ||
              TeamService.isTournamentRewardClaimRow(row)) {
            continue;
          }
          final String rowUid = (row['user_id'] ?? '').toString().trim();
          final String rowUuid = rowUid.isNotEmpty ? SupabaseService.toUuid(rowUid) : '';
          final bool uidMatch = rowUid == cleanUid ||
              rowUid.toLowerCase() == cleanUid.toLowerCase() ||
              (cleanUuid.isNotEmpty && rowUuid.toLowerCase() == cleanUuid.toLowerCase());
          if (!uidMatch) continue;
          final String rNormGame = TeamService.resolveClaimOrTournamentGame(
            row,
            team: activeTeam,
            userTeams: activeTeams,
            fallback: requestedNormGame,
          );
          if (rNormGame != requestedNormGame) continue;
          if (TeamService.isWeeklyClaimWindowOpen() &&
              TeamService.isUnclaimedRewardClaim(row)) {
            final String rWeek = (row['week_key'] ?? '').toString().trim();
            final String baseWeek = rWeek.split('_r').first.trim();
            if (baseWeek != concludedWeekKey ||
                !TeamService.isConcludedWeeklyCycleKey(baseWeek)) {
              continue;
            }
            if (!TeamService.claimStrictlyMatchesTeam(row, activeTeam)) {
              continue;
            }
            if (!redeemedExactWeeks.contains(rWeek) &&
                !redeemedExactWeeks.contains(baseWeek)) {
              targetUnclaimedClaim = row;
              break;
            }
          }
        }

        if (targetUnclaimedClaim == null) {
          for (final row in candidateRows) {
            if (TeamService.isWinProofSubmissionRow(row) ||
                TeamService.isTournamentRewardClaimRow(row)) {
              continue;
            }
            final String rowUid = (row['user_id'] ?? '').toString().trim();
            final String rowUuid = rowUid.isNotEmpty ? SupabaseService.toUuid(rowUid) : '';
            final bool uidMatch = rowUid == cleanUid ||
                rowUid.toLowerCase() == cleanUid.toLowerCase() ||
                (cleanUuid.isNotEmpty && rowUuid.toLowerCase() == cleanUuid.toLowerCase());
            if (!uidMatch) continue;
            final String rNormGame = TeamService.resolveClaimOrTournamentGame(
              row,
              team: activeTeam,
              userTeams: activeTeams,
              fallback: requestedNormGame,
            );
            if (rNormGame != requestedNormGame) continue;
            if (!TeamService.isRedeemedOrSubmittedClaim(row)) continue;
            final String rWeek = (row['week_key'] ?? '').toString().trim();
            if (rWeek.isEmpty || rWeek.toLowerCase().startsWith('tourn_')) continue;
            final bool matchesTargetWeek = rWeek == targetClaimWeekKey ||
                rWeek.startsWith('${targetClaimWeekKey}_r');
            final bool matchesCurrentOrConcluded = matchesTargetWeek ||
                rWeek == weekKey ||
                rWeek.startsWith('${weekKey}_r') ||
                (concludedWeekKey.isNotEmpty &&
                    (rWeek == concludedWeekKey || rWeek.startsWith('${concludedWeekKey}_r')));
            if (!matchesCurrentOrConcluded) continue;
            final String rStatus = (row['status'] ?? 'pending').toString().trim().toLowerCase();
            if (rStatus == 'delivered' &&
                (TeamService.isDeliveredClaimExpired24h(row) ||
                    (isCycleResetComplete && rWeek != activeCycleWeekFromEval))) {
              continue;
            }
            existingRedeemedClaim = row;
            break;
          }
        }
      } catch (_) {}

    final bool isDark = ThemeService.isDarkMode;
    final Color goldTextColor = isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E);
    final Color greenTextColor = isDark ? GamerTheme.neonGreen : const Color(0xFF065F46);
    final Color amberTextColor = isDark ? const Color(0xFFFFB800) : const Color(0xFFB45309);
    final Color strongBodyTextColor = isDark ? Colors.white : const Color(0xFF000000);

    if (targetUnclaimedClaim == null && existingRedeemedClaim != null) {
      final existingClaim = existingRedeemedClaim;
      SupabaseService.upsertCachedRewardClaim(existingClaim);
      if (!mounted) return;
      final String existingCode = (existingClaim['claim_code'] ?? '#RW').toString();
      final String existingUid = (existingClaim['player_uid'] ?? 'N/A').toString();
      final String existingIgn = (existingClaim['player_ign'] ?? '').toString();
      final String existingTeam =
          (existingClaim['team_name'] ?? '${activeTeam.name} [${activeTeam.tag}]').toString();
      final int existingShare =
          (existingClaim['share_amount_pkr'] as num?)?.toInt() ?? equalPkrShare;
      final String existingStatus =
          (existingClaim['status'] ?? 'pending').toString().toLowerCase();
      final bool isDelivered = existingStatus == 'delivered';
      final String existingProofUrl =
          (existingClaim['proof_image_url'] ?? '').toString().trim();

      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: ThemeService.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: isDelivered
                  ? (isDark ? GamerTheme.neonGreen : const Color(0xFF059669))
                  : (isDark ? const Color(0xFFFFB800) : const Color(0xFFD97706)),
              width: 1.4,
            ),
          ),
          title: Row(
            children: [
              Icon(
                isDelivered ? Icons.verified_rounded : Icons.check_circle_rounded,
                color: isDelivered ? greenTextColor : amberTextColor,
                size: 24,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isDelivered
                      ? 'Reward Already Delivered! 🎉'
                      : 'Claim Done ✅ (Weekly #1 Claim Submitted)',
                  style: TextStyle(
                    color: strongBodyTextColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 15,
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
                  'Note: A weekly #1 reward claim has already been submitted for your account in $gameName. Duplicate claims are not allowed.',
                  style: TextStyle(
                    color: strongBodyTextColor,
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: ThemeService.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: Text(
                              'Claim ID: $existingCode',
                              style: TextStyle(
                                color: goldTextColor,
                                fontWeight: FontWeight.w900,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          InkWell(
                            onTap: () => _copyToClipboard(existingCode, 'Claim ID'),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.copy_rounded, size: 13, color: greenTextColor),
                                const SizedBox(width: 3),
                                Text(
                                  'Copy',
                                  style: TextStyle(
                                    color: greenTextColor,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        'Game UID: $existingUid${existingIgn.isNotEmpty ? ' ($existingIgn)' : ''}',
                        style: TextStyle(
                          color: greenTextColor,
                          fontWeight: FontWeight.w900,
                          fontSize: 12.2,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Team Name: $existingTeam',
                        style: TextStyle(
                          color: strongBodyTextColor,
                          fontWeight: FontWeight.w800,
                          fontSize: 11.8,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          RewardCurrencyIcon.fromGameOrText(gameName, size: 15),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Your Share: $consistentRewardLabel',
                              style: TextStyle(
                                color: goldTextColor,
                                fontWeight: FontWeight.w900,
                                fontSize: 11.8,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Total Team Prize: ${NumberFormat('#,###').format(TeamService.weeklyGameRewardPkr)} PKR (Equal Share: ${NumberFormat('#,###').format(existingShare)} PKR)',
                        style: TextStyle(
                          color: strongBodyTextColor,
                          fontWeight: FontWeight.w700,
                          fontSize: 11.5,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: isDelivered
                              ? (isDark ? GamerTheme.neonGreen.withOpacity(0.14) : const Color(0xFFD1FAE5))
                              : (isDark ? const Color(0xFFFFB800).withOpacity(0.14) : const Color(0xFFFEF3C7)),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isDelivered
                                ? (isDark ? GamerTheme.neonGreen.withOpacity(0.5) : const Color(0xFF059669))
                                : (isDark ? const Color(0xFFFFB800).withOpacity(0.5) : const Color(0xFFD97706)),
                          ),
                        ),
                        child: Text(
                          isDelivered
                              ? '✅ Status: Claim Done (Delivered — آپ کا ریوارڈ بھیج دیا گیا ہے)'
                              : '✅ Status: Claim Done — Your reward will be delivered within 4 hours (under 4 hrs)',
                          style: TextStyle(
                            color: isDelivered ? greenTextColor : amberTextColor,
                            fontWeight: FontWeight.w900,
                            fontSize: 11.5,
                            height: 1.35,
                          ),
                        ),
                      ),
                      if (existingProofUrl.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        _buildDeliveryProofThumbnail(
                          imageUrl: existingProofUrl,
                          claimCode: existingCode,
                          playerUid: existingUid,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: GamerTheme.neonGreen,
                foregroundColor: Colors.black,
              ),
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK', style: TextStyle(color: Colors.black, fontWeight: FontWeight.w900)),
            ),
          ],
        ),
      );
      return;
    }

      final Map<String, dynamic> teamCycleEval =
          TeamService.evaluateTeamRewardCycleReset(
        team: activeTeam,
        allClaims: SupabaseService.cachedRewardClaims,
        weekKey: weekKey,
      );
      final String activeTeamCycleWeekKey =
          (teamCycleEval['activeCycleWeekKey'] ?? '').toString().trim();
      final bool isWeeklyWindowOpen = TeamService.isWeeklyClaimWindowOpen();
      final bool isStrictTeamMember =
          TeamService.isUserStrictMemberOfTeam(activeTeam, cleanUid);
      final bool hasActiveTeamRewardCycle = matchesSelectedGame &&
          isWeeklyWindowOpen &&
          isStrictTeamMember &&
          (teamCycleEval['hasActiveTeamRewardCycle'] == true) &&
          activeTeamCycleWeekKey == concludedWeekKey &&
          TeamService.isConcludedWeeklyCycleKey(activeTeamCycleWeekKey);

      final bool effectiveClaimEligible = isWeeklyWindowOpen &&
          isStrictTeamMember &&
          (targetUnclaimedClaim != null ||
              isClaimEligible ||
              hasActiveTeamRewardCycle);
      if (!effectiveClaimEligible) {
        _showWinnerOnlyRedemptionDialog(
          gameName: gameName,
          hasTeam: true,
          currentRank: matchesSelectedGame ? weeklyRank : null,
          activeTeamName: '${activeTeam.name} [${activeTeam.tag}] (${activeTeam.game})',
        );
        return;
      }

      final String activeRedeemWeekKey = targetUnclaimedClaim != null &&
              (targetUnclaimedClaim['week_key'] ?? '').toString().trim().isNotEmpty
          ? (targetUnclaimedClaim['week_key']).toString().trim()
          : concludedWeekKey;

      final Map<String, dynamic> preWeeklyElig =
          await TeamService.verifyWeeklyRewardClaimEligibility(
        team: activeTeam,
        userId: cleanUid,
        weekKey: activeRedeemWeekKey,
        gameName: gameName,
      );
      if (preWeeklyElig['eligible'] != true) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                (preWeeklyElig['reason'] ??
                        'Weekly #1 rewards unlock only after the weekly cycle ends (Monday UTC) for the verified Rank #1 team.')
                    .toString(),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                ),
              ),
              backgroundColor: const Color(0xFFB45309),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }
      final int activeRedeemSharePkr = targetUnclaimedClaim != null
          ? ((targetUnclaimedClaim['share_amount_pkr'] as num?)?.toInt() ?? equalPkrShare)
          : equalPkrShare;
      final String rawPackLabel = targetUnclaimedClaim != null
          ? (targetUnclaimedClaim['reward_label'] ?? '').toString().trim()
          : '';
      final bool packLabelMatchesCurrency = requestedNormGame == 'pubg'
          ? (rawPackLabel.toLowerCase().contains('uc') &&
              !rawPackLabel.toLowerCase().contains('diamond'))
          : (rawPackLabel.toLowerCase().contains('diamond') &&
              !rawPackLabel.toLowerCase().contains('uc'));
      final String activeRedeemRewardLabel =
          (rawPackLabel.isNotEmpty && packLabelMatchesCurrency)
              ? rawPackLabel
              : _getConsistentRewardLabel(gameName, activeRedeemSharePkr);

      final prefs = await SharedPreferences.getInstance();
    final identity = await CoinWalletScreen.resolveLockedProfileGameIdentity(
      userId: _userId,
      gameName: gameName,
    );
    final String lockedGameUid = identity['gameUid'] ?? '';
    final String defaultGameIgn = identity['gameIgn'] ?? '';
    final uidController = TextEditingController(text: lockedGameUid);
    final ignController = TextEditingController(text: defaultGameIgn);

    if (!mounted) return;
    final Map<String, String>? claimData = await showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: isDark ? GamerTheme.neonGreen.withOpacity(0.6) : const Color(0xFF059669),
            width: 1.3,
          ),
        ),
        title: Row(
          children: [
            Icon(Icons.emoji_events_rounded, color: goldTextColor, size: 24),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Claim #1 Team Weekly Reward',
                style: TextStyle(
                  color: strongBodyTextColor,
                  fontWeight: FontWeight.w900,
                  fontSize: 15.5,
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
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isDark ? const Color(0xFFFFD700).withOpacity(0.4) : const Color(0xFFD97706),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        RewardCurrencyIcon.fromGameOrText(gameName, size: 16),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Reward: ${activeRedeemRewardLabel.replaceAll('(', '• ').replaceAll(')', '')} ($gameName)',
                            style: TextStyle(
                              color: strongBodyTextColor,
                              fontWeight: FontWeight.w900,
                              fontSize: 12.8,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '🥇 Rank #1 Team: ${activeTeam.name} [${activeTeam.tag}] ($memberCount/${TeamModel.maxMembers} active members)',
                      style: TextStyle(
                        color: goldTextColor,
                        fontWeight: FontWeight.w800,
                        fontSize: 11.5,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '💰 Your Current Share: ${NumberFormat('#,###').format(activeRedeemSharePkr)} PKR Equivalent in $currencyLabel',
                      style: TextStyle(
                        color: greenTextColor,
                        fontWeight: FontWeight.w800,
                        fontSize: 11.5,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '🏆 Total Team Prize: ${NumberFormat('#,###').format(TeamService.weeklyGameRewardPkr)} PKR (Week: $activeRedeemWeekKey)',
                      style: TextStyle(
                        color: strongBodyTextColor,
                        fontWeight: FontWeight.w700,
                        fontSize: 11.2,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Note: Your $gameName Player UID is automatically loaded from your Gamer Profile and locked for security:',
                style: TextStyle(
                  color: strongBodyTextColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: uidController,
                readOnly: true,
                enableInteractiveSelection: false,
                style: TextStyle(
                  color: greenTextColor,
                  fontWeight: FontWeight.w900,
                  fontSize: 13.5,
                ),
                decoration: InputDecoration(
                  labelText: '$gameName Player UID',
                  prefixIcon: Icon(Icons.lock_rounded, color: greenTextColor, size: 18),
                  suffixIcon: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Chip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      backgroundColor: isDark
                          ? GamerTheme.neonGreen.withOpacity(0.16)
                          : const Color(0xFFD1FAE5),
                      side: BorderSide(
                        color: isDark ? GamerTheme.neonGreen.withOpacity(0.45) : const Color(0xFF059669),
                      ),
                      label: Text(
                        '🔒 Locked',
                        style: TextStyle(
                          color: greenTextColor,
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ),
                  helperText: '🔒 Auto-filled from profile • Read-only',
                  helperMaxLines: 2,
                  helperStyle: TextStyle(
                    color: strongBodyTextColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                  filled: true,
                  fillColor: ThemeService.cardSecondary,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ignController,
                keyboardType: TextInputType.text,
                style: TextStyle(
                  color: strongBodyTextColor,
                  fontSize: 13,
                ),
                decoration: InputDecoration(
                  labelText: 'In-Game Name (IGN) (Optional)',
                  hintText: 'Your nickname in $gameName',
                  prefixIcon: Icon(Icons.person_rounded, color: ThemeService.textSecondary, size: 18),
                  filled: true,
                  fillColor: ThemeService.cardSecondary,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: Text('Cancel', style: TextStyle(color: strongBodyTextColor, fontWeight: FontWeight.w700)),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: GamerTheme.neonGreen,
              foregroundColor: Colors.black,
              iconColor: Colors.black,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            icon: const Icon(Icons.check_circle_outline_rounded, size: 16, color: Colors.black),
            label: const Text(
              'Submit Claim',
              style: TextStyle(color: Colors.black, fontWeight: FontWeight.w900),
            ),
            onPressed: () {
              final enteredIgn = ignController.text.trim();
              Navigator.pop(ctx, {
                'gameUid': lockedGameUid,
                'gameIgn': enteredIgn,
              });
            },
          ),
        ],
      ),
    );

    if (claimData == null) return;
    final String playerGameUid = claimData['gameUid'] ?? '';
    final String playerGameIgn = claimData['gameIgn'] ?? '';
    if (playerGameUid.isEmpty) return;

    await prefs.setString('saved_game_uid_${gameName.toLowerCase()}_$_userId', playerGameUid);
    if (playerGameIgn.isNotEmpty) {
      await prefs.setString('saved_game_ign_${gameName.toLowerCase()}_$_userId', playerGameIgn);
    }

    final String claimCode =
        '#RW-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}';
    final String ignSuffix = playerGameIgn.isNotEmpty ? ' ($playerGameIgn)' : '';
    final String fullTeamName = '${activeTeam.name} [${activeTeam.tag}]';

      final String submissionLockKey =
          '${cleanUid.toLowerCase()}|$normalizedGameKey|$activeRedeemWeekKey';
      if (CoinWalletScreen._inFlightClaimSubmissionLocks.contains(submissionLockKey)) {
        return;
      }
      CoinWalletScreen._inFlightClaimSubmissionLocks.add(submissionLockKey);

      try {
        final String? authUid = await SupabaseService.ensureAuthenticatedUserId();
        if (authUid == null || authUid.isEmpty) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Your login session expired. Please sign in again before claiming your reward.',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                ),
                backgroundColor: Color(0xFFFF4655),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }

        // Double-check duplicate pending or delivered claim right before inserting/updating public.reward_claims
        final dupRows = await SupabaseService.client
            .from('reward_claims')
            .select()
            .eq('user_id', authUid)
            .eq('game_name', normalizedGameKey)
            .order('created_at', ascending: false);
        Map<String, dynamic>? activeOrDeliveredDup;
        Map<String, dynamic>? existingUnclaimedDbRow = targetUnclaimedClaim;
        bool hasRejectedSameWeekRow = false;
        for (final rawDup in dupRows) {
          final d = Map<String, dynamic>.from(rawDup);
          final String dWeek = (d['week_key'] ?? '').toString().trim();
          if (dWeek != activeRedeemWeekKey && !dWeek.startsWith('${activeRedeemWeekKey}_r')) continue;
          final String dStatus = (d['status'] ?? 'pending').toString().trim().toLowerCase();
          if (TeamService.isRedeemedOrSubmittedClaim(d)) {
            activeOrDeliveredDup = d;
            break;
          } else if (dStatus == 'unclaimed') {
            existingUnclaimedDbRow = d;
          } else if (dStatus == 'rejected' && dWeek == activeRedeemWeekKey) {
            hasRejectedSameWeekRow = true;
          }
        }
        final bool isRedeemTournInstance =
            activeRedeemWeekKey.toLowerCase().startsWith('tourn_');
        if (isRedeemTournInstance) {
          final Map<String, dynamic> elig =
              await TeamService.verifyTournamentRewardClaimEligibility(
            activeRedeemWeekKey,
          );
          if (elig['eligible'] != true) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    (elig['reason'] ??
                            'Reward claims are only allowed for admin-enabled Reward Tournaments with uploaded Win Proof.')
                        .toString(),
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  backgroundColor: const Color(0xFFB45309),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            }
            return;
          }
        } else {
          final Map<String, dynamic> weeklyElig =
              await TeamService.verifyWeeklyRewardClaimEligibility(
            team: activeTeam,
            userId: cleanUid,
            weekKey: activeRedeemWeekKey,
            gameName: gameName,
          );
          if (weeklyElig['eligible'] != true) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    (weeklyElig['reason'] ??
                            'Weekly #1 rewards unlock only after the weekly cycle ends (Monday UTC) for the verified Rank #1 team.')
                        .toString(),
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  backgroundColor: const Color(0xFFB45309),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            }
            return;
          }
        }
        if (activeOrDeliveredDup != null) {
          SupabaseService.upsertCachedRewardClaim(activeOrDeliveredDup);
          TeamService.markUserClaimedInSession(
            userId: _userId,
            gameKey: normalizedGameKey,
            weekKeys: [activeRedeemWeekKey, weekKey],
          );
          if (mounted) setState(() {});
          if (!mounted) return;
          final String dupStatus =
              (activeOrDeliveredDup['status'] ?? 'pending').toString().toLowerCase();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                dupStatus == 'delivered'
                    ? 'Reward Delivered ✅ (${activeOrDeliveredDup['claim_code']}): Your $gameName reward has been delivered to your game account.'
                    : 'Claim Recorded ✅ (${activeOrDeliveredDup['claim_code']}): Your $gameName reward top-up is pending and will be delivered within 4 hours.',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
              ),
              backgroundColor: dupStatus == 'delivered'
                  ? const Color(0xFF047857)
                  : const Color(0xFFB45309),
              behavior: SnackBarBehavior.floating,
            ),
          );
          return;
        }

        final String effectiveWeekKey = hasRejectedSameWeekRow
            ? '${activeRedeemWeekKey}_r${DateTime.now().millisecondsSinceEpoch.toString().substring(8)}'
            : activeRedeemWeekKey;
        final String redeemedAtIso = DateTime.now().toUtc().toIso8601String();

        // 1. Update unclaimed row or insert into public.reward_claims
        final Map<String, dynamic> newClaimPayload = {
          'claim_code': claimCode,
          'user_id': authUid,
          'team_id': activeTeam.id,
          'team_name': fullTeamName,
          'week_key': effectiveWeekKey,
          'game_name': normalizedGameKey,
          'player_uid': playerGameUid,
          'player_ign': playerGameIgn,
          'reward_label': activeRedeemRewardLabel,
          'share_amount_pkr': activeRedeemSharePkr,
          'status': 'pending',
          'proof_image_url': null,
          'delivered_at': null,
          'admin_note': null,
          'created_at': redeemedAtIso,
        };
        List<dynamic> insertedRows = const [];
        try {
          final String unclaimedRowId =
              (existingUnclaimedDbRow?['id'] ?? '').toString().trim();
          final String unclaimedRowUid =
              (existingUnclaimedDbRow?['user_id'] ?? '').toString().trim();
          final bool belongsToThisUser = unclaimedRowUid.isEmpty ||
              unclaimedRowUid.toLowerCase() == authUid.toLowerCase() ||
              SupabaseService.toUuid(unclaimedRowUid).toLowerCase() ==
                  SupabaseService.toUuid(authUid).toLowerCase();
          if (unclaimedRowId.isNotEmpty && belongsToThisUser) {
            insertedRows = await SupabaseService.client
                .from('reward_claims')
                .update(newClaimPayload)
                .eq('id', unclaimedRowId)
                .eq('user_id', authUid)
                .eq('status', 'unclaimed')
                .select();
          }
          if (insertedRows.isEmpty) {
            insertedRows = await SupabaseService.client
                .from('reward_claims')
                .insert(newClaimPayload)
                .select();
          }
        } catch (insertErr) {
          final errStr = insertErr.toString().toLowerCase();
          if (errStr.contains('23505') || errStr.contains('duplicate') || errStr.contains('unique')) {
            try {
              final updatedUnclaimed = await SupabaseService.client
                  .from('reward_claims')
                  .update(newClaimPayload)
                  .eq('user_id', authUid)
                  .eq('game_name', normalizedGameKey)
                  .eq('week_key', effectiveWeekKey)
                  .eq('status', 'unclaimed')
                  .select();
              if (updatedUnclaimed.isNotEmpty) {
                insertedRows = updatedUnclaimed;
              }
            } catch (_) {}

            if (insertedRows.isEmpty) {
              try {
                final Map<String, dynamic> retryPayload = {
                  ...newClaimPayload,
                  'week_key':
                      '${activeRedeemWeekKey}_r${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}',
                };
                final retried = await SupabaseService.client
                    .from('reward_claims')
                    .insert(retryPayload)
                    .select();
                if (retried.isNotEmpty) {
                  insertedRows = retried;
                }
              } catch (_) {}
            }

            if (insertedRows.isEmpty) {
              try {
                final fallbackUpdated = await SupabaseService.client
                    .from('reward_claims')
                    .update({
                      ...newClaimPayload,
                      'delivered_at': null,
                      'proof_image_url': null,
                      'admin_note': null,
                    })
                    .eq('user_id', authUid)
                    .eq('game_name', normalizedGameKey)
                    .select();
                if (fallbackUpdated.isNotEmpty) {
                  insertedRows = fallbackUpdated;
                }
              } catch (_) {}
            }

            if (insertedRows.isEmpty) {
              final existingRows = await SupabaseService.client
                  .from('reward_claims')
                  .select()
                  .eq('user_id', authUid)
                  .eq('game_name', normalizedGameKey)
                  .order('created_at', ascending: false)
                  .limit(5);
              Map<String, dynamic>? matchedExisting;
              for (final rawRow in existingRows) {
                final r = Map<String, dynamic>.from(rawRow);
                final String rWeek = (r['week_key'] ?? '').toString().trim();
                final String rStatus = (r['status'] ?? 'pending').toString().trim().toLowerCase();
                if ((rWeek == activeRedeemWeekKey || rWeek.startsWith('${activeRedeemWeekKey}_r')) &&
                    TeamService.isRedeemedOrSubmittedClaim(r) &&
                    rStatus != 'delivered') {
                  matchedExisting = r;
                  break;
                }
              }
              if (matchedExisting != null) {
                SupabaseService.upsertCachedRewardClaim(matchedExisting);
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      'Claim ${matchedExisting['claim_code']} is already recorded for $gameName ($activeRedeemWeekKey).',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                    ),
                    backgroundColor: const Color(0xFFB45309),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
                return;
              }
            }
          } else {
            rethrow;
          }
        }
        if (insertedRows.isNotEmpty) {
          final savedMap = Map<String, dynamic>.from(insertedRows.first);
          savedMap['status'] = 'pending';
          savedMap['proof_image_url'] = null;
          savedMap['delivery_proof_url'] = null;
          savedMap['delivered_at'] = null;
          savedMap['redeemed_at'] = redeemedAtIso;
          SupabaseService.upsertCachedRewardClaim(savedMap);
          unawaited(WeeklyClaimTrackerService.recordClaimSubmitted(savedMap));
        } else {
          final fallbackSaved = <String, dynamic>{
            if (existingUnclaimedDbRow != null) ...existingUnclaimedDbRow,
            ...newClaimPayload,
            'status': 'pending',
            'proof_image_url': null,
            'delivery_proof_url': null,
            'delivered_at': null,
            'redeemed_at': redeemedAtIso,
            'created_at': DateTime.now().toUtc().toIso8601String(),
          };
          SupabaseService.upsertCachedRewardClaim(fallbackSaved);
          unawaited(WeeklyClaimTrackerService.recordClaimSubmitted(fallbackSaved));
        }

        TeamService.markUserClaimedInSession(
          userId: _userId,
          gameKey: gameName,
          weekKeys: [
            activeRedeemWeekKey,
            TeamService.getWeekCycleKey(),
            TeamService.getConcludedWeekKey(),
          ],
        );

        // Invalidate weekly stats cache so the button hides for that claimed reward
        _teamService.invalidateWeeklyCaches();
        _cachedStatsTeamId = null;
        _teamWeeklyStatsFuture = null;

      // 2. Also record in coin_transactions for wallet ledger consistency
      try {
        await CoinWalletService.updateCoins(
          userId: _userId,
          amount: 0,
          type: 'game_currency_redemption',
          title: '🎁 #1 Team Claimed $gameName - $activeRedeemRewardLabel',
          description:
              'Claim $claimCode • Game UID: $playerGameUid$ignSuffix • Your Share: $activeRedeemSharePkr PKR / 1,500 PKR Total Team Prize • Team: $fullTeamName (Week: $activeRedeemWeekKey) • Status: Claim Done (Top-up within 4 hrs)',
        );
      } catch (_) {}

      if (mounted) {
        setState(() {});
      }

      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: ThemeService.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: isDark ? GamerTheme.neonGreen : const Color(0xFF059669),
              width: 1.4,
            ),
          ),
          title: Row(
            children: [
              Icon(Icons.verified_rounded, color: greenTextColor, size: 26),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Claim Done ✅',
                  style: TextStyle(
                    color: strongBodyTextColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                  ),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Note: Your Rank #1 Team weekly reward claim has been recorded:',
                style: TextStyle(
                  color: strongBodyTextColor,
                  fontSize: 12.2,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            'Claim ID: $claimCode',
                            style: TextStyle(
                              color: goldTextColor,
                              fontWeight: FontWeight.w900,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        InkWell(
                          onTap: () => _copyToClipboard(claimCode, 'Claim ID'),
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? GamerTheme.neonGreen.withOpacity(0.15)
                                  : const Color(0xFFD1FAE5),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: isDark
                                    ? GamerTheme.neonGreen.withOpacity(0.5)
                                    : const Color(0xFF059669),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.copy_rounded, size: 12, color: greenTextColor),
                                const SizedBox(width: 4),
                                Text(
                                  'Copy',
                                  style: TextStyle(
                                    color: greenTextColor,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 10.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Game UID: $playerGameUid$ignSuffix',
                      style: TextStyle(
                        color: greenTextColor,
                        fontWeight: FontWeight.w900,
                        fontSize: 12.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Team Name: $fullTeamName ($memberCount/${TeamModel.maxMembers} members)',
                      style: TextStyle(
                        color: strongBodyTextColor,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        RewardCurrencyIcon.fromGameOrText(gameName, size: 15),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Your Share: $consistentRewardLabel',
                            style: TextStyle(
                              color: goldTextColor,
                              fontWeight: FontWeight.w900,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Total Team Prize: ${NumberFormat('#,###').format(TeamService.weeklyGameRewardPkr)} PKR ($gameName)',
                      style: TextStyle(
                        color: strongBodyTextColor,
                        fontWeight: FontWeight.w700,
                        fontSize: 11.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: isDark ? GamerTheme.neonGreen.withOpacity(0.15) : const Color(0xFFD1FAE5),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: isDark ? GamerTheme.neonGreen.withOpacity(0.5) : const Color(0xFF059669),
                        ),
                      ),
                      child: Text(
                        '✅ Status: Claim Done — Your reward will be delivered within 4 hours (Top-up under 4 hrs)',
                        style: TextStyle(
                          color: greenTextColor,
                          fontWeight: FontWeight.w900,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'You can track your live delivery status anytime in the "Coins & Redemption History" section below.',
                style: TextStyle(
                  color: strongBodyTextColor,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
            ],
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: GamerTheme.neonGreen,
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Done', style: TextStyle(color: Colors.black, fontWeight: FontWeight.w900)),
            ),
          ],
        ),
      );
      } catch (e) {
        final errStr = e.toString().toLowerCase();
        if (mounted) {
          if (errStr.contains('duplicate') || errStr.contains('23505') || errStr.contains('unique')) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'You have already submitted a weekly #1 reward claim for $gameName in week $targetClaimWeekKey.',
                ),
                backgroundColor: const Color(0xFFFFB800),
                behavior: SnackBarBehavior.floating,
              ),
            );
          } else {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Error submitting claim: $e'), backgroundColor: const Color(0xFFFF4655)),
            );
          }
        }
      } finally {
        CoinWalletScreen._inFlightClaimSubmissionLocks.remove(submissionLockKey);
      }
    } finally {
      CoinWalletScreen._inFlightClaimDialogLocks.remove(dialogLockKey);
    }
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
              icon: Icon(Icons.arrow_back_rounded, color: ThemeService.textPrimary),
              onPressed: () => Navigator.pop(context),
            ),
            title: Text(
              'G-Coins Wallet & Rewards 🪙',
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.emoji_events_rounded, color: Color(0xFFFFD700)),
                tooltip: 'Weekly Leaderboards',
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const LeaderboardScreen()),
                  );
                },
              ),
              IconButton(
                icon: const Icon(Icons.storefront_rounded, color: GamerTheme.neonGreen),
                tooltip: 'Store',
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const CoinStoreScreen()),
                  );
                },
              ),
            ],
          ),
          body: RefreshIndicator(
            color: GamerTheme.neonGreen,
            backgroundColor: ThemeService.card,
            onRefresh: _refreshWallet,
            child: StreamBuilder<CoinWallet>(
              stream: _walletStream ?? _walletService.walletStream(_userId),
              builder: (context, walletSnap) {
                final wallet = walletSnap.data ??
                    _walletService.currentWallet ??
                    CoinWallet.empty(_userId);

                return StreamBuilder<List<TeamModel>>(
                  stream: _userTeamsStream ??
                      (_userId.isNotEmpty
                          ? _teamService.getUserTeamsStream(_userId)
                          : const Stream<List<TeamModel>>.empty()),
                  builder: (context, teamsSnap) {
                    if (teamsSnap.hasData && _userId.isNotEmpty) {
                      _userTeams = teamsSnap.data!;
                      _isLoadingTeams = false;
                    }
                    final activeTeams =
                        (teamsSnap.hasData && _userId.isNotEmpty) ? teamsSnap.data! : _userTeams;
                    final bool isTeamsLoading = _isLoadingTeams;

                    return Column(
                      children: [
                        _buildWalletPageSwitcher(
                          isDark: isDark,
                          activeTeams: activeTeams,
                        ),
                        Expanded(
                          child: PageView(
                            controller: _walletPageController,
                            onPageChanged: (index) {
                              if (_currentWalletPage != index) {
                                setState(() => _currentWalletPage = index);
                              }
                              NativeAdPreloadPool.instance.warmUp();
                            },
                            children: [
                              // Page 1 (Left): G-Coins Section (Strictly G-Coins balance, A-to-Z coin earning sources, team contributions/spending, and full coin passbook)
                              _WalletKeepAlivePage(
                                key: const ValueKey('wallet_gcoins_page_keep_alive'),
                                child: RefreshIndicator(
                                  color: GamerTheme.neonGreen,
                                  backgroundColor: ThemeService.card,
                                  onRefresh: _refreshWallet,
                                  child: SingleChildScrollView(
                                    physics: const AlwaysScrollableScrollPhysics(),
                                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        // 1. Watch Sponsored Video Ads Card (top of G-Coins tab)
                                        RewardedAdCooldownCard(
                                          state: _adScheduleState,
                                          isWatchingAd: _isWatchingAd,
                                          buttonKey: _watchAdButtonKey,
                                          onWatchAd: _watchAdFor25Coins,
                                        ),
                                        const SizedBox(height: 14),

                                        // 2. Prominent Personal G-Coins Balance Card
                                        _buildBalanceCard(
                                          wallet,
                                          isDark,
                                          activeTeams,
                                          isLoadingTeams: isTeamsLoading,
                                        ),
                                        const SizedBox(height: 14),

                                        // 3. Full Passbook Option/Access for Coin History
                                        _buildFullPassbookAccessOption(isDark),
                                        const SizedBox(height: 14),

                                        // 3b. Prominent Post-Approval Direct Tournament Payout Banner (visible when user has winning tournament payouts)
                                        const TournamentPayoutBanner(
                                          margin: EdgeInsets.only(bottom: 4),
                                        ),

                                        // 2b. Featured Partner / Native Ad near upper scroll position (active on G-Coins tab)
                                        if (_currentWalletPage == 0)
                                          const NativeAdWidget(
                                            key: ValueKey('wallet_gcoins_tab_native_ad'),
                                            matchFeedCardStyle: false,
                                            usePreloadPool: true,
                                            margin: EdgeInsets.only(bottom: 14),
                                          ),

                                        // 3. Team Membership Status + Manual Personal-to-Team G-Coin Contribution Card
                                        _buildTeamMembershipStatusBanner(
                                          wallet,
                                          activeTeams,
                                          isLoadingTeams: isTeamsLoading,
                                        ),
                                        const SizedBox(height: 20),

                                        // 4. Clear "Earn G-Coins" Sources (+25 Ad Watch, +50 Daily Streak, +100 Referral -> Personal Wallet First)
                                        _buildEarnCoinsSection(),
                                        const SizedBox(height: 20),

                                        // 5. Strictly G-Coins Passbook & Transaction History
                                        _buildGCoinsPassbookSection(),
                                        const SizedBox(height: 20),

                                        // 6. Transparent Play Policy & Privacy Disclosure Card
                                        _buildPlayPolicyDisclosureCard(),
                                        const SizedBox(height: 32),
                                      ],
                                    ),
                                  ),
                                ),
                              ),

                              // Page 2 (Right): Rewards Section (Strictly A-to-Z Weekly Winner Rewards & Tournament Winner Rewards, Claim Options, and Delivery Statuses)
                              _WalletKeepAlivePage(
                                key: const ValueKey('wallet_rewards_page_keep_alive'),
                                child: RefreshIndicator(
                                  color: GamerTheme.neonGreen,
                                  backgroundColor: ThemeService.card,
                                  onRefresh: _refreshWallet,
                                  child: _buildRewardsSectionPage(
                                    wallet,
                                    isDark,
                                    activeTeams,
                                    isLoadingTeams: isTeamsLoading,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
          bottomNavigationBar: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AdMobBannerBar(
                respectBottomSafeArea: true,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildWalletPageSwitcher({
    required bool isDark,
    required List<TeamModel> activeTeams,
  }) {
    final TeamModel? primaryTeam = activeTeams.isNotEmpty
        ? activeTeams.firstWhere(
            (t) => t.id == _selectedContributeTeamId,
            orElse: () => activeTeams.first,
          )
        : null;
    final String teamSubtitle = primaryTeam != null
        ? '${primaryTeam.name} [${primaryTeam.tag}]'
        : 'Weekly & Tournament';

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      decoration: BoxDecoration(
        color: ThemeService.appBarBg,
        border: Border(
          bottom: BorderSide(
            color: ThemeService.border.withOpacity(0.6),
            width: 1,
          ),
        ),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: ThemeService.cardSecondary,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: ThemeService.border,
                width: 1,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    onTap: () => _switchToWalletPage(0),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 10),
                      decoration: BoxDecoration(
                        color: _currentWalletPage == 0
                            ? GamerTheme.neonGreen.withOpacity(isDark ? 0.2 : 0.16)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _currentWalletPage == 0
                              ? GamerTheme.neonGreen.withOpacity(0.65)
                              : Colors.transparent,
                          width: 1.2,
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Text('🪙', style: TextStyle(fontSize: 14)),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              'G-Coins',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: _currentWalletPage == 0
                                    ? (isDark ? GamerTheme.neonGreen : const Color(0xFF065F46))
                                    : (isDark ? Colors.white70 : const Color(0xFF1E293B)),
                                fontWeight: _currentWalletPage == 0
                                    ? FontWeight.w900
                                    : FontWeight.w700,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: GestureDetector(
                    onTap: () => _switchToWalletPage(1),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
                      decoration: BoxDecoration(
                        color: _currentWalletPage == 1
                            ? const Color(0xFFFFD700).withOpacity(isDark ? 0.2 : 0.24)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _currentWalletPage == 1
                              ? (isDark
                                  ? const Color(0xFFFFD700).withOpacity(0.75)
                                  : const Color(0xFFD97706))
                              : Colors.transparent,
                          width: 1.2,
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Text('🎁', style: TextStyle(fontSize: 13.5)),
                          const SizedBox(width: 4),
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                'Rewards (UC / Diamonds)',
                                maxLines: 1,
                                style: TextStyle(
                                  color: _currentWalletPage == 1
                                      ? (isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E))
                                      : (isDark ? Colors.white70 : const Color(0xFF1E293B)),
                                  fontWeight: _currentWalletPage == 1
                                      ? FontWeight.w900
                                      : FontWeight.w700,
                                  fontSize: 12.2,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                width: _currentWalletPage == 0 ? 18 : 6,
                height: 6,
                decoration: BoxDecoration(
                  color: _currentWalletPage == 0
                      ? GamerTheme.neonGreen
                      : ThemeService.textSecondary.withOpacity(0.35),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(width: 6),
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                width: _currentWalletPage == 1 ? 18 : 6,
                height: 6,
                decoration: BoxDecoration(
                  color: _currentWalletPage == 1
                      ? const Color(0xFFFFD700)
                      : ThemeService.textSecondary.withOpacity(0.35),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(width: 10),
              GestureDetector(
                onTap: () => _switchToWalletPage(_currentWalletPage == 0 ? 1 : 0),
                child: Text(
                  _currentWalletPage == 0
                      ? 'Swipe left for Rewards ($teamSubtitle) →'
                      : '← Swipe right for G-Coins (Balance & Passbook)',
                  style: TextStyle(
                    color: isDark ? ThemeService.textSecondary : const Color(0xFF334155),
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTeamProfileWalletPage(
    CoinWallet wallet,
    bool isDark,
    List<TeamModel> activeTeams, {
    required bool isLoadingTeams,
    bool shrinkWrapForRewardsHub = false,
  }) {
    if (isLoadingTeams && activeTeams.isEmpty) {
      if (shrinkWrapForRewardsHub) {
        return _buildTeamLoadingSkeletonCard();
      }
      return SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: _buildTeamLoadingSkeletonCard(),
      );
    }

    if (activeTeams.isEmpty) {
      return SingleChildScrollView(
        physics: shrinkWrapForRewardsHub
            ? const NeverScrollableScrollPhysics()
            : const AlwaysScrollableScrollPhysics(),
        padding: shrinkWrapForRewardsHub
            ? EdgeInsets.zero
            : const EdgeInsets.all(16),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: const Color(0xFFFFB800).withOpacity(0.45),
              width: 1.3,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: const Color(0xFFFFB800).withOpacity(0.14),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.shield_outlined,
                  color: Color(0xFFFFB800),
                  size: 34,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'No Active Team Joined Yet',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Your Personal G-Coins (${NumberFormat('#,###').format(wallet.coins)}) are safely stored in your Personal Wallet.\n\nJoin or create a 4-member team for Free Fire or PUBG Mobile to activate your Team Profile Wallet, contribute coins to your team\'s weekly score, and compete for the #1 Weekly 1,500 PKR Prize!',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 12.5,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const TeamsScreen()),
                    );
                    _loadUserTeams();
                  },
                  icon: const Icon(Icons.group_add_rounded, size: 18),
                  label: const Text(
                    'Join or Create a 4-Member Team 🛡️',
                    style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFFB800),
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    elevation: 0,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextButton.icon(
                onPressed: () => _switchToWalletPage(0),
                icon: const Icon(Icons.arrow_back_rounded, size: 16, color: GamerTheme.neonGreen),
                label: const Text(
                  'Back to Personal Wallet',
                  style: TextStyle(
                    color: GamerTheme.neonGreen,
                    fontWeight: FontWeight.bold,
                    fontSize: 12.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final bool hasSelectedTeam = _selectedContributeTeamId != null &&
        activeTeams.any((t) => t.id == _selectedContributeTeamId);
    final TeamModel primaryTeam = hasSelectedTeam
        ? activeTeams.firstWhere((t) => t.id == _selectedContributeTeamId)
        : activeTeams.first;
    _selectedContributeTeamId = primaryTeam.id;

    final int memberCount = primaryTeam.memberCount.clamp(1, TeamModel.maxMembers);
    final int perMemberSharePkr = (1500 / memberCount).round();
    final bool isFreeFire = TeamService.matchesGameName(primaryTeam.game, 'Free Fire');
    final String displayGameName =
        TeamService.displayGameLabel(primaryTeam.game);
    final String prizeCurrency = isFreeFire ? 'Free Fire Diamonds' : 'PUBG Mobile UC';
    final String shareRewardLabel =
        _getConsistentRewardLabel(displayGameName, perMemberSharePkr);
    final Map<String, dynamic>? cachedStats =
        _teamService.getCachedTeamWeeklyStats(primaryTeam.id);

    return FutureBuilder<Map<String, dynamic>>(
      initialData: cachedStats,
      future: _getOrCreateTeamStatsFuture(primaryTeam),
      builder: (context, snap) {
        final stats = snap.data ?? cachedStats ?? {};
        final Map<String, int> memberCoins = {};
        if (stats['memberCoins'] is Map) {
          (stats['memberCoins'] as Map).forEach((k, v) {
            memberCoins[k.toString()] = (v as num?)?.toInt() ?? 0;
          });
        }
        final Map<String, String> statsMemberNames = {};
        if (stats['memberNames'] is Map) {
          (stats['memberNames'] as Map).forEach((k, v) {
            final val = (v ?? '').toString().trim();
            if (val.isNotEmpty) {
              statsMemberNames[k.toString()] = val;
            }
          });
        }

        final String uidClean = _userId.trim();
        final String uidLower = uidClean.toLowerCase();
        final String uidUuidLower = uidClean.isNotEmpty
            ? SupabaseService.toUuid(uidClean).toLowerCase()
            : '';

        final List<Map<String, dynamic>> rawBreakdown =
            ((stats['memberBreakdown'] as List?) ?? const [])
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();

        // Fallback to primaryTeam.cappedMembers (List<String>) if memberBreakdown is not populated yet
        final List<Map<String, dynamic>> memberBreakdown = rawBreakdown.isNotEmpty
            ? rawBreakdown
            : primaryTeam.cappedMembers.map((String memberUid) {
                final bool isLeader = primaryTeam.isLeader(memberUid);
                final String mClean = memberUid.trim();
                final String mLower = mClean.toLowerCase();
                final String mUuidLower = mClean.isNotEmpty
                    ? SupabaseService.toUuid(mClean).toLowerCase()
                    : '';
                String resolvedName = statsMemberNames[mClean] ??
                    statsMemberNames[mLower] ??
                    statsMemberNames[mUuidLower] ??
                    primaryTeam.memberNames[mClean] ??
                    primaryTeam.memberNames[mLower] ??
                    '';
                if (resolvedName.isEmpty &&
                    isLeader &&
                    primaryTeam.leaderName.isNotEmpty) {
                  resolvedName = primaryTeam.leaderName;
                }
                if (resolvedName.isEmpty) {
                  for (final detail in primaryTeam.memberDetails) {
                    final dUid = (detail['id'] ??
                            detail['uid'] ??
                            detail['userId'] ??
                            '')
                        .toString()
                        .trim();
                    if (dUid == mClean || dUid.toLowerCase() == mLower) {
                      resolvedName =
                          (detail['name'] ?? detail['username'] ?? '')
                              .toString()
                              .trim();
                      break;
                    }
                  }
                }
                final int mEarned = memberCoins[mClean] ??
                    memberCoins[mLower] ??
                    memberCoins[mUuidLower] ??
                    (stats.isNotEmpty
                        ? 0
                        : (primaryTeam.memberWeeklyCoins[mClean] ??
                            primaryTeam.memberWeeklyCoins[mLower] ??
                            0));
                final String cleanHandle = TeamModel.sanitizePublicHandle(
                  resolvedName,
                  fallback: isLeader ? 'Leader' : 'Gamer',
                );
                return <String, dynamic>{
                  'userId': memberUid,
                  'handle': cleanHandle,
                  'username': cleanHandle,
                  'role': isLeader ? 'Leader' : 'Member',
                  'weeklyCoins': mEarned,
                  'coins': mEarned,
                };
              }).toList();

        int breakdownCoinsSum = 0;
        int breakdownMyContrib = 0;
        for (final m in memberBreakdown) {
          final String mUid = (m['userId'] ?? '').toString().trim();
          final String mLower = mUid.toLowerCase();
          final String mUuid =
              mUid.isNotEmpty ? SupabaseService.toUuid(mUid).toLowerCase() : '';
          final int c = ((m['weeklyCoins'] ?? m['coins']) as num?)?.toInt() ??
              memberCoins[mUid] ??
              memberCoins[mLower] ??
              memberCoins[mUuid] ??
              0;
          breakdownCoinsSum += c;
          if (uidClean.isNotEmpty &&
              (mUid == uidClean || mLower == uidLower || mUuid == uidUuidLower)) {
            breakdownMyContrib = c;
          }
        }

        final int myContributedFromMap = memberCoins[uidClean] ??
            memberCoins[uidLower] ??
            memberCoins[uidUuidLower] ??
            0;
        final int myContributed = myContributedFromMap > 0
            ? myContributedFromMap
            : breakdownMyContrib;

        final int statsWeeklyCoins = stats.containsKey('weeklyCoins') ||
                stats.containsKey('totalTeamCoins')
            ? (((stats['weeklyCoins'] ?? stats['totalTeamCoins']) as num?)?.toInt() ?? 0)
            : primaryTeam.weeklyCoins;
        int teamCoins = memberBreakdown.isNotEmpty
            ? (breakdownCoinsSum >= statsWeeklyCoins ? breakdownCoinsSum : statsWeeklyCoins)
            : statsWeeklyCoins;
        if (myContributed > teamCoins) {
          teamCoins = myContributed;
        }

        final int rank = ((stats['weeklyRank'] ?? stats['rank']) as num?)?.toInt() ??
            (primaryTeam.weeklyRank > 0 ? primaryTeam.weeklyRank : 1);
        final bool isRankOne =
            (stats['isRankOne'] as bool?) ?? (rank == 1 && teamCoins > 0);
        final bool isClaimUnlocked = stats['isClaimEligible'] == true;
        final String concludedWeekKey =
            (stats['concludedWeekKey'] ?? TeamService.getConcludedWeekKey()).toString();

        final currentGamer = GamerAuthService().currentGamer;
        final String currentGamerHandle = currentGamer != null
            ? (currentGamer.username.trim().isNotEmpty
                ? currentGamer.username.trim()
                : currentGamer.displayName.trim())
            : '';

        return SingleChildScrollView(
          physics: shrinkWrapForRewardsHub
              ? const NeverScrollableScrollPhysics()
              : const AlwaysScrollableScrollPhysics(),
          padding: shrinkWrapForRewardsHub
              ? EdgeInsets.zero
              : const EdgeInsets.fromLTRB(16, 12, 16, 100),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Multi-team selector if user is in more than 1 team
              if (activeTeams.length > 1) ...[
                Text(
                  'SWITCH YOUR JOINED TEAM (${activeTeams.length}):',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: activeTeams.map((teamItem) {
                    final bool isSelected = teamItem.id == primaryTeam.id;
                    final String teamGameLabel =
                        TeamService.displayGameLabel(teamItem.game);
                    return InkWell(
                      onTap: () {
                        if (teamItem.id == primaryTeam.id) return;
                        setState(() {
                          _selectedContributeTeamId = teamItem.id;
                          _cachedStatsTeamId = teamItem.id;
                          final cached =
                              _teamService.getCachedTeamWeeklyStats(teamItem.id);
                          _teamWeeklyStatsFuture = cached != null
                              ? Future.value(cached)
                              : _teamService.getTeamWeeklyCoinStats(teamItem);
                        });
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? const Color(0xFFFFD700).withOpacity(0.18)
                              : ThemeService.card,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isSelected
                                ? const Color(0xFFFFD700)
                                : ThemeService.border,
                            width: isSelected ? 1.4 : 1,
                          ),
                        ),
                        child: Text(
                          '🛡️ ${teamItem.name} [${teamItem.tag}] • $teamGameLabel',
                          style: TextStyle(
                            color: isSelected
                                ? (isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E))
                                : ThemeService.textPrimary,
                            fontSize: 11.5,
                            fontWeight: isSelected ? FontWeight.w900 : FontWeight.w600,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
              ],

              // 1. Main Team Profile Wallet Hero Card
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: isDark ? null : ThemeService.card,
                  gradient: isDark
                      ? const LinearGradient(
                          colors: [Color(0xFF1F1C2C), Color(0xFF121726)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        )
                      : null,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: isRankOne
                        ? const Color(0xFFFFD700).withOpacity(0.75)
                        : GamerTheme.neonGreen.withOpacity(0.45),
                    width: 1.4,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: (isRankOne ? const Color(0xFFFFD700) : GamerTheme.neonGreen)
                          .withOpacity(0.12),
                      blurRadius: 18,
                      spreadRadius: 1,
                    ),
                  ],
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
                              const Text('🛡️', style: TextStyle(fontSize: 15)),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  'YOUR TEAM PROFILE WALLET',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 1.1,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: isRankOne
                                ? (isDark
                                    ? const Color(0xFFFFD700).withOpacity(0.2)
                                    : const Color(0xFFFEF3C7))
                                : (isDark
                                    ? GamerTheme.neonGreen.withOpacity(0.14)
                                    : const Color(0xFFD1FAE5)),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isRankOne
                                  ? (isDark
                                      ? const Color(0xFFFFD700).withOpacity(0.65)
                                      : const Color(0xFFD97706))
                                  : (isDark
                                      ? GamerTheme.neonGreen.withOpacity(0.45)
                                      : const Color(0xFF059669)),
                            ),
                          ),
                          child: Text(
                            rank > 0 ? '${rank == 1 ? '🥇 ' : ''}Rank #$rank' : 'Unranked',
                            style: TextStyle(
                              color: isRankOne
                                  ? (isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E))
                                  : (isDark ? GamerTheme.neonGreen : const Color(0xFF065F46)),
                              fontWeight: FontWeight.w900,
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Team Name & Tag
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: isRankOne
                                ? (isDark
                                    ? const Color(0xFFFFD700).withOpacity(0.16)
                                    : const Color(0xFFFEF3C7))
                                : (isDark
                                    ? GamerTheme.neonGreen.withOpacity(0.14)
                                    : const Color(0xFFD1FAE5)),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            isRankOne ? Icons.emoji_events_rounded : Icons.shield_rounded,
                            color: isRankOne
                                ? (isDark ? const Color(0xFFFFD700) : const Color(0xFFD97706))
                                : (isDark ? GamerTheme.neonGreen : const Color(0xFF059669)),
                            size: 24,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${primaryTeam.name} [${primaryTeam.tag}]',
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                'Game: $displayGameName • Members: ${primaryTeam.memberCount}/${TeamModel.maxMembers}',
                                style: TextStyle(
                                  color: isDark ? GamerTheme.neonGreen : const Color(0xFF047857),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // Weekly Team Coins Big Display (Responsive Wrap header so badge never clips)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: ThemeService.cardSecondary,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isDark
                              ? const Color(0xFFFFD700).withOpacity(0.35)
                              : const Color(0xFFD97706).withOpacity(0.45),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                'WEEKLY TEAM COINS ($displayGameName)',
                                style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.7,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                decoration: BoxDecoration(
                                  color: isDark
                                      ? GamerTheme.neonGreen.withOpacity(0.14)
                                      : const Color(0xFFD1FAE5),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: isDark
                                        ? GamerTheme.neonGreen.withOpacity(0.35)
                                        : const Color(0xFF059669),
                                  ),
                                ),
                                child: Text(
                                  'Your Weekly Contrib: +${NumberFormat('#,###').format(myContributed)}',
                                  style: TextStyle(
                                    color: isDark ? GamerTheme.neonGreen : const Color(0xFF065F46),
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              const Text('🪙', style: TextStyle(fontSize: 28)),
                              const SizedBox(width: 8),
                              Text(
                                NumberFormat('#,###').format(teamCoins),
                                style: TextStyle(
                                  color: isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E),
                                  fontSize: 30,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Team Coins',
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            isClaimUnlocked
                                ? '🔓 #1 Winner Redemption Unlocked in Team Profile for ${primaryTeam.name} [${primaryTeam.tag}]!'
                                : (isRankOne
                                    ? 'Note: Currently Rank #1 in Active Cycle — Weekly reward claim remains locked mid-week and unlocks at Week End (Monday) if ${primaryTeam.name} [${primaryTeam.tag}] finishes Rank #1.'
                                    : 'Note: Redeem Locked in Team Profile — Finish Rank #1 at the end of the week (Monday claim window) to unlock & divide 1,500 PKR equally among active team members.'),
                            style: TextStyle(
                              color: isClaimUnlocked
                                  ? (isDark ? GamerTheme.neonGreen : const Color(0xFF047857))
                                  : (isDark ? Colors.white : const Color(0xFF000000)),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 2. Weekly Prize Pool & Equal Share Card
              Container(
                width: double.infinity,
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
                        Icon(
                          Icons.workspace_premium_rounded,
                          color: isDark ? const Color(0xFFFFD700) : const Color(0xFFD97706),
                          size: 19,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Weekly #1 Team Prize & Equal Member Share',
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: isDark
                                ? GamerTheme.neonGreen.withOpacity(0.12)
                                : const Color(0xFFD1FAE5),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isDark
                                  ? GamerTheme.neonGreen.withOpacity(0.35)
                                  : const Color(0xFF059669),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              RewardCurrencyIcon.fromGameOrText(displayGameName, size: 14),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  '#1 Weekly Prize: 1,500 PKR ($prizeCurrency)',
                                  style: TextStyle(
                                    color: isDark ? GamerTheme.neonGreen : const Color(0xFF065F46),
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: isDark
                                ? const Color(0xFFFFD700).withOpacity(0.14)
                                : const Color(0xFFFEF3C7),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isDark
                                  ? const Color(0xFFFFD700).withOpacity(0.45)
                                  : const Color(0xFFD97706),
                            ),
                          ),
                          child: Text(
                            '👥 Equal Share: $perMemberSharePkr PKR / member ($memberCount/${TeamModel.maxMembers})',
                            style: TextStyle(
                              color: isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Note: Your Reward Package if Rank #1 at Week End: $shareRewardLabel (Divided equally among active members at week\'s end)',
                      style: TextStyle(
                        color: isDark ? Colors.white : const Color(0xFF000000),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Weekly Cycle: ${TeamService.getWeekRangeLabel()} • Key: ${TeamService.getWeekCycleKey()}',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 3. 4-Member Weekly Contribution Breakdown Card
              Container(
                width: double.infinity,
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
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              const Icon(
                                Icons.groups_rounded,
                                color: GamerTheme.neonGreen,
                                size: 19,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  '4-Member Weekly Contribution Breakdown',
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: ThemeService.border),
                          ),
                          child: Text(
                            '${memberBreakdown.length}/${TeamModel.maxMembers}',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 11,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    StreamBuilder<List<Map<String, dynamic>>>(
                      stream: _allRewardClaimsStream ?? SupabaseService.getRealtimeRewardClaims(),
                      builder: (context, claimsSnap) {
                        final List<Map<String, dynamic>> allClaims = [
                          ...SupabaseService.cachedRewardClaims,
                          ...(claimsSnap.data ?? const <Map<String, dynamic>>[]),
                        ];
                        final String currentWeekKey = TeamService.getWeekCycleKey();
                        final String normalizedTeamGameKey =
                            CoinWalletScreen.normalizeGameKeyForClaim(primaryTeam.game);
                        final resetInfo = TeamService.evaluateTeamRewardCycleReset(
                          team: primaryTeam,
                          allClaims: allClaims,
                          weekKey: currentWeekKey,
                        );
                        final String activeCycleWeekKey =
                            (resetInfo['activeCycleWeekKey'] ?? '').toString().trim();
                        final String concludedWkKey = TeamService.getConcludedWeekKey();
                        final bool isWeeklyWindowOpen =
                            TeamService.isWeeklyClaimWindowOpen();
                        final bool hasActiveTeamRewardCycle = isWeeklyWindowOpen &&
                            ((resetInfo['hasActiveTeamRewardCycle'] as bool?) ?? false) &&
                            activeCycleWeekKey == concludedWkKey &&
                            TeamService.isConcludedWeeklyCycleKey(activeCycleWeekKey);
                        final bool effectiveTeamClaimUnlocked =
                            isWeeklyWindowOpen &&
                                (isClaimUnlocked || hasActiveTeamRewardCycle);

                        Map<String, dynamic>? findRawMemberClaim(String memberId) {
                          final cleanM = memberId.trim();
                          if (cleanM.isEmpty) return null;
                          final cleanMLower = cleanM.toLowerCase();
                          final cleanMUuidLower =
                              SupabaseService.toUuid(cleanM).toLowerCase();

                          final Set<String> redeemedWeeksForMember = {};
                          for (final c in allClaims) {
                            if (TeamService.isWinProofSubmissionRow(c) ||
                                TeamService.isTournamentRewardClaimRow(c)) {
                              continue;
                            }
                            final cUid = (c['user_id'] ?? '').toString().trim();
                            final cLower = cUid.toLowerCase();
                            final cUuidLower = cUid.isNotEmpty
                                ? SupabaseService.toUuid(cUid).toLowerCase()
                                : '';
                            final bool userMatches = cUid == cleanM ||
                                cLower == cleanMLower ||
                                (cleanMUuidLower.isNotEmpty && cUuidLower == cleanMUuidLower);
                            if (!userMatches) continue;
                            final String cNormGame = TeamService.resolveClaimOrTournamentGame(
                              c,
                              team: primaryTeam,
                              userTeams: activeTeams,
                              allowTeamGameFallback: false,
                            );
                            if (cNormGame != TeamService.normalizeGame(primaryTeam.game)) {
                              continue;
                            }
                            if (!TeamService.claimStrictlyMatchesTeam(c, primaryTeam)) {
                              continue;
                            }
                            if (TeamService.isRedeemedOrSubmittedClaim(c)) {
                              final rawW = (c['week_key'] ?? '').toString().trim();
                              final baseW = rawW.split('_r').first.trim();
                              if (rawW.isNotEmpty) redeemedWeeksForMember.add(rawW);
                              if (baseW.isNotEmpty) redeemedWeeksForMember.add(baseW);
                            }
                          }

                          // 1. Check first if this specific member has already claimed in the active/current/concluded week cycle
                          for (final c in allClaims) {
                            if (TeamService.isWinProofSubmissionRow(c) ||
                                TeamService.isTournamentRewardClaimRow(c)) {
                              continue;
                            }
                            final cUid = (c['user_id'] ?? '').toString().trim();
                            final cLower = cUid.toLowerCase();
                            final cUuidLower = cUid.isNotEmpty
                                ? SupabaseService.toUuid(cUid).toLowerCase()
                                : '';
                            final bool userMatches = cUid == cleanM ||
                                cLower == cleanMLower ||
                                (cleanMUuidLower.isNotEmpty && cUuidLower == cleanMUuidLower);
                            if (!userMatches) continue;
                            final cWeek = (c['week_key'] ?? '').toString().trim();
                            if (cWeek.isEmpty) continue;
                            final String baseW = cWeek.split('_r').first.trim();
                            final String cNormGame = TeamService.resolveClaimOrTournamentGame(
                              c,
                              team: primaryTeam,
                              userTeams: activeTeams,
                              allowTeamGameFallback: false,
                            );
                            if (cNormGame != TeamService.normalizeGame(primaryTeam.game)) {
                              continue;
                            }
                            if (!TeamService.claimStrictlyMatchesTeam(c, primaryTeam)) {
                              continue;
                            }
                            if (!TeamService.isRedeemedOrSubmittedClaim(c)) continue;
                            final bool weekMatches = cWeek == currentWeekKey ||
                                baseW == currentWeekKey ||
                                (concludedWeekKey.isNotEmpty &&
                                    (cWeek == concludedWeekKey || baseW == concludedWeekKey)) ||
                                (activeCycleWeekKey.isNotEmpty &&
                                    (cWeek == activeCycleWeekKey || baseW == activeCycleWeekKey));
                            if (weekMatches) {
                              return c;
                            }
                          }

                          if (hasActiveTeamRewardCycle &&
                              activeCycleWeekKey.isNotEmpty &&
                              TeamService.hasUserClaimedInSession(
                                userId: cleanM,
                                gameKey: normalizedTeamGameKey,
                                weekKeys: [activeCycleWeekKey],
                              )) {
                            return <String, dynamic>{
                              'user_id': cleanMUuidLower,
                              'team_id': primaryTeam.id,
                              'team_name': '${primaryTeam.name} [${primaryTeam.tag}]',
                              'game_name': displayGameName,
                              'week_key': activeCycleWeekKey,
                              'status': 'pending',
                            };
                          }

                          // 2. Otherwise check if member has any persistent 'unclaimed' weekly reward
                          for (final c in allClaims) {
                            if (TeamService.isWinProofSubmissionRow(c) ||
                                TeamService.isTournamentRewardClaimRow(c)) {
                              continue;
                            }
                            final cUid = (c['user_id'] ?? '').toString().trim();
                            final cLower = cUid.toLowerCase();
                            final cUuidLower = cUid.isNotEmpty
                                ? SupabaseService.toUuid(cUid).toLowerCase()
                                : '';
                            final bool userMatches = cUid == cleanM ||
                                cLower == cleanMLower ||
                                (cleanMUuidLower.isNotEmpty && cUuidLower == cleanMUuidLower);
                            if (!userMatches) continue;
                            final String cNormGame = TeamService.resolveClaimOrTournamentGame(
                              c,
                              team: primaryTeam,
                              userTeams: activeTeams,
                              allowTeamGameFallback: false,
                            );
                            if (cNormGame != TeamService.normalizeGame(primaryTeam.game)) {
                              continue;
                            }
                            if (!TeamService.claimStrictlyMatchesTeam(c, primaryTeam)) {
                              continue;
                            }
                            if (isWeeklyWindowOpen &&
                                TeamService.isUnclaimedRewardClaim(c)) {
                              final rawW = (c['week_key'] ?? '').toString().trim();
                              if (rawW.isEmpty || rawW.toLowerCase().startsWith('tourn_')) {
                                continue;
                              }
                              final cWeek = rawW.split('_r').first.trim();
                              if (cWeek != concludedWkKey ||
                                  !TeamService.isConcludedWeeklyCycleKey(cWeek)) {
                                continue;
                              }
                              if (!redeemedWeeksForMember.contains(cWeek) &&
                                  !redeemedWeeksForMember.contains(rawW)) {
                                return c;
                              }
                            }
                          }

                          return null;
                        }

                        return Column(
                          children: memberBreakdown.map((m) {
                            final String mUid = (m['userId'] ?? '').toString().trim();
                            final String mLower = mUid.toLowerCase();
                            final String mUuidLower = mUid.isNotEmpty
                                ? SupabaseService.toUuid(mUid).toLowerCase()
                                : '';
                            final bool isCurrentUser = uidClean.isNotEmpty &&
                                (mUid == uidClean ||
                                    mLower == uidLower ||
                                    mUuidLower == uidUuidLower);
                            final bool isMemberLeader = primaryTeam.isLeader(mUid) ||
                                (m['role'] ?? '').toString().toLowerCase() == 'leader';

                            String candidateName = (m['handle'] ??
                                    m['username'] ??
                                    m['gamerId'] ??
                                    statsMemberNames[mUid] ??
                                    statsMemberNames[mLower] ??
                                    statsMemberNames[mUuidLower] ??
                                    primaryTeam.memberNames[mUid] ??
                                    primaryTeam.memberNames[mLower] ??
                                    '')
                                .toString()
                                .trim();

                            bool isGenericName(String s) {
                              final l =
                                  s.trim().toLowerCase().replaceFirst(RegExp(r'^@+'), '');
                              return l.isEmpty ||
                                  l == 'player' ||
                                  l == 'gamer' ||
                                  l == 'leader' ||
                                  l == 'member' ||
                                  l == 'null';
                            }

                            if (isGenericName(candidateName) &&
                                isCurrentUser &&
                                currentGamerHandle.isNotEmpty) {
                              candidateName = currentGamerHandle;
                            }
                            if (isGenericName(candidateName) &&
                                isMemberLeader &&
                                primaryTeam.leaderName.trim().isNotEmpty &&
                                !isGenericName(primaryTeam.leaderName)) {
                              candidateName = primaryTeam.leaderName.trim();
                            }
                            if (isGenericName(candidateName)) {
                              for (final detail in primaryTeam.memberDetails) {
                                final dUid = (detail['id'] ??
                                        detail['uid'] ??
                                        detail['userId'] ??
                                        '')
                                    .toString()
                                    .trim();
                                if (dUid == mUid || dUid.toLowerCase() == mLower) {
                                  final dName =
                                      (detail['name'] ?? detail['username'] ?? '')
                                          .toString()
                                          .trim();
                                  if (!isGenericName(dName)) {
                                    candidateName = dName;
                                    break;
                                  }
                                }
                              }
                            }

                            final String cleanUsername = TeamModel.sanitizePublicHandle(
                              candidateName,
                              fallback: isMemberLeader ? 'Leader' : 'Gamer',
                            ).replaceFirst(RegExp(r'^@+'), '');
                            final String initialHandle = '@$cleanUsername';

                            final int coins =
                                ((m['weeklyCoins'] ?? m['coins']) as num?)?.toInt() ??
                                    memberCoins[mUid] ??
                                    memberCoins[mLower] ??
                                    memberCoins[mUuidLower] ??
                                    0;
                            final double shareRatio =
                                teamCoins > 0 ? (coins / teamCoins).clamp(0.0, 1.0) : 0.0;

                            final Map<String, dynamic>? rawMemberClaim = findRawMemberClaim(mUid);
                            final bool isMemberClaimExpired24h =
                                TeamService.isDeliveredClaimExpired24h(rawMemberClaim);
                            final Map<String, dynamic>? memberClaim =
                                isMemberClaimExpired24h ? null : rawMemberClaim;
                            final bool hasMemberUnclaimedReward =
                                TeamService.isUnclaimedRewardClaim(memberClaim);
                            final bool hasMemberClaimed =
                                TeamService.isRedeemedOrSubmittedClaim(memberClaim);
                            final bool isMemberClaimDelivered =
                                (memberClaim?['status'] ?? '').toString().toLowerCase() ==
                                    'delivered';
                            final bool isMemberEligibleToRedeem = !hasMemberClaimed &&
                                (hasMemberUnclaimedReward || effectiveTeamClaimUnlocked);
                            final bool hideMemberRewardShareSection =
                                isMemberClaimExpired24h &&
                                    !isMemberEligibleToRedeem &&
                                    !hasMemberClaimed;

                            return Container(
                              margin: const EdgeInsets.only(bottom: 10),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: isCurrentUser
                                    ? GamerTheme.neonGreen.withOpacity(0.08)
                                    : ThemeService.cardSecondary,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isCurrentUser
                                      ? GamerTheme.neonGreen.withOpacity(0.45)
                                      : ThemeService.border,
                                ),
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
                                            Text(
                                              isMemberLeader ? '👑' : '🎮',
                                              style: const TextStyle(fontSize: 13),
                                            ),
                                            const SizedBox(width: 6),
                                            Flexible(
                                              child: isGenericName(cleanUsername) &&
                                                      mUid.isNotEmpty
                                                  ? FutureBuilder<String>(
                                                      future: _fetchMemberHandle(
                                                        mUid,
                                                        isLeader: isMemberLeader,
                                                        leaderName: primaryTeam.leaderName,
                                                      ),
                                                      builder: (context, handleSnap) {
                                                        final resolved =
                                                            (handleSnap.data ?? cleanUsername)
                                                                .replaceFirst(
                                                                    RegExp(r'^@+'), '');
                                                        return Text(
                                                          '@$resolved',
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: TextStyle(
                                                            color: ThemeService.textPrimary,
                                                            fontSize: 12.5,
                                                            fontWeight: FontWeight.w800,
                                                          ),
                                                        );
                                                      },
                                                    )
                                                  : Text(
                                                      initialHandle,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        color: ThemeService.textPrimary,
                                                        fontSize: 12.5,
                                                        fontWeight: FontWeight.w800,
                                                      ),
                                                    ),
                                            ),
                                            if (isCurrentUser) ...[
                                              const SizedBox(width: 6),
                                              Container(
                                                padding: const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: isDark
                                                      ? GamerTheme.neonGreen.withOpacity(0.2)
                                                      : const Color(0xFFD1FAE5),
                                                  borderRadius: BorderRadius.circular(5),
                                                  border: Border.all(
                                                    color: isDark
                                                        ? GamerTheme.neonGreen.withOpacity(0.5)
                                                        : const Color(0xFF059669),
                                                    width: 0.8,
                                                  ),
                                                ),
                                                child: Text(
                                                  'YOU',
                                                  style: TextStyle(
                                                    color: isDark
                                                        ? GamerTheme.neonGreen
                                                        : const Color(0xFF065F46),
                                                    fontSize: 9.5,
                                                    fontWeight: FontWeight.w900,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '+${NumberFormat('#,###').format(coins)} Coins',
                                        style: TextStyle(
                                          color: coins > 0
                                              ? (isDark
                                                  ? const Color(0xFFFFD700)
                                                  : const Color(0xFF92400E))
                                              : (isDark
                                                  ? ThemeService.textSecondary
                                                  : const Color(0xFF334155)),
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: LinearProgressIndicator(
                                      value: shareRatio,
                                      minHeight: 5,
                                      backgroundColor: ThemeService.border.withOpacity(0.45),
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        coins > 0
                                            ? (isDark
                                                ? GamerTheme.neonGreen
                                                : const Color(0xFF059669))
                                            : Colors.grey,
                                      ),
                                    ),
                                  ),
                                  // Per-Member Reward Share & Individual Claim Action / Status (Expires 24h after Delivered)
                                  if (!hideMemberRewardShareSection) ...[
                                    const SizedBox(height: 10),
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: ThemeService.card,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: hasMemberClaimed
                                              ? (isDark
                                                  ? GamerTheme.neonGreen.withOpacity(0.55)
                                                  : const Color(0xFF059669))
                                              : (isMemberEligibleToRedeem
                                                  ? (isDark
                                                      ? const Color(0xFFFFD700).withOpacity(0.45)
                                                      : const Color(0xFFD97706))
                                                  : ThemeService.border),
                                        ),
                                      ),
                                      child: Wrap(
                                        spacing: 8,
                                        runSpacing: 8,
                                        alignment: WrapAlignment.spaceBetween,
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        children: [
                                          Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              RewardCurrencyIcon.fromGameOrText(
                                                displayGameName,
                                                size: 15,
                                              ),
                                              const SizedBox(width: 6),
                                              Flexible(
                                                child: Text(
                                                  'Reward Share: $shareRewardLabel',
                                                  style: TextStyle(
                                                    color: ThemeService.textPrimary,
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w800,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          if (isCurrentUser && isMemberEligibleToRedeem)
                                            SizedBox(
                                              height: 32,
                                              child: ElevatedButton.icon(
                                                onPressed: () => _handleRedeemItem(
                                                  displayGameName,
                                                  shareRewardLabel,
                                                  0,
                                                  wallet,
                                                  activeTeams,
                                                ),
                                                icon: const Icon(
                                                  Icons.redeem_rounded,
                                                  size: 14,
                                                  color: Colors.black,
                                                ),
                                                label: Text(
                                                  'Claim $shareRewardLabel',
                                                  style: const TextStyle(
                                                    color: Colors.black,
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w900,
                                                  ),
                                                ),
                                                style: ElevatedButton.styleFrom(
                                                  backgroundColor: GamerTheme.neonGreen,
                                                  foregroundColor: Colors.black,
                                                  iconColor: Colors.black,
                                                  elevation: 0,
                                                  padding: const EdgeInsets.symmetric(
                                                    horizontal: 10,
                                                  ),
                                                  shape: RoundedRectangleBorder(
                                                    borderRadius: BorderRadius.circular(8),
                                                  ),
                                                ),
                                              ),
                                            )
                                          else if (hasMemberClaimed)
                                            IgnorePointer(
                                              ignoring: true,
                                              child: ClipRRect(
                                                borderRadius: BorderRadius.circular(8),
                                                child: ImageFiltered(
                                                  imageFilter: ImageFilter.blur(sigmaX: 1.4, sigmaY: 1.4),
                                                  child: Opacity(
                                                    opacity: 0.48,
                                                    child: SizedBox(
                                                      height: 32,
                                                      child: ElevatedButton.icon(
                                                        onPressed: null,
                                                        icon: Icon(
                                                          isMemberClaimDelivered
                                                              ? Icons.verified_rounded
                                                              : Icons.check_circle_rounded,
                                                          size: 14,
                                                          color: isDark
                                                              ? GamerTheme.neonGreen
                                                              : const Color(0xFF065F46),
                                                        ),
                                                        label: Text(
                                                          isMemberClaimDelivered
                                                              ? 'Claimed (Delivered)'
                                                              : 'Claimed (Top-up within 4 hrs)',
                                                          style: TextStyle(
                                                            color: isDark
                                                                ? GamerTheme.neonGreen
                                                                : const Color(0xFF065F46),
                                                            fontSize: 10.8,
                                                            fontWeight: FontWeight.w900,
                                                          ),
                                                        ),
                                                        style: ElevatedButton.styleFrom(
                                                          disabledBackgroundColor: isDark
                                                              ? GamerTheme.neonGreen.withOpacity(0.16)
                                                              : const Color(0xFFD1FAE5),
                                                          disabledForegroundColor: isDark
                                                              ? GamerTheme.neonGreen
                                                              : const Color(0xFF065F46),
                                                          elevation: 0,
                                                          padding: const EdgeInsets.symmetric(
                                                            horizontal: 10,
                                                          ),
                                                          shape: RoundedRectangleBorder(
                                                            borderRadius: BorderRadius.circular(8),
                                                            side: BorderSide(
                                                              color: isDark
                                                                  ? GamerTheme.neonGreen.withOpacity(0.6)
                                                                  : const Color(0xFF059669),
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            )
                                          else if (!isMemberEligibleToRedeem)
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 9,
                                                vertical: 4,
                                              ),
                                              decoration: BoxDecoration(
                                                color: isDark
                                                    ? const Color(0xFFFFB800).withOpacity(0.14)
                                                    : const Color(0xFFFEF3C7),
                                                borderRadius: BorderRadius.circular(8),
                                                border: Border.all(
                                                  color: isDark
                                                      ? const Color(0xFFFFB800).withOpacity(0.45)
                                                      : const Color(0xFFD97706),
                                                ),
                                              ),
                                              child: Text(
                                                isRankOne
                                                    ? '🔒 Locked (Unlocks Week End / Monday)'
                                                    : '🔒 Locked (Rank #1 at Week End Required)',
                                                style: TextStyle(
                                                  color: isDark
                                                      ? const Color(0xFFFFB800)
                                                      : const Color(0xFF92400E),
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w900,
                                                ),
                                              ),
                                            )
                                          else
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 9,
                                                vertical: 4,
                                              ),
                                              decoration: BoxDecoration(
                                                color: isDark
                                                    ? GamerTheme.neonGreen.withOpacity(0.14)
                                                    : const Color(0xFFD1FAE5),
                                                borderRadius: BorderRadius.circular(8),
                                                border: Border.all(
                                                  color: isDark
                                                      ? GamerTheme.neonGreen.withOpacity(0.45)
                                                      : const Color(0xFF059669),
                                                ),
                                              ),
                                              child: Text(
                                                '🎁 Claim Ready (Member)',
                                                style: TextStyle(
                                                  color: isDark
                                                      ? GamerTheme.neonGreen
                                                      : const Color(0xFF065F46),
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w900,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            );
                          }).toList(),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 4. Direct Personal-to-Team Contribution Box on Team Profile Wallet Page
              _buildManualTeamContributionBox(primaryTeam, wallet),
              const SizedBox(height: 14),

              // 5. Quick Actions: Open Full Team Profile & Weekly Leaderboard
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => TeamProfileScreen(
                              teamId: primaryTeam.id,
                              team: primaryTeam,
                            ),
                          ),
                        );
                        _loadUserTeams();
                      },
                      icon: Icon(
                        Icons.open_in_new_rounded,
                        size: 16,
                        color: isDark ? GamerTheme.neonGreen : const Color(0xFF047857),
                      ),
                      label: Text(
                        'Full Team Profile',
                        style: TextStyle(
                          color: isDark ? GamerTheme.neonGreen : const Color(0xFF047857),
                          fontWeight: FontWeight.w900,
                          fontSize: 12,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: isDark ? Colors.transparent : const Color(0xFFECFDF5),
                        side: BorderSide(
                          color: isDark
                              ? GamerTheme.neonGreen.withOpacity(0.55)
                              : const Color(0xFF059669),
                          width: 1.2,
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => const LeaderboardScreen()),
                        );
                      },
                      icon: Icon(
                        Icons.emoji_events_rounded,
                        size: 16,
                        color: isDark ? const Color(0xFFFFD700) : const Color(0xFFB45309),
                      ),
                      label: Text(
                        'Top Teams Rank',
                        style: TextStyle(
                          color: isDark ? const Color(0xFFFFD700) : const Color(0xFFB45309),
                          fontWeight: FontWeight.w900,
                          fontSize: 12,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: isDark ? Colors.transparent : const Color(0xFFFFFBEB),
                        side: BorderSide(
                          color: isDark
                              ? const Color(0xFFFFD700).withOpacity(0.55)
                              : const Color(0xFFD97706),
                          width: 1.2,
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildBalanceCard(
    CoinWallet wallet,
    bool isDark,
    List<TeamModel> activeTeams, {
    required bool isLoadingTeams,
  }) {
    final bool hasTeam = activeTeams.isNotEmpty;
    final TeamModel? primaryTeam = hasTeam
        ? activeTeams.firstWhere(
            (t) => t.id == _selectedContributeTeamId,
            orElse: () => activeTeams.first,
          )
        : null;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: isDark ? null : ThemeService.card,
        gradient: isDark
            ? const LinearGradient(
                colors: [Color(0xFF141D2E), Color(0xFF0F1523)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              )
            : null,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: GamerTheme.neonGreen.withOpacity(0.3),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: GamerTheme.neonGreen.withOpacity(0.1),
            blurRadius: 20,
            spreadRadius: 2,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'PERSONAL G-COINS BALANCE',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.3,
                ),
              ),
              if (isLoadingTeams)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 10,
                        height: 10,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.6,
                          color: ThemeService.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Checking Team...',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                )
              else
                GestureDetector(
                  onTap: () => _switchToWalletPage(1),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: hasTeam
                          ? GamerTheme.neonGreen.withOpacity(0.15)
                          : const Color(0xFFFFB800).withOpacity(0.18),
                      borderRadius: BorderRadius.circular(6),
                    ),
                      child: Text(
                        hasTeam ? '🎁 Rewards Hub →' : '👤 Solo Wallet (Saved)',
                        style: TextStyle(
                          color: hasTeam ? GamerTheme.neonGreen : const Color(0xFFFFB800),
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            PulsingWalletBadge(
              key: _walletPulseKey,
              borderRadius: BorderRadius.circular(14),
              child: Container(
                key: _walletTargetKey,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('🪙', style: TextStyle(fontSize: 34)),
                    const SizedBox(width: 10),
                    TweenAnimationBuilder<int>(
                      tween: IntTween(
                        begin: (wallet.coins - _pendingVisualCoins)
                            .clamp(0, 999999999),
                        end: (wallet.coins - _pendingVisualCoins)
                            .clamp(0, 999999999),
                      ),
                      duration: const Duration(milliseconds: 420),
                      curve: Curves.easeOutCubic,
                      builder: (context, animatedCoins, _) {
                        return Text(
                          NumberFormat('#,###').format(animatedCoins),
                          style: const TextStyle(
                            color: Color(0xFFFFD700),
                            fontSize: 36,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1,
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            InkWell(
              onTap: () => _switchToWalletPage(1),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: const Color(0xFFFFD700).withOpacity(0.35),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('🎁', style: TextStyle(fontSize: 12)),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        primaryTeam != null
                            ? 'Swipe left or tap for Rewards (${primaryTeam.name} • UC / Diamonds) →'
                            : 'Swipe left or tap to open Rewards (Weekly & Tournament UC / Diamonds) →',
                        style: TextStyle(
                          color: isDark ? const Color(0xFFFFD700) : const Color(0xFFB45309),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

  Widget _buildTeamLoadingSkeletonCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ThemeService.border, width: 1.1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const CircularProgressIndicator(
                  strokeWidth: 2,
                  color: GamerTheme.neonGreen,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Checking Active Team Membership...',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Container(
                      height: 10,
                      width: 180,
                      decoration: BoxDecoration(
                        color: ThemeService.cardSecondary,
                        borderRadius: BorderRadius.circular(5),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            height: 34,
            width: double.infinity,
            decoration: BoxDecoration(
              color: ThemeService.cardSecondary,
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ],
      ),
    );
  }

  /// Displays either:
  /// - Loading skeleton placeholder while active team membership is resolving.
  /// - Solo User Notice: confirming personal earned coins are safely kept in Personal Wallet while explaining how to join a Free Fire or PUBG team for the 1,500 PKR weekly competition.
  /// - Active Team Summary + Manual Coin Contribution Card: allowing the user to contribute All/Max, a custom amount, or 0 (Keep in Personal Wallet) to their Team Profile.
  Widget _buildTeamMembershipStatusBanner(
    CoinWallet wallet,
    List<TeamModel> activeTeams, {
    required bool isLoadingTeams,
  }) {
    if (isLoadingTeams) {
      return _buildTeamLoadingSkeletonCard();
    }

    if (activeTeams.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFFFFB800).withOpacity(0.1),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFFFB800).withOpacity(0.5), width: 1.2),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFB800).withOpacity(0.2),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.shield_outlined, color: Color(0xFFFFB800), size: 20),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Solo Player Notice • Personal Coins 100% Safe',
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontWeight: FontWeight.w900,
                      fontSize: 13.5,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'All G-Coins you earn from watching ads (+25) or daily bonuses (+50) go directly into your Personal Wallet and remain safely stored across weekly resets. '
              'To compete for the weekly 1,500 PKR equivalent #1 Team Prize in Free Fire or PUBG Mobile (and unlock #1 team reward redemption), join or create a 4-member team.',
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              height: 36,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFFB800),
                  foregroundColor: Colors.black,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  elevation: 0,
                ),
                icon: const Icon(Icons.groups_rounded, size: 16),
                label: const Text(
                  'Join or Create a 4-Member Team 🛡️',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
                ),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const TeamsScreen()),
                  ).then((_) => _loadUserTeams());
                },
              ),
            ),
          ],
        ),
      );
    }

    final bool hasValidSelected = _selectedContributeTeamId != null &&
        activeTeams.any((t) => t.id == _selectedContributeTeamId);
    final TeamModel primaryTeam = hasValidSelected
        ? activeTeams.firstWhere((t) => t.id == _selectedContributeTeamId)
        : activeTeams.first;
    _selectedContributeTeamId = primaryTeam.id;

    final cachedStats = _teamService.getCachedTeamWeeklyStats(primaryTeam.id);
    return FutureBuilder<Map<String, dynamic>>(
      initialData: cachedStats,
      future: _getOrCreateTeamStatsFuture(primaryTeam),
      builder: (context, snap) {
        final stats = snap.data ?? cachedStats;
        final int statsWeeklyCoins = (stats?['weeklyCoins'] as num?)?.toInt() ?? 0;
        final int breakdownCoins = (stats?['memberBreakdown'] is List)
            ? (stats!['memberBreakdown'] as List).fold<int>(
                0,
                (sum, m) => sum + ((m is Map ? (m['weeklyCoins'] as num?)?.toInt() : 0) ?? 0),
              )
            : 0;
        final int teamWeeklyCoins =
            (stats != null && stats['memberBreakdown'] is List) ? breakdownCoins : statsWeeklyCoins;

        final int weeklyRank = (stats?['weeklyRank'] as num?)?.toInt() ??
            (primaryTeam.weeklyRank > 0 ? primaryTeam.weeklyRank : 1);
        final int memberCount = primaryTeam.memberCount.clamp(1, TeamModel.maxMembers);
        final int equalPkrShare = TeamService.getEqualPkrShare(memberCount);
        final String displayGameLabel = TeamService.displayGameLabel(primaryTeam.game);
        final String currencyLabel = TeamService.getGameCurrencyLabel(displayGameLabel);
        final String weekLabel = TeamService.getWeekRangeLabel();
        final bool isRankOneWinner = weeklyRank == 1 && teamWeeklyCoins > 0;
        final bool isClaimUnlocked = stats?['isClaimEligible'] == true;

        // Calculate current user's weekly contribution strictly to this team & game
        int myWeeklyContrib = 0;
        if (stats?['memberCoins'] is Map) {
          final map = stats!['memberCoins'] as Map;
          final uidClean = _userId.trim();
          final uidLower = uidClean.toLowerCase();
          final uidUuid = SupabaseService.toUuid(uidClean).toLowerCase();
          myWeeklyContrib = (map[uidClean] as num?)?.toInt() ??
              (map[uidLower] as num?)?.toInt() ??
              (map[uidUuid] as num?)?.toInt() ??
              0;
        }

        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isClaimUnlocked
                  ? GamerTheme.neonGreen.withOpacity(0.75)
                  : (isRankOneWinner
                      ? const Color(0xFFFFD700).withOpacity(0.65)
                      : GamerTheme.neonGreen.withOpacity(0.45)),
              width: 1.2,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (activeTeams.length > 1) ...[
                Text(
                  'Select Target Team for Coin Transfer (${activeTeams.length} Joined Teams):',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontWeight: FontWeight.w800,
                    fontSize: 11.2,
                  ),
                ),
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: activeTeams.map((t) {
                      final isSel = t.id == primaryTeam.id;
                      final tGame = TeamService.displayGameLabel(t.game);
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          label: Text(
                            '${t.name} [${t.tag}] • $tGame',
                            style: TextStyle(
                              color: isSel ? Colors.black : ThemeService.textPrimary,
                              fontWeight: FontWeight.w800,
                              fontSize: 11,
                            ),
                          ),
                          selected: isSel,
                          selectedColor: GamerTheme.neonGreen,
                          backgroundColor: ThemeService.cardSecondary,
                          side: BorderSide(
                            color: isSel ? GamerTheme.neonGreen : ThemeService.border,
                          ),
                          onSelected: (_) {
                            setState(() {
                              _selectedContributeTeamId = t.id;
                              _cachedStatsTeamId = null;
                              _teamWeeklyStatsFuture = null;
                            });
                          },
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: isRankOneWinner
                          ? const Color(0xFFFFD700).withOpacity(0.18)
                          : GamerTheme.neonGreen.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      isRankOneWinner ? Icons.emoji_events_rounded : Icons.verified_rounded,
                      color: isRankOneWinner ? const Color(0xFFFFD700) : GamerTheme.neonGreen,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Active Team: ${primaryTeam.name} [${primaryTeam.tag}]',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontWeight: FontWeight.w900,
                            fontSize: 13.5,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Game: $displayGameLabel • Members: $memberCount/${TeamModel.maxMembers} • ${isClaimUnlocked ? '#1 Winner Redemption Unlocked 🔓' : (isRankOneWinner ? 'Live Rank #1 • Claim Unlocks Week End (Mon) 🔒' : 'Finish #1 at Week End to Redeem ($weekLabel)')}',
                          style: TextStyle(
                            color: isClaimUnlocked
                                ? (ThemeService.isDarkMode
                                    ? GamerTheme.neonGreen
                                    : const Color(0xFF047857))
                                : (isRankOneWinner
                                    ? (ThemeService.isDarkMode
                                        ? const Color(0xFFFFB800)
                                        : const Color(0xFF92400E))
                                    : ThemeService.textSecondary),
                            fontSize: 11,
                            fontWeight: (isClaimUnlocked || isRankOneWinner)
                                ? FontWeight.w800
                                : FontWeight.normal,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: ThemeService.isDarkMode
                          ? const Color(0xFFFFD700).withOpacity(0.15)
                          : const Color(0xFFFEF3C7),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: ThemeService.isDarkMode
                            ? const Color(0xFFFFD700).withOpacity(0.5)
                            : const Color(0xFFD97706),
                      ),
                    ),
                    child: Text(
                      '${weeklyRank == 1 ? '🥇 ' : ''}Rank #$weeklyRank',
                      style: TextStyle(
                        color: ThemeService.isDarkMode
                            ? const Color(0xFFFFD700)
                            : const Color(0xFF92400E),
                        fontWeight: FontWeight.w900,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Weekly Team Coins: ${NumberFormat('#,###').format(teamWeeklyCoins)}',
                          style: TextStyle(
                            color: ThemeService.isDarkMode
                                ? const Color(0xFFFFD700)
                                : const Color(0xFFB45309),
                            fontWeight: FontWeight.w900,
                            fontSize: 12,
                          ),
                        ),
                        Text(
                          'Your Weekly Contrib: +${NumberFormat('#,###').format(myWeeklyContrib)}',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontWeight: FontWeight.w800,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Divider(
                      height: 1,
                      thickness: 0.8,
                      color: ThemeService.border,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '#1 Weekly Prize: ${NumberFormat('#,###').format(TeamService.weeklyGameRewardPkr)} PKR ($currencyLabel)',
                          style: TextStyle(
                            color: ThemeService.isDarkMode
                                ? GamerTheme.neonGreen
                                : const Color(0xFF047857),
                            fontWeight: FontWeight.w900,
                            fontSize: 11.2,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: ThemeService.card,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: ThemeService.border),
                          ),
                          child: Text(
                            'Equal Share: ${NumberFormat('#,###').format(equalPkrShare)} PKR / member',
                            style: TextStyle(
                              color: ThemeService.isDarkMode
                                  ? Colors.white
                                  : const Color(0xFF000000),
                              fontWeight: FontWeight.w800,
                              fontSize: 10.8,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Manual Personal-to-Team Contribution Controls
              _buildManualTeamContributionBox(primaryTeam, wallet),

              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(
                    Icons.open_in_new_rounded,
                    size: 14,
                    color: ThemeService.isDarkMode
                        ? GamerTheme.neonGreen
                        : const Color(0xFF047857),
                  ),
                  label: Text(
                    'View 4-Member Breakdown in Team Profile',
                    style: TextStyle(
                      color: ThemeService.isDarkMode
                          ? GamerTheme.neonGreen
                          : const Color(0xFF047857),
                      fontWeight: FontWeight.w800,
                      fontSize: 11.5,
                    ),
                  ),
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => TeamProfileScreen(
                          teamId: primaryTeam.id,
                          team: primaryTeam,
                        ),
                      ),
                    ).then((_) => _loadUserTeams());
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Interactive box inside the Wallet screen allowing the user to manually transfer/contribute
  /// personal G-Coins to their active Team Profile (`All / Max`, custom amount, or `0` to keep in Personal Wallet).
  Widget _buildManualTeamContributionBox(TeamModel team, CoinWallet wallet) {
    final int availableCoins = wallet.coins.clamp(0, 999999999);
    final String displayGameLabel = TeamService.displayGameLabel(team.game);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: ThemeService.cardSecondary.withOpacity(0.75),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GamerTheme.neonGreen.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.swap_horiz_rounded, color: GamerTheme.neonGreen, size: 18),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Contribute Personal Coins to Team ($displayGameLabel)',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 12.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Choose how many coins from your Personal Wallet (${NumberFormat('#,###').format(availableCoins)} available) to add to ${team.name}\'s weekly score. Weekly team scores reset to 0 every Monday; uncontributed coins stay safely in your Personal Wallet.',
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 11,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _contributionPresetChip(
                label: 'All / Max (${NumberFormat('#,###').format(availableCoins)})',
                isSelected: _selectedContributionMode == 'all',
                onTap: () {
                  setState(() {
                    _selectedContributionMode = 'all';
                    _customContributionCtrl.text = availableCoins.toString();
                  });
                },
              ),
              if (availableCoins >= 100)
                _contributionPresetChip(
                  label: '+100 Coins',
                  isSelected: _selectedContributionMode == '100',
                  onTap: () {
                    setState(() {
                      _selectedContributionMode = '100';
                      _customContributionCtrl.text = '100';
                    });
                  },
                ),
              if (availableCoins >= 500)
                _contributionPresetChip(
                  label: '+500 Coins',
                  isSelected: _selectedContributionMode == '500',
                  onTap: () {
                    setState(() {
                      _selectedContributionMode = '500';
                      _customContributionCtrl.text = '500';
                    });
                  },
                ),
              _contributionPresetChip(
                label: 'Keep in Personal Wallet (0)',
                isSelected: _selectedContributionMode == 'zero',
                onTap: () {
                  setState(() {
                    _selectedContributionMode = 'zero';
                    _customContributionCtrl.text = '0';
                  });
                },
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 40,
                  child: TextField(
                    controller: _customContributionCtrl,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onChanged: (val) {
                      if (_selectedContributionMode != 'custom') {
                        setState(() => _selectedContributionMode = 'custom');
                      }
                    },
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Enter amount (0 – $availableCoins)',
                      hintStyle: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.normal,
                      ),
                      prefixIcon: const Icon(
                        Icons.monetization_on_outlined,
                        color: Color(0xFFFFD700),
                        size: 17,
                      ),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      filled: true,
                      fillColor: ThemeService.card,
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
                        borderSide: const BorderSide(color: GamerTheme.neonGreen, width: 1.3),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 40,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: GamerTheme.neonGreen,
                    foregroundColor: Colors.black,
                    iconColor: Colors.black,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    elevation: 0,
                  ),
                  icon: _isContributingCoins
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.black,
                          ),
                        )
                      : const Icon(Icons.shield_rounded, size: 16, color: Colors.black),
                  label: Text(
                    _isContributingCoins ? 'Sending...' : 'Contribute',
                    style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w900, fontSize: 12),
                  ),
                  onPressed: _isContributingCoins
                      ? null
                      : () {
                          final rawText = _customContributionCtrl.text.trim();
                          final int parsed = rawText.isEmpty
                              ? (_selectedContributionMode == 'all' ? availableCoins : 0)
                              : (int.tryParse(rawText) ?? -1);
                          _handleContributeToTeam(
                            team: team,
                            wallet: wallet,
                            amount: parsed,
                          );
                        },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _contributionPresetChip({
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final bool isDark = ThemeService.isDarkMode;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? (isDark
                  ? GamerTheme.neonGreen.withOpacity(0.2)
                  : const Color(0xFFD1FAE5))
              : ThemeService.card,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected
                ? (isDark ? GamerTheme.neonGreen : const Color(0xFF059669))
                : ThemeService.border,
            width: isSelected ? 1.3 : 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected
                ? (isDark ? GamerTheme.neonGreen : const Color(0xFF065F46))
                : ThemeService.textPrimary,
            fontSize: 11,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  // Earn G-Coins and Rewards Hub action cards removed per design update.

  Widget _buildEarnCoinsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '⚡ Earn Free Coins (Added to Personal Wallet First)',
          style: TextStyle(
            color: ThemeService.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 12),
        DailyCheckInStreakCard(
          state: _dailyCheckInState,
          isClaiming: _isClaimingDaily,
          buttonKey: _dailyButtonKey,
          onClaim: _claimDailyBonus,
        ),
        const SizedBox(height: 12),
        _earnCard(
          title: 'Invite Friend & Earn Referral Coins',
          reward: '+100 Coins',
          icon: Icons.group_add_rounded,
          color: const Color(0xFFFFB800),
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const EarnCoinsScreen()),
            );
          },
        ),
      ],
    );
  }

  Widget _earnCard({
    required String title,
    required String reward,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withOpacity(0.3)),
        ),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: color.withOpacity(0.15),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: color, size: 20),
            ),
            const SizedBox(height: 8),
            Text(
              title,
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: color.withOpacity(0.2),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                reward,
                style: TextStyle(
                  color: color,
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRedeemGameCurrencySection(
    CoinWallet wallet,
    List<TeamModel> activeTeams, {
    required bool isLoadingTeams,
  }) {
    _syncSelectedGameTabsWithWinsAndTeams(
      activeTeams,
      SupabaseService.cachedRewardClaims,
    );
    final games = TeamService.supportedGames; // ['Free Fire', 'PUBG Mobile']
    if (!games.contains(_selectedGameTab)) {
      _selectedGameTab = games.first;
    }
    final String selectedNormGame = TeamService.normalizeGame(_selectedGameTab);

    // Check if the user belongs to a team strictly in _selectedGameTab
    TeamModel? matchingGameTeam;
    for (final t in activeTeams) {
      if (TeamService.isSameNormalizedGame(t.game, selectedNormGame)) {
        matchingGameTeam = t;
        break;
      }
    }
    final TeamModel? evaluatedTeam = matchingGameTeam;
    final bool hasTeamInSelectedGame = evaluatedTeam != null;
    final bool hasTeam = hasTeamInSelectedGame;
    final cachedTeamStats = evaluatedTeam != null
        ? _teamService.getCachedTeamWeeklyStats(evaluatedTeam.id)
        : null;
    final int teamRankInGame =
        (cachedTeamStats?['weeklyRank'] as num?)?.toInt() ??
            (evaluatedTeam?.weeklyRank ?? 0);
    final int teamWeeklyCoinsInGame =
        (cachedTeamStats?['weeklyCoins'] as num?)?.toInt() ??
            (evaluatedTeam?.weeklyCoins ?? 0);
    final bool isRankOneInSelectedGame = hasTeamInSelectedGame &&
        TeamService.isSameNormalizedGame(evaluatedTeam.game, selectedNormGame) &&
        teamRankInGame == 1 &&
        teamWeeklyCoinsInGame > 0;
    final String normalizedSelectedGameKey =
        CoinWalletScreen.normalizeGameKeyForClaim(_selectedGameTab);
    final String cleanUid = _userId.trim();
    final String cleanUidLower = cleanUid.toLowerCase();
    final String cleanUuidLower = cleanUid.isNotEmpty
        ? SupabaseService.toUuid(cleanUid).toLowerCase()
        : '';
    final Set<String> redeemedSelectedGameWeeks = <String>{};
    for (final c in SupabaseService.cachedRewardClaims) {
      if (TeamService.isWinProofSubmissionRow(c) ||
          TeamService.isTournamentRewardClaimRow(c)) {
        continue;
      }
      final String cWeek = (c['week_key'] ?? '').toString().trim();
      if (cWeek.isEmpty || cWeek.toLowerCase().startsWith('tourn_')) continue;
      final cUid = (c['user_id'] ?? '').toString().trim();
      final bool userMatches = cUid == cleanUid ||
          cUid.toLowerCase() == cleanUidLower ||
          (cleanUuidLower.isNotEmpty &&
              cUid.isNotEmpty &&
              SupabaseService.toUuid(cUid).toLowerCase() == cleanUuidLower);
      if (!userMatches) continue;
      final String cNormGame = TeamService.resolveClaimOrTournamentGame(
        c,
        team: matchingGameTeam,
        userTeams: activeTeams,
        allowTeamGameFallback: false,
      );
      if (cNormGame != selectedNormGame) continue;
      if (TeamService.isRedeemedOrSubmittedClaim(c)) {
        final baseW =
            cWeek.contains('_r') ? cWeek.split('_r').first.trim() : cWeek;
        if (baseW.isNotEmpty) redeemedSelectedGameWeeks.add(baseW);
        if (cWeek.isNotEmpty) redeemedSelectedGameWeeks.add(cWeek);
      }
    }
    final Map<String, dynamic>? qualifyingWeeklyEval = evaluatedTeam != null
        ? TeamService.evaluateQualifyingWeeklyRewardWin(
            team: evaluatedTeam,
            allClaims: SupabaseService.cachedRewardClaims,
            userId: cleanUid,
          )
        : null;
    final Map<String, dynamic>? qualifyingUnclaimedClaim =
        qualifyingWeeklyEval?['unclaimedClaim'] as Map<String, dynamic>?;
    final String qualifyingWk =
        (qualifyingWeeklyEval?['weekKey'] ?? '').toString().trim();
    final String qualifyingBaseWk = qualifyingWk.toLowerCase().startsWith('tourn_')
        ? TeamService.normalizeBaseTournamentWeekKey(qualifyingWk).toLowerCase()
        : qualifyingWk.toLowerCase();

    final bool isLocallyClaimedSelectedGame =
        _locallyClaimedKeys.contains('weekly|$normalizedSelectedGameKey') ||
            (qualifyingWk.isNotEmpty &&
                _locallyClaimedKeys.contains(
                  'weekly|$normalizedSelectedGameKey|${qualifyingWk.toLowerCase()}',
                )) ||
            (qualifyingBaseWk.isNotEmpty &&
                _locallyClaimedKeys.contains(
                  'weekly|$normalizedSelectedGameKey|$qualifyingBaseWk',
                ));

    final bool hasQualifyingUnclaimedInSelectedGame = evaluatedTeam != null &&
        qualifyingWeeklyEval?['hasUnclaimed'] == true &&
        qualifyingUnclaimedClaim != null &&
        !isLocallyClaimedSelectedGame;

    final bool hasCurrentUserClaimedCurrentCycleInSelectedGame =
        !hasQualifyingUnclaimedInSelectedGame &&
            (isLocallyClaimedSelectedGame ||
                qualifyingWeeklyEval?['hasClaimed'] == true ||
                (qualifyingWk.isNotEmpty &&
                    TeamService.hasUserClaimedInSession(
                      userId: cleanUid,
                      gameKey: normalizedSelectedGameKey,
                      weekKeys: [qualifyingWk, qualifyingBaseWk],
                    )));

    final bool isClaimUnlockedInSelectedGame =
        !hasCurrentUserClaimedCurrentCycleInSelectedGame &&
            hasQualifyingUnclaimedInSelectedGame;

    final bool isDark = ThemeService.isDarkMode;
    final Color amberText =
        isDark ? const Color(0xFFFFB800) : const Color(0xFFB45309);
    final Color greenText =
        isDark ? GamerTheme.neonGreen : const Color(0xFF047857);

    final int evalMemberCount =
        (evaluatedTeam?.memberCount ?? 4).clamp(1, TeamModel.maxMembers);
    final int evalEqualPkrShare = TeamService.getEqualPkrShare(evalMemberCount);

    final List<Map<String, dynamic>> gridBoxes = _selectedGameTab == 'PUBG Mobile'
        ? [
            {
              'title': '165 UC',
              'subtitle': '375 PKR Equal Share (4/4)',
              'fullTitle': '165 UC (375 PKR Share)',
              'sharePkr': 375,
              'memberTier': 4,
              'cost': 1200,
              'accent': const Color(0xFFFFB800),
            },
            {
              'title': '180 UC',
              'subtitle': '500 PKR Share (3/3)',
              'fullTitle': '180 UC (500 PKR Share)',
              'sharePkr': 500,
              'memberTier': 3,
              'cost': 1600,
              'accent': const Color(0xFFF59E0B),
            },
            {
              'title': '325 UC',
              'subtitle': '750 PKR Share (2/2)',
              'fullTitle': '325 UC (750 PKR Share)',
              'sharePkr': 750,
              'memberTier': 2,
              'cost': 2800,
              'accent': const Color(0xFFD97706),
            },
            {
              'title': '660 UC',
              'subtitle': '1,500 PKR #1 Pool (1/1)',
              'fullTitle': '660 UC (1,500 PKR #1 Pool)',
              'sharePkr': 1500,
              'memberTier': 1,
              'cost': 5400,
              'accent': const Color(0xFF10B981),
            },
          ]
        : [
            {
              'title': '130 Diamonds',
              'subtitle': '375 PKR Equal Share (4/4)',
              'fullTitle': '130 Diamonds (375 PKR Share)',
              'sharePkr': 375,
              'memberTier': 4,
              'cost': 650,
              'accent': const Color(0xFF38BDF8),
            },
            {
              'title': '200 Diamonds',
              'subtitle': '500 PKR Share (3/3)',
              'fullTitle': '200 Diamonds (500 PKR Share)',
              'sharePkr': 500,
              'memberTier': 3,
              'cost': 950,
              'accent': const Color(0xFF0EA5E9),
            },
            {
              'title': '310 Diamonds',
              'subtitle': '750 PKR Share (2/2)',
              'fullTitle': '310 Diamonds (750 PKR Share)',
              'sharePkr': 750,
              'memberTier': 2,
              'cost': 1400,
              'accent': const Color(0xFF0284C7),
            },
            {
              'title': '520 Diamonds',
              'subtitle': '1,500 PKR #1 Pool (1/1)',
              'fullTitle': '520 Diamonds (1,500 PKR #1 Pool)',
              'sharePkr': 1500,
              'memberTier': 1,
              'cost': 2200,
              'accent': const Color(0xFF10B981),
            },
          ];

    final Color headerBadgeColor = (isClaimUnlockedInSelectedGame ||
            hasCurrentUserClaimedCurrentCycleInSelectedGame)
        ? greenText
        : amberText;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: ThemeService.border,
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: headerBadgeColor.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: headerBadgeColor.withOpacity(0.45),
                  ),
                ),
                child: RewardCurrencyIcon.fromGameOrText(
                  _selectedGameTab,
                  size: 18,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Weekly #1 Team Rewards',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Free Fire (Diamonds) • PUBG Mobile (UC)',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: headerBadgeColor.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: headerBadgeColor.withOpacity(0.6),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      hasCurrentUserClaimedCurrentCycleInSelectedGame
                          ? Icons.check_circle_rounded
                          : (isClaimUnlockedInSelectedGame
                              ? Icons.lock_open_rounded
                              : (hasTeam
                                  ? Icons.emoji_events_rounded
                                  : Icons.lock_outline_rounded)),
                      size: 12,
                      color: headerBadgeColor,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isLoadingTeams
                          ? 'CHECKING...'
                          : (hasCurrentUserClaimedCurrentCycleInSelectedGame
                              ? 'CLAIMED'
                              : (isClaimUnlockedInSelectedGame
                                  ? '#1 UNLOCKED'
                                  : (isRankOneInSelectedGame
                                      ? 'LIVE #1'
                                      : (hasTeam
                                          ? '1,500 PKR'
                                          : 'JOIN TEAM')))),
                      style: TextStyle(
                        color: headerBadgeColor,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            hasCurrentUserClaimedCurrentCycleInSelectedGame
                ? 'Your $_selectedGameTab weekly #1 reward is claimed (Top-up within 4 hrs). Teammates who haven\'t claimed yet can still claim their share.'
                : (!hasTeam
                    ? 'Weekly #1 teams win a 1,500 PKR pool in $_selectedGameTab (${_selectedGameTab == 'PUBG Mobile' ? '660 UC' : '520 Diamonds'}). Join or create a team and finish Rank #1 to unlock game currency rewards.'
                    : 'Weekly #1 teams receive a 1,500 PKR pool in $_selectedGameTab (${_selectedGameTab == 'PUBG Mobile' ? '660 UC' : '520 Diamonds'}) split equally (${NumberFormat('#,###').format(evalEqualPkrShare)} PKR / member for $evalMemberCount/4 active members).'),
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 12),
          // Game selector tabs: Free Fire (Diamonds) & PUBG Mobile (UC)
          Row(
            children: games.map((game) {
              final bool isSelected = game == _selectedGameTab;
              final bool isPubgTab = game == 'PUBG Mobile';
              final Color tabAccent = isPubgTab
                  ? const Color(0xFFFFB800)
                  : const Color(0xFF38BDF8);
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(
                    right: game == games.first ? 5 : 0,
                    left: game == games.last ? 5 : 0,
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(11),
                    onTap: () => setState(() {
                      _didUserManuallySwitchWeeklyTab = true;
                      _selectedGameTab = game;
                    }),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? tabAccent.withOpacity(0.16)
                            : ThemeService.cardSecondary,
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(
                          color: isSelected
                              ? tabAccent.withOpacity(0.75)
                              : ThemeService.border,
                          width: 1.15,
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          RewardCurrencyIcon.fromGameOrText(game, size: 15),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              isPubgTab
                                  ? 'PUBG Mobile (UC)'
                                  : 'Free Fire (Diamonds)',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: isSelected
                                    ? (isDark
                                        ? Colors.white
                                        : ThemeService.textPrimary)
                                    : ThemeService.textSecondary,
                                fontWeight: FontWeight.w900,
                                fontSize: 11.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 10),
          _buildPerGameWeeklyTopTeamCard(_selectedGameTab),
          const SizedBox(height: 12),
          Column(
            children: [
              for (int rowIndex = 0; rowIndex < gridBoxes.length; rowIndex += 2) ...[
                if (rowIndex > 0) const SizedBox(height: 10),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (int col = 0;
                          col < 2 && (rowIndex + col) < gridBoxes.length;
                          col++) ...[
                        if (col > 0) const SizedBox(width: 10),
                        Expanded(
                          child: Builder(
                            builder: (context) {
                              final box = gridBoxes[rowIndex + col];
                              final String shortTitle = box['title'] as String;
                              final String shortSubtitle =
                                  box['subtitle'] as String;
                              final String fullTitle =
                                  box['fullTitle'] as String;
                              final int boxSharePkr =
                                  (box['sharePkr'] as int?) ?? 375;
                              final int cost = box['cost'] as int;
                              final Color accentColor = box['accent'] as Color;
                              final bool isMatchingShareTier =
                                  boxSharePkr == evalEqualPkrShare;
                              final bool canRedeem = !isLoadingTeams &&
                                  isClaimUnlockedInSelectedGame &&
                                  isMatchingShareTier;
                              final bool isThisTierClaimed =
                                  hasCurrentUserClaimedCurrentCycleInSelectedGame &&
                                      isMatchingShareTier;
                              final Color pillColor = isLoadingTeams
                                  ? ThemeService.textSecondary
                                  : ((canRedeem || isThisTierClaimed)
                                      ? greenText
                                      : amberText);

                                return Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(14),
                                    onTap: (!canRedeem ||
                                            evaluatedTeam == null ||
                                            qualifyingUnclaimedClaim == null)
                                        ? null
                                        : () => CoinWalletScreen
                                                .openWinnerTeamMemberClaimDialog(
                                              context: context,
                                              activeTeam: evaluatedTeam,
                                              userId: cleanUid,
                                              specificUnclaimedClaim:
                                                  qualifyingUnclaimedClaim,
                                              isTournamentReward: false,
                                              requestedGame: _selectedGameTab,
                                              onClaimSubmitted: () {
                                                if (!mounted) return;
                                                setState(() {
                                                  _locallyClaimedKeys.add(
                                                    'weekly|$normalizedSelectedGameKey',
                                                  );
                                                  if (qualifyingWk.isNotEmpty) {
                                                    _locallyClaimedKeys.add(
                                                      'weekly|$normalizedSelectedGameKey|${qualifyingWk.toLowerCase()}',
                                                    );
                                                  }
                                                  if (qualifyingBaseWk
                                                      .isNotEmpty) {
                                                    _locallyClaimedKeys.add(
                                                      'weekly|$normalizedSelectedGameKey|$qualifyingBaseWk',
                                                    );
                                                  }
                                                });
                                              },
                                            ),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 10,
                                    ),
                                    decoration: BoxDecoration(
                                      color: ThemeService.cardSecondary,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: (canRedeem || isThisTierClaimed)
                                            ? GamerTheme.neonGreen
                                                .withOpacity(0.5)
                                            : accentColor.withOpacity(0.42),
                                        width: 1.15,
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Container(
                                              width: 32,
                                              height: 32,
                                              decoration: BoxDecoration(
                                                color: accentColor
                                                    .withOpacity(0.14),
                                                borderRadius:
                                                    BorderRadius.circular(9),
                                                border: Border.all(
                                                  color: accentColor
                                                      .withOpacity(0.55),
                                                  width: 1.15,
                                                ),
                                              ),
                                              child: Center(
                                                child: RewardCurrencyIcon
                                                    .fromGameOrText(
                                                  _selectedGameTab,
                                                  size: 17,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    shortTitle,
                                                    maxLines: 2,
                                                    softWrap: true,
                                                    style: TextStyle(
                                                      color: ThemeService
                                                          .textPrimary,
                                                      fontSize: 12.8,
                                                      fontWeight:
                                                          FontWeight.w900,
                                                      height: 1.2,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 3),
                                                  Text(
                                                    shortSubtitle,
                                                    maxLines: 2,
                                                    softWrap: true,
                                                    style: TextStyle(
                                                      color: ThemeService
                                                          .textSecondary,
                                                      fontSize: 9.8,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      height: 1.25,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 10),
                                        IgnorePointer(
                                          ignoring: !canRedeem,
                                          child: ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            child: ImageFiltered(
                                              imageFilter: ImageFilter.blur(
                                                sigmaX: canRedeem ? 0.0 : 1.8,
                                                sigmaY: canRedeem ? 0.0 : 1.8,
                                              ),
                                              child: Opacity(
                                                opacity: canRedeem ? 1.0 : 0.45,
                                                child: Container(
                                                  width: double.infinity,
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 5,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: canRedeem
                                                        ? GamerTheme.neonGreen
                                                        : pillColor
                                                            .withOpacity(0.13),
                                                    borderRadius:
                                                        BorderRadius.circular(8),
                                                    border: Border.all(
                                                      color: canRedeem
                                                          ? GamerTheme.neonGreen
                                                          : pillColor
                                                              .withOpacity(
                                                                  0.42),
                                                    ),
                                                  ),
                                                  child: Row(
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .center,
                                                    children: [
                                                      Icon(
                                                        isThisTierClaimed
                                                            ? Icons
                                                                .check_circle_rounded
                                                            : (canRedeem
                                                                ? Icons
                                                                    .redeem_rounded
                                                                : Icons
                                                                    .lock_clock_rounded),
                                                        size: 11.5,
                                                        color: canRedeem
                                                            ? Colors.black
                                                            : pillColor,
                                                      ),
                                                      const SizedBox(width: 4),
                                                      Flexible(
                                                        child: Text(
                                                          isLoadingTeams
                                                              ? 'Checking...'
                                                              : (isThisTierClaimed
                                                                  ? 'Claimed'
                                                                  : (!hasTeam &&
                                                                          !canRedeem
                                                                      ? 'Join #1 Team'
                                                                      : (canRedeem
                                                                          ? 'Claim Reward'
                                                                          : (isRankOneInSelectedGame
                                                                              ? 'Live #1 • Mon'
                                                                              : 'Week End #1')))),
                                                          maxLines: 1,
                                                          softWrap: true,
                                                          style: TextStyle(
                                                            color: canRedeem
                                                                ? Colors.black
                                                                : pillColor,
                                                            fontSize: 10.2,
                                                            fontWeight:
                                                                FontWeight.w900,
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
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  /// Displays the current 7-day week's #1 Team & 1,500 PKR Equivalent Weekly Prize Pool for [game]
  Widget _buildPerGameWeeklyTopTeamCard(String game) {
    final weekLabel = TeamService.getWeekRangeLabel();
    final cachedLeaderboard = _teamService.getCachedGameWeeklyLeaderboard(game);
    final currencyLabel = TeamService.getGameCurrencyLabel(game);

    return FutureBuilder<List<Map<String, dynamic>>>(
      initialData: cachedLeaderboard,
      future: _getOrCreateGameLeaderboardFuture(game),
      builder: (context, snap) {
        final entries = snap.data ?? cachedLeaderboard ?? const [];
        final topEntry = entries.isNotEmpty ? entries.first : null;
        final String topTeamName = topEntry != null
            ? '${topEntry['teamName']} [${topEntry['teamTag']}]'
            : 'No ranked team yet';
        final int topWeeklyCoins = (topEntry?['weeklyCoins'] as int?) ?? 0;
        final int topMemberCount =
            ((topEntry?['memberCount'] as int?) ?? 4).clamp(1, 4);
        final int equalPkrShare = TeamService.getEqualPkrShare(topMemberCount);

        return Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: ThemeService.cardSecondary,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: const Color(0xFFFFD700).withOpacity(0.4),
            ),
          ),
          child: Row(
            children: [
              RewardCurrencyIcon.fromGameOrText(game, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  topEntry != null && topWeeklyCoins > 0
                      ? 'Current #1: $topTeamName • ${NumberFormat('#,###').format(topWeeklyCoins)} Coins ($equalPkrShare PKR $currencyLabel each)'
                      : '$game #1 Team ($weekLabel) wins 1,500 PKR in $currencyLabel ($equalPkrShare PKR / member).',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 10.8,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Standalone Full Passbook option/access for coin history on the G-Coins page
  Widget _buildFullPassbookAccessOption(bool isDark) {
    return Align(
      alignment: Alignment.centerRight,
      child: InkWell(
        onTap: () => CoinHistorySheet.show(context, userId: _userId),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: GamerTheme.neonGreen.withOpacity(0.14),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: GamerTheme.neonGreen.withOpacity(0.45),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.menu_book_rounded,
                size: 15,
                color: isDark ? GamerTheme.neonGreen : const Color(0xFF065F46),
              ),
              const SizedBox(width: 6),
              Text(
                'Full Passbook',
                style: TextStyle(
                  color: isDark ? GamerTheme.neonGreen : const Color(0xFF065F46),
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Strictly G-Coins Passbook & Transaction History (Shown on Left Page: G-Coins)
  Widget _buildGCoinsPassbookSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                '📜 G-Coins Passbook & History',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            TextButton(
              onPressed: () {
                CoinHistorySheet.show(context, userId: _userId);
              },
              child: const Text(
                'View Full Passbook',
                style: TextStyle(
                  color: GamerTheme.neonGreen,
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        StreamBuilder<List<CoinTransaction>>(
          stream: _transactionsStream ?? _walletService.transactionsStream(_userId),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: CircularProgressIndicator(color: GamerTheme.neonGreen),
                ),
              );
            }

            final allTxs = snapshot.data ?? const <CoinTransaction>[];
            final coinTxs = allTxs
                .where((tx) => tx.type != 'game_currency_redemption')
                .take(12)
                .toList();

            if (coinTxs.isEmpty) {
              return Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: ThemeService.card,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Center(
                  child: Text(
                    'No G-Coins transactions yet. Earn G-Coins from Daily Streak, Watch Ads, or Spin Wheel!',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: ThemeService.textSecondary, fontSize: 12),
                  ),
                ),
              );
            }

            return Column(
              children: coinTxs.map((tx) => _buildTxTile(tx)).toList(),
            );
          },
        ),
      ],
    );
  }

  /// Right Page (Page 1): Strictly A-to-Z Rewards Section (Upper: Weekly Winner Rewards by Game + Lower: Tournament Winner Rewards by Game + Claim Options & Delivery Statuses)
  Widget _buildRewardsSectionPage(
    CoinWallet wallet,
    bool isDark,
    List<TeamModel> activeTeams, {
    required bool isLoadingTeams,
  }) {
    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Prominent Post-Approval Direct Tournament Payout Banner (EasyPaisa / JazzCash / Bank IBAN)
          const TournamentPayoutBanner(
            margin: EdgeInsets.only(bottom: 6),
          ),

          // Compact Weekly Reward Claim Count Banner for the current user
          ValueListenableBuilder<int>(
            valueListenable: WeeklyClaimTrackerService.revisionNotifier,
            builder: (ctx, _, __) {
              return StreamBuilder<List<Map<String, dynamic>>>(
                stream: _allRewardClaimsStream ??
                    SupabaseService.getRealtimeRewardClaims(),
                builder: (ctx, claimsSnap) {
                  final liveClaims = <Map<String, dynamic>>[
                    ...SupabaseService.cachedRewardClaims,
                    ...(claimsSnap.data ?? const <Map<String, dynamic>>[]),
                  ];
                  final String currentWeekKey = TeamService.getWeekCycleKey();
                  final int myWeeklyCount =
                      WeeklyClaimTrackerService.getUserWeeklyClaimCount(
                    _userId,
                    liveClaims,
                    weekKey: currentWeekKey,
                  );
                  return Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: ThemeService.card,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: GamerTheme.neonGreen.withOpacity(0.45),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.analytics_rounded,
                          color: GamerTheme.neonGreen,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Weekly Rewards Claimed ($currentWeekKey)',
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontSize: 12.2,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: GamerTheme.neonGreen.withOpacity(0.16),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: GamerTheme.neonGreen.withOpacity(0.6),
                            ),
                          ),
                          child: Text(
                            '$myWeeklyCount ${myWeeklyCount == 1 ? 'time' : 'times'}',
                            style: TextStyle(
                              color: isDark
                                  ? GamerTheme.neonGreen
                                  : const Color(0xFF047857),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          ),

          // 1. Upper Section: Requirement-Based Milestone & Mission Rewards (Independent of direct tournament fee payouts)
          MilestoneMissionRewardsSection(
            userId: _userId,
            activeTeams: activeTeams,
            dailyCheckInState: _dailyCheckInState,
            adScheduleState: _adScheduleState,
            allRewardClaimsStream: _allRewardClaimsStream,
            initialGame: _selectedTournamentGameTab,
            onClaimSubmitted: () {
              if (!mounted) return;
              setState(() {});
            },
          ),
          const SizedBox(height: 14),

          // Featured Partner / Ad Sponsored card between Milestone Rewards card and "Weekly #1 Team Rewards" card (matches G-Coins tab styling)
          if (_currentWalletPage == 1)
            const NativeAdWidget(
              key: ValueKey('wallet_rewards_tab_native_ad'),
              matchFeedCardStyle: false,
              usePreloadPool: true,
              margin: EdgeInsets.only(bottom: 14),
            ),

          // Clear visual divider separating Milestone & Mission Rewards from Weekly #1 Team Rewards
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                Expanded(child: Divider(color: ThemeService.border, height: 1)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text(
                    'WEEKLY #1 TEAM LEADERBOARD REWARDS',
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                    ),
                  ),
                ),
                Expanded(child: Divider(color: ThemeService.border, height: 1)),
              ],
            ),
          ),

          // 2. Lower Section: Weekly #1 Team Winner Rewards (Clearly separated below, grouped cleanly by Game: Free Fire & PUBG Mobile)
          _buildRedeemGameCurrencySection(
            wallet,
            activeTeams,
            isLoadingTeams: isLoadingTeams,
          ),
          const SizedBox(height: 16),

          // 3. Top-Up Balance ("Coming Soon" — Zong, Ufone, Telenor, JazzCash)
          const TopUpBalanceComingSoonSection(),
          const SizedBox(height: 16),

          // 4. Team Weekly Reward Breakdown & Member Claim Statuses
          if (activeTeams.isNotEmpty) ...[
            Text(
              '🛡️ Your Team Reward Share & Member Claim Status',
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 15.5,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 8),
            _buildTeamProfileWalletPage(
              wallet,
              isDark,
              activeTeams,
              isLoadingTeams: isLoadingTeams,
              shrinkWrapForRewardsHub: true,
            ),
            const SizedBox(height: 16),
          ],

          // 5. A-to-Z Reward Claims & Top-Up Delivery Status History
          _buildRewardsOnlyHistorySection(),
        ],
      ),
    );
  }

  /// 2x2 Grid Card for PUBG Mobile (UC) & Free Fire (Diamonds) — Weekly #1 & Tournament Win Rewards (1,500 PKR Scale • +25 Pts/Win • No Coins)
  Widget _buildTournamentWinRewardsSectionCard({
    required CoinWallet wallet,
    required List<TeamModel> activeTeams,
    required bool isDark,
    required bool isLoadingTeams,
  }) {
    final TeamModel? primaryTeam = activeTeams.isNotEmpty
        ? activeTeams.firstWhere(
            (t) => t.id == _selectedContributeTeamId,
            orElse: () => activeTeams.first,
          )
        : null;
    final int teamWins = primaryTeam?.wins ?? 0;
    final int teamPoints = primaryTeam != null
        ? (primaryTeam.points > 0 ? primaryTeam.points : teamWins * 25)
        : 0;

    return StreamBuilder<List<Map<String, dynamic>>>(
      stream:
          _allRewardClaimsStream ?? SupabaseService.getRealtimeRewardClaims(),
      builder: (context, claimsSnap) {
        final List<Map<String, dynamic>> allClaims = [
          ...SupabaseService.cachedRewardClaims,
          ...(claimsSnap.data ?? const <Map<String, dynamic>>[]),
        ];
        final String cleanUid = _userId.trim();
        final String cleanUidLower = cleanUid.toLowerCase();
        final String cleanUuidLower = cleanUid.isNotEmpty
            ? SupabaseService.toUuid(cleanUid).toLowerCase()
            : '';

        // Helper to evaluate Weekly #1 or Tournament Win state for a given game ('PUBG Mobile' or 'Free Fire')
        Map<String, dynamic> evalGameCardState(
          String targetGame, {
          required bool isTournamentCard,
        }) {
          final String targetNormGame = TeamService.normalizeGame(targetGame);
          TeamModel? gameTeam;
          for (final t in activeTeams) {
            if (TeamService.isSameNormalizedGame(t.game, targetNormGame)) {
              gameTeam = t;
              break;
            }
          }
          // Strictly scope to the team matching targetGame; NEVER fall back to a primaryTeam of a different game!
          final TeamModel? effectiveTeam = gameTeam;
          final bool matchesTeamGame = effectiveTeam != null &&
              TeamService.isSameNormalizedGame(effectiveTeam.game, targetNormGame);
          final int memberCount =
              (effectiveTeam?.memberCount ?? 4).clamp(1, TeamModel.maxMembers);
          final int equalPkrShare = TeamService.getEqualPkrShare(memberCount);
          final String shareLabel =
              CoinWalletScreen.getConsistentRewardLabelForShare(
            targetGame,
            equalPkrShare,
          );
          final String normalizedKey =
              CoinWalletScreen.normalizeGameKeyForClaim(targetGame);

          if (isTournamentCard) {
            Map<String, dynamic>? unclaimedTourn;
            Map<String, dynamic>? submittedTourn;
            final Set<String> redeemedBaseKeys = <String>{};
            final Set<String> redeemedExactKeys = <String>{};
            final Set<String> excludedTournIds = <String>{};

            // 1. Collect all tournament keys already redeemed/submitted/deleted/rejected by THIS specific user (`cleanUid`)
            for (final c in allClaims) {
              final String cWeek = (c['week_key'] ?? '').toString().trim();
              if (!cWeek.toLowerCase().startsWith('tourn_')) continue;
              if (cWeek.toLowerCase().startsWith('tourn_proof_') ||
                  (c['player_uid'] ?? '').toString().trim().toUpperCase() ==
                      'WIN_PROOF') {
                continue;
              }
              final String cUid = (c['user_id'] ?? '').toString().trim();
              final bool userMatches = cUid == cleanUid ||
                  cUid.toLowerCase() == cleanUidLower ||
                  (cleanUuidLower.isNotEmpty &&
                      cUid.isNotEmpty &&
                      SupabaseService.toUuid(cUid).toLowerCase() ==
                          cleanUuidLower);
              final bool isDeletedRow =
                  SupabaseService.isRewardClaimDeletedInSession(c);
              final String status =
                  (c['status'] ?? 'pending').toString().trim().toLowerCase();
              final String baseW =
                  TeamService.normalizeBaseTournamentWeekKey(cWeek);
              final String baseLower = baseW.toLowerCase();
              final String tIdLower =
                  SupabaseService.extractTournamentIdFromKey(baseW).toLowerCase();

              // If any row for this tournament was explicitly deleted by Admin, exclude its tournament ID for all members
              if (isDeletedRow || status == 'deleted') {
                if (baseLower.isNotEmpty) redeemedBaseKeys.add(baseLower);
                if (cWeek.isNotEmpty) redeemedExactKeys.add(cWeek.toLowerCase());
                if (tIdLower.isNotEmpty) excludedTournIds.add(tIdLower);
                continue;
              }

              if (!userMatches) continue;

              // If this user's claim was rejected, delivered, completed, approved, or pending, exclude this tournament from unclaimed
              if (status == 'rejected' ||
                  TeamService.isRedeemedOrSubmittedClaim(c)) {
                if (cWeek.isNotEmpty) redeemedExactKeys.add(cWeek.toLowerCase());
                if (baseLower.isNotEmpty) redeemedBaseKeys.add(baseLower);
                if (tIdLower.isNotEmpty) excludedTournIds.add(tIdLower);
                final String cNormGame =
                    TeamService.resolveClaimOrTournamentGame(
                  c,
                  team: gameTeam,
                  userTeams: activeTeams,
                );
                if (cNormGame == targetNormGame &&
                    status != 'rejected' &&
                    TeamService.isRedeemedOrSubmittedClaim(c)) {
                  submittedTourn ??= c;
                }
              }
            }
            for (final lockedWk
                in SupabaseService.getLockedTournamentBaseWeekKeysForUser(
                  cleanUid,
                )) {
              final String lockedLower = lockedWk.toLowerCase();
              redeemedExactKeys.add(lockedLower);
              redeemedBaseKeys.add(lockedLower);
              final String lockedTid =
                  SupabaseService.extractTournamentIdFromKey(lockedWk).toLowerCase();
              if (lockedTid.isNotEmpty) excludedTournIds.add(lockedTid);
            }
            submittedTourn ??= SupabaseService.getPermanentTournamentClaimLock(
              userId: cleanUid,
              gameName: normalizedKey,
            );

            // 2. Collect ALL real persistent 'unclaimed' tournament rows belonging to THIS user (`cleanUid`) in targetGame
            final List<Map<String, dynamic>> unclaimedTournList = [];
            final Set<String> seenUnclaimedBases = <String>{};
            final Set<String> seenUnclaimedTournIds = <String>{};
            for (final c in allClaims) {
              if (TeamService.isWinProofSubmissionRow(c)) continue;
              if (SupabaseService.isRewardClaimDeletedInSession(c)) continue;
              final String cWeek = (c['week_key'] ?? '').toString().trim();
              if (!cWeek.toLowerCase().startsWith('tourn_')) continue;
              final String baseW =
                  TeamService.normalizeBaseTournamentWeekKey(cWeek);
              final String baseLower = baseW.toLowerCase();
              // Never show synthetic `_w` team-win slots, Regular/Daily tournaments,
              // or Reward Tournaments without uploaded Win Proof as unclaimed rewards.
              if (baseLower.contains('_w')) continue;
              if (TeamService.isCachedTournamentWeeklyReward(baseW) != true) {
                continue;
              }
              if (TeamService.isCachedTournamentProofApproved(
                    baseW,
                    allClaims: allClaims,
                  ) !=
                  true) {
                continue;
              }
              final String cNormGame = TeamService.resolveClaimOrTournamentGame(
                c,
                team: gameTeam,
                userTeams: activeTeams,
              );
              if (cNormGame != targetNormGame) continue;
              final String cUid = (c['user_id'] ?? '').toString().trim();
              final bool userMatches = cUid == cleanUid ||
                  cUid.toLowerCase() == cleanUidLower ||
                  (cleanUuidLower.isNotEmpty &&
                      cUid.isNotEmpty &&
                      SupabaseService.toUuid(cUid).toLowerCase() ==
                          cleanUuidLower);
              if (!userMatches) continue;
              if (TeamService.isUnclaimedRewardClaim(c)) {
                final String tIdLower =
                    SupabaseService.extractTournamentIdFromKey(baseW).toLowerCase();
                final bool alreadyClaimedInSession =
                    TeamService.hasUserClaimedInSession(
                  userId: cleanUid,
                  gameKey: normalizedKey,
                  weekKeys: [cWeek, baseW],
                );
                if (!alreadyClaimedInSession &&
                    !redeemedExactKeys.contains(cWeek.toLowerCase()) &&
                    !redeemedBaseKeys.contains(baseLower) &&
                    (tIdLower.isEmpty || !excludedTournIds.contains(tIdLower)) &&
                    !seenUnclaimedBases.contains(baseLower) &&
                    (tIdLower.isEmpty || !seenUnclaimedTournIds.contains(tIdLower)) &&
                    !SupabaseService.isTournamentClaimLockedForUser(
                      userId: cleanUid,
                      weekKey: baseW,
                      gameName: normalizedKey,
                    )) {
                  seenUnclaimedBases.add(baseLower);
                  if (tIdLower.isNotEmpty) seenUnclaimedTournIds.add(tIdLower);
                  unclaimedTournList.add(Map<String, dynamic>.from(c));
                  unclaimedTourn ??= c;
                }
              }
            }

            // 3. Also discover real tournament wins from teammates' `tourn_` rows for any of the user's teams
            // (only for genuine non-synthetic tournament IDs that have NOT been deleted, rejected, or claimed by this user)
            String? unclaimedTeamTournBaseKey;
            TeamModel? matchedTeamFromTourn = effectiveTeam;
            final List<TeamModel> candidateTeamsForTourn =
                effectiveTeam != null ? <TeamModel>[effectiveTeam] : activeTeams;
            for (final candTeam in candidateTeamsForTourn) {
              final String effTeamIdLower = candTeam.id.trim().toLowerCase();
              final String effTeamUuidLower =
                  SupabaseService.toUuid(candTeam.id).toLowerCase();
              final String effTeamNameLower =
                  candTeam.name.trim().toLowerCase();
              for (final c in allClaims) {
                if (TeamService.isWinProofSubmissionRow(c)) continue;
                if (SupabaseService.isRewardClaimDeletedInSession(c)) continue;
                final String cWeek = (c['week_key'] ?? '').toString().trim();
                if (!cWeek.toLowerCase().startsWith('tourn_')) continue;
                final String baseW =
                    TeamService.normalizeBaseTournamentWeekKey(cWeek);
                final String baseLower = baseW.toLowerCase();
                // Skip synthetic `_w` rows, Regular/Daily tournaments, and Reward Tournaments without uploaded Win Proof
                if (baseLower.isEmpty || baseLower.contains('_w')) continue;
                if (TeamService.isCachedTournamentWeeklyReward(baseW) != true) {
                  continue;
                }
                if (TeamService.isCachedTournamentProofApproved(
                      baseW,
                      allClaims: allClaims,
                    ) !=
                    true) {
                  continue;
                }
                final String cNormGame = TeamService.resolveClaimOrTournamentGame(
                  c,
                  team: candTeam,
                  userTeams: activeTeams,
                );
                if (cNormGame != targetNormGame) continue;
                final String cStatus =
                    (c['status'] ?? '').toString().trim().toLowerCase();
                if (cStatus == 'rejected' || cStatus == 'deleted') continue;
                final String cTeamId =
                    (c['team_id'] ?? '').toString().trim().toLowerCase();
                final String cTeamUuid = cTeamId.isNotEmpty
                    ? SupabaseService.toUuid(cTeamId).toLowerCase()
                    : '';
                final String cTeamName =
                    (c['team_name'] ?? '').toString().trim().toLowerCase();
                final bool sameTeam = (cTeamId.isNotEmpty &&
                        (cTeamId == effTeamIdLower ||
                            cTeamUuid == effTeamUuidLower)) ||
                    (effTeamNameLower.isNotEmpty &&
                        (cTeamName == effTeamNameLower ||
                            cTeamName.startsWith('$effTeamNameLower [')));
                if (!sameTeam) continue;
                matchedTeamFromTourn ??= candTeam.copyWith(game: targetGame);
                // Only discover as unclaimed if the teammate row itself is active 'unclaimed'
                if (!TeamService.isUnclaimedRewardClaim(c)) continue;
                final String tIdLower =
                    SupabaseService.extractTournamentIdFromKey(baseW).toLowerCase();
                final bool alreadyClaimedInSession =
                    TeamService.hasUserClaimedInSession(
                  userId: cleanUid,
                  gameKey: normalizedKey,
                  weekKeys: [baseW],
                );
                if (!alreadyClaimedInSession &&
                    !redeemedBaseKeys.contains(baseLower) &&
                    (tIdLower.isEmpty || !excludedTournIds.contains(tIdLower)) &&
                    !seenUnclaimedBases.contains(baseLower) &&
                    (tIdLower.isEmpty || !seenUnclaimedTournIds.contains(tIdLower)) &&
                    !SupabaseService.isTournamentClaimLockedForUser(
                      userId: cleanUid,
                      weekKey: baseW,
                      gameName: normalizedKey,
                    )) {
                  seenUnclaimedBases.add(baseLower);
                  if (tIdLower.isNotEmpty) seenUnclaimedTournIds.add(tIdLower);
                  unclaimedTeamTournBaseKey ??= baseW;
                  unclaimedTournList.add({
                    ...Map<String, dynamic>.from(c),
                    'id': '',
                    'user_id': cleanUid,
                    'week_key': '${baseW}_u$cleanUid',
                    'status': 'unclaimed',
                  });
                }
              }
            }

            TeamModel? resolvedTeam = effectiveTeam ?? matchedTeamFromTourn;
            if (resolvedTeam == null && (unclaimedTourn != null || submittedTourn != null)) {
              final Map<String, dynamic> refClaim = (unclaimedTourn ?? submittedTourn)!;
              final String cTeamId = (refClaim['team_id'] ?? '').toString().trim();
              final String cTeamIdLower = cTeamId.toLowerCase();
              final String cTeamUuidLower =
                  cTeamId.isNotEmpty ? SupabaseService.toUuid(cTeamId).toLowerCase() : '';
              final String cTeamName = (refClaim['team_name'] ?? '').toString().trim();
              final String cTeamNameLower = cTeamName.toLowerCase();
              for (final t in activeTeams) {
                final String tIdLower = t.id.trim().toLowerCase();
                final String tUuidLower = SupabaseService.toUuid(t.id).toLowerCase();
                final String tNameLower = t.name.trim().toLowerCase();
                if ((cTeamIdLower.isNotEmpty &&
                        (cTeamIdLower == tIdLower || cTeamUuidLower == tUuidLower)) ||
                    (tNameLower.isNotEmpty &&
                        (cTeamNameLower == tNameLower ||
                            cTeamNameLower.startsWith('$tNameLower [')))) {
                  resolvedTeam = t.copyWith(game: targetGame);
                  break;
                }
              }
              if (resolvedTeam == null && activeTeams.length == 1) {
                resolvedTeam = activeTeams.first.copyWith(game: targetGame);
              }
              resolvedTeam ??= TeamModel(
                id: cTeamId.isNotEmpty ? cTeamId : 'tourn_team',
                name: cTeamName.isNotEmpty ? cTeamName : 'Winning Team',
                tag: cTeamName.length >= 3
                    ? cTeamName.substring(0, 3).toUpperCase()
                    : 'WIN',
                game: targetGame,
                leaderId: cleanUid,
                leaderName: 'Winner',
                members: [cleanUid],
                wins: 1,
                points: 25,
                createdAt: DateTime.now(),
              );
            }

            final int resolvedMemberCount =
                (resolvedTeam?.memberCount ?? memberCount).clamp(1, TeamModel.maxMembers);
            final int resolvedEqualPkrShare =
                TeamService.getEqualPkrShare(resolvedMemberCount);
            final String resolvedShareLabel =
                CoinWalletScreen.getConsistentRewardLabelForShare(
              targetGame,
              resolvedEqualPkrShare,
            );

            final bool effectiveMatchesGame = matchesTeamGame ||
                unclaimedTourn != null ||
                submittedTourn != null ||
                unclaimedTournList.isNotEmpty;

            if (unclaimedTourn == null && unclaimedTournList.isNotEmpty) {
              unclaimedTourn = unclaimedTournList.first;
            }

            final String defaultTournWk = 'tourn_win';
            final String targetTournWeekKey = unclaimedTourn != null
                ? (unclaimedTourn['week_key'] ?? '').toString().trim()
                : (unclaimedTeamTournBaseKey ?? defaultTournWk);
            final String targetBaseTournWeekKey =
                TeamService.normalizeBaseTournamentWeekKey(targetTournWeekKey);
            final String targetTidLower =
                SupabaseService.extractTournamentIdFromKey(targetBaseTournWeekKey)
                    .toLowerCase();
            final bool hasExplicitUnclaimedTourn =
                unclaimedTournList.isNotEmpty &&
                !targetBaseTournWeekKey.toLowerCase().contains('_w');

            final bool sessionClaimed = TeamService.hasUserClaimedInSession(
                  userId: cleanUid,
                  gameKey: normalizedKey,
                  weekKeys: [
                    targetTournWeekKey,
                    targetBaseTournWeekKey,
                  ],
                ) ||
                (targetTournWeekKey.isNotEmpty &&
                    _locallyClaimedKeys.contains(
                      'tourn|$normalizedKey|${targetTournWeekKey.toLowerCase()}',
                    )) ||
                (targetBaseTournWeekKey.isNotEmpty &&
                    _locallyClaimedKeys.contains(
                      'tourn|$normalizedKey|${targetBaseTournWeekKey.toLowerCase()}',
                    ));

            final bool hasPermanentLockForTarget =
                SupabaseService.isTournamentClaimLockedForUser(
                  userId: cleanUid,
                  weekKey: targetBaseTournWeekKey,
                  gameName: normalizedKey,
                ) ||
                redeemedBaseKeys.contains(targetBaseTournWeekKey.toLowerCase()) ||
                (targetTidLower.isNotEmpty &&
                    excludedTournIds.contains(targetTidLower));

            final bool hasUnclaimedTournamentForMe =
                hasExplicitUnclaimedTourn &&
                !hasPermanentLockForTarget &&
                !sessionClaimed;

            final bool isClaimed = !hasUnclaimedTournamentForMe &&
                (hasPermanentLockForTarget ||
                    submittedTourn != null ||
                    redeemedBaseKeys.isNotEmpty ||
                    sessionClaimed);
            final Map<String, dynamic>? targetLockRec =
                SupabaseService.getPermanentTournamentClaimLock(
                  userId: cleanUid,
                  weekKey: targetBaseTournWeekKey,
                  gameName: normalizedKey,
                ) ??
                SupabaseService.getPermanentTournamentClaimLock(
                  userId: cleanUid,
                  gameName: normalizedKey,
                );
            final bool isDelivered = isClaimed &&
                ((submittedTourn?['status'] ?? '').toString().toLowerCase() ==
                        'delivered' ||
                    (targetLockRec?['status'] ?? '').toString().toLowerCase() ==
                        'delivered');
            final bool canClaim = resolvedTeam != null &&
                effectiveMatchesGame &&
                hasUnclaimedTournamentForMe;
            final int unclaimedWinCount =
                canClaim ? unclaimedTournList.length : 0;

            return {
              'team': resolvedTeam,
              'matchesTeamGame': effectiveMatchesGame,
              'shareLabel': resolvedShareLabel,
              'equalPkrShare': resolvedEqualPkrShare,
              'isClaimed': isClaimed,
              'isDelivered': isDelivered,
              'canClaim': canClaim,
              'unclaimedWinCount': unclaimedWinCount,
              'unclaimedTournList': unclaimedTournList,
              'unclaimedClaim': unclaimedTourn,
              'submittedClaim': submittedTourn,
              'weekKey': targetTournWeekKey,
            };
          } else {
            // Weekly #1 Reward State for targetGame
            final Set<String> redeemedWeeks = <String>{};
            Map<String, dynamic>? submittedWeekly;
            for (final c in allClaims) {
              if (TeamService.isWinProofSubmissionRow(c) ||
                  TeamService.isTournamentRewardClaimRow(c)) {
                continue;
              }
              final String cWeek = (c['week_key'] ?? '').toString().trim();
              if (cWeek.isEmpty || cWeek.toLowerCase().startsWith('tourn_')) continue;
              final String cNormGame = TeamService.resolveClaimOrTournamentGame(
                c,
                team: gameTeam,
                userTeams: activeTeams,
              );
              if (cNormGame != targetNormGame) continue;
              final String cUid = (c['user_id'] ?? '').toString().trim();
              final bool userMatches = cUid == cleanUid ||
                  cUid.toLowerCase() == cleanUidLower ||
                  (cleanUuidLower.isNotEmpty &&
                      cUid.isNotEmpty &&
                      SupabaseService.toUuid(cUid).toLowerCase() ==
                          cleanUuidLower);
              if (!userMatches) continue;
              if (TeamService.isRedeemedOrSubmittedClaim(c)) {
                final String baseW = cWeek.contains('_r')
                    ? cWeek.split('_r').first.trim()
                    : cWeek;
                if (baseW.isNotEmpty) redeemedWeeks.add(baseW);
                if (cWeek.isNotEmpty) redeemedWeeks.add(cWeek);
                submittedWeekly ??= c;
              }
            }
            final bool isWeeklyWindowOpen = TeamService.isWeeklyClaimWindowOpen();
            final String concludedWk = TeamService.getConcludedWeekKey();
            final bool isStrictMember = effectiveTeam != null &&
                TeamService.isUserStrictMemberOfTeam(effectiveTeam, cleanUid);
            Map<String, dynamic>? unclaimedWeekly;
            if (isWeeklyWindowOpen && isStrictMember) {
              for (final c in allClaims) {
                if (TeamService.isWinProofSubmissionRow(c) ||
                    TeamService.isTournamentRewardClaimRow(c)) {
                  continue;
                }
                final String cWeek = (c['week_key'] ?? '').toString().trim();
                final String baseW =
                    cWeek.contains('_r') ? cWeek.split('_r').first.trim() : cWeek;
                if (baseW != concludedWk ||
                    !TeamService.isConcludedWeeklyCycleKey(baseW)) {
                  continue;
                }
                if (!TeamService.isUnclaimedRewardClaim(c)) continue;
                final String cNormGame = TeamService.resolveClaimOrTournamentGame(
                  c,
                  team: gameTeam,
                  userTeams: activeTeams,
                );
                if (cNormGame != targetNormGame) continue;
                if (effectiveTeam != null &&
                    !TeamService.claimStrictlyMatchesTeam(c, effectiveTeam)) {
                  continue;
                }
                final String cUid = (c['user_id'] ?? '').toString().trim();
                final bool userMatches = cUid == cleanUid ||
                    cUid.toLowerCase() == cleanUidLower ||
                    (cleanUuidLower.isNotEmpty &&
                        cUid.isNotEmpty &&
                        SupabaseService.toUuid(cUid).toLowerCase() ==
                            cleanUuidLower);
                if (!userMatches) continue;
                if (!redeemedWeeks.contains(baseW) &&
                    !redeemedWeeks.contains(cWeek)) {
                  unclaimedWeekly = c;
                  break;
                }
              }
            }

            final Map<String, dynamic>? cachedStats =
                (effectiveTeam != null && matchesTeamGame)
                    ? _teamService.getCachedTeamWeeklyStats(effectiveTeam.id)
                    : null;
            final Map<String, dynamic>? cycleEval =
                (effectiveTeam != null && matchesTeamGame)
                    ? TeamService.evaluateTeamRewardCycleReset(
                        team: effectiveTeam,
                        allClaims: allClaims,
                        weekKey: TeamService.getWeekCycleKey(),
                      )
                    : null;
            final String evalActiveWk =
                (cycleEval?['activeCycleWeekKey'] ?? '').toString().trim();
            final String activeWk =
                (evalActiveWk == concludedWk &&
                        TeamService.isConcludedWeeklyCycleKey(evalActiveWk))
                    ? evalActiveWk
                    : concludedWk;

            final bool isClaimed = (activeWk.isNotEmpty &&
                    redeemedWeeks.contains(activeWk)) ||
                (concludedWk.isNotEmpty &&
                    redeemedWeeks.contains(concludedWk)) ||
                TeamService.hasUserClaimedInSession(
                  userId: cleanUid,
                  gameKey: normalizedKey,
                  weekKeys: [activeWk, concludedWk],
                );
            final bool isDelivered =
                (submittedWeekly?['status'] ?? '').toString().toLowerCase() ==
                    'delivered';
            final bool hasConcludedCycle = isWeeklyWindowOpen &&
                isStrictMember &&
                ((cycleEval?['hasActiveTeamRewardCycle'] as bool?) ?? false) &&
                evalActiveWk == concludedWk &&
                TeamService.isConcludedWeeklyCycleKey(evalActiveWk);
            final bool canClaim = !isClaimed &&
                isWeeklyWindowOpen &&
                isStrictMember &&
                (unclaimedWeekly != null ||
                    hasConcludedCycle ||
                    (matchesTeamGame &&
                        (cachedStats?['isClaimEligible'] == true)));

            return {
              'team': effectiveTeam,
              'matchesTeamGame': matchesTeamGame,
              'shareLabel': shareLabel,
              'equalPkrShare': equalPkrShare,
              'isClaimed': isClaimed,
              'isDelivered': isDelivered,
              'canClaim': canClaim,
              'unclaimedClaim': unclaimedWeekly,
              'weekKey': activeWk,
            };
          }
        }

        _syncSelectedGameTabsWithWinsAndTeams(activeTeams, allClaims);
        final games = TeamService.supportedGames; // ['Free Fire', 'PUBG Mobile']
        if (!games.contains(_selectedTournamentGameTab)) {
          _selectedTournamentGameTab = games.first;
        }
        final Map<String, dynamic> selectedTournState =
            evalGameCardState(_selectedTournamentGameTab, isTournamentCard: true);
        final bool canClaimTournInSelectedGame =
            selectedTournState['canClaim'] == true;
        final int unclaimedTournCount =
            (selectedTournState['unclaimedWinCount'] as int?) ??
                (canClaimTournInSelectedGame ? 1 : 0);
        final List<Map<String, dynamic>> unclaimedTournItems =
            ((selectedTournState['unclaimedTournList'] as List?) ?? const [])
                .map((e) => Map<String, dynamic>.from(e as Map))
                .toList();
        final bool isClaimedTournInSelectedGame =
            selectedTournState['isClaimed'] == true;
        final bool isDeliveredTournInSelectedGame =
            selectedTournState['isDelivered'] == true;
        final TeamModel? targetTournTeam =
            selectedTournState['team'] as TeamModel?;
        final int selectedGameTeamWins = targetTournTeam?.wins ?? 0;
        final int selectedGameTeamPoints = targetTournTeam != null
            ? (targetTournTeam.points > 0
                ? targetTournTeam.points
                : selectedGameTeamWins * 25)
            : 0;
        final Map<String, dynamic>? activeClaimRow =
            (selectedTournState['unclaimedClaim'] ??
                    selectedTournState['submittedClaim'])
                as Map<String, dynamic>?;
        final int claimRowSharePkr = int.tryParse(
                (activeClaimRow?['share_amount_pkr'] ??
                        activeClaimRow?['share_pkr'] ??
                        '')
                    .toString()) ??
            0;
        final int activeTournSharePkr = (claimRowSharePkr == 375 ||
                claimRowSharePkr == 500 ||
                claimRowSharePkr == 750 ||
                claimRowSharePkr == 1500)
            ? claimRowSharePkr
            : ((selectedTournState['equalPkrShare'] as int?) ?? 375);

        final Color goldColor =
            isDark ? const Color(0xFFFFB800) : const Color(0xFFB45309);
        final Color greenColor =
            isDark ? GamerTheme.neonGreen : const Color(0xFF047857);
        final Color headerBadgeColor =
            (canClaimTournInSelectedGame || isClaimedTournInSelectedGame)
                ? greenColor
                : goldColor;

        final List<Map<String, dynamic>> tournamentTierBoxes =
            _selectedTournamentGameTab == 'PUBG Mobile'
                ? [
                    {
                      'title': '165 UC',
                      'subtitle': '375 PKR Equal Share (4/4)',
                      'sharePkr': 375,
                      'memberTier': 4,
                      'accent': const Color(0xFFFFB800),
                    },
                    {
                      'title': '180 UC',
                      'subtitle': '500 PKR Share (3/3)',
                      'sharePkr': 500,
                      'memberTier': 3,
                      'accent': const Color(0xFFF59E0B),
                    },
                    {
                      'title': '325 UC',
                      'subtitle': '750 PKR Share (2/2)',
                      'sharePkr': 750,
                      'memberTier': 2,
                      'accent': const Color(0xFFD97706),
                    },
                    {
                      'title': '660 UC',
                      'subtitle': '1,500 PKR Winner Pool (1/1)',
                      'sharePkr': 1500,
                      'memberTier': 1,
                      'accent': const Color(0xFF10B981),
                    },
                  ]
                : [
                    {
                      'title': '130 Diamonds',
                      'subtitle': '375 PKR Equal Share (4/4)',
                      'sharePkr': 375,
                      'memberTier': 4,
                      'accent': const Color(0xFF38BDF8),
                    },
                    {
                      'title': '200 Diamonds',
                      'subtitle': '500 PKR Share (3/3)',
                      'sharePkr': 500,
                      'memberTier': 3,
                      'accent': const Color(0xFF0EA5E9),
                    },
                    {
                      'title': '310 Diamonds',
                      'subtitle': '750 PKR Share (2/2)',
                      'sharePkr': 750,
                      'memberTier': 2,
                      'accent': const Color(0xFF0284C7),
                    },
                    {
                      'title': '520 Diamonds',
                      'subtitle': '1,500 PKR Winner Pool (1/1)',
                      'sharePkr': 1500,
                      'memberTier': 1,
                      'accent': const Color(0xFF10B981),
                    },
                  ];

        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: ThemeService.border,
              width: 1.2,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: headerBadgeColor.withOpacity(0.14),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: headerBadgeColor.withOpacity(0.45),
                      ),
                    ),
                    child: Icon(
                      Icons.emoji_events_rounded,
                      color: headerBadgeColor,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Weekly Reward Tournament Claims',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontWeight: FontWeight.w900,
                            fontSize: 15.5,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Weekly Reward Matches Only • Free Fire & PUBG Mobile (1,500 PKR)',
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontWeight: FontWeight.w700,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: headerBadgeColor.withOpacity(0.16),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: headerBadgeColor.withOpacity(0.6),
                      ),
                    ),
                    child: Text(
                      isClaimedTournInSelectedGame
                          ? (isDeliveredTournInSelectedGame
                              ? 'DELIVERED ✅'
                              : 'CLAIMED ✓')
                          : (canClaimTournInSelectedGame
                              ? 'CLAIM READY ($unclaimedTournCount)'
                              : '$selectedGameTeamPoints PTS • ${selectedGameTeamWins}W'),
                      style: TextStyle(
                        color: headerBadgeColor,
                        fontWeight: FontWeight.w900,
                        fontSize: 10,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                isClaimedTournInSelectedGame
                    ? 'Your $_selectedTournamentGameTab Weekly Reward Tournament share (${NumberFormat('#,###').format(activeTournSharePkr)} PKR) has been claimed. Other unclaimed teammates can still claim their share independently.'
                    : (canClaimTournInSelectedGame
                        ? 'Your $_selectedTournamentGameTab Weekly Reward Tournament win is approved! Tap your matching ${NumberFormat('#,###').format(activeTournSharePkr)} PKR share tier card below to claim your reward.'
                        : (targetTournTeam == null
                            ? 'Winning a Weekly Reward $_selectedTournamentGameTab Tournament (8,000 G-Coins/squad • 1,500 PKR pool) unlocks your member share (${_selectedTournamentGameTab == 'PUBG Mobile' ? '660 UC' : '520 Diamonds'}). Regular / Daily tournaments award leaderboard points & G-Coins only.'
                            : 'Weekly Reward Tournament claims for ${targetTournTeam.name} [${targetTournTeam.tag}] in $_selectedTournamentGameTab unlock only for Weekly Reward matches (1,500 PKR pool). Regular / Daily matches award leaderboard points/G-Coins only.')),
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 12),
              // Clean Game Selector Tabs for Tournament Winner Rewards: Free Fire & PUBG Mobile
              Row(
                children: games.map((game) {
                  final bool isSelected = game == _selectedTournamentGameTab;
                  final bool isPubgTab = game == 'PUBG Mobile';
                  final Color tabAccent = isPubgTab
                      ? const Color(0xFFFFB800)
                      : const Color(0xFF38BDF8);
                  return Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: game == games.first ? 5 : 0,
                        left: game == games.last ? 5 : 0,
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(11),
                        onTap: () => setState(() {
                          _didUserManuallySwitchTournTab = true;
                          _selectedTournamentGameTab = game;
                        }),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? tabAccent.withOpacity(0.16)
                                : ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                              color: isSelected
                                  ? tabAccent.withOpacity(0.75)
                                  : ThemeService.border,
                              width: 1.15,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              RewardCurrencyIcon.fromGameOrText(game, size: 15),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  isPubgTab
                                      ? 'PUBG Mobile (UC)'
                                      : 'Free Fire (Diamonds)',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: isSelected
                                        ? (isDark
                                            ? Colors.white
                                            : ThemeService.textPrimary)
                                        : ThemeService.textSecondary,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              if (canClaimTournInSelectedGame && unclaimedTournCount > 0) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: greenColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: greenColor.withOpacity(0.55),
                      width: 1.2,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 28,
                            height: 28,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: greenColor,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '$unclaimedTournCount',
                              style: const TextStyle(
                                color: Colors.black,
                                fontWeight: FontWeight.w900,
                                fontSize: 13.5,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  unclaimedTournCount == 1
                                      ? '1 Unclaimed Tournament Win Reward'
                                      : '$unclaimedTournCount Unclaimed Tournament Win Rewards',
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 12.5,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  unclaimedTournCount == 1
                                      ? 'Tap Claim below to submit your tournament win reward.'
                                      : 'You have $unclaimedTournCount separate tournament win rewards ready to claim one by one.',
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 10.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (unclaimedTournItems.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            for (int idx = 0;
                                idx < unclaimedTournItems.length;
                                idx++) ...[
                              Builder(
                                builder: (context) {
                                  final item = unclaimedTournItems[idx];
                                  final String itemWk =
                                      (item['week_key'] ?? '').toString().trim();
                                  final String baseWk =
                                      TeamService.normalizeBaseTournamentWeekKey(
                                          itemWk);
                                  final String shortId = baseWk
                                      .replaceFirst(
                                          RegExp(r'^tourn_',
                                              caseSensitive: false),
                                          '')
                                      .toUpperCase();
                                  final String codeTag = shortId.length > 6
                                      ? shortId.substring(0, 6)
                                      : (shortId.isNotEmpty
                                          ? shortId
                                          : 'WIN${idx + 1}');
                                  final String tournamentName =
                                      _resolveTournamentNameForClaim(
                                    item,
                                    baseWeekKey: baseWk,
                                  );

                                  void openClaimForThisWin() {
                                    if (targetTournTeam == null) return;
                                    CoinWalletScreen
                                        .openWinnerTeamMemberClaimDialog(
                                      context: context,
                                      activeTeam: targetTournTeam,
                                      userId: cleanUid,
                                      specificUnclaimedClaim: item,
                                      isTournamentReward: true,
                                      tournamentWeekKey: itemWk,
                                      requestedGame:
                                          _selectedTournamentGameTab,
                                      onClaimSubmitted: () {
                                        if (!mounted) return;
                                        final String tournGameKey =
                                            CoinWalletScreen
                                                .normalizeGameKeyForClaim(
                                          _selectedTournamentGameTab,
                                        );
                                        setState(() {
                                          if (itemWk.isNotEmpty) {
                                            _locallyClaimedKeys.add(
                                              'tourn|$tournGameKey|${itemWk.toLowerCase()}',
                                            );
                                          }
                                          if (baseWk.isNotEmpty) {
                                            _locallyClaimedKeys.add(
                                              'tourn|$tournGameKey|${baseWk.toLowerCase()}',
                                            );
                                          }
                                        });
                                      },
                                    );
                                  }

                                  return Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      InkWell(
                                        borderRadius: BorderRadius.circular(8),
                                        onTap: targetTournTeam == null
                                            ? null
                                            : openClaimForThisWin,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: ThemeService.card,
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                              color:
                                                  greenColor.withOpacity(0.5),
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 5,
                                                  vertical: 1.5,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: greenColor
                                                      .withOpacity(0.2),
                                                  borderRadius:
                                                      BorderRadius.circular(5),
                                                ),
                                                child: Text(
                                                  '#${idx + 1}',
                                                  style: TextStyle(
                                                    color: greenColor,
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 9.5,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 5),
                                              Text(
                                                'Win #$codeTag • Claim',
                                                style: TextStyle(
                                                  color:
                                                      ThemeService.textPrimary,
                                                  fontWeight: FontWeight.w800,
                                                  fontSize: 10,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      if (tournamentName.isNotEmpty)
                                        InkWell(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          onTap: targetTournTeam == null
                                              ? null
                                              : openClaimForThisWin,
                                          child: Container(
                                            constraints: const BoxConstraints(
                                              maxWidth: 190,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 4.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: ThemeService.card,
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              border: Border.all(
                                                color:
                                                    greenColor.withOpacity(0.5),
                                              ),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.emoji_events_rounded,
                                                  size: 11.5,
                                                  color: greenColor,
                                                ),
                                                const SizedBox(width: 4),
                                                Flexible(
                                                  child: Text(
                                                    tournamentName,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      color: ThemeService
                                                          .textPrimary,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      fontSize: 10,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                    ],
                                  );
                                },
                              ),
                            ],
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Column(
                children: [
                  for (int rowIndex = 0;
                      rowIndex < tournamentTierBoxes.length;
                      rowIndex += 2) ...[
                    if (rowIndex > 0) const SizedBox(height: 10),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (int col = 0;
                              col < 2 &&
                                  (rowIndex + col) < tournamentTierBoxes.length;
                              col++) ...[
                            if (col > 0) const SizedBox(width: 10),
                            Expanded(
                              child: Builder(
                                builder: (context) {
                                  final box =
                                      tournamentTierBoxes[rowIndex + col];
                                  final String title = box['title'] as String;
                                  final String subtitle =
                                      box['subtitle'] as String;
                                  final int boxSharePkr =
                                      box['sharePkr'] as int;
                                  final Color accent = box['accent'] as Color;
                                  final bool isMatchingShareTier =
                                      boxSharePkr == activeTournSharePkr;
                                  final bool canClaimThisTier =
                                      !isLoadingTeams &&
                                          canClaimTournInSelectedGame &&
                                          isMatchingShareTier;
                                  final bool isThisTierClaimed =
                                      isClaimedTournInSelectedGame &&
                                          isMatchingShareTier;
                                  final Color statusColor = (canClaimThisTier ||
                                          isThisTierClaimed)
                                      ? greenColor
                                      : goldColor;

                                  void handleTournTierTap() {
                                    if (isLoadingTeams || isThisTierClaimed) {
                                      return;
                                    }
                                    if (canClaimThisTier &&
                                        targetTournTeam != null) {
                                      CoinWalletScreen
                                          .openWinnerTeamMemberClaimDialog(
                                        context: context,
                                        activeTeam: targetTournTeam,
                                        userId: cleanUid,
                                        specificUnclaimedClaim:
                                            selectedTournState['unclaimedClaim']
                                                as Map<String, dynamic>?,
                                        isTournamentReward: true,
                                        tournamentWeekKey:
                                            (selectedTournState['weekKey'] ??
                                                    '')
                                                .toString(),
                                        requestedGame:
                                            _selectedTournamentGameTab,
                                        onClaimSubmitted: () {
                                          if (!mounted) return;
                                          final String tournGameKey =
                                              CoinWalletScreen
                                                  .normalizeGameKeyForClaim(
                                            _selectedTournamentGameTab,
                                          );
                                          final String wk =
                                              (selectedTournState['weekKey'] ??
                                                      '')
                                                  .toString()
                                                  .trim();
                                          final String baseW = TeamService
                                              .normalizeBaseTournamentWeekKey(
                                                  wk);
                                          setState(() {
                                            if (wk.isNotEmpty) {
                                              _locallyClaimedKeys.add(
                                                'tourn|$tournGameKey|${wk.toLowerCase()}',
                                              );
                                            }
                                            if (baseW.isNotEmpty) {
                                              _locallyClaimedKeys.add(
                                                'tourn|$tournGameKey|${baseW.toLowerCase()}',
                                              );
                                            }
                                          });
                                        },
                                      );
                                    } else if (canClaimTournInSelectedGame &&
                                        !isMatchingShareTier) {
                                      ScaffoldMessenger.of(context)
                                        ..hideCurrentSnackBar()
                                        ..showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              '🏆 Your team\'s active member share is ${NumberFormat('#,###').format(activeTournSharePkr)} PKR. Tap the matching ${NumberFormat('#,###').format(activeTournSharePkr)} PKR Share card to claim!',
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w800,
                                                fontSize: 12.5,
                                              ),
                                            ),
                                            backgroundColor:
                                                const Color(0xFF0F172A),
                                            behavior: SnackBarBehavior.floating,
                                          ),
                                        );
                                    } else {
                                      ScaffoldMessenger.of(context)
                                        ..hideCurrentSnackBar()
                                        ..showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              targetTournTeam == null
                                                  ? '🏆 Join or create a $_selectedTournamentGameTab team and win an official tournament (+25 Pts) to unlock 1,500 PKR scale ${_selectedTournamentGameTab == 'PUBG Mobile' ? 'UC' : 'Diamonds'}.'
                                                  : '🏆 Win an official $_selectedTournamentGameTab tournament (+25 Leaderboard Pts • No Coins) and get proof approved to claim your $title share!',
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w800,
                                                fontSize: 12.5,
                                              ),
                                            ),
                                            backgroundColor:
                                                const Color(0xFF0F172A),
                                            behavior: SnackBarBehavior.floating,
                                          ),
                                        );
                                    }
                                  }

                                  return Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      onTap: canClaimThisTier
                                          ? handleTournTierTap
                                          : null,
                                      borderRadius: BorderRadius.circular(14),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 10,
                                        ),
                                        decoration: BoxDecoration(
                                          color: ThemeService.cardSecondary,
                                          borderRadius:
                                              BorderRadius.circular(14),
                                          border: Border.all(
                                            color: (canClaimThisTier ||
                                                    isThisTierClaimed)
                                                ? GamerTheme.neonGreen
                                                    .withOpacity(0.5)
                                                : accent.withOpacity(0.42),
                                            width: 1.15,
                                          ),
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceBetween,
                                          children: [
                                            Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Container(
                                                  width: 32,
                                                  height: 32,
                                                  decoration: BoxDecoration(
                                                    color: accent
                                                        .withOpacity(0.14),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            9),
                                                    border: Border.all(
                                                      color: accent
                                                          .withOpacity(0.55),
                                                      width: 1.15,
                                                    ),
                                                  ),
                                                  child: Center(
                                                    child: RewardCurrencyIcon
                                                        .fromGameOrText(
                                                      _selectedTournamentGameTab,
                                                      size: 17,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                        title,
                                                        maxLines: 2,
                                                        softWrap: true,
                                                        style: TextStyle(
                                                          color: ThemeService
                                                              .textPrimary,
                                                          fontSize: 12.8,
                                                          fontWeight:
                                                              FontWeight.w900,
                                                          height: 1.2,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 3),
                                                      Text(
                                                        subtitle,
                                                        maxLines: 2,
                                                        softWrap: true,
                                                        style: TextStyle(
                                                          color: ThemeService
                                                              .textSecondary,
                                                          fontSize: 9.8,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          height: 1.25,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 8),
                                            if (canClaimThisTier &&
                                                unclaimedTournCount > 0) ...[
                                              Container(
                                                width: double.infinity,
                                                margin: const EdgeInsets.only(
                                                  bottom: 5,
                                                ),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 7,
                                                  vertical: 3,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: greenColor
                                                      .withOpacity(0.16),
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                  border: Border.all(
                                                    color: greenColor
                                                        .withOpacity(0.55),
                                                  ),
                                                ),
                                                child: Row(
                                                  mainAxisAlignment:
                                                      MainAxisAlignment.center,
                                                  children: [
                                                    Container(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                        horizontal: 5,
                                                        vertical: 1,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        color: greenColor,
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(4),
                                                      ),
                                                      child: Text(
                                                        '$unclaimedTournCount',
                                                        style: const TextStyle(
                                                          color: Colors.black,
                                                          fontWeight:
                                                              FontWeight.w900,
                                                          fontSize: 9.5,
                                                        ),
                                                      ),
                                                    ),
                                                    const SizedBox(width: 5),
                                                    Flexible(
                                                      child: Text(
                                                        unclaimedTournCount == 1
                                                            ? '1 Unclaimed Win Ready'
                                                            : '$unclaimedTournCount Unclaimed Wins Ready',
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          color: greenColor,
                                                          fontWeight:
                                                              FontWeight.w900,
                                                          fontSize: 9.5,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                            IgnorePointer(
                                              ignoring: !canClaimThisTier,
                                              child: ClipRRect(
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                                child: ImageFiltered(
                                                  imageFilter: ImageFilter.blur(
                                                    sigmaX: canClaimThisTier
                                                        ? 0.0
                                                        : 2.0,
                                                    sigmaY: canClaimThisTier
                                                        ? 0.0
                                                        : 2.0,
                                                  ),
                                                  child: Opacity(
                                                    opacity: canClaimThisTier
                                                        ? 1.0
                                                        : 0.48,
                                                    child: Container(
                                                      width: double.infinity,
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                        horizontal: 8,
                                                        vertical: 5,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        color: canClaimThisTier
                                                            ? GamerTheme
                                                                .neonGreen
                                                            : statusColor
                                                                .withOpacity(
                                                                    0.13),
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(8),
                                                        border: Border.all(
                                                          color:
                                                              canClaimThisTier
                                                                  ? GamerTheme
                                                                      .neonGreen
                                                                  : statusColor
                                                                      .withOpacity(
                                                                          0.42),
                                                        ),
                                                      ),
                                                      child: Row(
                                                        mainAxisAlignment:
                                                            MainAxisAlignment
                                                                .center,
                                                        children: [
                                                          Icon(
                                                            isThisTierClaimed
                                                                ? (isDeliveredTournInSelectedGame
                                                                    ? Icons
                                                                        .verified_rounded
                                                                    : Icons
                                                                        .check_circle_rounded)
                                                                : (canClaimThisTier
                                                                    ? Icons
                                                                        .redeem_rounded
                                                                    : Icons
                                                                        .lock_rounded),
                                                            size: 11.5,
                                                            color:
                                                                canClaimThisTier
                                                                    ? Colors
                                                                        .black
                                                                    : statusColor,
                                                          ),
                                                          const SizedBox(
                                                              width: 4),
                                                          Flexible(
                                                            child: Text(
                                                              isThisTierClaimed
                                                                  ? (isDeliveredTournInSelectedGame
                                                                      ? 'Delivered'
                                                                      : 'Claimed (4h)')
                                                                  : (canClaimThisTier
                                                                      ? (unclaimedTournCount >
                                                                              1
                                                                          ? 'Redeem $title ($unclaimedTournCount)'
                                                                          : 'Redeem $title')
                                                                      : 'Redeem / Claim'),
                                                              maxLines: 1,
                                                              softWrap: true,
                                                              style: TextStyle(
                                                                color: canClaimThisTier
                                                                    ? Colors
                                                                        .black
                                                                    : statusColor,
                                                                fontSize: 10.2,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w900,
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
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  /// Strictly Reward Claims & Delivery History Section (Shown on Right Page: Rewards)
  Widget _buildRewardsOnlyHistorySection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '🎁 Reward Claims & Top-Up Delivery Status',
          style: TextStyle(
            color: ThemeService.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 10),
        StreamBuilder<List<Map<String, dynamic>>>(
          stream: _rewardClaimsStream ??
              (_userId.isNotEmpty
                  ? SupabaseService.getRealtimeRewardClaims(userId: _userId)
                  : Stream.value(const <Map<String, dynamic>>[]).asBroadcastStream()),
          builder: (context, claimsSnap) {
            final cleanUid = _userId.trim();
            final userUuid = cleanUid.isNotEmpty
                ? SupabaseService.toUuid(cleanUid).toLowerCase()
                : '';
            final rawClaims = claimsSnap.data ??
                SupabaseService.cachedRewardClaims.where((c) {
                  final rowUid = (c['user_id'] ?? '').toString().trim().toLowerCase();
                  return cleanUid.isNotEmpty &&
                      (rowUid == cleanUid.toLowerCase() || rowUid == userUuid);
                }).toList();
            final claims = rawClaims
                .where((c) =>
                    !TeamService.isWinProofSubmissionRow(c) &&
                    !TeamService.isUnclaimedRewardClaim(c))
                .toList()
              ..sort((a, b) {
                final aTs = DateTime.tryParse(
                        (a['delivered_at'] ?? a['updated_at'] ?? a['created_at'] ?? '')
                            .toString()) ??
                    DateTime.fromMillisecondsSinceEpoch(0);
                final bTs = DateTime.tryParse(
                        (b['delivered_at'] ?? b['updated_at'] ?? b['created_at'] ?? '')
                            .toString()) ??
                    DateTime.fromMillisecondsSinceEpoch(0);
                return bTs.compareTo(aTs);
              });

            if (claimsSnap.connectionState == ConnectionState.waiting &&
                !claimsSnap.hasData &&
                claims.isEmpty) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: CircularProgressIndicator(color: GamerTheme.neonGreen),
                ),
              );
            }

            if (claims.isEmpty) {
              return Container(
                width: double.infinity,
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: ThemeService.card,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Center(
                  child: Text(
                    'No submitted reward claims yet. Once you claim a Weekly #1 Team Reward or Tournament Win Reward, its 4-hour top-up delivery status and receipt will appear here.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 12,
                      height: 1.4,
                    ),
                  ),
                ),
              );
            }

            return Column(
              children: claims
                  .take(30)
                  .map((claim) => _buildRewardClaimHistoryCard(claim))
                  .toList(),
            );
          },
        ),
      ],
    );
  }

  Widget _buildRewardClaimHistoryCard(Map<String, dynamic> claim) {
    final String claimCode = (claim['claim_code'] ?? '#RW').toString();
    final String gameLabel = _displayGameNameFromKey((claim['game_name'] ?? 'free_fire').toString());
    final String playerUid = (claim['player_uid'] ?? 'N/A').toString();
    final String playerIgn = (claim['player_ign'] ?? '').toString();
    final String teamName = (claim['team_name'] ?? 'Rank #1 Team').toString();
    final String weekKey = (claim['week_key'] ?? '').toString();
    final bool isTournamentClaim = weekKey.toLowerCase().startsWith('tourn_');
    final int shareAmountPkr = (claim['share_amount_pkr'] as num?)?.toInt() ?? 375;
    final String rewardLabel = (claim['reward_label'] ?? '').toString().isNotEmpty
        ? (claim['reward_label']).toString()
        : _getConsistentRewardLabel(gameLabel, shareAmountPkr);
    final String status = (claim['status'] ?? 'pending').toString().toLowerCase();
    final String adminNote = (claim['admin_note'] ?? '').toString();
    final bool isProofExpired = SupabaseService.isProofImageExpired24h(claim);
    if (isProofExpired &&
        SupabaseService.extractProofImageUrlFromRow(claim).isNotEmpty) {
      SupabaseService.cleanupExpiredProofImages24h([claim]);
    }
    final String proofImageUrl = isProofExpired
        ? ''
        : SupabaseService.extractProofImageUrlFromRow(claim);

    final bool isMilestoneClaim =
        MilestoneRewardsService.isMilestoneClaimRow(claim);
    final MilestoneCurrencyDetails? milestoneCurrency = isMilestoneClaim
        ? MilestoneRewardsService.extractCurrencyDetails(claim)
        : null;
    final String milestoneServer =
        isMilestoneClaim ? MilestoneRewardsService.extractServerRegion(claim) : '';
    final String milestoneOrderRef = isMilestoneClaim
        ? MilestoneRewardsService.extractOrderReference(claim)
        : '';
    final String cleanDisplayAdminNote =
        adminNote.toUpperCase().startsWith('MILESTONE|')
            ? milestoneOrderRef
            : adminNote;
    final bool isDelivered =
        status == 'delivered' || status == 'completed' || status == 'sent';
    final bool isApproved = status == 'approved' || status == 'verified';
    final bool isRejected = status == 'rejected';
    final bool isDark = ThemeService.isDarkMode;

    final Color accentColor = isDelivered
        ? (isDark ? GamerTheme.neonGreen : const Color(0xFF047857))
        : (isApproved
            ? const Color(0xFF38BDF8)
            : (isRejected
                ? GamerTheme.redAccent
                : (isDark ? const Color(0xFFFFB800) : const Color(0xFF92400E))));
    final Color goldColor = isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E);
    final Color greenColor = isDark ? GamerTheme.neonGreen : const Color(0xFF047857);

    final DateTime? timestamp =
        LocalTimeUtils.tryParseLocal(claim['delivered_at'] ?? claim['created_at']);
    final String dateText = timestamp != null
        ? DateFormat('dd MMM yyyy • hh:mm a').format(timestamp.toLocal())
        : (weekKey.isNotEmpty
            ? (isMilestoneClaim
                ? 'Milestone In-Game Top-Up'
                : (isTournamentClaim ? 'Tournament Win Reward' : 'Week $weekKey'))
            : 'Recent');

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: accentColor.withOpacity(0.55),
          width: 1.3,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: accentColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  isDelivered
                      ? Icons.verified_rounded
                      : (isApproved
                          ? Icons.thumb_up_alt_rounded
                          : (isRejected
                              ? Icons.cancel_rounded
                              : Icons.hourglass_top_rounded)),
                  color: accentColor,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isMilestoneClaim
                          ? '🎯 Milestone Top-Up Reward • ${milestoneCurrency?.gameDisplay ?? gameLabel}'
                          : (isTournamentClaim
                              ? '🏆 Tournament Win Reward (+25 Pts) • $gameLabel'
                              : '🎁 Weekly #1 Team Reward • $gameLabel'),
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        RewardCurrencyIcon.fromGameOrText(gameLabel, size: 14),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            rewardLabel,
                            style: TextStyle(
                              color: accentColor,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: accentColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: accentColor.withOpacity(0.45)),
                ),
                child: Text(
                  isDelivered
                      ? (isMilestoneClaim ? '✅ Top-Up Sent' : '✅ Claim Done (Delivered)')
                      : (isApproved
                          ? '🔵 Approved • Top-Up Queue'
                          : (isRejected
                              ? '❌ Rejected'
                              : (isMilestoneClaim
                                  ? '⏳ Pending Verification'
                                  : '✅ Claim Done (Top-up within 4 hrs)'))),
                  style: TextStyle(
                    color: accentColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              InkWell(
                onTap: () => _copyToClipboard(claimCode, 'Claim ID'),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: goldColor.withOpacity(0.5)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Claim ID: $claimCode',
                        style: TextStyle(
                          color: goldColor,
                          fontWeight: FontWeight.w900,
                          fontSize: 11,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(Icons.copy_rounded, size: 12, color: goldColor),
                    ],
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Text(
                  'Game UID: $playerUid${playerIgn.isNotEmpty ? ' ($playerIgn)' : ''}',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 11,
                  ),
                ),
              ),
              if (isMilestoneClaim) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFF38BDF8).withOpacity(0.5)),
                  ),
                  child: Text(
                    'In-Game Currency: ${milestoneCurrency?.currencyDisplay ?? rewardLabel}',
                    style: const TextStyle(
                      color: Color(0xFF38BDF8),
                      fontWeight: FontWeight.w800,
                      fontSize: 11,
                    ),
                  ),
                ),
                if (milestoneServer.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: ThemeService.cardSecondary,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: ThemeService.border),
                    ),
                    child: Text(
                      'Server: $milestoneServer',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 11,
                      ),
                    ),
                  ),
              ] else ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: ThemeService.border),
                  ),
                  child: Text(
                    'Team: $teamName',
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 11,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: ThemeService.border),
                  ),
                  child: Text(
                    'Your Share: ${NumberFormat('#,###').format(shareAmountPkr)} PKR / 1,500 PKR Pool',
                    style: TextStyle(
                      color: greenColor,
                      fontWeight: FontWeight.w800,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(
              color: accentColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: accentColor.withOpacity(0.45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isDelivered
                      ? (isMilestoneClaim
                          ? 'In-Game Top-Up Completed! آپ کا ${milestoneCurrency?.currencyDisplay ?? 'ریوارڈ'} گیم اکاؤنٹ میں بھیج دیا گیا ہے۔\n(Claim ID: $claimCode • Game UID: $playerUid)'
                          : 'Reward Sent! آپ کا ریوارڈ بھیج دیا گیا ہے — براہِ کرم اپنا گیم اکاؤنٹ چیک کر لیں۔\n(Claim ID: $claimCode • Game UID: $playerUid)')
                      : (isApproved && isMilestoneClaim
                          ? 'Approved for In-Game Top-Up! No JazzCash/EasyPaisa needed — currency will be delivered directly to Game UID $playerUid${milestoneServer.isNotEmpty ? ' ($milestoneServer)' : ''}.'
                          : (isRejected
                              ? 'Claim Status: Rejected${cleanDisplayAdminNote.isNotEmpty ? ' • Note: $cleanDisplayAdminNote' : ''}'
                              : (isMilestoneClaim
                                  ? '⏳ Pending Admin Verification • Direct In-Game Top-Up • Claim ID: $claimCode • Game UID: $playerUid'
                                  : '✅ Claim Done • Pending Delivery (Top-up within 4 hrs) • Claim ID: $claimCode • Game UID: $playerUid'))),
                  style: TextStyle(
                    color: isDelivered ? greenColor : accentColor,
                    fontWeight: FontWeight.w800,
                    fontSize: 11.8,
                    height: 1.4,
                  ),
                ),
                if (isDelivered && cleanDisplayAdminNote.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    isMilestoneClaim
                        ? 'Order ID / Reference: $cleanDisplayAdminNote'
                        : 'Admin Note: $cleanDisplayAdminNote',
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 11,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (proofImageUrl.isNotEmpty) ...[
            const SizedBox(height: 10),
            _buildDeliveryProofThumbnail(
              imageUrl: proofImageUrl,
              claimCode: claimCode,
              playerUid: playerUid,
            ),
          ],
          const SizedBox(height: 6),
          Text(
            dateText,
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 10.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDeliveryProofThumbnail({
    required String imageUrl,
    required String claimCode,
    required String playerUid,
  }) {
    return InkWell(
      onTap: () => _showDeliveryProofDialog(
        imageUrl: imageUrl,
        claimCode: claimCode,
        playerUid: playerUid,
      ),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: GamerTheme.neonGreen.withOpacity(0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: GamerTheme.neonGreen.withOpacity(0.45),
            width: 1.2,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.receipt_long_rounded,
                  color: GamerTheme.neonGreen,
                  size: 16,
                ),
                const SizedBox(width: 6),
                const Expanded(
                  child: Text(
                    '📸 Delivery Proof Screenshot (Tap to View Full Screen)',
                    style: TextStyle(
                      color: GamerTheme.neonGreen,
                      fontWeight: FontWeight.w900,
                      fontSize: 11.5,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: GamerTheme.neonGreen.withOpacity(0.18),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.zoom_out_map_rounded, size: 12, color: GamerTheme.neonGreen),
                      SizedBox(width: 3),
                      Text(
                        'View',
                        style: TextStyle(
                          color: GamerTheme.neonGreen,
                          fontWeight: FontWeight.bold,
                          fontSize: 10.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: SizedBox(
                height: 135,
                width: double.infinity,
                child: Image.network(
                  imageUrl,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                    color: ThemeService.cardSecondary,
                    alignment: Alignment.center,
                    child: const Text(
                      'Unable to load delivery proof screenshot',
                      style: TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showDeliveryProofDialog({
    required String imageUrl,
    required String claimCode,
    required String playerUid,
  }) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: GamerTheme.neonGreen, width: 1.4),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: ThemeService.card,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(17)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.verified_rounded, color: GamerTheme.neonGreen, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Delivery Proof • $claimCode (UID: $playerUid)',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: ThemeService.textPrimary),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            Flexible(
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.5,
                child: Image.network(
                  imageUrl,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Padding(
                    padding: EdgeInsets.all(32),
                    child: Text(
                      'Failed to load delivery proof screenshot',
                      style: TextStyle(color: Colors.white70),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTxTile(CoinTransaction tx) {
    final bool isDark = ThemeService.isDarkMode;
    final isCredit = tx.amount > 0;
    final isWeeklyReward = tx.type == 'weekly_team_reward';
    final isTeamContribution = tx.type == 'team_weekly_contribution';
    final isRedemption = tx.type == 'game_currency_redemption' || tx.type == 'store_purchase';

    final Color color = isWeeklyReward
        ? (isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E))
        : (isTeamContribution
            ? (isDark ? GamerTheme.accentBlue : const Color(0xFF1D4ED8))
            : (isCredit
                ? (isDark ? GamerTheme.neonGreen : const Color(0xFF047857))
                : GamerTheme.redAccent));

    String statusLabel = isCredit ? 'Added to Personal Wallet' : 'Spent';
    if (isWeeklyReward) {
      statusLabel = 'Weekly #1 Prize Share';
    } else if (isTeamContribution) {
      statusLabel = 'Contributed to Team';
    } else if (isRedemption) {
      statusLabel = 'Claim Done (Top-up within 4 hrs)';
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isWeeklyReward
              ? const Color(0xFFFFD700).withOpacity(0.45)
              : (isTeamContribution
                  ? GamerTheme.accentBlue.withOpacity(0.45)
                  : ThemeService.border),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: color.withOpacity(0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              isWeeklyReward
                  ? Icons.emoji_events_rounded
                  : (isTeamContribution
                      ? Icons.shield_rounded
                      : (isCredit ? Icons.add_rounded : Icons.redeem_rounded)),
              color: color,
              size: 18,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tx.title,
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (tx.description.isNotEmpty && tx.description != tx.title) ...[
                  const SizedBox(height: 4),
                  Text(
                    tx.description,
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 11.2,
                      height: 1.35,
                    ),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                const SizedBox(height: 5),
                Text(
                  DateFormat('dd MMM • hh:mm a').format(tx.timestamp.toLocal()),
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 10.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${isCredit ? '+' : ''}${tx.amount} G-Coins',
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w900,
                  fontSize: 13.5,
                ),
              ),
              const SizedBox(height: 5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  statusLabel,
                  style: TextStyle(
                    color: color.withOpacity(0.95),
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Google Play Policy-Compliant In-App Explanatory Notice & Privacy Disclosure
  Widget _buildPlayPolicyDisclosureCard() {
    return Container(
      width: double.infinity,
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
              const Icon(Icons.policy_rounded, color: Color(0xFF1877F2), size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'How G-Coins, 1,500 PKR Weekly Team Prize & Privacy Work',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 13.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _disclosureBullet(
            '1. Weekly (7-Day) Cycle, Two Games & 1,500 PKR Equivalent Prize:',
            'The weekly team competition runs on a 7-day cycle (Monday 00:00 UTC – Sunday 23:59 UTC) focused on Free Fire and PUBG Mobile. At the end of each week, the #1 team in Free Fire and the #1 team in PUBG Mobile each receive 1,500 PKR equivalent in that game\'s in-game currency (Free Fire Diamonds or PUBG UC), divided equally among that winning #1 team\'s active members (up to 4 members per team).',
          ),
          const SizedBox(height: 6),
          _disclosureBullet(
            '2. Personal Wallet First + Manual Team Contribution:',
            'All G-Coins earned from watching ads (+25), daily bonuses (+50), or activities go directly into your Personal Wallet first. Inside this Wallet screen, you choose how many personal coins to contribute to your active Team Profile for the weekly competition (All / Max, a custom amount, or keep them in your Personal Wallet / contribute 0).',
          ),
          const SizedBox(height: 6),
          _disclosureBullet(
            '3. Winner-Only Redemption, Personal Coin Safety & Weekly Reset:',
            'Weekly game-currency reward redemption is unlocked strictly for members of the #1 team in that game for that weekly cycle. Non-#1 teams\' and solo players\' personal G-Coins remain 100% safe in their Personal Wallet balance and history. Weekly team coin scores and weekly member contributions reset to 0 at the start of each new weekly cycle while preserving past results.',
          ),
          const SizedBox(height: 6),
          _disclosureBullet(
            '4. Privacy & Data Minimization (Play Policy):',
            'In team views and weekly leaderboards, only public gaming display names/handles, team rank, and coin contribution figures are shown. Private or sensitive personal data (such as email addresses, phone numbers, real names/addresses, or account credentials) is never exposed to other users.',
          ),
        ],
      ),
    );
  }

  Widget _disclosureBullet(String heading, String body) {
    final bool isDark = ThemeService.isDarkMode;
    final Color noteColor = isDark ? Colors.white : const Color(0xFF000000);
    return RichText(
      text: TextSpan(
        style: TextStyle(
          color: noteColor,
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
          height: 1.4,
        ),
        children: [
          TextSpan(
            text: '$heading ',
            style: TextStyle(
              color: noteColor,
              fontWeight: FontWeight.w900,
            ),
          ),
          TextSpan(text: body),
        ],
      ),
    );
  }
}

/// Preserves scroll position and distinct Native Ad instance lifecycle when
/// switching between the G-Coins and Rewards pages in [CoinWalletScreen].
class _WalletKeepAlivePage extends StatefulWidget {
  final Widget child;

  const _WalletKeepAlivePage({
    super.key,
    required this.child,
  });

  @override
  State<_WalletKeepAlivePage> createState() => _WalletKeepAlivePageState();
}

class _WalletKeepAlivePageState extends State<_WalletKeepAlivePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
