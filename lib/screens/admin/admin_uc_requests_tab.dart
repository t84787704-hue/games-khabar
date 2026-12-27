// ===============================================================================
// ADMIN REWARD CLAIMS & UC REQUESTS TAB — Connected to public.reward_claims
// Supports Delivery Proof Screenshot Upload to 'reward-proofs' Storage Bucket
// File: lib/screens/admin/admin_uc_requests_tab.dart
// ===============================================================================

import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/image_compression_service.dart';
import '../../services/notification_service.dart';
import '../../services/supabase_service.dart';
import '../../services/team_service.dart';
import '../../services/theme_service.dart';
import 'admin_topup_logos_tab.dart';

class AdminUcRequestsTab extends StatefulWidget {
  const AdminUcRequestsTab({super.key});

  @override
  State<AdminUcRequestsTab> createState() => AdminUcRequestsTabState();
}

class AdminUcRequestsTabState extends State<AdminUcRequestsTab> {
  final TextEditingController _searchController = TextEditingController();
  final ImagePicker _imagePicker = ImagePicker();
  String _searchQuery = '';
  String _statusFilter = 'new_request'; // 'new_request', 'pending', 'delivered', 'rejected', 'all'
  final Set<String> _processingIds = {};
  final Set<String> _uploadingProofIds = {};
  final Set<String> _movedToPendingIds = {};
  final Map<String, String> _uploadedProofUrls = {};
  final Map<String, Uint8List> _uploadedProofBytes = {};
  late Stream<List<Map<String, dynamic>>> _claimsStream;
  List<Map<String, dynamic>> _lastValidClaims = [];
  bool _isRefreshing = false;
  final Set<String> _selectedProofKeys = <String>{};
  final Set<String> _deletedClaimKeys = <String>{};
  bool _isBatchDeletingProofs = false;

  @override
  void initState() {
    super.initState();
    _lastValidClaims = List<Map<String, dynamic>>.from(SupabaseService.cachedRewardClaims);
    _claimsStream = SupabaseService.getRealtimeRewardClaims();
    _refreshClaimsNow();
  }

  Future<void> _refreshClaimsNow() async {
    if (_isRefreshing) return;
    _isRefreshing = true;
    try {
      final fresh = await SupabaseService.fetchRewardClaims(forceRefresh: true);
      if (mounted && (fresh.isNotEmpty || _lastValidClaims.isEmpty)) {
        setState(() {
          _lastValidClaims = List<Map<String, dynamic>>.from(fresh);
        });
      }
    } catch (_) {
    } finally {
      _isRefreshing = false;
    }
  }

  bool _isUnclaimedPlaceholder(Map<String, dynamic> claim) {
    final rawStatus = (claim['status'] ?? '').toString().trim().toLowerCase();
    final rawUid = (claim['player_uid'] ?? '').toString().trim().toUpperCase();
    return rawStatus == 'unclaimed' && (rawUid.isEmpty || rawUid == 'UNCLAIMED');
  }

  bool _isTournamentRewardClaim(Map<String, dynamic> claim) {
    if (TeamService.isTournamentRewardClaimRow(claim)) return true;
    final String weekKey =
        (claim['week_key'] ?? '').toString().trim().toLowerCase();
    final String rewardLabel =
        (claim['reward_label'] ?? '').toString().trim().toLowerCase();
    return weekKey.startsWith('tourn_') || rewardLabel.contains('tournament');
  }

  String _normalizeStatus(dynamic raw) {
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
    if (s.contains('deliver') || s == 'approved' || s == 'completed' || s == 'sent') {
      return 'delivered';
    }
    if (s.contains('reject') || s == 'declined' || s == 'cancelled') {
      return 'rejected';
    }
    return s;
  }

  bool _isNewIncomingRequest(Map<String, dynamic> claim) {
    if (_isUnclaimedPlaceholder(claim)) return false;
    final String normalized = _normalizeStatus(claim['status']);
    if (normalized != 'pending') return false;
    final String key = _claimKey(claim);
    if (_movedToPendingIds.contains(key)) return false;
    final String rawStatus = (claim['status'] ?? '').toString().trim().toLowerCase();
    if (rawStatus == 'processing') return false;
    final String adminNote = (claim['admin_note'] ?? '').toString().toLowerCase();
    if (adminNote.contains('[pending]') || adminNote.contains('[reviewed]')) {
      return false;
    }
    return true;
  }

  void _moveNewRequestToPending(Map<String, dynamic> claim) {
    final String key = _claimKey(claim);
    setState(() {
      _movedToPendingIds.add(key);
    });
    if (!mounted) return;
    final String claimCode = (claim['claim_code'] ?? '#RW').toString().trim();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('⏳ Request $claimCode moved to Pending queue.'),
        backgroundColor: const Color(0xFFFFB800),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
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

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _claimKey(Map<String, dynamic> claim) {
    final id = (claim['id'] ?? '').toString().trim();
    if (id.isNotEmpty) return id;
    return (claim['claim_code'] ?? '').toString().trim();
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

  String _getMimeType(String ext) {
    switch (ext.toLowerCase()) {
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'gif':
        return 'image/gif';
      default:
        return 'image/jpeg';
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

  /// Picks a proof screenshot from device gallery and uploads to Supabase Storage bucket `reward-proofs`.
  Future<String?> _pickAndUploadProofScreenshot(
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
      final String safeCode = claimCode.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
      final int ts = DateTime.now().millisecondsSinceEpoch;
      final String storagePath = 'proofs/${safeCode.isEmpty ? 'claim' : safeCode}_$ts.$ext';

      await SupabaseService.client.storage.from('reward-proofs').uploadBinary(
            storagePath,
            bytes,
            fileOptions: FileOptions(
              upsert: true,
              contentType: _getMimeType(ext),
              cacheControl: '31536000',
            ),
          );

      final String publicUrl =
          SupabaseService.client.storage.from('reward-proofs').getPublicUrl(storagePath);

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
                .update({'proof_image_url': publicUrl}).eq('claim_code', claimCode);
          }
        } catch (_) {}
      }
      setDialogState?.call(() {});

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('📸 Delivery proof screenshot uploaded successfully!'),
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
            content: Text('Failed to upload proof screenshot: $e'),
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

  void _showFullScreenProofDialog({
    required String imageUrl,
    Uint8List? memoryBytes,
    required String claimCode,
    required String playerUid,
  }) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: Stack(
          children: [
            Column(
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
                    child: memoryBytes != null
                        ? Image.memory(memoryBytes, fit: BoxFit.contain)
                        : Image.network(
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
          ],
        ),
      ),
    );
  }

  Future<void> _updateClaimStatus({
    required Map<String, dynamic> claim,
    required String newStatus,
  }) async {
    final String key = _claimKey(claim);
    if (_processingIds.contains(key)) return;
    final String currentStatus = _normalizeStatus(claim['status']);
    if (currentStatus == newStatus.toLowerCase()) return;

    final String claimId = (claim['id'] ?? '').toString().trim();
    final String claimCode = (claim['claim_code'] ?? '#RW').toString().trim();
    final String userId = (claim['user_id'] ?? '').toString().trim();
    final String playerUid = (claim['player_uid'] ?? '').toString().trim();
    final String playerIgn = (claim['player_ign'] ?? '').toString().trim();
    final String rawGameName = (claim['game_name'] ?? '').toString().trim();
    final String gameName = _formatGameName(rawGameName);
    final String rawWeekKey = (claim['week_key'] ?? '').toString().trim();
    final String baseWeekKey =
        rawWeekKey.contains('_r') ? rawWeekKey.split('_r').first : rawWeekKey;
    final String rewardLabel = (claim['reward_label'] ?? '').toString();
    final int shareAmountPkr = (claim['share_amount_pkr'] as num?)?.toInt() ?? 375;
    final String existingNote = (claim['admin_note'] ?? '').toString();

    final noteController = TextEditingController(text: existingNote);
    final bool isDelivering = newStatus == 'delivered';
    bool isConfirming = false;
    // Keep proof selection strictly scoped to this delivery — only use an image explicitly uploaded
    // for this specific claim, never falling back to previous/history/stale images.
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
                color: isDelivering ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
                width: 1.3,
              ),
            ),
            title: Row(
              children: [
                Icon(
                  isDelivering ? Icons.check_circle_rounded : Icons.cancel_rounded,
                  color: isDelivering ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
                  size: 22,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isDelivering ? 'Mark Claim as Delivered' : 'Reject Reward Claim',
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
                      'Delivery Proof Screenshot (Optional but Recommended):',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (currentProofUrl.isNotEmpty || currentProofBytes != null) ...[
                      GestureDetector(
                        onTap: () => _showFullScreenProofDialog(
                          imageUrl: currentProofUrl,
                          memoryBytes: currentProofBytes,
                          claimCode: claimCode,
                          playerUid: playerUid,
                        ),
                        child: Container(
                          width: double.infinity,
                          height: 140,
                          decoration: BoxDecoration(
                            color: ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0xFF00FF88).withOpacity(0.5)),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(9),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (currentProofBytes != null)
                                  Image.memory(currentProofBytes, fit: BoxFit.cover)
                                else
                                  Image.network(
                                    currentProofUrl,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => Center(
                                      child: Text(
                                        'Proof Attached ✓',
                                        style: TextStyle(color: ThemeService.textPrimary),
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
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: Colors.black87,
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.check_circle_rounded, color: Color(0xFF00FF88), size: 13),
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
                            : () => _pickAndUploadProofScreenshot(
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
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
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
                            : const Icon(Icons.add_photo_alternate_rounded, size: 18),
                        label: Text(
                          isUploadingProof
                              ? 'Uploading Proof Screenshot...'
                              : (currentProofUrl.isNotEmpty
                                  ? 'Change Proof Screenshot'
                                  : 'Upload Proof Screenshot'),
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: noteController,
                    maxLines: 2,
                    style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Admin Note (Optional)',
                      hintText: isDelivering
                          ? 'e.g. Top-up completed to UID $playerUid'
                          : 'e.g. Invalid Player UID provided',
                      labelStyle: TextStyle(color: ThemeService.textSecondary, fontSize: 12),
                      hintStyle: TextStyle(color: ThemeService.textSecondary.withOpacity(0.7), fontSize: 12),
                      filled: true,
                      fillColor: ThemeService.cardSecondary,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isConfirming ? null : () => Navigator.pop(ctx, null),
                child: Text('Cancel', style: TextStyle(color: ThemeService.textSecondary)),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: isDelivering ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
                  foregroundColor: isDelivering ? Colors.black : Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                icon: Icon(
                  isDelivering ? Icons.done_all_rounded : Icons.block_rounded,
                  size: 16,
                ),
                label: Text(
                  isDelivering ? 'Confirm Delivered' : 'Confirm Reject',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5),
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

      final bool isUuidId =
          claimId.isNotEmpty && TeamService.isValidUuid(claimId);
      if (isUuidId) {
        await SupabaseService.client
            .from('reward_claims')
            .update(updatePayload)
            .eq('id', claimId);
      }
      if (claimCode.isNotEmpty) {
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
      final bool isTournClaim = _isTournamentRewardClaim(claim);
      if (isDelivering) {
        TeamService().invalidateWeeklyCaches();
        if (isTournClaim &&
            !TeamService.isWinProofSubmissionRow(claim)) {
          unawaited(
            SupabaseService.recordPermanentTournamentClaimLock(
              userId: userId,
              weekKey: baseWeekKey.isNotEmpty ? baseWeekKey : 'tourn_$claimCode',
              gameName: rawGameName,
              claimCode: claimCode,
              teamId: (claim['team_id'] ?? '').toString().trim(),
              teamName: (claim['team_name'] ?? '').toString().trim(),
              playerUid: playerUid,
              playerIgn: (claim['player_ign'] ?? '').toString().trim(),
              rewardLabel: (claim['reward_label'] ?? '').toString().trim(),
              shareAmountPkr:
                  ((claim['share_amount_pkr'] ?? claim['share_pkr']) as num?)
                      ?.toInt(),
              status: 'delivered',
              deliveredAt: nowIso,
            ),
          );
        }
      }

      if (userId.isNotEmpty) {
        final bool canSendDeliveryNotif = !(isDelivering && isTournClaim) ||
            !baseWeekKey.toLowerCase().startsWith('tourn_') ||
            await TeamService.isTournamentIdWeeklyReward(baseWeekKey);
        if (canSendDeliveryNotif) {
          try {
            await NotificationService().createNotification(
              userId: userId,
              title: isDelivering
                  ? (isTournClaim
                      ? '🏆 Tournament Reward Delivered! ($claimCode)'
                      : 'Reward Sent! 🎁 ($claimCode)')
                  : 'Reward Claim Update ($claimCode)',
              body: isDelivering
                  ? 'Reward Sent! آپ کا ریوارڈ بھیج دیا گیا ہے — براہِ کرم اپنا گیم اکاؤنٹ چیک کر لیں۔ (Claim: $claimCode • Game UID: $playerUid)'
                  : 'Your reward claim $claimCode status was updated to $newStatus.${adminNote.isNotEmpty ? ' Note: $adminNote' : ''}',
              type: isDelivering && isTournClaim
                  ? 'tournament_reward_delivered'
                  : 'reward_claim_$newStatus',
              additionalData: {
                if (claimId.isNotEmpty) 'claim_id': claimId,
                'claim_code': claimCode,
                'player_uid': playerUid,
                if (baseWeekKey.isNotEmpty) 'week_key': baseWeekKey,
                if (rawGameName.isNotEmpty) 'game_name': rawGameName,
                if (finalProofUrl.isNotEmpty) 'proof_image_url': finalProofUrl,
                if (finalProofUrl.isNotEmpty) 'delivery_proof_url': finalProofUrl,
              },
            );
          } catch (_) {}
        }
      }

      if (mounted) {
        setState(() {});
        _refreshClaimsNow();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isDelivering
                  ? '✅ Claim $claimCode marked as DELIVERED!${finalProofUrl.isNotEmpty ? ' (Proof Saved)' : ''}'
                  : 'Claim $claimCode marked as REJECTED.',
            ),
            backgroundColor: isDelivering ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error updating reward claim: $e'),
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
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _claimsStream,
      builder: (context, snapshot) {
        if (snapshot.hasData &&
            (snapshot.data!.isNotEmpty || _lastValidClaims.isEmpty)) {
          _lastValidClaims = List<Map<String, dynamic>>.from(snapshot.data!);
        }

        final rawList = _lastValidClaims.isNotEmpty
            ? _lastValidClaims
            : (snapshot.data ?? const <Map<String, dynamic>>[]);
        // Strictly display ONLY weekly leaderboard reward claims in the Weekly Reward tab
        final list = rawList
            .where((c) =>
                !_deletedClaimKeys.contains(_claimKey(c)) &&
                !SupabaseService.isRewardClaimDeletedInSession(c) &&
                !TeamService.isWinProofSubmissionRow(c) &&
                !SupabaseService.isWinProofRecordMap(c) &&
                !_isUnclaimedPlaceholder(c) &&
                !_isTournamentRewardClaim(c) &&
                !TeamService.isMilestoneRewardClaimRow(c) &&
                !TeamService.isDirectPayoutRequestRow(c))
            .toList();

        int newRequestCount = 0;
        int pendingCount = 0;
        int deliveredCount = 0;
        int rejectedCount = 0;
        for (final c in list) {
          final st = _normalizeStatus(c['status']);
          if (st == 'delivered') {
            deliveredCount++;
          } else if (st == 'rejected') {
            rejectedCount++;
          } else {
            pendingCount++;
            if (_isNewIncomingRequest(c)) {
              newRequestCount++;
            }
          }
        }

        final filtered = list.where((claim) {
          final status = _normalizeStatus(claim['status']);
          if (_statusFilter == 'new_request') {
            if (!_isNewIncomingRequest(claim)) return false;
          } else if (_statusFilter != 'all' && status != _statusFilter) {
            return false;
          }
          if (_searchQuery.isNotEmpty) {
            final code = (claim['claim_code'] ?? '').toString().toLowerCase();
            final uid = (claim['player_uid'] ?? '').toString().toLowerCase();
            final ign = (claim['player_ign'] ?? '').toString().toLowerCase();
            final team = (claim['team_name'] ?? '').toString().toLowerCase();
            final game = (claim['game_name'] ?? '').toString().toLowerCase();
            final week = (claim['week_key'] ?? '').toString().toLowerCase();
            final matches = code.contains(_searchQuery) ||
                uid.contains(_searchQuery) ||
                ign.contains(_searchQuery) ||
                team.contains(_searchQuery) ||
                game.contains(_searchQuery) ||
                week.contains(_searchQuery);
            if (!matches) return false;
          }
          return true;
        }).toList();

        return Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              color: ThemeService.bg,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          onChanged: (val) => setState(() => _searchQuery = val.trim().toLowerCase()),
                          style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                          decoration: InputDecoration(
                            hintText: 'Search by Claim Code, Player UID, IGN, Team, or Week...',
                            hintStyle: TextStyle(color: ThemeService.textSecondary, fontSize: 12.5),
                            prefixIcon: const Icon(Icons.search_rounded, color: Color(0xFFFFD700), size: 18),
                            suffixIcon: _searchQuery.isNotEmpty
                                ? IconButton(
                                    icon: Icon(Icons.clear, color: ThemeService.textSecondary, size: 16),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _searchQuery = '');
                                    },
                                  )
                                : null,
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
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: 'Refresh Claims',
                        onPressed: _refreshClaimsNow,
                        icon: const Icon(Icons.refresh_rounded, color: Color(0xFF00FF88)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _buildNewRequestFilterChip(newRequestCount),
                        const SizedBox(width: 8),
                        _buildFilterChip(
                          '⏳ Pending ($pendingCount)',
                          'pending',
                          const Color(0xFFFFB800),
                        ),
                        const SizedBox(width: 8),
                        _buildFilterChip(
                          '✅ Delivered ($deliveredCount)',
                          'delivered',
                          const Color(0xFF00FF88),
                        ),
                        const SizedBox(width: 8),
                        _buildFilterChip(
                          '❌ Rejected ($rejectedCount)',
                          'rejected',
                          const Color(0xFFFF4655),
                        ),
                        const SizedBox(width: 8),
                        _buildFilterChip(
                          '📋 All Claims (${list.length})',
                          'all',
                          const Color(0xFF38BDF8),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  InkWell(
                    onTap: () => AdminTopUpLogosTab.showAsModalSheet(context),
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: ThemeService.card,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: const Color(0xFF00FF88).withOpacity(0.45),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.phone_android_rounded,
                            color: Color(0xFF00FF88),
                            size: 16,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Manage Top-Up Provider Logos (Zong • Ufone • Telenor • JazzCash)',
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          const Icon(
                            Icons.upload_rounded,
                            color: Color(0xFF00FF88),
                            size: 16,
                          ),
                        ],
                      ),
                    ),
                  ),
                  _buildProofBatchActionBar(filtered),
                ],
              ),
            ),
            Expanded(
              child: (snapshot.connectionState == ConnectionState.waiting &&
                      _lastValidClaims.isEmpty &&
                      !snapshot.hasData)
                  ? const Center(
                      child: CircularProgressIndicator(color: Color(0xFFFFD700)),
                    )
                  : filtered.isEmpty
                      ? Center(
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
                                  child: const Icon(
                                    Icons.card_giftcard_rounded,
                                    color: Color(0xFFFFD700),
                                    size: 40,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Text(
                                  _statusFilter == 'new_request'
                                      ? 'No new reward requests found'
                                      : 'No ${_statusFilter == 'all' ? '' : _statusFilter} reward claims found',
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 12),
                          itemBuilder: (context, index) {
                            if (index < 0 || index >= filtered.length) {
                              return const SizedBox.shrink();
                            }
                            final claim = filtered[index];
                            return _buildClaimCard(claim);
                          },
                        ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildNewRequestFilterChip(int count) {
    final bool isSelected = _statusFilter == 'new_request';
    const Color accentColor = Color(0xFF00E5FF);
    final Color activeTextColor =
        ThemeService.isDarkMode ? accentColor : const Color(0xFF0284C7);
    return ChoiceChip(
      selected: isSelected,
      onSelected: (_) => setState(() => _statusFilter = 'new_request'),
      selectedColor: activeTextColor.withOpacity(0.18),
      backgroundColor: ThemeService.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: isSelected
              ? activeTextColor
              : (count > 0 ? activeTextColor.withOpacity(0.6) : ThemeService.border),
          width: isSelected ? 1.5 : 1.1,
        ),
      ),
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '🆕 New Request',
            style: TextStyle(
              color: isSelected ? activeTextColor : ThemeService.textSecondary,
              fontWeight: FontWeight.w900,
              fontSize: 12,
            ),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: count > 0
                  ? const Color(0xFFFF4655)
                  : (isSelected
                      ? activeTextColor.withOpacity(0.22)
                      : ThemeService.cardSecondary),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '$count',
              style: TextStyle(
                color: count > 0
                    ? Colors.white
                    : (isSelected ? activeTextColor : ThemeService.textSecondary),
                fontWeight: FontWeight.w900,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterChip(String label, String key, Color color) {
    final isSelected = _statusFilter == key;
    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      onSelected: (_) => setState(() => _statusFilter = key),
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

  bool _hasProofImage(Map<String, dynamic> claim) {
    final String key = _claimKey(claim);
    final String proofUrl =
        _uploadedProofUrls[key] ?? (claim['proof_image_url'] ?? '').toString().trim();
    final Uint8List? proofBytes = _uploadedProofBytes[key];
    return proofUrl.isNotEmpty || proofBytes != null;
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

    setState(() => _isBatchDeletingProofs = true);
    try {
      final Set<String> extraUrls = <String>{};
      for (final c in targetClaims) {
        final String k = _claimKey(c);
        final String u = _uploadedProofUrls[k] ?? '';
        if (u.isNotEmpty) extraUrls.add(u);
      }
      if (extraUrls.isNotEmpty) {
        await SupabaseService.batchDeleteProofImagesFromStorage(extraUrls);
      }
      await SupabaseService.batchDeleteClaimProofImagesOnly(targetClaims);

      if (mounted) {
        setState(() {
          for (final c in targetClaims) {
            final String k = _claimKey(c);
            _selectedProofKeys.remove(k);
            _uploadedProofUrls.remove(k);
            _uploadedProofBytes.remove(k);
            _upsertLocalClaim({
              ...c,
              'proof_image_url': null,
            });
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
        setState(() => _isBatchDeletingProofs = false);
      }
    }
  }

  Future<void> _confirmAndDeleteClaimRequest(
    Map<String, dynamic> claim,
  ) async {
    await _confirmAndBatchDeleteClaimRequests(
      [claim],
      actionLabel: 'Delete Reward Request',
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
          'Permanently delete ${targetClaims.length} reward request(s) from Supabase and clean up any attached proof images from Storage?',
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
      _isBatchDeletingProofs = true;
      _deletedClaimKeys.addAll(targetKeys);
      for (final k in targetKeys) {
        _selectedProofKeys.remove(k);
        _uploadedProofUrls.remove(k);
        _uploadedProofBytes.remove(k);
        _movedToPendingIds.remove(k);
      }
      _lastValidClaims.removeWhere((c) => targetKeys.contains(_claimKey(c)));
    });
    try {
      if (extraUrls.isNotEmpty) {
        unawaited(SupabaseService.batchDeleteProofImagesFromStorage(extraUrls));
      }
      await SupabaseService.batchDeleteRewardClaimRequests(targetClaims);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '🗑️ Deleted ${targetClaims.length} reward request(s).',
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

  Widget _buildProofBatchActionBar(List<Map<String, dynamic>> filtered) {
    if (filtered.isEmpty) return const SizedBox.shrink();

    final List<Map<String, dynamic>> itemsWithProof =
        filtered.where(_hasProofImage).toList();
    final Set<String> allKeys = filtered.map(_claimKey).toSet();
    final List<Map<String, dynamic>> selectedItems = filtered
        .where((c) => _selectedProofKeys.contains(_claimKey(c)))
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
                  'Reward Requests: ${filtered.length} total (${itemsWithProof.length} with images) • ${selectedItems.length} selected',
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
                          _selectedProofKeys.removeAll(allKeys);
                          for (final c in filtered.take(10)) {
                            _selectedProofKeys.add(_claimKey(c));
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

  Widget _buildClaimCard(Map<String, dynamic> claim) {
    final String key = _claimKey(claim);
    final String claimCode = (claim['claim_code'] ?? '#RW').toString();
    final String rawGame = (claim['game_name'] ?? 'free_fire').toString();
    final String gameLabel = _formatGameName(rawGame);
    final String playerUid = (claim['player_uid'] ?? 'N/A').toString();
    final String playerIgn = (claim['player_ign'] ?? '').toString();
    final String teamName = (claim['team_name'] ?? 'Rank #1 Team').toString();
    final String weekKey = (claim['week_key'] ?? '').toString();
    final String rewardLabel = (claim['reward_label'] ?? '').toString();
    final int shareAmountPkr = (claim['share_amount_pkr'] as num?)?.toInt() ?? 375;
    final String status = _normalizeStatus(claim['status']);
    final String adminNote = (claim['admin_note'] ?? '').toString();
    final String proofUrl =
        _uploadedProofUrls[key] ?? (claim['proof_image_url'] ?? '').toString().trim();
    final Uint8List? proofBytes = _uploadedProofBytes[key];
    final bool isProofSelected = _selectedProofKeys.contains(key);

    final DateTime? createdAt = SupabaseService.parseTimestampToLocal(
      claim['redeemed_at'] ??
          claim['submitted_at'] ??
          claim['claimed_at'] ??
          claim['created_at'] ??
          claim['updated_at'],
    );
    final DateTime? deliveredAt =
        SupabaseService.parseTimestampToLocal(claim['delivered_at']);

    final bool isDelivered = status == 'delivered';
    final bool isRejected = status == 'rejected';
    final bool isNewRequest = _isNewIncomingRequest(claim);
    final bool isProcessing = _processingIds.contains(key);
    final bool isUploadingProof = _uploadingProofIds.contains(key);

    final Color statusColor = isDelivered
        ? const Color(0xFF00FF88)
        : (isRejected
            ? const Color(0xFFFF4655)
            : (isNewRequest ? const Color(0xFF00E5FF) : const Color(0xFFFFB800)));

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isProofSelected
              ? const Color(0xFFFF4655)
              : statusColor.withOpacity(0.45),
          width: isProofSelected ? 1.8 : 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top row: Claim Code + Copy + Game Badge + Status Badge
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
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
                            _selectedProofKeys.add(key);
                          } else {
                            _selectedProofKeys.remove(key);
                          }
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFD700).withOpacity(0.15),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xFFFFD700).withOpacity(0.45)),
                    ),
                    child: Text(
                      claimCode,
                      style: const TextStyle(
                        color: Color(0xFFFFD700),
                        fontWeight: FontWeight.w900,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  InkWell(
                    onTap: () => _copyToClipboard(claimCode, 'Claim Code'),
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.copy_rounded,
                        size: 15,
                        color: ThemeService.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0xFF38BDF8).withOpacity(0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      gameLabel,
                      style: const TextStyle(
                        color: Color(0xFF38BDF8),
                        fontWeight: FontWeight.bold,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: statusColor.withOpacity(0.5)),
                ),
                child: Text(
                  isDelivered
                      ? '✅ DELIVERED'
                      : (isRejected
                          ? '❌ REJECTED'
                          : (isNewRequest ? '🆕 NEW REQUEST' : '⏳ PENDING')),
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Player UID + 1-Click Copy Button + IGN
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
                    const Icon(Icons.videogame_asset_rounded, color: Color(0xFF00FF88), size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Player Game UID: $playerUid',
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontWeight: FontWeight.w900,
                              fontSize: 13.5,
                            ),
                          ),
                          if (playerIgn.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              'In-Game Name (IGN): $playerIgn',
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontWeight: FontWeight.w600,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => _copyToClipboard(playerUid, 'Player UID'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF00FF88).withOpacity(0.18),
                        foregroundColor: const Color(0xFF00FF88),
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                          side: const BorderSide(color: Color(0xFF00FF88), width: 1),
                        ),
                      ),
                      icon: const Icon(Icons.copy_rounded, size: 13),
                      label: const Text(
                        'Copy UID',
                        style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Divider(height: 1, color: ThemeService.border),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    Text(
                      '🛡️ Team: $teamName',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    Text(
                      '💰 Share: ${NumberFormat('#,###').format(shareAmountPkr)} PKR (of 1,500 PKR)',
                      style: const TextStyle(
                        color: Color(0xFFFFD700),
                        fontWeight: FontWeight.w900,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
                if (rewardLabel.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '🎁 Reward: $rewardLabel',
                    style: const TextStyle(
                      color: Color(0xFF00FF88),
                      fontWeight: FontWeight.bold,
                      fontSize: 11.5,
                    ),
                  ),
                ],
                const SizedBox(height: 4),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    if (weekKey.isNotEmpty)
                      Text(
                        '📅 Week Key: $weekKey',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    if (createdAt != null)
                      Text(
                        '🕒 Submitted: ${DateFormat('dd MMM yyyy • hh:mm a').format(createdAt.toLocal())}',
                        style: const TextStyle(
                          color: Color(0xFF38BDF8),
                          fontSize: 11.2,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    if (deliveredAt != null)
                      Text(
                        '✅ Delivered: ${DateFormat('dd MMM yyyy • hh:mm a').format(deliveredAt.toLocal())}',
                        style: const TextStyle(
                          color: Color(0xFF00FF88),
                          fontSize: 11.2,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                  ],
                ),
                if (adminNote.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    '📝 Admin Note: $adminNote',
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 11.5,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],

                // Delivery Proof Preview inside Card (if attached/uploaded)
                if (proofUrl.isNotEmpty || proofBytes != null) ...[
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.photo_camera_back_rounded, color: Color(0xFF00FF88), size: 15),
                          SizedBox(width: 5),
                          Text(
                            'Delivery Proof Screenshot Attached:',
                            style: TextStyle(
                              color: Color(0xFF00FF88),
                              fontWeight: FontWeight.w800,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: isUploadingProof
                                ? null
                                : () => _pickAndUploadProofScreenshot(claim),
                            icon: const Icon(Icons.edit_rounded, size: 13, color: Color(0xFF38BDF8)),
                            label: const Text(
                              'Replace',
                              style: TextStyle(
                                color: Color(0xFF38BDF8),
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: (isProcessing || isUploadingProof)
                                ? null
                                : () async {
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
                                          'Permanently delete the proof image for claim $claimCode from Supabase Storage? The claim record will remain.',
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
                                      if (proofUrl.isNotEmpty) {
                                        await SupabaseService
                                            .deleteProofImageFromStorage(
                                          proofUrl,
                                        );
                                      }
                                      await SupabaseService
                                          .deleteClaimProofImageOnly(claim);
                                      if (mounted) {
                                        setState(() {
                                          _uploadedProofUrls.remove(key);
                                          _uploadedProofBytes.remove(key);
                                          _upsertLocalClaim({
                                            ...claim,
                                            'proof_image_url': null,
                                          });
                                        });
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              '🗑️ Proof image for $claimCode removed from storage.',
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
                              size: 13,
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
                    ],
                  ),
                  const SizedBox(height: 6),
                  GestureDetector(
                    onTap: () => _showFullScreenProofDialog(
                      imageUrl: proofUrl,
                      memoryBytes: proofBytes,
                      claimCode: claimCode,
                      playerUid: playerUid,
                    ),
                    child: Container(
                      width: double.infinity,
                      height: 125,
                      decoration: BoxDecoration(
                        color: ThemeService.card,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFF00FF88).withOpacity(0.5)),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(9),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (proofBytes != null)
                              Image.memory(proofBytes, fit: BoxFit.cover)
                            else
                              Image.network(
                                proofUrl,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Center(
                                  child: Text(
                                    'Tap to View Delivery Proof',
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
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: Colors.black87,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.zoom_in_rounded, color: Colors.white, size: 13),
                                    SizedBox(width: 4),
                                    Text(
                                      'Tap to Enlarge',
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
          ),

          const SizedBox(height: 10),
          // Upload Proof Screenshot button directly on card
          if (proofUrl.isEmpty && proofBytes == null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: isUploadingProof
                      ? null
                      : () => _pickAndUploadProofScreenshot(claim),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF38BDF8),
                    side: const BorderSide(color: Color(0xFF38BDF8)),
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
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
                      : const Icon(Icons.add_photo_alternate_rounded, size: 17),
                  label: Text(
                    isUploadingProof
                        ? 'Uploading Proof Screenshot...'
                        : 'Upload Proof Screenshot',
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                  ),
                ),
              ),
            ),

          if (!isDelivered) ...[
            if (isNewRequest && _statusFilter == 'new_request')
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: (isProcessing || isUploadingProof)
                        ? null
                        : () => _moveNewRequestToPending(claim),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFFFB800),
                      side: const BorderSide(color: Color(0xFFFFB800)),
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    icon: const Icon(Icons.hourglass_top_rounded, size: 16),
                    label: const Text(
                      'Move to Pending Queue',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                    ),
                  ),
                ),
              ),
            Row(
              children: [
                if (!isRejected) ...[
                  Expanded(
                    flex: 1,
                    child: OutlinedButton.icon(
                      onPressed: (isProcessing || isUploadingProof)
                          ? null
                          : () => _updateClaimStatus(
                                claim: claim,
                                newStatus: 'rejected',
                              ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFFF4655),
                        side: const BorderSide(color: Color(0xFFFF4655)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      icon: const Icon(Icons.close_rounded, size: 16),
                      label: const Text(
                        'Reject',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                ElevatedButton.icon(
                  onPressed: (isProcessing || isUploadingProof || _isBatchDeletingProofs)
                      ? null
                      : () => _confirmAndDeleteClaimRequest(claim),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFF4655),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: const Icon(Icons.delete_forever_rounded, size: 16),
                  label: const Text(
                    'Delete',
                    style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: ElevatedButton.icon(
                    onPressed: (isProcessing || isUploadingProof)
                        ? null
                        : () => _updateClaimStatus(
                              claim: claim,
                              newStatus: 'delivered',
                            ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF00FF88),
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    icon: isProcessing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                          )
                        : const Icon(Icons.check_circle_rounded, size: 17),
                    label: Text(
                      isProcessing ? 'Updating...' : 'Mark as Delivered',
                      style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5),
                    ),
                  ),
                ),
              ],
            ),
          ] else ...[
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: (isProcessing || isUploadingProof || _isBatchDeletingProofs)
                    ? null
                    : () => _confirmAndDeleteClaimRequest(claim),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFF4655),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                icon: const Icon(Icons.delete_forever_rounded, size: 16),
                label: const Text(
                  'Delete Request',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}