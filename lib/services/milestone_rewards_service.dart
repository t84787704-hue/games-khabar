// ===============================================================================
// MILESTONE & MISSION REWARDS SERVICE
// File: lib/services/milestone_rewards_service.dart
//
// Independent requirement-based UC / Diamonds rewards system:
// - Tracks real live user activity progress (Completed Matches, Active Squad
//   Attendance, Check-in & Ad Consistency, Verified Referrals) from Supabase.
// - Strictly unlocks claims ONLY when all milestone requirements are satisfied.
// - Submits claims into `public.reward_claims` with `mission_<tier>_<YYYY-MM>`
//   keys and `#MSN-...` claim codes for the Admin Verification Queue
//   (`pending` -> `approved` -> `sent`), completely independent of tournament
//   entry-fee payouts and Weekly #1 Team Rewards.
// ===============================================================================

import 'dart:math';
import 'package:flutter/material.dart';
import '../models/team_model.dart';
import 'coin_earning_schedule_service.dart';
import 'coin_wallet_service.dart';
import 'gamer_social_service.dart';
import 'supabase_service.dart';
import 'team_service.dart';

enum MilestoneClaimStatus {
  locked,
  unlocked,
  pending,
  approved,
  sent,
  rejected,
}

class MilestoneRequirementProgress {
  final String id;
  final String label;
  final String shortLabel;
  final int currentValue;
  final int targetValue;
  final IconData icon;

  const MilestoneRequirementProgress({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.currentValue,
    required this.targetValue,
    required this.icon,
  });

  bool get isMet => currentValue >= targetValue;
  double get progressFraction =>
      targetValue <= 0 ? 1.0 : (currentValue / targetValue).clamp(0.0, 1.0);
  int get remaining => max(0, targetValue - currentValue);
}

class MilestoneUserProgress {
  final int completedMatches;
  final int squadAttendance;
  final int checkInDays;
  final int adsWatched;
  final int verifiedReferrals;
  final DateTime fetchedAt;

  const MilestoneUserProgress({
    required this.completedMatches,
    required this.squadAttendance,
    required this.checkInDays,
    required this.adsWatched,
    required this.verifiedReferrals,
    required this.fetchedAt,
  });

  static final MilestoneUserProgress empty = MilestoneUserProgress(
    completedMatches: 0,
    squadAttendance: 0,
    checkInDays: 0,
    adsWatched: 0,
    verifiedReferrals: 0,
    fetchedAt: DateTime.fromMillisecondsSinceEpoch(0),
  );
}

class MilestoneRewardTier {
  final String id;
  final int tierNumber;
  final String title;
  final String badgeLabel;
  final String freeFireRewardLabel;
  final String pubgRewardLabel;
  final int freeFireSharePkr;
  final int pubgSharePkr;
  final int requiredMatches;
  final int requiredSquadAttendance;
  final int requiredCheckInDays;
  final int requiredAdsWatched;
  final int requiredReferrals;
  final Color accentColor;

  const MilestoneRewardTier({
    required this.id,
    required this.tierNumber,
    required this.title,
    required this.badgeLabel,
    required this.freeFireRewardLabel,
    required this.pubgRewardLabel,
    required this.freeFireSharePkr,
    required this.pubgSharePkr,
    required this.requiredMatches,
    required this.requiredSquadAttendance,
    required this.requiredCheckInDays,
    required this.requiredAdsWatched,
    required this.requiredReferrals,
    required this.accentColor,
  });

  String rewardLabelForGame(String game) {
    final lower = game.trim().toLowerCase();
    return (lower.contains('pubg') || lower.contains('bgmi'))
        ? pubgRewardLabel
        : freeFireRewardLabel;
  }

  int valuePkrForGame(String game) {
    final lower = game.trim().toLowerCase();
    return (lower.contains('pubg') || lower.contains('bgmi'))
        ? pubgSharePkr
        : freeFireSharePkr;
  }

  List<MilestoneRequirementProgress> buildRequirements(
    MilestoneUserProgress progress,
  ) {
    return [
      MilestoneRequirementProgress(
        id: 'matches',
        label: 'Completed Matches',
        shortLabel: 'Matches',
        currentValue: progress.completedMatches,
        targetValue: requiredMatches,
        icon: Icons.sports_esports_rounded,
      ),
      MilestoneRequirementProgress(
        id: 'squad',
        label: 'Active Squad Attendance',
        shortLabel: 'Squad Activity',
        currentValue: progress.squadAttendance,
        targetValue: requiredSquadAttendance,
        icon: Icons.groups_rounded,
      ),
      MilestoneRequirementProgress(
        id: 'checkins',
        label: 'Daily Check-in Consistency',
        shortLabel: 'Check-ins',
        currentValue: progress.checkInDays,
        targetValue: requiredCheckInDays,
        icon: Icons.local_fire_department_rounded,
      ),
      MilestoneRequirementProgress(
        id: 'ads',
        label: 'Sponsored Video Ads Completed',
        shortLabel: 'Video Ads',
        currentValue: progress.adsWatched,
        targetValue: requiredAdsWatched,
        icon: Icons.play_circle_fill_rounded,
      ),
      MilestoneRequirementProgress(
        id: 'referrals',
        label: 'Verified Referrals',
        shortLabel: 'Referrals',
        currentValue: progress.verifiedReferrals,
        targetValue: requiredReferrals,
        icon: Icons.person_add_alt_1_rounded,
      ),
    ];
  }

  bool isFullyUnlocked(MilestoneUserProgress progress) {
    return buildRequirements(progress).every((r) => r.isMet);
  }

  int metCount(MilestoneUserProgress progress) {
    return buildRequirements(progress).where((r) => r.isMet).length;
  }

  double overallProgress(MilestoneUserProgress progress) {
    final reqs = buildRequirements(progress);
    if (reqs.isEmpty) return 0.0;
    final sum = reqs.fold<double>(0.0, (acc, r) => acc + r.progressFraction);
    return (sum / reqs.length).clamp(0.0, 1.0);
  }
}

class MilestoneClaimSubmissionResult {
  final bool success;
  final String? claimCode;
  final String? errorMessage;
  final Map<String, dynamic>? claimRow;

  const MilestoneClaimSubmissionResult({
    required this.success,
    this.claimCode,
    this.errorMessage,
    this.claimRow,
  });
}

class MilestoneCurrencyDetails {
  final String rewardType;
  final String currencyType;
  final String currencyAmount;
  final String currencyDisplay;
  final String gameDisplay;

  const MilestoneCurrencyDetails({
    required this.rewardType,
    required this.currencyType,
    required this.currencyAmount,
    required this.currencyDisplay,
    required this.gameDisplay,
  });
}

class MilestoneRewardsService {
  static const List<String> serverRegions = [
    'Asia / Pakistan',
    'Middle East',
    'Europe',
    'North America',
    'India / BGMI',
    'South America',
    'Global / Other',
  ];
  static const List<MilestoneRewardTier> tiers = [
    MilestoneRewardTier(
      id: 'starter',
      tierNumber: 1,
      title: 'Starter Milestone',
      badgeLabel: 'TIER 1',
      freeFireRewardLabel: '130 Diamonds',
      pubgRewardLabel: '60 UC',
      freeFireSharePkr: 375,
      pubgSharePkr: 375,
      requiredMatches: 3,
      requiredSquadAttendance: 1,
      requiredCheckInDays: 3,
      requiredAdsWatched: 5,
      requiredReferrals: 1,
      accentColor: Color(0xFF38BDF8),
    ),
    MilestoneRewardTier(
      id: 'grinder',
      tierNumber: 2,
      title: 'Active Grinder Mission',
      badgeLabel: 'TIER 2',
      freeFireRewardLabel: '200 Diamonds',
      pubgRewardLabel: '120 UC',
      freeFireSharePkr: 500,
      pubgSharePkr: 500,
      requiredMatches: 8,
      requiredSquadAttendance: 3,
      requiredCheckInDays: 5,
      requiredAdsWatched: 12,
      requiredReferrals: 2,
      accentColor: Color(0xFF0EA5E9),
    ),
    MilestoneRewardTier(
      id: 'veteran',
      tierNumber: 3,
      title: 'Squad Veteran Mission',
      badgeLabel: 'TIER 3',
      freeFireRewardLabel: '310 Diamonds',
      pubgRewardLabel: '325 UC',
      freeFireSharePkr: 750,
      pubgSharePkr: 750,
      requiredMatches: 15,
      requiredSquadAttendance: 6,
      requiredCheckInDays: 7,
      requiredAdsWatched: 25,
      requiredReferrals: 4,
      accentColor: Color(0xFF8B5CF6),
    ),
    MilestoneRewardTier(
      id: 'elite',
      tierNumber: 4,
      title: 'Elite Milestone Master',
      badgeLabel: 'TIER 4',
      freeFireRewardLabel: '520 Diamonds',
      pubgRewardLabel: '660 UC',
      freeFireSharePkr: 1500,
      pubgSharePkr: 1500,
      requiredMatches: 25,
      requiredSquadAttendance: 10,
      requiredCheckInDays: 14,
      requiredAdsWatched: 40,
      requiredReferrals: 6,
      accentColor: Color(0xFF10B981),
    ),
  ];

  static final Map<String, MilestoneUserProgress> _progressCache = {};
  static final Map<String, Future<MilestoneUserProgress>> _inFlightProgress = {};
  static final ValueNotifier<int> revisionNotifier = ValueNotifier<int>(0);

  static String currentCycleKey([DateTime? nowUtc]) {
    final dt = (nowUtc ?? DateTime.now()).toUtc();
    return '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
  }

  static String buildMissionWeekKey(
    String tierId, {
    String? cycleKey,
  }) {
    final cleanTier = tierId.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '');
    final cycle = (cycleKey ?? currentCycleKey()).trim();
    return 'mission_${cleanTier}_$cycle';
  }

  static String normalizeBaseMissionWeekKey(String rawWeekKey) {
    final trimmed = rawWeekKey.trim().toLowerCase();
    if (trimmed.contains('_r')) {
      return trimmed.split('_r').first.trim();
    }
    return trimmed;
  }

  static bool isMilestoneClaimRow(Map<String, dynamic>? claim) {
    if (claim == null) return false;
    final String rewardType =
        (claim['reward_type'] ?? '').toString().trim().toLowerCase();
    final String wk = (claim['week_key'] ?? '').toString().trim().toLowerCase();
    final String code =
        (claim['claim_code'] ?? '').toString().trim().toUpperCase();
    final String note =
        (claim['admin_note'] ?? '').toString().trim().toUpperCase();
    final String label =
        (claim['reward_label'] ?? '').toString().trim().toLowerCase();
    return rewardType == 'game_currency' ||
        note.contains('REWARD_TYPE=GAME_CURRENCY') ||
        wk.startsWith('mission_') ||
        code.startsWith('#MSN-') ||
        note.startsWith('MILESTONE|') ||
        label.contains('milestone') ||
        label.contains('mission');
  }

  /// Normalizes verification queue statuses into: `pending`, `approved`, `sent`, `rejected`.
  static String normalizeQueueStatus(dynamic rawStatus) {
    final s = (rawStatus ?? 'pending').toString().trim().toLowerCase();
    if (s == 'sent' || s == 'delivered' || s == 'completed') {
      return 'sent';
    }
    if (s == 'approved' || s == 'verified') {
      return 'approved';
    }
    if (s.contains('reject') || s == 'declined' || s == 'cancelled') {
      return 'rejected';
    }
    return 'pending';
  }

  static String normalizeGameKey(String game) {
    final lower = game.trim().toLowerCase();
    if (lower.contains('pubg') || lower.contains('bgmi')) {
      return 'pubg_mobile';
    }
    return 'free_fire';
  }

  static String displayGameName(String rawGame) {
    final lower = rawGame.trim().toLowerCase();
    if (lower.contains('pubg') || lower.contains('bgmi')) {
      return 'PUBG Mobile';
    }
    return 'Free Fire';
  }

  static MilestoneRewardTier? findTierForClaim(Map<String, dynamic> claim) {
    final wk = normalizeBaseMissionWeekKey((claim['week_key'] ?? '').toString());
    for (final tier in tiers) {
      if (wk.startsWith('mission_${tier.id}_')) {
        return tier;
      }
    }
    final note = (claim['admin_note'] ?? '').toString();
    final match = RegExp(r'tier=([a-z0-9_]+)', caseSensitive: false).firstMatch(note);
    if (match != null) {
      final tid = (match.group(1) ?? '').toLowerCase();
      for (final tier in tiers) {
        if (tier.id == tid) return tier;
      }
    }
    return null;
  }

  /// Parses pipe-delimited key=value tags stored inside `admin_note`
  /// (e.g. `MILESTONE|tier=starter|reward_type=game_currency|server=Asia / Pakistan|order_ref=ORD-123`).
  static Map<String, String> parseAdminNoteTags(Map<String, dynamic> claim) {
    final raw = (claim['admin_note'] ?? '').toString().trim();
    final Map<String, String> kv = {};
    if (raw.isEmpty) return kv;
    final parts = raw.split('|');
    for (final part in parts) {
      final trimmed = part.trim();
      if (trimmed.isEmpty || trimmed.toUpperCase() == 'MILESTONE') continue;
      final idx = trimmed.indexOf('=');
      if (idx > 0) {
        final key = trimmed.substring(0, idx).trim().toLowerCase();
        final value = trimmed.substring(idx + 1).trim();
        if (key.isNotEmpty && value.isNotEmpty) {
          kv[key] = value;
        }
      }
    }
    return kv;
  }

  /// Safely sanitizes a tag value so pipe/newline delimiters never corrupt `admin_note`.
  static String _sanitizeTagValue(String raw) {
    return raw
        .replaceAll('|', '/')
        .replaceAll('\n', ' ')
        .replaceAll('\r', ' ')
        .trim();
  }

  /// Merges [updates] into a `MILESTONE|...` `admin_note` while preserving existing
  /// verification counters (`tier`, `matches`, `squad`, `checkins`, `ads`, `refs`)
  /// and guaranteeing `reward_type=game_currency`.
  static String composeAdminNoteWithTags(
    String existingAdminNote,
    Map<String, String?> updates,
  ) {
    final existingTrimmed = existingAdminNote.trim();
    final Map<String, String> ordered = {};
    if (existingTrimmed.isNotEmpty) {
      final parts = existingTrimmed.split('|');
      for (final part in parts) {
        final trimmed = part.trim();
        if (trimmed.isEmpty || trimmed.toUpperCase() == 'MILESTONE') continue;
        final idx = trimmed.indexOf('=');
        if (idx > 0) {
          final k = trimmed.substring(0, idx).trim().toLowerCase();
          final v = trimmed.substring(idx + 1).trim();
          if (k.isNotEmpty && v.isNotEmpty) {
            ordered[k] = v;
          }
        }
      }
    }

    ordered.putIfAbsent('reward_type', () => 'game_currency');
    updates.forEach((rawKey, rawVal) {
      final k = rawKey.trim().toLowerCase();
      if (k.isEmpty) return;
      final cleanVal = rawVal == null ? '' : _sanitizeTagValue(rawVal);
      if (cleanVal.isEmpty) {
        ordered.remove(k);
      } else {
        ordered[k] = cleanVal;
      }
    });

    final buffer = StringBuffer('MILESTONE');
    ordered.forEach((k, v) {
      buffer.write('|$k=$v');
    });
    return buffer.toString();
  }

  /// Resolves game currency type (e.g., `UC`, `Diamonds`), amount (e.g., `60`, `130`),
  /// display label (`60 UC`), and game display name for a milestone / game-currency claim.
  static MilestoneCurrencyDetails extractCurrencyDetails(
    Map<String, dynamic> claim,
  ) {
    final tags = parseAdminNoteTags(claim);
    final rawGame = (claim['game_name'] ?? '').toString().trim();
    final gameDisplay = displayGameName(rawGame);
    final rewardLabel = (claim['reward_label'] ?? '').toString().trim();
    final tier = findTierForClaim(claim);

    String currencyType =
        (claim['currency_type'] ?? tags['currency'] ?? '').toString().trim();
    String currencyAmount =
        (claim['currency_amount'] ?? tags['amount'] ?? '').toString().trim();

    if (currencyType.isEmpty || currencyAmount.isEmpty) {
      final sourceText = rewardLabel.isNotEmpty
          ? rewardLabel
          : (tier?.rewardLabelForGame(gameDisplay) ?? '');
      final match = RegExp(
        r'(\d[\d,]*)\s*(UC|Diamonds?|CP|VP|Gems?|Tokens?|Coins?)',
        caseSensitive: false,
      ).firstMatch(sourceText);
      if (match != null) {
        if (currencyAmount.isEmpty) {
          currencyAmount = (match.group(1) ?? '').replaceAll(',', '').trim();
        }
        if (currencyType.isEmpty) {
          final rawCur = (match.group(2) ?? '').trim();
          if (rawCur.toLowerCase() == 'uc') {
            currencyType = 'UC';
          } else if (rawCur.toLowerCase().startsWith('diamond')) {
            currencyType = 'Diamonds';
          } else {
            currencyType = rawCur;
          }
        }
      }
    }

    if (currencyType.isEmpty) {
      final lowerGame = gameDisplay.toLowerCase();
      currencyType =
          (lowerGame.contains('pubg') || lowerGame.contains('bgmi'))
              ? 'UC'
              : 'Diamonds';
    }

    final String currencyDisplay = currencyAmount.isNotEmpty
        ? '$currencyAmount $currencyType'
        : (rewardLabel.isNotEmpty ? rewardLabel : currencyType);

    final String rewardType =
        (claim['reward_type'] ?? tags['reward_type'] ?? 'game_currency')
            .toString()
            .trim()
            .toLowerCase();

    return MilestoneCurrencyDetails(
      rewardType: rewardType.isEmpty ? 'game_currency' : rewardType,
      currencyType: currencyType,
      currencyAmount: currencyAmount,
      currencyDisplay: currencyDisplay,
      gameDisplay: gameDisplay,
    );
  }

  /// Extracts the player's Server / Region from either an explicit column or `admin_note`.
  static String extractServerRegion(Map<String, dynamic> claim) {
    final direct =
        (claim['server_region'] ?? claim['game_server'] ?? claim['region'] ?? '')
            .toString()
            .trim();
    if (direct.isNotEmpty) return direct;
    final tags = parseAdminNoteTags(claim);
    return (tags['server'] ?? tags['region'] ?? '').trim();
  }

  /// Extracts the admin's optional Order ID / Top-Up Reference Note from either an
  /// explicit column or `admin_note`.
  static String extractOrderReference(Map<String, dynamic> claim) {
    final direct =
        (claim['order_reference'] ?? claim['order_id'] ?? claim['reference_note'] ?? '')
            .toString()
            .trim();
    if (direct.isNotEmpty) return direct;
    final tags = parseAdminNoteTags(claim);
    return (tags['order_ref'] ?? tags['order_id'] ?? tags['ref'] ?? '').trim();
  }

  /// Returns true if any required in-game delivery field (`player_uid`, `player_ign`,
  /// or `server_region`) is missing or placeholder on a milestone claim.
  static bool hasMissingInGameDetails(Map<String, dynamic> claim) {
    final uid = (claim['player_uid'] ?? '').toString().trim();
    final ign = (claim['player_ign'] ?? '').toString().trim();
    final server = extractServerRegion(claim);
    bool isEmptyOrPlaceholder(String s) {
      final upper = s.toUpperCase();
      return s.isEmpty ||
          upper == 'PENDING' ||
          upper == 'PENDING_DETAILS' ||
          upper == 'N/A' ||
          upper == '-';
    }

    return isEmptyOrPlaceholder(uid) ||
        isEmptyOrPlaceholder(ign) ||
        isEmptyOrPlaceholder(server);
  }

  /// Extracts a human-readable verification summary from a milestone claim's `admin_note`.
  static String formatVerificationSummary(Map<String, dynamic> claim) {
    final kv = parseAdminNoteTags(claim);
    if (kv.isEmpty) return '';
    final List<String> pieces = [];
    if (kv['matches'] != null) pieces.add('Matches: ${kv['matches']}');
    if (kv['squad'] != null) pieces.add('Squad: ${kv['squad']}');
    if (kv['checkins'] != null) pieces.add('Check-ins: ${kv['checkins']}');
    if (kv['ads'] != null) pieces.add('Ads: ${kv['ads']}');
    if (kv['refs'] != null) pieces.add('Referrals: ${kv['refs']}');
    return pieces.join(' • ');
  }

  static MilestoneUserProgress? getCachedProgress(String userId) {
    final cleanId = userId.trim();
    if (cleanId.isEmpty) return null;
    return _progressCache[cleanId];
  }

  static void invalidateProgressCache([String? userId]) {
    if (userId != null && userId.trim().isNotEmpty) {
      _progressCache.remove(userId.trim());
    } else {
      _progressCache.clear();
    }
    revisionNotifier.value = revisionNotifier.value + 1;
  }

  static Future<MilestoneUserProgress> fetchUserProgress(
    String userId, {
    List<TeamModel> activeTeams = const [],
    DailyCheckInStreakState? localCheckInState,
    RewardedAdScheduleState? localAdState,
    bool forceRefresh = false,
  }) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return MilestoneUserProgress.empty;

    if (!forceRefresh) {
      final cached = _progressCache[cleanUid];
      if (cached != null &&
          DateTime.now().difference(cached.fetchedAt).inSeconds < 20) {
        return _mergeLocalProgress(
          cached,
          activeTeams: activeTeams,
          localCheckInState: localCheckInState,
          localAdState: localAdState,
        );
      }
      final inflight = _inFlightProgress[cleanUid];
      if (inflight != null) return inflight;
    }

    final future = _loadLiveProgressFromSupabase(
      cleanUid,
      activeTeams: activeTeams,
      localCheckInState: localCheckInState,
      localAdState: localAdState,
    );
    _inFlightProgress[cleanUid] = future;
    try {
      final res = await future;
      _progressCache[cleanUid] = res;
      return res;
    } finally {
      _inFlightProgress.remove(cleanUid);
    }
  }

  static MilestoneUserProgress _mergeLocalProgress(
    MilestoneUserProgress base, {
    List<TeamModel> activeTeams = const [],
    DailyCheckInStreakState? localCheckInState,
    RewardedAdScheduleState? localAdState,
  }) {
    int teamMatches = 0;
    for (final t in activeTeams) {
      teamMatches = max(teamMatches, max(t.wins, t.points ~/ 25));
    }
    final int squadFloor = activeTeams.isNotEmpty ? activeTeams.length : 0;
    final int checkInFloor = localCheckInState?.completedDaysInCycle ?? 0;
    final int adFloor = localAdState?.adsWatchedToday ?? 0;

    return MilestoneUserProgress(
      completedMatches: max(base.completedMatches, teamMatches),
      squadAttendance: max(base.squadAttendance, squadFloor),
      checkInDays: max(base.checkInDays, checkInFloor),
      adsWatched: max(base.adsWatched, adFloor),
      verifiedReferrals: base.verifiedReferrals,
      fetchedAt: base.fetchedAt,
    );
  }

  static Future<MilestoneUserProgress> _loadLiveProgressFromSupabase(
    String cleanUid, {
    List<TeamModel> activeTeams = const [],
    DailyCheckInStreakState? localCheckInState,
    RewardedAdScheduleState? localAdState,
  }) async {
    final String uuidId = SupabaseService.toUuid(cleanUid);
    final Set<String> candidateUserIds = <String>{
      cleanUid,
      if (uuidId.isNotEmpty) uuidId,
    };

    String resolvedRowId = '';
    String resolvedRowUid = '';
    String username = '';
    int userMatchesPlayed = 0;
    int userWins = 0;

    // 1. Fetch user profile row via parameterized `.eq()` queries
    try {
      Map<String, dynamic>? userRow;
      try {
        userRow = await SupabaseService.client
            .from('users')
            .select()
            .eq('id', cleanUid)
            .limit(1)
            .maybeSingle();
      } catch (_) {}
      if (userRow == null) {
        try {
          userRow = await SupabaseService.client
              .from('users')
              .select()
              .eq('uid', cleanUid)
              .limit(1)
              .maybeSingle();
        } catch (_) {}
      }
      if (userRow == null && uuidId.isNotEmpty && uuidId != cleanUid) {
        try {
          userRow = await SupabaseService.client
              .from('users')
              .select()
              .eq('id', uuidId)
              .limit(1)
              .maybeSingle();
        } catch (_) {}
      }

      if (userRow != null) {
        resolvedRowId = (userRow['id'] ?? '').toString().trim();
        resolvedRowUid = (userRow['uid'] ?? '').toString().trim();
        username = (userRow['username'] ?? '').toString().trim().toLowerCase();
        userMatchesPlayed =
            (userRow['matches_played'] as num?)?.toInt() ??
            (userRow['matchesPlayed'] as num?)?.toInt() ??
            0;
        userWins =
            (userRow['wins'] as num?)?.toInt() ??
            (userRow['tournaments_won'] as num?)?.toInt() ??
            0;
        if (resolvedRowId.isNotEmpty) candidateUserIds.add(resolvedRowId);
        if (resolvedRowUid.isNotEmpty) candidateUserIds.add(resolvedRowUid);
      }
    } catch (e) {
      debugPrint('[MilestoneRewards] User row lookup warning: $e');
    }

    final List<String> idList = candidateUserIds.where((e) => e.isNotEmpty).toList();
    final Set<String> selfIdsLower = idList.map((e) => e.toLowerCase()).toSet();

    // 2. Completed Matches (from tournament_registrations + user/team match stats)
    final Set<String> participatedTournamentIds = <String>{};
    try {
      if (idList.isNotEmpty) {
        final regRows = await SupabaseService.client
            .from('tournament_registrations')
            .select('id, tournament_id, status')
            .inFilter('user_id', idList);
        for (final r in (regRows as List)) {
          if (r is! Map) continue;
          final st = (r['status'] ?? '').toString().trim().toLowerCase();
          if (st == 'cancelled' || st == 'rejected' || st == 'removed') continue;
          final tid = (r['tournament_id'] ?? r['id'] ?? '').toString().trim();
          if (tid.isNotEmpty) participatedTournamentIds.add(tid);
        }
      }
    } catch (_) {}

    final List<String> teamIds = activeTeams
        .map((t) => t.id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (teamIds.isNotEmpty) {
      try {
        final teamRegRows = await SupabaseService.client
            .from('tournament_registrations')
            .select('id, tournament_id, status')
            .inFilter('team_id', teamIds);
        for (final r in (teamRegRows as List)) {
          if (r is! Map) continue;
          final st = (r['status'] ?? '').toString().trim().toLowerCase();
          if (st == 'cancelled' || st == 'rejected' || st == 'removed') continue;
          final tid = (r['tournament_id'] ?? r['id'] ?? '').toString().trim();
          if (tid.isNotEmpty) participatedTournamentIds.add(tid);
        }
      } catch (_) {}
    }

    int teamMatchEstimate = 0;
    for (final t in activeTeams) {
      teamMatchEstimate = max(teamMatchEstimate, max(t.wins, t.points ~/ 25));
    }
    final int completedMatches = max(
      participatedTournamentIds.length,
      max(max(userMatchesPlayed, userWins), teamMatchEstimate),
    );

    // 3. Check-in Consistency, Sponsored Ad Consistency & Squad Activity from coin_transactions
    int checkInCount = localCheckInState?.completedDaysInCycle ?? 0;
    int adsWatchedCount = localAdState?.adsWatchedToday ?? 0;
    int squadTxCount = 0;

    try {
      if (idList.isNotEmpty) {
        final txRows = await SupabaseService.client
            .from('coin_transactions')
            .select('id, type, description, created_at')
            .inFilter('user_id', idList)
            .limit(400);
        int dbCheckIns = 0;
        int dbAds = 0;
        for (final raw in (txRows as List)) {
          if (raw is! Map) continue;
          final type = (raw['type'] ?? '').toString().trim().toLowerCase();
          final desc = (raw['description'] ?? '').toString().trim().toLowerCase();
          if (type == 'daily_bonus' ||
              type == 'daily_checkin' ||
              type == 'check_in' ||
              desc.contains('daily check-in') ||
              desc.contains('check-in streak') ||
              desc.contains('daily bonus')) {
            dbCheckIns++;
          } else if (type == 'ad_watch' ||
              type == 'rewarded_ad' ||
              type == 'video_ad' ||
              type == 'watch_ad' ||
              desc.contains('sponsored video ad') ||
              desc.contains('watched ad') ||
              desc.contains('rewarded ad')) {
            dbAds++;
          } else if (type.contains('team') ||
              type.contains('squad') ||
              desc.contains('team contribution') ||
              desc.contains('squad')) {
            squadTxCount++;
          }
        }
        checkInCount = max(checkInCount, dbCheckIns);
        adsWatchedCount = max(adsWatchedCount, dbAds);
      }
    } catch (e) {
      debugPrint('[MilestoneRewards] coin_transactions scan warning: $e');
    }

    // 4. Active Squad Attendance (team_coin_contributions + active squad membership)
    int squadContribRowsCount = 0;
    try {
      if (idList.isNotEmpty) {
        final contribRows = await SupabaseService.client
            .from('team_coin_contributions')
            .select('id')
            .inFilter('user_id', idList)
            .limit(100);
        squadContribRowsCount = (contribRows as List).length;
      }
    } catch (_) {}

    final int squadAttendance = activeTeams.length +
        max(squadContribRowsCount, squadTxCount);

    // 5. Verified Referrals (distinct non-self users with referred_by matching user's tokens)
    int verifiedReferrals = 0;
    try {
      final walletService = CoinWalletService();
      final Set<String> referralTokens = <String>{
        ...idList,
        walletService.getReferralCode(cleanUid).toUpperCase(),
        if (uuidId.isNotEmpty)
          walletService.getReferralCode(uuidId).toUpperCase(),
        if (resolvedRowId.isNotEmpty)
          walletService.getReferralCode(resolvedRowId).toUpperCase(),
        if (username.isNotEmpty) username,
      }..removeWhere((e) => e.trim().isEmpty);

      final Set<String> referredUserIds = <String>{};
      if (referralTokens.isNotEmpty) {
        try {
          final refRows = await SupabaseService.client
              .from('users')
              .select('id, uid, referred_by')
              .inFilter('referred_by', referralTokens.toList());
          for (final r in (refRows as List)) {
            if (r is! Map) continue;
            final rId = (r['id'] ?? r['uid'] ?? '').toString().trim().toLowerCase();
            final rUid = (r['uid'] ?? r['id'] ?? '').toString().trim().toLowerCase();
            if (rId.isNotEmpty &&
                !selfIdsLower.contains(rId) &&
                !selfIdsLower.contains(rUid)) {
              referredUserIds.add(rId);
            }
          }
        } catch (_) {
          // Fallback parameterized lookup by primary UID
          try {
            final refRows = await SupabaseService.client
                .from('users')
                .select('id')
                .eq('referred_by', cleanUid);
            for (final r in (refRows as List)) {
              if (r is! Map) continue;
              final rId = (r['id'] ?? '').toString().trim().toLowerCase();
              if (rId.isNotEmpty && !selfIdsLower.contains(rId)) {
                referredUserIds.add(rId);
              }
            }
          } catch (_) {}
        }
      }
      verifiedReferrals = referredUserIds.length;
    } catch (e) {
      debugPrint('[MilestoneRewards] Referral count warning: $e');
    }

    return MilestoneUserProgress(
      completedMatches: completedMatches,
      squadAttendance: squadAttendance,
      checkInDays: checkInCount,
      adsWatched: adsWatchedCount,
      verifiedReferrals: verifiedReferrals,
      fetchedAt: DateTime.now(),
    );
  }

  /// Finds the latest submitted claim for a given tier, game, and cycle in `allClaims`.
  static Map<String, dynamic>? findUserClaimForTier({
    required String userId,
    required MilestoneRewardTier tier,
    required String gameName,
    required List<Map<String, dynamic>> allClaims,
    String? cycleKey,
  }) {
    final cleanUid = userId.trim().toLowerCase();
    final cleanUuid = cleanUid.isNotEmpty
        ? SupabaseService.toUuid(cleanUid).toLowerCase()
        : '';
    if (cleanUid.isEmpty) return null;

    final targetBaseWk =
        buildMissionWeekKey(tier.id, cycleKey: cycleKey).toLowerCase();
    final targetGameKey = normalizeGameKey(gameName);

    Map<String, dynamic>? bestMatch;
    DateTime bestTs = DateTime.fromMillisecondsSinceEpoch(0);

    for (final c in allClaims) {
      if (SupabaseService.isRewardClaimDeletedInSession(c)) continue;
      final String cWeek = (c['week_key'] ?? '').toString().trim().toLowerCase();
      if (normalizeBaseMissionWeekKey(cWeek) != targetBaseWk) continue;

      final String cGame = normalizeGameKey((c['game_name'] ?? '').toString());
      if (cGame != targetGameKey) continue;

      final String cUid = (c['user_id'] ?? '').toString().trim().toLowerCase();
      final bool userMatches = cUid == cleanUid ||
          (cleanUuid.isNotEmpty &&
              cUid.isNotEmpty &&
              SupabaseService.toUuid(cUid).toLowerCase() == cleanUuid);
      if (!userMatches) continue;

      final String status = (c['status'] ?? '').toString().trim().toLowerCase();
      if (status == 'deleted' || status == 'unclaimed') continue;

      final ts = DateTime.tryParse(
            (c['delivered_at'] ?? c['updated_at'] ?? c['created_at'] ?? '')
                .toString(),
          ) ??
          DateTime.fromMillisecondsSinceEpoch(0);
      if (bestMatch == null || !ts.isBefore(bestTs)) {
        bestMatch = c;
        bestTs = ts;
      }
    }
    return bestMatch;
  }

  static MilestoneClaimStatus resolveTierStatus({
    required MilestoneRewardTier tier,
    required MilestoneUserProgress progress,
    Map<String, dynamic>? existingClaim,
  }) {
    if (existingClaim != null) {
      final norm = normalizeQueueStatus(existingClaim['status']);
      switch (norm) {
        case 'sent':
          return MilestoneClaimStatus.sent;
        case 'approved':
          return MilestoneClaimStatus.approved;
        case 'pending':
          return MilestoneClaimStatus.pending;
        case 'rejected':
          return MilestoneClaimStatus.rejected;
      }
    }
    return tier.isFullyUnlocked(progress)
        ? MilestoneClaimStatus.unlocked
        : MilestoneClaimStatus.locked;
  }

  /// Validates live server-backed milestone progress and submits a new in-game
  /// currency claim (`reward_type = 'game_currency'`) into `public.reward_claims`
  /// for the Admin In-Game Top-Up / Milestone Queue (`pending` -> `approved` -> `sent`).
  /// Never requests or attaches cash payout accounts (JazzCash / EasyPaisa / Bank).
  static Future<MilestoneClaimSubmissionResult> submitMilestoneClaim({
    required MilestoneRewardTier tier,
    required String gameName,
    required String playerGameUid,
    required String playerGameIgn,
    String serverRegion = '',
    List<TeamModel> activeTeams = const [],
    DailyCheckInStreakState? localCheckInState,
    RewardedAdScheduleState? localAdState,
  }) async {
    final authUser = SupabaseService.client.auth.currentUser;
    if (authUser == null || authUser.id.trim().isEmpty) {
      return const MilestoneClaimSubmissionResult(
        success: false,
        errorMessage: 'Please sign in to submit a milestone reward claim.',
      );
    }

    final String authUid = authUser.id.trim();
    final String cleanGameUid = playerGameUid.trim();
    final String cleanGameIgn = playerGameIgn.trim();
    final String cleanServer = _sanitizeTagValue(
      serverRegion.trim().isNotEmpty ? serverRegion.trim() : serverRegions.first,
    );

    // Input validation
    if (cleanGameUid.length < 5 ||
        cleanGameUid.length > 24 ||
        !RegExp(r'^[a-zA-Z0-9_\-]+$').hasMatch(cleanGameUid)) {
      return const MilestoneClaimSubmissionResult(
        success: false,
        errorMessage: 'Enter a valid in-game Player UID (5–24 characters).',
      );
    }
    if (cleanGameIgn.length < 2 || cleanGameIgn.length > 32) {
      return const MilestoneClaimSubmissionResult(
        success: false,
        errorMessage: 'Enter your valid in-game name (2–32 characters).',
      );
    }

    // Re-verify live progress directly from backend before allowing submission
    final MilestoneUserProgress liveProgress = await fetchUserProgress(
      authUid,
      activeTeams: activeTeams,
      localCheckInState: localCheckInState,
      localAdState: localAdState,
      forceRefresh: true,
    );

    if (!tier.isFullyUnlocked(liveProgress)) {
      final missing = tier
          .buildRequirements(liveProgress)
          .where((r) => !r.isMet)
          .map((r) => '${r.label} (${r.currentValue}/${r.targetValue})')
          .toList();
      return MilestoneClaimSubmissionResult(
        success: false,
        errorMessage:
            'Milestone requirements not met yet: ${missing.isNotEmpty ? missing.first : 'complete all conditions first.'}',
      );
    }

    final String normalizedGameKey = normalizeGameKey(gameName);
    final String displayGame = displayGameName(gameName);
    final String baseMissionWeekKey = buildMissionWeekKey(tier.id);

    // Parameterized duplicate-claim check in public.reward_claims
    bool hasRejectedSameCycle = false;
    try {
      final existingRows = await SupabaseService.client
          .from('reward_claims')
          .select('id, claim_code, week_key, status')
          .eq('user_id', authUid)
          .eq('game_name', normalizedGameKey);
      for (final raw in (existingRows as List)) {
        if (raw is! Map) continue;
        final rowWk =
            normalizeBaseMissionWeekKey((raw['week_key'] ?? '').toString());
        if (rowWk != baseMissionWeekKey.toLowerCase()) continue;
        final st = normalizeQueueStatus(raw['status']);
        if (st == 'rejected') {
          hasRejectedSameCycle = true;
          continue;
        }
        return MilestoneClaimSubmissionResult(
          success: false,
          errorMessage:
              'You already submitted this milestone reward for $displayGame (${raw['claim_code'] ?? 'in review'}).',
        );
      }
    } catch (e) {
      debugPrint('[MilestoneRewards] Duplicate check warning: $e');
    }

    final String effectiveWeekKey = hasRejectedSameCycle
        ? '${baseMissionWeekKey}_r${DateTime.now().millisecondsSinceEpoch.toString().substring(8)}'
        : baseMissionWeekKey;

    final int randNum = 100000 + Random().nextInt(899999);
    final String claimCode = '#MSN-$randNum';
    final String nowIso = DateTime.now().toUtc().toIso8601String();
    final String rawCurrencyPack = tier.rewardLabelForGame(displayGame);
    final String rewardLabel = '$rawCurrencyPack (${tier.title})';
    final currencyDetails = extractCurrencyDetails({
      'game_name': normalizedGameKey,
      'reward_label': rawCurrencyPack,
    });

    TeamModel? matchingTeam;
    for (final t in activeTeams) {
      if (TeamService.isSameNormalizedGame(t.game, displayGame)) {
        matchingTeam = t;
        break;
      }
    }
    matchingTeam ??= activeTeams.isNotEmpty ? activeTeams.first : null;

    final String verificationSnapshot =
        'MILESTONE|tier=${tier.id}'
        '|reward_type=game_currency'
        '|currency=${_sanitizeTagValue(currencyDetails.currencyType)}'
        '|amount=${_sanitizeTagValue(currencyDetails.currencyAmount)}'
        '|server=$cleanServer'
        '|matches=${liveProgress.completedMatches}/${tier.requiredMatches}'
        '|squad=${liveProgress.squadAttendance}/${tier.requiredSquadAttendance}'
        '|checkins=${liveProgress.checkInDays}/${tier.requiredCheckInDays}'
        '|ads=${liveProgress.adsWatched}/${tier.requiredAdsWatched}'
        '|refs=${liveProgress.verifiedReferrals}/${tier.requiredReferrals}';

    final Map<String, dynamic> payload = {
      'claim_code': claimCode,
      'user_id': authUid,
      'team_id': matchingTeam?.id,
      'team_name': matchingTeam != null
          ? '${matchingTeam.name} [${matchingTeam.tag}]'
          : 'Solo Milestone',
      'week_key': effectiveWeekKey,
      'game_name': normalizedGameKey,
      'player_uid': cleanGameUid,
      'player_ign': cleanGameIgn,
      'reward_label': rewardLabel,
      // Milestone rewards are in-game currency top-ups (never PKR cash payouts).
      'share_amount_pkr': 0,
      'status': 'pending',
      'proof_image_url': null,
      'delivered_at': null,
      'admin_note': verificationSnapshot,
      'created_at': nowIso,
    };

    try {
      List<dynamic> inserted = const [];
      try {
        inserted = await SupabaseService.client
            .from('reward_claims')
            .insert(payload)
            .select();
      } catch (firstErr) {
        final lower = firstErr.toString().toLowerCase();
        // If team_id is null and column requires non-null text/uuid, retry with deterministic uuid
        if (payload['team_id'] == null && lower.contains('null')) {
          final retryPayload = {
            ...payload,
            'team_id': GamerSocialService.stringToUuid('milestone_$authUid'),
          };
          inserted = await SupabaseService.client
              .from('reward_claims')
              .insert(retryPayload)
              .select();
        } else {
          rethrow;
        }
      }

      final Map<String, dynamic> savedRow = inserted.isNotEmpty
          ? Map<String, dynamic>.from(inserted.first as Map)
          : Map<String, dynamic>.from(payload);

      SupabaseService.upsertCachedRewardClaim(savedRow);
      revisionNotifier.value = revisionNotifier.value + 1;

      return MilestoneClaimSubmissionResult(
        success: true,
        claimCode: claimCode,
        claimRow: savedRow,
      );
    } catch (e) {
      debugPrint('[MilestoneRewards] Submit claim failed: $e');
      return const MilestoneClaimSubmissionResult(
        success: false,
        errorMessage: 'Could not submit milestone claim right now. Please try again.',
      );
    }
  }

  /// Updates ONLY the player's in-game delivery details (`player_uid`, `player_ign`,
  /// and `server` tag inside `admin_note`) for their own pending/approved milestone
  /// claim. Strictly avoids modifying `status` to comply with
  /// `trg_protect_reward_claims_status` and `public.reward_claims` RLS policies.
  static Future<MilestoneClaimSubmissionResult> updateMilestoneDeliveryDetails({
    required Map<String, dynamic> claim,
    required String playerGameUid,
    required String playerGameIgn,
    required String serverRegion,
  }) async {
    final authUser = SupabaseService.client.auth.currentUser;
    if (authUser == null || authUser.id.trim().isEmpty) {
      return const MilestoneClaimSubmissionResult(
        success: false,
        errorMessage: 'Please sign in to update in-game delivery details.',
      );
    }

    final String authUid = authUser.id.trim();
    final String claimUserId = (claim['user_id'] ?? '').toString().trim();
    if (claimUserId.isNotEmpty &&
        claimUserId.toLowerCase() != authUid.toLowerCase()) {
      return const MilestoneClaimSubmissionResult(
        success: false,
        errorMessage: 'You can only update in-game details on your own claim.',
      );
    }

    final normStatus = normalizeQueueStatus(claim['status']);
    if (normStatus == 'sent' || normStatus == 'rejected') {
      return const MilestoneClaimSubmissionResult(
        success: false,
        errorMessage:
            'In-game delivery details can no longer be edited for this claim.',
      );
    }

    final String cleanGameUid = playerGameUid.trim();
    final String cleanGameIgn = playerGameIgn.trim();
    final String cleanServer = _sanitizeTagValue(serverRegion.trim());

    if (cleanGameUid.length < 5 ||
        cleanGameUid.length > 24 ||
        !RegExp(r'^[a-zA-Z0-9_\-]+$').hasMatch(cleanGameUid)) {
      return const MilestoneClaimSubmissionResult(
        success: false,
        errorMessage: 'Enter a valid in-game Player UID (5–24 characters).',
      );
    }
    if (cleanGameIgn.length < 2 || cleanGameIgn.length > 32) {
      return const MilestoneClaimSubmissionResult(
        success: false,
        errorMessage: 'Enter your valid in-game name (2–32 characters).',
      );
    }
    if (cleanServer.isEmpty) {
      return const MilestoneClaimSubmissionResult(
        success: false,
        errorMessage: 'Please select your game Server / Region.',
      );
    }

    final currencyDetails = extractCurrencyDetails(claim);
    final updatedNote = composeAdminNoteWithTags(
      (claim['admin_note'] ?? '').toString(),
      {
        'reward_type': 'game_currency',
        'currency': currencyDetails.currencyType,
        if (currencyDetails.currencyAmount.isNotEmpty)
          'amount': currencyDetails.currencyAmount,
        'server': cleanServer,
      },
    );

    // IMPORTANT: Never include `status` in user-side updates so
    // `trg_protect_reward_claims_status` stays satisfied.
    final Map<String, dynamic> updatePayload = {
      'player_uid': cleanGameUid,
      'player_ign': cleanGameIgn,
      'admin_note': updatedNote,
    };

    final String claimId = (claim['id'] ?? '').toString().trim();
    final String claimCode = (claim['claim_code'] ?? '').toString().trim();
    final String weekKey = (claim['week_key'] ?? '').toString().trim();

    try {
      List<dynamic> updatedRows = const [];
      if (claimId.isNotEmpty) {
        updatedRows = await SupabaseService.client
            .from('reward_claims')
            .update(updatePayload)
            .eq('id', claimId)
            .eq('user_id', authUid)
            .select();
      } else if (claimCode.isNotEmpty) {
        updatedRows = await SupabaseService.client
            .from('reward_claims')
            .update(updatePayload)
            .eq('claim_code', claimCode)
            .eq('user_id', authUid)
            .select();
      } else if (weekKey.isNotEmpty) {
        updatedRows = await SupabaseService.client
            .from('reward_claims')
            .update(updatePayload)
            .eq('week_key', weekKey)
            .eq('user_id', authUid)
            .select();
      }

      final Map<String, dynamic> mergedRow = updatedRows.isNotEmpty
          ? Map<String, dynamic>.from(updatedRows.first as Map)
          : {
              ...claim,
              ...updatePayload,
            };

      SupabaseService.upsertCachedRewardClaim(mergedRow);
      revisionNotifier.value = revisionNotifier.value + 1;

      return MilestoneClaimSubmissionResult(
        success: true,
        claimCode: (mergedRow['claim_code'] ?? claimCode).toString(),
        claimRow: mergedRow,
      );
    } catch (e) {
      debugPrint('[MilestoneRewards] Update delivery details failed: $e');
      return const MilestoneClaimSubmissionResult(
        success: false,
        errorMessage:
            'Could not save in-game delivery details right now. Please try again.',
      );
    }
  }
}
