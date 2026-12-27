// ===============================================================================
// ADMIN PAYOUT REQUESTS QUEUE TAB
// File: lib/screens/admin/admin_payout_requests_tab.dart
//
// Displays every winning tournament member's direct payout request:
// - Member name, tournament title, game, team name
// - Calculated equal share (PKR) & prize pool breakdown
// - Submitted payout details (EasyPaisa, JazzCash, or Bank / IBAN, holder name,
//   account number with one-tap Copy)
// - Status workflow: pending_details, submitted, paid, rejected
// - Editable Reference Note field (transaction ID / payout proof ref / reason)
// - Live admin role authorization enforced on every mutation.
// ===============================================================================

import 'dart:typed_data';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import '../../services/theme_service.dart';
import '../../services/tournament_payout_service.dart';
import '../../widgets/payout_receipt_preview_dialog.dart';

class AdminPayoutRequestsTab extends StatefulWidget {
  const AdminPayoutRequestsTab({super.key});

  @override
  State<AdminPayoutRequestsTab> createState() => _AdminPayoutRequestsTabState();
}

class _AdminPayoutRequestsTabState extends State<AdminPayoutRequestsTab> {
  final TextEditingController _searchCtrl = TextEditingController();
  final ImagePicker _imagePicker = ImagePicker();
  List<TournamentPayoutRequest> _requests = const [];
  bool _isLoading = true;
  String _selectedStatusFilter = 'all'; // all, submitted, pending_details, paid, rejected
  String _searchQuery = '';
  final Set<String> _busyKeys = {};
  final Set<String> _uploadingKeys = {};
  final Map<String, Uint8List> _localProofBytes = {};

  @override
  void initState() {
    super.initState();
    TournamentPayoutService.revisionNotifier.addListener(_onRevision);
    _loadRequests(forceRefresh: true);
  }

  @override
  void dispose() {
    TournamentPayoutService.revisionNotifier.removeListener(_onRevision);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onRevision() {
    if (!mounted) return;
    _loadRequests(forceRefresh: true);
  }

  Future<void> _loadRequests({bool forceRefresh = true}) async {
    if (mounted && _requests.isEmpty) {
      setState(() => _isLoading = true);
    }
    try {
      final list = await TournamentPayoutService.fetchAllPayoutRequestsForAdmin(
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _requests = list;
        _isLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  String _requestKey(TournamentPayoutRequest r) =>
      '${r.tournamentId.toLowerCase()}|${r.userId.toLowerCase()}';

  Color _statusColor(String status) {
    switch (status) {
      case 'paid':
        return const Color(0xFF10B981);
      case 'submitted':
        return const Color(0xFF38BDF8);
      case 'rejected':
        return const Color(0xFFFF4655);
      case 'pending_details':
      default:
        return const Color(0xFFF59E0B);
    }
  }

  Future<ImageSource?> _chooseImageSourceSheet() async {
    final bool isDark = ThemeService.isDarkMode;
    return showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: isDark ? const Color(0xFF141923) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: ThemeService.border,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              Text(
                'Upload Payment Proof / Receipt',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Choose an EasyPaisa, JazzCash, or Bank transfer screenshot.',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () =>
                          Navigator.pop(sheetCtx, ImageSource.gallery),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF10B981),
                        side: const BorderSide(color: Color(0xFF10B981)),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const Icon(Icons.photo_library_rounded, size: 20),
                      label: const Text(
                        'Gallery',
                        style: TextStyle(fontWeight: FontWeight.w900),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () =>
                          Navigator.pop(sheetCtx, ImageSource.camera),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF38BDF8),
                        side: const BorderSide(color: Color(0xFF38BDF8)),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const Icon(Icons.camera_alt_rounded, size: 20),
                      label: const Text(
                        'Camera',
                        style: TextStyle(fontWeight: FontWeight.w900),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Picks a receipt photo from [source] and uploads it to Supabase Storage.
  /// If [persistImmediately] is true, saves the receipt URL directly on the
  /// payout request record and refreshes the queue.
  Future<PayoutProofUploadResult?> _pickAndUploadProof(
    TournamentPayoutRequest req, {
    required ImageSource source,
    bool persistImmediately = false,
  }) async {
    final key = _requestKey(req);
    try {
      final XFile? picked = await _imagePicker.pickImage(
        source: source,
        maxWidth: 1280,
        maxHeight: 1280,
        imageQuality: 82,
      );
      if (picked == null) return null;

      if (mounted) setState(() => _uploadingKeys.add(key));

      final Uint8List rawBytes = await picked.readAsBytes();
      final uploadRes = await TournamentPayoutService.uploadPayoutProofImage(
        request: req,
        rawBytes: rawBytes,
      );

      if (!uploadRes.success || uploadRes.publicUrl == null) {
        if (mounted) {
          setState(() => _uploadingKeys.remove(key));
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                uploadRes.errorMessage ?? 'Failed to upload payment proof.',
              ),
              backgroundColor: const Color(0xFFFF4655),
            ),
          );
        }
        return uploadRes;
      }

      if (uploadRes.compressedBytes != null) {
        _localProofBytes[key] = uploadRes.compressedBytes!;
      }

      if (persistImmediately) {
        final saveRes = await TournamentPayoutService.adminAttachPayoutProofImage(
          request: req,
          proofImageUrl: uploadRes.publicUrl!,
        );
        if (mounted) setState(() => _uploadingKeys.remove(key));
        if (!mounted) return uploadRes;
        if (saveRes.success) {
          await _loadRequests(forceRefresh: true);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Payment proof receipt uploaded & saved ✅'),
                backgroundColor: Color(0xFF10B981),
              ),
            );
          }
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                saveRes.errorMessage ?? 'Proof uploaded, but failed to save link.',
              ),
              backgroundColor: const Color(0xFFFF4655),
            ),
          );
        }
      } else {
        if (mounted) setState(() => _uploadingKeys.remove(key));
      }
      return uploadRes;
    } catch (e) {
      if (mounted) {
        setState(() => _uploadingKeys.remove(key));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not pick receipt image. Please check permissions.'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
      return null;
    }
  }

  Future<void> _handleQuickCardProofUpload(TournamentPayoutRequest req) async {
    final source = await _chooseImageSourceSheet();
    if (source == null || !mounted) return;
    await _pickAndUploadProof(
      req,
      source: source,
      persistImmediately: true,
    );
  }

  Future<void> _openUpdateDialog(
    TournamentPayoutRequest req, {
    required String initialStatus,
  }) async {
    final key = _requestKey(req);
    final noteCtrl = TextEditingController(text: req.referenceNote ?? '');
    String selectedStatus = initialStatus;
    String? pendingProofUrl = req.proofImageUrl;
    Uint8List? pendingProofBytes = _localProofBytes[key];
    bool clearProof = false;
    bool isUploadingProof = false;
    bool allowMarkPaidWithoutProof = false;
    bool highlightMissingProof = false;
    bool isSaving = false;

    await showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        final bool isDark = ThemeService.isDarkMode;
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final Color accent = _statusColor(selectedStatus);
            final bool hasProof = !clearProof &&
                TournamentPayoutService.isValidReceiptUrl(pendingProofUrl);

            Future<void> pickProofInDialog(ImageSource src) async {
              if (isUploadingProof || isSaving) return;
              setDialogState(() {
                isUploadingProof = true;
                highlightMissingProof = false;
              });
              final res = await _pickAndUploadProof(
                req,
                source: src,
                persistImmediately: false,
              );
              if (!dialogCtx.mounted) return;
              setDialogState(() {
                isUploadingProof = false;
                if (res != null && res.success && res.publicUrl != null) {
                  pendingProofUrl = res.publicUrl;
                  pendingProofBytes = res.compressedBytes ?? pendingProofBytes;
                  clearProof = false;
                  highlightMissingProof = false;
                }
              });
            }

            return AlertDialog(
              backgroundColor: isDark ? const Color(0xFF141923) : Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(color: accent.withOpacity(0.55)),
              ),
              title: Row(
                children: [
                  Icon(Icons.payments_rounded, color: accent, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      selectedStatus == 'paid'
                          ? 'Mark Payout as Paid'
                          : 'Update Payout Request',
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
                      '${req.memberName.isNotEmpty ? req.memberName : req.userId} • ${req.teamName}',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${req.tournamentTitle} • Share: ${NumberFormat('#,###').format(req.calculatedSharePkr)} PKR',
                      style: const TextStyle(
                        color: Color(0xFF10B981),
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                      ),
                    ),
                    if (req.hasSubmittedDetails) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: ThemeService.cardSecondary,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: ThemeService.border),
                        ),
                        child: Text(
                          '${req.displayMethodLabel}\nHolder: ${req.accountHolderName}\nAccount: ${req.accountNumber}',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Text(
                      'Payout Status',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final st in const [
                          'pending_details',
                          'submitted',
                          'paid',
                          'rejected',
                        ])
                          ChoiceChip(
                            selected: selectedStatus == st,
                            selectedColor: _statusColor(st).withOpacity(0.22),
                            backgroundColor: ThemeService.cardSecondary,
                            side: BorderSide(
                              color: selectedStatus == st
                                  ? _statusColor(st)
                                  : ThemeService.border,
                            ),
                            label: Text(
                              st.replaceAll('_', ' ').toUpperCase(),
                              style: TextStyle(
                                color: selectedStatus == st
                                    ? _statusColor(st)
                                    : ThemeService.textSecondary,
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            onSelected: (isSaving || isUploadingProof)
                                ? null
                                : (_) => setDialogState(() {
                                      selectedStatus = st;
                                      highlightMissingProof = false;
                                    }),
                          ),
                      ],
                    ),

                    const SizedBox(height: 14),

                    // Payment Proof Receipt Image Upload Section
                    Text(
                      'Payment Proof / Transfer Receipt',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: hasProof
                            ? const Color(0xFF10B981).withOpacity(0.09)
                            : (highlightMissingProof
                                ? const Color(0xFFFF4655).withOpacity(0.09)
                                : ThemeService.cardSecondary),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: hasProof
                              ? const Color(0xFF10B981).withOpacity(0.5)
                              : (highlightMissingProof
                                  ? const Color(0xFFFF4655)
                                  : ThemeService.border),
                          width: highlightMissingProof ? 1.5 : 1.0,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (hasProof) ...[
                            Row(
                              children: [
                                GestureDetector(
                                  onTap: () => PayoutReceiptPreviewDialog.show(
                                    context,
                                    imageUrl: pendingProofUrl,
                                    localBytes: pendingProofBytes,
                                    title: 'Payment Receipt Preview',
                                    subtitle:
                                        '${req.memberName} • ${req.tournamentTitle}',
                                    referenceNote: noteCtrl.text.trim(),
                                    amountPkr: req.calculatedSharePkr,
                                    methodLabel: req.displayMethodLabel,
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(9),
                                    child: SizedBox(
                                      width: 58,
                                      height: 58,
                                      child: pendingProofBytes != null
                                          ? Image.memory(
                                              pendingProofBytes!,
                                              fit: BoxFit.cover,
                                            )
                                          : CachedNetworkImage(
                                              imageUrl: pendingProofUrl!,
                                              fit: BoxFit.cover,
                                              placeholder: (_, __) => Container(
                                                color: Colors.black26,
                                                child: const Center(
                                                  child: SizedBox(
                                                    width: 16,
                                                    height: 16,
                                                    child:
                                                        CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                      color: Color(0xFF10B981),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              errorWidget: (_, __, ___) =>
                                                  const Icon(
                                                Icons.receipt_long_rounded,
                                                color: Color(0xFF10B981),
                                              ),
                                            ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'Receipt Uploaded ✅',
                                        style: TextStyle(
                                          color: Color(0xFF10B981),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        'Tap thumbnail to zoom. Winner can view this receipt once paid.',
                                        style: TextStyle(
                                          color: ThemeService.textSecondary,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Remove receipt',
                                  onPressed: (isSaving || isUploadingProof)
                                      ? null
                                      : () => setDialogState(() {
                                            pendingProofUrl = null;
                                            pendingProofBytes = null;
                                            clearProof = true;
                                          }),
                                  icon: const Icon(
                                    Icons.delete_outline_rounded,
                                    color: Color(0xFFFF4655),
                                    size: 19,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                          ],
                          if (isUploadingProof)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 8),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Color(0xFF10B981),
                                    ),
                                  ),
                                  SizedBox(width: 10),
                                  Text(
                                    'Uploading receipt screenshot...',
                                    style: TextStyle(
                                      color: Color(0xFF10B981),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          else
                            Row(
                              children: [
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: isSaving
                                        ? null
                                        : () => pickProofInDialog(
                                              ImageSource.gallery,
                                            ),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: const Color(0xFF10B981),
                                      side: const BorderSide(
                                        color: Color(0xFF10B981),
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 8,
                                        horizontal: 8,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(9),
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.photo_library_rounded,
                                      size: 15,
                                    ),
                                    label: Text(
                                      hasProof ? 'Replace' : 'Gallery',
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: isSaving
                                        ? null
                                        : () => pickProofInDialog(
                                              ImageSource.camera,
                                            ),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: const Color(0xFF38BDF8),
                                      side: const BorderSide(
                                        color: Color(0xFF38BDF8),
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 8,
                                        horizontal: 8,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(9),
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.camera_alt_rounded,
                                      size: 15,
                                    ),
                                    label: const Text(
                                      'Camera',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),

                    // Missing-proof warning + manual confirmation toggle when marking Paid
                    if (selectedStatus == 'paid' && !hasProof) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: (highlightMissingProof
                                  ? const Color(0xFFFF4655)
                                  : const Color(0xFFF59E0B))
                              .withOpacity(0.12),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: (highlightMissingProof
                                    ? const Color(0xFFFF4655)
                                    : const Color(0xFFF59E0B))
                                .withOpacity(0.55),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.warning_amber_rounded,
                                  color: highlightMissingProof
                                      ? const Color(0xFFFF4655)
                                      : const Color(0xFFF59E0B),
                                  size: 17,
                                ),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: Text(
                                    'No payment receipt uploaded yet. Please upload a transfer screenshot so the winner can verify their payout.',
                                    style: TextStyle(
                                      color: ThemeService.textPrimary,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      height: 1.3,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            InkWell(
                              onTap: isSaving
                                  ? null
                                  : () => setDialogState(() {
                                        allowMarkPaidWithoutProof =
                                            !allowMarkPaidWithoutProof;
                                        if (allowMarkPaidWithoutProof) {
                                          highlightMissingProof = false;
                                        }
                                      }),
                              borderRadius: BorderRadius.circular(8),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 28,
                                    height: 28,
                                    child: Checkbox(
                                      value: allowMarkPaidWithoutProof,
                                      activeColor: const Color(0xFFF59E0B),
                                      onChanged: isSaving
                                          ? null
                                          : (val) => setDialogState(() {
                                                allowMarkPaidWithoutProof =
                                                    val ?? false;
                                                if (allowMarkPaidWithoutProof) {
                                                  highlightMissingProof = false;
                                                }
                                              }),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      'Confirm Mark Paid without proof image (manual override)',
                                      style: TextStyle(
                                        color: ThemeService.textSecondary,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],

                    const SizedBox(height: 14),
                    TextField(
                      controller: noteCtrl,
                      enabled: !isSaving,
                      maxLines: 3,
                      maxLength: 300,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Transaction ID / Reference Note (Optional)',
                        hintText: selectedStatus == 'paid'
                            ? 'e.g., EasyPaisa TID #884920124 sent'
                            : (selectedStatus == 'rejected'
                                ? 'e.g., Account title mismatch — please re-submit'
                                : 'Optional TID or internal reference note'),
                        labelStyle: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 12,
                        ),
                        hintStyle: TextStyle(
                          color: ThemeService.textSecondary.withOpacity(0.65),
                          fontSize: 11.5,
                        ),
                        filled: true,
                        fillColor: ThemeService.cardSecondary,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: ThemeService.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: ThemeService.border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: accent, width: 1.5),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: (isSaving || isUploadingProof)
                      ? null
                      : () => Navigator.pop(dialogCtx),
                  child: Text(
                    'Cancel',
                    style: TextStyle(color: ThemeService.textSecondary),
                  ),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: selectedStatus == 'pending_details'
                        ? Colors.black
                        : Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: (isSaving || isUploadingProof)
                      ? null
                      : () async {
                          if (selectedStatus == 'rejected' &&
                              noteCtrl.text.trim().isEmpty) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Please enter a reference note explaining why the payout details were rejected.',
                                ),
                                backgroundColor: Color(0xFFFF4655),
                              ),
                            );
                            return;
                          }
                          if (selectedStatus == 'paid' &&
                              !hasProof &&
                              !allowMarkPaidWithoutProof) {
                            setDialogState(() => highlightMissingProof = true);
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Upload a payment proof screenshot first, or check the manual override toggle to mark Paid without proof.',
                                ),
                                backgroundColor: Color(0xFFF59E0B),
                              ),
                            );
                            return;
                          }
                          setDialogState(() => isSaving = true);
                          if (mounted) setState(() => _busyKeys.add(key));
                          final res = await TournamentPayoutService
                              .adminUpdatePayoutRequest(
                            request: req,
                            newStatus: selectedStatus,
                            referenceNote: noteCtrl.text.trim(),
                            proofImageUrl: clearProof ? null : pendingProofUrl,
                            clearProofImage: clearProof,
                          );
                          if (mounted) setState(() => _busyKeys.remove(key));
                          if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                          if (!mounted) return;
                          if (res.success) {
                            await _loadRequests(forceRefresh: true);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Payout updated to ${selectedStatus.replaceAll('_', ' ').toUpperCase()} ✅',
                                  ),
                                  backgroundColor: accent,
                                ),
                              );
                            }
                          } else {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  res.errorMessage ?? 'Failed to update payout.',
                                ),
                                backgroundColor: const Color(0xFFFF4655),
                              ),
                            );
                          }
                        },
                  icon: isSaving
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.check_rounded, size: 17),
                  label: Text(
                    selectedStatus == 'paid' ? 'Confirm Paid' : 'Save Update',
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
    noteCtrl.dispose();
  }

  List<TournamentPayoutRequest> get _filteredRequests {
    return _requests.where((r) {
      if (_selectedStatusFilter != 'all' && r.status != _selectedStatusFilter) {
        return false;
      }
      if (_searchQuery.isNotEmpty) {
        final q = _searchQuery.toLowerCase();
        final matches = r.tournamentTitle.toLowerCase().contains(q) ||
            r.teamName.toLowerCase().contains(q) ||
            r.memberName.toLowerCase().contains(q) ||
            (r.accountHolderName ?? '').toLowerCase().contains(q) ||
            (r.accountNumber ?? '').toLowerCase().contains(q) ||
            (r.referenceNote ?? '').toLowerCase().contains(q) ||
            r.displayMethodLabel.toLowerCase().contains(q);
        if (!matches) return false;
      }
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final int submittedCount =
        _requests.where((r) => r.status == 'submitted').length;
    final int pendingCount =
        _requests.where((r) => r.status == 'pending_details').length;
    final int paidCount = _requests.where((r) => r.status == 'paid').length;
    final int rejectedCount =
        _requests.where((r) => r.status == 'rejected').length;
    final int totalSubmittedPkr = _requests
        .where((r) => r.status == 'submitted')
        .fold<int>(0, (sum, r) => sum + r.calculatedSharePkr);

    final filtered = _filteredRequests;

    return Column(
      children: [
        // Top Queue Summary Strip
        Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(14, 12, 14, 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: const Color(0xFF10B981).withOpacity(0.35),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.account_balance_wallet_rounded,
                    color: Color(0xFF10B981),
                    size: 19,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Direct Payout Requests Queue',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  if (totalSubmittedPkr > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF38BDF8).withOpacity(0.16),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: const Color(0xFF38BDF8).withOpacity(0.5),
                        ),
                      ),
                      child: Text(
                        'To Pay: ${NumberFormat('#,###').format(totalSubmittedPkr)} PKR',
                        style: const TextStyle(
                          color: Color(0xFF38BDF8),
                          fontSize: 11,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  _buildMetricPill('Submitted', submittedCount, const Color(0xFF38BDF8)),
                  const SizedBox(width: 6),
                  _buildMetricPill('Pending', pendingCount, const Color(0xFFF59E0B)),
                  const SizedBox(width: 6),
                  _buildMetricPill('Paid', paidCount, const Color(0xFF10B981)),
                  const SizedBox(width: 6),
                  _buildMetricPill('Rejected', rejectedCount, const Color(0xFFFF4655)),
                ],
              ),
            ],
          ),
        ),

        // Search input
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: TextField(
            controller: _searchCtrl,
            onChanged: (v) => setState(() => _searchQuery = v.trim()),
            style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'Search player, team, tournament, account #, or ref note...',
              hintStyle: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 12.5,
              ),
              prefixIcon: const Icon(
                Icons.search_rounded,
                color: Color(0xFF10B981),
                size: 19,
              ),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: Icon(
                        Icons.close_rounded,
                        color: ThemeService.textSecondary,
                        size: 18,
                      ),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
              filled: true,
              fillColor: ThemeService.card,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(11),
                borderSide: BorderSide(color: ThemeService.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(11),
                borderSide: BorderSide(color: ThemeService.border),
              ),
            ),
          ),
        ),

        // Status filter chips
        SizedBox(
          height: 38,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            children: [
              _buildFilterChip('all', 'All (${_requests.length})', const Color(0xFF94A3B8)),
              const SizedBox(width: 6),
              _buildFilterChip('submitted', 'Submitted ($submittedCount)', const Color(0xFF38BDF8)),
              const SizedBox(width: 6),
              _buildFilterChip('pending_details', 'Pending Details ($pendingCount)', const Color(0xFFF59E0B)),
              const SizedBox(width: 6),
              _buildFilterChip('paid', 'Paid ($paidCount)', const Color(0xFF10B981)),
              const SizedBox(width: 6),
              _buildFilterChip('rejected', 'Rejected ($rejectedCount)', const Color(0xFFFF4655)),
            ],
          ),
        ),

        const SizedBox(height: 8),

        // Requests List
        Expanded(
          child: RefreshIndicator(
            color: const Color(0xFF10B981),
            onRefresh: () => _loadRequests(forceRefresh: true),
            child: _isLoading
                ? const Center(
                    child: CircularProgressIndicator(color: Color(0xFF10B981)),
                  )
                : filtered.isEmpty
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(36),
                            child: Column(
                              children: [
                                Icon(
                                  Icons.payments_outlined,
                                  color: ThemeService.textSecondary,
                                  size: 44,
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  'No Payout Requests Found',
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 15,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'When a winning team\'s win proof is approved, each member\'s payout request appears here automatically.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      )
                    : ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(14, 4, 14, 28),
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (ctx, idx) =>
                            _buildRequestCard(filtered[idx]),
                      ),
          ),
        ),
      ],
    );
  }

  Widget _buildMetricPill(String label, int count, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
        decoration: BoxDecoration(
          color: color.withOpacity(0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withOpacity(0.35)),
        ),
        child: Column(
          children: [
            Text(
              '$count',
              style: TextStyle(
                color: color,
                fontSize: 14,
                fontWeight: FontWeight.w900,
              ),
            ),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterChip(String key, String label, Color color) {
    final bool selected = _selectedStatusFilter == key;
    return ChoiceChip(
      selected: selected,
      selectedColor: color.withOpacity(0.2),
      backgroundColor: ThemeService.cardSecondary,
      side: BorderSide(color: selected ? color : ThemeService.border),
      label: Text(
        label,
        style: TextStyle(
          color: selected ? color : ThemeService.textSecondary,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
      onSelected: (_) => setState(() => _selectedStatusFilter = key),
    );
  }

  Widget _buildRequestCard(TournamentPayoutRequest req) {
    final Color statusColor = _statusColor(req.status);
    final bool isBusy = _busyKeys.contains(_requestKey(req));
    final String memberLabel = req.memberName.trim().isNotEmpty
        ? req.memberName.trim()
        : (req.userId.length > 8 ? 'Player ${req.userId.substring(0, 8)}' : 'Player');

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: statusColor.withOpacity(0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top row: Player + Team + Status badge
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  req.isPaid
                      ? Icons.verified_rounded
                      : (req.isSubmitted
                          ? Icons.send_to_mobile_rounded
                          : Icons.hourglass_top_rounded),
                  color: statusColor,
                  size: 19,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      memberLabel,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${req.tournamentTitle} • ${req.teamName} (${req.gameName})',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: statusColor.withOpacity(0.5)),
                ),
                child: Text(
                  req.displayStatusLabel,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 10),

          // Calculated Share Bar
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF10B981).withOpacity(0.10),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: const Color(0xFF10B981).withOpacity(0.3),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.calculate_rounded,
                  color: Color(0xFF10B981),
                  size: 16,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    req.calculatedSharePkr > 0
                        ? 'Calculated Share: ${NumberFormat('#,###').format(req.calculatedSharePkr)} PKR  (Pool ${NumberFormat('#,###').format(req.totalPrizePoolPkr)} ÷ ${req.teamMemberCount})'
                        : 'Calculated Share: 0 PKR (Custom / Admin Verified)',
                    style: const TextStyle(
                      color: Color(0xFF10B981),
                      fontSize: 11.8,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 10),

          // Submitted Payout Account Details
          if (req.hasSubmittedDetails) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: ThemeService.cardSecondary,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: ThemeService.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Method: ${req.displayMethodLabel}',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      if (req.submittedAt != null)
                        Text(
                          DateFormat('dd MMM, hh:mm a')
                              .format(req.submittedAt!.toLocal()),
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Account Holder: ${req.accountHolderName}',
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          'Account / IBAN: ${req.accountNumber}',
                          style: const TextStyle(
                            color: Color(0xFF38BDF8),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Copy Account Number',
                        onPressed: () {
                          Clipboard.setData(
                            ClipboardData(text: req.accountNumber ?? ''),
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Account number copied ✅'),
                              duration: Duration(seconds: 2),
                            ),
                          );
                        },
                        icon: const Icon(
                          Icons.copy_rounded,
                          color: Color(0xFF38BDF8),
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ] else ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFF59E0B).withOpacity(0.09),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFFF59E0B).withOpacity(0.35),
                ),
              ),
              child: Text(
                'Waiting for member to submit EasyPaisa, JazzCash, or Bank / IBAN payout details.',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],

          // Reference Note display (if present)
          if ((req.referenceNote ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: statusColor.withOpacity(0.09),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: statusColor.withOpacity(0.35)),
              ),
              child: Text(
                'Ref Note: ${req.referenceNote!.trim()}',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],

          // Uploaded Payment Proof Thumbnail Preview (if present)
          if (req.hasProofImage) ...[
            const SizedBox(height: 8),
            InkWell(
              onTap: () => PayoutReceiptPreviewDialog.show(
                context,
                imageUrl: req.proofImageUrl,
                localBytes: _localProofBytes[_requestKey(req)],
                title: 'Payment Receipt',
                subtitle: '$memberLabel • ${req.tournamentTitle}',
                referenceNote: req.referenceNote,
                paidAt: req.paidAt,
                amountPkr: req.calculatedSharePkr,
                methodLabel: req.displayMethodLabel,
              ),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF10B981).withOpacity(0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0xFF10B981).withOpacity(0.42),
                  ),
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(7),
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: _localProofBytes[_requestKey(req)] != null
                            ? Image.memory(
                                _localProofBytes[_requestKey(req)]!,
                                fit: BoxFit.cover,
                              )
                            : CachedNetworkImage(
                                imageUrl: req.proofImageUrl!,
                                fit: BoxFit.cover,
                                placeholder: (_, __) => Container(
                                  color: Colors.black12,
                                  child: const Center(
                                    child: SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Color(0xFF10B981),
                                      ),
                                    ),
                                  ),
                                ),
                                errorWidget: (_, __, ___) => const Icon(
                                  Icons.receipt_long_rounded,
                                  color: Color(0xFF10B981),
                                  size: 20,
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Payment Proof Attached ✅',
                            style: TextStyle(
                              color: Color(0xFF10B981),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            'Tap to view full receipt screenshot',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.open_in_full_rounded,
                      color: Color(0xFF10B981),
                      size: 16,
                    ),
                  ],
                ),
              ),
            ),
          ],

          const SizedBox(height: 10),

          // Admin Action Buttons
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: (isBusy || _uploadingKeys.contains(_requestKey(req)))
                    ? null
                    : () => _handleQuickCardProofUpload(req),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF8B5CF6),
                  side: const BorderSide(color: Color(0xFF8B5CF6)),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: _uploadingKeys.contains(_requestKey(req))
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF8B5CF6),
                        ),
                      )
                    : Icon(
                        req.hasProofImage
                            ? Icons.sync_rounded
                            : Icons.upload_file_rounded,
                        size: 15,
                      ),
                label: Text(
                  req.hasProofImage
                      ? 'Replace Proof'
                      : 'Upload Payment Proof',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              if (!req.isPaid)
                ElevatedButton.icon(
                  onPressed:
                      (isBusy || _uploadingKeys.contains(_requestKey(req)))
                          ? null
                          : () => _openUpdateDialog(req, initialStatus: 'paid'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    elevation: 0,
                  ),
                  icon: const Icon(Icons.check_circle_rounded, size: 15),
                  label: const Text(
                    'Mark Paid',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900),
                  ),
                ),
              if (!req.isRejected && !req.isPaid)
                OutlinedButton.icon(
                  onPressed: isBusy
                      ? null
                      : () => _openUpdateDialog(req, initialStatus: 'rejected'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFFF4655),
                    side: const BorderSide(color: Color(0xFFFF4655)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  icon: const Icon(Icons.cancel_outlined, size: 15),
                  label: const Text(
                    'Reject',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900),
                  ),
                ),
              OutlinedButton.icon(
                onPressed: isBusy
                    ? null
                    : () => _openUpdateDialog(req, initialStatus: req.status),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF38BDF8),
                  side: const BorderSide(color: Color(0xFF38BDF8)),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.edit_note_rounded, size: 16),
                label: const Text(
                  'Status & Ref Note',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
