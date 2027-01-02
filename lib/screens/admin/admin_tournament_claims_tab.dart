import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/milestone_rewards_service.dart';
import '../../services/supabase_service.dart';
import '../../services/team_service.dart';
import '../../services/theme_service.dart';
import '../../services/notification_service.dart';
import '../../services/tournament_host_service.dart';
import '../../utils/admin_security.dart';
import '../coin_wallet_screen.dart';

class AdminTournamentClaimsTab extends StatefulWidget {
  const AdminTournamentClaimsTab({super.key});

  @override
  State<AdminTournamentClaimsTab> createState() =>
      _AdminTournamentClaimsTabState();
}

class _AdminTournamentClaimsTabState extends State<AdminTournamentClaimsTab> {
  bool _isLoading = true;
  List<Map<String, dynamic>> _claims = [];
  String _selectedGameTab = 'All Games'; // 'All Games', 'Free Fire', 'PUBG Mobile', 'Other Games'
  String _queueViewMode = 'all'; // 'all', 'milestone_topup', 'tournament_claims'
  String _statusFilter = 'All'; // 'All', 'Pending', 'Approved', 'Sent', 'Rejected'
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();
  final Map<String, bool> _busyClaims = {};
  final Set<String> _selectedProofClaimKeys = <String>{};
  final Set<String> _deletedClaimKeys = <String>{};
  final Map<String, String> _localStatusOverrides = <String, String>{};
  bool _isBatchDeletingProofs = false;
  StreamSubscription<List<Map<String, dynamic>>>? _realtimeClaimsSub;

  SupabaseClient get _client => SupabaseService.client;

  @override
  void initState() {
    super.initState();
    _loadClaims();
    _realtimeClaimsSub = SupabaseService.getRealtimeRewardClaims().listen((rows) {
      if (!mounted) return;
      _mergeRealtimeClaims(rows);
    });
  }

  @override
  void dispose() {
    _realtimeClaimsSub?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  static String _classifyGameCategory(
    String rawGameName, [
    String rawRewardLabel = '',
  ]) {
    final String normalized = rawGameName
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[_\-\s]+'), ' ');
    final String compact = normalized.replaceAll(' ', '');
    final String labelLower = rawRewardLabel.trim().toLowerCase();
    if (normalized.contains('free fire') ||
        compact.contains('freefire') ||
        normalized == 'ff' ||
        compact == 'ff' ||
        normalized.contains('garena')) {
      return 'Free Fire';
    }
    if (normalized.contains('pubg') ||
        normalized.contains('bgmi') ||
        compact.contains('pubg') ||
        compact.contains('bgmi') ||
        normalized.contains('battlegrounds')) {
      return 'PUBG Mobile';
    }
    if (labelLower.contains('diamond')) {
      return 'Free Fire';
    }
    if (RegExp(r'\buc\b').hasMatch(labelLower)) {
      return 'PUBG Mobile';
    }
    return 'Other Games';
  }

  static String _formatDisplayGameName(
    String rawGameName, [
    String rawRewardLabel = '',
  ]) {
    final String cat = _classifyGameCategory(rawGameName, rawRewardLabel);
    if (cat == 'Free Fire' || cat == 'PUBG Mobile') return cat;
    final String trimmed = rawGameName.trim();
    return trimmed.isEmpty ? 'Free Fire' : trimmed;
  }

  static String _normalizeClaimStatus(dynamic rawStatus) {
    final String s = (rawStatus ?? 'pending').toString().trim().toLowerCase();
    if (s == 'delivered' || s == 'completed' || s == 'sent') {
      return 'sent';
    }
    if (s == 'approved' || s == 'verified') {
      return 'approved';
    }
    if (s == 'rejected' ||
        s == 'declined' ||
        s == 'cancelled' ||
        s.contains('reject')) {
      return 'rejected';
    }
    if (s == 'unclaimed') return 'unclaimed';
    return 'pending';
  }

  bool _isSubmittedOrRejectedClaim(Map<String, dynamic>? claim) {
    if (claim == null ||
        TeamService.isWinProofSubmissionRow(claim) ||
        SupabaseService.isWinProofRecordMap(claim) ||
        TeamService.isDirectPayoutRequestRow(claim) ||
        (!TeamService.isMilestoneRewardClaimRow(claim) &&
            !TeamService.isTournamentRewardClaimRow(claim))) {
      return false;
    }
    if (SupabaseService.isRewardClaimDeletedInSession(claim)) {
      return false;
    }
    final String selKey = _claimSelectionKey(claim);
    if (_deletedClaimKeys.contains(selKey)) {
      return false;
    }
    final String pUid =
        (claim['player_uid'] ?? '').toString().trim().toUpperCase();
    if (pUid.isEmpty ||
        pUid == 'UNCLAIMED' ||
        pUid == 'WIN_PROOF' ||
        pUid == 'DELETED' ||
        pUid == 'DELETED_BY_ADMIN') {
      return false;
    }
    final String status = _normalizeClaimStatus(
      _localStatusOverrides[selKey] ?? claim['status'],
    );
    return status == 'pending' ||
        status == 'approved' ||
        status == 'sent' ||
        status == 'rejected';
  }

  static String _resolveProofImageUrl(Map<String, dynamic> row) {
    return SupabaseService.extractProofImageUrlFromRow(row);
  }

  String _resolveUserWinProofForClaim(Map<String, dynamic> claim) {
    final String wk = (claim['week_key'] ?? '').toString().trim();
    if (!wk.toLowerCase().startsWith('tourn_')) return '';
    final String baseWk = TeamService.normalizeBaseTournamentWeekKey(wk);
    final String tid = baseWk
        .replaceFirst(RegExp(r'^tourn_', caseSensitive: false), '')
        .split('_w')
        .first
        .trim();
    if (tid.isNotEmpty) {
      final String targetProofWk = 'tourn_proof_$tid'.toLowerCase();
      for (final c in SupabaseService.cachedRewardClaims) {
        if ((c['week_key'] ?? '').toString().trim().toLowerCase() ==
            targetProofWk) {
          final u = SupabaseService.extractProofImageUrlFromRow(c);
          if (u.isNotEmpty) return u;
        }
      }
      for (final t in SupabaseService.cachedTournaments) {
        if ((t['id'] ?? '').toString().trim().toLowerCase() ==
            tid.toLowerCase()) {
          final u = SupabaseService.extractProofImageUrlFromRow(t);
          if (u.isNotEmpty) return u;
        }
      }
    }
    return '';
  }

  bool _isWeeklyRewardTournamentClaim(Map<String, dynamic> claim) {
    final String wk = (claim['week_key'] ?? '').toString().trim().toLowerCase();
    if (wk.startsWith('tourn_')) {
      final bool? cachedFlag = TeamService.isCachedTournamentWeeklyReward(wk);
      if (cachedFlag != null) return cachedFlag;
      return true;
    }
    if (claim['is_weekly_reward'] == true) return true;
    final String rawType =
        (claim['tournament_type'] ?? '').toString().trim().toLowerCase();
    if (rawType.contains('weekly') || rawType.contains('reward')) {
      return true;
    }
    return false;
  }

  String _resolveTournamentTitleForClaim(Map<String, dynamic> claim) {
    final String directTitle =
        (claim['tournament_title'] ?? '').toString().trim();
    if (directTitle.isNotEmpty) return directTitle;
    final String wk = (claim['week_key'] ?? '').toString().trim();
    if (wk.toLowerCase().startsWith('tourn_')) {
      final String tid =
          SupabaseService.extractTournamentIdFromKey(wk).trim().toLowerCase();
      if (tid.isNotEmpty) {
        for (final t in SupabaseService.cachedTournaments) {
          if ((t['id'] ?? '').toString().trim().toLowerCase() == tid) {
            final String title = (t['title'] ?? '').toString().trim();
            if (title.isNotEmpty) return title;
          }
        }
      }
    }
    return '';
  }

  Future<void> _confirmAndDeleteClaimProofImage(
    Map<String, dynamic> claim,
  ) async {
    final String claimCode = (claim['claim_code'] ?? '#RW').toString().trim();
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
              Icons.hide_image_rounded,
              color: Color(0xFFFF4655),
              size: 22,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Delete Proof Image?',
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
          'Permanently delete the proof image for claim $claimCode from Supabase Storage? This frees storage space while keeping the claim record.',
          style: TextStyle(
            color: ThemeService.textSecondary,
            fontSize: 12.8,
            height: 1.35,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.delete_outline_rounded, size: 16),
            label: const Text(
              'Delete Image',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await SupabaseService.deleteClaimProofImageOnly(claim);
    _selectedProofClaimKeys.remove(_claimSelectionKey(claim));
    await _loadClaims();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '🗑️ Proof image for $claimCode removed from Supabase Storage.',
          ),
          backgroundColor: const Color(0xFF10B981),
        ),
      );
    }
  }

  String _claimSelectionKey(Map<String, dynamic> c) {
    final String id = (c['id'] ?? '').toString().trim();
    final String code = (c['claim_code'] ?? '').toString().trim();
    final String uid = (c['user_id'] ?? '').toString().trim();
    final String wk = (c['week_key'] ?? '').toString().trim();
    return id.isNotEmpty
        ? 'id:$id'
        : (code.isNotEmpty ? 'code:$code' : 'u:$uid|w:$wk');
  }

  bool _hasProofImageForClaim(Map<String, dynamic> claim) {
    return _resolveProofImageUrl(claim).isNotEmpty;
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
          'Permanently delete ${targetClaims.length} proof image(s) from Supabase Storage in batch? Claim records will remain intact while freeing storage space.',
          style: TextStyle(
            color: ThemeService.textSecondary,
            fontSize: 12.8,
            height: 1.35,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontWeight: FontWeight.bold,
              ),
            ),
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

      for (final c in targetClaims) {
        _selectedProofClaimKeys.remove(_claimSelectionKey(c));
      }
      await _loadClaims();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '🗑️ Deleted ${targetClaims.length} proof image(s) from Supabase Storage.',
            ),
            backgroundColor: const Color(0xFF10B981),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isBatchDeletingProofs = false);
      }
    }
  }

  Future<void> _confirmAndDeleteClaimRequest(
    Map<String, dynamic> claim,
  ) async {
    await _confirmAndBatchDeleteClaimRequests(
      [claim],
      actionLabel: 'Delete Claim Request',
    );
  }

  Future<void> _confirmAndBatchDeleteClaimRequests(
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
                '$actionLabel (${targetClaims.length} Request(s))?',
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
          'Permanently delete ${targetClaims.length} claim request(s) and remove any attached proof images from Supabase Storage? Permanent tournament claim locks remain intact so claimed rewards cannot be re-claimed.',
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
              'Delete ${targetClaims.length} Request(s)',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final Set<String> deletedSelectionKeys =
        targetClaims.map(_claimSelectionKey).toSet();
    setState(() {
      _isBatchDeletingProofs = true;
      _deletedClaimKeys.addAll(deletedSelectionKeys);
      _selectedProofClaimKeys.removeAll(deletedSelectionKeys);
      _claims.removeWhere(
        (c) =>
            deletedSelectionKeys.contains(_claimSelectionKey(c)) ||
            SupabaseService.isRewardClaimDeletedInSession(c),
      );
    });
    try {
      await SupabaseService.batchDeleteRewardClaimRequests(targetClaims);
      if (mounted) {
        setState(() {
          _claims.removeWhere(
            (c) =>
                deletedSelectionKeys.contains(_claimSelectionKey(c)) ||
                SupabaseService.isRewardClaimDeletedInSession(c),
          );
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '🗑️ Deleted ${targetClaims.length} claim request(s) (permanent tournament claim locks preserved).',
            ),
            backgroundColor: const Color(0xFF10B981),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isBatchDeletingProofs = false);
      }
    }
  }

  Widget _buildProofBatchActionBar(List<Map<String, dynamic>> filtered) {
    if (filtered.isEmpty) return const SizedBox.shrink();

    final List<Map<String, dynamic>> itemsWithProof =
        filtered.where(_hasProofImageForClaim).toList();
    final Set<String> allKeys = filtered.map(_claimSelectionKey).toSet();
    final List<Map<String, dynamic>> selectedItems = filtered
        .where((c) => _selectedProofClaimKeys.contains(_claimSelectionKey(c)))
        .toList();
    final bool allSelected =
        allKeys.isNotEmpty && selectedItems.length == allKeys.length;

    return Container(
      margin: const EdgeInsets.only(top: 8),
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
                  'Claim Requests: ${filtered.length} total (${itemsWithProof.length} with images) • ${selectedItems.length} selected',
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
                            _selectedProofClaimKeys.removeAll(allKeys);
                          } else {
                            _selectedProofClaimKeys.addAll(allKeys);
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
                      : 'Select All (${filtered.length})',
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
                          _selectedProofClaimKeys.removeAll(allKeys);
                          for (final c in filtered.take(10)) {
                            _selectedProofClaimKeys.add(_claimSelectionKey(c));
                          }
                        });
                      },
                icon: const Icon(Icons.filter_9_plus_rounded, size: 14),
                label: Text(
                  'Select 10 (${filtered.length < 10 ? filtered.length : 10})',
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
                      : () => _confirmAndBatchDeleteClaimRequests(
                            selectedItems,
                            actionLabel: 'Delete Selected Requests',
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
                    : () => _confirmAndBatchDeleteClaimRequests(
                          filtered,
                          actionLabel: 'Delete All Listed Requests',
                        ),
                icon: const Icon(Icons.delete_sweep_rounded, size: 14),
                label: Text(
                  'Delete All (${filtered.length})',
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

  void _mergeRealtimeClaims(List<Map<String, dynamic>> incomingRows) {
    final Map<String, Map<String, dynamic>> merged = {};
    void addClaim(Map<String, dynamic> rawClaim) {
      if (!_isSubmittedOrRejectedClaim(rawClaim)) {
        return;
      }
      final String selKey = _claimSelectionKey(rawClaim);
      final String overrideStatus = _localStatusOverrides[selKey] ?? '';
      final Map<String, dynamic> c = overrideStatus.isNotEmpty
          ? <String, dynamic>{...rawClaim, 'status': overrideStatus}
          : rawClaim;
      final String id = (c['id'] ?? '').toString().trim();
      final String code = (c['claim_code'] ?? '').toString().trim();
      final String uid = (c['user_id'] ?? '').toString().trim();
      final String wk = (c['week_key'] ?? '').toString().trim();
      final String baseWk = TeamService.normalizeBaseTournamentWeekKey(wk);
      final String gm = _classifyGameCategory(
        (c['game_name'] ?? '').toString(),
        (c['reward_label'] ?? '').toString(),
      ).toLowerCase();
      final String key = (uid.isNotEmpty && baseWk.isNotEmpty)
          ? 'u:${uid.toLowerCase()}|w:${baseWk.toLowerCase()}|g:$gm'
          : (id.isNotEmpty
              ? 'id:$id'
              : (code.isNotEmpty ? 'code:$code' : 'u:$uid|w:$wk|g:$gm'));
      merged[key] = c;
    }

    for (final c in incomingRows) {
      addClaim(c);
    }
    for (final c in SupabaseService.cachedRewardClaims) {
      addClaim(c);
    }
    for (final c in _claims) {
      if (!_deletedClaimKeys.contains(_claimSelectionKey(c)) &&
          !SupabaseService.isRewardClaimDeletedInSession(c)) {
        addClaim(c);
      }
    }

    final List<Map<String, dynamic>> list = merged.values.toList();
    list.sort((a, b) {
      final String aCreated = (a['created_at'] ?? '').toString();
      final String bCreated = (b['created_at'] ?? '').toString();
      return bCreated.compareTo(aCreated);
    });

    if (mounted) {
      setState(() {
        _claims = list;
      });
    }
  }

  Future<void> _loadClaims() async {
    if (mounted) {
      setState(() => _isLoading = true);
    }
    try {
      await SupabaseService.ensurePersistentClaimStateLoaded();
      try {
        await SupabaseService.warmTournamentsCache();
      } catch (_) {}
      final List<Map<String, dynamic>> rawRows = [];
      try {
        final res = await _client
            .from('reward_claims')
            .select()
            .order('created_at', ascending: false);
        rawRows.addAll(
          (res as List)
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList(),
        );
      } catch (e) {
        debugPrint('Error loading reward_claims: $e');
      }

      final Map<String, Map<String, dynamic>> merged = {};
      void addClaim(Map<String, dynamic> rawClaim) {
        if (!_isSubmittedOrRejectedClaim(rawClaim)) {
          return;
        }
        final String selKey = _claimSelectionKey(rawClaim);
        final String overrideStatus = _localStatusOverrides[selKey] ?? '';
        final Map<String, dynamic> c = overrideStatus.isNotEmpty
            ? <String, dynamic>{...rawClaim, 'status': overrideStatus}
            : rawClaim;
        final String id = (c['id'] ?? '').toString().trim();
        final String code = (c['claim_code'] ?? '').toString().trim();
        final String uid = (c['user_id'] ?? '').toString().trim();
        final String wk = (c['week_key'] ?? '').toString().trim();
        final String baseWk = TeamService.normalizeBaseTournamentWeekKey(wk);
        final String gm = _classifyGameCategory(
          (c['game_name'] ?? '').toString(),
          (c['reward_label'] ?? '').toString(),
        ).toLowerCase();
        final String key = (uid.isNotEmpty && baseWk.isNotEmpty)
            ? 'u:${uid.toLowerCase()}|w:${baseWk.toLowerCase()}|g:$gm'
            : (id.isNotEmpty
                ? 'id:$id'
                : (code.isNotEmpty ? 'code:$code' : 'u:$uid|w:$wk|g:$gm'));
        merged[key] = c;
      }

      for (final c in rawRows) {
        addClaim(c);
      }
      for (final c in SupabaseService.cachedRewardClaims) {
        addClaim(c);
      }

      final List<Map<String, dynamic>> list = merged.values.toList();
      list.sort((a, b) {
        final String aCreated = (a['created_at'] ?? '').toString();
        final String bCreated = (b['created_at'] ?? '').toString();
        return bCreated.compareTo(aCreated);
      });

      if (mounted) {
        setState(() {
          _claims = list;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  List<Map<String, dynamic>> _filteredClaimsForGame(String gameTab) {
    return _claims.where((c) {
      if (!_isSubmittedOrRejectedClaim(c)) return false;
      final String gameName = (c['game_name'] ?? '').toString();
      final String rewardLbl = (c['reward_label'] ?? '').toString();
      final String cat = _classifyGameCategory(gameName, rewardLbl);
      if (gameTab != 'All Games' && cat != gameTab) {
        return false;
      }

      final String selKey = _claimSelectionKey(c);
      final String status = _normalizeClaimStatus(
        _localStatusOverrides[selKey] ?? c['status'],
      );
      if (_statusFilter == 'Pending' && status != 'pending') {
        return false;
      }
      if (_statusFilter == 'Approved' && status != 'approved') {
        return false;
      }
      if ((_statusFilter == 'Sent' || _statusFilter == 'Delivered') &&
          status != 'sent') {
        return false;
      }
      if (_statusFilter == 'Rejected' && status != 'rejected') {
        return false;
      }

      if (_searchQuery.trim().isNotEmpty) {
        final String q = _searchQuery.trim().toLowerCase();
        final String code = (c['claim_code'] ?? '').toString().toLowerCase();
        final String team = (c['team_name'] ?? '').toString().toLowerCase();
        final String uid = (c['player_uid'] ?? '').toString().toLowerCase();
        final String ign = (c['player_ign'] ?? '').toString().toLowerCase();
        final String game = (c['game_name'] ?? '').toString().toLowerCase();
        if (!code.contains(q) &&
            !team.contains(q) &&
            !uid.contains(q) &&
            !ign.contains(q) &&
            !game.contains(q)) {
          return false;
        }
      }
      return true;
    }).toList();
  }

  int _countForGameTab(String gameTab) {
    final Iterable<Map<String, dynamic>> activeClaims =
        _claims.where(_isSubmittedOrRejectedClaim);
    if (gameTab == 'All Games') return activeClaims.length;
    return activeClaims.where((c) {
      final String gameName = (c['game_name'] ?? '').toString();
      final String rewardLbl = (c['reward_label'] ?? '').toString();
      return _classifyGameCategory(gameName, rewardLbl) == gameTab;
    }).length;
  }

  Future<String?> _pickAndUploadDeliveryProofBytes({
    required String claimCodeOrId,
  }) async {
    final ImagePicker picker = ImagePicker();
    final XFile? picked = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
    );
    if (picked == null) return null;

    final Uint8List bytes = await picked.readAsBytes();
    final String ext = picked.name.contains('.')
        ? picked.name.split('.').last.toLowerCase()
        : 'jpg';
    final String safeKey =
        claimCodeOrId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    final String path =
        'delivery_proof_${safeKey}_${DateTime.now().millisecondsSinceEpoch}.$ext';

    String publicUrl = '';
    for (final bucket in const [
      'reward-proofs',
      'tournament-proofs',
      'post-images',
      'avatars',
    ]) {
      try {
        await _client.storage.from(bucket).uploadBinary(
              path,
              bytes,
              fileOptions:
                  FileOptions(upsert: true, contentType: 'image/$ext'),
            );
        publicUrl = _client.storage.from(bucket).getPublicUrl(path);
        if (publicUrl.isNotEmpty) break;
      } catch (_) {}
    }
    return publicUrl.isNotEmpty ? publicUrl : null;
  }

  Future<void> _uploadProofAndMarkDelivered(Map<String, dynamic> claim) async {
    final String claimId = (claim['id'] ?? '').toString().trim();
    final String claimCode = (claim['claim_code'] ?? '').toString().trim();
    final String busyKey = claimId.isNotEmpty ? claimId : claimCode;
    if (busyKey.isEmpty) return;

    setState(() => _busyClaims[busyKey] = true);
    try {
      final String? uploadedUrl = await _pickAndUploadDeliveryProofBytes(
        claimCodeOrId: busyKey,
      );
      if (uploadedUrl == null || uploadedUrl.isEmpty) {
        if (mounted) setState(() => _busyClaims.remove(busyKey));
        return;
      }

      await _applyClaimStatusAndProof(
        claim: claim,
        newStatus: 'delivered',
        proofUrl: uploadedUrl,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to upload delivery proof: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyClaims.remove(busyKey));
      }
    }
  }

  Future<void> _applyClaimStatusAndProof({
    required Map<String, dynamic> claim,
    required String newStatus,
    String? proofUrl,
    String? orderReference,
  }) async {
    // Enforce live admin authorization before mutating any verification queue record
    final adminCheck = await Future.wait<dynamic>([
      TournamentHostService.instance.fetchCurrentUserRole(forceRefresh: true),
      checkIsAdmin(),
    ]);
    final String callerRole = (adminCheck[0] as String?) ?? '';
    final bool verifiedAdmin = (adminCheck[1] as bool?) ?? false;
    if (!TournamentHostService.isAdminRole(callerRole) && !verifiedAdmin) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Permission denied: Only admins can update reward verification claims.',
            ),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
      return;
    }

    final String normalizedTargetStatus = _normalizeClaimStatus(newStatus);
    final bool isSentTarget = normalizedTargetStatus == 'sent';
    final bool isApprovedTarget = normalizedTargetStatus == 'approved';
    final bool isMilestoneClaim =
        TeamService.isMilestoneRewardClaimRow(claim);
    final String dbStatusValue = isSentTarget
        ? (isMilestoneClaim ? 'sent' : 'delivered')
        : normalizedTargetStatus;
    final String selKey = _claimSelectionKey(claim);
    final String claimId = (claim['id'] ?? '').toString().trim();
    final String claimCode = (claim['claim_code'] ?? '').toString().trim();
    final String userId = (claim['user_id'] ?? '').toString().trim();
    final String weekKey = (claim['week_key'] ?? '').toString().trim();
    final String rewardLabel =
        (claim['reward_label'] ?? 'Game Reward').toString().trim();
    final String rawGameName =
        (claim['game_name'] ?? 'Free Fire').toString().trim();
    final String displayGameName =
        _formatDisplayGameName(rawGameName, rewardLabel);
    final String playerUid = (claim['player_uid'] ?? '').toString().trim();
    final String playerIgn = (claim['player_ign'] ?? '').toString().trim();

    final MilestoneCurrencyDetails? milestoneCurrency = isMilestoneClaim
        ? MilestoneRewardsService.extractCurrencyDetails(claim)
        : null;
    final String milestoneServer =
        isMilestoneClaim ? MilestoneRewardsService.extractServerRegion(claim) : '';
    final String cleanOrderRef = (orderReference ?? '').trim();
    final String existingAdminNote = (claim['admin_note'] ?? '').toString().trim();
    final String? updatedMilestoneAdminNote = isMilestoneClaim
        ? MilestoneRewardsService.composeAdminNoteWithTags(
            existingAdminNote,
            {
              'reward_type': 'game_currency',
              if (milestoneCurrency != null &&
                  milestoneCurrency.currencyType.isNotEmpty)
                'currency': milestoneCurrency.currencyType,
              if (milestoneCurrency != null &&
                  milestoneCurrency.currencyAmount.isNotEmpty)
                'amount': milestoneCurrency.currencyAmount,
              if (milestoneServer.isNotEmpty) 'server': milestoneServer,
              if (cleanOrderRef.isNotEmpty) 'order_ref': cleanOrderRef,
            },
          )
        : null;

    final String cleanProofUrl = (proofUrl ?? '').trim();
    final String nowIso = DateTime.now().toUtc().toIso8601String();
    final Map<String, dynamic> payload = {
      'status': dbStatusValue,
      if (isSentTarget)
        'proof_image_url': cleanProofUrl.isNotEmpty ? cleanProofUrl : null
      else if (cleanProofUrl.isNotEmpty)
        'proof_image_url': cleanProofUrl,
      if (isSentTarget) 'delivered_at': nowIso,
      if (updatedMilestoneAdminNote != null &&
          updatedMilestoneAdminNote != existingAdminNote)
        'admin_note': updatedMilestoneAdminNote,
    };

    // Update local state and cache immediately so Pending / Approved / Sent / Rejected tabs reflect the change right away
    final Map<String, dynamic> updatedClaimForCache = {
      ...claim,
      'status': dbStatusValue,
      if (updatedMilestoneAdminNote != null)
        'admin_note': updatedMilestoneAdminNote,
      if (isSentTarget) ...{
        'proof_image_url': cleanProofUrl.isNotEmpty ? cleanProofUrl : null,
        'delivery_proof_url': cleanProofUrl.isNotEmpty ? cleanProofUrl : null,
        'delivered_at': nowIso,
      } else if (cleanProofUrl.isNotEmpty) ...{
        'proof_image_url': cleanProofUrl,
        'delivery_proof_url': cleanProofUrl,
      },
    };
    _localStatusOverrides[selKey] = normalizedTargetStatus;
    SupabaseService.upsertCachedRewardClaim(updatedClaimForCache);
    MilestoneRewardsService.revisionNotifier.value =
        MilestoneRewardsService.revisionNotifier.value + 1;
    if (mounted) {
      setState(() {
        for (int i = 0; i < _claims.length; i++) {
          if (_claimSelectionKey(_claims[i]) == selKey) {
            _claims[i] = {..._claims[i], ...updatedClaimForCache};
          }
        }
      });
    }

    final bool hasRealDbUuid = claimId.isNotEmpty &&
        TeamService.isValidUuid(claimId) &&
        !claimId.startsWith('tourn_win_') &&
        !claimId.startsWith('local_') &&
        !claimId.startsWith('unclaimed_');

    Future<void> runUpdate(Map<String, dynamic> body) async {
      if (hasRealDbUuid) {
        await _client.from('reward_claims').update(body).eq('id', claimId);
      }
      if (claimCode.isNotEmpty) {
        await _client
            .from('reward_claims')
            .update(body)
            .eq('claim_code', claimCode);
      }
      if (!hasRealDbUuid &&
          claimCode.isEmpty &&
          userId.isNotEmpty &&
          weekKey.isNotEmpty) {
        await _client
            .from('reward_claims')
            .update(body)
            .eq('user_id', SupabaseService.toUuid(userId))
            .eq('week_key', weekKey);
      } else if (!hasRealDbUuid &&
          claimCode.isEmpty &&
          userId.isNotEmpty &&
          rawGameName.isNotEmpty) {
        await _client
            .from('reward_claims')
            .update(body)
            .eq('user_id', SupabaseService.toUuid(userId))
            .eq('game_name', rawGameName);
      }
    }

    try {
      await runUpdate(payload);
    } catch (_) {
      try {
        final String fallbackStatus = isSentTarget ? 'delivered' : dbStatusValue;
        final Map<String, dynamic> fallbackPayload = {
          'status': fallbackStatus,
          if (updatedMilestoneAdminNote != null)
            'admin_note': updatedMilestoneAdminNote
          else if (cleanProofUrl.isNotEmpty && !isMilestoneClaim)
            'admin_note': 'DELIVERY_PROOF|$cleanProofUrl',
          if (isSentTarget) 'delivered_at': nowIso,
        };
        await runUpdate(fallbackPayload);
      } catch (_) {
        try {
          await runUpdate({
            'status': isSentTarget ? 'delivered' : dbStatusValue,
          });
        } catch (_) {}
      }
    }

    if (userId.isNotEmpty && isApprovedTarget) {
      try {
        // Approving a milestone claim NEVER creates a cash payout request;
        // it routes straight to the In-Game Top-Up Queue and notifies the player.
        final String currencyDisp =
            milestoneCurrency?.currencyDisplay ?? rewardLabel;
        final String uidSegment =
            playerUid.isNotEmpty ? ' to Player UID $playerUid' : '';
        final bool missingDetails = isMilestoneClaim &&
            MilestoneRewardsService.hasMissingInGameDetails(updatedClaimForCache);
        await NotificationService().createNotification(
          userId: userId,
          title: isMilestoneClaim
              ? '🎯 Milestone Top-Up Approved!'
              : '✅ Reward Claim Approved!',
          body: isMilestoneClaim
              ? (missingDetails
                  ? 'Your $displayGameName milestone reward ($currencyDisp${claimCode.isNotEmpty ? ' • $claimCode' : ''}) is approved! Tap to confirm your in-game UID, IGN, and Server/Region for direct top-up.'
                  : 'Your $displayGameName milestone reward ($currencyDisp${claimCode.isNotEmpty ? ' • $claimCode' : ''}) is approved and queued for direct in-game top-up$uidSegment.')
              : 'Your $displayGameName claim ($rewardLabel${claimCode.isNotEmpty ? ' • $claimCode' : ''}) has been verified and approved by admin. In-game top-up is being prepared.',
          type: isMilestoneClaim
              ? 'milestone_claim_approved'
              : 'reward_claim_approved',
          additionalData: {
            if (claimId.isNotEmpty) 'claim_id': claimId,
            if (claimCode.isNotEmpty) 'claim_code': claimCode,
            if (weekKey.isNotEmpty) 'week_key': weekKey,
            if (rawGameName.isNotEmpty) 'game_name': displayGameName,
            if (playerUid.isNotEmpty) 'player_uid': playerUid,
            if (playerIgn.isNotEmpty) 'player_ign': playerIgn,
            if (isMilestoneClaim) ...{
              'reward_type': 'game_currency',
              'is_milestone_reward': true,
              'currency_type': milestoneCurrency?.currencyType ?? '',
              'currency_amount': milestoneCurrency?.currencyAmount ?? '',
              'currency_display': currencyDisp,
              if (milestoneServer.isNotEmpty) 'server_region': milestoneServer,
              'needs_in_game_details': missingDetails,
            },
          },
        );
      } catch (_) {}
    }

    if (userId.isNotEmpty && isSentTarget) {
      // Only attach a proof URL if explicitly uploaded for this delivery — never fall back to previous/history images.
      final String effectiveProofUrl = cleanProofUrl;
      final String rewardLblLower = rewardLabel.toLowerCase();
      final bool isTournClaim = !isMilestoneClaim &&
          (weekKey.toLowerCase().startsWith('tourn_') ||
              claimCode.toUpperCase().startsWith('#TRW-') ||
              rewardLblLower.contains('tournament') ||
              rewardLblLower.contains('scale')) &&
          !TeamService.isWinProofSubmissionRow(claim);
      if (isTournClaim) {
        unawaited(
          SupabaseService.recordPermanentTournamentClaimLock(
            userId: userId,
            weekKey: weekKey.isNotEmpty ? weekKey : 'tourn_$claimCode',
            gameName: rawGameName,
            claimCode: claimCode,
            teamId: (claim['team_id'] ?? '').toString().trim(),
            teamName: (claim['team_name'] ?? '').toString().trim(),
            playerUid: playerUid,
            playerIgn: playerIgn,
            rewardLabel: (claim['reward_label'] ?? '').toString().trim(),
            shareAmountPkr: ((claim['share_amount_pkr'] ?? claim['share_pkr']) as num?)?.toInt(),
            status: 'delivered',
            deliveredAt: nowIso,
          ),
        );
      }
      final bool canSendDeliveryNotification = isMilestoneClaim ||
          !isTournClaim ||
          !weekKey.toLowerCase().startsWith('tourn_') ||
          await TeamService.isTournamentIdWeeklyReward(weekKey);
      if (canSendDeliveryNotification) {
        try {
          final String currencyDisp =
              milestoneCurrency?.currencyDisplay ?? rewardLabel;
          final String orderRefText =
              cleanOrderRef.isNotEmpty ? ' • Order Ref: $cleanOrderRef' : '';
          await NotificationService().createNotification(
            userId: userId,
            title: isMilestoneClaim
                ? '🎯 Milestone Top-Up Completed!'
                : (isTournClaim
                    ? '🏆 Tournament Reward Delivered!'
                    : '🎁 Weekly Leaderboard Reward Delivered!'),
            body: isMilestoneClaim
                ? 'Your $displayGameName in-game top-up ($currencyDisp) has been sent to Player UID ${playerUid.isNotEmpty ? playerUid : "your game account"}$orderRefText! Check your game account.'
                : (isTournClaim
                    ? 'Your $displayGameName Weekly Reward Tournament prize ($rewardLabel) has been delivered! Check your game account — reward sent from Gamers ID.'
                    : 'Your $displayGameName reward ($rewardLabel) has been delivered! Check your game account — reward sent from Gamers ID.'),
            type: isMilestoneClaim
                ? 'milestone_reward_sent'
                : (isTournClaim
                    ? 'tournament_reward_delivered'
                    : 'reward_delivered'),
            additionalData: {
              if (claimId.isNotEmpty) 'claim_id': claimId,
              if (claimCode.isNotEmpty) 'claim_code': claimCode,
              if (playerUid.isNotEmpty) 'player_uid': playerUid,
              if (playerIgn.isNotEmpty) 'player_ign': playerIgn,
              if (weekKey.isNotEmpty) 'week_key': weekKey,
              if (rawGameName.isNotEmpty) 'game_name': displayGameName,
              'is_tournament_reward': isTournClaim,
              'is_milestone_reward': isMilestoneClaim,
              if (isMilestoneClaim) ...{
                'reward_type': 'game_currency',
                'currency_type': milestoneCurrency?.currencyType ?? '',
                'currency_amount': milestoneCurrency?.currencyAmount ?? '',
                'currency_display': currencyDisp,
                if (milestoneServer.isNotEmpty)
                  'server_region': milestoneServer,
                if (cleanOrderRef.isNotEmpty)
                  'order_reference': cleanOrderRef,
              },
              if (effectiveProofUrl.isNotEmpty)
                'proof_image_url': effectiveProofUrl,
              if (effectiveProofUrl.isNotEmpty)
                'delivery_proof_url': effectiveProofUrl,
            },
          );
        } catch (_) {}
      }
    }

    await _loadClaims();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isSentTarget
                ? (isMilestoneClaim
                    ? 'In-Game Top-Up Marked as Sent${cleanOrderRef.isNotEmpty ? " (Ref: $cleanOrderRef)" : ""}${(proofUrl != null && proofUrl.isNotEmpty) ? " with Proof ✅" : " ✅"}'
                    : 'Marked as Sent${(proofUrl != null && proofUrl.isNotEmpty) ? " with Delivery Proof ✅" : " ✅"}')
                : (isApprovedTarget
                    ? (isMilestoneClaim
                        ? 'Milestone Approved → Routed to In-Game Top-Up Queue ✅'
                        : 'Claim Approved & Queued for Top-Up ✅')
                    : 'Claim status updated to ${normalizedTargetStatus.toUpperCase()}'),
          ),
          backgroundColor: isSentTarget
              ? const Color(0xFF10B981)
              : (isApprovedTarget
                  ? const Color(0xFF38BDF8)
                  : Colors.orangeAccent),
        ),
      );
    }
  }

  Future<void> _openMarkDeliveredDialog(Map<String, dynamic> claim) async {
    // Always start with a clean, empty delivery proof state for every delivery dialog
    // so previous/history/stale images are never attached unless explicitly uploaded now.
    String uploadedProofUrl = '';
    bool isUploadingProof = false;
    bool isSaving = false;

    final bool isMilestoneClaim =
        TeamService.isMilestoneRewardClaimRow(claim);
    final MilestoneCurrencyDetails? milestoneCurrency = isMilestoneClaim
        ? MilestoneRewardsService.extractCurrencyDetails(claim)
        : null;
    final String serverRegion =
        isMilestoneClaim ? MilestoneRewardsService.extractServerRegion(claim) : '';
    final String existingOrderRef =
        isMilestoneClaim ? MilestoneRewardsService.extractOrderReference(claim) : '';
    final TextEditingController orderRefController =
        TextEditingController(text: existingOrderRef);

    final String claimId = (claim['id'] ?? '').toString().trim();
    final String claimCode = (claim['claim_code'] ?? '').toString().trim();
    final String busyKey = claimId.isNotEmpty ? claimId : claimCode;
    final String teamName =
        (claim['team_name'] ?? 'Winning Team').toString().trim();
    final String gameName =
        (claim['game_name'] ?? 'Free Fire').toString().trim();
    final String displayGame = _formatDisplayGameName(
      gameName,
      (claim['reward_label'] ?? '').toString(),
    );
    final int sharePkr =
        int.tryParse((claim['share_pkr'] ?? '375').toString()) ?? 375;
    final String rewardLabel =
        (claim['reward_label'] ?? '').toString().trim().isNotEmpty
            ? (claim['reward_label'] ?? '').toString().trim()
            : CoinWalletScreen.getConsistentRewardLabelForShare(
                gameName,
                sharePkr,
              );
    final String playerUid = (claim['player_uid'] ?? '-').toString().trim();
    final String playerIgn = (claim['player_ign'] ?? '-').toString().trim();

    await showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        final bool isDark = ThemeService.isDarkMode;
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              backgroundColor:
                  isDark ? const Color(0xFF141923) : Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(
                  color: const Color(0xFF10B981).withOpacity(0.5),
                ),
              ),
              title: Row(
                children: [
                  Icon(
                    isMilestoneClaim
                        ? Icons.sports_esports_rounded
                        : Icons.verified_rounded,
                    color: const Color(0xFF10B981),
                    size: 22,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isMilestoneClaim
                          ? 'Complete In-Game Top-Up'
                          : 'Mark Reward Delivered',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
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
                    if (isMilestoneClaim) ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF38BDF8).withOpacity(0.10),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: const Color(0xFF38BDF8).withOpacity(0.45),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${milestoneCurrency?.currencyDisplay ?? rewardLabel} • $displayGame',
                              style: const TextStyle(
                                color: Color(0xFF10B981),
                                fontWeight: FontWeight.w900,
                                fontSize: 13.2,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Currency Type: ${milestoneCurrency?.currencyType ?? "Game Currency"}${claimCode.isNotEmpty ? " • $claimCode" : ""}',
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.w800,
                                fontSize: 11.5,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Player UID: $playerUid • IGN: $playerIgn',
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontWeight: FontWeight.w700,
                                fontSize: 11.5,
                              ),
                            ),
                            if (serverRegion.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                'Server / Region: $serverRegion',
                                style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Order ID / Top-Up Reference Note (Optional):',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: orderRefController,
                        enabled: !isSaving,
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                        decoration: InputDecoration(
                          hintText: 'e.g. Midasbuy / Codashop Order #123456',
                          hintStyle: TextStyle(
                            color: ThemeService.textSecondary,
                            fontSize: 12,
                          ),
                          filled: true,
                          fillColor: ThemeService.cardSecondary,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: ThemeService.border),
                          ),
                        ),
                      ),
                    ] else ...[
                      Text(
                        '$displayGame • $rewardLabel ($sharePkr PKR)',
                        style: const TextStyle(
                          color: Color(0xFF10B981),
                          fontWeight: FontWeight.w900,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Team: $teamName${claimCode.isNotEmpty ? " • $claimCode" : ""}',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Player UID: $playerUid • IGN: $playerIgn',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontWeight: FontWeight.w600,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Text(
                      isMilestoneClaim
                          ? 'Top-Up Proof Screenshot (Optional):'
                          : 'Delivery Proof Image (Shown in Winner Profile -> Giveaway Reward):',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (uploadedProofUrl.isNotEmpty) ...[
                      Stack(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Image.network(
                              uploadedProofUrl,
                              height: 150,
                              width: double.infinity,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Container(
                                height: 90,
                                alignment: Alignment.center,
                                color: Colors.black12,
                                child: const Text('Delivery proof uploaded ✅'),
                              ),
                            ),
                          ),
                          Positioned(
                            top: 6,
                            right: 6,
                            child: InkWell(
                              onTap: isSaving
                                  ? null
                                  : () => setDialogState(
                                        () => uploadedProofUrl = '',
                                      ),
                              borderRadius: BorderRadius.circular(20),
                              child: Container(
                                padding: const EdgeInsets.all(5),
                                decoration: const BoxDecoration(
                                  color: Colors.black87,
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.close_rounded,
                                  color: Colors.white,
                                  size: 16,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                    ],
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF38BDF8),
                          side: const BorderSide(color: Color(0xFF38BDF8)),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        onPressed: isUploadingProof || isSaving
                            ? null
                            : () async {
                                setDialogState(() => isUploadingProof = true);
                                try {
                                  final String? url =
                                      await _pickAndUploadDeliveryProofBytes(
                                    claimCodeOrId:
                                        busyKey.isNotEmpty ? busyKey : 'claim',
                                  );
                                  if (url != null && url.isNotEmpty) {
                                    setDialogState(
                                      () => uploadedProofUrl = url,
                                    );
                                  }
                                } finally {
                                  setDialogState(
                                    () => isUploadingProof = false,
                                  );
                                }
                              },
                        icon: isUploadingProof
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Color(0xFF38BDF8),
                                ),
                              )
                            : const Icon(Icons.upload_file_rounded, size: 18),
                        label: Text(
                          uploadedProofUrl.isEmpty
                              ? (isMilestoneClaim
                                  ? 'Upload Top-Up Proof Screenshot'
                                  : 'Upload Delivery Proof Screenshot')
                              : 'Change Proof Screenshot',
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: isSaving
                      ? null
                      : () => Navigator.of(dialogCtx).pop(),
                  child: Text(
                    'Cancel',
                    style: TextStyle(color: ThemeService.textSecondary),
                  ),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: isSaving || isUploadingProof
                      ? null
                      : () async {
                          setDialogState(() => isSaving = true);
                          final String refNote = orderRefController.text.trim();
                          Navigator.of(dialogCtx).pop();
                          await _applyClaimStatusAndProof(
                            claim: claim,
                            newStatus: isMilestoneClaim ? 'sent' : 'delivered',
                            proofUrl: uploadedProofUrl.isNotEmpty
                                ? uploadedProofUrl
                                : null,
                            orderReference: refNote.isNotEmpty ? refNote : null,
                          );
                        },
                  icon: const Icon(Icons.check_circle_rounded, size: 17),
                  label: Text(
                    isMilestoneClaim
                        ? 'Mark as Sent / Top-Up Completed'
                        : 'Confirm Delivered',
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
    orderRefController.dispose();
  }

  void _showFullScreenImage(String imageUrl, String title) {
    final bool isDark = ThemeService.isDarkMode;
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(14),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF141824) : Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: const Color(0xFF10B981).withOpacity(0.5),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.verified_rounded,
                    color: Color(0xFF10B981),
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    icon: Icon(
                      Icons.close_rounded,
                      color: ThemeService.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(ctx).size.height * 0.68,
                  ),
                  child: InteractiveViewer(
                    child: Image.network(
                      imageUrl,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    final List<Map<String, dynamic>> filtered =
        _filteredClaimsForGame(_selectedGameTab);

    final List<Map<String, String>> gameTabs = [
      {'key': 'All Games', 'label': 'All Games', 'emoji': '📋'},
      {'key': 'Free Fire', 'label': 'Free Fire', 'emoji': '🔥'},
      {'key': 'PUBG Mobile', 'label': 'PUBG Mobile', 'emoji': '🪖'},
      {'key': 'Other Games', 'label': 'Other Games', 'emoji': '🎮'},
    ];

    return Column(
      children: [
        // Game-wise sub-tabs bar
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          decoration: BoxDecoration(
            color: ThemeService.card,
            border: Border(
              bottom: BorderSide(color: ThemeService.border),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.card_giftcard_rounded,
                    color: Color(0xFF00FF88),
                    size: 18,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'In-Game Top-Up Queue & Reward Claims',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: _loadClaims,
                    tooltip: 'Refresh Claims',
                    icon: const Icon(
                      Icons.refresh_rounded,
                      size: 20,
                      color: Color(0xFF00FF88),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // Dedicated Queue Mode Switcher: separates Milestone In-Game Top-Up Queue
              // from Weekly / Tournament reward claims cleanly.
              Builder(
                builder: (context) {
                  final totalMilestones = filtered
                      .where(TeamService.isMilestoneRewardClaimRow)
                      .length;
                  final readyTopUps = filtered.where((c) {
                    if (!TeamService.isMilestoneRewardClaimRow(c)) return false;
                    final st = _normalizeClaimStatus(
                      _localStatusOverrides[_claimSelectionKey(c)] ??
                          c['status'],
                    );
                    return st == 'approved';
                  }).length;
                  final totalTournamentClaims = filtered
                      .where((c) => !TeamService.isMilestoneRewardClaimRow(c))
                      .length;

                  Widget queueChip({
                    required String mode,
                    required String label,
                    required Color color,
                    String? subBadge,
                  }) {
                    final selected = _queueViewMode == mode;
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => setState(() => _queueViewMode = mode),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: selected
                                ? color.withOpacity(0.18)
                                : ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: selected ? color : ThemeService.border,
                              width: selected ? 1.4 : 1,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                label,
                                style: TextStyle(
                                  color: selected
                                      ? color
                                      : ThemeService.textSecondary,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 11.2,
                                ),
                              ),
                              if (subBadge != null) ...[
                                const SizedBox(width: 5),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: color,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    subBadge,
                                    style: const TextStyle(
                                      color: Colors.black,
                                      fontWeight: FontWeight.w900,
                                      fontSize: 9,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  }

                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        queueChip(
                          mode: 'all',
                          label: 'All Queues (${filtered.length})',
                          color: const Color(0xFF00FF88),
                        ),
                        queueChip(
                          mode: 'milestone_topup',
                          label: '🎯 In-Game Top-Up Queue ($totalMilestones)',
                          color: const Color(0xFF38BDF8),
                          subBadge: readyTopUps > 0
                              ? '$readyTopUps READY'
                              : null,
                        ),
                        queueChip(
                          mode: 'tournament_claims',
                          label: '🏆 Tournament Claims ($totalTournamentClaims)',
                          color: const Color(0xFFFFB800),
                        ),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: gameTabs.map((tab) {
                    final String key = tab['key']!;
                    final String label = tab['label']!;
                    final String emoji = tab['emoji']!;
                    final bool isSelected = _selectedGameTab == key;
                    final int count = _countForGameTab(key);
                    final Color activeColor = key == 'Free Fire'
                        ? const Color(0xFFFF6B00)
                        : (key == 'PUBG Mobile'
                            ? const Color(0xFFF59E0B)
                            : const Color(0xFF00FF88));

                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          setState(() => _selectedGameTab = key);
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? activeColor.withOpacity(0.18)
                                : ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected
                                  ? activeColor
                                  : ThemeService.border,
                              width: isSelected ? 1.5 : 1,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(emoji, style: const TextStyle(fontSize: 13)),
                              const SizedBox(width: 6),
                              Text(
                                '$label ($count)',
                                style: TextStyle(
                                  color: isSelected
                                      ? activeColor
                                      : ThemeService.textSecondary,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 10),
              // Status filter chips + search bar
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: ['All', 'Pending', 'Approved', 'Sent', 'Rejected']
                      .map((status) {
                    final bool selected = _statusFilter == status;
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(
                          status,
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 11.5,
                            color: selected
                                ? Colors.black
                                : ThemeService.textSecondary,
                          ),
                        ),
                        selected: selected,
                        selectedColor: const Color(0xFF00FF88),
                        backgroundColor: ThemeService.cardSecondary,
                        onSelected: (_) {
                          setState(() => _statusFilter = status);
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _searchController,
                onChanged: (v) => setState(() => _searchQuery = v),
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 12.5,
                ),
                decoration: InputDecoration(
                  hintText:
                      'Search by Claim Code (#TRW-...), Team, Game UID, or IGN...',
                  hintStyle: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 12,
                  ),
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    size: 18,
                    color: ThemeService.textSecondary,
                  ),
                  suffixIcon: _searchQuery.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear_rounded, size: 16),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _searchQuery = '');
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: ThemeService.cardSecondary,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              _buildProofBatchActionBar(filtered),
            ],
          ),
        ),
        // Claims list
        Expanded(
          child: _isLoading
              ? const Center(
                  child: CircularProgressIndicator(color: Color(0xFF00FF88)),
                )
              : filtered.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.redeem_rounded,
                              size: 46,
                              color:
                                  ThemeService.textSecondary.withOpacity(0.5),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'No $_selectedGameTab tournament reward claims found',
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.w800,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'When players claim their $_selectedGameTab tournament reward share, their requests will appear here.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _loadClaims,
                      child: Builder(
                        builder: (context) {
                          final List<Map<String, dynamic>> milestoneClaims =
                              filtered
                                  .where(TeamService.isMilestoneRewardClaimRow)
                                  .toList()
                                ..sort((a, b) {
                                  int rank(Map<String, dynamic> c) {
                                    final st = _normalizeClaimStatus(
                                      _localStatusOverrides[
                                              _claimSelectionKey(c)] ??
                                          c['status'],
                                    );
                                    switch (st) {
                                      case 'approved':
                                        return 0; // Ready for In-Game Top-Up first!
                                      case 'pending':
                                        return 1;
                                      case 'sent':
                                        return 2;
                                      default:
                                        return 3;
                                    }
                                  }

                                  return rank(a).compareTo(rank(b));
                                });
                          final List<Map<String, dynamic>> approvedTopUpReady =
                              milestoneClaims.where((c) {
                            final st = _normalizeClaimStatus(
                              _localStatusOverrides[_claimSelectionKey(c)] ??
                                  c['status'],
                            );
                            return st == 'approved';
                          }).toList();
                          final List<Map<String, dynamic>>
                              otherMilestoneClaims = milestoneClaims.where((c) {
                            final st = _normalizeClaimStatus(
                              _localStatusOverrides[_claimSelectionKey(c)] ??
                                  c['status'],
                            );
                            return st != 'approved';
                          }).toList();
                          final List<Map<String, dynamic>> nonMilestoneClaims =
                              filtered
                                  .where((c) =>
                                      !TeamService.isMilestoneRewardClaimRow(c))
                                  .toList();
                          final List<Map<String, dynamic>> weeklyRewardClaims =
                              nonMilestoneClaims
                                  .where(_isWeeklyRewardTournamentClaim)
                                  .toList();
                          final List<Map<String, dynamic>> otherClaims =
                              nonMilestoneClaims
                                  .where((c) =>
                                      !_isWeeklyRewardTournamentClaim(c))
                                  .toList();
                          final Color goldAccent = isDark
                              ? const Color(0xFFFFB800)
                              : const Color(0xFFD97706);
                          final Color missionAccent = isDark
                              ? const Color(0xFF38BDF8)
                              : const Color(0xFF0284C7);
                          final bool showMilestoneQueue =
                              _queueViewMode == 'all' ||
                                  _queueViewMode == 'milestone_topup';
                          final bool showTournamentQueue =
                              _queueViewMode == 'all' ||
                                  _queueViewMode == 'tournament_claims';

                          return ListView(
                            padding: const EdgeInsets.all(10),
                            children: [
                              if (showMilestoneQueue)
                                // Dedicated In-Game Top-Up / Milestone Delivery Queue Section
                                Container(
                                  margin: const EdgeInsets.only(bottom: 12),
                                  padding: const EdgeInsets.all(9),
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                      colors: isDark
                                          ? [
                                              const Color(0xFF38BDF8)
                                                  .withOpacity(0.15),
                                              const Color(0xFF0EA5E9)
                                                  .withOpacity(0.06),
                                            ]
                                          : [
                                              const Color(0xFFF0F9FF),
                                              const Color(0xFFE0F2FE),
                                            ],
                                    ),
                                    borderRadius: BorderRadius.circular(13),
                                    border: Border.all(
                                      color: missionAccent.withOpacity(0.75),
                                      width: 1.4,
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.all(6),
                                            decoration: BoxDecoration(
                                              color: missionAccent
                                                  .withOpacity(0.20),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              border: Border.all(
                                                color: missionAccent
                                                    .withOpacity(0.55),
                                              ),
                                            ),
                                            child: Icon(
                                              Icons.sports_esports_rounded,
                                              color: missionAccent,
                                              size: 16,
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  'In-Game Top-Up / Milestone Delivery Queue',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: missionAccent,
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 13,
                                                  ),
                                                ),
                                                Text(
                                                  'Game Currency (UC / Diamonds) only — separated from cash payouts',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: ThemeService
                                                        .textSecondary,
                                                    fontSize: 10.2,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: missionAccent,
                                              borderRadius:
                                                  BorderRadius.circular(16),
                                            ),
                                            child: Text(
                                              '${milestoneClaims.length} TOP-UPS',
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w900,
                                                fontSize: 9.5,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      if (milestoneClaims.isEmpty)
                                        Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            color: ThemeService.card
                                                .withOpacity(0.85),
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            border: Border.all(
                                              color: missionAccent
                                                  .withOpacity(0.3),
                                            ),
                                          ),
                                          child: Text(
                                            'No Milestone In-Game Top-Up claims match this filter right now.',
                                            style: TextStyle(
                                              color: ThemeService.textSecondary,
                                              fontSize: 11.8,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        )
                                      else ...[
                                        if (approvedTopUpReady.isNotEmpty) ...[
                                          Container(
                                            width: double.infinity,
                                            margin: const EdgeInsets.only(
                                              bottom: 6,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 9,
                                              vertical: 6,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFF10B981)
                                                  .withOpacity(0.14),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              border: Border.all(
                                                color: const Color(0xFF10B981)
                                                    .withOpacity(0.5),
                                              ),
                                            ),
                                            child: Row(
                                              children: [
                                                const Icon(
                                                  Icons.bolt_rounded,
                                                  size: 14,
                                                  color: Color(0xFF10B981),
                                                ),
                                                const SizedBox(width: 5),
                                                Expanded(
                                                  child: Text(
                                                    'Approved • Ready for In-Game Top-Up (${approvedTopUpReady.length})',
                                                    style: const TextStyle(
                                                      color: Color(0xFF10B981),
                                                      fontWeight:
                                                          FontWeight.w900,
                                                      fontSize: 11,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          ...approvedTopUpReady.map(
                                            (claim) => _buildClaimCard(
                                              claim,
                                              isDark,
                                            ),
                                          ),
                                        ],
                                        if (otherMilestoneClaims
                                            .isNotEmpty) ...[
                                          if (approvedTopUpReady.isNotEmpty)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                top: 4,
                                                bottom: 6,
                                                left: 2,
                                              ),
                                              child: Text(
                                                'Pending Verification & Completed Top-Ups (${otherMilestoneClaims.length})',
                                                style: TextStyle(
                                                  color: ThemeService
                                                      .textSecondary,
                                                  fontWeight: FontWeight.w800,
                                                  fontSize: 10.8,
                                                ),
                                              ),
                                            ),
                                          ...otherMilestoneClaims.map(
                                            (claim) => _buildClaimCard(
                                              claim,
                                              isDark,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ],
                                  ),
                                ),
                              if (showTournamentQueue) ...[
                                // Highlighted "Weekly Tournament Reward" Section
                                Container(
                                  margin: const EdgeInsets.only(bottom: 10),
                                  padding: const EdgeInsets.all(9),
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                      colors: isDark
                                          ? [
                                              const Color(0xFFFFB800)
                                                  .withOpacity(0.15),
                                              const Color(0xFFFF6B00)
                                                  .withOpacity(0.07),
                                            ]
                                          : [
                                              const Color(0xFFFFFBEB),
                                              const Color(0xFFFEF3C7),
                                            ],
                                    ),
                                    borderRadius: BorderRadius.circular(13),
                                    border: Border.all(
                                      color: goldAccent.withOpacity(0.75),
                                      width: 1.4,
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.all(6),
                                            decoration: BoxDecoration(
                                              color:
                                                  goldAccent.withOpacity(0.22),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              border: Border.all(
                                                color: goldAccent
                                                    .withOpacity(0.6),
                                              ),
                                            ),
                                            child: Icon(
                                              Icons.workspace_premium_rounded,
                                              color: goldAccent,
                                              size: 16,
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  'Weekly Reward Tournament Claims',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: goldAccent,
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 13,
                                                  ),
                                                ),
                                                Text(
                                                  'Payable reward proofs, claims & payout tracking',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: ThemeService
                                                        .textSecondary,
                                                    fontSize: 10.2,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: goldAccent,
                                              borderRadius:
                                                  BorderRadius.circular(16),
                                            ),
                                            child: Text(
                                              '${weeklyRewardClaims.length} PAYABLE',
                                              style: const TextStyle(
                                                color: Colors.black,
                                                fontWeight: FontWeight.w900,
                                                fontSize: 9.5,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      if (weeklyRewardClaims.isEmpty)
                                        Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            color: ThemeService.card
                                                .withOpacity(0.85),
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            border: Border.all(
                                              color:
                                                  goldAccent.withOpacity(0.3),
                                            ),
                                          ),
                                          child: Text(
                                            'No Weekly Reward Tournament claims match this filter right now.',
                                            style: TextStyle(
                                              color: ThemeService.textSecondary,
                                              fontSize: 11.8,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        )
                                      else
                                        ...weeklyRewardClaims.map(
                                          (claim) => _buildClaimCard(
                                            claim,
                                            isDark,
                                            isWeeklyRewardHighlighted: true,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                if (otherClaims.isNotEmpty) ...[
                                  Padding(
                                    padding: const EdgeInsets.only(
                                      left: 4,
                                      bottom: 8,
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.receipt_long_rounded,
                                          size: 16,
                                          color: ThemeService.textSecondary,
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          'Other Tournament Claims (${otherClaims.length})',
                                          style: TextStyle(
                                            color: ThemeService.textPrimary,
                                            fontWeight: FontWeight.w900,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  ...otherClaims.map(
                                    (claim) => _buildClaimCard(claim, isDark),
                                  ),
                                ],
                              ],
                            ],
                          );
                        },
                      ),
                    ),
        ),
      ],
    );
  }

  Widget _buildClaimCard(
    Map<String, dynamic> claim,
    bool isDark, {
    bool isWeeklyRewardHighlighted = false,
  }) {
    final String claimId = (claim['id'] ?? '').toString().trim();
    final String claimCode = (claim['claim_code'] ?? '').toString().trim();
    final String busyKey = claimId.isNotEmpty ? claimId : claimCode;
    final bool isBusy = _busyClaims[busyKey] == true;

    final String gameName =
        (claim['game_name'] ?? 'Free Fire').toString().trim();
    final int sharePkr =
        int.tryParse((claim['share_pkr'] ?? '375').toString()) ?? 375;
    final String rawRewardLabel =
        (claim['reward_label'] ?? '').toString().trim();
    final String rewardLabel = rawRewardLabel.isNotEmpty
        ? rawRewardLabel
        : CoinWalletScreen.getConsistentRewardLabelForShare(
            gameName,
            sharePkr,
          );
    final String teamName =
        (claim['team_name'] ?? 'Winning Team').toString().trim();
    final String playerUid = (claim['player_uid'] ?? '').toString().trim();
    final String playerIgn = (claim['player_ign'] ?? '').toString().trim();
    final String status = _normalizeClaimStatus(
      _localStatusOverrides[_claimSelectionKey(claim)] ?? claim['status'],
    );
    final bool isMilestoneClaim =
        TeamService.isMilestoneRewardClaimRow(claim);
    final MilestoneCurrencyDetails? milestoneCurrency = isMilestoneClaim
        ? MilestoneRewardsService.extractCurrencyDetails(claim)
        : null;
    final String milestoneServer =
        isMilestoneClaim ? MilestoneRewardsService.extractServerRegion(claim) : '';
    final String milestoneOrderRef = isMilestoneClaim
        ? MilestoneRewardsService.extractOrderReference(claim)
        : '';
    final String milestoneSummary = isMilestoneClaim
        ? MilestoneRewardsService.formatVerificationSummary(claim)
        : '';
    final bool isDelivered = status == 'sent';
    final bool isApproved = status == 'approved';
    final bool isRejected = status == 'rejected';
    final String deliveryProofUrl = _resolveProofImageUrl(claim);
    final String userWinProofUrl = _resolveUserWinProofForClaim(claim);
    final String tournamentTitle = _resolveTournamentTitleForClaim(claim);
    final String selectionKey = _claimSelectionKey(claim);
    final bool isProofSelected = _selectedProofClaimKeys.contains(selectionKey);
    final Color weeklyHighlightColor =
        isDark ? const Color(0xFFFFB800) : const Color(0xFFD97706);
    final Color statusBadgeColor = isDelivered
        ? const Color(0xFF10B981)
        : (isApproved
            ? const Color(0xFF38BDF8)
            : (isRejected ? Colors.redAccent : const Color(0xFFF59E0B)));

    final bool hasWinProof =
        userWinProofUrl.isNotEmpty && userWinProofUrl != deliveryProofUrl;
    final bool hasDeliveryProof = deliveryProofUrl.isNotEmpty;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(9.5),
      decoration: BoxDecoration(
        color: isWeeklyRewardHighlighted
            ? (isDark
                ? const Color(0xFF1E1A10)
                : const Color(0xFFFFFDF5))
            : ThemeService.card,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: isProofSelected
              ? const Color(0xFFFF4655)
              : (isDelivered
                  ? const Color(0xFF10B981).withOpacity(0.65)
                  : (isApproved
                      ? const Color(0xFF38BDF8).withOpacity(0.65)
                      : (isRejected
                          ? Colors.redAccent.withOpacity(0.5)
                          : (isMilestoneClaim
                              ? const Color(0xFF38BDF8).withOpacity(0.6)
                              : (isWeeklyRewardHighlighted
                                  ? weeklyHighlightColor.withOpacity(0.85)
                                  : const Color(0xFFFFD700).withOpacity(0.5)))))),
          width: isProofSelected ? 1.6 : (isWeeklyRewardHighlighted ? 1.3 : 1.1),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Compact top header row
          Row(
            children: [
              SizedBox(
                width: 20,
                height: 20,
                child: Checkbox(
                  value: isProofSelected,
                  activeColor: const Color(0xFFFF4655),
                  checkColor: Colors.white,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  onChanged: (val) {
                    setState(() {
                      if (val == true) {
                        _selectedProofClaimKeys.add(selectionKey);
                      } else {
                        _selectedProofClaimKeys.remove(selectionKey);
                      }
                    });
                  },
                ),
              ),
              const SizedBox(width: 5),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
                decoration: BoxDecoration(
                  color: (isMilestoneClaim
                          ? const Color(0xFF38BDF8)
                          : const Color(0xFFFFD700))
                      .withOpacity(0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  isMilestoneClaim
                      ? '🎯 In-Game Top-Up'
                      : (isWeeklyRewardHighlighted
                          ? '🏆 Tournament Reward'
                          : '🏆 Tournament Win'),
                  style: TextStyle(
                    color: isMilestoneClaim
                        ? const Color(0xFF38BDF8)
                        : (isWeeklyRewardHighlighted
                            ? weeklyHighlightColor
                            : const Color(0xFFFFD700)),
                    fontWeight: FontWeight.w900,
                    fontSize: 9.5,
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: const Color(0xFF00FF88).withOpacity(0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    _formatDisplayGameName(gameName, rewardLabel),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFF00FF88),
                      fontWeight: FontWeight.w900,
                      fontSize: 9.5,
                    ),
                  ),
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
                decoration: BoxDecoration(
                  color: statusBadgeColor.withOpacity(0.18),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  isDelivered
                      ? (isMilestoneClaim ? 'TOP-UP SENT ✅' : 'SENT ✅')
                      : (isApproved
                          ? (isMilestoneClaim ? 'READY FOR TOP-UP' : 'APPROVED')
                          : (isRejected ? 'REJECTED' : 'PENDING')),
                  style: TextStyle(
                    color: statusBadgeColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 9.2,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            isMilestoneClaim
                ? '${milestoneCurrency?.currencyDisplay ?? rewardLabel}${milestoneCurrency != null ? ' (${milestoneCurrency.currencyType})' : ''}'
                : '$rewardLabel • $sharePkr PKR Share',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: ThemeService.textPrimary,
              fontWeight: FontWeight.w900,
              fontSize: 12.6,
            ),
          ),
          if (isMilestoneClaim) ...[
            const SizedBox(height: 3),
            Text(
              'Claim: $rewardLabel${claimCode.isNotEmpty ? " • $claimCode" : ""}${milestoneServer.isNotEmpty ? " • Server: $milestoneServer" : ""}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontWeight: FontWeight.w700,
                fontSize: 10.6,
              ),
            ),
            if (milestoneSummary.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                'Verified Progress: $milestoneSummary',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Color(0xFF38BDF8),
                  fontWeight: FontWeight.w700,
                  fontSize: 10.2,
                ),
              ),
            ],
            if (milestoneOrderRef.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                'Order ID / Ref: $milestoneOrderRef',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Color(0xFF10B981),
                  fontWeight: FontWeight.w900,
                  fontSize: 10.5,
                ),
              ),
            ],
          ] else ...[
            const SizedBox(height: 2),
            Text(
              '${tournamentTitle.isNotEmpty ? "$tournamentTitle • " : ""}Team: $teamName${claimCode.isNotEmpty ? " • $claimCode" : ""}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isWeeklyRewardHighlighted
                    ? weeklyHighlightColor
                    : ThemeService.textSecondary,
                fontWeight: FontWeight.w700,
                fontSize: 10.6,
              ),
            ),
          ],
          const SizedBox(height: 3),
          Row(
            children: [
              const Icon(
                Icons.schedule_rounded,
                size: 12,
                color: Color(0xFF38BDF8),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  'Sub: ${SupabaseService.formatSubmissionDateTime(claim, keys: const ['redeemed_at', 'submitted_at', 'claimed_at', 'created_at', 'updated_at'], fallback: 'Recently')}${isDelivered && SupabaseService.parseTimestampToLocal(claim['delivered_at']) != null ? " • Del: ${SupabaseService.formatSubmissionDateTime(claim, keys: const ['delivered_at'])}" : ""}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF38BDF8),
                    fontWeight: FontWeight.w700,
                    fontSize: 10.2,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Compact Player UID & IGN box with copy button
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: ThemeService.cardSecondary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'UID: ${playerUid.isNotEmpty ? playerUid : "-"}  •  IGN: ${playerIgn.isNotEmpty ? playerIgn : "-"}${isMilestoneClaim && milestoneServer.isNotEmpty ? "  •  $milestoneServer" : ""}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontWeight: FontWeight.w800,
                      fontSize: 11,
                    ),
                  ),
                ),
                if (playerUid.isNotEmpty)
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: playerUid));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Copied Game UID: $playerUid'),
                          duration: const Duration(seconds: 1),
                        ),
                      );
                    },
                    child: const Padding(
                      padding: EdgeInsets.all(4),
                      child: Icon(
                        Icons.copy_rounded,
                        size: 15,
                        color: Color(0xFF00FF88),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // Compact Proof Thumbnails (side-by-side when both exist)
          if (hasWinProof || hasDeliveryProof) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                if (hasWinProof)
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.emoji_events_rounded,
                              color: weeklyHighlightColor,
                              size: 12.5,
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                'Win Proof',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: weeklyHighlightColor,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 10.2,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        GestureDetector(
                          onTap: () => _showFullScreenImage(
                            userWinProofUrl,
                            'Win Proof • $teamName',
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.network(
                              userWinProofUrl,
                              height: 74,
                              width: double.infinity,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) =>
                                  const SizedBox.shrink(),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (hasWinProof && hasDeliveryProof) const SizedBox(width: 7),
                if (hasDeliveryProof)
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Expanded(
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.verified_rounded,
                                    color: Color(0xFF10B981),
                                    size: 12.5,
                                  ),
                                  SizedBox(width: 3),
                                  Expanded(
                                    child: Text(
                                      'Delivery Proof',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Color(0xFF10B981),
                                        fontWeight: FontWeight.w900,
                                        fontSize: 10.2,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            InkWell(
                              onTap: isBusy
                                  ? null
                                  : () => _confirmAndDeleteClaimProofImage(claim),
                              child: const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 2),
                                child: Icon(
                                  Icons.delete_outline_rounded,
                                  size: 14,
                                  color: Color(0xFFFF4655),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        GestureDetector(
                          onTap: () => _showFullScreenImage(
                            deliveryProofUrl,
                            'Delivery Proof • ${claimCode.isNotEmpty ? claimCode : teamName}',
                          ),
                          child: Container(
                            width: double.infinity,
                            height: 74,
                            decoration: BoxDecoration(
                              color: ThemeService.cardSecondary,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: const Color(0xFF10B981).withOpacity(0.45),
                              ),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(7),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Image.network(
                                    deliveryProofUrl,
                                    key: ValueKey(
                                      'claim_proof_${selectionKey}_$deliveryProofUrl',
                                    ),
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => Center(
                                      child: Text(
                                        'View Proof',
                                        style: TextStyle(
                                          color: ThemeService.textSecondary,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    right: 4,
                                    bottom: 4,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.black87,
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      child: const Icon(
                                        Icons.open_in_full_rounded,
                                        size: 10,
                                        color: Color(0xFF10B981),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 7),
          // Compact Action buttons row
          Wrap(
            spacing: 6,
            runSpacing: 5,
            children: [
              if (!isApproved && !isDelivered)
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0EA5E9),
                    foregroundColor: Colors.white,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(7),
                    ),
                  ),
                  onPressed: isBusy
                      ? null
                      : () => _applyClaimStatusAndProof(
                            claim: claim,
                            newStatus: 'approved',
                          ),
                  icon: const Icon(Icons.thumb_up_alt_rounded, size: 14),
                  label: Text(
                    isMilestoneClaim ? 'Approve for Top-Up' : 'Approve',
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 10.5,
                    ),
                  ),
                ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF10B981),
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(7),
                  ),
                ),
                onPressed: isBusy ? null : () => _openMarkDeliveredDialog(claim),
                icon: const Icon(Icons.verified_rounded, size: 14),
                label: Text(
                  isDelivered
                      ? (isMilestoneClaim ? 'Top-Up Sent ✓' : 'Sent ✓')
                      : (isMilestoneClaim
                          ? 'Mark as Sent / Top-Up Completed'
                          : 'Mark Sent'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 10.5,
                  ),
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF38BDF8),
                  side: const BorderSide(color: Color(0xFF38BDF8)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(7),
                  ),
                ),
                onPressed: isBusy
                    ? null
                    : () => _uploadProofAndMarkDelivered(claim),
                icon: isBusy
                    ? const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF38BDF8),
                        ),
                      )
                    : const Icon(Icons.upload_file_rounded, size: 14),
                label: Text(
                  deliveryProofUrl.isEmpty ? 'Proof' : 'Change Proof',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 10.5,
                  ),
                ),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFF4655),
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(7),
                  ),
                ),
                onPressed: (isBusy || _isBatchDeletingProofs)
                    ? null
                    : () => _confirmAndDeleteClaimRequest(claim),
                icon: const Icon(Icons.delete_forever_rounded, size: 14),
                label: const Text(
                  'Delete',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 10.5,
                  ),
                ),
              ),
              if (!isRejected)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: isBusy
                      ? null
                      : () => _applyClaimStatusAndProof(
                            claim: claim,
                            newStatus: 'rejected',
                          ),
                  icon: const Icon(Icons.cancel_outlined, size: 14),
                  label: const Text(
                    'Reject',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 10.5,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
