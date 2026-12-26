import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/theme_service.dart';

/// WhatsApp-style horizontal swipe-to-reply wrapper for chat message bubbles.
///
/// Swiping right reveals a circular reply indicator on the left edge, triggers
/// tactile haptic feedback once the reply threshold is crossed, smoothly
/// springs the bubble back on release, and invokes [onReply] without
/// interfering with vertical scrolling or existing tap / long-press gestures.
class SwipeToReplyWrapper extends StatefulWidget {
  final Widget child;
  final VoidCallback onReply;
  final bool enabled;
  final Color accentColor;
  final double triggerThreshold;
  final double maxDragOffset;

  const SwipeToReplyWrapper({
    super.key,
    required this.child,
    required this.onReply,
    this.enabled = true,
    this.accentColor = const Color(0xFF00E5FF),
    this.triggerThreshold = 54.0,
    this.maxDragOffset = 76.0,
  });

  @override
  State<SwipeToReplyWrapper> createState() => _SwipeToReplyWrapperState();
}

class _SwipeToReplyWrapperState extends State<SwipeToReplyWrapper>
    with SingleTickerProviderStateMixin {
  late final AnimationController _resetController;
  Animation<double>? _resetAnimation;

  double _dragOffset = 0.0;
  bool _hasTriggeredHaptic = false;

  @override
  void initState() {
    super.initState();
    _resetController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 210),
    )..addListener(() {
        final anim = _resetAnimation;
        if (anim != null && mounted) {
          setState(() {
            _dragOffset = anim.value;
          });
        }
      });
  }

  @override
  void dispose() {
    _resetController.dispose();
    super.dispose();
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    if (!widget.enabled) return;
    if (_resetController.isAnimating) {
      _resetController.stop();
    }
    _hasTriggeredHaptic = false;
  }

  void _handleHorizontalDragUpdate(DragUpdateDetails details) {
    if (!widget.enabled) return;
    final dx = details.delta.dx;
    if (dx == 0) return;

    // Ignore pure left drags when already at rest so nothing shifts left.
    if (_dragOffset <= 0.0 && dx < 0) return;

    // Smooth 1:1 feel up to threshold, then rubber-band resistance beyond it.
    final double resistance =
        (_dragOffset >= widget.triggerThreshold && dx > 0) ? 0.28 : 0.88;
    final double nextOffset =
        (_dragOffset + dx * resistance).clamp(0.0, widget.maxDragOffset);

    if (nextOffset >= widget.triggerThreshold && !_hasTriggeredHaptic) {
      _hasTriggeredHaptic = true;
      HapticFeedback.mediumImpact();
    } else if (nextOffset < widget.triggerThreshold * 0.7 &&
        _hasTriggeredHaptic) {
      _hasTriggeredHaptic = false;
    }

    if (nextOffset != _dragOffset) {
      setState(() {
        _dragOffset = nextOffset;
      });
    }
  }

  void _handleHorizontalDragEnd(DragEndDetails details) {
    if (!widget.enabled) {
      _animateBackToRest();
      return;
    }

    final velocityX = details.primaryVelocity ?? 0.0;
    final bool shouldTriggerReply = _dragOffset >= widget.triggerThreshold ||
        (velocityX > 520 && _dragOffset >= widget.triggerThreshold * 0.55);

    if (shouldTriggerReply) {
      if (!_hasTriggeredHaptic) {
        HapticFeedback.mediumImpact();
      }
      widget.onReply();
    }

    _hasTriggeredHaptic = false;
    _animateBackToRest();
  }

  void _handleHorizontalDragCancel() {
    _hasTriggeredHaptic = false;
    _animateBackToRest();
  }

  void _animateBackToRest() {
    if (_dragOffset == 0.0) return;
    _resetAnimation = Tween<double>(
      begin: _dragOffset,
      end: 0.0,
    ).animate(
      CurvedAnimation(
        parent: _resetController,
        curve: Curves.easeOutCubic,
      ),
    );
    _resetController
      ..reset()
      ..forward();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled && _dragOffset == 0.0) {
      return widget.child;
    }

    final double progress =
        (_dragOffset / widget.triggerThreshold).clamp(0.0, 1.0);
    final bool reachedThreshold = _dragOffset >= widget.triggerThreshold;
    final double iconScale = reachedThreshold
        ? 1.08
        : (0.55 + 0.45 * progress);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: widget.enabled ? _handleHorizontalDragStart : null,
      onHorizontalDragUpdate:
          widget.enabled ? _handleHorizontalDragUpdate : null,
      onHorizontalDragEnd: widget.enabled ? _handleHorizontalDragEnd : null,
      onHorizontalDragCancel:
          widget.enabled ? _handleHorizontalDragCancel : null,
      child: Stack(
        alignment: Alignment.centerLeft,
        clipBehavior: Clip.none,
        children: [
          if (_dragOffset > 1.0)
            Positioned(
              left: 4.0 + (progress * 8.0),
              child: Opacity(
                opacity: progress,
                child: AnimatedScale(
                  scale: iconScale,
                  duration: const Duration(milliseconds: 90),
                  curve: Curves.easeOut,
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: reachedThreshold
                          ? widget.accentColor.withOpacity(
                              ThemeService.isDarkMode ? 0.22 : 0.16,
                            )
                          : ThemeService.card,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: reachedThreshold
                            ? widget.accentColor
                            : ThemeService.border,
                        width: reachedThreshold ? 1.4 : 1.0,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: reachedThreshold
                              ? widget.accentColor.withOpacity(0.24)
                              : Colors.black.withOpacity(
                                  ThemeService.isDarkMode ? 0.24 : 0.08,
                                ),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Icon(
                      Icons.reply_rounded,
                      size: 18,
                      color: reachedThreshold
                          ? widget.accentColor
                          : ThemeService.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          Transform.translate(
            offset: Offset(_dragOffset, 0),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}
