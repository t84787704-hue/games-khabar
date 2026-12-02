// ═══════════════════════════════════════════════════════════════════════════════
// EXACT DIFF:
// - Override post author avatar with live GamerAuthService().currentGamer?.photoUrl
//   or widget.user.photoUrl so posts always show the latest updated profile picture
// - Add `Add Post` button inside empty Posts state when `isOwnProfile == true`
// - Support `refreshVersion`, `onAddPostTap`, and `onPostsCountChanged` for live refresh
// ═══════════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import '../constants/gamer_theme.dart';
import '../models/gamer_post_model.dart';
import '../models/gamer_user_model.dart';
import '../services/gamer_auth_service.dart';
import '../services/gamer_social_service.dart';
import '../services/block_service.dart';
import '../services/profile_service.dart';
import '../services/theme_service.dart';
import '../widgets/post_card.dart';

/// PostsTab displays all posts for a user profile.
class PostsTab extends StatefulWidget {
  final GamerUser user;
  final bool isOwnProfile;
  final int refreshVersion;
  final VoidCallback? onAddPostTap;
  final ValueChanged<int>? onPostsCountChanged;
  final bool shrinkWrap;
  final ScrollController? parentScrollController;

  const PostsTab({
    super.key,
    required this.user,
    required this.isOwnProfile,
    this.refreshVersion = 0,
    this.onAddPostTap,
    this.onPostsCountChanged,
    this.shrinkWrap = false,
    this.parentScrollController,
  });

  @override
  State<PostsTab> createState() => _PostsTabState();
}

class _PostsTabState extends State<PostsTab>
    with AutomaticKeepAliveClientMixin {
  static const int _pageSize = 15;

  final _authService = GamerAuthService();
  final _blockService = BlockService();
  final _profileService = ProfileService();

  Set<String> _blockedIds = {};
  List<ProfileFeedItem> _posts = [];
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _hasMore = true;
  int _currentPage = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.parentScrollController?.addListener(_onParentScroll);
    _initData();
  }

  @override
  void didUpdateWidget(covariant PostsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.parentScrollController != widget.parentScrollController) {
      oldWidget.parentScrollController?.removeListener(_onParentScroll);
      widget.parentScrollController?.addListener(_onParentScroll);
    }
    if (oldWidget.user.uid != widget.user.uid) {
      _currentPage = 0;
      _hasMore = true;
      _loadInitialPosts(forceRefresh: false);
    } else if (oldWidget.refreshVersion != widget.refreshVersion) {
      _currentPage = 0;
      _hasMore = true;
      _loadInitialPosts(forceRefresh: true);
    }
  }

  @override
  void dispose() {
    widget.parentScrollController?.removeListener(_onParentScroll);
    super.dispose();
  }

  void _onParentScroll() {
    if (_isLoading || _isLoadingMore || !_hasMore) return;
    final ctrl = widget.parentScrollController;
    if (ctrl == null || !ctrl.hasClients) return;
    final pos = ctrl.position;
    if (pos.pixels >= pos.maxScrollExtent - 250) {
      _loadMorePosts();
    }
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (_isLoading || _isLoadingMore || !_hasMore) return false;
    if (notification.metrics.axis == Axis.vertical &&
        notification.metrics.pixels >=
            notification.metrics.maxScrollExtent - 250) {
      _loadMorePosts();
    }
    return false;
  }

  Future<void> _initData() async {
    final uid = _authService.currentUid ?? '';
    if (uid.isNotEmpty) {
      _blockedIds = await _blockService.getBlockedIds(uid);
    }
    await _loadInitialPosts(forceRefresh: false);
  }

  Future<void> _loadInitialPosts({bool forceRefresh = false}) async {
    if (!mounted) return;
    if (forceRefresh) {
      _profileService.invalidateCache(widget.user.uid);
    }
    setState(() {
      _isLoading = _posts.isEmpty;
      _currentPage = 0;
    });

    final fetched = await _profileService.fetchUserPostsPage(
      userId: widget.user.uid,
      page: 0,
      pageSize: _pageSize,
      forceRefresh: forceRefresh,
    );

    if (!mounted) return;
    setState(() {
      _posts = fetched;
      _isLoading = false;
      _hasMore = fetched.length >= _pageSize;
    });
    widget.onPostsCountChanged?.call(fetched.length);
  }

  Future<void> _loadMorePosts() async {
    if (_isLoading || _isLoadingMore || !_hasMore) return;
    setState(() => _isLoadingMore = true);

    final nextPage = _currentPage + 1;
    final fetched = await _profileService.fetchUserPostsPage(
      userId: widget.user.uid,
      page: nextPage,
      pageSize: _pageSize,
    );

    if (!mounted) return;
    setState(() {
      if (fetched.isNotEmpty) {
        final existingIds = _posts.map((e) => e.id).toSet();
        for (final item in fetched) {
          if (!existingIds.contains(item.id)) {
            _posts.add(item);
          }
        }
        _currentPage = nextPage;
      }
      _hasMore = fetched.length >= _pageSize;
      _isLoadingMore = false;
    });
    widget.onPostsCountChanged?.call(_posts.length);
  }

  Widget _buildEmptyPostsContent() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 64),
          Icon(
            Icons.post_add_rounded,
            color: ThemeService.textSecondary.withOpacity(0.75),
            size: 48,
          ),
          const SizedBox(height: 12),
          Text(
            widget.isOwnProfile
                ? 'You haven\'t posted anything yet.'
                : '@${widget.user.username} hasn\'t posted yet.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Share gameplay updates and squad room codes!',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: ThemeService.textSecondary.withOpacity(0.8),
              fontSize: 12.5,
            ),
          ),
          if (widget.isOwnProfile && widget.onAddPostTap != null) ...[
            const SizedBox(height: 20),
            Center(
              child: ElevatedButton.icon(
                onPressed: widget.onAddPostTap,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1877F2),
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.add_box_rounded, size: 19),
                label: const Text(
                  'Add Post',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13.5,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 64),
        ],
      ),
    );
  }

  GamerPost _resolveGamerPost(ProfileFeedItem item) {
    final currentGamer = _authService.currentGamer;
    final isCurrentUserPost = widget.isOwnProfile ||
        (currentGamer != null &&
            (item.userId == currentGamer.uid ||
                (item.username.isNotEmpty &&
                    item.username.toLowerCase() ==
                        currentGamer.username.toLowerCase())));

    final effectiveAvatar = isCurrentUserPost &&
            (currentGamer?.photoUrl.isNotEmpty == true)
        ? currentGamer!.photoUrl
        : (widget.user.photoUrl.isNotEmpty &&
                (item.userId == widget.user.uid ||
                    (item.username.isNotEmpty &&
                        item.username.toLowerCase() ==
                            widget.user.username.toLowerCase()))
            ? widget.user.photoUrl
            : item.userPhoto);

    return (item.originalPost != null)
        ? item.originalPost!.copyWith(userPhoto: effectiveAvatar)
        : GamerPost(
            postId: item.id,
            userId: item.userId,
            username: item.username,
            displayName: item.displayName,
            userPhoto: effectiveAvatar,
            text: item.text,
            imageUrl: item.mediaUrl,
            gameTag: item.gameTag,
            likesCount: item.likesCount,
            commentsCount: item.commentsCount,
            repostsCount: item.sharesCount,
            isVerified: item.isVerified,
            createdAt: item.createdAt,
          );
  }

  Future<void> _handleDeletePostOptimistically(ProfileFeedItem item) async {
    final postId = item.id.trim();
    if (postId.isEmpty) return;

    final int originalIndex = _posts.indexWhere((p) => p.id == postId);
    if (originalIndex == -1) return;
    final ProfileFeedItem removedItem = _posts[originalIndex];

    // 1. Immediately remove from UI list & cache without waiting on backend
    setState(() {
      _posts.removeAt(originalIndex);
    });
    _profileService.removePostFromCache(postId, widget.user.uid);
    widget.onPostsCountChanged?.call(_posts.length);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Post deleted'),
          backgroundColor: Color(0xFF2E7D32),
          duration: Duration(seconds: 2),
        ),
      );
    }

    // 2. Perform backend deletion in background; restore only if backend delete fails
    try {
      await GamerSocialService().deletePostStrict(
        postId: postId,
        userId: item.userId,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          if (!_posts.any((p) => p.id == postId)) {
            final insertIdx = originalIndex.clamp(0, _posts.length);
            _posts.insert(insertIdx, removedItem);
          }
        });
        _profileService.restorePostToCache(
          removedItem,
          originalIndex,
          widget.user.uid,
        );
        widget.onPostsCountChanged?.call(_posts.length);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not delete post: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    if (_isLoading) {
      if (widget.shrinkWrap) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 64),
          child: Center(
            child: CircularProgressIndicator(color: Color(0xFF1877F2)),
          ),
        );
      }
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 80),
          Center(
            child: CircularProgressIndicator(color: Color(0xFF1877F2)),
          ),
        ],
      );
    }

    // Filter out blocked users' posts
    final items = _posts.where((item) {
      final itemUid = item.userId.toString();
      if (widget.isOwnProfile &&
          itemUid == (_authService.currentUid ?? '')) {
        return true;
      }
      return !_blockedIds.contains(itemUid);
    }).toList();

    if (items.isEmpty) {
      if (widget.shrinkWrap) {
        return _buildEmptyPostsContent();
      }
      return RefreshIndicator(
        color: GamerTheme.accentGreen,
        onRefresh: () => _loadInitialPosts(forceRefresh: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            _buildEmptyPostsContent(),
          ],
        ),
      );
    }

    if (widget.shrinkWrap) {
      return ListView.builder(
        shrinkWrap: true,
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: items.length + (_isLoadingMore ? 1 : 0),
        padding: const EdgeInsets.only(top: 8, bottom: 32),
        itemBuilder: (context, index) {
          if (index >= items.length) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: GamerTheme.accentBlue,
                  ),
                ),
              ),
            );
          }
          final item = items[index];
          return PostCard(
            key: ValueKey('profile_post_${item.id}'),
            post: _resolveGamerPost(item),
            onDeleteTap: () => _handleDeletePostOptimistically(item),
          );
        },
      );
    }

    return RefreshIndicator(
      color: GamerTheme.accentGreen,
      onRefresh: () => _loadInitialPosts(forceRefresh: true),
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: ListView.builder(
          key: PageStorageKey<String>('profile_posts_list_${widget.user.uid}'),
          physics: const AlwaysScrollableScrollPhysics(),
          itemCount: items.length + (_isLoadingMore ? 1 : 0),
          padding: const EdgeInsets.only(top: 8, bottom: 32),
          itemBuilder: (context, index) {
            if (index >= items.length) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: GamerTheme.accentBlue,
                    ),
                  ),
                ),
              );
            }
            final item = items[index];
            return PostCard(
              key: ValueKey('profile_post_${item.id}'),
              post: _resolveGamerPost(item),
              onDeleteTap: () => _handleDeletePostOptimistically(item),
            );
          },
        ),
      ),
    );
  }
}