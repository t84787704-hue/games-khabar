// ===============================================================================
// ADMIN UNDER REVIEW TAB — Review Tournament Win Proofs & Tournament Reward Claims
// - Section 1: Pending Tournament Win Proof Submissions (Tap-to-View Full Screen,
//   Team Name/Tag, Tournament Title, Submitter Info, Approve +25 Pts / Reject)
// - Section 2: Tournament Winner Reward Claims (week_key starting with 'tourn_')
//   with Delivery Proof Screenshot Upload & Mark as Delivered
// File: lib/screens/admin/admin_under_review_tab.dart
// ===============================================================================

import 'dart:async';
import 'dart:typed_data';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../models/team_model.dart';
import '../../services/image_compression_service.dart';
import '../../services/notification_service.dart';
import '../../services/supabase_service.dart';
import '../../services/team_service.dart';
import '../../services/theme_service.dart';
import '../../services/tournament_host_service.dart';
import '../../widgets/win_proof_standards.dart';

class AdminUnderReviewTab extends StatefulWidget {
  const AdminUnderReviewTab({super.key});

  @override
  State<AdminUnderReviewTab> createState() => AdminUnderReviewTabState();
}

class AdminUnderReviewTabState extends State<AdminUnderReviewTab> {
  final TextEditingController _searchController = TextEditingController();
  final ImagePicker _imagePicker = ImagePicker();
  String _searchQuery = '';
  String _claimStatusFilter = 'all'; // 'all', 'new_proof', 'pending', 'delivered', 'rejected'
  final Set<String> _processingIds = {};
  final Set<String> _uploadingProofIds = {};
  final Set<String> _deletedClaimKeys = {};
  final Set<String> _deletedWinProofTournamentIds = <String>{};
  final Map<String, String> _uploadedProofUrls = {};
  final Map<String, Uint8List> _uploadedProofBytes = {};
  late Stream<List<Map<String, dynamic>>> _claimsStream;
  List<Map<String, dynamic>> _lastValidClaims = [];
  List<Map<String, dynamic>> _fetchedTournaments = [];
  final Set<String> _selectedWinProofTournamentIds = <String>{};
  final Set<String> _selectedClaimProofKeys = <String>{};
  bool _isBatchDeletingWinProofs = false;
  bool _isBatchDeletingClaimProofs = false;
  bool _isAdminReviewer = TournamentHostService.instance.isCurrentUserAdminSync;

  @override
  void initState() {
    super.initState();
    _lastValidClaims =
        List<Map<String, dynamic>>.from(SupabaseService.cachedRewardClaims);
    _claimsStream = SupabaseService.getRealtimeRewardClaims();
    _resolveAdminReviewerStatus();
    _refreshClaims();
  }

  Future<void> _resolveAdminReviewerStatus() async {
    final bool isAdm = await TournamentHostService.instance
        .isCurrentUserAdmin(forceRefresh: true);
    if (mounted && _isAdminReviewer != isAdm) {
      setState(() => _isAdminReviewer = isAdm);
    }
  }

  Future<void> _refreshClaims() async {
    try {
      final fresh = await SupabaseService.fetchRewardClaims(forceRefresh: true);
      if (mounted && (fresh.isNotEmpty || _lastValidClaims.isEmpty)) {
        setState(() {
          _lastValidClaims = fresh
              .where((c) => !_deletedClaimKeys.contains(_claimKey(c)))
              .map((c) => Map<String, dynamic>.from(c))
              .toList();
        });
      }
    } catch (_) {}

    try {
      final tRes = await SupabaseService.client
          .from('tournaments')
          .select()
          .order('created_at', ascending: false)
          .limit(80);
      final List<Map<String, dynamic>> tList = tRes is List
          ? tRes.map((e) => Map<String, dynamic>.from(e as Map)).toList()
          : <Map<String, dynamic>>[];

      // Also check tournament_registrations in case proof_url was saved on registration row
      List<Map<String, dynamic>> regList = [];
      try {
        final rRes = await SupabaseService.client
            .from('tournament_registrations')
            .select('*, teams(id, name, tag, leader_id)')
            .limit(100);
        if (rRes is List) {
          regList = rRes.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        }
      } catch (_) {
        try {
          final rRes = await SupabaseService.client
              .from('tournament_registrations')
              .select()
              .limit(100);
          if (rRes is List) {
            regList = rRes.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          }
        } catch (_) {}
      }

      if (regList.isNotEmpty && tList.isNotEmpty) {
        final Map<String, int> tIndexById = {};
        for (int i = 0; i < tList.length; i++) {
          final tid = (tList[i]['id'] ?? '').toString().trim().toLowerCase();
          if (tid.isNotEmpty) tIndexById[tid] = i;
        }
        for (final r in regList) {
          final regProofUrl = _extractProofImageUrl(r);
          if (regProofUrl.isEmpty) continue;
          final regProofStatus =
              (r['proof_status'] ?? 'under_review').toString().trim().toLowerCase();
          if (regProofStatus == 'approved' ||
              regProofStatus == 'accepted' ||
              regProofStatus == 'rejected' ||
              regProofStatus == 'declined') {
            continue;
          }
          final tid = (r['tournament_id'] ?? '').toString().trim().toLowerCase();
          final idx = tIndexById[tid];
          if (idx == null) continue;
          final tRow = tList[idx];
          final curProofUrl = _extractProofImageUrl(tRow);
          final curStatus = (tRow['status'] ?? '').toString().trim().toLowerCase();
          final curProofStatus =
              (tRow['proof_status'] ?? '').toString().trim().toLowerCase();
          if (curStatus == 'completed' ||
              curProofStatus == 'approved' ||
              curProofStatus == 'accepted' ||
              curProofStatus == 'rejected' ||
              curProofStatus == 'declined') {
            continue;
          }
          if (curProofUrl.isEmpty) {
            final teamMap = r['teams'] is Map ? Map<String, dynamic>.from(r['teams'] as Map) : null;
            final regTeamId = (r['team_id'] ?? teamMap?['id'] ?? '').toString().trim();
            final regTeamName =
                (teamMap?['name'] ?? r['team_name'] ?? tRow['proof_team_name'] ?? '').toString().trim();
            final regTeamTag =
                (teamMap?['tag'] ?? r['team_tag'] ?? tRow['proof_team_tag'] ?? '').toString().trim();
            tList[idx] = {
              ...tRow,
              'proof_url': regProofUrl,
              'proof_status': regProofStatus.isEmpty ? 'under_review' : regProofStatus,
              if (regTeamId.isNotEmpty) 'proof_team_id': regTeamId,
              if (regTeamName.isNotEmpty) 'proof_team_name': regTeamName,
              if (regTeamTag.isNotEmpty) 'proof_team_tag': regTeamTag,
            };
          }
        }
      }

      if (mounted) {
        setState(() {
          _fetchedTournaments = tList;
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _extractProofImageUrl(Map<String, dynamic>? row) {
    return SupabaseService.extractProofImageUrlFromRow(row);
  }

  Map<String, dynamic>? _findMatchingTournamentForClaim(
    Map<String, dynamic> claim,
  ) {
    final String rawWk = (claim['week_key'] ?? '').toString().trim();
    final String baseWk = TeamService.normalizeBaseTournamentWeekKey(rawWk);
    final String tid = baseWk
        .replaceFirst(RegExp(r'^tourn_', caseSensitive: false), '')
        .split('_w')
        .first
        .trim();
    if (tid.isEmpty) return null;

    final List<Map<String, dynamic>> allTourns = [
      ..._fetchedTournaments,
      ...SupabaseService.cachedTournaments,
    ];
    for (final t in allTourns) {
      final String tId = (t['id'] ?? '').toString().trim();
      if (tId.toLowerCase() == tid.toLowerCase()) {
        final String u = _extractProofImageUrl(t);
        if (u.isNotEmpty) return t;
      }
    }
    return null;
  }

  Future<void> _confirmAndDeleteWinProofImageOnly(
    Map<String, dynamic> tournament,
  ) async {
    final String tid = (tournament['id'] ?? '').toString().trim();
    final String title =
        (tournament['title'] ?? 'Tournament').toString().trim();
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
          'Remove the uploaded proof image for "$title" from Supabase Storage? This frees up storage space immediately.',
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

    await SupabaseService.deleteTournamentWinProofImageOnly(tournament);
    if (mounted) {
      setState(() {
        for (int i = 0; i < _fetchedTournaments.length; i++) {
          if ((_fetchedTournaments[i]['id'] ?? '').toString().trim() == tid) {
            _fetchedTournaments[i] = {
              ..._fetchedTournaments[i],
              'proof_url': null,
              'win_proof_url': null,
              'proof_image_url': null,
            };
          }
        }
        final String targetProofWk = 'tourn_proof_$tid'.toLowerCase();
        for (int i = 0; i < _lastValidClaims.length; i++) {
          if ((_lastValidClaims[i]['week_key'] ?? '')
                  .toString()
                  .trim()
                  .toLowerCase() ==
              targetProofWk) {
            _lastValidClaims[i] = {
              ..._lastValidClaims[i],
              'proof_image_url': null,
              'proof_url': null,
              'admin_note': null,
            };
          }
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('🗑️ Proof image deleted from Supabase Storage.'),
          backgroundColor: Color(0xFF00FF88),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _confirmAndDeleteClaimProofImageOnly(
    Map<String, dynamic> claim,
  ) async {
    final String key = _claimKey(claim);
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
          'Permanently delete the proof image for claim $claimCode from Supabase Storage? The claim record itself will be kept.',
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

    final String cachedUrl = (_uploadedProofUrls[key] ?? '').trim();
    if (cachedUrl.isNotEmpty) {
      await SupabaseService.deleteProofImageFromStorage(cachedUrl);
    }
    await SupabaseService.deleteClaimProofImageOnly(claim);
    if (mounted) {
      setState(() {
        _uploadedProofUrls.remove(key);
        _uploadedProofBytes.remove(key);
        _upsertLocalClaim({
          ...claim,
          'proof_image_url': null,
          'delivery_proof_url': null,
          'proof_url': null,
        });
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '🗑️ Proof image for $claimCode removed from Supabase Storage.',
          ),
          backgroundColor: const Color(0xFF00FF88),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  bool _isWinProofSubmissionRecord(Map<String, dynamic> claim) {
    final String wk = (claim['week_key'] ?? '').toString().trim().toLowerCase();
    final String pUid = (claim['player_uid'] ?? '').toString().trim().toUpperCase();
    return wk.startsWith('tourn_proof_') || pUid == 'WIN_PROOF';
  }

  bool _isUnclaimedPlaceholder(Map<String, dynamic> claim) {
    final rawStatus = (claim['status'] ?? '').toString().trim().toLowerCase();
    final rawUid = (claim['player_uid'] ?? '').toString().trim().toUpperCase();
    return rawStatus == 'unclaimed' && (rawUid.isEmpty || rawUid == 'UNCLAIMED');
  }

  bool _isTournamentRewardClaim(Map<String, dynamic> claim) {
    if (_isWinProofSubmissionRecord(claim)) return false;
    final String weekKey =
        (claim['week_key'] ?? '').toString().trim().toLowerCase();
    final String rewardLabel =
        (claim['reward_label'] ?? '').toString().trim().toLowerCase();
    return weekKey.startsWith('tourn_') || rewardLabel.contains('tournament');
  }

  String _normalizeClaimStatus(dynamic raw) {
    final s = (raw ?? 'pending').toString().trim().toLowerCase();
    if (s.isEmpty ||
        s == 'null' ||
        s.contains('pending') ||
        s == 'new' ||
        s == 'new_request' ||
        s == 'claimed' ||
        s == 'redeemed' ||
        s == 'submitted' ||
        s == 'processing' ||
        s == 'waiting') {
      return 'pending';
    }
    if (s.contains('deliver') ||
        s == 'approved' ||
        s == 'completed' ||
        s == 'sent') {
      return 'delivered';
    }
    if (s.contains('reject') || s == 'declined' || s == 'cancelled') {
      return 'rejected';
    }
    return s;
  }

  String _claimKey(Map<String, dynamic> claim) {
    final id = (claim['id'] ?? '').toString().trim();
    if (id.isNotEmpty) return id;
    return (claim['claim_code'] ?? '').toString().trim();
  }

  String _formatGameName(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower == 'pubg_mobile' ||
        lower.contains('pubg') ||
        lower.contains('bgmi')) {
      return 'PUBG Mobile';
    }
    if (lower == 'free_fire' || lower.contains('free fire')) {
      return 'Free Fire';
    }
    return raw.isEmpty ? 'Game' : raw;
  }

  void _upsertLocalClaim(Map<String, dynamic> updatedClaim) {
    SupabaseService.upsertCachedRewardClaim(updatedClaim);
    final String targetKey = _claimKey(updatedClaim);
    final nextList = List<Map<String, dynamic>>.from(_lastValidClaims);
    final idx = nextList.indexWhere((c) => _claimKey(c) == targetKey);
    if (idx >= 0) {
      nextList[idx] = {...nextList[idx], ...updatedClaim};
    } else {
      nextList.insert(0, Map<String, dynamic>.from(updatedClaim));
    }
    _lastValidClaims = nextList;
  }

  /// Extracts (bucket, objectPath) pairs from a public Supabase Storage URL or relative path.
  List<MapEntry<String, String>> _resolveStorageTargets(String rawUrl) {
    final String clean = rawUrl.trim();
    if (clean.isEmpty || clean == 'null' || clean.startsWith('data:')) {
      return const [];
    }
    final List<MapEntry<String, String>> targets = [];
    final RegExp publicMarker = RegExp(
      r'/storage/v1/object/(?:public|sign|authenticated)/([^/?#]+)/([^?#]+)',
      caseSensitive: false,
    );
    final Match? match = publicMarker.firstMatch(clean);
    if (match != null) {
      final String bucket = Uri.decodeComponent(match.group(1) ?? '').trim();
      final String objPath = Uri.decodeComponent(match.group(2) ?? '').trim();
      if (bucket.isNotEmpty && objPath.isNotEmpty) {
        targets.add(MapEntry(bucket, objPath));
      }
      return targets;
    }

    if (!clean.startsWith('http://') && !clean.startsWith('https://')) {
      final String relPath =
          clean.startsWith('/') ? clean.substring(1) : clean;
      if (relPath.isNotEmpty) {
        targets.add(MapEntry('reward-proofs', relPath));
        targets.add(MapEntry('tournament-proofs', relPath));
      }
    }
    return targets;
  }

  Future<void> _deleteProofFilesFromStorage(
    Map<String, dynamic> claim,
    String claimKey,
  ) async {
    final Set<String> candidateUrls = <String>{};
    final String cachedUploaded = (_uploadedProofUrls[claimKey] ?? '').trim();
    if (cachedUploaded.isNotEmpty) candidateUrls.add(cachedUploaded);

    for (final field in const [
      'proof_image_url',
      'delivery_proof_url',
      'proof_url',
      'win_proof_url',
      'image_url',
      'screenshot_url',
    ]) {
      final String val = (claim[field] ?? '').toString().trim();
      if (val.isNotEmpty && val != 'null') {
        candidateUrls.add(val);
      }
    }

    for (final url in candidateUrls) {
      final targets = _resolveStorageTargets(url);
      for (final target in targets) {
        try {
          await SupabaseService.client.storage
              .from(target.key)
              .remove([target.value]);
        } catch (e) {
          debugPrint(
            '[AdminUnderReview] Storage cleanup note (${target.key}/${target.value}): $e',
          );
        }
      }
    }
  }

  Future<void> _confirmAndDeleteDeliveredClaim(
    Map<String, dynamic> claim,
  ) async {
    final String key = _claimKey(claim);
    if (key.isEmpty || _processingIds.contains(key)) return;

    final String claimCode = (claim['claim_code'] ?? '#RW').toString().trim();
    final String playerUid = (claim['player_uid'] ?? '').toString().trim();
    final String playerIgn = (claim['player_ign'] ?? '').toString().trim();
    final String teamName =
        (claim['team_name'] ?? 'Winning Team').toString().trim();
    final String gameName =
        _formatGameName((claim['game_name'] ?? '').toString());
    final String status = _normalizeClaimStatus(claim['status']).toUpperCase();

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFFFF4655), width: 1.4),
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
                'Delete Claim Request?',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Permanently delete this claim request and any attached proof image from Supabase Storage? (Permanent tournament claim locks remain intact so claimed rewards cannot be re-claimed.)',
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 12.8,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 12),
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
                  Text(
                    'Claim: $claimCode • $gameName ($status)',
                    style: const TextStyle(
                      color: Color(0xFFFFD700),
                      fontWeight: FontWeight.w900,
                      fontSize: 12.5,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Team: $teamName',
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Player UID: $playerUid${playerIgn.isNotEmpty ? " ($playerIgn)" : ""}',
                    style: const TextStyle(
                      color: Color(0xFF00FF88),
                      fontWeight: FontWeight.w700,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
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
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.delete_forever_rounded, size: 17),
            label: const Text(
              'Delete Request',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    if (mounted) {
      setState(() => _processingIds.add(key));
    }

    try {
      await _deleteProofFilesFromStorage(claim, key);
      await SupabaseService.deleteRewardClaimRequest(claim);

      if (mounted) {
        setState(() {
          _deletedClaimKeys.add(key);
          _selectedClaimProofKeys.remove(key);
          _uploadedProofUrls.remove(key);
          _uploadedProofBytes.remove(key);
          _lastValidClaims.removeWhere((c) => _claimKey(c) == key);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '🗑️ Claim request $claimCode deleted (permanent tournament claim lock preserved).',
            ),
            backgroundColor: const Color(0xFF00FF88),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to delete claim request: $e'),
            backgroundColor: const Color(0xFFFF4655),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _processingIds.remove(key));
      }
    }
  }

  Future<void> _copyToClipboard(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label copied: $text'),
        backgroundColor: const Color(0xFF00FF88),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _showFullScreenImageDialog({
    required String imageUrl,
    Uint8List? memoryBytes,
    required String title,
    String? subtitle,
  }) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: Color(0xFF00FF88), width: 1.3),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: ThemeService.card,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(17)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.verified_rounded,
                    color: Color(0xFF00FF88),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontWeight: FontWeight.w900,
                            fontSize: 13.5,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (subtitle != null && subtitle.isNotEmpty)
                          Text(
                            subtitle,
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontWeight: FontWeight.w600,
                              fontSize: 11,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.close_rounded,
                      color: ThemeService.textPrimary,
                    ),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            Flexible(
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.5,
                child: memoryBytes != null
                    ? Image.memory(memoryBytes, fit: BoxFit.contain)
                    : CachedNetworkImage(
                        imageUrl: imageUrl,
                        fit: BoxFit.contain,
                        placeholder: (_, __) => const SizedBox(
                          height: 260,
                          child: Center(
                            child: CircularProgressIndicator(
                              color: Color(0xFF00FF88),
                            ),
                          ),
                        ),
                        errorWidget: (_, __, ___) => const SizedBox(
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

  Future<void> _updateTournamentProofStatus(
    String tournamentId,
    String status, {
    String? rejectReason,
  }) async {
    if (_processingIds.contains('tourn_$tournamentId')) return;

    final String cleanRejectReason = (rejectReason ?? '').trim();
    if (status == 'rejected' &&
        !WinProofStandards.isValidPresetReason(cleanRejectReason)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Please select a valid rejection reason before confirming.',
            ),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
      return;
    }

    setState(() => _processingIds.add('tourn_$tournamentId'));
    try {
      Map<String, dynamic>? tournData;
      try {
        final res = await SupabaseService.client
            .from('tournaments')
            .select()
            .eq('id', tournamentId)
            .maybeSingle();
        if (res != null) tournData = Map<String, dynamic>.from(res);
      } catch (e) {
        debugPrint('Error fetching tournament $tournamentId: $e');
      }

      // Strictly Admin-only verification for win proof approval or rejection
      final auth = await TournamentHostService.instance
          .verifyCanReviewTournamentProof(
        tournamentId: tournamentId,
        tournamentCreatedBy: tournData?['created_by']?.toString(),
      );
      if (!auth.allowed) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                auth.errorMessage ??
                    'Permission denied: Only an Admin can approve or reject win proofs.',
              ),
              backgroundColor: const Color(0xFFFF4655),
            ),
          );
        }
        return;
      }

      // Also look up any win proof submission record in reward_claims (week_key == 'tourn_proof_$tournamentId')
      Map<String, dynamic>? claimProofRow;
      try {
        final proofWk = 'tourn_proof_$tournamentId';
        for (final c in _lastValidClaims) {
          if ((c['week_key'] ?? '').toString().trim() == proofWk) {
            claimProofRow = c;
            break;
          }
        }
        if (claimProofRow == null) {
          final res = await SupabaseService.client
              .from('reward_claims')
              .select()
              .eq('week_key', proofWk)
              .order('created_at', ascending: false)
              .limit(1);
          if (res.isNotEmpty) {
            claimProofRow = Map<String, dynamic>.from(res.first);
          }
        }
      } catch (_) {}

      String? winningTeamId = (tournData?['winner_team_id'] ??
              tournData?['proof_team_id'] ??
              tournData?['submitted_team_id'] ??
              claimProofRow?['team_id'])
          ?.toString();

      final String resolvedProofUrl = _extractProofImageUrl(tournData).isNotEmpty
          ? _extractProofImageUrl(tournData)
          : _extractProofImageUrl(claimProofRow);

      String proofTeamName =
          (tournData?['proof_team_name'] ?? claimProofRow?['team_name'] ?? '')
              .toString()
              .trim();
      if (proofTeamName.contains('[')) {
        proofTeamName = proofTeamName.split('[').first.trim();
      }
      if ((winningTeamId == null || winningTeamId.isEmpty) &&
          proofTeamName.isNotEmpty) {
        try {
          final foundTeam = await SupabaseService.client
              .from('teams')
              .select('id')
              .ilike('name', proofTeamName)
              .maybeSingle();
          if (foundTeam != null) {
            winningTeamId = foundTeam['id']?.toString();
          }
        } catch (_) {}
      }

      final prizePool = (tournData?['prize_pool'] is num)
          ? (tournData!['prize_pool'] as num).toInt()
          : int.tryParse(tournData?['prize_pool']?.toString() ?? '1500') ??
              1500;
      final tournamentTitle = (tournData?['title'] ??
              claimProofRow?['reward_label'] ??
              'Tournament')
          .toString();

      final updateData = <String, dynamic>{
        'proof_status': status,
        'status': status == 'approved' ? 'completed' : 'upcoming',
        if (status == 'approved' &&
            winningTeamId != null &&
            winningTeamId.isNotEmpty)
          'winner_team_id': winningTeamId,
        if (status == 'approved' && resolvedProofUrl.isNotEmpty)
          'proof_url': resolvedProofUrl,
        if (status == 'rejected') 'rejection_reason': cleanRejectReason,
        if (status == 'rejected') 'proof_reject_reason': cleanRejectReason,
        if (status == 'rejected') 'proof_url': null,
      };

      Future<void> runTournamentUpdate(Map<String, dynamic> payload) async {
        var q = SupabaseService.client
            .from('tournaments')
            .update(payload)
            .eq('id', tournamentId);
        if (auth.enforceCreatedByUid != null) {
          q = q.eq('created_by', auth.enforceCreatedByUid!);
        }
        await q;
      }

      try {
        await runTournamentUpdate({
          ...updateData,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        });
      } catch (e) {
        if (TournamentHostService.isPermissionOrRlsError(e)) rethrow;
        try {
          await runTournamentUpdate(updateData);
        } catch (e2) {
          if (TournamentHostService.isPermissionOrRlsError(e2)) rethrow;
          await runTournamentUpdate({
            'proof_status': status,
            'status': status == 'approved' ? 'completed' : 'upcoming',
            if (status == 'approved' &&
                winningTeamId != null &&
                winningTeamId.isNotEmpty)
              'winner_team_id': winningTeamId,
            if (status == 'approved' && resolvedProofUrl.isNotEmpty)
              'proof_url': resolvedProofUrl,
            if (status == 'rejected') 'rejection_reason': cleanRejectReason,
            if (status == 'rejected') 'proof_url': null,
          });
        }
      }

      // Sync tournament_registrations proof_status per team:
      // ONLY the winning team receives 'approved'; other participating teams are marked 'lost'.
      try {
        if (status == 'approved' &&
            winningTeamId != null &&
            winningTeamId.trim().isNotEmpty) {
          final String cleanWinId = winningTeamId.trim();
          final String winUuid = SupabaseService.toUuid(cleanWinId);
          await SupabaseService.client
              .from('tournament_registrations')
              .update({'proof_status': 'approved'})
              .eq('tournament_id', tournamentId)
              .or('team_id.eq.$cleanWinId,team_id.eq.$winUuid');
          try {
            await SupabaseService.client
                .from('tournament_registrations')
                .update({'proof_status': 'lost'})
                .eq('tournament_id', tournamentId)
                .neq('team_id', cleanWinId)
                .neq('team_id', winUuid);
          } catch (_) {}
        } else {
          await SupabaseService.client
              .from('tournament_registrations')
              .update({
                'proof_status': status,
                if (status == 'rejected') 'proof_url': null,
              })
              .eq('tournament_id', tournamentId);
        }
      } catch (_) {}

      // If rejected, also clean up the rejected image from Supabase Storage so the team can re-upload a fresh proof cleanly
      if (status == 'rejected' && resolvedProofUrl.isNotEmpty) {
        unawaited(
          SupabaseService.deleteProofImageFromStorage(resolvedProofUrl)
              .catchError((_) {}),
        );
      }

      // Remove temporary win proof backup record in reward_claims (week_key == 'tourn_proof_$tournamentId')
      // so it is never treated as a 'delivered' reward claim when proof is accepted, or left behind when rejected.
      try {
        final String targetProofWkLower =
            'tourn_proof_$tournamentId'.toLowerCase();
        await SupabaseService.client
            .from('reward_claims')
            .delete()
            .eq('week_key', 'tourn_proof_$tournamentId');
        _lastValidClaims.removeWhere(
          (c) =>
              (c['week_key'] ?? '').toString().trim().toLowerCase() ==
              targetProofWkLower,
        );
        SupabaseService.cachedRewardClaims.removeWhere(
          (c) =>
              (c['week_key'] ?? '').toString().trim().toLowerCase() ==
              targetProofWkLower,
        );
        if (status == 'rejected') {
          await TeamService()
              .revokeUnclaimedTournamentRewardsForRejectedProof(tournamentId);
        }
      } catch (_) {}

      // Immediately update local tournament caches so Under Review UI and badges reflect the approval or rejection
      final String tidLower = tournamentId.trim().toLowerCase();
      for (int i = 0; i < _fetchedTournaments.length; i++) {
        if ((_fetchedTournaments[i]['id'] ?? '')
                .toString()
                .trim()
                .toLowerCase() ==
            tidLower) {
          _fetchedTournaments[i] = {
            ..._fetchedTournaments[i],
            'proof_status': status,
            'status': status == 'approved' ? 'completed' : 'upcoming',
            if (status == 'rejected') 'rejection_reason': cleanRejectReason,
            if (status == 'rejected') 'proof_reject_reason': cleanRejectReason,
            if (status == 'rejected') 'proof_url': null,
            if (status == 'rejected') 'win_proof_url': null,
            if (status == 'rejected') 'proof_image_url': null,
          };
        }
      }
      for (int i = 0; i < SupabaseService.cachedTournaments.length; i++) {
        if ((SupabaseService.cachedTournaments[i]['id'] ?? '')
                .toString()
                .trim()
                .toLowerCase() ==
            tidLower) {
          SupabaseService.cachedTournaments[i] = {
            ...SupabaseService.cachedTournaments[i],
            'proof_status': status,
            'status': status == 'approved' ? 'completed' : 'upcoming',
            if (status == 'rejected') 'rejection_reason': cleanRejectReason,
            if (status == 'rejected') 'proof_reject_reason': cleanRejectReason,
            if (status == 'rejected') 'proof_url': null,
            if (status == 'rejected') 'win_proof_url': null,
            if (status == 'rejected') 'proof_image_url': null,
          };
        }
      }

      final bool isWeeklyRewardMatch =
          TeamService.isWeeklyRewardTournament(tournData);
      final bool isSoloMatch =
          TeamService.isSoloTournament(tournData);

      // Award Tournament Winner: +1 win, +25 points to team & leaderboard (Team/Squad only; never Solo);
      // 1,500 PKR UC/Diamonds claim is unlocked ONLY for Weekly Reward Tournaments.
      if (status == 'approved' &&
          winningTeamId != null &&
          winningTeamId.isNotEmpty) {
        final String resolvedTournamentGame = (tournData?['game'] ??
                tournData?['game_mode'] ??
                tournData?['game_name'] ??
                tournData?['tournament_game'] ??
                claimProofRow?['game_name'] ??
                tournamentTitle)
            .toString();
        await TeamService().awardTournamentWinner(
          tournamentId: tournamentId,
          teamId: winningTeamId,
          prizePool: isWeeklyRewardMatch ? TeamService.weeklyRewardPoolPkr : prizePool,
          tournamentTitle: tournamentTitle,
          gameName: resolvedTournamentGame,
        );
      }

      try {
        final tData = tournData ??
            await SupabaseService.client
                .from('tournaments')
                .select('title, proof_team_name, proof_url')
                .eq('id', tournamentId)
                .maybeSingle();

        if (tData != null || claimProofRow != null) {
          await SupabaseService.logProofHistory(
            username: (tData?['proof_team_name'] ??
                        (proofTeamName.isNotEmpty
                            ? proofTeamName
                            : 'Winning Team'))
                .toString(),
            proofType: (tData?['title'] ?? tournamentTitle).toString(),
            status: status,
            adminName: auth.reviewerLabel,
            tournamentId: tournamentId,
            proofUrl: resolvedProofUrl.isNotEmpty
                ? resolvedProofUrl
                : tData?['proof_url']?.toString(),
            rejectionReason: status == 'rejected' ? cleanRejectReason : null,
          );
        }
      } catch (historyError) {
        debugPrint('Error saving to proof_history: $historyError');
      }

      await _refreshClaims();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              status == 'approved'
                  ? (isSoloMatch
                      ? (isWeeklyRewardMatch
                          ? '✅ Solo Reward Proof Approved! Winner Verified & Payout Unlocked!'
                          : '✅ Solo Tournament Proof Approved! Winner Verified!')
                      : (isWeeklyRewardMatch
                          ? '✅ Reward Tournament Proof Approved! +25 Points & Payout Unlocked!'
                          : '✅ Regular Tournament Proof Approved! +25 Leaderboard Points Awarded!'))
                  : 'Proof Rejected: $cleanRejectReason',
            ),
            backgroundColor: status == 'approved'
                ? const Color(0xFF00FF88)
                : const Color(0xFFFF4655),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              TournamentHostService.formatRlsOrActionError(
                e,
                fallbackAction: status == 'approved'
                    ? 'approve this win proof'
                    : 'reject this win proof',
              ),
            ),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _processingIds.remove('tourn_$tournamentId'));
      }
    }
  }

  Future<void> _showRejectTournamentProofDialog(String tournamentId) async {
    final selectedReason = await WinProofRejectDialog.show(
      context,
      title: 'Reject Win Proof',
    );
    if (selectedReason == null || selectedReason.trim().isEmpty) return;
    await _updateTournamentProofStatus(
      tournamentId,
      'rejected',
      rejectReason: selectedReason,
    );
  }

  /// Picks a delivery proof screenshot from device gallery and uploads to Supabase Storage bucket `reward-proofs`.
  Future<String?> _pickAndUploadClaimDeliveryProof(
    Map<String, dynamic> claim, {
    void Function(void Function())? setDialogState,
    bool persistImmediately = true,
    void Function(String url, Uint8List bytes)? onUploaded,
  }) async {
    final String key = _claimKey(claim);
    final String claimId = (claim['id'] ?? '').toString().trim();
    final String claimCode = (claim['claim_code'] ?? 'RW').toString().trim();

    try {
      final XFile? picked = await _imagePicker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1080,
        maxHeight: 1080,
        imageQuality: 78,
      );
      if (picked == null) return null;

      if (mounted) {
        setState(() => _uploadingProofIds.add(key));
      }
      setDialogState?.call(() {});

      final Uint8List rawBytes = await picked.readAsBytes();
      final Uint8List bytes = await ImageCompressionService.compressBytes(
        rawBytes,
        maxDimension: ImageCompressionService.postMaxDimension,
        quality: ImageCompressionService.defaultQuality,
        maxBytes: ImageCompressionService.postMaxBytes,
      );
      const String ext = 'jpg';
      final String safeCode =
          claimCode.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
      final int ts = DateTime.now().millisecondsSinceEpoch;
      final String storagePath =
          'proofs/tourn_${safeCode.isEmpty ? 'claim' : safeCode}_$ts.$ext';

      await SupabaseService.client.storage.from('reward-proofs').uploadBinary(
            storagePath,
            bytes,
            fileOptions: const FileOptions(
              upsert: true,
              contentType: 'image/jpeg',
              cacheControl: '31536000',
            ),
          );

      final String publicUrl = SupabaseService.client.storage
          .from('reward-proofs')
          .getPublicUrl(storagePath);

      onUploaded?.call(publicUrl, bytes);

      if (persistImmediately) {
        if (mounted) {
          setState(() {
            _uploadedProofUrls[key] = publicUrl;
            _uploadedProofBytes[key] = bytes;
            _upsertLocalClaim({...claim, 'proof_image_url': publicUrl});
          });
        }
        // Persist proof_image_url on the claim record only when uploaded directly from the card
        try {
          if (claimId.isNotEmpty) {
            await SupabaseService.client
                .from('reward_claims')
                .update({'proof_image_url': publicUrl}).eq('id', claimId);
          } else if (claimCode.isNotEmpty) {
            await SupabaseService.client
                .from('reward_claims')
                .update({'proof_image_url': publicUrl}).eq(
                    'claim_code', claimCode);
          }
        } catch (_) {}
      }
      setDialogState?.call(() {});

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content:
                Text('📸 Delivery proof screenshot uploaded successfully!'),
            backgroundColor: Color(0xFF00FF88),
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: 2),
          ),
        );
      }
      return publicUrl;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to upload delivery proof screenshot: $e'),
            backgroundColor: const Color(0xFFFF4655),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return null;
    } finally {
      if (mounted) {
        setState(() => _uploadingProofIds.remove(key));
      }
      setDialogState?.call(() {});
    }
  }

  Future<void> _updateTournamentClaimStatus({
    required Map<String, dynamic> claim,
    required String newStatus,
  }) async {
    final String key = _claimKey(claim);
    if (_processingIds.contains(key)) return;

    final String claimId = (claim['id'] ?? '').toString().trim();
    final String claimCode = (claim['claim_code'] ?? '#RW').toString().trim();
    final String userId = (claim['user_id'] ?? '').toString().trim();
    final String playerUid = (claim['player_uid'] ?? '').toString().trim();
    final String playerIgn = (claim['player_ign'] ?? '').toString().trim();
    final String rawGameName = (claim['game_name'] ?? '').toString().trim();
    final String gameName = _formatGameName(rawGameName);
    final String rawWeekKey = (claim['week_key'] ?? '').toString().trim();
    final String rewardLabel = (claim['reward_label'] ?? '').toString();
    final int shareAmountPkr =
        (claim['share_amount_pkr'] as num?)?.toInt() ?? 375;
    final String existingNote = (claim['admin_note'] ?? '').toString();

    final noteController = TextEditingController(text: existingNote);
    final bool isDelivering = newStatus == 'delivered';
    bool isConfirming = false;
    // Keep proof selection strictly scoped to this delivery — never fall back to previous/history/stale images.
    String dialogProofUrl = (_uploadedProofUrls[key] ?? '').trim();
    Uint8List? dialogProofBytes = _uploadedProofBytes[key];

    final String? adminNote = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final String currentProofUrl = dialogProofUrl;
          final Uint8List? currentProofBytes = dialogProofBytes;
          final bool isUploadingProof = _uploadingProofIds.contains(key);

          return AlertDialog(
            backgroundColor: ThemeService.card,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: isDelivering
                    ? const Color(0xFF00FF88)
                    : const Color(0xFFFF4655),
                width: 1.3,
              ),
            ),
            title: Row(
              children: [
                Icon(
                  isDelivering
                      ? Icons.check_circle_rounded
                      : Icons.cancel_rounded,
                  color: isDelivering
                      ? const Color(0xFF00FF88)
                      : const Color(0xFFFF4655),
                  size: 22,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isDelivering
                        ? 'Deliver Tournament Reward'
                        : 'Reject Tournament Claim',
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
                        Text(
                          'Claim: $claimCode • $gameName',
                          style: const TextStyle(
                            color: Color(0xFFFFD700),
                            fontWeight: FontWeight.w900,
                            fontSize: 12.5,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Player UID: $playerUid${playerIgn.isNotEmpty ? ' ($playerIgn)' : ''}',
                          style: const TextStyle(
                            color: Color(0xFF00FF88),
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Share: ${NumberFormat('#,###').format(shareAmountPkr)} PKR ($rewardLabel)',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontWeight: FontWeight.w600,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (isDelivering) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Delivery Proof Screenshot (Visible to Winning Team Members):',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (currentProofUrl.isNotEmpty ||
                        currentProofBytes != null) ...[
                      GestureDetector(
                        onTap: () => _showFullScreenImageDialog(
                          imageUrl: currentProofUrl,
                          memoryBytes: currentProofBytes,
                          title: 'Delivery Proof • $claimCode',
                          subtitle: 'Player UID: $playerUid',
                        ),
                        child: Container(
                          width: double.infinity,
                          height: 145,
                          decoration: BoxDecoration(
                            color: ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: const Color(0xFF00FF88).withOpacity(0.5),
                            ),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(9),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (currentProofBytes != null)
                                  Image.memory(
                                    currentProofBytes,
                                    fit: BoxFit.cover,
                                  )
                                else
                                  Image.network(
                                    currentProofUrl,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => Center(
                                      child: Text(
                                        'Proof Attached ✓',
                                        style: TextStyle(
                                          color: ThemeService.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ),
                                Positioned(
                                  top: 8,
                                  right: 8,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.black87,
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.check_circle_rounded,
                                              color: Color(0xFF00FF88),
                                              size: 13,
                                            ),
                                            SizedBox(width: 4),
                                            Text(
                                              'Proof Attached',
                                              style: TextStyle(
                                                color: Color(0xFF00FF88),
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      InkWell(
                                        onTap: () {
                                          setDialogState(() {
                                            dialogProofUrl = '';
                                            dialogProofBytes = null;
                                          });
                                        },
                                        borderRadius: BorderRadius.circular(14),
                                        child: Container(
                                          padding: const EdgeInsets.all(4),
                                          decoration: const BoxDecoration(
                                            color: Colors.black87,
                                            shape: BoxShape.circle,
                                          ),
                                          child: const Icon(
                                            Icons.close_rounded,
                                            color: Colors.white,
                                            size: 14,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: isUploadingProof
                            ? null
                            : () => _pickAndUploadClaimDeliveryProof(
                                  claim,
                                  setDialogState: setDialogState,
                                  persistImmediately: false,
                                  onUploaded: (url, bytes) {
                                    dialogProofUrl = url;
                                    dialogProofBytes = bytes;
                                  },
                                ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF38BDF8),
                          side: const BorderSide(color: Color(0xFF38BDF8)),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        icon: isUploadingProof
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Color(0xFF38BDF8),
                                ),
                              )
                            : const Icon(
                                Icons.add_photo_alternate_rounded,
                                size: 18,
                              ),
                        label: Text(
                          isUploadingProof
                              ? 'Uploading Delivery Proof...'
                              : (currentProofUrl.isNotEmpty
                                  ? 'Change Delivery Proof Screenshot'
                                  : 'Upload Delivery Proof Screenshot'),
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: noteController,
                    maxLines: 2,
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 13,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Admin Note (Optional)',
                      hintText: isDelivering
                          ? 'e.g. Tournament UC/Diamonds sent to UID $playerUid'
                          : 'e.g. Invalid Player UID provided',
                      labelStyle: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 12,
                      ),
                      hintStyle: TextStyle(
                        color: ThemeService.textSecondary.withOpacity(0.7),
                        fontSize: 12,
                      ),
                      filled: true,
                      fillColor: ThemeService.cardSecondary,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed:
                    isConfirming ? null : () => Navigator.pop(ctx, null),
                child: Text(
                  'Cancel',
                  style: TextStyle(color: ThemeService.textSecondary),
                ),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: isDelivering
                      ? const Color(0xFF00FF88)
                      : const Color(0xFFFF4655),
                  foregroundColor:
                      isDelivering ? Colors.black : Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: Icon(
                  isDelivering ? Icons.done_all_rounded : Icons.block_rounded,
                  size: 16,
                ),
                label: Text(
                  isDelivering ? 'Confirm Delivered' : 'Confirm Reject',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 12.5,
                  ),
                ),
                onPressed: (isUploadingProof || isConfirming)
                    ? null
                    : () {
                        isConfirming = true;
                        Navigator.pop(ctx, noteController.text.trim());
                      },
              ),
            ],
          );
        },
      ),
    );

    if (adminNote == null) return;
    if (_processingIds.contains(key)) return;

    // Only attach a proof image if explicitly uploaded for this delivery; otherwise keep it null/empty.
    final String finalProofUrl = isDelivering ? dialogProofUrl.trim() : '';

    setState(() => _processingIds.add(key));
    try {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      final Map<String, dynamic> updatePayload = {
        'status': newStatus,
        if (isDelivering) 'delivered_at': nowIso,
        if (adminNote.isNotEmpty) 'admin_note': adminNote,
        if (isDelivering)
          'proof_image_url': finalProofUrl.isNotEmpty ? finalProofUrl : null
        else if (finalProofUrl.isNotEmpty)
          'proof_image_url': finalProofUrl,
      };

      if (claimId.isNotEmpty) {
        await SupabaseService.client
            .from('reward_claims')
            .update(updatePayload)
            .eq('id', claimId);
      } else {
        await SupabaseService.client
            .from('reward_claims')
            .update(updatePayload)
            .eq('claim_code', claimCode);
      }

      _upsertLocalClaim({
        ...claim,
        ...updatePayload,
        if (isDelivering)
          'delivery_proof_url': finalProofUrl.isNotEmpty ? finalProofUrl : null,
      });
      if (isDelivering) {
        TeamService().invalidateWeeklyCaches();
        if (userId.isNotEmpty &&
            rawWeekKey.toLowerCase().startsWith('tourn_') &&
            !rawWeekKey.toLowerCase().startsWith('tourn_proof_')) {
          unawaited(
            SupabaseService.recordPermanentTournamentClaimLock(
              userId: userId,
              weekKey: rawWeekKey,
              gameName: rawGameName,
              claimCode: claimCode,
              teamId: (claim['team_id'] ?? '').toString().trim(),
              teamName: (claim['team_name'] ?? '').toString().trim(),
              playerUid: playerUid,
              playerIgn: playerIgn,
              rewardLabel: rewardLabel,
              shareAmountPkr: shareAmountPkr,
              status: 'delivered',
              deliveredAt: nowIso,
            ),
          );
        }
      }

      if (userId.isNotEmpty) {
        final bool isEligibleWeeklyTournDelivery = !isDelivering ||
            !rawWeekKey.toLowerCase().startsWith('tourn_') ||
            await TeamService.isTournamentIdWeeklyReward(rawWeekKey);
        if (isEligibleWeeklyTournDelivery) {
          try {
            await NotificationService().createNotification(
              userId: userId,
              title: isDelivering
                  ? 'Tournament Reward Delivered! 🏆 ($claimCode)'
                  : 'Tournament Reward Claim Update ($claimCode)',
              body: isDelivering
                  ? 'Reward Sent! آپ کا ٹورنامنٹ ریوارڈ بھیج دیا گیا ہے — براہِ کرم اپنا گیم اکاؤنٹ اور ڈیلیوری پروف چیک کر لیں۔ (Claim: $claimCode • Game UID: $playerUid)'
                  : 'Your tournament reward claim $claimCode status was updated to $newStatus.${adminNote.isNotEmpty ? ' Note: $adminNote' : ''}',
              type: 'reward_claim_$newStatus',
              additionalData: {
                if (claimId.isNotEmpty) 'claim_id': claimId,
                'claim_code': claimCode,
                'player_uid': playerUid,
                if (rawWeekKey.isNotEmpty) 'week_key': rawWeekKey,
                if (rawGameName.isNotEmpty) 'game_name': rawGameName,
                if (finalProofUrl.isNotEmpty) 'proof_image_url': finalProofUrl,
              },
            );
          } catch (_) {}
        }
      }

      if (mounted) {
        setState(() {});
        _refreshClaims();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isDelivering
                  ? '✅ Tournament Claim $claimCode marked as DELIVERED!${finalProofUrl.isNotEmpty ? ' (Delivery Proof Visible to Team)' : ''}'
                  : 'Tournament Claim $claimCode marked as REJECTED.',
            ),
            backgroundColor: isDelivering
                ? const Color(0xFF00FF88)
                : const Color(0xFFFF4655),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error updating tournament reward claim: $e'),
            backgroundColor: const Color(0xFFFF4655),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      // Reset image picker state between deliveries so no previous proof leaks into future actions
      _uploadedProofUrls.remove(key);
      _uploadedProofBytes.remove(key);
      if (mounted) {
        setState(() => _processingIds.remove(key));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchController,
                  onChanged: (val) =>
                      setState(() => _searchQuery = val.trim().toLowerCase()),
                  style:
                      TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                  decoration: InputDecoration(
                    hintText:
                        'Search tournament proofs, teams, claim codes, or UIDs...',
                    hintStyle: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 12.5,
                    ),
                    prefixIcon: const Icon(
                      Icons.rate_review_rounded,
                      color: Color(0xFFFF8A00),
                      size: 18,
                    ),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            icon: Icon(
                              Icons.clear,
                              color: ThemeService.textSecondary,
                              size: 16,
                            ),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _searchQuery = '');
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: ThemeService.card,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: ThemeService.border),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Refresh',
                onPressed: _refreshClaims,
                icon: const Icon(
                  Icons.refresh_rounded,
                  color: Color(0xFF00FF88),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: StreamBuilder<List<Map<String, dynamic>>>(
            stream: SupabaseService.client
                .from('tournaments')
                .stream(primaryKey: ['id'])
                .order('created_at', ascending: false),
            builder: (context, tournSnapshot) {
              return StreamBuilder<List<Map<String, dynamic>>>(
                stream: _claimsStream,
                builder: (context, claimsSnapshot) {
                  if (claimsSnapshot.hasData &&
                      (claimsSnapshot.data!.isNotEmpty ||
                          _lastValidClaims.isEmpty)) {
                    _lastValidClaims = claimsSnapshot.data!
                        .where((c) => !_deletedClaimKeys.contains(_claimKey(c)))
                        .map((c) => Map<String, dynamic>.from(c))
                        .toList();
                  }

                  final rawClaims = (_lastValidClaims.isNotEmpty
                          ? _lastValidClaims
                          : (claimsSnapshot.data ??
                              const <Map<String, dynamic>>[]))
                      .where((c) => !_deletedClaimKeys.contains(_claimKey(c)))
                      .toList();

                  final streamTournaments = tournSnapshot.data ?? [];
                  final Map<String, Map<String, dynamic>> mergedTournamentsMap = {};
                  for (final t in streamTournaments) {
                    final tidRaw = (t['id'] ?? '').toString().trim();
                    final tidKey = tidRaw.toLowerCase();
                    if (tidKey.isNotEmpty) {
                      final pUrl = _extractProofImageUrl(t);
                      mergedTournamentsMap[tidKey] = {
                        ...Map<String, dynamic>.from(t),
                        'id': tidRaw,
                        if (pUrl.isNotEmpty) 'proof_url': pUrl,
                      };
                    }
                  }
                  for (final t in _fetchedTournaments) {
                    final tidRaw = (t['id'] ?? '').toString().trim();
                    final tidKey = tidRaw.toLowerCase();
                    if (tidKey.isEmpty) continue;
                    final existing = mergedTournamentsMap[tidKey];
                    final fetchedProof = _extractProofImageUrl(t);
                    if (existing == null) {
                      mergedTournamentsMap[tidKey] = {
                        ...Map<String, dynamic>.from(t),
                        'id': tidRaw,
                        if (fetchedProof.isNotEmpty) 'proof_url': fetchedProof,
                      };
                    } else {
                      final existingProof = _extractProofImageUrl(existing);
                      mergedTournamentsMap[tidKey] = {
                        ...existing,
                        ...t,
                        'id': (existing['id'] ?? tidRaw).toString().trim(),
                        'proof_url': fetchedProof.isNotEmpty
                            ? fetchedProof
                            : existingProof,
                      };
                    }
                  }

                  // Merge at most ONE team win proof submission record per tournament_id from reward_claims ('tourn_proof_<tid>')
                  // so 1 uploaded win proof always creates strictly 1 review item and 1 proof image.
                  final Set<String> mergedProofClaimTids = <String>{};
                  for (final c in rawClaims) {
                    if (!_isWinProofSubmissionRecord(c)) continue;
                    final String cWk = (c['week_key'] ?? '').toString().trim();
                    if (!cWk.toLowerCase().startsWith('tourn_proof_')) continue;
                    final String tidRaw =
                        cWk.substring('tourn_proof_'.length).trim();
                    final String tidKey = tidRaw.toLowerCase();
                    if (tidKey.isEmpty || !mergedProofClaimTids.add(tidKey)) {
                      continue;
                    }
                    final String cStatus =
                        (c['status'] ?? 'unclaimed').toString().trim().toLowerCase();
                    if (cStatus == 'delivered' ||
                        cStatus == 'approved' ||
                        cStatus == 'completed' ||
                        cStatus == 'rejected' ||
                        cStatus == 'declined') {
                      continue;
                    }
                    final String claimProofUrl = _extractProofImageUrl(c);
                    if (claimProofUrl.isEmpty) continue;
                    final existing = mergedTournamentsMap[tidKey];
                    final String existingStatus =
                        (existing?['status'] ?? '').toString().trim().toLowerCase();
                    final String existingProofStatus =
                        (existing?['proof_status'] ?? '').toString().trim().toLowerCase();
                    if (existingStatus == 'completed' ||
                        existingProofStatus == 'approved' ||
                        existingProofStatus == 'accepted' ||
                        existingProofStatus == 'rejected' ||
                        existingProofStatus == 'declined') {
                      continue;
                    }
                    final String cTeamId = (c['team_id'] ?? '').toString().trim();
                    final String cTeamName = (c['team_name'] ?? '').toString().trim();
                    final String cLeaderName = (c['player_ign'] ?? '').toString().trim();
                    final String cTitle = (c['reward_label'] ?? '').toString().trim();
                    final String cGame = (c['game_name'] ?? '').toString().trim();
                    mergedTournamentsMap[tidKey] = {
                      if (existing != null) ...existing,
                      'id': (existing?['id'] ?? tidRaw).toString().trim(),
                      if ((existing?['title'] ?? '').toString().trim().isEmpty &&
                          cTitle.isNotEmpty)
                        'title': cTitle,
                      if ((existing?['game_mode'] ?? '').toString().trim().isEmpty &&
                          cGame.isNotEmpty)
                        'game_mode': cGame,
                      'proof_url': claimProofUrl.isNotEmpty
                          ? claimProofUrl
                          : _extractProofImageUrl(existing),
                      'proof_status': existingProofStatus.isNotEmpty
                          ? existingProofStatus
                          : 'under_review',
                      if (cTeamId.isNotEmpty &&
                          (existing?['proof_team_id'] ?? '').toString().trim().isEmpty)
                        'proof_team_id': cTeamId,
                      if (cTeamName.isNotEmpty &&
                          (existing?['proof_team_name'] ?? '').toString().trim().isEmpty)
                        'proof_team_name': cTeamName,
                      if (cLeaderName.isNotEmpty &&
                          (existing?['proof_leader_name'] ?? '').toString().trim().isEmpty)
                        'proof_leader_name': cLeaderName,
                      if ((c['redeemed_at'] ??
                                  c['submitted_at'] ??
                                  c['updated_at'] ??
                                  c['created_at'] ??
                                  '')
                              .toString()
                              .trim()
                              .isNotEmpty)
                        'submitted_at': c['redeemed_at'] ??
                            c['submitted_at'] ??
                            c['updated_at'] ??
                            c['created_at'],
                    };
                  }

                  final tournaments = mergedTournamentsMap.values.toList();

                  final pendingTournaments = tournaments.where((t) {
                    final String tidLower =
                        (t['id'] ?? '').toString().trim().toLowerCase();
                    if (tidLower.isNotEmpty &&
                        _deletedWinProofTournamentIds.contains(tidLower)) {
                      return false;
                    }
                    final proofUrl = _extractProofImageUrl(t);
                    final proofStatus = (t['proof_status'] ?? 'pending')
                        .toString()
                        .trim()
                        .toLowerCase();
                    final status = (t['status'] ?? '')
                        .toString()
                        .trim()
                        .toLowerCase();
                    if (proofUrl.isEmpty) return false;
                    if (status == 'completed') return false;
                    if (proofStatus == 'approved' ||
                        proofStatus == 'accepted' ||
                        proofStatus == 'rejected' ||
                        proofStatus == 'declined') {
                      return false;
                    }
                    if (_searchQuery.isNotEmpty) {
                      final title = (t['title'] ?? '').toString().toLowerCase();
                      final teamName =
                          (t['proof_team_name'] ?? '').toString().toLowerCase();
                      final leaderName = (t['proof_leader_name'] ?? '')
                          .toString()
                          .toLowerCase();
                      if (!title.contains(_searchQuery) &&
                          !teamName.contains(_searchQuery) &&
                          !leaderName.contains(_searchQuery)) {
                        return false;
                      }
                    }
                    return true;
                  }).toList();

                  if (tournSnapshot.connectionState ==
                          ConnectionState.waiting &&
                      !tournSnapshot.hasData &&
                      _fetchedTournaments.isEmpty) {
                    return const Center(
                      child: CircularProgressIndicator(
                        color: Color(0xFFFF8A00),
                      ),
                    );
                  }

                  final List<Map<String, dynamic>> weeklyRewardProofs =
                      pendingTournaments
                          .where(TeamService.isWeeklyRewardTournament)
                          .toList();
                  final List<Map<String, dynamic>> regularFreeProofs =
                      pendingTournaments
                          .where((t) => !TeamService.isWeeklyRewardTournament(t))
                          .toList();
                  final bool isDark = ThemeService.isDarkMode;
                  final Color goldAccent = isDark
                      ? const Color(0xFFFFB800)
                      : const Color(0xFFD97706);

                  return ListView(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
                    children: [
                      // ========================================================
                      // PENDING TOURNAMENT WIN PROOFS (UNDER REVIEW)
                      // 1 Proof Upload = Strictly 1 Admin Review Request & 1 Image
                      // ========================================================
                      Row(
                        children: [
                          const Icon(
                            Icons.fact_check_rounded,
                            color: Color(0xFFFF8A00),
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Tournament Win Proofs Under Review (${pendingTournaments.length})',
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.w900,
                                fontSize: 14,
                              ),
                            ),
                          ),
                        ],
                      ),
                      _buildTournamentWinProofBatchBar(pendingTournaments),
                      const SizedBox(height: 10),
                      // ========================================================
                      // HIGHLIGHTED WEEKLY TOURNAMENT REWARD SECTION (PAYOUTS)
                      // ========================================================
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 14),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: isDark
                                ? [
                                    const Color(0xFFFFB800).withOpacity(0.16),
                                    const Color(0xFFFF6B00).withOpacity(0.08),
                                  ]
                                : [
                                    const Color(0xFFFFFBEB),
                                    const Color(0xFFFEF3C7),
                                  ],
                          ),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: goldAccent.withOpacity(0.8),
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
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: goldAccent.withOpacity(0.6),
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
                                        'Weekly Tournament Reward (${weeklyRewardProofs.length})',
                                        style: TextStyle(
                                          color: goldAccent,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 14,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        'Payable reward tournament proofs • Verify before approving reward payout',
                                        style: TextStyle(
                                          color: ThemeService.textSecondary,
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
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: const Text(
                                    'PAYOUT',
                                    style: TextStyle(
                                      color: Colors.black,
                                      fontWeight: FontWeight.w900,
                                      fontSize: 10,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            if (weeklyRewardProofs.isEmpty)
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: ThemeService.card.withOpacity(0.85),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: goldAccent.withOpacity(0.32),
                                  ),
                                ),
                                child: Text(
                                  'No Weekly Tournament Reward proofs waiting for review right now.',
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 11.8,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              )
                            else
                              ...weeklyRewardProofs.map(
                                (t) => _buildTournamentProofReviewCard(
                                  t,
                                  isWeeklyRewardHighlighted: true,
                                ),
                              ),
                          ],
                        ),
                      ),
                      // ========================================================
                      // REGULAR / FREE DAILY TOURNAMENT PROOFS (POINTS ONLY)
                      // ========================================================
                      Row(
                        children: [
                          Icon(
                            Icons.sports_esports_rounded,
                            color: ThemeService.textSecondary,
                            size: 17,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              'Regular / Free Tournament Proofs (${regularFreeProofs.length})',
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.w900,
                                fontSize: 13.2,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF38BDF8).withOpacity(0.14),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Text(
                              'FREE • NO PAYOUT',
                              style: TextStyle(
                                color: Color(0xFF38BDF8),
                                fontSize: 9.8,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (regularFreeProofs.isEmpty)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 16,
                          ),
                          decoration: BoxDecoration(
                            color: ThemeService.card,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: ThemeService.border),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.check_circle_outline_rounded,
                                color: Color(0xFF00FF88),
                                size: 22,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'No pending regular / free tournament win proofs awaiting review.',
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        ...regularFreeProofs.map(
                          (t) => _buildTournamentProofReviewCard(
                            t,
                            isWeeklyRewardHighlighted: false,
                          ),
                        ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  bool _hasClaimAnyProof(Map<String, dynamic> claim) {
    final String key = _claimKey(claim);
    final String proofUrl =
        _uploadedProofUrls[key] ?? _extractProofImageUrl(claim);
    final Uint8List? proofBytes = _uploadedProofBytes[key];
    return proofUrl.isNotEmpty || proofBytes != null;
  }

  Future<void> _confirmAndBatchDeleteWinProofs(
    List<Map<String, dynamic>> targetTournaments, {
    required String actionLabel,
  }) async {
    if (targetTournaments.isEmpty || _isBatchDeletingWinProofs) return;

    final auth = await TournamentHostService.instance
        .verifyAdminCanReviewAnyProof();
    if (!auth.allowed) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              auth.errorMessage ??
                  'Permission denied: Only an Admin can manage win proofs.',
            ),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
      return;
    }

    if (!mounted) return;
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
                '$actionLabel (${targetTournaments.length} Request(s))?',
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
          'Permanently delete ${targetTournaments.length} tournament win proof request(s) and remove any attached proof images from Supabase Storage?',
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
              'Delete ${targetTournaments.length} Request(s)',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() {
      _isBatchDeletingWinProofs = true;
      for (final t in targetTournaments) {
        final String tid = (t['id'] ?? '').toString().trim();
        if (tid.isNotEmpty) {
          _deletedWinProofTournamentIds.add(tid.toLowerCase());
          _selectedWinProofTournamentIds.remove(tid);
        }
        for (int i = 0; i < _fetchedTournaments.length; i++) {
          if ((_fetchedTournaments[i]['id'] ?? '').toString().trim() == tid) {
            _fetchedTournaments[i] = {
              ..._fetchedTournaments[i],
              'proof_url': null,
              'win_proof_url': null,
              'proof_image_url': null,
              'proof_status': 'none',
            };
          }
        }
      }
      final Set<String> deletedProofWks = targetTournaments
          .map((t) => 'tourn_proof_${(t['id'] ?? '').toString().trim().toLowerCase()}')
          .toSet();
      for (final c in _lastValidClaims) {
        final String wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
        if (deletedProofWks.contains(wk)) {
          _deletedClaimKeys.add(_claimKey(c));
        }
      }
      _lastValidClaims.removeWhere((c) {
        final String wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
        return deletedProofWks.contains(wk);
      });
    });
    try {
      await SupabaseService.batchDeleteTournamentWinProofRequests(
        targetTournaments,
      );
      if (mounted) {
        setState(() {
          _lastValidClaims = SupabaseService.cachedRewardClaims
              .where((c) => !_deletedClaimKeys.contains(_claimKey(c)))
              .map((c) => Map<String, dynamic>.from(c))
              .toList();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '🗑️ Deleted ${targetTournaments.length} win proof request(s) and cleaned up storage.',
            ),
            backgroundColor: const Color(0xFF00FF88),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isBatchDeletingWinProofs = false);
      }
    }
  }

  Future<void> _confirmAndBatchDeleteClaimRequests(
    List<Map<String, dynamic>> targetClaims, {
    required String actionLabel,
  }) async {
    if (targetClaims.isEmpty || _isBatchDeletingClaimProofs) return;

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

    final Set<String> extraUrls = <String>{};
    final Set<String> targetKeys = <String>{};
    for (final c in targetClaims) {
      final String k = _claimKey(c);
      targetKeys.add(k);
      final String u = _uploadedProofUrls[k] ?? '';
      if (u.isNotEmpty) extraUrls.add(u);
    }

    setState(() {
      _isBatchDeletingClaimProofs = true;
      for (final k in targetKeys) {
        _deletedClaimKeys.add(k);
        _selectedClaimProofKeys.remove(k);
        _uploadedProofUrls.remove(k);
        _uploadedProofBytes.remove(k);
      }
      _lastValidClaims.removeWhere((item) => targetKeys.contains(_claimKey(item)));
    });
    try {
      if (extraUrls.isNotEmpty) {
        await SupabaseService.batchDeleteProofImagesFromStorage(extraUrls);
      }
      await SupabaseService.batchDeleteRewardClaimRequests(targetClaims);

      if (mounted) {
        setState(() {
          _lastValidClaims.removeWhere((item) => targetKeys.contains(_claimKey(item)));
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '🗑️ Deleted ${targetClaims.length} claim request(s) (permanent tournament claim locks preserved).',
            ),
            backgroundColor: const Color(0xFF00FF88),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isBatchDeletingClaimProofs = false);
      }
    }
  }

  Future<void> _confirmAndBatchDeleteClaimProofs(
    List<Map<String, dynamic>> targetClaims, {
    required String actionLabel,
  }) async {
    if (targetClaims.isEmpty || _isBatchDeletingClaimProofs) return;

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
          'Permanently delete ${targetClaims.length} proof image(s) from Supabase Storage in batch? Claim records will remain intact.',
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

    setState(() => _isBatchDeletingClaimProofs = true);
    try {
      final Set<String> extraUrls = <String>{};
      final List<Map<String, dynamic>> matchedTournaments = [];
      for (final c in targetClaims) {
        final String k = _claimKey(c);
        final String u = _uploadedProofUrls[k] ?? '';
        if (u.isNotEmpty) extraUrls.add(u);
        final Map<String, dynamic>? matchedTourn =
            _findMatchingTournamentForClaim(c);
        if (matchedTourn != null) {
          matchedTournaments.add(matchedTourn);
        }
      }
      if (extraUrls.isNotEmpty) {
        await SupabaseService.batchDeleteProofImagesFromStorage(extraUrls);
      }
      if (matchedTournaments.isNotEmpty) {
        await SupabaseService.batchDeleteTournamentWinProofImagesOnly(
          matchedTournaments,
        );
      }
      await SupabaseService.batchDeleteClaimProofImagesOnly(targetClaims);

      if (mounted) {
        setState(() {
          for (final c in targetClaims) {
            final String k = _claimKey(c);
            _selectedClaimProofKeys.remove(k);
            _uploadedProofUrls.remove(k);
            _uploadedProofBytes.remove(k);
            _upsertLocalClaim({
              ...c,
              'proof_image_url': null,
            });
          }
          for (final mt in matchedTournaments) {
            final String tid = (mt['id'] ?? '').toString().trim();
            for (int i = 0; i < _fetchedTournaments.length; i++) {
              if ((_fetchedTournaments[i]['id'] ?? '').toString().trim() ==
                  tid) {
                _fetchedTournaments[i] = {
                  ..._fetchedTournaments[i],
                  'proof_url': null,
                  'win_proof_url': null,
                  'proof_image_url': null,
                };
              }
            }
          }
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
        setState(() => _isBatchDeletingClaimProofs = false);
      }
    }
  }

  Widget _buildTournamentWinProofBatchBar(
    List<Map<String, dynamic>> pendingTournaments,
  ) {
    if (pendingTournaments.isEmpty || !_isAdminReviewer) {
      return const SizedBox.shrink();
    }

    final Set<String> allIds = pendingTournaments
        .map((t) => (t['id'] ?? '').toString().trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    final List<Map<String, dynamic>> selectedItems = pendingTournaments
        .where((t) => _selectedWinProofTournamentIds
            .contains((t['id'] ?? '').toString().trim()))
        .toList();
    final bool allSelected =
        allIds.isNotEmpty && selectedItems.length == allIds.length;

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
                  'Win Proof Requests: ${pendingTournaments.length} total • ${selectedItems.length} selected',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 11.5,
                  ),
                ),
              ),
              if (_isBatchDeletingWinProofs)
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
                onPressed: _isBatchDeletingWinProofs
                    ? null
                    : () {
                        setState(() {
                          if (allSelected) {
                            _selectedWinProofTournamentIds.removeAll(allIds);
                          } else {
                            _selectedWinProofTournamentIds.addAll(allIds);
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
                      : 'Select All (${pendingTournaments.length})',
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
                onPressed: _isBatchDeletingWinProofs
                    ? null
                    : () {
                        setState(() {
                          _selectedWinProofTournamentIds.removeAll(allIds);
                          for (final t in pendingTournaments.take(10)) {
                            final String tid =
                                (t['id'] ?? '').toString().trim();
                            if (tid.isNotEmpty) {
                              _selectedWinProofTournamentIds.add(tid);
                            }
                          }
                        });
                      },
                icon: const Icon(Icons.filter_9_plus_rounded, size: 14),
                label: Text(
                  'Select 10 (${pendingTournaments.length < 10 ? pendingTournaments.length : 10})',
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
                  onPressed: _isBatchDeletingWinProofs
                      ? null
                      : () => _confirmAndBatchDeleteWinProofs(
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
                onPressed: _isBatchDeletingWinProofs
                    ? null
                    : () => _confirmAndBatchDeleteWinProofs(
                          pendingTournaments,
                          actionLabel: 'Delete All Win Proof Requests',
                        ),
                icon: const Icon(Icons.delete_sweep_rounded, size: 14),
                label: Text(
                  'Delete All (${pendingTournaments.length})',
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

  Widget _buildClaimProofBatchBar(List<Map<String, dynamic>> filteredClaims) {
    if (filteredClaims.isEmpty) return const SizedBox.shrink();

    final List<Map<String, dynamic>> itemsWithProof =
        filteredClaims.where(_hasClaimAnyProof).toList();
    final Set<String> allKeys = filteredClaims.map(_claimKey).toSet();
    final List<Map<String, dynamic>> selectedItems = filteredClaims
        .where((c) => _selectedClaimProofKeys.contains(_claimKey(c)))
        .toList();
    final bool allSelected =
        allKeys.isNotEmpty && selectedItems.length == allKeys.length;

    return Container(
      margin: const EdgeInsets.only(top: 10),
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
                  'Claim Requests: ${filteredClaims.length} total (${itemsWithProof.length} with images) • ${selectedItems.length} selected',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 11.5,
                  ),
                ),
              ),
              if (_isBatchDeletingClaimProofs)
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
                onPressed: _isBatchDeletingClaimProofs
                    ? null
                    : () {
                        setState(() {
                          if (allSelected) {
                            _selectedClaimProofKeys.removeAll(allKeys);
                          } else {
                            _selectedClaimProofKeys.addAll(allKeys);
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
                      : 'Select All (${filteredClaims.length})',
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
                onPressed: _isBatchDeletingClaimProofs
                    ? null
                    : () {
                        setState(() {
                          _selectedClaimProofKeys.removeAll(allKeys);
                          for (final c in filteredClaims.take(10)) {
                            _selectedClaimProofKeys.add(_claimKey(c));
                          }
                        });
                      },
                icon: const Icon(Icons.filter_9_plus_rounded, size: 14),
                label: Text(
                  'Select 10 (${filteredClaims.length < 10 ? filteredClaims.length : 10})',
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
                  onPressed: _isBatchDeletingClaimProofs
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
                onPressed: _isBatchDeletingClaimProofs
                    ? null
                    : () => _confirmAndBatchDeleteClaimRequests(
                          filteredClaims,
                          actionLabel: 'Delete All Listed Requests',
                        ),
                icon: const Icon(Icons.delete_sweep_rounded, size: 14),
                label: Text(
                  'Delete All (${filteredClaims.length})',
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
                  onPressed: _isBatchDeletingClaimProofs
                      ? null
                      : () => _confirmAndBatchDeleteClaimProofs(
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

  Widget _buildStatusFilterChip(String label, String key, Color color) {
    final bool isSelected = _claimStatusFilter == key;
    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      onSelected: (_) => setState(() => _claimStatusFilter = key),
      selectedColor: color.withOpacity(0.2),
      backgroundColor: ThemeService.card,
      labelStyle: TextStyle(
        color: isSelected ? color : ThemeService.textSecondary,
        fontWeight: FontWeight.bold,
        fontSize: 12,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: isSelected ? color : ThemeService.border,
          width: isSelected ? 1.4 : 1.0,
        ),
      ),
    );
  }

  Widget _buildTournamentProofReviewCard(
    Map<String, dynamic> t, {
    bool? isWeeklyRewardHighlighted,
  }) {
    final bool isWeeklyReward =
        isWeeklyRewardHighlighted ?? TeamService.isWeeklyRewardTournament(t);
    final bool isDark = ThemeService.isDarkMode;
    final Color cardAccent = isWeeklyReward
        ? (isDark ? const Color(0xFFFFB800) : const Color(0xFFD97706))
        : const Color(0xFFFF8A00);
    final String id = (t['id'] ?? '').toString().trim();
    final String title = (t['title'] ?? 'Tournament Match').toString();
    final String gameName =
        _formatGameName((t['game_name'] ?? t['game'] ?? t['game_mode'] ?? '').toString());
    final String teamId =
        (t['proof_team_id'] ?? t['submitted_team_id'] ?? t['winner_team_id'] ?? '')
            .toString()
            .trim();
    final TeamModel? cachedTeam =
        teamId.isNotEmpty ? TeamService().getCachedTeam(teamId) : null;
    final String rawTeamName =
        (t['proof_team_name'] ?? cachedTeam?.name ?? 'Submitted Squad')
            .toString()
            .trim();
    final String rawTeamTag =
        (t['proof_team_tag'] ?? cachedTeam?.tag ?? '').toString().trim();
    final String teamDisplay = rawTeamTag.isNotEmpty &&
            !rawTeamName.contains('[$rawTeamTag]')
        ? '$rawTeamName [$rawTeamTag]'
        : rawTeamName;
    final String leaderName =
        (t['proof_leader_name'] ?? t['submitted_by'] ?? cachedTeam?.leaderName ?? 'Team Leader')
            .toString()
            .trim();
    final String proofUrl = _extractProofImageUrl(t);
    final bool isBusy = _processingIds.contains('tourn_$id');
    final bool isProofSelected =
        id.isNotEmpty && _selectedWinProofTournamentIds.contains(id);

    final String dateText = SupabaseService.formatSubmissionDateTime(
      t,
      keys: const [
        'submitted_at',
        'win_proof_submitted_at',
        'proof_submitted_at',
        'redeemed_at',
        'updated_at',
        'created_at',
      ],
      fallback: 'Recently Submitted',
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isWeeklyReward
            ? (isDark ? const Color(0xFF1E1A10) : const Color(0xFFFFFDF5))
            : ThemeService.card,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: isProofSelected
              ? const Color(0xFFFF4655)
              : cardAccent.withOpacity(isWeeklyReward ? 0.85 : 0.45),
          width: isProofSelected ? 1.6 : (isWeeklyReward ? 1.4 : 1.1),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 7),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: isWeeklyReward
                  ? cardAccent.withOpacity(0.18)
                  : const Color(0xFF38BDF8).withOpacity(0.10),
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                color: isWeeklyReward
                    ? cardAccent.withOpacity(0.65)
                    : const Color(0xFF38BDF8).withOpacity(0.35),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  isWeeklyReward
                      ? Icons.workspace_premium_rounded
                      : Icons.sports_esports_rounded,
                  size: 13.5,
                  color: isWeeklyReward ? cardAccent : const Color(0xFF38BDF8),
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    isWeeklyReward
                        ? 'WEEKLY TOURNAMENT REWARD • ${TeamService.getTournamentRewardDisplayLabel(t, compact: true, includePoints: false)}'
                        : 'REGULAR / FREE TOURNAMENT • POINTS ONLY (NO PAYOUT)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isWeeklyReward ? cardAccent : const Color(0xFF38BDF8),
                      fontWeight: FontWeight.w900,
                      fontSize: 10,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (id.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 3, right: 6),
                  child: SizedBox(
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
                            _selectedWinProofTournamentIds.add(id);
                          } else {
                            _selectedWinProofTournamentIds.remove(id);
                          }
                        });
                      },
                    ),
                  ),
                ),
              ],
              Container(
                padding: const EdgeInsets.all(6.5),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF8A00).withOpacity(0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.emoji_events_rounded,
                  color: Color(0xFFFF8A00),
                  size: 17,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 1.5),
                    Text(
                      'Team: $teamDisplay • $gameName',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF00FF88),
                        fontWeight: FontWeight.w800,
                        fontSize: 11.2,
                      ),
                    ),
                    const SizedBox(height: 1.5),
                    Text(
                      'By: $leaderName • $dateText',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF38BDF8),
                        fontSize: 10.4,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF8A00).withOpacity(0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'REVIEW ⏳',
                  style: TextStyle(
                    color: Color(0xFFFF8A00),
                    fontSize: 9.2,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (proofUrl.isNotEmpty) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  children: [
                    Icon(
                      Icons.add_photo_alternate_rounded,
                      color: Color(0xFFFF8A00),
                      size: 15,
                    ),
                    SizedBox(width: 5),
                    Text(
                      'Uploaded Win Proof Screenshot:',
                      style: TextStyle(
                        color: Color(0xFFFF8A00),
                        fontWeight: FontWeight.w800,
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
                      : () => _confirmAndDeleteWinProofImageOnly(t),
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
              onTap: () => _showFullScreenImageDialog(
                imageUrl: proofUrl,
                title: 'Win Proof • $title',
                subtitle: 'Team: $teamDisplay (Submitted by $leaderName)',
              ),
              child: Container(
                width: double.infinity,
                height: 118,
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: const Color(0xFFFF8A00).withOpacity(0.45),
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CachedNetworkImage(
                        key: ValueKey('win_proof_${id}_$proofUrl'),
                        imageUrl: proofUrl,
                        fit: BoxFit.cover,
                        placeholder: (_, __) => Container(
                          color: ThemeService.cardSecondary,
                          child: const Center(
                            child: CircularProgressIndicator(
                              color: Color(0xFF00FF88),
                            ),
                          ),
                        ),
                        errorWidget: (_, __, ___) => Container(
                          color: ThemeService.cardSecondary,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(
                                Icons.broken_image_rounded,
                                color: Colors.grey,
                                size: 30,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Tap to inspect proof URL',
                                style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black87,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.zoom_out_map_rounded,
                                color: Color(0xFF00FF88),
                                size: 13,
                              ),
                              SizedBox(width: 4),
                              Text(
                                'Tap to View Full Screen',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 10.5,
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
            const SizedBox(height: 8),
          ] else ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: ThemeService.cardSecondary,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: ThemeService.border),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.image_not_supported_outlined,
                    color: Colors.orangeAccent,
                    size: 16,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Proof image URL not available for this submission.',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_isAdminReviewer)
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed:
                        isBusy ? null : () => _showRejectTournamentProofDialog(id),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFFF4655),
                      side: const BorderSide(color: Color(0xFFFF4655)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      minimumSize: const Size(0, 34),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.close_rounded, size: 15),
                    label: const Text(
                      'Reject Proof',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.2),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: isBusy
                        ? null
                        : () => _updateTournamentProofStatus(id, 'approved'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF00FF88),
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      minimumSize: const Size(0, 34),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: isBusy
                        ? const SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.black,
                            ),
                          )
                        : const Icon(Icons.verified_rounded, size: 15),
                    label: Text(
                      TeamService.isSoloTournament(t)
                          ? 'Approve Win'
                          : 'Approve (+25 Pts)',
                      style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11.2),
                    ),
                  ),
                ),
              ],
            )
          else
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: const Color(0xFF38BDF8).withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: const Color(0xFF38BDF8).withOpacity(0.35),
                ),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 14,
                    color: Color(0xFF38BDF8),
                  ),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Only Admin accounts can approve or reject win proofs.',
                      style: TextStyle(
                        color: Color(0xFF38BDF8),
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTournamentClaimCard(Map<String, dynamic> claim) {
    final String key = _claimKey(claim);
    final String claimCode = (claim['claim_code'] ?? '#RW').toString();
    final String rawGame = (claim['game_name'] ?? 'pubg_mobile').toString();
    final String gameLabel = _formatGameName(rawGame);
    final String playerUid = (claim['player_uid'] ?? 'N/A').toString();
    final String playerIgn = (claim['player_ign'] ?? '').toString();
    final String teamName =
        (claim['team_name'] ?? 'Winning Team').toString();
    final String rewardLabel = (claim['reward_label'] ?? '').toString();
    final int shareAmountPkr =
        (claim['share_amount_pkr'] as num?)?.toInt() ?? 375;
    final String status = _normalizeClaimStatus(claim['status']);
    final String adminNote = (claim['admin_note'] ?? '').toString();
    final String proofUrl = _uploadedProofUrls[key] ??
        _extractProofImageUrl(claim);
    final Uint8List? proofBytes = _uploadedProofBytes[key];

    final bool isDelivered = status == 'delivered';
    final bool isRejected = status == 'rejected';
    final bool isProcessing = _processingIds.contains(key);
    final bool isUploadingProof = _uploadingProofIds.contains(key);
    final bool isProofSelected = _selectedClaimProofKeys.contains(key);

    final Color statusColor = isDelivered
        ? const Color(0xFF00FF88)
        : (isRejected ? const Color(0xFFFF4655) : const Color(0xFFFFB800));

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isProofSelected
              ? const Color(0xFFFF4655)
              : statusColor.withOpacity(0.5),
          width: isProofSelected ? 1.8 : 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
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
                        _selectedClaimProofKeys.add(key);
                      } else {
                        _selectedClaimProofKeys.remove(key);
                      }
                    });
                  },
                ),
              ),
              const SizedBox(width: 6),
              InkWell(
                onTap: () => _copyToClipboard(claimCode, 'Claim Code'),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFD700).withOpacity(0.15),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: const Color(0xFFFFD700).withOpacity(0.45),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        claimCode,
                        style: const TextStyle(
                          color: Color(0xFFFFD700),
                          fontWeight: FontWeight.w900,
                          fontSize: 11.5,
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(
                        Icons.copy_rounded,
                        size: 12,
                        color: Color(0xFFFFD700),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '🏆 $teamName • $gameLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: statusColor.withOpacity(0.45)),
                ),
                child: Text(
                  isDelivered
                      ? 'DELIVERED ✅'
                      : (isRejected ? 'REJECTED ❌' : 'PENDING ⏳'),
                  style: TextStyle(
                    color: statusColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 10,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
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
                    Expanded(
                      child: Text(
                        'Player UID: $playerUid${playerIgn.isNotEmpty ? ' ($playerIgn)' : ''}',
                        style: const TextStyle(
                          color: Color(0xFF00FF88),
                          fontWeight: FontWeight.w900,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                    InkWell(
                      onTap: () => _copyToClipboard(playerUid, 'Player UID'),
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
                const SizedBox(height: 4),
                Text(
                  'Tournament Share: ${NumberFormat('#,###').format(shareAmountPkr)} PKR • $rewardLabel',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 11.8,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    const Icon(
                      Icons.schedule_rounded,
                      size: 13,
                      color: Color(0xFF38BDF8),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        'Submitted: ${SupabaseService.formatSubmissionDateTime(claim, keys: const ['redeemed_at', 'submitted_at', 'claimed_at', 'created_at', 'updated_at'], fallback: 'Recently')}',
                        style: const TextStyle(
                          color: Color(0xFF38BDF8),
                          fontSize: 11.2,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                if (isDelivered &&
                    SupabaseService.parseTimestampToLocal(
                          claim['delivered_at'],
                        ) !=
                        null) ...[
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      const Icon(
                        Icons.verified_rounded,
                        size: 13,
                        color: Color(0xFF00FF88),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          'Delivered: ${SupabaseService.formatSubmissionDateTime(claim, keys: const ['delivered_at'])}',
                          style: const TextStyle(
                            color: Color(0xFF00FF88),
                            fontSize: 11.2,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (adminNote.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Admin Note: $adminNote',
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 11,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (proofUrl.isNotEmpty || proofBytes != null) ...[
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  children: [
                    Icon(
                      Icons.verified_rounded,
                      color: Color(0xFF00FF88),
                      size: 15,
                    ),
                    SizedBox(width: 5),
                    Text(
                      'Admin Delivery Proof Screenshot:',
                      style: TextStyle(
                        color: Color(0xFF00FF88),
                        fontWeight: FontWeight.w800,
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
                  onPressed: isProcessing
                      ? null
                      : () => _confirmAndDeleteClaimProofImageOnly(claim),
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
            const SizedBox(height: 5),
            GestureDetector(
              onTap: () => _showFullScreenImageDialog(
                imageUrl: proofUrl,
                memoryBytes: proofBytes,
                title: 'Delivery Proof • $claimCode',
                subtitle: 'Player UID: $playerUid ($teamName)',
              ),
              child: Container(
                width: double.infinity,
                height: 135,
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0xFF00FF88).withOpacity(0.5),
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (proofBytes != null)
                        Image.memory(proofBytes, fit: BoxFit.cover)
                      else
                        CachedNetworkImage(
                          imageUrl: proofUrl,
                          fit: BoxFit.cover,
                          errorWidget: (_, __, ___) => Center(
                            child: Text(
                              'Delivery Proof Attached ✓',
                              style: TextStyle(
                                color: ThemeService.textPrimary,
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
                                Icons.zoom_out_map_rounded,
                                color: Color(0xFF00FF88),
                                size: 12,
                              ),
                              SizedBox(width: 4),
                              Text(
                                'Tap to View Delivery Proof',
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
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: isUploadingProof
                      ? null
                      : () => _pickAndUploadClaimDeliveryProof(claim),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF38BDF8),
                    side: const BorderSide(color: Color(0xFF38BDF8)),
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                  icon: isUploadingProof
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Color(0xFF38BDF8),
                          ),
                        )
                      : const Icon(Icons.add_photo_alternate_rounded, size: 16),
                  label: Text(
                    isUploadingProof
                        ? 'Uploading...'
                        : (proofUrl.isNotEmpty
                            ? 'Change Proof'
                            : 'Upload Proof'),
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 11.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                onPressed: isProcessing
                    ? null
                    : () => _confirmAndDeleteDeliveredClaim(claim),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFF4655),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
                icon: isProcessing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.delete_forever_rounded, size: 16),
                label: const Text(
                  'Delete',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11.5,
                  ),
                ),
              ),
              if (!isDelivered) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: isProcessing
                        ? null
                        : () => _updateTournamentClaimStatus(
                              claim: claim,
                              newStatus: 'delivered',
                            ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF00FF88),
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                    icon: const Icon(Icons.done_all_rounded, size: 16),
                    label: const Text(
                      'Mark Delivered',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ),
              ],
              if (!isRejected && !isDelivered) ...[
                const SizedBox(width: 6),
                IconButton(
                  tooltip: 'Reject Claim',
                  onPressed: isProcessing
                      ? null
                      : () => _updateTournamentClaimStatus(
                            claim: claim,
                            newStatus: 'rejected',
                          ),
                  icon: const Icon(
                    Icons.cancel_outlined,
                    color: Color(0xFFFF4655),
                    size: 20,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}