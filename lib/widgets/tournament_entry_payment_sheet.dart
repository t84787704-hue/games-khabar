import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import '../services/team_service.dart';
import '../services/theme_service.dart';
import '../services/tournament_entry_payment_service.dart';

/// Compact Entry Fee Payment popup opened when tapping "Join PKR ..." on a
/// paid Reward Tournament. Displays admin payment account details, exact PKR
/// entry fee, and proof submission (screenshot and/or Transaction ID).
class TournamentEntryPaymentSheet extends StatefulWidget {
  final Map<String, dynamic> tournament;
  final String userId;
  final String userName;
  final String teamId;
  final String teamName;
  final int amountPkr;
  final TournamentEntryPaymentRequest? previousRejectedRequest;

  const TournamentEntryPaymentSheet({
    super.key,
    required this.tournament,
    required this.userId,
    required this.userName,
    this.teamId = '',
    this.teamName = '',
    required this.amountPkr,
    this.previousRejectedRequest,
  });

  static Future<TournamentEntryPaymentRequest?> show(
    BuildContext context, {
    required Map<String, dynamic> tournament,
    required String userId,
    required String userName,
    String teamId = '',
    String teamName = '',
    required int amountPkr,
    TournamentEntryPaymentRequest? previousRejectedRequest,
  }) {
    return showModalBottomSheet<TournamentEntryPaymentRequest>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => TournamentEntryPaymentSheet(
        tournament: tournament,
        userId: userId,
        userName: userName,
        teamId: teamId,
        teamName: teamName,
        amountPkr: amountPkr,
        previousRejectedRequest: previousRejectedRequest,
      ),
    );
  }

  /// Read-only status dialog when tapping a card whose entry is already
  /// "Pending Verification".
  static Future<void> showPendingStatusDialog(
    BuildContext context, {
    required Map<String, dynamic> tournament,
    TournamentEntryPaymentRequest? request,
  }) async {
    final bool isDark = ThemeService.isDarkMode;
    final Color amber =
        isDark ? const Color(0xFFFFB020) : const Color(0xFFD97706);
    final String title =
        (tournament['title'] ?? tournament['name'] ?? 'Reward Tournament')
            .toString()
            .trim();
    final int feePkr = request?.amountPkr ??
        TournamentEntryPaymentService.resolveRequiredEntryFeePkr(tournament);

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: amber.withOpacity(0.5), width: 1.2),
        ),
        title: Row(
          children: [
            Icon(Icons.hourglass_top_rounded, color: amber, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Pending Verification',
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
                'Your entry fee payment proof for "$title" has been submitted and is waiting for Admin approval.',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _statusDetailRow(
                      'Status',
                      'Pending Admin Approval',
                      valueColor: amber,
                    ),
                    const SizedBox(height: 6),
                    _statusDetailRow(
                      'Entry Fee',
                      'PKR ${TeamService.formatCoinCount(feePkr)}',
                    ),
                    if (request != null && request.paymentMethod.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _statusDetailRow('Method', request.paymentMethod),
                    ],
                    if (request != null && request.transactionId.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _statusDetailRow('Transaction ID', request.transactionId),
                    ],
                    if (request != null && request.requestCode.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _statusDetailRow('Reference', request.requestCode),
                    ],
                  ],
                ),
              ),
              if (request != null && request.proofImageUrl.isNotEmpty) ...[
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: CachedNetworkImage(
                    imageUrl: request.proofImageUrl,
                    height: 150,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    placeholder: (_, __) => Container(
                      height: 150,
                      color: ThemeService.cardSecondary,
                      alignment: Alignment.center,
                      child: const CircularProgressIndicator(strokeWidth: 2),
                    ),
                    errorWidget: (_, __, ___) => Container(
                      height: 90,
                      color: ThemeService.cardSecondary,
                      alignment: Alignment.center,
                      child: Text(
                        'Proof image uploaded',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Text(
                'Once Admin clicks Accept, your slot will be confirmed automatically and this card will switch to "Registered".',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 11.2,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: amber,
              foregroundColor: Colors.black,
              elevation: 0,
            ),
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              'OK',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
  }

  static Widget _statusDetailRow(
    String label,
    String value, {
    Color? valueColor,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            color: ThemeService.textSecondary,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: TextStyle(
              color: valueColor ?? ThemeService.textPrimary,
              fontSize: 12,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }

  @override
  State<TournamentEntryPaymentSheet> createState() =>
      _TournamentEntryPaymentSheetState();
}

class _TournamentEntryPaymentSheetState
    extends State<TournamentEntryPaymentSheet> {
  final TextEditingController _txnController = TextEditingController();
  final ImagePicker _picker = ImagePicker();

  List<TournamentPaymentAccountConfig> _availableAccounts = [];
  TournamentPaymentAccountConfig? _tournamentOverrideAccount;
  String? _overrideMethodLower;
  String? _debugFetchSummary;
  bool _loadingConfig = true;
  bool _submitting = false;
  bool _copiedNumber = false;
  String _selectedMethod = 'EasyPaisa';
  File? _pickedProofFile;
  String? _errorMessage;

  TournamentPaymentAccountConfig? _accountForMethod(String method) {
    final target =
        TournamentPaymentAccountConfig.normalizeMethodName(method).toLowerCase();
    // 1. Always resolve persistent active Global/Admin payment accounts FIRST
    //    so Hosted & Official tournaments keep working even after Official
    //    tournaments are deleted.
    for (final acc in _availableAccounts) {
      if (acc.isActiveAndConfigured &&
          acc.displayMethod.toLowerCase() == target) {
        return acc;
      }
    }
    // 2. Fallback to optional tournament-level override if global doesn't cover
    //    this method (or if global accounts are empty).
    final override = _tournamentOverrideAccount;
    if (override != null &&
        override.isConfigured &&
        override.displayMethod.toLowerCase() == target) {
      return override;
    }
    return null;
  }

  TournamentPaymentAccountConfig? get _activeAccount =>
      _accountForMethod(_selectedMethod);

  List<String> get _methodChipOptions {
    final List<String> ordered = [];
    final Set<String> seen = {};
    for (final acc in _availableAccounts) {
      if (acc.isActiveAndConfigured &&
          seen.add(acc.displayMethod.toLowerCase())) {
        ordered.add(acc.displayMethod);
      }
    }
    if (_tournamentOverrideAccount != null &&
        _tournamentOverrideAccount!.isConfigured &&
        seen.add(_tournamentOverrideAccount!.displayMethod.toLowerCase())) {
      ordered.add(_tournamentOverrideAccount!.displayMethod);
    }
    for (final opt in TournamentEntryPaymentService.paymentMethodOptions) {
      if (seen.add(opt.toLowerCase())) {
        ordered.add(opt);
      }
    }
    return ordered;
  }

  @override
  void initState() {
    super.initState();
    _seedInitialCachedAccounts();
    _loadAccountConfig();
  }

  void _seedInitialCachedAccounts() {
    final cachedGlobal =
        TournamentEntryPaymentService.instance.cachedGlobalAccounts;
    final override = TournamentEntryPaymentService
        .parsePaymentAccountFromTournament(widget.tournament);
    final List<TournamentPaymentAccountConfig> initial = [];
    final Set<String> seen = {};
    for (final acc in cachedGlobal) {
      if (acc.isActiveAndConfigured &&
          seen.add(acc.displayMethod.toLowerCase())) {
        initial.add(acc);
      }
    }
    if (override != null && override.isConfigured) {
      _tournamentOverrideAccount = override;
      if (seen.add(override.displayMethod.toLowerCase())) {
        initial.add(override);
        _overrideMethodLower = override.displayMethod.toLowerCase();
      }
    }
    if (initial.isNotEmpty) {
      _availableAccounts = initial;
      _selectedMethod = initial.first.displayMethod;
      _loadingConfig = false;
    }
  }

  @override
  void dispose() {
    _txnController.dispose();
    super.dispose();
  }

  Future<void> _loadAccountConfig({bool showSpinner = false}) async {
    if (showSpinner && mounted) {
      setState(() => _loadingConfig = true);
    }
    final String tId = (widget.tournament['id'] ?? '').toString().trim();
    TournamentPaymentAccountConfig? resolvedOverride =
        TournamentEntryPaymentService.parsePaymentAccountFromTournament(
      widget.tournament,
    );
    Map<String, dynamic>? fetchedTournamentRow;
    String? tournamentFetchError;
    String? globalFetchError;
    List<TournamentPaymentAccountConfig> globalAccounts = const [];

    try {
      // 1. Always fetch persistent active Global/Admin payment accounts FIRST
      try {
        globalAccounts = await TournamentEntryPaymentService.instance
            .fetchGlobalPaymentAccounts(forceRefresh: true);
      } catch (e) {
        globalFetchError = e.toString();
        debugPrint('[EntryPaymentModal] global accounts fetch error: $e');
      }

      // 2. Fetch per-tournament override fields as optional fallback
      if (tId.isNotEmpty) {
        final live = await TournamentEntryPaymentService.instance
            .fetchTournamentPaymentOverride(tId);
        fetchedTournamentRow = live.rawRow;
        tournamentFetchError = live.error;
        if (live.account != null && live.account!.isConfigured) {
          resolvedOverride = live.account;
        }
      }

      final List<TournamentPaymentAccountConfig> merged = [];
      final Set<String> seen = {};
      for (final acc in globalAccounts) {
        if (acc.isActiveAndConfigured &&
            seen.add(acc.displayMethod.toLowerCase())) {
          merged.add(acc);
        }
      }
      String? fallbackOverrideMethodLower;
      if (resolvedOverride != null &&
          resolvedOverride.isConfigured &&
          seen.add(resolvedOverride.displayMethod.toLowerCase())) {
        merged.add(resolvedOverride);
        fallbackOverrideMethodLower =
            resolvedOverride.displayMethod.toLowerCase();
      }

      final rawMethod = fetchedTournamentRow?['payment_method'] ??
          widget.tournament['payment_method'];
      final rawTitle = fetchedTournamentRow?['payment_account_title'] ??
          widget.tournament['payment_account_title'];
      final rawNumber = fetchedTournamentRow?['payment_account_number'] ??
          widget.tournament['payment_account_number'];
      final summary =
          'id=${tId.isEmpty ? 'empty' : tId} | '
          'global_accounts=${globalAccounts.length} | '
          'payment_method=$rawMethod | '
          'payment_account_title=$rawTitle | '
          'payment_account_number=$rawNumber'
          '${globalFetchError != null ? ' | g_err=$globalFetchError' : ''}'
          '${tournamentFetchError != null ? ' | t_err=$tournamentFetchError' : ''}';
      debugPrint('[EntryPaymentModal] resolved accounts=${merged.length} ($summary)');

      if (!mounted) return;
      setState(() {
        _tournamentOverrideAccount =
            (resolvedOverride != null && resolvedOverride.isConfigured)
                ? resolvedOverride
                : null;
        _availableAccounts = merged;
        _overrideMethodLower = fallbackOverrideMethodLower;
        _debugFetchSummary = summary;
        _loadingConfig = false;
        if (_availableAccounts.isNotEmpty && _activeAccount == null) {
          _selectedMethod = _availableAccounts.first.displayMethod;
        }
      });
    } catch (e) {
      final errSummary = 'id=$tId | error=$e';
      debugPrint('[EntryPaymentModal] _loadAccountConfig error: $errSummary');
      if (!mounted) return;
      setState(() {
        _debugFetchSummary = errSummary;
        _loadingConfig = false;
      });
    }
  }

  Future<void> _pickProofScreenshot() async {
    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 85,
      );
      if (picked == null || !mounted) return;
      setState(() {
        _pickedProofFile = File(picked.path);
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Could not select image: $e');
    }
  }

  Future<void> _copyAccountNumber(String number) async {
    if (number.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: number.trim()));
    if (!mounted) return;
    setState(() => _copiedNumber = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copiedNumber = false);
    });
  }

  Future<void> _handleSubmit() async {
    if (_submitting) return;
    final txn = _txnController.text.trim();
    if (txn.isEmpty && _pickedProofFile == null) {
      setState(() {
        _errorMessage =
            'Please upload a payment screenshot or enter your Transaction ID.';
      });
      return;
    }

    setState(() {
      _submitting = true;
      _errorMessage = null;
    });

    try {
      final created =
          await TournamentEntryPaymentService.instance.submitEntryPayment(
        tournament: widget.tournament,
        userId: widget.userId,
        userName: widget.userName,
        teamId: widget.teamId,
        teamName: widget.teamName,
        amountPkr: widget.amountPkr,
        paymentMethod: _selectedMethod,
        transactionId: txn,
        proofImageFile: _pickedProofFile,
      );
      if (!mounted) return;
      Navigator.pop(context, created);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    final Color goldAccent =
        isDark ? const Color(0xFFFFD700) : const Color(0xFFB45309);
    final Color greenAccent =
        isDark ? const Color(0xFF00FF88) : const Color(0xFF047857);
    final String title =
        (widget.tournament['title'] ?? widget.tournament['name'] ?? 'Tournament')
            .toString()
            .trim();
    final String format =
        TeamService.resolveTournamentFormat(widget.tournament);
    final bool isSinglePlayer = TeamService.isSinglePlayerSlotFormat(format);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          border: Border(
            top: BorderSide(color: goldAccent.withOpacity(0.5), width: 1.4),
          ),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: ThemeService.border,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: goldAccent.withOpacity(0.16),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.payments_rounded,
                        color: goldAccent,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Entry Fee Payment',
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          Text(
                            '$title • $format${!isSinglePlayer && widget.teamName.isNotEmpty ? ' • ${widget.teamName}' : ''}',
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
                      onPressed:
                          _submitting ? null : () => Navigator.pop(context),
                      icon: Icon(
                        Icons.close_rounded,
                        color: ThemeService.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                // Exact PKR Entry Fee Banner
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: goldAccent.withOpacity(isDark ? 0.12 : 0.09),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: goldAccent.withOpacity(0.45)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isSinglePlayer
                                  ? 'EXACT ENTRY FEE (SOLO)'
                                  : 'EXACT SQUAD ENTRY FEE',
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.5,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Send exact amount & submit proof for Admin approval.',
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: goldAccent,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          'PKR ${TeamService.formatCoinCount(widget.amountPkr)}',
                          style: TextStyle(
                            color: isDark ? Colors.black : Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.previousRejectedRequest != null &&
                    widget.previousRejectedRequest!.rejectionReason.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF4655).withOpacity(0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: const Color(0xFFFF4655).withOpacity(0.45),
                      ),
                    ),
                    child: Text(
                      'Previous payment rejected: ${widget.previousRejectedRequest!.rejectionReason}',
                      style: const TextStyle(
                        color: Color(0xFFFF4655),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                // Payment Method Selection Chips (configured methods highlighted first)
                Row(
                  children: [
                    Text(
                      'Select Payment Method',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (_availableAccounts.isNotEmpty) ...[
                      const Spacer(),
                      Text(
                        '${_availableAccounts.length} ${_availableAccounts.length == 1 ? 'account' : 'accounts'} available',
                        style: TextStyle(
                          color: greenAccent,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final method in _methodChipOptions)
                      Builder(
                        builder: (context) {
                          final bool isSelected = _selectedMethod == method;
                          final bool hasAdminAccount =
                              _accountForMethod(method) != null;
                          return ChoiceChip(
                            label: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (hasAdminAccount) ...[
                                  Icon(
                                    Icons.check_circle_rounded,
                                    size: 13,
                                    color: isSelected
                                        ? (isDark ? Colors.black : Colors.white)
                                        : greenAccent,
                                  ),
                                  const SizedBox(width: 4),
                                ],
                                Text(
                                  method,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: isSelected
                                        ? (isDark ? Colors.black : Colors.white)
                                        : ThemeService.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                            selected: isSelected,
                            selectedColor: greenAccent,
                            backgroundColor: ThemeService.cardSecondary,
                            side: BorderSide(
                              color: isSelected
                                  ? greenAccent
                                  : (hasAdminAccount
                                      ? greenAccent.withOpacity(0.5)
                                      : ThemeService.border),
                            ),
                            onSelected: _submitting
                                ? null
                                : (_) => setState(() {
                                      _selectedMethod = method;
                                      _copiedNumber = false;
                                    }),
                          );
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                // Admin Payment Account Details for Selected Method
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: _activeAccount != null
                          ? greenAccent.withOpacity(0.45)
                          : ThemeService.border,
                    ),
                  ),
                  child: _loadingConfig
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 10),
                          child: Center(
                            child: SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        )
                      : (_activeAccount != null &&
                              _activeAccount!.isConfigured)
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.account_balance_wallet_rounded,
                                      size: 16,
                                      color: greenAccent,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        _overrideMethodLower ==
                                                _activeAccount!.displayMethod
                                                    .toLowerCase()
                                            ? 'Tournament Payment Account'
                                            : 'Admin Payment Account',
                                        style: TextStyle(
                                          color: ThemeService.textPrimary,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: greenAccent.withOpacity(0.14),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        _activeAccount!.displayMethod,
                                        style: TextStyle(
                                          color: greenAccent,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          if (_activeAccount!
                                              .bankName.isNotEmpty) ...[
                                            Text(
                                              'Bank: ${_activeAccount!.bankName}',
                                              style: TextStyle(
                                                color: greenAccent,
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                          ],
                                          Text(
                                            _activeAccount!.displayTitle,
                                            style: TextStyle(
                                              color: ThemeService.textSecondary,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          SelectableText(
                                            _activeAccount!.accountNumber,
                                            style: TextStyle(
                                              color: ThemeService.textPrimary,
                                              fontSize: 15,
                                              fontWeight: FontWeight.w900,
                                              fontFamily: 'monospace',
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        minimumSize: const Size(84, 38),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                        ),
                                        side: BorderSide(
                                          color: _copiedNumber
                                              ? greenAccent
                                              : ThemeService.border,
                                        ),
                                        foregroundColor: _copiedNumber
                                            ? greenAccent
                                            : ThemeService.textPrimary,
                                      ),
                                      onPressed: () => _copyAccountNumber(
                                        _activeAccount!.accountNumber,
                                      ),
                                      icon: Icon(
                                        _copiedNumber
                                            ? Icons.check_rounded
                                            : Icons.copy_rounded,
                                        size: 15,
                                      ),
                                      label: Text(
                                        _copiedNumber ? 'Copied' : 'Copy',
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (_activeAccount!.instructions.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    _activeAccount!.instructions,
                                    style: TextStyle(
                                      color: ThemeService.textSecondary,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ],
                            )
                          : (_availableAccounts.isNotEmpty
                              ? Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.info_outline_rounded,
                                          color: goldAccent,
                                          size: 17,
                                        ),
                                        const SizedBox(width: 7),
                                        Expanded(
                                          child: Text(
                                            'Admin has not added a $_selectedMethod account. Tap a configured method below to view account details:',
                                            style: TextStyle(
                                              color: ThemeService.textSecondary,
                                              fontSize: 11.2,
                                              fontWeight: FontWeight.w600,
                                              height: 1.32,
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
                                        for (final acc in _availableAccounts)
                                          ActionChip(
                                            avatar: Icon(
                                              Icons.account_balance_wallet_rounded,
                                              size: 14,
                                              color: greenAccent,
                                            ),
                                            label: Text(
                                              'Use ${acc.displayMethod}',
                                              style: TextStyle(
                                                color: ThemeService.textPrimary,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                            backgroundColor: ThemeService.card,
                                            side: BorderSide(
                                              color: greenAccent.withOpacity(0.55),
                                            ),
                                            onPressed: () => setState(() {
                                              _selectedMethod =
                                                  acc.displayMethod;
                                              _copiedNumber = false;
                                            }),
                                          ),
                                      ],
                                    ),
                                  ],
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.info_outline_rounded,
                                          color: goldAccent,
                                          size: 18,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            'Admin payment account is not configured yet. Tap Refresh or confirm account details with Admin before submitting payment proof.',
                                            style: TextStyle(
                                              color: ThemeService.textSecondary,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                              height: 1.35,
                                            ),
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: 'Refresh payment accounts',
                                          onPressed: _submitting
                                              ? null
                                              : () => _loadAccountConfig(
                                                    showSpinner: true,
                                                  ),
                                          icon: Icon(
                                            Icons.refresh_rounded,
                                            color: goldAccent,
                                            size: 20,
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (_debugFetchSummary != null &&
                                        _debugFetchSummary!.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      SelectableText(
                                        'Debug: $_debugFetchSummary',
                                        style: TextStyle(
                                          color: ThemeService.textSecondary
                                              .withOpacity(0.8),
                                          fontSize: 10,
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                    ],
                                  ],
                                )),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _txnController,
                  enabled: !_submitting,
                  onChanged: (_) {
                    if (_errorMessage != null) {
                      setState(() => _errorMessage = null);
                    }
                  },
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Transaction ID / TID (or attach screenshot)',
                    hintText: 'e.g., 12345678901',
                    prefixIcon: Icon(
                      Icons.receipt_long_rounded,
                      color: goldAccent,
                      size: 18,
                    ),
                    filled: true,
                    fillColor: ThemeService.cardSecondary,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                // Payment Proof Screenshot Picker
                if (_pickedProofFile != null)
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: ThemeService.cardSecondary,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: greenAccent.withOpacity(0.5)),
                    ),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.file(
                            _pickedProofFile!,
                            width: 56,
                            height: 56,
                            fit: BoxFit.cover,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Payment Screenshot Selected',
                                style: TextStyle(
                                  color: greenAccent,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Ready to submit for Admin verification',
                                style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Remove screenshot',
                          onPressed: _submitting
                              ? null
                              : () => setState(() => _pickedProofFile = null),
                          icon: const Icon(
                            Icons.delete_outline_rounded,
                            color: Color(0xFFFF4655),
                            size: 20,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(double.infinity, 44),
                        side: BorderSide(color: ThemeService.border),
                        foregroundColor: ThemeService.textPrimary,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: _submitting ? null : _pickProofScreenshot,
                      icon: const Icon(Icons.add_photo_alternate_rounded,
                          size: 19),
                      label: const Text(
                        'Upload Payment Screenshot',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ),
                if (_errorMessage != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _errorMessage!,
                    style: const TextStyle(
                      color: Color(0xFFFF4655),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size(double.infinity, 48),
                      backgroundColor: const Color(0xFF00FF88),
                      foregroundColor: Colors.black,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: _submitting ? null : _handleSubmit,
                    child: _submitting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: Colors.black,
                            ),
                          )
                        : Text(
                            'Submit Payment Proof (PKR ${TeamService.formatCoinCount(widget.amountPkr)})',
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 13,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
