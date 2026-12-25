// ===============================================================================
// TOURNAMENTS SCREEN — Tournament Feed & Match Status Management
// File: lib/screens/tournaments_screen.dart
// ===============================================================================

import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/coin_wallet_service.dart';
import '../services/network_resilience_service.dart';
import '../services/team_service.dart';
import '../services/theme_service.dart';
import '../services/tournament_host_service.dart';
import '../utils/local_time_utils.dart';
import '../widgets/native_ad_widget.dart';
import '../widgets/tournament_create_edit_sheet.dart';
import '../widgets/tournament_host_badge.dart';
import 'tournament_detail_screen.dart';

class TournamentsScreen extends StatefulWidget {
  final String? gameName;

  const TournamentsScreen({super.key, this.gameName});

  @override
  State<TournamentsScreen> createState() => _TournamentsScreenState();
}

class _TournamentsScreenState extends State<TournamentsScreen> {
  final SupabaseClient _supabase = Supabase.instance.client;

  // Pagination & Short TTL Cache to minimize mobile data usage
  static const int _pageSize = 20;
  static const Duration _cacheTtl = Duration(seconds: 45);
  static final Map<String, List<Map<String, dynamic>>> _cachedTournamentsByKey = {};
  static final Map<String, DateTime> _lastFetchByKey = {};
  static Set<String> _cachedRegisteredIds = {};
  static Set<String> _cachedLeaderRegisteredIds = {};
  static String? _cachedMyTeamId;
  static String? _cachedRegUserId;

  final ScrollController _scrollController = ScrollController();

  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _hasMore = true;
  int _rawDbOffset = 0;
  String? _registeringTournamentId;

  List<Map<String, dynamic>> _tournaments = [];

  final Set<String> _registeredTournamentIds = {};
  final Set<String> _leaderRegisteredTournamentIds = {};
  final Set<String> _proofSubmittedTournamentIds = {};
  final Map<String, HostProfileInfo> _hostInfoByUserId = {};
  String _currentUserRole = TournamentHostService.roleUser;
  String? _myTeamId;
  Timer? _countdownRefreshTimer;

  String get _cacheKey =>
      widget.gameName != null && widget.gameName!.trim().isNotEmpty
          ? _normalizeGameKey(widget.gameName!)
          : '__all_games__';

  String _getFormatSlotMeaning(String format) {
    if (TeamService.isDuel1v1Format(format)) {
      return '1 Slot = 1 Player (1v1 Duel)';
    }
    final lower = format.trim().toLowerCase();
    if (lower.contains('solo')) {
      return '1 Slot = 1 Player';
    } else if (lower.contains('duo')) {
      return '1 Slot = 1 Team (2 players)';
    } else if (lower.contains('squad')) {
      return '1 Slot = 1 Team (4 players)';
    } else if (lower.contains('single')) {
      return '1 Slot = 1 Team/Entry in a single match room';
    }
    return '1 Slot = 1 Team';
  }

  String _getMaxSlotsHelperText(String format, int maxSlots) {
    if (TeamService.isDuel1v1Format(format)) {
      return '2 Competitors • 1v1 (1 Player/Slot)';
    }
    final slots = maxSlots > 0 ? maxSlots : 0;
    final lower = format.trim().toLowerCase();
    if (lower.contains('solo')) {
      final label = slots == 1 ? 'Player' : 'Players';
      return '$slots $label • up to $slots ${label.toLowerCase()}';
    } else if (lower.contains('duo')) {
      final label = slots == 1 ? 'Team' : 'Teams';
      final totalPlayers = slots * 2;
      return '$slots $label • up to $totalPlayers players';
    } else if (lower.contains('squad')) {
      final label = slots == 1 ? 'Team' : 'Teams';
      final totalPlayers = slots * 4;
      return '$slots $label • up to $totalPlayers players';
    } else if (lower.contains('single')) {
      final label = slots == 1 ? 'Team/Entry' : 'Teams/Entries';
      return '$slots $label in 1 custom room';
    }
    final label = slots == 1 ? 'Team' : 'Teams';
    return '$slots $label';
  }

  int _parseEntryFeeCoins(dynamic rawFee) {
    if (rawFee == null) return 0;
    if (rawFee is num) return rawFee.toInt() > 0 ? rawFee.toInt() : 0;
    final str = rawFee.toString().trim().toLowerCase();
    if (str.isEmpty ||
        str == 'free' ||
        str == 'free entry' ||
        str == 'free coins' ||
        str == '0' ||
        str == '0 coins' ||
        str == '0 g-coins') {
      return 0;
    }
    final digits = RegExp(r'\d+').firstMatch(str)?.group(0);
    return digits != null ? (int.tryParse(digits) ?? 0) : 0;
  }

  String _formatEntryFeeBadge(dynamic rawFee) {
    final coins = _parseEntryFeeCoins(rawFee);
    if (coins <= 0) {
      return 'Entry: Free (0 G-Coins)';
    }
    return 'Entry: ${NumberFormat('#,###').format(coins)} G-Coins';
  }

  String _formatPrizePoolBadge(Map<String, dynamic> item) {
    return TeamService.getTournamentRewardDisplayLabel(item, compact: true);
  }

  DateTime? _parseMatchTimeUtc(dynamic rawMatchTime) {
    final str = rawMatchTime?.toString().trim();
    if (str == null || str.isEmpty) return null;
    return DateTime.tryParse(str)?.toUtc();
  }

  bool _isWithin15MinEntryLock(Map<String, dynamic> item) {
    final matchTimeUtc = _parseMatchTimeUtc(item['match_time']);
    if (matchTimeUtc == null) return false;
    // Entry lock 2-3 minutes before custom room start
    final lockCutoffUtc = matchTimeUtc.subtract(const Duration(minutes: 3));
    final nowUtc = DateTime.now().toUtc();
    return nowUtc.isAfter(lockCutoffUtc) ||
        nowUtc.isAtSameMomentAs(lockCutoffUtc);
  }

  static final Map<String, String> _persistedStatusByTournamentId = {};
  static bool _hasTeamsCaptainIdColumn = true;

  Future<void> _evaluateEntryLockAndMinTeamsRule(
      List<Map<String, dynamic>> tournaments) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final item in tournaments) {
        final tId = item['id']?.toString() ?? '';
        if (tId.isEmpty) continue;
        final status =
            (item['status'] ?? 'upcoming').toString().trim().toLowerCase();
        if (status == 'completed') continue;

        final matchTimeUtc = _parseMatchTimeUtc(item['match_time']);
        final isEntryClosed = _isWithin15MinEntryLock(item);
        final currentTeams = int.tryParse(
              item['current_teams']?.toString() ??
                  item['joined_teams_count']?.toString() ??
                  '0',
            ) ??
            0;
        final roomId = (item['room_id'] ?? '').toString().trim();

        if (!isEntryClosed || currentTeams >= 2 || roomId.isNotEmpty) {
          // Restore any tournament erroneously marked 'cancelled' before 3m entry lock or when >=2 teams / room is active
          if (status == 'cancelled' && matchTimeUtc != null) {
            final nowUtc = DateTime.now().toUtc();
            final restoredStatus =
                nowUtc.isAfter(matchTimeUtc) ? 'live' : 'upcoming';
            item['status'] = restoredStatus;
            if (_persistedStatusByTournamentId[tId] != restoredStatus) {
              _persistedStatusByTournamentId[tId] = restoredStatus;
              try {
                await _supabase
                    .from('tournaments')
                    .update({'status': restoredStatus}).eq('id', tId);
              } catch (_) {}
            }
          }
          continue;
        }

        if (currentTeams < 2 && roomId.isEmpty) {
          if (status != 'cancelled') {
            item['status'] = 'cancelled';
            if (_persistedStatusByTournamentId[tId] != 'cancelled') {
              _persistedStatusByTournamentId[tId] = 'cancelled';
              try {
                await _supabase
                    .from('tournaments')
                    .update({'status': 'cancelled'}).eq('id', tId);
              } catch (_) {}
            }
          }

          final isWeeklyReward = TeamService.isWeeklyRewardTournament(item);
          final entryFeeCoins = TeamService.parseTournamentEntryFeeTotal(item);
          final entryFeePerPlayer =
              TeamService.parseTournamentEntryFeePerPlayer(item);
          if (isWeeklyReward && entryFeeCoins > 0 && currentTeams > 0) {
            final checkedKey = 'checked_refund_tourn_$tId';
            if (_persistedStatusByTournamentId[checkedKey] == 'done') continue;
            _persistedStatusByTournamentId[checkedKey] = 'done';
            try {
              final regs = await _supabase
                  .from('tournament_registrations')
                  .select('team_id, leader_id, user_id')
                  .eq('tournament_id', tId);
              if (regs is Iterable) {
                for (final r in regs) {
                  if (r is Map) {
                    final regTeamId = (r['team_id'] ?? '').toString().trim();
                    final regUid = (r['leader_id'] ?? r['user_id'] ?? '')
                        .toString()
                        .trim();
                    final List<String> membersToRefund = regTeamId.isNotEmpty
                        ? await TeamService().resolveSquadMemberIds(regTeamId)
                        : (regUid.isNotEmpty ? [regUid] : const []);
                    final int refundEach = entryFeePerPlayer > 0
                        ? entryFeePerPlayer
                        : TeamService.weeklyRewardEntryFeePerPlayer;
                    for (final memberUid in membersToRefund) {
                      final cleanUid = memberUid.trim();
                      if (cleanUid.isEmpty) continue;
                      final refundKey =
                          'refunded_cancelled_tournament_${tId}_$cleanUid';
                      if (prefs.getBool(refundKey) == true) continue;

                      await prefs.setBool(refundKey, true);
                      await CoinWalletService.updateCoins(
                        userId: cleanUid,
                        amount: refundEach,
                        type: 'refund',
                        title: 'Weekly Tournament Cancelled Refund',
                        description:
                            'Auto-refunded $refundEach G-Coins: fewer than 2 squads joined "${item['title'] ?? 'Weekly Reward Tournament'}" before entry lock (3m rule).',
                        roomId: tId,
                      );
                    }
                  }
                }
              }
            } catch (e) {
              debugPrint('Auto-refund check error for $tId: $e');
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Entry lock rule evaluation error: $e');
    }
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    NetworkResilienceService.instance.retryAllNotifier.addListener(_onGlobalRetry);
    TournamentHostService.instance.currentUserRoleNotifier
        .addListener(_onHostRoleChanged);
    _refreshCurrentUserRole();
    _initLoad();
    _countdownRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && _tournaments.isNotEmpty) {
        _evaluateEntryLockAndMinTeamsRule(_tournaments);
        setState(() {});
      }
    });
  }

  void _onHostRoleChanged() {
    final nextRole = TournamentHostService.instance.currentUserRole;
    if (mounted && nextRole != _currentUserRole) {
      setState(() => _currentUserRole = nextRole);
    }
  }

  Future<void> _refreshCurrentUserRole() async {
    final role = await TournamentHostService.instance
        .fetchCurrentUserRole(forceRefresh: true);
    if (mounted && role != _currentUserRole) {
      setState(() => _currentUserRole = role);
    }
  }

  void _onGlobalRetry() {
    if (mounted) _fetchTournaments(forceRefresh: true);
  }

  @override
  void dispose() {
    TournamentHostService.instance.currentUserRoleNotifier
        .removeListener(_onHostRoleChanged);
    NetworkResilienceService.instance.retryAllNotifier.removeListener(_onGlobalRetry);
    _countdownRefreshTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_isLoading || _isLoadingMore || !_hasMore) return;
    final maxScroll = _scrollController.position.maxScrollExtent;
    final currentScroll = _scrollController.position.pixels;
    if (currentScroll >= maxScroll - 240) {
      _loadMoreTournaments();
    }
  }

  Future<void> _loadCachedTournamentsFromDisk() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final uid = _supabase.auth.currentUser?.id ?? '';
      if (uid.isNotEmpty) {
        final savedTeamId = prefs.getString('cached_my_team_id_v1_$uid');
        if (savedTeamId != null && savedTeamId.isNotEmpty && _myTeamId == null) {
          _myTeamId = savedTeamId;
          _cachedMyTeamId = savedTeamId;
        }
        final savedRegs = prefs.getStringList('cached_reg_tournaments_v1_$uid');
        if (savedRegs != null && savedRegs.isNotEmpty && _registeredTournamentIds.isEmpty) {
          _registeredTournamentIds.addAll(savedRegs);
          _cachedRegisteredIds = Set<String>.from(_registeredTournamentIds);
        }
        final savedLeaderRegs =
            prefs.getStringList('cached_leader_reg_tournaments_v1_$uid');
        if (savedLeaderRegs != null &&
            savedLeaderRegs.isNotEmpty &&
            _leaderRegisteredTournamentIds.isEmpty) {
          _leaderRegisteredTournamentIds.addAll(savedLeaderRegs);
          _cachedLeaderRegisteredIds =
              Set<String>.from(_leaderRegisteredTournamentIds);
        }
      }
      for (final legacyKey in [
        'cached_tournaments_v1_$_cacheKey',
        'cached_tournaments_v2_$_cacheKey',
      ]) {
        if (prefs.containsKey(legacyKey)) {
          await prefs.remove(legacyKey);
        }
      }
      final raw = prefs.getString('cached_tournaments_v3_$_cacheKey');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List && decoded.isNotEmpty) {
          final parsed = decoded
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          if (parsed.isNotEmpty && mounted && _tournaments.isEmpty) {
            setState(() {
              _tournaments = parsed;
              _isLoading = false;
            });
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _saveCachedTournamentsToDisk(List<Map<String, dynamic>> list) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('cached_tournaments_v3_$_cacheKey', jsonEncode(list));
      final uid = _supabase.auth.currentUser?.id ?? '';
      if (uid.isNotEmpty) {
        if (_myTeamId != null && _myTeamId!.isNotEmpty) {
          await prefs.setString('cached_my_team_id_v1_$uid', _myTeamId!);
        }
        await prefs.setStringList(
          'cached_reg_tournaments_v1_$uid',
          _registeredTournamentIds.toList(),
        );
        await prefs.setStringList(
          'cached_leader_reg_tournaments_v1_$uid',
          _leaderRegisteredTournamentIds.toList(),
        );
      }
    } catch (_) {}
  }

  Future<void> _initLoad() async {
    final key = _cacheKey;
    final lastFetch = _lastFetchByKey[key];
    final cached = _cachedTournamentsByKey[key];
    final currentUid = _supabase.auth.currentUser?.id;
    final bool accountChanged = currentUid != _cachedRegUserId;
    // Never leak another account's registration cache (which could falsely show View Details >)
    if (accountChanged) {
      _cachedRegUserId = currentUid;
      _cachedRegisteredIds = {};
      _cachedLeaderRegisteredIds = {};
      _cachedMyTeamId = null;
      _registeredTournamentIds.clear();
      _leaderRegisteredTournamentIds.clear();
      _myTeamId = null;
    }
    if (cached != null && cached.isNotEmpty) {
      _myTeamId = _cachedMyTeamId;
      _registeredTournamentIds
        ..clear()
        ..addAll(_cachedRegisteredIds);
      _leaderRegisteredTournamentIds
        ..clear()
        ..addAll(_cachedLeaderRegisteredIds);
      setState(() {
        _tournaments = List<Map<String, dynamic>>.from(cached);
        _isLoading = false;
      });
      if (!accountChanged &&
          lastFetch != null &&
          DateTime.now().difference(lastFetch) < _cacheTtl) {
        return;
      }
    } else {
      await _loadCachedTournamentsFromDisk();
    }
    await _fetchTournaments(forceRefresh: true);
  }

  Future<void> _fetchTournaments({bool forceRefresh = true}) async {
    // Only show blocking spinner when we have no cached data to display yet
    if (mounted) {
      setState(() {
        if (_tournaments.isEmpty) {
          _isLoading = true;
        }
        _hasMore = true;
        _rawDbOffset = 0;
      });
    }
    final user = _supabase.auth.currentUser;
    unawaited(_refreshCurrentUserRole());
    if (forceRefresh) {
      TournamentHostService.instance.clearHostInfoCache();
    }

    try {
      if (user == null) {
        _cachedRegUserId = null;
        _cachedMyTeamId = null;
        _cachedRegisteredIds = {};
        _myTeamId = null;
        _registeredTournamentIds.clear();
      } else {
        if (_cachedRegUserId != user.id) {
          _cachedRegUserId = user.id;
          _cachedMyTeamId = null;
          _cachedRegisteredIds = {};
          _myTeamId = null;
          _registeredTournamentIds.clear();
        }
        try {
          final Set<String> myTeamIds = {};
          String? resolvedTeamId;

          try {
            final leaderTeamsRes = await NetworkResilienceService.instance.runWithRetry(
              () => _supabase
                  .from('teams')
                  .select('id')
                  .eq('leader_id', user.id),
              timeout: const Duration(seconds: 8),
              maxAttempts: 2,
              updateBannerState: false,
            );
            if (leaderTeamsRes is Iterable) {
              for (final row in leaderTeamsRes) {
                if (row is Map) {
                  final tid = (row['id'] ?? '').toString().trim();
                  if (tid.isNotEmpty) {
                    myTeamIds.add(tid);
                    resolvedTeamId ??= tid;
                  }
                }
              }
            }
          } catch (_) {}

          if (_hasTeamsCaptainIdColumn) {
            try {
              final capRes = await _supabase
                  .from('teams')
                  .select('id')
                  .eq('captain_id', user.id)
                  .timeout(const Duration(seconds: 6));
              if (capRes is Iterable) {
                for (final row in capRes) {
                  if (row is Map) {
                    final tid = (row['id'] ?? '').toString().trim();
                    if (tid.isNotEmpty) {
                      myTeamIds.add(tid);
                      resolvedTeamId ??= tid;
                    }
                  }
                }
              }
            } catch (e) {
              final err = e.toString().toLowerCase();
              if (err.contains('42703') ||
                  err.contains('column') ||
                  err.contains('does not exist')) {
                _hasTeamsCaptainIdColumn = false;
              }
            }
          }

          try {
            final memberRes = await _supabase
                .from('team_members')
                .select('team_id')
                .eq('user_id', user.id)
                .timeout(const Duration(seconds: 6));
            if (memberRes is Iterable) {
              for (final row in memberRes) {
                if (row is Map) {
                  final tid = (row['team_id'] ?? '').toString().trim();
                  if (tid.isNotEmpty) {
                    myTeamIds.add(tid);
                    resolvedTeamId ??= tid;
                  }
                }
              }
            }
          } catch (_) {}

          _myTeamId = resolvedTeamId;
          _cachedMyTeamId = _myTeamId;
          _cachedRegUserId = user.id;

          // Build into a temporary set first so a network error never wipes known registrations
          try {
            final nextLeaderRegistered = <String>{};
            final nextRegistered = <String>{};

            final leaderRegs = await NetworkResilienceService.instance.runWithRetry(
              () => _supabase
                  .from('tournament_registrations')
                  .select('tournament_id')
                  .eq('leader_id', user.id),
              timeout: const Duration(seconds: 8),
              maxAttempts: 2,
              updateBannerState: false,
            );
            if (leaderRegs is Iterable) {
              for (final r in leaderRegs) {
                if (r is Map) {
                  final tId = r['tournament_id']?.toString();
                  if (tId != null && tId.isNotEmpty) {
                    nextLeaderRegistered.add(tId);
                    nextRegistered.add(tId);
                  }
                }
              }
            }

            if (myTeamIds.isNotEmpty) {
              final teamRegs = await NetworkResilienceService.instance.runWithRetry(
                () => _supabase
                    .from('tournament_registrations')
                    .select('tournament_id')
                    .inFilter('team_id', myTeamIds.toList()),
                timeout: const Duration(seconds: 8),
                maxAttempts: 2,
                updateBannerState: false,
              );
              if (teamRegs is Iterable) {
                for (final r in teamRegs) {
                  if (r is Map) {
                    final tId = r['tournament_id']?.toString();
                    if (tId != null && tId.isNotEmpty) {
                      nextRegistered.add(tId);
                    }
                  }
                }
              }
            }

            _leaderRegisteredTournamentIds
              ..clear()
              ..addAll(nextLeaderRegistered);
            _cachedLeaderRegisteredIds =
                Set<String>.from(_leaderRegisteredTournamentIds);
            _registeredTournamentIds
              ..clear()
              ..addAll(nextRegistered);
            _cachedRegisteredIds = Set<String>.from(_registeredTournamentIds);
          } catch (e) {
            debugPrint('Registration check error: $e');
          }
        } catch (_) {}
      }

      final res = await NetworkResilienceService.instance.runWithRetry(
        () => _supabase
            .from('tournaments')
            .select()
            .order('created_at', ascending: false)
            .range(0, _pageSize - 1),
        timeout: const Duration(seconds: 10),
        maxAttempts: 3,
      );

      final List rawList = res is Iterable ? res.toList() : [];
      _rawDbOffset = rawList.length;
      if (rawList.length < _pageSize) {
        _hasMore = false;
      }

      final List<Map<String, dynamic>> resolvedTournaments =
          _filterTournamentsForGame(rawList);

      await _evaluateEntryLockAndMinTeamsRule(resolvedTournaments);

      final pageIds = resolvedTournaments
          .map((t) => (t['id'] ?? '').toString().trim())
          .where((id) => id.isNotEmpty)
          .toList();
      final proofUrlById =
          await TeamService.fetchProofUrlsByTournamentIds(pageIds);
      _proofSubmittedTournamentIds.clear();
      for (final item in resolvedTournaments) {
        final id = (item['id'] ?? '').toString().trim();
        final fetchedUrl = (proofUrlById[id] ?? '').trim();
        if (fetchedUrl.isNotEmpty &&
            (item['proof_url'] ?? '').toString().trim().isEmpty) {
          item['proof_url'] = fetchedUrl;
        }
        final bool hasProof = fetchedUrl.isNotEmpty ||
            TeamService.hasTournamentWinProofUploaded(item);
        item['is_proof_submitted'] = hasProof;
        if (hasProof && id.isNotEmpty) {
          _proofSubmittedTournamentIds.add(id);
        }
      }

      final hostIds = resolvedTournaments
          .map((t) => (t['created_by'] ?? '').toString().trim())
          .where((id) => id.isNotEmpty)
          .toSet();
      final fetchedHosts =
          await TournamentHostService.instance.fetchHostInfoByUserIds(
        hostIds,
        forceRefresh: forceRefresh,
      );

      _cachedTournamentsByKey[_cacheKey] =
          List<Map<String, dynamic>>.from(resolvedTournaments);
      _lastFetchByKey[_cacheKey] = DateTime.now();
      unawaited(_saveCachedTournamentsToDisk(resolvedTournaments));

      if (mounted) {
        setState(() {
          _hostInfoByUserId
            ..clear()
            ..addAll(fetchedHosts);
          _tournaments = resolvedTournaments;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error loading tournaments: $e')),
        );
      }
    }
  }

  Future<void> _loadMoreTournaments() async {
    if (_isLoading || _isLoadingMore || !_hasMore) return;
    setState(() => _isLoadingMore = true);

    try {
      final res = await _supabase
          .from('tournaments')
          .select()
          .order('created_at', ascending: false)
          .range(_rawDbOffset, _rawDbOffset + _pageSize - 1);

      final List rawList = res is Iterable ? res.toList() : [];
      _rawDbOffset += rawList.length;
      if (rawList.length < _pageSize) {
        _hasMore = false;
      }

      final nextBatch = _filterTournamentsForGame(rawList);
      await _evaluateEntryLockAndMinTeamsRule(nextBatch);

      final nextIds = nextBatch
          .map((t) => (t['id'] ?? '').toString().trim())
          .where((id) => id.isNotEmpty)
          .toList();
      final nextProofUrlById =
          await TeamService.fetchProofUrlsByTournamentIds(nextIds);
      for (final item in nextBatch) {
        final id = (item['id'] ?? '').toString().trim();
        final fetchedUrl = (nextProofUrlById[id] ?? '').trim();
        if (fetchedUrl.isNotEmpty &&
            (item['proof_url'] ?? '').toString().trim().isEmpty) {
          item['proof_url'] = fetchedUrl;
        }
        final bool hasProof = fetchedUrl.isNotEmpty ||
            TeamService.hasTournamentWinProofUploaded(item);
        item['is_proof_submitted'] = hasProof;
        if (hasProof && id.isNotEmpty) {
          _proofSubmittedTournamentIds.add(id);
        }
      }

      final nextHostIds = nextBatch
          .map((t) => (t['created_by'] ?? '').toString().trim())
          .where((id) => id.isNotEmpty)
          .toSet();
      final fetchedNextHosts =
          await TournamentHostService.instance.fetchHostInfoByUserIds(
        nextHostIds,
      );

      if (mounted) {
        setState(() {
          _hostInfoByUserId.addAll(fetchedNextHosts);
          final existingIds =
              _tournaments.map((t) => t['id']?.toString() ?? '').toSet();
          for (final item in nextBatch) {
            final id = item['id']?.toString() ?? '';
            if (id.isNotEmpty && !existingIds.contains(id)) {
              _tournaments.add(item);
            }
          }
          _cachedTournamentsByKey[_cacheKey] =
              List<Map<String, dynamic>>.from(_tournaments);
          _isLoadingMore = false;
        });
      }
    } catch (e) {
      debugPrint('Error loading more tournaments: $e');
      if (mounted) {
        setState(() => _isLoadingMore = false);
      }
    }
  }

  List<Map<String, dynamic>> _filterTournamentsForGame(List rawList) {
    final List<Map<String, dynamic>> filtered = [];
    for (final item in rawList) {
      if (item is Map) {
        final map = Map<String, dynamic>.from(item);
        if (widget.gameName != null && widget.gameName!.trim().isNotEmpty) {
          final targetKey = _normalizeGameKey(widget.gameName!);
          final rawItemGame =
              (map['game_name'] ?? map['game'] ?? '').toString();
          final itemKey = _normalizeGameKey(rawItemGame);
          if (itemKey != targetKey) {
            continue;
          }
        }
        filtered.add(map);
      }
    }
    return filtered;
  }

  String _normalizeGameKey(String raw) {
    final clean = raw.trim().toLowerCase();
    if (clean.contains('max') &&
        (clean.contains('free') ||
            clean.contains('fire') ||
            clean.contains('ff') ||
            clean.contains('garena'))) {
      return 'free_fire_max';
    }
    if (!clean.contains('max') &&
        (clean.contains('free fire') ||
            clean.contains('freefire') ||
            clean == 'ff' ||
            clean.startsWith('ff '))) {
      return 'free_fire';
    }
    if (clean.contains('pubg') ||
        clean.contains('bgmi') ||
        clean.contains('battleground')) {
      return 'pubg_mobile';
    }
    if (clean.contains('call of duty') ||
        clean == 'cod' ||
        clean == 'codm' ||
        clean.startsWith('cod ')) {
      return 'call_of_duty';
    }
    if (clean.contains('clash royale') || clean == 'cr') {
      return 'clash_royale';
    }
    if (clean.contains('clash of clans') || clean == 'coc') {
      return 'clash_of_clans';
    }
    if (clean.contains('candy crush')) {
      return 'candy_crush';
    }
    if (clean.contains('minecraft') || clean == 'mc') {
      return 'minecraft';
    }
    if (clean.contains('efootball') || clean.contains('pes')) {
      return 'efootball';
    }
    if (clean.contains('asphalt')) {
      return 'asphalt_9';
    }
    if (clean.contains('brawl')) {
      return 'brawl_stars';
    }
    if (clean.contains('stumble')) {
      return 'stumble_guys';
    }
    if (clean.contains('ludo')) {
      return 'ludo';
    }
    if (clean.contains('8 ball') || clean.contains('8ball')) {
      return '8_ball_pool';
    }
    return clean;
  }

  Future<void> _registerTeam(Map<String, dynamic> tournament) async {
    final tournamentId = tournament['id']?.toString() ?? '';

    final format = (tournament['game_mode'] ??
            tournament['match_format'] ??
            tournament['format'] ??
            '')
        .toString()
        .toLowerCase();
    final bool isDuel1v1 = TeamService.isDuel1v1Format(format);
    final bool isSinglePlayerSlot =
        TeamService.isSinglePlayerSlotFormat(format);
    final isSoloMatch = isSinglePlayerSlot || format.contains('single');

    final maxTeams = TeamService.resolveMaxSlotsForTournament(
      tournament,
      formatOverride: format,
    );
    final currentTeams = int.tryParse(tournament['current_teams']?.toString() ??
            tournament['joined_teams_count']?.toString() ??
            '0') ??
        0;
    final isFull = currentTeams >= maxTeams;
    final isEntryLocked = _isWithin15MinEntryLock(tournament);
    final rawStatus =
        (tournament['status'] ?? 'upcoming').toString().trim().toLowerCase();
    final bool isProofSubmitted =
        _proofSubmittedTournamentIds.contains(tournamentId) ||
            TeamService.hasTournamentWinProofUploaded(tournament);

    if (isProofSubmitted || rawStatus == 'completed') {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Match completed — proof submitted. New team registrations are closed.',
          ),
          backgroundColor: Color(0xFFFF8A00),
        ),
      );
      return;
    }

    if (isFull) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Slots Full! Registration is locked.'),
          backgroundColor: Color(0xFFFF8A00),
        ),
      );
      return;
    }

    final isWeeklyReward = TeamService.isWeeklyRewardTournament(tournament);
    final entryFeeCoins = TeamService.parseTournamentEntryFeeTotal(tournament);
    final bool isSoloOnlyFormat = isSinglePlayerSlot;
    final effectiveSoloMatch = isWeeklyReward ? isSoloOnlyFormat : isSoloMatch;

    if (isEntryLocked || rawStatus == 'cancelled') {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            currentTeams < 2
                ? (entryFeeCoins > 0
                    ? 'Tournament cancelled (< 2 ${isSinglePlayerSlot ? 'players' : 'teams'} joined 3m before start). Entry fees auto-refunded.'
                    : 'Tournament cancelled (< 2 ${isSinglePlayerSlot ? 'players' : 'teams'} joined 3m before start).')
                : 'Entry Locked! Registrations close 2–3 minutes before custom room start.',
          ),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
      _fetchTournaments(forceRefresh: true);
      return;
    }

    final user = _supabase.auth.currentUser;
    if (user == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please log in first to register!'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (effectiveSoloMatch &&
        _leaderRegisteredTournamentIds.contains(tournamentId)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('You are already registered for this match!'),
          backgroundColor: Color(0xFFFF8A00),
        ),
      );
      return;
    }

    setState(() => _registeringTournamentId = tournamentId);

    // Live Supabase pre-flight guard before any coin deduction or registration insert
    final bool liveProofSubmitted =
        await TeamService.hasAnyProofSubmittedForTournament(
      tournamentId,
      tournament: tournament,
    );
    if (liveProofSubmitted) {
      if (mounted) {
        setState(() {
          _proofSubmittedTournamentIds.add(tournamentId);
          tournament['is_proof_submitted'] = true;
          _registeringTournamentId = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Match completed — proof submitted. New team registrations are closed.',
            ),
            backgroundColor: Color(0xFFFF8A00),
          ),
        );
      }
      return;
    }

    String? selectedTeamId = _myTeamId;
    if (!effectiveSoloMatch) {
      try {
        final matchedTeam = await TeamService().resolveUserTeamForTournament(
          userId: user.id,
          tournament: tournament,
          preferredTeamId: _myTeamId,
        );
        if (matchedTeam != null && matchedTeam.id.trim().isNotEmpty) {
          selectedTeamId = matchedTeam.id.trim();
          _myTeamId = selectedTeamId;
          _cachedMyTeamId = selectedTeamId;
        }
      } catch (e) {
        debugPrint('Team resolve error: $e');
      }

      if (selectedTeamId == null || selectedTeamId.isEmpty) {
        setState(() => _registeringTournamentId = null);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.white),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Aap ki koi Team nahi bani hui! Pehle "Teams" tab mein ja kar team banayein.',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            backgroundColor: Color(0xFFFF8A00),
            duration: Duration(seconds: 6),
          ),
        );
        return;
      }
    }

    List<String> deductedMemberIds = const [];
    Map<String, int> deductedAmounts = const {};
    if (isWeeklyReward && entryFeeCoins > 0) {
      final deductRes =
          await TeamService().validateAndDeductTournamentEntryFees(
        tournament: tournament,
        teamId: effectiveSoloMatch ? '' : (selectedTeamId ?? ''),
        actingUserId: user.id,
      );
      if (deductRes['ok'] != true) {
        if (mounted) {
          setState(() => _registeringTournamentId = null);
          final String errMsg = (deductRes['message'] ??
                  deductRes['error'] ??
                  'Insufficient Team Wallet G-Coins! Your squad\'s Team Wallet needs at least 8,000 G-Coins in total to join.')
              .toString();
          await showDialog(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: ThemeService.card,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Color(0xFFFF4655), width: 1.2),
              ),
              title: const Row(
                children: [
                  Icon(Icons.monetization_on_rounded, color: Color(0xFFFF4655)),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Entry Fee Check Failed',
                      style: TextStyle(
                        color: Color(0xFFFF4655),
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
                      ),
                    ),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Text(
                  errMsg,
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ),
              actions: [
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFF4655),
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
        }
        return;
      }
      deductedMemberIds = List<String>.from(
        deductRes['deductedMemberIds'] ??
            deductRes['deductedUserIds'] ??
            const <String>[],
      );
      if (deductRes['deductedAmounts'] is Map) {
        deductedAmounts = (deductRes['deductedAmounts'] as Map).map(
          (k, v) => MapEntry(k.toString(), (v as num?)?.toInt() ?? 0),
        );
      }
    }

    try {
      final String regTeamId = (selectedTeamId ?? _myTeamId ?? '').trim();
      if (effectiveSoloMatch) {
        await _supabase.from('tournament_registrations').insert({
          'tournament_id': tournamentId,
          'leader_id': user.id,
        });
      } else {
        try {
          await _supabase.from('tournament_registrations').insert({
            'tournament_id': tournamentId,
            'team_id': regTeamId,
            'leader_id': user.id,
          });
        } catch (e) {
          if (e.toString().contains('leader_id')) {
            await _supabase.from('tournament_registrations').insert({
              'tournament_id': tournamentId,
              'team_id': regTeamId,
              'user_id': user.id,
            });
          } else {
            rethrow;
          }
        }
      }

      try {
        await _supabase.rpc('increment_tournament_teams',
            params: {'t_id': tournamentId});
      } catch (_) {
        try {
          final curCount = int.tryParse(
                  tournament['current_teams']?.toString() ??
                      tournament['joined_teams_count']?.toString() ??
                      '0') ??
              0;
          await _supabase.from('tournaments').update({
            'current_teams': curCount + 1,
            'joined_teams_count': curCount + 1,
          }).eq('id', tournamentId);
        } catch (_) {}
      }

      // Defensive guard: team registration must never auto-complete an upcoming tournament without a declared winner/approved proof
      try {
        final preStatus =
            (tournament['status'] ?? 'upcoming').toString().trim().toLowerCase();
        if (preStatus != 'completed') {
          final fresh = await _supabase
              .from('tournaments')
              .select('status, winner_team_id, proof_url')
              .eq('id', tournamentId)
              .maybeSingle();
          if (fresh != null) {
            final postStatus =
                (fresh['status'] ?? '').toString().trim().toLowerCase();
            final postWinner =
                (fresh['winner_team_id'] ?? '').toString().trim();
            final postProof = (fresh['proof_url'] ?? '').toString().trim();
            if (postStatus == 'completed' &&
                postWinner.isEmpty &&
                postProof.isEmpty) {
              await _supabase.from('tournaments').update({
                'status': preStatus.isNotEmpty ? preStatus : 'upcoming',
              }).eq('id', tournamentId);
            }
          }
        }
      } catch (_) {}

      _registeredTournamentIds.add(tournamentId);
      _cachedRegisteredIds.add(tournamentId);
      _leaderRegisteredTournamentIds.add(tournamentId);
      _cachedLeaderRegisteredIds.add(tournamentId);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isWeeklyReward
                ? (effectiveSoloMatch
                    ? 'Registered for Weekly Reward ${isDuel1v1 ? '1vs1 Duel' : 'Match'}! Entry fee deducted from Personal Wallet. 🎉'
                    : 'Squad Registered for Weekly Reward Tournament! 8,000 G-Coins deducted from Team Wallet. 🎉')
                : (isDuel1v1
                    ? 'Registered for 1vs1 Duel! (Free Entry) 🎉'
                    : (effectiveSoloMatch
                        ? 'Registered Successfully! (Free Entry) 🎉'
                        : 'Squad Registered Successfully! (Free Entry) 🎉')),
          ),
          backgroundColor: const Color(0xFF00FF88),
        ),
      );

      _fetchTournaments(forceRefresh: true);
    } catch (e) {
      debugPrint('CRITICAL REGISTRATION ERROR: $e');
      if (deductedAmounts.isNotEmpty || deductedMemberIds.isNotEmpty) {
        await TeamService().refundTournamentEntryFees(
          tournament: tournament,
          memberIds: deductedMemberIds,
          deductedAmounts: deductedAmounts,
          teamId: effectiveSoloMatch ? null : (selectedTeamId ?? _myTeamId),
          reason: 'Auto-refund: registration failed',
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            (deductedAmounts.isNotEmpty || deductedMemberIds.isNotEmpty)
                ? 'Registration failed and 8,000 G-Coins were automatically refunded to Team Wallet: $e'
                : 'Registration Error: $e',
          ),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
    } finally {
      if (mounted) setState(() => _registeringTournamentId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        final bool canCreateTournament =
            TournamentHostService.isHostOrAdminRole(_currentUserRole);
        return Scaffold(
          backgroundColor: ThemeService.bg,
          floatingActionButton: canCreateTournament
              ? FloatingActionButton.extended(
                  onPressed: () async {
                    final saved = await TournamentCreateEditSheet.show(
                      context,
                      initialGame: widget.gameName,
                      enforceOwnership: true,
                    );
                    if (saved && mounted) {
                      await _fetchTournaments(forceRefresh: true);
                    }
                  },
                  backgroundColor: const Color(0xFF00FF88),
                  foregroundColor: const Color(0xFF0B0F14),
                  icon: const Icon(
                    Icons.emoji_events_rounded,
                    size: 19,
                    color: Color(0xFF0B0F14),
                  ),
                  label: const Text(
                    '+ Create Tournament',
                    style: TextStyle(
                      color: Color(0xFF0B0F14),
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                    ),
                  ),
                )
              : null,
          appBar: AppBar(
            backgroundColor: ThemeService.appBarBg,
            elevation: 0,
            leading: IconButton(
              icon: Icon(
                Icons.arrow_back_ios_new_rounded,
                color: ThemeService.textPrimary,
                size: 20,
              ),
              onPressed: () => Navigator.pop(context),
            ),
            title: Text(
              widget.gameName != null
                  ? '${widget.gameName} Tournaments 🏆'
                  : 'Tournaments 🏆',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: ThemeService.textPrimary,
                fontSize: 18,
              ),
            ),
          ),
          body: RefreshIndicator(
            onRefresh: () => _fetchTournaments(forceRefresh: true),
            color: const Color(0xFF00FF88),
            backgroundColor: ThemeService.card,
            child: _isLoading && _tournaments.isEmpty
                ? const Center(
                    child: CircularProgressIndicator(color: Color(0xFF00FF88)),
                  )
                : _tournaments.isEmpty
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
                        children: [
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 28,
                            ),
                            decoration: BoxDecoration(
                              color: ThemeService.card,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: ThemeService.border,
                              ),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.emoji_events_outlined,
                                  size: 52,
                                  color: ThemeService.textSecondary
                                      .withOpacity(0.45),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  'No tournament right now',
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  widget.gameName != null &&
                                          widget.gameName!.trim().isNotEmpty
                                      ? 'Right now no ${widget.gameName} tournament is available. Check back soon!'
                                      : 'Right now tournament not available. Check back soon!',
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 12.5,
                                    height: 1.35,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          ),
                          NativeAdWidget(
                            key: ValueKey(
                              'game_tournaments_empty_native_ad_${(widget.gameName ?? 'all').toLowerCase()}',
                            ),
                            matchFeedCardStyle: false,
                            margin: const EdgeInsets.only(top: 16),
                          ),
                        ],
                      )
                    : ListView.builder(
                        controller: _scrollController,
                        cacheExtent: 700,
                        padding: EdgeInsets.fromLTRB(
                          16,
                          12,
                          16,
                          canCreateTournament ? 92 : 24,
                        ),
                        itemCount:
                            _tournaments.length + 1 + (_isLoadingMore ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (index == 1) {
                            return NativeAdWidget(
                              key: ValueKey(
                                'game_tournaments_native_ad_${(widget.gameName ?? 'all').toLowerCase()}',
                              ),
                              matchFeedCardStyle: false,
                              margin: const EdgeInsets.only(bottom: 16),
                            );
                          }

                          final int tournamentIndex =
                              index == 0 ? 0 : index - 1;

                          if (tournamentIndex >= _tournaments.length) {
                            return const Padding(
                              padding: EdgeInsets.symmetric(vertical: 16),
                              child: Center(
                                child: SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(
                                    color: Color(0xFF00FF88),
                                    strokeWidth: 2.2,
                                  ),
                                ),
                              ),
                            );
                          }

                          final item = Map<String, dynamic>.from(
                              _tournaments[tournamentIndex]);
                          final tId = item['id'].toString();

                          final format = (item['game_mode'] ??
                                  item['match_format'] ??
                                  item['format'] ??
                                  'Squad 4v4')
                              .toString();
                          final maxTeams =
                              TeamService.resolveMaxSlotsForTournament(
                            item,
                            formatOverride: format,
                          );
                          final currentTeams = int.tryParse(
                                  item['current_teams']?.toString() ??
                                      item['joined_teams_count']?.toString() ??
                                      '0') ??
                              0;
                          final isFull = currentTeams >= maxTeams;
                          final slotMeaning = _getFormatSlotMeaning(format);
                          final maxSlotsHelper =
                              _getMaxSlotsHelperText(format, maxTeams);
                          final isWeeklyReward =
                              TeamService.isWeeklyRewardTournament(item);
                          final entryFeeCoins =
                              TeamService.parseTournamentEntryFeeTotal(item);
                          final entryFeeBadge =
                              TeamService.getTournamentEntryFeeDisplayLabel(
                            item,
                            compact: true,
                          );
                          final prizeBadge = _formatPrizePoolBadge(item);

                          final status = (item['status'] ?? 'upcoming')
                              .toString()
                              .trim()
                              .toLowerCase();
                          final isCompleted = status == 'completed';
                          final bool isProofSubmitted =
                              _proofSubmittedTournamentIds.contains(tId) ||
                                  TeamService.hasTournamentWinProofUploaded(
                                      item);
                          final bool isCompletedByProof =
                              isCompleted || isProofSubmitted;
                          final matchTimeUtc =
                              _parseMatchTimeUtc(item['match_time']);
                          final isEntryWindowClosed =
                              _isWithin15MinEntryLock(item);
                          final roomIdStr =
                              (item['room_id'] ?? '').toString().trim();
                          final isCancelled = (!isCompletedByProof &&
                                  isEntryWindowClosed &&
                                  roomIdStr.isEmpty &&
                                  currentTeams < 2 &&
                                  (status == 'cancelled' || currentTeams < 2)) ||
                              (matchTimeUtc == null && status == 'cancelled');
                          final isEntryLocked = !isCompletedByProof &&
                              !isCancelled &&
                              (isFull || isEntryWindowClosed);

                          final bool isDuel1v1 =
                              TeamService.isDuel1v1Format(format);
                          final bool isSinglePlayerSlot =
                              TeamService.isSinglePlayerSlotFormat(format);
                          // For 1vs1 Duel & Solo, check only individual registration so 4-player teammates are never auto-locked.
                          final isRegistered = isSinglePlayerSlot
                              ? _leaderRegisteredTournamentIds.contains(tId)
                              : _registeredTournamentIds.contains(tId);
                          final isCurrentRegistering =
                              _registeringTournamentId == tId;

                          return InkWell(
                            borderRadius: BorderRadius.circular(16),
                            onTap: (isRegistered || isCompletedByProof)
                                ? () {
                                    Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) => TournamentDetailScreen(
                                          tournament: item,
                                          isRegistered: isRegistered,
                                          selectedGameName: widget.gameName,
                                        ),
                                      ),
                                    ).then((_) =>
                                        _fetchTournaments(forceRefresh: true));
                                  }
                                : null,
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 16),
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: ThemeService.card,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: isCompletedByProof
                                      ? const Color(0xFFFFD700).withOpacity(0.5)
                                      : isCancelled
                                          ? const Color(0xFFFF4655)
                                              .withOpacity(0.5)
                                          : isRegistered
                                              ? const Color(0xFF00FF88)
                                                  .withOpacity(0.5)
                                              : ThemeService.border,
                                  width: 1,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    margin: const EdgeInsets.only(bottom: 8),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 3.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: (isWeeklyReward
                                              ? const Color(0xFFFFD700)
                                              : const Color(0xFF38BDF8))
                                          .withOpacity(0.14),
                                      borderRadius: BorderRadius.circular(20),
                                      border: Border.all(
                                        color: (isWeeklyReward
                                                ? const Color(0xFFFFD700)
                                                : const Color(0xFF38BDF8))
                                            .withOpacity(0.42),
                                      ),
                                    ),
                                    child: Text(
                                      isWeeklyReward
                                          ? '🏆 WEEKLY REWARD • 1,500 PKR POOL'
                                          : 'REGULAR / DAILY • FREE ENTRY',
                                      style: TextStyle(
                                        color: isWeeklyReward
                                            ? const Color(0xFFFFD700)
                                            : const Color(0xFF38BDF8),
                                        fontSize: 10,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: 0.4,
                                      ),
                                    ),
                                  ),
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          (item['title'] ??
                                                  item['name'] ??
                                                  'Tournament')
                                              .toString(),
                                          style: TextStyle(
                                            color: ThemeService.textPrimary,
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: isCompleted
                                                ? const Color(0xFFFFD700)
                                                    .withOpacity(0.15)
                                                : isProofSubmitted
                                                    ? const Color(0xFFFF8A00)
                                                        .withOpacity(0.15)
                                                    : isCancelled
                                                        ? const Color(0xFFFF4655)
                                                            .withOpacity(0.15)
                                                        : (isWeeklyReward
                                                                ? const Color(
                                                                    0xFFFFD700)
                                                                : const Color(
                                                                    0xFF00FF88))
                                                            .withOpacity(0.15),
                                            borderRadius:
                                                BorderRadius.circular(20),
                                            border: Border.all(
                                              color: isCompleted
                                                  ? const Color(0xFFFFD700)
                                                      .withOpacity(0.4)
                                                  : isProofSubmitted
                                                      ? const Color(0xFFFF8A00)
                                                          .withOpacity(0.45)
                                                      : isCancelled
                                                          ? const Color(
                                                                  0xFFFF4655)
                                                              .withOpacity(0.4)
                                                          : (isWeeklyReward
                                                                  ? const Color(
                                                                      0xFFFFD700)
                                                                  : const Color(
                                                                      0xFF00FF88))
                                                              .withOpacity(0.35),
                                            ),
                                          ),
                                          child: Text(
                                            isCompleted
                                                ? 'Completed 🏆'
                                                : isProofSubmitted
                                                    ? 'Completed · Proof Submitted'
                                                    : isCancelled
                                                        ? (entryFeeCoins > 0
                                                            ? 'Cancelled (Refunded)'
                                                            : 'Cancelled (< 2 Teams)')
                                                        : prizeBadge,
                                            style: TextStyle(
                                              color: isCompleted
                                                  ? const Color(0xFFFFD700)
                                                  : isProofSubmitted
                                                      ? const Color(0xFFFF8A00)
                                                      : isCancelled
                                                          ? const Color(
                                                              0xFFFF4655)
                                                          : (isWeeklyReward
                                                              ? const Color(
                                                                  0xFFFFD700)
                                                              : const Color(
                                                                  0xFF00FF88)),
                                              fontWeight: FontWeight.bold,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ),
                                      ),
                                      ],
                                    ),
                                  Builder(
                                    builder: (_) {
                                      final createdBy =
                                          (item['created_by'] ?? '')
                                              .toString()
                                              .trim();
                                      final hostInfo = createdBy.isNotEmpty
                                          ? _hostInfoByUserId[createdBy]
                                          : null;
                                      if (hostInfo == null ||
                                          !hostInfo.isTournamentHost) {
                                        return const SizedBox.shrink();
                                      }
                                      return Padding(
                                        padding: const EdgeInsets.only(top: 8),
                                        child: TournamentHostedByLabel(
                                          hostName: hostInfo.displayName,
                                        ),
                                      );
                                    },
                                  ),
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      _badge(Icons.sports_esports,
                                          '$format • $slotMeaning'),
                                      _badge(
                                          Icons.map,
                                          (item['map_name'] ?? 'Bermuda')
                                              .toString()),
                                      _badge(Icons.monetization_on,
                                          entryFeeBadge),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  // Rule Banner: Last Team Standing + Min 2 vs Max Slots Rule
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: (isWeeklyReward
                                              ? const Color(0xFFFFD700)
                                              : const Color(0xFF00FF88))
                                          .withOpacity(0.08),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: (isWeeklyReward
                                                ? const Color(0xFFFFD700)
                                                : const Color(0xFF00FF88))
                                            .withOpacity(0.28),
                                      ),
                                    ),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Icon(
                                          Icons.emoji_events_rounded,
                                          size: 15,
                                          color: isWeeklyReward
                                              ? const Color(0xFFFFD700)
                                              : const Color(0xFF00FF88),
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Builder(
                                            builder: (context) {
                                              final String displayRules =
                                                  TeamService
                                                      .resolveTournamentDisplayRules(
                                                item,
                                                formatOverride: format,
                                              );
                                              final bool isRtl = TeamService
                                                  .containsRtlScript(
                                                      displayRules);
                                              return Directionality(
                                                textDirection: isRtl
                                                    ? ui.TextDirection.rtl
                                                    : ui.TextDirection.ltr,
                                                child: Text(
                                                  displayRules,
                                                  textAlign: isRtl
                                                      ? TextAlign.right
                                                      : TextAlign.left,
                                                  style: TextStyle(
                                                    color: ThemeService
                                                        .textPrimary,
                                                    fontSize:
                                                        isRtl ? 12 : 11.5,
                                                    fontWeight: FontWeight.w600,
                                                    height: isRtl ? 1.55 : 1.35,
                                                  ),
                                                ),
                                              );
                                            },
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  _buildRoomHookCard(
                                    item,
                                    isRegistered,
                                    isCompleted,
                                    isCancelled,
                                    isEntryWindowClosed,
                                    currentTeams,
                                    maxTeams,
                                    entryFeeCoins,
                                  ),
                                  const SizedBox(height: 12),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(6),
                                    child: LinearProgressIndicator(
                                      value: maxTeams > 0
                                          ? (currentTeams / maxTeams)
                                              .clamp(0.0, 1.0)
                                          : 0,
                                      backgroundColor:
                                          ThemeService.border.withOpacity(0.4),
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        isCompleted
                                            ? const Color(0xFFFFD700)
                                            : isCancelled
                                                ? const Color(0xFFFF4655)
                                                : isRegistered
                                                    ? const Color(0xFF00FF88)
                                                    : const Color(0xFF1877F2),
                                      ),
                                      minHeight: 6,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'Slots: $currentTeams / $maxTeams ($maxSlotsHelper)',
                                          style: TextStyle(
                                            color: ThemeService.textSecondary,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      if (isRegistered || isCompletedByProof)
                                        InkWell(
                                          onTap: () {
                                            Navigator.push(
                                              context,
                                              MaterialPageRoute(
                                                builder: (_) =>
                                                    TournamentDetailScreen(
                                                  tournament: item,
                                                  isRegistered: isRegistered,
                                                  selectedGameName:
                                                      widget.gameName,
                                                ),
                                              ),
                                            ).then((_) => _fetchTournaments(
                                                forceRefresh: true));
                                          },
                                          child: const Padding(
                                            padding: EdgeInsets.symmetric(
                                              vertical: 6,
                                              horizontal: 4,
                                            ),
                                            child: Row(
                                              children: [
                                                Text(
                                                  'View Details',
                                                  style: TextStyle(
                                                    color: Color(0xFF38BDF8),
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                                SizedBox(width: 2),
                                                Icon(
                                                  Icons.arrow_forward_ios_rounded,
                                                  color: Color(0xFF38BDF8),
                                                  size: 10,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 14),
                                  SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        minimumSize:
                                            const Size(double.infinity, 48),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 12,
                                        ),
                                        backgroundColor: isCompleted
                                            ? const Color(0xFFFFD700)
                                            : isProofSubmitted
                                                ? const Color(0xFFFF8A00)
                                                    .withOpacity(0.16)
                                                : isCancelled
                                                    ? const Color(0xFFFF4655)
                                                        .withOpacity(0.15)
                                                    : isRegistered
                                                        ? const Color(
                                                                0xFF00FF88)
                                                            .withOpacity(0.15)
                                                        : (isEntryLocked
                                                            ? ThemeService
                                                                .cardSecondary
                                                            : const Color(
                                                                0xFF00FF88)),
                                        foregroundColor: isCompleted
                                            ? Colors.black
                                            : isProofSubmitted
                                                ? const Color(0xFFFF8A00)
                                                : isCancelled
                                                    ? const Color(0xFFFF4655)
                                                    : isRegistered
                                                        ? const Color(
                                                            0xFF00FF88)
                                                        : (isEntryLocked
                                                            ? ThemeService
                                                                .textSecondary
                                                            : Colors.black),
                                        elevation: 0,
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          side: isProofSubmitted && !isCompleted
                                              ? const BorderSide(
                                                  color: Color(0xFFFF8A00),
                                                  width: 1.2,
                                                )
                                              : (!isCompleted && isRegistered)
                                                  ? const BorderSide(
                                                      color: Color(0xFF00FF88),
                                                      width: 1.2,
                                                    )
                                                  : isCancelled
                                                      ? const BorderSide(
                                                          color:
                                                              Color(0xFFFF4655),
                                                          width: 1.2,
                                                        )
                                                      : BorderSide.none,
                                        ),
                                      ),
                                      onPressed: isCompletedByProof
                                          ? () {
                                              Navigator.push(
                                                context,
                                                MaterialPageRoute(
                                                  builder: (_) =>
                                                      TournamentDetailScreen(
                                                    tournament: item,
                                                    isRegistered: isRegistered,
                                                    selectedGameName:
                                                        widget.gameName,
                                                  ),
                                                ),
                                              ).then((_) => _fetchTournaments(
                                                  forceRefresh: true));
                                            }
                                          : isRegistered
                                              ? () {
                                                  Navigator.push(
                                                    context,
                                                    MaterialPageRoute(
                                                      builder: (_) =>
                                                          TournamentDetailScreen(
                                                        tournament: item,
                                                        isRegistered: true,
                                                        selectedGameName:
                                                            widget.gameName,
                                                      ),
                                                    ),
                                                  ).then((_) =>
                                                      _fetchTournaments(
                                                          forceRefresh: true));
                                                }
                                              : (isCancelled ||
                                                      isEntryLocked ||
                                                      isCurrentRegistering)
                                                  ? null
                                                  : () => _registerTeam(item),
                                      child: isCurrentRegistering
                                          ? const SizedBox(
                                              width: 20,
                                              height: 20,
                                              child: CircularProgressIndicator(
                                                color: Colors.black,
                                                strokeWidth: 2,
                                              ),
                                            )
                                          : Text(
                                              isCompleted
                                                  ? 'View Results & Winners 👑'
                                                  : isProofSubmitted
                                                      ? 'Registration Closed · View Details'
                                                      : isCancelled
                                                          ? (entryFeeCoins > 0
                                                              ? 'Cancelled (< 2 ${isSinglePlayerSlot ? 'Players' : 'Teams'} • Entry Fee Refunded)'
                                                              : 'Cancelled (< 2 ${isSinglePlayerSlot ? 'Players' : 'Teams'})')
                                                          : isRegistered
                                                              ? '✓ Registered • View Details'
                                                              : isFull
                                                                  ? 'Slots Full ($currentTeams / $maxTeams)'
                                                                  : isEntryWindowClosed
                                                                      ? 'Entry Locked (2–3m Before Start • Match Proceeding)'
                                                                      : (isWeeklyReward
                                                                          ? (isSinglePlayerSlot
                                                                              ? 'Join Weekly Reward (${TeamService.parseTournamentEntryFeePerPlayer(item)} G-Coins • Personal Wallet)'
                                                                              : 'Join Weekly Reward (8,000 G-Coins • Team Wallet)')
                                                                          : (isDuel1v1
                                                                              ? 'Join 1vs1 Duel (Free Entry)'
                                                                              : (isSinglePlayerSlot
                                                                                  ? 'Register / Join Solo (Free Entry)'
                                                                                  : 'Register / Join Squad (Free Entry)'))),
                                              textAlign: TextAlign.center,
                                              softWrap: true,
                                              maxLines: 3,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontWeight: FontWeight.w900,
                                                fontSize: 12.5,
                                                height: 1.25,
                                                color: isCompleted
                                                    ? Colors.black
                                                    : isProofSubmitted
                                                        ? const Color(
                                                            0xFFFF8A00)
                                                        : isCancelled
                                                            ? const Color(
                                                                0xFFFF4655)
                                                            : isRegistered
                                                                ? const Color(
                                                                    0xFF00FF88)
                                                                : (isEntryLocked
                                                                    ? ThemeService
                                                                        .textSecondary
                                                                    : Colors
                                                                        .black),
                                              ),
                                            ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
        );
      },
    );
  }

  Widget _buildRoomHookCard(
    Map<String, dynamic> item,
    bool isRegistered,
    bool isCompleted,
    bool isCancelled,
    bool isEntryWindowClosed,
    int currentTeams,
    int maxTeams,
    int entryFeeCoins,
  ) {
    if (isCompleted) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFFFD700).withOpacity(0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFFFD700).withOpacity(0.4)),
        ),
        child: const Row(
          children: [
            Icon(Icons.emoji_events_rounded, size: 18, color: Color(0xFFFFD700)),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Match Ended • Champion Crowned 🏆',
                style: TextStyle(
                  color: Color(0xFFFFD700),
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (isCancelled) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFFF4655).withOpacity(0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFFF4655).withOpacity(0.4)),
        ),
        child: Row(
          children: [
            const Icon(Icons.cancel_rounded, size: 18, color: Color(0xFFFF4655)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                entryFeeCoins > 0
                    ? 'Fewer than 2 teams joined 3m before start • Tournament Cancelled & Entry Fee Auto-Refunded to G-Coins Wallet'
                    : 'Fewer than 2 teams joined 3m before start • Tournament Cancelled (< 2 Teams)',
                style: const TextStyle(
                  color: Color(0xFFFF4655),
                  fontSize: 11.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final matchTimeStr = item['match_time']?.toString();
    final roomId = (item['room_id'] ?? '').toString().trim();
    final roomPass = (item['room_password'] ?? '').toString().trim();

    final DateTime? matchTime = LocalTimeUtils.tryParseLocal(matchTimeStr);

    final now = DateTime.now();
    final difference = matchTime != null ? matchTime.difference(now) : null;
    final bool isPassed = difference != null && difference.isNegative;
    final bool isWinProofUnlocked = true;
    // Room ID & password sharing available 10-15 minutes before match start
    final bool isWithinRoomShareWindow = difference != null &&
        difference.inMinutes <= 15 &&
        difference.inMinutes >= -180;
    final String formattedDate = matchTime != null
        ? DateFormat('dd MMM, hh:mm a').format(matchTime)
        : 'Scheduled';

    final bool canReveal = isRegistered &&
        (isWithinRoomShareWindow || isPassed) &&
        roomId.isNotEmpty;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: canReveal
            ? const Color(0xFF00FF88).withOpacity(0.12)
            : const Color(0xFFFF8A00).withOpacity(0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: canReveal
              ? const Color(0xFF00FF88).withOpacity(0.4)
              : const Color(0xFFFF8A00).withOpacity(0.3),
        ),
      ),
      child: Row(
        children: [
          Icon(
            canReveal ? Icons.vpn_key_rounded : Icons.lock_clock_rounded,
            size: 16,
            color:
                canReveal ? const Color(0xFF00FF88) : const Color(0xFFFF8A00),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Match Time: $formattedDate • Entry locks 2–3m before start (Min 2 • Max $maxTeams teams)',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11,
                  ),
                ),
                const SizedBox(height: 2),
                if (canReveal) ...[
                  Text(
                    'Room ID: $roomId • Pass: ${roomPass.isNotEmpty ? roomPass : "No Pass"}',
                    style: const TextStyle(
                      color: Color(0xFF00FF88),
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      fontFamily: 'monospace',
                    ),
                  ),
                  if (isPassed) ...[
                    const SizedBox(height: 2),
                    const Text(
                      '📸 Win Proof Open • Tap card to submit winning screenshot',
                      style: TextStyle(
                        color: Color(0xFF00FF88),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ] else if (isEntryWindowClosed &&
                    currentTeams >= 2 &&
                    !isRegistered) ...[
                  const Text(
                    '🔒 Entry Locked (≥ 2 teams joined • Remaining slots locked & match proceeding)',
                    style: TextStyle(
                      color: Color(0xFFFF8A00),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ] else if (!isRegistered) ...[
                  Text(
                    'Register before 2–3m cutoff to view Room ID (10–15m before start)',
                    style: TextStyle(
                      color: ThemeService.textSecondary.withOpacity(0.8),
                      fontSize: 11,
                    ),
                  ),
                ] else if (isPassed) ...[
                  const Text(
                    '📸 Win Proof Open • Tap to upload winning screenshot',
                    style: TextStyle(
                      color: Color(0xFF00FF88),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ] else ...[
                  Text(
                    difference != null && difference.inMinutes > 0
                        ? '🔒 Room ID shares 10–15m before match (${difference.inMinutes}m left)'
                        : '🔒 Waiting for Admin to drop Room ID',
                    style: const TextStyle(
                      color: Color(0xFFFF8A00),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _badge(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: ThemeService.cardSecondary,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: ThemeService.border.withOpacity(0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: ThemeService.textSecondary),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
