import 'package:easy_localization/easy_localization.dart';
// ===============================================================================
// COIN WALLET SERVICE — With Automatic 500/1000 Coins Team Moderation & Alerts
// -------------------------------------------------------------------------------
// File: lib/services/coin_wallet_service.dart
// ===============================================================================

import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/coin_wallet_model.dart';
import '../models/coin_transaction_model.dart';
import 'device_referral_token_service.dart';
import 'gamer_auth_service.dart';
import 'coin_earning_schedule_service.dart';
import 'coin_reward_service.dart';
import 'notification_service.dart';
import 'supabase_service.dart';
import 'team_service.dart';
import 'tournament_host_service.dart';
import 'wallet_repository.dart';

class ReferralClaimResult {
  final bool ok;
  final String status;
  final int coinsAwarded;
  final int? balanceAfter;
  final String message;
  final String? errorDetails;
  final Map<String, dynamic>? rawResponse;

  const ReferralClaimResult({
    required this.ok,
    required this.status,
    required this.coinsAwarded,
    this.balanceAfter,
    required this.message,
    this.errorDetails,
    this.rawResponse,
  });

  /// Backward-compatible alias for [ok].
  bool get success => ok;

  bool get isBlockedDuplicateDevice =>
      status == 'already_claimed_on_device' ||
      status == 'blocked_duplicate_device';

  bool get isRpcUnavailable {
    final s = status.toLowerCase();
    final m = message.toLowerCase();
    final d = (errorDetails ?? '').toLowerCase();
    return s == 'rpc_unavailable' ||
        s.contains('pgrst202') ||
        d.contains('pgrst202') ||
        m.contains('pgrst202') ||
        m.contains('schema cache') ||
        d.contains('schema cache') ||
        m.contains('could not find the function') ||
        d.contains('could not find the function');
  }

  /// Short user-safe message with no raw PostgREST / PGRST202 / stack details.
  String get friendlyMessage {
    if (isRpcUnavailable) {
      return 'Referral bonus is temporarily unavailable.';
    }
    if (ok) {
      if (coinsAwarded > 0) {
        return 'Referral bonus claimed! +$coinsAwarded G-Coins added.';
      }
      return message.trim().isNotEmpty
          ? message.trim()
          : 'Referral bonus applied!';
    }
    if (isBlockedDuplicateDevice) {
      return CoinWalletService.duplicateDeviceBlockedMessage;
    }
    final cleaned = message.trim();
    final lower = cleaned.toLowerCase();
    if (cleaned.isEmpty ||
        lower.contains('postgrestexception') ||
        lower.contains('pgrst') ||
        lower.contains('schema cache') ||
        lower.contains('socketexception') ||
        lower.contains('clientexception') ||
        lower.contains('stacktrace')) {
      return 'Referral bonus is temporarily unavailable.';
    }
    return cleaned;
  }

  /// Debug-only summary (for debugPrint logs, never for user-facing SnackBars).
  String formatSummary() {
    final String balText = balanceAfter != null ? '$balanceAfter' : 'N/A';
    final String base =
        '${message.isNotEmpty ? message : 'Referral response received.'}\n'
        'ok: $ok | status: $status | coins_awarded: $coinsAwarded | balance_after: $balText';
    if (errorDetails != null && errorDetails!.trim().isNotEmpty) {
      return '$base\nerror: ${errorDetails!.trim()}';
    }
    return base;
  }
}

class CoinWalletService extends ChangeNotifier {
  static final CoinWalletService _instance = CoinWalletService._internal();
  factory CoinWalletService() => _instance;
  CoinWalletService._internal();

  CoinWallet? _currentWallet;
  CoinWallet? get currentWallet =>
      _currentWallet ?? WalletRepository.instance.walletNotifier.value;

  ValueListenable<int> get gCoinsBalance => WalletRepository.instance.gCoinsBalance;

  StreamSubscription? _walletSub;

  Future<void> _syncToUserDocAndNotifiers(String userId, int coins) async {
    if (userId.isEmpty) return;

    if (_currentWallet != null &&
        (_currentWallet!.userId == userId || userId.isEmpty)) {
      _currentWallet = _currentWallet!.copyWith(
        coins: coins,
        updatedAt: DateTime.now(),
      );
      _saveToLocal(_currentWallet!);
    }

    WalletRepository.instance.publishLiveBalance(
      coins,
      userId: userId,
      wallet: _currentWallet,
    );

    try {
      CoinRewardService().coinsNotifier.value = coins;
    } catch (_) {}

    notifyListeners();

    await WalletRepository.instance.persistWalletToSupabase(
      userId: userId,
      gCoins: coins,
    );
  }

  static bool _hasTeamsStatusColumn = true;

  static Future<void> _checkTeamEligibility(String userId, int newCoins) async {
    if (userId.isEmpty) return;
    try {
      final nowStr = DateTime.now().toIso8601String();

      // Team freeze system removed: teams must never be frozen or blocked
      // regardless of coin balance (even below 1,000 or 0). Automatically
      // restore any legacy 'frozen' teams back to 'active'.
      if (_hasTeamsStatusColumn) {
        try {
          final leaderTeams = await SupabaseService.client
              .from('teams')
              .select('id, status')
              .eq('leader_id', userId);

          if (leaderTeams is List && leaderTeams.isNotEmpty) {
            for (final team in leaderTeams) {
              final teamId = team['id']?.toString() ?? '';
              if (teamId.isEmpty) continue;
              final currentStatus =
                  (team['status'] ?? 'active').toString().toLowerCase();

              if (currentStatus == 'frozen') {
                await SupabaseService.client.from('teams').update({
                  'status': 'active',
                  'frozen_reason': null,
                  'updated_at': nowStr,
                }).eq('id', teamId);
              }
            }
          }
        } catch (e) {
          final err = e.toString().toLowerCase();
          if (err.contains('42703') ||
              err.contains('column') ||
              err.contains('does not exist')) {
            _hasTeamsStatusColumn = false;
          }
        }
      }
    } catch (e) {
      debugPrint('[CoinWalletService] _checkTeamEligibility error: $e');
    }
  }

  static Future<void> _sendDetailedNotification({
    required String userId,
    required String type,
    required String title,
    required String message,
  }) async {
    try {
      final nowStr = DateTime.now().toUtc().toIso8601String();
      await SupabaseService.client.from('notifications').insert({
        'user_id': SupabaseService.toUuid(userId),
        'type': type,
        'title': title,
        'body': message,
        'is_read': false,
        'is_seen': false,
        'priority': 'high',
        'created_at': nowStr,
      });

      try {
        await NotificationService().sendNotification(
          userId: userId,
          type: type,
          title: title,
          body: message,
          priority: 'high',
        );
      } catch (_) {}
    } catch (e) {
      debugPrint('[CoinWalletService] _sendDetailedNotification error: $e');
    }
  }

  static final Map<String, Future<void>> _userCoinLocks = <String, Future<void>>{};
  static final Set<String> _inFlightReferralUsers = <String>{};
  static const String pendingReferralCodePrefKey = 'pending_login_referral_code_v1';
  static const int referralBonusCoins = 200;

  static final RegExp _uuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static bool _isValidUuid(String value) => _uuidPattern.hasMatch(value.trim());

  static Future<void> _runSerializedForUser(
    String lockKey,
    Future<void> Function() action,
  ) {
    final prev = _userCoinLocks[lockKey] ?? Future<void>.value();
    final completer = Completer<void>();
    final next = completer.future;
    _userCoinLocks[lockKey] = next;

    prev.whenComplete(() async {
      try {
        await action();
      } finally {
        if (!completer.isCompleted) {
          completer.complete();
        }
        if (identical(_userCoinLocks[lockKey], next)) {
          _userCoinLocks.remove(lockKey);
        }
      }
    });

    return next;
  }

  static Future<void> updateCoins({
    required String userId,
    required int amount,
    required String type,
    required String description,
    String? title,
    String? roomId,
    String? teamId,
    String? gameName,
    String? winProofUrl,
    int? inEscrowChange,
  }) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;

    final String targetUuid =
        _isValidUuid(cleanUid) ? cleanUid : SupabaseService.toUuid(cleanUid);
    final String lockKey = targetUuid.toLowerCase();

    await _runSerializedForUser(lockKey, () async {
      await _updateCoinsLocked(
        cleanUid: cleanUid,
        targetUuid: targetUuid,
        amount: amount,
        type: type,
        description: description,
        title: title,
        roomId: roomId,
        teamId: teamId,
        gameName: gameName,
        winProofUrl: winProofUrl,
        inEscrowChange: inEscrowChange,
      );
    });
  }

  static Future<void> _updateCoinsLocked({
    required String cleanUid,
    required String targetUuid,
    required int amount,
    required String type,
    required String description,
    String? title,
    String? roomId,
    String? teamId,
    String? gameName,
    String? winProofUrl,
    int? inEscrowChange,
  }) async {
    try {
      final now = DateTime.now();
      final String loggedInUid = (GamerAuthService().currentUid ?? '').trim();
      final String loggedInUuid = loggedInUid.isNotEmpty
          ? (_isValidUuid(loggedInUid)
              ? loggedInUid
              : SupabaseService.toUuid(loggedInUid))
          : '';
      final bool isCurrentUser = loggedInUid.isEmpty ||
          cleanUid.toLowerCase() == loggedInUid.toLowerCase() ||
          targetUuid.toLowerCase() == loggedInUuid.toLowerCase();

      // 1. Resolve current authoritative G-Coins balance from `public.coin_wallets` first
      int currentCoins = isCurrentUser
          ? (WalletRepository.instance.currentGCoins > 0
              ? WalletRepository.instance.currentGCoins
              : ((_instance._currentWallet != null &&
                      (_instance._currentWallet!.userId == cleanUid || cleanUid.isEmpty))
                  ? _instance._currentWallet!.coins
                  : 0))
          : 0;
      int currentEscrow = (isCurrentUser &&
              _instance._currentWallet != null &&
              (_instance._currentWallet!.userId == cleanUid || cleanUid.isEmpty))
          ? _instance._currentWallet!.escrowCoins
          : 0;
      int lifetimeEarned = (isCurrentUser &&
              _instance._currentWallet != null &&
              (_instance._currentWallet!.userId == cleanUid || cleanUid.isEmpty))
          ? _instance._currentWallet!.lifetimeEarned
          : currentCoins;
      int lifetimeSpent = (isCurrentUser &&
              _instance._currentWallet != null &&
              (_instance._currentWallet!.userId == cleanUid || cleanUid.isEmpty))
          ? _instance._currentWallet!.lifetimeSpent
          : 0;
      int trustScore = (isCurrentUser &&
              _instance._currentWallet != null &&
              (_instance._currentWallet!.userId == cleanUid || cleanUid.isEmpty))
          ? _instance._currentWallet!.trustScore
          : 100;

      try {
        Map<String, dynamic>? walletRow = await SupabaseService.client
            .from('coin_wallets')
            .select()
            .eq('user_id', cleanUid)
            .limit(1)
            .maybeSingle()
            .timeout(const Duration(seconds: 3));

        if (walletRow == null && targetUuid != cleanUid) {
          walletRow = await SupabaseService.client
              .from('coin_wallets')
              .select()
              .eq('user_id', targetUuid)
              .limit(1)
              .maybeSingle()
              .timeout(const Duration(seconds: 3));
        }

        if (walletRow != null) {
          final parsed = CoinWallet.fromMap(walletRow, cleanUid);
          if (isCurrentUser) {
            if (parsed.coins > 0 || currentCoins == 0) {
              // Keep whichever is higher if local repository already reconciled with ledger
              if (WalletRepository.instance.currentGCoins > parsed.coins) {
                currentCoins = WalletRepository.instance.currentGCoins;
              } else {
                currentCoins = parsed.coins;
              }
            }
          } else {
            currentCoins = parsed.coins;
          }
          currentEscrow = parsed.escrowCoins;
          lifetimeEarned = parsed.lifetimeEarned > currentCoins
              ? parsed.lifetimeEarned
              : currentCoins;
          lifetimeSpent = parsed.lifetimeSpent;
          trustScore = parsed.trustScore;
        }
      } catch (e) {
        debugPrint('updateCoins: fetch coin_wallets notice: $e');
      }

      if (currentCoins <= 0) {
        try {
          Map<String, dynamic>? userRow;
          if (_isValidUuid(cleanUid)) {
            userRow = await SupabaseService.client
                .from('users')
                .select('coins')
                .eq('id', cleanUid)
                .limit(1)
                .maybeSingle()
                .timeout(const Duration(seconds: 3));
          }
          if (userRow == null) {
            userRow = await SupabaseService.client
                .from('users')
                .select('coins')
                .eq('uid', cleanUid)
                .limit(1)
                .maybeSingle()
                .timeout(const Duration(seconds: 3));
          }
          if (userRow != null) {
            final uCoins = (userRow['coins'] as num?)?.toInt() ?? 0;
            if (uCoins > 0) currentCoins = uCoins;
          }
        } catch (_) {}
      }

      final newCoins = (currentCoins + amount).clamp(0, 999999999);
      final newEscrow = (currentEscrow + (inEscrowChange ?? 0)).clamp(0, 999999999);

      if (amount > 0) {
        lifetimeEarned += amount;
      } else if (amount < 0 && (inEscrowChange == null || inEscrowChange == 0)) {
        lifetimeSpent += amount.abs();
      }

      final updatedWallet = CoinWallet(
        userId: cleanUid,
        coins: newCoins,
        escrowCoins: newEscrow,
        lifetimeEarned: lifetimeEarned,
        lifetimeSpent: lifetimeSpent,
        trustScore: trustScore,
        lastDailyBonusClaim: type == 'daily_bonus'
            ? now
            : (_instance._currentWallet?.lastDailyBonusClaim ??
                WalletRepository.instance.walletNotifier.value?.lastDailyBonusClaim),
        updatedAt: now,
      );

      // Only update the active user's local wallet/notifiers — never overwrite them when crediting another user (e.g., referrer)
      if (isCurrentUser) {
        _instance._currentWallet = updatedWallet;
        WalletRepository.instance.publishLiveBalance(
          newCoins,
          userId: cleanUid,
          wallet: updatedWallet,
        );
        _instance.notifyListeners();
        _instance._saveToLocal(updatedWallet);

        try {
          CoinRewardService().coinsNotifier.value = newCoins;
        } catch (_) {}
      }

      final Map<String, dynamic> txData = {
        'user_id': targetUuid,
        'type': type,
        'amount': amount,
        'status': 'completed',
        'title': title ?? description,
        'description': description,
        'balance_after': newCoins,
        'created_at': now.toUtc().toIso8601String(),
      };
      if (roomId != null && roomId.isNotEmpty) {
        txData['room_id'] = roomId;
        txData['reference_id'] = roomId;
      }
      if (teamId != null && teamId.isNotEmpty) {
        txData['team_id'] = teamId;
      }
      if (gameName != null && gameName.isNotEmpty) {
        txData['game_name'] = gameName;
      }
      if (winProofUrl != null && winProofUrl.isNotEmpty) {
        txData['win_proof_url'] = winProofUrl;
      }

      final String combinedDesc =
          (title != null && title.isNotEmpty) ? '$title - $description' : description;

      // Persist to `public.coin_wallets` (`g_coins` & `coins`) and `public.users` (`coins`)
      await WalletRepository.instance.persistWalletToSupabase(
        userId: cleanUid,
        gCoins: newCoins,
        escrowCoins: newEscrow,
        lifetimeEarned: lifetimeEarned,
        lifetimeSpent: lifetimeSpent,
        trustScore: trustScore,
        lastDailyBonusClaim: type == 'daily_bonus' ? now : null,
        bypassSyncGuard: true,
      );

      // Persist transaction ledger entries non-blockingly so UI buttons never stay in Sending... state
      Future<void>(() async {
        try {
          await SupabaseService.client
              .from('coin_transactions')
              .insert(txData);
        } catch (e) {
          debugPrint('updateCoins: coin_transactions insert error: $e, trying schema-fallback');
          try {
            await SupabaseService.client
                .from('coin_transactions')
                .insert({
                  'user_id': targetUuid,
                  'amount': amount,
                  'type': type,
                  'description': combinedDesc,
                  'balance_after': newCoins,
                  if (roomId != null && roomId.isNotEmpty) 'reference_id': roomId,
                  'created_at': now.toUtc().toIso8601String(),
                });
          } catch (e2) {
            debugPrint('updateCoins: fallback coin_transactions insert error: $e2, trying minimal schema');
            try {
              await SupabaseService.client
                  .from('coin_transactions')
                  .insert({
                    'user_id': targetUuid,
                    'amount': amount,
                    'type': type,
                    'description': combinedDesc,
                    'created_at': now.toUtc().toIso8601String(),
                  });
            } catch (e3) {
              debugPrint('updateCoins: minimal coin_transactions insert error: $e3');
            }
          }
        }

        try {
          await SupabaseService.client
              .from('transactions')
              .insert(txData);
        } catch (_) {}

        if (type != 'team_weekly_contribution' &&
            type != 'game_currency_redemption' &&
            type != 'weekly_team_reward') {
          await _checkTeamEligibility(cleanUid, newCoins);
        }
      });
    } catch (e) {
      debugPrint('CoinWalletService updateCoins error: $e');
    }
  }

  /// Synchronously updates the active user's in-memory wallet notifiers and local cache
  /// after a verified backend balance change (e.g. Personal Wallet -> Team Wallet transfer).
  static void applyLocalWalletSnapshot(CoinWallet updatedWallet) {
    final cleanUid = updatedWallet.userId.trim();
    _instance._currentWallet = updatedWallet;
    WalletRepository.instance.publishLiveBalance(
      updatedWallet.coins,
      userId: cleanUid,
      wallet: updatedWallet,
    );
    _instance.notifyListeners();
    _instance._saveToLocal(updatedWallet);
    try {
      CoinRewardService().coinsNotifier.value = updatedWallet.coins;
    } catch (_) {}
  }

  static Future<int> recalculateCoins(String userId) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return WalletRepository.instance.currentGCoins;
    try {
      final wallet = await WalletRepository.instance.fetchOrSyncWalletFromSupabase(cleanUid);
      _instance._currentWallet = wallet;
      _instance._saveToLocal(wallet);
      _instance.notifyListeners();
      try {
        CoinRewardService().coinsNotifier.value = wallet.coins;
      } catch (_) {}
      _checkTeamEligibility(cleanUid, wallet.coins);
      return wallet.coins;
    } catch (e) {
      debugPrint('CoinWalletService recalculateCoins error: $e');
      return WalletRepository.instance.currentGCoins;
    }
  }

  Future<CoinWallet> getOrCreateWallet(String userId) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) {
      return const CoinWallet(userId: 'guest', coins: 0);
    }

    final local = await _loadFromLocal(cleanUid);
    if (local != null && _currentWallet == null) {
      _currentWallet = local;
      if (WalletRepository.instance.currentGCoins <= 0 && local.coins > 0) {
        WalletRepository.instance.publishLiveBalance(
          local.coins,
          userId: cleanUid,
          wallet: local,
        );
      }
      notifyListeners();
    }

    try {
      final wallet = await WalletRepository.instance.fetchOrSyncWalletFromSupabase(cleanUid);
      _currentWallet = wallet;
      notifyListeners();
      _saveToLocal(wallet);
      _listenToWalletChanges(cleanUid);
      return wallet;
    } catch (e) {
      debugPrint('CoinWalletService getOrCreateWallet Supabase error: $e');
      final fallback = _currentWallet ??
          WalletRepository.instance.walletNotifier.value ??
          local ??
          CoinWallet(userId: cleanUid, coins: WalletRepository.instance.currentGCoins);
      _currentWallet = fallback;
      return fallback;
    }
  }

  void _listenToWalletChanges(String userId) {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;
    _walletSub?.cancel();
    final userUuid = SupabaseService.toUuid(cleanUid).toLowerCase();
    final rawLower = cleanUid.toLowerCase();
    try {
      _walletSub = SupabaseService.client
          .from('coin_wallets')
          .stream(primaryKey: ['user_id'])
          .listen((rows) {
        final match = rows.where((r) {
          final rowUid = (r['user_id'] ?? r['id'] ?? '').toString().trim().toLowerCase();
          return rowUid == rawLower || rowUid == userUuid;
        });
        if (match.isNotEmpty) {
          final w = CoinWallet.fromMap(match.first, cleanUid);
          _currentWallet = w;
          WalletRepository.instance.publishLiveBalance(
            w.coins,
            userId: cleanUid,
            wallet: w,
          );
          notifyListeners();
          _saveToLocal(w);
        }
      }, onError: (err) {
        debugPrint('CoinWalletService wallet stream notice: $err');
      });
    } catch (_) {}
  }

  Stream<CoinWallet> walletStream(String userId) {
    final cleanUid = userId.trim();
    final int fallbackCoins = WalletRepository.instance.currentGCoins > 0
        ? WalletRepository.instance.currentGCoins
        : (_currentWallet?.coins ??
            GamerAuthService().currentGamer?.coins ??
            CoinRewardService().coinsNotifier.value);
    final CoinWallet initialFallback =
        WalletRepository.instance.walletNotifier.value ??
            _currentWallet ??
            CoinWallet(
              userId: cleanUid.isEmpty ? 'guest' : cleanUid,
              coins: fallbackCoins > 0 ? fallbackCoins : 0,
            );

    if (cleanUid.isEmpty) {
      return Stream.value(initialFallback).asBroadcastStream();
    }

    late StreamController<CoinWallet> controller;
    StreamSubscription? supaSub;
    VoidCallback? repoListener;

    void emitWallet(CoinWallet w) {
      _currentWallet = w;
      if (!controller.isClosed) {
        controller.add(w);
      }
    }

    controller = StreamController<CoinWallet>.broadcast(
      onListen: () {
        final currentRepoWallet = WalletRepository.instance.walletNotifier.value;
        if (currentRepoWallet != null && currentRepoWallet.coins > 0) {
          emitWallet(currentRepoWallet);
        } else {
          emitWallet(initialFallback);
        }

        // Listen to local shared WalletRepository changes immediately
        repoListener = () {
          final latestW = WalletRepository.instance.walletNotifier.value;
          final latestCoins = WalletRepository.instance.currentGCoins;
          if (latestW != null) {
            emitWallet(latestW.copyWith(coins: latestCoins));
          } else if (_currentWallet != null) {
            emitWallet(_currentWallet!.copyWith(coins: latestCoins));
          } else {
            emitWallet(CoinWallet(userId: cleanUid, coins: latestCoins));
          }
        };
        WalletRepository.instance.gCoinsBalance.addListener(repoListener!);

        // Trigger background authoritative fetch & sync from `public.coin_wallets`
        WalletRepository.instance.refreshForCurrentUser(userId: cleanUid);

        // Also subscribe to Supabase realtime changes on `public.coin_wallets`
        try {
          final userUuid = SupabaseService.toUuid(cleanUid).toLowerCase();
          final rawLower = cleanUid.toLowerCase();
          supaSub = SupabaseService.client
              .from('coin_wallets')
              .stream(primaryKey: ['user_id'])
              .listen((rows) {
            final match = rows.where((r) {
              final rowUid = (r['user_id'] ?? r['id'] ?? '').toString().trim().toLowerCase();
              return rowUid == rawLower || rowUid == userUuid;
            });
            if (match.isNotEmpty) {
              final parsed = CoinWallet.fromMap(match.first, cleanUid);
              WalletRepository.instance.publishLiveBalance(
                parsed.coins,
                userId: cleanUid,
                wallet: parsed,
              );
              emitWallet(parsed);
            }
          }, onError: (_) {});
        } catch (_) {}
      },
      onCancel: () {
        if (repoListener != null) {
          WalletRepository.instance.gCoinsBalance.removeListener(repoListener!);
        }
        supaSub?.cancel();
      },
    );

    return controller.stream;
  }

  Future<DailyCheckInClaimResult> claimDailyStreakBonus(String userId) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) {
      return const DailyCheckInClaimResult(
        success: false,
        dayNumber: 1,
        coinsAwarded: 0,
      );
    }

    final schedule = CoinEarningScheduleService();
    final state = await schedule.getDailyCheckInState(cleanUid);
    if (!state.canClaimToday) {
      return DailyCheckInClaimResult(
        success: false,
        dayNumber: state.todayClaimedDay ?? state.nextClaimDay,
        coinsAwarded: 0,
      );
    }

    await getOrCreateWallet(cleanUid);
    final claimResult = await schedule.recordDailyCheckInClaim(cleanUid);
    if (!claimResult.success || claimResult.coinsAwarded <= 0) {
      return claimResult;
    }

    final int rewardAmount = claimResult.coinsAwarded;
    final int dayNum = claimResult.dayNumber;

    try {
      await updateCoins(
        userId: cleanUid,
        amount: rewardAmount,
        type: 'daily_bonus',
        title: 'Day $dayNum Daily Check-In (+$rewardAmount G-Coins)',
        description:
            'Day $dayNum check-in streak reward (+$rewardAmount G-Coins)',
      );
      try {
        NotificationService().sendCoinRewardNotification(
          targetUserId: cleanUid,
          amount: rewardAmount,
          reason: 'Day $dayNum daily check-in streak bonus',
          type: 'daily_bonus',
        );
      } catch (_) {}
    } catch (e) {
      debugPrint('CoinWalletService claimDailyStreakBonus error: $e');
    }

    return claimResult;
  }

  Future<bool> claimDailyBonus(String userId) async {
    final res = await claimDailyStreakBonus(userId);
    return res.success;
  }

  Future<void> rewardAdCoins(String userId) async {
    const int rewardAmount = CoinEarningScheduleService.coinsPerRewardedAd;
    await getOrCreateWallet(userId);
    try {
      await updateCoins(
        userId: userId,
        amount: rewardAmount,
        type: 'ad_reward',
        title: 'wallet_ad_reward_title'.tr(),
        description: 'wallet_ad_reward_desc'.tr(),
      );
      try {
        NotificationService().sendCoinRewardNotification(
          targetUserId: userId,
          amount: rewardAmount,
          reason: 'wallet_ad_reward_reason'.tr(),
          type: 'ad_reward',
        );
      } catch (_) {}
    } catch (e) {
      debugPrint('CoinWalletService rewardAdCoins error: $e');
    }
  }

  Future<void> rewardReferralCoins(
    String userId, {
    String? inviteeName,
    int amount = 100,
    String? referenceId,
  }) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;
    final name = inviteeName ?? 'wallet_friend'.tr();
    final loggedInUid = (GamerAuthService().currentUid ?? '').trim();
    if (loggedInUid.isEmpty ||
        cleanUid.toLowerCase() == loggedInUid.toLowerCase()) {
      await getOrCreateWallet(cleanUid);
    }
    try {
      await updateCoins(
        userId: cleanUid,
        amount: amount,
        type: 'referral',
        title: 'wallet_referral_bonus_title'.tr(),
        description: 'wallet_referral_bonus_desc'.tr(args: [name]),
        roomId: referenceId,
      );
      try {
        NotificationService().sendCoinRewardNotification(
          targetUserId: cleanUid,
          amount: amount,
          reason: 'wallet_referral_bonus_reason'.tr(args: [name]),
          type: 'referral',
        );
      } catch (_) {}
    } catch (e) {
      debugPrint('CoinWalletService rewardReferralCoins error: $e');
    }
  }

  Future<bool> holdRoomHostCoins({
    required String userId,
    required int prizePoolCoins,
    required String roomId,
    required String roomTitle,
  }) async {
    if (prizePoolCoins <= 0) return true;

    CoinWallet wallet;
    if (_currentWallet != null &&
        (_currentWallet!.userId == userId || userId.isEmpty)) {
      wallet = _currentWallet!;
    } else {
      wallet = await getOrCreateWallet(userId);
    }

    if (wallet.coins < prizePoolCoins) {
      return false;
    }

    final newCoins = (wallet.coins - prizePoolCoins).clamp(0, 9999999);
    final newEscrow = wallet.escrowCoins + prizePoolCoins;
    final now = DateTime.now();

    final updated = wallet.copyWith(
      coins: newCoins,
      escrowCoins: newEscrow,
      updatedAt: now,
    );

    _currentWallet = updated;
    notifyListeners();
    _saveToLocal(updated);

    try {
      await updateCoins(
        userId: userId,
        amount: -prizePoolCoins,
        type: 'room_host_hold',
        inEscrowChange: prizePoolCoins,
        title: 'wallet_host_escrow_title'.tr(),
        description: 'wallet_host_escrow_desc'.tr(args: [roomTitle]),
        roomId: roomId,
      );
      return true;
    } catch (e) {
      debugPrint('CoinWalletService holdRoomHostCoins error: $e');
      return true;
    }
  }

  Future<bool> holdEntryFeeCoins({
    required String userId,
    required int entryFeeCoins,
    required String roomId,
    required String roomTitle,
  }) async {
    if (entryFeeCoins <= 0) return true;

    CoinWallet wallet;
    if (_currentWallet != null &&
        (_currentWallet!.userId == userId || userId.isEmpty)) {
      wallet = _currentWallet!;
    } else {
      wallet = await getOrCreateWallet(userId);
    }

    if (wallet.coins < entryFeeCoins) {
      return false;
    }

    final newCoins = (wallet.coins - entryFeeCoins).clamp(0, 9999999);
    final newEscrow = wallet.escrowCoins + entryFeeCoins;
    final now = DateTime.now();

    final updated = wallet.copyWith(
      coins: newCoins,
      escrowCoins: newEscrow,
      updatedAt: now,
    );

    _currentWallet = updated;
    notifyListeners();
    _saveToLocal(updated);

    try {
      await updateCoins(
        userId: userId,
        amount: -entryFeeCoins,
        type: 'tournament_entry',
        inEscrowChange: entryFeeCoins,
        title: 'wallet_entry_fee_escrow_title'.tr(),
        description: 'wallet_entry_fee_escrow_desc'.tr(args: [roomTitle]),
        roomId: roomId,
      );
      return true;
    } catch (e) {
      debugPrint('CoinWalletService holdEntryFeeCoins error: $e');
      return true;
    }
  }

  Future<void> refundEntryFeeOnLeave({
    required String userId,
    required int entryFeeCoins,
    required String roomId,
    required String roomTitle,
  }) async {
    if (entryFeeCoins <= 0) return;

    final wallet = await getOrCreateWallet(userId);
    final newCoins = wallet.coins + entryFeeCoins;
    final newEscrow = (wallet.escrowCoins - entryFeeCoins).clamp(0, 9999999);
    final now = DateTime.now();

    final updated = wallet.copyWith(
      coins: newCoins,
      escrowCoins: newEscrow,
      updatedAt: now,
    );

    _currentWallet = updated;
    notifyListeners();
    _saveToLocal(updated);

    try {
      await updateCoins(
        userId: userId,
        amount: entryFeeCoins,
        type: 'escrow_refund',
        inEscrowChange: -entryFeeCoins,
        title: 'wallet_entry_fee_refund_title'.tr(),
        description: 'wallet_entry_fee_refund_desc'.tr(args: [roomTitle]),
        roomId: roomId,
      );
    } catch (e) {
      debugPrint('CoinWalletService refundEntryFeeOnLeave error: $e');
    }
  }

  Future<void> awardWinnerPrize({
    required String hostId,
    String? winnerId,
    List<String>? winnerIds,
    required int prizePoolCoins,
    required int totalEntryFees,
    required List<String> joiners,
    required int entryFeeCoinsPerJoiner,
    required String roomId,
    required String roomTitle,
    String? winnerName,
    List<String>? winnerNames,
  }) async {
    final List<String> allWinnerIds = [];
    if (winnerIds != null && winnerIds.isNotEmpty) {
      allWinnerIds.addAll(winnerIds);
    } else if (winnerId != null && winnerId.isNotEmpty) {
      allWinnerIds.add(winnerId);
    }
    if (allWinnerIds.isEmpty) return;

    final totalPrize = prizePoolCoins > 0 ? prizePoolCoins : 500;
    final int winnerCount = allWinnerIds.length;
    final int prizePerWinner = (totalPrize / winnerCount).floor();
    final now = DateTime.now();

    try {
      if (prizePoolCoins > 0 && hostId.isNotEmpty) {
        try {
          await updateCoins(
            userId: hostId,
            amount: 0,
            type: 'escrow_release',
            inEscrowChange: -prizePoolCoins,
            title: 'wallet_escrow_released_title'.tr(),
            description:
                'wallet_escrow_released_desc'.tr(args: [prizePoolCoins.toString(), roomTitle]),
            roomId: roomId,
          );
        } catch (_) {}
      }

      if (entryFeeCoinsPerJoiner > 0) {
        for (final joinerId in joiners) {
          if (joinerId != hostId) {
            try {
              await updateCoins(
                userId: joinerId,
                amount: 0,
                type: 'escrow_cleared',
                inEscrowChange: -entryFeeCoinsPerJoiner,
                description: 'wallet_escrow_cleared_desc'.tr(args: [roomTitle]),
                roomId: roomId,
              );
            } catch (_) {}
          }
        }
      }

      for (int i = 0; i < allWinnerIds.length; i++) {
        final wId = allWinnerIds[i].trim();
        if (wId.isEmpty) continue;

        await updateCoins(
          userId: wId,
          amount: prizePerWinner,
          type: winnerCount > 1 ? 'team_prize' : 'win_prize',
          title: winnerCount > 1
              ? 'wallet_team_victory_prize_title'.tr()
              : 'wallet_tournament_victory_prize_title'.tr(),
          description: winnerCount > 1
              ? 'wallet_team_victory_prize_desc'.tr(args: [roomTitle, prizePerWinner.toString()])
              : 'wallet_tournament_victory_prize_desc'.tr(args: [roomTitle, prizePerWinner.toString()]),
          roomId: roomId,
        );
      }

      if (roomId.isNotEmpty) {
        final combinedWName = (winnerNames != null && winnerNames.isNotEmpty)
            ? winnerNames.join(', ')
            : 'winner_default_label'.tr();
        await SupabaseService.client.from('tournament_rooms').update({
          'status': 'completed',
          'winnerUid': allWinnerIds.join(','),
          'winnerName': combinedWName,
          'isLive': false,
          'updated_at': now.toIso8601String(),
        }).or('id.eq.$roomId,room_id.eq.$roomId');
      }
    } catch (e) {
      debugPrint('CoinWalletService awardWinnerPrize error: $e');
    }
  }

  Future<void> refundRoom({
    required String hostId,
    required int prizePoolCoins,
    required List<String> joiners,
    required int entryFeeCoins,
    required String roomId,
    required String roomTitle,
  }) async {
    try {
      if (prizePoolCoins > 0 && hostId.isNotEmpty) {
        await updateCoins(
          userId: hostId,
          amount: prizePoolCoins,
          type: 'refund',
          inEscrowChange: -prizePoolCoins,
          title: 'wallet_host_refund_title'.tr(),
          description:
              'wallet_host_refund_desc'.tr(args: [roomTitle]),
          roomId: roomId,
        );
      }

      if (entryFeeCoins > 0) {
        for (final jId in joiners) {
          if (jId != hostId) {
            try {
              await updateCoins(
                userId: jId,
                amount: entryFeeCoins,
                type: 'refund',
                inEscrowChange: -entryFeeCoins,
                title: 'wallet_entry_fee_refund_title'.tr(),
                description:
                    'wallet_entry_fee_refund_returned_desc'.tr(args: [roomTitle, entryFeeCoins.toString()]),
                roomId: roomId,
              );
            } catch (_) {}
          }
        }
      }
    } catch (e) {
      debugPrint('CoinWalletService refundRoom error: $e');
    }
  }

  Future<void> penalizeTrustScore(
      String userId, int penaltyPoints, String reason) async {
    try {
      final wallet = await getOrCreateWallet(userId);
      final newTrust = (wallet.trustScore - penaltyPoints).clamp(0, 100);
      await SupabaseService.client.from('coin_wallets').update({
        'trust_score': newTrust,
        'updated_at': DateTime.now().toIso8601String(),
      }).or('user_id.eq.$userId,id.eq.$userId');

      final updated = wallet.copyWith(trustScore: newTrust);
      _currentWallet = updated;
      notifyListeners();
      _saveToLocal(updated);
    } catch (e) {
      debugPrint('CoinWalletService penalizeTrustScore error: $e');
    }
  }

  Future<void> recordTransaction(CoinTransaction tx) async {
    await _recordTransaction(tx);
  }

  Future<void> _recordTransaction(CoinTransaction tx) async {
    try {
      final map = tx.toMap();
      map['created_at'] = DateTime.now().toIso8601String();
      if (map['userId'] != null && map['user_id'] == null) {
        map['user_id'] = map['userId'];
      }
      await SupabaseService.client.from('coin_transactions').insert(map);
      await SupabaseService.client.from('transactions').insert(map);
      _cachedTransactionsTimeByUser.clear();
    } catch (e) {
      debugPrint('CoinWalletService recordTransaction error: $e');
    }
  }

  static const Duration _txCacheTtl = Duration(seconds: 45);
  final Map<String, List<CoinTransaction>> _cachedTransactionsByUser = {};
  final Map<String, DateTime> _cachedTransactionsTimeByUser = {};

  bool _isTxCacheFresh(String key) {
    final ts = _cachedTransactionsTimeByUser[key];
    if (ts == null) return false;
    return DateTime.now().difference(ts) < _txCacheTtl;
  }

  List<CoinTransaction> getCachedTransactions(String userId) {
    if (userId.trim().isEmpty) return const <CoinTransaction>[];
    final key = userId.trim().toLowerCase();
    final uuidKey = SupabaseService.toUuid(userId.trim()).toLowerCase();
    return _cachedTransactionsByUser[key] ??
        _cachedTransactionsByUser[uuidKey] ??
        const <CoinTransaction>[];
  }

  List<CoinTransaction> _parseAndFilterUserTransactions(
    Iterable<dynamic> rows,
    String userId,
  ) {
    final cleanUid = userId.trim().toLowerCase();
    final userUuid = SupabaseService.toUuid(userId.trim()).toLowerCase();

    final filtered = rows
        .whereType<Map>()
        .where((r) {
          final uid = (r['user_id'] ?? r['userId'] ?? '').toString().trim().toLowerCase();
          final toUid = (r['to'] ?? '').toString().trim().toLowerCase();
          final fromUid = (r['from'] ?? '').toString().trim().toLowerCase();
          return uid == cleanUid ||
              uid == userUuid ||
              toUid == cleanUid ||
              toUid == userUuid ||
              fromUid == cleanUid ||
              fromUid == userUuid;
        })
        .map((r) {
          final map = Map<String, dynamic>.from(r);
          if (map['userId'] == null && map['user_id'] != null) {
            map['userId'] = map['user_id'];
          }
          if (map['roomId'] == null && map['room_id'] != null) {
            map['roomId'] = map['room_id'];
          }
          if (map['roomId'] == null && map['reference_id'] != null) {
            map['roomId'] = map['reference_id'];
          }
          return CoinTransaction.fromMap(map);
        })
        .toList();

    filtered.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return filtered;
  }

  Stream<List<CoinTransaction>> transactionsStream(String userId) {
    final trimmedUid = userId.trim();
    if (trimmedUid.isEmpty) {
      return Stream.value(const <CoinTransaction>[]).asBroadcastStream();
    }

    final cacheKey = trimmedUid.toLowerCase();
    final userUuid = SupabaseService.toUuid(trimmedUid);
    final uuidKey = userUuid.toLowerCase();

    late StreamController<List<CoinTransaction>> controller;
    StreamSubscription? realtimeSub;

    void emitSafely(List<CoinTransaction> txs, {required String source}) {
      if (txs.isNotEmpty) {
        _cachedTransactionsByUser[cacheKey] = txs;
        _cachedTransactionsByUser[uuidKey] = txs;
        _cachedTransactionsTimeByUser[cacheKey] = DateTime.now();
        _cachedTransactionsTimeByUser[uuidKey] = DateTime.now();
        if (!controller.isClosed) {
          controller.add(txs);
        }
      } else {
        final previous = _cachedTransactionsByUser[cacheKey] ??
            _cachedTransactionsByUser[uuidKey];
        if (previous != null && previous.isNotEmpty) {
          debugPrint(
            '[CoinWalletService] Guarded against empty emission from $source; keeping ${previous.length} cached transactions for $trimmedUid',
          );
          if (!controller.isClosed) {
            controller.add(previous);
          }
        } else if (!controller.isClosed) {
          controller.add(const <CoinTransaction>[]);
        }
      }
    }

    Future<void> fetchInitialRestSnapshot({bool force = false}) async {
      if (!force &&
          (_isTxCacheFresh(cacheKey) || _isTxCacheFresh(uuidKey)) &&
          getCachedTransactions(trimmedUid).isNotEmpty) {
        return;
      }
      try {
        final dynamic rows = await SupabaseService.client
            .from('coin_transactions')
            .select()
            .or('user_id.eq.$trimmedUid,user_id.eq.$userUuid')
            .order('created_at', ascending: false)
            .limit(500);
        if (rows is List) {
          final parsed = _parseAndFilterUserTransactions(rows, trimmedUid);
          if (parsed.isNotEmpty) {
            emitSafely(parsed, source: 'REST initial query');
          }
        }
      } catch (e) {
        debugPrint('[CoinWalletService] REST coin_transactions fallback notice: $e');
      }
    }

    controller = StreamController<List<CoinTransaction>>.broadcast(
      onListen: () {
        final cached = getCachedTransactions(trimmedUid);
        if (cached.isNotEmpty && !controller.isClosed) {
          controller.add(cached);
        }

        fetchInitialRestSnapshot(force: true);

        try {
          realtimeSub = SupabaseService.client
              .from('coin_transactions')
              .stream(primaryKey: ['id'])
              .eq('user_id', userUuid)
              .limit(100)
              .listen(
            (rows) {
              final incoming = _parseAndFilterUserTransactions(rows, trimmedUid);
              final existing = getCachedTransactions(trimmedUid);
              if (existing.isEmpty) {
                emitSafely(incoming, source: 'Supabase Realtime');
              } else {
                final Map<String, CoinTransaction> mergedMap = {};
                for (final tx in existing) {
                  final key = tx.id.isNotEmpty
                      ? tx.id
                      : '${tx.type}_${tx.amount}_${tx.timestamp.millisecondsSinceEpoch}';
                  mergedMap[key] = tx;
                }
                for (final tx in incoming) {
                  final key = tx.id.isNotEmpty
                      ? tx.id
                      : '${tx.type}_${tx.amount}_${tx.timestamp.millisecondsSinceEpoch}';
                  mergedMap[key] = tx;
                }
                final mergedList = mergedMap.values.toList()
                  ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
                emitSafely(mergedList, source: 'Supabase Realtime merged');
              }
            },
            onError: (err) {
              debugPrint('[CoinWalletService] Realtime coin_transactions error: $err');
              final fallback = getCachedTransactions(trimmedUid);
              if (!controller.isClosed) {
                controller.add(fallback);
              }
            },
          );
        } catch (e) {
          debugPrint('[CoinWalletService] transactionsStream setup error: $e');
          final fallback = getCachedTransactions(trimmedUid);
          if (!controller.isClosed) {
            controller.add(fallback);
          }
        }
      },
      onCancel: () {
        realtimeSub?.cancel();
        realtimeSub = null;
      },
    );

    return controller.stream;
  }

  Future<Map<String, dynamic>> purchaseStoreItem({
    required String userId,
    required String itemId,
    required String itemName,
    required String category,
    required int costCoins,
    Map<String, dynamic>? metadata,
  }) async {
    final userTeams = await TeamService().getUserTeams(userId);
    if (userTeams.isEmpty) {
      return {
        'success': false,
        'error':
            'Team Membership Required: Only players in an active team (up to 4 members) can redeem rewards. Your earned coins remain safely saved in your personal balance and history.',
      };
    }

    final wallet = await getOrCreateWallet(userId);
    if (wallet.coins < costCoins) {
      return {
        'success': false,
        'error':
            'wallet_insufficient_coins_error'.tr(args: [wallet.coins.toString(), costCoins.toString()]),
      };
    }

    final newCoins = (wallet.coins - costCoins).clamp(0, 9999999);
    final now = DateTime.now();
    final updated = wallet.copyWith(
      coins: newCoins,
      updatedAt: now,
    );

    _currentWallet = updated;
    notifyListeners();
    _saveToLocal(updated);

    try {
      await updateCoins(
        userId: userId,
        amount: -costCoins,
        type: 'store_purchase',
        title: 'wallet_store_purchase_title'.tr(args: [itemName]),
        description: 'wallet_store_purchase_desc'.tr(args: [category]),
      );

      final Map<String, dynamic> userPerks = {
        'updated_at': now.toIso8601String(),
      };

      if (category == 'frame') {
        userPerks['active_frame'] = itemId;
        try {
          final uDoc = await SupabaseService.client
              .from('users')
              .select('unlocked_frames')
              .or('id.eq.$userId,uid.eq.$userId')
              .maybeSingle();
          final List<dynamic> current =
              List.from(uDoc?['unlocked_frames'] ?? []);
          if (!current.contains(itemId)) current.add(itemId);
          userPerks['unlocked_frames'] = current;
        } catch (_) {}
      } else if (category == 'badge') {
        userPerks['active_badge'] = itemId;
        try {
          final uDoc = await SupabaseService.client
              .from('users')
              .select('unlocked_badges')
              .or('id.eq.$userId,uid.eq.$userId')
              .maybeSingle();
          final List<dynamic> current =
              List.from(uDoc?['unlocked_badges'] ?? []);
          if (!current.contains(itemId)) current.add(itemId);
          userPerks['unlocked_badges'] = current;
        } catch (_) {}
      } else if (category == 'chat_color') {
        final colorHex = metadata?['colorHex'] ?? '#00FF66';
        userPerks['chat_color'] = colorHex;
        try {
          final uDoc = await SupabaseService.client
              .from('users')
              .select('unlocked_chat_colors')
              .or('id.eq.$userId,uid.eq.$userId')
              .maybeSingle();
          final List<dynamic> current =
              List.from(uDoc?['unlocked_chat_colors'] ?? []);
          if (!current.contains(colorHex)) current.add(colorHex);
          userPerks['unlocked_chat_colors'] = current;
        } catch (_) {}
      } else if (category == 'vip_pass') {
        final days = (metadata?['durationDays'] as num?)?.toInt() ?? 7;
        final expiresAt = now.add(Duration(days: days));
        userPerks['vip_tournament_pass_until'] = expiresAt.toIso8601String();
        userPerks['is_vip_member'] = true;
      } else if (category == 'spotlight') {
        final hours = (metadata?['durationHours'] as num?)?.toInt() ?? 24;
        final expiresAt = now.add(Duration(hours: hours));
        userPerks['leaderboard_spotlight_until'] = expiresAt.toIso8601String();
      } else if (category == 'room_boost') {
        final roomId = metadata?['roomId'] as String? ?? '';
        final hours = (metadata?['durationHours'] as num?)?.toInt() ?? 24;
        if (roomId.isNotEmpty) {
          final until = now.add(Duration(hours: hours)).toIso8601String();
          try {
            await SupabaseService.client.from('rooms').update({
              'boosted_until': until,
            }).eq('id', roomId);
          } catch (_) {}
        }
      }

      await SupabaseService.client
          .from('users')
          .update(userPerks)
          .or('id.eq.$userId,uid.eq.$userId');

      try {
        NotificationService().sendStorePurchaseNotification(
          targetUserId: userId,
          itemName: itemName,
          costCoins: costCoins,
          category: category,
        );
      } catch (_) {}

      return {'success': true};
    } catch (e) {
      debugPrint('CoinWalletService purchaseStoreItem error: $e');
      return {'success': true};
    }
  }

  Future<void> recordTournamentJoinedAndCheckReferral(String userId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final currentPlayed =
          (prefs.getInt('user_tournaments_played_$userId') ?? 0) + 1;
      await prefs.setInt('user_tournaments_played_$userId', currentPlayed);

      await SupabaseService.client.from('users').update({
        'tournaments_played': currentPlayed,
        'updated_at': DateTime.now().toIso8601String(),
      }).or('id.eq.$userId,uid.eq.$userId');
      // Referral bonus crediting is strictly handled server-side by
      // `public.claim_referral_bonus` — never credit referral coins client-side.
    } catch (e) {
      debugPrint('recordTournamentJoinedAndCheckReferral error: $e');
    }
  }

  /// Persist a referral code entered before Google OAuth / signup so it survives
  /// external browser redirects and new-user profile creation.
  static Future<void> savePendingReferralCode(String rawCode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final trimmed = rawCode.trim();
      if (trimmed.isEmpty) {
        await prefs.remove(pendingReferralCodePrefKey);
      } else {
        await prefs.setString(pendingReferralCodePrefKey, trimmed);
      }
    } catch (e) {
      debugPrint('savePendingReferralCode error: $e');
    }
  }

  static Future<String> getPendingReferralCode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getString(pendingReferralCodePrefKey) ?? '').trim();
    } catch (_) {
      return '';
    }
  }

  static Future<void> clearPendingReferralCode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(pendingReferralCodePrefKey);
    } catch (_) {}
  }

  /// Safely resolves a referrer row from `public.users` using a referral code
  /// (`GKXXXXXX`), `@username` / `username`, `referral_code`, `uid`, or UUID `id`
  /// without ever triggering Postgres `22P02` invalid UUID errors.
  Future<Map<String, dynamic>?> resolveReferrerByCode(
    String rawInput, {
    required String excludeUserId,
  }) async {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return null;

    final cleanNoAt = trimmed.replaceFirst(RegExp(r'^@+'), '').trim();
    if (cleanNoAt.isEmpty) return null;

    final cleanUpper = cleanNoAt.toUpperCase();
    final cleanLower = cleanNoAt.toLowerCase();
    final excludeLower = excludeUserId.trim().toLowerCase();
    final excludeUuidLower = excludeLower.isNotEmpty
        ? SupabaseService.toUuid(excludeUserId.trim()).toLowerCase()
        : '';

    bool isSelf(Map<String, dynamic> row) {
      final rId = (row['id'] ?? '').toString().trim().toLowerCase();
      final rUid = (row['uid'] ?? '').toString().trim().toLowerCase();
      if (excludeLower.isEmpty) return false;
      return rId == excludeLower ||
          rUid == excludeLower ||
          (excludeUuidLower.isNotEmpty &&
              (rId == excludeUuidLower || rUid == excludeUuidLower));
    }

    // 1. Direct UUID lookup (only when input is a valid UUID)
    if (_isValidUuid(cleanNoAt)) {
      try {
        final byId = await SupabaseService.client
            .from('users')
            .select('id, uid, username, display_name, coins')
            .eq('id', cleanNoAt)
            .maybeSingle()
            .timeout(const Duration(seconds: 5));
        if (byId != null && !isSelf(byId)) {
          return Map<String, dynamic>.from(byId);
        }
      } catch (_) {}
    }

    // 2. Exact case-insensitive username match
    try {
      final byUsername = await SupabaseService.client
          .from('users')
          .select('id, uid, username, display_name, coins')
          .ilike('username', cleanNoAt)
          .limit(1)
          .maybeSingle()
          .timeout(const Duration(seconds: 5));
      if (byUsername != null && !isSelf(byUsername)) {
        return Map<String, dynamic>.from(byUsername);
      }
    } catch (_) {}

    // 3. Optional `referral_code` column match (if present in DB)
    try {
      final byRefCol = await SupabaseService.client
          .from('users')
          .select('id, uid, username, display_name, coins')
          .ilike('referral_code', cleanUpper)
          .limit(1)
          .maybeSingle()
          .timeout(const Duration(seconds: 4));
      if (byRefCol != null && !isSelf(byRefCol)) {
        return Map<String, dynamic>.from(byRefCol);
      }
    } catch (_) {}

    // 4. Match generated GKXXXXXX referral code (or uid/username fallback) across users
    try {
      final rows = await SupabaseService.query(
        'users',
        select: 'id, uid, username, display_name, coins',
        limit: 5000,
      );
      for (final u in rows) {
        if (isSelf(u)) continue;
        final uId = (u['id'] ?? '').toString().trim();
        final uUid = (u['uid'] ?? '').toString().trim();
        final uUsername = (u['username'] ?? '').toString().trim().toLowerCase();

        final idCode = uId.isNotEmpty ? getReferralCode(uId).toUpperCase() : '';
        final uidCode =
            uUid.isNotEmpty ? getReferralCode(uUid).toUpperCase() : '';

        if ((idCode.isNotEmpty && idCode == cleanUpper) ||
            (uidCode.isNotEmpty && uidCode == cleanUpper) ||
            (uUid.isNotEmpty && uUid.toLowerCase() == cleanLower) ||
            (uUsername.isNotEmpty && uUsername == cleanLower)) {
          return Map<String, dynamic>.from(u);
        }
      }
    } catch (e) {
      debugPrint('resolveReferrerByCode scan error: $e');
    }

    return null;
  }

  Future<bool> _hasReferralTransaction(String userId, String referenceId) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return false;
    final targetUuid =
        _isValidUuid(cleanUid) ? cleanUid : SupabaseService.toUuid(cleanUid);
    try {
      final rows = await SupabaseService.client
          .from('coin_transactions')
          .select('id, reference_id, type')
          .eq('user_id', targetUuid)
          .eq('type', 'referral')
          .limit(50)
          .timeout(const Duration(seconds: 5));
      if (rows is List) {
        for (final r in rows) {
          if (r is! Map) continue;
          final ref = (r['reference_id'] ?? '').toString().trim();
          if (ref.isEmpty || ref == referenceId) {
            // If referenceId matches, definitely already rewarded for this referral.
            if (ref == referenceId) return true;
          }
        }
      }
    } catch (_) {}
    return false;
  }

  Future<void> _recordReferralRow({
    required String referrerId,
    required String referredId,
    required String referrerName,
    required String referredName,
    required String referralCode,
    required int rewardCoins,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    try {
      // Avoid duplicate rows if `referrals` table already has this referred user
      final existing = await SupabaseService.client
          .from('referrals')
          .select('id')
          .eq('referred_id', referredId)
          .limit(1)
          .timeout(const Duration(seconds: 4));
      if (existing is List && existing.isNotEmpty) {
        return;
      }
    } catch (_) {}

    final fullPayload = <String, dynamic>{
      'referrer_id': referrerId,
      'referred_id': referredId,
      'referrer_name': referrerName,
      'referred_name': referredName,
      'referral_code': referralCode,
      'reward_coins': rewardCoins,
      'status': 'completed',
      'created_at': nowIso,
    };

    try {
      await SupabaseService.client
          .from('referrals')
          .insert(fullPayload)
          .timeout(const Duration(seconds: 5));
      return;
    } catch (e) {
      debugPrint('referrals full insert notice: $e');
    }

    // Minimal schema fallback
    try {
      await SupabaseService.client
          .from('referrals')
          .insert({
            'referrer_id': referrerId,
            'referred_id': referredId,
            'referral_code': referralCode,
            'reward_coins': rewardCoins,
            'created_at': nowIso,
          })
          .timeout(const Duration(seconds: 5));
    } catch (e2) {
      debugPrint('referrals minimal insert notice: $e2');
    }
  }

  static const String duplicateDeviceBlockedMessage =
      'Is device par pehle hi referral/account claim ho chuka hai.';

  /// Ensures an active authenticated Supabase session (non-empty JWT access
  /// token) before invoking `authenticated`-only RPCs like `claim_referral_bonus`.
  Future<Session?> _ensureAuthenticatedSession() async {
    final auth = SupabaseService.client.auth;
    Session? session = auth.currentSession;

    if (session == null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final savedRefresh =
            (prefs.getString('supabase_refresh_token') ?? '').trim();
        if (savedRefresh.isNotEmpty) {
          final restored = await auth.setSession(savedRefresh);
          session = restored.session ?? auth.currentSession;
        }
      } catch (e) {
        debugPrint('[ReferralClaim] Session restore attempt failed: $e');
      }
    }

    if (session != null && session.isExpired) {
      try {
        final refreshed = await auth.refreshSession();
        session = refreshed.session ?? auth.currentSession;
      } catch (e) {
        debugPrint('[ReferralClaim] Expired session refresh failed: $e');
      }
    }

    return session;
  }

  /// Calls the server-side `SECURITY DEFINER` RPC `public.claim_referral_bonus`
  /// with `{ p_referrer_code, p_device_hash }` using an authenticated session.
  ///
  /// Never mutates coin balances on the client: all validation, duplicate-device
  /// enforcement (`public.referral_device_claims`), G-Coin crediting, and
  /// `coin_transactions` audit logging happen atomically inside Postgres.
  Future<ReferralClaimResult> claimReferralBonusWithResult({
    required String userId,
    String? explicitCode,
    String? newUserName,
    bool allowClearPendingOnFailure = false,
    bool requireCompletedProfile = false,
  }) async {
    final Session? session = await _ensureAuthenticatedSession();
    final String authUid =
        (session?.user.id ?? SupabaseService.client.auth.currentUser?.id ?? '')
            .trim();
    final String accessToken = (session?.accessToken ?? '').trim();
    final String cleanUid =
        userId.trim().isNotEmpty ? userId.trim() : authUid;

    if (authUid.isEmpty || accessToken.isEmpty) {
      debugPrint(
        '[ReferralClaim] Blocked: missing authenticated Supabase session '
        '(userId=$cleanUid, authUid=$authUid, hasSession=${session != null}, '
        'hasAccessToken=${accessToken.isNotEmpty})',
      );
      return const ReferralClaimResult(
        ok: false,
        status: 'unauthenticated',
        coinsAwarded: 0,
        balanceAfter: null,
        message: 'Authentication required. Please sign in again and retry.',
      );
    }

    final pendingSaved = await getPendingReferralCode();
    final rawCode = (explicitCode != null && explicitCode.trim().isNotEmpty)
        ? explicitCode.trim()
        : pendingSaved;
    if (rawCode.isEmpty) {
      return const ReferralClaimResult(
        ok: false,
        status: 'invalid_referral_code',
        coinsAwarded: 0,
        balanceAfter: null,
        message: 'Please enter a valid referral code.',
      );
    }

    final lockKey = authUid.toLowerCase();
    if (!_inFlightReferralUsers.add(lockKey)) {
      return const ReferralClaimResult(
        ok: false,
        status: 'in_progress',
        coinsAwarded: 0,
        balanceAfter: null,
        message: 'Referral request is already being processed.',
      );
    }

    try {
      // Only defer auto-claim during background auth sync if the user hasn't
      // finished creating a profile yet. Explicit UI submissions always hit
      // `claim_referral_bonus` directly without being blocked by a users/profiles pre-query.
      if (requireCompletedProfile) {
        bool hasProfileRow = false;
        try {
          final pRow = await SupabaseService.client
              .from('profiles')
              .select('id')
              .eq('id', authUid)
              .maybeSingle()
              .timeout(const Duration(seconds: 5));
          if (pRow != null) hasProfileRow = true;
        } catch (e) {
          debugPrint('[ReferralClaim] profiles pre-check notice: $e');
        }
        if (!hasProfileRow) {
          try {
            final uRow = await SupabaseService.client
                .from('users')
                .select('id')
                .eq('id', authUid)
                .maybeSingle()
                .timeout(const Duration(seconds: 5));
            if (uRow != null) hasProfileRow = true;
          } catch (e) {
            debugPrint('[ReferralClaim] users pre-check notice: $e');
          }
        }
        if (!hasProfileRow) {
          if (explicitCode != null && explicitCode.trim().isNotEmpty) {
            await savePendingReferralCode(explicitCode.trim());
          }
          return const ReferralClaimResult(
            ok: false,
            status: 'profile_pending',
            coinsAwarded: 0,
            balanceAfter: null,
            message: 'Complete your Gamer ID setup to apply this referral code.',
          );
        }
      }

      // Compute & strictly validate normalized SHA-256 hex digest (>= 16 chars, ^[a-f0-9_-]+$)
      final String rawDeviceHash =
          await DeviceReferralTokenService.instance.getDeviceHash();
      final String deviceHash =
          DeviceReferralTokenService.ensureSha256Hex(rawDeviceHash);
      if (!DeviceReferralTokenService.isValidRpcDeviceHash(deviceHash)) {
        debugPrint(
          '[ReferralClaim] Invalid p_device_hash generated (len=${deviceHash.length})',
        );
        return const ReferralClaimResult(
          ok: false,
          status: 'invalid_device_hash',
          coinsAwarded: 0,
          balanceAfter: null,
          message: 'Device hash generation failed. Please restart the app and retry.',
        );
      }

      final Map<String, dynamic> rpcParams = <String, dynamic>{
        'p_referrer_code': rawCode,
        'p_device_hash': deviceHash,
      };
      debugPrint(
        '[ReferralClaim] Calling RPC public.claim_referral_bonus '
        '(authUid=$authUid, p_referrer_code=$rawCode, '
        'p_device_hash=${deviceHash.substring(0, 12)}... len=${deviceHash.length})',
      );

      final dynamic rpcRes = await SupabaseService.client
          .rpc(
            'claim_referral_bonus',
            params: rpcParams,
          )
          .timeout(const Duration(seconds: 12));

      debugPrint('[ReferralClaim] Raw RPC response: $rpcRes');

      Map<String, dynamic> payload = <String, dynamic>{};
      if (rpcRes is Map) {
        payload = Map<String, dynamic>.from(rpcRes);
      } else if (rpcRes is String && rpcRes.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rpcRes);
          if (decoded is Map) {
            payload = Map<String, dynamic>.from(decoded);
          }
        } catch (decodeErr) {
          debugPrint('[ReferralClaim] Failed to JSON-decode RPC string: $decodeErr');
        }
      } else if (rpcRes is List && rpcRes.isNotEmpty && rpcRes.first is Map) {
        payload = Map<String, dynamic>.from(rpcRes.first as Map);
      }

      if (payload.isEmpty) {
        debugPrint('[ReferralClaim] Empty/unexpected RPC payload: $rpcRes');
        return ReferralClaimResult(
          ok: false,
          status: 'unexpected_response',
          coinsAwarded: 0,
          balanceAfter: null,
          message: 'Unexpected empty response from claim_referral_bonus RPC.',
          errorDetails: 'raw=$rpcRes',
        );
      }

      final String status =
          (payload['status'] ?? '').toString().trim().toLowerCase();
      final String blockedStatus =
          (payload['blocked_status'] ?? '').toString().trim().toLowerCase();
      final bool ok = payload.containsKey('ok')
          ? payload['ok'] == true
          : (status == 'credited' ||
              status == 'pending' ||
              status == 'completed');
      final int coinsAwarded = (payload['coins_awarded'] is num)
          ? (payload['coins_awarded'] as num).toInt()
          : int.tryParse(payload['coins_awarded']?.toString() ?? '0') ?? 0;
      final int? rpcBalanceAfter = (payload['balance_after'] is num)
          ? (payload['balance_after'] as num).toInt()
          : int.tryParse(payload['balance_after']?.toString() ?? '');
      final String serverMsg = (payload['message'] ?? '').toString().trim();

      debugPrint(
        '[ReferralClaim] Parsed RPC response -> ok=$ok, status=$status, '
        'coins_awarded=$coinsAwarded, balance_after=$rpcBalanceAfter, message=$serverMsg',
      );

      if (status == 'already_claimed_on_device' ||
          status == 'blocked_duplicate_device' ||
          blockedStatus == 'blocked_duplicate_device') {
        await clearPendingReferralCode();
        return ReferralClaimResult(
          ok: false,
          status: status.isNotEmpty ? status : 'already_claimed_on_device',
          coinsAwarded: coinsAwarded,
          balanceAfter: rpcBalanceAfter,
          message: serverMsg.isNotEmpty
              ? serverMsg
              : duplicateDeviceBlockedMessage,
          rawResponse: payload,
        );
      }

      if (ok) {
        final String referrerId =
            (payload['referrer_user_id'] ?? '').toString().trim();
        final prefs = await SharedPreferences.getInstance();
        if (referrerId.isNotEmpty) {
          await prefs.setString('user_referrer_uid_$cleanUid', referrerId);
          await prefs.setString('user_referrer_uid_$authUid', referrerId);
        }
        await prefs.setBool('user_referral_rewarded_$cleanUid', true);
        await prefs.setBool('user_referral_rewarded_$authUid', true);
        await clearPendingReferralCode();

        // Refresh wallet balance read-only from `coin_wallets` / `profiles`
        // (single canonical column — never double-counting `coins` + `g_coins`).
        int? refreshedServerBalance;
        try {
          refreshedServerBalance =
              await WalletRepository.instance.refreshBalanceFromServer(
            userId: authUid,
          );
          final int? finalDisplayBalance = refreshedServerBalance ??
              ((rpcBalanceAfter != null && rpcBalanceAfter >= 0)
                  ? rpcBalanceAfter
                  : null);
          if (finalDisplayBalance != null) {
            if (refreshedServerBalance == null) {
              WalletRepository.instance.publishLiveBalance(
                finalDisplayBalance,
                userId: authUid,
              );
            }
            if (_currentWallet != null) {
              _currentWallet = _currentWallet!.copyWith(
                coins: finalDisplayBalance,
                updatedAt: DateTime.now(),
              );
            } else {
              _currentWallet = WalletRepository.instance.walletNotifier.value ??
                  CoinWallet(userId: authUid, coins: finalDisplayBalance);
            }
            _saveToLocal(_currentWallet!);
            try {
              CoinRewardService().coinsNotifier.value = finalDisplayBalance;
            } catch (_) {}
            notifyListeners();
          }
        } catch (refreshErr, refreshSt) {
          debugPrint(
            '[ReferralClaim] Post-claim wallet refresh error: $refreshErr\n$refreshSt',
          );
        }

        final int? resolvedBalanceAfter =
            (rpcBalanceAfter != null && rpcBalanceAfter > 0)
                ? rpcBalanceAfter
                : refreshedServerBalance;

        return ReferralClaimResult(
          ok: true,
          status: status.isNotEmpty ? status : 'credited',
          coinsAwarded: coinsAwarded,
          balanceAfter: resolvedBalanceAfter,
          message: serverMsg.isNotEmpty
              ? serverMsg
              : (coinsAwarded > 0
                  ? 'Referral linked! +$coinsAwarded G-Coins credited.'
                  : 'Referral code linked successfully!'),
          rawResponse: payload,
        );
      }

      if (allowClearPendingOnFailure &&
          (status == 'already_referred' ||
              status == 'self_referral_blocked' ||
              status == 'invalid_referral_code')) {
        await clearPendingReferralCode();
      }

      return ReferralClaimResult(
        ok: false,
        status: status.isNotEmpty ? status : 'error',
        coinsAwarded: coinsAwarded,
        balanceAfter: rpcBalanceAfter,
        message: serverMsg.isNotEmpty
            ? serverMsg
            : 'Referral claim was rejected by server ($status).',
        rawResponse: payload,
      );
    } on PostgrestException catch (e, st) {
      final String fullErr =
          'PostgrestException(code=${e.code}, message=${e.message}, details=${e.details}, hint=${e.hint})';
      debugPrint('[ReferralClaim] $fullErr\n$st');
      final lower =
          '${e.code ?? ''} ${e.message} ${e.details ?? ''} ${e.hint ?? ''}'
              .toLowerCase();
      if ((e.code ?? '').trim().toUpperCase() == 'PGRST202' ||
          lower.contains('pgrst202') ||
          lower.contains('schema cache') ||
          lower.contains('could not find the function')) {
        return ReferralClaimResult(
          ok: false,
          status: 'rpc_unavailable',
          coinsAwarded: 0,
          balanceAfter: null,
          message: 'Referral bonus is temporarily unavailable.',
          errorDetails: fullErr,
        );
      }
      if (lower.contains('already_claimed_on_device') ||
          lower.contains('blocked_duplicate_device') ||
          lower.contains('referral_device_claims_device_hash')) {
        await clearPendingReferralCode();
        return ReferralClaimResult(
          ok: false,
          status: 'already_claimed_on_device',
          coinsAwarded: 0,
          balanceAfter: null,
          message: duplicateDeviceBlockedMessage,
          errorDetails: fullErr,
        );
      }
      return ReferralClaimResult(
        ok: false,
        status: (e.code != null && e.code!.trim().isNotEmpty)
            ? 'postgrest_${e.code!.trim()}'
            : 'rpc_error',
        coinsAwarded: 0,
        balanceAfter: null,
        message: 'Referral bonus is temporarily unavailable.',
        errorDetails: fullErr,
      );
    } on TimeoutException catch (e, st) {
      debugPrint('[ReferralClaim] TimeoutException calling claim_referral_bonus: $e\n$st');
      return ReferralClaimResult(
        ok: false,
        status: 'timeout',
        coinsAwarded: 0,
        balanceAfter: null,
        message: 'Referral claim request timed out. Please try again later.',
        errorDetails: e.toString(),
      );
    } catch (e, st) {
      debugPrint('[ReferralClaim] Unexpected error calling claim_referral_bonus: $e\n$st');
      return ReferralClaimResult(
        ok: false,
        status: 'rpc_error',
        coinsAwarded: 0,
        balanceAfter: null,
        message: 'Referral bonus is temporarily unavailable.',
        errorDetails: e.toString(),
      );
    } finally {
      _inFlightReferralUsers.remove(lockKey);
    }
  }

  /// Idempotently links & claims a referral bonus via server-side RPC
  /// `public.claim_referral_bonus` (never mutates coin balances client-side).
  Future<bool> applyReferralCodeForUser({
    required String userId,
    String? explicitCode,
    String? newUserName,
    bool allowClearPendingOnFailure = false,
    bool requireCompletedProfile = false,
  }) async {
    final result = await claimReferralBonusWithResult(
      userId: userId,
      explicitCode: explicitCode,
      newUserName: newUserName,
      allowClearPendingOnFailure: allowClearPendingOnFailure,
      requireCompletedProfile: requireCompletedProfile,
    );
    return result.ok;
  }

  Future<bool> registerReferralCode(String userId, String referrerCode) async {
    final trimmed = referrerCode.trim();
    if (trimmed.isEmpty) return false;
    final result = await claimReferralBonusWithResult(
      userId: userId,
      explicitCode: trimmed,
      allowClearPendingOnFailure: false,
      requireCompletedProfile: false,
    );
    return result.ok;
  }

  String getReferralCode(String userId) {
    if (userId.isEmpty) return 'GK1000';
    final clean = userId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toUpperCase();
    if (clean.length <= 6) return 'GK${clean.padRight(6, 'X')}';
    return 'GK${clean.substring(0, 6)}';
  }

  Future<void> _saveToLocal(CoinWallet wallet) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          'cached_wallet_${wallet.userId}', jsonEncode(wallet.toJson()));
    } catch (_) {}
  }

  Future<CoinWallet?> _loadFromLocal(String userId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final str = prefs.getString('cached_wallet_$userId');
      if (str != null && str.isNotEmpty) {
        return CoinWallet.fromMap(jsonDecode(str), userId);
      }
    } catch (_) {}
    return null;
  }

  @override
  void dispose() {
    _walletSub?.cancel();
    super.dispose();
  }
}