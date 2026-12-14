// ===============================================================================
// COIN HISTORY SHEET — Localized with easy_localization & Adaptive Day/Night Theme
// File: lib/widgets/coin_history_sheet.dart
// ===============================================================================

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:cached_network_image/cached_network_image.dart';
import '../constants/gamer_theme.dart';
import '../models/coin_transaction_model.dart';
import '../models/coin_wallet_model.dart';
import '../services/coin_wallet_service.dart';
import '../services/coin_reward_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import '../services/wallet_repository.dart';
import '../screens/coin_store_screen.dart';
import '../utils/local_time_utils.dart';
import 'reward_currency_icon.dart';

class CoinHistorySheet extends StatefulWidget {
  final String userId;

  const CoinHistorySheet({super.key, required this.userId});

  static Future<void> show(BuildContext context, {String? userId}) async {
    final targetUid = userId?.isNotEmpty == true
        ? userId!
        : (GamerAuthService().currentUid ?? '');

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => CoinHistorySheet(userId: targetUid),
    );
  }

  @override
  State<CoinHistorySheet> createState() => _CoinHistorySheetState();
}

class _CoinHistorySheetState extends State<CoinHistorySheet> {
  static const int _pageSize = 20;

  final CoinWalletService _walletService = CoinWalletService();
  final ScrollController _scrollController = ScrollController();
  int _selectedFilter = 0; // 0: All, 1: Added (+), 2: Deducted (-)
  int _visibleCount = _pageSize;
  bool _isLoadingMore = false;

  // Cached streams so setState / filter changes never recreate streams
  late String _effectiveUserId;
  Stream<CoinWallet>? _walletStream;
  Stream<List<CoinTransaction>>? _transactionsStream;
  Stream<List<Map<String, dynamic>>>? _rewardClaimsStream;

  // Sticky last-known-good state so transient loading snapshots never flicker
  int _cachedValidBalance = 0;
  int _cachedTxCredited = 0;
  int _cachedTxSpent = 0;
  List<CoinTransaction> _cachedValidTxs = const <CoinTransaction>[];
  List<Map<String, dynamic>> _cachedRewardClaims = const <Map<String, dynamic>>[];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _initPassbookStreamsAndCache();
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_isLoadingMore || !_scrollController.hasClients) return;
    final totalAvailable = _cachedRewardClaims.length + _cachedValidTxs.length;
    final hasMore = _visibleCount < totalAvailable;
    if (!hasMore) return;

    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      setState(() => _isLoadingMore = true);
      Future.delayed(const Duration(milliseconds: 120), () {
        if (!mounted) return;
        setState(() {
          _visibleCount += _pageSize;
          _isLoadingMore = false;
        });
      });
    }
  }

  @override
  void didUpdateWidget(covariant CoinHistorySheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId) {
      _visibleCount = _pageSize;
      _initPassbookStreamsAndCache();
    }
  }

  bool get _isViewingCurrentUser {
    final currentUid = GamerAuthService().currentUid?.trim() ?? '';
    return _effectiveUserId.isNotEmpty && _effectiveUserId == currentUid;
  }

  bool _isTeamPoolOnlyTx(CoinTransaction tx) {
    final t = tx.type.trim().toLowerCase();
    return t == 'team_wallet_tournament_entry' ||
        t == 'team_wallet_tournament_refund';
  }

  void _initPassbookStreamsAndCache() {
    _effectiveUserId = widget.userId.trim().isNotEmpty
        ? widget.userId.trim()
        : (GamerAuthService().currentUid?.trim() ?? '');

    // Seed initial balance from the same authoritative personal wallet sources as CoinWalletScreen
    final int walletCoins = _walletService.currentWallet?.coins ?? 0;
    final int repoCoins = _isViewingCurrentUser
        ? WalletRepository.instance.currentGCoins
        : 0;
    final int gamerCoins = _isViewingCurrentUser
        ? (GamerAuthService().currentGamer?.coins ?? 0)
        : 0;
    final int notifierCoins = _isViewingCurrentUser
        ? CoinRewardService().coinsNotifier.value
        : 0;

    if (_walletService.currentWallet != null) {
      _cachedValidBalance = walletCoins;
    } else if (repoCoins > 0) {
      _cachedValidBalance = repoCoins;
    } else if (gamerCoins > 0) {
      _cachedValidBalance = gamerCoins;
    } else if (notifierCoins > 0) {
      _cachedValidBalance = notifierCoins;
    }

    // Seed initial transactions and totals from CoinWalletService memory cache
    final initialTxs = _walletService.getCachedTransactions(_effectiveUserId);
    if (initialTxs.isNotEmpty) {
      _cachedValidTxs = initialTxs;
      _recomputeTxSummary(initialTxs);
    }

    _walletStream = _walletService.walletStream(_effectiveUserId);
    _transactionsStream = _walletService.transactionsStream(_effectiveUserId);
    _rewardClaimsStream = _effectiveUserId.isNotEmpty
        ? SupabaseService.getRealtimeRewardClaims(userId: _effectiveUserId)
        : Stream.value(const <Map<String, dynamic>>[]).asBroadcastStream();

    if (_effectiveUserId.isNotEmpty) {
      unawaited(
        WalletRepository.instance.refreshForCurrentUser(
          userId: _effectiveUserId,
          force: true,
        ),
      );
    }
  }

  void _recomputeTxSummary(List<CoinTransaction> txs) {
    if (txs.isEmpty) return;
    int added = 0;
    int deducted = 0;
    for (final tx in txs) {
      if (_isTeamPoolOnlyTx(tx)) continue;
      if (tx.amount > 0) {
        added += tx.amount;
      } else if (tx.amount < 0) {
        deducted += tx.amount.abs();
      }
    }
    _cachedTxCredited = added;
    _cachedTxSpent = deducted;
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final sheetHeight = mediaQuery.size.height * 0.88;

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        final isDark = ThemeService.isDarkMode;
        final Color goldTextColor = isDark ? const Color(0xFFFFD700) : const Color(0xFFB45309);
        final Color greenTextColor = isDark ? GamerTheme.neonGreen : const Color(0xFF047857);

        return Container(
          height: sheetHeight,
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            boxShadow: [
              BoxShadow(
                color: isDark ? Colors.black54 : Colors.black12,
                blurRadius: 20,
                offset: const Offset(0, -5),
              ),
            ],
          ),
          child: ValueListenableBuilder<int>(
            valueListenable: WalletRepository.instance.gCoinsBalance,
            builder: (context, repoCoins, _) {
              return StreamBuilder<CoinWallet>(
                stream: _walletStream,
                initialData: _walletService.currentWallet,
                builder: (context, walletSnap) {
                  final CoinWallet? liveWallet =
                      walletSnap.data ?? _walletService.currentWallet;
                  final int displayCoins;
                  if (walletSnap.hasData && walletSnap.data != null) {
                    displayCoins = walletSnap.data!.coins.clamp(0, 999999999);
                    _cachedValidBalance = displayCoins;
                  } else if (_isViewingCurrentUser &&
                      WalletRepository.instance.activeUserId == _effectiveUserId) {
                    displayCoins = repoCoins.clamp(0, 999999999);
                    _cachedValidBalance = displayCoins;
                  } else if (liveWallet != null) {
                    displayCoins = liveWallet.coins.clamp(0, 999999999);
                    _cachedValidBalance = displayCoins;
                  } else {
                    displayCoins = _cachedValidBalance.clamp(0, 999999999);
                  }

                  return StreamBuilder<List<CoinTransaction>>(
                    stream: _transactionsStream,
                    initialData: _cachedValidTxs.isNotEmpty ? _cachedValidTxs : null,
                    builder: (context, txSnap) {
                      final incomingTxs = txSnap.data;
                      if (incomingTxs != null && incomingTxs.isNotEmpty) {
                        _cachedValidTxs = incomingTxs;
                        _recomputeTxSummary(incomingTxs);
                      } else if (incomingTxs != null &&
                          incomingTxs.isEmpty &&
                          _cachedValidTxs.isNotEmpty) {
                        debugPrint(
                          '[CoinHistorySheet] Ignored transient empty transactions snapshot; preserving ${_cachedValidTxs.length} cached transactions.',
                        );
                      }

                      final List<CoinTransaction> allTxs = _cachedValidTxs;

                      // Reconcile Total Credited & Total Spent against the authoritative
                      // Personal Wallet balance so (Total Credited - Total Spent == Current Balance).
                      final int walletEarned = liveWallet?.lifetimeEarned ?? 0;
                      final int walletSpent = liveWallet?.lifetimeSpent ?? 0;
                      int totalAdded;
                      int totalDeducted;
                      if ((walletEarned > 0 || walletSpent > 0) &&
                          (walletEarned - walletSpent) == displayCoins &&
                          walletEarned >= _cachedTxCredited &&
                          walletSpent >= _cachedTxSpent) {
                        totalAdded = walletEarned;
                        totalDeducted = walletSpent;
                      } else {
                        totalAdded = walletEarned > _cachedTxCredited
                            ? walletEarned
                            : _cachedTxCredited;
                        totalDeducted = walletSpent > _cachedTxSpent
                            ? walletSpent
                            : _cachedTxSpent;
                        final int net = totalAdded - totalDeducted;
                        if (net < displayCoins) {
                          totalAdded += (displayCoins - net);
                        } else if (net > displayCoins) {
                          totalDeducted += (net - displayCoins);
                        }
                      }

                  return Column(
                    children: [
                      // Drag Handle
                      const SizedBox(height: 12),
                      Center(
                        child: Container(
                          width: 44,
                          height: 4,
                          decoration: BoxDecoration(
                            color: ThemeService.border,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),

                      // Header
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFFD700).withOpacity(0.15),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: const Color(0xFFFFD700).withOpacity(0.4),
                                ),
                              ),
                              child: const Text('🪙', style: TextStyle(fontSize: 20)),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'passbook_sheet_title'.tr(),
                                    style: TextStyle(
                                      color: ThemeService.textPrimary,
                                      fontSize: 17,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'passbook_sheet_subtitle'.tr(),
                                    style: TextStyle(
                                      color: ThemeService.textSecondary,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              icon: Icon(
                                Icons.close_rounded,
                                color: ThemeService.textPrimary,
                              ),
                              onPressed: () => Navigator.pop(context),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // Wallet Stats & Balance Banner
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: ThemeService.border),
                          ),
                          child: Column(
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'label_current_balance'.tr(),
                                        style: TextStyle(
                                          color: ThemeService.textSecondary,
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          letterSpacing: 1,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Row(
                                        children: [
                                          const Text('🪙', style: TextStyle(fontSize: 18)),
                                          const SizedBox(width: 6),
                                          Text(
                                            '${NumberFormat("#,###").format(displayCoins)} G-Coins',
                                            style: TextStyle(
                                              color: goldTextColor,
                                              fontSize: 20,
                                              fontWeight: FontWeight.w900,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Divider(color: ThemeService.border, height: 1),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  // Added (Income)
                                  Expanded(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: GamerTheme.neonGreen.withOpacity(0.08),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: GamerTheme.neonGreen.withOpacity(0.25),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.arrow_downward_rounded,
                                            color: greenTextColor,
                                            size: 16,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  'label_total_credited'.tr(),
                                                  style: TextStyle(
                                                    color: ThemeService.textSecondary,
                                                    fontSize: 10,
                                                  ),
                                                ),
                                                Text(
                                                  '+${NumberFormat("#,###").format(totalAdded)}',
                                                  style: TextStyle(
                                                    color: greenTextColor,
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 13,
                                                  ),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  // Deducted (Expense)
                                  Expanded(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: GamerTheme.redAccent.withOpacity(0.08),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: GamerTheme.redAccent.withOpacity(0.25),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          const Icon(
                                            Icons.arrow_upward_rounded,
                                            color: GamerTheme.redAccent,
                                            size: 16,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  'label_total_spent'.tr(),
                                                  style: TextStyle(
                                                    color: ThemeService.textSecondary,
                                                    fontSize: 10,
                                                  ),
                                                ),
                                                Text(
                                                  '-${NumberFormat("#,###").format(totalDeducted)}',
                                                  style: const TextStyle(
                                                    color: GamerTheme.redAccent,
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 13,
                                                  ),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              SizedBox(
                                width: double.infinity,
                                height: 38,
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: GamerTheme.neonGreen,
                                    foregroundColor: Colors.black,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  icon: const Icon(Icons.storefront_rounded, size: 16),
                                  label: Text(
                                    'btn_open_coin_store_sheet'.tr(),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w900,
                                      fontSize: 11,
                                    ),
                                  ),
                                  onPressed: () {
                                    Navigator.pop(context);
                                    Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) => const CoinStoreScreen(),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),

                      // Filter Tabs
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: [
                            _buildFilterChip(
                              'tab_all_activities'.tr(),
                              0,
                              Icons.list_alt_rounded,
                            ),
                            const SizedBox(width: 8),
                            _buildFilterChip(
                              'tab_earned'.tr(),
                              1,
                              Icons.add_circle_outline_rounded,
                              activeColor: greenTextColor,
                            ),
                            const SizedBox(width: 8),
                            _buildFilterChip(
                              'tab_spent'.tr(),
                              2,
                              Icons.remove_circle_outline_rounded,
                              activeColor: GamerTheme.redAccent,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      // Transactions & Reward Claims List
                      Expanded(
                        child: StreamBuilder<List<Map<String, dynamic>>>(
                          stream: _rewardClaimsStream,
                          initialData: _cachedRewardClaims.isNotEmpty
                              ? _cachedRewardClaims
                              : null,
                          builder: (context, claimsSnap) {
                            final incomingClaims = claimsSnap.data;
                            if (incomingClaims != null && incomingClaims.isNotEmpty) {
                              _cachedRewardClaims = incomingClaims;
                            }
                            final List<Map<String, dynamic>> rewardClaims =
                                _selectedFilter == 0
                                    ? _cachedRewardClaims
                                        .where((c) =>
                                            (c['status'] ?? '')
                                                .toString()
                                                .trim()
                                                .toLowerCase() !=
                                            'unclaimed')
                                        .toList()
                                    : const <Map<String, dynamic>>[];

                            if (txSnap.connectionState == ConnectionState.waiting &&
                                allTxs.isEmpty &&
                                claimsSnap.connectionState == ConnectionState.waiting &&
                                rewardClaims.isEmpty) {
                              return const Center(
                                child: CircularProgressIndicator(
                                  color: GamerTheme.accentBlue,
                                ),
                              );
                            }

                            List<CoinTransaction> transactions = List.from(allTxs);
                            if (rewardClaims.isNotEmpty) {
                              transactions = transactions
                                  .where((tx) => tx.type != 'game_currency_redemption')
                                  .toList();
                            }

                            if (_selectedFilter == 1) {
                              transactions =
                                  transactions.where((tx) => tx.amount > 0).toList();
                            } else if (_selectedFilter == 2) {
                              transactions =
                                  transactions.where((tx) => tx.amount < 0).toList();
                            }

                            if (rewardClaims.isEmpty && transactions.isEmpty) {
                              return _buildEmptyState();
                            }

                            final totalItems =
                                rewardClaims.length + transactions.length;
                            final hasMore = _visibleCount < totalItems;
                            final displayedCount =
                                hasMore ? _visibleCount : totalItems;

                            return ListView.separated(
                              controller: _scrollController,
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                              itemCount: displayedCount + (hasMore ? 1 : 0),
                              separatorBuilder: (_, __) => const SizedBox(height: 12),
                              itemBuilder: (context, index) {
                                if (index >= displayedCount) {
                                  return const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 12),
                                    child: Center(
                                      child: SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: GamerTheme.accentBlue,
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                if (index < rewardClaims.length) {
                                  return _buildRewardClaimCard(rewardClaims[index]);
                                }
                                final tx = transactions[index - rewardClaims.length];
                                return _buildTransactionCard(tx);
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          );
            },
          ),
        );
      },
    );
  }

  Widget _buildFilterChip(String label, int index, IconData icon, {Color activeColor = GamerTheme.accentBlue}) {
    final isSelected = _selectedFilter == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() {
          _selectedFilter = index;
          _visibleCount = _pageSize;
        }),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSelected ? activeColor.withOpacity(0.18) : ThemeService.cardSecondary,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isSelected ? activeColor : ThemeService.border,
              width: isSelected ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 14,
                color: isSelected ? activeColor : ThemeService.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  color: isSelected ? activeColor : ThemeService.textSecondary,
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRewardClaimCard(Map<String, dynamic> claim) {
    final String claimCode = (claim['claim_code'] ?? '#RW').toString();
    final String rawGame = (claim['game_name'] ?? 'free_fire').toString().toLowerCase();
    final String gameLabel =
        (rawGame == 'pubg_mobile' || rawGame.contains('pubg') || rawGame.contains('bgmi'))
            ? 'PUBG Mobile'
            : 'Free Fire';
    final String playerUid = (claim['player_uid'] ?? 'N/A').toString();
    final String playerIgn = (claim['player_ign'] ?? '').toString();
    final String teamName = (claim['team_name'] ?? 'Rank #1 Team').toString();
    final int shareAmountPkr = (claim['share_amount_pkr'] as num?)?.toInt() ?? 375;
    final String rewardLabel = (claim['reward_label'] ?? '').toString();
    final String status = (claim['status'] ?? 'pending').toString().toLowerCase();
    final String adminNote = (claim['admin_note'] ?? '').toString();
    final bool isProofExpired = SupabaseService.isProofImageExpired24h(claim);
    if (isProofExpired &&
        SupabaseService.extractProofImageUrlFromRow(claim).isNotEmpty) {
      SupabaseService.cleanupExpiredProofImages24h([claim]);
    }
    final String proofImageUrl = isProofExpired
        ? ''
        : SupabaseService.extractProofImageUrlFromRow(claim);

    final bool isDelivered = status == 'delivered';
    final bool isRejected = status == 'rejected';
    final Color accentColor = isDelivered
        ? GamerTheme.neonGreen
        : (isRejected ? GamerTheme.redAccent : const Color(0xFFFFB800));

    final DateTime? timestamp =
        LocalTimeUtils.tryParseLocal(claim['delivered_at'] ?? claim['created_at']);
    final String dateText = timestamp != null
        ? DateFormat('dd MMM yyyy • hh:mm a').format(timestamp.toLocal())
        : 'Recent';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.cardSecondary,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accentColor.withOpacity(0.55), width: 1.3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: accentColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  isDelivered
                      ? Icons.verified_rounded
                      : (isRejected ? Icons.cancel_rounded : Icons.card_giftcard_rounded),
                  color: accentColor,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '🎁 #1 Team Reward • $gameLabel',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 13.5,
                      ),
                    ),
                    if (rewardLabel.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          RewardCurrencyIcon.fromGameOrText(gameLabel, size: 14),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              rewardLabel,
                              style: TextStyle(
                                color: accentColor,
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: accentColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  isDelivered
                      ? '✅ Reward Sent'
                      : (isRejected ? '❌ Rejected' : '⏳ Pending Delivery (Top-up within 4 hrs)'),
                  style: TextStyle(
                    color: accentColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              InkWell(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: claimCode));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Claim ID copied: $claimCode'),
                      backgroundColor: GamerTheme.neonGreen,
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: ThemeService.card,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFFFFD700).withOpacity(0.45)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Claim ID: $claimCode',
                        style: const TextStyle(
                          color: Color(0xFFFFD700),
                          fontWeight: FontWeight.w900,
                          fontSize: 11,
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.copy_rounded, size: 12, color: Color(0xFFFFD700)),
                    ],
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: ThemeService.card,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Text(
                  'Game UID: $playerUid${playerIgn.isNotEmpty ? ' ($playerIgn)' : ''}',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 11,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: ThemeService.card,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Text(
                  'Team: $teamName • Share: ${NumberFormat('#,###').format(shareAmountPkr)} PKR / 1,500 PKR',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontWeight: FontWeight.w700,
                    fontSize: 11,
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
              color: accentColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: accentColor.withOpacity(0.45)),
            ),
            child: Text(
              isDelivered
                  ? 'Reward Sent! آپ کا ریوارڈ بھیج دیا گیا ہے — براہِ کرم اپنا گیم اکاؤنٹ چیک کر لیں۔\n(Claim ID: $claimCode • Game UID: $playerUid)${adminNote.isNotEmpty ? '\nNote: $adminNote' : ''}'
                  : (isRejected
                      ? 'Claim Status: Rejected${adminNote.isNotEmpty ? ' • Note: $adminNote' : ''}'
                      : '⏳ Status: Pending Delivery (Top-up within 4 hrs) • Claim ID: $claimCode • Game UID: $playerUid'),
              style: TextStyle(
                color: isDelivered ? GamerTheme.neonGreen : accentColor,
                fontWeight: FontWeight.w800,
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
          ),
          if (proofImageUrl.isNotEmpty) ...[
            const SizedBox(height: 10),
            InkWell(
              onTap: () => _showDeliveryProofDialog(
                imageUrl: proofImageUrl,
                claimCode: claimCode,
                playerUid: playerUid,
              ),
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: GamerTheme.neonGreen.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: GamerTheme.neonGreen.withOpacity(0.45),
                    width: 1.2,
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.receipt_long_rounded,
                      color: GamerTheme.neonGreen,
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '📸 Tap to View Delivery Proof Screenshot',
                        style: TextStyle(
                          color: GamerTheme.neonGreen,
                          fontWeight: FontWeight.w900,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: GamerTheme.neonGreen.withOpacity(0.18),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.zoom_out_map_rounded, size: 12, color: GamerTheme.neonGreen),
                          SizedBox(width: 4),
                          Text(
                            'View Proof',
                            style: TextStyle(
                              color: GamerTheme.neonGreen,
                              fontWeight: FontWeight.bold,
                              fontSize: 10.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            dateText,
            style: TextStyle(color: ThemeService.textSecondary, fontSize: 10.5),
          ),
        ],
      ),
    );
  }

  void _showDeliveryProofDialog({
    required String imageUrl,
    required String claimCode,
    required String playerUid,
  }) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: GamerTheme.neonGreen, width: 1.4),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: ThemeService.card,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(17)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.verified_rounded, color: GamerTheme.neonGreen, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Delivery Proof • $claimCode (UID: $playerUid)',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                      ),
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
                maxScale: 4.5,
                child: CachedNetworkImage(
                  imageUrl: imageUrl,
                  fit: BoxFit.contain,
                  memCacheWidth: 1080,
                  maxWidthDiskCache: 1080,
                  placeholder: (_, __) => const Padding(
                    padding: EdgeInsets.all(40),
                    child: Center(
                      child: CircularProgressIndicator(
                        color: GamerTheme.neonGreen,
                        strokeWidth: 2.5,
                      ),
                    ),
                  ),
                  errorWidget: (_, __, ___) => const Padding(
                    padding: EdgeInsets.all(32),
                    child: Text(
                      'Failed to load delivery proof screenshot',
                      style: TextStyle(color: Colors.white70),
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

  Widget _buildTransactionCard(CoinTransaction tx) {
    final isCredit = tx.amount > 0;
    final isWeeklyTeamReward = tx.type == 'weekly_team_reward';
    final isRedemption = tx.type == 'game_currency_redemption' || tx.type == 'store_purchase';
    final isEscrowHold = tx.type == 'escrow_hold' || tx.type == 'room_host_hold' || tx.type == 'tournament_entry';
    final isRelease = tx.type == 'escrow_release' || tx.type == 'escrow_transferred';

    final Color badgeColor = isWeeklyTeamReward
        ? const Color(0xFFFFD700)
        : isCredit
            ? GamerTheme.neonGreen
            : (isRelease ? const Color(0xFF00E5FF) : (isEscrowHold ? GamerTheme.accentOrange : GamerTheme.redAccent));

    final IconData typeIcon = _getIconForType(tx.type, isCredit);
    final String badgeText = isWeeklyTeamReward
        ? 'WEEKLY #1 TEAM'
        : isCredit
            ? 'tag_earned'.tr()
            : (isRelease
                ? 'tag_released'.tr()
                : (isEscrowHold
                    ? 'tag_escrow'.tr()
                    : (isRedemption ? 'REDEEMED' : 'tag_spent'.tr())));
    final String amountText = isCredit
        ? '+${'coins_amount_format'.tr(args: [tx.amount.toString()])}'
        : '-${'coins_amount_format'.tr(args: [tx.amount.abs().toString()])}';

    return Container(
      decoration: BoxDecoration(
        color: ThemeService.cardSecondary,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ThemeService.border),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _showTransactionDetailsDialog(tx),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: badgeColor.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: badgeColor.withOpacity(0.3)),
                  ),
                  child: Icon(typeIcon, color: badgeColor, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              tx.title,
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.bold,
                                fontSize: 13.5,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            amountText,
                            style: TextStyle(
                              color: badgeColor,
                              fontWeight: FontWeight.w900,
                              fontSize: 13.5,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        tx.description.isNotEmpty ? tx.description : (isCredit ? 'coins_added_desc'.tr() : 'coins_deducted_desc'.tr()),
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 12,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            DateFormat('dd MMM yyyy • hh:mm a').format(tx.timestamp.toLocal()),
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 11,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: badgeColor.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              badgeText,
                              style: TextStyle(
                                color: badgeColor,
                                fontSize: 9,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: ThemeService.cardSecondary,
                shape: BoxShape.circle,
                border: Border.all(color: ThemeService.border),
              ),
              child: const Text('📜', style: TextStyle(fontSize: 36)),
            ),
            const SizedBox(height: 16),
            Text(
              _selectedFilter == 1
                  ? 'no_coins_earned_yet'.tr()
                  : _selectedFilter == 2
                      ? 'no_coins_spent_yet'.tr()
                      : 'no_coin_history_yet'.tr(),
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.bold,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              'coin_history_empty_hint'.tr(),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }

  IconData _getIconForType(String type, bool isCredit) {
    switch (type) {
      case 'tournament_entry':
      case 'entry_fee':
        return Icons.sports_esports_rounded;
      case 'escrow_hold':
      case 'room_host_hold':
        return Icons.lock_clock_rounded;
      case 'escrow_refund':
      case 'room_host_refund':
      case 'refund':
        return Icons.replay_rounded;
      case 'escrow_release':
      case 'escrow_transferred':
        return Icons.verified_user_rounded;
      case 'weekly_team_reward':
      case 'win_prize':
      case 'team_prize':
      case 'win_reward':
        return Icons.emoji_events_rounded;
      case 'game_currency_redemption':
      case 'store_purchase':
        return Icons.shopping_bag_rounded;
      case 'ad_reward':
        return Icons.play_circle_fill_rounded;
      case 'daily_bonus':
      case 'daily_login':
        return Icons.calendar_today_rounded;
      case 'news_read':
        return Icons.article_rounded;
      case 'post_created':
        return Icons.edit_note_rounded;
      case 'helpful_received':
        return Icons.thumb_up_alt_rounded;
      case 'referral':
        return Icons.group_add_rounded;
      case 'admin_bonus':
        return Icons.card_giftcard_rounded;
      default:
        return isCredit ? Icons.add_circle_rounded : Icons.remove_circle_rounded;
    }
  }

  void _showTransactionDetailsDialog(CoinTransaction tx) {
    final isCredit = tx.amount > 0;
    final color = isCredit ? GamerTheme.neonGreen : GamerTheme.redAccent;

    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: ThemeService.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: ThemeService.border),
          ),
          titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
          contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          actionsPadding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(_getIconForType(tx.type, isCredit), color: color, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  tx.title,
                  style: TextStyle(color: ThemeService.textPrimary, fontSize: 16, fontWeight: FontWeight.bold),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: color.withOpacity(0.3)),
                ),
                child: Column(
                  children: [
                    Text(
                      isCredit ? 'coins_added_desc'.tr() : 'coins_deducted_desc'.tr(),
                      style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${isCredit ? '+' : ''}${tx.amount} ${'coins_label'.tr()}',
                      style: TextStyle(
                        color: color,
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _detailRow('${'reason_label'.tr()}:', tx.description.isNotEmpty ? tx.description : tx.title),
              const SizedBox(height: 8),
              _detailRow('${'type_label'.tr()}:', tx.type.replaceAll('_', ' ').toUpperCase()),
              const SizedBox(height: 8),
              _detailRow('${'date_and_time_label'.tr()}:', DateFormat('dd MMMM yyyy، hh:mm:ss a').format(tx.timestamp.toLocal())),
              if (tx.roomId != null && tx.roomId!.isNotEmpty) ...[
                const SizedBox(height: 8),
                _detailRow('${'room_id_label'.tr()}:', tx.roomId!),
              ],
              const SizedBox(height: 8),
              _detailRow('${'status_label'.tr()}:', tx.status.toUpperCase()),
              if (tx.id.isNotEmpty) ...[
                const SizedBox(height: 8),
                _detailRow('${'transaction_id_label'.tr()}:', tx.id),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('btn_close'.tr(), style: const TextStyle(color: Color(0xFF1877F2), fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );
  }

  Widget _detailRow(String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 95,
          child: Text(
            label,
            style: TextStyle(color: ThemeService.textSecondary, fontSize: 12),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(color: ThemeService.textPrimary, fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}
