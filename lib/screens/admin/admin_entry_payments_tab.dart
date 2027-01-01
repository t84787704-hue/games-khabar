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
  bool _setupExpanded = false;
  bool _isSavingAccounts = false;
  bool _draftIsActive = true;
  String _selectedSetupMethod =
      TournamentEntryPaymentService.paymentMethodOptions.first;
  String _selectedFilter = 'pending'; // 'pending' | 'delivered' | 'rejected' | 'all'
  final Set<String> _processingWeekKeys = <String>{};
  final Set<String> _busyAccountMethods = <String>{};

  late final Map<String, TextEditingController> _titleControllers = {
    for (final m in TournamentEntryPaymentService.paymentMethodOptions)
      m: TextEditingController(),
  };
  late final Map<String, TextEditingController> _numberControllers = {
    for (final m in TournamentEntryPaymentService.paymentMethodOptions)
      m: TextEditingController(),
  };
  late final Map<String, TextEditingController> _instructionsControllers = {
    for (final m in TournamentEntryPaymentService.paymentMethodOptions)
      m: TextEditingController(),
  };
  final TextEditingController _bankNameController = TextEditingController();

  List<TournamentPaymentAccountConfig> get _activeConfiguredAccounts =>
      _configuredAccounts.where((a) => a.isActiveAndConfigured).toList();

  TournamentPaymentAccountConfig? _savedAccountForMethod(String method) {
    final target =
        TournamentPaymentAccountConfig.normalizeMethodName(method).toLowerCase();
    for (final acc in _configuredAccounts) {
      if (acc.displayMethod.toLowerCase() == target) return acc;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    for (final c in _titleControllers.values) {
      c.dispose();
    }
    for (final c in _numberControllers.values) {
      c.dispose();
    }
    for (final c in _instructionsControllers.values) {
      c.dispose();
    }
    _bankNameController.dispose();
    super.dispose();
  }

  void _syncSetupControllersFromAccounts(
    List<TournamentPaymentAccountConfig> accounts,
  ) {
    final Map<String, TournamentPaymentAccountConfig> byMethod = {
      for (final acc in accounts) acc.displayMethod: acc,
    };
    for (final m in TournamentEntryPaymentService.paymentMethodOptions) {
      final acc = byMethod[m];
      _titleControllers[m]?.text = acc?.accountTitle ?? '';
      _numberControllers[m]?.text = acc?.accountNumber ?? '';
      _instructionsControllers[m]?.text = acc?.instructions ?? '';
    }
    _bankNameController.text = byMethod['Bank Transfer']?.bankName ?? '';
    _draftIsActive = byMethod[_selectedSetupMethod]?.isActive ?? true;
  }

  void _selectSetupMethod(String method) {
    final saved = _savedAccountForMethod(method);
    setState(() {
      _selectedSetupMethod = method;
      _draftIsActive = saved?.isActive ?? true;
    });
  }

  Future<void> _loadData({bool forceRefresh = true}) async {
    if (mounted) {
      setState(() => _isLoading = true);
    }
    try {
      final results = await Future.wait([
        TournamentEntryPaymentService.instance.fetchGlobalPaymentAccounts(
          forceRefresh: forceRefresh,
          includeInactive: true,
        ),
        TournamentEntryPaymentService.instance
            .fetchAllAdminEntryPayments(forceRefresh: forceRefresh),
      ]);
      if (mounted) {
        final loadedAccounts =
            results[0] as List<TournamentPaymentAccountConfig>;
        if (!_isSavingAccounts) {
          _syncSetupControllersFromAccounts(loadedAccounts);
        }
        setState(() {
          _configuredAccounts = loadedAccounts;
          if (loadedAccounts.isEmpty) {
            _setupExpanded = true;
          }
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

  Future<void> _saveSelectedPaymentAccount() async {
    if (_isSavingAccounts) return;
    final method = _selectedSetupMethod;
    final title = _titleControllers[method]?.text.trim() ?? '';
    final number = _numberControllers[method]?.text.trim() ?? '';
    final instructions = _instructionsControllers[method]?.text.trim() ?? '';
    final bankName =
        method == 'Bank Transfer' ? _bankNameController.text.trim() : '';

    if (number.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Please enter an account number for $method.'),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
      return;
    }

    setState(() => _isSavingAccounts = true);
    try {
      final updatedAll = await TournamentEntryPaymentService.instance
          .upsertAdminPaymentAccount(
        TournamentPaymentAccountConfig(
          method: method,
          accountTitle: title,
          accountNumber: number,
          bankName: bankName,
          instructions: instructions,
          isActive: _draftIsActive,
        ),
      );
      if (!mounted) return;
      _syncSetupControllersFromAccounts(updatedAll);
      setState(() {
        _configuredAccounts = updatedAll;
        _isSavingAccounts = false;
        _setupExpanded = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$method account saved permanently (${_draftIsActive ? 'Active' : 'Disabled'}).',
          ),
          backgroundColor: const Color(0xFF00A855),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSavingAccounts = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to save $method account: $e'),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
    }
  }

  Future<void> _toggleAccountActive(
    TournamentPaymentAccountConfig acc,
    bool nextActive,
  ) async {
    final key = acc.displayMethod.toLowerCase();
    if (_busyAccountMethods.contains(key)) return;
    setState(() => _busyAccountMethods.add(key));
    try {
      final updatedAll = await TournamentEntryPaymentService.instance
          .setAdminPaymentAccountActive(acc.displayMethod, nextActive);
      if (!mounted) return;
      _syncSetupControllersFromAccounts(updatedAll);
      setState(() {
        _configuredAccounts = updatedAll;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${acc.displayMethod} ${nextActive ? 'enabled' : 'disabled'}.',
          ),
          backgroundColor:
              nextActive ? const Color(0xFF00A855) : const Color(0xFFD97706),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not update ${acc.displayMethod}: $e'),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _busyAccountMethods.remove(key));
      }
    }
  }

  Future<void> _confirmDeletePaymentAccount(
    TournamentPaymentAccountConfig acc,
  ) async {
    final key = acc.displayMethod.toLowerCase();
    if (_busyAccountMethods.contains(key)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: ThemeService.border),
        ),
        title: Row(
          children: [
            const Icon(Icons.delete_forever_rounded, color: Color(0xFFFF4655)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Delete ${acc.displayMethod} Account?',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          'Permanently remove ${acc.displayMethod} (${acc.accountNumber}) from Admin Payment Accounts? Players will no longer see this account until you add it again.',
          style: TextStyle(
            color: ThemeService.textSecondary,
            fontSize: 12.5,
            height: 1.4,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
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
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Delete Account',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busyAccountMethods.add(key));
    try {
      final remaining = await TournamentEntryPaymentService.instance
          .deleteAdminPaymentAccount(acc.displayMethod);
      if (!mounted) return;
      _syncSetupControllersFromAccounts(remaining);
      setState(() {
        _configuredAccounts = remaining;
        if (remaining.isEmpty) {
          _setupExpanded = true;
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${acc.displayMethod} payment account deleted.'),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to delete ${acc.displayMethod}: $e'),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _busyAccountMethods.remove(key));
      }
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
    final activeList = _activeConfiguredAccounts;
    final bool hasActive = activeList.isNotEmpty;
    final accent = hasActive
        ? (isDark ? const Color(0xFF00FF88) : const Color(0xFF00A855))
        : (isDark ? const Color(0xFFFFB020) : const Color(0xFFD97706));
    final activeTitleCtrl = _titleControllers[_selectedSetupMethod]!;
    final activeNumberCtrl = _numberControllers[_selectedSetupMethod]!;
    final activeInstructionsCtrl =
        _instructionsControllers[_selectedSetupMethod]!;
    final bool isBankSelected = _selectedSetupMethod == 'Bank Transfer';
    final TournamentPaymentAccountConfig? savedSelected =
        _savedAccountForMethod(_selectedSetupMethod);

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
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      hasActive
                          ? '${activeList.length} active of ${_configuredAccounts.length} saved (${activeList.map((a) => a.displayMethod).join(', ')})'
                          : (_configuredAccounts.isNotEmpty
                              ? '${_configuredAccounts.length} saved (all disabled — toggle one ON below)'
                              : 'Add EasyPaisa, JazzCash, SadaPay, NayaPay or Bank Transfer'),
                      style: TextStyle(
                        color: hasActive ? ThemeService.textSecondary : accent,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: _isSavingAccounts
                    ? null
                    : () => setState(() => _setupExpanded = !_setupExpanded),
                icon: Icon(
                  _setupExpanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.add_circle_outline_rounded,
                  size: 17,
                  color: accent,
                ),
                label: Text(
                  _setupExpanded ? 'Close' : 'Add / Edit',
                  style: TextStyle(
                    color: accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Stored permanently for all Official & Hosted tournaments. Deleting or finishing tournaments will never remove these accounts.',
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 10.8,
              height: 1.3,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (_configuredAccounts.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (int idx = 0; idx < _configuredAccounts.length; idx++) ...[
              Builder(
                builder: (context) {
                  final acc = _configuredAccounts[idx];
                  final bool isBusyMethod = _busyAccountMethods
                      .contains(acc.displayMethod.toLowerCase());
                  final Color statusAccent = acc.isActive
                      ? (isDark
                          ? const Color(0xFF00FF88)
                          : const Color(0xFF00A855))
                      : (isDark
                          ? const Color(0xFFFFB020)
                          : const Color(0xFFD97706));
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
                      border: Border.all(
                        color: acc.isActive
                            ? statusAccent.withOpacity(0.45)
                            : ThemeService.border,
                      ),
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
                                color: statusAccent.withOpacity(0.14),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                acc.bankName.isNotEmpty
                                    ? '${acc.displayMethod} • ${acc.bankName}'
                                    : acc.displayMethod,
                                style: TextStyle(
                                  color: statusAccent,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: statusAccent.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                acc.isActive ? 'ACTIVE' : 'DISABLED',
                                style: TextStyle(
                                  color: statusAccent,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ),
                            const Spacer(),
                            if (isBusyMethod)
                              const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            else
                              Switch(
                                value: acc.isActive,
                                activeColor: const Color(0xFF00FF88),
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                onChanged: (val) =>
                                    _toggleAccountActive(acc, val),
                              ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    acc.displayTitle,
                                    style: TextStyle(
                                      color: ThemeService.textSecondary,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    acc.accountNumber,
                                    style: TextStyle(
                                      color: ThemeService.textPrimary,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.4,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: 'Copy Account Number',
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
                                color: statusAccent,
                              ),
                            ),
                            IconButton(
                              tooltip: 'Edit ${acc.displayMethod}',
                              onPressed: isBusyMethod
                                  ? null
                                  : () {
                                      _selectSetupMethod(acc.displayMethod);
                                      setState(() => _setupExpanded = true);
                                    },
                              icon: Icon(
                                Icons.edit_rounded,
                                size: 17,
                                color: ThemeService.textSecondary,
                              ),
                            ),
                            IconButton(
                              tooltip: 'Delete ${acc.displayMethod}',
                              onPressed: isBusyMethod
                                  ? null
                                  : () => _confirmDeletePaymentAccount(acc),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 18,
                                color: Color(0xFFFF4655),
                              ),
                            ),
                          ],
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
          if (_setupExpanded) ...[
            const SizedBox(height: 12),
            Divider(height: 1, color: ThemeService.border),
            const SizedBox(height: 10),
            Text(
              savedSelected != null
                  ? 'Edit $_selectedSetupMethod Account'
                  : 'Add $_selectedSetupMethod Account',
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 12.5,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: TournamentEntryPaymentService.paymentMethodOptions
                  .map((method) {
                final bool selected = _selectedSetupMethod == method;
                final saved = _savedAccountForMethod(method);
                final bool isSaved = saved != null;
                return ChoiceChip(
                  label: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isSaved) ...[
                        Icon(
                          saved.isActive
                              ? Icons.check_circle_rounded
                              : Icons.pause_circle_filled_rounded,
                          size: 13,
                          color: selected
                              ? Colors.black
                              : (saved.isActive
                                  ? accent
                                  : const Color(0xFFD97706)),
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
                        : (isSaved
                            ? accent.withOpacity(0.55)
                            : ThemeService.border),
                  ),
                  onSelected: _isSavingAccounts
                      ? null
                      : (_) => _selectSetupMethod(method),
                );
              }).toList(),
            ),
            const SizedBox(height: 12),
            if (isBankSelected) ...[
              TextField(
                controller: _bankNameController,
                enabled: !_isSavingAccounts,
                onChanged: (_) => setState(() {}),
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
                decoration: InputDecoration(
                  labelText: 'Bank Name',
                  hintText: 'e.g., HBL, Meezan Bank, UBL',
                  filled: true,
                  fillColor: ThemeService.cardSecondary,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              controller: activeTitleCtrl,
              enabled: !_isSavingAccounts,
              onChanged: (_) => setState(() {}),
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
              decoration: InputDecoration(
                labelText: '$_selectedSetupMethod Account Title',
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
              controller: activeNumberCtrl,
              enabled: !_isSavingAccounts,
              onChanged: (_) => setState(() {}),
              keyboardType:
                  isBankSelected ? TextInputType.text : TextInputType.phone,
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
              decoration: InputDecoration(
                labelText: isBankSelected
                    ? 'Bank Account Number / IBAN'
                    : '$_selectedSetupMethod Account Number',
                hintText: isBankSelected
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
              controller: activeInstructionsCtrl,
              enabled: !_isSavingAccounts,
              maxLines: 2,
              minLines: 1,
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
              decoration: InputDecoration(
                labelText: 'Payment Instructions (Optional)',
                hintText: 'e.g., Send exact entry fee and attach screenshot',
                filled: true,
                fillColor: ThemeService.cardSecondary,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              dense: true,
              activeColor: const Color(0xFF00FF88),
              title: Text(
                'Active for Official & Hosted Tournaments',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
              subtitle: Text(
                _draftIsActive
                    ? 'Visible to players in Entry Fee Payment popups'
                    : 'Saved but hidden from players until re-enabled',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 10.8,
                ),
              ),
              value: _draftIsActive,
              onChanged: _isSavingAccounts
                  ? null
                  : (v) => setState(() => _draftIsActive = v),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                if (savedSelected != null)
                  TextButton.icon(
                    onPressed: _isSavingAccounts
                        ? null
                        : () => _confirmDeletePaymentAccount(savedSelected),
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      size: 16,
                      color: Color(0xFFFF4655),
                    ),
                    label: Text(
                      'Delete $_selectedSetupMethod',
                      style: const TextStyle(
                        color: Color(0xFFFF4655),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                const Spacer(),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00FF88),
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 11,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed:
                      _isSavingAccounts ? null : _saveSelectedPaymentAccount,
                  icon: _isSavingAccounts
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.black,
                          ),
                        )
                      : const Icon(Icons.save_rounded, size: 17),
                  label: Text(
                    savedSelected != null
                        ? 'Update $_selectedSetupMethod'
                        : 'Save $_selectedSetupMethod',
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ],
            ),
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
