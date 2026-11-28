import 'package:flutter/material.dart';
import '../data/fallback_images.dart';
import 'gamer_user_model.dart';

class GamerPost {
  final String postId;
  final String userId;
  final String username;
  final String userPhoto;
  final String displayName;
  final String text;
  final String? imageUrl;
  final String? videoUrl;
  final String gameTag;
  final String userRank;
  final double userKd;
  final int likesCount;
  final int commentsCount;
  final int repostsCount;
  final bool isRepost;
  final String? repostOfId;
  final String? repostType;
  final String? originalAuthorId;
  final String? originalAuthorUsername;
  final String? originalAuthorAvatar;
  final String? originalContent;
  final String? originalImageUrl;
  final bool isVerified;
  final bool isDemoAccount;
  final DateTime? createdAt;

  const GamerPost({
    required this.postId,
    required this.userId,
    required this.username,
    this.userPhoto = '',
    required this.displayName,
    required this.text,
    String? imageUrl,
    String? mediaUrl,
    this.videoUrl,
    this.gameTag = 'BGMI',
    this.userRank = 'Ace',
    this.userKd = 0.0,
    this.likesCount = 0,
    this.commentsCount = 0,
    this.repostsCount = 0,
    this.isRepost = false,
    this.repostOfId,
    this.repostType,
    this.originalAuthorId,
    this.originalAuthorUsername,
    this.originalAuthorAvatar,
    this.originalContent,
    this.originalImageUrl,
    this.isVerified = false,
    this.isDemoAccount = false,
    this.createdAt,
  }) : imageUrl = (imageUrl != null && imageUrl != '')
            ? imageUrl
            : ((mediaUrl != null && mediaUrl != '') ? mediaUrl : null);

  String? get mediaUrl => (imageUrl != null && imageUrl!.trim().isNotEmpty)
      ? imageUrl
      : ((videoUrl != null && videoUrl!.trim().isNotEmpty) ? videoUrl : null);

  static String? sanitizePostMediaUrl(dynamic raw, {bool isSteamNews = false}) {
    if (raw == null) return null;
    final clean = raw.toString().trim();
    if (clean.isEmpty || clean.toLowerCase() == 'null') return null;
    if (!clean.startsWith('http://') && !clean.startsWith('https://')) {
      return null;
    }
    if (!isSteamNews && isFallbackGameArtUrl(clean)) {
      return null;
    }
    return clean;
  }

  GamerRankBadge getRankBadge() {
    final lowerRank = userRank.toLowerCase().trim();
    if (userKd > 5.0 || lowerRank.contains('kd king') || lowerRank.contains('5+')) {
      return const GamerRankBadge(
        type: RankBadgeType.kdKing,
        label: 'K/D King',
        emoji: '💀',
        icon: Icons.dangerous_rounded,
        primaryColor: Color(0xFFFF2D55),
        backgroundColor: Color(0x33FF2D55),
        borderColor: Color(0x88FF2D55),
      );
    }
    if (lowerRank.contains('conqueror')) {
      return const GamerRankBadge(
        type: RankBadgeType.conqueror,
        label: 'Conqueror',
        emoji: '👑',
        icon: Icons.military_tech_rounded,
        primaryColor: Color(0xFFFF334B),
        backgroundColor: Color(0x33FF334B),
        borderColor: Color(0x99FF334B),
      );
    }
    if (lowerRank.contains('ace') || lowerRank.contains('pro') || lowerRank.isNotEmpty) {
      return const GamerRankBadge(
        type: RankBadgeType.ace,
        label: 'Ace',
        emoji: '⭐',
        icon: Icons.star_rounded,
        primaryColor: Color(0xFFFF9500),
        backgroundColor: Color(0x33FF9500),
        borderColor: Color(0x88FF9500),
      );
    }
    return const GamerRankBadge(
      type: RankBadgeType.none,
      label: '',
      emoji: '',
      icon: Icons.shield,
      primaryColor: Colors.transparent,
      backgroundColor: Colors.transparent,
      borderColor: Colors.transparent,
    );
  }

  factory GamerPost.fromMap(Map<String, dynamic> data) {
    DateTime? created;
    final rawCreated = data['created_at'] ?? data['createdAt'];
    if (rawCreated is DateTime) {
      created = rawCreated;
    } else if (rawCreated is String) {
      created = DateTime.tryParse(rawCreated);
    } else if (rawCreated != null) {
      try {
        created = (rawCreated as dynamic).toDate();
      } catch (_) {}
    }

    final bool isSteamNews = data['is_steam_news'] == true ||
        data['user_id']?.toString() == 'system_steam';
    final String? cleanVideo = sanitizePostMediaUrl(
      data['video_url'] ?? data['videoUrl'],
      isSteamNews: isSteamNews,
    );
    final String? cleanImage = sanitizePostMediaUrl(
      data['image_url'] ??
          data['imageUrl'] ??
          (cleanVideo == null ? (data['media_url'] ?? data['mediaUrl']) : null),
      isSteamNews: isSteamNews,
    );

    return GamerPost(
      postId: (data['id'] ?? data['post_id'] ?? data['postId'] ?? '').toString(),
      userId: (data['user_id'] ?? data['userId'] ?? '').toString(),
      username: (data['username'] ?? 'gamer').toString(),
      userPhoto: (data['user_avatar'] ?? data['userPhoto'] ?? data['avatar_url'] ?? '').toString(),
      displayName: (data['display_name'] ?? data['displayName'] ?? data['username'] ?? 'Gamer').toString(),
      text: (data['content'] ?? data['text'] ?? '').toString(),
      imageUrl: cleanImage,
      videoUrl: cleanVideo,
      gameTag: (data['game'] ?? data['gameTag'] ?? data['game_tag'] ?? 'BGMI').toString(),
      userRank: (data['userRank'] ?? data['user_rank'] ?? 'Ace').toString(),
      userKd: (data['userKd'] ?? data['user_kd'] as num?)?.toDouble() ?? 0.0,
      likesCount: (data['likes_count'] ?? data['likesCount'] as num?)?.toInt() ?? 0,
      commentsCount: (data['comments_count'] ?? data['commentsCount'] as num?)?.toInt() ?? 0,
      repostsCount: (data['reposts_count'] ?? data['repostsCount'] ?? data['shares_count'] as num?)?.toInt() ?? 0,
      isRepost: data['is_repost'] == true || data['isRepost'] == true,
      repostOfId: (data['repost_of_id'] ?? data['repostOfId'])?.toString(),
      repostType: (data['repost_type'] ?? data['repostType'])?.toString(),
      originalAuthorId: (data['original_author_id'] ?? data['originalAuthorId'])?.toString(),
      originalAuthorUsername: (data['original_author_username'] ?? data['originalAuthorUsername'])?.toString(),
      originalAuthorAvatar: (data['original_author_avatar'] ?? data['originalAuthorAvatar'])?.toString(),
      originalContent: (data['original_content'] ?? data['originalContent'])?.toString(),
      originalImageUrl: sanitizePostMediaUrl(
        data['original_image_url'] ?? data['originalImageUrl'],
        isSteamNews: isSteamNews,
      ),
      isVerified: data['isVerified'] == true || data['is_verified'] == true,
      isDemoAccount: data['isDemoAccount'] == true || data['is_demo_account'] == true,
      createdAt: created,
    );
  }

  factory GamerPost.fromFirestore(dynamic doc) => GamerPost.fromSupabase(doc);

  factory GamerPost.fromSupabase(dynamic doc) {
    Map<String, dynamic> data = {};
    String docId = '';
    try {
      docId = doc.id?.toString() ?? '';
      data = doc.data() as Map<String, dynamic>? ?? {};
    } catch (_) {
      if (doc is Map<String, dynamic>) {
        data = doc;
        docId = data['postId']?.toString() ?? data['id']?.toString() ?? '';
      }
    }
    return GamerPost.fromMap({
      ...data,
      if ((data['id'] ?? data['postId'] ?? data['post_id']) == null && docId.isNotEmpty)
        'id': docId,
    });
  }

  // SUPABASE MAP
  Map<String, dynamic> toMap() {
    final cleanImg = sanitizePostMediaUrl(imageUrl);
    final cleanVid = sanitizePostMediaUrl(videoUrl);
    final cleanOrigImg = sanitizePostMediaUrl(originalImageUrl);
    return {
      'user_id': userId,
      'username': username,
      'user_avatar': userPhoto,
      'display_name': displayName,
      'content': text,
      'image_url': cleanImg,
      'video_url': cleanVid,
      'media_url': cleanImg ?? cleanVid,
      'game': gameTag,
      'game_tag': gameTag,
      'user_rank': userRank,
      'user_kd': userKd,
      'likes_count': likesCount,
      'comments_count': commentsCount,
      'reposts_count': repostsCount,
      'shares_count': repostsCount,
      'is_repost': isRepost,
      'repost_of_id': repostOfId,
      'repost_type': repostType,
      'original_author_id': originalAuthorId,
      'original_author_username': originalAuthorUsername,
      'original_author_avatar': originalAuthorAvatar,
      'original_content': originalContent,
      'original_image_url': cleanOrigImg,
      'is_verified': isVerified,
      'is_demo_account': isDemoAccount,
    };
  }

  GamerPost copyWith({
    String? postId,
    String? userId,
    String? username,
    String? userPhoto,
    String? displayName,
    String? text,
    String? imageUrl,
    String? mediaUrl,
    String? videoUrl,
    String? gameTag,
    String? userRank,
    double? userKd,
    int? likesCount,
    int? commentsCount,
    int? repostsCount,
    bool? isRepost,
    String? repostOfId,
    String? repostType,
    String? originalAuthorId,
    String? originalAuthorUsername,
    String? originalAuthorAvatar,
    String? originalContent,
    String? originalImageUrl,
    bool? isVerified,
    bool? isDemoAccount,
    DateTime? createdAt,
  }) {
    return GamerPost(
      postId: postId ?? this.postId,
      userId: userId ?? this.userId,
      username: username ?? this.username,
      userPhoto: userPhoto ?? this.userPhoto,
      displayName: displayName ?? this.displayName,
      text: text ?? this.text,
      imageUrl: imageUrl ?? mediaUrl ?? this.imageUrl,
      videoUrl: videoUrl ?? this.videoUrl,
      gameTag: gameTag ?? this.gameTag,
      userRank: userRank ?? this.userRank,
      userKd: userKd ?? this.userKd,
      likesCount: likesCount ?? this.likesCount,
      commentsCount: commentsCount ?? this.commentsCount,
      repostsCount: repostsCount ?? this.repostsCount,
      isRepost: isRepost ?? this.isRepost,
      repostOfId: repostOfId ?? this.repostOfId,
      repostType: repostType ?? this.repostType,
      originalAuthorId: originalAuthorId ?? this.originalAuthorId,
      originalAuthorUsername: originalAuthorUsername ?? this.originalAuthorUsername,
      originalAuthorAvatar: originalAuthorAvatar ?? this.originalAuthorAvatar,
      originalContent: originalContent ?? this.originalContent,
      originalImageUrl: originalImageUrl ?? this.originalImageUrl,
      isVerified: isVerified ?? this.isVerified,
      isDemoAccount: isDemoAccount ?? this.isDemoAccount,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}