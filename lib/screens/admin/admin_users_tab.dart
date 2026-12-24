// ===============================================================================
// ADMIN USERS MANAGEMENT TAB — Search, Banning, Host Roles, Coins & Demo Manager
// ===============================================================================

import 'dart:async';
import 'package:flutter/material.dart';
import '../../models/gamer_user_model.dart';
import '../../services/demo_accounts_service.dart';
import '../../services/supabase_service.dart';
import '../../services/theme_service.dart';
import '../../services/tournament_host_service.dart';
import '../../widgets/gamer_avatar.dart';
import '../../widgets/tournament_host_badge.dart';
import '../gamer_profile_screen.dart';

class AdminUsersTab extends StatefulWidget {
  const AdminUsersTab({super.key});

  @override
  State<AdminUsersTab> createState() => AdminUsersTabState();
}

class AdminUsersTabState extends State<AdminUsersTab> {
  final TextEditingController _searchController = TextEditingController();
  String _userSearchQuery = '';
  bool _isSeedingDemo = false;
  bool _isDeletingDemo = false;

  // Strictly verified from `profiles.role == 'admin'` (never client-only email check)
  String _callerProfileRole = TournamentHostService.roleUser;
  final Map<String, String> _profileRolesByUserId = {};
  final Set<String> _fetchedProfileRoleIds = {};
  final Set<String> _updatingHostUserIds = {};
  List<String> _latestVisibleUserIds = const [];
  bool _isLoadingRoles = false;

  bool get _callerIsProfileAdmin =>
      TournamentHostService.isAdminRole(_callerProfileRole);

  @override
  void initState() {
    super.initState();
    _callerProfileRole =
        TournamentHostService.instance.currentUserRoleNotifier.value;
    TournamentHostService.instance.currentUserRoleNotifier
        .addListener(_onCallerRoleChanged);
    unawaited(_refreshCallerAdminRole());
  }

  @override
  void dispose() {
    TournamentHostService.instance.currentUserRoleNotifier
        .removeListener(_onCallerRoleChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onCallerRoleChanged() {
    if (!mounted) return;
    final next = TournamentHostService.instance.currentUserRoleNotifier.value;
    if (_callerProfileRole != next) {
      setState(() => _callerProfileRole = next);
    }
  }

  Future<void> _refreshCallerAdminRole() async {
    final liveRole = await TournamentHostService.instance
        .fetchCurrentUserRole(forceRefresh: true);
    if (!mounted) return;
    if (_callerProfileRole != liveRole) {
      setState(() => _callerProfileRole = liveRole);
    }
  }

  void _scheduleMissingRolesLoad(List<GamerUser> users) {
    final ids = users
        .map((u) => u.uid.trim())
        .where((id) => id.isNotEmpty)
        .toList();
    _latestVisibleUserIds = ids;

    final missing =
        ids.where((id) => !_fetchedProfileRoleIds.contains(id)).toList();
    if (missing.isEmpty || _isLoadingRoles) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_fetchProfileRolesForIds(missing));
    });
  }

  Future<void> _fetchProfileRolesForIds(
    List<String> userIds, {
    bool force = false,
  }) async {
    final cleanIds = userIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (cleanIds.isEmpty) return;

    final targetIds = force
        ? cleanIds
        : cleanIds.where((id) => !_fetchedProfileRoleIds.contains(id)).toList();
    if (targetIds.isEmpty) return;

    _isLoadingRoles = true;
    try {
      final fetched =
          await TournamentHostService.instance.fetchRolesByUserIds(targetIds);
      if (!mounted) return;
      setState(() {
        for (final id in targetIds) {
          _fetchedProfileRoleIds.add(id);
          _profileRolesByUserId[id] =
              fetched[id] ?? TournamentHostService.roleUser;
        }
      });
    } finally {
      _isLoadingRoles = false;
    }
  }

  Future<void> _refreshUsersAndRoles() async {
    await _refreshCallerAdminRole();
    if (_latestVisibleUserIds.isNotEmpty) {
      await _fetchProfileRolesForIds(_latestVisibleUserIds, force: true);
    }
    if (mounted) setState(() {});
  }

  Future<void> _toggleHostRole(GamerUser user, String currentProfileRole) async {
    final uid = user.uid.trim();
    if (uid.isEmpty || _updatingHostUserIds.contains(uid)) return;

    // Only accounts with `profiles.role == 'admin'` may trigger this action
    if (!_callerIsProfileAdmin) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Permission denied: Only admins can manage Tournament Host roles.',
          ),
          backgroundColor: Color(0xFFFF4655),
        ),
      );
      return;
    }

    // Never allow changing admin accounts
    if (TournamentHostService.isAdminRole(currentProfileRole)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Admin accounts cannot be changed.'),
          backgroundColor: Color(0xFFFF8A00),
        ),
      );
      return;
    }

    final bool currentlyHost =
        TournamentHostService.isTournamentHostRole(currentProfileRole);
    final bool makeHost = !currentlyHost;

    setState(() => _updatingHostUserIds.add(uid));
    try {
      final result = await TournamentHostService.instance.setUserHostRole(
        targetUserId: uid,
        makeHost: makeHost,
      );

      if (!mounted) return;

      if (result.success) {
        final nextRole = result.updatedRole ??
            (makeHost
                ? TournamentHostService.roleTournamentHost
                : TournamentHostService.roleUser);
        setState(() {
          _profileRolesByUserId[uid] = nextRole;
          _fetchedProfileRoleIds.add(uid);
        });

        // Immediately refresh live roles from `profiles` so the list stays in sync
        unawaited(_fetchProfileRolesForIds(_latestVisibleUserIds, force: true));

        final handle =
            user.username.isNotEmpty ? '@${user.username}' : user.displayName;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              makeHost
                  ? '$handle is now a Tournament Host'
                  : 'Removed Tournament Host role from $handle',
            ),
            backgroundColor: makeHost
                ? const Color(0xFF7C3AED)
                : const Color(0xFFFF8A00),
          ),
        );
      } else {
        if (result.isRlsDenied) {
          unawaited(_refreshCallerAdminRole());
        }
        // Re-sync this user's live role in case it changed remotely (e.g. promoted to admin)
        unawaited(_fetchProfileRolesForIds([uid], force: true));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.errorMessage ?? 'Could not update Tournament Host role.',
            ),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _updatingHostUserIds.remove(uid));
      }
    }
  }

  Future<void> _handleSeedDemoAccounts() async {
    setState(() => _isSeedingDemo = true);
    try {
      await DemoAccountsService().seedDemoAccounts();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Successfully created 10 Professional Demo Accounts!'),
            backgroundColor: Color(0xFF00FF88),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error seeding demo accounts: $e'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSeedingDemo = false);
    }
  }

  Future<void> _handleDeleteAllDemoAccounts() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Color(0xFFFF4655)),
            const SizedBox(width: 8),
            Text('Delete All Demo Accounts?',
                style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.bold)),
          ],
        ),
        content: Text(
          'This will permanently delete all demo accounts and their posts. Real accounts will remain untouched.',
          style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: ThemeService.textSecondary)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            child: const Text('Delete All', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() => _isDeletingDemo = true);
    try {
      final count = await DemoAccountsService().deleteAllDemoAccounts();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Successfully deleted $count demo accounts.'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error deleting demo accounts: $e'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isDeletingDemo = false);
    }
  }

  Future<void> _toggleBanUser(GamerUser user) async {
    final nextBanned = !user.isBanned;
    final sbAdminId = SupabaseService.client.auth.currentUser?.id ?? '';
    try {
      bool ok;
      if (nextBanned) {
        ok = await SupabaseService.banUser(
          userId: user.uid,
          adminId: sbAdminId,
          reason: 'Violating community guidelines',
          username: user.username,
        );
      } else {
        ok = await SupabaseService.unbanUser(
          user.uid,
          username: user.username,
        );
      }

      if (mounted) {
        if (ok) {
          setState(() {});
        }
        final errDetail = SupabaseService.lastBanError;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ok
                  ? (nextBanned
                      ? 'User @${user.username} banned successfully'
                      : 'User @${user.username} unbanned successfully')
                  : (errDetail != null && errDetail.isNotEmpty
                      ? 'Error updating ban status: $errDetail'
                      : 'Error updating ban status'),
            ),
            backgroundColor: ok
                ? (nextBanned ? const Color(0xFFFF4655) : const Color(0xFF00FF88))
                : const Color(0xFFFF4655),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error updating user ban: $e'), backgroundColor: const Color(0xFFFF4655)),
        );
      }
    }
  }

  void _openUserProfile(GamerUser user) {
    final targetId = user.uid.trim().isNotEmpty
        ? user.uid.trim()
        : user.username.trim();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GamerProfileScreen(
          userId: targetId,
          initialUser: user,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Search & Demo Action Buttons
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            controller: _searchController,
            onChanged: (val) => setState(() => _userSearchQuery = val.toLowerCase().trim()),
            style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'Search users by name, username, or ID...',
              hintStyle: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
              prefixIcon: Icon(Icons.search_rounded, color: ThemeService.textSecondary, size: 20),
              suffixIcon: _userSearchQuery.isNotEmpty
                  ? IconButton(
                      icon: Icon(Icons.clear, color: ThemeService.textSecondary, size: 18),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _userSearchQuery = '');
                      },
                    )
                  : null,
              filled: true,
              fillColor: ThemeService.card,
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: ThemeService.border)),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: ThemeService.border)),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _isSeedingDemo ? null : _handleSeedDemoAccounts,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00FF88).withOpacity(0.12),
                    foregroundColor: const Color(0xFF00FF88),
                    side: const BorderSide(color: Color(0xFF00FF88), width: 1.2),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: _isSeedingDemo
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF00FF88)))
                      : const Icon(Icons.group_add_rounded, size: 16),
                  label: Text(_isSeedingDemo ? 'Seeding...' : 'Seed 10 Demo', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _isDeletingDemo ? null : _handleDeleteAllDemoAccounts,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFF4655).withOpacity(0.12),
                    foregroundColor: const Color(0xFFFF4655),
                    side: const BorderSide(color: Color(0xFFFF4655), width: 1.2),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: _isDeletingDemo
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFFF4655)))
                      : const Icon(Icons.delete_sweep_rounded, size: 16),
                  label: Text(_isDeletingDemo ? 'Deleting...' : 'Delete Demo', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5)),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        // Users List Stream
        Expanded(
          child: StreamBuilder<List<Map<String, dynamic>>>(
            stream: SupabaseService.getRealtimeUsers(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
                return const Center(child: CircularProgressIndicator(color: Color(0xFF00FF88)));
              }

              final docs = snapshot.data ?? [];
              final List<GamerUser> allUsers =
                  docs.map((d) => GamerUser.fromMap(d)).toList();

              _scheduleMissingRolesLoad(allUsers);

              List<GamerUser> users = allUsers;
              if (_userSearchQuery.isNotEmpty) {
                users = allUsers.where((u) {
                  return u.displayName.toLowerCase().contains(_userSearchQuery) ||
                      u.username.toLowerCase().contains(_userSearchQuery) ||
                      u.uid.toLowerCase().contains(_userSearchQuery);
                }).toList();
              }

              if (users.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.people_outline_rounded, color: ThemeService.textSecondary, size: 40),
                        const SizedBox(height: 14),
                        Text('No users found', style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold, fontSize: 15)),
                      ],
                    ),
                  ),
                );
              }

              return RefreshIndicator(
                color: const Color(0xFF7C3AED),
                onRefresh: _refreshUsersAndRoles,
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  itemCount: users.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final user = users[index];
                    final String profileRole =
                        _profileRolesByUserId[user.uid.trim()] ??
                            TournamentHostService.roleUser;
                    final bool isTargetHost =
                        TournamentHostService.isTournamentHostRole(profileRole);
                    final bool isTargetAdmin =
                        TournamentHostService.isAdminRole(profileRole);
                    final bool isUpdatingHost =
                        _updatingHostUserIds.contains(user.uid.trim());

                    return Container(
                      decoration: BoxDecoration(
                        color: ThemeService.card,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: user.isBanned
                              ? const Color(0xFFFF4655)
                              : (isTargetHost
                                  ? const Color(0xFF7C3AED).withOpacity(0.55)
                                  : ThemeService.border),
                          width: (user.isBanned || isTargetHost) ? 1.5 : 1.0,
                        ),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => _openUserProfile(user),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => _openUserProfile(user),
                                  child: Row(
                                    children: [
                                      GamerAvatar(
                                        photoUrl: user.photoUrl,
                                        displayName: user.displayName,
                                        radius: 20,
                                        onTap: () => _openUserProfile(user),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    user.displayName.isNotEmpty
                                                        ? user.displayName
                                                        : '@${user.username}',
                                                    style: TextStyle(
                                                      color: ThemeService
                                                          .textPrimary,
                                                      fontWeight:
                                                          FontWeight.w900,
                                                      fontSize: 14,
                                                    ),
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                                if (user.hasBlueTick) ...[
                                                  const SizedBox(width: 4),
                                                  const Icon(
                                                    Icons.verified,
                                                    color: Color(0xFF38BDF8),
                                                    size: 14,
                                                  ),
                                                ],
                                                if (isTargetHost) ...[
                                                  const SizedBox(width: 6),
                                                  const TournamentHostBadge(
                                                    compact: true,
                                                  ),
                                                ],
                                                if (isTargetAdmin) ...[
                                                  const SizedBox(width: 6),
                                                  Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 6,
                                                      vertical: 2,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: const Color(
                                                              0xFF00C853)
                                                          .withOpacity(0.14),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              10),
                                                      border: Border.all(
                                                        color: const Color(
                                                            0xFF00C853),
                                                        width: 0.9,
                                                      ),
                                                    ),
                                                    child: const Text(
                                                      'ADMIN',
                                                      style: TextStyle(
                                                        color:
                                                            Color(0xFF00C853),
                                                        fontSize: 9,
                                                        fontWeight:
                                                            FontWeight.w900,
                                                        letterSpacing: 0.5,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              '@${user.username} • 🪙 ${user.coins} Coins',
                                              style: const TextStyle(
                                                color: Color(0xFFFFD700),
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.bold,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Divider(color: ThemeService.border, height: 1),
                                const SizedBox(height: 8),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    alignment: WrapAlignment.end,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      if (_callerIsProfileAdmin &&
                                          _fetchedProfileRoleIds
                                              .contains(user.uid.trim()) &&
                                          !isTargetAdmin)
                                        OutlinedButton.icon(
                                          onPressed: isUpdatingHost
                                              ? null
                                              : () => _toggleHostRole(
                                                    user,
                                                    profileRole,
                                                  ),
                                          style: OutlinedButton.styleFrom(
                                            backgroundColor: isTargetHost
                                                ? const Color(0xFFFF6B00)
                                                    .withOpacity(0.10)
                                                : const Color(0xFF7C3AED)
                                                    .withOpacity(0.12),
                                            foregroundColor: isTargetHost
                                                ? const Color(0xFFFF6B00)
                                                : const Color(0xFF7C3AED),
                                            side: BorderSide(
                                              color: isTargetHost
                                                  ? const Color(0xFFFF6B00)
                                                  : const Color(0xFF7C3AED),
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 5,
                                            ),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                          ),
                                          icon: isUpdatingHost
                                              ? SizedBox(
                                                  width: 12,
                                                  height: 12,
                                                  child:
                                                      CircularProgressIndicator(
                                                    strokeWidth: 2,
                                                    color: isTargetHost
                                                        ? const Color(
                                                            0xFFFF6B00)
                                                        : const Color(
                                                            0xFF7C3AED),
                                                  ),
                                                )
                                              : Icon(
                                                  isTargetHost
                                                      ? Icons
                                                          .person_remove_rounded
                                                      : Icons
                                                          .emoji_events_rounded,
                                                  size: 14,
                                                ),
                                          label: Text(
                                            isTargetHost
                                                ? 'Remove Host'
                                                : 'Make Host',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ),
                                      OutlinedButton.icon(
                                        onPressed: () => _toggleBanUser(user),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: user.isBanned
                                              ? const Color(0xFF00FF88)
                                              : const Color(0xFFFF4655),
                                          side: BorderSide(
                                            color: user.isBanned
                                                ? const Color(0xFF00FF88)
                                                : const Color(0xFFFF4655),
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 5,
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                        ),
                                        icon: Icon(
                                          user.isBanned
                                              ? Icons.check_circle_outline
                                              : Icons.block_rounded,
                                          size: 13,
                                        ),
                                        label: Text(
                                          user.isBanned ? 'Unban' : 'Ban',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 11.5,
                                          ),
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
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
