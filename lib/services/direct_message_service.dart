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

  final _client = SupabaseService.client;
  static final Map<String, String> _resolvedUuidCache = {};
  static final Map<String, Set<String>> _userAliasesCache = {};
  static final Map<String, List<ChatMessage>> _conversationMessagesCache = {};
  static final Map<String, bool> _showOnlineLastSeenCache = {};
  static final Map<String, Map<String, bool>> _perUserDmPermissionsCache = {};
  static final Map<String, DmAccessResult> _dmAccessCache = {};
  static final Map<String, DateTime> _dmAccessCacheTime = {};
  DateTime? _lastPresenceUpdateUtc;

  static final ValueNotifier<int> unreadCountNotifier = ValueNotifier<int>(0);
  static final RegExp _uuidRegex = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

  static const String voiceMessagesBucket = 'voice-messages';
  static const int onlineWindowMinutes = 2;

  String? lastSendErrorMessage;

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
    for (final c1 in ids1) {
      for (final c2 in ids2) {
        if (c1 == c2) continue;
        final key = _pairCacheKey(c1, c2);
        if (key.isNotEmpty) {
          _conversationMessagesCache[key] = snapshot;
        }
      }
    }
  }

  void _upsertMessageInCache(ChatMessage message) {
    if (message.senderId.isEmpty || message.receiverId.isEmpty) return;
    final existing = List<ChatMessage>.from(
      getCachedMessages(
        userId1: message.senderId,
        userId2: message.receiverId,
      ),
    );
    final idx = message.id.isNotEmpty
        ? existing.indexWhere(
            (m) => m.id.toLowerCase() == message.id.toLowerCase(),
          )
        : -1;
    if (idx >= 0) {
      existing[idx] = message;
    } else {
      existing.add(message);
      existing.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    }
    cacheMessagesForPair(message.senderId, message.receiverId, existing);
  }

  static String formatLastSeen(DateTime? lastSeenUtc, {bool isOnline = false}) {
    if (isOnline) return 'Online';
    if (lastSeenUtc == null) return 'Offline';
    final local = lastSeenUtc.toLocal();
    final now = DateTime.now();
    final diff = now.difference(local);
    if (diff.inSeconds < 60 && diff.inSeconds >= -300) return 'Last seen just now';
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
    final ownerUuid = SupabaseService.toUuid(ownerId.trim()).toLowerCase();
    final targetClean = targetUserId.trim().toLowerCase();
    final targetUuid = SupabaseService.toUuid(targetClean).toLowerCase();
    final map = _perUserDmPermissionsCache[ownerUuid];
    if (map == null) return true;
    if (map.containsKey(targetUuid)) return map[targetUuid]!;
    if (map.containsKey(targetClean)) return map[targetClean]!;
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
    final key = '$s->$t';
    final ts = _dmAccessCacheTime[key];
    if (ts != null && DateTime.now().difference(ts).inSeconds < 45) {
      return _dmAccessCache[key];
    }
    return _dmAccessCache[key];
  }

  /// Checks whether [senderId] is allowed to send Direct Messages to [targetUserId].
  /// Rule 1: If sender is NEITHER a friend/ally NOR a team member of targetUserId,
  ///         Direct Messages are ALWAYS locked/blocked.
  /// Rule 2: If sender IS a friend/ally or team member, check targetUserId's
  ///         per-user DM lock/unlock toggle (`dm_user_permissions`) and global DM setting.
  Future<DmAccessResult> checkDmAccess({
    required String senderId,
    required String targetUserId,
    bool forceRefresh = false,
  }) async {
    final cleanSender = senderId.trim();
    final cleanTarget = targetUserId.trim();
    if (cleanSender.isEmpty || cleanTarget.isEmpty) {
      return const DmAccessResult(
        allowed: false,
        reason: 'Unable to verify direct message permissions.',
      );
    }

    final resolvedPair = await Future.wait<String>([
      resolveToTableId(cleanSender).timeout(
        const Duration(seconds: 4),
        onTimeout: () => SupabaseService.toUuid(cleanSender),
      ),
      resolveToTableId(cleanTarget).timeout(
        const Duration(seconds: 4),
        onTimeout: () => SupabaseService.toUuid(cleanTarget),
      ),
    ]);

    final senderUuid = SupabaseService.toUuid(
      resolvedPair[0].isNotEmpty ? resolvedPair[0] : cleanSender,
    ).toLowerCase();
    final targetUuid = SupabaseService.toUuid(
      resolvedPair[1].isNotEmpty ? resolvedPair[1] : cleanTarget,
    ).toLowerCase();

    if (senderUuid == targetUuid) {
      return const DmAccessResult(
        allowed: false,
        reason: 'You cannot send a direct message to yourself.',
      );
    }

    final cacheKey = '$senderUuid->$targetUuid';
    if (!forceRefresh && _dmAccessCache.containsKey(cacheKey)) {
      final ts = _dmAccessCacheTime[cacheKey];
      if (ts != null && DateTime.now().difference(ts).inSeconds < 25) {
        return _dmAccessCache[cacheKey]!;
      }
    }

    final checks = await Future.wait<dynamic>([
      _areUsersFriendsOrAllies(senderUuid, targetUuid),
      _areUsersTeammates(
        senderUuid,
        targetUuid,
        rawA: cleanSender,
        rawB: cleanTarget,
      ),
      getOwnerPerUserDmPermissions(targetUuid, forceRefresh: forceRefresh),
      _fetchGlobalAllowDirectMessagesFlag(targetUuid, cleanTarget),
      DmLockService().getLockState(
        targetUuid,
        myUserId: senderUuid,
        forceRefresh: forceRefresh,
      ),
    ]);

    final bool isFriendOrAlly = checks[0] == true;
    final bool isTeamMember = checks[1] == true;
    final Map<String, bool> perUserMap =
        (checks[2] as Map<String, bool>?) ?? const <String, bool>{};
    final bool globalAllowDm = checks[3] == true;
    final DmLockState? dmLockState = checks[4] as DmLockState?;

    // 0. Database-level DM lock (`public.dm_locks`) takes immediate precedence
    if (dmLockState != null && dmLockState.theyLockedMe) {
      final result = DmAccessResult(
        allowed: false,
        isFriendOrAlly: isFriendOrAlly,
        isTeamMember: isTeamMember,
        isUnlockedForUser: false,
        recipientAllowsDirectMessages: globalAllowDm,
        reason: 'Direct messages are locked for this user.',
      );
      _dmAccessCache[cacheKey] = result;
      _dmAccessCacheTime[cacheKey] = DateTime.now();
      return result;
    }

    // 1. Strictly block if sender is neither friend/ally nor team member
    if (!isFriendOrAlly && !isTeamMember) {
      const result = DmAccessResult(
        allowed: false,
        isFriendOrAlly: false,
        isTeamMember: false,
        isUnlockedForUser: false,
        reason:
            'Direct messages are locked. Only friends/allies and team members can message this gamer.',
      );
      _dmAccessCache[cacheKey] = result;
      _dmAccessCacheTime[cacheKey] = DateTime.now();
      return result;
    }

    // 2. Sender IS a friend/ally or team member: check per-user lock/unlock
    bool? explicitUserFlag;
    if (perUserMap.containsKey(senderUuid)) {
      explicitUserFlag = perUserMap[senderUuid];
    } else if (perUserMap.containsKey(cleanSender.toLowerCase())) {
      explicitUserFlag = perUserMap[cleanSender.toLowerCase()];
    }

    if (explicitUserFlag == false) {
      final result = DmAccessResult(
        allowed: false,
        isFriendOrAlly: isFriendOrAlly,
        isTeamMember: isTeamMember,
        isUnlockedForUser: false,
        recipientAllowsDirectMessages: globalAllowDm,
        reason: 'Direct messages are locked for this user.',
      );
      _dmAccessCache[cacheKey] = result;
      _dmAccessCacheTime[cacheKey] = DateTime.now();
      return result;
    }

    if (!globalAllowDm && explicitUserFlag != true) {
      final result = DmAccessResult(
        allowed: false,
        isFriendOrAlly: isFriendOrAlly,
        isTeamMember: isTeamMember,
        isUnlockedForUser: false,
        recipientAllowsDirectMessages: false,
        reason:
            'This gamer has locked direct messages in their privacy settings.',
      );
      _dmAccessCache[cacheKey] = result;
      _dmAccessCacheTime[cacheKey] = DateTime.now();
      return result;
    }

    final result = DmAccessResult(
      allowed: true,
      isFriendOrAlly: isFriendOrAlly,
      isTeamMember: isTeamMember,
      isUnlockedForUser: true,
      recipientAllowsDirectMessages: globalAllowDm,
      reason: '',
    );
    _dmAccessCache[cacheKey] = result;
    _dmAccessCacheTime[cacheKey] = DateTime.now();
    return result;
  }

  Future<bool> _fetchGlobalAllowDirectMessagesFlag(
    String targetUuid,
    String cleanId,
  ) async {
    try {
      Map<String, dynamic>? profRow;
      try {
        profRow = await _client
            .from('profiles')
            .select('allow_direct_messages, privacy_settings')
            .eq('id', targetUuid)
            .maybeSingle()
            .timeout(const Duration(seconds: 5));
      } catch (_) {
        profRow = await _client
            .from('profiles')
            .select()
            .eq('id', targetUuid)
            .maybeSingle()
            .timeout(const Duration(seconds: 5));
      }
      if (profRow != null) {
        final perms = extractDmUserPermissionsMap(profRow);
        if (perms.isNotEmpty) {
          _perUserDmPermissionsCache[targetUuid.toLowerCase()] = perms;
        }
        final hasExplicit = profRow['allow_direct_messages'] != null ||
            (profRow['privacy_settings'] is Map &&
                (profRow['privacy_settings'] as Map)
                        ['allow_direct_messages'] !=
                    null);
        if (hasExplicit) {
          return extractAllowDirectMessages(profRow, defaultValue: true);
        }
      }
    } catch (_) {}

    try {
      final userRow = await _client
          .from('users')
          .select()
          .or('id.eq.$targetUuid,uid.eq.$cleanId')
          .maybeSingle()
          .timeout(const Duration(seconds: 5));
      if (userRow != null) {
        final perms = extractDmUserPermissionsMap(userRow);
        if (perms.isNotEmpty) {
          final existing = _perUserDmPermissionsCache[targetUuid.toLowerCase()] ?? {};
          existing.addAll(perms);
          _perUserDmPermissionsCache[targetUuid.toLowerCase()] = existing;
        }
        return extractAllowDirectMessages(userRow, defaultValue: true);
      }
    } catch (_) {}

    return true;
  }

  Future<bool> canUserReceiveDirectMessages(
    String targetUserId, {
    String? senderId,
  }) async {
    final cleanTarget = targetUserId.trim();
    if (cleanTarget.isEmpty) return false;
    final effectiveSender = (senderId != null && senderId.trim().isNotEmpty)
        ? senderId.trim()
        : (GamerAuthService().currentUid ??
            _client.auth.currentUser?.id ??
            '');
    if (effectiveSender.isNotEmpty) {
      final access = await checkDmAccess(
        senderId: effectiveSender,
        targetUserId: cleanTarget,
      );
      return access.allowed;
    }
    final canonicalId = await resolveToTableId(cleanTarget);
    final targetUuid = SupabaseService.toUuid(
      canonicalId.isNotEmpty ? canonicalId : cleanTarget,
    );
    return _fetchGlobalAllowDirectMessagesFlag(targetUuid, cleanTarget);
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
        try {
          if (isUuid) {
            await _client.from(table).update(payload).eq('id', targetId);
            return true;
          } else {
            await _client.from(table).update(payload).eq('uid', targetId);
            return true;
          }
        } catch (_) {
          if (authUid.isNotEmpty && _uuidRegex.hasMatch(authUid)) {
            try {
              await _client.from(table).update(payload).eq('id', authUid);
              return true;
            } catch (_) {}
          }
          return false;
        }
      }

      bool updatedUsers = await tryUpdateTable('users', {
        'is_online': false,
        'last_seen': nowIso,
        'updated_at': nowIso,
      });
      if (!updatedUsers) {
        updatedUsers = await tryUpdateTable('users', {
          'last_seen': nowIso,
          'updated_at': nowIso,
        });
      }
      if (!updatedUsers) {
        await tryUpdateTable('users', {'updated_at': nowIso});
      }
      try {
        await tryUpdateTable('profiles', {
          'is_online': false,
          'last_seen': nowIso,
          'updated_at': nowIso,
        });
      } catch (_) {}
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
        nowUtc.difference(_lastPresenceUpdateUtc!).inSeconds < 20) {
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
        try {
          if (isUuid) {
            await _client.from(table).update(payload).eq('id', targetId);
            return true;
          } else {
            await _client.from(table).update(payload).eq('uid', targetId);
            return true;
          }
        } catch (_) {
          if (authUid.isNotEmpty && _uuidRegex.hasMatch(authUid)) {
            try {
              await _client.from(table).update(payload).eq('id', authUid);
              return true;
            } catch (_) {}
          }
          try {
            await _client.from(table).update(payload).eq('uid', rawUid);
            return true;
          } catch (_) {}
          return false;
        }
      }

      bool updatedUsers = await tryUpdateTable('users', {
        'last_seen': nowIso,
        'is_online': true,
        'updated_at': nowIso,
      });
      if (!updatedUsers) {
        updatedUsers = await tryUpdateTable('users', {
          'last_seen': nowIso,
          'updated_at': nowIso,
        });
      }
      if (!updatedUsers) {
        await tryUpdateTable('users', {'updated_at': nowIso});
      }
      try {
        await tryUpdateTable('profiles', {
          'last_seen': nowIso,
          'is_online': true,
          'updated_at': nowIso,
        });
      } catch (_) {}
    } catch (e) {
      debugPrint('[DMS] updateUserPresence note: $e');
    }
  }

  Future<Map<String, dynamic>> fetchUserPresenceStatus(
    String otherUserId, {
    DateTime? latestMessageUtc,
  }) async {
    final clean = otherUserId.trim();
    if (clean.isEmpty) {
      return {'isOnline': false, 'game': '', 'lastSeen': null};
    }

    Map<String, dynamic>? userRow;
    final canonicalId = await resolveToTableId(clean);
    final lookupIds = <String>{if (canonicalId.isNotEmpty) canonicalId, clean};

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

    final isOnline = showOnlineLastSeen
        ? evaluateOnlineStatus(
            userRow,
            latestActivityUtc: recentPartnerActivityUtc,
          )
        : false;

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

    final lastSeenUtc = showOnlineLastSeen
        ? (userRow != null
            ? (parseToUtc(userRow['last_seen'] ?? userRow['lastSeen']) ??
                parseToUtc(userRow['updated_at'] ?? userRow['updatedAt']) ??
                recentPartnerActivityUtc)
            : recentPartnerActivityUtc)
        : null;

    return {
      'isOnline': isOnline,
      'game': game,
      'lastSeen': lastSeenUtc,
      'photo': photo,
      'showOnlineLastSeen': showOnlineLastSeen,
      'allowDirectMessages': allowDirectMessages,
    };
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

  Future<String> ensureUserRecordLinked(
    String userId, {
    String? fallbackDisplayName,
    String? fallbackPhotoUrl,
  }) async {
    final resolved = await resolveToTableId(userId);
    final candidateId = resolved.isNotEmpty ? resolved : userId.trim();
    if (candidateId.isEmpty || !_uuidRegex.hasMatch(candidateId)) {
      return candidateId;
    }

    try {
      final userRow = await _client
          .from('users')
          .select('id')
          .eq('id', candidateId)
          .maybeSingle();
      if (userRow != null) return candidateId;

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
      final resolvedSender = await ensureUserRecordLinked(
        authUserId.isNotEmpty ? authUserId : senderId,
      );
      final resolvedReceiver = await ensureUserRecordLinked(
        receiverId,
        fallbackDisplayName: receiverDisplayName,
        fallbackPhotoUrl: receiverPhotoUrl,
      );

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

      if (senderUuid.toLowerCase() == receiverUuid.toLowerCase()) {
        lastSendErrorMessage = 'You cannot send a message to yourself.';
        debugPrint('[DMS] Cannot send message to self');
        return null;
      }

      // Enforce friend/ally/team relationship + per-user DM unlock + privacy settings
      final dmAccess = await checkDmAccess(
        senderId: senderUuid,
        targetUserId: receiverUuid,
      );
      if (!dmAccess.allowed) {
        lastSendErrorMessage = dmAccess.reason.isNotEmpty
            ? dmAccess.reason
            : 'Direct messages are locked for this gamer.';
        debugPrint('[DMS] Blocked DM ($senderUuid -> $receiverUuid): $lastSendErrorMessage');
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
        'type': effectiveType,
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
          final isSchemaOrConstraintError = errStr.contains('pgrst204') ||
              errStr.contains('42703') ||
              errStr.contains('42p01') ||
              errStr.contains('23514') ||
              errStr.contains('23502') ||
              errStr.contains('column') ||
              errStr.contains('check constraint') ||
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

      if (extendedPayload.length > basePayload.length) {
        candidateAttempts.add(MapEntry('extended', extendedPayload));
      }

      if (cleanAudioUrl.isNotEmpty) {
        candidateAttempts.add(
          MapEntry('audio_full', {
            ...basePayload,
            'type': 'audio',
            'audio_url': cleanAudioUrl,
            if (audioDurationSec != null)
              'audio_duration_sec': audioDurationSec,
          }),
        );
        candidateAttempts.add(
          MapEntry('audio_no_type_col', {
            ...basePayload,
            'audio_url': cleanAudioUrl,
            if (audioDurationSec != null)
              'audio_duration_sec': audioDurationSec,
          }),
        );
        candidateAttempts.add(
          MapEntry('audio_type_only_col', {
            'sender_id': senderUuid,
            'receiver_id': receiverUuid,
            'message': encodedMessageText,
            'type': 'audio',
            'audio_url': cleanAudioUrl,
            if (audioDurationSec != null)
              'audio_duration_sec': audioDurationSec,
            'is_read': false,
            'created_at': nowUtcIso,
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
        if (inserted || blockedByDatabaseDmLock) break;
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
          lastInsertError != null &&
          (lastInsertError.toString().toLowerCase().contains('23503') ||
              lastInsertError
                  .toString()
                  .toLowerCase()
                  .contains('foreign key'))) {
        await _syncProfileRowToUsersTable({
          'id': receiverUuid,
          'uid': receiverUuid,
          'display_name': receiverDisplayName ?? 'Gamer',
          if (receiverPhotoUrl != null) 'avatar_url': receiverPhotoUrl,
        });
        for (final attempt in candidateAttempts) {
          if (inserted || blockedByDatabaseDmLock) break;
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

      if (!inserted) {
        final messagesTablePayloads = <MapEntry<String, Map<String, dynamic>>>[
          if (cleanAudioUrl.isNotEmpty) ...[
            MapEntry('messages_audio_full', {
              'sender_id': senderUuid,
              'receiver_id': receiverUuid,
              'message': encodedMessageText,
              'type': 'audio',
              'message_type': 'audio',
              'audio_url': cleanAudioUrl,
              if (audioDurationSec != null)
                'audio_duration_sec': audioDurationSec,
              'is_read': false,
              'created_at': nowUtcIso,
            }),
            MapEntry('messages_audio_type', {
              'sender_id': senderUuid,
              'receiver_id': receiverUuid,
              'message': encodedMessageText,
              'type': 'audio',
              'audio_url': cleanAudioUrl,
              if (audioDurationSec != null)
                'audio_duration_sec': audioDurationSec,
              'is_read': false,
              'created_at': nowUtcIso,
            }),
            MapEntry('messages_audio_content_col', {
              'sender_id': senderUuid,
              'receiver_id': receiverUuid,
              'content': encodedMessageText,
              'type': 'audio',
              'audio_url': cleanAudioUrl,
              if (audioDurationSec != null)
                'audio_duration_sec': audioDurationSec,
              'is_read': false,
              'created_at': nowUtcIso,
            }),
          ],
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
          MapEntry('messages_content_minimal', {
            'sender_id': senderUuid,
            'receiver_id': receiverUuid,
            'content': encodedMessageText,
            'created_at': nowUtcIso,
          }),
        ];

        for (final attempt in messagesTablePayloads) {
          if (inserted || blockedByDatabaseDmLock) break;
          inserted = await tryInsertIntoTable(
            'messages',
            attempt.value,
            attempt.key,
          );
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
          stage: lastInsertStage ?? 'public.messages / public.direct_messages',
        );
        return null;
      }

      if (insertedRow == null) {
        for (final tableName in ['direct_messages', 'messages']) {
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
      final currentGamer = GamerAuthService().currentGamer;
      unawaited(
        NotificationService().sendDirectMessagePushNotification(
          receiverId: receiverUuid,
          senderId: senderUuid,
          senderName: (currentGamer != null &&
                  currentGamer.displayName.trim().isNotEmpty)
              ? currentGamer.displayName.trim()
              : (currentGamer?.username ?? 'Gamer'),
          senderAvatar: currentGamer?.photoUrl,
          messagePreview: cleanAudioUrl.isNotEmpty
              ? '🎤 Voice message'
              : (cleanImageUrl.isNotEmpty && cleanMessage.isEmpty
                  ? '📷 Sent a photo'
                  : displayOrFallbackText),
          messageId: insertedRow?['id']?.toString(),
        ),
      );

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
        _upsertMessageInCache(parsed);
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
  }) async {
    final msgId = message.id.trim();
    final cleanEmoji = emoji.trim();
    if (msgId.isEmpty || msgId.startsWith('temp_') || cleanEmoji.isEmpty) {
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
      );

      // Persist reaction update across both public.messages and public.direct_messages
      for (final tableName in ['messages', 'direct_messages']) {
        bool tableUpdated = false;
        try {
          await _client
              .from(tableName)
              .update({
                'reactions': updatedReactions,
                'message': encodedMessageText,
              })
              .eq('id', msgId);
          tableUpdated = true;
        } catch (_) {}

        if (!tableUpdated) {
          try {
            await _client
                .from(tableName)
                .update({'message': encodedMessageText})
                .eq('id', msgId);
            tableUpdated = true;
          } catch (_) {}
        }

        if (!tableUpdated) {
          try {
            await _client
                .from(tableName)
                .update({'reactions': updatedReactions})
                .eq('id', msgId);
            tableUpdated = true;
          } catch (_) {}
        }
      }

      _upsertMessageInCache(message.copyWith(reactions: updatedReactions));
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

    // 1. Immediately emit cached messages if available so the UI renders history on Frame 0
    final initialCached = getCachedMessages(userId1: userId1, userId2: userId2);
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

    Future<void> fetchAndEmit() async {
      if (isDisposing || controller.isClosed) return;
      if (isFetching) {
        pendingRefetch = true;
        return;
      }
      final activeCondition = orCondition;
      if (activeCondition.isEmpty) {
        if (aliasesResolved && !controller.isClosed) {
          controller.add(const []);
        }
        return;
      }
      isFetching = true;
      try {
        final combinedById = <String, ChatMessage>{};
        final withoutId = <ChatMessage>[];

        void ingestRow(Map<String, dynamic> rawMap) {
          final msg = ChatMessage.fromMap(rawMap);
          if (msg.id.isNotEmpty) {
            final key = msg.id.toLowerCase();
            final existing = combinedById[key];
            if (existing == null) {
              combinedById[key] = msg;
            } else {
              combinedById[key] = existing.copyWith(
                isRead: existing.isRead || msg.isRead,
                seenAt: existing.seenAt ?? msg.seenAt,
                audioUrl: existing.resolvedAudioUrl.isNotEmpty
                    ? existing.resolvedAudioUrl
                    : msg.resolvedAudioUrl,
                audioDurationSec:
                    existing.audioDurationSec ?? msg.audioDurationSec,
                imageUrl: existing.resolvedImageUrl.isNotEmpty
                    ? existing.resolvedImageUrl
                    : msg.resolvedImageUrl,
                reactions: existing.reactions.isNotEmpty
                    ? existing.reactions
                    : msg.reactions,
              );
            }
          } else {
            withoutId.add(msg);
          }
        }

        // Fetch public.messages and public.direct_messages in parallel for instant history loading
        await Future.wait([
          () async {
            try {
              final msgRows = await _client
                  .from('messages')
                  .select()
                  .or(activeCondition)
                  .order('created_at', ascending: true);
              for (final r in (msgRows as List)) {
                if (r is Map) ingestRow(Map<String, dynamic>.from(r));
              }
            } catch (_) {}
          }(),
          () async {
            try {
              final rows = await _client
                  .from('direct_messages')
                  .select()
                  .or(activeCondition)
                  .order('created_at', ascending: true);
              for (final r in (rows as List)) {
                if (r is Map) ingestRow(Map<String, dynamic>.from(r));
              }
            } catch (e) {
              debugPrint(
                  '[DMS] getMessagesStream direct_messages query note: $e');
            }
          }(),
        ]);

        final rawMessages = <ChatMessage>[
          ...combinedById.values,
          ...withoutId,
        ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));

        final deduplicated = <ChatMessage>[];
        for (final candidate in rawMessages) {
          final candAudio = normalizeUrlForDedup(candidate.resolvedAudioUrl);
          final candImg = normalizeUrlForDedup(candidate.resolvedImageUrl);
          final candText = candidate.message.trim();

          bool isDuplicate = false;
          for (int i = deduplicated.length - 1; i >= 0; i--) {
            final prev = deduplicated[i];
            final diffSec =
                candidate.createdAt.difference(prev.createdAt).inSeconds.abs();
            if (diffSec > 5) break;
            if (prev.senderId.toLowerCase() !=
                    candidate.senderId.toLowerCase() ||
                prev.receiverId.toLowerCase() !=
                    candidate.receiverId.toLowerCase()) {
              continue;
            }
            final prevAudio = normalizeUrlForDedup(prev.resolvedAudioUrl);
            final prevImg = normalizeUrlForDedup(prev.resolvedImageUrl);
            final prevText = prev.message.trim();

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
                diffSec <= 2;

            if (sameAudio || sameImg || sameText) {
              deduplicated[i] = prev.copyWith(
                isRead: prev.isRead || candidate.isRead,
                seenAt: prev.seenAt ?? candidate.seenAt,
                reactions: prev.reactions.isNotEmpty
                    ? prev.reactions
                    : candidate.reactions,
              );
              isDuplicate = true;
              break;
            }
          }
          if (!isDuplicate) {
            deduplicated.add(candidate);
          }
        }

        if (deduplicated.isNotEmpty || aliasesResolved) {
          cacheMessagesForPair(
            userId1,
            userId2,
            deduplicated,
            extraIds1: uuids1,
            extraIds2: uuids2,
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

    // 2. Kick off the fast immediate fetch right away while resolving full aliases in parallel
    final initialFastFetchFuture =
        orCondition.isNotEmpty ? fetchAndEmit() : Future<void>.value();

    final resolutionResults = await Future.wait<dynamic>([
      resolveToTableId(userId1),
      resolveToTableId(userId2),
      getUserAliases(userId1),
      getUserAliases(userId2),
    ]);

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
    if (u1.isNotEmpty && _uuidRegex.hasMatch(u1)) uuids1.add(u1.toLowerCase());
    if (u2.isNotEmpty && _uuidRegex.hasMatch(u2)) uuids2.add(u2.toLowerCase());

    aliasesResolved = true;
    final updatedCondition = buildOrCondition();
    final conditionChanged = updatedCondition != orCondition ||
        uuids1.length != prevCount1 ||
        uuids2.length != prevCount2;
    orCondition = updatedCondition;

    await initialFastFetchFuture;
    if (conditionChanged ||
        getCachedMessages(userId1: userId1, userId2: userId2).isEmpty) {
      await fetchAndEmit();
    }

    void handleRealtimePayload(PostgresChangePayload payload) {
      final newRec = payload.newRecord;
      final oldRec = payload.oldRecord;
      final sId = (newRec['sender_id'] ?? oldRec['sender_id'] ?? '')
          .toString()
          .toLowerCase();
      final rId = (newRec['receiver_id'] ?? oldRec['receiver_id'] ?? '')
          .toString()
          .toLowerCase();
      if (sId.isEmpty && rId.isEmpty) {
        fetchAndEmit();
        return;
      }
      final involvesPair =
          (uuids1.contains(sId) && uuids2.contains(rId)) ||
          (uuids2.contains(sId) && uuids1.contains(rId)) ||
          uuids1.contains(sId) ||
          uuids1.contains(rId) ||
          uuids2.contains(sId) ||
          uuids2.contains(rId);
      if (involvesPair) fetchAndEmit();
    }

    try {
      final channelName =
          'dm_chat_${u1.isNotEmpty ? u1 : userId1}_${u2.isNotEmpty ? u2 : userId2}_${DateTime.now().microsecondsSinceEpoch}';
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
          .subscribe();
    } catch (e) {
      debugPrint('[DMS] Realtime subscription fallback to polling: $e');
    }

    pollTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      fetchAndEmit();
    });

    try {
      await for (final list in controller.stream) {
        yield list;
      }
    } finally {
      isDisposing = true;
      pollTimer.cancel();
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
            .limit(300);
        collectRows(dmRows as List);
      } catch (e) {
        debugPrint('[DMS] getConversations direct_messages query note: $e');
      }

      try {
        final msgRows = await _client
            .from('messages')
            .select()
            .or(orFilter)
            .order('created_at', ascending: false)
            .limit(300);
        collectRows(msgRows as List);
      } catch (_) {}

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

      if (rows.isEmpty) {
        if (unreadCountNotifier.value != 0) unreadCountNotifier.value = 0;
        return [];
      }

      final Map<String, List<Map<String, dynamic>>> grouped = {};
      for (final row in rows) {
        final sender = (row['sender_id'] ?? '').toString();
        final receiver = (row['receiver_id'] ?? '').toString();

        final bool isSenderMe =
            myAliases.any((a) => a.toLowerCase() == sender.toLowerCase());
        final otherId = isSenderMe ? receiver : sender;
        if (otherId.isEmpty) continue;
        if (myAliases.any((a) => a.toLowerCase() == otherId.toLowerCase())) {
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

      final resolvedList = await Future.wait(
        validEntries.map((entry) async {
          final otherRawId = entry.key;
          final msgs = entry.value;

          final lastMsg = msgs.first;
          final parsedLastMsg = ChatMessage.fromMap(lastMsg);
          final lastText = parsedLastMsg.message;
          final lastType = (lastMsg['message_type'] ?? 'text').toString();
          final lastTimeUtc = parseToUtc(lastMsg['created_at']);
          final lastTime = (lastTimeUtc ?? DateTime.now().toUtc()).toLocal();

          int unread = 0;
          DateTime? latestPartnerMsgUtc;
          for (final m in msgs) {
            final s = (m['sender_id'] ?? '').toString();
            final isFromPartner =
                !myAliases.any((a) => a.toLowerCase() == s.toLowerCase());
            if (isFromPartner) {
              latestPartnerMsgUtc ??= parseToUtc(m['created_at']);
              final isReadFlag = m['is_read'] == true ||
                  (m['seen_at'] != null &&
                      m['seen_at'].toString().trim().isNotEmpty);
              if (!isReadFlag) unread++;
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
            if (username.isEmpty &&
                rowUsername.isNotEmpty &&
                rowUsername.toLowerCase() != 'null') {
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
            ];
            for (final candidate in candidateNames) {
              final s = (candidate ?? '').toString().trim();
              if (s.isNotEmpty && s.toLowerCase() != 'null' && name == 'Gamer') {
                name = s;
                break;
              }
            }
            if (name == 'Gamer' && username.isNotEmpty) name = username;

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
              final candidateSeen =
                  parseToUtc(row['last_seen'] ?? row['lastSeen']) ??
                      parseToUtc(row['updated_at'] ?? row['updatedAt']);
              if (candidateSeen != null &&
                  (lastSeenUtc == null || candidateSeen.isAfter(lastSeenUtc!))) {
                lastSeenUtc = candidateSeen;
              }
            }
          }

          try {
            final isUuid = _uuidRegex.hasMatch(otherRawId);
            final candidateIds = <String>{
              otherRawId,
              if (isUuid) otherRawId.toLowerCase(),
              SupabaseService.toUuid(otherRawId),
            };

            for (final candidate in candidateIds) {
              if (_uuidRegex.hasMatch(candidate)) {
                try {
                  final rowsById = await _client
                      .from('users')
                      .select()
                      .eq('id', candidate)
                      .limit(5);
                  for (final r in (rowsById as List)) {
                    if (r is Map) applyProfileRow(Map<String, dynamic>.from(r));
                  }
                } catch (_) {}
              }
              try {
                final rowsByUid = await _client
                    .from('users')
                    .select()
                    .eq('uid', candidate)
                    .limit(5);
                for (final r in (rowsByUid as List)) {
                  if (r is Map) applyProfileRow(Map<String, dynamic>.from(r));
                }
              } catch (_) {}
            }

            if (canonicalOtherId.isNotEmpty) {
              candidateIds.add(canonicalOtherId);
            }

            // Always check public.profiles as well so show_online_last_seen in profiles is strictly respected
            for (final candidate in candidateIds) {
              if (_uuidRegex.hasMatch(candidate)) {
                try {
                  final profRows = await _client
                      .from('profiles')
                      .select()
                      .eq('id', candidate)
                      .limit(5);
                  for (final r in (profRows as List)) {
                    if (r is Map) {
                      applyProfileRow(Map<String, dynamic>.from(r));
                    }
                  }
                } catch (_) {}
              }
            }

            if (photo.isEmpty && username.isNotEmpty) {
              try {
                final byUsernameRows = await _client
                    .from('users')
                    .select()
                    .ilike('username', username)
                    .limit(5);
                for (final r in (byUsernameRows as List)) {
                  if (r is Map) applyProfileRow(Map<String, dynamic>.from(r));
                }
              } catch (_) {}

              if (photo.isEmpty) {
                try {
                  final profByUsername = await _client
                      .from('profiles')
                      .select()
                      .ilike('username', username)
                      .limit(5);
                  for (final r in (profByUsername as List)) {
                    if (r is Map) applyProfileRow(Map<String, dynamic>.from(r));
                  }
                } catch (_) {}
              }
            }

            if (photo.isEmpty && name != 'Gamer') {
              try {
                final byDisplayRows = await _client
                    .from('users')
                    .select()
                    .ilike('display_name', name)
                    .limit(5);
                for (final r in (byDisplayRows as List)) {
                  if (r is Map) {
                    final candidatePhoto =
                        extractAvatarFromMap(Map<String, dynamic>.from(r));
                    if (candidatePhoto.isNotEmpty) {
                      photo = candidatePhoto;
                      break;
                    }
                  }
                }
              } catch (_) {}
            }

            if (photo.isEmpty) {
              for (final candidate in candidateIds) {
                if (!_uuidRegex.hasMatch(candidate)) continue;
                try {
                  final postRows = await _client
                      .from('posts')
                      .select('user_avatar, display_name, username')
                      .eq('user_id', candidate)
                      .order('created_at', ascending: false)
                      .limit(5);
                  for (final r in (postRows as List)) {
                    if (r is Map) {
                      final pAvatar =
                          normalizeAvatarUrl(r['user_avatar']?.toString());
                      if (pAvatar.isNotEmpty) {
                        photo = pAvatar;
                        break;
                      }
                    }
                  }
                } catch (_) {}
                if (photo.isNotEmpty) break;
              }
            }

            cacheShowOnlineLastSeen(canonicalOtherId, partnerShowOnlineLastSeen);
            if (partnerShowOnlineLastSeen) {
              if (!isOnline && isTimestampRecentlyActive(latestPartnerMsgUtc)) {
                isOnline = true;
              }
              lastSeenUtc ??= latestPartnerMsgUtc;
            } else {
              isOnline = false;
              lastSeenUtc = null;
            }
          } catch (_) {}

          if (myAliases
              .any((a) => a.toLowerCase() == canonicalOtherId.toLowerCase())) {
            return null;
          }

          final isAudioLast = lastType == 'audio' ||
              (lastMsg['type']?.toString().toLowerCase() == 'audio') ||
              (lastMsg['audio_url']?.toString().trim().isNotEmpty ?? false) ||
              parsedLastMsg.hasAudio;
          final isImageLast = !isAudioLast &&
              (lastType == 'image' ||
                  (lastMsg['image_url']?.toString().trim().isNotEmpty ??
                      false) ||
                  parsedLastMsg.hasImage);

          final String resolvedPreviewText = isAudioLast
              ? ((parsedLastMsg.audioDurationSec ?? 0) > 0
                  ? '🎤 Voice message (${parsedLastMsg.formattedAudioDuration})'
                  : '🎤 Voice message')
              : (isImageLast ? '📷 Photo' : lastText);
          final String resolvedPreviewType = isAudioLast
              ? 'audio'
              : (isImageLast ? 'image' : lastType);

          final existingCached = getCachedMessages(
            userId1: myCanonicalId.isNotEmpty ? myCanonicalId : userId,
            userId2: canonicalOtherId,
          );
          if (existingCached.length < msgs.length) {
            final parsedList = msgs
                .map((m) => ChatMessage.fromMap(m))
                .toList()
              ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
            cacheMessagesForPair(
              myCanonicalId.isNotEmpty ? myCanonicalId : userId,
              canonicalOtherId,
              parsedList,
              extraIds1: myAliases,
              extraIds2: {otherRawId, canonicalOtherId},
            );
          }

          return ChatConversation(
            otherUserId: canonicalOtherId,
            otherUserName: name,
            otherUsername: username,
            otherUserPhoto: photo,
            otherUserGame: gameTag,
            otherUserGameId: gameId,
            lastMessage: resolvedPreviewText,
            lastMessageType: resolvedPreviewType,
            lastMessageTime: lastTime,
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
      final totalUnreadFromList = conversations.fold<int>(
        0,
        (sum, item) => sum + item.unreadCount,
      );
      if (unreadCountNotifier.value != totalUnreadFromList) {
        unreadCountNotifier.value = totalUnreadFromList;
      }
      return conversations;
    } catch (e) {
      debugPrint('[DMS] getConversations error: $e');
      return [];
    }
  }

  Future<int> refreshUnreadCount([String? userId]) async {
    final authUid = _client.auth.currentUser?.id ?? '';
    final gamerUid = GamerAuthService().currentGamer?.uid ?? '';
    final effectiveUid = (userId != null && userId.trim().isNotEmpty)
        ? userId.trim()
        : (gamerUid.isNotEmpty ? gamerUid : authUid);
    if (effectiveUid.isEmpty) {
      if (unreadCountNotifier.value != 0) unreadCountNotifier.value = 0;
      return 0;
    }
    final count = await getTotalUnreadCount(effectiveUid);
    if (unreadCountNotifier.value != count) unreadCountNotifier.value = count;
    return count;
  }

  Future<void> markAsRead({
    required String currentUserId,
    required String otherUserId,
  }) async {
    if (currentUserId.isEmpty || otherUserId.isEmpty) return;
    try {
      unawaited(updateUserPresence(userId: currentUserId));

      final myAliases = await getUserAliases(currentUserId);
      final otherAliases = await getUserAliases(otherUserId);
      final myUuids = myAliases.where((a) => _uuidRegex.hasMatch(a)).toSet();
      final otherUuids =
          otherAliases.where((a) => _uuidRegex.hasMatch(a)).toSet();

      final myCanonical = await resolveToTableId(currentUserId);
      final otherCanonical = await resolveToTableId(otherUserId);
      if (myCanonical.isNotEmpty && _uuidRegex.hasMatch(myCanonical)) {
        myUuids.add(myCanonical);
      }
      if (otherCanonical.isNotEmpty && _uuidRegex.hasMatch(otherCanonical)) {
        otherUuids.add(otherCanonical);
      }
      if (myUuids.isEmpty) myUuids.add(SupabaseService.toUuid(currentUserId));
      if (otherUuids.isEmpty) {
        otherUuids.add(SupabaseService.toUuid(otherUserId));
      }

      final nowIso = DateTime.now().toUtc().toIso8601String();
      for (final myId in myUuids) {
        for (final otherId in otherUuids) {
          for (final tableName in ['direct_messages', 'messages']) {
            bool updatedWithSeenAt = false;
            try {
              await _client
                  .from(tableName)
                  .update({'is_read': true, 'seen_at': nowIso})
                  .eq('sender_id', otherId)
                  .eq('receiver_id', myId)
                  .eq('is_read', false);
              updatedWithSeenAt = true;
            } catch (_) {}

            if (!updatedWithSeenAt) {
              try {
                await _client
                    .from(tableName)
                    .update({'is_read': true})
                    .eq('sender_id', otherId)
                    .eq('receiver_id', myId)
                    .eq('is_read', false);
              } catch (_) {}
            }
          }
        }
      }
      await refreshUnreadCount(currentUserId);
    } catch (e) {
      debugPrint('[DMS] markAsRead error: $e');
    }
  }

  Future<int> getTotalUnreadCount(String userId) async {
    if (userId.isEmpty) return 0;
    try {
      final myAliases = await getUserAliases(userId);
      final myCanonical = await resolveToTableId(userId);
      if (myCanonical.isNotEmpty) {
        myAliases.add(myCanonical);
        myAliases.add(myCanonical.toLowerCase());
      }
      final myUuids = myAliases.where((a) => _uuidRegex.hasMatch(a)).toSet();
      if (myCanonical.isNotEmpty && _uuidRegex.hasMatch(myCanonical)) {
        myUuids.add(myCanonical);
      }
      if (myUuids.isEmpty) {
        myUuids.add(SupabaseService.toUuid(userId));
      }
      final filterList = myUuids.map((a) => 'receiver_id.eq.$a').join(',');

      final unreadIds = <String>{};
      int unkeyedUnreadCount = 0;

      void collectUnread(List<dynamic> rawRows) {
        for (final r in rawRows) {
          if (r is! Map) continue;
          final sender = (r['sender_id'] ?? '').toString();
          if (myAliases.any((a) => a.toLowerCase() == sender.toLowerCase())) {
            continue;
          }
          final seenAt = (r['seen_at'] ?? '').toString().trim();
          if (r['is_read'] == true || seenAt.isNotEmpty) continue;
          final id = (r['id'] ?? '').toString().trim().toLowerCase();
          if (id.isNotEmpty) {
            unreadIds.add(id);
          } else {
            unkeyedUnreadCount++;
          }
        }
      }

      try {
        final dmRows = await _client
            .from('direct_messages')
            .select('id, sender_id, is_read')
            .or(filterList)
            .eq('is_read', false);
        collectUnread(dmRows as List);
      } catch (_) {}

      try {
        final msgRows = await _client
            .from('messages')
            .select('id, sender_id, is_read')
            .or(filterList)
            .eq('is_read', false);
        collectUnread(msgRows as List);
      } catch (_) {}

      final count = unreadIds.length + unkeyedUnreadCount;
      if (unreadCountNotifier.value != count) unreadCountNotifier.value = count;
      return count;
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
      await Future.delayed(const Duration(seconds: 4));
    }
  }

  Future<void> deleteMessage(String messageId) async {
    if (messageId.isEmpty) return;
    final lowerId = messageId.trim().toLowerCase();
    for (final key in _conversationMessagesCache.keys.toList()) {
      final list = _conversationMessagesCache[key];
      if (list != null && list.any((m) => m.id.toLowerCase() == lowerId)) {
        _conversationMessagesCache[key] = List<ChatMessage>.unmodifiable(
          list.where((m) => m.id.toLowerCase() != lowerId),
        );
      }
    }
    for (final tableName in ['direct_messages', 'messages']) {
      try {
        await _client.from(tableName).delete().eq('id', messageId);
      } catch (e) {
        debugPrint('[DMS] deleteMessage ($tableName) note: $e');
      }
    }
  }
}