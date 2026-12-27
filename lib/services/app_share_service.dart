import 'package:share_plus/share_plus.dart';

/// Centralized External Share Service ensuring every item shared OUTSIDE the app
/// (WhatsApp, SMS, system share sheets, etc.) automatically appends the Google
/// Play Store link from a single centralized config.
///
/// NOTE: Never call this service when publishing in-app posts, reposts, or
/// internal content inside the app.
class AppShareService {
  static const String appName = 'Gamers ID';
  static const String packageName = 'com.gameskhabar.games_khabar';
  static const String playStoreUrl =
      'https://play.google.com/store/apps/details?id=$packageName';

  static const String defaultDownloadCta =
      '📲 Download $appName on Google Play Store:';

  /// Appends the centralized Google Play Store app link to external share text
  /// without duplicating it if already included.
  static String appendPlayStoreLink(
    String text, {
    String? ctaLine,
  }) {
    final trimmed = text.trim();
    if (trimmed.contains(playStoreUrl)) {
      return trimmed;
    }
    final cta = (ctaLine != null && ctaLine.trim().isNotEmpty)
        ? ctaLine.trim()
        : defaultDownloadCta;
    if (trimmed.isEmpty) {
      return '$cta\n$playStoreUrl';
    }
    return '$trimmed\n\n$cta\n$playStoreUrl';
  }

  /// Shares arbitrary external text with the Google Play Store link appended.
  static Future<void> shareExternalText(
    String text, {
    String? subject,
    String? ctaLine,
  }) async {
    final payload = appendPlayStoreLink(text, ctaLine: ctaLine);
    await Share.share(payload, subject: subject);
  }

  /// Shares external files along with text that includes the Play Store link.
  static Future<void> shareExternalFiles(
    List<XFile> files, {
    String? text,
    String? subject,
    String? ctaLine,
  }) async {
    final payload = appendPlayStoreLink(text ?? '', ctaLine: ctaLine);
    await Share.shareXFiles(
      files,
      subject: subject,
      text: payload,
    );
  }

  /// 📲 Direct App Share - shares the app with description and Play Store link
  static Future<void> shareApp() async {
    const body = '🎮 *Gamers ID* - Pakistan\'s #1 Gaming & Esports App!\n\n'
        '🔥 Rozana BGMI aur Free Fire tournaments khelein, unique Gamer ID banayein, doston ke sath feed share karein aur real coins jeetein!';

    await shareExternalText(
      body,
      ctaLine: '📲 Abhi Google Play Store se download karein:',
    );
  }

  /// Share Gaming News article with Play Store download link
  static Future<void> shareNews({
    required String title,
    String? description,
    String? gameName,
    String? sourceUrl,
  }) async {
    final buffer = StringBuffer();
    final gameTag = (gameName != null && gameName.trim().isNotEmpty)
        ? ' [$gameName]'
        : '';
    buffer.writeln('🎮 $title$gameTag');

    if (description != null && description.trim().isNotEmpty) {
      final cleanDesc = description.trim();
      final snippet = cleanDesc.length > 200
          ? '${cleanDesc.substring(0, 200)}...'
          : cleanDesc;
      buffer.writeln();
      buffer.writeln(snippet);
    }

    if (sourceUrl != null && sourceUrl.isNotEmpty) {
      buffer.writeln();
      buffer.writeln('🔗 Source: $sourceUrl');
    }

    await shareExternalText(
      buffer.toString(),
      ctaLine:
          '📲 Puri gaming news, updates aur esports matches ke liye Gamers ID download karein:',
    );
  }

  /// Share community post externally with Play Store link
  static Future<void> sharePost({
    required String authorName,
    String? username,
    required String content,
    String? gameTag,
    String? videoUrl,
    String? imageUrl,
  }) async {
    final buffer = StringBuffer();
    final handle =
        (username != null && username.isNotEmpty) ? ' (@$username)' : '';
    buffer.writeln('🎮 $authorName$handle on Gamers ID');
    if (gameTag != null && gameTag.isNotEmpty) {
      buffer.writeln('🕹️ Game: $gameTag');
    }
    if (content.isNotEmpty) {
      buffer.writeln();
      buffer.writeln(content);
    }
    if (videoUrl != null && videoUrl.isNotEmpty) {
      buffer.writeln();
      buffer.writeln('🎬 Video: $videoUrl');
    } else if (imageUrl != null && imageUrl.isNotEmpty) {
      buffer.writeln();
      buffer.writeln('🖼️ Image: $imageUrl');
    }

    await shareExternalText(
      buffer.toString(),
      ctaLine: '📲 Gamers ID App Play Store se download karein:',
    );
  }

  /// Share tournament challenge externally with Play Store link
  static Future<void> shareTournament({
    required String title,
    required String game,
    required String prize,
    required String fee,
    String? map,
  }) async {
    final buffer = StringBuffer();
    buffer.writeln('🏆 *Tournament Challenge on Gamers ID!*');
    buffer.writeln('⚔️ $title ($game)');
    if (map != null && map.isNotEmpty) {
      buffer.writeln('🗺️ Map: $map');
    }
    if (prize.trim().isNotEmpty) {
      buffer.writeln('💰 Prize: $prize | 🎟️ Entry: $fee');
    } else {
      buffer.writeln('🎟️ Entry: $fee');
    }

    await shareExternalText(
      buffer.toString(),
      ctaLine:
          'Hamare sath tournament khelein aur real coins jeetein! Abhi Gamers ID download karein:',
    );
  }

  /// Share tournament or match win proof externally with Play Store link
  static Future<void> shareWinProof({
    required String tournamentTitle,
    String? game,
    String? teamName,
    String? proofImageUrl,
  }) async {
    final buffer = StringBuffer();
    buffer.writeln('🏆 *Match Win Proof on Gamers ID!*');
    if (tournamentTitle.trim().isNotEmpty) {
      final gameSuffix =
          (game != null && game.trim().isNotEmpty) ? ' (${game.trim()})' : '';
      buffer.writeln('⚔️ ${tournamentTitle.trim()}$gameSuffix');
    }
    if (teamName != null && teamName.trim().isNotEmpty) {
      buffer.writeln('🛡️ Team: ${teamName.trim()}');
    }
    if (proofImageUrl != null && proofImageUrl.trim().isNotEmpty) {
      buffer.writeln();
      buffer.writeln('📸 Proof: ${proofImageUrl.trim()}');
    }

    await shareExternalText(
      buffer.toString(),
      ctaLine:
          '📲 Join tournaments and compete with squads on Gamers ID:',
    );
  }

  /// Share gamer profile externally with Play Store link
  static Future<void> shareProfile({
    required String displayName,
    required String username,
    String? game,
    String? rank,
    int? squadCount,
    int? followersCount,
    int? postsCount,
    String? bio,
  }) async {
    final resolvedSquadCount = squadCount ?? followersCount;
    final buffer = StringBuffer();
    buffer.writeln('🎮 Gamer Profile: $displayName (@$username)');
    if (game != null && game.isNotEmpty) {
      buffer.writeln('🕹️ Game: $game ${rank != null ? "($rank)" : ""}');
    }
    if (resolvedSquadCount != null || postsCount != null) {
      buffer.writeln(
          '🛡️ Squad: ${resolvedSquadCount ?? 0} | 📝 Posts: ${postsCount ?? 0}');
    }
    if (bio != null && bio.isNotEmpty) {
      buffer.writeln('💬 "$bio"');
    }

    await shareExternalText(
      buffer.toString(),
      ctaLine:
          'Mera profile dekhein aur mere sath khelein! Gamers ID download karein:',
    );
  }

  /// Share esports team externally with Play Store link
  static Future<void> shareTeam({
    required String teamName,
    required String teamTag,
    required String game,
    String? leaderName,
    int? wins,
    int? points,
  }) async {
    final buffer = StringBuffer();
    buffer.writeln('🛡️ Team $teamName [$teamTag]');
    buffer.writeln('🎮 Game: $game');
    if (leaderName != null && leaderName.isNotEmpty) {
      buffer.writeln('👑 Leader: $leaderName');
    }
    if (wins != null || points != null) {
      buffer.writeln('🏆 Wins: ${wins ?? 0} | 🏅 Points: ${points ?? 0}');
    }

    await shareExternalText(
      buffer.toString(),
      ctaLine:
          'Hamari team ko challenge karein ya join karein! Gamers ID download karein:',
    );
  }

  /// Share referral / invite code externally with Play Store link
  static Future<void> shareInviteCode({required String inviteCode}) async {
    final body = '🎮 Gamers ID par aao aur Free 200 G-Coins pao!\n\n'
        'Mera referral code lagao: $inviteCode';

    await shareExternalText(
      body,
      ctaLine: '📲 Play Store se abhi Gamers ID download karein:',
    );
  }

  /// Share tournament victory externally with Play Store link
  static Future<void> shareVictory({
    required String tournamentTitle,
    required String winningTeamName,
    required int prizeCoins,
  }) async {
    final body = '🏆 CHAMPIONS ALERT! 🏆\n\n'
        'Squad "$winningTeamName" has won the $tournamentTitle!\n'
        '💰 Prize Won: $prizeCoins Coins';

    await shareExternalText(
      body,
      ctaLine: '📲 Gamers ID par tournament battles khelein aur rewards jeetein:',
    );
  }
}
