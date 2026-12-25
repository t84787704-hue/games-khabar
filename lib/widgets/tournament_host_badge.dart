// ===============================================================================
// TOURNAMENT HOST BADGE WIDGETS
// File: lib/widgets/tournament_host_badge.dart
// ===============================================================================

import 'package:flutter/material.dart';
import '../services/theme_service.dart';

/// Distinct "HOST" pill badge rendered next to a user's name on Profile
/// whenever `profiles.role == 'tournament_host'` (independent of `is_verified`).
class TournamentHostBadge extends StatelessWidget {
  final bool compact;

  const TournamentHostBadge({
    super.key,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6.5 : 8,
        vertical: compact ? 2.5 : 3,
      ),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [
            Color(0xFF7C3AED), // Vibrant purple
            Color(0xFFFF6B00), // Energetic orange
          ],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF7C3AED).withOpacity(0.28),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.emoji_events_rounded,
            color: Colors.white,
            size: compact ? 10.5 : 12,
          ),
          SizedBox(width: compact ? 3 : 4),
          Text(
            'HOST',
            style: TextStyle(
              color: Colors.white,
              fontSize: compact ? 9.5 : 10.5,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.7,
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

/// Subtle "Hosted by: <name> · HOST" label for tournament list cards and
/// tournament detail headers created by a Tournament Host.
class TournamentHostedByLabel extends StatelessWidget {
  final String hostName;
  final bool onGradientBanner;

  const TournamentHostedByLabel({
    super.key,
    required this.hostName,
    this.onGradientBanner = false,
  });

  @override
  Widget build(BuildContext context) {
    final cleanName = hostName.trim().isNotEmpty ? hostName.trim() : 'Tournament Host';
    final bool isDark = ThemeService.isDarkMode;

    if (onGradientBanner) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
        decoration: BoxDecoration(
          color: Colors.black.withOpacity(0.28),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: const Color(0xFFC084FC).withOpacity(0.55),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.shield_rounded,
              size: 13,
              color: Color(0xFFF59E0B),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                'Hosted by: $cleanName',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 5),
              child: Text(
                '·',
                style: TextStyle(
                  color: Colors.white70,
                  fontWeight: FontWeight.w900,
                  fontSize: 12,
                ),
              ),
            ),
            const TournamentHostBadge(compact: true),
          ],
        ),
      );
    }

    final Color chipBg = isDark
        ? const Color(0xFF7C3AED).withOpacity(0.14)
        : const Color(0xFFF3E8FF);
    final Color chipBorder = isDark
        ? const Color(0xFFA855F7).withOpacity(0.38)
        : const Color(0xFFD8B4FE);
    final Color labelText = isDark
        ? const Color(0xFFE9D5FF)
        : const Color(0xFF581C87);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: chipBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: chipBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.shield_rounded,
            size: 12.5,
            color: isDark ? const Color(0xFFFF9F43) : const Color(0xFFEA580C),
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              'Hosted by: $cleanName',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: labelText,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4.5),
            child: Text(
              '·',
              style: TextStyle(
                color: labelText.withOpacity(0.75),
                fontWeight: FontWeight.w900,
                fontSize: 11.5,
              ),
            ),
          ),
          const TournamentHostBadge(compact: true),
        ],
      ),
    );
  }
}

/// Clean "Official · Gamers ID" pill badge rendered on official/admin-created
/// tournament cards in the Gamers ID Official tab.
class TournamentOfficialBadge extends StatelessWidget {
  final bool compact;

  const TournamentOfficialBadge({
    super.key,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    final Color accent =
        isDark ? const Color(0xFF00FF88) : const Color(0xFF047857);
    final Color chipBg = isDark
        ? const Color(0xFF00FF88).withOpacity(0.12)
        : const Color(0xFFECFDF5);
    final Color chipBorder = isDark
        ? const Color(0xFF00FF88).withOpacity(0.38)
        : const Color(0xFF6EE7B7);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 9.5,
        vertical: compact ? 3 : 4,
      ),
      decoration: BoxDecoration(
        color: chipBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: chipBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.verified_rounded,
            size: compact ? 12 : 13.5,
            color: accent,
          ),
          const SizedBox(width: 5),
          Text(
            'Official · Gamers ID',
            style: TextStyle(
              color: accent,
              fontSize: compact ? 10.5 : 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}
