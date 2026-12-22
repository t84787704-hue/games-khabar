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
/// 1. Primary reactions table: `public.post_reactions` (supports all 6 reaction
///    types plus TEXT `post_id` for both UUID posts and news items), with
///    graceful fallback to `public.likes`.
/// 2. Comments: `public.comments` (TEXT `post_id` for both UUID posts and news
///    cards) with automatic fallback to `public.feed_comments` (for legacy
///    UUID-typed `public.comments.post_id` schemas) plus persistent local
///    SharedPreferences cache so newly posted comments immediately appear and
///    never vanish across refresh.
class FeedReactionService {
  FeedReactionService._();
  static final FeedReactionService instance = FeedReactionService._();

  static const String _reactionsCacheKey = 'feed_reactions_cache_v1';
  static const String _commentCountsCacheKey = 'feed_comment_counts_cache_v1';
  static const String _commentsListCacheKey = 'feed_comments_list_cache_v1';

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
  Future<void>? _cacheLoadFuture;
  bool _hasPostReactionsTable = true;
  bool _hasLikesReactionTypeColumn = true;
  bool _hasFeedCommentsTable = true;
  bool _commentsTableRequiresUuid = false;
  Timer? _persistDebounceTimer;

  bool isUuid(String id) => _uuidRegex.hasMatch(id.trim());

  /// Normalizes any feed target ID (UUID posts, reposts, Steam/Free Fire/
  /// Destructoid news IDs) into a canonical TEXT key.
  String normalizeTargetId(String rawId) {
    String id = rawId.trim();
    while (id.startsWith('steam_steam_')) {
      id = id.substring('steam_'.length);
    }
    return id;
  }

  /// Returns all plausible stored `post_id` keys for [rawId] so legacy rows
  /// (e.g. unprefixed vs `steam_`-prefixed news IDs) are still found on read.
  List<String> _candidateTargetIds(String rawId) {
    final normalized = normalizeTargetId(rawId);
    if (normalized.isEmpty) return const <String>[];
    final candidates = <String>{normalized};
    final trimmed = rawId.trim();
    if (trimmed.isNotEmpty) {
      candidates.add(trimmed);
    }
    if (normalized.startsWith('steam_') && normalized.length > 6) {
      candidates.add(normalized.substring(6));
    }
    return candidates.toList(growable: false);
  }

  /// Loads cached reaction summaries, comment counts, and recent comment lists
  /// from SharedPreferences so cards and comment modals hydrate immediately.
  Future<void> ensureCacheLoaded() async {
    if (_cacheLoaded) return;
    if (_cacheLoadFuture != null) {
      await _cacheLoadFuture;
      return;
    }
    _cacheLoadFuture = _loadCacheInternal();
    await _cacheLoadFuture;
  }

  Future<void> _loadCacheInternal() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawReactions = prefs.getString(_reactionsCacheKey);
      if (rawReactions != null && rawReactions.isNotEmpty) {
        final decoded = jsonDecode(rawReactions);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            final targetId = normalizeTargetId(key.toString());
            if (targetId.isEmpty) return;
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
            final targetId = normalizeTargetId(key.toString());
            if (targetId.isEmpty) return;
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

      final rawCommentsList = prefs.getString(_commentsListCacheKey);
      if (rawCommentsList != null && rawCommentsList.isNotEmpty) {
        final decoded = jsonDecode(rawCommentsList);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            final targetId = normalizeTargetId(key.toString());
            if (targetId.isEmpty || value is! List) return;
            final items = <FeedCommentItem>[];
            for (final entry in value) {
              if (entry is Map) {
                final item = FeedCommentItem.fromJson(
                  Map<String, dynamic>.from(entry),
                );
                if (item.content.trim().isNotEmpty) {
                  items.add(item);
                }
              }
            }
            if (items.isNotEmpty) {
              final existing =
                  _commentsMemoryCache[targetId] ?? const <FeedCommentItem>[];
              final merged = _mergeAndSortComments(existing, items);
              _commentsMemoryCache[targetId] = merged;
              final countNotifier = commentCountNotifierFor(targetId);
              if (merged.length > countNotifier.value) {
                countNotifier.value = merged.length;
              }
            }
          });
        }
      }
    } catch (e) {
      debugPrint('[FeedReactionService] Cache load warning: $e');
    } finally {
      _cacheLoaded = true;
    }
  }

  /// Returns a per-item reactive notifier for reaction state.
  ValueNotifier<FeedReactionSummary> notifierFor(
    String targetId, {
    int? seedLegacyLikesCount,
    bool seedLegacyUserLiked = false,
  }) {
    final key = normalizeTargetId(targetId);
    final existing = _reactionNotifiers[key];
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
    _reactionNotifiers[key] = created;
    return created;
  }

  /// Returns a per-item reactive notifier for comment count.
  ValueNotifier<int> commentCountNotifierFor(
    String targetId, {
    int seedCount = 0,
  }) {
    final key = normalizeTargetId(targetId);
    final existing = _commentCountNotifiers[key];
    if (existing != null) {
      if (existing.value == 0 && seedCount > 0) {
        existing.value = seedCount;
      }
      return existing;
    }
    final cachedLen = _commentsMemoryCache[key]?.length ?? 0;
    final initial = seedCount > cachedLen ? seedCount : cachedLen;
    final created = ValueNotifier<int>(initial > 0 ? initial : 0);
    _commentCountNotifiers[key] = created;
    return created;
  }

  void updateCommentCount(String targetId, int count) {
    final key = normalizeTargetId(targetId);
    final safe = count < 0 ? 0 : count;
    final notifier = commentCountNotifierFor(key);
    if (notifier.value != safe) {
      notifier.value = safe;
      _scheduleCachePersist();
    }
  }

  List<FeedCommentItem> getCachedComments(String targetId) {
    final key = normalizeTargetId(targetId);
    return List<FeedCommentItem>.from(
      _commentsMemoryCache[key] ?? const <FeedCommentItem>[],
    );
  }

  void _scheduleCachePersist() {
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = Timer(const Duration(milliseconds: 450), () {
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

      final Map<String, dynamic> commentsListMap = <String, dynamic>{};
      int savedThreads = 0;
      for (final entry in _commentsMemoryCache.entries) {
        if (savedThreads >= 40) break;
        if (entry.value.isEmpty) continue;
        final trimmedList = entry.value.length > 30
            ? entry.value.sublist(entry.value.length - 30)
            : entry.value;
        commentsListMap[entry.key] =
            trimmedList.map((c) => c.toJson()).toList(growable: false);
        savedThreads++;
      }
      await prefs.setString(
        _commentsListCacheKey,
        jsonEncode(commentsListMap),
      );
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

  bool _isUuidTypeOrFkError(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('22p02') ||
        s.contains('invalid input syntax for type uuid') ||
        s.contains('23503') ||
        s.contains('foreign key constraint');
  }

  bool _isRlsOrPermissionError(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('42501') ||
        s.contains('row-level security') ||
        s.contains('permission denied') ||
        s.contains('pgrst116');
  }

  List<FeedCommentItem> _mergeAndSortComments(
    List<FeedCommentItem> primary,
    List<FeedCommentItem> secondary,
  ) {
    final List<FeedCommentItem> result = <FeedCommentItem>[];
    final Set<String> seenIds = <String>{};

    bool isDuplicate(FeedCommentItem candidate) {
      if (candidate.id.isNotEmpty &&
          !candidate.id.startsWith('local_') &&
          !candidate.id.startsWith('optimistic_') &&
          seenIds.contains(candidate.id)) {
        return true;
      }
      final normContent = candidate.content.trim();
      for (final existing in result) {
        if (existing.id.isNotEmpty &&
            candidate.id.isNotEmpty &&
            existing.id == candidate.id) {
          return true;
        }
        if (existing.userId == candidate.userId &&
            existing.content.trim() == normContent &&
            existing.createdAt.difference(candidate.createdAt).abs().inMinutes <=
                10) {
          return true;
        }
      }
      return false;
    }

    for (final item in primary) {
      if (item.content.trim().isEmpty) continue;
      if (!isDuplicate(item)) {
        result.add(item);
        if (item.id.isNotEmpty) seenIds.add(item.id);
      }
    }

    for (final item in secondary) {
      if (item.content.trim().isEmpty) continue;
      if (!isDuplicate(item)) {
        result.add(item);
        if (item.id.isNotEmpty) seenIds.add(item.id);
      }
    }

    result.sort((a, b) {
      final cmp = a.createdAt.compareTo(b.createdAt);
      if (cmp != 0) return cmp;
      return a.id.compareTo(b.id);
    });
    return result;
  }

  /// Batch-fetches reactions and comment counts for a list of feed items
  /// (user posts, reposts, Steam Gaming News, Free Fire, Destructoid).
  Future<void> fetchBatchEngagement(
    List<String> targetIds, {
    required String currentUserId,
  }) async {
    await ensureCacheLoaded();
    final uniqueIds = targetIds
        .map(normalizeTargetId)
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
          final pid = normalizeTargetId(row['post_id']?.toString() ?? '');
          final uid = row['user_id']?.toString() ?? '';
          if (pid.isEmpty) continue;
          final type = FeedReactionType.fromKey(row['reaction_type']?.toString());
          final map =
              countsByTarget.putIfAbsent(pid, () => <FeedReactionType, int>{});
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
          final pid = normalizeTargetId(row['post_id']?.toString() ?? '');
          final uid = row['user_id']?.toString() ?? '';
          if (pid.isEmpty) continue;

          FeedReactionType type;
          if (row.containsKey('reaction_type') && row['reaction_type'] != null) {
            type = FeedReactionType.fromKey(row['reaction_type']?.toString());
          } else if (currentUserId.isNotEmpty && uid == currentUserId) {
            type = _reactionNotifiers[pid]?.value.userReaction ??
                FeedReactionType.like;
          } else {
            type = FeedReactionType.like;
          }

          final map =
              countsByTarget.putIfAbsent(pid, () => <FeedReactionType, int>{});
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

    for (final pid in chunk) {
      final serverCounts = countsByTarget[pid] ?? <FeedReactionType, int>{};
      final serverUserReaction = userReactionByTarget[pid];
      final notifier = notifierFor(pid);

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
    final Map<String, int> counts = <String, int>{};
    bool anySourceSucceeded = false;

    // 1. Primary table: public.comments
    final commentsFilter = _commentsTableRequiresUuid
        ? chunk.where(isUuid).toList()
        : chunk;
    if (commentsFilter.isNotEmpty) {
      try {
        final rows = await SupabaseService.client
            .from('comments')
            .select('post_id')
            .inFilter('post_id', commentsFilter)
            .limit(1000);

        for (final row in (rows as List)) {
          if (row is! Map) continue;
          final pid = normalizeTargetId(row['post_id']?.toString() ?? '');
          if (pid.isNotEmpty) {
            counts[pid] = (counts[pid] ?? 0) + 1;
          }
        }
        anySourceSucceeded = true;
      } catch (e) {
        if (_isUuidTypeOrFkError(e)) {
          _commentsTableRequiresUuid = true;
          final uuidOnly = chunk.where(isUuid).toList();
          if (uuidOnly.isNotEmpty) {
            try {
              final rows = await SupabaseService.client
                  .from('comments')
                  .select('post_id')
                  .inFilter('post_id', uuidOnly)
                  .limit(1000);
              for (final row in (rows as List)) {
                if (row is! Map) continue;
                final pid = normalizeTargetId(row['post_id']?.toString() ?? '');
                if (pid.isNotEmpty) {
                  counts[pid] = (counts[pid] ?? 0) + 1;
                }
              }
              anySourceSucceeded = true;
            } catch (e2) {
              debugPrint(
                '[FeedReactionService] comments UUID count fallback warning: $e2',
              );
            }
          }
        } else {
          debugPrint('[FeedReactionService] comments count batch fetch warning: $e');
        }
      }
    }

    // 2. Fallback table: public.feed_comments (for TEXT news/Steam IDs or mirror)
    if (_hasFeedCommentsTable) {
      try {
        final rows = await SupabaseService.client
            .from('feed_comments')
            .select('post_id')
            .inFilter('post_id', chunk)
            .limit(1000);

        for (final row in (rows as List)) {
          if (row is! Map) continue;
          final pid = normalizeTargetId(row['post_id']?.toString() ?? '');
          if (pid.isNotEmpty) {
            counts[pid] = (counts[pid] ?? 0) + 1;
          }
        }
        anySourceSucceeded = true;
      } catch (e) {
        if (_isMissingTableError(e)) {
          _hasFeedCommentsTable = false;
        } else {
          debugPrint('[FeedReactionService] feed_comments count warning: $e');
        }
      }
    }

    if (!anySourceSucceeded) return;

    for (final pid in chunk) {
      final serverCount = counts[pid] ?? 0;
      final cachedLen = _commentsMemoryCache[pid]?.length ?? 0;
      final effectiveCount = serverCount > cachedLen ? serverCount : cachedLen;
      final notifier = commentCountNotifierFor(pid);
      if (effectiveCount > 0 || notifier.value == 0) {
        notifier.value = effectiveCount;
      }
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
    final normalizedId = normalizeTargetId(targetId);
    if (normalizedId.isEmpty || userId.isEmpty) return false;
    final notifier = notifierFor(normalizedId);
    final previous = notifier.value;
    if (previous.userReaction == reaction) return true;

    final optimistic = previous.withReaction(reaction);
    notifier.value = optimistic;
    _scheduleCachePersist();

    final bool persisted = await _persistReactionToSupabase(
      targetId: normalizedId,
      userId: userId,
      username: username,
      avatarUrl: avatarUrl,
      reaction: reaction,
      updatedTotalCount: optimistic.totalCount,
    );

    if (!persisted) {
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
    final normalizedId = normalizeTargetId(targetId);
    final current = notifierFor(normalizedId).value.userReaction;
    final next = current != null ? null : FeedReactionType.like;
    return setReaction(
      targetId: normalizedId,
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
    final normalizedId = normalizeTargetId(targetId);
    final List<FeedReactionUser> users = <FeedReactionUser>[];
    bool loadedPrimary = false;

    if (_hasPostReactionsTable) {
      try {
        final rows = await SupabaseService.client
            .from('post_reactions')
            .select('user_id, username, user_avatar, reaction_type, created_at')
            .eq('post_id', normalizedId)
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
                .eq('post_id', normalizedId)
                .order('created_at', ascending: false)
                .limit(200);
          } catch (e) {
            if (_isMissingColumnError(e)) {
              _hasLikesReactionTypeColumn = false;
              rows = await SupabaseService.client
                  .from('likes')
                  .select('user_id, username, created_at')
                  .eq('post_id', normalizedId)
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
              .eq('post_id', normalizedId)
              .order('created_at', ascending: false)
              .limit(200);
        }

        final cachedUserReaction =
            _reactionNotifiers[normalizedId]?.value.userReaction;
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

    final localReaction = _reactionNotifiers[normalizedId]?.value.userReaction;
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
          final resolvedName =
              (p['display_name']?.toString().trim().isNotEmpty == true)
                  ? p['display_name'].toString().trim()
                  : (p['username']?.toString().trim().isNotEmpty == true
                      ? p['username'].toString().trim()
                      : users[i].username);
          final resolvedAvatar =
              (p['avatar_url']?.toString().trim().isNotEmpty == true)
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

  /// Queries rows from [table] matching any candidate [postIds], with automatic
  /// fallback when `created_at` ordering is unavailable.
  Future<List<Map<String, dynamic>>> _queryCommentsTable(
    String table,
    List<String> postIds, {
    required int start,
    required int end,
  }) async {
    List<dynamic> rows;
    try {
      final query = SupabaseService.client.from(table).select();
      final filtered = postIds.length == 1
          ? query.eq('post_id', postIds.first)
          : query.inFilter('post_id', postIds);
      rows = await filtered
          .order('created_at', ascending: true)
          .range(start, end);
    } catch (e) {
      if (_isMissingTableError(e) || _isUuidTypeOrFkError(e)) {
        rethrow;
      }
      // Fallback without explicit order/range if column name differs
      final query = SupabaseService.client.from(table).select();
      final filtered = postIds.length == 1
          ? query.eq('post_id', postIds.first)
          : query.inFilter('post_id', postIds);
      rows = await filtered.limit(end + 1);
    }

    return rows
        .whereType<Map>()
        .map((r) => Map<String, dynamic>.from(r))
        .toList();
  }

  /// Fetches comments for ANY feed item (UUID user post, repost, Steam Gaming
  /// News, Free Fire, or Destructoid card) from `public.comments` + fallback
  /// `public.feed_comments`, enriches profiles, merges with local cache, and
  /// returns deterministically ordered results.
  Future<List<FeedCommentItem>> fetchComments(
    String targetId, {
    int page = 0,
    int pageSize = 20,
  }) async {
    await ensureCacheLoaded();
    final normalizedId = normalizeTargetId(targetId);
    if (normalizedId.isEmpty) return const <FeedCommentItem>[];

    final candidates = _candidateTargetIds(targetId);
    final int start = page * pageSize;
    final int end = start + pageSize - 1;

    final List<Map<String, dynamic>> combinedRows = <Map<String, dynamic>>[];
    bool primaryOk = false;
    bool fallbackOk = false;
    Object? lastError;

    // 1. Primary table: public.comments
    final commentsCandidates = _commentsTableRequiresUuid
        ? candidates.where(isUuid).toList()
        : candidates;
    if (commentsCandidates.isNotEmpty) {
      try {
        final rows = await _queryCommentsTable(
          'comments',
          commentsCandidates,
          start: start,
          end: end,
        );
        combinedRows.addAll(rows);
        primaryOk = true;
      } catch (e) {
        lastError = e;
        if (_isUuidTypeOrFkError(e)) {
          _commentsTableRequiresUuid = true;
          debugPrint(
            '[FeedReactionService] public.comments requires UUID post_id; using feed_comments fallback for $normalizedId',
          );
        } else {
          debugPrint(
            '[FeedReactionService] public.comments fetch error ($normalizedId): $e',
          );
        }
      }
    }

    // 2. Fallback table: public.feed_comments
    if (_hasFeedCommentsTable) {
      try {
        final rows = await _queryCommentsTable(
          'feed_comments',
          candidates,
          start: start,
          end: end,
        );
        combinedRows.addAll(rows);
        fallbackOk = true;
      } catch (e) {
        if (_isMissingTableError(e)) {
          _hasFeedCommentsTable = false;
        } else {
          lastError = e;
          debugPrint(
            '[FeedReactionService] public.feed_comments fetch error ($normalizedId): $e',
          );
        }
      }
    }

    // If BOTH remote sources errored out and we have no local cache, surface
    // the error so the Comments sheet shows a clear Retry banner.
    final cachedLocal = _commentsMemoryCache[normalizedId] ?? const <FeedCommentItem>[];
    if (!primaryOk && !fallbackOk && lastError != null) {
      if (page == 0 && cachedLocal.isNotEmpty) {
        return List<FeedCommentItem>.from(cachedLocal);
      }
      throw lastError;
    }

    // Enrich missing usernames & avatars from public.users.
    final userIds = combinedRows
        .map((c) => c['user_id']?.toString().trim() ?? '')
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

        for (final c in combinedRows) {
          final uid = c['user_id']?.toString().trim() ?? '';
          final p = profileMap[uid];
          if (p == null) continue;
          if ((c['username'] ?? '').toString().trim().isEmpty) {
            c['username'] =
                (p['display_name']?.toString().trim().isNotEmpty == true)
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

    final parsedServer = combinedRows
        .map(FeedCommentItem.fromMap)
        .where((c) => c.content.trim().isNotEmpty)
        .toList();

    if (page == 0) {
      // Merge server rows with any locally saved comments so freshly posted
      // comments never disappear if RLS SELECT hasn't been refreshed yet.
      final merged = _mergeAndSortComments(parsedServer, cachedLocal);
      _commentsMemoryCache[normalizedId] = merged;
      if (merged.length < pageSize ||
          merged.length > commentCountNotifierFor(normalizedId).value) {
        updateCommentCount(normalizedId, merged.length);
      }
      _scheduleCachePersist();
      return merged;
    }

    return _mergeAndSortComments(parsedServer, const <FeedCommentItem>[]);
  }

  Future<Map<String, dynamic>?> _insertIntoTable({
    required String table,
    required String targetId,
    required String userId,
    required String username,
    required String? userAvatar,
    required String content,
  }) async {
    final safeUsername = username.trim().isNotEmpty ? username.trim() : 'Gamer';
    final payloads = <Map<String, dynamic>>[
      <String, dynamic>{
        'post_id': targetId,
        'user_id': userId,
        'username': safeUsername,
        if (userAvatar != null && userAvatar.trim().isNotEmpty)
          'user_avatar': userAvatar.trim(),
        'content': content,
      },
      <String, dynamic>{
        'post_id': targetId,
        'user_id': userId,
        'username': safeUsername,
        'content': content,
      },
      <String, dynamic>{
        'post_id': targetId,
        'user_id': userId,
        'content': content,
      },
    ];

    Object? lastErr;
    for (final payload in payloads) {
      try {
        final res = await SupabaseService.client
            .from(table)
            .insert(payload)
            .select()
            .maybeSingle();
        if (res != null) {
          return Map<String, dynamic>.from(res);
        }
        return <String, dynamic>{
          ...payload,
          'created_at': DateTime.now().toIso8601String(),
        };
      } catch (e) {
        lastErr = e;
        if (_isMissingTableError(e) || _isUuidTypeOrFkError(e)) {
          rethrow;
        }
        // If INSERT succeeded or only RETURNING/SELECT was blocked by RLS,
        // retry plain insert without `.select()`.
        if (_isRlsOrPermissionError(e)) {
          try {
            await SupabaseService.client.from(table).insert(payload);
            return <String, dynamic>{
              ...payload,
              'created_at': DateTime.now().toIso8601String(),
            };
          } catch (plainErr) {
            lastErr = plainErr;
            if (_isMissingTableError(plainErr) ||
                _isUuidTypeOrFkError(plainErr)) {
              rethrow;
            }
          }
        }
        if (!_isMissingColumnError(e)) {
          // Try next slimmer payload if schema differs
          continue;
        }
      }
    }
    if (lastErr != null) throw lastErr;
    return null;
  }

  /// Inserts a new comment into Supabase `public.comments` (with automatic
  /// `public.feed_comments` fallback for TEXT news IDs / legacy UUID schemas),
  /// persists immediately in local cache, and updates counts right away.
  Future<FeedCommentItem?> addComment({
    required String targetId,
    required String userId,
    required String username,
    String? userAvatar,
    required String content,
  }) async {
    await ensureCacheLoaded();
    final normalizedId = normalizeTargetId(targetId);
    final trimmed = content.trim();
    if (normalizedId.isEmpty || userId.isEmpty || trimmed.isEmpty) return null;

    Map<String, dynamic>? insertedRow;
    bool wroteToServer = false;
    Object? primaryError;

    // 1. Primary table: public.comments
    final bool skipCommentsForNonUuid =
        _commentsTableRequiresUuid && !isUuid(normalizedId);
    if (!skipCommentsForNonUuid) {
      try {
        insertedRow = await _insertIntoTable(
          table: 'comments',
          targetId: normalizedId,
          userId: userId,
          username: username,
          userAvatar: userAvatar,
          content: trimmed,
        );
        wroteToServer = insertedRow != null;
      } catch (e) {
        primaryError = e;
        if (_isUuidTypeOrFkError(e)) {
          _commentsTableRequiresUuid = true;
        }
        debugPrint(
          '[FeedReactionService] public.comments insert failed ($normalizedId): $e',
        );
      }
    }

    // 2. Fallback table: public.feed_comments
    if (!wroteToServer && _hasFeedCommentsTable) {
      try {
        insertedRow = await _insertIntoTable(
          table: 'feed_comments',
          targetId: normalizedId,
          userId: userId,
          username: username,
          userAvatar: userAvatar,
          content: trimmed,
        );
        wroteToServer = insertedRow != null;
      } catch (e) {
        if (_isMissingTableError(e)) {
          _hasFeedCommentsTable = false;
        }
        debugPrint(
          '[FeedReactionService] public.feed_comments insert failed ($normalizedId): $e',
        );
        if (primaryError == null) primaryError = e;
      }
    }

    if (!wroteToServer && primaryError != null) {
      throw primaryError;
    }

    final safeUsername = username.trim().isNotEmpty ? username.trim() : 'Gamer';
    final safeAvatar = (userAvatar ?? '').trim();
    final item = insertedRow != null
        ? FeedCommentItem.fromMap(<String, dynamic>{
            ...insertedRow,
            if ((insertedRow['id'] ?? '').toString().trim().isEmpty)
              'id': 'local_${DateTime.now().microsecondsSinceEpoch}',
            'post_id': normalizedId,
            if ((insertedRow['username'] ?? '').toString().trim().isEmpty)
              'username': safeUsername,
            if ((insertedRow['user_avatar'] ?? '').toString().trim().isEmpty &&
                safeAvatar.isNotEmpty)
              'user_avatar': safeAvatar,
          })
        : FeedCommentItem(
            id: 'local_${DateTime.now().microsecondsSinceEpoch}',
            postId: normalizedId,
            userId: userId,
            username: safeUsername,
            avatarUrl: safeAvatar,
            content: trimmed,
            createdAt: DateTime.now(),
          );

    final existing = _commentsMemoryCache[normalizedId] ?? const <FeedCommentItem>[];
    final updatedList = _mergeAndSortComments(existing, <FeedCommentItem>[item]);
    _commentsMemoryCache[normalizedId] = updatedList;

    final nextCount = commentCountNotifierFor(normalizedId).value + 1;
    final resolvedCount =
        updatedList.length > nextCount ? updatedList.length : nextCount;
    updateCommentCount(normalizedId, resolvedCount);
    unawaited(_persistCacheNow());

    if (isUuid(normalizedId)) {
      try {
        await SupabaseService.client
            .from('posts')
            .update(<String, dynamic>{'comments_count': resolvedCount})
            .eq('id', normalizedId);
      } catch (e) {
        debugPrint('[FeedReactionService] posts.comments_count sync warning: $e');
      }
    }

    return item;
  }

  /// Deletes a comment authored by the current user and updates counts & cache.
  Future<bool> deleteComment({
    required String targetId,
    required String commentId,
  }) async {
    final normalizedId = normalizeTargetId(targetId);
    if (commentId.isEmpty) return false;
    bool deletedRemote = false;

    if (!commentId.startsWith('local_') &&
        !commentId.startsWith('optimistic_')) {
      try {
        await SupabaseService.client
            .from('comments')
            .delete()
            .eq('id', commentId);
        deletedRemote = true;
      } catch (e) {
        debugPrint('[FeedReactionService] comments delete warning: $e');
      }

      if (_hasFeedCommentsTable) {
        try {
          await SupabaseService.client
              .from('feed_comments')
              .delete()
              .eq('id', commentId);
          deletedRemote = true;
        } catch (e) {
          if (_isMissingTableError(e)) {
            _hasFeedCommentsTable = false;
          }
        }
      }
    } else {
      deletedRemote = true;
    }

    if (!deletedRemote) return false;

    final cached = List<FeedCommentItem>.from(
      _commentsMemoryCache[normalizedId] ?? const <FeedCommentItem>[],
    )..removeWhere((c) => c.id == commentId);
    _commentsMemoryCache[normalizedId] = cached;

    final nextCount =
        (commentCountNotifierFor(normalizedId).value - 1).clamp(0, 999999);
    final resolvedCount = cached.length < nextCount ? cached.length : nextCount;
    updateCommentCount(normalizedId, resolvedCount);
    unawaited(_persistCacheNow());

    if (isUuid(normalizedId)) {
      try {
        await SupabaseService.client
            .from('posts')
            .update(<String, dynamic>{'comments_count': resolvedCount})
            .eq('id', normalizedId);
      } catch (_) {}
    }
    return true;
  }
}
