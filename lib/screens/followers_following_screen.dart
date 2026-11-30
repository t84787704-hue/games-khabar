import 'package:flutter/material.dart';
import 'package:easy_localization/easy_localization.dart';
import '../constants/gamer_theme.dart';
import '../models/gamer_user_model.dart';
import '../services/direct_message_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/gamer_social_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import '../widgets/gamer_avatar.dart';
import 'gamer_profile_screen.dart';

typedef FollowersFollowingScreen = SquadAlliesScreen;

class SquadAlliesScreen extends StatefulWidget {
  final String userId;
  final String displayName;
  final int initialTabIndex; // 0 = Squad, 1 = Allies
  final bool showSquad;
  final bool showAllies;

  const SquadAlliesScreen({
    super.key,
    required this.userId,
    required this.displayName,
    this.initialTabIndex = 0,
    this.showSquad = true,
    this.showAllies = true,
  });

  @override
  State<SquadAlliesScreen> createState() => _SquadAlliesScreenState();
}

class _SquadAlliesScreenState extends State<SquadAlliesScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final GamerSocialService _socialService = GamerSocialService();
  final GamerAuthService _authService = GamerAuthService();
  final DirectMessageService _dmService = DirectMessageService();

  List<GamerUser> _squadMembers = [];
  List<GamerUser> _allies = [];
  bool _loadingSquad = true;
  bool _loadingAllies = true;
  Map<String, bool> _perUserDmPermissions = {};
  final Set<String> _togglingDmUserIds = {};

  bool get _isOwnProfile {
    final currentUid = _authService.currentUid ?? '';
    if (currentUid.isEmpty || widget.userId.isEmpty) return false;
    return SupabaseService.toUuid(currentUid).toLowerCase() ==
        SupabaseService.toUuid(widget.userId).toLowerCase();
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 1),
    );
    _primeFromCache();
    _loadData();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  bool _isPageOwnerUser(GamerUser u, String pageOwnerId) {
    final targetId = u.uid.trim().toLowerCase();
    final ownerId = pageOwnerId.trim().toLowerCase();
    if (targetId.isEmpty || ownerId.isEmpty) return false;
    final targetUuid = SupabaseService.toUuid(targetId).toLowerCase();
    final ownerUuid = SupabaseService.toUuid(ownerId).toLowerCase();
    return targetId == ownerId ||
        targetId == ownerUuid ||
        targetUuid == ownerUuid;
  }

  bool _isViewerUser(GamerUser u, String currentUid) {
    final targetId = u.uid.trim().toLowerCase();
    final curId = currentUid.trim().toLowerCase();
    if (targetId.isEmpty || curId.isEmpty) return false;
    final targetUuid = SupabaseService.toUuid(targetId).toLowerCase();
    final curUuid = SupabaseService.toUuid(curId).toLowerCase();
    if (targetId == curId || targetId == curUuid || targetUuid == curUuid) {
      return true;
    }
    final curUsername =
        (_authService.currentGamer?.username ?? '').trim().toLowerCase();
    if (curUsername.isNotEmpty &&
        u.username.trim().toLowerCase() == curUsername) {
      return true;
    }
    return false;
  }

  void _primeFromCache() {
    final canFetchSquad = _isOwnProfile || widget.showSquad;
    final canFetchAllies = _isOwnProfile || widget.showAllies;

    if (canFetchSquad) {
      final cachedSquad = _socialService.getCachedSquadMembers(widget.userId);
      if (cachedSquad != null) {
        _squadMembers = cachedSquad
            .where((u) => !_isPageOwnerUser(u, widget.userId))
            .toList();
        _loadingSquad = false;
      }
    } else {
      _loadingSquad = false;
    }

    if (canFetchAllies) {
      final cachedAllies = _socialService.getCachedAllies(widget.userId);
      if (cachedAllies != null) {
        _allies = cachedAllies
            .where((u) => !_isPageOwnerUser(u, widget.userId))
            .toList();
        _loadingAllies = false;
      }
    } else {
      _loadingAllies = false;
    }
  }

  Future<void> _loadData() async {
    if (_squadMembers.isEmpty && _allies.isEmpty) {
      setState(() {
        _loadingSquad = true;
        _loadingAllies = true;
      });
    }

    final currentUid = _authService.currentUid ?? '';
    final isOwnProfile = _isOwnProfile;
    final canFetchSquad = isOwnProfile || widget.showSquad;
    final canFetchAllies = isOwnProfile || widget.showAllies;

    if (isOwnProfile && currentUid.isNotEmpty) {
      _dmService.getOwnerPerUserDmPermissions(currentUid).then((perms) {
        if (mounted) {
          setState(() => _perUserDmPermissions = perms);
        }
      });
    }

    final results = await Future.wait<List<GamerUser>>([
      canFetchSquad
          ? _socialService.getSquadMembers(widget.userId)
          : Future.value(const <GamerUser>[]),
      canFetchAllies
          ? _socialService.getAllies(widget.userId)
          : Future.value(const <GamerUser>[]),
    ]);
    final squadMembers = results[0];
    final allies = results[1];

    if (mounted) {
      setState(() {
        _squadMembers = squadMembers
            .where((u) => !_isPageOwnerUser(u, widget.userId))
            .toList();
        _allies = allies
            .where((u) => !_isPageOwnerUser(u, widget.userId))
            .toList();

        _loadingSquad = false;
        _loadingAllies = false;
      });
    }
  }

  bool _isDmUnlockedForTarget(String targetUid) {
    final clean = targetUid.trim().toLowerCase();
    final uuid = SupabaseService.toUuid(clean).toLowerCase();
    if (_perUserDmPermissions.containsKey(uuid)) {
      return _perUserDmPermissions[uuid]!;
    }
    if (_perUserDmPermissions.containsKey(clean)) {
      return _perUserDmPermissions[clean]!;
    }
    return true;
  }

  Future<void> _toggleDmPermissionForUser(GamerUser user) async {
    final currentUid = _authService.currentUid ?? '';
    if (currentUid.isEmpty) return;
    final targetUid = user.uid.trim();
    if (targetUid.isEmpty || _togglingDmUserIds.contains(targetUid)) return;

    final targetUuid = SupabaseService.toUuid(targetUid).toLowerCase();
    final currentlyUnlocked = _isDmUnlockedForTarget(targetUid);
    final nextUnlocked = !currentlyUnlocked;

    setState(() {
      _togglingDmUserIds.add(targetUid);
      _perUserDmPermissions[targetUuid] = nextUnlocked;
      _perUserDmPermissions[targetUid.toLowerCase()] = nextUnlocked;
    });

    await _dmService.setDmUnlockedForUser(
      ownerId: currentUid,
      targetUserId: targetUid,
      unlocked: nextUnlocked,
    );

    if (!mounted) return;
    setState(() {
      _togglingDmUserIds.remove(targetUid);
    });

    final handle = user.username.isNotEmpty ? '@${user.username}' : user.displayName;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          nextUnlocked
              ? 'Direct Messages unlocked for $handle'
              : 'Direct Messages locked for $handle',
        ),
        backgroundColor:
            nextUnlocked ? const Color(0xFF00C853) : const Color(0xFFFF8A00),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Widget _buildUserList(List<GamerUser> list, bool isLoading, String emptyLabel) {
    if (isLoading && list.isEmpty) {
      return const Center(child: CircularProgressIndicator(color: Color(0xFF1877F2)));
    }

    if (list.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.groups_outlined, color: ThemeService.textSecondary, size: 48),
            const SizedBox(height: 12),
            Text(emptyLabel, style: TextStyle(color: ThemeService.textSecondary, fontSize: 14)),
          ],
        ),
      );
    }

    final currentUid = _authService.currentUid ?? '';
    final isOwnProfile = _isOwnProfile;

    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      itemCount: list.length,
      separatorBuilder: (_, __) => Divider(color: ThemeService.border, height: 1),
      itemBuilder: (context, index) {
        final user = list[index];
        final effectiveUserId = user.uid;
        final isViewerSelf = _isViewerUser(user, currentUid);
        final gameColor = GamerTheme.gameColors[user.favoriteGame] ?? const Color(0xFF1877F2);
        final gameEmoji = GamerTheme.gameEmojis[user.favoriteGame] ?? '🎮';
        final dmUnlocked = _isDmUnlockedForTarget(effectiveUserId);

        return ListTile(
          contentPadding: const EdgeInsets.symmetric(vertical: 6, horizontal: 0),
          leading: GamerAvatar(
            photoUrl: user.photoUrl,
            displayName: user.displayName,
            radius: 22,
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => GamerProfileScreen(
                    userId: effectiveUserId,
                    initialUser: user,
                  ),
                ),
              );
            },
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  user.displayName.isNotEmpty ? user.displayName : user.username,
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 14.5,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (user.hasBlueTick) ...[
                const SizedBox(width: 4),
                const Icon(Icons.verified, color: Color(0xFF1D9BF0), size: 14),
              ],
            ],
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    '@${user.username}',
                    style: const TextStyle(
                      color: Color(0xFFFF8A00),
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: gameColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '$gameEmoji ${user.favoriteGame}',
                    style: TextStyle(color: gameColor, fontSize: 10, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
          trailing: isViewerSelf
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isOwnProfile) ...[
                      Tooltip(
                        message: dmUnlocked
                            ? 'DM Unlocked (Tap to lock DM for this user)'
                            : 'DM Locked (Tap to unlock DM for this user)',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => _toggleDmPermissionForUser(user),
                          child: Container(
                            height: 32,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            decoration: BoxDecoration(
                              color: dmUnlocked
                                  ? const Color(0xFF00C853).withOpacity(0.12)
                                  : Colors.redAccent.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: dmUnlocked
                                    ? const Color(0xFF00C853).withOpacity(0.4)
                                    : Colors.redAccent.withOpacity(0.4),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  dmUnlocked
                                      ? Icons.lock_open_rounded
                                      : Icons.lock_outline_rounded,
                                  size: 14,
                                  color: dmUnlocked
                                      ? const Color(0xFF00C853)
                                      : Colors.redAccent,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  dmUnlocked ? 'DM Open' : 'DM Locked',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                    color: dmUnlocked
                                        ? const Color(0xFF00C853)
                                        : Colors.redAccent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    StreamBuilder<bool>(
                      stream: _socialService.isAllyStream(currentUid, effectiveUserId),
                      builder: (context, snap) {
                        final isAlly = snap.data ?? false;
                        return SizedBox(
                          height: 32,
                          child: ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              backgroundColor: isAlly
                                  ? ThemeService.cardSecondary
                                  : const Color(0xFF1877F2),
                              foregroundColor:
                                  isAlly ? ThemeService.textPrimary : Colors.white,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                                side: BorderSide(
                                  color: isAlly
                                      ? ThemeService.border
                                      : Colors.transparent,
                                ),
                              ),
                            ),
                            onPressed: () async {
                              if (isAlly) {
                                await _socialService.removeAlly(
                                  currentUid: currentUid,
                                  targetUid: effectiveUserId,
                                );
                              } else {
                                await _socialService.addAlly(
                                  currentUid: currentUid,
                                  targetUid: effectiveUserId,
                                );
                              }
                              _loadData();
                            },
                            child: Text(
                              isAlly ? 'btn_allied'.tr() : 'btn_add_ally'.tr(),
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 11.5,
                                color: isAlly
                                    ? ThemeService.textPrimary
                                    : Colors.white,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => GamerProfileScreen(
                  userId: effectiveUserId,
                  initialUser: user,
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return Scaffold(
          backgroundColor: ThemeService.bg,
          appBar: AppBar(
            backgroundColor: ThemeService.appBarBg,
            elevation: ThemeService.isDarkMode ? 0 : 1,
            iconTheme: IconThemeData(color: ThemeService.textPrimary),
            title: Text(
              'squad_allies_title'.tr(args: [widget.displayName]),
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
            bottom: TabBar(
              controller: _tabController,
              indicatorColor: const Color(0xFF1877F2),
              indicatorWeight: 3,
              labelColor: const Color(0xFF1877F2),
              unselectedLabelColor: ThemeService.textSecondary,
              labelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
              tabs: [
                Tab(text: 'tab_squad_count'.tr(args: ['${_squadMembers.length}'])),
                Tab(text: 'tab_allies_count'.tr(args: ['${_allies.length}'])),
              ],
            ),
          ),
          body: TabBarView(
            controller: _tabController,
            children: [
              _buildUserList(_squadMembers, _loadingSquad, 'no_squad_members_yet'.tr()),
              _buildUserList(_allies, _loadingAllies, 'no_allies_yet'.tr()),
            ],
          ),
        );
      },
    );
  }
}
