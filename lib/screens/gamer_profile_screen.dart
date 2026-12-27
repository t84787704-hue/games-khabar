// ===============================================================================
// GAMER PROFILE SCREEN — Full About Details, Match Stats, Badges & Multi-Language
// + Adaptive Dark & Light Mode + Early Bird 1200 VIP Banner
// -------------------------------------------------------------------------------
// File: lib/screens/gamer_profile_screen.dart
// ===============================================================================

import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../constants/gamer_theme.dart';
import '../models/challenge_model.dart';
import '../models/gamer_user_model.dart';
import '../services/challenge_service.dart';
import '../services/network_resilience_service.dart';
import '../services/theme_service.dart';
import '../controllers/social_profile_controller.dart';
import '../services/gamer_auth_service.dart';
import '../services/gamer_social_service.dart';
import '../services/supabase_service.dart';
import '../services/language_service.dart';
import '../services/coin_wallet_service.dart';
import '../services/wallet_repository.dart';
import '../services/direct_message_service.dart';
import '../services/dm_lock_service.dart';
import '../models/team_model.dart';
import '../services/team_service.dart';
import 'coin_wallet_screen.dart';
import '../services/app_share_service.dart';
import '../widgets/gamer_avatar.dart';
import '../widgets/topup_balance_coming_soon_section.dart';
import '../widgets/early_bird_banner_widget.dart';
import '../services/block_service.dart';
import '../services/profile_service.dart';
import '../widgets/native_ad_widget.dart';
import '../widgets/posts_tab.dart';
import 'create_gamer_id_screen.dart';
import 'create_post_screen.dart';
import 'followers_following_screen.dart';
import 'gamer_auth_screen.dart';
import 'gamer_chat_screen.dart';
import 'profile_screen.dart';
import 'verification_screen.dart';
import '../services/tournament_host_service.dart';
import '../services/verification_service.dart';
import '../widgets/tournament_host_badge.dart';
import 'my_hosted_tournaments_screen.dart';

class GamerProfileScreen extends StatefulWidget {
  final String? userId;
  final GamerUser? initialUser;

  const GamerProfileScreen({
    super.key,
    this.userId,
    this.initialUser,
  });

  static void invalidateProfileCache([String? userId]) {
    _GamerProfileScreenState.invalidateCache(userId);
  }

  @override
  State<GamerProfileScreen> createState() => _GamerProfileScreenState();
}

class _GamerProfileScreenState extends State<GamerProfileScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final GamerAuthService _authService = GamerAuthService();
  final BlockService _blockService = BlockService();
  final SocialProfileController _socialController = SocialProfileController();
  final DirectMessageService _dmService = DirectMessageService();
  final DmLockService _dmLockService = DmLockService();

  static final Map<String, GamerUser> _memoryProfileCache = {};
  static final Map<String, DateTime> _memoryProfileCacheTime = {};
  static final Map<String, Map<String, int>> _memoryStatsCache = {};

  static void invalidateCache([String? userId]) {
    if (userId == null || userId.trim().isEmpty) {
      _memoryProfileCache.clear();
      _memoryProfileCacheTime.clear();
      _memoryStatsCache.clear();
      return;
    }
    final clean = userId.trim().toLowerCase();
    final uuid = GamerSocialService.stringToUuid(clean).toLowerCase();
    _memoryProfileCache.remove(clean);
    _memoryProfileCache.remove(uuid);
    _memoryProfileCacheTime.remove(clean);
    _memoryProfileCacheTime.remove(uuid);
    _memoryStatsCache.remove(clean);
    _memoryStatsCache.remove(uuid);
  }

  bool _isBlockedByMe = false;
  bool _isBlockedByThem = false;
  bool _isViewerInOwnerSquad = false;
  DmAccessResult? _dmAccessForViewer;
  bool _myDmUnlockedForProfileUser = true;
  bool _togglingMyDmForProfileUser = false;

  GamerUser? _cachedUser;
  bool _initialFetchDone = false;
  bool _profileNetworkError = false;
  Timer? _refreshTimer;
  Timer? _presenceRefreshTimer;
  bool? _livePresenceOnline;
  DateTime? _livePresenceLastSeen;
  bool? _liveShowOnlineLastSeen;

  int _tournamentsJoined = 0;
  int _tournamentsWon = 0;
  int _tournamentsLost = 0;
  int _postsRefreshVersion = 0;
  int? _livePostsCount;
  int _activeTabIndex = 0;
  int _profileWalletRewardsTab = 0;
  final ScrollController _profileScrollController = ScrollController();
  String _profileRole = TournamentHostService.roleUser;
  String _currentUserRole = TournamentHostService.roleUser;

  bool get _isOwnProfile {
    final rawTarget = (widget.userId?.trim().isNotEmpty == true)
        ? widget.userId!.trim()
        : (widget.initialUser?.uid.trim().isNotEmpty == true
            ? widget.initialUser!.uid.trim()
            : (widget.initialUser?.username.trim() ?? ''));
    if (rawTarget.isEmpty) return true;

    final currentUid = _authService.currentUid?.trim() ?? '';
    final currentGamerUid = _authService.currentGamer?.uid.trim() ?? '';
    final currentUsername = _authService.currentGamer?.username.trim() ?? '';

    if (currentUid.isNotEmpty) {
      if (currentUid.toLowerCase() == rawTarget.toLowerCase()) return true;
      if (GamerSocialService.stringToUuid(currentUid) ==
          GamerSocialService.stringToUuid(rawTarget)) {
        return true;
      }
    }
    if (currentGamerUid.isNotEmpty) {
      if (currentGamerUid.toLowerCase() == rawTarget.toLowerCase()) return true;
      if (GamerSocialService.stringToUuid(currentGamerUid) ==
          GamerSocialService.stringToUuid(rawTarget)) {
        return true;
      }
    }
    if (currentUsername.isNotEmpty &&
        currentUsername.toLowerCase() == rawTarget.toLowerCase()) {
      return true;
    }
    if (_cachedUser != null &&
        _cachedUser!.uid.trim().isNotEmpty &&
        currentUid.isNotEmpty) {
      if (_cachedUser!.uid.trim().toLowerCase() == currentUid.toLowerCase()) {
        return true;
      }
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(_handleTabSelection);
    if (widget.initialUser != null) {
      _cachedUser = widget.initialUser;
      _initialFetchDone = true;
    } else if (widget.userId != null && widget.userId!.trim().isNotEmpty) {
      final cached = _getCachedUserFromMemory(widget.userId!);
      if (cached != null) {
        _cachedUser = cached;
        _initialFetchDone = true;
      }
    } else if (_isOwnProfile && _authService.currentGamer != null) {
      // Seed immediately from GamerAuthService so own profile never blanks out on slow internet
      _cachedUser = _authService.currentGamer;
      _initialFetchDone = true;
    }
    _currentUserRole =
        TournamentHostService.instance.currentUserRoleNotifier.value;
    if (_isOwnProfile) {
      _profileRole = _currentUserRole;
    }
    _checkBlockStatus();
    _prefetchCurrentUser();
    unawaited(_refreshProfileRoles());

    GamerAuthService().currentGamerNotifier.addListener(_onGamerChanged);
    TournamentHostService.instance.currentUserRoleNotifier
        .addListener(_onHostRoleChanged);
    WalletRepository.instance.gCoinsBalance.addListener(_onWalletBalanceChanged);
    NetworkResilienceService.instance.retryAllNotifier.addListener(_onGlobalRetry);
    DirectMessageService.presenceTickNotifier.addListener(_onSharedPresenceTick);
    WalletRepository.instance.refreshForCurrentUser();
    if (_isOwnProfile) {
      unawaited(_warmTournamentRewardCache());
    } else {
      final targetUid = (widget.userId?.trim().isNotEmpty == true)
          ? widget.userId!.trim()
          : (widget.initialUser?.uid.trim() ?? '');
      if (targetUid.isNotEmpty) {
        _seedPresenceFromCache(targetUid);
        unawaited(_refreshTargetPresence(targetUid, forceRefresh: true));
      }
      _presenceRefreshTimer = Timer.periodic(const Duration(seconds: 25), (_) {
        final uid = _cachedUser?.uid.trim().isNotEmpty == true
            ? _cachedUser!.uid.trim()
            : (widget.userId?.trim() ?? '');
        if (uid.isNotEmpty && !_isOwnProfile) {
          unawaited(_refreshTargetPresence(uid, forceRefresh: true));
        }
      });
    }
  }

  String _resolvePresenceTargetUid() {
    if (_cachedUser != null && _cachedUser!.uid.trim().isNotEmpty) {
      return _cachedUser!.uid.trim();
    }
    if (widget.userId != null && widget.userId!.trim().isNotEmpty) {
      return widget.userId!.trim();
    }
    return widget.initialUser?.uid.trim() ?? '';
  }

  void _seedPresenceFromCache(String uid) {
    final cached = _dmService.getCachedPresenceStatus(uid);
    if (cached == null) return;
    _liveShowOnlineLastSeen = cached['showOnlineLastSeen'] != false;
    _livePresenceOnline =
        _liveShowOnlineLastSeen == true && cached['isOnline'] == true;
    _livePresenceLastSeen = _liveShowOnlineLastSeen == true &&
            cached['lastSeen'] is DateTime
        ? (cached['lastSeen'] as DateTime)
        : null;
  }

  void _onSharedPresenceTick() {
    if (!mounted || _isOwnProfile) return;
    final uid = _resolvePresenceTargetUid();
    if (uid.isEmpty) return;
    final cached = _dmService.getCachedPresenceStatus(uid);
    if (cached == null) return;
    final bool nextShow = cached['showOnlineLastSeen'] != false;
    final bool nextOnline = nextShow && cached['isOnline'] == true;
    final DateTime? nextLastSeen =
        nextShow && cached['lastSeen'] is DateTime
            ? (cached['lastSeen'] as DateTime)
            : null;
    if (_liveShowOnlineLastSeen != nextShow ||
        _livePresenceOnline != nextOnline ||
        _livePresenceLastSeen != nextLastSeen) {
      setState(() {
        _liveShowOnlineLastSeen = nextShow;
        _livePresenceOnline = nextOnline;
        _livePresenceLastSeen = nextLastSeen;
      });
    }
  }

  Future<void> _refreshTargetPresence(
    String uid, {
    bool forceRefresh = true,
  }) async {
    if (!mounted || _isOwnProfile || uid.trim().isEmpty) return;
    try {
      final status = await _dmService.fetchUserPresenceStatus(
        uid.trim(),
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      final bool nextShow = status['showOnlineLastSeen'] != false;
      final bool nextOnline = nextShow && status['isOnline'] == true;
      final DateTime? nextLastSeen =
          nextShow && status['lastSeen'] is DateTime
              ? (status['lastSeen'] as DateTime)
              : null;
      if (_liveShowOnlineLastSeen != nextShow ||
          _livePresenceOnline != nextOnline ||
          _livePresenceLastSeen != nextLastSeen) {
        setState(() {
          _liveShowOnlineLastSeen = nextShow;
          _livePresenceOnline = nextOnline;
          _livePresenceLastSeen = nextLastSeen;
        });
      }
    } catch (_) {}
  }

  Future<void> _warmTournamentRewardCache() async {
    try {
      await SupabaseService.ensurePersistentClaimStateLoaded();
      final uid = _authService.currentUid?.trim() ?? '';
      if (uid.isNotEmpty) {
        unawaited(
          SupabaseService.fetchTournamentClaimLocks(userId: uid)
              .catchError((_) {}),
        );
      }
      await SupabaseService.warmTournamentsCache(force: true);
      if (mounted) setState(() {});
    } catch (_) {}
  }

  void _onGlobalRetry() {
    if (mounted) {
      unawaited(_prefetchCurrentUser());
    }
  }

  @override
  void didUpdateWidget(covariant GamerProfileScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId ||
        oldWidget.initialUser?.uid != widget.initialUser?.uid) {
      setState(() {
        _cachedUser = widget.initialUser;
        _initialFetchDone = widget.initialUser != null;
        _isBlockedByMe = false;
        _isBlockedByThem = false;
        _isViewerInOwnerSquad = false;
        _tournamentsJoined = 0;
        _tournamentsWon = 0;
        _tournamentsLost = 0;
        _livePostsCount = null;
        _livePresenceOnline = null;
        _livePresenceLastSeen = null;
        _liveShowOnlineLastSeen = null;
        _profileRole = _isOwnProfile
            ? _currentUserRole
            : TournamentHostService.roleUser;
      });
      _checkBlockStatus();
      _prefetchCurrentUser();
      unawaited(_refreshProfileRoles());
      if (!_isOwnProfile) {
        final targetUid = _resolvePresenceTargetUid();
        if (targetUid.isNotEmpty) {
          _seedPresenceFromCache(targetUid);
          unawaited(_refreshTargetPresence(targetUid, forceRefresh: true));
        }
      }
    }
  }

  void _onHostRoleChanged() {
    if (!mounted) return;
    final nextRole =
        TournamentHostService.instance.currentUserRoleNotifier.value;
    if (_currentUserRole != nextRole ||
        (_isOwnProfile && _profileRole != nextRole)) {
      setState(() {
        _currentUserRole = nextRole;
        if (_isOwnProfile) {
          _profileRole = nextRole;
        }
      });
    }
  }

  Future<void> _refreshProfileRoles({String? explicitProfileUid}) async {
    try {
      final liveMyRole = await TournamentHostService.instance
          .fetchCurrentUserRole(forceRefresh: true);
      String viewedRole = liveMyRole;
      if (!_isOwnProfile) {
        final candidateUid = (explicitProfileUid?.trim().isNotEmpty == true)
            ? explicitProfileUid!.trim()
            : (_cachedUser?.uid.trim().isNotEmpty == true
                ? _cachedUser!.uid.trim()
                : (widget.userId?.trim() ?? ''));
        viewedRole = candidateUid.isNotEmpty
            ? await TournamentHostService.instance.fetchUserRole(candidateUid)
            : TournamentHostService.roleUser;
      }
      if (!mounted) return;
      if (_currentUserRole != liveMyRole || _profileRole != viewedRole) {
        setState(() {
          _currentUserRole = liveMyRole;
          _profileRole = viewedRole;
        });
      }
    } catch (_) {}
  }

  void _onGamerChanged() {
    if (!mounted || !_isOwnProfile) return;
    final updated = GamerAuthService().currentGamer;
    if (updated != null) {
      setState(() {
        _cachedUser = updated;
      });
      if (_socialController.targetUid.isEmpty) {
        _socialController.bindProfile(
          targetUserId: updated.uid,
          initialUser: updated,
          currentUid: updated.uid,
        );
      } else {
        _socialController.syncUser(updated);
      }
    }
  }

  Future<void> _refreshSilently() async {
    if (!mounted) return;
    final currentUid = _authService.currentUid ?? '';
    final uid = (widget.userId != null && widget.userId!.trim().isNotEmpty)
        ? widget.userId!.trim()
        : currentUid;
    if (uid.isEmpty) return;
    unawaited(_refreshProfileRoles());
    try {
      final user = await _fetchGamerFromSupabase(uid);
      bool inSquad = _isViewerInOwnerSquad;
      if (user != null && !_isOwnProfile && currentUid.isNotEmpty) {
        inSquad = await _checkViewerInOwnerSquad(currentUid, user.uid);
      }
      if (user != null && mounted) {
        setState(() {
          _cachedUser = user;
          _isViewerInOwnerSquad = inSquad;
        });
        unawaited(_refreshProfileRoles(explicitProfileUid: user.uid));
        unawaited(_fetchMatchSummaryStats(user.uid, forceRefresh: true));
        if (_socialController.targetUid.isEmpty) {
          await _socialController.bindProfile(
            targetUserId: user.uid,
            initialUser: user,
            currentUid: currentUid,
          );
        } else {
          _socialController.syncUser(user);
          await _socialController.refresh(currentUid: currentUid);
        }
      }
    } catch (_) {}
  }

  void _onWalletBalanceChanged() {
    if (!mounted || !_isOwnProfile) return;
    final int liveCoins = WalletRepository.instance.currentGCoins;
    if (liveCoins > 0 && _cachedUser != null && _cachedUser!.coins != liveCoins) {
      setState(() {
        _cachedUser = _cachedUser!.copyWith(coins: liveCoins);
      });
    } else {
      setState(() {});
    }
  }

  void _handleTabSelection() {
    if (!mounted) return;
    if (_activeTabIndex != _tabController.index) {
      setState(() {
        _activeTabIndex = _tabController.index;
      });
    }
  }

  @override
  void dispose() {
    NetworkResilienceService.instance.retryAllNotifier.removeListener(_onGlobalRetry);
    GamerAuthService().currentGamerNotifier.removeListener(_onGamerChanged);
    TournamentHostService.instance.currentUserRoleNotifier
        .removeListener(_onHostRoleChanged);
    WalletRepository.instance.gCoinsBalance.removeListener(_onWalletBalanceChanged);
    DirectMessageService.presenceTickNotifier.removeListener(_onSharedPresenceTick);
    _refreshTimer?.cancel();
    _presenceRefreshTimer?.cancel();
    _socialController.dispose();
    _tabController.removeListener(_handleTabSelection);
    _tabController.dispose();
    _profileScrollController.dispose();
    super.dispose();
  }

  void _cacheUserInMemory(GamerUser user) {
    final now = DateTime.now();
    final cleanUid = user.uid.trim().toLowerCase();
    if (cleanUid.isNotEmpty) {
      final uuidKey = GamerSocialService.stringToUuid(cleanUid);
      _memoryProfileCache[cleanUid] = user;
      _memoryProfileCache[uuidKey] = user;
      _memoryProfileCacheTime[cleanUid] = now;
      _memoryProfileCacheTime[uuidKey] = now;
    }
    final cleanUname = user.username.trim().toLowerCase();
    if (cleanUname.isNotEmpty) {
      _memoryProfileCache[cleanUname] = user;
      _memoryProfileCacheTime[cleanUname] = now;
    }
  }

  GamerUser? _getCachedUserFromMemory(String rawId) {
    final clean = rawId.trim().toLowerCase();
    if (clean.isEmpty) return null;
    return _memoryProfileCache[clean] ??
        _memoryProfileCache[GamerSocialService.stringToUuid(clean)];
  }

  bool _isMemoryProfileCacheFresh(String rawId) {
    final clean = rawId.trim().toLowerCase();
    if (clean.isEmpty) return false;
    final t = _memoryProfileCacheTime[clean] ??
        _memoryProfileCacheTime[GamerSocialService.stringToUuid(clean)];
    return t != null && DateTime.now().difference(t).inSeconds < 120;
  }

  Future<void> _refreshDmAccessState({
    required String currentUid,
    required String targetUserId,
    bool forceRefresh = false,
  }) async {
    if (currentUid.isEmpty || targetUserId.isEmpty || _isOwnProfile) return;
    try {
      final results = await Future.wait<dynamic>([
        _dmService.checkDmAccess(
          senderId: currentUid,
          targetUserId: targetUserId,
          forceRefresh: forceRefresh,
        ),
        _dmService.getOwnerPerUserDmPermissions(
          currentUid,
          forceRefresh: forceRefresh,
        ),
        _dmLockService.getLockState(
          targetUserId,
          myUserId: currentUid,
          forceRefresh: forceRefresh,
        ),
      ]);
      if (!mounted) return;
      final access = results[0] as DmAccessResult;
      final lockState = results[2] as DmLockState;
      final myUnlocked = !lockState.iLockedThem;
      setState(() {
        _dmAccessForViewer = lockState.theyLockedMe
            ? DmAccessResult(
                allowed: false,
                isFriendOrAlly: access.isFriendOrAlly,
                isTeamMember: access.isTeamMember,
                isUnlockedForUser: false,
                recipientAllowsDirectMessages:
                    access.recipientAllowsDirectMessages,
                reason: 'Direct messages are locked for this user.',
              )
            : access;
        _myDmUnlockedForProfileUser = myUnlocked;
      });
    } catch (_) {}
  }

  Future<void> _toggleMyDmPermissionForProfileUser(
    GamerUser targetUser,
    String currentUid,
  ) async {
    if (currentUid.isEmpty || _togglingMyDmForProfileUser) return;
    final nextUnlocked = !_myDmUnlockedForProfileUser;
    final nextLockEnabled = !nextUnlocked;
    final prevUnlocked = _myDmUnlockedForProfileUser;
    setState(() {
      _togglingMyDmForProfileUser = true;
      _myDmUnlockedForProfileUser = nextUnlocked;
    });

    try {
      final lockState = await _dmLockService.setDmLock(
        otherUserId: targetUser.uid,
        lockEnabled: nextLockEnabled,
        myUserId: currentUid,
      );
      if (!mounted) return;
      setState(() {
        _togglingMyDmForProfileUser = false;
        _myDmUnlockedForProfileUser = !lockState.iLockedThem;
      });

      final handle = targetUser.username.isNotEmpty
          ? '@${targetUser.username}'
          : targetUser.displayName;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            !lockState.iLockedThem
                ? 'Direct messages unlocked for $handle'
                : 'Direct messages locked for $handle',
          ),
          backgroundColor: !lockState.iLockedThem
              ? const Color(0xFF00C853)
              : const Color(0xFFFF8A00),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _togglingMyDmForProfileUser = false;
        _myDmUnlockedForProfileUser = prevUnlocked;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not update DM lock: $e'),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
    }
  }

  Future<GamerUser?> _loadProfileFromDisk(String uid) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('cached_profile_user_v1_${uid.toLowerCase()}');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          return GamerUser.fromMap(map, (map['uid'] ?? map['id'] ?? uid).toString());
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _saveProfileToDisk(String uid, GamerUser user) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'cached_profile_user_v1_${uid.toLowerCase()}',
        jsonEncode(user.toMap()),
      );
    } catch (_) {}
  }

  Future<Map<String, int>?> _loadStatsFromDisk(String uid) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('cached_profile_stats_v2_${uid.toLowerCase()}');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return {
            'joined': (decoded['joined'] as num?)?.toInt() ?? 0,
            'won': (decoded['won'] as num?)?.toInt() ?? 0,
            'lost': (decoded['lost'] as num?)?.toInt() ?? 0,
          };
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _prefetchCurrentUser() async {
    final currentUid = _authService.currentUid ?? '';
    final fallbackTarget = widget.initialUser != null
        ? (widget.initialUser!.uid.trim().isNotEmpty
            ? widget.initialUser!.uid.trim()
            : widget.initialUser!.username.trim())
        : '';
    final uid = (widget.userId != null && widget.userId!.trim().isNotEmpty)
        ? widget.userId!.trim()
        : (fallbackTarget.isNotEmpty ? fallbackTarget : currentUid);
    if (uid.isEmpty) {
      if (mounted) setState(() => _initialFetchDone = true);
      return;
    }
    unawaited(_refreshProfileRoles(explicitProfileUid: uid));

    // 1. Hydrate from memory or disk cache immediately so UI renders even on slow/offline start
    final memoryCached = _getCachedUserFromMemory(uid) ??
        (_isOwnProfile ? _authService.currentGamer : null);
    if (memoryCached != null && mounted) {
      final cachedStats = _memoryStatsCache[uid.toLowerCase()] ??
          _memoryStatsCache[memoryCached.uid.toLowerCase()];
      setState(() {
        _cachedUser = memoryCached;
        _profileNetworkError = false;
        if (cachedStats != null) {
          _tournamentsJoined = cachedStats['joined'] ?? 0;
          _tournamentsWon = cachedStats['won'] ?? 0;
          _tournamentsLost = cachedStats['lost'] ?? 0;
        }
        _initialFetchDone = true;
      });
      if (_isMemoryProfileCacheFresh(uid)) {
        final effectiveTargetId = memoryCached.uid.trim().isNotEmpty
            ? memoryCached.uid.trim()
            : uid;
        unawaited(_fetchMatchSummaryStats(effectiveTargetId));
        await _socialController.bindProfile(
          targetUserId: effectiveTargetId,
          initialUser: memoryCached,
          currentUid: currentUid,
        );
        return;
      }
    } else if (_cachedUser == null) {
      final diskUser = await _loadProfileFromDisk(uid);
      final diskStats = await _loadStatsFromDisk(uid);
      if (diskUser != null && mounted) {
        _cacheUserInMemory(diskUser);
        setState(() {
          _cachedUser = diskUser;
          _profileNetworkError = false;
          if (diskStats != null) {
            _tournamentsJoined = diskStats['joined'] ?? 0;
            _tournamentsWon = diskStats['won'] ?? 0;
            _tournamentsLost = diskStats['lost'] ?? 0;
          }
          _initialFetchDone = true;
        });
      }
    }

    // 2. Refresh from Supabase with retry + timeout; never wipe _cachedUser on error
    GamerUser? fetchedUser;
    bool networkFailed = false;
    try {
      fetchedUser = await NetworkResilienceService.instance.runWithRetry<GamerUser?>(
        () => _fetchGamerFromSupabase(uid),
        timeout: const Duration(seconds: 10),
        maxAttempts: 3,
      );
    } catch (e) {
      networkFailed = true;
      debugPrint('[GamerProfile] _prefetchCurrentUser network error: $e');
    }

    final user = fetchedUser ??
        _cachedUser ??
        widget.initialUser ??
        (_isOwnProfile ? _authService.currentGamer : null);
    if (fetchedUser != null) {
      _cacheUserInMemory(fetchedUser);
      unawaited(_saveProfileToDisk(uid, fetchedUser));
    }
    bool inSquad = _isViewerInOwnerSquad;
    if (user != null && !_isOwnProfile && currentUid.isNotEmpty) {
      inSquad = await _checkViewerInOwnerSquad(currentUid, user.uid)
          .timeout(const Duration(seconds: 5), onTimeout: () => _isViewerInOwnerSquad);
      unawaited(
        _refreshDmAccessState(
          currentUid: currentUid,
          targetUserId: user.uid,
        ),
      );
    }
    if (!mounted) return;
    setState(() {
      if (user != null) {
        _cachedUser = user;
        _profileNetworkError = false;
      } else {
        _profileNetworkError = networkFailed;
      }
      _isViewerInOwnerSquad = inSquad;
      _initialFetchDone = true;
    });
    if (user != null) {
      final effectiveTargetId =
          user.uid.trim().isNotEmpty ? user.uid.trim() : uid;
      unawaited(_fetchMatchSummaryStats(effectiveTargetId, forceRefresh: true));
      await _socialController.bindProfile(
        targetUserId: effectiveTargetId,
        initialUser: user,
        currentUid: currentUid,
      );
    }
  }

  Future<void> _fetchMatchSummaryStats(
    String targetUserId, {
    bool forceRefresh = false,
  }) async {
    final cleanId = targetUserId.trim();
    if (cleanId.isEmpty) return;

    final uuidId = GamerSocialService.stringToUuid(cleanId);
    final supabaseUuidId = SupabaseService.toUuid(cleanId);
    final statsKey = cleanId.toLowerCase();
    final uuidStatsKey = uuidId.toLowerCase();
    if (!forceRefresh &&
        (_memoryStatsCache.containsKey(statsKey) ||
            _memoryStatsCache.containsKey(uuidStatsKey))) {
      final cached =
          _memoryStatsCache[statsKey] ?? _memoryStatsCache[uuidStatsKey]!;
      if (mounted) {
        setState(() {
          _tournamentsJoined = cached['joined'] ?? 0;
          _tournamentsWon = cached['won'] ?? 0;
          _tournamentsLost = cached['lost'] ?? 0;
        });
      }
      return;
    }

    DateTime? parseIso(dynamic raw) {
      if (raw == null) return null;
      final str = raw.toString().trim();
      if (str.isEmpty) return null;
      return DateTime.tryParse(str)?.toUtc();
    }

    final candidateIdsSet = <String>{
      cleanId,
      if (uuidId.isNotEmpty) uuidId,
      if (supabaseUuidId.isNotEmpty) supabaseUuidId,
      if (_cachedUser != null && _cachedUser!.uid.trim().isNotEmpty)
        _cachedUser!.uid.trim(),
    };
    final candidateIds = candidateIdsSet.toList();
    final candidateIdLowers = <String>{
      for (final id in candidateIds) id.toLowerCase(),
      for (final id in candidateIds) SupabaseService.toUuid(id).toLowerCase(),
    };

    int tournamentsJoined = 0;
    int tournamentsWon = 0;
    int tournamentsLost = 0;
    bool anyQuerySucceeded = false;

    try {
      final allTeamIds = <String>{};
      final isLeaderOfTeam = <String>{};
      final Map<String, DateTime?> teamJoinedAtById = {};
      final Map<String, String> teamNamesById = {};

      void registerTeamMeta(
        String rawTid, {
        String? name,
        bool isLeader = false,
        DateTime? joinedAt,
      }) {
        final tid = rawTid.trim();
        if (tid.isEmpty) return;
        final tidLower = tid.toLowerCase();
        final tidUuid = SupabaseService.toUuid(tid);
        final tidUuidLower = tidUuid.toLowerCase();
        allTeamIds.add(tid);
        if (tidUuid.isNotEmpty) allTeamIds.add(tidUuid);

        if (name != null && name.trim().isNotEmpty) {
          final cleanName = name.trim().toLowerCase();
          teamNamesById[tidLower] = cleanName;
          if (tidUuidLower.isNotEmpty) {
            teamNamesById[tidUuidLower] = cleanName;
          }
        }

        if (isLeader) {
          isLeaderOfTeam.add(tidLower);
          if (tidUuidLower.isNotEmpty) isLeaderOfTeam.add(tidUuidLower);
          teamJoinedAtById[tidLower] = null;
          if (tidUuidLower.isNotEmpty) teamJoinedAtById[tidUuidLower] = null;
        } else if (!isLeaderOfTeam.contains(tidLower)) {
          final existing = teamJoinedAtById[tidLower];
          final resolved = (existing != null && joinedAt != null)
              ? (joinedAt.isBefore(existing) ? joinedAt : existing)
              : (existing ?? joinedAt);
          teamJoinedAtById[tidLower] = resolved;
          if (tidUuidLower.isNotEmpty) {
            teamJoinedAtById[tidUuidLower] = resolved;
          }
        }
      }

      // 1. Teams led by this user
      try {
        List<dynamic> leaderTeams;
        try {
          leaderTeams = await SupabaseService.client
              .from('teams')
              .select('id, name, created_at')
              .inFilter('leader_id', candidateIds)
              .limit(30) as List;
        } catch (_) {
          leaderTeams = await SupabaseService.client
              .from('teams')
              .select('id, name')
              .inFilter('leader_id', candidateIds)
              .limit(30) as List;
        }
        anyQuerySucceeded = true;
        for (final row in leaderTeams) {
          if (row is! Map) continue;
          registerTeamMeta(
            (row['id'] ?? '').toString(),
            name: row['name']?.toString(),
            isLeader: true,
          );
        }
      } catch (_) {}

      // 2. Teams where this user is a member (with joined_at timestamp for presence checks)
      try {
        List<dynamic> memberRows;
        try {
          memberRows = await SupabaseService.client
              .from('team_members')
              .select('team_id, joined_at, created_at')
              .inFilter('user_id', candidateIds)
              .limit(30) as List;
        } catch (_) {
          try {
            memberRows = await SupabaseService.client
                .from('team_members')
                .select('team_id, joined_at')
                .inFilter('user_id', candidateIds)
                .limit(30) as List;
          } catch (_) {
            memberRows = await SupabaseService.client
                .from('team_members')
                .select('team_id')
                .inFilter('user_id', candidateIds)
                .limit(30) as List;
          }
        }
        anyQuerySucceeded = true;
        for (final r in memberRows) {
          if (r is! Map) continue;
          final tid = (r['team_id'] ?? '').toString().trim();
          final joinedAt = parseIso(r['joined_at']) ?? parseIso(r['created_at']);
          registerTeamMeta(tid, joinedAt: joinedAt);
        }
      } catch (_) {}

      // 2b. Include any cached/fetched TeamService user teams (covers members stored in teams.members array)
      try {
        final cachedTeams = TeamService().getCachedUserTeams(cleanId) ??
            await TeamService()
                .getUserTeams(cleanId)
                .timeout(const Duration(seconds: 4), onTimeout: () => const <TeamModel>[]);
        for (final t in cachedTeams) {
          final isLeader = candidateIdLowers.contains(t.leaderId.trim().toLowerCase()) ||
              candidateIdLowers.contains(SupabaseService.toUuid(t.leaderId.trim()).toLowerCase());
          registerTeamMeta(
            t.id,
            name: t.name,
            isLeader: isLeader,
          );
        }
      } catch (_) {}

      // Fetch missing team names for fallback winner_team_name resolution
      final missingNameTeamIds = <String>[];
      for (final tid in allTeamIds) {
        if (!teamNamesById.containsKey(tid.toLowerCase())) {
          missingNameTeamIds.add(tid);
        }
      }
      if (missingNameTeamIds.isNotEmpty) {
        try {
          final tRows = await SupabaseService.client
              .from('teams')
              .select('id, name')
              .inFilter('id', missingNameTeamIds)
              .limit(30);
          for (final tRow in (tRows as List)) {
            if (tRow is! Map) continue;
            final tid = (tRow['id'] ?? '').toString().trim();
            final name = (tRow['name'] ?? '').toString().trim().toLowerCase();
            if (tid.isNotEmpty && name.isNotEmpty) {
              teamNamesById[tid.toLowerCase()] = name;
              final tidUuid = SupabaseService.toUuid(tid).toLowerCase();
              if (tidUuid.isNotEmpty) teamNamesById[tidUuid] = name;
            }
          }
        } catch (_) {}
      }

      // 3. Collect tournament_registrations where this user or their team registered
      final Map<String, Map<String, dynamic>> participationByTournament = {};
      void recordRegistration(Map reg, {required bool isDirect}) {
        final tid = (reg['tournament_id'] ?? '').toString().trim();
        if (tid.isEmpty) return;
        final tidLower = tid.toLowerCase();
        final entry = participationByTournament.putIfAbsent(
          tidLower,
          () => <String, dynamic>{
            'tournamentId': tid,
            'directlyRegistered': false,
            'teamIds': <String>{},
            'registeredAt': null,
          },
        );
        final leaderId = (reg['leader_id'] ?? '').toString().trim().toLowerCase();
        final regUserId = (reg['user_id'] ?? '').toString().trim().toLowerCase();
        final bool directMatch = isDirect ||
            (leaderId.isNotEmpty &&
                (candidateIdLowers.contains(leaderId) ||
                    candidateIdLowers.contains(SupabaseService.toUuid(leaderId).toLowerCase()))) ||
            (regUserId.isNotEmpty &&
                (candidateIdLowers.contains(regUserId) ||
                    candidateIdLowers.contains(SupabaseService.toUuid(regUserId).toLowerCase())));
        if (directMatch) {
          entry['directlyRegistered'] = true;
        }
        final regTeamId = (reg['team_id'] ?? '').toString().trim();
        if (regTeamId.isNotEmpty) {
          final Set<String> tSet = entry['teamIds'] as Set<String>;
          tSet.add(regTeamId.toLowerCase());
          final regTeamUuid = SupabaseService.toUuid(regTeamId).toLowerCase();
          if (regTeamUuid.isNotEmpty) tSet.add(regTeamUuid);
        }
        final regAt = parseIso(reg['created_at']) ?? parseIso(reg['registered_at']);
        final DateTime? prevAt = entry['registeredAt'] as DateTime?;
        if (regAt != null && (prevAt == null || regAt.isBefore(prevAt))) {
          entry['registeredAt'] = regAt;
        }
      }

      try {
        final directLeaderRegs = await SupabaseService.client
            .from('tournament_registrations')
            .select()
            .inFilter('leader_id', candidateIds)
            .limit(200);
        anyQuerySucceeded = true;
        for (final r in (directLeaderRegs as List)) {
          if (r is Map) recordRegistration(r, isDirect: true);
        }
      } catch (_) {}

      try {
        final directUserRegs = await SupabaseService.client
            .from('tournament_registrations')
            .select()
            .inFilter('user_id', candidateIds)
            .limit(200);
        anyQuerySucceeded = true;
        for (final r in (directUserRegs as List)) {
          if (r is Map) recordRegistration(r, isDirect: true);
        }
      } catch (_) {}

      if (allTeamIds.isNotEmpty) {
        try {
          final teamRegs = await SupabaseService.client
              .from('tournament_registrations')
              .select()
              .inFilter('team_id', allTeamIds.toList())
              .limit(200);
          anyQuerySucceeded = true;
          for (final r in (teamRegs as List)) {
            if (r is Map) recordRegistration(r, isDirect: false);
          }
        } catch (_) {}
      }

      // 3b. Also check tournament win reward_claims for this user (preserves wins even if user later left a squad)
      final Set<String> wonTournamentIdsFromClaims = {};
      try {
        final claimRows = await SupabaseService.client
            .from('reward_claims')
            .select('week_key, team_id, status')
            .inFilter('user_id', candidateIds)
            .limit(200);
        for (final c in (claimRows as List)) {
          if (c is! Map) continue;
          final wk = (c['week_key'] ?? '').toString().trim();
          final wkLower = wk.toLowerCase();
          if (!wkLower.startsWith('tourn_') || wkLower.startsWith('tourn_proof_')) {
            continue;
          }
          final st = (c['status'] ?? '').toString().trim().toLowerCase();
          if (st == 'rejected' || st == 'cancelled' || st == 'canceled') {
            continue;
          }
          String rawTid = wk.substring(6).trim();
          final int gIdx = rawTid.toLowerCase().indexOf('_g_');
          if (gIdx > 0) {
            rawTid = rawTid.substring(0, gIdx).trim();
          }
          if (rawTid.isEmpty) continue;
          final tidLower = rawTid.toLowerCase();
          wonTournamentIdsFromClaims.add(tidLower);
          final entry = participationByTournament.putIfAbsent(
            tidLower,
            () => <String, dynamic>{
              'tournamentId': rawTid,
              'directlyRegistered': true,
              'teamIds': <String>{},
              'registeredAt': null,
            },
          );
          final cTeamId = (c['team_id'] ?? '').toString().trim();
          if (cTeamId.isNotEmpty) {
            final Set<String> tSet = entry['teamIds'] as Set<String>;
            tSet.add(cTeamId.toLowerCase());
            final cTeamUuid = SupabaseService.toUuid(cTeamId).toLowerCase();
            if (cTeamUuid.isNotEmpty) tSet.add(cTeamUuid);
          }
        }
      } catch (_) {}

      // 4. Fetch matching tournament rows to verify status, completion time, and winners
      final Map<String, Map<String, dynamic>> tournamentsByIdLower = {};
      bool tournamentsQuerySucceeded = false;
      final List<String> tournamentIdList = participationByTournament.values
          .map((e) => (e['tournamentId'] ?? '').toString().trim())
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();

      if (tournamentIdList.isNotEmpty) {
        try {
          final tRows = await SupabaseService.client
              .from('tournaments')
              .select()
              .inFilter('id', tournamentIdList);
          tournamentsQuerySucceeded = true;
          anyQuerySucceeded = true;
          for (final t in (tRows as List)) {
            if (t is! Map) continue;
            final tMap = Map<String, dynamic>.from(t);
            final id = (tMap['id'] ?? '').toString().trim().toLowerCase();
            if (id.isNotEmpty) tournamentsByIdLower[id] = tMap;
          }
        } catch (_) {
          // Fallback to cached tournaments when offline
          for (final t in SupabaseService.cachedTournaments) {
            final id = (t['id'] ?? '').toString().trim().toLowerCase();
            if (id.isNotEmpty) tournamentsByIdLower[id] = t;
          }
        }
      }

      // 5. Evaluate each participated tournament for Joined / Won / Lost
      for (final entry in participationByTournament.entries) {
        final String tidLower = entry.key;
        final Map<String, dynamic> p = entry.value;
        final Map<String, dynamic>? t = tournamentsByIdLower[tidLower];

        // Ignore orphaned registrations for tournaments that were deleted
        if (tournamentsQuerySucceeded && t == null) continue;

        final String rawStatus =
            (t?['status'] ?? '').toString().trim().toLowerCase();
        final String proofStatus =
            (t?['proof_status'] ?? '').toString().trim().toLowerCase();
        if (rawStatus == 'cancelled' || rawStatus == 'canceled') continue;

        final bool isCompleted = rawStatus == 'completed' ||
            rawStatus == 'finished' ||
            rawStatus == 'ended' ||
            proofStatus == 'approved';

        final DateTime? registeredAt = p['registeredAt'] as DateTime?;
        final DateTime? tournamentEventTime = parseIso(t?['completed_at']) ??
            parseIso(t?['ended_at']) ??
            parseIso(t?['updated_at']) ??
            parseIso(t?['start_time']) ??
            parseIso(t?['created_at']) ??
            registeredAt;

        final bool directlyRegistered = p['directlyRegistered'] == true;
        final Set<String> participatingTeamIds =
            (p['teamIds'] as Set<String>?) ?? <String>{};

        // Presence check: user must have registered directly, earned a winner claim,
        // led the team, or been a member of the team before the tournament finished.
        bool wasPresent = directlyRegistered ||
            wonTournamentIdsFromClaims.contains(tidLower);
        if (!wasPresent) {
          for (final regTeamIdLower in participatingTeamIds) {
            if (isLeaderOfTeam.contains(regTeamIdLower)) {
              wasPresent = true;
              break;
            }
            final DateTime? joinedTeamAt = teamJoinedAtById[regTeamIdLower];
            if (joinedTeamAt == null || !isCompleted) {
              wasPresent = true;
              break;
            }
            if (tournamentEventTime == null ||
                !joinedTeamAt.isAfter(
                    tournamentEventTime.add(const Duration(minutes: 10)))) {
              wasPresent = true;
              break;
            }
          }
        }
        if (!wasPresent) continue;

        tournamentsJoined++;

        String winnerIdRaw = (t?['winner_team_id'] ??
                t?['winner_user_id'] ??
                t?['winner_id'] ??
                '')
            .toString()
            .trim();
        if (winnerIdRaw.isEmpty && isCompleted) {
          winnerIdRaw = (t?['proof_team_id'] ??
                  t?['submitted_team_id'] ??
                  t?['winner_team'] ??
                  '')
              .toString()
              .trim();
        }
        final String winnerNameLower = (t?['winner_team_name'] ??
                (isCompleted && t != null ? t['proof_team_name'] : null) ??
                '')
            .toString()
            .trim()
            .toLowerCase();

        final Set<String> participatingTeamNamesLower = {
          for (final tid in participatingTeamIds)
            if (teamNamesById[tid] != null && teamNamesById[tid]!.isNotEmpty)
              teamNamesById[tid]!,
        };

        bool didWin = wonTournamentIdsFromClaims.contains(tidLower);
        if (!didWin && winnerIdRaw.isNotEmpty) {
          final wLower = winnerIdRaw.toLowerCase();
          final wUuidLower = SupabaseService.toUuid(winnerIdRaw).toLowerCase();
          if (participatingTeamIds.contains(wLower) ||
              participatingTeamIds.contains(wUuidLower) ||
              candidateIdLowers.contains(wLower) ||
              candidateIdLowers.contains(wUuidLower)) {
            didWin = true;
          }
        }
        if (!didWin &&
            winnerNameLower.isNotEmpty &&
            participatingTeamNamesLower.contains(winnerNameLower)) {
          didWin = true;
        }

        if (didWin &&
            (isCompleted ||
                winnerIdRaw.isNotEmpty ||
                wonTournamentIdsFromClaims.contains(tidLower))) {
          tournamentsWon++;
        } else if (isCompleted) {
          tournamentsLost++;
        }
      }
    } catch (_) {}

    // Avoid overwriting already-loaded stats with zeros when offline/all queries failed
    if (!anyQuerySucceeded &&
        tournamentsJoined == 0 &&
        tournamentsWon == 0 &&
        tournamentsLost == 0 &&
        (_tournamentsJoined > 0 ||
            _tournamentsWon > 0 ||
            _tournamentsLost > 0)) {
      return;
    }

    final statsPayload = {
      'joined': tournamentsJoined,
      'won': tournamentsWon,
      'lost': tournamentsLost,
    };
    _memoryStatsCache[statsKey] = statsPayload;
    if (uuidStatsKey.isNotEmpty) {
      _memoryStatsCache[uuidStatsKey] = statsPayload;
    }
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          'cached_profile_stats_v2_$statsKey',
          jsonEncode(statsPayload),
        );
      } catch (_) {}
    }());

    if (!mounted) return;
    setState(() {
      _tournamentsJoined = tournamentsJoined;
      _tournamentsWon = tournamentsWon;
      _tournamentsLost = tournamentsLost;
    });
  }

  Future<void> _checkBlockStatus() async {
    final currentUid = _authService.currentUid ?? '';
    final targetUid = (widget.userId != null && widget.userId!.trim().isNotEmpty)
        ? widget.userId!.trim()
        : currentUid;
    if (currentUid.isEmpty ||
        GamerSocialService.stringToUuid(currentUid) ==
            GamerSocialService.stringToUuid(targetUid)) {
      return;
    }

    final blocked = await _blockService.isBlocked(
      currentUid: currentUid,
      targetUid: targetUid,
    );
    final blockedBy = await _blockService.isBlockedBy(
      currentUid: currentUid,
      targetUid: targetUid,
    );
    if (!mounted) return;
    setState(() {
      _isBlockedByMe = blocked;
      _isBlockedByThem = blockedBy;
    });
  }

  Future<GamerUser?> _fetchGamerFromSupabase(String userId) async {
    final cleanId = userId.trim();
    if (cleanId.isEmpty) return null;
    try {
      final uuidRegex = RegExp(
          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
      final isUuid = uuidRegex.hasMatch(cleanId);
      final candidateUuid = isUuid ? cleanId : GamerSocialService.stringToUuid(cleanId);

      Map<String, dynamic>? row;
      if (isUuid) {
        try {
          row = await SupabaseService.client
              .from('users')
              .select()
              .eq('id', cleanId)
              .maybeSingle();
        } catch (_) {}
      }

      if (row == null) {
        try {
          row = await SupabaseService.client
              .from('users')
              .select()
              .eq('uid', cleanId)
              .maybeSingle();
        } catch (_) {}
      }

      if (row == null && uuidRegex.hasMatch(candidateUuid) && candidateUuid != cleanId) {
        try {
          row = await SupabaseService.client
              .from('users')
              .select()
              .eq('id', candidateUuid)
              .maybeSingle();
        } catch (_) {}
      }

      if (row == null) {
        try {
          row = await SupabaseService.client
              .from('users')
              .select()
              .ilike('username', cleanId)
              .limit(1)
              .maybeSingle();
        } catch (_) {}
      }

      Map<String, dynamic>? profRow;
      if (row == null) {
        final resolvedId = await _dmService.resolveToTableId(cleanId);
        if (resolvedId.isNotEmpty && uuidRegex.hasMatch(resolvedId)) {
          try {
            row = await SupabaseService.client
                .from('users')
                .select()
                .eq('id', resolvedId)
                .maybeSingle();
          } catch (_) {}

          try {
            profRow = await SupabaseService.client
                .from('profiles')
                .select()
                .eq('id', resolvedId)
                .maybeSingle();
            if (profRow != null && row == null) {
              await _dmService.ensureUserRecordLinked(
                resolvedId,
                fallbackDisplayName:
                    (profRow['display_name'] ?? profRow['username'] ?? '')
                        .toString(),
                fallbackPhotoUrl: (profRow['avatar_url'] ?? '').toString(),
              );
              row = Map<String, dynamic>.from(profRow);
            }
          } catch (_) {}
        }
      }

      if (row == null) {
        try {
          if (isUuid) {
            profRow = await SupabaseService.client
                .from('profiles')
                .select()
                .eq('id', cleanId)
                .maybeSingle();
          }
          profRow ??= await SupabaseService.client
              .from('profiles')
              .select()
              .or('username.ilike.$cleanId,display_name.ilike.$cleanId')
              .limit(1)
              .maybeSingle();

          if (profRow != null) {
            final profId = (profRow['id'] ?? cleanId).toString().trim();
            await _dmService.ensureUserRecordLinked(
              profId,
              fallbackDisplayName:
                  (profRow['display_name'] ?? profRow['username'] ?? '')
                      .toString(),
              fallbackPhotoUrl: (profRow['avatar_url'] ?? '').toString(),
            );
            row = Map<String, dynamic>.from(profRow);
          }
        } catch (_) {}
      }

      if (row != null) {
        final resolvedId = (row['id'] ?? row['uid'] ?? cleanId).toString();
        if (profRow == null && uuidRegex.hasMatch(resolvedId)) {
          try {
            profRow = await SupabaseService.client
                .from('profiles')
                .select()
                .eq('id', resolvedId)
                .maybeSingle();
          } catch (_) {}
        }

        // Merge profRow and row so non-empty fields from either table are preserved
        final mergedData = <String, dynamic>{};
        if (profRow != null) {
          mergedData.addAll(profRow);
        }
        row.forEach((key, value) {
          if (value != null) {
            if (value is String) {
              final trimmed = value.trim();
              if (trimmed.isNotEmpty &&
                  trimmed.toLowerCase() != 'null' &&
                  trimmed.toLowerCase() != 'not set') {
                mergedData[key] = value;
              } else if (!mergedData.containsKey(key) ||
                  mergedData[key] == null ||
                  mergedData[key].toString().trim().isEmpty) {
                mergedData[key] = value;
              }
            } else {
              mergedData[key] = value;
            }
          }
        });

        var gamer = GamerUser.fromMap(mergedData, resolvedId);

        bool parsePriv(dynamic val, {required bool defaultVal}) {
          if (val == null) return defaultVal;
          if (val is bool) return val;
          if (val is num) return val != 0;
          if (val is String) {
            final s = val.trim().toLowerCase();
            if (s == 'true' || s == '1' || s == 't' || s == 'yes') {
              return true;
            }
            if (s == 'false' || s == '0' || s == 'f' || s == 'no') {
              return false;
            }
          }
          return defaultVal;
        }

        final profPriv = (profRow != null && profRow['privacy_settings'] is Map)
            ? Map<String, dynamic>.from(profRow['privacy_settings'])
            : <String, dynamic>{};
        final userPriv = (row['privacy_settings'] is Map)
            ? Map<String, dynamic>.from(row['privacy_settings'])
            : <String, dynamic>{};

        dynamic pickPrivacyVal(String key, [String? altKey]) {
          // 1. Explicit privacy_settings JSON map on profiles or users
          if (profPriv[key] != null) return profPriv[key];
          if (altKey != null && profPriv[altKey] != null) return profPriv[altKey];
          if (userPriv[key] != null) return userPriv[key];
          if (altKey != null && userPriv[altKey] != null) return userPriv[altKey];
          // 2. Top-level column on profiles or users
          if (profRow != null && profRow[key] != null) return profRow[key];
          if (altKey != null && profRow != null && profRow[altKey] != null) {
            return profRow[altKey];
          }
          if (row != null && row[key] != null) return row[key];
          if (altKey != null && row != null && row[altKey] != null) {
            return row[altKey];
          }
          return null;
        }

        final nextIsPrivate = parsePriv(
          pickPrivacyVal('is_private'),
          defaultVal: false,
        );
        final nextShowUid = parsePriv(
          pickPrivacyVal('show_game_uid', 'is_uid_public'),
          defaultVal: true,
        );
        final nextShowStats = parsePriv(
          pickPrivacyVal('show_match_stats'),
          defaultVal: true,
        );
        final nextShowSquad = parsePriv(
          pickPrivacyVal('show_squad', 'show_followers'),
          defaultVal: true,
        );
        final nextShowAllies = parsePriv(
          pickPrivacyVal('show_allies', 'show_following'),
          defaultVal: true,
        );
        final nextAllowChallenges = parsePriv(
          pickPrivacyVal('allow_challenges'),
          defaultVal: true,
        );
        final nextShowGcoins = parsePriv(
          pickPrivacyVal('show_gcoins_balance', 'is_coins_public'),
          defaultVal: true,
        );
        final nextShowMainGameRank = parsePriv(
          pickPrivacyVal('show_main_game_rank', 'is_rank_public'),
          defaultVal: true,
        );
        final nextShowOnlineLastSeen = parsePriv(
          pickPrivacyVal('show_online_last_seen'),
          defaultVal: true,
        );
        final nextAllowDirectMessages = parsePriv(
          pickPrivacyVal('allow_direct_messages'),
          defaultVal: true,
        );

        final profAvatar = profRow != null
            ? DirectMessageService.normalizeAvatarUrl(
                profRow['avatar_url']?.toString(),
              )
            : '';
        final profName = profRow != null
            ? (profRow['display_name'] ?? profRow['username'] ?? '')
                .toString()
                .trim()
            : '';
        final profUsername =
            profRow != null ? (profRow['username'] ?? '').toString().trim() : '';

        gamer = gamer.copyWith(
          photoUrl: gamer.photoUrl.isNotEmpty ? gamer.photoUrl : profAvatar,
          displayName:
              (gamer.displayName.isNotEmpty && gamer.displayName != 'Gamer')
                  ? gamer.displayName
                  : (profName.isNotEmpty ? profName : gamer.displayName),
          username: gamer.username.isNotEmpty ? gamer.username : profUsername,
          isPrivate: nextIsPrivate,
          showGameUid: nextShowUid,
          showMatchStats: nextShowStats,
          showSquad: nextShowSquad,
          showAllies: nextShowAllies,
          allowChallenges: nextAllowChallenges,
          showGcoinsBalance: nextShowGcoins,
          showMainGameRank: nextShowMainGameRank,
          showOnlineLastSeen: nextShowOnlineLastSeen,
          allowDirectMessages: nextAllowDirectMessages,
          isUidPublic: nextShowUid,
          isFollowersPublic: nextShowSquad,
          isFollowingPublic: nextShowAllies,
          isCoinsPublic: nextShowGcoins,
          isRankPublic: nextShowMainGameRank,
          isGamePublic: nextShowMainGameRank,
        );

        // Keep Online & Last Seen strictly synchronized with Chat via DirectMessageService
        if (!_isOwnProfile && resolvedId.isNotEmpty) {
          try {
            final presence = await _dmService.fetchUserPresenceStatus(
              resolvedId,
              forceRefresh: true,
            );
            final bool showPresence = presence['showOnlineLastSeen'] != false;
            final bool unifiedOnline =
                showPresence && presence['isOnline'] == true;
            final DateTime? unifiedLastSeen =
                showPresence && presence['lastSeen'] is DateTime
                    ? (presence['lastSeen'] as DateTime)
                    : null;
            gamer = gamer.copyWith(
              showOnlineLastSeen: showPresence,
              isOnline: unifiedOnline,
              lastSeen: unifiedLastSeen,
            );
            _liveShowOnlineLastSeen = showPresence;
            _livePresenceOnline = unifiedOnline;
            _livePresenceLastSeen = unifiedLastSeen;
          } catch (_) {}
        }

        // Always read authoritative G-Coins balance from public.coin_wallets.g_coins
        try {
          if (_isOwnProfile) {
            final wallet = await CoinWalletService().getOrCreateWallet(resolvedId);
            final int liveBalance = WalletRepository.instance.currentGCoins > 0
                ? WalletRepository.instance.currentGCoins
                : wallet.gCoins;
            if (liveBalance > 0 || gamer.coins != liveBalance) {
              gamer = gamer.copyWith(coins: liveBalance);
            }
          } else {
            final walletRow = await SupabaseService.client
                .from('coin_wallets')
                .select('g_coins, coins')
                .eq('user_id', resolvedId)
                .maybeSingle();
            if (walletRow != null) {
              final int gVal = (walletRow['g_coins'] as num?)?.toInt() ?? 0;
              final int cVal = (walletRow['coins'] as num?)?.toInt() ?? 0;
              final int resolvedWalletCoins = gVal > 0 ? gVal : cVal;
              if (resolvedWalletCoins > 0) {
                gamer = gamer.copyWith(coins: resolvedWalletCoins);
              }
            }
          }
        } catch (_) {}

        return gamer;
      }
    } catch (e) {
      debugPrint('[GamerProfile] Fetch error: $e');
    }
    return null;
  }

  /// Checks `squad_members` table to determine if [viewerUid] is in [ownerUid]'s squad.
  Future<bool> _checkViewerInOwnerSquad(
    String viewerUid,
    String ownerUid,
  ) async {
    final cleanViewer = viewerUid.trim();
    final cleanOwner = ownerUid.trim();
    if (cleanViewer.isEmpty || cleanOwner.isEmpty) return false;

    final viewerUuid = GamerSocialService.stringToUuid(cleanViewer).toLowerCase();
    final ownerUuid = GamerSocialService.stringToUuid(cleanOwner).toLowerCase();
    final viewerKeys = <String>{
      cleanViewer.toLowerCase(),
      viewerUuid,
    };
    final ownerKeys = <String>{
      cleanOwner.toLowerCase(),
      ownerUuid,
    };
    if (viewerKeys.intersection(ownerKeys).isNotEmpty) return true;

    if (!TeamService.hasSquadMembersTable) return false;

    try {
      List<dynamic> rows = const [];
      try {
        rows = await SupabaseService.client
            .from('squad_members')
            .select()
            .or(
              'user_id.eq.$viewerUuid,user_id.eq.$ownerUuid,user_id.eq.$cleanViewer,user_id.eq.$cleanOwner',
            );
      } catch (e) {
        final err = e.toString().toLowerCase();
        if (err.contains('42p01') ||
            err.contains('pgrst205') ||
            err.contains('does not exist')) {
          TeamService.markSquadMembersTableMissing();
          return false;
        }
        rows = await SupabaseService.client
            .from('squad_members')
            .select()
            .limit(200);
      }

      final viewerSquadIds = <String>{};
      final ownerSquadIds = <String>{};

      for (final raw in rows) {
        if (raw is! Map) continue;
        final row = Map<String, dynamic>.from(raw);
        final values = row.values
            .where((v) => v != null)
            .map((v) => v.toString().trim().toLowerCase())
            .where((s) => s.isNotEmpty)
            .toSet();

        // Direct row linking owner and viewer (e.g. squad_owner_id + member_id / user_id)
        if (values.intersection(viewerKeys).isNotEmpty &&
            values.intersection(ownerKeys).isNotEmpty) {
          return true;
        }

        final rowUserId = (row['user_id'] ??
                row['member_id'] ??
                row['player_id'] ??
                row['follower_id'] ??
                '')
            .toString()
            .trim()
            .toLowerCase();
        final rowOwnerId = (row['owner_id'] ??
                row['squad_owner_id'] ??
                row['leader_id'] ??
                row['following_id'] ??
                '')
            .toString()
            .trim()
            .toLowerCase();
        final rowSquadId =
            (row['squad_id'] ?? row['team_id'] ?? '').toString().trim().toLowerCase();

        if (viewerKeys.contains(rowUserId) && ownerKeys.contains(rowOwnerId)) {
          return true;
        }
        if (viewerKeys.contains(rowUserId) && ownerKeys.contains(rowSquadId)) {
          return true;
        }
        if (rowSquadId.isNotEmpty) {
          if (viewerKeys.contains(rowUserId)) {
            viewerSquadIds.add(rowSquadId);
          }
          if (ownerKeys.contains(rowUserId) || ownerKeys.contains(rowOwnerId)) {
            ownerSquadIds.add(rowSquadId);
          }
        }
      }

      if (viewerSquadIds.intersection(ownerSquadIds).isNotEmpty) {
        return true;
      }

      if (viewerSquadIds.isNotEmpty) {
        try {
          final leaderTeams = await SupabaseService.client
              .from('teams')
              .select('id, team_id')
              .or('leader_id.eq.$ownerUuid,leader_id.eq.$cleanOwner');
          for (final t in (leaderTeams as List)) {
            if (t is! Map) continue;
            final tid = (t['id'] ?? '').toString().trim().toLowerCase();
            final tcode = (t['team_id'] ?? '').toString().trim().toLowerCase();
            if (viewerSquadIds.contains(tid) ||
                (tcode.isNotEmpty && viewerSquadIds.contains(tcode))) {
              return true;
            }
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[GamerProfile] squad_members check note: $e');
    }

    return false;
  }

  Future<void> _handleSendPlayerChallenge(
    GamerUser targetUser,
    String currentUid,
  ) async {
    if (currentUid.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('login_required_prompt'.tr()),
          action: SnackBarAction(
            label: 'btn_login'.tr(),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const GamerAuthScreen()),
              );
            },
          ),
        ),
      );
      return;
    }

    if (!targetUser.allowChallenges) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This player has disabled challenge requests in their privacy settings.',
          ),
          backgroundColor: Color(0xFFFF4655),
        ),
      );
      return;
    }

    final canReceive =
        await ChallengeService().canUserReceiveChallenges(targetUser.uid);
    if (!canReceive) {
      if (!mounted) return;
      setState(() {
        _cachedUser = _cachedUser?.copyWith(allowChallenges: false);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This player has disabled challenge requests in their privacy settings.',
          ),
          backgroundColor: Color(0xFFFF4655),
        ),
      );
      return;
    }

    if (!mounted) return;

    final currentGamer = _authService.currentGamer;
    final List<String> games = ['BGMI', 'Free Fire', 'PUBG Mobile', 'COD Mobile'];
    final List<String> modes = [
      'TDM 1v1 Warehouse',
      'Classic 1v1',
      'Custom Room 1v1',
    ];
    final List<String> weaponRules = [
      'M416 Only',
      'All Weapons',
      'Sniper / AWM Only',
    ];

    String selectedGame = games.contains(targetUser.favoriteGame)
        ? targetUser.favoriteGame
        : games.first;
    String selectedMode = modes.first;
    String selectedWeapon = weaponRules.first;
    bool isSending = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final targetDisplayName = targetUser.displayName.isNotEmpty
              ? targetUser.displayName
              : targetUser.username;
          return Container(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            decoration: BoxDecoration(
              color: ThemeService.card,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(20)),
              border: Border.all(color: ThemeService.border),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: ThemeService.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF8A00).withOpacity(0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.sports_mma_rounded,
                        color: Color(0xFFFF8A00),
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'send_challenge'.tr(),
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                          Text(
                            'Challenge @$targetDisplayName to a 1v1 match',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  'Game',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: games.map((g) {
                    final selected = selectedGame == g;
                    return ChoiceChip(
                      label: Text(g),
                      selected: selected,
                      selectedColor: const Color(0xFF1877F2),
                      backgroundColor: ThemeService.cardSecondary,
                      labelStyle: TextStyle(
                        color:
                            selected ? Colors.white : ThemeService.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                      onSelected: isSending
                          ? null
                          : (_) => setSheetState(() => selectedGame = g),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                Text(
                  'Mode',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: modes.map((m) {
                    final selected = selectedMode == m;
                    return ChoiceChip(
                      label: Text(m),
                      selected: selected,
                      selectedColor: const Color(0xFF1877F2),
                      backgroundColor: ThemeService.cardSecondary,
                      labelStyle: TextStyle(
                        color:
                            selected ? Colors.white : ThemeService.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                      onSelected: isSending
                          ? null
                          : (_) => setSheetState(() => selectedMode = m),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                Text(
                  'Weapon Rule',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: weaponRules.map((w) {
                    final selected = selectedWeapon == w;
                    return ChoiceChip(
                      label: Text(w),
                      selected: selected,
                      selectedColor: const Color(0xFF1877F2),
                      backgroundColor: ThemeService.cardSecondary,
                      labelStyle: TextStyle(
                        color:
                            selected ? Colors.white : ThemeService.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                      onSelected: isSending
                          ? null
                          : (_) => setSheetState(() => selectedWeapon = w),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1877F2),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: isSending
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.sports_mma_rounded, size: 18),
                    label: Text(
                      isSending ? 'Sending...' : 'send_challenge'.tr(),
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    onPressed: isSending
                        ? null
                        : () async {
                            setSheetState(() => isSending = true);
                            try {
                              final challengerName = (currentGamer != null &&
                                      currentGamer.displayName.isNotEmpty)
                                  ? currentGamer.displayName
                                  : (currentGamer?.username ?? 'Challenger');
                              final challenge = GamerChallenge(
                                id: '',
                                challengerId: currentUid,
                                challengerName: challengerName,
                                challengerAvatar: currentGamer?.photoUrl ?? '',
                                challengedId: targetUser.uid,
                                challengedName: targetDisplayName,
                                challengedAvatar: targetUser.photoUrl,
                                game: selectedGame,
                                mode: selectedMode,
                                weaponRule: selectedWeapon,
                              );
                              await ChallengeService().sendChallenge(challenge);
                              if (ctx.mounted) {
                                Navigator.pop(ctx);
                              }
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Challenge sent to $targetDisplayName!',
                                    ),
                                    backgroundColor: const Color(0xFF00FF88),
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );
                              }
                            } catch (e) {
                              if (ctx.mounted) {
                                setSheetState(() => isSending = false);
                              }
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      e.toString().replaceFirst(
                                            'Exception: ',
                                            '',
                                          ),
                                    ),
                                    backgroundColor: const Color(0xFFFF4655),
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );
                              }
                            }
                          },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _handleToggleAlly(String currentUid) async {
    if (currentUid.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('login_required_prompt'.tr()),
          action: SnackBarAction(
            label: 'btn_login'.tr(),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const GamerAuthScreen()),
              );
            },
          ),
        ),
      );
      return;
    }

    if (_isBlockedByMe) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('blocked_users_sub'.tr()),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
      return;
    }

    final ok = await _socialController.toggleAlly(currentUid: currentUid);
    if (ok && _cachedUser != null) {
      unawaited(
        _refreshDmAccessState(
          currentUid: currentUid,
          targetUserId: _cachedUser!.uid,
          forceRefresh: true,
        ),
      );
    }
    if (!ok && mounted) {
      final err = _socialController.errorMessage ?? 'action_failed'.tr();
      _socialController.clearError();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(err),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
    }
  }

  Future<void> _openDirectMessage(GamerUser user, String currentUid) async {
    if (currentUid.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('login_required_prompt'.tr()),
          action: SnackBarAction(
            label: 'btn_login'.tr(),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const GamerAuthScreen()),
              );
            },
          ),
        ),
      );
      return;
    }

    final resolvedTargetId = await _dmService
        .resolveToTableId(user.uid)
        .timeout(const Duration(seconds: 4), onTimeout: () => user.uid);
    final finalOtherId =
        resolvedTargetId.isNotEmpty ? resolvedTargetId : user.uid;

    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GamerChatScreen(
          otherUserId: finalOtherId,
          otherUserName:
              user.displayName.isNotEmpty ? user.displayName : user.username,
          otherUserPhoto: user.photoUrl,
          otherUserVerified: user.hasBlueTick,
        ),
      ),
    );
  }

  void _shareProfile(GamerUser user) {
    final displayName =
        user.displayName.isNotEmpty ? user.displayName : user.username;
    final game = user.favoriteGame.isNotEmpty ? user.favoriteGame : 'BGMI';

    final bool hasValidRank = user.isRankApproved &&
        user.rank.isNotEmpty &&
        user.rank.toLowerCase() != 'none' &&
        user.rank.toLowerCase() != 'skip';

    final rankStr = hasValidRank ? user.rank : null;
    final bioStr = user.bio.trim().isNotEmpty ? user.bio.trim() : null;
    final liveSquadCount = _socialController.targetUid.isNotEmpty
        ? _socialController.squadCount
        : user.squadCount;

    AppShareService.shareProfile(
      displayName: displayName,
      username: user.username,
      game: game,
      rank: rankStr,
      squadCount: liveSquadCount,
      postsCount: _livePostsCount ?? user.postsCount,
      bio: bioStr,
    );
  }

  Future<void> _openCreatePostAndRefresh(GamerUser user) async {
    if (!_isOwnProfile) return;
    final created = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => const CreatePostScreen(),
      ),
    );
    if (!mounted) return;
    if (created == true) {
      ProfileService().invalidateCache(user.uid);
      final currentAuthUid = _authService.currentUid ?? '';
      if (currentAuthUid.isNotEmpty) {
        ProfileService().invalidateCache(currentAuthUid);
      }
      _tabController.animateTo(0);
      setState(() {
        final nextCount = (_livePostsCount ?? user.postsCount) + 1;
        _livePostsCount = nextCount;
        _cachedUser = _cachedUser?.copyWith(postsCount: nextCount);
        _postsRefreshVersion++;
      });
      await _refreshSilently();
    }
  }

  void _copyToClipboard({
    required String value,
    required String feedbackMessage,
    Color backgroundColor = const Color(0xFF00FF88),
  }) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'not set') {
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Game UID not set',
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
            ),
          ),
          backgroundColor: Color(0xFFFF8A00),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    Clipboard.setData(ClipboardData(text: trimmed));
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          feedbackMessage,
          style: const TextStyle(
            color: Colors.black,
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: backgroundColor,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _openFullScreenImagePreview({
    required String imageUrl,
    required String title,
    String displayName = '',
    bool isAvatar = false,
  }) {
    final trimmedUrl = imageUrl.trim();
    final isPreset = trimmedUrl.startsWith('preset:');
    final hasNetworkImage = trimmedUrl.isNotEmpty && !isPreset;

    if (!hasNetworkImage && !isAvatar) return;

    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close Image Preview',
      barrierColor: Colors.black.withOpacity(0.92),
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (dialogContext, animation, secondaryAnimation) {
        return Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.black.withOpacity(0.55),
            elevation: 0,
            automaticallyImplyLeading: false,
            title: Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              IconButton(
                icon: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.14),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.close_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
                tooltip: 'Close',
                onPressed: () => Navigator.of(dialogContext).pop(),
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(dialogContext).pop(),
            child: Center(
              child: GestureDetector(
                onTap: () {}, // Prevent tap on image itself from closing modal
                child: InteractiveViewer(
                  panEnabled: true,
                  minScale: 0.8,
                  maxScale: 4.5,
                  child: hasNetworkImage
                      ? CachedNetworkImage(
                          imageUrl: trimmedUrl,
                          fit: BoxFit.contain,
                          placeholder: (context, url) => const Center(
                            child: CircularProgressIndicator(
                              color: Color(0xFFFF7A00),
                            ),
                          ),
                          errorWidget: (context, url, error) => isAvatar
                              ? GamerAvatar(
                                  photoUrl: trimmedUrl,
                                  displayName: displayName,
                                  radius: 120,
                                )
                              : const Icon(
                                  Icons.broken_image_rounded,
                                  color: Colors.white54,
                                  size: 64,
                                ),
                        )
                      : GamerAvatar(
                          photoUrl: trimmedUrl,
                          displayName: displayName,
                          radius: 125,
                        ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildStatColumn(
    String count,
    String label,
    VoidCallback? onTap, {
    IconData? icon,
    Color iconColor = const Color(0xFF1877F2),
    String? statusPillText,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 15, color: iconColor),
                  const SizedBox(width: 5),
                ],
                Text(
                  count,
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 18,
                    height: 1.15,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                height: 1.15,
              ),
            ),
            if (statusPillText != null && statusPillText.isNotEmpty) ...[
              const SizedBox(height: 5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF8A00).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0xFFFF8A00).withOpacity(0.38),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.lock_outline_rounded,
                      size: 10,
                      color: Color(0xFFFF8A00),
                    ),
                    const SizedBox(width: 3),
                    Text(
                      statusPillText,
                      maxLines: 1,
                      style: const TextStyle(
                        color: Color(0xFFFF8A00),
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSinglePostsStatCard({
    required String count,
    required String label,
    required VoidCallback onTap,
    String? statusPillText,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: const Color(0xFF1877F2).withOpacity(0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                Icons.grid_view_rounded,
                color: Color(0xFF1877F2),
                size: 19,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        count,
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.w900,
                          fontSize: 18,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        maxLines: 1,
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  if (statusPillText != null && statusPillText.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      statusPillText == 'Squad Only'
                          ? 'Visible to squad members only'
                          : 'Private profile posts',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (statusPillText != null && statusPillText.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF8A00).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: const Color(0xFFFF8A00).withOpacity(0.4),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.lock_outline_rounded,
                      size: 12,
                      color: Color(0xFFFF8A00),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      statusPillText,
                      maxLines: 1,
                      style: const TextStyle(
                        color: Color(0xFFFF8A00),
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactProfileActionButton({
    required String label,
    required Color backgroundColor,
    required Color foregroundColor,
    required Color borderColor,
    IconData? icon,
    Color? iconColor,
    bool isLoading = false,
    VoidCallback? onTap,
    String? tooltip,
  }) {
    final buttonBody = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: isLoading ? null : onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: borderColor),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (isLoading)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: iconColor ?? foregroundColor,
                  ),
                )
              else if (icon != null)
                Icon(
                  icon,
                  size: 15,
                  color: iconColor ?? foregroundColor,
                ),
              if (isLoading || icon != null) const SizedBox(width: 5),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      color: foregroundColor,
                      fontWeight: FontWeight.w800,
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (tooltip != null && tooltip.isNotEmpty) {
      return Tooltip(message: tooltip, child: buttonBody);
    }
    return buttonBody;
  }

  Widget _buildMatchStatsSummaryCard() {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ThemeService.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.emoji_events_outlined,
                color: Color(0xFF00E5FF),
                size: 13,
              ),
              const SizedBox(width: 5),
              Text(
                'TOURNAMENT STATS',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.7,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Column(
                  children: [
                    const Icon(
                      Icons.military_tech_rounded,
                      color: Color(0xFF00E5FF),
                      size: 18,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$_tournamentsJoined',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Joined',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Container(height: 28, width: 1, color: ThemeService.border),
              Expanded(
                child: Column(
                  children: [
                    const Icon(
                      Icons.emoji_events_rounded,
                      color: Color(0xFFFFD700),
                      size: 18,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$_tournamentsWon',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Won',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Container(height: 28, width: 1, color: ThemeService.border),
              Expanded(
                child: Column(
                  children: [
                    const Icon(
                      Icons.highlight_off_rounded,
                      color: Color(0xFFFF5252),
                      size: 18,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$_tournamentsLost',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Lost',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTeamEligibilityCard(int coins, {bool showGcoinsBalance = true}) {
    final isLeaderEligible = coins >= 1000;
    final isMemberEligible = coins >= 500;

    final Color badgeColor = isLeaderEligible
        ? const Color(0xFF00FF88)
        : isMemberEligible
            ? const Color(0xFFFFB800)
            : const Color(0xFFFF4655);

    final String title = isLeaderEligible
        ? 'eligible_leader_and_member'.tr()
        : isMemberEligible
            ? 'eligible_member_only'.tr()
            : 'ineligible_low_balance'.tr();

    final String subtitle = isLeaderEligible
        ? 'can_create_team_desc'.tr()
        : isMemberEligible
            ? 'can_join_team_need_coins_desc'.tr()
            : 'min_coins_to_remain_desc'.tr();

    final IconData icon = isLeaderEligible
        ? Icons.verified_user_rounded
        : isMemberEligible
            ? Icons.shield_outlined
            : Icons.warning_amber_rounded;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: badgeColor.withOpacity(0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: badgeColor.withOpacity(0.4), width: 1.2),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: badgeColor.withOpacity(0.18),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: badgeColor, size: 20),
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
                        title,
                        style: TextStyle(
                          color: badgeColor,
                          fontWeight: FontWeight.w900,
                          fontSize: 12.5,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (showGcoinsBalance) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: badgeColor.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${NumberFormat('#,###').format(coins)} G-Coins',
                          style: TextStyle(
                            color: badgeColor,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAboutTile({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ThemeService.border),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: iconColor.withOpacity(0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: iconColor, size: 20),
        ),
        title: Text(
          title,
          style: TextStyle(
            color: ThemeService.textSecondary,
            fontSize: 11.5,
            fontWeight: FontWeight.bold,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            subtitle,
            style: TextStyle(
              color: ThemeService.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
        trailing: trailing,
        onTap: onTap,
      ),
    );
  }

  Widget _buildPrivateProfileLockedCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFFFF8A00).withOpacity(0.45),
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFFFF8A00).withOpacity(0.14),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.lock_rounded,
              color: Color(0xFFFF8A00),
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Private Profile — Only squad members can view details',
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentUid = _authService.currentUid ?? '';
    final bool isMe = _isOwnProfile;

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return ValueListenableBuilder<String>(
          valueListenable: LanguageService.currentLanguage,
          builder: (context, langCode, _) {
            if (!isMe && _isBlockedByThem) {
              return Scaffold(
                backgroundColor: ThemeService.bg,
                appBar: AppBar(
                  backgroundColor: ThemeService.appBarBg,
                  elevation: 1,
                  iconTheme: IconThemeData(color: ThemeService.textPrimary),
                ),
                body: Center(
                  child: Text(
                    'profile_not_available'.tr(),
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ),
              );
            }

            if (_cachedUser == null) {
              if (!_initialFetchDone) {
                return Scaffold(
                  backgroundColor: ThemeService.bg,
                  body: const Center(
                    child: CircularProgressIndicator(color: Color(0xFF1877F2)),
                  ),
                );
              }

              return Scaffold(
                backgroundColor: ThemeService.bg,
                appBar: AppBar(
                  backgroundColor: ThemeService.appBarBg,
                  elevation: 1,
                  title: Text('nav_profile'.tr()),
                ),
                body: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    child: _profileNetworkError
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.wifi_off_rounded,
                                size: 48,
                                color: Color(0xFFFFCA28),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'Could not load profile on slow connection.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 14),
                              ElevatedButton.icon(
                                onPressed: () {
                                  setState(() {
                                    _initialFetchDone = false;
                                    _profileNetworkError = false;
                                  });
                                  unawaited(_prefetchCurrentUser());
                                },
                                icon: const Icon(Icons.refresh_rounded, size: 18),
                                label: const Text('Retry'),
                              ),
                            ],
                          )
                        : isMe
                            ? ElevatedButton(
                                onPressed: () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => const CreateGamerIdScreen(),
                                    ),
                                  );
                                },
                                child: Text('btn_create_gamer_id'.tr()),
                              )
                            : Container(
                            padding: const EdgeInsets.all(24),
                            decoration: BoxDecoration(
                              color: ThemeService.card,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: ThemeService.border),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 64,
                                  height: 64,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1877F2)
                                        .withOpacity(0.14),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.sports_esports_outlined,
                                    color: Color(0xFF00E5FF),
                                    size: 32,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  'Gamer Profile Not Linked Yet',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 17,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'This user has registered an account but has not finished setting up their Gamer ID details yet.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 13,
                                    height: 1.4,
                                  ),
                                ),
                                const SizedBox(height: 20),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    OutlinedButton.icon(
                                      onPressed: () {
                                        if (Navigator.canPop(context)) {
                                          Navigator.pop(context);
                                        }
                                      },
                                      icon: const Icon(
                                        Icons.arrow_back_rounded,
                                        size: 16,
                                      ),
                                      label: const Text('Go Back'),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor:
                                            ThemeService.textPrimary,
                                        side: BorderSide(
                                          color: ThemeService.border,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    ElevatedButton.icon(
                                      onPressed: () {
                                        setState(() {
                                          _initialFetchDone = false;
                                        });
                                        _prefetchCurrentUser();
                                      },
                                      icon: const Icon(
                                        Icons.refresh_rounded,
                                        size: 16,
                                      ),
                                      label: const Text('Retry'),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor:
                                            const Color(0xFF1877F2),
                                        foregroundColor: Colors.white,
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

            final user = _cachedUser!;
            final bool isLockedPrivate =
                !isMe && user.isPrivate && !_isViewerInOwnerSquad;
            final bool canShowGameUid =
                isMe || (!isLockedPrivate && user.showGameUid);
            final bool canShowMatchStats =
                isMe || (!isLockedPrivate && user.showMatchStats);
            final bool canShowSquad =
                isMe || (!isLockedPrivate && user.showSquad);
            final bool canShowAllies =
                isMe || (!isLockedPrivate && user.showAllies);
            final bool canAllowChallenges = isMe || user.allowChallenges;
            final bool canShowGcoinsBalance =
                isMe || (!isLockedPrivate && user.showGcoinsBalance);
            final bool canShowMainGameRank =
                isMe || (!isLockedPrivate && user.showMainGameRank);
            final bool canShowOnlineLastSeen =
                isMe || (!isLockedPrivate && user.showOnlineLastSeen);
            final bool canAllowDirectMessages = isMe ||
                (_dmAccessForViewer != null
                    ? _dmAccessForViewer!.allowed
                    : (user.allowDirectMessages &&
                        (_socialController.isAlly || _isViewerInOwnerSquad)));

            final gameEmoji = GamerTheme.gameEmojis[user.favoriteGame] ?? '🎮';
            final referralCode = CoinWalletService().getReferralCode(user.uid);
            final userRank = (user.selectedRank.isNotEmpty &&
                    user.selectedRank != 'None')
                ? user.selectedRank
                : (user.rank.isNotEmpty && user.rank != 'None'
                    ? user.rank
                    : 'Bronze');
            final joinedDate = user.createdAt != null
                ? DateFormat('dd MMM yyyy').format(user.createdAt!)
                : 'Recent Member';
            final rawGameUid = user.gameId.trim();
            final hasValidGameUid = rawGameUid.isNotEmpty &&
                rawGameUid.toLowerCase() != 'not set' &&
                rawGameUid != user.uid;
            final gameUidDisplay = hasValidGameUid ? rawGameUid : 'Not set';
            final gameUidCopyValue = hasValidGameUid ? rawGameUid : '';

            return Scaffold(
              backgroundColor: ThemeService.bg,
              body: RefreshIndicator(
                color: const Color(0xFF1877F2),
                onRefresh: () async {
                  await _refreshSilently();
                  if (mounted) {
                    setState(() {
                      _postsRefreshVersion++;
                    });
                  }
                },
                child: CustomScrollView(
                  controller: _profileScrollController,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverAppBar(
                      expandedHeight: 250,
                      pinned: true,
                      backgroundColor: ThemeService.card,
                      elevation: 1,
                      automaticallyImplyLeading: !isMe,
                      iconTheme: IconThemeData(color: ThemeService.textPrimary),
                      actions: [
                        if (isMe) ...[
                          ValueListenableBuilder<int>(
                            valueListenable:
                                WalletRepository.instance.gCoinsBalance,
                            builder: (context, repoCoins, _) {
                              final int liveGCoins = repoCoins > 0
                                  ? repoCoins
                                  : (CoinWalletService()
                                          .currentWallet
                                          ?.gCoins ??
                                      user.coins);
                              return Center(
                                child: Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(20),
                                    onTap: () {
                                      Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) =>
                                              const CoinWalletScreen(),
                                        ),
                                      );
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFFD700)
                                            .withOpacity(0.14),
                                        borderRadius: BorderRadius.circular(20),
                                        border: Border.all(
                                          color: const Color(0xFFFFD700)
                                              .withOpacity(0.45),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(
                                            Icons.monetization_on_rounded,
                                            color: Color(0xFFFFD700),
                                            size: 15,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            '$liveGCoins',
                                            style: const TextStyle(
                                              color: Color(0xFFFFD700),
                                              fontWeight: FontWeight.w900,
                                              fontSize: 12,
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          const Text(
                                            '🎁',
                                            style: TextStyle(fontSize: 11),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                          IconButton(
                            icon: Icon(
                              Icons.settings_rounded,
                              color: ThemeService.textSecondary,
                            ),
                            onPressed: () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const ProfileScreen(),
                                ),
                              );
                            },
                          ),
                        ]
                        else ...[
                          IconButton(
                            icon: Icon(
                              Icons.chat_bubble_outline_rounded,
                              color: ThemeService.textSecondary,
                            ),
                            tooltip: 'Message',
                            onPressed: () =>
                                _openDirectMessage(user, currentUid),
                          ),
                          IconButton(
                            icon: Icon(
                              Icons.share_rounded,
                              color: ThemeService.textSecondary,
                            ),
                            tooltip: 'share'.tr(),
                            onPressed: () => _shareProfile(user),
                          ),
                        ],
                      ],
                      flexibleSpace: FlexibleSpaceBar(
                        background: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                final effectiveCoverUrl = user.coverUrl.isNotEmpty
                                    ? user.coverUrl
                                    : 'https://images.unsplash.com/photo-1542751371-adc38448a05e?w=1200&auto=format&fit=crop&q=80';
                                final displayLabel = user.displayName.isNotEmpty
                                    ? user.displayName
                                    : user.username;
                                _openFullScreenImagePreview(
                                  imageUrl: effectiveCoverUrl,
                                  title: '$displayLabel • Cover Photo',
                                  displayName: displayLabel,
                                  isAvatar: false,
                                );
                              },
                              child: Container(
                                height: 175,
                                width: double.infinity,
                                decoration: BoxDecoration(
                                  color: ThemeService.cardSecondary,
                                ),
                                child: CachedNetworkImage(
                                  imageUrl: user.coverUrl.isNotEmpty
                                      ? user.coverUrl
                                      : 'https://images.unsplash.com/photo-1542751371-adc38448a05e?w=1200&auto=format&fit=crop&q=80',
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                            Positioned(
                              top: 129,
                              left: 20,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  final displayLabel = user.displayName.isNotEmpty
                                      ? user.displayName
                                      : user.username;
                                  _openFullScreenImagePreview(
                                    imageUrl: user.photoUrl,
                                    title: '$displayLabel • Profile Photo',
                                    displayName: displayLabel,
                                    isAvatar: true,
                                  );
                                },
                                child: Container(
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: ThemeService.card,
                                      width: 4,
                                    ),
                                  ),
                                  child: GamerAvatar(
                                    key: ValueKey(
                                      'avatar_${user.uid}_${user.photoUrl}',
                                    ),
                                    photoUrl: user.photoUrl,
                                    displayName: user.displayName,
                                    radius: 46,
                                    borderColor: Colors.transparent,
                                    frameId: user.activeFrame,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    user.displayName.isNotEmpty
                                        ? user.displayName
                                        : user.username,
                                    style: TextStyle(
                                      color: ThemeService.textPrimary,
                                      fontSize: 22,
                                      fontWeight: FontWeight.w900,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                ValueListenableBuilder<int>(
                                  valueListenable:
                                      VerificationService.cacheVersionNotifier,
                                  builder: (context, _, __) {
                                    final bool isVerified = user.isOwnerUser ||
                                        (VerificationService
                                                .getCachedVerifiedStatus(
                                              user.uid,
                                            ) ??
                                            user.hasBlueTick);
                                    if (!isVerified) {
                                      return const SizedBox.shrink();
                                    }
                                    return const Padding(
                                      padding: EdgeInsets.only(left: 5),
                                      child: Icon(
                                        Icons.verified,
                                        color: Color(0xFF1D9BF0),
                                        size: 18,
                                      ),
                                    );
                                  },
                                ),
                                if (TournamentHostService.isTournamentHostRole(
                                    _profileRole)) ...[
                                  const SizedBox(width: 6),
                                  const TournamentHostBadge(),
                                ],
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '@${user.username}',
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (!isMe &&
                                (_liveShowOnlineLastSeen ?? canShowOnlineLastSeen) &&
                                ((_livePresenceOnline ?? user.isOnline) ||
                                    (_livePresenceLastSeen ?? user.lastSeen) != null)) ...[
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: (_livePresenceOnline ?? user.isOnline)
                                          ? const Color(0xFF00FF88)
                                          : ThemeService.textSecondary,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      DirectMessageService.formatLastSeen(
                                        _livePresenceLastSeen ?? user.lastSeen,
                                        isOnline: _livePresenceOnline ?? user.isOnline,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: (_livePresenceOnline ?? user.isOnline)
                                            ? const Color(0xFF00FF88)
                                            : ThemeService.textSecondary,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                            if ((isMe || (!isLockedPrivate && user.isBioPublic)) &&
                                user.bio.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Text(
                                user.bio,
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontSize: 13.5,
                                  height: 1.35,
                                ),
                              ),
                            ],

                            // Early Bird Banner & Personal Reward Claim Card for own profile
                            if (isMe) ...[
                              const SizedBox(height: 10),
                              EarlyBirdBannerWidget(userId: user.uid),
                              const SizedBox(height: 10),
                              _buildPersonalTournamentRewardCard(user.uid),
                            ],

                            // Leader & Member Eligibility Banner & G-Coins badge
                            if (canShowGcoinsBalance) ...[
                              const SizedBox(height: 14),
                              ValueListenableBuilder<int>(
                                valueListenable:
                                    WalletRepository.instance.gCoinsBalance,
                                builder: (context, repoCoins, _) {
                                  final int liveGCoins = isMe
                                      ? (repoCoins > 0
                                          ? repoCoins
                                          : (CoinWalletService()
                                                  .currentWallet
                                                  ?.gCoins ??
                                              user.coins))
                                      : user.coins;
                                  return _buildTeamEligibilityCard(
                                    liveGCoins,
                                    showGcoinsBalance: canShowGcoinsBalance,
                                  );
                                },
                              ),
                            ],

                            if (isLockedPrivate) ...[
                              const SizedBox(height: 14),
                              _buildPrivateProfileLockedCard(),
                            ],

                            const SizedBox(height: 14),

                            ListenableBuilder(
                              listenable: _socialController,
                              builder: (context, _) {
                                final liveSquadCount =
                                    _socialController.targetUid.isNotEmpty
                                        ? _socialController.squadCount
                                        : user.squadCount;
                                final liveAlliesCount =
                                    _socialController.targetUid.isNotEmpty
                                        ? _socialController.alliesCount
                                        : user.alliesCount;
                                final isAllied = _socialController.isAlly;
                                final isToggling = _socialController.isToggling;

                                final int resolvedPostsCount =
                                    _livePostsCount != null &&
                                            _livePostsCount! > user.postsCount
                                        ? _livePostsCount!
                                        : user.postsCount;
                                final String? postsPrivacyStatusPill =
                                    isLockedPrivate
                                        ? 'Squad Only'
                                        : (user.isPrivate ? 'Private' : null);
                                final bool canManageDmLock = isAllied ||
                                    _isViewerInOwnerSquad ||
                                    (_dmAccessForViewer?.isFriendOrTeammate ??
                                        false);
                                final bool isDmUnlockedState =
                                    _myDmUnlockedForProfileUser &&
                                        (canAllowDirectMessages ||
                                            ((isAllied ||
                                                    _isViewerInOwnerSquad) &&
                                                user.allowDirectMessages &&
                                                (_dmAccessForViewer
                                                        ?.isUnlockedForUser ??
                                                    true)));

                                void handlePostsTap() {
                                  if (_activeTabIndex != 0) {
                                    setState(() {
                                      _activeTabIndex = 0;
                                    });
                                  }
                                  _tabController.animateTo(0);
                                }

                                return Column(
                                  children: [
                                    Container(
                                      padding: EdgeInsets.symmetric(
                                        vertical: (!canShowSquad && !canShowAllies)
                                            ? 4
                                            : 12,
                                      ),
                                      decoration: BoxDecoration(
                                        color: ThemeService.card,
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: ThemeService.border,
                                        ),
                                      ),
                                      child: (!canShowSquad && !canShowAllies)
                                          ? _buildSinglePostsStatCard(
                                              count: '$resolvedPostsCount',
                                              label: 'posts'.tr(),
                                              onTap: handlePostsTap,
                                              statusPillText:
                                                  postsPrivacyStatusPill,
                                            )
                                          : Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.spaceAround,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Expanded(
                                                  child: _buildStatColumn(
                                                    '$resolvedPostsCount',
                                                    'posts'.tr(),
                                                    handlePostsTap,
                                                    icon: Icons.grid_view_rounded,
                                                    iconColor:
                                                        const Color(0xFF1877F2),
                                                    statusPillText:
                                                        postsPrivacyStatusPill,
                                                  ),
                                                ),
                                                if (canShowSquad) ...[
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      top: 10,
                                                    ),
                                                    child: Container(
                                                      height: 28,
                                                      width: 1,
                                                      color: ThemeService.border,
                                                    ),
                                                  ),
                                                  Expanded(
                                                    child: _buildStatColumn(
                                                      '$liveSquadCount',
                                                      'squad'.tr(),
                                                      () async {
                                                        await Navigator.of(
                                                                context)
                                                            .push(
                                                          MaterialPageRoute(
                                                            builder: (_) =>
                                                                SquadAlliesScreen(
                                                              userId: user.uid,
                                                              displayName: user
                                                                  .displayName,
                                                              initialTabIndex: 0,
                                                              showSquad:
                                                                  canShowSquad,
                                                              showAllies:
                                                                  canShowAllies,
                                                            ),
                                                          ),
                                                        );
                                                        await _socialController
                                                            .refresh(
                                                          currentUid: currentUid,
                                                        );
                                                        _refreshSilently();
                                                      },
                                                      icon: Icons.groups_rounded,
                                                      iconColor:
                                                          const Color(0xFF00E5FF),
                                                    ),
                                                  ),
                                                ],
                                                if (canShowAllies) ...[
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      top: 10,
                                                    ),
                                                    child: Container(
                                                      height: 28,
                                                      width: 1,
                                                      color: ThemeService.border,
                                                    ),
                                                  ),
                                                  Expanded(
                                                    child: _buildStatColumn(
                                                      '$liveAlliesCount',
                                                      'allies'.tr(),
                                                      () async {
                                                        await Navigator.of(
                                                                context)
                                                            .push(
                                                          MaterialPageRoute(
                                                            builder: (_) =>
                                                                SquadAlliesScreen(
                                                              userId: user.uid,
                                                              displayName: user
                                                                  .displayName,
                                                              initialTabIndex: 1,
                                                              showSquad:
                                                                  canShowSquad,
                                                              showAllies:
                                                                  canShowAllies,
                                                            ),
                                                          ),
                                                        );
                                                        await _socialController
                                                            .refresh(
                                                          currentUid: currentUid,
                                                        );
                                                        _refreshSilently();
                                                      },
                                                      icon:
                                                          Icons.handshake_rounded,
                                                      iconColor:
                                                          const Color(0xFF00FF88),
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                    ),
                                    const SizedBox(height: 16),
                                    Row(
                                      children: [
                                        if (isMe) ...[
                                          Expanded(
                                            child: ElevatedButton.icon(
                                              style: ElevatedButton.styleFrom(
                                                backgroundColor:
                                                    const Color(0xFF1877F2),
                                                foregroundColor: Colors.white,
                                                shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                ),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  vertical: 12,
                                                  horizontal: 10,
                                                ),
                                              ),
                                              icon: const Icon(
                                                Icons.edit_rounded,
                                                size: 17,
                                              ),
                                              label: Text(
                                                'btn_edit_profile'.tr(),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 13,
                                                ),
                                              ),
                                              onPressed: () async {
                                                await Navigator.of(context)
                                                    .push(
                                                  MaterialPageRoute(
                                                    builder: (_) =>
                                                        CreateGamerIdScreen(
                                                      isEditing: true,
                                                      existingUser: user,
                                                    ),
                                                  ),
                                                );
                                                _refreshSilently();
                                              },
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: OutlinedButton.icon(
                                              style: OutlinedButton.styleFrom(
                                                backgroundColor:
                                                    const Color(0xFF1877F2)
                                                        .withOpacity(0.1),
                                                foregroundColor:
                                                    const Color(0xFF1877F2),
                                                side: BorderSide(
                                                  color: const Color(0xFF1877F2)
                                                      .withOpacity(0.55),
                                                ),
                                                shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                ),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  vertical: 12,
                                                  horizontal: 10,
                                                ),
                                              ),
                                              icon: const Icon(
                                                Icons.add_box_rounded,
                                                size: 18,
                                                color: Color(0xFF1877F2),
                                              ),
                                              label: const Text(
                                                'Add Post',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 13,
                                                ),
                                              ),
                                              onPressed: () =>
                                                  _openCreatePostAndRefresh(
                                                user,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          OutlinedButton.icon(
                                            style: OutlinedButton.styleFrom(
                                              backgroundColor:
                                                  ThemeService.cardSecondary,
                                              foregroundColor:
                                                  ThemeService.textPrimary,
                                              side: BorderSide(
                                                color: ThemeService.border,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                vertical: 12,
                                                horizontal: 12,
                                              ),
                                            ),
                                            icon: Icon(
                                              Icons.share_rounded,
                                              size: 17,
                                              color: ThemeService.textSecondary,
                                            ),
                                            label: Text(
                                              'share'.tr(),
                                              style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 13,
                                              ),
                                            ),
                                            onPressed: () =>
                                                _shareProfile(user),
                                          ),
                                        ] else ...[
                                          Expanded(
                                            child:
                                                _buildCompactProfileActionButton(
                                              label: isAllied
                                                  ? 'btn_allied'.tr()
                                                  : 'btn_add_ally'.tr(),
                                              icon: isAllied
                                                  ? Icons.how_to_reg_rounded
                                                  : Icons
                                                      .person_add_alt_1_rounded,
                                              isLoading: isToggling,
                                              backgroundColor: isAllied
                                                  ? ThemeService.cardSecondary
                                                  : const Color(0xFF1877F2),
                                              foregroundColor: isAllied
                                                  ? ThemeService.textPrimary
                                                  : Colors.white,
                                              borderColor: isAllied
                                                  ? ThemeService.border
                                                  : Colors.transparent,
                                              onTap: () => _handleToggleAlly(
                                                currentUid,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child:
                                                _buildCompactProfileActionButton(
                                              label: 'Message',
                                              icon: Icons
                                                  .chat_bubble_outline_rounded,
                                              iconColor:
                                                  const Color(0xFF1877F2),
                                              backgroundColor:
                                                  ThemeService.cardSecondary,
                                              foregroundColor:
                                                  ThemeService.textPrimary,
                                              borderColor:
                                                  const Color(0xFF1877F2)
                                                      .withOpacity(0.5),
                                              tooltip: 'Send Direct Message',
                                              onTap: () => _openDirectMessage(
                                                user,
                                                currentUid,
                                              ),
                                            ),
                                          ),
                                          if (canAllowChallenges) ...[
                                            const SizedBox(width: 6),
                                            Expanded(
                                              child:
                                                  _buildCompactProfileActionButton(
                                                label: 'Challenge',
                                                icon: Icons
                                                    .sports_kabaddi_rounded,
                                                iconColor:
                                                    const Color(0xFFFF8A00),
                                                backgroundColor:
                                                    ThemeService.cardSecondary,
                                                foregroundColor:
                                                    ThemeService.textPrimary,
                                                borderColor:
                                                    const Color(0xFFFF8A00)
                                                        .withOpacity(0.5),
                                                onTap: () =>
                                                    _handleSendPlayerChallenge(
                                                  user,
                                                  currentUid,
                                                ),
                                              ),
                                            ),
                                          ],
                                          const SizedBox(width: 6),
                                          Material(
                                            color: Colors.transparent,
                                            child: InkWell(
                                              onTap: () => _shareProfile(user),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              child: Container(
                                                width: 40,
                                                height: 42,
                                                decoration: BoxDecoration(
                                                  color: ThemeService
                                                      .cardSecondary,
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                  border: Border.all(
                                                    color: ThemeService.border,
                                                  ),
                                                ),
                                                child: Icon(
                                                  Icons.share_rounded,
                                                  size: 17,
                                                  color: ThemeService
                                                      .textSecondary,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    if (isMe &&
                                        TournamentHostService.isHostOrAdminRole(
                                            _currentUserRole)) ...[
                                      const SizedBox(height: 10),
                                      SizedBox(
                                        width: double.infinity,
                                        child: Material(
                                          color: Colors.transparent,
                                          child: InkWell(
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            onTap: () async {
                                              await Navigator.of(context).push(
                                                MaterialPageRoute(
                                                  builder: (_) =>
                                                      const MyHostedTournamentsScreen(),
                                                ),
                                              );
                                              if (mounted) {
                                                unawaited(
                                                    _refreshProfileRoles());
                                              }
                                            },
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 14,
                                                vertical: 11,
                                              ),
                                              decoration: BoxDecoration(
                                                gradient: const LinearGradient(
                                                  colors: [
                                                    Color(0xFF7C3AED),
                                                    Color(0xFFFF6B00),
                                                  ],
                                                  begin: Alignment.centerLeft,
                                                  end: Alignment.centerRight,
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                              ),
                                              child: Row(
                                                children: const [
                                                  Icon(
                                                    Icons.emoji_events_rounded,
                                                    color: Colors.white,
                                                    size: 19,
                                                  ),
                                                  SizedBox(width: 10),
                                                  Expanded(
                                                    child: Text(
                                                      'My Hosted Tournaments',
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        color: Colors.white,
                                                        fontWeight:
                                                            FontWeight.w900,
                                                        fontSize: 13.5,
                                                      ),
                                                    ),
                                                  ),
                                                  Icon(
                                                    Icons
                                                        .arrow_forward_ios_rounded,
                                                    color: Colors.white,
                                                    size: 14,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                    SliverPersistentHeader(
                      pinned: true,
                      delegate: _SliverTabBarDelegate(
                        TabBar(
                          controller: _tabController,
                          onTap: (index) {
                            if (_activeTabIndex != index) {
                              setState(() {
                                _activeTabIndex = index;
                              });
                            }
                          },
                          indicatorColor: const Color(0xFF1877F2),
                          indicatorWeight: 3,
                          labelColor: const Color(0xFF1877F2),
                          unselectedLabelColor: ThemeService.textSecondary,
                          tabs: [
                            Tab(
                              icon: const Icon(
                                Icons.grid_view_rounded,
                                size: 18,
                              ),
                              text: 'tab_posts'.tr(),
                            ),
                            Tab(
                              icon: const Icon(
                                Icons.info_outline_rounded,
                                size: 18,
                              ),
                              text: 'tab_about'.tr(),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Visibility(
                            visible: _activeTabIndex == 0,
                            maintainState: true,
                            maintainAnimation: true,
                            maintainSize: false,
                            child: PostsTab(
                              user: user,
                              isOwnProfile: isMe,
                              refreshVersion: _postsRefreshVersion,
                              shrinkWrap: true,
                              parentScrollController: _profileScrollController,
                              onAddPostTap: isMe
                                  ? () => _openCreatePostAndRefresh(user)
                                  : null,
                              onPostsCountChanged: (loadedCount) {
                                if (!mounted) return;
                                if (_livePostsCount != loadedCount ||
                                    (_cachedUser != null &&
                                        loadedCount != _cachedUser!.postsCount)) {
                                  WidgetsBinding.instance.addPostFrameCallback((_) {
                                    if (!mounted) return;
                                    setState(() {
                                      _livePostsCount = loadedCount;
                                      if (_cachedUser != null &&
                                          loadedCount != _cachedUser!.postsCount) {
                                        _cachedUser = _cachedUser!.copyWith(
                                          postsCount: loadedCount,
                                        );
                                      }
                                    });
                                  });
                                }
                              },
                            ),
                          ),
                          if (_activeTabIndex == 1)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                              child: Column(
                                children: [
                                  if (isLockedPrivate) ...[
                                    _buildPrivateProfileLockedCard(),
                                    const SizedBox(height: 12),
                                  ],

                                  // 0. Tournament & Match Summary Stats Card
                                  if (canShowMatchStats) _buildMatchStatsSummaryCard(),

                          // 1. Main Game & Claimed Rank (Public when show_main_game_rank == true)
                          if (canShowMainGameRank)
                            _buildAboutTile(
                              icon: Icons.sports_esports_rounded,
                              iconColor: const Color(0xFF1877F2),
                              title: 'main_game_label'.tr(),
                              subtitle: '$gameEmoji ${user.favoriteGame}',
                              trailing: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color:
                                      const Color(0xFFFF8A00).withOpacity(0.15),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color:
                                        const Color(0xFFFF8A00).withOpacity(0.4),
                                  ),
                                ),
                                child: Text(
                                  userRank,
                                  style: const TextStyle(
                                    color: Color(0xFFFF8A00),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ),

                          // 2. Game UID with copy confirmation feedback
                          if (canShowGameUid)
                            _buildAboutTile(
                              icon: Icons.badge_outlined,
                              iconColor: const Color(0xFF00FF88),
                              title: 'game_uid_label'.tr(),
                              subtitle: gameUidDisplay,
                              onTap: () {
                                _copyToClipboard(
                                  value: gameUidCopyValue,
                                  feedbackMessage:
                                      'Game UID copied: $gameUidCopyValue',
                                  backgroundColor: const Color(0xFF00FF88),
                                );
                              },
                              trailing: IconButton(
                                icon: Icon(
                                  Icons.copy_rounded,
                                  size: 18,
                                  color: hasValidGameUid
                                      ? const Color(0xFF00FF88)
                                      : ThemeService.textSecondary,
                                ),
                                tooltip: hasValidGameUid
                                    ? 'Copy Game UID'
                                    : 'Game UID not set',
                                onPressed: () {
                                  _copyToClipboard(
                                    value: gameUidCopyValue,
                                    feedbackMessage:
                                        'Game UID copied: $gameUidCopyValue',
                                    backgroundColor: const Color(0xFF00FF88),
                                  );
                                },
                              ),
                            ),

                          // 3. Esports Team Eligibility Status (Public when profile is unlocked)
                          if (isMe || !isLockedPrivate)
                            ValueListenableBuilder<int>(
                              valueListenable:
                                  WalletRepository.instance.gCoinsBalance,
                              builder: (context, repoCoins, _) {
                                final int liveGCoins = isMe
                                    ? (repoCoins > 0
                                        ? repoCoins
                                        : (CoinWalletService()
                                                .currentWallet
                                                ?.gCoins ??
                                            user.coins))
                                    : user.coins;

                                String esportsSubtitle;
                                if (liveGCoins >= 1000) {
                                  final trLeader = 'esports_status_leader'.tr();
                                  esportsSubtitle = (trLeader.isNotEmpty &&
                                          trLeader != 'esports_status_leader')
                                      ? trLeader
                                      : 'Leader & Member Eligible';
                                } else if (liveGCoins >= 500) {
                                  final trMember = 'esports_status_member'.tr();
                                  esportsSubtitle = (trMember.isNotEmpty &&
                                          trMember != 'esports_status_member')
                                      ? trMember
                                      : 'Team Member Eligible';
                                } else {
                                  final trIneligible =
                                      'esports_status_ineligible'.tr();
                                  esportsSubtitle = (trIneligible.isNotEmpty &&
                                          trIneligible !=
                                              'esports_status_ineligible')
                                      ? trIneligible
                                      : 'Ineligible (Min 500 G-Coins)';
                                }

                                return _buildAboutTile(
                                  icon: liveGCoins >= 1000
                                      ? Icons.verified_user_rounded
                                      : liveGCoins >= 500
                                          ? Icons.shield_outlined
                                          : Icons.warning_amber_rounded,
                                  iconColor: liveGCoins >= 1000
                                      ? const Color(0xFF00FF88)
                                      : liveGCoins >= 500
                                          ? const Color(0xFFFFB800)
                                          : const Color(0xFFFF4655),
                                  title: 'esports_team_status'.tr(),
                                  subtitle: esportsSubtitle,
                                );
                              },
                            ),

                          // 3b. My Hosted Tournaments (Only visible on own profile for tournament_host / admin)
                          if (isMe &&
                              TournamentHostService.isHostOrAdminRole(
                                  _currentUserRole))
                            _buildAboutTile(
                              icon: Icons.emoji_events_rounded,
                              iconColor: const Color(0xFF7C3AED),
                              title: 'My Hosted Tournaments',
                              subtitle:
                                  'Create tournaments, set Room ID/Pass & manage squads',
                              trailing: Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF7C3AED)
                                      .withOpacity(0.12),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Icon(
                                  Icons.arrow_forward_ios_rounded,
                                  size: 14,
                                  color: Color(0xFF7C3AED),
                                ),
                              ),
                              onTap: () async {
                                await Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        const MyHostedTournamentsScreen(),
                                  ),
                                );
                                if (mounted) {
                                  unawaited(_refreshProfileRoles());
                                }
                              },
                            ),

                          // 4. Blue Tick Verification Progress & Status (Only visible on own profile)
                          if (isMe)
                            _buildAboutTile(
                              icon: Icons.verified_rounded,
                              iconColor: const Color(0xFF1877F2),
                              title: user.hasBlueTick
                                  ? 'Blue Tick Verification (Verified ✓)'
                                  : (user.isPendingVerification
                                      ? 'Blue Tick Verification (Under Review)'
                                      : 'Blue Tick Verification'),
                              subtitle: user.hasBlueTick
                                  ? 'Official Verified Gamer Badge Active'
                                  : '50 Squads • 100 Posts • 2,000 Likes • 500 Comments • 2 Referrals',
                              trailing: Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: ThemeService.cardSecondary,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Icon(
                                  Icons.arrow_forward_ios_rounded,
                                  size: 14,
                                  color: Color(0xFF1877F2),
                                ),
                              ),
                              onTap: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => VerificationScreen(user: user),
                                  ),
                                );
                              },
                            ),

                          // 5. Squad Invite Code (Public when profile is unlocked & squad visibility enabled)
                          if (isMe || (!isLockedPrivate && canShowSquad))
                            _buildAboutTile(
                              icon: Icons.group_add_rounded,
                              iconColor: const Color(0xFF38BDF8),
                              title: 'Squad Invite Code',
                              subtitle: referralCode,
                              onTap: () {
                                _copyToClipboard(
                                  value: referralCode,
                                  feedbackMessage:
                                      'Squad Invite Code copied: $referralCode',
                                  backgroundColor: const Color(0xFF38BDF8),
                                );
                              },
                              trailing: IconButton(
                                icon: const Icon(Icons.copy_rounded, size: 18),
                                color: const Color(0xFF38BDF8),
                                tooltip: 'Copy Invite Code',
                                onPressed: () {
                                  _copyToClipboard(
                                    value: referralCode,
                                    feedbackMessage:
                                        'Squad Invite Code copied: $referralCode',
                                    backgroundColor: const Color(0xFF38BDF8),
                                  );
                                },
                              ),
                            ),

                          // 6. Member Since (Public)
                          _buildAboutTile(
                            icon: Icons.calendar_month_rounded,
                            iconColor: Colors.purpleAccent,
                            title: 'Member Since',
                            subtitle: joinedDate,
                          ),

                          // 7. Profile About Native Ad (cleanly blended near bottom above bottom banner)
                          NativeAdWidget(
                            key: ValueKey('profile_about_native_ad_${user.uid}'),
                            matchFeedCardStyle: false,
                            margin: const EdgeInsets.only(top: 12, bottom: 4),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
},
);
  }

  Widget _buildPersonalTournamentRewardCard(String rawUserId) {
    final String cleanUid = rawUserId.trim();
    if (cleanUid.isEmpty) return const SizedBox.shrink();
    final String cleanUidLower = cleanUid.toLowerCase();
    final String cleanUuidLower =
        SupabaseService.toUuid(cleanUid).toLowerCase();

    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: SupabaseService.getRealtimeRewardClaims(),
      initialData: SupabaseService.cachedRewardClaims,
      builder: (context, claimsSnap) {
        final Map<String, Map<String, dynamic>> mergedByKey = {};
        void mergeClaim(Map<String, dynamic> c) {
          final String id = (c['id'] ?? '').toString().trim();
          final String code = (c['claim_code'] ?? '').toString().trim();
          final String uid = (c['user_id'] ?? '').toString().trim();
          final String wk = (c['week_key'] ?? '').toString().trim();
          final String gm = (c['game_name'] ?? '').toString().trim();
          final String key = id.isNotEmpty
              ? 'id:$id'
              : (code.isNotEmpty ? 'code:$code' : 'u:$uid|w:$wk|g:$gm');
          mergedByKey[key] = c;
        }

        for (final c in SupabaseService.cachedRewardClaims) {
          mergeClaim(c);
        }
        for (final c in (claimsSnap.data ?? const <Map<String, dynamic>>[])) {
          mergeClaim(c);
        }
        final List<Map<String, dynamic>> allClaims =
            mergedByKey.values.toList();

        final List<Map<String, dynamic>> myClaimedRewards = [];
        final List<Map<String, dynamic>> myUnclaimedRewards = [];
        final Set<String> redeemedBaseWeekKeys = <String>{};
        final Set<String> seenUnclaimedBaseKeys = <String>{};

        for (final c in allClaims) {
          if (TeamService.isWinProofSubmissionRow(c)) {
            continue;
          }
          final String cWeek = (c['week_key'] ?? '').toString().trim();
          final String baseW = TeamService.normalizeBaseTournamentWeekKey(cWeek);
          if (SupabaseService.isRewardClaimDeletedInSession(c)) {
            if (baseW.isNotEmpty) redeemedBaseWeekKeys.add(baseW.toLowerCase());
            if (cWeek.isNotEmpty) redeemedBaseWeekKeys.add(cWeek.toLowerCase());
            continue;
          }
          final String cUid = (c['user_id'] ?? '').toString().trim();
          final bool isMine = cUid == cleanUid ||
              cUid.toLowerCase() == cleanUidLower ||
              (cUid.isNotEmpty &&
                  SupabaseService.toUuid(cUid).toLowerCase() ==
                      cleanUuidLower);
          if (!isMine) continue;
          final String status =
              (c['status'] ?? '').toString().trim().toLowerCase();
          if (status == 'rejected' || status == 'deleted') {
            if (baseW.isNotEmpty) redeemedBaseWeekKeys.add(baseW.toLowerCase());
            if (cWeek.isNotEmpty) redeemedBaseWeekKeys.add(cWeek.toLowerCase());
            continue;
          }
          if (TeamService.isRedeemedOrSubmittedClaim(c)) {
            myClaimedRewards.add(c);
            if (baseW.isNotEmpty) redeemedBaseWeekKeys.add(baseW.toLowerCase());
            if (cWeek.isNotEmpty) redeemedBaseWeekKeys.add(cWeek.toLowerCase());
          }
        }

        for (final c in allClaims) {
          if (TeamService.isWinProofSubmissionRow(c)) {
            continue;
          }
          if (SupabaseService.isRewardClaimDeletedInSession(c)) {
            continue;
          }
          final String cUid = (c['user_id'] ?? '').toString().trim();
          final bool isMine = cUid == cleanUid ||
              cUid.toLowerCase() == cleanUidLower ||
              (cUid.isNotEmpty &&
                  SupabaseService.toUuid(cUid).toLowerCase() ==
                      cleanUuidLower);
          if (!isMine) continue;
          if (TeamService.isUnclaimedRewardClaim(c)) {
            final String cWeek = (c['week_key'] ?? '').toString().trim();
            final String baseW = TeamService.normalizeBaseTournamentWeekKey(cWeek);
            final String baseLower = baseW.toLowerCase();
            if (baseLower.contains('_w')) continue;
            final bool isTournClaim = baseLower.startsWith('tourn_');
            // Strictly allow Redeem ONLY for admin-enabled Reward Tournaments with uploaded Win Proof.
            // Normal / free daily tournaments and non-tournament rows NEVER unlock Redeem.
            if (!isTournClaim) continue;
            final bool? isRewardEnabled =
                TeamService.isCachedTournamentWeeklyReward(baseW);
            final bool? hasProofApproved =
                TeamService.isCachedTournamentProofApproved(
              baseW,
              allClaims: allClaims,
            );
            if (isRewardEnabled != true || hasProofApproved != true) {
              continue;
            }
            final String resolvedNormGame =
                TeamService.resolveClaimOrTournamentGame(
              c,
              userTeams: TeamService().getCachedUserTeams(cleanUid),
              fallback: (c['game_name'] ?? 'Free Fire').toString(),
            );
            final String gName = TeamService.normalizeGameKey(
              (c['game_name'] ?? resolvedNormGame).toString(),
            );
            final bool locked = SupabaseService.isTournamentClaimLockedForUser(
              userId: cleanUid,
              weekKey: baseW,
              gameName: gName,
            );
            if (!locked &&
                !redeemedBaseWeekKeys.contains(baseLower) &&
                !redeemedBaseWeekKeys.contains(cWeek.toLowerCase()) &&
                !seenUnclaimedBaseKeys.contains(baseLower)) {
              seenUnclaimedBaseKeys.add(baseLower);
              myUnclaimedRewards.add(c);
            }
          }
        }

        myClaimedRewards.sort((a, b) {
          final String aCreated = (a['created_at'] ?? '').toString();
          final String bCreated = (b['created_at'] ?? '').toString();
          return bCreated.compareTo(aCreated);
        });

        final bool isDark = ThemeService.isDarkMode;
        final bool canRedeemReward = myUnclaimedRewards.isNotEmpty;
        if (!canRedeemReward) {
          return const SizedBox.shrink();
        }
        final Map<String, dynamic>? primaryUnclaimed =
            canRedeemReward ? myUnclaimedRewards.first : null;
        final String primaryUnclaimedNormGame = primaryUnclaimed != null
            ? TeamService.resolveClaimOrTournamentGame(
                primaryUnclaimed,
                userTeams: TeamService().getCachedUserTeams(cleanUid),
                fallback:
                    (primaryUnclaimed['game_name'] ?? 'Free Fire').toString(),
              )
            : 'free_fire';
        final String primaryUnclaimedGameLabel =
            TeamService.displayGameLabel(primaryUnclaimedNormGame);

        Future<void> openRedeemForClaim(Map<String, dynamic> unclaimed) async {
          final String cWeek = (unclaimed['week_key'] ?? '').toString().trim();
          final bool isTourn = cWeek.toLowerCase().startsWith('tourn_');
          final String normGame = TeamService.resolveClaimOrTournamentGame(
            unclaimed,
            userTeams: TeamService().getCachedUserTeams(cleanUid),
            fallback: (unclaimed['game_name'] ?? 'Free Fire').toString(),
          );
          final String gLabel = TeamService.displayGameLabel(normGame);
          final List<TeamModel> cachedTeams =
              TeamService().getCachedUserTeams(cleanUid) ??
                  await TeamService().getUserTeams(cleanUid);
          TeamModel? matchingTeam;
          final String cTeamId = (unclaimed['team_id'] ?? '').toString().trim();
          for (final t in cachedTeams) {
            if (cTeamId.isNotEmpty &&
                (t.id.trim().toLowerCase() == cTeamId.toLowerCase() ||
                    SupabaseService.toUuid(t.id).toLowerCase() ==
                        SupabaseService.toUuid(cTeamId).toLowerCase())) {
              matchingTeam = t;
              break;
            }
            if (TeamService.isSameNormalizedGame(t.game, normGame)) {
              matchingTeam ??= t;
            }
          }
          if (!mounted) return;
          if (matchingTeam != null) {
            await CoinWalletScreen.openWinnerTeamMemberClaimDialog(
              context: context,
              activeTeam: matchingTeam,
              userId: cleanUid,
              specificUnclaimedClaim: unclaimed,
              isTournamentReward: isTourn,
              tournamentWeekKey: cWeek,
              requestedGame: gLabel,
              onClaimSubmitted: () {
                if (mounted) setState(() {});
              },
            );
          } else {
            await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => CoinWalletScreen(
                  initialPage: 1,
                  userId: cleanUid,
                  initialGameTab: gLabel,
                  initialTournamentGameTab: gLabel,
                ),
              ),
            );
            if (mounted) setState(() {});
          }
        }

        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: canRedeemReward
                  ? (isDark
                      ? const Color(0xFF00FF88).withOpacity(0.10)
                      : const Color(0xFFECFDF5))
                  : ThemeService.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: canRedeemReward
                    ? const Color(0xFF00FF88).withOpacity(0.65)
                    : ThemeService.border,
                width: canRedeemReward ? 1.4 : 1.0,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: (canRedeemReward
                                ? const Color(0xFFFFD700)
                                : ThemeService.textSecondary)
                            .withOpacity(0.16),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: (canRedeemReward
                                  ? const Color(0xFFFFD700)
                                  : ThemeService.border)
                              .withOpacity(0.6),
                        ),
                      ),
                      child: Icon(
                        canRedeemReward
                            ? Icons.card_giftcard_rounded
                            : Icons.lock_outline_rounded,
                        color: canRedeemReward
                            ? const Color(0xFFFFD700)
                            : ThemeService.textSecondary,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '🎁 Tournament Reward Claim',
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontWeight: FontWeight.w900,
                              fontSize: 13.5,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            canRedeemReward
                                ? 'Win Proof verified for Reward Tournament! Redeem your $primaryUnclaimedGameLabel share now.'
                                : (myClaimedRewards.isNotEmpty
                                    ? '${myClaimedRewards.length} Claimed Reward${myClaimedRewards.length == 1 ? "" : "s"} • Locked until next Reward Tournament win & proof'
                                    : 'Locked by default • Unlocks after uploading Win Proof on an admin-enabled Reward Tournament'),
                            style: TextStyle(
                              color: canRedeemReward
                                  ? (isDark
                                      ? const Color(0xFF00FF88)
                                      : const Color(0xFF047857))
                                  : ThemeService.textSecondary,
                              fontWeight: FontWeight.w700,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: (canRedeemReward
                                ? const Color(0xFF00FF88)
                                : ThemeService.textSecondary)
                            .withOpacity(0.14),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: (canRedeemReward
                                  ? const Color(0xFF00FF88)
                                  : ThemeService.border)
                              .withOpacity(0.55),
                        ),
                      ),
                      child: Text(
                        canRedeemReward
                            ? '${myUnclaimedRewards.length} Unlocked'
                            : (myClaimedRewards.isNotEmpty
                                ? '${myClaimedRewards.length} Claimed'
                                : 'Locked'),
                        style: TextStyle(
                          color: canRedeemReward
                              ? (isDark
                                  ? const Color(0xFF00FF88)
                                  : const Color(0xFF047857))
                              : ThemeService.textSecondary,
                          fontWeight: FontWeight.w900,
                          fontSize: 10.2,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                // Primary Redeem / Claim Reward Button:
                // Blurred & disabled by default, for Regular/Daily matches, before Win Proof upload,
                // and after claiming; automatically unblurred & enabled ONLY when Win Proof is uploaded
                // for an admin-enabled Reward Tournament.
                IgnorePointer(
                  ignoring: !canRedeemReward,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(
                        sigmaX: canRedeemReward ? 0.0 : 2.2,
                        sigmaY: canRedeemReward ? 0.0 : 2.2,
                      ),
                      child: Opacity(
                        opacity: canRedeemReward ? 1.0 : 0.50,
                        child: SizedBox(
                          width: double.infinity,
                          height: 42,
                          child: ElevatedButton.icon(
                            onPressed: canRedeemReward && primaryUnclaimed != null
                                ? () => openRedeemForClaim(primaryUnclaimed)
                                : null,
                            icon: Icon(
                              canRedeemReward
                                  ? Icons.redeem_rounded
                                  : Icons.lock_rounded,
                              size: 17,
                              color: canRedeemReward
                                  ? Colors.black
                                  : ThemeService.textSecondary,
                            ),
                            label: Text(
                              canRedeemReward
                                  ? (myUnclaimedRewards.length > 1
                                      ? 'Redeem / Claim Reward (${myUnclaimedRewards.length} Ready)'
                                      : 'Redeem / Claim Reward')
                                  : 'Redeem / Claim Reward',
                              style: TextStyle(
                                color: canRedeemReward
                                    ? Colors.black
                                    : ThemeService.textSecondary,
                                fontWeight: FontWeight.w900,
                                fontSize: 12.5,
                              ),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: canRedeemReward
                                  ? const Color(0xFF00FF88)
                                  : ThemeService.cardSecondary,
                              disabledBackgroundColor:
                                  ThemeService.cardSecondary,
                              foregroundColor: Colors.black,
                              disabledForegroundColor:
                                  ThemeService.textSecondary,
                              elevation: canRedeemReward ? 2 : 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                                side: BorderSide(
                                  color: canRedeemReward
                                      ? const Color(0xFF00FF88)
                                      : ThemeService.border,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (myClaimedRewards.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(9),
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => CoinWalletScreen(
                              initialPage: 1,
                              userId: cleanUid,
                            ),
                          ),
                        );
                      },
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.white.withOpacity(0.04)
                              : ThemeService.cardSecondary,
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: ThemeService.border,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.receipt_long_rounded,
                              size: 15,
                              color: isDark
                                  ? const Color(0xFF00FF88)
                                  : const Color(0xFF047857),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                'View Delivered & Claimed Rewards (${myClaimedRewards.length}) in Wallet',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 11.2,
                                ),
                              ),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 18,
                              color: ThemeService.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SliverTabBarDelegate extends SliverPersistentHeaderDelegate {
  final TabBar tabBar;
  _SliverTabBarDelegate(this.tabBar);

  @override
  double get minExtent => tabBar.preferredSize.height;

  @override
  double get maxExtent => tabBar.preferredSize.height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return Container(color: ThemeService.card, child: tabBar);
  }

  @override
  bool shouldRebuild(covariant _SliverTabBarDelegate oldDelegate) => true;
}
