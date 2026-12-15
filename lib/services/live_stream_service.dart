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
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/live_stream_model.dart';
import 'gamer_auth_service.dart';
import 'gamer_social_service.dart';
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

  /// Human-readable error message from the most recent `create-stream-token`
  /// invocation (null when the last token fetch succeeded).
  String? lastTokenError;

  /// HTTP status code from the most recent `create-stream-token` invocation
  /// (null when the last token fetch succeeded or failed before receiving HTTP status).
  int? lastTokenStatusCode;

  bool get lastTokenWasNotFound => lastTokenStatusCode == 404;

  bool get lastTokenWasStreamEnded => lastTokenStatusCode == 410;

  bool get lastTokenWasAuthError =>
      lastTokenStatusCode == 401 || lastTokenStatusCode == 403;

  bool get lastTokenIsTransient {
    final code = lastTokenStatusCode;
    if (code == null) return true; // network / timeout / DNS blip
    return code == 408 || code == 425 || code == 429 || code >= 500;
  }

  /// Tracks stream IDs that have been ended locally or observed with
  /// `status = 'ended'` / `'offline'` so they never stay saved or reappear in the Live tab.
  final Set<String> _endedStreamIds = <String>{};

  /// Tracks stream IDs for which going-live notifications have already been dispatched
  /// so notifications are never sent twice for the same broadcast.
  final Set<String> _notifiedStreamIds = <String>{};

  /// Shared Realtime channel & table stream subscription so multiple widgets
  /// (`LiveStreamsFeedBanner`, `LiveStreamsDiscoveryScreen`, `TeamsScreen`)
  /// share a single reactive pipeline without opening duplicate channels on rebuild.
  RealtimeChannel? _liveStreamsRealtimeChannel;
  StreamSubscription<List<LiveStreamModel>>? _sharedTableStreamSub;
  Timer? _reconcileTimer;
  int _activeStreamWatcherCount = 0;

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
    final hostUuid =
        cleanHostId.isNotEmpty ? SupabaseService.toUuid(cleanHostId) : '';
    if (cleanId.isNotEmpty) {
      _endedStreamIds.add(cleanId);
    }
    if (cleanId.isEmpty || activeStreamId == cleanId) {
      activeStreamId = null;
    }

    final updated = activeStreamsNotifier.value.where((s) {
      if (cleanId.isNotEmpty && s.id.trim() == cleanId) return false;
      if (cleanHostId.isNotEmpty &&
          (s.hostId.trim() == cleanHostId || s.hostId.trim() == hostUuid)) {
        _endedStreamIds.add(s.id.trim());
        return false;
      }
      return s.isLive &&
          s.status.trim().toLowerCase() == 'live' &&
          !_endedStreamIds.contains(s.id.trim());
    }).toList();

    activeStreamsNotifier.value = sanitizeAndDeduplicateLiveStreams(updated);
  }

  /// Strictly filters for `status == 'live'` (excluding any ended/offline/stale stream IDs)
  /// and deduplicates by `stream.id` and `hostId` (at most one active stream per host).
  List<LiveStreamModel> sanitizeAndDeduplicateLiveStreams(
    Iterable<LiveStreamModel> streams,
  ) {
    final Set<String> seenIds = <String>{};
    final Set<String> seenHosts = <String>{};
    final List<LiveStreamModel> sortedInput = streams.toList()
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    final List<LiveStreamModel> result = <LiveStreamModel>[];

    for (final s in sortedInput) {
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
      final hostKey = s.hostId.trim().toLowerCase();
      if (hostKey.isNotEmpty && !seenHosts.add(hostKey)) {
        // Keep only the newest active stream per host and mark older orphaned rows ended
        _endedStreamIds.add(sid);
        continue;
      }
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
    final authUid = (SupabaseService.client.auth.currentUser?.id ??
            GamerAuthService().currentUid ??
            '')
        .trim();
    if (authUid.isEmpty) return '';
    return SupabaseService.toUuid(authUid);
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

  /// Ensures any WebSocket URL returned by the token Edge Function uses strict
  /// `wss://` and does not end with a trailing slash or `/rtc` suffix (which
  /// causes `livekit_client` to hit `/rtc/rtc` -> HTTP 404).
  static String ensureSecureWssUrl(String rawUrl) {
    String normalized = rawUrl.trim();
    if (normalized.isEmpty) return '';
    if (normalized.startsWith('https://')) {
      normalized = 'wss://${normalized.substring('https://'.length)}';
    } else if (normalized.startsWith('ws://')) {
      normalized = 'wss://${normalized.substring('ws://'.length)}';
    } else if (normalized.startsWith('http://')) {
      normalized = 'wss://${normalized.substring('http://'.length)}';
    } else if (!normalized.startsWith('wss://')) {
      normalized = 'wss://$normalized';
    }
    while (normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    if (normalized.toLowerCase().endsWith('/rtc')) {
      normalized = normalized.substring(0, normalized.length - 4);
      while (normalized.endsWith('/')) {
        normalized = normalized.substring(0, normalized.length - 1);
      }
    }
    return normalized;
  }

  /// Resolves a valid, non-expired Supabase Auth user JWT (refreshing proactively
  /// when missing, expired, within 90s of expiry, or after a 401/403 response).
  Future<String> _resolveFreshAuthJwt({bool forceRefresh = false}) async {
    var session = SupabaseService.client.auth.currentSession;
    bool needsRefresh = forceRefresh || session == null || session.isExpired;
    if (!needsRefresh) {
      final expiresAtSec = session.expiresAt;
      if (expiresAtSec != null) {
        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        if (expiresAtSec - nowSec <= 90) {
          needsRefresh = true;
        }
      }
    }
    if (needsRefresh) {
      try {
        final refreshed = await SupabaseService.client.auth
            .refreshSession()
            .timeout(const Duration(seconds: 6));
        if (refreshed.session != null &&
            refreshed.session!.accessToken.trim().isNotEmpty) {
          session = refreshed.session;
        }
      } catch (e) {
        debugPrint('[LiveStreamService] refreshSession note: $e');
      }
    }
    return session?.accessToken.trim() ?? '';
  }

  Map<String, dynamic>? _decodeEdgeResponseMap(dynamic rawData) {
    if (rawData is Map) {
      return Map<String, dynamic>.from(rawData);
    }
    if (rawData is String && rawData.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawData);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    return null;
  }

  StreamTokenCredentials? _parseTokenCredentials({
    required Map<String, dynamic> map,
    required String fallbackRoom,
    required bool isHost,
  }) {
    final token = (map['token'] ?? '').toString().trim();
    final wsUrl = ensureSecureWssUrl(
      (map['wsUrl'] ?? map['url'] ?? '').toString(),
    );
    final resolvedRoom = (map['roomName'] ?? fallbackRoom).toString().trim();
    final identity = (map['identity'] ?? currentUserId).toString().trim();

    if (token.isEmpty || wsUrl.isEmpty) {
      final err = (map['error'] ?? '').toString().trim();
      if (err.isNotEmpty) {
        lastTokenError = err;
      }
      return null;
    }

    lastTokenError = null;
    lastTokenStatusCode = null;
    return StreamTokenCredentials(
      token: token,
      wsUrl: wsUrl,
      roomName: resolvedRoom.isNotEmpty ? resolvedRoom : fallbackRoom,
      identity: identity.isNotEmpty ? identity : currentUserId,
      isHost: isHost,
    );
  }

  /// Syncs a canonical LiveKit `room_name` back to `public.live_streams` so
  /// all viewers joining the stream resolve the exact same LiveKit room.
  Future<void> syncStreamRoomName(String streamId, String roomName) async {
    final cleanId = streamId.trim();
    final cleanRoom = roomName.trim();
    if (cleanId.isEmpty || cleanRoom.isEmpty) return;
    try {
      await SupabaseService.client
          .from('live_streams')
          .update({'room_name': cleanRoom})
          .eq('id', cleanId);
    } catch (e) {
      debugPrint('[LiveStreamService] syncStreamRoomName note: $e');
    }
  }

  /// Fetches a short-lived LiveKit room JWT and WebSocket URL from the
  /// `create-stream-token` Supabase Edge Function so hosts publish real camera/audio
  /// tracks and viewers subscribe to the live video feed.
  ///
  /// Uses a fresh authenticated user JWT with explicit `apikey` + `Authorization`
  /// headers, canonical `room_name` sync, automatic 401/403 session refresh retry,
  /// and a direct HTTPS fallback so Supabase publishable keys (`sb_publishable_...`)
  /// never break Edge Function auth.
  Future<StreamTokenCredentials?> fetchStreamToken({
    required String roomName,
    String? streamId,
    required bool isHost,
    bool syncCanonicalRoom = false,
  }) async {
    final cleanStreamId = (streamId ?? '').trim();
    String cleanRoom = roomName.trim();

    if (cleanStreamId.isNotEmpty && (cleanRoom.isEmpty || syncCanonicalRoom)) {
      try {
        final latest = await fetchStreamById(cleanStreamId)
            .timeout(const Duration(seconds: 4));
        if (latest != null) {
          if (!isHost &&
              (!latest.isLive ||
                  latest.status.trim().toLowerCase() != 'live')) {
            lastTokenStatusCode = 410;
            lastTokenError = 'This live stream has ended.';
            return null;
          }
          if (latest.roomName.trim().isNotEmpty) {
            cleanRoom = latest.roomName.trim();
          }
        }
      } catch (_) {}
    }

    if (cleanRoom.isEmpty && cleanStreamId.isNotEmpty) {
      cleanRoom = 'live_stream_$cleanStreamId';
    }
    if (cleanRoom.isEmpty && cleanStreamId.isEmpty) {
      lastTokenStatusCode = 400;
      lastTokenError = 'Missing live stream room ID.';
      return null;
    }

    lastTokenError = null;
    lastTokenStatusCode = null;
    final body = <String, dynamic>{
      if (cleanRoom.isNotEmpty) 'roomName': cleanRoom,
      if (cleanRoom.isNotEmpty) 'room_name': cleanRoom,
      if (cleanStreamId.isNotEmpty) 'streamId': cleanStreamId,
      if (cleanStreamId.isNotEmpty) 'stream_id': cleanStreamId,
      'isHost': isHost,
      'role': isHost ? 'host' : 'viewer',
      'participantName': currentUsername,
      if (currentUserAvatar.isNotEmpty) 'avatarUrl': currentUserAvatar,
    };

    String accessToken = await _resolveFreshAuthJwt();
    bool refreshedAfterAuthFailure = false;

    Map<String, String> buildHeaders(String jwt) => <String, String>{
          'apikey': SupabaseService.supabaseAnonKey,
          if (jwt.isNotEmpty) 'Authorization': 'Bearer $jwt',
        };

    // 1. Primary path: Supabase SDK functions.invoke with explicit headers & JWT refresh retry
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final response = await SupabaseService.client.functions
            .invoke(
              'create-stream-token',
              body: body,
              headers: buildHeaders(accessToken),
            )
            .timeout(const Duration(seconds: 12));

        final map = _decodeEdgeResponseMap(response.data);
        if (response.status >= 200 && response.status < 300 && map != null) {
          final parsed = _parseTokenCredentials(
            map: map,
            fallbackRoom: cleanRoom,
            isHost: isHost,
          );
          if (parsed != null) return parsed;
        }

        final status = response.status;
        final errText =
            (map?['error'] ?? map?['message'] ?? 'HTTP $status')
                .toString()
                .trim();
        lastTokenStatusCode = status;
        lastTokenError = errText;
        debugPrint(
          '[LiveStreamService] create-stream-token invoke non-2xx ($status): $errText',
        );

        if ((status == 401 || status == 403) && !refreshedAfterAuthFailure) {
          refreshedAfterAuthFailure = true;
          final refreshed = await _resolveFreshAuthJwt(forceRefresh: true);
          if (refreshed.isNotEmpty) {
            accessToken = refreshed;
            continue;
          }
        }
        break;
      } catch (e) {
        final errStr = e.toString();
        final bool isAuthError = (e is FunctionException &&
                (e.status == 401 || e.status == 403)) ||
            errStr.contains('401') ||
            errStr.toLowerCase().contains('invalid jwt');
        if (e is FunctionException) {
          lastTokenStatusCode = e.status;
          final detailsMap = _decodeEdgeResponseMap(e.details);
          lastTokenError = (detailsMap?['error'] ??
                  detailsMap?['message'] ??
                  e.reasonPhrase ??
                  'HTTP ${e.status}')
              .toString()
              .trim();
        } else {
          lastTokenStatusCode = null;
          lastTokenError = errStr;
        }
        debugPrint(
          '[LiveStreamService] create-stream-token invoke attempt ${attempt + 1} error: $e',
        );
        if (isAuthError && !refreshedAfterAuthFailure) {
          refreshedAfterAuthFailure = true;
          final refreshed = await _resolveFreshAuthJwt(forceRefresh: true);
          if (refreshed.isNotEmpty) {
            accessToken = refreshed;
            continue;
          }
        }
        break;
      }
    }

    // 2. Direct HTTPS fallback to Supabase Edge Function endpoint with fresh user JWT
    final endpoint = Uri.parse(
      '${SupabaseService.supabaseUrl}/functions/v1/create-stream-token',
    );
    final encodedBody = jsonEncode(body);
    try {
      if (accessToken.isEmpty) {
        accessToken = await _resolveFreshAuthJwt(forceRefresh: true);
      }
      final String bearer =
          accessToken.isNotEmpty ? accessToken : SupabaseService.supabaseAnonKey;

      var res = await http
          .post(
            endpoint,
            headers: {
              'apikey': SupabaseService.supabaseAnonKey,
              'Authorization': 'Bearer $bearer',
              'Content-Type': 'application/json',
            },
            body: encodedBody,
          )
          .timeout(const Duration(seconds: 12));

      if ((res.statusCode == 401 || res.statusCode == 403) &&
          !refreshedAfterAuthFailure) {
        refreshedAfterAuthFailure = true;
        final retryJwt = await _resolveFreshAuthJwt(forceRefresh: true);
        if (retryJwt.isNotEmpty) {
          res = await http
              .post(
                endpoint,
                headers: {
                  'apikey': SupabaseService.supabaseAnonKey,
                  'Authorization': 'Bearer $retryJwt',
                  'Content-Type': 'application/json',
                },
                body: encodedBody,
              )
              .timeout(const Duration(seconds: 12));
        }
      }

      final map = _decodeEdgeResponseMap(res.body);
      if (res.statusCode >= 200 && res.statusCode < 300 && map != null) {
        final parsed = _parseTokenCredentials(
          map: map,
          fallbackRoom: cleanRoom,
          isHost: isHost,
        );
        if (parsed != null) return parsed;
      }

      lastTokenStatusCode = res.statusCode;
      final errText =
          (map?['error'] ?? map?['message'] ?? 'HTTP ${res.statusCode}')
              .toString()
              .trim();
      lastTokenError = errText;
      debugPrint(
        '[LiveStreamService] Direct HTTPS create-stream-token failed (${res.statusCode}): $errText',
      );
    } catch (e) {
      if (lastTokenStatusCode == null) {
        lastTokenError = e.toString();
      }
      debugPrint('[LiveStreamService] Direct HTTPS create-stream-token error: $e');
    }

    return null;
  }

  /// Cleans up any stale or orphaned `'live'` rows for [explicitHostId] (or the
  /// current user) in `public.live_streams` so a host who is offline or only in
  /// camera preview never appears as falsely live to other users.
  Future<void> cleanupStaleHostStreams(
    [String? explicitHostId, String? excludeStreamId,]
  ) async {
    final rawUid = (explicitHostId != null && explicitHostId.trim().isNotEmpty)
        ? explicitHostId.trim()
        : currentUserId;
    if (rawUid.isEmpty) return;

    final hostUuid = SupabaseService.toUuid(rawUid);
    final keepId = (excludeStreamId ?? '').trim();
    if (keepId.isEmpty) {
      markStreamEndedLocally('', hostId: hostUuid);
    }

    final nowIso = DateTime.now().toUtc().toIso8601String();
    try {
      var query = SupabaseService.client
          .from('live_streams')
          .update({
            'status': 'ended',
            'ended_at': nowIso,
            'viewer_count': 0,
          })
          .eq('host_id', hostUuid)
          .eq('status', 'live');
      if (keepId.isNotEmpty) {
        query = query.neq('id', keepId);
      }
      await query;
    } catch (_) {
      try {
        var query = SupabaseService.client
            .from('live_streams')
            .update({
              'status': 'ended',
              'ended_at': nowIso,
            })
            .eq('host_id', hostUuid)
            .eq('status', 'live');
        if (keepId.isNotEmpty) {
          query = query.neq('id', keepId);
        }
        await query;
      } catch (_) {}
    }

    if (keepId.isEmpty) {
      _updateStreamerProfileLiveFlag(
        hostUuid: hostUuid,
        rawUid: rawUid,
        isLive: false,
        streamId: null,
        roomName: null,
      );
    }
  }

  void _updateStreamerProfileLiveFlag({
    required String hostUuid,
    required String rawUid,
    required bool isLive,
    String? streamId,
    String? roomName,
  }) {
    unawaited(() async {
      try {
        await SupabaseService.client
            .from('users')
            .update({
              'is_live': isLive,
              if (streamId != null) 'live_stream_id': streamId,
              if (roomName != null) 'live_room_name': roomName,
              if (!isLive) 'live_stream_id': null,
              if (!isLive) 'live_room_name': null,
            })
            .or('id.eq.$hostUuid,uid.eq.$rawUid');
      } catch (_) {
        try {
          await SupabaseService.client
              .from('users')
              .update({'is_live': isLive})
              .or('id.eq.$hostUuid,uid.eq.$rawUid');
        } catch (_) {}
      }
    }());
  }

  /// Creates a new `live` row in `public.live_streams`, ends any stale active
  /// streams by the same host, and dispatches push notifications to followers/allies.
  /// Only Verified (Blue Tick) accounts are allowed to start a live broadcast.
  /// Initial `viewer_count` starts at `0` so only actual viewers (not the host) are counted.
  Future<LiveStreamModel> startLiveStream({
    required String title,
    String gameName = 'Free Fire',
    String? thumbnailUrl,
    String? explicitRoomName,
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
    final roomName = (explicitRoomName != null &&
            explicitRoomName.trim().isNotEmpty)
        ? explicitRoomName.trim()
        : 'live_${shortHost}_${nowUtc.millisecondsSinceEpoch}';

    // 1. Clean up any lingering 'live' streams by this host in local state & DB
    await cleanupStaleHostStreams(hostUuid);

    // 2. Insert new live stream row (viewer_count initialized to 0 so host is not counted)
    // Try exact `public.live_streams` schema first so room_name, game_name, game,
    // category, and hearts_count save cleanly on the very first round-trip.
    Map<String, dynamic>? inserted;
    final schemaPayload = <String, dynamic>{
      'host_id': hostUuid,
      'room_name': roomName,
      'title': cleanTitle,
      'game_name': cleanGame,
      'game': cleanGame,
      'category': cleanGame,
      'thumbnail_url': (thumbnailUrl ?? hostAvatar).trim(),
      'status': 'live',
      'viewer_count': 0,
      'hearts_count': 0,
      'started_at': nowUtc.toIso8601String(),
    };
    final fullPayload = <String, dynamic>{
      ...schemaPayload,
      'host_name': hostName,
      'host_avatar': hostAvatar,
    };

    try {
      inserted = await SupabaseService.client
          .from('live_streams')
          .insert(schemaPayload)
          .select()
          .maybeSingle();
    } catch (_) {
      try {
        inserted = await SupabaseService.client
            .from('live_streams')
            .insert(fullPayload)
            .select()
            .maybeSingle();
      } catch (_) {
        try {
          final withGamePayload = <String, dynamic>{
            'host_id': hostUuid,
            'room_name': roomName,
            'title': cleanTitle,
            'game_name': cleanGame,
            'thumbnail_url': (thumbnailUrl ?? hostAvatar).trim(),
            'status': 'live',
            'viewer_count': 0,
            'started_at': nowUtc.toIso8601String(),
          };
          inserted = await SupabaseService.client
              .from('live_streams')
              .insert(withGamePayload)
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
      }
    }

    final streamModel = LiveStreamModel.fromMap(
      {
        ...schemaPayload,
        if (inserted != null) ...inserted,
        if ((inserted?['room_name'] ?? '').toString().trim().isEmpty)
          'room_name': roomName,
        if ((inserted?['game_name'] ?? '').toString().trim().isEmpty)
          'game_name': cleanGame,
        'id': (inserted?['id'] ?? 'stream_${nowUtc.millisecondsSinceEpoch}')
            .toString(),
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

    // Update optional streamer live status on users table
    _updateStreamerProfileLiveFlag(
      hostUuid: hostUuid,
      rawUid: rawUid,
      isLive: true,
      streamId: streamModel.id,
      roomName: roomName,
    );

    // Immediately update local active streams list with the new live stream
    final nextList = <LiveStreamModel>[
      streamModel,
      ...activeStreamsNotifier.value.where(
        (s) => s.id != streamModel.id && s.hostId != hostUuid,
      ),
    ];
    activeStreamsNotifier.value = sanitizeAndDeduplicateLiveStreams(nextList);

    // 3. Fire-and-forget push notification fan-out to followers, teammates & active users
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
        try {
          await SupabaseService.client
              .from('live_streams')
              .update({
                'status': 'ended',
                'ended_at': nowIso,
                'viewer_count': 0,
              })
              .eq('id', cleanId);
        } catch (_) {
          await SupabaseService.client
              .from('live_streams')
              .update({
                'status': 'ended',
                'ended_at': nowIso,
              })
              .eq('id', cleanId);
        }
      }
      if (hostUuid.isNotEmpty) {
        try {
          await SupabaseService.client
              .from('live_streams')
              .update({
                'status': 'ended',
                'ended_at': nowIso,
                'viewer_count': 0,
              })
              .eq('host_id', hostUuid)
              .eq('status', 'live');
        } catch (_) {
          await SupabaseService.client
              .from('live_streams')
              .update({
                'status': 'ended',
                'ended_at': nowIso,
              })
              .eq('host_id', hostUuid)
              .eq('status', 'live');
        }
        _updateStreamerProfileLiveFlag(
          hostUuid: hostUuid,
          rawUid: rawUid,
          isLive: false,
          streamId: null,
          roomName: null,
        );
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
            'sender_username': senderName,
            'message': messageType == 'reaction' ? '❤️' : cleanMsg,
            'created_at': nowIso,
          })
          .select()
          .maybeSingle();
    } catch (_) {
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
        // Minimal schema fallback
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

  /// Fetches all currently active (`status = 'live'`) streams, retires any
  /// stale/expired rows in the background, and enriches host profiles from `public.users`.
  Future<List<LiveStreamModel>> fetchActiveLiveStreams() async {
    try {
      final rows = await SupabaseService.client
          .from('live_streams')
          .select()
          .eq('status', 'live')
          .order('viewer_count', ascending: false)
          .order('started_at', ascending: false)
          .limit(30);

      final List<Map<String, dynamic>> rawList = <Map<String, dynamic>>[];
      final List<String> staleIdsToRetire = <String>[];

      for (final raw in rows) {
        final r = Map<String, dynamic>.from(raw);
        final id = (r['id'] ?? '').toString().trim();
        if (id.isEmpty) continue;
        final status = (r['status'] ?? '').toString().trim().toLowerCase();
        if (status != 'live' || r['ended_at'] != null) {
          _endedStreamIds.add(id);
          continue;
        }
        final startedAt = DateTime.tryParse((r['started_at'] ?? '').toString());
        if (startedAt != null &&
            DateTime.now().toUtc().difference(startedAt.toUtc()) >=
                LiveStreamModel.maxBroadcastTtl) {
          _endedStreamIds.add(id);
          staleIdsToRetire.add(id);
          continue;
        }
        if (_endedStreamIds.contains(id)) continue;
        rawList.add(r);
      }

      if (staleIdsToRetire.isNotEmpty) {
        unawaited(() async {
          final nowIso = DateTime.now().toUtc().toIso8601String();
          for (final staleId in staleIdsToRetire) {
            try {
              await SupabaseService.client
                  .from('live_streams')
                  .update({
                    'status': 'ended',
                    'ended_at': nowIso,
                  })
                  .eq('id', staleId);
            } catch (_) {}
          }
        }());
      }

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

  /// Ensures a single shared Supabase Realtime subscription (`onPostgresChanges`
  /// + `.stream(primaryKey: ['id'])`) is active so `activeStreamsNotifier`
  /// updates immediately whenever a streamer goes live or ends their stream.
  void ensureRealtimeSubscriptionStarted() {
    if (_liveStreamsRealtimeChannel == null) {
      try {
        final channel =
            SupabaseService.client.channel('public:live_streams_feed');
        channel
            .onPostgresChanges(
              event: PostgresChangeEvent.all,
              schema: 'public',
              table: 'live_streams',
              callback: _handleLiveStreamsPostgresChange,
            )
            .subscribe((status, [error]) {
          if (status == RealtimeSubscribeStatus.channelError ||
              status == RealtimeSubscribeStatus.timedOut ||
              status == RealtimeSubscribeStatus.closed) {
            debugPrint(
              '[LiveStreamService] Realtime channel status=$status err=$error; will recreate on next check',
            );
            _liveStreamsRealtimeChannel = null;
          }
        });
        _liveStreamsRealtimeChannel = channel;
      } catch (e) {
        debugPrint('[LiveStreamService] Realtime channel subscribe error: $e');
        _liveStreamsRealtimeChannel = null;
      }
    }

    if (_sharedTableStreamSub == null) {
      try {
        _sharedTableStreamSub = SupabaseService.client
            .from('live_streams')
            .stream(primaryKey: ['id'])
            .eq('status', 'live')
            .order('started_at', ascending: false)
            .limit(40)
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
            final startedAt = DateTime.tryParse(
              (r['started_at'] ?? r['created_at'] ?? '').toString(),
            );
            if (startedAt != null &&
                DateTime.now().toUtc().difference(startedAt.toUtc()) >=
                    LiveStreamModel.maxBroadcastTtl) {
              _endedStreamIds.add(id);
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
          (_) {},
          onError: (Object err) {
            debugPrint('[LiveStreamService] sharedTableStream error: $err');
            _sharedTableStreamSub = null;
          },
          onDone: () {
            _sharedTableStreamSub = null;
          },
        );
      } catch (e) {
        debugPrint('[LiveStreamService] sharedTableStream attach error: $e');
        _sharedTableStreamSub = null;
      }
    }
  }

  void _handleLiveStreamsPostgresChange(PostgresChangePayload payload) {
    try {
      final eventType = payload.eventType;
      final newRec = payload.newRecord;
      final oldRec = payload.oldRecord;

      final streamId =
          (newRec['id'] ?? oldRec['id'] ?? '').toString().trim();
      final hostId =
          (newRec['host_id'] ?? oldRec['host_id'] ?? '').toString().trim();

      if (eventType == PostgresChangeEvent.delete) {
        if (streamId.isNotEmpty) {
          markStreamEndedLocally(streamId);
        }
        return;
      }

      if (newRec.isEmpty) return;

      final status = (newRec['status'] ?? 'live').toString().trim().toLowerCase();
      final endedAt = newRec['ended_at'];
      if (status != 'live' || endedAt != null) {
        markStreamEndedLocally(streamId);
        return;
      }

      // Active 'live' stream inserted or updated
      if (streamId.isNotEmpty) {
        _endedStreamIds.remove(streamId);
      }

      unawaited(() async {
        if (hostId.isNotEmpty && !_profileCache.containsKey(hostId)) {
          await _hydrateProfilesForIds({hostId});
        }
        final model = LiveStreamModel.fromMap(
          Map<String, dynamic>.from(newRec),
          hostProfile: _profileCache[hostId],
        );
        if (!model.isLive) {
          markStreamEndedLocally(model.id);
          return;
        }

        final merged = <LiveStreamModel>[
          model,
          ...activeStreamsNotifier.value.where(
            (s) => s.id != model.id && s.hostId != model.hostId,
          ),
        ];
        activeStreamsNotifier.value = sanitizeAndDeduplicateLiveStreams(merged);

        // If a brand-new live stream just started by another host within the last 4 minutes,
        // show a single deduplicated in-app/local live notification ONLY to that host's Squad members.
        // All active streams still appear in activeStreamsNotifier for the Live tab.
        if (eventType == PostgresChangeEvent.insert) {
          final ageMinutes = DateTime.now()
              .toUtc()
              .difference(model.startedAt.toUtc())
              .inMinutes
              .abs();
          if (ageMinutes <= 4) {
            final bool isInHostSquad = await _isCurrentUserInHostSquad(model.hostId);
            if (isInHostSquad) {
              await NotificationService().showLiveStreamStartedLocalAlert(
                streamId: model.id,
                roomName: model.roomName,
                hostId: model.hostId,
                hostName: model.hostName,
                hostAvatar: model.hostAvatar,
                title: model.title,
                gameName: model.gameName,
              );
            }
          }
        }
      }());
    } catch (e) {
      debugPrint('[LiveStreamService] PostgresChange handler error: $e');
    }
  }

  /// Real-time stream of active live streams (`status == 'live'`).
  /// Shares the singleton `activeStreamsNotifier` + Realtime pipeline so
  /// rebuilding widgets never tear down or duplicate Supabase Realtime channels.
  Stream<List<LiveStreamModel>> watchActiveLiveStreams() {
    ensureRealtimeSubscriptionStarted();

    return Stream<List<LiveStreamModel>>.multi((controller) {
      _activeStreamWatcherCount++;
      if (_reconcileTimer == null || !_reconcileTimer!.isActive) {
        _reconcileTimer = Timer.periodic(
          const Duration(seconds: 5),
          (_) {
            if (_activeStreamWatcherCount > 0) {
              ensureRealtimeSubscriptionStarted();
              unawaited(fetchActiveLiveStreams());
            }
          },
        );
      }

      void emitCurrentNotifierValue() {
        if (!controller.isClosed) {
          controller.add(
            sanitizeAndDeduplicateLiveStreams(activeStreamsNotifier.value),
          );
        }
      }

      // 1. Emit current sanitized state immediately
      emitCurrentNotifierValue();

      // 2. Listen for synchronous local & shared Realtime updates
      void notifierListener() {
        emitCurrentNotifierValue();
      }

      activeStreamsNotifier.addListener(notifierListener);

      // 3. Trigger a fresh database fetch to reconcile any missed changes
      unawaited(fetchActiveLiveStreams());

      controller.onCancel = () {
        activeStreamsNotifier.removeListener(notifierListener);
        _activeStreamWatcherCount =
            (_activeStreamWatcherCount - 1) < 0 ? 0 : (_activeStreamWatcherCount - 1);
        if (_activeStreamWatcherCount == 0) {
          _reconcileTimer?.cancel();
          _reconcileTimer = null;
        }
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
          .select('id, uid, username, display_name, avatar_url')
          .inFilter('id', missing);

      for (final r in rows) {
        final map = Map<String, dynamic>.from(r);
        final id = (map['id'] ?? '').toString().trim();
        final uid = (map['uid'] ?? '').toString().trim();
        if (id.isNotEmpty) _profileCache[id] = map;
        if (uid.isNotEmpty) _profileCache[uid] = map;
      }

      // Fallback lookup by `uid` for any remaining unresolved IDs
      final stillMissing = missing
          .where((id) => !_profileCache.containsKey(id))
          .toList();
      if (stillMissing.isNotEmpty) {
        final uidRows = await SupabaseService.client
            .from('users')
            .select('id, uid, username, display_name, avatar_url')
            .inFilter('uid', stillMissing);
        for (final r in uidRows) {
          final map = Map<String, dynamic>.from(r);
          final id = (map['id'] ?? '').toString().trim();
          final uid = (map['uid'] ?? '').toString().trim();
          if (id.isNotEmpty) _profileCache[id] = map;
          if (uid.isNotEmpty) _profileCache[uid] = map;
        }
      }

      // Secondary fallback to `public.profiles` for any IDs still missing or lacking avatar/name
      final needsProfilesLookup = missing.where((id) {
        final cached = _profileCache[id];
        if (cached == null) return true;
        final name = (cached['display_name'] ?? cached['username'] ?? '')
            .toString()
            .trim();
        final avatar = (cached['avatar_url'] ?? '').toString().trim();
        return name.isEmpty || avatar.isEmpty;
      }).toList();
      if (needsProfilesLookup.isNotEmpty) {
        try {
          final profileRows = await SupabaseService.client
              .from('profiles')
              .select('id, full_name, display_name, username, avatar_url')
              .inFilter('id', needsProfilesLookup);
          for (final r in profileRows) {
            final pMap = Map<String, dynamic>.from(r);
            final id = (pMap['id'] ?? '').toString().trim();
            if (id.isEmpty) continue;
            final existing = _profileCache[id] ?? <String, dynamic>{'id': id};
            final pDisplay =
                (pMap['display_name'] ?? pMap['full_name'] ?? '').toString().trim();
            final pUsername = (pMap['username'] ?? '').toString().trim();
            final pAvatar = (pMap['avatar_url'] ?? '').toString().trim();
            _profileCache[id] = {
              ...existing,
              if ((existing['display_name'] ?? '').toString().trim().isEmpty &&
                  pDisplay.isNotEmpty)
                'display_name': pDisplay,
              if ((existing['username'] ?? '').toString().trim().isEmpty &&
                  pUsername.isNotEmpty)
                'username': pUsername,
              if ((existing['avatar_url'] ?? '').toString().trim().isEmpty &&
                  pAvatar.isNotEmpty)
                'avatar_url': pAvatar,
            };
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[LiveStreamService] _hydrateProfilesForIds error: $e');
    }
  }

  /// Extracts a clean broadcaster name from a live notification title like
  /// `"🔴 ProGamer is LIVE now!"` when explicit host_name metadata is absent.
  static String extractHostNameFromLiveTitle(String? rawTitle) {
    final title = (rawTitle ?? '').trim();
    if (title.isEmpty) return '';
    final match = RegExp(
      r'^(?:🔴\s*)?(.+?)\s+is\s+live(?:\s+now)?!?$',
      caseSensitive: false,
    ).firstMatch(title);
    if (match != null) {
      final candidate = (match.group(1) ?? '').trim();
      if (candidate.isNotEmpty && candidate.toLowerCase() != 'host') {
        return candidate;
      }
    }
    return '';
  }

  /// Fetches a single `LiveStreamModel` by `streamId` regardless of whether its
  /// status is `'live'` or `'ended'`, hydrating the host's real profile so ended
  /// stream screens display the broadcaster's real name and avatar instead of `'Host'`.
  Future<LiveStreamModel?> fetchStreamById(String streamId) async {
    final cleanId = streamId.trim();
    if (cleanId.isEmpty) return null;

    // 1. Check active in-memory cache first
    for (final s in activeStreamsNotifier.value) {
      if (s.id == cleanId) return s;
    }

    try {
      final row = await SupabaseService.client
          .from('live_streams')
          .select()
          .eq('id', cleanId)
          .maybeSingle();
      if (row == null) return null;

      final rowMap = Map<String, dynamic>.from(row);
      final hostId = (rowMap['host_id'] ?? '').toString().trim();
      if (hostId.isNotEmpty) {
        await _hydrateProfilesForIds({hostId});
      }
      return LiveStreamModel.fromMap(
        rowMap,
        hostProfile: _profileCache[hostId],
      );
    } catch (e) {
      debugPrint('[LiveStreamService] fetchStreamById error: $e');
      return null;
    }
  }

  /// Resolves a broadcaster's profile (display_name, username, avatar_url) from
  /// cache, `public.users`, or `public.profiles` by raw ID or UUID.
  Future<Map<String, String>?> fetchHostProfileById(String hostId) async {
    final clean = hostId.trim();
    if (clean.isEmpty) return null;
    final uuid = SupabaseService.toUuid(clean);

    await _hydrateProfilesForIds({clean, if (uuid.isNotEmpty) uuid});
    final cached = _profileCache[clean] ?? _profileCache[uuid];
    if (cached == null) return null;

    final displayName = (cached['display_name'] ?? cached['full_name'] ?? '')
        .toString()
        .trim();
    final username = (cached['username'] ?? '').toString().trim();
    final avatarUrl = (cached['avatar_url'] ?? '').toString().trim();
    final resolvedId = (cached['id'] ?? cached['uid'] ?? clean).toString().trim();

    return {
      'id': resolvedId.isNotEmpty ? resolvedId : clean,
      'display_name': displayName.isNotEmpty ? displayName : username,
      'username': username,
      'avatar_url': avatarUrl,
    };
  }

  /// Checks whether the currently signed-in user is a Squad member (follower) of [hostId].
  Future<bool> _isCurrentUserInHostSquad(String hostId) async {
    final cleanHost = hostId.trim();
    if (cleanHost.isEmpty) return false;
    final currentUid = (SupabaseService.client.auth.currentUser?.id ??
            GamerAuthService().currentUid ??
            '')
        .trim();
    if (currentUid.isEmpty) return false;

    final currentUuid = SupabaseService.toUuid(currentUid).toLowerCase();
    final hostUuid = SupabaseService.toUuid(cleanHost).toLowerCase();
    if (currentUuid == hostUuid ||
        currentUid.toLowerCase() == cleanHost.toLowerCase()) {
      return false;
    }

    final hostIdFilter = {cleanHost, hostUuid}.where((e) => e.isNotEmpty).toList();
    final viewerIdFilter =
        {currentUid, currentUuid}.where((e) => e.isNotEmpty).toList();

    for (final table in const <String>['user_follows', 'follows']) {
      try {
        final rows = await SupabaseService.client
            .from(table)
            .select('follower_id')
            .inFilter('following_id', hostIdFilter)
            .inFilter('follower_id', viewerIdFilter)
            .limit(1);
        if (rows is List && rows.isNotEmpty) {
          return true;
        }
      } catch (_) {}
    }

    try {
      final cachedSquad = GamerSocialService().getCachedSquadMembers(cleanHost);
      if (cachedSquad != null) {
        for (final member in cachedSquad) {
          final mUid = member.uid.trim().toLowerCase();
          if (mUid == currentUid.toLowerCase() ||
              SupabaseService.toUuid(mUid).toLowerCase() == currentUuid) {
            return true;
          }
        }
      }
    } catch (_) {}

    return false;
  }

  /// Sends push & in-app notifications EXCLUSIVELY to the broadcaster's Squad members
  /// (users who joined the host's Squad / follow the host), invoking
  /// `NotificationService().sendNotification` which triggers the
  /// `send-push-notification` Supabase Edge Function (FCM HTTP v1).
  /// Non-squad users are NEVER notified, while the Live tab continues to list all active streams.
  /// Strictly deduplicated per `stream.id` and per `recipientUuid`.
  Future<void> _notifyFollowersAndAlliesOfLiveStream(
    LiveStreamModel stream,
  ) async {
    try {
      final streamId = stream.id.trim();
      final hostId = stream.hostId.trim();
      if (streamId.isEmpty || hostId.isEmpty) return;

      // Guard against duplicate dispatches for the same stream session
      if (!_notifiedStreamIds.add(streamId)) {
        return;
      }

      final hostUuid = SupabaseService.toUuid(hostId).toLowerCase();
      final rawHostLower = hostId.toLowerCase();
      final Set<String> recipientUuids = <String>{};

      void addCandidateRecipient(String? rawCandidate) {
        final clean = (rawCandidate ?? '').trim();
        if (clean.isEmpty) return;
        final candidateUuid = SupabaseService.toUuid(clean).toLowerCase();
        if (candidateUuid == hostUuid || clean.toLowerCase() == rawHostLower) {
          return;
        }
        recipientUuids.add(SupabaseService.toUuid(clean));
      }

      // Strictly collect ONLY the host's Squad members (`follower_id` where `following_id == host`).
      // Never notify Allies (`follower_id == host`) or random non-squad users (`user_fcm_tokens`).
      final hostIdFilter = {hostId, hostUuid}.where((e) => e.isNotEmpty).toList();
      for (final table in const <String>['user_follows', 'follows']) {
        try {
          final squadRows = await SupabaseService.client
              .from(table)
              .select('follower_id')
              .inFilter('following_id', hostIdFilter)
              .limit(200);

          for (final row in squadRows) {
            addCandidateRecipient(row['follower_id']?.toString());
          }
        } catch (_) {}
      }

      // Fallback to GamerSocialService.getSquadMembers if direct table query returned empty
      if (recipientUuids.isEmpty) {
        try {
          final squadMembers =
              await GamerSocialService().getSquadMembers(hostId);
          for (final member in squadMembers) {
            addCandidateRecipient(member.uid);
          }
        } catch (_) {}
      }

      if (recipientUuids.isEmpty) return;

      final notifTitle = '🔴 ${stream.hostName} is LIVE now!';
      final notifBody =
          '${stream.title} • Tap to watch ${stream.gameName} live stream!';

      for (final targetUuid in recipientUuids) {
        unawaited(
          NotificationService().sendNotification(
            userId: targetUuid,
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
      debugPrint('[LiveStreamService] notifySquad error: $e');
    }
  }
}
