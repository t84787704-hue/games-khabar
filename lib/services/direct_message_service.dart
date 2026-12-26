// ===============================================================================
// DIRECT MESSAGE SERVICE — User Resolution, Presence Heartbeat, Search & Chat
// File: lib/services/direct_message_service.dart
// ===============================================================================

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/chat_model.dart';
import '../models/gamer_user_model.dart';
import 'dm_group_chat_service.dart';
import 'dm_lock_service.dart';
import 'gamer_auth_service.dart';
import 'gamer_social_service.dart';
import 'notification_service.dart';
import 'r2_storage_service.dart';
import 'supabase_service.dart';

class DmAccessResult {
  final bool allowed;
  final bool isFriendOrAlly;
  final bool isTeamMember;
  final bool isUnlockedForUser;
  final bool recipientAllowsDirectMessages;
  final String reason;

  const DmAccessResult({
    required this.allowed,
    this.isFriendOrAlly = false,
    this.isTeamMember = false,
    this.isUnlockedForUser = true,
    this.recipientAllowsDirectMessages = true,
    this.reason = '',
  });

  bool get isFriendOrTeammate => isFriendOrAlly || isTeamMember;
}

class DirectMessageService {
  static final DirectMessageService _instance = DirectMessageService._internal();
  factory DirectMessageService() => _instance;
  DirectMessageService._internal();

  SupabaseClient get _client => SupabaseService.client;
  static final Map<String, String> _resolvedUuidCache = {};
  static final Map<String, Set<String>> _userAliasesCache = {};
  static final Set<String> _ensuredUserRecordIds = {};
  static final Map<String, List<ChatMessage>> _conversationMessagesCache = {};
  static final Map<String, Set<StreamController<List<ChatMessage>>>>
      _activeDmStreamControllers = {};
  static bool _dmCacheWarmedFromDisk = false;
  static const String _dmMessagesKeyPrefix = 'dm_messages_cache_v1_';
  static const String _dmMessagesIndexKey = 'dm_messages_cache_index_v1';
  static const int _maxCachedMessagesPerPair = 80;
  static const int _maxCachedPairsOnDisk = 40;
  static final Map<String, bool> _showOnlineLastSeenCache = {};
  static final Map<String, Map<String, bool>> _perUserDmPermissionsCache = {};
  static final Map<String, DmAccessResult> _dmAccessCache = {};
  static final Map<String, DateTime> _dmAccessCacheTime = {};
  static final Map<String, Map<String, dynamic>> _userProfileRowCache = {};
  static final Map<String, DateTime> _userProfileRowCacheTime = {};
  static final Map<String, Map<String, dynamic>> _presenceStatusCache = {};
  static final Map<String, DateTime> _presenceStatusCacheTime = {};
  static bool? _hasLegacyMessagesTable;
  static const String _dmPartnerLastReadKey = 'dm_partner_last_read_map_v1';
  static const String _dmHiddenMessagesKeyPrefix = 'dm_hidden_msg_ids_v1_';
  static const String _dmClearedConversationsKeyPrefix = 'dm_cleared_conv_utc_v1_';
  static final Map<String, DateTime> _dmPartnerLastReadUtc = {};
  static final Set<String> _readDirectMessageIds = {};
  static bool _dmReadStateLoaded = false;
  static String _loadedDeletionStateUserKey = '';
  static DateTime? _lastCloudDeletionSyncUtc;
  static final Set<String> _hiddenDirectMessageIds = {};
  static final Map<String, DateTime> _clearedConversationCutoffUtc = {};
  static final Map<String, DateTime> _genericClearedCutoffUtc = {};
  static final Map<String, Set<String>> _genericHiddenMessageIds = {};
  DateTime? _lastPresenceUpdateUtc;
  DateTime? _lastUnreadFetchUtc;

  static final ValueNotifier<int> unreadCountNotifier = ValueNotifier<int>(0);
  static final ValueNotifier<int> directUnreadCountNotifier =
      ValueNotifier<int>(0);
  static final ValueNotifier<int> groupUnreadCountNotifier =
      ValueNotifier<int>(0);
  static final ValueNotifier<int> conversationsRefreshNotifier =
      ValueNotifier<int>(0);
  static final ValueNotifier<String?> directPartnerReadEventNotifier =
      ValueNotifier<String?>(null);

  static final RegExp _placeholderUserNameRegex = RegExp(
    r'^(user|gamer|player)[_\-\s]?[a-f0-9]{4,}$',
    caseSensitive: false,
  );

  static bool isPlaceholderUserName(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return true;
    final lower = s.toLowerCase();
    if (lower == 'null' ||
        lower == 'undefined' ||
        lower == 'gamer' ||
        lower == 'player' ||
        lower == 'user' ||
        lower == 'unknown' ||
        lower == 'anonymous' ||
        lower == 'a gamer') {
      return true;
    }
    if (_uuidRegex.hasMatch(s)) return true;
    if (_placeholderUserNameRegex.hasMatch(s)) return true;
    return false;
  }

  static void requestConversationsRefresh() {
    conversationsRefreshNotifier.value = conversationsRefreshNotifier.value + 1;
  }

  static void syncUnreadCounts({int? directUnread, int? groupUnread}) {
    if (directUnread != null) {
      final safeDirect = directUnread < 0 ? 0 : directUnread;
      if (directUnreadCountNotifier.value != safeDirect) {
        directUnreadCountNotifier.value = safeDirect;
      }
    }
    if (groupUnread != null) {
      final safeGroup = groupUnread < 0 ? 0 : groupUnread;
      if (groupUnreadCountNotifier.value != safeGroup) {
        groupUnreadCountNotifier.value = safeGroup;
      }
    }
    final nextTotal =
        directUnreadCountNotifier.value + groupUnreadCountNotifier.value;
    if (unreadCountNotifier.value != nextTotal) {
      unreadCountNotifier.value = nextTotal;
    }
  }

  /// Synchronously records that a direct conversation with [otherUserId] was just opened/read
  /// so concurrent unread fetches never re-add stale badges and the Messages screen clears immediately.
  void markPartnerReadOptimistically(String otherUserId) {
    final clean = otherUserId.trim();
    if (clean.isEmpty) return;
    final cleanLower = clean.toLowerCase();
    final nowUtc = DateTime.now().toUtc();
    _dmPartnerLastReadUtc[cleanLower] = nowUtc;
    final detUuid = SupabaseService.toUuid(clean).toLowerCase();
    if (detUuid.isNotEmpty) {
      _dmPartnerLastReadUtc[detUuid] = nowUtc;
    }
    for (final k in _knownUuidsSync(clean)) {
      if (k.trim().isNotEmpty) {
        _dmPartnerLastReadUtc[k.trim().toLowerCase()] = nowUtc;
      }
    }
    unawaited(_saveDmReadStateToPrefs());
    directPartnerReadEventNotifier.value =
        '$cleanLower|${nowUtc.microsecondsSinceEpoch}';
  }

  static final RegExp _uuidRegex = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

  static const String voiceMessagesBucket = 'voice-messages';
  static const int onlineWindowMinutes = 3;

  /// Broadcast tick incremented whenever any user's presence/last-seen cache updates
  /// so Profile and Chat headers stay strictly in sync.
  static final ValueNotifier<int> presenceTickNotifier = ValueNotifier<int>(0);

  Map<String, dynamic>? getCachedPresenceStatus(String userId) {
    final clean = userId.trim();
    if (clean.isEmpty) return null;
    final lower = clean.toLowerCase();
    final direct = _presenceStatusCache[lower];
    if (direct != null) return Map<String, dynamic>.from(direct);
    final uuidKey = SupabaseService.toUuid(clean).toLowerCase();
    final byUuid = _presenceStatusCache[uuidKey];
    if (byUuid != null) return Map<String, dynamic>.from(byUuid);
    return null;
  }

  void _publishPresenceCache(
    Iterable<String> keys,
    Map<String, dynamic> statusResult,
  ) {
    final now = DateTime.now();
    bool wroteAny = false;
    for (final raw in keys) {
      final k = raw.trim().toLowerCase();
      if (k.isEmpty) continue;
      _presenceStatusCache[k] = Map<String, dynamic>.from(statusResult);
      _presenceStatusCacheTime[k] = now;
      wroteAny = true;
    }
    if (wroteAny) {
      presenceTickNotifier.value = presenceTickNotifier.value + 1;
    }
  }

  String? lastSendErrorMessage;

  Future<void> _ensureDmReadStateLoaded() async {
    if (_dmReadStateLoaded) return;
    _dmReadStateLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_dmPartnerLastReadKey);
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            final key = k.toString().trim().toLowerCase();
            final dt = DateTime.tryParse(v.toString())?.toUtc();
            if (key.isNotEmpty && dt != null) {
              final prev = _dmPartnerLastReadUtc[key];
              if (prev == null || dt.isAfter(prev)) {
                _dmPartnerLastReadUtc[key] = dt;
              }
            }
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _saveDmReadStateToPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final mapToSave = <String, String>{};
      _dmPartnerLastReadUtc.forEach((key, dt) {
        if (key.trim().isNotEmpty) {
          mapToSave[key.trim().toLowerCase()] = dt.toUtc().toIso8601String();
        }
      });
      await prefs.setString(_dmPartnerLastReadKey, jsonEncode(mapToSave));
    } catch (_) {}
  }

  bool _isDirectRowUnreadForMe(
    Map<String, dynamic> row, {
    required Set<String> myAliases,
    required Set<String> partnerCandidateIds,
    DateTime? latestMySentToPartnerUtc,
  }) {
    final parsed = ChatMessage.fromMap(row);
    if (parsed.isGroupMessage || parsed.isSilentGroupSync) return false;

    final sender = (row['sender_id'] ?? '').toString().trim();
    final receiver = (row['receiver_id'] ?? '').toString().trim();
    if (sender.isEmpty || receiver.isEmpty) return false;

    final senderLower = sender.toLowerCase();
    final receiverLower = receiver.toLowerCase();
    if (senderLower.startsWith('dm_group_') ||
        senderLower.startsWith('dmgrp_') ||
        receiverLower.startsWith('dm_group_') ||
        receiverLower.startsWith('dmgrp_') ||
        DmGroupChatService.isKnownGroupUuid(senderLower) ||
        DmGroupChatService.isKnownGroupUuid(receiverLower)) {
      return false;
    }

    if (myAliases.any((a) => a.toLowerCase() == senderLower)) return false;
    if (!myAliases.any((a) => a.toLowerCase() == receiverLower)) return false;

    final seenAtStr = (row['seen_at'] ?? '').toString().trim();
    final isReadFlag = row['is_read'] == true ||
        (seenAtStr.isNotEmpty && seenAtStr.toLowerCase() != 'null') ||
        parsed.isSeen;
    if (isReadFlag) return false;

    final rowIdLower = (row['id'] ?? parsed.id).toString().trim().toLowerCase();
    if (rowIdLower.isNotEmpty && _readDirectMessageIds.contains(rowIdLower)) {
      return false;
    }

    final msgUtc = parseToUtc(row['created_at']) ?? parsed.createdAt.toUtc();
    if (latestMySentToPartnerUtc != null &&
        !msgUtc.isAfter(
            latestMySentToPartnerUtc.add(const Duration(seconds: 1)))) {
      return false;
    }

    final candidateKeys = <String>{
      senderLower,
      SupabaseService.toUuid(senderLower).toLowerCase(),
      ...partnerCandidateIds.map((e) => e.trim().toLowerCase()),
    }..removeWhere((e) => e.isEmpty);

    for (final k in candidateKeys) {
      final lastRead = _dmPartnerLastReadUtc[k];
      if (lastRead != null &&
          !msgUtc.isAfter(lastRead.add(const Duration(seconds: 1)))) {
        return false;
      }
    }
    return true;
  }

  static String _normalizeIdForCache(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return '';
    final resolved = _resolvedUuidCache[clean] ??
        _resolvedUuidCache[clean.toLowerCase()] ??
        (_uuidRegex.hasMatch(clean) ? clean : SupabaseService.toUuid(clean));
    return resolved.trim().toLowerCase();
  }

  static String _pairCacheKey(String id1, String id2) {
    final a = id1.trim().toLowerCase();
    final b = id2.trim().toLowerCase();
    if (a.isEmpty || b.isEmpty) return '';
    return a.compareTo(b) <= 0 ? '$a::$b' : '$b::$a';
  }

  Set<String> _knownUuidsSync(String rawId) {
    final clean = rawId.trim();
    if (clean.isEmpty) return {};
    final set = <String>{};
    if (_uuidRegex.hasMatch(clean)) {
      set.add(clean);
      set.add(clean.toLowerCase());
    }
    final deterministic = SupabaseService.toUuid(clean);
    if (_uuidRegex.hasMatch(deterministic)) {
      set.add(deterministic);
      set.add(deterministic.toLowerCase());
    }
    final resolved =
        _resolvedUuidCache[clean] ?? _resolvedUuidCache[clean.toLowerCase()];
    if (resolved != null && _uuidRegex.hasMatch(resolved)) {
      set.add(resolved);
      set.add(resolved.toLowerCase());
    }
    final cachedAliases =
        _userAliasesCache[clean] ?? _userAliasesCache[clean.toLowerCase()];
    if (cachedAliases != null) {
      for (final a in cachedAliases) {
        if (_uuidRegex.hasMatch(a)) {
          set.add(a);
          set.add(a.toLowerCase());
        }
      }
    }
    return set;
  }

  /// Returns all known alias IDs (`auth.uid()`, `users.id`, `users.uid`, and
  /// deterministic UUID) cached for [rawId] so push notifications resolve FCM
  /// tokens reliably across direct and group fallback paths.
  List<String> knownUserAliasesSync(String rawId) {
    final clean = rawId.trim();
    if (clean.isEmpty) return const <String>[];
    final seenLower = <String>{};
    final out = <String>[];
    void addAlias(String val) {
      final t = val.trim();
      if (t.isEmpty) return;
      if (seenLower.add(t.toLowerCase())) {
        out.add(t);
      }
    }

    addAlias(clean);
    for (final alias in _knownUuidsSync(clean)) {
      addAlias(alias);
    }
    return out;
  }

  List<ChatMessage> getCachedMessages({
    required String userId1,
    required String userId2,
  }) {
    if (userId1.trim().isEmpty || userId2.trim().isEmpty) return const [];
    final candidates1 = <String>{
      userId1.trim().toLowerCase(),
      _normalizeIdForCache(userId1),
      ..._knownUuidsSync(userId1).map((e) => e.toLowerCase()),
    }..removeWhere((e) => e.isEmpty);
    final candidates2 = <String>{
      userId2.trim().toLowerCase(),
      _normalizeIdForCache(userId2),
      ..._knownUuidsSync(userId2).map((e) => e.toLowerCase()),
    }..removeWhere((e) => e.isEmpty);

    List<ChatMessage>? best;
    for (final c1 in candidates1) {
      for (final c2 in candidates2) {
        final key = _pairCacheKey(c1, c2);
        final cached = _conversationMessagesCache[key];
        if (cached != null &&
            cached.isNotEmpty &&
            (best == null || cached.length > best.length)) {
          best = cached;
        }
      }
    }
    return best != null ? List<ChatMessage>.unmodifiable(best) : const [];
  }

  void cacheMessagesForPair(
    String userId1,
    String userId2,
    List<ChatMessage> messages, {
    Set<String>? extraIds1,
    Set<String>? extraIds2,
    bool persistToPrefs = true,
    bool emitToActiveStreams = false,
  }) {
    final ids1 = <String>{
      userId1.trim().toLowerCase(),
      _normalizeIdForCache(userId1),
      ..._knownUuidsSync(userId1).map((e) => e.toLowerCase()),
      if (extraIds1 != null) ...extraIds1.map((e) => e.trim().toLowerCase()),
    }..removeWhere((e) => e.isEmpty);
    final ids2 = <String>{
      userId2.trim().toLowerCase(),
      _normalizeIdForCache(userId2),
      ..._knownUuidsSync(userId2).map((e) => e.toLowerCase()),
      if (extraIds2 != null) ...extraIds2.map((e) => e.trim().toLowerCase()),
    }..removeWhere((e) => e.isEmpty);

    final snapshot = List<ChatMessage>.unmodifiable(messages);
    final pairKeys = <String>{};
    for (final c1 in ids1) {
      for (final c2 in ids2) {
        if (c1 == c2) continue;
        final key = _pairCacheKey(c1, c2);
        if (key.isNotEmpty) {
          _conversationMessagesCache[key] = snapshot;
          pairKeys.add(key);
        }
      }
    }

    if (persistToPrefs) {
      final canonicalKey = _pairCacheKey(
        _normalizeIdForCache(userId1),
        _normalizeIdForCache(userId2),
      );
      if (canonicalKey.isNotEmpty) {
        unawaited(_saveCachedMessagesToPrefs(canonicalKey, snapshot));
      }
    }

    if (emitToActiveStreams && pairKeys.isNotEmpty) {
      final emitted = <StreamController<List<ChatMessage>>>{};
      for (final key in pairKeys) {
        final controllers = _activeDmStreamControllers[key];
        if (controllers == null) continue;
        for (final ctrl in List<StreamController<List<ChatMessage>>>.from(controllers)) {
          if (!ctrl.isClosed && emitted.add(ctrl)) {
            ctrl.add(snapshot);
          }
        }
      }
    }
  }

  Future<void> _saveCachedMessagesToPrefs(
    String pairKey,
    List<ChatMessage> messages,
  ) async {
    final cleanKey = pairKey.trim().toLowerCase();
    if (cleanKey.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final tail = messages.length > _maxCachedMessagesPerPair
          ? messages.sublist(messages.length - _maxCachedMessagesPerPair)
          : messages;
      await prefs.setString(
        '$_dmMessagesKeyPrefix$cleanKey',
        jsonEncode(tail.map((m) => m.toMap()).toList()),
      );

      final index = List<String>.from(
        prefs.getStringList(_dmMessagesIndexKey) ?? const <String>[],
      );
      index.remove(cleanKey);
      index.insert(0, cleanKey);
      while (index.length > _maxCachedPairsOnDisk) {
        final evicted = index.removeLast();
        unawaited(prefs.remove('$_dmMessagesKeyPrefix$evicted'));
      }
      await prefs.setStringList(_dmMessagesIndexKey, index);
    } catch (_) {}
  }

  /// Fast local disk lookup for a DM pair (`~3–8ms`), hydrating the in-memory
  /// cache so cold-start opens and notification taps render before any network call.
  Future<List<ChatMessage>> loadCachedMessagesFromPrefs({
    required String userId1,
    required String userId2,
  }) async {
    if (userId1.trim().isEmpty || userId2.trim().isEmpty) return const [];
    final inMemory = getCachedMessages(userId1: userId1, userId2: userId2);
    if (inMemory.isNotEmpty) return inMemory;

    final candidates1 = <String>{
      _normalizeIdForCache(userId1),
      userId1.trim().toLowerCase(),
      ..._knownUuidsSync(userId1).map((e) => e.toLowerCase()),
    }..removeWhere((e) => e.isEmpty);
    final candidates2 = <String>{
      _normalizeIdForCache(userId2),
      userId2.trim().toLowerCase(),
      ..._knownUuidsSync(userId2).map((e) => e.toLowerCase()),
    }..removeWhere((e) => e.isEmpty);

    try {
      final prefs = await SharedPreferences.getInstance();
      List<ChatMessage>? best;
      for (final c1 in candidates1) {
        for (final c2 in candidates2) {
          if (c1 == c2) continue;
          final pairKey = _pairCacheKey(c1, c2);
          final raw = prefs.getString('$_dmMessagesKeyPrefix$pairKey');
          if (raw == null || raw.trim().isEmpty) continue;
          final decoded = jsonDecode(raw);
          if (decoded is! List) continue;
          final parsed = <ChatMessage>[];
          for (final item in decoded) {
            if (item is Map) {
              final msg = ChatMessage.fromMap(Map<String, dynamic>.from(item));
              if (!msg.isGroupMessage && !msg.isSilentGroupSync) {
                parsed.add(msg);
              }
            }
          }
          parsed.sort((a, b) => a.createdAt.compareTo(b.createdAt));
          if (parsed.isNotEmpty &&
              (best == null || parsed.length > best.length)) {
            best = parsed;
          }
        }
      }
      if (best != null && best.isNotEmpty) {
        cacheMessagesForPair(
          userId1,
          userId2,
          best,
          persistToPrefs: false,
        );
        return List<ChatMessage>.unmodifiable(best);
      }
    } catch (_) {}
    return const [];
  }

  /// Warms up recent DM thread caches & local deletion state from SharedPreferences
  /// on app launch so opening any recent chat or notification has 0ms blank screen.
  Future<void> warmUpRecentCachesFromDisk() async {
    if (_dmCacheWarmedFromDisk) return;
    _dmCacheWarmedFromDisk = true;
    try {
      final uid = (_client.auth.currentUser?.id ??
              GamerAuthService().currentUid ??
              '')
          .trim();
      if (uid.isNotEmpty) {
        unawaited(_ensurePerUserDeletionStateLoaded(uid, false, true));
      }
      unawaited(_ensureDmReadStateLoaded());
      final prefs = await SharedPreferences.getInstance();
      final index =
          prefs.getStringList(_dmMessagesIndexKey) ?? const <String>[];
      for (final pairKey in index.take(16)) {
        if (_conversationMessagesCache.containsKey(pairKey)) continue;
        final raw = prefs.getString('$_dmMessagesKeyPrefix$pairKey');
        if (raw == null || raw.trim().isEmpty) continue;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! List) continue;
          final parsed = <ChatMessage>[];
          for (final item in decoded) {
            if (item is Map) {
              final msg = ChatMessage.fromMap(Map<String, dynamic>.from(item));
              if (!msg.isGroupMessage && !msg.isSilentGroupSync) {
                parsed.add(msg);
              }
            }
          }
          if (parsed.isNotEmpty) {
            parsed.sort((a, b) => a.createdAt.compareTo(b.createdAt));
            _conversationMessagesCache[pairKey] =
                List<ChatMessage>.unmodifiable(parsed);
          }
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Immediately hydrates an incoming push/notification message into local memory,
  /// disk cache, and any active DM stream so notification taps display instantly.
  void hydrateMessageFromNotification(ChatMessage message) {
    if (message.senderId.trim().isEmpty || message.receiverId.trim().isEmpty) {
      return;
    }
    if (message.isGroupMessage || message.isSilentGroupSync) return;
    _upsertMessageInCache(
      message,
      emitToActiveStreams: true,
      persistToPrefs: true,
    );
  }

  void _upsertMessageInCache(
    ChatMessage message, {
    bool emitToActiveStreams = true,
    bool persistToPrefs = true,
  }) {
    if (message.senderId.isEmpty || message.receiverId.isEmpty) return;
    final existing = List<ChatMessage>.from(
      getCachedMessages(
        userId1: message.senderId,
        userId2: message.receiverId,
      ),
    );
    int idx = message.id.isNotEmpty
        ? existing.indexWhere(
            (m) => m.id.toLowerCase() == message.id.toLowerCase(),
          )
        : -1;
    // Also deduplicate a notification-hydrated synthetic entry against the real DB row
    if (idx < 0 && message.message.trim().isNotEmpty) {
      final msgText = message.message.trim();
      final sNorm = _normalizeIdForCache(message.senderId);
      idx = existing.indexWhere((m) {
        final isNotifTemp = m.id.startsWith('notif_') || message.id.startsWith('notif_');
        if (!isNotifTemp) return false;
        return _normalizeIdForCache(m.senderId) == sNorm &&
            m.message.trim() == msgText &&
            m.createdAt.difference(message.createdAt).inSeconds.abs() <= 45;
      });
    }
    if (idx >= 0) {
      final prev = existing[idx];
      final preferIncomingId = !message.id.startsWith('notif_') &&
          message.id.isNotEmpty;
      final mergedDeleted =
          prev.isDeletedForEveryone || message.isDeletedForEveryone;
      existing[idx] = message.copyWith(
        id: preferIncomingId ? message.id : prev.id,
        isRead: prev.isRead || message.isRead,
        seenAt: prev.seenAt ?? message.seenAt,
        isDeletedForEveryone: mergedDeleted,
        deletedBy: prev.deletedBy ?? message.deletedBy,
      );
    } else {
      existing.add(message);
    }
    existing.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    cacheMessagesForPair(
      message.senderId,
      message.receiverId,
      existing,
      persistToPrefs: persistToPrefs,
      emitToActiveStreams: emitToActiveStreams,
    );
  }

  static String formatLastSeen(DateTime? lastSeenUtc, {bool isOnline = false}) {
    if (isOnline) return 'Online';
    if (lastSeenUtc == null) return 'Offline';
    final local = lastSeenUtc.toLocal();
    final now = DateTime.now();
    final diff = now.difference(local);
    if (diff.isNegative || diff.inSeconds < 60) return 'Last seen just now';
    if (diff.inMinutes >= 1 && diff.inMinutes < 60) {
      return 'Last seen ${diff.inMinutes}m ago';
    }
    final today = DateTime(now.year, now.month, now.day);
    final seenDay = DateTime(local.year, local.month, local.day);
    final dayDiff = today.difference(seenDay).inDays;
    final timeStr = DateFormat('hh:mm a').format(local);
    if (dayDiff == 0) return 'Last seen today at $timeStr';
    if (dayDiff == 1) return 'Last seen yesterday at $timeStr';
    if (dayDiff > 1 && dayDiff < 7) {
      return 'Last seen ${DateFormat('EEE').format(local)} at $timeStr';
    }
    if (local.year == now.year) {
      return 'Last seen ${DateFormat('dd MMM').format(local)} at $timeStr';
    }
    return 'Last seen ${DateFormat('dd MMM yyyy').format(local)}';
  }

  static String normalizeAvatarUrl(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    if (lower == 'null' || lower == 'undefined' || lower == 'none') return '';
    if (lower.startsWith('http://')) {
      return 'https://${trimmed.substring(7)}';
    }
    if (lower.startsWith('https://') ||
        lower.startsWith('preset:') ||
        lower.startsWith('data:image')) {
      return trimmed;
    }
    if (trimmed.startsWith('//')) return 'https:$trimmed';
    if (trimmed.startsWith('/storage/v1/object/public/')) {
      return '${SupabaseService.supabaseUrl}$trimmed';
    }
    if (trimmed.startsWith('storage/v1/object/public/')) {
      return '${SupabaseService.supabaseUrl}/$trimmed';
    }
    var cleanPath = trimmed.replaceFirst(RegExp(r'^/+'), '');
    if (cleanPath.startsWith('avatars/')) {
      cleanPath = cleanPath.substring('avatars/'.length);
    }
    try {
      return SupabaseService.client.storage
          .from(SupabaseService.bucketAvatars)
          .getPublicUrl(cleanPath);
    } catch (_) {
      return trimmed;
    }
  }

  static String extractAvatarFromMap(Map<String, dynamic>? row) {
    if (row == null) return '';
    const avatarKeys = [
      'avatar_url',
      'avatar',
      'photoUrl',
      'photo_url',
      'user_avatar',
      'profile_pic',
      'profile_image',
      'profile_photo',
      'image_url',
      'picture',
    ];
    for (final key in avatarKeys) {
      final normalized = normalizeAvatarUrl(row[key]?.toString());
      if (normalized.isNotEmpty) return normalized;
    }
    for (final metaKey in ['user_metadata', 'raw_user_meta_data']) {
      final meta = row[metaKey];
      if (meta is Map) {
        for (final key in avatarKeys) {
          final normalized = normalizeAvatarUrl(meta[key]?.toString());
          if (normalized.isNotEmpty) return normalized;
        }
      }
    }
    return '';
  }

  static DateTime? parseToUtc(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw.toUtc();
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw, isUtc: true);
    final str = raw.toString().trim();
    if (str.isEmpty) return null;
    final hasTz = str.endsWith('Z') ||
        str.endsWith('z') ||
        RegExp(r'[+-]\d{2}(:?\d{2})?$').hasMatch(str);
    final normalized = hasTz ? str : '${str.replaceFirst(' ', 'T')}Z';
    return (DateTime.tryParse(normalized) ?? DateTime.tryParse(str))?.toUtc();
  }

  static bool isTimestampRecentlyActive(
    DateTime? timestampUtc, {
    int windowMinutes = onlineWindowMinutes,
  }) {
    if (timestampUtc == null) return false;
    final diffSeconds =
        DateTime.now().toUtc().difference(timestampUtc.toUtc()).inSeconds;
    return diffSeconds >= -300 && diffSeconds <= (windowMinutes * 60);
  }

  static bool parsePrivacyFlag(dynamic val, {required bool defaultValue}) {
    if (val == null) return defaultValue;
    if (val is bool) return val;
    if (val is num) return val != 0;
    if (val is String) {
      final s = val.trim().toLowerCase();
      if (s == 'true' || s == '1' || s == 't' || s == 'yes') return true;
      if (s == 'false' || s == '0' || s == 'f' || s == 'no') return false;
    }
    return defaultValue;
  }

  static bool extractShowOnlineLastSeen(
    Map<String, dynamic>? row, {
    bool defaultValue = true,
  }) {
    if (row == null) return defaultValue;
    if (row.containsKey('show_online_last_seen') &&
        row['show_online_last_seen'] != null) {
      return parsePrivacyFlag(
        row['show_online_last_seen'],
        defaultValue: defaultValue,
      );
    }
    if (row.containsKey('showOnlineLastSeen') &&
        row['showOnlineLastSeen'] != null) {
      return parsePrivacyFlag(
        row['showOnlineLastSeen'],
        defaultValue: defaultValue,
      );
    }
    if (row['privacy_settings'] is Map) {
      final priv = Map<String, dynamic>.from(row['privacy_settings']);
      if (priv.containsKey('show_online_last_seen') &&
          priv['show_online_last_seen'] != null) {
        return parsePrivacyFlag(
          priv['show_online_last_seen'],
          defaultValue: defaultValue,
        );
      }
    }
    return defaultValue;
  }

  static bool extractAllowDirectMessages(
    Map<String, dynamic>? row, {
    bool defaultValue = true,
  }) {
    if (row == null) return defaultValue;
    if (row.containsKey('allow_direct_messages') &&
        row['allow_direct_messages'] != null) {
      return parsePrivacyFlag(
        row['allow_direct_messages'],
        defaultValue: defaultValue,
      );
    }
    if (row.containsKey('allowDirectMessages') &&
        row['allowDirectMessages'] != null) {
      return parsePrivacyFlag(
        row['allowDirectMessages'],
        defaultValue: defaultValue,
      );
    }
    if (row['privacy_settings'] is Map) {
      final priv = Map<String, dynamic>.from(row['privacy_settings']);
      if (priv.containsKey('allow_direct_messages') &&
          priv['allow_direct_messages'] != null) {
        return parsePrivacyFlag(
          priv['allow_direct_messages'],
          defaultValue: defaultValue,
        );
      }
    }
    return defaultValue;
  }

  bool? getCachedShowOnlineLastSeen(String userId) {
    final clean = userId.trim();
    if (clean.isEmpty) return null;
    final key = _normalizeIdForCache(clean);
    return _showOnlineLastSeenCache[key] ??
        _showOnlineLastSeenCache[clean.toLowerCase()];
  }

  void cacheShowOnlineLastSeen(String userId, bool show) {
    final clean = userId.trim();
    if (clean.isEmpty) return;
    _showOnlineLastSeenCache[clean.toLowerCase()] = show;
    final norm = _normalizeIdForCache(clean);
    if (norm.isNotEmpty) {
      _showOnlineLastSeenCache[norm] = show;
    }
  }

  static Map<String, bool> extractDmUserPermissionsMap(Map<String, dynamic>? row) {
    final result = <String, bool>{};
    if (row == null) return result;
    dynamic rawMap = row['dm_user_permissions'];
    if (rawMap == null && row['privacy_settings'] is Map) {
      rawMap = (row['privacy_settings'] as Map)['dm_user_permissions'];
    }
    if (rawMap is Map) {
      rawMap.forEach((k, v) {
        final key = k.toString().trim().toLowerCase();
        if (key.isNotEmpty) {
          result[key] = parsePrivacyFlag(v, defaultValue: true);
          final uuidKey = SupabaseService.toUuid(key).toLowerCase();
          result[uuidKey] = parsePrivacyFlag(v, defaultValue: true);
        }
      });
    }
    return result;
  }

  Future<Map<String, bool>> getOwnerPerUserDmPermissions(
    String ownerId, {
    bool forceRefresh = false,
  }) async {
    final clean = ownerId.trim();
    if (clean.isEmpty) return {};
    final ownerUuid = SupabaseService.toUuid(clean).toLowerCase();
    if (!forceRefresh && _perUserDmPermissionsCache.containsKey(ownerUuid)) {
      return Map<String, bool>.from(_perUserDmPermissionsCache[ownerUuid]!);
    }

    final merged = <String, bool>{};

    // 1. Load local cached copy first for instant resilience
    try {
      final prefs = await SharedPreferences.getInstance();
      final localJson = prefs.getString('dm_user_permissions_$ownerUuid');
      if (localJson != null && localJson.isNotEmpty) {
        final decoded = jsonDecode(localJson);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            final key = k.toString().trim().toLowerCase();
            if (key.isNotEmpty) {
              merged[key] = parsePrivacyFlag(v, defaultValue: true);
            }
          });
        }
      }
    } catch (_) {}

    // 2. Fetch from public.profiles and public.users with bounded timeout
    try {
      final results = await Future.wait<Map<String, dynamic>?>([
        _client
            .from('profiles')
            .select('privacy_settings')
            .eq('id', ownerUuid)
            .maybeSingle()
            .timeout(const Duration(seconds: 5))
            .catchError((_) => null),
        _client
            .from('users')
            .select('privacy_settings')
            .eq('id', ownerUuid)
            .maybeSingle()
            .timeout(const Duration(seconds: 5))
            .catchError((_) => null),
      ]);
      if (results[1] != null) {
        merged.addAll(extractDmUserPermissionsMap(results[1]));
      }
      if (results[0] != null) {
        merged.addAll(extractDmUserPermissionsMap(results[0]));
      }
    } catch (_) {}

    // 3. Also query public.dm_locks where locker_id = ownerUuid so database-level locks are authoritative
    try {
      final dmLockRows = await _client
          .from('dm_locks')
          .select('locked_user_id')
          .eq('locker_id', ownerUuid)
          .timeout(const Duration(seconds: 5));
      for (final raw in (dmLockRows as List)) {
        if (raw is! Map) continue;
        final lockedUid =
            (raw['locked_user_id'] ?? '').toString().trim().toLowerCase();
        if (lockedUid.isNotEmpty) {
          merged[lockedUid] = false;
          merged[SupabaseService.toUuid(lockedUid).toLowerCase()] = false;
        }
      }
    } catch (_) {}

    _perUserDmPermissionsCache[ownerUuid] = merged;
    return Map<String, bool>.from(merged);
  }

  bool isDmUnlockedForUserSync({
    required String ownerId,
    required String targetUserId,
  }) {
    return true;
  }

  Future<bool> setDmUnlockedForUser({
    required String ownerId,
    required String targetUserId,
    required bool unlocked,
  }) async {
    final cleanOwner = ownerId.trim();
    final cleanTarget = targetUserId.trim();
    if (cleanOwner.isEmpty || cleanTarget.isEmpty) return false;

    final canonicalOwner = await resolveToTableId(cleanOwner);
    final canonicalTarget = await resolveToTableId(cleanTarget);
    final ownerUuid = SupabaseService.toUuid(
      canonicalOwner.isNotEmpty ? canonicalOwner : cleanOwner,
    ).toLowerCase();
    final targetUuid = SupabaseService.toUuid(
      canonicalTarget.isNotEmpty ? canonicalTarget : cleanTarget,
    ).toLowerCase();

    final currentMap = await getOwnerPerUserDmPermissions(ownerUuid);
    currentMap[targetUuid] = unlocked;
    currentMap[cleanTarget.toLowerCase()] = unlocked;
    _perUserDmPermissionsCache[ownerUuid] = Map<String, bool>.from(currentMap);

    // Clear cached DM access checks involving ownerUuid
    _dmAccessCache.removeWhere((k, _) => k.contains(ownerUuid));
    _dmAccessCacheTime.removeWhere((k, _) => k.contains(ownerUuid));

    // Persist locally immediately
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'dm_user_permissions_$ownerUuid',
        jsonEncode(currentMap),
      );
    } catch (_) {}

    // Persist to public.profiles and public.users privacy_settings JSONB
    bool persistedRemote = false;
    for (final table in ['profiles', 'users']) {
      try {
        final existingRow = await _client
            .from(table)
            .select('privacy_settings')
            .eq('id', ownerUuid)
            .maybeSingle()
            .timeout(const Duration(seconds: 6));
        final Map<String, dynamic> privMap =
            (existingRow != null && existingRow['privacy_settings'] is Map)
                ? Map<String, dynamic>.from(existingRow['privacy_settings'])
                : <String, dynamic>{};
        final Map<String, dynamic> dmPerms =
            (privMap['dm_user_permissions'] is Map)
                ? Map<String, dynamic>.from(privMap['dm_user_permissions'])
                : <String, dynamic>{};
        dmPerms[targetUuid] = unlocked;
        dmPerms[cleanTarget.toLowerCase()] = unlocked;
        privMap['dm_user_permissions'] = dmPerms;

        await _client
            .from(table)
            .update({
              'privacy_settings': privMap,
              'updated_at': DateTime.now().toUtc().toIso8601String(),
            })
            .eq('id', ownerUuid)
            .timeout(const Duration(seconds: 6));
        persistedRemote = true;
      } catch (e) {
        debugPrint('[DMS] setDmUnlockedForUser ($table) note: $e');
      }
    }

    // 3. Authoritative database table public.dm_locks (upsert when locked, delete when unlocked)
    try {
      if (!unlocked) {
        await _client
            .from('dm_locks')
            .upsert(
              {
                'locker_id': ownerUuid,
                'locked_user_id': targetUuid,
              },
              onConflict: 'locker_id,locked_user_id',
            )
            .timeout(const Duration(seconds: 6));
      } else {
        await _client
            .from('dm_locks')
            .delete()
            .eq('locker_id', ownerUuid)
            .eq('locked_user_id', targetUuid)
            .timeout(const Duration(seconds: 6));
      }
      persistedRemote = true;
    } catch (e) {
      debugPrint('[DMS] setDmUnlockedForUser (dm_locks) note: $e');
    }

    return persistedRemote || true;
  }

  Future<bool> _areUsersFriendsOrAllies(
    String uuidA,
    String uuidB,
  ) async {
    if (uuidA.isEmpty || uuidB.isEmpty) return false;
    final a = SupabaseService.toUuid(uuidA).toLowerCase();
    final b = SupabaseService.toUuid(uuidB).toLowerCase();
    if (a == b) return true;

    try {
      final social = GamerSocialService();
      final cachedSquadB = social.getCachedSquadMembers(b);
      if (cachedSquadB != null &&
          cachedSquadB.any((u) => SupabaseService.toUuid(u.uid).toLowerCase() == a)) {
        return true;
      }
      final cachedAlliesB = social.getCachedAllies(b);
      if (cachedAlliesB != null &&
          cachedAlliesB.any((u) => SupabaseService.toUuid(u.uid).toLowerCase() == a)) {
        return true;
      }

      for (final table in ['user_follows', 'follows']) {
        try {
          final rows = await _client
              .from(table)
              .select('id')
              .or('and(follower_id.eq.$a,following_id.eq.$b),and(follower_id.eq.$b,following_id.eq.$a)')
              .limit(1)
              .timeout(const Duration(seconds: 5));
          if ((rows as List).isNotEmpty) return true;
          break;
        } catch (e) {
          final msg = e.toString().toLowerCase();
          if (msg.contains('42p01') || msg.contains('does not exist')) {
            continue;
          }
          break;
        }
      }
    } catch (_) {}
    return false;
  }

  Future<bool> _areUsersTeammates(
    String uuidA,
    String uuidB, {
    String? rawA,
    String? rawB,
  }) async {
    if (uuidA.isEmpty || uuidB.isEmpty) return false;
    final a = SupabaseService.toUuid(uuidA).toLowerCase();
    final b = SupabaseService.toUuid(uuidB).toLowerCase();
    if (a == b) return true;

    final setA = <String>{
      a,
      if (rawA != null && rawA.trim().isNotEmpty) rawA.trim().toLowerCase(),
    };
    final setB = <String>{
      b,
      if (rawB != null && rawB.trim().isNotEmpty) rawB.trim().toLowerCase(),
    };

    // 1. Check team_members table
    try {
      final tmRows = await _client
          .from('team_members')
          .select('team_id, user_id')
          .inFilter('user_id', [a, b])
          .timeout(const Duration(seconds: 5));
      final teamsForA = <String>{};
      final teamsForB = <String>{};
      for (final raw in (tmRows as List)) {
        if (raw is! Map) continue;
        final tId = (raw['team_id'] ?? '').toString().trim();
        final uId = SupabaseService.toUuid((raw['user_id'] ?? '').toString()).toLowerCase();
        if (tId.isEmpty) continue;
        if (uId == a) teamsForA.add(tId);
        if (uId == b) teamsForB.add(tId);
      }
      if (teamsForA.intersection(teamsForB).isNotEmpty) {
        return true;
      }
    } catch (_) {}

    // 2. Check teams table (leader_id / member_ids)
    try {
      final teamRows = await _client
          .from('teams')
          .select('id, leader_id, member_ids')
          .limit(100)
          .timeout(const Duration(seconds: 5));
      for (final raw in (teamRows as List)) {
        if (raw is! Map) continue;
        final members = <String>{};
        final leader = (raw['leader_id'] ?? '').toString().trim();
        if (leader.isNotEmpty) {
          members.add(leader.toLowerCase());
          members.add(SupabaseService.toUuid(leader).toLowerCase());
        }
        final rawList = raw['member_ids'];
        if (rawList is List) {
          for (final item in rawList) {
            final s = item?.toString().trim() ?? '';
            if (s.isNotEmpty) {
              members.add(s.toLowerCase());
              members.add(SupabaseService.toUuid(s).toLowerCase());
            }
          }
        }
        final hasA = members.intersection(setA).isNotEmpty;
        final hasB = members.intersection(setB).isNotEmpty;
        if (hasA && hasB) return true;
      }
    } catch (_) {}

    return false;
  }

  DmAccessResult? getCachedDmAccess({
    required String senderId,
    required String targetUserId,
  }) {
    final s = SupabaseService.toUuid(senderId.trim()).toLowerCase();
    final t = SupabaseService.toUuid(targetUserId.trim()).toLowerCase();
    if (s.isEmpty || t.isEmpty) return null;
    if (s == t) {
      return const DmAccessResult(
        allowed: false,
        reason: 'You cannot send a direct message to yourself.',
      );
    }
    return const DmAccessResult(
      allowed: true,
      isFriendOrAlly: true,
      isTeamMember: true,
      isUnlockedForUser: true,
      recipientAllowsDirectMessages: true,
      reason: '',
    );
  }

  /// Direct messages are open for all users regardless of friend, team, or non-friend status.
  Future<DmAccessResult> checkDmAccess({
    required String senderId,
    required String targetUserId,
    bool forceRefresh = false,
  }) async {
    final cleanSender = senderId.trim();
    final cleanTarget = targetUserId.trim();
    if (cleanSender.isEmpty || cleanTarget.isEmpty) {
      return const DmAccessResult(
        allowed: true,
        isFriendOrAlly: true,
        isTeamMember: true,
        isUnlockedForUser: true,
        recipientAllowsDirectMessages: true,
        reason: '',
      );
    }

    final senderUuid = SupabaseService.toUuid(cleanSender).toLowerCase();
    final targetUuid = SupabaseService.toUuid(cleanTarget).toLowerCase();

    if (senderUuid == targetUuid) {
      return const DmAccessResult(
        allowed: false,
        reason: 'You cannot send a direct message to yourself.',
      );
    }

    const result = DmAccessResult(
      allowed: true,
      isFriendOrAlly: true,
      isTeamMember: true,
      isUnlockedForUser: true,
      recipientAllowsDirectMessages: true,
      reason: '',
    );
    _dmAccessCache['$senderUuid->$targetUuid'] = result;
    _dmAccessCacheTime['$senderUuid->$targetUuid'] = DateTime.now();
    return result;
  }

  Future<bool> _fetchGlobalAllowDirectMessagesFlag(
    String targetUuid,
    String cleanId,
  ) async {
    return true;
  }

  Future<bool> canUserReceiveDirectMessages(
    String targetUserId, {
    String? senderId,
  }) async {
    final cleanTarget = targetUserId.trim();
    if (cleanTarget.isEmpty) return false;
    return true;
  }

  static bool evaluateOnlineStatus(
    Map<String, dynamic>? row, {
    DateTime? latestActivityUtc,
    int windowMinutes = onlineWindowMinutes,
  }) {
    if (!extractShowOnlineLastSeen(row, defaultValue: true)) {
      return false;
    }
    final bool explicitlyOffline =
        row != null && (row['is_online'] == false || row['isOnline'] == false);
    if (explicitlyOffline) {
      if (latestActivityUtc != null) {
        final diffSec =
            DateTime.now().toUtc().difference(latestActivityUtc.toUtc()).inSeconds;
        if (diffSec >= -60 && diffSec <= 35) return true;
      }
      return false;
    }
    if (isTimestampRecentlyActive(latestActivityUtc, windowMinutes: windowMinutes)) {
      return true;
    }
    if (row == null) return false;
    final lastSeenUtc = parseToUtc(
      row['last_seen'] ?? row['lastSeen'] ?? row['last_active'] ?? row['lastActive'],
    );
    if (lastSeenUtc != null) {
      return isTimestampRecentlyActive(lastSeenUtc, windowMinutes: windowMinutes);
    }
    final updatedAtUtc = parseToUtc(row['updated_at'] ?? row['updatedAt']);
    if (updatedAtUtc != null &&
        isTimestampRecentlyActive(updatedAtUtc, windowMinutes: windowMinutes)) {
      return true;
    }
    if (row['is_online'] == true || row['isOnline'] == true) return true;
    return false;
  }

  Future<void> setUserOffline({String? userId}) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final authUid = _client.auth.currentUser?.id ?? '';
    final gamerUid = GamerAuthService().currentGamer?.uid ?? '';
    final rawUid = (userId != null && userId.trim().isNotEmpty)
        ? userId.trim()
        : (gamerUid.isNotEmpty ? gamerUid : authUid);
    if (rawUid.isEmpty) return;

    try {
      final canonicalId = await resolveToTableId(rawUid);
      final targetId = canonicalId.isNotEmpty ? canonicalId : rawUid;
      final isUuid = _uuidRegex.hasMatch(targetId);

      Future<bool> tryUpdateTable(String table, Map<String, dynamic> payload) async {
        final attempts = <Future<dynamic> Function()>[
          if (isUuid)
            () => _client.from(table).update(payload).eq('id', targetId).select('id'),
          if (authUid.isNotEmpty &&
              _uuidRegex.hasMatch(authUid) &&
              authUid.toLowerCase() != targetId.toLowerCase())
            () => _client.from(table).update(payload).eq('id', authUid).select('id'),
          () => _client.from(table).update(payload).eq('uid', targetId).select('id'),
          if (rawUid.toLowerCase() != targetId.toLowerCase())
            () => _client.from(table).update(payload).eq('uid', rawUid).select('id'),
        ];

        for (final run in attempts) {
          try {
            final res = await run().timeout(const Duration(seconds: 5));
            if (res is List && res.isNotEmpty) {
              return true;
            }
          } catch (_) {}
        }
        return false;
      }

      bool updatedUsers = await tryUpdateTable('users', {
        'is_online': false,
        'last_seen': nowIso,
        'last_active': nowIso,
        'updated_at': nowIso,
      });
      if (!updatedUsers) {
        updatedUsers = await tryUpdateTable('users', {
          'is_online': false,
          'last_seen': nowIso,
          'updated_at': nowIso,
        });
      }
      if (!updatedUsers) {
        updatedUsers = await tryUpdateTable('users', {
          'last_seen': nowIso,
          'updated_at': nowIso,
        });
      }
      if (!updatedUsers) {
        await tryUpdateTable('users', {'updated_at': nowIso});
      }
      bool updatedProfiles = await tryUpdateTable('profiles', {
        'is_online': false,
        'last_seen': nowIso,
        'last_active': nowIso,
        'updated_at': nowIso,
      });
      if (!updatedProfiles) {
        await tryUpdateTable('profiles', {
          'is_online': false,
          'last_seen': nowIso,
          'updated_at': nowIso,
        });
      }
      _lastPresenceUpdateUtc = null;
      final nowUtc = DateTime.now().toUtc();
      final offlineKeys = <String>{
        rawUid,
        targetId,
        if (authUid.isNotEmpty) authUid,
        SupabaseService.toUuid(targetId),
      };
      for (final k in offlineKeys) {
        final low = k.trim().toLowerCase();
        _userProfileRowCache.remove(low);
        _userProfileRowCacheTime.remove(low);
      }
      _publishPresenceCache(offlineKeys, {
        'isOnline': false,
        'game': '',
        'lastSeen': nowUtc,
        'showOnlineLastSeen': true,
        'allowDirectMessages': true,
      });
    } catch (e) {
      debugPrint('[DMS] setUserOffline note: $e');
    }
  }

  Future<void> updateUserPresence({String? userId, bool force = false}) async {
    final currentGamer = GamerAuthService().currentGamer;
    final authMeta = _client.auth.currentUser?.userMetadata ?? {};
    final metaPrivacy = (authMeta['privacy_settings'] is Map)
        ? Map<String, dynamic>.from(authMeta['privacy_settings'])
        : <String, dynamic>{};
    final bool currentShowOnline = parsePrivacyFlag(
      metaPrivacy['show_online_last_seen'] ?? currentGamer?.showOnlineLastSeen,
      defaultValue: true,
    );
    // Pause/skip broadcasting live online presence when show_online_last_seen is false
    if (!currentShowOnline) {
      return;
    }

    final nowUtc = DateTime.now().toUtc();
    if (!force &&
        _lastPresenceUpdateUtc != null &&
        nowUtc.difference(_lastPresenceUpdateUtc!).inSeconds < 25) {
      return;
    }
    final authUid = _client.auth.currentUser?.id ?? '';
    final gamerUid = currentGamer?.uid ?? '';
    final rawUid = (userId != null && userId.trim().isNotEmpty)
        ? userId.trim()
        : (gamerUid.isNotEmpty ? gamerUid : authUid);
    if (rawUid.isEmpty) return;

    _lastPresenceUpdateUtc = nowUtc;
    final nowIso = nowUtc.toIso8601String();

    try {
      final canonicalId = await resolveToTableId(rawUid);
      final targetId = canonicalId.isNotEmpty ? canonicalId : rawUid;
      final isUuid = _uuidRegex.hasMatch(targetId);

      Future<bool> tryUpdateTable(String table, Map<String, dynamic> payload) async {
        final attempts = <Future<dynamic> Function()>[
          if (isUuid)
            () => _client.from(table).update(payload).eq('id', targetId).select('id'),
          if (authUid.isNotEmpty &&
              _uuidRegex.hasMatch(authUid) &&
              authUid.toLowerCase() != targetId.toLowerCase())
            () => _client.from(table).update(payload).eq('id', authUid).select('id'),
          () => _client.from(table).update(payload).eq('uid', targetId).select('id'),
          if (rawUid.toLowerCase() != targetId.toLowerCase())
            () => _client.from(table).update(payload).eq('uid', rawUid).select('id'),
        ];
        for (final run in attempts) {
          try {
            final res = await run().timeout(const Duration(seconds: 5));
            if (res is List && res.isNotEmpty) {
              return true;
            }
          } catch (_) {}
        }
        return false;
      }

      bool updatedUsers = await tryUpdateTable('users', {
        'last_seen': nowIso,
        'last_active': nowIso,
        'is_online': true,
        'updated_at': nowIso,
      });
      if (!updatedUsers) {
        updatedUsers = await tryUpdateTable('users', {
          'last_seen': nowIso,
          'is_online': true,
          'updated_at': nowIso,
        });
      }
      if (!updatedUsers) {
        updatedUsers = await tryUpdateTable('users', {
          'last_seen': nowIso,
          'updated_at': nowIso,
        });
      }
      if (!updatedUsers) {
        await tryUpdateTable('users', {'updated_at': nowIso});
      }
      bool updatedProfiles = await tryUpdateTable('profiles', {
        'last_seen': nowIso,
        'last_active': nowIso,
        'is_online': true,
        'updated_at': nowIso,
      });
      if (!updatedProfiles) {
        await tryUpdateTable('profiles', {
          'last_seen': nowIso,
          'is_online': true,
          'updated_at': nowIso,
        });
      }
      final onlineKeys = <String>{
        rawUid,
        targetId,
        if (authUid.isNotEmpty) authUid,
        SupabaseService.toUuid(targetId),
      };
      for (final k in onlineKeys) {
        final low = k.trim().toLowerCase();
        _userProfileRowCache.remove(low);
        _userProfileRowCacheTime.remove(low);
      }
      _publishPresenceCache(onlineKeys, {
        'isOnline': true,
        'game': '',
        'lastSeen': nowUtc,
        'showOnlineLastSeen': currentShowOnline,
        'allowDirectMessages': true,
      });
    } catch (e) {
      debugPrint('[DMS] updateUserPresence note: $e');
    }
  }

  Future<Map<String, dynamic>> fetchUserPresenceStatus(
    String otherUserId, {
    DateTime? latestMessageUtc,
    bool forceRefresh = false,
  }) async {
    final clean = otherUserId.trim();
    if (clean.isEmpty) {
      return {'isOnline': false, 'game': '', 'lastSeen': null};
    }

    final cacheKey = clean.toLowerCase();
    final cachedAt = _presenceStatusCacheTime[cacheKey];
    if (!forceRefresh &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt).inSeconds < 15 &&
        _presenceStatusCache.containsKey(cacheKey)) {
      return Map<String, dynamic>.from(_presenceStatusCache[cacheKey]!);
    }

    Map<String, dynamic>? userRow;
    final canonicalId = await resolveToTableId(clean);
    final lookupIds = <String>{if (canonicalId.isNotEmpty) canonicalId, clean};

    // Check in-memory profile row cache first if fresh (<15s)
    for (final candidate in lookupIds) {
      final rowTime = _userProfileRowCacheTime[candidate.toLowerCase()];
      if (!forceRefresh &&
          rowTime != null &&
          DateTime.now().difference(rowTime).inSeconds < 15 &&
          _userProfileRowCache.containsKey(candidate.toLowerCase())) {
        userRow = _userProfileRowCache[candidate.toLowerCase()];
        break;
      }
    }

    for (final candidate in lookupIds) {
      final isUuid = _uuidRegex.hasMatch(candidate);
      if (isUuid && userRow == null) {
        try {
          userRow = await _client
              .from('users')
              .select()
              .eq('id', candidate)
              .maybeSingle();
        } catch (_) {}
      }
      if (userRow == null) {
        try {
          userRow = await _client
              .from('users')
              .select()
              .eq('uid', candidate)
              .maybeSingle();
        } catch (_) {}
      }
      if (userRow != null) break;
    }

    String photo = extractAvatarFromMap(userRow);
    Map<String, dynamic>? profRowMatch;

    for (final candidate in lookupIds) {
      if (_uuidRegex.hasMatch(candidate)) {
        try {
          final profRow = await _client
              .from('profiles')
              .select()
              .eq('id', candidate)
              .maybeSingle();
          if (profRow != null) {
            profRowMatch = Map<String, dynamic>.from(profRow);
            userRow ??= profRowMatch;
            if (photo.isEmpty) photo = extractAvatarFromMap(profRowMatch);
            break;
          }
        } catch (_) {}
      }
    }

    final bool profShowsOnline =
        extractShowOnlineLastSeen(profRowMatch, defaultValue: true);
    final bool userShowsOnline =
        extractShowOnlineLastSeen(userRow, defaultValue: true);
    final bool showOnlineLastSeen = profShowsOnline && userShowsOnline;
    cacheShowOnlineLastSeen(clean, showOnlineLastSeen);
    if (canonicalId.isNotEmpty) {
      cacheShowOnlineLastSeen(canonicalId, showOnlineLastSeen);
    }

    final bool profAllowsDm =
        extractAllowDirectMessages(profRowMatch, defaultValue: true);
    final bool userAllowsDm =
        extractAllowDirectMessages(userRow, defaultValue: true);
    final bool allowDirectMessages = profAllowsDm && userAllowsDm;

    final perms = <String, bool>{
      ...extractDmUserPermissionsMap(userRow),
      ...extractDmUserPermissionsMap(profRowMatch),
    };
    if (perms.isNotEmpty) {
      final targetUuid = SupabaseService.toUuid(
        canonicalId.isNotEmpty ? canonicalId : clean,
      ).toLowerCase();
      _perUserDmPermissionsCache[targetUuid] = perms;
    }

    DateTime? recentPartnerActivityUtc =
        showOnlineLastSeen ? latestMessageUtc : null;
    if (showOnlineLastSeen && recentPartnerActivityUtc == null) {
      try {
        final queryId = canonicalId.isNotEmpty && _uuidRegex.hasMatch(canonicalId)
            ? canonicalId
            : (_uuidRegex.hasMatch(clean) ? clean : '');
        if (queryId.isNotEmpty) {
          final lastMsgRow = await _client
              .from('direct_messages')
              .select('created_at')
              .eq('sender_id', queryId)
              .order('created_at', ascending: false)
              .limit(1)
              .maybeSingle()
              .timeout(const Duration(seconds: 4));
          if (lastMsgRow != null) {
            recentPartnerActivityUtc = parseToUtc(lastMsgRow['created_at']);
          }
        }
      } catch (_) {}
    }

    DateTime? pickMostRecent(List<DateTime?> candidates) {
      DateTime? latest;
      final nowLimit = DateTime.now().toUtc().add(const Duration(minutes: 2));
      for (final dt in candidates) {
        if (dt == null) continue;
        final utc = dt.toUtc();
        if (utc.isAfter(nowLimit)) continue;
        if (latest == null || utc.isAfter(latest)) {
          latest = utc;
        }
      }
      return latest;
    }

    DateTime? extractRowPresenceUtc(Map<String, dynamic>? row) {
      if (row == null) return null;
      return pickMostRecent([
        parseToUtc(row['last_seen'] ?? row['lastSeen']),
        parseToUtc(row['last_active'] ?? row['lastActive']),
        parseToUtc(row['updated_at'] ?? row['updatedAt']),
      ]);
    }

    final DateTime? userRowPresenceUtc = extractRowPresenceUtc(userRow);
    final DateTime? profRowPresenceUtc = extractRowPresenceUtc(profRowMatch);

    final DateTime? explicitPresenceUtc = pickMostRecent([
      if (userRow != null) parseToUtc(userRow['last_seen'] ?? userRow['lastSeen']),
      if (userRow != null) parseToUtc(userRow['last_active'] ?? userRow['lastActive']),
      if (profRowMatch != null)
        parseToUtc(profRowMatch['last_seen'] ?? profRowMatch['lastSeen']),
      if (profRowMatch != null)
        parseToUtc(profRowMatch['last_active'] ?? profRowMatch['lastActive']),
      recentPartnerActivityUtc,
    ]);

    final DateTime? fallbackUpdatedAtUtc = pickMostRecent([
      if (userRow != null) parseToUtc(userRow['updated_at'] ?? userRow['updatedAt']),
      if (profRowMatch != null)
        parseToUtc(profRowMatch['updated_at'] ?? profRowMatch['updatedAt']),
    ]);

    final lastSeenUtc = showOnlineLastSeen
        ? (explicitPresenceUtc ?? fallbackUpdatedAtUtc)
        : null;

    // Pick the fresher row between `users` and `profiles` so an explicit offline
    // update on the newer row is never overridden by a stale `is_online=true` on
    // the older row, and vice versa.
    Map<String, dynamic>? fresherRow = userRow;
    Map<String, dynamic>? olderRow = profRowMatch;
    if (profRowMatch != null &&
        (userRow == null ||
            (profRowPresenceUtc != null &&
                (userRowPresenceUtc == null ||
                    profRowPresenceUtc.isAfter(userRowPresenceUtc))))) {
      fresherRow = profRowMatch;
      olderRow = userRow;
    }

    final bool fresherExplicitlyOffline = fresherRow != null &&
        (fresherRow['is_online'] == false || fresherRow['isOnline'] == false);
    final DateTime? fresherRowTs = extractRowPresenceUtc(fresherRow);
    final bool hasNewerPartnerMsgAfterOffline = recentPartnerActivityUtc != null &&
        (fresherRowTs == null ||
            recentPartnerActivityUtc.isAfter(
              fresherRowTs.add(const Duration(seconds: 5)),
            )) &&
        isTimestampRecentlyActive(recentPartnerActivityUtc);

    final bool mergedIsOnline;
    if (!showOnlineLastSeen) {
      mergedIsOnline = false;
    } else if (fresherExplicitlyOffline && !hasNewerPartnerMsgAfterOffline) {
      mergedIsOnline = false;
    } else {
      mergedIsOnline = evaluateOnlineStatus(
            fresherRow,
            latestActivityUtc: lastSeenUtc ?? recentPartnerActivityUtc,
          ) ||
          (!fresherExplicitlyOffline &&
              olderRow != null &&
              evaluateOnlineStatus(
                olderRow,
                latestActivityUtc: lastSeenUtc ?? recentPartnerActivityUtc,
              ));
    }

    final isOnline = mergedIsOnline;

    String game = '';
    if (userRow != null) {
      game = (userRow['primary_game'] ??
              userRow['selected_game'] ??
              userRow['selectedGame'] ??
              userRow['favorite_game'] ??
              userRow['favoriteGame'] ??
              userRow['game_name'] ??
              userRow['game'] ??
              '')
          .toString()
          .trim();
    }

    String resolvedName = '';
    for (final row in [userRow, profRowMatch]) {
      if (row == null) continue;
      for (final k in const [
        'full_name',
        'display_name',
        'displayName',
        'name',
        'username',
      ]) {
        final v = (row[k] ?? '').toString().trim();
        if (v.isNotEmpty &&
            v.toLowerCase() != 'null' &&
            v.toLowerCase() != 'gamer') {
          resolvedName = v;
          break;
        }
      }
      if (resolvedName.isNotEmpty) break;
    }

    if (userRow != null) {
      for (final candidate in lookupIds) {
        _userProfileRowCache[candidate.toLowerCase()] = userRow;
        _userProfileRowCacheTime[candidate.toLowerCase()] = DateTime.now();
      }
    }

    final statusResult = {
      'isOnline': isOnline,
      'game': game,
      'lastSeen': lastSeenUtc,
      'photo': photo,
      'name': resolvedName,
      'showOnlineLastSeen': showOnlineLastSeen,
      'allowDirectMessages': allowDirectMessages,
    };
    final cacheKeys = <String>{
      cacheKey,
      ...lookupIds,
      SupabaseService.toUuid(canonicalId.isNotEmpty ? canonicalId : clean),
    };
    _publishPresenceCache(cacheKeys, statusResult);
    return statusResult;
  }

  Future<List<GamerUser>> searchRegisteredUsers(
    String query, {
    String? currentUserId,
  }) async {
    final rawQuery = query.trim();
    if (rawQuery.isEmpty) return [];

    final cleanQuery = rawQuery.startsWith('@')
        ? rawQuery.substring(1).trim().toLowerCase()
        : rawQuery.toLowerCase();
    if (cleanQuery.isEmpty) return [];

    final myAuthUid = _client.auth.currentUser?.id ?? '';
    final myGamerUid = GamerAuthService().currentGamer?.uid ?? '';
    final effectiveMyUid = (currentUserId != null && currentUserId.isNotEmpty)
        ? currentUserId
        : (myGamerUid.isNotEmpty ? myGamerUid : myAuthUid);
    final myAliases = await getUserAliases(effectiveMyUid);
    if (myAuthUid.isNotEmpty) {
      myAliases.add(myAuthUid);
      myAliases.add(myAuthUid.toLowerCase());
    }
    if (myGamerUid.isNotEmpty) {
      myAliases.add(myGamerUid);
      myAliases.add(myGamerUid.toLowerCase());
    }

    final Map<String, GamerUser> matchedById = {};
    final isUuidQuery = _uuidRegex.hasMatch(cleanQuery);

    void collectRows(List<dynamic> rows) {
      for (final raw in rows) {
        if (raw is! Map) continue;
        final row = Map<String, dynamic>.from(raw);
        final rowId = (row['id'] ?? '').toString().trim();
        final rowUid = (row['uid'] ?? '').toString().trim();
        final canonicalId = rowId.isNotEmpty ? rowId : rowUid;
        if (canonicalId.isEmpty) continue;

        if (myAliases.any((a) =>
            a.toLowerCase() == canonicalId.toLowerCase() ||
            (rowId.isNotEmpty && a.toLowerCase() == rowId.toLowerCase()) ||
            (rowUid.isNotEmpty && a.toLowerCase() == rowUid.toLowerCase()))) {
          continue;
        }

        final user = GamerUser.fromMap(row, canonicalId);
        final extractedPhoto = extractAvatarFromMap(row);
        var normalizedUser = rowId.isNotEmpty && user.uid != rowId
            ? user.copyWith(uid: rowId)
            : user;
        if (extractedPhoto.isNotEmpty && normalizedUser.photoUrl != extractedPhoto) {
          normalizedUser = normalizedUser.copyWith(photoUrl: extractedPhoto);
        }

        final key = canonicalId.toLowerCase();
        final existing = matchedById[key];
        if (existing != null) {
          matchedById[key] = existing.copyWith(
            photoUrl: existing.photoUrl.isNotEmpty
                ? existing.photoUrl
                : normalizedUser.photoUrl,
            displayName: existing.displayName.isNotEmpty
                ? existing.displayName
                : normalizedUser.displayName,
            username: existing.username.isNotEmpty
                ? existing.username
                : normalizedUser.username,
          );
        } else {
          matchedById[key] = normalizedUser;
        }
      }
    }

    try {
      final orParts = <String>[
        'username.ilike.%$cleanQuery%',
        'display_name.ilike.%$cleanQuery%',
        'uid.ilike.%$cleanQuery%',
        'game_id.ilike.%$cleanQuery%',
        if (isUuidQuery) 'id.eq.$cleanQuery',
      ];
      final rows = await _client
          .from('users')
          .select()
          .or(orParts.join(','))
          .limit(25);
      collectRows(rows as List);
    } catch (_) {
      try {
        final orParts = <String>[
          'username.ilike.%$cleanQuery%',
          'display_name.ilike.%$cleanQuery%',
          if (isUuidQuery) 'id.eq.$cleanQuery',
        ];
        final rows = await _client
            .from('users')
            .select()
            .or(orParts.join(','))
            .limit(25);
        collectRows(rows as List);
      } catch (_) {}
    }

    if (matchedById.length < 10) {
      try {
        final recentUsers = await _client
            .from('users')
            .select()
            .order('created_at', ascending: false)
            .limit(100);
        final filtered = (recentUsers as List).where((raw) {
          if (raw is! Map) return false;
          final idStr = (raw['id'] ?? '').toString().toLowerCase();
          final uidStr = (raw['uid'] ?? '').toString().toLowerCase();
          final uname = (raw['username'] ?? '').toString().toLowerCase();
          final dname =
              (raw['display_name'] ?? raw['displayName'] ?? '').toString().toLowerCase();
          final gid = (raw['game_id'] ?? raw['gameId'] ?? '').toString().toLowerCase();
          return dname.contains(cleanQuery) ||
              uname.contains(cleanQuery) ||
              idStr.contains(cleanQuery) ||
              uidStr.contains(cleanQuery) ||
              gid.contains(cleanQuery);
        }).toList();
        collectRows(filtered);
      } catch (_) {}
    }

    try {
      final orParts = <String>[
        'username.ilike.%$cleanQuery%',
        'display_name.ilike.%$cleanQuery%',
        if (isUuidQuery) 'id.eq.$cleanQuery',
      ];
      final profileRows = await _client
          .from('profiles')
          .select()
          .or(orParts.join(','))
          .limit(20);
      collectRows(profileRows as List);
    } catch (_) {}

    return matchedById.values.toList();
  }

  Future<String> resolveToTableId(String idOrUid) async {
    final clean = idOrUid.trim();
    if (clean.isEmpty) return '';
    if (_resolvedUuidCache.containsKey(clean)) {
      return _resolvedUuidCache[clean]!;
    }

    final isUuid = _uuidRegex.hasMatch(clean);

    try {
      Map<String, dynamic>? row;
      if (isUuid) {
        try {
          row = await _client
              .from('users')
              .select('id, uid')
              .eq('id', clean)
              .maybeSingle();
        } catch (_) {}
      }
      if (row == null) {
        try {
          row = await _client
              .from('users')
              .select('id, uid')
              .eq('uid', clean)
              .maybeSingle();
        } catch (_) {}
      }
      if (row == null) {
        if (isUuid) {
          try {
            final profRow = await _client
                .from('profiles')
                .select()
                .eq('id', clean)
                .maybeSingle();
            if (profRow != null && profRow['id'] != null) {
              row = Map<String, dynamic>.from(profRow);
              unawaited(_syncProfileRowToUsersTable(row));
            }
          } catch (_) {}
        } else {
          try {
            final profRow = await _client
                .from('profiles')
                .select()
                .or('username.ilike.$clean,display_name.ilike.$clean')
                .limit(1)
                .maybeSingle();
            if (profRow != null && profRow['id'] != null) {
              row = Map<String, dynamic>.from(profRow);
              unawaited(_syncProfileRowToUsersTable(row));
            }
          } catch (_) {}
        }
      }

      if (row != null && row['id'] != null) {
        final tableId = row['id'].toString().trim();
        if (tableId.isNotEmpty) {
          _resolvedUuidCache[clean] = tableId;
          _resolvedUuidCache[tableId] = tableId;
          if (row['uid'] != null && row['uid'].toString().trim().isNotEmpty) {
            _resolvedUuidCache[row['uid'].toString().trim()] = tableId;
          }
          return tableId;
        }
      }
    } catch (e) {
      debugPrint('[DMS] resolveToTableId error: $e');
    }

    if (isUuid) {
      final res = clean.toLowerCase();
      _resolvedUuidCache[clean] = res;
      return res;
    }
    final fallback = SupabaseService.toUuid(clean);
    _resolvedUuidCache[clean] = fallback;
    return fallback;
  }

  Future<void> _syncProfileRowToUsersTable(Map<String, dynamic> profileRow) async {
    final rawId = (profileRow['id'] ?? profileRow['uid'] ?? '').toString().trim();
    if (rawId.isEmpty || !_uuidRegex.hasMatch(rawId)) return;

    try {
      final existing = await _client
          .from('users')
          .select('id')
          .eq('id', rawId)
          .maybeSingle();
      if (existing != null) return;

      final rawUsername = (profileRow['username'] ?? '').toString().trim();
      final rawDisplayName = (profileRow['display_name'] ??
              profileRow['displayName'] ??
              rawUsername)
          .toString()
          .trim();
      final shortId = rawId.length >= 8 ? rawId.substring(0, 8) : rawId;
      final cleanUsername =
          rawUsername.isNotEmpty ? rawUsername : 'user_$shortId';
      final cleanDisplayName =
          rawDisplayName.isNotEmpty ? rawDisplayName : cleanUsername;
      final rawEmail = (profileRow['email'] ?? '').toString().trim();
      final fallbackEmail = rawEmail.isNotEmpty
          ? rawEmail
          : '${cleanUsername.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '')}_$shortId@gamersid.local';
      final avatarUrl = extractAvatarFromMap(profileRow);

      final payload = <String, dynamic>{
        'id': rawId,
        'uid': rawId,
        'email': fallbackEmail,
        'username': cleanUsername,
        'display_name': cleanDisplayName,
        if (avatarUrl.isNotEmpty) 'avatar_url': avatarUrl,
        'favorite_game': (profileRow['favorite_game'] ??
                profileRow['game_name'] ??
                profileRow['game'] ??
                'BGMI')
            .toString(),
        'selected_rank':
            (profileRow['selected_rank'] ?? profileRow['rank'] ?? 'Bronze')
                .toString(),
      };

      await _client.from('users').upsert(payload, onConflict: 'id');
    } catch (e) {
      debugPrint('[DMS] _syncProfileRowToUsersTable note: $e');
    }
  }

  void markUserRecordEnsured(String userId) {
    final clean = userId.trim();
    if (clean.isEmpty) return;
    _ensuredUserRecordIds.add(clean);
    _ensuredUserRecordIds.add(clean.toLowerCase());
    if (_uuidRegex.hasMatch(clean)) {
      _resolvedUuidCache[clean] = clean;
      _resolvedUuidCache[clean.toLowerCase()] = clean.toLowerCase();
    }
  }

  Future<String> ensureUserRecordLinked(
    String userId, {
    String? fallbackDisplayName,
    String? fallbackPhotoUrl,
  }) async {
    final rawClean = userId.trim();
    if (rawClean.isEmpty) return '';
    if (_ensuredUserRecordIds.contains(rawClean) ||
        _ensuredUserRecordIds.contains(rawClean.toLowerCase())) {
      final cachedResolved = _resolvedUuidCache[rawClean] ??
          _resolvedUuidCache[rawClean.toLowerCase()];
      if (cachedResolved != null && cachedResolved.isNotEmpty) {
        return cachedResolved;
      }
      if (_uuidRegex.hasMatch(rawClean)) {
        return rawClean;
      }
    }

    final resolved = await resolveToTableId(userId);
    final candidateId = resolved.isNotEmpty ? resolved : rawClean;
    if (candidateId.isEmpty || !_uuidRegex.hasMatch(candidateId)) {
      return candidateId;
    }

    if (_ensuredUserRecordIds.contains(candidateId) ||
        _ensuredUserRecordIds.contains(candidateId.toLowerCase())) {
      return candidateId;
    }

    try {
      final userRow = await _client
          .from('users')
          .select('id')
          .eq('id', candidateId)
          .maybeSingle();
      if (userRow != null) {
        markUserRecordEnsured(candidateId);
        return candidateId;
      }

      Map<String, dynamic>? profRow;
      try {
        profRow = await _client
            .from('profiles')
            .select()
            .eq('id', candidateId)
            .maybeSingle();
      } catch (_) {}

      if (profRow != null) {
        await _syncProfileRowToUsersTable(Map<String, dynamic>.from(profRow));
        markUserRecordEnsured(candidateId);
        return candidateId;
      }

      if (fallbackDisplayName != null && fallbackDisplayName.trim().isNotEmpty) {
        final shortId =
            candidateId.length >= 8 ? candidateId.substring(0, 8) : candidateId;
        await _syncProfileRowToUsersTable({
          'id': candidateId,
          'uid': candidateId,
          'username': 'user_$shortId',
          'display_name': fallbackDisplayName.trim(),
          if (fallbackPhotoUrl != null && fallbackPhotoUrl.trim().isNotEmpty)
            'avatar_url': fallbackPhotoUrl.trim(),
        });
        markUserRecordEnsured(candidateId);
      }
    } catch (e) {
      debugPrint('[DMS] ensureUserRecordLinked note: $e');
    }
    return candidateId;
  }

  Future<Set<String>> getUserAliases(String idOrUid) async {
    final clean = idOrUid.trim();
    if (clean.isEmpty) return {};

    final cached =
        _userAliasesCache[clean] ?? _userAliasesCache[clean.toLowerCase()];
    if (cached != null && cached.isNotEmpty) {
      final result = Set<String>.from(cached);
      final currentAuthId = _client.auth.currentUser?.id;
      if (currentAuthId != null &&
          currentAuthId.isNotEmpty &&
          (result.contains(currentAuthId) ||
              result.contains(currentAuthId.toLowerCase()) ||
              clean == currentAuthId)) {
        result.add(currentAuthId);
        result.add(currentAuthId.toLowerCase());
      }
      return result;
    }

    final aliases = <String>{clean, clean.toLowerCase()};
    final isUuid = _uuidRegex.hasMatch(clean);

    final uuidFallback = SupabaseService.toUuid(clean);
    if (uuidFallback.isNotEmpty) {
      aliases.add(uuidFallback);
      aliases.add(uuidFallback.toLowerCase());
    }

    try {
      Map<String, dynamic>? row;
      if (isUuid) {
        try {
          row = await _client
              .from('users')
              .select('id, uid')
              .eq('id', clean)
              .maybeSingle();
        } catch (_) {}
      }
      if (row == null) {
        try {
          row = await _client
              .from('users')
              .select('id, uid')
              .eq('uid', clean)
              .maybeSingle();
        } catch (_) {}
      }
      if (row == null && isUuid) {
        try {
          final profRow = await _client
              .from('profiles')
              .select('id')
              .eq('id', clean)
              .maybeSingle();
          if (profRow != null && profRow['id'] != null) {
            row = {'id': profRow['id'], 'uid': profRow['id']};
          }
        } catch (_) {}
      }

      if (row != null) {
        if (row['id'] != null) {
          final idStr = row['id'].toString();
          aliases.add(idStr);
          aliases.add(idStr.toLowerCase());
          _resolvedUuidCache[clean] = idStr;
          _resolvedUuidCache[idStr] = idStr;
        }
        if (row['uid'] != null) {
          final uidStr = row['uid'].toString();
          aliases.add(uidStr);
          aliases.add(uidStr.toLowerCase());
          final uidUuid = SupabaseService.toUuid(uidStr);
          aliases.add(uidUuid);
          aliases.add(uidUuid.toLowerCase());
          if (row['id'] != null) {
            _resolvedUuidCache[uidStr] = row['id'].toString();
          }
        }
      }
    } catch (_) {}

    try {
      final currentAuthId = _client.auth.currentUser?.id;
      if (currentAuthId != null && currentAuthId.isNotEmpty) {
        if (aliases.contains(currentAuthId) ||
            aliases.contains(currentAuthId.toLowerCase()) ||
            clean == currentAuthId) {
          aliases.add(currentAuthId);
          aliases.add(currentAuthId.toLowerCase());
        }
      }
    } catch (_) {}

    for (final a in aliases) {
      if (a.isNotEmpty) {
        _userAliasesCache[a] = Set<String>.from(aliases);
      }
    }
    return aliases;
  }

  Future<String?> uploadChatImage({
    required File file,
    required String senderId,
  }) async {
    try {
      if (!await file.exists()) return null;
      final cleanSender =
          senderId.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
      final folder =
          cleanSender.isNotEmpty ? 'chat_images/$cleanSender' : 'chat_images';

      for (final bucket in [
        SupabaseService.bucketPosts,
        SupabaseService.bucketAvatars,
        SupabaseService.bucketScreenshots,
      ]) {
        final url = await SupabaseService.uploadFile(
          file: file,
          folder: folder,
          bucket: bucket,
        );
        if (url != null && url.trim().isNotEmpty) {
          return url.trim();
        }
      }
    } catch (e) {
      debugPrint('[DMS] uploadChatImage error: $e');
    }
    return null;
  }

  static String _resolveAudioMimeType(String extension) {
    switch (extension.trim().toLowerCase()) {
      case 'm4a':
      case 'mp4':
        return 'audio/mp4';
      case 'aac':
        return 'audio/aac';
      case 'mp3':
      case 'mpeg':
        return 'audio/mpeg';
      case 'wav':
        return 'audio/wav';
      case 'ogg':
      case 'oga':
        return 'audio/ogg';
      case 'opus':
        return 'audio/opus';
      case 'webm':
        return 'audio/webm';
      default:
        return 'audio/mp4';
    }
  }

  String _extractExactErrorDetails(Object error, {String? stage}) {
    String details = '';
    if (error is PostgrestException) {
      final parts = <String>[
        if (error.message.trim().isNotEmpty) error.message.trim(),
        if ((error.code ?? '').toString().trim().isNotEmpty) 'code: ${error.code}',
        if ((error.details ?? '').toString().trim().isNotEmpty &&
            error.details.toString().trim() != 'null')
          'details: ${error.details}',
        if ((error.hint ?? '').toString().trim().isNotEmpty &&
            error.hint.toString().trim() != 'null')
          'hint: ${error.hint}',
      ];
      details = parts.join(' | ');
    } else if (error is StorageException) {
      final parts = <String>[
        if (error.message.trim().isNotEmpty) error.message.trim(),
        if ((error.statusCode ?? '').toString().trim().isNotEmpty &&
            error.statusCode.toString().trim() != 'null')
          'status: ${error.statusCode}',
      ];
      details = parts.join(' | ');
    } else {
      details = error.toString().trim();
    }
    if (details.isEmpty) details = 'Unknown Supabase error';
    final prefix =
        (stage != null && stage.trim().isNotEmpty) ? '[${stage.trim()}] ' : '';
    debugPrint('[DMS] $prefix$details');
    return details;
  }

  Future<String?> _resolveAndValidateStorageUrl({
    required String bucket,
    required String storagePath,
  }) async {
    try {
      final rawPublicUrl =
          _client.storage.from(bucket).getPublicUrl(storagePath).trim();
      if (rawPublicUrl.isNotEmpty &&
          (rawPublicUrl.startsWith('http://') ||
              rawPublicUrl.startsWith('https://'))) {
        final uri = Uri.tryParse(rawPublicUrl);
        if (uri != null && uri.host.isNotEmpty) return rawPublicUrl;
      }
    } catch (e) {
      _extractExactErrorDetails(e, stage: 'getPublicUrl($bucket/$storagePath)');
    }

    try {
      final signedUrl = await _client.storage
          .from(bucket)
          .createSignedUrl(storagePath, 60 * 60 * 24 * 365);
      final cleanSigned = signedUrl.trim();
      if (cleanSigned.isNotEmpty &&
          (cleanSigned.startsWith('http://') ||
              cleanSigned.startsWith('https://'))) {
        return cleanSigned;
      }
    } catch (e) {
      _extractExactErrorDetails(
          e, stage: 'createSignedUrl($bucket/$storagePath)');
    }

    final constructed =
        '${SupabaseService.supabaseUrl}/storage/v1/object/public/$bucket/$storagePath';
    final uri = Uri.tryParse(constructed);
    if (uri != null && uri.host.isNotEmpty) return constructed;
    return null;
  }

  Future<String?> uploadVoiceMessage({
    required File file,
    required String senderId,
    Uint8List? audioBytes,
    String? customFileName,
  }) async {
    lastSendErrorMessage = null;
    try {
      if (!await file.exists()) {
        lastSendErrorMessage = 'Voice recording file not found at ${file.path}.';
        debugPrint('[DMS] uploadVoiceMessage error: $lastSendErrorMessage');
        return null;
      }
      final int fileLength = await file.length();
      if (fileLength <= 0) {
        lastSendErrorMessage = 'Voice recording file is empty (0 bytes).';
        debugPrint('[DMS] uploadVoiceMessage error: $lastSendErrorMessage');
        return null;
      }

      final Uint8List fileBytes =
          (audioBytes != null && audioBytes.isNotEmpty)
              ? audioBytes
              : await file.readAsBytes();
      if (fileBytes.isEmpty) {
        lastSendErrorMessage = 'Voice recording bytes are empty (0 bytes).';
        debugPrint('[DMS] uploadVoiceMessage error: $lastSendErrorMessage');
        return null;
      }

      const String ext = 'm4a';
      const String mimeType = 'audio/mp4';
      final cleanSender =
          senderId.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final rawName =
          (customFileName != null && customFileName.trim().isNotEmpty)
              ? customFileName.trim()
              : 'voice_${timestamp}_${fileBytes.length}.$ext';
      final fileName = rawName.toLowerCase().endsWith('.$ext')
          ? rawName
          : '${rawName.split('.').first}.$ext';
      final storagePath =
          cleanSender.isNotEmpty ? '$cleanSender/$fileName' : fileName;

      // 1. Primary upload: Cloudflare R2 as raw binary bytes (Uint8List) with Content-Type: audio/mp4
      try {
        final cloudflareUrl = await R2StorageService().uploadVoiceAudio(
          file: file,
          userId: cleanSender.isNotEmpty ? cleanSender : senderId,
          preReadBytes: fileBytes,
          customFileName: fileName,
        );
        if (cloudflareUrl.trim().isNotEmpty) {
          debugPrint(
              '[DMS] Voice uploaded to Cloudflare R2 -> ${cloudflareUrl.trim()}');
          return cloudflareUrl.trim();
        }
      } catch (r2Err) {
        _extractExactErrorDetails(
          r2Err,
          stage: 'Cloudflare R2 voice upload ($storagePath)',
        );
      }

      String? primaryErrorMsg;

      // 2. Fallback: Supabase Storage binary upload with Content-Type: audio/mp4
      try {
        await _client.storage.from(voiceMessagesBucket).uploadBinary(
              storagePath,
              fileBytes,
              fileOptions: const FileOptions(
                upsert: true,
                contentType: mimeType,
              ),
            );
        final resolvedUrl = await _resolveAndValidateStorageUrl(
          bucket: voiceMessagesBucket,
          storagePath: storagePath,
        );
        if (resolvedUrl != null && resolvedUrl.trim().isNotEmpty) {
          debugPrint(
              '[DMS] Voice uploaded to $voiceMessagesBucket/$storagePath -> $resolvedUrl');
          return resolvedUrl.trim();
        } else {
          primaryErrorMsg =
              'Uploaded to $voiceMessagesBucket/$storagePath but failed to resolve public/signed URL.';
          debugPrint('[DMS] $primaryErrorMsg');
        }
      } catch (primaryErr) {
        primaryErrorMsg = _extractExactErrorDetails(
          primaryErr,
          stage: 'voice-messages upload ($storagePath)',
        );
      }

      final fallbackPath = 'voice-messages/$storagePath';
      for (final fallbackBucket in [
        SupabaseService.bucketPosts,
        SupabaseService.bucketAvatars,
      ]) {
        try {
          await _client.storage.from(fallbackBucket).uploadBinary(
                fallbackPath,
                fileBytes,
                fileOptions: const FileOptions(
                  upsert: true,
                  contentType: mimeType,
                ),
              );
          final fallbackUrl = await _resolveAndValidateStorageUrl(
            bucket: fallbackBucket,
            storagePath: fallbackPath,
          );
          if (fallbackUrl != null && fallbackUrl.trim().isNotEmpty) {
            debugPrint(
                '[DMS] Voice uploaded via fallback $fallbackBucket/$fallbackPath -> $fallbackUrl');
            return fallbackUrl.trim();
          }
        } catch (fallbackErr) {
          _extractExactErrorDetails(
            fallbackErr,
            stage: 'fallback upload ($fallbackBucket/$fallbackPath)',
          );
        }
      }

      lastSendErrorMessage =
          primaryErrorMsg != null && primaryErrorMsg.isNotEmpty
              ? 'Storage upload/URL error: $primaryErrorMsg'
              : 'Failed to upload voice file or resolve storage URL.';
    } catch (e) {
      final exact = _extractExactErrorDetails(e, stage: 'uploadVoiceMessage');
      lastSendErrorMessage = 'Voice upload error: $exact';
    }
    return null;
  }

  Future<String?> uploadChatAudio({
    required File file,
    required String senderId,
    Uint8List? audioBytes,
    String? customFileName,
  }) =>
      uploadVoiceMessage(
        file: file,
        senderId: senderId,
        audioBytes: audioBytes,
        customFileName: customFileName,
      );

  String _describeSupabaseInsertError(Object error, {String? stage}) {
    if (DmLockService.isDmLockedError(error)) {
      return 'Direct messages are locked for this user.';
    }
    final exact = _extractExactErrorDetails(error, stage: stage ?? 'DB Insert');
    final lower = exact.toLowerCase();
    if (lower.contains('direct messages are locked')) {
      return 'Direct messages are locked for this user.';
    }
    if (lower.contains('42501') || lower.contains('row-level security')) {
      return 'RLS policy error: $exact';
    }
    if (lower.contains('23503') || lower.contains('foreign key constraint')) {
      return 'Foreign key error: $exact';
    }
    if (lower.contains('23514') || lower.contains('check constraint')) {
      return 'Check constraint error: $exact';
    }
    if (lower.contains('22p02') ||
        lower.contains('invalid input syntax for type uuid')) {
      return 'Invalid UUID error: $exact';
    }
    if (lower.contains('socketexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('network is unreachable') ||
        lower.contains('clientexception')) {
      return 'Network error: $exact';
    }
    if (lower.contains('timeout')) {
      return 'Timeout error: $exact';
    }
    return 'Database insert failed: $exact';
  }

  Future<ChatMessage?> sendMessageReturningRecord({
    required String senderId,
    required String receiverId,
    String message = '',
    String messageType = 'text',
    String? type,
    String? imageUrl,
    String? audioUrl,
    int? audioDurationSec,
    File? audioFile,
    String? replyToId,
    String? replyToText,
    String? replyToSenderId,
    String? replyToSenderName,
    String? replyToImageUrl,
    String? receiverDisplayName,
    String? receiverPhotoUrl,
    DateTime? clientCreatedAt,
    String? groupId,
    String? groupName,
    String? groupMessageId,
    String? senderName,
    String? senderAvatar,
    Map<String, dynamic>? groupSyncPayload,
    bool isSystemMessage = false,
    bool suppressPushNotification = false,
  }) async {
    lastSendErrorMessage = null;
    final cleanImageUrl = (imageUrl ?? '').trim();
    String cleanAudioUrl = (audioUrl ?? '').trim();
    final cleanMessage = message.trim();

    final requestedTypeRaw =
        ((type != null && type.trim().isNotEmpty) ? type : messageType)
            .trim()
            .toLowerCase();

    if (cleanAudioUrl.isEmpty && audioFile != null) {
      final uploadedAudio = await uploadVoiceMessage(
        file: audioFile,
        senderId: senderId,
      );
      if (uploadedAudio == null || uploadedAudio.trim().isEmpty) {
        lastSendErrorMessage ??=
            'Failed to upload voice message or resolve audio URL.';
        return null;
      }
      cleanAudioUrl = uploadedAudio.trim();
    }

    if (requestedTypeRaw == 'audio' && cleanAudioUrl.isEmpty) {
      lastSendErrorMessage =
          'Voice URL resolution failed: audio_url is empty after storage upload.';
      debugPrint('[DMS] $lastSendErrorMessage');
      return null;
    }

    if (cleanAudioUrl.isNotEmpty &&
        !cleanAudioUrl.startsWith('http://') &&
        !cleanAudioUrl.startsWith('https://')) {
      final resolved = await _resolveAndValidateStorageUrl(
        bucket: voiceMessagesBucket,
        storagePath: cleanAudioUrl,
      );
      if (resolved == null || resolved.isEmpty) {
        lastSendErrorMessage =
            'Invalid audio_url resolved from storage: "$cleanAudioUrl".';
        debugPrint('[DMS] $lastSendErrorMessage');
        return null;
      }
      cleanAudioUrl = resolved;
    }

    if (senderId.trim().isEmpty ||
        receiverId.trim().isEmpty ||
        (cleanMessage.isEmpty &&
            cleanImageUrl.isEmpty &&
            cleanAudioUrl.isEmpty)) {
      lastSendErrorMessage =
          'Missing senderId ($senderId), receiverId ($receiverId), or message content.';
      debugPrint('[DMS] $lastSendErrorMessage');
      return null;
    }

    try {
      final authUserId = _client.auth.currentUser?.id?.trim() ?? '';
      final isGroupMessageInsert =
          groupId != null && groupId.trim().isNotEmpty;

      String resolvedSender;
      String resolvedReceiver;

      final bool isVirtualGroupReceiver =
          isGroupMessageInsert &&
              DmGroupChatService.isKnownGroupUuid(receiverId.trim());

      if (isVirtualGroupReceiver && _uuidRegex.hasMatch(receiverId.trim())) {
        // Group virtual user record is already ensured by DmGroupChatService;
        // mark it ensured and only resolve sender if not already an auth UUID.
        markUserRecordEnsured(receiverId.trim());
        resolvedReceiver = receiverId.trim();
        if (authUserId.isNotEmpty && _uuidRegex.hasMatch(authUserId)) {
          markUserRecordEnsured(authUserId);
          resolvedSender = authUserId;
        } else {
          resolvedSender = await ensureUserRecordLinked(senderId);
        }
      } else {
        final results = await Future.wait<String>([
          ensureUserRecordLinked(
            authUserId.isNotEmpty ? authUserId : senderId,
          ),
          ensureUserRecordLinked(
            receiverId,
            fallbackDisplayName: receiverDisplayName,
            fallbackPhotoUrl: receiverPhotoUrl,
          ),
        ]);
        resolvedSender = results[0];
        resolvedReceiver = results[1];
      }

      final senderUuid =
          (authUserId.isNotEmpty && _uuidRegex.hasMatch(authUserId))
              ? authUserId
              : resolvedSender;
      final receiverUuid = resolvedReceiver;

      if (senderUuid.isEmpty ||
          receiverUuid.isEmpty ||
          !_uuidRegex.hasMatch(senderUuid) ||
          !_uuidRegex.hasMatch(receiverUuid)) {
        lastSendErrorMessage =
            'Invalid sender UUID ($senderUuid) or receiver UUID ($receiverUuid) for chat insert.';
        debugPrint('[DMS] $lastSendErrorMessage');
        return null;
      }

      if (!isGroupMessageInsert &&
          senderUuid.toLowerCase() == receiverUuid.toLowerCase()) {
        lastSendErrorMessage = 'You cannot send a message to yourself.';
        debugPrint('[DMS] Cannot send message to self');
        return null;
      }

      final createdUtc = (clientCreatedAt ?? DateTime.now()).toUtc();
      final nowUtcIso = createdUtc.toIso8601String();
      final effectiveType =
          cleanAudioUrl.isNotEmpty || requestedTypeRaw == 'audio'
              ? 'audio'
              : (cleanImageUrl.isNotEmpty
                  ? 'image'
                  : (requestedTypeRaw.isNotEmpty ? requestedTypeRaw : 'text'));

      final displayOrFallbackText = (cleanMessage.isNotEmpty &&
              cleanMessage != cleanAudioUrl &&
              cleanMessage != cleanImageUrl)
          ? cleanMessage
          : (cleanAudioUrl.isNotEmpty
              ? '🎤 Voice message'
              : (cleanImageUrl.isNotEmpty ? cleanImageUrl : ''));

      final encodedMessageText = ChatMessage.encodeMessageWithMetadata(
        cleanMessage: displayOrFallbackText,
        messageType: effectiveType,
        imageUrl: cleanImageUrl.isNotEmpty ? cleanImageUrl : null,
        audioUrl: cleanAudioUrl.isNotEmpty ? cleanAudioUrl : null,
        audioDurationSec: audioDurationSec,
        replyToId: replyToId,
        replyToText: replyToText,
        replyToSenderId: replyToSenderId,
        replyToSenderName: replyToSenderName,
        replyToImageUrl: replyToImageUrl,
        groupId: groupId,
        groupName: (groupName != null && groupName.trim().isNotEmpty)
            ? groupName.trim()
            : ((groupId != null &&
                    groupId.trim().isNotEmpty &&
                    receiverDisplayName != null &&
                    receiverDisplayName.trim().isNotEmpty)
                ? receiverDisplayName.trim()
                : null),
        groupMessageId: groupMessageId,
        senderName: senderName,
        senderAvatar: senderAvatar,
        groupSyncPayload: groupSyncPayload,
        isSystemMessage: isSystemMessage,
      );

      final basePayload = <String, dynamic>{
        'sender_id': senderUuid,
        'receiver_id': receiverUuid,
        'message': encodedMessageText,
        'message_type': effectiveType,
        'is_read': false,
        'created_at': nowUtcIso,
      };

      final replyFields = <String, dynamic>{
        if (replyToId != null && replyToId.trim().isNotEmpty)
          'reply_to_id': replyToId.trim(),
        if (replyToText != null && replyToText.trim().isNotEmpty)
          'reply_to_text': replyToText.trim(),
        if (replyToSenderId != null && replyToSenderId.trim().isNotEmpty)
          'reply_to_sender_id': replyToSenderId.trim(),
        if (replyToSenderName != null && replyToSenderName.trim().isNotEmpty)
          'reply_to_sender_name': replyToSenderName.trim(),
        if (replyToImageUrl != null && replyToImageUrl.trim().isNotEmpty)
          'reply_to_image_url': replyToImageUrl.trim(),
      };

      final extendedPayload = <String, dynamic>{
        ...basePayload,
        if (cleanImageUrl.isNotEmpty) 'image_url': cleanImageUrl,
        if (cleanAudioUrl.isNotEmpty) 'audio_url': cleanAudioUrl,
        if (audioDurationSec != null) 'audio_duration_sec': audioDurationSec,
        ...replyFields,
      };

      Map<String, dynamic>? insertedRow;
      bool inserted = false;
      Object? lastInsertError;
      String? lastInsertStage;

      bool blockedByDatabaseDmLock = false;
      bool abortedByForeignKey = false;

      Future<bool> tryInsertIntoTable(
        String tableName,
        Map<String, dynamic> payload,
        String stageLabel,
      ) async {
        try {
          final res = await _client
              .from(tableName)
              .insert(payload)
              .select()
              .maybeSingle();
          if (res != null) {
            insertedRow = Map<String, dynamic>.from(res);
          }
          debugPrint('[DMS] Insert succeeded ($stageLabel on public.$tableName)');
          return true;
        } catch (selectErr) {
          if (DmLockService.isDmLockedError(selectErr)) {
            blockedByDatabaseDmLock = true;
            lastInsertError = const DmLockedException(
              'Direct messages are locked for this user.',
            );
            lastInsertStage = '$stageLabel (public.$tableName)';
            return false;
          }
          final errStr = selectErr.toString().toLowerCase();
          final isFkError =
              errStr.contains('23503') || errStr.contains('foreign key');
          if (isFkError) {
            abortedByForeignKey = true;
          }
          if (tableName == 'messages' &&
              (errStr.contains('42p01') ||
                  errStr.contains('pgrst205') ||
                  errStr.contains('does not exist'))) {
            _hasLegacyMessagesTable = false;
          }
          final isSchemaOrConstraintError = isFkError ||
              errStr.contains('pgrst204') ||
              errStr.contains('pgrst205') ||
              errStr.contains('42703') ||
              errStr.contains('42p01') ||
              errStr.contains('42501') ||
              errStr.contains('22p02') ||
              errStr.contains('23514') ||
              errStr.contains('23502') ||
              errStr.contains('column') ||
              errStr.contains('check constraint') ||
              errStr.contains('row-level security') ||
              errStr.contains('relation');

          if (!isSchemaOrConstraintError) {
            try {
              await _client.from(tableName).insert(payload);
              debugPrint(
                  '[DMS] Insert without select() succeeded ($stageLabel on public.$tableName)');
              return true;
            } catch (plainErr) {
              if (DmLockService.isDmLockedError(plainErr)) {
                blockedByDatabaseDmLock = true;
                lastInsertError = const DmLockedException(
                  'Direct messages are locked for this user.',
                );
              } else {
                lastInsertError = plainErr;
              }
              lastInsertStage = '$stageLabel (public.$tableName)';
              _extractExactErrorDetails(plainErr, stage: lastInsertStage);
              return false;
            }
          } else {
            lastInsertError = selectErr;
            lastInsertStage = '$stageLabel (public.$tableName)';
            _extractExactErrorDetails(selectErr, stage: lastInsertStage);
            return false;
          }
        }
      }

      final candidateAttempts = <MapEntry<String, Map<String, dynamic>>>[];

      // Primary fast path: `base` has the exact standard columns of `public.direct_messages`
      // and embeds all metadata (groupId, groupMessageId, reply fields, media URLs) inside `message`,
      // so text/group messages succeed on the very first request without PGRST204 errors.
      if (cleanAudioUrl.isEmpty && cleanImageUrl.isEmpty) {
        candidateAttempts.add(MapEntry('base', basePayload));
        if (extendedPayload.length > basePayload.length) {
          candidateAttempts.add(MapEntry('extended', extendedPayload));
        }
      } else {
        if (extendedPayload.length > basePayload.length) {
          candidateAttempts.add(MapEntry('extended', extendedPayload));
        }
        if (cleanAudioUrl.isNotEmpty) {
          candidateAttempts.add(
            MapEntry('audio_no_type_col', {
              ...basePayload,
              'audio_url': cleanAudioUrl,
              if (audioDurationSec != null)
                'audio_duration_sec': audioDurationSec,
            }),
          );
          candidateAttempts.add(
            MapEntry('audio_with_text_message_type_and_cols', {
              ...basePayload,
              'message_type': 'text',
              'audio_url': cleanAudioUrl,
              if (audioDurationSec != null)
                'audio_duration_sec': audioDurationSec,
            }),
          );
        }
        if (cleanImageUrl.isNotEmpty) {
          candidateAttempts.add(
            MapEntry('image_col', {...basePayload, 'image_url': cleanImageUrl}),
          );
        }
        candidateAttempts.add(MapEntry('base', basePayload));
        if (effectiveType == 'audio') {
          candidateAttempts.add(
            MapEntry('base_text_fallback_for_audio', {
              ...basePayload,
              'message_type': 'text',
            }),
          );
        }
      }

      candidateAttempts.add(
        MapEntry('minimal_message_col', {
          'sender_id': senderUuid,
          'receiver_id': receiverUuid,
          'message': encodedMessageText,
          'is_read': false,
          'created_at': nowUtcIso,
        }),
      );

      for (final attempt in candidateAttempts) {
        if (inserted || blockedByDatabaseDmLock || abortedByForeignKey) break;
        inserted = await tryInsertIntoTable(
          'direct_messages',
          attempt.value,
          attempt.key,
        );
      }

      if (blockedByDatabaseDmLock) {
        lastSendErrorMessage = 'Direct messages are locked for this user.';
        return null;
      }

      if (!inserted &&
          abortedByForeignKey &&
          !DmGroupChatService.isKnownGroupUuid(receiverUuid)) {
        abortedByForeignKey = false;
        await _syncProfileRowToUsersTable({
          'id': receiverUuid,
          'uid': receiverUuid,
          'display_name': receiverDisplayName ?? 'Gamer',
          if (receiverPhotoUrl != null) 'avatar_url': receiverPhotoUrl,
        });
        for (final attempt in candidateAttempts) {
          if (inserted || blockedByDatabaseDmLock || abortedByForeignKey) break;
          inserted = await tryInsertIntoTable(
            'direct_messages',
            attempt.value,
            '${attempt.key}_after_fk_sync',
          );
        }
      }

      if (blockedByDatabaseDmLock) {
        lastSendErrorMessage = 'Direct messages are locked for this user.';
        return null;
      }

      if (!inserted &&
          !abortedByForeignKey &&
          _hasLegacyMessagesTable != false) {
        final messagesTablePayloads = <MapEntry<String, Map<String, dynamic>>>[
          MapEntry('messages_base', basePayload),
          if (effectiveType == 'audio')
            MapEntry('messages_text_type_fallback', {
              ...basePayload,
              'message_type': 'text',
            }),
          MapEntry('messages_minimal', {
            'sender_id': senderUuid,
            'receiver_id': receiverUuid,
            'message': encodedMessageText,
            'created_at': nowUtcIso,
          }),
        ];

        for (final attempt in messagesTablePayloads) {
          if (inserted ||
              blockedByDatabaseDmLock ||
              abortedByForeignKey ||
              _hasLegacyMessagesTable == false) {
            break;
          }
          inserted = await tryInsertIntoTable(
            'messages',
            attempt.value,
            attempt.key,
          );
          if (inserted) {
            _hasLegacyMessagesTable = true;
          }
        }
      }

      if (!inserted) {
        if (blockedByDatabaseDmLock ||
            DmLockService.isDmLockedError(lastInsertError)) {
          lastSendErrorMessage = 'Direct messages are locked for this user.';
          return null;
        }
        final errToReport =
            lastInsertError ?? Exception('All insert attempts failed.');
        lastSendErrorMessage = _describeSupabaseInsertError(
          errToReport,
          stage: lastInsertStage ?? 'public.direct_messages',
        );
        return null;
      }

      if (insertedRow == null) {
        final tablesToCheck = <String>[
          'direct_messages',
          if (_hasLegacyMessagesTable == true) 'messages',
        ];
        for (final tableName in tablesToCheck) {
          try {
            final fetched = await _client
                .from(tableName)
                .select()
                .eq('sender_id', senderUuid)
                .eq('receiver_id', receiverUuid)
                .order('created_at', ascending: false)
                .limit(1)
                .maybeSingle();
            if (fetched != null) {
              insertedRow = Map<String, dynamic>.from(fetched);
              break;
            }
          } catch (_) {}
        }
      }

      unawaited(updateUserPresence(userId: senderUuid, force: true));
      final bool isSilentSyncRow = groupSyncPayload != null &&
          groupSyncPayload.isNotEmpty &&
          cleanMessage == '[[DM_GROUP_SYNC]]';
      if (!suppressPushNotification && !isSilentSyncRow) {
        final currentGamer = GamerAuthService().currentGamer;
        final authMeta = _client.auth.currentUser?.userMetadata;
        String pickRealSenderName(List<dynamic> candidates) {
          for (final raw in candidates) {
            final s = (raw ?? '').toString().trim();
            if (!isPlaceholderUserName(s)) return s;
          }
          return 'Gamer';
        }
        final resolvedSenderName = pickRealSenderName([
          senderName,
          currentGamer?.displayName,
          currentGamer?.username,
          authMeta?['display_name'],
          authMeta?['full_name'],
          authMeta?['name'],
          authMeta?['username'],
        ]);
        final resolvedSenderAvatar = (senderAvatar != null &&
                senderAvatar.trim().isNotEmpty)
            ? senderAvatar.trim()
            : currentGamer?.photoUrl;
        final recipientAliases = <String>{
          ...knownUserAliasesSync(receiverId),
          ...knownUserAliasesSync(receiverUuid),
        }.where((e) => e.isNotEmpty).toList();
        final decodedPreview = ChatMessage.decodeEmbeddedMetadata(
          displayOrFallbackText,
        );
        final cleanPreviewText =
            (decodedPreview['cleanMessage'] ?? displayOrFallbackText)
                .toString()
                .trim();
        final String pushPreview = cleanAudioUrl.isNotEmpty
            ? '🎤 Voice message'
            : (cleanImageUrl.isNotEmpty
                ? (cleanPreviewText.isEmpty ||
                        cleanPreviewText == '📷 Photo' ||
                        cleanPreviewText.startsWith('http://') ||
                        cleanPreviewText.startsWith('https://')
                    ? '📷 Photo'
                    : '📷 $cleanPreviewText')
                : (cleanPreviewText.isNotEmpty
                    ? cleanPreviewText
                    : 'Sent you a message'));
        final cleanGroupId = (groupId ?? '').trim();
        if (cleanGroupId.isNotEmpty) {
          final cleanGroupName = (groupName != null && groupName.trim().isNotEmpty)
              ? groupName.trim()
              : ((receiverDisplayName != null &&
                      receiverDisplayName.trim().isNotEmpty)
                  ? receiverDisplayName.trim()
                  : 'Group Chat');
          unawaited(
            NotificationService().sendGroupMessagePushNotification(
              receiverId: receiverUuid,
              senderId: senderUuid,
              senderName: resolvedSenderName,
              senderAvatar: resolvedSenderAvatar,
              groupId: cleanGroupId,
              groupName: cleanGroupName,
              messagePreview: pushPreview,
              messageId: insertedRow?['id']?.toString(),
              groupMessageId: groupMessageId,
              isSystemMessage: isSystemMessage,
              recipientAliases: recipientAliases,
            ),
          );
        } else {
          unawaited(
            NotificationService().sendDirectMessagePushNotification(
              receiverId: receiverUuid,
              senderId: senderUuid,
              senderName: resolvedSenderName,
              senderAvatar: resolvedSenderAvatar,
              messagePreview: pushPreview,
              messageId: insertedRow?['id']?.toString(),
              recipientAliases: recipientAliases,
            ),
          );
        }
      }

      if (insertedRow != null) {
        var parsed = ChatMessage.fromMap(insertedRow!);
        if (cleanImageUrl.isNotEmpty && !parsed.hasImage) {
          parsed = parsed.copyWith(
            imageUrl: cleanImageUrl,
            messageType: effectiveType,
          );
        }
        if (cleanAudioUrl.isNotEmpty &&
            (!parsed.hasAudio || parsed.messageType != 'audio')) {
          parsed = parsed.copyWith(
            audioUrl: cleanAudioUrl,
            audioDurationSec: audioDurationSec ?? parsed.audioDurationSec,
            messageType: 'audio',
          );
        } else if (audioDurationSec != null &&
            parsed.audioDurationSec == null) {
          parsed = parsed.copyWith(audioDurationSec: audioDurationSec);
        }
        if (replyToId != null &&
            (parsed.replyToId == null || parsed.replyToId!.isEmpty)) {
          parsed = parsed.copyWith(
            replyToId: replyToId,
            replyToText: replyToText,
            replyToSenderId: replyToSenderId,
            replyToSenderName: replyToSenderName,
            replyToImageUrl: replyToImageUrl,
          );
        }
        if (groupId != null && (parsed.groupId == null || parsed.groupId!.isEmpty)) {
          parsed = parsed.copyWith(
            groupId: groupId,
            groupMessageId: groupMessageId,
            senderName: senderName,
            senderAvatar: senderAvatar,
            groupSyncPayload: groupSyncPayload,
            isSystemMessage: isSystemMessage,
          );
        }
        if (!parsed.isGroupMessage) {
          _upsertMessageInCache(parsed);
        }
        return parsed;
      }
      return ChatMessage(
        id: '',
        senderId: senderUuid,
        receiverId: receiverUuid,
        message: displayOrFallbackText,
        messageType: effectiveType,
        imageUrl: cleanImageUrl.isNotEmpty ? cleanImageUrl : null,
        audioUrl: cleanAudioUrl.isNotEmpty ? cleanAudioUrl : null,
        audioDurationSec: audioDurationSec,
        replyToId: replyToId,
        replyToText: replyToText,
        replyToSenderId: replyToSenderId,
        replyToSenderName: replyToSenderName,
        replyToImageUrl: replyToImageUrl,
        groupId: groupId,
        groupMessageId: groupMessageId,
        senderName: senderName,
        senderAvatar: senderAvatar,
        groupSyncPayload: groupSyncPayload,
        isSystemMessage: isSystemMessage,
        createdAt: createdUtc.toLocal(),
        isRead: false,
      );
    } catch (e) {
      lastSendErrorMessage = _describeSupabaseInsertError(
        e,
        stage: 'sendMessageReturningRecord',
      );
      debugPrint('[DMS] sendMessageReturningRecord error: $e');
      return null;
    }
  }

  Future<ChatMessage?> sendVoiceMessage({
    required String senderId,
    required String receiverId,
    File? audioFile,
    String? audioUrl,
    required int audioDurationSec,
    String caption = '',
    String? replyToId,
    String? replyToText,
    String? replyToSenderId,
    String? replyToSenderName,
    String? replyToImageUrl,
    String? receiverDisplayName,
    String? receiverPhotoUrl,
    DateTime? clientCreatedAt,
  }) async {
    return sendMessageReturningRecord(
      senderId: senderId,
      receiverId: receiverId,
      message: caption,
      messageType: 'audio',
      type: 'audio',
      audioFile: audioFile,
      audioUrl: audioUrl,
      audioDurationSec: audioDurationSec,
      replyToId: replyToId,
      replyToText: replyToText,
      replyToSenderId: replyToSenderId,
      replyToSenderName: replyToSenderName,
      replyToImageUrl: replyToImageUrl,
      receiverDisplayName: receiverDisplayName,
      receiverPhotoUrl: receiverPhotoUrl,
      clientCreatedAt: clientCreatedAt,
    );
  }

  Future<Map<String, List<String>>?> toggleMessageReaction({
    required ChatMessage message,
    required String emoji,
    required String currentUserId,
    String? groupName,
  }) async {
    final msgId = message.id.trim();
    final cleanGroupMsgIdEarly = (message.groupMessageId ?? '').trim();
    final cleanEmoji = emoji.trim();
    if (cleanEmoji.isEmpty ||
        ((msgId.isEmpty || msgId.startsWith('temp_')) &&
            cleanGroupMsgIdEarly.isEmpty)) {
      return null;
    }

    try {
      final canonicalUserId = await resolveToTableId(currentUserId);
      final effectiveUid =
          canonicalUserId.isNotEmpty ? canonicalUserId : currentUserId.trim();
      if (effectiveUid.isEmpty) return null;

      final myAliases = await getUserAliases(effectiveUid);
      myAliases.add(effectiveUid);
      myAliases.add(effectiveUid.toLowerCase());

      final updatedReactions = <String, List<String>>{};
      message.reactions.forEach((k, v) {
        updatedReactions[k] = List<String>.from(v);
      });

      final existingUsersForEmoji = updatedReactions[cleanEmoji] ?? <String>[];
      final alreadyReactedWithSame = existingUsersForEmoji.any(
        (u) => myAliases.contains(u) || myAliases.contains(u.toLowerCase()),
      );

      for (final entry in updatedReactions.entries.toList()) {
        entry.value.removeWhere(
          (u) => myAliases.contains(u) || myAliases.contains(u.toLowerCase()),
        );
        if (entry.value.isEmpty) {
          updatedReactions.remove(entry.key);
        }
      }

      if (!alreadyReactedWithSame) {
        updatedReactions.putIfAbsent(cleanEmoji, () => []).add(effectiveUid);
      }

      final fallbackMediaText = message.hasAudio
          ? message.resolvedAudioUrl
          : message.resolvedImageUrl;
      final encodedMessageText = ChatMessage.encodeMessageWithMetadata(
        cleanMessage: message.message.isNotEmpty
            ? message.message
            : fallbackMediaText,
        messageType: message.messageType,
        imageUrl: message.hasImage ? message.resolvedImageUrl : null,
        audioUrl:
            message.hasAudio ? message.resolvedAudioUrl : message.audioUrl,
        audioDurationSec: message.audioDurationSec,
        reactions: updatedReactions,
        replyToId: message.replyToId,
        replyToText: message.replyToText,
        replyToSenderId: message.replyToSenderId,
        replyToSenderName: message.replyToSenderName,
        replyToImageUrl: message.replyToImageUrl,
        groupId: message.groupId,
        groupMessageId: message.groupMessageId,
        senderName: message.senderName,
        senderAvatar: message.senderAvatar,
        groupSyncPayload: message.groupSyncPayload,
        isSystemMessage: message.isSystemMessage,
      );

      final String cleanGroupMsgId = (message.groupMessageId ?? '').trim();
      final bool hasValidUuidMsgId = _uuidRegex.hasMatch(msgId);
      bool persistedViaRpc = false;
      try {
        final rpcResult = await _client.rpc(
          'toggle_chat_message_reaction',
          params: {
            'p_message_id': hasValidUuidMsgId ? msgId : null,
            'p_reactions': updatedReactions,
            'p_encoded_message': encodedMessageText,
            'p_group_msg_id': cleanGroupMsgId.isNotEmpty ? cleanGroupMsgId : null,
          },
        );
        if (rpcResult == true) {
          persistedViaRpc = true;
        }
      } catch (e) {
        debugPrint('[DMS] toggle_chat_message_reaction RPC note: $e');
      }

      if (!persistedViaRpc) {
        // Fallback: persist reaction update across public.direct_messages (and legacy public.messages)
        final List<String> targetRowIds = <String>[];
        if (hasValidUuidMsgId) {
          targetRowIds.add(msgId);
        }
        // For group messages fanned out across multiple direct_messages rows with the same grp_msg_id,
        // locate sibling row IDs so every member's row stays in sync even without the RPC.
        if (cleanGroupMsgId.isNotEmpty) {
          try {
            final siblingRows = await _client
                .from('direct_messages')
                .select('id')
                .ilike('message', '%"grp_msg_id":"$cleanGroupMsgId"%')
                .limit(30);
            for (final r in (siblingRows as List)) {
              if (r is Map) {
                final rid = (r['id'] ?? '').toString().trim();
                if (rid.isNotEmpty && !targetRowIds.contains(rid)) {
                  targetRowIds.add(rid);
                }
              }
            }
          } catch (_) {}
        }

        for (final tableName in ['direct_messages', 'messages']) {
          for (final targetId in targetRowIds) {
            bool tableUpdated = false;
            try {
              await _client
                  .from(tableName)
                  .update({
                    'reactions': updatedReactions,
                    'message': encodedMessageText,
                  })
                  .eq('id', targetId);
              tableUpdated = true;
            } catch (_) {}

            if (!tableUpdated) {
              try {
                await _client
                    .from(tableName)
                    .update({'message': encodedMessageText})
                    .eq('id', targetId);
                tableUpdated = true;
              } catch (_) {}
            }

            if (!tableUpdated) {
              try {
                await _client
                    .from(tableName)
                    .update({'reactions': updatedReactions})
                    .eq('id', targetId);
                tableUpdated = true;
              } catch (_) {}
            }
          }
        }
      }

      _upsertMessageInCache(message.copyWith(reactions: updatedReactions));

      // Send a separate new notification whenever a reaction is added or changed
      // (never when removing a reaction or reacting to one's own message).
      if (!alreadyReactedWithSame) {
        final String targetRecipientId = message.senderId.trim();
        final String targetRecipientUuid = targetRecipientId.isNotEmpty
            ? SupabaseService.toUuid(targetRecipientId).toLowerCase()
            : '';
        final bool isSelfMessage = targetRecipientId.isEmpty ||
            myAliases.contains(targetRecipientId) ||
            myAliases.contains(targetRecipientId.toLowerCase()) ||
            (targetRecipientUuid.isNotEmpty &&
                myAliases.contains(targetRecipientUuid));

        if (!isSelfMessage) {
          final currentGamer = GamerAuthService().currentGamer;
          final authMeta = _client.auth.currentUser?.userMetadata;
          final String reactorName = (currentGamer?.displayName.trim().isNotEmpty ==
                      true
                  ? currentGamer!.displayName.trim()
                  : (currentGamer?.username.trim().isNotEmpty == true
                      ? currentGamer!.username.trim()
                      : (authMeta?['display_name'] ??
                              authMeta?['username'] ??
                              'Gamer')
                          .toString()
                          .trim()));
          final String? reactorAvatar = currentGamer?.avatarUrl;

          String previewSnippet;
          if (message.hasAudio) {
            previewSnippet = 'your voice message';
          } else if (message.hasImage && message.message.trim().isEmpty) {
            previewSnippet = 'your photo';
          } else {
            final rawText = message.message.trim();
            if (rawText.isEmpty) {
              previewSnippet = 'your message';
            } else {
              final clipped = rawText.length > 60
                  ? '${rawText.substring(0, 60)}...'
                  : rawText;
              previewSnippet = '"$clipped"';
            }
          }

          unawaited(
            NotificationService()
                .sendMessageReactionNotification(
                  receiverId: targetRecipientId,
                  reactorId: effectiveUid,
                  reactorName: reactorName,
                  reactorAvatar: reactorAvatar,
                  emoji: cleanEmoji,
                  messagePreview: previewSnippet,
                  messageId: msgId.isNotEmpty ? msgId : cleanGroupMsgId,
                  groupId: message.groupId,
                  groupName: groupName,
                )
                .catchError((e) {
              debugPrint('[DMS] Reaction notification note: $e');
            }),
          );
        }
      }

      return updatedReactions;
    } catch (e) {
      debugPrint('[DMS] toggleMessageReaction error: $e');
      return null;
    }
  }

  Future<bool> sendMessage({
    required String senderId,
    required String receiverId,
    String message = '',
    String messageType = 'text',
    String? type,
    String? imageUrl,
    String? audioUrl,
    int? audioDurationSec,
    File? audioFile,
    String? replyToId,
    String? replyToText,
    String? replyToSenderId,
    String? replyToSenderName,
    String? replyToImageUrl,
  }) async {
    final record = await sendMessageReturningRecord(
      senderId: senderId,
      receiverId: receiverId,
      message: message,
      messageType: messageType,
      type: type,
      imageUrl: imageUrl,
      audioUrl: audioUrl,
      audioDurationSec: audioDurationSec,
      audioFile: audioFile,
      replyToId: replyToId,
      replyToText: replyToText,
      replyToSenderId: replyToSenderId,
      replyToSenderName: replyToSenderName,
      replyToImageUrl: replyToImageUrl,
    );
    return record != null;
  }

  Stream<List<ChatMessage>> getMessagesStream({
    required String userId1,
    required String userId2,
  }) =>
      _getMessagesStreamInternal(userId1: userId1, userId2: userId2)
          .asBroadcastStream();

  Stream<List<ChatMessage>> _getMessagesStreamInternal({
    required String userId1,
    required String userId2,
  }) async* {
    if (userId1.isEmpty || userId2.isEmpty) {
      yield [];
      return;
    }

    // 1. Load local-only deletion state (~2ms, ZERO network) so cached messages
    //    render immediately on Frame 0 / cold start without waiting for Supabase.
    await _ensurePerUserDeletionStateLoaded(userId1, false, true);
    final mySyncAliases = <String>{
      userId1.trim().toLowerCase(),
      SupabaseService.toUuid(userId1).toLowerCase(),
      ..._knownUuidsSync(userId1).map((e) => e.toLowerCase()),
    };

    // 2. Immediately emit in-memory cache (0ms) or disk cache (~5ms) before ANY network call.
    List<ChatMessage> initialCached =
        getCachedMessages(userId1: userId1, userId2: userId2)
            .where((m) => !_isMessageHiddenForCurrentUser(
                  messageId: m.id,
                  createdAtUtc: m.createdAt.toUtc(),
                  partnerId: userId2,
                ))
            .toList();
    if (initialCached.isEmpty) {
      final fromDisk = await loadCachedMessagesFromPrefs(
        userId1: userId1,
        userId2: userId2,
      );
      initialCached = fromDisk
          .where((m) => !_isMessageHiddenForCurrentUser(
                messageId: m.id,
                createdAtUtc: m.createdAt.toUtc(),
                partnerId: userId2,
              ))
          .toList();
    }
    if (initialCached.isNotEmpty) {
      yield initialCached;
    }

    final uuids1 = <String>{
      ..._knownUuidsSync(userId1)
          .where((a) => _uuidRegex.hasMatch(a))
          .map((a) => a.toLowerCase()),
    };
    final uuids2 = <String>{
      ..._knownUuidsSync(userId2)
          .where((a) => _uuidRegex.hasMatch(a))
          .map((a) => a.toLowerCase()),
    };

    String buildOrCondition() {
      final pairs = <String>[];
      for (final a1 in uuids1) {
        for (final a2 in uuids2) {
          if (a1 == a2) continue;
          final p1 = 'and(sender_id.eq.$a1,receiver_id.eq.$a2)';
          final p2 = 'and(sender_id.eq.$a2,receiver_id.eq.$a1)';
          if (!pairs.contains(p1)) pairs.add(p1);
          if (!pairs.contains(p2)) pairs.add(p2);
        }
      }
      return pairs.isNotEmpty ? pairs.join(',') : '';
    }

    String orCondition = buildOrCondition();

    final controller = StreamController<List<ChatMessage>>();
    final registeredPairKeys = <String>{};

    void registerActivePairKeys() {
      final ids1 = <String>{
        userId1.trim().toLowerCase(),
        _normalizeIdForCache(userId1),
        ...uuids1,
      }..removeWhere((e) => e.isEmpty);
      final ids2 = <String>{
        userId2.trim().toLowerCase(),
        _normalizeIdForCache(userId2),
        ...uuids2,
      }..removeWhere((e) => e.isEmpty);
      for (final c1 in ids1) {
        for (final c2 in ids2) {
          if (c1 == c2) continue;
          final key = _pairCacheKey(c1, c2);
          if (key.isNotEmpty && registeredPairKeys.add(key)) {
            _activeDmStreamControllers
                .putIfAbsent(key, () => <StreamController<List<ChatMessage>>>{})
                .add(controller);
          }
        }
      }
    }

    registerActivePairKeys();

    Timer? pollTimer;
    RealtimeChannel? realtimeChannel;
    bool isFetching = false;
    bool pendingRefetch = false;
    bool isDisposing = false;
    bool aliasesResolved = false;

    String normalizeUrlForDedup(String rawUrl) {
      final t = rawUrl.trim();
      if (t.isEmpty) return '';
      final q = t.indexOf('?');
      return q > 0 ? t.substring(0, q) : t;
    }

    List<ChatMessage> deduplicateMessages(List<ChatMessage> rawMessages) {
      final sorted = List<ChatMessage>.from(rawMessages)
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
      final deduplicated = <ChatMessage>[];
      for (final candidate in sorted) {
        final candAudio = normalizeUrlForDedup(candidate.resolvedAudioUrl);
        final candImg = normalizeUrlForDedup(candidate.resolvedImageUrl);
        final candText = candidate.message.trim();

        bool isDuplicate = false;
        for (int i = deduplicated.length - 1; i >= 0; i--) {
          final prev = deduplicated[i];
          final diffSec =
              candidate.createdAt.difference(prev.createdAt).inSeconds.abs();
          final eitherNotif =
              prev.id.startsWith('notif_') || candidate.id.startsWith('notif_');
          if (!eitherNotif && diffSec > 5) break;
          if (eitherNotif && diffSec > 60) continue;
          if (_normalizeIdForCache(prev.senderId) !=
                  _normalizeIdForCache(candidate.senderId) ||
              _normalizeIdForCache(prev.receiverId) !=
                  _normalizeIdForCache(candidate.receiverId)) {
            continue;
          }
          final prevAudio = normalizeUrlForDedup(prev.resolvedAudioUrl);
          final prevImg = normalizeUrlForDedup(prev.resolvedImageUrl);
          final prevText = prev.message.trim();

          final sameId = prev.id.isNotEmpty &&
              candidate.id.isNotEmpty &&
              prev.id.toLowerCase() == candidate.id.toLowerCase();
          final sameAudio = candAudio.isNotEmpty &&
              prevAudio.isNotEmpty &&
              candAudio == prevAudio;
          final sameImg =
              candImg.isNotEmpty && prevImg.isNotEmpty && candImg == prevImg;
          final sameText = candAudio.isEmpty &&
              prevAudio.isEmpty &&
              candImg.isEmpty &&
              prevImg.isEmpty &&
              candText.isNotEmpty &&
              candText == prevText &&
              (eitherNotif ? diffSec <= 60 : diffSec <= 2);

          if (sameId || sameAudio || sameImg || sameText) {
            final mergedDeleted =
                prev.isDeletedForEveryone || candidate.isDeletedForEveryone;
            final resolvedId = (!candidate.id.startsWith('notif_') &&
                    candidate.id.isNotEmpty)
                ? candidate.id
                : prev.id;
            deduplicated[i] = prev.copyWith(
              id: resolvedId,
              isRead: prev.isRead || candidate.isRead,
              seenAt: prev.seenAt ?? candidate.seenAt,
              reactions: mergedDeleted
                  ? const {}
                  : (candidate.reactions.isNotEmpty
                      ? candidate.reactions
                      : prev.reactions),
              isDeletedForEveryone: mergedDeleted,
              deletedBy: prev.deletedBy ?? candidate.deletedBy,
            );
            isDuplicate = true;
            break;
          }
        }
        if (!isDuplicate) {
          deduplicated.add(candidate);
        }
      }
      return deduplicated;
    }

    Future<void> fetchAndEmit() async {
      if (isDisposing || controller.isClosed) return;
      if (isFetching) {
        pendingRefetch = true;
        return;
      }
      final activeCondition = orCondition;
      if (activeCondition.isEmpty) {
        if (aliasesResolved && !controller.isClosed) {
          final fallback =
              getCachedMessages(userId1: userId1, userId2: userId2);
          controller.add(fallback);
        }
        return;
      }
      isFetching = true;
      try {
        // Sync cloud per-user deletion state in background without blocking initial cache render
        unawaited(_ensurePerUserDeletionStateLoaded(userId1));

        final combinedById = <String, ChatMessage>{};
        final withoutId = <ChatMessage>[];
        bool serverFetchSucceeded = false;

        void ingestRow(Map<String, dynamic> rawMap) {
          final msg = ChatMessage.fromMap(rawMap);
          if (msg.isGroupMessage) return;
          if (_isRawRowHiddenForCurrentUser(
            rawMap,
            myAliases: {...mySyncAliases, ...uuids1},
            partnerId: userId2,
            partnerExtraIds: uuids2,
          )) {
            return;
          }
          if (msg.id.isNotEmpty) {
            final key = msg.id.toLowerCase();
            final existing = combinedById[key];
            if (existing == null) {
              combinedById[key] = msg;
            } else {
              final mergedDeleted =
                  existing.isDeletedForEveryone || msg.isDeletedForEveryone;
              combinedById[key] = existing.copyWith(
                isRead: existing.isRead || msg.isRead,
                seenAt: existing.seenAt ?? msg.seenAt,
                audioUrl: mergedDeleted
                    ? null
                    : (existing.resolvedAudioUrl.isNotEmpty
                        ? existing.resolvedAudioUrl
                        : msg.resolvedAudioUrl),
                audioDurationSec: mergedDeleted
                    ? null
                    : (existing.audioDurationSec ?? msg.audioDurationSec),
                imageUrl: mergedDeleted
                    ? null
                    : (existing.resolvedImageUrl.isNotEmpty
                        ? existing.resolvedImageUrl
                        : msg.resolvedImageUrl),
                reactions: mergedDeleted
                    ? const {}
                    : (existing.reactions.isNotEmpty
                        ? existing.reactions
                        : msg.reactions),
                isDeletedForEveryone: mergedDeleted,
                deletedBy: existing.deletedBy ?? msg.deletedBy,
              );
            }
          } else {
            withoutId.add(msg);
          }
        }

        // Fetch public.direct_messages (and legacy public.messages only if available) in parallel
        await Future.wait([
          if (_hasLegacyMessagesTable != false)
            () async {
              try {
                final msgRows = await _client
                    .from('messages')
                    .select()
                    .or(activeCondition)
                    .order('created_at', ascending: false)
                    .limit(120);
                _hasLegacyMessagesTable = true;
                serverFetchSucceeded = true;
                for (final r in (msgRows as List).reversed) {
                  if (r is Map) ingestRow(Map<String, dynamic>.from(r));
                }
              } catch (e) {
                final errStr = e.toString().toLowerCase();
                if (errStr.contains('42p01') ||
                    errStr.contains('does not exist') ||
                    errStr.contains('pgrst205')) {
                  _hasLegacyMessagesTable = false;
                }
              }
            }(),
          () async {
            try {
              final rows = await _client
                  .from('direct_messages')
                  .select()
                  .or(activeCondition)
                  .order('created_at', ascending: false)
                  .limit(120);
              serverFetchSucceeded = true;
              for (final r in (rows as List).reversed) {
                if (r is Map) ingestRow(Map<String, dynamic>.from(r));
              }
            } catch (e) {
              debugPrint(
                  '[DMS] getMessagesStream direct_messages query note: $e');
            }
          }(),
        ]);

        // If offline (fetch failed), preserve cached visible messages for offline reading.
        // If online fetch succeeded, keep only very recent freshly-hydrated notification/optimistic
        // messages (<= 45s) in case the server read-replica lags momentarily.
        final nowUtc = DateTime.now().toUtc();
        for (final cachedMsg
            in getCachedMessages(userId1: userId1, userId2: userId2)) {
          if (cachedMsg.isGroupMessage || cachedMsg.isSilentGroupSync) continue;
          if (_isMessageHiddenForCurrentUser(
            messageId: cachedMsg.id,
            createdAtUtc: cachedMsg.createdAt.toUtc(),
            partnerId: userId2,
            partnerExtraIds: uuids2,
          )) {
            continue;
          }
          final isFreshTransient = cachedMsg.id.startsWith('notif_') ||
              cachedMsg.id.startsWith('temp_') ||
              nowUtc.difference(cachedMsg.createdAt.toUtc()).inSeconds.abs() <=
                  20;
          if (serverFetchSucceeded && !isFreshTransient) {
            continue;
          }
          if (cachedMsg.id.isNotEmpty) {
            combinedById.putIfAbsent(cachedMsg.id.toLowerCase(), () => cachedMsg);
          } else {
            withoutId.add(cachedMsg);
          }
        }

        final deduplicated = deduplicateMessages(<ChatMessage>[
          ...combinedById.values,
          ...withoutId,
        ]);

        if (deduplicated.isNotEmpty || (serverFetchSucceeded && aliasesResolved)) {
          cacheMessagesForPair(
            userId1,
            userId2,
            deduplicated,
            extraIds1: uuids1,
            extraIds2: uuids2,
            persistToPrefs: true,
          );
          if (!isDisposing && !controller.isClosed) {
            controller.add(deduplicated);
          }
        }
      } catch (e) {
        debugPrint('[DMS] getMessagesStream error: $e');
      } finally {
        isFetching = false;
        if (pendingRefetch && !isDisposing && !controller.isClosed) {
          pendingRefetch = false;
          unawaited(fetchAndEmit());
        }
      }
    }

    // 3. Direct zero-reload Realtime ingestion for instant incoming DM delivery
    void handleRealtimePayload(PostgresChangePayload payload) {
      if (isDisposing || controller.isClosed) return;
      final eventType = payload.eventType;
      final newRec = payload.newRecord;
      final oldRec = payload.oldRecord;

      if (eventType == PostgresChangeEvent.delete) {
        final delId = (oldRec['id'] ?? '').toString().trim().toLowerCase();
        if (delId.isNotEmpty) {
          final currentList =
              getCachedMessages(userId1: userId1, userId2: userId2);
          final nextList = currentList
              .where((m) => m.id.toLowerCase() != delId)
              .toList();
          if (nextList.length != currentList.length) {
            cacheMessagesForPair(
              userId1,
              userId2,
              nextList,
              extraIds1: uuids1,
              extraIds2: uuids2,
              persistToPrefs: true,
            );
            if (!controller.isClosed) {
              controller.add(nextList);
            }
            requestConversationsRefresh();
          }
        } else {
          unawaited(fetchAndEmit());
        }
        return;
      }

      if (newRec.isEmpty) {
        unawaited(fetchAndEmit());
        return;
      }

      final sId = (newRec['sender_id'] ?? oldRec['sender_id'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      final rId = (newRec['receiver_id'] ?? oldRec['receiver_id'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      if (sId.isEmpty && rId.isEmpty) {
        unawaited(fetchAndEmit());
        return;
      }

      final involvesExactPair =
          (uuids1.contains(sId) && uuids2.contains(rId)) ||
          (uuids2.contains(sId) && uuids1.contains(rId));
      final mightInvolveUnresolvedAlias = !aliasesResolved &&
          (uuids1.contains(sId) ||
              uuids1.contains(rId) ||
              uuids2.contains(sId) ||
              uuids2.contains(rId));

      if (!involvesExactPair && !mightInvolveUnresolvedAlias) {
        return;
      }

      final rawMap = Map<String, dynamic>.from(newRec);
      final incomingMsg = ChatMessage.fromMap(rawMap);
      if (incomingMsg.isGroupMessage || incomingMsg.isSilentGroupSync) return;

      if (!involvesExactPair) {
        // Alias set wasn't finished resolving yet; trigger background fetch safely
        unawaited(fetchAndEmit());
        return;
      }

      final isHidden = _isRawRowHiddenForCurrentUser(
        rawMap,
        myAliases: {...mySyncAliases, ...uuids1},
        partnerId: userId2,
        partnerExtraIds: uuids2,
      );

      final currentList = List<ChatMessage>.from(
        getCachedMessages(userId1: userId1, userId2: userId2),
      );

      if (isHidden) {
        final nextList = currentList
            .where((m) =>
                m.id.isEmpty ||
                m.id.toLowerCase() != incomingMsg.id.toLowerCase())
            .toList();
        if (nextList.length != currentList.length) {
          cacheMessagesForPair(
            userId1,
            userId2,
            nextList,
            extraIds1: uuids1,
            extraIds2: uuids2,
            persistToPrefs: true,
          );
          if (!controller.isClosed) {
            controller.add(nextList);
          }
          requestConversationsRefresh();
        }
        return;
      }

      // Directly upsert/append the Realtime row into cache & emit in <1ms!
      final existingIdx = incomingMsg.id.isNotEmpty
          ? currentList.indexWhere(
              (m) => m.id.toLowerCase() == incomingMsg.id.toLowerCase(),
            )
          : -1;
      if (existingIdx >= 0) {
        final prev = currentList[existingIdx];
        final mergedDeleted =
            prev.isDeletedForEveryone || incomingMsg.isDeletedForEveryone;
        currentList[existingIdx] = incomingMsg.copyWith(
          isRead: prev.isRead || incomingMsg.isRead,
          seenAt: prev.seenAt ?? incomingMsg.seenAt,
          isDeletedForEveryone: mergedDeleted,
          deletedBy: prev.deletedBy ?? incomingMsg.deletedBy,
        );
      } else {
        currentList.add(incomingMsg);
      }

      final nextList = deduplicateMessages(currentList);
      cacheMessagesForPair(
        userId1,
        userId2,
        nextList,
        extraIds1: uuids1,
        extraIds2: uuids2,
        persistToPrefs: true,
      );
      if (!controller.isClosed) {
        controller.add(nextList);
      }
      requestConversationsRefresh();
    }

    // 4. Subscribe to Supabase Realtime IMMEDIATELY (do NOT block on alias/DB queries)
    try {
      final channelName =
          'dm_chat_${_normalizeIdForCache(userId1)}_${_normalizeIdForCache(userId2)}_${DateTime.now().microsecondsSinceEpoch}';
      realtimeChannel = _client
          .channel(channelName)
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'direct_messages',
            callback: handleRealtimePayload,
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'messages',
            callback: handleRealtimePayload,
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'user_conversation_state',
            callback: (payload) {
              final recUserId = (payload.newRecord['user_id'] ??
                      payload.oldRecord['user_id'] ??
                      '')
                  .toString()
                  .trim()
                  .toLowerCase();
              final myAuth =
                  (_client.auth.currentUser?.id ?? '').trim().toLowerCase();
              if (recUserId.isEmpty || myAuth.isEmpty || recUserId == myAuth) {
                unawaited(_ensurePerUserDeletionStateLoaded(userId1, true)
                    .then((_) => fetchAndEmit()));
              }
            },
          )
          .subscribe();
    } catch (e) {
      debugPrint('[DMS] Realtime subscription fallback to polling: $e');
    }

    // 5. Kick off background revalidation + alias resolution WITHOUT blocking controller.stream!
    final initialFastFetchFuture =
        orCondition.isNotEmpty ? fetchAndEmit() : Future<void>.value();

    unawaited(() async {
      try {
        final resolutionResults = await Future.wait<dynamic>([
          resolveToTableId(userId1),
          resolveToTableId(userId2),
          getUserAliases(userId1),
          getUserAliases(userId2),
        ]);
        if (isDisposing || controller.isClosed) return;

        final u1 = (resolutionResults[0] as String).trim();
        final u2 = (resolutionResults[1] as String).trim();
        final aliases1 = resolutionResults[2] as Set<String>;
        final aliases2 = resolutionResults[3] as Set<String>;

        final prevCount1 = uuids1.length;
        final prevCount2 = uuids2.length;

        for (final a in aliases1) {
          if (_uuidRegex.hasMatch(a)) uuids1.add(a.toLowerCase());
        }
        for (final a in aliases2) {
          if (_uuidRegex.hasMatch(a)) uuids2.add(a.toLowerCase());
        }
        if (u1.isNotEmpty && _uuidRegex.hasMatch(u1)) {
          uuids1.add(u1.toLowerCase());
        }
        if (u2.isNotEmpty && _uuidRegex.hasMatch(u2)) {
          uuids2.add(u2.toLowerCase());
        }

        aliasesResolved = true;
        registerActivePairKeys();
        final updatedCondition = buildOrCondition();
        final conditionChanged = updatedCondition != orCondition ||
            uuids1.length != prevCount1 ||
            uuids2.length != prevCount2;
        orCondition = updatedCondition;

        await initialFastFetchFuture;
        if (isDisposing || controller.isClosed) return;
        if (conditionChanged ||
            getCachedMessages(userId1: userId1, userId2: userId2).isEmpty) {
          await fetchAndEmit();
        }
      } catch (e) {
        aliasesResolved = true;
        debugPrint('[DMS] background alias resolution note: $e');
      }
    }());

    pollTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      fetchAndEmit();
    });

    try {
      await for (final list in controller.stream) {
        yield list;
      }
    } finally {
      isDisposing = true;
      pollTimer.cancel();
      for (final key in registeredPairKeys) {
        final set = _activeDmStreamControllers[key];
        set?.remove(controller);
        if (set != null && set.isEmpty) {
          _activeDmStreamControllers.remove(key);
        }
      }
      if (realtimeChannel != null) {
        try {
          await _client.removeChannel(realtimeChannel);
        } catch (_) {}
      }
      if (!controller.isClosed) {
        await controller.close();
      }
    }
  }

  Future<List<ChatConversation>> getConversations(String userId) async {
    if (userId.isEmpty) return [];
    try {
      unawaited(updateUserPresence(userId: userId));

      final myAliases = await getUserAliases(userId);
      final myCanonicalId = await resolveToTableId(userId);
      if (myCanonicalId.isNotEmpty) {
        myAliases.add(myCanonicalId);
        myAliases.add(myCanonicalId.toLowerCase());
      }
      final currentAuthId = _client.auth.currentUser?.id;
      if (currentAuthId != null && currentAuthId.isNotEmpty) {
        myAliases.add(currentAuthId);
        myAliases.add(currentAuthId.toLowerCase());
      }

      final queryUuids = myAliases.where((a) => _uuidRegex.hasMatch(a)).toSet();
      if (myCanonicalId.isNotEmpty && _uuidRegex.hasMatch(myCanonicalId)) {
        queryUuids.add(myCanonicalId);
      }
      if (queryUuids.isEmpty) {
        queryUuids.add(SupabaseService.toUuid(userId));
      }

      final filterList = <String>[];
      for (final a in queryUuids) {
        filterList.add('sender_id.eq.$a');
        filterList.add('receiver_id.eq.$a');
      }
      final orFilter = filterList.join(',');

      final combinedRowsById = <String, Map<String, dynamic>>{};
      final unkeyedRows = <Map<String, dynamic>>[];

      void collectRows(List<dynamic> rawRows) {
        for (final r in rawRows) {
          if (r is! Map) continue;
          final map = Map<String, dynamic>.from(r);
          final id = (map['id'] ?? '').toString().trim().toLowerCase();
          if (id.isNotEmpty) {
            final existing = combinedRowsById[id];
            if (existing == null) {
              combinedRowsById[id] = map;
            } else {
              if (map['is_read'] == true) existing['is_read'] = true;
              if (existing['seen_at'] == null && map['seen_at'] != null) {
                existing['seen_at'] = map['seen_at'];
              }
            }
          } else {
            unkeyedRows.add(map);
          }
        }
      }

      try {
        final dmRows = await _client
            .from('direct_messages')
            .select()
            .or(orFilter)
            .order('created_at', ascending: false)
            .limit(150);
        collectRows(dmRows as List);
      } catch (e) {
        debugPrint('[DMS] getConversations direct_messages query note: $e');
      }

      if (_hasLegacyMessagesTable != false) {
        try {
          final msgRows = await _client
              .from('messages')
              .select()
              .or(orFilter)
              .order('created_at', ascending: false)
              .limit(100);
          _hasLegacyMessagesTable = true;
          collectRows(msgRows as List);
        } catch (e) {
          final errStr = e.toString().toLowerCase();
          if (errStr.contains('42p01') ||
              errStr.contains('does not exist') ||
              errStr.contains('pgrst205')) {
            _hasLegacyMessagesTable = false;
          }
        }
      }

      final rows = <Map<String, dynamic>>[
        ...combinedRowsById.values,
        ...unkeyedRows,
      ]..sort((a, b) {
          final dtA =
              parseToUtc(a['created_at']) ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
          final dtB =
              parseToUtc(b['created_at']) ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
          return dtB.compareTo(dtA);
        });

      await _ensureDmReadStateLoaded();
      await _ensurePerUserDeletionStateLoaded(userId);
      await DmGroupChatService().ensureGroupReadStateLoaded();

      if (rows.isEmpty) {
        final grpUnread = DmGroupChatService()
            .getTotalUnreadGroupMessagesCountSync(userId, myAliases);
        syncUnreadCounts(directUnread: 0, groupUnread: grpUnread);
        return [];
      }

      final Map<String, List<Map<String, dynamic>>> grouped = {};
      for (final row in rows) {
        final parsedCheck = ChatMessage.fromMap(row);
        if (parsedCheck.isGroupMessage || parsedCheck.isSilentGroupSync) {
          continue;
        }
        final sender = (row['sender_id'] ?? '').toString().trim();
        final receiver = (row['receiver_id'] ?? '').toString().trim();
        if (sender.isEmpty || receiver.isEmpty) continue;
        if (DmGroupChatService.isKnownGroupUuid(sender) ||
            DmGroupChatService.isKnownGroupUuid(receiver)) {
          continue;
        }

        final bool isSenderMe =
            myAliases.any((a) => a.toLowerCase() == sender.toLowerCase());
        final otherId = isSenderMe ? receiver : sender;
        if (otherId.isEmpty) continue;
        if (myAliases.any((a) => a.toLowerCase() == otherId.toLowerCase())) {
          continue;
        }
        if (_isRawRowHiddenForCurrentUser(
          row,
          myAliases: myAliases,
          partnerId: otherId,
        )) {
          continue;
        }
        grouped
            .putIfAbsent(otherId, () => [])
            .add(Map<String, dynamic>.from(row));
      }

      final validEntries = grouped.entries.where((entry) {
        final otherRawId = entry.key;
        return !myAliases
            .any((a) => a.toLowerCase() == otherRawId.toLowerCase());
      }).toList();

      // Batch-prefetch all partner user & profile rows in a single query instead of N*6 sequential queries!
      final partnerUuids = <String>{};
      final partnerRawIds = <String>{};
      for (final entry in validEntries) {
        final rawId = entry.key.trim();
        if (rawId.isEmpty) continue;
        partnerRawIds.add(rawId);
        if (_uuidRegex.hasMatch(rawId)) {
          partnerUuids.add(rawId.toLowerCase());
        } else {
          final det = SupabaseService.toUuid(rawId).toLowerCase();
          if (_uuidRegex.hasMatch(det)) partnerUuids.add(det);
        }
      }

      final Map<String, List<Map<String, dynamic>>> batchRowsByKey = {};
      void indexBatchRow(Map<String, dynamic> row) {
        final idVal = (row['id'] ?? '').toString().trim().toLowerCase();
        final uidVal = (row['uid'] ?? '').toString().trim().toLowerCase();
        if (idVal.isNotEmpty) {
          batchRowsByKey.putIfAbsent(idVal, () => []).add(row);
          _userProfileRowCache[idVal] = row;
          _userProfileRowCacheTime[idVal] = DateTime.now();
        }
        if (uidVal.isNotEmpty) {
          batchRowsByKey.putIfAbsent(uidVal, () => []).add(row);
          _userProfileRowCache[uidVal] = row;
          _userProfileRowCacheTime[uidVal] = DateTime.now();
        }
      }

      if (partnerUuids.isNotEmpty) {
        await Future.wait([
          () async {
            try {
              final uRows = await _client
                  .from('users')
                  .select()
                  .inFilter('id', partnerUuids.take(40).toList())
                  .limit(50);
              for (final r in (uRows as List)) {
                if (r is Map) indexBatchRow(Map<String, dynamic>.from(r));
              }
            } catch (_) {}
          }(),
          () async {
            try {
              final pRows = await _client
                  .from('profiles')
                  .select()
                  .inFilter('id', partnerUuids.take(40).toList())
                  .limit(50);
              for (final r in (pRows as List)) {
                if (r is Map) indexBatchRow(Map<String, dynamic>.from(r));
              }
            } catch (_) {}
          }(),
        ]);
      }

      final resolvedList = await Future.wait(
        validEntries.map((entry) async {
          final otherRawId = entry.key;
          final msgs = entry.value;

          DateTime? latestPartnerMsgUtc;
          DateTime? latestMySentToPartnerUtc;
          for (final m in msgs) {
            final s = (m['sender_id'] ?? '').toString();
            final isFromPartner =
                !myAliases.any((a) => a.toLowerCase() == s.toLowerCase());
            if (isFromPartner) {
              latestPartnerMsgUtc ??= parseToUtc(m['created_at']);
            } else {
              final mySentUtc = parseToUtc(m['created_at']);
              if (mySentUtc != null &&
                  (latestMySentToPartnerUtc == null ||
                      mySentUtc.isAfter(latestMySentToPartnerUtc))) {
                latestMySentToPartnerUtc = mySentUtc;
              }
            }
          }

          String name = 'Gamer';
          String username = '';
          String photo = '';
          String gameTag = 'PUBG';
          String gameId = '';
          bool verified = false;
          bool isOnline = false;
          bool partnerShowOnlineLastSeen = true;
          DateTime? lastSeenUtc;
          String canonicalOtherId = otherRawId;

          void applyProfileRow(Map<String, dynamic> row) {
            final rowId = (row['id'] ?? '').toString().trim();
            final rowUid = (row['uid'] ?? '').toString().trim();
            if (rowId.isNotEmpty &&
                (canonicalOtherId == otherRawId ||
                    !_uuidRegex.hasMatch(canonicalOtherId))) {
              canonicalOtherId = rowId;
            } else if (rowUid.isNotEmpty && canonicalOtherId.isEmpty) {
              canonicalOtherId = rowUid;
            }

            final rowUsername =
                (row['username'] ?? row['tag'] ?? '').toString().trim();
            if (rowUsername.isNotEmpty &&
                rowUsername.toLowerCase() != 'null' &&
                (username.isEmpty ||
                    (isPlaceholderUserName(username) &&
                        !isPlaceholderUserName(rowUsername)))) {
              username = rowUsername;
            }

            final candidateNames = [
              row['display_name'],
              row['displayName'],
              row['bgmiName'],
              row['full_name'],
              row['name'],
              row['in_game_name'],
              row['inGameName'],
              rowUsername,
            ];
            for (final candidate in candidateNames) {
              final s = (candidate ?? '').toString().trim();
              if (s.isEmpty || s.toLowerCase() == 'null') continue;
              final currentIsGeneric =
                  name == 'Gamer' || isPlaceholderUserName(name);
              if (currentIsGeneric && !isPlaceholderUserName(s)) {
                name = s;
                break;
              }
              if (name == 'Gamer') {
                name = s;
              }
            }
            if ((name == 'Gamer' || isPlaceholderUserName(name)) &&
                username.isNotEmpty &&
                !isPlaceholderUserName(username)) {
              name = username;
            } else if (name == 'Gamer' && username.isNotEmpty) {
              name = username;
            }

            final rowPhoto = extractAvatarFromMap(row);
            if (photo.isEmpty && rowPhoto.isNotEmpty) photo = rowPhoto;

            if (row['is_verified'] == true ||
                row['isVerified'] == true ||
                row['isBlueTickVerified'] == true) {
              verified = true;
            }

            if (gameId.isEmpty) {
              for (final gKey in [
                'game_uid',
                'gameUid',
                'game_id',
                'gameId',
                'gamer_id',
                'bgmiUid'
              ]) {
                final gVal = (row[gKey] ?? '').toString().trim();
                if (gVal.isNotEmpty &&
                    gVal.toLowerCase() != 'null' &&
                    gVal.toLowerCase() != 'not set' &&
                    gVal != canonicalOtherId) {
                  gameId = gVal;
                  break;
                }
              }
            }

            final rawGame = (row['primary_game'] ??
                    row['selected_game'] ??
                    row['selectedGame'] ??
                    row['favorite_game'] ??
                    row['favoriteGame'] ??
                    row['game_name'] ??
                    row['game'] ??
                    '')
                .toString()
                .trim();
            if (rawGame.isNotEmpty &&
                rawGame.toLowerCase() != 'null' &&
                gameTag == 'PUBG') {
              gameTag =
                  rawGame.toUpperCase().contains('PUBG') ? 'PUBG' : rawGame;
            }

            final bool rowShowsOnline =
                extractShowOnlineLastSeen(row, defaultValue: true);
            if (!rowShowsOnline) {
              partnerShowOnlineLastSeen = false;
              isOnline = false;
              lastSeenUtc = null;
            } else if (partnerShowOnlineLastSeen) {
              if (evaluateOnlineStatus(row,
                  latestActivityUtc: latestPartnerMsgUtc)) {
                isOnline = true;
              }
              final candidateSeen = parseToUtc(
                    row['last_seen'] ??
                        row['lastSeen'] ??
                        row['last_active'] ??
                        row['lastActive'],
                  ) ??
                  parseToUtc(row['updated_at'] ?? row['updatedAt']);
              if (candidateSeen != null &&
                  (lastSeenUtc == null || candidateSeen.isAfter(lastSeenUtc!))) {
                lastSeenUtc = candidateSeen;
              }
            }
          }

          try {
            final isUuid = _uuidRegex.hasMatch(otherRawId);
            final candidateKeys = <String>{
              otherRawId.toLowerCase(),
              if (isUuid) otherRawId.toLowerCase(),
              SupabaseService.toUuid(otherRawId).toLowerCase(),
            };

            bool matchedFromBatch = false;
            for (final ck in candidateKeys) {
              final batchList = batchRowsByKey[ck];
              if (batchList != null && batchList.isNotEmpty) {
                matchedFromBatch = true;
                for (final r in batchList) {
                  applyProfileRow(r);
                }
              } else if (_userProfileRowCache.containsKey(ck)) {
                matchedFromBatch = true;
                applyProfileRow(_userProfileRowCache[ck]!);
              }
            }

            // Only query individually if the partner wasn't resolved by the batch query
            if (!matchedFromBatch) {
              for (final candidate in candidateKeys) {
                try {
                  final rowsByUid = await _client
                      .from('users')
                      .select()
                      .eq('uid', candidate)
                      .limit(2);
                  for (final r in (rowsByUid as List)) {
                    if (r is Map) {
                      final mapR = Map<String, dynamic>.from(r);
                      indexBatchRow(mapR);
                      applyProfileRow(mapR);
                    }
                  }
                } catch (_) {}
                if (name != 'Gamer') break;
              }
            }

            cacheShowOnlineLastSeen(canonicalOtherId, partnerShowOnlineLastSeen);
            if (partnerShowOnlineLastSeen) {
              if (!isOnline && isTimestampRecentlyActive(latestPartnerMsgUtc)) {
                isOnline = true;
              }
              if (latestPartnerMsgUtc != null &&
                  (lastSeenUtc == null ||
                      latestPartnerMsgUtc.isAfter(lastSeenUtc!))) {
                lastSeenUtc = latestPartnerMsgUtc;
              }
            } else {
              isOnline = false;
              lastSeenUtc = null;
            }
          } catch (_) {}

          if (myAliases
              .any((a) => a.toLowerCase() == canonicalOtherId.toLowerCase())) {
            return null;
          }
          if (canonicalOtherId.toLowerCase().startsWith('dm_group_') ||
              username.toLowerCase().startsWith('dmgrp_') ||
              DmGroupChatService.isKnownGroupUuid(canonicalOtherId)) {
            return null;
          }

          int unread = 0;
          final partnerCandidateIds = <String>{
            otherRawId.toLowerCase(),
            canonicalOtherId.toLowerCase(),
            SupabaseService.toUuid(otherRawId).toLowerCase(),
            SupabaseService.toUuid(canonicalOtherId).toLowerCase(),
          };

          // Re-filter against all resolved partner aliases so cleared/deleted-for-me
          // messages under another alias UUID never resurrect as ghost previews.
          final visibleRows = msgs.where((m) {
            if (_isRawRowHiddenForCurrentUser(
              m,
              myAliases: myAliases,
              partnerId: canonicalOtherId,
              partnerExtraIds: partnerCandidateIds,
            )) {
              return false;
            }
            final parsedCheck = ChatMessage.fromMap(m);
            if (parsedCheck.isSilentGroupSync || parsedCheck.isGroupMessage) {
              return false;
            }
            return true;
          }).toList();

          if (visibleRows.isEmpty) {
            cacheMessagesForPair(
              myCanonicalId.isNotEmpty ? myCanonicalId : userId,
              canonicalOtherId,
              const [],
              extraIds1: myAliases,
              extraIds2: {otherRawId, canonicalOtherId},
            );
            return null;
          }

          final parsedVisibleList = visibleRows
              .map((m) => ChatMessage.fromMap(m))
              .toList()
            ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

          for (final m in visibleRows) {
            final parsedM = ChatMessage.fromMap(m);
            if (parsedM.isDeletedForEveryone) continue;
            if (_isDirectRowUnreadForMe(
              m,
              myAliases: myAliases,
              partnerCandidateIds: partnerCandidateIds,
              latestMySentToPartnerUtc: latestMySentToPartnerUtc,
            )) {
              unread++;
            }
          }

          // Pick the chronologically latest visible message (including a
          // deleted-for-everyone tombstone) so deleting the newest message shows
          // a clean "Message deleted" placeholder instead of stale old text.
          ChatMessage? chosenPreviewMsg;
          for (int i = parsedVisibleList.length - 1; i >= 0; i--) {
            final candidate = parsedVisibleList[i];
            if (candidate.isSilentGroupSync) {
              continue;
            }
            if (candidate.isDeletedForEveryone) {
              chosenPreviewMsg = candidate;
              break;
            }
            if (candidate.toPreviewText().trim().isNotEmpty) {
              chosenPreviewMsg = candidate;
              break;
            }
          }
          chosenPreviewMsg ??= parsedVisibleList.last;

          final String resolvedPreviewText;
          final String resolvedPreviewType;
          if (chosenPreviewMsg.isDeletedForEveryone) {
            resolvedPreviewText =
                '🚫 ${ChatMessage.deletedForEveryonePreviewLabel}';
            resolvedPreviewType = 'deleted';
          } else if (chosenPreviewMsg.hasAudio) {
            resolvedPreviewText = (chosenPreviewMsg.audioDurationSec ?? 0) > 0
                ? '🎤 Voice message (${chosenPreviewMsg.formattedAudioDuration})'
                : '🎤 Voice message';
            resolvedPreviewType = 'audio';
          } else if (chosenPreviewMsg.hasImage ||
              chosenPreviewMsg.messageType.toLowerCase() == 'image') {
            resolvedPreviewText = chosenPreviewMsg.toPreviewText();
            resolvedPreviewType = 'image';
          } else {
            resolvedPreviewText = chosenPreviewMsg.toPreviewText();
            resolvedPreviewType = chosenPreviewMsg.messageType;
          }
          final DateTime resolvedLastTime = chosenPreviewMsg.createdAt.toLocal();

          // Always synchronize the in-memory message cache with the latest server
          // snapshot (even when messages were deleted or edited) so deleted items
          // never resurface from stale cache.
          cacheMessagesForPair(
            myCanonicalId.isNotEmpty ? myCanonicalId : userId,
            canonicalOtherId,
            parsedVisibleList,
            extraIds1: myAliases,
            extraIds2: {otherRawId, canonicalOtherId},
          );

          return ChatConversation(
            otherUserId: canonicalOtherId,
            otherUserName: name,
            otherUsername: username,
            otherUserPhoto: photo,
            otherUserGame: gameTag,
            otherUserGameId: gameId,
            lastMessage: resolvedPreviewText,
            lastMessageType: resolvedPreviewType,
            lastMessageTime: resolvedLastTime,
            unreadCount: unread,
            isVerified: verified,
            isOnline: isOnline,
            lastSeen: lastSeenUtc,
          );
        }),
      );

      final Map<String, ChatConversation> deduplicated = {};
      for (final conv in resolvedList) {
        if (conv == null) continue;
        final key = conv.otherUserId.toLowerCase();
        final existing = deduplicated[key];
        if (existing == null) {
          deduplicated[key] = conv;
        } else {
          final isNewer = conv.lastMessageTime.isAfter(existing.lastMessageTime);
          final primary = isNewer ? conv : existing;
          final secondary = isNewer ? existing : conv;
          deduplicated[key] = ChatConversation(
            otherUserId: primary.otherUserId,
            otherUserName: primary.otherUserName != 'Gamer'
                ? primary.otherUserName
                : secondary.otherUserName,
            otherUsername: primary.otherUsername.isNotEmpty
                ? primary.otherUsername
                : secondary.otherUsername,
            otherUserPhoto: primary.otherUserPhoto.isNotEmpty
                ? primary.otherUserPhoto
                : secondary.otherUserPhoto,
            otherUserGame: primary.otherUserGame,
            otherUserGameId: primary.otherUserGameId.isNotEmpty
                ? primary.otherUserGameId
                : secondary.otherUserGameId,
            lastMessage: primary.lastMessage,
            lastMessageType: primary.lastMessageType,
            lastMessageTime: primary.lastMessageTime,
            unreadCount: primary.unreadCount + secondary.unreadCount,
            isVerified: primary.isVerified || secondary.isVerified,
            isOnline: primary.isOnline || secondary.isOnline,
            lastSeen: primary.lastSeen ?? secondary.lastSeen,
          );
        }
      }

      final conversations = deduplicated.values.toList()
        ..sort((a, b) => b.lastMessageTime.compareTo(a.lastMessageTime));
      final totalDirectUnreadFromList = conversations.fold<int>(
        0,
        (sum, item) => sum + item.unreadCount,
      );
      final totalGroupUnread = DmGroupChatService()
          .getTotalUnreadGroupMessagesCountSync(userId, myAliases);
      syncUnreadCounts(
        directUnread: totalDirectUnreadFromList,
        groupUnread: totalGroupUnread,
      );
      return conversations;
    } catch (e) {
      debugPrint('[DMS] getConversations error: $e');
      return [];
    }
  }

  Future<int> refreshUnreadCount([String? userId, bool force = false]) async {
    final nowUtc = DateTime.now().toUtc();
    if (!force &&
        _lastUnreadFetchUtc != null &&
        nowUtc.difference(_lastUnreadFetchUtc!).inSeconds < 25) {
      return unreadCountNotifier.value;
    }
    final authUid = _client.auth.currentUser?.id ?? '';
    final gamerUid = GamerAuthService().currentGamer?.uid ?? '';
    final effectiveUid = (userId != null && userId.trim().isNotEmpty)
        ? userId.trim()
        : (gamerUid.isNotEmpty ? gamerUid : authUid);
    if (effectiveUid.isEmpty) {
      syncUnreadCounts(directUnread: 0, groupUnread: 0);
      return 0;
    }
    _lastUnreadFetchUtc = nowUtc;
    final count = await getTotalUnreadCount(effectiveUid);
    return count;
  }

  Future<void> markAsRead({
    required String currentUserId,
    required String otherUserId,
  }) async {
    if (currentUserId.isEmpty || otherUserId.isEmpty) return;
    markPartnerReadOptimistically(otherUserId);
    try {
      await _ensureDmReadStateLoaded();
      unawaited(updateUserPresence(userId: currentUserId));

      final nowUtc = DateTime.now().toUtc();
      _dmPartnerLastReadUtc[otherUserId.trim().toLowerCase()] = nowUtc;
      _dmPartnerLastReadUtc[SupabaseService.toUuid(otherUserId).toLowerCase()] =
          nowUtc;

      final cachedPairMsgs = getCachedMessages(
        userId1: currentUserId,
        userId2: otherUserId,
      );
      if (cachedPairMsgs.isNotEmpty) {
        final markedList = <ChatMessage>[];
        for (final m in cachedPairMsgs) {
          if (m.id.trim().isNotEmpty) {
            _readDirectMessageIds.add(m.id.trim().toLowerCase());
          }
          markedList.add(
            m.isRead ? m : m.copyWith(isRead: true, seenAt: nowUtc.toLocal()),
          );
        }
        cacheMessagesForPair(currentUserId, otherUserId, markedList);
      }

      final myAliases = await getUserAliases(currentUserId);
      final otherAliases = await getUserAliases(otherUserId);
      for (final a in otherAliases) {
        final cleanA = a.trim().toLowerCase();
        if (cleanA.isNotEmpty) {
          _dmPartnerLastReadUtc[cleanA] = nowUtc;
        }
      }
      final myUuids = myAliases.where((a) => _uuidRegex.hasMatch(a)).toSet();
      final otherUuids =
          otherAliases.where((a) => _uuidRegex.hasMatch(a)).toSet();

      final myCanonical = await resolveToTableId(currentUserId);
      final otherCanonical = await resolveToTableId(otherUserId);
      if (myCanonical.isNotEmpty && _uuidRegex.hasMatch(myCanonical)) {
        myUuids.add(myCanonical);
      }
      if (otherCanonical.isNotEmpty) {
        _dmPartnerLastReadUtc[otherCanonical.trim().toLowerCase()] = nowUtc;
        if (_uuidRegex.hasMatch(otherCanonical)) {
          otherUuids.add(otherCanonical);
        }
      }
      if (myUuids.isEmpty) myUuids.add(SupabaseService.toUuid(currentUserId));
      if (otherUuids.isEmpty) {
        otherUuids.add(SupabaseService.toUuid(otherUserId));
      }
      unawaited(_saveDmReadStateToPrefs());

      final nowIso = nowUtc.toIso8601String();
      final tableList = <String>[
        'direct_messages',
        if (_hasLegacyMessagesTable == true) 'messages',
      ];
      for (final myId in myUuids) {
        for (final otherId in otherUuids) {
          for (final tableName in tableList) {
            bool updatedWithSeenAt = false;
            try {
              await _client
                  .from(tableName)
                  .update({'is_read': true, 'seen_at': nowIso})
                  .eq('sender_id', otherId)
                  .eq('receiver_id', myId)
                  .neq('is_read', true);
              updatedWithSeenAt = true;
            } catch (_) {}

            if (!updatedWithSeenAt) {
              try {
                await _client
                    .from(tableName)
                    .update({'is_read': true})
                    .eq('sender_id', otherId)
                    .eq('receiver_id', myId);
              } catch (_) {}
            }
          }
        }
      }
      await refreshUnreadCount(currentUserId, true);
    } catch (e) {
      debugPrint('[DMS] markAsRead error: $e');
    }
  }

  Future<int> getTotalUnreadCount(String userId) async {
    if (userId.isEmpty) return 0;
    try {
      await _ensureDmReadStateLoaded();
      await _ensurePerUserDeletionStateLoaded(userId);
      await DmGroupChatService().ensureGroupReadStateLoaded();

      final myAliases = await getUserAliases(userId);
      final myCanonical = await resolveToTableId(userId);
      if (myCanonical.isNotEmpty) {
        myAliases.add(myCanonical);
        myAliases.add(myCanonical.toLowerCase());
      }
      final currentAuthId = _client.auth.currentUser?.id ?? '';
      if (currentAuthId.isNotEmpty) {
        myAliases.add(currentAuthId);
        myAliases.add(currentAuthId.toLowerCase());
      }

      final myUuids = myAliases.where((a) => _uuidRegex.hasMatch(a)).toSet();
      if (myCanonical.isNotEmpty && _uuidRegex.hasMatch(myCanonical)) {
        myUuids.add(myCanonical);
      }
      if (myUuids.isEmpty) {
        myUuids.add(SupabaseService.toUuid(userId));
      }

      final filterParts = <String>[];
      for (final a in myUuids) {
        filterParts.add('receiver_id.eq.$a');
        filterParts.add('sender_id.eq.$a');
      }
      final orFilter = filterParts.join(',');

      final combinedRowsById = <String, Map<String, dynamic>>{};
      final unkeyedRows = <Map<String, dynamic>>[];

      void collectRows(List<dynamic> rawRows) {
        for (final r in rawRows) {
          if (r is! Map) continue;
          final map = Map<String, dynamic>.from(r);
          final id = (map['id'] ?? '').toString().trim().toLowerCase();
          if (id.isNotEmpty) {
            final existing = combinedRowsById[id];
            if (existing == null) {
              combinedRowsById[id] = map;
            } else {
              if (map['is_read'] == true) existing['is_read'] = true;
              if (existing['seen_at'] == null && map['seen_at'] != null) {
                existing['seen_at'] = map['seen_at'];
              }
            }
          } else {
            unkeyedRows.add(map);
          }
        }
      }

      try {
        final dmRows = await _client
            .from('direct_messages')
            .select()
            .or(orFilter)
            .order('created_at', ascending: false)
            .limit(150);
        collectRows(dmRows as List);
      } catch (_) {}

      if (_hasLegacyMessagesTable != false) {
        try {
          final msgRows = await _client
              .from('messages')
              .select()
              .or(orFilter)
              .order('created_at', ascending: false)
              .limit(100);
          _hasLegacyMessagesTable = true;
          collectRows(msgRows as List);
        } catch (e) {
          final errStr = e.toString().toLowerCase();
          if (errStr.contains('42p01') ||
              errStr.contains('does not exist') ||
              errStr.contains('pgrst205')) {
            _hasLegacyMessagesTable = false;
          }
        }
      }

      await _ensurePerUserDeletionStateLoaded(userId);

      final allRows = <Map<String, dynamic>>[
        ...combinedRowsById.values,
        ...unkeyedRows,
      ];

      final Map<String, DateTime> latestMySentUtcByPartner = {};
      final Map<String, DateTime> latestMySentUtcByGroup = {};
      final List<String> silentSyncIdsToCleanup = [];

      for (final row in allRows) {
        final parsed = ChatMessage.fromMap(row);
        if (parsed.isSilentGroupSync) {
          final rowId = (row['id'] ?? '').toString().trim();
          final rec = (row['receiver_id'] ?? '').toString().trim().toLowerCase();
          if (rowId.isNotEmpty &&
              row['is_read'] != true &&
              myAliases.any((a) => a.toLowerCase() == rec)) {
            silentSyncIdsToCleanup.add(rowId);
          }
          continue;
        }

        final sender = (row['sender_id'] ?? '').toString().trim();
        final receiver = (row['receiver_id'] ?? '').toString().trim();
        if (sender.isEmpty) continue;
        final isSentByMe =
            myAliases.any((a) => a.toLowerCase() == sender.toLowerCase());
        if (!isSentByMe) continue;

        final msgUtc = parseToUtc(row['created_at']) ?? parsed.createdAt.toUtc();
        if (parsed.isGroupMessage) {
          final gId = (parsed.groupId ?? '').trim();
          if (gId.isNotEmpty) {
            final prev = latestMySentUtcByGroup[gId];
            if (prev == null || msgUtc.isAfter(prev)) {
              latestMySentUtcByGroup[gId] = msgUtc;
            }
          }
        } else if (receiver.isNotEmpty) {
          final recLower = receiver.toLowerCase();
          final recUuidLower = SupabaseService.toUuid(recLower).toLowerCase();
          for (final k in {recLower, recUuidLower}) {
            final prev = latestMySentUtcByPartner[k];
            if (prev == null || msgUtc.isAfter(prev)) {
              latestMySentUtcByPartner[k] = msgUtc;
            }
          }
        }
      }

      if (silentSyncIdsToCleanup.isNotEmpty) {
        unawaited(() async {
          try {
            await _client
                .from('direct_messages')
                .update({'is_read': true})
                .inFilter('id', silentSyncIdsToCleanup.take(50).toList());
          } catch (_) {}
        }());
      }

      final unreadDirectIds = <String>{};
      int unkeyedDirectUnreadCount = 0;
      final Map<String, Set<String>> unreadGroupKeysByGroup = {};

      for (final row in allRows) {
        final parsed = ChatMessage.fromMap(row);
        if (parsed.isSilentGroupSync) continue;

        if (parsed.isGroupMessage) {
          final gId = (parsed.groupId ?? '').trim();
          if (gId.isEmpty) continue;
          if (DmGroupChatService().isGroupMessageUnreadForUser(
            parsed,
            userId: userId,
            myAliases: myAliases,
            latestMySentInGroupUtc: latestMySentUtcByGroup[gId],
          )) {
            unreadGroupKeysByGroup
                .putIfAbsent(gId, () => <String>{})
                .add(DmGroupChatService.groupMessageDedupeKey(parsed));
          }
          continue;
        }

        final sender = (row['sender_id'] ?? '').toString().trim();
        if (sender.isEmpty) continue;
        final partnerLower = sender.toLowerCase();
        final partnerUuidLower =
            SupabaseService.toUuid(partnerLower).toLowerCase();
        if (_isRawRowHiddenForCurrentUser(
          row,
          myAliases: myAliases,
          partnerId: sender,
          partnerExtraIds: {partnerLower, partnerUuidLower},
        )) {
          continue;
        }
        final latestMySent = latestMySentUtcByPartner[partnerLower] ??
            latestMySentUtcByPartner[partnerUuidLower];

        if (_isDirectRowUnreadForMe(
          row,
          myAliases: myAliases,
          partnerCandidateIds: {partnerLower, partnerUuidLower},
          latestMySentToPartnerUtc: latestMySent,
        )) {
          final id = (row['id'] ?? '').toString().trim().toLowerCase();
          if (id.isNotEmpty) {
            unreadDirectIds.add(id);
          } else {
            unkeyedDirectUnreadCount++;
          }
        }
      }

      DmGroupChatService().syncGroupUnreadCountsFromMap(
        unreadGroupKeysByGroup,
        activeMemberUid: userId,
        myAliases: myAliases,
      );

      final totalDirectUnread =
          unreadDirectIds.length + unkeyedDirectUnreadCount;
      final totalGroupUnread = unreadGroupKeysByGroup.values.fold<int>(
        0,
        (sum, keys) => sum + keys.length,
      );
      syncUnreadCounts(
        directUnread: totalDirectUnread,
        groupUnread: totalGroupUnread,
      );
      return totalDirectUnread + totalGroupUnread;
    } catch (e) {
      debugPrint('[DMS] getTotalUnreadCount error: $e');
      return unreadCountNotifier.value;
    }
  }

  Stream<int> getUnreadCountStream(String userId) =>
      _getUnreadCountStreamInternal(userId).asBroadcastStream();

  Stream<int> _getUnreadCountStreamInternal(String userId) async* {
    if (userId.isEmpty) {
      yield 0;
      return;
    }
    while (true) {
      yield await getTotalUnreadCount(userId);
      await Future.delayed(const Duration(seconds: 45));
    }
  }

  String _resolveDeletionScopeUserKey([String? userId]) {
    final authUid = (_client.auth.currentUser?.id ?? '').trim();
    if (authUid.isNotEmpty) {
      return authUid.toLowerCase();
    }
    final gamerUid = (GamerAuthService().currentGamer?.uid ?? '').trim();
    final raw = (userId != null && userId.trim().isNotEmpty)
        ? userId.trim()
        : gamerUid;
    return raw.trim().toLowerCase();
  }

  Future<void> _ensurePerUserDeletionStateLoaded([
    String? userId,
    bool forceCloudSync = false,
    bool skipNetworkSync = false,
  ]) async {
    final scopeKey = _resolveDeletionScopeUserKey(userId);
    if (scopeKey.isEmpty) return;

    final bool userChanged = _loadedDeletionStateUserKey != scopeKey;
    if (userChanged) {
      _loadedDeletionStateUserKey = scopeKey;
      _lastCloudDeletionSyncUtc = null;
      _hiddenDirectMessageIds.clear();
      _clearedConversationCutoffUtc.clear();
      _genericClearedCutoffUtc.clear();
      _genericHiddenMessageIds.clear();

      try {
        final prefs = await SharedPreferences.getInstance();
        final rawIds = prefs.getStringList('$_dmHiddenMessagesKeyPrefix$scopeKey');
        if (rawIds != null) {
          for (final id in rawIds) {
            final clean = id.trim().toLowerCase();
            if (clean.isNotEmpty) _hiddenDirectMessageIds.add(clean);
          }
        }
        final rawCleared =
            prefs.getString('$_dmClearedConversationsKeyPrefix$scopeKey');
        if (rawCleared != null && rawCleared.isNotEmpty) {
          final decoded = jsonDecode(rawCleared);
          if (decoded is Map) {
            decoded.forEach((k, v) {
              final key = k.toString().trim().toLowerCase();
              final parsed = parseToUtc(v);
              if (key.isNotEmpty && parsed != null) {
                if (key.startsWith('chat:') ||
                    key.startsWith('match:') ||
                    key.startsWith('group:')) {
                  _genericClearedCutoffUtc[key] = parsed;
                } else {
                  _clearedConversationCutoffUtc[key] = parsed;
                }
              }
            });
          }
        }
        final rawGenericHidden =
            prefs.getString('dm_generic_hidden_msgs_v1_$scopeKey');
        if (rawGenericHidden != null && rawGenericHidden.isNotEmpty) {
          final decoded = jsonDecode(rawGenericHidden);
          if (decoded is Map) {
            decoded.forEach((k, v) {
              final key = k.toString().trim().toLowerCase();
              if (key.isNotEmpty && v is List) {
                _genericHiddenMessageIds[key] = v
                    .map((e) => e.toString().trim().toLowerCase())
                    .where((e) => e.isNotEmpty)
                    .toSet();
              }
            });
          }
        }
      } catch (_) {}

      // Also merge any per-user deletion state stored in this user's own Supabase Auth metadata
      try {
        final meta = _client.auth.currentUser?.userMetadata;
        final cloudState = meta?['dm_deleted_state'];
        if (cloudState is Map) {
          final cloudHidden = cloudState['hidden_msg_ids'];
          if (cloudHidden is List) {
            for (final item in cloudHidden) {
              final clean = item.toString().trim().toLowerCase();
              if (clean.isNotEmpty) _hiddenDirectMessageIds.add(clean);
            }
          }
          final cloudCleared = cloudState['cleared_conv_utc'];
          if (cloudCleared is Map) {
            cloudCleared.forEach((k, v) {
              final key = k.toString().trim().toLowerCase();
              final parsed = parseToUtc(v);
              if (key.isNotEmpty && parsed != null) {
                if (key.startsWith('chat:') ||
                    key.startsWith('match:') ||
                    key.startsWith('group:')) {
                  final existing = _genericClearedCutoffUtc[key];
                  if (existing == null || parsed.isAfter(existing)) {
                    _genericClearedCutoffUtc[key] = parsed;
                  }
                } else {
                  final existing = _clearedConversationCutoffUtc[key];
                  if (existing == null || parsed.isAfter(existing)) {
                    _clearedConversationCutoffUtc[key] = parsed;
                  }
                }
              }
            });
          }
        }
      } catch (_) {}
    }

    // Sync authoritative per-user rows from public.user_conversation_state (strictly filtered by auth.uid())
    if (skipNetworkSync) return;
    final authUid = (_client.auth.currentUser?.id ?? '').trim();
    final bool shouldSyncCloud = authUid.isNotEmpty &&
        (userChanged ||
            forceCloudSync ||
            _lastCloudDeletionSyncUtc == null ||
            DateTime.now()
                    .toUtc()
                    .difference(_lastCloudDeletionSyncUtc!)
                    .inSeconds >=
                30);

    if (shouldSyncCloud) {
      _lastCloudDeletionSyncUtc = DateTime.now().toUtc();
      try {
        final rows = await _client
            .from('user_conversation_state')
            .select('conversation_key, partner_id, cleared_before, hidden_message_ids')
            .eq('user_id', authUid)
            .timeout(const Duration(seconds: 4));

        if (rows is List) {
          for (final raw in rows) {
            if (raw is! Map) continue;
            final convKey =
                (raw['conversation_key'] ?? '').toString().trim().toLowerCase();
            final partnerId =
                (raw['partner_id'] ?? '').toString().trim().toLowerCase();
            final clearedBefore = parseToUtc(raw['cleared_before']);

            if (convKey.startsWith('dm:')) {
              final keyPart = convKey.substring(3).trim();
              if (clearedBefore != null && clearedBefore.millisecondsSinceEpoch > 0) {
                for (final alias in <String>{
                  if (keyPart.isNotEmpty) keyPart,
                  if (partnerId.isNotEmpty) partnerId,
                }) {
                  final existing = _clearedConversationCutoffUtc[alias];
                  if (existing == null || clearedBefore.isAfter(existing)) {
                    _clearedConversationCutoffUtc[alias] = clearedBefore;
                  }
                }
              }
              final hidden = raw['hidden_message_ids'];
              if (hidden is List) {
                for (final h in hidden) {
                  final clean = h.toString().trim().toLowerCase();
                  if (clean.isNotEmpty) _hiddenDirectMessageIds.add(clean);
                }
              }
            } else if (convKey.isNotEmpty) {
              if (clearedBefore != null && clearedBefore.millisecondsSinceEpoch > 0) {
                final existing = _genericClearedCutoffUtc[convKey];
                if (existing == null || clearedBefore.isAfter(existing)) {
                  _genericClearedCutoffUtc[convKey] = clearedBefore;
                }
              }
              final hidden = raw['hidden_message_ids'];
              if (hidden is List) {
                final set = _genericHiddenMessageIds.putIfAbsent(
                    convKey, () => <String>{});
                for (final h in hidden) {
                  final clean = h.toString().trim().toLowerCase();
                  if (clean.isNotEmpty) set.add(clean);
                }
              }
            }
          }
        }
      } catch (_) {
        // Gracefully ignore if user_conversation_state migration is not yet applied
      }
    }
  }

  Future<void> _persistPerUserDeletionState([String? userId]) async {
    final scopeKey = _resolveDeletionScopeUserKey(userId);
    if (scopeKey.isEmpty) return;

    // Keep storage compact while retaining recent hidden message IDs
    final cappedHidden = _hiddenDirectMessageIds.length > 500
        ? _hiddenDirectMessageIds
            .skip(_hiddenDirectMessageIds.length - 500)
            .toList()
        : _hiddenDirectMessageIds.toList();
    final clearedMap = <String, String>{};
    _clearedConversationCutoffUtc.forEach((k, v) {
      clearedMap[k] = v.toUtc().toIso8601String();
    });
    _genericClearedCutoffUtc.forEach((k, v) {
      clearedMap[k] = v.toUtc().toIso8601String();
    });

    final genericHiddenJson = <String, List<String>>{};
    _genericHiddenMessageIds.forEach((k, v) {
      genericHiddenJson[k] = v.toList();
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        '$_dmHiddenMessagesKeyPrefix$scopeKey',
        cappedHidden,
      );
      await prefs.setString(
        '$_dmClearedConversationsKeyPrefix$scopeKey',
        jsonEncode(clearedMap),
      );
      await prefs.setString(
        'dm_generic_hidden_msgs_v1_$scopeKey',
        jsonEncode(genericHiddenJson),
      );
    } catch (_) {}

    // Persist in current user's own Supabase Auth userMetadata (strictly per-user; never affects the other participant)
    if (_client.auth.currentUser != null) {
      unawaited(() async {
        try {
          await _client.auth.updateUser(
            UserAttributes(
              data: {
                'dm_deleted_state': {
                  'hidden_msg_ids': cappedHidden.take(250).toList(),
                  'cleared_conv_utc': clearedMap,
                },
              },
            ),
          );
        } catch (e) {
          debugPrint('[DMS] sync dm_deleted_state metadata note: $e');
        }
      }());
    }
  }

  Future<void> ensurePerUserDeletionStateLoaded([
    String? userId,
    bool forceCloudSync = false,
    bool skipNetworkSync = false,
  ]) =>
      _ensurePerUserDeletionStateLoaded(
        userId,
        forceCloudSync,
        skipNetworkSync,
      );

  DateTime? getCachedGenericClearedBefore(String conversationKey) {
    final key = conversationKey.trim().toLowerCase();
    if (key.isEmpty) return null;
    if (key.startsWith('dm:')) {
      return _clearedConversationCutoffUtc[key.substring(3)];
    }
    return _genericClearedCutoffUtc[key];
  }

  bool isGenericMessageHiddenSync(String conversationKey, String messageId) {
    final key = conversationKey.trim().toLowerCase();
    final msgKey = messageId.trim().toLowerCase();
    if (msgKey.isEmpty) return false;
    if (_hiddenDirectMessageIds.contains(msgKey)) return true;
    if (key.isNotEmpty &&
        (_genericHiddenMessageIds[key]?.contains(msgKey) ?? false)) {
      return true;
    }
    return false;
  }

  bool isRowDeletedForCurrentUser(
    Map<String, dynamic> row, {
    Set<String>? myAliases,
  }) {
    final lowerAliases = <String>{
      ...?myAliases?.map((a) => a.trim().toLowerCase()),
    };
    final authUid = (_client.auth.currentUser?.id ?? '').trim().toLowerCase();
    if (authUid.isNotEmpty) lowerAliases.add(authUid);
    final gamerUid = (GamerAuthService().currentGamer?.uid ?? '').trim().toLowerCase();
    if (gamerUid.isNotEmpty) lowerAliases.add(gamerUid);

    final deletedFor = row['deleted_for'];
    if (deletedFor is List) {
      for (final entry in deletedFor) {
        final clean = entry.toString().trim().toLowerCase();
        if (clean.isNotEmpty && lowerAliases.contains(clean)) {
          return true;
        }
      }
    }
    return false;
  }

  bool isGenericMessageFilteredOutSync({
    required String conversationKey,
    String? messageId,
    String? secondaryMessageId,
    required DateTime createdAtUtc,
    Map<String, dynamic>? rawRow,
    Set<String>? myAliases,
  }) {
    final key = conversationKey.trim().toLowerCase();
    if (messageId != null &&
        messageId.trim().isNotEmpty &&
        isGenericMessageHiddenSync(key, messageId)) {
      return true;
    }
    if (secondaryMessageId != null &&
        secondaryMessageId.trim().isNotEmpty &&
        isGenericMessageHiddenSync(key, secondaryMessageId)) {
      return true;
    }
    if (rawRow != null &&
        isRowDeletedForCurrentUser(rawRow, myAliases: myAliases)) {
      return true;
    }
    final cutoff = getCachedGenericClearedBefore(key);
    if (cutoff != null && !createdAtUtc.toUtc().isAfter(cutoff)) {
      return true;
    }
    return false;
  }

  Future<DateTime?> getConversationClearedBefore(
    String conversationKey, {
    String? userId,
  }) async {
    final key = conversationKey.trim().toLowerCase();
    if (key.isEmpty) return null;
    await _ensurePerUserDeletionStateLoaded(userId);
    if (key.startsWith('dm:')) {
      return _clearedConversationCutoffUtc[key.substring(3)];
    }
    return _genericClearedCutoffUtc[key];
  }

  Future<Set<String>> getHiddenMessageIdsForConversation(
    String conversationKey, {
    String? userId,
  }) async {
    final key = conversationKey.trim().toLowerCase();
    if (key.isEmpty) return <String>{};
    await _ensurePerUserDeletionStateLoaded(userId);
    if (key.startsWith('dm:')) {
      return Set<String>.from(_hiddenDirectMessageIds);
    }
    return Set<String>.from(_genericHiddenMessageIds[key] ?? const <String>{});
  }

  /// Clears/hides a non-DM conversation (legacy `chats`, `match_messages`, `match_chat`)
  /// strictly for the current user's account without ever hard-deleting shared DB rows.
  Future<void> clearGenericConversationForMe({
    required String conversationKey,
    String? partnerId,
    String? userId,
    DateTime? beforeUtc,
  }) async {
    final key = conversationKey.trim().toLowerCase();
    if (key.isEmpty) return;
    await _ensurePerUserDeletionStateLoaded(userId);
    final cutoff = (beforeUtc ?? DateTime.now().toUtc())
        .toUtc()
        .add(const Duration(seconds: 2));
    _genericClearedCutoffUtc[key] = cutoff;
    await _persistPerUserDeletionState(userId);

    final authUid = (_client.auth.currentUser?.id ?? '').trim();
    if (authUid.isNotEmpty) {
      unawaited(() async {
        try {
          await _client.rpc(
            'clear_conversation_for_me',
            params: {
              'p_conversation_key': key,
              'p_partner_id': partnerId?.trim().toLowerCase(),
              'p_before': cutoff.toIso8601String(),
            },
          );
        } catch (_) {
          try {
            await _client.from('user_conversation_state').upsert(
              {
                'user_id': authUid,
                'conversation_key': key,
                if (partnerId != null && partnerId.trim().isNotEmpty)
                  'partner_id': partnerId.trim().toLowerCase(),
                'cleared_before': cutoff.toIso8601String(),
                'updated_at': DateTime.now().toUtc().toIso8601String(),
              },
              onConflict: 'user_id,conversation_key',
            );
          } catch (_) {}
        }
      }());
    }
  }

  /// Hides a single message in a match/legacy chat strictly for the current user's account
  /// without ever hard-deleting the shared row for other participants.
  Future<void> hideGenericMessageForMe({
    required String conversationKey,
    required String messageId,
    String? userId,
  }) async {
    final key = conversationKey.trim().toLowerCase();
    final msgKey = messageId.trim().toLowerCase();
    if (key.isEmpty || msgKey.isEmpty) return;
    await _ensurePerUserDeletionStateLoaded(userId);
    _genericHiddenMessageIds.putIfAbsent(key, () => <String>{}).add(msgKey);
    await _persistPerUserDeletionState(userId);

    final authUid = (_client.auth.currentUser?.id ?? '').trim();
    if (authUid.isNotEmpty) {
      unawaited(() async {
        try {
          await _client.rpc(
            'hide_message_for_me',
            params: {
              'p_conversation_key': key,
              'p_message_id': msgKey,
            },
          );
        } catch (_) {}
      }());
    }
  }

  DateTime? _getClearedCutoffForPartner(
    String partnerId, {
    Set<String>? partnerExtraIds,
  }) {
    final keys = <String>{
      if (partnerId.trim().isNotEmpty) partnerId.trim().toLowerCase(),
      if (partnerId.trim().isNotEmpty)
        SupabaseService.toUuid(partnerId.trim()).toLowerCase(),
      ...?partnerExtraIds?.map((e) => e.trim().toLowerCase()),
    };
    DateTime? latest;
    for (final k in keys) {
      if (k.isEmpty) continue;
      final dt = _clearedConversationCutoffUtc[k];
      if (dt != null && (latest == null || dt.isAfter(latest))) {
        latest = dt;
      }
    }
    return latest;
  }

  bool _isMessageHiddenForCurrentUser({
    required String messageId,
    required DateTime createdAtUtc,
    required String partnerId,
    Set<String>? partnerExtraIds,
  }) {
    final lowerId = messageId.trim().toLowerCase();
    if (lowerId.isNotEmpty && _hiddenDirectMessageIds.contains(lowerId)) {
      return true;
    }
    final cutoff = _getClearedCutoffForPartner(
      partnerId,
      partnerExtraIds: partnerExtraIds,
    );
    if (cutoff != null && !createdAtUtc.toUtc().isAfter(cutoff)) {
      return true;
    }
    return false;
  }

  bool _isRawRowHiddenForCurrentUser(
    Map<String, dynamic> row, {
    required Set<String> myAliases,
    required String partnerId,
    Set<String>? partnerExtraIds,
  }) {
    final lowerAliases = myAliases.map((a) => a.trim().toLowerCase()).toSet();
    final authUid = (_client.auth.currentUser?.id ?? '').trim().toLowerCase();
    if (authUid.isNotEmpty) lowerAliases.add(authUid);

    final rowId = (row['id'] ?? '').toString().trim().toLowerCase();
    if (rowId.isNotEmpty && _hiddenDirectMessageIds.contains(rowId)) {
      return true;
    }

    // Check DB-level per-user soft-deletion columns if present on direct_messages
    final deletedFor = row['deleted_for'];
    if (deletedFor is List) {
      for (final entry in deletedFor) {
        final clean = entry.toString().trim().toLowerCase();
        if (clean.isNotEmpty && lowerAliases.contains(clean)) {
          return true;
        }
      }
    }

    final sender = (row['sender_id'] ?? '').toString().trim().toLowerCase();
    final receiver = (row['receiver_id'] ?? '').toString().trim().toLowerCase();
    if (row['deleted_by_sender'] == true && lowerAliases.contains(sender)) {
      return true;
    }
    if (row['deleted_by_receiver'] == true && lowerAliases.contains(receiver)) {
      return true;
    }

    final createdAtUtc =
        parseToUtc(row['created_at']) ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final cutoff = _getClearedCutoffForPartner(
      partnerId,
      partnerExtraIds: partnerExtraIds,
    );
    if (cutoff != null && !createdAtUtc.isAfter(cutoff)) {
      return true;
    }
    return false;
  }

  /// Soft-deletes a single direct message ONLY for the current user's view/account.
  /// Never hard-deletes rows from direct_messages so the other participant keeps their chat intact.
  Future<void> deleteMessage(
    String messageId, {
    String? userId,
    String? partnerId,
  }) async {
    if (messageId.trim().isEmpty) return;
    await _ensurePerUserDeletionStateLoaded(userId);
    final cleanMsgId = messageId.trim();
    final lowerId = cleanMsgId.toLowerCase();
    _hiddenDirectMessageIds.add(lowerId);

    for (final key in _conversationMessagesCache.keys.toList()) {
      final list = _conversationMessagesCache[key];
      if (list != null && list.any((m) => m.id.toLowerCase() == lowerId)) {
        _conversationMessagesCache[key] = List<ChatMessage>.unmodifiable(
          list.where((m) => m.id.toLowerCase() != lowerId),
        );
      }
    }

    await _persistPerUserDeletionState(userId);

    // Sync per-user deletion to Supabase via RPCs (never deletes rows for the other participant)
    unawaited(() async {
      if (_uuidRegex.hasMatch(cleanMsgId)) {
        try {
          await _client.rpc(
            'mark_dm_deleted_for_me',
            params: {'p_message_id': cleanMsgId},
          );
        } catch (e) {
          debugPrint('[DMS] mark_dm_deleted_for_me note: $e');
        }
      }
      final cleanPartner = (partnerId ?? '').trim().toLowerCase();
      final convKey = cleanPartner.isNotEmpty ? 'dm:$cleanPartner' : 'dm:__single__';
      try {
        await _client.rpc(
          'hide_message_for_me',
          params: {
            'p_conversation_key': convKey,
            'p_message_id': lowerId,
          },
        );
      } catch (e) {
        debugPrint('[DMS] hide_message_for_me note: $e');
      }
    }());

    requestConversationsRefresh();
  }

  /// Deletes a message for everyone (sender in DM, or sender/group admin in Group Chat).
  /// Enforces sender ownership (unless [allowGroupAdminOverride] is explicitly verified
  /// by [DmGroupChatService]) and syncs the deleted tombstone across Supabase, fan-out rows,
  /// in-memory caches, and conversation previews.
  Future<bool> deleteMessageForEveryone({
    required ChatMessage message,
    required String currentUserId,
    bool allowGroupAdminOverride = false,
  }) async {
    final msgId = message.id.trim();
    final cleanGroupMsgId = (message.groupMessageId ?? '').trim();
    if ((msgId.isEmpty || msgId.startsWith('temp_')) &&
        cleanGroupMsgId.isEmpty) {
      return false;
    }

    try {
      final canonicalUserId = await resolveToTableId(currentUserId);
      final effectiveUid =
          canonicalUserId.isNotEmpty ? canonicalUserId : currentUserId.trim();
      final authUid = (_client.auth.currentUser?.id ?? '').trim();
      if (effectiveUid.isEmpty && authUid.isEmpty) return false;

      final actorUid = effectiveUid.isNotEmpty ? effectiveUid : authUid;
      final myAliases = await getUserAliases(actorUid);
      final myAliasesLower = <String>{
        actorUid.toLowerCase(),
        SupabaseService.toUuid(actorUid).toLowerCase(),
        if (authUid.isNotEmpty) authUid.toLowerCase(),
        ...myAliases.map((a) => a.trim().toLowerCase()),
      }..removeWhere((e) => e.isEmpty);

      final senderTrim = message.senderId.trim().toLowerCase();
      final senderUuid = senderTrim.isNotEmpty
          ? SupabaseService.toUuid(senderTrim).toLowerCase()
          : '';
      final bool isSender = senderTrim.isNotEmpty &&
          (myAliasesLower.contains(senderTrim) ||
              (senderUuid.isNotEmpty && myAliasesLower.contains(senderUuid)));

      if (!isSender && !allowGroupAdminOverride) {
        debugPrint(
            '[DMS] deleteMessageForEveryone denied: actor is not the sender.');
        return false;
      }

      final encodedDeleted = ChatMessage.encodeMessageWithMetadata(
        cleanMessage: '',
        messageType: 'deleted',
        groupId: message.groupId,
        groupMessageId: message.groupMessageId,
        senderName: message.senderName,
        senderAvatar: message.senderAvatar,
        isDeletedForEveryone: true,
        deletedBy: actorUid,
      );

      final bool hasValidUuidMsgId = _uuidRegex.hasMatch(msgId);
      bool persisted = false;

      // 1. Prefer SECURITY DEFINER RPC when deployed on Supabase
      try {
        final rpcResult = await _client.rpc(
          'delete_chat_message_for_everyone',
          params: {
            'p_message_id': hasValidUuidMsgId ? msgId : null,
            'p_encoded_message': encodedDeleted,
            'p_group_msg_id':
                cleanGroupMsgId.isNotEmpty ? cleanGroupMsgId : null,
            'p_allow_group_admin': allowGroupAdminOverride,
          },
        );
        if (rpcResult == true) {
          persisted = true;
        }
      } catch (e) {
        debugPrint('[DMS] delete_chat_message_for_everyone RPC note: $e');
      }

      // 2. Fallback: update direct_messages (and legacy messages) rows directly
      if (!persisted) {
        final targetRowIds = <String>[];
        if (hasValidUuidMsgId) {
          targetRowIds.add(msgId);
        }
        if (cleanGroupMsgId.isNotEmpty) {
          try {
            final siblingRows = await _client
                .from('direct_messages')
                .select('id')
                .ilike('message', '%"grp_msg_id":"$cleanGroupMsgId"%')
                .limit(100);
            for (final r in (siblingRows as List)) {
              if (r is Map) {
                final rid = (r['id'] ?? '').toString().trim();
                if (rid.isNotEmpty && !targetRowIds.contains(rid)) {
                  targetRowIds.add(rid);
                }
              }
            }
          } catch (_) {}
        }

        final tables = _hasLegacyMessagesTable == false
            ? const ['direct_messages']
            : const ['direct_messages', 'messages'];

        for (final tableName in tables) {
          for (final targetId in targetRowIds) {
            bool rowUpdated = false;
            try {
              final res = await _client
                  .from(tableName)
                  .update({
                    'message': encodedDeleted,
                    'message_type': 'deleted',
                    'image_url': null,
                    'audio_url': null,
                    'reactions': const <String, dynamic>{},
                  })
                  .eq('id', targetId)
                  .select('id');
              if (res is List && res.isNotEmpty) {
                rowUpdated = true;
              }
            } catch (_) {}

            if (!rowUpdated) {
              try {
                final res = await _client
                    .from(tableName)
                    .update({
                      'message': encodedDeleted,
                      'image_url': null,
                      'audio_url': null,
                    })
                    .eq('id', targetId)
                    .select('id');
                if (res is List && res.isNotEmpty) {
                  rowUpdated = true;
                }
              } catch (_) {}
            }

            if (!rowUpdated) {
              try {
                final res = await _client
                    .from(tableName)
                    .update({'message': encodedDeleted})
                    .eq('id', targetId)
                    .select('id');
                if (res is List && res.isNotEmpty) {
                  rowUpdated = true;
                }
              } catch (_) {}
            }

            // Last-resort fallback for sender-only DELETE RLS policies
            if (!rowUpdated && isSender) {
              try {
                final res = await _client
                    .from(tableName)
                    .delete()
                    .eq('id', targetId)
                    .select('id');
                if (res is List && res.isNotEmpty) {
                  rowUpdated = true;
                }
              } catch (_) {}
            }

            if (rowUpdated) {
              persisted = true;
            }
          }
        }
      }

      if (!persisted) {
        return false;
      }

      final deletedVersion = message.copyWith(
        message: '',
        messageType: 'deleted',
        imageUrl: null,
        mediaUrl: null,
        audioUrl: null,
        audioDurationSec: null,
        reactions: const {},
        isDeletedForEveryone: true,
        deletedBy: actorUid,
      );
      _upsertMessageInCache(deletedVersion);
      requestConversationsRefresh();
      return true;
    } catch (e) {
      debugPrint('[DMS] deleteMessageForEveryone error: $e');
      return false;
    }
  }

  /// Soft-deletes/clears a direct conversation ONLY for the current user's view/account.
  /// All existing messages up to now are hidden for this user; future new messages appear normally.
  /// The other participant's chat and messages are completely untouched.
  Future<void> deleteConversationForMe({
    required String myUserId,
    required String otherUserId,
  }) async {
    if (myUserId.trim().isEmpty || otherUserId.trim().isEmpty) return;
    await _ensurePerUserDeletionStateLoaded(myUserId);

    final otherAliases = <String>{
      otherUserId.trim().toLowerCase(),
      SupabaseService.toUuid(otherUserId.trim()).toLowerCase(),
    };
    try {
      final resolved = await resolveToTableId(otherUserId);
      if (resolved.isNotEmpty) otherAliases.add(resolved.toLowerCase());
      final fetchedAliases = await getUserAliases(otherUserId);
      for (final a in fetchedAliases) {
        if (a.trim().isNotEmpty) otherAliases.add(a.trim().toLowerCase());
      }
    } catch (_) {}

    DateTime cutoffUtc = DateTime.now().toUtc().add(const Duration(seconds: 2));
    final cachedMsgs = getCachedMessages(
      userId1: myUserId,
      userId2: otherUserId,
    );
    for (final m in cachedMsgs) {
      if (m.id.trim().isNotEmpty) {
        _hiddenDirectMessageIds.add(m.id.trim().toLowerCase());
      }
      final mUtc = m.createdAt.toUtc();
      if (mUtc.isAfter(cutoffUtc)) {
        cutoffUtc = mUtc.add(const Duration(seconds: 1));
      }
    }

    for (final alias in otherAliases) {
      if (alias.isNotEmpty) {
        _clearedConversationCutoffUtc[alias] = cutoffUtc;
      }
    }

    // Clear in-memory message cache for this user/partner pair
    final myKnown = _knownUuidsSync(myUserId)
      ..add(myUserId.trim().toLowerCase());
    for (final mKey in myKnown) {
      for (final oKey in otherAliases) {
        final pairKey = _pairCacheKey(mKey, oKey);
        if (pairKey.isNotEmpty) {
          _conversationMessagesCache.remove(pairKey);
        }
      }
    }

    // Mark as read locally so unread badge clears immediately for this user
    markPartnerReadOptimistically(otherUserId);
    await _persistPerUserDeletionState(myUserId);

    // Persist per-user state in Supabase (user_conversation_state + direct_messages.deleted_for).
    // NEVER deletes rows from direct_messages so the other participant keeps their chat intact.
    final authUid = (_client.auth.currentUser?.id ?? '').trim();
    final targetOtherUuid = otherAliases.firstWhere(
      (a) => _uuidRegex.hasMatch(a),
      orElse: () => '',
    );
    if (authUid.isNotEmpty) {
      unawaited(() async {
        bool rpcOk = false;
        if (targetOtherUuid.isNotEmpty) {
          try {
            await _client.rpc(
              'clear_dm_conversation_for_me',
              params: {
                'p_other_user_id': targetOtherUuid,
                'p_before': cutoffUtc.toIso8601String(),
              },
            );
            rpcOk = true;
          } catch (_) {}
        }
        // Direct per-user upsert fallback on public.user_conversation_state (strictly scoped to auth.uid())
        if (!rpcOk) {
          for (final alias in otherAliases) {
            if (alias.isEmpty) continue;
            try {
              await _client.from('user_conversation_state').upsert(
                {
                  'user_id': authUid,
                  'conversation_key': 'dm:$alias',
                  'partner_id': alias,
                  'cleared_before': cutoffUtc.toIso8601String(),
                  'updated_at': DateTime.now().toUtc().toIso8601String(),
                },
                onConflict: 'user_id,conversation_key',
              );
            } catch (_) {}
          }
        }
      }());
    }

    requestConversationsRefresh();
  }
}