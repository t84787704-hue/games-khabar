// ===============================================================================
// DM GROUP SHEETS — Create Group, Add/Invite Friends, Group Info & Join Requests
// File: lib/screens/dm_group_sheets.dart
// ===============================================================================

import 'dart:async';
import 'dart:convert';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../models/gamer_user_model.dart';
import '../services/direct_message_service.dart';
import '../services/dm_group_chat_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/gamer_social_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import 'gamer_profile_screen.dart';
import 'team_profile_screen.dart';

class DmGroupAvatarWidget extends StatelessWidget {
  final String rawPhotoUrl;
  final String name;
  final double size;
  final bool isTeamGroup;

  const DmGroupAvatarWidget({
    super.key,
    required this.rawPhotoUrl,
    required this.name,
    required this.size,
    this.isTeamGroup = false,
  });

  @override
  Widget build(BuildContext context) {
    final normalized = DirectMessageService.normalizeAvatarUrl(rawPhotoUrl);
    if (normalized.isEmpty) {
      return _buildFallback(size);
    }

    if (normalized.startsWith('preset:')) {
      final presetId =
          normalized.replaceFirst('preset:', '').trim().toLowerCase();
      IconData iconData =
          isTeamGroup ? Icons.shield_rounded : Icons.groups_rounded;
      List<Color> gradientColors = isTeamGroup
          ? const [Color(0xFF047857), Color(0xFF10B981)]
          : const [Color(0xFF1877F2), Color(0xFF00E5FF)];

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
          break;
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
          child: Icon(iconData, color: Colors.white, size: size * 0.52),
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
            errorBuilder: (_, __, ___) => _buildFallback(size),
          );
        }
      } catch (_) {
        return _buildFallback(size);
      }
    }

    if (normalized.startsWith('http://') || normalized.startsWith('https://')) {
      return CachedNetworkImage(
        imageUrl: normalized,
        width: size,
        height: size,
        fit: BoxFit.cover,
        placeholder: (_, __) => _buildFallback(size),
        errorWidget: (_, __, ___) => _buildFallback(size),
      );
    }

    return _buildFallback(size);
  }

  Widget _buildFallback(double s) {
    final trimmed = name.trim();
    final initials = trimmed.isNotEmpty ? trimmed[0].toUpperCase() : 'G';
    return Container(
      width: s,
      height: s,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: isTeamGroup
              ? const [Color(0xFF065F46), Color(0xFF10B981)]
              : const [Color(0xFF1E3A8A), Color(0xFF00E5FF)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: Text(
          initials,
          style: TextStyle(
            color: Colors.white,
            fontSize: s * 0.4,
            fontWeight: FontWeight.w900,
          ),
        ),
      ),
    );
  }
}

// ===============================================================================
// 1. CREATE CUSTOM GROUP SHEET
// ===============================================================================
class DmCreateGroupSheet extends StatefulWidget {
  const DmCreateGroupSheet({super.key});

  @override
  State<DmCreateGroupSheet> createState() => _DmCreateGroupSheetState();
}

class _DmCreateGroupSheetState extends State<DmCreateGroupSheet> {
  final _nameController = TextEditingController();
  final _descController = TextEditingController();
  final _searchController = TextEditingController();
  final _groupService = DmGroupChatService();
  final _dmService = DirectMessageService();
  final _socialService = GamerSocialService();

  String _selectedGameTag = 'SQUAD';
  String _selectedPreset = 'preset:controller';
  List<GamerUser> _suggestedUsers = [];
  List<GamerUser> _searchResults = [];
  final Map<String, GamerUser> _selectedFriendsByUuid = {};
  bool _loadingSuggested = true;
  bool _searching = false;
  bool _creating = false;
  Timer? _debounce;

  static const Color neonBlue = Color(0xFF1877F2);
  static const Color neonCyan = Color(0xFF00E5FF);
  static const Color neonGreen = Color(0xFF00FF88);

  static const List<String> _gameTags = [
    'SQUAD',
    'FREE FIRE',
    'PUBG',
    'CUSTOM',
  ];

  static const List<Map<String, String>> _presets = [
    {'id': 'preset:controller', 'label': 'Squad'},
    {'id': 'preset:shield', 'label': 'Clan'},
    {'id': 'preset:trophy', 'label': 'Pro'},
    {'id': 'preset:helmet', 'label': 'Tactical'},
    {'id': 'preset:crosshair', 'label': 'Sniper'},
  ];

  @override
  void initState() {
    super.initState();
    _loadSuggested();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _nameController.dispose();
    _descController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadSuggested() async {
    final myUid = GamerAuthService().currentGamer?.uid ??
        GamerAuthService().currentUid ??
        '';
    final list = await _groupService.getSuggestedFriendsAndContacts(myUid);
    if (!mounted) return;
    setState(() {
      _suggestedUsers = list;
      _loadingSuggested = false;
    });
  }

  void _onSearchChanged(String val) {
    final q = val.trim();
    _debounce?.cancel();
    if (q.isEmpty) {
      setState(() {
        _searchResults = [];
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      final myUid = GamerAuthService().currentGamer?.uid ??
          GamerAuthService().currentUid ??
          '';
      var res = await _dmService.searchRegisteredUsers(
        q,
        currentUserId: myUid,
      );
      if (res.isEmpty) {
        res = await _socialService.searchUsers(q);
      }
      if (!mounted) return;
      setState(() {
        _searchResults = res;
        _searching = false;
      });
    });
  }

  void _toggleSelectUser(GamerUser u) {
    final uKey = SupabaseService.toUuid(u.uid).toLowerCase();
    setState(() {
      if (_selectedFriendsByUuid.containsKey(uKey)) {
        _selectedFriendsByUuid.remove(uKey);
      } else {
        _selectedFriendsByUuid[uKey] = u;
      }
    });
  }

  Future<void> _handleCreateGroup() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter a group name.'),
          backgroundColor: Color(0xFFFF4655),
        ),
      );
      return;
    }

    setState(() => _creating = true);
    try {
      final created = await _groupService.createCustomGroup(
        name: name,
        description: _descController.text.trim(),
        gameTag: _selectedGameTag,
        avatarUrl: _selectedPreset,
        initialFriends: _selectedFriendsByUuid.values.toList(),
      );
      if (!mounted) return;
      Navigator.pop(context, created);
    } catch (e) {
      if (!mounted) return;
      setState(() => _creating = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to create group: $e'),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final displayUsers = _searchController.text.trim().isNotEmpty
        ? _searchResults
        : _suggestedUsers;

    return Container(
      height: MediaQuery.of(context).size.height * 0.88,
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        children: [
          Container(
            width: 42,
            height: 4.5,
            margin: const EdgeInsets.only(top: 12),
            decoration: BoxDecoration(
              color: ThemeService.textSecondary.withOpacity(0.3),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(
              children: [
                const Icon(Icons.group_add_rounded, color: neonCyan, size: 24),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Create New Group Chat',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      Text(
                        'Add friends & share text, voice notes, and images',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close, color: ThemeService.textSecondary),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              children: [
                // Avatar Preset + Group Name Row
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: DmGroupAvatarWidget(
                        rawPhotoUrl: _selectedPreset,
                        name: _nameController.text.trim().isNotEmpty
                            ? _nameController.text.trim()
                            : 'G',
                        size: 56,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: BoxDecoration(
                          color: ThemeService.cardSecondary,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: ThemeService.border),
                        ),
                        child: TextField(
                          controller: _nameController,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 14.5,
                          ),
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            hintText: 'Group Name (e.g. Night Squad, Customs)',
                            hintStyle: TextStyle(
                              color:
                                  ThemeService.textSecondary.withOpacity(0.6),
                              fontSize: 13,
                              fontWeight: FontWeight.normal,
                            ),
                            border: InputBorder.none,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                // Avatar Icon Presets
                SizedBox(
                  height: 36,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _presets.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (context, idx) {
                      final p = _presets[idx];
                      final isSelected = _selectedPreset == p['id'];
                      return InkWell(
                        onTap: () =>
                            setState(() => _selectedPreset = p['id']!),
                        borderRadius: BorderRadius.circular(18),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? neonBlue.withOpacity(0.2)
                                : ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: isSelected ? neonCyan : ThemeService.border,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ClipOval(
                                child: DmGroupAvatarWidget(
                                  rawPhotoUrl: p['id']!,
                                  name: p['label']!,
                                  size: 18,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                p['label']!,
                                style: TextStyle(
                                  color: isSelected
                                      ? neonCyan
                                      : ThemeService.textSecondary,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 10),
                // Optional Description + Game Tag
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: ThemeService.border),
                  ),
                  child: TextField(
                    controller: _descController,
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 13,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Group description or rules (optional)',
                      hintStyle: TextStyle(
                        color: ThemeService.textSecondary.withOpacity(0.6),
                        fontSize: 12.5,
                      ),
                      border: InputBorder.none,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: _gameTags.map((tag) {
                    final selected = _selectedGameTag == tag;
                    return ChoiceChip(
                      label: Text(
                        tag,
                        style: TextStyle(
                          color: selected
                              ? Colors.white
                              : ThemeService.textSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      selected: selected,
                      selectedColor: neonBlue,
                      backgroundColor: ThemeService.cardSecondary,
                      onSelected: (_) =>
                          setState(() => _selectedGameTag = tag),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'INVITE / ADD FRIENDS (${_selectedFriendsByUuid.length} selected)',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                      ),
                    ),
                    if (_selectedFriendsByUuid.isNotEmpty)
                      TextButton(
                        onPressed: () =>
                            setState(() => _selectedFriendsByUuid.clear()),
                        style: TextButton.styleFrom(
                          minimumSize: Size.zero,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text(
                          'Clear',
                          style: TextStyle(color: neonCyan, fontSize: 12),
                        ),
                      ),
                  ],
                ),
                if (_selectedFriendsByUuid.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 36,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: _selectedFriendsByUuid.values.map((u) {
                        final label = u.displayName.trim().isNotEmpty
                            ? u.displayName.trim()
                            : (u.username.trim().isNotEmpty
                                ? u.username.trim()
                                : 'Gamer');
                        return Container(
                          margin: const EdgeInsets.only(right: 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: neonBlue.withOpacity(0.18),
                            borderRadius: BorderRadius.circular(18),
                            border:
                                Border.all(color: neonCyan.withOpacity(0.5)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                label,
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(width: 6),
                              GestureDetector(
                                onTap: () => _toggleSelectUser(u),
                                child: const Icon(
                                  Icons.close_rounded,
                                  size: 15,
                                  color: neonCyan,
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                // Search Bar for Friends / Players
                Container(
                  height: 42,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(21),
                    border: Border.all(color: ThemeService.border),
                  ),
                  child: TextField(
                    controller: _searchController,
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 13.5,
                    ),
                    onChanged: _onSearchChanged,
                    decoration: InputDecoration(
                      hintText: 'Search friends or players by name / username...',
                      hintStyle: TextStyle(
                        color: ThemeService.textSecondary.withOpacity(0.6),
                        fontSize: 12.5,
                      ),
                      prefixIcon: Icon(
                        Icons.search,
                        size: 19,
                        color: ThemeService.textSecondary,
                      ),
                      border: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                if (_loadingSuggested || _searching)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: CircularProgressIndicator(color: neonCyan),
                    ),
                  )
                else if (displayUsers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: Text(
                        'No players found. You can also add friends after creating the group.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  )
                else
                  ...displayUsers.map((u) {
                    final uKey = SupabaseService.toUuid(u.uid).toLowerCase();
                    final isSelected = _selectedFriendsByUuid.containsKey(uKey);
                    final displayName = u.displayName.trim().isNotEmpty
                        ? u.displayName.trim()
                        : (u.username.trim().isNotEmpty
                            ? u.username.trim()
                            : 'Gamer');
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? neonBlue.withOpacity(0.12)
                            : ThemeService.cardSecondary,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isSelected ? neonCyan : ThemeService.border,
                        ),
                      ),
                      child: ListTile(
                        dense: true,
                        onTap: () => _toggleSelectUser(u),
                        leading: ClipOval(
                          child: DmGroupAvatarWidget(
                            rawPhotoUrl: u.photoUrl,
                            name: displayName,
                            size: 38,
                          ),
                        ),
                        title: Text(
                          displayName,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: u.username.trim().isNotEmpty
                            ? Text(
                                '@${u.username.trim()}',
                                style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontSize: 11.5,
                                ),
                              )
                            : null,
                        trailing: Icon(
                          isSelected
                              ? Icons.check_circle_rounded
                              : Icons.add_circle_outline_rounded,
                          color: isSelected
                              ? neonGreen
                              : ThemeService.textSecondary,
                          size: 22,
                        ),
                      ),
                    );
                  }),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton.icon(
                  onPressed: _creating ? null : _handleCreateGroup,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: neonBlue,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  icon: _creating
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.check_rounded, size: 20),
                  label: Text(
                    _creating
                        ? 'Creating Group...'
                        : 'Create Group (${_selectedFriendsByUuid.length + 1} Members)',
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 14.5,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ===============================================================================
// 2. ADD / INVITE FRIENDS TO EXISTING GROUP SHEET (TEAM OR CUSTOM GROUP)
// ===============================================================================
class DmAddGroupMembersSheet extends StatefulWidget {
  final DmGroupChat group;

  const DmAddGroupMembersSheet({
    super.key,
    required this.group,
  });

  @override
  State<DmAddGroupMembersSheet> createState() => _DmAddGroupMembersSheetState();
}

class _DmAddGroupMembersSheetState extends State<DmAddGroupMembersSheet> {
  final _searchController = TextEditingController();
  final _groupService = DmGroupChatService();
  final _dmService = DirectMessageService();
  final _socialService = GamerSocialService();

  List<GamerUser> _suggestedUsers = [];
  List<GamerUser> _searchResults = [];
  final Map<String, GamerUser> _selectedByUuid = {};
  bool _loading = true;
  bool _searching = false;
  bool _saving = false;
  Timer? _debounce;

  static const Color neonBlue = Color(0xFF1877F2);
  static const Color neonCyan = Color(0xFF00E5FF);
  static const Color neonGreen = Color(0xFF00FF88);

  @override
  void initState() {
    super.initState();
    _loadContacts();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadContacts() async {
    final myUid = GamerAuthService().currentGamer?.uid ??
        GamerAuthService().currentUid ??
        '';
    final contacts = await _groupService.getSuggestedFriendsAndContacts(myUid);
    if (!mounted) return;
    setState(() {
      _suggestedUsers = contacts
          .where((u) => !widget.group.isUserMember(u.uid))
          .toList();
      _loading = false;
    });
  }

  void _onSearchChanged(String val) {
    final q = val.trim();
    _debounce?.cancel();
    if (q.isEmpty) {
      setState(() {
        _searchResults = [];
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      final myUid = GamerAuthService().currentGamer?.uid ??
          GamerAuthService().currentUid ??
          '';
      var res = await _dmService.searchRegisteredUsers(q, currentUserId: myUid);
      if (res.isEmpty) {
        res = await _socialService.searchUsers(q);
      }
      if (!mounted) return;
      setState(() {
        _searchResults =
            res.where((u) => !widget.group.isUserMember(u.uid)).toList();
        _searching = false;
      });
    });
  }

  void _toggleUser(GamerUser u) {
    final uKey = SupabaseService.toUuid(u.uid).toLowerCase();
    setState(() {
      if (_selectedByUuid.containsKey(uKey)) {
        _selectedByUuid.remove(uKey);
      } else {
        _selectedByUuid[uKey] = u;
      }
    });
  }

  Future<void> _confirmAdd() async {
    if (_selectedByUuid.isEmpty) return;
    setState(() => _saving = true);
    final myUid = GamerAuthService().currentGamer?.uid ??
        GamerAuthService().currentUid ??
        '';
    final updated = await _groupService.addMembersToGroup(
      groupId: widget.group.id,
      usersToAdd: _selectedByUuid.values.toList(),
      addedByUserId: myUid,
    );
    if (!mounted) return;
    Navigator.pop(context, updated);
  }

  @override
  Widget build(BuildContext context) {
    final usersToShow = _searchController.text.trim().isNotEmpty
        ? _searchResults
        : _suggestedUsers;

    return Container(
      height: MediaQuery.of(context).size.height * 0.8,
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        children: [
          Container(
            width: 42,
            height: 4.5,
            margin: const EdgeInsets.only(top: 12),
            decoration: BoxDecoration(
              color: ThemeService.textSecondary.withOpacity(0.3),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(
              children: [
                const Icon(
                  Icons.person_add_alt_1_rounded,
                  color: neonCyan,
                  size: 24,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Add Friends to ${widget.group.name}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      Text(
                        widget.group.isTeamGroup
                            ? 'Team groups support non-team friends beyond the 4-player match roster!'
                            : 'Select friends or players to add to this group chat',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close, color: ThemeService.textSecondary),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Container(
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: ThemeService.cardSecondary,
                borderRadius: BorderRadius.circular(21),
                border: Border.all(color: ThemeService.border),
              ),
              child: TextField(
                controller: _searchController,
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 13.5,
                ),
                onChanged: _onSearchChanged,
                decoration: InputDecoration(
                  hintText: 'Search friends by name or @username...',
                  hintStyle: TextStyle(
                    color: ThemeService.textSecondary.withOpacity(0.6),
                    fontSize: 12.5,
                  ),
                  prefixIcon: Icon(
                    Icons.search,
                    size: 19,
                    color: ThemeService.textSecondary,
                  ),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
          ),
          Expanded(
            child: (_loading || _searching)
                ? const Center(
                    child: CircularProgressIndicator(color: neonCyan),
                  )
                : usersToShow.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            'No matching players found outside this group.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        itemCount: usersToShow.length,
                        itemBuilder: (context, i) {
                          final u = usersToShow[i];
                          final uKey =
                              SupabaseService.toUuid(u.uid).toLowerCase();
                          final selected = _selectedByUuid.containsKey(uKey);
                          final displayName = u.displayName.trim().isNotEmpty
                              ? u.displayName.trim()
                              : (u.username.trim().isNotEmpty
                                  ? u.username.trim()
                                  : 'Gamer');
                          return Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            decoration: BoxDecoration(
                              color: selected
                                  ? neonBlue.withOpacity(0.14)
                                  : ThemeService.cardSecondary,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color:
                                    selected ? neonCyan : ThemeService.border,
                              ),
                            ),
                            child: ListTile(
                              onTap: () => _toggleUser(u),
                              leading: ClipOval(
                                child: DmGroupAvatarWidget(
                                  rawPhotoUrl: u.photoUrl,
                                  name: displayName,
                                  size: 40,
                                ),
                              ),
                              title: Text(
                                displayName,
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                              subtitle: Text(
                                u.username.trim().isNotEmpty
                                    ? '@${u.username.trim()}'
                                    : 'Friend / Ally',
                                style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontSize: 11.5,
                                ),
                              ),
                              trailing: Icon(
                                selected
                                    ? Icons.check_circle_rounded
                                    : Icons.add_circle_outline_rounded,
                                color: selected
                                    ? neonGreen
                                    : ThemeService.textSecondary,
                                size: 22,
                              ),
                            ),
                          );
                        },
                      ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton.icon(
                  onPressed:
                      (_selectedByUuid.isEmpty || _saving) ? null : _confirmAdd,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: neonBlue,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.person_add_alt_1_rounded, size: 19),
                  label: Text(
                    _saving
                        ? 'Adding...'
                        : 'Add Selected Friends (${_selectedByUuid.length})',
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ===============================================================================
// 3. GROUP INFO, MEMBERS & PENDING JOIN REQUESTS SHEET
// ===============================================================================
class DmGroupInfoSheet extends StatefulWidget {
  final DmGroupChat initialGroup;
  final String currentUserId;
  final Set<String> currentUserAliases;
  final ValueChanged<DmGroupChat>? onGroupUpdated;
  final VoidCallback? onLeftGroup;

  const DmGroupInfoSheet({
    super.key,
    required this.initialGroup,
    required this.currentUserId,
    this.currentUserAliases = const {},
    this.onGroupUpdated,
    this.onLeftGroup,
  });

  @override
  State<DmGroupInfoSheet> createState() => _DmGroupInfoSheetState();
}

class _DmGroupInfoSheetState extends State<DmGroupInfoSheet> {
  final _groupService = DmGroupChatService();
  late DmGroupChat _group;
  bool _processingAction = false;

  static const Color neonBlue = Color(0xFF1877F2);
  static const Color neonCyan = Color(0xFF00E5FF);
  static const Color neonGreen = Color(0xFF00FF88);

  @override
  void initState() {
    super.initState();
    _group = _groupService.getCachedGroup(widget.initialGroup.id) ??
        widget.initialGroup;
  }

  Future<void> _openAddFriends() async {
    final updated = await showModalBottomSheet<DmGroupChat>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DmAddGroupMembersSheet(group: _group),
    );
    if (updated != null && mounted) {
      setState(() => _group = updated);
      widget.onGroupUpdated?.call(updated);
    }
  }

  Future<void> _approveRequest(DmGroupJoinRequest req) async {
    setState(() => _processingAction = true);
    final updated = await _groupService.approveJoinRequest(
      groupId: _group.id,
      requesterId: req.userId,
      approverId: widget.currentUserId,
    );
    if (!mounted) return;
    setState(() {
      _processingAction = false;
      if (updated != null) _group = updated;
    });
    if (updated != null) {
      widget.onGroupUpdated?.call(updated);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Approved ${req.displayName} to join ${_group.name}!'),
          backgroundColor: const Color(0xFF00C853),
        ),
      );
    }
  }

  Future<void> _rejectRequest(DmGroupJoinRequest req) async {
    setState(() => _processingAction = true);
    final updated = await _groupService.rejectJoinRequest(
      groupId: _group.id,
      requesterId: req.userId,
      actorId: widget.currentUserId,
    );
    if (!mounted) return;
    setState(() {
      _processingAction = false;
      if (updated != null) _group = updated;
    });
    if (updated != null) {
      widget.onGroupUpdated?.call(updated);
    }
  }

  Future<void> _removeMember(DmGroupMember member) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Remove ${member.displayName}?',
          style: TextStyle(
            color: ThemeService.textPrimary,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
        content: Text(
          'Remove ${member.displayName} from ${_group.name}?',
          style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: TextStyle(color: ThemeService.textSecondary),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    final updated = await _groupService.removeOrLeaveMember(
      groupId: _group.id,
      targetUserId: member.userId,
      actorUserId: widget.currentUserId,
      isLeavingSelf: false,
    );
    if (!mounted) return;
    if (updated != null) {
      setState(() => _group = updated);
      widget.onGroupUpdated?.call(updated);
    }
  }

  Future<void> _leaveGroup() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Leave ${_group.name}?',
          style: TextStyle(
            color: ThemeService.textPrimary,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
        content: Text(
          'You can request to rejoin or be added back by group members anytime.',
          style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: TextStyle(color: ThemeService.textSecondary),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Leave Group'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    await _groupService.removeOrLeaveMember(
      groupId: _group.id,
      targetUserId: widget.currentUserId,
      actorUserId: widget.currentUserId,
      isLeavingSelf: true,
    );
    if (!mounted) return;
    Navigator.pop(context);
    widget.onLeftGroup?.call();
  }

  @override
  Widget build(BuildContext context) {
    final isMember = _group.isUserMember(
      widget.currentUserId,
      widget.currentUserAliases,
    );
    final canApproveOrManage = _group.isUserAdminOrCanApprove(
      widget.currentUserId,
      widget.currentUserAliases,
    );
    final isLeaderOrCreator = _group.isUserLeaderOrCreator(
      widget.currentUserId,
      widget.currentUserAliases,
    );

    final rosterCount =
        _group.members.where((m) => m.isOfficialTeamRoster).length;
    final extraFriendsCount = _group.members.length - rosterCount;

    return Container(
      height: MediaQuery.of(context).size.height * 0.85,
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        children: [
          Container(
            width: 42,
            height: 4.5,
            margin: const EdgeInsets.only(top: 12),
            decoration: BoxDecoration(
              color: ThemeService.textSecondary.withOpacity(0.3),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: DmGroupAvatarWidget(
                    rawPhotoUrl: _group.avatarUrl,
                    name: _group.name,
                    size: 48,
                    isTeamGroup: _group.isTeamGroup,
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
                              _group.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 17,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: (_group.isTeamGroup
                                      ? const Color(0xFF10B981)
                                      : neonBlue)
                                  .withOpacity(0.18),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              _group.isTeamGroup
                                  ? 'TEAM + FRIENDS'
                                  : 'CUSTOM GROUP',
                              style: TextStyle(
                                color: _group.isTeamGroup
                                    ? const Color(0xFF10B981)
                                    : neonCyan,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _group.isTeamGroup
                            ? '${_group.memberCount} Members ($rosterCount Roster + $extraFriendsCount Friends) • ${_group.gameTag}'
                            : '${_group.memberCount} Members • ${_group.gameTag}',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close, color: ThemeService.textSecondary),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
              children: [
                if (_group.description.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.all(12),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: ThemeService.cardSecondary,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: ThemeService.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _group.description,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 12.5,
                            height: 1.35,
                          ),
                        ),
                        if (_group.isTeamGroup) ...[
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              const Icon(
                                Icons.info_outline_rounded,
                                size: 14,
                                color: neonCyan,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Open beyond the 4-member match roster: non-team friends can join or be added by team members.',
                                  style: TextStyle(
                                    color: neonCyan.withOpacity(0.95),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),

                // Action Row: Add Friends + View Team Profile (if team group)
                Row(
                  children: [
                    if (isMember)
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _openAddFriends,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: neonBlue,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          icon: const Icon(
                            Icons.person_add_alt_1_rounded,
                            size: 18,
                          ),
                          label: const Text(
                            'Add / Invite Friends',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                    if (_group.isTeamGroup &&
                        (_group.teamId ?? '').trim().isNotEmpty) ...[
                      if (isMember) const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(context);
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => TeamProfileScreen(
                                  teamId: _group.teamId!.trim(),
                                ),
                              ),
                            );
                          },
                          style: OutlinedButton.styleFrom(
                            foregroundColor: neonCyan,
                            side:
                                BorderSide(color: neonCyan.withOpacity(0.45)),
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          icon: const Icon(Icons.shield_outlined, size: 18),
                          label: const Text(
                            'Team Profile',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),

                const SizedBox(height: 16),

                // Pending Join Requests Section
                if (_group.pendingRequests.isNotEmpty) ...[
                  Row(
                    children: [
                      const Icon(
                        Icons.notification_important_rounded,
                        color: Color(0xFFFFB300),
                        size: 18,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'PENDING JOIN REQUESTS (${_group.pendingRequests.length})',
                        style: const TextStyle(
                          color: Color(0xFFFFB300),
                          fontSize: 12,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ..._group.pendingRequests.map((req) {
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFB300).withOpacity(0.1),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: const Color(0xFFFFB300).withOpacity(0.45),
                        ),
                      ),
                      child: Row(
                        children: [
                          ClipOval(
                            child: DmGroupAvatarWidget(
                              rawPhotoUrl: req.avatarUrl,
                              name: req.displayName,
                              size: 40,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  req.displayName,
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14,
                                  ),
                                ),
                                Text(
                                  req.message.isNotEmpty
                                      ? req.message
                                      : 'Requested to join group chat',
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
                          if (canApproveOrManage) ...[
                            IconButton(
                              tooltip: 'Approve Request',
                              onPressed: _processingAction
                                  ? null
                                  : () => _approveRequest(req),
                              icon: const Icon(
                                Icons.check_circle_rounded,
                                color: Color(0xFF00C853),
                                size: 26,
                              ),
                            ),
                            IconButton(
                              tooltip: 'Decline Request',
                              onPressed: _processingAction
                                  ? null
                                  : () => _rejectRequest(req),
                              icon: const Icon(
                                Icons.cancel_rounded,
                                color: Color(0xFFFF4655),
                                size: 26,
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  }),
                  const SizedBox(height: 12),
                ],

                // Group Members List Header
                Text(
                  'GROUP MEMBERS (${_group.members.length})',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 8),

                ..._group.members.map((member) {
                  final isMe = widget.currentUserAliases.any(
                        (a) =>
                            a.toLowerCase() == member.userId.toLowerCase(),
                      ) ||
                      member.userId.toLowerCase() ==
                          widget.currentUserId.toLowerCase();

                  final canRemoveThisMember = !isMe &&
                      ((isLeaderOrCreator && member.role != 'leader') ||
                          (canApproveOrManage && !member.isOfficialTeamRoster));

                  final Color badgeColor = member.role == 'leader' ||
                          member.role == 'creator'
                      ? const Color(0xFFFFB300)
                      : (member.isOfficialTeamRoster
                          ? const Color(0xFF10B981)
                          : neonCyan);

                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: ThemeService.cardSecondary,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isMe
                            ? neonCyan.withOpacity(0.45)
                            : ThemeService.border,
                      ),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 2,
                      ),
                      onTap: () {
                        if (member.userId.trim().isEmpty) return;
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => GamerProfileScreen(
                              userId: member.userId.trim(),
                            ),
                          ),
                        );
                      },
                      leading: ClipOval(
                        child: DmGroupAvatarWidget(
                          rawPhotoUrl: member.avatarUrl,
                          name: member.displayName,
                          size: 40,
                        ),
                      ),
                      title: Row(
                        children: [
                          Flexible(
                            child: Text(
                              member.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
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
                              color: badgeColor.withOpacity(0.16),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              member.roleBadgeLabel,
                              style: TextStyle(
                                color: badgeColor,
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          if (isMe) ...[
                            const SizedBox(width: 5),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: neonGreen.withOpacity(0.18),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'YOU',
                                style: TextStyle(
                                  color: neonGreen,
                                  fontSize: 8.5,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      subtitle: Text(
                        member.isOfficialTeamRoster
                            ? 'Official Team Roster Member'
                            : 'Group Member / Friend',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                      trailing: canRemoveThisMember
                          ? IconButton(
                              tooltip: 'Remove from Group',
                              icon: const Icon(
                                Icons.person_remove_outlined,
                                color: Color(0xFFFF4655),
                                size: 20,
                              ),
                              onPressed: () => _removeMember(member),
                            )
                          : null,
                    ),
                  );
                }),

                if (isMember) ...[
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    onPressed: _leaveGroup,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFFF4655),
                      side: BorderSide(
                        color: const Color(0xFFFF4655).withOpacity(0.5),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.exit_to_app_rounded, size: 19),
                    label: const Text(
                      'Leave Group Chat',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
