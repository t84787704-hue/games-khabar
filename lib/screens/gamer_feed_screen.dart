// ═══════════════════════════════════════════════════════════════════════════════
// GAMER FEED SCREEN — With Cloudflare R2 Image Upload, Feed View & Live Banner
// File: lib/screens/gamer_feed_screen.dart
// ═══════════════════════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../data/fallback_images.dart';
import '../services/app_share_service.dart';
import '../services/feed_reaction_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/gamer_social_service.dart';
import '../services/image_compression_service.dart';
import '../services/language_service.dart';
import '../services/network_resilience_service.dart';
import '../services/news_image_resolver.dart';
import '../services/notification_service.dart';
import '../services/profile_service.dart';
import '../services/r2_storage_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import '../services/translation_service.dart';
import '../widgets/blue_tick_badge.dart';
import '../widgets/feed_engagement_widgets.dart';
import '../widgets/gamer_avatar.dart';
import '../widgets/native_ad_widget.dart';
import '../widgets/urdu_news_content.dart';
import 'gamer_profile_screen.dart';
import 'news_detail_screen.dart';
import 'notifications_screen.dart';
import 'user_search_screen.dart';

class GamerFeedScreen extends StatefulWidget {
  const GamerFeedScreen({super.key});

  /// Fires whenever Admin Banner Control toggles or publishes `home_banner` so
  /// any mounted Feed screen immediately hides/refreshes the announcement banner.
  static final ValueNotifier<int> announcementRevisionNotifier =
      ValueNotifier<int>(0);

  /// Strictly checks whether a Feed Announcement Banner row is active and has content.
  static bool isAnnouncementActive(Map<String, dynamic>? data) {
    if (data == null || data.isEmpty) return false;
    final rawActive = data['is_active'];
    final bool activeFlag = rawActive == true ||
        rawActive == 1 ||
        rawActive?.toString().trim().toLowerCase() == 'true';
    if (!activeFlag) return false;
    final title = (data['title'] ?? '').toString().trim();
    final message = (data['message'] ?? '').toString().trim();
    return title.isNotEmpty || message.isNotEmpty;
  }

  /// Synchronizes Admin Banner Control changes immediately into memory cache,
  /// SharedPreferences disk cache, and all mounted Feed screens.
  static Future<void> syncAnnouncementFromAdmin(
    Map<String, dynamic>? banner,
  ) async {
    final active = isAnnouncementActive(banner);
    _GamerFeedScreenState._cachedAnnouncement =
        active ? Map<String, dynamic>.from(banner!) : null;
    _GamerFeedScreenState._lastAnnouncementFetch = DateTime.now();
    try {
      final prefs = await SharedPreferences.getInstance();
      if (active) {
        await prefs.setString(
          _GamerFeedScreenState._announcementCachePrefsKey,
          jsonEncode(banner),
        );
      } else {
        await prefs.remove(_GamerFeedScreenState._announcementCachePrefsKey);
      }
    } catch (_) {}
    announcementRevisionNotifier.value++;
  }

  @override
  State<GamerFeedScreen> createState() => _GamerFeedScreenState();
}

class _GamerFeedScreenState extends State<GamerFeedScreen> {
  static const String _feedCachePrefsKey = 'cached_feed_posts_v3';
  static const String _announcementCachePrefsKey = 'cached_feed_announcement_v1';
  RealtimeChannel? _announcementChannel;

  List<Map<String, dynamic>> posts = [];
  Map<String, Map<String, dynamic>> userProfiles = {};
  Set<String> likedPostIds = {};
  Set<String> repostedPostIds = {};
  bool isLoading = true;
  String currentUserId = '';
  String currentUsername = 'user_gamer'.tr();
  String currentAvatarUrl = '';

  static List<Map<String, dynamic>>? _globalCachedFeed;
  static DateTime? _globalFeedCacheTime;

  static const int _feedPageSize = 12;
  static const int _postsDbBatchSize = 12;
  int _visibleFeedCount = 12;
  int _postsDbPage = 0;
  bool _hasMoreDbPosts = true;
  bool _isLoadingMoreFeed = false;
  final ScrollController _feedScrollController = ScrollController();

  Map<String, dynamic>? _announcement;
  Timer? _timeAgoRefreshTimer;
  Timer? _thirtyMinAutoFeedTimer;

  static bool _suppressNextFeedRefresh = false;
  static bool _postColumnsProbeFailed = false;
  static bool _hasRepostsTable = true;
  static Map<String, dynamic>? _cachedAnnouncement;
  static DateTime? _lastAnnouncementFetch;
  static bool _announcementColumnsProbeFailed = false;

  static final RegExp _uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  Map<String, dynamic> _sanitizeCommunityPostMap(Map<String, dynamic> raw) {
    final map = Map<String, dynamic>.from(raw);
    final bool isSteamNews = map['is_steam_news'] == true ||
        map['user_id']?.toString() == 'system_steam';
    if (isSteamNews) return map;

    String? cleanUrl(dynamic val) {
      if (val == null) return null;
      final s = val.toString().trim();
      if (s.isEmpty || s.toLowerCase() == 'null') return null;
      if (!s.startsWith('http://') && !s.startsWith('https://')) return null;
      if (isFallbackGameArtUrl(s)) return null;
      return s;
    }

    map['image_url'] = cleanUrl(map['image_url']);
    map['imageUrl'] = cleanUrl(map['imageUrl']);
    map['media_url'] = cleanUrl(map['media_url']);
    map['original_image_url'] = cleanUrl(map['original_image_url']);
    return map;
  }

  @override
  void initState() {
    super.initState();
    _feedScrollController.addListener(_onFeedScroll);
    _hydrateCurrentUserFromAuthSync();
    if (_globalCachedFeed != null && _globalCachedFeed!.isNotEmpty) {
      posts = _globalCachedFeed!.map(_sanitizeCommunityPostMap).toList();
      _visibleFeedCount = _feedPageSize;
      isLoading = false;
    } else {
      _loadCachedFeedFromDisk();
    }
    if (GamerFeedScreen.isAnnouncementActive(_cachedAnnouncement)) {
      _announcement = _cachedAnnouncement;
    } else {
      _announcement = null;
    }
    GamerFeedScreen.announcementRevisionNotifier
        .addListener(_onAnnouncementRevisionChanged);
    _subscribeAnnouncementRealtime();
    NewsImageResolver.onImageResolved.addListener(_onNewsImageResolved);
    GamerSocialService().feedRefreshNotifier.addListener(_onSocialFeedRefreshed);
    GamerAuthService().currentGamerNotifier.addListener(_onCurrentGamerChanged);
    NetworkResilienceService.instance.retryAllNotifier.addListener(_onGlobalRetry);
    _initScreen();
    NativeAdPreloadPool.instance.warmUp();
    _timeAgoRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
    _thirtyMinAutoFeedTimer = Timer.periodic(const Duration(minutes: 30), (_) {
      _runThirtyMinuteAutoFeedCycle();
    });
  }

  void _onAnnouncementRevisionChanged() {
    if (!mounted) return;
    setState(() {
      _announcement = GamerFeedScreen.isAnnouncementActive(_cachedAnnouncement)
          ? _cachedAnnouncement
          : null;
    });
  }

  void _subscribeAnnouncementRealtime() {
    try {
      _announcementChannel = SupabaseService.client
          .channel('feed_announcement_banner_${DateTime.now().microsecondsSinceEpoch}')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'app_announcements',
            callback: (payload) {
              final recId =
                  (payload.newRecord['id'] ?? payload.oldRecord['id'] ?? '')
                      .toString()
                      .trim();
              if (recId.isNotEmpty && recId != 'home_banner') return;
              if (payload.eventType == PostgresChangeEvent.delete) {
                unawaited(GamerFeedScreen.syncAnnouncementFromAdmin(null));
              } else if (payload.newRecord.isNotEmpty) {
                unawaited(
                  GamerFeedScreen.syncAnnouncementFromAdmin(
                    Map<String, dynamic>.from(payload.newRecord),
                  ),
                );
              } else {
                unawaited(_loadAnnouncement(force: true));
              }
            },
          )
          .subscribe();
    } catch (_) {}
  }

  String _cleanAvatarUrl(dynamic raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty || s.toLowerCase() == 'null') return '';
    return s;
  }

  /// Unified avatar resolver shared by the Feed composer and Feed post cards.
  /// Resolves live profile `avatar_url` / `GamerAuthService().currentGamer.photoUrl`
  /// with safe fallback to empty string (initials) only when truly null/empty.
  String _resolveAvatarForUser(String userId, {String? fallbackAvatar}) {
    final cleanUid = userId.trim();
    final gamer = GamerAuthService().currentGamer;
    final bool isSelf = cleanUid.isNotEmpty &&
        (cleanUid == currentUserId ||
            (gamer != null && gamer.uid.isNotEmpty && gamer.uid == cleanUid));

    if (isSelf) {
      final liveGamerPhoto = _cleanAvatarUrl(gamer?.photoUrl);
      if (liveGamerPhoto.isNotEmpty) return liveGamerPhoto;
    }

    if (cleanUid.isNotEmpty) {
      final profilePhoto = _cleanAvatarUrl(userProfiles[cleanUid]?['avatar_url']);
      if (profilePhoto.isNotEmpty) return profilePhoto;
    }

    if (isSelf) {
      final cachedSelfPhoto = _cleanAvatarUrl(currentAvatarUrl);
      if (cachedSelfPhoto.isNotEmpty) return cachedSelfPhoto;
    }

    return _cleanAvatarUrl(fallbackAvatar);
  }

  String _resolveCurrentUserAvatarUrl() {
    final gamer = GamerAuthService().currentGamer;
    final liveGamerPhoto = _cleanAvatarUrl(gamer?.photoUrl);
    if (liveGamerPhoto.isNotEmpty) return liveGamerPhoto;
    final uid = currentUserId.isNotEmpty
        ? currentUserId
        : (gamer?.uid ?? SupabaseService.client.auth.currentUser?.id ?? '');
    return _resolveAvatarForUser(uid);
  }

  String _resolveCurrentUsername() {
    final gamer = GamerAuthService().currentGamer;
    if (gamer != null) {
      if (gamer.username.trim().isNotEmpty) return gamer.username.trim();
      if (gamer.displayName.trim().isNotEmpty) return gamer.displayName.trim();
    }
    final profileName =
        (userProfiles[currentUserId]?['username'] ?? '').toString().trim();
    if (profileName.isNotEmpty) return profileName;
    if (currentUsername.trim().isNotEmpty) return currentUsername.trim();
    return 'user_gamer'.tr();
  }

  void _onCurrentGamerChanged() {
    _hydrateCurrentUserFromAuthSync();
    if (mounted) setState(() {});
  }

  void _hydrateCurrentUserFromAuthSync() {
    final gamer = GamerAuthService().currentGamer;
    if (gamer != null) {
      if (gamer.uid.isNotEmpty) currentUserId = gamer.uid;
      if (gamer.username.trim().isNotEmpty) {
        currentUsername = gamer.username.trim();
      } else if (gamer.displayName.trim().isNotEmpty) {
        currentUsername = gamer.displayName.trim();
      }
      final livePhoto = _cleanAvatarUrl(gamer.photoUrl);
      if (livePhoto.isNotEmpty) {
        currentAvatarUrl = livePhoto;
      }
      if (currentUserId.isNotEmpty) {
        final existing = userProfiles[currentUserId];
        final resolvedAvatar = livePhoto.isNotEmpty
            ? livePhoto
            : _cleanAvatarUrl(existing?['avatar_url']);
        userProfiles[currentUserId] = {
          ...?existing,
          'id': currentUserId,
          'username': currentUsername,
          'avatar_url': resolvedAvatar,
        };
      }
    } else {
      final authUid = SupabaseService.client.auth.currentUser?.id;
      if (authUid != null && authUid.isNotEmpty) {
        currentUserId = authUid;
      }
    }
  }

  void _onGlobalRetry() {
    if (mounted) {
      NativeAdPreloadPool.instance.warmUp();
      _loadFeed(isPullToRefresh: true);
      _loadAnnouncement(force: true);
    }
  }

  void _onFeedScroll() {
    if (!_feedScrollController.hasClients) return;
    final pos = _feedScrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 350) {
      if (_visibleFeedCount < posts.length) {
        setState(() {
          _visibleFeedCount = (_visibleFeedCount + _feedPageSize).clamp(0, posts.length);
        });
      }
      if (_visibleFeedCount >= posts.length - 4 && _hasMoreDbPosts && !_isLoadingMoreFeed) {
        _loadMoreDbPosts();
      }
    }
  }

  void _onSocialFeedRefreshed() {
    if (_suppressNextFeedRefresh) {
      _suppressNextFeedRefresh = false;
      return;
    }
    if (mounted) _loadFeed(isPullToRefresh: true);
  }

  Future<void> _runThirtyMinuteAutoFeedCycle() async {
    if (!mounted) return;
    try {
      await SupabaseService.syncAll14AppGamesNewsInBackground(force: true);
      if (mounted) await _loadFeed(isPullToRefresh: true);
    } catch (e) {
      debugPrint('[30m-AutoFeed] Background cycle error: $e');
    }
  }

  Future<void> _loadCachedFeedFromDisk() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('cached_feed_posts_v2');
      final jsonStr = prefs.getString(_feedCachePrefsKey);
      if (jsonStr != null && jsonStr.isNotEmpty) {
        final List<dynamic> decoded = jsonDecode(jsonStr);
        final List<Map<String, dynamic>> diskPosts = decoded
            .map((e) => _sanitizeCommunityPostMap(Map<String, dynamic>.from(e)))
            .where((p) => !_isRewardOrInvalidNewsPost(p))
            .toList();
        if (diskPosts.isNotEmpty && mounted && posts.isEmpty) {
          setState(() {
            posts = diskPosts;
            isLoading = false;
          });
          final cachedIds = diskPosts
              .map((p) => p['id']?.toString() ?? '')
              .where((id) => id.isNotEmpty)
              .toList();
          unawaited(
            FeedReactionService.instance.fetchBatchEngagement(
              cachedIds,
              currentUserId: currentUserId,
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('[FeedCache] Corrupt cache detected, clearing automatically: $e');
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_feedCachePrefsKey);
      } catch (_) {}
    }
  }

  bool _isRewardOrInvalidNewsPost(Map<String, dynamic> item) {
    final type = (item['type'] ?? '').toString().toLowerCase();
    final title = (item['title'] ?? item['title_en'] ?? '').toString();
    final titleUr = (item['title_ur'] ?? '').toString();
    final content = (item['content'] ?? item['description'] ?? '').toString();
    final cat = (item['category'] ?? '').toString();

    return type == 'weekly_team_reward' ||
        title.contains('Weekly #1 Team') ||
        titleUr.contains('ہفتہ وار #1 ٹیم') ||
        content.contains('Weekly #1 Team') ||
        content.contains('ہفتہ وار #1 ٹیم') ||
        title.contains('notif_gaming_news_fallback') ||
        cat.contains('notif_gaming_news_fallback');
  }

  @override
  void dispose() {
    _feedScrollController.dispose();
    GamerFeedScreen.announcementRevisionNotifier
        .removeListener(_onAnnouncementRevisionChanged);
    if (_announcementChannel != null) {
      try {
        SupabaseService.client.removeChannel(_announcementChannel!);
      } catch (_) {}
      _announcementChannel = null;
    }
    NewsImageResolver.onImageResolved.removeListener(_onNewsImageResolved);
    GamerSocialService().feedRefreshNotifier.removeListener(_onSocialFeedRefreshed);
    GamerAuthService().currentGamerNotifier.removeListener(_onCurrentGamerChanged);
    NetworkResilienceService.instance.retryAllNotifier.removeListener(_onGlobalRetry);
    _timeAgoRefreshTimer?.cancel();
    _thirtyMinAutoFeedTimer?.cancel();
    super.dispose();
  }

  void _onNewsImageResolved() {
    if (mounted) setState(() {});
  }

  Future<void> _initScreen() async {
    // Load cached reactions, comment counts, and announcement immediately
    unawaited(FeedReactionService.instance.ensureCacheLoaded());
    unawaited(_loadCachedAnnouncementFromDisk());
    // Run user info resolution and feed load concurrently so slow user query never blocks feed
    unawaited(_loadCurrentUserInfo());
    final bool hasFreshMemoryCache = _globalCachedFeed != null &&
        _globalCachedFeed!.isNotEmpty &&
        _globalFeedCacheTime != null &&
        DateTime.now().difference(_globalFeedCacheTime!).inSeconds < 120;
    if (hasFreshMemoryCache) {
      final cachedIds = _globalCachedFeed!
          .map((p) => p['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList();
      unawaited(
        FeedReactionService.instance.fetchBatchEngagement(
          cachedIds,
          currentUserId: currentUserId,
        ),
      );
      _loadAnnouncement(force: true);
      return;
    }
    await Future.wait([_loadFeed(), _loadAnnouncement(force: true)]);
  }

  Future<void> _loadCachedAnnouncementFromDisk() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_announcementCachePrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          if (GamerFeedScreen.isAnnouncementActive(map)) {
            if (mounted && _announcement == null) {
              _cachedAnnouncement = map;
              setState(() => _announcement = map);
            }
          } else {
            // Never hydrate a hidden/inactive banner from disk cache
            _cachedAnnouncement = null;
            await prefs.remove(_announcementCachePrefsKey);
            if (mounted && _announcement != null) {
              setState(() => _announcement = null);
            }
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _loadAnnouncement({bool force = false}) async {
    if (!force &&
        _lastAnnouncementFetch != null &&
        DateTime.now().difference(_lastAnnouncementFetch!).inSeconds < 180) {
      final nextBanner =
          GamerFeedScreen.isAnnouncementActive(_cachedAnnouncement)
              ? _cachedAnnouncement
              : null;
      if (mounted) setState(() => _announcement = nextBanner);
      return;
    }
    try {
      Map<String, dynamic>? res;
      if (!_announcementColumnsProbeFailed) {
        try {
          res = await NetworkResilienceService.instance.runWithRetry(
            () => SupabaseService.client
                .from('app_announcements')
                .select('id, title, message, subtitle, action_url, is_active, updated_at')
                .eq('id', 'home_banner')
                .maybeSingle(),
            timeout: const Duration(seconds: 8),
            maxAttempts: 2,
            updateBannerState: false,
          );
        } catch (e) {
          final err = e.toString().toLowerCase();
          if (err.contains('42703') || err.contains('column') || err.contains('does not exist')) {
            _announcementColumnsProbeFailed = true;
            res = await SupabaseService.client
                .from('app_announcements')
                .select()
                .eq('id', 'home_banner')
                .maybeSingle()
                .timeout(const Duration(seconds: 8));
          } else {
            rethrow;
          }
        }
      } else {
        res = await NetworkResilienceService.instance.runWithRetry(
          () => SupabaseService.client
              .from('app_announcements')
              .select()
              .eq('id', 'home_banner')
              .maybeSingle(),
          timeout: const Duration(seconds: 8),
          maxAttempts: 2,
          updateBannerState: false,
        );
      }
      final activeBanner =
          GamerFeedScreen.isAnnouncementActive(res) ? res : null;
      _cachedAnnouncement = activeBanner;
      _lastAnnouncementFetch = DateTime.now();
      try {
        final prefs = await SharedPreferences.getInstance();
        if (activeBanner != null) {
          await prefs.setString(
            _announcementCachePrefsKey,
            jsonEncode(activeBanner),
          );
        } else {
          await prefs.remove(_announcementCachePrefsKey);
        }
      } catch (_) {}
      if (mounted) setState(() => _announcement = activeBanner);
    } catch (_) {}
  }

  void _openImagePreview(BuildContext context, String imageUrl) {
    if (imageUrl.trim().isEmpty) return;
    showDialog(
      context: context,
      barrierColor: Colors.black.withOpacity(0.92),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: EdgeInsets.zero,
        child: Stack(
          alignment: Alignment.center,
          children: [
            GestureDetector(
              onTap: () => Navigator.pop(ctx),
              child: Container(
                color: Colors.transparent,
                width: double.infinity,
                height: double.infinity,
              ),
            ),
            InteractiveViewer(
              panEnabled: true,
              minScale: 0.8,
              maxScale: 4.0,
              child: Center(
                child: CachedNetworkImage(
                  imageUrl: imageUrl,
                  fit: BoxFit.contain,
                  placeholder: (_, __) => const Center(
                    child: CircularProgressIndicator(color: Color(0xFF1877F2)),
                  ),
                  errorWidget: (_, __, ___) => const Center(
                    child: Icon(Icons.broken_image_rounded, color: Colors.white54, size: 48),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 40,
              right: 16,
              child: SafeArea(
                child: CircleAvatar(
                  backgroundColor: Colors.black54,
                  radius: 20,
                  child: IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white, size: 22),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openNewsDetail(Map<String, dynamic> post) {
    final postId = (post['id'] ?? '').toString().trim();
    final enrichedPost = Map<String, dynamic>.from(post);

    final cachedUrduTitle = UrduNewsContent.getCachedUrduTitle(postId);
    final cachedUrduDesc = UrduNewsContent.getCachedUrduDesc(postId);

    if (cachedUrduTitle != null && cachedUrduTitle.trim().isNotEmpty) {
      enrichedPost['title_ur'] = cachedUrduTitle.trim();
    }
    if (cachedUrduDesc != null && cachedUrduDesc.trim().isNotEmpty) {
      final cleanCachedUr = cachedUrduDesc.trim().replaceAll(RegExp(r'\.{2,}$'), '').trim();
      enrichedPost['short_description_ur'] = cleanCachedUr;
    }

    final resolvedImg = _resolvePostImage(post);
    if (resolvedImg.isNotEmpty) {
      enrichedPost['image_url'] = resolvedImg;
      enrichedPost['imageUrl'] = resolvedImg;
    }

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => NewsDetailScreen(
          newsData: enrichedPost,
          title: (enrichedPost['title'] ?? '').toString(),
          description: (enrichedPost['full_description'] ?? enrichedPost['description'] ?? '').toString(),
          imageUrl: resolvedImg,
          source: (enrichedPost['source'] ?? '').toString(),
          sourceUrl: (enrichedPost['source_url'] ?? enrichedPost['sourceUrl'] ?? '').toString(),
          category: (enrichedPost['category'] ?? '').toString(),
          gameName: (enrichedPost['game_name'] ?? enrichedPost['gameName'] ?? '').toString(),
        ),
      ),
    );
  }

  String _resolvePostImage(Map<String, dynamic> post) {
    final bool isSteamNews = post['is_steam_news'] == true ||
        post['user_id']?.toString() == 'system_steam';

    final rawField = post['image_url'] ?? post['imageUrl'] ?? post['media_url'];
    final String rawUrl =
        (rawField == null || rawField.toString().trim().toLowerCase() == 'null')
            ? ''
            : rawField.toString().trim();

    // Strict check for user/community posts: NEVER attach default/fallback game images.
    if (!isSteamNews) {
      if (post['repost_type']?.toString() == 'quote') {
        return '';
      }
      if (rawUrl.isNotEmpty &&
          (rawUrl.startsWith('http://') || rawUrl.startsWith('https://')) &&
          !isFallbackGameArtUrl(rawUrl)) {
        return rawUrl;
      }
      return '';
    }

    final sourceUrl = (post['source_url'] ?? post['url'] ?? '').toString().trim();

    final resolved = NewsImageResolver.resolveDirect(
      rawUrl,
      sourceUrl: sourceUrl,
      onResolved: (realImg) {
        if (mounted && post['image_url'] != realImg) {
          setState(() {
            post['image_url'] = realImg;
            post['imageUrl'] = realImg;
          });
        }
      },
    );

    if (resolved.isNotEmpty && !NewsImageResolver.isGenericImage(resolved)) {
      return resolved;
    }

    if (!isBadNewsImage(rawUrl) && !rawUrl.contains('images.unsplash.com')) {
      return rawUrl;
    }

    return getGameFallbackImage(
      category: (post['category'] ?? '').toString(),
      title: (post['title'] ?? '').toString(),
      content: (post['description'] ?? post['content'] ?? '').toString(),
      docId: (post['id'] ?? '').toString(),
    );
  }

  Future<void> _loadCurrentUserInfo() async {
    try {
      _hydrateCurrentUserFromAuthSync();
      String? sbId = SupabaseService.client.auth.currentUser?.id;
      if (sbId == null || sbId.isEmpty) {
        sbId = await SupabaseService.getCurrentUserId()
            .timeout(const Duration(seconds: 6), onTimeout: () => null);
      }

      if (sbId != null && sbId.isNotEmpty && _uuidRegex.hasMatch(sbId)) {
        currentUserId = sbId;
        try {
          final res = await NetworkResilienceService.instance.runWithRetry(
            () => SupabaseService.client
                .from('users')
                .select('id, username, avatar_url')
                .eq('id', sbId!)
                .maybeSingle(),
            timeout: const Duration(seconds: 8),
            maxAttempts: 2,
            updateBannerState: false,
          );
          if (res != null) {
            currentUsername = (res['username'] ?? '').toString().isNotEmpty
                ? res['username'].toString()
                : (currentUsername.isNotEmpty ? currentUsername : 'user_gamer'.tr());
            String fetchedAvatar = _cleanAvatarUrl(res['avatar_url']);
            if (fetchedAvatar.isEmpty) {
              try {
                final profRow = await SupabaseService.client
                    .from('profiles')
                    .select('avatar_url')
                    .eq('id', sbId)
                    .maybeSingle()
                    .timeout(const Duration(seconds: 5));
                fetchedAvatar = _cleanAvatarUrl(profRow?['avatar_url']);
              } catch (_) {}
            }
            if (fetchedAvatar.isNotEmpty) {
              currentAvatarUrl = fetchedAvatar;
            }
            userProfiles[sbId] = {
              ...?userProfiles[sbId],
              'id': sbId,
              'username': currentUsername,
              'avatar_url': currentAvatarUrl,
            };
            if (mounted) setState(() {});
          }
        } catch (_) {}
      }

      if (currentUserId.isEmpty) {
        final sbEmail = SupabaseService.client.auth.currentUser?.email;
        if (sbEmail != null && sbEmail.isNotEmpty) {
          try {
            final res = await SupabaseService.client
                .from('users')
                .select('id, username, avatar_url')
                .eq('email', sbEmail)
                .maybeSingle()
                .timeout(const Duration(seconds: 7));
            if (res != null && res['id'] != null) {
              final idStr = res['id'].toString();
              if (_uuidRegex.hasMatch(idStr)) {
                currentUserId = idStr;
                currentUsername = (res['username'] ?? '').toString().isNotEmpty
                    ? res['username'].toString()
                    : sbEmail.split('@').first;
                final fetchedAvatar = _cleanAvatarUrl(res['avatar_url']);
                if (fetchedAvatar.isNotEmpty) {
                  currentAvatarUrl = fetchedAvatar;
                }
                userProfiles[idStr] = {
                  ...?userProfiles[idStr],
                  'id': idStr,
                  'username': currentUsername,
                  'avatar_url': currentAvatarUrl,
                };
                if (mounted) setState(() {});
              }
            }
          } catch (_) {}
        }
      }

      if (currentUsername.trim().isEmpty) {
        currentUsername = 'user_gamer'.tr();
      }
      if (currentUserId.isNotEmpty && posts.isNotEmpty) {
        final loadedIds = posts
            .map((p) => p['id']?.toString() ?? '')
            .where((id) => id.isNotEmpty)
            .toList();
        unawaited(
          FeedReactionService.instance.fetchBatchEngagement(
            loadedIds,
            currentUserId: currentUserId,
          ),
        );
      }
    } catch (e) {
      debugPrint('User info resolve error: $e');
    }
  }

  static const String _postSelectColumns =
      'id, user_id, username, user_avatar, content, title, description, image_url, media_url, '
      'likes_count, comments_count, reposts_count, shares_count, is_repost, repost_of_id, '
      'original_post_id, original_user_id, original_username, original_content, original_image_url, '
      'category, type, created_at';

  Future<List<dynamic>> _queryPostsBatch(int start, int end) async {
    if (!_postColumnsProbeFailed) {
      try {
        return await SupabaseService.client
            .from('posts')
            .select(_postSelectColumns)
            .order('created_at', ascending: false)
            .range(start, end);
      } catch (e) {
        final err = e.toString().toLowerCase();
        if (err.contains('42703') || err.contains('column') || err.contains('does not exist')) {
          _postColumnsProbeFailed = true;
        }
      }
    }
    return await SupabaseService.client
        .from('posts')
        .select()
        .order('created_at', ascending: false)
        .range(start, end);
  }

  Future<void> _loadMoreDbPosts() async {
    if (_isLoadingMoreFeed || !_hasMoreDbPosts) return;
    _isLoadingMoreFeed = true;
    if (mounted) setState(() {});

    try {
      final nextPage = _postsDbPage + 1;
      final start = nextPage * _postsDbBatchSize;
      final end = start + _postsDbBatchSize - 1;
      final rawBatch = await _queryPostsBatch(start, end);
      if (rawBatch.length < _postsDbBatchSize) {
        _hasMoreDbPosts = false;
      }
      _postsDbPage = nextPage;

      final existingIds = posts.map((p) => p['id']?.toString() ?? '').toSet();
      final newPosts = List<Map<String, dynamic>>.from(rawBatch)
          .where((p) => !_isRewardOrInvalidNewsPost(p))
          .map(_sanitizeCommunityPostMap)
          .where((p) {
            final id = p['id']?.toString() ?? '';
            return id.isNotEmpty && !existingIds.contains(id);
          })
          .toList();

      if (newPosts.isNotEmpty) {
        final newUserIds = newPosts
            .map((p) => p['user_id']?.toString())
            .where((id) =>
                id != null &&
                id.isNotEmpty &&
                _uuidRegex.hasMatch(id) &&
                !userProfiles.containsKey(id))
            .cast<String>()
            .toSet()
            .toList();

        if (newUserIds.isNotEmpty) {
          try {
            final usersData = await SupabaseService.client
                .from('users')
                .select('id, username, avatar_url')
                .inFilter('id', newUserIds);
            for (final u in (usersData as List)) {
              if (u is Map<String, dynamic> && u['id'] != null) {
                userProfiles[u['id'].toString()] = u;
              }
            }
          } catch (_) {}
        }

        if (mounted) {
          setState(() {
            posts.addAll(newPosts);
            _visibleFeedCount = (_visibleFeedCount + _feedPageSize).clamp(0, posts.length);
            _globalCachedFeed = posts;
          });
          final newIds = newPosts
              .map((p) => p['id']?.toString() ?? '')
              .where((id) => id.isNotEmpty)
              .toList();
          unawaited(
            FeedReactionService.instance.fetchBatchEngagement(
              newIds,
              currentUserId: currentUserId,
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('Load more posts error: $e');
    } finally {
      _isLoadingMoreFeed = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _loadFeed({bool isPullToRefresh = false}) async {
    if (mounted && posts.isEmpty && !isPullToRefresh) {
      setState(() => isLoading = true);
    }

    if (currentUserId.isEmpty) {
      _hydrateCurrentUserFromAuthSync();
    }

    try {
      _postsDbPage = 0;
      _hasMoreDbPosts = true;

      bool postsSucceeded = false;
      bool newsSucceeded = false;

      final postsFuture = NetworkResilienceService.instance
          .runWithRetry<List<dynamic>>(
            () => _queryPostsBatch(0, _postsDbBatchSize - 1),
            timeout: const Duration(seconds: 12),
            maxAttempts: 3,
          )
          .then((value) {
            postsSucceeded = true;
            return value;
          })
          .catchError((e) {
            debugPrint('Posts batch load failed: $e');
            return <dynamic>[];
          });

      final steamNewsFuture = NetworkResilienceService.instance
          .runWithRetry<List<Map<String, dynamic>>>(
            () => SupabaseService.getSteamNews(
              limit: 24,
              forceRefresh: isPullToRefresh,
            ),
            timeout: const Duration(seconds: 12),
            maxAttempts: 2,
            updateBannerState: false,
          )
          .then((value) {
            newsSucceeded = true;
            return value;
          })
          .catchError((e) {
            debugPrint('Steam news load failed: $e');
            return <Map<String, dynamic>>[];
          });

      final results = await Future.wait([postsFuture, steamNewsFuture]);

      // If both network fetches failed, keep existing/cached feed intact instead of blanking out
      if (!postsSucceeded && !newsSucceeded) {
        throw TimeoutException('Unable to refresh feed on slow/unstable network');
      }

      final rawPostsBatch = results[0] as List;
      if (postsSucceeded && rawPostsBatch.length < _postsDbBatchSize) {
        _hasMoreDbPosts = false;
      }

      final fetchedPosts = List<Map<String, dynamic>>.from(rawPostsBatch)
          .where((p) => !_isRewardOrInvalidNewsPost(p))
          .map(_sanitizeCommunityPostMap)
          .toList();
      final steamNewsList = results[1] as List<Map<String, dynamic>>;

      final validNewsList = steamNewsList.where((news) {
        if (_isRewardOrInvalidNewsPost(news)) return false;
        final tMap = news['titleMap'] is Map ? news['titleMap'] as Map : null;
        final dMap = news['descriptionMap'] is Map ? news['descriptionMap'] as Map : null;
        final title = (news['title_en'] ?? tMap?['en'] ?? news['title'] ?? '').toString().trim();
        final rawDesc = (news['content_en'] ?? dMap?['en'] ?? news['description'] ?? news['shortDescription'] ?? '').toString().trim();
        return title.isNotEmpty && rawDesc.isNotEmpty && rawDesc.length >= 20;
      }).toList();

      final formattedSteamNews = validNewsList.map((news) {
        final tMap = news['titleMap'] is Map ? Map<String, dynamic>.from(news['titleMap'] as Map) : null;
        final dMap = news['descriptionMap'] is Map ? Map<String, dynamic>.from(news['descriptionMap'] as Map) : null;

        final rawTitleField = (news['title'] ?? '').toString().trim();
        final bool rawTitleIsUrdu = rawTitleField.isNotEmpty && TranslationService.isTextInLanguage(rawTitleField, 'ur');

        String titleEn = (news['title_en'] ?? tMap?['en'] ?? tMap?['ro'] ?? '').toString().trim();
        if (titleEn.isEmpty || TranslationService.isTextInLanguage(titleEn, 'ur')) {
          titleEn = !rawTitleIsUrdu && rawTitleField.isNotEmpty
              ? rawTitleField
              : (tMap?['en'] ?? rawTitleField).toString().trim();
        }
        final title = titleEn.isNotEmpty ? titleEn : rawTitleField;

        String rawDesc = (news['content_en'] ??
                news['fullContent_en'] ??
                dMap?['en'] ??
                news['description'] ??
                news['shortDescription'] ??
                '')
            .toString()
            .replaceAll('notif_gaming_news_fallback', '')
            .replaceAll('notif_gaming_fallback', '')
            .trim();

        if (title.isNotEmpty &&
            rawDesc.toLowerCase().startsWith(title.toLowerCase()) &&
            rawDesc.length > title.length + 15) {
          rawDesc = rawDesc.substring(title.length).replaceFirst(RegExp(r'^[\s\.\:\-\|]+'), '').trim();
        }

        final rawShort = (news['shortDescription'] ?? news['summary'] ?? '')
            .toString()
            .replaceAll('notif_gaming_news_fallback', '')
            .replaceAll('notif_gaming_fallback', '')
            .trim();
        final shortDesc = (rawShort.isNotEmpty && rawShort.length >= 25 && rawShort.toLowerCase() != title.toLowerCase())
            ? rawShort
            : (rawDesc.length > 280 ? '${rawDesc.substring(0, 280)}...' : rawDesc);

        final contentText = title.isNotEmpty
            ? (rawDesc.isNotEmpty ? '$title\n\n$rawDesc' : title)
            : rawDesc;

        final source = (news['source'] ?? news['game'] ?? news['gameName'] ?? 'Gaming News').toString();
        final sourceUrl = (news['sourceUrl'] ?? news['source_url'] ?? news['url'] ?? '').toString().trim();
        final rawCreatedAt = (news['created_at'] ?? news['published_at'] ?? news['timeAgo'] ?? '').toString();
        final realDate = NewsImageResolver.resolveArticleDate(
          sourceUrl,
          fallbackDate: rawCreatedAt,
          timestamp: news['timestamp'] is num ? (news['timestamp'] as num).toInt() : null,
        );
        final effectiveCreatedAt = realDate.toIso8601String();

        String? titleUr = (news['title_ur'] ?? tMap?['ur'])?.toString().trim();
        if ((titleUr == null || titleUr.isEmpty || !TranslationService.isTextInLanguage(titleUr, 'ur')) && rawTitleIsUrdu) {
          titleUr = rawTitleField;
        }

        String? descUr = (news['description_ur'] ?? news['content_ur'] ?? dMap?['ur'])?.toString().trim();
        if (descUr != null && !TranslationService.isTextInLanguage(descUr, 'ur')) {
          descUr = null;
        }

        final uniqueNewsId = (news['id'] != null && news['id'].toString().trim().isNotEmpty)
            ? 'steam_${news['id'].toString().trim()}'
            : 'steam_${(sourceUrl.isNotEmpty ? sourceUrl : title).hashCode.abs()}';

        final rawImg = (news['imageUrl'] ?? news['image_url'] ?? '').toString().trim();
        final realResolvedImg = NewsImageResolver.resolveDirect(
          rawImg,
          sourceUrl: sourceUrl,
          onResolved: (img) {
            news['imageUrl'] = img;
            news['image_url'] = img;
          },
        );

        final cleanImage = (!NewsImageResolver.isGenericImage(realResolvedImg))
            ? realResolvedImg
            : (!isBadNewsImage(rawImg) && !rawImg.contains('images.unsplash.com'))
                ? rawImg
                : getGameFallbackImage(
                    category: news['category']?.toString(),
                    title: title,
                    content: rawDesc,
                    docId: uniqueNewsId,
                  );

        return {
          'id': uniqueNewsId,
          'content': contentText,
          'title': title,
          'description': shortDesc,
          'full_description': rawDesc,
          'short_description': shortDesc,
          'title_ur': titleUr,
          'description_ur': descUr,
          'titleMap': tMap,
          'descriptionMap': dMap,
          'image_url': cleanImage,
          'imageUrl': cleanImage,
          'user_id': 'system_steam',
          'username': '$source 🎮',
          'user_avatar': '',
          'likes_count': 0,
          'comments_count': 0,
          'created_at': effectiveCreatedAt,
          'published_at': effectiveCreatedAt,
          'is_steam_news': true,
          'source_url': sourceUrl,
          'sourceUrl': sourceUrl,
          'game_name': news['game'] ?? news['gameName'] ?? '',
          'category': news['category'] ?? 'Gaming',
          'source': source,
          'timestamp': (realDate.millisecondsSinceEpoch / 1000).floor(),
        };
      }).toList();

      fetchedPosts.sort((a, b) {
        final dateA = DateTime.tryParse(a['created_at']?.toString() ?? '') ?? DateTime(2000);
        final dateB = DateTime.tryParse(b['created_at']?.toString() ?? '') ?? DateTime(2000);
        return dateB.compareTo(dateA);
      });

      final List<Map<String, dynamic>> combinedFeed = [];
      final DateTime recentCutoff = DateTime.now().subtract(const Duration(hours: 12));
      int pIdx = 0;
      int nIdx = 0;

      while (pIdx < fetchedPosts.length) {
        final postDate = DateTime.tryParse(fetchedPosts[pIdx]['created_at']?.toString() ?? '') ?? DateTime(2000);
        if (postDate.isAfter(recentCutoff)) {
          combinedFeed.add(fetchedPosts[pIdx++]);
        } else {
          break;
        }
      }

      while (nIdx < formattedSteamNews.length || pIdx < fetchedPosts.length) {
        for (int k = 0; k < 3 && nIdx < formattedSteamNews.length; k++) {
          combinedFeed.add(formattedSteamNews[nIdx++]);
        }
        if (pIdx < fetchedPosts.length) {
          combinedFeed.add(fetchedPosts[pIdx++]);
        }
      }

      final userIdSet = combinedFeed
          .map((p) => p['user_id']?.toString())
          .where((id) => id != null && id.isNotEmpty && _uuidRegex.hasMatch(id))
          .cast<String>()
          .toSet();
      if (currentUserId.isNotEmpty && _uuidRegex.hasMatch(currentUserId)) {
        userIdSet.add(currentUserId);
      }
      final userIds = userIdSet.toList();

      if (userIds.isNotEmpty) {
        try {
          final usersData = await SupabaseService.client
              .from('users')
              .select('id, username, avatar_url')
              .inFilter('id', userIds);

          final profiles = <String, Map<String, dynamic>>{};
          for (final u in (usersData as List)) {
            if (u is Map<String, dynamic> && u['id'] != null) {
              profiles[u['id'].toString()] = u;
            }
          }
          userProfiles = profiles;
          if (currentUserId.isNotEmpty && profiles.containsKey(currentUserId)) {
            final selfRow = profiles[currentUserId]!;
            final selfAvatar = _cleanAvatarUrl(selfRow['avatar_url']);
            if (selfAvatar.isNotEmpty) {
              currentAvatarUrl = selfAvatar;
            }
            final selfName = (selfRow['username'] ?? '').toString().trim();
            if (selfName.isNotEmpty) {
              currentUsername = selfName;
            }
          }
        } catch (e) {
          debugPrint('Users fetch warning (ignored): $e');
        }
      }

      // Batch-sync exact likes, comments, and reposts counts for visible community posts
      final communityPostIds = combinedFeed
          .where((p) => p['is_steam_news'] != true)
          .map((p) => p['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();

      if (currentUserId.isNotEmpty &&
          _uuidRegex.hasMatch(currentUserId) &&
          communityPostIds.isNotEmpty) {
        try {
          final likesData = await SupabaseService.client
              .from('likes')
              .select('post_id')
              .eq('user_id', currentUserId)
              .inFilter('post_id', communityPostIds);

          likedPostIds = (likesData as List)
              .map((e) => e['post_id']?.toString() ?? '')
              .where((id) => id.isNotEmpty)
              .toSet();
        } catch (e) {
          debugPrint('Likes fetch warning (ignored): $e');
        }

        if (_hasRepostsTable) {
          try {
            final repostsData = await SupabaseService.client
                .from('reposts')
                .select('post_id')
                .eq('user_id', currentUserId)
                .inFilter('post_id', communityPostIds);

            repostedPostIds = (repostsData as List)
                .map((e) => e['post_id']?.toString() ?? '')
                .where((id) => id.isNotEmpty)
                .toSet();
          } catch (e) {
            final err = e.toString().toLowerCase();
            if (err.contains('42p01') || err.contains('pgrst205') || err.contains('does not exist')) {
              _hasRepostsTable = false;
            }
            debugPrint('Reposts fetch warning (ignored): $e');
          }
        }
      }

      if (isPullToRefresh && communityPostIds.isNotEmpty) {
        final Map<String, int> actualLikesByPost = {};
        final Map<String, int> actualCommentsByPost = {};
        final Map<String, int> actualRepostsByPost = {};

        await Future.wait([
          Future(() async {
            try {
              final allLikes = await SupabaseService.client
                  .from('likes')
                  .select('post_id')
                  .inFilter('post_id', communityPostIds)
                  .limit(250);
              for (final r in (allLikes as List)) {
                final pid = r['post_id']?.toString() ?? '';
                if (pid.isNotEmpty) {
                  actualLikesByPost[pid] = (actualLikesByPost[pid] ?? 0) + 1;
                }
              }
            } catch (_) {}
          }),
          Future(() async {
            try {
              final allComments = await SupabaseService.client
                  .from('comments')
                  .select('post_id')
                  .inFilter('post_id', communityPostIds)
                  .limit(250);
              for (final r in (allComments as List)) {
                final pid = r['post_id']?.toString() ?? '';
                if (pid.isNotEmpty) {
                  actualCommentsByPost[pid] = (actualCommentsByPost[pid] ?? 0) + 1;
                }
              }
            } catch (_) {}
          }),
          if (_hasRepostsTable)
            Future(() async {
              try {
                final allReposts = await SupabaseService.client
                    .from('reposts')
                    .select('post_id')
                    .inFilter('post_id', communityPostIds)
                    .limit(250);
                for (final r in (allReposts as List)) {
                  final pid = r['post_id']?.toString() ?? '';
                  if (pid.isNotEmpty) {
                    actualRepostsByPost[pid] = (actualRepostsByPost[pid] ?? 0) + 1;
                  }
                }
              } catch (e) {
                final err = e.toString().toLowerCase();
                if (err.contains('42p01') || err.contains('pgrst205') || err.contains('does not exist')) {
                  _hasRepostsTable = false;
                }
              }
            }),
        ]);

        for (final p in combinedFeed) {
          if (p['is_steam_news'] == true) continue;
          final pid = p['id']?.toString() ?? '';
          if (pid.isEmpty) continue;

          final curLikes = (p['likes_count'] as num?)?.toInt() ??
              int.tryParse(p['likes_count']?.toString() ?? '0') ??
              0;
          final dbLikes = actualLikesByPost[pid] ?? 0;
          int finalLikes = dbLikes > curLikes ? dbLikes : curLikes;
          if (likedPostIds.contains(pid) && finalLikes <= 0) {
            finalLikes = 1;
          }
          p['likes_count'] = finalLikes;

          final curComments = (p['comments_count'] as num?)?.toInt() ??
              int.tryParse(p['comments_count']?.toString() ?? '0') ??
              0;
          final dbComments = actualCommentsByPost[pid] ?? 0;
          p['comments_count'] = dbComments > curComments ? dbComments : curComments;

          final curReposts = (p['reposts_count'] as num?)?.toInt() ??
              (p['shares_count'] as num?)?.toInt() ??
              0;
          final dbReposts = actualRepostsByPost[pid] ?? 0;
          int finalReposts = dbReposts > curReposts ? dbReposts : curReposts;
          if (repostedPostIds.contains(pid) && finalReposts <= 0) {
            finalReposts = 1;
          }
          p['reposts_count'] = finalReposts;
          p['shares_count'] = finalReposts;
        }
      }

      for (final p in combinedFeed) {
        if ((p['is_repost'] == true || p['repost_of_id'] != null) &&
            (p['user_id']?.toString() == currentUserId ||
                p['user_id']?.toString() == SupabaseService.toUuid(currentUserId))) {
          final origId = p['repost_of_id']?.toString();
          if (origId != null && origId.isNotEmpty) {
            repostedPostIds.add(origId);
          }
        }
      }

      // Never wipe already-loaded feed items if a partial/flaky network response returns empty
      if (combinedFeed.isEmpty && posts.isNotEmpty) {
        if (mounted) {
          setState(() => isLoading = false);
        }
        return;
      }

      _globalCachedFeed = combinedFeed;
      _globalFeedCacheTime = DateTime.now();

      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('cached_feed_posts_v2');
        await prefs.setString(_feedCachePrefsKey, jsonEncode(combinedFeed));
      } catch (_) {}

      if (mounted) {
        setState(() {
          posts = combinedFeed;
          _visibleFeedCount = _feedPageSize.clamp(0, combinedFeed.length);
          isLoading = false;
        });
      }

      // Batch-load Facebook-style multi-reactions & comment counts across ALL
      // feed cards (user posts, reposts, Steam Gaming News, Free Fire, Destructoid).
      final allFeedIds = combinedFeed
          .map((p) => p['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList();
      unawaited(
        FeedReactionService.instance.fetchBatchEngagement(
          allFeedIds,
          currentUserId: currentUserId,
        ),
      );
    } catch (e) {
      debugPrint('Feed error: $e');
      if (NetworkResilienceService.isTransientNetworkError(e)) {
        NetworkResilienceService.instance.reportTransientFailure(e);
      }
      // Keep existing in-memory posts if already present
      if (posts.isNotEmpty) {
        if (mounted) setState(() => isLoading = false);
        return;
      }
      try {
        final prefs = await SharedPreferences.getInstance();
        final jsonStr = prefs.getString(_feedCachePrefsKey);
        if (jsonStr != null && jsonStr.isNotEmpty) {
          final List<dynamic> decoded = jsonDecode(jsonStr);
          final List<Map<String, dynamic>> diskPosts = decoded
              .map((e) => _sanitizeCommunityPostMap(Map<String, dynamic>.from(e)))
              .where((p) => !_isRewardOrInvalidNewsPost(p))
              .toList();
          if (diskPosts.isNotEmpty && mounted) {
            setState(() {
              posts = diskPosts;
              isLoading = false;
            });
            return;
          }
        }
      } catch (_) {}

      if (mounted) {
        setState(() => isLoading = false);
        if (!NetworkResilienceService.isTransientNetworkError(e)) {
          final errText = e.toString();
          final snackMsg = errText.contains('521')
              ? 'err_server_unavailable'.tr()
              : (errText.contains('PGRST200')
                  ? 'err_db_schema_updated'.tr()
                  : 'err_could_not_load_feed'.tr(args: ['$e']));

          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(snackMsg),
              duration: const Duration(seconds: 4),
              action: SnackBarAction(label: 'retry'.tr(), onPressed: _loadFeed),
            ),
          );
        }
      }
    }
  }

  void _openUserProfile(String userId, String username) {
    if (userId == 'system_steam') return;
    if (userId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('user_not_found'.tr())),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => GamerProfileScreen(userId: userId)),
    );
  }

  Future<void> _handleLike(Map<String, dynamic> post) async {
    if (post['is_steam_news'] == true) return;

    final postId = post['id']?.toString() ?? '';
    if (postId.isEmpty) return;

    if (currentUserId.isEmpty || !_uuidRegex.hasMatch(currentUserId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('err_login_to_like'.tr())),
      );
      return;
    }

    final isLiked = likedPostIds.contains(postId);
    final rawCount = post['likes_count'];
    final currentLikes = (rawCount is int)
        ? rawCount
        : int.tryParse(rawCount?.toString() ?? '0') ?? 0;
    final updatedLikes = isLiked
        ? (currentLikes > 0 ? currentLikes - 1 : 0)
        : currentLikes + 1;
    final previousLikes = currentLikes;

    setState(() {
      if (isLiked) {
        likedPostIds.remove(postId);
      } else {
        likedPostIds.add(postId);
      }
      post['likes_count'] = updatedLikes;
    });

    bool success = false;
    try {
      if (isLiked) {
        await SupabaseService.client
            .from('likes')
            .delete()
            .eq('post_id', postId)
            .eq('user_id', currentUserId);
      } else {
        await SupabaseService.client.from('likes').insert({
          'post_id': postId,
          'user_id': currentUserId,
        });
      }
      success = true;
    } catch (e) {
      debugPrint('Likes table update error: $e');
    }

    if (success) {
      try {
        await SupabaseService.client
            .from('posts')
            .update({'likes_count': updatedLikes})
            .eq('id', postId);
      } catch (e) {
        debugPrint('Posts likes_count update error: $e');
      }
    } else if (mounted) {
      setState(() {
        if (isLiked) {
          likedPostIds.add(postId);
        } else {
          likedPostIds.remove(postId);
        }
        post['likes_count'] = previousLikes;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('err_could_not_update_like'.tr()),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _handleShare(Map<String, dynamic> post) async {
    final bool isSteamNews = post['is_steam_news'] == true;
    try {
      if (isSteamNews) {
        await AppShareService.shareNews(
          title: (post['title'] ?? 'Gaming News').toString(),
          description: (post['description'] ?? post['short_description'] ?? post['content'] ?? '').toString(),
          gameName: (post['game_name'] ?? post['category'] ?? 'Gaming').toString(),
          sourceUrl: (post['source_url'] ?? '').toString(),
        );
      } else {
        final content = (post['content'] ?? '').toString();
        final postUserId = post['user_id']?.toString() ?? '';
        final userProfile = userProfiles[postUserId];
        final username = userProfile?['username'] ?? post['username'] ?? 'gamer';
        final gameTag = (post['game_tag'] ?? post['game'] ?? 'Gaming').toString();
        final videoUrl = (post['video_url'] ?? post['video'])?.toString();
        final imageUrl = _resolvePostImage(post);

        await AppShareService.sharePost(
          authorName: username,
          username: username,
          content: content,
          gameTag: gameTag,
          videoUrl: videoUrl,
          imageUrl: imageUrl.isNotEmpty ? imageUrl : null,
        );
      }
    } catch (e) {
      debugPrint('Share error: $e');
    }
  }

  void _showRepostSheet(Map<String, dynamic> post) {
    final postId = post['id']?.toString() ?? '';
    if (postId.isEmpty) return;

    if (currentUserId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('err_login_required_post'.tr()),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final bool isReposted = repostedPostIds.contains(postId);

    showModalBottomSheet(
      context: context,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: ThemeService.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              if (isReposted)
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.red.withOpacity(0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.repeat_rounded, color: Colors.red, size: 22),
                  ),
                  title: const Text(
                    'Undo Repost',
                    style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red),
                  ),
                  subtitle: Text(
                    'Remove this repost from your feed',
                    style: TextStyle(color: ThemeService.textSecondary, fontSize: 12),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _handleUndoRepost(post);
                  },
                )
              else
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF00FF88).withOpacity(0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.repeat_rounded, color: Color(0xFF00FF88), size: 22),
                  ),
                  title: Text(
                    'Repost',
                    style: TextStyle(fontWeight: FontWeight.bold, color: ThemeService.textPrimary),
                  ),
                  subtitle: Text(
                    'Instantly share this post to your feed',
                    style: TextStyle(color: ThemeService.textSecondary, fontSize: 12),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _handleInstantRepost(post);
                  },
                ),
              const Divider(height: 1),
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1877F2).withOpacity(0.12),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.edit_note_rounded, color: Color(0xFF1877F2), size: 22),
                ),
                title: Text(
                  'Quote Repost',
                  style: TextStyle(fontWeight: FontWeight.bold, color: ThemeService.textPrimary),
                ),
                subtitle: Text(
                  'Add your own thoughts or caption before reposting',
                  style: TextStyle(color: ThemeService.textSecondary, fontSize: 12),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _openQuoteRepostDialog(post);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Future<Map<String, String>> _resolveRepostContentAndImage(Map<String, dynamic> post) async {
    final postId = post['id']?.toString() ?? '';
    final bool isSteamNews = post['is_steam_news'] == true;
    final bool isUrduActive = LanguageService.isUrdu;

    String content = (post['content'] ?? post['title'] ?? '').toString();
    if (isUrduActive && isSteamNews) {
      final cached = UrduNewsContent.getCachedUrduTitle(postId) ?? post['title_ur']?.toString() ?? '';
      if (cached.isNotEmpty) {
        content = cached;
      } else {
        try {
          final enText = (post['title'] ?? post['content'] ?? '').toString();
          if (enText.isNotEmpty) {
            final translated = await TranslationService.translateSingle(enText, 'ur');
            if (translated.isNotEmpty) {
              content = translated;
              UrduNewsContent.globalUrduCache['t_$postId'] = translated;
            }
          }
        } catch (_) {}
      }
    }

    final String image = isSteamNews
        ? (post['image_url'] ??
                post['imageUrl'] ??
                post['media_url'] ??
                post['thumbnail'] ??
                post['urlToImage'] ??
                _resolvePostImage(post))
            .toString()
            .trim()
        : _resolvePostImage(post);

    return {'content': content, 'image': image};
  }

  Future<void> _handleInstantRepost(Map<String, dynamic> post) async {
    final postId = post['id']?.toString() ?? '';
    if (postId.isEmpty) return;

    final postUserId = post['user_id']?.toString() ?? '';
    final userProfile = userProfiles[postUserId];
    final bool isSteamNews = post['is_steam_news'] == true;
    final originalAuthorName = isSteamNews
        ? 'Steam Gaming News 🎮'
        : (userProfile?['username'] ?? post['username'] ?? 'gamer');
    final originalAuthorAvatar = isSteamNews
        ? ''
        : (userProfile?['avatar_url'] ?? post['user_avatar'] ?? '').toString();

    final resolved = await _resolveRepostContentAndImage(post);
    final originalContent = resolved['content']!;
    final originalImage = resolved['image']!;
    final String? cleanOrigImg = originalImage.isNotEmpty ? originalImage : null;
    final originalGame = (post['game'] ?? post['game_tag'] ?? 'BGMI').toString();

    setState(() {
      repostedPostIds.add(postId);
      final curCount = (post['reposts_count'] as num?)?.toInt() ?? (post['shares_count'] as num?)?.toInt() ?? 0;
      post['reposts_count'] = curCount + 1;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Row(
          children: [
            Icon(Icons.repeat_rounded, color: Color(0xFF00FF88), size: 20),
            SizedBox(width: 8),
            Text('Reposted to your feed! 🔁'),
          ],
        ),
        backgroundColor: Color(0xFF1F2937),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 2),
      ),
    );

    try {
      _suppressNextFeedRefresh = true;
      final newPostId = await GamerSocialService().createRepost(
        originalPostId: postId,
        originalAuthorId: postUserId,
        originalAuthorUsername: originalAuthorName,
        originalAuthorAvatar: originalAuthorAvatar,
        originalContent: originalContent,
        originalImageUrl: cleanOrigImg,
        originalGame: originalGame,
        quoteText: null,
      );

      if (newPostId.isNotEmpty && mounted) {
        final newRepostItem = <String, dynamic>{
          'id': newPostId,
          'user_id': currentUserId,
          'username': currentUsername,
          'display_name': currentUsername,
          'user_avatar': currentAvatarUrl,
          'content': originalContent,
          'image_url': cleanOrigImg,
          'media_url': cleanOrigImg,
          'game': originalGame,
          'likes_count': 0,
          'comments_count': 0,
          'reposts_count': 0,
          'created_at': DateTime.now().toIso8601String(),
          'is_repost': true,
          'repost_of_id': postId,
          'repost_type': 'instant',
          'original_author_id': postUserId,
          'original_author_username': originalAuthorName,
          'original_author_avatar': originalAuthorAvatar,
          'original_content': originalContent,
          'original_image_url': cleanOrigImg,
        };
        setState(() {
          posts.insert(0, newRepostItem);
          _globalCachedFeed = List<Map<String, dynamic>>.from(posts);
          _globalFeedCacheTime = DateTime.now();
        });
      }
    } catch (e) {
      _suppressNextFeedRefresh = false;
      debugPrint('[Feed] Instant repost error: $e');
    }
  }

  Future<void> _handleUndoRepost(Map<String, dynamic> post) async {
    final postId = post['id']?.toString() ?? '';
    if (postId.isEmpty) return;

    setState(() {
      repostedPostIds.remove(postId);
      final curCount = (post['reposts_count'] as num?)?.toInt() ?? (post['shares_count'] as num?)?.toInt() ?? 0;
      if (curCount > 0) post['reposts_count'] = curCount - 1;
      posts.removeWhere((p) =>
          p['is_repost'] == true &&
          p['repost_of_id']?.toString() == postId &&
          p['user_id']?.toString() == currentUserId);
      _globalCachedFeed = List<Map<String, dynamic>>.from(posts);
      _globalFeedCacheTime = DateTime.now();
    });

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Repost removed'),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 2),
      ),
    );

    try {
      _suppressNextFeedRefresh = true;
      await GamerSocialService().undoRepost(
        originalPostId: postId,
        userId: currentUserId,
      );
    } catch (e) {
      _suppressNextFeedRefresh = false;
      debugPrint('[Feed] Undo repost error: $e');
    }
  }

  Future<void> _openQuoteRepostDialog(Map<String, dynamic> post) async {
    final quoteController = TextEditingController();
    final postId = post['id']?.toString() ?? '';
    final postUserId = post['user_id']?.toString() ?? '';
    final userProfile = userProfiles[postUserId];
    final bool isSteamNews = post['is_steam_news'] == true;
    final originalAuthorName = isSteamNews
        ? 'Steam Gaming News 🎮'
        : (userProfile?['username'] ?? post['username'] ?? 'gamer');
    final originalAuthorAvatar = isSteamNews
        ? ''
        : (userProfile?['avatar_url'] ?? post['user_avatar'] ?? '').toString();

    final resolved = await _resolveRepostContentAndImage(post);
    final originalContent = resolved['content']!;
    final originalImage = resolved['image']!;
    final originalGame = (post['game'] ?? post['game_tag'] ?? 'BGMI').toString();

    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          bool isSubmitting = false;

          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(context).viewInsets.bottom,
              top: 16,
              left: 16,
              right: 16,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        icon: Icon(Icons.close_rounded, color: ThemeService.textSecondary),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                      Text(
                        'Quote Repost',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF00FF88),
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                        ),
                        onPressed: isSubmitting
                            ? null
                            : () async {
                                final quoteText = quoteController.text.trim();
                                if (quoteText.isEmpty) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('Please add your thoughts or caption.')),
                                  );
                                  return;
                                }
                                setModalState(() => isSubmitting = true);
                                Navigator.pop(ctx);

                                setState(() {
                                  repostedPostIds.add(postId);
                                  final curCount = (post['reposts_count'] as num?)?.toInt() ??
                                      (post['shares_count'] as num?)?.toInt() ??
                                      0;
                                  post['reposts_count'] = curCount + 1;
                                });

                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Row(
                                      children: [
                                        Icon(Icons.repeat_rounded, color: Color(0xFF00FF88), size: 20),
                                        SizedBox(width: 8),
                                        Text('Quote repost shared to your feed! 🔁'),
                                      ],
                                    ),
                                    backgroundColor: Color(0xFF1F2937),
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );

                                try {
                                  _suppressNextFeedRefresh = true;
                                  final String? cleanOrigImg =
                                      originalImage.isNotEmpty ? originalImage : null;
                                  final newPostId = await GamerSocialService().createRepost(
                                    originalPostId: postId,
                                    originalAuthorId: postUserId,
                                    originalAuthorUsername: originalAuthorName,
                                    originalAuthorAvatar: originalAuthorAvatar,
                                    originalContent: originalContent,
                                    originalImageUrl: cleanOrigImg,
                                    originalGame: originalGame,
                                    quoteText: quoteText,
                                  );

                                  if (newPostId.isNotEmpty && mounted) {
                                    final newRepostItem = <String, dynamic>{
                                      'id': newPostId,
                                      'user_id': currentUserId,
                                      'username': currentUsername,
                                      'display_name': currentUsername,
                                      'user_avatar': currentAvatarUrl,
                                      'content': quoteText,
                                      'image_url': null,
                                      'media_url': null,
                                      'game': originalGame,
                                      'likes_count': 0,
                                      'comments_count': 0,
                                      'reposts_count': 0,
                                      'created_at': DateTime.now().toIso8601String(),
                                      'is_repost': true,
                                      'repost_of_id': postId,
                                      'repost_type': 'quote',
                                      'original_author_id': postUserId,
                                      'original_author_username': originalAuthorName,
                                      'original_author_avatar': originalAuthorAvatar,
                                      'original_content': originalContent,
                                      'original_image_url': cleanOrigImg,
                                    };
                                    setState(() {
                                      posts.insert(0, newRepostItem);
                                      _globalCachedFeed = List<Map<String, dynamic>>.from(posts);
                                      _globalFeedCacheTime = DateTime.now();
                                    });
                                  }
                                } catch (e) {
                                  _suppressNextFeedRefresh = false;
                                  debugPrint('[Feed] Quote repost error: $e');
                                }
                              },
                        child: isSubmitting
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                              )
                            : const Text('Repost', style: TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                  const Divider(height: 1),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      GamerAvatar(
                        photoUrl: currentAvatarUrl,
                        displayName: currentUsername,
                        radius: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: quoteController,
                          maxLines: 4,
                          minLines: 2,
                          autofocus: true,
                          style: TextStyle(color: ThemeService.textPrimary, fontSize: 14),
                          decoration: InputDecoration(
                            hintText: 'Add your thoughts... (Apni raye likhein)',
                            hintStyle: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
                            border: InputBorder.none,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: ThemeService.cardSecondary,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: ThemeService.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            GamerAvatar(
                              photoUrl: originalAuthorAvatar,
                              displayName: originalAuthorName,
                              radius: 12,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '@$originalAuthorName',
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12.5,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        if (originalContent.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            originalContent,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: ThemeService.textSecondary, fontSize: 12.5),
                          ),
                        ],
                        if (originalImage.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: CachedNetworkImage(
                              imageUrl: originalImage,
                              height: 100,
                              width: double.infinity,
                              fit: BoxFit.cover,
                              errorWidget: (_, __, ___) => const SizedBox.shrink(),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _showComments(String postId, {bool isSteamNews = false}) {
    showFeedCommentsModal(
      context: context,
      targetId: postId,
      currentUserId: currentUserId,
      currentUsername: currentUsername,
      currentAvatarUrl: currentAvatarUrl,
      onCommentCountUpdated: (newCount) {
        if (!mounted) return;
        setState(() {
          final idx = posts.indexWhere((p) => p['id'].toString() == postId);
          if (idx != -1) {
            posts[idx]['comments_count'] = newCount;
          }
          if (_globalCachedFeed != null) {
            final gIdx = _globalCachedFeed!
                .indexWhere((p) => p['id'].toString() == postId);
            if (gIdx != -1) {
              _globalCachedFeed![gIdx]['comments_count'] = newCount;
            }
          }
        });
      },
    );
  }

  Future<void> _reportPost(String postId, String postContent, String postOwnerId) async {
    if (postOwnerId == currentUserId) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('err_cannot_report_own_post'.tr())),
      );
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('report_post_title'.tr(), style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold)),
        content: Text('report_post_desc'.tr(), style: TextStyle(color: ThemeService.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text('cancel'.tr(), style: TextStyle(color: ThemeService.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(c, true),
            child: Text('btn_report'.tr(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await SupabaseService.client.from('reports').insert({
        'reporter_id': currentUserId.isNotEmpty ? currentUserId : null,
        'reporter_username': currentUsername,
        'target_type': 'post',
        'target_id': postId,
        'target_content': postContent.length > 200 ? postContent.substring(0, 200) : postContent,
        'reason': 'reported_by_user'.tr(),
        'status': 'pending',
        'created_at': DateTime.now().toIso8601String(),
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('msg_post_reported_success'.tr()),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      debugPrint('[Feed] Report error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('err_report_failed'.tr(args: ['$e'])),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  void _showPostOptions(BuildContext context, String postId, String ownerId, {bool isSteamNews = false}) {
    if (isSteamNews) return;
    final isMyPost = ownerId == currentUserId;

    showModalBottomSheet(
      context: context,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: ThemeService.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 8),
            if (isMyPost)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title: Text(
                  'delete_post'.tr(),
                  style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold),
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  final confirm = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      backgroundColor: ThemeService.card,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      title: Text('Delete Post', style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold)),
                      content: Text(
                        'Are you sure you want to delete this post? This action cannot be undone.',
                        style: TextStyle(color: ThemeService.textSecondary),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(c, false),
                          child: Text('cancel'.tr(), style: TextStyle(color: ThemeService.textSecondary)),
                        ),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                          onPressed: () => Navigator.pop(c, true),
                          child: Text('delete'.tr(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                  );
                  if (confirm == true) {
                    // 1. Optimistically remove post immediately from UI list and caches
                    final int originalIdx =
                        posts.indexWhere((p) => p['id'].toString() == postId);
                    final Map<String, dynamic>? removedPost =
                        originalIdx != -1 ? Map<String, dynamic>.from(posts[originalIdx]) : null;

                    if (mounted) {
                      setState(() {
                        posts.removeWhere((p) => p['id'].toString() == postId);
                        _globalCachedFeed?.removeWhere((p) => p['id'].toString() == postId);
                      });
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('msg_post_deleted'.tr()), backgroundColor: Colors.green),
                      );
                    }

                    // 2. Run backend deletion in background; restore only if backend delete fails
                    () async {
                      try {
                        try {
                          await SupabaseService.client.from('likes').delete().eq('post_id', postId);
                        } catch (_) {}
                        try {
                          await SupabaseService.client.from('comments').delete().eq('post_id', postId);
                        } catch (_) {}

                        await SupabaseService.client.from('posts').delete().eq('id', postId);
                        GamerSocialService().invalidateFeedCache();
                      } catch (e) {
                        if (mounted && removedPost != null) {
                          setState(() {
                            if (!posts.any((p) => p['id'].toString() == postId)) {
                              final safeIdx = (originalIdx >= 0 && originalIdx <= posts.length)
                                  ? originalIdx
                                  : 0;
                              posts.insert(safeIdx, removedPost);
                            }
                          });
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('err_delete_failed'.tr(args: ['$e'])),
                              backgroundColor: Colors.red,
                            ),
                          );
                        }
                      }
                    }();
                  }
                },
              )
            else
              ListTile(
                leading: Icon(Icons.flag_outlined, color: ThemeService.textSecondary),
                title: Text('btn_report_post'.tr(), style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.w600)),
                onTap: () {
                  final targetPost = posts.firstWhere(
                    (p) => p['id'].toString() == postId,
                    orElse: () => <String, dynamic>{},
                  );
                  final content = (targetPost['content'] ?? '').toString();
                  Navigator.pop(ctx);
                  _reportPost(postId, content, ownerId);
                },
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  void _showCreatePost() {
    final textController = TextEditingController();
    File? selectedImage;
    bool isPosting = false;

    void clearModalComposerState() {
      selectedImage = null;
      textController.clear();
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (context, setSheetState) {
          Future<void> pickImage(ImageSource source) async {
            try {
              final picker = ImagePicker();
              final picked = await picker.pickImage(
                source: source,
                maxWidth: 1080,
                maxHeight: 1080,
                imageQuality: 78,
              );
              if (picked != null) {
                final compressed = await ImageCompressionService.compressPostImage(
                  File(picked.path),
                );
                setSheetState(() => selectedImage = compressed);
              }
            } catch (e) {
              debugPrint('Error picking image: $e');
            }
          }

          return Padding(
            padding: EdgeInsets.only(
              left: 16,
              right: 16,
              top: 16,
              bottom: MediaQuery.of(context).viewInsets.bottom + 16,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      GamerAvatar(
                        photoUrl: _resolveCurrentUserAvatarUrl(),
                        displayName: _resolveCurrentUsername(),
                        radius: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _resolveCurrentUsername(),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: ThemeService.textPrimary,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.close_rounded, color: ThemeService.textSecondary),
                        tooltip: 'cancel'.tr(),
                        onPressed: isPosting
                            ? null
                            : () {
                                clearModalComposerState();
                                Navigator.pop(sheetCtx);
                              },
                      ),
                      const SizedBox(width: 4),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF1877F2),
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        ),
                        onPressed: isPosting
                            ? null
                            : () async {
                                final text = textController.text.trim();
                                final File? imageToUpload = selectedImage;
                                if (text.isEmpty && imageToUpload == null) return;

                                if (currentUserId.isEmpty || !_uuidRegex.hasMatch(currentUserId)) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('err_login_required_post'.tr()),
                                      backgroundColor: Colors.red,
                                    ),
                                  );
                                  return;
                                }

                                setSheetState(() => isPosting = true);

                                try {
                                  String? uploadedImageUrl;
                                  if (imageToUpload != null) {
                                    final rawUploaded = await R2StorageService().uploadImage(
                                      file: imageToUpload,
                                      userId: currentUserId,
                                    );
                                    if (rawUploaded.trim().isEmpty) {
                                      throw Exception('Image upload failed: Empty URL returned');
                                    }
                                    uploadedImageUrl = rawUploaded.trim();
                                  } else {
                                    uploadedImageUrl = null;
                                  }

                                  final nowIso = DateTime.now().toUtc().toIso8601String();
                                  final insertPayload = <String, dynamic>{
                                    'content': text,
                                    'user_id': currentUserId,
                                    'username': currentUsername,
                                    'image_url': uploadedImageUrl,
                                    'media_url': uploadedImageUrl,
                                    'video_url': null,
                                    'likes_count': 0,
                                    'comments_count': 0,
                                    'created_at': nowIso,
                                  };

                                  final insertedRecord = await SupabaseService.client
                                      .from('posts')
                                      .insert(insertPayload)
                                      .select()
                                      .maybeSingle();

                                  final Map<String, dynamic> newPost = insertedRecord != null
                                      ? _sanitizeCommunityPostMap({
                                          ...Map<String, dynamic>.from(insertedRecord),
                                          'image_url': uploadedImageUrl,
                                          'media_url': uploadedImageUrl,
                                          'is_steam_news': false,
                                        })
                                      : _sanitizeCommunityPostMap({
                                          ...insertPayload,
                                          'id': 'temp_${DateTime.now().millisecondsSinceEpoch}',
                                          'is_steam_news': false,
                                        });

                                  clearModalComposerState();

                                  ProfileService().invalidateCache(currentUserId);
                                  GamerSocialService().invalidateFeedCache();

                                  if (sheetCtx.mounted) Navigator.pop(sheetCtx);

                                  if (mounted) {
                                    setState(() {
                                      posts.removeWhere((p) => p['id'] == newPost['id']);
                                      posts.insert(0, newPost);
                                      userProfiles[currentUserId] = {
                                        'id': currentUserId,
                                        'username': _resolveCurrentUsername(),
                                        'avatar_url': _resolveCurrentUserAvatarUrl(),
                                      };
                                      _globalCachedFeed = List<Map<String, dynamic>>.from(posts);
                                      _globalFeedCacheTime = DateTime.now();
                                    });

                                    try {
                                      final prefs = await SharedPreferences.getInstance();
                                      await prefs.setString(_feedCachePrefsKey, jsonEncode(posts));
                                    } catch (_) {}

                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('msg_post_created'.tr()),
                                        backgroundColor: const Color(0xFF1877F2),
                                      ),
                                    );
                                  }
                                } catch (e) {
                                  debugPrint('Error creating post: $e');
                                  if (sheetCtx.mounted) {
                                    setSheetState(() => isPosting = false);
                                  }
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('err_publish_failed'.tr(args: ['$e'])),
                                        backgroundColor: Colors.red,
                                      ),
                                    );
                                  }
                                }
                              },
                        child: isPosting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : Text('btn_post'.tr(), style: const TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: textController,
                    autofocus: true,
                    maxLines: 4,
                    minLines: 2,
                    style: TextStyle(color: ThemeService.textPrimary, fontSize: 16),
                    decoration: InputDecoration(
                      hintText: "What's on your mind?",
                      hintStyle: TextStyle(color: ThemeService.textSecondary, fontSize: 16),
                      border: InputBorder.none,
                    ),
                  ),
                  if (selectedImage != null) ...[
                    const SizedBox(height: 10),
                    Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.file(
                            selectedImage!,
                            width: double.infinity,
                            height: 220,
                            fit: BoxFit.cover,
                          ),
                        ),
                        Positioned(
                          top: 8,
                          right: 8,
                          child: GestureDetector(
                            onTap: () => setSheetState(() => selectedImage = null),
                            child: Container(
                              padding: const EdgeInsets.all(5),
                              decoration: const BoxDecoration(
                                color: Colors.black54,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.close, color: Colors.white, size: 18),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  Divider(color: ThemeService.border, height: 1),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Text(
                        'Add to your post',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.photo_library_rounded, color: Color(0xFF00C853)),
                        tooltip: 'Gallery',
                        onPressed: isPosting ? null : () => pickImage(ImageSource.gallery),
                      ),
                      IconButton(
                        icon: const Icon(Icons.camera_alt_rounded, color: Color(0xFF1877F2)),
                        tooltip: 'Camera',
                        onPressed: isPosting ? null : () => pickImage(ImageSource.camera),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ).whenComplete(clearModalComposerState);
  }

  Widget _buildTournamentAnnouncementBanner() {
    if (!GamerFeedScreen.isAnnouncementActive(_announcement)) {
      return const SizedBox.shrink();
    }

    final title = (_announcement!['title'] ?? '').toString().trim();
    final message = (_announcement!['message'] ?? '').toString().trim();
    if (title.isEmpty && message.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.fromLTRB(10, 8, 10, 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            const Color(0xFF161A22),
            const Color(0xFF00FF88).withOpacity(0.12),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF00FF88).withOpacity(0.5), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF00FF88).withOpacity(0.08),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: const Color(0xFF00FF88).withOpacity(0.2),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.campaign_rounded, color: Color(0xFF00FF88), size: 24),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFD700).withOpacity(0.2),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: const Color(0xFFFFD700).withOpacity(0.6)),
                  ),
                  child: const Text(
                    'ANNOUNCEMENT 🏆',
                    style: TextStyle(
                      color: Color(0xFFFFD700),
                      fontSize: 9.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  title,
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold),
                ),
                if (message.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    message,
                    style: TextStyle(color: Colors.white.withOpacity(0.85), fontSize: 13, height: 1.3),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatTimeAgo(dynamic raw) {
    if (raw == null) return 'time_just_now'.tr();
    DateTime? dt;
    if (raw is DateTime) {
      dt = raw.toLocal();
    } else if (raw is String) {
      final s = raw.trim();
      if (s.isEmpty) return 'time_just_now'.tr();
      final parsed = DateTime.tryParse(s);
      if (parsed != null) {
        if (!s.endsWith('Z') && !s.contains('+') && !RegExp(r'T\d{2}:\d{2}:\d{2}.*-').hasMatch(s)) {
          final asUtc = DateTime.tryParse('${s}Z');
          dt = (asUtc ?? parsed).toLocal();
        } else {
          dt = parsed.toLocal();
        }
      }
    }
    if (dt == null) return 'time_just_now'.tr();

    final now = DateTime.now();
    var diff = now.difference(dt);

    if (diff.isNegative) {
      final tzOffset = now.timeZoneOffset;
      if (tzOffset.inMinutes > 0 && diff.inMinutes <= -5) {
        final candidateDt = dt.subtract(tzOffset);
        final candidateDiff = now.difference(candidateDt);
        if (!candidateDiff.isNegative || candidateDiff.inSeconds >= -120) {
          dt = candidateDt;
          diff = candidateDiff.isNegative ? Duration.zero : candidateDiff;
        }
      }
      if (diff.isNegative) {
        if (diff.inSeconds >= -180) {
          return 'time_just_now'.tr();
        } else {
          diff = Duration.zero;
        }
      }
    }

    return NewsImageResolver.formatRelativeTime(dt);
  }

  Future<void> _handlePullToRefresh() async {
    HapticFeedback.mediumImpact();
    if (mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
    }
    try {
      await Future.wait([
        _loadCurrentUserInfo(),
        _loadFeed(isPullToRefresh: true),
        _loadAnnouncement(force: true),
      ]);
      if (mounted) {
        HapticFeedback.lightImpact();
      }
    } catch (e) {
      debugPrint('[GamerFeed] Pull-to-refresh error: $e');
    }
  }

  Widget _buildEmptyFeedState() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ThemeService.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF1877F2).withOpacity(0.12),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.sports_esports_rounded, color: Color(0xFF1877F2), size: 40),
          ),
          const SizedBox(height: 16),
          Text(
            'No Gaming Updates Yet',
            style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.w900, fontSize: 16),
          ),
          const SizedBox(height: 6),
          Text(
            'Pull down to refresh or check back soon for fresh tournament and game news!',
            style: TextStyle(color: ThemeService.textSecondary, fontSize: 13, height: 1.4),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: _handlePullToRefresh,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('Refresh Feed'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF1877F2),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            ),
          ),
        ],
      ),
    );
  }

  // ── Feed Native Ad Placement Helpers ────────────────────────────────────────
  // First Native Ad after the first 2 posts, then 1 Native Ad after every 4 posts.
  static const int _firstNativeAdAfterPosts = 2;
  static const int _subsequentNativeAdInterval = 4;

  int _nativeAdCountForPosts(int postCount) {
    if (postCount < _firstNativeAdAfterPosts) return 0;
    return 1 + ((postCount - _firstNativeAdAfterPosts) ~/ _subsequentNativeAdInterval);
  }

  bool _isNativeAdFeedSlot(int feedIndex) {
    if (feedIndex < _firstNativeAdAfterPosts) return false;
    final int offset = feedIndex - _firstNativeAdAfterPosts;
    return offset % (_subsequentNativeAdInterval + 1) == 0;
  }

  int _nativeAdSlotNumber(int feedIndex) {
    return (feedIndex - _firstNativeAdAfterPosts) ~/ (_subsequentNativeAdInterval + 1);
  }

  int _postIndexForFeedSlot(int feedIndex) {
    if (feedIndex < _firstNativeAdAfterPosts) return feedIndex;
    final int adsBefore =
        1 + ((feedIndex - _firstNativeAdAfterPosts - 1) ~/ (_subsequentNativeAdInterval + 1));
    return feedIndex - adsBefore;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        final int visiblePostCount =
            posts.length < _visibleFeedCount ? posts.length : _visibleFeedCount;
        final int totalFeedItemsWithAds =
            visiblePostCount + _nativeAdCountForPosts(visiblePostCount);

        return Scaffold(
          backgroundColor: ThemeService.bg,
          appBar: AppBar(
            backgroundColor: ThemeService.appBarBg,
            elevation: ThemeService.isDarkMode ? 0 : 1,
            title: Text(
              'app_name'.tr(),
              style: const TextStyle(
                color: Color(0xFF1877F2),
                fontWeight: FontWeight.bold,
                fontSize: 22,
              ),
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.search_rounded, color: Color(0xFF1877F2), size: 26),
                tooltip: 'tooltip_search_gamers'.tr(),
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const UserSearchScreen()),
                  );
                },
              ),
              ValueListenableBuilder<int>(
                valueListenable: NotificationService().unreadCountNotifier,
                builder: (context, unreadCount, _) {
                  return IconButton(
                    tooltip: 'tooltip_notifications'.tr(),
                    icon: Badge(
                      isLabelVisible: unreadCount > 0,
                      label: Text(
                        '$unreadCount',
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                      backgroundColor: const Color(0xFFFF2D55),
                      child: Icon(
                        Icons.notifications_outlined,
                        color: ThemeService.textPrimary,
                        size: 26,
                      ),
                    ),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const NotificationsScreen()),
                      );
                    },
                  );
                },
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: RefreshIndicator(
            color: const Color(0xFF1877F2),
            backgroundColor: ThemeService.card,
            displacement: 40,
            strokeWidth: 2.8,
            onRefresh: _handlePullToRefresh,
            child: ListView.builder(
                    controller: _feedScrollController,
                    cacheExtent: 1800,
                    physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
                    itemCount: posts.isEmpty
                        ? 3
                        : totalFeedItemsWithAds +
                            2 +
                            (_isLoadingMoreFeed ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return _buildTournamentAnnouncementBanner();
                      }

                      if (index == 1) {
                        return InkWell(
                          onTap: _showCreatePost,
                          borderRadius: BorderRadius.circular(10),
                          child: Card(
                            margin: const EdgeInsets.all(8),
                            elevation: 0,
                            color: ThemeService.card,
                            surfaceTintColor: Colors.transparent,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(color: ThemeService.border),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              child: Row(
                                children: [
                                  GamerAvatar(
                                    key: ValueKey('feed_composer_avatar_${_resolveCurrentUserAvatarUrl()}'),
                                    photoUrl: _resolveCurrentUserAvatarUrl(),
                                    displayName: _resolveCurrentUsername(),
                                    radius: 20,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                      decoration: BoxDecoration(
                                        color: ThemeService.cardSecondary,
                                        borderRadius: BorderRadius.circular(20),
                                      ),
                                      child: Text(
                                        "What's on your mind?",
                                        style: TextStyle(color: ThemeService.textSecondary, fontSize: 14),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  const Icon(Icons.photo_library_rounded, color: Color(0xFF00C853), size: 22),
                                ],
                              ),
                            ),
                          ),
                        );
                      }

                      if (posts.isEmpty) {
                        if (isLoading) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(vertical: 72),
                            child: Center(
                              child: CircularProgressIndicator(color: Color(0xFF1877F2)),
                            ),
                          );
                        }
                        return _buildEmptyFeedState();
                      }

                      final int feedIndex = index - 2;
                      if (feedIndex >= totalFeedItemsWithAds) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 16),
                          child: Center(
                            child: SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Color(0xFF1877F2),
                              ),
                            ),
                          ),
                        );
                      }

                      if (_isNativeAdFeedSlot(feedIndex)) {
                        final int adSlot = _nativeAdSlotNumber(feedIndex);
                        return NativeAdWidget(
                          key: ValueKey('feed_native_ad_$adSlot'),
                          matchFeedCardStyle: true,
                          usePreloadPool: true,
                        );
                      }

                      final int postIndex = _postIndexForFeedSlot(feedIndex);
                      if (postIndex < 0 || postIndex >= visiblePostCount) {
                        return const SizedBox.shrink();
                      }
                      final post = posts[postIndex];
                      final postUserId = post['user_id']?.toString() ?? '';
                      final userProfile = userProfiles[postUserId];
                      final bool isSteamNews = post['is_steam_news'] == true;

                      final username = isSteamNews
                          ? (post['username'] ?? 'Steam Gaming News 🎮')
                          : (userProfile?['username'] ?? post['username'] ?? 'user_gamer'.tr());

                      final avatarUrl = isSteamNews
                          ? ''
                          : _resolveAvatarForUser(
                              postUserId,
                              fallbackAvatar: post['user_avatar']?.toString(),
                            );

                      final postId = post['id']?.toString() ?? '';
                      final isLiked = likedPostIds.contains(postId);

                      final String imageUrl = _resolvePostImage(post).trim();
                      final content = (post['content'] ?? '').toString();
                      final int rawLikesCount = (post['likes_count'] is num)
                          ? (post['likes_count'] as num).toInt()
                          : int.tryParse(post['likes_count']?.toString() ?? '0') ?? 0;
                      final int likesCount = (isLiked && rawLikesCount <= 0) ? 1 : rawLikesCount;
                      final int commentsCount = (post['comments_count'] is num)
                          ? (post['comments_count'] as num).toInt()
                          : int.tryParse(post['comments_count']?.toString() ?? '0') ?? 0;

                      final bool isReposted = repostedPostIds.contains(postId);
                      final int rawRepostsCount = (post['reposts_count'] is num)
                          ? (post['reposts_count'] as num).toInt()
                          : ((post['shares_count'] is num) ? (post['shares_count'] as num).toInt() : 0);
                      final int repostsCount = (isReposted && rawRepostsCount <= 0) ? 1 : rawRepostsCount;
                      final bool isRepost = post['is_repost'] == true || post['repost_of_id'] != null;
                      final String? repostType = post['repost_type']?.toString();
                      final String? origAuthorName = post['original_author_username']?.toString();
                      final String? origAuthorAvatar = post['original_author_avatar']?.toString();
                      final String? origContent = post['original_content']?.toString();
                      final String? rawOrigImage = post['original_image_url']?.toString().trim();
                      final bool isOrigSteamNews = post['original_author_id']?.toString() == 'system_steam' ||
                          (post['repost_of_id']?.toString().startsWith('steam_') ?? false);
                      final String? origImage = (rawOrigImage != null &&
                              rawOrigImage.isNotEmpty &&
                              rawOrigImage.toLowerCase() != 'null' &&
                              (rawOrigImage.startsWith('http://') || rawOrigImage.startsWith('https://')) &&
                              (isOrigSteamNews || !isFallbackGameArtUrl(rawOrigImage)))
                          ? rawOrigImage
                          : null;

                      return Card(
                        key: ValueKey('feed_card_$postId'),
                        margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 0),
                        elevation: 0,
                        color: ThemeService.card,
                        surfaceTintColor: Colors.transparent,
                        shape: Border(
                          top: BorderSide(color: ThemeService.border, width: 0.5),
                          bottom: BorderSide(color: ThemeService.border, width: 0.5),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (isRepost)
                              Padding(
                                padding: const EdgeInsets.only(left: 14, right: 14, top: 10, bottom: 2),
                                child: Row(
                                  children: [
                                    const Icon(Icons.repeat_rounded, size: 15, color: Color(0xFF00FF88)),
                                    const SizedBox(width: 6),
                                    Text(
                                      postUserId == currentUserId
                                          ? 'You reposted'
                                          : '${username.toString()} reposted',
                                      style: const TextStyle(
                                        color: Color(0xFF00FF88),
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ListTile(
                              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                              leading: GestureDetector(
                                onTap: () => _openUserProfile(postUserId, username.toString()),
                                child: isSteamNews
                                    ? Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF00FF88).withOpacity(0.15),
                                          shape: BoxShape.circle,
                                          border: Border.all(color: const Color(0xFF00FF88), width: 1),
                                        ),
                                        child: const Icon(Icons.sports_esports, color: Color(0xFF00FF88), size: 20),
                                      )
                                    : GamerAvatar(
                                        photoUrl: avatarUrl,
                                        displayName: username.toString(),
                                        radius: 20,
                                      ),
                              ),
                              title: GestureDetector(
                                onTap: () => _openUserProfile(postUserId, username.toString()),
                                child: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        username.toString(),
                                        style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 15,
                                          color: isSteamNews ? const Color(0xFF00FF88) : ThemeService.textPrimary,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (!isSteamNews && postUserId.trim().isNotEmpty)
                                      UserBlueTickBadge(
                                        userId: postUserId,
                                        size: 15,
                                        padding: const EdgeInsets.only(left: 4),
                                      ),
                                    if (isSteamNews) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF00FF88).withOpacity(0.2),
                                          borderRadius: BorderRadius.circular(4),
                                          border: Border.all(color: const Color(0xFF00FF88).withOpacity(0.5)),
                                        ),
                                        child: const Text(
                                          'OFFICIAL NEWS',
                                          style: TextStyle(
                                            color: Color(0xFF00FF88),
                                            fontSize: 9,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              subtitle: Text(
                                isSteamNews
                                    ? NewsImageResolver.formatArticleTime(post)
                                    : _formatTimeAgo(post['created_at']),
                                style: TextStyle(fontSize: 12, color: ThemeService.textSecondary),
                              ),
                              trailing: isSteamNews
                                  ? null
                                  : IconButton(
                                      icon: Icon(Icons.more_horiz, color: ThemeService.textSecondary),
                                      onPressed: () => _showPostOptions(
                                        context,
                                        postId,
                                        postUserId,
                                        isSteamNews: isSteamNews,
                                      ),
                                    ),
                            ),
                            if (isSteamNews && (post['title'] ?? '').toString().isNotEmpty)
                              UrduNewsContent(
                                key: ValueKey('urdu_news_$postId'),
                                newsId: postId,
                                title: post['title'].toString(),
                                description: (post['short_description'] ?? post['description'] ?? '').toString(),
                                titleUr: post['title_ur']?.toString(),
                                descriptionUr: post['description_ur']?.toString(),
                                onTap: () => _openNewsDetail(post),
                              )
                            else if (content.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                                child: Text(
                                  content,
                                  style: TextStyle(
                                    fontSize: 15,
                                    color: ThemeService.textPrimary,
                                    height: 1.3,
                                  ),
                                ),
                              ),
                            if (repostType == 'quote' && (origContent != null || origAuthorName != null))
                              Container(
                                margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: ThemeService.cardSecondary,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: ThemeService.border.withOpacity(0.8)),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        GamerAvatar(
                                          photoUrl: origAuthorAvatar ?? '',
                                          displayName: origAuthorName ?? 'gamer',
                                          radius: 12,
                                        ),
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: Text(
                                            '@${origAuthorName ?? "gamer"}',
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              color: ThemeService.textPrimary,
                                              fontSize: 12.5,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        if ((post['original_author_id'] ??
                                                post['orig_author_id'] ??
                                                '')
                                            .toString()
                                            .trim()
                                            .isNotEmpty)
                                          UserBlueTickBadge(
                                            userId: (post['original_author_id'] ??
                                                    post['orig_author_id'] ??
                                                    '')
                                                .toString(),
                                            size: 13,
                                            padding: const EdgeInsets.only(left: 3),
                                          ),
                                      ],
                                    ),
                                    if (origContent != null && origContent.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Text(
                                        origContent,
                                        maxLines: 4,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
                                      ),
                                    ],
                                    if (origImage != null && origImage.isNotEmpty) ...[
                                      const SizedBox(height: 8),
                                      GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () => _openImagePreview(context, origImage),
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(8),
                                          child: CachedNetworkImage(
                                            imageUrl: origImage,
                                            cacheKey: origImage,
                                            useOldImageOnUrlChange: true,
                                            memCacheWidth: 720,
                                            maxWidthDiskCache: 1080,
                                            height: 140,
                                            width: double.infinity,
                                            fit: BoxFit.cover,
                                            errorWidget: (_, __, ___) => const SizedBox.shrink(),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            if (imageUrl.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: GestureDetector(
                                  onTap: isSteamNews
                                      ? () => _openNewsDetail(post)
                                      : () => _openImagePreview(context, imageUrl),
                                  child: Container(
                                    width: double.infinity,
                                    constraints: const BoxConstraints(minHeight: 180, maxHeight: 420),
                                    color: ThemeService.cardSecondary,
                                    child: CachedNetworkImage(
                                      imageUrl: imageUrl,
                                      cacheKey: imageUrl,
                                      useOldImageOnUrlChange: true,
                                      memCacheWidth: 800,
                                      maxWidthDiskCache: 1080,
                                      width: double.infinity,
                                      fit: BoxFit.contain,
                                      filterQuality: FilterQuality.high,
                                      fadeInDuration: Duration.zero,
                                      fadeOutDuration: Duration.zero,
                                      placeholder: (context, url) => Container(
                                        height: 220,
                                        color: ThemeService.cardSecondary,
                                        child: const Center(
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Color(0xFF1877F2),
                                          ),
                                        ),
                                      ),
                                      errorWidget: (context, url, error) {
                                        if (!isSteamNews) return const SizedBox.shrink();
                                        final fallbackUrl = getGameFallbackImage(
                                          category: post['category']?.toString(),
                                          title: post['title']?.toString(),
                                          content: post['description']?.toString(),
                                          docId: post['id']?.toString(),
                                        );
                                        return CachedNetworkImage(
                                          imageUrl: fallbackUrl,
                                          cacheKey: fallbackUrl,
                                          useOldImageOnUrlChange: true,
                                          memCacheWidth: 800,
                                          maxWidthDiskCache: 1080,
                                          fit: BoxFit.cover,
                                          width: double.infinity,
                                          errorWidget: (_, __, ___) => const SizedBox.shrink(),
                                        );
                                      },
                                    ),
                                  ),
                                ),
                              ),
                            FeedEngagementSection(
                              key: ValueKey('engagement_$postId'),
                              targetId: postId,
                              currentUserId: currentUserId,
                              currentUsername: currentUsername,
                              currentAvatarUrl: currentAvatarUrl,
                              initialLikesCount: isSteamNews ? 0 : likesCount,
                              initialUserLiked: isSteamNews ? false : isLiked,
                              initialCommentsCount: commentsCount,
                              repostsCount: repostsCount,
                              isReposted: isReposted,
                              onRepostTap: () => _showRepostSheet(post),
                              onShareTap: () => _handleShare(post),
                              onReactionChanged: (summary) {
                                post['likes_count'] = summary.totalCount;
                                if (summary.userReaction != null) {
                                  likedPostIds.add(postId);
                                } else {
                                  likedPostIds.remove(postId);
                                }
                              },
                              onCommentCountChanged: (newCount) {
                                post['comments_count'] = newCount;
                                if (_globalCachedFeed != null) {
                                  final gIdx = _globalCachedFeed!.indexWhere(
                                    (p) => p['id'].toString() == postId,
                                  );
                                  if (gIdx != -1) {
                                    _globalCachedFeed![gIdx]['comments_count'] =
                                        newCount;
                                  }
                                }
                              },
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        );
      },
    );
  }
}

// ─────────────────────────── CommentSheet ───────────────────────────

class CommentSheet extends StatefulWidget {
  final String postId;
  final String currentUserId;
  final String currentUsername;
  final ValueChanged<int>? onCommentCountUpdated;

  const CommentSheet({
    super.key,
    required this.postId,
    required this.currentUserId,
    required this.currentUsername,
    this.onCommentCountUpdated,
  });

  @override
  State<CommentSheet> createState() => _CommentSheetState();
}

class _CommentSheetState extends State<CommentSheet> {
  static const int _commentsPageSize = 15;
  List<Map<String, dynamic>> comments = [];
  final TextEditingController _ctrl = TextEditingController();
  final ScrollController _commentsScrollController = ScrollController();
  bool _loading = true;
  bool _isLoadingMore = false;
  bool _hasMoreComments = true;
  int _commentsPage = 0;
  bool _isPosting = false;
  int _commentsCount = 0;

  static final RegExp _uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  @override
  void initState() {
    super.initState();
    _commentsScrollController.addListener(_onCommentsScroll);
    _loadComments();
  }

  void _onCommentsScroll() {
    if (!_commentsScrollController.hasClients) return;
    final pos = _commentsScrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 150 &&
        _hasMoreComments &&
        !_isLoadingMore &&
        !_loading) {
      _loadComments(loadMore: true);
    }
  }

  @override
  void dispose() {
    _commentsScrollController.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _loadComments({bool loadMore = false}) async {
    if (loadMore) {
      if (_isLoadingMore || !_hasMoreComments) return;
      setState(() => _isLoadingMore = true);
    } else {
      _commentsPage = 0;
      _hasMoreComments = true;
    }

    try {
      final int targetPage = loadMore ? _commentsPage + 1 : 0;
      final int start = targetPage * _commentsPageSize;
      final int end = start + _commentsPageSize - 1;

      List<dynamic> data;
      try {
        data = await SupabaseService.client
            .from('comments')
            .select('id, post_id, user_id, username, content, created_at')
            .eq('post_id', widget.postId)
            .order('created_at', ascending: true)
            .range(start, end);
      } catch (_) {
        data = await SupabaseService.client
            .from('comments')
            .select()
            .eq('post_id', widget.postId)
            .order('created_at', ascending: true)
            .range(start, end);
      }

      final list = List<Map<String, dynamic>>.from(data);
      if (list.length < _commentsPageSize) {
        _hasMoreComments = false;
      }
      _commentsPage = targetPage;

      final missingUserIds = list
          .where((c) => c['username'] == null || c['username'].toString().isEmpty)
          .map((c) => c['user_id']?.toString())
          .where((id) => id != null && id.isNotEmpty && _uuidRegex.hasMatch(id))
          .toSet()
          .toList();

      if (missingUserIds.isNotEmpty) {
        try {
          final usersData = await SupabaseService.client
              .from('users')
              .select('id, username')
              .inFilter('id', missingUserIds);

          final userMap = <String, String>{};
          for (final u in (usersData as List)) {
            if (u is Map<String, dynamic> && u['id'] != null) {
              userMap[u['id'].toString()] = (u['username'] ?? 'user_gamer'.tr()).toString();
            }
          }

          for (final c in list) {
            if (c['username'] == null || c['username'].toString().isEmpty) {
              final uid = c['user_id']?.toString();
              if (uid != null && userMap.containsKey(uid)) {
                c['username'] = userMap[uid];
              }
            }
          }
        } catch (e) {
          debugPrint('Comments user lookup error: $e');
        }
      }

      if (mounted) {
        setState(() {
          if (loadMore) {
            final existingIds = comments.map((c) => c['id']?.toString() ?? '').toSet();
            for (final c in list) {
              final cid = c['id']?.toString() ?? '';
              if (cid.isEmpty || !existingIds.contains(cid)) {
                comments.add(c);
              }
            }
          } else {
            comments = list;
          }
          _commentsCount = comments.length;
          _loading = false;
          _isLoadingMore = false;
        });
        widget.onCommentCountUpdated?.call(_commentsCount);
      }
    } catch (e) {
      debugPrint('Comments fetch error: $e');
      if (mounted) {
        setState(() {
          _loading = false;
          _isLoadingMore = false;
        });
      }
    }
  }

  Future<void> _submitComment() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _isPosting) return;

    if (widget.currentUserId.isEmpty || !_uuidRegex.hasMatch(widget.currentUserId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('err_login_to_comment'.tr())),
      );
      return;
    }

    setState(() => _isPosting = true);
    _ctrl.clear();

    try {
      bool inserted = false;
      try {
        await SupabaseService.client.from('comments').insert({
          'post_id': widget.postId,
          'user_id': widget.currentUserId,
          'content': text,
          'username': widget.currentUsername,
        });
        inserted = true;
      } catch (e) {
        debugPrint('Insert with username failed ($e), trying without...');
      }

      if (!inserted) {
        await SupabaseService.client.from('comments').insert({
          'post_id': widget.postId,
          'user_id': widget.currentUserId,
          'content': text,
        });
      }

      await _loadComments();

      try {
        await SupabaseService.client
            .from('posts')
            .update({'comments_count': _commentsCount})
            .eq('id', widget.postId);
      } catch (e) {
        debugPrint('Post comments_count update error: $e');
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('msg_comment_posted'.tr()),
            duration: const Duration(seconds: 2),
            backgroundColor: const Color(0xFF1877F2),
          ),
        );
      }
    } catch (e) {
      debugPrint('Comment insert error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('err_could_not_post_comment'.tr(args: ['$e']))),
        );
      }
    } finally {
      if (mounted) setState(() => _isPosting = false);
    }
  }

  Future<void> _reportComment(String commentId, String commentContent) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('report_comment_dialog_title'.tr(), style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold)),
        content: Text('report_comment_dialog_content'.tr(), style: TextStyle(color: ThemeService.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text('cancel'.tr(), style: TextStyle(color: ThemeService.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(c, true),
            child: Text('btn_report'.tr(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await SupabaseService.client.from('reports').insert({
        'reporter_id': widget.currentUserId.isNotEmpty ? widget.currentUserId : null,
        'reporter_username': widget.currentUsername,
        'target_type': 'comment',
        'target_id': commentId,
        'target_content': commentContent.length > 200 ? commentContent.substring(0, 200) : commentContent,
        'reason': 'reported_by_user'.tr(),
        'status': 'pending',
        'created_at': DateTime.now().toIso8601String(),
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('msg_comment_reported_success'.tr()),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      debugPrint('[Comment] Report error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('err_report_failed'.tr(args: ['$e'])),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  void _openCommentUserProfile(String userId) {
    if (userId.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => GamerProfileScreen(userId: userId)),
    );
  }

  void _showCommentOptions(Map<String, dynamic> comment, bool isMyComment) {
    showModalBottomSheet(
      context: context,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: ThemeService.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 8),
            if (isMyComment)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title: Text(
                  'btn_delete_comment'.tr(),
                  style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold),
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  final commentId = (comment['id'] ?? '').toString();
                  if (commentId.isEmpty) return;
                  try {
                    await SupabaseService.client.from('comments').delete().eq('id', commentId);
                    await _loadComments();
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('msg_comment_deleted'.tr()), backgroundColor: Colors.green),
                      );
                    }
                  } catch (e) {
                    debugPrint('[Comment] Delete error: $e');
                  }
                },
              )
            else
              ListTile(
                leading: Icon(Icons.flag_outlined, color: ThemeService.textSecondary),
                title: Text('btn_report_comment'.tr(), style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.w600)),
                onTap: () {
                  Navigator.pop(ctx);
                  final commentId = (comment['id'] ?? '').toString();
                  final commentContent = (comment['content'] ?? '').toString();
                  _reportComment(commentId, commentContent);
                },
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return Container(
          color: ThemeService.card,
          child: Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
            child: SizedBox(
              height: 500,
              child: Column(
                children: [
                  const SizedBox(height: 12),
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: ThemeService.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'sheet_comments_title'.tr(),
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: ThemeService.textPrimary,
                    ),
                  ),
                  Divider(color: ThemeService.border),
                  Expanded(
                    child: _loading
                        ? const Center(child: CircularProgressIndicator())
                        : comments.isEmpty
                            ? Center(
                                child: Text(
                                  'no_comments_yet'.tr(),
                                  style: TextStyle(color: ThemeService.textSecondary),
                                ),
                              )
                            : ListView.builder(
                                controller: _commentsScrollController,
                                itemCount: comments.length + (_isLoadingMore ? 1 : 0),
                                itemBuilder: (_, i) {
                                  if (i >= comments.length) {
                                    return const Padding(
                                      padding: EdgeInsets.symmetric(vertical: 12),
                                      child: Center(
                                        child: SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(strokeWidth: 2),
                                        ),
                                      ),
                                    );
                                  }
                                  final c = comments[i];
                                  final username = (c['username'] ?? 'user_gamer'.tr()).toString();
                                  final content = (c['content'] ?? '').toString();
                                  final commentUserId = (c['user_id'] ?? '').toString();
                                  final isMyComment = commentUserId == widget.currentUserId;

                                  return InkWell(
                                    onLongPress: () => _showCommentOptions(c, isMyComment),
                                    child: ListTile(
                                      leading: GestureDetector(
                                        onTap: () => _openCommentUserProfile(commentUserId),
                                        child: CircleAvatar(
                                          radius: 16,
                                          backgroundColor: ThemeService.cardSecondary,
                                          child: Icon(Icons.person, size: 18, color: ThemeService.textPrimary),
                                        ),
                                      ),
                                      title: GestureDetector(
                                        onTap: () => _openCommentUserProfile(commentUserId),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Flexible(
                                              child: Text(
                                                username,
                                                style: TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 13,
                                                  color: ThemeService.textPrimary,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            if (commentUserId.trim().isNotEmpty)
                                              UserBlueTickBadge(
                                                userId: commentUserId,
                                                size: 13,
                                                padding: const EdgeInsets.only(left: 3),
                                              ),
                                          ],
                                        ),
                                      ),
                                      subtitle: Text(
                                        content,
                                        style: TextStyle(
                                          color: ThemeService.textSecondary,
                                          fontSize: 14,
                                        ),
                                      ),
                                      trailing: IconButton(
                                        icon: Icon(
                                          Icons.flag_outlined,
                                          size: 16,
                                          color: ThemeService.textSecondary,
                                        ),
                                        onPressed: () => _reportComment(
                                          (c['id'] ?? '').toString(),
                                          content,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _ctrl,
                            enabled: !_isPosting,
                            style: TextStyle(color: ThemeService.textPrimary),
                            decoration: InputDecoration(
                              hintText: 'write_comment_hint'.tr(),
                              hintStyle: TextStyle(color: ThemeService.textSecondary),
                              filled: true,
                              fillColor: ThemeService.cardSecondary,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(20),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _isPosting
                            ? const Padding(
                                padding: EdgeInsets.all(12),
                                child: SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Color(0xFF1877F2),
                                  ),
                                ),
                              )
                            : IconButton(
                                icon: const Icon(Icons.send, color: Color(0xFF1877F2)),
                                onPressed: _submitComment,
                              ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
