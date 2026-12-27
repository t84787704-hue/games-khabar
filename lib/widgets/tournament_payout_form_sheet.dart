// ===============================================================================
// TOURNAMENT DIRECT PAYOUT DETAILS FORM SHEET
// File: lib/widgets/tournament_payout_form_sheet.dart
//
// Lets each winning team member submit their direct payout details once per
// approved tournament:
// - Preferred method: EasyPaisa, JazzCash, or Bank / IBAN
// - Account holder name
// - Account number + confirmed account number (must match)
// - Prevents duplicate submissions once submitted or paid.
// ===============================================================================

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../services/theme_service.dart';
import '../services/tournament_payout_service.dart';
import 'payout_receipt_preview_dialog.dart';

class TournamentPayoutFormSheet extends StatefulWidget {
  final TournamentPayoutRequest request;
  final ValueChanged<TournamentPayoutRequest>? onSubmitted;

  const TournamentPayoutFormSheet({
    super.key,
    required this.request,
    this.onSubmitted,
  });

  static Future<TournamentPayoutRequest?> show(
    BuildContext context, {
    required TournamentPayoutRequest request,
    ValueChanged<TournamentPayoutRequest>? onSubmitted,
  }) {
    return showModalBottomSheet<TournamentPayoutRequest>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => TournamentPayoutFormSheet(
        request: request,
        onSubmitted: onSubmitted,
      ),
    );
  }

  @override
  State<TournamentPayoutFormSheet> createState() =>
      _TournamentPayoutFormSheetState();
}

class _TournamentPayoutFormSheetState extends State<TournamentPayoutFormSheet> {
  late TournamentPayoutRequest _currentRequest;
  late String _selectedMethod;
  late final TextEditingController _bankNameCtrl;
  late final TextEditingController _holderNameCtrl;
  late final TextEditingController _accountNumberCtrl;
  late final TextEditingController _confirmAccountCtrl;
  bool _isSubmitting = false;
  String? _inlineError;

  @override
  void initState() {
    super.initState();
    _currentRequest = widget.request;
    final initialMethod =
        TournamentPayoutService.normalizeMethod(_currentRequest.payoutMethod ?? '');
    _selectedMethod = initialMethod.isNotEmpty ? initialMethod : 'easypaisa';
    _bankNameCtrl = TextEditingController(text: _currentRequest.bankName ?? '');
    _holderNameCtrl =
        TextEditingController(text: _currentRequest.accountHolderName ?? '');
    _accountNumberCtrl =
        TextEditingController(text: _currentRequest.accountNumber ?? '');
    _confirmAccountCtrl =
        TextEditingController(text: _currentRequest.accountNumber ?? '');
    _syncLatestPayoutStatus();
  }

  Future<void> _syncLatestPayoutStatus() async {
    if (_currentRequest.tournamentId.trim().isEmpty) return;
    try {
      final latest = await TournamentPayoutService.fetchMyPayoutForTournament(
        tournamentId: _currentRequest.tournamentId,
        fallbackTitle: _currentRequest.tournamentTitle,
        fallbackGameName: _currentRequest.gameName,
        fallbackTeamId: _currentRequest.teamId,
        fallbackTeamName: _currentRequest.teamName,
        fallbackPrizePoolPkr: _currentRequest.totalPrizePoolPkr,
        fallbackMemberCount: _currentRequest.teamMemberCount,
        allowProvisionFallback: false,
      );
      if (!mounted || latest == null) return;
      final bool changed = latest.status != _currentRequest.status ||
          (latest.proofImageUrl ?? '') != (_currentRequest.proofImageUrl ?? '') ||
          (latest.referenceNote ?? '') != (_currentRequest.referenceNote ?? '');
      if (changed) {
        setState(() {
          _currentRequest = latest;
        });
      }
    } catch (_) {}
  }

  Future<void> _openReceiptInChromeOrFallback() async {
    final launched = await TournamentPayoutService.openReceiptUrlInChrome(
      _currentRequest.proofImageUrl,
    );
    if (!launched && mounted) {
      await PayoutReceiptPreviewDialog.show(
        context,
        imageUrl: _currentRequest.proofImageUrl,
        title: 'Payment Receipt',
        subtitle:
            '${_currentRequest.tournamentTitle} • ${_currentRequest.teamName}',
        referenceNote: _currentRequest.referenceNote,
        paidAt: _currentRequest.paidAt,
        methodLabel: _currentRequest.displayMethodLabel,
      );
    }
  }

  @override
  void dispose() {
    _bankNameCtrl.dispose();
    _holderNameCtrl.dispose();
    _accountNumberCtrl.dispose();
    _confirmAccountCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleSubmit() async {
    if (_isSubmitting || !_currentRequest.canSubmitDetails) return;
    setState(() {
      _inlineError = null;
      _isSubmitting = true;
    });

    final result = await TournamentPayoutService.submitMemberPayoutDetails(
      request: _currentRequest,
      payoutMethod: _selectedMethod,
      bankName: _selectedMethod == 'bank_iban' ? _bankNameCtrl.text : null,
      accountHolderName: _holderNameCtrl.text,
      accountNumber: _accountNumberCtrl.text,
      confirmAccountNumber: _confirmAccountCtrl.text,
    );

    if (!mounted) return;
    setState(() => _isSubmitting = false);

    if (!result.success) {
      setState(() {
        _inlineError =
            result.errorMessage ?? 'Could not submit payout details.';
        if (result.request != null) {
          _currentRequest = result.request!;
        }
      });
      return;
    }

    final saved = result.request ?? _currentRequest;
    widget.onSubmitted?.call(saved);
    Navigator.of(context).pop(saved);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          '✅ Payout details submitted! Track status anytime in Wallet or Notifications.',
        ),
        backgroundColor: Color(0xFF10B981),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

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

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    final Color statusColor = _statusColor(_currentRequest.status);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      padding: EdgeInsets.only(bottom: bottomInset),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF111622) : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(
          color: statusColor.withOpacity(0.45),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag handle
              Center(
                child: Container(
                  width: 42,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: ThemeService.border,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),

              // Header
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: statusColor.withOpacity(0.16),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: statusColor.withOpacity(0.45)),
                    ),
                    child: Icon(
                      _currentRequest.isPaid
                          ? Icons.verified_rounded
                          : Icons.account_balance_wallet_rounded,
                      color: statusColor,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Tournament Direct Payout',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 16.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${_currentRequest.tournamentTitle} • ${_currentRequest.teamName}',
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: statusColor.withOpacity(0.16),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: statusColor.withOpacity(0.5)),
                    ),
                    child: Text(
                      _currentRequest.displayStatusLabel,
                      style: TextStyle(
                        color: statusColor,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 14),

              // Direct Payout Summary Card (no hardcoded PKR share/pool breakdown)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(13),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF171E2E)
                      : const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'DIRECT TOURNAMENT PAYOUT',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.6,
                            ),
                          ),
                          const SizedBox(height: 3),
                          const Text(
                            'Admin Verified Direct Payout',
                            style: TextStyle(
                              color: Color(0xFF10B981),
                              fontSize: 16.5,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'EasyPaisa • JazzCash • Bank / IBAN • ${_currentRequest.gameName}',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.emoji_events_rounded,
                      color: Color(0xFFF59E0B),
                      size: 30,
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 14),

              // Reference note banner (shown when Paid or Rejected or admin added a note)
              if ((_currentRequest.referenceNote ?? '').trim().isNotEmpty) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(11),
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: statusColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: statusColor.withOpacity(0.45)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        _currentRequest.isRejected
                            ? Icons.warning_amber_rounded
                            : Icons.receipt_long_rounded,
                        color: statusColor,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _currentRequest.isRejected
                                  ? 'Admin Note — Please Correct & Re-submit'
                                  : 'Admin Reference Note',
                              style: TextStyle(
                                color: statusColor,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _currentRequest.referenceNote!.trim(),
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              // Read-only locked view when already submitted or paid
              if (!_currentRequest.canSubmitDetails) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: statusColor.withOpacity(0.09),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: statusColor.withOpacity(0.4)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            _currentRequest.isPaid
                                ? Icons.check_circle_rounded
                                : Icons.lock_clock_rounded,
                            color: statusColor,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _currentRequest.isPaid
                                  ? 'Payout Completed — Transfer Sent'
                                  : 'Payout Details Locked (Already Submitted)',
                              style: TextStyle(
                                color: statusColor,
                                fontSize: 13,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _buildReadOnlyRow(
                        'Method',
                        _currentRequest.displayMethodLabel,
                      ),
                      _buildReadOnlyRow(
                        'Account Holder',
                        _currentRequest.accountHolderName ?? '-',
                      ),
                      _buildReadOnlyRow(
                        'Account / IBAN',
                        _currentRequest.accountNumber ?? '-',
                      ),
                      if (_currentRequest.submittedAt != null)
                        _buildReadOnlyRow(
                          'Submitted',
                          DateFormat('dd MMM yyyy, hh:mm a')
                              .format(_currentRequest.submittedAt!.toLocal()),
                        ),
                      if (_currentRequest.paidAt != null)
                        _buildReadOnlyRow(
                          'Paid At',
                          DateFormat('dd MMM yyyy, hh:mm a')
                              .format(_currentRequest.paidAt!.toLocal()),
                        ),
                      const SizedBox(height: 8),
                      Text(
                        _currentRequest.isPaid
                            ? 'This tournament payout has been fulfilled. Duplicate submissions are disabled.'
                            : 'Your details are in the Admin Payout Requests queue. Duplicate submissions per tournament are blocked.',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),

                // Verified Payment Receipt Preview Card (when admin uploaded proof image)
                if (_currentRequest.hasProofImage) ...[
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981).withOpacity(0.10),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: const Color(0xFF10B981).withOpacity(0.45),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.receipt_long_rounded,
                              color: Color(0xFF10B981),
                              size: 18,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                _currentRequest.isPaid
                                    ? 'Verified Payment Receipt'
                                    : 'Attached Payment Proof',
                                style: const TextStyle(
                                  color: Color(0xFF10B981),
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: () => PayoutReceiptPreviewDialog.show(
                                context,
                                imageUrl: _currentRequest.proofImageUrl,
                                title: 'Payment Receipt',
                                subtitle:
                                    '${_currentRequest.tournamentTitle} • ${_currentRequest.teamName}',
                                referenceNote: _currentRequest.referenceNote,
                                paidAt: _currentRequest.paidAt,
                                methodLabel: _currentRequest.displayMethodLabel,
                              ),
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFF10B981),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              icon: const Icon(Icons.zoom_in_rounded, size: 15),
                              label: const Text(
                                'Full View',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        GestureDetector(
                          onTap: () => PayoutReceiptPreviewDialog.show(
                            context,
                            imageUrl: _currentRequest.proofImageUrl,
                            title: 'Payment Receipt',
                            subtitle:
                                '${_currentRequest.tournamentTitle} • ${_currentRequest.teamName}',
                            referenceNote: _currentRequest.referenceNote,
                            paidAt: _currentRequest.paidAt,
                            methodLabel: _currentRequest.displayMethodLabel,
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(11),
                            child: Container(
                              width: double.infinity,
                              height: 155,
                              color: Colors.black.withOpacity(0.25),
                              child: CachedNetworkImage(
                                imageUrl: _currentRequest.proofImageUrl!,
                                fit: BoxFit.cover,
                                placeholder: (_, __) => const Center(
                                  child: CircularProgressIndicator(
                                    color: Color(0xFF10B981),
                                    strokeWidth: 2.2,
                                  ),
                                ),
                                errorWidget: (_, __, ___) => Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.receipt_long_rounded,
                                        color: Color(0xFF10B981),
                                        size: 30,
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'Tap to open receipt',
                                        style: TextStyle(
                                          color: ThemeService.textSecondary,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 42,
                                child: ElevatedButton.icon(
                                  onPressed: () =>
                                      PayoutReceiptPreviewDialog.show(
                                    context,
                                    imageUrl: _currentRequest.proofImageUrl,
                                    title: 'Payment Receipt',
                                    subtitle:
                                        '${_currentRequest.tournamentTitle} • ${_currentRequest.teamName}',
                                    referenceNote: _currentRequest.referenceNote,
                                    paidAt: _currentRequest.paidAt,
                                    methodLabel:
                                        _currentRequest.displayMethodLabel,
                                  ),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF10B981),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                    elevation: 0,
                                  ),
                                  icon: const Icon(
                                    Icons.receipt_long_rounded,
                                    size: 16,
                                  ),
                                  label: const Text(
                                    'View Receipt',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SizedBox(
                                height: 42,
                                child: OutlinedButton.icon(
                                  onPressed: _openReceiptInChromeOrFallback,
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: const Color(0xFF38BDF8),
                                    side: BorderSide(
                                      color: const Color(0xFF38BDF8)
                                          .withOpacity(0.65),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                  ),
                                  icon: const Icon(
                                    Icons.open_in_browser_rounded,
                                    size: 16,
                                  ),
                                  label: const Text(
                                    'Open in Chrome',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w900,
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
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: ThemeService.cardSecondary,
                      foregroundColor: ThemeService.textPrimary,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text(
                      'Close',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ] else ...[
                // Editable Payout Submission Form (`pending_details` or `rejected`)
                Text(
                  'Select Preferred Payout Method',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    _buildMethodChoice(
                      keyValue: 'easypaisa',
                      label: 'EasyPaisa',
                      icon: Icons.phone_android_rounded,
                      color: const Color(0xFF10B981),
                    ),
                    const SizedBox(width: 8),
                    _buildMethodChoice(
                      keyValue: 'jazzcash',
                      label: 'JazzCash',
                      icon: Icons.account_balance_wallet_rounded,
                      color: const Color(0xFFEF4444),
                    ),
                    const SizedBox(width: 8),
                    _buildMethodChoice(
                      keyValue: 'bank_iban',
                      label: 'Bank / IBAN',
                      icon: Icons.account_balance_rounded,
                      color: const Color(0xFF38BDF8),
                    ),
                  ],
                ),
                const SizedBox(height: 14),

                if (_selectedMethod == 'bank_iban') ...[
                  _buildInputField(
                    controller: _bankNameCtrl,
                    label: 'Bank Name',
                    hint: 'e.g., Meezan Bank, HBL, UBL, SadaPay',
                    icon: Icons.account_balance_rounded,
                  ),
                  const SizedBox(height: 12),
                ],

                _buildInputField(
                  controller: _holderNameCtrl,
                  label: 'Account Holder Full Name',
                  hint: 'Enter exact name on account',
                  icon: Icons.person_outline_rounded,
                  textCapitalization: TextCapitalization.words,
                ),
                const SizedBox(height: 12),

                _buildInputField(
                  controller: _accountNumberCtrl,
                  label: _selectedMethod == 'bank_iban'
                      ? 'Bank Account Number / IBAN'
                      : '${_selectedMethod == 'easypaisa' ? 'EasyPaisa' : 'JazzCash'} Mobile Number',
                  hint: _selectedMethod == 'bank_iban'
                      ? 'e.g., PK36MEZN0002130101234567'
                      : 'e.g., 03001234567',
                  icon: _selectedMethod == 'bank_iban'
                      ? Icons.credit_card_rounded
                      : Icons.dialpad_rounded,
                  keyboardType: _selectedMethod == 'bank_iban'
                      ? TextInputType.text
                      : TextInputType.phone,
                ),
                const SizedBox(height: 12),

                _buildInputField(
                  controller: _confirmAccountCtrl,
                  label: _selectedMethod == 'bank_iban'
                      ? 'Confirm Bank Account / IBAN'
                      : 'Confirm Mobile Account Number',
                  hint: 'Re-enter account number to confirm',
                  icon: Icons.verified_user_outlined,
                  keyboardType: _selectedMethod == 'bank_iban'
                      ? TextInputType.text
                      : TextInputType.phone,
                ),

                if (_inlineError != null && _inlineError!.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF4655).withOpacity(0.14),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: const Color(0xFFFF4655).withOpacity(0.5),
                      ),
                    ),
                    child: Text(
                      _inlineError!,
                      style: const TextStyle(
                        color: Color(0xFFFF4655),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],

                const SizedBox(height: 14),
                Text(
                  'One submission allowed per player per tournament. Please verify your account number carefully before submitting.',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 14),

                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton.icon(
                    onPressed: _isSubmitting ? null : _handleSubmit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF10B981),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: _isSubmitting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.send_rounded, size: 18),
                    label: Text(
                      _isSubmitting
                          ? 'Submitting Payout Details...'
                          : (_currentRequest.isRejected
                              ? 'Re-submit Payout Details'
                              : 'Submit Payout Details'),
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                      ),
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

  Widget _buildReadOnlyRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMethodChoice({
    required String keyValue,
    required String label,
    required IconData icon,
    required Color color,
  }) {
    final bool selected = _selectedMethod == keyValue;
    return Expanded(
      child: InkWell(
        onTap: _isSubmitting
            ? null
            : () {
                setState(() {
                  _selectedMethod = keyValue;
                  _inlineError = null;
                });
              },
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 6),
          decoration: BoxDecoration(
            color: selected
                ? color.withOpacity(0.18)
                : ThemeService.cardSecondary,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? color : ThemeService.border,
              width: selected ? 1.6 : 1.0,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                color: selected ? color : ThemeService.textSecondary,
                size: 19,
              ),
              const SizedBox(height: 5),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? color : ThemeService.textPrimary,
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInputField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    TextCapitalization textCapitalization = TextCapitalization.none,
  }) {
    return TextField(
      controller: controller,
      enabled: !_isSubmitting,
      keyboardType: keyboardType,
      textCapitalization: textCapitalization,
      style: TextStyle(
        color: ThemeService.textPrimary,
        fontSize: 13.5,
        fontWeight: FontWeight.w700,
      ),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        labelStyle: TextStyle(
          color: ThemeService.textSecondary,
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
        ),
        hintStyle: TextStyle(
          color: ThemeService.textSecondary.withOpacity(0.65),
          fontSize: 12,
        ),
        prefixIcon: Icon(icon, color: const Color(0xFF10B981), size: 19),
        filled: true,
        fillColor: ThemeService.cardSecondary,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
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
          borderSide: const BorderSide(color: Color(0xFF10B981), width: 1.5),
        ),
      ),
    );
  }
}
