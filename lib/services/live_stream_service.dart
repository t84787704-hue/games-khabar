// ============================================================================
// LIVE STREAM SERVICE
// File: lib/services/live_stream_service.dart
//
// Coordinates:
//   1. Supabase Edge Function `create-stream-token` invocation for secure
//      LiveKit JWT room tokens over HTTPS / WSS (no streaming secrets in app).
//   2. `public.live_streams` CRUD & real-time active streams discovery.
//   3. `public.stream_messages` real-time scrolling live chat & floating heart
//      reactions.
//   4. Automatic FCM push notification dispatch to followers ("Squad") &
//      allies ("Allies") via `NotificationService` & `send-push-notification`
//      when a host goes live.
// ============================================================================

import 'dart:async';
import 'package:flutter/foundation.dart';
import '../models/live_stream_model.dart';
import 'gamer_auth_service.dart';
import 'notification_service.dart';
import 'supabase_service.dart';
import 'verification_service.dart';

class LiveStreamService {
  static final LiveStreamService _instance = LiveStreamService._internal();
  factory LiveStreamService() => _instance;
  LiveStreamService._internal();

  final Map<String, Map<String, dynamic>> _profileCache =
      <String, Map<String, dynamic>>{};

  final ValueNotifier<List<LiveStreamModel>> activeStreamsNotifier =
      ValueNotifier<List<LiveStreamModel>>(<LiveStreamModel>[]);

  /// Tracks the currently active stream ID (if hosting or watching) so it can
  /// be cleared immediately when a stream ends.
  String? activeStreamId;

  /// Tracks stream IDs that have been ended locally or observed with
  /// `status = 'ended'` so they never stay saved or reappear in the Live tab.
  final Set<String> _endedStreamIds = <String>{};

  bool isStreamEnded(String streamId) {
    final cleanId = streamId.trim();
    if (cleanId.isEmpty) return false;
    return _endedStreamIds.contains(cleanId);
  }

  /// Clears any cached `activeStreamId` for the current session.
  void clearActiveStreamState([String? streamId]) {
    final cleanId = (streamId ?? '').trim();
    if (cleanId.isEmpty || activeStreamId == cleanId) {
      activeStreamId = null;
    }
  }

  /// Immediately marks `streamId` as ended in local state and removes its card
  /// from `activeStreamsNotifier` so all Live tab listeners update synchronously.
  void markStreamEndedLocally(String streamId, {String? hostId}) {
    final cleanId = streamId.trim();
    final cleanHostId = (hostId ?? '').trim();
    if (cleanId.isNotEmpty) {
      _endedStreamIds.add(cleanId);
    }
    if (cleanId.isEmpty || activeStreamId == cleanId) {
      activeStreamId = null;
    }

    final updated = activeStreamsNotifier.value.where((s) {
      if (cleanId.isNotEmpty && s.id.trim() == cleanId) return false;
      if (cleanHostId.isNotEmpty && s.hostId.trim() == cleanHostId) return false;
      return s.isLive &&
          s.status.trim().toLowerCase() == 'live' &&
          !_endedStreamIds.contains(s.id.trim());
    }).toList();

    activeStreamsNotifier.value = sanitizeAndDeduplicateLiveStreams(updated);
  }

  /// Strictly filters for `status == 'live'` (excluding any ended stream IDs)
  /// and deduplicates by `stream.id`.
  List<LiveStreamModel> sanitizeAndDeduplicateLiveStreams(
    Iterable<LiveStreamModel> streams,
  ) {
    final Set<String> seenIds = <String>{};
    final List<LiveStreamModel> result = <LiveStreamModel>[];

    for (final s in streams) {
      final sid = s.id.trim();
      if (sid.isEmpty) continue;
      final normalizedStatus = s.status.trim().toLowerCase();
      if (normalizedStatus != 'live' || !s.isLive || s.endedAt != null) {
        _endedStreamIds.add(sid);
        if (activeStreamId == sid) {
          activeStreamId = null;
        }
        continue;
      }
      if (_endedStreamIds.contains(sid)) continue;
      if (seenIds.add(sid)) {
        result.add(s);
      }
    }

    result.sort((a, b) {
      final byViewers = b.viewerCount.compareTo(a.viewerCount);
      if (byViewers != 0) return byViewers;
      return b.startedAt.compareTo(a.startedAt);
    });

    return result;
  }

  static const List<String> streamGameCategories = <String>[
    'Free Fire',
    'PUBG Mobile',
    'VALORANT',
    'Call of Duty',
    'GTA VI',
    'Fortnite',
    'Minecraft',
    'Tekken 8',
    'Just Chatting',
  ];

  String get currentUserId {
    final authUid = SupabaseService.client.auth.currentUser?.id ??
        GamerAuthService().currentUid ??
        '';
    return authUid.trim();
  }

  String get currentUsername {
    final gamer = GamerAuthService().currentGamer;
    if (gamer != null && gamer.username.trim().isNotEmpty) {
      return gamer.username.trim();
    }
    final meta = SupabaseService.client.auth.currentUser?.userMetadata;
    final fromMeta = (meta?['username'] ?? meta?['display_name'] ?? '')
        .toString()
        .trim();
    if (fromMeta.isNotEmpty) return fromMeta;
    return 'Gamer';
  }

  String get currentUserAvatar {
    final gamer = GamerAuthService().currentGamer;
    if (gamer != null && gamer.photoUrl.trim().isNotEmpty) {
      return gamer.photoUrl.trim();
    }
    final meta = SupabaseService.client.auth.currentUser?.userMetadata;
    return (meta?['avatar_url'] ?? meta?['photo_url'] ?? '').toString().trim();
  }

  /// Cached check for whether the current logged-in user holds a Verified (Blue Tick) badge.
  bool get isCurrentUserVerifiedCached {
    final gamer = GamerAuthService().currentGamer;
    if (gamer != null) {
      if (gamer.isVerified ||
          gamer.isOwnerUser ||
          gamer.blueTickStatus.toLowerCase() == 'approved') {
        return true;
      }
    }
    return false;
  }

  /// Live + cached verification check to enforce that only Verified (Blue Tick)
  /// accounts can host/broadcast a live stream.
  Future<bool> checkCanCurrentUserGoLive() async {
    if (isCurrentUserVerifiedCached) return true;
    final uid = currentUserId;
    if (uid.isEmpty) return false;

    try {
      final isVerified = await VerificationService.isUserVerified(uid);
      if (isVerified) return true;
    } catch (_) {}

    try {
      final refreshed = await GamerAuthService().fetchUserProfile(uid);
      if (refreshed != null &&
          (refreshed.isVerified ||
              refreshed.isOwnerUser ||
              refreshed.blueTickStatus.toLowerCase() == 'approved')) {
        return true;
      }
    } catch (_) {}

    return false;
  }

  /// Ensures any WebSocket URL returned by the token Edge Function uses strict `wss://`.
  static String ensureSecureWssUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('wss://')) return trimmed;
    if (trimmed.startsWith('https://')) {
      return 'wss://${trimmed.substring('https://'.length)}';
    }
    if (trimmed.startsWith('ws://')) {
      return 'wss://${trimmed.substring('ws://'.length)}';
    }
    if (trimmed.startsWith('http://')) {
      return 'wss://${trimmed.substring('http://'.length)}';
    }
    return 'wss://$trimmed';
  }

  /// Calls the `create-stream-token` Supabase Edge Function to mint a signed
  /// LiveKit JWT room token using server-side environment secrets.
  Future<StreamTokenCredentials> fetchStreamToken({
    required String roomName,
    String? streamId,
    required bool isHost,
  }) async {
    final uid = currentUserId;
    if (uid.isEmpty) {
      throw Exception('Please log in to join or start a live stream.');
    }

    final response = await SupabaseService.client.functions
        .invoke(
          'create-stream-token',
          body: {
            'roomName': roomName.trim(),
            if (streamId != null && streamId.isNotEmpty) 'streamId': streamId,
            'isHost': isHost,
            'role': isHost ? 'host' : 'viewer',
            'participantName': currentUsername,
            'avatarUrl': currentUserAvatar,
          },
        )
        .timeout(const Duration(seconds: 12));

    final data = response.data;
    if (data is! Map) {
      throw Exception('Invalid response from create-stream-token function.');
    }

    if (data['success'] == false) {
      final errMsg = (data['error'] ?? 'Failed to generate live stream token.')
          .toString();
      throw Exception(errMsg);
    }

    final String token = (data['token'] ?? '').toString().trim();
    final String rawUrl =
        (data['wsUrl'] ?? data['url'] ?? '').toString().trim();
    final String secureWssUrl = ensureSecureWssUrl(rawUrl);

    if (token.isEmpty || secureWssUrl.isEmpty) {
      throw Exception(
        'LiveKit token or WSS URL was empty. Verify LIVEKIT_API_KEY, LIVEKIT_API_SECRET, and LIVEKIT_URL in Supabase secrets.',
      );
    }

    return StreamTokenCredentials(
      token: token,
      wsUrl: secureWssUrl,
      roomName: (data['roomName'] ?? roomName).toString().trim(),
      identity: (data['identity'] ?? uid).toString().trim(),
      isHost: isHost,
    );
  }

  /// Creates a new `live` row in `public.live_streams`, ends any stale active
  /// streams by the same host, and dispatches push notifications to followers/allies.
  /// Only Verified (Blue Tick) accounts are allowed to start a live broadcast.
  /// Initial `viewer_count` starts at `0` so only actual viewers (not the host) are counted.
  Future<LiveStreamModel> startLiveStream({
    required String title,
    String gameName = 'Free Fire',
    String? thumbnailUrl,
  }) async {
    final rawUid = currentUserId;
    if (rawUid.isEmpty) {
      throw Exception('You must be signed in to go live.');
    }

    final canBroadcast = await checkCanCurrentUserGoLive();
    if (!canBroadcast) {
      throw Exception(
        'Only Verified (Blue Tick) accounts can host a live stream.',
      );
    }

    final hostUuid = SupabaseService.toUuid(rawUid);
    final hostName = currentUsername;
    final hostAvatar = currentUserAvatar;
    final cleanTitle =
        title.trim().isNotEmpty ? title.trim() : '$hostName is Live!';
    final cleanGame =
        gameName.trim().isNotEmpty ? gameName.trim() : 'Free Fire';
    final nowUtc = DateTime.now().toUtc();
    final shortHost = hostUuid.replaceAll('-', '').substring(0, 8);
    final roomName = 'live_${shortHost}_${nowUtc.millisecondsSinceEpoch}';

    // 1. Clean up any lingering 'live' streams by this host in local state & DB
    for (final existing in activeStreamsNotifier.value) {
      if (existing.hostId == hostUuid || existing.hostId == rawUid) {
        _endedStreamIds.add(existing.id);
      }
    }
    activeStreamId = null;

    try {
      await SupabaseService.client
          .from('live_streams')
          .update({
            'status': 'ended',
            'ended_at': nowUtc.toIso8601String(),
          })
          .eq('host_id', hostUuid)
          .eq('status', 'live');
    } catch (_) {}

    // 2. Insert new live stream row (viewer_count initialized to 0 so host is not counted)
    Map<String, dynamic>? inserted;
    final fullPayload = <String, dynamic>{
      'host_id': hostUuid,
      'room_name': roomName,
      'title': cleanTitle,
      'game_name': cleanGame,
      'host_name': hostName,
      'host_avatar': hostAvatar,
      'thumbnail_url': (thumbnailUrl ?? hostAvatar).trim(),
      'status': 'live',
      'viewer_count': 0,
      'likes_count': 0,
      'started_at': nowUtc.toIso8601String(),
    };

    try {
      inserted = await SupabaseService.client
          .from('live_streams')
          .insert(fullPayload)
          .select()
          .maybeSingle();
    } catch (_) {
      final minimalPayload = <String, dynamic>{
        'host_id': hostUuid,
        'room_name': roomName,
        'title': cleanTitle,
        'thumbnail_url': (thumbnailUrl ?? hostAvatar).trim(),
        'status': 'live',
        'viewer_count': 0,
        'started_at': nowUtc.toIso8601String(),
      };
      inserted = await SupabaseService.client
          .from('live_streams')
          .insert(minimalPayload)
          .select()
          .maybeSingle();
    }

    final streamModel = LiveStreamModel.fromMap(
      inserted ??
          {
            ...fullPayload,
            'id': 'stream_${nowUtc.millisecondsSinceEpoch}',
          },
      hostProfile: {
        'username': hostName,
        'avatar_url': hostAvatar,
      },
    );

    _endedStreamIds.remove(streamModel.id);
    activeStreamId = streamModel.id;

    _profileCache[hostUuid] = {
      'id': hostUuid,
      'username': hostName,
      'avatar_url': hostAvatar,
    };

    // Immediately update local active streams list with the new live stream
    final nextList = <LiveStreamModel>[
      streamModel,
      ...activeStreamsNotifier.value.where(
        (s) => s.id != streamModel.id && s.hostId != hostUuid,
      ),
    ];
    activeStreamsNotifier.value = sanitizeAndDeduplicateLiveStreams(nextList);

    // 3. Fire-and-forget push notification fan-out to followers & allies
    unawaited(_notifyFollowersAndAlliesOfLiveStream(streamModel));

    // Refresh discovery cache from database
    unawaited(fetchActiveLiveStreams());

    return streamModel;
  }

  /// Marks a live stream as `'ended'` in `public.live_streams` and immediately
  /// purges it from `activeStreamsNotifier` and `activeStreamId`.
  /// Enforced by RLS (`auth.uid() = host_id`).
  Future<void> endLiveStream(String streamId) async {
    final cleanId = streamId.trim();
    final rawUid = currentUserId;
    final hostUuid = rawUid.isNotEmpty ? SupabaseService.toUuid(rawUid) : '';

    // 1. Synchronously remove from local state & activeStreamsNotifier so UI cards disappear immediately
    markStreamEndedLocally(
      cleanId,
      hostId: hostUuid.isNotEmpty ? hostUuid : null,
    );

    if (cleanId.isEmpty && hostUuid.isEmpty) return;
    final nowIso = DateTime.now().toUtc().toIso8601String();

    try {
      if (cleanId.isNotEmpty) {
        await SupabaseService.client
            .from('live_streams')
            .update({
              'status': 'ended',
              'ended_at': nowIso,
            })
            .eq('id', cleanId);
      }
      if (hostUuid.isNotEmpty) {
        await SupabaseService.client
            .from('live_streams')
            .update({
              'status': 'ended',
              'ended_at': nowIso,
            })
            .eq('host_id', hostUuid)
            .eq('status', 'live');
      }
    } catch (e) {
      debugPrint('[LiveStreamService] endLiveStream error: $e');
    } finally {
      markStreamEndedLocally(
        cleanId,
        hostId: hostUuid.isNotEmpty ? hostUuid : null,
      );
      unawaited(fetchActiveLiveStreams());
    }
  }

  /// Increments or decrements `viewer_count` for a stream when a viewer joins or leaves.
  Future<void> adjustViewerCount(String streamId, int delta) async {
    final cleanId = streamId.trim();
    if (cleanId.isEmpty || delta == 0) return;

    try {
      await SupabaseService.client.rpc(
        'adjust_live_stream_viewers',
        params: {
          'p_stream_id': cleanId,
          'p_delta': delta,
        },
      );
    } catch (_) {
      // Fallback if RPC is not yet installed
      try {
        final row = await SupabaseService.client
            .from('live_streams')
            .select('viewer_count')
            .eq('id', cleanId)
            .maybeSingle();
        if (row != null) {
          final current = (row['viewer_count'] as num?)?.toInt() ?? 0;
          final next = (current + delta) < 0 ? 0 : (current + delta);
          await SupabaseService.client
              .from('live_streams')
              .update({'viewer_count': next})
              .eq('id', cleanId);
        }
      } catch (_) {}
    }
  }

  /// Sends a floating heart reaction (`[HEART]` message + increments stream likes).
  Future<void> sendHeartReaction(String streamId) async {
    final cleanId = streamId.trim();
    final rawUid = currentUserId;
    if (cleanId.isEmpty || rawUid.isEmpty) return;

    try {
      await SupabaseService.client.rpc(
        'increment_live_stream_likes',
        params: {
          'p_stream_id': cleanId,
          'p_delta': 1,
        },
      );
    } catch (_) {}

    await sendStreamMessage(
      streamId: cleanId,
      message: '❤️',
      messageType: 'reaction',
    );
  }

  /// Announces when a viewer joins the live stream chat overlay.
  Future<void> sendViewerJoinedNotice(String streamId) async {
    try {
      await sendStreamMessage(
        streamId: streamId,
        message: 'joined the live stream 👋',
        messageType: 'join',
      );
    } catch (_) {}
  }

  /// Inserts a message into `public.stream_messages` for real-time live chat
  /// and returns the created `StreamMessageModel` so the caller can render it
  /// immediately without waiting for the realtime round-trip.
  Future<StreamMessageModel> sendStreamMessage({
    required String streamId,
    required String message,
    String messageType = 'chat',
  }) async {
    final cleanStreamId = streamId.trim();
    final cleanMsg = message.trim();
    final rawUid = currentUserId;
    if (cleanStreamId.isEmpty) {
      throw Exception('Live stream room is not ready yet.');
    }
    if (cleanMsg.isEmpty) {
      throw Exception('Please enter a message.');
    }
    if (rawUid.isEmpty) {
      throw Exception('Please sign in to chat in live streams.');
    }

    final senderUuid = SupabaseService.toUuid(rawUid);
    final senderName = currentUsername;
    final senderAvatar = currentUserAvatar;
    final nowUtc = DateTime.now().toUtc();
    final nowIso = nowUtc.toIso8601String();

    _profileCache[senderUuid] = {
      'id': senderUuid,
      'username': senderName,
      'avatar_url': senderAvatar,
    };

    Map<String, dynamic>? inserted;
    try {
      inserted = await SupabaseService.client
          .from('stream_messages')
          .insert({
            'stream_id': cleanStreamId,
            'sender_id': senderUuid,
            'sender_name': senderName,
            'sender_avatar': senderAvatar,
            'message': cleanMsg,
            'message_type': messageType,
            'created_at': nowIso,
          })
          .select()
          .maybeSingle();
    } catch (_) {
      // Minimal schema fallback if optional sender_name/message_type columns aren't migrated yet
      inserted = await SupabaseService.client
          .from('stream_messages')
          .insert({
            'stream_id': cleanStreamId,
            'sender_id': senderUuid,
            'message': messageType == 'reaction' ? '❤️' : cleanMsg,
            'created_at': nowIso,
          })
          .select()
          .maybeSingle();
    }

    final rowMap = <String, dynamic>{
      if (inserted != null) ...inserted,
      'id': (inserted?['id'] ?? 'msg_${nowUtc.microsecondsSinceEpoch}')
          .toString(),
      'stream_id': cleanStreamId,
      'sender_id': senderUuid,
      'sender_name':
          (inserted?['sender_name'] ?? senderName).toString().trim().isNotEmpty
              ? (inserted?['sender_name'] ?? senderName).toString().trim()
              : senderName,
      'sender_avatar': (inserted?['sender_avatar'] ?? senderAvatar)
          .toString()
          .trim(),
      'message': (inserted?['message'] ?? cleanMsg).toString(),
      'message_type':
          (inserted?['message_type'] ?? messageType).toString().trim(),
      'created_at': (inserted?['created_at'] ?? nowIso).toString(),
    };

    return StreamMessageModel.fromMap(
      rowMap,
      senderProfile: _profileCache[senderUuid],
    );
  }

  /// Fetches the most recent messages for `streamId` directly from
  /// `public.stream_messages` (sorted oldest -> newest for chat display).
  Future<List<StreamMessageModel>> fetchRecentStreamMessages(
    String streamId,
  ) async {
    final cleanId = streamId.trim();
    if (cleanId.isEmpty) return const <StreamMessageModel>[];

    try {
      final rows = await SupabaseService.client
          .from('stream_messages')
          .select()
          .eq('stream_id', cleanId)
          .order('created_at', ascending: false)
          .limit(120);

      return await _mapRawStreamMessageRows(
        List<Map<String, dynamic>>.from(rows),
      );
    } catch (e) {
      debugPrint('[LiveStreamService] fetchRecentStreamMessages error: $e');
      return const <StreamMessageModel>[];
    }
  }

  /// Fetches all currently active (`status = 'live'`) streams and enriches
  /// host usernames/avatars from `public.users`.
  Future<List<LiveStreamModel>> fetchActiveLiveStreams() async {
    try {
      final rows = await SupabaseService.client
          .from('live_streams')
          .select()
          .eq('status', 'live')
          .order('viewer_count', ascending: false)
          .order('started_at', ascending: false)
          .limit(30);

      final List<Map<String, dynamic>> rawList =
          List<Map<String, dynamic>>.from(rows).where((r) {
        final id = (r['id'] ?? '').toString().trim();
        final status = (r['status'] ?? '').toString().trim().toLowerCase();
        if (status != 'live' || r['ended_at'] != null) {
          if (id.isNotEmpty) _endedStreamIds.add(id);
          return false;
        }
        return id.isNotEmpty && !_endedStreamIds.contains(id);
      }).toList();

      await _hydrateProfilesForIds(
        rawList
            .map((r) => (r['host_id'] ?? '').toString().trim())
            .where((id) => id.isNotEmpty)
            .toSet(),
      );

      final models = rawList
          .map(
            (r) => LiveStreamModel.fromMap(
              r,
              hostProfile: _profileCache[(r['host_id'] ?? '').toString().trim()],
            ),
          )
          .toList();

      final sanitized = sanitizeAndDeduplicateLiveStreams(models);
      activeStreamsNotifier.value = sanitized;
      return sanitized;
    } catch (e) {
      debugPrint('[LiveStreamService] fetchActiveLiveStreams error: $e');
      final fallback =
          sanitizeAndDeduplicateLiveStreams(activeStreamsNotifier.value);
      activeStreamsNotifier.value = fallback;
      return fallback;
    }
  }

  /// Real-time stream of active live streams (`status == 'live'`).
  /// Combines immediate local updates from `activeStreamsNotifier` (so ending a
  /// stream removes its card on the very same frame) with unfiltered Supabase
  /// Realtime table events (so rows transitioning from `'live'` to `'ended'`
  /// are always received and purged immediately).
  Stream<List<LiveStreamModel>> watchActiveLiveStreams() {
    return Stream<List<LiveStreamModel>>.multi((controller) {
      void emitCurrentNotifierValue() {
        if (!controller.isClosed) {
          controller.add(
            sanitizeAndDeduplicateLiveStreams(activeStreamsNotifier.value),
          );
        }
      }

      // 1. Emit current sanitized state immediately
      emitCurrentNotifierValue();

      // 2. Listen for synchronous local state updates (e.g. endLiveStream)
      void notifierListener() {
        emitCurrentNotifierValue();
      }

      activeStreamsNotifier.addListener(notifierListener);

      // 3. Trigger a fresh database fetch to reconcile any missed changes
      unawaited(fetchActiveLiveStreams());

      // 4. Subscribe to public.live_streams without `.eq('status', 'live')` on the
      //    Realtime filter so UPDATE events changing status -> 'ended' are always delivered.
      final sub = SupabaseService.client
          .from('live_streams')
          .stream(primaryKey: ['id'])
          .order('started_at', ascending: false)
          .limit(60)
          .asyncMap((rows) async {
        final List<Map<String, dynamic>> liveRows = <Map<String, dynamic>>[];

        for (final raw in rows) {
          final r = Map<String, dynamic>.from(raw);
          final id = (r['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final status = (r['status'] ?? '').toString().trim().toLowerCase();
          final endedAt = r['ended_at'];
          if (status != 'live' || endedAt != null) {
            _endedStreamIds.add(id);
            if (activeStreamId == id) {
              activeStreamId = null;
            }
            continue;
          }
          if (_endedStreamIds.contains(id)) continue;
          liveRows.add(r);
        }

        final hostIds = liveRows
            .map((r) => (r['host_id'] ?? '').toString().trim())
            .where((id) => id.isNotEmpty)
            .toSet();
        await _hydrateProfilesForIds(hostIds);

        final models = liveRows
            .map(
              (r) => LiveStreamModel.fromMap(
                r,
                hostProfile:
                    _profileCache[(r['host_id'] ?? '').toString().trim()],
              ),
            )
            .toList();

        final sanitized = sanitizeAndDeduplicateLiveStreams(models);
        activeStreamsNotifier.value = sanitized;
        return sanitized;
      }).listen(
        (sanitized) {
          if (!controller.isClosed) {
            controller.add(sanitized);
          }
        },
        onError: (Object err) {
          debugPrint('[LiveStreamService] watchActiveLiveStreams error: $err');
        },
      );

      controller.onCancel = () {
        activeStreamsNotifier.removeListener(notifierListener);
        sub.cancel();
      };
    });
  }

  /// Real-time stream of a single `LiveStreamModel` so viewers automatically
  /// see viewer count changes and immediately transition to "Live Stream Ended"
  /// when `status` changes to `'ended'`.
  Stream<LiveStreamModel?> watchSingleLiveStream(String streamId) {
    final cleanId = streamId.trim();
    return SupabaseService.client
        .from('live_streams')
        .stream(primaryKey: ['id'])
        .eq('id', cleanId)
        .asyncMap((rows) async {
      if (rows.isEmpty) {
        markStreamEndedLocally(cleanId);
        return null;
      }
      final row = Map<String, dynamic>.from(rows.first);
      final hostId = (row['host_id'] ?? '').toString().trim();
      if (hostId.isNotEmpty && !_profileCache.containsKey(hostId)) {
        await _hydrateProfilesForIds({hostId});
      }
      final model = LiveStreamModel.fromMap(
        row,
        hostProfile: _profileCache[hostId],
      );
      if (!model.isLive ||
          model.status.trim().toLowerCase() != 'live' ||
          model.endedAt != null) {
        markStreamEndedLocally(cleanId);
      }
      return model;
    });
  }

  /// Real-time stream of `public.stream_messages` for a given `stream_id`.
  /// Queries newest 120 rows (`ascending: false`) so messages are never truncated
  /// past the 120th row, then sorts them chronologically (`oldest -> newest`) for display.
  Stream<List<StreamMessageModel>> watchStreamMessages(String streamId) {
    final cleanId = streamId.trim();
    return SupabaseService.client
        .from('stream_messages')
        .stream(primaryKey: ['id'])
        .eq('stream_id', cleanId)
        .order('created_at', ascending: false)
        .limit(120)
        .asyncMap((rows) async {
      final rawList = List<Map<String, dynamic>>.from(rows);
      return await _mapRawStreamMessageRows(rawList);
    });
  }

  Future<List<StreamMessageModel>> _mapRawStreamMessageRows(
    List<Map<String, dynamic>> rawList,
  ) async {
    final missingIds = rawList
        .where((r) => (r['sender_name'] ?? '').toString().trim().isEmpty)
        .map((r) => (r['sender_id'] ?? '').toString().trim())
        .where((id) => id.isNotEmpty && !_profileCache.containsKey(id))
        .toSet();

    if (missingIds.isNotEmpty) {
      await _hydrateProfilesForIds(missingIds);
    }

    final messages = rawList.map((r) {
      final senderId = (r['sender_id'] ?? '').toString().trim();
      final rawMsg = (r['message'] ?? '').toString();
      final explicitType = (r['message_type'] ?? '').toString().trim();
      final inferredType = explicitType.isNotEmpty
          ? explicitType
          : (rawMsg == '❤️' || rawMsg == '🔥' || rawMsg == '[HEART]'
              ? 'reaction'
              : 'chat');
      return StreamMessageModel.fromMap(
        {
          ...r,
          'message_type': inferredType,
        },
        senderProfile: _profileCache[senderId],
      );
    }).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    return messages;
  }

  Future<void> _hydrateProfilesForIds(Set<String> userIds) async {
    final missing = userIds
        .where((id) => id.isNotEmpty && !_profileCache.containsKey(id))
        .toList();
    if (missing.isEmpty) return;

    try {
      final rows = await SupabaseService.client
          .from('users')
          .select('id, uid, username, display_name, avatar_url, photo_url')
          .inFilter('id', missing);

      for (final r in rows) {
        final map = Map<String, dynamic>.from(r);
        final id = (map['id'] ?? '').toString().trim();
        final uid = (map['uid'] ?? '').toString().trim();
        if (id.isNotEmpty) _profileCache[id] = map;
        if (uid.isNotEmpty) _profileCache[uid] = map;
      }
    } catch (_) {}
  }

  /// Sends push notifications to all followers (Squad) and allies (Following)
  /// when a host starts a live stream, invoking `NotificationService().sendNotification`
  /// which triggers the `send-push-notification` Supabase Edge Function (FCM HTTP v1).
  Future<void> _notifyFollowersAndAlliesOfLiveStream(
    LiveStreamModel stream,
  ) async {
    try {
      final hostId = stream.hostId.trim();
      if (hostId.isEmpty) return;

      final Set<String> recipientIds = <String>{};

      // 1. Collect followers (following_id == hostId) and allies (follower_id == hostId)
      try {
        final followRows = await SupabaseService.client
            .from('user_follows')
            .select('follower_id, following_id')
            .or('following_id.eq.$hostId,follower_id.eq.$hostId')
            .limit(150);

        for (final row in followRows) {
          final followerId = (row['follower_id'] ?? '').toString().trim();
          final followingId = (row['following_id'] ?? '').toString().trim();
          if (followerId.isNotEmpty && followerId != hostId) {
            recipientIds.add(followerId);
          }
          if (followingId.isNotEmpty && followingId != hostId) {
            recipientIds.add(followingId);
          }
        }
      } catch (_) {}

      // 2. Also check legacy `follows` table if present
      if (recipientIds.isEmpty) {
        try {
          final legacyRows = await SupabaseService.client
              .from('follows')
              .select('follower_id, following_id')
              .or('following_id.eq.$hostId,follower_id.eq.$hostId')
              .limit(100);
          for (final row in legacyRows) {
            final followerId = (row['follower_id'] ?? '').toString().trim();
            final followingId = (row['following_id'] ?? '').toString().trim();
            if (followerId.isNotEmpty && followerId != hostId) {
              recipientIds.add(followerId);
            }
            if (followingId.isNotEmpty && followingId != hostId) {
              recipientIds.add(followingId);
            }
          }
        } catch (_) {}
      }

      if (recipientIds.isEmpty) return;

      final notifTitle = '🔴 ${stream.hostName} is LIVE now!';
      final notifBody =
          '${stream.title} • Tap to watch ${stream.gameName} live stream!';

      for (final targetUid in recipientIds) {
        unawaited(
          NotificationService().sendNotification(
            userId: targetUid,
            senderId: stream.hostId,
            senderName: stream.hostName,
            senderAvatar: stream.hostAvatar,
            type: 'live_stream_started',
            title: notifTitle,
            body: notifBody,
            priority: 'high',
            data: {
              'type': 'live_stream_started',
              'stream_id': stream.id,
              'room_name': stream.roomName,
              'host_id': stream.hostId,
              'host_name': stream.hostName,
              'host_avatar': stream.hostAvatar,
              'title': stream.title,
              'game_name': stream.gameName,
            },
          ),
        );
      }
    } catch (e) {
      debugPrint('[LiveStreamService] notifyFollowers error: $e');
    }
  }
}
