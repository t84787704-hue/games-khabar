// ===============================================================================
// GAMER MESSAGES SCREEN — Adaptive Day/Night Theme with Dynamic Presence & Search
// File: lib/screens/gamer_messages_screen.dart
// ===============================================================================

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import '../models/chat_model.dart';
import '../models/gamer_user_model.dart';
import '../services/direct_message_service.dart';
import '../services/dm_group_chat_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/gamer_social_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import 'dm_group_sheets.dart';
import 'gamer_chat_screen.dart';

class GamerMessagesScreen extends StatefulWidget {
  const GamerMessagesScreen({super.key});

  @override
  State<GamerMessagesScreen> createState() => _GamerMessagesScreenState();
}

class _GamerMessagesScreenState extends State<GamerMessagesScreen>
    with WidgetsBindingObserver {
  final _dmService = DirectMessageService();
  final _groupService = DmGroupChatService();
  final _authService = GamerAuthService();
  final TextEditingController _searchController = TextEditingController();

  List<ChatConversation> _conversations = [];
  List<DmGroupChat> _allGroups = [];
  Set<String> _myAliases = {};
  String _effectiveMyId = '';
  String _selectedTab = 'all'; // 'all', 'direct', 'groups'
  final Set<String> _requestingGroupIds = {};
  List<GamerUser> _searchedUsers = [];
  bool _loading = true;
  bool _searchingUsers = false;
  String _searchQuery = '';
  Timer? _searchDebounce;
  Timer? _presenceTimer;

  static const Color neonBlue = Color(0xFF1877F2);
  static const Color neonCyan = Color(0xFF00E5FF);
  static const Color neonGreen = Color(0xFF00FF88);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    DmGroupChatService.groupRevisionNotifier
        .addListener(_onGroupRegistryUpdated);
    _dmService.updateUserPresence(force: true);
    _loadConversations();
    _presenceTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      _dmService.updateUserPresence();
    });
  }

  void _onGroupRegistryUpdated() {
    if (!mounted) return;
    setState(() {
      _allGroups = _allGroups
          .map((g) => _groupService.getCachedGroup(g.id) ?? g)
          .toList();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _dmService.updateUserPresence(force: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DmGroupChatService.groupRevisionNotifier
        .removeListener(_onGroupRegistryUpdated);
    _searchDebounce?.cancel();
    _presenceTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadConversations() async {
    setState(() => _loading = true);
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final effectiveUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    unawaited(_dmService.updateUserPresence(userId: effectiveUid));

    final results = await Future.wait<dynamic>([
      _dmService.resolveToTableId(effectiveUid),
      _dmService.getUserAliases(effectiveUid),
      _groupService.fetchAllGroupsForUser(effectiveUid),
    ]);

    final canonicalId = (results[0] as String).trim();
    final aliases = results[1] as Set<String>;
    final groups = results[2] as List<DmGroupChat>;
    final resolvedUid = canonicalId.isNotEmpty ? canonicalId : effectiveUid;
    if (resolvedUid.isNotEmpty) {
      aliases.add(resolvedUid);
      aliases.add(resolvedUid.toLowerCase());
    }

    final list = await _dmService.getConversations(resolvedUid);
    if (!mounted) return;
    setState(() {
      _effectiveMyId = resolvedUid;
      _myAliases = aliases;
      _conversations = list;
      _allGroups = groups;
      _loading = false;
    });
  }

  Future<void> _openCreateGroupSheet() async {
    final created = await showModalBottomSheet<DmGroupChat>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const DmCreateGroupSheet(),
    );
    if (created != null && mounted) {
      await _openGroupChat(created);
    }
  }

  Future<void> _openGroupChat(DmGroupChat group) async {
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GamerChatScreen(
          groupChat: group,
          otherUserId: group.groupUuid,
          otherUserName: group.name,
          otherUserPhoto: group.avatarUrl,
        ),
      ),
    );
    _loadConversations();
  }

  Future<void> _openGroupInfoSheet(DmGroupChat group) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DmGroupInfoSheet(
        initialGroup: group,
        currentUserId: _effectiveMyId,
        currentUserAliases: _myAliases,
        onGroupUpdated: (_) => _loadConversations(),
        onLeftGroup: () => _loadConversations(),
      ),
    );
    _loadConversations();
  }

  Future<void> _sendJoinRequestToGroup(DmGroupChat group) async {
    if (_requestingGroupIds.contains(group.id)) return;
    final myUid = _effectiveMyId.isNotEmpty
        ? _effectiveMyId
        : (_authService.currentGamer?.uid ?? _authService.currentUid ?? '');
    if (myUid.isEmpty) return;

    setState(() => _requestingGroupIds.add(group.id));
    final updated = await _groupService.requestToJoinGroup(
      group: group,
      userId: myUid,
    );
    if (!mounted) return;
    setState(() {
      _requestingGroupIds.remove(group.id);
      if (updated != null) {
        final idx = _allGroups.indexWhere((g) => g.id == group.id);
        if (idx != -1) {
          _allGroups[idx] = updated;
        }
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Join request sent to ${group.name}! Existing members can approve you.',
        ),
        backgroundColor: const Color(0xFF00C853),
      ),
    );
  }

  void _onSearchChanged(String rawVal) {
    final trimmed = rawVal.trim();
    setState(() {
      _searchQuery = trimmed;
      if (trimmed.isEmpty) {
        _searchedUsers = [];
        _searchingUsers = false;
      } else {
        _searchingUsers = true;
      }
    });

    _searchDebounce?.cancel();
    if (trimmed.isEmpty) return;

    _searchDebounce = Timer(const Duration(milliseconds: 250), () async {
      final myAuthUid = _authService.currentUid ?? '';
      final myGamerUid = _authService.currentGamer?.uid ?? '';
      final effectiveUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
      final users = await _dmService.searchRegisteredUsers(
        trimmed,
        currentUserId: effectiveUid,
      );
      if (!mounted || _searchQuery != trimmed) return;
      setState(() {
        _searchedUsers = users;
        _searchingUsers = false;
      });
    });
  }

  Future<void> _openChatWithUser(GamerUser user) async {
    final otherTableId = await _dmService
        .resolveToTableId(user.uid)
        .timeout(const Duration(seconds: 4), onTimeout: () => user.uid);
    final finalOtherId = otherTableId.isNotEmpty ? otherTableId : user.uid;

    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final effectiveUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myAliases = await _dmService
        .getUserAliases(effectiveUid)
        .timeout(const Duration(seconds: 4), onTimeout: () => {effectiveUid});

    if (myAliases.any((a) => a.toLowerCase() == finalOtherId.toLowerCase())) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('cannot_message_self'.tr())),
        );
      }
      return;
    }

    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GamerChatScreen(
          otherUserId: finalOtherId,
          otherUserName: user.displayName.isNotEmpty
              ? user.displayName
              : (user.username.isNotEmpty ? user.username : 'Gamer'),
          otherUserPhoto: user.photoUrl,
          otherUserVerified: user.isVerified,
        ),
      ),
    );
    _loadConversations();
  }

  Future<void> _deleteConversation(ChatConversation c) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.delete_forever_rounded, color: Color(0xFFFF4655)),
            const SizedBox(width: 8),
            Text(
              'Delete Conversation?',
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
          ],
        ),
        content: Text(
          'Are you sure you want to delete all messages with ${c.otherUserName}?',
          style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: ThemeService.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final myAuthUid = _authService.currentUid ?? '';
      final myGamerUid = _authService.currentGamer?.uid ?? '';
      final effectiveUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
      final myTableId = await _dmService.resolveToTableId(effectiveUid);
      final otherTableId = await _dmService.resolveToTableId(c.otherUserId);

      final myAliases = await _dmService.getUserAliases(effectiveUid);
      final otherAliases = await _dmService.getUserAliases(c.otherUserId);

      final Set<String> allMyIds = {
        ...myAliases,
        effectiveUid,
        myAuthUid,
        myGamerUid,
        myTableId,
      }..removeWhere((id) => id.isEmpty);

      final Set<String> allOtherIds = {
        ...otherAliases,
        c.otherUserId,
        otherTableId,
      }..removeWhere((id) => id.isEmpty);

      for (final mId in allMyIds) {
        for (final oId in allOtherIds) {
          await SupabaseService.client
              .from('direct_messages')
              .delete()
              .eq('sender_id', mId)
              .eq('receiver_id', oId);

          await SupabaseService.client
              .from('direct_messages')
              .delete()
              .eq('sender_id', oId)
              .eq('receiver_id', mId);
        }
      }

      setState(() {
        _conversations.removeWhere((item) => item.otherUserId == c.otherUserId);
      });
      unawaited(_dmService.refreshUnreadCount());

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Conversation with ${c.otherUserName} deleted'),
            backgroundColor: const Color(0xFFFF4655),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      debugPrint('[GamerMessagesScreen] Error deleting conversation: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error deleting chat: $e')),
        );
      }
    }
  }

  Future<void> _openUserSearch() async {
    final selectedUser = await showModalBottomSheet<GamerUser>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => const _UserSearchSheet(),
    );

    if (selectedUser != null && mounted) {
      await _openChatWithUser(selectedUser);
    }
  }

  String _formatTime(DateTime dt) {
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) return 'now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return DateFormat('d MMM').format(dt);
  }

  Color _getGameBadgeColor(String game) {
    switch (game.toUpperCase()) {
      case 'PUBG':
      case 'PUBG MOBILE':
      case 'BGMI':
        return const Color(0xFF1877F2);
      case 'VALORANT':
        return const Color(0xFF8B5CF6);
      case 'FREE FIRE':
        return const Color(0xFFFF5722);
      case 'COD':
        return const Color(0xFFE11D48);
      default:
        return const Color(0xFF00E5FF);
    }
  }

  String _formatShortId(GamerUser u) {
    if (u.gameId.trim().isNotEmpty) {
      return u.gameId.trim();
    }
    final raw = u.uid.trim();
    if (raw.length > 8) {
      return raw.substring(0, 8);
    }
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final qLower = _searchQuery.startsWith('@')
        ? _searchQuery.substring(1).trim().toLowerCase()
        : _searchQuery.toLowerCase();

    final filteredConversations = _conversations.where((c) {
      if (qLower.isEmpty) return true;
      return c.otherUserName.toLowerCase().contains(qLower) ||
          c.otherUsername.toLowerCase().contains(qLower) ||
          c.otherUserId.toLowerCase().contains(qLower) ||
          c.otherUserGameId.toLowerCase().contains(qLower) ||
          c.lastMessage.toLowerCase().contains(qLower);
    }).toList();

    final filteredGroups = _allGroups.where((g) {
      if (qLower.isEmpty) return true;
      return g.name.toLowerCase().contains(qLower) ||
          (g.teamTag ?? '').toLowerCase().contains(qLower) ||
          g.gameTag.toLowerCase().contains(qLower) ||
          g.description.toLowerCase().contains(qLower) ||
          g.lastMessage.toLowerCase().contains(qLower);
    }).toList();

    final myGroups = filteredGroups
        .where((g) => g.isUserMember(_effectiveMyId, _myAliases))
        .toList();
    final discoverGroups = filteredGroups
        .where((g) => !g.isUserMember(_effectiveMyId, _myAliases))
        .toList();

    final totalPendingGroupRequests = myGroups.fold<int>(
      0,
      (sum, g) => sum + g.pendingRequests.length,
    );

    final showGroupsSection =
        _selectedTab == 'all' || _selectedTab == 'groups';
    final showDirectSection =
        _selectedTab == 'all' || _selectedTab == 'direct';

    final existingConversationUserIds = filteredConversations
        .map((c) => c.otherUserId.toLowerCase())
        .toSet();

    final unmatchedUsers = qLower.isEmpty
        ? <GamerUser>[]
        : _searchedUsers
            .where((u) =>
                !existingConversationUserIds.contains(u.uid.toLowerCase()))
            .toList();

    final isCompletelyEmpty =
        (!showGroupsSection || (myGroups.isEmpty && discoverGroups.isEmpty)) &&
            (!showDirectSection ||
                (filteredConversations.isEmpty && unmatchedUsers.isEmpty)) &&
            !_searchingUsers;

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return Scaffold(
          backgroundColor: ThemeService.bg,
          appBar: AppBar(
            backgroundColor: ThemeService.appBarBg,
            elevation: 0,
            centerTitle: false,
            titleSpacing: 16,
            title: Text(
              'Direct Messages',
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontWeight: FontWeight.w900,
                fontSize: 22,
                letterSpacing: 0.4,
              ),
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: InkWell(
                  onTap: _openCreateGroupSheet,
                  borderRadius: BorderRadius.circular(18),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: neonBlue.withOpacity(0.18),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: neonCyan.withOpacity(0.55)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.group_add_rounded,
                          color: neonCyan,
                          size: 17,
                        ),
                        SizedBox(width: 5),
                        Text(
                          'New Group',
                          style: TextStyle(
                            color: neonCyan,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(
                  Icons.edit_note_rounded,
                  color: neonCyan,
                  size: 27,
                ),
                tooltip: 'new_message'.tr(),
                onPressed: _openUserSearch,
              ),
              const SizedBox(width: 6),
            ],
          ),
          body: Column(
            children: [
              // Search Messages, Groups & Registered Users Input Bar
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                child: Container(
                  height: 44,
                  decoration: BoxDecoration(
                    color: ThemeService.card,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: ThemeService.border, width: 1.2),
                  ),
                  child: TextField(
                    controller: _searchController,
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 14,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Search DMs, groups, teams, or players...',
                      hintStyle: TextStyle(
                        color: ThemeService.textSecondary.withOpacity(0.6),
                        fontSize: 13,
                      ),
                      prefixIcon: Icon(
                        Icons.search,
                        size: 20,
                        color: ThemeService.textSecondary,
                      ),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              icon: Icon(
                                Icons.clear,
                                size: 18,
                                color: ThemeService.textSecondary,
                              ),
                              onPressed: () {
                                _searchController.clear();
                                _onSearchChanged('');
                              },
                            )
                          : null,
                      border: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onChanged: _onSearchChanged,
                  ),
                ),
              ),

              // Filter Tabs: All Chats | Direct (1-on-1) | Groups (Team & Custom)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Row(
                  children: [
                    _buildFilterTabChip(
                      id: 'all',
                      label: 'All Chats',
                      icon: Icons.forum_outlined,
                      count: myGroups.length + filteredConversations.length,
                    ),
                    const SizedBox(width: 8),
                    _buildFilterTabChip(
                      id: 'groups',
                      label: 'Groups',
                      icon: Icons.groups_rounded,
                      count: myGroups.length,
                      badgeCount: totalPendingGroupRequests,
                    ),
                    const SizedBox(width: 8),
                    _buildFilterTabChip(
                      id: 'direct',
                      label: 'Direct',
                      icon: Icons.person_outline_rounded,
                      count: filteredConversations.length,
                    ),
                  ],
                ),
              ),

              // Conversation & Group List
              Expanded(
                child: _loading
                    ? const Center(
                        child: CircularProgressIndicator(color: neonCyan),
                      )
                    : isCompletelyEmpty
                        ? _buildEmptyState()
                        : RefreshIndicator(
                            color: neonCyan,
                            backgroundColor: ThemeService.card,
                            onRefresh: _loadConversations,
                            child: ListView(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 4,
                              ),
                              children: [
                                if (showGroupsSection) ...[
                                  _buildGroupsSectionHeader(
                                    myGroupCount: myGroups.length,
                                    pendingRequestsCount:
                                        totalPendingGroupRequests,
                                  ),
                                  if (myGroups.isEmpty &&
                                      _selectedTab == 'groups')
                                    _buildNoJoinedGroupsPrompt(),
                                  ...myGroups.map(_buildGroupConversationCard),
                                  if ((_selectedTab == 'groups' ||
                                          _searchQuery.isNotEmpty ||
                                          myGroups.isEmpty) &&
                                      discoverGroups.isNotEmpty) ...[
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        top: 10,
                                        bottom: 8,
                                        left: 4,
                                      ),
                                      child: Row(
                                        children: [
                                          const Icon(
                                            Icons.explore_outlined,
                                            color: neonCyan,
                                            size: 15,
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              'TEAM & SQUAD GROUPS (JOIN AS FRIEND)',
                                              style: TextStyle(
                                                color:
                                                    ThemeService.textSecondary,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w900,
                                                letterSpacing: 0.7,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    ...discoverGroups
                                        .take(_selectedTab == 'groups' ? 25 : 4)
                                        .map(_buildDiscoverableGroupCard),
                                  ],
                                ],
                                if (showDirectSection) ...[
                                  if (showGroupsSection &&
                                      (myGroups.isNotEmpty ||
                                          discoverGroups.isNotEmpty) &&
                                      filteredConversations.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        top: 10,
                                        bottom: 8,
                                        left: 4,
                                      ),
                                      child: Text(
                                        'DIRECT MESSAGES (1-ON-1)',
                                        style: TextStyle(
                                          color: ThemeService.textSecondary,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w900,
                                          letterSpacing: 0.8,
                                        ),
                                      ),
                                    ),
                                  ...filteredConversations
                                      .map(_buildConversationCard),
                                  if (_searchQuery.isNotEmpty &&
                                      _searchingUsers)
                                    const Padding(
                                      padding:
                                          EdgeInsets.symmetric(vertical: 16),
                                      child: Center(
                                        child: SizedBox(
                                          width: 22,
                                          height: 22,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: neonCyan,
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (_searchQuery.isNotEmpty &&
                                      unmatchedUsers.isNotEmpty) ...[
                                    if (filteredConversations.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          top: 8,
                                          bottom: 8,
                                          left: 4,
                                        ),
                                        child: Text(
                                          'PLAYERS',
                                          style: TextStyle(
                                            color: ThemeService.textSecondary,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: 0.8,
                                          ),
                                        ),
                                      ),
                                    ...unmatchedUsers
                                        .map(_buildSearchedUserCard),
                                  ],
                                ],
                              ],
                            ),
                          ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFilterTabChip({
    required String id,
    required String label,
    required IconData icon,
    required int count,
    int badgeCount = 0,
  }) {
    final isSelected = _selectedTab == id;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _selectedTab = id),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 8),
          decoration: BoxDecoration(
            color:
                isSelected ? neonBlue.withOpacity(0.2) : ThemeService.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected ? neonCyan : ThemeService.border,
              width: isSelected ? 1.3 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 15,
                color: isSelected ? neonCyan : ThemeService.textSecondary,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  count > 0 ? '$label ($count)' : label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isSelected
                        ? ThemeService.textPrimary
                        : ThemeService.textSecondary,
                    fontSize: 11.5,
                    fontWeight:
                        isSelected ? FontWeight.w900 : FontWeight.w700,
                  ),
                ),
              ),
              if (badgeCount > 0) ...[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFB300),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '$badgeCount',
                    style: const TextStyle(
                      color: Colors.black,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGroupsSectionHeader({
    required int myGroupCount,
    required int pendingRequestsCount,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8, left: 4, right: 2),
      child: Row(
        children: [
          const Icon(Icons.groups_rounded, color: neonCyan, size: 17),
          const SizedBox(width: 6),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    'GROUP CHATS (TEAM & FRIENDS)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.7,
                    ),
                  ),
                ),
                if (pendingRequestsCount > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFB300).withOpacity(0.18),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: const Color(0xFFFFB300).withOpacity(0.6),
                      ),
                    ),
                    child: Text(
                      '$pendingRequestsCount Join Req',
                      style: const TextStyle(
                        color: Color(0xFFFFB300),
                        fontSize: 9.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          InkWell(
            onTap: _openCreateGroupSheet,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  Icon(Icons.add_circle_outline_rounded,
                      color: neonCyan, size: 14),
                  SizedBox(width: 4),
                  Text(
                    'Create Group',
                    style: TextStyle(
                      color: neonCyan,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNoJoinedGroupsPrompt() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ThemeService.border),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: neonBlue.withOpacity(0.14),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.group_add_rounded,
              color: neonCyan,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Create a Custom Group or Join a Team Group',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Chat with your squad & non-team friends with text, voice notes, and images.',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
            onPressed: _openCreateGroupSheet,
            style: ElevatedButton.styleFrom(
              backgroundColor: neonBlue,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text(
              'New Group',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupConversationCard(DmGroupChat g) {
    final isDark = ThemeService.isDarkMode;
    final gameColor = _getGameBadgeColor(g.gameTag);
    final pendingReqCount = g.pendingRequests.length;
    final previewPrefix = g.lastMessageSenderName.trim().isNotEmpty
        ? '${g.lastMessageSenderName.trim()}: '
        : '';
    final previewText = g.lastMessage.trim().isNotEmpty
        ? '$previewPrefix${g.lastMessage.trim()}'
        : 'Tap to send text, voice messages & images';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: pendingReqCount > 0
              ? const Color(0xFFFFB300).withOpacity(0.6)
              : (g.isTeamGroup
                  ? const Color(0xFF10B981).withOpacity(0.45)
                  : ThemeService.border),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isDark ? 0.25 : 0.04),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _openGroupChat(g),
          onLongPress: () => _openGroupInfoSheet(g),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Stack(
                  children: [
                    Container(
                      width: 50,
                      height: 50,
                      decoration: BoxDecoration(
                        color: ThemeService.cardSecondary,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: g.isTeamGroup
                              ? const Color(0xFF10B981).withOpacity(0.6)
                              : neonCyan.withOpacity(0.5),
                          width: 1.4,
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: DmGroupAvatarWidget(
                          rawPhotoUrl: g.avatarUrl,
                          name: g.name,
                          size: 50,
                          isTeamGroup: g.isTeamGroup,
                        ),
                      ),
                    ),
                    Positioned(
                      bottom: 0,
                      right: 0,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: g.isTeamGroup
                              ? const Color(0xFF10B981)
                              : neonBlue,
                          shape: BoxShape.circle,
                          border:
                              Border.all(color: ThemeService.card, width: 1.5),
                        ),
                        child: Icon(
                          g.isTeamGroup
                              ? Icons.shield_rounded
                              : Icons.groups_rounded,
                          color: Colors.white,
                          size: 10,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              g.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: (g.isTeamGroup
                                      ? const Color(0xFF10B981)
                                      : gameColor)
                                  .withOpacity(0.18),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              g.isTeamGroup ? 'TEAM + FRIENDS' : g.gameTag,
                              style: TextStyle(
                                color: g.isTeamGroup
                                    ? const Color(0xFF10B981)
                                    : gameColor,
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        previewText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 12.5,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(
                            Icons.people_alt_outlined,
                            size: 12,
                            color: ThemeService.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '${g.memberCount} members',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (pendingReqCount > 0) ...[
                            const SizedBox(width: 8),
                            GestureDetector(
                              onTap: () => _openGroupInfoSheet(g),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color:
                                      const Color(0xFFFFB300).withOpacity(0.2),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  '$pendingReqCount join request${pendingReqCount > 1 ? 's' : ''}',
                                  style: const TextStyle(
                                    color: Color(0xFFFFB300),
                                    fontSize: 10,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      _formatTime(g.lastMessageTime),
                      style: TextStyle(
                        color: ThemeService.textSecondary.withOpacity(0.75),
                        fontSize: 11,
                      ),
                    ),
                    const SizedBox(height: 6),
                    InkWell(
                      onTap: () => _openGroupInfoSheet(g),
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: ThemeService.cardSecondary,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: ThemeService.border),
                        ),
                        child: const Icon(
                          Icons.group_add_outlined,
                          size: 15,
                          color: neonCyan,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDiscoverableGroupCard(DmGroupChat g) {
    final isDark = ThemeService.isDarkMode;
    final hasRequested = g.hasPendingRequestFrom(_effectiveMyId, _myAliases);
    final isRequesting = _requestingGroupIds.contains(g.id);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ThemeService.border, width: 1.1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isDark ? 0.2 : 0.03),
            blurRadius: 5,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _openGroupChat(g),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: DmGroupAvatarWidget(
                    rawPhotoUrl: g.avatarUrl,
                    name: g.name,
                    size: 46,
                    isTeamGroup: g.isTeamGroup,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              g.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 14.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF10B981).withOpacity(0.16),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              g.isTeamGroup ? 'TEAM GROUP' : 'GROUP',
                              style: const TextStyle(
                                color: Color(0xFF10B981),
                                fontSize: 8.5,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${g.memberCount} members • Friends outside 4-player roster can request to join',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: (hasRequested || isRequesting)
                      ? () => _openGroupChat(g)
                      : () => _sendJoinRequestToGroup(g),
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: hasRequested
                          ? ThemeService.cardSecondary
                          : neonBlue.withOpacity(0.18),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: hasRequested
                            ? ThemeService.border
                            : neonCyan.withOpacity(0.55),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          hasRequested
                              ? Icons.hourglass_top_rounded
                              : Icons.group_add_rounded,
                          color: hasRequested
                              ? ThemeService.textSecondary
                              : neonCyan,
                          size: 14,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          hasRequested
                              ? 'Requested'
                              : (isRequesting ? '...' : 'Join Chat'),
                          style: TextStyle(
                            color: hasRequested
                                ? ThemeService.textSecondary
                                : neonCyan,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    final isSearching = _searchQuery.isNotEmpty;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: ThemeService.card,
                shape: BoxShape.circle,
                border: Border.all(color: ThemeService.border),
              ),
              child: Icon(
                isSearching
                    ? Icons.person_search_rounded
                    : Icons.chat_bubble_outline_rounded,
                size: 50,
                color: neonCyan,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              isSearching ? 'No players or messages found' : 'no_messages_yet'.tr(),
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              isSearching
                  ? 'Try searching by username, display name, or user ID'
                  : 'start_conversation_desc'.tr(),
              textAlign: TextAlign.center,
              style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                ElevatedButton.icon(
                  onPressed: _openUserSearch,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: neonBlue,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    elevation: 0,
                  ),
                  icon: const Icon(Icons.edit_square, size: 18),
                  label: Text(
                    'new_message'.tr(),
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _openCreateGroupSheet,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: neonCyan,
                    side: BorderSide(color: neonCyan.withOpacity(0.55)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(Icons.group_add_rounded, size: 18),
                  label: const Text(
                    'Create Group',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchedUserCard(GamerUser u) {
    final rawGame = u.gameName.trim();
    final gameTag = rawGame.isNotEmpty
        ? (rawGame.toUpperCase().contains('PUBG') ? 'PUBG' : rawGame.toUpperCase())
        : 'PUBG';
    final gameColor = _getGameBadgeColor(gameTag);
    final isDark = ThemeService.isDarkMode;
    final displayTitle = u.displayName.trim().isNotEmpty
        ? u.displayName.trim()
        : (u.username.trim().isNotEmpty ? u.username.trim() : 'Gamer');

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ThemeService.border, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isDark ? 0.25 : 0.04),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _openChatWithUser(u),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    color: ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: ThemeService.border, width: 1.5),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: _buildPartnerAvatar(u.photoUrl, displayTitle, 50),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          displayTitle,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (u.isVerified) ...[
                        const SizedBox(width: 4),
                        const Icon(Icons.verified, color: neonCyan, size: 14),
                      ],
                      if (u.showMainGameRank) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: gameColor.withOpacity(0.18),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            gameTag,
                            style: TextStyle(
                              color: gameColor,
                              fontSize: 9.5,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: neonBlue.withOpacity(0.16),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: neonCyan.withOpacity(0.4)),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.chat_bubble_outline_rounded,
                          color: neonCyan, size: 14),
                      SizedBox(width: 4),
                      Text(
                        'Message',
                        style: TextStyle(
                          color: neonCyan,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildConversationCard(ChatConversation c) {
    final gameTag = c.otherUserGame.trim().isNotEmpty
        ? c.otherUserGame.trim().toUpperCase()
        : 'PUBG';
    final gameColor = _getGameBadgeColor(gameTag);
    final isDark = ThemeService.isDarkMode;

    return Dismissible(
      key: Key(c.otherUserId),
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) async {
        await _deleteConversation(c);
        return false;
      },
      background: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: const Color(0xFFFF4655),
          borderRadius: BorderRadius.circular(16),
        ),
        alignment: Alignment.centerRight,
        child: const Icon(Icons.delete_sweep_rounded, color: Colors.white, size: 28),
      ),
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: c.unreadCount > 0 ? neonBlue.withOpacity(0.5) : ThemeService.border,
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(isDark ? 0.25 : 0.04),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => GamerChatScreen(
                    otherUserId: c.otherUserId,
                    otherUserName: c.otherUserName,
                    otherUserPhoto: c.otherUserPhoto,
                    otherUserVerified: c.isVerified,
                  ),
                ),
              );
              _loadConversations();
            },
            onLongPress: () => _deleteConversation(c),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Stack(
                    children: [
                      Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                          color: ThemeService.cardSecondary,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: ThemeService.border, width: 1.5),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: _buildPartnerAvatar(
                            c.otherUserPhoto,
                            c.otherUserName,
                            50,
                          ),
                        ),
                      ),
                      if (c.isOnline)
                        Positioned(
                          bottom: 0,
                          right: 0,
                          child: Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              color: neonGreen,
                              shape: BoxShape.circle,
                              border: Border.all(color: ThemeService.card, width: 2),
                              boxShadow: [
                                BoxShadow(
                                  color: neonGreen.withOpacity(0.6),
                                  blurRadius: 4,
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(width: 12),

                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                c.otherUserName,
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: gameColor.withOpacity(0.18),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                gameTag,
                                style: TextStyle(
                                  color: gameColor,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 0.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          c.lastMessage.isNotEmpty ? c.lastMessage : 'Tap to chat',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: c.unreadCount > 0
                                ? ThemeService.textPrimary
                                : ThemeService.textSecondary,
                            fontSize: 13,
                            fontWeight:
                                c.unreadCount > 0 ? FontWeight.w600 : FontWeight.normal,
                          ),
                        ),
                      ],
                    ),
                  ),

                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        _formatTime(c.lastMessageTime),
                        style: TextStyle(
                          color: c.unreadCount > 0
                              ? neonCyan
                              : ThemeService.textSecondary.withOpacity(0.7),
                          fontSize: 11,
                          fontWeight:
                              c.unreadCount > 0 ? FontWeight.bold : FontWeight.normal,
                        ),
                      ),
                      if (c.unreadCount > 0) ...[
                        const SizedBox(height: 5),
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: neonBlue,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: neonBlue.withOpacity(0.5),
                                blurRadius: 6,
                              ),
                            ],
                          ),
                          child: Text(
                            '${c.unreadCount}',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPartnerAvatar(String rawPhotoUrl, String name, double size) {
    return _renderUserAvatarWidget(
      rawPhotoUrl: rawPhotoUrl,
      name: name,
      size: size,
    );
  }

  Widget _buildInitials(String name, double size) {
    return _buildAvatarInitialsWidget(name, size);
  }
}

Widget _renderUserAvatarWidget({
  required String rawPhotoUrl,
  required String name,
  required double size,
}) {
  final normalized = DirectMessageService.normalizeAvatarUrl(rawPhotoUrl);
  if (normalized.isEmpty) {
    return _buildAvatarInitialsWidget(name, size);
  }

  if (normalized.startsWith('preset:')) {
    final presetId = normalized.replaceFirst('preset:', '').trim().toLowerCase();
    IconData iconData = Icons.sports_esports_rounded;
    List<Color> gradientColors = const [Color(0xFF1E3A8A), Color(0xFF00E5FF)];

    switch (presetId) {
      case 'helmet':
        iconData = Icons.sports_motorsports_rounded;
        gradientColors = const [Color(0xFF1877F2), Color(0xFF00E5FF)];
        break;
      case 'controller':
      case 'skull':
        iconData = Icons.gamepad_rounded;
        gradientColors = const [Color(0xFF6D28D9), Color(0xFFEC4899)];
        break;
      case 'ninja':
      case 'shield':
        iconData = Icons.shield_rounded;
        gradientColors = const [Color(0xFF047857), Color(0xFF10B981)];
        break;
      case 'crown':
      case 'trophy':
        iconData = Icons.emoji_events_rounded;
        gradientColors = const [Color(0xFFB45309), Color(0xFFFBBF24)];
        break;
      case 'crosshair':
        iconData = Icons.gps_fixed_rounded;
        gradientColors = const [Color(0xFFBE123C), Color(0xFFFB7185)];
        break;
      default:
        iconData = Icons.sports_esports_rounded;
        gradientColors = const [Color(0xFF1E3A8A), Color(0xFF00E5FF)];
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: gradientColors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: Icon(
          iconData,
          color: Colors.white,
          size: size * 0.52,
        ),
      ),
    );
  }

  if (normalized.startsWith('data:image')) {
    try {
      final commaIdx = normalized.indexOf(',');
      if (commaIdx != -1) {
        final b64 = normalized.substring(commaIdx + 1).trim();
        final bytes = base64Decode(b64);
        return Image.memory(
          bytes,
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => _buildAvatarInitialsWidget(name, size),
        );
      }
    } catch (_) {
      return _buildAvatarInitialsWidget(name, size);
    }
  }

  if (normalized.startsWith('http://') || normalized.startsWith('https://')) {
    return CachedNetworkImage(
      imageUrl: normalized,
      width: size,
      height: size,
      fit: BoxFit.cover,
      placeholder: (_, __) => _buildAvatarInitialsWidget(name, size),
      errorWidget: (_, __, ___) => _buildAvatarInitialsWidget(name, size),
    );
  }

  return _buildAvatarInitialsWidget(name, size);
}

Widget _buildAvatarInitialsWidget(String name, double size) {
  final trimmed = name.trim();
  final initials = trimmed.isNotEmpty ? trimmed[0].toUpperCase() : '?';
  return Container(
    width: size,
    height: size,
    color: ThemeService.cardSecondary,
    child: Center(
      child: Text(
        initials,
        style: TextStyle(
          color: const Color(0xFF00E5FF),
          fontSize: size * 0.4,
          fontWeight: FontWeight.bold,
        ),
      ),
    ),
  );
}

// ============================================
// USER SEARCH SHEET (Adaptive Theme)
// ============================================
class _UserSearchSheet extends StatefulWidget {
  const _UserSearchSheet();

  @override
  State<_UserSearchSheet> createState() => _UserSearchSheetState();
}

class _UserSearchSheetState extends State<_UserSearchSheet> {
  final _controller = TextEditingController();
  final _dmService = DirectMessageService();
  final _socialService = GamerSocialService();
  List<GamerUser> _results = [];
  bool _searching = false;
  String _query = '';

  static const Color neonCyan = Color(0xFF00E5FF);

  Future<void> _search(String q) async {
    if (q.trim().isEmpty) {
      setState(() {
        _results = [];
        _searching = false;
      });
      return;
    }
    setState(() {
      _searching = true;
      _query = q;
    });
    final myAuthUid = GamerAuthService().currentUid ?? '';
    final myGamerUid = GamerAuthService().currentGamer?.uid ?? '';
    final effectiveMyUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;

    List<GamerUser> results = await _dmService.searchRegisteredUsers(
      q,
      currentUserId: effectiveMyUid,
    );
    if (results.isEmpty) {
      results = await _socialService.searchUsers(q);
    }
    if (!mounted) return;
    final myAliases = await _dmService.getUserAliases(effectiveMyUid);
    final filtered = results.where((u) {
      final uId = u.uid.toLowerCase();
      return !myAliases.any((a) => a.toLowerCase() == uId);
    }).toList();
    setState(() {
      _results = filtered;
      _searching = false;
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: MediaQuery.of(context).size.height * 0.85,
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: Column(
        children: [
          Container(
            width: 44,
            height: 4.5,
            margin: const EdgeInsets.only(top: 12),
            decoration: BoxDecoration(
              color: ThemeService.textSecondary.withOpacity(0.3),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 8),
            child: Row(
              children: [
                const Icon(Icons.person_search, color: neonCyan, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'new_message'.tr(),
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close, color: ThemeService.textSecondary, size: 22),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Container(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: ThemeService.cardSecondary,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: ThemeService.border),
              ),
              child: TextField(
                controller: _controller,
                autofocus: true,
                style: TextStyle(color: ThemeService.textPrimary, fontSize: 14),
                decoration: InputDecoration(
                  hintText: 'search_users_hint'.tr(),
                  hintStyle: TextStyle(
                    color: ThemeService.textSecondary.withOpacity(0.6),
                    fontSize: 13,
                  ),
                  prefixIcon: Icon(
                    Icons.search,
                    color: ThemeService.textSecondary,
                    size: 20,
                  ),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onChanged: _search,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _searching
                ? const Center(
                    child: CircularProgressIndicator(color: neonCyan),
                  )
                : _results.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(
                            _query.isEmpty
                                ? 'type_to_search_users'.tr()
                                : 'no_users_found'.tr(),
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 14,
                            ),
                          ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: _results.length,
                        itemBuilder: (context, i) {
                          final u = _results[i];
                          final displayName = u.displayName.trim().isNotEmpty
                              ? u.displayName.trim()
                              : (u.username.trim().isNotEmpty
                                  ? u.username.trim()
                                  : 'Gamer');
                          return ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 4,
                            ),
                            onTap: () => Navigator.pop(context, u),
                            leading: Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: ThemeService.cardSecondary,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: ThemeService.border,
                                  width: 1.2,
                                ),
                              ),
                              child: ClipOval(
                                child: _renderUserAvatarWidget(
                                  rawPhotoUrl: u.photoUrl,
                                  name: displayName,
                                  size: 44,
                                ),
                              ),
                            ),
                            title: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    displayName,
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                      color: ThemeService.textPrimary,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (u.isVerified) ...[
                                  const SizedBox(width: 4),
                                  const Icon(Icons.verified, color: neonCyan, size: 14),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
