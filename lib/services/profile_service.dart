import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:easy_localization/easy_localization.dart'; // Added for localization
import '../models/gamer_post_model.dart';
import 'supabase_service.dart';

/// Model for an item displayed in the Gamer Profile Posts tab.
class ProfileFeedItem {
  final String id;
  final String userId;
  final String username;
  final String displayName;
  final String userPhoto;
  final String text;
  final String mediaUrl;
  final String gameTag;
  final int likesCount;
  final int commentsCount;
  final int sharesCount;
  final bool isVerified;
  final DateTime? createdAt;
  final GamerPost? originalPost;

  ProfileFeedItem({
    required this.id,
    required this.userId,
    required this.username,
    required this.displayName,
    this.userPhoto = '',
    this.text = '',
    this.mediaUrl = '',
    this.gameTag = 'BGMI',
    this.likesCount = 0,
    this.commentsCount = 0,
    this.sharesCount = 0,
    this.isVerified = false,
    this.createdAt,
    this.originalPost,
  });

  factory ProfileFeedItem.fromMap(Map<String, dynamic> data, [String? id]) {
    DateTime? created;
    final rawCreated = data['created_at'] ?? data['createdAt'];
    if (rawCreated is String) {
      created = DateTime.tryParse(rawCreated);
    }

    return ProfileFeedItem(
      id: id ?? data['post_id']?.toString() ?? data['id']?.toString() ?? '',
      userId: data['user_id']?.toString() ?? data['userId']?.toString() ?? '',
      username: data['username']?.toString() ?? 'user_gamer'.tr(),
      displayName: data['display_name']?.toString() ??
          data['displayName']?.toString() ??
          data['username']?.toString() ??
          'user_gamer'.tr(),
      userPhoto: data['user_avatar']?.toString() ??
          data['userPhoto']?.toString() ??
          data['avatar_url']?.toString() ??
          '',
      text: data['content']?.toString() ?? data['text']?.toString() ?? '',
      mediaUrl: GamerPost.sanitizePostMediaUrl(
            data['image_url'] ??
                data['imageUrl'] ??
                data['media_url'] ??
                data['mediaUrl'],
          ) ??
          '',
      gameTag:
          data['game']?.toString() ?? data['gameTag']?.toString() ?? 'BGMI',
      likesCount: (data['likes_count'] as num?)?.toInt() ??
          (data['likesCount'] as num?)?.toInt() ??
          0,
      commentsCount: (data['comments_count'] as num?)?.toInt() ??
          (data['commentsCount'] as num?)?.toInt() ??
          0,
      sharesCount: (data['reposts_count'] as num?)?.toInt() ??
          (data['repostsCount'] as num?)?.toInt() ??
          (data['shares_count'] as num?)?.toInt() ??
          (data['sharesCount'] as num?)?.toInt() ??
          0,
      isVerified: data['is_verified'] == true || data['isVerified'] == true,
      createdAt: created,
    );
  }

  ProfileFeedItem copyWithCounts({
    int? likesCount,
    int? commentsCount,
    int? sharesCount,
  }) {
    return ProfileFeedItem(
      id: id,
      userId: userId,
      username: username,
      displayName: displayName,
      userPhoto: userPhoto,
      text: text,
      mediaUrl: mediaUrl,
      gameTag: gameTag,
      likesCount: likesCount ?? this.likesCount,
      commentsCount: commentsCount ?? this.commentsCount,
      sharesCount: sharesCount ?? this.sharesCount,
      isVerified: isVerified,
      createdAt: createdAt,
      originalPost: originalPost,
    );
  }
}

/// Service dedicated to querying and syncing Profile posts with TTL caching
/// and pagination to minimize mobile data usage.
class ProfileService {
  static final ProfileService _instance = ProfileService._internal();
  factory ProfileService() => _instance;
  ProfileService._internal();

  static const int defaultPageSize = 12;
  static const Duration _cacheTtl = Duration(seconds: 120);

  final Map<String, List<ProfileFeedItem>> _userPostsCache = {};
  final Map<String, DateTime> _cacheTimestamp = {};

  bool _isCacheValid(String uuid) {
    final ts = _cacheTimestamp[uuid];
    if (ts == null || !_userPostsCache.containsKey(uuid)) return false;
    return DateTime.now().difference(ts) < _cacheTtl;
  }

  /// Clears cached profile posts for [userId] (or all users if null) on explicit refresh.
  void invalidateCache([String? userId]) {
    if (userId == null || userId.trim().isEmpty) {
      _userPostsCache.clear();
      _cacheTimestamp.clear();
      return;
    }
    final uuid = SupabaseService.toUuid(userId.trim());
    _userPostsCache.remove(uuid);
    _cacheTimestamp.remove(uuid);
  }

  /// Immediately removes [postId] from in-memory profile caches so UI updates without delay.
  void removePostFromCache(String postId, [String? userId]) {
    final cleanPostId = postId.trim();
    if (cleanPostId.isEmpty) return;
    if (userId != null && userId.trim().isNotEmpty) {
      final uuid = SupabaseService.toUuid(userId.trim());
      _userPostsCache[uuid]?.removeWhere((p) => p.id == cleanPostId);
    } else {
      for (final list in _userPostsCache.values) {
        list.removeWhere((p) => p.id == cleanPostId);
      }
    }
  }

  /// Restores a post into in-memory profile cache if backend deletion fails.
  void restorePostToCache(ProfileFeedItem item, int index, [String? userId]) {
    final uid = (userId != null && userId.trim().isNotEmpty) ? userId.trim() : item.userId.trim();
    if (uid.isEmpty) return;
    final uuid = SupabaseService.toUuid(uid);
    final list = _userPostsCache.putIfAbsent(uuid, () => <ProfileFeedItem>[]);
    if (list.any((p) => p.id == item.id)) return;
    final safeIdx = index.clamp(0, list.length);
    list.insert(safeIdx, item);
  }

  /// Paginated fetch of user posts from Supabase `posts` table.
  /// Guarded by [page] and [pageSize] (default 15) to reduce mobile data usage.
  Future<List<ProfileFeedItem>> fetchUserPostsPage({
    required String userId,
    int page = 0,
    int pageSize = defaultPageSize,
    bool forceRefresh = false,
  }) async {
    final uid = userId.trim();
    if (uid.isEmpty) return [];
    final uuid = SupabaseService.toUuid(uid);

    if (page == 0 && !forceRefresh && _isCacheValid(uuid)) {
      final cached = _userPostsCache[uuid]!;
      return cached.length > pageSize ? cached.sublist(0, pageSize) : cached;
    }

    try {
      final int start = page * pageSize;
      final int end = start + pageSize - 1;

      List<dynamic> rows;
      try {
        rows = await SupabaseService.client
            .from('posts')
            .select(
              'id, user_id, username, display_name, user_avatar, content, image_url, media_url, '
              'game, likes_count, comments_count, reposts_count, shares_count, is_verified, '
              'is_repost, repost_of_id, original_post_id, original_user_id, original_username, '
              'original_content, original_image_url, created_at',
            )
            .eq('user_id', uuid)
            .order('created_at', ascending: false)
            .range(start, end);
      } catch (_) {
        rows = await SupabaseService.client
            .from('posts')
            .select()
            .eq('user_id', uuid)
            .order('created_at', ascending: false)
            .range(start, end);
      }

      var items = rows
          .map((r) => ProfileFeedItem.fromMap(Map<String, dynamic>.from(r)))
          .toList();

      // Sync exact counts from likes, comments, and reposts tables in parallel
      final postIds = items.map((e) => e.id).where((id) => id.isNotEmpty).toList();
      if (postIds.isNotEmpty) {
        final Map<String, int> actualLikes = {};
        final Map<String, int> actualComments = {};
        final Map<String, int> actualReposts = {};

        await Future.wait([
          Future(() async {
            try {
              final lRows = await SupabaseService.client
                  .from('likes')
                  .select('post_id')
                  .inFilter('post_id', postIds);
              for (final r in (lRows as List)) {
                final pid = r['post_id']?.toString() ?? '';
                if (pid.isNotEmpty) {
                  actualLikes[pid] = (actualLikes[pid] ?? 0) + 1;
                }
              }
            } catch (_) {}
          }),
          Future(() async {
            try {
              final cRows = await SupabaseService.client
                  .from('comments')
                  .select('post_id')
                  .inFilter('post_id', postIds);
              for (final r in (cRows as List)) {
                final pid = r['post_id']?.toString() ?? '';
                if (pid.isNotEmpty) {
                  actualComments[pid] = (actualComments[pid] ?? 0) + 1;
                }
              }
            } catch (_) {}
          }),
          Future(() async {
            try {
              final rpRows = await SupabaseService.client
                  .from('reposts')
                  .select('post_id')
                  .inFilter('post_id', postIds);
              for (final r in (rpRows as List)) {
                final pid = r['post_id']?.toString() ?? '';
                if (pid.isNotEmpty) {
                  actualReposts[pid] = (actualReposts[pid] ?? 0) + 1;
                }
              }
            } catch (_) {}
          }),
        ]);

        items = items.map((item) {
          final dbLikes = actualLikes[item.id] ?? 0;
          final dbComments = actualComments[item.id] ?? 0;
          final dbReposts = actualReposts[item.id] ?? 0;
          return item.copyWithCounts(
            likesCount: dbLikes > item.likesCount ? dbLikes : item.likesCount,
            commentsCount: dbComments > item.commentsCount ? dbComments : item.commentsCount,
            sharesCount: dbReposts > item.sharesCount ? dbReposts : item.sharesCount,
          );
        }).toList();
      }

      if (page == 0) {
        _userPostsCache[uuid] = items;
        _cacheTimestamp[uuid] = DateTime.now();
      } else {
        final existing = List<ProfileFeedItem>.from(_userPostsCache[uuid] ?? []);
        final existingIds = existing.map((e) => e.id).toSet();
        for (final item in items) {
          if (!existingIds.contains(item.id)) {
            existing.add(item);
          }
        }
        _userPostsCache[uuid] = existing;
        _cacheTimestamp[uuid] = DateTime.now();
      }

      return items;
    } catch (e) {
      debugPrint('ProfileService fetchUserPostsPage error: $e');
      if (page == 0 && _userPostsCache.containsKey(uuid)) {
        return _userPostsCache[uuid]!;
      }
      return [];
    }
  }

  /// Fetch user posts directly from Supabase posts table (bounded + cached).
  /// STRICT: only fetches posts where user_id equals this user's UUID.
  Future<List<ProfileFeedItem>> getUserPostsFromSupabase(
    String userId, {
    int limit = 20,
    bool forceRefresh = false,
  }) async {
    return fetchUserPostsPage(
      userId: userId,
      page: 0,
      pageSize: limit,
      forceRefresh: forceRefresh,
    );
  }

  /// Stream of user posts from Supabase with TTL deduplication, bounded limit,
  /// and automatic cancellation when the widget leaves the screen.
  Stream<List<ProfileFeedItem>> getUserPostsAndClipsStream({
    String? userId,
    String? username,
    int limit = 20,
  }) {
    Stream<List<ProfileFeedItem>> stream() async* {
      final uid =
          (userId != null && userId.trim().isNotEmpty) ? userId.trim() : '';

      if (uid.isEmpty) {
        yield <ProfileFeedItem>[];
        return;
      }

      final uuid = SupabaseService.toUuid(uid);

      // Immediately emit cached data if available to avoid blank flicker on tab switch
      if (_userPostsCache.containsKey(uuid)) {
        yield _userPostsCache[uuid]!;
      }

      while (true) {
        try {
          if (!_isCacheValid(uuid)) {
            final items = await fetchUserPostsPage(
              userId: uid,
              page: 0,
              pageSize: limit,
              forceRefresh: true,
            );
            yield items;
          }
        } catch (e) {
          debugPrint('[ProfileService] Stream error: $e');
          yield _userPostsCache[uuid] ?? <ProfileFeedItem>[];
        }
        await Future.delayed(const Duration(seconds: 60));
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  /// One-shot fetch of user posts (uses TTL cache unless [forceRefresh] is true).
  /// STRICT: only fetches posts where user_id equals this user's UUID.
  Future<List<ProfileFeedItem>> getUserPostsAndClips({
    String? userId,
    String? username,
    int limit = 20,
    bool forceRefresh = false,
  }) async {
    final uid =
        (userId != null && userId.trim().isNotEmpty) ? userId.trim() : '';

    if (uid.isEmpty) return [];

    return fetchUserPostsPage(
      userId: uid,
      page: 0,
      pageSize: limit,
      forceRefresh: forceRefresh,
    );
  }
}