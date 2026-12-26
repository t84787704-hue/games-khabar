/// Chat and Direct Message Models for 1-on-1 Gamer Messaging
///
/// NOTE: These models are PURE DATA classes.
/// Time should be injected by the repository/service layer.
/// Fallback time is applied ONLY when parsing legacy/incomplete data.

import 'dart:convert';

class ChatMessage {
  static const String _metaSuffixStart = '\u200B\u2063[[GM_META:';
  static const String _metaSuffixEnd = ']]\u2063\u200B';
  static const String deletedForEveryoneSentinel = '[[DELETED_FOR_EVERYONE]]';
  static const String deletedForEveryoneLabel = 'This message was deleted';
  static const String deletedForEveryonePreviewLabel = 'Message deleted';

  final String id;
  final String senderId;
  final String receiverId;
  final String conversationId;
  final String message;
  final String messageType;
  final DateTime createdAt;
  final bool isRead;
  final DateTime? seenAt;
  final String? imageUrl;
  final String? mediaUrl;
  final String? audioUrl;
  final int? audioDurationSec;

  /// Map of emoji -> list of userIds (or single userId) who reacted with that emoji,
  /// normalized here as `Map<String, List<String>>` (emoji -> list of userIds).
  final Map<String, List<String>> reactions;

  /// Reply metadata when this message is a reply to an earlier message.
  final String? replyToId;
  final String? replyToText;
  final String? replyToSenderId;
  final String? replyToSenderName;
  final String? replyToImageUrl;

  /// Group chat metadata (embedded seamlessly in [[GM_META:...]])
  final String? groupId;
  final String? groupMessageId;
  final String? senderName;
  final String? senderAvatar;
  final Map<String, dynamic>? groupSyncPayload;
  final bool isSystemMessage;
  final bool isDeletedForEveryone;
  final String? deletedBy;

  const ChatMessage({
    this.id = '',
    this.senderId = '',
    this.receiverId = '',
    this.conversationId = '',
    this.message = '',
    String? messageType,
    String? type,
    required this.createdAt,
    this.isRead = false,
    this.seenAt,
    this.imageUrl,
    this.mediaUrl,
    this.audioUrl,
    this.audioDurationSec,
    this.reactions = const {},
    this.replyToId,
    this.replyToText,
    this.replyToSenderId,
    this.replyToSenderName,
    this.replyToImageUrl,
    this.groupId,
    this.groupMessageId,
    this.senderName,
    this.senderAvatar,
    this.groupSyncPayload,
    this.isSystemMessage = false,
    this.isDeletedForEveryone = false,
    this.deletedBy,
  }) : messageType = isDeletedForEveryone
            ? 'deleted'
            : ((type != null && type != '')
                ? type
                : ((messageType != null && messageType != '')
                    ? messageType
                    : 'text'));

  String get text => message;
  String get content => message;
  String get type => messageType;
  DateTime get timestamp => createdAt;
  DateTime get time => createdAt;
  bool get isSeen => isRead || seenAt != null;
  int get audioDurationSeconds => audioDurationSec ?? 0;

  bool get isGroupMessage =>
      (groupId != null && groupId!.trim().isNotEmpty) ||
      (groupSyncPayload != null && groupSyncPayload!.isNotEmpty);

  bool get isSilentGroupSync =>
      groupSyncPayload != null &&
      groupSyncPayload!.isNotEmpty &&
      message.trim() == '[[DM_GROUP_SYNC]]';

  bool get isReply =>
      !isDeletedForEveryone &&
      ((replyToId != null && replyToId!.trim().isNotEmpty) ||
          (replyToText != null && replyToText!.trim().isNotEmpty) ||
          (replyToImageUrl != null && replyToImageUrl!.trim().isNotEmpty));

  bool get hasReactions =>
      !isDeletedForEveryone &&
      reactions.entries
          .any((entry) => entry.key.trim().isNotEmpty && entry.value.isNotEmpty);

  /// Resolves the image URL for an image message whether stored in `image_url`, `media_url`,
  /// or directly in `message` when `message_type == 'image'`.
  String get resolvedImageUrl {
    if (isDeletedForEveryone) return '';
    if (messageType.toLowerCase() == 'audio') return '';
    final img = (imageUrl ?? '').trim();
    if (img.isNotEmpty && img.toLowerCase() != 'null') return img;
    final media = (mediaUrl ?? '').trim();
    if (media.isNotEmpty &&
        media.toLowerCase() != 'null' &&
        !_looksLikeAudioUrl(media)) {
      return media;
    }
    final msg = message.trim();
    if (_looksLikeImageUrl(msg)) return msg;
    return '';
  }

  bool get hasImage => !isDeletedForEveryone && resolvedImageUrl.isNotEmpty;

  /// Resolves the audio URL for a voice message whether stored in `audio_url`, `media_url`,
  /// or directly in `message` when `type == 'audio'` / `message_type == 'audio'`.
  String get resolvedAudioUrl {
    if (isDeletedForEveryone) return '';
    final aud = (audioUrl ?? '').trim();
    if (aud.isNotEmpty && aud.toLowerCase() != 'null') return aud;
    final media = (mediaUrl ?? '').trim();
    if (media.isNotEmpty &&
        media.toLowerCase() != 'null' &&
        (messageType.toLowerCase() == 'audio' || _looksLikeAudioUrl(media))) {
      return media;
    }
    final msg = message.trim();
    if ((messageType.toLowerCase() == 'audio' &&
            !msg.contains(RegExp(r'\s')) &&
            (msg.startsWith('http://') || msg.startsWith('https://'))) ||
        _looksLikeAudioUrl(msg)) {
      return msg;
    }
    return '';
  }

  bool get hasAudio =>
      !isDeletedForEveryone &&
      (resolvedAudioUrl.isNotEmpty || messageType.toLowerCase() == 'audio');
  bool get isAudio => hasAudio;
  bool get isVoiceMessage => hasAudio;

  /// Returns a clean user-facing caption for this message (excluding raw standalone media URLs).
  String get cleanDisplayCaption {
    if (isDeletedForEveryone || hasAudio) return '';
    final trimmed = message.trim();
    if (trimmed.isEmpty) return '';
    final imgUrl = resolvedImageUrl;
    if (imgUrl.isNotEmpty && trimmed == imgUrl) return '';
    if (hasImage && looksLikeStandaloneMediaUrl(trimmed)) return '';
    return trimmed;
  }

  /// Canonical conversation/group preview string that never leaks raw storage URLs or deleted links.
  String toPreviewText() {
    if (isSilentGroupSync) return '';
    if (isDeletedForEveryone) return '🚫 $deletedForEveryonePreviewLabel';
    if (hasAudio) return '🎤 Voice message';
    if (hasImage || messageType.toLowerCase() == 'image') {
      final caption = cleanDisplayCaption;
      if (caption.isEmpty || caption == '📷 Photo') return '📷 Photo';
      return '📷 $caption';
    }
    final trimmed = message.trim();
    if (trimmed.isEmpty) return '';
    if (looksLikeStandaloneImageUrl(trimmed)) return '📷 Photo';
    if (looksLikeStandaloneAudioUrl(trimmed)) return '🎤 Voice message';
    return trimmed;
  }

  /// Formats `audioDurationSec` as `M:SS` (e.g. `0:09` or `1:24`).
  String get formattedAudioDuration {
    final totalSeconds = (audioDurationSec ?? 0) < 0 ? 0 : (audioDurationSec ?? 0);
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  static bool looksLikeStandaloneImageUrl(String value) =>
      _looksLikeImageUrl(value);

  static bool looksLikeStandaloneAudioUrl(String value) =>
      _looksLikeAudioUrl(value);

  static bool looksLikeStandaloneMediaUrl(String value) =>
      _looksLikeImageUrl(value) || _looksLikeAudioUrl(value);

  static bool _looksLikeImageUrl(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return false;
    final lower = trimmed.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return false;
    }
    if (_looksLikeAudioUrl(lower)) return false;
    if (lower.contains('/storage/v1/object/public/') ||
        lower.contains('/chat_images/') ||
        lower.contains('.r2.dev/posts/') ||
        lower.contains('.r2.dev/chat') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif') ||
        RegExp(r'\.(jpg|jpeg|png|webp|gif)(\?.*)?$', caseSensitive: false)
            .hasMatch(lower)) {
      return true;
    }
    return false;
  }

  static bool _looksLikeAudioUrl(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return false;
    final lower = trimmed.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return false;
    }
    if (lower.contains('/voice-messages/') ||
        lower.contains('/voice_messages/') ||
        lower.contains('/chat_audio/') ||
        lower.endsWith('.m4a') ||
        lower.endsWith('.aac') ||
        lower.endsWith('.mp3') ||
        lower.endsWith('.wav') ||
        lower.endsWith('.ogg') ||
        lower.endsWith('.oga') ||
        lower.endsWith('.opus') ||
        lower.endsWith('.webm') ||
        RegExp(r'\.(m4a|aac|mp3|wav|ogg|oga|opus|webm)(\?.*)?$',
                caseSensitive: false)
            .hasMatch(lower)) {
      return true;
    }
    return false;
  }

  /// Strips any embedded metadata suffix from a raw database message string and returns
  /// `{ 'cleanMessage': String, 'meta': Map<String, dynamic>? }`.
  static Map<String, dynamic> decodeEmbeddedMetadata(String rawMessage) {
    final startIdx = rawMessage.indexOf(_metaSuffixStart);
    if (startIdx == -1) {
      return {'cleanMessage': rawMessage, 'meta': null};
    }
    final endIdx = rawMessage.indexOf(_metaSuffixEnd, startIdx);
    if (endIdx == -1) {
      return {'cleanMessage': rawMessage, 'meta': null};
    }
    final cleanText = rawMessage.substring(0, startIdx);
    final b64Payload = rawMessage.substring(
      startIdx + _metaSuffixStart.length,
      endIdx,
    );
    try {
      final jsonStr = utf8.decode(base64Decode(b64Payload));
      final decoded = jsonDecode(jsonStr);
      if (decoded is Map) {
        return {
          'cleanMessage': cleanText,
          'meta': Map<String, dynamic>.from(decoded),
        };
      }
    } catch (_) {}
    return {'cleanMessage': cleanText, 'meta': null};
  }

  /// Encodes reply/reaction/image/audio/group metadata into a compact suffix appended to `cleanMessage`
  /// so databases without dedicated `reactions`, `reply_to_*`, or `audio_*` columns still persist them.
  static String encodeMessageWithMetadata({
    required String cleanMessage,
    String? messageType,
    String? imageUrl,
    String? audioUrl,
    int? audioDurationSec,
    Map<String, List<String>>? reactions,
    String? replyToId,
    String? replyToText,
    String? replyToSenderId,
    String? replyToSenderName,
    String? replyToImageUrl,
    String? groupId,
    String? groupName,
    String? groupMessageId,
    String? senderName,
    String? senderAvatar,
    Map<String, dynamic>? groupSyncPayload,
    bool isSystemMessage = false,
    bool isDeletedForEveryone = false,
    String? deletedBy,
  }) {
    final meta = <String, dynamic>{};
    if (isDeletedForEveryone) {
      meta['type'] = 'deleted';
      meta['del_all'] = true;
      if (deletedBy != null && deletedBy.trim().isNotEmpty) {
        meta['del_by'] = deletedBy.trim();
      }
      if (groupId != null && groupId.trim().isNotEmpty) {
        meta['grp_id'] = groupId.trim();
      }
      if (groupName != null && groupName.trim().isNotEmpty) {
        meta['grp_name'] = groupName.trim();
      }
      if (groupMessageId != null && groupMessageId.trim().isNotEmpty) {
        meta['grp_msg_id'] = groupMessageId.trim();
      }
      if (senderName != null && senderName.trim().isNotEmpty) {
        meta['s_name'] = senderName.trim();
      }
      if (senderAvatar != null && senderAvatar.trim().isNotEmpty) {
        meta['s_avt'] = senderAvatar.trim();
      }
      try {
        final b64 = base64Encode(utf8.encode(jsonEncode(meta)));
        return '$deletedForEveryoneSentinel$_metaSuffixStart$b64$_metaSuffixEnd';
      } catch (_) {
        return deletedForEveryoneSentinel;
      }
    }

    if (messageType != null &&
        messageType.trim().isNotEmpty &&
        messageType.trim().toLowerCase() != 'text') {
      meta['type'] = messageType.trim().toLowerCase();
    }
    if (imageUrl != null && imageUrl.trim().isNotEmpty) {
      meta['img'] = imageUrl.trim();
    }
    if (audioUrl != null && audioUrl.trim().isNotEmpty) {
      meta['aud'] = audioUrl.trim();
    }
    if (audioDurationSec != null && audioDurationSec >= 0) {
      meta['aud_dur'] = audioDurationSec;
    }
    if (replyToId != null && replyToId.trim().isNotEmpty) {
      meta['r_id'] = replyToId.trim();
    }
    if (replyToText != null && replyToText.trim().isNotEmpty) {
      meta['r_txt'] = replyToText.trim();
    }
    if (replyToSenderId != null && replyToSenderId.trim().isNotEmpty) {
      meta['r_sid'] = replyToSenderId.trim();
    }
    if (replyToSenderName != null && replyToSenderName.trim().isNotEmpty) {
      meta['r_sname'] = replyToSenderName.trim();
    }
    if (replyToImageUrl != null && replyToImageUrl.trim().isNotEmpty) {
      meta['r_img'] = replyToImageUrl.trim();
    }
    if (groupId != null && groupId.trim().isNotEmpty) {
      meta['grp_id'] = groupId.trim();
    }
    if (groupName != null && groupName.trim().isNotEmpty) {
      meta['grp_name'] = groupName.trim();
    }
    if (groupMessageId != null && groupMessageId.trim().isNotEmpty) {
      meta['grp_msg_id'] = groupMessageId.trim();
    }
    if (senderName != null && senderName.trim().isNotEmpty) {
      meta['s_name'] = senderName.trim();
    }
    if (senderAvatar != null && senderAvatar.trim().isNotEmpty) {
      meta['s_avt'] = senderAvatar.trim();
    }
    if (groupSyncPayload != null && groupSyncPayload.isNotEmpty) {
      meta['grp_sync'] = groupSyncPayload;
    }
    if (isSystemMessage) {
      meta['sys'] = true;
    }
    if (reactions != null && reactions.isNotEmpty) {
      final cleanReactions = <String, List<String>>{};
      reactions.forEach((emoji, users) {
        if (emoji.trim().isNotEmpty && users.isNotEmpty) {
          cleanReactions[emoji.trim()] = users;
        }
      });
      if (cleanReactions.isNotEmpty) {
        meta['rx'] = cleanReactions;
      }
    }

    if (meta.isEmpty) return cleanMessage;
    try {
      final b64 = base64Encode(utf8.encode(jsonEncode(meta)));
      return '$cleanMessage$_metaSuffixStart$b64$_metaSuffixEnd';
    } catch (_) {
      return cleanMessage;
    }
  }

  static Map<String, List<String>> parseReactionsMap(dynamic raw) {
    final result = <String, List<String>>{};
    if (raw == null) return result;
    dynamic parsed = raw;
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        parsed = jsonDecode(raw);
      } catch (_) {
        return result;
      }
    }
    if (parsed is Map) {
      parsed.forEach((key, value) {
        final k = key.toString().trim();
        if (k.isEmpty) return;
        if (value is List) {
          // Format: { "👍": ["userId1", "userId2"] }
          final users = value
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toSet()
              .toList();
          if (users.isNotEmpty) {
            result[k] = users;
          }
        } else if (value is String && value.trim().isNotEmpty) {
          // Format: { "userId1": "👍" } or { "👍": "userId1" }
          final v = value.trim();
          // Check if key looks like an emoji (short length <= 8 and non-ASCII) vs userId
          final isKeyEmoji = k.runes.length <= 4 && k.codeUnits.any((c) => c > 127);
          if (isKeyEmoji) {
            result.putIfAbsent(k, () => []).add(v);
          } else {
            result.putIfAbsent(v, () => []).add(k);
          }
        }
      });
    }
    return result;
  }

  factory ChatMessage.fromMap(Map<String, dynamic> map) {
    final rawField = map['message']?.toString() ??
        map['text']?.toString() ??
        map['content']?.toString() ??
        '';
    final decodedPayload = decodeEmbeddedMetadata(rawField);
    final String rawMsg = decodedPayload['cleanMessage'] as String;
    final Map<String, dynamic>? embeddedMeta =
        decodedPayload['meta'] as Map<String, dynamic>?;

    final rawType = (map['type'] ??
            map['message_type'] ??
            map['messageType'] ??
            embeddedMeta?['type'] ??
            '')
        .toString()
        .trim()
        .toLowerCase();

    String? audUrl = map['audio_url']?.toString() ??
        map['audioUrl']?.toString() ??
        embeddedMeta?['aud']?.toString();
    String? imgUrl = map['image_url']?.toString() ??
        map['imageUrl']?.toString() ??
        embeddedMeta?['img']?.toString();
    String? medUrl = map['media_url']?.toString() ?? map['mediaUrl']?.toString();

    if (audUrl == null || audUrl.trim().isEmpty || audUrl == 'null') {
      if ((rawType == 'audio' &&
              (rawMsg.trim().startsWith('http://') ||
                  rawMsg.trim().startsWith('https://'))) ||
          _looksLikeAudioUrl(rawMsg)) {
        audUrl = rawMsg.trim();
      } else if (medUrl != null &&
          medUrl.trim().isNotEmpty &&
          medUrl != 'null' &&
          (rawType == 'audio' || _looksLikeAudioUrl(medUrl))) {
        audUrl = medUrl.trim();
      }
    }

    final rawAudioDur = map['audio_duration_sec'] ??
        map['audioDurationSec'] ??
        map['audio_duration'] ??
        map['audioDuration'] ??
        map['duration_sec'] ??
        embeddedMeta?['aud_dur'];
    int? parsedAudioDurationSec;
    if (rawAudioDur is num) {
      parsedAudioDurationSec = rawAudioDur.toInt();
    } else if (rawAudioDur != null) {
      parsedAudioDurationSec = int.tryParse(rawAudioDur.toString().trim());
    }

    final bool hasResolvedAudio =
        (audUrl != null && audUrl != 'null' && audUrl.trim().isNotEmpty) ||
            rawType == 'audio';

    if (parsedAudioDurationSec == null && hasResolvedAudio) {
      final durMatch = RegExp(r'\((\d+):(\d{2})\)').firstMatch(rawMsg);
      if (durMatch != null) {
        final mins = int.tryParse(durMatch.group(1) ?? '0') ?? 0;
        final secs = int.tryParse(durMatch.group(2) ?? '0') ?? 0;
        parsedAudioDurationSec = (mins * 60) + secs;
      }
    }

    if (!hasResolvedAudio &&
        (imgUrl == null || imgUrl.trim().isEmpty || imgUrl == 'null') &&
        (medUrl == null || medUrl.trim().isEmpty || medUrl == 'null')) {
      if ((rawType == 'image' &&
              (rawMsg.trim().startsWith('http://') ||
                  rawMsg.trim().startsWith('https://'))) ||
          _looksLikeImageUrl(rawMsg)) {
        imgUrl = rawMsg.trim();
      }
    }

    final bool hasResolvedImage = !hasResolvedAudio &&
        ((imgUrl != null && imgUrl != 'null' && imgUrl.trim().isNotEmpty) ||
            rawType == 'image');

    final String effectiveMessageType = hasResolvedAudio
        ? 'audio'
        : (hasResolvedImage
            ? 'image'
            : (rawType.isNotEmpty ? rawType : 'text'));

    // Parse reactions from native `reactions` column or embedded metadata
    Map<String, List<String>> parsedReactions = parseReactionsMap(map['reactions']);
    if (parsedReactions.isEmpty && embeddedMeta != null && embeddedMeta['rx'] != null) {
      parsedReactions = parseReactionsMap(embeddedMeta['rx']);
    }

    // Parse reply reference from native columns or embedded metadata
    final String? replyId = (map['reply_to_id'] ??
            map['replyToId'] ??
            map['reply_to_message_id'] ??
            embeddedMeta?['r_id'])
        ?.toString();
    final String? replyText = (map['reply_to_text'] ??
            map['replyToText'] ??
            map['reply_to_message'] ??
            embeddedMeta?['r_txt'])
        ?.toString();
    final String? replySenderId = (map['reply_to_sender_id'] ??
            map['replyToSenderId'] ??
            embeddedMeta?['r_sid'])
        ?.toString();
    final String? replySenderName = (map['reply_to_sender_name'] ??
            map['replyToSenderName'] ??
            embeddedMeta?['r_sname'])
        ?.toString();
    final String? replyImage = (map['reply_to_image_url'] ??
            map['replyToImageUrl'] ??
            embeddedMeta?['r_img'])
        ?.toString();

    final String? parsedGroupId = (map['group_id'] ??
            map['groupId'] ??
            embeddedMeta?['grp_id'])
        ?.toString();
    final String? parsedGroupMsgId = (map['group_message_id'] ??
            map['groupMessageId'] ??
            embeddedMeta?['grp_msg_id'])
        ?.toString();
    final String? parsedSenderName = (map['sender_name'] ??
            map['senderName'] ??
            embeddedMeta?['s_name'])
        ?.toString();
    final String? parsedSenderAvatar = (map['sender_avatar'] ??
            map['senderAvatar'] ??
            embeddedMeta?['s_avt'])
        ?.toString();
    final dynamic rawGroupSync =
        map['group_sync'] ?? map['groupSyncPayload'] ?? embeddedMeta?['grp_sync'];
    final Map<String, dynamic>? parsedGroupSync = rawGroupSync is Map
        ? Map<String, dynamic>.from(rawGroupSync)
        : null;
    final bool parsedIsSystemMsg =
        map['is_system'] == true ||
        map['isSystemMessage'] == true ||
        embeddedMeta?['sys'] == true;
    final bool parsedDeletedForEveryone =
        map['is_deleted'] == true ||
        map['isDeleted'] == true ||
        map['deleted_for_everyone'] == true ||
        map['deletedForEveryone'] == true ||
        (map['deleted_at'] != null &&
            map['deleted_at'].toString().trim().isNotEmpty &&
            map['deleted_at'].toString().trim().toLowerCase() != 'null') ||
        (map['deletedAt'] != null &&
            map['deletedAt'].toString().trim().isNotEmpty &&
            map['deletedAt'].toString().trim().toLowerCase() != 'null') ||
        embeddedMeta?['del_all'] == true ||
        rawType == 'deleted' ||
        rawMsg.trim() == deletedForEveryoneSentinel;
    final String? parsedDeletedBy = (map['deleted_by'] ??
            map['deletedBy'] ??
            embeddedMeta?['del_by'])
        ?.toString();

    final rawSeenAt = map['seen_at'] ??
        map['seenAt'] ??
        map['read_at'] ??
        map['readAt'] ??
        embeddedMeta?['seen_at'];
    final DateTime? parsedSeenAt =
        (rawSeenAt != null && rawSeenAt.toString().trim().isNotEmpty && rawSeenAt.toString() != 'null')
            ? _parseDate(rawSeenAt)
            : null;
    final bool parsedIsRead = map['is_read'] == true ||
        map['isRead'] == true ||
        parsedSeenAt != null;

    return ChatMessage(
      id: map['id']?.toString() ?? '',
      senderId: map['sender_id']?.toString() ??
          map['senderId']?.toString() ??
          '',
      receiverId: map['receiver_id']?.toString() ??
          map['receiverId']?.toString() ??
          '',
      conversationId: map['conversation_id']?.toString() ??
          map['conversationId']?.toString() ??
          '',
      message: parsedDeletedForEveryone ? '' : rawMsg,
      messageType: parsedDeletedForEveryone ? 'deleted' : effectiveMessageType,
      createdAt: _parseDate(
        map['created_at'] ?? map['createdAt'] ?? map['timestamp'],
      ),
      isRead: parsedIsRead,
      seenAt: parsedSeenAt,
      imageUrl: !parsedDeletedForEveryone &&
              imgUrl != null &&
              imgUrl != 'null' &&
              imgUrl.trim().isNotEmpty
          ? imgUrl.trim()
          : null,
      mediaUrl: !parsedDeletedForEveryone &&
              medUrl != null &&
              medUrl != 'null' &&
              medUrl.trim().isNotEmpty
          ? medUrl.trim()
          : null,
      audioUrl: !parsedDeletedForEveryone &&
              audUrl != null &&
              audUrl != 'null' &&
              audUrl.trim().isNotEmpty
          ? audUrl.trim()
          : null,
      audioDurationSec: parsedDeletedForEveryone ? null : parsedAudioDurationSec,
      reactions: parsedDeletedForEveryone ? const {} : parsedReactions,
      replyToId: !parsedDeletedForEveryone &&
              replyId != null &&
              replyId != 'null' &&
              replyId.trim().isNotEmpty
          ? replyId.trim()
          : null,
      replyToText: !parsedDeletedForEveryone &&
              replyText != null &&
              replyText != 'null' &&
              replyText.trim().isNotEmpty
          ? replyText.trim()
          : null,
      replyToSenderId: !parsedDeletedForEveryone &&
              replySenderId != null &&
              replySenderId != 'null' &&
              replySenderId.trim().isNotEmpty
          ? replySenderId.trim()
          : null,
      replyToSenderName: !parsedDeletedForEveryone &&
              replySenderName != null &&
              replySenderName != 'null' &&
              replySenderName.trim().isNotEmpty
          ? replySenderName.trim()
          : null,
      replyToImageUrl: !parsedDeletedForEveryone &&
              replyImage != null &&
              replyImage != 'null' &&
              replyImage.trim().isNotEmpty
          ? replyImage.trim()
          : null,
      groupId: (parsedGroupId != null &&
              parsedGroupId != 'null' &&
              parsedGroupId.trim().isNotEmpty)
          ? parsedGroupId.trim()
          : null,
      groupMessageId: (parsedGroupMsgId != null &&
              parsedGroupMsgId != 'null' &&
              parsedGroupMsgId.trim().isNotEmpty)
          ? parsedGroupMsgId.trim()
          : null,
      senderName: (parsedSenderName != null &&
              parsedSenderName != 'null' &&
              parsedSenderName.trim().isNotEmpty)
          ? parsedSenderName.trim()
          : null,
      senderAvatar: (parsedSenderAvatar != null &&
              parsedSenderAvatar != 'null' &&
              parsedSenderAvatar.trim().isNotEmpty)
          ? parsedSenderAvatar.trim()
          : null,
      groupSyncPayload: parsedGroupSync,
      isSystemMessage: parsedIsSystemMsg,
      isDeletedForEveryone: parsedDeletedForEveryone,
      deletedBy: (parsedDeletedBy != null &&
              parsedDeletedBy != 'null' &&
              parsedDeletedBy.trim().isNotEmpty)
          ? parsedDeletedBy.trim()
          : null,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      if (id.isNotEmpty) 'id': id,
      'sender_id': senderId,
      'senderId': senderId,
      'receiver_id': receiverId,
      'receiverId': receiverId,
      if (conversationId.isNotEmpty) 'conversation_id': conversationId,
      'message': message,
      'text': message,
      'type': messageType,
      'message_type': messageType,
      'created_at': createdAt.toUtc().toIso8601String(),
      'timestamp': createdAt.toUtc().toIso8601String(),
      'is_read': isRead,
      'isRead': isRead,
      if (seenAt != null) 'seen_at': seenAt!.toUtc().toIso8601String(),
      if (imageUrl != null && !isDeletedForEveryone) 'image_url': imageUrl,
      if (mediaUrl != null && !isDeletedForEveryone) 'media_url': mediaUrl,
      if (audioUrl != null && !isDeletedForEveryone) 'audio_url': audioUrl,
      if (audioDurationSec != null && !isDeletedForEveryone)
        'audio_duration_sec': audioDurationSec,
      if (reactions.isNotEmpty && !isDeletedForEveryone) 'reactions': reactions,
      if (replyToId != null && !isDeletedForEveryone) 'reply_to_id': replyToId,
      if (replyToText != null && !isDeletedForEveryone)
        'reply_to_text': replyToText,
      if (replyToSenderId != null && !isDeletedForEveryone)
        'reply_to_sender_id': replyToSenderId,
      if (replyToSenderName != null && !isDeletedForEveryone)
        'reply_to_sender_name': replyToSenderName,
      if (replyToImageUrl != null && !isDeletedForEveryone)
        'reply_to_image_url': replyToImageUrl,
      if (groupId != null) 'group_id': groupId,
      if (groupMessageId != null) 'group_message_id': groupMessageId,
      if (senderName != null) 'sender_name': senderName,
      if (senderAvatar != null) 'sender_avatar': senderAvatar,
      if (groupSyncPayload != null) 'group_sync': groupSyncPayload,
      if (isSystemMessage) 'is_system': true,
      if (isDeletedForEveryone) 'is_deleted': true,
      if (isDeletedForEveryone) 'deleted_for_everyone': true,
      if (deletedBy != null) 'deleted_by': deletedBy,
    };
  }

  ChatMessage copyWith({
    String? id,
    String? senderId,
    String? receiverId,
    String? conversationId,
    String? message,
    String? messageType,
    String? type,
    DateTime? createdAt,
    bool? isRead,
    DateTime? seenAt,
    String? imageUrl,
    String? mediaUrl,
    String? audioUrl,
    int? audioDurationSec,
    Map<String, List<String>>? reactions,
    String? replyToId,
    String? replyToText,
    String? replyToSenderId,
    String? replyToSenderName,
    String? replyToImageUrl,
    String? groupId,
    String? groupMessageId,
    String? senderName,
    String? senderAvatar,
    Map<String, dynamic>? groupSyncPayload,
    bool? isSystemMessage,
    bool? isDeletedForEveryone,
    String? deletedBy,
  }) {
    final nextDeleted = isDeletedForEveryone ?? this.isDeletedForEveryone;
    return ChatMessage(
      id: id ?? this.id,
      senderId: senderId ?? this.senderId,
      receiverId: receiverId ?? this.receiverId,
      conversationId: conversationId ?? this.conversationId,
      message: nextDeleted ? '' : (message ?? this.message),
      messageType: nextDeleted ? 'deleted' : (type ?? messageType ?? this.messageType),
      createdAt: createdAt ?? this.createdAt,
      isRead: isRead ?? this.isRead,
      seenAt: seenAt ?? this.seenAt,
      imageUrl: nextDeleted ? null : (imageUrl ?? this.imageUrl),
      mediaUrl: nextDeleted ? null : (mediaUrl ?? this.mediaUrl),
      audioUrl: nextDeleted ? null : (audioUrl ?? this.audioUrl),
      audioDurationSec:
          nextDeleted ? null : (audioDurationSec ?? this.audioDurationSec),
      reactions: nextDeleted ? const {} : (reactions ?? this.reactions),
      replyToId: nextDeleted ? null : (replyToId ?? this.replyToId),
      replyToText: nextDeleted ? null : (replyToText ?? this.replyToText),
      replyToSenderId:
          nextDeleted ? null : (replyToSenderId ?? this.replyToSenderId),
      replyToSenderName:
          nextDeleted ? null : (replyToSenderName ?? this.replyToSenderName),
      replyToImageUrl:
          nextDeleted ? null : (replyToImageUrl ?? this.replyToImageUrl),
      groupId: groupId ?? this.groupId,
      groupMessageId: groupMessageId ?? this.groupMessageId,
      senderName: senderName ?? this.senderName,
      senderAvatar: senderAvatar ?? this.senderAvatar,
      groupSyncPayload: groupSyncPayload ?? this.groupSyncPayload,
      isSystemMessage: isSystemMessage ?? this.isSystemMessage,
      isDeletedForEveryone: nextDeleted,
      deletedBy: deletedBy ?? this.deletedBy,
    );
  }
}

// ============================================================================

class ChatConversation implements Comparable<ChatConversation> {
  final String id;
  final String otherUserId;
  final String otherUserName;
  final String otherUsername;
  final String otherUserAvatar;
  final String otherUserGame;
  final String otherUserGameId;
  final String lastMessage;
  final String lastMessageType;
  final DateTime lastMessageAt;
  final int unreadCount;
  final bool isVerified;
  final bool isOnline;
  final DateTime? lastSeen;

  ChatConversation({
    this.id = '',
    this.otherUserId = '',
    this.otherUserName = '',
    this.otherUsername = '',
    String otherUserAvatar = '',
    String? otherUserPhoto,
    this.otherUserGame = '',
    this.otherUserGameId = '',
    this.lastMessage = '',
    this.lastMessageType = 'text',
    DateTime? lastMessageAt,
    DateTime? lastMessageTime,
    this.unreadCount = 0,
    this.isVerified = false,
    this.isOnline = false,
    this.lastSeen,
  })  : otherUserAvatar =
            (otherUserPhoto != null && otherUserPhoto.isNotEmpty)
                ? otherUserPhoto
                : otherUserAvatar,
        lastMessageAt = lastMessageTime ?? lastMessageAt ?? DateTime.now();

  String get conversationId => id;
  String get peerId => otherUserId;
  String get userId => otherUserId;
  String get peerName => otherUserName;
  String get username => otherUsername.isNotEmpty ? otherUsername : otherUserName;
  String get displayName => otherUserName;
  String get name => otherUserName;
  String get peerAvatar => otherUserAvatar;
  String get avatarUrl => otherUserAvatar;
  String get photoUrl => otherUserAvatar;
  String get otherUserPhoto => otherUserAvatar;
  DateTime get timestamp => lastMessageAt;
  DateTime get updatedAt => lastMessageAt;
  DateTime get createdAt => lastMessageAt;
  DateTime get lastMessageTime => lastMessageAt;

  factory ChatConversation.fromMap(Map<String, dynamic> map) {
    return ChatConversation(
      id: map['id']?.toString() ??
          map['conversation_id']?.toString() ??
          '',
      otherUserId: map['other_user_id']?.toString() ??
          map['otherUserId']?.toString() ??
          map['peer_id']?.toString() ??
          '',
      otherUserName: map['other_user_name']?.toString() ??
          map['otherUserName']?.toString() ??
          map['display_name']?.toString() ??
          map['username']?.toString() ??
          '',
      otherUsername: map['other_username']?.toString() ??
          map['username']?.toString() ??
          '',
      otherUserAvatar: map['other_user_avatar']?.toString() ??
          map['otherUserAvatar']?.toString() ??
          map['avatar_url']?.toString() ??
          '',
      otherUserGame: map['other_user_game']?.toString() ??
          map['game']?.toString() ??
          '',
      otherUserGameId: map['other_user_game_id']?.toString() ??
          map['game_id']?.toString() ??
          '',
      lastMessage: map['last_message']?.toString() ??
          map['lastMessage']?.toString() ??
          '',
      lastMessageAt: _parseDate(
        map['last_message_at'] ??
            map['lastMessageAt'] ??
            map['updated_at'] ??
            map['timestamp'],
      ),
      unreadCount: (map['unread_count'] is num)
          ? (map['unread_count'] as num).toInt()
          : (map['unreadCount'] is num)
              ? (map['unreadCount'] as num).toInt()
              : 0,
      isOnline: map['is_online'] == true || map['isOnline'] == true,
      lastSeen: map['last_seen'] != null ? _parseDate(map['last_seen']) : null,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      if (id.isNotEmpty) 'id': id,
      'other_user_id': otherUserId,
      'otherUserId': otherUserId,
      'other_user_name': otherUserName,
      'otherUserName': otherUserName,
      'other_username': otherUsername,
      'other_user_avatar': otherUserAvatar,
      'otherUserAvatar': otherUserAvatar,
      'other_user_game': otherUserGame,
      'other_user_game_id': otherUserGameId,
      'last_message': lastMessage,
      'lastMessage': lastMessage,
      'last_message_at': lastMessageAt.toUtc().toIso8601String(),
      'lastMessageAt': lastMessageAt.toUtc().toIso8601String(),
      'unread_count': unreadCount,
      'unreadCount': unreadCount,
      'is_online': isOnline,
      if (lastSeen != null) 'last_seen': lastSeen!.toUtc().toIso8601String(),
    };
  }

  @override
  int compareTo(ChatConversation other) {
    return other.lastMessageAt.compareTo(lastMessageAt);
  }
}

// ============================================================================
// PRIVATE HELPERS
// ============================================================================

DateTime _parseDate(dynamic val) {
  if (val == null) return DateTime.now();
  if (val is DateTime) return val.toLocal();
  if (val is String) {
    final str = val.trim();
    if (str.isEmpty) return DateTime.now();
    final hasTz = str.endsWith('Z') ||
        str.endsWith('z') ||
        RegExp(r'[+-]\d{2}(:?\d{2})?$').hasMatch(str);
    final normalized = hasTz ? str : '${str.replaceFirst(' ', 'T')}Z';
    return (DateTime.tryParse(normalized) ?? DateTime.tryParse(str) ?? DateTime.now()).toLocal();
  }
  if (val is int) return DateTime.fromMillisecondsSinceEpoch(val).toLocal();
  try {
    final result = (val as dynamic).toDate();
    if (result is DateTime) return result.toLocal();
    return DateTime.now();
  } catch (_) {
    return DateTime.now();
  }
}