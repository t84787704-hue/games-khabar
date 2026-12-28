import 'dart:math';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../models/tournament_prize_distribution.dart';
import '../../services/supabase_service.dart';
import '../../services/team_service.dart';
import '../../services/theme_service.dart';
import '../../services/tournament_payout_service.dart';

class _ParticipantSlot {
  final String key;
  final String teamId;
  final String displayName;
  final List<String> memberIds;
  final String proofUrl;

  const _ParticipantSlot({
    required this.key,
    required this.teamId,
    required this.displayName,
    required this.memberIds,
    required this.proofUrl,
  });
}

class _ProofItem {
  final String url;
  final String submittedByLabel;
  final String status;

  const _ProofItem({
    required this.url,
    required this.submittedByLabel,
    required this.status,
  });
}

/// Admin Result Settlement screen:
/// - Evaluates dynamic Top Winners, Fee Refunds, and App Commission for the
///   actual joined participant count.
/// - Displays submitted match proof screenshots for in-app verification.
/// - Lets Admin assign placements to registered participants and settle results,
///   unlocking Direct Payout submission ONLY for verified eligible winners/refundees.
class AdminResultSettlementScreen extends StatefulWidget {
  final Map<String, dynamic> tournamentData;

  const AdminResultSettlementScreen({
    super.key,
    required this.tournamentData,
  });

  @override
  State<AdminResultSettlementScreen> createState() =>
      _AdminResultSettlementScreenState();
}

class _AdminResultSettlementScreenState
    extends State<AdminResultSettlementScreen> {
  late Map<String, dynamic> _tournament;
  bool _isLoading = true;
  bool _isSettling = false;
  bool _proofsVerifiedChecked = false;
  String? _loadError;

  List<_ParticipantSlot> _participants = const [];
  List<_ProofItem> _proofItems = const [];
  final Map<String, int> _assignedRankByKey = {}; // participantKey -> 1-based rank
  TournamentResultSettlement? _existingSettlement;

  String get _tournamentId => (_tournament['id'] ?? '').toString().trim();

  @override
  void initState() {
    super.initState();
    _tournament = Map<String, dynamic>.from(widget.tournamentData);
    _existingSettlement =
        TeamService.parseTournamentResultSettlement(_tournament);
    _proofsVerifiedChecked =
        _existingSettlement?.proofScreenshotsVerified == true;
    _loadSettlementContext();
  }

  Future<void> _loadSettlementContext() async {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });

    try {
      // 1. Refresh tournament row
      if (_tournamentId.isNotEmpty) {
        try {
          final fresh = await SupabaseService.client
              .from('tournaments')
              .select()
              .eq('id', _tournamentId)
              .maybeSingle();
          if (fresh != null) {
            _tournament = Map<String, dynamic>.from(fresh);
            _existingSettlement =
                TeamService.parseTournamentResultSettlement(_tournament);
            if (_existingSettlement != null) {
              _proofsVerifiedChecked =
                  _existingSettlement!.proofScreenshotsVerified;
            }
          }
        } catch (_) {}
      }

      // 2. Load registrations
      final List<Map<String, dynamic>> regRows = [];
      if (_tournamentId.isNotEmpty) {
        try {
          final rows = await SupabaseService.client
              .from('tournament_registrations')
              .select()
              .eq('tournament_id', _tournamentId)
              .order('created_at', ascending: true);
          for (final r in rows) {
            regRows.add(Map<String, dynamic>.from(r));
          }
        } catch (_) {}
      }

      // Collect team IDs & user IDs for display resolution
      final Set<String> teamIds = {};
      final Set<String> userIds = {};
      for (final r in regRows) {
        final tid = (r['team_id'] ?? '').toString().trim();
        final uid = (r['leader_id'] ?? r['user_id'] ?? '').toString().trim();
        if (tid.isNotEmpty) teamIds.add(tid);
        if (uid.isNotEmpty) userIds.add(uid);
      }

      // Resolve teams & squad members
      final Map<String, Map<String, dynamic>> teamsById = {};
      final Map<String, List<String>> membersByTeamId = {};
      if (teamIds.isNotEmpty) {
        try {
          final teamRows = await SupabaseService.client
              .from('teams')
              .select()
              .inFilter('id', teamIds.toList());
          for (final t in teamRows) {
            final map = Map<String, dynamic>.from(t);
            final tid = (map['id'] ?? '').toString().trim();
            if (tid.isEmpty) continue;
            teamsById[tid.toLowerCase()] = map;
            final List<String> mList = [];
            final leader = (map['leader_id'] ?? '').toString().trim();
            if (leader.isNotEmpty) mList.add(leader);
            if (map['members'] is List) {
              for (final m in (map['members'] as List)) {
                final s = m?.toString().trim() ?? '';
                if (s.isNotEmpty && !mList.contains(s)) mList.add(s);
              }
            }
            membersByTeamId[tid.toLowerCase()] = mList;
          }
        } catch (_) {}

        try {
          final tmRows = await SupabaseService.client
              .from('team_members')
              .select('team_id, user_id, status')
              .inFilter('team_id', teamIds.toList());
          for (final row in tmRows) {
            final st = (row['status'] ?? 'active').toString().toLowerCase();
            if (st == 'rejected' || st == 'removed' || st == 'left') continue;
            final tid = (row['team_id'] ?? '').toString().trim().toLowerCase();
            final uid = (row['user_id'] ?? '').toString().trim();
            if (tid.isEmpty || uid.isEmpty) continue;
            final list = membersByTeamId.putIfAbsent(tid, () => []);
            if (!list.contains(uid)) list.add(uid);
          }
        } catch (_) {}
      }

      // Resolve solo usernames from profiles/users
      final Map<String, String> userNamesById = {};
      if (userIds.isNotEmpty) {
        for (final table in const ['profiles', 'users']) {
          try {
            final rows = await SupabaseService.client
                .from(table)
                .select('id, username, full_name, display_name')
                .inFilter('id', userIds.toList());
            for (final row in rows) {
              final id = (row['id'] ?? '').toString().trim().toLowerCase();
              final name = (row['username'] ??
                      row['display_name'] ??
                      row['full_name'] ??
                      '')
                  .toString()
                  .trim();
              if (id.isNotEmpty && name.isNotEmpty) {
                userNamesById.putIfAbsent(id, () => name);
              }
            }
          } catch (_) {}
        }
      }

      // Build participants list & gather proof screenshots
      final List<_ParticipantSlot> slots = [];
      final List<_ProofItem> proofs = [];
      final Set<String> seenProofUrls = {};

      void addProof(String url, String label, String status) {
        final clean = url.trim();
        if (clean.isEmpty || !clean.startsWith('http')) return;
        if (seenProofUrls.add(clean)) {
          proofs.add(_ProofItem(
            url: clean,
            submittedByLabel: label.trim().isNotEmpty ? label.trim() : 'Participant',
            status: status.trim().isNotEmpty ? status.trim() : 'submitted',
          ));
        }
      }

      final tProofUrl = SupabaseService.extractProofImageUrlFromRow(_tournament);
      if (tProofUrl.isNotEmpty) {
        addProof(
          tProofUrl,
          (_tournament['proof_team_name'] ??
                  _tournament['winner_team_name'] ??
                  'Submitted Team')
              .toString(),
          (_tournament['proof_status'] ?? 'under_review').toString(),
        );
      }

      final bool isSinglePlayer = TeamService.isSoloTournament(_tournament);

      for (int i = 0; i < regRows.length; i++) {
        final r = regRows[i];
        final regId = (r['id'] ?? 'reg_$i').toString().trim();
        final tid = (r['team_id'] ?? '').toString().trim();
        final uid = (r['leader_id'] ?? r['user_id'] ?? '').toString().trim();
        final teamMap = tid.isNotEmpty ? teamsById[tid.toLowerCase()] : null;
        final List<String> members = [];
        if (tid.isNotEmpty && membersByTeamId.containsKey(tid.toLowerCase())) {
          members.addAll(membersByTeamId[tid.toLowerCase()]!);
        }
        if (uid.isNotEmpty && !members.contains(uid)) {
          members.add(uid);
        }

        String displayName = (r['team_name'] ??
                teamMap?['name'] ??
                r['player_name'] ??
                r['username'] ??
                '')
            .toString()
            .trim();
        if (displayName.isEmpty && uid.isNotEmpty) {
          displayName = userNamesById[uid.toLowerCase()] ?? '';
        }
        if (displayName.isEmpty) {
          displayName = isSinglePlayer ? 'Player #${i + 1}' : 'Squad #${i + 1}';
        }

        final rProof = SupabaseService.extractProofImageUrlFromRow(r);
        if (rProof.isNotEmpty) {
          addProof(
            rProof,
            displayName,
            (r['proof_status'] ?? 'under_review').toString(),
          );
        }

        slots.add(_ParticipantSlot(
          key: tid.isNotEmpty ? 'team_$tid' : (uid.isNotEmpty ? 'user_$uid' : regId),
          teamId: tid,
          displayName: displayName,
          memberIds: members,
          proofUrl: rProof,
        ));
      }

      // Also check `reward_claims` backup proofs (`tourn_proof_<tournamentId>`)
      if (_tournamentId.isNotEmpty) {
        try {
          final claimProofs = await SupabaseService.client
              .from('reward_claims')
              .select()
              .eq('week_key', 'tourn_proof_$_tournamentId')
              .order('created_at', ascending: false)
              .limit(10);
          for (final cp in claimProofs) {
            final row = Map<String, dynamic>.from(cp);
            final st = (row['status'] ?? '').toString().toLowerCase();
            if (st == 'rejected' || st == 'declined' || st == 'deleted') {
              continue;
            }
            final url = SupabaseService.extractProofImageUrlFromRow(row);
            if (url.isNotEmpty) {
              addProof(
                url,
                (row['team_name'] ?? row['player_ign'] ?? 'Submitted Proof')
                    .toString(),
                st.isEmpty ? 'under_review' : st,
              );
            }
          }
        } catch (_) {}
      }

      // Restore previously assigned placements if already settled
      _assignedRankByKey.clear();
      if (_existingSettlement != null) {
        for (final entry in _existingSettlement!.placements) {
          for (final slot in slots) {
            final bool matchTeam = entry.teamId.isNotEmpty &&
                slot.teamId.isNotEmpty &&
                entry.teamId.toLowerCase() == slot.teamId.toLowerCase();
            final bool matchMember = entry.memberIds.any(
              (m) => slot.memberIds.any(
                (sm) => sm.toLowerCase() == m.toLowerCase(),
              ),
            );
            if (matchTeam || matchMember) {
              _assignedRankByKey[slot.key] = entry.rank;
              break;
            }
          }
        }
      }

      if (mounted) {
        setState(() {
          _participants = slots;
          _proofItems = proofs;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadError = 'Failed to load tournament participants: $e';
          _isLoading = false;
        });
      }
    }
  }

  bool get _isSinglePlayer => TeamService.isSoloTournament(_tournament);

  int get _entryFeePerSlot => _isSinglePlayer
      ? TeamService.parseTournamentEntryFeePerPlayer(_tournament)
      : TeamService.parseTournamentEntryFeeTotal(_tournament);

  int get _effectiveParticipantCount => max(
        _participants.length,
        int.tryParse(
                (_tournament['joined_teams_count'] ??
                        _tournament['teams_joined'] ??
                        _tournament['current_teams'] ??
                        0)
                    .toString()) ??
            0,
      );

  TournamentPrizeDistribution get _distribution {
    final parsed = TeamService.parseTournamentPrizeDistribution(_tournament);
    if (parsed != null) return parsed;
    final int fallbackSlots = _effectiveParticipantCount > 0
        ? _effectiveParticipantCount
        : TeamService.resolveMaxSlotsForTournament(_tournament);
    return TournamentPrizeDistribution.smartDefault(
      maxSlots: fallbackSlots,
      feePerSlot: _entryFeePerSlot,
    );
  }

  DynamicPoolBreakdown get _liveBreakdown {
    final int count = _effectiveParticipantCount > 0
        ? _effectiveParticipantCount
        : TeamService.resolveMaxSlotsForTournament(_tournament);
    return _distribution.evaluateForParticipants(
      participantCount: count,
      entryFeePerSlot: _entryFeePerSlot,
    );
  }

  List<int> _eligibleRankOptions(DynamicPoolBreakdown breakdown) {
    final Set<int> ranks = {};
    for (final t in breakdown.effectiveTopWinners) {
      ranks.add(t.rank);
    }
    if (breakdown.refundEnabled && breakdown.refundSlotsCount > 0) {
      for (int r = breakdown.refundStartRank; r <= breakdown.refundEndRank; r++) {
        ranks.add(r);
      }
    }
    final list = ranks.toList()..sort();
    return list;
  }

  void _assignRank(String participantKey, int? rank) {
    setState(() {
      if (rank == null || rank <= 0) {
        _assignedRankByKey.remove(participantKey);
        return;
      }
      // Remove duplicate assignment of same rank from any other participant
      _assignedRankByKey.removeWhere((k, v) => v == rank && k != participantKey);
      _assignedRankByKey[participantKey] = rank;
    });
  }

  void _openProofViewer(_ProofItem item) {
    showDialog(
      context: context,
      barrierColor: Colors.black.withOpacity(0.92),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: EdgeInsets.zero,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.5,
                child: Center(
                  child: CachedNetworkImage(
                    imageUrl: item.url,
                    fit: BoxFit.contain,
                    placeholder: (_, __) => const CircularProgressIndicator(
                      color: Color(0xFF00FF88),
                    ),
                    errorWidget: (_, __, ___) => const Icon(
                      Icons.broken_image_outlined,
                      color: Colors.white54,
                      size: 56,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: MediaQuery.of(ctx).padding.top + 12,
              left: 16,
              right: 72,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.7),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white24),
                ),
                child: Text(
                  'Match Proof • ${item.submittedByLabel}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            Positioned(
              top: MediaQuery.of(ctx).padding.top + 12,
              right: 16,
              child: Material(
                color: Colors.black.withOpacity(0.7),
                shape: const CircleBorder(
                  side: BorderSide(color: Colors.white24),
                ),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => Navigator.of(ctx).pop(),
                  child: const Padding(
                    padding: EdgeInsets.all(10),
                    child: Icon(Icons.close_rounded, color: Colors.white),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmAndSettleResults() async {
    if (_isSettling) return;
    final breakdown = _liveBreakdown;
    if (_assignedRankByKey.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Assign at least one eligible placement before settling.'),
          backgroundColor: Color(0xFFFF4655),
        ),
      );
      return;
    }
    if (!_proofsVerifiedChecked) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Please verify match proof screenshots first before unlocking payouts.',
          ),
          backgroundColor: Color(0xFFFF8A00),
        ),
      );
      return;
    }

    // Build settled placement entries strictly for eligible ranks
    final List<SettledPlacementEntry> entries = [];
    for (final slot in _participants) {
      final int? rank = _assignedRankByKey[slot.key];
      if (rank == null || rank <= 0) continue;
      final payoutInfo = breakdown.payoutForRank(rank);
      if (payoutInfo == null || payoutInfo.amountPkr <= 0) continue;
      entries.add(SettledPlacementEntry(
        rank: rank,
        teamId: slot.teamId,
        teamName: slot.displayName,
        memberIds: slot.memberIds,
        category: payoutInfo.category,
        totalPayoutPkr: payoutInfo.amountPkr,
        proofVerified: true,
      ));
    }
    entries.sort((a, b) => a.rank.compareTo(b.rank));

    if (entries.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No eligible payout/refund placements selected.'),
          backgroundColor: Color(0xFFFF4655),
        ),
      );
      return;
    }

    int assignedTotalPkr = 0;
    for (final e in entries) {
      assignedTotalPkr += e.totalPayoutPkr;
    }
    final int commissionPkr = max(0, breakdown.collectedPoolPkr - assignedTotalPkr);

    // Extra warning dialog if assigned payouts exceed collected pool
    if (breakdown.collectedPoolPkr > 0 &&
        assignedTotalPkr > breakdown.collectedPoolPkr) {
      final bool? proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: ThemeService.card,
          title: const Text(
            'Pool Exceeded Warning',
            style: TextStyle(fontWeight: FontWeight.w900),
          ),
          content: Text(
            'Assigned payouts + refunds (PKR ${TeamService.formatCoinCount(assignedTotalPkr)}) exceed the collected pool (PKR ${TeamService.formatCoinCount(breakdown.collectedPoolPkr)}) by PKR ${TeamService.formatCoinCount(assignedTotalPkr - breakdown.collectedPoolPkr)}. Do you still want to settle and unlock these payouts?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFFF8A00),
                foregroundColor: Colors.black,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Proceed Anyway'),
            ),
          ],
        ),
      );
      if (proceed != true) return;
    }

    setState(() => _isSettling = true);

    try {
      final adminEmail =
          SupabaseService.client.auth.currentUser?.email ?? 'Admin';
      final settlement = TournamentResultSettlement(
        isSettled: true,
        settledBy: adminEmail,
        settledAt: DateTime.now().toUtc(),
        participantCount: _effectiveParticipantCount,
        collectedPoolPkr: breakdown.collectedPoolPkr,
        appCommissionPkr: commissionPkr,
        proofScreenshotsVerified: true,
        placements: entries,
      );

      final String updatedRules = TeamService.upsertTournamentSettlementInRules(
        existingRules: (_tournament['rules'] ?? '').toString(),
        settlement: settlement,
      );

      final SettledPlacementEntry? rank1 = settlement.firstPlace;
      final Map<String, dynamic> updatePayload = {
        'rules': updatedRules,
        'status': 'completed',
        'proof_status': 'approved',
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        if (rank1 != null && rank1.teamId.isNotEmpty)
          'winner_team_id': rank1.teamId,
        if (rank1 != null && rank1.teamName.isNotEmpty)
          'winner_team_name': rank1.teamName,
      };

      await TeamService.insertOrUpdateTournamentSafely(
        payload: updatePayload,
        existingId: _tournamentId,
      );

      // Provision Direct Payout requests ONLY for verified eligible winners/refundees
      final String tTitle = (_tournament['title'] ?? 'Tournament').toString();
      final String tGame =
          (_tournament['game_name'] ?? _tournament['game'] ?? 'Free Fire')
              .toString();

      for (final entry in entries) {
        if (entry.memberIds.isEmpty || entry.totalPayoutPkr <= 0) continue;
        final String roleTag = entry.isTopWinner
            ? '#${entry.rank} Winner'
            : '#${entry.rank} Fee Refund';
        await TournamentPayoutService.provisionWinningTeamPayouts(
          tournamentId: _tournamentId,
          tournamentTitle: tTitle,
          gameName: tGame,
          teamId: entry.teamId,
          teamName: '$roleTag • ${entry.teamName}',
          memberIds: entry.memberIds,
          totalPrizePoolPkr: entry.totalPayoutPkr,
          approvedBy: adminEmail,
        );
      }

      _tournament['rules'] = updatedRules;
      _tournament['status'] = 'completed';
      _tournament['proof_status'] = 'approved';
      if (rank1 != null) {
        if (rank1.teamId.isNotEmpty) {
          _tournament['winner_team_id'] = rank1.teamId;
        }
        if (rank1.teamName.isNotEmpty) {
          _tournament['winner_team_name'] = rank1.teamName;
        }
      }
      _existingSettlement = settlement;

      if (mounted) {
        setState(() => _isSettling = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Results Settled! Payouts unlocked for ${entries.length} eligible ${entries.length == 1 ? 'placement' : 'placements'} (Total PKR ${TeamService.formatCoinCount(assignedTotalPkr)}).',
              style: const TextStyle(
                color: Colors.black,
                fontWeight: FontWeight.w900,
              ),
            ),
            backgroundColor: const Color(0xFF00FF88),
          ),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSettling = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Settlement failed: $e'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    final Color goldAccent =
        isDark ? const Color(0xFFFFD700) : const Color(0xFFB45309);
    final Color greenAccent =
        isDark ? const Color(0xFF00FF88) : const Color(0xFF047857);
    final Color skyAccent =
        isDark ? const Color(0xFF38BDF8) : const Color(0xFF0369A1);
    final Color warnAccent = const Color(0xFFFF4655);

    final String title = (_tournament['title'] ?? 'Tournament').toString();
    final String game =
        (_tournament['game_name'] ?? _tournament['game'] ?? '').toString();
    final String format = TeamService.resolveTournamentFormat(_tournament);
    final String unitLabel = _isSinglePlayer ? 'players' : 'teams';
    final DynamicPoolBreakdown breakdown = _liveBreakdown;
    final List<int> rankOptions = _eligibleRankOptions(breakdown);

    int assignedPayoutsTotal = 0;
    int assignedWinnersCount = 0;
    int assignedRefundsCount = 0;
    for (final slot in _participants) {
      final r = _assignedRankByKey[slot.key];
      if (r == null) continue;
      final info = breakdown.payoutForRank(r);
      if (info == null) continue;
      assignedPayoutsTotal += info.amountPkr;
      if (info.category == 'top_winner') {
        assignedWinnersCount++;
      } else {
        assignedRefundsCount++;
      }
    }
    final bool assignedExceedsPool = breakdown.collectedPoolPkr > 0 &&
        assignedPayoutsTotal > breakdown.collectedPoolPkr;
    final int assignedCommission =
        max(0, breakdown.collectedPoolPkr - assignedPayoutsTotal);

    return Scaffold(
      backgroundColor: ThemeService.background,
      appBar: AppBar(
        backgroundColor: ThemeService.card,
        foregroundColor: ThemeService.textPrimary,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Result Settlement & Payouts',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
            ),
            Text(
              '$title • $game ($format)',
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _isLoading ? null : _loadSettlementContext,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(
              child: CircularProgressIndicator(color: Color(0xFF00FF88)),
            )
          : _loadError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.error_outline_rounded,
                            size: 40, color: warnAccent),
                        const SizedBox(height: 10),
                        Text(
                          _loadError!,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: ThemeService.textPrimary),
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          onPressed: _loadSettlementContext,
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
                  children: [
                    if (_existingSettlement?.isSettled == true) ...[
                      Container(
                        padding: const EdgeInsets.all(11),
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: greenAccent.withOpacity(0.14),
                          borderRadius: BorderRadius.circular(12),
                          border:
                              Border.all(color: greenAccent.withOpacity(0.55)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.verified_rounded,
                                color: greenAccent, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Tournament already settled (${_existingSettlement!.placements.length} eligible placements unlocked). You can review or update placements below.',
                                style: TextStyle(
                                  color: greenAccent,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    // 1. Live Pool & Commission Summary Card
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: ThemeService.card,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: assignedExceedsPool
                              ? warnAccent.withOpacity(0.7)
                              : goldAccent.withOpacity(0.45),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.account_balance_wallet_rounded,
                                  color: goldAccent, size: 18),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Text(
                                  'Live Settlement Pool (${breakdown.participantCount} $unitLabel)',
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          _summaryRow(
                            'Collected Pool (${breakdown.participantCount} × PKR ${TeamService.formatCoinCount(_entryFeePerSlot)})',
                            'PKR ${TeamService.formatCoinCount(breakdown.collectedPoolPkr)}',
                            ThemeService.textPrimary,
                          ),
                          const SizedBox(height: 4),
                          _summaryRow(
                            'Assigned Payouts ($assignedWinnersCount winners, $assignedRefundsCount refunds)',
                            'PKR ${TeamService.formatCoinCount(assignedPayoutsTotal)}',
                            assignedExceedsPool ? warnAccent : greenAccent,
                          ),
                          const SizedBox(height: 4),
                          _summaryRow(
                            'App Commission',
                            assignedExceedsPool
                                ? '-PKR ${TeamService.formatCoinCount(assignedPayoutsTotal - breakdown.collectedPoolPkr)}'
                                : 'PKR ${TeamService.formatCoinCount(assignedCommission)}',
                            assignedExceedsPool ? warnAccent : skyAccent,
                          ),
                          if (assignedExceedsPool) ...[
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: warnAccent.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: warnAccent.withOpacity(0.5)),
                              ),
                              child: Text(
                                'Warning: Assigned payouts exceed the collected pool by PKR ${TeamService.formatCoinCount(assignedPayoutsTotal - breakdown.collectedPoolPkr)}.',
                                style: TextStyle(
                                  color: warnAccent,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // 2. Match Proof Screenshot Verification Section
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: ThemeService.card,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: _proofsVerifiedChecked
                              ? greenAccent.withOpacity(0.55)
                              : ThemeService.border,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.fact_check_rounded,
                                  color: skyAccent, size: 18),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Text(
                                  'Match Proof Screenshots (${_proofItems.length})',
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (_proofItems.isEmpty)
                            Text(
                              'No proof screenshot uploaded yet. You can still verify room results manually and check the box below to settle.',
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            )
                          else
                            SizedBox(
                              height: 118,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: _proofItems.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(width: 10),
                                itemBuilder: (_, idx) {
                                  final item = _proofItems[idx];
                                  return GestureDetector(
                                    onTap: () => _openProofViewer(item),
                                    child: Container(
                                      width: 145,
                                      decoration: BoxDecoration(
                                        color: ThemeService.cardSecondary,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                            color: ThemeService.border),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Expanded(
                                            child: ClipRRect(
                                              borderRadius:
                                                  const BorderRadius.vertical(
                                                top: Radius.circular(9),
                                              ),
                                              child: CachedNetworkImage(
                                                imageUrl: item.url,
                                                fit: BoxFit.cover,
                                                placeholder: (_, __) =>
                                                    const Center(
                                                  child:
                                                      CircularProgressIndicator(
                                                    strokeWidth: 2,
                                                  ),
                                                ),
                                                errorWidget: (_, __, ___) =>
                                                    const Icon(
                                                  Icons.broken_image_outlined,
                                                ),
                                              ),
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 4,
                                            ),
                                            child: Text(
                                              item.submittedByLabel,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: ThemeService.textPrimary,
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          const SizedBox(height: 8),
                          CheckboxListTile(
                            value: _proofsVerifiedChecked,
                            activeColor: greenAccent,
                            contentPadding: EdgeInsets.zero,
                            controlAffinity: ListTileControlAffinity.leading,
                            title: Text(
                              'I have verified match proof screenshots & final scoreboard',
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            subtitle: Text(
                              'Required before unlocking payout submission for eligible winners/refundees.',
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 10.5,
                              ),
                            ),
                            onChanged: (val) => setState(
                              () => _proofsVerifiedChecked = val ?? false,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // 3. Assign Placements List
                    Text(
                      'Assign Placements (${_participants.length} Registered)',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Only participants assigned a Top Winner or Fee-Refund rank will unlock Direct Payout submission.',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.2,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (_participants.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: ThemeService.card,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: ThemeService.border),
                        ),
                        child: Text(
                          'No registered players/teams found for this tournament yet.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      )
                    else
                      for (final slot in _participants) ...[
                        _buildParticipantCard(
                          slot: slot,
                          breakdown: breakdown,
                          rankOptions: rankOptions,
                          goldAccent: goldAccent,
                          greenAccent: greenAccent,
                        ),
                        const SizedBox(height: 8),
                      ],
                    const SizedBox(height: 14),

                    // 4. Confirm Settlement CTA
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF00FF88),
                          foregroundColor: Colors.black,
                          minimumSize: const Size(double.infinity, 50),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed:
                            _isSettling ? null : _confirmAndSettleResults,
                        icon: _isSettling
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  color: Colors.black,
                                  strokeWidth: 2.2,
                                ),
                              )
                            : const Icon(Icons.verified_user_rounded),
                        label: Text(
                          _isSettling
                              ? 'Settling & Unlocking Payouts...'
                              : 'Confirm Settlement & Unlock Eligible Payouts',
                          style: const TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }

  Widget _buildParticipantCard({
    required _ParticipantSlot slot,
    required DynamicPoolBreakdown breakdown,
    required List<int> rankOptions,
    required Color goldAccent,
    required Color greenAccent,
  }) {
    final int? selectedRank = _assignedRankByKey[slot.key];
    final payoutInfo =
        selectedRank != null ? breakdown.payoutForRank(selectedRank) : null;
    final bool isEligible = payoutInfo != null && payoutInfo.amountPkr > 0;
    final Color badgeColor = isEligible
        ? (payoutInfo.category == 'top_winner' ? goldAccent : greenAccent)
        : ThemeService.textSecondary;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isEligible ? badgeColor.withOpacity(0.55) : ThemeService.border,
          width: isEligible ? 1.3 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      slot.displayName,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      '${slot.memberIds.length} ${slot.memberIds.length == 1 ? 'member' : 'members'}',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 10.8,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: badgeColor.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: badgeColor.withOpacity(0.45)),
                ),
                child: Text(
                  isEligible
                      ? 'UNLOCKS PKR ${TeamService.formatCoinCount(payoutInfo.amountPkr)}'
                      : 'NOT ELIGIBLE',
                  style: TextStyle(
                    color: badgeColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<int?>(
            value: rankOptions.contains(selectedRank) ? selectedRank : null,
            isExpanded: true,
            dropdownColor: ThemeService.card,
            decoration: InputDecoration(
              labelText: 'Assigned Placement',
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              filled: true,
              fillColor: ThemeService.cardSecondary,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(9),
              ),
            ),
            items: [
              const DropdownMenuItem<int?>(
                value: null,
                child: Text('Unranked / Not Eligible (PKR 0)'),
              ),
              for (final rank in rankOptions)
                DropdownMenuItem<int?>(
                  value: rank,
                  child: Builder(
                    builder: (_) {
                      final info = breakdown.payoutForRank(rank);
                      final String prefix = info?.category == 'top_winner'
                          ? (rank == 1
                              ? '🥇 #1'
                              : rank == 2
                                  ? '🥈 #2'
                                  : rank == 3
                                      ? '🥉 #3'
                                      : '🏆 #$rank')
                          : '🔄 #$rank';
                      return Text(
                        '$prefix — ${info?.label ?? 'Placement'} (PKR ${TeamService.formatCoinCount(info?.amountPkr ?? 0)})',
                        overflow: TextOverflow.ellipsis,
                      );
                    },
                  ),
                ),
            ],
            onChanged: (val) => _assignRank(slot.key, val),
          ),
        ],
      ),
    );
  }

  Widget _summaryRow(String label, String value, Color valueColor) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 11.2,
              fontWeight: FontWeight.w700,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          value,
          style: TextStyle(
            color: valueColor,
            fontSize: 12.2,
            fontWeight: FontWeight.w900,
          ),
        ),
      ],
    );
  }
}
