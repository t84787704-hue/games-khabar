// ===============================================================================
// DM LOCK SERVICE — Per-User Direct Message Lock (`public.dm_locks`) & Enforcement
// File: lib/services/dm_lock_service.dart
// ===============================================================================

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'direct_message_service.dart';
import 'gamer_auth_service.dart';
import 'supabase_service.dart';

class DmLockState {
  final bool iLockedThem;
  final bool theyLockedMe;

  const DmLockState({
    required this.iLockedThem,
    required this.theyLockedMe,
  });

  bool get isEitherLocked => iLockedThem || theyLockedMe;
}

class DmLockedException implements Exception {
  final String message;

  const DmLockedException([
    this.message = 'Direct messages are locked for this user.',
  ]);

  @override
  String toString() => message;
}

class DmLockService {
  static final DmLockService _instance = DmLockService._internal();
  factory DmLockService() => _instance;
  DmLockService._internal();

  SupabaseClient get _client => SupabaseService.client;

  static final RegExp _uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static final Map<String, DmLockState> _lockStateCache = {};
  static final Map<String, DateTime> _lockStateCacheTime = {};

  static String _cacheKey(String myUuid, String otherUuid) =>
      '${myUuid.trim().toLowerCase()}::${otherUuid.trim().toLowerCase()}';

  /// Returns true if [error] represents the PostgreSQL `trg_enforce_dm_lock` exception (`42501` or `"Direct messages are locked"`).
  static bool isDmLockedError(Object? error) {
    if (error == null) return false;
    if (error is DmLockedException) return true;
    if (error is PostgrestException) {
      final code = (error.code ?? '').trim();
      final msg = error.message.toLowerCase();
      final details = (error.details ?? '').toString().toLowerCase();
      if (msg.contains('direct messages are locked') ||
          details.contains('direct messages are locked')) {
        return true;
      }
      if (code == '42501' &&
          (msg.contains('direct messages') || msg.contains('locked'))) {
        return true;
      }
    }
    final raw = error.toString().toLowerCase();
    return raw.contains('direct messages are locked');
  }

  Future<String> _resolveCurrentUserId([String? explicitMyId]) async {
    final authUid = _client.auth.currentUser?.id?.trim() ?? '';
    if (authUid.isNotEmpty && _uuidRegex.hasMatch(authUid)) {
      return authUid.toLowerCase();
    }
    final candidate = (explicitMyId != null && explicitMyId.trim().isNotEmpty)
        ? explicitMyId.trim()
        : (GamerAuthService().currentUid?.trim() ??
            GamerAuthService().currentGamer?.uid.trim() ??
            '');
    if (candidate.isEmpty) return '';
    if (_uuidRegex.hasMatch(candidate)) return candidate.toLowerCase();
    try {
      final resolved = await DirectMessageService()
          .resolveToTableId(candidate)
          .timeout(const Duration(seconds: 4), onTimeout: () => '');
      if (resolved.isNotEmpty && _uuidRegex.hasMatch(resolved)) {
        return resolved.toLowerCase();
      }
    } catch (_) {}
    return SupabaseService.toUuid(candidate).toLowerCase();
  }

  Future<String> _resolveOtherUserId(String otherUserId) async {
    final clean = otherUserId.trim();
    if (clean.isEmpty) return '';
    if (_uuidRegex.hasMatch(clean)) return clean.toLowerCase();
    try {
      final resolved = await DirectMessageService()
          .resolveToTableId(clean)
          .timeout(const Duration(seconds: 4), onTimeout: () => '');
      if (resolved.isNotEmpty && _uuidRegex.hasMatch(resolved)) {
        return resolved.toLowerCase();
      }
    } catch (_) {}
    return SupabaseService.toUuid(clean).toLowerCase();
  }

  DmLockState? getCachedLockState(String otherUserId, {String? myUserId}) {
    final rawMy = (myUserId != null && myUserId.trim().isNotEmpty)
        ? myUserId.trim()
        : (_client.auth.currentUser?.id ??
            GamerAuthService().currentUid ??
            GamerAuthService().currentGamer?.uid ??
            '');
    if (rawMy.isEmpty || otherUserId.trim().isEmpty) return null;
    final myUuid = SupabaseService.toUuid(rawMy).toLowerCase();
    final otherUuid = SupabaseService.toUuid(otherUserId.trim()).toLowerCase();
    return _lockStateCache[_cacheKey(myUuid, otherUuid)];
  }

  /// Queries `public.dm_locks` for both directions:
  /// - `locker_id = myId AND locked_user_id = otherUserId` (`iLockedThem`)
  /// - `locker_id = otherUserId AND locked_user_id = myId` (`theyLockedMe`)
  Future<DmLockState> getLockState(
    String otherUserId, {
    String? myUserId,
    bool forceRefresh = false,
  }) async {
    final myUuid = await _resolveCurrentUserId(myUserId);
    final otherUuid = await _resolveOtherUserId(otherUserId);

    if (myUuid.isEmpty || otherUuid.isEmpty || myUuid == otherUuid) {
      return const DmLockState(iLockedThem: false, theyLockedMe: false);
    }

    final key = _cacheKey(myUuid, otherUuid);
    final cachedState = _lockStateCache[key];
    final cachedAt = _lockStateCacheTime[key];

    if (!forceRefresh &&
        cachedState != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt).inSeconds < 15) {
      return cachedState;
    }

    bool iLockedThem = cachedState?.iLockedThem ?? false;
    bool theyLockedMe = cachedState?.theyLockedMe ?? false;

    try {
      final rows = await _client
          .from('dm_locks')
          .select('locker_id, locked_user_id')
          .or(
            'and(locker_id.eq.$myUuid,locked_user_id.eq.$otherUuid),and(locker_id.eq.$otherUuid,locked_user_id.eq.$myUuid)',
          )
          .timeout(const Duration(seconds: 6));

      iLockedThem = false;
      theyLockedMe = false;
      for (final raw in (rows as List)) {
        if (raw is! Map) continue;
        final locker = (raw['locker_id'] ?? '').toString().trim().toLowerCase();
        final locked =
            (raw['locked_user_id'] ?? '').toString().trim().toLowerCase();
        if (locker == myUuid && locked == otherUuid) {
          iLockedThem = true;
        } else if (locker == otherUuid && locked == myUuid) {
          theyLockedMe = true;
        }
      }

      final state = DmLockState(
        iLockedThem: iLockedThem,
        theyLockedMe: theyLockedMe,
      );
      _lockStateCache[key] = state;
      _lockStateCacheTime[key] = DateTime.now();
      return state;
    } catch (e) {
      debugPrint('[DmLockService] getLockState fallback note: $e');
      // Fallback: check local/profile per-user permission cache if offline or slow network
      if (cachedState != null) {
        return cachedState;
      }
      final fallbackUnlockedByMe =
          DirectMessageService().isDmUnlockedForUserSync(
        ownerId: myUuid,
        targetUserId: otherUuid,
      );
      final fallbackUnlockedByThem =
          DirectMessageService().isDmUnlockedForUserSync(
        ownerId: otherUuid,
        targetUserId: myUuid,
      );
      return DmLockState(
        iLockedThem: !fallbackUnlockedByMe,
        theyLockedMe: !fallbackUnlockedByThem,
      );
    }
  }

  /// Upserts `{'locker_id': myId, 'locked_user_id': otherUserId}` on conflict `locker_id,locked_user_id`
  /// when [lockEnabled] is `true`, or deletes the row where `locker_id = myId` and `locked_user_id = otherUserId`
  /// when [lockEnabled] is `false`.
  Future<DmLockState> setDmLock({
    required String otherUserId,
    required bool lockEnabled,
    String? myUserId,
  }) async {
    final myUuid = await _resolveCurrentUserId(myUserId);
    final otherUuid = await _resolveOtherUserId(otherUserId);

    if (myUuid.isEmpty || otherUuid.isEmpty || myUuid == otherUuid) {
      return const DmLockState(iLockedThem: false, theyLockedMe: false);
    }

    final key = _cacheKey(myUuid, otherUuid);
    final previous = _lockStateCache[key];

    // Optimistic cache update
    final optimistic = DmLockState(
      iLockedThem: lockEnabled,
      theyLockedMe: previous?.theyLockedMe ?? false,
    );
    _lockStateCache[key] = optimistic;
    _lockStateCacheTime[key] = DateTime.now();

    try {
      if (lockEnabled) {
        await _client
            .from('dm_locks')
            .upsert(
              {
                'locker_id': myUuid,
                'locked_user_id': otherUuid,
              },
              onConflict: 'locker_id,locked_user_id',
            )
            .timeout(const Duration(seconds: 7));
      } else {
        await _client
            .from('dm_locks')
            .delete()
            .eq('locker_id', myUuid)
            .eq('locked_user_id', otherUuid)
            .timeout(const Duration(seconds: 7));
      }
    } catch (e) {
      debugPrint('[DmLockService] setDmLock Supabase error: $e');
      rethrow;
    }

    // Keep legacy privacy_settings synced in background without blocking
    unawaited(
      DirectMessageService().setDmUnlockedForUser(
        ownerId: myUuid,
        targetUserId: otherUuid,
        unlocked: !lockEnabled,
      ),
    );

    return getLockState(
      otherUuid,
      myUserId: myUuid,
      forceRefresh: true,
    );
  }

  /// Inserts a direct message into `public.direct_messages` (`sender_id`, `receiver_id`, `message`, `message_type`)
  /// and catches `PostgrestException` with code `'42501'` or message containing `'direct messages are locked'`,
  /// throwing a clean user-facing error: `"Direct messages are locked for this user."`
  Future<Map<String, dynamic>?> sendDirectMessage({
    required String receiverId,
    required String message,
    String messageType = 'text',
    Map<String, dynamic>? extraFields,
  }) async {
    final senderUuid = await _resolveCurrentUserId();
    final receiverUuid = await _resolveOtherUserId(receiverId);

    if (senderUuid.isEmpty || receiverUuid.isEmpty) {
      throw Exception('Unable to resolve sender or receiver account.');
    }

    final payload = <String, dynamic>{
      'sender_id': senderUuid,
      'receiver_id': receiverUuid,
      'message': message,
      'message_type': messageType,
      if (extraFields != null) ...extraFields,
    };

    try {
      final inserted = await _client
          .from('direct_messages')
          .insert(payload)
          .select()
          .maybeSingle()
          .timeout(const Duration(seconds: 10));

      return inserted != null ? Map<String, dynamic>.from(inserted) : payload;
    } on PostgrestException catch (pe) {
      final code = (pe.code ?? '').trim();
      final lowerMsg = pe.message.toLowerCase();
      final lowerDetails = (pe.details ?? '').toString().toLowerCase();
      if (code == '42501' ||
          lowerMsg.contains('direct messages are locked') ||
          lowerDetails.contains('direct messages are locked')) {
        // Update local cache so UI immediately reflects that the recipient locked DMs
        final key = _cacheKey(senderUuid, receiverUuid);
        final prev = _lockStateCache[key];
        _lockStateCache[key] = DmLockState(
          iLockedThem: prev?.iLockedThem ?? false,
          theyLockedMe: true,
        );
        _lockStateCacheTime[key] = DateTime.now();
        throw const DmLockedException(
          'Direct messages are locked for this user.',
        );
      }
      rethrow;
    } catch (e) {
      if (isDmLockedError(e)) {
        final key = _cacheKey(senderUuid, receiverUuid);
        final prev = _lockStateCache[key];
        _lockStateCache[key] = DmLockState(
          iLockedThem: prev?.iLockedThem ?? false,
          theyLockedMe: true,
        );
        _lockStateCacheTime[key] = DateTime.now();
        throw const DmLockedException(
          'Direct messages are locked for this user.',
        );
      }
      rethrow;
    }
  }
}
