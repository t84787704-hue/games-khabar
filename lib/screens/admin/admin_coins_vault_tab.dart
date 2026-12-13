// ===============================================================================
// ADMIN COINS VAULT TAB — Manage Coin Vault, Distribution & Balances
// ===============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../../services/coin_wallet_service.dart';
import '../../services/supabase_service.dart';
import '../../services/theme_service.dart';
import '../../services/wallet_repository.dart';

class AdminCoinsVaultTab extends StatefulWidget {
  const AdminCoinsVaultTab({super.key});

  @override
  State<AdminCoinsVaultTab> createState() => AdminCoinsVaultTabState();
}

class AdminCoinsVaultTabState extends State<AdminCoinsVaultTab> {
  final TextEditingController _searchController = TextEditingController();
  final NumberFormat _numFmt = NumberFormat('#,###');
  String _searchQuery = '';
  bool _isLoadingList = true;
  bool _isUpdatingCoins = false;
  String? _loadError;
  List<Map<String, dynamic>> _users = [];
  final Map<String, int> _verifiedBalanceOverrides = {};

  @override
  void initState() {
    super.initState();
    _loadVaultUsers();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadVaultUsers({bool showSpinner = true}) async {
    if (showSpinner && mounted) {
      setState(() {
        _isLoadingList = true;
        _loadError = null;
      });
    }
    try {
      final fetched =
          await SupabaseService.fetchUsersWithWalletBalances(limit: 250);
      if (!mounted) return;
      setState(() {
        _users = fetched;
        _isLoadingList = false;
        _loadError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoadingList = false;
        _loadError = 'Failed to load vault balances: $e';
      });
    }
  }

  int _resolveDisplayedBalance(Map<String, dynamic> u) {
    final String id = (u['id'] ?? '').toString().trim();
    final String uid = (u['uid'] ?? '').toString().trim();
    if (id.isNotEmpty && _verifiedBalanceOverrides.containsKey(id)) {
      return _verifiedBalanceOverrides[id]!;
    }
    if (uid.isNotEmpty && _verifiedBalanceOverrides.containsKey(uid)) {
      return _verifiedBalanceOverrides[uid]!;
    }
    final int gCoins = (u['g_coins'] as num?)?.toInt() ?? 0;
    final int coins = (u['coins'] as num?)?.toInt() ?? 0;
    return gCoins >= coins ? gCoins : coins;
  }

  void _syncIfCurrentLoggedInUser(String targetUserId, String altUid, int newBalance) {
    final String loggedInId =
        SupabaseService.client.auth.currentUser?.id.trim() ?? '';
    if (loggedInId.isEmpty) return;
    final String loggedInUuid = SupabaseService.toUuid(loggedInId);
    final Set<String> targetSet = {
      targetUserId.trim().toLowerCase(),
      if (targetUserId.trim().isNotEmpty)
        SupabaseService.toUuid(targetUserId).toLowerCase(),
      if (altUid.trim().isNotEmpty) altUid.trim().toLowerCase(),
      if (altUid.trim().isNotEmpty) SupabaseService.toUuid(altUid).toLowerCase(),
    };
    if (targetSet.contains(loggedInId.toLowerCase()) ||
        targetSet.contains(loggedInUuid.toLowerCase())) {
      WalletRepository.instance
          .publishLiveBalance(newBalance, userId: loggedInId);
      CoinWalletService.recalculateCoins(loggedInId);
    }
  }

  Future<void> _adjustCoinsModal(
    String userId,
    String altUid,
    String username,
    int currentCoins,
  ) async {
    final amountController = TextEditingController();
    bool isAdd = true;
    bool isSubmitting = false;
    String? dialogError;

    await showDialog<void>(
      context: context,
      barrierDismissible: !isSubmitting,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final int parsedVal = int.tryParse(amountController.text.trim()) ?? 0;
          final int previewNewBalance = isAdd
              ? (currentCoins + parsedVal).clamp(0, 999999999)
              : (currentCoins - parsedVal).clamp(0, 999999999);

          return AlertDialog(
            backgroundColor: ThemeService.card,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(
              'Manage Coins: @$username',
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Current Balance: 🪙 ${_numFmt.format(currentCoins)} G-Coins',
                    style: const TextStyle(
                      color: Color(0xFFFFD700),
                      fontWeight: FontWeight.bold,
                      fontSize: 13.5,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: ChoiceChip(
                          label: Center(
                            child: Text(
                              'Add Coins ➕',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: isAdd
                                    ? Colors.black
                                    : ThemeService.textPrimary,
                              ),
                            ),
                          ),
                          selected: isAdd,
                          onSelected: isSubmitting
                              ? null
                              : (_) => setDialogState(() {
                                    isAdd = true;
                                    dialogError = null;
                                  }),
                          selectedColor: const Color(0xFF00FF88),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ChoiceChip(
                          label: Center(
                            child: Text(
                              'Deduct ➖',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: !isAdd
                                    ? Colors.white
                                    : ThemeService.textPrimary,
                              ),
                            ),
                          ),
                          selected: !isAdd,
                          onSelected: isSubmitting
                              ? null
                              : (_) => setDialogState(() {
                                    isAdd = false;
                                    dialogError = null;
                                  }),
                          selectedColor: const Color(0xFFFF4655),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: amountController,
                    enabled: !isSubmitting,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onChanged: (_) => setDialogState(() => dialogError = null),
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Amount of Coins',
                      labelStyle: TextStyle(color: ThemeService.textSecondary),
                      hintText: 'e.g. 500',
                      hintStyle: TextStyle(
                        color: ThemeService.textSecondary.withOpacity(0.6),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: ThemeService.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(
                          color: isAdd
                              ? const Color(0xFF00FF88)
                              : const Color(0xFFFF4655),
                        ),
                      ),
                    ),
                  ),
                  if (parsedVal > 0) ...[
                    const SizedBox(height: 8),
                    Text(
                      'New Balance Preview: 🪙 ${_numFmt.format(previewNewBalance)} G-Coins',
                      style: TextStyle(
                        color: isAdd
                            ? const Color(0xFF00FF88)
                            : const Color(0xFFFF6B7A),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                  if (dialogError != null && dialogError!.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF4655).withOpacity(0.14),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: const Color(0xFFFF4655).withOpacity(0.6),
                        ),
                      ),
                      child: Text(
                        dialogError!,
                        style: const TextStyle(
                          color: Color(0xFFFF6B7A),
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSubmitting ? null : () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: isAdd
                      ? const Color(0xFF00FF88)
                      : const Color(0xFFFF4655),
                  foregroundColor: isAdd ? Colors.black : Colors.white,
                ),
                onPressed: isSubmitting
                    ? null
                    : () async {
                        final int val =
                            int.tryParse(amountController.text.trim()) ?? 0;
                        if (val <= 0) {
                          setDialogState(() {
                            dialogError =
                                'Please enter a valid coin amount greater than 0.';
                          });
                          return;
                        }
                        if (!isAdd && currentCoins <= 0) {
                          setDialogState(() {
                            dialogError =
                                'This user already has 0 G-Coins — nothing to deduct.';
                          });
                          return;
                        }

                        setDialogState(() {
                          isSubmitting = true;
                          dialogError = null;
                        });
                        if (mounted) {
                          setState(() => _isUpdatingCoins = true);
                        }

                        try {
                          final String adminId =
                              SupabaseService.client.auth.currentUser?.id ?? '';
                          final String? adminEmail =
                              SupabaseService.client.auth.currentUser?.email;
                          final int delta = isAdd ? val : -val;

                          final res =
                              await SupabaseService.adminAdjustUserCoins(
                            userId: userId.isNotEmpty ? userId : altUid,
                            delta: delta,
                            adminId: adminId,
                            adminEmail: adminEmail,
                            reason: isAdd
                                ? 'Admin added $val G-Coins via Coins Vault'
                                : 'Admin deducted $val G-Coins via Coins Vault',
                          );

                          if (res['ok'] == true) {
                            final int newBalance =
                                (res['newBalance'] as num?)?.toInt() ??
                                    previewNewBalance;
                            final int prevBalance =
                                (res['previousBalance'] as num?)?.toInt() ??
                                    currentCoins;
                            final int appliedDelta =
                                (res['effectiveDelta'] as num?)?.toInt() ??
                                    delta;

                            if (mounted) {
                              setState(() {
                                if (userId.isNotEmpty) {
                                  _verifiedBalanceOverrides[userId] =
                                      newBalance;
                                }
                                if (altUid.isNotEmpty) {
                                  _verifiedBalanceOverrides[altUid] =
                                      newBalance;
                                }
                                for (int i = 0; i < _users.length; i++) {
                                  final rId =
                                      (_users[i]['id'] ?? '').toString().trim();
                                  final rUid = (_users[i]['uid'] ?? '')
                                      .toString()
                                      .trim();
                                  if ((userId.isNotEmpty && rId == userId) ||
                                      (altUid.isNotEmpty && rUid == altUid)) {
                                    final copy =
                                        Map<String, dynamic>.from(_users[i]);
                                    copy['coins'] = newBalance;
                                    copy['g_coins'] = newBalance;
                                    _users[i] = copy;
                                  }
                                }
                                _isUpdatingCoins = false;
                              });
                            }

                            _syncIfCurrentLoggedInUser(
                              userId,
                              altUid,
                              newBalance,
                            );

                            if (ctx.mounted) {
                              Navigator.pop(ctx);
                            }

                            if (mounted) {
                              final String actionWord =
                                  appliedDelta >= 0 ? 'Added' : 'Deducted';
                              ScaffoldMessenger.of(context)
                                ..hideCurrentSnackBar()
                                ..showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      '$actionWord ${_numFmt.format(appliedDelta.abs())} G-Coins for @$username (${_numFmt.format(prevBalance)} → ${_numFmt.format(newBalance)}).',
                                      style: const TextStyle(
                                        color: Colors.black,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    backgroundColor: const Color(0xFF00FF88),
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );
                            }

                            // Re-fetch in background to stay synced with DB
                            _loadVaultUsers(showSpinner: false);
                          } else {
                            final String errMsg = (res['error'] ??
                                    'Unable to update coin balance. Please check permissions and try again.')
                                .toString();
                            setDialogState(() {
                              isSubmitting = false;
                              dialogError = errMsg;
                            });
                            if (mounted) {
                              setState(() => _isUpdatingCoins = false);
                              ScaffoldMessenger.of(context)
                                ..hideCurrentSnackBar()
                                ..showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      errMsg,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    backgroundColor: const Color(0xFFFF4655),
                                    behavior: SnackBarBehavior.floating,
                                    duration: const Duration(seconds: 5),
                                  ),
                                );
                            }
                          }
                        } catch (e) {
                          final String errMsg = 'Error updating coins: $e';
                          setDialogState(() {
                            isSubmitting = false;
                            dialogError = errMsg;
                          });
                          if (mounted) {
                            setState(() => _isUpdatingCoins = false);
                            ScaffoldMessenger.of(context)
                              ..hideCurrentSnackBar()
                              ..showSnackBar(
                                SnackBar(
                                  content: Text(errMsg),
                                  backgroundColor: const Color(0xFFFF4655),
                                  behavior: SnackBarBehavior.floating,
                                ),
                              );
                          }
                        }
                      },
                child: isSubmitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.black,
                        ),
                      )
                    : const Text(
                        'Confirm',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
              ),
            ],
          );
        },
      ),
    );

    amountController.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final filteredUsers = _users.where((u) {
      if (_searchQuery.isEmpty) return true;
      final name =
          (u['username'] ?? u['display_name'] ?? '').toString().toLowerCase();
      final email = (u['email'] ?? '').toString().toLowerCase();
      final id = (u['id'] ?? '').toString().toLowerCase();
      final uid = (u['uid'] ?? '').toString().toLowerCase();
      return name.contains(_searchQuery) ||
          email.contains(_searchQuery) ||
          id.contains(_searchQuery) ||
          uid.contains(_searchQuery);
    }).toList();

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
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontSize: 13,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Search user to manage coins...',
                    hintStyle: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 13,
                    ),
                    prefixIcon: const Icon(
                      Icons.monetization_on_rounded,
                      color: Color(0xFFFFD700),
                      size: 18,
                    ),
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
                tooltip: 'Refresh Balances',
                onPressed: _isLoadingList ? null : () => _loadVaultUsers(),
                icon: Icon(
                  Icons.refresh_rounded,
                  color: _isLoadingList
                      ? ThemeService.textSecondary
                      : const Color(0xFFFFD700),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _isLoadingList && _users.isEmpty
              ? const Center(
                  child: CircularProgressIndicator(color: Color(0xFFFFD700)),
                )
              : _loadError != null && _users.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.error_outline_rounded,
                              color: Color(0xFFFF4655),
                              size: 40,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _loadError!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 14),
                            ElevatedButton.icon(
                              onPressed: () => _loadVaultUsers(),
                              icon: const Icon(Icons.refresh_rounded, size: 16),
                              label: const Text('Retry'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : filteredUsers.isEmpty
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
                                    border:
                                        Border.all(color: ThemeService.border),
                                  ),
                                  child: const Icon(
                                    Icons.account_balance_wallet_outlined,
                                    color: Color(0xFFFFD700),
                                    size: 40,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Text(
                                  'No users found in vault',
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
                      : RefreshIndicator(
                          color: const Color(0xFFFFD700),
                          onRefresh: () => _loadVaultUsers(showSpinner: false),
                          child: ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                            itemCount: filteredUsers.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 10),
                            itemBuilder: (context, index) {
                              final u = filteredUsers[index];
                              final userId = (u['id'] ?? '').toString().trim();
                              final altUid = (u['uid'] ?? '').toString().trim();
                              final username =
                                  (u['username'] ?? u['display_name'] ?? 'Player')
                                      .toString();
                              final coins = _resolveDisplayedBalance(u);

                              return Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: ThemeService.card,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: const Color(0xFFFFD700)
                                        .withOpacity(0.3),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFFD700)
                                            .withOpacity(0.15),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: const Icon(
                                        Icons.monetization_on_rounded,
                                        color: Color(0xFFFFD700),
                                        size: 20,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            '@$username',
                                            style: TextStyle(
                                              color: ThemeService.textPrimary,
                                              fontWeight: FontWeight.bold,
                                              fontSize: 13.5,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            'Wallet Balance: 🪙 ${_numFmt.format(coins)} Coins',
                                            style: const TextStyle(
                                              color: Color(0xFFFFD700),
                                              fontSize: 12,
                                              fontWeight: FontWeight.w900,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    ElevatedButton.icon(
                                      onPressed: _isUpdatingCoins
                                          ? null
                                          : () => _adjustCoinsModal(
                                                userId,
                                                altUid,
                                                username,
                                                coins,
                                              ),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor:
                                            const Color(0xFFFFD700),
                                        foregroundColor: Colors.black,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                      ),
                                      icon: const Icon(
                                        Icons.edit_rounded,
                                        size: 14,
                                      ),
                                      label: const Text(
                                        'Manage',
                                        style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
        ),
      ],
    );
  }
}
