import 'package:flutter/material.dart';
import '../models/tournament_prize_distribution.dart';
import '../services/supabase_service.dart';
import '../services/team_service.dart';
import '../services/theme_service.dart';

/// Admin / Host editor widget for configuring dynamic Position-Wise Reward,
/// Fee-Refund (% or count), and App Commission preview for ANY player count
/// (5, 10, 20, 50+) inside the Create / Edit Tournament modal.
class TournamentPrizeDistributionEditor extends StatefulWidget {
  final TournamentPrizeDistribution? initialDistribution;
  final bool initialEnabled;
  final int maxSlots;
  final int feePerSlot;
  final bool isSinglePlayer;
  final bool autoSyncUntilEdited;
  final ValueChanged<TournamentPrizeDistribution?> onChanged;

  const TournamentPrizeDistributionEditor({
    super.key,
    required this.initialDistribution,
    required this.initialEnabled,
    required this.maxSlots,
    required this.feePerSlot,
    required this.isSinglePlayer,
    this.autoSyncUntilEdited = false,
    required this.onChanged,
  });

  @override
  State<TournamentPrizeDistributionEditor> createState() =>
      TournamentPrizeDistributionEditorState();
}

class _WinnerRowControllers {
  final TextEditingController rankController;
  final TextEditingController amountController;

  _WinnerRowControllers({
    required int rank,
    required int amount,
  })  : rankController = TextEditingController(text: '$rank'),
        amountController = TextEditingController(text: '$amount');

  void dispose() {
    rankController.dispose();
    amountController.dispose();
  }
}

class TournamentPrizeDistributionEditorState
    extends State<TournamentPrizeDistributionEditor> {
  late bool _enabled;
  late bool _refundEnabled;
  late String _refundMode;
  late bool _refundMatchesEntryFee;
  bool _userCustomized = false;
  bool _refundManuallyEdited = false;
  int? _previewPlayerCountOverride;

  final List<_WinnerRowControllers> _winnerRows = [];
  late TextEditingController _refundPercentController;
  late TextEditingController _refundCountController;
  late TextEditingController _refundAmountController;

  /// Returns the live configured distribution directly from the editor's
  /// controllers so saving ALWAYS persists Admin's exact custom Top 3 & refunds.
  TournamentPrizeDistribution? get currentDistribution {
    if (!_enabled) return null;
    final dist = _buildCurrentDistribution();
    return dist.hasConfiguredPayouts ? dist : null;
  }

  /// Hydrates the editor from a freshly loaded saved distribution if Admin has
  /// not yet manually edited the fields, preventing stale smartDefault 300/200/100
  /// seeds from overwriting saved Top 3 rewards on Edit.
  void hydrateFromSaved(TournamentPrizeDistribution dist) {
    if (!mounted || _userCustomized || !dist.hasConfiguredPayouts) return;
    setState(() {
      _enabled = true;
      _userCustomized = true;
      _refundManuallyEdited = dist.refundAmountPkr > 0;
      _applyDistributionToControllers(dist);
    });
    _emitChanged(markCustomized: false);
  }

  @override
  void initState() {
    super.initState();
    _enabled = widget.initialEnabled;
    final bool hasSavedInitial = widget.initialDistribution != null &&
        widget.initialDistribution!.hasConfiguredPayouts;
    _userCustomized = hasSavedInitial;
    _refundManuallyEdited = hasSavedInitial;
    final TournamentPrizeDistribution seed = widget.initialDistribution ??
        TournamentPrizeDistribution.smartDefault(
          maxSlots: widget.maxSlots,
          feePerSlot: widget.feePerSlot,
        );

    if (seed.topWinners.isEmpty) {
      _winnerRows.add(_WinnerRowControllers(rank: 1, amount: 0));
      _winnerRows.add(_WinnerRowControllers(rank: 2, amount: 0));
      _winnerRows.add(_WinnerRowControllers(rank: 3, amount: 0));
    } else {
      for (final tier in seed.topWinners) {
        _winnerRows.add(
          _WinnerRowControllers(rank: tier.rank, amount: tier.amountPkr),
        );
      }
    }

    _refundEnabled = seed.refundEnabled;
    _refundMode = seed.refundMode;
    // Never lock the refund field — always keep it manually editable.
    _refundMatchesEntryFee = false;
    _refundPercentController = TextEditingController(
      text: '${seed.refundPercent.clamp(0, 100)}',
    );
    final int initialCount = seed.refundCount > 0
        ? seed.refundCount
        : (seed.refundEndRank >= seed.refundStartRank
            ? (seed.refundEndRank - seed.refundStartRank + 1)
            : 0);
    _refundCountController = TextEditingController(text: '$initialCount');
    _refundAmountController = TextEditingController(
      text:
          '${seed.refundAmountPkr > 0 ? seed.refundAmountPkr : (widget.feePerSlot > 0 ? widget.feePerSlot : 30)}',
    );

    if (_enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _emitChanged(markCustomized: false);
      });
    }
  }

  @override
  void didUpdateWidget(covariant TournamentPrizeDistributionEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Never silently overwrite Admin's custom Top 3 winner rewards when
    // maxSlots, entryFee, or format (Solo/Squad) changes. Only pre-fill the
    // refund amount if Admin hasn't customized anything yet.
    if (widget.autoSyncUntilEdited &&
        !_userCustomized &&
        !_refundManuallyEdited &&
        _enabled &&
        oldWidget.feePerSlot != widget.feePerSlot &&
        widget.feePerSlot > 0) {
      _refundAmountController.text = '${widget.feePerSlot}';
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _emitChanged(markCustomized: false);
      });
    }
  }

  @override
  void dispose() {
    for (final row in _winnerRows) {
      row.dispose();
    }
    _refundPercentController.dispose();
    _refundCountController.dispose();
    _refundAmountController.dispose();
    super.dispose();
  }

  TournamentPrizeDistribution _buildCurrentDistribution() {
    final List<PrizeWinnerTier> tiers = [];
    int maxRank = 0;
    for (int i = 0; i < _winnerRows.length; i++) {
      final int rank =
          (int.tryParse(_winnerRows[i].rankController.text.replaceAll(RegExp(r'[^0-9]'), '')) ??
                  (i + 1))
              .clamp(1, 500);
      final int amount =
          (int.tryParse(_winnerRows[i].amountController.text.replaceAll(RegExp(r'[^0-9]'), '')) ??
                  0)
              .clamp(0, 10000000);
      tiers.add(PrizeWinnerTier(rank: rank, amountPkr: amount));
      if (rank > maxRank) maxRank = rank;
    }

    final int startRank = (maxRank + 1).clamp(1, 500);
    final int refundPct =
        (int.tryParse(_refundPercentController.text.trim()) ?? 0).clamp(0, 100);
    final int refundCnt =
        (int.tryParse(_refundCountController.text.trim()) ?? 0).clamp(0, 500);
    final int refundAmt =
        (int.tryParse(_refundAmountController.text.trim()) ?? 0)
            .clamp(0, 1000000);
    final int computedEnd =
        (_refundMode == TournamentPrizeDistribution.refundModeCount &&
                refundCnt > 0)
            ? (startRank + refundCnt - 1)
            : 0;

    return TournamentPrizeDistribution(
      topWinners: tiers,
      refundEnabled: _refundEnabled,
      refundMode: _refundMode,
      refundPercent: refundPct,
      refundCount: refundCnt,
      refundStartRank: startRank,
      refundEndRank: computedEnd,
      refundAmountPkr: refundAmt,
      refundMatchesEntryFee: false,
    );
  }

  void _emitChanged({bool markCustomized = true}) {
    if (markCustomized) {
      _userCustomized = true;
    }
    if (!_enabled) {
      widget.onChanged(null);
      return;
    }
    final dist = _buildCurrentDistribution();
    widget.onChanged(dist.hasConfiguredPayouts ? dist : null);
  }

  void _applyDistributionToControllers(TournamentPrizeDistribution dist) {
    for (final row in _winnerRows) {
      row.dispose();
    }
    _winnerRows.clear();
    for (final t in dist.topWinners) {
      _winnerRows.add(_WinnerRowControllers(rank: t.rank, amount: t.amountPkr));
    }
    if (_winnerRows.isEmpty) {
      _winnerRows.add(_WinnerRowControllers(rank: 1, amount: 300));
    }
    _refundEnabled = dist.refundEnabled;
    _refundMode = dist.refundMode;
    _refundMatchesEntryFee = false;
    _refundPercentController.text = '${dist.refundPercent.clamp(0, 100)}';
    _refundCountController.text = '${dist.refundCount.clamp(0, 500)}';
    if (!_refundManuallyEdited || _refundAmountController.text.trim().isEmpty) {
      _refundAmountController.text =
          '${dist.refundAmountPkr > 0 ? dist.refundAmountPkr : widget.feePerSlot}';
    }
  }

  void _applySmartPreset() {
    setState(() {
      _enabled = true;
      _refundManuallyEdited = false;
      final preset = TournamentPrizeDistribution.smartDefault(
        maxSlots: _previewPlayerCountOverride ?? widget.maxSlots,
        feePerSlot: widget.feePerSlot,
      );
      _applyDistributionToControllers(preset);
    });
    _emitChanged();
  }

  void _autoFitToPool() {
    setState(() {
      final current = _buildCurrentDistribution();
      final fitted = current.autoFitRefundsToPool(
        maxSlots: _previewPlayerCountOverride ?? widget.maxSlots,
        feePerSlot: widget.feePerSlot,
        targetCommissionPercent: 10,
      );
      _refundEnabled = fitted.refundEnabled;
      _refundPercentController.text = '${fitted.refundPercent}';
      _refundCountController.text = '${fitted.refundCount}';
      if (_refundAmountController.text.trim().isEmpty) {
        _refundAmountController.text = '${fitted.refundAmountPkr}';
      }
    });
    _emitChanged();
  }

  void _addWinnerRow() {
    setState(() {
      int nextRank = 1;
      for (final row in _winnerRows) {
        final r = int.tryParse(row.rankController.text.trim()) ?? 0;
        if (r >= nextRank) nextRank = r + 1;
      }
      final int defaultAmt = nextRank == 1
          ? 300
          : nextRank == 2
              ? 200
              : nextRank == 3
                  ? 100
                  : 50;
      _winnerRows.add(_WinnerRowControllers(rank: nextRank, amount: defaultAmt));
    });
    _emitChanged();
  }

  void _removeWinnerRow(int index) {
    if (_winnerRows.length <= 1) return;
    setState(() {
      _winnerRows[index].dispose();
      _winnerRows.removeAt(index);
    });
    _emitChanged();
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    final Color goldAccent =
        isDark ? const Color(0xFFFFB800) : const Color(0xFFB45309);
    final Color greenAccent =
        isDark ? const Color(0xFF00FF88) : const Color(0xFF047857);
    final Color skyAccent =
        isDark ? const Color(0xFF38BDF8) : const Color(0xFF0369A1);
    final Color warnAccent = const Color(0xFFFF4655);
    final Color amberAccent =
        isDark ? const Color(0xFFFFA726) : const Color(0xFFD97706);

    final int safeMaxSlots = widget.maxSlots.clamp(2, 500);
    final int previewPlayers =
        (_previewPlayerCountOverride ?? safeMaxSlots).clamp(2, 500);
    final int safeFee = widget.feePerSlot.clamp(0, 100000);
    final String slotUnit = widget.isSinglePlayer ? 'players' : 'teams';

    final TournamentPrizeDistribution dist = _buildCurrentDistribution();
    final DynamicPoolBreakdown breakdown = dist.evaluateForParticipants(
      participantCount: previewPlayers,
      entryFeePerSlot: safeFee,
    );

    final bool isPercentMode =
        _refundMode == TournamentPrizeDistribution.refundModePercent;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _enabled
            ? goldAccent.withOpacity(isDark ? 0.08 : 0.06)
            : ThemeService.cardSecondary,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _enabled
              ? (breakdown.exceedsPool
                  ? warnAccent.withOpacity(0.75)
                  : goldAccent.withOpacity(0.5))
              : ThemeService.border,
          width: _enabled ? 1.3 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.leaderboard_rounded,
                size: 18,
                color: _enabled ? goldAccent : ThemeService.textSecondary,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Dynamic Rewards, Refunds & App Commission',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      'Adapts dynamically for any player count (5, 10, 20, 50+)',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 10.2,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Switch.adaptive(
                value: _enabled,
                activeColor: goldAccent,
                onChanged: (val) {
                  setState(() => _enabled = val);
                  _emitChanged();
                },
              ),
            ],
          ),
          if (_enabled) ...[
            const SizedBox(height: 8),
            // Quick preset & auto-fit buttons
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ActionChip(
                  avatar: Icon(Icons.auto_awesome_rounded,
                      size: 14, color: goldAccent),
                  label: Text(
                    'Smart Auto-Scale',
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 10.8,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  backgroundColor: ThemeService.card,
                  side: BorderSide(color: goldAccent.withOpacity(0.45)),
                  visualDensity: VisualDensity.compact,
                  onPressed: _applySmartPreset,
                ),
                if (breakdown.collectedPoolPkr > 0)
                  ActionChip(
                    avatar: Icon(Icons.calculate_rounded,
                        size: 14, color: greenAccent),
                    label: Text(
                      'Auto-Fit to Pool',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 10.8,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    backgroundColor: ThemeService.card,
                    side: BorderSide(color: greenAccent.withOpacity(0.45)),
                    visualDensity: VisualDensity.compact,
                    onPressed: _autoFitToPool,
                  ),
              ],
            ),
            const SizedBox(height: 10),
            // Top Winners section
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Top Winners (PKR)',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                TextButton.icon(
                  onPressed: _addWinnerRow,
                  style: TextButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(Icons.add_circle_outline_rounded,
                      size: 15, color: goldAccent),
                  label: Text(
                    'Add Rank',
                    style: TextStyle(
                      color: goldAccent,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            for (int i = 0; i < _winnerRows.length; i++) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Row(
                  children: [
                    SizedBox(
                      width: 68,
                      child: TextField(
                        controller: _winnerRows[i].rankController,
                        keyboardType: TextInputType.number,
                        onChanged: (_) {
                          setState(() {});
                          _emitChanged();
                        },
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                        ),
                        decoration: InputDecoration(
                          prefixText: '#',
                          prefixStyle: TextStyle(
                            color: goldAccent,
                            fontWeight: FontWeight.w900,
                            fontSize: 12.5,
                          ),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 10,
                          ),
                          filled: true,
                          fillColor: ThemeService.card,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _winnerRows[i].amountController,
                        keyboardType: TextInputType.number,
                        onChanged: (_) {
                          setState(() {});
                          _emitChanged();
                        },
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Reward',
                          suffixText: 'PKR',
                          suffixStyle: TextStyle(
                            color: goldAccent,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                          filled: true,
                          fillColor: ThemeService.card,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                    if (_winnerRows.length > 1) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Remove rank',
                        onPressed: () => _removeWinnerRow(i),
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                          color: warnAccent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            const SizedBox(height: 6),
            // Dynamic Entry-Fee Refund Section
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: ThemeService.card,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _refundEnabled
                      ? greenAccent.withOpacity(0.45)
                      : ThemeService.border,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.replay_circle_filled_rounded,
                        size: 16,
                        color: _refundEnabled
                            ? greenAccent
                            : ThemeService.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Subsequent Ranks Entry-Fee Refund',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      Switch.adaptive(
                        value: _refundEnabled,
                        activeColor: greenAccent,
                        onChanged: (val) {
                          setState(() {
                            _refundEnabled = val;
                            if (val &&
                                _refundMatchesEntryFee &&
                                safeFee > 0) {
                              _refundAmountController.text = '$safeFee';
                            }
                          });
                          _emitChanged();
                        },
                      ),
                    ],
                  ),
                  if (_refundEnabled) ...[
                    const SizedBox(height: 8),
                    // Dynamic % vs Fixed Count selector
                    Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () {
                              setState(() {
                                _refundMode = TournamentPrizeDistribution
                                    .refundModePercent;
                              });
                              _emitChanged();
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                vertical: 7,
                                horizontal: 8,
                              ),
                              decoration: BoxDecoration(
                                color: isPercentMode
                                    ? greenAccent.withOpacity(0.16)
                                    : ThemeService.cardSecondary,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: isPercentMode
                                      ? greenAccent
                                      : ThemeService.border,
                                ),
                              ),
                              child: Text(
                                'Dynamic % of Remaining',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: isPercentMode
                                      ? greenAccent
                                      : ThemeService.textSecondary,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () {
                              setState(() {
                                _refundMode =
                                    TournamentPrizeDistribution.refundModeCount;
                                if ((int.tryParse(_refundCountController.text
                                            .trim()) ??
                                        0) <=
                                    0) {
                                  _refundCountController.text =
                                      '${breakdown.refundSlotsCount > 0 ? breakdown.refundSlotsCount : 5}';
                                }
                              });
                              _emitChanged();
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                vertical: 7,
                                horizontal: 8,
                              ),
                              decoration: BoxDecoration(
                                color: !isPercentMode
                                    ? greenAccent.withOpacity(0.16)
                                    : ThemeService.cardSecondary,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: !isPercentMode
                                      ? greenAccent
                                      : ThemeService.border,
                                ),
                              ),
                              child: Text(
                                'Fixed Refund Count',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: !isPercentMode
                                      ? greenAccent
                                      : ThemeService.textSecondary,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: isPercentMode
                              ? TextField(
                                  controller: _refundPercentController,
                                  keyboardType: TextInputType.number,
                                  onChanged: (_) {
                                    setState(() {});
                                    _emitChanged();
                                  },
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                  decoration: InputDecoration(
                                    labelText: 'Refund %',
                                    suffixText: '%',
                                    suffixStyle: TextStyle(
                                      color: greenAccent,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w900,
                                    ),
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 9,
                                    ),
                                    filled: true,
                                    fillColor: ThemeService.cardSecondary,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                )
                              : TextField(
                                  controller: _refundCountController,
                                  keyboardType: TextInputType.number,
                                  onChanged: (_) {
                                    setState(() {});
                                    _emitChanged();
                                  },
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                  decoration: InputDecoration(
                                    labelText: 'Refund Slots',
                                    suffixText: slotUnit,
                                    suffixStyle: TextStyle(
                                      color: greenAccent,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                    ),
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 9,
                                    ),
                                    filled: true,
                                    fillColor: ThemeService.cardSecondary,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _refundAmountController,
                            readOnly: false,
                            keyboardType: TextInputType.number,
                            onChanged: (_) {
                              _refundManuallyEdited = true;
                              _refundMatchesEntryFee = false;
                              setState(() {});
                              _emitChanged();
                            },
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                            decoration: InputDecoration(
                              labelText: 'Refund Amount',
                              hintText: '$safeFee',
                              suffixText: 'PKR',
                              suffixStyle: TextStyle(
                                color: greenAccent,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                              ),
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 9,
                              ),
                              filled: true,
                              fillColor: ThemeService.cardSecondary,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    if (isPercentMode)
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final pct in const [25, 50, 65, 80, 100])
                            InkWell(
                              borderRadius: BorderRadius.circular(6),
                              onTap: () {
                                setState(() {
                                  _refundPercentController.text = '$pct';
                                });
                                _emitChanged();
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: dist.refundPercent == pct
                                      ? greenAccent.withOpacity(0.18)
                                      : ThemeService.cardSecondary,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: dist.refundPercent == pct
                                        ? greenAccent
                                        : ThemeService.border,
                                  ),
                                ),
                                child: Text(
                                  '$pct%',
                                  style: TextStyle(
                                    color: dist.refundPercent == pct
                                        ? greenAccent
                                        : ThemeService.textSecondary,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (safeFee > 0)
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: () {
                              setState(() {
                                _refundManuallyEdited = true;
                                _refundMatchesEntryFee = false;
                                _refundAmountController.text = '$safeFee';
                              });
                              _emitChanged();
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: greenAccent.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: greenAccent.withOpacity(0.45),
                                ),
                              ),
                              child: Text(
                                'Use Entry Fee (PKR ${TeamService.formatCoinCount(safeFee)})',
                                style: TextStyle(
                                  color: greenAccent,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        Text(
                          'Manual PKR amount (editable anytime)',
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),
            // Dynamic Player-Count Simulator Chips (5, 10, 20, 50, Max)
            Text(
              'Preview Pool & Commission for Player Count:',
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 5),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _buildPreviewCountChip(
                  label: 'Max ($safeMaxSlots)',
                  selected: _previewPlayerCountOverride == null,
                  accent: skyAccent,
                  onTap: () =>
                      setState(() => _previewPlayerCountOverride = null),
                ),
                for (final count in const [5, 10, 20, 50])
                  if (count != safeMaxSlots)
                    _buildPreviewCountChip(
                      label: '$count',
                      selected: _previewPlayerCountOverride == count,
                      accent: skyAccent,
                      onTap: () =>
                          setState(() => _previewPlayerCountOverride = count),
                    ),
              ],
            ),
            const SizedBox(height: 8),
            // Live Pool, Payouts, Refunds & App Commission Validation Box
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: breakdown.exceedsPool
                    ? warnAccent.withOpacity(isDark ? 0.14 : 0.09)
                    : (breakdown.hasOverlappingRanks ||
                            breakdown.exceedsParticipantSlots)
                        ? amberAccent.withOpacity(isDark ? 0.14 : 0.10)
                        : greenAccent.withOpacity(isDark ? 0.09 : 0.07),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: breakdown.exceedsPool
                      ? warnAccent.withOpacity(0.7)
                      : (breakdown.hasOverlappingRanks ||
                              breakdown.exceedsParticipantSlots)
                          ? amberAccent.withOpacity(0.65)
                          : greenAccent.withOpacity(0.45),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildMetricRow(
                    label:
                        'Collected Pool ($previewPlayers $slotUnit × PKR ${TeamService.formatCoinCount(safeFee)})',
                    value:
                        'PKR ${TeamService.formatCoinCount(breakdown.collectedPoolPkr)}',
                    valueColor: ThemeService.textPrimary,
                  ),
                  const SizedBox(height: 3),
                  _buildMetricRow(
                    label:
                        'Top Winners (${breakdown.effectiveTopWinners.length} ranks)',
                    value:
                        'PKR ${TeamService.formatCoinCount(breakdown.topWinnersTotalPkr)}',
                    valueColor: goldAccent,
                  ),
                  const SizedBox(height: 3),
                  _buildMetricRow(
                    label: breakdown.refundSlotsCount > 0
                        ? 'Fee Refunds (#${breakdown.refundStartRank}–#${breakdown.refundEndRank} • ${breakdown.refundSlotsCount} × PKR ${TeamService.formatCoinCount(breakdown.refundAmountPerSlotPkr)})'
                        : 'Fee Refunds (None)',
                    value:
                        'PKR ${TeamService.formatCoinCount(breakdown.totalRefundPkr)}',
                    valueColor: greenAccent,
                  ),
                  Divider(height: 12, color: ThemeService.border),
                  _buildMetricRow(
                    label:
                        'Total Player Payouts (${breakdown.totalPaidPositions} paid ranks)',
                    value:
                        'PKR ${TeamService.formatCoinCount(breakdown.totalPlayerPayoutsPkr)}',
                    valueColor:
                        breakdown.exceedsPool ? warnAccent : ThemeService.textPrimary,
                    bold: true,
                  ),
                  const SizedBox(height: 4),
                  _buildMetricRow(
                    label: breakdown.exceedsPool
                        ? 'App Commission (Pool Deficit)'
                        : 'App Commission (${breakdown.appCommissionPercent.toStringAsFixed(1)}%)',
                    value: breakdown.exceedsPool
                        ? '-PKR ${TeamService.formatCoinCount(breakdown.overflowPkr)}'
                        : 'PKR ${TeamService.formatCoinCount(breakdown.appCommissionPkr)}',
                    valueColor: breakdown.exceedsPool ? warnAccent : skyAccent,
                    bold: true,
                  ),
                  if (breakdown.exceedsPool) ...[
                    const SizedBox(height: 7),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.warning_amber_rounded,
                            size: 15, color: warnAccent),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Warning: Planned payouts + refunds (PKR ${TeamService.formatCoinCount(breakdown.totalPlayerPayoutsPkr)}) exceed the collected pool (PKR ${TeamService.formatCoinCount(breakdown.collectedPoolPkr)}) by PKR ${TeamService.formatCoinCount(breakdown.overflowPkr)}. Tap "Auto-Fit to Pool" or reduce amounts.',
                            style: TextStyle(
                              color: warnAccent,
                              fontSize: 10.8,
                              fontWeight: FontWeight.w800,
                              height: 1.3,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else if (breakdown.hasOverlappingRanks) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Warning: Refund range (#${breakdown.refundStartRank}–#${breakdown.refundEndRank}) overlaps with a Top Winner rank.',
                      style: TextStyle(
                        color: amberAccent,
                        fontSize: 10.6,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ] else if (breakdown.exceedsParticipantSlots) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Note: Fixed refund count exceeds $previewPlayers $slotUnit and will automatically cap at rank #$previewPlayers.',
                      style: TextStyle(
                        color: amberAccent,
                        fontSize: 10.6,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPreviewCountChip({
    required String label,
    required bool selected,
    required Color accent,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? accent.withOpacity(0.18) : ThemeService.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? accent : ThemeService.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? accent : ThemeService.textSecondary,
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  Widget _buildMetricRow({
    required String label,
    required String value,
    required Color valueColor,
    bool bold = false,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              color: bold ? ThemeService.textPrimary : ThemeService.textSecondary,
              fontSize: bold ? 11.2 : 10.6,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w700,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          value,
          style: TextStyle(
            color: valueColor,
            fontSize: bold ? 12 : 11.2,
            fontWeight: FontWeight.w900,
          ),
        ),
      ],
    );
  }
}

/// Player-facing Dynamic Rewards, Refund Ranks & App Commission Breakdown card
/// displayed on the Tournament Details screen before users join.
class TournamentPrizeDistributionCard extends StatelessWidget {
  final TournamentPrizeDistribution distribution;
  final int maxSlots;
  final int joinedSlots;
  final int feePerSlot;
  final bool isSinglePlayer;
  final bool isDark;
  final bool cleanPlayerModal;
  final VoidCallback? onViewAllRanks;

  const TournamentPrizeDistributionCard({
    super.key,
    required this.distribution,
    required this.maxSlots,
    this.joinedSlots = 0,
    required this.feePerSlot,
    required this.isSinglePlayer,
    required this.isDark,
    this.cleanPlayerModal = false,
    this.onViewAllRanks,
  });

  @override
  Widget build(BuildContext context) {
    if (!distribution.hasConfiguredPayouts) {
      return const SizedBox.shrink();
    }

    final Color goldAccent =
        isDark ? const Color(0xFFFFD700) : const Color(0xFFB45309);
    final Color greenAccent =
        isDark ? const Color(0xFF00FF88) : const Color(0xFF047857);
    final Color skyAccent =
        isDark ? const Color(0xFF38BDF8) : const Color(0xFF0369A1);
    final Color warnAccent = const Color(0xFFFF4655);
    final Color textPri = ThemeService.textPrimary;
    final Color textSec = ThemeService.textSecondary;
    final Color cardSec = ThemeService.cardSecondary;
    final Color borderCol = ThemeService.border;

    final int safeMaxSlots = maxSlots.clamp(2, 500);
    final int safeFee = feePerSlot.clamp(0, 100000);
    final String unitLabel = isSinglePlayer ? 'players' : 'teams';
    final DynamicPoolBreakdown breakdown = distribution.evaluateForParticipants(
      participantCount: safeMaxSlots,
      entryFeePerSlot: safeFee,
    );
    final bool isPercentRefund =
        distribution.refundMode == TournamentPrizeDistribution.refundModePercent;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: goldAccent.withOpacity(isDark ? 0.08 : 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (breakdown.exceedsPool ? warnAccent : goldAccent)
              .withOpacity(0.45),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.emoji_events_rounded, color: goldAccent, size: 19),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  cleanPlayerModal
                      ? 'Winner Rewards & Refunds'
                      : 'Rewards, Refunds & Pool Breakdown',
                  style: TextStyle(
                    color: textPri,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: goldAccent.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: goldAccent.withOpacity(0.45)),
                ),
                child: Text(
                  '${breakdown.totalPaidPositions} Paid Ranks',
                  style: TextStyle(
                    color: goldAccent,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          if (!cleanPlayerModal && breakdown.collectedPoolPkr > 0) ...[
            const SizedBox(height: 6),
            Text(
              'Pool ($safeMaxSlots $unitLabel × PKR ${TeamService.formatCoinCount(safeFee)}): PKR ${TeamService.formatCoinCount(breakdown.collectedPoolPkr)}',
              style: TextStyle(
                color: textSec,
                fontSize: 11.2,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (isPercentRefund && distribution.refundEnabled)
              Text(
                'Dynamic: ${distribution.refundPercent}% of remaining $unitLabel after top winners receive entry-fee refunds.',
                style: TextStyle(
                  color: greenAccent,
                  fontSize: 10.4,
                  fontWeight: FontWeight.w700,
                ),
              ),
          ],
          const SizedBox(height: 10),
          // Table container
          Container(
            decoration: BoxDecoration(
              color: cardSec,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: borderCol),
            ),
            child: Column(
              children: [
                // Header row
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: (isDark ? Colors.white : Colors.black)
                        .withOpacity(0.04),
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(9),
                    ),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 78,
                        child: Text(
                          'RANK',
                          style: TextStyle(
                            color: textSec,
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          'BREAKDOWN',
                          style: TextStyle(
                            color: textSec,
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                      Text(
                        'PKR',
                        style: TextStyle(
                          color: textSec,
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: borderCol),
                // Top winner rows
                for (int i = 0; i < breakdown.effectiveTopWinners.length; i++) ...[
                  _buildWinnerRow(
                    tier: breakdown.effectiveTopWinners[i],
                    goldAccent: goldAccent,
                    textPri: textPri,
                    isDark: isDark,
                  ),
                  if (i < breakdown.effectiveTopWinners.length - 1 ||
                      breakdown.refundSlotsCount > 0 ||
                      !cleanPlayerModal)
                    Divider(height: 1, color: borderCol.withOpacity(0.6)),
                ],
                // Refund range row
                if (breakdown.refundSlotsCount > 0) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 78,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: greenAccent.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: greenAccent.withOpacity(0.45),
                              ),
                            ),
                            child: Text(
                              breakdown.refundStartRank ==
                                      breakdown.refundEndRank
                                  ? '#${breakdown.refundStartRank}'
                                  : '#${breakdown.refundStartRank}–#${breakdown.refundEndRank}',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: greenAccent,
                                fontSize: 11,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                (!cleanPlayerModal && isPercentRefund)
                                    ? 'Entry-Fee Refund (${distribution.refundPercent}%)'
                                    : 'Entry-Fee Refund',
                                style: TextStyle(
                                  color: textPri,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              Text(
                                cleanPlayerModal
                                    ? '${breakdown.refundSlotsCount} $unitLabel'
                                    : '${breakdown.refundSlotsCount} $unitLabel • Subtotal PKR ${TeamService.formatCoinCount(breakdown.totalRefundPkr)}',
                                style: TextStyle(
                                  color: textSec,
                                  fontSize: 10.2,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'PKR ${TeamService.formatCoinCount(breakdown.refundAmountPerSlotPkr)} each',
                          style: TextStyle(
                            color: greenAccent,
                            fontSize: 12.2,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!cleanPlayerModal)
                    Divider(height: 1, color: borderCol.withOpacity(0.6)),
                ],
                // App Commission Row (hidden in clean player modal)
                if (!cleanPlayerModal && breakdown.collectedPoolPkr > 0) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 78,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: skyAccent.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: skyAccent.withOpacity(0.45),
                              ),
                            ),
                            child: Text(
                              'APP FEE',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: skyAccent,
                                fontSize: 9.8,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'App Commission',
                                style: TextStyle(
                                  color: textPri,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              Text(
                                breakdown.exceedsPool
                                    ? '0% (Pool exceeded by planned payouts)'
                                    : '${breakdown.appCommissionPercent.toStringAsFixed(1)}% of collected pool',
                                style: TextStyle(
                                  color: textSec,
                                  fontSize: 10.2,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'PKR ${TeamService.formatCoinCount(breakdown.appCommissionPkr)}',
                          style: TextStyle(
                            color: skyAccent,
                            fontSize: 12.2,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: borderCol),
                ],
                // Remaining No-Refund ranks summary row in clean player view
                if (cleanPlayerModal) ...[
                  Builder(
                    builder: (context) {
                      int highestPaidRank = 0;
                      for (final t in breakdown.effectiveTopWinners) {
                        if (t.rank > highestPaidRank) highestPaidRank = t.rank;
                      }
                      if (breakdown.refundSlotsCount > 0 &&
                          breakdown.refundEndRank > highestPaidRank) {
                        highestPaidRank = breakdown.refundEndRank;
                      }
                      final int noRefundStart = highestPaidRank + 1;
                      if (noRefundStart > safeMaxSlots) {
                        return const SizedBox.shrink();
                      }
                      final int noRefundCount =
                          safeMaxSlots - noRefundStart + 1;
                      return Column(
                        children: [
                          Divider(height: 1, color: borderCol.withOpacity(0.6)),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 9,
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 78,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: borderCol.withOpacity(0.25),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: borderCol,
                                      ),
                                    ),
                                    child: Text(
                                      noRefundStart == safeMaxSlots
                                          ? '#$noRefundStart'
                                          : '#$noRefundStart–#$safeMaxSlots',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: textSec,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'No Refund',
                                        style: TextStyle(
                                          color: textSec,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      Text(
                                        '$noRefundCount $unitLabel',
                                        style: TextStyle(
                                          color: textSec.withOpacity(0.85),
                                          fontSize: 10.2,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  'PKR 0',
                                  style: TextStyle(
                                    color: textSec,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
                // Footer total row (hidden in clean player modal)
                if (!cleanPlayerModal)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: goldAccent.withOpacity(isDark ? 0.10 : 0.08),
                      borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(9),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Total Player Payouts',
                          style: TextStyle(
                            color: textPri,
                            fontSize: 11.8,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        Text(
                          'PKR ${TeamService.formatCoinCount(breakdown.totalPlayerPayoutsPkr)}',
                          style: TextStyle(
                            color: breakdown.exceedsPool ? warnAccent : goldAccent,
                            fontSize: 13,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (onViewAllRanks != null) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 40),
                  side: BorderSide(color: goldAccent.withOpacity(0.6)),
                  foregroundColor: goldAccent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: onViewAllRanks,
                icon: const Icon(Icons.format_list_numbered_rounded, size: 17),
                label: Text(
                  'View Full Rank Breakdown (#1–#$safeMaxSlots)',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ),
          ],
          if (!cleanPlayerModal && breakdown.exceedsPool) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: warnAccent.withOpacity(isDark ? 0.14 : 0.09),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: warnAccent.withOpacity(0.5)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber_rounded,
                      size: 14, color: warnAccent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Planned payouts + refunds exceed the collected pool by PKR ${TeamService.formatCoinCount(breakdown.overflowPkr)} (extra bonus covered by organizer).',
                      style: TextStyle(
                        color: warnAccent,
                        fontSize: 10.6,
                        fontWeight: FontWeight.w800,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildWinnerRow({
    required PrizeWinnerTier tier,
    required Color goldAccent,
    required Color textPri,
    required bool isDark,
  }) {
    final Color rankColor;
    final String medal;
    switch (tier.rank) {
      case 1:
        rankColor = goldAccent;
        medal = '🥇 ';
        break;
      case 2:
        rankColor = isDark ? const Color(0xFFE2E8F0) : const Color(0xFF475569);
        medal = '🥈 ';
        break;
      case 3:
        rankColor = isDark ? const Color(0xFFFFB074) : const Color(0xFF9A3412);
        medal = '🥉 ';
        break;
      default:
        rankColor = isDark ? const Color(0xFF38BDF8) : const Color(0xFF0369A1);
        medal = '';
        break;
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      child: Row(
        children: [
          SizedBox(
            width: 78,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: rankColor.withOpacity(0.14),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: rankColor.withOpacity(0.45)),
              ),
              child: Text(
                '$medal#${tier.rank}',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: rankColor,
                  fontSize: 11.2,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              tier.displayLabel,
              style: TextStyle(
                color: textPri,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            'PKR ${TeamService.formatCoinCount(tier.amountPkr)}',
            style: TextStyle(
              color: tier.rank == 1 ? goldAccent : textPri,
              fontSize: 12.5,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }
}

/// Clean modal opened when tapping the compact "Prize & Refunds" chip on
/// tournament cards or details, displaying a full scrollable rank-by-rank list
/// from #1 up to Max Slots (Top 3 winner prizes, entry-fee refund ranks, and
/// explicit PKR 0 / No Refund for all remaining ranks).
class TournamentPrizeBreakdownModal {
  static Future<void> show(
    BuildContext context, {
    required Map<String, dynamic> tournament,
    String? formatOverride,
  }) async {
    final bool isDark = ThemeService.isDarkMode;
    final Color goldAccent =
        isDark ? const Color(0xFFFFD700) : const Color(0xFFB45309);
    final Color greenAccent =
        isDark ? const Color(0xFF00FF88) : const Color(0xFF047857);
    final Color textPri = ThemeService.textPrimary;
    final Color textSec = ThemeService.textSecondary;
    final Color cardSec = ThemeService.cardSecondary;
    final Color borderCol = ThemeService.border;

    final String tournamentId = (tournament['id'] ?? '').toString().trim();
    Map<String, dynamic> liveTournament = Map<String, dynamic>.from(tournament);
    // If the passed map is missing saved Top 3 / prize_distribution markers,
    // immediately seed missing prize fields from SupabaseService.cachedTournaments.
    final TournamentPrizeDistribution? initialParsed =
        TeamService.parseTournamentPrizeDistribution(liveTournament);
    if (tournamentId.isNotEmpty &&
        (initialParsed == null || initialParsed.activeTopWinners.isEmpty)) {
      for (final cached in SupabaseService.cachedTournaments) {
        if ((cached['id'] ?? '').toString().trim() == tournamentId) {
          final merged = Map<String, dynamic>.from(cached)
            ..addAll(liveTournament);
          final String cachedRules = (cached['rules'] ?? '').toString();
          final String liveRules = (liveTournament['rules'] ?? '').toString();
          if (!liveRules.contains('[PRIZE_DIST:') &&
              cachedRules.contains('[PRIZE_DIST:')) {
            merged['rules'] = cachedRules;
          } else if (liveRules.trim().isEmpty && cachedRules.trim().isNotEmpty) {
            merged['rules'] = cachedRules;
          }
          if (merged['prize_distribution'] == null &&
              cached['prize_distribution'] != null) {
            merged['prize_distribution'] = cached['prize_distribution'];
          }
          liveTournament = merged;
          break;
        }
      }
    }
    bool didTriggerRefresh = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final double maxDialogHeight = MediaQuery.of(ctx).size.height * 0.80;
        return StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            if (!didTriggerRefresh && tournamentId.isNotEmpty) {
              didTriggerRefresh = true;
              SupabaseService.client
                  .from('tournaments')
                  .select()
                  .eq('id', tournamentId)
                  .maybeSingle()
                  .then((fresh) {
                if (fresh == null || !dialogCtx.mounted) return;
                final freshMap = Map<String, dynamic>.from(fresh);
                final prevDist =
                    TeamService.parseTournamentPrizeDistribution(liveTournament);
                final freshDist =
                    TeamService.parseTournamentPrizeDistribution(freshMap);
                final merged = Map<String, dynamic>.from(liveTournament)
                  ..addAll(freshMap);
                final bool prevHasWinners =
                    prevDist != null && prevDist.activeTopWinners.isNotEmpty;
                final bool freshHasWinners =
                    freshDist != null && freshDist.activeTopWinners.isNotEmpty;
                // Never overwrite a valid saved distribution/Top 3 with an empty/partial payload
                if ((freshDist == null && prevDist != null) ||
                    (!freshHasWinners && prevHasWinners)) {
                  if (liveTournament['prize_distribution'] != null) {
                    merged['prize_distribution'] =
                        liveTournament['prize_distribution'];
                  }
                  if ((liveTournament['rules'] ?? '')
                      .toString()
                      .contains('[PRIZE_DIST:')) {
                    merged['rules'] = liveTournament['rules'];
                  }
                }
                setDialogState(() {
                  liveTournament = merged;
                });
              }).catchError((_) {});
            }

            final String title = (liveTournament['title'] ??
                    liveTournament['name'] ??
                    'Reward Tournament')
                .toString()
                .trim();
            final String format = TeamService.resolveTournamentFormat(
              liveTournament,
              formatOverride: formatOverride,
            );
            final bool isSinglePlayer =
                TeamService.isSinglePlayerSlotFormat(format);
            final int maxSlots = TeamService.resolveMaxSlotsForTournament(
              liveTournament,
              formatOverride: format,
            ).clamp(2, 500);
            final int feePerSlot = isSinglePlayer
                ? (TeamService.parseTournamentEntryFeePerPlayer(liveTournament) >
                        0
                    ? TeamService.parseTournamentEntryFeePerPlayer(
                        liveTournament,
                      )
                    : TeamService.parseTournamentEntryFeeTotal(liveTournament))
                : (TeamService.parseTournamentEntryFeeTotal(liveTournament) > 0
                    ? TeamService.parseTournamentEntryFeeTotal(liveTournament)
                    : TeamService.parseTournamentEntryFeePerPlayer(
                        liveTournament,
                      ));

            final TournamentPrizeDistribution? parsed =
                TeamService.parseTournamentPrizeDistribution(liveTournament);
            final TournamentPrizeDistribution? cachedSaved =
                tournamentId.isNotEmpty
                    ? TeamService.getCachedSavedPrizeDistribution(tournamentId)
                    : null;
            final TournamentPrizeDistribution? savedDist =
                (parsed != null && parsed.activeTopWinners.isNotEmpty)
                    ? parsed
                    : (cachedSaved != null &&
                            cachedSaved.activeTopWinners.isNotEmpty)
                        ? (parsed != null
                            ? parsed.copyWith(
                                topWinners: cachedSaved.activeTopWinners,
                              )
                            : cachedSaved)
                        : (parsed ?? cachedSaved);
            final bool isRewardTournament =
                TeamService.isWeeklyRewardTournament(liveTournament);
            // Always use the tournament's saved Top 3 winner rewards first;
            // only fall back to smartDefault when saved fields are genuinely null/absent.
            final TournamentPrizeDistribution effectiveDistribution =
                (savedDist != null && savedDist.hasConfiguredPayouts)
                    ? savedDist
                    : (isRewardTournament && feePerSlot > 0
                        ? TournamentPrizeDistribution.smartDefault(
                            maxSlots: maxSlots,
                            feePerSlot: feePerSlot,
                          )
                        : const TournamentPrizeDistribution(
                            topWinners: <PrizeWinnerTier>[],
                            refundEnabled: false,
                          ));

            final DynamicPoolBreakdown breakdown =
                effectiveDistribution.evaluateForParticipants(
              participantCount: maxSlots,
              entryFeePerSlot: feePerSlot,
            );

            int winnerCount = 0;
            int refundCount = 0;
            int firstRefundRank = 0;
            int lastRefundRank = 0;
            int noRefundCount = 0;
            int firstNoRefundRank = 0;
            int lastNoRefundRank = 0;
            for (int r = 1; r <= maxSlots; r++) {
              final payout = breakdown.payoutForRank(r);
              if (payout != null && payout.category == 'top_winner') {
                winnerCount++;
              } else if (payout != null && payout.category == 'fee_refund') {
                refundCount++;
                if (firstRefundRank == 0) firstRefundRank = r;
                lastRefundRank = r;
              } else {
                noRefundCount++;
                if (firstNoRefundRank == 0) firstNoRefundRank = r;
                lastNoRefundRank = r;
              }
            }
            final bool hasNoRefundRanks = noRefundCount > 0;
            final bool isContiguousNoRefund = hasNoRefundRanks &&
                (lastNoRefundRank - firstNoRefundRank + 1) == noRefundCount;

            return Dialog(
          backgroundColor: ThemeService.card,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 20,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: goldAccent.withOpacity(0.45), width: 1.2),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 460,
              maxHeight: maxDialogHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: goldAccent.withOpacity(0.16),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.emoji_events_rounded,
                          color: goldAccent,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Prize & Refunds',
                              style: TextStyle(
                                color: textPri,
                                fontSize: 16,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '$title • $format${feePerSlot > 0 ? ' • PKR ${TeamService.formatCoinCount(feePerSlot)}' : ''}',
                              style: TextStyle(
                                color: textSec,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(ctx),
                        icon: Icon(
                          Icons.close_rounded,
                          color: textSec,
                        ),
                        tooltip: 'Close',
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // Compact legend chips matching actual rank payouts
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (winnerCount > 0)
                        _buildLegendPill(
                          label: 'Top $winnerCount Winners',
                          color: goldAccent,
                        ),
                      if (refundCount > 0)
                        _buildLegendPill(
                          label: firstRefundRank == lastRefundRank
                              ? '#$firstRefundRank Refund (PKR ${TeamService.formatCoinCount(breakdown.refundAmountPerSlotPkr)})'
                              : '#$firstRefundRank–#$lastRefundRank Refund (PKR ${TeamService.formatCoinCount(breakdown.refundAmountPerSlotPkr)})',
                          color: greenAccent,
                        ),
                      if (hasNoRefundRanks)
                        _buildLegendPill(
                          label: isContiguousNoRefund
                              ? (firstNoRefundRank == lastNoRefundRank
                                  ? '#$firstNoRefundRank No Refund'
                                  : '#$firstNoRefundRank–#$lastNoRefundRank No Refund')
                              : '$noRefundCount Ranks No Refund',
                          color: textSec,
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // Full scrollable Rank #1 .. #MaxSlots table
                  Flexible(
                    child: Container(
                      decoration: BoxDecoration(
                        color: cardSec,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: borderCol),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: (isDark ? Colors.white : Colors.black)
                                  .withOpacity(0.05),
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(11),
                              ),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 68,
                                  child: Text(
                                    'RANK',
                                    style: TextStyle(
                                      color: textSec,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    'REWARD / STATUS',
                                    style: TextStyle(
                                      color: textSec,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                ),
                                Text(
                                  'PKR',
                                  style: TextStyle(
                                    color: textSec,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Divider(height: 1, color: borderCol),
                          Flexible(
                            child: Scrollbar(
                              thumbVisibility: true,
                              child: ListView.separated(
                                shrinkWrap: true,
                                padding: EdgeInsets.zero,
                                itemCount: maxSlots,
                                separatorBuilder: (_, __) => Divider(
                                  height: 1,
                                  color: borderCol.withOpacity(0.55),
                                ),
                                itemBuilder: (_, index) {
                                  final int rank = index + 1;
                                  final payout = breakdown.payoutForRank(rank);
                                  final bool isWinner =
                                      payout != null &&
                                          payout.category == 'top_winner';
                                  final bool isRefund =
                                      payout != null &&
                                          payout.category == 'fee_refund';

                                  Color badgeColor;
                                  String badgeText;
                                  String statusLabel;
                                  String amountLabel;
                                  Color amountColor;

                                  if (isWinner) {
                                    switch (rank) {
                                      case 1:
                                        badgeColor = goldAccent;
                                        badgeText = '🥇 #1';
                                        break;
                                      case 2:
                                        badgeColor = isDark
                                            ? const Color(0xFFE2E8F0)
                                            : const Color(0xFF475569);
                                        badgeText = '🥈 #2';
                                        break;
                                      case 3:
                                        badgeColor = isDark
                                            ? const Color(0xFFFFB074)
                                            : const Color(0xFF9A3412);
                                        badgeText = '🥉 #3';
                                        break;
                                      default:
                                        badgeColor = isDark
                                            ? const Color(0xFF38BDF8)
                                            : const Color(0xFF0369A1);
                                        badgeText = '#$rank';
                                        break;
                                    }
                                    statusLabel = payout.label;
                                    amountLabel =
                                        'PKR ${TeamService.formatCoinCount(payout.amountPkr)}';
                                    amountColor =
                                        rank == 1 ? goldAccent : textPri;
                                  } else if (isRefund) {
                                    badgeColor = greenAccent;
                                    badgeText = '#$rank';
                                    statusLabel = 'Entry-Fee Refund';
                                    amountLabel =
                                        'PKR ${TeamService.formatCoinCount(payout.amountPkr)}';
                                    amountColor = greenAccent;
                                  } else {
                                    badgeColor = textSec;
                                    badgeText = '#$rank';
                                    statusLabel = 'No Refund';
                                    amountLabel = 'PKR 0';
                                    amountColor = textSec;
                                  }

                                  return Container(
                                    color: isWinner
                                        ? badgeColor.withOpacity(
                                            isDark ? 0.07 : 0.05,
                                          )
                                        : Colors.transparent,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8.5,
                                    ),
                                    child: Row(
                                      children: [
                                        SizedBox(
                                          width: 68,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: isWinner || isRefund
                                                  ? badgeColor.withOpacity(0.14)
                                                  : borderCol.withOpacity(0.22),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                              border: Border.all(
                                                color: isWinner || isRefund
                                                    ? badgeColor
                                                        .withOpacity(0.45)
                                                    : borderCol,
                                              ),
                                            ),
                                            child: Text(
                                              badgeText,
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                color: badgeColor,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w900,
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            statusLabel,
                                            style: TextStyle(
                                              color: isWinner || isRefund
                                                  ? textPri
                                                  : textSec,
                                              fontSize: 12,
                                              fontWeight: isWinner
                                                  ? FontWeight.w900
                                                  : (isRefund
                                                      ? FontWeight.w800
                                                      : FontWeight.w600),
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          amountLabel,
                                          style: TextStyle(
                                            color: amountColor,
                                            fontSize: isWinner ? 12.5 : 12,
                                            fontWeight: isWinner || isRefund
                                                ? FontWeight.w900
                                                : FontWeight.w700,
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(double.infinity, 44),
                        backgroundColor: goldAccent,
                        foregroundColor: isDark ? Colors.black : Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text(
                        'Close',
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
          },
        );
      },
    );
  }

  static Widget _buildLegendPill({
    required String label,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withOpacity(0.45)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

