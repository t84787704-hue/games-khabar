import 'dart:convert';
import 'dart:math';

/// Represents a single top-winner placement tier (e.g., #1 -> PKR 300).
class PrizeWinnerTier {
  final int rank;
  final int amountPkr;
  final String label;

  const PrizeWinnerTier({
    required this.rank,
    required this.amountPkr,
    this.label = '',
  });

  String get displayRank => '#$rank';

  String get displayLabel {
    final trimmed = label.trim();
    if (trimmed.isNotEmpty) return trimmed;
    switch (rank) {
      case 1:
        return '1st Place (Champion)';
      case 2:
        return '2nd Place (Runner-Up)';
      case 3:
        return '3rd Place';
      default:
        return '#$rank Place';
    }
  }

  PrizeWinnerTier copyWith({
    int? rank,
    int? amountPkr,
    String? label,
  }) {
    return PrizeWinnerTier(
      rank: rank ?? this.rank,
      amountPkr: amountPkr ?? this.amountPkr,
      label: label ?? this.label,
    );
  }

  Map<String, dynamic> toJson() => {
        'r': rank,
        'a': amountPkr,
        if (label.trim().isNotEmpty) 'l': label.trim(),
      };

  factory PrizeWinnerTier.fromJson(Map<String, dynamic> json) {
    final int r = _parseInt(
      json['r'] ?? json['rank'] ?? json['position'] ?? json['place'],
      fallback: 1,
    ).clamp(1, 500);
    final int a = _parseInt(
      json['a'] ??
          json['amount_pkr'] ??
          json['amountPkr'] ??
          json['amount'] ??
          json['prize'] ??
          json['reward'] ??
          json['pkr'],
      fallback: 0,
    ).clamp(0, 10000000);
    final String l =
        (json['l'] ?? json['label'] ?? json['title'] ?? '').toString().trim();
    return PrizeWinnerTier(rank: r, amountPkr: a, label: l);
  }
}

/// Dynamic financial & placement breakdown evaluated for a specific participant count.
class DynamicPoolBreakdown {
  final int participantCount;
  final int entryFeePerSlot;
  final int collectedPoolPkr;
  final List<PrizeWinnerTier> effectiveTopWinners;
  final int topWinnersTotalPkr;
  final bool refundEnabled;
  final int refundStartRank;
  final int refundEndRank;
  final int refundSlotsCount;
  final int refundAmountPerSlotPkr;
  final int totalRefundPkr;
  final int totalPlayerPayoutsPkr;
  final int appCommissionPkr;
  final double appCommissionPercent;
  final bool exceedsPool;
  final int overflowPkr;
  final bool hasOverlappingRanks;
  final bool exceedsParticipantSlots;

  const DynamicPoolBreakdown({
    required this.participantCount,
    required this.entryFeePerSlot,
    required this.collectedPoolPkr,
    required this.effectiveTopWinners,
    required this.topWinnersTotalPkr,
    required this.refundEnabled,
    required this.refundStartRank,
    required this.refundEndRank,
    required this.refundSlotsCount,
    required this.refundAmountPerSlotPkr,
    required this.totalRefundPkr,
    required this.totalPlayerPayoutsPkr,
    required this.appCommissionPkr,
    required this.appCommissionPercent,
    required this.exceedsPool,
    required this.overflowPkr,
    required this.hasOverlappingRanks,
    required this.exceedsParticipantSlots,
  });

  int get totalPaidPositions =>
      effectiveTopWinners.length + refundSlotsCount;

  /// Resolves the payout amount & category for a specific 1-based [rank].
  /// Returns `null` if [rank] is not eligible for a reward or refund.
  ({String category, int amountPkr, String label})? payoutForRank(int rank) {
    for (final t in effectiveTopWinners) {
      if (t.rank == rank && t.amountPkr > 0) {
        return (
          category: 'top_winner',
          amountPkr: t.amountPkr,
          label: t.displayLabel,
        );
      }
    }
    if (refundEnabled &&
        refundSlotsCount > 0 &&
        refundAmountPerSlotPkr > 0 &&
        rank >= refundStartRank &&
        rank <= refundEndRank) {
      return (
        category: 'fee_refund',
        amountPkr: refundAmountPerSlotPkr,
        label: 'Entry-Fee Refund',
      );
    }
    return null;
  }
}

/// Configurable dynamic position-wise reward, fee-refund, and app-commission
/// distribution for a Reward Tournament (works for 5, 10, 20, 50+ participants).
///
/// Stored schema-safely inside `tournaments.rules` as `[PRIZE_DIST:<base64url>]`
/// without requiring any database schema migrations.
class TournamentPrizeDistribution {
  /// `'percent'` (dynamic percentage of remaining slots after top winners)
  /// or `'count'` (explicit count / rank range).
  static const String refundModePercent = 'percent';
  static const String refundModeCount = 'count';

  final List<PrizeWinnerTier> topWinners;
  final bool refundEnabled;
  final String refundMode; // 'percent' or 'count'
  final int refundPercent; // 0..100 (% of remaining participants after top winners)
  final int refundCount; // explicit refund slots when refundMode == 'count'
  final int refundStartRank;
  final int refundEndRank; // legacy / explicit end rank
  final int refundAmountPkr; // 0 => auto-use entryFeePerSlot when refundMatchesEntryFee
  final bool refundMatchesEntryFee;

  const TournamentPrizeDistribution({
    required this.topWinners,
    this.refundEnabled = false,
    this.refundMode = refundModePercent,
    this.refundPercent = 50,
    this.refundCount = 0,
    this.refundStartRank = 4,
    this.refundEndRank = 0,
    this.refundAmountPkr = 0,
    this.refundMatchesEntryFee = false,
  });

  /// Creates a dynamic smart default for ANY slot count (5, 10, 20, 50+)
  /// that keeps Top 3 + dynamic refunds inside the collected pool while
  /// leaving a clean positive App Commission (~10–15%).
  factory TournamentPrizeDistribution.smartDefault({
    required int maxSlots,
    required int feePerSlot,
  }) {
    final int safeSlots = maxSlots.clamp(2, 500);
    final int safeFee = feePerSlot.clamp(0, 100000);
    final int collectedPool = safeSlots * safeFee;

    if (safeSlots < 4) {
      final int firstPrize = collectedPool > 0
          ? ((collectedPool * 0.85) / 10).floor() * 10
          : 300;
      return TournamentPrizeDistribution(
        topWinners: <PrizeWinnerTier>[
          PrizeWinnerTier(
            rank: 1,
            amountPkr: firstPrize > 0 ? firstPrize : (collectedPool > 0 ? collectedPool : 300),
          ),
        ],
        refundEnabled: false,
        refundMode: refundModePercent,
        refundPercent: 0,
        refundCount: 0,
        refundStartRank: 2,
        refundEndRank: 0,
        refundAmountPkr: safeFee,
        refundMatchesEntryFee: false,
      );
    }

    // Scale Top 3 sensibly for small (5, 10, 20) vs large (50+) rooms
    List<PrizeWinnerTier> top;
    int defaultRefundPct = 50;
    if (collectedPool <= 0 || collectedPool >= 2000) {
      top = const [
        PrizeWinnerTier(rank: 1, amountPkr: 300),
        PrizeWinnerTier(rank: 2, amountPkr: 200),
        PrizeWinnerTier(rank: 3, amountPkr: 100),
      ];
      defaultRefundPct = 65;
    } else {
      // Reserve ~55% of pool for Top 3, ~30–35% for refunds, ~10–15% for App Commission
      final int topBudget = (collectedPool * 0.55).floor();
      int r1 = ((topBudget * 0.50) / 10).floor() * 10;
      int r2 = ((topBudget * 0.32) / 10).floor() * 10;
      int r3 = ((topBudget * 0.18) / 10).floor() * 10;
      if (r1 <= 0) r1 = max(10, (topBudget * 0.5).floor());
      if (r2 <= 0) r2 = max(5, (topBudget * 0.3).floor());
      if (r3 <= 0) r3 = max(5, (topBudget * 0.2).floor());
      top = [
        PrizeWinnerTier(rank: 1, amountPkr: r1),
        PrizeWinnerTier(rank: 2, amountPkr: r2),
        PrizeWinnerTier(rank: 3, amountPkr: r3),
      ];
      final int remainingSlots = max(0, safeSlots - 3);
      final int refundBudget = max(0, (collectedPool * 0.88).floor() - (r1 + r2 + r3));
      if (safeFee > 0 && remainingSlots > 0) {
        final int affordable = (refundBudget ~/ safeFee).clamp(0, remainingSlots);
        defaultRefundPct = ((affordable * 100) / remainingSlots).floor().clamp(0, 100);
      } else {
        defaultRefundPct = 50;
      }
    }

    final int remainingSlots = max(0, safeSlots - top.length);
    final int computedRefunds =
        ((remainingSlots * defaultRefundPct) / 100).floor().clamp(0, remainingSlots);
    final int startRank = top.length + 1;
    final int endRank = computedRefunds > 0 ? startRank + computedRefunds - 1 : 0;

    return TournamentPrizeDistribution(
      topWinners: top,
      refundEnabled: safeFee > 0 && computedRefunds > 0,
      refundMode: refundModePercent,
      refundPercent: defaultRefundPct,
      refundCount: computedRefunds,
      refundStartRank: startRank,
      refundEndRank: endRank,
      refundAmountPkr: safeFee,
      refundMatchesEntryFee: false,
    );
  }

  /// True when at least one payout or refund tier is configured.
  bool get hasConfiguredPayouts =>
      activeTopWinners.isNotEmpty ||
      (refundEnabled &&
          (refundMode == refundModePercent
              ? refundPercent > 0
              : (refundCount > 0 || refundEndRank >= refundStartRank)));

  List<PrizeWinnerTier> get activeTopWinners {
    final sorted = topWinners.where((t) => t.amountPkr > 0).toList()
      ..sort((a, b) => a.rank.compareTo(b.rank));
    return sorted;
  }

  int get highestTopWinnerRank {
    int maxR = 0;
    for (final t in topWinners) {
      if (t.rank > maxR) maxR = t.rank;
    }
    return maxR;
  }

  int get topWinnersTotalPkr {
    int sum = 0;
    for (final t in topWinners) {
      if (t.amountPkr > 0) sum += t.amountPkr;
    }
    return sum;
  }

  /// Evaluates dynamic Top Winners, Fee Refunds, and App Commission for ANY
  /// [participantCount] (e.g., 5, 10, 20, 50+) and [entryFeePerSlot].
  DynamicPoolBreakdown evaluateForParticipants({
    required int participantCount,
    required int entryFeePerSlot,
  }) {
    final int safePlayers = participantCount.clamp(1, 500);
    final int safeFee = entryFeePerSlot.clamp(0, 100000);
    final int collectedPool = safePlayers * safeFee;

    final List<PrizeWinnerTier> effWinners = activeTopWinners
        .where((t) => t.rank <= safePlayers)
        .toList();
    int topSum = 0;
    int maxWinnerRank = 0;
    for (final t in effWinners) {
      topSum += t.amountPkr;
      if (t.rank > maxWinnerRank) maxWinnerRank = t.rank;
    }

    // Respect Admin's saved manual refund amount whenever > 0; only fall back
    // to entry fee per slot if refundAmountPkr was not explicitly set.
    final int effectiveRefundFee =
        (!refundMatchesEntryFee && refundAmountPkr > 0)
            ? refundAmountPkr
            : (refundMatchesEntryFee && safeFee > 0)
                ? safeFee
                : (refundAmountPkr > 0 ? refundAmountPkr : safeFee);

    int effStart = refundStartRank > 0
        ? refundStartRank
        : (maxWinnerRank > 0 ? maxWinnerRank + 1 : 4);
    if (refundMode == refundModePercent) {
      // Dynamic % always begins cleanly right after top winners
      effStart = max(effStart, maxWinnerRank + 1);
    }

    int effRefundSlots = 0;
    int effEnd = 0;
    bool exceedsSlots = false;

    if (refundEnabled && effectiveRefundFee > 0) {
      final int availableAfterStart = max(0, safePlayers - effStart + 1);
      final int explicitCount = refundCount > 0
          ? refundCount
          : (refundEndRank >= effStart ? (refundEndRank - effStart + 1) : 0);
      if (refundMode == refundModePercent) {
        final int pct = refundPercent.clamp(0, 100);
        if (pct > 0) {
          effRefundSlots = ((availableAfterStart * pct) / 100)
              .floor()
              .clamp(0, availableAfterStart);
          effEnd = effRefundSlots > 0 ? effStart + effRefundSlots - 1 : 0;
        } else if (explicitCount > 0) {
          final int rawEnd = effStart + explicitCount - 1;
          exceedsSlots = rawEnd > safePlayers;
          effRefundSlots = explicitCount.clamp(0, availableAfterStart);
          effEnd = effRefundSlots > 0 ? effStart + effRefundSlots - 1 : 0;
        }
      } else {
        if (explicitCount > 0) {
          final int rawEnd = effStart + explicitCount - 1;
          exceedsSlots = rawEnd > safePlayers;
          effRefundSlots = explicitCount.clamp(0, availableAfterStart);
          effEnd = effRefundSlots > 0 ? effStart + effRefundSlots - 1 : 0;
        } else if (refundPercent > 0) {
          final int pct = refundPercent.clamp(0, 100);
          effRefundSlots = ((availableAfterStart * pct) / 100)
              .floor()
              .clamp(0, availableAfterStart);
          effEnd = effRefundSlots > 0 ? effStart + effRefundSlots - 1 : 0;
        }
      }
    }

    bool hasOverlap = false;
    if (refundEnabled && effRefundSlots > 0) {
      for (final t in effWinners) {
        if (t.rank >= effStart && t.rank <= effEnd) {
          hasOverlap = true;
          break;
        }
      }
    }

    final int totalRefunds = effRefundSlots * effectiveRefundFee;
    final int totalPayouts = topSum + totalRefunds;
    final int rawCommission = collectedPool - totalPayouts;
    final bool exceedsPool = collectedPool > 0 && totalPayouts > collectedPool;
    final int overflow = exceedsPool ? (totalPayouts - collectedPool) : 0;
    final int commissionPkr = max(0, rawCommission);
    final double commissionPct = collectedPool > 0
        ? (commissionPkr * 100.0 / collectedPool)
        : 0.0;

    return DynamicPoolBreakdown(
      participantCount: safePlayers,
      entryFeePerSlot: safeFee,
      collectedPoolPkr: collectedPool,
      effectiveTopWinners: effWinners,
      topWinnersTotalPkr: topSum,
      refundEnabled: refundEnabled && effRefundSlots > 0,
      refundStartRank: effStart,
      refundEndRank: effEnd,
      refundSlotsCount: effRefundSlots,
      refundAmountPerSlotPkr: effectiveRefundFee,
      totalRefundPkr: totalRefunds,
      totalPlayerPayoutsPkr: totalPayouts,
      appCommissionPkr: commissionPkr,
      appCommissionPercent: commissionPct,
      exceedsPool: exceedsPool,
      overflowPkr: overflow,
      hasOverlappingRanks: hasOverlap,
      exceedsParticipantSlots: exceedsSlots,
    );
  }

  /// Auto-fits refund count/percentage so Top Winners + Refunds stay within
  /// [collectedPool] (optionally reserving [targetCommissionPercent] for App Commission).
  TournamentPrizeDistribution autoFitRefundsToPool({
    required int maxSlots,
    required int feePerSlot,
    int targetCommissionPercent = 10,
  }) {
    final int safeSlots = maxSlots.clamp(2, 500);
    final int safeFee = feePerSlot.clamp(0, 100000);
    final int collectedPool = safeSlots * safeFee;
    final int startRank = (highestTopWinnerRank + 1).clamp(1, safeSlots + 1);
    final int effectiveRefund =
        (!refundMatchesEntryFee && refundAmountPkr > 0)
            ? refundAmountPkr
            : (refundMatchesEntryFee && safeFee > 0)
                ? safeFee
                : (refundAmountPkr > 0 ? refundAmountPkr : (safeFee > 0 ? safeFee : 50));

    final int commissionReserve =
        ((collectedPool * targetCommissionPercent.clamp(0, 50)) / 100).floor();
    int availableForRefunds = collectedPool - commissionReserve - topWinnersTotalPkr;
    if (availableForRefunds < effectiveRefund) {
      // Fallback: use full remaining pool without forcing commission reserve
      availableForRefunds = collectedPool - topWinnersTotalPkr;
    }

    final int remainingSlots = max(0, safeSlots - startRank + 1);
    if (availableForRefunds < effectiveRefund ||
        effectiveRefund <= 0 ||
        remainingSlots <= 0) {
      return copyWith(
        refundEnabled: false,
        refundPercent: 0,
        refundCount: 0,
        refundStartRank: startRank,
        refundEndRank: 0,
        refundAmountPkr: effectiveRefund,
      );
    }

    final int affordableCount =
        (availableForRefunds ~/ effectiveRefund).clamp(0, remainingSlots);
    final int computedPct =
        ((affordableCount * 100) / remainingSlots).floor().clamp(0, 100);
    final int computedEnd = startRank + affordableCount - 1;

    return copyWith(
      refundEnabled: affordableCount > 0,
      refundPercent: computedPct,
      refundCount: affordableCount,
      refundStartRank: startRank,
      refundEndRank: affordableCount > 0 ? computedEnd : 0,
      refundAmountPkr: effectiveRefund,
    );
  }

  TournamentPrizeDistribution copyWith({
    List<PrizeWinnerTier>? topWinners,
    bool? refundEnabled,
    String? refundMode,
    int? refundPercent,
    int? refundCount,
    int? refundStartRank,
    int? refundEndRank,
    int? refundAmountPkr,
    bool? refundMatchesEntryFee,
  }) {
    return TournamentPrizeDistribution(
      topWinners: topWinners ?? this.topWinners,
      refundEnabled: refundEnabled ?? this.refundEnabled,
      refundMode: refundMode ?? this.refundMode,
      refundPercent: refundPercent ?? this.refundPercent,
      refundCount: refundCount ?? this.refundCount,
      refundStartRank: refundStartRank ?? this.refundStartRank,
      refundEndRank: refundEndRank ?? this.refundEndRank,
      refundAmountPkr: refundAmountPkr ?? this.refundAmountPkr,
      refundMatchesEntryFee:
          refundMatchesEntryFee ?? this.refundMatchesEntryFee,
    );
  }

  Map<String, dynamic> toJson() => {
        'v': 2,
        'tw': topWinners
            .where((t) => t.amountPkr > 0)
            .map((t) => t.toJson())
            .toList(),
        're': refundEnabled,
        'rm': refundMode,
        'rp': refundPercent.clamp(0, 100),
        'rc': refundCount.clamp(0, 500),
        'rs': refundStartRank,
        'rx': refundEndRank,
        'ra': refundAmountPkr,
        'rf': refundMatchesEntryFee,
      };

  String toBase64UrlToken() {
    return base64UrlEncode(utf8.encode(jsonEncode(toJson())));
  }

  static TournamentPrizeDistribution? fromJson(dynamic raw) {
    if (raw == null) return null;
    Map<String, dynamic>? map;
    if (raw is Map<String, dynamic>) {
      map = raw;
    } else if (raw is Map) {
      map = Map<String, dynamic>.from(raw);
    } else if (raw is String && raw.trim().isNotEmpty) {
      final trimmed = raw.trim();
      try {
        dynamic decoded = jsonDecode(trimmed);
        // Handle double-encoded JSON strings from JSONB/text columns
        if (decoded is String && decoded.trim().isNotEmpty) {
          decoded = jsonDecode(decoded.trim());
        }
        if (decoded is Map) {
          map = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        return fromBase64UrlToken(trimmed);
      }
    }
    if (map == null) return null;

    dynamic rawWinners = map['tw'] ??
        map['top_winners'] ??
        map['topWinners'] ??
        map['winners'] ??
        map['top_3_winners'] ??
        map['top3'] ??
        map['prizes'] ??
        map['rewards'];
    if (rawWinners is String && rawWinners.trim().isNotEmpty) {
      try {
        rawWinners = jsonDecode(rawWinners.trim());
      } catch (_) {}
    }
    final List<PrizeWinnerTier> winners = [];
    if (rawWinners is List) {
      for (int i = 0; i < rawWinners.length; i++) {
        final item = rawWinners[i];
        if (item is Map) {
          winners.add(
            PrizeWinnerTier.fromJson(Map<String, dynamic>.from(item)),
          );
        } else {
          final amt = _parseInt(item);
          if (amt > 0) {
            winners.add(PrizeWinnerTier(rank: i + 1, amountPkr: amt));
          }
        }
      }
    } else if (rawWinners is Map) {
      rawWinners.forEach((k, v) {
        final rank = _parseInt(k);
        final amt = _parseInt(v);
        if (rank > 0 && amt > 0) {
          winners.add(PrizeWinnerTier(rank: rank, amountPkr: amt));
        }
      });
    }
    if (winners.isEmpty) {
      final int p1 = _parseInt(
        map['first_prize'] ??
            map['first_prize_pkr'] ??
            map['rank_1_prize'] ??
            map['rank1_prize'] ??
            map['prize_1'] ??
            map['top_1_prize'] ??
            map['winner_1_prize'] ??
            map['winner1'] ??
            map['first'] ??
            map['1'],
      );
      final int p2 = _parseInt(
        map['second_prize'] ??
            map['second_prize_pkr'] ??
            map['rank_2_prize'] ??
            map['rank2_prize'] ??
            map['prize_2'] ??
            map['top_2_prize'] ??
            map['winner_2_prize'] ??
            map['winner2'] ??
            map['second'] ??
            map['2'],
      );
      final int p3 = _parseInt(
        map['third_prize'] ??
            map['third_prize_pkr'] ??
            map['rank_3_prize'] ??
            map['rank3_prize'] ??
            map['prize_3'] ??
            map['top_3_prize'] ??
            map['winner_3_prize'] ??
            map['winner3'] ??
            map['third'] ??
            map['3'],
      );
      if (p1 > 0) winners.add(PrizeWinnerTier(rank: 1, amountPkr: p1));
      if (p2 > 0) winners.add(PrizeWinnerTier(rank: 2, amountPkr: p2));
      if (p3 > 0) winners.add(PrizeWinnerTier(rank: 3, amountPkr: p3));
    }
    winners.sort((a, b) => a.rank.compareTo(b.rank));

    final int version = _parseInt(map['v'], fallback: 1);
    final int refundStart = _parseInt(
      map['rs'] ??
          map['refund_start_rank'] ??
          map['refundStartRank'] ??
          map['refund_from'],
      fallback: winners.isNotEmpty ? winners.last.rank + 1 : 4,
    ).clamp(1, 500);
    final int refundEnd = _parseInt(
      map['rx'] ??
          map['refund_end_rank'] ??
          map['refundEndRank'] ??
          map['refund_to'],
      fallback: 0,
    ).clamp(0, 500);
    final int refundAmount = _parseInt(
      map['ra'] ??
          map['refund_amount_pkr'] ??
          map['refundAmountPkr'] ??
          map['refund_amount'] ??
          map['refundAmount'] ??
          map['refund_pkr'],
      fallback: 0,
    ).clamp(0, 1000000);

    final String rawMode = (map['rm'] ??
            map['refund_mode'] ??
            map['refundMode'] ??
            '')
        .toString()
        .trim()
        .toLowerCase();
    final int legacyCount =
        refundEnd >= refundStart ? (refundEnd - refundStart + 1) : 0;
    final int refundCnt = _parseInt(
      map['rc'] ??
          map['refund_count'] ??
          map['refundCount'] ??
          map['refund_slots'] ??
          map['refundSlots'],
      fallback: legacyCount,
    ).clamp(0, 500);

    final String mode = (rawMode == refundModePercent || rawMode == 'percentage')
        ? refundModePercent
        : ((rawMode == refundModeCount ||
                rawMode == 'fixed' ||
                rawMode == 'ranks' ||
                rawMode == 'range')
            ? refundModeCount
            : (refundCnt > 0 && !map.containsKey('rp') && !map.containsKey('refund_percent')
                ? refundModeCount
                : (version >= 2 ? refundModePercent : refundModeCount)));

    final int refundPct = _parseInt(
      map['rp'] ?? map['refund_percent'] ?? map['refundPercent'],
      fallback: 50,
    ).clamp(0, 100);

    final bool hasExplicitRefundFlag = map.containsKey('re') ||
        map.containsKey('refund_enabled') ||
        map.containsKey('refundEnabled');
    final bool refundEnabled = hasExplicitRefundFlag
        ? _parseBool(
            map['re'] ?? map['refund_enabled'] ?? map['refundEnabled'],
          )
        : (refundAmount > 0 &&
            (refundCnt > 0 ||
                refundEnd >= refundStart ||
                (mode == refundModePercent && refundPct > 0)));

    final bool hasExplicitMatchFee = map.containsKey('rf') ||
        map.containsKey('refund_matches_entry_fee') ||
        map.containsKey('refundMatchesEntryFee');
    final bool matchesEntryFee = hasExplicitMatchFee
        ? _parseBool(
            map['rf'] ??
                map['refund_matches_entry_fee'] ??
                map['refundMatchesEntryFee'],
          )
        : (refundAmount <= 0);

    final dist = TournamentPrizeDistribution(
      topWinners: winners,
      refundEnabled: refundEnabled,
      refundMode: mode,
      refundPercent: refundPct,
      refundCount: refundCnt,
      refundStartRank: refundStart,
      refundEndRank: refundEnd,
      refundAmountPkr: refundAmount,
      refundMatchesEntryFee: matchesEntryFee,
    );
    return dist.hasConfiguredPayouts ? dist : null;
  }

  static TournamentPrizeDistribution? fromBase64UrlToken(String token) {
    final clean = token.replaceAll(RegExp(r'\s+'), '').trim();
    if (clean.isEmpty) return null;
    // Support raw JSON if stored directly inside marker
    if (clean.startsWith('{') && clean.endsWith('}')) {
      try {
        final decoded = jsonDecode(clean);
        if (decoded is Map) {
          return fromJson(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {}
    }
    try {
      final normalized = base64Url.normalize(clean);
      final jsonStr = utf8.decode(base64Url.decode(normalized));
      final decoded = jsonDecode(jsonStr);
      if (decoded is Map) {
        return fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      try {
        final normalized = base64.normalize(clean);
        final jsonStr = utf8.decode(base64.decode(normalized));
        final decoded = jsonDecode(jsonStr);
        if (decoded is Map) {
          return fromJson(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {}
    }
    return null;
  }
}

/// Represents a single Admin-verified eligible placement in a settled tournament.
class SettledPlacementEntry {
  final int rank;
  final String teamId;
  final String teamName;
  final List<String> memberIds;
  final String category; // 'top_winner' or 'fee_refund'
  final int totalPayoutPkr;
  final bool proofVerified;

  const SettledPlacementEntry({
    required this.rank,
    required this.teamId,
    required this.teamName,
    required this.memberIds,
    required this.category,
    required this.totalPayoutPkr,
    this.proofVerified = true,
  });

  bool get isTopWinner => category == 'top_winner';
  bool get isFeeRefund => category == 'fee_refund';

  String get displayBadge {
    if (isTopWinner) {
      switch (rank) {
        case 1:
          return '🥇 #1 Champion';
        case 2:
          return '🥈 #2 Runner-Up';
        case 3:
          return '🥉 #3 Third Place';
        default:
          return '🏆 #$rank Winner';
      }
    }
    return '🔄 #$rank Entry-Fee Refund';
  }

  Map<String, dynamic> toJson() => {
        'r': rank,
        if (teamId.trim().isNotEmpty) 'tid': teamId.trim(),
        'tn': teamName.trim(),
        'm': memberIds,
        'c': category,
        'p': totalPayoutPkr,
        'v': proofVerified,
      };

  factory SettledPlacementEntry.fromJson(Map<String, dynamic> json) {
    final rawMembers = json['m'] ?? json['member_ids'];
    final List<String> members = [];
    if (rawMembers is List) {
      for (final item in rawMembers) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty) members.add(s);
      }
    }
    return SettledPlacementEntry(
      rank: _parseInt(json['r'] ?? json['rank'], fallback: 1).clamp(1, 500),
      teamId: (json['tid'] ?? json['team_id'] ?? '').toString().trim(),
      teamName: (json['tn'] ?? json['team_name'] ?? '').toString().trim(),
      memberIds: members,
      category: (json['c'] ?? json['category'] ?? 'top_winner').toString().trim(),
      totalPayoutPkr: _parseInt(json['p'] ?? json['payout_pkr'], fallback: 0).clamp(0, 10000000),
      proofVerified: json['v'] != false,
    );
  }
}

/// Admin Result Settlement record persisted schema-safely in `tournaments.rules`
/// as `[SETTLEMENT:<base64url>]` so only verified eligible winners/refundees
/// unlock payout submission.
class TournamentResultSettlement {
  final bool isSettled;
  final String settledBy;
  final DateTime? settledAt;
  final int participantCount;
  final int collectedPoolPkr;
  final int appCommissionPkr;
  final bool proofScreenshotsVerified;
  final List<SettledPlacementEntry> placements;

  const TournamentResultSettlement({
    required this.isSettled,
    this.settledBy = 'Admin',
    this.settledAt,
    this.participantCount = 0,
    this.collectedPoolPkr = 0,
    this.appCommissionPkr = 0,
    this.proofScreenshotsVerified = true,
    required this.placements,
  });

  int get totalDistributedPkr {
    int sum = 0;
    for (final p in placements) {
      sum += p.totalPayoutPkr;
    }
    return sum;
  }

  SettledPlacementEntry? get firstPlace {
    for (final p in placements) {
      if (p.rank == 1) return p;
    }
    return placements.isNotEmpty ? placements.first : null;
  }

  /// Finds the verified eligible placement for [userId] (or any of [teamIds]).
  /// Returns `null` if the user is NOT eligible for a reward or fee refund.
  SettledPlacementEntry? findPlacementForUser({
    required String userId,
    Iterable<String> teamIds = const [],
  }) {
    final cleanUid = userId.trim().toLowerCase();
    final Set<String> teamIdSet = teamIds
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    if (cleanUid.isEmpty && teamIdSet.isEmpty) return null;

    for (final p in placements) {
      if (!p.proofVerified || p.totalPayoutPkr <= 0) continue;
      if (cleanUid.isNotEmpty &&
          p.memberIds.any((m) => m.trim().toLowerCase() == cleanUid)) {
        return p;
      }
      if (p.teamId.isNotEmpty &&
          teamIdSet.contains(p.teamId.trim().toLowerCase())) {
        return p;
      }
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        's': isSettled,
        'by': settledBy,
        if (settledAt != null) 'at': settledAt!.toUtc().toIso8601String(),
        'n': participantCount,
        'pool': collectedPoolPkr,
        'comm': appCommissionPkr,
        'pv': proofScreenshotsVerified,
        'pl': placements.map((e) => e.toJson()).toList(),
      };

  String toBase64UrlToken() {
    return base64UrlEncode(utf8.encode(jsonEncode(toJson())));
  }

  static TournamentResultSettlement? fromJson(dynamic raw) {
    if (raw == null) return null;
    Map<String, dynamic>? map;
    if (raw is Map<String, dynamic>) {
      map = raw;
    } else if (raw is Map) {
      map = Map<String, dynamic>.from(raw);
    } else if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw.trim());
        if (decoded is Map) map = Map<String, dynamic>.from(decoded);
      } catch (_) {
        return fromBase64UrlToken(raw.trim());
      }
    }
    if (map == null) return null;

    final rawList = map['pl'] ?? map['placements'];
    final List<SettledPlacementEntry> list = [];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map) {
          list.add(
            SettledPlacementEntry.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    list.sort((a, b) => a.rank.compareTo(b.rank));
    final bool settled = map['s'] == true || map['is_settled'] == true;
    if (!settled && list.isEmpty) return null;

    return TournamentResultSettlement(
      isSettled: settled,
      settledBy: (map['by'] ?? map['settled_by'] ?? 'Admin').toString().trim(),
      settledAt: DateTime.tryParse((map['at'] ?? map['settled_at'] ?? '').toString()),
      participantCount: _parseInt(map['n'] ?? map['participant_count']),
      collectedPoolPkr: _parseInt(map['pool'] ?? map['collected_pool_pkr']),
      appCommissionPkr: _parseInt(map['comm'] ?? map['app_commission_pkr']),
      proofScreenshotsVerified: map['pv'] != false,
      placements: list,
    );
  }

  static TournamentResultSettlement? fromBase64UrlToken(String token) {
    final clean = token.trim();
    if (clean.isEmpty) return null;
    try {
      final normalized = base64Url.normalize(clean);
      final jsonStr = utf8.decode(base64Url.decode(normalized));
      final decoded = jsonDecode(jsonStr);
      if (decoded is Map) {
        return fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }
}

int _parseInt(dynamic raw, {int fallback = 0}) {
  if (raw == null) return fallback;
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  final str = raw.toString().trim().replaceAll(',', '');
  if (str.isEmpty) return fallback;
  final direct = int.tryParse(str);
  if (direct != null) return direct;
  final asDouble = double.tryParse(str);
  if (asDouble != null) return asDouble.toInt();
  final match = RegExp(r'-?\d+').firstMatch(str);
  if (match != null) {
    return int.tryParse(match.group(0)!) ?? fallback;
  }
  return fallback;
}

bool _parseBool(dynamic raw, {bool fallback = false}) {
  if (raw == null) return fallback;
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  final lower = raw.toString().trim().toLowerCase();
  if (lower == 'true' || lower == '1' || lower == 'yes' || lower == 'on') {
    return true;
  }
  if (lower == 'false' || lower == '0' || lower == 'no' || lower == 'off') {
    return false;
  }
  return fallback;
}
