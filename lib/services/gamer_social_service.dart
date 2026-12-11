// ═══════════════════════════════════════════════════════════════════════════════
// EXACT DIFF:
// - Replaced .eq('id', userId) with .or('id.eq.$userId,uid.eq.$userId') on users table
// ═══════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase/supabase.dart';
import '../models/gamer_user_model.dart';
import '../models/gamer_post_model.dart';
import '../models/post_comment_model.dart';
import 'supabase_service.dart';
import 'gamer_auth_service.dart';
import 'notification_service.dart';

class SocialGraphUpdate {
  final String actorUid;
  final String targetUid;
  final bool isAllied;
  final int? targetSquadCount;
  final int? actorAlliesCount;
  final DateTime timestamp;

  const SocialGraphUpdate({
    required this.actorUid,
    required this.targetUid,
    required this.isAllied,
    this.targetSquadCount,
    this.actorAlliesCount,
    required this.timestamp,
  });
}

class SocialCounts {
  final int squadCount;
  final int alliesCount;

  const SocialCounts({
    required this.squadCount,
    required this.alliesCount,
  });
}

class _SyncPairResult {
  final int? squadCount;
  final int? alliesCount;

  const _SyncPairResult({
    this.squadCount,
    this.alliesCount,
  });
}

class GamerSocialService {
  static final GamerSocialService _instance = GamerSocialService._internal();
  factory GamerSocialService() => _instance;
  GamerSocialService._internal();

  static const String primaryFollowsTable = 'user_follows';
  static const String legacyFollowsTable = 'follows';

  String _resolvedFollowsTable = primaryFollowsTable;
  bool _tableProbed = false;
  String? lastSocialError;

  String get activeFollowsTable => _resolvedFollowsTable;

  SupabaseClient get _supabase => SupabaseService.client;

  final StreamController<SocialGraphUpdate> _socialGraphController =
      StreamController<SocialGraphUpdate>.broadcast();

  Stream<SocialGraphUpdate> get socialGraphUpdatesStream =>
      _socialGraphController.stream;

  bool _isMissingTableError(Object error) {
    final msg = error.toString().toLowerCase();
    if (error is PostgrestException) {
      if (error.code == '42P01' || error.code == 'PGRST205') return true;
    }
    return msg.contains('42p01') ||
        msg.contains('pgrst205') ||
        (msg.contains('user_follows') &&
            (msg.contains('does not exist') ||
                msg.contains('not find the table') ||
                msg.contains('schema cache')));
  }

  Future<String> resolveFollowsTable() async {
    if (_tableProbed) return _resolvedFollowsTable;
    try {
      await _supabase.from(primaryFollowsTable).select('id').limit(1);
      _resolvedFollowsTable = primaryFollowsTable;
    } catch (e) {
      if (_isMissingTableError(e)) {
        _resolvedFollowsTable = legacyFollowsTable;
      }
    }
    _tableProbed = true;
    return _resolvedFollowsTable;
  }

  Future<T> _runFollowsQuery<T>(
      Future<T> Function(String table) operation) async {
    final table = await resolveFollowsTable();
    try {
      return await operation(table);
    } catch (e) {
      if (table == primaryFollowsTable && _isMissingTableError(e)) {
        debugPrint(
            '[GamerSocialService] $primaryFollowsTable not found; using $legacyFollowsTable fallback');
        _resolvedFollowsTable = legacyFollowsTable;
        _tableProbed = true;
        return await operation(legacyFollowsTable);
      }
      rethrow;
    }
  }

  static String stringToUuid(String input) {
    if (input.isEmpty) return '00000000-0000-0000-0000-000000000000';
    final uuidRegex = RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
    if (uuidRegex.hasMatch(input)) return input.toLowerCase();

    final bytes = utf8.encode('gamer_user_namespace:$input');
    final digest = md5.convert(bytes).bytes;
    final hexList =
        digest.map((b) => b.toRadixString(16).padLeft(2, '0')).toList();

    hexList[6] = '4' + hexList[6].substring(1);
    final variantByte = (digest[8] & 0x3f) | 0x80;
    hexList[8] = variantByte.toRadixString(16).padLeft(2, '0');

    final h = hexList.join('');
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}';
  }

  final ValueNotifier<int> feedRefreshNotifier = ValueNotifier<int>(0);

  Future<void> _ensureUserExists({
    required String userId,
    required String username,
    required String displayName,
    required String userPhoto,
  }) async {
    if (userId.isEmpty) return;
    try {
      final validUuid = stringToUuid(userId);
      final existing = await _supabase
          .from('users')
          .select('id, uid')
          .or('id.eq.$validUuid,uid.eq.$userId')
          .maybeSingle();

      if (existing == null) {
        final Map<String, dynamic> insertPayload = {
          'id': validUuid,
          'uid': userId,
          'username': username.isNotEmpty
              ? username
              : 'gamer_${userId.substring(0, userId.length > 5 ? 5 : userId.length)}',
          'display_name': displayName.isNotEmpty ? displayName : 'Gamer',
          'avatar_url': userPhoto,
          'created_at': DateTime.now().toIso8601String(),
        };
        await _supabase.from('users').upsert(insertPayload);
        debugPrint(
            '[GamerSocialService] Synced user to Supabase: $userId ($validUuid)');
      }
    } catch (e) {
      debugPrint('[GamerSocialService] Note on user sync: $e');
    }
  }

  // ==========================================
  // SQUAD & ALLIES SOCIAL SYSTEM (Supabase: user_follows table)
  // ==========================================
  // DB Mapping:
  //   - user_follows.follower_id  -> player adding an ally
  //   - user_follows.following_id -> target player whose Squad grows
  //   - users.followers_count     -> Squad count
  //   - users.following_count     -> Allies count

  Stream<bool> isAllyStream(String currentUid, String targetUid) {
    if (currentUid.isEmpty || targetUid.isEmpty || currentUid == targetUid) {
      return Stream.value(false);
    }

    final allySourceUuid = stringToUuid(currentUid);
    final targetUuid = stringToUuid(targetUid);
    final controller = StreamController<bool>.broadcast();
    StreamSubscription? realtimeSub;
    StreamSubscription? localSub;
    bool? lastEmitted;

    void emitIfChanged(bool val) {
      if (!controller.isClosed) {
        lastEmitted = val;
        controller.add(val);
      }
    }

    controller.onListen = () async {
      if (lastEmitted != null && !controller.isClosed) {
        controller.add(lastEmitted!);
      }
      final initial = await isAlly(currentUid, targetUid);
      emitIfChanged(initial);

      localSub ??= socialGraphUpdatesStream.listen((event) {
        final actorUuid = stringToUuid(event.actorUid);
        final evTargetUuid = stringToUuid(event.targetUid);
        if (actorUuid == allySourceUuid && evTargetUuid == targetUuid) {
          emitIfChanged(event.isAllied);
        }
      });

      if (realtimeSub == null) {
        try {
          final table = await resolveFollowsTable();
          realtimeSub = _supabase
              .from(table)
              .stream(primaryKey: ['id'])
              .eq('follower_id', allySourceUuid)
              .listen(
            (rows) {
              final found = rows.any(
                (r) =>
                    (r['following_id']?.toString().toLowerCase() ?? '') ==
                    targetUuid,
              );
              emitIfChanged(found);
            },
            onError: (e) {
              debugPrint('[GamerSocialService] isAllyStream realtime note: $e');
            },
          );
        } catch (e) {
          debugPrint('[GamerSocialService] isAllyStream setup note: $e');
        }
      }
    };

    controller.onCancel = () async {
      await realtimeSub?.cancel();
      realtimeSub = null;
      await localSub?.cancel();
      localSub = null;
    };

    return controller.stream;
  }

  Stream<bool> isFollowingStream(String currentUid, String targetUid) =>
      isAllyStream(currentUid, targetUid);

  Future<bool> isAlly(String currentUid, String targetUid) async {
    if (currentUid.isEmpty || targetUid.isEmpty || currentUid == targetUid) {
      return false;
    }
    try {
      final allySourceUuid = stringToUuid(currentUid);
      final targetUuid = stringToUuid(targetUid);
      final res = await _runFollowsQuery((table) => _supabase
          .from(table)
          .select('id')
          .eq('follower_id', allySourceUuid)
          .eq('following_id', targetUuid)
          .maybeSingle());
      return res != null;
    } catch (e) {
      debugPrint('Error checking ally status: $e');
      return false;
    }
  }

  Future<bool> isFollowing(String currentUid, String targetUid) =>
      isAlly(currentUid, targetUid);

  Future<bool> addAlly({
    required String currentUid,
    required String targetUid,
  }) async {
    if (currentUid == targetUid || currentUid.isEmpty || targetUid.isEmpty) {
      return false;
    }
    lastSocialError = null;
    try {
      final allySourceUuid = stringToUuid(currentUid);
      final targetUuid = stringToUuid(targetUid);
      if (allySourceUuid == targetUuid) return false;

      final existing = await _runFollowsQuery((table) => _supabase
          .from(table)
          .select('id')
          .eq('follower_id', allySourceUuid)
          .eq('following_id', targetUuid)
          .maybeSingle());

      if (existing == null) {
        await _runFollowsQuery((table) => _supabase.from(table).insert({
              'follower_id': allySourceUuid,
              'following_id': targetUuid,
            }));
      }

      final synced = await _syncPairCounts(
        allySourceUuid: allySourceUuid,
        targetUuid: targetUuid,
        rawActorUid: currentUid,
        rawTargetUid: targetUid,
      );

      if (!_socialGraphController.isClosed) {
        _socialGraphController.add(SocialGraphUpdate(
          actorUid: currentUid,
          targetUid: targetUid,
          isAllied: true,
          targetSquadCount: synced?.squadCount,
          actorAlliesCount: synced?.alliesCount,
          timestamp: DateTime.now(),
        ));
      }

      try {
        final currentGamer = GamerAuthService().currentGamer;
        unawaited(NotificationService().sendFollowNotification(
          targetUserId: targetUid,
          followerId: currentUid,
          followerName: currentGamer?.displayName ?? 'A Gamer',
          followerAvatar: currentGamer?.photoUrl,
        ));
      } catch (_) {}

      return true;
    } catch (e) {
      lastSocialError = e.toString();
      debugPrint('Error adding ally: $e');
      return false;
    }
  }

  Future<bool> followUser({
    required String currentUid,
    required String targetUid,
  }) =>
      addAlly(currentUid: currentUid, targetUid: targetUid);

  Future<bool> removeAlly({
    required String currentUid,
    required String targetUid,
  }) async {
    if (currentUid == targetUid || currentUid.isEmpty || targetUid.isEmpty) {
      return false;
    }
    lastSocialError = null;
    try {
      final allySourceUuid = stringToUuid(currentUid);
      final targetUuid = stringToUuid(targetUid);
      if (allySourceUuid == targetUuid) return false;

      await _runFollowsQuery((table) => _supabase
          .from(table)
          .delete()
          .eq('follower_id', allySourceUuid)
          .eq('following_id', targetUuid));

      final synced = await _syncPairCounts(
        allySourceUuid: allySourceUuid,
        targetUuid: targetUuid,
        rawActorUid: currentUid,
        rawTargetUid: targetUid,
      );

      if (!_socialGraphController.isClosed) {
        _socialGraphController.add(SocialGraphUpdate(
          actorUid: currentUid,
          targetUid: targetUid,
          isAllied: false,
          targetSquadCount: synced?.squadCount,
          actorAlliesCount: synced?.alliesCount,
          timestamp: DateTime.now(),
        ));
      }

      return true;
    } catch (e) {
      lastSocialError = e.toString();
      debugPrint('Error removing ally: $e');
      return false;
    }
  }

  Future<bool> unfollowUser({
    required String currentUid,
    required String targetUid,
  }) =>
      removeAlly(currentUid: currentUid, targetUid: targetUid);

  Future<SocialCounts?> fetchSocialCounts(String userId) async {
    if (userId.isEmpty) return null;
    try {
      final results = await Future.wait<List<GamerUser>>([
        getSquadMembers(userId),
        getAllies(userId),
      ]);
      final squadCount = results[0].length;
      final alliesCount = results[1].length;
      return SocialCounts(squadCount: squadCount, alliesCount: alliesCount);
    } catch (e) {
      debugPrint('[GamerSocialService] fetchSocialCounts error: $e');
      return null;
    }
  }

  Future<_SyncPairResult?> _syncPairCounts({
    required String allySourceUuid,
    required String targetUuid,
    String? rawActorUid,
    String? rawTargetUid,
  }) async {
    try {
      _squadMembersCache.remove(targetUuid);
      _alliesMembersCache.remove(allySourceUuid);
      _alliesIdsCache.remove(allySourceUuid);
      _alliesCacheTime.remove(allySourceUuid);

      final results = await Future.wait<List<GamerUser>>([
        getSquadMembers(targetUuid),
        getAllies(allySourceUuid),
      ]);

      final int targetSquadCount = results[0].length;
      final int actorAlliesCount = results[1].length;
      bool isDemoTarget = false;

      // Best-effort sync to public.users (idempotent exact count — safe even alongside DB trigger)
      try {
        final targetFilter = (rawTargetUid != null &&
                rawTargetUid.isNotEmpty &&
                rawTargetUid != targetUuid)
            ? 'id.eq.$targetUuid,uid.eq.$targetUuid,uid.eq.$rawTargetUid'
            : 'id.eq.$targetUuid,uid.eq.$targetUuid';
        final targetRow = await _supabase
            .from('users')
            .select()
            .or(targetFilter)
            .maybeSingle();
        isDemoTarget = targetRow?['isDemoAccount'] == true ||
            targetRow?['is_demo_account'] == true;
        if (targetRow != null && !isDemoTarget) {
          final currentDbCount =
              (targetRow['followers_count'] as num?)?.toInt() ?? -1;
          if (currentDbCount != targetSquadCount) {
            await _supabase
                .from('users')
                .update({'followers_count': targetSquadCount})
                .eq('id', targetRow['id'].toString());
          }
        }
      } catch (_) {}

      try {
        final actorFilter = (rawActorUid != null &&
                rawActorUid.isNotEmpty &&
                rawActorUid != allySourceUuid)
            ? 'id.eq.$allySourceUuid,uid.eq.$allySourceUuid,uid.eq.$rawActorUid'
            : 'id.eq.$allySourceUuid,uid.eq.$allySourceUuid';
        final actorRow = await _supabase
            .from('users')
            .select('id, following_count')
            .or(actorFilter)
            .maybeSingle();
        if (actorRow != null) {
          final currentDbAllies =
              (actorRow['following_count'] as num?)?.toInt() ?? -1;
          if (currentDbAllies != actorAlliesCount) {
            await _supabase
                .from('users')
                .update({'following_count': actorAlliesCount})
                .eq('id', actorRow['id'].toString());
          }
        }
      } catch (_) {}

      // Keep local auth gamer profile notifier instantly synchronized
      try {
        final authService = GamerAuthService();
        final cur = authService.currentGamer;
        if (cur != null) {
          final curUuid = stringToUuid(cur.uid);
          if (curUuid == allySourceUuid) {
            authService.currentGamerNotifier.value =
                cur.copyWith(followingCount: actorAlliesCount);
          } else if (curUuid == targetUuid && !isDemoTarget) {
            authService.currentGamerNotifier.value =
                cur.copyWith(followersCount: targetSquadCount);
          }
        }
      } catch (_) {}

      return _SyncPairResult(
        squadCount: isDemoTarget ? null : targetSquadCount,
        alliesCount: actorAlliesCount,
      );
    } catch (e) {
      debugPrint('[GamerSocialService] _syncPairCounts note: $e');
      return null;
    }
  }

  static const Duration _cacheTtl = Duration(seconds: 120);
  static const int defaultPageSize = 12;
  static const String _postSelectColumns =
      'id, user_id, username, display_name, user_avatar, content, title, description, '
      'image_url, media_url, video_url, game, likes_count, comments_count, reposts_count, '
      'shares_count, is_verified, is_repost, repost_of_id, original_post_id, original_user_id, '
      'original_username, original_content, original_image_url, created_at';

  final Map<String, List<String>> _alliesIdsCache = {};
  final Map<String, DateTime> _alliesCacheTime = {};
  final Map<String, List<GamerPost>> _feedPostsCache = {};
  final Map<String, DateTime> _feedCacheTime = {};
  final Map<String, List<GamerPost>> _videoPostsCache = {};
  final Map<String, DateTime> _videoCacheTime = {};
  final Map<String, List<GamerPost>> _userPostsCache = {};
  final Map<String, DateTime> _userPostsCacheTime = {};
  final Map<String, bool> _likedStatusCache = {};
  final Map<String, List<PostComment>> _commentsCache = {};

  final StreamController<MapEntry<String, bool>> _likeUpdatesController =
      StreamController<MapEntry<String, bool>>.broadcast();
  final StreamController<String> _commentUpdatesController =
      StreamController<String>.broadcast();

  bool _isTtlValid(Map<String, DateTime> timestamps, String key) {
    final ts = timestamps[key];
    if (ts == null) return false;
    return DateTime.now().difference(ts) < _cacheTtl;
  }

  /// Invalidates feed and post caches on explicit pull-to-refresh or post creation/deletion.
  void invalidateFeedCache([String? gameTag]) {
    if (gameTag == null) {
      _feedCacheTime.clear();
      _videoCacheTime.clear();
      _userPostsCacheTime.clear();
    } else {
      _feedCacheTime.remove(gameTag);
      _videoCacheTime.remove(gameTag);
    }
  }

  Stream<List<String>> getAlliesUserIdsStream(String uid) =>
      _getAlliesUserIdsStreamInternal(uid)
          .asBroadcastStream(onCancel: (sub) => sub.cancel());

  Stream<List<String>> _getAlliesUserIdsStreamInternal(String uid) async* {
    if (uid.isEmpty) {
      yield [];
      return;
    }
    final playerUuid = stringToUuid(uid);
    if (_alliesIdsCache.containsKey(playerUuid)) {
      yield _alliesIdsCache[playerUuid]!;
    }
    while (true) {
      try {
        if (!_isTtlValid(_alliesCacheTime, playerUuid) ||
            !_alliesIdsCache.containsKey(playerUuid)) {
          final res = await _runFollowsQuery((table) => _supabase
              .from(table)
              .select('following_id')
              .eq('follower_id', playerUuid)
              .limit(200));
          final list = (res as List)
              .map((item) => item['following_id'].toString())
              .where((id) => id.isNotEmpty && id != playerUuid)
              .toList();
          _alliesIdsCache[playerUuid] = list;
          _alliesCacheTime[playerUuid] = DateTime.now();
          yield list;
        }
      } catch (e) {
        yield _alliesIdsCache[playerUuid] ?? [];
      }
      await Future.delayed(const Duration(seconds: 180));
    }
  }

  Stream<List<String>> getFollowingUserIdsStream(String uid) =>
      getAlliesUserIdsStream(uid);

  final Map<String, List<GamerUser>> _squadMembersCache = {};
  final Map<String, List<GamerUser>> _alliesMembersCache = {};

  List<GamerUser>? getCachedSquadMembers(String targetUid) {
    if (targetUid.isEmpty) return null;
    final key = stringToUuid(targetUid);
    return _squadMembersCache[key];
  }

  List<GamerUser>? getCachedAllies(String playerUid) {
    if (playerUid.isEmpty) return null;
    final key = stringToUuid(playerUid);
    return _alliesMembersCache[key];
  }

  Future<List<GamerUser>> _resolveUsersByIds(
    List<String> memberUuids, {
    required String excludeUuid,
    required String excludeRawUid,
  }) async {
    if (memberUuids.isEmpty) return [];
    final Map<String, GamerUser> resolvedByUuid = {};

    try {
      final userRows = await _supabase
          .from('users')
          .select()
          .inFilter('id', memberUuids)
          .timeout(const Duration(seconds: 8));
      for (final raw in (userRows as List)) {
        if (raw is Map) {
          final user = _rowToGamerUser(Map<String, dynamic>.from(raw));
          if (user != null) {
            final canonical = stringToUuid(user.uid);
            if (canonical != excludeUuid &&
                user.uid != excludeUuid &&
                user.uid != excludeRawUid) {
              resolvedByUuid[canonical] = user;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[GamerSocialService] _resolveUsersByIds users query note: $e');
    }

    final missingUuids =
        memberUuids.where((id) => !resolvedByUuid.containsKey(id)).toList();
    if (missingUuids.isNotEmpty) {
      try {
        final profRows = await _supabase
            .from('profiles')
            .select()
            .inFilter('id', missingUuids)
            .timeout(const Duration(seconds: 6));
        for (final raw in (profRows as List)) {
          if (raw is Map) {
            final user = _rowToGamerUser(Map<String, dynamic>.from(raw));
            if (user != null) {
              final canonical = stringToUuid(user.uid);
              if (canonical != excludeUuid &&
                  user.uid != excludeUuid &&
                  user.uid != excludeRawUid) {
                resolvedByUuid[canonical] = user;
              }
            }
          }
        }
      } catch (_) {}
    }

    // Preserve order from memberUuids
    final List<GamerUser> ordered = [];
    for (final id in memberUuids) {
      final u = resolvedByUuid[id];
      if (u != null) {
        ordered.add(u);
      }
    }
    return ordered;
  }

  Future<List<GamerUser>> getSquadMembers(String targetUid) async {
    if (targetUid.isEmpty) return [];
    final targetUuid = stringToUuid(targetUid);
    try {
      final squadRows = await _runFollowsQuery((table) => _supabase
          .from(table)
          .select('follower_id')
          .eq('following_id', targetUuid)).timeout(const Duration(seconds: 8));

      if (squadRows.isEmpty) {
        _squadMembersCache[targetUuid] = const <GamerUser>[];
        return [];
      }

      final squadMemberUuids = squadRows
          .map((r) => (r['follower_id']?.toString() ?? '').trim())
          .where((id) => id.isNotEmpty)
          .map(stringToUuid)
          .where((id) => id.isNotEmpty && id != targetUuid)
          .toSet()
          .toList();

      if (squadMemberUuids.isEmpty) {
        _squadMembersCache[targetUuid] = const <GamerUser>[];
        return [];
      }

      final users = await _resolveUsersByIds(
        squadMemberUuids,
        excludeUuid: targetUuid,
        excludeRawUid: targetUid,
      );
      _squadMembersCache[targetUuid] = users;
      return users;
    } catch (e) {
      debugPrint('[GamerSocialService] getSquadMembers error: $e');
      return _squadMembersCache[targetUuid] ?? [];
    }
  }

  Future<List<GamerUser>> getFollowers(String targetUid) =>
      getSquadMembers(targetUid);

  Future<List<GamerUser>> getAllies(String playerUid) async {
    if (playerUid.isEmpty) return [];
    final playerUuid = stringToUuid(playerUid);
    try {
      final allyRows = await _runFollowsQuery((table) => _supabase
          .from(table)
          .select('following_id')
          .eq('follower_id', playerUuid)).timeout(const Duration(seconds: 8));

      if (allyRows.isEmpty) {
        _alliesMembersCache[playerUuid] = const <GamerUser>[];
        return [];
      }

      final allyUuids = allyRows
          .map((r) => (r['following_id']?.toString() ?? '').trim())
          .where((id) => id.isNotEmpty)
          .map(stringToUuid)
          .where((id) => id.isNotEmpty && id != playerUuid)
          .toSet()
          .toList();

      if (allyUuids.isEmpty) {
        _alliesMembersCache[playerUuid] = const <GamerUser>[];
        return [];
      }

      final users = await _resolveUsersByIds(
        allyUuids,
        excludeUuid: playerUuid,
        excludeRawUid: playerUid,
      );
      _alliesMembersCache[playerUuid] = users;
      return users;
    } catch (e) {
      debugPrint('[GamerSocialService] getAllies error: $e');
      return _alliesMembersCache[playerUuid] ?? [];
    }
  }

  Future<List<GamerUser>> getFollowing(String followerUid) =>
      getAllies(followerUid);

  GamerUser? _rowToGamerUser(Map<String, dynamic> row) {
    try {
      final rawUid = (row['id'] ?? row['uid'] ?? '').toString();
      if (rawUid.isEmpty) return null;
      return GamerUser.fromMap(row, rawUid);
    } catch (e) {
      debugPrint('[GamerSocialService] _rowToGamerUser error: $e');
      return null;
    }
  }

  // ==========================================
  // POSTS & FEED SYSTEM
  // ==========================================

  Future<String> createPost({
    required String userId,
    required String username,
    required String displayName,
    required String userPhoto,
    required String text,
    required String gameTag,
    String? imageUrl,
    String? mediaUrl,
    String? videoUrl,
    String? content,
    String? game,
  }) async {
    // ============ FIX: Sirf auth.currentUser.id — koi fallback nahi ============
    final authUserId = _supabase.auth.currentUser?.id;

    if (authUserId == null || authUserId.isEmpty) {
      throw Exception(
          'User not authenticated. Please log in again to publish a post.');
    }

    final effectiveUserId = authUserId;
    final postUuid = stringToUuid(effectiveUserId);

    // ============ FIX: users table se FRESH display_name aur avatar lo ============
    String freshUsername = username;
    String freshDisplayName = displayName;
    String freshAvatar = userPhoto;

    try {
      final userRow = await _supabase
          .from('users')
          .select('username, display_name, avatar_url')
          .eq('id', effectiveUserId)
          .maybeSingle();

      if (userRow != null) {
        final u = (userRow['username'] ?? '').toString();
        final d = (userRow['display_name'] ?? '').toString();
        final a = (userRow['avatar_url'] ?? '').toString();
        if (u.isNotEmpty) freshUsername = u;
        if (d.isNotEmpty) freshDisplayName = d;
        if (a.isNotEmpty) freshAvatar = a;
      }
    } catch (e) {
      debugPrint('[GamerSocialService] Note fetching fresh user data: $e');
    }

    final postContent = text.isNotEmpty ? text : (content ?? '');
    final finalGame =
        (gameTag.isNotEmpty && gameTag != 'BGMI') ? gameTag : (game ?? gameTag);
    final String? finalMedia = GamerPost.sanitizePostMediaUrl(imageUrl) ??
        GamerPost.sanitizePostMediaUrl(mediaUrl);
    final String? finalVideo = GamerPost.sanitizePostMediaUrl(videoUrl);

    await _ensureUserExists(
      userId: effectiveUserId,
      username: freshUsername,
      displayName: freshDisplayName,
      userPhoto: freshAvatar,
    );

    try {
      final response = await _supabase
          .from('posts')
          .insert({
            'user_id': postUuid,
            'username': freshUsername,
            'display_name': freshDisplayName,
            'user_avatar': freshAvatar,
            'content': postContent,
            'image_url': finalMedia,
            'video_url': finalVideo,
            'game': finalGame,
            'media_url': finalMedia ?? finalVideo,
            'likes_count': 0,
            'comments_count': 0,
          })
          .select()
          .single();

      invalidateFeedCache();
      feedRefreshNotifier.value++;
      return response['id'].toString();
    } catch (e) {
      debugPrint('[GamerSocialService] Error saving post: $e');
      rethrow;
    }
  }

  static bool _postColumnsProbeFailed = false;

  /// Paginated fetch of feed posts (page size 15–20) with TTL cache for page 0.
  Future<List<GamerPost>> fetchFeedPostsPage({
    String? gameTag,
    int page = 0,
    int pageSize = defaultPageSize,
    bool forceRefresh = false,
  }) async {
    final cacheKey = gameTag ?? 'All';
    if (page == 0 &&
        !forceRefresh &&
        _isTtlValid(_feedCacheTime, cacheKey) &&
        _feedPostsCache.containsKey(cacheKey)) {
      final cached = _feedPostsCache[cacheKey]!;
      return cached.length > pageSize ? cached.sublist(0, pageSize) : cached;
    }

    try {
      final int start = page * pageSize;
      final int end = start + pageSize - 1;
      List<dynamic> data;
      if (!_postColumnsProbeFailed) {
        try {
          var query = _supabase.from('posts').select(_postSelectColumns);
          if (gameTag != null && gameTag != 'All') {
            query = query.eq('game', gameTag);
          }
          data = await query.order('created_at', ascending: false).range(start, end);
        } catch (e) {
          final err = e.toString().toLowerCase();
          if (err.contains('42703') || err.contains('column') || err.contains('does not exist')) {
            _postColumnsProbeFailed = true;
          }
          var query = _supabase.from('posts').select();
          if (gameTag != null && gameTag != 'All') {
            query = query.eq('game', gameTag);
          }
          data = await query.order('created_at', ascending: false).range(start, end);
        }
      } else {
        var query = _supabase.from('posts').select();
        if (gameTag != null && gameTag != 'All') {
          query = query.eq('game', gameTag);
        }
        data = await query.order('created_at', ascending: false).range(start, end);
      }
      final list = data.map((map) => GamerPost.fromMap(map)).toList();

      if (page == 0) {
        _feedPostsCache[cacheKey] = list;
        _feedCacheTime[cacheKey] = DateTime.now();
      } else {
        final existing = List<GamerPost>.from(_feedPostsCache[cacheKey] ?? []);
        final existingIds = existing.map((e) => e.postId).toSet();
        for (final item in list) {
          if (!existingIds.contains(item.postId)) {
            existing.add(item);
          }
        }
        _feedPostsCache[cacheKey] = existing;
        _feedCacheTime[cacheKey] = DateTime.now();
      }
      return list;
    } catch (e) {
      debugPrint('[GamerSocialService] fetchFeedPostsPage error: $e');
      if (page == 0 && _feedPostsCache.containsKey(cacheKey)) {
        return _feedPostsCache[cacheKey]!;
      }
      return [];
    }
  }

  Stream<List<GamerPost>> getAllPostsStream({String? gameTag}) =>
      _getAllPostsStreamInternal(gameTag: gameTag)
          .asBroadcastStream(onCancel: (sub) => sub.cancel());

  Stream<List<GamerPost>> _getAllPostsStreamInternal({String? gameTag}) async* {
    final cacheKey = gameTag ?? 'All';
    if (_feedPostsCache.containsKey(cacheKey)) {
      yield _feedPostsCache[cacheKey]!;
    }
    while (true) {
      try {
        if (!_isTtlValid(_feedCacheTime, cacheKey) ||
            !_feedPostsCache.containsKey(cacheKey)) {
          var query = _supabase.from('posts').select();
          if (gameTag != null && gameTag != 'All') {
            query = query.eq('game', gameTag);
          }
          final data =
              await query.order('created_at', ascending: false).range(0, defaultPageSize - 1);
          final list =
              (data as List).map((map) => GamerPost.fromMap(map)).toList();
          _feedPostsCache[cacheKey] = list;
          _feedCacheTime[cacheKey] = DateTime.now();
          yield list;
        }
      } catch (e) {
        debugPrint('[GamerSocialService] getAllPosts error: $e');
        if (_feedPostsCache.containsKey(cacheKey)) {
          yield _feedPostsCache[cacheKey]!;
        }
      }
      await Future.delayed(const Duration(seconds: 180));
    }
  }

  Stream<List<GamerPost>> getVideosStream({String? gameTag}) =>
      _getVideosStreamInternal(gameTag: gameTag)
          .asBroadcastStream(onCancel: (sub) => sub.cancel());

  Stream<List<GamerPost>> _getVideosStreamInternal({String? gameTag}) async* {
    final cacheKey = gameTag ?? 'All';
    if (_videoPostsCache.containsKey(cacheKey)) {
      yield _videoPostsCache[cacheKey]!;
    }
    while (true) {
      try {
        if (!_isTtlValid(_videoCacheTime, cacheKey) ||
            !_videoPostsCache.containsKey(cacheKey)) {
          var query =
              _supabase.from('posts').select().not('video_url', 'is', null);
          if (gameTag != null && gameTag != 'All') {
            query = query.eq('game', gameTag);
          }
          final data =
              await query.order('created_at', ascending: false).range(0, defaultPageSize - 1);
          final list = (data as List)
              .map((map) => GamerPost.fromMap(map))
              .where((p) => p.videoUrl != null && p.videoUrl!.trim().isNotEmpty)
              .toList();
          _videoPostsCache[cacheKey] = list;
          _videoCacheTime[cacheKey] = DateTime.now();
          yield list;
        }
      } catch (e) {
        debugPrint('[GamerSocialService] getVideosStream error: $e');
        if (_videoPostsCache.containsKey(cacheKey)) {
          yield _videoPostsCache[cacheKey]!;
        }
      }
      await Future.delayed(const Duration(seconds: 180));
    }
  }

  Stream<List<GamerPost>> getUserPostsStream(String userId, [String? username]) =>
      _getUserPostsStreamInternal(userId, username)
          .asBroadcastStream(onCancel: (sub) => sub.cancel());

  Stream<List<GamerPost>> _getUserPostsStreamInternal(String userId,
      [String? username]) async* {
    final uuid = stringToUuid(userId);
    if (_userPostsCache.containsKey(uuid)) {
      yield _userPostsCache[uuid]!;
    }
    while (true) {
      try {
        if (!_isTtlValid(_userPostsCacheTime, uuid) ||
            !_userPostsCache.containsKey(uuid)) {
          final data = await _supabase
              .from('posts')
              .select()
              .eq('user_id', uuid)
              .order('created_at', ascending: false)
              .range(0, defaultPageSize - 1);
          final list =
              (data as List).map((map) => GamerPost.fromMap(map)).toList();
          _userPostsCache[uuid] = list;
          _userPostsCacheTime[uuid] = DateTime.now();
          yield list;
        }
      } catch (e) {
        debugPrint('[GamerSocialService] getUserPostsStream error: $e');
        if (_userPostsCache.containsKey(uuid)) {
          yield _userPostsCache[uuid]!;
        }
      }
      await Future.delayed(const Duration(seconds: 180));
    }
  }

  Future<void> deletePost(
      {required String postId, required String userId}) async {
    try {
      await deletePostStrict(postId: postId, userId: userId);
    } catch (e) {
      debugPrint('[GamerSocialService] Error deleting post: $e');
    }
  }

  /// Deletes a post and its associated likes/comments, rethrowing only if the post deletion itself fails.
  Future<void> deletePostStrict(
      {required String postId, required String userId}) async {
    try {
      await _supabase.from('likes').delete().eq('post_id', postId);
    } catch (_) {}
    try {
      await _supabase.from('comments').delete().eq('post_id', postId);
    } catch (_) {}
    await _supabase.from('posts').delete().eq('id', postId);
    invalidateFeedCache();
    feedRefreshNotifier.value++;
  }

  // ==========================================
  // REPOST / QUOTE POST SYSTEM
  // ==========================================

  Future<String> createRepost({
    required String originalPostId,
    required String originalAuthorId,
    required String originalAuthorUsername,
    String? originalAuthorAvatar,
    String? originalContent,
    String? originalImageUrl,
    String? originalGame,
    String? quoteText,
  }) async {
    final authUserId = _supabase.auth.currentUser?.id;
    if (authUserId == null || authUserId.isEmpty) {
      throw Exception('User not authenticated. Please log in to repost.');
    }

    final postUuid = stringToUuid(authUserId);
    String freshUsername = 'gamer';
    String freshDisplayName = 'Gamer';
    String freshAvatar = '';

    try {
      final userRow = await _supabase
          .from('users')
          .select('username, display_name, avatar_url')
          .eq('id', authUserId)
          .maybeSingle();

      if (userRow != null) {
        freshUsername = (userRow['username'] ?? '').toString();
        freshDisplayName = (userRow['display_name'] ?? '').toString();
        freshAvatar = (userRow['avatar_url'] ?? '').toString();
      }
    } catch (_) {}

    await _ensureUserExists(
      userId: authUserId,
      username: freshUsername,
      displayName: freshDisplayName,
      userPhoto: freshAvatar,
    );

    final isQuote = quoteText != null && quoteText.trim().isNotEmpty;
    final finalContent = isQuote ? quoteText.trim() : (originalContent ?? '');
    final finalGame = (originalGame != null && originalGame.isNotEmpty) ? originalGame : 'BGMI';
    final bool isOrigSteam = originalAuthorId == 'system_steam' ||
        originalPostId.startsWith('steam_');
    final String? cleanOrigImg = GamerPost.sanitizePostMediaUrl(
      originalImageUrl,
      isSteamNews: isOrigSteam,
    );
    final String? topLevelImg = isQuote ? null : cleanOrigImg;

    Map<String, dynamic>? response;
    try {
      // 1. Try full schema with repost columns
      response = await _supabase
          .from('posts')
          .insert({
            'user_id': postUuid,
            'username': freshUsername,
            'display_name': freshDisplayName,
            'user_avatar': freshAvatar,
            'content': finalContent,
            'image_url': topLevelImg,
            'media_url': topLevelImg,
            'game': finalGame,
            'likes_count': 0,
            'comments_count': 0,
            'reposts_count': 0,
            'shares_count': 0,
            'is_repost': true,
            'repost_of_id': originalPostId,
            'repost_type': isQuote ? 'quote' : 'instant',
            'original_author_id': originalAuthorId,
            'original_author_username': originalAuthorUsername,
            'original_author_avatar': originalAuthorAvatar,
            'original_content': originalContent,
            'original_image_url': cleanOrigImg,
          })
          .select()
          .single();
    } catch (e) {
      debugPrint('[GamerSocialService] Extended repost schema fallback: $e');
      // Fallback if some custom columns not yet in DB table
      final fallbackContent = isQuote
          ? '${quoteText.trim()}\n\n🔁 Reposted from @$originalAuthorUsername:\n${originalContent ?? ""}'
          : '🔁 Reposted from @$originalAuthorUsername:\n${originalContent ?? ""}';
      response = await _supabase
          .from('posts')
          .insert({
            'user_id': postUuid,
            'username': freshUsername,
            'display_name': freshDisplayName,
            'user_avatar': freshAvatar,
            'content': fallbackContent,
            'image_url': cleanOrigImg,
            'media_url': cleanOrigImg,
            'game': finalGame,
            'likes_count': 0,
            'comments_count': 0,
          })
          .select()
          .single();
    }

    // 2. Track in reposts table
    try {
      await _supabase.from('reposts').insert({
        'post_id': originalPostId,
        'user_id': authUserId,
        'username': freshUsername,
      });
    } catch (_) {}

    // 3. Increment shares_count / reposts_count on original post
    try {
      final origRow = await _supabase
          .from('posts')
          .select('shares_count, reposts_count')
          .eq('id', originalPostId)
          .maybeSingle();

      if (origRow != null) {
        final curShares = (origRow['shares_count'] as num?)?.toInt() ?? 0;
        final curReposts = (origRow['reposts_count'] as num?)?.toInt() ?? 0;
        await _supabase.from('posts').update({
          'shares_count': curShares + 1,
          'reposts_count': curReposts + 1,
        }).eq('id', originalPostId);
      }
    } catch (_) {}

    // 4. Send notification to original post author
    if (originalAuthorId.isNotEmpty && originalAuthorId != authUserId) {
      try {
        final snippet = (originalContent != null && originalContent.length > 40)
            ? '${originalContent.substring(0, 40)}...'
            : (originalContent ?? 'post');
        NotificationService().sendNotification(
          userId: originalAuthorId,
          senderId: authUserId,
          senderName: freshDisplayName,
          senderAvatar: freshAvatar,
          title: '🔁 New Repost!',
          body: isQuote
              ? '@$freshUsername quoted your post: "$snippet"'
              : '@$freshUsername reposted your post: "$snippet"',
          type: 'social',
          data: {'post_id': originalPostId, 'type': 'repost'},
        );
      } catch (_) {}
    }

    invalidateFeedCache();
    feedRefreshNotifier.value++;
    return response['id']?.toString() ?? '';
  }

  Future<bool> undoRepost({
    required String originalPostId,
    required String userId,
  }) async {
    final authUserId = _supabase.auth.currentUser?.id ?? userId;
    final postUuid = stringToUuid(authUserId);

    try {
      // 1. Remove from reposts tracking table
      try {
        await _supabase
            .from('reposts')
            .delete()
            .eq('post_id', originalPostId)
            .eq('user_id', authUserId);
      } catch (_) {}

      // 2. Remove the reposted post item from posts table
      try {
        await _supabase
            .from('posts')
            .delete()
            .eq('user_id', postUuid)
            .eq('repost_of_id', originalPostId);
      } catch (_) {
        // Fallback search
        await _supabase
            .from('posts')
            .delete()
            .eq('user_id', postUuid)
            .ilike('content', '%@%');
      }

      // 3. Decrement shares_count / reposts_count on original post
      try {
        final origRow = await _supabase
            .from('posts')
            .select('shares_count, reposts_count')
            .eq('id', originalPostId)
            .maybeSingle();

        if (origRow != null) {
          final curShares = (origRow['shares_count'] as num?)?.toInt() ?? 0;
          final curReposts = (origRow['reposts_count'] as num?)?.toInt() ?? 0;
          await _supabase.from('posts').update({
            if (curShares > 0) 'shares_count': curShares - 1,
            if (curReposts > 0) 'reposts_count': curReposts - 1,
          }).eq('id', originalPostId);
        }
      } catch (_) {}

      invalidateFeedCache();
      feedRefreshNotifier.value++;
      return true;
    } catch (e) {
      debugPrint('[GamerSocialService] undoRepost error: $e');
      return false;
    }
  }

  /// Event-driven + cached stream of whether [userId] liked [postId].
  /// Queries Supabase at most once per (userId, postId) session and emits
  /// instant local updates when [toggleLike] is called (zero 3-second polling!).
  Stream<bool> isPostLikedStream(String postId, String userId) {
    if (userId.isEmpty || postId.isEmpty) {
      return Stream.value(false);
    }
    final cacheKey = '$userId:$postId';
    Stream<bool> stream() async* {
      if (_likedStatusCache.containsKey(cacheKey)) {
        yield _likedStatusCache[cacheKey]!;
      } else {
        try {
          final existing = await _supabase
              .from('likes')
              .select('id')
              .eq('post_id', postId)
              .eq('user_id', userId)
              .maybeSingle();
          final liked = existing != null;
          _likedStatusCache[cacheKey] = liked;
          yield liked;
        } catch (e) {
          yield _likedStatusCache[cacheKey] ?? false;
        }
      }

      await for (final update in _likeUpdatesController.stream) {
        if (update.key == cacheKey) {
          yield update.value;
        }
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  Future<void> toggleLike({
    required String postId,
    required String userId,
    String? postAuthorId,
  }) async {
    final cacheKey = '$userId:$postId';
    try {
      final existing = await _supabase
          .from('likes')
          .select('id')
          .eq('post_id', postId)
          .eq('user_id', userId)
          .maybeSingle();

      if (existing != null) {
        _likedStatusCache[cacheKey] = false;
        if (!_likeUpdatesController.isClosed) {
          _likeUpdatesController.add(MapEntry(cacheKey, false));
        }
        await _supabase.from('likes').delete().eq('id', existing['id']);
      } else {
        _likedStatusCache[cacheKey] = true;
        if (!_likeUpdatesController.isClosed) {
          _likeUpdatesController.add(MapEntry(cacheKey, true));
        }
        await _supabase.from('likes').insert({
          'post_id': postId,
          'user_id': userId,
        });

        if (postAuthorId != null && postAuthorId.isNotEmpty && postAuthorId != userId) {
          try {
            final currentGamer = GamerAuthService().currentGamer;
            NotificationService().sendLikeNotification(
              targetUserId: postAuthorId,
              likerId: userId,
              likerName: currentGamer?.displayName ?? 'A Gamer',
              postId: postId,
              likerAvatar: currentGamer?.photoUrl,
            );
          } catch (_) {}
        }
      }

      // Sync exact likes_count on posts table (best-effort)
      try {
        final likeRows = await _supabase
            .from('likes')
            .select('id')
            .eq('post_id', postId);
        final int exactLikes = (likeRows as List).length;
        await _supabase
            .from('posts')
            .update({'likes_count': exactLikes})
            .eq('id', postId);
      } catch (_) {}
    } catch (e) {
      debugPrint('[GamerSocialService] toggleLike error: $e');
    }
  }

  static final RegExp _commentPlaceholderNameRegex = RegExp(
    r'^(user|gamer|player)[_\-\s]?[a-f0-9]{4,}$',
    caseSensitive: false,
  );
  static final RegExp _commentUuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static bool isPlaceholderUsername(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return true;
    final lower = s.toLowerCase();
    if (lower == 'null' ||
        lower == 'undefined' ||
        lower == 'gamer' ||
        lower == 'player' ||
        lower == 'user' ||
        lower == 'unknown' ||
        lower == 'anonymous' ||
        lower == 'a gamer') {
      return true;
    }
    if (_commentUuidRegex.hasMatch(s)) return true;
    if (_commentPlaceholderNameRegex.hasMatch(s)) return true;
    return false;
  }

  final Map<String, Map<String, String>> _commentAuthorCache = {};

  List<PostComment>? getCachedComments(String postId) => _commentsCache[postId];

  String _pickRealCommentField(List<dynamic> candidates, {String fallback = ''}) {
    for (final c in candidates) {
      final s = (c ?? '').toString().trim();
      if (!isPlaceholderUsername(s)) return s;
    }
    for (final c in candidates) {
      final s = (c ?? '').toString().trim();
      if (s.isNotEmpty && s.toLowerCase() != 'null') return s;
    }
    return fallback;
  }

  Future<List<PostComment>> _enrichCommentsWithAuthorProfiles(
      List<PostComment> rawComments) async {
    if (rawComments.isEmpty) return rawComments;

    final userIds = rawComments
        .map((c) => c.userId.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    final idsToFetch = userIds.where((id) {
      final cached = _commentAuthorCache[id.toLowerCase()];
      if (cached == null) return true;
      return isPlaceholderUsername(cached['displayName']);
    }).toList();

    if (idsToFetch.isNotEmpty) {
      final uuidIds = idsToFetch.where((id) => _commentUuidRegex.hasMatch(id)).toList();

      void mergeAuthorRow(Map<String, dynamic> row, {required bool isPrimaryProfile}) {
        final keys = <String>{
          (row['id'] ?? '').toString().trim().toLowerCase(),
          (row['uid'] ?? '').toString().trim().toLowerCase(),
        }..removeWhere((k) => k.isEmpty);
        if (keys.isEmpty) return;

        final rowUsername = (row['username'] ?? row['tag'] ?? '').toString().trim();
        final rowDisplay = _pickRealCommentField([
          row['display_name'],
          row['displayName'],
          row['full_name'],
          row['name'],
          row['in_game_name'],
          rowUsername,
        ]);
        final rowAvatar = (row['avatar_url'] ??
                row['photo_url'] ??
                row['photoUrl'] ??
                row['user_avatar'] ??
                '')
            .toString()
            .trim();

        for (final key in keys) {
          final existing = Map<String, String>.from(_commentAuthorCache[key] ?? {});
          final prevDisplay = existing['displayName'] ?? '';
          final prevUsername = existing['username'] ?? '';
          final prevAvatar = existing['avatar'] ?? '';

          if (rowDisplay.isNotEmpty &&
              !isPlaceholderUsername(rowDisplay) &&
              (isPrimaryProfile || isPlaceholderUsername(prevDisplay))) {
            existing['displayName'] = rowDisplay;
          } else if (prevDisplay.isEmpty && rowDisplay.isNotEmpty) {
            existing['displayName'] = rowDisplay;
          }

          if (rowUsername.isNotEmpty &&
              !isPlaceholderUsername(rowUsername) &&
              (isPrimaryProfile || isPlaceholderUsername(prevUsername))) {
            existing['username'] = rowUsername;
          } else if (prevUsername.isEmpty && rowUsername.isNotEmpty) {
            existing['username'] = rowUsername;
          }

          if (rowAvatar.isNotEmpty && (isPrimaryProfile || prevAvatar.isEmpty)) {
            existing['avatar'] = rowAvatar;
          }
          _commentAuthorCache[key] = existing;
        }
      }

      // Query public.profiles FIRST (authoritative real usernames), and public.users in parallel
      final List<Future<void>> lookups = [];
      if (uuidIds.isNotEmpty) {
        lookups.add(() async {
          try {
            final res = await _supabase
                .from('profiles')
                .select('id, username, display_name, full_name, avatar_url')
                .inFilter('id', uuidIds)
                .timeout(const Duration(seconds: 5));
            for (final r in (res as List)) {
              if (r is Map) {
                mergeAuthorRow(Map<String, dynamic>.from(r), isPrimaryProfile: true);
              }
            }
          } catch (_) {
            try {
              final res = await _supabase
                  .from('profiles')
                  .select('id, username, display_name, avatar_url')
                  .inFilter('id', uuidIds)
                  .timeout(const Duration(seconds: 5));
              for (final r in (res as List)) {
                if (r is Map) {
                  mergeAuthorRow(Map<String, dynamic>.from(r), isPrimaryProfile: true);
                }
              }
            } catch (_) {}
          }
        }());

        lookups.add(() async {
          try {
            final res = await _supabase
                .from('users')
                .select('id, uid, username, display_name, avatar_url, photo_url')
                .inFilter('id', uuidIds)
                .timeout(const Duration(seconds: 5));
            for (final r in (res as List)) {
              if (r is Map) {
                mergeAuthorRow(Map<String, dynamic>.from(r), isPrimaryProfile: false);
              }
            }
          } catch (_) {}
        }());
      }

      final nonUuidIds = idsToFetch.where((id) => !_commentUuidRegex.hasMatch(id)).toList();
      if (nonUuidIds.isNotEmpty) {
        lookups.add(() async {
          try {
            final res = await _supabase
                .from('users')
                .select('id, uid, username, display_name, avatar_url, photo_url')
                .inFilter('uid', nonUuidIds)
                .timeout(const Duration(seconds: 5));
            for (final r in (res as List)) {
              if (r is Map) {
                mergeAuthorRow(Map<String, dynamic>.from(r), isPrimaryProfile: false);
              }
            }
          } catch (_) {}
        }());
      }

      if (lookups.isNotEmpty) {
        await Future.wait(lookups);
      }
    }

    final currentGamer = GamerAuthService().currentGamer;
    final currentAuthUid = (_supabase.auth.currentUser?.id ?? '').trim().toLowerCase();

    return rawComments.map((c) {
      final uidKey = c.userId.trim().toLowerCase();
      final cached = _commentAuthorCache[uidKey];
      final isMe = uidKey.isNotEmpty &&
          (uidKey == currentAuthUid ||
              (currentGamer != null &&
                  uidKey == currentGamer.uid.trim().toLowerCase()));

      final resolvedDisplay = _pickRealCommentField(
        [
          cached?['displayName'],
          if (isMe) currentGamer?.displayName,
          if (isMe) currentGamer?.username,
          c.displayName,
          c.username,
        ],
        fallback: 'Gamer',
      );
      final resolvedUsername = _pickRealCommentField(
        [
          cached?['username'],
          if (isMe) currentGamer?.username,
          c.username,
          resolvedDisplay,
        ],
        fallback: '',
      );
      final resolvedPhoto = (cached?['avatar']?.isNotEmpty == true)
          ? cached!['avatar']!
          : (c.userPhoto.isNotEmpty
              ? c.userPhoto
              : (isMe ? (currentGamer?.photoUrl ?? '') : ''));

      return PostComment(
        commentId: c.commentId,
        userId: c.userId,
        username: resolvedUsername,
        displayName: resolvedDisplay,
        userPhoto: resolvedPhoto,
        text: c.text,
        createdAt: c.createdAt,
      );
    }).toList();
  }

  Stream<List<PostComment>> getCommentsStream(String postId) =>
      _getCommentsStreamInternal(postId)
          .asBroadcastStream(onCancel: (sub) => sub.cancel());

  Stream<List<PostComment>> _getCommentsStreamInternal(String postId) async* {
    if (postId.isEmpty) {
      yield [];
      return;
    }
    if (_commentsCache.containsKey(postId)) {
      yield _commentsCache[postId]!;
    }

    Future<List<PostComment>> fetchComments() async {
      List<dynamic> data;
      try {
        data = await _supabase
            .from('comments')
            .select('id, post_id, user_id, username, content, created_at')
            .eq('post_id', postId)
            .order('created_at', ascending: true)
            .range(0, 49)
            .timeout(const Duration(seconds: 8));
      } catch (_) {
        data = await _supabase
            .from('comments')
            .select()
            .eq('post_id', postId)
            .order('created_at', ascending: true)
            .range(0, 49)
            .timeout(const Duration(seconds: 8));
      }
      final parsed = data
          .whereType<Map>()
          .map((map) => PostComment.fromMap(Map<String, dynamic>.from(map)))
          .toList();
      final enriched = await _enrichCommentsWithAuthorProfiles(parsed);
      _commentsCache[postId] = enriched;
      return enriched;
    }

    try {
      yield await fetchComments();
    } catch (_) {
      yield _commentsCache[postId] ?? [];
    }

    // Only refresh when a new comment is added on this post (no 3-second polling loop!)
    await for (final updatedPostId in _commentUpdatesController.stream) {
      if (updatedPostId == postId) {
        try {
          yield await fetchComments();
        } catch (_) {
          yield _commentsCache[postId] ?? [];
        }
      }
    }
  }

  Future<void> addComment({
    required String postId,
    required String userId,
    required String username,
    required String text,
    String? postAuthorId,
    String? displayName,
    String? userPhoto,
  }) async {
    try {
      final currentGamer = GamerAuthService().currentGamer;
      final authMeta = _supabase.auth.currentUser?.userMetadata;

      String resolvedUsername = _pickRealCommentField([
        username,
        displayName,
        currentGamer?.username,
        currentGamer?.displayName,
        authMeta?['username'],
        authMeta?['display_name'],
        authMeta?['full_name'],
        authMeta?['name'],
      ]);
      String resolvedDisplayName = _pickRealCommentField([
        displayName,
        currentGamer?.displayName,
        username,
        currentGamer?.username,
        authMeta?['display_name'],
        authMeta?['full_name'],
        authMeta?['name'],
        authMeta?['username'],
      ]);

      // If still placeholder (e.g. cold cache), look up authoritative profiles row once
      if (isPlaceholderUsername(resolvedUsername) ||
          isPlaceholderUsername(resolvedDisplayName)) {
        try {
          final lookupId = _commentUuidRegex.hasMatch(userId.trim())
              ? userId.trim()
              : (_supabase.auth.currentUser?.id ?? '').trim();
          if (lookupId.isNotEmpty) {
            final prof = await _supabase
                .from('profiles')
                .select('username, display_name, full_name, avatar_url')
                .eq('id', lookupId)
                .maybeSingle()
                .timeout(const Duration(seconds: 4));
            if (prof != null) {
              resolvedUsername = _pickRealCommentField([
                prof['username'],
                prof['display_name'],
                prof['full_name'],
                resolvedUsername,
              ], fallback: 'Gamer');
              resolvedDisplayName = _pickRealCommentField([
                prof['display_name'],
                prof['full_name'],
                prof['username'],
                resolvedDisplayName,
              ], fallback: 'Gamer');
            }
          }
        } catch (_) {}
      }

      if (resolvedUsername.isEmpty) resolvedUsername = 'Gamer';
      if (resolvedDisplayName.isEmpty) resolvedDisplayName = resolvedUsername;

      bool inserted = false;
      try {
        await _supabase.from('comments').insert({
          'post_id': postId,
          'user_id': userId,
          'username': resolvedUsername,
          'content': text,
        });
        inserted = true;
      } catch (_) {}
      if (!inserted) {
        await _supabase.from('comments').insert({
          'post_id': postId,
          'user_id': userId,
          'content': text,
        });
      }

      if (!_commentUpdatesController.isClosed) {
        _commentUpdatesController.add(postId);
      }

      // Sync exact comments_count on posts table (best-effort)
      try {
        final commentRows = await _supabase
            .from('comments')
            .select('id')
            .eq('post_id', postId);
        final int exactComments = (commentRows as List).length;
        await _supabase
            .from('posts')
            .update({'comments_count': exactComments})
            .eq('id', postId);
      } catch (_) {}

      if (postAuthorId != null && postAuthorId.isNotEmpty && postAuthorId != userId) {
        try {
          NotificationService().sendCommentNotification(
            targetUserId: postAuthorId,
            commenterId: userId,
            commenterName: resolvedDisplayName,
            postId: postId,
            commentText: text,
            commenterAvatar: userPhoto ?? currentGamer?.photoUrl,
          );
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[GamerSocialService] addComment error: $e');
    }
  }

  Future<List<GamerUser>> searchUsers(String query) async {
    final raw = query.trim();
    if (raw.isEmpty) return [];
    try {
      final q = raw.startsWith('@')
          ? raw.substring(1).trim().toLowerCase()
          : raw.toLowerCase();
      if (q.isEmpty) return [];

      final uuidRegex = RegExp(
          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
      final isUuid = uuidRegex.hasMatch(q);

      final Map<String, GamerUser> matched = {};

      void addRows(List<dynamic> rows) {
        for (final r in rows) {
          if (r is! Map) continue;
          final map = Map<String, dynamic>.from(r);
          final u = _rowToGamerUser(map);
          if (u != null && u.uid.isNotEmpty) {
            matched[u.uid.toLowerCase()] = u;
          }
        }
      }

      try {
        final filters = <String>[
          'username.ilike.%$q%',
          'display_name.ilike.%$q%',
          'uid.ilike.%$q%',
          'game_id.ilike.%$q%',
          if (isUuid) 'id.eq.$q',
        ];
        final rows = await _supabase
            .from('users')
            .select()
            .or(filters.join(','))
            .limit(25);
        addRows(rows as List);
      } catch (_) {
        final filters = <String>[
          'username.ilike.%$q%',
          'display_name.ilike.%$q%',
          if (isUuid) 'id.eq.$q',
        ];
        final rows = await _supabase
            .from('users')
            .select()
            .or(filters.join(','))
            .limit(25);
        addRows(rows as List);
      }

      if (matched.length < 10) {
        try {
          final fallbackRows = await _supabase
              .from('users')
              .select()
              .order('created_at', ascending: false)
              .limit(80);
          final filtered = (fallbackRows as List).where((r) {
            if (r is! Map) return false;
            final idStr = (r['id'] ?? '').toString().toLowerCase();
            final uidStr = (r['uid'] ?? '').toString().toLowerCase();
            final uname = (r['username'] ?? '').toString().toLowerCase();
            final dname = (r['display_name'] ?? '').toString().toLowerCase();
            final gid = (r['game_id'] ?? '').toString().toLowerCase();
            return dname.contains(q) ||
                uname.contains(q) ||
                idStr.contains(q) ||
                uidStr.contains(q) ||
                gid.contains(q);
          }).toList();
          addRows(filtered);
        } catch (_) {}
      }

      // Also query `public.profiles` so users who registered an account before creating a `users` row are found cleanly
      try {
        final profFilters = <String>[
          'username.ilike.%$q%',
          'display_name.ilike.%$q%',
          if (isUuid) 'id.eq.$q',
        ];
        final profRows = await _supabase
            .from('profiles')
            .select()
            .or(profFilters.join(','))
            .limit(25);
        for (final r in (profRows as List)) {
          if (r is! Map) continue;
          final map = Map<String, dynamic>.from(r);
          final rawId = (map['id'] ?? '').toString().trim();
          if (rawId.isEmpty) continue;
          if (!matched.containsKey(rawId.toLowerCase())) {
            final u = GamerUser.fromMap(map, rawId);
            if (u.uid.isNotEmpty) {
              matched[u.uid.toLowerCase()] = u;
            }
          }
        }
      } catch (_) {}

      return matched.values.toList();
    } catch (e) {
      debugPrint('[GamerSocialService] searchUsers error: $e');
      return [];
    }
  }

  Stream<List<GamerUser>> getSuggestedGamersStream({int limit = 15}) {
    return Stream.value([]);
  }

  Future<int> fixOldNewsImages() async {
    return 0;
  }
}