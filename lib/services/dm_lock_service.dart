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

  /// Frontend DM lock restriction is disabled; always returns false on client.
  static bool isDmLockedError(Object? error) {
    return false;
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
    return const DmLockState(iLockedThem: false, theyLockedMe: false);
  }

  /// Direct messages are open for all users on the frontend.
  /// Always returns an unlocked [DmLockState] while keeping `public.dm_locks` untouched in the database.
  Future<DmLockState> getLockState(
    String otherUserId, {
    String? myUserId,
    bool forceRefresh = false,
  }) async {
    return const DmLockState(iLockedThem: false, theyLockedMe: false);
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
