import 'dart:convert';
import 'dart:math';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../models/tournament_prize_distribution.dart';
import '../../services/supabase_service.dart';
import '../../services/team_service.dart';
import '../../services/theme_service.dart';
import '../../services/tournament_entry_payment_service.dart';
import '../../services/tournament_payout_service.dart';
import '../tournaments_screen.dart';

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

      // 2. Load confirmed participants from ALL sources:
      //    (a) tournament_registrations (try slot_number order, fallback to unordered select)
      //    (b) accepted entry payments in reward_claims (status = 'delivered')
      //    (c) match proof submitters (tournament row + tourn_proof_<id> backup rows)
      final List<Map<String, dynamic>> regRows = [];
      if (_tournamentId.isNotEmpty) {
        try {
          final rows = await SupabaseService.client
              .from('tournament_registrations')
              .select('*, teams(id, name, tag, logo_url, leader_id)')
              .eq('tournament_id', _tournamentId)
              .order('slot_number', ascending: true)
              .limit(200);
          for (final r in rows) {
            regRows.add(Map<String, dynamic>.from(r));
          }
        } catch (_) {
          try {
            final rows = await SupabaseService.client
                .from('tournament_registrations')
                .select()
                .eq('tournament_id', _tournamentId)
                .limit(200);
            for (final r in rows) {
              regRows.add(Map<String, dynamic>.from(r));
            }
          } catch (_) {}
        }
      }

      // 2b. Load accepted entry payments in reward_claims (status = 'delivered')
      final List<Map<String, dynamic>> acceptedEntryPayRows = [];
      if (_tournamentId.isNotEmpty) {
        try {
          final payRows = await SupabaseService.client
              .from('reward_claims')
              .select()
              .like(
                'week_key',
                '${TournamentEntryPaymentService.entryPayWeekKeyPrefix}${_tournamentId}_%',
              )
              .eq('status', 'delivered')
              .order('created_at', ascending: true)
              .limit(200);
          for (final row in payRows) {
            acceptedEntryPayRows.add(Map<String, dynamic>.from(row));
          }
        } catch (_) {}
      }

      // 2c. Load backup match proofs from reward_claims (`tourn_proof_<tournamentId>`)
      final List<Map<String, dynamic>> backupProofRows = [];
      if (_tournamentId.isNotEmpty) {
        try {
          final claimProofs = await SupabaseService.client
              .from('reward_claims')
              .select()
              .eq('week_key', 'tourn_proof_$_tournamentId')
              .order('created_at', ascending: false)
              .limit(25);
          for (final cp in claimProofs) {
            final row = Map<String, dynamic>.from(cp);
            final st = (row['status'] ?? '').toString().toLowerCase();
            if (st == 'rejected' || st == 'declined' || st == 'deleted') {
              continue;
            }
            backupProofRows.add(row);
          }
        } catch (_) {}
      }

      Map<String, dynamic> parseEntryPayMeta(Map<String, dynamic> row) {
        final note = (row['admin_note'] ?? '').toString().trim();
        if (note.startsWith(TournamentEntryPaymentService.entryPayNotePrefix)) {
          try {
            final decoded = jsonDecode(
              note
                  .substring(
                    TournamentEntryPaymentService.entryPayNotePrefix.length,
                  )
                  .trim(),
            );
            if (decoded is Map) {
              return Map<String, dynamic>.from(decoded);
            }
          } catch (_) {}
        }
        return const <String, dynamic>{};
      }

      // Collect team IDs, team names (for proof-only fallback lookup), & user IDs
      final Set<String> teamIds = {};
      final Set<String> lookupTeamNames = {};
      final Set<String> userIds = {};

      void collectIds({
        String? teamId,
        String? userId,
        String? teamName,
      }) {
        final tid = (teamId ?? '').trim();
        final uid = (userId ?? '').trim();
        final tName = (teamName ?? '').trim();
        if (tid.isNotEmpty && tid.toLowerCase() != 'null') {
          teamIds.add(tid);
        } else if (tName.isNotEmpty &&
            tName.toLowerCase() != 'submitted team' &&
            tName.toLowerCase() != 'submitted proof') {
          lookupTeamNames.add(tName);
        }
        if (uid.isNotEmpty && uid.toLowerCase() != 'null') {
          userIds.add(uid);
        }
      }

      for (final r in regRows) {
        final nestedTeam = r['teams'] is Map
            ? Map<String, dynamic>.from(r['teams'] as Map)
            : null;
        collectIds(
          teamId: (r['team_id'] ?? nestedTeam?['id'] ?? '').toString(),
          userId:
              (r['leader_id'] ?? r['user_id'] ?? nestedTeam?['leader_id'] ?? '')
                  .toString(),
          teamName: (r['team_name'] ?? nestedTeam?['name'] ?? '').toString(),
        );
      }

      for (final row in acceptedEntryPayRows) {
        final meta = parseEntryPayMeta(row);
        collectIds(
          teamId: (meta['team_id'] ?? row['team_id'] ?? '').toString(),
          userId: (meta['user_id'] ?? row['user_id'] ?? '').toString(),
          teamName: (meta['team_name'] ?? row['team_name'] ?? '').toString(),
        );
      }

      final tProofUrl = SupabaseService.extractProofImageUrlFromRow(_tournament);
      if (tProofUrl.isNotEmpty) {
        collectIds(
          teamId: (_tournament['proof_team_id'] ??
                  _tournament['winner_team_id'] ??
                  '')
              .toString(),
          userId: (_tournament['proof_submitted_by'] ??
                  _tournament['winner_leader_id'] ??
                  '')
              .toString(),
          teamName: (_tournament['proof_team_name'] ??
                  _tournament['winner_team_name'] ??
                  '')
              .toString(),
        );
      }

      for (final row in backupProofRows) {
        collectIds(
          teamId: (row['team_id'] ?? '').toString(),
          userId: (row['user_id'] ?? '').toString(),
          teamName: (row['team_name'] ?? '').toString(),
        );
      }

      // Resolve teams by name if a proof row only stored team_name (e.g., "mtk")
      final Map<String, Map<String, dynamic>> teamsById = {};
      final Map<String, Map<String, dynamic>> teamsByLowerName = {};
      final Map<String, List<String>> membersByTeamId = {};

      void indexTeamMap(Map<String, dynamic> map) {
        final tid = (map['id'] ?? '').toString().trim();
        if (tid.isEmpty) return;
        final lowerTid = tid.toLowerCase();
        teamsById[lowerTid] = map;
        final tName = (map['name'] ?? '').toString().trim();
        if (tName.isNotEmpty) {
          teamsByLowerName[tName.toLowerCase()] = map;
        }
        final List<String> mList =
            membersByTeamId.putIfAbsent(lowerTid, () => []);
        final leader = (map['leader_id'] ?? '').toString().trim();
        if (leader.isNotEmpty && !mList.contains(leader)) {
          mList.add(leader);
        }
        if (map['members'] is List) {
          for (final m in (map['members'] as List)) {
            final s = m?.toString().trim() ?? '';
            if (s.isNotEmpty && !mList.contains(s)) mList.add(s);
          }
        }
      }

      if (lookupTeamNames.isNotEmpty) {
        for (final tName in lookupTeamNames) {
          try {
            final found = await SupabaseService.client
                .from('teams')
                .select()
                .ilike('name', tName)
                .limit(1)
                .maybeSingle();
            if (found != null) {
              final map = Map<String, dynamic>.from(found);
              final tid = (map['id'] ?? '').toString().trim();
              if (tid.isNotEmpty) {
                teamIds.add(tid);
                indexTeamMap(map);
              }
            }
          } catch (_) {}
        }
      }

      // Resolve teams & squad members by team ID
      if (teamIds.isNotEmpty) {
        final safeTeamUuids = teamIds
            .map(SupabaseService.toUuid)
            .where((id) => id != '00000000-0000-0000-0000-000000000000')
            .toSet()
            .toList();
        if (safeTeamUuids.isNotEmpty) {
          try {
            final teamRows = await SupabaseService.client
                .from('teams')
                .select()
                .inFilter('id', safeTeamUuids);
            for (final t in teamRows) {
              indexTeamMap(Map<String, dynamic>.from(t));
            }
          } catch (_) {}

          try {
            final tmRows = await SupabaseService.client
                .from('team_members')
                .select('team_id, user_id, status')
                .inFilter('team_id', safeTeamUuids);
            for (final row in tmRows) {
              final st = (row['status'] ?? 'active').toString().toLowerCase();
              if (st == 'rejected' || st == 'removed' || st == 'left') continue;
              final tid =
                  (row['team_id'] ?? '').toString().trim().toLowerCase();
              final uid = (row['user_id'] ?? '').toString().trim();
              if (tid.isEmpty || uid.isEmpty) continue;
              final list = membersByTeamId.putIfAbsent(tid, () => []);
              if (!list.contains(uid)) list.add(uid);
            }
          } catch (_) {}
        }
      }

      // Resolve solo usernames from profiles/users
      final Map<String, String> userNamesById = {};
      if (userIds.isNotEmpty) {
        final safeUserUuids = userIds
            .map(SupabaseService.toUuid)
            .where((id) => id != '00000000-0000-0000-0000-000000000000')
            .toSet()
            .toList();
        if (safeUserUuids.isNotEmpty) {
          for (final table in const ['profiles', 'users']) {
            try {
              final rows = await SupabaseService.client
                  .from(table)
                  .select('id, username, full_name, display_name')
                  .inFilter('id', safeUserUuids);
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
      }

      // Build unified deduplicated participants list & gather proof screenshots
      final List<_ParticipantSlot> slots = [];
      final List<_ProofItem> proofs = [];
      final Set<String> seenProofUrls = {};

      void addProof(String url, String label, String status) {
        final clean = url.trim();
        if (clean.isEmpty || !clean.startsWith('http')) return;
        if (seenProofUrls.add(clean)) {
          proofs.add(_ProofItem(
            url: clean,
            submittedByLabel:
                label.trim().isNotEmpty ? label.trim() : 'Participant',
            status: status.trim().isNotEmpty ? status.trim() : 'submitted',
          ));
        }
      }

      final bool isSinglePlayer = TeamService.isSoloTournament(_tournament);

      void upsertParticipantSlot({
        required String fallbackKey,
        required String rawTeamId,
        required String rawUserId,
        required String rawDisplayName,
        String proofUrl = '',
        Map<String, dynamic>? nestedTeam,
      }) {
        String tid = rawTeamId.trim();
        if (tid.toLowerCase() == 'null') tid = '';
        String uid = rawUserId.trim();
        if (uid.toLowerCase() == 'null') uid = '';
        String displayName = rawDisplayName.trim();
        if (displayName.toLowerCase() == 'null') displayName = '';

        // Match team by ID or by lowercased team name (for proof-only records)
        Map<String, dynamic>? teamMap =
            tid.isNotEmpty ? teamsById[tid.toLowerCase()] : nestedTeam;
        if (teamMap == null && !isSinglePlayer && displayName.isNotEmpty) {
          teamMap = teamsByLowerName[displayName.toLowerCase()];
          if (teamMap != null && tid.isEmpty) {
            tid = (teamMap['id'] ?? '').toString().trim();
          }
        }
        if (displayName.isEmpty && teamMap != null) {
          displayName = (teamMap['name'] ?? '').toString().trim();
        }
        if (displayName.isEmpty && uid.isNotEmpty) {
          displayName = userNamesById[uid.toLowerCase()] ?? '';
        }

        final List<String> members = [];
        if (tid.isNotEmpty && membersByTeamId.containsKey(tid.toLowerCase())) {
          members.addAll(membersByTeamId[tid.toLowerCase()]!);
        }
        final nestedLeader = (teamMap?['leader_id'] ?? '').toString().trim();
        if (nestedLeader.isNotEmpty && !members.contains(nestedLeader)) {
          members.add(nestedLeader);
        }
        if (uid.isNotEmpty && !members.contains(uid)) {
          members.add(uid);
        }

        if (tid.isEmpty && uid.isEmpty && displayName.isEmpty) return;

        // Deduplicate against existing slots
        int matchIdx = -1;
        for (int idx = 0; idx < slots.length; idx++) {
          final existing = slots[idx];
          final bool sameTeam = !isSinglePlayer &&
              tid.isNotEmpty &&
              existing.teamId.isNotEmpty &&
              existing.teamId.toLowerCase() == tid.toLowerCase();
          final bool sameSoloUser = isSinglePlayer &&
              uid.isNotEmpty &&
              existing.memberIds.any((m) => m.toLowerCase() == uid.toLowerCase());
          final bool sameSquadMember = !isSinglePlayer &&
              tid.isEmpty &&
              uid.isNotEmpty &&
              existing.memberIds.any((m) => m.toLowerCase() == uid.toLowerCase());
          final bool sameName = !isSinglePlayer &&
              displayName.isNotEmpty &&
              existing.displayName.toLowerCase() == displayName.toLowerCase();
          if (sameTeam || sameSoloUser || sameSquadMember || sameName) {
            matchIdx = idx;
            break;
          }
        }

        if (matchIdx >= 0) {
          final existing = slots[matchIdx];
          final mergedMembers = <String>[...existing.memberIds];
          for (final m in members) {
            if (m.isNotEmpty && !mergedMembers.contains(m)) {
              mergedMembers.add(m);
            }
          }
          slots[matchIdx] = _ParticipantSlot(
            key: existing.key,
            teamId: existing.teamId.isNotEmpty ? existing.teamId : tid,
            displayName: existing.displayName.isNotEmpty &&
                    !existing.displayName.startsWith('Squad #') &&
                    !existing.displayName.startsWith('Player #')
                ? existing.displayName
                : (displayName.isNotEmpty ? displayName : existing.displayName),
            memberIds: mergedMembers,
            proofUrl: existing.proofUrl.isNotEmpty ? existing.proofUrl : proofUrl,
          );
          return;
        }

        final String resolvedName = displayName.isNotEmpty
            ? displayName
            : (isSinglePlayer
                ? 'Player #${slots.length + 1}'
                : 'Squad #${slots.length + 1}');
        final String slotKey = !isSinglePlayer && tid.isNotEmpty
            ? 'team_${tid.toLowerCase()}'
            : (uid.isNotEmpty
                ? 'user_${uid.toLowerCase()}'
                : (resolvedName.isNotEmpty
                    ? 'name_${resolvedName.toLowerCase()}'
                    : fallbackKey));

        slots.add(_ParticipantSlot(
          key: slotKey,
          teamId: isSinglePlayer ? '' : tid,
          displayName: resolvedName,
          memberIds: members,
          proofUrl: proofUrl,
        ));
      }

      // Source A: tournament_registrations
      for (int i = 0; i < regRows.length; i++) {
        final r = regRows[i];
        final regId = (r['id'] ?? 'reg_$i').toString().trim();
        final nestedTeam = r['teams'] is Map
            ? Map<String, dynamic>.from(r['teams'] as Map)
            : null;
        final tid = (r['team_id'] ?? nestedTeam?['id'] ?? '').toString().trim();
        final uid =
            (r['leader_id'] ?? r['user_id'] ?? nestedTeam?['leader_id'] ?? '')
                .toString()
                .trim();
        final rawName = (r['team_name'] ??
                nestedTeam?['name'] ??
                r['player_name'] ??
                r['username'] ??
                '')
            .toString()
            .trim();
        final rProof = SupabaseService.extractProofImageUrlFromRow(r);
        if (rProof.isNotEmpty) {
          addProof(
            rProof,
            rawName.isNotEmpty
                ? rawName
                : (tid.isNotEmpty
                    ? (teamsById[tid.toLowerCase()]?['name'] ?? 'Participant')
                        .toString()
                    : (userNamesById[uid.toLowerCase()] ?? 'Participant')),
            (r['proof_status'] ?? 'under_review').toString(),
          );
        }
        upsertParticipantSlot(
          fallbackKey: regId,
          rawTeamId: tid,
          rawUserId: uid,
          rawDisplayName: rawName,
          proofUrl: rProof,
          nestedTeam: nestedTeam,
        );
      }

      // Source B: accepted entry payments in reward_claims (status = 'delivered')
      for (int i = 0; i < acceptedEntryPayRows.length; i++) {
        final row = acceptedEntryPayRows[i];
        final meta = parseEntryPayMeta(row);
        final tid = (meta['team_id'] ?? row['team_id'] ?? '').toString().trim();
        final uid = (meta['user_id'] ?? row['user_id'] ?? '').toString().trim();
        final rawName = isSinglePlayer
            ? (meta['user_name'] ?? row['player_ign'] ?? '').toString().trim()
            : (meta['team_name'] ??
                    row['team_name'] ??
                    meta['user_name'] ??
                    row['player_ign'] ??
                    '')
                .toString()
                .trim();
        upsertParticipantSlot(
          fallbackKey: 'pay_${row['id'] ?? i}',
          rawTeamId: tid,
          rawUserId: uid,
          rawDisplayName: rawName,
        );
      }

      // Source C1: Match proof attached directly on tournament row
      if (tProofUrl.isNotEmpty) {
        final pTeamName = (_tournament['proof_team_name'] ??
                _tournament['winner_team_name'] ??
                'Submitted Team')
            .toString()
            .trim();
        addProof(
          tProofUrl,
          pTeamName,
          (_tournament['proof_status'] ?? 'under_review').toString(),
        );
        final pTeamId = (_tournament['proof_team_id'] ??
                _tournament['winner_team_id'] ??
                '')
            .toString()
            .trim();
        final pUserId = (_tournament['proof_submitted_by'] ??
                _tournament['winner_leader_id'] ??
                '')
            .toString()
            .trim();
        if (pTeamId.isNotEmpty ||
            pUserId.isNotEmpty ||
            (pTeamName.isNotEmpty && pTeamName != 'Submitted Team')) {
          upsertParticipantSlot(
            fallbackKey: 't_proof_0',
            rawTeamId: pTeamId,
            rawUserId: pUserId,
            rawDisplayName: pTeamName == 'Submitted Team' ? '' : pTeamName,
            proofUrl: tProofUrl,
          );
        }
      }

      // Source C2: Backup match proof rows in reward_claims (`tourn_proof_<id>`)
      for (int i = 0; i < backupProofRows.length; i++) {
        final row = backupProofRows[i];
        final st = (row['status'] ?? '').toString().toLowerCase();
        final url = SupabaseService.extractProofImageUrlFromRow(row);
        final label = (row['team_name'] ?? row['player_ign'] ?? '').toString().trim();
        if (url.isNotEmpty) {
          addProof(
            url,
            label.isNotEmpty ? label : 'Submitted Proof',
            st.isEmpty ? 'under_review' : st,
          );
        }
        final tid = (row['team_id'] ?? '').toString().trim();
        final uid = (row['user_id'] ?? '').toString().trim();
        if (tid.isNotEmpty || uid.isNotEmpty || label.isNotEmpty) {
          upsertParticipantSlot(
            fallbackKey: 'proof_${row['id'] ?? i}',
            rawTeamId: tid,
            rawUserId: uid,
            rawDisplayName: label,
            proofUrl: url,
          );
        }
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
            final bool matchName = entry.teamName.isNotEmpty &&
                slot.displayName.toLowerCase() == entry.teamName.toLowerCase();
            if (matchTeam || matchMember || matchName) {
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

  int get _maxConfiguredSlots =>
      TeamService.resolveMaxSlotsForTournament(_tournament);

  /// Actual registered/confirmed participant count loaded for settlement.
  int get _actualRegisteredCount => _participants.length;

  /// Actual collected pool strictly based on registered participants (never inflated to max slots).
  int get _actualCollectedPoolPkr => _actualRegisteredCount * _entryFeePerSlot;

  /// Projected max pool if all configured tournament slots fill up.
  int get _projectedMaxPoolPkr => _maxConfiguredSlots * _entryFeePerSlot;

  TournamentPrizeDistribution get _distribution {
    final parsed = TeamService.parseTournamentPrizeDistribution(_tournament);
    if (parsed != null) return parsed;
    return TournamentPrizeDistribution.smartDefault(
      maxSlots: _maxConfiguredSlots,
      feePerSlot: _entryFeePerSlot,
    );
  }

  /// Dynamic breakdown evaluated at the full configured slot count (used as
  /// reference for configured Top Winner & Fee Refund rank tiers).
  DynamicPoolBreakdown get _projectedBreakdown =>
      _distribution.evaluateForParticipants(
        participantCount: _maxConfiguredSlots,
        entryFeePerSlot: _entryFeePerSlot,
      );

  /// Dynamic breakdown evaluated for actual registered participants (clamped
  /// to >= 1 internally for tier evaluation while pool math uses exact count).
  DynamicPoolBreakdown get _liveBreakdown =>
      _distribution.evaluateForParticipants(
        participantCount: max(1, _actualRegisteredCount),
        entryFeePerSlot: _entryFeePerSlot,
      );

  /// Resolves payout amount & category for a rank, allowing Admin to assign
  /// configured Top Winner ranks or Entry-Fee Refund even when fewer than max
  /// teams joined.
  ({String category, int amountPkr, String label})? _payoutForRank(int rank) {
    final live = _liveBreakdown.payoutForRank(rank);
    if (live != null && live.amountPkr > 0) return live;
    final projected = _projectedBreakdown.payoutForRank(rank);
    if (projected != null && projected.amountPkr > 0) return projected;
    final int refundAmt = _distribution.refundMatchesEntryFee && _entryFeePerSlot > 0
        ? _entryFeePerSlot
        : (_distribution.refundAmountPkr > 0
            ? _distribution.refundAmountPkr
            : _entryFeePerSlot);
    final int refundStart = _distribution.refundStartRank > 0
        ? _distribution.refundStartRank
        : (_distribution.highestTopWinnerRank + 1);
    if (rank >= refundStart && refundAmt > 0) {
      return (
        category: 'fee_refund',
        amountPkr: refundAmt,
        label: 'Entry-Fee Refund',
      );
    }
    return null;
  }

  List<int> _eligibleRankOptions() {
    final Set<int> ranks = {};
    for (final t in _distribution.activeTopWinners) {
      ranks.add(t.rank);
    }
    final projected = _projectedBreakdown;
    for (final t in projected.effectiveTopWinners) {
      ranks.add(t.rank);
    }
    if (projected.refundEnabled && projected.refundSlotsCount > 0) {
      // Include enough refund ranks for all registered participants (at least 1 refund option)
      final int maxRefundDisplay = max(
        projected.refundStartRank,
        min(
          projected.refundEndRank,
          projected.refundStartRank + max(0, _actualRegisteredCount - 1),
        ),
      );
      for (int r = projected.refundStartRank; r <= maxRefundDisplay; r++) {
        ranks.add(r);
      }
    } else if (_entryFeePerSlot > 0) {
      final int fallbackRefundRank = _distribution.refundStartRank > 0
          ? _distribution.refundStartRank
          : (_distribution.highestTopWinnerRank + 1);
      ranks.add(fallbackRefundRank);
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
    final int actualCollectedPool = _actualCollectedPoolPkr;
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
      final payoutInfo = _payoutForRank(rank);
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
    final int commissionPkr = max(0, actualCollectedPool - assignedTotalPkr);

    // Extra warning dialog if assigned payouts exceed actual collected pool
    if (assignedTotalPkr > actualCollectedPool) {
      final bool? proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: ThemeService.card,
          title: const Text(
            'Pool Exceeded Warning',
            style: TextStyle(fontWeight: FontWeight.w900),
          ),
          content: Text(
            'Assigned payouts + refunds (PKR ${TeamService.formatCoinCount(assignedTotalPkr)}) exceed the actual collected pool (PKR ${TeamService.formatCoinCount(actualCollectedPool)}) by PKR ${TeamService.formatCoinCount(assignedTotalPkr - actualCollectedPool)}. Do you still want to settle and unlock these payouts?',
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
        participantCount: _actualRegisteredCount,
        collectedPoolPkr: actualCollectedPool,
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

      // Credit +1 win & +25 Team Leaderboard Points strictly for Team/Squad formats (never for Solo)
      if (!_isSinglePlayer && rank1 != null && rank1.teamId.isNotEmpty) {
        try {
          await TeamService().awardTeamLeaderboardWinPointsOnly(
            tournamentId: _tournamentId,
            teamId: rank1.teamId,
            tournamentTitle: tTitle,
            gameName: tGame,
          );
        } catch (e) {
          debugPrint('[Settlement] Team leaderboard points warning: $e');
        }
      }

      TournamentsScreen.invalidateCache();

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
    final int actualCount = _actualRegisteredCount;
    final int actualCollectedPool = _actualCollectedPoolPkr;
    final int maxSlots = _maxConfiguredSlots;
    final int projectedMaxPool = _projectedMaxPoolPkr;
    final List<int> rankOptions = _eligibleRankOptions();

    int assignedPayoutsTotal = 0;
    int assignedWinnersCount = 0;
    int assignedRefundsCount = 0;
    for (final slot in _participants) {
      final r = _assignedRankByKey[slot.key];
      if (r == null) continue;
      final info = _payoutForRank(r);
      if (info == null) continue;
      assignedPayoutsTotal += info.amountPkr;
      if (info.category == 'top_winner') {
        assignedWinnersCount++;
      } else {
        assignedRefundsCount++;
      }
    }
    final bool assignedExceedsPool =
        assignedPayoutsTotal > 0 && assignedPayoutsTotal > actualCollectedPool;
    final int assignedCommission =
        max(0, actualCollectedPool - assignedPayoutsTotal);

    return Scaffold(
      backgroundColor: ThemeService.bg,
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
                                  'Live Settlement Pool ($actualCount Registered $unitLabel)',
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
                            'Actual Collected Pool ($actualCount × PKR ${TeamService.formatCoinCount(_entryFeePerSlot)})',
                            'PKR ${TeamService.formatCoinCount(actualCollectedPool)}',
                            ThemeService.textPrimary,
                          ),
                          if (maxSlots > actualCount) ...[
                            const SizedBox(height: 4),
                            _summaryRow(
                              'Projected Max Pool ($maxSlots × PKR ${TeamService.formatCoinCount(_entryFeePerSlot)})',
                              'PKR ${TeamService.formatCoinCount(projectedMaxPool)}',
                              ThemeService.textSecondary,
                            ),
                          ],
                          const SizedBox(height: 4),
                          _summaryRow(
                            'Assigned Payouts ($assignedWinnersCount winners, $assignedRefundsCount refunds)',
                            'PKR ${TeamService.formatCoinCount(assignedPayoutsTotal)}',
                            assignedExceedsPool ? warnAccent : greenAccent,
                          ),
                          const SizedBox(height: 4),
                          _summaryRow(
                            'App Commission (Actual)',
                            assignedExceedsPool
                                ? '-PKR ${TeamService.formatCoinCount(assignedPayoutsTotal - actualCollectedPool)}'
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
                                'Warning: Assigned payouts exceed the actual collected pool by PKR ${TeamService.formatCoinCount(assignedPayoutsTotal - actualCollectedPool)}.',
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
    required List<int> rankOptions,
    required Color goldAccent,
    required Color greenAccent,
  }) {
    final int? selectedRank = _assignedRankByKey[slot.key];
    final payoutInfo =
        selectedRank != null ? _payoutForRank(selectedRank) : null;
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
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            slot.displayName,
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w900,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (slot.proofUrl.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: greenAccent.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: greenAccent.withOpacity(0.45),
                              ),
                            ),
                            child: Text(
                              'Proof ✓',
                              style: TextStyle(
                                color: greenAccent,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                      ],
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
                      final info = _payoutForRank(rank);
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
