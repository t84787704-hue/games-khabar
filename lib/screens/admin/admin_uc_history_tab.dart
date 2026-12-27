// ===============================================================================
// ADMIN REWARD CLAIMS HISTORY TAB — Delivered & Rejected Claims from public.reward_claims
// Shows Delivery Proof Screenshot Thumbnail & Full-Screen Preview
// File: lib/screens/admin/admin_uc_history_tab.dart
// ===============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../../services/supabase_service.dart';
import '../../services/team_service.dart';
import '../../services/theme_service.dart';

class AdminUcHistoryTab extends StatefulWidget {
  const AdminUcHistoryTab({super.key});

  @override
  State<AdminUcHistoryTab> createState() => AdminUcHistoryTabState();
}

class AdminUcHistoryTabState extends State<AdminUcHistoryTab> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String _claimCategory = 'weekly'; // 'weekly' or 'tournament'
  late Stream<List<Map<String, dynamic>>> _claimsStream;
  List<Map<String, dynamic>> _lastValidClaims = [];
  final Set<String> _selectedProofKeys = <String>{};
  final Set<String> _deletedHistoryKeys = <String>{};
  bool _isBatchDeletingProofs = false;

  @override
  void initState() {
    super.initState();
    _lastValidClaims = List<Map<String, dynamic>>.from(SupabaseService.cachedRewardClaims);
    _claimsStream = SupabaseService.getRealtimeRewardClaims();
  }

  String _normalizeStatus(dynamic raw) {
    final s = (raw ?? 'pending').toString().trim().toLowerCase();
    if (s.isEmpty || s == 'null' || s.contains('pending') || s == 'processing' || s == 'waiting') {
      return 'pending';
    }
    if (s.contains('deliver') || s == 'approved' || s == 'completed' || s == 'sent') {
      return 'delivered';
    }
    if (s.contains('reject') || s == 'declined' || s == 'cancelled') {
      return 'rejected';
    }
    return s;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _formatGameName(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower == 'pubg_mobile' || lower.contains('pubg') || lower.contains('bgmi')) {
      return 'PUBG Mobile';
    }
    if (lower == 'free_fire' || lower.contains('free fire')) {
      return 'Free Fire';
    }
    return raw.isEmpty ? 'Game' : raw;
  }

  void _showFullScreenProof(String imageUrl, String claimCode, String playerUid) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: ThemeService.card,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.verified_rounded, color: Color(0xFF00FF88), size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Delivery Proof • $claimCode (UID: $playerUid)',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: ThemeService.textPrimary),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            Flexible(
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.0,
                child: Image.network(
                  imageUrl,
                  fit: BoxFit.contain,
                  loadingBuilder: (context, child, progress) {
                    if (progress == null) return child;
                    return const SizedBox(
                      height: 260,
                      child: Center(
                        child: CircularProgressIndicator(color: Color(0xFF00FF88)),
                      ),
                    );
                  },
                  errorBuilder: (_, __, ___) => const SizedBox(
                    height: 220,
                    child: Center(
                      child: Text(
                        'Unable to load proof image',
                        style: TextStyle(color: Colors.white70),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _historyKey(Map<String, dynamic> item) {
    final String id = (item['id'] ?? '').toString().trim();
    final String code = (item['claim_code'] ?? '').toString().trim();
    final String uid = (item['user_id'] ?? '').toString().trim();
    final String wk = (item['week_key'] ?? '').toString().trim();
    return id.isNotEmpty
        ? 'id:$id'
        : (code.isNotEmpty ? 'code:$code' : 'u:$uid|w:$wk');
  }

  Future<void> _confirmAndBatchDeleteProofImages(
    List<Map<String, dynamic>> targetClaims, {
    required String actionLabel,
  }) async {
    if (targetClaims.isEmpty || _isBatchDeletingProofs) return;

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFFFF4655), width: 1.3),
        ),
        title: Row(
          children: [
            const Icon(
              Icons.delete_sweep_rounded,
              color: Color(0xFFFF4655),
              size: 22,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '$actionLabel (${targetClaims.length} Images)?',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontWeight: FontWeight.w900,
                  fontSize: 15.5,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          'Permanently delete ${targetClaims.length} proof image(s) from Supabase Storage in batch? History records will remain intact.',
          style: TextStyle(
            color: ThemeService.textSecondary,
            fontSize: 12.8,
            height: 1.35,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.delete_forever_rounded, size: 16),
            label: Text(
              'Delete ${targetClaims.length} Image(s)',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _isBatchDeletingProofs = true);
    try {
      await SupabaseService.batchDeleteClaimProofImagesOnly(targetClaims);
      if (mounted) {
        setState(() {
          for (final c in targetClaims) {
            _selectedProofKeys.remove(_historyKey(c));
          }
          _lastValidClaims = List<Map<String, dynamic>>.from(
            SupabaseService.cachedRewardClaims,
          );
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '🗑️ Deleted ${targetClaims.length} proof image(s) from Supabase Storage.',
            ),
            backgroundColor: const Color(0xFF00FF88),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isBatchDeletingProofs = false);
      }
    }
  }

  Future<void> _confirmAndDeleteHistoryRequest(
    Map<String, dynamic> item,
  ) async {
    await _confirmAndBatchDeleteHistoryRequests(
      [item],
      actionLabel: 'Delete History Record',
    );
  }

  Future<void> _confirmAndBatchDeleteHistoryRequests(
    List<Map<String, dynamic>> targetClaims, {
    required String actionLabel,
  }) async {
    if (targetClaims.isEmpty || _isBatchDeletingProofs) return;

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFFFF4655), width: 1.3),
        ),
        title: Row(
          children: [
            const Icon(
              Icons.delete_forever_rounded,
              color: Color(0xFFFF4655),
              size: 22,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '$actionLabel (${targetClaims.length} Record(s))?',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontWeight: FontWeight.w900,
                  fontSize: 15.5,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          'Permanently delete ${targetClaims.length} claim history record(s) and remove any attached proof images from Supabase Storage? Permanent tournament claim locks remain intact.',
          style: TextStyle(
            color: ThemeService.textSecondary,
            fontSize: 12.8,
            height: 1.35,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.delete_forever_rounded, size: 16),
            label: Text(
              'Delete ${targetClaims.length} Record(s)',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final Set<String> deletedKeys = targetClaims.map(_historyKey).toSet();
    setState(() {
      _isBatchDeletingProofs = true;
      _deletedHistoryKeys.addAll(deletedKeys);
      _selectedProofKeys.removeAll(deletedKeys);
      _lastValidClaims.removeWhere(
        (c) => deletedKeys.contains(_historyKey(c)),
      );
    });
    try {
      await SupabaseService.batchDeleteRewardClaimRequests(targetClaims);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '🗑️ Deleted ${targetClaims.length} claim history record(s).',
            ),
            backgroundColor: const Color(0xFF00FF88),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isBatchDeletingProofs = false);
      }
    }
  }

  Widget _buildProofBatchActionBar(List<Map<String, dynamic>> historyList) {
    if (historyList.isEmpty) return const SizedBox.shrink();

    final List<Map<String, dynamic>> itemsWithProof = historyList
        .where((item) =>
            (item['proof_image_url'] ?? '').toString().trim().isNotEmpty)
        .toList();
    final Set<String> allKeys = historyList.map(_historyKey).toSet();
    final List<Map<String, dynamic>> selectedItems = historyList
        .where((c) => _selectedProofKeys.contains(_historyKey(c)))
        .toList();
    final bool allSelected =
        allKeys.isNotEmpty && selectedItems.length == allKeys.length;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFF4655).withOpacity(0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: const Color(0xFFFF4655).withOpacity(0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.playlist_remove_rounded,
                size: 16,
                color: Color(0xFFFF4655),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'History Records: ${historyList.length} total (${itemsWithProof.length} with images) • ${selectedItems.length} selected',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 11.5,
                  ),
                ),
              ),
              if (_isBatchDeletingProofs)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Color(0xFFFF4655),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF00FF88),
                  side: const BorderSide(color: Color(0xFF00FF88)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onPressed: _isBatchDeletingProofs
                    ? null
                    : () {
                        setState(() {
                          if (allSelected) {
                            _selectedProofKeys.removeAll(allKeys);
                          } else {
                            _selectedProofKeys.addAll(allKeys);
                          }
                        });
                      },
                icon: Icon(
                  allSelected
                      ? Icons.deselect_rounded
                      : Icons.select_all_rounded,
                  size: 14,
                ),
                label: Text(
                  allSelected
                      ? 'Clear All'
                      : 'Select All (${historyList.length})',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                  ),
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF38BDF8),
                  side: const BorderSide(color: Color(0xFF38BDF8)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onPressed: _isBatchDeletingProofs
                    ? null
                    : () {
                        setState(() {
                          _selectedProofKeys.removeAll(allKeys);
                          for (final c in historyList.take(10)) {
                            _selectedProofKeys.add(_historyKey(c));
                          }
                        });
                      },
                icon: const Icon(Icons.filter_9_plus_rounded, size: 14),
                label: Text(
                  'Select 10 (${historyList.length < 10 ? historyList.length : 10})',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                  ),
                ),
              ),
              if (selectedItems.isNotEmpty)
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFF4655),
                    foregroundColor: Colors.white,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: _isBatchDeletingProofs
                      ? null
                      : () => _confirmAndBatchDeleteHistoryRequests(
                            selectedItems,
                            actionLabel: 'Delete Selected Records',
                          ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 14),
                  label: Text(
                    'Delete Selected (${selectedItems.length})',
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 11,
                    ),
                  ),
                ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFDC2626),
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onPressed: _isBatchDeletingProofs
                    ? null
                    : () => _confirmAndBatchDeleteHistoryRequests(
                          historyList,
                          actionLabel: 'Delete All Listed Records',
                        ),
                icon: const Icon(Icons.delete_sweep_rounded, size: 14),
                label: Text(
                  'Delete All (${historyList.length})',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                  ),
                ),
              ),
              if (itemsWithProof.isNotEmpty)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFFF8A00),
                    side: const BorderSide(color: Color(0xFFFF8A00)),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: _isBatchDeletingProofs
                      ? null
                      : () => _confirmAndBatchDeleteProofImages(
                            itemsWithProof,
                            actionLabel: 'Delete All Proof Images Only',
                          ),
                  icon: const Icon(Icons.hide_image_outlined, size: 14),
                  label: Text(
                    'Clear Images Only (${itemsWithProof.length})',
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 11,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            controller: _searchController,
            onChanged: (val) => setState(() => _searchQuery = val.trim().toLowerCase()),
            style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'Search delivered/rejected claims by Claim Code, UID, or Team...',
              hintStyle: TextStyle(color: ThemeService.textSecondary, fontSize: 12.5),
              prefixIcon: const Icon(Icons.history_rounded, color: Color(0xFF38BDF8), size: 18),
              filled: true,
              fillColor: ThemeService.card,
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: ThemeService.border),
              ),
            ),
          ),
        ),
        Expanded(
          child: StreamBuilder<List<Map<String, dynamic>>>(
            stream: _claimsStream,
            builder: (context, snapshot) {
              if (snapshot.hasData &&
                  (snapshot.data!.isNotEmpty || _lastValidClaims.isEmpty)) {
                _lastValidClaims = List<Map<String, dynamic>>.from(snapshot.data!);
              }

              if (snapshot.connectionState == ConnectionState.waiting &&
                  _lastValidClaims.isEmpty &&
                  !snapshot.hasData) {
                return const Center(child: CircularProgressIndicator(color: Color(0xFF38BDF8)));
              }

              final list = _lastValidClaims.isNotEmpty
                  ? _lastValidClaims
                  : (snapshot.data ?? const <Map<String, dynamic>>[]);
              final allProcessed = list.where((req) {
                if (_deletedHistoryKeys.contains(_historyKey(req)) ||
                    SupabaseService.isRewardClaimDeletedInSession(req)) {
                  return false;
                }
                if (TeamService.isWinProofSubmissionRow(req) ||
                    SupabaseService.isWinProofRecordMap(req) ||
                    TeamService.isUnclaimedRewardClaim(req)) {
                  return false;
                }
                final status = _normalizeStatus(req['status']);
                if (status == 'pending' || status == 'unclaimed') return false;

                if (_searchQuery.isNotEmpty) {
                  final code = (req['claim_code'] ?? '').toString().toLowerCase();
                  final uid = (req['player_uid'] ?? '').toString().toLowerCase();
                  final ign = (req['player_ign'] ?? '').toString().toLowerCase();
                  final team = (req['team_name'] ?? '').toString().toLowerCase();
                  if (!code.contains(_searchQuery) &&
                      !uid.contains(_searchQuery) &&
                      !ign.contains(_searchQuery) &&
                      !team.contains(_searchQuery)) {
                    return false;
                  }
                }
                return true;
              }).toList();

              final weeklyHistory = allProcessed
                  .where((req) =>
                      !TeamService.isTournamentRewardClaimRow(req) &&
                      !TeamService.isMilestoneRewardClaimRow(req) &&
                      !TeamService.isDirectPayoutRequestRow(req))
                  .toList();
              final tournamentHistory = allProcessed
                  .where((req) =>
                      !TeamService.isDirectPayoutRequestRow(req) &&
                      (TeamService.isTournamentRewardClaimRow(req) ||
                          TeamService.isMilestoneRewardClaimRow(req)))
                  .toList();
              final historyList = _claimCategory == 'tournament'
                  ? tournamentHistory
                  : weeklyHistory;

              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: ChoiceChip(
                            selected: _claimCategory == 'weekly',
                            onSelected: (_) {
                              setState(() {
                                _claimCategory = 'weekly';
                                _selectedProofKeys.clear();
                              });
                            },
                            selectedColor: const Color(0xFF38BDF8).withOpacity(0.2),
                            backgroundColor: ThemeService.card,
                            label: Center(
                              child: Text(
                                '👑 Weekly Reward (${weeklyHistory.length})',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: _claimCategory == 'weekly'
                                      ? const Color(0xFF38BDF8)
                                      : ThemeService.textSecondary,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(
                                color: _claimCategory == 'weekly'
                                    ? const Color(0xFF38BDF8)
                                    : ThemeService.border,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ChoiceChip(
                            selected: _claimCategory == 'tournament',
                            onSelected: (_) {
                              setState(() {
                                _claimCategory = 'tournament';
                                _selectedProofKeys.clear();
                              });
                            },
                            selectedColor: const Color(0xFFFFD700).withOpacity(0.2),
                            backgroundColor: ThemeService.card,
                            label: Center(
                              child: Text(
                                '🏆 Tournament Reward (${tournamentHistory.length})',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: _claimCategory == 'tournament'
                                      ? const Color(0xFFFFD700)
                                      : ThemeService.textSecondary,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(
                                color: _claimCategory == 'tournament'
                                    ? const Color(0xFFFFD700)
                                    : ThemeService.border,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (historyList.isEmpty)
                    Expanded(
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.all(18),
                                decoration: BoxDecoration(
                                  color: ThemeService.card,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: ThemeService.border),
                                ),
                                child: Icon(
                                  _claimCategory == 'tournament'
                                      ? Icons.emoji_events_rounded
                                      : Icons.receipt_long_rounded,
                                  color: _claimCategory == 'tournament'
                                      ? const Color(0xFFFFD700)
                                      : const Color(0xFF38BDF8),
                                  size: 40,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Text(
                                _claimCategory == 'tournament'
                                    ? 'No processed tournament reward claims yet'
                                    : 'No processed weekly reward claims yet',
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else ...[
                    _buildProofBatchActionBar(historyList),
                    Expanded(
                      child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: historyList.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final item = historyList[index];
                        final String key = _historyKey(item);
                        final claimCode = (item['claim_code'] ?? '#RW').toString();
                        final gameLabel = _formatGameName((item['game_name'] ?? '').toString());
                        final playerUid = (item['player_uid'] ?? 'N/A').toString();
                        final playerIgn = (item['player_ign'] ?? '').toString();
                        final teamName = (item['team_name'] ?? 'Rank #1 Team').toString();
                        final rewardLabel = (item['reward_label'] ?? '').toString();
                        final shareAmountPkr = (item['share_amount_pkr'] as num?)?.toInt() ?? 375;
                        final weekKey = (item['week_key'] ?? '').toString();
                        final status = (item['status'] ?? 'delivered').toString().toLowerCase();
                        final adminNote = (item['admin_note'] ?? '').toString();
                        final proofUrl = (item['proof_image_url'] ?? '').toString().trim();
                        final bool isProofSelected =
                            _selectedProofKeys.contains(key);

                        final DateTime? deliveredAt =
                            SupabaseService.parseTimestampToLocal(
                          item['delivered_at'] ??
                              item['redeemed_at'] ??
                              item['created_at'] ??
                              item['updated_at'],
                        );
                        final String formattedDate = deliveredAt != null
                            ? DateFormat('dd MMM yyyy • hh:mm a')
                                .format(deliveredAt)
                            : 'Recent';

                        final bool isDelivered = status == 'delivered' || status == 'approved' || status == 'completed';

                        return Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: ThemeService.card,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isProofSelected
                                  ? const Color(0xFFFF4655)
                                  : (isDelivered
                                      ? const Color(0xFF00FF88).withOpacity(0.35)
                                      : const Color(0xFFFF4655).withOpacity(0.35)),
                              width: isProofSelected ? 1.8 : 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 6, right: 8),
                                    child: SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: Checkbox(
                                        value: isProofSelected,
                                        activeColor: const Color(0xFFFF4655),
                                        checkColor: Colors.white,
                                        materialTapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        visualDensity: VisualDensity.compact,
                                        onChanged: (val) {
                                          setState(() {
                                            if (val == true) {
                                              _selectedProofKeys.add(key);
                                            } else {
                                              _selectedProofKeys.remove(key);
                                            }
                                          });
                                        },
                                      ),
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: isDelivered
                                          ? const Color(0xFF00FF88).withOpacity(0.12)
                                          : const Color(0xFFFF4655).withOpacity(0.12),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Icon(
                                      isDelivered ? Icons.check_circle_rounded : Icons.cancel_rounded,
                                      color: isDelivered ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
                                      size: 20,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '$claimCode • $gameLabel ($teamName)',
                                          style: TextStyle(
                                            color: ThemeService.textPrimary,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 13,
                                          ),
                                        ),
                                  const SizedBox(height: 3),
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          'UID: $playerUid${playerIgn.isNotEmpty ? ' ($playerIgn)' : ''} • $shareAmountPkr PKR',
                                          style: const TextStyle(
                                            color: Color(0xFF00FF88),
                                            fontWeight: FontWeight.bold,
                                            fontSize: 11.5,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      InkWell(
                                        onTap: () {
                                          Clipboard.setData(ClipboardData(text: playerUid));
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            SnackBar(
                                              content: Text('UID copied: $playerUid'),
                                              backgroundColor: const Color(0xFF00FF88),
                                              behavior: SnackBarBehavior.floating,
                                            ),
                                          );
                                        },
                                        child: Icon(
                                          Icons.copy_rounded,
                                          size: 14,
                                          color: ThemeService.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (rewardLabel.isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      'Reward: $rewardLabel${weekKey.isNotEmpty ? ' • Week: $weekKey' : ''}',
                                      style: TextStyle(color: ThemeService.textSecondary, fontSize: 11),
                                    ),
                                  ],
                                  if (adminNote.isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      'Note: $adminNote',
                                      style: TextStyle(
                                        color: ThemeService.textSecondary,
                                        fontSize: 11,
                                        fontStyle: FontStyle.italic,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 2),
                                  Text(
                                    formattedDate,
                                    style: TextStyle(color: ThemeService.textSecondary, fontSize: 10.5),
                                  ),
                                ],
                              ),
                            ),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: isDelivered
                                        ? const Color(0xFF00FF88).withOpacity(0.15)
                                        : const Color(0xFFFF4655).withOpacity(0.15),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    status.toUpperCase(),
                                    style: TextStyle(
                                      color: isDelivered ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: const Color(0xFFFF4655),
                                    side: const BorderSide(color: Color(0xFFFF4655)),
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(7),
                                    ),
                                  ),
                                  onPressed: _isBatchDeletingProofs
                                      ? null
                                      : () => _confirmAndDeleteHistoryRequest(item),
                                  icon: const Icon(Icons.delete_forever_rounded, size: 13),
                                  label: const Text(
                                    'Delete',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w900,
                                      fontSize: 10.5,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                        if (proofUrl.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Delivery Proof Screenshot:',
                                style: TextStyle(
                                  color: Color(0xFF00FF88),
                                  fontWeight: FontWeight.w800,
                                  fontSize: 11,
                                ),
                              ),
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: () async {
                                  final confirmed = await showDialog<bool>(
                                    context: context,
                                    builder: (ctx) => AlertDialog(
                                      backgroundColor: ThemeService.card,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(16),
                                        side: const BorderSide(
                                          color: Color(0xFFFF4655),
                                          width: 1.3,
                                        ),
                                      ),
                                      title: Text(
                                        'Delete Proof Image?',
                                        style: TextStyle(
                                          color: ThemeService.textPrimary,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 15.5,
                                        ),
                                      ),
                                      content: Text(
                                        'Remove the proof image for $claimCode from Supabase Storage? The claim history entry will remain.',
                                        style: TextStyle(
                                          color: ThemeService.textSecondary,
                                          fontSize: 12.8,
                                        ),
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.pop(ctx, false),
                                          child: const Text('Cancel'),
                                        ),
                                        ElevatedButton.icon(
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor:
                                                const Color(0xFFFF4655),
                                            foregroundColor: Colors.white,
                                          ),
                                          onPressed: () =>
                                              Navigator.pop(ctx, true),
                                          icon: const Icon(
                                            Icons.delete_outline_rounded,
                                            size: 16,
                                          ),
                                          label: const Text(
                                            'Delete Image',
                                            style: TextStyle(
                                              fontWeight: FontWeight.w900,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (confirmed == true) {
                                    await SupabaseService
                                        .deleteClaimProofImageOnly(item);
                                    if (mounted) {
                                      setState(() {});
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            '🗑️ Proof image for $claimCode deleted from storage.',
                                          ),
                                          backgroundColor:
                                              const Color(0xFF00FF88),
                                          behavior: SnackBarBehavior.floating,
                                        ),
                                      );
                                    }
                                  }
                                },
                                icon: const Icon(
                                  Icons.delete_outline_rounded,
                                  size: 14,
                                  color: Color(0xFFFF4655),
                                ),
                                label: const Text(
                                  'Delete Image',
                                  style: TextStyle(
                                    color: Color(0xFFFF4655),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          GestureDetector(
                            onTap: () => _showFullScreenProof(proofUrl, claimCode, playerUid),
                            child: Container(
                              width: double.infinity,
                              height: 110,
                              decoration: BoxDecoration(
                                color: ThemeService.cardSecondary,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: const Color(0xFF00FF88).withOpacity(0.45)),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(9),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Image.network(
                                      proofUrl,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Center(
                                        child: Text(
                                          'Tap to View Delivery Proof Screenshot',
                                          style: TextStyle(
                                            color: ThemeService.textSecondary,
                                            fontSize: 11.5,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      bottom: 6,
                                      right: 6,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: Colors.black87,
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.zoom_in_rounded, color: Colors.white, size: 12),
                                            SizedBox(width: 4),
                                            Text(
                                              'Delivery Proof',
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 10,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                      },
                    ),
                  ),
                  ],
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
