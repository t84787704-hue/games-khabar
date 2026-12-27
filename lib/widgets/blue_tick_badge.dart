import 'dart:async';
import 'package:flutter/material.dart';
import '../services/verification_service.dart';

/// Renders the verified Blue Tick icon (✓) reactively using VerificationService's
/// shared cache + single-flight lookup (no per-card realtime socket proliferation).
class UserBlueTickBadge extends StatelessWidget {
  final String userId;
  final double size;
  final EdgeInsetsGeometry padding;
  final bool initialVerified;

  const UserBlueTickBadge({
    super.key,
    required this.userId,
    this.size = 15,
    this.padding = const EdgeInsets.only(left: 3),
    this.initialVerified = false,
  });

  /// Static helper to check raw user document data
  static bool isApproved(Map<String, dynamic>? data) {
    return VerificationService.isVerifiedFromRow(data);
  }

  @override
  Widget build(BuildContext context) {
    final cleanId = userId.trim();
    if (cleanId.isEmpty) {
      if (!initialVerified) return const SizedBox.shrink();
      return Padding(
        padding: padding,
        child: BlueTickIcon(size: size),
      );
    }

    return ValueListenableBuilder<int>(
      valueListenable: VerificationService.cacheVersionNotifier,
      builder: (context, _, __) {
        final bool? cached =
            VerificationService.getCachedVerifiedStatus(cleanId);
        if (cached == null) {
          unawaited(VerificationService.ensureUserVerifiedLoaded(cleanId));
        }
        final bool showBadge = cached ?? initialVerified;
        if (!showBadge) return const SizedBox.shrink();

        return Padding(
          padding: padding,
          child: BlueTickIcon(size: size),
        );
      },
    );
  }
}

/// Standalone icon widget for when verified status is already known
class BlueTickIcon extends StatelessWidget {
  final double size;
  const BlueTickIcon({super.key, this.size = 15});

  @override
  Widget build(BuildContext context) {
    return Icon(
      Icons.verified,
      color: const Color(0xFF1D9BF0),
      size: size,
    );
  }
}
