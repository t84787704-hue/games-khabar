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
import '../services/tournament_ad_gate_service.dart';
import '../services/tournament_entry_payment_service.dart';
import '../services/tournament_host_service.dart';
import '../utils/local_time_utils.dart';
import '../widgets/native_ad_widget.dart';
import '../widgets/tournament_ad_gate_widgets.dart';
import '../widgets/tournament_create_edit_sheet.dart';
import '../widgets/tournament_entry_payment_sheet.dart';
import '../widgets/tournament_host_badge.dart';
import '../widgets/tournament_prize_distribution_widgets.dart';
import 'tournament_detail_screen.dart';

class TournamentsScreen extends StatefulWidget {
  final String? gameName;

  const TournamentsScreen({super.key, this.gameName});

  /// Clears cached tournament lists so newly created/edited tournaments
  /// (including updated Custom Banner Text) appear immediately on browse.
  static void invalidateCache() {
    _TournamentsScreenState._invalidateStaticCache();
  }

  @override
  State<TournamentsScreen> createState() => _TournamentsScreenState();
}

class _TournamentsScreenState extends State<TournamentsScreen>
    with SingleTickerProviderStateMixin {
  final SupabaseClient _supabase = Supabase.instance.client;

  // Pagination & Short TTL Cache to minimize mobile data usage
  static const int _pageSize = 20;
  static const Duration _cacheTtl = Duration(seconds: 45);
  static final Map<String, List<Map<String, dynamic>>> _cachedTournamentsByKey = {};
  static final Map<String, DateTime> _lastFetchByKey = {};
  static int _cacheEpoch = 0;

  static void _invalidateStaticCache() {
    _cacheEpoch++;
    _cachedTournamentsByKey.clear();
    _lastFetchByKey.clear();
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final keys = prefs.getKeys().where(
              (k) => k.startsWith('cached_tournaments_v3_'),
            );
        for (final k in keys.toList()) {
          await prefs.remove(k);
        }
      } catch (_) {}
    }());
  }
  static Set<String> _cachedRegisteredIds = {};
  static Set<String> _cachedLeaderRegisteredIds = {};
  static Set<String> _cachedMyTeamIds = {};
  static String? _cachedMyTeamId;
  static String? _cachedRegUserId;
  static bool _hasRegUserIdColumn = true;

  late final TabController _tabController;
  final ScrollController _officialScrollController = ScrollController();
  final ScrollController _hostedScrollController = ScrollController();

  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _hasMore = true;
  int _rawDbOffset = 0;
  String? _registeringTournamentId;

  List<Map<String, dynamic>> _tournaments = [];

  final Set<String> _registeredTournamentIds = {};
  final Set<String> _leaderRegisteredTournamentIds = {};
  final Set<String> _myTeamIds = {};
  final Set<String> _proofSubmittedTournamentIds = {};
  final Map<String, HostProfileInfo> _hostInfoByUserId = {};
  String _currentUserRole = TournamentHostService.roleUser;
  String? _myTeamId;
  Timer? _countdownRefreshTimer;

  bool _isTournamentRegistered(
    String tournamentId, {
    required bool isSinglePlayerSlot,
  }) {
    final cleanId = tournamentId.trim();
    if (cleanId.isEmpty) return false;
    final bool serverMatched = isSinglePlayerSlot
        ? _leaderRegisteredTournamentIds.contains(cleanId)
        : _registeredTournamentIds.contains(cleanId);
    if (serverMatched) return true;
    final uid = _supabase.auth.currentUser?.id ?? '';
    final teamIdSet = <String>{
      ..._myTeamIds,
      if (_myTeamId != null && _myTeamId!.isNotEmpty) _myTeamId!,
    };
    if (TournamentEntryPaymentService.instance.isEntryApprovedForTournament(
      tournamentId: cleanId,
      userId: uid,
      teamIds: teamIdSet,
      isSinglePlayerSlot: isSinglePlayerSlot,
    )) {
      return true;
    }
    return TournamentDetailScreen.hasOptimisticRegistration(
      tournamentId: cleanId,
      userId: uid,
      teamIds: teamIdSet,
      isSinglePlayerSlot: isSinglePlayerSlot,
    );
  }

  bool _isTournamentPendingVerification(
    String tournamentId, {
    required bool isSinglePlayerSlot,
  }) {
    final cleanId = tournamentId.trim();
    if (cleanId.isEmpty) return false;
    final uid = _supabase.auth.currentUser?.id ?? '';
    if (uid.isEmpty) return false;
    return TournamentEntryPaymentService.instance.isPendingVerification(
      tournamentId: cleanId,
      userId: uid,
      teamIds: <String>{
        ..._myTeamIds,
        if (_myTeamId != null && _myTeamId!.isNotEmpty) _myTeamId!,
      },
      isSinglePlayerSlot: isSinglePlayerSlot,
    );
  }

  TournamentEntryPaymentRequest? _getEntryPaymentRequest(
    String tournamentId, {
    required bool isSinglePlayerSlot,
  }) {
    final cleanId = tournamentId.trim();
    if (cleanId.isEmpty) return null;
    final uid = _supabase.auth.currentUser?.id ?? '';
    if (uid.isEmpty) return null;
    return TournamentEntryPaymentService.instance.getRequestForTournament(
      tournamentId: cleanId,
      userId: uid,
      teamIds: <String>{
        ..._myTeamIds,
        if (_myTeamId != null && _myTeamId!.isNotEmpty) _myTeamId!,
      },
      isSinglePlayerSlot: isSinglePlayerSlot,
    );
  }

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
      return 'Entry: Free (PKR 0)';
    }
    return 'Entry: PKR ${NumberFormat('#,###').format(coins)}';
  }

  String _formatPrizePoolBadge(
    Map<String, dynamic> item, {
    String? formatOverride,
  }) {
    return TeamService.getTournamentRewardDisplayLabel(
      item,
      compact: true,
      formatOverride: formatOverride,
    );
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
        final rawStatusVal = (item['status'] ?? '').toString().trim().toLowerCase();
        final status = rawStatusVal.isEmpty ? 'upcoming' : rawStatusVal;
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
          // Heal NULL/blank status to 'upcoming' so Squad DB triggers never see NULL status
          if (rawStatusVal.isEmpty) {
            item['status'] = 'upcoming';
            if (_persistedStatusByTournamentId[tId] != 'upcoming') {
              _persistedStatusByTournamentId[tId] = 'upcoming';
              try {
                await _supabase
                    .from('tournaments')
                    .update({'status': 'upcoming'}).eq('id', tId);
              } catch (_) {}
            }
          }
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
    _tabController = TabController(length: 2, vsync: this);
    _officialScrollController.addListener(_onOfficialScroll);
    _hostedScrollController.addListener(_onHostedScroll);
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
    _officialScrollController.removeListener(_onOfficialScroll);
    _hostedScrollController.removeListener(_onHostedScroll);
    _officialScrollController.dispose();
    _hostedScrollController.dispose();
    _tabController.dispose();
    super.dispose();
  }

  void _onOfficialScroll() {
    _maybeLoadMoreFromController(_officialScrollController);
  }

  void _onHostedScroll() {
    _maybeLoadMoreFromController(_hostedScrollController);
  }

  void _maybeLoadMoreFromController(ScrollController controller) {
    if (!controller.hasClients) return;
    if (_isLoading || _isLoadingMore || !_hasMore) return;
    final maxScroll = controller.position.maxScrollExtent;
    final currentScroll = controller.position.pixels;
    if (currentScroll >= maxScroll - 240) {
      _loadMoreTournaments();
    }
  }

  Set<String> _extractCreatorIds(Iterable<Map<String, dynamic>> items) {
    final ids = <String>{};
    for (final t in items) {
      final createdBy = (t['created_by'] ?? '').toString().trim();
      if (createdBy.isNotEmpty) ids.add(createdBy);
      final hostId = (t['host_id'] ?? '').toString().trim();
      if (hostId.isNotEmpty) ids.add(hostId);
    }
    return ids;
  }

  Future<void> _hydrateHostInfoForTournaments(
    List<Map<String, dynamic>> items, {
    bool forceRefresh = false,
  }) async {
    final ids = _extractCreatorIds(items);
    if (ids.isEmpty) return;
    final fetched = await TournamentHostService.instance.fetchHostInfoByUserIds(
      ids,
      forceRefresh: forceRefresh,
    );
    if (mounted && fetched.isNotEmpty) {
      setState(() {
        _hostInfoByUserId.addAll(fetched);
      });
    }
  }

  HostProfileInfo? _resolveHostProfile(Map<String, dynamic> item) {
    final hostId = (item['host_id'] ?? '').toString().trim();
    if (hostId.isNotEmpty && _hostInfoByUserId.containsKey(hostId)) {
      return _hostInfoByUserId[hostId];
    }
    final createdBy = (item['created_by'] ?? '').toString().trim();
    if (createdBy.isNotEmpty && _hostInfoByUserId.containsKey(createdBy)) {
      return _hostInfoByUserId[createdBy];
    }
    return null;
  }

  /// Determines whether a tournament belongs in the `Hosted` tab (true) or the
  /// `Gamers ID Official` tab (false).
  bool _isHostedTournament(Map<String, dynamic> item) {
    if (item['is_official'] == true) return false;

    final String explicitRole =
        (item['created_by_role'] ?? '').toString().trim().toLowerCase();
    if (explicitRole == TournamentHostService.roleAdmin ||
        explicitRole == 'official') {
      return false;
    }
    if (explicitRole == TournamentHostService.roleTournamentHost ||
        explicitRole == 'host') {
      return true;
    }

    final HostProfileInfo? hostInfo = _resolveHostProfile(item);
    if (hostInfo != null) {
      if (hostInfo.isTournamentHost) return true;
      if (hostInfo.isAdmin) return false;
    }

    final String hostId = (item['host_id'] ?? '').toString().trim();
    if (hostId.isNotEmpty) {
      return true;
    }

    return false;
  }

  String _resolveHostDisplayName(Map<String, dynamic> item) {
    final HostProfileInfo? hostInfo = _resolveHostProfile(item);
    if (hostInfo != null && hostInfo.displayName.trim().isNotEmpty) {
      return hostInfo.displayName.trim();
    }
    for (final key in ['host_name', 'creator_name', 'created_by_name']) {
      final val = (item[key] ?? '').toString().trim();
      if (val.isNotEmpty) return val;
    }
    return 'Tournament Host';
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
      final int epochBeforeLoad = _cacheEpoch;
      final raw = prefs.getString('cached_tournaments_v3_$_cacheKey');
      if (epochBeforeLoad == _cacheEpoch && raw != null && raw.isNotEmpty) {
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
      _cachedMyTeamIds = {};
      _cachedMyTeamId = null;
      _registeredTournamentIds.clear();
      _leaderRegisteredTournamentIds.clear();
      _myTeamIds.clear();
      _myTeamId = null;
      TournamentDetailScreen.clearOptimisticRegistrations();
      TournamentEntryPaymentService.clearUserSessionCache();
    }
    if (currentUid != null && currentUid.isNotEmpty) {
      unawaited(
        TournamentEntryPaymentService.instance
            .hydratePendingFromPrefs(currentUid),
      );
    }
    if (cached != null && cached.isNotEmpty) {
      _myTeamId = _cachedMyTeamId;
      _myTeamIds
        ..clear()
        ..addAll(_cachedMyTeamIds);
      if (_myTeamId != null && _myTeamId!.isNotEmpty) {
        _myTeamIds.add(_myTeamId!);
      }
      final optimisticSoloIds = currentUid != null && currentUid.isNotEmpty
          ? TournamentDetailScreen.optimisticTournamentIdsFor(
              userId: currentUid,
              teamIds: _myTeamIds,
              isSinglePlayerSlot: true,
            )
          : const <String>{};
      final optimisticSquadIds = currentUid != null && currentUid.isNotEmpty
          ? TournamentDetailScreen.optimisticTournamentIdsFor(
              userId: currentUid,
              teamIds: _myTeamIds,
              isSinglePlayerSlot: false,
            )
          : const <String>{};
      _registeredTournamentIds
        ..clear()
        ..addAll(_cachedRegisteredIds)
        ..addAll(optimisticSoloIds)
        ..addAll(optimisticSquadIds);
      _leaderRegisteredTournamentIds
        ..clear()
        ..addAll(_cachedLeaderRegisteredIds)
        ..addAll(optimisticSoloIds);
      setState(() {
        _tournaments = List<Map<String, dynamic>>.from(cached);
        _isLoading = false;
      });
      unawaited(_hydrateHostInfoForTournaments(_tournaments));
      if (!accountChanged &&
          lastFetch != null &&
          DateTime.now().difference(lastFetch) < _cacheTtl) {
        return;
      }
    } else {
      await _loadCachedTournamentsFromDisk();
      if (_tournaments.isNotEmpty) {
        unawaited(_hydrateHostInfoForTournaments(_tournaments));
      }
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
        _cachedMyTeamIds = {};
        _cachedRegisteredIds = {};
        _cachedLeaderRegisteredIds = {};
        _myTeamId = null;
        _myTeamIds.clear();
        _registeredTournamentIds.clear();
        _leaderRegisteredTournamentIds.clear();
        TournamentDetailScreen.clearOptimisticRegistrations();
        TournamentEntryPaymentService.clearUserSessionCache();
      } else {
        if (_cachedRegUserId != user.id) {
          _cachedRegUserId = user.id;
          _cachedMyTeamId = null;
          _cachedMyTeamIds = {};
          _cachedRegisteredIds = {};
          _cachedLeaderRegisteredIds = {};
          _myTeamId = null;
          _myTeamIds.clear();
          _registeredTournamentIds.clear();
          _leaderRegisteredTournamentIds.clear();
          TournamentDetailScreen.clearOptimisticRegistrations();
          TournamentEntryPaymentService.clearUserSessionCache();
        }
        try {
          final Set<String> myTeamIds = <String>{
            ..._myTeamIds,
            if (_myTeamId != null && _myTeamId!.isNotEmpty) _myTeamId!,
          };
          String? resolvedTeamId = _myTeamId;
          try {
            final cachedTeams = TeamService().getCachedUserTeams(user.id);
            if (cachedTeams != null) {
              for (final team in cachedTeams) {
                final tid = team.id.trim();
                if (tid.isNotEmpty) {
                  myTeamIds.add(tid);
                  resolvedTeamId ??= tid;
                }
              }
            }
          } catch (_) {}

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
          _myTeamIds
            ..clear()
            ..addAll(myTeamIds);
          _cachedMyTeamIds = Set<String>.from(_myTeamIds);
          _cachedRegUserId = user.id;

          try {
            await TournamentEntryPaymentService.instance.fetchUserEntryPayments(
              userId: user.id,
              teamIds: myTeamIds,
            );
          } catch (_) {}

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
                  final tId = r['tournament_id']?.toString().trim();
                  if (tId != null && tId.isNotEmpty) {
                    nextLeaderRegistered.add(tId);
                    nextRegistered.add(tId);
                  }
                }
              }
            }

            if (_hasRegUserIdColumn) {
              try {
                final userRegs = await _supabase
                    .from('tournament_registrations')
                    .select('tournament_id')
                    .eq('user_id', user.id)
                    .timeout(const Duration(seconds: 6));
                if (userRegs is Iterable) {
                  for (final r in userRegs) {
                    if (r is Map) {
                      final tId = r['tournament_id']?.toString().trim();
                      if (tId != null && tId.isNotEmpty) {
                        nextLeaderRegistered.add(tId);
                        nextRegistered.add(tId);
                      }
                    }
                  }
                }
              } catch (e) {
                final err = e.toString().toLowerCase();
                if (err.contains('42703') ||
                    err.contains('column') ||
                    err.contains('does not exist')) {
                  _hasRegUserIdColumn = false;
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
                    final tId = r['tournament_id']?.toString().trim();
                    if (tId != null && tId.isNotEmpty) {
                      nextRegistered.add(tId);
                    }
                  }
                }
              }
            }

            // Union server-fetched registrations with session optimistic joins
            // so background refreshes never revert a newly joined tournament.
            final optimisticSoloIds =
                TournamentDetailScreen.optimisticTournamentIdsFor(
              userId: user.id,
              teamIds: myTeamIds,
              isSinglePlayerSlot: true,
            );
            final optimisticSquadIds =
                TournamentDetailScreen.optimisticTournamentIdsFor(
              userId: user.id,
              teamIds: myTeamIds,
              isSinglePlayerSlot: false,
            );
            nextLeaderRegistered.addAll(optimisticSoloIds);
            nextRegistered
              ..addAll(optimisticSoloIds)
              ..addAll(optimisticSquadIds);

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

      final hostIds = _extractCreatorIds(resolvedTournaments);
      final fetchedHosts =
          await TournamentHostService.instance.fetchHostInfoByUserIds(
        hostIds,
        forceRefresh: forceRefresh,
      );

      _cachedTournamentsByKey[_cacheKey] =
          List<Map<String, dynamic>>.from(resolvedTournaments);
      _lastFetchByKey[_cacheKey] = DateTime.now();
      unawaited(_saveCachedTournamentsToDisk(resolvedTournaments));
      unawaited(
        TournamentAdGateService.fetchBatchProgressForTournaments(
          resolvedTournaments,
        ),
      );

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

      final nextHostIds = _extractCreatorIds(nextBatch);
      final fetchedNextHosts =
          await TournamentHostService.instance.fetchHostInfoByUserIds(
        nextHostIds,
      );
      unawaited(
        TournamentAdGateService.fetchBatchProgressForTournaments(nextBatch),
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
    final tournamentId = (tournament['id'] ?? '').toString().trim();
    if (tournamentId.isEmpty || _registeringTournamentId == tournamentId) {
      return;
    }

    final format = TeamService.resolveTournamentFormat(tournament);
    final bool isDuel1v1 = TeamService.isDuel1v1Format(format);
    final bool isSinglePlayerSlot =
        TeamService.isSinglePlayerSlotFormat(format);
    final isSoloMatch =
        isSinglePlayerSlot || format.toLowerCase().contains('single');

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

    if (_isTournamentRegistered(
      tournamentId,
      isSinglePlayerSlot: effectiveSoloMatch,
    )) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            effectiveSoloMatch
                ? 'You are already registered for this tournament!'
                : 'Your squad is already registered for this tournament!',
          ),
          backgroundColor: const Color(0xFFFF8A00),
        ),
      );
      return;
    }

    if (_isTournamentPendingVerification(
      tournamentId,
      isSinglePlayerSlot: effectiveSoloMatch,
    )) {
      if (!mounted) return;
      await TournamentEntryPaymentSheet.showPendingStatusDialog(
        context,
        tournament: tournament,
        request: _getEntryPaymentRequest(
          tournamentId,
          isSinglePlayerSlot: effectiveSoloMatch,
        ),
      );
      return;
    }

    // Paid Reward Tournament flow: open Entry Fee Payment popup and wait for
    // Admin verification before registering or counting a slot.
    if (TournamentEntryPaymentService.requiresEntryFeePaymentFlow(tournament)) {
      final int requiredFeePkr =
          TournamentEntryPaymentService.resolveRequiredEntryFeePkr(tournament);
      String paymentTeamId = '';
      String paymentTeamName = '';
      if (!effectiveSoloMatch) {
        try {
          final matchedTeam = await TeamService().resolveUserTeamForTournament(
            userId: user.id,
            tournament: tournament,
            preferredTeamId: _myTeamId,
          );
          if (matchedTeam != null && matchedTeam.id.trim().isNotEmpty) {
            paymentTeamId = matchedTeam.id.trim();
            paymentTeamName = matchedTeam.name.trim();
            _myTeamId = paymentTeamId;
            _cachedMyTeamId = paymentTeamId;
            _myTeamIds.add(paymentTeamId);
            _cachedMyTeamIds.add(paymentTeamId);
          }
        } catch (_) {}
        if (paymentTeamId.isEmpty) {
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

      if (!mounted) return;
      final String displayUserName = (user.userMetadata?['username'] ??
              user.userMetadata?['full_name'] ??
              user.userMetadata?['name'] ??
              user.email?.split('@').first ??
              'Player')
          .toString()
          .trim();
      final prevReq = _getEntryPaymentRequest(
        tournamentId,
        isSinglePlayerSlot: effectiveSoloMatch,
      );
      final submitted = await TournamentEntryPaymentSheet.show(
        context,
        tournament: tournament,
        userId: user.id,
        userName: displayUserName,
        teamId: paymentTeamId,
        teamName: paymentTeamName,
        amountPkr: requiredFeePkr,
        previousRejectedRequest:
            (prevReq != null && prevReq.isRejected) ? prevReq : null,
      );
      if (submitted != null && mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Payment proof submitted! Status: Pending Verification.',
            ),
            backgroundColor: Color(0xFFFFB020),
          ),
        );
      }
      return;
    }

    final int requiredAdsToJoin =
        TournamentAdGateService.resolveRequiredAdsToJoin(tournament);
    if (!isWeeklyReward && requiredAdsToJoin > 0) {
      final adProgress = await TournamentAdGateService.fetchUserProgress(
        tournamentId: tournamentId,
        requiredAds: requiredAdsToJoin,
        forceRefresh: true,
      );
      if (!adProgress.isUnlocked) {
        if (!mounted) return;
        final bool unlockedAndConfirmed = await TournamentAdGateJoinSheet.show(
          context: context,
          tournamentId: tournamentId,
          tournamentTitle:
              (tournament['title'] ?? tournament['name'] ?? 'Tournament')
                  .toString(),
          requiredAds: requiredAdsToJoin,
          isSoloMatch: effectiveSoloMatch,
        );
        if (!unlockedAndConfirmed || !mounted) return;
        final verifiedProgress = await TournamentAdGateService.fetchUserProgress(
          tournamentId: tournamentId,
          requiredAds: requiredAdsToJoin,
          forceRefresh: true,
        );
        if (!verifiedProgress.isUnlocked) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Please complete all $requiredAdsToJoin required ads before joining.',
                ),
                backgroundColor: const Color(0xFFFF8A00),
              ),
            );
          }
          return;
        }
      }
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
          _myTeamIds.add(selectedTeamId);
          _cachedMyTeamIds.add(selectedTeamId);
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

      if (TournamentDetailScreen.hasOptimisticRegistration(
        tournamentId: tournamentId,
        userId: user.id,
        teamIds: <String>{..._myTeamIds, selectedTeamId},
        isSinglePlayerSlot: false,
      )) {
        if (mounted) {
          setState(() {
            _registeredTournamentIds.add(tournamentId);
            _cachedRegisteredIds.add(tournamentId);
            _registeringTournamentId = null;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Your squad is already registered for this tournament!'),
              backgroundColor: Color(0xFFFF8A00),
            ),
          );
        }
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
                  'Insufficient Team Wallet G-Coins! Your squad\'s Team Wallet needs at least ${TeamService.formatCoinCount(entryFeeCoins)} G-Coins in total to join.')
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
      bool alreadyRegisteredSquad = false;
      if (effectiveSoloMatch) {
        await _supabase.from('tournament_registrations').insert({
          'tournament_id': tournamentId,
          'leader_id': user.id,
        });
      } else {
        final squadRes = await TeamService().registerSquadForTournament(
          tournament: tournament,
          actingUserId: user.id,
          teamId: regTeamId,
        );
        alreadyRegisteredSquad = squadRes['already_registered'] == true;
        final resolvedTeamId = (squadRes['team_id'] ?? '').toString().trim();
        if (resolvedTeamId.isNotEmpty) {
          selectedTeamId = resolvedTeamId;
          _myTeamId = resolvedTeamId;
          _cachedMyTeamId = resolvedTeamId;
        }
      }

      if (!alreadyRegisteredSquad) {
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

      final String resolvedTeamIdForCache = (selectedTeamId ?? _myTeamId ?? '').trim();
      if (resolvedTeamIdForCache.isNotEmpty) {
        _myTeamId = resolvedTeamIdForCache;
        _cachedMyTeamId = resolvedTeamIdForCache;
        _myTeamIds.add(resolvedTeamIdForCache);
        _cachedMyTeamIds.add(resolvedTeamIdForCache);
      }
      TournamentDetailScreen.recordOptimisticRegistration(
        tournamentId: tournamentId,
        userId: user.id,
        teamId: effectiveSoloMatch ? null : resolvedTeamIdForCache,
        isSinglePlayerSlot: effectiveSoloMatch,
      );

      if (mounted) {
        setState(() {
          _registeredTournamentIds.add(tournamentId);
          _cachedRegisteredIds.add(tournamentId);
          if (effectiveSoloMatch) {
            _leaderRegisteredTournamentIds.add(tournamentId);
            _cachedLeaderRegisteredIds.add(tournamentId);
          }
          if (!alreadyRegisteredSquad) {
            final updatedCount = currentTeams + 1;
            tournament['current_teams'] = updatedCount;
            tournament['joined_teams_count'] = updatedCount;
            for (final row in _tournaments) {
              if ((row['id'] ?? '').toString().trim() == tournamentId) {
                row['current_teams'] = updatedCount;
                row['joined_teams_count'] = updatedCount;
              }
            }
          }
        });
      } else {
        _registeredTournamentIds.add(tournamentId);
        _cachedRegisteredIds.add(tournamentId);
        if (effectiveSoloMatch) {
          _leaderRegisteredTournamentIds.add(tournamentId);
          _cachedLeaderRegisteredIds.add(tournamentId);
        }
      }
      unawaited(_saveCachedTournamentsToDisk(_tournaments));

      if (!mounted) return;
      final int soloEntryFeePerPlayer =
          TeamService.parseTournamentEntryFeePerPlayer(tournament);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isWeeklyReward
                ? (isDuel1v1
                    ? '1vs1 Duel Registered for Reward Tournament!${soloEntryFeePerPlayer > 0 ? ' (Entry: PKR ${TeamService.formatCoinCount(soloEntryFeePerPlayer)})' : ''} 🎉'
                    : (effectiveSoloMatch
                        ? 'Solo Registered for Reward Tournament!${soloEntryFeePerPlayer > 0 ? ' (Entry: PKR ${TeamService.formatCoinCount(soloEntryFeePerPlayer)})' : ''} 🎉'
                        : 'Squad Registered for Reward Tournament!${entryFeeCoins > 0 ? ' (Entry: PKR ${TeamService.formatCoinCount(entryFeeCoins)})' : ''} 🎉'))
                : (isDuel1v1
                    ? 'Registered for 1vs1 Duel! (Free Entry) 🎉'
                    : (effectiveSoloMatch
                        ? 'Solo Registered Successfully! (Free Entry) 🎉'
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
      final errLower = e.toString().toLowerCase();
      final bool isDuplicateRegError = errLower.contains('23505') ||
          errLower.contains('duplicate key') ||
          errLower.contains('already registered');
      if (isDuplicateRegError) {
        TournamentDetailScreen.recordOptimisticRegistration(
          tournamentId: tournamentId,
          userId: user.id,
          teamId: effectiveSoloMatch ? null : (selectedTeamId ?? _myTeamId),
          isSinglePlayerSlot: effectiveSoloMatch,
        );
        if (mounted) {
          setState(() {
            _registeredTournamentIds.add(tournamentId);
            _cachedRegisteredIds.add(tournamentId);
            if (effectiveSoloMatch) {
              _leaderRegisteredTournamentIds.add(tournamentId);
              _cachedLeaderRegisteredIds.add(tournamentId);
            }
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                effectiveSoloMatch
                    ? 'You are already registered for this tournament!'
                    : 'Your squad is already registered for this tournament!',
              ),
              backgroundColor: const Color(0xFFFF8A00),
            ),
          );
        }
        return;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            (deductedAmounts.isNotEmpty || deductedMemberIds.isNotEmpty)
                ? 'Registration failed and ${TeamService.formatCoinCount(entryFeeCoins)} G-Coins were automatically refunded to ${effectiveSoloMatch ? 'Personal Wallet' : 'Team Wallet'}: $e'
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
            TournamentHostService.isHostOrAdminRole(_currentUserRole) ||
                TournamentHostService.instance.isCurrentUserAdminSync;
        final List<Map<String, dynamic>> officialTournaments = [];
        final List<Map<String, dynamic>> hostedTournaments = [];
        for (final item in _tournaments) {
          if (_isHostedTournament(item)) {
            hostedTournaments.add(item);
          } else {
            officialTournaments.add(item);
          }
        }

        final bool isDark = ThemeService.isDarkMode;
        final Color tabBg = ThemeService.cardSecondary;
        final Color officialAccent =
            isDark ? const Color(0xFF00FF88) : const Color(0xFF047857);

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
          body: Column(
            children: [
              Container(
                width: double.infinity,
                color: ThemeService.appBarBg,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Container(
                  height: 44,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: tabBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: ThemeService.border.withOpacity(0.75),
                    ),
                  ),
                  child: TabBar(
                    controller: _tabController,
                    dividerColor: Colors.transparent,
                    indicatorSize: TabBarIndicatorSize.tab,
                    indicator: BoxDecoration(
                      color: ThemeService.card,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(
                        color: officialAccent.withOpacity(0.45),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(isDark ? 0.25 : 0.06),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    labelColor: ThemeService.textPrimary,
                    unselectedLabelColor: ThemeService.textSecondary,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                    labelStyle: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 12.5,
                    ),
                    unselectedLabelStyle: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 12.5,
                    ),
                    tabs: [
                      Tab(
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.verified_rounded,
                              size: 14.5,
                              color: officialAccent,
                            ),
                            const SizedBox(width: 5),
                            const Flexible(
                              child: Text(
                                'Gamers ID Official',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Tab(
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.shield_rounded,
                              size: 14.5,
                              color: Color(0xFFA855F7),
                            ),
                            const SizedBox(width: 5),
                            const Flexible(
                              child: Text(
                                'Hosted',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              _buildRoomShareNoticeBanner(isDark),
              Expanded(
                child: _isLoading && _tournaments.isEmpty
                    ? const Center(
                        child: CircularProgressIndicator(
                          color: Color(0xFF00FF88),
                        ),
                      )
                    : TabBarView(
                        controller: _tabController,
                        children: [
                          _buildTournamentTabPage(
                            items: officialTournaments,
                            isHostedTab: false,
                            controller: _officialScrollController,
                            canCreateTournament: canCreateTournament,
                          ),
                          _buildTournamentTabPage(
                            items: hostedTournaments,
                            isHostedTab: true,
                            controller: _hostedScrollController,
                            canCreateTournament: canCreateTournament,
                          ),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildRoomShareNoticeBanner(bool isDark) {
    final Color iconColor =
        isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);
    final Color textColor =
        isDark ? const Color(0xFFE0F2FE) : const Color(0xFF0C4A6E);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFF38BDF8).withOpacity(isDark ? 0.12 : 0.10),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: const Color(0xFF38BDF8).withOpacity(isDark ? 0.35 : 0.40),
          ),
        ),
        child: Directionality(
          textDirection: ui.TextDirection.rtl,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  Icons.shield_outlined,
                  size: 16,
                  color: iconColor,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Directionality(
                  textDirection: ui.TextDirection.rtl,
                  child: Text(
                    'روم آئی ڈی کسی باہر والے کے ساتھ شیئر نہ کریں۔ اگر کوئی شیئر کرے گا تو اس باہر والے یوزر کو گیمرز آئی ڈی کی طرف سے روم سے نکال دیا جائے گا۔',
                    textDirection: ui.TextDirection.rtl,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      color: textColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static const String _urduMatchRulesDisplayText =
      'میچ کے وقت جتنے کھلاڑی آئیں گے، فارمیٹ اسی حساب سے خود بخود تبدیل ہو جائے گا: '
      '8 کھلاڑی = \u200F4v4\u200F، \u200F6 کھلاڑی = \u200F3v3\u200F، \u200F4 کھلاڑی = \u200F2v2\u200F (ڈوئو)۔ '
      'ٹورنامنٹ منسوخ نہیں ہوگا؛ کم کھلاڑی ہونے پر موجودہ کھلاڑیوں کے ساتھ میچ شروع کر دیا جائے گا '
      '(یا کوئی نہ آئے تو اگلے ٹائم سلاٹ میں منتقل ہو جائے گا)۔';

  String _formatMatchRulesForDisplay(String rules) {
    if (TeamService.isAutoFormatConversionRules(rules)) {
      return _urduMatchRulesDisplayText;
    }
    if (!TeamService.containsRtlScript(rules)) {
      return rules;
    }
    // Keep Latin format tokens (e.g. 4v4, 3v3, 2v2) bounded by RLM marks so
    // Unicode UAX #9 W7 never pulls the following comma + player count into an LTR run.
    return rules
        .replaceAllMapped(
          RegExp(r'\b(\d+\s*vs?\s*\d+)\b', caseSensitive: false),
          (m) => '\u200F${m.group(1)}\u200F',
        )
        .replaceAllMapped(
          RegExp(r'،\s*(?=\d)'),
          (_) => '، \u200F',
        );
  }

  Widget _buildTournamentTabPage({
    required List<Map<String, dynamic>> items,
    required bool isHostedTab,
    required ScrollController controller,
    required bool canCreateTournament,
  }) {
    final String tabKey = isHostedTab ? 'hosted' : 'official';
    final String gameLabel =
        widget.gameName != null && widget.gameName!.trim().isNotEmpty
            ? '${widget.gameName!.trim()} '
            : '';

    return RefreshIndicator(
      onRefresh: () => _fetchTournaments(forceRefresh: true),
      color: const Color(0xFF00FF88),
      backgroundColor: ThemeService.card,
      child: items.isEmpty
          ? ListView(
              controller: controller,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                16,
                20,
                16,
                canCreateTournament ? 96 : 24,
              ),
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
                        isHostedTab
                            ? Icons.shield_outlined
                            : Icons.verified_outlined,
                        size: 52,
                        color: isHostedTab
                            ? const Color(0xFFA855F7).withOpacity(0.65)
                            : const Color(0xFF00FF88).withOpacity(0.65),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        isHostedTab
                            ? 'No hosted tournaments yet'
                            : 'No official tournaments yet',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        isHostedTab
                            ? 'No community-hosted ${gameLabel}tournaments are live right now. Check back soon or swipe to Gamers ID Official!'
                            : 'No Gamers ID Official ${gameLabel}tournaments are live right now. Check back soon or swipe to Hosted!',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 12.5,
                          height: 1.35,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      if (_hasMore) ...[
                        const SizedBox(height: 14),
                        OutlinedButton.icon(
                          onPressed:
                              _isLoadingMore ? null : _loadMoreTournaments,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF38BDF8),
                            side: BorderSide(
                              color: const Color(0xFF38BDF8).withOpacity(0.5),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          icon: _isLoadingMore
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Color(0xFF38BDF8),
                                  ),
                                )
                              : const Icon(Icons.refresh_rounded, size: 16),
                          label: Text(
                            _isLoadingMore
                                ? 'Loading...'
                                : 'Load More Tournaments',
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                NativeAdWidget(
                  key: ValueKey(
                    'game_tournaments_empty_native_ad_${tabKey}_${(widget.gameName ?? 'all').toLowerCase()}',
                  ),
                  matchFeedCardStyle: false,
                  margin: const EdgeInsets.only(top: 16),
                ),
              ],
            )
          : ListView.builder(
              controller: controller,
              physics: const AlwaysScrollableScrollPhysics(),
              cacheExtent: 700,
              padding: EdgeInsets.fromLTRB(
                16,
                12,
                16,
                canCreateTournament ? 92 : 24,
              ),
              itemCount: items.length + 1 + (_isLoadingMore ? 1 : 0),
              itemBuilder: (context, index) {
                if (index == 1) {
                  return NativeAdWidget(
                    key: ValueKey(
                      'game_tournaments_native_ad_${tabKey}_${(widget.gameName ?? 'all').toLowerCase()}',
                    ),
                    matchFeedCardStyle: false,
                    margin: const EdgeInsets.only(bottom: 16),
                  );
                }

                final int tournamentIndex = index == 0 ? 0 : index - 1;

                if (tournamentIndex >= items.length) {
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

                return _buildTournamentCard(
                  Map<String, dynamic>.from(items[tournamentIndex]),
                  isHostedTab: isHostedTab,
                );
              },
            ),
    );
  }

  Widget _buildTournamentCard(
    Map<String, dynamic> item, {
    required bool isHostedTab,
  }) {
    final tId = item['id'].toString();

    final format = TeamService.resolveTournamentFormat(item);
    final maxTeams = TeamService.resolveMaxSlotsForTournament(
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
    final maxSlotsHelper = _getMaxSlotsHelperText(format, maxTeams);
    final isWeeklyReward = TeamService.isWeeklyRewardTournament(item);
    final entryFeeCoins = TeamService.parseTournamentEntryFeeTotal(item);
    final entryFeeBadge = TeamService.getTournamentEntryFeeDisplayLabel(
      item,
      compact: true,
    );
    final prizeBadge = _formatPrizePoolBadge(item, formatOverride: format);

    final status =
        (item['status'] ?? 'upcoming').toString().trim().toLowerCase();
    final isCompleted = status == 'completed';
    final bool isProofSubmitted =
        _proofSubmittedTournamentIds.contains(tId) ||
            TeamService.hasTournamentWinProofUploaded(item);
    final bool isCompletedByProof = isCompleted || isProofSubmitted;
    final matchTimeUtc = _parseMatchTimeUtc(item['match_time']);
    final isEntryWindowClosed = _isWithin15MinEntryLock(item);
    final roomIdStr = (item['room_id'] ?? '').toString().trim();
    final isCancelled = (!isCompletedByProof &&
            isEntryWindowClosed &&
            roomIdStr.isEmpty &&
            currentTeams < 2 &&
            (status == 'cancelled' || currentTeams < 2)) ||
        (matchTimeUtc == null && status == 'cancelled');
    final isEntryLocked = !isCompletedByProof &&
        !isCancelled &&
        (isFull || isEntryWindowClosed);

    final bool isDuel1v1 = TeamService.isDuel1v1Format(format);
    final bool isSinglePlayerSlot =
        TeamService.isSinglePlayerSlotFormat(format);
    // Derive registration state from both server-fetched sets and session optimistic joins.
    // For 1vs1 Duel & Solo, check only individual registration so 4-player teammates are never auto-locked.
    final isRegistered = _isTournamentRegistered(
      tId,
      isSinglePlayerSlot: isSinglePlayerSlot,
    );
    final bool isPendingVerification = !isRegistered &&
        !isCompletedByProof &&
        !isCancelled &&
        _isTournamentPendingVerification(
          tId,
          isSinglePlayerSlot: isSinglePlayerSlot,
        );
    final TournamentEntryPaymentRequest? entryPaymentReq =
        _getEntryPaymentRequest(
      tId,
      isSinglePlayerSlot: isSinglePlayerSlot,
    );
    final isCurrentRegistering = _registeringTournamentId == tId;
    final int requiredAdsToJoin =
        TournamentAdGateService.resolveRequiredAdsToJoin(item);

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
              ).then((_) => _fetchTournaments(forceRefresh: true));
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
                    ? const Color(0xFFFF4655).withOpacity(0.5)
                    : isRegistered
                        ? const Color(0xFF00FF88).withOpacity(0.5)
                        : isPendingVerification
                            ? const Color(0xFFFFB020).withOpacity(0.55)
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
                    ? '🏆 REWARD TOURNAMENT'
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
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    (item['title'] ?? item['name'] ?? 'Tournament').toString(),
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (isCompleted ||
                    isProofSubmitted ||
                    isCancelled ||
                    isWeeklyReward ||
                    prizeBadge.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    child: (!isCompleted &&
                            !isProofSubmitted &&
                            !isCancelled &&
                            isWeeklyReward)
                        ? Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(20),
                              onTap: () => TournamentPrizeBreakdownModal.show(
                                context,
                                tournament: item,
                                formatOverride: format,
                              ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFD700)
                                      .withOpacity(0.16),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: const Color(0xFFFFD700)
                                        .withOpacity(0.45),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.emoji_events_rounded,
                                      size: 12.5,
                                      color: ThemeService.isDarkMode
                                          ? const Color(0xFFFFD700)
                                          : const Color(0xFFB45309),
                                    ),
                                    const SizedBox(width: 4),
                                    Flexible(
                                      child: Text(
                                        'Prize & Refunds',
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: ThemeService.isDarkMode
                                              ? const Color(0xFFFFD700)
                                              : const Color(0xFFB45309),
                                          fontWeight: FontWeight.w900,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      size: 14,
                                      color: ThemeService.isDarkMode
                                          ? const Color(0xFFFFD700)
                                          : const Color(0xFFB45309),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        : Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: isCompleted
                                  ? const Color(0xFFFFD700).withOpacity(0.15)
                                  : isProofSubmitted
                                      ? const Color(0xFFFF8A00)
                                          .withOpacity(0.15)
                                      : isCancelled
                                          ? const Color(0xFFFF4655)
                                              .withOpacity(0.15)
                                          : const Color(0xFF00FF88)
                                              .withOpacity(0.15),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: isCompleted
                                    ? const Color(0xFFFFD700).withOpacity(0.4)
                                    : isProofSubmitted
                                        ? const Color(0xFFFF8A00)
                                            .withOpacity(0.45)
                                        : isCancelled
                                            ? const Color(0xFFFF4655)
                                                .withOpacity(0.4)
                                            : const Color(0xFF00FF88)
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
                                            ? const Color(0xFFFF4655)
                                            : const Color(0xFF00FF88),
                                fontWeight: FontWeight.bold,
                                fontSize: 11.5,
                              ),
                            ),
                          ),
                  ),
                ],
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: isHostedTab
                  ? TournamentHostedByLabel(
                      hostName: _resolveHostDisplayName(item),
                    )
                  : const TournamentOfficialBadge(),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _badge(Icons.sports_esports, '$format • $slotMeaning'),
                _badge(Icons.map, (item['map_name'] ?? 'Bermuda').toString()),
                _badge(Icons.monetization_on, entryFeeBadge),
              ],
            ),
            if (TeamService.parseTournamentCustomBanner(item).isNotEmpty) ...[
              const SizedBox(height: 10),
              Builder(
                builder: (context) {
                  final String customBannerText =
                      TeamService.parseTournamentCustomBanner(item);
                  final bool isBannerRtl =
                      TeamService.containsRtlScript(customBannerText);
                  final Color bannerAccent = ThemeService.isDarkMode
                      ? const Color(0xFFFFC107)
                      : const Color(0xFFB45309);
                  return Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: bannerAccent.withOpacity(
                        ThemeService.isDarkMode ? 0.15 : 0.11,
                      ),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: bannerAccent.withOpacity(0.58),
                        width: 1.15,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: bannerAccent.withOpacity(0.18),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Icon(
                            Icons.campaign_rounded,
                            size: 15,
                            color: bannerAccent,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Directionality(
                            textDirection: isBannerRtl
                                ? ui.TextDirection.rtl
                                : ui.TextDirection.ltr,
                            child: Text(
                              customBannerText,
                              textAlign: isBannerRtl
                                  ? TextAlign.right
                                  : TextAlign.left,
                              style: TextStyle(
                                color: ThemeService.isDarkMode
                                    ? const Color(0xFFFFE082)
                                    : const Color(0xFF78350F),
                                fontSize: isBannerRtl ? 12.2 : 11.8,
                                fontWeight: FontWeight.w800,
                                height: isBannerRtl ? 1.45 : 1.32,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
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
                crossAxisAlignment: CrossAxisAlignment.start,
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
                        final String resolvedRules =
                            TeamService.resolveTournamentDisplayRules(
                          item,
                          formatOverride: format,
                        );
                        final String displayRules =
                            _formatMatchRulesForDisplay(resolvedRules);
                        final bool isRtl =
                            TeamService.containsRtlScript(displayRules);
                        return Directionality(
                          textDirection: isRtl
                              ? ui.TextDirection.rtl
                              : ui.TextDirection.ltr,
                          child: Text(
                            displayRules,
                            textDirection: isRtl
                                ? ui.TextDirection.rtl
                                : ui.TextDirection.ltr,
                            textAlign: isRtl ? TextAlign.right : TextAlign.left,
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontSize: isRtl ? 12 : 11.5,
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
                    ? (currentTeams / maxTeams).clamp(0.0, 1.0)
                    : 0,
                backgroundColor: ThemeService.border.withOpacity(0.4),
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
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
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
                          builder: (_) => TournamentDetailScreen(
                            tournament: item,
                            isRegistered: isRegistered,
                            selectedGameName: widget.gameName,
                          ),
                        ),
                      ).then((_) => _fetchTournaments(forceRefresh: true));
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
            if (!isWeeklyReward &&
                requiredAdsToJoin > 0 &&
                !isRegistered &&
                !isCompletedByProof &&
                !isCancelled) ...[
              const SizedBox(height: 12),
              TournamentAdGateCardProgress(
                tournamentId: tId,
                requiredAds: requiredAdsToJoin,
                compact: true,
                onTapWatch: (isEntryLocked || isCurrentRegistering)
                    ? null
                    : () => _registerTeam(item),
              ),
            ],
            const SizedBox(height: 14),
            ValueListenableBuilder<int>(
              valueListenable: TournamentEntryPaymentService.revisionNotifier,
              builder: (context, _, __) {
                final bool livePendingVerification = !isRegistered &&
                    !isCompletedByProof &&
                    !isCancelled &&
                    _isTournamentPendingVerification(
                      tId,
                      isSinglePlayerSlot: isSinglePlayerSlot,
                    );
                final TournamentEntryPaymentRequest? liveEntryReq =
                    _getEntryPaymentRequest(
                          tId,
                          isSinglePlayerSlot: isSinglePlayerSlot,
                        ) ??
                        entryPaymentReq;
                final Color pendingAmber = ThemeService.isDarkMode
                    ? const Color(0xFFFFB020)
                    : const Color(0xFFD97706);

                return ValueListenableBuilder<int>(
                  valueListenable: TournamentAdGateService.revisionNotifier,
                  builder: (context, _, __) {
                    final adGateProgress = requiredAdsToJoin > 0
                        ? TournamentAdGateService.getCachedProgress(
                            tournamentId: tId,
                            requiredAds: requiredAdsToJoin,
                          )
                        : null;
                    final bool isAdGatePending = !isWeeklyReward &&
                        requiredAdsToJoin > 0 &&
                        !isRegistered &&
                        !livePendingVerification &&
                        !isCompletedByProof &&
                        !isCancelled &&
                        !isEntryLocked &&
                        adGateProgress != null &&
                        !adGateProgress.isUnlocked;

                    return SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(double.infinity, 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          backgroundColor: isCompleted
                              ? const Color(0xFFFFD700)
                              : isProofSubmitted
                                  ? const Color(0xFFFF8A00).withOpacity(0.16)
                                  : isCancelled
                                      ? const Color(0xFFFF4655)
                                          .withOpacity(0.15)
                                      : isRegistered
                                          ? const Color(0xFF00FF88)
                                              .withOpacity(0.15)
                                          : livePendingVerification
                                              ? pendingAmber.withOpacity(0.16)
                                              : isEntryLocked
                                                  ? ThemeService.cardSecondary
                                                  : (isAdGatePending
                                                      ? const Color(0xFF38BDF8)
                                                      : const Color(
                                                          0xFF00FF88)),
                          foregroundColor: isCompleted
                              ? Colors.black
                              : isProofSubmitted
                                  ? const Color(0xFFFF8A00)
                                  : isCancelled
                                      ? const Color(0xFFFF4655)
                                      : isRegistered
                                          ? const Color(0xFF00FF88)
                                          : livePendingVerification
                                              ? pendingAmber
                                              : (isEntryLocked
                                                  ? ThemeService.textSecondary
                                                  : Colors.black),
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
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
                                    : livePendingVerification
                                        ? BorderSide(
                                            color: pendingAmber,
                                            width: 1.2,
                                          )
                                        : isCancelled
                                            ? const BorderSide(
                                                color: Color(0xFFFF4655),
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
                                    builder: (_) => TournamentDetailScreen(
                                      tournament: item,
                                      isRegistered: isRegistered,
                                      selectedGameName: widget.gameName,
                                    ),
                                  ),
                                ).then(
                                  (_) => _fetchTournaments(forceRefresh: true),
                                );
                              }
                            : isRegistered
                                ? () {
                                    Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) => TournamentDetailScreen(
                                          tournament: item,
                                          isRegistered: true,
                                          selectedGameName: widget.gameName,
                                        ),
                                      ),
                                    ).then(
                                      (_) =>
                                          _fetchTournaments(forceRefresh: true),
                                    );
                                  }
                                : livePendingVerification
                                    ? () => TournamentEntryPaymentSheet
                                        .showPendingStatusDialog(
                                          context,
                                          tournament: item,
                                          request: liveEntryReq,
                                        )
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
                                                : livePendingVerification
                                                    ? '⏳ Pending Verification'
                                                    : isFull
                                                        ? 'Slots Full ($currentTeams / $maxTeams)'
                                                        : isEntryWindowClosed
                                                            ? 'Entry Locked (2–3m Before Start • Match Proceeding)'
                                                            : isAdGatePending
                                                                ? 'Watch Ads to Unlock Join (${adGateProgress.clampedWatched}/$requiredAdsToJoin)'
                                                                : (isWeeklyReward
                                                                    ? (isSinglePlayerSlot
                                                                        ? (TeamService.parseTournamentEntryFeePerPlayer(item) > 0
                                                                            ? 'Join PKR ${TeamService.formatCoinCount(TeamService.parseTournamentEntryFeePerPlayer(item))}'
                                                                            : 'Join Reward Tournament (Free Entry)')
                                                                        : (entryFeeCoins > 0
                                                                            ? 'Join PKR ${TeamService.formatCoinCount(entryFeeCoins)}'
                                                                            : 'Join Reward Tournament (Free Entry)'))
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
                                          ? const Color(0xFFFF8A00)
                                          : isCancelled
                                              ? const Color(0xFFFF4655)
                                              : isRegistered
                                                  ? const Color(0xFF00FF88)
                                                  : livePendingVerification
                                                      ? pendingAmber
                                                      : (isEntryLocked
                                                          ? ThemeService
                                                              .textSecondary
                                                          : Colors.black),
                                ),
                              ),
                      ),
                    );
                  },
                );
              },
            ),
          ],
        ),
      ),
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
