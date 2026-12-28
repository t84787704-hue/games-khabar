import 'package:cached_network_image/cached_network_image.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/team_service.dart';
import '../../services/theme_service.dart';
import '../../services/tournament_entry_payment_service.dart';

/// Admin panel tab for configuring the global Entry Fee Payment Account and
/// reviewing/accepting/rejecting player entry-fee payment proofs.
/// Only when Admin clicks "Accept" does the entry transition to Registered and
/// consume a confirmed tournament slot.
class AdminEntryPaymentsTab extends StatefulWidget {
  const AdminEntryPaymentsTab({super.key});

  @override
  State<AdminEntryPaymentsTab> createState() => _AdminEntryPaymentsTabState();
}

class _AdminEntryPaymentsTabState extends State<AdminEntryPaymentsTab> {
  List<TournamentEntryPaymentRequest> _requests = [];
  List<TournamentPaymentAccountConfig> _configuredAccounts = [];
  bool _isLoading = true;
  String _selectedFilter = 'pending'; // 'pending' | 'delivered' | 'rejected' | 'all'
  final Set<String> _processingWeekKeys = <String>{};

  TournamentPaymentAccountConfig get _accountConfig =>
      _configuredAccounts.isNotEmpty
          ? _configuredAccounts.first
          : const TournamentPaymentAccountConfig();

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData({bool forceRefresh = true}) async {
    if (mounted) {
      setState(() => _isLoading = true);
    }
    try {
      final results = await Future.wait([
        TournamentEntryPaymentService.instance
            .fetchGlobalPaymentAccounts(forceRefresh: forceRefresh),
        TournamentEntryPaymentService.instance
            .fetchAllAdminEntryPayments(forceRefresh: forceRefresh),
      ]);
      if (mounted) {
        setState(() {
          _configuredAccounts =
              results[0] as List<TournamentPaymentAccountConfig>;
          _requests = results[1] as List<TournamentEntryPaymentRequest>;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  List<TournamentEntryPaymentRequest> get _filteredRequests {
    if (_selectedFilter == 'all') return _requests;
    return _requests.where((r) => r.status == _selectedFilter).toList();
  }

  int _countByStatus(String status) {
    if (status == 'all') return _requests.length;
    return _requests.where((r) => r.status == status).length;
  }

  String _formatDate(DateTime? dt) {
    if (dt == null) return 'Just now';
    return DateFormat('dd MMM yyyy • hh:mm a').format(dt.toLocal());
  }

  Future<void> _openEditPaymentAccountDialog() async {
    final Map<String, TournamentPaymentAccountConfig> draftByMethod = {};
    for (final acc in _configuredAccounts) {
      if (acc.isConfigured) {
        draftByMethod[acc.displayMethod] = acc;
      }
    }

    String selectedMethod = _configuredAccounts.isNotEmpty &&
            TournamentEntryPaymentService.paymentMethodOptions
                .contains(_configuredAccounts.first.displayMethod)
        ? _configuredAccounts.first.displayMethod
        : TournamentEntryPaymentService.paymentMethodOptions.first;

    final initialDraft = draftByMethod[selectedMethod];
    final titleController =
        TextEditingController(text: initialDraft?.accountTitle ?? '');
    final numberController =
        TextEditingController(text: initialDraft?.accountNumber ?? '');
    final noteController =
        TextEditingController(text: initialDraft?.instructions ?? '');
    bool isSaving = false;

    void syncCurrentFieldsToDraft() {
      final number = numberController.text.trim();
      final title = titleController.text.trim();
      final note = noteController.text.trim();
      if (number.isNotEmpty) {
        draftByMethod[selectedMethod] = TournamentPaymentAccountConfig(
          method: selectedMethod,
          accountTitle: title,
          accountNumber: number,
          instructions: note,
        );
      } else {
        draftByMethod.remove(selectedMethod);
      }
    }

    void loadMethodIntoFields(String method) {
      selectedMethod = method;
      final existing = draftByMethod[method];
      titleController.text = existing?.accountTitle ?? '';
      numberController.text = existing?.accountNumber ?? '';
      noteController.text = existing?.instructions ?? '';
    }

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final isDark = ThemeService.isDarkMode;
          final accentGreen =
              isDark ? const Color(0xFF00FF88) : const Color(0xFF00A855);
          return AlertDialog(
            backgroundColor: ThemeService.card,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: ThemeService.border),
            ),
            title: Row(
              children: [
                Icon(Icons.account_balance_wallet_rounded,
                    color: accentGreen, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Entry Fee Payment Accounts',
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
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
                    'Select a method below to configure its account details. You can save multiple methods (EasyPaisa, JazzCash, SadaPay, NayaPay, Bank Transfer) and players will see them in the Entry Fee Payment popup.',
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Payment Methods',
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: TournamentEntryPaymentService.paymentMethodOptions
                        .map((method) {
                      final selected = selectedMethod == method;
                      final hasSaved =
                          draftByMethod[method]?.isConfigured == true;
                      return ChoiceChip(
                        label: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (hasSaved) ...[
                              Icon(
                                Icons.check_circle_rounded,
                                size: 13,
                                color: selected ? Colors.black : accentGreen,
                              ),
                              const SizedBox(width: 4),
                            ],
                            Text(
                              method,
                              style: TextStyle(
                                color: selected
                                    ? Colors.black
                                    : ThemeService.textPrimary,
                                fontWeight: FontWeight.w800,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                        selected: selected,
                        selectedColor: const Color(0xFF00FF88),
                        backgroundColor: ThemeService.cardSecondary,
                        side: BorderSide(
                          color: selected
                              ? const Color(0xFF00FF88)
                              : (hasSaved
                                  ? accentGreen.withOpacity(0.55)
                                  : ThemeService.border),
                        ),
                        onSelected: isSaving
                            ? null
                            : (_) => setDialogState(() {
                                  syncCurrentFieldsToDraft();
                                  loadMethodIntoFields(method);
                                }),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: titleController,
                    enabled: !isSaving,
                    onChanged: (_) => setDialogState(syncCurrentFieldsToDraft),
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: InputDecoration(
                      labelText: '$selectedMethod Account Title',
                      hintText: 'e.g., Muhammad Ali',
                      filled: true,
                      fillColor: ThemeService.cardSecondary,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: numberController,
                    enabled: !isSaving,
                    onChanged: (_) => setDialogState(syncCurrentFieldsToDraft),
                    keyboardType: selectedMethod == 'Bank Transfer'
                        ? TextInputType.text
                        : TextInputType.phone,
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                    decoration: InputDecoration(
                      labelText: selectedMethod == 'Bank Transfer'
                          ? 'Bank Account / IBAN *'
                          : '$selectedMethod Account Number *',
                      hintText: selectedMethod == 'Bank Transfer'
                          ? 'e.g., PK00XXXX0000000000000000'
                          : 'e.g., 03XX-XXXXXXX',
                      filled: true,
                      fillColor: ThemeService.cardSecondary,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteController,
                    enabled: !isSaving,
                    onChanged: (_) => setDialogState(syncCurrentFieldsToDraft),
                    maxLines: 2,
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 13,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Optional Instructions ($selectedMethod)',
                      hintText:
                          'e.g., Send exact entry fee and upload clear screenshot',
                      filled: true,
                      fillColor: ThemeService.cardSecondary,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                  if (numberController.text.trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: isSaving
                            ? null
                            : () => setDialogState(() {
                                  titleController.clear();
                                  numberController.clear();
                                  noteController.clear();
                                  draftByMethod.remove(selectedMethod);
                                }),
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 16,
                          color: Color(0xFFFF4655),
                        ),
                        label: Text(
                          'Remove $selectedMethod',
                          style: const TextStyle(
                            color: Color(0xFFFF4655),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSaving ? null : () => Navigator.pop(ctx, false),
                child: Text(
                  'Cancel',
                  style: TextStyle(color: ThemeService.textSecondary),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF00FF88),
                  foregroundColor: Colors.black,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: isSaving
                    ? null
                    : () async {
                        syncCurrentFieldsToDraft();
                        final List<TournamentPaymentAccountConfig> toSave = [];
                        for (final m in TournamentEntryPaymentService
                            .paymentMethodOptions) {
                          final item = draftByMethod[m];
                          if (item != null && item.isConfigured) {
                            toSave.add(item);
                          }
                        }
                        for (final entry in draftByMethod.entries) {
                          if (!TournamentEntryPaymentService
                                  .paymentMethodOptions
                                  .contains(entry.key) &&
                              entry.value.isConfigured) {
                            toSave.add(entry.value);
                          }
                        }
                        if (toSave.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Please enter at least one Account Number before saving.',
                              ),
                              backgroundColor: Color(0xFFFF4655),
                            ),
                          );
                          return;
                        }
                        setDialogState(() => isSaving = true);
                        try {
                          await TournamentEntryPaymentService.instance
                              .saveGlobalPaymentAccounts(toSave);
                          if (mounted) {
                            setState(() => _configuredAccounts = toSave);
                          }
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } catch (e) {
                          setDialogState(() => isSaving = false);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('Failed to save accounts: $e'),
                                backgroundColor: const Color(0xFFFF4655),
                              ),
                            );
                          }
                        }
                      },
                child: isSaving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.black,
                        ),
                      )
                    : Text(
                        'Save (${draftByMethod.length})',
                        style: const TextStyle(fontWeight: FontWeight.w900),
                      ),
              ),
            ],
          );
        },
      ),
    );

    titleController.dispose();
    numberController.dispose();
    noteController.dispose();

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '✅ Saved ${_configuredAccounts.length} Admin payment ${_configuredAccounts.length == 1 ? 'account' : 'accounts'}!',
          ),
          backgroundColor: const Color(0xFF00A855),
        ),
      );
    }
  }

  /// Opens proof screenshot strictly inside an in-app zoomable modal (never
  /// launching external browser / Chrome or exposing raw storage links).
  void _openInAppProofPreview(TournamentEntryPaymentRequest req) {
    if (req.proofImageUrl.trim().isEmpty) return;
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withOpacity(0.9),
      builder: (ctx) => Dialog(
        backgroundColor: ThemeService.card,
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: ThemeService.border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
              child: Row(
                children: [
                  const Icon(
                    Icons.receipt_long_rounded,
                    color: Color(0xFF00FF88),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Payment Proof • ${req.requestCode}',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w900,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '${req.tournamentTitle} • PKR ${TeamService.formatCoinCount(req.amountPkr)}',
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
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
            Divider(height: 1, color: ThemeService.border),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.68,
              ),
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.5,
                child: CachedNetworkImage(
                  imageUrl: req.proofImageUrl,
                  fit: BoxFit.contain,
                  placeholder: (_, __) => const SizedBox(
                    height: 220,
                    child: Center(
                      child: CircularProgressIndicator(
                        color: Color(0xFF00FF88),
                      ),
                    ),
                  ),
                  errorWidget: (_, __, ___) => SizedBox(
                    height: 200,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.broken_image_outlined,
                            color: ThemeService.textSecondary,
                            size: 36,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Unable to load payment screenshot',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      req.transactionId.isNotEmpty
                          ? 'TID: ${req.transactionId} (${req.paymentMethod})'
                          : 'Method: ${req.paymentMethod} • Pinch to zoom',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text(
                      'Close',
                      style: TextStyle(
                        color: Color(0xFF00FF88),
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _handleAccept(TournamentEntryPaymentRequest req) async {
    if (_processingWeekKeys.contains(req.weekKey)) return;
    setState(() => _processingWeekKeys.add(req.weekKey));
    try {
      await TournamentEntryPaymentService.instance.approveEntryPayment(req);
      if (mounted) {
        setState(() {
          _requests = _requests
              .map((r) => r.weekKey == req.weekKey
                  ? r.copyWith(
                      status: 'delivered',
                      reviewedAt: DateTime.now().toUtc(),
                    )
                  : r)
              .toList();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '✅ Accepted! ${req.isSinglePlayerSlot ? req.userName : (req.teamName.isNotEmpty ? req.teamName : req.userName)} is now Registered for ${req.tournamentTitle}.',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            backgroundColor: const Color(0xFF00A855),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not accept entry: $e'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _processingWeekKeys.remove(req.weekKey));
      }
    }
  }

  Future<void> _handleReject(TournamentEntryPaymentRequest req) async {
    if (_processingWeekKeys.contains(req.weekKey)) return;
    final reasonController = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: ThemeService.border),
        ),
        title: Text(
          'Reject Entry Payment',
          style: TextStyle(
            color: ThemeService.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w900,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Rejecting keeps the tournament slot free and lets the player re-submit valid payment proof.',
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 12,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: reasonController,
              maxLines: 2,
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 13,
              ),
              decoration: InputDecoration(
                labelText: 'Rejection Reason',
                hintText: 'e.g., Incorrect TID or blurry screenshot',
                filled: true,
                fillColor: ThemeService.cardSecondary,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'Cancel',
              style: TextStyle(color: ThemeService.textSecondary),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, reasonController.text.trim()),
            child: const Text(
              'Reject Entry',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
    reasonController.dispose();

    if (reason == null) return;
    setState(() => _processingWeekKeys.add(req.weekKey));
    try {
      await TournamentEntryPaymentService.instance
          .rejectEntryPayment(req, reason: reason);
      if (mounted) {
        setState(() {
          _requests = _requests
              .map((r) => r.weekKey == req.weekKey
                  ? r.copyWith(
                      status: 'rejected',
                      rejectionReason: reason.isNotEmpty
                          ? reason
                          : 'Payment proof could not be verified.',
                      reviewedAt: DateTime.now().toUtc(),
                    )
                  : r)
              .toList();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('❌ Entry payment rejected and player notified.'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not reject entry: $e'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _processingWeekKeys.remove(req.weekKey));
      }
    }
  }

  Widget _buildAccountConfigCard() {
    final isDark = ThemeService.isDarkMode;
    final configured = _accountConfig.isConfigured;
    final accent = configured
        ? (isDark ? const Color(0xFF00FF88) : const Color(0xFF00A855))
        : (isDark ? const Color(0xFFFFB020) : const Color(0xFFD97706));

    return Container(
      margin: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: accent.withOpacity(0.45), width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: accent.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.account_balance_wallet_rounded,
                  color: accent,
                  size: 19,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Admin Payment Accounts',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      configured
                          ? '${_configuredAccounts.length} ${_configuredAccounts.length == 1 ? 'method' : 'methods'} configured (${_configuredAccounts.map((a) => a.displayMethod).join(', ')})'
                          : 'Not configured yet — tap Set Up to add account details',
                      style: TextStyle(
                        color: configured
                            ? ThemeService.textSecondary
                            : accent,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: _openEditPaymentAccountDialog,
                icon: Icon(Icons.edit_rounded, size: 15, color: accent),
                label: Text(
                  configured ? 'Edit' : 'Set Up',
                  style: TextStyle(
                    color: accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          if (configured) ...[
            const SizedBox(height: 10),
            for (int idx = 0; idx < _configuredAccounts.length; idx++) ...[
              Builder(
                builder: (context) {
                  final acc = _configuredAccounts[idx];
                  return Container(
                    margin: EdgeInsets.only(
                      bottom: idx < _configuredAccounts.length - 1 ? 8 : 0,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 8,
                    ),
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
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: accent.withOpacity(0.14),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                acc.displayMethod,
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                acc.displayTitle,
                                style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            IconButton(
                              tooltip: 'Copy Account Number',
                              constraints: const BoxConstraints(
                                minWidth: 36,
                                minHeight: 36,
                              ),
                              padding: EdgeInsets.zero,
                              onPressed: () {
                                Clipboard.setData(
                                  ClipboardData(text: acc.accountNumber),
                                );
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      '${acc.displayMethod} number copied!',
                                    ),
                                    duration: const Duration(seconds: 2),
                                  ),
                                );
                              },
                              icon: Icon(
                                Icons.copy_rounded,
                                size: 17,
                                color: accent,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          acc.accountNumber,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.4,
                          ),
                        ),
                        if (acc.instructions.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            acc.instructions,
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 11,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildFilterBar() {
    final filters = <Map<String, String>>[
      {'key': 'pending', 'label': 'Pending'},
      {'key': 'delivered', 'label': 'Approved'},
      {'key': 'rejected', 'label': 'Rejected'},
      {'key': 'all', 'label': 'All'},
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: filters.map((f) {
                  final key = f['key']!;
                  final label = f['label']!;
                  final count = _countByStatus(key);
                  final selected = _selectedFilter == key;
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      selected: selected,
                      selectedColor: const Color(0xFF00FF88),
                      backgroundColor: ThemeService.card,
                      side: BorderSide(
                        color: selected
                            ? const Color(0xFF00FF88)
                            : ThemeService.border,
                      ),
                      label: Text(
                        '$label ($count)',
                        style: TextStyle(
                          color: selected
                              ? Colors.black
                              : ThemeService.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      onSelected: (_) =>
                          setState(() => _selectedFilter = key),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Refresh Entry Payments',
            onPressed: _isLoading ? null : () => _loadData(forceRefresh: true),
            icon: Icon(
              Icons.refresh_rounded,
              color: ThemeService.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRequestCard(TournamentEntryPaymentRequest req) {
    final isDark = ThemeService.isDarkMode;
    final bool isBusy = _processingWeekKeys.contains(req.weekKey);
    final Color statusColor = req.isApproved
        ? (isDark ? const Color(0xFF00FF88) : const Color(0xFF00A855))
        : req.isRejected
            ? const Color(0xFFFF4655)
            : (isDark ? const Color(0xFFFFB020) : const Color(0xFFD97706));
    final String statusLabel = req.isApproved
        ? 'APPROVED'
        : req.isRejected
            ? 'REJECTED'
            : 'PENDING';

    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: req.isPending
              ? statusColor.withOpacity(0.45)
              : ThemeService.border,
          width: req.isPending ? 1.2 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      req.tournamentTitle.isNotEmpty
                          ? req.tournamentTitle
                          : 'Reward Tournament',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        _metaTag(
                          'PKR ${TeamService.formatCoinCount(req.amountPkr)}',
                          const Color(0xFF00FF88),
                          isDark,
                        ),
                        _metaTag(
                          req.format.isNotEmpty ? req.format : 'Solo',
                          const Color(0xFF38BDF8),
                          isDark,
                        ),
                        _metaTag(
                          req.paymentMethod.isNotEmpty
                              ? req.paymentMethod
                              : 'Transfer',
                          const Color(0xFFFFD700),
                          isDark,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: statusColor.withOpacity(0.5)),
                ),
                child: Text(
                  statusLabel,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.4,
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
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: ThemeService.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _infoRow(
                  'Player',
                  req.userName.isNotEmpty ? req.userName : req.userId,
                ),
                if (!req.isSinglePlayerSlot && req.teamName.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  _infoRow('Squad', req.teamName),
                ],
                const SizedBox(height: 4),
                _infoRow('Request ID', req.requestCode),
                if (req.transactionId.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: _infoRow('Transaction ID', req.transactionId),
                      ),
                      InkWell(
                        onTap: () {
                          Clipboard.setData(
                            ClipboardData(text: req.transactionId),
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Transaction ID copied!'),
                              duration: Duration(seconds: 2),
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            Icons.copy_rounded,
                            size: 15,
                            color: ThemeService.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 4),
                _infoRow('Submitted', _formatDate(req.createdAt)),
              ],
            ),
          ),
          if (req.proofImageUrl.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            GestureDetector(
              onTap: () => _openInAppProofPreview(req),
              child: Container(
                height: 136,
                width: double.infinity,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    CachedNetworkImage(
                      imageUrl: req.proofImageUrl,
                      fit: BoxFit.cover,
                      placeholder: (_, __) => const Center(
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF00FF88),
                        ),
                      ),
                      errorWidget: (_, __, ___) => Center(
                        child: Icon(
                          Icons.broken_image_outlined,
                          color: ThemeService.textSecondary,
                          size: 28,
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
                          color: Colors.black.withOpacity(0.75),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.zoom_in_rounded,
                              color: Color(0xFF00FF88),
                              size: 14,
                            ),
                            SizedBox(width: 4),
                            Text(
                              'Tap to Preview Proof',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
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
          ],
          if (req.isRejected && req.rejectionReason.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: const Color(0xFFFF4655).withOpacity(0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFFFF4655).withOpacity(0.35),
                ),
              ),
              child: Text(
                'Reason: ${req.rejectionReason}',
                style: const TextStyle(
                  color: Color(0xFFFF4655),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
          if (req.isPending) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      foregroundColor: const Color(0xFFFF4655),
                      side: const BorderSide(
                        color: Color(0xFFFF4655),
                        width: 1.2,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(11),
                      ),
                    ),
                    onPressed: isBusy ? null : () => _handleReject(req),
                    icon: const Icon(Icons.close_rounded, size: 17),
                    label: const Text(
                      'Reject',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      backgroundColor: const Color(0xFF00FF88),
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(11),
                      ),
                    ),
                    onPressed: isBusy ? null : () => _handleAccept(req),
                    icon: isBusy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.black,
                            ),
                          )
                        : const Icon(Icons.check_circle_rounded, size: 17),
                    label: Text(
                      isBusy ? 'Confirming...' : 'Accept & Register',
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _metaTag(String text, Color color, bool isDark) {
    final fg = color == const Color(0xFF00FF88) && !isDark
        ? const Color(0xFF008F4C)
        : color == const Color(0xFFFFD700) && !isDark
            ? const Color(0xFFB45309)
            : color;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withOpacity(0.4)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: fg,
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 96,
          child: Text(
            label,
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = _filteredRequests;
    return Container(
      color: ThemeService.bg,
      child: RefreshIndicator(
        color: const Color(0xFF00FF88),
        onRefresh: () => _loadData(forceRefresh: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            _buildAccountConfigCard(),
            _buildFilterBar(),
            if (_isLoading && _requests.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Center(
                  child: CircularProgressIndicator(color: Color(0xFF00FF88)),
                ),
              )
            else if (visible.isEmpty)
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
                child: Column(
                  children: [
                    Icon(
                      Icons.fact_check_outlined,
                      size: 46,
                      color: ThemeService.textSecondary.withOpacity(0.6),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _selectedFilter == 'pending'
                          ? 'No pending entry payments'
                          : 'No entry payment records found',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'When players submit PKR entry-fee payment proofs, they will appear here for approval before confirming slots.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              )
            else
              ...visible.map(_buildRequestCard),
          ],
        ),
      ),
    );
  }
}
