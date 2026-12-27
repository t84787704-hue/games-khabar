import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'supabase_service.dart';
import 'team_service.dart';

/// Immutable snapshot of a user's ad-gate progress for a Free tournament.
class TournamentAdGateProgress {
  final String tournamentId;
  final int requiredAds;
  final int adsWatched;
  final String? lastAdNetwork;
  final bool syncedWithServer;

  const TournamentAdGateProgress({
    required this.tournamentId,
    required this.requiredAds,
    required this.adsWatched,
    this.lastAdNetwork,
    this.syncedWithServer = false,
  });

  int get clampedWatched =>
      requiredAds <= 0 ? 0 : adsWatched.clamp(0, requiredAds);

  int get remainingAds =>
      requiredAds <= 0 ? 0 : (requiredAds - clampedWatched).clamp(0, requiredAds);

  bool get isRequired => requiredAds > 0;

  bool get isUnlocked => requiredAds <= 0 || adsWatched >= requiredAds;

  double get progressFraction {
    if (requiredAds <= 0) return 1.0;
    return (clampedWatched / requiredAds).clamp(0.0, 1.0);
  }
}

/// Manages optional per-tournament ad-gate requirements for Free tournaments
/// and tracks verified ad completions server-side (Supabase) with local cache.
class TournamentAdGateService {
  static const int minConfigurableAds = 0;
  static const int maxConfigurableAds = 10;
  static const List<int> adminPresetCounts = <int>[0, 1, 2, 3, 4, 5];

  static final RegExp _rulesAdGateMarkerRegex =
      RegExp(r'\[AD_GATE_ADS:(\d+)\]', caseSensitive: false);

  /// Bumped whenever any ad completion or batch server sync updates progress so
  /// tournament cards, detail screens, and join modals stay synchronized live.
  static final ValueNotifier<int> revisionNotifier = ValueNotifier<int>(0);

  /// In-memory cache keyed by "$userId:$tournamentId" -> adsWatched.
  static final Map<String, int> _watchedCache = <String, int>{};

  static String _cacheKey(String userId, String tournamentId) =>
      '${userId.trim()}:${tournamentId.trim()}';

  static String _prefsKey(String userId, String tournamentId) =>
      'tourn_ad_gate_v1_${userId.trim()}_${tournamentId.trim()}';

  static String _currentUserId() =>
      SupabaseService.client.auth.currentUser?.id.trim() ?? '';

  /// Resolves how many completed rewarded ads are required before joining a
  /// tournament. Paid / Weekly Reward tournaments ALWAYS return `0`.
  static int resolveRequiredAdsToJoin(Map<String, dynamic>? tournament) {
    if (tournament == null) return 0;

    // Ad-gate applies ONLY to Free (Regular / Daily) tournaments.
    if (TeamService.isWeeklyRewardTournament(tournament)) return 0;
    if (TeamService.parseTournamentEntryFeeTotal(tournament) > 0) return 0;

    final dynamic rawColumn = tournament['required_ads_to_join'] ??
        tournament['required_ads'] ??
        tournament['ad_gate_count'];
    if (rawColumn != null) {
      final int? parsed = rawColumn is num
          ? rawColumn.toInt()
          : int.tryParse(rawColumn.toString().trim());
      if (parsed != null) {
        return parsed.clamp(minConfigurableAds, maxConfigurableAds);
      }
    }

    // Fallback to encoded rules marker `[AD_GATE_ADS:N]` when optional DB
    // column has not been migrated yet.
    final String rawRules = (tournament['rules'] ?? '').toString();
    final match = _rulesAdGateMarkerRegex.firstMatch(rawRules);
    if (match != null) {
      final int? parsed = int.tryParse(match.group(1) ?? '');
      if (parsed != null) {
        return parsed.clamp(minConfigurableAds, maxConfigurableAds);
      }
    }

    return 0;
  }

  /// Synchronous snapshot from in-memory cache for smooth card rendering.
  static TournamentAdGateProgress getCachedProgress({
    required String tournamentId,
    required int requiredAds,
  }) {
    final int safeRequired =
        requiredAds.clamp(minConfigurableAds, maxConfigurableAds);
    final String cleanId = tournamentId.trim();
    if (safeRequired <= 0 || cleanId.isEmpty) {
      return TournamentAdGateProgress(
        tournamentId: cleanId,
        requiredAds: 0,
        adsWatched: 0,
      );
    }
    final String uid = _currentUserId();
    final int watched =
        uid.isEmpty ? 0 : (_watchedCache[_cacheKey(uid, cleanId)] ?? 0);
    return TournamentAdGateProgress(
      tournamentId: cleanId,
      requiredAds: safeRequired,
      adsWatched: watched,
    );
  }

  static bool _isMissingTableOrFunctionError(Object error) {
    final lower = error.toString().toLowerCase();
    return lower.contains('42p01') ||
        lower.contains('pgrst205') ||
        lower.contains('pgrst202') ||
        lower.contains('does not exist') ||
        lower.contains('schema cache') ||
        lower.contains('could not find the table') ||
        lower.contains('could not find the function');
  }

  static Future<int> _readLocalWatched(String uid, String tournamentId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final int stored = prefs.getInt(_prefsKey(uid, tournamentId)) ?? 0;
      return stored < 0 ? 0 : stored;
    } catch (_) {
      return 0;
    }
  }

  static Future<void> _writeLocalWatched(
    String uid,
    String tournamentId,
    int count,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_prefsKey(uid, tournamentId), count < 0 ? 0 : count);
    } catch (_) {}
  }

  /// Fetches the authoritative ad-gate progress for the current user and a
  /// single tournament (primary: `tournament_ad_gate_progress`, fallback:
  /// `coin_transactions` audit rows, merged with local app-side persistence).
  static Future<TournamentAdGateProgress> fetchUserProgress({
    required String tournamentId,
    required int requiredAds,
    bool forceRefresh = false,
  }) async {
    final String cleanId = tournamentId.trim();
    final int safeRequired =
        requiredAds.clamp(minConfigurableAds, maxConfigurableAds);
    if (safeRequired <= 0 || cleanId.isEmpty) {
      return TournamentAdGateProgress(
        tournamentId: cleanId,
        requiredAds: 0,
        adsWatched: 0,
        syncedWithServer: true,
      );
    }

    final String uid = _currentUserId();
    if (uid.isEmpty) {
      return TournamentAdGateProgress(
        tournamentId: cleanId,
        requiredAds: safeRequired,
        adsWatched: 0,
      );
    }

    final String key = _cacheKey(uid, cleanId);
    final int localWatched = await _readLocalWatched(uid, cleanId);
    int bestCount = localWatched;
    if (_watchedCache.containsKey(key) && _watchedCache[key]! > bestCount) {
      bestCount = _watchedCache[key]!;
    }

    if (!forceRefresh && bestCount >= safeRequired) {
      _watchedCache[key] = bestCount;
      return TournamentAdGateProgress(
        tournamentId: cleanId,
        requiredAds: safeRequired,
        adsWatched: bestCount,
        syncedWithServer: true,
      );
    }

    bool synced = false;
    String? lastNetwork;

    try {
      final row = await SupabaseService.client
          .from('tournament_ad_gate_progress')
          .select('ads_watched, last_ad_network')
          .eq('tournament_id', cleanId)
          .eq('user_id', uid)
          .maybeSingle();
      synced = true;
      if (row != null) {
        final int serverCount =
            int.tryParse((row['ads_watched'] ?? '0').toString()) ?? 0;
        lastNetwork = row['last_ad_network']?.toString();
        if (serverCount > bestCount) {
          bestCount = serverCount;
        }
      }
    } catch (e) {
      if (_isMissingTableOrFunctionError(e)) {
        // Fallback: count server-side ad-gate completion logs stored in coin_transactions
        try {
          final rows = await SupabaseService.client
              .from('coin_transactions')
              .select('id')
              .eq('user_id', uid)
              .eq('type', 'tournament_ad_gate')
              .eq('room_id', cleanId);
          synced = true;
          final int serverCount = (rows as List).length;
          if (serverCount > bestCount) {
            bestCount = serverCount;
          }
        } catch (_) {}
      }
    }

    final int prevCached = _watchedCache[key] ?? -1;
    _watchedCache[key] = bestCount;
    if (bestCount > localWatched) {
      await _writeLocalWatched(uid, cleanId, bestCount);
    }
    if (prevCached != bestCount) {
      revisionNotifier.value++;
    }

    return TournamentAdGateProgress(
      tournamentId: cleanId,
      requiredAds: safeRequired,
      adsWatched: bestCount,
      lastAdNetwork: lastNetwork,
      syncedWithServer: synced,
    );
  }

  /// Efficiently preloads ad-gate progress for all ad-gated tournaments in a
  /// list so tournament cards show accurate live `X / N` progress immediately.
  static Future<void> fetchBatchProgressForTournaments(
    List<Map<String, dynamic>> tournaments,
  ) async {
    final String uid = _currentUserId();
    if (uid.isEmpty || tournaments.isEmpty) return;

    final Map<String, int> gatedIds = <String, int>{};
    for (final t in tournaments) {
      final int req = resolveRequiredAdsToJoin(t);
      final String id = (t['id'] ?? '').toString().trim();
      if (req > 0 && id.isNotEmpty) {
        gatedIds[id] = req;
      }
    }
    if (gatedIds.isEmpty) return;

    bool changed = false;

    // 1. Hydrate local backup first for immediate display
    for (final id in gatedIds.keys) {
      final localVal = await _readLocalWatched(uid, id);
      final key = _cacheKey(uid, id);
      final cur = _watchedCache[key] ?? 0;
      if (localVal > cur) {
        _watchedCache[key] = localVal;
        changed = true;
      }
    }

    // 2. Fetch authoritative server counts in one parameterized query
    final List<String> idList = gatedIds.keys.toList();
    try {
      final rows = await SupabaseService.client
          .from('tournament_ad_gate_progress')
          .select('tournament_id, ads_watched')
          .eq('user_id', uid)
          .inFilter('tournament_id', idList);

      for (final raw in (rows as List)) {
        if (raw is! Map) continue;
        final String tid = (raw['tournament_id'] ?? '').toString().trim();
        final int serverCount =
            int.tryParse((raw['ads_watched'] ?? '0').toString()) ?? 0;
        if (tid.isEmpty) continue;
        final key = _cacheKey(uid, tid);
        final cur = _watchedCache[key] ?? 0;
        if (serverCount > cur) {
          _watchedCache[key] = serverCount;
          await _writeLocalWatched(uid, tid, serverCount);
          changed = true;
        }
      }
    } catch (e) {
      if (_isMissingTableOrFunctionError(e)) {
        try {
          final rows = await SupabaseService.client
              .from('coin_transactions')
              .select('room_id')
              .eq('user_id', uid)
              .eq('type', 'tournament_ad_gate')
              .inFilter('room_id', idList);
          final Map<String, int> counts = <String, int>{};
          for (final raw in (rows as List)) {
            if (raw is! Map) continue;
            final String tid = (raw['room_id'] ?? '').toString().trim();
            if (tid.isNotEmpty) {
              counts[tid] = (counts[tid] ?? 0) + 1;
            }
          }
          for (final entry in counts.entries) {
            final key = _cacheKey(uid, entry.key);
            final cur = _watchedCache[key] ?? 0;
            if (entry.value > cur) {
              _watchedCache[key] = entry.value;
              await _writeLocalWatched(uid, entry.key, entry.value);
              changed = true;
            }
          }
        } catch (_) {}
      }
    }

    if (changed) {
      revisionNotifier.value++;
    }
  }

  /// Records ONE verified rewarded ad completion for [tournamentId] server-side
  /// and in local cache. Call this ONLY from a verified `onRewardEarned`
  /// callback (`requireRewardEarned: true`).
  static Future<TournamentAdGateProgress> recordCompletedAd({
    required String tournamentId,
    required int requiredAds,
    String? adNetwork,
  }) async {
    final String cleanId = tournamentId.trim();
    final int safeRequired =
        requiredAds.clamp(minConfigurableAds, maxConfigurableAds);
    final String uid = _currentUserId();
    if (uid.isEmpty) {
      throw StateError('Please sign in before watching tournament unlock ads.');
    }
    if (cleanId.isEmpty || safeRequired <= 0) {
      return TournamentAdGateProgress(
        tournamentId: cleanId,
        requiredAds: 0,
        adsWatched: 0,
        syncedWithServer: true,
      );
    }

    final String key = _cacheKey(uid, cleanId);
    final int localBefore = await _readLocalWatched(uid, cleanId);
    final int memBefore = _watchedCache[key] ?? 0;
    int nextCount = (memBefore > localBefore ? memBefore : localBefore) + 1;
    if (nextCount > safeRequired) {
      nextCount = safeRequired;
    }

    final String cleanNetwork = (adNetwork ?? '').trim();
    bool synced = false;

    // 1. Primary server write: atomic RPC -> table upsert
    try {
      final rpcRes = await SupabaseService.client.rpc(
        'record_tournament_ad_gate_completion',
        params: {
          'p_tournament_id': cleanId,
          'p_required_ads': safeRequired,
          'p_ad_network': cleanNetwork.isEmpty ? null : cleanNetwork,
        },
      );
      synced = true;
      if (rpcRes is List && rpcRes.isNotEmpty && rpcRes.first is Map) {
        final int rpcWatched =
            int.tryParse((rpcRes.first['ads_watched'] ?? '').toString()) ??
                nextCount;
        if (rpcWatched > nextCount) nextCount = rpcWatched;
      } else if (rpcRes is Map) {
        final int rpcWatched =
            int.tryParse((rpcRes['ads_watched'] ?? '').toString()) ?? nextCount;
        if (rpcWatched > nextCount) nextCount = rpcWatched;
      }
    } catch (rpcErr) {
      try {
        await SupabaseService.client.from('tournament_ad_gate_progress').upsert(
          {
            'tournament_id': cleanId,
            'user_id': uid,
            'ads_watched': nextCount,
            'required_ads': safeRequired,
            if (cleanNetwork.isNotEmpty) 'last_ad_network': cleanNetwork,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          },
          onConflict: 'tournament_id,user_id',
        );
        synced = true;
      } catch (upsertErr) {
        if (_isMissingTableOrFunctionError(upsertErr) ||
            _isMissingTableOrFunctionError(rpcErr)) {
          // Graceful server-side fallback into coin_transactions (0-coin log)
          try {
            await SupabaseService.client.from('coin_transactions').insert({
              'user_id': uid,
              'amount': 0,
              'type': 'tournament_ad_gate',
              'room_id': cleanId,
              'description':
                  'Tournament Ad-Gate ($nextCount/$safeRequired)${cleanNetwork.isNotEmpty ? ' • $cleanNetwork' : ''}',
            });
            synced = true;
          } catch (_) {}
        }
      }
    }

    _watchedCache[key] = nextCount;
    await _writeLocalWatched(uid, cleanId, nextCount);
    revisionNotifier.value++;

    return TournamentAdGateProgress(
      tournamentId: cleanId,
      requiredAds: safeRequired,
      adsWatched: nextCount,
      lastAdNetwork: cleanNetwork.isEmpty ? null : cleanNetwork,
      syncedWithServer: synced,
    );
  }
}
