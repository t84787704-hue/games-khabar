// ===============================================================================
// TOURNAMENT DIRECT PAYOUT SERVICE
// File: lib/services/tournament_payout_service.dart
//
// Post-approval direct payout collection & admin queue service:
// - Triggered when an admin approves a winning team's win proof.
// - Creates a `pending_details` payout request for EVERY winning team member
//   with their calculated equal share and sends an in-app notification.
// - Lets each winning member submit EasyPaisa, JazzCash, or Bank/IBAN details
//   with holder name + confirmed account number, preventing duplicate
//   submissions per user per tournament.
// - Supports Admin Payout Requests queue with statuses:
//   `pending_details`, `submitted`, `paid`, `rejected`, plus `reference_note`.
// - Uses `public.tournament_payout_requests` as primary storage with seamless,
//   isolated fallback to `public.reward_claims` (`payout_<tournId>_u_<uid>`) if
//   the dedicated table migration has not been executed yet in Supabase.
// ===============================================================================

import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import '../utils/admin_security.dart';
import 'notification_service.dart';
import 'supabase_service.dart';
import 'tournament_host_service.dart';

class TournamentPayoutRequest {
  final String id;
  final String tournamentId;
  final String tournamentTitle;
  final String gameName;
  final String teamId;
  final String teamName;
  final String userId;
  final String memberName;
  final int totalPrizePoolPkr;
  final int teamMemberCount;
  final int calculatedSharePkr;
  final String? payoutMethod; // 'easypaisa', 'jazzcash', 'bank_iban'
  final String? bankName;
  final String? accountHolderName;
  final String? accountNumber;
  final String status; // 'pending_details', 'submitted', 'paid', 'rejected'
  final String? referenceNote;
  final String? approvedBy;
  final DateTime? approvedAt;
  final DateTime? submittedAt;
  final DateTime? paidAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final bool storedInFallbackTable;
  final String? fallbackClaimCode;
  final String? fallbackWeekKey;

  const TournamentPayoutRequest({
    required this.id,
    required this.tournamentId,
    required this.tournamentTitle,
    required this.gameName,
    required this.teamId,
    required this.teamName,
    required this.userId,
    required this.memberName,
    required this.totalPrizePoolPkr,
    required this.teamMemberCount,
    required this.calculatedSharePkr,
    this.payoutMethod,
    this.bankName,
    this.accountHolderName,
    this.accountNumber,
    required this.status,
    this.referenceNote,
    this.approvedBy,
    this.approvedAt,
    this.submittedAt,
    this.paidAt,
    this.createdAt,
    this.updatedAt,
    this.storedInFallbackTable = false,
    this.fallbackClaimCode,
    this.fallbackWeekKey,
  });

  bool get isPendingDetails => status == 'pending_details';
  bool get isSubmitted => status == 'submitted';
  bool get isPaid => status == 'paid';
  bool get isRejected => status == 'rejected';
  bool get canSubmitDetails => isPendingDetails || isRejected;
  bool get hasSubmittedDetails =>
      (payoutMethod ?? '').trim().isNotEmpty &&
      (accountHolderName ?? '').trim().isNotEmpty &&
      (accountNumber ?? '').trim().isNotEmpty;

  String get displayMethodLabel {
    switch ((payoutMethod ?? '').trim().toLowerCase()) {
      case 'easypaisa':
        return 'EasyPaisa';
      case 'jazzcash':
        return 'JazzCash';
      case 'bank_iban':
        final cleanBank = (bankName ?? '').trim();
        return cleanBank.isNotEmpty ? 'Bank / IBAN ($cleanBank)' : 'Bank / IBAN';
      default:
        return 'Not Submitted Yet';
    }
  }

  String get displayStatusLabel {
    switch (status) {
      case 'pending_details':
        return 'PENDING DETAILS';
      case 'submitted':
        return 'SUBMITTED';
      case 'paid':
        return 'PAID';
      case 'rejected':
        return 'REJECTED';
      default:
        return status.toUpperCase();
    }
  }

  TournamentPayoutRequest copyWith({
    String? id,
    String? memberName,
    String? payoutMethod,
    String? bankName,
    String? accountHolderName,
    String? accountNumber,
    String? status,
    String? referenceNote,
    DateTime? submittedAt,
    DateTime? paidAt,
    DateTime? updatedAt,
  }) {
    return TournamentPayoutRequest(
      id: id ?? this.id,
      tournamentId: tournamentId,
      tournamentTitle: tournamentTitle,
      gameName: gameName,
      teamId: teamId,
      teamName: teamName,
      userId: userId,
      memberName: memberName ?? this.memberName,
      totalPrizePoolPkr: totalPrizePoolPkr,
      teamMemberCount: teamMemberCount,
      calculatedSharePkr: calculatedSharePkr,
      payoutMethod: payoutMethod ?? this.payoutMethod,
      bankName: bankName ?? this.bankName,
      accountHolderName: accountHolderName ?? this.accountHolderName,
      accountNumber: accountNumber ?? this.accountNumber,
      status: status ?? this.status,
      referenceNote: referenceNote ?? this.referenceNote,
      approvedBy: approvedBy,
      approvedAt: approvedAt,
      submittedAt: submittedAt ?? this.submittedAt,
      paidAt: paidAt ?? this.paidAt,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      storedInFallbackTable: storedInFallbackTable,
      fallbackClaimCode: fallbackClaimCode,
      fallbackWeekKey: fallbackWeekKey,
    );
  }
}

class PayoutActionResult {
  final bool success;
  final String? errorMessage;
  final TournamentPayoutRequest? request;

  const PayoutActionResult({
    required this.success,
    this.errorMessage,
    this.request,
  });
}

class TournamentPayoutService {
  static const String tableName = 'tournament_payout_requests';
  static const String fallbackNotePrefix = 'PAYOUT_REQ|';
  static const Set<String> allowedMethods = {
    'easypaisa',
    'jazzcash',
    'bank_iban',
  };
  static const Set<String> allowedStatuses = {
    'pending_details',
    'submitted',
    'paid',
    'rejected',
  };

  static final ValueNotifier<int> revisionNotifier = ValueNotifier<int>(0);
  static final Map<String, List<TournamentPayoutRequest>> _userCache = {};
  static List<TournamentPayoutRequest> _adminCache = const [];
  static bool? _dedicatedTableAvailable;

  static List<TournamentPayoutRequest> get cachedAdminRequests => _adminCache;

  static List<TournamentPayoutRequest> getCachedRequestsForUser(String userId) {
    final key = userId.trim().toLowerCase();
    if (key.isEmpty) return const [];
    return _userCache[key] ?? const [];
  }

  static void invalidateCache([String? userId]) {
    if (userId != null && userId.trim().isNotEmpty) {
      _userCache.remove(userId.trim().toLowerCase());
    } else {
      _userCache.clear();
    }
    revisionNotifier.value = revisionNotifier.value + 1;
  }

  static String normalizeStatus(dynamic raw) {
    final s = (raw ?? 'pending_details').toString().trim().toLowerCase();
    switch (s) {
      case 'pending_details':
      case 'pending':
      case 'unclaimed':
      case 'awaiting_details':
        return 'pending_details';
      case 'submitted':
      case 'processing':
      case 'review':
      case 'under_review':
        return 'submitted';
      case 'paid':
      case 'delivered':
      case 'sent':
      case 'completed':
        return 'paid';
      case 'rejected':
      case 'declined':
      case 'cancelled':
        return 'rejected';
      default:
        return 'pending_details';
    }
  }

  static String normalizeMethod(String raw) {
    final m = raw.trim().toLowerCase();
    if (m == 'easypaisa' || m == 'easy_paisa') return 'easypaisa';
    if (m == 'jazzcash' || m == 'jazz_cash') return 'jazzcash';
    if (m == 'bank_iban' || m == 'bank' || m == 'iban') return 'bank_iban';
    return '';
  }

  static int parsePrizePoolPkr(dynamic rawPrizePool, {int fallback = 0}) {
    if (rawPrizePool is num) {
      return max(0, rawPrizePool.toInt());
    }
    final text = (rawPrizePool ?? '').toString().replaceAll(',', '').trim();
    if (text.isEmpty) return fallback;
    final match = RegExp(r'\d{1,9}').firstMatch(text);
    if (match != null) {
      return max(0, int.tryParse(match.group(0) ?? '') ?? fallback);
    }
    return fallback;
  }

  static String buildFallbackWeekKey(String tournamentId, String userId) {
    final cleanT = SupabaseService.extractTournamentIdFromKey(tournamentId)
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_\-]'), '');
    final uidShort = SupabaseService.toUuid(userId)
        .replaceAll('-', '')
        .toLowerCase();
    final suffix = uidShort.length >= 8 ? uidShort.substring(0, 8) : uidShort;
    return 'payout_${cleanT}_u_$suffix';
  }

  static bool isFallbackPayoutClaimRow(Map<String, dynamic>? row) {
    if (row == null) return false;
    final wk = (row['week_key'] ?? '').toString().trim().toLowerCase();
    final code = (row['claim_code'] ?? '').toString().trim().toUpperCase();
    final note = (row['admin_note'] ?? '').toString().trim();
    return wk.startsWith('payout_') ||
        code.startsWith('#PAY-') ||
        note.startsWith(fallbackNotePrefix);
  }

  static bool _isMissingTableError(Object err) {
    final msg = err.toString().toLowerCase();
    return msg.contains('42p01') ||
        msg.contains('pgrst205') ||
        msg.contains('could not find the table') ||
        msg.contains('relation "public.$tableName" does not exist') ||
        msg.contains('relation "$tableName" does not exist');
  }

  static DateTime? _parseDt(dynamic raw) {
    if (raw == null) return null;
    return DateTime.tryParse(raw.toString().trim());
  }

  static TournamentPayoutRequest _fromPrimaryRow(Map<String, dynamic> row) {
    return TournamentPayoutRequest(
      id: (row['id'] ?? '').toString().trim(),
      tournamentId: (row['tournament_id'] ?? '').toString().trim(),
      tournamentTitle:
          (row['tournament_title'] ?? 'Tournament Victory').toString().trim(),
      gameName: (row['game_name'] ?? 'Free Fire').toString().trim(),
      teamId: (row['team_id'] ?? '').toString().trim(),
      teamName: (row['team_name'] ?? 'Winning Team').toString().trim(),
      userId: (row['user_id'] ?? '').toString().trim(),
      memberName: (row['member_name'] ?? '').toString().trim(),
      totalPrizePoolPkr: (row['total_prize_pool_pkr'] as num?)?.toInt() ?? 0,
      teamMemberCount:
          ((row['team_member_count'] as num?)?.toInt() ?? 1).clamp(1, 20),
      calculatedSharePkr: (row['calculated_share_pkr'] as num?)?.toInt() ?? 0,
      payoutMethod: (row['payout_method'] as String?)?.trim(),
      bankName: (row['bank_name'] as String?)?.trim(),
      accountHolderName: (row['account_holder_name'] as String?)?.trim(),
      accountNumber: (row['account_number'] as String?)?.trim(),
      status: normalizeStatus(row['status']),
      referenceNote: (row['reference_note'] as String?)?.trim(),
      approvedBy: (row['approved_by'] as String?)?.trim(),
      approvedAt: _parseDt(row['approved_at']),
      submittedAt: _parseDt(row['submitted_at']),
      paidAt: _parseDt(row['paid_at']),
      createdAt: _parseDt(row['created_at']),
      updatedAt: _parseDt(row['updated_at']),
      storedInFallbackTable: false,
    );
  }

  static TournamentPayoutRequest? _fromFallbackClaimRow(
    Map<String, dynamic> row,
  ) {
    if (!isFallbackPayoutClaimRow(row)) return null;
    final rawNote = (row['admin_note'] ?? '').toString().trim();
    Map<String, dynamic> meta = {};
    if (rawNote.startsWith(fallbackNotePrefix)) {
      try {
        final decoded = jsonDecode(rawNote.substring(fallbackNotePrefix.length));
        if (decoded is Map) {
          meta = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }

    final wk = (row['week_key'] ?? '').toString().trim();
    String fallbackTournId = (meta['tournament_id'] ?? '').toString().trim();
    if (fallbackTournId.isEmpty && wk.toLowerCase().startsWith('payout_')) {
      final body = wk.substring('payout_'.length);
      fallbackTournId =
          body.contains('_u_') ? body.split('_u_').first.trim() : body;
    }

    final status = normalizeStatus(meta['status'] ?? row['status']);
    final playerUid = (row['player_uid'] ?? '').toString().trim();
    final playerIgn = (row['player_ign'] ?? '').toString().trim();

    return TournamentPayoutRequest(
      id: (row['id'] ?? row['claim_code'] ?? wk).toString().trim(),
      tournamentId: fallbackTournId,
      tournamentTitle:
          (meta['tournament_title'] ?? row['reward_label'] ?? 'Tournament Victory')
              .toString()
              .trim(),
      gameName: (meta['game_name'] ?? row['game_name'] ?? 'Free Fire')
          .toString()
          .trim(),
      teamId: (meta['team_id'] ?? row['team_id'] ?? '').toString().trim(),
      teamName: (meta['team_name'] ?? row['team_name'] ?? 'Winning Team')
          .toString()
          .trim(),
      userId: (meta['user_id'] ?? row['user_id'] ?? '').toString().trim(),
      memberName: (meta['member_name'] ?? '').toString().trim(),
      totalPrizePoolPkr: (meta['total_prize_pool_pkr'] as num?)?.toInt() ??
          ((row['share_amount_pkr'] as num?)?.toInt() ?? 0),
      teamMemberCount:
          ((meta['team_member_count'] as num?)?.toInt() ?? 1).clamp(1, 20),
      calculatedSharePkr: (meta['calculated_share_pkr'] as num?)?.toInt() ??
          ((row['share_amount_pkr'] as num?)?.toInt() ?? 0),
      payoutMethod: (meta['payout_method'] as String?)?.trim(),
      bankName: (meta['bank_name'] as String?)?.trim(),
      accountHolderName: (meta['account_holder_name'] as String?)?.trim() ??
          (playerIgn.isNotEmpty && playerIgn != 'PENDING_DETAILS'
              ? playerIgn
              : null),
      accountNumber: (meta['account_number'] as String?)?.trim() ??
          (playerUid.isNotEmpty && playerUid != 'PENDING_DETAILS'
              ? playerUid
              : null),
      status: status,
      referenceNote: (meta['reference_note'] as String?)?.trim(),
      approvedBy: (meta['approved_by'] as String?)?.trim(),
      approvedAt: _parseDt(meta['approved_at'] ?? row['created_at']),
      submittedAt: _parseDt(meta['submitted_at']),
      paidAt: _parseDt(meta['paid_at'] ?? row['delivered_at']),
      createdAt: _parseDt(row['created_at']),
      updatedAt: _parseDt(meta['updated_at'] ?? row['created_at']),
      storedInFallbackTable: true,
      fallbackClaimCode: (row['claim_code'] ?? '').toString().trim(),
      fallbackWeekKey: wk,
    );
  }

  static Map<String, dynamic> _buildFallbackMetadata({
    required String tournamentId,
    required String tournamentTitle,
    required String gameName,
    required String teamId,
    required String teamName,
    required String userId,
    required String memberName,
    required int totalPrizePoolPkr,
    required int teamMemberCount,
    required int calculatedSharePkr,
    required String status,
    String? payoutMethod,
    String? bankName,
    String? accountHolderName,
    String? accountNumber,
    String? referenceNote,
    String? approvedBy,
    String? approvedAtIso,
    String? submittedAtIso,
    String? paidAtIso,
    required String updatedAtIso,
  }) {
    return {
      'tournament_id': tournamentId,
      'tournament_title': tournamentTitle,
      'game_name': gameName,
      'team_id': teamId,
      'team_name': teamName,
      'user_id': userId,
      'member_name': memberName,
      'total_prize_pool_pkr': totalPrizePoolPkr,
      'team_member_count': teamMemberCount,
      'calculated_share_pkr': calculatedSharePkr,
      'status': status,
      if (payoutMethod != null && payoutMethod.isNotEmpty)
        'payout_method': payoutMethod,
      if (bankName != null && bankName.isNotEmpty) 'bank_name': bankName,
      if (accountHolderName != null && accountHolderName.isNotEmpty)
        'account_holder_name': accountHolderName,
      if (accountNumber != null && accountNumber.isNotEmpty)
        'account_number': accountNumber,
      if (referenceNote != null && referenceNote.isNotEmpty)
        'reference_note': referenceNote,
      if (approvedBy != null && approvedBy.isNotEmpty) 'approved_by': approvedBy,
      if (approvedAtIso != null && approvedAtIso.isNotEmpty)
        'approved_at': approvedAtIso,
      if (submittedAtIso != null && submittedAtIso.isNotEmpty)
        'submitted_at': submittedAtIso,
      if (paidAtIso != null && paidAtIso.isNotEmpty) 'paid_at': paidAtIso,
      'updated_at': updatedAtIso,
    };
  }

  static String _mapStatusToFallbackDbColumn(String normalizedStatus) {
    switch (normalizedStatus) {
      case 'paid':
        return 'delivered';
      case 'rejected':
        return 'rejected';
      case 'submitted':
      case 'pending_details':
      default:
        return 'pending';
    }
  }

  /// Resolves display names for a list of user IDs via parameterized `.inFilter()`.
  static Future<Map<String, String>> _resolveMemberNames(
    List<String> memberIds,
  ) async {
    final Map<String, String> result = {};
    final cleanIds = memberIds.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet().toList();
    if (cleanIds.isEmpty) return result;
    final uuidIds = cleanIds.map((e) => SupabaseService.toUuid(e)).toSet().toList();
    try {
      final rows = await SupabaseService.client
          .from('users')
          .select('id, uid, display_name, username')
          .inFilter('id', {...cleanIds, ...uuidIds}.toList());
      for (final raw in (rows as List)) {
        if (raw is! Map) continue;
        final name = (raw['display_name'] ?? raw['username'] ?? '').toString().trim();
        if (name.isEmpty) continue;
        final id = (raw['id'] ?? '').toString().trim();
        final uid = (raw['uid'] ?? '').toString().trim();
        if (id.isNotEmpty) result[id.toLowerCase()] = name;
        if (uid.isNotEmpty) result[uid.toLowerCase()] = name;
      }
    } catch (_) {}
    return result;
  }

  /// Called immediately when an admin approves a winning team's win proof.
  /// Provisions a `pending_details` payout request row for EVERY member of the
  /// winning team (idempotently without overwriting existing submissions) and
  /// triggers an in-app notification for every member.
  static Future<void> provisionWinningTeamPayouts({
    required String tournamentId,
    required String tournamentTitle,
    required String gameName,
    required String teamId,
    required String teamName,
    required List<String> memberIds,
    required int totalPrizePoolPkr,
    String approvedBy = 'Admin',
  }) async {
    final String cleanTournamentId =
        SupabaseService.extractTournamentIdFromKey(tournamentId).trim();
    final List<String> uniqueMembers = [];
    final Set<String> seenLower = {};
    for (final raw in memberIds) {
      final clean = raw.trim();
      if (clean.isEmpty) continue;
      final uuidLower = SupabaseService.toUuid(clean).toLowerCase();
      if (seenLower.add(uuidLower)) {
        uniqueMembers.add(clean);
      }
    }
    if (cleanTournamentId.isEmpty || uniqueMembers.isEmpty) return;

    final int memberCount = uniqueMembers.length.clamp(1, 20);
    final int safePrizePool = max(0, totalPrizePoolPkr);
    final int sharePkr =
        safePrizePool > 0 ? (safePrizePool / memberCount).floor() : 0;
    final String cleanTitle =
        tournamentTitle.trim().isNotEmpty ? tournamentTitle.trim() : 'Tournament Victory';
    final String cleanTeamName =
        teamName.trim().isNotEmpty ? teamName.trim() : 'Winning Team';
    final String cleanGame =
        gameName.trim().isNotEmpty ? gameName.trim() : 'Free Fire';
    final String nowIso = DateTime.now().toUtc().toIso8601String();
    final Map<String, String> memberNames = await _resolveMemberNames(uniqueMembers);

    for (final rawUid in uniqueMembers) {
      final String memberUuid = SupabaseService.toUuid(rawUid);
      final String displayName = memberNames[rawUid.toLowerCase()] ??
          memberNames[memberUuid.toLowerCase()] ??
          'Team Member';

      String createdRequestId = '';
      bool alreadyNotifiedOrSubmitted = false;

      // 1. Try primary `public.tournament_payout_requests` table
      bool savedInPrimary = false;
      if (_dedicatedTableAvailable != false) {
        try {
          final existing = await SupabaseService.client
              .from(tableName)
              .select('id, status')
              .eq('tournament_id', cleanTournamentId)
              .eq('user_id', memberUuid)
              .maybeSingle();

          _dedicatedTableAvailable = true;
          if (existing != null) {
            createdRequestId = (existing['id'] ?? '').toString().trim();
            alreadyNotifiedOrSubmitted = true;
            savedInPrimary = true;
          } else {
            final inserted = await SupabaseService.client
                .from(tableName)
                .insert({
                  'tournament_id': cleanTournamentId,
                  'tournament_title': cleanTitle,
                  'game_name': cleanGame,
                  'team_id': teamId,
                  'team_name': cleanTeamName,
                  'user_id': memberUuid,
                  'member_name': displayName,
                  'total_prize_pool_pkr': safePrizePool,
                  'team_member_count': memberCount,
                  'calculated_share_pkr': sharePkr,
                  'status': 'pending_details',
                  'approved_by': approvedBy,
                  'approved_at': nowIso,
                  'created_at': nowIso,
                  'updated_at': nowIso,
                })
                .select('id')
                .maybeSingle();
            createdRequestId = (inserted?['id'] ?? '').toString().trim();
            savedInPrimary = true;
          }
        } catch (e) {
          if (_isMissingTableError(e)) {
            _dedicatedTableAvailable = false;
          } else {
            debugPrint('[TournamentPayout] Primary provision warning: $e');
          }
        }
      }

      // 2. Fallback to isolated `payout_<tournId>_u_<uid>` row in `public.reward_claims`
      if (!savedInPrimary) {
        try {
          final String fbWeekKey =
              buildFallbackWeekKey(cleanTournamentId, memberUuid);
          final existingFb = await SupabaseService.client
              .from('reward_claims')
              .select('id, status')
              .eq('user_id', memberUuid)
              .eq('week_key', fbWeekKey)
              .maybeSingle();

          if (existingFb != null) {
            createdRequestId = (existingFb['id'] ?? '').toString().trim();
            alreadyNotifiedOrSubmitted = true;
          } else {
            final int rand = 100000 + Random().nextInt(899999);
            final String claimCode = '#PAY-$rand';
            final meta = _buildFallbackMetadata(
              tournamentId: cleanTournamentId,
              tournamentTitle: cleanTitle,
              gameName: cleanGame,
              teamId: teamId,
              teamName: cleanTeamName,
              userId: memberUuid,
              memberName: displayName,
              totalPrizePoolPkr: safePrizePool,
              teamMemberCount: memberCount,
              calculatedSharePkr: sharePkr,
              status: 'pending_details',
              approvedBy: approvedBy,
              approvedAtIso: nowIso,
              updatedAtIso: nowIso,
            );
            final insertedFb = await SupabaseService.client
                .from('reward_claims')
                .insert({
                  'claim_code': claimCode,
                  'user_id': memberUuid,
                  'team_id': teamId.isNotEmpty
                      ? SupabaseService.toUuid(teamId)
                      : null,
                  'team_name': cleanTeamName,
                  'week_key': fbWeekKey,
                  'game_name': cleanGame.toLowerCase().contains('pubg')
                      ? 'pubg_mobile'
                      : 'free_fire',
                  'player_uid': 'PENDING_DETAILS',
                  'player_ign': displayName,
                  'reward_label': 'Direct Payout: $cleanTitle',
                  'share_amount_pkr': sharePkr,
                  'status': 'pending',
                  'admin_note': '$fallbackNotePrefix${jsonEncode(meta)}',
                  'created_at': nowIso,
                })
                .select('id')
                .maybeSingle();
            createdRequestId = (insertedFb?['id'] ?? claimCode).toString().trim();
          }
        } catch (e) {
          debugPrint('[TournamentPayout] Fallback provision warning: $e');
        }
      }

      // 3. Send in-app notification to each winning team member (once per approval)
      if (!alreadyNotifiedOrSubmitted) {
        try {
          final String shareText = sharePkr > 0
              ? ' Your calculated share is $sharePkr PKR ($safePrizePool PKR ÷ $memberCount).'
              : '';
          await NotificationService().createNotification(
            userId: rawUid,
            title: '💰 Win Proof Approved! Submit Payout Details',
            body:
                'Congratulations! $cleanTeamName\'s victory in "$cleanTitle" has been approved.$shareText Tap here to submit your EasyPaisa, JazzCash, or Bank/IBAN payout details.',
            type: 'tournament_payout_ready',
            additionalData: {
              'tournament_id': cleanTournamentId,
              'tournament_title': cleanTitle,
              'team_id': teamId,
              'team_name': cleanTeamName,
              'game_name': cleanGame,
              'calculated_share_pkr': sharePkr,
              'total_prize_pool_pkr': safePrizePool,
              'team_member_count': memberCount,
              if (createdRequestId.isNotEmpty)
                'payout_request_id': createdRequestId,
            },
          );
        } catch (e) {
          debugPrint('[TournamentPayout] Notification error: $e');
        }
      }
    }

    invalidateCache();
  }

  /// Fetches all direct payout requests belonging to the signed-in user.
  static Future<List<TournamentPayoutRequest>> fetchMyPayoutRequests({
    String? userId,
    bool forceRefresh = false,
  }) async {
    final authUid = SupabaseService.client.auth.currentUser?.id.trim() ?? '';
    final String effectiveUid =
        authUid.isNotEmpty ? authUid : (userId ?? '').trim();
    if (effectiveUid.isEmpty) return const [];

    final String cacheKey = effectiveUid.toLowerCase();
    if (!forceRefresh && _userCache.containsKey(cacheKey)) {
      return _userCache[cacheKey]!;
    }

    final String uuidUid = SupabaseService.toUuid(effectiveUid);
    final List<String> idFilter = {
      effectiveUid,
      if (uuidUid.isNotEmpty) uuidUid,
    }.toList();

    final Map<String, TournamentPayoutRequest> mergedByTournament = {};

    // 1. Primary table query
    if (_dedicatedTableAvailable != false) {
      try {
        final rows = await SupabaseService.client
            .from(tableName)
            .select()
            .inFilter('user_id', idFilter)
            .order('updated_at', ascending: false);
        _dedicatedTableAvailable = true;
        for (final raw in (rows as List)) {
          if (raw is! Map) continue;
          final req = _fromPrimaryRow(Map<String, dynamic>.from(raw));
          final key = req.tournamentId.toLowerCase();
          if (key.isNotEmpty) {
            mergedByTournament[key] = req;
          }
        }
      } catch (e) {
        if (_isMissingTableError(e)) {
          _dedicatedTableAvailable = false;
        } else {
          debugPrint('[TournamentPayout] Fetch user primary warning: $e');
        }
      }
    }

    // 2. Fallback table query (merges any rows stored in reward_claims)
    try {
      final fbRows = await SupabaseService.client
          .from('reward_claims')
          .select()
          .inFilter('user_id', idFilter)
          .ilike('week_key', 'payout_%')
          .order('created_at', ascending: false);
      for (final raw in (fbRows as List)) {
        if (raw is! Map) continue;
        final parsed = _fromFallbackClaimRow(Map<String, dynamic>.from(raw));
        if (parsed == null) continue;
        final key = parsed.tournamentId.toLowerCase();
        if (key.isNotEmpty && !mergedByTournament.containsKey(key)) {
          mergedByTournament[key] = parsed;
        }
      }
    } catch (e) {
      debugPrint('[TournamentPayout] Fetch user fallback warning: $e');
    }

    final list = mergedByTournament.values.toList()
      ..sort((a, b) {
        // Prioritize pending_details & rejected at top so member sees action required immediately
        int rank(String s) {
          switch (s) {
            case 'pending_details':
              return 0;
            case 'rejected':
              return 1;
            case 'submitted':
              return 2;
            case 'paid':
              return 3;
            default:
              return 4;
          }
        }

        final rDiff = rank(a.status).compareTo(rank(b.status));
        if (rDiff != 0) return rDiff;
        final aTime = a.updatedAt ?? a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bTime = b.updatedAt ?? b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        return bTime.compareTo(aTime);
      });

    _userCache[cacheKey] = list;
    return list;
  }

  /// Fetches a single user's payout request for a specific tournament, or creates
  /// a lightweight virtual `pending_details` object if the tournament was already
  /// approved for the user's team before migration.
  static Future<TournamentPayoutRequest?> fetchMyPayoutForTournament({
    required String tournamentId,
    String? fallbackTitle,
    String? fallbackGameName,
    String? fallbackTeamId,
    String? fallbackTeamName,
    int? fallbackPrizePoolPkr,
    int? fallbackMemberCount,
    bool allowProvisionFallback = false,
  }) async {
    final cleanT = SupabaseService.extractTournamentIdFromKey(tournamentId).trim();
    if (cleanT.isEmpty) return null;

    final list = await fetchMyPayoutRequests(forceRefresh: true);
    for (final item in list) {
      if (item.tournamentId.toLowerCase() == cleanT.toLowerCase()) {
        return item;
      }
    }

    if (!allowProvisionFallback) return null;

    final authUser = SupabaseService.client.auth.currentUser;
    if (authUser == null || authUser.id.trim().isEmpty) return null;
    final int safePool = max(0, fallbackPrizePoolPkr ?? 0);
    final int safeMembers = (fallbackMemberCount ?? 1).clamp(1, 20);
    final int share = safePool > 0 ? (safePool / safeMembers).floor() : 0;

    return TournamentPayoutRequest(
      id: '',
      tournamentId: cleanT,
      tournamentTitle:
          (fallbackTitle ?? 'Tournament Victory').trim().isNotEmpty
              ? fallbackTitle!.trim()
              : 'Tournament Victory',
      gameName: (fallbackGameName ?? 'Free Fire').trim().isNotEmpty
          ? fallbackGameName!.trim()
          : 'Free Fire',
      teamId: (fallbackTeamId ?? '').trim(),
      teamName: (fallbackTeamName ?? 'Winning Team').trim().isNotEmpty
          ? fallbackTeamName!.trim()
          : 'Winning Team',
      userId: authUser.id.trim(),
      memberName: '',
      totalPrizePoolPkr: safePool,
      teamMemberCount: safeMembers,
      calculatedSharePkr: share,
      status: 'pending_details',
    );
  }

  /// Validates and normalizes account number based on payout method.
  static String? validateAccountNumber({
    required String method,
    required String accountNumber,
    required String confirmAccountNumber,
  }) {
    final cleanMethod = normalizeMethod(method);
    if (!allowedMethods.contains(cleanMethod)) {
      return 'Select a valid payout method (EasyPaisa, JazzCash, or Bank / IBAN).';
    }

    final normalizedMain =
        accountNumber.trim().replaceAll(RegExp(r'[\s\-]+'), '').toUpperCase();
    final normalizedConfirm = confirmAccountNumber
        .trim()
        .replaceAll(RegExp(r'[\s\-]+'), '')
        .toUpperCase();

    if (normalizedMain.isEmpty) {
      return cleanMethod == 'bank_iban'
          ? 'Enter your Bank Account Number or IBAN.'
          : 'Enter your mobile wallet account number.';
    }

    if (normalizedConfirm.isEmpty) {
      return 'Please confirm your account number.';
    }

    if (normalizedMain != normalizedConfirm) {
      return 'Account numbers do not match. Please double-check and re-enter.';
    }

    if (cleanMethod == 'easypaisa' || cleanMethod == 'jazzcash') {
      // Accept 03XXXXXXXXX (11 digits) or +923XXXXXXXXX / 923XXXXXXXXX
      final digitsOnly = normalizedMain.replaceFirst(RegExp(r'^\+'), '');
      final validPkMobile = RegExp(r'^(03\d{9}|923\d{9})$').hasMatch(digitsOnly);
      if (!validPkMobile) {
        return 'Enter a valid Pakistani mobile number (e.g., 03001234567).';
      }
    } else {
      // Bank Account or IBAN (8–34 alphanumeric characters)
      final validBank = RegExp(r'^[A-Z0-9]{8,34}$').hasMatch(normalizedMain);
      if (!validBank) {
        return 'Enter a valid Bank Account Number or IBAN (8–34 letters/digits).';
      }
    }

    return null;
  }

  /// Submits payout details for the signed-in winning team member.
  /// Enforces authentication, input validation, and strict duplicate prevention
  /// per user per tournament.
  static Future<PayoutActionResult> submitMemberPayoutDetails({
    required TournamentPayoutRequest request,
    required String payoutMethod,
    String? bankName,
    required String accountHolderName,
    required String accountNumber,
    required String confirmAccountNumber,
  }) async {
    final authUser = SupabaseService.client.auth.currentUser;
    if (authUser == null || authUser.id.trim().isEmpty) {
      return const PayoutActionResult(
        success: false,
        errorMessage: 'Please sign in before submitting payout details.',
      );
    }

    final String authUid = authUser.id.trim();
    final String authUuid = SupabaseService.toUuid(authUid);
    final String cleanMethod = normalizeMethod(payoutMethod);
    final String cleanHolder = accountHolderName.trim();
    final String cleanBank = (bankName ?? '').trim();
    final String normalizedAccount =
        accountNumber.trim().replaceAll(RegExp(r'[\s\-]+'), '').toUpperCase();

    if (!allowedMethods.contains(cleanMethod)) {
      return const PayoutActionResult(
        success: false,
        errorMessage: 'Please select EasyPaisa, JazzCash, or Bank / IBAN.',
      );
    }
    if (cleanMethod == 'bank_iban' &&
        (cleanBank.length < 2 || cleanBank.length > 60)) {
      return const PayoutActionResult(
        success: false,
        errorMessage: 'Enter your Bank Name (e.g., HBL, Meezan Bank, UBL).',
      );
    }
    if (cleanHolder.length < 3 ||
        cleanHolder.length > 60 ||
        !RegExp(r"^[a-zA-Z0-9\s\.\-\']+$").hasMatch(cleanHolder)) {
      return const PayoutActionResult(
        success: false,
        errorMessage: 'Enter a valid Account Holder Name (3–60 characters).',
      );
    }
    final accountErr = validateAccountNumber(
      method: cleanMethod,
      accountNumber: accountNumber,
      confirmAccountNumber: confirmAccountNumber,
    );
    if (accountErr != null) {
      return PayoutActionResult(success: false, errorMessage: accountErr);
    }

    final String cleanTournamentId =
        SupabaseService.extractTournamentIdFromKey(request.tournamentId).trim();
    if (cleanTournamentId.isEmpty) {
      return const PayoutActionResult(
        success: false,
        errorMessage: 'Invalid tournament reference.',
      );
    }

    // Re-verify existing backend records to strictly prevent duplicate submissions
    final existingList = await fetchMyPayoutRequests(
      userId: authUid,
      forceRefresh: true,
    );
    TournamentPayoutRequest? existingForTourn;
    for (final item in existingList) {
      if (item.tournamentId.toLowerCase() == cleanTournamentId.toLowerCase()) {
        existingForTourn = item;
        break;
      }
    }

    if (existingForTourn != null &&
        (existingForTourn.isSubmitted || existingForTourn.isPaid)) {
      return PayoutActionResult(
        success: false,
        errorMessage: existingForTourn.isPaid
            ? 'Your payout for this tournament has already been marked Paid.'
            : 'You have already submitted payout details for this tournament. Duplicate submissions are not allowed.',
        request: existingForTourn,
      );
    }

    // If no pre-provisioned row exists yet (e.g., tournament approved prior to update),
    // verify directly against Supabase that the tournament is approved/completed and
    // that the signed-in user belongs to the winning team before allowing submission.
    int? dbVerifiedPool;
    int? dbVerifiedMemberCount;
    if (existingForTourn == null) {
      try {
        final tournRow = await SupabaseService.client
            .from('tournaments')
            .select('id, status, proof_status, winner_team_id, submitted_team_id, prize_pool')
            .eq('id', cleanTournamentId)
            .maybeSingle();
        if (tournRow == null) {
          return const PayoutActionResult(
            success: false,
            errorMessage: 'Tournament record not found or no longer eligible for payout.',
          );
        }
        final tStatus = (tournRow['status'] ?? '').toString().trim().toLowerCase();
        final pStatus = (tournRow['proof_status'] ?? '').toString().trim().toLowerCase();
        final bool isApprovedTourn = pStatus == 'approved' ||
            pStatus == 'accepted' ||
            tStatus == 'completed';
        final String winTeamId =
            (tournRow['winner_team_id'] ?? tournRow['submitted_team_id'] ?? '')
                .toString()
                .trim();
        if (!isApprovedTourn || winTeamId.isEmpty) {
          return const PayoutActionResult(
            success: false,
            errorMessage:
                'Payout submission unlocks only after an admin approves the winning team\'s win proof.',
          );
        }

        // Verify caller is a member or leader of the approved winning team
        bool isWinningMember = false;
        final Set<String> winMemberIds = <String>{};
        try {
          final teamRow = await SupabaseService.client
              .from('teams')
              .select('id, leader_id, members')
              .eq('id', SupabaseService.toUuid(winTeamId))
              .maybeSingle();
          if (teamRow != null) {
            final lId = (teamRow['leader_id'] ?? '').toString().trim();
            if (lId.isNotEmpty) winMemberIds.add(SupabaseService.toUuid(lId).toLowerCase());
            final rawMembers = teamRow['members'];
            if (rawMembers is List) {
              for (final m in rawMembers) {
                final ms = (m ?? '').toString().trim();
                if (ms.isNotEmpty) {
                  winMemberIds.add(SupabaseService.toUuid(ms).toLowerCase());
                }
              }
            }
          }
          final tmRows = await SupabaseService.client
              .from('team_members')
              .select('user_id')
              .eq('team_id', SupabaseService.toUuid(winTeamId));
          for (final r in (tmRows as List)) {
            if (r is! Map) continue;
            final uidStr = (r['user_id'] ?? '').toString().trim();
            if (uidStr.isNotEmpty) {
              winMemberIds.add(SupabaseService.toUuid(uidStr).toLowerCase());
            }
          }
          isWinningMember = winMemberIds.contains(authUuid.toLowerCase()) ||
              winMemberIds.contains(authUid.toLowerCase());
        } catch (_) {}

        if (!isWinningMember) {
          return const PayoutActionResult(
            success: false,
            errorMessage:
                'Permission denied: Only members of the approved winning team can submit payout details.',
          );
        }

        dbVerifiedPool = parsePrizePoolPkr(
          tournRow['prize_pool'],
          fallback: request.totalPrizePoolPkr,
        );
        if (winMemberIds.isNotEmpty) {
          dbVerifiedMemberCount = winMemberIds.length.clamp(1, 20);
        }
      } catch (_) {
        return const PayoutActionResult(
          success: false,
          errorMessage: 'Could not verify winning team eligibility right now.',
        );
      }
    }

    final String nowIso = DateTime.now().toUtc().toIso8601String();
    final Map<String, String> resolvedNames = await _resolveMemberNames([authUid]);
    final String memberDisplayName =
        (existingForTourn?.memberName.isNotEmpty == true
                ? existingForTourn!.memberName
                : null) ??
            resolvedNames[authUid.toLowerCase()] ??
            resolvedNames[authUuid.toLowerCase()] ??
            cleanHolder;

    final int effectivePool = existingForTourn?.totalPrizePoolPkr ??
        dbVerifiedPool ??
        request.totalPrizePoolPkr;
    final int effectiveCount = existingForTourn?.teamMemberCount ??
        dbVerifiedMemberCount ??
        request.teamMemberCount;
    final int effectiveShare = existingForTourn?.calculatedSharePkr ??
        (effectivePool > 0 ? (effectivePool / effectiveCount.clamp(1, 20)).floor() : 0);

    // 1. Primary table write (`public.tournament_payout_requests`)
    if (_dedicatedTableAvailable != false &&
        (existingForTourn == null || !existingForTourn.storedInFallbackTable)) {
      try {
        Map<String, dynamic>? saved;
        if (existingForTourn != null && existingForTourn.id.isNotEmpty) {
          saved = await SupabaseService.client
              .from(tableName)
              .update({
                'member_name': memberDisplayName,
                'payout_method': cleanMethod,
                'bank_name': cleanMethod == 'bank_iban' ? cleanBank : null,
                'account_holder_name': cleanHolder,
                'account_number': normalizedAccount,
                'status': 'submitted',
                'submitted_at': nowIso,
                'updated_at': nowIso,
              })
              .eq('id', existingForTourn.id)
              .eq('user_id', authUuid)
              .select()
              .maybeSingle();
        } else {
          saved = await SupabaseService.client
              .from(tableName)
              .insert({
                'tournament_id': cleanTournamentId,
                'tournament_title': request.tournamentTitle,
                'game_name': request.gameName,
                'team_id': request.teamId,
                'team_name': request.teamName,
                'user_id': authUuid,
                'member_name': memberDisplayName,
                'total_prize_pool_pkr': effectivePool,
                'team_member_count': effectiveCount,
                'calculated_share_pkr': effectiveShare,
                'payout_method': cleanMethod,
                'bank_name': cleanMethod == 'bank_iban' ? cleanBank : null,
                'account_holder_name': cleanHolder,
                'account_number': normalizedAccount,
                'status': 'submitted',
                'submitted_at': nowIso,
                'updated_at': nowIso,
              })
              .select()
              .maybeSingle();
        }

        _dedicatedTableAvailable = true;
        final updatedReq = saved != null
            ? _fromPrimaryRow(saved)
            : (existingForTourn ?? request).copyWith(
                memberName: memberDisplayName,
                payoutMethod: cleanMethod,
                bankName: cleanMethod == 'bank_iban' ? cleanBank : null,
                accountHolderName: cleanHolder,
                accountNumber: normalizedAccount,
                status: 'submitted',
                submittedAt: DateTime.now().toUtc(),
                updatedAt: DateTime.now().toUtc(),
              );
        invalidateCache(authUid);
        return PayoutActionResult(success: true, request: updatedReq);
      } catch (e) {
        if (_isMissingTableError(e)) {
          _dedicatedTableAvailable = false;
        } else if (e.toString().toLowerCase().contains('duplicate') ||
            e.toString().contains('23505')) {
          return const PayoutActionResult(
            success: false,
            errorMessage:
                'You have already submitted payout details for this tournament.',
          );
        } else {
          debugPrint('[TournamentPayout] Primary submit warning: $e');
          return const PayoutActionResult(
            success: false,
            errorMessage:
                'Could not save payout details right now. Please try again.',
          );
        }
      }
    }

    // 2. Fallback table write (`public.reward_claims` with isolated `payout_` key)
    try {
      final String fbWeekKey = existingForTourn?.fallbackWeekKey ??
          buildFallbackWeekKey(cleanTournamentId, authUuid);
      final meta = _buildFallbackMetadata(
        tournamentId: cleanTournamentId,
        tournamentTitle: existingForTourn?.tournamentTitle ?? request.tournamentTitle,
        gameName: existingForTourn?.gameName ?? request.gameName,
        teamId: existingForTourn?.teamId ?? request.teamId,
        teamName: existingForTourn?.teamName ?? request.teamName,
        userId: authUuid,
        memberName: memberDisplayName,
        totalPrizePoolPkr: effectivePool,
        teamMemberCount: effectiveCount,
        calculatedSharePkr: effectiveShare,
        status: 'submitted',
        payoutMethod: cleanMethod,
        bankName: cleanMethod == 'bank_iban' ? cleanBank : null,
        accountHolderName: cleanHolder,
        accountNumber: normalizedAccount,
        referenceNote: existingForTourn?.referenceNote,
        approvedBy: existingForTourn?.approvedBy,
        approvedAtIso: existingForTourn?.approvedAt?.toUtc().toIso8601String(),
        submittedAtIso: nowIso,
        updatedAtIso: nowIso,
      );

      final existingFb = await SupabaseService.client
          .from('reward_claims')
          .select('id, claim_code')
          .eq('user_id', authUuid)
          .eq('week_key', fbWeekKey)
          .maybeSingle();

      Map<String, dynamic>? savedFb;
      if (existingFb != null) {
        savedFb = await SupabaseService.client
            .from('reward_claims')
            .update({
              'player_uid': normalizedAccount,
              'player_ign': cleanHolder,
              'status': 'pending',
              'admin_note': '$fallbackNotePrefix${jsonEncode(meta)}',
            })
            .eq('id', existingFb['id'])
            .eq('user_id', authUuid)
            .select()
            .maybeSingle();
      } else {
        final int rand = 100000 + Random().nextInt(899999);
        savedFb = await SupabaseService.client
            .from('reward_claims')
            .insert({
              'claim_code': '#PAY-$rand',
              'user_id': authUuid,
              'team_id': (request.teamId.isNotEmpty)
                  ? SupabaseService.toUuid(request.teamId)
                  : null,
              'team_name': request.teamName,
              'week_key': fbWeekKey,
              'game_name': request.gameName.toLowerCase().contains('pubg')
                  ? 'pubg_mobile'
                  : 'free_fire',
              'player_uid': normalizedAccount,
              'player_ign': cleanHolder,
              'reward_label': 'Direct Payout: ${request.tournamentTitle}',
              'share_amount_pkr': effectiveShare,
              'status': 'pending',
              'admin_note': '$fallbackNotePrefix${jsonEncode(meta)}',
              'created_at': nowIso,
            })
            .select()
            .maybeSingle();
      }

      final parsed = savedFb != null
          ? _fromFallbackClaimRow(savedFb)
          : (existingForTourn ?? request).copyWith(
              memberName: memberDisplayName,
              payoutMethod: cleanMethod,
              bankName: cleanMethod == 'bank_iban' ? cleanBank : null,
              accountHolderName: cleanHolder,
              accountNumber: normalizedAccount,
              status: 'submitted',
              submittedAt: DateTime.now().toUtc(),
              updatedAt: DateTime.now().toUtc(),
            );
      invalidateCache(authUid);
      return PayoutActionResult(success: true, request: parsed);
    } catch (e) {
      debugPrint('[TournamentPayout] Fallback submit error: $e');
      return const PayoutActionResult(
        success: false,
        errorMessage:
            'Could not save payout details right now. Please try again.',
      );
    }
  }

  /// Admin-only: fetches all payout requests across all tournaments for the
  /// Admin Payout Requests queue.
  static Future<List<TournamentPayoutRequest>> fetchAllPayoutRequestsForAdmin({
    bool forceRefresh = true,
  }) async {
    if (!forceRefresh && _adminCache.isNotEmpty) {
      return _adminCache;
    }

    final Map<String, TournamentPayoutRequest> merged = {};

    // 1. Primary table
    if (_dedicatedTableAvailable != false) {
      try {
        final rows = await SupabaseService.client
            .from(tableName)
            .select()
            .order('updated_at', ascending: false)
            .limit(400);
        _dedicatedTableAvailable = true;
        for (final raw in (rows as List)) {
          if (raw is! Map) continue;
          final req = _fromPrimaryRow(Map<String, dynamic>.from(raw));
          final key =
              '${req.tournamentId.toLowerCase()}|${req.userId.toLowerCase()}';
          merged[key] = req;
        }
      } catch (e) {
        if (_isMissingTableError(e)) {
          _dedicatedTableAvailable = false;
        } else {
          debugPrint('[TournamentPayout] Admin primary load warning: $e');
        }
      }
    }

    // 2. Fallback table (`reward_claims` rows starting with `payout_`)
    try {
      final fbRows = await SupabaseService.client
          .from('reward_claims')
          .select()
          .ilike('week_key', 'payout_%')
          .order('created_at', ascending: false)
          .limit(400);
      for (final raw in (fbRows as List)) {
        if (raw is! Map) continue;
        final req = _fromFallbackClaimRow(Map<String, dynamic>.from(raw));
        if (req == null) continue;
        final key =
            '${req.tournamentId.toLowerCase()}|${req.userId.toLowerCase()}';
        if (!merged.containsKey(key)) {
          merged[key] = req;
        }
      }
    } catch (e) {
      debugPrint('[TournamentPayout] Admin fallback load warning: $e');
    }

    // Backfill missing member names cleanly
    final missingNameUids = merged.values
        .where((r) => r.memberName.trim().isEmpty && r.userId.isNotEmpty)
        .map((r) => r.userId)
        .toList();
    final nameMap = await _resolveMemberNames(missingNameUids);

    final list = merged.values.map((r) {
      if (r.memberName.trim().isEmpty) {
        final resolved = nameMap[r.userId.toLowerCase()];
        if (resolved != null && resolved.isNotEmpty) {
          return r.copyWith(memberName: resolved);
        }
      }
      return r;
    }).toList()
      ..sort((a, b) {
        int rank(String s) {
          switch (s) {
            case 'submitted':
              return 0; // Highest priority for admin payout processing
            case 'pending_details':
              return 1;
            case 'rejected':
              return 2;
            case 'paid':
              return 3;
            default:
              return 4;
          }
        }

        final rDiff = rank(a.status).compareTo(rank(b.status));
        if (rDiff != 0) return rDiff;
        final aTs = a.submittedAt ??
            a.updatedAt ??
            a.createdAt ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final bTs = b.submittedAt ??
            b.updatedAt ??
            b.createdAt ??
            DateTime.fromMillisecondsSinceEpoch(0);
        return bTs.compareTo(aTs);
      });

    _adminCache = list;
    return list;
  }

  /// Admin-only: updates a payout request's status (`pending_details`,
  /// `submitted`, `paid`, `rejected`) and `reference_note` after live admin
  /// authorization verification.
  static Future<PayoutActionResult> adminUpdatePayoutRequest({
    required TournamentPayoutRequest request,
    required String newStatus,
    String? referenceNote,
  }) async {
    // Live server-backed admin verification
    final authCheck = await Future.wait<dynamic>([
      TournamentHostService.instance.fetchCurrentUserRole(forceRefresh: true),
      checkIsAdmin(),
    ]);
    final String role = (authCheck[0] as String?) ?? '';
    final bool isAdminFlag = (authCheck[1] as bool?) ?? false;
    if (!TournamentHostService.isAdminRole(role) && !isAdminFlag) {
      return const PayoutActionResult(
        success: false,
        errorMessage: 'Permission denied: Only admins can update payout requests.',
      );
    }

    final String cleanStatus = normalizeStatus(newStatus);
    if (!allowedStatuses.contains(cleanStatus)) {
      return const PayoutActionResult(
        success: false,
        errorMessage: 'Invalid payout status selected.',
      );
    }

    final String cleanNote = (referenceNote ?? '').trim();
    if (cleanNote.length > 300) {
      return const PayoutActionResult(
        success: false,
        errorMessage: 'Reference note must be 300 characters or fewer.',
      );
    }

    final String nowIso = DateTime.now().toUtc().toIso8601String();
    final bool isPaidTarget = cleanStatus == 'paid';

    try {
      TournamentPayoutRequest updated;

      if (!request.storedInFallbackTable && _dedicatedTableAvailable != false) {
        final Map<String, dynamic> body = {
          'status': cleanStatus,
          'reference_note': cleanNote.isNotEmpty ? cleanNote : null,
          'updated_at': nowIso,
          if (isPaidTarget) 'paid_at': nowIso,
        };
        Map<String, dynamic>? saved;
        if (request.id.isNotEmpty) {
          saved = await SupabaseService.client
              .from(tableName)
              .update(body)
              .eq('id', request.id)
              .select()
              .maybeSingle();
        } else {
          saved = await SupabaseService.client
              .from(tableName)
              .update(body)
              .eq('tournament_id', request.tournamentId)
              .eq('user_id', request.userId)
              .select()
              .maybeSingle();
        }
        updated = saved != null
            ? _fromPrimaryRow(saved)
            : request.copyWith(
                status: cleanStatus,
                referenceNote: cleanNote,
                paidAt: isPaidTarget ? DateTime.now().toUtc() : request.paidAt,
                updatedAt: DateTime.now().toUtc(),
              );
      } else {
        final meta = _buildFallbackMetadata(
          tournamentId: request.tournamentId,
          tournamentTitle: request.tournamentTitle,
          gameName: request.gameName,
          teamId: request.teamId,
          teamName: request.teamName,
          userId: request.userId,
          memberName: request.memberName,
          totalPrizePoolPkr: request.totalPrizePoolPkr,
          teamMemberCount: request.teamMemberCount,
          calculatedSharePkr: request.calculatedSharePkr,
          status: cleanStatus,
          payoutMethod: request.payoutMethod,
          bankName: request.bankName,
          accountHolderName: request.accountHolderName,
          accountNumber: request.accountNumber,
          referenceNote: cleanNote.isNotEmpty ? cleanNote : null,
          approvedBy: request.approvedBy,
          approvedAtIso: request.approvedAt?.toUtc().toIso8601String(),
          submittedAtIso: request.submittedAt?.toUtc().toIso8601String(),
          paidAtIso: isPaidTarget
              ? nowIso
              : request.paidAt?.toUtc().toIso8601String(),
          updatedAtIso: nowIso,
        );

        final Map<String, dynamic> fbBody = {
          'status': _mapStatusToFallbackDbColumn(cleanStatus),
          'admin_note': '$fallbackNotePrefix${jsonEncode(meta)}',
          if (isPaidTarget) 'delivered_at': nowIso,
        };

        if (request.id.isNotEmpty && !request.id.startsWith('#PAY-')) {
          await SupabaseService.client
              .from('reward_claims')
              .update(fbBody)
              .eq('id', request.id);
        } else if ((request.fallbackClaimCode ?? '').isNotEmpty) {
          await SupabaseService.client
              .from('reward_claims')
              .update(fbBody)
              .eq('claim_code', request.fallbackClaimCode!);
        } else if ((request.fallbackWeekKey ?? '').isNotEmpty) {
          await SupabaseService.client
              .from('reward_claims')
              .update(fbBody)
              .eq('user_id', request.userId)
              .eq('week_key', request.fallbackWeekKey!);
        }

        updated = request.copyWith(
          status: cleanStatus,
          referenceNote: cleanNote,
          paidAt: isPaidTarget ? DateTime.now().toUtc() : request.paidAt,
          updatedAt: DateTime.now().toUtc(),
        );
      }

      // Update admin & user caches immediately
      _adminCache = _adminCache
          .map((item) =>
              (item.tournamentId == updated.tournamentId &&
                      item.userId == updated.userId)
                  ? updated
                  : item)
          .toList();
      invalidateCache(request.userId);

      // Notify the player when marked Paid or Rejected
      if (request.userId.isNotEmpty &&
          (cleanStatus == 'paid' || cleanStatus == 'rejected')) {
        try {
          final String noteSuffix =
              cleanNote.isNotEmpty ? ' Ref/Note: $cleanNote' : '';
          await NotificationService().createNotification(
            userId: request.userId,
            title: cleanStatus == 'paid'
                ? '✅ Tournament Payout Sent!'
                : '⚠️ Payout Details Rejected — Action Needed',
            body: cleanStatus == 'paid'
                ? 'Your ${request.calculatedSharePkr > 0 ? "${request.calculatedSharePkr} PKR " : ""}payout for "${request.tournamentTitle}" has been paid via ${request.displayMethodLabel}.$noteSuffix'
                : 'Your payout details for "${request.tournamentTitle}" were rejected.$noteSuffix Tap to re-submit accurate details.',
            type: cleanStatus == 'paid'
                ? 'tournament_payout_paid'
                : 'tournament_payout_rejected',
            additionalData: {
              'tournament_id': request.tournamentId,
              'tournament_title': request.tournamentTitle,
              'team_id': request.teamId,
              'team_name': request.teamName,
              'calculated_share_pkr': request.calculatedSharePkr,
              'status': cleanStatus,
              if (cleanNote.isNotEmpty) 'reference_note': cleanNote,
            },
          );
        } catch (_) {}
      }

      return PayoutActionResult(success: true, request: updated);
    } catch (e) {
      debugPrint('[TournamentPayout] Admin update error: $e');
      return const PayoutActionResult(
        success: false,
        errorMessage: 'Failed to update payout request. Please try again.',
      );
    }
  }
}
