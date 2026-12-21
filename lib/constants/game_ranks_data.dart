// ═══════════════════════════════════════════════════════════════════════════════
// GAME RANKS DATA — Structured Game-to-Rank Mapping for Edit / Create Gamer ID
// File: lib/constants/game_ranks_data.dart
// ═══════════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

/// Canonical map of supported games to their exact in-season rank tier lists.
const Map<String, List<String>> GAME_RANKS = <String, List<String>>{
  'BGMI / PUBG Mobile': <String>[
    'Bronze',
    'Silver',
    'Gold',
    'Platinum',
    'Diamond',
    'Crown',
    'Ace',
    'Ace Master',
    'Ace Dominator',
    'Conqueror',
  ],
  'Free Fire': <String>[
    'Bronze',
    'Silver',
    'Gold',
    'Platinum',
    'Diamond',
    'Heroic',
    'Master',
    'Grandmaster',
  ],
  'Valorant': <String>[
    'Iron',
    'Bronze',
    'Silver',
    'Gold',
    'Platinum',
    'Diamond',
    'Ascendant',
    'Immortal',
    'Radiant',
  ],
  'COD Mobile': <String>[
    'Rookie',
    'Veteran',
    'Elite',
    'Pro',
    'Master',
    'Grand Master',
    'Legendary',
  ],
  'Mobile Legends': <String>[
    'Warrior',
    'Elite',
    'Master',
    'Grandmaster',
    'Epic',
    'Legend',
    'Mythic',
    'Mythical Honor',
    'Mythical Glory',
    'Mythical Immortal',
  ],
  'FC Mobile / eFootball': <String>[
    'Amateur',
    'Semi-Pro',
    'Professional',
    'World Class',
    'Legendary',
    'Division 3',
    'Division 2',
    'Division 1',
  ],
  'Other / Unranked': <String>[
    'Unranked',
  ],
};

class GameRanksData {
  GameRanksData._();

  static const String defaultGame = 'BGMI / PUBG Mobile';
  static const String otherGame = 'Other / Unranked';
  static const String unrankedLabel = 'Unranked';

  static List<String> get games => GAME_RANKS.keys.toList(growable: false);

  static const Map<String, String> gameIcons = <String, String>{
    'BGMI / PUBG Mobile': '🎖️',
    'Free Fire': '🔥',
    'Valorant': '⚡',
    'COD Mobile': '🎯',
    'Mobile Legends': '⚔️',
    'FC Mobile / eFootball': '⚽',
    'Other / Unranked': '🎮',
  };

  static const Map<String, Color> gameColors = <String, Color>{
    'BGMI / PUBG Mobile': Color(0xFFFF7A00),
    'Free Fire': Color(0xFFFF3B30),
    'Valorant': Color(0xFFFF4655),
    'COD Mobile': Color(0xFF00B4D8),
    'Mobile Legends': Color(0xFF8B5CF6),
    'FC Mobile / eFootball': Color(0xFF10B981),
    'Other / Unranked': Color(0xFF64748B),
  };

  static String getEmoji(String? gameName) {
    final canonical = resolveCanonicalGame(gameName);
    if (canonical != null && gameIcons.containsKey(canonical)) {
      return gameIcons[canonical]!;
    }
    return '🎮';
  }

  /// Resolves any saved or legacy game name (e.g. "BGMI", "PUBG", "COD",
  /// "MLBB", "FIFA", "BGMI (Battlegrounds Mobile India)") into one of the exact
  /// canonical keys in [GAME_RANKS]. Returns `null` if [raw] is null/empty.
  static String? resolveCanonicalGame(String? raw) {
    final cleaned = (raw ?? '').trim();
    if (cleaned.isEmpty) return null;

    if (GAME_RANKS.containsKey(cleaned)) return cleaned;

    final lower = cleaned.toLowerCase();
    for (final key in GAME_RANKS.keys) {
      if (key.toLowerCase() == lower) return key;
    }

    if (lower.contains('bgmi') ||
        lower.contains('pubg') ||
        lower.contains('battlegrounds mobile')) {
      return 'BGMI / PUBG Mobile';
    }
    if (lower == 'ff' ||
        lower.contains('free fire') ||
        lower.contains('freefire')) {
      return 'Free Fire';
    }
    if (lower.contains('valorant')) {
      return 'Valorant';
    }
    if (lower == 'cod' ||
        lower == 'codm' ||
        lower.contains('cod mobile') ||
        lower.contains('call of duty')) {
      return 'COD Mobile';
    }
    if (lower == 'mlbb' ||
        lower.contains('mobile legends') ||
        lower.contains('bang bang')) {
      return 'Mobile Legends';
    }
    if (lower.contains('fc mobile') ||
        lower.contains('efootball') ||
        lower.contains('e-football') ||
        lower.contains('fifa') ||
        lower == 'pes' ||
        lower.contains('pes /')) {
      return 'FC Mobile / eFootball';
    }
    if (lower.contains('other') || lower == 'unranked') {
      return otherGame;
    }

    // Legacy non-listed games (GTA, Fortnite, Minecraft, PC Games, etc.)
    return otherGame;
  }

  /// Returns the exact tier list for [gameName].
  static List<String> ranksForGame(String? gameName) {
    final canonical = resolveCanonicalGame(gameName);
    if (canonical != null && GAME_RANKS.containsKey(canonical)) {
      return GAME_RANKS[canonical]!;
    }
    return const <String>[];
  }

  /// Validates [rawRank] against the exact tier list of [gameName] and returns
  /// the canonical rank string if valid, or `null` if invalid/stale.
  static String? resolveValidRank(String? gameName, String? rawRank) {
    final canonicalGame = resolveCanonicalGame(gameName);
    if (canonicalGame == null) return null;
    final cleanedRank = (rawRank ?? '').trim();
    if (cleanedRank.isEmpty) return null;

    final tiers = GAME_RANKS[canonicalGame] ?? const <String>[];
    final lowerRank = cleanedRank.toLowerCase();
    for (final tier in tiers) {
      if (tier.toLowerCase() == lowerRank) {
        return tier;
      }
    }

    // Handle spacing/punctuation variations within the SAME game only
    // (e.g. "Grandmaster" <-> "Grand Master" in COD Mobile).
    final compactRank = lowerRank.replaceAll(RegExp(r'[\s\-_]+'), '');
    for (final tier in tiers) {
      final compactTier = tier.toLowerCase().replaceAll(RegExp(r'[\s\-_]+'), '');
      if (compactTier == compactRank) {
        return tier;
      }
    }

    return null;
  }

  static bool isValidRankForGame(String? gameName, String? rawRank) {
    return resolveValidRank(gameName, rawRank) != null;
  }

  /// Normalizes a raw map of `{ gameName: rank }` so every key is canonical
  /// and every stored rank is guaranteed valid for its game.
  static Map<String, String> sanitizeGameRanks(Map<dynamic, dynamic>? raw) {
    final result = <String, String>{};
    if (raw == null || raw.isEmpty) return result;

    raw.forEach((key, value) {
      final canonicalGame = resolveCanonicalGame(key?.toString());
      if (canonicalGame == null) return;
      final validRank = resolveValidRank(canonicalGame, value?.toString());
      if (validRank != null) {
        result[canonicalGame] = validRank;
      }
    });
    return result;
  }
}
