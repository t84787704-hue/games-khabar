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
      role == 'leader' || role == 'creator' || role == 'team_member';

  String get roleBadgeLabel {
    if (role == 'leader' || role == 'creator') {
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

  factory DmGroupMember.fromMap(Map<String, dynamic> map) {
    final rawName = (map['display_name'] ??
            map['displayName'] ??
            map['name'] ??
            map['username'] ??
            'Gamer')
        .toString()
        .trim();
    return DmGroupMember(
      userId: (map['user_id'] ?? map['userId'] ?? map['id'] ?? '')
          .toString()
          .trim(),
      displayName: TeamModel.sanitizePublicHandle(rawName, fallback: 'Gamer'),
      username: (map['username'] ?? '').toString().trim(),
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
    final rawName = (map['display_name'] ??
            map['displayName'] ??
            map['username'] ??
            'Gamer')
        .toString()
        .trim();
    return DmGroupJoinRequest(
      userId: (map['user_id'] ?? map['userId'] ?? '').toString().trim(),
      displayName: TeamModel.sanitizePublicHandle(rawName, fallback: 'Gamer'),
      username: (map['username'] ?? '').toString().trim(),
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

  bool isUserAdminOrCanApprove(String userId, [Set<String>? aliases]) {
    if (userId.trim().isEmpty) return false;
    if (_matchesUserId(creatorId, userId, aliases)) return true;
    for (final m in members) {
      if (_matchesUserId(m.userId, userId, aliases)) {
        // In team groups and custom groups, existing members can approve/add friends
        return true;
      }
    }
    return false;
  }

  bool isUserLeaderOrCreator(String userId, [Set<String>? aliases]) {
    if (userId.trim().isEmpty) return false;
    if (_matchesUserId(creatorId, userId, aliases)) return true;
    for (final m in members) {
      if (_matchesUserId(m.userId, userId, aliases) &&
          (m.role == 'leader' || m.role == 'creator')) {
        return true;
      }
    }
    return false;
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
      creatorId: (map['creator_id'] ?? map['creatorId'] ?? '').toString().trim(),
      members: parsedMembers,
      pendingRequests: parsedPending,
      leftUserIds: parsedLeft,
      lastMessage: (map['last_message'] ?? map['lastMessage'] ?? '').toString(),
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

  final _client = SupabaseService.client;
  final _dmService = DirectMessageService();
  final _teamService = TeamService();

  static final Map<String, DmGroupChat> _groupsCache = {};
  static final Map<String, List<ChatMessage>> _groupMessagesCache = {};
  static final Map<String, Map<String, String>> _senderProfileCache = {};
  static final Set<String> _ensuredGroupVirtualUsers = {};
  static final Set<String> _deletedGroupIds = {};

  static final ValueNotifier<int> groupRevisionNotifier = ValueNotifier<int>(0);

  void _notifyGroupChanged() {
    groupRevisionNotifier.value = groupRevisionNotifier.value + 1;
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
    } catch (e) {
      debugPrint('[DmGroupChatService] _saveGroupsRegistryToPrefs note: $e');
    }
  }

  Future<void> _loadGroupsRegistryFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final deletedList = prefs.getStringList(_deletedGroupIdsKey);
      if (deletedList != null) {
        _deletedGroupIds.addAll(deletedList.map((e) => e.trim()).where((e) => e.isNotEmpty));
      }
      _groupsCache.removeWhere((k, g) => !_isAllowedCustomGroup(g));
      final raw = prefs.getString(_groupsRegistryStorageKey);
      if (raw == null || raw.trim().isEmpty) return;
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
            }
          }
        });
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
  DmGroupChat _mergeGroupStates(DmGroupChat base, DmGroupChat incoming) {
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
        memberByUuid[uKey] = prev.copyWith(
          displayName: (m.displayName.isNotEmpty && m.displayName != 'Gamer')
              ? m.displayName
              : prev.displayName,
          username: m.username.isNotEmpty ? m.username : prev.username,
          avatarUrl: m.avatarUrl.isNotEmpty ? m.avatarUrl : prev.avatarUrl,
          role: prev.role == 'leader' || prev.role == 'creator'
              ? prev.role
              : m.role,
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

    final isIncomingNewer =
        incoming.lastMessageTime.isAfter(base.lastMessageTime);
    final newer = isIncomingNewer ? incoming : base;
    final older = isIncomingNewer ? base : incoming;

    return incoming.copyWith(
      name: incoming.name.isNotEmpty ? incoming.name : base.name,
      description: incoming.description.isNotEmpty
          ? incoming.description
          : base.description,
      avatarUrl:
          incoming.avatarUrl.isNotEmpty ? incoming.avatarUrl : base.avatarUrl,
      gameTag: incoming.gameTag.isNotEmpty ? incoming.gameTag : base.gameTag,
      members: memberByUuid.values.toList(),
      pendingRequests: pendingByUuid.values.toList(),
      leftUserIds: leftUuidSet.toList(),
      lastMessage: newer.lastMessage.isNotEmpty
          ? newer.lastMessage
          : older.lastMessage,
      lastMessageType: newer.lastMessage.isNotEmpty
          ? newer.lastMessageType
          : older.lastMessageType,
      lastMessageSenderName: newer.lastMessage.isNotEmpty
          ? newer.lastMessageSenderName
          : older.lastMessageSenderName,
      lastMessageTime: newer.lastMessageTime,
    );
  }

  /// Ensures the group's virtual user row exists in `public.users` so foreign key
  /// constraints on `direct_messages.receiver_id` are always satisfied.
  Future<void> ensureGroupVirtualUserRecord(DmGroupChat group) async {
    final gUuid = group.groupUuid;
    try {
      final shortHash = gUuid.replaceAll('-', '').substring(0, 10);
      final cleanUsername = 'dmgrp_$shortHash';
      final fallbackEmail = '$cleanUsername@gamersid.local';
      final serializedConfig = jsonEncode(group.toMap());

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
      } catch (_) {}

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
        } catch (_) {}
      }
      _ensuredGroupVirtualUsers.add(gUuid);
    } catch (e) {
      debugPrint('[DmGroupChatService] ensureGroupVirtualUserRecord note: $e');
    }
  }

  /// Broadcasts a group state sync packet via `direct_messages` to the group's virtual UUID
  /// and to specified target user IDs so member lists & join requests stay synced across devices.
  Future<void> _broadcastGroupSyncPacket({
    required DmGroupChat group,
    required String senderId,
    List<String> extraTargetUserIds = const [],
    String? systemAnnouncementText,
  }) async {
    try {
      await ensureGroupVirtualUserRecord(group);
      final syncMap = group.toMap();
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

      // 1. Primary insert to groupUuid
      await _dmService.sendMessageReturningRecord(
        senderId: senderId,
        receiverId: group.groupUuid,
        message: textToSend,
        messageType: 'text',
        receiverDisplayName: group.name,
        receiverPhotoUrl: group.avatarUrl,
        groupId: group.id,
        groupMessageId: groupMsgId,
        senderName: sName,
        senderAvatar: currentGamer?.photoUrl,
        groupSyncPayload: syncMap,
        isSystemMessage: isSystemMsg,
        suppressPushNotification: !isSystemMsg,
      );

      // 2. Fan out to extra target users (e.g. newly added friends, team leader for join requests)
      final myAliases = await _dmService.getUserAliases(senderId);
      final targets = <String>{
        ...extraTargetUserIds,
        ...group.members.map((m) => m.userId),
      };
      for (final targetId in targets) {
        final cleanTarget = targetId.trim();
        if (cleanTarget.isEmpty) continue;
        if (myAliases.any((a) => a.toLowerCase() == cleanTarget.toLowerCase())) {
          continue;
        }
        unawaited(
          _dmService.sendMessageReturningRecord(
            senderId: senderId,
            receiverId: cleanTarget,
            message: textToSend,
            messageType: 'text',
            groupId: group.id,
            groupMessageId: groupMsgId,
            senderName: sName,
            senderAvatar: currentGamer?.photoUrl,
            groupSyncPayload: syncMap,
            isSystemMessage: isSystemMsg,
            suppressPushNotification: !isSystemMsg,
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
        displayName:
            TeamModel.sanitizePublicHandle(memberName, fallback: 'Teammate'),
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

  /// Loads and synchronizes all groups:
  /// Loads and synchronizes user-created custom groups where the user is a member.
  /// Team groups are never auto-created or shown in the DM Groups list.
  Future<List<DmGroupChat>> fetchAllGroupsForUser(String userId) async {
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
                final existing = _groupsCache[parsed.id];
                _groupsCache[parsed.id] = existing != null
                    ? _mergeGroupStates(existing, parsed)
                    : parsed;
              }
            }
          } catch (_) {}
        }
      }
    } catch (_) {}

    // 2. Inspect recent `direct_messages` rows for custom group sync payloads and latest group messages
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
            .limit(200);

        for (final r in (rows as List).reversed) {
          if (r is! Map) continue;
          final msg = ChatMessage.fromMap(Map<String, dynamic>.from(r));
          if (!msg.isGroupMessage) continue;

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
                    ? _mergeGroupStates(existing, syncedGroup)
                    : syncedGroup;
              }
            } catch (_) {}
          }

          final gId = (msg.groupId ?? '').trim();
          if (gId.isNotEmpty &&
              !gId.startsWith('team_') &&
              !_deletedGroupIds.contains(gId) &&
              !msg.isSilentGroupSync) {
            final existingGrp = _groupsCache[gId];
            if (existingGrp != null &&
                _isAllowedCustomGroup(existingGrp) &&
                msg.createdAt.isAfter(existingGrp.lastMessageTime)) {
              final preview = msg.hasAudio
                  ? '🎤 Voice message'
                  : (msg.hasImage && msg.message.trim().isEmpty
                      ? '📷 Photo'
                      : msg.message);
              _groupsCache[gId] = existingGrp.copyWith(
                lastMessage: preview,
                lastMessageType: msg.messageType,
                lastMessageSenderName: msg.senderName ?? '',
                lastMessageTime: msg.createdAt,
              );
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[DmGroupChatService] Group messages sync note: $e');
    }

    _groupsCache.removeWhere((k, g) => !_isAllowedCustomGroup(g));
    await _saveGroupsRegistryToPrefs();

    final customGroups = _groupsCache.values
        .where((g) =>
            _isAllowedCustomGroup(g) &&
            g.isUserMember(effectiveUid, myAliases))
        .toList()
      ..sort((a, b) => b.lastMessageTime.compareTo(a.lastMessageTime));
    return customGroups;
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
        displayName:
            TeamModel.sanitizePublicHandle(creatorName, fallback: 'Admin'),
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
      final fName = friend.displayName.trim().isNotEmpty
          ? friend.displayName.trim()
          : (friend.username.trim().isNotEmpty
              ? friend.username.trim()
              : 'Gamer');
      members.add(
        DmGroupMember(
          userId: fUid,
          displayName: TeamModel.sanitizePublicHandle(fName, fallback: 'Gamer'),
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
      lastMessage: 'Group created by $creatorName',
      lastMessageType: 'text',
      lastMessageSenderName: creatorName,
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
  Future<DmGroupChat?> addMembersToGroup({
    required String groupId,
    required List<GamerUser> usersToAdd,
    required String addedByUserId,
  }) async {
    final existing = _groupsCache[groupId];
    if (existing == null || usersToAdd.isEmpty) return existing;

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

      final fName = u.displayName.trim().isNotEmpty
          ? u.displayName.trim()
          : (u.username.trim().isNotEmpty ? u.username.trim() : 'Gamer');
      final cleanName =
          TeamModel.sanitizePublicHandle(fName, fallback: 'Gamer');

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
        '👋 Added ${addedNames.join(', ')} to the group chat';
    final updatedGroup = existing.copyWith(
      members: updatedMembers,
      pendingRequests: updatedPending,
      leftUserIds: updatedLeft,
      lastMessage: announcement,
      lastMessageTime: now,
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
          displayName:
              TeamModel.sanitizePublicHandle(resolvedName, fallback: 'Gamer'),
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
        '✅ $displayName joined the group chat';
    final updatedGroup = existing.copyWith(
      members: updatedMembers,
      pendingRequests: remainingPending,
      leftUserIds: updatedLeft,
      lastMessage: announcement,
      lastMessageTime: now,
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

    final memberLabel = removedMember?.displayName ?? 'Member';
    final announcement = isLeavingSelf
        ? '👋 $memberLabel left the group'
        : 'Removed $memberLabel from the group';

    final updatedGroup = existing.copyWith(
      members: remainingMembers,
      leftUserIds: updatedLeft,
      lastMessage: announcement,
      lastMessageTime: DateTime.now(),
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

  /// Permanently deletes a group (for creator/admin), removing it from local cache,
  /// SharedPreferences, `public.users`, and `public.direct_messages`.
  Future<bool> deleteGroup(String groupId, String currentUserId) async {
    final cleanId = groupId.trim();
    if (cleanId.isEmpty) return false;

    final existing = _groupsCache.remove(cleanId);
    _groupMessagesCache.remove(cleanId);
    _deletedGroupIds.add(cleanId);

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('$_groupMessagesKeyPrefix$cleanId');
    } catch (_) {}

    await _saveGroupsRegistryToPrefs();
    _notifyGroupChanged();

    final gUuid =
        existing?.groupUuid ?? SupabaseService.toUuid('dm_group_$cleanId');

    // Delete from Supabase tables in background / best-effort
    try {
      await _client
          .from('direct_messages')
          .delete()
          .or('receiver_id.eq.$gUuid,sender_id.eq.$gUuid');
    } catch (e) {
      debugPrint('[DmGroupChatService] deleteGroup direct_messages note: $e');
    }

    try {
      await _client
          .from('messages')
          .delete()
          .or('receiver_id.eq.$gUuid,sender_id.eq.$gUuid');
    } catch (_) {}

    try {
      await _client
          .from('users')
          .delete()
          .or('id.eq.$gUuid,uid.eq.dm_group_$cleanId');
    } catch (e) {
      debugPrint('[DmGroupChatService] deleteGroup users note: $e');
    }

    return true;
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

    if ((message.senderName ?? '').trim().isNotEmpty &&
        message.senderName!.trim() != 'Gamer') {
      final name = TeamModel.sanitizePublicHandle(message.senderName);
      final avatar = DirectMessageService.normalizeAvatarUrl(
        message.senderAvatar ??
            group.findMember(sId)?.avatarUrl ??
            _senderProfileCache[uKey]?['avatar'] ??
            '',
      );
      if (uKey.isNotEmpty) {
        _senderProfileCache[uKey] = {'name': name, 'avatar': avatar};
      }
      return {'name': name, 'avatar': avatar};
    }

    final member = group.findMember(sId);
    if (member != null && member.displayName.isNotEmpty) {
      return {
        'name': member.displayName,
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
  /// so all authorized group members can send and receive text, audio, and images smoothly.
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
  }) async {
    await ensureGroupVirtualUserRecord(group);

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
    final shortSender = senderId.length >= 6 ? senderId.substring(0, 6) : senderId;
    final uniqueGroupMsgId =
        'gmsg_${now.microsecondsSinceEpoch}_$shortSender';

    // 1. Primary insert to group's virtual user UUID in `public.direct_messages` / `public.messages`
    ChatMessage? persisted = await _dmService.sendMessageReturningRecord(
      senderId: senderId,
      receiverId: group.groupUuid,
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
      receiverDisplayName: group.name,
      receiverPhotoUrl: group.avatarUrl,
      clientCreatedAt: now,
      groupId: group.id,
      groupMessageId: uniqueGroupMsgId,
      senderName: senderName,
      senderAvatar: senderAvatar,
      suppressPushNotification: true,
    );

    final myAliases = await _dmService.getUserAliases(senderId);
    myAliases.add(senderId);
    myAliases.add(senderId.toLowerCase());

    final otherMemberIds = group.members
        .map((m) => m.userId.trim())
        .where((id) =>
            id.isNotEmpty &&
            !myAliases.any((a) => a.toLowerCase() == id.toLowerCase()))
        .toSet()
        .toList();

    // 2. If primary insert to virtual groupUuid failed for any reason, use the first other member as primary receiver
    if (persisted == null && otherMemberIds.isNotEmpty) {
      persisted = await _dmService.sendMessageReturningRecord(
        senderId: senderId,
        receiverId: otherMemberIds.first,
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
        groupMessageId: uniqueGroupMsgId,
        senderName: senderName,
        senderAvatar: senderAvatar,
      );
    }

    final resolvedAudioUrl =
        persisted?.resolvedAudioUrl.isNotEmpty == true
            ? persisted!.resolvedAudioUrl
            : (audioUrl ?? '');
    final resolvedImageUrl =
        persisted?.resolvedImageUrl.isNotEmpty == true
            ? persisted!.resolvedImageUrl
            : (imageUrl ?? '');

    // 3. Fan out in the background to all other group members (both official roster and approved friends)
    // so every member receives the group message in real time regardless of table RLS policies!
    for (final memberId in otherMemberIds) {
      unawaited(
        _dmService.sendMessageReturningRecord(
          senderId: senderId,
          receiverId: memberId,
          message: message,
          messageType: messageType,
          type: type,
          imageUrl: resolvedImageUrl.isNotEmpty ? resolvedImageUrl : imageUrl,
          audioUrl: resolvedAudioUrl.isNotEmpty ? resolvedAudioUrl : audioUrl,
          audioDurationSec: audioDurationSec,
          replyToId: replyToId,
          replyToText: replyToText,
          replyToSenderId: replyToSenderId,
          replyToSenderName: replyToSenderName,
          replyToImageUrl: replyToImageUrl,
          clientCreatedAt: now,
          groupId: group.id,
          groupMessageId: uniqueGroupMsgId,
          senderName: senderName,
          senderAvatar: senderAvatar,
        ),
      );
    }

    final finalMessage = (persisted ??
            ChatMessage(
              id: uniqueGroupMsgId,
              senderId: senderId,
              receiverId: group.groupUuid,
              message: message,
              messageType: messageType,
              imageUrl:
                  resolvedImageUrl.isNotEmpty ? resolvedImageUrl : imageUrl,
              audioUrl:
                  resolvedAudioUrl.isNotEmpty ? resolvedAudioUrl : audioUrl,
              audioDurationSec: audioDurationSec,
              replyToId: replyToId,
              replyToText: replyToText,
              replyToSenderId: replyToSenderId,
              replyToSenderName: replyToSenderName,
              replyToImageUrl: replyToImageUrl,
              createdAt: now,
            ))
        .copyWith(
      groupId: group.id,
      groupMessageId: uniqueGroupMsgId,
      senderName: senderName,
      senderAvatar: senderAvatar,
    );

    // 4. Update local message cache and group preview immediately
    final existingMsgs = List<ChatMessage>.from(
      getCachedGroupMessages(group.id),
    );
    existingMsgs.add(finalMessage);
    unawaited(_saveCachedGroupMessagesToPrefs(group.id, existingMsgs));

    final previewText = finalMessage.hasAudio
        ? '🎤 Voice message'
        : (finalMessage.hasImage && finalMessage.message.trim().isEmpty
            ? '📷 Photo'
            : finalMessage.message);

    final currentGroup = _groupsCache[group.id] ?? group;
    _groupsCache[group.id] = currentGroup.copyWith(
      lastMessage: previewText,
      lastMessageType: finalMessage.messageType,
      lastMessageSenderName: senderName,
      lastMessageTime: finalMessage.createdAt,
    );
    unawaited(_saveGroupsRegistryToPrefs());
    _notifyGroupChanged();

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
    final cachedMemory = getCachedGroupMessages(group.id);
    if (cachedMemory.isNotEmpty) {
      yield cachedMemory;
    } else {
      final cachedPrefs = await _loadCachedGroupMessagesFromPrefs(group.id);
      if (cachedPrefs.isNotEmpty) {
        yield cachedPrefs;
      }
    }

    unawaited(ensureGroupVirtualUserRecord(group));

    final myAliases = await _dmService.getUserAliases(currentUserId);
    final myCanonical = await _dmService.resolveToTableId(currentUserId);
    if (myCanonical.isNotEmpty) {
      myAliases.add(myCanonical);
      myAliases.add(myCanonical.toLowerCase());
    }
    final myUuids = myAliases
        .where((a) => TeamService.isValidUuid(a))
        .map((a) => a.toLowerCase())
        .toSet();
    if (myUuids.isEmpty && currentUserId.trim().isNotEmpty) {
      myUuids.add(SupabaseService.toUuid(currentUserId).toLowerCase());
    }

    final gUuid = group.groupUuid.toLowerCase();

    String buildOrFilter() {
      final parts = <String>[
        'receiver_id.eq.$gUuid',
        'sender_id.eq.$gUuid',
      ];
      for (final u in myUuids) {
        parts.add('receiver_id.eq.$u');
        parts.add('sender_id.eq.$u');
      }
      return parts.join(',');
    }

    final orFilter = buildOrFilter();
    final controller = StreamController<List<ChatMessage>>();
    Timer? pollTimer;
    RealtimeChannel? realtimeChannel;
    bool isFetching = false;
    bool isDisposing = false;

    Future<void> fetchAndEmit() async {
      if (isDisposing || controller.isClosed || isFetching) return;
      isFetching = true;
      try {
        final byDedupeKey = <String, ChatMessage>{};

        // Seed with cached messages first so nothing is lost
        for (final cachedMsg in getCachedGroupMessages(group.id)) {
          if (cachedMsg.isSilentGroupSync) continue;
          final key = (cachedMsg.groupMessageId != null &&
                  cachedMsg.groupMessageId!.isNotEmpty)
              ? cachedMsg.groupMessageId!.toLowerCase()
              : (cachedMsg.id.isNotEmpty
                  ? cachedMsg.id.toLowerCase()
                  : '${cachedMsg.senderId}_${cachedMsg.createdAt.millisecondsSinceEpoch}');
          byDedupeKey[key] = cachedMsg;
        }

        void ingestRow(Map<String, dynamic> rawMap) {
          final msg = ChatMessage.fromMap(rawMap);

          // Process any embedded group membership/request sync update
          if (msg.groupSyncPayload != null &&
              msg.groupSyncPayload!.isNotEmpty) {
            try {
              final synced = DmGroupChat.fromMap(msg.groupSyncPayload!);
              if (synced.id == group.id) {
                final existing = _groupsCache[group.id] ?? group;
                _groupsCache[group.id] = _mergeGroupStates(existing, synced);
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

          final key = (normalizedMsg.groupMessageId != null &&
                  normalizedMsg.groupMessageId!.isNotEmpty)
              ? normalizedMsg.groupMessageId!.toLowerCase()
              : (normalizedMsg.id.isNotEmpty
                  ? normalizedMsg.id.toLowerCase()
                  : '${normalizedMsg.senderId}_${normalizedMsg.createdAt.millisecondsSinceEpoch}');

          final existing = byDedupeKey[key];
          if (existing == null) {
            byDedupeKey[key] = normalizedMsg;
          } else {
            byDedupeKey[key] = existing.copyWith(
              id: existing.id.isNotEmpty && !existing.id.startsWith('gmsg_')
                  ? existing.id
                  : normalizedMsg.id,
              imageUrl: existing.resolvedImageUrl.isNotEmpty
                  ? existing.resolvedImageUrl
                  : normalizedMsg.resolvedImageUrl,
              audioUrl: existing.resolvedAudioUrl.isNotEmpty
                  ? existing.resolvedAudioUrl
                  : normalizedMsg.resolvedAudioUrl,
              audioDurationSec:
                  existing.audioDurationSec ?? normalizedMsg.audioDurationSec,
              reactions: normalizedMsg.reactions.isNotEmpty
                  ? normalizedMsg.reactions
                  : existing.reactions,
              senderName: (existing.senderName ?? '').isNotEmpty
                  ? existing.senderName
                  : normalizedMsg.senderName,
              senderAvatar: (existing.senderAvatar ?? '').isNotEmpty
                  ? existing.senderAvatar
                  : normalizedMsg.senderAvatar,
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
                  .order('created_at', ascending: true)
                  .limit(350);
              for (final r in (dmRows as List)) {
                if (r is Map) ingestRow(Map<String, dynamic>.from(r));
              }
            } catch (_) {}
          }(),
          () async {
            try {
              final msgRows = await _client
                  .from('messages')
                  .select()
                  .or(orFilter)
                  .order('created_at', ascending: true)
                  .limit(350);
              for (final r in (msgRows as List)) {
                if (r is Map) ingestRow(Map<String, dynamic>.from(r));
              }
            } catch (_) {}
          }(),
        ]);

        final sorted = byDedupeKey.values.toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

        await _saveCachedGroupMessagesToPrefs(group.id, sorted);
        if (!isDisposing && !controller.isClosed) {
          controller.add(sorted);
        }
      } catch (e) {
        debugPrint('[DmGroupChatService] getGroupMessagesStream note: $e');
      } finally {
        isFetching = false;
      }
    }

    await fetchAndEmit();

    try {
      final channelName =
          'dm_grp_${group.id}_${DateTime.now().microsecondsSinceEpoch}';
      realtimeChannel = _client
          .channel(channelName)
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'direct_messages',
            callback: (_) => fetchAndEmit(),
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'messages',
            callback: (_) => fetchAndEmit(),
          )
          .subscribe();
    } catch (_) {}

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
}
