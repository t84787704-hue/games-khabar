// ===============================================================================
// SHARED WALLET REPOSITORY — Single Source of Truth for User's Live G-Coins Balance
// - Backed by Supabase `public.coin_wallets` (`g_coins` synced with `coins`)
// - Exposes a shared reactive `gCoinsBalance` (ValueNotifier<int> / Stream<int>)
//   observed across Coin Store, Earn G-Coins, Coin Passbook, Settings, and Profile.
// ===============================================================================

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/coin_wallet_model.dart';
import 'gamer_auth_service.dart';
import 'supabase_service.dart';

class WalletRepository extends ChangeNotifier {
  static final WalletRepository instance = WalletRepository._internal();
  factory WalletRepository() => instance;
  WalletRepository._internal();

  /// Shared reactive G-Coins balance observed by Coin Store, Earn G-Coins,
  /// Coin Passbook, Settings & Preferences, and Profile.
  final ValueNotifier<int> gCoinsBalance = ValueNotifier<int>(0);

  /// Shared reactive CoinWallet state
  final ValueNotifier<CoinWallet?> walletNotifier = ValueNotifier<CoinWallet?>(null);

  final StreamController<int> _gCoinsStreamController =
      StreamController<int>.broadcast();

  Stream<int> get gCoinsStream => _gCoinsStreamController.stream;

  int get currentGCoins => gCoinsBalance.value;

  String _activeUserId = '';
  String get activeUserId => _activeUserId;
  bool _isSyncing = false;
  DateTime? _lastRemoteFetchAt;

  String resolveActiveUserId([String? explicitUserId]) {
    if (explicitUserId != null && explicitUserId.trim().isNotEmpty) {
      return explicitUserId.trim();
    }
    final authUid = GamerAuthService().currentUid;
    if (authUid != null && authUid.trim().isNotEmpty) return authUid.trim();
    final supaUid = SupabaseService.client.auth.currentUser?.id;
    if (supaUid != null && supaUid.trim().isNotEmpty) return supaUid.trim();
    final gamerUid = GamerAuthService().currentGamer?.uid;
    if (gamerUid != null && gamerUid.trim().isNotEmpty) return gamerUid.trim();
    return _activeUserId;
  }

  /// Immediately updates the shared live G-Coins state across all screens.
  void publishLiveBalance(
    int newGCoins, {
    String? userId,
    CoinWallet? wallet,
    int? lifetimeEarned,
    int? lifetimeSpent,
  }) {
    final sanitized = newGCoins.clamp(0, 999999999);
    final uid = resolveActiveUserId(userId);
    if (uid.isNotEmpty) {
      _activeUserId = uid;
    }

    if (wallet != null) {
      final syncedWallet = (wallet.coins == sanitized &&
              lifetimeEarned == null &&
              lifetimeSpent == null)
          ? wallet
          : wallet.copyWith(
              coins: sanitized,
              lifetimeEarned: lifetimeEarned ?? wallet.lifetimeEarned,
              lifetimeSpent: lifetimeSpent ?? wallet.lifetimeSpent,
              updatedAt: DateTime.now(),
            );
      walletNotifier.value = syncedWallet;
      _cacheWalletLocally(syncedWallet);
    } else if (walletNotifier.value != null) {
      final current = walletNotifier.value!;
      final updated = current.copyWith(
        coins: sanitized,
        lifetimeEarned: lifetimeEarned ?? current.lifetimeEarned,
        lifetimeSpent: lifetimeSpent ?? current.lifetimeSpent,
        updatedAt: DateTime.now(),
      );
      walletNotifier.value = updated;
      _cacheWalletLocally(updated);
    }

    if (gCoinsBalance.value != sanitized) {
      gCoinsBalance.value = sanitized;
    }
    if (!_gCoinsStreamController.isClosed) {
      _gCoinsStreamController.add(sanitized);
    }

    try {
      final currentGamer = GamerAuthService().currentGamer;
      if (currentGamer != null &&
          (uid.isEmpty ||
              currentGamer.uid == uid ||
              SupabaseService.toUuid(currentGamer.uid) ==
                  SupabaseService.toUuid(uid)) &&
          currentGamer.coins != sanitized) {
        GamerAuthService().currentGamerNotifier.value =
            currentGamer.copyWith(coins: sanitized);
      }
    } catch (_) {}

    notifyListeners();
  }

  /// Fetches the authoritative `g_coins` balance from `public.coin_wallets`
  /// (and reconciles with `coin_transactions` if `coin_wallets` lagged behind).
  Future<int> refreshForCurrentUser({
    String? userId,
    bool force = false,
  }) async {
    final uid = resolveActiveUserId(userId);
    if (uid.isEmpty) return gCoinsBalance.value;

    if (!force &&
        _activeUserId == uid &&
        _lastRemoteFetchAt != null &&
        DateTime.now().difference(_lastRemoteFetchAt!).inSeconds < 3 &&
        gCoinsBalance.value > 0) {
      return gCoinsBalance.value;
    }

    _activeUserId = uid;

    // 1. Seed from local cache if current balance is still 0
    if (gCoinsBalance.value <= 0) {
      final cached = await _loadCachedWallet(uid);
      if (cached != null && cached.coins > 0) {
        publishLiveBalance(cached.coins, userId: uid, wallet: cached);
      }
    }

    try {
      final wallet = await fetchOrSyncWalletFromSupabase(uid);
      _lastRemoteFetchAt = DateTime.now();
      publishLiveBalance(wallet.coins, userId: uid, wallet: wallet);
      return wallet.coins;
    } catch (e) {
      debugPrint('[WalletRepository] refreshForCurrentUser error: $e');
      return gCoinsBalance.value;
    }
  }

  /// Read-only authoritative balance refresh from `public.coin_wallets` first,
  /// falling back to `public.profiles` (and then `public.users`) if `coin_wallets`
  /// has no row. Never sums `coins` + `g_coins` and never writes back to Supabase.
  Future<int?> refreshBalanceFromServer({String? userId}) async {
    final uid = resolveActiveUserId(userId);
    if (uid.isEmpty) return null;
    final cleanUid = uid.trim();
    final uuidUid = SupabaseService.toUuid(cleanUid);

    int? parseNullableInt(dynamic raw) {
      if (raw == null) return null;
      if (raw is num) return raw.toInt();
      if (raw is String) return int.tryParse(raw.trim());
      return null;
    }

    int? extractSingleBalance(Map<String, dynamic> row, {required bool preferGCoins}) {
      final int? gVal = parseNullableInt(row['g_coins']) ?? parseNullableInt(row['gCoins']);
      final int? cVal = parseNullableInt(row['coins']);
      // Single canonical value only — NEVER add `coins + g_coins` together.
      final int? picked = preferGCoins ? (gVal ?? cVal) : (cVal ?? gVal);
      return picked?.clamp(0, 999999999);
    }

    int? resolvedBalance;
    CoinWallet? resolvedWallet;
    String source = 'none';

    // 1. Primary source: `public.coin_wallets` (`g_coins` preferred, fallback `coins`)
    Map<String, dynamic>? walletRow;
    try {
      walletRow = await SupabaseService.client
          .from('coin_wallets')
          .select()
          .eq('user_id', cleanUid)
          .limit(1)
          .maybeSingle()
          .timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('[WalletRepository] refreshBalanceFromServer coin_wallets(cleanUid) error: $e');
    }

    if (walletRow == null && uuidUid != cleanUid) {
      try {
        walletRow = await SupabaseService.client
            .from('coin_wallets')
            .select()
            .eq('user_id', uuidUid)
            .limit(1)
            .maybeSingle()
            .timeout(const Duration(seconds: 6));
      } catch (e) {
        debugPrint('[WalletRepository] refreshBalanceFromServer coin_wallets(uuidUid) error: $e');
      }
    }

    if (walletRow != null) {
      resolvedBalance = extractSingleBalance(walletRow, preferGCoins: true);
      if (resolvedBalance != null) {
        final parsed = CoinWallet.fromMap(walletRow, cleanUid);
        resolvedWallet = parsed.copyWith(coins: resolvedBalance);
        source = 'coin_wallets';
      }
    }

    // 2. Fallback source: `public.profiles` (if `coin_wallets` had no row/balance)
    if (resolvedBalance == null) {
      try {
        final profileRow = await SupabaseService.client
            .from('profiles')
            .select()
            .eq('id', uuidUid)
            .limit(1)
            .maybeSingle()
            .timeout(const Duration(seconds: 6));
        if (profileRow != null) {
          resolvedBalance = extractSingleBalance(profileRow, preferGCoins: true);
          if (resolvedBalance != null) {
            source = 'profiles';
          }
        }
      } catch (e) {
        debugPrint('[WalletRepository] refreshBalanceFromServer profiles error: $e');
      }
    }

    // 3. Final fallback: `public.users` (single column, never summed)
    if (resolvedBalance == null) {
      try {
        final userRow = await SupabaseService.client
            .from('users')
            .select()
            .eq('id', uuidUid)
            .limit(1)
            .maybeSingle()
            .timeout(const Duration(seconds: 6));
        if (userRow != null) {
          resolvedBalance = extractSingleBalance(userRow, preferGCoins: false);
          if (resolvedBalance != null) {
            source = 'users';
          }
        }
      } catch (e) {
        debugPrint('[WalletRepository] refreshBalanceFromServer users error: $e');
      }
    }

    if (resolvedBalance != null) {
      _activeUserId = cleanUid;
      _lastRemoteFetchAt = DateTime.now();
      publishLiveBalance(
        resolvedBalance,
        userId: cleanUid,
        wallet: resolvedWallet,
      );
      debugPrint(
        '[WalletRepository] refreshBalanceFromServer uid=$cleanUid source=$source balance=$resolvedBalance',
      );
    } else {
      debugPrint(
        '[WalletRepository] refreshBalanceFromServer uid=$cleanUid returned no balance row.',
      );
    }

    return resolvedBalance;
  }

  /// Reads `public.coin_wallets` by `user_id` (`g_coins` as primary source of truth),
  /// verifies against `coin_transactions` ledger so stale rows (e.g. 125 vs 13,965)
  /// are healed automatically, and keeps `coin_wallets.g_coins`, `coin_wallets.coins`,
  /// and `users.coins` in sync.
  Future<CoinWallet> fetchOrSyncWalletFromSupabase(String userId) async {
    final cleanUid = userId.trim();
    final uuidUid = SupabaseService.toUuid(cleanUid);

    Map<String, dynamic>? walletRow;

    // Query `public.coin_wallets` by `user_id` (avoiding non-existent `id` column filter errors)
    try {
      walletRow = await SupabaseService.client
          .from('coin_wallets')
          .select()
          .eq('user_id', cleanUid)
          .limit(1)
          .maybeSingle();
    } catch (_) {}

    if (walletRow == null && uuidUid != cleanUid) {
      try {
        walletRow = await SupabaseService.client
            .from('coin_wallets')
            .select()
            .eq('user_id', uuidUid)
            .limit(1)
            .maybeSingle();
      } catch (_) {}
    }

    DateTime? localDailyClaim = await _loadLocalDailyBonusClaim(cleanUid);

    int walletGCoins = 0;
    int walletCoins = 0;
    int escrowCoins = 0;
    int lifetimeEarned = 0;
    int lifetimeSpent = 0;
    int trustScore = 100;
    DateTime? remoteDailyClaim;

    if (walletRow != null) {
      final parsed = CoinWallet.fromMap(walletRow, cleanUid);
      walletGCoins = (walletRow['g_coins'] as num?)?.toInt() ?? parsed.coins;
      walletCoins = (walletRow['coins'] as num?)?.toInt() ?? parsed.coins;
      escrowCoins = parsed.escrowCoins;
      lifetimeEarned = parsed.lifetimeEarned;
      lifetimeSpent = parsed.lifetimeSpent;
      trustScore = parsed.trustScore;
      remoteDailyClaim = parsed.lastDailyBonusClaim;
    }

    // Check personal `coin_transactions` ledger totals (excluding Team Wallet-only
    // tournament entry/refund rows that do not change Personal Wallet balance).
    int? ledgerBalance;
    int ledgerEarned = 0;
    int ledgerSpent = 0;
    try {
      final dynamic txRows = await SupabaseService.client
          .from('coin_transactions')
          .select('amount, type')
          .or('user_id.eq.$cleanUid,user_id.eq.$uuidUid')
          .limit(5000);
      if (txRows is List && txRows.isNotEmpty) {
        for (final r in txRows) {
          final String txType =
              (r['type'] ?? '').toString().trim().toLowerCase();
          if (txType == 'team_wallet_tournament_entry' ||
              txType == 'team_wallet_tournament_refund') {
            continue;
          }
          final amt = (r['amount'] as num?)?.toInt() ?? 0;
          if (amt > 0) {
            ledgerEarned += amt;
          } else if (amt < 0) {
            ledgerSpent += amt.abs();
          }
        }
        if (ledgerEarned > 0 || ledgerSpent > 0) {
          ledgerBalance = (ledgerEarned - ledgerSpent).clamp(0, 999999999);
        }
      }
    } catch (_) {}

    // Also check `users.coins` only if both `coin_wallets` and `coin_transactions` are empty
    int userTableCoins = 0;
    if (walletRow == null && ledgerBalance == null) {
      try {
        final userRow = await SupabaseService.client
            .from('users')
            .select('coins')
            .or('id.eq.$cleanUid,uid.eq.$cleanUid')
            .limit(1)
            .maybeSingle();
        if (userRow != null) {
          userTableCoins = (userRow['coins'] as num?)?.toInt() ?? 0;
        }
      } catch (_) {}
    }

    int authoritativeGCoins;
    bool needsBackendHeal = false;

    if (walletRow != null) {
      // `coin_wallets.g_coins` is the authoritative Personal Wallet balance
      final bool hasExplicitGCoins = walletRow['g_coins'] != null;
      authoritativeGCoins =
          hasExplicitGCoins ? walletGCoins.clamp(0, 999999999) : walletCoins.clamp(0, 999999999);
      if (walletGCoins != walletCoins) {
        needsBackendHeal = true;
      }
      // Only heal a zeroed-out `coin_wallets` row from ledger when no spend brought it to 0
      if (authoritativeGCoins == 0 &&
          ledgerBalance != null &&
          ledgerBalance > 0 &&
          lifetimeSpent == 0) {
        authoritativeGCoins = ledgerBalance;
        needsBackendHeal = true;
      }
    } else if (ledgerBalance != null) {
      authoritativeGCoins = ledgerBalance;
      needsBackendHeal = true;
    } else {
      authoritativeGCoins = userTableCoins > 0 ? userTableCoins : 1000;
      needsBackendHeal = true;
    }

    // Reconcile Total Credited & Total Spent so they always match Current Balance cleanly
    int resolvedEarned;
    int resolvedSpent;
    if (ledgerEarned > 0 || ledgerSpent > 0) {
      final int ledgerNet = ledgerEarned - ledgerSpent;
      if (authoritativeGCoins >= ledgerNet) {
        resolvedEarned = ledgerEarned + (authoritativeGCoins - ledgerNet);
        resolvedSpent = ledgerSpent;
      } else {
        resolvedEarned = ledgerEarned;
        resolvedSpent = ledgerSpent + (ledgerNet - authoritativeGCoins);
      }
    } else {
      resolvedSpent = lifetimeSpent.clamp(0, 999999999);
      resolvedEarned = (authoritativeGCoins + resolvedSpent).clamp(0, 999999999);
    }

    final effectiveDailyClaim = remoteDailyClaim ?? localDailyClaim;

    final resolvedWallet = CoinWallet(
      userId: cleanUid,
      coins: authoritativeGCoins,
      escrowCoins: escrowCoins,
      lifetimeEarned: resolvedEarned,
      lifetimeSpent: resolvedSpent,
      trustScore: trustScore,
      lastDailyBonusClaim: effectiveDailyClaim,
      updatedAt: DateTime.now(),
    );

    publishLiveBalance(
      authoritativeGCoins,
      userId: cleanUid,
      wallet: resolvedWallet,
    );

    if (needsBackendHeal) {
      unawaited(
        persistWalletToSupabase(
          userId: cleanUid,
          gCoins: authoritativeGCoins,
          escrowCoins: escrowCoins,
          lifetimeEarned: resolvedWallet.lifetimeEarned,
          lifetimeSpent: resolvedWallet.lifetimeSpent,
          trustScore: trustScore,
        ),
      );
    }

    return resolvedWallet;
  }

  /// Writes `g_coins` and `coins` cleanly to `public.coin_wallets` (using `user_id` schema columns)
  /// and syncs `coins` to `public.users`.
  Future<void> persistWalletToSupabase({
    required String userId,
    required int gCoins,
    int? escrowCoins,
    int? lifetimeEarned,
    int? lifetimeSpent,
    int? trustScore,
    DateTime? lastDailyBonusClaim,
    bool bypassSyncGuard = false,
  }) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;
    if (!bypassSyncGuard && _isSyncing) return;
    final bool acquiredSyncGuard = !bypassSyncGuard;
    if (acquiredSyncGuard) _isSyncing = true;

    try {
      final currentW = walletNotifier.value;
      final int safeCoins = gCoins.clamp(0, 999999999);
      final int safeEscrow = escrowCoins ?? currentW?.escrowCoins ?? 0;
      final int safeEarned =
          lifetimeEarned ?? currentW?.lifetimeEarned ?? safeCoins;
      final int safeSpent = lifetimeSpent ?? currentW?.lifetimeSpent ?? 0;
      final int safeTrust = trustScore ?? currentW?.trustScore ?? 100;

      if (lastDailyBonusClaim != null) {
        await _saveLocalDailyBonusClaim(cleanUid, lastDailyBonusClaim);
      }

      // Core schema payload for `public.coin_wallets`:
      // user_id, coins, g_coins, escrow_coins, lifetime_earned, lifetime_spent, trust_score
      final Map<String, dynamic> coreWalletPayload = {
        'user_id': cleanUid,
        'g_coins': safeCoins,
        'coins': safeCoins,
        'escrow_coins': safeEscrow,
        'lifetime_earned': safeEarned,
        'lifetime_spent': safeSpent,
        'trust_score': safeTrust,
      };

      bool walletSaved = false;

      // 1. Try updating existing row in `public.coin_wallets` by `user_id`
      try {
        final List<dynamic> updated = await SupabaseService.client
            .from('coin_wallets')
            .update(coreWalletPayload)
            .eq('user_id', cleanUid)
            .select('user_id');
        if (updated.isNotEmpty) {
          walletSaved = true;
        }
      } catch (e) {
        debugPrint('[WalletRepository] coin_wallets update by user_id notice: $e');
      }

      // 2. Also try UUID form of `user_id` if row was stored under UUID
      final String uuidUid = SupabaseService.toUuid(cleanUid);
      if (!walletSaved && uuidUid != cleanUid) {
        try {
          final List<dynamic> updatedUuid = await SupabaseService.client
              .from('coin_wallets')
              .update({
                ...coreWalletPayload,
                'user_id': uuidUid,
              })
              .eq('user_id', uuidUid)
              .select('user_id');
          if (updatedUuid.isNotEmpty) {
            walletSaved = true;
          }
        } catch (_) {}
      }

      // 3. If no existing row matched, upsert on `user_id` (or insert)
      if (!walletSaved) {
        try {
          await SupabaseService.client
              .from('coin_wallets')
              .upsert(coreWalletPayload, onConflict: 'user_id');
          walletSaved = true;
        } catch (_) {
          try {
            await SupabaseService.client
                .from('coin_wallets')
                .insert(coreWalletPayload);
            walletSaved = true;
          } catch (e) {
            debugPrint('[WalletRepository] coin_wallets insert fallback error: $e');
          }
        }
      }

      // 4. Sync `coins` to `public.users` safely (avoid `id.eq` 22P02 when non-UUID)
      final bool isUuid = RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
      ).hasMatch(cleanUid);
      try {
        if (isUuid) {
          await SupabaseService.client
              .from('users')
              .update({'coins': safeCoins})
              .or('id.eq.$cleanUid,uid.eq.$cleanUid');
        } else {
          await SupabaseService.client
              .from('users')
              .update({'coins': safeCoins})
              .eq('uid', cleanUid);
        }
      } catch (e) {
        debugPrint('[WalletRepository] users.coins sync notice: $e');
      }
      // Best-effort optional `g_coins` update on `users` if that column exists
      try {
        if (isUuid) {
          await SupabaseService.client
              .from('users')
              .update({'g_coins': safeCoins})
              .or('id.eq.$cleanUid,uid.eq.$cleanUid');
        } else {
          await SupabaseService.client
              .from('users')
              .update({'g_coins': safeCoins})
              .eq('uid', cleanUid);
        }
      } catch (_) {}
    } finally {
      if (acquiredSyncGuard) _isSyncing = false;
    }
  }

  Future<void> _cacheWalletLocally(CoinWallet wallet) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'cached_wallet_${wallet.userId}',
        jsonEncode(wallet.toJson()),
      );
    } catch (_) {}
  }

  Future<CoinWallet?> _loadCachedWallet(String userId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final str = prefs.getString('cached_wallet_$userId');
      if (str != null && str.isNotEmpty) {
        final w = CoinWallet.fromMap(jsonDecode(str), userId);
        final savedClaim = await _loadLocalDailyBonusClaim(userId);
        if (savedClaim != null && w.lastDailyBonusClaim == null) {
          return w.copyWith(lastDailyBonusClaim: savedClaim);
        }
        return w;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _saveLocalDailyBonusClaim(String userId, DateTime claimedAt) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'last_daily_bonus_claim_$userId',
        claimedAt.toUtc().toIso8601String(),
      );
    } catch (_) {}
  }

  Future<DateTime?> _loadLocalDailyBonusClaim(String userId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('last_daily_bonus_claim_$userId');
      if (raw != null && raw.isNotEmpty) {
        return DateTime.tryParse(raw);
      }
    } catch (_) {}
    return null;
  }
}
