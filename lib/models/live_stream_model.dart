// ============================================================================
// LIVE STREAM & STREAM MESSAGE MODELS
// File: lib/models/live_stream_model.dart
// ============================================================================

class LiveStreamModel {
  final String id;
  final String hostId;
  final String roomName;
  final String title;
  final String gameName;
  final String hostName;
  final String hostAvatar;
  final String thumbnailUrl;
  final String status; // 'live' | 'ended'
  final int viewerCount;
  final int likesCount;
  final DateTime startedAt;
  final DateTime? endedAt;

  const LiveStreamModel({
    required this.id,
    required this.hostId,
    required this.roomName,
    required this.title,
    this.gameName = 'Free Fire',
    this.hostName = 'Gamer',
    this.hostAvatar = '',
    this.thumbnailUrl = '',
    this.status = 'live',
    this.viewerCount = 0,
    this.likesCount = 0,
    required this.startedAt,
    this.endedAt,
  });

  static const Duration maxBroadcastTtl = Duration(hours: 6);

  bool get isStaleBroadcast {
    final age = DateTime.now().toUtc().difference(startedAt.toUtc());
    return age >= maxBroadcastTtl;
  }

  bool get isLive {
    final normalized = status.trim().toLowerCase();
    return normalized == 'live' && endedAt == null && !isStaleBroadcast;
  }

  /// Returns the canonical LiveKit room name, falling back deterministically to
  /// `live_stream_<id>` when `roomName` is empty on a minimal row or notification payload.
  String get effectiveRoomName {
    final trimmedRoom = roomName.trim();
    if (trimmedRoom.isNotEmpty) return trimmedRoom;
    final trimmedId = id.trim();
    if (trimmedId.isNotEmpty) return 'live_stream_$trimmedId';
    return '';
  }

  static bool _isGenericPlaceholderName(String value) {
    final lower = value.trim().toLowerCase();
    return lower.isEmpty ||
        lower == 'gamer' ||
        lower == 'host' ||
        lower == 'streamer' ||
        lower == 'user';
  }

  factory LiveStreamModel.fromMap(
    Map<String, dynamic> map, {
    Map<String, dynamic>? hostProfile,
  }) {
    final String mapHostName = (map['host_name'] ?? '').toString().trim();
    final String profileHostName = (hostProfile?['username'] ??
            hostProfile?['display_name'] ??
            hostProfile?['full_name'] ??
            '')
        .toString()
        .trim();
    final String rawHostAvatar = (map['host_avatar'] ??
            hostProfile?['avatar_url'] ??
            hostProfile?['photo_url'] ??
            '')
        .toString()
        .trim();
    final String rawTitle =
        (map['title'] ?? 'Live Gaming Stream').toString().trim();

    String resolvedGame =
        (map['game_name'] ?? map['game'] ?? map['category'] ?? '')
            .toString()
            .trim();
    if (resolvedGame.isEmpty && rawTitle.contains('•')) {
      final afterBullet = rawTitle.split('•').last.trim();
      if (afterBullet.isNotEmpty && afterBullet.length <= 32) {
        resolvedGame = afterBullet;
      }
    }
    if (resolvedGame.isEmpty) {
      resolvedGame = 'Free Fire';
    }

    String resolvedHostName = '';
    if (!_isGenericPlaceholderName(mapHostName)) {
      resolvedHostName = mapHostName;
    } else if (!_isGenericPlaceholderName(profileHostName)) {
      resolvedHostName = profileHostName;
    } else if (rawTitle.contains(' Live')) {
      final prefix = rawTitle.split(' Live').first.trim();
      if (!_isGenericPlaceholderName(prefix) && prefix.length <= 32) {
        resolvedHostName = prefix;
      }
    }
    if (resolvedHostName.isEmpty) {
      resolvedHostName = mapHostName.isNotEmpty ? mapHostName : 'Gamer';
    }

    final dynamic rawLikes = map['likes_count'] ?? map['hearts_count'] ?? 0;

    return LiveStreamModel(
      id: (map['id'] ?? '').toString().trim(),
      hostId: (map['host_id'] ?? '').toString().trim(),
      roomName: (map['room_name'] ?? '').toString().trim(),
      title: rawTitle.isNotEmpty ? rawTitle : 'Live Gaming Stream',
      gameName: resolvedGame,
      hostName: resolvedHostName,
      hostAvatar: rawHostAvatar,
      thumbnailUrl: (map['thumbnail_url'] ?? '').toString().trim(),
      status: (map['status'] ?? 'live').toString().trim().toLowerCase(),
      viewerCount: (map['viewer_count'] is num)
          ? (map['viewer_count'] as num).toInt()
          : int.tryParse((map['viewer_count'] ?? '0').toString()) ?? 0,
      likesCount: (rawLikes is num)
          ? rawLikes.toInt()
          : int.tryParse(rawLikes.toString()) ?? 0,
      startedAt: DateTime.tryParse(
            (map['started_at'] ?? map['created_at'] ?? '').toString(),
          ) ??
          DateTime.now().toUtc(),
      endedAt: map['ended_at'] != null
          ? DateTime.tryParse(map['ended_at'].toString())
          : null,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'host_id': hostId,
      'room_name': roomName,
      'title': title,
      'game_name': gameName,
      'host_name': hostName,
      'host_avatar': hostAvatar,
      'thumbnail_url': thumbnailUrl,
      'status': status,
      'viewer_count': viewerCount,
      'likes_count': likesCount,
      'started_at': startedAt.toUtc().toIso8601String(),
      if (endedAt != null) 'ended_at': endedAt!.toUtc().toIso8601String(),
    };
  }

  LiveStreamModel copyWith({
    String? id,
    String? hostId,
    String? roomName,
    String? title,
    String? gameName,
    String? hostName,
    String? hostAvatar,
    String? thumbnailUrl,
    String? status,
    int? viewerCount,
    int? likesCount,
    DateTime? startedAt,
    DateTime? endedAt,
  }) {
    return LiveStreamModel(
      id: id ?? this.id,
      hostId: hostId ?? this.hostId,
      roomName: roomName ?? this.roomName,
      title: title ?? this.title,
      gameName: gameName ?? this.gameName,
      hostName: hostName ?? this.hostName,
      hostAvatar: hostAvatar ?? this.hostAvatar,
      thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
      status: status ?? this.status,
      viewerCount: viewerCount ?? this.viewerCount,
      likesCount: likesCount ?? this.likesCount,
      startedAt: startedAt ?? this.startedAt,
      endedAt: endedAt ?? this.endedAt,
    );
  }
}

class StreamMessageModel {
  final String id;
  final String streamId;
  final String senderId;
  final String senderName;
  final String senderAvatar;
  final String message;
  final String messageType; // 'chat' | 'reaction' | 'join' | 'system'
  final DateTime createdAt;

  const StreamMessageModel({
    required this.id,
    required this.streamId,
    required this.senderId,
    this.senderName = 'Gamer',
    this.senderAvatar = '',
    required this.message,
    this.messageType = 'chat',
    required this.createdAt,
  });

  bool get isReaction => messageType == 'reaction';
  bool get isJoinNotice => messageType == 'join';
  bool get isSystemNotice => messageType == 'system';

  factory StreamMessageModel.fromMap(
    Map<String, dynamic> map, {
    Map<String, dynamic>? senderProfile,
  }) {
    final String rawName = (map['sender_name'] ??
            map['sender_username'] ??
            senderProfile?['username'] ??
            senderProfile?['display_name'] ??
            'Gamer')
        .toString()
        .trim();
    final String rawAvatar = (map['sender_avatar'] ??
            senderProfile?['avatar_url'] ??
            senderProfile?['photo_url'] ??
            '')
        .toString()
        .trim();

    return StreamMessageModel(
      id: (map['id'] ?? '').toString().trim(),
      streamId: (map['stream_id'] ?? '').toString().trim(),
      senderId: (map['sender_id'] ?? '').toString().trim(),
      senderName: rawName.isNotEmpty ? rawName : 'Gamer',
      senderAvatar: rawAvatar,
      message: (map['message'] ?? '').toString(),
      messageType: (map['message_type'] ?? 'chat').toString().trim(),
      createdAt: DateTime.tryParse((map['created_at'] ?? '').toString()) ??
          DateTime.now().toUtc(),
    );
  }
}

class StreamTokenCredentials {
  final String token;
  final String wsUrl;
  final String roomName;
  final String identity;
  final bool isHost;

  const StreamTokenCredentials({
    required this.token,
    required this.wsUrl,
    required this.roomName,
    required this.identity,
    required this.isHost,
  });
}
