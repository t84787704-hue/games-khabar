import "dart:io";
import "dart:async";
import "dart:convert";
import "package:flutter/foundation.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:supabase_flutter/supabase_flutter.dart";
import "../models/team_model.dart";
import "../models/coin_wallet_model.dart";
import "../models/tournament_prize_distribution.dart";
import "supabase_service.dart";
import "gamer_auth_service.dart";
import "coin_wallet_service.dart";
import "wallet_repository.dart";
import "notification_service.dart";
import "tournament_payout_service.dart";

/// Service to manage teams in Supabase
class TeamService {
  static final TeamService _instance = TeamService._internal();
  factory TeamService() => _instance;
  TeamService._internal();

  static const int maxTeamMembers = TeamModel.maxMembers; // 4 members max
  static const int weeklyGameRewardPkr = 1500; // 1,500 PKR equivalent in-game currency per game every week (updated from 3,000 PKR)
  static const int weeklyGameRewardPool = 1500; // 1,500 PKR equivalent prize pool per game
  static const int tournamentWinRewardScaleBasis = 1500; // 1,500 scale calculation basis for UC / Diamonds tournament win rewards
  static const int tournamentWinPointsAward = 25; // +25 points awarded to the winning team per tournament win
  static const String tournamentModeRegular = 'regular';
  static const String tournamentModeWeeklyReward = 'weekly_reward';
  static const int weeklyRewardEntryFeePerPlayer = 2000;
  static const int weeklyRewardEntryFeePerSquad = 8000; // 4-player team (2,000 G-Coins per player)
  static const int weeklyRewardPoolPkr = 1500;
  static const String weeklyRewardRulesMarker = '[WEEKLY_REWARD_1500]';
  static const String regularModeRulesMarker = '[REGULAR_DAILY_TOURNAMENT]';
  static const List<String> supportedGames = [
    'Free Fire',
    'PUBG Mobile',
  ];

  static bool? _hasSquadMembersTable;
  static bool get hasSquadMembersTable => _hasSquadMembersTable != false;
  static void markSquadMembersTableMissing() {
    _hasSquadMembersTable = false;
  }

  static bool _usersExtendedColsSupported = true;
  static final Map<String, Map<String, String>> _publicHandlesCache = {};

  /// Per-user in-memory tracking of weekly/cycle reward claims so that once a specific user
  /// claims their reward, their claim button immediately blurs and disables for them without
  /// affecting other teammates who have not claimed yet.
  static final Set<String> _claimedUserCycleKeys = <String>{};

  /// Reactive tick incremented whenever any Team Wallet transfer, tournament entry deduction,
  /// or tournament entry refund completes so Team Profile, Coin Wallet, and Tournament screens
  /// refresh live balances immediately.
  static final ValueNotifier<int> teamWalletRefreshTick = ValueNotifier<int>(0);

  static void notifyTeamWalletChanged() {
    teamWalletRefreshTick.value = teamWalletRefreshTick.value + 1;
  }

  static String _buildUserCycleClaimKey(String userId, String gameKey, String weekKey) {
    final String cleanUid = userId.trim();
    final String uidUuid = cleanUid.isNotEmpty ? SupabaseService.toUuid(cleanUid).toLowerCase() : '';
    final String normGame = normalizeGameKey(gameKey);
    final String cleanWeek = weekKey.trim().toLowerCase();
    return '$uidUuid|$normGame|$cleanWeek';
  }

  /// Marks a specific [userId] as having claimed their reward for [gameKey] and [weekKeys]/[weekKey].
  static void markUserClaimedInSession({
    required String userId,
    required String gameKey,
    Iterable<String> weekKeys = const <String>[],
    String? weekKey,
  }) {
    final String cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;
    final List<String> allWeekKeys = [
      ...weekKeys,
      if (weekKey != null && weekKey.trim().isNotEmpty) weekKey,
    ];
    for (final wk in allWeekKeys) {
      final String cleanWk = wk.trim();
      if (cleanWk.isEmpty) continue;
      _claimedUserCycleKeys.add(_buildUserCycleClaimKey(cleanUid, gameKey, cleanWk));
      final String baseWk = cleanWk.contains('_r') ? cleanWk.split('_r').first : cleanWk;
      if (baseWk.isNotEmpty) {
        _claimedUserCycleKeys.add(_buildUserCycleClaimKey(cleanUid, gameKey, baseWk));
      }
      if (cleanWk.toLowerCase().startsWith('tourn_')) {
        final String normTournBase = normalizeBaseTournamentWeekKey(cleanWk);
        if (normTournBase.isNotEmpty) {
          _claimedUserCycleKeys.add(_buildUserCycleClaimKey(cleanUid, gameKey, normTournBase));
        }
      }
    }
  }

  /// Checks whether [userId] has already claimed their reward in this session for [gameKey] and any of [weekKeys]/[weekKey].
  static bool hasUserClaimedInSession({
    required String userId,
    required String gameKey,
    Iterable<String> weekKeys = const <String>[],
    String? weekKey,
  }) {
    final String cleanUid = userId.trim();
    if (cleanUid.isEmpty) return false;
    final List<String> allWeekKeys = [
      ...weekKeys,
      if (weekKey != null && weekKey.trim().isNotEmpty) weekKey,
    ];
    for (final wk in allWeekKeys) {
      final String cleanWk = wk.trim();
      if (cleanWk.isEmpty) continue;
      if (_claimedUserCycleKeys.contains(_buildUserCycleClaimKey(cleanUid, gameKey, cleanWk))) {
        return true;
      }
      final String baseWk = cleanWk.contains('_r') ? cleanWk.split('_r').first : cleanWk;
      if (baseWk.isNotEmpty &&
          _claimedUserCycleKeys.contains(_buildUserCycleClaimKey(cleanUid, gameKey, baseWk))) {
        return true;
      }
      if (cleanWk.toLowerCase().startsWith('tourn_')) {
        final String normTournBase = normalizeBaseTournamentWeekKey(cleanWk);
        if (normTournBase.isNotEmpty &&
            _claimedUserCycleKeys.contains(_buildUserCycleClaimKey(cleanUid, gameKey, normTournBase))) {
          return true;
        }
      }
    }
    return false;
  }

  /// Strictly verifies whether a reward claim row [claim] genuinely belongs to [team].
  /// - If [claim] specifies `team_id`, it MUST match [team.id] (raw or UUID).
  /// - Else if [claim] specifies `team_name`, it MUST match [team.name] / `team.name [tag]`.
  /// - If both `team_id` and `team_name` are missing (legacy row), NEVER attribute it to a
  ///   team with zero participation/wins (0 points, 0 wins, not Rank #1).
  static bool claimStrictlyMatchesTeam(
    Map<String, dynamic> claim,
    TeamModel team,
  ) {
    final String teamIdLower = team.id.trim().toLowerCase();
    final String teamUuidLower =
        teamIdLower.isNotEmpty ? SupabaseService.toUuid(team.id.trim()).toLowerCase() : '';
    final String teamNameLower = team.name.trim().toLowerCase();
    final String teamFullNameLower =
        '${team.name.trim()} [${team.tag.trim()}]'.toLowerCase();

    final String cTid = (claim['team_id'] ?? '').toString().trim().toLowerCase();
    final String cTidUuid =
        cTid.isNotEmpty ? SupabaseService.toUuid(cTid).toLowerCase() : '';
    final String cTeamName =
        (claim['team_name'] ?? '').toString().trim().toLowerCase();

    if (cTid.isNotEmpty) {
      return cTid == teamIdLower ||
          (teamUuidLower.isNotEmpty && cTidUuid == teamUuidLower);
    }
    if (cTeamName.isNotEmpty) {
      return cTeamName == teamFullNameLower ||
          cTeamName == teamNameLower ||
          (teamNameLower.isNotEmpty && cTeamName.startsWith('$teamNameLower ['));
    }

    // Legacy claim with neither team_id nor team_name: never assign to a team that has
    // never won or participated (0 points, 0 wins, not Rank #1).
    if (team.points <= 0 && team.wins <= 0 && team.weeklyRank != 1) {
      return false;
    }
    final String cUid = (claim['user_id'] ?? '').toString().trim();
    if (cUid.isEmpty) return false;
    return team.isMember(cUid);
  }

  /// Strictly verifies whether [userId] is an active member (or leader) of [team],
  /// matching raw IDs, lowercase IDs, and canonical Supabase UUIDs.
  static bool isUserStrictMemberOfTeam(TeamModel team, String userId) {
    final String cleanUid = userId.trim();
    if (cleanUid.isEmpty) return false;
    if (team.isMember(cleanUid) || team.isLeader(cleanUid)) return true;
    final String cleanLower = cleanUid.toLowerCase();
    final String cleanUuid = SupabaseService.toUuid(cleanUid).toLowerCase();
    bool idMatches(String raw) {
      final t = raw.trim();
      if (t.isEmpty) return false;
      return t == cleanUid ||
          t.toLowerCase() == cleanLower ||
          SupabaseService.toUuid(t).toLowerCase() == cleanUuid;
    }

    if (idMatches(team.leaderId)) return true;
    for (final m in team.cappedMembers) {
      if (idMatches(m)) return true;
    }
    return false;
  }

  /// Strictly evaluates whether [userId] (or [team] when [userId] is empty) has a qualifying
  /// **concluded Weekly #1 Team Reward** in [team.game].
  /// Completely decoupled from Tournament Rewards (`tourn_*`): tournament wins NEVER unlock
  /// Weekly #1 Team Rewards, and Weekly #1 unlocks ONLY during the valid post-week-end claim
  /// window (`isWeeklyClaimWindowOpen()`) for the immediately concluded week (`getConcludedWeekKey()`).
  static Map<String, dynamic> evaluateQualifyingWeeklyRewardWin({
    required TeamModel team,
    required List<Map<String, dynamic>> allClaims,
    String userId = '',
  }) {
    final String cleanUid = userId.trim();
    final String cleanUidLower = cleanUid.toLowerCase();
    final String cleanUuidLower =
        cleanUid.isNotEmpty ? SupabaseService.toUuid(cleanUid).toLowerCase() : '';
    final String targetNormGame = normalizeGame(team.game);
    final String normalizedGameKey = normalizeGameKey(team.game);

    // Non-members of the team are never eligible to claim this team's Weekly #1 reward.
    if (cleanUid.isNotEmpty && !isUserStrictMemberOfTeam(team, cleanUid)) {
      return {
        'unclaimedClaim': null,
        'claimedClaim': null,
        'hasUnclaimed': false,
        'hasClaimed': false,
        'isDelivered': false,
        'weekKey': '',
      };
    }

    final bool claimWindowOpen = isWeeklyClaimWindowOpen();
    final String activeConcludedWeekKey = getConcludedWeekKey();

    bool matchesUser(String rawUid) {
      if (cleanUid.isEmpty) return true;
      final u = rawUid.trim();
      if (u.isEmpty) return false;
      final uLower = u.toLowerCase();
      return u == cleanUid ||
          uLower == cleanUidLower ||
          (cleanUuidLower.isNotEmpty &&
              SupabaseService.toUuid(u).toLowerCase() == cleanUuidLower);
    }

    bool matchesTeam(Map<String, dynamic> c) =>
        claimStrictlyMatchesTeam(c, team);

    final Set<String> redeemedOrExcludedWeeks = <String>{};
    Map<String, dynamic>? latestClaimed;

    for (final c in allClaims) {
      if (isWinProofSubmissionRow(c) ||
          isTournamentRewardClaimRow(c) ||
          isMilestoneRewardClaimRow(c) ||
          isDirectPayoutRequestRow(c)) continue;
      final String cWeek = (c['week_key'] ?? '').toString().trim();
      if (cWeek.isEmpty ||
          cWeek.toLowerCase().startsWith('tourn_') ||
          cWeek.toLowerCase().startsWith('mission_') ||
          cWeek.toLowerCase().startsWith('payout_')) continue;
      final String baseW = cWeek.contains('_r') ? cWeek.split('_r').first.trim() : cWeek;
      if (!isConcludedWeeklyCycleKey(baseW)) continue;

      if (cleanUid.isNotEmpty && !matchesUser((c['user_id'] ?? '').toString())) {
        continue;
      }

      final String cNormGame = resolveClaimOrTournamentGame(
        c,
        team: team,
        allowTeamGameFallback: false,
      );
      if (cNormGame != targetNormGame) continue;
      if (!matchesTeam(c)) continue;

      final String status = (c['status'] ?? 'pending').toString().trim().toLowerCase();
      if (SupabaseService.isRewardClaimDeletedInSession(c) || status == 'deleted') {
        redeemedOrExcludedWeeks.add(baseW.toLowerCase());
        continue;
      }

      if (status == 'rejected' || isRedeemedOrSubmittedClaim(c)) {
        redeemedOrExcludedWeeks.add(baseW.toLowerCase());
        if (status != 'rejected' && isRedeemedOrSubmittedClaim(c)) {
          if (baseW == activeConcludedWeekKey) {
            latestClaimed ??= c;
          }
        }
      }
    }

    Map<String, dynamic>? unclaimedQualifying;
    // Enforce strict week-end claim window: weekly unclaimed rewards CANNOT unlock
    // before the 7-day weekly cycle finishes (Monday UTC claim window) and ONLY for
    // the immediately concluded week key.
    if (claimWindowOpen && isConcludedWeeklyCycleKey(activeConcludedWeekKey)) {
      for (final c in allClaims) {
        if (isWinProofSubmissionRow(c) ||
            isTournamentRewardClaimRow(c) ||
            isMilestoneRewardClaimRow(c) ||
            isDirectPayoutRequestRow(c)) continue;
        if (SupabaseService.isRewardClaimDeletedInSession(c)) continue;
        final String cWeek = (c['week_key'] ?? '').toString().trim();
        if (cWeek.isEmpty ||
            cWeek.toLowerCase().startsWith('tourn_') ||
            cWeek.toLowerCase().startsWith('mission_') ||
            cWeek.toLowerCase().startsWith('payout_')) continue;
        final String baseW = cWeek.contains('_r') ? cWeek.split('_r').first.trim() : cWeek;
        final String baseLower = baseW.toLowerCase();
        if (baseW != activeConcludedWeekKey || !isConcludedWeeklyCycleKey(baseW)) {
          continue;
        }

        final String cNormGame = resolveClaimOrTournamentGame(
          c,
          team: team,
          allowTeamGameFallback: false,
        );
        if (cNormGame != targetNormGame) continue;
        if (!matchesTeam(c)) continue;
        if (!isUnclaimedRewardClaim(c)) continue;

        if (cleanUid.isNotEmpty) {
          final bool sessionClaimed = hasUserClaimedInSession(
            userId: cleanUid,
            gameKey: normalizedGameKey,
            weekKeys: [cWeek, baseW],
          );
          if (sessionClaimed || redeemedOrExcludedWeeks.contains(baseLower)) {
            continue;
          }
        }

        if (cleanUid.isEmpty || matchesUser((c['user_id'] ?? '').toString())) {
          unclaimedQualifying = c;
          break;
        } else if (isUserStrictMemberOfTeam(team, cleanUid)) {
          unclaimedQualifying ??= {
            ...Map<String, dynamic>.from(c),
            'id': '',
            'user_id': cleanUid,
            'week_key': baseW,
            'status': 'unclaimed',
          };
        }
      }
    }

    final bool hasUnclaimed = unclaimedQualifying != null;
    final bool hasClaimed = !hasUnclaimed && latestClaimed != null;
    final bool isDelivered = hasClaimed &&
        (latestClaimed['status'] ?? '').toString().trim().toLowerCase() == 'delivered';

    return {
      'unclaimedClaim': unclaimedQualifying,
      'claimedClaim': latestClaimed,
      'hasUnclaimed': hasUnclaimed,
      'hasClaimed': hasClaimed,
      'isDelivered': isDelivered,
      'weekKey': (unclaimedQualifying?['week_key'] ?? latestClaimed?['week_key'] ?? '')
          .toString()
          .trim(),
    };
  }

  /// Authoritative, strict verification for **Weekly #1 Team Reward** claims.
  /// Strictly decoupled from Tournament Reward verification (`verifyTournamentRewardClaimEligibility`).
  /// Enforces:
  /// 1. Valid post-week-end claim window (`isWeeklyClaimWindowOpen()`, Monday UTC).
  /// 2. Strictly concluded weekly cycle matching `getConcludedWeekKey()` (never active/current week).
  /// 3. Verified active membership in [team] for [gameName].
  /// 4. Verified Rank #1 finish with `weeklyCoins > 0` on the concluded week's leaderboard.
  /// 5. No prior submitted/pending/claimed/delivered weekly claim by [userId] for that week.
  static Future<Map<String, dynamic>> verifyWeeklyRewardClaimEligibility({
    required TeamModel team,
    required String userId,
    required String weekKey,
    required String gameName,
  }) async {
    final String cleanUid = userId.trim();
    final String rawWeek = weekKey.trim();
    if (cleanUid.isEmpty) {
      return {
        'eligible': false,
        'reason': 'Please sign in to claim your Weekly #1 Team Reward.',
      };
    }
    if (rawWeek.isEmpty ||
        rawWeek.toLowerCase().startsWith('tourn_') ||
        rawWeek.toLowerCase().contains('tourn')) {
      return {
        'eligible': false,
        'reason': 'Invalid Weekly Reward cycle key.',
      };
    }

    final String baseWeek =
        rawWeek.contains('_r') ? rawWeek.split('_r').first.trim() : rawWeek;
    final String concludedWeekKey = getConcludedWeekKey();
    final String currentActiveWeekKey = getWeekCycleKey();

    if (!isWeeklyClaimWindowOpen()) {
      return {
        'eligible': false,
        'reason':
            'Weekly #1 rewards unlock only after the 7-day weekly cycle ends (Monday UTC claim window).',
      };
    }

    if (baseWeek == currentActiveWeekKey ||
        !isConcludedWeeklyCycleKey(baseWeek) ||
        baseWeek != concludedWeekKey) {
      return {
        'eligible': false,
        'reason':
            'This weekly cycle ($baseWeek) is not open for redemption. Only the concluded week ($concludedWeekKey) can be claimed.',
      };
    }

    final String displayGame = displayGameLabel(gameName);
    if (!isWeeklyCompetitionGame(displayGame) ||
        !isSameNormalizedGame(team.game, displayGame)) {
      return {
        'eligible': false,
        'reason':
            'Your team (${team.name}) does not compete in $displayGame Weekly #1 rewards.',
      };
    }

    if (!isUserStrictMemberOfTeam(team, cleanUid)) {
      return {
        'eligible': false,
        'reason':
            'Only active members of ${team.name} [${team.tag}] can claim this Weekly #1 reward.',
      };
    }

    // Verify directly against the concluded week's leaderboard that this team genuinely
    // finished Rank #1 with > 0 weekly coins in that concluded week.
    try {
      final List<Map<String, dynamic>> concludedLeaderboard =
          await TeamService().getGameWeeklyLeaderboard(
        displayGame,
        forDate: getConcludedWeekSampleDate(),
        sortByWeeklyCoinsFirst: true,
      );
      if (concludedLeaderboard.isEmpty) {
        return {
          'eligible': false,
          'reason':
              'No verified Rank #1 weekly winner was found for $displayGame ($concludedWeekKey).',
        };
      }
      final Map<String, dynamic> topEntry = concludedLeaderboard.first;
      final String topTeamId = (topEntry['teamId'] ?? '').toString().trim().toLowerCase();
      final String topTeamUuid =
          topTeamId.isNotEmpty ? SupabaseService.toUuid(topTeamId).toLowerCase() : '';
      final String targetTeamId = team.id.trim().toLowerCase();
      final String targetTeamUuid =
          targetTeamId.isNotEmpty ? SupabaseService.toUuid(targetTeamId).toLowerCase() : '';
      final int topWeeklyCoins = (topEntry['weeklyCoins'] as num?)?.toInt() ?? 0;
      final int topRank = (topEntry['weeklyRank'] as num?)?.toInt() ?? 0;

      final bool isVerifiedTopTeam =
          (topTeamId.isNotEmpty && topTeamId == targetTeamId) ||
              (topTeamUuid.isNotEmpty && topTeamUuid == targetTeamUuid);

      if (!isVerifiedTopTeam || topRank != 1 || topWeeklyCoins <= 0) {
        return {
          'eligible': false,
          'reason':
              'Only members of the verified Rank #1 team with weekly coins from the concluded cycle ($concludedWeekKey) can redeem this Weekly Reward.',
        };
      }
    } catch (_) {
      return {
        'eligible': false,
        'reason':
            'Unable to verify concluded Weekly #1 winner status right now. Please try again in a moment.',
      };
    }

    // Reject if user already submitted or received a non-tournament Weekly Reward for this week.
    try {
      final String normalizedGameKey = normalizeGameKey(displayGame);
      final existingRows = await SupabaseService.client
          .from('reward_claims')
          .select()
          .eq('user_id', cleanUid)
          .eq('game_name', normalizedGameKey)
          .order('created_at', ascending: false)
          .limit(60);
      for (final raw in existingRows) {
        final row = Map<String, dynamic>.from(raw);
        if (isWinProofSubmissionRow(row) || isTournamentRewardClaimRow(row)) {
          continue;
        }
        if (SupabaseService.isRewardClaimDeletedInSession(row)) continue;
        final String rWeek = (row['week_key'] ?? '').toString().trim();
        final String rBase =
            rWeek.contains('_r') ? rWeek.split('_r').first.trim() : rWeek;
        if (rBase == baseWeek && isRedeemedOrSubmittedClaim(row)) {
          return {
            'eligible': false,
            'reason':
                'You have already claimed your $displayGame Weekly #1 reward for $baseWeek.',
          };
        }
      }
    } catch (_) {}

    return {
      'eligible': true,
      'weekKey': baseWeek,
      'game': displayGame,
    };
  }

  /// Strictly evaluates whether [userId] (or [team] when [userId] is empty) has an
  /// **admin-approved Weekly Reward Tournament win** in [team.game].
  /// Remains locked while Win Proof is under review/pending and never unlocks from Regular/Daily matches.
  static Map<String, dynamic> evaluateApprovedTournamentRewardWin({
    required TeamModel team,
    required List<Map<String, dynamic>> allClaims,
    String userId = '',
  }) {
    final String cleanUid = userId.trim();
    final String cleanUidLower = cleanUid.toLowerCase();
    final String cleanUuidLower =
        cleanUid.isNotEmpty ? SupabaseService.toUuid(cleanUid).toLowerCase() : '';
    final String teamIdLower = team.id.trim().toLowerCase();
    final String teamUuidLower =
        teamIdLower.isNotEmpty ? SupabaseService.toUuid(team.id.trim()).toLowerCase() : '';
    final String teamNameLower = team.name.trim().toLowerCase();
    final String teamFullNameLower = '${team.name.trim()} [${team.tag.trim()}]'.toLowerCase();
    final String targetNormGame = normalizeGame(team.game);
    final String normalizedGameKey = normalizeGameKey(team.game);

    bool matchesUser(String rawUid) {
      if (cleanUid.isEmpty) return true;
      final u = rawUid.trim();
      if (u.isEmpty) return false;
      final uLower = u.toLowerCase();
      return u == cleanUid ||
          uLower == cleanUidLower ||
          (cleanUuidLower.isNotEmpty &&
              SupabaseService.toUuid(u).toLowerCase() == cleanUuidLower);
    }

    bool matchesTeam(Map<String, dynamic> c) =>
        claimStrictlyMatchesTeam(c, team);

    final Set<String> redeemedOrExcludedBaseKeys = <String>{};
    final Set<String> excludedTournIds = <String>{};
    Map<String, dynamic>? latestClaimed;

    if (cleanUid.isNotEmpty) {
      for (final lockedWk in SupabaseService.getLockedTournamentBaseWeekKeysForUser(
        cleanUid,
        gameName: normalizedGameKey,
      )) {
        final l = lockedWk.toLowerCase();
        redeemedOrExcludedBaseKeys.add(l);
        final tid = SupabaseService.extractTournamentIdFromKey(lockedWk).toLowerCase();
        if (tid.isNotEmpty) excludedTournIds.add(tid);
      }
    }

    for (final c in allClaims) {
      if (isWinProofSubmissionRow(c)) continue;
      final String cWeek = (c['week_key'] ?? '').toString().trim();
      if (!cWeek.toLowerCase().startsWith('tourn_')) continue;
      final String baseW = normalizeBaseTournamentWeekKey(cWeek);
      final String baseLower = baseW.toLowerCase();
      final String tidLower = SupabaseService.extractTournamentIdFromKey(baseW).toLowerCase();
      final String status = (c['status'] ?? 'pending').toString().trim().toLowerCase();

      if (SupabaseService.isRewardClaimDeletedInSession(c) || status == 'deleted') {
        if (baseLower.isNotEmpty) redeemedOrExcludedBaseKeys.add(baseLower);
        if (tidLower.isNotEmpty) excludedTournIds.add(tidLower);
        continue;
      }

      if (cleanUid.isNotEmpty && !matchesUser((c['user_id'] ?? '').toString())) {
        continue;
      }

      if (status == 'rejected' || isRedeemedOrSubmittedClaim(c)) {
        if (baseLower.isNotEmpty) redeemedOrExcludedBaseKeys.add(baseLower);
        if (tidLower.isNotEmpty) excludedTournIds.add(tidLower);
        final cNormGame = resolveClaimOrTournamentGame(
          c,
          team: team,
          allowTeamGameFallback: false,
        );
        if (status != 'rejected' &&
            cNormGame == targetNormGame &&
            matchesTeam(c) &&
            isRedeemedOrSubmittedClaim(c) &&
            isCachedTournamentWeeklyReward(baseW) == true) {
          latestClaimed ??= c;
        }
      }
    }

    Map<String, dynamic>? unclaimedQualifying;
    for (final c in allClaims) {
      if (isWinProofSubmissionRow(c)) continue;
      if (SupabaseService.isRewardClaimDeletedInSession(c)) continue;
      final String cWeek = (c['week_key'] ?? '').toString().trim();
      if (!cWeek.toLowerCase().startsWith('tourn_')) continue;
      final String baseW = normalizeBaseTournamentWeekKey(cWeek);
      final String baseLower = baseW.toLowerCase();
      if (baseLower.isEmpty || baseLower.contains('_w')) continue;
      // Strictly require an admin-marked Weekly Reward Tournament WITH admin-APPROVED Win Proof
      if (isCachedTournamentWeeklyReward(baseW) != true) continue;
      if (isCachedTournamentProofApproved(baseW, allClaims: allClaims) != true) continue;

      final cNormGame = resolveClaimOrTournamentGame(
        c,
        team: team,
        allowTeamGameFallback: false,
      );
      if (cNormGame != targetNormGame) continue;
      if (!matchesTeam(c)) continue;
      if (!isUnclaimedRewardClaim(c)) continue;

      final String tidLower = SupabaseService.extractTournamentIdFromKey(baseW).toLowerCase();
      if (cleanUid.isNotEmpty) {
        final bool sessionClaimed = hasUserClaimedInSession(
          userId: cleanUid,
          gameKey: normalizedGameKey,
          weekKeys: [cWeek, baseW],
        );
        final bool locked = SupabaseService.isTournamentClaimLockedForUser(
          userId: cleanUid,
          weekKey: baseW,
          gameName: normalizedGameKey,
        );
        if (sessionClaimed ||
            locked ||
            redeemedOrExcludedBaseKeys.contains(baseLower) ||
            (tidLower.isNotEmpty && excludedTournIds.contains(tidLower))) {
          continue;
        }
      }

      if (cleanUid.isEmpty || matchesUser((c['user_id'] ?? '').toString())) {
        unclaimedQualifying = c;
        break;
      } else {
        unclaimedQualifying ??= {
          ...Map<String, dynamic>.from(c),
          'id': '',
          'user_id': cleanUid,
          'week_key': '${baseW}_u$cleanUid',
          'status': 'unclaimed',
        };
      }
    }

    final Map<String, dynamic>? matchingPermanentLock = cleanUid.isNotEmpty
        ? (() {
            final lock = SupabaseService.getPermanentTournamentClaimLock(
              userId: cleanUid,
              gameName: normalizedGameKey,
            );
            if (lock == null) return null;
            return claimStrictlyMatchesTeam(lock, team) ? lock : null;
          })()
        : null;

    final bool hasUnclaimed = unclaimedQualifying != null;
    final bool hasClaimed = !hasUnclaimed &&
        (latestClaimed != null || matchingPermanentLock != null);
    final bool isDelivered = hasClaimed &&
        ((latestClaimed?['status'] ?? '').toString().trim().toLowerCase() == 'delivered' ||
            (matchingPermanentLock?['status'] ?? '')
                    .toString()
                    .trim()
                    .toLowerCase() ==
                'delivered');

    return {
      'unclaimedClaim': unclaimedQualifying,
      'claimedClaim': latestClaimed,
      'hasUnclaimed': hasUnclaimed,
      'hasClaimed': hasClaimed,
      'isDelivered': isDelivered,
      'weekKey': (unclaimedQualifying?['week_key'] ?? latestClaimed?['week_key'] ?? '')
          .toString()
          .trim(),
    };
  }

  /// Returns the in-game currency or reward label for a Weekly Reward game
  static String getGameCurrencyLabel(String game) {
    if (matchesGameName(game, 'PUBG Mobile')) {
      return 'PUBG UC';
    }
    if (matchesGameName(game, 'Free Fire')) {
      return 'Free Fire Diamonds';
    }
    final String label = displayGameLabel(game).trim();
    return label.isNotEmpty ? '$label Reward' : 'Tournament Reward';
  }

  /// Calculates the tournament win UC, Diamonds, or game reward pool label on the 1,500 calculation scale basis.
  /// On the 1,500 scale basis:
  /// - PUBG Mobile / BGMI: 660 UC (1,500 Scale)
  /// - Free Fire: 520 Diamonds (1,500 Scale)
  /// - Any other game: 1,500 PKR Reward Pool
  static String getTournamentUcDiamondsPoolLabel(
    String game, {
    int? rawScaleOrPool,
    bool includePoints = false,
  }) {
    final int parsedScale = (rawScaleOrPool != null && rawScaleOrPool > 0)
        ? rawScaleOrPool
        : tournamentWinRewardScaleBasis;
    final int effectiveScale =
        parsedScale == 1500 || parsedScale < 375 ? tournamentWinRewardScaleBasis : parsedScale;
    final bool isPubg = matchesGameName(game, 'PUBG Mobile');
    final bool isFreeFire = matchesGameName(game, 'Free Fire');
    final String baseLabel;
    if (isPubg) {
      final int totalUnits =
          ((660 * effectiveScale) / tournamentWinRewardScaleBasis).round();
      baseLabel = '$totalUnits UC (1,500 Scale)';
    } else if (isFreeFire) {
      final int totalUnits =
          ((520 * effectiveScale) / tournamentWinRewardScaleBasis).round();
      baseLabel = '$totalUnits Diamonds (1,500 Scale)';
    } else {
      final String cleanGame = displayGameLabel(game).trim();
      baseLabel = cleanGame.isNotEmpty
          ? '$effectiveScale PKR ($cleanGame Reward)'
          : '$effectiveScale PKR Reward Pool';
    }
    if (includePoints) {
      return '$baseLabel • +$tournamentWinPointsAward Pts';
    }
    return baseLabel;
  }

  /// Calculates each winning squad member's UC or Diamonds share on the 1,500 scale calculation basis.
  static String getTournamentUcDiamondsMemberShareLabel(
    String game, {
    int memberCount = 4,
    int scaleBasis = tournamentWinRewardScaleBasis,
  }) {
    final int clampedMembers = memberCount.clamp(1, maxTeamMembers);
    final int effectiveScale =
        scaleBasis <= 0 ? tournamentWinRewardScaleBasis : scaleBasis;
    final int shareOn1500Scale = (effectiveScale / clampedMembers).floor();
    return getConsistentRewardLabelForShare(game, shareOn1500Scale);
  }

  /// Calculates each active member's equal PKR-equivalent share of the 1,500 PKR weekly #1 team prize
  static int getEqualPkrShare(int memberCount) {
    final clamped = memberCount.clamp(1, maxTeamMembers);
    return (weeklyGameRewardPkr / clamped).floor();
  }

  /// Checks whether [game] is one of the two weekly competition games (Free Fire or PUBG)
  static bool isWeeklyCompetitionGame(String game) {
    return matchesGameName(game, 'Free Fire') || matchesGameName(game, 'PUBG Mobile');
  }

  static final RegExp _gCoinsRewardMarkerRegex =
      RegExp(r'\[GCOINS_REWARD:(\d+)\]', caseSensitive: false);

  static final RegExp _adGateAdsMarkerRegex =
      RegExp(r'\[AD_GATE_ADS:(\d+)\]', caseSensitive: false);

  static final RegExp _customBannerMarkerRegex =
      RegExp(r'\[CUSTOM_BANNER:([^\]]*)\]', caseSensitive: false);

  static final RegExp _entryFeePlayerMarkerRegex =
      RegExp(r'\[ENTRY_FEE_PLAYER:(\d+)\]', caseSensitive: false);

  static final RegExp _entryFeeTeamMarkerRegex =
      RegExp(r'\[ENTRY_FEE_TEAM:(\d+)\]', caseSensitive: false);

  static final RegExp _prizeDistributionMarkerRegex =
      RegExp(r'\[PRIZE_DIST:([^\]]*)\]', caseSensitive: false);

  static final RegExp _settlementMarkerRegex =
      RegExp(r'\[SETTLEMENT:([^\]]*)\]', caseSensitive: false);

  static final RegExp _paymentAccountMarkerRegex =
      RegExp(r'\[PAY_ACC:([^\]]*)\]', caseSensitive: false);

  /// Formats integer G-Coins counts with thousands separators (e.g. `8000` -> `8,000`).
  static String formatCoinCount(int value) {
    final bool isNeg = value < 0;
    final String digits = value.abs().toString();
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) {
        out.write(',');
      }
      out.write(digits[i]);
    }
    return isNeg ? '-${out.toString()}' : out.toString();
  }

  /// Strips internal tournament mode markers before showing rules text to users.
  static String stripInternalTournamentMarkers(String rawRules) {
    return rawRules
        .replaceAll(weeklyRewardRulesMarker, '')
        .replaceAll(regularModeRulesMarker, '')
        .replaceAll(_gCoinsRewardMarkerRegex, '')
        .replaceAll(_adGateAdsMarkerRegex, '')
        .replaceAll(_customBannerMarkerRegex, '')
        .replaceAll(_entryFeePlayerMarkerRegex, '')
        .replaceAll(_entryFeeTeamMarkerRegex, '')
        .replaceAll(_prizeDistributionMarkerRegex, '')
        .replaceAll(_settlementMarkerRegex, '')
        .replaceAll(_paymentAccountMarkerRegex, '')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  /// Parses an admin-configured custom tournament banner message from either
  /// an optional DB column (`custom_banner_text` / `banner_text`) or the
  /// schema-safe `[CUSTOM_BANNER:...]` marker in `rules`.
  static String parseTournamentCustomBanner(Map<String, dynamic>? tournament) {
    if (tournament == null) return '';
    for (final key in const [
      'custom_banner_text',
      'banner_text',
      'custom_banner',
      'customBannerText',
      'bannerText',
      'banner_message',
      'tournament_banner',
    ]) {
      final direct = (tournament[key] ?? '').toString().trim();
      if (direct.isNotEmpty && direct.toLowerCase() != 'null') return direct;
    }

    // Check `[CUSTOM_BANNER:...]` markers in `rules` (latest valid match wins)
    final String rules = (tournament['rules'] ?? '').toString();
    if (rules.isNotEmpty) {
      final matches = _customBannerMarkerRegex.allMatches(rules).toList();
      for (int i = matches.length - 1; i >= 0; i--) {
        final String rawVal = (matches[i].group(1) ?? '').trim();
        final String encoded = rawVal.replaceAll(RegExp(r'\s+'), '').trim();
        if (encoded.isEmpty) continue;
        try {
          final String normalized = base64Url.normalize(encoded);
          final String decoded =
              utf8.decode(base64Url.decode(normalized)).trim();
          if (decoded.isNotEmpty) return decoded;
        } catch (_) {
          try {
            final String normalized = base64.normalize(encoded);
            final String decoded =
                utf8.decode(base64.decode(normalized)).trim();
            if (decoded.isNotEmpty) return decoded;
          } catch (_) {
            if (rawVal.isNotEmpty) return rawVal;
          }
        }
      }
    }

    // Optional nested metadata/config/settings containers
    for (final containerKey in const ['metadata', 'settings', 'config']) {
      final rawContainer = tournament[containerKey];
      if (rawContainer == null) continue;
      Map<String, dynamic>? nested;
      if (rawContainer is Map) {
        nested = Map<String, dynamic>.from(rawContainer);
      } else if (rawContainer is String && rawContainer.trim().startsWith('{')) {
        try {
          final decoded = jsonDecode(rawContainer.trim());
          if (decoded is Map) nested = Map<String, dynamic>.from(decoded);
        } catch (_) {}
      }
      if (nested != null) {
        for (final key in const [
          'custom_banner_text',
          'banner_text',
          'custom_banner',
          'customBannerText',
          'bannerText',
        ]) {
          final val = (nested[key] ?? '').toString().trim();
          if (val.isNotEmpty && val.toLowerCase() != 'null') return val;
        }
      }
    }
    return '';
  }

  static final Map<String, TournamentPrizeDistribution>
      _savedPrizeDistributionByTournamentId =
      <String, TournamentPrizeDistribution>{};

  static void cacheSavedPrizeDistribution(
    String tournamentId,
    TournamentPrizeDistribution? dist,
  ) {
    final cleanId = tournamentId.trim();
    if (cleanId.isEmpty) return;
    if (dist != null && dist.hasConfiguredPayouts) {
      _savedPrizeDistributionByTournamentId[cleanId] = dist;
    } else {
      _savedPrizeDistributionByTournamentId.remove(cleanId);
    }
  }

  static TournamentPrizeDistribution? getCachedSavedPrizeDistribution(
    String tournamentId,
  ) {
    final cleanId = tournamentId.trim();
    if (cleanId.isEmpty) return null;
    return _savedPrizeDistributionByTournamentId[cleanId];
  }

  /// Parses a configured position-wise reward & entry-fee refund distribution
  /// from an optional `prize_distribution` field, the schema-safe
  /// `[PRIZE_DIST:<base64url>]` marker in `rules`, or explicit Top-3 & refund columns.
  static TournamentPrizeDistribution? parseTournamentPrizeDistribution(
    Map<String, dynamic>? tournament,
  ) {
    if (tournament == null) return null;

    TournamentPrizeDistribution? directParsed;
    // 1. Direct JSON/Map/String fields on the tournament record
    for (final key in const [
      'prize_distribution',
      'reward_distribution',
      'prizeDistribution',
      'rewardDistribution',
      'payout_distribution',
      'payout_config',
      'prize_config',
      'prize_breakdown',
    ]) {
      if (tournament[key] != null) {
        final parsed = TournamentPrizeDistribution.fromJson(tournament[key]);
        if (parsed != null && parsed.hasConfiguredPayouts) {
          directParsed = parsed;
          break;
        }
      }
    }

    TournamentPrizeDistribution? rulesParsed;
    // 2. Schema-safe `[PRIZE_DIST:<base64url>]` marker in `rules` (or `description`)
    //    Inspect matches in reverse so the most recently appended valid token wins.
    for (final textKey in const ['rules', 'description']) {
      final String rawText = (tournament[textKey] ?? '').toString();
      if (rawText.isEmpty) continue;
      final matches = _prizeDistributionMarkerRegex.allMatches(rawText).toList();
      for (int i = matches.length - 1; i >= 0; i--) {
        final String token =
            (matches[i].group(1) ?? '').replaceAll(RegExp(r'\s+'), '').trim();
        if (token.isNotEmpty) {
          final parsed = TournamentPrizeDistribution.fromBase64UrlToken(token);
          if (parsed != null && parsed.hasConfiguredPayouts) {
            rulesParsed = parsed;
            break;
          }
        }
      }
      if (rulesParsed != null) break;
    }

    TournamentPrizeDistribution? nestedParsed;
    // 3. Optional nested metadata/config/settings JSON objects
    for (final containerKey in const ['metadata', 'settings', 'config', 'extra']) {
      final rawContainer = tournament[containerKey];
      if (rawContainer == null) continue;
      Map<String, dynamic>? nested;
      if (rawContainer is Map) {
        nested = Map<String, dynamic>.from(rawContainer);
      } else if (rawContainer is String && rawContainer.trim().startsWith('{')) {
        try {
          final decoded = jsonDecode(rawContainer.trim());
          if (decoded is Map) nested = Map<String, dynamic>.from(decoded);
        } catch (_) {}
      }
      if (nested != null) {
        for (final key in const [
          'prize_distribution',
          'reward_distribution',
          'prizeDistribution',
          'payout_config',
          'prize_config',
        ]) {
          if (nested[key] != null) {
            final parsed = TournamentPrizeDistribution.fromJson(nested[key]);
            if (parsed != null && parsed.hasConfiguredPayouts) {
              nestedParsed = parsed;
              break;
            }
          }
        }
        if (nestedParsed == null) {
          final directNested = TournamentPrizeDistribution.fromJson(nested);
          if (directNested != null && directNested.hasConfiguredPayouts) {
            nestedParsed = directNested;
          }
        }
      }
      if (nestedParsed != null) break;
    }

    // 4. Explicit flat Top-3 winner & refund columns if present on the tournament row
    int parseCol(List<String> keys) {
      for (final k in keys) {
        final raw = tournament[k];
        if (raw == null) continue;
        if (raw is int && raw > 0) return raw;
        if (raw is num && raw > 0) return raw.toInt();
        final digits = raw.toString().replaceAll(RegExp(r'[^0-9]'), '');
        final val = int.tryParse(digits) ?? 0;
        if (val > 0) return val;
      }
      return 0;
    }

    final int p1 = parseCol(const [
      'first_prize',
      'rank_1_prize',
      'rank1_prize',
      'prize_1',
      'top_1_prize',
      'winner_1_prize',
      'first_place_prize',
      'first_prize_pkr',
    ]);
    final int p2 = parseCol(const [
      'second_prize',
      'rank_2_prize',
      'rank2_prize',
      'prize_2',
      'top_2_prize',
      'winner_2_prize',
      'second_place_prize',
      'second_prize_pkr',
    ]);
    final int p3 = parseCol(const [
      'third_prize',
      'rank_3_prize',
      'rank3_prize',
      'prize_3',
      'top_3_prize',
      'winner_3_prize',
      'third_place_prize',
      'third_prize_pkr',
    ]);

    final int refundAmtCol = parseCol(const [
      'refund_amount_pkr',
      'refund_amount',
      'refundAmountPkr',
      'refundAmount',
    ]);
    final int refundCntCol = parseCol(const [
      'refund_count',
      'refund_slots',
      'refundCount',
      'refundSlots',
    ]);
    final int refundPctCol = parseCol(const [
      'refund_percent',
      'refundPercent',
    ]);
    final int refundStartCol = parseCol(const [
      'refund_start_rank',
      'refundStartRank',
      'refund_from',
    ]);
    final int refundEndCol = parseCol(const [
      'refund_end_rank',
      'refundEndRank',
      'refund_to',
    ]);
    final dynamic rawRefundEnabled =
        tournament['refund_enabled'] ?? tournament['refundEnabled'];
    final bool hasRefundCols = (rawRefundEnabled == true ||
            rawRefundEnabled?.toString().trim().toLowerCase() == 'true') ||
        (refundCntCol > 0 || refundEndCol > 0 || (refundPctCol > 0 && refundAmtCol > 0));

    TournamentPrizeDistribution? flatParsed;
    if (p1 > 0 || p2 > 0 || p3 > 0 || hasRefundCols) {
      final tiers = <PrizeWinnerTier>[
        if (p1 > 0) PrizeWinnerTier(rank: 1, amountPkr: p1),
        if (p2 > 0) PrizeWinnerTier(rank: 2, amountPkr: p2),
        if (p3 > 0) PrizeWinnerTier(rank: 3, amountPkr: p3),
      ];
      final int startRank = refundStartCol > 0
          ? refundStartCol
          : (tiers.isNotEmpty ? tiers.last.rank + 1 : 4);
      final String rawRefundMode = (tournament['refund_mode'] ??
              tournament['refundMode'] ??
              '')
          .toString()
          .trim()
          .toLowerCase();
      final String resolvedMode = rawRefundMode ==
              TournamentPrizeDistribution.refundModePercent
          ? TournamentPrizeDistribution.refundModePercent
          : ((refundCntCol > 0 || refundEndCol >= startRank)
              ? TournamentPrizeDistribution.refundModeCount
              : (refundPctCol > 0
                  ? TournamentPrizeDistribution.refundModePercent
                  : TournamentPrizeDistribution.refundModeCount));
      final dist = TournamentPrizeDistribution(
        topWinners: tiers,
        refundEnabled: hasRefundCols,
        refundMode: resolvedMode,
        refundPercent: refundPctCol.clamp(0, 100),
        refundCount: refundCntCol > 0
            ? refundCntCol
            : (refundEndCol >= startRank ? (refundEndCol - startRank + 1) : 0),
        refundStartRank: startRank,
        refundEndRank: refundEndCol,
        refundAmountPkr: refundAmtCol,
        refundMatchesEntryFee: refundAmtCol <= 0,
      );
      if (dist.hasConfiguredPayouts) {
        flatParsed = dist;
      }
    }

    // Prefer the authoritative saved source that includes configured Top Winners
    // (rules `[PRIZE_DIST:...]` is always written on Create/Edit even if optional
    // DB columns are absent or hold stale values).
    final TournamentPrizeDistribution? primary =
        (rulesParsed != null && rulesParsed.activeTopWinners.isNotEmpty)
            ? rulesParsed
            : (directParsed != null && directParsed.activeTopWinners.isNotEmpty)
                ? directParsed
                : (nestedParsed != null &&
                        nestedParsed.activeTopWinners.isNotEmpty)
                    ? nestedParsed
                    : (flatParsed != null &&
                            flatParsed.activeTopWinners.isNotEmpty)
                        ? flatParsed
                        : (rulesParsed ??
                            directParsed ??
                            nestedParsed ??
                            flatParsed);

    if (primary != null) {
      if (primary.activeTopWinners.isNotEmpty) {
        return primary;
      }
      // If primary had refunds configured without Top Winners, preserve any
      // saved Top Winners from secondary fields on the same tournament record.
      final List<PrizeWinnerTier> fallbackWinners =
          rulesParsed?.activeTopWinners.isNotEmpty == true
              ? rulesParsed!.activeTopWinners
              : (directParsed?.activeTopWinners.isNotEmpty == true
                  ? directParsed!.activeTopWinners
                  : (nestedParsed?.activeTopWinners.isNotEmpty == true
                      ? nestedParsed!.activeTopWinners
                      : (flatParsed?.activeTopWinners ??
                          const <PrizeWinnerTier>[])));
      if (fallbackWinners.isNotEmpty) {
        return primary.copyWith(topWinners: fallbackWinners);
      }
      return primary;
    }

    final String tid = (tournament['id'] ?? '').toString().trim();
    if (tid.isNotEmpty) {
      final cached = _savedPrizeDistributionByTournamentId[tid];
      if (cached != null && cached.hasConfiguredPayouts) {
        return cached;
      }
    }
    return null;
  }

  /// Parses an Admin Result Settlement record from `[SETTLEMENT:<base64url>]`
  /// inside `rules` (or an optional `result_settlement` field).
  static TournamentResultSettlement? parseTournamentResultSettlement(
    Map<String, dynamic>? tournament,
  ) {
    if (tournament == null) return null;
    if (tournament['result_settlement'] != null) {
      final parsed = TournamentResultSettlement.fromJson(
        tournament['result_settlement'],
      );
      if (parsed != null) return parsed;
    }
    final String rules = (tournament['rules'] ?? '').toString();
    final match = _settlementMarkerRegex.firstMatch(rules);
    if (match == null) return null;
    final String token = (match.group(1) ?? '').trim();
    if (token.isEmpty) return null;
    return TournamentResultSettlement.fromBase64UrlToken(token);
  }

  /// Upserts `[SETTLEMENT:<base64url>]` into [existingRules] while preserving
  /// all other rules text and internal tournament markers intact.
  static String upsertTournamentSettlementInRules({
    required String existingRules,
    required TournamentResultSettlement settlement,
  }) {
    final String withoutOld = existingRules
        .replaceAll(_settlementMarkerRegex, '')
        .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
        .trim();
    final String token = settlement.toBase64UrlToken();
    if (withoutOld.isEmpty) {
      return '[SETTLEMENT:$token]';
    }
    return '$withoutOld [SETTLEMENT:$token]';
  }

  static const String formatDuel1v1 = '1vs1 Duel';

  static const List<String> tournamentFormatOptions = [
    'Solo',
    '1vs1 Duel',
    'Duo',
    'Squad 4v4',
    'Single Match',
  ];

  static bool isDuel1v1Format(String? format) {
    final lower = (format ?? '').trim().toLowerCase();
    return lower == '1vs1 duel' ||
        lower.contains('1vs1') ||
        lower.contains('1v1') ||
        lower.contains('duel');
  }

  /// True for formats where each slot is a single competing player (never locks a 4-player team).
  static bool isSinglePlayerSlotFormat(String? format) {
    final lower = (format ?? '').trim().toLowerCase();
    if (lower.isEmpty) return false;
    return lower.contains('solo') ||
        isDuel1v1Format(lower) ||
        lower.contains('single player') ||
        lower.contains('single-player') ||
        lower.contains('1 player/slot') ||
        lower.contains('1 slot = 1 player');
  }

  /// Resolves the authoritative tournament match format from a tournament row.
  /// Always checks explicit format columns (`match_format`, `format`, `mode`)
  /// ahead of legacy `game_mode`, which may store a default `'Squad 4v4'` or game name.
  static String resolveTournamentFormat(
    Map<String, dynamic>? tournament, {
    String? formatOverride,
  }) {
    final override = (formatOverride ?? '').trim();
    if (override.isNotEmpty) return override;
    if (tournament == null) return 'Squad 4v4';

    for (final key in const [
      'match_format',
      'format',
      'tournament_format',
      'slot_mode',
      'mode',
      'game_mode',
    ]) {
      final val = (tournament[key] ?? '').toString().trim();
      if (val.isEmpty) continue;
      if (key == 'game_mode' &&
          (matchesGameName(val, 'Free Fire') ||
              matchesGameName(val, 'PUBG Mobile') ||
              val.toLowerCase().contains('call of duty') ||
              val.toLowerCase() == 'cod' ||
              val.toLowerCase() == 'bgmi')) {
        continue;
      }
      return val;
    }
    return 'Squad 4v4';
  }

  /// True when a tournament uses single-player slots (Solo / 1vs1 Duel)
  /// without team/squad leaderboard scoring.
  static bool isSoloTournament(
    Map<String, dynamic>? tournament, {
    String? formatOverride,
  }) {
    final override = (formatOverride ?? '').trim();
    if (override.isNotEmpty) {
      return isSinglePlayerSlotFormat(override);
    }
    if (tournament == null) return false;

    final resolved = resolveTournamentFormat(tournament);
    if (isSinglePlayerSlotFormat(resolved)) return true;

    final lowerResolved = resolved.toLowerCase();
    final bool isExplicitTeamFormat = lowerResolved.contains('squad') ||
        lowerResolved.contains('duo') ||
        lowerResolved.contains('4v4') ||
        lowerResolved.contains('3v3') ||
        lowerResolved.contains('2v2');
    if (!isExplicitTeamFormat) {
      for (final key in const [
        'match_format',
        'format',
        'tournament_format',
        'slot_mode',
        'mode',
        'game_mode',
      ]) {
        final val = (tournament[key] ?? '').toString().trim();
        if (isSinglePlayerSlotFormat(val)) return true;
      }
      final int? playersPerSlot = int.tryParse(
        (tournament['players_per_slot'] ?? tournament['team_size'] ?? '')
            .toString()
            .trim(),
      );
      if (playersPerSlot == 1) return true;
    }
    return false;
  }

  static const String defaultTournamentRules =
      'میچ کے وقت جتنے کھلاڑی آئیں گے، فارمیٹ اسی حساب سے خود بخود تبدیل ہو جائے گا: 8 کھلاڑی = 4v4، 6 کھلاڑی = 3v3، 4 کھلاڑی = 2v2 (ڈوئو)۔ ٹورنامنٹ منسوخ نہیں ہوگا؛ کم کھلاڑی ہونے پر موجودہ کھلاڑیوں کے ساتھ میچ شروع کر دیا جائے گا (یا کوئی نہ آئے تو اگلے ٹائم سلاٹ میں منتقل ہو جائے گا)۔';

  static const String defaultDuel1v1Rules =
      '1vs1 Duel Custom Room Rules (1 Player vs 1 Player • 2 Slots):\n'
      '• Strictly 1v1: Only the 2 registered competitors play (1 slot per player; no teaming or outside assistance allowed).\n'
      '• Final Score & Winner Proof: Upload a clear final score / victory screenshot as Win Proof immediately after the duel.\n'
      '• Fair Play: No hacks, unauthorized tools, or sharing the Room ID/Password with non-participants.';

  static final RegExp _rtlScriptRegex =
      RegExp(r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF]');

  static bool containsRtlScript(String text) {
    return _rtlScriptRegex.hasMatch(text);
  }

  static bool isAutoFormatConversionRules(String rawRules) {
    final cleaned = stripInternalTournamentMarkers(rawRules).trim();
    if (cleaned.isEmpty) return false;
    return cleaned == defaultTournamentRules ||
        (cleaned.contains('8 کھلاڑی = 4v4') &&
            cleaned.contains('6 کھلاڑی = 3v3')) ||
        (cleaned.contains('8 = 4v4') && cleaned.contains('6 = 3v3'));
  }

  static bool isLegacyHardcodedTournamentRules(String rawRules) {
    final cleaned = stripInternalTournamentMarkers(rawRules).toLowerCase();
    if (cleaned.isEmpty) return true;
    return cleaned.contains('all joined teams play together in one room') ||
        cleaned.contains('minimum 2 squads/teams rule') ||
        cleaned.contains('minimum 2 squads required') ||
        cleaned.contains('minimum 2 squads/slots required') ||
        cleaned.contains('room id & entry lock:') ||
        cleaned.contains('room id & password shared 10') ||
        cleaned.contains('win proof upload:') ||
        cleaned.contains('format (squad (4v4))') ||
        cleaned.contains('fair play only. no emulators or hacks allowed.') ||
        cleaned.contains('official auto room. entry is free') ||
        cleaned == 'tournament_default_rules';
  }

  /// Resolves the rules text to display for a tournament:
  /// - When format is `1vs1 Duel`, hides any squad auto-format conversion note
  ///   (`8 = 4v4, 6 = 3v3, 4 = 2v2`) and displays 1v1 custom room rules.
  /// - Otherwise uses `tournament['rules']` from Supabase if non-empty and not legacy boilerplate,
  ///   falling back permanently to [defaultTournamentRules].
  static String resolveTournamentDisplayRules(
    Map<String, dynamic>? tournament, {
    String? rawRulesOverride,
    String? formatOverride,
  }) {
    final resolvedFormat = (formatOverride ??
            tournament?['match_format'] ??
            tournament?['game_mode'] ??
            tournament?['format'] ??
            '')
        .toString();
    final bool isDuel = isDuel1v1Format(resolvedFormat);
    final raw = (rawRulesOverride ?? tournament?['rules'] ?? '').toString();
    final cleaned = stripInternalTournamentMarkers(raw);
    if (isDuel) {
      if (cleaned.isEmpty ||
          isLegacyHardcodedTournamentRules(cleaned) ||
          isAutoFormatConversionRules(cleaned)) {
        return defaultDuel1v1Rules;
      }
      return cleaned;
    }
    if (cleaned.isEmpty ||
        isLegacyHardcodedTournamentRules(cleaned) ||
        cleaned == defaultDuel1v1Rules) {
      return defaultTournamentRules;
    }
    return cleaned;
  }

  /// Returns sensible default slot/team limits by format.
  /// - `1vs1 Duel`: strictly 2 slots (1 slot per competitor).
  /// - `Solo`: 48 slots default (supports 48/50 presets + small custom test slots).
  /// - `Squad 4v4`: 2 teams (up to 8 players).
  /// - `Duo` / `Single Match`: 8 slots.
  static int defaultMaxSlotsForFormat(String? format) {
    final lower = (format ?? '').trim().toLowerCase();
    if (isDuel1v1Format(lower)) {
      return 2;
    }
    if (lower.contains('4v4') ||
        lower.contains('3v3') ||
        lower.contains('2v2')) {
      return 2;
    }
    if (lower.contains('solo')) {
      return 48;
    }
    return 8;
  }

  /// Resolves explicit `max_slots` / `max_teams` from Supabase if configured,
  /// locking `1vs1 Duel` strictly to 2 slots and falling back to [defaultMaxSlotsForFormat].
  static int resolveMaxSlotsForTournament(
    Map<String, dynamic>? tournament, {
    String? formatOverride,
  }) {
    final format = formatOverride ??
        (tournament?['match_format'] ??
                tournament?['game_mode'] ??
                tournament?['format'] ??
                'Squad 4v4')
            .toString();
    if (isDuel1v1Format(format)) {
      return 2;
    }
    final rawSlots = tournament?['max_slots'] ??
        tournament?['max_teams'] ??
        tournament?['total_teams'];
    final parsed = int.tryParse(rawSlots?.toString() ?? '');
    if (parsed != null && parsed > 0) {
      return parsed;
    }
    return defaultMaxSlotsForFormat(format);
  }

  /// Appends clean internal mode markers so tournament mode survives even if optional
  /// Supabase schema columns (`tournament_type`, `is_weekly_reward`, `reward_g_coins`)
  /// have not yet been migrated on `public.tournaments`.
  static String encodeRulesWithTournamentMode({
    required String rawRules,
    required bool isWeeklyReward,
    int regularGCoinsReward = 0,
    int requiredAdsToJoin = 0,
    String? matchFormat,
    String? customBannerText,
    int? weeklyEntryFeePerPlayer,
    int? weeklyEntryFeePerTeam,
    TournamentPrizeDistribution? prizeDistribution,
    String? paymentAccountToken,
  }) {
    final bool isDuel = isDuel1v1Format(matchFormat);
    final cleaned = stripInternalTournamentMarkers(rawRules);
    final String effectiveRules;
    if (isDuel) {
      effectiveRules = (cleaned.isEmpty ||
              isLegacyHardcodedTournamentRules(cleaned) ||
              isAutoFormatConversionRules(cleaned))
          ? defaultDuel1v1Rules
          : cleaned;
    } else {
      effectiveRules = (cleaned.isEmpty ||
              isLegacyHardcodedTournamentRules(cleaned) ||
              cleaned == defaultDuel1v1Rules)
          ? defaultTournamentRules
          : cleaned;
    }
    final int safeRequiredAds =
        isWeeklyReward ? 0 : requiredAdsToJoin.clamp(0, 10);
    final List<RegExpMatch> existingBannerMatches =
        _customBannerMarkerRegex.allMatches(rawRules).toList();
    final RegExpMatch? existingBanner = existingBannerMatches.isNotEmpty
        ? existingBannerMatches.last
        : null;
    final String encodedBanner = customBannerText != null
        ? (customBannerText.trim().isNotEmpty
            ? base64UrlEncode(utf8.encode(customBannerText.trim()))
            : '')
        : (existingBanner?.group(1) ?? '').trim();
    final String encodedDist =
        (isWeeklyReward && prizeDistribution != null && prizeDistribution.hasConfiguredPayouts)
            ? prizeDistribution.toBase64UrlToken()
            : '';
    final String cleanPayAcc = (paymentAccountToken ?? '').trim();
    final RegExpMatch? existingSettlement =
        _settlementMarkerRegex.firstMatch(rawRules);
    final RegExpMatch? existingPayAcc =
        _paymentAccountMarkerRegex.firstMatch(rawRules);
    final String effectivePayAcc = paymentAccountToken != null
        ? cleanPayAcc
        : (existingPayAcc?.group(1) ?? '').trim();
    final List<String> markers = <String>[
      isWeeklyReward ? weeklyRewardRulesMarker : regularModeRulesMarker,
      if (!isWeeklyReward && regularGCoinsReward > 0)
        '[GCOINS_REWARD:$regularGCoinsReward]',
      if (!isWeeklyReward && safeRequiredAds > 0)
        '[AD_GATE_ADS:$safeRequiredAds]',
      if (isWeeklyReward && weeklyEntryFeePerPlayer != null)
        '[ENTRY_FEE_PLAYER:${weeklyEntryFeePerPlayer.clamp(0, 100000)}]',
      if (isWeeklyReward && weeklyEntryFeePerTeam != null)
        '[ENTRY_FEE_TEAM:${weeklyEntryFeePerTeam.clamp(0, 400000)}]',
      if (encodedBanner.isNotEmpty) '[CUSTOM_BANNER:$encodedBanner]',
      if (encodedDist.isNotEmpty) '[PRIZE_DIST:$encodedDist]',
      if (isWeeklyReward && effectivePayAcc.isNotEmpty)
        '[PAY_ACC:$effectivePayAcc]',
      if (existingSettlement != null &&
          (existingSettlement.group(1) ?? '').trim().isNotEmpty)
        '[SETTLEMENT:${existingSettlement.group(1)!.trim()}]',
    ];
    return '$effectiveRules\n${markers.join(' ')}';
  }

  /// Authoritative check: returns true ONLY when [tournament] is a Weekly Reward Tournament
  /// (Free Fire / PUBG Mobile, 1,500 PKR reward pool, 8,000 G-Coins/squad or 2,000/player).
  /// Regular / Daily tournaments (default, Free entry) ALWAYS return false.
  static bool isWeeklyRewardTournament(Map<String, dynamic>? tournament) {
    if (tournament == null) return false;

    final dynamic rawBool = tournament['is_weekly_reward'];
    if (rawBool is bool) return rawBool;
    if (rawBool != null) {
      final s = rawBool.toString().trim().toLowerCase();
      if (s == 'true' || s == '1') return true;
      if (s == 'false' || s == '0') return false;
    }

    final String rawType = (tournament['tournament_type'] ??
            tournament['mode_type'] ??
            tournament['reward_type'] ??
            '')
        .toString()
        .trim()
        .toLowerCase();
    if (rawType.isNotEmpty) {
      if (rawType == tournamentModeRegular ||
          rawType.contains('regular') ||
          rawType.contains('daily') ||
          rawType == 'free' ||
          rawType == 'points_only') {
        return false;
      }
      if (rawType == tournamentModeWeeklyReward ||
          rawType.contains('weekly') ||
          rawType.contains('reward')) {
        return true;
      }
    }

    final String rules = (tournament['rules'] ?? '').toString();
    if (rules.contains(regularModeRulesMarker)) return false;
    if (rules.contains(weeklyRewardRulesMarker)) return true;

    // Legacy fallback: NEVER treat a Free / Regular tournament as Weekly Reward.
    // Only consider legacy rows Weekly Reward if entry fee >= 2,000 G-Coins AND prize >= 1,500.
    final int parsedFee = _parseRawNumericValue(tournament['entry_fee']);
    final int parsedPrize = _parseRawNumericValue(tournament['prize_pool']);
    return parsedFee >= weeklyRewardEntryFeePerPlayer &&
        parsedPrize >= weeklyRewardPoolPkr;
  }

  static int _parseRawNumericValue(dynamic raw) {
    if (raw == null) return 0;
    if (raw is num) return raw.toInt();
    final str = raw.toString().trim().toLowerCase();
    if (str.isEmpty || str == 'free' || str == '0') return 0;
    final match = RegExp(r'\d[\d,]*').firstMatch(str);
    if (match == null) return 0;
    return int.tryParse(match.group(0)!.replaceAll(',', '')) ?? 0;
  }

  static int _entryFeeSlotMultiplierForTournament(
    Map<String, dynamic>? tournament,
  ) {
    final String fmt = resolveTournamentFormat(tournament).trim().toLowerCase();
    if (isSinglePlayerSlotFormat(fmt) || fmt.contains('single')) return 1;
    if (fmt.contains('duo')) return 2;
    return maxTeamMembers;
  }

  /// Total entry fee in G-Coins configured for the tournament (`0` for Regular/Daily).
  static int parseTournamentEntryFeeTotal(Map<String, dynamic>? tournament) {
    if (!isWeeklyRewardTournament(tournament)) return 0;

    final int slotMultiplier = _entryFeeSlotMultiplierForTournament(tournament);
    final String rules = (tournament?['rules'] ?? '').toString();

    final int perTeam = _parseRawNumericValue(tournament?['entry_fee_per_team']);
    if (perTeam > 0) return perTeam;

    final teamMarker = _entryFeeTeamMarkerRegex.firstMatch(rules);
    if (teamMarker != null) {
      final int? markerVal = int.tryParse(teamMarker.group(1) ?? '');
      if (markerVal != null && markerVal >= 0) return markerVal;
    }

    final dynamic rawFeeVal = tournament?['entry_fee'];
    final int rawFee = _parseRawNumericValue(rawFeeVal);
    if (rawFee > 0) return rawFee;

    final int perPlayer =
        _parseRawNumericValue(tournament?['entry_fee_per_player']);
    if (perPlayer > 0) return perPlayer * slotMultiplier;

    final playerMarker = _entryFeePlayerMarkerRegex.firstMatch(rules);
    if (playerMarker != null) {
      final int? markerVal = int.tryParse(playerMarker.group(1) ?? '');
      if (markerVal != null && markerVal >= 0) {
        return markerVal * slotMultiplier;
      }
    }

    final String rawFeeStr = (rawFeeVal ?? '').toString().trim().toLowerCase();
    if (rawFeeStr == '0' || rawFeeStr == 'free') return 0;

    return weeklyRewardEntryFeePerPlayer * slotMultiplier;
  }

  /// Per-player entry fee in G-Coins configured for the tournament (`0` for Regular/Daily).
  static int parseTournamentEntryFeePerPlayer(Map<String, dynamic>? tournament) {
    if (!isWeeklyRewardTournament(tournament)) return 0;

    final String rules = (tournament?['rules'] ?? '').toString();
    final int perPlayer =
        _parseRawNumericValue(tournament?['entry_fee_per_player']);
    if (perPlayer > 0) return perPlayer;

    final playerMarker = _entryFeePlayerMarkerRegex.firstMatch(rules);
    if (playerMarker != null) {
      final int? markerVal = int.tryParse(playerMarker.group(1) ?? '');
      if (markerVal != null && markerVal >= 0) return markerVal;
    }

    final int total = parseTournamentEntryFeeTotal(tournament);
    final int slotMultiplier = _entryFeeSlotMultiplierForTournament(tournament);
    if (total <= 0) return 0;
    return (total / slotMultiplier).round();
  }

  /// Optional G-Coins reward configured on a Regular / Daily tournament (`0` by default).
  static int parseRegularTournamentGCoinsReward(Map<String, dynamic>? tournament) {
    if (tournament == null || isWeeklyRewardTournament(tournament)) return 0;
    final int explicit = _parseRawNumericValue(tournament['reward_g_coins']);
    if (explicit > 0) return explicit;
    final String rules = (tournament['rules'] ?? '').toString();
    final markerMatch = _gCoinsRewardMarkerRegex.firstMatch(rules);
    if (markerMatch != null) {
      return int.tryParse(markerMatch.group(1) ?? '0') ?? 0;
    }
    final String prizeStr = (tournament['prize_pool'] ?? '').toString().toLowerCase();
    if (prizeStr.contains('coin')) {
      return _parseRawNumericValue(prizeStr);
    }
    return 0;
  }

  static String getTournamentModeLabel(Map<String, dynamic>? tournament) {
    return isWeeklyRewardTournament(tournament)
        ? 'Reward Tournament'
        : 'Regular / Daily';
  }

  static String getTournamentEntryFeeDisplayLabel(
    Map<String, dynamic>? tournament, {
    bool compact = false,
  }) {
    if (isWeeklyRewardTournament(tournament)) {
      final bool isSinglePlayer = isSoloTournament(tournament);
      final int effectiveFee = isSinglePlayer
          ? parseTournamentEntryFeePerPlayer(tournament)
          : parseTournamentEntryFeeTotal(tournament);
      if (effectiveFee <= 0) {
        return compact ? 'Free' : 'Free (PKR 0)';
      }
      final String feeStr = formatCoinCount(effectiveFee);
      if (isSinglePlayer) {
        return compact ? 'PKR $feeStr' : 'PKR $feeStr / Player';
      }
      return compact ? 'PKR $feeStr / Team' : 'PKR $feeStr / Squad';
    }
    return compact ? 'Free' : 'Free (PKR 0)';
  }

  /// Clean reward display text for cards, detail screens, and ceremonies.
  /// Never hardcodes legacy 1,500 PKR / UC / Diamonds text.
  static String getTournamentRewardDisplayLabel(
    Map<String, dynamic>? tournament, {
    bool includePoints = true,
    bool compact = false,
    String? formatOverride,
  }) {
    final bool showTeamPoints = includePoints &&
        !isSoloTournament(tournament, formatOverride: formatOverride);
    if (isWeeklyRewardTournament(tournament)) {
      return showTeamPoints
          ? 'Direct Payout • +$tournamentWinPointsAward Pts'
          : 'Direct Payout';
    }

    final int gCoins = parseRegularTournamentGCoinsReward(tournament);
    if (gCoins > 0) {
      return showTeamPoints
          ? '+${formatCoinCount(gCoins)} G-Coins • +$tournamentWinPointsAward Pts'
          : '+${formatCoinCount(gCoins)} G-Coins';
    }
    if (!showTeamPoints) {
      return '';
    }
    return '+$tournamentWinPointsAward Leaderboard Pts';
  }

  /// Synchronous cache lookup to test if a tournament ID / weekKey belongs to a Weekly Reward Tournament.
  /// Returns `null` if tournament is not yet in cache.
  static bool? isCachedTournamentWeeklyReward(String rawTournamentIdOrWeekKey) {
    final String cleanTid =
        SupabaseService.extractTournamentIdFromKey(rawTournamentIdOrWeekKey)
            .trim()
            .toLowerCase();
    if (cleanTid.isEmpty) return false;
    for (final t in SupabaseService.cachedTournaments) {
      final String tid = (t['id'] ?? '').toString().trim().toLowerCase();
      if (tid == cleanTid) {
        return isWeeklyRewardTournament(t);
      }
    }
    return null;
  }

  /// Async authoritative lookup for whether a tournament ID / `tourn_<id>` weekKey
  /// is a Weekly Reward Tournament. Fails closed (`false`) if Regular or unknown.
  static Future<bool> isTournamentIdWeeklyReward(
    String rawTournamentIdOrWeekKey, {
    Map<String, dynamic>? tournamentRow,
  }) async {
    if (tournamentRow != null && tournamentRow.isNotEmpty) {
      return isWeeklyRewardTournament(tournamentRow);
    }
    final String cleanTid =
        SupabaseService.extractTournamentIdFromKey(rawTournamentIdOrWeekKey)
            .trim();
    if (cleanTid.isEmpty || cleanTid.toLowerCase().contains('_w')) {
      return false;
    }

    final bool? cached = isCachedTournamentWeeklyReward(cleanTid);
    if (cached != null) return cached;

    try {
      final row = await SupabaseService.client
          .from('tournaments')
          .select()
          .eq('id', cleanTid)
          .maybeSingle();
      if (row != null) {
        return isWeeklyRewardTournament(Map<String, dynamic>.from(row));
      }
    } catch (_) {}
    return false;
  }

  /// Returns `true` ONLY when [tournament] has a real (non-rejected) Win Proof
  /// with a non-empty `proof_url`, either on the tournament row or via a matching
  /// `tourn_proof_<id>` row with a non-empty `proof_image_url`.
  static bool hasTournamentWinProofUploaded(
    Map<String, dynamic>? tournament, {
    String? tournamentId,
    Iterable<Map<String, dynamic>>? allClaims,
  }) {
    final String proofStatus =
        (tournament?['proof_status'] ?? '').toString().trim().toLowerCase();
    if (proofStatus == 'rejected' || proofStatus == 'declined') return false;

    final String proofUrl = (tournament?['proof_url'] ??
            tournament?['win_proof_url'] ??
            tournament?['proof_image_url'] ??
            '')
        .toString()
        .trim();
    if (proofUrl.isNotEmpty) return true;

    final String cleanTid = (tournamentId ?? tournament?['id'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    if (cleanTid.isNotEmpty) {
      final String targetProofWk = 'tourn_proof_$cleanTid';
      final Iterable<Map<String, dynamic>> claimsSource =
          allClaims ?? SupabaseService.cachedRewardClaims;
      for (final c in claimsSource) {
        final String wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
        if (wk != targetProofWk) continue;
        final String st = (c['status'] ?? '').toString().trim().toLowerCase();
        if (st == 'rejected' ||
            st == 'declined' ||
            st == 'deleted' ||
            SupabaseService.isRewardClaimDeletedInSession(c)) {
          continue;
        }
        final String img = SupabaseService.extractProofImageUrlFromRow(c);
        if (img.isNotEmpty) {
          return true;
        }
      }
    }
    return false;
  }

  /// Batch-fetches tournament IDs -> verified non-empty `proof_url` from Supabase
  /// where a real proof record exists for `tournament_id` (across `reward_claims`
  /// `tourn_proof_<id>` and `tournament_registrations`). Rows with null/empty
  /// `proof_url` (e.g. default `proof_status = 'pending'`) are strictly ignored.
  static Future<Map<String, String>> fetchProofUrlsByTournamentIds(
    Iterable<String> tournamentIds,
  ) async {
    final List<String> cleanIds = tournamentIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (cleanIds.isEmpty) return <String, String>{};

    final Map<String, String> lowerToOriginal = <String, String>{
      for (final id in cleanIds) id.toLowerCase(): id,
    };
    final Map<String, String> proofUrlById = <String, String>{};

    // 1. Check `reward_claims` for `tourn_proof_<tournamentId>` rows with non-empty image URL
    final Future<void> checkClaims = () async {
      try {
        final List<String> weekKeys =
            cleanIds.map((id) => 'tourn_proof_$id').toList();
        final res = await SupabaseService.client
            .from('reward_claims')
            .select('week_key, status, proof_image_url, admin_note')
            .inFilter('week_key', weekKeys)
            .timeout(const Duration(seconds: 6));
        for (final raw in (res as Iterable)) {
          if (raw is! Map) continue;
          final row = Map<String, dynamic>.from(raw);
          final st = (row['status'] ?? '').toString().trim().toLowerCase();
          if (st == 'rejected' ||
              st == 'declined' ||
              st == 'deleted' ||
              SupabaseService.isRewardClaimDeletedInSession(row)) {
            continue;
          }
          final url = SupabaseService.extractProofImageUrlFromRow(row);
          if (url.isEmpty) continue;
          final wk = (row['week_key'] ?? '').toString().trim();
          final lowerWk = wk.toLowerCase();
          if (!lowerWk.startsWith('tourn_proof_')) continue;
          final rawTid = lowerWk.substring('tourn_proof_'.length).trim();
          final matched = lowerToOriginal[rawTid];
          if (matched != null) {
            proofUrlById[matched] = url;
          }
        }
      } catch (e) {
        debugPrint('[TeamService] Batch reward_claims proof check skipped: $e');
      }
    }();

    // 2. Check `tournament_registrations` for any row with a real non-empty proof URL
    final Future<void> checkRegistrations = () async {
      try {
        dynamic res;
        try {
          res = await SupabaseService.client
              .from('tournament_registrations')
              .select(
                'tournament_id, proof_status, proof_url, win_proof_url, proof_image_url',
              )
              .inFilter('tournament_id', cleanIds)
              .timeout(const Duration(seconds: 6));
        } catch (_) {
          res = await SupabaseService.client
              .from('tournament_registrations')
              .select('tournament_id, proof_status, proof_url')
              .inFilter('tournament_id', cleanIds)
              .timeout(const Duration(seconds: 6));
        }
        if (res is Iterable) {
          for (final raw in res) {
            if (raw is! Map) continue;
            final row = Map<String, dynamic>.from(raw);
            final tid = (row['tournament_id'] ?? '').toString().trim();
            if (tid.isEmpty) continue;
            final st =
                (row['proof_status'] ?? '').toString().trim().toLowerCase();
            if (st == 'rejected' || st == 'declined') continue;
            final url = SupabaseService.extractProofImageUrlFromRow(row);
            if (url.isNotEmpty) {
              final matched = lowerToOriginal[tid.toLowerCase()] ?? tid;
              proofUrlById[matched] = url;
            }
          }
        }
      } catch (e) {
        debugPrint('[TeamService] Batch registrations proof check skipped: $e');
      }
    }();

    // 3. Check `proof_history` for any non-rejected row with a real non-empty proof URL
    final Future<void> checkProofHistory = () async {
      try {
        final res = await SupabaseService.client
            .from('proof_history')
            .select('tournament_id, status, proof_url')
            .inFilter('tournament_id', cleanIds)
            .timeout(const Duration(seconds: 6));
        if (res is Iterable) {
          for (final raw in res) {
            if (raw is! Map) continue;
            final row = Map<String, dynamic>.from(raw);
            final tid = (row['tournament_id'] ?? '').toString().trim();
            if (tid.isEmpty) continue;
            final st = (row['status'] ?? '').toString().trim().toLowerCase();
            if (st == 'rejected' || st == 'declined' || st == 'deleted') {
              continue;
            }
            final url = SupabaseService.extractProofImageUrlFromRow(row);
            if (url.isNotEmpty) {
              final matched = lowerToOriginal[tid.toLowerCase()] ?? tid;
              proofUrlById[matched] = url;
            }
          }
        }
      } catch (e) {
        debugPrint('[TeamService] Batch proof_history check skipped: $e');
      }
    }();

    await Future.wait<void>([checkClaims, checkRegistrations, checkProofHistory]);
    return proofUrlById;
  }

  static Future<Set<String>> fetchProofSubmittedTournamentIds(
    Iterable<String> tournamentIds,
  ) async {
    final map = await fetchProofUrlsByTournamentIds(tournamentIds);
    return map.keys.toSet();
  }

  /// Live single-tournament check used right before calling squad registration
  /// mutations/RPCs to guarantee registration is blocked ONLY when a real proof
  /// record with a non-empty `proof_url` exists or tournament status is `completed`.
  static Future<bool> hasAnyProofSubmittedForTournament(
    String tournamentId, {
    Map<String, dynamic>? tournament,
  }) async {
    final cleanTid = tournamentId.trim();
    if (tournament != null) {
      final tStatus =
          (tournament['status'] ?? '').toString().trim().toLowerCase();
      if (tStatus == 'completed' || hasTournamentWinProofUploaded(tournament)) {
        return true;
      }
    }
    if (cleanTid.isEmpty) return false;

    try {
      final freshRow = await SupabaseService.client
          .from('tournaments')
          .select()
          .eq('id', cleanTid)
          .maybeSingle()
          .timeout(const Duration(seconds: 5));
      if (freshRow != null) {
        final freshMap = Map<String, dynamic>.from(freshRow);
        final freshStatus =
            (freshMap['status'] ?? '').toString().trim().toLowerCase();
        if (freshStatus == 'completed' ||
            hasTournamentWinProofUploaded(freshMap)) {
          return true;
        }
      }
    } catch (_) {}

    final proofUrlMap = await fetchProofUrlsByTournamentIds([cleanTid]);
    return proofUrlMap.isNotEmpty;
  }

  /// Synchronous cache check for whether Win Proof has been uploaded for [rawTournamentIdOrWeekKey].
  /// Returns `null` if neither the tournament nor a `tourn_proof_<id>` row is in local cache yet.
  static bool? isCachedTournamentProofUploaded(
    String rawTournamentIdOrWeekKey, {
    Iterable<Map<String, dynamic>>? allClaims,
  }) {
    final String cleanTid =
        SupabaseService.extractTournamentIdFromKey(rawTournamentIdOrWeekKey)
            .trim()
            .toLowerCase();
    if (cleanTid.isEmpty) return false;

    Map<String, dynamic>? matchedTourn;
    for (final t in SupabaseService.cachedTournaments) {
      final String tid = (t['id'] ?? '').toString().trim().toLowerCase();
      if (tid == cleanTid) {
        matchedTourn = t;
        break;
      }
    }

    if (matchedTourn != null) {
      return hasTournamentWinProofUploaded(
        matchedTourn,
        tournamentId: cleanTid,
        allClaims: allClaims,
      );
    }

    // Even if tournament row isn't cached yet, check if a live tourn_proof_<tid> row exists
    if (hasTournamentWinProofUploaded(
      null,
      tournamentId: cleanTid,
      allClaims: allClaims,
    )) {
      return true;
    }

    return null;
  }

  /// Returns `true` ONLY when [tournament]'s Win Proof has been explicitly approved/accepted
  /// by an admin. Always returns `false` while Win Proof is under review, pending, or rejected.
  static bool hasTournamentWinProofApproved(
    Map<String, dynamic>? tournament, {
    String? tournamentId,
    Iterable<Map<String, dynamic>>? allClaims,
  }) {
    if (tournament == null || tournament.isEmpty) return false;
    final String proofStatus =
        (tournament['proof_status'] ?? '').toString().trim().toLowerCase();
    final String tStatus =
        (tournament['status'] ?? '').toString().trim().toLowerCase();

    if (proofStatus == 'rejected' ||
        proofStatus == 'under_review' ||
        proofStatus == 'pending' ||
        proofStatus == 'submitted') {
      return false;
    }

    final bool explicitlyApproved =
        proofStatus == 'approved' || proofStatus == 'accepted';
    if (explicitlyApproved) return true;

    // Check if an unapproved `tourn_proof_<id>` submission row is still waiting for admin review
    final String cleanTid = (tournamentId ?? tournament['id'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    if (cleanTid.isNotEmpty) {
      final String targetProofWk = 'tourn_proof_$cleanTid';
      final Iterable<Map<String, dynamic>> claimsSource =
          allClaims ?? SupabaseService.cachedRewardClaims;
      for (final c in claimsSource) {
        final String wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
        if (wk != targetProofWk) continue;
        final String st = (c['status'] ?? '').toString().trim().toLowerCase();
        if (st == 'approved' || st == 'accepted') return true;
        if (st != 'deleted' &&
            !SupabaseService.isRewardClaimDeletedInSession(c)) {
          // A live pending/under_review win-proof row exists -> still waiting for admin approval
          return false;
        }
      }
    }

    // Legacy completed tournaments with an assigned winner and no pending proof review
    final String winnerId = (tournament['winner_team_id'] ??
            tournament['winner_team_name'] ??
            tournament['winner_user_id'] ??
            '')
        .toString()
        .trim();
    return tStatus == 'completed' && proofStatus.isEmpty && winnerId.isNotEmpty;
  }

  /// Synchronous cache check for whether Win Proof has been **approved by an admin** for
  /// [rawTournamentIdOrWeekKey]. Fails closed (`false`) while under review or uncached.
  static bool? isCachedTournamentProofApproved(
    String rawTournamentIdOrWeekKey, {
    Iterable<Map<String, dynamic>>? allClaims,
  }) {
    final String cleanTid =
        SupabaseService.extractTournamentIdFromKey(rawTournamentIdOrWeekKey)
            .trim()
            .toLowerCase();
    if (cleanTid.isEmpty) return false;

    Map<String, dynamic>? matchedTourn;
    for (final t in SupabaseService.cachedTournaments) {
      final String tid = (t['id'] ?? '').toString().trim().toLowerCase();
      if (tid == cleanTid) {
        matchedTourn = t;
        break;
      }
    }

    if (matchedTourn == null) return false;
    return hasTournamentWinProofApproved(
      matchedTourn,
      tournamentId: cleanTid,
      allClaims: allClaims,
    );
  }

  /// Authoritative async verification for whether a tournament qualifies for a redeemable
  /// reward claim:
  /// 1. Admin MUST have enabled rewards on this tournament (`isWeeklyRewardTournament == true`).
  /// 2. Win Proof MUST have been **approved by an admin** (`hasTournamentWinProofApproved == true`).
  /// Remains locked while Win Proof is under review / pending / rejected.
  static Future<Map<String, dynamic>> verifyTournamentRewardClaimEligibility(
    String rawTournamentIdOrWeekKey, {
    Map<String, dynamic>? tournamentRow,
  }) async {
    final String cleanTid =
        SupabaseService.extractTournamentIdFromKey(rawTournamentIdOrWeekKey)
            .trim();
    if (cleanTid.isEmpty || cleanTid.toLowerCase().contains('_w')) {
      return const {
        'eligible': false,
        'isRewardEnabled': false,
        'hasWinProof': false,
        'reason':
            'This match does not qualify for a Reward Tournament claim.',
      };
    }

    Map<String, dynamic>? resolvedTourn =
        (tournamentRow != null && tournamentRow.isNotEmpty)
            ? Map<String, dynamic>.from(tournamentRow)
            : null;

    if (resolvedTourn == null) {
      try {
        final row = await SupabaseService.client
            .from('tournaments')
            .select()
            .eq('id', cleanTid)
            .maybeSingle();
        if (row != null) {
          resolvedTourn = Map<String, dynamic>.from(row);
        }
      } catch (_) {}
    }

    if (resolvedTourn == null) {
      for (final t in SupabaseService.cachedTournaments) {
        if ((t['id'] ?? '').toString().trim().toLowerCase() ==
            cleanTid.toLowerCase()) {
          resolvedTourn = Map<String, dynamic>.from(t);
          break;
        }
      }
    }

    if (resolvedTourn == null) {
      return const {
        'eligible': false,
        'isRewardEnabled': false,
        'hasWinProof': false,
        'reason':
            'Could not verify this tournament as an admin-enabled Reward Tournament.',
      };
    }

    final bool isRewardEnabled = isWeeklyRewardTournament(resolvedTourn);
    if (!isRewardEnabled) {
      return const {
        'eligible': false,
        'isRewardEnabled': false,
        'hasWinProof': false,
        'reason':
            'Regular / Daily tournaments award leaderboard points/G-Coins only and do not unlock Redeem / Claim Reward.',
      };
    }

    final String proofStatus =
        (resolvedTourn['proof_status'] ?? '').toString().trim().toLowerCase();
    if (proofStatus == 'rejected') {
      return const {
        'eligible': false,
        'isRewardEnabled': true,
        'hasWinProof': false,
        'reason':
            'Win Proof for this Reward Tournament was rejected. Please upload a valid Win Proof for admin approval.',
      };
    }

    if (proofStatus == 'under_review' ||
        proofStatus == 'pending' ||
        proofStatus == 'submitted') {
      return const {
        'eligible': false,
        'isRewardEnabled': true,
        'hasWinProof': false,
        'reason':
            'Win Proof is currently under admin review. Redeem / Claim Reward unlocks only after an admin approves your Win Proof.',
      };
    }

    // Double-check live `tourn_proof_<cleanTid>` row in Supabase if proof_status is not yet 'approved'
    bool hasPendingProofRow = false;
    if (proofStatus != 'approved' && proofStatus != 'accepted') {
      try {
        final proofRow = await SupabaseService.client
            .from('reward_claims')
            .select('id, status')
            .eq('week_key', 'tourn_proof_$cleanTid')
            .maybeSingle();
        if (proofRow != null) {
          final st = (proofRow['status'] ?? '').toString().trim().toLowerCase();
          if (st != 'approved' && st != 'accepted' && st != 'deleted') {
            hasPendingProofRow = true;
          }
        }
      } catch (_) {}
    }

    if (hasPendingProofRow) {
      return const {
        'eligible': false,
        'isRewardEnabled': true,
        'hasWinProof': false,
        'reason':
            'Win Proof is currently under admin review. Redeem / Claim Reward unlocks only after an admin approves your Win Proof.',
      };
    }

    final bool isApproved = hasTournamentWinProofApproved(
      resolvedTourn,
      tournamentId: cleanTid,
    );

    if (!isApproved) {
      return const {
        'eligible': false,
        'isRewardEnabled': true,
        'hasWinProof': false,
        'reason':
            'Win Proof must be uploaded and approved by an admin before redeeming this reward.',
      };
    }

    return const {
      'eligible': true,
      'isRewardEnabled': true,
      'hasWinProof': true,
      'reason': '',
    };
  }

  /// Revokes any `'unclaimed'` tournament reward rows for [tournamentId] when Admin
  /// rejects the submitted Win Proof, returning the user's Redeem button back to blurred/disabled.
  Future<void> revokeUnclaimedTournamentRewardsForRejectedProof(
    String tournamentId,
  ) async {
    final String cleanTid =
        SupabaseService.extractTournamentIdFromKey(tournamentId).trim();
    if (cleanTid.isEmpty) return;
    final String baseWk = 'tourn_$cleanTid'.toLowerCase();

    try {
      await SupabaseService.client
          .from('reward_claims')
          .delete()
          .ilike('week_key', '$baseWk%')
          .eq('status', 'unclaimed');
    } catch (e) {
      debugPrint(
        '[TeamService] revokeUnclaimedTournamentRewardsForRejectedProof error: $e',
      );
    }

    SupabaseService.cachedRewardClaims.removeWhere((c) {
      final wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
      final st = (c['status'] ?? '').toString().trim().toLowerCase();
      return wk.startsWith(baseWk) &&
          !wk.startsWith('tourn_proof_') &&
          st == 'unclaimed';
    });

    for (int i = 0; i < SupabaseService.cachedTournaments.length; i++) {
      final t = SupabaseService.cachedTournaments[i];
      if ((t['id'] ?? '').toString().trim().toLowerCase() ==
          cleanTid.toLowerCase()) {
        SupabaseService.cachedTournaments[i] = {
          ...t,
          'proof_status': 'rejected',
          'proof_url': null,
        };
      }
    }
  }

  /// Inserts or updates a tournament row in `public.tournaments` with automatic fallback
  /// if optional mode columns (`tournament_type`, `is_weekly_reward`, `entry_fee_per_player`,
  /// `entry_fee_per_team`, `reward_g_coins`) are not present in the remote schema yet.
  static Future<Map<String, dynamic>?> insertOrUpdateTournamentSafely({
    required Map<String, dynamic> payload,
    String? existingId,
    String? enforceCreatedByUserId,
  }) async {
    const List<String> optionalCols = [
      'tournament_type',
      'is_weekly_reward',
      'entry_fee_per_player',
      'entry_fee_per_team',
      'reward_g_coins',
      'required_ads_to_join',
      'custom_banner_text',
      'prize_distribution',
    ];
    const List<String> mirrorCols = [
      'max_teams',
      'max_slots',
      'game',
      'game_mode',
      'match_format',
    ];

    Future<Map<String, dynamic>?> runWrite(Map<String, dynamic> data) async {
      if (existingId != null && existingId.trim().isNotEmpty) {
        var query = SupabaseService.client
            .from('tournaments')
            .update(data)
            .eq('id', existingId.trim());
        final ownerId = enforceCreatedByUserId?.trim() ?? '';
        if (ownerId.isNotEmpty) {
          query = query.eq('created_by', ownerId);
        }
        final res = await query.select().maybeSingle();
        if (ownerId.isNotEmpty && res == null) {
          throw PostgrestException(
            message: 'Permission denied: You can only edit tournaments you created.',
            code: '42501',
          );
        }
        return res != null ? Map<String, dynamic>.from(res) : data;
      } else {
        final res = await SupabaseService.client
            .from('tournaments')
            .insert(data)
            .select()
            .maybeSingle();
        return res != null ? Map<String, dynamic>.from(res) : data;
      }
    }

    final workingPayload = Map<String, dynamic>.from(payload);
    final int maxAttempts = optionalCols.length + mirrorCols.length + 2;
    for (int attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        return await runWrite(workingPayload);
      } catch (e) {
        final errLower = e.toString().toLowerCase();
        // Never misclassify RLS / permission denied errors as missing columns
        if (errLower.contains('42501') ||
            errLower.contains('row-level security') ||
            errLower.contains('permission denied')) {
          rethrow;
        }
        final bool isMissingColumn = errLower.contains('42703') ||
            errLower.contains('pgrst204') ||
            errLower.contains('column') ||
            errLower.contains('schema cache');
        if (!isMissingColumn || attempt >= maxAttempts - 1) {
          rethrow;
        }
        bool removedAny = false;
        // Strip ONLY the exact column(s) reported missing by Postgres/PostgREST
        // so existing columns like `custom_banner_text` are never silently dropped.
        for (final col in [...optionalCols, ...mirrorCols]) {
          if (workingPayload.containsKey(col) && errLower.contains(col)) {
            workingPayload.remove(col);
            removedAny = true;
          }
        }
        if (!removedAny) {
          final colMatch = RegExp(
            r'''(?:column\s+['"]?|could not find the\s+['"])([a-z0-9_]+)['"]?''',
          ).firstMatch(errLower);
          final String? reportedCol = colMatch?.group(1);
          if (reportedCol != null &&
              reportedCol != 'rules' &&
              reportedCol != 'title' &&
              workingPayload.containsKey(reportedCol)) {
            workingPayload.remove(reportedCol);
            removedAny = true;
          }
        }
        if (!removedAny) {
          for (final col in optionalCols) {
            if (workingPayload.remove(col) != null) {
              removedAny = true;
            }
          }
        }
        if (!removedAny) {
          rethrow;
        }
      }
    }
    return await runWrite(workingPayload);
  }

  /// Resolves all active unique member IDs for [teamId] (leader first, then teammates).
  Future<List<String>> resolveSquadMemberIds(String teamId) async {
    final String cleanTeamId = teamId.trim();
    if (cleanTeamId.isEmpty) return const <String>[];
    final String teamUuid = SupabaseService.toUuid(cleanTeamId);

    final List<String> ids = <String>[];
    final Set<String> seenLower = <String>{};
    void addUid(String raw) {
      final u = raw.trim();
      if (u.isEmpty) return;
      final lower = u.toLowerCase();
      final uuidLower = SupabaseService.toUuid(u).toLowerCase();
      if (!seenLower.contains(lower) && !seenLower.contains(uuidLower)) {
        seenLower.add(lower);
        seenLower.add(uuidLower);
        ids.add(u);
      }
    }

    try {
      final teamRow = await SupabaseService.client
          .from('teams')
          .select('id, leader_id, members')
          .or('id.eq.$teamUuid,id.eq.$cleanTeamId')
          .maybeSingle();
      if (teamRow != null) {
        addUid((teamRow['leader_id'] ?? '').toString());
        final rawMembers = teamRow['members'];
        if (rawMembers is List) {
          for (final m in rawMembers) {
            addUid((m ?? '').toString());
          }
        }
      }
    } catch (_) {}

    try {
      final rows = await SupabaseService.client
          .from('team_members')
          .select('user_id')
          .or('team_id.eq.$teamUuid,team_id.eq.$cleanTeamId');
      for (final r in rows) {
        addUid((r['user_id'] ?? '').toString());
      }
    } catch (_) {}

    final cached = getCachedTeam(cleanTeamId);
    if (cached != null) {
      addUid(cached.leaderId);
      for (final m in cached.members) {
        addUid(m);
      }
    }

    return ids;
  }

  /// Fetches a player's authoritative personal G-Coins balance and display handle.
  static Future<Map<String, dynamic>> _fetchPlayerBalanceAndHandle(
    String userId, {
    required bool isCurrentUser,
  }) async {
    final String cleanUid = userId.trim();
    final String targetUuid =
        isValidUuid(cleanUid) ? cleanUid : SupabaseService.toUuid(cleanUid);
    int balance = 0;
    String handle = 'Player';

    if (isCurrentUser) {
      balance = CoinWalletService().gCoinsBalance.value;
      if (balance <= 0) {
        balance = CoinWalletService().currentWallet?.coins ?? 0;
      }
    }

    try {
      Map<String, dynamic>? walletRow = await SupabaseService.client
          .from('coin_wallets')
          .select('coins')
          .eq('user_id', cleanUid)
          .limit(1)
          .maybeSingle();
      if (walletRow == null && targetUuid != cleanUid) {
        walletRow = await SupabaseService.client
            .from('coin_wallets')
            .select('coins')
            .eq('user_id', targetUuid)
            .limit(1)
            .maybeSingle();
      }
      if (walletRow != null) {
        final dbCoins = (walletRow['coins'] as num?)?.toInt() ?? 0;
        if (!isCurrentUser || dbCoins > balance || balance == 0) {
          balance = dbCoins;
        }
      }
    } catch (_) {}

    try {
      Map<String, dynamic>? userRow;
      if (isValidUuid(cleanUid)) {
        userRow = await SupabaseService.client
            .from('users')
            .select('coins, username, name, full_name, display_name')
            .eq('id', cleanUid)
            .limit(1)
            .maybeSingle();
      }
      userRow ??= await SupabaseService.client
          .from('users')
          .select('coins, username, name, full_name, display_name')
          .eq('uid', cleanUid)
          .limit(1)
          .maybeSingle();
      if (userRow != null) {
        final uCoins = (userRow['coins'] as num?)?.toInt() ?? 0;
        if (balance <= 0 && uCoins > 0) balance = uCoins;
        final rawName = (userRow['username'] ??
                userRow['display_name'] ??
                userRow['name'] ??
                userRow['full_name'] ??
                '')
            .toString()
            .trim();
        if (rawName.isNotEmpty) {
          handle = TeamModel.sanitizePublicHandle(rawName, fallback: 'Player');
        }
      }
    } catch (_) {}

    return {'balance': balance, 'handle': handle};
  }

  /// Resolves the best matching team for [userId] for a given [tournament],
  /// matching the tournament's game (Free Fire / PUBG Mobile) first and preferring
  /// a full 4-player squad so multi-game leaders never fail or pick the wrong team.
  Future<TeamModel?> resolveUserTeamForTournament({
    required String userId,
    required Map<String, dynamic> tournament,
    String? preferredTeamId,
  }) async {
    final String cleanUid = userId.trim();
    if (cleanUid.isEmpty) return null;

    final String rawTournGame =
        (tournament['game'] ?? tournament['game_name'] ?? '').toString().trim();
    final String targetGameKey =
        rawTournGame.isNotEmpty ? normalizeGameKey(rawTournGame) : '';
    final String prefClean = (preferredTeamId ?? '').trim().toLowerCase();
    final String prefUuid =
        prefClean.isNotEmpty ? SupabaseService.toUuid(prefClean).toLowerCase() : '';

    List<TeamModel> userTeams = <TeamModel>[];
    try {
      userTeams = await getUserTeams(cleanUid);
    } catch (_) {}

    if (userTeams.isEmpty) {
      final cached = getCachedUserTeams(cleanUid);
      if (cached != null && cached.isNotEmpty) {
        userTeams = List<TeamModel>.from(cached);
      }
    }

    if (userTeams.isEmpty) {
      // Direct fallback query if getUserTeams returned empty
      final String uidUuid = SupabaseService.toUuid(cleanUid);
      final Set<String> candidateTeamIds = <String>{};
      try {
        final leaderRows = await SupabaseService.client
            .from('teams')
            .select()
            .or('leader_id.eq.$cleanUid,leader_id.eq.$uidUuid');
        for (final r in leaderRows) {
          final m = Map<String, dynamic>.from(r);
          final t = TeamModel.fromSupabase(m);
          if (t.id.isNotEmpty && candidateTeamIds.add(t.id.toLowerCase())) {
            userTeams.add(t);
          }
        }
      } catch (_) {}
      try {
        final memberRows = await SupabaseService.client
            .from('team_members')
            .select('team_id')
            .or('user_id.eq.$cleanUid,user_id.eq.$uidUuid');
        for (final r in memberRows) {
          final tid = (r['team_id'] ?? '').toString().trim();
          if (tid.isEmpty || !candidateTeamIds.add(tid.toLowerCase())) continue;
          final t = await getTeam(tid);
          if (t != null) userTeams.add(t);
        }
      } catch (_) {}
    }

    if (userTeams.isEmpty) return null;

    // Filter by tournament game when specified
    final List<TeamModel> gameMatched = targetGameKey.isNotEmpty
        ? userTeams
            .where((t) => normalizeGameKey(t.game) == targetGameKey)
            .toList()
        : List<TeamModel>.from(userTeams);

    final List<TeamModel> pool =
        gameMatched.isNotEmpty ? gameMatched : userTeams;

    // Prefer: (1) full 4-member squad in matching game, (2) preferredTeamId, (3) largest squad
    pool.sort((a, b) {
      final bool aFull = a.memberCount >= maxTeamMembers;
      final bool bFull = b.memberCount >= maxTeamMembers;
      if (aFull != bFull) return aFull ? -1 : 1;

      if (prefClean.isNotEmpty) {
        final bool aPref = a.id.trim().toLowerCase() == prefClean ||
            SupabaseService.toUuid(a.id.trim()).toLowerCase() == prefUuid;
        final bool bPref = b.id.trim().toLowerCase() == prefClean ||
            SupabaseService.toUuid(b.id.trim()).toLowerCase() == prefUuid;
        if (aPref != bPref) return aPref ? -1 : 1;
      }

      return b.memberCount.compareTo(a.memberCount);
    });

    return pool.first;
  }

  /// Checks whether [err] is the legacy Postgres `P0001` trigger error
  /// `"Registration closed! This tournament is <NULL>"`.
  static bool _isNullTournamentStatusTriggerError(Object err) {
    final String msg = err is PostgrestException
        ? '${err.code ?? ''} ${err.message}'.toLowerCase()
        : err.toString().toLowerCase();
    final bool isP0001 =
        (err is PostgrestException && err.code == 'P0001') ||
        msg.contains('p0001');
    final bool isClosedNull = msg.contains('registration closed') &&
        (msg.contains('<null>') || msg.contains('is null'));
    return isP0001 && isClosedNull;
  }

  /// Checks whether [err] indicates a missing Supabase RPC function.
  static bool _isMissingRpcError(Object err) {
    final String msg = err is PostgrestException
        ? '${err.code ?? ''} ${err.message} ${err.details ?? ''}'.toLowerCase()
        : err.toString().toLowerCase();
    return msg.contains('42883') ||
        msg.contains('pgrst202') ||
        msg.contains('could not find the function') ||
        (msg.contains('function') && msg.contains('does not exist'));
  }

  /// Checks whether [err] indicates a unique constraint violation (duplicate registration).
  static bool _isDuplicateRegistrationError(Object err) {
    if (err is PostgrestException && err.code == '23505') return true;
    final String msg = err.toString().toLowerCase();
    return msg.contains('23505') || msg.contains('duplicate key');
  }

  /// Inserts a row into `tournament_registrations` with column-schema fallbacks
  /// (`leader_id` / `slot_number` -> `user_id`), optionally returning the inserted row.
  Future<Map<String, dynamic>?> _insertRegistrationRowWithColumnFallback({
    required String tournamentId,
    required String actingUserId,
    String? teamId,
    int? slotNumber,
    bool returningRow = false,
  }) async {
    Future<Map<String, dynamic>?> runInsert(Map<String, dynamic> payload) async {
      if (returningRow) {
        final res = await SupabaseService.client
            .from('tournament_registrations')
            .insert(payload)
            .select()
            .maybeSingle();
        return res != null ? Map<String, dynamic>.from(res) : null;
      }
      await SupabaseService.client
          .from('tournament_registrations')
          .insert(payload);
      return null;
    }

    final Map<String, dynamic> primary = <String, dynamic>{
      'tournament_id': tournamentId,
      if (teamId != null && teamId.trim().isNotEmpty) 'team_id': teamId.trim(),
      'leader_id': actingUserId,
      if (slotNumber != null && slotNumber > 0) 'slot_number': slotNumber,
    };

    try {
      return await runInsert(primary);
    } catch (e) {
      final String errStr = e.toString().toLowerCase();
      final bool missingLeaderCol = errStr.contains('leader_id');
      final bool missingSlotCol = errStr.contains('slot_number');
      if (!missingLeaderCol && !missingSlotCol) rethrow;

      final Map<String, dynamic> fallback = <String, dynamic>{
        'tournament_id': tournamentId,
        if (teamId != null && teamId.trim().isNotEmpty) 'team_id': teamId.trim(),
        if (missingLeaderCol) 'user_id': actingUserId else 'leader_id': actingUserId,
        if (!missingSlotCol && slotNumber != null && slotNumber > 0)
          'slot_number': slotNumber,
      };
      try {
        return await runInsert(fallback);
      } catch (e2) {
        final String err2Str = e2.toString().toLowerCase();
        if (err2Str.contains('leader_id') || err2Str.contains('slot_number')) {
          final Map<String, dynamic> minimal = <String, dynamic>{
            'tournament_id': tournamentId,
            if (teamId != null && teamId.trim().isNotEmpty)
              'team_id': teamId.trim(),
            'user_id': actingUserId,
          };
          return await runInsert(minimal);
        }
        rethrow;
      }
    }
  }

  /// Registers a validated Squad/Team into a non-Solo tournament without touching
  /// the working Solo registration flow.
  ///
  /// Performs:
  /// 1. Authenticated user check + authoritative `teams.id` & squad membership validation.
  /// 2. Live `tournaments` existence & status verification (healing `NULL`/blank status to `'upcoming'`).
  /// 3. Duplicate `(tournament_id, team_id)` check.
  /// 4. RPC-first (`register_squad_for_tournament`) registration, falling back to standard squad insert.
  /// 5. Targeted, rollback-safe recovery ONLY when a legacy DB trigger throws
  ///    `P0001: Registration closed! This tournament is <NULL>`.
  Future<Map<String, dynamic>> registerSquadForTournament({
    required Map<String, dynamic> tournament,
    required String actingUserId,
    required String teamId,
    int? nextSlotNumber,
  }) async {
    final String authUid =
        SupabaseService.client.auth.currentUser?.id.trim() ?? '';
    final String requestedUid = actingUserId.trim();
    if (authUid.isEmpty) {
      throw const PostgrestException(
        message: 'Please sign in to register your squad.',
        code: '42501',
      );
    }
    if (requestedUid.isNotEmpty &&
        authUid != requestedUid &&
        SupabaseService.toUuid(authUid).toLowerCase() !=
            SupabaseService.toUuid(requestedUid).toLowerCase()) {
      throw const PostgrestException(
        message: 'Authenticated user does not match registration request.',
        code: '42501',
      );
    }

    final String tournamentId = (tournament['id'] ?? '').toString().trim();
    if (tournamentId.isEmpty) {
      throw const PostgrestException(
        message: 'Invalid tournament ID. Please refresh and try again.',
        code: '22P02',
      );
    }

    // 1) Resolve authoritative team row & verify squad membership
    final String fallbackGame =
        (tournament['game'] ?? 'Free Fire').toString().trim();
    String candidateTeamId = teamId.trim();
    TeamModel? resolvedTeam = candidateTeamId.isNotEmpty
        ? await _resolveAuthoritativeTeamForEntry(
            candidateTeamId,
            fallbackGame: fallbackGame,
          )
        : null;

    if (resolvedTeam == null) {
      final TeamModel? freshTeam = await resolveUserTeamForTournament(
        userId: authUid,
        tournament: tournament,
        preferredTeamId: candidateTeamId.isNotEmpty ? candidateTeamId : null,
      );
      if (freshTeam != null && freshTeam.id.trim().isNotEmpty) {
        candidateTeamId = freshTeam.id.trim();
        resolvedTeam = await _resolveAuthoritativeTeamForEntry(
              candidateTeamId,
              fallbackGame: fallbackGame,
            ) ??
            freshTeam;
      }
    }

    if (resolvedTeam == null || resolvedTeam.id.trim().isEmpty) {
      throw const PostgrestException(
        message:
            'No active Squad/Team found. Create or join a team in the Teams tab first.',
        code: '42501',
      );
    }

    final String verifiedTeamId = resolvedTeam.id.trim();
    final String authUidLower = authUid.toLowerCase();
    final String authUidUuidLower =
        SupabaseService.toUuid(authUid).toLowerCase();
    final List<String> squadMemberIds = await resolveSquadMemberIds(verifiedTeamId);
    final Set<String> allowedMembers = <String>{
      resolvedTeam.leaderId.trim().toLowerCase(),
      SupabaseService.toUuid(resolvedTeam.leaderId.trim()).toLowerCase(),
      ...resolvedTeam.members.map((m) => m.trim().toLowerCase()),
      ...resolvedTeam.members
          .map((m) => SupabaseService.toUuid(m.trim()).toLowerCase()),
      ...resolvedTeam.cappedMembers.map((m) => m.trim().toLowerCase()),
      ...resolvedTeam.cappedMembers
          .map((m) => SupabaseService.toUuid(m.trim()).toLowerCase()),
      ...squadMemberIds.map((m) => m.trim().toLowerCase()),
      ...squadMemberIds
          .map((m) => SupabaseService.toUuid(m.trim()).toLowerCase()),
    }..removeWhere((e) => e.isEmpty);

    if (allowedMembers.isNotEmpty &&
        !allowedMembers.contains(authUidLower) &&
        !allowedMembers.contains(authUidUuidLower)) {
      throw const PostgrestException(
        message: 'Only members of this squad can register it for a tournament.',
        code: '42501',
      );
    }

    // 2) Verify live tournament row & heal NULL/blank status to 'upcoming'
    Map<String, dynamic>? liveTournament;
    try {
      final res = await SupabaseService.client
          .from('tournaments')
          .select('id, status')
          .eq('id', tournamentId)
          .maybeSingle();
      if (res != null) {
        liveTournament = Map<String, dynamic>.from(res);
      }
    } catch (e) {
      debugPrint('registerSquadForTournament live check warning: $e');
    }

    if (liveTournament != null) {
      final String liveStatus =
          (liveTournament['status'] ?? '').toString().trim().toLowerCase();
      if (liveStatus == 'completed' ||
          liveStatus == 'cancelled' ||
          liveStatus == 'canceled' ||
          liveStatus == 'closed') {
        throw PostgrestException(
          message: 'Registration closed! This tournament is $liveStatus.',
          code: 'P0001',
        );
      }
      if (liveStatus.isEmpty) {
        tournament['status'] = 'upcoming';
        try {
          await SupabaseService.client
              .from('tournaments')
              .update({'status': 'upcoming'})
              .eq('id', tournamentId);
        } catch (e) {
          debugPrint('registerSquadForTournament status heal warning: $e');
        }
      }
    }

    // 3) Deduplicate (tournament_id, team_id) before insert
    try {
      final existing = await SupabaseService.client
          .from('tournament_registrations')
          .select('id')
          .eq('tournament_id', tournamentId)
          .eq('team_id', verifiedTeamId)
          .limit(1)
          .maybeSingle();
      if (existing != null) {
        return <String, dynamic>{
          'ok': true,
          'already_registered': true,
          'team_id': verifiedTeamId,
          'tournament_id': tournamentId,
          'via': 'existing',
        };
      }
    } catch (_) {}

    // 4) Attempt 1: Server-side RPC (installed by supabase_fix_squad_registration.sql)
    try {
      final rpcParams = <String, dynamic>{
        'p_tournament_id': tournamentId,
        'p_team_id': verifiedTeamId,
        'p_leader_id': authUid,
        if (nextSlotNumber != null && nextSlotNumber > 0)
          'p_slot_number': nextSlotNumber,
      };
      final rpcResult = await SupabaseService.client.rpc(
        'register_squad_for_tournament',
        params: rpcParams,
      );
      if (rpcResult is Map) {
        return <String, dynamic>{
          ...Map<String, dynamic>.from(rpcResult),
          'ok': true,
          'team_id': verifiedTeamId,
          'tournament_id': tournamentId,
          'via': 'rpc',
        };
      }
      return <String, dynamic>{
        'ok': true,
        'team_id': verifiedTeamId,
        'tournament_id': tournamentId,
        'via': 'rpc',
      };
    } catch (rpcErr) {
      if (_isDuplicateRegistrationError(rpcErr)) {
        return <String, dynamic>{
          'ok': true,
          'already_registered': true,
          'team_id': verifiedTeamId,
          'tournament_id': tournamentId,
          'via': 'rpc_duplicate',
        };
      }
      if (!_isMissingRpcError(rpcErr) &&
          !_isNullTournamentStatusTriggerError(rpcErr)) {
        rethrow;
      }
    }

    // 5) Attempt 2: Standard Squad registration insert
    try {
      await _insertRegistrationRowWithColumnFallback(
        tournamentId: tournamentId,
        actingUserId: authUid,
        teamId: verifiedTeamId,
        slotNumber: nextSlotNumber,
      );
      return <String, dynamic>{
        'ok': true,
        'team_id': verifiedTeamId,
        'tournament_id': tournamentId,
        'via': 'direct_insert',
      };
    } catch (insertErr) {
      if (_isDuplicateRegistrationError(insertErr)) {
        return <String, dynamic>{
          'ok': true,
          'already_registered': true,
          'team_id': verifiedTeamId,
          'tournament_id': tournamentId,
          'via': 'duplicate',
        };
      }
      if (!_isNullTournamentStatusTriggerError(insertErr)) {
        rethrow;
      }

      // 6) Attempt 3: Targeted recovery ONLY for legacy P0001 "<NULL>" trigger bug
      // First heal NULL status and retry standard insert once.
      try {
        await SupabaseService.client
            .from('tournaments')
            .update({'status': 'upcoming'})
            .eq('id', tournamentId);
        await _insertRegistrationRowWithColumnFallback(
          tournamentId: tournamentId,
          actingUserId: authUid,
          teamId: verifiedTeamId,
          slotNumber: nextSlotNumber,
        );
        return <String, dynamic>{
          'ok': true,
          'team_id': verifiedTeamId,
          'tournament_id': tournamentId,
          'via': 'status_healed_insert',
        };
      } catch (retryErr) {
        if (_isDuplicateRegistrationError(retryErr)) {
          return <String, dynamic>{
            'ok': true,
            'already_registered': true,
            'team_id': verifiedTeamId,
            'tournament_id': tournamentId,
            'via': 'duplicate_after_heal',
          };
        }
        if (!_isNullTournamentStatusTriggerError(retryErr)) {
          rethrow;
        }
      }

      // If a legacy BEFORE INSERT trigger still rejects NEW.team_id IS NOT NULL
      // with "<NULL>", perform verified insert + UPDATE team_id with strict rollback.
      Map<String, dynamic>? insertedRow;
      try {
        insertedRow = await _insertRegistrationRowWithColumnFallback(
          tournamentId: tournamentId,
          actingUserId: authUid,
          teamId: null,
          slotNumber: nextSlotNumber,
          returningRow: true,
        );
      } catch (_) {
        throw const PostgrestException(
          message:
              'Squad registration is blocked by an outdated database trigger (status <NULL>). Please run supabase_fix_squad_registration.sql in Supabase SQL Editor.',
          code: 'P0001',
        );
      }

      final String insertedId = (insertedRow?['id'] ?? '').toString().trim();
      if (insertedId.isEmpty) {
        throw const PostgrestException(
          message:
              'Squad registration could not verify team link. Please run supabase_fix_squad_registration.sql in Supabase SQL Editor.',
          code: 'P0001',
        );
      }

      try {
        final updated = await SupabaseService.client
            .from('tournament_registrations')
            .update({'team_id': verifiedTeamId})
            .eq('id', insertedId)
            .select('id, team_id')
            .maybeSingle();
        final String persistedTeamId =
            (updated?['team_id'] ?? '').toString().trim();
        if (updated != null &&
            (persistedTeamId == verifiedTeamId ||
                SupabaseService.toUuid(persistedTeamId).toLowerCase() ==
                    SupabaseService.toUuid(verifiedTeamId).toLowerCase())) {
          return <String, dynamic>{
            'ok': true,
            'team_id': verifiedTeamId,
            'tournament_id': tournamentId,
            'via': 'verified_two_step_recovery',
          };
        }
      } catch (updateErr) {
        debugPrint('registerSquadForTournament team_id attach failed: $updateErr');
      }

      // Strict rollback so no orphaned team_id=NULL squad registration remains
      try {
        await SupabaseService.client
            .from('tournament_registrations')
            .delete()
            .eq('id', insertedId);
      } catch (rollbackErr) {
        debugPrint('registerSquadForTournament rollback failed: $rollbackErr');
      }

      throw const PostgrestException(
        message:
            'Squad registration is blocked by a legacy database trigger (tournament status <NULL>). Please run supabase_fix_squad_registration.sql in Supabase SQL Editor.',
        code: 'P0001',
      );
    }
  }

  /// Loads a fresh [TeamModel] with all unique active squad members merged from
  /// `teams` and `team_members`.
  Future<TeamModel?> _resolveAuthoritativeTeamForEntry(
    String teamId, {
    String fallbackGame = 'Free Fire',
  }) async {
    final String cleanTeamId = teamId.trim();
    if (cleanTeamId.isEmpty) return null;
    final String teamUuid = SupabaseService.toUuid(cleanTeamId);

    Map<String, dynamic>? row;
    try {
      row = await SupabaseService.client
          .from('teams')
          .select()
          .or('id.eq.$teamUuid,id.eq.$cleanTeamId')
          .limit(1)
          .maybeSingle();
    } catch (_) {}

    final TeamModel? base = row != null
        ? TeamModel.fromSupabase(Map<String, dynamic>.from(row))
        : (await getTeam(cleanTeamId) ?? getCachedTeam(cleanTeamId));

    final List<String> resolvedMembers = await resolveSquadMemberIds(cleanTeamId);
    if (base == null && resolvedMembers.isEmpty) return null;

    final String leaderId = (base?.leaderId.trim().isNotEmpty == true)
        ? base!.leaderId.trim()
        : (resolvedMembers.isNotEmpty ? resolvedMembers.first : '');
    final String resolvedGame = (base?.game.trim().isNotEmpty == true)
        ? base!.game.trim()
        : fallbackGame;

    return TeamModel(
      id: base?.id.trim().isNotEmpty == true ? base!.id.trim() : cleanTeamId,
      name: base?.name.trim().isNotEmpty == true ? base!.name.trim() : 'Squad',
      tag: base?.tag ?? '',
      logo: base?.logo ?? '',
      game: resolvedGame,
      leaderId: leaderId,
      createdAt: base?.createdAt ?? DateTime.now(),
      members: resolvedMembers.isNotEmpty
          ? resolvedMembers
          : (base?.members ?? const <String>[]),
      weeklyCoins: base?.weeklyCoins ?? 0,
      weeklyRank: base?.weeklyRank ?? 0,
      memberWeeklyCoins: base?.memberWeeklyCoins ?? const <String, int>{},
    );
  }

  /// Persists a Team Wallet entry-fee deduction (`isRefund == false`) or refund
  /// (`isRefund == true`) for a single squad member.
  /// - Uses `amount: 0` in `coin_transactions` so the player's Personal Wallet
  ///   reconciliation in `WalletRepository` is NEVER double-deducted.
  /// - Records signed `team_delta` metadata in `coin_transactions` AND signed
  ///   `amount` (`-fee` or `+fee`) in `team_coin_contributions` so all screens
  ///   (Team Profile Wallet, Coin Wallet, Leaderboard) immediately reflect the
  ///   updated Team Wallet balance.
  Future<bool> _recordTeamWalletLedgerMutation({
    required TeamModel team,
    required String memberUid,
    required int feeAmount,
    required String tournamentId,
    required String tournamentTitle,
    required bool isRefund,
    String? customReason,
  }) async {
    final String cleanUid = memberUid.trim();
    if (cleanUid.isEmpty || feeAmount <= 0) return false;

    final String weekKey = getWeekCycleKey();
    final String rawTeamId = team.id.trim();
    final String teamUuid = SupabaseService.toUuid(rawTeamId);
    final String userUuid = SupabaseService.toUuid(cleanUid);
    final String gameKey = normalizeGameKey(team.game);
    final int utcMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final String nowIso =
        DateTime.fromMillisecondsSinceEpoch(utcMs, isUtc: true)
            .toIso8601String();
    final int signedDelta = isRefund ? feeAmount : -feeAmount;

    final String txType = isRefund
        ? 'team_wallet_tournament_refund'
        : 'team_wallet_tournament_entry';
    final String refPrefix = isRefund ? 'team_tourn_refund' : 'team_tourn_fee';
    final String structuredRoomId =
        '$refPrefix|$weekKey|$teamUuid|$gameKey|$userUuid|$utcMs|$feeAmount|$tournamentId';
    final String structuredMeta =
        '[team_id:$teamUuid|raw_team_id:$rawTeamId|user_id:$userUuid|raw_user_id:$cleanUid|game_name:$gameKey|week_key:$weekKey|tourn_id:$tournamentId|team_delta:$signedDelta|contrib_utc_ms:$utcMs]';

    final String txTitle = isRefund
        ? '↩️ Team Wallet Entry Refund (+$feeAmount G-Coins)'
        : '🏆 Weekly Tournament Entry (-$feeAmount Team G-Coins)';
    final String txDesc = isRefund
        ? '${customReason ?? 'Automatic Team Wallet refund'} (+$feeAmount G-Coins) for "$tournamentTitle" $structuredMeta'
        : 'Deducted $feeAmount G-Coins from Team Wallet (${team.name}) for Weekly Reward Tournament "$tournamentTitle" $structuredMeta';

    bool txSaved = false;
    bool contribTableSaved = false;

    // 1. Insert verified ledger row into `public.coin_transactions` (`amount: 0` preserves Personal Wallet)
    // Try exact `supabase_schema.sql` columns first across UUID and raw ID candidates
    final List<String> candidateUserIds = <String>[
      userUuid,
      if (cleanUid != userUuid) cleanUid,
    ];
    for (final txUid in candidateUserIds) {
      if (txSaved) break;
      try {
        await SupabaseService.client.from('coin_transactions').insert({
          'user_id': txUid,
          'type': txType,
          'amount': 0,
          'description': txDesc,
          'reference_id': structuredRoomId,
          'created_at': nowIso,
        });
        txSaved = true;
        break;
      } catch (_) {
        try {
          await SupabaseService.client.from('coin_transactions').insert({
            'user_id': txUid,
            'type': txType,
            'amount': 0,
            'description': txDesc,
            'created_at': nowIso,
          });
          txSaved = true;
          break;
        } catch (eMin) {
          debugPrint(
            '[TeamService] _recordTeamWalletLedgerMutation coin_transactions error ($txUid): $eMin',
          );
        }
      }
    }

    // 2. Also record signed delta in `public.team_coin_contributions` if provisioned
    try {
      await SupabaseService.client.from('team_coin_contributions').insert({
        'team_id': teamUuid,
        'user_id': userUuid,
        'member_id': userUuid,
        'game_name': gameKey,
        'week_key': weekKey,
        'amount': signedDelta,
        'created_at': nowIso,
      });
      contribTableSaved = true;
    } catch (_) {}

    return txSaved || contribTableSaved;
  }

  /// Validates and deducts G-Coin entry fees for a tournament join.
  /// - Regular / Daily Tournament: Free (0 G-Coins), returns ok=true immediately.
  /// - Weekly Reward Tournament: Requires a full 4-player squad and verifies that the
  ///   **Team Wallet total** has at least 8,000 G-Coins (regardless of whether those coins
  ///   came from 1, 2, 3, or all 4 squad members), then auto-deducts 8,000 G-Coins from
  ///   the Team Wallet cleanly.
  Future<Map<String, dynamic>> validateAndDeductTournamentEntryFees({
    required Map<String, dynamic> tournament,
    required String teamId,
    required String actingUserId,
  }) async {
    if (!isWeeklyRewardTournament(tournament)) {
      return {
        'ok': true,
        'isWeeklyReward': false,
        'feePerPlayer': 0,
        'totalDeducted': 0,
        'deductedUserIds': <String>[],
        'deductedMemberIds': <String>[],
        'deductedAmounts': <String, int>{},
      };
    }

    final String rawFormat = (tournament['match_format'] ??
            tournament['game_mode'] ??
            tournament['format'] ??
            'Squad 4v4')
        .toString()
        .trim();
    final String formatLower = rawFormat.toLowerCase();
    final bool isDuel1v1 = isDuel1v1Format(formatLower);
    final bool isSoloFormat = formatLower.contains('solo') || isDuel1v1;
    final bool isDuoFormat = formatLower.contains('duo');
    final bool isSingleMatchFormat = formatLower.contains('single');
    final int requiredSquadSize = isSoloFormat || isSingleMatchFormat
        ? 1
        : (isDuoFormat ? 2 : maxTeamMembers);
    final int feePerPlayer = parseTournamentEntryFeePerPlayer(tournament);
    final int parsedTotalFee = parseTournamentEntryFeeTotal(tournament);
    final int totalRequiredFee = isDuel1v1
        ? (feePerPlayer > 0 ? feePerPlayer : parsedTotalFee)
        : (parsedTotalFee > 0
            ? parsedTotalFee
            : (feePerPlayer * requiredSquadSize));
    final String tournId = (tournament['id'] ?? '').toString().trim();
    final String tournTitle =
        (tournament['title'] ?? 'Weekly Reward Tournament').toString().trim();
    final String tournGameRaw =
        (tournament['game'] ?? tournament['game_name'] ?? 'Free Fire')
            .toString()
            .trim();

    // 1vs1 Duel ALWAYS uses Personal Wallet (never touches a 4-player team wallet);
    // Solo uses Personal Wallet when no team is selected.
    if (isDuel1v1 || (isSoloFormat && teamId.trim().isEmpty)) {
      final int soloFee = feePerPlayer > 0 ? feePerPlayer : totalRequiredFee;
      final String modeLabel = isDuel1v1 ? '1vs1 Duel' : 'Solo';
      final int personalBalance =
          await CoinWalletService.recalculateCoins(actingUserId);
      if (personalBalance < soloFee) {
        final int shortBy = soloFee - personalBalance;
        final String msg =
            'Insufficient Personal Wallet G-Coins for $modeLabel Weekly Reward entry.\n\n'
            'Required Entry Fee: $soloFee G-Coins\n'
            'Your Wallet: $personalBalance G-Coins\n'
            'Short by: $shortBy G-Coins';
        return {
          'ok': false,
          'message': msg,
          'error': msg,
        };
      }
      try {
        await CoinWalletService.updateCoins(
          userId: actingUserId,
          amount: -soloFee,
          type: 'tournament_entry',
          title: 'Weekly Tournament Entry: $tournTitle',
          description:
              '$modeLabel Weekly Reward Tournament entry fee (-$soloFee G-Coins): $tournTitle',
          roomId: tournId,
          gameName: tournGameRaw,
        );
      } catch (e) {
        final String msg =
            'Failed to deduct $modeLabel entry fee ($e). Please try again.';
        return {
          'ok': false,
          'message': msg,
          'error': msg,
        };
      }
      return {
        'ok': true,
        'isWeeklyReward': true,
        'feePerPlayer': soloFee,
        'totalDeducted': soloFee,
        'deductedUserIds': <String>[actingUserId],
        'deductedMemberIds': <String>[actingUserId],
        'deductedAmounts': <String, int>{actingUserId: soloFee},
      };
    }

    final TeamModel? resolvedTeam = await _resolveAuthoritativeTeamForEntry(
      teamId,
      fallbackGame: tournGameRaw.isNotEmpty ? tournGameRaw : 'Free Fire',
    );
    if (resolvedTeam == null) {
      final String msg =
          'Could not load your Team details. Please open the Teams tab and verify your team first.';
      return {
        'ok': false,
        'message': msg,
        'error': msg,
      };
    }

    // Verify tournament game matches the selected squad's game when both specify a game
    final String tournGameKey = normalizeGameKey(tournGameRaw);
    final String teamGameKey = normalizeGameKey(resolvedTeam.game);
    if (tournGameRaw.isNotEmpty &&
        resolvedTeam.game.trim().isNotEmpty &&
        tournGameKey != teamGameKey) {
      final String msg =
          'This Weekly Reward Tournament is for ${displayGameLabel(tournGameRaw)}, but your selected team "${resolvedTeam.name}" is registered for ${displayGameLabel(resolvedTeam.game)}. Please create or select your ${displayGameLabel(tournGameRaw)} team.';
      return {
        'ok': false,
        'message': msg,
        'error': msg,
      };
    }

    final List<String> allMembers = resolvedTeam.cappedMembers.isNotEmpty
        ? resolvedTeam.cappedMembers
        : await resolveSquadMemberIds(resolvedTeam.id);
    if (allMembers.length < requiredSquadSize) {
      final String formatLabel =
          rawFormat.isNotEmpty ? rawFormat : 'Squad 4v4';
      final String msg =
          'Weekly Reward ($formatLabel) requires at least $requiredSquadSize player(s) ($totalRequiredFee G-Coins total in Team Wallet). Your team "${resolvedTeam.name}" currently has ${allMembers.length}/$requiredSquadSize players.';
      return {
        'ok': false,
        'message': msg,
        'error': msg,
      };
    }

    final List<String> squadMembers =
        allMembers.take(maxTeamMembers).toList();

    // 1. Fetch authoritative live Team Wallet balances (exact same source as Team Profile Wallet)
    final Map<String, Map<String, int>> teamContribMap =
        await _getTeamsWeeklyContributionsByMember([resolvedTeam]);
    final String teamUuidLower =
        SupabaseService.toUuid(resolvedTeam.id.trim()).toLowerCase();
    final String teamRawLower = resolvedTeam.id.trim().toLowerCase();
    final Map<String, int> memberTeamWalletMap =
        teamContribMap[teamUuidLower] ??
            teamContribMap[teamRawLower] ??
            const <String, int>{};

    final Map<String, int> verifiedMemberBalances = <String, int>{};
    int totalTeamWalletCoins = 0;

    for (final memberUid in squadMembers) {
      final String mClean = memberUid.trim();
      final String mLower = mClean.toLowerCase();
      final String mUuidLower = SupabaseService.toUuid(mClean).toLowerCase();

      final int teamWalletBal = memberTeamWalletMap[mClean] ??
          memberTeamWalletMap[mLower] ??
          memberTeamWalletMap[mUuidLower] ??
          0;
      verifiedMemberBalances[mClean] = teamWalletBal;
      totalTeamWalletCoins += teamWalletBal;
    }

    // Include any valid team-scoped pool contributions from former/unlinked contributors
    final int extraTeamPool =
        (memberTeamWalletMap['__team_pool_extra__'] ?? 0).clamp(0, 999999999);
    totalTeamWalletCoins += extraTeamPool;

    // TEAM-POOL RULE: Check ONLY whether the Team Wallet total >= totalRequiredFee (8,000 G-Coins),
    // regardless of whether those coins came from 1, 2, 3, or all 4 members.
    if (totalTeamWalletCoins < totalRequiredFee) {
      final int shortBy = totalRequiredFee - totalTeamWalletCoins;
      final String msg =
          'Insufficient Team Wallet G-Coins for "${resolvedTeam.name}".\n\n'
          'Required Entry Fee: $totalRequiredFee G-Coins (Team Wallet total)\n'
          'Current Team Wallet: $totalTeamWalletCoins G-Coins\n'
          'Short by: $shortBy G-Coins\n\n'
          'Any squad member(s) can transfer G-Coins from their Personal Wallet into the Team Wallet until the team total reaches $totalRequiredFee G-Coins.';
      return {
        'ok': false,
        'message': msg,
        'error': msg,
      };
    }

    // 2. Plan exact Team Wallet deduction summing to `totalRequiredFee` (8,000 G-Coins)
    //    via water-filling across contributing members so no member's balance goes negative.
    final Map<String, int> deductionPlan = <String, int>{};
    int remainingToDeduct = totalRequiredFee;
    final Map<String, int> workingBalances =
        Map<String, int>.from(verifiedMemberBalances);

    while (remainingToDeduct > 0) {
      final List<MapEntry<String, int>> active = workingBalances.entries
          .where((e) => e.value > 0)
          .toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      if (active.isEmpty) break;

      final int share = remainingToDeduct ~/ active.length;
      if (share <= 0) {
        active.sort((a, b) => b.value.compareTo(a.value));
        for (final entry in active) {
          if (remainingToDeduct <= 0) break;
          final int take = remainingToDeduct.clamp(0, entry.value);
          if (take > 0) {
            deductionPlan[entry.key] = (deductionPlan[entry.key] ?? 0) + take;
            workingBalances[entry.key] = entry.value - take;
            remainingToDeduct -= take;
          }
        }
        break;
      }

      final int smallestBal = active.first.value;
      final int takeEach = smallestBal < share ? smallestBal : share;
      for (final entry in active) {
        deductionPlan[entry.key] = (deductionPlan[entry.key] ?? 0) + takeEach;
        workingBalances[entry.key] = entry.value - takeEach;
        remainingToDeduct -= takeEach;
      }
    }

    // If any remainder came from unlinked/former-member extra team pool, record it on leader/acting user
    if (remainingToDeduct > 0) {
      final String fallbackUid = resolvedTeam.leaderId.trim().isNotEmpty
          ? resolvedTeam.leaderId.trim()
          : (actingUserId.trim().isNotEmpty
              ? actingUserId.trim()
              : squadMembers.first.trim());
      if (fallbackUid.isNotEmpty) {
        deductionPlan[fallbackUid] =
            (deductionPlan[fallbackUid] ?? 0) + remainingToDeduct;
        remainingToDeduct = 0;
      }
    }

    // 3. Persist each Team Wallet deduction cleanly with full rollback on any failure
    final Map<String, int> deductedSoFar = <String, int>{};
    try {
      for (final entry in deductionPlan.entries) {
        if (entry.value <= 0) continue;
        final bool recorded = await _recordTeamWalletLedgerMutation(
          team: resolvedTeam,
          memberUid: entry.key,
          feeAmount: entry.value,
          tournamentId: tournId,
          tournamentTitle: tournTitle,
          isRefund: false,
        );
        if (!recorded) {
          throw Exception(
            'Could not persist Team Wallet deduction (${entry.value} G-Coins) for member ${entry.key}.',
          );
        }
        deductedSoFar[entry.key] = entry.value;
      }

      // 4. Update local SharedPreferences & in-memory Team Wallet caches immediately
      final String weekKey = getWeekCycleKey();
      final String teamGameKeyNorm = normalizeGameKey(resolvedTeam.game);
      try {
        final prefs = await SharedPreferences.getInstance();
        for (final entry in deductedSoFar.entries) {
          final String mUuidLower =
              SupabaseService.toUuid(entry.key.trim()).toLowerCase();
          final int prevBal = verifiedMemberBalances[entry.key.trim()] ?? 0;
          final int newBal = (prevBal - entry.value).clamp(0, 999999999);
          final String exactLocalKey =
              'weekly_exact_contrib_v3_${weekKey}_${teamUuidLower}_${teamGameKeyNorm}_$mUuidLower';
          await prefs.setInt(exactLocalKey, newBal);
        }
      } catch (_) {}

      _teamWeeklyStatsCache.remove(resolvedTeam.id);
      _teamWeeklyStatsCache.remove(resolvedTeam.id.toLowerCase());
      _teamWeeklyStatsCache.remove(teamUuidLower);
      _gameLeaderboardCache.clear();

      // Refresh team weekly stats cleanly so Team Profile Wallet & Coin Wallet show deducted totals immediately
      try {
        await getTeamWeeklyCoinStats(resolvedTeam);
      } catch (_) {}
      notifyTeamWalletChanged();
      Future<void>(() async {
        try {
          await getUserTeams(actingUserId);
        } catch (_) {}
      });

      final int remainingTeamWallet =
          (totalTeamWalletCoins - totalRequiredFee).clamp(0, 999999999);
      final String okMsg =
          'Deducted $totalRequiredFee G-Coins from ${resolvedTeam.name}\'s Team Wallet (Remaining: $remainingTeamWallet G-Coins).';
      return {
        'ok': true,
        'isWeeklyReward': true,
        'feePerPlayer': feePerPlayer,
        'totalDeducted': totalRequiredFee,
        'remainingTeamWallet': remainingTeamWallet,
        'deductedUserIds': deductedSoFar.keys.toList(),
        'deductedMemberIds': deductedSoFar.keys.toList(),
        'deductedAmounts': deductedSoFar,
        'message': okMsg,
      };
    } catch (e) {
      debugPrint('[TeamService] Team Wallet tournament deduction error: $e');
      // Roll back every already-deducted amount cleanly on failure
      for (final entry in deductedSoFar.entries) {
        try {
          await _recordTeamWalletLedgerMutation(
            team: resolvedTeam,
            memberUid: entry.key,
            feeAmount: entry.value,
            tournamentId: tournId,
            tournamentTitle: tournTitle,
            isRefund: true,
            customReason:
                'Automatic rollback after Team Wallet entry deduction error',
          );
        } catch (_) {}
      }
      _teamWeeklyStatsCache.remove(resolvedTeam.id);
      _teamWeeklyStatsCache.remove(teamUuidLower);
      _gameLeaderboardCache.clear();
      notifyTeamWalletChanged();
      final String errMsg =
          'Could not complete the $totalRequiredFee G-Coins Team Wallet deduction ($e). Any partial deductions were automatically rolled back. Please try again.';
      return {
        'ok': false,
        'message': errMsg,
        'error': errMsg,
      };
    }
  }

  /// Refunds Weekly Reward Tournament entry fees back to the Team Wallet.
  /// Uses exact per-member [deductedAmounts] when provided (supporting team-pool deductions),
  /// falling back to [feePerPlayer] per member in [memberIds] for legacy callers.
  Future<void> refundTournamentEntryFees({
    required Map<String, dynamic> tournament,
    required List<String> memberIds,
    Map<String, int>? deductedAmounts,
    String? teamId,
    String reason = 'Tournament cancelled or registration failed',
  }) async {
    final bool hasExactAmounts =
        deductedAmounts != null && deductedAmounts.isNotEmpty;
    if (!isWeeklyRewardTournament(tournament) ||
        (!hasExactAmounts && memberIds.isEmpty)) {
      return;
    }
    final int feePerPlayer = parseTournamentEntryFeePerPlayer(tournament);
    if (!hasExactAmounts && feePerPlayer <= 0) return;

    final String tournId = (tournament['id'] ?? '').toString().trim();
    final String tournTitle =
        (tournament['title'] ?? 'Weekly Reward Tournament').toString().trim();
    final String tournGameRaw =
        (tournament['game'] ?? tournament['game_name'] ?? 'Free Fire')
            .toString()
            .trim();

    TeamModel? resolvedTeam;
    if (teamId != null && teamId.trim().isNotEmpty) {
      resolvedTeam = await _resolveAuthoritativeTeamForEntry(
        teamId,
        fallbackGame: tournGameRaw.isNotEmpty ? tournGameRaw : 'Free Fire',
      );
    }

    final Map<String, int> refundPlan = <String, int>{};
    if (hasExactAmounts) {
      deductedAmounts.forEach((uid, amt) {
        final cleanUid = uid.trim();
        if (cleanUid.isNotEmpty && amt > 0) {
          refundPlan[cleanUid] = (refundPlan[cleanUid] ?? 0) + amt;
        }
      });
    } else {
      for (final uid in memberIds) {
        final cleanUid = uid.trim();
        if (cleanUid.isNotEmpty) {
          refundPlan[cleanUid] = feePerPlayer;
        }
      }
    }

    for (final entry in refundPlan.entries) {
      final cleanUid = entry.key;
      final refundAmt = entry.value;
      if (cleanUid.isEmpty || refundAmt <= 0) continue;
      try {
        if (resolvedTeam != null) {
          await _recordTeamWalletLedgerMutation(
            team: resolvedTeam,
            memberUid: cleanUid,
            feeAmount: refundAmt,
            tournamentId: tournId,
            tournamentTitle: tournTitle,
            isRefund: true,
            customReason: reason,
          );
        } else {
          await CoinWalletService.updateCoins(
            userId: cleanUid,
            amount: refundAmt,
            type: 'tournament_refund',
            title: 'Weekly Entry Refund: $tournTitle',
            description: '$reason — refunded $refundAmt G-Coins: $tournTitle',
            roomId: tournId,
            teamId: teamId,
          );
        }
      } catch (e) {
        debugPrint('[TeamService] refundTournamentEntryFees error for $cleanUid: $e');
      }
    }

    if (resolvedTeam != null) {
      final String teamUuidLower =
          SupabaseService.toUuid(resolvedTeam.id.trim()).toLowerCase();
      _teamWeeklyStatsCache.remove(resolvedTeam.id);
      _teamWeeklyStatsCache.remove(resolvedTeam.id.toLowerCase());
      _teamWeeklyStatsCache.remove(teamUuidLower);
      _gameLeaderboardCache.clear();
      try {
        await getTeamWeeklyCoinStats(resolvedTeam);
      } catch (_) {}
      notifyTeamWalletChanged();
    }
  }

  final Map<String, List<TeamModel>> _userTeamsCache = {};
  final Map<String, TeamModel> _teamsByIdCache = {};
  final Map<String, Map<String, dynamic>> _teamWeeklyStatsCache = {};
  final Map<String, List<Map<String, dynamic>>> _gameLeaderboardCache = {};

  static final RegExp _uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static bool isValidUuid(String value) => _uuidRegex.hasMatch(value.trim());

  void _storeTeamCache(TeamModel team) {
    final clean = team.id.trim();
    if (clean.isEmpty) return;
    final uuid = SupabaseService.toUuid(clean);
    _teamsByIdCache[clean] = team;
    _teamsByIdCache[clean.toLowerCase()] = team;
    _teamsByIdCache[uuid] = team;
    _teamsByIdCache[uuid.toLowerCase()] = team;
  }

  /// Returns cached TeamModel by [teamId], or null if not yet cached in memory.
  TeamModel? getCachedTeam(String teamId) {
    final clean = teamId.trim();
    if (clean.isEmpty) return null;
    final uuid = SupabaseService.toUuid(clean);
    return _teamsByIdCache[clean] ??
        _teamsByIdCache[clean.toLowerCase()] ??
        _teamsByIdCache[uuid] ??
        _teamsByIdCache[uuid.toLowerCase()];
  }

  /// Returns cached active teams for [userId], or null if not yet fetched in this session.
  List<TeamModel>? getCachedUserTeams(String userId) {
    final clean = userId.trim();
    if (clean.isEmpty) return null;
    return _userTeamsCache[clean] ??
        _userTeamsCache[clean.toLowerCase()] ??
        _userTeamsCache[SupabaseService.toUuid(clean)] ??
        _userTeamsCache[SupabaseService.toUuid(clean).toLowerCase()];
  }

  /// Returns cached weekly coin stats for [teamId], or null if not yet fetched.
  Map<String, dynamic>? getCachedTeamWeeklyStats(String teamId) {
    final clean = teamId.trim();
    if (clean.isEmpty) return null;
    final uuidLower = SupabaseService.toUuid(clean).toLowerCase();
    return _teamWeeklyStatsCache[clean] ??
        _teamWeeklyStatsCache[clean.toLowerCase()] ??
        _teamWeeklyStatsCache[uuidLower];
  }

  void _storeTeamWeeklyStatsCache(String teamId, Map<String, dynamic> stats) {
    final clean = teamId.trim();
    if (clean.isEmpty) return;
    final uuid = SupabaseService.toUuid(clean);
    _teamWeeklyStatsCache[clean] = stats;
    _teamWeeklyStatsCache[clean.toLowerCase()] = stats;
    _teamWeeklyStatsCache[uuid] = stats;
    _teamWeeklyStatsCache[uuid.toLowerCase()] = stats;
  }

  /// Returns cached per-game weekly leaderboard for [game], or null if not yet fetched.
  List<Map<String, dynamic>>? getCachedGameWeeklyLeaderboard(String game) {
    final clean = game.trim();
    return _gameLeaderboardCache[clean] ?? _gameLeaderboardCache[clean.toLowerCase()];
  }

  /// Last user-facing error from [acceptJoinRequest] or [rejectJoinRequest].
  String? lastJoinRequestError;

  /// Clears cached data for a single team (and user team lists) after membership/request mutations.
  void invalidateTeamCache(String teamId, {String? userId}) {
    final clean = teamId.trim();
    if (clean.isNotEmpty) {
      final uuid = SupabaseService.toUuid(clean);
      _teamsByIdCache.remove(clean);
      _teamsByIdCache.remove(clean.toLowerCase());
      _teamsByIdCache.remove(uuid);
      _teamsByIdCache.remove(uuid.toLowerCase());
      _teamWeeklyStatsCache.remove(clean);
      _teamWeeklyStatsCache.remove(clean.toLowerCase());
      _teamWeeklyStatsCache.remove(uuid);
      _teamWeeklyStatsCache.remove(uuid.toLowerCase());
    }
    if (userId != null && userId.trim().isNotEmpty) {
      final cleanUser = userId.trim();
      final userUuid = SupabaseService.toUuid(cleanUser);
      _userTeamsCache.remove(cleanUser);
      _userTeamsCache.remove(cleanUser.toLowerCase());
      _userTeamsCache.remove(userUuid);
      _userTeamsCache.remove(userUuid.toLowerCase());
    } else {
      _userTeamsCache.clear();
    }
  }

  /// Clears all weekly team stats, leaderboard, and user team caches so fresh post-reset totals load immediately.
  void invalidateWeeklyCaches() {
    _teamWeeklyStatsCache.clear();
    _gameLeaderboardCache.clear();
    _userTeamsCache.clear();
  }

  /// Parses an ISO timestamp string into UTC epoch milliseconds (0 if invalid/empty).
  static int parseUtcMs(dynamic raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty) return 0;
    final dt = DateTime.tryParse(s);
    if (dt == null) return 0;
    return dt.toUtc().millisecondsSinceEpoch;
  }

  /// Extracts the UTC `delivered_at` timestamp from a reward claim map
  /// (falling back to `updated_at` or `created_at` only if `delivered_at` is absent).
  static DateTime? parseDeliveredAtUtc(Map<String, dynamic>? claim) {
    if (claim == null) return null;
    for (final key in const ['delivered_at', 'updated_at', 'created_at']) {
      final raw = (claim[key] ?? '').toString().trim();
      if (raw.isEmpty) continue;
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) {
        return parsed.toUtc();
      }
    }
    return null;
  }

  /// Returns true when [claim] is a tournament win-proof upload backup row (`tourn_proof_...` / `WIN_PROOF`)
  /// rather than a player's personal reward claim.
  static bool isWinProofSubmissionRow(Map<String, dynamic>? claim) {
    if (claim == null) return false;
    final String wk = (claim['week_key'] ?? '').toString().trim().toLowerCase();
    final String pUid =
        (claim['player_uid'] ?? '').toString().trim().toUpperCase();
    final String pIgn =
        (claim['player_ign'] ?? '').toString().trim().toLowerCase();
    final String note =
        (claim['admin_note'] ?? '').toString().trim().toUpperCase();
    final String code =
        (claim['claim_code'] ?? '').toString().trim().toUpperCase();
    return wk.startsWith('tourn_proof_') ||
        pUid == 'WIN_PROOF' ||
        pUid.startsWith('WIN_PROOF') ||
        note.startsWith('WIN_PROOF|') ||
        code.startsWith('#PRF-') ||
        pIgn.startsWith('http://') ||
        pIgn.startsWith('https://');
  }

  /// Returns true when [claim] represents a direct tournament cash payout request
  /// stored via the fallback table (`payout_...` / `#PAY-...` / `PAYOUT_REQ|`).
  static bool isDirectPayoutRequestRow(Map<String, dynamic>? claim) {
    if (claim == null) return false;
    final String wk = (claim['week_key'] ?? '').toString().trim().toLowerCase();
    final String code =
        (claim['claim_code'] ?? '').toString().trim().toUpperCase();
    final String note =
        (claim['admin_note'] ?? '').toString().trim().toUpperCase();
    return wk.startsWith('payout_') ||
        code.startsWith('#PAY-') ||
        note.startsWith('PAYOUT_REQ|');
  }

  /// Returns true when [claim] represents a tournament victory reward claim (not a weekly
  /// leaderboard reward). Keeps tournament reward eligibility strictly separate from weekly rewards.
  static bool isTournamentRewardClaimRow(Map<String, dynamic>? claim) {
    if (claim == null) return false;
    if (isWinProofSubmissionRow(claim) || isDirectPayoutRequestRow(claim)) return false;
    final String wk = (claim['week_key'] ?? '').toString().trim().toLowerCase();
    final String code =
        (claim['claim_code'] ?? '').toString().trim().toUpperCase();
    final String id = (claim['id'] ?? '').toString().trim().toLowerCase();
    final String label =
        (claim['reward_label'] ?? '').toString().trim().toLowerCase();
    final String claimType =
        (claim['claim_type'] ?? claim['type'] ?? '').toString().trim().toLowerCase();
    return wk.startsWith('tourn_') ||
        wk.contains('tourn') ||
        code.startsWith('#TRW-') ||
        id.startsWith('tourn_win_') ||
        claimType == 'tournament' ||
        label.contains('tournament') ||
        label.contains('championship');
  }

  /// Returns true when [claim] represents a requirement-based Milestone & Mission
  /// Reward claim (independent of tournament fee payouts and Weekly #1 team rewards).
  static bool isMilestoneRewardClaimRow(Map<String, dynamic>? claim) {
    if (claim == null) return false;
    if (isWinProofSubmissionRow(claim) || isDirectPayoutRequestRow(claim)) return false;
    final String wk = (claim['week_key'] ?? '').toString().trim().toLowerCase();
    final String code =
        (claim['claim_code'] ?? '').toString().trim().toUpperCase();
    final String note =
        (claim['admin_note'] ?? '').toString().trim().toUpperCase();
    final String label =
        (claim['reward_label'] ?? '').toString().trim().toLowerCase();
    return wk.startsWith('mission_') ||
        code.startsWith('#MSN-') ||
        note.startsWith('MILESTONE|') ||
        label.contains('milestone') ||
        label.contains('mission');
  }

  /// Returns true ONLY when [weekKey] is a valid weekly cycle key (`YYYY-MM-DD`, optionally
  /// with `_r<N>` suffix) whose 7-day weekly period has ACTUALLY COMPLETED (Sunday 23:59:59 UTC
  /// has strictly passed). Active/in-progress weeks and tournament keys ALWAYS return false.
  static bool isConcludedWeeklyCycleKey(
    String? weekKey, {
    DateTime? nowUtc,
  }) {
    final String raw = (weekKey ?? '').trim();
    if (raw.isEmpty) return false;
    final String lower = raw.toLowerCase();
    if (lower.startsWith('tourn_') || lower.contains('tourn')) return false;

    final String base = raw.contains('_r') ? raw.split('_r').first.trim() : raw;
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(base);
    if (match == null) return false;

    final int? year = int.tryParse(match.group(1)!);
    final int? month = int.tryParse(match.group(2)!);
    final int? day = int.tryParse(match.group(3)!);
    if (year == null || month == null || day == null) return false;

    final DateTime cycleStart = getWeekStartUtc(DateTime.utc(year, month, day));
    final DateTime cycleEnd = getWeekEndUtc(cycleStart);
    final DateTime refUtc = (nowUtc ?? DateTime.now()).toUtc();
    return refUtc.isAfter(cycleEnd);
  }

  /// Returns true when [claim] represents an earned Rank #1 team reward that has NOT yet
  /// been redeemed by the user (`status == 'unclaimed'` and `redeemed_at` is null/empty).
  static bool isUnclaimedRewardClaim(Map<String, dynamic>? claim) {
    if (claim == null || isWinProofSubmissionRow(claim)) return false;
    final String status =
        (claim['status'] ?? '').toString().trim().toLowerCase();
    return status == 'unclaimed';
  }

  /// Returns true when [claim] has already been redeemed/claimed by the user
  /// (`status` is `'pending'`, `'claimed'`, `'redeemed'`, `'processing'`, or `'delivered'`)
  /// and was NOT deleted by Admin.
  static bool isRedeemedOrSubmittedClaim(Map<String, dynamic>? claim) {
    if (claim == null || isWinProofSubmissionRow(claim)) return false;
    if (SupabaseService.isRewardClaimDeletedInSession(claim)) return false;
    final String status =
        (claim['status'] ?? '').toString().trim().toLowerCase();
    final String pUid =
        (claim['player_uid'] ?? '').toString().trim().toUpperCase();
    final String note =
        (claim['admin_note'] ?? '').toString().trim().toUpperCase();
    if (pUid.isEmpty ||
        pUid == 'UNCLAIMED' ||
        pUid == 'DELETED' ||
        pUid == 'DELETED_BY_ADMIN' ||
        status == 'deleted' ||
        note.contains('DELETED_BY_ADMIN')) {
      return false;
    }
    return status == 'pending' ||
        status == 'claimed' ||
        status == 'redeemed' ||
        status == 'processing' ||
        status == 'delivered';
  }

  /// Consistent reward label for a given [gameName] and [shareAmountPkr].
  static String getConsistentRewardLabelForShare(String gameName, int shareAmountPkr) {
    final bool isPubg = matchesGameName(gameName, 'PUBG Mobile');
    final bool isFreeFire = matchesGameName(gameName, 'Free Fire');
    if (isPubg) {
      if (shareAmountPkr >= 1500) return '660 UC (1,500 PKR Share)';
      if (shareAmountPkr >= 750) return '325 UC (750 PKR Share)';
      if (shareAmountPkr >= 500) return '180 UC (500 PKR Share)';
      return '165 UC (375 PKR Share)';
    } else if (isFreeFire) {
      if (shareAmountPkr >= 1500) return '520 Diamonds (1,500 PKR Share)';
      if (shareAmountPkr >= 750) return '310 Diamonds (750 PKR Share)';
      if (shareAmountPkr >= 500) return '200 Diamonds (500 PKR Share)';
      return '130 Diamonds (375 PKR Share)';
    } else {
      final String cleanGame = displayGameLabel(gameName).trim();
      final int effectiveShare = shareAmountPkr > 0 ? shareAmountPkr : 375;
      return cleanGame.isNotEmpty
          ? '$effectiveShare PKR Share ($cleanGame Reward)'
          : '$effectiveShare PKR Reward Share';
    }
  }

  /// Returns true when [claim] has status `Delivered` and at least 24 hours have passed
  /// since `delivered_at` (`DateTime.now().toUtc().difference(deliveredAt) >= Duration(hours: 24)`).
  static bool isDeliveredClaimExpired24h(
    Map<String, dynamic>? claim, {
    DateTime? nowUtc,
  }) {
    if (claim == null) return false;
    final String status =
        (claim['status'] ?? '').toString().trim().toLowerCase();
    if (status != 'delivered') return false;
    final DateTime? deliveredAt = parseDeliveredAtUtc(claim);
    if (deliveredAt == null) return false;
    final DateTime referenceUtc = (nowUtc ?? DateTime.now()).toUtc();
    return referenceUtc.difference(deliveredAt) >= const Duration(hours: 24);
  }

  /// Evaluates whether [team] has completed a delivered weekly reward cycle in [weekKey]
  /// based on [allClaims] from `public.reward_claims`.
  /// When a team's submitted weekly reward claim(s) are marked 'delivered' (and no older
  /// 'pending' or 'unclaimed' claims from that batch remain waiting), all coin contributions
  /// from before `cutoffUtcMs` are reset to 0 so the next round/week starts cleanly from 0.
  static Map<String, dynamic> evaluateTeamRewardCycleReset({
    required TeamModel team,
    required List<Map<String, dynamic>> allClaims,
    String? weekKey,
  }) {
    final String targetWeekKey = (weekKey ?? getWeekCycleKey()).trim();
    final String rawTid = team.id.trim().toLowerCase();
    final String tidUuid =
        rawTid.isNotEmpty ? SupabaseService.toUuid(team.id.trim()).toLowerCase() : '';
    final String teamGameKey = normalizeGameKey(team.game);
    final String teamFullNameLower = '${team.name.trim()} [${team.tag.trim()}]'.toLowerCase();
    final String teamNameLower = team.name.trim().toLowerCase();

    final Set<String> memberIdsLower = {};
    final Set<String> distinctRosterUuids = {};
    if (team.leaderId.trim().isNotEmpty) {
      final lid = team.leaderId.trim();
      final lidUuid = SupabaseService.toUuid(lid).toLowerCase();
      memberIdsLower.add(lid.toLowerCase());
      memberIdsLower.add(lidUuid);
      distinctRosterUuids.add(lidUuid);
    }
    for (final m in team.cappedMembers) {
      final mid = m.trim();
      if (mid.isNotEmpty) {
        final midUuid = SupabaseService.toUuid(mid).toLowerCase();
        memberIdsLower.add(mid.toLowerCase());
        memberIdsLower.add(midUuid);
        if (distinctRosterUuids.length < maxTeamMembers) {
          distinctRosterUuids.add(midUuid);
        }
      }
    }
    final int expectedMemberCount = distinctRosterUuids.length.clamp(1, maxTeamMembers);

    final List<Map<String, dynamic>> teamClaims = [];
    for (final c in allClaims) {
      if (isWinProofSubmissionRow(c) || isTournamentRewardClaimRow(c)) continue;
      final String status = (c['status'] ?? 'pending').toString().trim().toLowerCase();
      if (status == 'rejected') continue;

      final String cGameRaw = (c['game_name'] ?? '').toString().trim();
      if (cGameRaw.isNotEmpty && normalizeGameKey(cGameRaw) != teamGameKey) {
        continue;
      }

      final String cWeek = (c['week_key'] ?? '').toString().trim();
      if (cWeek.isEmpty || cWeek.toLowerCase().startsWith('tourn_')) {
        continue;
      }
      final String concludedWk = getConcludedWeekKey();
      final bool matchesTargetOrConcluded = cWeek == targetWeekKey ||
          cWeek.startsWith(targetWeekKey) ||
          (concludedWk.isNotEmpty &&
              (cWeek == concludedWk || cWeek.startsWith(concludedWk)));
      if (!matchesTargetOrConcluded) {
        continue;
      }

      final String cTid = (c['team_id'] ?? '').toString().trim().toLowerCase();
      final String cTidUuid =
          cTid.isNotEmpty ? SupabaseService.toUuid(cTid).toLowerCase() : '';
      final String cTeamName = (c['team_name'] ?? '').toString().trim().toLowerCase();
      final String cUid = (c['user_id'] ?? '').toString().trim().toLowerCase();
      final String cUidUuid =
          cUid.isNotEmpty ? SupabaseService.toUuid(cUid).toLowerCase() : '';

      final bool matchesTeam = claimStrictlyMatchesTeam(c, team);

      if (matchesTeam) {
        teamClaims.add(c);
      }
    }

    int latestDeliveredMs = 0;
    int deliveredCount = 0;
    final Set<String> deliveredMemberUuids = {};
    final Set<String> claimedOrDeliveredMemberUuids = {};
    String activeCycleWeekKey = '';
    bool hasConcludedWeeklyTeamClaim = false;

    for (final c in teamClaims) {
      final String status = (c['status'] ?? 'pending').toString().trim().toLowerCase();
      final String cUid = (c['user_id'] ?? '').toString().trim();
      final String cUidUuid =
          cUid.isNotEmpty ? SupabaseService.toUuid(cUid).toLowerCase() : '';
      final String cWeek = (c['week_key'] ?? '').toString().trim().split('_r').first;
      final bool isConcludedWeek = isConcludedWeeklyCycleKey(cWeek);
      final bool isExpiredDelivered =
          status == 'delivered' && isDeliveredClaimExpired24h(c);
      if (isConcludedWeek && !isExpiredDelivered) {
        hasConcludedWeeklyTeamClaim = true;
        if (activeCycleWeekKey.isEmpty && cWeek.isNotEmpty) {
          activeCycleWeekKey = cWeek;
        }
      }
      if (isRedeemedOrSubmittedClaim(c) && cUidUuid.isNotEmpty) {
        claimedOrDeliveredMemberUuids.add(cUidUuid);
      }
      if (status == 'delivered') {
        deliveredCount++;
        if (cUidUuid.isNotEmpty) {
          deliveredMemberUuids.add(cUidUuid);
        }
        final int delMs = parseUtcMs(c['delivered_at']);
        final int updMs = parseUtcMs(c['updated_at']);
        final int creMs = parseUtcMs(c['created_at']);
        int bestMs = delMs > 0 ? delMs : (updMs > 0 ? updMs : creMs);
        if (creMs > bestMs) bestMs = creMs;
        if (bestMs <= 0) {
          bestMs = 1;
        }
        if (bestMs > latestDeliveredMs) {
          latestDeliveredMs = bestMs;
        }
      }
    }

    bool hasUnfinishedPendingInBatch = false;
    if (deliveredCount > 0) {
      for (final c in teamClaims) {
        final String status = (c['status'] ?? 'pending').toString().trim().toLowerCase();
        if (status == 'pending' ||
            status == 'claimed' ||
            status == 'processing' ||
            status == 'unclaimed') {
          final int creMs = parseUtcMs(c['created_at']);
          if (creMs <= 0 || creMs <= latestDeliveredMs) {
            hasUnfinishedPendingInBatch = true;
            break;
          }
        }
      }
    }

    // A team's reward round is ONLY completed when ALL eligible members (up to 4) have had
    // their individual reward claims delivered and no member's claim remains pending/unclaimed.
    final bool allMembersDelivered =
        deliveredMemberUuids.length >= expectedMemberCount;
    final bool hasCompletedDeliveredRound =
        deliveredCount > 0 && allMembersDelivered && !hasUnfinishedPendingInBatch;
    final DateTime? latestDeliveredAtUtc = latestDeliveredMs > 1
        ? DateTime.fromMillisecondsSinceEpoch(latestDeliveredMs, isUtc: true)
        : null;
    final bool isDeliveredExpired24h = hasCompletedDeliveredRound &&
        latestDeliveredAtUtc != null &&
        DateTime.now().toUtc().difference(latestDeliveredAtUtc) >=
            const Duration(hours: 24);
    // A weekly reward cycle is ONLY active/claimable during the post-week-end Monday UTC
    // claim window for the strictly concluded weekly cycle (never mid-week or active week).
    final String activeConcludedWeekKey = getConcludedWeekKey();
    final bool hasActiveTeamRewardCycle =
        isWeeklyClaimWindowOpen() &&
            hasConcludedWeeklyTeamClaim &&
            activeCycleWeekKey.isNotEmpty &&
            activeCycleWeekKey == activeConcludedWeekKey &&
            isConcludedWeeklyCycleKey(activeCycleWeekKey) &&
            !isDeliveredExpired24h;

    return {
      'hasCompletedDeliveredRound': hasCompletedDeliveredRound,
      'hasReset': hasCompletedDeliveredRound,
      'cutoffUtcMs': hasCompletedDeliveredRound ? latestDeliveredMs : 0,
      'deliveredCount': deliveredCount,
      'deliveredMemberCount': deliveredMemberUuids.length,
      'claimedMemberCount': claimedOrDeliveredMemberUuids.length,
      'expectedMemberCount': expectedMemberCount,
      'hasActiveTeamRewardCycle': hasActiveTeamRewardCycle,
      'activeCycleWeekKey': activeCycleWeekKey,
      'latestDeliveredAtUtc': latestDeliveredAtUtc?.toIso8601String(),
      'isDeliveredExpired24h': isDeliveredExpired24h,
    };
  }

  /// Canonical short game identifier ('pubg' or 'free_fire', or '' when allowEmpty is true)
  static String normalizeGame(String? rawGame, {bool allowEmpty = false}) {
    return TeamModel.normalizeGame(rawGame, allowEmpty: allowEmpty);
  }

  /// Canonical currency unit for a game ('UC' for PUBG, 'Diamonds' for Free Fire)
  static String currencyForGame(String? rawGame) {
    return TeamModel.currencyForGame(rawGame);
  }

  /// Strict comparison of two game strings after canonical normalization ('pubg' vs 'free_fire')
  static bool isSameNormalizedGame(String? gameA, String? gameB) {
    return TeamModel.isSameNormalizedGame(gameA, gameB);
  }

  /// Canonical snake_case game key ('free_fire' or 'pubg_mobile')
  static String normalizeGameKey(String? game) {
    return TeamModel.normalizeGameKey((game ?? '').trim());
  }

  /// Clean display game label ('Free Fire' or 'PUBG Mobile', never 'BGMI')
  static String displayGameLabel(String? game) {
    return TeamModel.normalizeDisplayGameName((game ?? '').trim());
  }

  /// Normalizes game names so e.g. 'PUBG', 'BGMI', 'pubg_mobile', and 'PUBG Mobile'
  /// or 'Free Fire' and 'free_fire' match accurately.
  static bool matchesGameName(String? teamGame, String? targetGame) {
    final cleanTeamGame = (teamGame ?? '').trim();
    final cleanTargetGame = (targetGame ?? '').trim();
    final normA = normalizeGame(cleanTeamGame, allowEmpty: true);
    final normB = normalizeGame(cleanTargetGame, allowEmpty: true);
    if (normA.isNotEmpty && normB.isNotEmpty) {
      return normA == normB;
    }
    final a = cleanTeamGame.toLowerCase();
    final b = cleanTargetGame.toLowerCase();
    if (a.isNotEmpty && a == b) return true;
    if ((a == 'cod' || a == 'cod mobile') && (b == 'cod' || b == 'cod mobile')) {
      return true;
    }
    return false;
  }

  /// Resolves the canonical normalized game ('pubg' or 'free_fire') of a reward claim row
  /// or tournament row by inspecting the row's own tournament/game/currency fields FIRST
  /// before falling back to the user's team game:
  /// 1. Explicit tournament game columns ('tournament_game', 'game_mode', 'game')
  /// 2. Explicit currency in 'reward_label' ('UC' -> 'pubg', 'Diamonds' -> 'free_fire')
  /// 3. Explicit game keywords in 'title', 'tournament_title', 'reward_label', 'admin_note'
  /// 4. Explicit 'game_name' column on the row
  /// 5. Fallback to the associated team's game via 'team_id' or 'team_name', or [fallback]
  static String resolveClaimOrTournamentGame(
    Map<String, dynamic>? row, {
    TeamModel? team,
    List<TeamModel>? userTeams,
    String fallback = '',
    bool allowTeamGameFallback = true,
  }) {
    if (row == null) {
      final fbNorm = normalizeGame(fallback, allowEmpty: true);
      if (fbNorm.isNotEmpty) return fbNorm;
      if (allowTeamGameFallback && team != null) {
        final tg = normalizeGame(team.game, allowEmpty: true);
        if (tg.isNotEmpty) return tg;
      }
      return '';
    }

    // 1. Explicit tournament game columns
    for (final key in const ['tournament_game', 'game_mode', 'game']) {
      final raw = (row[key] ?? '').toString().trim();
      if (raw.isNotEmpty) {
        final norm = normalizeGame(raw, allowEmpty: true);
        if (norm.isNotEmpty) return norm;
      }
    }

    // 2. Check if title / tournament_title / admin_note / reward_label explicitly names PUBG/BGMI
    final String rewardLabelLower =
        (row['reward_label'] ?? '').toString().trim().toLowerCase();
    for (final key in const ['title', 'tournament_title', 'reward_label', 'admin_note']) {
      final text = (row[key] ?? '').toString().trim();
      if (text.isNotEmpty) {
        final norm = normalizeGame(text, allowEmpty: true);
        if (norm == 'pubg') return 'pubg';
      }
    }

    // 3. Check if reward_label explicitly names UC or Diamonds currency
    if (RegExp(r'\buc\b').hasMatch(rewardLabelLower)) {
      return 'pubg';
    }

    // 4. Check explicit game_name field on the claim/tournament row
    final String rawGameName = (row['game_name'] ?? '').toString().trim();
    if (rawGameName.isNotEmpty) {
      final norm = normalizeGame(rawGameName, allowEmpty: true);
      if (norm.isNotEmpty) return norm;
    }

    // 5. Check reward_label for Diamonds, or title / admin_note for Free Fire
    if (rewardLabelLower.contains('diamond')) {
      return 'free_fire';
    }
    for (final key in const ['title', 'tournament_title', 'reward_label', 'admin_note']) {
      final text = (row[key] ?? '').toString().trim();
      if (text.isNotEmpty) {
        final norm = normalizeGame(text, allowEmpty: true);
        if (norm.isNotEmpty) return norm;
      }
    }

    // 6. Fallback: match against known team by team_id or team_name when the row has no game fields
    final String rawTid = (row['team_id'] ?? row['winner_team_id'] ?? '').toString().trim();
    final String rawTidLower = rawTid.toLowerCase();
    final String rawTidUuid =
        rawTid.isNotEmpty ? SupabaseService.toUuid(rawTid).toLowerCase() : '';
    final String rawTName = (row['team_name'] ?? '').toString().trim().toLowerCase();
    final String strippedTName =
        rawTName.contains('[') ? rawTName.split('[').first.trim() : rawTName;

    final List<TeamModel> candidateTeams = <TeamModel>[
      if (userTeams != null) ...userTeams,
      if (team != null) team,
    ];
    if (rawTid.isNotEmpty) {
      final cached = TeamService().getCachedTeam(rawTid);
      if (cached != null) {
        candidateTeams.add(cached);
      }
    }

    for (final t in candidateTeams) {
      final tIdLower = t.id.trim().toLowerCase();
      final tUuidLower =
          tIdLower.isNotEmpty ? SupabaseService.toUuid(t.id.trim()).toLowerCase() : '';
      final bool idMatch = rawTidLower.isNotEmpty &&
          (rawTidLower == tIdLower ||
              rawTidLower == tUuidLower ||
              (rawTidUuid.isNotEmpty && rawTidUuid == tUuidLower));
      final String tNameLower = t.name.trim().toLowerCase();
      final String tFullLower = '${t.name.trim()} [${t.tag.trim()}]'.toLowerCase();
      final bool nameMatch = rawTName.isNotEmpty &&
          tNameLower.isNotEmpty &&
          (rawTName == tFullLower ||
              rawTName == tNameLower ||
              (strippedTName.isNotEmpty && strippedTName == tNameLower));
      if (idMatch || nameMatch) {
        final teamNorm = normalizeGame(t.game, allowEmpty: true);
        if (teamNorm.isNotEmpty) {
          return teamNorm;
        }
      }
    }

    final fbNorm = normalizeGame(fallback, allowEmpty: true);
    if (fbNorm.isNotEmpty) return fbNorm;
    if (allowTeamGameFallback && team != null) {
      final tg = normalizeGame(team.game, allowEmpty: true);
      if (tg.isNotEmpty) return tg;
    }
    return '';
  }

  /// Privacy & Data Minimization (Play Policy):
  /// Never expose email addresses, phone numbers, real names/addresses, or private credentials.
  static String sanitizePublicHandle(String? raw, {String fallback = "Gamer"}) {
    return TeamModel.sanitizePublicHandle(raw, fallback: fallback);
  }

  /// Helper to enrich a single raw team row with members (max 4), pending join requests, and leader info
  Future<TeamModel> _enrichTeamRow(Map<String, dynamic> rawRow) async {
    final teamId = (rawRow["id"] ?? "").toString().trim();
    final teamUuid = SupabaseService.toUuid(teamId);
    final bool teamIdIsUuid = isValidUuid(teamId);

    final leaderId = (rawRow["leader_id"] ?? rawRow["leaderId"] ?? "").toString().trim();

    // 1. Fetch members from team_members table (strictly capped at 4 members, leader first)
    final members = <String>[];
    if (leaderId.isNotEmpty) {
      members.add(leaderId);
    }
    if (rawRow["members"] is List) {
      for (final m in (rawRow["members"] as List)) {
        final uid = m.toString().trim();
        if (uid.isNotEmpty && !members.contains(uid) && members.length < maxTeamMembers) {
          members.add(uid);
        }
      }
    }
    try {
      List<dynamic> memberRows = [];
      if (teamIdIsUuid) {
        memberRows = await SupabaseService.client
            .from("team_members")
            .select("user_id")
            .eq("team_id", teamId);
      } else {
        try {
          memberRows = await SupabaseService.client
              .from("team_members")
              .select("user_id")
              .eq("team_id", teamUuid);
        } catch (_) {}
        if (memberRows.isEmpty && teamId.isNotEmpty) {
          try {
            memberRows = await SupabaseService.client
                .from("team_members")
                .select("user_id")
                .eq("team_id", teamId);
          } catch (_) {}
        }
      }
      for (final m in memberRows) {
        final uid = (m["user_id"] ?? "").toString().trim();
        if (uid.isNotEmpty && !members.contains(uid) && members.length < maxTeamMembers) {
          members.add(uid);
        }
      }
    } catch (e) {
      debugPrint("[TeamService] getTeam members fetch error: $e");
    }

    // 2. Fetch pending join requests from team_join_requests table
    final Set<String> memberIdKeys = {};
    for (final m in members) {
      final lower = m.trim().toLowerCase();
      if (lower.isEmpty) continue;
      memberIdKeys.add(lower);
      memberIdKeys.add(SupabaseService.toUuid(m).toLowerCase());
    }

    final Set<String> resolvedRequestKeys = {};
    final List<String> tablePendingRequests = [];
    try {
      List<dynamic> reqRows = [];
      if (teamIdIsUuid) {
        reqRows = await SupabaseService.client
            .from("team_join_requests")
            .select("user_id, status")
            .eq("team_id", teamId);
      } else {
        try {
          reqRows = await SupabaseService.client
              .from("team_join_requests")
              .select("user_id, status")
              .eq("team_id", teamUuid);
        } catch (_) {}
        if (reqRows.isEmpty && teamId.isNotEmpty) {
          try {
            reqRows = await SupabaseService.client
                .from("team_join_requests")
                .select("user_id, status")
                .eq("team_id", teamId);
          } catch (_) {}
        }
      }
      for (final r in reqRows) {
        final status = (r["status"] ?? "pending").toString().trim().toLowerCase();
        final uid = (r["user_id"] ?? "").toString().trim();
        if (uid.isEmpty) continue;
        final lower = uid.toLowerCase();
        final uuidLower = SupabaseService.toUuid(uid).toLowerCase();
        if (status == "pending") {
          tablePendingRequests.add(uid);
        } else {
          resolvedRequestKeys.add(lower);
          resolvedRequestKeys.add(uuidLower);
        }
      }
    } catch (e) {
      debugPrint("[TeamService] pending requests fetch error: $e");
    }

    final pendingRequests = <String>[];
    final Set<String> seenPendingKeys = {};
    void addPendingCandidate(String rawUid) {
      final uid = rawUid.trim();
      if (uid.isEmpty || uid.toLowerCase() == "null") return;
      final lower = uid.toLowerCase();
      final uuidLower = SupabaseService.toUuid(uid).toLowerCase();
      if (memberIdKeys.contains(lower) ||
          memberIdKeys.contains(uuidLower) ||
          resolvedRequestKeys.contains(lower) ||
          resolvedRequestKeys.contains(uuidLower) ||
          seenPendingKeys.contains(lower) ||
          seenPendingKeys.contains(uuidLower)) {
        return;
      }
      seenPendingKeys.add(lower);
      seenPendingKeys.add(uuidLower);
      pendingRequests.add(uid);
    }

    if (rawRow["pending_join_requests"] is List) {
      for (final r in (rawRow["pending_join_requests"] as List)) {
        addPendingCandidate(r?.toString() ?? "");
      }
    }
    for (final uid in tablePendingRequests) {
      addPendingCandidate(uid);
    }

    // 3. Fetch public gaming handle & avatar from users table (Data Minimization: only public gaming handle)
    String leaderName = sanitizePublicHandle(
      (rawRow["leader_name"] ?? rawRow["leaderName"] ?? "").toString(),
      fallback: "",
    );
    String leaderAvatar = (rawRow["leader_avatar"] ?? rawRow["leaderAvatar"] ?? "").toString().trim();
    if (leaderId.isNotEmpty) {
      try {
        Map<String, dynamic>? userRes;
        final leaderUuid = SupabaseService.toUuid(leaderId);
        try {
          final rows = await SupabaseService.client
              .from("users")
              .select()
              .eq("id", isValidUuid(leaderId) ? leaderId : leaderUuid)
              .limit(1);
          if (rows.isNotEmpty) {
            userRes = Map<String, dynamic>.from(rows.first);
          }
        } catch (_) {}

        if (userRes == null && !isValidUuid(leaderId)) {
          try {
            final rows = await SupabaseService.client
                .from("users")
                .select()
                .eq("id", leaderId)
                .limit(1);
            if (rows.isNotEmpty) {
              userRes = Map<String, dynamic>.from(rows.first);
            }
          } catch (_) {}
        }

        if (userRes != null) {
          final un = (userRes["username"] ?? "").toString().trim();
          final gid = (userRes["gamer_id"] ?? userRes["game_id"] ?? "").toString().trim();
          final d = (userRes["display_name"] ?? "").toString().trim();
          if (un.isNotEmpty && un.toLowerCase() != "null") {
            leaderName = sanitizePublicHandle(un, fallback: "Leader");
          } else if (gid.isNotEmpty && gid.toLowerCase() != "null") {
            leaderName = sanitizePublicHandle(gid, fallback: "Leader");
          } else if (d.isNotEmpty && d.toLowerCase() != "null") {
            leaderName = sanitizePublicHandle(d, fallback: "Leader");
          }
          final av = (userRes["avatar_url"] ?? "").toString().trim();
          if (av.isNotEmpty && av.toLowerCase() != "null") {
            leaderAvatar = av;
          }
        }
      } catch (e) {
        debugPrint("[TeamService] leader fetch error: $e");
      }
    }

    final cleanLeaderHandle = leaderName.isNotEmpty ? leaderName : "Leader";

    final enrichedMap = Map<String, dynamic>.from(rawRow);
    enrichedMap["members"] = members;
    enrichedMap["pending_join_requests"] = pendingRequests;
    enrichedMap["pendingJoinRequests"] = pendingRequests;
    enrichedMap["join_requests"] = pendingRequests;
    enrichedMap["leader_name"] = cleanLeaderHandle;
    enrichedMap["leaderName"] = cleanLeaderHandle;
    enrichedMap["leader_avatar"] = leaderAvatar;
    enrichedMap["leaderAvatar"] = leaderAvatar;

    final team = TeamModel.fromSupabase(enrichedMap).copyWith(
      members: members,
      leaderName: cleanLeaderHandle,
      leaderAvatar: leaderAvatar,
    );
    _storeTeamCache(team);
    return team;
  }

  /// Get single team by ID (with safe UUID/raw ID lookup and in-memory cache fallback)
  Future<TeamModel?> getTeam(String teamId) async {
    final cleanId = teamId.trim();
    if (cleanId.isEmpty) return null;

    final teamUuid = SupabaseService.toUuid(cleanId);
    Map<String, dynamic>? matchedRow;

    // 1. Direct query using safe equality (avoids Postgrest 22P02 syntax errors on UUID/non-UUID columns)
    try {
      final rows = await SupabaseService.client
          .from("teams")
          .select()
          .eq("id", isValidUuid(cleanId) ? cleanId : teamUuid)
          .limit(1);
      if (rows.isNotEmpty) {
        matchedRow = Map<String, dynamic>.from(rows.first);
      }
    } catch (e) {
      debugPrint("[TeamService] getTeam primary eq query notice: $e");
    }

    // 2. If cleanId is not a standard UUID, also try querying by raw cleanId
    if (matchedRow == null && !isValidUuid(cleanId)) {
      try {
        final rows = await SupabaseService.client
            .from("teams")
            .select()
            .eq("id", cleanId)
            .limit(1);
        if (rows.isNotEmpty) {
          matchedRow = Map<String, dynamic>.from(rows.first);
        }
      } catch (_) {}
    }

    // 3. Fallback: scan all teams rows (same query used by TeamsScreen) to match by id or toUuid(id)
    if (matchedRow == null) {
      try {
        final allRows = await SupabaseService.client.from("teams").select();
        final cleanLower = cleanId.toLowerCase();
        final uuidLower = teamUuid.toLowerCase();
        for (final r in allRows) {
          final rid = (r["id"] ?? "").toString().trim();
          if (rid.isEmpty) continue;
          final ridLower = rid.toLowerCase();
          final ridUuidLower = SupabaseService.toUuid(rid).toLowerCase();
          if (ridLower == cleanLower ||
              ridLower == uuidLower ||
              ridUuidLower == uuidLower) {
            matchedRow = Map<String, dynamic>.from(r);
            break;
          }
        }
      } catch (e) {
        debugPrint("[TeamService] getTeam scan fallback notice: $e");
      }
    }

    if (matchedRow != null) {
      try {
        final enriched = await _enrichTeamRow(matchedRow);
        _storeTeamCache(enriched);
        return enriched;
      } catch (e) {
        debugPrint("[TeamService] _enrichTeamRow fallback notice: $e");
        final basic = TeamModel.fromSupabase(matchedRow);
        _storeTeamCache(basic);
        return basic;
      }
    }

    return getCachedTeam(cleanId);
  }

  /// Get team stream (yields cached team immediately if available, then polls + updates)
  Stream<TeamModel?> getTeamStream(String teamId) {
    return _getTeamStreamInternal(teamId).asBroadcastStream();
  }

  Stream<TeamModel?> _getTeamStreamInternal(String teamId) async* {
    final cleanId = teamId.trim();
    if (cleanId.isEmpty) {
      yield null;
      return;
    }
    final cached = getCachedTeam(cleanId);
    if (cached != null) {
      yield cached;
    }
    while (true) {
      try {
        final team = await getTeam(cleanId);
        yield team ?? getCachedTeam(cleanId);
      } catch (e) {
        debugPrint("[TeamService] getTeamStream error: $e");
        yield getCachedTeam(cleanId);
      }
      await Future.delayed(const Duration(seconds: 120));
    }
  }

  /// Get all teams where user is leader or member (enriched with weekly team coin stats & rank)
  Future<List<TeamModel>> getUserTeams(String userId) async {
    if (userId.isEmpty) return [];
    try {
      final cleanUid = userId.trim();
      final userUuid = SupabaseService.toUuid(cleanUid);
      final teamIds = <String>{};

      try {
        final memberRows = await SupabaseService.client
            .from("team_members")
            .select("team_id")
            .or("user_id.eq.$userUuid,user_id.eq.$cleanUid");
        for (final r in memberRows) {
          final tid = r["team_id"]?.toString().trim();
          if (tid != null && tid.isNotEmpty) teamIds.add(tid);
        }
      } catch (e) {
        debugPrint("[TeamService] getUserTeams team_members notice: $e");
      }

      if (_hasSquadMembersTable != false) {
        try {
          final squadRows = await SupabaseService.client
              .from("squad_members")
              .select("team_id, squad_id, user_id")
              .or("user_id.eq.$userUuid,user_id.eq.$cleanUid");
          _hasSquadMembersTable = true;
          for (final r in squadRows) {
            final tid =
                (r["team_id"] ?? r["squad_id"])?.toString().trim();
            if (tid != null && tid.isNotEmpty) teamIds.add(tid);
          }
        } catch (e) {
          final errStr = e.toString().toLowerCase();
          if (errStr.contains('42p01') ||
              errStr.contains('does not exist') ||
              errStr.contains('pgrst205')) {
            _hasSquadMembersTable = false;
          }
        }
      }

      final res = await SupabaseService.client
          .from("teams")
          .select()
          .or("leader_id.eq.$cleanUid,leader_id.eq.$userUuid");

      final rawResult = <TeamModel>[];
      final seenIds = <String>{};
      for (final r in res) {
        final t = await _enrichTeamRow(r);
        seenIds.add(t.id.toLowerCase());
        seenIds.add(SupabaseService.toUuid(t.id).toLowerCase());
        rawResult.add(t);
      }

      for (final tid in teamIds) {
        final tidLower = tid.toLowerCase();
        final tidUuidLower = SupabaseService.toUuid(tid).toLowerCase();
        if (!seenIds.contains(tidLower) && !seenIds.contains(tidUuidLower)) {
          var t = await getTeam(tid);
          if (t != null) {
            if (!t.isMember(cleanUid)) {
              final nextMembers = <String>[...t.members];
              if (!nextMembers.contains(cleanUid) &&
                  nextMembers.length < maxTeamMembers) {
                nextMembers.add(cleanUid);
              }
              t = t.copyWith(members: nextMembers);
            }
            seenIds.add(t.id.toLowerCase());
            seenIds.add(SupabaseService.toUuid(t.id).toLowerCase());
            rawResult.add(t);
          }
        }
      }

      // Attach cached weekly team coins immediately if available, and refresh weekly stats
      // asynchronously in the background so getUserTeams returns in <500ms instead of blocking TeamsScreen!
      final result = <TeamModel>[];
      final List<TeamModel> teamsNeedingAsyncStats = [];
      for (final t in rawResult) {
        final cachedStats = getCachedTeamWeeklyStats(t.id);
        if (cachedStats != null) {
          final int syncedWeeklyCoins = (cachedStats['weeklyCoins'] as num?)?.toInt() ?? t.weeklyCoins;
          final int syncedWeeklyRank = (cachedStats['weeklyRank'] as num?)?.toInt() ?? t.weeklyRank;
          final Map<String, int> syncedMemberCoins = cachedStats['memberCoins'] is Map
              ? (cachedStats['memberCoins'] as Map).map(
                  (k, v) => MapEntry(k.toString(), (v as num?)?.toInt() ?? 0),
                )
              : t.memberWeeklyCoins;
          final Map<String, String> syncedMemberNames = cachedStats['memberNames'] is Map
              ? (cachedStats['memberNames'] as Map).map(
                  (k, v) => MapEntry(k.toString(), v.toString()),
                )
              : t.memberNames;
          final updatedTeam = t.copyWith(
            weeklyCoins: syncedWeeklyCoins,
            weeklyRank: syncedWeeklyRank,
            memberWeeklyCoins: syncedMemberCoins,
            memberNames: syncedMemberNames,
          );
          _storeTeamCache(updatedTeam);
          result.add(updatedTeam);
        } else {
          _storeTeamCache(t);
          result.add(t);
          teamsNeedingAsyncStats.add(t);
        }
      }

      _userTeamsCache[cleanUid] = result;
      _userTeamsCache[cleanUid.toLowerCase()] = result;
      _userTeamsCache[userUuid] = result;
      _userTeamsCache[userUuid.toLowerCase()] = result;

      if (teamsNeedingAsyncStats.isNotEmpty) {
        unawaited(Future(() async {
          for (final t in teamsNeedingAsyncStats) {
            try {
              final stats = await getTeamWeeklyCoinStats(t);
              final int syncedWeeklyCoins = (stats['weeklyCoins'] as num?)?.toInt() ?? t.weeklyCoins;
              final int syncedWeeklyRank = (stats['weeklyRank'] as num?)?.toInt() ?? t.weeklyRank;
              final Map<String, int> syncedMemberCoins = stats['memberCoins'] is Map
                  ? (stats['memberCoins'] as Map).map(
                      (k, v) => MapEntry(k.toString(), (v as num?)?.toInt() ?? 0),
                    )
                  : t.memberWeeklyCoins;
              final Map<String, String> syncedMemberNames = stats['memberNames'] is Map
                  ? (stats['memberNames'] as Map).map(
                      (k, v) => MapEntry(k.toString(), v.toString()),
                    )
                  : t.memberNames;
              final updatedTeam = t.copyWith(
                weeklyCoins: syncedWeeklyCoins,
                weeklyRank: syncedWeeklyRank,
                memberWeeklyCoins: syncedMemberCoins,
                memberNames: syncedMemberNames,
              );
              _storeTeamCache(updatedTeam);
            } catch (_) {}
          }
        }));
      }

      return result;
    } catch (e) {
      debugPrint("[TeamService] getUserTeams error: $e");
      return getCachedUserTeams(userId) ?? [];
    }
  }

  /// Returns the primary team for the given user, or null if not in any team.
  Future<TeamModel?> getUserTeam(String userId) async {
    final teams = await getUserTeams(userId);
    return teams.isNotEmpty ? teams.first : null;
  }

  /// Stream of user teams (includes both leader and joined member teams)
  Stream<List<TeamModel>> getUserTeamsStream(String userId) {
    return _getUserTeamsStreamInternal(userId).asBroadcastStream();
  }

  Stream<List<TeamModel>> _getUserTeamsStreamInternal(String userId) async* {
    if (userId.isEmpty) {
      yield [];
      return;
    }
    final cached = getCachedUserTeams(userId);
    if (cached != null) {
      yield cached;
    }
    while (true) {
      try {
        final teams = await getUserTeams(userId);
        yield teams;
      } catch (e) {
        debugPrint("[TeamService] getUserTeamsStream error: $e");
      }
      await Future.delayed(const Duration(seconds: 120));
    }
  }

  List<TeamModel>? _allTeamsCache;
  DateTime? _allTeamsCacheTime;
  static const Duration _allTeamsCacheTtl = Duration(seconds: 90);

  void invalidateAllTeamsCache() {
    _allTeamsCacheTime = null;
  }

  /// Returns cached enriched teams filtered by optional [gameFilter] and [searchQuery] immediately.
  List<TeamModel>? getCachedAllTeams({
    String? gameFilter,
    String? searchQuery,
  }) {
    final base = _allTeamsCache;
    if (base == null || base.isEmpty) return null;
    return _filterAndSortTeams(
      base,
      gameFilter: gameFilter,
      searchQuery: searchQuery,
    );
  }

  List<TeamModel> _filterAndSortTeams(
    List<TeamModel> source, {
    String? gameFilter,
    String? searchQuery,
    Set<String>? myJoinedTeamKeys,
  }) {
    final String currentUid = (GamerAuthService().currentUid ??
            SupabaseService.client.auth.currentUser?.id ??
            "")
        .trim();

    final filtered = source.where((t) {
      if (gameFilter != null && gameFilter.isNotEmpty && gameFilter != "All") {
        if (!matchesGameName(t.game, gameFilter)) return false;
      }
      if (searchQuery != null && searchQuery.trim().isNotEmpty) {
        final q = searchQuery.trim().toLowerCase();
        if (!t.name.toLowerCase().contains(q) &&
            !t.tag.toLowerCase().contains(q)) {
          return false;
        }
      }
      return true;
    }).toList();

    if (currentUid.isNotEmpty) {
      filtered.sort((a, b) {
        final bool aIsLeader = a.isLeader(currentUid);
        final bool bIsLeader = b.isLeader(currentUid);
        final bool aIsMyTeam = aIsLeader ||
            a.isMember(currentUid) ||
            (myJoinedTeamKeys != null &&
                (myJoinedTeamKeys.contains(a.id.trim().toLowerCase()) ||
                    myJoinedTeamKeys.contains(
                        SupabaseService.toUuid(a.id.trim()).toLowerCase())));
        final bool bIsMyTeam = bIsLeader ||
            b.isMember(currentUid) ||
            (myJoinedTeamKeys != null &&
                (myJoinedTeamKeys.contains(b.id.trim().toLowerCase()) ||
                    myJoinedTeamKeys.contains(
                        SupabaseService.toUuid(b.id.trim()).toLowerCase())));

        if (aIsMyTeam && !bIsMyTeam) return -1;
        if (!aIsMyTeam && bIsMyTeam) return 1;
        if (aIsLeader && !bIsLeader) return -1;
        if (!aIsLeader && bIsLeader) return 1;
        return b.points.compareTo(a.points);
      });
    } else {
      filtered.sort((a, b) => b.points.compareTo(a.points));
    }

    return filtered;
  }

  /// Fetch all enriched teams with optional gameFilter and searchQuery
  Future<List<TeamModel>> _fetchAllTeamsEnriched({
    String? gameFilter,
    String? searchQuery,
  }) async {
    final String currentUid = (GamerAuthService().currentUid ??
            SupabaseService.client.auth.currentUser?.id ??
            "")
        .trim();
    final String currentUuid =
        currentUid.isNotEmpty ? SupabaseService.toUuid(currentUid) : "";

    final List<Map<String, dynamic>> allRows = [];
    final Set<String> seenRowKeys = {};

    void addRawTeamRow(Map<String, dynamic> row) {
      final rawId = (row["id"] ?? "").toString().trim();
      if (rawId.isEmpty) return;
      final lower = rawId.toLowerCase();
      final uuidLower = SupabaseService.toUuid(rawId).toLowerCase();
      if (seenRowKeys.contains(lower) || seenRowKeys.contains(uuidLower)) {
        return;
      }
      seenRowKeys.add(lower);
      seenRowKeys.add(uuidLower);
      allRows.add(row);
    }

    // Track all team IDs that the current logged-in user belongs to (leader, team_members, squad_members)
    final Set<String> myJoinedTeamKeys = {};
    final Set<String> myLookupTeamIds = {};

    // Phase 1: Run user memberships + leader teams + top 50 teams queries in parallel!
    await Future.wait([
      if (currentUid.isNotEmpty)
        Future(() async {
          try {
            final myMemRows = await SupabaseService.client
                .from("team_members")
                .select("team_id")
                .or("user_id.eq.$currentUuid,user_id.eq.$currentUid");
            for (final r in myMemRows) {
              final tid = (r["team_id"] ?? "").toString().trim();
              if (tid.isNotEmpty) {
                myLookupTeamIds.add(tid);
                myLookupTeamIds.add(SupabaseService.toUuid(tid));
                myJoinedTeamKeys.add(tid.toLowerCase());
                myJoinedTeamKeys.add(SupabaseService.toUuid(tid).toLowerCase());
              }
            }
          } catch (_) {}
        }),
      if (currentUid.isNotEmpty && _hasSquadMembersTable != false)
        Future(() async {
          try {
            final mySquadRows = await SupabaseService.client
                .from("squad_members")
                .select("team_id, squad_id, user_id")
                .or("user_id.eq.$currentUuid,user_id.eq.$currentUid");
            _hasSquadMembersTable = true;
            for (final r in mySquadRows) {
              final tid =
                  (r["team_id"] ?? r["squad_id"] ?? "").toString().trim();
              if (tid.isNotEmpty) {
                myLookupTeamIds.add(tid);
                myLookupTeamIds.add(SupabaseService.toUuid(tid));
                myJoinedTeamKeys.add(tid.toLowerCase());
                myJoinedTeamKeys.add(SupabaseService.toUuid(tid).toLowerCase());
              }
            }
          } catch (e) {
            final errStr = e.toString().toLowerCase();
            if (errStr.contains('42p01') ||
                errStr.contains('does not exist') ||
                errStr.contains('pgrst205')) {
              _hasSquadMembersTable = false;
            }
          }
        }),
      if (currentUid.isNotEmpty)
        Future(() async {
          try {
            final myLeaderRows = await SupabaseService.client
                .from("teams")
                .select()
                .or("leader_id.eq.$currentUid,leader_id.eq.$currentUuid");
            for (final r in myLeaderRows) {
              final mapRow = Map<String, dynamic>.from(r);
              final tid = (mapRow["id"] ?? "").toString().trim();
              if (tid.isNotEmpty) {
                myJoinedTeamKeys.add(tid.toLowerCase());
                myJoinedTeamKeys.add(SupabaseService.toUuid(tid).toLowerCase());
                addRawTeamRow(mapRow);
              }
            }
          } catch (_) {}
        }),
      Future(() async {
        try {
          final topRows = await SupabaseService.client
              .from("teams")
              .select()
              .order("points", ascending: false)
              .limit(50);
          for (final r in topRows) {
            addRawTeamRow(Map<String, dynamic>.from(r));
          }
        } catch (e) {
          debugPrint("[TeamService] _fetchAllTeamsEnriched topRows error: $e");
        }
      }),
    ]);

    if (currentUid.isNotEmpty && myLookupTeamIds.isNotEmpty) {
      final missingIds = myLookupTeamIds.where((id) {
        final lower = id.toLowerCase();
        return !seenRowKeys.contains(lower);
      }).toList();
      if (missingIds.isNotEmpty) {
        try {
          final joinedTeamRows = await SupabaseService.client
              .from("teams")
              .select()
              .inFilter("id", missingIds);
          for (final r in joinedTeamRows) {
            addRawTeamRow(Map<String, dynamic>.from(r));
          }
        } catch (_) {}
      }
    }

    if (allRows.isEmpty) {
      return getCachedAllTeams(gameFilter: gameFilter, searchQuery: searchQuery) ?? <TeamModel>[];
    }

    // Enrich all fetched rows at once in parallel so _allTeamsCache holds all teams across all games!
    final rows = allRows;

    final lookupTeamIds = <String>{};
    for (final r in rows) {
      final id = (r["id"] ?? "").toString().trim();
      if (id.isNotEmpty) {
        lookupTeamIds.add(id);
        try {
          lookupTeamIds.add(SupabaseService.toUuid(id));
        } catch (_) {}
      }
    }

    final leaderIds = rows
        .map((r) => (r["leader_id"] ?? r["leaderId"] ?? "").toString().trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    final Map<String, List<String>> membersByTeam = {};
    final Map<String, List<String>> pendingByTeam = {};
    final Map<String, String> leaderNameById = {};
    final Map<String, String> leaderAvatarById = {};

    // Phase 2: Fetch team_members, squad_members, team_join_requests, and leader users in parallel!
    final lookupIdList = lookupTeamIds.toList();
    await Future.wait([
      if (lookupIdList.isNotEmpty)
        Future(() async {
          try {
            final memberRows = await SupabaseService.client
                .from("team_members")
                .select("team_id, user_id, role")
                .inFilter("team_id", lookupIdList);
            for (final m in memberRows) {
              final tid = (m["team_id"] ?? "").toString().trim();
              final uid = (m["user_id"] ?? "").toString().trim();
              if (tid.isEmpty || uid.isEmpty) continue;
              for (final key in {
                tid,
                tid.toLowerCase(),
                SupabaseService.toUuid(tid).toLowerCase()
              }) {
                final list = membersByTeam.putIfAbsent(key, () => []);
                if (!list.contains(uid)) list.add(uid);
              }
            }
          } catch (e) {
            debugPrint("[TeamService] members fetch error: $e");
          }
        }),
      if (lookupIdList.isNotEmpty && _hasSquadMembersTable != false)
        Future(() async {
          try {
            final squadRows = await SupabaseService.client
                .from("squad_members")
                .select("team_id, squad_id, user_id")
                .inFilter("team_id", lookupIdList);
            _hasSquadMembersTable = true;
            for (final m in squadRows) {
              final tid = (m["team_id"] ?? m["squad_id"] ?? "").toString().trim();
              final uid = (m["user_id"] ?? "").toString().trim();
              if (tid.isEmpty || uid.isEmpty) continue;
              for (final key in {
                tid,
                tid.toLowerCase(),
                SupabaseService.toUuid(tid).toLowerCase()
              }) {
                final list = membersByTeam.putIfAbsent(key, () => []);
                if (!list.contains(uid)) list.add(uid);
              }
            }
          } catch (e) {
            final errStr = e.toString().toLowerCase();
            if (errStr.contains('42p01') ||
                errStr.contains('does not exist') ||
                errStr.contains('pgrst205')) {
              _hasSquadMembersTable = false;
            }
          }
        }),
      if (lookupIdList.isNotEmpty)
        Future(() async {
          try {
            final reqRows = await SupabaseService.client
                .from("team_join_requests")
                .select("team_id, user_id, status")
                .inFilter("team_id", lookupIdList);
            for (final r in reqRows) {
              final tid = (r["team_id"] ?? "").toString().trim();
              final uid = (r["user_id"] ?? "").toString().trim();
              final status = (r["status"] ?? "pending").toString().toLowerCase();
              if (tid.isEmpty || uid.isEmpty || status != "pending") continue;
              for (final key in {
                tid,
                tid.toLowerCase(),
                SupabaseService.toUuid(tid).toLowerCase()
              }) {
                final list = pendingByTeam.putIfAbsent(key, () => []);
                if (!list.contains(uid)) list.add(uid);
              }
            }
          } catch (e) {
            debugPrint("[TeamService] team_join_requests batch fetch error: $e");
          }
        }),
      if (leaderIds.isNotEmpty)
        Future(() async {
          try {
            final validUuidLeaderIds = leaderIds
                .map((id) => isValidUuid(id) ? id : SupabaseService.toUuid(id))
                .toSet()
                .toList();
            List<dynamic> userRows = [];
            if (_usersExtendedColsSupported) {
              try {
                userRows = await SupabaseService.client
                    .from("users")
                    .select("id, uid, username, gamer_id, game_id, display_name, avatar_url")
                    .inFilter("id", validUuidLeaderIds);
              } catch (e) {
                final err = e.toString().toLowerCase();
                if (err.contains('42703') || err.contains('column') || err.contains('does not exist')) {
                  _usersExtendedColsSupported = false;
                }
                userRows = await SupabaseService.client
                    .from("users")
                    .select()
                    .inFilter("id", validUuidLeaderIds);
              }
            } else {
              userRows = await SupabaseService.client
                  .from("users")
                  .select()
                  .inFilter("id", validUuidLeaderIds);
            }
            for (final u in userRows) {
              final id = (u["id"] ?? "").toString().trim();
              final uid = (u["uid"] ?? "").toString().trim();
              final un = (u["username"] ?? "").toString().trim();
              final gid = (u["gamer_id"] ?? u["game_id"] ?? "").toString().trim();
              final d = (u["display_name"] ?? "").toString().trim();
              final rawHandle = (un.isNotEmpty && un.toLowerCase() != "null")
                  ? un
                  : ((gid.isNotEmpty && gid.toLowerCase() != "null")
                      ? gid
                      : ((d.isNotEmpty && d.toLowerCase() != "null")
                          ? d
                          : "Leader"));
              final name = sanitizePublicHandle(rawHandle, fallback: "Leader");
              final avatar = (u["avatar_url"] ?? "").toString();
              if (id.isNotEmpty) {
                leaderNameById[id] = name;
                leaderNameById[id.toLowerCase()] = name;
                leaderAvatarById[id] = avatar;
                leaderAvatarById[id.toLowerCase()] = avatar;
              }
              if (uid.isNotEmpty) {
                leaderNameById[uid] = name;
                leaderNameById[uid.toLowerCase()] = name;
                leaderAvatarById[uid] = avatar;
                leaderAvatarById[uid.toLowerCase()] = avatar;
              }
            }
          } catch (e) {
            debugPrint("[TeamService] leader fetch error: $e");
          }
        }),
    ]);

    final enriched = rows.map((rawRow) {
      final tid = (rawRow["id"] ?? "").toString().trim();
      final tidLower = tid.toLowerCase();
      final tidUuidLower = SupabaseService.toUuid(tid).toLowerCase();
      final leaderId =
          (rawRow["leader_id"] ?? rawRow["leaderId"] ?? "").toString().trim();

      final rawMembers = <String>[
        ...(membersByTeam[tid] ?? const <String>[]),
        ...(membersByTeam[tidLower] ?? const <String>[]),
        ...(membersByTeam[tidUuidLower] ?? const <String>[]),
      ];
      if (rawRow["members"] is List) {
        for (final m in (rawRow["members"] as List)) {
          final uid = m.toString().trim();
          if (uid.isNotEmpty) rawMembers.add(uid);
        }
      }

      final members = <String>[];
      final seenMemberUuids = <String>{};
      void addMemberUnique(String uid) {
        final clean = uid.trim();
        if (clean.isEmpty) return;
        final uuidKey = SupabaseService.toUuid(clean).toLowerCase();
        if (seenMemberUuids.contains(uuidKey) || members.contains(clean)) {
          return;
        }
        if (members.length >= maxTeamMembers) return;
        seenMemberUuids.add(uuidKey);
        members.add(clean);
      }

      if (leaderId.isNotEmpty) {
        addMemberUnique(leaderId);
      }
      // Guarantee current user is in members if they belong to this team via team_members / squad_members
      if (currentUid.isNotEmpty &&
          (myJoinedTeamKeys.contains(tidLower) ||
              myJoinedTeamKeys.contains(tidUuidLower))) {
        addMemberUnique(currentUid);
      }
      for (final m in rawMembers) {
        addMemberUnique(m);
      }

      final pending = List<String>.from(
        pendingByTeam[tid] ??
            pendingByTeam[tidLower] ??
            pendingByTeam[tidUuidLower] ??
            <String>[],
      );
      if (rawRow["pending_join_requests"] is List) {
        for (final p in (rawRow["pending_join_requests"] as List)) {
          final pStr = p.toString().trim();
          if (pStr.isNotEmpty &&
              !pending.contains(pStr) &&
              !members.contains(pStr)) {
            pending.add(pStr);
          }
        }
      }

      final fallbackLeaderName = sanitizePublicHandle(
        (rawRow["leader_name"] ?? rawRow["leaderName"] ?? "").toString(),
        fallback: "Leader",
      );
      final leaderUuidLower = leaderId.isNotEmpty
          ? SupabaseService.toUuid(leaderId).toLowerCase()
          : "";
      final leaderName = leaderNameById[leaderId] ??
          leaderNameById[leaderId.toLowerCase()] ??
          leaderNameById[leaderUuidLower] ??
          fallbackLeaderName;
      final leaderAvatar = leaderAvatarById[leaderId] ??
          leaderAvatarById[leaderId.toLowerCase()] ??
          leaderAvatarById[leaderUuidLower] ??
          (rawRow["leader_avatar"] ?? rawRow["leaderAvatar"] ?? "").toString();

      final mapCopy = Map<String, dynamic>.from(rawRow);
      mapCopy["members"] = members;
      mapCopy["pending_join_requests"] = pending;
      mapCopy["pendingJoinRequests"] = pending;
      mapCopy["join_requests"] = pending;
      mapCopy["leader_name"] = leaderName;
      mapCopy["leaderName"] = leaderName;
      mapCopy["leader_avatar"] = leaderAvatar;
      mapCopy["leaderAvatar"] = leaderAvatar;

      final t = TeamModel.fromSupabase(mapCopy).copyWith(
        members: members,
        leaderName: leaderName,
        leaderAvatar: leaderAvatar,
      );
      _storeTeamCache(t);
      return t;
    }).toList();

    _allTeamsCache = enriched;
    _allTeamsCacheTime = DateTime.now();

    return _filterAndSortTeams(
      enriched,
      gameFilter: gameFilter,
      searchQuery: searchQuery,
      myJoinedTeamKeys: myJoinedTeamKeys,
    );
  }

  /// Fetch all teams as a Future list with optional game filter and search query
  Future<List<TeamModel>> getTeams({
    String? gameFilter,
    String? searchQuery,
  }) async {
    final cached = getCachedAllTeams(
      gameFilter: gameFilter,
      searchQuery: searchQuery,
    );
    if (cached != null &&
        cached.isNotEmpty &&
        _allTeamsCacheTime != null &&
        DateTime.now().difference(_allTeamsCacheTime!) < _allTeamsCacheTtl) {
      return cached;
    }
    try {
      return await _fetchAllTeamsEnriched(
        gameFilter: gameFilter,
        searchQuery: searchQuery,
      );
    } catch (e) {
      debugPrint("[TeamService] getTeams error: $e");
      return cached ?? <TeamModel>[];
    }
  }

  /// Get stream of all teams with optional game filter and search query.
  /// Uses Stream.multi so every listener (including after tab switches or widget
  /// rebuilds) immediately receives the latest cached teams and continues
  /// receiving periodic refreshes without ever stalling on a dead broadcast stream.
  Stream<List<TeamModel>> getTeamsStream({
    String? gameFilter,
    String? searchQuery,
  }) {
    return Stream<List<TeamModel>>.multi((controller) {
      bool isCancelled = false;
      Timer? refreshTimer;

      controller.onCancel = () {
        isCancelled = true;
        refreshTimer?.cancel();
      };

      Future<void> emitFresh() async {
        if (isCancelled || controller.isClosed) return;
        try {
          final list = await _fetchAllTeamsEnriched(
            gameFilter: gameFilter,
            searchQuery: searchQuery,
          );
          if (!isCancelled && !controller.isClosed) {
            controller.add(list);
          }
        } catch (e) {
          debugPrint("[TeamService] getTeamsStream error: $e");
          // Keep existing cached data visible on transient failures
          final fallback = getCachedAllTeams(
            gameFilter: gameFilter,
            searchQuery: searchQuery,
          );
          if (!isCancelled && !controller.isClosed && fallback != null) {
            controller.add(fallback);
          }
        }
      }

      final cached = getCachedAllTeams(
        gameFilter: gameFilter,
        searchQuery: searchQuery,
      );
      final bool cacheFresh = cached != null &&
          cached.isNotEmpty &&
          _allTeamsCacheTime != null &&
          DateTime.now().difference(_allTeamsCacheTime!) < _allTeamsCacheTtl;

      if (cached != null && cached.isNotEmpty && !controller.isClosed) {
        controller.add(List<TeamModel>.from(cached));
      }

      if (!cacheFresh) {
        unawaited(emitFresh());
      }

      refreshTimer = Timer.periodic(
        const Duration(seconds: 120),
        (_) => unawaited(emitFresh()),
      );
    }, isBroadcast: true);
  }

  /// Create a new team
  Future<String?> createTeam({
    required String name,
    required String tag,
    File? logoFile,
    required String game,
    required String description,
    required String requirements,
    required String leaderId,
    required String leaderName,
    required String leaderAvatar,
  }) async {
    try {
      final authUserId = SupabaseService.client.auth.currentUser?.id;

      if (authUserId == null || authUserId.isEmpty) {
        throw Exception('User not authenticated. Please log in again.');
      }

      final effectiveLeaderId = authUserId;

      String logoUrl = "";
      if (logoFile != null) {
        final uploaded = await SupabaseService.uploadFile(
          file: logoFile,
          folder: "team_logos",
          bucket: SupabaseService.bucketTeamLogos,
        );
        if (uploaded != null) logoUrl = uploaded;
      }

      final teamUuid = SupabaseService.toUuid(
          DateTime.now().millisecondsSinceEpoch.toString());
      final now = DateTime.now().toIso8601String();

      final normalizedGame = displayGameLabel(game);
      final row = {
        "id": teamUuid,
        "name": name.trim(),
        "tag": tag.trim().toUpperCase(),
        "logo_url": logoUrl,
        "game": normalizedGame,
        "description": description.trim(),
        "requirements": requirements.trim(),
        "leader_id": effectiveLeaderId,
        "wins": 0,
        "losses": 0,
        "draws": 0,
        "points": 0,
        "created_at": now,
      };

      await SupabaseService.client.from("teams").insert(row);

      try {
        await SupabaseService.client.from("team_members").insert({
          "team_id": teamUuid,
          "user_id": effectiveLeaderId,
          "role": "owner",
          "joined_at": now,
        });
      } catch (e) {
        debugPrint("[TeamService] team_members insert note: $e");
      }

      debugPrint("[TeamService] ✅ Team created: $teamUuid");
      return teamUuid;
    } catch (e) {
      debugPrint("[TeamService] createTeam error: $e");
      rethrow;
    }
  }

  /// Update existing team
  Future<bool> updateTeam({
    required String teamId,
    required String name,
    required String tag,
    File? newLogoFile,
    required String game,
    required String description,
    required String requirements,
  }) async {
    if (teamId.isEmpty) return false;
    try {
      final normalizedGame = displayGameLabel(game);
      final Map<String, dynamic> updates = {
        "name": name.trim(),
        "tag": tag.trim().toUpperCase(),
        "game": normalizedGame,
        "description": description.trim(),
        "requirements": requirements.trim(),
      };

      if (newLogoFile != null) {
        final newLogoUrl = await SupabaseService.uploadFile(
          file: newLogoFile,
          folder: "team_logos",
          bucket: SupabaseService.bucketTeamLogos,
        );
        if (newLogoUrl != null && newLogoUrl.isNotEmpty) {
          updates["logo_url"] = newLogoUrl;
        }
      }

      final teamUuid = SupabaseService.toUuid(teamId);
      await SupabaseService.client
          .from("teams")
          .update(updates)
          .or("id.eq.$teamUuid,id.eq.$teamId");

      debugPrint("[TeamService] ✅ Team updated: $teamId");
      return true;
    } catch (e) {
      debugPrint("[TeamService] updateTeam error: $e");
      return false;
    }
  }

  /// Delete team (Owner only)
  Future<String> deleteTeam({
    required String teamId,
    String? currentUserId,
  }) async {
    if (teamId.isEmpty || currentUserId == null || currentUserId.isEmpty) return "error";
    try {
      final userUuid = SupabaseService.toUuid(currentUserId!);
      final teamUuid = SupabaseService.toUuid(teamId);

      final memberRow = await SupabaseService.client
          .from("team_members")
          .select("role")
          .or("team_id.eq.$teamUuid,team_id.eq.$teamId")
          .or("user_id.eq.$userUuid,user_id.eq.$currentUserId")
          .maybeSingle();

      if (memberRow != null) {
        final role = (memberRow["role"] ?? "").toString().toLowerCase();
        if (role != "owner" && role != "leader") {
          return "not_owner";
        }
      }

      final activeMatches = await SupabaseService.client
          .from("active_matches")
          .select("id")
          .or("team1_id.eq.$teamUuid,team2_id.eq.$teamUuid")
          .inFilter("status", ["active", "under_review"]);

      if (activeMatches.isNotEmpty) {
        return "active_match";
      }

      try {
        await SupabaseService.client
            .from("challenges")
            .delete()
            .eq("from_team_id", teamUuid);
      } catch (_) {}
      try {
        await SupabaseService.client
            .from("challenges")
            .delete()
            .eq("to_team_id", teamUuid);
      } catch (_) {}
      try {
        await SupabaseService.client
            .from("team_join_requests")
            .delete()
            .eq("team_id", teamUuid);
      } catch (_) {}
      try {
        await SupabaseService.client
            .from("team_members")
            .delete()
            .eq("team_id", teamUuid);
      } catch (_) {}

      await SupabaseService.client
          .from("teams")
          .delete()
          .or("id.eq.$teamUuid,id.eq.$teamId");
      debugPrint("[TeamService] ✅ Team deleted: $teamId");
      return "ok";
    } catch (e) {
      debugPrint("[TeamService] deleteTeam error: $e");
      return "error";
    }
  }

  /// Request to join team (enforces 4-member team limit)
  Future<bool> requestToJoinTeam({
    required String teamId,
    required String userId,
    String? userName,
    String? teamName,
  }) async {
    if (teamId.isEmpty || userId.isEmpty) return false;
    try {
      final currentTeam = await getTeam(teamId);
      if (currentTeam != null && currentTeam.memberCount >= maxTeamMembers && !currentTeam.isMember(userId)) {
        debugPrint("[TeamService] requestToJoinTeam blocked: Team already has $maxTeamMembers members");
        return false;
      }

      final teamUuid = SupabaseService.toUuid(teamId);
      final userUuid = SupabaseService.toUuid(userId);
      final nowIso = DateTime.now().toIso8601String();

      // 1. Check if request already exists in team_join_requests
      final existing = await SupabaseService.client
          .from("team_join_requests")
          .select("id")
          .eq("team_id", teamUuid)
          .eq("user_id", userUuid)
          .maybeSingle();

      if (existing == null) {
        await SupabaseService.client.from("team_join_requests").insert({
          "team_id": teamUuid,
          "user_id": userUuid,
          "status": "pending",
          "created_at": nowIso,
        });
      } else {
        await SupabaseService.client
            .from("team_join_requests")
            .update({"status": "pending", "created_at": nowIso})
            .eq("team_id", teamUuid)
            .eq("user_id", userUuid);
      }

      // 2. Sync pending_join_requests column on teams table (if column exists)
      String leaderId = "";
      String resolvedTeamName = teamName ?? "Team";
      try {
        final teamRow = await SupabaseService.client
            .from("teams")
            .select()
            .or("id.eq.$teamUuid,id.eq.$teamId")
            .maybeSingle();

        if (teamRow != null) {
          leaderId = (teamRow["leader_id"] ?? teamRow["leaderId"] ?? "").toString();
          if (teamName == null || teamName.isEmpty) {
            resolvedTeamName = (teamRow["name"] ?? "Team").toString();
          }

          if (teamRow.containsKey("pending_join_requests")) {
            final currentList = List<String>.from(
              (teamRow["pending_join_requests"] as List? ?? []).map((e) => e.toString()),
            );
            if (!currentList.contains(userUuid)) {
              currentList.add(userUuid);
            }
            await SupabaseService.client
                .from("teams")
                .update({"pending_join_requests": currentList})
                .eq("id", teamUuid);
          }
        }
      } catch (e) {
        debugPrint("[TeamService] teams pending_join_requests sync note: $e");
      }

      // 3. Send notification to Team Leader (with sanitized public gaming handle)
      if (leaderId.isNotEmpty && leaderId != userUuid && leaderId != userId) {
        try {
          final senderDisplay = sanitizePublicHandle(userName, fallback: "A gamer");
          await SupabaseService.client.from("notifications").insert({
            "user_id": SupabaseService.toUuid(leaderId),
            "sender_id": userUuid,
            "sender_name": senderDisplay,
            "type": "team_join_request",
            "title": "New Team Join Request 🛡️",
            "body": "$senderDisplay requested to join $resolvedTeamName.",
            "is_read": false,
            "data": {
              "team_id": teamUuid,
              "user_id": userUuid,
            },
            "created_at": nowIso,
          });
        } catch (e) {
          debugPrint("[TeamService] join notification note: $e");
        }
      }

      return true;
    } catch (e) {
      debugPrint("[TeamService] requestToJoinTeam error: $e");
      return false;
    }
  }

  /// Helper: returns true when two user IDs match directly or via canonical UUID mapping.
  bool _matchesUserId(String candidate, String rawUserId, String userUuid) {
    final c = candidate.trim().toLowerCase();
    if (c.isEmpty) return false;
    final rLower = rawUserId.trim().toLowerCase();
    final uLower = userUuid.trim().toLowerCase();
    if (c == rLower || c == uLower) return true;
    try {
      return SupabaseService.toUuid(c).toLowerCase() == uLower;
    } catch (_) {
      return false;
    }
  }

  /// Helper: fetches a single `teams` row safely without chaining non-UUID `.or()` clauses.
  Future<Map<String, dynamic>?> _fetchRawTeamRow(String teamId) async {
    final cleanTeamId = teamId.trim();
    if (cleanTeamId.isEmpty) return null;
    final teamUuid = SupabaseService.toUuid(cleanTeamId);

    try {
      final rows = await SupabaseService.client
          .from("teams")
          .select()
          .eq("id", isValidUuid(cleanTeamId) ? cleanTeamId : teamUuid)
          .limit(1);
      if (rows.isNotEmpty) {
        return Map<String, dynamic>.from(rows.first);
      }
    } catch (e) {
      debugPrint("[TeamService] _fetchRawTeamRow primary lookup notice: $e");
    }

    if (!isValidUuid(cleanTeamId)) {
      try {
        final rows = await SupabaseService.client
            .from("teams")
            .select()
            .eq("id", cleanTeamId)
            .limit(1);
        if (rows.isNotEmpty) {
          return Map<String, dynamic>.from(rows.first);
        }
      } catch (_) {}
    }
    return null;
  }

  /// Helper: deletes or updates matching rows in `team_join_requests` without chained `.or()` filters.
  Future<bool> _clearJoinRequestRows({
    required String teamId,
    required String userId,
    required String finalStatus,
  }) async {
    final cleanTeamId = teamId.trim();
    final cleanUserId = userId.trim();
    final teamUuid = SupabaseService.toUuid(cleanTeamId);
    final userUuid = SupabaseService.toUuid(cleanUserId);

    final teamCandidates = <String>[
      isValidUuid(cleanTeamId) ? cleanTeamId : teamUuid,
      if (!isValidUuid(cleanTeamId) && cleanTeamId != teamUuid) cleanTeamId,
    ];
    final userCandidates = <String>[
      isValidUuid(cleanUserId) ? cleanUserId : userUuid,
      if (!isValidUuid(cleanUserId) && cleanUserId != userUuid) cleanUserId,
    ];

    bool anySucceeded = false;
    for (final tId in teamCandidates) {
      for (final uId in userCandidates) {
        bool deletedOk = false;
        try {
          await SupabaseService.client
              .from("team_join_requests")
              .delete()
              .eq("team_id", tId)
              .eq("user_id", uId);
          deletedOk = true;
          anySucceeded = true;
        } catch (e) {
          debugPrint(
              "[TeamService] team_join_requests delete notice ($tId / $uId): $e");
        }

        // If DELETE was blocked (e.g. RLS allows UPDATE but not DELETE), mark row status cleanly.
        if (!deletedOk) {
          try {
            await SupabaseService.client
                .from("team_join_requests")
                .update({"status": finalStatus})
                .eq("team_id", tId)
                .eq("user_id", uId);
            anySucceeded = true;
          } catch (e) {
            debugPrint(
                "[TeamService] team_join_requests status update notice ($tId / $uId): $e");
          }
        }
      }
    }
    return anySucceeded;
  }

  /// Accept join request (enforces max 4 members per team)
  Future<bool> acceptJoinRequest({
    required String teamId,
    required String userId,
    String? userName,
  }) async {
    lastJoinRequestError = null;
    final cleanTeamId = teamId.trim();
    final cleanUserId = userId.trim();
    if (cleanTeamId.isEmpty || cleanUserId.isEmpty) {
      lastJoinRequestError = "Invalid team or player ID.";
      return false;
    }

    try {
      final currentTeam = await getTeam(cleanTeamId);
      if (currentTeam != null &&
          currentTeam.memberCount >= maxTeamMembers &&
          !currentTeam.isMember(cleanUserId)) {
        lastJoinRequestError =
            "Team is already at maximum capacity ($maxTeamMembers/$maxTeamMembers members).";
        debugPrint(
            "[TeamService] acceptJoinRequest blocked: Team is full ($maxTeamMembers/$maxTeamMembers)");
        return false;
      }

      final teamUuid = SupabaseService.toUuid(cleanTeamId);
      final userUuid = SupabaseService.toUuid(cleanUserId);
      final targetTeamKey = isValidUuid(cleanTeamId) ? cleanTeamId : teamUuid;
      final targetUserKey = isValidUuid(cleanUserId) ? cleanUserId : userUuid;
      final nowIso = DateTime.now().toIso8601String();

      // 1. Ensure user is added to team_members table
      bool memberRowReady = false;
      String? memberInsertError;
      try {
        final existingMember = await SupabaseService.client
            .from("team_members")
            .select("user_id")
            .eq("team_id", targetTeamKey)
            .eq("user_id", targetUserKey)
            .maybeSingle();

        if (existingMember != null) {
          memberRowReady = true;
        } else {
          try {
            await SupabaseService.client.from("team_members").insert({
              "team_id": targetTeamKey,
              "user_id": targetUserKey,
              "role": "member",
              "joined_at": nowIso,
            });
            memberRowReady = true;
          } catch (e1) {
            final msg1 = e1.toString().toLowerCase();
            if (msg1.contains("23505") || msg1.contains("duplicate")) {
              memberRowReady = true;
            } else {
              // Retry minimal payload in case joined_at or role column differs
              try {
                await SupabaseService.client.from("team_members").insert({
                  "team_id": targetTeamKey,
                  "user_id": targetUserKey,
                  "role": "member",
                });
                memberRowReady = true;
              } catch (e2) {
                final msg2 = e2.toString().toLowerCase();
                if (msg2.contains("23505") || msg2.contains("duplicate")) {
                  memberRowReady = true;
                } else {
                  memberInsertError = e2.toString();
                  debugPrint(
                      "[TeamService] acceptJoinRequest team_members insert error: $e2");
                }
              }
            }
          }
        }
      } catch (e) {
        memberInsertError = e.toString();
        debugPrint("[TeamService] acceptJoinRequest team_members error: $e");
      }

      // 2. Delete or mark accepted in team_join_requests
      final requestCleared = await _clearJoinRequestRows(
        teamId: cleanTeamId,
        userId: cleanUserId,
        finalStatus: "accepted",
      );

      // 3. Sync teams table columns (pending_join_requests + members)
      String teamName = currentTeam?.name ?? "Team";
      bool teamRowUpdated = false;
      try {
        final teamRow = await _fetchRawTeamRow(cleanTeamId);
        if (teamRow != null) {
          final matchedRowId = (teamRow["id"] ?? targetTeamKey).toString().trim();
          teamName = (teamRow["name"] ?? teamName).toString();
          final updates = <String, dynamic>{};

          if (teamRow.containsKey("pending_join_requests")) {
            final pendingList = List<String>.from(
              (teamRow["pending_join_requests"] as List? ?? [])
                  .map((e) => e.toString()),
            )..removeWhere(
                (id) => _matchesUserId(id, cleanUserId, userUuid),
              );
            updates["pending_join_requests"] = pendingList;
          }

          if (teamRow.containsKey("members")) {
            final membersList = List<String>.from(
              (teamRow["members"] as List? ?? []).map((e) => e.toString()),
            );
            final alreadyInList = membersList
                .any((id) => _matchesUserId(id, cleanUserId, userUuid));
            if (!alreadyInList && membersList.length < maxTeamMembers) {
              membersList.add(targetUserKey);
            }
            updates["members"] = membersList.length > maxTeamMembers
                ? membersList.sublist(0, maxTeamMembers)
                : membersList;
          }

          if (updates.isNotEmpty) {
            await SupabaseService.client
                .from("teams")
                .update(updates)
                .eq("id", matchedRowId);
            teamRowUpdated = true;
          }
        }
      } catch (e) {
        debugPrint("[TeamService] acceptJoinRequest teams sync error: $e");
      }

      if (!memberRowReady && !teamRowUpdated) {
        lastJoinRequestError = (memberInsertError != null &&
                memberInsertError.toLowerCase().contains("policy"))
            ? "Permission denied while adding member to team."
            : "Could not add player to team. Please try again.";
        return false;
      }

      if (!requestCleared && !teamRowUpdated) {
        lastJoinRequestError =
            "Added member, but could not clear the pending request.";
      }

      // 4. Invalidate team & user caches immediately so UI refreshes with fresh data
      invalidateTeamCache(cleanTeamId, userId: cleanUserId);
      _userTeamsCache.clear();

      // 5. Notify accepted player (non-blocking)
      try {
        await SupabaseService.client.from("notifications").insert({
          "user_id": SupabaseService.toUuid(targetUserKey),
          "type": "team_join_accepted",
          "title": "Team Request Accepted! 🎉",
          "body": "You are now a member of $teamName.",
          "is_read": false,
          "is_seen": false,
          "priority": "normal",
          "data": {"team_id": targetTeamKey},
          "created_at": nowIso,
        });
      } catch (_) {}

      return true;
    } catch (e) {
      lastJoinRequestError = "Failed to accept join request. Please try again.";
      debugPrint("[TeamService] acceptJoinRequest error: $e");
      return false;
    }
  }

  /// Reject join request
  Future<bool> rejectJoinRequest({
    required String teamId,
    required String userId,
  }) async {
    lastJoinRequestError = null;
    final cleanTeamId = teamId.trim();
    final cleanUserId = userId.trim();
    if (cleanTeamId.isEmpty || cleanUserId.isEmpty) {
      lastJoinRequestError = "Invalid team or player ID.";
      return false;
    }

    try {
      final userUuid = SupabaseService.toUuid(cleanUserId);

      // 1. Delete or mark rejected in team_join_requests
      final requestCleared = await _clearJoinRequestRows(
        teamId: cleanTeamId,
        userId: cleanUserId,
        finalStatus: "rejected",
      );

      // 2. Also remove from teams.pending_join_requests if column exists
      bool teamRowUpdated = false;
      bool hasPendingColumn = false;
      try {
        final teamRow = await _fetchRawTeamRow(cleanTeamId);
        if (teamRow != null && teamRow.containsKey("pending_join_requests")) {
          hasPendingColumn = true;
          final matchedRowId =
              (teamRow["id"] ?? SupabaseService.toUuid(cleanTeamId))
                  .toString()
                  .trim();
          final pendingList = List<String>.from(
            (teamRow["pending_join_requests"] as List? ?? [])
                .map((e) => e.toString()),
          )..removeWhere(
              (id) => _matchesUserId(id, cleanUserId, userUuid),
            );
          await SupabaseService.client
              .from("teams")
              .update({"pending_join_requests": pendingList})
              .eq("id", matchedRowId);
          teamRowUpdated = true;
        }
      } catch (e) {
        debugPrint("[TeamService] rejectJoinRequest teams sync error: $e");
      }

      if (!requestCleared && (!hasPendingColumn || !teamRowUpdated)) {
        lastJoinRequestError =
            "Could not reject this request. Please check your permissions and try again.";
        return false;
      }

      invalidateTeamCache(cleanTeamId, userId: cleanUserId);
      return true;
    } catch (e) {
      lastJoinRequestError = "Failed to reject join request. Please try again.";
      debugPrint("[TeamService] rejectJoinRequest error: $e");
      return false;
    }
  }

  /// Cancel join request (called by requesting user)
  Future<bool> cancelJoinRequest({
    required String teamId,
    required String userId,
  }) async {
    return rejectJoinRequest(teamId: teamId, userId: userId);
  }

  /// Leave team (called by team member)
  Future<bool> leaveTeam({
    required String teamId,
    required String userId,
  }) async {
    if (teamId.isEmpty || userId.isEmpty) return false;
    try {
      final teamUuid = SupabaseService.toUuid(teamId);
      final userUuid = SupabaseService.toUuid(userId);

      await SupabaseService.client
          .from("team_members")
          .delete()
          .or("team_id.eq.$teamUuid,team_id.eq.$teamId")
          .or("user_id.eq.$userUuid,user_id.eq.$userId");

      try {
        final teamRow = await SupabaseService.client
            .from("teams")
            .select()
            .or("id.eq.$teamUuid,id.eq.$teamId")
            .maybeSingle();
        if (teamRow != null && teamRow.containsKey("members")) {
          final membersList = List<String>.from(
            (teamRow["members"] as List? ?? []).map((e) => e.toString()),
          )..removeWhere((id) => id == userUuid || id == userId);
          await SupabaseService.client
              .from("teams")
              .update({"members": membersList})
              .or("id.eq.$teamUuid,id.eq.$teamId");
        }
      } catch (_) {}

      return true;
    } catch (e) {
      debugPrint("[TeamService] leaveTeam error: $e");
      return false;
    }
  }

  static const String _awardedTournamentWinnersPrefsKey =
      'awarded_tournament_winners_v1';
  static final Set<String> _awardedTournamentWinnerKeys = <String>{};
  static bool _awardedTournamentWinnersLoaded = false;

  static Future<void> _loadAwardedTournamentWinnersIfNeeded() async {
    if (_awardedTournamentWinnersLoaded) return;
    _awardedTournamentWinnersLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_awardedTournamentWinnersPrefsKey);
      if (list != null) {
        _awardedTournamentWinnerKeys.addAll(
          list.map((e) => e.trim().toLowerCase()).where((e) => e.isNotEmpty),
        );
      }
    } catch (_) {}
  }

  static Future<bool> _isTournamentWinnerAlreadyAwarded(
    String tournamentId,
    String teamUuid,
  ) async {
    await _loadAwardedTournamentWinnersIfNeeded();
    await SupabaseService.ensurePersistentClaimStateLoaded();
    final String cleanTId =
        SupabaseService.extractTournamentIdFromKey(tournamentId).toLowerCase();
    final String cleanTeam = teamUuid.trim().toLowerCase();
    if (cleanTId.isEmpty) return false;
    if (_awardedTournamentWinnerKeys.contains(cleanTId) ||
        (cleanTeam.isNotEmpty &&
            _awardedTournamentWinnerKeys.contains('$cleanTId|$cleanTeam'))) {
      return true;
    }
    final String targetBaseWk = 'tourn_$cleanTId';
    for (final c in SupabaseService.cachedRewardClaims) {
      final String cWk = (c['week_key'] ?? '').toString().trim();
      if (!cWk.toLowerCase().startsWith('tourn_')) continue;
      if (cWk.toLowerCase().startsWith('tourn_proof_') ||
          (c['player_uid'] ?? '').toString().trim().toUpperCase() ==
              'WIN_PROOF') {
        continue;
      }
      final String cBase = normalizeBaseTournamentWeekKey(cWk).toLowerCase();
      if (cBase == targetBaseWk) {
        return true;
      }
    }
    return false;
  }

  static Future<void> _markTournamentWinnerAwarded(
    String tournamentId,
    String teamUuid,
  ) async {
    await _loadAwardedTournamentWinnersIfNeeded();
    final String cleanTId =
        SupabaseService.extractTournamentIdFromKey(tournamentId).toLowerCase();
    final String cleanTeam = teamUuid.trim().toLowerCase();
    if (cleanTId.isEmpty) return;
    _awardedTournamentWinnerKeys.add(cleanTId);
    if (cleanTeam.isNotEmpty) {
      _awardedTournamentWinnerKeys.add('$cleanTId|$cleanTeam');
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _awardedTournamentWinnersPrefsKey,
        _awardedTournamentWinnerKeys.toList(),
      );
    } catch (_) {}
  }

  /// 🏆 Award Tournament Winner:
  /// 1. Updates team: wins + 1, points + 25 (strictly idempotent per tournamentId)
  /// 2. Updates team_rankings for Top 100 Leaderboard: wins + 1, points + 25
  /// 3. Safely queries leader + all team_members
  /// 4. Splits prize pool equally among all members
  /// 5. Logs to active_matches / match history & notifications (once only per tournament)
  Future<bool> awardTournamentWinner({
    required String tournamentId,
    required String teamId,
    required int prizePool,
    String tournamentTitle = 'Tournament',
    String? gameName,
  }) async {
    try {
      debugPrint('[TeamService] awardTournamentWinner: tournament=$tournamentId, team=$teamId, prize=$prizePool, game=$gameName');
      await _loadAwardedTournamentWinnersIfNeeded();
      await SupabaseService.fetchTournamentClaimLocks(forceRefresh: false);

      final String cleanTournamentId =
          SupabaseService.extractTournamentIdFromKey(tournamentId).trim();
      final String tournIdLower = cleanTournamentId.toLowerCase();
      final teamUuid = SupabaseService.toUuid(teamId);
      final String teamUuidLower = teamUuid.toLowerCase();
      final String matchRecordUuid =
          SupabaseService.toUuid('tourn_${cleanTournamentId}_$teamUuid');
      final String matchHistoryUuid =
          SupabaseService.toUuid('tourn_win_${cleanTournamentId}_$teamUuid');

      // 0. Check idempotency: determine whether this specific tournament victory was already awarded
      bool alreadyAwarded = _awardedTournamentWinnerKeys.contains(tournIdLower) ||
          _awardedTournamentWinnerKeys.contains('$tournIdLower|$teamUuidLower');

      if (!alreadyAwarded && cleanTournamentId.isNotEmpty) {
        final String targetBaseWk = 'tourn_$tournIdLower';
        for (final c in SupabaseService.cachedRewardClaims) {
          final String cWk = (c['week_key'] ?? '').toString().trim();
          if (!cWk.toLowerCase().startsWith('tourn_')) continue;
          if (cWk.toLowerCase().startsWith('tourn_proof_') ||
              (c['player_uid'] ?? '').toString().trim().toUpperCase() ==
                  'WIN_PROOF') {
            continue;
          }
          final String cBase = normalizeBaseTournamentWeekKey(cWk).toLowerCase();
          if (cBase == targetBaseWk) {
            alreadyAwarded = true;
            break;
          }
        }
      }

      if (!alreadyAwarded && cleanTournamentId.isNotEmpty) {
        try {
          final existingMatch = await SupabaseService.client
              .from('active_matches')
              .select('id')
              .inFilter('id', [matchRecordUuid, matchHistoryUuid])
              .limit(1);
          if (existingMatch.isNotEmpty) {
            alreadyAwarded = true;
          }
        } catch (_) {}
      }

      if (!alreadyAwarded && cleanTournamentId.isNotEmpty) {
        try {
          final existingProofLog = await SupabaseService.client
              .from('proof_history')
              .select('id')
              .eq('tournament_id', cleanTournamentId)
              .eq('status', 'approved')
              .limit(1);
          if (existingProofLog.isNotEmpty) {
            alreadyAwarded = true;
          }
        } catch (_) {}
      }

      // 1. Fetch team info & tournament game info
      Map<String, dynamic>? teamRow;
      try {
        teamRow = await SupabaseService.client
            .from('teams')
            .select()
            .or('id.eq.$teamUuid,id.eq.$teamId')
            .maybeSingle();
      } catch (e) {
        debugPrint('[TeamService] fetch team error: $e');
      }

      Map<String, dynamic>? tournRow;
      if (cleanTournamentId.isNotEmpty) {
        try {
          tournRow = await SupabaseService.client
              .from('tournaments')
              .select()
              .eq('id', cleanTournamentId)
              .maybeSingle();
        } catch (_) {}
      }

      final cachedTeam = getCachedTeam(teamId);
      final teamName = teamRow?['name']?.toString() ?? cachedTeam?.name ?? 'Winning Team';
      final leaderId =
          (teamRow?['leader_id'] ?? teamRow?['leaderId'] ?? cachedTeam?.leaderId ?? '').toString();
      final String teamRawGame =
          (teamRow?['game'] ?? cachedTeam?.game ?? '').toString().trim();
      String tournNorm = '';
      for (final candidate in [
        tournRow?['game'],
        tournRow?['game_mode'],
        tournRow?['game_name'],
        tournRow?['tournament_game'],
        tournRow?['title'],
        tournamentTitle,
        gameName,
      ]) {
        final norm = normalizeGame((candidate ?? '').toString(), allowEmpty: true);
        if (norm == 'pubg') {
          tournNorm = 'pubg';
          break;
        }
        if (tournNorm.isEmpty && norm.isNotEmpty) {
          tournNorm = norm;
        }
      }
      // Resolve authoritative game: the tournament's own game ALWAYS takes priority over the team's default game
      final String teamNorm = normalizeGame(teamRawGame, allowEmpty: true);
      final String resolvedNormGame = tournNorm.isNotEmpty
          ? tournNorm
          : (teamNorm.isNotEmpty ? teamNorm : 'free_fire');
      final String game =
          resolvedNormGame == 'pubg' ? 'PUBG Mobile' : 'Free Fire';
      final avatar = (teamRow?['logo_url'] ?? teamRow?['avatar'] ?? '').toString();
      final bool isSoloMatch = isSoloTournament(tournRow);
      final currentWins = (teamRow?['wins'] as num?)?.toInt() ?? 0;
      final currentPoints = (teamRow?['points'] as num?)?.toInt() ?? (currentWins * 25);
      final currentLosses = (teamRow?['losses'] as num?)?.toInt() ?? 0;
      final currentDraws = (teamRow?['draws'] as num?)?.toInt() ?? 0;

      // Solo tournaments NEVER award team leaderboard points (+25 Pts) or team wins.
      final int newWins = isSoloMatch
          ? currentWins
          : (alreadyAwarded
              ? (currentWins > 0 ? currentWins : 1)
              : (currentWins + 1));
      final int newPoints = isSoloMatch
          ? currentPoints
          : (alreadyAwarded
              ? (currentPoints >= newWins * 25 ? currentPoints : newWins * 25)
              : (currentPoints + tournamentWinPointsAward));
      final int totalMatches = newWins + currentLosses + currentDraws;
      final nowIso = DateTime.now().toUtc().toIso8601String();

      await _markTournamentWinnerAwarded(cleanTournamentId, teamUuid);

      // 2. Update teams table & team_rankings ONLY for Team/Squad formats (never Solo)
      if (!isSoloMatch &&
          (!alreadyAwarded || newWins != currentWins || newPoints != currentPoints)) {
        try {
          await SupabaseService.client.from('teams').update({
            'wins': newWins,
            'points': newPoints,
          }).or('id.eq.$teamUuid,id.eq.$teamId');
        } catch (e) {
          debugPrint('[TeamService] Error updating teams wins/points: $e');
        }

        // 3. Update team_rankings table (for Top 100 Leaderboard if table exists)
        try {
          await SupabaseService.client.from('team_rankings').upsert({
            'team_id': teamUuid,
            'teamId': teamUuid,
            'team_name': teamName,
            'teamName': teamName,
            'leader_id': leaderId,
            'leaderId': leaderId,
            'avatar': avatar,
            'game': game,
            'wins': newWins,
            'losses': currentLosses,
            'draws': currentDraws,
            'total_matches': totalMatches,
            'totalMatches': totalMatches,
            'points': newPoints,
            'updated_at': nowIso,
            'updatedAt': nowIso,
          });
        } catch (e) {
          debugPrint('[TeamService] Note: team_rankings table update: $e');
        }
      }

      // Update cached team entry & invalidate leaderboard caches for Team/Squad wins
      if (!isSoloMatch) {
        if (cachedTeam != null) {
          _storeTeamCache(cachedTeam.copyWith(wins: newWins, points: newPoints, game: game));
        }
        invalidateWeeklyCaches();
      }

      // 4. Gather all team member IDs (Leader + team_members table + teams.members column + cache, capped to maxTeamMembers = 4)
      final List<String> memberIds = [];
      void addMemberId(String rawId) {
        final clean = rawId.trim();
        if (clean.isEmpty) return;
        final cleanUuid = SupabaseService.toUuid(clean).toLowerCase();
        final alreadyIn = memberIds.any(
          (existing) =>
              existing.toLowerCase() == clean.toLowerCase() ||
              SupabaseService.toUuid(existing).toLowerCase() == cleanUuid,
        );
        if (!alreadyIn && memberIds.length < maxTeamMembers) {
          memberIds.add(clean);
        }
      }

      if (leaderId.isNotEmpty) {
        addMemberId(leaderId);
      }
      final rawTeamMembersList = teamRow?['members'];
      if (rawTeamMembersList is List) {
        for (final m in rawTeamMembersList) {
          addMemberId(m?.toString() ?? '');
        }
      }
      if (cachedTeam != null) {
        addMemberId(cachedTeam.leaderId);
        for (final m in cachedTeam.members) {
          addMemberId(m);
        }
      }
      try {
        final memberRows = await SupabaseService.client
            .from('team_members')
            .select('user_id')
            .or('team_id.eq.$teamUuid,team_id.eq.$teamId');
        for (final m in memberRows) {
          addMemberId((m['user_id'] ?? '').toString());
        }
      } catch (e) {
        debugPrint('[TeamService] Error fetching member IDs: $e');
      }

      if (memberIds.isEmpty && leaderId.isNotEmpty) {
        addMemberId(leaderId);
      }

      // 5. Mode-aware Tournament Win Reward Handling:
      // - Weekly Reward Tournament: Provision 1,500 PKR scale UC / Diamonds claim records + notification.
      // - Regular / Daily Tournament: NEVER create reward_claims or PKR/UC/Diamonds claim prompts;
      //   award +25 Leaderboard Points (and optional configured G-Coins only).
      if (memberIds.isNotEmpty) {
        final bool isWeeklyReward = isWeeklyRewardTournament(tournRow);
        final int regularGCoinsReward =
            isWeeklyReward ? 0 : parseRegularTournamentGCoinsReward(tournRow);
        final int memberCount = memberIds.length.clamp(1, maxTeamMembers);
        final String teamTag = (teamRow?['tag'] ?? '').toString().trim();

        // Remove any temporary win-proof backup row ('tourn_proof_<tournamentId>') from public.reward_claims
        // so it is never treated as a delivered reward claim or blocks UNIQUE(user_id, game_name).
        if (cleanTournamentId.isNotEmpty) {
          try {
            await SupabaseService.client
                .from('reward_claims')
                .delete()
                .eq('week_key', 'tourn_proof_$cleanTournamentId');
          } catch (_) {}
        }

        if (isWeeklyReward) {
          final String memberRewardLabel = getTournamentUcDiamondsMemberShareLabel(
            game,
            memberCount: memberCount,
            scaleBasis: tournamentWinRewardScaleBasis,
          );
          final String poolRewardLabel = getTournamentUcDiamondsPoolLabel(
            game,
            rawScaleOrPool: tournamentWinRewardScaleBasis,
          );

          await ensurePersistentUnclaimedTournamentRewardRecords(
            tournamentId: tournamentId,
            tournamentTitle: tournamentTitle,
            teamId: teamUuid,
            teamName: teamName,
            teamTag: teamTag,
            gameName: game,
            memberIds: memberIds,
            tournamentRow: tournRow,
          );

          // Send win notification ONLY to winning team and lost notification to other participating teams
          if (!alreadyAwarded) {
            await notifyTournamentWinAndLoss(
              tournamentId: tournamentId,
              winningTeamId: teamId,
              winningTeamName: teamName,
              tournamentTitle: tournamentTitle,
              gameName: game,
              isApproved: true,
              isWeeklyReward: true,
              isSoloMatch: isSoloMatch,
              knownWinningMemberIds: memberIds,
              memberRewardLabel: memberRewardLabel,
              poolRewardLabel: poolRewardLabel,
            );
          }
        } else {
          // Regular / Daily Tournament: NO PKR/Diamonds/UC reward claims!
          // Credit optional G-Coins reward (if admin configured G-Coins on this regular match) once only.
          final int perMemberCoins = (!alreadyAwarded && regularGCoinsReward > 0)
              ? (regularGCoinsReward / memberCount).floor()
              : 0;
          if (perMemberCoins > 0) {
            for (final uid in memberIds) {
              try {
                await CoinWalletService.updateCoins(
                  userId: uid,
                  amount: perMemberCoins,
                  type: 'tournament_reward',
                  title: 'Tournament Win: $tournamentTitle',
                  description:
                      'Regular / Daily Tournament victory reward (+$perMemberCoins G-Coins): $tournamentTitle',
                  roomId: tournamentId,
                  teamId: teamId,
                  gameName: game,
                );
              } catch (_) {}
            }
          }

          if (!alreadyAwarded) {
            await notifyTournamentWinAndLoss(
              tournamentId: tournamentId,
              winningTeamId: teamId,
              winningTeamName: teamName,
              tournamentTitle: tournamentTitle,
              gameName: game,
              isApproved: true,
              isWeeklyReward: false,
              isSoloMatch: isSoloMatch,
              knownWinningMemberIds: memberIds,
              perMemberCoins: perMemberCoins,
            );
          }
        }

        // 5b. Post-Approval Direct Payout Collection Flow:
        // Provision a `pending_details` payout request & send an in-app payout
        // notification to EVERY member of the approved winning team.
        try {
          final int resolvedPayoutPoolPkr = TournamentPayoutService.parsePrizePoolPkr(
            tournRow?['prize_pool'],
            fallback: prizePool > 0
                ? prizePool
                : (isWeeklyReward ? weeklyRewardPoolPkr : 0),
          );
          final String fullTeamDisplayName =
              teamTag.isNotEmpty ? '$teamName [$teamTag]' : teamName;
          await TournamentPayoutService.provisionWinningTeamPayouts(
            tournamentId: cleanTournamentId.isNotEmpty ? cleanTournamentId : tournamentId,
            tournamentTitle:
                (tournRow?['title'] ?? tournamentTitle).toString().trim(),
            gameName: game,
            teamId: teamUuid,
            teamName: fullTeamDisplayName,
            memberIds: memberIds,
            totalPrizePoolPkr: resolvedPayoutPoolPkr,
          );
        } catch (payoutErr) {
          debugPrint('[TeamService] Direct payout provisioning warning: $payoutErr');
        }
      }

      // 6. Record victory in active_matches so it displays under Match & Tournament History
      try {
        await SupabaseService.client.from('active_matches').upsert({
          'id': matchRecordUuid,
          'team1_id': teamUuid,
          'team2_id': teamUuid,
          'winner_team_id': teamUuid,
          'status': 'completed',
          'result': 'win',
          'admin_note': '🏆 Tournament: $tournamentTitle',
          'start_time': nowIso,
          'ended_at': nowIso,
          'created_at': nowIso,
        });
      } catch (e) {
        debugPrint('[TeamService] Error inserting match history: $e');
      }

      // 7. Update tournament record universally with winner team name & completed status
      final tournamentUpdatePayload = {
        'status': 'completed',
        'proof_status': 'approved',
        'winner_team_id': teamId,
        'winner_team_name': teamName,
        'proof_team_name': teamName,
      };

      try {
        await SupabaseService.client
            .from('tournaments')
            .update(tournamentUpdatePayload)
            .eq('id', tournamentId);
      } catch (_) {
        try {
          await SupabaseService.client
              .from('tournaments')
              .update(tournamentUpdatePayload)
              .eq('id', SupabaseService.toUuid(tournamentId));
        } catch (_) {}
      }

      // 8. Log proof history (only on first award)
      if (!alreadyAwarded) {
        try {
          await SupabaseService.logProofHistory(
            username: teamName,
            proofType: 'Tournament Victory: $tournamentTitle',
            status: 'approved',
            adminName: 'Admin',
            tournamentId: tournamentId,
          );
        } catch (_) {}
      }

      return true;
    } catch (e) {
      debugPrint('[TeamService] awardTournamentWinner error: $e');
      return false;
    }
  }

  /// Credits +1 win and +25 Team Leaderboard Points strictly for non-Solo
  /// Team/Squad tournaments settled via Admin Result Settlement, without
  /// touching legacy UC/Diamonds claim flows. Idempotent per tournament + team.
  Future<void> awardTeamLeaderboardWinPointsOnly({
    required String tournamentId,
    required String teamId,
    Map<String, dynamic>? tournamentRow,
    String tournamentTitle = 'Tournament',
    String? gameName,
  }) async {
    final String cleanTournamentId =
        SupabaseService.extractTournamentIdFromKey(tournamentId).trim();
    final String cleanTeamId = teamId.trim();
    if (cleanTournamentId.isEmpty || cleanTeamId.isEmpty) return;

    Map<String, dynamic>? tournRow = tournamentRow;
    if (tournRow == null) {
      try {
        tournRow = await SupabaseService.client
            .from('tournaments')
            .select()
            .eq('id', cleanTournamentId)
            .maybeSingle();
      } catch (_) {}
    }

    // Strictly skip team leaderboard points for Solo / single-player formats
    if (isSoloTournament(tournRow)) return;

    final String teamUuid = SupabaseService.toUuid(cleanTeamId);
    final String tournIdLower = cleanTournamentId.toLowerCase();
    final String teamUuidLower = teamUuid.toLowerCase();
    final bool alreadyAwarded =
        _awardedTournamentWinnerKeys.contains(tournIdLower) ||
            _awardedTournamentWinnerKeys
                .contains('$tournIdLower|$teamUuidLower');
    if (alreadyAwarded) return;

    try {
      final teamRow = await SupabaseService.client
          .from('teams')
          .select()
          .or('id.eq.$teamUuid,id.eq.$cleanTeamId')
          .maybeSingle();
      final cachedTeam = getCachedTeam(cleanTeamId);
      final String teamName =
          teamRow?['name']?.toString() ?? cachedTeam?.name ?? 'Winning Team';
      final String leaderId = (teamRow?['leader_id'] ??
              teamRow?['leaderId'] ??
              cachedTeam?.leaderId ??
              '')
          .toString();
      final String rawGame = (tournRow?['game_name'] ??
              tournRow?['game'] ??
              gameName ??
              teamRow?['game'] ??
              'Free Fire')
          .toString();
      final String normGame = normalizeGame(rawGame, allowEmpty: true);
      final String game = normGame == 'pubg' ? 'PUBG Mobile' : 'Free Fire';
      final String avatar =
          (teamRow?['logo_url'] ?? teamRow?['avatar'] ?? '').toString();

      final int currentWins = (teamRow?['wins'] as num?)?.toInt() ?? 0;
      final int currentPoints =
          (teamRow?['points'] as num?)?.toInt() ?? (currentWins * 25);
      final int currentLosses = (teamRow?['losses'] as num?)?.toInt() ?? 0;
      final int currentDraws = (teamRow?['draws'] as num?)?.toInt() ?? 0;
      final int newWins = currentWins + 1;
      final int newPoints = currentPoints + tournamentWinPointsAward;
      final int totalMatches = newWins + currentLosses + currentDraws;
      final String nowIso = DateTime.now().toUtc().toIso8601String();

      await _markTournamentWinnerAwarded(cleanTournamentId, teamUuid);

      try {
        await SupabaseService.client.from('teams').update({
          'wins': newWins,
          'points': newPoints,
        }).or('id.eq.$teamUuid,id.eq.$cleanTeamId');
      } catch (e) {
        debugPrint('[TeamService] settlement teams points error: $e');
      }

      try {
        await SupabaseService.client.from('team_rankings').upsert({
          'team_id': teamUuid,
          'teamId': teamUuid,
          'team_name': teamName,
          'teamName': teamName,
          'leader_id': leaderId,
          'leaderId': leaderId,
          'avatar': avatar,
          'game': game,
          'wins': newWins,
          'losses': currentLosses,
          'draws': currentDraws,
          'total_matches': totalMatches,
          'totalMatches': totalMatches,
          'points': newPoints,
          'updated_at': nowIso,
          'updatedAt': nowIso,
        });
      } catch (e) {
        debugPrint('[TeamService] settlement team_rankings note: $e');
      }

      if (cachedTeam != null) {
        _storeTeamCache(
          cachedTeam.copyWith(wins: newWins, points: newPoints, game: game),
        );
      }
      invalidateWeeklyCaches();
    } catch (e) {
      debugPrint('[TeamService] awardTeamLeaderboardWinPointsOnly error: $e');
    }
  }

  static final Set<String> _sentTournamentResultNotificationKeys = <String>{};

  /// Sends a "won" notification strictly to the winning team's members and a
  /// "lost" notification strictly to all other participating teams in the
  /// tournament (`tournament_registrations`). Never sends "won" to non-winning
  /// teams and never sends "lost" to winning team members.
  Future<void> notifyTournamentWinAndLoss({
    required String tournamentId,
    required String winningTeamId,
    required String winningTeamName,
    required String tournamentTitle,
    required String gameName,
    required bool isApproved,
    bool isWeeklyReward = false,
    bool isSoloMatch = false,
    List<String>? knownWinningMemberIds,
    List<Map<String, dynamic>>? knownRegistrations,
    String? memberRewardLabel,
    String? poolRewardLabel,
    int perMemberCoins = 0,
  }) async {
    final String cleanTournamentId = tournamentId.trim();
    final String cleanWinningTeamId = winningTeamId.trim();
    if (cleanTournamentId.isEmpty || cleanWinningTeamId.isEmpty) return;

    final String winUuid = SupabaseService.toUuid(cleanWinningTeamId);
    final String winIdLower = cleanWinningTeamId.toLowerCase();
    final String winUuidLower = winUuid.toLowerCase();
    final String cleanWinName =
        winningTeamName.trim().isNotEmpty ? winningTeamName.trim() : 'Winning Team';
    final String cleanTitle =
        tournamentTitle.trim().isNotEmpty ? tournamentTitle.trim() : 'Tournament';
    final String stageKey = isApproved ? 'approved' : 'proof_uploaded';

    // 1. Resolve ONLY the winning team's members (strictly scoped to winningTeamId).
    final List<String> winnerMembers = <String>[];
    final Set<String> winnerUuidSet = <String>{};

    void addWinnerMember(String rawId) {
      final clean = rawId.trim();
      if (clean.isEmpty) return;
      final cleanUuid = SupabaseService.toUuid(clean).toLowerCase();
      if (winnerUuidSet.contains(clean.toLowerCase()) ||
          winnerUuidSet.contains(cleanUuid)) {
        return;
      }
      winnerUuidSet.add(clean.toLowerCase());
      winnerUuidSet.add(cleanUuid);
      winnerMembers.add(clean);
    }

    if (knownWinningMemberIds != null) {
      for (final uid in knownWinningMemberIds) {
        addWinnerMember(uid);
      }
    }

    final cachedWinTeam = getCachedTeam(cleanWinningTeamId);
    if (cachedWinTeam != null) {
      addWinnerMember(cachedWinTeam.leaderId);
      for (final m in cachedWinTeam.members) {
        addWinnerMember(m);
      }
    }

    if (winnerMembers.isEmpty) {
      try {
        final tRow = await SupabaseService.client
            .from('teams')
            .select('id, leader_id, members')
            .or('id.eq.$winUuid,id.eq.$cleanWinningTeamId')
            .maybeSingle();
        if (tRow != null) {
          addWinnerMember((tRow['leader_id'] ?? '').toString());
          if (tRow['members'] is List) {
            for (final m in (tRow['members'] as List)) {
              addWinnerMember(m?.toString() ?? '');
            }
          }
        }
      } catch (_) {}
      try {
        final mRows = await SupabaseService.client
            .from('team_members')
            .select('user_id')
            .or('team_id.eq.$winUuid,team_id.eq.$cleanWinningTeamId');
        for (final r in mRows) {
          addWinnerMember((r['user_id'] ?? '').toString());
        }
      } catch (_) {}
    }

    // 2. Resolve ALL OTHER participating teams from tournament_registrations.
    final List<Map<String, dynamic>> regRows = <Map<String, dynamic>>[];
    if (knownRegistrations != null && knownRegistrations.isNotEmpty) {
      for (final r in knownRegistrations) {
        regRows.add(Map<String, dynamic>.from(r));
      }
    }
    try {
      final fetchedRegs = await SupabaseService.client
          .from('tournament_registrations')
          .select('team_id, team_name, leader_id, user_id, teams(id, name, leader_id, members)')
          .eq('tournament_id', cleanTournamentId);
      for (final r in fetchedRegs) {
        regRows.add(Map<String, dynamic>.from(r as Map));
      }
    } catch (_) {
      try {
        final fallbackRegs = await SupabaseService.client
            .from('tournament_registrations')
            .select('team_id, leader_id, user_id')
            .eq('tournament_id', cleanTournamentId);
        for (final r in fallbackRegs) {
          regRows.add(Map<String, dynamic>.from(r as Map));
        }
      } catch (_) {}
    }

    final Map<String, String> losingTeamNames = <String, String>{};
    final Map<String, List<String>> losingMembersByTeam = <String, List<String>>{};
    final Set<String> seenLoserUserUuids = <String>{};

    bool isWinningTeamId(String candidateId) {
      final c = candidateId.trim().toLowerCase();
      if (c.isEmpty) return false;
      final cUuid = SupabaseService.toUuid(candidateId.trim()).toLowerCase();
      return c == winIdLower || c == winUuidLower || cUuid == winUuidLower;
    }

    void addLoserMember(String teamKey, String rawUid) {
      final clean = rawUid.trim();
      if (clean.isEmpty) return;
      final cleanLower = clean.toLowerCase();
      final cleanUuid = SupabaseService.toUuid(clean).toLowerCase();
      // NEVER send a "lost" alert to anyone in the winning team!
      if (winnerUuidSet.contains(cleanLower) || winnerUuidSet.contains(cleanUuid)) {
        return;
      }
      if (seenLoserUserUuids.contains(cleanLower) ||
          seenLoserUserUuids.contains(cleanUuid)) {
        return;
      }
      seenLoserUserUuids.add(cleanLower);
      seenLoserUserUuids.add(cleanUuid);
      losingMembersByTeam.putIfAbsent(teamKey, () => <String>[]).add(clean);
    }

    final Set<String> losingTeamIdsToFetchMembers = <String>{};

    for (final reg in regRows) {
      final String rTeamId = (reg['team_id'] ?? '').toString().trim();
      if (rTeamId.isEmpty || isWinningTeamId(rTeamId)) continue;
      final String rTeamUuid = SupabaseService.toUuid(rTeamId);
      final String teamKey = rTeamUuid.toLowerCase();
      final Map? teamMap = reg['teams'] as Map?;
      final String rTeamName = (teamMap?['name'] ??
              reg['team_name'] ??
              getCachedTeam(rTeamId)?.name ??
              'Your Team')
          .toString()
          .trim();
      if (!losingTeamNames.containsKey(teamKey) || rTeamName != 'Your Team') {
        losingTeamNames[teamKey] =
            rTeamName.isNotEmpty ? rTeamName : 'Your Team';
      }

      addLoserMember(teamKey, (reg['leader_id'] ?? '').toString());
      addLoserMember(teamKey, (reg['user_id'] ?? '').toString());
      if (teamMap != null) {
        addLoserMember(teamKey, (teamMap['leader_id'] ?? '').toString());
        if (teamMap['members'] is List) {
          for (final m in (teamMap['members'] as List)) {
            addLoserMember(teamKey, m?.toString() ?? '');
          }
        }
      }
      final cachedLoser = getCachedTeam(rTeamId);
      if (cachedLoser != null) {
        addLoserMember(teamKey, cachedLoser.leaderId);
        for (final m in cachedLoser.members) {
          addLoserMember(teamKey, m);
        }
      }
      losingTeamIdsToFetchMembers.add(rTeamId);
    }

    // Fetch team_members rows for all losing teams in parallel-safe batches
    for (final loseTid in losingTeamIdsToFetchMembers) {
      final String loseUuid = SupabaseService.toUuid(loseTid);
      final String teamKey = loseUuid.toLowerCase();
      try {
        final mRows = await SupabaseService.client
            .from('team_members')
            .select('user_id')
            .or('team_id.eq.$loseUuid,team_id.eq.$loseTid');
        for (final r in mRows) {
          addLoserMember(teamKey, (r['user_id'] ?? '').toString());
        }
      } catch (_) {}
      if (!losingTeamNames.containsKey(teamKey) ||
          losingTeamNames[teamKey] == 'Your Team') {
        try {
          final tRow = await SupabaseService.client
              .from('teams')
              .select('name, leader_id, members')
              .or('id.eq.$loseUuid,id.eq.$loseTid')
              .maybeSingle();
          if (tRow != null) {
            final fetchedName = (tRow['name'] ?? '').toString().trim();
            if (fetchedName.isNotEmpty) {
              losingTeamNames[teamKey] = fetchedName;
            }
            addLoserMember(teamKey, (tRow['leader_id'] ?? '').toString());
            if (tRow['members'] is List) {
              for (final m in (tRow['members'] as List)) {
                addLoserMember(teamKey, m?.toString() ?? '');
              }
            }
          }
        } catch (_) {}
      }
    }

    final String normalizedGame = normalizeGameKey(gameName);

    // 3. Send "WON" notification ONLY to winning team/player members.
    String winTitle;
    String winBody;
    if (isApproved) {
      if (isSoloMatch) {
        if (isWeeklyReward) {
          winTitle = '🏆 Reward Tournament Champion!';
          winBody =
              'Congratulations! You won "$cleanTitle"! Direct payout has been approved.';
        } else {
          winTitle = perMemberCoins > 0
              ? '🏆 Solo Tournament Champion! (+$perMemberCoins G-Coins)'
              : '🏆 Solo Tournament Champion!';
          winBody = perMemberCoins > 0
              ? 'Congratulations! You won "$cleanTitle"! +$perMemberCoins G-Coins have been awarded.'
              : 'Congratulations! You won "$cleanTitle"!';
        }
      } else if (isWeeklyReward) {
        winTitle =
            '🏆 Reward Tournament Champion! (+$tournamentWinPointsAward Pts)';
        winBody =
            'Your squad "$cleanWinName" won "$cleanTitle"! +$tournamentWinPointsAward Points added to Leaderboard & direct payout approved.';
      } else {
        winTitle = perMemberCoins > 0
            ? '🏆 Tournament Champion! (+$tournamentWinPointsAward Pts & +$perMemberCoins G-Coins)'
            : '🏆 Tournament Champion! (+$tournamentWinPointsAward Leaderboard Pts)';
        winBody = perMemberCoins > 0
            ? 'Your squad "$cleanWinName" won "$cleanTitle"! +$tournamentWinPointsAward Leaderboard Points & +$perMemberCoins G-Coins have been awarded.'
            : 'Your squad "$cleanWinName" won "$cleanTitle"! +$tournamentWinPointsAward Leaderboard Points have been added to your Team Profile & Leaderboard.';
      }
    } else {
      winTitle = '🏆 You Won! Win Proof Uploaded';
      winBody = isSoloMatch
          ? 'You won "$cleanTitle" and uploaded win proof! Now under admin review.'
          : 'Your squad "$cleanWinName" won "$cleanTitle" and uploaded win proof! Now under admin review.';
    }

    for (final uid in winnerMembers) {
      final dedupKey = '$cleanTournamentId|$stageKey|win|${SupabaseService.toUuid(uid).toLowerCase()}';
      if (!_sentTournamentResultNotificationKeys.add(dedupKey)) continue;
      try {
        await NotificationService().sendNotification(
          userId: uid,
          type: 'tournament_result',
          title: winTitle,
          body: winBody,
          data: {
            'tournament_id': cleanTournamentId,
            'tournament_title': cleanTitle,
            'tournament_type': isWeeklyReward
                ? tournamentModeWeeklyReward
                : tournamentModeRegular,
            'is_weekly_reward': isWeeklyReward,
            'result': 'won',
            if (isApproved && !isSoloMatch)
              'points_awarded': tournamentWinPointsAward,
            if (isApproved && isWeeklyReward && memberRewardLabel != null)
              'reward_label': memberRewardLabel,
            if (isApproved && isWeeklyReward)
              'reward_scale': tournamentWinRewardScaleBasis,
            if (isApproved && !isWeeklyReward && perMemberCoins > 0)
              'coins_awarded': perMemberCoins,
            'team_id': cleanWinningTeamId,
            'team_name': cleanWinName,
            'game_name': normalizedGame,
          },
          priority: 'high',
        );
      } catch (_) {}
    }

    // 4. Send "LOST" notification ONLY to all other participating teams' members.
    for (final entry in losingMembersByTeam.entries) {
      final String teamKey = entry.key;
      final String losingTeamName = losingTeamNames[teamKey] ?? 'Your Team';
      final String lossTitle = 'Tournament Result: You Lost';
      final String lossBody = isApproved
          ? 'Your squad "$losingTeamName" lost "$cleanTitle". "$cleanWinName" won the tournament. Better luck next time!'
          : 'Your squad "$losingTeamName" lost "$cleanTitle". "$cleanWinName" won and uploaded win proof. Better luck next time!';

      for (final uid in entry.value) {
        final dedupKey =
            '$cleanTournamentId|$stageKey|loss|${SupabaseService.toUuid(uid).toLowerCase()}';
        if (!_sentTournamentResultNotificationKeys.add(dedupKey)) continue;
        try {
          await NotificationService().sendNotification(
            userId: uid,
            type: 'tournament_loss',
            title: lossTitle,
            body: lossBody,
            data: {
              'tournament_id': cleanTournamentId,
              'tournament_title': cleanTitle,
              'result': 'lost',
              'team_id': teamKey,
              'team_name': losingTeamName,
              'winner_team_id': cleanWinningTeamId,
              'winner_team_name': cleanWinName,
              'game_name': normalizedGame,
            },
            priority: 'high',
          );
        } catch (_) {}
      }
    }
  }

  /// 🏆 UNIVERSAL TOURNAMENT SYNC & REPAIR:
  /// Scans all completed tournaments across the system.
  /// Dynamically ensures EVERY winning team across the app has:
  /// 1. Wins incremented/synced for every tournament victory.
  /// 2. Points incremented by +25 points per tournament win.
  /// 3. Top 100 Leaderboard updated dynamically.
  /// 4. Completed match record logged in `active_matches` for team history.
  /// 5. Prize coins split equally among all squad members (leader + members).
  /// Works universally for ANY team and ANY user with zero hardcoding!
  static bool _tournamentsSynced = false;
  Future<void> syncAllTeamsTournamentWins({bool force = false}) async {
    if (_tournamentsSynced && !force) return;
    _tournamentsSynced = true;

    try {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      await _loadAwardedTournamentWinnersIfNeeded();

      // 1. Fetch strictly completed tournaments
      List<dynamic> completedTourns = [];
      try {
        final res = await SupabaseService.client
            .from('tournaments')
            .select()
            .eq('status', 'completed');
        if (res is List) completedTourns = res;
      } catch (_) {
        try {
          final res = await SupabaseService.client.from('tournaments').select();
          if (res is List) {
            completedTourns = res.where((t) {
              final st = (t['status'] ?? '').toString().trim().toLowerCase();
              return st == 'completed';
            }).toList();
          }
        } catch (_) {}
      }

      // 2. Group completed tournaments by winner team ID
      final Map<String, List<Map<String, dynamic>>> tournamentsByTeam = {};
      final Set<String> syncedTournamentIds = {};
      for (final t in completedTourns) {
        if (t is! Map) continue;
        final tMap = Map<String, dynamic>.from(t);
        final st = (tMap['status'] ?? '').toString().trim().toLowerCase();
        if (st != 'completed') continue;

        final rawTournId = (tMap['id'] ?? '').toString().trim();
        if (rawTournId.isEmpty) continue;

        String winnerId = (tMap['winner_team_id'] ??
                tMap['proof_team_id'] ??
                tMap['submitted_team_id'] ??
                tMap['winner_team'] ??
                '')
            .toString()
            .trim();

        if (winnerId.isEmpty) {
          final wName = (tMap['proof_team_name'] ?? tMap['winner_team_name'] ?? '').toString().trim();
          if (wName.isNotEmpty) {
            try {
              final foundTeam = await SupabaseService.client
                  .from('teams')
                  .select('id')
                  .ilike('name', wName)
                  .maybeSingle();
              if (foundTeam != null) {
                winnerId = (foundTeam['id'] ?? '').toString().trim();
              }
            } catch (_) {}
          }
        }
        if (winnerId.isEmpty) continue;

        syncedTournamentIds.add(rawTournId.toLowerCase());
        final key = winnerId.toLowerCase();
        tournamentsByTeam.putIfAbsent(key, () => []).add(tMap);
      }

      // 2b. Check approved proof_history ONLY for tournaments confirmed as 'completed' in DB
      try {
        final approvedProofs = await SupabaseService.client
            .from('proof_history')
            .select()
            .eq('status', 'approved');

        for (final p in approvedProofs) {
          final uName = (p['username'] ?? '').toString().trim();
          final tId = (p['tournament_id'] ?? '').toString().trim();
          if (tId.isEmpty || uName.isEmpty) continue;
          if (syncedTournamentIds.contains(tId.toLowerCase())) continue;

          try {
            // Confirm this tournament ID actually exists in DB and has status == 'completed'
            final tRow = await SupabaseService.client
                .from('tournaments')
                .select()
                .eq('id', tId)
                .maybeSingle();
            if (tRow == null) continue;
            final tStatus = (tRow['status'] ?? '').toString().trim().toLowerCase();
            if (tStatus != 'completed') continue;

            // Exact case-insensitive match by team name or tag (never substring wildcard)
            var teamFound = await SupabaseService.client
                .from('teams')
                .select('id')
                .ilike('name', uName)
                .maybeSingle();
            teamFound ??= await SupabaseService.client
                .from('teams')
                .select('id')
                .ilike('tag', uName)
                .maybeSingle();

            if (teamFound != null) {
              final matchedTid = teamFound['id'].toString().toLowerCase();
              syncedTournamentIds.add(tId.toLowerCase());
              tournamentsByTeam.putIfAbsent(matchedTid, () => []).add(Map<String, dynamic>.from(tRow));
            }
          } catch (_) {}
        }
      } catch (err) {
        debugPrint('[TeamService] Proof history sync notice: $err');
      }

      // 3. For EVERY winning team, sync wins, points, leaderboard, match history & prize coins
      for (final entry in tournamentsByTeam.entries) {
        final rawTeamId = entry.key;
        final teamUuid = SupabaseService.toUuid(rawTeamId);
        final teamTournaments = entry.value;
        final completedWinsCount = teamTournaments.length;

        try {
          // Fetch team from Supabase
          final teamRow = await SupabaseService.client
              .from('teams')
              .select()
              .or('id.eq.$teamUuid,id.eq.$rawTeamId')
              .maybeSingle();

          if (teamRow == null) continue;

          final teamName = (teamRow['name'] ?? 'Team').toString();
          final leaderId = (teamRow['leader_id'] ?? teamRow['leaderId'] ?? '').toString().trim();
          final int dbWins = (teamRow['wins'] as num?)?.toInt() ?? 0;
          final int dbLosses = (teamRow['losses'] as num?)?.toInt() ?? 0;
          final int dbDraws = (teamRow['draws'] as num?)?.toInt() ?? 0;
          final int dbPoints = (teamRow['points'] as num?)?.toInt() ?? 0;

          // Universal rule: Wins must reflect all completed tournament victories
          final targetWins = dbWins < completedWinsCount ? completedWinsCount : dbWins;
          // Universal rule: Each win guarantees at least 25 points
          final minExpectedPoints = targetWins * 25;
          final targetPoints = dbPoints < minExpectedPoints ? minExpectedPoints : dbPoints;
          final totalMatches = targetWins + dbLosses + dbDraws;

          // Update teams table if needed (Note: teams table has no updated_at column)
          if (targetWins != dbWins || targetPoints != dbPoints) {
            await SupabaseService.client.from('teams').update({
              'wins': targetWins,
              'points': targetPoints,
            }).or('id.eq.$teamUuid,id.eq.$rawTeamId');
          }

          // Optional: team_rankings table fallback
          try {
            await SupabaseService.client.from('team_rankings').upsert({
              'team_id': teamUuid,
              'teamId': teamUuid,
              'team_name': teamName,
              'teamName': teamName,
              'leader_id': leaderId,
              'leaderId': leaderId,
              'avatar': teamRow['avatar_url'] ?? '',
              'game': displayGameLabel((teamRow['game'] ?? 'Free Fire').toString()),
              'wins': targetWins,
              'losses': dbLosses,
              'draws': dbDraws,
              'total_matches': totalMatches,
              'totalMatches': totalMatches,
              'points': targetPoints,
              'updated_at': nowIso,
              'updatedAt': nowIso,
            });
          } catch (_) {}

          // Fetch all squad members (Leader + team_members)
          final List<String> memberIds = [];
          if (leaderId.isNotEmpty) memberIds.add(leaderId);
          try {
            final memberRows = await SupabaseService.client
                .from('team_members')
                .select('user_id')
                .or('team_id.eq.$teamUuid,team_id.eq.$rawTeamId');
            for (final m in memberRows) {
              final uid = (m['user_id'] ?? '').toString().trim();
              if (uid.isNotEmpty && !memberIds.contains(uid)) {
                memberIds.add(uid);
              }
            }
          } catch (_) {}

          // For each tournament won by this team:
          final String teamTag = (teamRow['tag'] ?? '').toString().trim();
          final String teamGameRaw = (teamRow['game'] ?? '').toString().trim();
          final String teamNorm = normalizeGame(teamGameRaw, allowEmpty: true);
          for (int i = 0; i < teamTournaments.length; i++) {
            final t = teamTournaments[i];
            final tId = (t['id'] ?? '').toString().trim();
            final tTitle = (t['title'] ?? 'Championship Tournament').toString();
            String tournNorm = '';
            for (final candidate in [
              t['game'],
              t['game_mode'],
              t['game_name'],
              t['tournament_game'],
              tTitle,
            ]) {
              final norm = normalizeGame((candidate ?? '').toString(), allowEmpty: true);
              if (norm == 'pubg') {
                tournNorm = 'pubg';
                break;
              }
              if (tournNorm.isEmpty && norm.isNotEmpty) {
                tournNorm = norm;
              }
            }
            final String resolvedTournGame = tournNorm.isNotEmpty
                ? displayGameLabel(tournNorm)
                : (teamNorm.isNotEmpty ? displayGameLabel(teamNorm) : 'Free Fire');

            if (tId.isEmpty) continue;
            final bool alreadyAwarded =
                await _isTournamentWinnerAlreadyAwarded(tId, teamUuid);
            await _markTournamentWinnerAwarded(tId, teamUuid);

            // Ensure Match & Tournament History record in active_matches
            final matchHistoryUuid = SupabaseService.toUuid('tourn_win_${tId}_$teamUuid');
            try {
              await SupabaseService.client.from('active_matches').upsert({
                'id': matchHistoryUuid,
                'team1_id': teamUuid,
                'team2_id': teamUuid,
                'winner_team_id': teamUuid,
                'status': 'completed',
                'result': 'win',
                'admin_note': '🏆 Tournament: $tTitle',
                'start_time': t['created_at'] ?? nowIso,
                'ended_at': t['ended_at'] ?? t['created_at'] ?? nowIso,
                'created_at': t['created_at'] ?? nowIso,
              });
            } catch (_) {}

            // Only provision initial unclaimed tournament reward rows for Weekly Reward Tournaments
            // (Regular / Daily tournaments NEVER create UC/Diamonds reward claims)
            if (!alreadyAwarded && isWeeklyRewardTournament(t)) {
              await ensurePersistentUnclaimedTournamentRewardRecords(
                tournamentId: tId,
                tournamentTitle: tTitle,
                teamId: teamUuid,
                teamName: teamName,
                teamTag: teamTag,
                gameName: resolvedTournGame,
                memberIds: memberIds,
                tournamentRow: t,
              );
            }
          }
        } catch (e) {
          debugPrint('[TeamService] Error syncing team $rawTeamId: $e');
        }
      }
    } catch (e) {
      debugPrint('[TeamService] syncAllTeamsTournamentWins error: $e');
    }
  }

  /// Normalizes any tournament `week_key` (stripping per-user `_u_...`, `_u...`, or retry `_r...` suffixes)
  /// so all 4 members' records for the same tournament share the same base tournament key
  /// while allowing unique per-user `week_key` rows in `public.reward_claims`.
  static String normalizeBaseTournamentWeekKey(String rawWeekKey) {
    String wk = rawWeekKey.trim();
    if (wk.contains('_u_')) {
      wk = wk.split('_u_').first.trim();
    } else if (wk.contains('_u')) {
      wk = wk.split('_u').first.trim();
    }
    if (wk.contains('_r')) {
      wk = wk.split('_r').first.trim();
    }
    return wk;
  }

  /// Ensures a persistent `unclaimed` tournament winner reward record (`week_key: 'tourn_<tournamentId>'`)
  /// exists in `public.reward_claims` (and local cache + SharedPreferences) for each member of a winning team.
  /// Never overwrites an existing redeemed/pending/delivered/rejected/deleted record.
  Future<void> ensurePersistentUnclaimedTournamentRewardRecords({
    required String tournamentId,
    required String tournamentTitle,
    required String teamId,
    required String teamName,
    String teamTag = '',
    required String gameName,
    required List<String> memberIds,
    bool skipIfAnyTournamentClaimExistsForUser = false,
    Map<String, dynamic>? tournamentRow,
    bool winProofVerified = false,
  }) async {
    final String cleanTournId = tournamentId.trim();
    if (cleanTournId.isEmpty ||
        memberIds.isEmpty ||
        cleanTournId.toLowerCase().contains('_w')) {
      return;
    }

    // Hard guard: Only admin-enabled Reward Tournaments WITH uploaded Win Proof
    // can provision unclaimed reward_claims rows.
    if (winProofVerified) {
      final bool isWeeklyReward = await isTournamentIdWeeklyReward(
        cleanTournId,
        tournamentRow: tournamentRow,
      );
      if (!isWeeklyReward) {
        debugPrint(
          '[TeamService] Skipping reward_claims provisioning for Regular/Daily tournament: $cleanTournId',
        );
        return;
      }
    } else {
      final Map<String, dynamic> elig =
          await verifyTournamentRewardClaimEligibility(
        cleanTournId,
        tournamentRow: tournamentRow,
      );
      if (elig['eligible'] != true) {
        debugPrint(
          '[TeamService] Skipping reward_claims provisioning for $cleanTournId: ${elig['reason']}',
        );
        return;
      }
    }

    await SupabaseService.ensurePersistentClaimStateLoaded();
    final String tournWeekKey = normalizeBaseTournamentWeekKey(
      cleanTournId.toLowerCase().startsWith('tourn_')
          ? cleanTournId
          : 'tourn_$cleanTournId',
    );
    final String normalizedGame = normalizeGameKey(gameName);
    final String expectedCurrency = currencyForGame(gameName); // 'UC' or 'Diamonds'
    final int memberCount = memberIds.length.clamp(1, maxTeamMembers);
    final int equalScaleShare = (tournamentWinRewardScaleBasis / memberCount).floor();
    final String memberRewardLabel = getTournamentUcDiamondsMemberShareLabel(
      gameName,
      memberCount: memberCount,
      scaleBasis: tournamentWinRewardScaleBasis,
    );
    final String cleanTitle =
        tournamentTitle.trim().isNotEmpty ? tournamentTitle.trim() : 'Tournament Victory';
    final String fullTeamDisplayName =
        teamTag.trim().isNotEmpty ? '$teamName [${teamTag.trim()}]' : teamName;

    final List<Map<String, dynamic>> existingRows = [];
    await SupabaseService.fetchTournamentClaimLocks(forceRefresh: false);
    try {
      final rows = await SupabaseService.client
          .from('reward_claims')
          .select()
          .ilike('week_key', '$tournWeekKey%')
          .order('created_at', ascending: false)
          .limit(200);
      for (final r in rows) {
        existingRows.add(Map<String, dynamic>.from(r));
      }
    } catch (_) {}
    for (final c in SupabaseService.cachedRewardClaims) {
      existingRows.add(Map<String, dynamic>.from(c));
    }

    for (final rawUid in memberIds) {
      final String cleanUid = rawUid.trim();
      if (cleanUid.isEmpty) continue;
      final String cleanUuidLower = SupabaseService.toUuid(cleanUid).toLowerCase();

      // 1. Check permanent tournament claim lock or deletion lock for (tournament_id, user_id) first!
      final bool isMemberLockedForTourn =
          SupabaseService.isTournamentClaimLockedForUser(
            userId: cleanUid,
            tournamentId: cleanTournId,
            weekKey: tournWeekKey,
            gameName: normalizedGame,
          ) ||
          ((skipIfAnyTournamentClaimExistsForUser ||
                  tournWeekKey.contains('_w')) &&
              SupabaseService.isTournamentClaimLockedForUser(
                userId: cleanUid,
                gameName: normalizedGame,
              ));
      if (isMemberLockedForTourn) {
        continue;
      }

      Map<String, dynamic>? existingForMember;
      bool wasDeletedOrRejectedForTourn = false;
      for (final row in existingRows) {
        if (isWinProofSubmissionRow(row)) continue;
        final String rWeek = (row['week_key'] ?? '').toString().trim();
        if (!rWeek.toLowerCase().startsWith('tourn_')) continue;
        final String rUid = (row['user_id'] ?? '').toString().trim();
        if (rUid.isEmpty) continue;
        final bool sameUser = rUid.toLowerCase() == cleanUid.toLowerCase() ||
            SupabaseService.toUuid(rUid).toLowerCase() == cleanUuidLower;
        if (!sameUser) continue;

        final String baseWeek = normalizeBaseTournamentWeekKey(rWeek);
        final bool isSameTourn = baseWeek.toLowerCase() == tournWeekKey.toLowerCase();
        final String rStatus = (row['status'] ?? '').toString().trim().toLowerCase();
        if (isSameTourn &&
            (SupabaseService.isRewardClaimDeletedInSession(row) ||
                rStatus == 'rejected' ||
                rStatus == 'deleted')) {
          wasDeletedOrRejectedForTourn = true;
          break;
        }
        if (rStatus == 'rejected' ||
            rStatus == 'deleted' ||
            SupabaseService.isRewardClaimDeletedInSession(row)) {
          continue;
        }

        final String rGame = normalizeGameKey((row['game_name'] ?? '').toString());
        if (!isSameTourn && rGame.isNotEmpty && rGame != normalizedGame) continue;

        if (rStatus == 'delivered') {
          SupabaseService.recordPermanentTournamentClaimLockSync(
            userId: cleanUid,
            weekKey: baseWeek,
            gameName: normalizedGame,
            claimCode: (row['claim_code'] ?? '').toString().trim(),
            teamId: (row['team_id'] ?? '').toString().trim(),
            teamName: (row['team_name'] ?? '').toString().trim(),
            playerUid: (row['player_uid'] ?? '').toString().trim(),
            playerIgn: (row['player_ign'] ?? '').toString().trim(),
            rewardLabel: (row['reward_label'] ?? '').toString().trim(),
            shareAmountPkr: (row['share_amount_pkr'] as num?)?.toInt(),
            status: rStatus,
            deliveredAt: (row['delivered_at'] ?? '').toString().trim(),
          );
        }

        if (isSameTourn ||
            skipIfAnyTournamentClaimExistsForUser ||
            tournWeekKey.contains('_w')) {
          existingForMember = row;
          break;
        }
      }

      if (wasDeletedOrRejectedForTourn) {
        continue;
      }

      if (existingForMember != null) {
        // Repair any previously mis-tagged unclaimed row (e.g. 'free_fire' / 'Diamonds' on a PUBG tournament win)
        final String exStatus =
            (existingForMember['status'] ?? '').toString().trim().toLowerCase();
        final String exGame =
            normalizeGameKey((existingForMember['game_name'] ?? '').toString());
        final String exLabel =
            (existingForMember['reward_label'] ?? '').toString().trim();
        final bool hasWrongCurrency = expectedCurrency == 'UC'
            ? exLabel.toLowerCase().contains('diamond')
            : RegExp(r'\buc\b').hasMatch(exLabel.toLowerCase());
        if (exStatus == 'unclaimed' && (exGame != normalizedGame || hasWrongCurrency)) {
          final Map<String, dynamic> repaired = {
            ...existingForMember,
            'game_name': normalizedGame,
            'team_id': teamId,
            'team_name': fullTeamDisplayName,
            'reward_label': '$memberRewardLabel • $cleanTitle',
            'share_amount_pkr': equalScaleShare,
          };
          final String? repairAuthUid = await SupabaseService.ensureAuthenticatedUserId();
          final bool isOwnRepairRow = repairAuthUid != null &&
              repairAuthUid.isNotEmpty &&
              (cleanUid.toLowerCase() == repairAuthUid.toLowerCase() ||
                  cleanUuidLower == SupabaseService.toUuid(repairAuthUid).toLowerCase());
          if (isOwnRepairRow) {
            try {
              final exId = (existingForMember['id'] ?? '').toString().trim();
              final exCode = (existingForMember['claim_code'] ?? '').toString().trim();
              if (exId.isNotEmpty) {
                await SupabaseService.client
                    .from('reward_claims')
                    .update({
                      'game_name': normalizedGame,
                      'team_id': teamId,
                      'team_name': fullTeamDisplayName,
                      'reward_label': '$memberRewardLabel • $cleanTitle',
                      'share_amount_pkr': equalScaleShare,
                    })
                    .eq('id', exId)
                    .eq('user_id', repairAuthUid)
                    .eq('status', 'unclaimed');
              } else if (exCode.isNotEmpty) {
                await SupabaseService.client
                    .from('reward_claims')
                    .update({
                      'game_name': normalizedGame,
                      'team_id': teamId,
                      'team_name': fullTeamDisplayName,
                      'reward_label': '$memberRewardLabel • $cleanTitle',
                      'share_amount_pkr': equalScaleShare,
                    })
                    .eq('claim_code', exCode)
                    .eq('user_id', repairAuthUid)
                    .eq('status', 'unclaimed');
              }
            } catch (_) {}
          }
          SupabaseService.upsertCachedRewardClaim(repaired);
          continue;
        }
        SupabaseService.upsertCachedRewardClaim(existingForMember);
        continue;
      }

      final String shortTourn = cleanTournId.replaceAll(RegExp(r'[^0-9A-Za-z]'), '').toUpperCase();
      final String shortUid = cleanUuidLower.replaceAll('-', '').toUpperCase();
      final String deterministicCode =
          '#TRW-${shortTourn.length >= 4 ? shortTourn.substring(0, 4) : shortTourn.padRight(4, '0')}-${shortUid.length >= 4 ? shortUid.substring(0, 4) : shortUid.padRight(4, '0')}';
      final String perMemberWeekKey =
          '${tournWeekKey}_u_${shortUid.length >= 6 ? shortUid.substring(0, 6).toLowerCase() : shortUid.toLowerCase()}';

      final String? currentAuthUid = await SupabaseService.ensureAuthenticatedUserId();
      final bool isAuthenticatedSelf = currentAuthUid != null &&
          currentAuthUid.isNotEmpty &&
          (cleanUid.toLowerCase() == currentAuthUid.toLowerCase() ||
              cleanUuidLower == SupabaseService.toUuid(currentAuthUid).toLowerCase());

      final Map<String, dynamic> unclaimedPayload = {
        'claim_code': deterministicCode,
        'user_id': isAuthenticatedSelf ? currentAuthUid : cleanUid,
        'team_id': teamId,
        'team_name': fullTeamDisplayName,
        'week_key': perMemberWeekKey,
        'game_name': normalizedGame,
        'player_uid': 'UNCLAIMED',
        'player_ign': '',
        'reward_label': '$memberRewardLabel • $cleanTitle',
        'share_amount_pkr': equalScaleShare,
        'status': 'unclaimed',
      };

      if (SupabaseService.isRewardClaimDeletedInSession(unclaimedPayload)) {
        continue;
      }

      // RLS on public.reward_claims enforces auth.uid() = user_id on INSERT;
      // only write the authenticated user's own row to Supabase and keep teammates cached locally.
      if (isAuthenticatedSelf) {
        try {
          final inserted = await SupabaseService.client
              .from('reward_claims')
              .insert(unclaimedPayload)
              .select();
          if (inserted.isNotEmpty) {
            final rowMap = Map<String, dynamic>.from(inserted.first);
            rowMap['redeemed_at'] = null;
            SupabaseService.upsertCachedRewardClaim(rowMap);
            continue;
          }
        } catch (_) {}
      }

      SupabaseService.upsertCachedRewardClaim({
        ...unclaimedPayload,
        'redeemed_at': null,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
    }
  }

  /// Ensures a winning team (`team.wins > 0`) has persistent unclaimed tournament reward records
  /// for its active members when a real approved tournamentId is provided.
  Future<void> ensureTeamWinUnclaimedRewardForTeam(
    TeamModel team, {
    String? tournamentId,
    String? tournamentTitle,
  }) async {
    final String cleanTid = (tournamentId ?? '').trim();
    if (cleanTid.isEmpty || cleanTid.toLowerCase().contains('_w')) {
      return;
    }
    final List<String> memberIds = <String>[];
    if (team.leaderId.trim().isNotEmpty) {
      memberIds.add(team.leaderId.trim());
    }
    for (final m in team.cappedMembers) {
      final cleanM = m.trim();
      if (cleanM.isNotEmpty && !memberIds.contains(cleanM)) {
        memberIds.add(cleanM);
      }
    }
    if (memberIds.isEmpty) return;

    await ensurePersistentUnclaimedTournamentRewardRecords(
      tournamentId: cleanTid,
      tournamentTitle: tournamentTitle ?? 'Tournament Championship',
      teamId: SupabaseService.toUuid(team.id),
      teamName: team.name,
      teamTag: team.tag,
      gameName: team.game,
      memberIds: memberIds,
    );
  }

  /// Backward-compatible alias
  Future<void> syncAndRepairMtkTeam() => syncAllTeamsTournamentWins();

  // ===========================================================================
  // WEEKLY TEAM COINS, PER-GAME LEADERBOARD & EQUAL REWARD DIVISION SYSTEM
  // ===========================================================================

  /// Returns Monday 00:00:00 UTC of the week containing [date]
  static DateTime getWeekStartUtc([DateTime? date]) {
    final target = (date ?? DateTime.now()).toUtc();
    final daysFromMonday = target.weekday - DateTime.monday;
    final monday = target.subtract(Duration(days: daysFromMonday));
    return DateTime.utc(monday.year, monday.month, monday.day);
  }

  /// Returns Sunday 23:59:59 UTC of the week containing [date]
  static DateTime getWeekEndUtc([DateTime? date]) {
    final start = getWeekStartUtc(date);
    return start.add(const Duration(days: 7)).subtract(const Duration(seconds: 1));
  }

  /// Unique key for a weekly cycle (e.g. "2026-11-16")
  static String getWeekCycleKey([DateTime? date]) {
    final start = getWeekStartUtc(date);
    final m = start.month.toString().padLeft(2, '0');
    final d = start.day.toString().padLeft(2, '0');
    return '${start.year}-$m-$d';
  }

  /// Alias returning the current or specified weekly cycle key
  static String getCurrentWeekKey([DateTime? date]) {
    return getWeekCycleKey(date);
  }

  /// Human-readable date range for a weekly cycle (e.g. "16 Nov - 22 Nov")
  static String getWeekRangeLabel([DateTime? date]) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    final start = getWeekStartUtc(date);
    final end = getWeekEndUtc(date);
    return '${start.day} ${months[start.month - 1]} – ${end.day} ${months[end.month - 1]}';
  }

  /// Returns true only after the 7-day Monday–Sunday UTC weekly cycle has completed
  /// (strictly Monday 00:00:00–23:59:59 UTC). Mid-week and active-week Sunday periods
  /// remain strictly locked across all timezones until the UTC weekly cycle completes.
  static bool isWeeklyClaimWindowOpen([DateTime? date]) {
    final nowUtc = (date ?? DateTime.now()).toUtc();
    return nowUtc.weekday == DateTime.monday;
  }

  /// Always returns a sample UTC date inside the most recently **completed** 7-day weekly cycle
  /// (the Monday–Sunday strictly before the current week's Monday 00:00 UTC start),
  /// so an active in-progress week can NEVER unlock Weekly #1 claims prematurely.
  static DateTime getConcludedWeekSampleDate([DateTime? date]) {
    final nowUtc = (date ?? DateTime.now()).toUtc();
    final currentWeekStart = getWeekStartUtc(nowUtc);
    return currentWeekStart.subtract(const Duration(days: 3));
  }

  /// Week key (e.g. "2026-11-16") of the concluded weekly cycle evaluated during Monday claim window
  static String getConcludedWeekKey([DateTime? date]) {
    return getWeekCycleKey(getConcludedWeekSampleDate(date));
  }

  /// Human-readable range label (e.g. "16 Nov – 22 Nov") of the concluded weekly cycle
  static String getConcludedWeekRangeLabel([DateTime? date]) {
    return getWeekRangeLabel(getConcludedWeekSampleDate(date));
  }

  /// Eligible transaction types that count toward a member's Weekly Team Coin contribution.
  /// Under the Personal Wallet First + Manual Team Contribution rule, earned coins go to the
  /// user's Personal Wallet first, and only manual contributions ('team_weekly_contribution')
  /// transferred from the Personal Wallet count toward the team's weekly competition score.
  static bool isEligibleTeamCoinActivity(String type) {
    final clean = type.trim().toLowerCase();
    return clean == 'team_weekly_contribution';
  }

  /// Ensures weekly caches are reset cleanly when a new 7-day weekly cycle begins,
  /// while preserving all personal wallet balances and past transaction history.
  Future<void> _ensureWeeklyCycleReset() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final currentWeekKey = getWeekCycleKey();
      final lastActiveWeekKey = prefs.getString('active_weekly_cycle_key');
      if (lastActiveWeekKey != currentWeekKey) {
        _teamWeeklyStatsCache.clear();
        _gameLeaderboardCache.clear();
        await prefs.setString('active_weekly_cycle_key', currentWeekKey);
      }
    } catch (_) {}
  }

  /// Transfers [amount] G-Coins from [userId]'s Personal Wallet to their active [team]'s
  /// weekly competition score for the current 7-day cycle.
  /// - If [amount] == 0, keeps all coins in the Personal Wallet without deducting.
  /// - If [amount] > 0, deducts [amount] from Personal Wallet and adds [amount] to the
  ///   member's weekly contribution and the team's weekly total for that game.
  Future<Map<String, dynamic>> contributePersonalCoinsToTeam({
    required String userId,
    required TeamModel team,
    required int amount,
  }) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) {
      return {
        'success': false,
        'contributed': 0,
        'message': 'Please sign in to contribute coins to your team.',
      };
    }

    await _ensureWeeklyCycleReset();

    if (amount <= 0) {
      return {
        'success': true,
        'contributed': 0,
        'keptInWallet': true,
        'message':
            '0 G-Coins contributed. Your coins remain safely stored in your Personal Wallet.',
      };
    }

    // 1. Fetch authoritative Personal Wallet from backend so balance checks are never stale
    CoinWallet wallet;
    try {
      wallet = await WalletRepository.instance.fetchOrSyncWalletFromSupabase(cleanUid);
    } catch (_) {
      wallet = await CoinWalletService().getOrCreateWallet(cleanUid);
    }
    if (wallet.coins < amount) {
      return {
        'success': false,
        'contributed': 0,
        'message':
            'Insufficient Personal Wallet balance. Available: ${wallet.coins} G-Coins.',
      };
    }

    // Resolve fresh authoritative team metadata & roster so team_id and game_name match DB exactly
    final TeamModel resolvedTeam =
        await _resolveAuthoritativeTeamForEntry(team.id, fallbackGame: team.game) ??
            team;

    final weekKey = getWeekCycleKey();
    final weekLabel = getWeekRangeLabel();
    final rawTeamId = resolvedTeam.id.trim();
    final teamUuid = SupabaseService.toUuid(rawTeamId);
    final userUuid = SupabaseService.toUuid(cleanUid);
    final gameKey = normalizeGameKey(resolvedTeam.game); // strictly 'free_fire' or 'pubg_mobile'
    final gameDisplay = displayGameLabel(resolvedTeam.game); // 'Free Fire' or 'PUBG Mobile'
    final DateTime nowUtc = DateTime.now().toUtc();
    final int contribUtcMs = nowUtc.millisecondsSinceEpoch;
    final String nowUtcIso = nowUtc.toIso8601String();
    final int newPersonalCoins = (wallet.coins - amount).clamp(0, 999999999);
    final int newLifetimeSpent = wallet.lifetimeSpent + amount;

    final structuredRoomId =
        'team_contrib|$weekKey|$teamUuid|$gameKey|$userUuid|$contribUtcMs';
    final structuredMeta =
        '[team_id:$teamUuid|raw_team_id:$rawTeamId|user_id:$userUuid|raw_user_id:$cleanUid|game_name:$gameKey|week_key:$weekKey|contrib_utc_ms:$contribUtcMs]';
    final String txTitle =
        '🛡️ Team Weekly Contribution (${resolvedTeam.name} [${resolvedTeam.tag}])';
    final String txDesc =
        'Transferred $amount G-Coins from Personal Wallet to Team "${resolvedTeam.name} [${resolvedTeam.tag}]" for $gameDisplay Weekly Competition ($weekLabel) $structuredMeta';
    final String combinedDesc = '$txTitle — $txDesc';

    // 2. AWAIT verified Team Wallet ledger insert FIRST before deducting Personal Wallet,
    //    so a failed DB write NEVER loses Personal Wallet coins silently.
    bool txSaved = false;
    bool contribTableSaved = false;
    String lastDbError = '';

    final String authUid =
        (SupabaseService.client.auth.currentUser?.id ?? '').trim();
    final List<String> candidateUserIds = <String>[
      userUuid,
      if (cleanUid != userUuid) cleanUid,
      if (authUid.isNotEmpty && authUid != userUuid && authUid != cleanUid)
        authUid,
    ];

    // Try exact `public.coin_transactions` schema first across candidate user_id formats
    for (final txUid in candidateUserIds) {
      if (txSaved) break;
      try {
        await SupabaseService.client.from('coin_transactions').insert({
          'user_id': txUid,
          'amount': -amount,
          'type': 'team_weekly_contribution',
          'description': combinedDesc,
          'balance_after': newPersonalCoins,
          'reference_id': structuredRoomId,
          'created_at': nowUtcIso,
        });
        txSaved = true;
        break;
      } catch (e1) {
        lastDbError = e1.toString();
        debugPrint(
          '[TeamService] contributePersonalCoinsToTeam coin_transactions primary error ($txUid): $e1',
        );
        try {
          await SupabaseService.client.from('coin_transactions').insert({
            'user_id': txUid,
            'amount': -amount,
            'type': 'team_weekly_contribution',
            'description': combinedDesc,
            'created_at': nowUtcIso,
          });
          txSaved = true;
          break;
        } catch (e2) {
          lastDbError = e2.toString();
          debugPrint(
            '[TeamService] contributePersonalCoinsToTeam coin_transactions minimal error ($txUid): $e2',
          );
        }
      }
    }

    // Also persist into `public.team_coin_contributions` if that table is provisioned
    try {
      await SupabaseService.client.from('team_coin_contributions').insert({
        'team_id': teamUuid,
        'user_id': userUuid,
        'member_id': userUuid,
        'game_name': gameKey,
        'week_key': weekKey,
        'amount': amount,
        'created_at': nowUtcIso,
      });
      contribTableSaved = true;
    } catch (e3) {
      if (lastDbError.isEmpty) lastDbError = e3.toString();
    }

    if (!txSaved && !contribTableSaved) {
      final String errDetail = lastDbError.isNotEmpty ? ' ($lastDbError)' : '';
      return {
        'success': false,
        'contributed': 0,
        'message':
            'Could not save Team Wallet transfer to database$errDetail. Your Personal Wallet was not charged. Please try again.',
      };
    }

    // 3. Persist Personal Wallet deduction to Supabase and update local notifiers immediately
    try {
      await WalletRepository.instance.persistWalletToSupabase(
        userId: cleanUid,
        gCoins: newPersonalCoins,
        escrowCoins: wallet.escrowCoins,
        lifetimeEarned: wallet.lifetimeEarned,
        lifetimeSpent: newLifetimeSpent,
        trustScore: wallet.trustScore,
        bypassSyncGuard: true,
      );
    } catch (e) {
      debugPrint(
        '[TeamService] contributePersonalCoinsToTeam Personal Wallet persist error: $e',
      );
    }

    final CoinWallet updatedPersonalWallet = wallet.copyWith(
      coins: newPersonalCoins,
      lifetimeSpent: newLifetimeSpent,
      updatedAt: DateTime.now(),
    );
    CoinWalletService.applyLocalWalletSnapshot(updatedPersonalWallet);

    // Best-effort mirror to legacy `transactions` table in background
    Future<void>(() async {
      try {
        await SupabaseService.client.from('transactions').insert({
          'user_id': userUuid,
          'amount': -amount,
          'type': 'team_weekly_contribution',
          'title': txTitle,
          'description': txDesc,
          'status': 'completed',
          'room_id': structuredRoomId,
          'team_id': teamUuid,
          'game_name': gameKey,
          'created_at': nowUtcIso,
        });
      } catch (_) {}
    });

    // 4. Clear stale caches and AWAIT authoritative Team Wallet stats read directly from DB
    final String teamUuidLower = teamUuid.toLowerCase();
    final String userUuidLower = userUuid.toLowerCase();
    final String cleanLower = cleanUid.toLowerCase();

    _teamWeeklyStatsCache.remove(team.id);
    _teamWeeklyStatsCache.remove(team.id.toLowerCase());
    _teamWeeklyStatsCache.remove(resolvedTeam.id);
    _teamWeeklyStatsCache.remove(resolvedTeam.id.toLowerCase());
    _teamWeeklyStatsCache.remove(teamUuidLower);
    _gameLeaderboardCache.clear();

    Map<String, dynamic> freshStats;
    try {
      freshStats = await getTeamWeeklyCoinStats(resolvedTeam);
    } catch (e) {
      debugPrint(
        '[TeamService] contributePersonalCoinsToTeam freshStats fallback note: $e',
      );
      freshStats = <String, dynamic>{
        'teamId': resolvedTeam.id,
        'teamName': resolvedTeam.name,
        'teamTag': resolvedTeam.tag,
        'game': gameDisplay,
        'weeklyCoins': resolvedTeam.weeklyCoins + amount,
        'weeklyRank': resolvedTeam.weeklyRank > 0 ? resolvedTeam.weeklyRank : 1,
        'weekRangeLabel': weekLabel,
        'weekKey': weekKey,
      };
    }

    // Read verified member balance & combined team total directly from freshStats
    int verifiedMemberBalance = 0;
    if (freshStats['memberCoins'] is Map) {
      final mc = freshStats['memberCoins'] as Map;
      verifiedMemberBalance = (mc[cleanUid] as num?)?.toInt() ??
          (mc[cleanLower] as num?)?.toInt() ??
          (mc[userUuidLower] as num?)?.toInt() ??
          0;
    }
    if (verifiedMemberBalance <= 0 && freshStats['memberBreakdown'] is List) {
      for (final item in (freshStats['memberBreakdown'] as List)) {
        if (item is Map) {
          final mUid = (item['userId'] ?? '').toString().trim();
          if (mUid == cleanUid ||
              mUid.toLowerCase() == cleanLower ||
              SupabaseService.toUuid(mUid).toLowerCase() == userUuidLower) {
            verifiedMemberBalance = (item['weeklyCoins'] as num?)?.toInt() ?? 0;
            break;
          }
        }
      }
    }
    final int verifiedTeamWeeklyCoins =
        (freshStats['weeklyCoins'] as num?)?.toInt() ?? amount;
    final int verifiedWeeklyRank =
        (freshStats['weeklyRank'] as num?)?.toInt() ?? 1;

    // Persist exact cycle-independent local cache in sync with verified live Team Wallet balance
    try {
      final prefs = await SharedPreferences.getInstance();
      final exactLocalKey =
          'team_wallet_exact_contrib_v4_${teamUuidLower}_${gameKey}_$userUuidLower';
      await prefs.setInt(
        exactLocalKey,
        verifiedMemberBalance > 0 ? verifiedMemberBalance : amount,
      );
    } catch (_) {}

    // Notify Team Profile Screen, Coin Wallet Screen, and Tournament flows to refresh live
    notifyTeamWalletChanged();

    // Refresh user teams list in background without blocking return
    Future<void>(() async {
      try {
        await getUserTeams(cleanUid);
      } catch (_) {}
    });

    final String memberBalSuffix = verifiedMemberBalance > 0
        ? ' Your Team Wallet: $verifiedMemberBalance G-Coins.'
        : '';

    return {
      'success': true,
      'contributed': amount,
      'keptInWallet': false,
      'newPersonalBalance': newPersonalCoins,
      'memberTeamWalletBalance': verifiedMemberBalance,
      'teamWeeklyCoins': verifiedTeamWeeklyCoins,
      'weeklyRank': verifiedWeeklyRank,
      'stats': freshStats,
      'message':
          'Transferred $amount G-Coins to ${resolvedTeam.name} [${resolvedTeam.tag}] ($gameDisplay)!$memberBalSuffix',
    };
  }

  /// Legacy helper preserved for signature compatibility; does not write global per-user counters
  /// so contributions are never shared across different teams or games.
  Future<void> recordMemberWeeklyCoinContribution({
    required String userId,
    required int amount,
    required String activityType,
    String? teamId,
    String? gameName,
  }) async {
    if (userId.isEmpty || amount <= 0) return;
    if (!isEligibleTeamCoinActivity(activityType)) return;
    if (teamId == null || teamId.trim().isEmpty || gameName == null || gameName.trim().isEmpty) {
      return;
    }
    try {
      final weekKey = getWeekCycleKey();
      final prefs = await SharedPreferences.getInstance();
      final teamUuid = SupabaseService.toUuid(teamId.trim()).toLowerCase();
      final userUuid = SupabaseService.toUuid(userId.trim()).toLowerCase();
      final gameKey = normalizeGameKey(gameName);
      final exactLocalKey =
          'weekly_exact_contrib_v3_${weekKey}_${teamUuid}_${gameKey}_$userUuid';
      final currentExact = prefs.getInt(exactLocalKey) ?? 0;
      await prefs.setInt(exactLocalKey, currentExact + amount);
    } catch (e) {
      debugPrint('[TeamService] recordMemberWeeklyCoinContribution note: $e');
    }
  }

  /// Fetches sanitized public gaming handles for a list of user IDs (Play Policy Data Minimization)
  Future<Map<String, Map<String, String>>> _fetchPublicHandlesForUsers(List<String> userIds) async {
    final Map<String, Map<String, String>> result = {};
    if (userIds.isEmpty) return result;

    final queryIds = <String>{};
    for (final uid in userIds) {
      final clean = uid.trim();
      if (clean.isEmpty) continue;
      String candidateKey = clean.toLowerCase();
      try {
        final asUuid = SupabaseService.toUuid(clean);
        if (_publicHandlesCache.containsKey(asUuid.toLowerCase())) {
          result[asUuid.toLowerCase()] = _publicHandlesCache[asUuid.toLowerCase()]!;
          result[candidateKey] = _publicHandlesCache[asUuid.toLowerCase()]!;
          continue;
        }
        queryIds.add(asUuid);
      } catch (_) {
        if (_publicHandlesCache.containsKey(candidateKey)) {
          result[candidateKey] = _publicHandlesCache[candidateKey]!;
          continue;
        }
        queryIds.add(clean);
      }
    }

    if (queryIds.isEmpty) return result;

    try {
      List<dynamic> rows;
      if (_usersExtendedColsSupported) {
        try {
          rows = await SupabaseService.client
              .from('users')
              .select('id, uid, username, gamer_id, game_id, display_name, avatar_url')
              .inFilter('id', queryIds.toList());
        } catch (e) {
          final err = e.toString().toLowerCase();
          if (err.contains('42703') || err.contains('column') || err.contains('does not exist')) {
            _usersExtendedColsSupported = false;
          }
          rows = await SupabaseService.client
              .from('users')
              .select()
              .inFilter('id', queryIds.toList());
        }
      } else {
        rows = await SupabaseService.client
            .from('users')
            .select()
            .inFilter('id', queryIds.toList());
      }
      for (final r in rows) {
        final id = (r['id'] ?? '').toString().trim();
        final uid = (r['uid'] ?? '').toString().trim();
        final un = (r['username'] ?? '').toString().trim();
        final gid = (r['gamer_id'] ?? r['game_id'] ?? '').toString().trim();
        final dn = (r['display_name'] ?? r['full_name'] ?? r['name'] ?? '').toString().trim();
        final av = (r['avatar_url'] ?? '').toString().trim();

        String rawHandle = 'Gamer';
        for (final candidate in [un, gid, dn]) {
          if (candidate.isNotEmpty &&
              candidate.toLowerCase() != 'null' &&
              !candidate.toLowerCase().startsWith('user_')) {
            rawHandle = candidate;
            break;
          }
        }
        if (rawHandle == 'Gamer') {
          for (final candidate in [un, gid, dn]) {
            if (candidate.isNotEmpty && candidate.toLowerCase() != 'null') {
              rawHandle = candidate;
              break;
            }
          }
        }

        final handle = sanitizePublicHandle(rawHandle, fallback: 'Gamer');
        final gamerTag = (gid.isNotEmpty && gid.toLowerCase() != 'null')
            ? sanitizePublicHandle(gid, fallback: handle)
            : handle;

        final info = {
          'handle': handle,
          'gamerId': gamerTag,
          'avatar': (av.toLowerCase() != 'null') ? av : '',
        };
        if (id.isNotEmpty) {
          result[id.toLowerCase()] = info;
          _publicHandlesCache[id.toLowerCase()] = info;
        }
        if (uid.isNotEmpty) {
          result[uid.toLowerCase()] = info;
          _publicHandlesCache[uid.toLowerCase()] = info;
        }
      }
    } catch (e) {
      debugPrint('[TeamService] _fetchPublicHandlesForUsers note: $e');
    }

    return result;
  }

  /// Calculates weekly coins manually contributed strictly per (team_id, user_id, game_name)
  /// during the 7-day weekly cycle of [forDate].
  /// Returns a map: `teamKey (teamIdLower / teamUuidLower) -> { memberKey (uidLower / uidUuidLower) -> coins }`.
  /// Never shares or leaks a user's contribution from one team or game into another team or game.
  Future<Map<String, Map<String, int>>> _getTeamsWeeklyContributionsByMember(
    List<TeamModel> teams, {
    DateTime? forDate,
  }) async {
    if (forDate == null) {
      await _ensureWeeklyCycleReset();
    }

    final Map<String, Map<String, int>> resultByTeam = {};
    if (teams.isEmpty) return resultByTeam;

    final weekStart = getWeekStartUtc(forDate);
    final weekEnd = getWeekEndUtc(forDate);
    final weekKey = getWeekCycleKey(forDate);

    // Build lookup descriptors for each team and initialize every member to 0
    final List<String> allUserLookupIds = [];
    final Set<String> seenUserLookupIds = {};

    // Canonical accumulators keyed by: "$teamUuidLower|$gameKey|$memberUuidLower"
    final Map<String, int> txContribByExactTuple = {};
    final Map<String, int> txDeductByExactTuple = {};
    final Map<String, int> txRefundByExactTuple = {};
    final Map<String, int> tableContribByExactTuple = {};
    final Map<String, int> tableDeductByExactTuple = {};

    void registerUserLookupId(String rawUid) {
      final clean = rawUid.trim();
      if (clean.isEmpty) return;
      if (seenUserLookupIds.add(clean)) {
        allUserLookupIds.add(clean);
      }
      try {
        final asUuid = SupabaseService.toUuid(clean);
        if (seenUserLookupIds.add(asUuid)) {
          allUserLookupIds.add(asUuid);
        }
      } catch (_) {}
    }

    for (final t in teams) {
      final rawTid = t.id.trim().toLowerCase();
      if (rawTid.isEmpty) continue;
      final tidUuid = SupabaseService.toUuid(t.id.trim()).toLowerCase();
      final Map<String, int> memberMap = {};
      resultByTeam[rawTid] = memberMap;
      resultByTeam[tidUuid] = memberMap;

      if (t.leaderId.trim().isNotEmpty) {
        final lid = t.leaderId.trim();
        memberMap[lid] = 0;
        memberMap[lid.toLowerCase()] = 0;
        memberMap[SupabaseService.toUuid(lid).toLowerCase()] = 0;
        registerUserLookupId(lid);
      }
      for (final m in t.cappedMembers) {
        final mid = m.trim();
        if (mid.isEmpty) continue;
        memberMap[mid] = 0;
        memberMap[mid.toLowerCase()] = 0;
        memberMap[SupabaseService.toUuid(mid).toLowerCase()] = 0;
        registerUserLookupId(mid);
      }
    }

    if (allUserLookupIds.isEmpty) return resultByTeam;

    // Resolve `users.id` <-> `users.uid` aliases so Team Wallet balances match identically
    // regardless of whether `teams.members` stored `users.id` or `users.uid`.
    final Map<String, String> aliasToCanonicalUuid = {};
    final Set<String> rosterCanonicalUuids = {};
    for (final t in teams) {
      final rosterIds = <String>[
        if (t.leaderId.trim().isNotEmpty) t.leaderId.trim(),
        ...t.cappedMembers.map((m) => m.trim()).where((m) => m.isNotEmpty),
      ];
      for (final rawId in rosterIds) {
        final String cUuid = SupabaseService.toUuid(rawId).toLowerCase();
        rosterCanonicalUuids.add(cUuid);
        aliasToCanonicalUuid[rawId.toLowerCase()] = cUuid;
        aliasToCanonicalUuid[cUuid] = cUuid;
      }
    }

    try {
      final List<String> uuidLookups =
          allUserLookupIds.where((id) => isValidUuid(id)).toList();
      final List<dynamic> aliasRows = [];
      await Future.wait([
        if (uuidLookups.isNotEmpty)
          Future(() async {
            try {
              final rows = await SupabaseService.client
                  .from('users')
                  .select('id, uid')
                  .inFilter('id', uuidLookups);
              aliasRows.addAll(rows);
            } catch (_) {}
          }),
        Future(() async {
          try {
            final rows = await SupabaseService.client
                .from('users')
                .select('id, uid')
                .inFilter('uid', allUserLookupIds);
            aliasRows.addAll(rows);
          } catch (_) {}
        }),
      ]);

      for (final raw in aliasRows) {
        if (raw is! Map) continue;
        final String idVal = (raw['id'] ?? '').toString().trim();
        final String uidVal = (raw['uid'] ?? '').toString().trim();
        if (idVal.isEmpty && uidVal.isEmpty) continue;
        if (idVal.isNotEmpty) registerUserLookupId(idVal);
        if (uidVal.isNotEmpty) registerUserLookupId(uidVal);

        final String idUuid =
            idVal.isNotEmpty ? SupabaseService.toUuid(idVal).toLowerCase() : '';
        final String uidUuid =
            uidVal.isNotEmpty ? SupabaseService.toUuid(uidVal).toLowerCase() : '';
        String canonical = '';
        if (idUuid.isNotEmpty && rosterCanonicalUuids.contains(idUuid)) {
          canonical = idUuid;
        } else if (uidUuid.isNotEmpty && rosterCanonicalUuids.contains(uidUuid)) {
          canonical = uidUuid;
        } else {
          canonical = idUuid.isNotEmpty ? idUuid : uidUuid;
        }
        if (canonical.isNotEmpty) {
          if (idVal.isNotEmpty) {
            aliasToCanonicalUuid[idVal.toLowerCase()] = canonical;
            aliasToCanonicalUuid[idUuid] = canonical;
          }
          if (uidVal.isNotEmpty) {
            aliasToCanonicalUuid[uidVal.toLowerCase()] = canonical;
            aliasToCanonicalUuid[uidUuid] = canonical;
          }
        }
      }
    } catch (_) {}

    String canonicalizeUserUuid(String rawUserId) {
      final clean = rawUserId.trim();
      if (clean.isEmpty) return '';
      final lower = clean.toLowerCase();
      final uuidLower = SupabaseService.toUuid(clean).toLowerCase();
      return aliasToCanonicalUuid[lower] ??
          aliasToCanonicalUuid[uuidLower] ??
          uuidLower;
    }

    // 0, 1, 2: Query reward_claims, team_coin_contributions, and coin_transactions in parallel!
    // CRITICAL: When `forDate == null` (live persistent Team Wallet balance), fetch ALL historical
    // deposits/fees/refunds across every weekly cycle so real Team Wallet coins (e.g. 50,000+ G-Coins)
    // NEVER reset or display as 0 after an APK update or weekly cycle rollover.
    // Only filter to a narrow 7-day window when `forDate != null` (concluded weekly leaderboard evaluation).
    final bool isHistoricalWeekWindow = forDate != null;
    final Map<String, bool> teamHasDeliveredReset = {};
    final Map<String, int> teamResetCutoffMs = {};
    bool dbQuerySucceeded = false;
    final int weekStartMs = weekStart.millisecondsSinceEpoch;
    final int weekEndMs = weekEnd.millisecondsSinceEpoch;
    final DateTime? queryStartBound = isHistoricalWeekWindow
        ? weekStart.subtract(const Duration(hours: 14))
        : null;
    final DateTime? queryEndBound = isHistoricalWeekWindow
        ? weekEnd.add(const Duration(hours: 14))
        : null;

    List<dynamic> rawDbClaims = const [];
    List<dynamic> rawContribRows = const [];
    List<dynamic> rawTxRows = const [];

    await Future.wait([
      if (isHistoricalWeekWindow)
        Future(() async {
          try {
            rawDbClaims = await SupabaseService.client
                .from('reward_claims')
                .select()
                .order('created_at', ascending: false)
                .limit(500);
          } catch (_) {}
        }),
      Future(() async {
        try {
          var contribQuery = SupabaseService.client
              .from('team_coin_contributions')
              .select();
          if (isHistoricalWeekWindow) {
            contribQuery = contribQuery.eq('week_key', weekKey);
          }
          rawContribRows = await contribQuery.limit(2000);
          dbQuerySucceeded = true;
        } catch (_) {}
      }),
      Future(() async {
        final List<dynamic> mergedTx = [];
        final Set<String> seenTxKeys = {};
        void addTxRows(List<dynamic> rows) {
          for (final row in rows) {
            if (row is! Map) continue;
            final String rowId = (row['id'] ?? '').toString().trim();
            final String dedupKey = rowId.isNotEmpty
                ? 'id:$rowId'
                : '${row['user_id']}|${row['type']}|${row['amount']}|${row['reference_id']}|${row['created_at']}';
            if (seenTxKeys.add(dedupKey)) {
              mergedTx.add(row);
            }
          }
        }

        // Query A: Filtered by user_id (tries all IDs; retries UUID-only if DB column is UUID -> 22P02)
        try {
          var txQuery = SupabaseService.client
              .from('coin_transactions')
              .select()
              .inFilter('user_id', allUserLookupIds)
              .inFilter('type', const [
                'team_weekly_contribution',
                'team_wallet_tournament_entry',
                'team_wallet_tournament_refund',
              ]);
          if (queryStartBound != null) {
            txQuery = txQuery.gte('created_at', queryStartBound.toIso8601String());
          }
          if (queryEndBound != null) {
            txQuery = txQuery.lte('created_at', queryEndBound.toIso8601String());
          }
          final rows = await txQuery.order('created_at', ascending: false).limit(2000);
          addTxRows(rows);
          dbQuerySucceeded = true;
        } catch (e) {
          debugPrint(
            '[TeamService] _getTeamsWeeklyContributionsByMember user_id query fallback: $e',
          );
          final List<String> uuidOnly =
              allUserLookupIds.where((id) => isValidUuid(id)).toList();
          if (uuidOnly.isNotEmpty) {
            try {
              var txUuidQuery = SupabaseService.client
                  .from('coin_transactions')
                  .select()
                  .inFilter('user_id', uuidOnly)
                  .inFilter('type', const [
                    'team_weekly_contribution',
                    'team_wallet_tournament_entry',
                    'team_wallet_tournament_refund',
                  ]);
              if (queryStartBound != null) {
                txUuidQuery =
                    txUuidQuery.gte('created_at', queryStartBound.toIso8601String());
              }
              if (queryEndBound != null) {
                txUuidQuery =
                    txUuidQuery.lte('created_at', queryEndBound.toIso8601String());
              }
              final rows =
                  await txUuidQuery.order('created_at', ascending: false).limit(2000);
              addTxRows(rows);
              dbQuerySucceeded = true;
            } catch (_) {}
          }
        }

        // Query B: Supplemental team-activity query by `type` alone so contributions recorded
        // under any user_id alias format (or by any team contributor across any cycle) are NEVER missed.
        try {
          var txTypeQuery = SupabaseService.client
              .from('coin_transactions')
              .select()
              .inFilter('type', const [
                'team_weekly_contribution',
                'team_wallet_tournament_entry',
                'team_wallet_tournament_refund',
              ]);
          if (queryStartBound != null) {
            txTypeQuery =
                txTypeQuery.gte('created_at', queryStartBound.toIso8601String());
          }
          if (queryEndBound != null) {
            txTypeQuery =
                txTypeQuery.lte('created_at', queryEndBound.toIso8601String());
          }
          final rows =
              await txTypeQuery.order('created_at', ascending: false).limit(2000);
          addTxRows(rows);
          dbQuerySucceeded = true;
        } catch (eType) {
          debugPrint(
            '[TeamService] _getTeamsWeeklyContributionsByMember type query note: $eType',
          );
        }

        rawTxRows = mergedTx;
      }),
    ]);

    try {
      final List<Map<String, dynamic>> mergedClaims = [];
      final Set<String> seenClaimKeys = {};
      for (final c in SupabaseService.cachedRewardClaims) {
        final k = ((c['id'] ?? c['claim_code']) ?? '').toString().trim();
        if (k.isNotEmpty && seenClaimKeys.add(k)) {
          mergedClaims.add(c);
        }
      }
      for (final raw in rawDbClaims) {
        final c = Map<String, dynamic>.from(raw);
        final k = ((c['id'] ?? c['claim_code']) ?? '').toString().trim();
        if (k.isNotEmpty) {
          if (seenClaimKeys.add(k)) {
            mergedClaims.add(c);
          } else {
            final idx = mergedClaims.indexWhere(
              (x) => ((x['id'] ?? x['claim_code']) ?? '').toString().trim() == k,
            );
            if (idx >= 0) mergedClaims[idx] = c;
          }
        }
      }

      for (final t in teams) {
        final rawTid = t.id.trim().toLowerCase();
        if (rawTid.isEmpty) continue;
        final tidUuid = SupabaseService.toUuid(t.id.trim()).toLowerCase();
        final resetInfo = evaluateTeamRewardCycleReset(
          team: t,
          allClaims: mergedClaims,
          weekKey: weekKey,
        );
        final bool hasReset = resetInfo['hasCompletedDeliveredRound'] == true;
        final int cutoffMs = (resetInfo['cutoffUtcMs'] as int?) ?? 0;
        teamHasDeliveredReset[rawTid] = hasReset;
        teamHasDeliveredReset[tidUuid] = hasReset;
        teamResetCutoffMs[rawTid] = cutoffMs;
        teamResetCutoffMs[tidUuid] = cutoffMs;
      }
    } catch (_) {}

    try {
      for (final r in rawContribRows) {
        final rawAmount = (r['amount'] as num?)?.toInt() ?? 0;
        if (rawAmount == 0) continue;

        final rTeamId = (r['team_id'] ?? '').toString().trim();
        final rUserId = (r['user_id'] ?? r['member_id'] ?? '').toString().trim();
        final rGameRaw = (r['game_name'] ?? '').toString().trim();
        if (rTeamId.isEmpty || rUserId.isEmpty || rGameRaw.isEmpty) continue;

        final rTeamUuid = SupabaseService.toUuid(rTeamId).toLowerCase();
        final rUserUuid = canonicalizeUserUuid(rUserId);
        final rGameKey = normalizeGameKey(rGameRaw);

        // Only apply weekly reward cycle cutoff during historical weekly ranking windows;
        // live Team Wallet balances preserve all deposited coins across cycles.
        if (isHistoricalWeekWindow) {
          final bool hasReset = teamHasDeliveredReset[rTeamUuid] == true;
          final int cutoffMs = teamResetCutoffMs[rTeamUuid] ?? 0;
          if (hasReset) {
            final int rowMs = parseUtcMs(r['created_at']);
            if (rowMs <= 0 || rowMs <= cutoffMs) {
              continue;
            }
          }
        }

        final tupleKey = '$rTeamUuid|$rGameKey|$rUserUuid';
        if (rawAmount > 0) {
          tableContribByExactTuple[tupleKey] =
              (tableContribByExactTuple[tupleKey] ?? 0) + rawAmount;
        } else {
          tableDeductByExactTuple[tupleKey] =
              (tableDeductByExactTuple[tupleKey] ?? 0) + rawAmount.abs();
        }
      }
    } catch (_) {}

    try {
      for (final r in rawTxRows) {
        final type = (r['type'] ?? '').toString().trim().toLowerCase();
        final bool isContribution = type == 'team_weekly_contribution';
        final bool isTeamFeeDeduct = type == 'team_wallet_tournament_entry';
        final bool isTeamFeeRefund = type == 'team_wallet_tournament_refund';
        if (!isContribution && !isTeamFeeDeduct && !isTeamFeeRefund) continue;

        final rawAmount = (r['amount'] as num?)?.toInt() ?? 0;
        final String desc = (r['description'] ?? '').toString();
        final String ref =
            (r['room_id'] ?? r['reference_id'] ?? r['roomId'] ?? '').toString().trim();

        int activityAmount = 0;
        if (isContribution) {
          activityAmount = rawAmount.abs();
        } else {
          final deltaMatch = RegExp(r'team_delta:(-?\d+)').firstMatch(desc);
          if (deltaMatch != null) {
            activityAmount =
                (int.tryParse(deltaMatch.group(1)!.trim()) ?? 0).abs();
          }
          if (activityAmount <= 0 &&
              (ref.startsWith('team_tourn_fee|') ||
                  ref.startsWith('team_tourn_refund|'))) {
            final parts = ref.split('|');
            if (parts.length >= 7) {
              activityAmount = (int.tryParse(parts[6].trim()) ?? 0).abs();
            }
          }
          if (activityAmount <= 0) {
            activityAmount = rawAmount.abs();
          }
        }
        if (activityAmount <= 0) continue;

        // Parse structured metadata & room_id for team contributions and team tournament entry fees/refunds

        String? extractedTeamId = (r['team_id'] ?? '').toString().trim();
        if (extractedTeamId.isEmpty) extractedTeamId = null;

        String? extractedUserId = (r['user_id'] ?? r['userId'] ?? '').toString().trim();
        if (extractedUserId.isEmpty) extractedUserId = null;

        String? extractedGameRaw = (r['game_name'] ?? '').toString().trim();
        if (extractedGameRaw.isEmpty) extractedGameRaw = null;

        String? extractedWeekKey;
        int? extractedContribUtcMs;

        String? extractedRawUserId;
        // Parse structured metadata tag:
        // [team_id:<teamUuid>|raw_team_id:<rawTeamId>|user_id:<userUuid>|raw_user_id:<cleanUid>|game_name:<gameKey>|week_key:<weekKey>|contrib_utc_ms:<ms>]
        final teamTagMatch = RegExp(r'team_id:([^\|\]]+)').firstMatch(desc);
        if (teamTagMatch != null) {
          extractedTeamId = teamTagMatch.group(1)!.trim();
        }
        final userTagMatch = RegExp(r'user_id:([^\|\]]+)').firstMatch(desc);
        if (userTagMatch != null) {
          extractedUserId = userTagMatch.group(1)!.trim();
        }
        final rawUserTagMatch = RegExp(r'raw_user_id:([^\|\]]+)').firstMatch(desc);
        if (rawUserTagMatch != null) {
          extractedRawUserId = rawUserTagMatch.group(1)!.trim();
        }
        final gameTagMatch = RegExp(r'game_name:([^\|\]]+)').firstMatch(desc);
        if (gameTagMatch != null) {
          extractedGameRaw = gameTagMatch.group(1)!.trim();
        }
        final weekTagMatch = RegExp(r'week_key:([^\|\]]+)').firstMatch(desc);
        if (weekTagMatch != null) {
          extractedWeekKey = weekTagMatch.group(1)!.trim();
        }
        final msTagMatch = RegExp(r'contrib_utc_ms:(\d+)').firstMatch(desc);
        if (msTagMatch != null) {
          extractedContribUtcMs = int.tryParse(msTagMatch.group(1)!.trim());
        }

        // Parse pipe format in room_id / reference_id:
        // team_contrib|<weekKey>|<teamUuid>|<gameKey>|<userUuid>|<contribUtcMs>
        // team_tourn_fee|<weekKey>|<teamUuid>|<gameKey>|<userUuid>|<utcMs>|<fee>|<tournId>
        // team_tourn_refund|<weekKey>|<teamUuid>|<gameKey>|<userUuid>|<utcMs>|<fee>|<tournId>
        if (ref.startsWith('team_contrib|') ||
            ref.startsWith('team_tourn_fee|') ||
            ref.startsWith('team_tourn_refund|')) {
          final parts = ref.split('|');
          if (parts.length >= 4) {
            extractedWeekKey ??= parts[1].trim();
            extractedTeamId ??= parts[2].trim();
            extractedGameRaw ??= parts[3].trim();
            if (parts.length >= 5 && parts[4].trim().isNotEmpty) {
              extractedUserId ??= parts[4].trim();
            }
            if (parts.length >= 6 && parts[5].trim().isNotEmpty) {
              extractedContribUtcMs ??= int.tryParse(parts[5].trim());
            }
          }
        } else if (ref.startsWith('weekly_team_contrib_')) {
          final prefix = 'weekly_team_contrib_${weekKey}_';
          if (ref.startsWith(prefix)) {
            final tid = ref.substring(prefix.length).trim();
            if (tid.isNotEmpty) {
              extractedWeekKey ??= weekKey;
              extractedTeamId ??= tid;
            }
          }
        }

        if ((extractedTeamId == null || extractedTeamId.isEmpty) &&
            extractedUserId != null &&
            extractedUserId.isNotEmpty) {
          final descMatch = RegExp(
            r'to Team "([^"]+)" for ([^\(]+?) Weekly Competition',
            caseSensitive: false,
          ).firstMatch(desc);
          if (descMatch != null) {
            final targetTeamLabel = descMatch.group(1)!.trim().toLowerCase();
            final targetGameLabel = descMatch.group(2)!.trim();
            final targetGameKey = normalizeGameKey(targetGameLabel);
            final txUserUuidLower = SupabaseService.toUuid(extractedUserId).toLowerCase();
            final txUserRawLower = extractedUserId.toLowerCase();

            final matchingTeams = teams.where((t) {
              final tGameKey = normalizeGameKey(t.game);
              if (tGameKey != targetGameKey) return false;
              final tName = t.name.trim().toLowerCase();
              final tNameWithTag = '${t.name.trim()} [${t.tag.trim()}]'.toLowerCase();
              if (tName != targetTeamLabel && tNameWithTag != targetTeamLabel) {
                return false;
              }
              final isUserInTeam = t.isLeader(extractedUserId!) ||
                  t.isMember(extractedUserId) ||
                  SupabaseService.toUuid(t.leaderId).toLowerCase() == txUserUuidLower ||
                  t.cappedMembers.any((m) =>
                      m.trim().toLowerCase() == txUserRawLower ||
                      SupabaseService.toUuid(m.trim()).toLowerCase() == txUserUuidLower);
              return isUserInTeam;
            }).toList();

            if (matchingTeams.length == 1) {
              extractedTeamId = matchingTeams.first.id.trim();
              extractedGameRaw ??= targetGameKey;
            }
          }
        }

        if (extractedTeamId != null &&
            extractedTeamId.isNotEmpty &&
            (extractedGameRaw == null || extractedGameRaw.isEmpty)) {
          final tidUuid = SupabaseService.toUuid(extractedTeamId).toLowerCase();
          final tidRaw = extractedTeamId.toLowerCase();
          for (final t in teams) {
            if (t.id.trim().toLowerCase() == tidRaw ||
                SupabaseService.toUuid(t.id.trim()).toLowerCase() == tidUuid) {
              extractedGameRaw = normalizeGameKey(t.game);
              break;
            }
          }
        }

        if (extractedTeamId == null ||
            extractedTeamId.isEmpty ||
            extractedUserId == null ||
            extractedUserId.isEmpty ||
            extractedGameRaw == null ||
            extractedGameRaw.isEmpty) {
          continue;
        }

        // Only filter by weekly cycle window when explicitly evaluating a historical weekly cycle.
        // Live Team Wallet balance (`forDate == null`) preserves all contributions across cycles.
        if (isHistoricalWeekWindow) {
          if (extractedWeekKey != null &&
              extractedWeekKey.isNotEmpty &&
              extractedWeekKey != weekKey) {
            continue;
          }
          final int txMs = extractedContribUtcMs ?? parseUtcMs(r['created_at']);
          if (txMs > 0) {
            if (txMs < weekStartMs || txMs > weekEndMs) {
              continue;
            }
          } else if (extractedWeekKey == null || extractedWeekKey != weekKey) {
            continue;
          }
        }

        final txTeamUuid = SupabaseService.toUuid(extractedTeamId).toLowerCase();
        String txUserUuid = canonicalizeUserUuid(extractedUserId);
        if (!rosterCanonicalUuids.contains(txUserUuid) &&
            extractedRawUserId != null &&
            extractedRawUserId.isNotEmpty) {
          final String altUuid = canonicalizeUserUuid(extractedRawUserId);
          if (rosterCanonicalUuids.contains(altUuid)) {
            txUserUuid = altUuid;
          }
        }
        final txGameKey = normalizeGameKey(extractedGameRaw);

        // Only apply delivered-reward cycle cutoff during historical weekly ranking windows;
        // live Team Wallet coins remain preserved until actually spent on tournament entries.
        if (isHistoricalWeekWindow) {
          final bool hasReset = teamHasDeliveredReset[txTeamUuid] == true;
          final int cutoffMs = teamResetCutoffMs[txTeamUuid] ?? 0;
          if (hasReset) {
            final int effectiveTxMs =
                extractedContribUtcMs ?? parseUtcMs(r['created_at']);
            if (effectiveTxMs <= 0 || effectiveTxMs <= cutoffMs) {
              continue;
            }
          }
        }

        final tupleKey = '$txTeamUuid|$txGameKey|$txUserUuid';
        if (isContribution) {
          txContribByExactTuple[tupleKey] =
              (txContribByExactTuple[tupleKey] ?? 0) + activityAmount;
        } else if (isTeamFeeDeduct) {
          txDeductByExactTuple[tupleKey] =
              (txDeductByExactTuple[tupleKey] ?? 0) + activityAmount;
        } else if (isTeamFeeRefund) {
          txRefundByExactTuple[tupleKey] =
              (txRefundByExactTuple[tupleKey] ?? 0) + activityAmount;
        }
      }
    } catch (e) {
      debugPrint('[TeamService] _getTeamsWeeklyContributionsByMember Supabase query note: $e');
    }

    // 3. Populate each team's member map strictly for (teamUuid, teamGameKey, memberUuid)
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
      final oldKeys = prefs
          .getKeys()
          .where((k) =>
              k.startsWith('weekly_user_contrib_') ||
              k.startsWith('weekly_team_member_'))
          .toList();
      for (final k in oldKeys) {
        await prefs.remove(k);
      }
    } catch (_) {}

    for (final t in teams) {
      final rawTid = t.id.trim().toLowerCase();
      if (rawTid.isEmpty) continue;
      final teamUuid = SupabaseService.toUuid(t.id.trim()).toLowerCase();
      final teamGameKey = normalizeGameKey(t.game);
      final memberMap = resultByTeam[teamUuid];
      if (memberMap == null) continue;

      final roster = <String>[];
      if (t.leaderId.trim().isNotEmpty) roster.add(t.leaderId.trim());
      for (final m in t.cappedMembers) {
        final cleanM = m.trim();
        if (cleanM.isNotEmpty && !roster.contains(cleanM)) {
          roster.add(cleanM);
        }
      }

      final Set<String> rosterMatchedCanonicalUuids = <String>{};
      for (final uid in roster) {
        final uidLower = uid.toLowerCase();
        final rawUuidLower = SupabaseService.toUuid(uid).toLowerCase();
        final userUuid = canonicalizeUserUuid(uid);
        rosterMatchedCanonicalUuids.add(userUuid);
        final tupleKey = '$teamUuid|$teamGameKey|$userUuid';

        final int txContrib = txContribByExactTuple[tupleKey] ?? 0;
        final int tableContrib = tableContribByExactTuple[tupleKey] ?? 0;
        final int baseContrib = txContrib > tableContrib ? txContrib : tableContrib;

        final int txDeduct = txDeductByExactTuple[tupleKey] ?? 0;
        final int txRefund = txRefundByExactTuple[tupleKey] ?? 0;
        final bool hasTxSpendRecord = txDeduct > 0 || txRefund > 0;
        final int txNetSpent = (txDeduct - txRefund).clamp(0, 999999999);
        final int tableNetSpent =
            (tableDeductByExactTuple[tupleKey] ?? 0).clamp(0, 999999999);
        final int effectiveSpent = hasTxSpendRecord ? txNetSpent : tableNetSpent;

        int resolvedCoins = (baseContrib - effectiveSpent).clamp(0, 999999999);

        if (forDate == null && prefs != null) {
          final exactLocalKey =
              'team_wallet_exact_contrib_v4_${teamUuid}_${teamGameKey}_$userUuid';
          if (dbQuerySucceeded) {
            await prefs.setInt(exactLocalKey, resolvedCoins);
          } else {
            final localVal = prefs.getInt(exactLocalKey) ?? 0;
            if (resolvedCoins > 0) {
              if (localVal != resolvedCoins) {
                await prefs.setInt(exactLocalKey, resolvedCoins);
              }
            } else if (localVal > 0) {
              resolvedCoins = localVal;
            }
          }
        }

        memberMap[uid] = resolvedCoins;
        memberMap[uidLower] = resolvedCoins;
        memberMap[rawUuidLower] = resolvedCoins;
        memberMap[userUuid] = resolvedCoins;
      }

      // Track any extra net positive contributions credited to this team by a former/unlinked user
      // so the team's pooled Team Wallet balance never loses credited G-Coins.
      final String teamGamePrefix = '$teamUuid|$teamGameKey|';
      final Set<String> extraUserTuples = <String>{
        ...txContribByExactTuple.keys.where((k) => k.startsWith(teamGamePrefix)),
        ...tableContribByExactTuple.keys.where((k) => k.startsWith(teamGamePrefix)),
      };
      int extraTeamPoolCoins = 0;
      for (final tupleKey in extraUserTuples) {
        final String uPart = tupleKey.substring(teamGamePrefix.length);
        if (rosterMatchedCanonicalUuids.contains(uPart)) continue;
        final int txC = txContribByExactTuple[tupleKey] ?? 0;
        final int tbC = tableContribByExactTuple[tupleKey] ?? 0;
        final int baseC = txC > tbC ? txC : tbC;
        final int txD = txDeductByExactTuple[tupleKey] ?? 0;
        final int txR = txRefundByExactTuple[tupleKey] ?? 0;
        final bool hasSpend = txD > 0 || txR > 0;
        final int spent = hasSpend
            ? (txD - txR).clamp(0, 999999999)
            : (tableDeductByExactTuple[tupleKey] ?? 0).clamp(0, 999999999);
        extraTeamPoolCoins += (baseC - spent).clamp(0, 999999999);
      }
      if (extraTeamPoolCoins > 0) {
        memberMap['__team_pool_extra__'] = extraTeamPoolCoins;
      }
    }

    return resultByTeam;
  }

  /// Computes a team's 4-member Weekly Team Coins summary, current weekly rank in their game,
  /// and itemized breakdown of each member's weekly coin contribution strictly for
  /// (team_id, user_id, game_name).
  Future<Map<String, dynamic>> getTeamWeeklyCoinStats(
    TeamModel team, {
    DateTime? forDate,
  }) async {
    final TeamModel authoritativeTeam = forDate == null
        ? (await _resolveAuthoritativeTeamForEntry(team.id, fallbackGame: team.game) ??
            team)
        : team;
    final normalizedGameDisplay = displayGameLabel(authoritativeTeam.game);
    final leaderboard = await getGameWeeklyLeaderboard(
      normalizedGameDisplay,
      forDate: forDate,
      priorityTeam: authoritativeTeam,
    );
    final teamIdLower = authoritativeTeam.id.trim().toLowerCase();
    final teamUuidLower = SupabaseService.toUuid(authoritativeTeam.id).toLowerCase();

    Map<String, dynamic>? matchedEntry;
    for (final entry in leaderboard) {
      final eId = (entry['teamId'] ?? '').toString().trim().toLowerCase();
      final eUuid = SupabaseService.toUuid(eId).toLowerCase();
      if (eId == teamIdLower || eUuid == teamUuidLower) {
        matchedEntry = Map<String, dynamic>.from(entry);
        break;
      }
    }

    // Evaluate concluded weekly cycle Rank #1 winner AND any persistent 'unclaimed' reward claims
    // across all days/weeks so earned rewards never expire or hide on the next day/week until redeemed.
    bool claimWindowOpen = isWeeklyClaimWindowOpen();
    bool isClaimEligible = false;
    int concludedWeekRank = 0;
    int concludedWeekCoins = 0;
    final String concludedWeekKey = getConcludedWeekKey();
    final String concludedWeekRangeLabel = getConcludedWeekRangeLabel();
    final List<Map<String, dynamic>> unclaimedRewardsForTeam = [];

    if (forDate == null && isWeeklyCompetitionGame(normalizedGameDisplay)) {
      try {
        final String concludedCacheKey =
            '${normalizedGameDisplay.toLowerCase()}_concluded_$concludedWeekKey';
        List<Map<String, dynamic>>? concludedLeaderboard =
            _gameLeaderboardCache[concludedCacheKey];
        if (concludedLeaderboard == null) {
          concludedLeaderboard = await getGameWeeklyLeaderboard(
            normalizedGameDisplay,
            forDate: getConcludedWeekSampleDate(),
            sortByWeeklyCoinsFirst: true,
          );
          _gameLeaderboardCache[concludedCacheKey] = concludedLeaderboard;
        }
        Map<String, dynamic>? concludedTeamEntry;
        for (final entry in concludedLeaderboard) {
          final eId = (entry['teamId'] ?? '').toString().trim().toLowerCase();
          final eUuid = eId.isNotEmpty ? SupabaseService.toUuid(eId).toLowerCase() : '';
          if (eId == teamIdLower || eUuid == teamUuidLower) {
            concludedWeekRank = (entry['weeklyRank'] as num?)?.toInt() ?? 0;
            concludedWeekCoins = (entry['weeklyCoins'] as num?)?.toInt() ?? 0;
            concludedTeamEntry = entry;
            break;
          }
        }

        // ONLY during the post-week-end claim window (Monday UTC), if this team genuinely
        // finished Rank #1 in the strictly concluded week (by weekly coins > 0), ensure
        // persistent 'unclaimed' reward claim records exist for all winning team members.
        if (claimWindowOpen &&
            isConcludedWeeklyCycleKey(concludedWeekKey) &&
            concludedWeekRank == 1 &&
            concludedWeekCoins > 0) {
          final List<String> winnerMembers = <String>[];
          final Set<String> seenWinnerUuids = <String>{};
          void addWinner(String uid) {
            final clean = uid.trim();
            if (clean.isEmpty || winnerMembers.length >= maxTeamMembers) return;
            final uuidLower = SupabaseService.toUuid(clean).toLowerCase();
            if (seenWinnerUuids.add(uuidLower)) {
              winnerMembers.add(clean);
            }
          }

          if (concludedTeamEntry != null && concludedTeamEntry['memberIds'] is List) {
            for (final m in (concludedTeamEntry['memberIds'] as List)) {
              addWinner(m.toString());
            }
          }
          if (team.leaderId.isNotEmpty) addWinner(team.leaderId);
          for (final m in team.cappedMembers) {
            addWinner(m);
          }

          await ensurePersistentUnclaimedWeeklyRewardRecords(
            teamId: team.id,
            teamName: '${team.name} [${team.tag}]',
            gameName: normalizedGameDisplay,
            weekKey: concludedWeekKey,
            memberIds: winnerMembers,
          );
        }
      } catch (_) {}
    }

    // Weekly #1 reward claims are strictly unlocked ONLY during the Monday UTC post-week-end
    // claim window, ONLY when this team finished verified Rank #1 with > 0 concluded weekly
    // coins, and ONLY for active members of this team (completely separate from Tournament Rewards).
    if (forDate == null &&
        claimWindowOpen &&
        concludedWeekRank == 1 &&
        concludedWeekCoins > 0) {
      try {
        final String currentUid = (await SupabaseService.getCurrentUserId() ?? '').trim();
        if (currentUid.isNotEmpty && isUserStrictMemberOfTeam(team, currentUid)) {
          await SupabaseService.warmTournamentsCache();
          final List<Map<String, dynamic>> allRewardRows = [];
          try {
            final rows = await SupabaseService.client
                .from('reward_claims')
                .select()
                .order('created_at', ascending: false)
                .limit(120);
            for (final r in rows) {
              final map = Map<String, dynamic>.from(r);
              SupabaseService.upsertCachedRewardClaim(map);
              allRewardRows.add(map);
            }
          } catch (_) {}
          for (final c in SupabaseService.cachedRewardClaims) {
            allRewardRows.add(Map<String, dynamic>.from(c));
          }

          final qualifying = evaluateQualifyingWeeklyRewardWin(
            team: team,
            allClaims: allRewardRows,
            userId: currentUid,
          );
          if (qualifying['hasUnclaimed'] == true) {
            isClaimEligible = true;
            final Map<String, dynamic>? uClaim =
                qualifying['unclaimedClaim'] as Map<String, dynamic>?;
            if (uClaim != null) {
              unclaimedRewardsForTeam.add(uClaim);
            }
          }
        }
      } catch (_) {}
    }

    if (matchedEntry != null) {
      final res = {
        ...matchedEntry,
        'game': normalizedGameDisplay,
        'totalTeamsInGame': leaderboard.length,
        'weekRangeLabel': getWeekRangeLabel(forDate),
        'weekKey': getWeekCycleKey(forDate),
        'rewardPool': weeklyGameRewardPool,
        'isClaimWindowOpen': claimWindowOpen,
        'isClaimEligible': isClaimEligible,
        'unclaimedRewards': unclaimedRewardsForTeam,
        'unclaimedCount': unclaimedRewardsForTeam.length,
        'concludedWeekRank': concludedWeekRank,
        'concludedWeekCoins': concludedWeekCoins,
        'concludedWeekKey': concludedWeekKey,
        'concludedWeekRangeLabel': concludedWeekRangeLabel,
      };
      if (forDate == null) {
        _storeTeamWeeklyStatsCache(team.id, res);
      }
      return res;
    }

    // If team was not yet in leaderboard snapshot, compute strictly for this team
    final roster = <String>[];
    final seenRosterUuids = <String>{};
    void addRosterMember(String uid) {
      final clean = uid.trim();
      if (clean.isEmpty || roster.length >= maxTeamMembers) return;
      final uuidKey = SupabaseService.toUuid(clean).toLowerCase();
      if (seenRosterUuids.contains(uuidKey)) return;
      seenRosterUuids.add(uuidKey);
      roster.add(clean);
    }

    if (team.leaderId.isNotEmpty) addRosterMember(team.leaderId);
    for (final m in team.cappedMembers) {
      addRosterMember(m);
    }

    final teamWithDisplayGame = team.copyWith(
      game: normalizedGameDisplay,
      members: roster,
    );
    final contribsByTeam = await _getTeamsWeeklyContributionsByMember(
      [teamWithDisplayGame],
      forDate: forDate,
    );
    final memberContribs =
        contribsByTeam[teamUuidLower] ?? contribsByTeam[teamIdLower] ?? const <String, int>{};
    final handlesByUser = await _fetchPublicHandlesForUsers(roster);

    int directTotalWeeklyCoins = 0;
    final List<Map<String, dynamic>> directMemberBreakdown = [];
    final Map<String, String> directMemberNames = {};
    final Map<String, int> directMemberCoins = {};

    for (final uid in roster) {
      final lower = uid.trim().toLowerCase();
      final uuidLower = SupabaseService.toUuid(uid).toLowerCase();
      final earned =
          memberContribs[uid] ?? memberContribs[lower] ?? memberContribs[uuidLower] ?? 0;
      directTotalWeeklyCoins += earned;

      final handleInfo = handlesByUser[lower] ?? handlesByUser[uuidLower];
      final isLeader = team.isLeader(uid);
      final publicHandle = handleInfo?['handle'] ??
          (isLeader ? sanitizePublicHandle(team.leaderName, fallback: 'Leader') : 'Gamer');

      directMemberNames[uid] = publicHandle;
      directMemberCoins[uid] = earned;
      directMemberCoins[lower] = earned;
      directMemberCoins[uuidLower] = earned;

      directMemberBreakdown.add({
        'userId': uid,
        'handle': publicHandle,
        'gamerId': handleInfo?['gamerId'] ?? publicHandle,
        'avatar': handleInfo?['avatar'] ?? '',
        'role': isLeader ? 'Leader' : 'Member',
        'weeklyCoins': earned,
      });
    }

    final memberCount = roster.isNotEmpty ? roster.length : 1;
    final fallbackRes = {
      'teamId': team.id,
      'teamName': team.name,
      'teamTag': team.tag,
      'game': normalizedGameDisplay,
      'weeklyCoins': directTotalWeeklyCoins,
      'weeklyRank': leaderboard.isEmpty ? 1 : (leaderboard.length + 1),
      'totalTeamsInGame': leaderboard.isEmpty ? 1 : (leaderboard.length + 1),
      'memberCount': memberCount,
      'equalRewardShare': (weeklyGameRewardPool / memberCount).floor(),
      'rewardPool': weeklyGameRewardPool,
      'weekRangeLabel': getWeekRangeLabel(forDate),
      'weekKey': getWeekCycleKey(forDate),
      'isClaimWindowOpen': claimWindowOpen,
      'isClaimEligible': isClaimEligible,
      'unclaimedRewards': unclaimedRewardsForTeam,
      'unclaimedCount': unclaimedRewardsForTeam.length,
      'concludedWeekRank': concludedWeekRank,
      'concludedWeekCoins': concludedWeekCoins,
      'concludedWeekKey': concludedWeekKey,
      'concludedWeekRangeLabel': concludedWeekRangeLabel,
      'memberIds': roster,
      'memberNames': directMemberNames,
      'memberCoins': directMemberCoins,
      'memberBreakdown': directMemberBreakdown,
    };
    if (forDate == null) {
      _storeTeamWeeklyStatsCache(team.id, fallbackRes);
    }
    return fallbackRes;
  }

  /// Returns the Per-Game Weekly Team Coins Leaderboard for [game].
  /// Each team's total coins and each member's contribution badge are strictly the sum
  /// of records matching that exact (team_id, user_id, game_name).
  Future<List<Map<String, dynamic>>> getGameWeeklyLeaderboard(
    String game, {
    DateTime? forDate,
    bool sortByWeeklyCoinsFirst = false,
    TeamModel? priorityTeam,
  }) async {
    try {
      final String? filterArg = (game.isEmpty || game == 'All') ? null : game;
      List<TeamModel> rawTeams =
          getCachedAllTeams(gameFilter: filterArg) ?? const <TeamModel>[];
      if (rawTeams.isEmpty) {
        rawTeams = await _fetchAllTeamsEnriched(gameFilter: filterArg);
      } else {
        // Trigger background refresh of _allTeamsCache without blocking leaderboard rendering
        unawaited(_fetchAllTeamsEnriched(gameFilter: filterArg));
      }
      if (rawTeams.isEmpty && priorityTeam == null) return [];

      // Normalize every team's display game label ('PUBG Mobile' instead of 'BGMI', 'Free Fire')
      final allTeams = rawTeams
          .map((t) => t.copyWith(game: displayGameLabel(t.game)))
          .toList();

      // Inject/override with fresh authoritative priorityTeam so newly joined squad members
      // (e.g., 4th player) are NEVER missing from Team Wallet & Leaderboard calculations.
      if (priorityTeam != null) {
        final normalizedPriority =
            priorityTeam.copyWith(game: displayGameLabel(priorityTeam.game));
        final pIdLower = normalizedPriority.id.trim().toLowerCase();
        final pUuidLower =
            SupabaseService.toUuid(normalizedPriority.id.trim()).toLowerCase();
        final int idx = allTeams.indexWhere((t) {
          final tidLower = t.id.trim().toLowerCase();
          return tidLower == pIdLower ||
              SupabaseService.toUuid(t.id.trim()).toLowerCase() == pUuidLower;
        });
        if (idx >= 0) {
          allTeams[idx] = normalizedPriority;
        } else {
          allTeams.add(normalizedPriority);
        }
      }

      final allMemberIds = <String>{};
      for (final t in allTeams) {
        if (t.leaderId.isNotEmpty) allMemberIds.add(t.leaderId);
        for (final m in t.cappedMembers) {
          if (m.isNotEmpty) allMemberIds.add(m);
        }
      }

      final parallelResults = await Future.wait([
        _getTeamsWeeklyContributionsByMember(
          allTeams,
          forDate: forDate,
        ),
        _fetchPublicHandlesForUsers(allMemberIds.toList()),
      ]);
      final contribsByTeam = parallelResults[0] as Map<String, Map<String, int>>;
      final handlesByUser = parallelResults[1] as Map<String, Map<String, String>>;

      final List<Map<String, dynamic>> entries = [];
      for (final t in allTeams) {
        final roster = <String>[];
        final seenUuids = <String>{};
        void addMember(String uid) {
          final clean = uid.trim();
          if (clean.isEmpty || roster.length >= maxTeamMembers) return;
          final uuidKey = SupabaseService.toUuid(clean).toLowerCase();
          if (seenUuids.contains(uuidKey)) return;
          seenUuids.add(uuidKey);
          roster.add(clean);
        }

        if (t.leaderId.isNotEmpty) addMember(t.leaderId);
        for (final m in t.cappedMembers) {
          addMember(m);
        }

        final tIdLower = t.id.trim().toLowerCase();
        final tUuidLower = SupabaseService.toUuid(t.id.trim()).toLowerCase();
        final teamMemberContribs =
            contribsByTeam[tUuidLower] ?? contribsByTeam[tIdLower] ?? const <String, int>{};

        int teamWeeklyTotal = 0;
        final List<Map<String, dynamic>> memberBreakdown = [];
        final Map<String, String> memberNamesMap = {};
        final Map<String, int> memberCoinsMap = {};

        for (final uid in roster) {
          final lower = uid.trim().toLowerCase();
          final uuidLower = SupabaseService.toUuid(uid).toLowerCase();
          final earned = teamMemberContribs[uid] ??
              teamMemberContribs[lower] ??
              teamMemberContribs[uuidLower] ??
              0;
          teamWeeklyTotal += earned;

          final handleInfo = handlesByUser[lower] ?? handlesByUser[uuidLower];
          final isLeader = t.isLeader(uid);
          final publicHandle = handleInfo?['handle'] ??
              (isLeader ? sanitizePublicHandle(t.leaderName, fallback: 'Leader') : 'Gamer');

          memberNamesMap[uid] = publicHandle;
          memberNamesMap[lower] = publicHandle;
          memberNamesMap[uuidLower] = publicHandle;

          memberCoinsMap[uid] = earned;
          memberCoinsMap[lower] = earned;
          memberCoinsMap[uuidLower] = earned;

          memberBreakdown.add({
            'userId': uid,
            'handle': publicHandle,
            'gamerId': handleInfo?['gamerId'] ?? publicHandle,
            'avatar': handleInfo?['avatar'] ?? '',
            'role': isLeader ? 'Leader' : 'Member',
            'weeklyCoins': earned,
          });
        }
        teamWeeklyTotal +=
            (teamMemberContribs['__team_pool_extra__'] ?? 0).clamp(0, 999999999);

        final mCount = roster.isNotEmpty ? roster.length : 1;
        final displayGame = displayGameLabel(t.game);
        final enrichedTeam = t.copyWith(
          game: displayGame,
          members: roster,
          memberNames: memberNamesMap,
          weeklyCoins: teamWeeklyTotal,
          memberWeeklyCoins: memberCoinsMap,
        );

        entries.add({
          'team': enrichedTeam,
          'teamId': t.id,
          'teamName': t.name,
          'teamTag': t.tag,
          'game': displayGame,
          'wins': t.wins,
          'points': t.points,
          'weeklyCoins': teamWeeklyTotal,
          'memberCount': mCount,
          'maxMembers': maxTeamMembers,
          'equalRewardShare': (weeklyGameRewardPool / mCount).floor(),
          'rewardPool': weeklyGameRewardPool,
          'leaderHandle': sanitizePublicHandle(t.leaderName, fallback: 'Leader'),
          'memberIds': roster,
          'memberNames': memberNamesMap,
          'memberCoins': memberCoinsMap,
          'memberBreakdown': memberBreakdown,
        });
      }

      // For concluded weekly cycles or explicit weekly-coin ranking, strictly rank by weeklyCoins
      // descending first so tournament win points (+25 pts / +1 win) can never promote a team
      // to concluded weekly #1 or unlock weekly rewards.
      final bool rankByWeeklyCoinsFirst = sortByWeeklyCoinsFirst || forDate != null;
      entries.sort((a, b) {
        if (rankByWeeklyCoinsFirst) {
          final coinComp = ((b['weeklyCoins'] as int?) ?? 0)
              .compareTo((a['weeklyCoins'] as int?) ?? 0);
          if (coinComp != 0) return coinComp;
          final ptComp = ((b['points'] as int?) ?? 0)
              .compareTo((a['points'] as int?) ?? 0);
          if (ptComp != 0) return ptComp;
          return ((b['wins'] as int?) ?? 0)
              .compareTo((a['wins'] as int?) ?? 0);
        }
        final ptComp = ((b['points'] as int?) ?? 0)
            .compareTo((a['points'] as int?) ?? 0);
        if (ptComp != 0) return ptComp;
        final winComp = ((b['wins'] as int?) ?? 0)
            .compareTo((a['wins'] as int?) ?? 0);
        if (winComp != 0) return winComp;
        return ((b['weeklyCoins'] as int?) ?? 0)
            .compareTo((a['weeklyCoins'] as int?) ?? 0);
      });

      for (int i = 0; i < entries.length; i++) {
        final rank = i + 1;
        entries[i]['weeklyRank'] = rank;
        entries[i]['rank'] = rank;
        entries[i]['totalTeamsInGame'] = entries.length;
        entries[i]['weekRangeLabel'] = getWeekRangeLabel(forDate);
        entries[i]['weekKey'] = getWeekCycleKey(forDate);
        final currentTeam = entries[i]['team'];
        if (currentTeam is TeamModel) {
          entries[i]['team'] = currentTeam.copyWith(weeklyRank: rank);
        }
        if (forDate == null) {
          final tid = (entries[i]['teamId'] ?? '').toString();
          if (tid.isNotEmpty) {
            final existingCached = getCachedTeamWeeklyStats(tid);
            if (existingCached != null) {
              for (final preserveKey in const [
                'isClaimEligible',
                'isClaimWindowOpen',
                'unclaimedRewards',
                'unclaimedCount',
                'concludedWeekRank',
                'concludedWeekCoins',
                'concludedWeekKey',
                'concludedWeekRangeLabel',
              ]) {
                if (existingCached.containsKey(preserveKey) &&
                    !entries[i].containsKey(preserveKey)) {
                  entries[i][preserveKey] = existingCached[preserveKey];
                }
              }
            }
            _storeTeamWeeklyStatsCache(tid, entries[i]);
          }
        }
      }

      if (forDate == null) {
        _gameLeaderboardCache[game.trim()] = entries;
        _gameLeaderboardCache[game.trim().toLowerCase()] = entries;
      }
      return entries;
    } catch (e) {
      debugPrint('[TeamService] getGameWeeklyLeaderboard error: $e');
      return getCachedGameWeeklyLeaderboard(game) ?? [];
    }
  }

  /// At the end of each 7-day weekly cycle, identifies the #1 team with the highest weekly coins
  /// in Free Fire and PUBG Mobile separately, divides that game's 1,500 PKR equivalent in-game
  /// currency reward equally among that winning #1 team's active members (up to 4 members),
  /// and records the reward distribution in their redemption/transaction history with clear labels.
  static bool _isCheckingWeeklyRewards = false;
  Future<void> checkAndDistributeWeeklyGameRewards() async {
    if (_isCheckingWeeklyRewards) return;
    if (!isWeeklyClaimWindowOpen()) return;
    _isCheckingWeeklyRewards = true;

    try {
      await _ensureWeeklyCycleReset();
      final prefs = await SharedPreferences.getInstance();
      final currentWeekStart = getWeekStartUtc();
      final previousWeekDate = currentWeekStart.subtract(const Duration(days: 3));
      final prevWeekKey = getWeekCycleKey(previousWeekDate);
      if (!isConcludedWeeklyCycleKey(prevWeekKey) ||
          prevWeekKey != getConcludedWeekKey()) {
        return;
      }
      final prevWeekLabel = getWeekRangeLabel(previousWeekDate);

      for (final game in supportedGames) {
        final gameSlug = game.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '_');
        final payoutRefId = 'weekly_top1_${prevWeekKey}_$gameSlug';
        final localPaidKey = 'paid_$payoutRefId';

        if (prefs.getBool(localPaidKey) == true) {
          continue;
        }

        // Check if already distributed in Supabase coin_transactions
        bool alreadyPaidInDb = false;
        try {
          final existingTx = await SupabaseService.client
              .from('coin_transactions')
              .select('id')
              .or('room_id.eq.$payoutRefId,reference_id.eq.$payoutRefId')
              .eq('type', 'weekly_team_reward')
              .limit(1);
          if (existingTx is List && existingTx.isNotEmpty) {
            alreadyPaidInDb = true;
          }
        } catch (_) {}

        if (alreadyPaidInDb) {
          await prefs.setBool(localPaidKey, true);
          continue;
        }

        // Evaluate previous week's leaderboard for this specific game (Free Fire or PUBG Mobile)
        final prevGameLeaderboard = await getGameWeeklyLeaderboard(
          game,
          forDate: previousWeekDate,
          sortByWeeklyCoinsFirst: true,
        );
        if (prevGameLeaderboard.isEmpty) continue;

        final topTeamEntry = prevGameLeaderboard.first;
        final topWeeklyCoins = (topTeamEntry['weeklyCoins'] as int?) ?? 0;
        if (topWeeklyCoins <= 0) {
          // Mark checked if no team contributed coins in that week for this game
          await prefs.setBool(localPaidKey, true);
          continue;
        }

        final String winningTeamId = (topTeamEntry['teamId'] ?? '').toString();
        final winningTeamName = (topTeamEntry['teamName'] ?? 'Team').toString();
        final winningTeamTag = (topTeamEntry['teamTag'] ?? '').toString();
        final List<String> memberIds = List<String>.from(topTeamEntry['memberIds'] ?? <String>[])
            .take(maxTeamMembers)
            .toList();

        if (memberIds.isEmpty) continue;

        final int memberCount = memberIds.length.clamp(1, maxTeamMembers);
        final int equalPkrShare = getEqualPkrShare(memberCount);
        final String currencyLabel = getGameCurrencyLabel(game);

        // Create/store a persistent claim record for each winning member with status = 'unclaimed',
        // redeemed_at = null tied to that reward/week so it never disappears on the next day/week
        // until the user actually redeems it.
        await ensurePersistentUnclaimedWeeklyRewardRecords(
          teamId: winningTeamId,
          teamName: '$winningTeamName [$winningTeamTag]',
          gameName: game,
          weekKey: prevWeekKey,
          memberIds: memberIds,
        );

        if (equalPkrShare > 0) {
          for (final uid in memberIds) {
            try {
              await CoinWalletService.updateCoins(
                userId: uid,
                amount: equalPkrShare,
                type: 'weekly_team_reward',
                roomId: payoutRefId,
                title: '🏆 Weekly #1 Team Prize ($game • $equalPkrShare PKR $currencyLabel)',
                description:
                    'Equal Share (1/$memberCount of $weeklyGameRewardPkr PKR Equivalent in $currencyLabel) • #1 Team "$winningTeamName [$winningTeamTag]" in $game ($prevWeekLabel • $topWeeklyCoins Weekly Team Coins)',
              );

              try {
                await NotificationService().sendNotification(
                  userId: uid,
                  type: 'weekly_team_reward',
                  title: '🏆 Weekly #1 Team in $game! ($equalPkrShare PKR $currencyLabel)',
                  body:
                      'Your team "$winningTeamName" finished Rank #1 in $game for $prevWeekLabel! Your equal share ($equalPkrShare PKR equivalent in $currencyLabel • 1/$memberCount of 1,500 PKR) has been awarded and is ready to redeem.',
                  priority: 'high',
                );
              } catch (_) {}
            } catch (e) {
              debugPrint('[TeamService] Weekly reward payout error for $uid: $e');
            }
          }
        }

        await prefs.setBool(localPaidKey, true);
      }
    } catch (e) {
      debugPrint('[TeamService] checkAndDistributeWeeklyGameRewards error: $e');
    } finally {
      _isCheckingWeeklyRewards = false;
    }
  }

  /// Ensures a persistent `unclaimed` reward claim record (`status = 'unclaimed'`, `redeemed_at = null`)
  /// exists in `public.reward_claims` (and local cache) for each member of a Rank #1 team for [weekKey].
  /// Never overwrites an existing redeemed/pending/delivered record for `(user_id, game_name, week_key)`.
  Future<void> ensurePersistentUnclaimedWeeklyRewardRecords({
    required String teamId,
    required String teamName,
    required String gameName,
    required String weekKey,
    required List<String> memberIds,
  }) async {
    final String cleanWeekKey = weekKey.trim();
    if (cleanWeekKey.isEmpty ||
        memberIds.isEmpty ||
        !isWeeklyClaimWindowOpen() ||
        cleanWeekKey != getConcludedWeekKey() ||
        !isConcludedWeeklyCycleKey(cleanWeekKey)) {
      return;
    }

    final String normalizedGame = normalizeGameKey(gameName);
    final int memberCount = memberIds.length.clamp(1, maxTeamMembers);
    final int equalPkrShare = getEqualPkrShare(memberCount);
    final String rewardLabel = getConsistentRewardLabelForShare(gameName, equalPkrShare);

    // Fetch existing claims for this game and weekKey so we never duplicate or overwrite redeemed claims
    final List<Map<String, dynamic>> existingRows = [];
    try {
      final rows = await SupabaseService.client
          .from('reward_claims')
          .select()
          .eq('game_name', normalizedGame)
          .order('created_at', ascending: false)
          .limit(200);
      for (final r in rows) {
        existingRows.add(Map<String, dynamic>.from(r));
      }
    } catch (_) {}
    for (final c in SupabaseService.cachedRewardClaims) {
      existingRows.add(Map<String, dynamic>.from(c));
    }

    for (final rawUid in memberIds) {
      final String cleanUid = rawUid.trim();
      if (cleanUid.isEmpty) continue;
      final String cleanUuidLower = SupabaseService.toUuid(cleanUid).toLowerCase();

      Map<String, dynamic>? existingForMember;
      for (final row in existingRows) {
        final String rUid = (row['user_id'] ?? '').toString().trim();
        if (rUid.isEmpty) continue;
        final bool sameUser = rUid.toLowerCase() == cleanUid.toLowerCase() ||
            SupabaseService.toUuid(rUid).toLowerCase() == cleanUuidLower;
        if (!sameUser) continue;

        final String rGame = normalizeGameKey((row['game_name'] ?? '').toString());
        if (rGame.isNotEmpty && rGame != normalizedGame) continue;

        final String rWeek = (row['week_key'] ?? '').toString().trim();
        final String baseWeek = rWeek.contains('_r') ? rWeek.split('_r').first : rWeek;
        if (baseWeek == cleanWeekKey) {
          final String rStatus = (row['status'] ?? '').toString().trim().toLowerCase();
          if (rStatus != 'rejected') {
            existingForMember = row;
            break;
          }
        }
      }

      if (existingForMember != null) {
        SupabaseService.upsertCachedRewardClaim(existingForMember);
        continue;
      }

      final String shortWeek = cleanWeekKey.replaceAll(RegExp(r'[^0-9A-Za-z]'), '');
      final String shortUid = cleanUuidLower.replaceAll('-', '');
      final String deterministicCode =
          '#RW-U${shortWeek.length > 6 ? shortWeek.substring(shortWeek.length - 6) : shortWeek}-${shortUid.length > 4 ? shortUid.substring(0, 4).toUpperCase() : shortUid.toUpperCase()}';

      final String? currentAuthUid = await SupabaseService.ensureAuthenticatedUserId();
      final bool isAuthenticatedSelf = currentAuthUid != null &&
          currentAuthUid.isNotEmpty &&
          (cleanUid.toLowerCase() == currentAuthUid.toLowerCase() ||
              cleanUuidLower == SupabaseService.toUuid(currentAuthUid).toLowerCase());

      final Map<String, dynamic> unclaimedPayload = {
        'claim_code': deterministicCode,
        'user_id': isAuthenticatedSelf ? currentAuthUid : cleanUid,
        'team_id': teamId,
        'team_name': teamName,
        'week_key': cleanWeekKey,
        'game_name': normalizedGame,
        'player_uid': 'UNCLAIMED',
        'player_ign': '',
        'reward_label': rewardLabel,
        'share_amount_pkr': equalPkrShare,
        'status': 'unclaimed',
      };

      // RLS on public.reward_claims enforces auth.uid() = user_id on INSERT;
      // only write the authenticated user's own row to Supabase and keep teammates cached locally.
      if (isAuthenticatedSelf) {
        try {
          final inserted = await SupabaseService.client
              .from('reward_claims')
              .insert(unclaimedPayload)
              .select();
          if (inserted.isNotEmpty) {
            final rowMap = Map<String, dynamic>.from(inserted.first);
            rowMap['redeemed_at'] = null;
            SupabaseService.upsertCachedRewardClaim(rowMap);
            continue;
          }
        } catch (_) {}
      }

      // Always keep in memory cache even if offline or RLS restricts inserting for other members
      SupabaseService.upsertCachedRewardClaim({
        ...unclaimedPayload,
        'redeemed_at': null,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
    }
  }

  /// Returns all persistent `unclaimed` reward records (`status == 'unclaimed'`) for [team] or [userId]
  /// in [gameName], across any concluded week or subsequent week.
  Future<List<Map<String, dynamic>>> getUnclaimedWeeklyRewardsForTeamOrUser({
    required TeamModel team,
    required String gameName,
    String? userId,
  }) async {
    final String normalizedGame = normalizeGameKey(gameName);
    final String cleanUid = (userId ?? '').trim();
    final String cleanUuidLower =
        cleanUid.isNotEmpty ? SupabaseService.toUuid(cleanUid).toLowerCase() : '';
    final String teamIdLower = team.id.trim().toLowerCase();
    final String teamUuidLower =
        teamIdLower.isNotEmpty ? SupabaseService.toUuid(team.id.trim()).toLowerCase() : '';

    final Set<String> teamMemberUuids = {};
    if (team.leaderId.trim().isNotEmpty) {
      teamMemberUuids.add(SupabaseService.toUuid(team.leaderId.trim()).toLowerCase());
    }
    for (final m in team.cappedMembers) {
      if (m.trim().isNotEmpty) {
        teamMemberUuids.add(SupabaseService.toUuid(m.trim()).toLowerCase());
      }
    }

    final List<Map<String, dynamic>> candidateClaims = [];
    try {
      final rows = await SupabaseService.client
          .from('reward_claims')
          .select()
          .eq('game_name', normalizedGame)
          .eq('status', 'unclaimed')
          .order('created_at', ascending: true)
          .limit(100);
      for (final r in rows) {
        final map = Map<String, dynamic>.from(r);
        SupabaseService.upsertCachedRewardClaim(map);
        if (!isWinProofSubmissionRow(map) && !isTournamentRewardClaimRow(map)) {
          candidateClaims.add(map);
        }
      }
    } catch (_) {}

    for (final cached in SupabaseService.cachedRewardClaims) {
      if (isUnclaimedRewardClaim(cached) && !isTournamentRewardClaimRow(cached)) {
        candidateClaims.add(Map<String, dynamic>.from(cached));
      }
    }

    // Also filter out any week where the same user already has a redeemed/submitted weekly claim
    final Set<String> redeemedUserWeekKeys = {};
    for (final cached in SupabaseService.cachedRewardClaims) {
      if (isTournamentRewardClaimRow(cached) || isWinProofSubmissionRow(cached)) {
        continue;
      }
      if (isRedeemedOrSubmittedClaim(cached)) {
        final String u = (cached['user_id'] ?? '').toString().trim();
        final String g = normalizeGameKey((cached['game_name'] ?? '').toString());
        final String w = (cached['week_key'] ?? '').toString().trim().split('_r').first;
        if (u.isNotEmpty && w.isNotEmpty) {
          redeemedUserWeekKeys.add('${SupabaseService.toUuid(u).toLowerCase()}|$g|$w');
        }
      }
    }

    final List<Map<String, dynamic>> result = [];
    final Set<String> seenKeys = {};

    if (!isWeeklyClaimWindowOpen()) return [];
    final String activeConcludedWeekKey = getConcludedWeekKey();
    if (!isConcludedWeeklyCycleKey(activeConcludedWeekKey)) return [];
    if (cleanUid.isNotEmpty && !isUserStrictMemberOfTeam(team, cleanUid)) {
      return [];
    }

    for (final row in candidateClaims) {
      if (isWinProofSubmissionRow(row) || isTournamentRewardClaimRow(row)) continue;
      if (!isUnclaimedRewardClaim(row)) continue;
      final String rGame = normalizeGameKey((row['game_name'] ?? '').toString());
      if (rGame.isNotEmpty && rGame != normalizedGame) continue;

      final String rUid = (row['user_id'] ?? '').toString().trim();
      final String rUuidLower =
          rUid.isNotEmpty ? SupabaseService.toUuid(rUid).toLowerCase() : '';
      final String rTid = (row['team_id'] ?? '').toString().trim().toLowerCase();
      final String rTidUuid =
          rTid.isNotEmpty ? SupabaseService.toUuid(rTid).toLowerCase() : '';

      final bool matchesUser = cleanUuidLower.isNotEmpty &&
          (rUid.toLowerCase() == cleanUid.toLowerCase() || rUuidLower == cleanUuidLower);
      final bool matchesTeam = (rTid.isNotEmpty &&
              (rTid == teamIdLower || rTidUuid == teamUuidLower)) ||
          (rUuidLower.isNotEmpty && teamMemberUuids.contains(rUuidLower));

      if (!matchesUser && !matchesTeam) continue;

      final String rWeek = (row['week_key'] ?? '').toString().trim().split('_r').first;
      if (rWeek.isEmpty ||
          rWeek != activeConcludedWeekKey ||
          !isConcludedWeeklyCycleKey(rWeek)) {
        continue;
      }
      final String dedupKey = '$rUuidLower|$normalizedGame|$rWeek';
      if (redeemedUserWeekKeys.contains(dedupKey)) continue;
      if (seenKeys.add(dedupKey)) {
        result.add(row);
      }
    }

    return result;
  }

  /// Checks whether [userId] has already redeemed (`pending`, `claimed`, `processing`, or `delivered`)
  /// the weekly reward for [gameName] and [weekKey].
  Future<bool> hasUserRedeemedWeeklyReward({
    required String userId,
    required String gameName,
    required String weekKey,
  }) async {
    final String cleanUid = userId.trim();
    final String cleanWeek = weekKey.trim().split('_r').first;
    if (cleanUid.isEmpty || cleanWeek.isEmpty) return false;
    final String cleanUuidLower = SupabaseService.toUuid(cleanUid).toLowerCase();
    final String normalizedGame = normalizeGameKey(gameName);

    final List<Map<String, dynamic>> rowsToCheck = [];
    try {
      final rows = await SupabaseService.client
          .from('reward_claims')
          .select()
          .eq('user_id', cleanUid)
          .eq('game_name', normalizedGame)
          .order('created_at', ascending: false)
          .limit(30);
      for (final r in rows) {
        final map = Map<String, dynamic>.from(r);
        SupabaseService.upsertCachedRewardClaim(map);
        rowsToCheck.add(map);
      }
    } catch (_) {}
    for (final c in SupabaseService.cachedRewardClaims) {
      rowsToCheck.add(c);
    }

    for (final row in rowsToCheck) {
      if (isWinProofSubmissionRow(row) || isTournamentRewardClaimRow(row)) continue;
      final String rUid = (row['user_id'] ?? '').toString().trim();
      if (rUid.isEmpty) continue;
      final bool sameUser = rUid.toLowerCase() == cleanUid.toLowerCase() ||
          SupabaseService.toUuid(rUid).toLowerCase() == cleanUuidLower;
      if (!sameUser) continue;

      final String rGame = normalizeGameKey((row['game_name'] ?? '').toString());
      if (rGame.isNotEmpty && rGame != normalizedGame) continue;

      final String rWeek = (row['week_key'] ?? '').toString().trim().split('_r').first;
      if (rWeek != cleanWeek) continue;

      if (isRedeemedOrSubmittedClaim(row)) {
        return true;
      }
    }
    return false;
  }
}

// Top-level helpers for backwards compatibility
Future<bool> updateTeam({
  required String teamId,
  required String name,
  required String tag,
  File? newLogoFile,
  required String game,
  required String description,
  required String requirements,
}) =>
    TeamService().updateTeam(
      teamId: teamId,
      name: name,
      tag: tag,
      newLogoFile: newLogoFile,
      game: game,
      description: description,
      requirements: requirements,
    );

Future<String> deleteTeam({
  required String teamId,
  String? currentUserId,
}) =>
    TeamService().deleteTeam(
      teamId: teamId,
      currentUserId: currentUserId,
    );
