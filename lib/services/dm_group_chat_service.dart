// ===============================================================================
// DM GROUP CHAT SERVICE — WhatsApp-Style Team & Custom Group Chats inside DMs
// Supports:
//  1. User-created custom DM groups (any user can create & invite/add friends)
//  2. Team-based DM groups (auto-includes team roster + allows non-team friends
//     outside the 4-member match roster to request to join or be added/approved)
//  3. Full DM media pipeline (text, voice/audio recording & playback, images,
//     reactions, and replies) via DirectMessageService & Supabase storage.
// File: lib/services/dm_group_chat_service.dart
// ===============================================================================

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/chat_model.dart';
import '../models/gamer_user_model.dart';
import '../models/team_model.dart';
import 'direct_message_service.dart';
import 'gamer_auth_service.dart';
import 'notification_service.dart';
import 'supabase_service.dart';
import 'team_service.dart';
import '../utils/admin_security.dart';

class DmGroupMember {
  final String userId;
  final String displayName;
  final String username;
  final String avatarUrl;
  final String role; // 'leader', 'creator', 'team_member', 'friend', 'member'
  final bool isOfficialTeamRoster;
  final DateTime joinedAt;

  const DmGroupMember({
    required this.userId,
    required this.displayName,
    this.username = '',
    this.avatarUrl = '',
    this.role = 'member',
    this.isOfficialTeamRoster = false,
    required this.joinedAt,
  });

  bool get isAdminOrLeader =>
      role == 'leader' ||
      role == 'creator' ||
      role == 'admin' ||
      role == 'owner';

  String get roleBadgeLabel {
    if (isAdminOrLeader) {
      return 'Admin';
    }
    return 'Member';
  }

  Map<String, dynamic> toMap() {
    return {
      'user_id': userId,
      'display_name': displayName,
      'username': username,
      'avatar_url': avatarUrl,
      'role': role,
      'is_official_roster': isOfficialTeamRoster,
      'joined_at': joinedAt.toUtc().toIso8601String(),
    };
  }

  static bool isGeneratedGamerFallback(String? val) {
    final s = (val ?? '').trim();
    if (s.isEmpty) return true;
    final lower = s.toLowerCase();
    return lower == 'gamer' ||
        lower == 'member' ||
        lower == 'teammate' ||
        lower == 'null' ||
        lower.startsWith('gamer_') ||
        lower.startsWith('user_');
  }

  /// Resolves a member's real display name from `users` table fields or stored member fields:
  /// 1) `full_name` / `name` / `display_name` (if non-empty and not starting with "Gamer_")
  /// 2) `username` (such as `ali`, `asad`, `ilyas`, `tufailm1083`, `i05361428`, `r77886512`)
  /// 3) Email prefix before `@` if needed
  static String resolveMemberDisplayName({
    String? fullName,
    String? name,
    String? displayName,
    String? username,
    String? email,
    String fallback = 'Gamer',
  }) {
    String cleanCandidate(String? raw) {
      if (raw == null) return '';
      var s = raw.trim();
      if (s.isEmpty || s.toLowerCase() == 'null') return '';
      if (s.contains('@')) {
        s = s.split('@').first.trim();
      }
      return s;
    }

    // 1) full_name / name / display_name (if non-empty and not starting with "Gamer_")
    for (final raw in [fullName, name, displayName]) {
      final cand = cleanCandidate(raw);
      if (cand.isNotEmpty && !isGeneratedGamerFallback(cand)) {
        return cand;
      }
    }

    // 2) username from users table (never converted into Gamer_<last4>)
    final cleanUsername = cleanCandidate(username);
    if (cleanUsername.isNotEmpty &&
        !cleanUsername.toLowerCase().startsWith('gamer_') &&
        cleanUsername.toLowerCase() != 'gamer') {
      return cleanUsername;
    }

    // 3) Email prefix before '@'
    final cleanEmailPrefix = cleanCandidate(email);
    if (cleanEmailPrefix.isNotEmpty &&
        !cleanEmailPrefix.toLowerCase().startsWith('gamer_')) {
      return cleanEmailPrefix;
    }

    // Fallback to any non-empty candidate if still empty
    for (final raw in [username, fullName, name, displayName]) {
      final cand = cleanCandidate(raw);
      if (cand.isNotEmpty) return cand;
    }

    return fallback;
  }

  factory DmGroupMember.fromMap(Map<String, dynamic> map) {
    final resolvedUsername = (map['username'] ?? '').toString().trim();
    final resolvedName = resolveMemberDisplayName(
      fullName: map['full_name']?.toString() ?? map['fullName']?.toString(),
      name: map['name']?.toString(),
      displayName:
          map['display_name']?.toString() ?? map['displayName']?.toString(),
      username: resolvedUsername,
      email: map['email']?.toString(),
      fallback: 'Gamer',
    );
    return DmGroupMember(
      userId: (map['user_id'] ?? map['userId'] ?? map['id'] ?? '')
          .toString()
          .trim(),
      displayName: resolvedName,
      username: resolvedUsername,
      avatarUrl: DirectMessageService.normalizeAvatarUrl(
        (map['avatar_url'] ?? map['avatarUrl'] ?? map['photoUrl'] ?? '')
            .toString(),
      ),
      role: (map['role'] ?? 'member').toString().trim(),
      isOfficialTeamRoster:
          map['is_official_roster'] == true || map['isOfficialTeamRoster'] == true,
      joinedAt: DateTime.tryParse(
                (map['joined_at'] ?? map['joinedAt'] ?? '').toString(),
              )?.toLocal() ??
          DateTime.now(),
    );
  }

  DmGroupMember copyWith({
    String? userId,
    String? displayName,
    String? username,
    String? avatarUrl,
    String? role,
    bool? isOfficialTeamRoster,
    DateTime? joinedAt,
  }) {
    return DmGroupMember(
      userId: userId ?? this.userId,
      displayName: displayName ?? this.displayName,
      username: username ?? this.username,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      role: role ?? this.role,
      isOfficialTeamRoster: isOfficialTeamRoster ?? this.isOfficialTeamRoster,
      joinedAt: joinedAt ?? this.joinedAt,
    );
  }
}

class DmGroupJoinRequest {
  final String userId;
  final String displayName;
  final String username;
  final String avatarUrl;
  final String message;
  final DateTime requestedAt;

  const DmGroupJoinRequest({
    required this.userId,
    required this.displayName,
    this.username = '',
    this.avatarUrl = '',
    this.message = '',
    required this.requestedAt,
  });

  Map<String, dynamic> toMap() {
    return {
      'user_id': userId,
      'display_name': displayName,
      'username': username,
      'avatar_url': avatarUrl,
      'message': message,
      'requested_at': requestedAt.toUtc().toIso8601String(),
    };
  }

  factory DmGroupJoinRequest.fromMap(Map<String, dynamic> map) {
    final resolvedUsername = (map['username'] ?? '').toString().trim();
    final resolvedName = DmGroupMember.resolveMemberDisplayName(
      fullName: map['full_name']?.toString() ?? map['fullName']?.toString(),
      name: map['name']?.toString(),
      displayName:
          map['display_name']?.toString() ?? map['displayName']?.toString(),
      username: resolvedUsername,
      email: map['email']?.toString(),
      fallback: 'Gamer',
    );
    return DmGroupJoinRequest(
      userId: (map['user_id'] ?? map['userId'] ?? '').toString().trim(),
      displayName: resolvedName,
      username: resolvedUsername,
      avatarUrl: DirectMessageService.normalizeAvatarUrl(
        (map['avatar_url'] ?? map['avatarUrl'] ?? '').toString(),
      ),
      message: (map['message'] ?? '').toString().trim(),
      requestedAt: DateTime.tryParse(
                (map['requested_at'] ?? map['requestedAt'] ?? '').toString(),
              )?.toLocal() ??
          DateTime.now(),
    );
  }
}

class DmGroupChat {
  final String id;
  final String name;
  final String description;
  final String avatarUrl;
  final String gameTag;
  final bool isTeamGroup;
  final String? teamId;
  final String? teamTag;
  final String creatorId;
  final List<DmGroupMember> members;
  final List<DmGroupJoinRequest> pendingRequests;
  final List<String> leftUserIds;
  final String lastMessage;
  final String lastMessageType;
  final String lastMessageSenderName;
  final DateTime lastMessageTime;
  final DateTime createdAt;
  final int unreadCount;

  const DmGroupChat({
    required this.id,
    required this.name,
    this.description = '',
    this.avatarUrl = '',
    this.gameTag = 'SQUAD',
    this.isTeamGroup = false,
    this.teamId,
    this.teamTag,
    required this.creatorId,
    this.members = const [],
    this.pendingRequests = const [],
    this.leftUserIds = const [],
    this.lastMessage = '',
    this.lastMessageType = 'text',
    this.lastMessageSenderName = '',
    required this.lastMessageTime,
    required this.createdAt,
    this.unreadCount = 0,
  });

  /// Deterministic UUID for the group's virtual receiver row in `public.users` & `public.direct_messages`
  String get groupUuid => SupabaseService.toUuid('dm_group_$id');

  int get memberCount => members.length;

  static bool _matchesUserId(
    String candidateId,
    String targetUserId, [
    Set<String>? targetAliases,
  ]) {
    final cClean = candidateId.trim().toLowerCase();
    final tClean = targetUserId.trim().toLowerCase();
    if (cClean.isEmpty || tClean.isEmpty) return false;
    if (cClean == tClean) return true;
    try {
      final cUuid = SupabaseService.toUuid(cClean).toLowerCase();
      final tUuid = SupabaseService.toUuid(tClean).toLowerCase();
      if (cUuid == tUuid) return true;
      if (targetAliases != null) {
        for (final alias in targetAliases) {
          final aLower = alias.trim().toLowerCase();
          if (aLower.isEmpty) continue;
          if (aLower == cClean || aLower == cUuid) return true;
        }
      }
    } catch (_) {}
    return false;
  }

  bool isUserMember(String userId, [Set<String>? aliases]) {
    if (userId.trim().isEmpty) return false;
    return members.any((m) => _matchesUserId(m.userId, userId, aliases));
  }

  bool hasUserExplicitlyLeft(String userId, [Set<String>? aliases]) {
    if (userId.trim().isEmpty) return false;
    return leftUserIds.any((id) => _matchesUserId(id, userId, aliases));
  }

  /// Strictly determines whether [userId] (or any of [aliases]) is the group's
  /// creator (`creator_id` / `created_by`) or holds an `'admin'` / `'creator'` / `'leader'` / `'owner'`
  /// role inside this group's `members` list.
  /// Never relies on the global app admin flag (`isAdminUser`), and never returns true for `'member'` / `'friend'` roles.
  bool isGroupAdminOrCreator(String userId, [Set<String>? aliases]) {
    final String effectiveUid = userId.trim().isNotEmpty
        ? userId.trim()
        : (GamerAuthService().currentGamer?.uid ??
            SupabaseService.client.auth.currentUser?.id ??
            '');
    if (effectiveUid.isEmpty) return false;

    if (creatorId.trim().isNotEmpty &&
        _matchesUserId(creatorId, effectiveUid, aliases)) {
      return true;
    }

    for (final m in members) {
      if (_matchesUserId(m.userId, effectiveUid, aliases)) {
        final r = m.role.trim().toLowerCase();
        if (r == 'admin' || r == 'creator' || r == 'leader' || r == 'owner') {
          return true;
        }
        return false;
      }
    }
    return false;
  }

  bool isUserAdminOrCanApprove(String userId, [Set<String>? aliases]) {
    return isGroupAdminOrCreator(userId, aliases);
  }

  bool isUserLeaderOrCreator(String userId, [Set<String>? aliases]) {
    return isGroupAdminOrCreator(userId, aliases);
  }

  /// Checks whether the user is strictly the group creator (`creator_id`/`created_by`)
  /// or holds a group admin/creator role in this group. Regular `Member`s return false.
  bool canUserDeleteGroup(String userId, [Set<String>? aliases]) {
    return isGroupAdminOrCreator(userId, aliases);
  }

  bool hasPendingRequestFrom(String userId, [Set<String>? aliases]) {
    if (userId.trim().isEmpty) return false;
    return pendingRequests.any((r) => _matchesUserId(r.userId, userId, aliases));
  }

  DmGroupMember? findMember(String userId, [Set<String>? aliases]) {
    for (final m in members) {
      if (_matchesUserId(m.userId, userId, aliases)) return m;
    }
    return null;
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'description': description,
      'avatar_url': avatarUrl,
      'game_tag': gameTag,
      'is_team_group': isTeamGroup,
      if (teamId != null) 'team_id': teamId,
      if (teamTag != null) 'team_tag': teamTag,
      'creator_id': creatorId,
      'members': members.map((m) => m.toMap()).toList(),
      'pending_requests': pendingRequests.map((r) => r.toMap()).toList(),
      'left_user_ids': leftUserIds,
      'last_message': lastMessage,
      'last_message_type': lastMessageType,
      'last_message_sender_name': lastMessageSenderName,
      'last_message_time': lastMessageTime.toUtc().toIso8601String(),
      'created_at': createdAt.toUtc().toIso8601String(),
      'unread_count': unreadCount,
    };
  }

  /// Serializes ONLY shared group structural metadata (never per-user last_message,
  /// last_message_time, last_message_sender_name, or unread_count) so clearing/syncing
  /// on one device never alters another member's group list preview, timestamp, or sort order.
  Map<String, dynamic> toSyncMetadataMap() {
    return {
      'id': id,
      'name': name,
      'description': description,
      'avatar_url': avatarUrl,
      'game_tag': gameTag,
      'is_team_group': isTeamGroup,
      if (teamId != null) 'team_id': teamId,
      if (teamTag != null) 'team_tag': teamTag,
      'creator_id': creatorId,
      'members': members.map((m) => m.toMap()).toList(),
      'pending_requests': pendingRequests.map((r) => r.toMap()).toList(),
      'left_user_ids': leftUserIds,
      'created_at': createdAt.toUtc().toIso8601String(),
    };
  }

  factory DmGroupChat.fromMap(Map<String, dynamic> map) {
    final rawMembers = map['members'];
    final List<DmGroupMember> parsedMembers = [];
    final Set<String> seenMemberUuids = {};
    if (rawMembers is List) {
      for (final item in rawMembers) {
        if (item is Map) {
          final member = DmGroupMember.fromMap(Map<String, dynamic>.from(item));
          if (member.userId.isEmpty) continue;
          final uKey = SupabaseService.toUuid(member.userId).toLowerCase();
          if (seenMemberUuids.add(uKey)) {
            parsedMembers.add(member);
          }
        }
      }
    }

    final rawPending = map['pending_requests'] ?? map['pendingRequests'];
    final List<DmGroupJoinRequest> parsedPending = [];
    final Set<String> seenReqUuids = {};
    if (rawPending is List) {
      for (final item in rawPending) {
        if (item is Map) {
          final req =
              DmGroupJoinRequest.fromMap(Map<String, dynamic>.from(item));
          if (req.userId.isEmpty) continue;
          final uKey = SupabaseService.toUuid(req.userId).toLowerCase();
          if (!seenMemberUuids.contains(uKey) && seenReqUuids.add(uKey)) {
            parsedPending.add(req);
          }
        }
      }
    }

    final rawLeft = map['left_user_ids'] ?? map['leftUserIds'];
    final List<String> parsedLeft = [];
    if (rawLeft is List) {
      for (final item in rawLeft) {
        final s = (item ?? '').toString().trim();
        if (s.isNotEmpty) parsedLeft.add(s);
      }
    }

    final createdDt = DateTime.tryParse(
          (map['created_at'] ?? map['createdAt'] ?? '').toString(),
        )?.toLocal() ??
        DateTime.now();
    final lastMsgDt = DateTime.tryParse(
          (map['last_message_time'] ?? map['lastMessageTime'] ?? '').toString(),
        )?.toLocal() ??
        createdDt;

    return DmGroupChat(
      id: (map['id'] ?? '').toString().trim(),
      name: (map['name'] ?? 'Squad Group').toString().trim(),
      description: (map['description'] ?? '').toString().trim(),
      avatarUrl: DirectMessageService.normalizeAvatarUrl(
        (map['avatar_url'] ?? map['avatarUrl'] ?? '').toString(),
      ),
      gameTag: (map['game_tag'] ?? map['gameTag'] ?? 'SQUAD').toString().trim(),
      isTeamGroup: map['is_team_group'] == true || map['isTeamGroup'] == true,
      teamId: map['team_id']?.toString() ?? map['teamId']?.toString(),
      teamTag: map['team_tag']?.toString() ?? map['teamTag']?.toString(),
      creatorId: (map['creator_id'] ??
              map['creatorId'] ??
              map['created_by'] ??
              map['owner_id'] ??
              map['admin_id'] ??
              '')
          .toString()
          .trim(),
      members: parsedMembers,
      pendingRequests: parsedPending,
      leftUserIds: parsedLeft,
      lastMessage: DmGroupChatService.stripMetadataMarkers(
        (map['last_message'] ?? map['lastMessage'] ?? '').toString(),
      ),
      lastMessageType:
          (map['last_message_type'] ?? map['lastMessageType'] ?? 'text')
              .toString(),
      lastMessageSenderName: (map['last_message_sender_name'] ??
              map['lastMessageSenderName'] ??
              '')
          .toString(),
      lastMessageTime: lastMsgDt,
      createdAt: createdDt,
      unreadCount: (map['unread_count'] is num)
          ? (map['unread_count'] as num).toInt()
          : 0,
    );
  }

  DmGroupChat copyWith({
    String? id,
    String? name,
    String? description,
    String? avatarUrl,
    String? gameTag,
    bool? isTeamGroup,
    String? teamId,
    String? teamTag,
    String? creatorId,
    List<DmGroupMember>? members,
    List<DmGroupJoinRequest>? pendingRequests,
    List<String>? leftUserIds,
    String? lastMessage,
    String? lastMessageType,
    String? lastMessageSenderName,
    DateTime? lastMessageTime,
    DateTime? createdAt,
    int? unreadCount,
  }) {
    return DmGroupChat(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      gameTag: gameTag ?? this.gameTag,
      isTeamGroup: isTeamGroup ?? this.isTeamGroup,
      teamId: teamId ?? this.teamId,
      teamTag: teamTag ?? this.teamTag,
      creatorId: creatorId ?? this.creatorId,
      members: members ?? this.members,
      pendingRequests: pendingRequests ?? this.pendingRequests,
      leftUserIds: leftUserIds ?? this.leftUserIds,
      lastMessage: lastMessage ?? this.lastMessage,
      lastMessageType: lastMessageType ?? this.lastMessageType,
      lastMessageSenderName:
          lastMessageSenderName ?? this.lastMessageSenderName,
      lastMessageTime: lastMessageTime ?? this.lastMessageTime,
      createdAt: createdAt ?? this.createdAt,
      unreadCount: unreadCount ?? this.unreadCount,
    );
  }
}

class DmGroupChatService {
  static final DmGroupChatService _instance = DmGroupChatService._internal();
  factory DmGroupChatService() => _instance;
  DmGroupChatService._internal();

  static const String _groupsRegistryStorageKey = 'dm_groups_registry_v2';
  static const String _groupMessagesKeyPrefix = 'dm_group_msgs_v2_';
  static const String _deletedGroupIdsKey = 'dm_deleted_group_ids_v2';
  static const String _groupLastReadMapKey = 'dm_group_last_read_map_v1';
  static const String _groupReadBaselineMigratedKey =
      'dm_group_read_baseline_migrated_v1';

  SupabaseClient get _client => SupabaseService.client;
  final _dmService = DirectMessageService();
  final _teamService = TeamService();

  static final Map<String, DmGroupChat> _groupsCache = {};
  static final Map<String, List<ChatMessage>> _groupMessagesCache = {};
  static final Map<String, Set<StreamController<List<ChatMessage>>>>
      _activeGroupStreamControllers = {};
  static final Map<String, Map<String, String>> _senderProfileCache = {};
  static final Set<String> _ensuredGroupVirtualUsers = {};
  static bool? _canUpsertVirtualGroupUsers;
  static final Set<String> _deletedGroupIds = {};
  static final Set<String> _deletedForEveryoneMessageKeys = {};
  static final Map<String, DateTime> _groupLastReadUtc = {};
  static final Map<String, Set<String>> _readGroupMessageKeys = {};
  static bool _groupReadStateLoaded = false;
  static bool _groupReadBaselineMigrated = false;
  static bool _groupCachesWarmedFromDisk = false;

  static final ValueNotifier<int> groupRevisionNotifier = ValueNotifier<int>(0);

  void _notifyGroupChanged() {
    groupRevisionNotifier.value = groupRevisionNotifier.value + 1;
  }

  void _markMessageDeletedForEveryoneLocally(ChatMessage msg) {
    final idLow = msg.id.trim().toLowerCase();
    if (idLow.isNotEmpty) _deletedForEveryoneMessageKeys.add(idLow);
    final grpMsgLow = (msg.groupMessageId ?? '').trim().toLowerCase();
    if (grpMsgLow.isNotEmpty) _deletedForEveryoneMessageKeys.add(grpMsgLow);
    final dedupeLow = _groupMsgDedupeKey(msg).trim().toLowerCase();
    if (dedupeLow.isNotEmpty) _deletedForEveryoneMessageKeys.add(dedupeLow);
  }

  bool _isKnownDeletedForEveryone(ChatMessage msg) {
    if (msg.isDeletedForEveryone) return true;
    final idLow = msg.id.trim().toLowerCase();
    if (idLow.isNotEmpty && _deletedForEveryoneMessageKeys.contains(idLow)) {
      return true;
    }
    final grpMsgLow = (msg.groupMessageId ?? '').trim().toLowerCase();
    if (grpMsgLow.isNotEmpty &&
        _deletedForEveryoneMessageKeys.contains(grpMsgLow)) {
      return true;
    }
    final dedupeLow = _groupMsgDedupeKey(msg).trim().toLowerCase();
    if (dedupeLow.isNotEmpty &&
        _deletedForEveryoneMessageKeys.contains(dedupeLow)) {
      return true;
    }
    return false;
  }

  /// Processes a Supabase realtime `direct_messages` INSERT/UPDATE/DELETE event
  /// on the Messages/Groups list screen so deleted messages immediately clear or
  /// update cached group previews without waiting for a manual pull-to-refresh.
  bool applyRealtimeMessageChange(PostgresChangePayload payload) {
    _lastFetchAllGroupsUtc = null;
    final eventType = payload.eventType;

    if (eventType == PostgresChangeEvent.delete) {
      final delId =
          (payload.oldRecord['id'] ?? '').toString().trim().toLowerCase();
      if (delId.isEmpty) return false;
      bool updatedAny = false;
      for (final entry in _groupMessagesCache.entries.toList()) {
        final gId = entry.key;
        final current = entry.value;
        final next = current
            .where((m) => m.id.trim().toLowerCase() != delId)
            .toList();
        if (next.length != current.length) {
          _groupMessagesCache[gId] = List<ChatMessage>.unmodifiable(next);
          unawaited(_saveCachedGroupMessagesToPrefs(gId, next));
          _emitToActiveGroupControllers(gId, next);
          _recalculateGroupLastMessage(gId, next);
          updatedAny = true;
        }
      }
      return updatedAny;
    }

    final newRec = payload.newRecord;
    if (newRec.isEmpty) return false;

    final rawMap = Map<String, dynamic>.from(newRec);
    final msg = ChatMessage.fromMap(rawMap);
    if (msg.isSilentGroupSync) return false;

    String gId = (msg.groupId ?? '').trim();
    if (gId.isEmpty) {
      final recLow = msg.receiverId.trim().toLowerCase();
      for (final grp in _groupsCache.values) {
        if (grp.groupUuid.toLowerCase() == recLow) {
          gId = grp.id;
          break;
        }
      }
    }
    if (gId.isEmpty || gId.startsWith('team_') || _deletedGroupIds.contains(gId)) {
      return false;
    }

    final normalizedMsg = (msg.groupId ?? '').trim().isEmpty
        ? msg.copyWith(groupId: gId)
        : msg;
    if (normalizedMsg.isDeletedForEveryone) {
      _markMessageDeletedForEveryoneLocally(normalizedMsg);
    }

    final updatedList = _upsertGroupMessageInCache(
      gId,
      normalizedMsg,
      emitToStream: true,
      persistToPrefs: true,
      preferIncomingReactions: true,
    );
    _recalculateGroupLastMessage(gId, updatedList);
    return true;
  }

  static bool isKnownGroupUuid(String rawId) {
    final clean = rawId.trim().toLowerCase();
    if (clean.isEmpty) return false;
    if (clean.startsWith('dm_group_') || clean.startsWith('dmgrp_')) {
      return true;
    }
    if (_ensuredGroupVirtualUsers.any((u) => u.toLowerCase() == clean)) {
      return true;
    }
    for (final g in _groupsCache.values) {
      if (g.groupUuid.toLowerCase() == clean) return true;
    }
    return false;
  }

  bool isGroupDeleted(String groupId) {
    final clean = groupId.trim();
    return clean.isEmpty ||
        clean.startsWith('team_') ||
        _deletedGroupIds.contains(clean);
  }

  static bool _isTemporaryMessageId(String id) {
    final clean = id.trim().toLowerCase();
    return clean.isEmpty ||
        clean.startsWith('temp_') ||
        clean.startsWith('gmsg_') ||
        clean.startsWith('notif_');
  }

  static String _groupMsgDedupeKey(ChatMessage msg) {
    if (msg.groupMessageId != null && msg.groupMessageId!.trim().isNotEmpty) {
      return msg.groupMessageId!.trim().toLowerCase();
    }
    if (msg.id.trim().isNotEmpty) {
      return msg.id.trim().toLowerCase();
    }
    return '${msg.senderId.trim().toLowerCase()}_${msg.createdAt.millisecondsSinceEpoch}';
  }

  static String groupMessageDedupeKey(ChatMessage msg) =>
      _groupMsgDedupeKey(msg);

  void _emitToActiveGroupControllers(String groupId, List<ChatMessage> list) {
    final controllers = _activeGroupStreamControllers[groupId.trim()];
    if (controllers == null || controllers.isEmpty) return;
    for (final ctrl in List<StreamController<List<ChatMessage>>>.from(controllers)) {
      if (!ctrl.isClosed) {
        ctrl.add(list);
      }
    }
  }

  static String groupConversationKey(String groupId) =>
      'group:${groupId.trim().toLowerCase()}';

  bool _isGroupMessageHiddenForCurrentUser(
    ChatMessage msg, {
    required String groupId,
    Map<String, dynamic>? rawRow,
    Set<String>? myAliases,
  }) {
    final cleanGroupId = groupId.trim();
    if (cleanGroupId.isEmpty) return false;
    return _dmService.isGenericMessageFilteredOutSync(
      conversationKey: groupConversationKey(cleanGroupId),
      messageId: msg.id,
      secondaryMessageId: msg.groupMessageId,
      createdAtUtc: msg.createdAt,
      rawRow: rawRow,
      myAliases: myAliases,
    );
  }

  /// Strips embedded metadata markers (`[[GM_META:...]]` / `[[DM_GROUP_SYNC]]`)
  /// so raw sync/metadata tokens never leak into group previews.
  static String stripMetadataMarkers(String raw) {
    var cleaned = raw.trim();
    if (cleaned.isEmpty) return '';
    final metaIdx = cleaned.indexOf('[[GM_META:');
    if (metaIdx >= 0) {
      cleaned = cleaned.substring(0, metaIdx).trim();
    }
    cleaned = cleaned.replaceAll('[[DM_GROUP_SYNC]]', '').trim();
    return cleaned;
  }

  /// Returns true when [raw] is a legacy synthetic/metadata preview string that
  /// should never override an actual visible message in the group chat.
  static bool isSyntheticPreviewText(String raw) {
    final cleaned = stripMetadataMarkers(raw);
    if (cleaned.isEmpty) return true;
    final lower = cleaned.toLowerCase();
    return lower == 'tap to open group chat' ||
        lower.startsWith('group created by ') ||
        (cleaned.startsWith('👋') &&
            (lower.contains('left the group') ||
                lower.contains('to the group chat'))) ||
        (lower.startsWith('removed ') && lower.endsWith(' from the group'));
  }

  /// Derives a clean single-line preview strictly from an actual visible [ChatMessage].
  /// Never leaks raw storage/media URLs or stale metadata suffixes as ghost links.
  static String buildVisibleMessagePreview(ChatMessage msg) {
    if (msg.isSilentGroupSync) return '';
    if (msg.isDeletedForEveryone) {
      return '🚫 ${ChatMessage.deletedForEveryonePreviewLabel}';
    }
    if (msg.hasAudio || msg.messageType == 'audio') {
      return '🎤 Voice message';
    }
    final cleaned = stripMetadataMarkers(msg.cleanDisplayCaption);
    if (msg.hasImage || msg.messageType == 'image') {
      if (cleaned.isEmpty || cleaned == '📷 Photo') return '📷 Photo';
      return '📷 $cleaned';
    }
    final rawClean = stripMetadataMarkers(msg.message);
    if (rawClean.isEmpty) return '';
    if (ChatMessage.looksLikeStandaloneImageUrl(rawClean)) return '📷 Photo';
    if (ChatMessage.looksLikeStandaloneAudioUrl(rawClean)) {
      return '🎤 Voice message';
    }
    return rawClean;
  }

  /// Recalculates a group's `lastMessage`, `lastMessageType`, `lastMessageSenderName`,
  /// and `lastMessageTime` strictly from its latest visible message. If the newest
  /// message was deleted for everyone, shows the clean "Message deleted" placeholder.
  void _recalculateGroupLastMessage(
    String groupId,
    List<ChatMessage> visibleMessages, {
    bool savePrefs = true,
    bool notify = true,
  }) {
    final cleanId = groupId.trim();
    if (cleanId.isEmpty) return;
    final existingGrp = _groupsCache[cleanId];
    if (existingGrp == null) return;

    ChatMessage? target;
    for (int i = visibleMessages.length - 1; i >= 0; i--) {
      final candidate = visibleMessages[i];
      if (candidate.isSilentGroupSync) continue;
      if (_isGroupMessageHiddenForCurrentUser(candidate, groupId: cleanId)) {
        continue;
      }
      if (_isKnownDeletedForEveryone(candidate)) {
        target = candidate.isDeletedForEveryone
            ? candidate
            : candidate.copyWith(isDeletedForEveryone: true);
        break;
      }
      if (buildVisibleMessagePreview(candidate).trim().isNotEmpty) {
        target = candidate;
        break;
      }
    }

    if (target != null) {
      final preview = buildVisibleMessagePreview(target);
      String senderLabel = '';
      if (!target.isSystemMessage && !target.isDeletedForEveryone) {
        final memberMatch = existingGrp.findMember(target.senderId);
        senderLabel = (target.senderName ?? '').trim().isNotEmpty
            ? target.senderName!.trim()
            : (memberMatch?.displayName.trim() ?? '');
      }
      _groupsCache[cleanId] = existingGrp.copyWith(
        lastMessage: preview,
        lastMessageType: target.isDeletedForEveryone
            ? 'deleted'
            : target.messageType,
        lastMessageSenderName: senderLabel,
        lastMessageTime: target.createdAt,
      );
    } else {
      _groupsCache[cleanId] = existingGrp.copyWith(
        lastMessage: '',
        lastMessageType: 'text',
        lastMessageSenderName: '',
        lastMessageTime: existingGrp.createdAt,
      );
    }

    if (savePrefs) {
      unawaited(_saveGroupsRegistryToPrefs());
    }
    if (notify) {
      _notifyGroupChanged();
    }
  }

  bool isGroupHiddenAfterClearSync(DmGroupChat g) {
    final cutoff =
        _dmService.getCachedGenericClearedBefore(groupConversationKey(g.id));
    if (cutoff == null) return false;
    if (g.lastMessage.trim().isEmpty) return true;
    return !g.lastMessageTime.toUtc().isAfter(cutoff);
  }

  /// Synchronously inserts an optimistic message into the in-memory group cache
  /// and active stream at 0ms so the message appears instantaneously before any network I/O.
  ChatMessage addOptimisticGroupMessage({
    required DmGroupChat group,
    required ChatMessage optimisticMessage,
  }) {
    final currentGamer = GamerAuthService().currentGamer;
    final myMember = group.findMember(optimisticMessage.senderId);
    final resolvedSenderName =
        (optimisticMessage.senderName ?? '').trim().isNotEmpty
            ? optimisticMessage.senderName!.trim()
            : ((currentGamer != null &&
                    currentGamer.displayName.trim().isNotEmpty)
                ? currentGamer.displayName.trim()
                : (myMember?.displayName.isNotEmpty == true
                    ? myMember!.displayName
                    : (currentGamer?.username ?? 'Gamer')));
    final resolvedSenderAvatar = DirectMessageService.normalizeAvatarUrl(
      (optimisticMessage.senderAvatar ?? '').trim().isNotEmpty
          ? optimisticMessage.senderAvatar
          : ((currentGamer?.photoUrl.trim().isNotEmpty == true)
              ? currentGamer!.photoUrl
              : myMember?.avatarUrl),
    );
    final clientMsgId =
        (optimisticMessage.groupMessageId ?? '').trim().isNotEmpty
            ? optimisticMessage.groupMessageId!.trim()
            : 'gmsg_${optimisticMessage.createdAt.microsecondsSinceEpoch}';

    final enriched = optimisticMessage.copyWith(
      groupId: group.id,
      groupMessageId: clientMsgId,
      senderName: resolvedSenderName,
      senderAvatar: resolvedSenderAvatar,
    );

    final preview = buildVisibleMessagePreview(enriched);

    final currentGroup = _groupsCache[group.id] ?? group;
    _groupsCache[group.id] = currentGroup.copyWith(
      lastMessage: preview,
      lastMessageType: enriched.messageType,
      lastMessageSenderName: resolvedSenderName,
      lastMessageTime: enriched.createdAt,
    );
    _notifyGroupChanged();

    _upsertGroupMessageInCache(
      group.id,
      enriched,
      emitToStream: true,
      persistToPrefs: false,
    );
    return enriched;
  }

  List<ChatMessage> _upsertGroupMessageInCache(
    String groupId,
    ChatMessage incoming, {
    bool emitToStream = true,
    bool persistToPrefs = true,
    bool preferIncomingReactions = false,
  }) {
    final cleanId = groupId.trim();
    if (cleanId.isEmpty || incoming.isSilentGroupSync) {
      return getCachedGroupMessages(cleanId);
    }

    final normalized = (incoming.groupId == null || incoming.groupId!.isEmpty)
        ? incoming.copyWith(groupId: cleanId)
        : incoming;

    final existingList = getCachedGroupMessages(cleanId);
    final byKey = <String, ChatMessage>{};
    for (final m in existingList) {
      if (m.isSilentGroupSync) continue;
      byKey[_groupMsgDedupeKey(m)] = m;
    }

    final incomingKey = _groupMsgDedupeKey(normalized);
    String? matchedKey = byKey.containsKey(incomingKey) ? incomingKey : null;

    if (matchedKey == null &&
        normalized.groupMessageId != null &&
        normalized.groupMessageId!.trim().isNotEmpty) {
      final normGmsgLower = normalized.groupMessageId!.trim().toLowerCase();
      for (final entry in byKey.entries) {
        if ((entry.value.groupMessageId ?? '').trim().toLowerCase() ==
                normGmsgLower ||
            entry.value.id.trim().toLowerCase() == normGmsgLower) {
          matchedKey = entry.key;
          break;
        }
      }
    }

    if (matchedKey == null && normalized.id.isNotEmpty) {
      final normIdLower = normalized.id.toLowerCase();
      for (final entry in byKey.entries) {
        if (entry.value.id.toLowerCase() == normIdLower ||
            (entry.value.groupMessageId ?? '').toLowerCase() == normIdLower) {
          matchedKey = entry.key;
          break;
        }
      }
    }

    // Deduplicate notification-hydrated synthetic IDs against confirmed server rows
    if (matchedKey == null) {
      final incomingIsNotif = normalized.id.trim().toLowerCase().startsWith('notif_');
      final incSenderUuid = SupabaseService.toUuid(normalized.senderId).toLowerCase();
      final incText = normalized.message.trim();
      final incImg = normalized.resolvedImageUrl;
      final incAudio = normalized.resolvedAudioUrl;
      for (final entry in byKey.entries) {
        final existing = entry.value;
        final existingIsNotif = existing.id.trim().toLowerCase().startsWith('notif_');
        if (!incomingIsNotif && !existingIsNotif) continue;
        final exSenderUuid = SupabaseService.toUuid(existing.senderId).toLowerCase();
        if (exSenderUuid != incSenderUuid) continue;
        final diffSec = existing.createdAt
            .toUtc()
            .difference(normalized.createdAt.toUtc())
            .inSeconds
            .abs();
        if (diffSec > 120) continue;
        final sameContent = (incText.isNotEmpty &&
                existing.message.trim() == incText) ||
            (incImg.isNotEmpty && existing.resolvedImageUrl == incImg) ||
            (incAudio.isNotEmpty && existing.resolvedAudioUrl == incAudio);
        if (sameContent) {
          matchedKey = entry.key;
          break;
        }
      }
    }

    if (matchedKey == null) {
      byKey[incomingKey] = normalized;
    } else {
      final prev = byKey[matchedKey]!;
      final bestId = !_isTemporaryMessageId(normalized.id)
          ? normalized.id
          : (!_isTemporaryMessageId(prev.id) ? prev.id : normalized.id);
      final mergedDeleted =
          prev.isDeletedForEveryone || normalized.isDeletedForEveryone;
      final merged = prev.copyWith(
        id: bestId,
        groupMessageId: (normalized.groupMessageId != null &&
                normalized.groupMessageId!.isNotEmpty)
            ? normalized.groupMessageId
            : prev.groupMessageId,
        imageUrl: mergedDeleted
            ? null
            : (normalized.resolvedImageUrl.isNotEmpty
                ? normalized.resolvedImageUrl
                : prev.resolvedImageUrl),
        audioUrl: mergedDeleted
            ? null
            : (normalized.resolvedAudioUrl.isNotEmpty
                ? normalized.resolvedAudioUrl
                : prev.resolvedAudioUrl),
        audioDurationSec: mergedDeleted
            ? null
            : (normalized.audioDurationSec ?? prev.audioDurationSec),
        reactions: mergedDeleted
            ? const {}
            : (preferIncomingReactions
                ? normalized.reactions
                : (normalized.reactions.isNotEmpty
                    ? normalized.reactions
                    : prev.reactions)),
        senderName: (normalized.senderName ?? '').isNotEmpty
            ? normalized.senderName
            : prev.senderName,
        senderAvatar: (normalized.senderAvatar ?? '').isNotEmpty
            ? normalized.senderAvatar
            : prev.senderAvatar,
        isDeletedForEveryone: mergedDeleted,
        deletedBy: normalized.deletedBy ?? prev.deletedBy,
      );
      if (matchedKey != incomingKey) {
        byKey.remove(matchedKey);
      }
      byKey[incomingKey] = merged;
    }

    final sorted = byKey.values.toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    _groupMessagesCache[cleanId] = List<ChatMessage>.unmodifiable(sorted);
    if (persistToPrefs) {
      unawaited(_saveCachedGroupMessagesToPrefs(cleanId, sorted));
    }
    if (emitToStream) {
      _emitToActiveGroupControllers(cleanId, sorted);
    }
    return sorted;
  }

  bool _isAllowedCustomGroup(DmGroupChat group) {
    final cleanId = group.id.trim();
    if (cleanId.isEmpty) return false;
    if (group.isTeamGroup || cleanId.startsWith('team_')) return false;
    if (_deletedGroupIds.contains(cleanId)) return false;
    return true;
  }

  DmGroupChat? getCachedGroup(String groupId) {
    final clean = groupId.trim();
    if (clean.isEmpty || _deletedGroupIds.contains(clean)) return null;
    final g = _groupsCache[clean];
    if (g != null && !_isAllowedCustomGroup(g)) return null;
    return g;
  }

  List<ChatMessage> getCachedGroupMessages(String groupId) {
    final clean = groupId.trim();
    if (clean.isEmpty) return const [];
    final list = _groupMessagesCache[clean];
    return list != null ? List<ChatMessage>.unmodifiable(list) : const [];
  }

  Future<void> _saveGroupReadStateToPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final mapToSave = <String, String>{};
      _groupLastReadUtc.forEach((key, dt) {
        if (key.trim().isNotEmpty) {
          mapToSave[key.trim()] = dt.toUtc().toIso8601String();
        }
      });
      await prefs.setString(_groupLastReadMapKey, jsonEncode(mapToSave));
      if (_groupReadBaselineMigrated) {
        await prefs.setBool(_groupReadBaselineMigratedKey, true);
      }
    } catch (_) {}
  }

  Future<void> ensureGroupReadStateLoaded() async {
    if (_groupReadStateLoaded && _groupsCache.isNotEmpty) return;
    await _loadGroupsRegistryFromPrefs();
  }

  Future<void> _saveGroupsRegistryToPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_deletedGroupIdsKey, _deletedGroupIds.toList());
      final mapToSave = <String, dynamic>{};
      _groupsCache.forEach((key, group) {
        if (_isAllowedCustomGroup(group)) {
          mapToSave[key] = group.toMap();
        }
      });
      await prefs.setString(_groupsRegistryStorageKey, jsonEncode(mapToSave));
      await _saveGroupReadStateToPrefs();
    } catch (e) {
      debugPrint('[DmGroupChatService] _saveGroupsRegistryToPrefs note: $e');
    }
  }

  Future<void> _loadGroupsRegistryFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final deletedList = prefs.getStringList(_deletedGroupIdsKey);
      if (deletedList != null) {
        _deletedGroupIds.addAll(
          deletedList.map((e) => e.trim()).where((e) => e.isNotEmpty),
        );
      }
      _groupReadBaselineMigrated =
          prefs.getBool(_groupReadBaselineMigratedKey) ?? false;
      final rawReadMap = prefs.getString(_groupLastReadMapKey);
      if (rawReadMap != null && rawReadMap.trim().isNotEmpty) {
        try {
          final decodedRead = jsonDecode(rawReadMap);
          if (decodedRead is Map) {
            decodedRead.forEach((k, v) {
              final dt = DateTime.tryParse(v.toString())?.toUtc();
              if (k.toString().trim().isNotEmpty && dt != null) {
                final gKey = k.toString().trim();
                final prev = _groupLastReadUtc[gKey];
                if (prev == null || dt.isAfter(prev)) {
                  _groupLastReadUtc[gKey] = dt;
                }
              }
            });
          }
        } catch (_) {}
      }

      _groupsCache.removeWhere((k, g) => !_isAllowedCustomGroup(g));
      final raw = prefs.getString(_groupsRegistryStorageKey);
      bool seededBaseline = false;
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is Map) {
              final grp = DmGroupChat.fromMap(Map<String, dynamic>.from(v));
              if (_isAllowedCustomGroup(grp)) {
                final existing = _groupsCache[grp.id];
                _groupsCache[grp.id] = existing != null
                    ? _mergeGroupStates(existing, grp)
                    : grp;
                if (!_groupLastReadUtc.containsKey(grp.id) &&
                    grp.unreadCount == 0) {
                  _groupLastReadUtc[grp.id] = grp.lastMessageTime.toUtc();
                  seededBaseline = true;
                }
              }
            }
          });
        }
      }
      if (!_groupReadBaselineMigrated) {
        final nowUtc = DateTime.now().toUtc();
        for (final grp in _groupsCache.values) {
          final prev = _groupLastReadUtc[grp.id];
          final targetUtc = grp.lastMessageTime.toUtc().isAfter(nowUtc)
              ? grp.lastMessageTime.toUtc()
              : nowUtc;
          if (prev == null || targetUtc.isAfter(prev)) {
            _groupLastReadUtc[grp.id] = targetUtc;
          }
        }
        _groupReadBaselineMigrated = true;
        seededBaseline = true;
      }
      _groupReadStateLoaded = true;
      if (seededBaseline) {
        unawaited(_saveGroupReadStateToPrefs());
      }
    } catch (e) {
      debugPrint('[DmGroupChatService] _loadGroupsRegistryFromPrefs note: $e');
    }
  }

  Future<List<ChatMessage>> _loadCachedGroupMessagesFromPrefs(
    String groupId,
  ) async {
    final clean = groupId.trim();
    if (clean.isEmpty) return const [];
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_groupMessagesKeyPrefix$clean');
      if (raw == null || raw.trim().isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final msgs = <ChatMessage>[];
        for (final item in decoded) {
          if (item is Map) {
            final m = ChatMessage.fromMap(Map<String, dynamic>.from(item));
            if (!m.isSilentGroupSync) msgs.add(m);
          }
        }
        msgs.sort((a, b) => a.createdAt.compareTo(b.createdAt));
        _groupMessagesCache[clean] = List<ChatMessage>.unmodifiable(msgs);
        return msgs;
      }
    } catch (_) {}
    return const [];
  }

  Future<void> ensureGroupsRegistryLoadedFromPrefs() =>
      _loadGroupsRegistryFromPrefs();

  Future<List<ChatMessage>> loadCachedGroupMessagesFromPrefs(String groupId) =>
      _loadCachedGroupMessagesFromPrefs(groupId);

  /// Warms the in-memory group registry and recent group message caches from disk
  /// during app startup so opening any recent group chat renders in 0ms.
  Future<void> warmUpRecentGroupCachesFromDisk() async {
    if (_groupCachesWarmedFromDisk) return;
    _groupCachesWarmedFromDisk = true;
    try {
      await _loadGroupsRegistryFromPrefs();
      final recentGroups = _groupsCache.values.toList()
        ..sort((a, b) => b.lastMessageTime.compareTo(a.lastMessageTime));
      final targets = recentGroups.take(8).toList();
      await Future.wait(
        targets.map((g) => _loadCachedGroupMessagesFromPrefs(g.id)),
      );
    } catch (e) {
      debugPrint('[DmGroupChatService] warmUpRecentGroupCachesFromDisk note: $e');
    }
  }

  /// Hydrates a group message immediately from an incoming notification payload
  /// (tap or foreground FCM) into memory/disk cache and any active open streams.
  void hydrateGroupMessageFromNotification(
    String groupId,
    ChatMessage message,
  ) {
    final cleanId = groupId.trim();
    if (cleanId.isEmpty || message.isSilentGroupSync) return;
    final normalized = (message.groupId == null || message.groupId!.isEmpty)
        ? message.copyWith(groupId: cleanId)
        : message;
    final updated = _upsertGroupMessageInCache(
      cleanId,
      normalized,
      emitToStream: true,
      persistToPrefs: true,
    );
    _recalculateGroupLastMessage(cleanId, updated);
  }

  Future<void> _saveCachedGroupMessagesToPrefs(
    String groupId,
    List<ChatMessage> messages,
  ) async {
    final clean = groupId.trim();
    if (clean.isEmpty) return;
    final filtered = messages.where((m) => !m.isSilentGroupSync).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    _groupMessagesCache[clean] = List<ChatMessage>.unmodifiable(filtered);
    try {
      final prefs = await SharedPreferences.getInstance();
      final tail = filtered.length > 150
          ? filtered.sublist(filtered.length - 150)
          : filtered;
      await prefs.setString(
        '$_groupMessagesKeyPrefix$clean',
        jsonEncode(tail.map((m) => m.toMap()).toList()),
      );
    } catch (_) {}
  }

  /// Merges two versions of a group state, preserving both official roster members,
  /// added/approved non-team friends, and pending join requests.
  DmGroupChat _mergeGroupStates(
    DmGroupChat base,
    DmGroupChat incoming, {
    bool incomingIsSharedMetadata = false,
  }) {
    final Set<String> leftUuidSet = {
      ...base.leftUserIds.map((id) => SupabaseService.toUuid(id).toLowerCase()),
      ...incoming.leftUserIds
          .map((id) => SupabaseService.toUuid(id).toLowerCase()),
    };

    // If incoming explicitly re-added someone to members, remove them from leftUuidSet
    for (final m in incoming.members) {
      if (!m.isOfficialTeamRoster) {
        final uKey = SupabaseService.toUuid(m.userId).toLowerCase();
        leftUuidSet.remove(uKey);
      }
    }

    final Map<String, DmGroupMember> memberByUuid = {};
    for (final m in [...base.members, ...incoming.members]) {
      if (m.userId.isEmpty) continue;
      final uKey = SupabaseService.toUuid(m.userId).toLowerCase();
      if (leftUuidSet.contains(uKey) && !m.isOfficialTeamRoster) continue;
      final prev = memberByUuid[uKey];
      if (prev == null) {
        memberByUuid[uKey] = m;
      } else {
        final mergedUsername =
            m.username.isNotEmpty ? m.username : prev.username;
        final String bestDisplayName;
        if (!DmGroupMember.isGeneratedGamerFallback(m.displayName)) {
          bestDisplayName = m.displayName;
        } else if (!DmGroupMember.isGeneratedGamerFallback(prev.displayName)) {
          bestDisplayName = prev.displayName;
        } else {
          bestDisplayName = DmGroupMember.resolveMemberDisplayName(
            displayName: m.displayName,
            username: mergedUsername,
            fallback: prev.displayName,
          );
        }
        final prevRoleLower = prev.role.trim().toLowerCase();
        final prevIsAdminRole = prevRoleLower == 'leader' ||
            prevRoleLower == 'creator' ||
            prevRoleLower == 'admin' ||
            prevRoleLower == 'owner';
        memberByUuid[uKey] = prev.copyWith(
          displayName: bestDisplayName,
          username: mergedUsername,
          avatarUrl: m.avatarUrl.isNotEmpty ? m.avatarUrl : prev.avatarUrl,
          role: prevIsAdminRole ? prev.role : m.role,
          isOfficialTeamRoster:
              prev.isOfficialTeamRoster || m.isOfficialTeamRoster,
        );
      }
    }

    final Map<String, DmGroupJoinRequest> pendingByUuid = {};
    // Incoming pending requests take precedence if incoming is a fresh state update,
    // otherwise union pending requests for users who are not yet members.
    final combinedRequests = [
      ...incoming.pendingRequests,
      ...base.pendingRequests,
    ];
    for (final req in combinedRequests) {
      if (req.userId.isEmpty) continue;
      final uKey = SupabaseService.toUuid(req.userId).toLowerCase();
      if (memberByUuid.containsKey(uKey)) continue;
      pendingByUuid.putIfAbsent(uKey, () => req);
    }

    final preservedCreatorId = base.creatorId.trim().isNotEmpty
        ? base.creatorId.trim()
        : incoming.creatorId.trim();
    final preservedCreatedAt = base.createdAt.isBefore(incoming.createdAt)
        ? base.createdAt
        : incoming.createdAt;

    // Never allow shared sync metadata (users.bio / groupSyncPayload) or synthetic
    // previews ("Group created by...", "👋 ...") to overwrite this member's local
    // per-user last visible message preview or timestamp.
    final baseCleanMsg = stripMetadataMarkers(base.lastMessage);
    final incomingCleanMsg = stripMetadataMarkers(incoming.lastMessage);
    final baseHasRealMsg =
        baseCleanMsg.isNotEmpty && !isSyntheticPreviewText(baseCleanMsg);
    final incomingHasRealMsg =
        incomingCleanMsg.isNotEmpty && !isSyntheticPreviewText(incomingCleanMsg);

    final bool useIncomingPreview;
    if (incomingIsSharedMetadata) {
      useIncomingPreview = false;
    } else if (baseHasRealMsg && !incomingHasRealMsg) {
      useIncomingPreview = false;
    } else if (!baseHasRealMsg && incomingHasRealMsg) {
      useIncomingPreview = true;
    } else if (baseHasRealMsg && incomingHasRealMsg) {
      useIncomingPreview = incoming.lastMessageTime.isAfter(base.lastMessageTime);
    } else {
      useIncomingPreview = false;
    }

    final resolvedLastMsg = useIncomingPreview
        ? incomingCleanMsg
        : (baseHasRealMsg ? baseCleanMsg : '');
    final resolvedLastType = useIncomingPreview
        ? incoming.lastMessageType
        : (baseHasRealMsg ? base.lastMessageType : 'text');
    final resolvedLastSender = useIncomingPreview
        ? incoming.lastMessageSenderName
        : (baseHasRealMsg ? base.lastMessageSenderName : '');
    final resolvedLastTime = useIncomingPreview
        ? incoming.lastMessageTime
        : (baseHasRealMsg ? base.lastMessageTime : preservedCreatedAt);

    return incoming.copyWith(
      name: incoming.name.isNotEmpty ? incoming.name : base.name,
      description: incoming.description.isNotEmpty
          ? incoming.description
          : base.description,
      avatarUrl:
          incoming.avatarUrl.isNotEmpty ? incoming.avatarUrl : base.avatarUrl,
      gameTag: incoming.gameTag.isNotEmpty ? incoming.gameTag : base.gameTag,
      creatorId: preservedCreatorId,
      createdAt: preservedCreatedAt,
      members: memberByUuid.values.toList(),
      pendingRequests: pendingByUuid.values.toList(),
      leftUserIds: leftUuidSet.toList(),
      lastMessage: resolvedLastMsg,
      lastMessageType: resolvedLastType,
      lastMessageSenderName: resolvedLastSender,
      lastMessageTime: resolvedLastTime,
      unreadCount: base.unreadCount,
    );
  }

  /// Ensures the group's virtual user row exists in `public.users` when permitted by schema/RLS.
  /// If `public.users` enforces a foreign key to `auth.users` or RLS blocks virtual user rows,
  /// this caches `_canUpsertVirtualGroupUsers = false` so no repeated failing queries are fired.
  Future<void> ensureGroupVirtualUserRecord(
    DmGroupChat group, {
    bool forceSync = false,
  }) async {
    if (_canUpsertVirtualGroupUsers == false) {
      return;
    }
    final gUuid = group.groupUuid;
    if (!forceSync && _ensuredGroupVirtualUsers.contains(gUuid)) {
      _dmService.markUserRecordEnsured(gUuid);
      return;
    }
    try {
      final shortHash = gUuid.replaceAll('-', '').substring(0, 10);
      final cleanUsername = 'dmgrp_$shortHash';
      final fallbackEmail = '$cleanUsername@gamersid.local';
      final serializedConfig = jsonEncode(group.toSyncMetadataMap());

      final payloadWithBio = <String, dynamic>{
        'id': gUuid,
        'uid': 'dm_group_${group.id}',
        'email': fallbackEmail,
        'username': cleanUsername,
        'display_name': group.name.trim().isNotEmpty
            ? group.name.trim()
            : 'Squad Group',
        if (group.avatarUrl.isNotEmpty) 'avatar_url': group.avatarUrl,
        'favorite_game': group.gameTag.isNotEmpty ? group.gameTag : 'PUBG',
        'selected_rank': 'Group',
        'bio': serializedConfig,
      };

      bool upserted = false;
      try {
        await _client.from('users').upsert(payloadWithBio, onConflict: 'id');
        upserted = true;
      } catch (err) {
        final errLower = err.toString().toLowerCase();
        if (errLower.contains('23503') ||
            errLower.contains('foreign key') ||
            errLower.contains('42501') ||
            errLower.contains('row-level security')) {
          _canUpsertVirtualGroupUsers = false;
          return;
        }
      }

      if (!upserted) {
        final minimalPayload = <String, dynamic>{
          'id': gUuid,
          'uid': 'dm_group_${group.id}',
          'email': fallbackEmail,
          'username': cleanUsername,
          'display_name': group.name.trim().isNotEmpty
              ? group.name.trim()
              : 'Squad Group',
          if (group.avatarUrl.isNotEmpty) 'avatar_url': group.avatarUrl,
          'favorite_game': group.gameTag.isNotEmpty ? group.gameTag : 'PUBG',
          'selected_rank': 'Group',
        };
        try {
          await _client.from('users').upsert(minimalPayload, onConflict: 'id');
          upserted = true;
        } catch (err) {
          final errLower = err.toString().toLowerCase();
          if (errLower.contains('23503') ||
              errLower.contains('foreign key') ||
              errLower.contains('42501') ||
              errLower.contains('row-level security')) {
            _canUpsertVirtualGroupUsers = false;
            return;
          }
        }
      }

      if (upserted) {
        _canUpsertVirtualGroupUsers = true;
        _ensuredGroupVirtualUsers.add(gUuid);
        _dmService.markUserRecordEnsured(gUuid);
      }
    } catch (e) {
      debugPrint('[DmGroupChatService] ensureGroupVirtualUserRecord note: $e');
    }
  }

  /// Broadcasts a group state sync packet via `direct_messages` to group members
  /// so member lists & join requests stay synced across devices.
  Future<void> _broadcastGroupSyncPacket({
    required DmGroupChat group,
    required String senderId,
    List<String> extraTargetUserIds = const [],
    String? systemAnnouncementText,
  }) async {
    try {
      if (_canUpsertVirtualGroupUsers != false) {
        unawaited(ensureGroupVirtualUserRecord(group));
      }
      final syncMap = group.toSyncMetadataMap();
      final textToSend = (systemAnnouncementText != null &&
              systemAnnouncementText.trim().isNotEmpty)
          ? systemAnnouncementText.trim()
          : '[[DM_GROUP_SYNC]]';
      final isSystemMsg = systemAnnouncementText != null &&
          systemAnnouncementText.trim().isNotEmpty;
      final groupMsgId =
          'gsync_${DateTime.now().microsecondsSinceEpoch}_${group.id.hashCode.abs()}';

      final currentGamer = GamerAuthService().currentGamer;
      final sName = (currentGamer != null &&
              currentGamer.displayName.trim().isNotEmpty)
          ? currentGamer.displayName.trim()
          : (currentGamer?.username ?? 'Gamer');

      final myAliases = await _dmService.getUserAliases(senderId);
      final targets = <String>{
        if (_ensuredGroupVirtualUsers.contains(group.groupUuid))
          group.groupUuid,
        ...extraTargetUserIds,
        ...group.members.map((m) => m.userId),
      };

      bool sentAny = false;
      for (final targetId in targets) {
        final cleanTarget = targetId.trim();
        if (cleanTarget.isEmpty) continue;
        if (myAliases.any((a) => a.toLowerCase() == cleanTarget.toLowerCase())) {
          continue;
        }
        sentAny = true;
        unawaited(
          _dmService.sendMessageReturningRecord(
            senderId: senderId,
            receiverId: cleanTarget,
            message: textToSend,
            messageType: 'text',
            groupId: group.id,
            groupName: group.name,
            groupMessageId: groupMsgId,
            senderName: sName,
            senderAvatar: currentGamer?.photoUrl,
            groupSyncPayload: syncMap,
            isSystemMessage: isSystemMsg,
            suppressPushNotification: !isSystemMsg ||
                cleanTarget.toLowerCase() == group.groupUuid.toLowerCase(),
          ),
        );
      }

      if (!sentAny && senderId.trim().isNotEmpty) {
        unawaited(
          _dmService.sendMessageReturningRecord(
            senderId: senderId,
            receiverId: senderId,
            message: textToSend,
            messageType: 'text',
            groupId: group.id,
            groupMessageId: groupMsgId,
            senderName: sName,
            senderAvatar: currentGamer?.photoUrl,
            groupSyncPayload: syncMap,
            isSystemMessage: isSystemMsg,
            suppressPushNotification: true,
          ),
        );
      }
    } catch (e) {
      debugPrint('[DmGroupChatService] _broadcastGroupSyncPacket note: $e');
    }
  }

  /// Builds or updates a Team-linked DM Group from a [TeamModel].
  /// Crucially:
  /// - Automatically includes the official team roster (`team.cappedMembers`), AND
  /// - Preserves any non-team friends (`isOfficialTeamRoster == false`) who were added or approved,
  ///   so team groups are NEVER restricted strictly to the 4 official team members!
  DmGroupChat syncTeamToGroupChat(TeamModel team) {
    final groupId = 'team_${team.id.trim()}';
    final existing = _groupsCache[groupId];
    final Set<String> leftUuids = existing != null
        ? existing.leftUserIds
            .map((id) => SupabaseService.toUuid(id).toLowerCase())
            .toSet()
        : <String>{};

    final Map<String, DmGroupMember> mergedMembers = {};

    // 1. Add official team roster members
    for (final memberUid in team.cappedMembers) {
      final cleanUid = memberUid.trim();
      if (cleanUid.isEmpty) continue;
      final uKey = SupabaseService.toUuid(cleanUid).toLowerCase();
      final isLeader = team.isLeader(cleanUid);

      String memberName = team.memberNames[cleanUid] ?? '';
      String memberAvatar = isLeader ? team.leaderAvatar : '';

      for (final detail in team.memberDetails) {
        final dId = (detail['id'] ??
                detail['uid'] ??
                detail['userId'] ??
                detail['user_id'] ??
                '')
            .toString()
            .trim();
        if (dId.isNotEmpty &&
            (dId.toLowerCase() == cleanUid.toLowerCase() ||
                SupabaseService.toUuid(dId).toLowerCase() == uKey)) {
          if (memberName.isEmpty) {
            memberName = (detail['name'] ??
                    detail['display_name'] ??
                    detail['username'] ??
                    '')
                .toString()
                .trim();
          }
          if (memberAvatar.isEmpty) {
            memberAvatar = DirectMessageService.extractAvatarFromMap(detail);
          }
          break;
        }
      }

      if (memberName.isEmpty && isLeader && team.leaderName.isNotEmpty) {
        memberName = team.leaderName;
      }
      if (memberName.isEmpty) {
        memberName = existing?.findMember(cleanUid)?.displayName ?? 'Teammate';
      }
      if (memberAvatar.isEmpty) {
        memberAvatar = existing?.findMember(cleanUid)?.avatarUrl ?? '';
      }

      mergedMembers[uKey] = DmGroupMember(
        userId: cleanUid,
        displayName: DmGroupMember.resolveMemberDisplayName(
          displayName: memberName,
          username: existing?.findMember(cleanUid)?.username,
          fallback: 'Teammate',
        ),
        username: existing?.findMember(cleanUid)?.username ?? '',
        avatarUrl: DirectMessageService.normalizeAvatarUrl(memberAvatar),
        role: isLeader ? 'leader' : 'team_member',
        isOfficialTeamRoster: true,
        joinedAt: existing?.findMember(cleanUid)?.joinedAt ?? team.createdAt,
      );
    }

    // 2. Preserve non-team friends/allies who were added or approved into this team group!
    if (existing != null) {
      for (final extraMember in existing.members) {
        final uKey = SupabaseService.toUuid(extraMember.userId).toLowerCase();
        if (leftUuids.contains(uKey)) continue;
        if (!mergedMembers.containsKey(uKey)) {
          mergedMembers[uKey] = extraMember.copyWith(
            role: extraMember.role == 'leader' ? 'friend' : extraMember.role,
            isOfficialTeamRoster: false,
          );
        }
      }
    }

    // 3. Merge pending join requests (from team.pendingJoinRequests + existing group pending requests)
    final Map<String, DmGroupJoinRequest> pendingMap = {};
    if (existing != null) {
      for (final req in existing.pendingRequests) {
        final uKey = SupabaseService.toUuid(req.userId).toLowerCase();
        if (!mergedMembers.containsKey(uKey)) {
          pendingMap[uKey] = req;
        }
      }
    }
    for (final reqUid in team.pendingJoinRequests) {
      final cleanReq = reqUid.trim();
      if (cleanReq.isEmpty) continue;
      final uKey = SupabaseService.toUuid(cleanReq).toLowerCase();
      if (!mergedMembers.containsKey(uKey) && !pendingMap.containsKey(uKey)) {
        pendingMap[uKey] = DmGroupJoinRequest(
          userId: cleanReq,
          displayName: team.memberNames[cleanReq] ?? 'Gamer',
          message: 'Wants to join ${team.name} group chat',
          requestedAt: DateTime.now(),
        );
      }
    }

    final displayTitle = team.tag.trim().isNotEmpty
        ? '${team.name} [${team.tag}]'
        : team.name;

    final group = DmGroupChat(
      id: groupId,
      name: displayTitle,
      description: team.description.trim(),
      avatarUrl: DirectMessageService.normalizeAvatarUrl(
        team.logo.isNotEmpty ? team.logo : (existing?.avatarUrl ?? 'preset:shield'),
      ),
      gameTag: TeamModel.normalizeDisplayGameName(team.game),
      isTeamGroup: true,
      teamId: team.id,
      teamTag: team.tag,
      creatorId: team.leaderId,
      members: mergedMembers.values.toList(),
      pendingRequests: pendingMap.values.toList(),
      leftUserIds: existing?.leftUserIds ?? const [],
      lastMessage: existing?.lastMessage ?? 'Tap to open group chat',
      lastMessageType: existing?.lastMessageType ?? 'text',
      lastMessageSenderName: existing?.lastMessageSenderName ?? '',
      lastMessageTime: existing?.lastMessageTime ?? team.createdAt,
      createdAt: team.createdAt,
      unreadCount: existing?.unreadCount ?? 0,
    );

    _groupsCache[groupId] = group;
    return group;
  }

  DateTime? _lastFetchAllGroupsUtc;
  static bool? _hasLegacyMessagesTable;

  /// Loads and synchronizes all groups:
  /// Loads and synchronizes user-created custom groups where the user is a member.
  /// Team groups are never auto-created or shown in the DM Groups list.
  Future<List<DmGroupChat>> fetchAllGroupsForUser(
    String userId, {
    bool forceRefresh = false,
  }) async {
    await _loadGroupsRegistryFromPrefs();

    // Ensure no auto-created team groups or deleted groups remain in cache
    _groupsCache.removeWhere((k, g) => !_isAllowedCustomGroup(g));

    final myAuthUid = _client.auth.currentUser?.id ?? '';
    final myGamerUid = GamerAuthService().currentGamer?.uid ?? '';
    final effectiveUid = userId.trim().isNotEmpty
        ? userId.trim()
        : (myGamerUid.isNotEmpty ? myGamerUid : myAuthUid);

    final myAliases = await _dmService.getUserAliases(effectiveUid);
    if (effectiveUid.isNotEmpty) {
      myAliases.add(effectiveUid);
      myAliases.add(effectiveUid.toLowerCase());
    }
    await _dmService.ensurePerUserDeletionStateLoaded(effectiveUid, forceRefresh);

    if (!forceRefresh &&
        _lastFetchAllGroupsUtc != null &&
        DateTime.now().toUtc().difference(_lastFetchAllGroupsUtc!).inSeconds <
            40 &&
        _groupsCache.isNotEmpty) {
      final cachedGroups = _groupsCache.values
          .where((g) =>
              _isAllowedCustomGroup(g) &&
              g.isUserMember(effectiveUid, myAliases) &&
              !isGroupHiddenAfterClearSync(g))
          .toList()
        ..sort((a, b) => b.lastMessageTime.compareTo(a.lastMessageTime));
      if (cachedGroups.isNotEmpty) {
        return cachedGroups;
      }
    }

    // 1. Fetch virtual custom group records from `public.users` (`uid LIKE 'dm_group_%'`)
    try {
      final rows = await _client
          .from('users')
          .select()
          .ilike('uid', 'dm_group_%')
          .limit(80);
      for (final r in (rows as List)) {
        if (r is! Map) continue;
        final map = Map<String, dynamic>.from(r);
        final rawBio = (map['bio'] ?? '').toString().trim();
        if (rawBio.startsWith('{') && rawBio.endsWith('}')) {
          try {
            final decoded = jsonDecode(rawBio);
            if (decoded is Map) {
              if (decoded['is_deleted'] == true) {
                final delId = (decoded['id'] ?? '').toString().trim();
                if (delId.isNotEmpty) {
                  _deletedGroupIds.add(delId);
                  _groupsCache.remove(delId);
                }
                continue;
              }
              final parsed =
                  DmGroupChat.fromMap(Map<String, dynamic>.from(decoded));
              if (_isAllowedCustomGroup(parsed)) {
                _ensuredGroupVirtualUsers.add(parsed.groupUuid);
                _dmService.markUserRecordEnsured(parsed.groupUuid);
                final existing = _groupsCache[parsed.id];
                _groupsCache[parsed.id] = existing != null
                    ? _mergeGroupStates(
                        existing,
                        parsed,
                        incomingIsSharedMetadata: true,
                      )
                    : parsed.copyWith(
                        lastMessage: '',
                        lastMessageType: 'text',
                        lastMessageSenderName: '',
                        lastMessageTime: parsed.createdAt,
                      );
              }
            }
          } catch (_) {}
        }
      }
    } catch (_) {}

    // 2. Inspect recent `direct_messages` rows for custom group sync payloads and latest group messages
    final Map<String, Set<String>> unreadMessageKeysByGroup = {};
    final Map<String, DateTime> latestMySentUtcByGroup = {};
    final Map<String, Map<String, ChatMessage>> dedupedMsgsByGroup = {};
    final Set<String> groupsSeenOnServer = {};
    final List<Map<String, dynamic>> fetchedGroupRows = [];
    try {
      final queryUuids = myAliases
          .where((a) => TeamService.isValidUuid(a))
          .map((a) => a.toLowerCase())
          .toSet();
      for (final grp in _groupsCache.values) {
        if (_isAllowedCustomGroup(grp)) {
          queryUuids.add(grp.groupUuid.toLowerCase());
        }
      }
      if (queryUuids.isNotEmpty) {
        final filterParts = <String>[];
        for (final u in queryUuids.take(25)) {
          filterParts.add('receiver_id.eq.$u');
          filterParts.add('sender_id.eq.$u');
        }
        final rows = await _client
            .from('direct_messages')
            .select()
            .or(filterParts.join(','))
            .order('created_at', ascending: false)
            .limit(240);

        for (final r in (rows as List).reversed) {
          if (r is! Map) continue;
          final rowMap = Map<String, dynamic>.from(r);
          final msg = ChatMessage.fromMap(rowMap);
          if (!msg.isGroupMessage) continue;
          fetchedGroupRows.add(rowMap);

          if (msg.groupSyncPayload != null &&
              msg.groupSyncPayload!.isNotEmpty) {
            try {
              if (msg.groupSyncPayload!['is_deleted'] == true) {
                final delId =
                    (msg.groupSyncPayload!['id'] ?? msg.groupId ?? '')
                        .toString()
                        .trim();
                if (delId.isNotEmpty) {
                  _deletedGroupIds.add(delId);
                  _groupsCache.remove(delId);
                }
                continue;
              }
              final syncedGroup = DmGroupChat.fromMap(msg.groupSyncPayload!);
              if (_isAllowedCustomGroup(syncedGroup)) {
                final existing = _groupsCache[syncedGroup.id];
                _groupsCache[syncedGroup.id] = existing != null
                    ? _mergeGroupStates(
                        existing,
                        syncedGroup,
                        incomingIsSharedMetadata: true,
                      )
                    : syncedGroup.copyWith(
                        lastMessage: '',
                        lastMessageType: 'text',
                        lastMessageSenderName: '',
                        lastMessageTime: syncedGroup.createdAt,
                      );
              }
            } catch (_) {}
          }

          final gId = (msg.groupId ?? '').trim();
          if (gId.isNotEmpty &&
              !gId.startsWith('team_') &&
              !_deletedGroupIds.contains(gId) &&
              !msg.isSilentGroupSync) {
            groupsSeenOnServer.add(gId);
            if (!_isGroupMessageHiddenForCurrentUser(
              msg,
              groupId: gId,
              rawRow: rowMap,
              myAliases: myAliases,
            )) {
              final sLower = msg.senderId.trim().toLowerCase();
              final isSentByMe =
                  myAliases.any((a) => a.toLowerCase() == sLower);
              if (isSentByMe) {
                final msgUtc = msg.createdAt.toUtc();
                final prevMyUtc = latestMySentUtcByGroup[gId];
                if (prevMyUtc == null || msgUtc.isAfter(prevMyUtc)) {
                  latestMySentUtcByGroup[gId] = msgUtc;
                }
              }

              if (msg.isDeletedForEveryone) {
                _markMessageDeletedForEveryoneLocally(msg);
              }

              final dedupeKey = _groupMsgDedupeKey(msg);
              final groupMap = dedupedMsgsByGroup.putIfAbsent(
                gId,
                () => <String, ChatMessage>{},
              );
              final prev = groupMap[dedupeKey];
              final isDel = _isKnownDeletedForEveryone(msg) ||
                  (prev != null && _isKnownDeletedForEveryone(prev));
              if (prev == null) {
                groupMap[dedupeKey] = isDel && !msg.isDeletedForEveryone
                    ? msg.copyWith(isDeletedForEveryone: true)
                    : msg;
              } else {
                groupMap[dedupeKey] = prev.copyWith(
                  isDeletedForEveryone: isDel,
                  deletedBy: prev.deletedBy ?? msg.deletedBy,
                  senderName: (prev.senderName ?? '').isNotEmpty
                      ? prev.senderName
                      : msg.senderName,
                  createdAt: msg.createdAt.isAfter(prev.createdAt)
                      ? msg.createdAt
                      : prev.createdAt,
                );
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[DmGroupChatService] Group messages sync note: $e');
    }

    for (final rowMap in fetchedGroupRows) {
      final msg = ChatMessage.fromMap(rowMap);
      final gId = (msg.groupId ?? '').trim();
      if (gId.isEmpty) continue;
      if (_isKnownDeletedForEveryone(msg)) continue;
      if (_isGroupMessageHiddenForCurrentUser(
        msg,
        groupId: gId,
        rawRow: rowMap,
        myAliases: myAliases,
      )) {
        continue;
      }
      if (isGroupMessageUnreadForUser(
        msg,
        userId: effectiveUid,
        myAliases: myAliases,
        latestMySentInGroupUtc: latestMySentUtcByGroup[gId],
      )) {
        unreadMessageKeysByGroup
            .putIfAbsent(gId, () => <String>{})
            .add(_groupMsgDedupeKey(msg));
      }
    }

    _groupsCache.removeWhere((k, g) => !_isAllowedCustomGroup(g));
    for (final entry in _groupsCache.entries.toList()) {
      final gId = entry.key;
      var grp = entry.value;

      final groupMsgsMap = dedupedMsgsByGroup[gId];
      ChatMessage? latestForPreview;
      if (groupMsgsMap != null && groupMsgsMap.isNotEmpty) {
        final sortedServerMsgs = groupMsgsMap.values.toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
        for (int i = sortedServerMsgs.length - 1; i >= 0; i--) {
          final candidate = sortedServerMsgs[i];
          if (candidate.isSilentGroupSync) continue;
          if (_isKnownDeletedForEveryone(candidate)) {
            latestForPreview = candidate.isDeletedForEveryone
                ? candidate
                : candidate.copyWith(isDeletedForEveryone: true);
            break;
          }
          if (buildVisibleMessagePreview(candidate).trim().isNotEmpty) {
            latestForPreview = candidate;
            break;
          }
        }
      }

      // Also check locally cached visible messages ONLY when this group had zero
      // message rows in the global fetch window (never resurrect deleted/hidden
      // ghost messages when server rows for this group were already inspected).
      if (latestForPreview == null && !groupsSeenOnServer.contains(gId)) {
        var cachedMsgs = getCachedGroupMessages(gId);
        if (cachedMsgs.isEmpty) {
          cachedMsgs = await _loadCachedGroupMessagesFromPrefs(gId);
          if (cachedMsgs.isNotEmpty) {
            _groupMessagesCache[gId] = List<ChatMessage>.unmodifiable(cachedMsgs);
          }
        }
        final sortedCached = List<ChatMessage>.from(cachedMsgs)
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
        for (int i = sortedCached.length - 1; i >= 0; i--) {
          final cm = sortedCached[i];
          if (cm.isSilentGroupSync) continue;
          if (_isGroupMessageHiddenForCurrentUser(
            cm,
            groupId: gId,
            myAliases: myAliases,
          )) {
            continue;
          }
          if (_isKnownDeletedForEveryone(cm)) {
            latestForPreview = cm.isDeletedForEveryone
                ? cm
                : cm.copyWith(isDeletedForEveryone: true);
            break;
          }
          if (buildVisibleMessagePreview(cm).trim().isNotEmpty) {
            latestForPreview = cm;
            break;
          }
        }
      }

      // Compute this user's group preview & timestamp strictly from the latest
      // visible message (showing "Message deleted" if the newest message was
      // deleted for everyone, or falling back to creation time if empty).
      if (latestForPreview != null) {
        final preview = buildVisibleMessagePreview(latestForPreview);
        String senderLabel = '';
        if (!latestForPreview.isSystemMessage &&
            !latestForPreview.isDeletedForEveryone) {
          final memberMatch = grp.findMember(latestForPreview.senderId);
          senderLabel = (latestForPreview.senderName ?? '').trim().isNotEmpty
              ? latestForPreview.senderName!.trim()
              : (memberMatch?.displayName.trim() ?? '');
        }
        grp = grp.copyWith(
          lastMessage: preview,
          lastMessageType: latestForPreview.isDeletedForEveryone
              ? 'deleted'
              : latestForPreview.messageType,
          lastMessageSenderName: senderLabel,
          lastMessageTime: latestForPreview.createdAt,
        );
      } else {
        // No visible messages exist for this user -> never show synthetic or stale text;
        // fall back cleanly to the group's true creation time.
        grp = grp.copyWith(
          lastMessage: '',
          lastMessageType: 'text',
          lastMessageSenderName: '',
          lastMessageTime: grp.createdAt,
        );
      }

      final isMember = grp.isUserMember(effectiveUid, myAliases);
      final isCleared = isGroupHiddenAfterClearSync(grp);
      final unreadForGrp = (isMember && !isCleared)
          ? (unreadMessageKeysByGroup[grp.id]?.length ?? 0)
          : 0;
      _groupsCache[gId] = grp.copyWith(unreadCount: unreadForGrp);
    }

    final customGroups = _groupsCache.values
        .where((g) =>
            _isAllowedCustomGroup(g) &&
            g.isUserMember(effectiveUid, myAliases) &&
            !isGroupHiddenAfterClearSync(g))
        .toList()
      ..sort((a, b) => b.lastMessageTime.compareTo(a.lastMessageTime));

    final hydratedGroups = <DmGroupChat>[];
    for (final grp in customGroups) {
      final hydrated = await hydrateGroupMembersFromUsersTable(
        grp,
        saveToPrefs: false,
        notify: false,
      );
      hydratedGroups.add(hydrated);
    }

    await _saveGroupsRegistryToPrefs();
    _lastFetchAllGroupsUtc = DateTime.now().toUtc();
    return hydratedGroups;
  }

  bool isGroupMessageUnreadForUser(
    ChatMessage msg, {
    required String userId,
    required Set<String> myAliases,
    DateTime? latestMySentInGroupUtc,
  }) {
    if (msg.isSilentGroupSync || msg.isDeletedForEveryone || !msg.isGroupMessage) {
      return false;
    }
    final gId = (msg.groupId ?? '').trim();
    if (gId.isEmpty || gId.startsWith('team_') || _deletedGroupIds.contains(gId)) {
      return false;
    }
    if (_isGroupMessageHiddenForCurrentUser(
      msg,
      groupId: gId,
      myAliases: myAliases,
    )) {
      return false;
    }

    DmGroupChat? group = _groupsCache[gId];
    if (group == null &&
        msg.groupSyncPayload != null &&
        msg.groupSyncPayload!.isNotEmpty) {
      try {
        if (msg.groupSyncPayload!['is_deleted'] == true) return false;
        final parsedGrp = DmGroupChat.fromMap(msg.groupSyncPayload!);
        if (_isAllowedCustomGroup(parsedGrp)) {
          _groupsCache[parsedGrp.id] = parsedGrp;
          group = parsedGrp;
        }
      } catch (_) {}
    }
    if (group == null ||
        !_isAllowedCustomGroup(group) ||
        !group.isUserMember(userId, myAliases)) {
      return false;
    }

    final senderLower = msg.senderId.trim().toLowerCase();
    if (senderLower.isEmpty ||
        myAliases.any((a) => a.toLowerCase() == senderLower)) {
      return false;
    }

    final receiverLower = msg.receiverId.trim().toLowerCase();
    final isReceiverMeOrGroup = receiverLower == group.groupUuid.toLowerCase() ||
        myAliases.any((a) => a.toLowerCase() == receiverLower);
    if (!isReceiverMeOrGroup) return false;

    if (msg.isSeen) return false;

    final dedupeKey = _groupMsgDedupeKey(msg);
    if (_readGroupMessageKeys[gId]?.contains(dedupeKey) == true) {
      return false;
    }

    final msgUtc = msg.createdAt.toUtc();
    final lastReadUtc = _groupLastReadUtc[gId];
    if (lastReadUtc != null &&
        !msgUtc.isAfter(lastReadUtc.add(const Duration(seconds: 1)))) {
      return false;
    }
    if (latestMySentInGroupUtc != null &&
        !msgUtc.isAfter(
            latestMySentInGroupUtc.add(const Duration(seconds: 1)))) {
      return false;
    }
    return true;
  }

  int getTotalUnreadGroupMessagesCountSync([
    String? userId,
    Set<String>? myAliases,
  ]) {
    int total = 0;
    for (final g in _groupsCache.values) {
      if (!_isAllowedCustomGroup(g)) continue;
      if (isGroupHiddenAfterClearSync(g)) continue;
      if (userId != null &&
          userId.trim().isNotEmpty &&
          !g.isUserMember(userId, myAliases)) {
        continue;
      }
      if (g.unreadCount > 0) {
        total += g.unreadCount;
      }
    }
    return total;
  }

  void syncGroupUnreadCountsFromMap(
    Map<String, Set<String>> unreadMessageKeysByGroup, {
    required String activeMemberUid,
    required Set<String> myAliases,
  }) {
    bool changed = false;
    for (final entry in _groupsCache.entries.toList()) {
      final grp = entry.value;
      if (!_isAllowedCustomGroup(grp)) continue;
      final isMember = grp.isUserMember(activeMemberUid, myAliases);
      final nextUnread = isMember
          ? (unreadMessageKeysByGroup[grp.id]?.length ?? 0)
          : 0;
      if (grp.unreadCount != nextUnread) {
        _groupsCache[entry.key] = grp.copyWith(unreadCount: nextUnread);
        changed = true;
      }
    }
    if (changed) {
      unawaited(_saveGroupsRegistryToPrefs());
      _notifyGroupChanged();
    }
  }

  Future<void> markGroupAsRead({
    required String groupId,
    required String currentUserId,
  }) async {
    final cleanGroupId = groupId.trim();
    if (cleanGroupId.isEmpty) return;

    final nowUtc = DateTime.now().toUtc();
    _groupLastReadUtc[cleanGroupId] = nowUtc;

    final cachedMsgs = getCachedGroupMessages(cleanGroupId);
    final keySet = _readGroupMessageKeys.putIfAbsent(
      cleanGroupId,
      () => <String>{},
    );
    for (final m in cachedMsgs) {
      keySet.add(_groupMsgDedupeKey(m));
    }

    final existingGroup = _groupsCache[cleanGroupId];
    if (existingGroup != null) {
      final prevUnread = existingGroup.unreadCount;
      if (prevUnread > 0) {
        _groupsCache[cleanGroupId] = existingGroup.copyWith(unreadCount: 0);
        final nextGroupUnread = getTotalUnreadGroupMessagesCountSync();
        DirectMessageService.syncUnreadCounts(groupUnread: nextGroupUnread);
      }
    }

    unawaited(_saveGroupsRegistryToPrefs());
    _notifyGroupChanged();

    try {
      final myAliases = await _dmService.getUserAliases(currentUserId);
      final myCanonical = await _dmService.resolveToTableId(currentUserId);
      if (myCanonical.isNotEmpty) {
        myAliases.add(myCanonical);
        myAliases.add(myCanonical.toLowerCase());
      }
      final receiverUuids = myAliases
          .where((a) => TeamService.isValidUuid(a))
          .map((a) => a.toLowerCase())
          .toSet();
      if (existingGroup != null) {
        receiverUuids.add(existingGroup.groupUuid.toLowerCase());
      }

      if (receiverUuids.isNotEmpty) {
        final orParts = receiverUuids.map((u) => 'receiver_id.eq.$u').join(',');
        final unreadIdsToMark = <String>[];
        try {
          final rows = await _client
              .from('direct_messages')
              .select()
              .or(orParts)
              .eq('is_read', false)
              .limit(120);
          for (final r in (rows as List)) {
            if (r is! Map) continue;
            final map = Map<String, dynamic>.from(r);
            final parsed = ChatMessage.fromMap(map);
            final rowId = (map['id'] ?? '').toString().trim();
            if (rowId.isEmpty) continue;
            if (parsed.isSilentGroupSync ||
                (parsed.groupId ?? '').trim() == cleanGroupId ||
                (existingGroup != null &&
                    parsed.receiverId.trim().toLowerCase() ==
                        existingGroup.groupUuid.toLowerCase())) {
              unreadIdsToMark.add(rowId);
              keySet.add(_groupMsgDedupeKey(parsed));
            }
          }
        } catch (_) {}

        if (unreadIdsToMark.isNotEmpty) {
          for (final tableName in [
            'direct_messages',
            if (_hasLegacyMessagesTable == true) 'messages',
          ]) {
            try {
              await _client
                  .from(tableName)
                  .update({'is_read': true})
                  .inFilter('id', unreadIdsToMark);
            } catch (_) {}
          }
        }
      }
      await _dmService.refreshUnreadCount(currentUserId, true);
    } catch (e) {
      debugPrint('[DmGroupChatService] markGroupAsRead note: $e');
    }
  }

  /// Queries `public.users` by member IDs (and UUID forms) and updates each group
  /// member's `displayName`, `username`, and `avatarUrl` with their actual profile
  /// row from the `users` table (`full_name` / `name` / `username` / email prefix),
  /// ensuring fallback strings like `Gamer_1428` or `Gamer_6512` are replaced with real names.
  Future<DmGroupChat> hydrateGroupMembersFromUsersTable(
    DmGroupChat group, {
    bool saveToPrefs = true,
    bool notify = true,
  }) async {
    if (group.members.isEmpty) return group;

    final rawIds = <String>{};
    final uuidIds = <String>{};
    for (final m in group.members) {
      final clean = m.userId.trim();
      if (clean.isEmpty) continue;
      rawIds.add(clean);
      final asUuid = SupabaseService.toUuid(clean).toLowerCase();
      if (asUuid.isNotEmpty) uuidIds.add(asUuid);
    }
    if (rawIds.isEmpty && uuidIds.isEmpty) return group;

    final Map<String, Map<String, dynamic>> rowByKey = {};

    void indexUserRow(Map<String, dynamic> map) {
      final idVal = (map['id'] ?? '').toString().trim();
      final uidVal = (map['uid'] ?? map['user_id'] ?? '').toString().trim();
      final unameVal = (map['username'] ?? '').toString().trim();
      if (uidVal.startsWith('dm_group_') || unameVal.startsWith('dmgrp_')) {
        return;
      }
      if (idVal.isNotEmpty) {
        rowByKey[idVal.toLowerCase()] = map;
        rowByKey[SupabaseService.toUuid(idVal).toLowerCase()] = map;
      }
      if (uidVal.isNotEmpty) {
        rowByKey[uidVal.toLowerCase()] = map;
        rowByKey[SupabaseService.toUuid(uidVal).toLowerCase()] = map;
      }
    }

    try {
      final filterParts = <String>[];
      for (final u in uuidIds.take(30)) {
        filterParts.add('id.eq.$u');
      }
      for (final r in rawIds.take(30)) {
        if (!r.contains(',') && !r.contains(' ')) {
          filterParts.add('uid.eq.$r');
        }
      }
      if (filterParts.isNotEmpty) {
        final rows = await _client
            .from('users')
            .select()
            .or(filterParts.join(','))
            .limit(60);
        for (final r in (rows as List)) {
          if (r is Map) {
            indexUserRow(Map<String, dynamic>.from(r));
          }
        }
      }
    } catch (e) {
      debugPrint('[DmGroupChatService] hydrateGroupMembers query note: $e');
    }

    // Fallback: if some members still don't have a matched row, try simple `.inFilter('id', ...)`
    if (rowByKey.isEmpty && uuidIds.isNotEmpty) {
      try {
        final rows = await _client
            .from('users')
            .select()
            .inFilter('id', uuidIds.toList())
            .limit(60);
        for (final r in (rows as List)) {
          if (r is Map) {
            indexUserRow(Map<String, dynamic>.from(r));
          }
        }
      } catch (_) {}
    }

    bool anyChanged = false;
    final currentGamer = GamerAuthService().currentGamer;
    final myAuthUid = _client.auth.currentUser?.id ?? '';

    final updatedMembers = group.members.map((member) {
      final cleanId = member.userId.trim();
      final uKey = SupabaseService.toUuid(cleanId).toLowerCase();
      final row = rowByKey[cleanId.toLowerCase()] ?? rowByKey[uKey];

      String? rowFullName;
      String? rowName;
      String? rowDisplayName;
      String? rowUsername;
      String? rowEmail;
      String rowAvatar = '';

      if (row != null) {
        rowFullName = (row['full_name'] ?? row['fullName'])?.toString();
        rowName = (row['name'])?.toString();
        rowDisplayName =
            (row['display_name'] ?? row['displayName'])?.toString();
        rowUsername = (row['username'])?.toString();
        rowEmail = (row['email'])?.toString();
        rowAvatar = DirectMessageService.extractAvatarFromMap(row);
      } else if (currentGamer != null &&
          (cleanId.toLowerCase() == currentGamer.uid.toLowerCase() ||
              cleanId.toLowerCase() == myAuthUid.toLowerCase() ||
              uKey ==
                  SupabaseService.toUuid(currentGamer.uid).toLowerCase())) {
        rowDisplayName = currentGamer.displayName;
        rowUsername = currentGamer.username;
        rowEmail = currentGamer.email;
        rowAvatar = DirectMessageService.normalizeAvatarUrl(
          currentGamer.photoUrl,
        );
      }

      final bestUsername = (rowUsername != null &&
              rowUsername.trim().isNotEmpty &&
              !rowUsername.trim().startsWith('dmgrp_'))
          ? rowUsername.trim()
          : member.username.trim();

      final resolvedName = DmGroupMember.resolveMemberDisplayName(
        fullName: rowFullName,
        name: rowName,
        displayName: (rowDisplayName != null &&
                rowDisplayName.trim().isNotEmpty &&
                !DmGroupMember.isGeneratedGamerFallback(rowDisplayName))
            ? rowDisplayName
            : member.displayName,
        username: bestUsername,
        email: rowEmail,
        fallback: member.displayName,
      );

      final bestAvatar =
          rowAvatar.isNotEmpty ? rowAvatar : member.avatarUrl;

      if (resolvedName != member.displayName ||
          bestUsername != member.username ||
          bestAvatar != member.avatarUrl) {
        anyChanged = true;
        if (uKey.isNotEmpty) {
          _senderProfileCache[uKey] = {
            'name': resolvedName,
            'avatar': bestAvatar,
          };
        }
        return member.copyWith(
          displayName: resolvedName,
          username: bestUsername,
          avatarUrl: bestAvatar,
        );
      }
      return member;
    }).toList();

    if (!anyChanged) return group;

    final updatedGroup = group.copyWith(members: updatedMembers);
    _groupsCache[group.id] = updatedGroup;
    if (saveToPrefs) {
      unawaited(_saveGroupsRegistryToPrefs());
    }
    if (notify) {
      _notifyGroupChanged();
    }
    return updatedGroup;
  }

  /// Creates a new custom DM group and invites/adds the selected friends.
  Future<DmGroupChat> createCustomGroup({
    required String name,
    String description = '',
    String gameTag = 'SQUAD',
    String avatarUrl = 'preset:controller',
    required List<GamerUser> initialFriends,
  }) async {
    final currentGamer = GamerAuthService().currentGamer;
    final authUid = _client.auth.currentUser?.id ?? '';
    final creatorId = (currentGamer?.uid.trim().isNotEmpty == true)
        ? currentGamer!.uid.trim()
        : authUid;
    final canonicalCreatorId = await _dmService.resolveToTableId(creatorId);
    final effectiveCreatorId =
        canonicalCreatorId.isNotEmpty ? canonicalCreatorId : creatorId;

    final creatorName = (currentGamer != null &&
            currentGamer.displayName.trim().isNotEmpty)
        ? currentGamer.displayName.trim()
        : ((currentGamer?.username.trim().isNotEmpty == true)
            ? currentGamer!.username.trim()
            : 'Leader');
    final creatorAvatar = DirectMessageService.normalizeAvatarUrl(
      currentGamer?.photoUrl,
    );

    final now = DateTime.now();
    final shortId = effectiveCreatorId.length >= 6
        ? effectiveCreatorId.substring(0, 6)
        : effectiveCreatorId;
    final groupId = 'grp_${now.millisecondsSinceEpoch}_$shortId';

    final members = <DmGroupMember>[
      DmGroupMember(
        userId: effectiveCreatorId,
        displayName: DmGroupMember.resolveMemberDisplayName(
          displayName: creatorName,
          username: currentGamer?.username,
          email: currentGamer?.email,
          fallback: 'Admin',
        ),
        username: currentGamer?.username ?? '',
        avatarUrl: creatorAvatar,
        role: 'creator',
        isOfficialTeamRoster: false,
        joinedAt: now,
      ),
    ];

    final seenUuids = <String>{
      SupabaseService.toUuid(effectiveCreatorId).toLowerCase(),
    };

    for (final friend in initialFriends) {
      final fUid = friend.uid.trim();
      if (fUid.isEmpty) continue;
      final uKey = SupabaseService.toUuid(fUid).toLowerCase();
      if (!seenUuids.add(uKey)) continue;
      final resolvedFriendName = DmGroupMember.resolveMemberDisplayName(
        displayName: friend.displayName,
        username: friend.username,
        email: friend.email,
        fallback: 'Gamer',
      );
      members.add(
        DmGroupMember(
          userId: fUid,
          displayName: resolvedFriendName,
          username: friend.username,
          avatarUrl: DirectMessageService.normalizeAvatarUrl(friend.photoUrl),
          role: 'friend',
          isOfficialTeamRoster: false,
          joinedAt: now,
        ),
      );
    }

    final newGroup = DmGroupChat(
      id: groupId,
      name: name.trim(),
      description: description.trim(),
      avatarUrl: DirectMessageService.normalizeAvatarUrl(avatarUrl),
      gameTag: gameTag.trim().isNotEmpty ? gameTag.trim().toUpperCase() : 'SQUAD',
      isTeamGroup: false,
      creatorId: effectiveCreatorId,
      members: members,
      pendingRequests: const [],
      lastMessage: '',
      lastMessageType: 'text',
      lastMessageSenderName: '',
      lastMessageTime: now,
      createdAt: now,
    );

    _groupsCache[groupId] = newGroup;
    await _saveGroupsRegistryToPrefs();
    _notifyGroupChanged();

    unawaited(
      _broadcastGroupSyncPacket(
        group: newGroup,
        senderId: effectiveCreatorId,
        extraTargetUserIds: members.map((m) => m.userId).toList(),
        systemAnnouncementText:
            '🎉 $creatorName created the group "${newGroup.name}"',
      ),
    );

    return newGroup;
  }

  /// Adds friends/users directly into a group (works for BOTH user-created custom groups
  /// AND team-based groups, allowing more than 4 members so friends outside the main
  /// 4-player match roster can participate!).
  Future<Set<String>> _resolveActorAliases(String rawUid) async {
    final myAuthUid = _client.auth.currentUser?.id ?? '';
    final myGamerUid = GamerAuthService().currentGamer?.uid ?? '';
    final effectiveUid = rawUid.trim().isNotEmpty
        ? rawUid.trim()
        : (myGamerUid.isNotEmpty ? myGamerUid : myAuthUid);
    final Set<String> aliases = <String>{
      if (effectiveUid.isNotEmpty) effectiveUid,
      if (myAuthUid.isNotEmpty) myAuthUid,
      if (myGamerUid.isNotEmpty) myGamerUid,
    };
    try {
      if (effectiveUid.isNotEmpty) {
        final resolved = await _dmService.getUserAliases(effectiveUid);
        aliases.addAll(resolved);
      }
    } catch (_) {}
    return aliases;
  }

  Future<DmGroupChat?> addMembersToGroup({
    required String groupId,
    required List<GamerUser> usersToAdd,
    required String addedByUserId,
  }) async {
    final existing = _groupsCache[groupId];
    if (existing == null || usersToAdd.isEmpty) return existing;

    final actorAliases = await _resolveActorAliases(addedByUserId);
    if (!existing.isGroupAdminOrCreator(addedByUserId, actorAliases)) {
      debugPrint(
        '[DmGroupChatService] addMembersToGroup blocked: user $addedByUserId is not group creator/admin of $groupId',
      );
      return existing;
    }

    final now = DateTime.now();
    final updatedMembers = List<DmGroupMember>.from(existing.members);
    final updatedPending =
        List<DmGroupJoinRequest>.from(existing.pendingRequests);
    final updatedLeft = List<String>.from(existing.leftUserIds);

    final addedNames = <String>[];
    final addedIds = <String>[];

    for (final u in usersToAdd) {
      final fUid = u.uid.trim();
      if (fUid.isEmpty) continue;
      final uKey = SupabaseService.toUuid(fUid).toLowerCase();

      updatedLeft.removeWhere(
        (id) => SupabaseService.toUuid(id).toLowerCase() == uKey,
      );
      updatedPending.removeWhere(
        (r) => SupabaseService.toUuid(r.userId).toLowerCase() == uKey,
      );

      final alreadyMember = updatedMembers.any(
        (m) => SupabaseService.toUuid(m.userId).toLowerCase() == uKey,
      );
      if (alreadyMember) continue;

      final cleanName = DmGroupMember.resolveMemberDisplayName(
        displayName: u.displayName,
        username: u.username,
        email: u.email,
        fallback: 'Gamer',
      );

      updatedMembers.add(
        DmGroupMember(
          userId: fUid,
          displayName: cleanName,
          username: u.username,
          avatarUrl: DirectMessageService.normalizeAvatarUrl(u.photoUrl),
          role: 'friend',
          isOfficialTeamRoster: false,
          joinedAt: now,
        ),
      );
      addedNames.add(cleanName);
      addedIds.add(fUid);
    }

    if (addedIds.isEmpty) return existing;

    final announcement =
        'Added ${addedNames.join(', ')} to the group chat';
    final updatedGroup = existing.copyWith(
      members: updatedMembers,
      pendingRequests: updatedPending,
      leftUserIds: updatedLeft,
    );

    _groupsCache[groupId] = updatedGroup;
    await _saveGroupsRegistryToPrefs();
    _notifyGroupChanged();

    unawaited(
      _broadcastGroupSyncPacket(
        group: updatedGroup,
        senderId: addedByUserId,
        extraTargetUserIds: addedIds,
        systemAnnouncementText: announcement,
      ),
    );

    return updatedGroup;
  }

  /// Allows a non-team friend or user outside a group to send a join request.
  Future<DmGroupChat?> requestToJoinGroup({
    required DmGroupChat group,
    required String userId,
    String? userName,
    String? userAvatar,
    String message = '',
  }) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return null;

    final currentGamer = GamerAuthService().currentGamer;
    final resolvedName = (userName != null && userName.trim().isNotEmpty)
        ? userName.trim()
        : ((currentGamer != null &&
                currentGamer.displayName.trim().isNotEmpty)
            ? currentGamer.displayName.trim()
            : (currentGamer?.username ?? 'Gamer'));
    final resolvedAvatar = DirectMessageService.normalizeAvatarUrl(
      userAvatar ?? currentGamer?.photoUrl,
    );

    final baseGroup = _groupsCache[group.id] ?? group;
    if (baseGroup.isUserMember(cleanUid)) return baseGroup;

    final uKey = SupabaseService.toUuid(cleanUid).toLowerCase();
    final updatedPending =
        List<DmGroupJoinRequest>.from(baseGroup.pendingRequests);
    final alreadyRequested = updatedPending.any(
      (r) => SupabaseService.toUuid(r.userId).toLowerCase() == uKey,
    );
    if (!alreadyRequested) {
      updatedPending.add(
        DmGroupJoinRequest(
          userId: cleanUid,
          displayName: DmGroupMember.resolveMemberDisplayName(
            displayName: resolvedName,
            username: currentGamer?.username,
            email: currentGamer?.email,
            fallback: 'Gamer',
          ),
          username: currentGamer?.username ?? '',
          avatarUrl: resolvedAvatar,
          message: message.trim().isNotEmpty
              ? message.trim()
              : 'Requested to join ${baseGroup.name}',
          requestedAt: DateTime.now(),
        ),
      );
    }

    final updatedGroup = baseGroup.copyWith(pendingRequests: updatedPending);
    _groupsCache[group.id] = updatedGroup;
    await _saveGroupsRegistryToPrefs();
    _notifyGroupChanged();

    unawaited(
      _broadcastGroupSyncPacket(
        group: updatedGroup,
        senderId: cleanUid,
        extraTargetUserIds: [
          baseGroup.creatorId,
          ...baseGroup.members.map((m) => m.userId),
        ],
      ),
    );

    return updatedGroup;
  }

  /// Approves a pending join request from a friend/user, adding them as an active group member
  /// (even if the group is a Team Group that already has 4 official match roster members!).
  Future<DmGroupChat?> approveJoinRequest({
    required String groupId,
    required String requesterId,
    required String approverId,
  }) async {
    final existing = _groupsCache[groupId];
    if (existing == null) return null;

    final approverAliases = await _resolveActorAliases(approverId);
    if (!existing.isGroupAdminOrCreator(approverId, approverAliases)) {
      debugPrint(
        '[DmGroupChatService] approveJoinRequest blocked: user $approverId is not group creator/admin of $groupId',
      );
      return null;
    }

    final reqKey = SupabaseService.toUuid(requesterId).toLowerCase();
    DmGroupJoinRequest? matchedReq;
    final remainingPending = <DmGroupJoinRequest>[];

    for (final req in existing.pendingRequests) {
      if (SupabaseService.toUuid(req.userId).toLowerCase() == reqKey) {
        matchedReq = req;
      } else {
        remainingPending.add(req);
      }
    }

    final updatedMembers = List<DmGroupMember>.from(existing.members);
    final updatedLeft = List<String>.from(existing.leftUserIds)
      ..removeWhere((id) => SupabaseService.toUuid(id).toLowerCase() == reqKey);

    final alreadyInMembers = updatedMembers.any(
      (m) => SupabaseService.toUuid(m.userId).toLowerCase() == reqKey,
    );

    final displayName = matchedReq?.displayName ?? 'Gamer';
    final now = DateTime.now();

    if (!alreadyInMembers) {
      updatedMembers.add(
        DmGroupMember(
          userId: matchedReq?.userId ?? requesterId,
          displayName: displayName,
          username: matchedReq?.username ?? '',
          avatarUrl: matchedReq?.avatarUrl ?? '',
          role: 'friend',
          isOfficialTeamRoster: false,
          joinedAt: now,
        ),
      );
    }

    final announcement =
        '$displayName joined the group chat';
    final updatedGroup = existing.copyWith(
      members: updatedMembers,
      pendingRequests: remainingPending,
      leftUserIds: updatedLeft,
    );

    _groupsCache[groupId] = updatedGroup;
    await _saveGroupsRegistryToPrefs();
    _notifyGroupChanged();

    unawaited(
      _broadcastGroupSyncPacket(
        group: updatedGroup,
        senderId: approverId,
        extraTargetUserIds: [requesterId],
        systemAnnouncementText: announcement,
      ),
    );

    return updatedGroup;
  }

  /// Rejects a pending join request.
  Future<DmGroupChat?> rejectJoinRequest({
    required String groupId,
    required String requesterId,
    required String actorId,
  }) async {
    final existing = _groupsCache[groupId];
    if (existing == null) return null;

    final actorAliases = await _resolveActorAliases(actorId);
    if (!existing.isGroupAdminOrCreator(actorId, actorAliases)) {
      debugPrint(
        '[DmGroupChatService] rejectJoinRequest blocked: user $actorId is not group creator/admin of $groupId',
      );
      return null;
    }

    final reqKey = SupabaseService.toUuid(requesterId).toLowerCase();
    final remainingPending = existing.pendingRequests
        .where((r) => SupabaseService.toUuid(r.userId).toLowerCase() != reqKey)
        .toList();

    final updatedGroup = existing.copyWith(pendingRequests: remainingPending);
    _groupsCache[groupId] = updatedGroup;
    await _saveGroupsRegistryToPrefs();
    _notifyGroupChanged();

    unawaited(
      _broadcastGroupSyncPacket(
        group: updatedGroup,
        senderId: actorId,
      ),
    );

    return updatedGroup;
  }

  /// Removes a member from the group or allows a user to leave the group.
  Future<DmGroupChat?> removeOrLeaveMember({
    required String groupId,
    required String targetUserId,
    required String actorUserId,
    bool isLeavingSelf = false,
  }) async {
    final existing = _groupsCache[groupId];
    if (existing == null) return null;

    if (!isLeavingSelf) {
      final actorAliases = await _resolveActorAliases(actorUserId);
      if (!existing.isGroupAdminOrCreator(actorUserId, actorAliases)) {
        debugPrint(
          '[DmGroupChatService] removeOrLeaveMember blocked: user $actorUserId is not group creator/admin of $groupId',
        );
        return null;
      }
    }

    final targetKey = SupabaseService.toUuid(targetUserId).toLowerCase();
    DmGroupMember? removedMember;
    final remainingMembers = <DmGroupMember>[];

    for (final m in existing.members) {
      if (SupabaseService.toUuid(m.userId).toLowerCase() == targetKey) {
        removedMember = m;
      } else {
        remainingMembers.add(m);
      }
    }

    final updatedLeft = List<String>.from(existing.leftUserIds);
    if (!updatedLeft
        .any((id) => SupabaseService.toUuid(id).toLowerCase() == targetKey)) {
      updatedLeft.add(targetUserId);
    }

    // Keep existing local lastMessage & lastMessageTime unchanged because the sync
    // packet below is silent (not a visible message inside the chat).
    final updatedGroup = existing.copyWith(
      members: remainingMembers,
      leftUserIds: updatedLeft,
    );

    _groupsCache[groupId] = updatedGroup;
    await _saveGroupsRegistryToPrefs();
    _notifyGroupChanged();

    unawaited(
      _broadcastGroupSyncPacket(
        group: updatedGroup,
        senderId: actorUserId,
        extraTargetUserIds: [targetUserId],
      ),
    );

    return updatedGroup;
  }

  /// Clears/hides a group chat strictly for the current user's account (`auth.uid()`).
  /// NEVER deletes the group, NEVER removes the user from the group, NEVER deletes shared
  /// database rows for other members, and allows future incoming group messages to reappear.
  Future<bool> clearGroupChatForMe({
    required String groupId,
    required String currentUserId,
  }) async {
    final cleanId = groupId.trim();
    if (cleanId.isEmpty) return false;

    final myAuthUid = _client.auth.currentUser?.id ?? '';
    final myGamerUid = GamerAuthService().currentGamer?.uid ?? '';
    final effectiveUid = currentUserId.trim().isNotEmpty
        ? currentUserId.trim()
        : (myGamerUid.isNotEmpty ? myGamerUid : myAuthUid);

    final existing = _groupsCache[cleanId];
    final gUuid =
        existing?.groupUuid ?? SupabaseService.toUuid('dm_group_$cleanId');

    DateTime latestKnownUtc = DateTime.now().toUtc();
    if (existing != null && existing.lastMessageTime.toUtc().isAfter(latestKnownUtc)) {
      latestKnownUtc = existing.lastMessageTime.toUtc();
    }
    for (final m in getCachedGroupMessages(cleanId)) {
      final dt = m.createdAt.toUtc();
      if (dt.isAfter(latestKnownUtc)) {
        latestKnownUtc = dt;
      }
    }

    // Persist per-user cutoff in SharedPreferences + auth metadata + user_conversation_state
    await _dmService.clearGenericConversationForMe(
      conversationKey: groupConversationKey(cleanId),
      partnerId: gUuid,
      userId: effectiveUid,
      beforeUtc: latestKnownUtc,
    );

    final effectiveCutoff =
        _dmService.getCachedGenericClearedBefore(groupConversationKey(cleanId)) ??
            latestKnownUtc.add(const Duration(seconds: 2));

    // Also update direct_messages.deleted_for (and group_messages if present) strictly for auth.uid()
    if (myAuthUid.isNotEmpty) {
      unawaited(() async {
        try {
          await _client.rpc(
            'clear_group_conversation_for_me',
            params: {
              'p_group_id': cleanId,
              'p_group_uuid': TeamService.isValidUuid(gUuid) ? gUuid : null,
              'p_before': effectiveCutoff.toIso8601String(),
            },
          );
        } catch (e) {
          debugPrint('[DmGroupChatService] clear_group_conversation_for_me note: $e');
        }
      }());
    }

    // Clear only this user's local message cache & unread state — keep group membership intact!
    _groupMessagesCache[cleanId] = const <ChatMessage>[];
    _emitToActiveGroupControllers(cleanId, const <ChatMessage>[]);

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('$_groupMessagesKeyPrefix$cleanId');
    } catch (_) {}

    _groupLastReadUtc[cleanId] = effectiveCutoff;
    if (existing != null) {
      _groupsCache[cleanId] = existing.copyWith(
        lastMessage: '',
        lastMessageSenderName: '',
        lastMessageTime: latestKnownUtc,
        unreadCount: 0,
      );
    }

    final nextGroupUnread = getTotalUnreadGroupMessagesCountSync();
    DirectMessageService.syncUnreadCounts(groupUnread: nextGroupUnread);
    await _saveGroupsRegistryToPrefs();
    _notifyGroupChanged();
    return true;
  }

  /// Hides a single group message strictly for the current user (`auth.uid()`).
  /// Never hard-deletes the row from Supabase so other group members keep seeing it.
  Future<void> hideGroupMessageForMe({
    required String groupId,
    required String messageId,
    String? secondaryMessageId,
    required String currentUserId,
  }) async {
    final cleanGroupId = groupId.trim();
    final cleanMsgId = messageId.trim();
    final cleanSecondaryId = (secondaryMessageId ?? '').trim();
    if (cleanGroupId.isEmpty || (cleanMsgId.isEmpty && cleanSecondaryId.isEmpty)) {
      return;
    }

    final myAuthUid = _client.auth.currentUser?.id ?? '';
    final myGamerUid = GamerAuthService().currentGamer?.uid ?? '';
    final effectiveUid = currentUserId.trim().isNotEmpty
        ? currentUserId.trim()
        : (myGamerUid.isNotEmpty ? myGamerUid : myAuthUid);

    final convKey = groupConversationKey(cleanGroupId);
    if (cleanMsgId.isNotEmpty) {
      await _dmService.hideGenericMessageForMe(
        conversationKey: convKey,
        messageId: cleanMsgId,
        userId: effectiveUid,
      );
    }
    if (cleanSecondaryId.isNotEmpty &&
        cleanSecondaryId.toLowerCase() != cleanMsgId.toLowerCase()) {
      await _dmService.hideGenericMessageForMe(
        conversationKey: convKey,
        messageId: cleanSecondaryId,
        userId: effectiveUid,
      );
    }

    // Best-effort DB-level deleted_for append strictly for auth.uid() when messageId is a UUID
    if (myAuthUid.isNotEmpty && TeamService.isValidUuid(cleanMsgId)) {
      unawaited(() async {
        try {
          await _client.rpc(
            'mark_dm_deleted_for_me',
            params: {'p_message_id': cleanMsgId},
          );
        } catch (e) {
          debugPrint('[DmGroupChatService] mark_dm_deleted_for_me (group) note: $e');
        }
      }());
    }

    // Immediately remove from this user's local cache & active stream
    final lowerTargets = <String>{
      if (cleanMsgId.isNotEmpty) cleanMsgId.toLowerCase(),
      if (cleanSecondaryId.isNotEmpty) cleanSecondaryId.toLowerCase(),
    };
    final currentList = getCachedGroupMessages(cleanGroupId);
    final nextList = currentList.where((m) {
      final idLow = m.id.trim().toLowerCase();
      final grpMsgIdLow = (m.groupMessageId ?? '').trim().toLowerCase();
      return !lowerTargets.contains(idLow) && !lowerTargets.contains(grpMsgIdLow);
    }).toList();

    _groupMessagesCache[cleanGroupId] = List<ChatMessage>.unmodifiable(nextList);
    unawaited(_saveCachedGroupMessagesToPrefs(cleanGroupId, nextList));
    _emitToActiveGroupControllers(cleanGroupId, nextList);

    // Keep group preview synced with the latest remaining valid visible message
    _recalculateGroupLastMessage(cleanGroupId, nextList);
  }

  /// Deletes a Group Chat message for everyone.
  /// Enforces permission checks: ONLY the message sender OR a group admin/creator
  /// can delete a group message for everyone. Updates Supabase fan-out rows,
  /// local cache, active stream, and recalculates the group's `lastMessage` preview.
  Future<bool> deleteGroupMessageForEveryone({
    required DmGroupChat group,
    required ChatMessage message,
    required String currentUserId,
  }) async {
    final cleanGroupId = group.id.trim();
    if (cleanGroupId.isEmpty) return false;

    final effectiveUid = currentUserId.trim().isNotEmpty
        ? currentUserId.trim()
        : (GamerAuthService().currentGamer?.uid ??
            _client.auth.currentUser?.id ??
            '');
    if (effectiveUid.isEmpty) return false;

    final myAliases = await _dmService.getUserAliases(effectiveUid);
    final myAliasesLower = <String>{
      effectiveUid.toLowerCase(),
      SupabaseService.toUuid(effectiveUid).toLowerCase(),
      if ((_client.auth.currentUser?.id ?? '').trim().isNotEmpty)
        _client.auth.currentUser!.id.trim().toLowerCase(),
      ...myAliases.map((a) => a.trim().toLowerCase()),
    }..removeWhere((e) => e.isEmpty);

    final senderTrim = message.senderId.trim().toLowerCase();
    final senderUuid = senderTrim.isNotEmpty
        ? SupabaseService.toUuid(senderTrim).toLowerCase()
        : '';
    final bool isSender = senderTrim.isNotEmpty &&
        (myAliasesLower.contains(senderTrim) ||
            (senderUuid.isNotEmpty && myAliasesLower.contains(senderUuid)));

    final latestGroup = _groupsCache[cleanGroupId] ?? group;
    final bool isGroupAdmin =
        latestGroup.isGroupAdminOrCreator(effectiveUid, myAliasesLower);

    if (!isSender && !isGroupAdmin) {
      debugPrint(
          '[DmGroupChatService] deleteGroupMessageForEveryone denied: actor is neither sender nor group admin.');
      return false;
    }

    final normalizedMsg = message.copyWith(
      groupId: (message.groupId ?? '').trim().isNotEmpty
          ? message.groupId
          : cleanGroupId,
    );

    final persisted = await _dmService.deleteMessageForEveryone(
      message: normalizedMsg,
      currentUserId: effectiveUid,
      allowGroupAdminOverride: isGroupAdmin,
    );
    if (!persisted) return false;

    final deletedMsg = normalizedMsg.copyWith(
      isDeletedForEveryone: true,
      deletedBy: effectiveUid,
    );
    _markMessageDeletedForEveryoneLocally(deletedMsg);
    _lastFetchAllGroupsUtc = null;
    if (!_groupsCache.containsKey(cleanGroupId)) {
      _groupsCache[cleanGroupId] = latestGroup;
    }
    final updatedList = _upsertGroupMessageInCache(
      cleanGroupId,
      deletedMsg,
      emitToStream: true,
      persistToPrefs: true,
      preferIncomingReactions: true,
    );
    _recalculateGroupLastMessage(cleanGroupId, updatedList);
    DirectMessageService.requestConversationsRefresh();
    return true;
  }

  /// Toggles an emoji reaction on a Group Chat message, updates the group's
  /// in-memory cache, SharedPreferences, and active stream immediately, and persists
  /// the reaction to Supabase across all sibling fan-out rows via RPC/fallback.
  Future<Map<String, List<String>>?> toggleGroupMessageReaction({
    required DmGroupChat group,
    required ChatMessage message,
    required String emoji,
    required String currentUserId,
  }) async {
    final cleanEmoji = emoji.trim();
    if (cleanEmoji.isEmpty) return null;

    final effectiveUid = currentUserId.trim().isNotEmpty
        ? currentUserId.trim()
        : (GamerAuthService().currentGamer?.uid ??
            _client.auth.currentUser?.id ??
            '');
    if (effectiveUid.isEmpty) return null;

    final myAliases = await _dmService.getUserAliases(effectiveUid);
    final myAliasesLower = <String>{
      effectiveUid.toLowerCase(),
      SupabaseService.toUuid(effectiveUid).toLowerCase(),
      ...myAliases.map((a) => a.toLowerCase()),
    };

    final updatedReactions = <String, List<String>>{};
    message.reactions.forEach((k, v) {
      updatedReactions[k] = List<String>.from(v);
    });

    final existingUsers = updatedReactions[cleanEmoji] ?? <String>[];
    final alreadyReactedWithSame =
        existingUsers.any((u) => myAliasesLower.contains(u.toLowerCase()));

    for (final key in updatedReactions.keys.toList()) {
      updatedReactions[key]!.removeWhere(
        (u) => myAliasesLower.contains(u.toLowerCase()),
      );
      if (updatedReactions[key]!.isEmpty) {
        updatedReactions.remove(key);
      }
    }

    if (!alreadyReactedWithSame) {
      updatedReactions.putIfAbsent(cleanEmoji, () => <String>[]).add(effectiveUid);
    }

    final normalizedMsg = message.copyWith(
      groupId: (message.groupId ?? '').trim().isNotEmpty
          ? message.groupId
          : group.id,
      reactions: updatedReactions,
    );

    _upsertGroupMessageInCache(
      group.id,
      normalizedMsg,
      emitToStream: true,
      persistToPrefs: true,
      preferIncomingReactions: true,
    );

    final persisted = await _dmService.toggleMessageReaction(
      message: message.copyWith(
        groupId: (message.groupId ?? '').trim().isNotEmpty
            ? message.groupId
            : group.id,
      ),
      emoji: cleanEmoji,
      currentUserId: effectiveUid,
      groupName: group.name,
    );
    return persisted ?? updatedReactions;
  }

  /// Legacy alias kept strictly per-user so no caller can ever hard-delete a shared
  /// group or its messages for other members.
  Future<bool> deleteGroup(String groupId, String currentUserId) async {
    return clearGroupChatForMe(
      groupId: groupId,
      currentUserId: currentUserId,
    );
  }

  /// Fetches suggested friends/allies/teammates/recent DM contacts so the user can easily
  /// pick friends when creating a group or adding members to an existing group.
  Future<List<GamerUser>> getSuggestedFriendsAndContacts(
    String currentUserId,
  ) async {
    final myAuthUid = _client.auth.currentUser?.id ?? '';
    final myGamerUid = GamerAuthService().currentGamer?.uid ?? '';
    final effectiveUid = currentUserId.trim().isNotEmpty
        ? currentUserId.trim()
        : (myGamerUid.isNotEmpty ? myGamerUid : myAuthUid);

    final myAliases = await _dmService.getUserAliases(effectiveUid);
    if (effectiveUid.isNotEmpty) {
      myAliases.add(effectiveUid);
      myAliases.add(effectiveUid.toLowerCase());
    }

    final Map<String, GamerUser> usersByUuid = {};

    void addCandidateUser(GamerUser u) {
      final cleanId = u.uid.trim();
      if (cleanId.isEmpty) return;
      if (myAliases.any((a) => a.toLowerCase() == cleanId.toLowerCase())) {
        return;
      }
      final uKey = SupabaseService.toUuid(cleanId).toLowerCase();
      if (myAliases.any((a) => a.toLowerCase() == uKey)) return;
      usersByUuid.putIfAbsent(uKey, () => u);
    }

    // 1. Recent DM conversations
    try {
      final convs = await _dmService.getConversations(effectiveUid);
      for (final c in convs) {
        if (c.otherUserId.trim().isEmpty) continue;
        addCandidateUser(
          GamerUser(
            uid: c.otherUserId,
            username: c.otherUsername.isNotEmpty
                ? c.otherUsername
                : c.otherUserName,
            displayName: c.otherUserName,
            photoUrl: c.otherUserPhoto,
            favoriteGame: c.otherUserGame.isNotEmpty ? c.otherUserGame : 'BGMI',
            selectedGame: c.otherUserGame,
            gameId: c.otherUserGameId,
            isVerified: c.isVerified,
            createdAt: DateTime.now(),
          ),
        );
      }
    } catch (_) {}

    // 2. Teammates from user's teams
    try {
      final teams = await _teamService.getUserTeams(effectiveUid);
      for (final t in teams) {
        for (final mId in t.cappedMembers) {
          final name = t.memberNames[mId] ?? 'Teammate';
          addCandidateUser(
            GamerUser(
              uid: mId,
              username: name,
              displayName: name,
              photoUrl: t.isLeader(mId) ? t.leaderAvatar : '',
              favoriteGame: t.game.isNotEmpty ? t.game : 'BGMI',
              selectedGame: t.game,
              createdAt: DateTime.now(),
            ),
          );
        }
      }
    } catch (_) {}

    // 3. Registered active players from `public.users`
    try {
      final recentRows = await _client
          .from('users')
          .select()
          .order('created_at', ascending: false)
          .limit(35);
      for (final r in (recentRows as List)) {
        if (r is! Map) continue;
        final map = Map<String, dynamic>.from(r);
        final uidVal = (map['uid'] ?? '').toString().trim();
        final unameVal = (map['username'] ?? '').toString().trim();
        if (uidVal.startsWith('dm_group_') || unameVal.startsWith('dmgrp_')) {
          continue;
        }
        final rowId = (map['id'] ?? uidVal).toString().trim();
        if (rowId.isEmpty) continue;
        final u = GamerUser.fromMap(map, rowId);
        final avatar = DirectMessageService.extractAvatarFromMap(map);
        addCandidateUser(
          avatar.isNotEmpty ? u.copyWith(photoUrl: avatar) : u,
        );
      }
    } catch (_) {}

    return usersByUuid.values.toList();
  }

  /// Resolves sender display name & avatar for a group message bubble.
  Map<String, String> resolveSenderProfileSync(
    ChatMessage message,
    DmGroupChat group,
  ) {
    final sId = message.senderId.trim();
    final uKey = sId.isNotEmpty ? SupabaseService.toUuid(sId).toLowerCase() : '';
    final member = group.findMember(sId);

    if (member != null) {
      final resolvedMemberName = DmGroupMember.resolveMemberDisplayName(
        displayName: member.displayName,
        username: member.username,
        fallback: '',
      );
      if (resolvedMemberName.isNotEmpty &&
          !DmGroupMember.isGeneratedGamerFallback(resolvedMemberName)) {
        final avatar = DirectMessageService.normalizeAvatarUrl(
          member.avatarUrl.isNotEmpty
              ? member.avatarUrl
              : (message.senderAvatar ??
                  _senderProfileCache[uKey]?['avatar'] ??
                  ''),
        );
        return {
          'name': resolvedMemberName,
          'avatar': avatar,
          'role': member.roleBadgeLabel,
        };
      }
    }

    if ((message.senderName ?? '').trim().isNotEmpty &&
        !DmGroupMember.isGeneratedGamerFallback(message.senderName)) {
      final name = DmGroupMember.resolveMemberDisplayName(
        displayName: message.senderName,
        username: member?.username,
        fallback: 'Gamer',
      );
      final avatar = DirectMessageService.normalizeAvatarUrl(
        message.senderAvatar ??
            member?.avatarUrl ??
            _senderProfileCache[uKey]?['avatar'] ??
            '',
      );
      if (uKey.isNotEmpty) {
        _senderProfileCache[uKey] = {'name': name, 'avatar': avatar};
      }
      return {'name': name, 'avatar': avatar};
    }

    if (member != null && member.displayName.isNotEmpty) {
      final resolvedName = DmGroupMember.resolveMemberDisplayName(
        displayName: member.displayName,
        username: member.username,
        fallback: member.displayName,
      );
      return {
        'name': resolvedName,
        'avatar': member.avatarUrl,
        'role': member.roleBadgeLabel,
      };
    }

    final cached = _senderProfileCache[uKey];
    if (cached != null) return cached;

    return {'name': 'Gamer', 'avatar': ''};
  }

  /// Sends a group message (text, voice/audio, or image) using the existing DM media pipeline
  /// (`DirectMessageService.sendMessageReturningRecord`) and fans out to active group members
  /// in the background so messages appear and confirm without sequential delays.
  Future<ChatMessage?> sendGroupMessageReturningRecord({
    required DmGroupChat group,
    required String senderId,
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
    DateTime? clientCreatedAt,
    String? clientMessageId,
  }) async {
    final currentGamer = GamerAuthService().currentGamer;
    final myMember = group.findMember(senderId);
    final senderName = (currentGamer != null &&
            currentGamer.displayName.trim().isNotEmpty)
        ? currentGamer.displayName.trim()
        : (myMember?.displayName.isNotEmpty == true
            ? myMember!.displayName
            : (currentGamer?.username ?? 'Gamer'));
    final senderAvatar = DirectMessageService.normalizeAvatarUrl(
      (currentGamer?.photoUrl.trim().isNotEmpty == true)
          ? currentGamer!.photoUrl
          : myMember?.avatarUrl,
    );

    final now = clientCreatedAt ?? DateTime.now();
    final shortSender =
        senderId.length >= 6 ? senderId.substring(0, 6) : senderId;
    final uniqueGroupMsgId =
        (clientMessageId != null && clientMessageId.trim().isNotEmpty)
            ? clientMessageId.trim()
            : 'gmsg_${now.microsecondsSinceEpoch}_$shortSender';

    // Update the group's last_message / lastMessageTime preview immediately & non-blocking
    final immediatePreview = (audioUrl != null && audioUrl.isNotEmpty) ||
            messageType == 'audio' ||
            type == 'audio' ||
            audioFile != null
        ? '🎤 Voice message'
        : buildVisibleMessagePreview(
            ChatMessage(
              senderId: senderId,
              message: message,
              messageType: messageType,
              type: type,
              imageUrl: imageUrl,
              audioUrl: audioUrl,
              createdAt: now,
              groupId: group.id,
            ),
          );

    final currentGroup = _groupsCache[group.id] ?? group;
    _groupsCache[group.id] = currentGroup.copyWith(
      lastMessage: immediatePreview,
      lastMessageType: messageType,
      lastMessageSenderName: senderName,
      lastMessageTime: now,
    );
    unawaited(_saveGroupsRegistryToPrefs());
    _notifyGroupChanged();

    // Resolve valid member receiver UUIDs synchronously from group.members first
    // so we never trigger failing foreign-key queries on synthetic groupUuid rows.
    final authUid = _client.auth.currentUser?.id?.trim() ?? '';
    final gamerUid = currentGamer?.uid.trim() ?? '';
    final senderAliasesLower = <String>{
      senderId.trim().toLowerCase(),
      SupabaseService.toUuid(senderId).toLowerCase(),
      if (authUid.isNotEmpty) authUid.toLowerCase(),
      if (authUid.isNotEmpty) SupabaseService.toUuid(authUid).toLowerCase(),
      if (gamerUid.isNotEmpty) gamerUid.toLowerCase(),
      if (gamerUid.isNotEmpty) SupabaseService.toUuid(gamerUid).toLowerCase(),
    };

    final leftAliasesLower = <String>{
      ...currentGroup.leftUserIds.expand((id) {
        final clean = id.trim();
        if (clean.isEmpty) return const <String>[];
        return [clean.toLowerCase(), SupabaseService.toUuid(clean).toLowerCase()];
      }),
      ...group.leftUserIds.expand((id) {
        final clean = id.trim();
        if (clean.isEmpty) return const <String>[];
        return [clean.toLowerCase(), SupabaseService.toUuid(clean).toLowerCase()];
      }),
    };

    final otherMemberIds = <String>[];
    final seenOtherUuids = <String>{};
    for (final m in [...currentGroup.members, ...group.members]) {
      final rawId = m.userId.trim();
      if (rawId.isEmpty) continue;
      final rawLower = rawId.toLowerCase();
      final asUuid = SupabaseService.toUuid(rawId).toLowerCase();
      if (senderAliasesLower.contains(rawLower) ||
          senderAliasesLower.contains(asUuid) ||
          leftAliasesLower.contains(rawLower) ||
          leftAliasesLower.contains(asUuid)) {
        continue;
      }
      if (seenOtherUuids.add(asUuid)) {
        otherMemberIds.add(rawId);
      }
    }

    final primaryReceiverId = otherMemberIds.isNotEmpty
        ? otherMemberIds.first
        : (_ensuredGroupVirtualUsers.contains(group.groupUuid)
            ? group.groupUuid
            : (authUid.isNotEmpty ? authUid : senderId));
    final bool primaryIsRealMember =
        primaryReceiverId.toLowerCase() != group.groupUuid.toLowerCase() &&
            !senderAliasesLower.contains(primaryReceiverId.toLowerCase()) &&
            !senderAliasesLower
                .contains(SupabaseService.toUuid(primaryReceiverId).toLowerCase());

    // 1. Single fast primary insert using a guaranteed-valid user UUID in `public.direct_messages`
    ChatMessage? persisted = await _dmService.sendMessageReturningRecord(
      senderId: senderId,
      receiverId: primaryReceiverId,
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
      receiverDisplayName: currentGroup.name,
      receiverPhotoUrl: currentGroup.avatarUrl,
      clientCreatedAt: now,
      groupId: group.id,
      groupName: currentGroup.name,
      groupMessageId: uniqueGroupMsgId,
      senderName: senderName,
      senderAvatar: senderAvatar,
      suppressPushNotification: !primaryIsRealMember,
    );
    final bool primaryPushSentByInsert = persisted != null && primaryIsRealMember;

    // 2. Fallback: if primary member receiver had a stale user row, fall back to sender's own auth UUID
    if (persisted == null &&
        !senderAliasesLower.contains(primaryReceiverId.toLowerCase())) {
      final fallbackSelfId = authUid.isNotEmpty ? authUid : senderId;
      persisted = await _dmService.sendMessageReturningRecord(
        senderId: senderId,
        receiverId: fallbackSelfId,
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
        clientCreatedAt: now,
        groupId: group.id,
        groupName: currentGroup.name,
        groupMessageId: uniqueGroupMsgId,
        senderName: senderName,
        senderAvatar: senderAvatar,
        suppressPushNotification: true,
      );
    }

    if (persisted == null) {
      return null;
    }

    final resolvedAudioUrl = persisted.resolvedAudioUrl.isNotEmpty
        ? persisted.resolvedAudioUrl
        : (audioUrl ?? '');
    final resolvedImageUrl = persisted.resolvedImageUrl.isNotEmpty
        ? persisted.resolvedImageUrl
        : (imageUrl ?? '');

    final finalMessage = persisted.copyWith(
      id: persisted.id.isNotEmpty ? persisted.id : uniqueGroupMsgId,
      groupId: group.id,
      groupMessageId: uniqueGroupMsgId,
      senderName: senderName,
      senderAvatar: senderAvatar,
      imageUrl:
          resolvedImageUrl.isNotEmpty ? resolvedImageUrl : persisted.imageUrl,
      audioUrl:
          resolvedAudioUrl.isNotEmpty ? resolvedAudioUrl : persisted.audioUrl,
      audioDurationSec: audioDurationSec ?? persisted.audioDurationSec,
    );

    // 3. Immediately reconcile the confirmed row in cache (swapping tempId -> DB id) and emit to active stream
    _upsertGroupMessageInCache(
      group.id,
      finalMessage,
      emitToStream: true,
      persistToPrefs: true,
    );

    final String effectivePushSenderId =
        authUid.isNotEmpty ? authUid : senderId;
    final String cleanGroupPushPreview = resolvedAudioUrl.isNotEmpty
        ? '🎤 Voice message'
        : (resolvedImageUrl.isNotEmpty
            ? (message.trim().isEmpty ||
                    message.trim() == '📷 Photo' ||
                    message.trim().startsWith('http://') ||
                    message.trim().startsWith('https://')
                ? '📷 Photo'
                : '📷 ${message.trim()}')
            : (message.trim().isNotEmpty
                ? message.trim()
                : 'Sent a message'));

    // If Step 1 fell back to self-insert, still notify primaryReceiverId so
    // group members (including 2-member groups) never miss push notifications.
    if (primaryIsRealMember && !primaryPushSentByInsert) {
      unawaited(
        NotificationService().sendGroupMessagePushNotification(
          receiverId: primaryReceiverId,
          senderId: effectivePushSenderId,
          senderName: senderName,
          senderAvatar: senderAvatar,
          groupId: group.id,
          groupName: currentGroup.name,
          messagePreview: cleanGroupPushPreview,
          groupMessageId: uniqueGroupMsgId,
          recipientAliases: _dmService.knownUserAliasesSync(primaryReceiverId),
        ),
      );
    }

    // 4. Fan out to any remaining group members asynchronously in the background without blocking return
    if (otherMemberIds.length > 1 ||
        _ensuredGroupVirtualUsers.contains(group.groupUuid)) {
      unawaited(() async {
        try {
          final primaryRecUuid =
              SupabaseService.toUuid(primaryReceiverId).toLowerCase();
          final fanoutTargets = <String>[
            if (_ensuredGroupVirtualUsers.contains(group.groupUuid) &&
                group.groupUuid.toLowerCase() != primaryRecUuid)
              group.groupUuid,
            ...otherMemberIds.where(
              (mId) =>
                  SupabaseService.toUuid(mId).toLowerCase() != primaryRecUuid,
            ),
          ];

          for (final memberId in fanoutTargets) {
            final bool isRealFanoutMember =
                memberId.toLowerCase() != group.groupUuid.toLowerCase() &&
                    !senderAliasesLower.contains(memberId.toLowerCase()) &&
                    !senderAliasesLower
                        .contains(SupabaseService.toUuid(memberId).toLowerCase());
            unawaited(
              _dmService
                  .sendMessageReturningRecord(
                    senderId: senderId,
                    receiverId: memberId,
                    message: message,
                    messageType: messageType,
                    type: type,
                    imageUrl: resolvedImageUrl.isNotEmpty
                        ? resolvedImageUrl
                        : imageUrl,
                    audioUrl: resolvedAudioUrl.isNotEmpty
                        ? resolvedAudioUrl
                        : audioUrl,
                    audioDurationSec: audioDurationSec,
                    replyToId: replyToId,
                    replyToText: replyToText,
                    replyToSenderId: replyToSenderId,
                    replyToSenderName: replyToSenderName,
                    replyToImageUrl: replyToImageUrl,
                    clientCreatedAt: now,
                    groupId: group.id,
                    groupName: currentGroup.name,
                    groupMessageId: uniqueGroupMsgId,
                    senderName: senderName,
                    senderAvatar: senderAvatar,
                    suppressPushNotification: !isRealFanoutMember,
                  )
                  .then((fanoutInserted) {
                // If a fan-out DB row failed, still deliver the FCM push to this member.
                if (fanoutInserted == null && isRealFanoutMember) {
                  unawaited(
                    NotificationService().sendGroupMessagePushNotification(
                      receiverId: memberId,
                      senderId: effectivePushSenderId,
                      senderName: senderName,
                      senderAvatar: senderAvatar,
                      groupId: group.id,
                      groupName: currentGroup.name,
                      messagePreview: cleanGroupPushPreview,
                      groupMessageId: uniqueGroupMsgId,
                      recipientAliases: _dmService.knownUserAliasesSync(memberId),
                    ),
                  );
                }
              }),
            );
          }
        } catch (_) {}
      }());
    }

    return finalMessage;
  }

  /// Streams messages for a [group] in real time, supporting text, voice/audio, images,
  /// reactions, and replies.
  Stream<List<ChatMessage>> getGroupMessagesStream({
    required DmGroupChat group,
    required String currentUserId,
  }) =>
      _getGroupMessagesStreamInternal(
        group: group,
        currentUserId: currentUserId,
      ).asBroadcastStream();

  Stream<List<ChatMessage>> _getGroupMessagesStreamInternal({
    required DmGroupChat group,
    required String currentUserId,
  }) async* {
    // Load local-only deletion/clear state first (~2ms, zero network wait)
    // so cached group messages render immediately on frame 0.
    await _dmService.ensurePerUserDeletionStateLoaded(currentUserId, false, true);

    final cachedMemory = getCachedGroupMessages(group.id)
        .where((m) => !_isGroupMessageHiddenForCurrentUser(m, groupId: group.id))
        .toList();
    if (cachedMemory.isNotEmpty) {
      yield cachedMemory;
    } else {
      final cachedPrefs = (await _loadCachedGroupMessagesFromPrefs(group.id))
          .where(
              (m) => !_isGroupMessageHiddenForCurrentUser(m, groupId: group.id))
          .toList();
      if (cachedPrefs.isNotEmpty) {
        yield cachedPrefs;
      }
    }

    if (_canUpsertVirtualGroupUsers != false) {
      unawaited(ensureGroupVirtualUserRecord(group));
    }

    final gUuid = group.groupUuid.toLowerCase();
    final filterUuids = <String>{gUuid};
    if (currentUserId.trim().isNotEmpty) {
      filterUuids.add(SupabaseService.toUuid(currentUserId).toLowerCase());
    }
    final activeGroup = _groupsCache[group.id] ?? group;
    for (final m in activeGroup.members.take(10)) {
      if (m.userId.trim().isNotEmpty) {
        filterUuids.add(SupabaseService.toUuid(m.userId).toLowerCase());
      }
    }

    String buildOrFilter() {
      final parts = <String>[];
      for (final u in filterUuids) {
        parts.add('receiver_id.eq.$u');
        parts.add('sender_id.eq.$u');
      }
      return parts.join(',');
    }

    String orFilter = buildOrFilter();
    final controller = StreamController<List<ChatMessage>>();
    _activeGroupStreamControllers
        .putIfAbsent(group.id.trim(), () => <StreamController<List<ChatMessage>>>{})
        .add(controller);

    Timer? pollTimer;
    RealtimeChannel? realtimeChannel;
    bool isFetching = false;
    bool isDisposing = false;

    void applyGroupPreviewFromMessage(ChatMessage msg) {
      if (msg.isSilentGroupSync) return;
      final preview = buildVisibleMessagePreview(msg);
      if (preview.isEmpty) return;
      final existingGrp = _groupsCache[group.id] ?? group;
      if (msg.createdAt.isAfter(existingGrp.lastMessageTime) ||
          existingGrp.lastMessage.isEmpty ||
          isSyntheticPreviewText(existingGrp.lastMessage)) {
        _groupsCache[group.id] = existingGrp.copyWith(
          lastMessage: preview,
          lastMessageType: msg.messageType,
          lastMessageSenderName:
              msg.isSystemMessage ? '' : (msg.senderName ?? ''),
          lastMessageTime: msg.createdAt,
        );
        unawaited(_saveGroupsRegistryToPrefs());
        _notifyGroupChanged();
      }
    }

    bool ingestRealtimeRecord(Map<String, dynamic> rawMap) {
      if (rawMap.isEmpty) return false;
      final msg = ChatMessage.fromMap(rawMap);

      if (msg.groupSyncPayload != null && msg.groupSyncPayload!.isNotEmpty) {
        try {
          final synced = DmGroupChat.fromMap(msg.groupSyncPayload!);
          if (synced.id == group.id) {
            final existing = _groupsCache[group.id] ?? group;
            _groupsCache[group.id] = _mergeGroupStates(
              existing,
              synced,
              incomingIsSharedMetadata: true,
            );
            unawaited(_saveGroupsRegistryToPrefs());
            _notifyGroupChanged();
          }
        } catch (_) {}
      }

      if (msg.isSilentGroupSync) return true;

      final recLower = msg.receiverId.trim().toLowerCase();
      final msgGroupId = (msg.groupId ?? '').trim();
      final belongsToThisGroup =
          msgGroupId == group.id || (msgGroupId.isEmpty && recLower == gUuid);
      if (!belongsToThisGroup) return false;

      final normalizedMsg =
          msgGroupId.isEmpty ? msg.copyWith(groupId: group.id) : msg;

      // Respect per-user cleared_before, hidden_message_ids, and deleted_for
      if (_isGroupMessageHiddenForCurrentUser(
        normalizedMsg,
        groupId: group.id,
        rawRow: rawMap,
      )) {
        final currentList = getCachedGroupMessages(group.id);
        final nextList = currentList
            .where((m) =>
                !_isGroupMessageHiddenForCurrentUser(m, groupId: group.id))
            .toList();
        if (nextList.length != currentList.length) {
          _groupMessagesCache[group.id.trim()] =
              List<ChatMessage>.unmodifiable(nextList);
          unawaited(_saveCachedGroupMessagesToPrefs(group.id, nextList));
          if (!isDisposing && !controller.isClosed) {
            controller.add(nextList);
          }
        }
        return false;
      }

      final updatedList = _upsertGroupMessageInCache(
        group.id,
        normalizedMsg,
        emitToStream: !isDisposing && !controller.isClosed,
        persistToPrefs: true,
        preferIncomingReactions: true,
      );
      _recalculateGroupLastMessage(group.id, updatedList);
      return true;
    }

    Future<void> fetchAndEmit() async {
      if (isDisposing || controller.isClosed || isFetching) return;
      isFetching = true;
      try {
        unawaited(_dmService.ensurePerUserDeletionStateLoaded(currentUserId));
        final byDedupeKey = <String, ChatMessage>{};
        final serverSeenKeys = <String>{};
        bool serverFetchSucceeded = false;

        void ingestRow(Map<String, dynamic> rawMap) {
          final msg = ChatMessage.fromMap(rawMap);

          // Process any embedded group membership/request sync update
          if (msg.groupSyncPayload != null &&
              msg.groupSyncPayload!.isNotEmpty) {
            try {
              final synced = DmGroupChat.fromMap(msg.groupSyncPayload!);
              if (synced.id == group.id) {
                final existing = _groupsCache[group.id] ?? group;
                _groupsCache[group.id] = _mergeGroupStates(
                  existing,
                  synced,
                  incomingIsSharedMetadata: true,
                );
                _notifyGroupChanged();
              }
            } catch (_) {}
          }

          if (msg.isSilentGroupSync) return;

          final recLower = msg.receiverId.trim().toLowerCase();
          final msgGroupId = (msg.groupId ?? '').trim();
          final belongsToThisGroup =
              msgGroupId == group.id || (msgGroupId.isEmpty && recLower == gUuid);
          if (!belongsToThisGroup) return;

          final normalizedMsg =
              msgGroupId.isEmpty ? msg.copyWith(groupId: group.id) : msg;

          if (_isGroupMessageHiddenForCurrentUser(
            normalizedMsg,
            groupId: group.id,
            rawRow: rawMap,
          )) {
            return;
          }

          final key = _groupMsgDedupeKey(normalizedMsg);
          final firstServerRowForKey = serverSeenKeys.add(key);
          final existing = byDedupeKey[key];
          if (existing == null) {
            byDedupeKey[key] = normalizedMsg;
          } else {
            final bestId = !_isTemporaryMessageId(existing.id)
                ? existing.id
                : (!_isTemporaryMessageId(normalizedMsg.id)
                    ? normalizedMsg.id
                    : existing.id);
            // Trust server reactions over stale cache on the first server row for this key
            // (so reaction removals persist), while uniting reactions if sibling fan-out
            // rows on the server carry reactions.
            final resolvedReactions = firstServerRowForKey
                ? normalizedMsg.reactions
                : (normalizedMsg.reactions.isNotEmpty
                    ? normalizedMsg.reactions
                    : existing.reactions);
            final mergedDeleted = existing.isDeletedForEveryone ||
                normalizedMsg.isDeletedForEveryone;
            byDedupeKey[key] = existing.copyWith(
              id: bestId,
              imageUrl: mergedDeleted
                  ? null
                  : (existing.resolvedImageUrl.isNotEmpty
                      ? existing.resolvedImageUrl
                      : normalizedMsg.resolvedImageUrl),
              audioUrl: mergedDeleted
                  ? null
                  : (existing.resolvedAudioUrl.isNotEmpty
                      ? existing.resolvedAudioUrl
                      : normalizedMsg.resolvedAudioUrl),
              audioDurationSec: mergedDeleted
                  ? null
                  : (existing.audioDurationSec ?? normalizedMsg.audioDurationSec),
              reactions: mergedDeleted ? const {} : resolvedReactions,
              senderName: (existing.senderName ?? '').isNotEmpty
                  ? existing.senderName
                  : normalizedMsg.senderName,
              senderAvatar: (existing.senderAvatar ?? '').isNotEmpty
                  ? existing.senderAvatar
                  : normalizedMsg.senderAvatar,
              isDeletedForEveryone: mergedDeleted,
              deletedBy: existing.deletedBy ?? normalizedMsg.deletedBy,
            );
          }
        }

        await Future.wait([
          () async {
            try {
              final dmRows = await _client
                  .from('direct_messages')
                  .select()
                  .or(orFilter)
                  .order('created_at', ascending: false)
                  .limit(150);
              serverFetchSucceeded = true;
              for (final r in (dmRows as List).reversed) {
                if (r is Map) ingestRow(Map<String, dynamic>.from(r));
              }
            } catch (_) {}
          }(),
          if (_hasLegacyMessagesTable != false)
            () async {
              try {
                final msgRows = await _client
                    .from('messages')
                    .select()
                    .or(orFilter)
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
        ]);

        // If online fetch succeeded, only keep genuinely in-flight optimistic or
        // freshly notification-hydrated messages (never resurrect stale/deleted
        // messages from disk cache, and never duplicate a confirmed server row).
        // If offline (fetch failed), preserve cached visible messages for offline reading.
        final nowUtc = DateTime.now().toUtc();
        for (final cachedMsg in getCachedGroupMessages(group.id)) {
          if (cachedMsg.isSilentGroupSync) continue;
          if (_isGroupMessageHiddenForCurrentUser(cachedMsg, groupId: group.id)) {
            continue;
          }
          final isNotifHydrated =
              cachedMsg.id.trim().toLowerCase().startsWith('notif_');
          final ageSec =
              nowUtc.difference(cachedMsg.createdAt.toUtc()).inSeconds.abs();
          final isInFlightOptimistic = _isTemporaryMessageId(cachedMsg.id)
              ? ageSec <= 60
              : ageSec <= 15;
          if (serverFetchSucceeded && !isInFlightOptimistic) {
            continue;
          }
          if (isNotifHydrated && serverFetchSucceeded) {
            final cSenderUuid =
                SupabaseService.toUuid(cachedMsg.senderId).toLowerCase();
            final cText = cachedMsg.message.trim();
            final cImg = cachedMsg.resolvedImageUrl;
            final alreadyMatchedOnServer = byDedupeKey.values.any((s) {
              if (SupabaseService.toUuid(s.senderId).toLowerCase() !=
                  cSenderUuid) {
                return false;
              }
              final dt = s.createdAt
                  .toUtc()
                  .difference(cachedMsg.createdAt.toUtc())
                  .inSeconds
                  .abs();
              if (dt > 120) return false;
              return (cText.isNotEmpty && s.message.trim() == cText) ||
                  (cImg.isNotEmpty && s.resolvedImageUrl == cImg);
            });
            if (alreadyMatchedOnServer) continue;
          }
          final k = _groupMsgDedupeKey(cachedMsg);
          byDedupeKey.putIfAbsent(k, () => cachedMsg);
        }

        final sorted = byDedupeKey.values.toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

        _groupMessagesCache[group.id.trim()] =
            List<ChatMessage>.unmodifiable(sorted);
        unawaited(_saveCachedGroupMessagesToPrefs(group.id, sorted));
        _recalculateGroupLastMessage(group.id, sorted);
        if (!isDisposing && !controller.isClosed) {
          controller.add(sorted);
        }
      } catch (e) {
        debugPrint('[DmGroupChatService] getGroupMessagesStream note: $e');
      } finally {
        isFetching = false;
      }
    }

    // Kick off initial fetch immediately while resolving extra user aliases in parallel
    final initialFetchFuture = fetchAndEmit();

    unawaited(() async {
      try {
        final results = await Future.wait<dynamic>([
          _dmService.getUserAliases(currentUserId),
          _dmService.resolveToTableId(currentUserId),
        ]);
        final myAliases = results[0] as Set<String>;
        final myCanonical = (results[1] as String).trim();
        if (myCanonical.isNotEmpty) {
          myAliases.add(myCanonical);
          myAliases.add(myCanonical.toLowerCase());
        }
        final prevCount = filterUuids.length;
        for (final a in myAliases) {
          if (TeamService.isValidUuid(a)) {
            filterUuids.add(a.toLowerCase());
          }
        }
        if (filterUuids.length != prevCount) {
          orFilter = buildOrFilter();
          await initialFetchFuture;
          await fetchAndEmit();
        }
      } catch (_) {}
    }());

    void handleRealtimePayload(PostgresChangePayload payload) {
      if (isDisposing || controller.isClosed) return;
      final eventType = payload.eventType;
      final newRec = payload.newRecord;
      final oldRec = payload.oldRecord;

      if (eventType == PostgresChangeEvent.delete) {
        final delId = (oldRec['id'] ?? '').toString().trim().toLowerCase();
        if (delId.isNotEmpty) {
          final currentList = getCachedGroupMessages(group.id);
          final nextList = currentList
              .where((m) => m.id.toLowerCase() != delId)
              .toList();
          if (nextList.length != currentList.length) {
            _groupMessagesCache[group.id.trim()] =
                List<ChatMessage>.unmodifiable(nextList);
            unawaited(_saveCachedGroupMessagesToPrefs(group.id, nextList));
            _recalculateGroupLastMessage(group.id, nextList);
            if (!controller.isClosed) {
              controller.add(nextList);
            }
          }
        }
        return;
      }

      if (newRec.isNotEmpty) {
        // Append or update the incoming realtime record directly in state without full reload
        ingestRealtimeRecord(Map<String, dynamic>.from(newRec));
      }
    }

    try {
      final channelName =
          'dm_grp_${group.id}_${DateTime.now().microsecondsSinceEpoch}';
      final authUid = (_client.auth.currentUser?.id ?? '').trim();
      var channel = _client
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
          );
      if (authUid.isNotEmpty) {
        channel = channel.onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'user_conversation_state',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_id',
            value: authUid,
          ),
          callback: (_) {
            unawaited(() async {
              await _dmService.ensurePerUserDeletionStateLoaded(
                currentUserId,
                true,
              );
              await fetchAndEmit();
            }());
          },
        );
      }
      realtimeChannel = channel.subscribe();
    } catch (_) {}

    // Lightweight background fallback sync every 45 seconds in case a socket drops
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
      _activeGroupStreamControllers[group.id.trim()]?.remove(controller);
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
}
