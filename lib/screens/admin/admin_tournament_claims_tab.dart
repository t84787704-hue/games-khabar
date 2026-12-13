import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/supabase_service.dart';
import '../../services/team_service.dart';
import '../../services/theme_service.dart';
import '../../services/notification_service.dart';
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
  String _statusFilter = 'All'; // 'All', 'Pending', 'Delivered', 'Rejected'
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
    if (s == 'delivered' ||
        s == 'completed' ||
        s == 'approved' ||
        s == 'sent') {
      return 'delivered';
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
        SupabaseService.isWinProofRecordMap(claim)) {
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
        status == 'delivered' ||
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
      if (_statusFilter == 'Delivered' && status != 'delivered') {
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
  }) async {
    final String normalizedTargetStatus = _normalizeClaimStatus(newStatus);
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

    final String cleanProofUrl = (proofUrl ?? '').trim();
    final String nowIso = DateTime.now().toUtc().toIso8601String();
    final Map<String, dynamic> payload = {
      'status': normalizedTargetStatus,
      if (normalizedTargetStatus == 'delivered')
        'proof_image_url': cleanProofUrl.isNotEmpty ? cleanProofUrl : null
      else if (cleanProofUrl.isNotEmpty)
        'proof_image_url': cleanProofUrl,
      if (normalizedTargetStatus == 'delivered') 'delivered_at': nowIso,
    };

    // Update local state and cache immediately so Rejected / Delivered tabs reflect the change right away
    final Map<String, dynamic> updatedClaimForCache = {
      ...claim,
      'status': normalizedTargetStatus,
      if (normalizedTargetStatus == 'delivered') ...{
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
        final Map<String, dynamic> fallbackPayload = {
          'status': normalizedTargetStatus,
          if (cleanProofUrl.isNotEmpty)
            'admin_note': 'DELIVERY_PROOF|$cleanProofUrl',
          if (normalizedTargetStatus == 'delivered') 'delivered_at': nowIso,
        };
        await runUpdate(fallbackPayload);
      } catch (_) {
        try {
          await runUpdate({
            'status': normalizedTargetStatus,
            if (cleanProofUrl.isNotEmpty)
              'admin_note': 'DELIVERY_PROOF|$cleanProofUrl',
          });
        } catch (_) {}
      }
    }

    if (userId.isNotEmpty && normalizedTargetStatus == 'delivered') {
      // Only attach a proof URL if explicitly uploaded for this delivery — never fall back to previous/history images.
      final String effectiveProofUrl = cleanProofUrl;
      final String playerUid = (claim['player_uid'] ?? '').toString().trim();
      final String rewardLblLower = rewardLabel.toLowerCase();
      final bool isTournClaim = (weekKey.toLowerCase().startsWith('tourn_') ||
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
            playerIgn: (claim['player_ign'] ?? '').toString().trim(),
            rewardLabel: (claim['reward_label'] ?? '').toString().trim(),
            shareAmountPkr: ((claim['share_amount_pkr'] ?? claim['share_pkr']) as num?)?.toInt(),
            status: 'delivered',
            deliveredAt: nowIso,
          ),
        );
      }
      final bool canSendDeliveryNotification = !isTournClaim ||
          !weekKey.toLowerCase().startsWith('tourn_') ||
          await TeamService.isTournamentIdWeeklyReward(weekKey);
      if (canSendDeliveryNotification) {
        try {
          await NotificationService().createNotification(
            userId: userId,
            title: isTournClaim
                ? '🏆 Tournament Reward Delivered!'
                : '🎁 Weekly Leaderboard Reward Delivered!',
            body: isTournClaim
                ? 'Your $displayGameName Weekly Reward Tournament prize ($rewardLabel) has been delivered! Check your game account — reward sent from Gamers ID.'
                : 'Your $displayGameName reward ($rewardLabel) has been delivered! Check your game account — reward sent from Gamers ID.',
            type: isTournClaim
                ? 'tournament_reward_delivered'
                : 'reward_delivered',
            additionalData: {
              if (claimId.isNotEmpty) 'claim_id': claimId,
              if (claimCode.isNotEmpty) 'claim_code': claimCode,
              if (playerUid.isNotEmpty) 'player_uid': playerUid,
              if (weekKey.isNotEmpty) 'week_key': weekKey,
              if (rawGameName.isNotEmpty) 'game_name': rawGameName,
              'is_tournament_reward': isTournClaim,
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
            normalizedTargetStatus == 'delivered'
                ? 'Marked as Delivered${(proofUrl != null && proofUrl.isNotEmpty) ? " with Delivery Proof ✅" : " ✅"}'
                : 'Claim status updated to ${normalizedTargetStatus.toUpperCase()}',
          ),
          backgroundColor: normalizedTargetStatus == 'delivered'
              ? const Color(0xFF10B981)
              : Colors.orangeAccent,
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

    final String claimId = (claim['id'] ?? '').toString().trim();
    final String claimCode = (claim['claim_code'] ?? '').toString().trim();
    final String busyKey = claimId.isNotEmpty ? claimId : claimCode;
    final String teamName =
        (claim['team_name'] ?? 'Winning Team').toString().trim();
    final String gameName =
        (claim['game_name'] ?? 'Free Fire').toString().trim();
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
                  const Icon(
                    Icons.verified_rounded,
                    color: Color(0xFF10B981),
                    size: 22,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Mark Reward Delivered',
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
                    Text(
                      '$gameName • $rewardLabel ($sharePkr PKR)',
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
                    const SizedBox(height: 14),
                    Text(
                      'Delivery Proof Image (Shown in Winner Profile -> Giveaway Reward):',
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
                              ? 'Upload Delivery Proof Screenshot'
                              : 'Change Delivery Proof Screenshot',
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
                          Navigator.of(dialogCtx).pop();
                          await _applyClaimStatusAndProof(
                            claim: claim,
                            newStatus: 'delivered',
                            proofUrl: uploadedProofUrl.isNotEmpty
                                ? uploadedProofUrl
                                : null,
                          );
                        },
                  icon: const Icon(Icons.check_circle_rounded, size: 17),
                  label: const Text(
                    'Confirm Delivered',
                    style: TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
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
                      'Game-Wise Reward Claims & Delivery Proofs',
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
                  children: ['All', 'Pending', 'Delivered', 'Rejected']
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
                      'Search by Claim Code (#RW-...), Team, Game UID, or IGN...',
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
                              'No $_selectedGameTab reward claims found',
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.w800,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'When players claim their $_selectedGameTab share from the Redeem cards, their requests will appear here.',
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
                          final List<Map<String, dynamic>> weeklyRewardClaims =
                              filtered
                                  .where(_isWeeklyRewardTournamentClaim)
                                  .toList();
                          final List<Map<String, dynamic>> otherClaims = filtered
                              .where((c) => !_isWeeklyRewardTournamentClaim(c))
                              .toList();
                          final int weeklyPendingCount = weeklyRewardClaims
                              .where((c) =>
                                  _normalizeClaimStatus(
                                    _localStatusOverrides[_claimSelectionKey(c)] ??
                                        c['status'],
                                  ) ==
                                  'pending')
                              .length;
                          final int weeklyDeliveredCount = weeklyRewardClaims
                              .where((c) =>
                                  _normalizeClaimStatus(
                                    _localStatusOverrides[_claimSelectionKey(c)] ??
                                        c['status'],
                                  ) ==
                                  'delivered')
                              .length;
                          final Color goldAccent = isDark
                              ? const Color(0xFFFFB800)
                              : const Color(0xFFD97706);

                          return ListView(
                            padding: const EdgeInsets.all(12),
                            children: [
                              // Highlighted "Weekly Tournament Reward" Section
                              Container(
                                margin: const EdgeInsets.only(bottom: 14),
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: isDark
                                        ? [
                                            const Color(0xFFFFB800)
                                                .withOpacity(0.16),
                                            const Color(0xFFFF6B00)
                                                .withOpacity(0.08),
                                          ]
                                        : [
                                            const Color(0xFFFFFBEB),
                                            const Color(0xFFFEF3C7),
                                          ],
                                  ),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: goldAccent.withOpacity(0.75),
                                    width: 1.6,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.all(8),
                                          decoration: BoxDecoration(
                                            color: goldAccent.withOpacity(0.22),
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            border: Border.all(
                                              color:
                                                  goldAccent.withOpacity(0.6),
                                            ),
                                          ),
                                          child: Icon(
                                            Icons.workspace_premium_rounded,
                                            color: goldAccent,
                                            size: 20,
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                'Weekly Tournament Reward',
                                                style: TextStyle(
                                                  color: goldAccent,
                                                  fontWeight: FontWeight.w900,
                                                  fontSize: 14.5,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                'Payable reward proofs, player claims, screenshots & payout tracking',
                                                style: TextStyle(
                                                  color:
                                                      ThemeService.textSecondary,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: goldAccent,
                                            borderRadius:
                                                BorderRadius.circular(20),
                                          ),
                                          child: Text(
                                            '${weeklyRewardClaims.length} PAYABLE',
                                            style: const TextStyle(
                                              color: Colors.black,
                                              fontWeight: FontWeight.w900,
                                              fontSize: 10,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFF59E0B)
                                                .withOpacity(0.18),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                              color: const Color(0xFFF59E0B)
                                                  .withOpacity(0.55),
                                            ),
                                          ),
                                          child: Text(
                                            '⏳ $weeklyPendingCount Pending Payout',
                                            style: TextStyle(
                                              color: isDark
                                                  ? const Color(0xFFFBBF24)
                                                  : const Color(0xFFB45309),
                                              fontWeight: FontWeight.w800,
                                              fontSize: 10.5,
                                            ),
                                          ),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFF10B981)
                                                .withOpacity(0.16),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                              color: const Color(0xFF10B981)
                                                  .withOpacity(0.5),
                                            ),
                                          ),
                                          child: Text(
                                            '✅ $weeklyDeliveredCount Delivered',
                                            style: TextStyle(
                                              color: isDark
                                                  ? const Color(0xFF34D399)
                                                  : const Color(0xFF047857),
                                              fontWeight: FontWeight.w800,
                                              fontSize: 10.5,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    if (weeklyRewardClaims.isEmpty)
                                      Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 10,
                                        ),
                                        decoration: BoxDecoration(
                                          color: ThemeService.card
                                              .withOpacity(0.85),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border: Border.all(
                                            color: goldAccent.withOpacity(0.3),
                                          ),
                                        ),
                                        child: Text(
                                          'No Weekly Tournament Reward claims match this filter right now.',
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
                                        'Other Claimed Rewards (${otherClaims.length})',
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

    final String weekKey = (claim['week_key'] ?? '').toString().trim();
    final bool isTournamentClaim = weekKey.toLowerCase().startsWith('tourn_');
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
    final String status =
        (claim['status'] ?? 'pending').toString().trim().toLowerCase();
    final bool isDelivered = status == 'delivered' || status == 'completed';
    final bool isRejected = status == 'rejected';
    final String deliveryProofUrl = _resolveProofImageUrl(claim);
    final String userWinProofUrl = _resolveUserWinProofForClaim(claim);
    final String tournamentTitle = _resolveTournamentTitleForClaim(claim);
    final String selectionKey = _claimSelectionKey(claim);
    final bool isProofSelected = _selectedProofClaimKeys.contains(selectionKey);
    final Color weeklyHighlightColor =
        isDark ? const Color(0xFFFFB800) : const Color(0xFFD97706);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: isWeeklyRewardHighlighted
            ? (isDark
                ? const Color(0xFF1E1A10)
                : const Color(0xFFFFFDF5))
            : ThemeService.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isProofSelected
              ? const Color(0xFFFF4655)
              : (isDelivered
                  ? const Color(0xFF10B981).withOpacity(0.65)
                  : (isRejected
                      ? Colors.redAccent.withOpacity(0.5)
                      : (isWeeklyRewardHighlighted
                          ? weeklyHighlightColor.withOpacity(0.85)
                          : const Color(0xFFFFD700).withOpacity(0.5)))),
          width: isProofSelected ? 1.8 : (isWeeklyRewardHighlighted ? 1.5 : 1.2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top header row
          Row(
            children: [
              SizedBox(
                width: 24,
                height: 24,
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
              const SizedBox(width: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: (isTournamentClaim
                          ? const Color(0xFFFFD700)
                          : const Color(0xFF38BDF8))
                      .withOpacity(0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  isWeeklyRewardHighlighted
                      ? '🏅 Weekly Reward'
                      : (isTournamentClaim ? '🏆 Tournament Win' : '👑 Weekly #1'),
                  style: TextStyle(
                    color: isWeeklyRewardHighlighted
                        ? weeklyHighlightColor
                        : (isTournamentClaim
                            ? const Color(0xFFFFD700)
                            : const Color(0xFF38BDF8)),
                    fontWeight: FontWeight.w900,
                    fontSize: 10.5,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF00FF88).withOpacity(0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _formatDisplayGameName(gameName, rewardLabel),
                  style: const TextStyle(
                    color: Color(0xFF00FF88),
                    fontWeight: FontWeight.w900,
                    fontSize: 10.5,
                  ),
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: (isDelivered
                          ? const Color(0xFF10B981)
                          : (isRejected
                              ? Colors.redAccent
                              : const Color(0xFFF59E0B)))
                      .withOpacity(0.18),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  isDelivered
                      ? 'DELIVERED ✅'
                      : (isRejected ? 'REJECTED' : 'PENDING'),
                  style: TextStyle(
                    color: isDelivered
                        ? const Color(0xFF10B981)
                        : (isRejected
                            ? Colors.redAccent
                            : const Color(0xFFF59E0B)),
                    fontWeight: FontWeight.w900,
                    fontSize: 10,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '$rewardLabel • $sharePkr PKR Share',
            style: TextStyle(
              color: ThemeService.textPrimary,
              fontWeight: FontWeight.w900,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 3),
          if (tournamentTitle.isNotEmpty) ...[
            Text(
              'Tournament: $tournamentTitle',
              style: TextStyle(
                color: isWeeklyRewardHighlighted
                    ? weeklyHighlightColor
                    : ThemeService.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: 11.8,
              ),
            ),
            const SizedBox(height: 2),
          ],
          Text(
            'Team: $teamName${claimCode.isNotEmpty ? " • Claim ID: $claimCode" : ""}',
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontWeight: FontWeight.w700,
              fontSize: 11.5,
            ),
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              const Icon(
                Icons.schedule_rounded,
                size: 13.5,
                color: Color(0xFF38BDF8),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  'Submitted: ${SupabaseService.formatSubmissionDateTime(claim, keys: const ['redeemed_at', 'submitted_at', 'claimed_at', 'created_at', 'updated_at'], fallback: 'Recently')}',
                  style: const TextStyle(
                    color: Color(0xFF38BDF8),
                    fontWeight: FontWeight.w800,
                    fontSize: 11.3,
                  ),
                ),
              ),
            ],
          ),
          if (isDelivered &&
              SupabaseService.parseTimestampToLocal(claim['delivered_at']) !=
                  null) ...[
            const SizedBox(height: 3),
            Row(
              children: [
                const Icon(
                  Icons.verified_rounded,
                  size: 13.5,
                  color: Color(0xFF10B981),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    'Delivered: ${SupabaseService.formatSubmissionDateTime(claim, keys: const ['delivered_at'])}',
                    style: const TextStyle(
                      color: Color(0xFF10B981),
                      fontWeight: FontWeight.w800,
                      fontSize: 11.3,
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          // Player UID & IGN box with copy button
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: ThemeService.cardSecondary,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Game UID: ${playerUid.isNotEmpty ? playerUid : "-"}',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'In-Game Name (IGN): ${playerIgn.isNotEmpty ? playerIgn : "-"}',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontWeight: FontWeight.w600,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                if (playerUid.isNotEmpty)
                  IconButton(
                    tooltip: 'Copy Game UID',
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: playerUid));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Copied Game UID: $playerUid'),
                          duration: const Duration(seconds: 1),
                        ),
                      );
                    },
                    icon: const Icon(
                      Icons.copy_rounded,
                      size: 17,
                      color: Color(0xFF00FF88),
                    ),
                  ),
              ],
            ),
          ),
          // User Win Proof Screenshot preview for Weekly Tournament Reward verification
          if (userWinProofUrl.isNotEmpty && userWinProofUrl != deliveryProofUrl) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(
                  Icons.emoji_events_rounded,
                  color: weeklyHighlightColor,
                  size: 15,
                ),
                const SizedBox(width: 5),
                Text(
                  'Winner Win Proof Screenshot (Tap to zoom)',
                  style: TextStyle(
                    color: weeklyHighlightColor,
                    fontWeight: FontWeight.w800,
                    fontSize: 11.2,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            GestureDetector(
              onTap: () => _showFullScreenImage(
                userWinProofUrl,
                'Win Proof • $teamName',
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.network(
                  userWinProofUrl,
                  height: 115,
                  width: double.infinity,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          ],
          // Delivery Proof Image preview if uploaded
          if (deliveryProofUrl.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  children: [
                    Icon(
                      Icons.verified_rounded,
                      color: Color(0xFF10B981),
                      size: 15,
                    ),
                    SizedBox(width: 5),
                    Text(
                      'Delivery Proof Screenshot:',
                      style: TextStyle(
                        color: Color(0xFF10B981),
                        fontWeight: FontWeight.w900,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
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
                  onPressed: isBusy
                      ? null
                      : () => _confirmAndDeleteClaimProofImage(claim),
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
            const SizedBox(height: 6),
            GestureDetector(
              onTap: () => _showFullScreenImage(
                deliveryProofUrl,
                'Delivery Proof • ${claimCode.isNotEmpty ? claimCode : teamName}',
              ),
              child: Container(
                width: double.infinity,
                height: 145,
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0xFF10B981).withOpacity(0.45),
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.network(
                        deliveryProofUrl,
                        key: ValueKey('claim_proof_${selectionKey}_$deliveryProofUrl'),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Center(
                          child: Text(
                            'Tap to View Delivery Proof',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black87,
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.open_in_full_rounded,
                                size: 12,
                                color: Color(0xFF10B981),
                              ),
                              SizedBox(width: 4),
                              Text(
                                'Tap to View Full Screen',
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
          const SizedBox(height: 10),
          // Action buttons row
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF10B981),
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
                onPressed: isBusy ? null : () => _openMarkDeliveredDialog(claim),
                icon: const Icon(Icons.verified_rounded, size: 16),
                label: Text(
                  isDelivered
                      ? 'Delivered (Update Proof)'
                      : 'Mark Delivered + Proof',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11.5,
                  ),
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF38BDF8),
                  side: const BorderSide(color: Color(0xFF38BDF8)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
                onPressed: isBusy
                    ? null
                    : () => _uploadProofAndMarkDelivered(claim),
                icon: isBusy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF38BDF8),
                        ),
                      )
                    : const Icon(Icons.upload_file_rounded, size: 16),
                label: Text(
                  deliveryProofUrl.isEmpty ? 'Upload Proof' : 'Change Proof',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 11.5,
                  ),
                ),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFF4655),
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
                onPressed: (isBusy || _isBatchDeletingProofs)
                    ? null
                    : () => _confirmAndDeleteClaimRequest(claim),
                icon: const Icon(Icons.delete_forever_rounded, size: 16),
                label: const Text(
                  'Delete',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11.5,
                  ),
                ),
              ),
              if (!isRejected)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  ),
                  onPressed: isBusy
                      ? null
                      : () => _applyClaimStatusAndProof(
                            claim: claim,
                            newStatus: 'rejected',
                          ),
                  icon: const Icon(Icons.cancel_outlined, size: 16),
                  label: const Text(
                    'Reject',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 11.5,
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
