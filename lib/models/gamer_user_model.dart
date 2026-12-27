import 'dart:convert';
import 'package:games_khabar/services/supabase_service.dart';
import 'package:flutter/material.dart';
import '../constants/game_ranks_data.dart';
import '../utils/local_time_utils.dart';

enum RankBadgeType {
  none,
  ace,
  conqueror,
  kdKing,
}

class GamerRankBadge {
  final RankBadgeType type;
  final String label;
  final String emoji;
  final IconData icon;
  final Color primaryColor;
  final Color backgroundColor;
  final Color borderColor;

  const GamerRankBadge({
    required this.type,
    required this.label,
    required this.emoji,
    required this.icon,
    required this.primaryColor,
    required this.backgroundColor,
    required this.borderColor,
  });

  bool get isVisible => type != RankBadgeType.none;
}

class UserGameRank {
  final String id;
  final String gameName;
  final String gameId;
  final String claimedRank;
  final String verifiedRank;
  final bool isVerified;
  final String screenshotUrl;
  final String status;
  final DateTime? submittedAt;
  final String? rejectReason;
  final String ownerUid;

  const UserGameRank({
    this.id = '',
    required this.gameName,
    required this.gameId,
    required this.claimedRank,
    this.verifiedRank = '',
    this.isVerified = false,
    this.screenshotUrl = '',
    this.status = 'pending',
    this.submittedAt,
    this.rejectReason,
    this.ownerUid = '',
  });

  factory UserGameRank.fromMap(Map<String, dynamic> map) {
    DateTime? submitted;
    final rawSubmitted = map['submittedAt'];
    if (rawSubmitted is DateTime) {
      submitted = rawSubmitted;
    } else if (rawSubmitted is String) {
      submitted = DateTime.tryParse(rawSubmitted);
    } else if (rawSubmitted is int) {
      submitted = DateTime.fromMillisecondsSinceEpoch(rawSubmitted);
    } else {
      try {
        submitted = (rawSubmitted as dynamic)?.toDate();
      } catch (_) {}
    }

    return UserGameRank(
      id: map['id']?.toString() ?? '',
      gameName: map['gameName']?.toString() ?? 'BGMI',
      gameId: map['gameId']?.toString() ?? '',
      claimedRank: map['claimedRank']?.toString() ?? '',
      verifiedRank: map['verifiedRank']?.toString() ?? '',
      isVerified: map['isVerified'] == true,
      screenshotUrl: map['screenshotUrl']?.toString() ?? '',
      status: map['status']?.toString().toLowerCase().trim() ?? 'pending',
      submittedAt: submitted ?? DateTime.now(),
      rejectReason: map['rejectReason']?.toString(),
      ownerUid: map['ownerUid']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toMap() {
    return {
      if (id.isNotEmpty) 'id': id,
      'gameName': gameName,
      'gameId': gameId,
      'claimedRank': claimedRank,
      'verifiedRank': verifiedRank,
      'isVerified': isVerified,
      'screenshotUrl': screenshotUrl,
      'status': status,
      'submittedAt':
          (submittedAt ?? DateTime.now()).toIso8601String(),
      if (rejectReason != null && rejectReason!.isNotEmpty)
        'rejectReason': rejectReason,
      if (ownerUid.isNotEmpty) 'ownerUid': ownerUid,
    };
  }

  UserGameRank copyWith({
    String? id,
    String? gameName,
    String? gameId,
    String? claimedRank,
    String? verifiedRank,
    bool? isVerified,
    String? screenshotUrl,
    String? status,
    DateTime? submittedAt,
    String? rejectReason,
    String? ownerUid,
  }) {
    return UserGameRank(
      id: id ?? this.id,
      gameName: gameName ?? this.gameName,
      gameId: gameId ?? this.gameId,
      claimedRank: claimedRank ?? this.claimedRank,
      verifiedRank: verifiedRank ?? this.verifiedRank,
      isVerified: isVerified ?? this.isVerified,
      screenshotUrl: screenshotUrl ?? this.screenshotUrl,
      status: status ?? this.status,
      submittedAt: submittedAt ?? this.submittedAt,
      rejectReason: rejectReason ?? this.rejectReason,
      ownerUid: ownerUid ?? this.ownerUid,
    );
  }
}

class GamerUser {
  final String uid;
  final String username;
  final String displayName;
  final String photoUrl;
  final String coverUrl;
  final String bio;
  final String favoriteGame;
  final String selectedGame;
  final String primaryGame;
  final String rank;
  final String selectedRank;
  final String primaryRank;
  final Map<String, String> gameRanks;
  final double kdRatio;
  final RankBadgeType rankBadgeType;
  final int followersCount;
  final int followingCount;
  final int postsCount;
  final int likesReceived;
  final int reportsCount;
  final bool isVerified;
  final String verificationStatus;
  final bool isVerifiedBlue;
  final bool isBlueTickVerified;
  final String blueTickStatus;
  final bool isRankVerified;
  final String rankScreenshot;
  final String rankStatus;
  final String rankVerifiedBy;
  final String rankRejectReason;
  final bool isAdmin;
  final bool isOwner;
  final bool isBanned;
  final DateTime? bannedAt;
  final String? bannedReason;
  final String? bannedBy;
  final bool isDemoAccount;
  final int clipsCount;
  final int squadRoomsCount;
  final DateTime? verificationAppliedAt;
  final String gameId;
  final String inGameName;
  final String preferredRole;
  final String gender;
  final int? age;
  final DateTime? dateOfBirth;
  final int coins;
  final int level;
  final List<UserGameRank> games;
  final Map<String, dynamic>? verificationProgress;
  final DateTime? createdAt;
  final String activeFrame;
  final List<String> unlockedFrames;
  final String activeBadge;
  final List<String> unlockedBadges;
  final String chatColor;
  final List<String> unlockedChatColors;
  final bool isVipMember;
  final DateTime? vipTournamentPassUntil;
  final DateTime? leaderboardSpotlightUntil;
  final String referredBy; // Referral tracking link

  // ═══════════════════════════════════════════════════════════
  // PRIVACY FIELDS — Play Store ready
  // ═══════════════════════════════════════════════════════════
  final bool isPrivate;
  final bool showGameUid;
  final bool showMatchStats;
  final bool showSquad;
  final bool showAllies;
  final bool allowChallenges;
  final bool showGcoinsBalance;
  final bool showMainGameRank;
  final bool showOnlineLastSeen;
  final bool allowDirectMessages;
  final bool isRankPublic;
  final bool isUidPublic;
  final bool isCoinsPublic;
  final bool isMemberSincePublic;
  final bool isFollowingPublic;
  final bool isFollowersPublic;
  final bool isBioPublic;
  final bool isGamePublic;
  final bool isOnline;
  final DateTime? lastSeen;

  const GamerUser({
    required this.uid,
    required this.username,
    required this.displayName,
    this.photoUrl = '',
    this.coverUrl = '',
    this.bio = '',
    this.favoriteGame = 'BGMI / PUBG Mobile',
    this.selectedGame = '',
    this.primaryGame = '',
    this.rank = 'Unranked',
    this.selectedRank = '',
    this.primaryRank = '',
    this.gameRanks = const <String, String>{},
    this.kdRatio = 0.0,
    this.rankBadgeType = RankBadgeType.none,
    this.followersCount = 0,
    this.followingCount = 0,
    this.postsCount = 0,
    this.likesReceived = 0,
    this.reportsCount = 0,
    this.isVerified = false,
    this.verificationStatus = 'none',
    this.isVerifiedBlue = false,
    this.isBlueTickVerified = false,
    this.blueTickStatus = 'none',
    this.isRankVerified = false,
    this.rankScreenshot = '',
    this.rankStatus = 'None',
    this.rankVerifiedBy = '',
    this.rankRejectReason = '',
    this.isAdmin = false,
    this.isOwner = false,
    this.isBanned = false,
    this.bannedAt,
    this.bannedReason,
    this.bannedBy,
    this.isDemoAccount = false,
    this.clipsCount = 0,
    this.squadRoomsCount = 0,
    this.verificationAppliedAt,
    this.gameId = '',
    this.inGameName = '',
    this.preferredRole = 'All-Rounder',
    this.gender = '',
    this.age,
    this.dateOfBirth,
    this.coins = 100,
    this.level = 1,
    this.games = const [],
    this.verificationProgress,
    this.createdAt,
    this.activeFrame = '',
    this.unlockedFrames = const [],
    this.activeBadge = '',
    this.unlockedBadges = const [],
    this.chatColor = '#00FF66',
    this.unlockedChatColors = const [],
    this.isVipMember = false,
    this.vipTournamentPassUntil,
    this.leaderboardSpotlightUntil,
    this.referredBy = '',
    // Privacy defaults
    this.isPrivate = false,
    this.showGameUid = true,
    this.showMatchStats = true,
    this.showSquad = true,
    this.showAllies = true,
    this.allowChallenges = true,
    this.showGcoinsBalance = true,
    this.showMainGameRank = true,
    this.showOnlineLastSeen = true,
    this.allowDirectMessages = true,
    this.isRankPublic = true,
    this.isUidPublic = false,
    this.isCoinsPublic = true,
    this.isMemberSincePublic = false,
    this.isFollowingPublic = true,
    this.isFollowersPublic = true,
    this.isBioPublic = true,
    this.isGamePublic = true,
    this.isOnline = false,
    this.lastSeen,
  });

  bool get isPendingVerification {
    if (hasBlueTick) return false;
    final v = verificationStatus.toLowerCase().trim();
    final b = blueTickStatus.toLowerCase().trim();
    const pendingStatuses = {'pending', 'under_review', 'submitted', 'applied'};
    return pendingStatuses.contains(v) || pendingStatuses.contains(b);
  }
  bool get isRejectedVerification =>
      verificationStatus.toLowerCase().trim() == 'rejected' ||
      blueTickStatus.toLowerCase().trim() == 'rejected';

  bool get isRankPending => rankStatus.toLowerCase() == 'pending';
  bool get isRankApproved =>
      rankStatus.toLowerCase() == 'verified' || isRankVerified;
  bool get isRankRejected => rankStatus.toLowerCase() == 'rejected';

  bool get isOwnerUser {
    if (isOwner) return true;
    if (isAdmin) return true;
    final auth = SupabaseService.client.auth.currentUser;
    if (auth != null) {
      final authEmail = auth.email?.trim().toLowerCase() ?? '';
      if ((authEmail == 'tufailm483@gmail.com' || authEmail == 'raffayhardwarecompany@gmail.com') &&
          (uid.isEmpty || auth.id == uid)) {
        return true;
      }
    }
    final u = username.toLowerCase().trim();
    final d = displayName.toLowerCase().trim();
    return u == 'owner' || u == 'tufail' || u == 'tufailm483' || u == 'raffayhardwarecompany' || d == 'owner';
  }

  bool get hasBlueTick =>
      isOwnerUser ||
      isVerified ||
      ((isBlueTickVerified || isVerifiedBlue) &&
          (blueTickStatus == 'approved' ||
              blueTickStatus == 'verified' ||
              verificationStatus == 'verified' ||
              verificationStatus == 'approved'));

  bool get isVerifiedBadge => hasBlueTick;

  int get squadCount => followersCount;
  int get alliesCount => followingCount;
  bool get isSquadPublic => isFollowersPublic;
  bool get isAlliesPublic => isFollowingPublic;

  String get avatarUrl => photoUrl;
  String get gameName => primaryGame.isNotEmpty
      ? primaryGame
      : (favoriteGame.isNotEmpty ? favoriteGame : selectedGame);
  String get gamerRank => primaryRank.isNotEmpty
      ? primaryRank
      : (rank.isNotEmpty ? rank : selectedRank);

  String get email {
    final auth = SupabaseService.client.auth.currentUser;
    if (auth != null &&
        (uid.isEmpty || auth.id == uid) &&
        auth.email != null) {
      return auth.email!;
    }
    return '';
  }

  int get appPoints => (level * 100) + coins + (postsCount * 10);

  static String calculateAppRank(int points) => '';

  String get appRank =>
      isRankApproved ? (selectedRank.isNotEmpty ? selectedRank : rank) : '';

  String get verifiedOrAppRank {
    final verifiedGames =
        games.where((g) => g.isVerified || g.status == 'approved').toList();
    if (verifiedGames.isNotEmpty) {
      final top = verifiedGames.first;
      return top.verifiedRank.isNotEmpty ? top.verifiedRank : top.claimedRank;
    }
    return isRankApproved
        ? (selectedRank.isNotEmpty ? selectedRank : rank)
        : '';
  }

  GamerRankBadge getRankBadge() {
    if (isOwnerUser) {
      return const GamerRankBadge(
        type: RankBadgeType.none,
        label: '',
        emoji: '',
        icon: Icons.shield_outlined,
        primaryColor: Colors.transparent,
        backgroundColor: Colors.transparent,
        borderColor: Colors.transparent,
      );
    }

    if (!isRankApproved &&
        kdRatio <= 5.0 &&
        rankBadgeType != RankBadgeType.kdKing) {
      return const GamerRankBadge(
        type: RankBadgeType.none,
        label: '',
        emoji: '',
        icon: Icons.shield_outlined,
        primaryColor: Colors.transparent,
        backgroundColor: Colors.transparent,
        borderColor: Colors.transparent,
      );
    }

    final lowerRank =
        (selectedRank.isNotEmpty ? selectedRank : rank).toLowerCase().trim();
    if (kdRatio > 5.0 ||
        rankBadgeType == RankBadgeType.kdKing ||
        lowerRank.contains('kd king') ||
        lowerRank.contains('5+')) {
      return const GamerRankBadge(
        type: RankBadgeType.kdKing,
        label: 'K/D King',
        emoji: '💀',
        icon: Icons.dangerous_rounded,
        primaryColor: Color(0xFFFF2D55),
        backgroundColor: Color(0x33FF2D55),
        borderColor: Color(0x88FF2D55),
      );
    }

    if (rankBadgeType == RankBadgeType.conqueror ||
        lowerRank.contains('conqueror')) {
      return const GamerRankBadge(
        type: RankBadgeType.conqueror,
        label: 'Conqueror',
        emoji: '👑',
        icon: Icons.military_tech_rounded,
        primaryColor: Color(0xFFFF334B),
        backgroundColor: Color(0x33FF334B),
        borderColor: Color(0x99FF334B),
      );
    }

    if (rankBadgeType == RankBadgeType.ace || lowerRank.contains('ace')) {
      return const GamerRankBadge(
        type: RankBadgeType.ace,
        label: 'Ace',
        emoji: '⭐',
        icon: Icons.star_rounded,
        primaryColor: Color(0xFFFF9500),
        backgroundColor: Color(0x33FF9500),
        borderColor: Color(0x88FF9500),
      );
    }

    if (lowerRank.contains('crown') ||
        lowerRank.contains('master') ||
        lowerRank.contains('heroic') ||
        lowerRank.contains('legendary')) {
      return GamerRankBadge(
        type: RankBadgeType.ace,
        label: selectedRank.isNotEmpty ? selectedRank : rank,
        emoji: '🎖️',
        icon: Icons.workspace_premium_rounded,
        primaryColor: const Color(0xFFFF8A00),
        backgroundColor: const Color(0x33FF8A00),
        borderColor: const Color(0xFFFF8A00),
      );
    }

    return GamerRankBadge(
      type: isRankApproved ? RankBadgeType.none : RankBadgeType.none,
      label: selectedRank.isNotEmpty ? selectedRank : rank,
      emoji: '🛡️',
      icon: Icons.shield_outlined,
      primaryColor: const Color(0xFF00E5FF),
      backgroundColor: const Color(0x2200E5FF),
      borderColor: const Color(0x5500E5FF),
    );
  }

  int get accountAgeDays {
    if (createdAt != null) {
      final diff = DateTime.now().difference(createdAt!).inDays;
      if (diff > 0) return diff;
    }
    final auth = SupabaseService.client.auth.currentUser;
    if (auth != null && (uid.isEmpty || auth.id == uid)) {
      final c = DateTime.tryParse(auth.createdAt);
      if (c != null) {
        final diff = DateTime.now().difference(c).inDays;
        if (diff > 0) return diff;
      }
    }
    if (username.toLowerCase() == 'fua' ||
        displayName.toLowerCase() == 'fua') {
      return 14;
    }
    return createdAt != null ? 1 : 0;
  }

  bool get hasAvatar => true;
  bool get hasBio => bio.trim().isNotEmpty;
  bool get hasGameIdLinked => gameId.trim().isNotEmpty;
  bool get noReports => reportsCount == 0;

  static RankBadgeType _parseRankBadgeType(String? val) {
    if (val == null) return RankBadgeType.none;
    switch (val.toLowerCase()) {
      case 'ace':
        return RankBadgeType.ace;
      case 'conqueror':
        return RankBadgeType.conqueror;
      case 'kdking':
      case 'kd_king':
        return RankBadgeType.kdKing;
      default:
        return RankBadgeType.none;
    }
  }

  factory GamerUser.fromFirestore(dynamic doc) => GamerUser.fromSupabase(doc);
  factory GamerUser.fromSupabase(dynamic doc) {
    if (doc == null) return GamerUser.fromMap({}, '');
    try {
      final data = (doc as dynamic).data();
      if (data is Map<String, dynamic>) {
        return GamerUser.fromMap(data, (doc as dynamic).id?.toString());
      }
    } catch (_) {}
    if (doc is Map<String, dynamic>) {
      return GamerUser.fromMap(
          doc, doc['id']?.toString() ?? doc['uid']?.toString());
    }
    return GamerUser.fromMap({}, '');
  }

  factory GamerUser.fromMap(Map<String, dynamic> data, [String? fallbackUid]) {
    DateTime? parseDate(dynamic raw) {
      return LocalTimeUtils.tryParseLocal(raw);
    }

    final DateTime? created = parseDate(data['createdAt'] ?? data['created_at']);
    final DateTime? parsedLastSeen = parseDate(
      data['last_seen'] ??
          data['lastSeen'] ??
          data['last_active'] ??
          data['lastActive'] ??
          data['updated_at'] ??
          data['updatedAt'],
    );
    final DateTime? appliedAt = parseDate(data['verificationAppliedAt'] ?? data['verification_applied_at']);
    final DateTime? bannedTimestamp = parseDate(data['bannedAt'] ?? data['banned_at']);
    final DateTime? parsedDob = parseDate(
      data['dateOfBirth'] ?? data['date_of_birth'] ?? data['dob'],
    );
    final int? parsedAgeRaw = data['age'] is num
        ? (data['age'] as num).toInt()
        : int.tryParse(data['age']?.toString() ?? '');
    int? derivedAgeFromDob(DateTime dob) {
      final now = DateTime.now();
      int a = now.year - dob.year;
      if (now.month < dob.month ||
          (now.month == dob.month && now.day < dob.day)) {
        a--;
      }
      return a > 0 ? a : null;
    }
    final int? resolvedAge = parsedAgeRaw ?? (parsedDob != null ? derivedAgeFromDob(parsedDob) : null);

    final rawEmail = (data['email'] ?? '').toString().toLowerCase().trim();
    final authUser = SupabaseService.client.auth.currentUser;
    final bool isOwner = data['isOwner'] == true ||
        data['role']?.toString().toLowerCase() == 'owner' ||
        data['isAdmin'] == true ||
        rawEmail == 'tufailm483@gmail.com' ||
        rawEmail == 'raffayhardwarecompany@gmail.com' ||
        (authUser != null &&
            (authUser.email?.toLowerCase().trim() == 'tufailm483@gmail.com' || authUser.email?.toLowerCase().trim() == 'raffayhardwarecompany@gmail.com') &&
            ((fallbackUid ?? '') == authUser.id ||
                data['uid'] == authUser.id ||
                data['id'] == authUser.id));

    bool parseBoolFlag(dynamic val) {
      if (val == true || val == 1) return true;
      if (val is String) {
        final s = val.trim().toLowerCase();
        return s == 'true' || s == '1' || s == 't' || s == 'yes';
      }
      return false;
    }

    bool parseBoolWithDefault(dynamic val, {required bool defaultValue}) {
      if (val == null) return defaultValue;
      if (val is bool) return val;
      if (val is num) return val != 0;
      if (val is String) {
        final s = val.trim().toLowerCase();
        if (s == 'true' || s == '1' || s == 't' || s == 'yes') return true;
        if (s == 'false' || s == '0' || s == 'f' || s == 'no') return false;
      }
      return defaultValue;
    }

    final rawStatus =
        (data['verificationStatus'] ?? data['verification_status'])
            ?.toString()
            .toLowerCase()
            .trim();
    final String rawBlueStatus =
        (data['blueTickStatus'] ?? data['blue_tick_status'])
                ?.toString()
                .toLowerCase()
                .trim() ??
            '';
    final bool rawBlueTick = isOwner ||
        parseBoolFlag(data['isBlueTickVerified']) ||
        parseBoolFlag(data['blueTickVerified']) ||
        parseBoolFlag(data['is_blue_tick_verified']) ||
        parseBoolFlag(data['verified_badge']) ||
        parseBoolFlag(data['verifiedBadge']) ||
        parseBoolFlag(data['is_verified']) ||
        parseBoolFlag(data['isVerified']);
    final bool hasApprovedBlueTick = isOwner ||
        parseBoolFlag(data['is_verified']) ||
        parseBoolFlag(data['isVerified']) ||
        parseBoolFlag(data['verified_badge']) ||
        parseBoolFlag(data['verifiedBadge']) ||
        rawBlueStatus == 'approved' ||
        rawBlueStatus == 'verified' ||
        rawStatus == 'verified' ||
        rawStatus == 'approved' ||
        (rawBlueTick &&
            (rawBlueStatus.isEmpty ||
                rawBlueStatus == 'approved' ||
                rawBlueStatus == 'verified'));
    final String status = isOwner
        ? 'verified'
        : (rawStatus != null && rawStatus.isNotEmpty
            ? rawStatus
            : (hasApprovedBlueTick
                ? 'verified'
                : (rawBlueStatus.isNotEmpty ? rawBlueStatus : 'none')));

    final rawGames = data['games'];
    List<UserGameRank> parsedGames = [];
    if (rawGames is List) {
      for (final item in rawGames) {
        if (item is Map<String, dynamic>) {
          parsedGames.add(UserGameRank.fromMap(item));
        } else if (item is Map) {
          parsedGames.add(UserGameRank.fromMap(Map<String, dynamic>.from(item)));
        }
      }
    }

    final bool rawRankVerified = data['isRankVerified'] == true ||
        data['is_rank_verified'] == true ||
        parsedGames.any((g) => g.isVerified || g.status == 'approved');

    final int userLevel = (data['level'] as num?)?.toInt() ?? 1;
    final String rawPrimaryGame = [
      data['primary_game'],
      data['primaryGame'],
      data['selected_game'],
      data['selectedGame'],
      data['favorite_game'],
      data['favoriteGame'],
      data['game_name'],
      data['game'],
    ].map((e) => e?.toString().trim() ?? '').firstWhere(
          (s) => s.isNotEmpty && s.toLowerCase() != 'null',
          orElse: () => '',
        );

    final String rawRank = [
      data['primary_rank'],
      data['primaryRank'],
      data['selected_rank'],
      data['selectedRank'],
      data['gamer_rank'],
      data['rank'],
      data['tier'],
    ].map((e) => e?.toString().trim() ?? '').firstWhere(
          (s) =>
              s.isNotEmpty &&
              s.toLowerCase() != 'null' &&
              s.toLowerCase() != 'none' &&
              s.toLowerCase() != 'skip',
          orElse: () => '',
        );
    final String resolvedRank = rawRank.isNotEmpty ? rawRank : 'Unranked';

    Map<String, String> parsedGameRanks = <String, String>{};
    final dynamic rawGameRanksField = data['game_ranks'] ?? data['gameRanks'];
    if (rawGameRanksField is Map) {
      parsedGameRanks = GameRanksData.sanitizeGameRanks(rawGameRanksField);
    } else if (rawGameRanksField is String && rawGameRanksField.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawGameRanksField);
        if (decoded is Map) {
          parsedGameRanks = GameRanksData.sanitizeGameRanks(decoded);
        }
      } catch (_) {}
    }

    final String? canonicalPrimary =
        GameRanksData.resolveCanonicalGame(rawPrimaryGame);
    if (canonicalPrimary != null && !parsedGameRanks.containsKey(canonicalPrimary)) {
      final validPrimaryRank =
          GameRanksData.resolveValidRank(canonicalPrimary, rawRank);
      if (validPrimaryRank != null) {
        parsedGameRanks[canonicalPrimary] = validPrimaryRank;
      }
    }

    final DateTime? vipPassExpires = parseDate(
        data['vipTournamentPassUntil'] ?? data['vip_tournament_pass_until']);
    final DateTime? spotlightExpires = parseDate(
        data['leaderboardSpotlightUntil'] ?? data['leaderboard_spotlight_until']);

    final bool isVip = data['isVipMember'] == true ||
        data['is_vip_member'] == true ||
        (vipPassExpires != null && vipPassExpires.isAfter(DateTime.now()));

    final String rawUidStr = (data['uid'] ?? '').toString().trim();
    final String rawIdStr = (data['id'] ?? '').toString().trim();
    final RegExp uuidPattern = RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
    final String resolvedUid = (rawIdStr.isNotEmpty && uuidPattern.hasMatch(rawIdStr))
        ? rawIdStr
        : (rawUidStr.isNotEmpty
            ? rawUidStr
            : (rawIdStr.isNotEmpty ? rawIdStr : (fallbackUid ?? '')));

    final Map<String, dynamic> privMap = data['privacy_settings'] is Map
        ? Map<String, dynamic>.from(data['privacy_settings'])
        : <String, dynamic>{};

    final bool parsedIsPrivate = parseBoolWithDefault(
      data['is_private'] ?? data['isPrivate'] ?? privMap['is_private'],
      defaultValue: false,
    );
    final bool parsedShowGameUid = parseBoolWithDefault(
      data['show_game_uid'] ??
          data['showGameUid'] ??
          privMap['show_game_uid'] ??
          data['is_uid_public'] ??
          privMap['is_uid_public'],
      defaultValue: true,
    );
    final bool parsedShowMatchStats = parseBoolWithDefault(
      data['show_match_stats'] ??
          data['showMatchStats'] ??
          privMap['show_match_stats'],
      defaultValue: true,
    );
    final bool parsedShowSquad = parseBoolWithDefault(
      data['show_squad'] ??
          data['showSquad'] ??
          privMap['show_squad'] ??
          privMap['show_followers'] ??
          data['show_followers'] ??
          data['is_followers_public'],
      defaultValue: true,
    );
    final bool parsedShowAllies = parseBoolWithDefault(
      data['show_allies'] ??
          data['showAllies'] ??
          privMap['show_allies'] ??
          privMap['show_following'] ??
          data['show_following'] ??
          data['is_following_public'],
      defaultValue: true,
    );
    final bool parsedAllowChallenges = parseBoolWithDefault(
      data['allow_challenges'] ??
          data['allowChallenges'] ??
          privMap['allow_challenges'],
      defaultValue: true,
    );
    final bool parsedShowGcoins = parseBoolWithDefault(
      data['show_gcoins_balance'] ??
          data['showGcoinsBalance'] ??
          privMap['show_gcoins_balance'] ??
          data['is_coins_public'] ??
          privMap['is_coins_public'],
      defaultValue: true,
    );
    final bool parsedShowMainGameRank = parseBoolWithDefault(
      data['show_main_game_rank'] ??
          data['showMainGameRank'] ??
          privMap['show_main_game_rank'] ??
          data['is_rank_public'] ??
          data['is_game_public'] ??
          privMap['is_rank_public'],
      defaultValue: true,
    );
    final bool parsedShowOnlineLastSeen = parseBoolWithDefault(
      data['show_online_last_seen'] ??
          data['showOnlineLastSeen'] ??
          privMap['show_online_last_seen'],
      defaultValue: true,
    );
    final bool parsedAllowDirectMessages = parseBoolWithDefault(
      data['allow_direct_messages'] ??
          data['allowDirectMessages'] ??
          privMap['allow_direct_messages'],
      defaultValue: true,
    );

    final dynamic rawCoinsVal =
        data['g_coins'] ?? data['gCoins'] ?? data['coins'];
    final int resolvedCoins = rawCoinsVal is num
        ? rawCoinsVal.toInt()
        : (int.tryParse(rawCoinsVal?.toString() ?? '') ?? 0);

    return GamerUser(
      uid: resolvedUid,
      username: (data['username'] != null &&
              data['username'].toString().trim().isNotEmpty)
          ? data['username'].toString().trim()
          : (data['tag']?.toString().trim() ?? ''),
      displayName: [
        data['display_name'],
        data['displayName'],
        data['bgmiName'],
        data['full_name'],
        data['name'],
      ].map((e) => e?.toString().trim() ?? '').firstWhere(
            (s) => s.isNotEmpty && s.toLowerCase() != 'null',
            orElse: () => '',
          ),
      photoUrl: [
        data['avatar_url'],
        data['avatar'],
        data['photoUrl'],
        data['photo_url'],
        data['user_avatar'],
        data['profile_pic'],
        data['profile_image'],
        data['image_url'],
        data['picture'],
      ].map((e) => e?.toString().trim() ?? '').firstWhere(
            (s) => s.isNotEmpty && s.toLowerCase() != 'null',
            orElse: () => '',
          ),
      coverUrl: [
        data['cover_url'],
        data['coverUrl'],
      ].map((e) => e?.toString().trim() ?? '').firstWhere(
            (s) => s.isNotEmpty && s.toLowerCase() != 'null',
            orElse: () => '',
          ),
      bio: data['bio']?.toString() ?? '',
      favoriteGame: (data['primary_game'] ??
              data['primaryGame'] ??
              data['favoriteGame'] ??
              data['favorite_game'] ??
              data['game_name'] ??
              data['game'] ??
              'BGMI / PUBG Mobile')
          .toString(),
      selectedGame: data['primary_game']?.toString() ??
          data['primaryGame']?.toString() ??
          data['selectedGame']?.toString() ??
          data['selected_game']?.toString() ??
          data['favoriteGame']?.toString() ??
          data['favorite_game']?.toString() ??
          data['game_name']?.toString() ??
          data['game']?.toString() ??
          'BGMI / PUBG Mobile',
      primaryGame: rawPrimaryGame,
      rank: resolvedRank,
      selectedRank: data['primary_rank']?.toString() ??
          data['primaryRank']?.toString() ??
          data['selectedRank']?.toString() ??
          data['selected_rank']?.toString() ??
          resolvedRank,
      primaryRank: rawRank,
      gameRanks: Map<String, String>.unmodifiable(parsedGameRanks),
      kdRatio: (data['kd'] as num?)?.toDouble() ??
          (data['kdRatio'] as num?)?.toDouble() ??
          0.0,
      rankBadgeType: _parseRankBadgeType(data['rankBadgeType']?.toString()),
      followersCount: (data['followers_count'] as num?)?.toInt()
          ?? (data['followersCount'] as num?)?.toInt()
          ?? 0,
      followingCount: (data['following_count'] as num?)?.toInt()
          ?? (data['followingCount'] as num?)?.toInt()
          ?? 0,
      postsCount: (data['posts_count'] as num?)?.toInt()
          ?? (data['postsCount'] as num?)?.toInt()
          ?? 0,
      likesReceived: (data['likes_received'] as num?)?.toInt()
          ?? (data['likesReceived'] as num?)?.toInt()
          ?? 0,
      reportsCount: (data['reports_count'] as num?)?.toInt()
          ?? (data['reportsCount'] as num?)?.toInt()
          ?? 0,
      isVerified: hasApprovedBlueTick,
      verificationStatus: status,
      isVerifiedBlue: hasApprovedBlueTick,
      isBlueTickVerified: rawBlueTick,
      blueTickStatus: rawBlueStatus.isNotEmpty
          ? rawBlueStatus
          : (hasApprovedBlueTick ? 'approved' : 'none'),
      isRankVerified: rawRankVerified ||
          ((data['rankStatus'] ?? data['rank_status'])?.toString().toLowerCase() == 'verified'),
      rankScreenshot: data['rankScreenshot']?.toString() ??
          data['rank_proof_url']?.toString() ??
          '',
      rankStatus: (data['rankStatus'] ?? data['rank_status'])?.toString() ??
          (rawRankVerified ? 'Verified' : 'None'),
      rankVerifiedBy: data['rankVerifiedBy']?.toString() ?? '',
      rankRejectReason: data['rankRejectReason']?.toString() ?? '',
      isAdmin: data['isAdmin'] == true,
      isOwner: isOwner,
      isBanned: parseBoolFlag(data['is_banned']) ||
          parseBoolFlag(data['isBanned']) ||
          parseBoolFlag(data['banned']),
      bannedAt: bannedTimestamp,
      bannedReason: data['bannedReason']?.toString() ??
          data['banned_reason']?.toString(),
      bannedBy: data['bannedBy']?.toString(),
      isDemoAccount: data['isDemoAccount'] == true,
      clipsCount: (data['clipsCount'] as num?)?.toInt() ?? 0,
      squadRoomsCount: (data['squadRoomsCount'] as num?)?.toInt() ?? 0,
      verificationAppliedAt: appliedAt,
      gameId: [
        data['game_uid'],
        data['gameUid'],
        data['game_id'],
        data['bgmiUid'],
        data['gameId'],
        data['inGameId'],
      ].map((e) => e?.toString().trim() ?? '').firstWhere(
            (s) =>
                s.isNotEmpty &&
                s.toLowerCase() != 'not set' &&
                s.toLowerCase() != 'null' &&
                s != resolvedUid,
            orElse: () => '',
          ),
      inGameName: [
        data['in_game_name'],
        data['inGameName'],
        data['ign'],
      ].map((e) => e?.toString().trim() ?? '').firstWhere(
            (s) => s.isNotEmpty,
            orElse: () => '',
          ),
      preferredRole: [
        data['preferred_role'],
        data['preferredRole'],
        data['role_in_game'],
      ].map((e) => e?.toString().trim() ?? '').firstWhere(
            (s) => s.isNotEmpty,
            orElse: () => 'All-Rounder',
          ),
      gender: [
        data['gender'],
        data['sex'],
      ].map((e) => e?.toString().trim() ?? '').firstWhere(
            (s) => s.isNotEmpty,
            orElse: () => '',
          ),
      age: resolvedAge,
      dateOfBirth: parsedDob,
      coins: resolvedCoins,
      level: userLevel,
      games: parsedGames,
      verificationProgress: data['verificationProgress'] is Map
          ? Map<String, dynamic>.from(data['verificationProgress'])
          : null,
      createdAt: created,
      activeFrame: data['activeFrame']?.toString() ??
          data['active_frame']?.toString() ??
          '',
      unlockedFrames: List<String>.from(
          data['unlockedFrames'] ?? data['unlocked_frames'] ?? []),
      activeBadge: data['activeBadge']?.toString() ??
          data['active_badge']?.toString() ??
          '',
      unlockedBadges: List<String>.from(
          data['unlockedBadges'] ?? data['unlocked_badges'] ?? []),
      chatColor: data['chatColor']?.toString() ??
          data['chat_color']?.toString() ??
          '#00FF66',
      unlockedChatColors: List<String>.from(
          data['unlockedChatColors'] ?? data['unlocked_chat_colors'] ?? []),
      isVipMember: isVip,
      vipTournamentPassUntil: vipPassExpires,
      leaderboardSpotlightUntil: spotlightExpires,
      referredBy: (data['referred_by'] ?? data['referredBy'] ?? '').toString(),
      // Privacy fields
      isPrivate: parsedIsPrivate,
      showGameUid: parsedShowGameUid,
      showMatchStats: parsedShowMatchStats,
      showSquad: parsedShowSquad,
      showAllies: parsedShowAllies,
      allowChallenges: parsedAllowChallenges,
      showGcoinsBalance: parsedShowGcoins,
      showMainGameRank: parsedShowMainGameRank,
      showOnlineLastSeen: parsedShowOnlineLastSeen,
      allowDirectMessages: parsedAllowDirectMessages,
      isRankPublic: parsedShowMainGameRank,
      isUidPublic: parsedShowGameUid,
      isCoinsPublic: parsedShowGcoins,
      isMemberSincePublic: parseBoolWithDefault(
        data['is_member_since_public'],
        defaultValue: true,
      ),
      isFollowingPublic: parsedShowAllies,
      isFollowersPublic: parsedShowSquad,
      isBioPublic: parseBoolWithDefault(
        data['is_bio_public'],
        defaultValue: true,
      ),
      isGamePublic: parsedShowMainGameRank,
      isOnline: (() {
        final bool explicitlyOffline =
            data['is_online'] == false || data['isOnline'] == false;
        if (explicitlyOffline) return false;
        final bool rawFlag =
            parseBoolFlag(data['is_online']) || parseBoolFlag(data['isOnline']);
        if (parsedLastSeen != null) {
          final int diffSec = DateTime.now()
              .toUtc()
              .difference(parsedLastSeen.toUtc())
              .inSeconds;
          if (diffSec >= -300 && diffSec <= 180) return true;
          return false;
        }
        return rawFlag;
      })(),
      lastSeen: parsedLastSeen,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'uid': uid,
      'username': username.toLowerCase().trim(),
      'tag': username.toLowerCase().trim(),
      'displayName': displayName.trim(),
      'bgmiName': displayName.trim(),
      'photoUrl': photoUrl,
      'avatar': photoUrl,
      'avatar_url': photoUrl,
      'coverUrl': coverUrl,
      'cover_url': coverUrl,
      'bio': bio.trim(),
      'favoriteGame': favoriteGame,
      'selectedGame': selectedGame.isNotEmpty ? selectedGame : favoriteGame,
      'primaryGame': primaryGame.isNotEmpty ? primaryGame : favoriteGame,
      'primary_game': primaryGame.isNotEmpty ? primaryGame : favoriteGame,
      'rank': rank.trim(),
      'selectedRank': selectedRank.isNotEmpty ? selectedRank : rank.trim(),
      'primaryRank': primaryRank.isNotEmpty ? primaryRank : (selectedRank.isNotEmpty ? selectedRank : rank.trim()),
      'primary_rank': primaryRank.isNotEmpty ? primaryRank : (selectedRank.isNotEmpty ? selectedRank : rank.trim()),
      'gameRanks': gameRanks,
      'game_ranks': gameRanks,
      'tier': rank.trim(),
      'kdRatio': kdRatio,
      'kd': kdRatio,
      'rankBadgeType': rankBadgeType.name,
      'followersCount': followersCount,
      'followingCount': followingCount,
      'postsCount': postsCount,
      'likesReceived': likesReceived,
      'reportsCount': reportsCount,
      'isVerified': isVerified,
      'verificationStatus': verificationStatus,
      'isVerifiedBlue': isVerifiedBlue,
      'isBlueTickVerified': isBlueTickVerified,
      'blueTickVerified': isBlueTickVerified,
      'blueTickStatus': blueTickStatus,
      'isRankVerified': isRankApproved,
      'rankScreenshot': rankScreenshot,
      'rankStatus': rankStatus,
      'rankVerifiedBy': rankVerifiedBy,
      'rankRejectReason': rankRejectReason,
      'isAdmin': isAdmin,
      'isOwner': isOwner || isOwnerUser,
      'isBanned': isBanned,
      if (bannedAt != null) 'bannedAt': bannedAt!.toIso8601String(),
      if (bannedReason != null && bannedReason!.isNotEmpty)
        'bannedReason': bannedReason,
      if (bannedBy != null && bannedBy!.isNotEmpty) 'bannedBy': bannedBy,
      'isDemoAccount': isDemoAccount,
      'clipsCount': clipsCount,
      'squadRoomsCount': squadRoomsCount,
      'verificationAppliedAt': verificationAppliedAt?.toIso8601String(),
      'gameId': gameId.trim(),
      'bgmiUid': gameId.trim(),
      'inGameName': inGameName.trim(),
      'in_game_name': inGameName.trim(),
      'preferredRole': preferredRole,
      'preferred_role': preferredRole,
      if (gender.trim().isNotEmpty) 'gender': gender.trim(),
      if (age != null) 'age': age,
      if (dateOfBirth != null)
        'dateOfBirth': dateOfBirth!.toIso8601String(),
      'coins': coins,
      'level': level,
      'appPoints': appPoints,
      'appRank': appRank,
      'activeFrame': activeFrame,
      'unlockedFrames': unlockedFrames,
      'activeBadge': activeBadge,
      'unlockedBadges': unlockedBadges,
      'chatColor': chatColor,
      'unlockedChatColors': unlockedChatColors,
      'isVipMember': isVipMember,
      if (vipTournamentPassUntil != null)
        'vipTournamentPassUntil': vipTournamentPassUntil!.toIso8601String(),
      if (leaderboardSpotlightUntil != null)
        'leaderboardSpotlightUntil':
            leaderboardSpotlightUntil!.toIso8601String(),
      'games': games.map((g) => g.toMap()).toList(),
      'referred_by': referredBy,
      'verificationProgress': {
        'postsCount': postsCount,
        'likesReceived': likesReceived,
        'followersCount': followersCount,
        'accountAgeDays': accountAgeDays,
        'hasGameIdLinked': hasGameIdLinked,
        'hasAvatar': hasAvatar,
        'noReports': noReports,
        'clipsCount': clipsCount,
        'squadRoomsCount': squadRoomsCount,
        'verificationStatus': verificationStatus,
      },
      'createdAt': (createdAt ?? DateTime.now()).toIso8601String(),
      'updatedAt': DateTime.now().toIso8601String(),
      // Privacy fields
      'is_private': isPrivate,
      'show_game_uid': showGameUid,
      'show_match_stats': showMatchStats,
      'show_squad': showSquad,
      'show_allies': showAllies,
      'allow_challenges': allowChallenges,
      'show_gcoins_balance': showGcoinsBalance,
      'show_main_game_rank': showMainGameRank,
      'show_online_last_seen': showOnlineLastSeen,
      'allow_direct_messages': allowDirectMessages,
      'show_followers': showSquad,
      'show_following': showAllies,
      'is_rank_public': showMainGameRank,
      'is_uid_public': showGameUid,
      'is_coins_public': showGcoinsBalance,
      'is_member_since_public': isMemberSincePublic,
      'is_following_public': isFollowingPublic,
      'is_followers_public': isFollowersPublic,
      'is_bio_public': isBioPublic,
      'is_game_public': showMainGameRank,
      'is_online': isOnline,
      if (lastSeen != null) 'last_seen': lastSeen!.toUtc().toIso8601String(),
    };
  }

  GamerUser copyWith({
    String? uid,
    String? username,
    String? displayName,
    String? photoUrl,
    String? coverUrl,
    String? bio,
    String? favoriteGame,
    String? selectedGame,
    String? primaryGame,
    String? rank,
    String? selectedRank,
    String? primaryRank,
    Map<String, String>? gameRanks,
    double? kdRatio,
    RankBadgeType? rankBadgeType,
    int? followersCount,
    int? followingCount,
    int? postsCount,
    int? likesReceived,
    int? reportsCount,
    bool? isVerified,
    String? verificationStatus,
    bool? isVerifiedBlue,
    bool? isBlueTickVerified,
    String? blueTickStatus,
    bool? isRankVerified,
    String? rankScreenshot,
    String? rankStatus,
    String? rankVerifiedBy,
    String? rankRejectReason,
    bool? isAdmin,
    bool? isOwner,
    bool? isBanned,
    DateTime? bannedAt,
    String? bannedReason,
    String? bannedBy,
    bool? isDemoAccount,
    int? clipsCount,
    int? squadRoomsCount,
    DateTime? verificationAppliedAt,
    String? gameId,
    String? inGameName,
    String? preferredRole,
    String? gender,
    int? age,
    DateTime? dateOfBirth,
    int? coins,
    int? level,
    List<UserGameRank>? games,
    Map<String, dynamic>? verificationProgress,
    DateTime? createdAt,
    String? activeFrame,
    List<String>? unlockedFrames,
    String? activeBadge,
    List<String>? unlockedBadges,
    String? chatColor,
    List<String>? unlockedChatColors,
    bool? isVipMember,
    DateTime? vipTournamentPassUntil,
    DateTime? leaderboardSpotlightUntil,
    String? referredBy,
    bool? isPrivate,
    bool? showGameUid,
    bool? showMatchStats,
    bool? showSquad,
    bool? showAllies,
    bool? allowChallenges,
    bool? showGcoinsBalance,
    bool? showMainGameRank,
    bool? showOnlineLastSeen,
    bool? allowDirectMessages,
    bool? isRankPublic,
    bool? isUidPublic,
    bool? isCoinsPublic,
    bool? isMemberSincePublic,
    bool? isFollowingPublic,
    bool? isFollowersPublic,
    bool? isBioPublic,
    bool? isGamePublic,
    bool? isOnline,
    DateTime? lastSeen,
  }) {
    return GamerUser(
      uid: uid ?? this.uid,
      username: username ?? this.username,
      displayName: displayName ?? this.displayName,
      photoUrl: photoUrl ?? this.photoUrl,
      coverUrl: coverUrl ?? this.coverUrl,
      bio: bio ?? this.bio,
      favoriteGame: favoriteGame ?? this.favoriteGame,
      selectedGame: selectedGame ?? this.selectedGame,
      primaryGame: primaryGame ?? this.primaryGame,
      rank: rank ?? this.rank,
      selectedRank: selectedRank ?? this.selectedRank,
      primaryRank: primaryRank ?? this.primaryRank,
      gameRanks: gameRanks != null
          ? Map<String, String>.unmodifiable(gameRanks)
          : this.gameRanks,
      kdRatio: kdRatio ?? this.kdRatio,
      rankBadgeType: rankBadgeType ?? this.rankBadgeType,
      followersCount: followersCount ?? this.followersCount,
      followingCount: followingCount ?? this.followingCount,
      postsCount: postsCount ?? this.postsCount,
      likesReceived: likesReceived ?? this.likesReceived,
      reportsCount: reportsCount ?? this.reportsCount,
      isVerified: isVerified ?? this.isVerified,
      verificationStatus: verificationStatus ?? this.verificationStatus,
      isVerifiedBlue: isVerifiedBlue ?? this.isVerifiedBlue,
      isBlueTickVerified: isBlueTickVerified ?? this.isBlueTickVerified,
      blueTickStatus: blueTickStatus ?? this.blueTickStatus,
      isRankVerified: isRankVerified ?? this.isRankVerified,
      rankScreenshot: rankScreenshot ?? this.rankScreenshot,
      rankStatus: rankStatus ?? this.rankStatus,
      rankVerifiedBy: rankVerifiedBy ?? this.rankVerifiedBy,
      rankRejectReason: rankRejectReason ?? this.rankRejectReason,
      isAdmin: isAdmin ?? this.isAdmin,
      isOwner: isOwner ?? this.isOwner,
      isBanned: isBanned ?? this.isBanned,
      bannedAt: bannedAt ?? this.bannedAt,
      bannedReason: bannedReason ?? this.bannedReason,
      bannedBy: bannedBy ?? this.bannedBy,
      isDemoAccount: isDemoAccount ?? this.isDemoAccount,
      clipsCount: clipsCount ?? this.clipsCount,
      squadRoomsCount: squadRoomsCount ?? this.squadRoomsCount,
      verificationAppliedAt:
          verificationAppliedAt ?? this.verificationAppliedAt,
      gameId: gameId ?? this.gameId,
      inGameName: inGameName ?? this.inGameName,
      preferredRole: preferredRole ?? this.preferredRole,
      gender: gender ?? this.gender,
      age: age ?? this.age,
      dateOfBirth: dateOfBirth ?? this.dateOfBirth,
      coins: coins ?? this.coins,
      level: level ?? this.level,
      games: games ?? this.games,
      verificationProgress: verificationProgress ?? this.verificationProgress,
      createdAt: createdAt ?? this.createdAt,
      activeFrame: activeFrame ?? this.activeFrame,
      unlockedFrames: unlockedFrames ?? this.unlockedFrames,
      activeBadge: activeBadge ?? this.activeBadge,
      unlockedBadges: unlockedBadges ?? this.unlockedBadges,
      chatColor: chatColor ?? this.chatColor,
      unlockedChatColors: unlockedChatColors ?? this.unlockedChatColors,
      isVipMember: isVipMember ?? this.isVipMember,
      vipTournamentPassUntil:
          vipTournamentPassUntil ?? this.vipTournamentPassUntil,
      leaderboardSpotlightUntil:
          leaderboardSpotlightUntil ?? this.leaderboardSpotlightUntil,
      referredBy: referredBy ?? this.referredBy,
      isPrivate: isPrivate ?? this.isPrivate,
      showGameUid: showGameUid ?? this.showGameUid,
      showMatchStats: showMatchStats ?? this.showMatchStats,
      showSquad: showSquad ?? this.showSquad,
      showAllies: showAllies ?? this.showAllies,
      allowChallenges: allowChallenges ?? this.allowChallenges,
      showGcoinsBalance: showGcoinsBalance ?? this.showGcoinsBalance,
      showMainGameRank: showMainGameRank ?? this.showMainGameRank,
      showOnlineLastSeen: showOnlineLastSeen ?? this.showOnlineLastSeen,
      allowDirectMessages: allowDirectMessages ?? this.allowDirectMessages,
      isRankPublic: isRankPublic ?? showMainGameRank ?? this.isRankPublic,
      isUidPublic: isUidPublic ?? showGameUid ?? this.isUidPublic,
      isCoinsPublic: isCoinsPublic ?? showGcoinsBalance ?? this.isCoinsPublic,
      isMemberSincePublic: isMemberSincePublic ?? this.isMemberSincePublic,
      isFollowingPublic: isFollowingPublic ?? this.isFollowingPublic,
      isFollowersPublic: isFollowersPublic ?? this.isFollowersPublic,
      isBioPublic: isBioPublic ?? this.isBioPublic,
      isGamePublic: isGamePublic ?? showMainGameRank ?? this.isGamePublic,
      isOnline: isOnline ?? this.isOnline,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }
}
