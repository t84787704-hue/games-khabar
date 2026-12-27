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
import '../../services/verification_service.dart';
import '../../utils/admin_security.dart';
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

  // Live admin state (verified against both `profiles.role == 'admin'` and admin session)
  bool _isSignedInAdmin = false;
  final Map<String, String> _profileRolesByUserId = {};
  final Set<String> _fetchedProfileRoleIds = {};
  final Set<String> _updatingHostUserIds = {};
  final Map<String, bool> _verifiedOverridesByUserId = {};
  final Set<String> _updatingVerifiedUserIds = {};
  List<String> _latestVisibleUserIds = const [];
  Map<String, String> _latestUsernamesById = const {};
  bool _isLoadingRoles = false;

  @override
  void initState() {
    super.initState();
    // Seed immediately for signed-in admins so buttons appear without flicker
    _isSignedInAdmin = isAdminUser() ||
        isEmailAdmin(SupabaseService.client.auth.currentUser?.email) ||
        TournamentHostService.isAdminRole(
          TournamentHostService.instance.currentUserRoleNotifier.value,
        );
    TournamentHostService.instance.currentUserRoleNotifier
        .addListener(_onCallerRoleChanged);
    unawaited(_refreshCallerAdminStatus());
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
    final profileAdmin = TournamentHostService.isAdminRole(
      TournamentHostService.instance.currentUserRoleNotifier.value,
    );
    if (profileAdmin && !_isSignedInAdmin) {
      setState(() => _isSignedInAdmin = true);
    }
  }

  Future<void> _refreshCallerAdminStatus() async {
    try {
      final results = await Future.wait<dynamic>([
        TournamentHostService.instance.fetchCurrentUserRole(forceRefresh: true),
        checkIsAdmin(),
      ]);
      final String liveProfileRole = (results[0] as String?) ?? '';
      final bool verifiedAdminFlag = (results[1] as bool?) ?? false;
      final bool resolvedAdmin =
          TournamentHostService.isAdminRole(liveProfileRole) ||
              verifiedAdminFlag;
      if (!mounted) return;
      if (_isSignedInAdmin != resolvedAdmin) {
        setState(() => _isSignedInAdmin = resolvedAdmin);
      }
    } catch (_) {}
  }

  void _scheduleMissingRolesLoad(List<GamerUser> users) {
    final ids = <String>[];
    final usernamesMap = <String, String>{};
    for (final u in users) {
      final id = u.uid.trim();
      if (id.isEmpty) continue;
      ids.add(id);
      if (u.username.trim().isNotEmpty) {
        usernamesMap[id] = u.username.trim();
      }
    }
    _latestVisibleUserIds = ids;
    _latestUsernamesById = usernamesMap;

    final missing =
        ids.where((id) => !_fetchedProfileRoleIds.contains(id)).toList();
    if (missing.isEmpty || _isLoadingRoles) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        _fetchProfileRolesForIds(
          missing,
          usernamesByUserId: usernamesMap,
        ),
      );
    });
  }

  Future<void> _fetchProfileRolesForIds(
    List<String> userIds, {
    Map<String, String>? usernamesByUserId,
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
      final fetched = await TournamentHostService.instance.fetchRolesByUserIds(
        targetIds,
        usernamesByUserId: usernamesByUserId ?? _latestUsernamesById,
      );
      if (!mounted) return;
      setState(() {
        for (final id in targetIds) {
          _fetchedProfileRoleIds.add(id);
          if (fetched.containsKey(id)) {
            _profileRolesByUserId[id] = fetched[id]!;
          } else {
            _profileRolesByUserId.putIfAbsent(
              id,
              () => TournamentHostService.roleUser,
            );
          }
        }
      });
    } finally {
      _isLoadingRoles = false;
    }
  }

  Future<void> _refreshUsersAndRoles() async {
    await _refreshCallerAdminStatus();
    _verifiedOverridesByUserId.clear();
    if (_latestVisibleUserIds.isNotEmpty) {
      await _fetchProfileRolesForIds(
        _latestVisibleUserIds,
        usernamesByUserId: _latestUsernamesById,
        force: true,
      );
    }
    if (mounted) setState(() {});
  }

  bool _isDocAdminAccount(Map<String, dynamic> doc, String resolvedProfileRole) {
    if (TournamentHostService.isAdminRole(resolvedProfileRole)) return true;
    final rawRole = (doc['role'] ?? '').toString().trim().toLowerCase();
    if (rawRole == TournamentHostService.roleAdmin) return true;
    if (doc['is_admin'] == true || doc['isAdmin'] == true) return true;
    final email = (doc['email'] ?? '').toString().trim();
    if (email.isNotEmpty && isEmailAdmin(email)) return true;
    return false;
  }

  Future<void> _toggleHostRole(GamerUser user, String currentProfileRole) async {
    final uid = user.uid.trim();
    if (uid.isEmpty || _updatingHostUserIds.contains(uid)) return;

    if (!_isSignedInAdmin) {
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
        targetUsername: user.username,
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

        // Immediately refresh live roles from `profiles`
        unawaited(
          _fetchProfileRolesForIds(
            _latestVisibleUserIds,
            usernamesByUserId: _latestUsernamesById,
            force: true,
          ),
        );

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
          unawaited(_refreshCallerAdminStatus());
        }
        unawaited(
          _fetchProfileRolesForIds(
            [uid],
            usernamesByUserId: _latestUsernamesById,
            force: true,
          ),
        );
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

  Future<void> _toggleVerifiedStatus(
    GamerUser user,
    bool currentlyVerified,
  ) async {
    final uid = user.uid.trim();
    if (uid.isEmpty || _updatingVerifiedUserIds.contains(uid)) return;

    if (!_isSignedInAdmin) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Permission denied: Only admins can update verified badges.',
          ),
          backgroundColor: Color(0xFFFF4655),
        ),
      );
      return;
    }

    final bool nextVerified = !currentlyVerified;
    setState(() => _updatingVerifiedUserIds.add(uid));

    try {
      final result = await VerificationService.setUserVerifiedByAdmin(
        targetUserId: uid,
        targetUsername: user.username,
        isVerified: nextVerified,
      );

      if (!mounted) return;

      if (result.success) {
        setState(() {
          _verifiedOverridesByUserId[uid] = nextVerified;
        });

        final handle =
            user.username.isNotEmpty ? '@${user.username}' : user.displayName;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              nextVerified
                  ? '$handle is now Verified ✓'
                  : 'Removed Verified badge from $handle',
            ),
            backgroundColor: nextVerified
                ? const Color(0xFF1D9BF0)
                : const Color(0xFF64748B),
          ),
        );
      } else {
        if (result.isRlsDenied) {
          unawaited(_refreshCallerAdminStatus());
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.errorMessage ?? 'Could not update verified status.',
            ),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _updatingVerifiedUserIds.remove(uid));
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
            Text(
              'Delete All Demo Accounts?',
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: Text(
          'This will permanently delete all demo accounts and their posts. Real accounts will remain untouched.',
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
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            child: const Text(
              'Delete All',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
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
                ? (nextBanned
                    ? const Color(0xFFFF4655)
                    : const Color(0xFF00FF88))
                : const Color(0xFFFF4655),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error updating user ban: $e'),
            backgroundColor: const Color(0xFFFF4655),
          ),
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
            onChanged: (val) =>
                setState(() => _userSearchQuery = val.toLowerCase().trim()),
            style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'Search users by name, username, or ID...',
              hintStyle:
                  TextStyle(color: ThemeService.textSecondary, fontSize: 13),
              prefixIcon: Icon(
                Icons.search_rounded,
                color: ThemeService.textSecondary,
                size: 20,
              ),
              suffixIcon: _userSearchQuery.isNotEmpty
                  ? IconButton(
                      icon: Icon(
                        Icons.clear,
                        color: ThemeService.textSecondary,
                        size: 18,
                      ),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _userSearchQuery = '');
                      },
                    )
                  : null,
              filled: true,
              fillColor: ThemeService.card,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: ThemeService.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: ThemeService.border),
              ),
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
                    side:
                        const BorderSide(color: Color(0xFF00FF88), width: 1.2),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  icon: _isSeedingDemo
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Color(0xFF00FF88),
                          ),
                        )
                      : const Icon(Icons.group_add_rounded, size: 16),
                  label: Text(
                    _isSeedingDemo ? 'Seeding...' : 'Seed 10 Demo',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 11.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed:
                      _isDeletingDemo ? null : _handleDeleteAllDemoAccounts,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFF4655).withOpacity(0.12),
                    foregroundColor: const Color(0xFFFF4655),
                    side:
                        const BorderSide(color: Color(0xFFFF4655), width: 1.2),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  icon: _isDeletingDemo
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Color(0xFFFF4655),
                          ),
                        )
                      : const Icon(Icons.delete_sweep_rounded, size: 16),
                  label: Text(
                    _isDeletingDemo ? 'Deleting...' : 'Delete Demo',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 11.5,
                    ),
                  ),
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
              if (snapshot.connectionState == ConnectionState.waiting &&
                  !snapshot.hasData) {
                return const Center(
                  child: CircularProgressIndicator(color: Color(0xFF00FF88)),
                );
              }

              final docs = snapshot.data ?? [];
              final List<Map<String, dynamic>> rawDocs = docs;
              final List<GamerUser> allUsers =
                  rawDocs.map((d) => GamerUser.fromMap(d)).toList();

              _scheduleMissingRolesLoad(allUsers);

              final List<int> filteredIndices = [];
              for (int i = 0; i < allUsers.length; i++) {
                final u = allUsers[i];
                if (_userSearchQuery.isEmpty ||
                    u.displayName.toLowerCase().contains(_userSearchQuery) ||
                    u.username.toLowerCase().contains(_userSearchQuery) ||
                    u.uid.toLowerCase().contains(_userSearchQuery)) {
                  filteredIndices.add(i);
                }
              }

              if (filteredIndices.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.people_outline_rounded,
                          color: ThemeService.textSecondary,
                          size: 40,
                        ),
                        const SizedBox(height: 14),
                        Text(
                          'No users found',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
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
                  itemCount: filteredIndices.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final origIdx = filteredIndices[index];
                    final user = allUsers[origIdx];
                    final rawDoc = rawDocs[origIdx];
                    final String uid = user.uid.trim();
                    final String profileRole = _profileRolesByUserId[uid] ??
                        TournamentHostService.normalizeRole(rawDoc['role']);
                    final bool isTargetHost =
                        TournamentHostService.isTournamentHostRole(profileRole);
                    final bool isTargetAdmin =
                        _isDocAdminAccount(rawDoc, profileRole);
                    final bool isUpdatingHost =
                        _updatingHostUserIds.contains(uid);
                    final bool isTargetVerified =
                        _verifiedOverridesByUserId.containsKey(uid)
                            ? _verifiedOverridesByUserId[uid]!
                            : (VerificationService.isVerifiedFromRow(rawDoc) ||
                                user.hasBlueTick);
                    final bool hasPendingTickRequest = !isTargetVerified &&
                        (VerificationService.isPendingFromRow(rawDoc) ||
                            user.isPendingVerification);
                    final bool isUpdatingVerified =
                        _updatingVerifiedUserIds.contains(uid);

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
                                                if (isTargetVerified) ...[
                                                  const SizedBox(width: 4),
                                                  const Icon(
                                                    Icons.verified,
                                                    color: Color(0xFF1D9BF0),
                                                    size: 15,
                                                  ),
                                                ],
                                                if (hasPendingTickRequest) ...[
                                                  const SizedBox(width: 6),
                                                  Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 6,
                                                      vertical: 2,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: const Color(
                                                              0xFFF59E0B)
                                                          .withOpacity(0.14),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                        10,
                                                      ),
                                                      border: Border.all(
                                                        color: const Color(
                                                          0xFFF59E0B,
                                                        ),
                                                        width: 0.9,
                                                      ),
                                                    ),
                                                    child: const Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        Icon(
                                                          Icons
                                                              .hourglass_top_rounded,
                                                          color:
                                                              Color(0xFFD97706),
                                                          size: 10,
                                                        ),
                                                        SizedBox(width: 3),
                                                        Text(
                                                          'TICK APPLIED',
                                                          style: TextStyle(
                                                            color: Color(
                                                              0xFFD97706,
                                                            ),
                                                            fontSize: 9,
                                                            fontWeight:
                                                                FontWeight.w900,
                                                            letterSpacing: 0.4,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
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
                                                        10,
                                                      ),
                                                      border: Border.all(
                                                        color: const Color(
                                                          0xFF00C853,
                                                        ),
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
                                      if (_isSignedInAdmin)
                                        OutlinedButton.icon(
                                          onPressed: isUpdatingVerified
                                              ? null
                                              : () => _toggleVerifiedStatus(
                                                    user,
                                                    isTargetVerified,
                                                  ),
                                          style: OutlinedButton.styleFrom(
                                            backgroundColor: isTargetVerified
                                                ? const Color(0xFF1D9BF0)
                                                    .withOpacity(0.14)
                                                : (hasPendingTickRequest
                                                    ? const Color(0xFFF59E0B)
                                                        .withOpacity(0.12)
                                                    : const Color(0xFF1D9BF0)
                                                        .withOpacity(0.06)),
                                            foregroundColor: isTargetVerified
                                                ? const Color(0xFF1D9BF0)
                                                : (hasPendingTickRequest
                                                    ? const Color(0xFFD97706)
                                                    : const Color(0xFF1D9BF0)),
                                            side: BorderSide(
                                              color: isTargetVerified
                                                  ? const Color(0xFF1D9BF0)
                                                  : (hasPendingTickRequest
                                                      ? const Color(0xFFF59E0B)
                                                      : const Color(0xFF1D9BF0)),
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
                                          icon: isUpdatingVerified
                                              ? const SizedBox(
                                                  width: 12,
                                                  height: 12,
                                                  child:
                                                      CircularProgressIndicator(
                                                    strokeWidth: 2,
                                                    color: Color(0xFF1D9BF0),
                                                  ),
                                                )
                                              : Icon(
                                                  isTargetVerified
                                                      ? Icons.verified_rounded
                                                      : Icons.verified_outlined,
                                                  size: 14,
                                                ),
                                          label: Text(
                                            isTargetVerified
                                                ? 'Verified'
                                                : (hasPendingTickRequest
                                                    ? 'Approve Tick'
                                                    : 'Verify'),
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ),
                                      if (_isSignedInAdmin && !isTargetAdmin)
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
                                                            0xFFFF6B00,
                                                          )
                                                        : const Color(
                                                            0xFF7C3AED,
                                                          ),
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
