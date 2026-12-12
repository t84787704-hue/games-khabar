// ===============================================================================
// FLYING COIN OVERLAY & PULSING WALLET BADGE
// - Curved Bezier trajectory gold coins flying from reward button to wallet badge
// - Triggers crisp coin-collect sound effect & wallet pulse upon arrival
// File: lib/widgets/flying_coin_overlay.dart
// ===============================================================================

import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../services/coin_sound_service.dart';

class FlyingCoinOverlay {
  FlyingCoinOverlay._();

  /// Launches an animated burst of glossy gold coins from [sourceKey] along
  /// curved trajectories directly into [targetKey] (the wallet badge).
  static void launch({
    required BuildContext context,
    required GlobalKey sourceKey,
    required GlobalKey targetKey,
    required int rewardAmount,
    int coinCount = 10,
    VoidCallback? onFirstCoinArrived,
    VoidCallback? onAllCoinsArrived,
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) {
      CoinSoundService.playCoinCollectSound();
      onFirstCoinArrived?.call();
      onAllCoinsArrived?.call();
      return;
    }

    final mediaSize = MediaQuery.of(context).size;
    final Offset startCenter = _centerOf(sourceKey) ??
        Offset(mediaSize.width * 0.5, mediaSize.height * 0.62);
    final Offset endCenter = _centerOf(targetKey) ??
        Offset(mediaSize.width * 0.24, MediaQuery.of(context).padding.top + 84);

    late OverlayEntry entry;
    bool removed = false;

    void removeSafe() {
      if (!removed) {
        removed = true;
        try {
          entry.remove();
        } catch (_) {}
      }
    }

    entry = OverlayEntry(
      builder: (_) => _FlyingCoinOverlayLayer(
        startCenter: startCenter,
        endCenter: endCenter,
        rewardAmount: rewardAmount,
        coinCount: coinCount.clamp(6, 14),
        onFirstCoinArrived: onFirstCoinArrived,
        onComplete: () {
          removeSafe();
          onAllCoinsArrived?.call();
        },
      ),
    );

    overlay.insert(entry);
  }

  static Offset? _centerOf(GlobalKey key) {
    try {
      final ctx = key.currentContext;
      if (ctx == null) return null;
      final renderObject = ctx.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) return null;
      final topLeft = renderObject.localToGlobal(Offset.zero);
      final size = renderObject.size;
      if (size.width <= 0 || size.height <= 0) return null;
      return Offset(topLeft.dx + size.width / 2, topLeft.dy + size.height / 2);
    } catch (_) {
      return null;
    }
  }
}

class _CoinFlightSpec {
  final double delayFraction;
  final double durationFraction;
  final Offset startJitter;
  final Offset controlPoint;
  final double spinTurns;
  final double coinSize;

  const _CoinFlightSpec({
    required this.delayFraction,
    required this.durationFraction,
    required this.startJitter,
    required this.controlPoint,
    required this.spinTurns,
    required this.coinSize,
  });
}

class _FlyingCoinOverlayLayer extends StatefulWidget {
  final Offset startCenter;
  final Offset endCenter;
  final int rewardAmount;
  final int coinCount;
  final VoidCallback? onFirstCoinArrived;
  final VoidCallback onComplete;

  const _FlyingCoinOverlayLayer({
    required this.startCenter,
    required this.endCenter,
    required this.rewardAmount,
    required this.coinCount,
    this.onFirstCoinArrived,
    required this.onComplete,
  });

  @override
  State<_FlyingCoinOverlayLayer> createState() =>
      _FlyingCoinOverlayLayerState();
}

class _FlyingCoinOverlayLayerState extends State<_FlyingCoinOverlayLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final List<_CoinFlightSpec> _specs;
  late final List<bool> _arrivedFlags;

  bool _firstArrivedTriggered = false;
  int _arrivedCount = 0;

  @override
  void initState() {
    super.initState();
    final rng = math.Random();
    _specs = List<_CoinFlightSpec>.generate(widget.coinCount, (i) {
      final double spread = (i - (widget.coinCount - 1) / 2.0);
      final double delay = (i * 0.036).clamp(0.0, 0.34);
      final double duration = (0.56 + rng.nextDouble() * 0.08).clamp(0.48, 0.64);

      final startJitter = Offset(
        spread * 9.0 + (rng.nextDouble() - 0.5) * 14.0,
        (rng.nextDouble() - 0.5) * 14.0,
      );
      final start = widget.startCenter + startJitter;
      final end = widget.endCenter;
      final mid = Offset((start.dx + end.dx) / 2, (start.dy + end.dy) / 2);

      // Fan curves outward left/right for a fluid fountain arc into the wallet badge
      final double sideSign = i.isEven ? 1.0 : -1.0;
      final double curveSpread = 52.0 + (i % 4) * 24.0;
      final double arcLift = 40.0 + (i % 3) * 18.0;
      final control = Offset(
        mid.dx + sideSign * curveSpread,
        math.min(start.dy, end.dy) - arcLift + (i % 2) * 28.0,
      );

      return _CoinFlightSpec(
        delayFraction: delay,
        durationFraction: duration,
        startJitter: startJitter,
        controlPoint: control,
        spinTurns: (i.isEven ? 1.0 : -1.0) * (1.2 + (i % 3) * 0.4),
        coinSize: 22.0 + (i % 3) * 2.5,
      );
    });

    _arrivedFlags = List<bool>.filled(widget.coinCount, false);

    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1180),
    );

    _controller.addListener(_checkCoinArrivals);
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        if (!_firstArrivedTriggered) {
          _firstArrivedTriggered = true;
          CoinSoundService.playCoinCollectSound();
          widget.onFirstCoinArrived?.call();
        }
        widget.onComplete();
      }
    });

    _controller.forward();
  }

  void _checkCoinArrivals() {
    final tGlobal = _controller.value;
    for (int i = 0; i < _specs.length; i++) {
      if (_arrivedFlags[i]) continue;
      final spec = _specs[i];
      if (tGlobal >= spec.delayFraction + spec.durationFraction) {
        _arrivedFlags[i] = true;
        _arrivedCount++;
        if (!_firstArrivedTriggered) {
          _firstArrivedTriggered = true;
          CoinSoundService.playCoinCollectSound();
          widget.onFirstCoinArrived?.call();
        } else if (_arrivedCount == 4 || _arrivedCount == _specs.length) {
          CoinSoundService.playCoinTick();
        }
      }
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_checkCoinArrivals);
    _controller.dispose();
    super.dispose();
  }

  Offset _quadraticBezier(Offset p0, Offset p1, Offset p2, double t) {
    final u = 1.0 - t;
    return Offset(
      u * u * p0.dx + 2 * u * t * p1.dx + t * t * p2.dx,
      u * u * p0.dy + 2 * u * t * p1.dy + t * t * p2.dy,
    );
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Material(
        color: Colors.transparent,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final tGlobal = _controller.value;
            final children = <Widget>[];

            // Floating "+XX G-Coins" celebratory label rising from the source button
            final double labelProgress = (tGlobal / 0.68).clamp(0.0, 1.0);
            if (labelProgress < 1.0) {
              final double labelEase = Curves.easeOutCubic.transform(labelProgress);
              final double labelOpacity = labelProgress < 0.7
                  ? (labelProgress / 0.16).clamp(0.0, 1.0)
                  : (1.0 - (labelProgress - 0.7) / 0.3).clamp(0.0, 1.0);
              children.add(
                Positioned(
                  left: widget.startCenter.dx - 70,
                  top: widget.startCenter.dy - 26 - (labelEase * 56),
                  width: 140,
                  child: Opacity(
                    opacity: labelOpacity,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [Color(0xFFFFD700), Color(0xFFFFA000)],
                          ),
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFFFFD700).withOpacity(0.55),
                              blurRadius: 12,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Text(
                          '+${widget.rewardAmount} G-Coins',
                          style: const TextStyle(
                            color: Colors.black,
                            fontSize: 12,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }

            // Arrival burst ring at the wallet target once coins start landing
            if (_firstArrivedTriggered) {
              final double burstRaw = ((tGlobal - 0.54) / 0.46).clamp(0.0, 1.0);
              final double burstOpacity = (1.0 - burstRaw).clamp(0.0, 1.0) * 0.75;
              final double burstSize = 26.0 + burstRaw * 46.0;
              children.add(
                Positioned(
                  left: widget.endCenter.dx - burstSize / 2,
                  top: widget.endCenter.dy - burstSize / 2,
                  child: Opacity(
                    opacity: burstOpacity,
                    child: Container(
                      width: burstSize,
                      height: burstSize,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFFFFD700),
                          width: 2.5,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFFFFD700).withOpacity(0.45),
                            blurRadius: 12,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }

            // Flying curved-trajectory gold coins
            for (int i = 0; i < _specs.length; i++) {
              final spec = _specs[i];
              final double rawT =
                  (tGlobal - spec.delayFraction) / spec.durationFraction;
              if (rawT < 0.0 || rawT > 1.0) continue;

              final double curvedT = Curves.easeInOutCubic.transform(rawT);
              final Offset start = widget.startCenter + spec.startJitter;
              final Offset pos = _quadraticBezier(
                start,
                spec.controlPoint,
                widget.endCenter,
                curvedT,
              );

              final double scale = rawT < 0.18
                  ? 0.55 + (rawT / 0.18) * 0.65
                  : (rawT > 0.82
                      ? 1.2 - ((rawT - 0.82) / 0.18) * 0.55
                      : 1.05);
              final double opacity = rawT < 0.08
                  ? (rawT / 0.08).clamp(0.0, 1.0)
                  : (rawT > 0.90
                      ? (1.0 - (rawT - 0.90) / 0.10).clamp(0.0, 1.0)
                      : 1.0);
              final double angle = curvedT * spec.spinTurns * math.pi;

              children.add(
                Positioned(
                  left: pos.dx - spec.coinSize / 2,
                  top: pos.dy - spec.coinSize / 2,
                  child: Opacity(
                    opacity: opacity,
                    child: Transform.scale(
                      scale: scale,
                      child: Transform.rotate(
                        angle: angle * 0.25,
                        child: _GoldCoinGlyph(size: spec.coinSize),
                      ),
                    ),
                  ),
                ),
              );
            }

            return Stack(clipBehavior: Clip.none, children: children);
          },
        ),
      ),
    );
  }
}

class _GoldCoinGlyph extends StatelessWidget {
  final double size;

  const _GoldCoinGlyph({required this.size});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFFFFF3A0),
            Color(0xFFFFD700),
            Color(0xFFE69500),
          ],
        ),
        border: Border.all(
          color: const Color(0xFFFFF8D6),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFFFFC107).withOpacity(0.55),
            blurRadius: 8,
            spreadRadius: 0.5,
          ),
        ],
      ),
      child: Center(
        child: Text(
          'G',
          style: TextStyle(
            color: const Color(0xFF6B3E00),
            fontSize: size * 0.52,
            fontWeight: FontWeight.w900,
            height: 1.0,
          ),
        ),
      ),
    );
  }
}

/// Wraps a header coin wallet badge so it smoothly pulses & glows gold
/// whenever flying coins arrive and the balance updates.
class PulsingWalletBadge extends StatefulWidget {
  final Widget child;
  final BorderRadius borderRadius;

  const PulsingWalletBadge({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(14)),
  });

  @override
  State<PulsingWalletBadge> createState() => PulsingWalletBadgeState();
}

class PulsingWalletBadgeState extends State<PulsingWalletBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scaleAnim;
  late final Animation<double> _glowAnim;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
    _scaleAnim = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.0, end: 1.13)
            .chain(CurveTween(curve: Curves.easeOutBack)),
        weight: 42,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.13, end: 0.97)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 28,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.97, end: 1.0)
            .chain(CurveTween(curve: Curves.easeOut)),
        weight: 30,
      ),
    ]).animate(_controller);

    _glowAnim = TweenSequence<double>([
      TweenSequenceItem(tween: Tween<double>(begin: 0.0, end: 1.0), weight: 35),
      TweenSequenceItem(tween: Tween<double>(begin: 1.0, end: 0.0), weight: 65),
    ]).animate(_controller);
  }

  void pulse() {
    if (!mounted) return;
    _controller.forward(from: 0.0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final glow = _glowAnim.value;
        return Transform.scale(
          scale: _scaleAnim.value,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: widget.borderRadius,
              boxShadow: glow > 0.01
                  ? [
                      BoxShadow(
                        color: const Color(0xFFFFD700).withOpacity(0.55 * glow),
                        blurRadius: 18 * glow,
                        spreadRadius: 2 * glow,
                      ),
                    ]
                  : const [],
            ),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}
