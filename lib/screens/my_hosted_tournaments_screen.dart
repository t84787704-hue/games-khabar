// ===============================================================================
// MY HOSTED TOURNAMENTS SCREEN — Scoped Tournament Host Management Console
// File: lib/screens/my_hosted_tournaments_screen.dart
//
// Strictly gated by `profiles.role` ('tournament_host' or 'admin'):
// - Loads ONLY rows from `tournaments` where `created_by == currentUser.id`.
// - Allows updating Room ID/Password, viewing squads from `tournament_registrations`,
//   and managing match status for own tournaments only.
// - Preserves one-tap Room ID/Password copy & `proof_history` registration locks.
// - Never exposes Admin Panel controls (no user bans, coin/reward edits,
//   proof approvals in `proof_history`, or global settings).
// ===============================================================================

import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../services/supabase_service.dart';
import '../services/team_service.dart';
import '../services/theme_service.dart';
import '../services/tournament_host_service.dart';
import '../widgets/tournament_create_edit_sheet.dart';
import '../widgets/tournament_host_badge.dart';
import '../widgets/win_proof_standards.dart';
import 'tournament_detail_screen.dart';

class MyHostedTournamentsScreen extends StatefulWidget {
  const MyHostedTournamentsScreen({super.key});

  @override
  State<MyHostedTournamentsScreen> createState() =>
      _MyHostedTournamentsScreenState();
}

class _MyHostedTournamentsScreenState extends State<MyHostedTournamentsScreen> {
  static const List<String> _allowedStatuses = [
    'upcoming',
    'live',
    'completed',
    'cancelled',
  ];

  bool _isLoading = true;
  bool _hasHostAccess = false;
  String _currentRole = TournamentHostService.roleUser;
  String? _errorMessage;
  List<Map<String, dynamic>> _hostedTournaments = [];
  final Set<String> _proofSubmittedIds = {};
  String? _copiedCredentialKey;

  @override
  void initState() {
    super.initState();
    _loadHostedTournaments();
  }

  Future<void> _loadHostedTournaments() async {
    if (mounted) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    final user = SupabaseService.client.auth.currentUser;
    if (user == null || user.id.trim().isEmpty) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasHostAccess = false;
          _currentRole = TournamentHostService.roleUser;
          _hostedTournaments = [];
        });
      }
      return;
    }

    // Always re-check live `profiles.role` from Supabase so revoked roles lock immediately
    final liveRole = await TournamentHostService.instance
        .fetchCurrentUserRole(forceRefresh: true);
    final allowed = TournamentHostService.isHostOrAdminRole(liveRole);

    if (!allowed) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasHostAccess = false;
          _currentRole = liveRole;
          _hostedTournaments = [];
        });
      }
      return;
    }

    try {
      final uid = user.id.trim();
      final res = await SupabaseService.client
          .from('tournaments')
          .select()
          .eq('created_by', uid)
          .order('created_at', ascending: false)
          .timeout(const Duration(seconds: 10));

      final rows = (res as Iterable)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

      final ids = rows
          .map((t) => (t['id'] ?? '').toString().trim())
          .where((id) => id.isNotEmpty)
          .toList();
      final proofMap = await TeamService.fetchProofUrlsByTournamentIds(ids);

      final nextProofIds = <String>{};
      for (final item in rows) {
        final id = (item['id'] ?? '').toString().trim();
        final fetchedUrl = (proofMap[id] ?? '').trim();
        if (fetchedUrl.isNotEmpty &&
            (item['proof_url'] ?? '').toString().trim().isEmpty) {
          item['proof_url'] = fetchedUrl;
        }
        final hasProof = fetchedUrl.isNotEmpty ||
            TeamService.hasTournamentWinProofUploaded(item);
        item['is_proof_submitted'] = hasProof;
        if (hasProof && id.isNotEmpty) {
          nextProofIds.add(id);
        }
      }

      if (mounted) {
        setState(() {
          _hasHostAccess = true;
          _currentRole = liveRole;
          _hostedTournaments = rows;
          _proofSubmittedIds
            ..clear()
            ..addAll(nextProofIds);
          _isLoading = false;
        });
      }
    } catch (e) {
      if (TournamentHostService.isPermissionOrRlsError(e)) {
        await TournamentHostService.instance
            .fetchCurrentUserRole(forceRefresh: true);
      }
      if (mounted) {
        setState(() {
          _hasHostAccess = allowed;
          _currentRole = liveRole;
          _isLoading = false;
          _errorMessage = TournamentHostService.formatRlsOrActionError(
            e,
            fallbackAction: 'load your hosted tournaments',
          );
        });
      }
    }
  }

  Future<void> _copyCredential(String key, String label, String value) async {
    final clean = value.trim();
    if (clean.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: clean));
    HapticFeedback.lightImpact();
    if (!mounted) return;
    setState(() => _copiedCredentialKey = key);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            '$label copied: $clean',
            style: const TextStyle(
              color: Colors.black,
              fontWeight: FontWeight.w800,
            ),
          ),
          backgroundColor: const Color(0xFF00FF88),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted && _copiedCredentialKey == key) {
        setState(() => _copiedCredentialKey = null);
      }
    });
  }

  Future<void> _openCreateTournament() async {
    final saved = await TournamentCreateEditSheet.show(
      context,
      enforceOwnership: true,
    );
    if (saved && mounted) {
      await _loadHostedTournaments();
    }
  }

  Future<void> _openEditTournament(Map<String, dynamic> tournament) async {
    final saved = await TournamentCreateEditSheet.show(
      context,
      existingData: tournament,
      enforceOwnership: true,
    );
    if (saved && mounted) {
      await _loadHostedTournaments();
    }
  }

  Future<void> _openProofReviewModal(Map<String, dynamic> tournament) async {
    final String tId = (tournament['id'] ?? '').toString().trim();
    if (tId.isEmpty) return;

    final String title =
        (tournament['title'] ?? 'Hosted Tournament').toString();
    final String proofUrl = (tournament['proof_url'] ??
            tournament['win_proof_url'] ??
            tournament['proof_image_url'] ??
            '')
        .toString()
        .trim();
    final String teamName = (tournament['proof_team_name'] ??
            tournament['winner_team_name'] ??
            tournament['submitted_by'] ??
            'Participating Team / Player')
        .toString()
        .trim();

    bool isSubmitting = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => AlertDialog(
          backgroundColor: ThemeService.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: ThemeService.border),
          ),
          title: Row(
            children: [
              const Icon(
                Icons.verified_user_rounded,
                color: Color(0xFFFF8A00),
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Review Win Proof',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 15.5,
                  ),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Submitted by: $teamName',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
                if (proofUrl.isNotEmpty)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: InteractiveViewer(
                      maxScale: 3.5,
                      child: CachedNetworkImage(
                        imageUrl: proofUrl,
                        height: 220,
                        width: double.infinity,
                        fit: BoxFit.contain,
                        placeholder: (_, __) => Container(
                          height: 180,
                          color: ThemeService.cardSecondary,
                          child: const Center(
                            child: CircularProgressIndicator(
                              color: Color(0xFF00FF88),
                            ),
                          ),
                        ),
                        errorWidget: (_, __, ___) => Container(
                          height: 140,
                          color: ThemeService.cardSecondary,
                          child: const Center(
                            child: Icon(
                              Icons.broken_image_rounded,
                              color: Color(0xFFFF4655),
                              size: 38,
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: ThemeService.cardSecondary,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: ThemeService.border),
                    ),
                    child: Text(
                      'Proof image URL is unavailable. You may still reject with a reason so the player can re-upload.',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                if (isSubmitting) ...[
                  const SizedBox(height: 12),
                  const Center(
                    child: CircularProgressIndicator(
                      color: Color(0xFF00FF88),
                      strokeWidth: 2.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: isSubmitting ? null : () => Navigator.pop(dialogCtx),
              child: Text(
                'Close',
                style: TextStyle(color: ThemeService.textSecondary),
              ),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFFF4655),
                side: const BorderSide(color: Color(0xFFFF4655)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
              onPressed: isSubmitting
                  ? null
                  : () async {
                      final selectedReason = await WinProofRejectDialog.show(
                        dialogCtx,
                        title: 'Reject Win Proof',
                      );
                      if (selectedReason == null ||
                          selectedReason.trim().isEmpty) {
                        return;
                      }
                      setDialogState(() => isSubmitting = true);
                      final ok = await _submitHostProofReview(
                        tournament: tournament,
                        approve: false,
                        rejectReason: selectedReason,
                      );
                      if (dialogCtx.mounted) {
                        if (ok) {
                          Navigator.pop(dialogCtx);
                        } else {
                          setDialogState(() => isSubmitting = false);
                        }
                      }
                    },
              icon: const Icon(Icons.close_rounded, size: 16),
              label: const Text(
                'Reject',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF00FF88),
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
              onPressed: isSubmitting
                  ? null
                  : () async {
                      setDialogState(() => isSubmitting = true);
                      final ok = await _submitHostProofReview(
                        tournament: tournament,
                        approve: true,
                      );
                      if (dialogCtx.mounted) {
                        if (ok) {
                          Navigator.pop(dialogCtx);
                        } else {
                          setDialogState(() => isSubmitting = false);
                        }
                      }
                    },
              icon: const Icon(Icons.check_rounded, size: 16),
              label: const Text(
                'Approve',
                style: TextStyle(fontWeight: FontWeight.w900),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<bool> _submitHostProofReview({
    required Map<String, dynamic> tournament,
    required bool approve,
    String? rejectReason,
  }) async {
    final String tId = (tournament['id'] ?? '').toString().trim();
    if (tId.isEmpty) return false;

    final String cleanReason = (rejectReason ?? '').trim();
    if (!approve && !WinProofStandards.isValidPresetReason(cleanReason)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Please select a rejection reason before rejecting.'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
      return false;
    }

    // Strict live role + DB `created_by` ownership guard.
    final auth = await TournamentHostService.instance
        .verifyCanReviewTournamentProof(
      tournamentId: tId,
      tournamentCreatedBy: tournament['created_by']?.toString(),
    );
    if (!auth.allowed) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              auth.errorMessage ??
                  'Permission denied: Only an Admin or the assigned Tournament Host can review proofs.',
            ),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
      await _loadHostedTournaments();
      return false;
    }

    try {
      final String proofUrl = (tournament['proof_url'] ??
              tournament['win_proof_url'] ??
              tournament['proof_image_url'] ??
              '')
          .toString()
          .trim();
      String? winningTeamId = (tournament['winner_team_id'] ??
              tournament['proof_team_id'] ??
              tournament['submitted_team_id'])
          ?.toString()
          .trim();
      final String teamName = (tournament['proof_team_name'] ??
              tournament['winner_team_name'] ??
              tournament['submitted_by'] ??
              'Winning Team')
          .toString()
          .trim();
      final String title = (tournament['title'] ?? 'Tournament').toString();

      final Map<String, dynamic> payload = approve
          ? <String, dynamic>{
              'proof_status': 'approved',
              'status': 'completed',
              if (winningTeamId != null && winningTeamId.isNotEmpty)
                'winner_team_id': winningTeamId,
              if (proofUrl.isNotEmpty) 'proof_url': proofUrl,
            }
          : <String, dynamic>{
              'proof_status': 'rejected',
              'status': 'upcoming',
              'rejection_reason': cleanReason,
              'proof_reject_reason': cleanReason,
              'proof_url': null,
            };

      Future<void> runUpdate(Map<String, dynamic> data) async {
        var q = SupabaseService.client.from('tournaments').update(data).eq('id', tId);
        if (auth.enforceCreatedByUid != null) {
          q = q.eq('created_by', auth.enforceCreatedByUid!);
        }
        await q;
      }

      try {
        await runUpdate({
          ...payload,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        });
      } catch (e) {
        if (TournamentHostService.isPermissionOrRlsError(e)) rethrow;
        try {
          await runUpdate(payload);
        } catch (e2) {
          if (TournamentHostService.isPermissionOrRlsError(e2)) rethrow;
          final fallbackPayload = <String, dynamic>{
            'proof_status': approve ? 'approved' : 'rejected',
            'status': approve ? 'completed' : 'upcoming',
            if (!approve) 'rejection_reason': cleanReason,
            if (!approve) 'proof_url': null,
          };
          await runUpdate(fallbackPayload);
        }
      }

      // Sync tournament_registrations proof_status cleanly
      try {
        if (approve && winningTeamId != null && winningTeamId.isNotEmpty) {
          final winUuid = SupabaseService.toUuid(winningTeamId);
          await SupabaseService.client
              .from('tournament_registrations')
              .update({'proof_status': 'approved'})
              .eq('tournament_id', tId)
              .or('team_id.eq.$winningTeamId,team_id.eq.$winUuid');
        } else if (!approve) {
          await SupabaseService.client
              .from('tournament_registrations')
              .update({'proof_status': 'rejected', 'proof_url': null})
              .eq('tournament_id', tId);
        }
      } catch (_) {}

      if (approve && winningTeamId != null && winningTeamId.isNotEmpty) {
        final bool isWeeklyReward =
            TeamService.isWeeklyRewardTournament(tournament);
        final int prizePool = (tournament['prize_pool'] is num)
            ? (tournament['prize_pool'] as num).toInt()
            : int.tryParse(tournament['prize_pool']?.toString() ?? '1500') ??
                1500;
        await TeamService().awardTournamentWinner(
          tournamentId: tId,
          teamId: winningTeamId,
          prizePool: isWeeklyReward ? TeamService.weeklyRewardPoolPkr : prizePool,
          tournamentTitle: title,
        );
      } else if (!approve) {
        if (proofUrl.isNotEmpty) {
          unawaited(
            SupabaseService.deleteProofImageFromStorage(proofUrl)
                .catchError((_) {}),
          );
        }
        try {
          await SupabaseService.client
              .from('reward_claims')
              .delete()
              .eq('week_key', 'tourn_proof_$tId');
        } catch (_) {}
        await TeamService()
            .revokeUnclaimedTournamentRewardsForRejectedProof(tId);
      }

      await SupabaseService.logProofHistory(
        username: teamName.isNotEmpty ? teamName : 'Tournament Player',
        proofType: 'Tournament: $title',
        status: approve ? 'approved' : 'rejected',
        adminName: auth.reviewerLabel,
        proofUrl: proofUrl.isNotEmpty ? proofUrl : null,
        tournamentId: tId,
        rejectionReason: approve ? null : cleanReason,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              approve
                  ? 'Win proof approved! Match marked completed.'
                  : 'Win proof rejected ($cleanReason). Player notified to re-upload.',
            ),
            backgroundColor:
                approve ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
          ),
        );
      }

      await _loadHostedTournaments();
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              TournamentHostService.formatRlsOrActionError(
                e,
                fallbackAction:
                    approve ? 'approve this win proof' : 'reject this win proof',
              ),
            ),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
      return false;
    }
  }

  Future<void> _openRoomCredentialsModal(
    Map<String, dynamic> tournament,
  ) async {
    final uid = SupabaseService.client.auth.currentUser?.id.trim() ?? '';
    final tId = (tournament['id'] ?? '').toString().trim();
    if (uid.isEmpty || tId.isEmpty) return;

    final idController = TextEditingController(
      text: (tournament['room_id'] ?? '').toString(),
    );
    final passController = TextEditingController(
      text: (tournament['room_password'] ?? '').toString(),
    );
    bool isSaving = false;
    String? inlineError;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => AlertDialog(
          backgroundColor: ThemeService.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: Text(
            'Update Room Credentials 🔐',
            style: TextStyle(
              color: ThemeService.textPrimary,
              fontWeight: FontWeight.w900,
              fontSize: 16,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: idController,
                style: TextStyle(color: ThemeService.textPrimary),
                decoration: InputDecoration(
                  labelText: 'Custom Room ID',
                  filled: true,
                  fillColor: ThemeService.cardSecondary,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: passController,
                style: TextStyle(color: ThemeService.textPrimary),
                decoration: InputDecoration(
                  labelText: 'Room Password',
                  filled: true,
                  fillColor: ThemeService.cardSecondary,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              if (inlineError != null) ...[
                const SizedBox(height: 10),
                Text(
                  inlineError!,
                  style: const TextStyle(
                    color: Color(0xFFFF4655),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: isSaving ? null : () => Navigator.pop(ctx),
              child: Text(
                'Cancel',
                style: TextStyle(color: ThemeService.textSecondary),
              ),
            ),
            ElevatedButton(
              onPressed: isSaving
                  ? null
                  : () async {
                      setDialogState(() {
                        isSaving = true;
                        inlineError = null;
                      });
                      try {
                        final liveRole = await TournamentHostService.instance
                            .fetchCurrentUserRole(forceRefresh: true);
                        if (!TournamentHostService.isHostOrAdminRole(liveRole)) {
                          setDialogState(() {
                            isSaving = false;
                            inlineError =
                                'Permission denied: Your Tournament Host role was revoked.';
                          });
                          return;
                        }

                        final updated = await SupabaseService.client
                            .from('tournaments')
                            .update({
                              'room_id': idController.text.trim(),
                              'room_password': passController.text.trim(),
                              'updated_at':
                                  DateTime.now().toUtc().toIso8601String(),
                            })
                            .eq('id', tId)
                            .eq('created_by', uid)
                            .select('id')
                            .maybeSingle();

                        if (updated == null) {
                          throw Exception(
                            '42501 permission denied: tournament not owned by current host',
                          );
                        }

                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Room ID & Password updated! 🔐',
                                style: TextStyle(
                                  color: Colors.black,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              backgroundColor: Color(0xFF00FF88),
                            ),
                          );
                          await _loadHostedTournaments();
                        }
                      } catch (e) {
                        if (TournamentHostService.isPermissionOrRlsError(e)) {
                          await TournamentHostService.instance
                              .fetchCurrentUserRole(forceRefresh: true);
                        }
                        setDialogState(() {
                          isSaving = false;
                          inlineError =
                              TournamentHostService.formatRlsOrActionError(
                            e,
                            fallbackAction: 'update room credentials',
                          );
                        });
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF00FF88),
                foregroundColor: Colors.black,
              ),
              child: Text(
                isSaving ? 'Saving...' : 'Save & Publish',
                style: const TextStyle(fontWeight: FontWeight.w900),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openMatchStatusModal(Map<String, dynamic> tournament) async {
    final uid = SupabaseService.client.auth.currentUser?.id.trim() ?? '';
    final tId = (tournament['id'] ?? '').toString().trim();
    if (uid.isEmpty || tId.isEmpty) return;

    String selectedStatus =
        (tournament['status'] ?? 'upcoming').toString().trim().toLowerCase();
    if (!_allowedStatuses.contains(selectedStatus)) {
      selectedStatus = 'upcoming';
    }
    bool isSaving = false;
    String? inlineError;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final statusMeta = <String, (String, String, Color)>{
            'upcoming': (
              'Upcoming',
              'Open for team registrations before match lock',
              const Color(0xFF38BDF8),
            ),
            'live': (
              'Live',
              'Match is currently underway in the custom room',
              const Color(0xFFFF4655),
            ),
            'completed': (
              'Completed',
              'Match has ended; closes new team registrations',
              const Color(0xFF00FF88),
            ),
            'cancelled': (
              'Cancelled',
              'Cancel match and prevent further registrations',
              const Color(0xFFFF8A00),
            ),
          };

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Manage Match Status',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: isSaving ? null : () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  Text(
                    (tournament['title'] ?? 'Tournament').toString(),
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 12),
                  for (final st in _allowedStatuses) ...[
                    Builder(
                      builder: (_) {
                        final meta = statusMeta[st]!;
                        final isSelected = selectedStatus == st;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? meta.$3.withOpacity(0.14)
                                : ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected ? meta.$3 : ThemeService.border,
                              width: isSelected ? 1.5 : 1,
                            ),
                          ),
                          child: RadioListTile<String>(
                            value: st,
                            groupValue: selectedStatus,
                            activeColor: meta.$3,
                            onChanged: isSaving
                                ? null
                                : (val) {
                                    if (val != null) {
                                      setSheetState(() {
                                        selectedStatus = val;
                                        inlineError = null;
                                      });
                                    }
                                  },
                            title: Text(
                              meta.$1,
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.w800,
                                fontSize: 13.5,
                              ),
                            ),
                            subtitle: Text(
                              meta.$2,
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 11.5,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                  if (inlineError != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      inlineError!,
                      style: const TextStyle(
                        color: Color(0xFFFF4655),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton(
                      onPressed: isSaving
                          ? null
                          : () async {
                              if (!_allowedStatuses.contains(selectedStatus)) {
                                return;
                              }
                              setSheetState(() {
                                isSaving = true;
                                inlineError = null;
                              });
                              try {
                                final liveRole = await TournamentHostService
                                    .instance
                                    .fetchCurrentUserRole(forceRefresh: true);
                                if (!TournamentHostService.isHostOrAdminRole(
                                  liveRole,
                                )) {
                                  setSheetState(() {
                                    isSaving = false;
                                    inlineError =
                                        'Permission denied: Your Tournament Host role was revoked.';
                                  });
                                  return;
                                }

                                final updated = await SupabaseService.client
                                    .from('tournaments')
                                    .update({
                                      'status': selectedStatus,
                                      'updated_at': DateTime.now()
                                          .toUtc()
                                          .toIso8601String(),
                                    })
                                    .eq('id', tId)
                                    .eq('created_by', uid)
                                    .select('id')
                                    .maybeSingle();

                                if (updated == null) {
                                  throw Exception(
                                    '42501 permission denied: tournament not owned by current host',
                                  );
                                }

                                if (ctx.mounted) Navigator.pop(ctx);
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Match status updated to ${selectedStatus.toUpperCase()}',
                                        style: const TextStyle(
                                          color: Colors.black,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      backgroundColor: const Color(0xFF00FF88),
                                    ),
                                  );
                                  await _loadHostedTournaments();
                                }
                              } catch (e) {
                                if (TournamentHostService.isPermissionOrRlsError(
                                  e,
                                )) {
                                  await TournamentHostService.instance
                                      .fetchCurrentUserRole(forceRefresh: true);
                                }
                                setSheetState(() {
                                  isSaving = false;
                                  inlineError = TournamentHostService
                                      .formatRlsOrActionError(
                                    e,
                                    fallbackAction: 'update match status',
                                  );
                                });
                              }
                            },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF00FF88),
                        foregroundColor: Colors.black,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: Text(
                        isSaving ? 'Updating...' : 'Update Status',
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _openRegisteredSquadsSheet(
    Map<String, dynamic> tournament,
  ) async {
    final tId = (tournament['id'] ?? '').toString().trim();
    if (tId.isEmpty) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.62,
          minChildSize: 0.4,
          maxChildSize: 0.9,
          expand: false,
          builder: (_, scrollController) {
            return FutureBuilder<List<Map<String, dynamic>>>(
              future: _fetchRegisteredSquads(tId),
              builder: (context, snapshot) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: ThemeService.border,
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          const Icon(
                            Icons.groups_rounded,
                            color: Color(0xFF38BDF8),
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Registered Squads',
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 17,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.pop(ctx),
                          ),
                        ],
                      ),
                      Text(
                        (tournament['title'] ?? 'Tournament').toString(),
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: snapshot.connectionState ==
                                ConnectionState.waiting
                            ? const Center(
                                child: CircularProgressIndicator(
                                  color: Color(0xFF00FF88),
                                ),
                              )
                            : snapshot.hasError
                                ? Center(
                                    child: Text(
                                      TournamentHostService
                                          .formatRlsOrActionError(
                                        snapshot.error!,
                                        fallbackAction:
                                            'load registered squads',
                                      ),
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Color(0xFFFF4655),
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  )
                                : (snapshot.data == null ||
                                        snapshot.data!.isEmpty)
                                    ? Center(
                                        child: Text(
                                          'No squads have registered yet.',
                                          style: TextStyle(
                                            color: ThemeService.textSecondary,
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      )
                                    : ListView.separated(
                                        controller: scrollController,
                                        itemCount: snapshot.data!.length,
                                        separatorBuilder: (_, __) =>
                                            const SizedBox(height: 8),
                                        itemBuilder: (_, idx) {
                                          final reg = snapshot.data![idx];
                                          final teamMap = reg['teams'] is Map
                                              ? Map<String, dynamic>.from(
                                                  reg['teams'],
                                                )
                                              : null;
                                          final teamName = (teamMap?['name'] ??
                                                  reg['team_name'] ??
                                                  'Squad #${idx + 1}')
                                              .toString()
                                              .trim();
                                          final teamTag =
                                              (teamMap?['tag'] ?? '')
                                                  .toString()
                                                  .trim();
                                          final slotNo =
                                              reg['slot_number'] ?? (idx + 1);
                                          return Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 11,
                                            ),
                                            decoration: BoxDecoration(
                                              color: ThemeService.cardSecondary,
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                color: ThemeService.border,
                                              ),
                                            ),
                                            child: Row(
                                              children: [
                                                Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 8,
                                                    vertical: 4,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: const Color(
                                                      0xFF00FF88,
                                                    ).withOpacity(0.14),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                      6,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    '#$slotNo',
                                                    style: const TextStyle(
                                                      color: Color(0xFF00FF88),
                                                      fontWeight:
                                                          FontWeight.w900,
                                                      fontSize: 11.5,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 10),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                        teamName,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          color: ThemeService
                                                              .textPrimary,
                                                          fontWeight:
                                                              FontWeight.w800,
                                                          fontSize: 13.5,
                                                        ),
                                                      ),
                                                      if (teamTag.isNotEmpty)
                                                        Text(
                                                          'Tag: $teamTag',
                                                          style: TextStyle(
                                                            color: ThemeService
                                                                .textSecondary,
                                                            fontSize: 11,
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                                Text(
                                                  'Slot #$slotNo',
                                                  style: TextStyle(
                                                    color: ThemeService
                                                        .textSecondary,
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          );
                                        },
                                      ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Future<List<Map<String, dynamic>>> _fetchRegisteredSquads(
    String tournamentId,
  ) async {
    dynamic res;
    try {
      res = await SupabaseService.client
          .from('tournament_registrations')
          .select('*, teams(id, name, tag, logo_url, leader_id)')
          .eq('tournament_id', tournamentId)
          .order('slot_number', ascending: true)
          .limit(50)
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      res = await SupabaseService.client
          .from('tournament_registrations')
          .select('*')
          .eq('tournament_id', tournamentId)
          .limit(50)
          .timeout(const Duration(seconds: 8));
    }
    if (res is Iterable) {
      return res
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return const [];
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return Scaffold(
          backgroundColor: ThemeService.bg,
          appBar: AppBar(
            backgroundColor: ThemeService.appBarBg,
            elevation: 0,
            leading: IconButton(
              icon: Icon(
                Icons.arrow_back_ios_new_rounded,
                color: ThemeService.textPrimary,
                size: 20,
              ),
              onPressed: () => Navigator.pop(context),
            ),
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    'My Hosted Tournaments',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontWeight: FontWeight.w900,
                      fontSize: 17,
                    ),
                  ),
                ),
                if (_currentRole == TournamentHostService.roleTournamentHost) ...[
                  const SizedBox(width: 8),
                  const TournamentHostBadge(compact: true),
                ],
              ],
            ),
          ),
          floatingActionButton: _hasHostAccess
              ? FloatingActionButton.extended(
                  onPressed: _openCreateTournament,
                  backgroundColor: const Color(0xFF00FF88),
                  foregroundColor: const Color(0xFF0B0F14),
                  icon: const Icon(Icons.add_rounded, size: 20),
                  label: const Text(
                    'Create Tournament',
                    style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
                  ),
                )
              : null,
          body: _isLoading
              ? const Center(
                  child: CircularProgressIndicator(color: Color(0xFF00FF88)),
                )
              : !_hasHostAccess
                  ? _buildRevokedAccessView()
                  : RefreshIndicator(
                      color: const Color(0xFF00FF88),
                      backgroundColor: ThemeService.card,
                      onRefresh: _loadHostedTournaments,
                      child: _errorMessage != null
                          ? ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.all(24),
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(18),
                                  decoration: BoxDecoration(
                                    color: ThemeService.card,
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: const Color(0xFFFF4655)
                                          .withOpacity(0.45),
                                    ),
                                  ),
                                  child: Column(
                                    children: [
                                      const Icon(
                                        Icons.lock_outline_rounded,
                                        color: Color(0xFFFF4655),
                                        size: 40,
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        _errorMessage!,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          color: ThemeService.textPrimary,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 14),
                                      ElevatedButton.icon(
                                        onPressed: _loadHostedTournaments,
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor:
                                              const Color(0xFF00FF88),
                                          foregroundColor: Colors.black,
                                        ),
                                        icon: const Icon(Icons.refresh_rounded),
                                        label: const Text(
                                          'Retry',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            )
                          : _hostedTournaments.isEmpty
                              ? ListView(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    40,
                                    20,
                                    100,
                                  ),
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(24),
                                      decoration: BoxDecoration(
                                        color: ThemeService.card,
                                        borderRadius: BorderRadius.circular(16),
                                        border: Border.all(
                                          color: ThemeService.border,
                                        ),
                                      ),
                                      child: Column(
                                        children: [
                                          const Icon(
                                            Icons.emoji_events_outlined,
                                            size: 52,
                                            color: Color(0xFFA855F7),
                                          ),
                                          const SizedBox(height: 12),
                                          Text(
                                            'No Hosted Tournaments Yet',
                                            style: TextStyle(
                                              color: ThemeService.textPrimary,
                                              fontSize: 16,
                                              fontWeight: FontWeight.w900,
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            'Tap "+ Create Tournament" below to host your first custom tournament and manage its Room ID, squads, and match status.',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              color: ThemeService.textSecondary,
                                              fontSize: 12.5,
                                              height: 1.4,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                )
                              : ListView.separated(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    12,
                                    16,
                                    96,
                                  ),
                                  itemCount: _hostedTournaments.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 12),
                                  itemBuilder: (_, idx) =>
                                      _buildHostedTournamentCard(
                                    _hostedTournaments[idx],
                                  ),
                                ),
                    ),
        );
      },
    );
  }

  Widget _buildRevokedAccessView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: const Color(0xFFFF4655).withOpacity(0.45),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.shield_outlined,
                color: Color(0xFFFF4655),
                size: 46,
              ),
              const SizedBox(height: 12),
              Text(
                'Tournament Host Access Required',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Your account does not currently have Tournament Host permissions. If your role was updated recently, pull to refresh or go back.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00FF88),
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: const Text(
                    'Go Back',
                    style: TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHostedTournamentCard(Map<String, dynamic> item) {
    final bool isDark = ThemeService.isDarkMode;
    final id = (item['id'] ?? '').toString().trim();
    final title = (item['title'] ?? 'Untitled Tournament').toString();
    final game = (item['game_name'] ?? item['game'] ?? 'Free Fire').toString();
    final format =
        (item['match_format'] ?? item['format'] ?? 'Squad 4v4').toString();
    final mapName = (item['map_name'] ?? 'Bermuda').toString();
    final status =
        (item['status'] ?? 'upcoming').toString().trim().toLowerCase();
    final roomId = (item['room_id'] ?? '').toString().trim();
    final roomPass = (item['room_password'] ?? '').toString().trim();
    final maxSlots = TeamService.resolveMaxSlotsForTournament(
      item,
      formatOverride: format,
    );
    final joinedSlots = int.tryParse(
          (item['current_teams'] ?? item['joined_teams_count'] ?? 0).toString(),
        ) ??
        0;
    final String proofStatus =
        (item['proof_status'] ?? '').toString().trim().toLowerCase();
    final String proofRejectReason = (item['rejection_reason'] ??
            item['proof_reject_reason'] ??
            '')
        .toString()
        .trim();
    final bool isProofApproved =
        proofStatus == 'approved' || proofStatus == 'accepted' || status == 'completed';
    final bool isProofRejected =
        proofStatus == 'rejected' || proofStatus == 'declined';
    final bool hasProofLock = _proofSubmittedIds.contains(id) ||
        TeamService.hasTournamentWinProofUploaded(item);
    final bool canReviewSubmittedProof = hasProofLock && !isProofApproved;

    DateTime? matchTimeLocal;
    if (item['match_time'] != null) {
      matchTimeLocal =
          DateTime.tryParse(item['match_time'].toString())?.toLocal();
    }
    final formattedDate = matchTimeLocal != null
        ? DateFormat('dd MMM yyyy, hh:mm a').format(matchTimeLocal)
        : 'TBA';

    Color statusColor = const Color(0xFF38BDF8);
    String statusLabel = status.toUpperCase();
    if (status == 'completed') {
      statusColor = const Color(0xFF00FF88);
      statusLabel = 'COMPLETED';
    } else if (status == 'live') {
      statusColor = const Color(0xFFFF4655);
      statusLabel = 'LIVE';
    } else if (status == 'cancelled') {
      statusColor = const Color(0xFFFF8A00);
      statusLabel = 'CANCELLED';
    } else {
      statusLabel = 'UPCOMING';
    }

    final String roomCopyKey = 'room_$id';
    final String passCopyKey = 'pass_$id';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: status == 'live'
              ? const Color(0xFFFF4655).withOpacity(0.55)
              : ThemeService.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF00FF88).withOpacity(0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  game,
                  style: TextStyle(
                    color: isDark
                        ? const Color(0xFF00FF88)
                        : const Color(0xFF047857),
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '$format • $mapName',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: statusColor.withOpacity(0.45)),
                ),
                child: Text(
                  statusLabel,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            title,
            style: TextStyle(
              color: ThemeService.textPrimary,
              fontSize: 15.5,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                Icons.schedule_rounded,
                size: 13.5,
                color: ThemeService.textSecondary,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  formattedDate,
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                'Slots: $joinedSlots / $maxSlots',
                style: const TextStyle(
                  color: Color(0xFF38BDF8),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
          if (hasProofLock) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: (isProofApproved
                        ? const Color(0xFF00FF88)
                        : const Color(0xFFFF8A00))
                    .withOpacity(0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: (isProofApproved
                          ? const Color(0xFF00FF88)
                          : const Color(0xFFFF8A00))
                      .withOpacity(0.4),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    isProofApproved
                        ? Icons.verified_rounded
                        : Icons.verified_outlined,
                    size: 14,
                    color: isProofApproved
                        ? const Color(0xFF00FF88)
                        : const Color(0xFFFF8A00),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      isProofApproved
                          ? 'Win proof approved — match completed and registrations are closed.'
                          : 'Win proof submitted — registrations are locked. Tap Review Proof to approve or reject.',
                      style: TextStyle(
                        color: isProofApproved
                            ? const Color(0xFF00B865)
                            : const Color(0xFFFF8A00),
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else if (isProofRejected && proofRejectReason.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFFFF4655).withOpacity(0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: const Color(0xFFFF4655).withOpacity(0.4),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 14,
                    color: Color(0xFFFF4655),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Last proof rejected: $proofRejectReason',
                      style: const TextStyle(
                        color: Color(0xFFFF4655),
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          // Room ID & Password Box with One-Tap Copy
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: ThemeService.cardSecondary,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: ThemeService.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.vpn_key_rounded,
                      size: 15,
                      color: Color(0xFFFF8A00),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        roomId.isNotEmpty
                            ? 'Room Credentials (Tap to Copy)'
                            : 'Room ID & Password not published yet',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () => _openRoomCredentialsModal(item),
                      child: Text(
                        roomId.isNotEmpty ? 'Update Room' : 'Set Room',
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFF00FF88)
                              : const Color(0xFF047857),
                          fontWeight: FontWeight.w900,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
                if (roomId.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _buildCopyChip(
                        label: 'Room ID',
                        value: roomId,
                        isCopied: _copiedCredentialKey == roomCopyKey,
                        onTap: () =>
                            _copyCredential(roomCopyKey, 'Room ID', roomId),
                      ),
                      if (roomPass.isNotEmpty)
                        _buildCopyChip(
                          label: 'Pass',
                          value: roomPass,
                          isCopied: _copiedCredentialKey == passCopyKey,
                          onTap: () =>
                              _copyCredential(passCopyKey, 'Password', roomPass),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (canReviewSubmittedProof)
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(0, 42),
                    backgroundColor: const Color(0xFFFF8A00),
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  icon: const Icon(Icons.fact_check_rounded, size: 16),
                  label: const Text(
                    'Review Proof',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 12,
                    ),
                  ),
                  onPressed: () => _openProofReviewModal(item),
                ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  foregroundColor: const Color(0xFF38BDF8),
                  side: BorderSide(
                    color: const Color(0xFF38BDF8).withOpacity(0.5),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.groups_rounded, size: 16),
                label: Text(
                  'Squads ($joinedSlots)',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
                onPressed: () => _openRegisteredSquadsSheet(item),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  foregroundColor: const Color(0xFFA855F7),
                  side: BorderSide(
                    color: const Color(0xFFA855F7).withOpacity(0.5),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.tune_rounded, size: 16),
                label: const Text(
                  'Status',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
                onPressed: () => _openMatchStatusModal(item),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  foregroundColor: ThemeService.textPrimary,
                  side: BorderSide(color: ThemeService.border),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.edit_rounded, size: 15),
                label: const Text(
                  'Edit',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
                onPressed: () => _openEditTournament(item),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  foregroundColor: const Color(0xFF00FF88),
                  side: BorderSide(
                    color: const Color(0xFF00FF88).withOpacity(0.5),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.open_in_new_rounded, size: 15),
                label: const Text(
                  'View',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => TournamentDetailScreen(
                        tournament: item,
                        isRegistered: false,
                        selectedGameName: game,
                      ),
                    ),
                  ).then((_) => _loadHostedTournaments());
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCopyChip({
    required String label,
    required String value,
    required bool isCopied,
    required VoidCallback onTap,
  }) {
    final accent =
        isCopied ? const Color(0xFF00FF88) : const Color(0xFF38BDF8);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: accent.withOpacity(0.12),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: accent.withOpacity(0.45)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$label: ',
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              value,
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w900,
                fontFamily: 'monospace',
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              isCopied ? Icons.check_rounded : Icons.copy_rounded,
              size: 14,
              color: accent,
            ),
          ],
        ),
      ),
    );
  }
}
