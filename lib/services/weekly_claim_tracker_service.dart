// ===============================================================================
// WEEKLY REWARD CLAIM TRACKER SERVICE
// File: lib/services/weekly_claim_tracker_service.dart
//
// Tracks & persists how many times each user, team/squad, and team member has
// claimed a Weekly Reward (Weekly #1 Team Reward or Weekly Reward Tournament)
// during the current week (or any historical week), combining live Supabase
// `public.reward_claims` rows with a durable SharedPreferences mirror so counts
// update instantly on claim submission and survive app restarts.
// ===============================================================================

import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/team_model.dart';
import '../utils/local_time_utils.dart';
import 'supabase_service.dart';
import 'team_service.dart';

class WeeklyClaimRecord {
  final String id;
  final String claimCode;
  final String userId;
  final String userDisplayName;
  final String playerUid;
  final String playerIgn;
  final String teamId;
  final String teamName;
  final String gameKey;
  final String gameLabel;
  final String rewardType; // 'weekly_rank1' | 'tournament'
  final String rewardTypeLabel;
  final String rewardLabel;
  final int shareAmountPkr;
  final String status; // 'pending' | 'delivered' | 'processing' | 'claimed'
  final String rawWeekKey;
  final String claimedWeekKey; // ISO week bucket, e.g. '2026-W50'
  final DateTime? claimedAtUtc;
  final DateTime? deliveredAtUtc;

  const WeeklyClaimRecord({
    required this.id,
    required this.claimCode,
    required this.userId,
    required this.userDisplayName,
    required this.playerUid,
    required this.playerIgn,
    required this.teamId,
    required this.teamName,
    required this.gameKey,
    required this.gameLabel,
    required this.rewardType,
    required this.rewardTypeLabel,
    required this.rewardLabel,
    required this.shareAmountPkr,
    required this.status,
    required this.rawWeekKey,
    required this.claimedWeekKey,
    required this.claimedAtUtc,
    required this.deliveredAtUtc,
  });

  bool get isDelivered => status == 'delivered' || status == 'completed';
  bool get isTournament => rewardType == 'tournament';
}

class UserWeeklyClaimSummary {
  final String userKey;
  final String userId;
  final String displayName;
  final String playerUid;
  final int totalCount;
  final int weeklyRank1Count;
  final int tournamentCount;
  final int deliveredCount;
  final int pendingCount;
  final List<String> games;
  final List<String> teams;
  final DateTime? latestClaimAtUtc;
  final List<WeeklyClaimRecord> claims;

  const UserWeeklyClaimSummary({
    required this.userKey,
    required this.userId,
    required this.displayName,
    required this.playerUid,
    required this.totalCount,
    required this.weeklyRank1Count,
    required this.tournamentCount,
    required this.deliveredCount,
    required this.pendingCount,
    required this.games,
    required this.teams,
    required this.latestClaimAtUtc,
    required this.claims,
  });
}

class MemberWeeklyClaimCount {
  final String userId;
  final String displayName;
  final int count;
  final int deliveredCount;

  const MemberWeeklyClaimCount({
    required this.userId,
    required this.displayName,
    required this.count,
    required this.deliveredCount,
  });
}

class TeamWeeklyClaimSummary {
  final String teamKey;
  final String teamId;
  final String teamName;
  final String gameLabel;
  final int totalCount;
  final int weeklyRank1Count;
  final int tournamentCount;
  final int deliveredCount;
  final int pendingCount;
  final List<MemberWeeklyClaimCount> memberCounts;
  final DateTime? latestClaimAtUtc;
  final List<WeeklyClaimRecord> claims;

  const TeamWeeklyClaimSummary({
    required this.teamKey,
    required this.teamId,
    required this.teamName,
    required this.gameLabel,
    required this.totalCount,
    required this.weeklyRank1Count,
    required this.tournamentCount,
    required this.deliveredCount,
    required this.pendingCount,
    required this.memberCounts,
    required this.latestClaimAtUtc,
    required this.claims,
  });
}

class WeeklyClaimReport {
  final String selectedWeekKey; // ISO week key or 'ALL'
  final String weekRangeLabel;
  final int totalClaims;
  final int uniqueUsers;
  final int uniqueTeams;
  final int weeklyRank1Count;
  final int tournamentCount;
  final int deliveredCount;
  final int pendingCount;
  final List<String> availableWeekKeys;
  final List<String> availableGames;
  final List<UserWeeklyClaimSummary> userSummaries;
  final List<TeamWeeklyClaimSummary> teamSummaries;
  final List<WeeklyClaimRecord> history;

  const WeeklyClaimReport({
    required this.selectedWeekKey,
    required this.weekRangeLabel,
    required this.totalClaims,
    required this.uniqueUsers,
    required this.uniqueTeams,
    required this.weeklyRank1Count,
    required this.tournamentCount,
    required this.deliveredCount,
    required this.pendingCount,
    required this.availableWeekKeys,
    required this.availableGames,
    required this.userSummaries,
    required this.teamSummaries,
    required this.history,
  });
}

class WeeklyClaimTrackerService {
  static const String _prefsKey = 'weekly_reward_claim_tracker_v1';
  static const int _maxStoredEntries = 400;

  static final ValueNotifier<int> revisionNotifier = ValueNotifier<int>(0);
  static final List<Map<String, dynamic>> _persistedLocalClaims =
      <Map<String, dynamic>>[];
  static bool _isLoadedFromPrefs = false;

  /// Ensures locally persisted weekly claim records are hydrated from SharedPreferences.
  static Future<void> ensureLoaded() async {
    if (_isLoadedFromPrefs) return;
    _isLoadedFromPrefs = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _persistedLocalClaims.clear();
          for (final item in decoded) {
            if (item is Map) {
              _persistedLocalClaims.add(Map<String, dynamic>.from(item));
            }
          }
          revisionNotifier.value = revisionNotifier.value + 1;
        }
      }
    } catch (e) {
      debugPrint('[WeeklyClaimTrackerService] load prefs error: $e');
    }
  }

  /// Records and persists a newly submitted Weekly Reward or Tournament Weekly Reward claim
  /// so weekly claim counts for the user and team update immediately and persist across restarts.
  static Future<void> recordClaimSubmitted(Map<String, dynamic> rawClaim) async {
    await ensureLoaded();
    final Map<String, dynamic> copy = Map<String, dynamic>.from(rawClaim);
    final String nowIso = DateTime.now().toUtc().toIso8601String();
    copy['created_at'] = (copy['created_at'] ?? nowIso).toString().trim().isEmpty
        ? nowIso
        : copy['created_at'];
    copy['claimed_week_key'] = resolveClaimedIsoWeekKey(copy);

    final String dedupKey = _claimDedupKey(copy);
    _persistedLocalClaims.removeWhere((e) => _claimDedupKey(e) == dedupKey);
    _persistedLocalClaims.insert(0, copy);
    if (_persistedLocalClaims.length > _maxStoredEntries) {
      _persistedLocalClaims.removeRange(
        _maxStoredEntries,
        _persistedLocalClaims.length,
      );
    }

    revisionNotifier.value = revisionNotifier.value + 1;

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(_persistedLocalClaims));
    } catch (e) {
      debugPrint('[WeeklyClaimTrackerService] save prefs error: $e');
    }
  }

  /// Resolves the ISO week cycle key (e.g. `2026-W50`) in which [claim] was claimed.
  static String resolveClaimedIsoWeekKey(Map<String, dynamic> claim) {
    final String explicitBucket =
        (claim['claimed_week_key'] ?? '').toString().trim();
    if (_isIsoWeekKey(explicitBucket)) {
      return explicitBucket.toUpperCase();
    }

    final DateTime? ts = _parseClaimTimestampUtc(claim);
    if (ts != null) {
      return TeamService.getWeekCycleKey(ts);
    }

    final String rawWk =
        (claim['week_key'] ?? '').toString().trim().split('_r').first.trim();
    if (_isIsoWeekKey(rawWk)) {
      return rawWk.toUpperCase();
    }

    return TeamService.getWeekCycleKey();
  }

  static bool _isIsoWeekKey(String raw) {
    return RegExp(r'^\d{4}-[Ww]\d{2}$').hasMatch(raw.trim());
  }

  static DateTime? _parseClaimTimestampUtc(Map<String, dynamic> claim) {
    for (final field in const [
      'redeemed_at',
      'created_at',
      'updated_at',
      'delivered_at',
    ]) {
      final raw = claim[field];
      if (raw == null) continue;
      final dt = LocalTimeUtils.tryParseLocal(raw)?.toUtc();
      if (dt != null) return dt;
    }
    return null;
  }

  static DateTime? _parseDeliveredAtUtc(Map<String, dynamic> claim) {
    final raw = claim['delivered_at'];
    if (raw == null) return null;
    return LocalTimeUtils.tryParseLocal(raw)?.toUtc();
  }

  static bool _isTrackableClaimRow(Map<String, dynamic> c) {
    if (TeamService.isWinProofSubmissionRow(c)) return false;
    if (TeamService.isMilestoneRewardClaimRow(c)) return false;
    if (TeamService.isDirectPayoutRequestRow(c)) return false;
    if (SupabaseService.isRewardClaimDeletedInSession(c)) return false;

    final String status =
        (c['status'] ?? '').toString().trim().toLowerCase();
    if (status == 'unclaimed' ||
        status == 'rejected' ||
        status == 'declined' ||
        status == 'cancelled' ||
        status == 'deleted') {
      return false;
    }

    final String rawUid =
        (c['player_uid'] ?? '').toString().trim().toUpperCase();
    if (status == 'unclaimed' && (rawUid.isEmpty || rawUid == 'UNCLAIMED')) {
      return false;
    }

    if (!TeamService.isRedeemedOrSubmittedClaim(c) &&
        status != 'delivered' &&
        status != 'completed' &&
        status != 'approved') {
      return false;
    }

    final String userId = (c['user_id'] ?? '').toString().trim();
    final String claimCode = (c['claim_code'] ?? '').toString().trim();
    final String teamName = (c['team_name'] ?? '').toString().trim();
    if (userId.isEmpty && claimCode.isEmpty && teamName.isEmpty) {
      return false;
    }
    return true;
  }

  static String _claimDedupKey(Map<String, dynamic> c) {
    final String id = (c['id'] ?? '').toString().trim().toLowerCase();
    if (id.isNotEmpty) return 'id|$id';
    final String code = (c['claim_code'] ?? '').toString().trim().toLowerCase();
    if (code.isNotEmpty) return 'code|$code';
    final String uid = (c['user_id'] ?? '').toString().trim().toLowerCase();
    final String wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
    final String game = (c['game_name'] ?? '').toString().trim().toLowerCase();
    final String created = (c['created_at'] ?? '').toString().trim().toLowerCase();
    return 'row|$uid|$wk|$game|$created';
  }

  static String _normalizeStatus(String raw) {
    final s = raw.trim().toLowerCase();
    if (s.contains('deliver') || s == 'completed' || s == 'approved' || s == 'sent') {
      return 'delivered';
    }
    if (s == 'processing') return 'processing';
    return 'pending';
  }

  static String _normalizeGameLabel(Map<String, dynamic> c) {
    final raw = (c['game_name'] ?? c['game'] ?? '').toString().trim();
    if (raw.isEmpty) {
      final label = (c['reward_label'] ?? '').toString().toLowerCase();
      if (label.contains('diamond') || label.contains('free fire')) {
        return 'Free Fire';
      }
      if (label.contains('uc') || label.contains('pubg')) {
        return 'PUBG Mobile';
      }
      return 'Other Game';
    }
    final lower = raw.toLowerCase();
    if (lower.contains('pubg') || lower.contains('bgmi')) return 'PUBG Mobile';
    if (lower.contains('free_fire') ||
        lower.contains('free fire') ||
        lower == 'ff') {
      return 'Free Fire';
    }
    return raw
        .replaceAll('_', ' ')
        .split(' ')
        .where((p) => p.isNotEmpty)
        .map((p) => p[0].toUpperCase() + p.substring(1))
        .join(' ');
  }

  static String _resolveRewardType(Map<String, dynamic> c) {
    final String wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
    final String label = (c['reward_label'] ?? '').toString().trim().toLowerCase();
    final String code = (c['claim_code'] ?? '').toString().trim().toUpperCase();
    if (wk.startsWith('tourn_') ||
        label.contains('tournament') ||
        code.startsWith('#TRW')) {
      return 'tournament';
    }
    return 'weekly_rank1';
  }

  static Map<String, Map<String, dynamic>> _buildUserLookupMap() {
    final Map<String, Map<String, dynamic>> lookup = {};
    for (final u in SupabaseService.cachedUsers) {
      final uid = (u['uid'] ?? u['id'] ?? '').toString().trim();
      if (uid.isEmpty) continue;
      lookup[uid.toLowerCase()] = u;
      lookup[SupabaseService.toUuid(uid).toLowerCase()] = u;
    }
    return lookup;
  }

  static List<WeeklyClaimRecord> _normalizeAndMergeClaims(
    List<Map<String, dynamic>> liveClaims,
  ) {
    // Merge live claims first (authoritative DB status/delivered_at), then local persisted mirror
    final Map<String, Map<String, dynamic>> mergedByKey = {};
    final Set<String> seenCodes = <String>{};

    void ingest(Map<String, dynamic> raw) {
      if (!_isTrackableClaimRow(raw)) return;
      final String key = _claimDedupKey(raw);
      final String code =
          (raw['claim_code'] ?? '').toString().trim().toLowerCase();
      if (mergedByKey.containsKey(key)) return;
      if (code.isNotEmpty && seenCodes.contains(code)) return;
      mergedByKey[key] = raw;
      if (code.isNotEmpty) seenCodes.add(code);
    }

    for (final c in liveClaims) {
      ingest(c);
    }
    for (final c in SupabaseService.cachedRewardClaims) {
      ingest(c);
    }
    for (final c in _persistedLocalClaims) {
      ingest(c);
    }

    final userLookup = _buildUserLookupMap();
    final List<WeeklyClaimRecord> records = [];

    for (final c in mergedByKey.values) {
      final String userId = (c['user_id'] ?? '').toString().trim();
      final String userUuidLower =
          userId.isNotEmpty ? SupabaseService.toUuid(userId).toLowerCase() : '';
      final Map<String, dynamic>? userMap =
          userLookup[userId.toLowerCase()] ?? userLookup[userUuidLower];

      final String playerIgn = (c['player_ign'] ?? '').toString().trim();
      final String profileName =
          (userMap?['username'] ?? userMap?['displayName'] ?? userMap?['name'] ?? '')
              .toString()
              .trim();
      final String displayName = profileName.isNotEmpty
          ? profileName
          : (playerIgn.isNotEmpty
              ? playerIgn
              : (userId.length > 8
                  ? 'Player ${userId.substring(0, 8)}'
                  : (userId.isNotEmpty ? userId : 'Unknown Gamer')));

      final String teamId = (c['team_id'] ?? '').toString().trim();
      final String rawTeamName = (c['team_name'] ?? '').toString().trim();
      final String teamName =
          rawTeamName.isNotEmpty ? rawTeamName : 'Solo / Unassigned Team';

      final String gameLabel = _normalizeGameLabel(c);
      final String gameKey = TeamService.normalizeGameKey(gameLabel);
      final String rewardType = _resolveRewardType(c);
      final String rewardTypeLabel = rewardType == 'tournament'
          ? 'Tournament Weekly Reward'
          : 'Weekly #1 Team Reward';
      final String status = _normalizeStatus((c['status'] ?? 'pending').toString());
      final int sharePkr = (c['share_amount_pkr'] as num?)?.toInt() ?? 0;

      records.add(
        WeeklyClaimRecord(
          id: (c['id'] ?? '').toString().trim(),
          claimCode: (c['claim_code'] ?? '').toString().trim(),
          userId: userId,
          userDisplayName: displayName,
          playerUid: (c['player_uid'] ?? '').toString().trim(),
          playerIgn: playerIgn,
          teamId: teamId,
          teamName: teamName,
          gameKey: gameKey,
          gameLabel: gameLabel,
          rewardType: rewardType,
          rewardTypeLabel: rewardTypeLabel,
          rewardLabel: (c['reward_label'] ?? '').toString().trim(),
          shareAmountPkr: sharePkr,
          status: status,
          rawWeekKey: (c['week_key'] ?? '').toString().trim(),
          claimedWeekKey: resolveClaimedIsoWeekKey(c),
          claimedAtUtc: _parseClaimTimestampUtc(c),
          deliveredAtUtc: _parseDeliveredAtUtc(c),
        ),
      );
    }

    records.sort((a, b) {
      final int aMs = a.claimedAtUtc?.millisecondsSinceEpoch ?? 0;
      final int bMs = b.claimedAtUtc?.millisecondsSinceEpoch ?? 0;
      return bMs.compareTo(aMs);
    });

    return records;
  }

  /// Counts how many rewards [userId] has claimed during [weekKey] (defaults to current week).
  static int getUserWeeklyClaimCount(
    String userId,
    List<Map<String, dynamic>> allClaims, {
    String? weekKey,
  }) {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return 0;
    final cleanLower = cleanUid.toLowerCase();
    final cleanUuidLower = SupabaseService.toUuid(cleanUid).toLowerCase();
    final targetWeek = (weekKey ?? TeamService.getWeekCycleKey()).toUpperCase();

    final records = _normalizeAndMergeClaims(allClaims);
    int count = 0;
    for (final r in records) {
      if (r.claimedWeekKey.toUpperCase() != targetWeek) continue;
      final rUid = r.userId.trim();
      if (rUid.isEmpty) continue;
      final rLower = rUid.toLowerCase();
      final rUuidLower = SupabaseService.toUuid(rUid).toLowerCase();
      if (rLower == cleanLower || rUuidLower == cleanUuidLower) {
        count++;
      }
    }
    return count;
  }

  /// Counts how many rewards [team] has claimed during [weekKey] (defaults to current week).
  static int getTeamWeeklyClaimCount(
    TeamModel team,
    List<Map<String, dynamic>> allClaims, {
    String? weekKey,
  }) {
    final targetWeek = (weekKey ?? TeamService.getWeekCycleKey()).toUpperCase();
    final records = _normalizeAndMergeClaims(allClaims);
    int count = 0;
    for (final r in records) {
      if (r.claimedWeekKey.toUpperCase() != targetWeek) continue;
      final bool matchesTeam = TeamService.claimStrictlyMatchesTeam(
        {
          'team_id': r.teamId,
          'team_name': r.teamName,
          'user_id': r.userId,
        },
        team,
      );
      if (matchesTeam) {
        count++;
      }
    }
    return count;
  }

  /// Builds a complete Admin report of weekly reward claim counts and history
  /// broken down by User, Team/Squad (with per-member counts), Game, and Reward Type.
  static WeeklyClaimReport buildReport(
    List<Map<String, dynamic>> liveClaims, {
    String? selectedWeekKey, // null -> current week, 'ALL' -> all weeks
    String gameFilter = 'All',
    String rewardTypeFilter = 'All', // 'All' | 'weekly_rank1' | 'tournament'
    String searchQuery = '',
  }) {
    final String currentWeekKey = TeamService.getWeekCycleKey().toUpperCase();
    final String effectiveWeek =
        (selectedWeekKey == null || selectedWeekKey.trim().isEmpty)
            ? currentWeekKey
            : selectedWeekKey.trim().toUpperCase();

    final List<WeeklyClaimRecord> allRecords = _normalizeAndMergeClaims(liveClaims);

    final Set<String> weekSet = {currentWeekKey};
    final Set<String> gameSet = {'PUBG Mobile', 'Free Fire'};
    for (final r in allRecords) {
      if (r.claimedWeekKey.isNotEmpty) {
        weekSet.add(r.claimedWeekKey.toUpperCase());
      }
      if (r.gameLabel.isNotEmpty) {
        gameSet.add(r.gameLabel);
      }
    }
    final List<String> availableWeeks = weekSet.toList()
      ..sort((a, b) => b.compareTo(a));
    final List<String> availableGames = ['All', ...gameSet.toList()..sort()];

    final String q = searchQuery.trim().toLowerCase();
    final List<WeeklyClaimRecord> filtered = allRecords.where((r) {
      if (effectiveWeek != 'ALL' &&
          r.claimedWeekKey.toUpperCase() != effectiveWeek) {
        return false;
      }
      if (gameFilter != 'All' &&
          r.gameLabel.toLowerCase() != gameFilter.toLowerCase()) {
        return false;
      }
      if (rewardTypeFilter != 'All' && r.rewardType != rewardTypeFilter) {
        return false;
      }
      if (q.isNotEmpty) {
        final haystack =
            '${r.userDisplayName} ${r.playerIgn} ${r.playerUid} ${r.teamName} ${r.claimCode} ${r.gameLabel} ${r.rewardLabel} ${r.rewardTypeLabel}'
                .toLowerCase();
        if (!haystack.contains(q)) return false;
      }
      return true;
    }).toList();

    int weeklyRank1Count = 0;
    int tournamentCount = 0;
    int deliveredCount = 0;
    int pendingCount = 0;

    final Map<String, List<WeeklyClaimRecord>> byUser = {};
    final Map<String, List<WeeklyClaimRecord>> byTeam = {};

    for (final r in filtered) {
      if (r.isTournament) {
        tournamentCount++;
      } else {
        weeklyRank1Count++;
      }
      if (r.isDelivered) {
        deliveredCount++;
      } else {
        pendingCount++;
      }

      final String uKey = r.userId.isNotEmpty
          ? SupabaseService.toUuid(r.userId).toLowerCase()
          : 'ign:${r.playerIgn.toLowerCase()}|${r.playerUid.toLowerCase()}';
      byUser.putIfAbsent(uKey, () => <WeeklyClaimRecord>[]).add(r);

      final String tKey = r.teamId.isNotEmpty
          ? SupabaseService.toUuid(r.teamId).toLowerCase()
          : 'name:${r.teamName.toLowerCase()}';
      byTeam.putIfAbsent(tKey, () => <WeeklyClaimRecord>[]).add(r);
    }

    final List<UserWeeklyClaimSummary> userSummaries = byUser.entries.map((e) {
      final claims = e.value;
      final first = claims.first;
      int w1 = 0;
      int trn = 0;
      int del = 0;
      int pend = 0;
      final Set<String> games = {};
      final Set<String> teams = {};
      DateTime? latest;
      String bestUid = first.playerUid;
      for (final c in claims) {
        if (c.isTournament) {
          trn++;
        } else {
          w1++;
        }
        if (c.isDelivered) {
          del++;
        } else {
          pend++;
        }
        if (c.gameLabel.isNotEmpty) games.add(c.gameLabel);
        if (c.teamName.isNotEmpty) teams.add(c.teamName);
        if (bestUid.isEmpty && c.playerUid.isNotEmpty) bestUid = c.playerUid;
        if (c.claimedAtUtc != null &&
            (latest == null || c.claimedAtUtc!.isAfter(latest))) {
          latest = c.claimedAtUtc;
        }
      }
      return UserWeeklyClaimSummary(
        userKey: e.key,
        userId: first.userId,
        displayName: first.userDisplayName,
        playerUid: bestUid,
        totalCount: claims.length,
        weeklyRank1Count: w1,
        tournamentCount: trn,
        deliveredCount: del,
        pendingCount: pend,
        games: games.toList()..sort(),
        teams: teams.toList()..sort(),
        latestClaimAtUtc: latest,
        claims: claims,
      );
    }).toList()
      ..sort((a, b) {
        final cmp = b.totalCount.compareTo(a.totalCount);
        if (cmp != 0) return cmp;
        final aMs = a.latestClaimAtUtc?.millisecondsSinceEpoch ?? 0;
        final bMs = b.latestClaimAtUtc?.millisecondsSinceEpoch ?? 0;
        return bMs.compareTo(aMs);
      });

    final List<TeamWeeklyClaimSummary> teamSummaries = byTeam.entries.map((e) {
      final claims = e.value;
      final first = claims.first;
      int w1 = 0;
      int trn = 0;
      int del = 0;
      int pend = 0;
      DateTime? latest;
      final Map<String, List<WeeklyClaimRecord>> memberBuckets = {};

      for (final c in claims) {
        if (c.isTournament) {
          trn++;
        } else {
          w1++;
        }
        if (c.isDelivered) {
          del++;
        } else {
          pend++;
        }
        if (c.claimedAtUtc != null &&
            (latest == null || c.claimedAtUtc!.isAfter(latest))) {
          latest = c.claimedAtUtc;
        }
        final mKey = c.userId.isNotEmpty
            ? SupabaseService.toUuid(c.userId).toLowerCase()
            : c.userDisplayName.toLowerCase();
        memberBuckets.putIfAbsent(mKey, () => <WeeklyClaimRecord>[]).add(c);
      }

      final List<MemberWeeklyClaimCount> memberCounts =
          memberBuckets.entries.map((me) {
        final mClaims = me.value;
        final mDel = mClaims.where((x) => x.isDelivered).length;
        return MemberWeeklyClaimCount(
          userId: mClaims.first.userId,
          displayName: mClaims.first.userDisplayName,
          count: mClaims.length,
          deliveredCount: mDel,
        );
      }).toList()
            ..sort((a, b) => b.count.compareTo(a.count));

      return TeamWeeklyClaimSummary(
        teamKey: e.key,
        teamId: first.teamId,
        teamName: first.teamName,
        gameLabel: first.gameLabel,
        totalCount: claims.length,
        weeklyRank1Count: w1,
        tournamentCount: trn,
        deliveredCount: del,
        pendingCount: pend,
        memberCounts: memberCounts,
        latestClaimAtUtc: latest,
        claims: claims,
      );
    }).toList()
      ..sort((a, b) {
        final cmp = b.totalCount.compareTo(a.totalCount);
        if (cmp != 0) return cmp;
        final aMs = a.latestClaimAtUtc?.millisecondsSinceEpoch ?? 0;
        final bMs = b.latestClaimAtUtc?.millisecondsSinceEpoch ?? 0;
        return bMs.compareTo(aMs);
      });

    final String rangeLabel = effectiveWeek == 'ALL'
        ? 'All Recorded Weeks'
        : (effectiveWeek == currentWeekKey
            ? 'Current Week • ${TeamService.getWeekRangeLabel()}'
            : 'Week Cycle $effectiveWeek');

    return WeeklyClaimReport(
      selectedWeekKey: effectiveWeek,
      weekRangeLabel: rangeLabel,
      totalClaims: filtered.length,
      uniqueUsers: userSummaries.length,
      uniqueTeams: teamSummaries.length,
      weeklyRank1Count: weeklyRank1Count,
      tournamentCount: tournamentCount,
      deliveredCount: deliveredCount,
      pendingCount: pendingCount,
      availableWeekKeys: availableWeeks,
      availableGames: availableGames,
      userSummaries: userSummaries,
      teamSummaries: teamSummaries,
      history: filtered,
    );
  }
}
