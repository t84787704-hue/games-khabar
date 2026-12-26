// ===============================================================================
// File: lib/screens/gamer_main_navigation_screen.dart
// Clean Navigation Screen with Theme & Language Sync + Daily Streak Popup + 10-Min Active Stay Tracker
// ===============================================================================

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import '../config/unity_ads_config.dart';
import '../constants/gamer_theme.dart';
import '../models/live_stream_model.dart';
import '../services/direct_message_service.dart';
import '../services/live_stream_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/notification_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import '../services/language_service.dart';
import '../services/streak_service.dart';
import '../services/app_stay_timer_service.dart';
import '../services/unity_ads_service.dart';
import '../widgets/admob_banner_bar.dart';
import '../widgets/daily_streak_dialog.dart';
import '../widgets/network_status_banner.dart';
import '../utils/admin_security.dart';
import 'gamer_feed_screen.dart';
import 'tournaments_screen.dart'; // 👈 یہ امپورٹ رہنے دیں، شاید کہیں اور استعمال ہو رہا ہو
import 'teams_screen.dart';
import 'gamer_messages_screen.dart';
import 'gamer_profile_screen.dart';
import 'create_gamer_id_screen.dart';
import 'admin/gamer_admin_dashboard_screen.dart';
import 'games_screen.dart'; 

class GamerMainNavigationScreen extends StatefulWidget {
  static const int tabFeed = 0;
  static const int tabGames = 1;
  static const int tabTeams = 2;
  static const int tabMessages = 3;
  static const int tabProfile = 4;
  static const int tabAdmin = 5;

  /// Allows NotificationService or deep links to switch the active bottom tab cleanly.
  static final ValueNotifier<int?> requestedTabNotifier =
      ValueNotifier<int?>(null);

  static void switchToTab(int index) {
    requestedTabNotifier.value = index;
  }

  static void switchToMessagesTab({bool preferGroups = false}) {
    GamerMessagesScreen.selectSection(preferGroups ? 'groups' : 'direct');
    requestedTabNotifier.value = tabMessages;
  }

  final int initialIndex;

  const GamerMainNavigationScreen({super.key, this.initialIndex = 0});

  @override
  State<GamerMainNavigationScreen> createState() =>
      _GamerMainNavigationScreenState();
}

class _GamerMainNavigationScreenState extends State<GamerMainNavigationScreen>
    with WidgetsBindingObserver {
  static const Duration _bannerSwitchDebounce = Duration(milliseconds: 350);
  static const Duration _perTabBannerCooldown = Duration(seconds: 15);

  late int _currentIndex;
  late int _activeBannerTabIndex;
  final Map<int, int> _tabBannerEpoch = <int, int>{};
  final Map<int, DateTime> _tabLastBannerRequestAt = <int, DateTime>{};
  Timer? _bannerSwitchDebounceTimer;

  bool _isAdmin = false;
  StreamSubscription? _adminSub;
  Timer? _unreadMessagesPollTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NotificationService().setAppForegroundState(true);
    unawaited(NotificationService().ensureFcmTokenSynced(force: true));
    unawaited(DirectMessageService().updateUserPresence(force: true));
    final pendingTab = GamerMainNavigationScreen.requestedTabNotifier.value;
    if (pendingTab != null && pendingTab >= 0 && pendingTab <= 5) {
      _currentIndex = pendingTab;
      GamerMainNavigationScreen.requestedTabNotifier.value = null;
    } else {
      _currentIndex = widget.initialIndex;
    }
    _activeBannerTabIndex = _currentIndex;
    _tabBannerEpoch[_currentIndex] = 1;
    _tabLastBannerRequestAt[_currentIndex] = DateTime.now();
    GamerMainNavigationScreen.requestedTabNotifier
        .addListener(_onRequestedTabChanged);
    _checkUsernameSetup();
    _checkAdminStatus();
    _checkDailyLoginStreak();
    _initActiveStayTracker();
    _initUnreadMessagesWatcher();
    LiveStreamService().ensureRealtimeSubscriptionStarted();
    unawaited(LiveStreamService().fetchActiveLiveStreams());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        NotificationService().markMainShellReady(true);
      }
    });
  }

  void _onRequestedTabChanged() {
    final requested = GamerMainNavigationScreen.requestedTabNotifier.value;
    if (requested == null) return;
    GamerMainNavigationScreen.requestedTabNotifier.value = null;
    if (!mounted) return;
    final maxIdx = _isAdmin ? 5 : 4;
    final safeIndex = requested.clamp(0, maxIdx);
    _onTabTapped(safeIndex);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      NotificationService().setAppForegroundState(true);
      unawaited(DirectMessageService().updateUserPresence(force: true));
      DirectMessageService().refreshUnreadCount(null, true);
      LiveStreamService().ensureRealtimeSubscriptionStarted();
      unawaited(LiveStreamService().fetchActiveLiveStreams());
      if (_currentIndex == GamerMainNavigationScreen.tabMessages) {
        DirectMessageService.requestConversationsRefresh();
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      NotificationService().setAppForegroundState(false);
      unawaited(DirectMessageService().setUserOffline());
    }
  }

  void _initUnreadMessagesWatcher() {
    DirectMessageService().refreshUnreadCount();
    _unreadMessagesPollTimer?.cancel();
    _unreadMessagesPollTimer = Timer.periodic(
      const Duration(seconds: 45),
      (_) {
        if (mounted) {
          unawaited(DirectMessageService().updateUserPresence());
          DirectMessageService().refreshUnreadCount();
          LiveStreamService().ensureRealtimeSubscriptionStarted();
          unawaited(LiveStreamService().fetchActiveLiveStreams());
        }
      },
    );
  }

  void _initActiveStayTracker() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        AppStayTimerService().init(context);
      }
    });
  }

  void _checkDailyLoginStreak() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await Future.delayed(const Duration(milliseconds: 1500));
      if (!mounted) return;

      try {
        final result = await StreakService().checkAndClaimDailyStreak();
        if (result != null && !result.isClaimedToday && mounted) {
          showDialog(
            context: context,
            barrierDismissible: false,
            builder: (_) => DailyStreakDialog(result: result),
          );
        }
      } catch (e) {
        debugPrint('[GamerMainNavigationScreen] Streak check error: $e');
      }
    });
  }

  void _checkAdminStatus() async {
    final activeUid = GamerAuthService().currentUser?.id ??
        SupabaseService.client.auth.currentUser?.id;
    final email = GamerAuthService().currentUser?.email ??
        SupabaseService.client.auth.currentUser?.email;

    if (email != null && isEmailAdmin(email)) {
      if (mounted && !_isAdmin) {
        setState(() => _isAdmin = true);
      }
      unawaited(saveCachedIsAdmin(activeUid, true));
    } else {
      // Immediately hydrate last-known admin flag so the Admin tab never vanishes on slow startup
      final cachedAdmin = await loadCachedIsAdmin(activeUid);
      if (cachedAdmin == true && mounted && !_isAdmin) {
        setState(() => _isAdmin = true);
      }
    }

    for (int attempt = 0; attempt < 3; attempt++) {
      if (!mounted) return;

      final isAdmin = await checkIsAdmin();
      if (isAdmin) {
        if (mounted && !_isAdmin) {
          setState(() => _isAdmin = true);
        }
        break;
      }

      if (attempt < 2) {
        await Future.delayed(const Duration(milliseconds: 600));
      }
    }

    _adminSub?.cancel();
    try {
      _adminSub = watchIsAdmin().listen(
        (adminState) {
          if (mounted && adminState != _isAdmin) {
            setState(() {
              _isAdmin = adminState;
              if (!_isAdmin && _currentIndex > 4) {
                _currentIndex = 0;
              }
            });
          }
        },
        onError: (e) {
          debugPrint('[GamerMainNavigationScreen] watchIsAdmin stream error: $e');
        },
      );
    } catch (_) {}
  }

  @override
  void dispose() {
    unawaited(DirectMessageService().setUserOffline());
    NotificationService().markMainShellReady(false);
    GamerMainNavigationScreen.requestedTabNotifier
        .removeListener(_onRequestedTabChanged);
    WidgetsBinding.instance.removeObserver(this);
    _bannerSwitchDebounceTimer?.cancel();
    _adminSub?.cancel();
    _unreadMessagesPollTimer?.cancel();
    super.dispose();
  }

  void _checkUsernameSetup() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      var gamer = GamerAuthService().currentGamer;
      if (gamer == null || gamer.username.trim().isEmpty) {
        final authUser = SupabaseService.client.auth.currentUser;
        if (authUser != null) {
          gamer = await GamerAuthService().refreshCurrentGamer();
        }
      }
      if (mounted &&
          !GamerAuthService().profileLoadErrorNotifier.value &&
          gamer != null &&
          gamer.username.trim().isEmpty) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const CreateGamerIdScreen()),
        );
      }
    });
  }

  final Set<int> _visitedTabs = {0};

  @override
  Widget build(BuildContext context) {
    _visitedTabs.add(_currentIndex);
    // 👇 یہاں سے TournamentsScreen ہٹا دیا گیا ہے
    final screens = <Widget>[
      _visitedTabs.contains(0) ? const GamerFeedScreen() : const SizedBox.shrink(),
      _visitedTabs.contains(1) ? const GamesScreen() : const SizedBox.shrink(),
      _visitedTabs.contains(2) ? const TeamsScreen() : const SizedBox.shrink(),
      _visitedTabs.contains(3) ? const GamerMessagesScreen() : const SizedBox.shrink(),
      _visitedTabs.contains(4) ? const GamerProfileScreen() : const SizedBox.shrink(),
      if (_isAdmin)
        _visitedTabs.contains(5)
            ? const GamerAdminDashboardScreen()
            : const SizedBox.shrink(),
    ];

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, themeMode, _) {
        final isDark = themeMode == ThemeMode.dark;

        return ValueListenableBuilder<String>(
          valueListenable: LanguageService.currentLanguage,
          builder: (context, langCode, _) {
            return Scaffold(
              backgroundColor: ThemeService.bg,
              extendBody: false,
              extendBodyBehindAppBar: false,
              body: SafeArea(
                top: true,
                child: Column(
                  children: [
                    NetworkStatusBanner(
                      onRetry: () {
                        unawaited(GamerAuthService().refreshCurrentGamer());
                        DirectMessageService().refreshUnreadCount(null, true);
                        DirectMessageService.requestConversationsRefresh();
                        unawaited(LiveStreamService().fetchActiveLiveStreams());
                      },
                    ),
                    Expanded(
                      child: IndexedStack(
                        index: _currentIndex.clamp(0, screens.length - 1),
                        children: screens,
                      ),
                    ),
                  ],
                ),
              ),
              bottomNavigationBar: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AdMobBannerBar(
                    key: ValueKey<String>(
                      '${_bannerSlotNameForTab(_activeBannerTabIndex)}_epoch_${_tabBannerEpoch[_activeBannerTabIndex] ?? 1}',
                    ),
                    slotName: _bannerSlotNameForTab(_activeBannerTabIndex),
                  ),
                  Container(
                    decoration: BoxDecoration(
                      color: ThemeService.bottomNavBg,
                      border: Border(
                        top: BorderSide(color: ThemeService.bottomNavBorder, width: 1),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: isDark ? Colors.black.withOpacity(0.35) : Colors.black.withOpacity(0.06),
                          blurRadius: 8,
                          offset: const Offset(0, -2),
                        ),
                      ],
                    ),
                    child: SafeArea(
                      top: false,
                      child: SizedBox(
                        height: 62,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                        _buildNavItem(
                          index: 0,
                          icon: Icons.home_rounded,
                          label: 'Feed',
                          isSelected: _currentIndex == 0,
                          isDark: isDark,
                        ),
                        _buildNavItem(
                          index: 1,
                          icon: Icons.sports_esports_rounded,
                          label: 'Games',
                          isSelected: _currentIndex == 1,
                          isDark: isDark,
                        ),
                        // 👇 Tournaments والا بٹن یہاں سے ہٹا دیا گیا ہے
                        ValueListenableBuilder<List<LiveStreamModel>>(
                          valueListenable:
                              LiveStreamService().activeStreamsNotifier,
                          builder: (context, streams, _) {
                            final bool hasActiveLive = LiveStreamService()
                                .sanitizeAndDeduplicateLiveStreams(streams)
                                .isNotEmpty;
                            return _buildNavItem(
                              index: 2, // پہلے 3 تھا، اب 2
                              icon: Icons.shield_rounded,
                              label: 'Teams',
                              isSelected: _currentIndex == 2,
                              isDark: isDark,
                              showLiveDot: hasActiveLive,
                            );
                          },
                        ),
                        ValueListenableBuilder<int>(
                          valueListenable:
                              DirectMessageService.unreadCountNotifier,
                          builder: (context, unreadCount, _) {
                            return _buildNavItem(
                              index: 3, // پہلے 4 تھا، اب 3
                              icon: Icons.chat_bubble_rounded,
                              label: 'Messages',
                              isSelected: _currentIndex == 3,
                              isDark: isDark,
                              unreadCount: unreadCount,
                            );
                          },
                        ),
                        _buildNavItem(
                          index: 4, // پہلے 5 تھا، اب 4
                          icon: Icons.person_rounded,
                          label: 'Profile',
                          isSelected: _currentIndex == 4,
                          isDark: isDark,
                        ),
                        if (_isAdmin)
                          _buildNavItem(
                            index: 5, // پہلے 6 تھا، اب 5
                            icon: Icons.admin_panel_settings_rounded,
                            label: 'Admin',
                            isSelected: _currentIndex == 5,
                            activeColor: const Color(0xFF1877F2),
                            isDark: isDark,
                          ),
                      ],
                    ),
                  ),
                ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  String _bannerSlotNameForTab(int index) {
    switch (index) {
      case GamerMainNavigationScreen.tabFeed:
        return 'bottom_banner_tab_feed';
      case GamerMainNavigationScreen.tabGames:
        return 'bottom_banner_tab_games';
      case GamerMainNavigationScreen.tabTeams:
        return 'bottom_banner_tab_teams';
      case GamerMainNavigationScreen.tabMessages:
        return 'bottom_banner_tab_messages';
      case GamerMainNavigationScreen.tabProfile:
        return 'bottom_banner_tab_profile';
      case GamerMainNavigationScreen.tabAdmin:
        return 'bottom_banner_tab_admin';
      default:
        return 'bottom_banner_tab_$index';
    }
  }

  void _scheduleBannerSwitchForTab(int targetIndex) {
    _bannerSwitchDebounceTimer?.cancel();
    _bannerSwitchDebounceTimer = Timer(_bannerSwitchDebounce, () {
      if (!mounted || _currentIndex != targetIndex) return;
      if (_activeBannerTabIndex == targetIndex) return;

      final DateTime now = DateTime.now();
      final DateTime? lastRequestAt = _tabLastBannerRequestAt[targetIndex];
      if (lastRequestAt != null &&
          now.difference(lastRequestAt) < _perTabBannerCooldown) {
        return;
      }

      // Avoid tearing down an active banner during a NO_FILL cooldown when the
      // warm preload pool is empty; attach immediately if a preloaded banner is ready.
      if (UnityAdsConfig.isSupportedPlatform &&
          UnityAdsService.instance.isBannerInNoFillCooldown() &&
          !UnityAdsService.instance.hasPreloadedBanner()) {
        return;
      }

      setState(() {
        _activeBannerTabIndex = targetIndex;
        _tabBannerEpoch[targetIndex] = (_tabBannerEpoch[targetIndex] ?? 0) + 1;
        _tabLastBannerRequestAt[targetIndex] = now;
      });

      // Keep the native BP_Banner_Android preload pool warm for upcoming tabs.
      if (UnityAdsConfig.isSupportedPlatform &&
          UnityAdsService.instance.isInitialized &&
          !UnityAdsService.instance.isBannerInNoFillCooldown()) {
        unawaited(UnityAdsService.instance.preloadBanner());
      }
    });
  }

  void _onTabTapped(int index) {
    final bool tabChanged = _currentIndex != index;
    if (tabChanged) {
      setState(() => _currentIndex = index);
      _scheduleBannerSwitchForTab(index);
    }
    unawaited(DirectMessageService().updateUserPresence());
    if (index == 2) {
      final liveService = LiveStreamService();
      liveService.ensureRealtimeSubscriptionStarted();
      unawaited(liveService.fetchActiveLiveStreams());
    } else if (index == 3) {
      DirectMessageService().refreshUnreadCount(null, true);
      DirectMessageService.requestConversationsRefresh();
    }
  }

  Widget _buildNavItem({
    required int index,
    required IconData icon,
    required String label,
    required bool isSelected,
    required bool isDark,
    Color activeColor = const Color(0xFF1877F2),
    int unreadCount = 0,
    bool showLiveDot = false,
  }) {
    final unselectedColor = isDark ? const Color(0xFF94A3B8) : const Color(0xFF65676B);
    final badgeText = unreadCount > 99 ? '99+' : '$unreadCount';

    return InkWell(
      onTap: () => _onTabTapped(index),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  icon,
                  size: 21,
                  color: isSelected ? activeColor : unselectedColor,
                ),
                if (showLiveDot && unreadCount == 0)
                  Positioned(
                    top: -3,
                    right: -4,
                    child: Container(
                      width: 9.5,
                      height: 9.5,
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF2D55),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: ThemeService.bottomNavBg,
                          width: 1.5,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFFFF2D55).withOpacity(0.6),
                            blurRadius: 4,
                          ),
                        ],
                      ),
                    ),
                  ),
                if (unreadCount > 0)
                  Positioned(
                    top: -6,
                    right: unreadCount > 9 ? -11 : -8,
                    child: Container(
                      constraints: const BoxConstraints(
                        minWidth: 16,
                        minHeight: 16,
                      ),
                      padding: EdgeInsets.symmetric(
                        horizontal: unreadCount > 9 ? 4.5 : 3.5,
                        vertical: 1.5,
                      ),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF4655),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: ThemeService.bottomNavBg,
                          width: 1.5,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFFFF4655).withOpacity(0.5),
                            blurRadius: 4,
                          ),
                        ],
                      ),
                      child: Text(
                        badgeText,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w900,
                          height: 1.0,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(
                color: isSelected ? activeColor : unselectedColor,
                fontSize: 9.5,
                fontWeight: isSelected ? FontWeight.w800 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}