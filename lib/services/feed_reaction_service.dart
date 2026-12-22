import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/feed_reaction_model.dart';
import 'supabase_service.dart';

/// Unified persistence and reactive state manager for Facebook-style feed
/// reactions and comments across ALL feed cards (user posts, reposts,
/// Steam Gaming News, Free Fire, and Destructoid cards).
///
/// Storage strategy:
/// 1. Primary table: `public.post_reactions` (supports all 6 reaction types
///    plus TEXT `post_id` for both UUID posts and news items).
/// 2. Automatic graceful fallback: `public.likes` (tries `reaction_type`
///    column first; if not yet migrated, falls back to base `likes` columns
///    while preserving reaction types locally so UI never errors out).
/// 3. Comments: `public.comments` (TEXT `post_id` works for both user posts
///    and gaming news cards) plus syncing `posts.comments_count` &
///    `posts.likes_count` for UUID user posts.
class FeedReactionService {
  FeedReactionService._();
  static final FeedReactionService instance = FeedReactionService._();

  static const String _reactionsCacheKey = 'feed_reactions_cache_v1';
  static const String _commentCountsCacheKey = 'feed_comment_counts_cache_v1';

  static final RegExp _uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  final Map<String, ValueNotifier<FeedReactionSummary>> _reactionNotifiers =
      <String, ValueNotifier<FeedReactionSummary>>{};
  final Map<String, ValueNotifier<int>> _commentCountNotifiers =
      <String, ValueNotifier<int>>{};
  final Map<String, List<FeedCommentItem>> _commentsMemoryCache =
      <String, List<FeedCommentItem>>{};

  bool _cacheLoaded = false;
  bool _hasPostReactionsTable = true;
  bool _hasLikesReactionTypeColumn = true;
  Timer? _persistDebounceTimer;

  bool isUuid(String id) => _uuidRegex.hasMatch(id);

  /// Loads cached reaction summaries and comment counts from SharedPreferences
  /// so cards hydrate immediately with zero blank flicker.
  Future<void> ensureCacheLoaded() async {
    if (_cacheLoaded) return;
    _cacheLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawReactions = prefs.getString(_reactionsCacheKey);
      if (rawReactions != null && rawReactions.isNotEmpty) {
        final decoded = jsonDecode(rawReactions);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            final targetId = key.toString();
            if (value is Map) {
              final summary = FeedReactionSummary.fromJson(
                Map<String, dynamic>.from(value),
              );
              final notifier = notifierFor(targetId);
              if (notifier.value.totalCount == 0 &&
                  notifier.value.userReaction == null) {
                notifier.value = summary;
              }
            }
          });
        }
      }

      final rawComments = prefs.getString(_commentCountsCacheKey);
      if (rawComments != null && rawComments.isNotEmpty) {
        final decoded = jsonDecode(rawComments);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            final targetId = key.toString();
            final count =
                value is num ? value.toInt() : int.tryParse('$value') ?? 0;
            if (count > 0) {
              final notifier = commentCountNotifierFor(targetId);
              if (notifier.value == 0) {
                notifier.value = count;
              }
            }
          });
        }
      }
    } catch (e) {
      debugPrint('[FeedReactionService] Cache load warning: $e');
    }
  }

  /// Returns a per-item reactive notifier for reaction state.
  ValueNotifier<FeedReactionSummary> notifierFor(
    String targetId, {
    int? seedLegacyLikesCount,
    bool seedLegacyUserLiked = false,
  }) {
    final existing = _reactionNotifiers[targetId];
    if (existing != null) {
      if (existing.value.totalCount == 0 &&
          existing.value.userReaction == null &&
          ((seedLegacyLikesCount ?? 0) > 0 || seedLegacyUserLiked)) {
        existing.value = existing.value.withLegacySeed(
          legacyLikesCount: seedLegacyLikesCount ?? 0,
          legacyUserLiked: seedLegacyUserLiked,
        );
      }
      return existing;
    }

    final initial = FeedReactionSummary.empty.withLegacySeed(
      legacyLikesCount: seedLegacyLikesCount ?? 0,
      legacyUserLiked: seedLegacyUserLiked,
    );
    final created = ValueNotifier<FeedReactionSummary>(initial);
    _reactionNotifiers[targetId] = created;
    return created;
  }

  /// Returns a per-item reactive notifier for comment count.
  ValueNotifier<int> commentCountNotifierFor(
    String targetId, {
    int seedCount = 0,
  }) {
    final existing = _commentCountNotifiers[targetId];
    if (existing != null) {
      if (existing.value == 0 && seedCount > 0) {
        existing.value = seedCount;
      }
      return existing;
    }
    final created = ValueNotifier<int>(seedCount > 0 ? seedCount : 0);
    _commentCountNotifiers[targetId] = created;
    return created;
  }

  void updateCommentCount(String targetId, int count) {
    final safe = count < 0 ? 0 : count;
    final notifier = commentCountNotifierFor(targetId);
    if (notifier.value != safe) {
      notifier.value = safe;
      _scheduleCachePersist();
    }
  }

  List<FeedCommentItem> getCachedComments(String targetId) {
    return List<FeedCommentItem>.from(
      _commentsMemoryCache[targetId] ?? const <FeedCommentItem>[],
    );
  }

  void _scheduleCachePersist() {
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_persistCacheNow());
    });
  }

  Future<void> _persistCacheNow() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final Map<String, dynamic> reactionsMap = <String, dynamic>{};
      int savedReactions = 0;
      for (final entry in _reactionNotifiers.entries) {
        if (savedReactions >= 160) break;
        final summary = entry.value.value;
        if (summary.totalCount > 0 || summary.userReaction != null) {
          reactionsMap[entry.key] = summary.toJson();
          savedReactions++;
        }
      }
      await prefs.setString(_reactionsCacheKey, jsonEncode(reactionsMap));

      final Map<String, int> commentsMap = <String, int>{};
      int savedComments = 0;
      for (final entry in _commentCountNotifiers.entries) {
        if (savedComments >= 160) break;
        if (entry.value.value > 0) {
          commentsMap[entry.key] = entry.value.value;
          savedComments++;
        }
      }
      await prefs.setString(_commentCountsCacheKey, jsonEncode(commentsMap));
    } catch (e) {
      debugPrint('[FeedReactionService] Cache persist warning: $e');
    }
  }

  bool _isMissingTableError(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('42p01') ||
        s.contains('pgrst205') ||
        s.contains('could not find the table') ||
        (s.contains('relation') && s.contains('does not exist'));
  }

  bool _isMissingColumnError(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('42703') ||
        s.contains('pgrst204') ||
        (s.contains('column') && s.contains('does not exist'));
  }

  /// Batch-fetches reactions and comment counts for a list of feed items
  /// (user posts, reposts, Steam Gaming News, Free Fire, Destructoid).
  Future<void> fetchBatchEngagement(
    List<String> targetIds, {
    required String currentUserId,
  }) async {
    await ensureCacheLoaded();
    final uniqueIds = targetIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (uniqueIds.isEmpty) return;

    // Chunk to keep Supabase IN filters fast & bounded.
    const int chunkSize = 40;
    for (int i = 0; i < uniqueIds.length; i += chunkSize) {
      final chunk = uniqueIds.sublist(
        i,
        (i + chunkSize).clamp(0, uniqueIds.length),
      );
      await Future.wait([
        _fetchReactionsChunk(chunk, currentUserId: currentUserId),
        _fetchCommentCountsChunk(chunk),
      ]);
    }
    _scheduleCachePersist();
  }

  Future<void> _fetchReactionsChunk(
    List<String> chunk, {
    required String currentUserId,
  }) async {
    final Map<String, Map<FeedReactionType, int>> countsByTarget =
        <String, Map<FeedReactionType, int>>{};
    final Map<String, FeedReactionType?> userReactionByTarget =
        <String, FeedReactionType?>{};

    bool fetchedFromPrimary = false;
    if (_hasPostReactionsTable) {
      try {
        final rows = await SupabaseService.client
            .from('post_reactions')
            .select('post_id, user_id, reaction_type')
            .inFilter('post_id', chunk)
            .limit(1000);

        for (final row in (rows as List)) {
          if (row is! Map) continue;
          final pid = row['post_id']?.toString() ?? '';
          final uid = row['user_id']?.toString() ?? '';
          if (pid.isEmpty) continue;
          final type = FeedReactionType.fromKey(row['reaction_type']?.toString());
          final map = countsByTarget.putIfAbsent(pid, () => <FeedReactionType, int>{});
          map[type] = (map[type] ?? 0) + 1;
          if (currentUserId.isNotEmpty && uid == currentUserId) {
            userReactionByTarget[pid] = type;
          }
        }
        fetchedFromPrimary = true;
      } catch (e) {
        if (_isMissingTableError(e)) {
          _hasPostReactionsTable = false;
        }
        debugPrint('[FeedReactionService] post_reactions batch fetch fallback: $e');
      }
    }

    if (!fetchedFromPrimary) {
      try {
        List<dynamic> rows;
        if (_hasLikesReactionTypeColumn) {
          try {
            rows = await SupabaseService.client
                .from('likes')
                .select('post_id, user_id, reaction_type')
                .inFilter('post_id', chunk)
                .limit(1000);
          } catch (e) {
            if (_isMissingColumnError(e)) {
              _hasLikesReactionTypeColumn = false;
              rows = await SupabaseService.client
                  .from('likes')
                  .select('post_id, user_id')
                  .inFilter('post_id', chunk)
                  .limit(1000);
            } else {
              rethrow;
            }
          }
        } else {
          rows = await SupabaseService.client
              .from('likes')
              .select('post_id, user_id')
              .inFilter('post_id', chunk)
              .limit(1000);
        }

        for (final row in rows) {
          if (row is! Map) continue;
          final pid = row['post_id']?.toString() ?? '';
          final uid = row['user_id']?.toString() ?? '';
          if (pid.isEmpty) continue;

          // If `likes.reaction_type` doesn't exist yet, preserve the current
          // user's cached emoji choice if they already reacted on this device.
          FeedReactionType type;
          if (row.containsKey('reaction_type') && row['reaction_type'] != null) {
            type = FeedReactionType.fromKey(row['reaction_type']?.toString());
          } else if (currentUserId.isNotEmpty && uid == currentUserId) {
            type = _reactionNotifiers[pid]?.value.userReaction ??
                FeedReactionType.like;
          } else {
            type = FeedReactionType.like;
          }

          final map = countsByTarget.putIfAbsent(pid, () => <FeedReactionType, int>{});
          map[type] = (map[type] ?? 0) + 1;
          if (currentUserId.isNotEmpty && uid == currentUserId) {
            userReactionByTarget[pid] = type;
          }
        }
      } catch (e) {
        debugPrint('[FeedReactionService] likes batch fetch warning: $e');
        return;
      }
    }

    // Apply authoritative server counts to each item notifier.
    for (final pid in chunk) {
      final serverCounts = countsByTarget[pid] ?? <FeedReactionType, int>{};
      final serverUserReaction = userReactionByTarget[pid];
      final notifier = notifierFor(pid);

      // Keep seeded legacy likes count if the server table has zero rows yet
      // (for older posts whose likes_count column predates likes rows).
      if (serverCounts.isEmpty &&
          serverUserReaction == null &&
          notifier.value.totalCount > 0 &&
          notifier.value.userReaction == null &&
          isUuid(pid)) {
        continue;
      }

      notifier.value = FeedReactionSummary(
        counts: serverCounts,
        userReaction: serverUserReaction,
      );
    }
  }

  Future<void> _fetchCommentCountsChunk(List<String> chunk) async {
    try {
      final rows = await SupabaseService.client
          .from('comments')
          .select('post_id')
          .inFilter('post_id', chunk)
          .limit(1000);

      final Map<String, int> counts = <String, int>{};
      for (final row in (rows as List)) {
        if (row is! Map) continue;
        final pid = row['post_id']?.toString() ?? '';
        if (pid.isNotEmpty) {
          counts[pid] = (counts[pid] ?? 0) + 1;
        }
      }

      for (final pid in chunk) {
        final serverCount = counts[pid] ?? 0;
        final notifier = commentCountNotifierFor(pid);
        if (serverCount > 0 || notifier.value == 0 || !isUuid(pid)) {
          notifier.value = serverCount;
        }
      }
    } catch (e) {
      debugPrint('[FeedReactionService] comments count batch fetch warning: $e');
    }
  }

  /// Sets or clears the current user's reaction on [targetId] with instant
  /// optimistic UI updates and automatic rollback if persistence fails.
  Future<bool> setReaction({
    required String targetId,
    required FeedReactionType? reaction,
    required String userId,
    String? username,
    String? avatarUrl,
  }) async {
    if (targetId.isEmpty || userId.isEmpty) return false;
    final notifier = notifierFor(targetId);
    final previous = notifier.value;
    if (previous.userReaction == reaction) return true;

    final optimistic = previous.withReaction(reaction);
    notifier.value = optimistic;
    _scheduleCachePersist();

    final bool persisted = await _persistReactionToSupabase(
      targetId: targetId,
      userId: userId,
      username: username,
      avatarUrl: avatarUrl,
      reaction: reaction,
      updatedTotalCount: optimistic.totalCount,
    );

    if (!persisted) {
      // Roll back optimistic change if backend write failed.
      notifier.value = previous;
      _scheduleCachePersist();
    }
    return persisted;
  }

  /// Quick tap on the Like button:
  /// - If the user already reacted (with any emoji), removes the reaction.
  /// - Otherwise sets 👍 Like.
  Future<bool> toggleQuickLike({
    required String targetId,
    required String userId,
    String? username,
    String? avatarUrl,
  }) {
    final current = notifierFor(targetId).value.userReaction;
    final next = current != null ? null : FeedReactionType.like;
    return setReaction(
      targetId: targetId,
      reaction: next,
      userId: userId,
      username: username,
      avatarUrl: avatarUrl,
    );
  }

  Future<bool> _persistReactionToSupabase({
    required String targetId,
    required String userId,
    required String? username,
    required String? avatarUrl,
    required FeedReactionType? reaction,
    required int updatedTotalCount,
  }) async {
    bool wrotePrimary = false;

    // 1. Primary table: public.post_reactions
    if (_hasPostReactionsTable) {
      try {
        if (reaction == null) {
          await SupabaseService.client
              .from('post_reactions')
              .delete()
              .eq('post_id', targetId)
              .eq('user_id', userId);
        } else {
          await SupabaseService.client.from('post_reactions').upsert(
            <String, dynamic>{
              'post_id': targetId,
              'user_id': userId,
              if (username != null && username.isNotEmpty) 'username': username,
              if (avatarUrl != null && avatarUrl.isNotEmpty)
                'user_avatar': avatarUrl,
              'reaction_type': reaction.key,
              'updated_at': DateTime.now().toIso8601String(),
            },
            onConflict: 'post_id,user_id',
          );
        }
        wrotePrimary = true;
      } catch (e) {
        if (_isMissingTableError(e)) {
          _hasPostReactionsTable = false;
        }
        debugPrint('[FeedReactionService] post_reactions write fallback: $e');
      }
    }

    // 2. Keep `public.likes` synced (either as fallback or compatibility mirror)
    bool wroteLikes = false;
    try {
      if (reaction == null) {
        await SupabaseService.client
            .from('likes')
            .delete()
            .eq('post_id', targetId)
            .eq('user_id', userId);
        wroteLikes = true;
      } else if (_hasLikesReactionTypeColumn) {
        try {
          await SupabaseService.client
              .from('likes')
              .delete()
              .eq('post_id', targetId)
              .eq('user_id', userId);
          await SupabaseService.client.from('likes').insert(<String, dynamic>{
            'post_id': targetId,
            'user_id': userId,
            if (username != null && username.isNotEmpty) 'username': username,
            'reaction_type': reaction.key,
          });
          wroteLikes = true;
        } catch (e) {
          if (_isMissingColumnError(e)) {
            _hasLikesReactionTypeColumn = false;
            await SupabaseService.client.from('likes').insert(<String, dynamic>{
              'post_id': targetId,
              'user_id': userId,
              if (username != null && username.isNotEmpty) 'username': username,
            });
            wroteLikes = true;
          } else {
            rethrow;
          }
        }
      } else {
        await SupabaseService.client
            .from('likes')
            .delete()
            .eq('post_id', targetId)
            .eq('user_id', userId);
        await SupabaseService.client.from('likes').insert(<String, dynamic>{
          'post_id': targetId,
          'user_id': userId,
          if (username != null && username.isNotEmpty) 'username': username,
        });
        wroteLikes = true;
      }
    } catch (e) {
      debugPrint('[FeedReactionService] likes sync warning: $e');
    }

    // 3. Sync `posts.likes_count` for UUID community posts
    if ((wrotePrimary || wroteLikes) && isUuid(targetId)) {
      try {
        await SupabaseService.client
            .from('posts')
            .update(<String, dynamic>{'likes_count': updatedTotalCount})
            .eq('id', targetId);
      } catch (e) {
        debugPrint('[FeedReactionService] posts.likes_count sync warning: $e');
      }
    }

    return wrotePrimary || wroteLikes;
  }

  /// Fetches the list of users who reacted to [targetId] for the Reaction
  /// Breakdown modal, enriched with profile display names & avatars.
  Future<List<FeedReactionUser>> fetchReactionUsers(
    String targetId, {
    String? currentUserId,
    String? currentUsername,
    String? currentAvatarUrl,
  }) async {
    final List<FeedReactionUser> users = <FeedReactionUser>[];
    bool loadedPrimary = false;

    if (_hasPostReactionsTable) {
      try {
        final rows = await SupabaseService.client
            .from('post_reactions')
            .select('user_id, username, user_avatar, reaction_type, created_at')
            .eq('post_id', targetId)
            .order('created_at', ascending: false)
            .limit(200);

        for (final row in (rows as List)) {
          if (row is! Map) continue;
          final uid = row['user_id']?.toString() ?? '';
          if (uid.isEmpty) continue;
          users.add(
            FeedReactionUser(
              userId: uid,
              username: (row['username'] ?? '').toString().trim(),
              avatarUrl: (row['user_avatar'] ?? '').toString().trim(),
              reaction:
                  FeedReactionType.fromKey(row['reaction_type']?.toString()),
              createdAt: DateTime.tryParse(row['created_at']?.toString() ?? ''),
            ),
          );
        }
        loadedPrimary = true;
      } catch (e) {
        if (_isMissingTableError(e)) {
          _hasPostReactionsTable = false;
        }
        debugPrint('[FeedReactionService] reaction users fallback: $e');
      }
    }

    if (!loadedPrimary) {
      try {
        List<dynamic> rows;
        if (_hasLikesReactionTypeColumn) {
          try {
            rows = await SupabaseService.client
                .from('likes')
                .select('user_id, username, reaction_type, created_at')
                .eq('post_id', targetId)
                .order('created_at', ascending: false)
                .limit(200);
          } catch (e) {
            if (_isMissingColumnError(e)) {
              _hasLikesReactionTypeColumn = false;
              rows = await SupabaseService.client
                  .from('likes')
                  .select('user_id, username, created_at')
                  .eq('post_id', targetId)
                  .order('created_at', ascending: false)
                  .limit(200);
            } else {
              rethrow;
            }
          }
        } else {
          rows = await SupabaseService.client
              .from('likes')
              .select('user_id, username, created_at')
              .eq('post_id', targetId)
              .order('created_at', ascending: false)
              .limit(200);
        }

        final cachedUserReaction = _reactionNotifiers[targetId]?.value.userReaction;
        for (final row in rows) {
          if (row is! Map) continue;
          final uid = row['user_id']?.toString() ?? '';
          if (uid.isEmpty) continue;
          FeedReactionType type;
          if (row.containsKey('reaction_type') && row['reaction_type'] != null) {
            type = FeedReactionType.fromKey(row['reaction_type']?.toString());
          } else if (currentUserId != null &&
              uid == currentUserId &&
              cachedUserReaction != null) {
            type = cachedUserReaction;
          } else {
            type = FeedReactionType.like;
          }
          users.add(
            FeedReactionUser(
              userId: uid,
              username: (row['username'] ?? '').toString().trim(),
              avatarUrl: '',
              reaction: type,
              createdAt: DateTime.tryParse(row['created_at']?.toString() ?? ''),
            ),
          );
        }
      } catch (e) {
        debugPrint('[FeedReactionService] likes users fetch warning: $e');
      }
    }

    // Ensure current user's optimistic reaction is reflected immediately.
    final localReaction = _reactionNotifiers[targetId]?.value.userReaction;
    if (currentUserId != null &&
        currentUserId.isNotEmpty &&
        localReaction != null) {
      final idx = users.indexWhere((u) => u.userId == currentUserId);
      if (idx == -1) {
        users.insert(
          0,
          FeedReactionUser(
            userId: currentUserId,
            username: (currentUsername ?? 'You').trim(),
            avatarUrl: (currentAvatarUrl ?? '').trim(),
            reaction: localReaction,
            createdAt: DateTime.now(),
          ),
        );
      } else if (users[idx].reaction != localReaction) {
        users[idx] = users[idx].copyWith(reaction: localReaction);
      }
    }

    // Enrich missing usernames & avatars from public.users.
    final lookupIds = users
        .where((u) => (u.username.isEmpty || u.avatarUrl.isEmpty) && isUuid(u.userId))
        .map((u) => u.userId)
        .toSet()
        .toList();

    if (lookupIds.isNotEmpty) {
      try {
        final profileRows = await SupabaseService.client
            .from('users')
            .select('id, username, display_name, avatar_url')
            .inFilter('id', lookupIds);

        final Map<String, Map<String, dynamic>> profileMap =
            <String, Map<String, dynamic>>{};
        for (final row in (profileRows as List)) {
          if (row is Map && row['id'] != null) {
            profileMap[row['id'].toString()] = Map<String, dynamic>.from(row);
          }
        }

        for (int i = 0; i < users.length; i++) {
          final p = profileMap[users[i].userId];
          if (p == null) continue;
          final resolvedName = (p['display_name']?.toString().trim().isNotEmpty == true)
              ? p['display_name'].toString().trim()
              : (p['username']?.toString().trim().isNotEmpty == true
                  ? p['username'].toString().trim()
                  : users[i].username);
          final resolvedAvatar = (p['avatar_url']?.toString().trim().isNotEmpty == true)
              ? p['avatar_url'].toString().trim()
              : users[i].avatarUrl;
          users[i] = users[i].copyWith(
            username: resolvedName.isNotEmpty ? resolvedName : 'Gamer',
            avatarUrl: resolvedAvatar,
          );
        }
      } catch (e) {
        debugPrint('[FeedReactionService] profile enrich warning: $e');
      }
    }

    return users
        .map((u) => u.username.isEmpty ? u.copyWith(username: 'Gamer') : u)
        .toList();
  }

  /// Fetches comments for ANY feed item (UUID user post, repost, Steam Gaming
  /// News, Free Fire, or Destructoid card) and enriches avatars/usernames.
  Future<List<FeedCommentItem>> fetchComments(
    String targetId, {
    int page = 0,
    int pageSize = 20,
  }) async {
    final int start = page * pageSize;
    final int end = start + pageSize - 1;

    List<dynamic> rows;
    try {
      rows = await SupabaseService.client
          .from('comments')
          .select('id, post_id, user_id, username, user_avatar, content, created_at')
          .eq('post_id', targetId)
          .order('created_at', ascending: true)
          .range(start, end);
    } catch (_) {
      rows = await SupabaseService.client
          .from('comments')
          .select('id, post_id, user_id, username, content, created_at')
          .eq('post_id', targetId)
          .order('created_at', ascending: true)
          .range(start, end);
    }

    final list = rows
        .whereType<Map>()
        .map((r) => Map<String, dynamic>.from(r))
        .toList();

    final userIds = list
        .map((c) => c['user_id']?.toString() ?? '')
        .where((id) => id.isNotEmpty && isUuid(id))
        .toSet()
        .toList();

    if (userIds.isNotEmpty) {
      try {
        final profileRows = await SupabaseService.client
            .from('users')
            .select('id, username, display_name, avatar_url')
            .inFilter('id', userIds);

        final Map<String, Map<String, dynamic>> profileMap =
            <String, Map<String, dynamic>>{};
        for (final row in (profileRows as List)) {
          if (row is Map && row['id'] != null) {
            profileMap[row['id'].toString()] = Map<String, dynamic>.from(row);
          }
        }

        for (final c in list) {
          final uid = c['user_id']?.toString() ?? '';
          final p = profileMap[uid];
          if (p == null) continue;
          if ((c['username'] ?? '').toString().trim().isEmpty) {
            c['username'] = (p['display_name']?.toString().trim().isNotEmpty == true)
                ? p['display_name']
                : (p['username'] ?? 'Gamer');
          }
          if ((c['user_avatar'] ?? '').toString().trim().isEmpty &&
              (p['avatar_url'] ?? '').toString().trim().isNotEmpty) {
            c['user_avatar'] = p['avatar_url'];
          }
        }
      } catch (e) {
        debugPrint('[FeedReactionService] comment user lookup warning: $e');
      }
    }

    final parsed = list.map(FeedCommentItem.fromMap).toList();
    if (page == 0) {
      _commentsMemoryCache[targetId] = parsed;
      // Sync count if all comments fit in page 0 or count grew
      if (parsed.length < pageSize ||
          parsed.length > commentCountNotifierFor(targetId).value) {
        updateCommentCount(targetId, parsed.length);
      }
    }
    return parsed;
  }

  /// Inserts a new comment into Supabase `comments` (for user posts, reposts,
  /// and gaming news cards alike) and syncs comment count immediately.
  Future<FeedCommentItem?> addComment({
    required String targetId,
    required String userId,
    required String username,
    String? userAvatar,
    required String content,
  }) async {
    final trimmed = content.trim();
    if (targetId.isEmpty || userId.isEmpty || trimmed.isEmpty) return null;

    Map<String, dynamic>? insertedRow;
    try {
      final res = await SupabaseService.client
          .from('comments')
          .insert(<String, dynamic>{
            'post_id': targetId,
            'user_id': userId,
            'username': username.isNotEmpty ? username : 'Gamer',
            if (userAvatar != null && userAvatar.isNotEmpty)
              'user_avatar': userAvatar,
            'content': trimmed,
          })
          .select()
          .maybeSingle();
      if (res != null) {
        insertedRow = Map<String, dynamic>.from(res);
      }
    } catch (_) {
      try {
        final res = await SupabaseService.client
            .from('comments')
            .insert(<String, dynamic>{
              'post_id': targetId,
              'user_id': userId,
              'username': username.isNotEmpty ? username : 'Gamer',
              'content': trimmed,
            })
            .select()
            .maybeSingle();
        if (res != null) {
          insertedRow = Map<String, dynamic>.from(res);
        }
      } catch (_) {
        final res = await SupabaseService.client
            .from('comments')
            .insert(<String, dynamic>{
              'post_id': targetId,
              'user_id': userId,
              'content': trimmed,
            })
            .select()
            .maybeSingle();
        if (res != null) {
          insertedRow = Map<String, dynamic>.from(res);
        }
      }
    }

    final item = insertedRow != null
        ? FeedCommentItem.fromMap(<String, dynamic>{
            ...insertedRow,
            if ((insertedRow['username'] ?? '').toString().trim().isEmpty)
              'username': username.isNotEmpty ? username : 'Gamer',
            if ((insertedRow['user_avatar'] ?? '').toString().trim().isEmpty &&
                userAvatar != null &&
                userAvatar.isNotEmpty)
              'user_avatar': userAvatar,
          })
        : FeedCommentItem(
            id: 'local_${DateTime.now().millisecondsSinceEpoch}',
            postId: targetId,
            userId: userId,
            username: username.isNotEmpty ? username : 'Gamer',
            avatarUrl: userAvatar ?? '',
            content: trimmed,
            createdAt: DateTime.now(),
          );

    final cached = List<FeedCommentItem>.from(
      _commentsMemoryCache[targetId] ?? const <FeedCommentItem>[],
    );
    cached.add(item);
    _commentsMemoryCache[targetId] = cached;

    final nextCount = commentCountNotifierFor(targetId).value + 1;
    final resolvedCount =
        cached.length > nextCount ? cached.length : nextCount;
    updateCommentCount(targetId, resolvedCount);

    if (isUuid(targetId)) {
      try {
        await SupabaseService.client
            .from('posts')
            .update(<String, dynamic>{'comments_count': resolvedCount})
            .eq('id', targetId);
      } catch (e) {
        debugPrint('[FeedReactionService] posts.comments_count sync warning: $e');
      }
    }

    return item;
  }

  /// Deletes a comment authored by the current user and updates counts.
  Future<bool> deleteComment({
    required String targetId,
    required String commentId,
  }) async {
    if (commentId.isEmpty) return false;
    try {
      await SupabaseService.client
          .from('comments')
          .delete()
          .eq('id', commentId);

      final cached = List<FeedCommentItem>.from(
        _commentsMemoryCache[targetId] ?? const <FeedCommentItem>[],
      )..removeWhere((c) => c.id == commentId);
      _commentsMemoryCache[targetId] = cached;

      final nextCount = (commentCountNotifierFor(targetId).value - 1).clamp(0, 999999);
      updateCommentCount(targetId, nextCount);

      if (isUuid(targetId)) {
        try {
          await SupabaseService.client
              .from('posts')
              .update(<String, dynamic>{'comments_count': nextCount})
              .eq('id', targetId);
        } catch (_) {}
      }
      return true;
    } catch (e) {
      debugPrint('[FeedReactionService] deleteComment error: $e');
      return false;
    }
  }
}
