import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../services/theme_service.dart';

enum RewardCurrencyType {
  diamond,
  uc,
}

/// Renders a crisp, custom-drawn Diamond (Free Fire) or UC (PUBG Mobile) icon
/// that adapts cleanly to both Day/Light and Dark themes.
class RewardCurrencyIcon extends StatelessWidget {
  final RewardCurrencyType type;
  final double size;
  final bool showBadge;
  final EdgeInsetsGeometry? badgePadding;
  final double badgeRadius;

  const RewardCurrencyIcon({
    super.key,
    required this.type,
    this.size = 18,
    this.showBadge = false,
    this.badgePadding,
    this.badgeRadius = 9,
  });

  factory RewardCurrencyIcon.diamond({
    Key? key,
    double size = 18,
    bool showBadge = false,
    EdgeInsetsGeometry? badgePadding,
    double badgeRadius = 9,
  }) {
    return RewardCurrencyIcon(
      key: key,
      type: RewardCurrencyType.diamond,
      size: size,
      showBadge: showBadge,
      badgePadding: badgePadding,
      badgeRadius: badgeRadius,
    );
  }

  factory RewardCurrencyIcon.uc({
    Key? key,
    double size = 18,
    bool showBadge = false,
    EdgeInsetsGeometry? badgePadding,
    double badgeRadius = 9,
  }) {
    return RewardCurrencyIcon(
      key: key,
      type: RewardCurrencyType.uc,
      size: size,
      showBadge: showBadge,
      badgePadding: badgePadding,
      badgeRadius: badgeRadius,
    );
  }

  factory RewardCurrencyIcon.fromGameOrText(
    String? gameOrText, {
    Key? key,
    String? fallbackGame,
    double size = 18,
    bool showBadge = false,
    EdgeInsetsGeometry? badgePadding,
    double badgeRadius = 9,
  }) {
    final resolved = detectType(
          gameOrText,
          gameName: fallbackGame,
        ) ??
        RewardCurrencyType.diamond;
    return RewardCurrencyIcon(
      key: key,
      type: resolved,
      size: size,
      showBadge: showBadge,
      badgePadding: badgePadding,
      badgeRadius: badgeRadius,
    );
  }

  /// Detects whether [text] or [gameName] refers to PUBG Mobile UC or Free Fire Diamonds.
  /// Returns `null` if neither currency is referenced.
  static RewardCurrencyType? detectType(
    String? text, {
    String? gameName,
  }) {
    final combined = '${gameName ?? ''} ${text ?? ''}'.toLowerCase();
    if (combined.trim().isEmpty) return null;

    if (combined.contains('pubg') ||
        combined.contains('bgmi') ||
        RegExp(r'\buc\b').hasMatch(combined) ||
        combined.contains('unknown cash')) {
      return RewardCurrencyType.uc;
    }

    if (combined.contains('diamond') ||
        combined.contains('free fire') ||
        combined.contains('free_fire') ||
        combined.contains('freefire')) {
      return RewardCurrencyType.diamond;
    }

    return null;
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    final Widget glyph = type == RewardCurrencyType.uc
        ? _buildUcGlyph(isDark)
        : _buildDiamondGlyph(isDark);

    if (!showBadge) {
      return glyph;
    }

    final Color bgColor = type == RewardCurrencyType.uc
        ? (isDark
            ? const Color(0xFFFFB800).withOpacity(0.16)
            : const Color(0xFFFEF3C7))
        : (isDark
            ? const Color(0xFF38BDF8).withOpacity(0.16)
            : const Color(0xFFE0F2FE));

    final Color borderColor = type == RewardCurrencyType.uc
        ? (isDark
            ? const Color(0xFFFFD700).withOpacity(0.45)
            : const Color(0xFFD97706).withOpacity(0.55))
        : (isDark
            ? const Color(0xFF38BDF8).withOpacity(0.45)
            : const Color(0xFF0284C7).withOpacity(0.45));

    return Container(
      padding: badgePadding ?? EdgeInsets.all((size * 0.34).clamp(4.0, 9.0)),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(badgeRadius),
        border: Border.all(color: borderColor, width: 1.0),
      ),
      child: glyph,
    );
  }

  Widget _buildDiamondGlyph(bool isDark) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _DiamondGemPainter(isDark: isDark),
      ),
    );
  }

  Widget _buildUcGlyph(bool isDark) {
    final double fontSize = (size * 0.44).clamp(6.5, 14.0);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _UcHexBadgePainter(isDark: isDark),
        child: Center(
          child: Text(
            'UC',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: const Color(0xFF3B1D00),
              fontSize: fontSize,
              fontWeight: FontWeight.w900,
              height: 1.0,
              letterSpacing: -0.3,
            ),
          ),
        ),
      ),
    );
  }
}

class _DiamondGemPainter extends CustomPainter {
  final bool isDark;

  const _DiamondGemPainter({required this.isDark});

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;

    final Offset topLeft = Offset(w * 0.24, h * 0.14);
    final Offset topRight = Offset(w * 0.76, h * 0.14);
    final Offset midLeft = Offset(w * 0.06, h * 0.38);
    final Offset midInnerLeft = Offset(w * 0.34, h * 0.38);
    final Offset midInnerRight = Offset(w * 0.66, h * 0.38);
    final Offset midRight = Offset(w * 0.94, h * 0.38);
    final Offset bottomTip = Offset(w * 0.50, h * 0.90);
    final Offset topCenter = Offset(w * 0.50, h * 0.14);

    // Outer silhouette
    final Path outerPath = Path()
      ..moveTo(topLeft.dx, topLeft.dy)
      ..lineTo(topRight.dx, topRight.dy)
      ..lineTo(midRight.dx, midRight.dy)
      ..lineTo(bottomTip.dx, bottomTip.dy)
      ..lineTo(midLeft.dx, midLeft.dy)
      ..close();

    final Paint baseFill = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: isDark
            ? const [Color(0xFF7DD3FC), Color(0xFF00E5FF), Color(0xFF0284C7)]
            : const [Color(0xFF38BDF8), Color(0xFF0EA5E9), Color(0xFF0369A1)],
      ).createShader(Rect.fromLTWH(0, 0, w, h))
      ..style = PaintingStyle.fill;
    canvas.drawPath(outerPath, baseFill);

    // Top table facet (brightest)
    final Path topTable = Path()
      ..moveTo(topLeft.dx, topLeft.dy)
      ..lineTo(topRight.dx, topRight.dy)
      ..lineTo(midInnerRight.dx, midInnerRight.dy)
      ..lineTo(midInnerLeft.dx, midInnerLeft.dy)
      ..close();
    canvas.drawPath(
      topTable,
      Paint()
        ..color = Colors.white.withOpacity(isDark ? 0.42 : 0.38)
        ..style = PaintingStyle.fill,
    );

    // Left crown facet
    final Path leftCrown = Path()
      ..moveTo(topLeft.dx, topLeft.dy)
      ..lineTo(midInnerLeft.dx, midInnerLeft.dy)
      ..lineTo(midLeft.dx, midLeft.dy)
      ..close();
    canvas.drawPath(
      leftCrown,
      Paint()
        ..color = Colors.white.withOpacity(0.24)
        ..style = PaintingStyle.fill,
    );

    // Center pavilion facet
    final Path centerPavilion = Path()
      ..moveTo(midInnerLeft.dx, midInnerLeft.dy)
      ..lineTo(midInnerRight.dx, midInnerRight.dy)
      ..lineTo(bottomTip.dx, bottomTip.dy)
      ..close();
    canvas.drawPath(
      centerPavilion,
      Paint()
        ..color = const Color(0xFF38BDF8).withOpacity(0.35)
        ..style = PaintingStyle.fill,
    );

    // Right pavilion facet (deeper shade for 3D depth)
    final Path rightPavilion = Path()
      ..moveTo(midInnerRight.dx, midInnerRight.dy)
      ..lineTo(midRight.dx, midRight.dy)
      ..lineTo(bottomTip.dx, bottomTip.dy)
      ..close();
    canvas.drawPath(
      rightPavilion,
      Paint()
        ..color = const Color(0xFF0369A1).withOpacity(0.45)
        ..style = PaintingStyle.fill,
    );

    // Facet crease lines
    final Paint facetStroke = Paint()
      ..color = Colors.white.withOpacity(isDark ? 0.55 : 0.65)
      ..style = PaintingStyle.stroke
      ..strokeWidth = (w * 0.045).clamp(0.7, 1.3)
      ..strokeJoin = StrokeJoin.round;

    canvas.drawLine(midLeft, midRight, facetStroke);
    canvas.drawLine(topLeft, midInnerLeft, facetStroke);
    canvas.drawLine(topRight, midInnerRight, facetStroke);
    canvas.drawLine(topCenter, midInnerLeft, facetStroke);
    canvas.drawLine(topCenter, midInnerRight, facetStroke);
    canvas.drawLine(midInnerLeft, bottomTip, facetStroke);
    canvas.drawLine(midInnerRight, bottomTip, facetStroke);

    // Outer border
    final Paint borderStroke = Paint()
      ..color = isDark ? const Color(0xFFBAE6FD) : const Color(0xFF0284C7)
      ..style = PaintingStyle.stroke
      ..strokeWidth = (w * 0.06).clamp(0.9, 1.5)
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(outerPath, borderStroke);
  }

  @override
  bool shouldRepaint(covariant _DiamondGemPainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}

class _UcHexBadgePainter extends CustomPainter {
  final bool isDark;

  const _UcHexBadgePainter({required this.isDark});

  Path _buildHexagonPath(Offset center, double radius) {
    final Path path = Path();
    for (int i = 0; i < 6; i++) {
      final double angle = (math.pi / 3) * i - (math.pi / 2);
      final double x = center.dx + radius * math.cos(angle);
      final double y = center.dy + radius * math.sin(angle);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    path.close();
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Offset center = Offset(w / 2, h / 2);
    final double outerRadius = math.min(w, h) * 0.47;
    final double innerRadius = outerRadius * 0.80;

    final Path outerHex = _buildHexagonPath(center, outerRadius);
    final Path innerHex = _buildHexagonPath(center, innerRadius);

    // Metallic outer gold shield
    final Paint outerPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color(0xFFFFE066),
          Color(0xFFFFB800),
          Color(0xFFD97706),
        ],
      ).createShader(Rect.fromCircle(center: center, radius: outerRadius))
      ..style = PaintingStyle.fill;
    canvas.drawPath(outerHex, outerPaint);

    // Inner bright gold face
    final Paint innerPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(0xFFFFF3B0),
          Color(0xFFFFCC33),
        ],
      ).createShader(Rect.fromCircle(center: center, radius: innerRadius))
      ..style = PaintingStyle.fill;
    canvas.drawPath(innerHex, innerPaint);

    // Inner rim stroke
    canvas.drawPath(
      innerHex,
      Paint()
        ..color = const Color(0xFFB45309).withOpacity(0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = (w * 0.04).clamp(0.6, 1.1),
    );

    // Outer rim stroke
    canvas.drawPath(
      outerHex,
      Paint()
        ..color = isDark ? const Color(0xFFFFE58F) : const Color(0xFF92400E)
        ..style = PaintingStyle.stroke
        ..strokeWidth = (w * 0.06).clamp(0.9, 1.5)
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _UcHexBadgePainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}
