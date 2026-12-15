// ===============================================================================
// TEAMS SCREEN — Adaptive Day/Night Theme with easy_localization & Live Challenge Status
// File: lib/screens/teams_screen.dart
// ===============================================================================

import "dart:convert";
import "dart:io";
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import "dart:async";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:image_picker/image_picker.dart";
import "package:intl/intl.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:cached_network_image/cached_network_image.dart";
import "../services/supabase_service.dart";
import "../services/gamer_auth_service.dart";
import "../services/network_resilience_service.dart";
import "../models/team_model.dart";
import "../models/coin_wallet_model.dart";
import "../models/live_stream_model.dart";
import "../services/team_service.dart";
import "../services/live_stream_service.dart";
import "../widgets/team_card.dart";
import "../widgets/gamer_avatar.dart";
import "../widgets/create_team_dialog.dart";
import "../widgets/end_match_dialog.dart";
import "../widgets/match_rules_dialog.dart";
import "team_matches_screen.dart";
import "team_match_room_screen.dart";
import "leaderboard_screen.dart";
import "private_match_room_screen.dart";
import "live_stream_room_screen.dart";
import "live_streams_discovery_screen.dart";
import "verification_screen.dart";
import "../services/coin_wallet_service.dart";
import "../services/notification_service.dart";
import "../services/language_service.dart";
import "../widgets/admob_banner_bar.dart";
import "../widgets/coin_or_ad_popup.dart";
import "../widgets/native_ad_widget.dart";
import "../services/theme_service.dart";
import "../constants/gamer_theme.dart";

class TeamsScreen extends StatefulWidget {
  final String? highlightTeamId;

  const TeamsScreen({
    super.key,
    this.highlightTeamId,
  });

  @override
  State<TeamsScreen> createState() => _TeamsScreenState();
}

class _TeamsScreenState extends State<TeamsScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final TeamService _teamService = TeamService();
  final LiveStreamService _liveStreamService = LiveStreamService();
  late final Stream<List<LiveStreamModel>> _activeLiveStreamsStream;
  final TextEditingController _searchController = TextEditingController();
  late TabController _tabController;

  String _selectedGameFilter = "All";
  String _selectedLiveStreamGameFilter = "All";
  String _searchQuery = "";
  final List<String> _gameFilterOptions = [
    "All",
    "Free Fire",
    "PUBG Mobile",
    "COD Mobile",
    "Valorant",
  ];

  final Set<String> _cancelledChallengeIds = {};
  final Set<String> _acceptingChallengeIds = {};
  final Set<String> _acceptedChallengeIds = {};
  final Set<String> _completedMatchIds = {};
  final Set<String> _myExtraMembershipTeamKeys = {};
  Map<String, String> _lastReadMatchTimes = {};
  int _teamsRetryKey = 0;
  static const int _teamsPageSize = 15;
  int _visibleTeamsCount = 15;
  final ScrollController _teamsScrollController = ScrollController();
  List<TeamModel>? _cachedTeams;
  List<TeamModel> _lastKnownUserTeams = const [];
  List<Map<String, dynamic>> _lastKnownActiveMatches = const [];
  List<Map<String, dynamic>> _lastKnownChallenges = const [];
  List<LiveStreamModel> _lastKnownLiveStreams = const [];
  TeamModel? _highlightedTargetTeam;
  int _lastSavedAllTeamsCount = -1;
  int _lastSavedUserTeamsCount = -1;

  Stream<List<TeamModel>>? _userTeamsStream;
  String? _userTeamsStreamUid;

  Stream<List<TeamModel>>? _teamsStream;
  String? _teamsStreamFilter;
  String? _teamsStreamQuery;
  int? _teamsStreamRetryKey;

  Stream<List<Map<String, dynamic>>>? _challengesStream;
  String? _challengesStreamTeamId;

  Stream<List<Map<String, dynamic>>>? _activeMatchesStream;
  String? _activeMatchesStreamTeamId;

  static const Color neonBlue = Color(0xFF00E5FF);
  static const Color neonCyan = Color(0xFF1877F2);

  String get _currentUid =>
      (GamerAuthService().currentUid ??
              SupabaseService.client.auth.currentUser?.id ??
              "")
          .trim();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(_onTabChanged);
    _liveStreamService.ensureRealtimeSubscriptionStarted();
    _activeLiveStreamsStream = _liveStreamService.watchActiveLiveStreams();
    unawaited(_liveStreamService.fetchActiveLiveStreams());
    _teamsScrollController.addListener(_onTeamsScroll);
    _cachedTeams = _teamService.getCachedAllTeams(
      gameFilter: _selectedGameFilter,
      searchQuery: _searchQuery,
    );
    final uid = _currentUid;
    if (uid.isNotEmpty) {
      final memUserTeams = _teamService.getCachedUserTeams(uid);
      if (memUserTeams != null && memUserTeams.isNotEmpty) {
        _lastKnownUserTeams = List<TeamModel>.from(memUserTeams);
      }
    }
    unawaited(_loadCachedTeamsFromDisk());
    NetworkResilienceService.instance.retryAllNotifier.addListener(_onGlobalRetry);
    _ensureTeamsStream();
    _loadLastReadTimes();
    _loadMyMembershipsAndTargetTeam();
  }

  void _onGlobalRetry() {
    if (mounted) {
      _handleTeamsRefresh();
      unawaited(_liveStreamService.fetchActiveLiveStreams());
    }
  }

  Future<void> _loadCachedTeamsFromDisk() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final uid = _currentUid;
      if (uid.isNotEmpty && _lastKnownUserTeams.isEmpty) {
        final rawUser = prefs.getString('cached_user_teams_v1_$uid');
        if (rawUser != null && rawUser.isNotEmpty) {
          final decoded = jsonDecode(rawUser);
          if (decoded is List) {
            final parsed = decoded
                .whereType<Map>()
                .map((e) => TeamModel.fromSupabase(Map<String, dynamic>.from(e)))
                .toList();
            if (parsed.isNotEmpty && mounted) {
              setState(() => _lastKnownUserTeams = parsed);
            }
          }
        }
      }
      if (_cachedTeams == null || _cachedTeams!.isEmpty) {
        final rawAll = prefs.getString('cached_all_teams_v1');
        if (rawAll != null && rawAll.isNotEmpty) {
          final decoded = jsonDecode(rawAll);
          if (decoded is List) {
            final parsed = decoded
                .whereType<Map>()
                .map((e) => TeamModel.fromSupabase(Map<String, dynamic>.from(e)))
                .toList();
            if (parsed.isNotEmpty && mounted) {
              setState(() => _cachedTeams = parsed);
            }
          }
        }
      }
    } catch (_) {}
  }

  void _scheduleSaveAllTeamsToDisk(List<TeamModel> teams) {
    if (teams.isEmpty || _selectedGameFilter != "All" || _searchQuery.trim().isNotEmpty) {
      return;
    }
    if (teams.length == _lastSavedAllTeamsCount) return;
    _lastSavedAllTeamsCount = teams.length;
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final capped = teams.take(40).map((t) => t.toCacheMap()).toList();
        await prefs.setString('cached_all_teams_v1', jsonEncode(capped));
      } catch (_) {}
    }());
  }

  void _scheduleSaveUserTeamsToDisk(String uid, List<TeamModel> teams) {
    if (uid.isEmpty || teams.isEmpty) return;
    if (teams.length == _lastSavedUserTeamsCount) return;
    _lastSavedUserTeamsCount = teams.length;
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          'cached_user_teams_v1_$uid',
          jsonEncode(teams.map((t) => t.toCacheMap()).toList()),
        );
      } catch (_) {}
    }());
  }

  void _onTabChanged() {
    if (_tabController.indexIsChanging) return;
    if (_tabController.index == 1) {
      _liveStreamService.ensureRealtimeSubscriptionStarted();
      unawaited(_liveStreamService.fetchActiveLiveStreams());
    } else if (_tabController.index == 0 && mounted) {
      // Ensure the Teams stream and cached list remain alive & freshly rendered
      // whenever returning from the Live tab.
      final memCached = _teamService.getCachedAllTeams(
        gameFilter: _selectedGameFilter,
        searchQuery: _searchQuery,
      );
      if (memCached != null && memCached.isNotEmpty) {
        _cachedTeams = memCached;
      }
      if (_teamsStream == null ||
          (_cachedTeams == null || _cachedTeams!.isEmpty)) {
        _teamsStream = _teamService.getTeamsStream(
          gameFilter: _selectedGameFilter,
          searchQuery: _searchQuery,
        );
      }
      setState(() {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _liveStreamService.ensureRealtimeSubscriptionStarted();
      unawaited(_liveStreamService.fetchActiveLiveStreams());
    }
  }

  void _onTeamsScroll() {
    if (!_teamsScrollController.hasClients ||
        _teamsScrollController.positions.length != 1) {
      return;
    }
    final pos = _teamsScrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 250) {
      setState(() {
        _visibleTeamsCount += _teamsPageSize;
      });
    }
  }

  void _ensureUserTeamsStream(String uid) {
    if (_userTeamsStream == null || _userTeamsStreamUid != uid) {
      _userTeamsStreamUid = uid;
      _userTeamsStream = uid.isNotEmpty
          ? _teamService.getUserTeamsStream(uid)
          : Stream.value(const <TeamModel>[]);
    }
  }

  void _ensureTeamsStream() {
    if (_teamsStream == null ||
        _teamsStreamFilter != _selectedGameFilter ||
        _teamsStreamQuery != _searchQuery ||
        _teamsStreamRetryKey != _teamsRetryKey) {
      _teamsStreamFilter = _selectedGameFilter;
      _teamsStreamQuery = _searchQuery;
      _teamsStreamRetryKey = _teamsRetryKey;
      final immediateCached = _teamService.getCachedAllTeams(
        gameFilter: _selectedGameFilter,
        searchQuery: _searchQuery,
      );
      if (immediateCached != null && immediateCached.isNotEmpty) {
        _cachedTeams = immediateCached;
      }
      _teamsStream = _teamService.getTeamsStream(
        gameFilter: _selectedGameFilter,
        searchQuery: _searchQuery,
      );
    }
  }

  void _ensureChallengesStream(String myTeamId) {
    if (_challengesStream == null || _challengesStreamTeamId != myTeamId) {
      _challengesStreamTeamId = myTeamId;
      _challengesStream = myTeamId.isNotEmpty
          ? SupabaseService.client
              .from("challenges")
              .stream(primaryKey: ["id"]).asBroadcastStream()
          : Stream.value(const <Map<String, dynamic>>[]);
    }
  }

  void _ensureActiveMatchesStream(String myTeamId) {
    if (_activeMatchesStream == null || _activeMatchesStreamTeamId != myTeamId) {
      _activeMatchesStreamTeamId = myTeamId;
      _activeMatchesStream = myTeamId.isNotEmpty
          ? SupabaseService.client
              .from("active_matches")
              .stream(primaryKey: ["id"]).asBroadcastStream()
          : Stream.value(const <Map<String, dynamic>>[]);
    }
  }

  @override
  void didUpdateWidget(covariant TeamsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.highlightTeamId != widget.highlightTeamId) {
      _loadMyMembershipsAndTargetTeam();
    }
  }

  Future<void> _loadMyMembershipsAndTargetTeam() async {
    final uid = _currentUid;
    if (uid.isNotEmpty) {
      final userUuid = SupabaseService.toUuid(uid);
      final foundKeys = <String>{};
      try {
        final memRows = await SupabaseService.client
            .from("team_members")
            .select("team_id")
            .or("user_id.eq.$userUuid,user_id.eq.$uid")
            .timeout(const Duration(seconds: 8));
        for (final r in memRows) {
          final tid = (r["team_id"] ?? "").toString().trim();
          if (tid.isNotEmpty) {
            foundKeys.add(tid.toLowerCase());
            foundKeys.add(SupabaseService.toUuid(tid).toLowerCase());
          }
        }
      } catch (_) {}

      if (TeamService.hasSquadMembersTable) {
        try {
          final squadRows = await SupabaseService.client
              .from("squad_members")
              .select("team_id, squad_id")
              .or("user_id.eq.$userUuid,user_id.eq.$uid")
              .timeout(const Duration(seconds: 8));
          for (final r in squadRows) {
            final tid = (r["team_id"] ?? r["squad_id"] ?? "").toString().trim();
            if (tid.isNotEmpty) {
              foundKeys.add(tid.toLowerCase());
              foundKeys.add(SupabaseService.toUuid(tid).toLowerCase());
            }
          }
        } catch (e) {
          final err = e.toString().toLowerCase();
          if (err.contains('42p01') ||
              err.contains('pgrst205') ||
              err.contains('does not exist')) {
            TeamService.markSquadMembersTableMissing();
          }
        }
      }

      if (mounted && foundKeys.isNotEmpty) {
        setState(() {
          _myExtraMembershipTeamKeys.addAll(foundKeys);
        });
      }
    }

    final targetId = (widget.highlightTeamId ?? "").trim();
    if (targetId.isNotEmpty) {
      try {
        final t = await _teamService
            .getTeam(targetId)
            .timeout(const Duration(seconds: 8));
        if (mounted && t != null) {
          setState(() {
            _highlightedTargetTeam = t;
          });
        }
      } catch (_) {}
    }
  }

  bool _matchesActiveFilterAndSearch(TeamModel team) {
    if (_selectedGameFilter.isNotEmpty && _selectedGameFilter != "All") {
      if (!TeamService.matchesGameName(team.game, _selectedGameFilter)) {
        return false;
      }
    }
    if (_searchQuery.trim().isNotEmpty) {
      final q = _searchQuery.trim().toLowerCase();
      final name = team.name.toLowerCase();
      final tag = team.tag.toLowerCase();
      if (!name.contains(q) && !tag.contains(q)) {
        return false;
      }
    }
    return true;
  }

  bool _isSameTeamId(String a, String b) {
    final cleanA = a.trim().toLowerCase();
    final cleanB = b.trim().toLowerCase();
    if (cleanA.isEmpty || cleanB.isEmpty) return false;
    if (cleanA == cleanB) return true;
    try {
      return SupabaseService.toUuid(cleanA).toLowerCase() ==
          SupabaseService.toUuid(cleanB).toLowerCase();
    } catch (_) {
      return false;
    }
  }

  bool _isUserInTeam(
    TeamModel team,
    String currentUserId,
    Set<String> userTeamKeys,
  ) {
    if (currentUserId.isEmpty) return false;
    if (team.isLeader(currentUserId) || team.isMember(currentUserId)) {
      return true;
    }
    final tidLower = team.id.trim().toLowerCase();
    if (tidLower.isEmpty) return false;
    final tidUuidLower = SupabaseService.toUuid(tidLower).toLowerCase();
    return userTeamKeys.contains(tidLower) ||
        userTeamKeys.contains(tidUuidLower) ||
        _myExtraMembershipTeamKeys.contains(tidLower) ||
        _myExtraMembershipTeamKeys.contains(tidUuidLower);
  }

  Future<void> _loadLastReadTimes() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keys =
          prefs.getKeys().where((k) => k.startsWith("last_read_match_"));
      final map = <String, String>{};
      for (final k in keys) {
        final mId = k.replaceFirst("last_read_match_", "");
        final v = prefs.getString(k);
        if (v != null) map[mId] = v;
      }
      if (mounted) setState(() => _lastReadMatchTimes = map);
    } catch (_) {}
  }

  @override
  void dispose() {
    NetworkResilienceService.instance.retryAllNotifier.removeListener(_onGlobalRetry);
    WidgetsBinding.instance.removeObserver(this);
    _tabController.removeListener(_onTabChanged);
    _teamsScrollController.dispose();
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _handleTeamsRefresh() {
    _teamService.invalidateAllTeamsCache();
    _loadMyMembershipsAndTargetTeam();
    if (mounted) {
      setState(() {
        _visibleTeamsCount = _teamsPageSize;
        _teamsRetryKey++;
        _ensureTeamsStream();
      });
    }
  }

  void _showCoinRequirementDialog({
    required String title,
    required String message,
  }) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: ThemeService.border),
        ),
        title: Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              color: Color(0xFFFFB800),
              size: 26,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          message,
          style: TextStyle(
            color: ThemeService.textSecondary,
            fontSize: 13.5,
            height: 1.4,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              'OK',
              style: TextStyle(color: neonCyan, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  void _showProofImageDialog(BuildContext context, String imageUrl) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: ThemeService.border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                'match_proof_title'.tr(),
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              trailing: IconButton(
                icon: Icon(Icons.close, color: ThemeService.textSecondary),
                onPressed: () => Navigator.pop(ctx),
              ),
            ),
            InteractiveViewer(
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(16),
                ),
                child: CachedNetworkImage(
                  imageUrl: imageUrl,
                  fit: BoxFit.contain,
                  placeholder: (_, __) => const SizedBox(
                    height: 180,
                    child: Center(
                      child: CircularProgressIndicator(color: neonBlue),
                    ),
                  ),
                  errorWidget: (_, __, ___) => SizedBox(
                    height: 180,
                    child: Center(
                      child: Icon(
                        Icons.broken_image,
                        color: ThemeService.textSecondary,
                      ),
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

  Future<void> _handleAcceptChallenge({
    required String challengeId,
    required String fromTeamId,
    required String toTeamId,
    Map<String, dynamic>? challengeData,
  }) async {
    final cId = challengeId.trim();
    if (_acceptingChallengeIds.contains(cId)) return;
    setState(() => _acceptingChallengeIds.add(cId));

    try {
      final targetChallengeId = challengeData?["id"]?.toString() ?? cId;
      bool rpcSuccess = false;
      try {
        await SupabaseService.client.rpc(
          "accept_challenge_safe",
          params: {"p_challenge_id": targetChallengeId},
        );
        rpcSuccess = true;
      } catch (rpcErr) {
        debugPrint("[TeamsScreen] accept_challenge_safe RPC notice: $rpcErr");
      }

      if (!rpcSuccess) {
        await SupabaseService.client
            .from("challenges")
            .update({"status": "accepted"})
            .eq("id", targetChallengeId);

        final t1 = (challengeData?["from_team_id"] ?? fromTeamId).toString();
        final t2 = (challengeData?["to_team_id"] ?? toTeamId).toString();
        final t1Uuid = SupabaseService.toUuid(t1);
        final t2Uuid = SupabaseService.toUuid(t2);

        final startTime = DateTime.now().toUtc().toIso8601String();
        try {
          await SupabaseService.client.from("active_matches").insert({
            "team1_id": t1Uuid,
            "team2_id": t2Uuid,
            "status": "active",
            "start_time": startTime,
            "created_at": startTime,
          }).select().maybeSingle();
        } catch (fallbackErr) {
          debugPrint("[TeamsScreen] Match insert fallback failed: $fallbackErr");
        }
      }

      if (mounted) {
        setState(() => _acceptedChallengeIds.add(cId));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Match started live! ⚡'),
            backgroundColor: Color(0xFF2E7D32),
            duration: Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      debugPrint("[TeamsScreen] Error accepting challenge: $e");
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Error: $e"),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _acceptingChallengeIds.remove(cId));
    }
  }

  Future<void> _handleRejectChallenge(String challengeId) async {
    final cId = challengeId.trim();
    setState(() => _acceptedChallengeIds.add(cId));
    try {
      await SupabaseService.client
          .from("challenges")
          .update({"status": "rejected"})
          .eq("id", cId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Challenge rejected')),
        );
      }
    } catch (e) {
      debugPrint("[TeamsScreen] Error rejecting challenge: $e");
    }
  }

  Future<void> _handleCancelChallenge(String challengeId) async {
    setState(() => _cancelledChallengeIds.add(challengeId));
    try {
      await SupabaseService.client
          .from("challenges")
          .delete()
          .eq("id", challengeId);
      await Future.delayed(const Duration(milliseconds: 500));
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint("[TeamsScreen] Error cancelling challenge: $e");
    }
  }

  void _openCreateTeamDialog() async {
    final currentUid = _currentUid;
    if (currentUid.isNotEmpty) {
      final wallet = await CoinWalletService().getOrCreateWallet(currentUid);
      if (wallet.coins < 1000) {
        _showCoinRequirementDialog(
          title: 'dialog_insufficient_balance_title'.tr(),
          message: 'dialog_team_create_balance_msg'.tr(
            namedArgs: {'coins': '${wallet.coins}'},
          ),
        );
        return;
      }
    }

    await CoinOrAdPopup.show(
      context: context,
      actionName: "Team Create",
      onConfirm: () async {
        final created = await CreateTeamDialog.show(context);
        if (created == true && mounted) _handleTeamsRefresh();
      },
    );
  }

  List<Map<String, dynamic>> _filterMyActiveMatches(
    List<Map<String, dynamic>> rawList,
    String myTeamId,
    String myTeamUuid,
  ) {
    final sortedList = List<Map<String, dynamic>>.from(rawList);
    sortedList.sort(
      (a, b) => (b["created_at"] ?? "")
          .toString()
          .compareTo((a["created_at"] ?? "").toString()),
    );

    final Map<String, Map<String, dynamic>> dedupMap = {};
    for (final m in sortedList) {
      final id = m["id"]?.toString() ?? "";
      if (id.isNotEmpty && !dedupMap.containsKey(id)) dedupMap[id] = m;
    }

    return dedupMap.values.where((m) {
      final status = (m["status"] ?? "").toString().toLowerCase();
      if (status != "active" &&
          status != "under_review" &&
          status != "rejected") {
        return false;
      }
      if (_completedMatchIds.contains(m["id"]?.toString())) return false;

      final List<String> pList = [];
      final participants = m["participants"];
      if (participants is List) {
        for (final p in participants) {
          if (p != null) pList.add(p.toString().toLowerCase());
        }
      }
      pList.add((m["team1_id"] ?? "").toString().toLowerCase());
      pList.add((m["team2_id"] ?? "").toString().toLowerCase());

      final myIdLower = myTeamId.toLowerCase();
      final myUuidLower = myTeamUuid.toLowerCase();
      return pList.any(
        (p) =>
            (myIdLower.isNotEmpty &&
                (p == myIdLower || p.contains(myIdLower))) ||
            (myUuidLower.isNotEmpty &&
                (p == myUuidLower || p.contains(myUuidLower))),
      );
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final currentUid = _currentUid;
    _ensureUserTeamsStream(currentUid);

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return StreamBuilder<List<TeamModel>>(
          stream: _userTeamsStream,
          initialData: currentUid.isNotEmpty
              ? (_teamService.getCachedUserTeams(currentUid) ??
                  (_lastKnownUserTeams.isNotEmpty ? _lastKnownUserTeams : null))
              : const <TeamModel>[],
          builder: (context, userTeamsSnap) {
            if (userTeamsSnap.hasData &&
                userTeamsSnap.data != null &&
                userTeamsSnap.data!.isNotEmpty) {
              _lastKnownUserTeams = userTeamsSnap.data!;
              _scheduleSaveUserTeamsToDisk(currentUid, userTeamsSnap.data!);
            }
            final List<TeamModel> userTeams;
            if (userTeamsSnap.hasData &&
                userTeamsSnap.data != null &&
                (userTeamsSnap.data!.isNotEmpty || _lastKnownUserTeams.isEmpty)) {
              userTeams = userTeamsSnap.data!;
            } else if (currentUid.isNotEmpty) {
              userTeams = _teamService.getCachedUserTeams(currentUid) ??
                  _lastKnownUserTeams;
            } else {
              userTeams = const <TeamModel>[];
            }
            final myLeaderTeams =
                userTeams.where((t) => t.isLeader(currentUid)).toList();
            final myTeam = myLeaderTeams.isNotEmpty
                ? myLeaderTeams.first
                : (userTeams.isNotEmpty ? userTeams.first : null);
            final String myTeamId = myTeam?.id ?? "";
            final String myTeamName = myTeam?.name ?? "";
            final String myTeamUuid =
                myTeamId.isNotEmpty ? SupabaseService.toUuid(myTeamId) : "";

            _ensureActiveMatchesStream(myTeamId);

            return StreamBuilder<CoinWallet>(
              stream: currentUid.isNotEmpty
                  ? CoinWalletService().walletStream(currentUid)
                  : Stream.value(
                      const CoinWallet(userId: 'guest', coins: 1000),
                    ),
              builder: (context, walletSnap) {
                return StreamBuilder<List<Map<String, dynamic>>>(
                  stream: _activeMatchesStream,
                  builder: (context, matchSnap) {
                    if (matchSnap.hasData && matchSnap.data != null) {
                      _lastKnownActiveMatches = matchSnap.data!;
                    }
                    final rawMatches = matchSnap.hasError
                        ? _lastKnownActiveMatches
                        : (matchSnap.data ?? _lastKnownActiveMatches);
                    final myActiveMatches = _filterMyActiveMatches(
                      rawMatches,
                      myTeamId,
                      myTeamUuid,
                    );
                    return StreamBuilder<List<LiveStreamModel>>(
                      stream: _activeLiveStreamsStream,
                      initialData: _liveStreamService
                          .sanitizeAndDeduplicateLiveStreams(
                        _liveStreamService.activeStreamsNotifier.value,
                      ),
                      builder: (context, liveStreamsSnap) {
                        if (liveStreamsSnap.hasData &&
                            liveStreamsSnap.data != null) {
                          _lastKnownLiveStreams = liveStreamsSnap.data!;
                        }
                        final rawLiveStreams = liveStreamsSnap.hasError
                            ? _lastKnownLiveStreams
                            : (liveStreamsSnap.data ??
                                (_lastKnownLiveStreams.isNotEmpty
                                    ? _lastKnownLiveStreams
                                    : _liveStreamService
                                        .activeStreamsNotifier.value));
                        final activeLiveStreams = _liveStreamService
                            .sanitizeAndDeduplicateLiveStreams(rawLiveStreams);
                        final bool hasActiveLiveStream =
                            activeLiveStreams.isNotEmpty;
                        final liveCount =
                            myActiveMatches.length + activeLiveStreams.length;
                        final bool showStandaloneBanner =
                            ModalRoute.of(context)?.canPop == true;

                        return Scaffold(
                          backgroundColor: ThemeService.bg,
                          appBar: AppBar(
                            backgroundColor: ThemeService.appBarBg,
                            elevation: 0,
                            iconTheme: IconThemeData(
                              color: ThemeService.textPrimary,
                            ),
                            title: Text(
                              'nav_teams'.tr(),
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.w900,
                                fontSize: 24,
                                letterSpacing: 0.5,
                              ),
                            ),
                            actions: [
                              IconButton(
                                tooltip: "Leaderboard",
                                icon: const Icon(
                                  Icons.emoji_events_rounded,
                                  color: neonCyan,
                                  size: 26,
                                ),
                                onPressed: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => const LeaderboardScreen(),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            bottom: PreferredSize(
                              preferredSize: const Size.fromHeight(44),
                              child: Container(
                                alignment: Alignment.centerLeft,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 16),
                                child: TabBar(
                                  controller: _tabController,
                                  isScrollable: true,
                                  indicatorColor: neonCyan,
                                  indicatorWeight: 3,
                                  labelColor: neonCyan,
                                  unselectedLabelColor:
                                      ThemeService.textSecondary,
                                  labelStyle: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15,
                                  ),
                                  tabs: [
                                    Tab(text: 'tab_teams'.tr()),
                                    Tab(
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (hasActiveLiveStream) ...[
                                            const _PulsingLiveDot(),
                                            const SizedBox(width: 6),
                                          ],
                                          Text('tab_live'.tr()),
                                          if (liveCount > 0) ...[
                                            const SizedBox(width: 6),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 1.5,
                                              ),
                                              decoration: BoxDecoration(
                                                color: hasActiveLiveStream
                                                    ? const Color(0xFFFF2D55)
                                                    : neonCyan
                                                        .withOpacity(0.18),
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                              ),
                                              child: Text(
                                                '$liveCount',
                                                style: TextStyle(
                                                  color: hasActiveLiveStream
                                                      ? Colors.white
                                                      : neonCyan,
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w900,
                                                  height: 1.1,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          body: TabBarView(
                            controller: _tabController,
                            children: [
                              _KeepAliveTabPage(
                                key: const ValueKey('teams_tab_keep_alive'),
                                child: _buildTeamsTab(
                                  userTeams: userTeams,
                                  myTeamId: myTeamId,
                                  myTeamUuid: myTeamUuid,
                                  myTeamName: myTeamName,
                                ),
                              ),
                              _KeepAliveTabPage(
                                key: const ValueKey('live_tab_keep_alive'),
                                child: _buildLiveMatchesTab(
                                  myActiveMatches: myActiveMatches,
                                  activeLiveStreams: activeLiveStreams,
                                  myTeamId: myTeamId,
                                  myTeamUuid: myTeamUuid,
                                  myTeamName: myTeamName,
                                ),
                              ),
                            ],
                          ),
                          bottomNavigationBar: showStandaloneBanner
                              ? const AdMobBannerBar(
                                  respectBottomSafeArea: true,
                                )
                              : null,
                        );
                      },
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildTeamsTab({
    required List<TeamModel> userTeams,
    required String myTeamId,
    required String myTeamUuid,
    required String myTeamName,
  }) {
    final currentUserId = _currentUid;
    final targetHighlightId = (widget.highlightTeamId ?? "").trim();

    final Set<String> userTeamKeys = {..._myExtraMembershipTeamKeys};
    for (final ut in userTeams) {
      final tid = ut.id.trim();
      if (tid.isNotEmpty) {
        userTeamKeys.add(tid.toLowerCase());
        userTeamKeys.add(SupabaseService.toUuid(tid).toLowerCase());
      }
    }
    if (myTeamId.isNotEmpty) {
      userTeamKeys.add(myTeamId.toLowerCase());
      if (myTeamUuid.isNotEmpty) {
        userTeamKeys.add(myTeamUuid.toLowerCase());
      }
    }

    return Column(
      children: [
        // Search Bar & Create Team Button
        Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          color: ThemeService.bg,
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Container(
                      height: 40,
                      decoration: BoxDecoration(
                        color: ThemeService.card,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: ThemeService.border),
                      ),
                      child: TextField(
                        controller: _searchController,
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 13,
                        ),
                        decoration: InputDecoration(
                          hintText: 'search_teams_hint'.tr(),
                          hintStyle: TextStyle(
                            color: ThemeService.textSecondary.withOpacity(0.7),
                            fontSize: 12,
                          ),
                          prefixIcon: Icon(
                            Icons.search,
                            size: 18,
                            color: ThemeService.textSecondary,
                          ),
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  icon: Icon(
                                    Icons.clear,
                                    size: 16,
                                    color: ThemeService.textSecondary,
                                  ),
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() {
                                      _searchQuery = "";
                                      _ensureTeamsStream();
                                    });
                                  },
                                )
                              : null,
                          border: InputBorder.none,
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 10),
                        ),
                        onChanged: (val) => setState(() {
                          _searchQuery = val.trim();
                          _ensureTeamsStream();
                        }),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: _openCreateTeamDialog,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: neonCyan,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      minimumSize: const Size(0, 40),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                      elevation: 2,
                    ),
                    icon: const Icon(Icons.add_rounded, size: 16),
                    label: Text(
                      'btn_create_team'.tr(),
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Filter Chips
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: _gameFilterOptions.map((game) {
                    final isSel = _selectedGameFilter == game;
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        label: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (isSel) ...[
                              const Icon(
                                Icons.check,
                                size: 13,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 3),
                            ],
                            Text(
                              game,
                              style: TextStyle(
                                color: isSel
                                    ? Colors.white
                                    : ThemeService.textSecondary,
                                fontWeight:
                                    isSel ? FontWeight.bold : FontWeight.w600,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                        selected: isSel,
                        selectedColor: neonCyan,
                        backgroundColor: ThemeService.card,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        side: BorderSide(
                          color: isSel ? neonCyan : ThemeService.border,
                        ),
                        onSelected: (val) {
                          if (val) {
                            setState(() {
                              _selectedGameFilter = game;
                              _ensureTeamsStream();
                            });
                          }
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        ),

        // Teams List Stream with Live Pending Challenges
        Expanded(
          child: Builder(
            builder: (context) {
              _ensureChallengesStream(myTeamId);
              _ensureTeamsStream();

              return StreamBuilder<List<Map<String, dynamic>>>(
                stream: _challengesStream,
                initialData: _lastKnownChallenges,
                builder: (context, challengesSnap) {
                  if (challengesSnap.hasData && challengesSnap.data != null) {
                    _lastKnownChallenges = challengesSnap.data!;
                  }
                  final allChallenges = challengesSnap.hasError
                      ? _lastKnownChallenges
                      : (challengesSnap.data ?? _lastKnownChallenges);

                  return StreamBuilder<List<TeamModel>>(
                    stream: _teamsStream,
                    initialData: _teamService.getCachedAllTeams(
                          gameFilter: _selectedGameFilter,
                          searchQuery: _searchQuery,
                        ) ??
                        _cachedTeams,
                    builder: (context, snapshot) {
                      if (snapshot.hasData &&
                          snapshot.data != null &&
                          (snapshot.data!.isNotEmpty ||
                              (_cachedTeams == null || _cachedTeams!.isEmpty))) {
                        _cachedTeams = snapshot.data;
                        _scheduleSaveAllTeamsToDisk(snapshot.data!);
                      }

                      final teams = (snapshot.hasData &&
                              snapshot.data != null &&
                              snapshot.data!.isNotEmpty)
                          ? snapshot.data
                          : (_teamService.getCachedAllTeams(
                                gameFilter: _selectedGameFilter,
                                searchQuery: _searchQuery,
                              ) ??
                              _cachedTeams ??
                              snapshot.data);

                      if (teams == null &&
                          userTeams.isEmpty &&
                          (snapshot.connectionState ==
                                  ConnectionState.waiting ||
                              (!snapshot.hasData && !snapshot.hasError))) {
                        return const Center(
                          child: CircularProgressIndicator(color: neonCyan),
                        );
                      }

                  // Merge user's own teams + notification target team + stream teams without duplicates
                  final List<TeamModel> mergedTeams = [];
                  final Set<String> seenTeamIds = {};

                  void addUniqueTeam(TeamModel t) {
                    final rawId = t.id.trim();
                    if (rawId.isEmpty) return;
                    if (!_matchesActiveFilterAndSearch(t)) return;
                    final lower = rawId.toLowerCase();
                    final uuidLower =
                        SupabaseService.toUuid(rawId).toLowerCase();
                    if (seenTeamIds.contains(lower) ||
                        seenTeamIds.contains(uuidLower)) {
                      return;
                    }
                    seenTeamIds.add(lower);
                    seenTeamIds.add(uuidLower);
                    mergedTeams.add(t);
                  }

                  for (final ut in userTeams) {
                    addUniqueTeam(ut);
                  }
                  if (_highlightedTargetTeam != null) {
                    addUniqueTeam(_highlightedTargetTeam!);
                  }
                  for (final st in (teams ?? const <TeamModel>[])) {
                    addUniqueTeam(st);
                  }

                  if (mergedTeams.isEmpty) {
                    return Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.shield_rounded,
                            size: 44,
                            color: ThemeService.textSecondary.withOpacity(0.4),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'no_teams_found_title'.tr(),
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'no_teams_found_desc'.tr(),
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 14),
                          ElevatedButton.icon(
                            onPressed: _openCreateTeamDialog,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: neonCyan,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            icon: const Icon(
                              Icons.add,
                              color: Colors.white,
                              size: 16,
                            ),
                            label: Text(
                              'btn_create_team'.tr(),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }

                  // Priority Sorting:
                  // 1. Teams where the logged-in user is a member or leader appear at the very top
                  //    (with any notification target team first, then leader teams, then member teams).
                  // 2. If entering from a notification for another team (targetHighlightId), place it right after user's teams.
                  // 3. Remaining teams keep their order.
                  final sortedTeams = List<TeamModel>.from(mergedTeams)
                    ..sort((a, b) {
                      final bool aIsMyTeam =
                          _isUserInTeam(a, currentUserId, userTeamKeys);
                      final bool bIsMyTeam =
                          _isUserInTeam(b, currentUserId, userTeamKeys);
                      final bool aIsTarget = targetHighlightId.isNotEmpty &&
                          _isSameTeamId(a.id, targetHighlightId);
                      final bool bIsTarget = targetHighlightId.isNotEmpty &&
                          _isSameTeamId(b.id, targetHighlightId);

                      if (aIsMyTeam && !bIsMyTeam) return -1;
                      if (!aIsMyTeam && bIsMyTeam) return 1;

                      if (aIsMyTeam && bIsMyTeam) {
                        if (aIsTarget && !bIsTarget) return -1;
                        if (!aIsTarget && bIsTarget) return 1;
                        final bool aIsLeader = currentUserId.isNotEmpty &&
                            a.isLeader(currentUserId);
                        final bool bIsLeader = currentUserId.isNotEmpty &&
                            b.isLeader(currentUserId);
                        if (aIsLeader && !bIsLeader) return -1;
                        if (!aIsLeader && bIsLeader) return 1;
                      }

                      if (aIsTarget && !bIsTarget) return -1;
                      if (!aIsTarget && bIsTarget) return 1;
                      return 0;
                    });

                  final int visibleTeamCount =
                      sortedTeams.length < _visibleTeamsCount
                          ? sortedTeams.length
                          : _visibleTeamsCount;

                  return RefreshIndicator(
                    onRefresh: () async => _handleTeamsRefresh(),
                    color: neonCyan,
                    backgroundColor: ThemeService.card,
                    child: ListView.builder(
                      key: const PageStorageKey<String>('teams_tab_list_view'),
                      controller: _teamsScrollController,
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 4,
                      ),
                      itemCount: visibleTeamCount,
                      itemBuilder: (context, index) {
                        final team = sortedTeams[index];
                        final bool isUserTeam =
                            _isUserInTeam(team, currentUserId, userTeamKeys);
                        final bool isTargetTeam = targetHighlightId.isNotEmpty &&
                            _isSameTeamId(team.id, targetHighlightId);

                        Map<String, dynamic>? pendingChallenge;
                        if (myTeamId.isNotEmpty && allChallenges.isNotEmpty) {
                          final myIdLower = myTeamId.toLowerCase();
                          final myUuidLower = myTeamUuid.toLowerCase();
                          final oppIdLower = team.id.toLowerCase();
                          final oppUuidLower =
                              SupabaseService.toUuid(team.id).toLowerCase();

                          for (final c in allChallenges) {
                            final cId = c["id"]?.toString() ?? "";
                            if (_cancelledChallengeIds.contains(cId)) continue;

                            final status =
                                (c["status"] ?? "").toString().toLowerCase();
                            if (status != "pending") continue;

                            final fromId = (c["from_team_id"] ?? "")
                                .toString()
                                .toLowerCase();
                            final toId = (c["to_team_id"] ?? "")
                                .toString()
                                .toLowerCase();

                            final isFromMe =
                                fromId == myIdLower || fromId == myUuidLower;
                            final isToOpp =
                                toId == oppIdLower || toId == oppUuidLower;

                            final isFromOpp =
                                fromId == oppIdLower || fromId == oppUuidLower;
                            final isToMe =
                                toId == myIdLower || toId == myUuidLower;

                            if ((isFromMe && isToOpp) ||
                                (isFromOpp && isToMe)) {
                              pendingChallenge = c;
                              break;
                            }
                          }
                        }

                        return TeamCard(
                          key: ValueKey(
                            "team_card_${team.id}_${isUserTeam}_$isTargetTeam",
                          ),
                          team: team,
                          myTeamId: myTeamId,
                          myTeamName: myTeamName,
                          isUserTeam: isUserTeam,
                          isHighlightedTarget: isTargetTeam,
                          pendingChallenge: pendingChallenge,
                          onCancelChallenge: _handleCancelChallenge,
                        );
                      },
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    ),
  ],
);
  }

  Future<void> _openWatchLiveStream(LiveStreamModel stream) async {
    if (!stream.isLive ||
        stream.status.trim().toLowerCase() != 'live' ||
        _liveStreamService.isStreamEnded(stream.id)) {
      _liveStreamService.markStreamEndedLocally(stream.id);
      if (mounted) setState(() {});
      return;
    }

    final currentUid = _liveStreamService.currentUserId;
    final isOwnStream =
        currentUid.isNotEmpty && currentUid == stream.hostId;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => LiveStreamRoomScreen(
          isHost: isOwnStream,
          initialStream: stream,
        ),
      ),
    );
    await _liveStreamService.fetchActiveLiveStreams();
    if (mounted) setState(() {});
  }

  Widget _buildLiveMatchesTab({
    required List<Map<String, dynamic>> myActiveMatches,
    required List<LiveStreamModel> activeLiveStreams,
    required String myTeamId,
    required String myTeamUuid,
    required String myTeamName,
  }) {
    final List<String> liveFilters = [
      'All',
      ...LiveStreamService.streamGameCategories,
    ];
    final List<LiveStreamModel> strictlyLiveStreams =
        _liveStreamService.sanitizeAndDeduplicateLiveStreams(activeLiveStreams);
    final List<LiveStreamModel> filteredStreams =
        _selectedLiveStreamGameFilter == 'All'
            ? strictlyLiveStreams
            : strictlyLiveStreams
                .where(
                  (s) =>
                      s.gameName.toLowerCase() ==
                      _selectedLiveStreamGameFilter.toLowerCase(),
                )
                .toList();
    final bool isVerifiedHost = _liveStreamService.isCurrentUserVerifiedCached;

    return RefreshIndicator(
      color: const Color(0xFFFF2D55),
      backgroundColor: ThemeService.card,
      onRefresh: () async {
        await _liveStreamService.fetchActiveLiveStreams();
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(
          parent: BouncingScrollPhysics(),
        ),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 20),
        children: [
          // 1. Go Live Studio Banner (Verified Blue Tick Host Gate)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: ThemeService.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: const Color(0xFFFF2D55).withOpacity(0.5),
                width: 1.2,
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
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF2D55),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.sensors_rounded,
                            color: Colors.white,
                            size: 12,
                          ),
                          SizedBox(width: 4),
                          Text(
                            'LIVE STUDIO',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 9.5,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        strictlyLiveStreams.isEmpty
                            ? 'Live Gaming Broadcasts'
                            : '${strictlyLiveStreams.length} Active Live ${strictlyLiveStreams.length == 1 ? 'Stream' : 'Streams'}',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.w900,
                          fontSize: 14,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFF2D55),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        minimumSize: const Size(0, 32),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      onPressed: () => openVerifiedGoLiveStudio(context),
                      icon: const Icon(Icons.videocam_rounded, size: 15),
                      label: const Text(
                        'Go Live',
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(
                      Icons.verified_rounded,
                      color: Color(0xFF1877F2),
                      size: 15,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        isVerifiedHost
                            ? 'Your Verified (Blue Tick) account can host live streams anytime!'
                            : 'Verified (Blue Tick) accounts can host live streams • Everyone can watch & chat live.',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (!isVerifiedHost)
                      TextButton(
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const VerificationScreen(),
                            ),
                          );
                        },
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text(
                          'Get Blue Tick',
                          style: TextStyle(
                            color: Color(0xFF1877F2),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),

          // 2. Active Team Battle Rooms (if user's team has an active match)
          if (myActiveMatches.isNotEmpty) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                const Icon(
                  Icons.local_fire_department_rounded,
                  color: Color(0xFFFF4655),
                  size: 18,
                ),
                const SizedBox(width: 6),
                Text(
                  'Active Team Battles (${myActiveMatches.length})',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ...myActiveMatches.map(
              (match) => _ActiveMatchBothTeamsBanner(
                key: ValueKey(
                  match["id"]?.toString() ?? UniqueKey().toString(),
                ),
                match: match,
                myTeamId: myTeamId,
                myTeamUuid: myTeamUuid,
                myTeamName: myTeamName,
                teamService: _teamService,
                onShowProofImage: (url) => _showProofImageDialog(context, url),
                onAutoCompleted: (mId) {
                  if (mounted) setState(() => _completedMatchIds.add(mId));
                },
              ),
            ),
          ],

          // 3. Game Category Filter Chips for Live Streams
          const SizedBox(height: 10),
          SizedBox(
            height: 32,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: liveFilters.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, idx) {
                final cat = liveFilters[idx];
                final isSelected = cat == _selectedLiveStreamGameFilter;
                final int catLiveCount = cat == 'All'
                    ? strictlyLiveStreams.length
                    : strictlyLiveStreams
                        .where(
                          (s) => s.gameName.toLowerCase() == cat.toLowerCase(),
                        )
                        .length;
                return GestureDetector(
                  onTap: () =>
                      setState(() => _selectedLiveStreamGameFilter = cat),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? const Color(0xFFFF2D55)
                          : ThemeService.card,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: isSelected
                            ? const Color(0xFFFF2D55)
                            : (catLiveCount > 0
                                ? const Color(0xFFFF2D55).withOpacity(0.55)
                                : ThemeService.border),
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (catLiveCount > 0 && !isSelected) ...[
                          Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                              color: Color(0xFFFF2D55),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                        ],
                        Text(
                          catLiveCount > 0 ? '$cat ($catLiveCount)' : cat,
                          style: TextStyle(
                            color: isSelected
                                ? Colors.white
                                : ThemeService.textPrimary,
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),

          // 4. Active Live Streams List/Cards or Compact Empty Live State
          // Wrapped in a single Column so the NativeAdWidget below keeps a
          // stable ListView slot index and never tears down across state changes.
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (filteredStreams.isEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: ThemeService.card,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: ThemeService.border),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFF2D55).withOpacity(0.14),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.sensors_rounded,
                          color: Color(0xFFFF2D55),
                          size: 26,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _selectedLiveStreamGameFilter == 'All'
                            ? 'No Live Streams Right Now'
                            : 'No $_selectedLiveStreamGameFilter Streams Live',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        strictlyLiveStreams.isNotEmpty
                            ? '${strictlyLiveStreams.length} live ${strictlyLiveStreams.length == 1 ? 'stream is' : 'streams are'} active right now in other games. Tap below to watch!'
                            : 'Verified (Blue Tick) gamers can tap "Go Live" to broadcast real-time gameplay and notify their Squad & Allies.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 11.5,
                          height: 1.32,
                        ),
                      ),
                      const SizedBox(height: 10),
                      if (strictlyLiveStreams.isNotEmpty)
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFFF2D55),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            minimumSize: const Size(0, 36),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: () => setState(
                            () => _selectedLiveStreamGameFilter = 'All',
                          ),
                          icon: const Icon(Icons.live_tv_rounded, size: 17),
                          label: Text(
                            'Show All Live Streams (${strictlyLiveStreams.length})',
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 12.5,
                            ),
                          ),
                        )
                      else
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFFF2D55),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            minimumSize: const Size(0, 36),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: () => openVerifiedGoLiveStudio(context),
                          icon: const Icon(Icons.videocam_rounded, size: 17),
                          label: const Text(
                            'Start Live Stream',
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                    ],
                  ),
                )
              else ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      const _PulsingLiveDot(size: 8),
                      const SizedBox(width: 7),
                      Text(
                        'LIVE NOW (${filteredStreams.length})',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        'Tap to watch',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                ...filteredStreams.map(
                  (stream) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _buildLiveTabStreamCard(stream),
                  ),
                ),
              ],
            ],
          ),

          // 5. Native Ad positioned directly below the empty/stream card so it is
          // visible immediately above the bottom banner/nav bar and collapses cleanly.
          const NativeAdWidget(
            key: ValueKey('teams_live_tab_native_ad'),
            matchFeedCardStyle: false,
            height: 300,
            margin: EdgeInsets.only(top: 10),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveTabStreamCard(LiveStreamModel stream) {
    final thumb = stream.thumbnailUrl.isNotEmpty
        ? stream.thumbnailUrl
        : stream.hostAvatar;
    final bool hasNetworkThumb =
        thumb.isNotEmpty &&
        (thumb.startsWith('https://') || thumb.startsWith('http://'));
    final currentUid = _liveStreamService.currentUserId;
    final bool isOwnStream =
        currentUid.isNotEmpty && currentUid == stream.hostId;

    return Material(
      key: ValueKey('live_tab_stream_${stream.id}'),
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _openWatchLiveStream(stream),
        borderRadius: BorderRadius.circular(18),
        child: Container(
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: const Color(0xFFFF2D55).withOpacity(0.65),
              width: 1.4,
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFFF2D55).withOpacity(0.14),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Top Live Visual Banner (16:9 feel, compact height)
              SizedBox(
                height: 158,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (hasNetworkThumb)
                      CachedNetworkImage(
                        imageUrl: thumb,
                        fit: BoxFit.cover,
                        errorWidget: (_, __, ___) =>
                            _buildLiveStreamFallbackBg(stream),
                      )
                    else
                      _buildLiveStreamFallbackBg(stream),
                    Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withOpacity(0.55),
                            Colors.black.withOpacity(0.15),
                            Colors.black.withOpacity(0.85),
                          ],
                          stops: const [0.0, 0.42, 1.0],
                        ),
                      ),
                    ),
                    // Top Row: LIVE badge + Game badge + Viewer Count
                    Positioned(
                      top: 12,
                      left: 12,
                      right: 12,
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFF2D55),
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: [
                                BoxShadow(
                                  color:
                                      const Color(0xFFFF2D55).withOpacity(0.5),
                                  blurRadius: 8,
                                ),
                              ],
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.sensors_rounded,
                                  color: Colors.white,
                                  size: 13,
                                ),
                                SizedBox(width: 4),
                                Text(
                                  'LIVE',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.62),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: const Color(0xFF00FF88).withOpacity(0.7),
                                width: 0.9,
                              ),
                            ),
                            child: Text(
                              stream.gameName,
                              style: const TextStyle(
                                color: Color(0xFF00FF88),
                                fontSize: 10.5,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.65),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.remove_red_eye_rounded,
                                  color: Colors.white,
                                  size: 12.5,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '${stream.viewerCount} watching',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Center Play Icon Accent
                    Center(
                      child: Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                          color: const Color(0xFFFF2D55).withOpacity(0.9),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withOpacity(0.85),
                            width: 2,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.45),
                              blurRadius: 12,
                            ),
                          ],
                        ),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          color: Colors.white,
                          size: 30,
                        ),
                      ),
                    ),
                    // Bottom Title on Preview
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: 10,
                      child: Text(
                        stream.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 14.5,
                          shadows: [
                            Shadow(
                              color: Colors.black87,
                              blurRadius: 6,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // Bottom Host Row + Prominent Watch Live CTA Button
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFFFF2D55),
                          width: 2,
                        ),
                      ),
                      child: GamerAvatar(
                        photoUrl: stream.hostAvatar,
                        displayName: stream.hostName,
                        radius: 18,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  stream.hostName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Icon(
                                Icons.verified_rounded,
                                color: Color(0xFF1877F2),
                                size: 15,
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Streaming ${stream.gameName} • Live now',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFF2D55),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 9,
                        ),
                        minimumSize: const Size(0, 38),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () => _openWatchLiveStream(stream),
                      icon: const Icon(Icons.play_circle_fill_rounded, size: 17),
                      label: Text(
                        isOwnStream ? 'Open Studio' : 'Watch Live',
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLiveStreamFallbackBg([LiveStreamModel? stream]) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF1F2937),
            Color(0xFF111827),
            Color(0xFF311023),
          ],
        ),
      ),
      child: Center(
        child: stream != null
            ? Opacity(
                opacity: 0.25,
                child: GamerAvatar(
                  photoUrl: stream.hostAvatar,
                  displayName: stream.hostName,
                  radius: 42,
                ),
              )
            : const Icon(
                Icons.live_tv_rounded,
                color: Colors.white24,
                size: 44,
              ),
      ),
    );
  }
}

class _ActiveMatchBothTeamsBanner extends StatefulWidget {
  final Map<String, dynamic> match;
  final String myTeamId;
  final String myTeamUuid;
  final String myTeamName;
  final TeamService teamService;
  final void Function(String imageUrl) onShowProofImage;
  final void Function(String matchId) onAutoCompleted;

  const _ActiveMatchBothTeamsBanner({
    super.key,
    required this.match,
    required this.myTeamId,
    required this.myTeamUuid,
    required this.myTeamName,
    required this.teamService,
    required this.onShowProofImage,
    required this.onAutoCompleted,
  });

  @override
  State<_ActiveMatchBothTeamsBanner> createState() =>
      _ActiveMatchBothTeamsBannerState();
}

class _ActiveMatchBothTeamsBannerState
    extends State<_ActiveMatchBothTeamsBanner> {
  Timer? _timer;
  DateTime? _bannerMountedTime;
  TeamModel? _myTeam;
  TeamModel? _oppTeam;
  bool _isLoading = true;
  bool _isDismissed = false;

  @override
  void initState() {
    super.initState();
    _bannerMountedTime = DateTime.now();
    _fetchTeams();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _fetchTeams() async {
    final t1 = widget.match["team1_id"]?.toString() ?? "";
    final t2 = widget.match["team2_id"]?.toString() ?? "";

    final isT1Mine = t1.toLowerCase() == widget.myTeamUuid.toLowerCase() ||
        t1.toLowerCase() == widget.myTeamId.toLowerCase();
    final myTId = isT1Mine ? t1 : t2;
    final oppTId = isT1Mine ? t2 : t1;

    try {
      final myT = await widget.teamService.getTeam(myTId);
      final oppT = await widget.teamService.getTeam(oppTId);

      if (mounted) {
        setState(() {
          _myTeam = myT;
          _oppTeam = oppT;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isDismissed) return const SizedBox.shrink();

    final match = widget.match;
    final matchId = match["id"]?.toString() ?? "";
    final t1 = match["team1_id"]?.toString() ?? "";
    final t2 = match["team2_id"]?.toString() ?? "";
    final opponentId = (t1.toLowerCase() == widget.myTeamUuid.toLowerCase() ||
            t1.toLowerCase() == widget.myTeamId.toLowerCase())
        ? t2
        : t1;

    final myTeamDisplay = _myTeam?.name ?? widget.myTeamName;
    final oppTeamDisplay = _oppTeam?.name ??
        match["opponent_name"]?.toString() ??
        'team_default_name'.tr();

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ThemeService.border),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.local_fire_department_rounded,
            color: Color(0xFFFF4655),
            size: 18,
          ),
          const SizedBox(width: 6),
          Text(
            "live_battle_badge".tr(),
            style: const TextStyle(
              color: Color(0xFFFF4655),
              fontWeight: FontWeight.w900,
              fontSize: 12,
            ),
          ),
          const Spacer(),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PrivateMatchRoomScreen(
                    matchId: matchId,
                    myTeamId: widget.myTeamId,
                    myTeamName: myTeamDisplay,
                    opponentId: opponentId,
                    opponentName: oppTeamDisplay,
                  ),
                ),
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF1877F2),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: const Size(0, 28),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
              elevation: 0,
            ),
            icon: const Icon(Icons.forum_rounded, size: 13),
            label: Text(
              'btn_match_room'.tr(),
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 10.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Preserves tab subtree state, ScrollController attachment, and StreamBuilder
/// subscriptions across TabBarView switches (Teams <-> Live) so returning to
/// the Teams tab never tears down or blanks out the teams list.
class _KeepAliveTabPage extends StatefulWidget {
  final Widget child;

  const _KeepAliveTabPage({
    super.key,
    required this.child,
  });

  @override
  State<_KeepAliveTabPage> createState() => _KeepAliveTabPageState();
}

class _KeepAliveTabPageState extends State<_KeepAliveTabPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// Subtle pulsing red live indicator dot shown on the Teams > Live tab whenever
/// at least one live stream is actively broadcasting.
class _PulsingLiveDot extends StatefulWidget {
  final double size;

  const _PulsingLiveDot({this.size = 8.5});

  @override
  State<_PulsingLiveDot> createState() => _PulsingLiveDotState();
}

class _PulsingLiveDotState extends State<_PulsingLiveDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final double glowOpacity = 0.25 + (0.45 * _controller.value);
        final double spread = 0.5 + (2.0 * _controller.value);
        return Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: const Color(0xFFFF2D55),
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFFF2D55).withOpacity(glowOpacity),
                blurRadius: 4 + (2 * _controller.value),
                spreadRadius: spread,
              ),
            ],
          ),
        );
      },
    );
  }
}

