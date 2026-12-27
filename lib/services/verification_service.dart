// ═══════════════════════════════════════════════════════════════════════════════
// VERIFICATION SERVICE — Official Blue Tick Eligibility & Admin Approval Flow
// File: lib/services/verification_service.dart
//
// Mandatory Blue Tick Eligibility Criteria (ALL 5 required):
//   1. At least 50 Squads (followers in the app)
//   2. At least 100 total posts
//   3. At least 2,000 total likes across posts
//   4. At least 500 comments received from other users on the user's posts
//   5. At least 2 successful referrals
// ═══════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/gamer_user_model.dart';
import '../utils/admin_security.dart';
import 'coin_wallet_service.dart';
import 'gamer_social_service.dart';
import 'notification_service.dart';
import 'supabase_service.dart';
import 'tournament_host_service.dart';

class VerificationUpdateResult {
  final bool success;
  final bool isVerified;
  final bool isRlsDenied;
  final String? errorMessage;

  const VerificationUpdateResult({
    required this.success,
    required this.isVerified,
    this.isRlsDenied = false,
    this.errorMessage,
  });
}

class VerificationRequirementItem {
  final int id;
  final String title;
  final String description;
  final String currentFormatted;
  final String targetFormatted;
  final int currentValue;
  final int targetValue;
  final double progress;
  final bool isMet;
  final String? missingReason;
  final IconData icon;

  const VerificationRequirementItem({
    required this.id,
    required this.title,
    required this.description,
    required this.currentFormatted,
    required this.targetFormatted,
    this.currentValue = 0,
    this.targetValue = 1,
    required this.progress,
    required this.isMet,
    this.missingReason,
    required this.icon,
  });

  int get remainingValue => max(0, targetValue - currentValue);
}

class VerificationApplicationResult {
  final bool success;
  final String status;
  final bool isVerified;
  final String message;
  final List<String> missingRequirements;

  const VerificationApplicationResult({
    required this.success,
    required this.status,
    required this.isVerified,
    required this.message,
    this.missingRequirements = const [],
  });
}

class VerificationStats {
  final int squadsCount;
  final int clipsCount;
  final int squadRoomsCount;
  final int likesReceived;
  final int commentsFromOthersCount;
  final int referralsCount;
  final int reportsCount;
  final int accountAgeDays;
  final bool isProfileComplete;
  final bool isGameIdLinked;
  final bool isRankEligible;
  final bool isKdEligible;

  const VerificationStats({
    this.squadsCount = 0,
    required this.clipsCount,
    this.squadRoomsCount = 0,
    required this.likesReceived,
    this.commentsFromOthersCount = 0,
    this.referralsCount = 0,
    this.reportsCount = 0,
    this.accountAgeDays = 0,
    this.isProfileComplete = false,
    this.isGameIdLinked = false,
    this.isRankEligible = false,
    this.isKdEligible = false,
  });

  int get postsCount => clipsCount;
}

class VerificationProgress {
  final bool isVerified;
  final bool hasAvatar;
  final bool hasBio;
  final bool hasGameIdLinked;
  final String gameId;
  final int postsCount;
  final int likesReceived;
  final int followersCount;
  final int commentsFromOthersCount;
  final int referralsCount;
  final int accountAgeDays;
  final bool noReports;
  final int reportsCount;

  const VerificationProgress({
    required this.isVerified,
    required this.hasAvatar,
    required this.hasBio,
    required this.hasGameIdLinked,
    required this.gameId,
    required this.postsCount,
    required this.likesReceived,
    required this.followersCount,
    this.commentsFromOthersCount = 0,
    this.referralsCount = 0,
    required this.accountAgeDays,
    required this.noReports,
    this.reportsCount = 0,
  });

  bool get meetsSquads => followersCount >= VerificationService.requiredSquadsCount;
  bool get meetsPosts => postsCount >= VerificationService.requiredPostsCount;
  bool get meetsLikes => likesReceived >= VerificationService.requiredLikesCount;
  bool get meetsComments =>
      commentsFromOthersCount >= VerificationService.requiredCommentsCount;
  bool get meetsReferrals =>
      referralsCount >= VerificationService.requiredReferralsCount;

  bool get meetsProfileComplete => hasAvatar && hasBio;
  bool get meetsGameId => hasGameIdLinked && gameId.trim().isNotEmpty;
  bool get meetsAccountAge => accountAgeDays >= 30;
  bool get meetsCleanRecord => noReports && reportsCount == 0;

  int get completedRequirementsCount {
    int count = 0;
    if (meetsSquads) count++;
    if (meetsPosts) count++;
    if (meetsLikes) count++;
    if (meetsComments) count++;
    if (meetsReferrals) count++;
    return count;
  }

  int get totalRequirementsCount => 5;

  double get progressFraction {
    if (isVerified) return 1.0;
    return (completedRequirementsCount / totalRequirementsCount).clamp(0.0, 1.0);
  }

  bool get isFullyEligible =>
      meetsSquads &&
      meetsPosts &&
      meetsLikes &&
      meetsComments &&
      meetsReferrals;
}

class VerificationService {
  static const int requiredSquadsCount = 50;
  static const int requiredPostsCount = 100;
  static const int requiredLikesCount = 2000;
  static const int requiredCommentsCount = 500;
  static const int requiredReferralsCount = 2;

  static final Map<String, bool> _verifiedCache = {};
  static final Map<String, Future<bool>> _inFlightLookups = {};
  static final ValueNotifier<int> cacheVersionNotifier = ValueNotifier<int>(0);

  static bool _parseBool(dynamic val) {
    if (val is bool) return val;
    if (val is num) return val != 0;
    if (val is String) {
      final s = val.trim().toLowerCase();
      return s == 'true' || s == '1' || s == 't' || s == 'yes';
    }
    return false;
  }

  static bool isVerifiedFromRow(Map<String, dynamic>? row) {
    if (row == null) return false;
    if (_parseBool(row['is_verified']) ||
        _parseBool(row['isVerified']) ||
        _parseBool(row['verified_badge']) ||
        _parseBool(row['verifiedBadge']) ||
        _parseBool(row['is_blue_tick_verified']) ||
        _parseBool(row['isBlueTickVerified']) ||
        _parseBool(row['blueTickVerified']) ||
        _parseBool(row['is_verified_blue'])) {
      return true;
    }
    final blueStatus =
        (row['blue_tick_status'] ?? row['blueTickStatus'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
    final verStatus =
        (row['verification_status'] ?? row['verificationStatus'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
    return blueStatus == 'approved' ||
        blueStatus == 'verified' ||
        verStatus == 'approved' ||
        verStatus == 'verified';
  }

  static bool isPendingFromRow(Map<String, dynamic>? row) {
    if (row == null || isVerifiedFromRow(row)) return false;
    final blueStatus =
        (row['blue_tick_status'] ?? row['blueTickStatus'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
    final verStatus =
        (row['verification_status'] ?? row['verificationStatus'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
    const pendingStatuses = {'pending', 'under_review', 'submitted', 'applied'};
    return pendingStatuses.contains(blueStatus) ||
        pendingStatuses.contains(verStatus);
  }

  static void _notifyCacheChanged() {
    cacheVersionNotifier.value = cacheVersionNotifier.value + 1;
  }

  static bool? getCachedVerifiedStatus(String userId) {
    final cleanId = userId.trim();
    if (cleanId.isEmpty) return null;
    if (_verifiedCache.containsKey(cleanId)) {
      return _verifiedCache[cleanId];
    }
    final uuidId = SupabaseService.toUuid(cleanId);
    if (uuidId.isNotEmpty && _verifiedCache.containsKey(uuidId)) {
      return _verifiedCache[uuidId];
    }
    for (final row in SupabaseService.cachedUsers) {
      final rId = (row['id'] ?? '').toString().trim();
      final rUid = (row['uid'] ?? '').toString().trim();
      if (rId == cleanId ||
          rUid == cleanId ||
          (uuidId.isNotEmpty && (rId == uuidId || rUid == uuidId))) {
        final verified = isVerifiedFromRow(row);
        _verifiedCache[cleanId] = verified;
        if (rId.isNotEmpty) _verifiedCache[rId] = verified;
        if (rUid.isNotEmpty) _verifiedCache[rUid] = verified;
        return verified;
      }
    }
    return null;
  }

  static bool isVerifiedCached(String userId) {
    return getCachedVerifiedStatus(userId) ?? false;
  }

  static void setCache(
    String userId,
    bool isVerified, {
    Iterable<String> aliasIds = const [],
  }) {
    final cleanId = userId.trim();
    final keys = <String>{
      if (cleanId.isNotEmpty) cleanId,
      if (cleanId.isNotEmpty) SupabaseService.toUuid(cleanId),
      ...aliasIds.map((e) => e.trim()).where((e) => e.isNotEmpty),
    }..removeWhere((e) => e.isEmpty);

    bool changed = false;
    for (final key in keys) {
      if (_verifiedCache[key] != isVerified) {
        changed = true;
      }
      _verifiedCache[key] = isVerified;
    }
    if (changed || keys.isNotEmpty) {
      _notifyCacheChanged();
    }
  }

  static Future<bool> ensureUserVerifiedLoaded(
    String userId, {
    bool forceRefresh = false,
  }) async {
    final cleanId = userId.trim();
    if (cleanId.isEmpty) return false;
    if (!forceRefresh) {
      final cached = getCachedVerifiedStatus(cleanId);
      if (cached != null) return cached;
    }
    final existing = _inFlightLookups[cleanId];
    if (existing != null) return existing;

    final future = _fetchUserVerifiedStatus(cleanId);
    _inFlightLookups[cleanId] = future;
    try {
      return await future;
    } finally {
      _inFlightLookups.remove(cleanId);
    }
  }

  static Future<bool> _fetchUserVerifiedStatus(String cleanId) async {
    try {
      Map<String, dynamic>? row;
      try {
        row = await SupabaseService.client
            .from('users')
            .select()
            .eq('id', cleanId)
            .limit(1)
            .maybeSingle();
      } catch (_) {}

      if (row == null) {
        try {
          row = await SupabaseService.client
              .from('users')
              .select()
              .eq('uid', cleanId)
              .limit(1)
              .maybeSingle();
        } catch (_) {}
      }

      if (row == null) {
        final uuidId = SupabaseService.toUuid(cleanId);
        if (uuidId.isNotEmpty && uuidId != cleanId) {
          try {
            row = await SupabaseService.client
                .from('users')
                .select()
                .eq('id', uuidId)
                .limit(1)
                .maybeSingle();
          } catch (_) {}
        }
      }

      if (row == null) {
        setCache(cleanId, false);
        return false;
      }

      final verified = isVerifiedFromRow(row);
      final rId = (row['id'] ?? '').toString().trim();
      final rUid = (row['uid'] ?? '').toString().trim();
      setCache(
        cleanId,
        verified,
        aliasIds: [
          if (rId.isNotEmpty) rId,
          if (rUid.isNotEmpty) rUid,
        ],
      );
      return verified;
    } catch (e) {
      debugPrint('Error fetching verification for $cleanId: $e');
      return _verifiedCache[cleanId] ?? false;
    }
  }

  static Future<bool> isUserVerified(String userId) async {
    return ensureUserVerifiedLoaded(userId);
  }

  static bool _isRlsDeniedError(Object error) {
    if (error is PostgrestException) {
      final code = (error.code ?? '').trim();
      final msg = '${error.message} ${error.details ?? ''}'.toLowerCase();
      if (code == '42501' ||
          msg.contains('row-level security') ||
          msg.contains('permission denied') ||
          msg.contains('not authorized')) {
        return true;
      }
    }
    final lower = error.toString().toLowerCase();
    return lower.contains('42501') ||
        lower.contains('row-level security') ||
        lower.contains('permission denied');
  }

  /// Admin-only toggle for user Blue Tick verification (`is_verified` / `verified_badge`).
  /// Enforces live admin role verification and preserves Supabase RLS policies.
  static Future<VerificationUpdateResult> setUserVerifiedByAdmin({
    required String targetUserId,
    String? targetUsername,
    required bool isVerified,
  }) async {
    final authUser = SupabaseService.client.auth.currentUser;
    if (authUser == null) {
      return VerificationUpdateResult(
        success: false,
        isVerified: isVerified,
        isRlsDenied: true,
        errorMessage: 'Please sign in as an admin to update verification.',
      );
    }

    final adminCheck = await Future.wait<dynamic>([
      TournamentHostService.instance.fetchCurrentUserRole(forceRefresh: true),
      checkIsAdmin(),
    ]);
    final String callerRole = (adminCheck[0] as String?) ?? '';
    final bool verifiedAdminFlag = (adminCheck[1] as bool?) ?? false;
    final bool isAdminCaller =
        TournamentHostService.isAdminRole(callerRole) || verifiedAdminFlag;

    if (!isAdminCaller) {
      return VerificationUpdateResult(
        success: false,
        isVerified: isVerified,
        isRlsDenied: true,
        errorMessage:
            'Permission denied: Only admins can update verified status.',
      );
    }

    final cleanId = targetUserId.trim();
    final cleanUsername =
        (targetUsername ?? '').trim().replaceAll('@', '');
    final uuidId = cleanId.isNotEmpty ? SupabaseService.toUuid(cleanId) : '';
    final nowIso = DateTime.now().toIso8601String();

    String? resolvedId;
    String? resolvedUid;

    // 1. Parameterized lookup to locate the target user row accurately
    try {
      Map<String, dynamic>? row;
      if (cleanId.isNotEmpty) {
        try {
          row = await SupabaseService.client
              .from('users')
              .select('id, uid, username')
              .eq('id', cleanId)
              .limit(1)
              .maybeSingle();
        } catch (_) {}

        if (row == null) {
          try {
            row = await SupabaseService.client
                .from('users')
                .select('id, uid, username')
                .eq('uid', cleanId)
                .limit(1)
                .maybeSingle();
          } catch (_) {}
        }

        if (row == null && uuidId.isNotEmpty && uuidId != cleanId) {
          try {
            row = await SupabaseService.client
                .from('users')
                .select('id, uid, username')
                .eq('id', uuidId)
                .limit(1)
                .maybeSingle();
          } catch (_) {}
        }
      }

      if (row == null && cleanUsername.isNotEmpty) {
        try {
          row = await SupabaseService.client
              .from('users')
              .select('id, uid, username')
              .ilike('username', cleanUsername)
              .limit(1)
              .maybeSingle();
        } catch (_) {}
      }

      if (row != null) {
        final rawId = (row['id'] ?? '').toString().trim();
        final rawUid = (row['uid'] ?? '').toString().trim();
        if (rawId.isNotEmpty) resolvedId = rawId;
        if (rawUid.isNotEmpty) resolvedUid = rawUid;
      }
    } catch (e) {
      debugPrint('Verification target lookup warning: $e');
    }

    final List<MapEntry<String, String>> matchTargets = [];
    void addTarget(String key, String value) {
      final v = value.trim();
      if (v.isEmpty) return;
      if (!matchTargets.any((e) => e.key == key && e.value == v)) {
        matchTargets.add(MapEntry(key, v));
      }
    }

    if (resolvedId != null) addTarget('id', resolvedId);
    if (resolvedUid != null) {
      addTarget('uid', resolvedUid);
      if (resolvedId == null) addTarget('id', resolvedUid);
    }
    if (cleanId.isNotEmpty) {
      addTarget('id', cleanId);
      addTarget('uid', cleanId);
      if (uuidId.isNotEmpty && uuidId != cleanId) {
        addTarget('id', uuidId);
      }
    }

    if (matchTargets.isEmpty) {
      return VerificationUpdateResult(
        success: false,
        isVerified: isVerified,
        errorMessage: 'Target user ID is missing.',
      );
    }

    // 2. Core parameterized update using admin's authenticated Supabase session (RLS enforced)
    final List<Map<String, dynamic>> corePayloads = [
      {'is_verified': isVerified},
      {'verified_badge': isVerified},
      {'isVerified': isVerified},
    ];

    bool updated = false;
    bool sawRlsDenied = false;
    String? lastError;
    MapEntry<String, String>? matchedTarget;

    for (final payload in corePayloads) {
      if (updated) break;
      for (final target in matchTargets) {
        try {
          final List<dynamic> res = await SupabaseService.client
              .from('users')
              .update(payload)
              .eq(target.key, target.value)
              .select('id');
          if (res.isNotEmpty) {
            updated = true;
            matchedTarget = target;
            break;
          }
        } catch (e) {
          if (_isRlsDeniedError(e)) {
            sawRlsDenied = true;
          }
          lastError = e.toString();
        }
      }
    }

    if (!updated) {
      return VerificationUpdateResult(
        success: false,
        isVerified: isVerified,
        isRlsDenied: sawRlsDenied,
        errorMessage: sawRlsDenied
            ? 'Permission denied by database security policy (admin role required).'
            : (lastError ?? 'Could not update verified status for this user.'),
      );
    }

    // 3. Best-effort sync of optional verification columns on `public.users`
    final primaryTarget = matchedTarget ?? matchTargets.first;
    final String nextBlueStatus = isVerified ? 'approved' : 'none';
    final String nextVerificationStatus = isVerified ? 'verified' : 'none';
    final Map<String, dynamic> optionalUserColumns = {
      'verified_badge': isVerified,
      'is_blue_tick_verified': isVerified,
      'is_verified_blue': isVerified,
      'blue_tick_status': nextBlueStatus,
      'verification_status': nextVerificationStatus,
      'updated_at': nowIso,
    };

    for (final entry in optionalUserColumns.entries) {
      try {
        await SupabaseService.client
            .from('users')
            .update({entry.key: entry.value})
            .eq(primaryTarget.key, primaryTarget.value);
      } catch (_) {}
    }

    // 4. Best-effort sync of optional verification columns on `public.profiles` (never touches `role`)
    final Set<String> profileTargetIds = {
      if (resolvedId != null && resolvedId.isNotEmpty) resolvedId,
      if (resolvedUid != null && resolvedUid.isNotEmpty) resolvedUid,
      if (cleanId.isNotEmpty) cleanId,
      if (uuidId.isNotEmpty) uuidId,
    };
    for (final col in ['is_verified', 'verified_badge']) {
      for (final pid in profileTargetIds) {
        try {
          final res = await SupabaseService.client
              .from('profiles')
              .update({col: isVerified})
              .eq('id', pid)
              .select('id');
          if (res.isNotEmpty) break;
        } catch (_) {}
      }
    }

    // 5. Immediately sync in-memory caches so all screens reflect the toggle right away
    SupabaseService.updateCachedUserVerifiedState(
      userId: cleanId,
      resolvedId: resolvedId,
      resolvedUid: resolvedUid,
      username: cleanUsername,
      isVerified: isVerified,
      blueTickStatus: nextBlueStatus,
      verificationStatus: nextVerificationStatus,
    );
    setCache(
      cleanId,
      isVerified,
      aliasIds: [
        if (resolvedId != null && resolvedId.isNotEmpty) resolvedId,
        if (resolvedUid != null && resolvedUid.isNotEmpty) resolvedUid,
        if (uuidId.isNotEmpty) uuidId,
      ],
    );

    if (isVerified) {
      try {
        final notifyUserId = (resolvedId != null && resolvedId.isNotEmpty)
            ? resolvedId
            : cleanId;
        await NotificationService().createNotification(
          userId: notifyUserId,
          title: 'Blue Tick Verified! 💙',
          body: 'Congratulations! Your account has been verified by admin.',
          type: 'blue_tick_approved',
        );
      } catch (_) {}
    }

    return VerificationUpdateResult(
      success: true,
      isVerified: isVerified,
    );
  }

  /// Strict Rank Check helper preserved for compatibility
  static bool isRankEligible(String rank, {String? game}) {
    final r = rank.toLowerCase().trim();
    if (r.isEmpty) return false;

    if (r == 'unranked' ||
        r == 'none' ||
        r == 'skip' ||
        r.contains('bronze') ||
        r.contains('silver') ||
        r.contains('gold') ||
        r.contains('platinum') ||
        r.contains('diamond') ||
        r.contains('rookie') ||
        r.contains('iron')) {
      return false;
    }

    return r.contains('crown') ||
        r.contains('ace') ||
        r.contains('conqueror') ||
        r.contains('dominator') ||
        r.contains('heroic') ||
        r.contains('grandmaster') ||
        r.contains('legendary') ||
        r.contains('radiant') ||
        r.contains('immortal') ||
        r.contains('ascendant') ||
        r.contains('champion') ||
        r.contains('unreal') ||
        r.contains('predator') ||
        r.contains('mythic') ||
        r.contains('mythical');
  }

  /// Returns the 5 mandatory Blue Tick verification requirements and their progress/status:
  /// 1. At least 50 Squads (followers in the app)
  /// 2. At least 100 total posts
  /// 3. At least 2,000 total likes across posts
  /// 4. At least 500 comments received from other users on the user's posts
  /// 5. At least 2 successful referrals
  static List<VerificationRequirementItem> getRequirements(
    GamerUser user, {
    int? squadsCount,
    int? clipsCount,
    int? squadRoomsCount,
    int? likesReceived,
    int? commentsFromOthersCount,
    int? referralsCount,
    int? reportsCount,
    int? accountAgeDays,
  }) {
    final numFmt = NumberFormat('#,###');

    final int squads = max(0, squadsCount ?? user.followersCount);
    final int posts = max(0, clipsCount ?? user.postsCount);
    final int likes = max(0, likesReceived ?? user.likesReceived);
    final int commentsFromOthers = max(0, commentsFromOthersCount ?? 0);
    final int referrals = max(0, referralsCount ?? 0);

    // 1. At least 50 Squads (followers in the app)
    final bool squadsMet = squads >= requiredSquadsCount;
    final double squadsProgress =
        (squads / requiredSquadsCount.toDouble()).clamp(0.0, 1.0);
    final int squadsRemaining = max(0, requiredSquadsCount - squads);

    // 2. At least 100 total posts
    final bool postsMet = posts >= requiredPostsCount;
    final double postsProgress =
        (posts / requiredPostsCount.toDouble()).clamp(0.0, 1.0);
    final int postsRemaining = max(0, requiredPostsCount - posts);

    // 3. At least 2,000 total likes across posts
    final bool likesMet = likes >= requiredLikesCount;
    final double likesProgress =
        (likes / requiredLikesCount.toDouble()).clamp(0.0, 1.0);
    final int likesRemaining = max(0, requiredLikesCount - likes);

    // 4. At least 500 comments received from other users on the user's posts
    final bool commentsMet = commentsFromOthers >= requiredCommentsCount;
    final double commentsProgress =
        (commentsFromOthers / requiredCommentsCount.toDouble()).clamp(0.0, 1.0);
    final int commentsRemaining =
        max(0, requiredCommentsCount - commentsFromOthers);

    // 5. At least 2 successful referrals
    final bool referralsMet = referrals >= requiredReferralsCount;
    final double referralsProgress =
        (referrals / requiredReferralsCount.toDouble()).clamp(0.0, 1.0);
    final int referralsRemaining = max(0, requiredReferralsCount - referrals);

    return [
      VerificationRequirementItem(
        id: 1,
        title: '50 Squads (Followers)',
        description: 'Build a community of at least 50 Squad members (followers) in the app',
        currentFormatted: '${numFmt.format(squads)} / ${numFmt.format(requiredSquadsCount)} Squads',
        targetFormatted: '${numFmt.format(requiredSquadsCount)} Squads',
        currentValue: squads,
        targetValue: requiredSquadsCount,
        progress: squadsProgress,
        isMet: squadsMet,
        missingReason: squadsMet
            ? null
            : '${numFmt.format(squadsRemaining)} more Squad${squadsRemaining == 1 ? '' : 's'} (followers) needed',
        icon: Icons.groups_rounded,
      ),
      VerificationRequirementItem(
        id: 2,
        title: '100 Total Posts',
        description: 'Publish at least 100 total posts on your profile',
        currentFormatted: '${numFmt.format(posts)} / ${numFmt.format(requiredPostsCount)} Posts',
        targetFormatted: '${numFmt.format(requiredPostsCount)} Posts',
        currentValue: posts,
        targetValue: requiredPostsCount,
        progress: postsProgress,
        isMet: postsMet,
        missingReason: postsMet
            ? null
            : '${numFmt.format(postsRemaining)} more post${postsRemaining == 1 ? '' : 's'} needed',
        icon: Icons.grid_on_rounded,
      ),
      VerificationRequirementItem(
        id: 3,
        title: '2,000 Total Likes',
        description: 'Earn at least 2,000 total likes across all of your posts',
        currentFormatted: '${numFmt.format(likes)} / ${numFmt.format(requiredLikesCount)} Likes',
        targetFormatted: '${numFmt.format(requiredLikesCount)} Likes',
        currentValue: likes,
        targetValue: requiredLikesCount,
        progress: likesProgress,
        isMet: likesMet,
        missingReason: likesMet
            ? null
            : '${numFmt.format(likesRemaining)} more like${likesRemaining == 1 ? '' : 's'} needed across your posts',
        icon: Icons.favorite_rounded,
      ),
      VerificationRequirementItem(
        id: 4,
        title: '500 Comments From Other Users',
        description: 'Receive at least 500 comments from other users on your posts',
        currentFormatted:
            '${numFmt.format(commentsFromOthers)} / ${numFmt.format(requiredCommentsCount)} Comments',
        targetFormatted: '${numFmt.format(requiredCommentsCount)} Comments',
        currentValue: commentsFromOthers,
        targetValue: requiredCommentsCount,
        progress: commentsProgress,
        isMet: commentsMet,
        missingReason: commentsMet
            ? null
            : '${numFmt.format(commentsRemaining)} more comment${commentsRemaining == 1 ? '' : 's'} from other users needed',
        icon: Icons.forum_rounded,
      ),
      VerificationRequirementItem(
        id: 5,
        title: '2 Successful Referrals',
        description: 'Refer at least 2 players who join using your referral code',
        currentFormatted:
            '${numFmt.format(referrals)} / ${numFmt.format(requiredReferralsCount)} Referrals',
        targetFormatted: '${numFmt.format(requiredReferralsCount)} Referrals',
        currentValue: referrals,
        targetValue: requiredReferralsCount,
        progress: referralsProgress,
        isMet: referralsMet,
        missingReason: referralsMet
            ? null
            : '${numFmt.format(referralsRemaining)} more successful referral${referralsRemaining == 1 ? '' : 's'} needed',
        icon: Icons.person_add_alt_1_rounded,
      ),
    ];
  }

  static bool canApplyForVerification(
    GamerUser user, {
    int? squadsCount,
    int? clipsCount,
    int? squadRoomsCount,
    int? likesReceived,
    int? commentsFromOthersCount,
    int? referralsCount,
    int? reportsCount,
    int? accountAgeDays,
  }) {
    if (user.isOwnerUser) return true;
    final reqs = getRequirements(
      user,
      squadsCount: squadsCount,
      clipsCount: clipsCount,
      squadRoomsCount: squadRoomsCount,
      likesReceived: likesReceived,
      commentsFromOthersCount: commentsFromOthersCount,
      referralsCount: referralsCount,
      reportsCount: reportsCount,
      accountAgeDays: accountAgeDays,
    );
    return reqs.every((r) => r.isMet);
  }

  static Future<VerificationStats> fetchLiveStats(String uid) async {
    final cleanUid = uid.trim();
    if (cleanUid.isEmpty) {
      return const VerificationStats(
        squadsCount: 0,
        clipsCount: 0,
        squadRoomsCount: 0,
        likesReceived: 0,
        commentsFromOthersCount: 0,
        referralsCount: 0,
        reportsCount: 0,
        accountAgeDays: 0,
        isProfileComplete: false,
        isGameIdLinked: false,
        isRankEligible: false,
        isKdEligible: false,
      );
    }

    try {
      final String targetUuid = GamerSocialService.stringToUuid(cleanUid);
      final Set<String> userFilters = <String>{
        'id.eq.$targetUuid',
        'uid.eq.$cleanUid',
        if (cleanUid.toLowerCase() == targetUuid.toLowerCase()) 'id.eq.$cleanUid',
      };

      final userRow = await SupabaseService.client
          .from('users')
          .select()
          .or(userFilters.join(','))
          .maybeSingle();

      final String targetId = (userRow?['id'] ?? targetUuid).toString().trim();
      final String rowUid = (userRow?['uid'] ?? cleanUid).toString().trim();
      final String username =
          (userRow?['username'] ?? '').toString().trim().toLowerCase();

      final Set<String> selfIdsLower = <String>{
        cleanUid.toLowerCase(),
        targetUuid.toLowerCase(),
        if (targetId.isNotEmpty) targetId.toLowerCase(),
        if (rowUid.isNotEmpty) rowUid.toLowerCase(),
      };

      // 1. Live Squads (followers) count
      int squadsCount = (userRow?['followers_count'] as num?)?.toInt() ??
          (userRow?['followersCount'] as num?)?.toInt() ??
          0;
      try {
        final squadMembers = await GamerSocialService().getSquadMembers(cleanUid);
        squadsCount = max(squadsCount, squadMembers.length);
      } catch (_) {}

      // 2. Live Posts, Likes, and Comments from Other Users
      int postsCount = (userRow?['posts_count'] as num?)?.toInt() ??
          (userRow?['postsCount'] as num?)?.toInt() ??
          0;
      int likes = (userRow?['likes_received'] as num?)?.toInt() ??
          (userRow?['likesReceived'] as num?)?.toInt() ??
          0;
      int commentsFromOthersCount = 0;

      try {
        final Set<String> postAuthorIds = <String>{
          cleanUid,
          targetUuid,
          if (targetId.isNotEmpty) targetId,
          if (rowUid.isNotEmpty) rowUid,
        };
        final String postOrFilter =
            postAuthorIds.map((id) => 'user_id.eq.$id').join(',');

        final postsRes = await SupabaseService.client
            .from('posts')
            .select('id, user_id, likes_count, comments_count')
            .or(postOrFilter);

        final List<dynamic> postRows = postsRes as List<dynamic>;
        final Set<String> postIdsSet = <String>{};
        int sumPostLikes = 0;

        for (final p in postRows) {
          if (p is! Map) continue;
          final pid = (p['id'] ?? '').toString().trim();
          if (pid.isNotEmpty) {
            postIdsSet.add(pid);
          }
          sumPostLikes += (p['likes_count'] as num?)?.toInt() ?? 0;
        }

        postsCount = max(postsCount, postIdsSet.length);
        likes = max(likes, sumPostLikes);

        final List<String> postIds = postIdsSet.toList();
        if (postIds.isNotEmpty) {
          // Query exact likes & comments in chunks of 100 post IDs
          int exactLikesFromTable = 0;
          final Set<String> seenOtherCommentIds = <String>{};
          int anonymousOtherCommentsCount = 0;

          for (int i = 0; i < postIds.length; i += 100) {
            final chunk = postIds.sublist(i, min(i + 100, postIds.length));

            try {
              final lRows = await SupabaseService.client
                  .from('likes')
                  .select('id, post_id')
                  .inFilter('post_id', chunk);
              exactLikesFromTable += (lRows as List).length;
            } catch (_) {}

            try {
              final cRows = await SupabaseService.client
                  .from('comments')
                  .select('id, post_id, user_id, username')
                  .inFilter('post_id', chunk);
              for (final c in (cRows as List)) {
                if (c is! Map) continue;
                final String cId = (c['id'] ?? '').toString().trim();
                final String cUid = (c['user_id'] ?? '').toString().trim();
                final String cUidLower = cUid.toLowerCase();
                final String cUuidLower = cUid.isNotEmpty
                    ? GamerSocialService.stringToUuid(cUid).toLowerCase()
                    : '';
                final String cUsername =
                    (c['username'] ?? '').toString().trim().toLowerCase();

                final bool isSelfComment =
                    (cUidLower.isNotEmpty && selfIdsLower.contains(cUidLower)) ||
                        (cUuidLower.isNotEmpty &&
                            selfIdsLower.contains(cUuidLower)) ||
                        (username.isNotEmpty &&
                            cUsername.isNotEmpty &&
                            cUsername == username);

                if (!isSelfComment) {
                  if (cId.isNotEmpty) {
                    seenOtherCommentIds.add(cId);
                  } else {
                    anonymousOtherCommentsCount++;
                  }
                }
              }
            } catch (_) {}
          }

          likes = max(likes, exactLikesFromTable);
          commentsFromOthersCount =
              seenOtherCommentIds.length + anonymousOtherCommentsCount;
        }
      } catch (e) {
        debugPrint('Error fetching posts/likes/comments for verification: $e');
      }

      // 3. Live Successful Referrals Count
      int referralsCount = 0;
      try {
        final walletService = CoinWalletService();
        final Set<String> referralTokens = <String>{
          cleanUid,
          targetUuid,
          if (targetId.isNotEmpty) targetId,
          if (rowUid.isNotEmpty) rowUid,
          walletService.getReferralCode(cleanUid).toUpperCase(),
          walletService.getReferralCode(targetUuid).toUpperCase(),
          if (targetId.isNotEmpty)
            walletService.getReferralCode(targetId).toUpperCase(),
          if (username.isNotEmpty) username,
        }..removeWhere((e) => e.trim().isEmpty);

        final Set<String> referredUsers = <String>{};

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
                referredUsers.add(rId);
              }
            }
          } catch (_) {
            // Fallback individual check by primary UID
            try {
              final refRes = await SupabaseService.client
                  .from('users')
                  .select('id')
                  .eq('referred_by', cleanUid);
              for (final r in (refRes as List)) {
                if (r is! Map) continue;
                final rId = (r['id'] ?? '').toString().trim().toLowerCase();
                if (rId.isNotEmpty && !selfIdsLower.contains(rId)) {
                  referredUsers.add(rId);
                }
              }
            } catch (_) {}
          }
        }

        referralsCount = referredUsers.length;
      } catch (e) {
        debugPrint('Error fetching referrals for verification: $e');
      }

      final int reports = (userRow?['reports_count'] as num?)?.toInt() ?? 0;

      DateTime? created;
      final raw = userRow?['created_at'];
      if (raw is String) {
        created = DateTime.tryParse(raw);
      }
      final int ageDays = created != null
          ? DateTime.now().difference(created).inDays.clamp(0, 99999)
          : 1;

      final bio = (userRow?['bio'] ?? '').toString().trim();
      final name = (userRow?['display_name'] ?? '').toString().trim();
      final gameId = (userRow?['game_id'] ?? '').toString().trim();
      final rank = (userRow?['rank'] ?? '').toString().trim();
      final kd = (userRow?['kd_ratio'] as num?)?.toDouble() ?? 0.0;

      return VerificationStats(
        squadsCount: squadsCount,
        clipsCount: postsCount,
        squadRoomsCount: 0,
        likesReceived: likes,
        commentsFromOthersCount: commentsFromOthersCount,
        referralsCount: referralsCount,
        reportsCount: reports,
        accountAgeDays: ageDays,
        isProfileComplete: bio.isNotEmpty && name.isNotEmpty,
        isGameIdLinked: gameId.isNotEmpty,
        isRankEligible: isRankEligible(rank),
        isKdEligible: kd >= 2.5,
      );
    } catch (e) {
      debugPrint('Error in fetchLiveStats: $e');
      return const VerificationStats(
        squadsCount: 0,
        clipsCount: 0,
        squadRoomsCount: 0,
        likesReceived: 0,
        commentsFromOthersCount: 0,
        referralsCount: 0,
        reportsCount: 0,
        accountAgeDays: 0,
        isProfileComplete: false,
        isGameIdLinked: false,
        isRankEligible: false,
        isKdEligible: false,
      );
    }
  }

  /// Sends application to Admin Dashboard for Manual Approval ONLY when all 5 criteria are met
  static Future<VerificationApplicationResult> applyForVerification(
    GamerUser user, {
    VerificationStats? stats,
  }) async {
    final uid = user.uid.trim();
    if (uid.isEmpty) {
      return const VerificationApplicationResult(
        success: false,
        status: 'none',
        isVerified: false,
        message: 'Please sign in first',
      );
    }

    try {
      final now = DateTime.now().toIso8601String();

      // Owner is instantly approved
      if (user.isOwnerUser) {
        await SupabaseService.client.from('users').update({
          'is_verified': true,
          'blue_tick_status': 'approved',
          'verification_status': 'verified',
          'updated_at': now,
        }).or('id.eq.$uid,uid.eq.$uid');

        _verifiedCache[uid] = true;
        return const VerificationApplicationResult(
          success: true,
          status: 'verified',
          isVerified: true,
          message: 'Owner status verified!',
        );
      }

      // Enforce all 5 mandatory requirements before submitting application
      final VerificationStats liveStats = stats ?? await fetchLiveStats(uid);
      final reqs = getRequirements(
        user,
        squadsCount: liveStats.squadsCount,
        clipsCount: liveStats.clipsCount,
        likesReceived: liveStats.likesReceived,
        commentsFromOthersCount: liveStats.commentsFromOthersCount,
        referralsCount: liveStats.referralsCount,
      );
      final missing = reqs
          .where((r) => !r.isMet)
          .map((r) => r.missingReason ?? r.title)
          .toList();

      if (missing.isNotEmpty) {
        return VerificationApplicationResult(
          success: false,
          status: user.verificationStatus,
          isVerified: false,
          message: 'Complete all 5 requirements before applying: ${missing.first}',
          missingRequirements: missing,
        );
      }

      // Mark user as Pending Review for Admin
      await SupabaseService.client.from('users').update({
        'is_verified': false,
        'blue_tick_status': 'pending',
        'verification_status': 'pending',
        'updated_at': now,
      }).or('id.eq.$uid,uid.eq.$uid');

      _verifiedCache[uid] = false;

      return const VerificationApplicationResult(
        success: true,
        status: 'pending',
        isVerified: false,
        message:
            'Your Blue Tick Verification application has been submitted for Admin review!',
      );
    } catch (e) {
      debugPrint('Error applying for verification: $e');
      return VerificationApplicationResult(
        success: false,
        status: user.verificationStatus,
        isVerified: user.isVerified,
        message: 'Application failed: $e',
      );
    }
  }

  static Future<bool> setPendingUnderReview(String uid) async {
    if (uid.isEmpty) return false;
    try {
      await SupabaseService.client.from('users').update({
        'blue_tick_status': 'pending',
        'verification_status': 'pending',
        'is_verified': false,
        'updated_at': DateTime.now().toIso8601String(),
      }).or('id.eq.$uid,uid.eq.$uid');
      _verifiedCache[uid] = false;
      return true;
    } catch (e) {
      debugPrint('Error setting pending review: $e');
      return false;
    }
  }

  static Future<bool> linkGameId({
    required String userId,
    required String gameId,
    String? gameName,
  }) async {
    final cleanId = gameId.trim();
    if (cleanId.isEmpty) return false;

    try {
      final Map<String, dynamic> updates = {
        'game_id': cleanId,
        'updated_at': DateTime.now().toIso8601String(),
      };
      if (gameName != null && gameName.isNotEmpty) {
        updates['favorite_game'] = gameName;
        updates['selected_game'] = gameName;
      }
      await SupabaseService.client
          .from('users')
          .update(updates)
          .or('id.eq.$userId,uid.eq.$userId');
      return true;
    } catch (e) {
      debugPrint('Error linking game ID: $e');
      return false;
    }
  }
}
