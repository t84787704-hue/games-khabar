import 'dart:async';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/feed_reaction_model.dart';
import '../screens/gamer_profile_screen.dart';
import '../services/feed_reaction_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import 'gamer_avatar.dart';

/// Compact number formatter for reaction/comment counters (e.g., 1.2K, 3.4M).
String formatEngagementCount(int count) {
  if (count >= 1000000) {
    final v = count / 1000000;
    return '${v.toStringAsFixed(v >= 10 ? 0 : 1)}M';
  }
  if (count >= 1000) {
    final v = count / 1000;
    return '${v.toStringAsFixed(v >= 10 ? 0 : 1)}K';
  }
  return '$count';
}

/// Facebook-style inline feed engagement bar:
/// Single cleanly aligned action row with Like (showing active reaction icon
/// + inline count pill right beside Like; tap to toggle, tap count pill for
/// Reaction Breakdown modal, long-press or desktop hover for the 6-emoji
/// picker), Comment (with inline count), Repost, and Share.
class FeedEngagementSection extends StatefulWidget {
  final String targetId;
  final String currentUserId;
  final String currentUsername;
  final String currentAvatarUrl;
  final int initialLikesCount;
  final bool initialUserLiked;
  final int initialCommentsCount;
  final int repostsCount;
  final bool isReposted;
  final VoidCallback? onRepostTap;
  final VoidCallback onShareTap;
  final VoidCallback? onCommentTapOverride;
  final ValueChanged<FeedReactionSummary>? onReactionChanged;
  final ValueChanged<int>? onCommentCountChanged;

  const FeedEngagementSection({
    super.key,
    required this.targetId,
    required this.currentUserId,
    required this.currentUsername,
    this.currentAvatarUrl = '',
    this.initialLikesCount = 0,
    this.initialUserLiked = false,
    this.initialCommentsCount = 0,
    this.repostsCount = 0,
    this.isReposted = false,
    this.onRepostTap,
    required this.onShareTap,
    this.onCommentTapOverride,
    this.onReactionChanged,
    this.onCommentCountChanged,
  });

  @override
  State<FeedEngagementSection> createState() => _FeedEngagementSectionState();
}

class _FeedEngagementSectionState extends State<FeedEngagementSection> {
  final GlobalKey _likeButtonKey = GlobalKey();
  OverlayEntry? _pickerOverlay;
  Timer? _hoverOpenTimer;
  Timer? _hoverCloseTimer;
  bool _isHoveringTrigger = false;
  bool _isHoveringPicker = false;

  ValueNotifier<FeedReactionSummary> get _reactionNotifier =>
      FeedReactionService.instance.notifierFor(
        widget.targetId,
        seedLegacyLikesCount: widget.initialLikesCount,
        seedLegacyUserLiked: widget.initialUserLiked,
      );

  ValueNotifier<int> get _commentCountNotifier =>
      FeedReactionService.instance.commentCountNotifierFor(
        widget.targetId,
        seedCount: widget.initialCommentsCount,
      );

  @override
  void dispose() {
    _hoverOpenTimer?.cancel();
    _hoverCloseTimer?.cancel();
    _dismissPicker();
    super.dispose();
  }

  void _dismissPicker() {
    _pickerOverlay?.remove();
    _pickerOverlay = null;
    _isHoveringPicker = false;
  }

  bool _ensureSignedIn() {
    if (widget.currentUserId.isNotEmpty) return true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('err_login_to_like'.tr())),
    );
    return false;
  }

  Future<void> _handleQuickLikeTap() async {
    _dismissPicker();
    if (!_ensureSignedIn()) return;
    HapticFeedback.selectionClick();
    final ok = await FeedReactionService.instance.toggleQuickLike(
      targetId: widget.targetId,
      userId: widget.currentUserId,
      username: widget.currentUsername,
      avatarUrl: widget.currentAvatarUrl,
    );
    if (!mounted) return;
    widget.onReactionChanged?.call(_reactionNotifier.value);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('err_could_not_update_like'.tr()),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _handleSelectReaction(FeedReactionType reaction) async {
    _dismissPicker();
    if (!_ensureSignedIn()) return;
    HapticFeedback.lightImpact();
    final current = _reactionNotifier.value.userReaction;
    final next = current == reaction ? null : reaction;
    final ok = await FeedReactionService.instance.setReaction(
      targetId: widget.targetId,
      reaction: next,
      userId: widget.currentUserId,
      username: widget.currentUsername,
      avatarUrl: widget.currentAvatarUrl,
    );
    if (!mounted) return;
    widget.onReactionChanged?.call(_reactionNotifier.value);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('err_could_not_update_like'.tr()),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  void _showReactionPicker({bool fromHover = false}) {
    if (_pickerOverlay != null) return;
    final renderObject = _likeButtonKey.currentContext?.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return;
    final overlay = Overlay.of(context);
    final Offset anchorPos = renderObject.localToGlobal(Offset.zero);
    final Size anchorSize = renderObject.size;

    if (!fromHover) {
      HapticFeedback.mediumImpact();
    }

    _pickerOverlay = OverlayEntry(
      builder: (ctx) => _ReactionPickerOverlay(
        anchorPosition: anchorPos,
        anchorSize: anchorSize,
        activeReaction: _reactionNotifier.value.userReaction,
        onSelect: _handleSelectReaction,
        onDismiss: _dismissPicker,
        onHoverChanged: (hovering) {
          _isHoveringPicker = hovering;
          if (hovering) {
            _hoverCloseTimer?.cancel();
          } else {
            _scheduleHoverClose();
          }
        },
      ),
    );
    overlay.insert(_pickerOverlay!);
  }

  void _scheduleHoverOpen() {
    _hoverCloseTimer?.cancel();
    _hoverOpenTimer?.cancel();
    _hoverOpenTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted && _isHoveringTrigger) {
        _showReactionPicker(fromHover: true);
      }
    });
  }

  void _scheduleHoverClose() {
    _hoverOpenTimer?.cancel();
    _hoverCloseTimer?.cancel();
    _hoverCloseTimer = Timer(const Duration(milliseconds: 220), () {
      if (mounted && !_isHoveringTrigger && !_isHoveringPicker) {
        _dismissPicker();
      }
    });
  }

  void _openReactionBreakdown() {
    showFeedReactionBreakdownModal(
      context: context,
      targetId: widget.targetId,
      currentUserId: widget.currentUserId,
      currentUsername: widget.currentUsername,
      currentAvatarUrl: widget.currentAvatarUrl,
    );
  }

  void _openCommentsSheet() {
    if (widget.onCommentTapOverride != null) {
      widget.onCommentTapOverride!();
      return;
    }
    showFeedCommentsModal(
      context: context,
      targetId: widget.targetId,
      currentUserId: widget.currentUserId,
      currentUsername: widget.currentUsername,
      currentAvatarUrl: widget.currentAvatarUrl,
      onCommentCountUpdated: (count) {
        widget.onCommentCountChanged?.call(count);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<FeedReactionSummary>(
      valueListenable: _reactionNotifier,
      builder: (context, summary, _) {
        return ValueListenableBuilder<int>(
          valueListenable: _commentCountNotifier,
          builder: (context, commentsCount, _) {
            final FeedReactionType? activeReaction = summary.userReaction;
            final Color likeColor = activeReaction != null
                ? activeReaction.color
                : ThemeService.textSecondary;
            final bool hasReactions = summary.totalCount > 0;
            final List<FeedReactionType> topReactions = summary.topReactions;
            final FeedReactionType? leadReaction =
                topReactions.isNotEmpty ? topReactions.first : null;
            // Show top reaction emoji inside the inline count pill when the
            // user has not reacted yet OR when another reaction type also exists.
            final bool showLeadEmojiInPill = hasReactions &&
                leadReaction != null &&
                (activeReaction == null || topReactions.length > 1);

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Divider(height: 1, thickness: 0.7, color: ThemeService.border),

                // Action Row: Like (with inline reaction count), Comment, Repost, Share
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: [
                      // 1. Like (Quick tap toggle + Long-press / Desktop Hover picker + inline count -> Breakdown modal)
                      Expanded(
                        flex: hasReactions ? 13 : 10,
                        child: MouseRegion(
                          onEnter: (_) {
                            _isHoveringTrigger = true;
                            _scheduleHoverOpen();
                          },
                          onExit: (_) {
                            _isHoveringTrigger = false;
                            _scheduleHoverClose();
                          },
                          child: InkWell(
                            key: _likeButtonKey,
                            borderRadius: BorderRadius.circular(8),
                            onTap: _handleQuickLikeTap,
                            onLongPress: () =>
                                _showReactionPicker(fromHover: false),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 11,
                                horizontal: 3,
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (activeReaction != null)
                                    Text(
                                      activeReaction.emoji,
                                      style: const TextStyle(
                                        fontSize: 15.5,
                                        height: 1.0,
                                      ),
                                    )
                                  else
                                    Icon(
                                      Icons.thumb_up_outlined,
                                      size: 17.5,
                                      color: likeColor,
                                    ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      activeReaction?.label ?? 'Like',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: likeColor,
                                        fontWeight: activeReaction != null
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                  if (hasReactions) ...[
                                    const SizedBox(width: 4),
                                    GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: _openReactionBreakdown,
                                      onLongPress: () =>
                                          _showReactionPicker(fromHover: false),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5.5,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: activeReaction != null
                                              ? activeReaction.color
                                                  .withOpacity(0.14)
                                              : ThemeService.cardSecondary,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (showLeadEmojiInPill &&
                                                leadReaction != null) ...[
                                              Text(
                                                leadReaction.emoji,
                                                style: const TextStyle(
                                                  fontSize: 10.5,
                                                  height: 1.0,
                                                ),
                                              ),
                                              const SizedBox(width: 2.5),
                                            ],
                                            Text(
                                              formatEngagementCount(
                                                summary.totalCount,
                                              ),
                                              style: TextStyle(
                                                color: activeReaction != null
                                                    ? activeReaction.color
                                                    : ThemeService.textSecondary,
                                                fontWeight: FontWeight.w700,
                                                fontSize: 11,
                                                height: 1.1,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),

                      // 2. Comment (with inline count when > 0)
                      Expanded(
                        flex: commentsCount > 0 ? 11 : 10,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: _openCommentsSheet,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 11,
                              horizontal: 3,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.chat_bubble_outline_rounded,
                                  size: 17.5,
                                  color: ThemeService.textSecondary,
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    'Comment',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: ThemeService.textSecondary,
                                      fontWeight: FontWeight.w500,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                if (commentsCount > 0) ...[
                                  const SizedBox(width: 3.5),
                                  Text(
                                    formatEngagementCount(commentsCount),
                                    style: TextStyle(
                                      color: ThemeService.textSecondary,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),

                      // 3. Repost (when supported, with inline count when > 0)
                      if (widget.onRepostTap != null)
                        Expanded(
                          flex: widget.repostsCount > 0 ? 11 : 10,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: widget.onRepostTap,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 11,
                                horizontal: 3,
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.repeat_rounded,
                                    size: 17.5,
                                    color: widget.isReposted
                                        ? const Color(0xFF00FF88)
                                        : ThemeService.textSecondary,
                                  ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      'Repost',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: widget.isReposted
                                            ? const Color(0xFF00FF88)
                                            : ThemeService.textSecondary,
                                        fontWeight: widget.isReposted
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                  if (widget.repostsCount > 0) ...[
                                    const SizedBox(width: 3.5),
                                    Text(
                                      formatEngagementCount(
                                        widget.repostsCount,
                                      ),
                                      style: TextStyle(
                                        color: widget.isReposted
                                            ? const Color(0xFF00FF88)
                                            : ThemeService.textSecondary,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),

                      // 4. Share
                      Expanded(
                        flex: 9,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: widget.onShareTap,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 11,
                              horizontal: 3,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.share_outlined,
                                  size: 17.5,
                                  color: ThemeService.textSecondary,
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    'Share',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: ThemeService.textSecondary,
                                      fontWeight: FontWeight.w500,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

/// Overlapping circular Facebook-style top reaction badges (up to 3 emojis).
class _StackedReactionBadges extends StatelessWidget {
  final List<FeedReactionType> reactions;
  final Color ringColor;

  const _StackedReactionBadges({
    required this.reactions,
    required this.ringColor,
  });

  @override
  Widget build(BuildContext context) {
    final items = reactions.isEmpty
        ? const <FeedReactionType>[FeedReactionType.like]
        : reactions.take(3).toList();
    const double badgeSize = 20.0;
    const double overlap = 14.0;
    final double totalWidth = badgeSize + ((items.length - 1) * overlap);

    return SizedBox(
      width: totalWidth,
      height: badgeSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (int i = items.length - 1; i >= 0; i--)
            Positioned(
              left: i * overlap,
              top: 0,
              child: Container(
                width: badgeSize,
                height: badgeSize,
                decoration: BoxDecoration(
                  color: items[i].badgeBackground,
                  shape: BoxShape.circle,
                  border: Border.all(color: ringColor, width: 1.5),
                ),
                alignment: Alignment.center,
                child: Text(
                  items[i].emoji,
                  style: const TextStyle(fontSize: 10.5, height: 1.0),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Floating animated Facebook-style 6-emoji reaction picker pill.
class _ReactionPickerOverlay extends StatefulWidget {
  final Offset anchorPosition;
  final Size anchorSize;
  final FeedReactionType? activeReaction;
  final ValueChanged<FeedReactionType> onSelect;
  final VoidCallback onDismiss;
  final ValueChanged<bool>? onHoverChanged;

  const _ReactionPickerOverlay({
    required this.anchorPosition,
    required this.anchorSize,
    required this.activeReaction,
    required this.onSelect,
    required this.onDismiss,
    this.onHoverChanged,
  });

  @override
  State<_ReactionPickerOverlay> createState() => _ReactionPickerOverlayState();
}

class _ReactionPickerOverlayState extends State<_ReactionPickerOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scaleAnim;
  late final Animation<double> _fadeAnim;
  FeedReactionType? _hoveredReaction;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 190),
    );
    _scaleAnim = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutBack,
    );
    _fadeAnim = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOut,
    );
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final EdgeInsets padding = MediaQuery.paddingOf(context);
    const double pillWidth = 286.0;
    const double pillHeight = 52.0;

    final double left = (widget.anchorPosition.dx - 8.0)
        .clamp(12.0, (screenSize.width - pillWidth - 12.0).clamp(12.0, 9999.0));
    final double preferredTop = widget.anchorPosition.dy - pillHeight - 10.0;
    final double top = preferredTop >= padding.top + 8.0
        ? preferredTop
        : widget.anchorPosition.dy + widget.anchorSize.height + 6.0;

    return Stack(
      children: [
        // Tap anywhere outside to dismiss
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: widget.onDismiss,
            onPanDown: (_) {},
          ),
        ),
        Positioned(
          left: left,
          top: top,
          child: MouseRegion(
            onEnter: (_) => widget.onHoverChanged?.call(true),
            onExit: (_) {
              if (mounted) setState(() => _hoveredReaction = null);
              widget.onHoverChanged?.call(false);
            },
            child: FadeTransition(
              opacity: _fadeAnim,
              child: ScaleTransition(
                scale: _scaleAnim,
                alignment: Alignment.bottomLeft,
                child: Material(
                  color: Colors.transparent,
                  child: Container(
                    width: pillWidth,
                    height: pillHeight,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: BoxDecoration(
                      color: ThemeService.card,
                      borderRadius: BorderRadius.circular(32),
                      border: Border.all(
                        color: ThemeService.border,
                        width: 1,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.24),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: FeedReactionType.values.map((type) {
                        final bool isHovered = _hoveredReaction == type;
                        final bool isSelected = widget.activeReaction == type;
                        return MouseRegion(
                          onEnter: (_) =>
                              setState(() => _hoveredReaction = type),
                          onExit: (_) {
                            if (_hoveredReaction == type) {
                              setState(() => _hoveredReaction = null);
                            }
                          },
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapDown: (_) =>
                                setState(() => _hoveredReaction = type),
                            onTapCancel: () {
                              if (_hoveredReaction == type) {
                                setState(() => _hoveredReaction = null);
                              }
                            },
                            onTap: () => widget.onSelect(type),
                            child: SizedBox(
                              width: 44,
                              height: 48,
                              child: Stack(
                                clipBehavior: Clip.none,
                                alignment: Alignment.center,
                                children: [
                                  if (isHovered)
                                    Positioned(
                                      top: -28,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.black.withOpacity(0.84),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Text(
                                          type.label,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ),
                                  AnimatedScale(
                                    scale: isHovered
                                        ? 1.38
                                        : (isSelected ? 1.14 : 1.0),
                                    duration: const Duration(milliseconds: 120),
                                    curve: Curves.easeOutBack,
                                    child: Container(
                                      width: 36,
                                      height: 36,
                                      decoration: isSelected
                                          ? BoxDecoration(
                                              color:
                                                  type.color.withOpacity(0.16),
                                              shape: BoxShape.circle,
                                            )
                                          : null,
                                      alignment: Alignment.center,
                                      child: Text(
                                        type.emoji,
                                        style: const TextStyle(fontSize: 24),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Opens the Facebook-style Reaction Breakdown bottom sheet showing who reacted
/// with filter tabs for All and each active reaction type.
Future<void> showFeedReactionBreakdownModal({
  required BuildContext context,
  required String targetId,
  required String currentUserId,
  required String currentUsername,
  String currentAvatarUrl = '',
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: ThemeService.card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => FeedReactionBreakdownSheet(
      targetId: targetId,
      currentUserId: currentUserId,
      currentUsername: currentUsername,
      currentAvatarUrl: currentAvatarUrl,
    ),
  );
}

class FeedReactionBreakdownSheet extends StatefulWidget {
  final String targetId;
  final String currentUserId;
  final String currentUsername;
  final String currentAvatarUrl;

  const FeedReactionBreakdownSheet({
    super.key,
    required this.targetId,
    required this.currentUserId,
    required this.currentUsername,
    this.currentAvatarUrl = '',
  });

  @override
  State<FeedReactionBreakdownSheet> createState() =>
      _FeedReactionBreakdownSheetState();
}

class _FeedReactionBreakdownSheetState
    extends State<FeedReactionBreakdownSheet> {
  List<FeedReactionUser> _allUsers = const <FeedReactionUser>[];
  FeedReactionType? _selectedFilter; // null = All
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadUsers();
  }

  Future<void> _loadUsers() async {
    try {
      final fetched = await FeedReactionService.instance.fetchReactionUsers(
        widget.targetId,
        currentUserId: widget.currentUserId,
        currentUsername: widget.currentUsername,
        currentAvatarUrl: widget.currentAvatarUrl,
      );
      if (mounted) {
        setState(() {
          _allUsers = fetched;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Map<FeedReactionType, int> _computeCounts() {
    final map = <FeedReactionType, int>{};
    for (final u in _allUsers) {
      map[u.reaction] = (map[u.reaction] ?? 0) + 1;
    }
    if (map.isEmpty) {
      final summary = FeedReactionService.instance.notifierFor(widget.targetId).value;
      return summary.counts;
    }
    return map;
  }

  @override
  Widget build(BuildContext context) {
    final counts = _computeCounts();
    final int total = _allUsers.isNotEmpty
        ? _allUsers.length
        : FeedReactionService.instance.notifierFor(widget.targetId).value.totalCount;
    final activeTypes = counts.entries
        .where((e) => e.value > 0)
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final visibleUsers = _selectedFilter == null
        ? _allUsers
        : _allUsers.where((u) => u.reaction == _selectedFilter).toList();

    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.62,
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: ThemeService.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Text(
                    'People who reacted',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: ThemeService.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    formatEngagementCount(total),
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: ThemeService.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),

            // Horizontal filter tabs: All + each active emoji
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  _BreakdownTab(
                    label: 'All',
                    count: total,
                    selected: _selectedFilter == null,
                    activeColor: const Color(0xFF1877F2),
                    onTap: () => setState(() => _selectedFilter = null),
                  ),
                  for (final entry in activeTypes)
                    _BreakdownTab(
                      emoji: entry.key.emoji,
                      count: entry.value,
                      selected: _selectedFilter == entry.key,
                      activeColor: entry.key.color,
                      onTap: () => setState(() => _selectedFilter = entry.key),
                    ),
                ],
              ),
            ),
            Divider(height: 1, color: ThemeService.border),

            Expanded(
              child: _loading
                  ? const Center(
                      child: CircularProgressIndicator(
                        color: Color(0xFF1877F2),
                        strokeWidth: 2.5,
                      ),
                    )
                  : visibleUsers.isEmpty
                      ? Center(
                          child: Text(
                            'No reactions yet',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 14,
                            ),
                          ),
                        )
                      : ListView.builder(
                          itemCount: visibleUsers.length,
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemBuilder: (ctx, i) {
                            final u = visibleUsers[i];
                            return ListTile(
                              onTap: () {
                                if (!FeedReactionService.instance
                                    .isUuid(u.userId)) {
                                  return;
                                }
                                Navigator.pop(context);
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        GamerProfileScreen(userId: u.userId),
                                  ),
                                );
                              },
                              leading: SizedBox(
                                width: 44,
                                height: 44,
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    GamerAvatar(
                                      photoUrl: u.avatarUrl,
                                      displayName: u.username,
                                      radius: 20,
                                    ),
                                    Positioned(
                                      right: -2,
                                      bottom: -2,
                                      child: Container(
                                        width: 20,
                                        height: 20,
                                        decoration: BoxDecoration(
                                          color: u.reaction.badgeBackground,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: ThemeService.card,
                                            width: 1.5,
                                          ),
                                        ),
                                        alignment: Alignment.center,
                                        child: Text(
                                          u.reaction.emoji,
                                          style: const TextStyle(
                                            fontSize: 10.5,
                                            height: 1.0,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              title: Text(
                                u.username,
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14.5,
                                ),
                              ),
                              subtitle: Text(
                                u.reaction.label,
                                style: TextStyle(
                                  color: u.reaction.color,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 12,
                                ),
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BreakdownTab extends StatelessWidget {
  final String? label;
  final String? emoji;
  final int count;
  final bool selected;
  final Color activeColor;
  final VoidCallback onTap;

  const _BreakdownTab({
    this.label,
    this.emoji,
    required this.count,
    required this.selected,
    required this.activeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? activeColor : Colors.transparent,
              width: 2.5,
            ),
          ),
        ),
        alignment: Alignment.center,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (emoji != null) ...[
              Text(emoji!, style: const TextStyle(fontSize: 16)),
              const SizedBox(width: 5),
            ],
            if (label != null) ...[
              Text(
                label!,
                style: TextStyle(
                  color: selected ? activeColor : ThemeService.textSecondary,
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                ),
              ),
              const SizedBox(width: 5),
            ],
            Text(
              formatEngagementCount(count),
              style: TextStyle(
                color: selected ? activeColor : ThemeService.textSecondary,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens the unified Facebook-style Comments bottom sheet for ANY feed item
/// (user posts, reposts, Steam Gaming News, Free Fire, and Destructoid cards).
Future<int?> showFeedCommentsModal({
  required BuildContext context,
  required String targetId,
  required String currentUserId,
  required String currentUsername,
  String currentAvatarUrl = '',
  ValueChanged<int>? onCommentCountUpdated,
}) {
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    backgroundColor: ThemeService.card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => FeedCommentsBottomSheet(
      targetId: targetId,
      currentUserId: currentUserId,
      currentUsername: currentUsername,
      currentAvatarUrl: currentAvatarUrl,
      onCommentCountUpdated: onCommentCountUpdated,
    ),
  );
}

class FeedCommentsBottomSheet extends StatefulWidget {
  final String targetId;
  final String currentUserId;
  final String currentUsername;
  final String currentAvatarUrl;
  final ValueChanged<int>? onCommentCountUpdated;

  const FeedCommentsBottomSheet({
    super.key,
    required this.targetId,
    required this.currentUserId,
    required this.currentUsername,
    this.currentAvatarUrl = '',
    this.onCommentCountUpdated,
  });

  @override
  State<FeedCommentsBottomSheet> createState() =>
      _FeedCommentsBottomSheetState();
}

class _FeedCommentsBottomSheetState extends State<FeedCommentsBottomSheet> {
  static const int _pageSize = 20;
  final TextEditingController _ctrl = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  List<FeedCommentItem> _comments = <FeedCommentItem>[];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  bool _isPosting = false;
  String? _loadError;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    final cached = FeedReactionService.instance.getCachedComments(widget.targetId);
    if (cached.isNotEmpty) {
      _comments = cached;
      _loading = false;
    }
    _hydrateAndLoadComments();
  }

  Future<void> _hydrateAndLoadComments() async {
    await FeedReactionService.instance.ensureCacheLoaded();
    if (!mounted) return;
    final diskCached =
        FeedReactionService.instance.getCachedComments(widget.targetId);
    if (diskCached.isNotEmpty && _comments.isEmpty) {
      setState(() {
        _comments = diskCached;
        _loading = false;
      });
    }
    await _loadComments();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 140 &&
        _hasMore &&
        !_loadingMore &&
        !_loading) {
      _loadComments(loadMore: true);
    }
  }

  Future<void> _loadComments({bool loadMore = false}) async {
    if (loadMore) {
      if (_loadingMore || !_hasMore) return;
      setState(() => _loadingMore = true);
    } else {
      _page = 0;
      _hasMore = true;
      if (_comments.isEmpty && mounted) {
        setState(() {
          _loading = true;
          _loadError = null;
        });
      } else {
        _loadError = null;
      }
    }

    try {
      final targetPage = loadMore ? _page + 1 : 0;
      final fetched = await FeedReactionService.instance.fetchComments(
        widget.targetId,
        page: targetPage,
        pageSize: _pageSize,
      );

      if (!mounted) return;
      setState(() {
        if (loadMore) {
          final existingIds = _comments.map((c) => c.id).toSet();
          for (final item in fetched) {
            if (item.id.isEmpty || !existingIds.contains(item.id)) {
              _comments.add(item);
            }
          }
          _comments.sort((a, b) => a.createdAt.compareTo(b.createdAt));
        } else {
          _comments = fetched;
        }
        _page = targetPage;
        _hasMore = fetched.length >= _pageSize;
        _loading = false;
        _loadingMore = false;
        _loadError = null;
      });
      widget.onCommentCountUpdated?.call(
        FeedReactionService.instance
            .commentCountNotifierFor(widget.targetId)
            .value,
      );
    } catch (e) {
      debugPrint('[FeedCommentsBottomSheet] load error: $e');
      if (mounted) {
        setState(() {
          _loading = false;
          _loadingMore = false;
          if (_comments.isEmpty) {
            _loadError = 'Could not load comments. Tap Retry to try again.';
          }
        });
      }
    }
  }

  Future<void> _submitComment() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _isPosting) return;

    if (widget.currentUserId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('err_login_to_comment'.tr())),
      );
      return;
    }

    final normalizedTargetId =
        FeedReactionService.instance.normalizeTargetId(widget.targetId);
    final tempId = 'optimistic_${DateTime.now().microsecondsSinceEpoch}';
    final optimisticComment = FeedCommentItem(
      id: tempId,
      postId: normalizedTargetId,
      userId: widget.currentUserId,
      username: widget.currentUsername.isNotEmpty
          ? widget.currentUsername
          : 'Gamer',
      avatarUrl: widget.currentAvatarUrl,
      content: text,
      createdAt: DateTime.now(),
      isOptimistic: true,
    );

    setState(() {
      _isPosting = true;
      _loadError = null;
      _comments.add(optimisticComment);
    });
    _ctrl.clear();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });

    try {
      final saved = await FeedReactionService.instance.addComment(
        targetId: normalizedTargetId,
        userId: widget.currentUserId,
        username: widget.currentUsername,
        userAvatar: widget.currentAvatarUrl,
        content: text,
      );
      if (!mounted) return;
      if (saved != null) {
        final syncedCache =
            FeedReactionService.instance.getCachedComments(normalizedTargetId);
        setState(() {
          final idx = _comments.indexWhere((c) => c.id == tempId);
          if (idx != -1) {
            _comments[idx] = saved;
          } else if (syncedCache.isNotEmpty) {
            _comments = syncedCache;
          } else {
            _comments.add(saved);
          }
        });
        widget.onCommentCountUpdated?.call(
          FeedReactionService.instance
              .commentCountNotifierFor(normalizedTargetId)
              .value,
        );
      }
    } catch (e) {
      debugPrint('[FeedCommentsBottomSheet] insert error: $e');
      if (mounted) {
        setState(() {
          _comments.removeWhere((c) => c.id == tempId);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('err_could_not_post_comment'.tr(args: ['$e']))),
        );
      }
    } finally {
      if (mounted) setState(() => _isPosting = false);
    }
  }

  Future<void> _reportComment(FeedCommentItem comment) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'report_comment_dialog_title'.tr(),
          style: TextStyle(
            color: ThemeService.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          'report_comment_dialog_content'.tr(),
          style: TextStyle(color: ThemeService.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(
              'cancel'.tr(),
              style: TextStyle(color: ThemeService.textSecondary),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(c, true),
            child: Text(
              'btn_report'.tr(),
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      await SupabaseService.client.from('reports').insert({
        'reporter_id':
            widget.currentUserId.isNotEmpty ? widget.currentUserId : null,
        'reporter_username': widget.currentUsername,
        'target_type': 'comment',
        'target_id': comment.id,
        'target_content': comment.content.length > 200
            ? comment.content.substring(0, 200)
            : comment.content,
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

  void _showCommentOptions(FeedCommentItem comment, bool isMine) {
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
            if (isMine)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title: Text(
                  'btn_delete_comment'.tr(),
                  style: const TextStyle(
                    color: Colors.red,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  final ok = await FeedReactionService.instance.deleteComment(
                    targetId: widget.targetId,
                    commentId: comment.id,
                  );
                  if (ok && mounted) {
                    setState(() {
                      _comments.removeWhere((c) => c.id == comment.id);
                    });
                    widget.onCommentCountUpdated?.call(
                      FeedReactionService.instance
                          .commentCountNotifierFor(widget.targetId)
                          .value,
                    );
                  }
                },
              )
            else
              ListTile(
                leading: Icon(
                  Icons.flag_outlined,
                  color: ThemeService.textSecondary,
                ),
                title: Text(
                  'btn_report_comment'.tr(),
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _reportComment(comment);
                },
              ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  String _formatRelativeTime(DateTime time) {
    final diff = DateTime.now().difference(time);
    if (diff.inSeconds < 60) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    if (diff.inDays < 7) return '${diff.inDays}d';
    return '${(diff.inDays / 7).floor()}w';
  }

  @override
  Widget build(BuildContext context) {
    final reactionNotifier =
        FeedReactionService.instance.notifierFor(widget.targetId);

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(context).viewInsets.bottom,
          ),
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.72,
            child: Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: ThemeService.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 10),

                // Top reaction bar inside Comments sheet (Facebook pattern)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      ValueListenableBuilder<FeedReactionSummary>(
                        valueListenable: reactionNotifier,
                        builder: (ctx, summary, _) {
                          if (summary.totalCount <= 0) {
                            return Text(
                              'sheet_comments_title'.tr(),
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                                color: ThemeService.textPrimary,
                              ),
                            );
                          }
                          return InkWell(
                            onTap: () => showFeedReactionBreakdownModal(
                              context: context,
                              targetId: widget.targetId,
                              currentUserId: widget.currentUserId,
                              currentUsername: widget.currentUsername,
                              currentAvatarUrl: widget.currentAvatarUrl,
                            ),
                            borderRadius: BorderRadius.circular(14),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _StackedReactionBadges(
                                  reactions: summary.topReactions,
                                  ringColor: ThemeService.card,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  formatEngagementCount(summary.totalCount),
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                    color: ThemeService.textPrimary,
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: ThemeService.textSecondary,
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                      const Spacer(),
                      Text(
                        '${_comments.length} ${_comments.length == 1 ? "Comment" : "Comments"}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: ThemeService.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Divider(height: 1, color: ThemeService.border),

                Expanded(
                  child: _loading
                      ? const Center(
                          child: CircularProgressIndicator(
                            color: Color(0xFF1877F2),
                            strokeWidth: 2.5,
                          ),
                        )
                      : _comments.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      _loadError != null
                                          ? Icons.cloud_off_rounded
                                          : Icons.chat_bubble_outline_rounded,
                                      size: 40,
                                      color: ThemeService.textSecondary
                                          .withOpacity(0.55),
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      _loadError ?? 'no_comments_yet'.tr(),
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: ThemeService.textSecondary,
                                        fontSize: 14,
                                      ),
                                    ),
                                    if (_loadError != null) ...[
                                      const SizedBox(height: 12),
                                      TextButton.icon(
                                        onPressed: () => _loadComments(),
                                        icon: const Icon(
                                          Icons.refresh_rounded,
                                          size: 18,
                                        ),
                                        label: const Text('Retry'),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            )
                          : ListView.builder(
                              controller: _scrollController,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              itemCount:
                                  _comments.length + (_loadingMore ? 1 : 0),
                              itemBuilder: (_, i) {
                                if (i >= _comments.length) {
                                  return const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 12),
                                    child: Center(
                                      child: SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                final c = _comments[i];
                                final isMine = c.userId == widget.currentUserId;
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(14),
                                    onLongPress: () =>
                                        _showCommentOptions(c, isMine),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        GestureDetector(
                                          onTap: () {
                                            if (!FeedReactionService.instance
                                                .isUuid(c.userId)) {
                                              return;
                                            }
                                            Navigator.of(context).push(
                                              MaterialPageRoute(
                                                builder: (_) =>
                                                    GamerProfileScreen(
                                                  userId: c.userId,
                                                ),
                                              ),
                                            );
                                          },
                                          child: GamerAvatar(
                                            photoUrl: c.avatarUrl,
                                            displayName: c.username,
                                            radius: 17,
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 12,
                                                  vertical: 8,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: ThemeService
                                                      .cardSecondary,
                                                  borderRadius:
                                                      BorderRadius.circular(14),
                                                ),
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      c.username,
                                                      style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        fontSize: 13,
                                                        color: ThemeService
                                                            .textPrimary,
                                                      ),
                                                    ),
                                                    const SizedBox(height: 3),
                                                    Text(
                                                      c.content,
                                                      style: TextStyle(
                                                        fontSize: 14,
                                                        height: 1.32,
                                                        color: ThemeService
                                                            .textPrimary,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                  left: 10,
                                                  top: 4,
                                                ),
                                                child: Row(
                                                  children: [
                                                    Text(
                                                      c.isOptimistic
                                                          ? 'Posting...'
                                                          : _formatRelativeTime(
                                                              c.createdAt,
                                                            ),
                                                      style: TextStyle(
                                                        fontSize: 11.5,
                                                        color: ThemeService
                                                            .textSecondary,
                                                      ),
                                                    ),
                                                    const SizedBox(width: 12),
                                                    GestureDetector(
                                                      onTap: () =>
                                                          _showCommentOptions(
                                                        c,
                                                        isMine,
                                                      ),
                                                      child: Text(
                                                        isMine
                                                            ? 'Delete'
                                                            : 'Report',
                                                        style: TextStyle(
                                                          fontSize: 11.5,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: ThemeService
                                                              .textSecondary,
                                                        ),
                                                      ),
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
                            ),
                ),

                Divider(height: 1, color: ThemeService.border),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                    child: Row(
                      children: [
                        GamerAvatar(
                          photoUrl: widget.currentAvatarUrl,
                          displayName: widget.currentUsername.isNotEmpty
                              ? widget.currentUsername
                              : 'Gamer',
                          radius: 17,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _ctrl,
                            enabled: !_isPosting,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _submitComment(),
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontSize: 14,
                            ),
                            decoration: InputDecoration(
                              hintText: 'write_comment_hint'.tr(),
                              hintStyle: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 14,
                              ),
                              filled: true,
                              fillColor: ThemeService.cardSecondary,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(22),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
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
                                icon: const Icon(
                                  Icons.send_rounded,
                                  color: Color(0xFF1877F2),
                                ),
                                onPressed: _submitComment,
                              ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
