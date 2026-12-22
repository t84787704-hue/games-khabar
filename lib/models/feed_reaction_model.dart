import 'package:flutter/material.dart';

/// Facebook-style feed reaction types supported across all feed cards
/// (user posts, reposts, Steam Gaming News, Free Fire, and Destructoid cards).
enum FeedReactionType {
  like,
  love,
  haha,
  wow,
  sad,
  angry;

  String get key => name;

  String get emoji {
    switch (this) {
      case FeedReactionType.like:
        return '👍';
      case FeedReactionType.love:
        return '❤️';
      case FeedReactionType.haha:
        return '😂';
      case FeedReactionType.wow:
        return '😮';
      case FeedReactionType.sad:
        return '😢';
      case FeedReactionType.angry:
        return '😡';
    }
  }

  String get label {
    switch (this) {
      case FeedReactionType.like:
        return 'Like';
      case FeedReactionType.love:
        return 'Love';
      case FeedReactionType.haha:
        return 'Haha';
      case FeedReactionType.wow:
        return 'Wow';
      case FeedReactionType.sad:
        return 'Sad';
      case FeedReactionType.angry:
        return 'Angry';
    }
  }

  Color get color {
    switch (this) {
      case FeedReactionType.like:
        return const Color(0xFF1877F2);
      case FeedReactionType.love:
        return const Color(0xFFF33E58);
      case FeedReactionType.haha:
        return const Color(0xFFF7B125);
      case FeedReactionType.wow:
        return const Color(0xFFF7B125);
      case FeedReactionType.sad:
        return const Color(0xFFF7B125);
      case FeedReactionType.angry:
        return const Color(0xFFE9710F);
    }
  }

  Color get badgeBackground {
    switch (this) {
      case FeedReactionType.like:
        return const Color(0xFF1877F2);
      case FeedReactionType.love:
        return const Color(0xFFF33E58);
      case FeedReactionType.haha:
        return const Color(0xFFFFD65A);
      case FeedReactionType.wow:
        return const Color(0xFFFFD65A);
      case FeedReactionType.sad:
        return const Color(0xFFFFD65A);
      case FeedReactionType.angry:
        return const Color(0xFFE9710F);
    }
  }

  static FeedReactionType fromKey(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in FeedReactionType.values) {
      if (value.name == normalized) return value;
    }
    return FeedReactionType.like;
  }

  static FeedReactionType? tryFromKey(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    if (normalized.isEmpty) return null;
    for (final value in FeedReactionType.values) {
      if (value.name == normalized) return value;
    }
    return null;
  }
}

/// Individual user entry displayed inside the Reaction Breakdown modal.
class FeedReactionUser {
  final String userId;
  final String username;
  final String avatarUrl;
  final FeedReactionType reaction;
  final DateTime? createdAt;

  const FeedReactionUser({
    required this.userId,
    required this.username,
    required this.avatarUrl,
    required this.reaction,
    this.createdAt,
  });

  FeedReactionUser copyWith({
    String? username,
    String? avatarUrl,
    FeedReactionType? reaction,
  }) {
    return FeedReactionUser(
      userId: userId,
      username: username ?? this.username,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      reaction: reaction ?? this.reaction,
      createdAt: createdAt,
    );
  }
}

/// Aggregated reaction state for a single feed item (post, repost, or news card).
class FeedReactionSummary {
  final Map<FeedReactionType, int> counts;
  final FeedReactionType? userReaction;

  const FeedReactionSummary({
    this.counts = const <FeedReactionType, int>{},
    this.userReaction,
  });

  static const FeedReactionSummary empty = FeedReactionSummary();

  int get totalCount {
    int sum = 0;
    for (final v in counts.values) {
      if (v > 0) sum += v;
    }
    return sum;
  }

  int countFor(FeedReactionType type) => counts[type] ?? 0;

  /// Top up to 3 distinct reaction types sorted by count descending.
  List<FeedReactionType> get topReactions {
    final active = counts.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        if (cmp != 0) return cmp;
        return a.key.index.compareTo(b.key.index);
      });
    return active.take(3).map((e) => e.key).toList();
  }

  /// Optimistically applies [nextReaction] (or removes current reaction if null).
  FeedReactionSummary withReaction(FeedReactionType? nextReaction) {
    final nextCounts = Map<FeedReactionType, int>.from(counts);
    final prev = userReaction;
    if (prev == nextReaction) return this;

    if (prev != null) {
      final prevCount = (nextCounts[prev] ?? 0) - 1;
      if (prevCount <= 0) {
        nextCounts.remove(prev);
      } else {
        nextCounts[prev] = prevCount;
      }
    }

    if (nextReaction != null) {
      nextCounts[nextReaction] = (nextCounts[nextReaction] ?? 0) + 1;
    }

    return FeedReactionSummary(
      counts: nextCounts,
      userReaction: nextReaction,
    );
  }

  /// Quick tap behavior: removes current reaction if active; otherwise sets Like.
  FeedReactionSummary withQuickLikeToggle() {
    return withReaction(userReaction != null ? null : FeedReactionType.like);
  }

  /// Seeds a legacy numeric likes_count when no per-reaction breakdown exists yet.
  FeedReactionSummary withLegacySeed({
    required int legacyLikesCount,
    bool legacyUserLiked = false,
  }) {
    if (totalCount > 0 || userReaction != null) return this;
    if (legacyLikesCount <= 0 && !legacyUserLiked) return this;

    final seededCount =
        legacyLikesCount > 0 ? legacyLikesCount : (legacyUserLiked ? 1 : 0);
    return FeedReactionSummary(
      counts: seededCount > 0
          ? <FeedReactionType, int>{FeedReactionType.like: seededCount}
          : const <FeedReactionType, int>{},
      userReaction: legacyUserLiked ? FeedReactionType.like : null,
    );
  }

  Map<String, dynamic> toJson() {
    final Map<String, int> serializedCounts = <String, int>{};
    for (final entry in counts.entries) {
      if (entry.value > 0) {
        serializedCounts[entry.key.key] = entry.value;
      }
    }
    return <String, dynamic>{
      'counts': serializedCounts,
      'userReaction': userReaction?.key,
    };
  }

  factory FeedReactionSummary.fromJson(Map<String, dynamic> json) {
    final Map<FeedReactionType, int> parsedCounts = <FeedReactionType, int>{};
    final rawCounts = json['counts'];
    if (rawCounts is Map) {
      rawCounts.forEach((key, value) {
        final type = FeedReactionType.tryFromKey(key?.toString());
        final int count =
            value is num ? value.toInt() : int.tryParse('$value') ?? 0;
        if (type != null && count > 0) {
          parsedCounts[type] = count;
        }
      });
    }
    final userReaction =
        FeedReactionType.tryFromKey(json['userReaction']?.toString());
    return FeedReactionSummary(
      counts: parsedCounts,
      userReaction: userReaction,
    );
  }
}

/// Unified feed comment record (works for user posts, reposts, and news cards).
class FeedCommentItem {
  final String id;
  final String postId;
  final String userId;
  final String username;
  final String avatarUrl;
  final String content;
  final DateTime createdAt;
  final bool isOptimistic;

  const FeedCommentItem({
    required this.id,
    required this.postId,
    required this.userId,
    required this.username,
    required this.avatarUrl,
    required this.content,
    required this.createdAt,
    this.isOptimistic = false,
  });

  factory FeedCommentItem.fromMap(Map<String, dynamic> map) {
    final rawDate = (map['created_at'] ?? map['timestamp'])?.toString();
    final parsedDate =
        rawDate != null && rawDate.isNotEmpty ? DateTime.tryParse(rawDate) : null;
    final rawContent = (map['content'] ??
            map['text'] ??
            map['body'] ??
            map['comment'] ??
            '')
        .toString();
    final rawUsername = (map['username'] ??
            map['author_name'] ??
            map['display_name'] ??
            '')
        .toString()
        .trim();
    final rawAvatar = (map['user_avatar'] ??
            map['avatar_url'] ??
            map['author_avatar'] ??
            '')
        .toString()
        .trim();
    return FeedCommentItem(
      id: (map['id'] ?? map['comment_id'] ?? '').toString().trim(),
      postId: (map['post_id'] ?? '').toString().trim(),
      userId: (map['user_id'] ?? '').toString().trim(),
      username: rawUsername.isNotEmpty ? rawUsername : 'Gamer',
      avatarUrl: rawAvatar,
      content: rawContent,
      createdAt: parsedDate ?? DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'post_id': postId,
      'user_id': userId,
      'username': username,
      'user_avatar': avatarUrl,
      'content': content,
      'created_at': createdAt.toIso8601String(),
    };
  }

  factory FeedCommentItem.fromJson(Map<String, dynamic> json) =>
      FeedCommentItem.fromMap(json);
}
