import 'dart:async';
import 'dart:ui';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import '../constants/gamer_theme.dart';
import '../models/team_model.dart';
import '../services/gamer_auth_service.dart';
import '../services/team_service.dart';
import '../services/supabase_service.dart';
import '../services/challenge_service.dart';
import '../services/theme_service.dart';
import '../services/wallet_repository.dart';
import '../services/weekly_claim_tracker_service.dart';
import '../widgets/send_team_match_challenge_dialog.dart';
import '../widgets/end_match_dialog.dart';
import 'coin_wallet_screen.dart';
import 'gamer_profile_screen.dart';
import 'teams_screen.dart';
import 'private_match_room_screen.dart';
import '../services/app_share_service.dart';
import '../services/direct_message_service.dart';
import '../widgets/blue_tick_badge.dart';
import '../widgets/reward_currency_icon.dart';
import '../widgets/topup_balance_coming_soon_section.dart';
import '../utils/local_time_utils.dart';

class TeamProfileScreen extends StatefulWidget {
  final String? _teamId;
  final TeamModel? team;

  const TeamProfileScreen({
    super.key,
    String? teamId,
    this.team,
  }) : _teamId = teamId;

  String get teamId =>
      (_teamId != null && _teamId!.isNotEmpty) ? _teamId! : (team?.id ?? '');

  @override
  State<TeamProfileScreen> createState() => _TeamProfileScreenState();
}

class _TeamProfileScreenState extends State<TeamProfileScreen> {
  final TeamService _teamService = TeamService();
  bool _isActionLoading = false;
  bool _hasRequestedLocally = false;
  final Set<String> _cancelledChallengeIds = {};
  final Set<String> _acceptingChallengeIds = {};
  final Set<String> _acceptedChallengeIds = {};
  final Set<String> _completedMatchIds = {};
  final Set<String> _autoCompletingMatchIds = {};
  final Set<String> _processingJoinRequestUids = {};
  final Set<String> _locallyClaimedRewardKeys = {};
  final List<Map<String, dynamic>> _optimisticActiveMatches = [];
  final Map<String, Map<String, String>> _profileCache = {};
  Stream<List<Map<String, dynamic>>>? _rewardClaimsStream;
  TeamModel? _resolvedTeam;
  Stream<TeamModel?>? _teamStream;
  Stream<List<TeamModel>>? _userTeamsStream;
  Stream<List<Map<String, dynamic>>>? _activeMatchesStream;
  bool _initialLoadCompleted = false;
  String? _loadErrorMessage;
  int _teamWalletRewardsTab = 0;

  /// Current logged-in user ID for team membership & winner claim checks
  String get _uid =>
      GamerAuthService().currentUid ??
      (SupabaseService.client.auth.currentUser?.id ?? '');

  /// Current active dark/light mode state for theme-aware high-contrast colors
  bool get isDark => ThemeService.isDarkMode;

  @override
  void initState() {
    super.initState();
    unawaited(WeeklyClaimTrackerService.ensureLoaded());
    _resolvedTeam = widget.team ?? _teamService.getCachedTeam(widget.teamId);
    if (_resolvedTeam != null) {
      _initialLoadCompleted = true;
    }
    _teamStream = _teamService.getTeamStream(widget.teamId);
    final uid = _uid;
    _userTeamsStream = uid.isNotEmpty
        ? _teamService.getUserTeamsStream(uid)
        : Stream.value(const <TeamModel>[]);
    _activeMatchesStream = SupabaseService.client
        .from('active_matches')
        .stream(primaryKey: ['id']);
    _rewardClaimsStream = SupabaseService.getRealtimeRewardClaims();

    _loadTeamDirectly();
    SupabaseService.warmTournamentsCache().then((_) {
      if (mounted) setState(() {});
    });
    if (uid.isNotEmpty) {
      unawaited(WalletRepository.instance.refreshForCurrentUser(userId: uid));
      DirectMessageService().getOwnerPerUserDmPermissions(uid).then((_) {
        if (mounted) setState(() {});
      });
    }

    // Run non-blocking background maintenance after initial render
    Future.delayed(const Duration(seconds: 2), () {
      if (!mounted) return;
      _teamService.syncAllTeamsTournamentWins();
      _teamService.checkAndDistributeWeeklyGameRewards();
    });
  }

  @override
  void didUpdateWidget(covariant TeamProfileScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.teamId != widget.teamId || oldWidget.team?.id != widget.team?.id) {
      _resolvedTeam = widget.team ?? _teamService.getCachedTeam(widget.teamId);
      _initialLoadCompleted = _resolvedTeam != null;
      _loadErrorMessage = null;
      _teamStream = _teamService.getTeamStream(widget.teamId);
      _loadTeamDirectly();
    }
  }

  Future<void> _loadTeamDirectly() async {
    final targetId = widget.teamId.trim();
    if (targetId.isEmpty) {
      if (!mounted) return;
      setState(() {
        _initialLoadCompleted = true;
        if (_resolvedTeam == null) {
          _loadErrorMessage = 'Invalid team ID.';
        }
      });
      return;
    }

    try {
      final fetched = await _teamService
          .getTeam(targetId)
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      setState(() {
        if (fetched != null) {
          _resolvedTeam = fetched;
          _loadErrorMessage = null;
        } else if (_resolvedTeam == null) {
          _loadErrorMessage =
              'Could not find this team profile. It may have been removed or is temporarily unavailable.';
        }
        _initialLoadCompleted = true;
      });
    } catch (e) {
      debugPrint('[TeamProfileScreen] _loadTeamDirectly error: $e');
      if (!mounted) return;
      setState(() {
        if (_resolvedTeam == null) {
          _loadErrorMessage =
              'Failed to load team details. Please check your connection and try again.';
        }
        _initialLoadCompleted = true;
      });
    }
  }

  bool _isPlaceholderProfileName(String raw) {
    final v = raw.trim();
    if (v.isEmpty) return true;
    final lower = v.toLowerCase();
    if (lower == 'null' ||
        lower == 'gamer' ||
        lower == 'player' ||
        lower == 'member' ||
        lower == 'unknown' ||
        lower.startsWith('user_')) {
      return true;
    }
    if (RegExp(r'^gamer_\d{3,}$').hasMatch(lower)) {
      return true;
    }
    // Reject pure phone-like 7+ digit sequences as a display name (Game IDs belong in gamerId)
    final digitsOnly = v.replaceAll(RegExp(r'[^0-9]'), '');
    if (digitsOnly.length >= 7 && digitsOnly.length >= (v.length * 0.7)) {
      return true;
    }
    return false;
  }

  String _cleanProfileName(dynamic raw) {
    var s = (raw ?? '').toString().trim();
    if (s.isEmpty || s.toLowerCase() == 'null') return '';
    if (s.contains('@')) {
      final beforeAt = s.split('@').first.trim();
      s = beforeAt;
    }
    if (_isPlaceholderProfileName(s)) return '';
    return s;
  }

  String _cleanRawGamerId(dynamic raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty || s.toLowerCase() == 'null' || s.contains('@')) {
      return '';
    }
    return s;
  }

  /// Fetches requester/member profile details (real/profile name, @handle, raw Game ID, and avatar).
  Future<Map<String, String>> _fetchUserProfile(String uid) async {
    final cleanUid = uid.trim();
    if (cleanUid.isEmpty) {
      return {
        'displayName': 'Gamer',
        'handle': '',
        'username': 'Gamer',
        'gamerId': '',
        'avatar': '',
      };
    }
    if (_profileCache.containsKey(cleanUid)) {
      return _profileCache[cleanUid]!;
    }

    String displayName = '';
    String handle = '';
    String gamerId = '';
    String avatar = '';

    void absorbRow(Map<String, dynamic> row) {
      if (displayName.isEmpty) {
        for (final key in const ['full_name', 'display_name', 'name', 'username']) {
          final cleaned = _cleanProfileName(row[key]);
          if (cleaned.isNotEmpty) {
            displayName = cleaned;
            break;
          }
        }
      }
      if (handle.isEmpty) {
        final rawUn = (row['username'] ?? '').toString().trim();
        final cleanedUn = _cleanProfileName(rawUn.replaceFirst(RegExp(r'^@+'), ''));
        if (cleanedUn.isNotEmpty) {
          handle = cleanedUn;
        }
      }
      if (gamerId.isEmpty) {
        for (final key in const ['gamer_id', 'game_id', 'in_game_id', 'ff_id', 'pubg_id']) {
          final cleanedId = _cleanRawGamerId(row[key]);
          if (cleanedId.isNotEmpty) {
            gamerId = cleanedId;
            break;
          }
        }
      }
      if (avatar.isEmpty) {
        for (final key in const ['avatar_url', 'photo_url', 'photoUrl', 'avatar']) {
          final a = (row[key] ?? '').toString().trim();
          if (a.isNotEmpty && a.toLowerCase() != 'null') {
            avatar = a;
            break;
          }
        }
      }
    }

    final userUuid = SupabaseService.toUuid(cleanUid);
    final cleanLower = cleanUid.toLowerCase();
    final uuidLower = userUuid.toLowerCase();

    // 1. Check in-memory cachedUsers first for instant resolution
    for (final cached in SupabaseService.cachedUsers) {
      final cid = (cached['id'] ?? '').toString().trim().toLowerCase();
      final cuid = (cached['uid'] ?? '').toString().trim().toLowerCase();
      if (cid == cleanLower ||
          cid == uuidLower ||
          cuid == cleanLower ||
          cuid == uuidLower ||
          (cid.isNotEmpty && SupabaseService.toUuid(cid).toLowerCase() == uuidLower)) {
        absorbRow(cached);
        break;
      }
    }

    // 2. Query Supabase `users` table by UUID/raw ID and `uid`
    if (displayName.isEmpty || gamerId.isEmpty || avatar.isEmpty) {
      try {
        Map<String, dynamic>? userRow;
        try {
          final rows = await SupabaseService.client
              .from('users')
              .select()
              .eq('id', TeamService.isValidUuid(cleanUid) ? cleanUid : userUuid)
              .limit(1);
          if (rows.isNotEmpty) {
            userRow = Map<String, dynamic>.from(rows.first);
          }
        } catch (_) {}

        if (userRow == null && !TeamService.isValidUuid(cleanUid)) {
          try {
            final rows = await SupabaseService.client
                .from('users')
                .select()
                .eq('id', cleanUid)
                .limit(1);
            if (rows.isNotEmpty) {
              userRow = Map<String, dynamic>.from(rows.first);
            }
          } catch (_) {}
        }

        if (userRow == null) {
          try {
            final rows = await SupabaseService.client
                .from('users')
                .select()
                .eq('uid', cleanUid)
                .limit(1);
            if (rows.isNotEmpty) {
              userRow = Map<String, dynamic>.from(rows.first);
            }
          } catch (_) {}
        }

        if (userRow != null) {
          absorbRow(userRow);
        }
      } catch (e) {
        debugPrint('[TeamProfileScreen] users table query error: $e');
      }
    }

    // 3. Query Supabase `profiles` table fallback
    if (displayName.isEmpty || gamerId.isEmpty || avatar.isEmpty) {
      try {
        Map<String, dynamic>? sbProfile;
        try {
          sbProfile = await SupabaseService.client
              .from('profiles')
              .select()
              .eq('id', TeamService.isValidUuid(cleanUid) ? cleanUid : userUuid)
              .maybeSingle();
        } catch (_) {}

        if (sbProfile == null && !TeamService.isValidUuid(cleanUid)) {
          try {
            sbProfile = await SupabaseService.client
                .from('profiles')
                .select()
                .eq('id', cleanUid)
                .maybeSingle();
          } catch (_) {}
        }

        if (sbProfile != null) {
          absorbRow(Map<String, dynamic>.from(sbProfile));
        }
      } catch (e) {
        debugPrint('[TeamProfileScreen] Supabase profile query error: $e');
      }
    }

    // 4. Fallback to GamerAuthService().getUserProfile
    if (displayName.isEmpty || gamerId.isEmpty || avatar.isEmpty) {
      try {
        final gUser = await GamerAuthService().getUserProfile(cleanUid);
        if (gUser != null) {
          if (displayName.isEmpty) {
            final dn = _cleanProfileName(gUser.displayName);
            final un = _cleanProfileName(gUser.username);
            if (dn.isNotEmpty) {
              displayName = dn;
            } else if (un.isNotEmpty) {
              displayName = un;
            }
          }
          if (handle.isEmpty) {
            final un = _cleanProfileName(
              gUser.username.replaceFirst(RegExp(r'^@+'), ''),
            );
            if (un.isNotEmpty) {
              handle = un;
            }
          }
          if (gamerId.isEmpty) {
            gamerId = _cleanRawGamerId(gUser.gameId);
          }
          if (avatar.isEmpty && gUser.photoUrl.trim().isNotEmpty) {
            avatar = gUser.photoUrl.trim();
          }
        }
      } catch (_) {}
    }

    final resolvedDisplayName = displayName.isNotEmpty
        ? displayName
        : (handle.isNotEmpty ? handle : 'Gamer');

    final result = {
      'displayName': resolvedDisplayName,
      'handle': handle,
      'username': resolvedDisplayName,
      'gamerId': gamerId,
      'avatar': avatar,
    };
    if (resolvedDisplayName != 'Gamer' || gamerId.isNotEmpty || avatar.isNotEmpty) {
      _profileCache[cleanUid] = result;
    }
    return result;
  }

  Future<void> _handleAcceptJoinRequest({
    required TeamModel team,
    required String requesterUid,
    required String requesterName,
  }) async {
    final cleanReqUid = requesterUid.trim();
    if (cleanReqUid.isEmpty || _processingJoinRequestUids.contains(cleanReqUid)) {
      return;
    }

    if (team.isFull) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Team is already at maximum capacity (4/4 members).'),
          backgroundColor: Color(0xFFFF4655),
        ),
      );
      return;
    }

    setState(() {
      _processingJoinRequestUids.add(cleanReqUid);
    });

    try {
      final success = await _teamService.acceptJoinRequest(
        teamId: team.id,
        userId: cleanReqUid,
        userName: requesterName,
      );
      if (!mounted) return;

      if (success) {
        final reqUuid = SupabaseService.toUuid(cleanReqUid).toLowerCase();
        final reqLower = cleanReqUid.toLowerCase();
        bool matchesReq(String id) {
          final l = id.trim().toLowerCase();
          return l == reqLower ||
              l == reqUuid ||
              SupabaseService.toUuid(l).toLowerCase() == reqUuid;
        }

        final updatedPending = team.pendingJoinRequests
            .where((id) => !matchesReq(id))
            .toList();
        final updatedMembers = List<String>.from(team.members);
        if (!updatedMembers.any(matchesReq) &&
            updatedMembers.length < TeamModel.maxMembers) {
          updatedMembers.add(cleanReqUid);
        }
        final updatedNames = Map<String, String>.from(team.memberNames);
        if (requesterName.trim().isNotEmpty && requesterName != 'Gamer') {
          updatedNames[cleanReqUid] = requesterName;
        }

        setState(() {
          _processingJoinRequestUids.remove(cleanReqUid);
          _resolvedTeam = team.copyWith(
            pendingJoinRequests: updatedPending,
            members: updatedMembers,
            memberNames: updatedNames,
          );
          _teamStream = _teamService.getTeamStream(widget.teamId);
        });

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$requesterName has been added to ${team.name}!'),
            backgroundColor: const Color(0xFF00C853),
          ),
        );
        unawaited(_loadTeamDirectly());
      } else {
        setState(() {
          _processingJoinRequestUids.remove(cleanReqUid);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _teamService.lastJoinRequestError ??
                  'Could not accept join request. Please try again.',
            ),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _processingJoinRequestUids.remove(cleanReqUid);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to accept request: $e'),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
    }
  }

  Future<void> _handleRejectJoinRequest({
    required TeamModel team,
    required String requesterUid,
    required String requesterName,
  }) async {
    final cleanReqUid = requesterUid.trim();
    if (cleanReqUid.isEmpty || _processingJoinRequestUids.contains(cleanReqUid)) {
      return;
    }

    setState(() {
      _processingJoinRequestUids.add(cleanReqUid);
    });

    try {
      final success = await _teamService.rejectJoinRequest(
        teamId: team.id,
        userId: cleanReqUid,
      );
      if (!mounted) return;

      if (success) {
        final reqUuid = SupabaseService.toUuid(cleanReqUid).toLowerCase();
        final reqLower = cleanReqUid.toLowerCase();
        bool matchesReq(String id) {
          final l = id.trim().toLowerCase();
          return l == reqLower ||
              l == reqUuid ||
              SupabaseService.toUuid(l).toLowerCase() == reqUuid;
        }

        final updatedPending = team.pendingJoinRequests
            .where((id) => !matchesReq(id))
            .toList();

        setState(() {
          _processingJoinRequestUids.remove(cleanReqUid);
          _resolvedTeam = team.copyWith(
            pendingJoinRequests: updatedPending,
          );
          _teamStream = _teamService.getTeamStream(widget.teamId);
        });

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Join request from $requesterName rejected.'),
            backgroundColor: const Color(0xFF475569),
          ),
        );
        unawaited(_loadTeamDirectly());
      } else {
        setState(() {
          _processingJoinRequestUids.remove(cleanReqUid);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _teamService.lastJoinRequestError ??
                  'Could not reject join request. Please try again.',
            ),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _processingJoinRequestUids.remove(cleanReqUid);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to reject request: $e'),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
    }
  }

  Future<void> _handleAcceptChallenge({
    required String challengeId,
    required String fromTeamId,
    required String toTeamId,
    required String fromTeamName,
    Map<String, dynamic>? challengeData,
  }) async {
    final cId = challengeId.trim();
    if (_acceptingChallengeIds.contains(cId)) return;

    setState(() {
      _acceptingChallengeIds.add(cId);
    });

    try {
      final targetChallengeId = challengeData?['id']?.toString() ?? cId;
      bool rpcSuccess = false;
      try {
        await SupabaseService.client.rpc(
          'accept_challenge_safe',
          params: {'p_challenge_id': targetChallengeId},
        );
        rpcSuccess = true;
      } catch (rpcErr) {
        debugPrint(
            '[TeamProfileScreen] accept_challenge_safe RPC notice: $rpcErr');
      }

      if (!rpcSuccess) {
        await SupabaseService.client
            .from('challenges')
            .update({'status': 'accepted'})
            .eq('id', targetChallengeId);

        final t1 = (challengeData?['from_team_id'] ?? fromTeamId).toString();
        final t2 = (challengeData?['to_team_id'] ?? toTeamId).toString();
        final t1Uuid = SupabaseService.toUuid(t1);
        final t2Uuid = SupabaseService.toUuid(t2);

        final existingMatches = await SupabaseService.client
            .from('active_matches')
            .select()
            .or('and(team1_id.eq.$t1Uuid,team2_id.eq.$t2Uuid),and(team1_id.eq.$t2Uuid,team2_id.eq.$t1Uuid)')
            .inFilter('status', ['active', 'under_review']);

        if (existingMatches.isEmpty) {
          final nowIso = DateTime.now().toUtc().toIso8601String();
          final matchPayload = <String, dynamic>{
            'team1_id': t1Uuid,
            'team2_id': t2Uuid,
            'participants': [t1Uuid, t2Uuid],
            'status': 'active',
            'start_time': nowIso,
            'created_at': nowIso,
          };
          try {
            await SupabaseService.client
                .from('active_matches')
                .insert(matchPayload)
                .select()
                .maybeSingle();
          } catch (insertErr) {
            debugPrint(
                '[TeamProfileScreen] Insert with participants notice: $insertErr');
            await SupabaseService.client.from('active_matches').insert({
              'team1_id': t1Uuid,
              'team2_id': t2Uuid,
              'status': 'active',
              'start_time': nowIso,
              'created_at': nowIso,
            }).select().maybeSingle();
          }
        }
      }

      if (mounted) {
        setState(() {
          _acceptedChallengeIds.add(cId);
        });

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('match_started_live'.tr()),
            backgroundColor: Color(0xFF00FF88),
            duration: Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      debugPrint('[TeamProfileScreen] Error accepting challenge: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Error: $e'),
              backgroundColor: const Color(0xFFFF4655)),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _acceptingChallengeIds.remove(cId);
        });
      }
    }
  }

  Future<void> _handleRejectChallenge(String challengeId) async {
    final cId = challengeId.trim();
    setState(() {
      _acceptedChallengeIds.add(cId);
    });
    try {
      await SupabaseService.client
          .from('challenges')
          .update({'status': 'rejected'}).eq('id', cId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Challenge rejected')),
        );
      }
    } catch (e) {
      debugPrint('[TeamProfileScreen] Error rejecting challenge: $e');
    }
  }

  Future<void> _cancelChallenge(String challengeId) async {
    setState(() {
      _cancelledChallengeIds.add(challengeId);
    });
    try {
      await SupabaseService.client
          .from('challenges')
          .delete()
          .eq('id', challengeId);
      await Future.delayed(const Duration(milliseconds: 500));
      if (mounted) setState(() {});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('challenge_cancelled'.tr()),
            backgroundColor: Color(0xFF1877F2),
          ),
        );
      }
    } catch (e) {
      debugPrint('[TeamProfileScreen] Error cancelling challenge: $e');
    }
  }

  Future<void> _handleJoinRequest(TeamModel team, String currentUid) async {
    if (team.isFull) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('This team is already full (4/4 members). Each team supports up to 4 members.'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
      return;
    }

    final effectiveUid = currentUid.trim().isNotEmpty
        ? currentUid.trim()
        : (GamerAuthService().currentUid ??
            (SupabaseService.client.auth.currentUser?.id ?? ''));

    if (effectiveUid.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Please login first'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
      return;
    }

    final currentGamer = GamerAuthService().currentGamer;
    final userName = TeamModel.sanitizePublicHandle(
      currentGamer?.username.isNotEmpty == true
          ? currentGamer!.username
          : currentGamer?.displayName,
      fallback: 'Gamer',
    );

    setState(() => _isActionLoading = true);
    final success = await _teamService.requestToJoinTeam(
      teamId: team.id,
      userId: effectiveUid,
      userName: userName,
    );
    setState(() {
      _isActionLoading = false;
      if (success) {
        _hasRequestedLocally = true;
      }
    });

    if (mounted) {
      if (success) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Join request sent to team leader!'),
            backgroundColor: Color(0xFF00FF88),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(team.isFull
                ? 'Team is full (4/4 members).'
                : 'Failed to send join request'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    }
  }

  Future<void> _handleChallenge(TeamModel opponentTeam, String currentUid) async {
    if (opponentTeam.leaderId.trim().isNotEmpty) {
      final canReceive = await ChallengeService()
          .canUserReceiveChallenges(opponentTeam.leaderId);
      if (!canReceive) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'This player has disabled challenge requests in their privacy settings.',
              ),
              backgroundColor: Color(0xFFFF4655),
            ),
          );
        }
        return;
      }
    }

    final myTeams = await _teamService.getUserTeams(currentUid);
    final myLeaderTeams = myTeams.where((t) => t.isLeader(currentUid)).toList();

    if (!mounted) return;

    if (myLeaderTeams.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('leader_required_to_challenge'.tr()),
          backgroundColor: const Color(0xFFFF6B00),
        ),
      );
      return;
    }

    final myTeam = myLeaderTeams.first;

    final effectiveMyTeamId = SupabaseService.toUuid(myTeam.id);
    final effectiveTargetId = SupabaseService.toUuid(opponentTeam.id);

    try {
      final existingCheck = await SupabaseService.client
          .from('challenges')
          .select()
          .eq('from_team_id', effectiveMyTeamId)
          .eq('to_team_id', effectiveTargetId)
          .eq('status', 'pending');

      if (existingCheck.isNotEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('challenge_already_sent'.tr()),
              backgroundColor: Color(0xFFFF4655),
            ),
          );
        }
        return;
      }

      await SupabaseService.client.from('challenges').insert({
        'from_team_id': effectiveMyTeamId,
        'to_team_id': effectiveTargetId,
        'from_team_name': myTeam.name,
        'to_team_name': opponentTeam.name,
        'status': 'pending',
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('⚔️ Challenge sent to ${opponentTeam.name}!'),
            backgroundColor: const Color(0xFF1877F2),
          ),
        );
      }
    } catch (e) {
      debugPrint('[TeamProfileScreen] Error sending challenge: $e');
    }
  }

  Future<void> _handleDeleteTeam(TeamModel team, String currentUserId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        title: Text('Delete Team?',
            style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold)),
        content: Text(
            'Are you sure you want to delete ${team.name}? This action cannot be undone.',
            style: TextStyle(color: ThemeService.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: ThemeService.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFFF4655)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    final res = await _teamService.deleteTeam(
        teamId: team.id, currentUserId: currentUserId);
    if (res == 'ok') {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Team deleted successfully'),
              backgroundColor: Color(0xFF2E7D32)),
        );
        Navigator.pop(context);
      }
    } else if (res == 'active_match') {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Cannot delete team during an active match!'),
              backgroundColor: Color(0xFFFF4655)),
        );
      }
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Failed to delete team'),
              backgroundColor: Color(0xFFFF4655)),
        );
      }
    }
  }

  Future<void> _showEditTeamDialog(TeamModel team) async {
    final nameCtrl = TextEditingController(text: team.name);
    final tagCtrl = TextEditingController(text: team.tag);
    final descCtrl = TextEditingController(text: team.description);
    final reqCtrl = TextEditingController(text: team.requirements);

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        title: Text('Edit Team',
            style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                style: TextStyle(color: ThemeService.textPrimary),
                decoration: InputDecoration(
                    labelText: 'Team Name',
                    labelStyle: TextStyle(color: ThemeService.textSecondary)),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: tagCtrl,
                style: TextStyle(color: ThemeService.textPrimary),
                decoration: InputDecoration(
                    labelText: 'Tag',
                    labelStyle: TextStyle(color: ThemeService.textSecondary)),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: descCtrl,
                style: TextStyle(color: ThemeService.textPrimary),
                maxLines: 2,
                decoration: InputDecoration(
                    labelText: 'Description',
                    labelStyle: TextStyle(color: ThemeService.textSecondary)),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: reqCtrl,
                style: TextStyle(color: ThemeService.textPrimary),
                maxLines: 2,
                decoration: InputDecoration(
                    labelText: 'Requirements',
                    labelStyle: TextStyle(color: ThemeService.textSecondary)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel', style: TextStyle(color: ThemeService.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1877F2)),
            onPressed: () async {
              final ok = await _teamService.updateTeam(
                teamId: team.id,
                name: nameCtrl.text,
                tag: tagCtrl.text,
                game: team.game,
                description: descCtrl.text,
                requirements: reqCtrl.text,
              );
              if (ctx.mounted) Navigator.pop(ctx);
              if (ok && mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                      content: Text('Team updated successfully'),
                      backgroundColor: Color(0xFF2E7D32)),
                );
              }
            },
            child: const Text('Save', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentUid = GamerAuthService().currentUid ??
        (SupabaseService.client.auth.currentUser?.id ?? '');

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        final bool isDark = ThemeService.isDarkMode;
        final bg = ThemeService.bg;
        final cardColor = ThemeService.card;
        final cardSec = ThemeService.cardSecondary;
        final borderColor = ThemeService.border;
        final textPri = ThemeService.textPrimary;
        final textSec = ThemeService.textSecondary;
        final appBarBg = ThemeService.appBarBg;

        final initialTeam = _resolvedTeam ??
            widget.team ??
            _teamService.getCachedTeam(widget.teamId);

        return StreamBuilder<TeamModel?>(
          initialData: initialTeam,
          stream: _teamStream ?? _teamService.getTeamStream(widget.teamId),
          builder: (context, snapshot) {
            if (snapshot.data != null) {
              _resolvedTeam = snapshot.data;
            }
            final team = snapshot.data ??
                _resolvedTeam ??
                widget.team ??
                _teamService.getCachedTeam(widget.teamId);

            if (team == null) {
              final bool isWaiting = !_initialLoadCompleted &&
                  snapshot.connectionState == ConnectionState.waiting &&
                  !snapshot.hasError;

              if (isWaiting) {
                return Scaffold(
                  backgroundColor: bg,
                  appBar: AppBar(
                    backgroundColor: appBarBg,
                    elevation: 0,
                    leading: IconButton(
                      icon: Icon(Icons.arrow_back_rounded, color: textPri),
                      onPressed: () => Navigator.pop(context),
                    ),
                    title: Text(
                      'Loading Team...',
                      style: TextStyle(
                        color: textPri,
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  body: const Center(
                    child: CircularProgressIndicator(color: Color(0xFFFF6B00)),
                  ),
                );
              }

              return Scaffold(
                backgroundColor: bg,
                appBar: AppBar(
                  backgroundColor: appBarBg,
                  elevation: 0,
                  leading: IconButton(
                    icon: Icon(Icons.arrow_back_rounded, color: textPri),
                    onPressed: () => Navigator.pop(context),
                  ),
                  title: Text(
                    'Team Profile',
                    style: TextStyle(
                      color: textPri,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                ),
                body: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.shield_outlined,
                          size: 56,
                          color: textSec.withOpacity(0.5),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Team Not Found',
                          style: TextStyle(
                            color: textPri,
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _loadErrorMessage ??
                              'Could not load this team profile right now.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: textSec,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 18),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () => Navigator.pop(context),
                              icon: const Icon(Icons.arrow_back_rounded, size: 16),
                              label: const Text('Go Back'),
                            ),
                            const SizedBox(width: 12),
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF1877F2),
                                foregroundColor: Colors.white,
                              ),
                              onPressed: () {
                                setState(() {
                                  _initialLoadCompleted = false;
                                  _loadErrorMessage = null;
                                  _teamStream =
                                      _teamService.getTeamStream(widget.teamId);
                                });
                                _loadTeamDirectly();
                              },
                              icon: const Icon(Icons.refresh_rounded, size: 16),
                              label: const Text('Retry'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }

        final isLeader = team.isLeader(currentUid);
        final isMember = team.isMember(currentUid);
        final hasRequested = team.hasRequestedJoin(currentUid);

        return StreamBuilder<List<TeamModel>>(
          initialData: currentUid.isNotEmpty
              ? _teamService.getCachedUserTeams(currentUid)
              : const <TeamModel>[],
          stream: _userTeamsStream ??
              (currentUid.isNotEmpty
                  ? _teamService.getUserTeamsStream(currentUid)
                  : Stream.value(const <TeamModel>[])),
          builder: (context, userTeamsSnap) {
            final userTeams = userTeamsSnap.data ??
                (currentUid.isNotEmpty
                    ? (_teamService.getCachedUserTeams(currentUid) ?? const <TeamModel>[])
                    : const <TeamModel>[]);
            final myLeaderTeams =
                userTeams.where((t) => t.isLeader(currentUid)).toList();
            final myTeamId = myLeaderTeams.isNotEmpty
                ? myLeaderTeams.first.id
                : (userTeams.isNotEmpty ? userTeams.first.id : '');

            return StreamBuilder<List<Map<String, dynamic>>>(
              stream: _activeMatchesStream ??
                  SupabaseService.client
                      .from('active_matches')
                      .stream(primaryKey: ['id']),
              builder: (context, activeSnap) {
                final streamMatches = activeSnap.data ?? [];
                final activeMatches = [
                  ..._optimisticActiveMatches,
                  ...streamMatches,
                ].where((m) {
                  final st = (m['status'] ?? '').toString().toLowerCase();
                  return (st == 'active' ||
                          st == 'under_review' ||
                          st == 'rejected') &&
                      !_completedMatchIds.contains(m['id']?.toString());
                }).toList();

                final targetUuid =
                    SupabaseService.toUuid(widget.teamId).toLowerCase();
                final targetRawId = widget.teamId.toLowerCase();

                // Find active match involving this viewed team
                final activeMatch = activeMatches.firstWhere(
                  (m) {
                    final participants = m['participants'];
                    final List<String> pList = [];
                    if (participants is List) {
                      pList.addAll(
                          participants.map((p) => p.toString().toLowerCase()));
                    }
                    pList.add(m['team1_id']?.toString().toLowerCase() ?? '');
                    pList.add(m['team2_id']?.toString().toLowerCase() ?? '');
                    return pList.contains(targetUuid) ||
                        pList.contains(targetRawId);
                  },
                  orElse: () => {},
                );
                final bool hasActiveMatch = activeMatch.isNotEmpty;

                final t1 = activeMatch['team1_id']?.toString() ?? '';
                final t2 = activeMatch['team2_id']?.toString() ?? '';

                // Check if viewer belongs to THIS viewed team
                final bool isUserInThisTeam = isLeader ||
                    isMember ||
                    userTeams.any((t) {
                      final tUuid =
                          SupabaseService.toUuid(t.id).toLowerCase();
                      final tRaw = t.id.toLowerCase();
                      return tUuid == targetUuid || tRaw == targetRawId;
                    });
                final bool isMyOwnTeam = isUserInThisTeam;
                final bool isViewedMyTeam = isUserInThisTeam;

                // Check which of current user's teams is in this active match (if any)
                TeamModel? userMatchTeam;
                for (final ut in userTeams) {
                  final uRaw = ut.id.toLowerCase();
                  final uUuid = SupabaseService.toUuid(ut.id).toLowerCase();
                  if (t1.toLowerCase() == uRaw || t1.toLowerCase() == uUuid ||
                      t2.toLowerCase() == uRaw || t2.toLowerCase() == uUuid) {
                    userMatchTeam = ut;
                    break;
                  }
                }

                // 🌟 INTERNATIONAL ESPORTS PERMISSION CHECKS:
                // 1. Current user is participant in this match (either as this team, or opponent team)
                final bool isCurrentUserInMatch = hasActiveMatch && userMatchTeam != null;
                // 2. Current user is the OPPONENT team in this match
                final bool isMatchOpponent = hasActiveMatch && !isUserInThisTeam && isCurrentUserInMatch;
                // 3. User can ONLY access live match features if they are participating in this match!
                final bool canAccessMatch = hasActiveMatch && (isUserInThisTeam || isMatchOpponent);

                // Privacy Level:
                // LEVEL 1: Team Member / Leader
                // LEVEL 3: Opponent Team (actually playing against this team right now)
                // LEVEL 2: Outsider / Non-member (completely restricted from match & DM)
                final int privacyLevel =
                    isUserInThisTeam ? 1 : (isMatchOpponent ? 3 : 2);

                final String userMatchTeamId = userMatchTeam?.id ?? myTeamId;
                final String userMatchTeamUuid = userMatchTeamId.isNotEmpty
                    ? SupabaseService.toUuid(userMatchTeamId).toLowerCase()
                    : '';

                final bool isUserT1 = userMatchTeamUuid.isNotEmpty &&
                    (t1.toLowerCase() == userMatchTeamUuid ||
                        t1.toLowerCase() == userMatchTeamId.toLowerCase());

                final String myTeamIdInMatch = isUserT1 ? t1 : t2;
                final String opponentTeamId = isUserT1 ? t2 : t1;

                final bool isMatchLeader = canAccessMatch &&
                    (isLeader ||
                        (userMatchTeam != null && userMatchTeam.isLeader(currentUid)));

                return Scaffold(
                  backgroundColor: bg,
                  appBar: AppBar(
                    backgroundColor: appBarBg,
                    elevation: 0,
                    leading: IconButton(
                      icon: Icon(Icons.arrow_back_rounded,
                          color: textPri),
                      onPressed: () => Navigator.pop(context),
                    ),
                    title: Text(
                      '${team.name} [${team.tag}]',
                      style: TextStyle(
                          color: textPri,
                          fontWeight: FontWeight.w900,
                          fontSize: 16),
                    ),
                    actions: [
                      // 1. OWN TEAM ACTIONS
                      if (privacyLevel == 1) ...[
                        if (canAccessMatch) ...[
                          IconButton(
                            tooltip: 'Team DM 💬',
                            icon: const Icon(Icons.chat_bubble_rounded,
                                color: Color(0xFF00FF88), size: 22),
                            onPressed: () {
                              final activeMatchId =
                                  activeMatch['id']?.toString() ?? '';
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => PrivateMatchRoomScreen(
                                    matchId: activeMatchId,
                                    myTeamId: myTeamIdInMatch,
                                    myTeamName: team.name,
                                    opponentId: opponentTeamId,
                                    opponentName:
                                        activeMatch['opponent_name'] ??
                                            'Opponent',
                                  ),
                                ),
                              );
                            },
                          ),
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF00FF88)
                                      .withOpacity(0.2),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: const Color(0xFF00FF88)),
                                ),
                                child: const Text('MATCH LIVE',
                                    style: TextStyle(
                                        color: Color(0xFF00FF88),
                                        fontWeight: FontWeight.bold,
                                        fontSize: 11)),
                              ),
                            ),
                          ),
                        ],
                        if (isLeader)
                          PopupMenuButton<String>(
                            icon: Icon(Icons.more_vert_rounded,
                                color: textSec),
                            color: cardColor,
                            onSelected: (val) {
                              if (val == 'edit') {
                                _showEditTeamDialog(team);
                              } else if (val == 'delete') {
                                _handleDeleteTeam(team, currentUid);
                              }
                            },
                            itemBuilder: (ctx) => [
                              PopupMenuItem(
                                value: 'edit',
                                child: Row(
                                  children: [
                                    Icon(Icons.edit_rounded,
                                        color: textSec, size: 18),
                                    const SizedBox(width: 8),
                                    Text('Edit Team',
                                        style: TextStyle(color: textPri)),
                                  ],
                                ),
                              ),
                              PopupMenuItem(
                                value: 'delete',
                                child: Row(
                                  children: [
                                    const Icon(Icons.delete_forever_rounded,
                                        color: Color(0xFFFF4655), size: 18),
                                    const SizedBox(width: 8),
                                    const Text('Delete Team',
                                        style:
                                            TextStyle(color: Color(0xFFFF4655))),
                                  ],
                                ),
                              ),
                            ],
                          ),
                      ] else if (privacyLevel == 3) ...[
                        // 2. OPPONENT IN LIVE MATCH (Can coordinate & view live badge)
                        if (canAccessMatch) ...[
                          IconButton(
                            tooltip: 'Team DM 💬',
                            icon: const Icon(Icons.chat_bubble_rounded,
                                color: Color(0xFF00FF88), size: 22),
                            onPressed: () {
                              final activeMatchId =
                                  activeMatch['id']?.toString() ?? '';
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => PrivateMatchRoomScreen(
                                    matchId: activeMatchId,
                                    myTeamId: myTeamIdInMatch,
                                    myTeamName: userMatchTeam?.name ?? 'My Team',
                                    opponentId: opponentTeamId,
                                    opponentName: team.name,
                                  ),
                                ),
                              );
                            },
                          ),
                          Padding(
                            padding: const EdgeInsets.only(right: 12),
                            child: Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF00FF88)
                                      .withOpacity(0.2),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: const Color(0xFF00FF88)),
                                ),
                                child: const Text('MATCH LIVE',
                                    style: TextStyle(
                                        color: Color(0xFF00FF88),
                                        fontWeight: FontWeight.bold,
                                        fontSize: 11)),
                              ),
                            ),
                          ),
                        ],
                      ] else ...[
                        // 3. OUTSIDER VIEW: NO DM, NO LIVE BADGE!
                        if (myLeaderTeams.isNotEmpty)
                          IconButton(
                            tooltip: 'Challenge Team',
                            icon: const Icon(Icons.flash_on_rounded,
                                color: Color(0xFF1877F2)),
                            onPressed: () => _handleChallenge(team, currentUid),
                          ),
                      ],
                      IconButton(
                        tooltip: 'Share Team',
                        icon: Icon(Icons.share_rounded, color: textPri),
                        onPressed: () {
                          AppShareService.shareTeam(
                            teamName: team.name,
                            teamTag: team.tag,
                            game: TeamService.displayGameLabel(team.game),
                            leaderName: team.leaderName,
                            wins: team.wins,
                            points: team.points >= (team.wins * 25) ? team.points : (team.wins * 25),
                          );
                        },
                      ),
                    ],
                  ),
                  body: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 🌟 ONLY SHOW ACTIVE MATCH CARD IF USER IS IN THE MATCH!
                        if (canAccessMatch)
                          Builder(
                            builder: (context) {
                              final activeMatchId =
                                  activeMatch['id']?.toString() ?? '';
                              final matchStatus = (activeMatch['status'] ?? '')
                                  .toString()
                                  .toLowerCase();
                              final proofStatus =
                                  (activeMatch['proof_status'] ?? '')
                                      .toString()
                                      .toLowerCase();
                              final adminNote = activeMatch['admin_note']
                                      ?.toString() ??
                                  'Invalid proof screenshot';

                              final submittedBy = (activeMatch[
                                          'submitted_by_team_id'] ??
                                      activeMatch['winner_team_id'] ??
                                      activeMatch['submitted_by'] ??
                                      '')
                                  .toString()
                                  .trim()
                                  .toLowerCase();
                              final myIdLower = myTeamIdInMatch.toLowerCase();
                              final myUuidLower = SupabaseService.toUuid(
                                      myTeamIdInMatch)
                                  .toLowerCase();
                              final isSubmitter = isMyOwnTeam &&
                                  submittedBy.isNotEmpty &&
                                  (submittedBy == targetUuid ||
                                      submittedBy == targetRawId ||
                                      submittedBy == myIdLower ||
                                      submittedBy == myUuidLower);

                              if (matchStatus == 'under_review' &&
                                  proofStatus == 'accepted') {
                                if (!isSubmitter)
                                  return const SizedBox.shrink();

                                if (!_autoCompletingMatchIds
                                    .contains(activeMatchId)) {
                                  _autoCompletingMatchIds.add(activeMatchId);
                                  Future.delayed(
                                      const Duration(seconds: 3), () async {
                                    try {
                                      await SupabaseService.client
                                          .from('active_matches')
                                          .update({'status': 'completed'}).eq(
                                              'id', activeMatchId);
                                    } catch (_) {}
                                    if (mounted) {
                                      setState(() {
                                        _completedMatchIds
                                            .add(activeMatchId);
                                      });
                                    }
                                  });
                                }

                                return Container(
                                  margin: const EdgeInsets.only(bottom: 14),
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1B5E20)
                                        .withOpacity(0.35),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                        color: const Color(0xFF00FF88),
                                        width: 1.5),
                                    boxShadow: [
                                      BoxShadow(
                                        color: const Color(0xFF00FF88)
                                            .withOpacity(0.12),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: const Row(
                                    children: [
                                      Icon(Icons.emoji_events_rounded,
                                          color: Color(0xFF00FF88), size: 24),
                                      SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          '✅ Proof Accepted - You Are Win! 🏆',
                                          style: TextStyle(
                                            color: Color(0xFF00FF88),
                                            fontWeight: FontWeight.bold,
                                            fontSize: 14,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }

                              final proofCount =
                                  (activeMatch['proof_upload_count'] as num?)
                                          ?.toInt() ??
                                      0;
                              final canAddMore = proofCount < 3;

                              if (matchStatus == 'rejected' ||
                                  (matchStatus == 'under_review' &&
                                      proofStatus == 'rejected')) {
                                if (!isSubmitter)
                                  return const SizedBox.shrink();

                                return Container(
                                  margin: const EdgeInsets.only(bottom: 14),
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF3B151A)
                                        .withOpacity(0.7),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                        color: const Color(0xFFFF4655),
                                        width: 1.5),
                                    boxShadow: [
                                      BoxShadow(
                                        color: const Color(0xFFFF4655)
                                            .withOpacity(0.15),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          const Icon(Icons.cancel_rounded,
                                              color: Color(0xFFFF4655),
                                              size: 22),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              '❌ Proof Rejected - $adminNote - Dubara Proof Add Karo (Attempts: $proofCount/3)',
                                              style: const TextStyle(
                                                color: Color(0xFFFF4655),
                                                fontWeight: FontWeight.bold,
                                                fontSize: 13,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 10),
                                      Align(
                                        alignment: Alignment.centerRight,
                                        child: ElevatedButton.icon(
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: canAddMore
                                                ? const Color(0xFFFF4655)
                                                : Colors.grey.shade700,
                                            foregroundColor: Colors.white,
                                            padding: const EdgeInsets
                                                .symmetric(
                                                horizontal: 14, vertical: 8),
                                            shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(8)),
                                          ),
                                          icon: Icon(
                                              canAddMore
                                                  ? Icons.upload_file_rounded
                                                  : Icons.block_rounded,
                                              size: 16),
                                          label: Text(
                                              canAddMore
                                                  ? 'Add Proof Again ($proofCount/3)'
                                                  : '❌ Proof Limit Reached (3/3)',
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 12)),
                                          onPressed: !canAddMore
                                              ? null
                                              : () async {
                                                  final ended =
                                                      await EndMatchBottomSheet.show(
                                                    context,
                                                    activeMatchId: activeMatchId,
                                                    myTeamId: myTeamIdInMatch,
                                                    opponentId: opponentTeamId,
                                                    myTeamName: isMyOwnTeam
                                                        ? team.name
                                                        : (userMatchTeam?.name ?? 'My Team'),
                                                    opponentName: isMyOwnTeam
                                                        ? (activeMatch[
                                                                'opponent_name'] ??
                                                            'Opponent')
                                                        : team.name,
                                                  );
                                                  if (ended == true && mounted) {
                                                    ScaffoldMessenger.of(context)
                                                        .showSnackBar(
                                                      SnackBar(
                                                        content: Text(
                                                            'proof_submitted_under_review'.tr()),
                                                        backgroundColor:
                                                            const Color(0xFFFFB800),
                                                      ),
                                                    );
                                                  }
                                                },
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }

                              if (matchStatus == 'under_review') {
                                if (!isSubmitter)
                                  return const SizedBox.shrink();

                                return Container(
                                  margin: const EdgeInsets.only(bottom: 14),
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF332A00)
                                        .withOpacity(0.6),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                        color: const Color(0xFFFFB800),
                                        width: 1.5),
                                    boxShadow: [
                                      BoxShadow(
                                        color: const Color(0xFFFFB800)
                                            .withOpacity(0.12),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(
                                          Icons.hourglass_top_rounded,
                                          color: Color(0xFFFFB800),
                                          size: 22),
                                      const SizedBox(width: 10),
                                      const Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '⏳ Your Proof Under Review',
                                              style: TextStyle(
                                                color: Color(0xFFFFB800),
                                                fontWeight: FontWeight.bold,
                                                fontSize: 14,
                                              ),
                                            ),
                                            SizedBox(height: 2),
                                            Text(
                                              'Admin is reviewing your submitted match proof.',
                                              style: TextStyle(
                                                  color: Color(0xFF8B949E),
                                                  fontSize: 11),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFFFB800),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: const Text('REVIEW',
                                            style: TextStyle(
                                                color: Colors.black,
                                                fontWeight: FontWeight.w900,
                                                fontSize: 10)),
                                      ),
                                    ],
                                  ),
                                );
                              }

                              return Container(
                                margin: const EdgeInsets.only(bottom: 14),
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF1B5E20)
                                      .withOpacity(0.35),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                      color: const Color(0xFF00FF88),
                                      width: 1.5),
                                  boxShadow: [
                                    BoxShadow(
                                      color: const Color(0xFF00FF88)
                                          .withOpacity(0.12),
                                      blurRadius: 8,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        const Icon(
                                            Icons
                                                .local_fire_department_rounded,
                                            color: Color(0xFF00FF88),
                                            size: 22),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: FutureBuilder<TeamModel?>(
                                            future: _teamService
                                                .getTeam(opponentTeamId),
                                            builder: (context, opSnap) {
                                              final opName = opSnap.data?.name ??
                                                  activeMatch['opponent_name']
                                                      ?.toString() ??
                                                  (!isMyOwnTeam
                                                      ? team.name
                                                      : 'Opponent Team');
                                              return Text(
                                                '🔥 Active Match vs $opName - Match is Live',
                                                style: const TextStyle(
                                                  color: Color(0xFF00FF88),
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 14,
                                                ),
                                              );
                                            },
                                          ),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFF00FF88),
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                          child: const Text('LIVE',
                                              style: TextStyle(
                                                  color: Colors.black,
                                                  fontWeight: FontWeight.w900,
                                                  fontSize: 10)),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.end,
                                      children: [
                                        ElevatedButton.icon(
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor:
                                                const Color(0xFF1877F2),
                                            foregroundColor: Colors.white,
                                            padding: const EdgeInsets
                                                .symmetric(
                                                horizontal: 14, vertical: 8),
                                            shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(8)),
                                            elevation: 0,
                                          ),
                                          icon: const Icon(
                                              Icons.chat_bubble_rounded,
                                              size: 15),
                                          label: const Text('Team DM 💬',
                                              style: TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 12)),
                                          onPressed: () {
                                            Navigator.push(
                                              context,
                                              MaterialPageRoute(
                                                builder: (_) =>
                                                    PrivateMatchRoomScreen(
                                                  matchId: activeMatchId,
                                                  myTeamId: myTeamIdInMatch,
                                                  myTeamName: isMyOwnTeam
                                                      ? team.name
                                                      : (userMatchTeam?.name ?? 'My Team'),
                                                  opponentId: opponentTeamId,
                                                  opponentName: isMyOwnTeam
                                                      ? (activeMatch[
                                                              'opponent_name'] ??
                                                          'Opponent')
                                                      : team.name,
                                                ),
                                              ),
                                            );
                                          },
                                        ),
                                        if (isMatchLeader) ...[
                                          const SizedBox(width: 8),
                                          ElevatedButton.icon(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor:
                                                  const Color(0xFFFF4655),
                                              foregroundColor: Colors.white,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 14,
                                                      vertical: 8),
                                              shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(8)),
                                            ),
                                            icon: const Icon(
                                                Icons.stop_circle_rounded,
                                                size: 16),
                                            label: const Text('End Match',
                                                style: TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 12)),
                                            onPressed: () async {
                                              final ended =
                                                  await EndMatchBottomSheet
                                                      .show(
                                                context,
                                                activeMatchId: activeMatchId,
                                                myTeamId: myTeamIdInMatch,
                                                opponentId: opponentTeamId,
                                                myTeamName: isMyOwnTeam
                                                    ? team.name
                                                    : (userMatchTeam?.name ?? 'My Team'),
                                                opponentName: isMyOwnTeam
                                                    ? (activeMatch[
                                                            'opponent_name'] ??
                                                        'Opponent')
                                                    : team.name,
                                              );
                                              if (ended == true) {
                                                if (mounted) {
                                                  setState(() {
                                                    _completedMatchIds.add(
                                                        activeMatchId);
                                                    _optimisticActiveMatches
                                                        .clear();
                                                  });
                                                  ScaffoldMessenger.of(
                                                          context)
                                                      .showSnackBar(
                                                    const SnackBar(
                                                      content: Text(
                                                          'Proof submitted! Under Review.'),
                                                      backgroundColor:
                                                          Color(0xFF00FF88),
                                                      duration:
                                                          Duration(seconds: 4),
                                                    ),
                                                  );
                                                }
                                              }
                                            },
                                          ),
                                        ],
                                      ],
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),

                        // Incoming / Outgoing Challenges (Own Team Only)
                        if (isMyOwnTeam) ...[
                          StreamBuilder<List<Map<String, dynamic>>>(
                            stream: SupabaseService.client
                                .from('challenges')
                                .stream(primaryKey: ['id'])
                                .eq('from_team_id',
                                    SupabaseService.toUuid(widget.teamId)),
                            builder: (context, outSnap) {
                              final outRows = outSnap.data;
                              if (outRows == null || outRows.isEmpty)
                                return const SizedBox.shrink();
                              final outgoingList = outRows
                                  .where((d) =>
                                      (d['status'] ?? '')
                                          .toString()
                                          .toLowerCase() ==
                                      'pending')
                                  .where((d) => !_cancelledChallengeIds
                                      .contains(d['id']?.toString()))
                                  .toList();
                              if (outgoingList.isEmpty)
                                return const SizedBox.shrink();

                              return Container(
                                width: double.infinity,
                                margin: const EdgeInsets.only(bottom: 14),
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: cardColor,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                      color: const Color(0xFFFF6B00)
                                          .withOpacity(0.6),
                                      width: 1.5),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        const Icon(Icons.send_rounded,
                                            color: Color(0xFFFF6B00), size: 18),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            'My Outgoing Requests',
                                            style: TextStyle(
                                              color: textPri,
                                              fontWeight: FontWeight.bold,
                                              fontSize: 15,
                                            ),
                                          ),
                                        ),
                                        Text('${outgoingList.length} Sent',
                                            style: const TextStyle(
                                                color: Color(0xFFFF6B00),
                                                fontWeight: FontWeight.bold,
                                                fontSize: 11)),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    ...outgoingList.map((doc) {
                                      final challengeId = doc['id'];
                                      final toTeamName = doc['to_team_name']
                                              ?.toString() ??
                                          'Opponent Team';

                                      return Container(
                                        margin: const EdgeInsets.only(bottom: 8),
                                        padding: const EdgeInsets.all(12),
                                        decoration: BoxDecoration(
                                          color: cardSec,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                'Challenge sent to $toTeamName',
                                                style: TextStyle(
                                                    color: textPri,
                                                    fontSize: 13,
                                                    fontWeight: FontWeight.bold),
                                              ),
                                            ),
                                            ElevatedButton(
                                              onPressed: () => _cancelChallenge(
                                                  challengeId.toString()),
                                              style: ElevatedButton.styleFrom(
                                                backgroundColor:
                                                    const Color(0xFFFF4655),
                                                padding: const EdgeInsets.symmetric(
                                                    horizontal: 10, vertical: 4),
                                                minimumSize: const Size(0, 30),
                                              ),
                                              child: const Text('CANCEL',
                                                  style: TextStyle(
                                                      fontWeight: FontWeight.bold,
                                                      fontSize: 11)),
                                            ),
                                          ],
                                        ),
                                      );
                                    }),
                                  ],
                                ),
                              );
                            },
                          ),

                          StreamBuilder<List<Map<String, dynamic>>>(
                            stream: SupabaseService.client
                                .from('challenges')
                                .stream(primaryKey: ['id'])
                                .eq('to_team_id',
                                    SupabaseService.toUuid(widget.teamId)),
                            builder: (context, incSnap) {
                              final incRows = incSnap.data;
                              if (incRows == null || incRows.isEmpty)
                                return const SizedBox.shrink();
                              final incomingList = incRows
                                  .where((d) =>
                                      (d['status'] ?? '')
                                          .toString()
                                          .toLowerCase() ==
                                      'pending')
                                  .where((d) => !_acceptedChallengeIds
                                      .contains(d['id']?.toString()))
                                  .toList();
                              if (incomingList.isEmpty)
                                return const SizedBox.shrink();

                              return Container(
                                width: double.infinity,
                                margin: const EdgeInsets.only(bottom: 14),
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: cardColor,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                      color: const Color(0xFF00FF88)
                                          .withOpacity(0.5),
                                      width: 1.5),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        const Icon(Icons.flash_on_rounded,
                                            color: Color(0xFF00FF88), size: 18),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            'Incoming Challenges',
                                            style: TextStyle(
                                              color: textPri,
                                              fontWeight: FontWeight.bold,
                                              fontSize: 15,
                                            ),
                                          ),
                                        ),
                                        Text('${incomingList.length} New',
                                            style: const TextStyle(
                                                color: Color(0xFF00FF88),
                                                fontWeight: FontWeight.bold,
                                                fontSize: 11)),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    ...incomingList.map((doc) {
                                      final challengeId = doc['id'];
                                      final fromTeamName =
                                          doc['from_team_name']?.toString() ??
                                              'Opponent Team';
                                      final fromTeamId =
                                          doc['from_team_id']?.toString() ??
                                              '';
                                      final toTeamId =
                                          doc['to_team_id']?.toString() ??
                                              widget.teamId;
                                      final isAccepting =
                                          _acceptingChallengeIds.contains(
                                              challengeId.toString());

                                      return Container(
                                        margin: const EdgeInsets.only(bottom: 8),
                                        padding: const EdgeInsets.all(12),
                                        decoration: BoxDecoration(
                                          color: cardSec,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '$fromTeamName challenged your team!',
                                              style: TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 13.5,
                                                  color: textPri),
                                            ),
                                            const SizedBox(height: 8),
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: OutlinedButton(
                                                    onPressed: isAccepting
                                                        ? null
                                                        : () =>
                                                            _handleRejectChallenge(
                                                                challengeId
                                                                    .toString()),
                                                    style: OutlinedButton
                                                        .styleFrom(
                                                      foregroundColor:
                                                          const Color(
                                                              0xFFFF4655),
                                                      side: const BorderSide(
                                                          color: Color(
                                                              0xFFFF4655)),
                                                    ),
                                                    child: const Text('REJECT'),
                                                  ),
                                                ),
                                                const SizedBox(width: 10),
                                                Expanded(
                                                  child: ElevatedButton(
                                                    onPressed: isAccepting
                                                        ? null
                                                        : () =>
                                                            _handleAcceptChallenge(
                                                              challengeId:
                                                                  challengeId
                                                                      .toString(),
                                                              fromTeamId:
                                                                  fromTeamId,
                                                              toTeamId:
                                                                  toTeamId,
                                                              fromTeamName:
                                                                  fromTeamName,
                                                              challengeData: doc,
                                                            ),
                                                    style: ElevatedButton
                                                        .styleFrom(
                                                      backgroundColor:
                                                          const Color(
                                                              0xFF00FF88),
                                                      foregroundColor:
                                                          Colors.black,
                                                    ),
                                                    child: isAccepting
                                                        ? const Text('Accepting...')
                                                        : const Text('ACCEPT'),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      );
                                    }),
                                  ],
                                ),
                              );
                            },
                          ),
                        ],

                        // TEAM SHOWCASE CARD (Publicly Visible)
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: cardColor,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: borderColor),
                          ),
                          child: Row(
                            children: [
                              GestureDetector(
                                onTap: () => _showLogoDialog(
                                    context, team.logo, team.name),
                                child: Container(
                                  width: 72,
                                  height: 72,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: cardSec,
                                    border: Border.all(
                                        color: const Color(0xFFFF6B00),
                                        width: 2),
                                    image: team.logo.isNotEmpty
                                        ? DecorationImage(
                                            image: CachedNetworkImageProvider(
                                              team.logo,
                                              cacheKey: team.logo,
                                              maxWidth: 256,
                                              maxHeight: 256,
                                            ),
                                            fit: BoxFit.cover)
                                        : null,
                                  ),
                                  child: team.logo.isEmpty
                                      ? Center(
                                          child: Icon(Icons.shield_rounded,
                                              color: textSec, size: 36))
                                      : null,
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            team.name,
                                            style: TextStyle(
                                                color: textPri,
                                                fontWeight: FontWeight.w900,
                                                fontSize: 18),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 7, vertical: 2.5),
                                          decoration: BoxDecoration(
                                            color: isDark
                                                ? const Color(0xFFFF6B00)
                                                    .withOpacity(0.2)
                                                : const Color(0xFFFFEDD5),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            border: Border.all(
                                              color: isDark
                                                  ? const Color(0xFFFF6B00)
                                                      .withOpacity(0.45)
                                                  : const Color(0xFFEA580C),
                                              width: 0.9,
                                            ),
                                          ),
                                          child: Text(
                                            team.tag,
                                            style: TextStyle(
                                                color: isDark
                                                    ? const Color(0xFFFF6B00)
                                                    : const Color(0xFFC2410C),
                                                fontWeight: FontWeight.w900,
                                                fontSize: 11),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 5),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? const Color(0xFF00FF88)
                                                .withOpacity(0.15)
                                            : const Color(0xFFD1FAE5),
                                        borderRadius:
                                            BorderRadius.circular(6),
                                        border: Border.all(
                                          color: isDark
                                              ? const Color(0xFF00FF88)
                                                  .withOpacity(0.45)
                                              : const Color(0xFF059669),
                                          width: 0.9,
                                        ),
                                      ),
                                      child: Text(
                                        'Game: ${TeamService.displayGameLabel(team.game)}',
                                        style: TextStyle(
                                            color: isDark
                                                ? const Color(0xFF00FF88)
                                                : const Color(0xFF065F46),
                                            fontWeight: FontWeight.w900,
                                            fontSize: 11),
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Flexible(
                                          child: Text(
                                            '👑 Team Leader: ${team.leaderName}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                                color: isDark ? textSec : const Color(0xFF1E293B),
                                                fontWeight: FontWeight.w700,
                                                fontSize: 12),
                                          ),
                                        ),
                                        if (team.leaderId.trim().isNotEmpty)
                                          UserBlueTickBadge(
                                            userId: team.leaderId,
                                            size: 13,
                                            padding: const EdgeInsets.only(left: 4),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),

                          // Stats
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: cardColor,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: borderColor),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceAround,
                              children: [
                                _buildRecordStat(
                                    'WINS',
                                    '${team.wins}',
                                    isDark
                                        ? const Color(0xFF00FF88)
                                        : const Color(0xFF047857)),
                                _buildDivider(),
                                _buildRecordStat(
                                    'LOSSES',
                                    '${team.losses}',
                                    isDark
                                        ? const Color(0xFFFF4655)
                                        : const Color(0xFFB91C1C)),
                                _buildDivider(),
                                _buildRecordStat(
                                    'DRAWS',
                                    '${team.draws}',
                                    isDark
                                        ? const Color(0xFFFFB020)
                                        : const Color(0xFFB45309)),
                                _buildDivider(),
                                _buildRecordStat(
                                    'POINTS',
                                    '${team.points >= (team.wins * 25) ? team.points : (team.wins * 25)}',
                                    isDark
                                        ? const Color(0xFFFF6B00)
                                        : const Color(0xFFC2410C)),
                              ],
                            ),
                          ),
                        const SizedBox(height: 16),

                        // Weekly Team Coins & Per-Game Rank Summary Card (4-Member Breakdown)
                        ValueListenableBuilder<int>(
                          valueListenable: TeamService.teamWalletRefreshTick,
                          builder: (context, _, __) =>
                              _buildWeeklyTeamCoinsSection(team),
                        ),
                        const SizedBox(height: 16),

                        if (team.description.isNotEmpty) ...[
                          _buildSectionHeader('Description'),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: cardSec,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: borderColor),
                            ),
                            child: Text(
                              team.description,
                              style: TextStyle(
                                  color: textPri,
                                  fontSize: 13,
                                  height: 1.4),
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],

                        if (team.requirements.isNotEmpty) ...[
                          _buildSectionHeader('Requirements'),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: cardSec,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                  color: const Color(0xFFFFB020)
                                      .withOpacity(0.3)),
                            ),
                            child: Text(
                              team.requirements,
                              style: TextStyle(
                                  color: textPri,
                                  fontSize: 13,
                                  height: 1.4),
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],

                        // Join Requests (Leader Only)
                        if (isLeader && team.pendingJoinRequests.isNotEmpty) ...[
                          _buildSectionHeader(
                              'Pending Requests (${team.pendingJoinRequests.length})'),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: cardColor,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                  color:
                                      const Color(0xFF00FF88).withOpacity(0.4)),
                            ),
                            child: Column(
                              children:
                                  team.pendingJoinRequests.map((uid) {
                                final cleanUid = uid.trim();
                                final isProcessing =
                                    _processingJoinRequestUids.contains(cleanUid);
                                return FutureBuilder<Map<String, String>>(
                                  future: _fetchUserProfile(cleanUid),
                                  builder: (context, snap) {
                                    final userData = snap.data;
                                    final isLoading = snap.connectionState ==
                                            ConnectionState.waiting &&
                                        userData == null;
                                    final displayName = isLoading
                                        ? 'Loading player...'
                                        : ((userData?['displayName'] ??
                                                    userData?['username'] ??
                                                    '')
                                                .trim()
                                                .isNotEmpty
                                            ? (userData?['displayName'] ??
                                                    userData?['username'] ??
                                                    'Gamer')
                                                .trim()
                                            : 'Gamer');
                                    final handle =
                                        (userData?['handle'] ?? '').trim();
                                    final gamerId =
                                        (userData?['gamerId'] ?? '').trim();
                                    final avatarUrl =
                                        (userData?['avatar'] ?? '').trim();

                                    final subtitleParts = <String>[];
                                    if (!isLoading &&
                                        handle.isNotEmpty &&
                                        handle.toLowerCase() !=
                                            displayName.toLowerCase()) {
                                      subtitleParts.add('@$handle');
                                    }
                                    if (!isLoading && gamerId.isNotEmpty) {
                                      subtitleParts.add('Game ID: $gamerId');
                                    }
                                    final subtitle = subtitleParts.join(' • ');

                                    return Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 6),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: InkWell(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              onTap: cleanUid.isNotEmpty
                                                  ? () {
                                                      Navigator.push(
                                                        context,
                                                        MaterialPageRoute(
                                                          builder: (_) =>
                                                              GamerProfileScreen(
                                                            userId: cleanUid,
                                                          ),
                                                        ),
                                                      );
                                                    }
                                                  : null,
                                              child: Row(
                                                children: [
                                                  CircleAvatar(
                                                    radius: 18,
                                                    backgroundColor: cardSec,
                                                    backgroundImage:
                                                        avatarUrl.isNotEmpty
                                                            ? CachedNetworkImageProvider(
                                                                avatarUrl)
                                                            : null,
                                                    child: avatarUrl.isEmpty
                                                        ? Icon(Icons.person,
                                                            color: textSec,
                                                            size: 18)
                                                        : null,
                                                  ),
                                                  const SizedBox(width: 10),
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Row(
                                                          children: [
                                                            Flexible(
                                                              child: Text(
                                                                displayName,
                                                                maxLines: 1,
                                                                overflow: TextOverflow
                                                                    .ellipsis,
                                                                style: TextStyle(
                                                                  color: textPri,
                                                                  fontWeight:
                                                                      FontWeight.bold,
                                                                  fontSize: 13.5,
                                                                ),
                                                              ),
                                                            ),
                                                            if (cleanUid.isNotEmpty)
                                                              UserBlueTickBadge(
                                                                userId: cleanUid,
                                                                size: 13.5,
                                                                padding: const EdgeInsets.only(left: 4),
                                                              ),
                                                          ],
                                                        ),
                                                        if (subtitle
                                                            .isNotEmpty) ...[
                                                          const SizedBox(
                                                              height: 2),
                                                          Text(
                                                            subtitle,
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                            style: TextStyle(
                                                              color: textSec,
                                                              fontSize: 11.5,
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
                                          if (isProcessing)
                                            const Padding(
                                              padding: EdgeInsets.symmetric(
                                                  horizontal: 14),
                                              child: SizedBox(
                                                width: 18,
                                                height: 18,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                  color: Color(0xFF00FF88),
                                                ),
                                              ),
                                            )
                                          else ...[
                                            IconButton(
                                              tooltip: 'Reject Request',
                                              icon: const Icon(
                                                Icons.close_rounded,
                                                color: Color(0xFFFF4655),
                                                size: 21,
                                              ),
                                              onPressed: () =>
                                                  _handleRejectJoinRequest(
                                                team: team,
                                                requesterUid: cleanUid,
                                                requesterName:
                                                    displayName ==
                                                            'Loading player...'
                                                        ? 'Player'
                                                        : displayName,
                                              ),
                                            ),
                                            IconButton(
                                              tooltip: team.isFull
                                                  ? 'Team Full (4/4)'
                                                  : 'Accept Request',
                                              icon: Icon(
                                                Icons.check_rounded,
                                                color: team.isFull
                                                    ? Colors.grey
                                                    : const Color(0xFF00FF88),
                                                size: 23,
                                              ),
                                              onPressed: () =>
                                                  _handleAcceptJoinRequest(
                                                team: team,
                                                requesterUid: cleanUid,
                                                requesterName:
                                                    displayName ==
                                                            'Loading player...'
                                                        ? 'Player'
                                                        : displayName,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    );
                                  },
                                );
                              }).toList(),
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],

                        _buildSectionHeader('Team Members (${team.memberCount}/${TeamModel.maxMembers})'),
                        FutureBuilder<Map<String, dynamic>>(
                          initialData: _teamService.getCachedTeamWeeklyStats(team.id),
                          future: _teamService.getTeamWeeklyCoinStats(team),
                          builder: (context, weeklySnap) {
                            final Map<String, dynamic>? weeklyData =
                                weeklySnap.data ?? _teamService.getCachedTeamWeeklyStats(team.id);
                            final List<Map<String, dynamic>> memberBreakdown =
                                List<Map<String, dynamic>>.from(
                                    weeklyData?['memberBreakdown'] ?? const []);
                            final Map<String, int> memberCoinsMap = {};
                            int breakdownSum = 0;
                            for (final entry in memberBreakdown) {
                              final String uidKey = (entry['userId'] ?? '').toString().trim();
                              final int c = (entry['weeklyCoins'] as num?)?.toInt() ?? 0;
                              if (c > 0) breakdownSum += c;
                              if (uidKey.isNotEmpty) {
                                final String lower = uidKey.toLowerCase();
                                final String uuidLower =
                                    SupabaseService.toUuid(uidKey).toLowerCase();
                                memberCoinsMap[lower] = c;
                                memberCoinsMap[uuidLower] = c;
                              }
                            }
                            final int rawWeeklyCoins =
                                (weeklyData?['weeklyCoins'] as num?)?.toInt() ?? 0;
                            final int totalTeamCoins =
                                rawWeeklyCoins > breakdownSum ? rawWeeklyCoins : breakdownSum;
                            final bool isDarkMembers =
                                Theme.of(context).brightness == Brightness.dark;
                            final Color memberGreen = isDarkMembers
                                ? const Color(0xFF00FF88)
                                : const Color(0xFF059669);
                            final Color memberOrange = isDarkMembers
                                ? const Color(0xFFFF9800)
                                : const Color(0xFFD97706);
                            final String viewerLower = currentUid.trim().toLowerCase();
                            final String viewerUuidLower = currentUid.trim().isNotEmpty
                                ? SupabaseService.toUuid(currentUid.trim()).toLowerCase()
                                : '';

                            return Container(
                              decoration: BoxDecoration(
                                color: cardColor,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: borderColor),
                              ),
                              child: ListView.separated(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                itemCount: team.memberDetails.isNotEmpty
                                    ? team.memberDetails.length
                                    : team.members.length,
                                separatorBuilder: (c, i) => Divider(
                                    color: borderColor, height: 1),
                                itemBuilder: (context, index) {
                                  String memberId = '';
                                  String memberName = 'Member';
                                  String memberAvatar = '';
                                  String role = 'Member';

                                  if (team.memberDetails.isNotEmpty &&
                                      index < team.memberDetails.length) {
                                    final d = team.memberDetails[index];
                                    memberId = (d['id'] ?? '').toString();
                                    memberName =
                                        (d['name'] ?? 'Member').toString();
                                    memberAvatar =
                                        (d['avatar'] ?? '').toString();
                                    role = (d['role'] ?? 'Member').toString();
                                  } else {
                                    memberId = team.members[index];
                                    memberName = memberId == team.leaderId
                                        ? team.leaderName
                                        : 'Member';
                                    role = memberId == team.leaderId
                                        ? 'Leader'
                                        : 'Member';
                                  }

                                  final String cleanMemberId = memberId.trim();
                                  final String memberLower = cleanMemberId.toLowerCase();
                                  final String memberUuidLower = cleanMemberId.isNotEmpty
                                      ? SupabaseService.toUuid(cleanMemberId).toLowerCase()
                                      : '';
                                  final bool isThisLeader = memberId == team.leaderId;
                                  final bool isCurrentUser = viewerLower.isNotEmpty &&
                                      (memberLower == viewerLower ||
                                          (memberUuidLower.isNotEmpty &&
                                              memberUuidLower == viewerUuidLower));
                                  final int memberCoins = memberCoinsMap[memberLower] ??
                                      memberCoinsMap[memberUuidLower] ??
                                      0;
                                  final double shareRatio = totalTeamCoins > 0
                                      ? (memberCoins / totalTeamCoins).clamp(0.0, 1.0)
                                      : 0.0;
                                  final bool isDefaultName = memberName == 'Player' ||
                                      memberName == 'Member' ||
                                      memberName.isEmpty ||
                                      memberName.toLowerCase().startsWith('user_');

                                  return FutureBuilder<Map<String, String>>(
                                    future: isDefaultName
                                        ? _fetchUserProfile(memberId)
                                        : Future.value({
                                            'username': memberName,
                                            'avatar': memberAvatar
                                          }),
                                    builder: (context, snap) {
                                      final snapData = snap.data;
                                      final snapUsername = snapData?['username'];
                                      final snapAvatar = snapData?['avatar'];
                                      final resolvedName =
                                          (snapUsername != null &&
                                                  snapUsername != 'Player')
                                              ? snapUsername
                                              : (isDefaultName
                                                  ? (snap.connectionState ==
                                                          ConnectionState.waiting
                                                      ? '...'
                                                      : memberName)
                                                  : memberName);
                                      final resolvedAvatar =
                                          (snapAvatar != null &&
                                                  snapAvatar.isNotEmpty)
                                              ? snapAvatar
                                              : memberAvatar;

                                      return InkWell(
                                        onTap: memberId.isNotEmpty
                                            ? () {
                                                Navigator.push(
                                                  context,
                                                  MaterialPageRoute(
                                                    builder: (_) =>
                                                        GamerProfileScreen(userId: memberId),
                                                  ),
                                                );
                                              }
                                            : null,
                                        borderRadius: BorderRadius.circular(10),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 10,
                                          ),
                                          child: Row(
                                            crossAxisAlignment: CrossAxisAlignment.center,
                                            children: [
                                              CircleAvatar(
                                                radius: 18,
                                                backgroundColor: cardSec,
                                                backgroundImage: resolvedAvatar.isNotEmpty
                                                    ? CachedNetworkImageProvider(
                                                        resolvedAvatar,
                                                        cacheKey: resolvedAvatar,
                                                        maxWidth: 128,
                                                        maxHeight: 128,
                                                      )
                                                    : null,
                                                child: resolvedAvatar.isEmpty
                                                    ? Text(
                                                        resolvedName.isNotEmpty
                                                            ? resolvedName[0]
                                                                .toUpperCase()
                                                            : 'M',
                                                        style: TextStyle(
                                                            color: textPri,
                                                            fontWeight:
                                                                FontWeight.bold))
                                                    : null,
                                              ),
                                              const SizedBox(width: 11),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Row(
                                                      children: [
                                                        Flexible(
                                                          child: Text(
                                                            resolvedName,
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: TextStyle(
                                                              color: textPri,
                                                              fontWeight: FontWeight.bold,
                                                              fontSize: 13.5,
                                                            ),
                                                          ),
                                                        ),
                                                        if (memberId.trim().isNotEmpty)
                                                          UserBlueTickBadge(
                                                            userId: memberId,
                                                            size: 14,
                                                            padding: const EdgeInsets.only(left: 4),
                                                          ),
                                                        if (isCurrentUser) ...[
                                                          const SizedBox(width: 5),
                                                          Container(
                                                            padding: const EdgeInsets
                                                                .symmetric(
                                                              horizontal: 5,
                                                              vertical: 1.5,
                                                            ),
                                                            decoration: BoxDecoration(
                                                              color: memberGreen
                                                                  .withOpacity(0.16),
                                                              borderRadius:
                                                                  BorderRadius.circular(4),
                                                            ),
                                                            child: Text(
                                                              'YOU',
                                                              style: TextStyle(
                                                                color: memberGreen,
                                                                fontSize: 9,
                                                                fontWeight: FontWeight.w900,
                                                              ),
                                                            ),
                                                          ),
                                                        ],
                                                        const SizedBox(width: 6),
                                                        Container(
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                            horizontal: 6,
                                                            vertical: 2,
                                                          ),
                                                          decoration: BoxDecoration(
                                                            color: isThisLeader
                                                                ? const Color(0xFFFF6B00)
                                                                    .withOpacity(0.18)
                                                                : cardSec,
                                                            borderRadius:
                                                                BorderRadius.circular(5),
                                                          ),
                                                          child: Text(
                                                            isThisLeader
                                                                ? '👑 LEADER'
                                                                : role.toUpperCase(),
                                                            style: TextStyle(
                                                              color: isThisLeader
                                                                  ? const Color(0xFFFF6B00)
                                                                  : textSec,
                                                              fontWeight: FontWeight.bold,
                                                              fontSize: 9.5,
                                                            ),
                                                          ),
                                                        ),
                                                        const Spacer(),
                                                        const SizedBox(width: 6),
                                                        Text(
                                                          '+${NumberFormat('#,###').format(memberCoins)} Coins',
                                                          style: TextStyle(
                                                            color: memberCoins > 0
                                                                ? memberGreen
                                                                : textSec,
                                                            fontWeight: FontWeight.w800,
                                                            fontSize: 11.5,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                    const SizedBox(height: 6),
                                                    ClipRRect(
                                                      borderRadius:
                                                          BorderRadius.circular(4),
                                                      child: LinearProgressIndicator(
                                                        value: shareRatio,
                                                        minHeight: 4.5,
                                                        backgroundColor: isDarkMembers
                                                            ? Colors.black26
                                                            : const Color(0xFFE2E8F0),
                                                        valueColor:
                                                            AlwaysStoppedAnimation<Color>(
                                                          isThisLeader
                                                              ? memberOrange
                                                              : memberGreen,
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
                                    },
                                  );
                                },
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 16),

                        // Match History (With Protected Proof Screenshots)
                        _buildMatchHistorySection(team, currentUid, userTeams),
                        const SizedBox(height: 20),
                      ],
                    ),
                  ),

                  // 🌟 DYNAMIC BOTTOM BAR (OUTSIDERS CANNOT DM OR END MATCH)
                  bottomNavigationBar: Container(
                    padding: EdgeInsets.only(
                      left: 16,
                      right: 16,
                      top: 10,
                      bottom: MediaQuery.of(context).padding.bottom + 10,
                    ),
                    decoration: BoxDecoration(
                      color: cardColor,
                      border: Border(
                          top:
                              BorderSide(color: borderColor, width: 1)),
                    ),
                    child: Builder(
                      builder: (context) {
                        // 1. User is viewing their own team
                        if (isViewedMyTeam) {
                          final bool isTeamLeader = team.isLeader(currentUid);
                          if (!isTeamLeader && team.isMember(currentUid)) {
                            return Row(
                              children: [
                                Expanded(
                                  flex: 1,
                                  child: Container(
                                    height: 48,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF1877F2).withOpacity(0.15),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                          color: const Color(0xFF1877F2), width: 1.2),
                                    ),
                                    child: Center(
                                      child: Text(
                                        'your_own_team'.tr(),
                                        style: TextStyle(
                                          color: Color(0xFF1877F2),
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  flex: 1,
                                  child: SizedBox(
                                    height: 48,
                                    child: ElevatedButton.icon(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: const Color(0xFFDC2626),
                                        foregroundColor: Colors.white,
                                        iconColor: Colors.white,
                                        shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(10)),
                                        elevation: 0,
                                      ),
                                      icon: const Icon(
                                        Icons.exit_to_app_rounded,
                                        size: 18,
                                        color: Colors.white,
                                      ),
                                      label: const Text(
                                        'Leave Team',
                                        style: TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.w900,
                                            fontSize: 13),
                                      ),
                                      onPressed: () async {
                                        final confirm = await showDialog<bool>(
                                          context: context,
                                          builder: (ctx) => AlertDialog(
                                            backgroundColor: ThemeService.card,
                                            title: Text('Leave Team?',
                                                style: TextStyle(
                                                    color: ThemeService.textPrimary,
                                                    fontWeight: FontWeight.bold)),
                                            content: Text(
                                                'Are you sure you want to leave ${team.name}?',
                                                style: TextStyle(
                                                    color: ThemeService.textSecondary)),
                                            actions: [
                                              TextButton(
                                                onPressed: () => Navigator.pop(ctx, false),
                                                child: Text('Cancel',
                                                    style: TextStyle(
                                                        color: ThemeService.textSecondary)),
                                              ),
                                              ElevatedButton(
                                                style: ElevatedButton.styleFrom(
                                                    backgroundColor:
                                                        const Color(0xFFFF4655)),
                                                onPressed: () => Navigator.pop(ctx, true),
                                                child: const Text('Leave',
                                                    style: TextStyle(
                                                        color: Colors.white)),
                                              ),
                                            ],
                                          ),
                                        );

                                        if (confirm != true) return;

                                        setState(() => _isActionLoading = true);
                                        final success = await _teamService.leaveTeam(
                                          teamId: team.id,
                                          userId: currentUid,
                                        );
                                        setState(() => _isActionLoading = false);

                                        if (mounted) {
                                          if (success) {
                                            ScaffoldMessenger.of(context).showSnackBar(
                                              const SnackBar(
                                                content: Text('✅ You have left the team'),
                                                backgroundColor: Color(0xFF2E7D32),
                                              ),
                                            );
                                            Navigator.pop(context);
                                          } else {
                                            ScaffoldMessenger.of(context).showSnackBar(
                                              const SnackBar(
                                                content: Text('Failed to leave team'),
                                                backgroundColor: Color(0xFFFF4655),
                                              ),
                                            );
                                          }
                                        }
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            );
                          }

                          return Container(
                            width: double.infinity,
                            height: 48,
                            decoration: BoxDecoration(
                              color: const Color(0xFF1877F2).withOpacity(0.15),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                  color: const Color(0xFF1877F2), width: 1.2),
                            ),
                            child: Center(
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const Icon(Icons.shield_rounded,
                                      color: Color(0xFF1877F2), size: 18),
                                  const SizedBox(width: 8),
                                  Text(
                                    'your_own_team'.tr(),
                                    style: TextStyle(
                                      color: Color(0xFF1877F2),
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }

                        // 2. User is OPPONENT in Live Match (Allowed to DM & End Match)
                        if (canAccessMatch && isMatchOpponent) {
                          return Row(
                            children: [
                              Expanded(
                                child: SizedBox(
                                  height: 46,
                                  child: ElevatedButton.icon(
                                    onPressed: () {
                                      final activeMatchId =
                                          activeMatch['id']?.toString() ?? '';
                                      Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                          builder: (_) =>
                                              PrivateMatchRoomScreen(
                                            matchId: activeMatchId,
                                            myTeamId: myTeamIdInMatch,
                                            myTeamName: userMatchTeam?.name ?? 'My Team',
                                            opponentId: opponentTeamId,
                                            opponentName: team.name,
                                          ),
                                        ),
                                      );
                                    },
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: const Color(0xFF1877F2),
                                      foregroundColor: Colors.white,
                                      shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(10)),
                                      elevation: 0,
                                    ),
                                    icon: const Icon(
                                        Icons.chat_bubble_rounded,
                                        size: 16),
                                    label: const Text(
                                      'Team DM 💬',
                                      style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13),
                                    ),
                                  ),
                                ),
                              ),
                              if (isMatchLeader) ...[
                                const SizedBox(width: 10),
                                Expanded(
                                  child: SizedBox(
                                    height: 46,
                                    child: ElevatedButton.icon(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor:
                                            const Color(0xFFFF4655),
                                        foregroundColor: Colors.white,
                                        shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(10)),
                                        elevation: 0,
                                      ),
                                      icon: const Icon(
                                          Icons.stop_circle_rounded,
                                          size: 16),
                                      label: const Text(
                                        'End Match',
                                        style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 13),
                                      ),
                                      onPressed: () async {
                                        final activeMatchId =
                                            activeMatch['id']?.toString() ??
                                                '';
                                        final ended =
                                            await EndMatchBottomSheet.show(
                                          context,
                                          activeMatchId: activeMatchId,
                                          myTeamId: myTeamIdInMatch,
                                          opponentId: opponentTeamId,
                                          myTeamName: userMatchTeam?.name ?? 'My Team',
                                          opponentName: team.name,
                                        );
                                        if (ended == true && mounted) {
                                          setState(() {
                                            _completedMatchIds
                                                .add(activeMatchId);
                                            _optimisticActiveMatches.clear();
                                          });
                                        }
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          );
                        }

                        // 3. OUTSIDER / NON-MEMBER (Strictly Join & Challenge Only)
                        return StreamBuilder<List<Map<String, dynamic>>>(
                          stream: myTeamId.isNotEmpty
                              ? SupabaseService.client
                                  .from('challenges')
                                  .stream(primaryKey: ['id'])
                                  .eq('from_team_id',
                                      SupabaseService.toUuid(myTeamId))
                              : Stream.value([]),
                          builder: (context, cSnap) {
                            final challenges = cSnap.data ?? [];
                            final rawTeamId = widget.teamId.toLowerCase();
                            final pendingDoc = challenges.firstWhere(
                              (d) {
                                final toId =
                                    d['to_team_id']?.toString().toLowerCase();
                                final st = (d['status'] ?? '')
                                    .toString()
                                    .toLowerCase();
                                final id = d['id']?.toString() ?? '';
                                return (toId == targetUuid ||
                                        toId == rawTeamId) &&
                                    st == 'pending' &&
                                    !_cancelledChallengeIds.contains(id);
                              },
                              orElse: () => {},
                            );

                            final bool isPending = pendingDoc.isNotEmpty;

                            return Row(
                              children: [
                                if (!team.isMember(currentUid)) ...[
                                  Builder(builder: (context) {
                                    final bool isRequested =
                                        hasRequested || _hasRequestedLocally;
                                    final bool isTeamFull = team.isFull;
                                    return Expanded(
                                      flex: 2,
                                      child: SizedBox(
                                        height: 46,
                                        child: OutlinedButton.icon(
                                          onPressed: (isRequested ||
                                                  isTeamFull ||
                                                  _isActionLoading)
                                              ? null
                                              : () => _handleJoinRequest(
                                                  team, currentUid),
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: textPri,
                                            side: BorderSide(
                                              color: isRequested
                                                  ? const Color(0xFFFFB800)
                                                      .withOpacity(0.5)
                                                  : borderColor,
                                            ),
                                            backgroundColor: cardSec,
                                            shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(10)),
                                          ),
                                          icon: Icon(
                                            isTeamFull
                                                ? Icons.group_off_rounded
                                                : (isRequested
                                                    ? Icons.hourglass_top_rounded
                                                    : Icons.person_add_rounded),
                                            size: 16,
                                            color: isTeamFull
                                                ? textSec
                                                : (isRequested
                                                    ? const Color(0xFFFFB800)
                                                    : const Color(0xFF00FF88)),
                                          ),
                                          label: Text(
                                            isTeamFull
                                                ? 'Full (4/4)'
                                                : (isRequested
                                                    ? 'Requested ⏳'
                                                    : 'Join Team'),
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 12,
                                              color: isTeamFull
                                                  ? textSec
                                                  : (isRequested
                                                      ? const Color(0xFFFFB800)
                                                      : textPri),
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  }),
                                  const SizedBox(width: 10),
                                ],
                                Expanded(
                                  flex: 3,
                                  child: SizedBox(
                                    height: 46,
                                    child: isPending
                                        ? Row(
                                            children: [
                                              Expanded(
                                                child: Container(
                                                  height: 46,
                                                  decoration: BoxDecoration(
                                                    color: cardSec,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            10),
                                                    border: Border.all(
                                                        color: const Color(
                                                            0xFFFFB800)),
                                                  ),
                                                  child: const Center(
                                                    child: Text(
                                                      'REQUESTED ⏳',
                                                      style: TextStyle(
                                                        color: Color(
                                                            0xFFFFB800),
                                                        fontWeight:
                                                            FontWeight.w900,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              SizedBox(
                                                height: 46,
                                                child: ElevatedButton(
                                                  style: ElevatedButton
                                                      .styleFrom(
                                                    backgroundColor:
                                                        const Color(
                                                            0xFFFF4655),
                                                    foregroundColor:
                                                        Colors.white,
                                                    shape:
                                                        RoundedRectangleBorder(
                                                            borderRadius:
                                                                BorderRadius
                                                                    .circular(
                                                                        10)),
                                                    elevation: 0,
                                                  ),
                                                  onPressed: () =>
                                                      _cancelChallenge(
                                                          pendingDoc['id']
                                                                  ?.toString() ??
                                                              ''),
                                                  child: const Text('CANCEL',
                                                      style: TextStyle(
                                                          fontWeight:
                                                              FontWeight.bold,
                                                          fontSize: 11)),
                                                ),
                                              ),
                                            ],
                                          )
                                        : ElevatedButton.icon(
                                            onPressed: () => _handleChallenge(
                                                team, currentUid),
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor:
                                                  const Color(0xFF1877F2),
                                              foregroundColor: Colors.white,
                                              shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          10)),
                                              elevation: 0,
                                            ),
                                            icon: const Icon(
                                                Icons.flash_on_rounded,
                                                size: 18,
                                                color: Colors.white),
                                            label: const Text(
                                              'Challenge Team',
                                              style: TextStyle(
                                                fontWeight: FontWeight.w900,
                                                fontSize: 13,
                                              ),
                                            ),
                                          ),
                                  ),
                                ),
                              ],
                            );
                          },
                        );
                      },
                    ),
                  ),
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

  void _showWeeklyRulesAndPrivacySheet({
    required BuildContext context,
    required TeamModel team,
    required String displayGameLabel,
    required String currencyLabel,
    required int rewardPool,
    required String primaryRewardAmount,
    required int equalShare,
    required String weekRangeLabel,
  }) {
    final bool isDark = ThemeService.isDarkMode;
    final Color cardColor = ThemeService.card;
    final Color cardSec = ThemeService.cardSecondary;
    final Color borderColor = ThemeService.border;
    final Color textPri = ThemeService.textPrimary;
    final Color textSec = ThemeService.textSecondary;
    final Color greenText = isDark ? const Color(0xFF00FF88) : const Color(0xFF047857);
    final Color goldText = isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E);

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: cardColor,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        Widget buildRuleItem({
          required IconData icon,
          required Color iconColor,
          required String title,
          required String subtitle,
        }) {
          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cardSec,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: iconColor.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: iconColor, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: textPri,
                          fontWeight: FontWeight.w900,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        style: TextStyle(
                          color: textSec,
                          fontSize: 12,
                          height: 1.38,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: borderColor,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Icon(Icons.verified_user_rounded, color: greenText, size: 22),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Weekly 7-Day Rules & Privacy',
                        style: TextStyle(
                          color: textPri,
                          fontWeight: FontWeight.w900,
                          fontSize: 16,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(ctx),
                      icon: Icon(Icons.close_rounded, color: textSec, size: 20),
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                buildRuleItem(
                  icon: Icons.account_balance_wallet_rounded,
                  iconColor: goldText,
                  title: 'Personal Wallet First',
                  subtitle:
                      'Earned G-Coins go to your Personal Wallet first. Members manually contribute coins to boost ${team.name}\'s weekly total for $displayGameLabel.',
                ),
                buildRuleItem(
                  icon: Icons.emoji_events_rounded,
                  iconColor: greenText,
                  title: '#1 Team Weekly Prize ($primaryRewardAmount / Member)',
                  subtitle:
                      'At week\'s end ($weekRangeLabel), the Rank #1 team in $displayGameLabel unlocks ${NumberFormat('#,###').format(rewardPool)} PKR in $currencyLabel, split equally ($equalShare PKR share per active member, up to ${TeamModel.maxMembers}).',
                ),
                buildRuleItem(
                  icon: Icons.autorenew_rounded,
                  iconColor: const Color(0xFF38BDF8),
                  title: 'Persistent Team Wallet & Coin Safety',
                  subtitle:
                      'Your Personal Wallet and Team Wallet G-Coins remain safely preserved across app updates and weekly cycles until used for tournament entries.',
                ),
                buildRuleItem(
                  icon: Icons.lock_outline_rounded,
                  iconColor: const Color(0xFFA855F7),
                  title: 'Privacy & Fair Play',
                  subtitle:
                      'Only public gaming handles, team rank, and coin contributions are displayed.',
                ),
                const SizedBox(height: 4),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: greenText,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text(
                      'Got It',
                      style: TextStyle(
                        color: Colors.black,
                        fontWeight: FontWeight.w900,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _showContributeCoinsToTeamDialog(
    TeamModel team, {
    required int currentTeamCoins,
  }) async {
    final String uid = _uid.trim();
    if (uid.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please sign in to transfer G-Coins to your Team Wallet.'),
          backgroundColor: Color(0xFFFF4655),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    int livePersonalCoins = WalletRepository.instance.currentGCoins;
    try {
      final refreshed = await WalletRepository.instance
          .refreshForCurrentUser(userId: uid, force: true)
          .timeout(const Duration(seconds: 6));
      livePersonalCoins = refreshed;
    } catch (_) {
      livePersonalCoins = WalletRepository.instance.currentGCoins;
    }

    if (!mounted) return;

    final TextEditingController amountCtrl = TextEditingController(
      text: livePersonalCoins >= 2000
          ? '2000'
          : (livePersonalCoins > 0 ? livePersonalCoins.toString() : ''),
    );
    bool isSubmitting = false;
    String? inlineError;
    final List<int> presets = [500, 1000, 2000, 5000, 8000];

    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final bool dark = ThemeService.isDarkMode;
            final Color surface = ThemeService.card;
            final Color secBg = ThemeService.cardSecondary;
            final Color borderCol = ThemeService.border;
            final Color textPri = ThemeService.textPrimary;
            final Color textSec = ThemeService.textSecondary;
            final Color goldAccent =
                dark ? const Color(0xFFFFD700) : const Color(0xFFB45309);
            final Color greenAccent =
                dark ? const Color(0xFF00FF88) : const Color(0xFF059669);

            Future<void> submitTransfer() async {
              if (isSubmitting) return;
              FocusScope.of(ctx).unfocus();
              final String rawText =
                  amountCtrl.text.replaceAll(',', '').trim();
              final int? parsed = int.tryParse(rawText);
              if (parsed == null || parsed <= 0) {
                setDialogState(() {
                  inlineError = 'Enter a valid G-Coin amount greater than 0.';
                });
                return;
              }
              if (parsed > livePersonalCoins) {
                setDialogState(() {
                  inlineError =
                      'Insufficient Personal Wallet balance (${NumberFormat('#,###').format(livePersonalCoins)} G-Coins available).';
                });
                return;
              }

              setDialogState(() {
                isSubmitting = true;
                inlineError = null;
              });

              try {
                final res = await _teamService
                    .contributePersonalCoinsToTeam(
                      userId: uid,
                      team: team,
                      amount: parsed,
                    )
                    .timeout(
                      const Duration(seconds: 15),
                      onTimeout: () => <String, dynamic>{
                        'success': false,
                        'contributed': 0,
                        'message':
                            'Transfer timed out while contacting the server. Please refresh and check your balance before retrying.',
                      },
                    );

                final bool ok = res['success'] == true;
                final String msg = (res['message'] ??
                        (ok
                            ? 'Transferred ${NumberFormat('#,###').format(parsed)} G-Coins to ${team.name} Team Wallet!'
                            : 'Could not transfer coins to Team Wallet.'))
                    .toString();

                if (ok) {
                  try {
                    await WalletRepository.instance
                        .refreshForCurrentUser(userId: uid, force: true)
                        .timeout(const Duration(seconds: 5));
                  } catch (_) {}
                  if (ctx.mounted) {
                    Navigator.of(ctx).pop();
                  }
                  if (mounted) {
                    setState(() {});
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(
                        SnackBar(
                          content: Text(
                            msg,
                            style: const TextStyle(
                              color: Colors.black,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          backgroundColor: const Color(0xFF00FF88),
                          behavior: SnackBarBehavior.floating,
                          duration: const Duration(seconds: 4),
                        ),
                      );
                  }
                } else {
                  setDialogState(() {
                    isSubmitting = false;
                    inlineError = msg;
                  });
                }
              } catch (e) {
                setDialogState(() {
                  isSubmitting = false;
                  inlineError = 'Transfer failed: $e';
                });
              }
            }

            return Dialog(
              backgroundColor: surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(color: borderCol, width: 1.2),
              ),
              insetPadding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 24,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: goldAccent.withOpacity(0.16),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: goldAccent.withOpacity(0.5),
                            ),
                          ),
                          child: Icon(
                            Icons.account_balance_wallet_rounded,
                            color: goldAccent,
                            size: 18,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Add G-Coins to Team Wallet',
                                style: TextStyle(
                                  color: textPri,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${team.name} [${team.tag}] • ${TeamService.displayGameLabel(team.game)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: textSec,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed:
                              isSubmitting ? null : () => Navigator.of(ctx).pop(),
                          icon: Icon(Icons.close_rounded, color: textSec),
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: secBg,
                              borderRadius: BorderRadius.circular(11),
                              border: Border.all(color: borderCol),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'PERSONAL WALLET',
                                  style: TextStyle(
                                    color: textSec,
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${NumberFormat('#,###').format(livePersonalCoins)} G',
                                  style: TextStyle(
                                    color: greenAccent,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: secBg,
                              borderRadius: BorderRadius.circular(11),
                              border: Border.all(color: borderCol),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'TEAM WALLET',
                                  style: TextStyle(
                                    color: textSec,
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${NumberFormat('#,###').format(currentTeamCoins)} G',
                                  style: TextStyle(
                                    color: goldAccent,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Amount to transfer',
                      style: TextStyle(
                        color: textPri,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      controller: amountCtrl,
                      enabled: !isSubmitting,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: TextStyle(
                        color: textPri,
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                      ),
                      decoration: InputDecoration(
                        hintText: 'e.g. 2000',
                        hintStyle: TextStyle(
                          color: textSec.withOpacity(0.7),
                          fontWeight: FontWeight.w600,
                        ),
                        prefixIcon: Icon(
                          Icons.monetization_on_rounded,
                          color: goldAccent,
                          size: 19,
                        ),
                        suffixText: 'G-Coins',
                        suffixStyle: TextStyle(
                          color: textSec,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                        filled: true,
                        fillColor: secBg,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: borderCol),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: borderCol),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: goldAccent, width: 1.4),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final preset in presets)
                          InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: isSubmitting
                                ? null
                                : () {
                                    setDialogState(() {
                                      amountCtrl.text = preset.toString();
                                      inlineError = null;
                                    });
                                  },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: secBg,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: goldAccent.withOpacity(0.45),
                                ),
                              ),
                              child: Text(
                                '+${NumberFormat('#,###').format(preset)}',
                                style: TextStyle(
                                  color: goldAccent,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ),
                        if (livePersonalCoins > 0)
                          InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: isSubmitting
                                ? null
                                : () {
                                    setDialogState(() {
                                      amountCtrl.text =
                                          livePersonalCoins.toString();
                                      inlineError = null;
                                    });
                                  },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: greenAccent.withOpacity(0.14),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: greenAccent.withOpacity(0.55),
                                ),
                              ),
                              child: Text(
                                'Max',
                                style: TextStyle(
                                  color: greenAccent,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (inlineError != null && inlineError!.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFF4655).withOpacity(0.12),
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: const Color(0xFFFF4655).withOpacity(0.45),
                          ),
                        ),
                        child: Text(
                          inlineError!,
                          style: const TextStyle(
                            color: Color(0xFFFF4655),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: isSubmitting
                                ? null
                                : () => Navigator.of(ctx).pop(),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: textSec,
                              side: BorderSide(color: borderCol),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(11),
                              ),
                            ),
                            child: const Text(
                              'Cancel',
                              style: TextStyle(fontWeight: FontWeight.w800),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: ElevatedButton.icon(
                            onPressed: isSubmitting ? null : submitTransfer,
                            icon: isSubmitting
                                ? const SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.black,
                                    ),
                                  )
                                : const Icon(
                                    Icons.send_rounded,
                                    size: 16,
                                    color: Colors.black,
                                  ),
                            label: Text(
                              isSubmitting
                                  ? 'Transferring...'
                                  : 'Transfer to Team',
                              style: const TextStyle(
                                color: Colors.black,
                                fontWeight: FontWeight.w900,
                                fontSize: 13,
                              ),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF00FF88),
                              foregroundColor: Colors.black,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(11),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    amountCtrl.dispose();
  }

  Widget _buildWeeklyTeamCoinsSection(TeamModel team) {
    final cardColor = ThemeService.card;
    final cardSec = ThemeService.cardSecondary;
    final borderColor = ThemeService.border;
    final textPri = ThemeService.textPrimary;
    final textSec = ThemeService.textSecondary;

    final cachedStats = _teamService.getCachedTeamWeeklyStats(team.id);
    return FutureBuilder<Map<String, dynamic>>(
      initialData: cachedStats,
      future: _teamService.getTeamWeeklyCoinStats(team),
      builder: (context, snap) {
        final data = snap.data ?? cachedStats;
        final List<Map<String, dynamic>> memberBreakdown =
            List<Map<String, dynamic>>.from(data?['memberBreakdown'] ?? const []);
        final int breakdownSum = memberBreakdown.fold<int>(
          0,
          (sum, m) => sum + ((m['weeklyCoins'] as num?)?.toInt() ?? 0),
        );
        final int rawWeeklyCoins = (data?['weeklyCoins'] as num?)?.toInt() ?? 0;
        final int weeklyCoins = memberBreakdown.isNotEmpty ? breakdownSum : rawWeeklyCoins;

        final int weeklyRank = (data?['weeklyRank'] as num?)?.toInt() ??
            (team.weeklyRank > 0 ? team.weeklyRank : 1);
        final int totalTeamsInGame = (data?['totalTeamsInGame'] as num?)?.toInt() ?? 1;
        final int rewardPool = TeamService.weeklyGameRewardPkr;
        final int memberCount =
            ((data?['memberCount'] as num?)?.toInt() ?? team.memberCount).clamp(1, TeamModel.maxMembers);
        final int equalShare = TeamService.getEqualPkrShare(memberCount);
        final String displayGameLabel = TeamService.displayGameLabel(team.game);
        final String currencyLabel = TeamService.getGameCurrencyLabel(displayGameLabel);
        final String weekRangeLabel = (data?['weekRangeLabel'] ?? TeamService.getWeekRangeLabel()).toString();

        final String shareRewardLabel =
            CoinWalletScreen.getConsistentRewardLabelForShare(
          team.game,
          equalShare,
        );
        final String primaryRewardAmount = shareRewardLabel.contains('(')
            ? shareRewardLabel.split('(').first.trim()
            : shareRewardLabel.trim();
        final String formattedEqualShare = NumberFormat('#,###').format(equalShare);
        final String pkrShareText = '$formattedEqualShare PKR Share';

        final bool isTopRank = weeklyRank == 1 && weeklyCoins > 0;
        final bool isClaimUnlocked = data?['isClaimEligible'] == true;
        final String concludedWeekKey =
            (data?['concludedWeekKey'] ?? TeamService.getConcludedWeekKey()).toString();
        final bool isDark = ThemeService.isDarkMode;
        final Color goldText = isDark ? const Color(0xFFFFD700) : const Color(0xFF92400E);
        final Color goldBg =
            isDark ? const Color(0xFFFFD700).withOpacity(0.16) : const Color(0xFFFEF3C7);
        final Color goldBorder =
            isDark ? const Color(0xFFFFD700).withOpacity(0.6) : const Color(0xFFD97706);
        final Color greenText = isDark ? const Color(0xFF00FF88) : const Color(0xFF047857);
        final Color greenBadgeText = isDark ? const Color(0xFF00FF88) : const Color(0xFF065F46);
        final Color greenBg =
            isDark ? const Color(0xFF00FF88).withOpacity(0.14) : const Color(0xFFD1FAE5);
        final Color greenBorder =
            isDark ? const Color(0xFF00FF88).withOpacity(0.55) : const Color(0xFF059669);

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragEnd: (details) {
            final velocity = details.primaryVelocity ?? 0;
            if (velocity < -180 && _teamWalletRewardsTab == 0) {
              setState(() => _teamWalletRewardsTab = 1);
            } else if (velocity > 180 && _teamWalletRewardsTab == 1) {
              setState(() => _teamWalletRewardsTab = 0);
            }
          },
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: cardColor,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isTopRank ? goldBorder : greenBorder,
                width: 1.3,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Title & Weekly Cycle Badge
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: _teamWalletRewardsTab == 0 ? goldBg : greenBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: (_teamWalletRewardsTab == 0 ? goldBorder : greenBorder)
                              .withOpacity(0.5),
                        ),
                      ),
                      child: Text(
                        _teamWalletRewardsTab == 0 ? '🪙' : '🎁',
                        style: const TextStyle(fontSize: 18),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _teamWalletRewardsTab == 0
                                ? 'Team G-Coins ($displayGameLabel)'
                                : 'Team Rewards ($displayGameLabel)',
                            style: TextStyle(
                              color: textPri,
                              fontWeight: FontWeight.w900,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _teamWalletRewardsTab == 0
                                ? 'Cycle: $weekRangeLabel • $memberCount/${TeamModel.maxMembers} Members'
                                : '${team.points} Pts • ${team.wins} Wins • 1,500 Scale UC / Diamonds',
                            style: TextStyle(
                              color: textSec,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: isTopRank ? goldBg : greenBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: isTopRank ? goldBorder : greenBorder,
                        ),
                      ),
                      child: Text(
                        '${weeklyRank == 1 ? '🥇 ' : ''}Rank #$weeklyRank / $totalTeamsInGame',
                        style: TextStyle(
                          color: isTopRank ? goldText : greenBadgeText,
                          fontWeight: FontWeight.w900,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // Left / Right Swipeable Tab Switcher: 🪙 Team G-Coins vs 🎁 Team Rewards
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: cardSec,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: borderColor),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(9),
                          onTap: () => setState(() => _teamWalletRewardsTab = 0),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 8),
                            decoration: BoxDecoration(
                              color: _teamWalletRewardsTab == 0
                                  ? goldBg
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(9),
                              border: Border.all(
                                color: _teamWalletRewardsTab == 0
                                    ? goldBorder
                                    : Colors.transparent,
                              ),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Text('🪙', style: TextStyle(fontSize: 13)),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    'G-Coins (${NumberFormat('#,###').format(weeklyCoins)})',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: _teamWalletRewardsTab == 0 ? goldText : textSec,
                                      fontWeight: _teamWalletRewardsTab == 0
                                          ? FontWeight.w900
                                          : FontWeight.w700,
                                      fontSize: 11.8,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(9),
                          onTap: () => setState(() => _teamWalletRewardsTab = 1),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
                            decoration: BoxDecoration(
                              color: _teamWalletRewardsTab == 1
                                  ? greenBg
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(9),
                              border: Border.all(
                                color: _teamWalletRewardsTab == 1
                                    ? greenBorder
                                    : Colors.transparent,
                              ),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Text('🎁', style: TextStyle(fontSize: 12.5)),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      'Rewards (UC / Diamonds)',
                                      maxLines: 1,
                                      style: TextStyle(
                                        color: _teamWalletRewardsTab == 1
                                            ? greenBadgeText
                                            : textSec,
                                        fontWeight: _teamWalletRewardsTab == 1
                                            ? FontWeight.w900
                                            : FontWeight.w700,
                                        fontSize: 11.2,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1.5),
                      child: Icon(
                        Icons.swipe_rounded,
                        size: 12,
                        color: textSec.withOpacity(0.8),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        _teamWalletRewardsTab == 0
                            ? 'Swipe left or tap Rewards for Weekly & Tournament UC/Diamonds →'
                            : '← Swipe right or tap G-Coins for Team Coin Contributions',
                        softWrap: true,
                        style: TextStyle(
                          color: textSec,
                          fontSize: 10.2,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                if (snap.connectionState == ConnectionState.waiting && memberBreakdown.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: greenText,
                        ),
                      ),
                    ),
                  )
                else
                  StreamBuilder<List<Map<String, dynamic>>>(
                    stream: _rewardClaimsStream ?? SupabaseService.getRealtimeRewardClaims(),
                    builder: (context, claimsSnap) {
                      final List<Map<String, dynamic>> allClaims = [
                        ...SupabaseService.cachedRewardClaims,
                        ...(claimsSnap.data ?? const <Map<String, dynamic>>[]),
                      ];
                      final String currentWeekKey = TeamService.getWeekCycleKey();
                      final String normalizedTeamGameKey =
                          CoinWalletScreen.normalizeGameKeyForClaim(team.game);
                      final resetInfo = TeamService.evaluateTeamRewardCycleReset(
                        team: team,
                        allClaims: allClaims,
                        weekKey: currentWeekKey,
                      );
                      final bool isTeamDeliveredRoundExpired24h =
                          (resetInfo['isDeliveredExpired24h'] as bool?) ?? false;
                      final bool hasActiveTeamRewardCycle =
                          (resetInfo['hasActiveTeamRewardCycle'] as bool?) ?? false;
                      final bool effectiveTeamClaimUnlocked =
                          isClaimUnlocked || hasActiveTeamRewardCycle;

                      final String viewerUid = _uid.trim();
                      final String viewerLower = viewerUid.toLowerCase();
                      final String viewerUuidLower = viewerUid.isNotEmpty
                          ? SupabaseService.toUuid(viewerUid).toLowerCase()
                          : '';
                      final String teamIdLower = team.id.trim().toLowerCase();
                      final String teamUuidLower = teamIdLower.isNotEmpty
                          ? SupabaseService.toUuid(team.id.trim()).toLowerCase()
                          : '';
                      final bool inBreakdown = viewerUid.isNotEmpty &&
                          memberBreakdown.any((m) {
                            final mUid = (m['userId'] ?? '').toString().trim();
                            if (mUid.isEmpty) return false;
                            return mUid.toLowerCase() == viewerLower ||
                                SupabaseService.toUuid(mUid).toLowerCase() == viewerUuidLower;
                          });
                      final bool inStatsMemberIds = viewerUid.isNotEmpty &&
                          (data?['memberIds'] is List) &&
                          (data!['memberIds'] as List).any((rawM) {
                            final mUid = rawM.toString().trim();
                            if (mUid.isEmpty) return false;
                            return mUid.toLowerCase() == viewerLower ||
                                SupabaseService.toUuid(mUid).toLowerCase() == viewerUuidLower;
                          });
                      final bool inCachedUserTeams = viewerUid.isNotEmpty &&
                          (_teamService.getCachedUserTeams(viewerUid) ?? const <TeamModel>[])
                              .any((ut) {
                            final utLower = ut.id.trim().toLowerCase();
                            if (utLower.isEmpty) return false;
                            return utLower == teamIdLower ||
                                SupabaseService.toUuid(ut.id.trim()).toLowerCase() ==
                                    teamUuidLower;
                          });
                      final bool isViewerTeamMember = viewerUid.isNotEmpty &&
                          (team.isMember(viewerUid) ||
                              inBreakdown ||
                              inStatsMemberIds ||
                              inCachedUserTeams);

                      final String activeCycleWeekKey =
                          (resetInfo['activeCycleWeekKey'] ?? '').toString().trim();

                      Map<String, dynamic>? findRawMemberClaim(String memberId) {
                        final cleanM = memberId.trim();
                        if (cleanM.isEmpty) return null;
                        final cleanMLower = cleanM.toLowerCase();
                        final cleanMUuidLower =
                            SupabaseService.toUuid(cleanM).toLowerCase();

                        final List<Map<String, dynamic>> memberGameClaims = [];
                        final Set<String> redeemedWeeks = <String>{};

                        for (final c in allClaims) {
                          if (SupabaseService.isRewardClaimDeletedInSession(c)) continue;
                          final cUid = (c['user_id'] ?? '').toString().trim();
                          final cLower = cUid.toLowerCase();
                          final cUuidLower = cUid.isNotEmpty
                              ? SupabaseService.toUuid(cUid).toLowerCase()
                              : '';
                          final bool userMatches = cUid == cleanM ||
                              cLower == cleanMLower ||
                              (cleanMUuidLower.isNotEmpty && cUuidLower == cleanMUuidLower);
                          if (!userMatches) continue;
                          if (TeamService.isWinProofSubmissionRow(c) ||
                              TeamService.isTournamentRewardClaimRow(c)) {
                            continue;
                          }
                          final cWeek = (c['week_key'] ?? '').toString().trim();
                          if (cWeek.isEmpty || cWeek.toLowerCase().startsWith('tourn_')) {
                            continue;
                          }
                          final String baseW = cWeek.contains('_r')
                              ? cWeek.split('_r').first.trim()
                              : cWeek;
                          if (!TeamService.isConcludedWeeklyCycleKey(baseW)) continue;
                          final String cNormGame =
                              TeamService.resolveClaimOrTournamentGame(
                            c,
                            team: team,
                            allowTeamGameFallback: false,
                          );
                          if (cNormGame != TeamService.normalizeGame(team.game)) {
                            continue;
                          }
                          if (!TeamService.claimStrictlyMatchesTeam(c, team)) {
                            continue;
                          }
                          final String status =
                              (c['status'] ?? 'pending').toString().trim().toLowerCase();
                          if (status == 'rejected' || status == 'deleted') continue;
                          memberGameClaims.add(c);
                          if (TeamService.isRedeemedOrSubmittedClaim(c)) {
                            if (baseW.isNotEmpty) redeemedWeeks.add(baseW);
                            if (cWeek.isNotEmpty) redeemedWeeks.add(cWeek);
                          }
                        }

                        // 1. Check first if this specific user has already claimed for THIS team in a concluded cycle
                        for (final c in memberGameClaims) {
                          if (!TeamService.isRedeemedOrSubmittedClaim(c)) continue;
                          final cWeek = (c['week_key'] ?? '').toString().trim();
                          final String baseW = cWeek.contains('_r')
                              ? cWeek.split('_r').first.trim()
                              : cWeek;
                          final bool weekMatches = cWeek == currentWeekKey ||
                              baseW == currentWeekKey ||
                              (concludedWeekKey.isNotEmpty &&
                                  (cWeek == concludedWeekKey || baseW == concludedWeekKey)) ||
                              (activeCycleWeekKey.isNotEmpty &&
                                  (cWeek == activeCycleWeekKey || baseW == activeCycleWeekKey));
                          if (weekMatches) {
                            return c;
                          }
                        }

                        if (hasActiveTeamRewardCycle &&
                            activeCycleWeekKey.isNotEmpty &&
                            TeamService.hasUserClaimedInSession(
                              userId: cleanM,
                              gameKey: normalizedTeamGameKey,
                              weekKeys: [activeCycleWeekKey],
                            )) {
                          return <String, dynamic>{
                            'user_id': cleanMUuidLower,
                            'team_id': team.id,
                            'team_name': '${team.name} [${team.tag}]',
                            'game_name': team.game,
                            'week_key': activeCycleWeekKey,
                            'status': 'pending',
                          };
                        }

                        // 2. Otherwise check for a valid 'unclaimed' weekly reward ONLY during the
                        //    post-week-end claim window for the strictly concluded week & verified member.
                        if (TeamService.isWeeklyClaimWindowOpen() &&
                            TeamService.isUserStrictMemberOfTeam(team, cleanM)) {
                          for (final c in memberGameClaims) {
                            if (TeamService.isUnclaimedRewardClaim(c)) {
                              final cWeek = (c['week_key'] ?? '').toString().trim();
                              final baseW = cWeek.contains('_r')
                                  ? cWeek.split('_r').first.trim()
                                  : cWeek;
                              if (baseW != concludedWeekKey ||
                                  !TeamService.isConcludedWeeklyCycleKey(baseW)) {
                                continue;
                              }
                              if (!redeemedWeeks.contains(baseW) &&
                                  !redeemedWeeks.contains(cWeek)) {
                                return c;
                              }
                            }
                          }
                        }

                        return null;
                      }

                      // Find Tournament Win reward claim for a specific member
                      Map<String, dynamic>? findMemberTournamentClaim(String memberId) {
                        final cleanM = memberId.trim();
                        if (cleanM.isEmpty) return null;
                        final cleanMLower = cleanM.toLowerCase();
                        final cleanMUuidLower =
                            SupabaseService.toUuid(cleanM).toLowerCase();

                        final Set<String> redeemedTournKeys = <String>{};
                        final List<Map<String, dynamic>> memberTournClaims = [];

                        for (final c in allClaims) {
                          if (TeamService.isWinProofSubmissionRow(c) ||
                              SupabaseService.isRewardClaimDeletedInSession(c)) {
                            continue;
                          }
                          final cUid = (c['user_id'] ?? '').toString().trim();
                          final cLower = cUid.toLowerCase();
                          final cUuidLower = cUid.isNotEmpty
                              ? SupabaseService.toUuid(cUid).toLowerCase()
                              : '';
                          final bool userMatches = cUid == cleanM ||
                              cLower == cleanMLower ||
                              (cleanMUuidLower.isNotEmpty && cUuidLower == cleanMUuidLower);
                          if (!userMatches) continue;
                          final cWeek = (c['week_key'] ?? '').toString().trim();
                          final cId = (c['id'] ?? '').toString().trim().toLowerCase();
                          if (!cWeek.toLowerCase().startsWith('tourn_') &&
                              !cId.startsWith('tourn_win_')) {
                            continue;
                          }
                          if (cWeek.toLowerCase().startsWith('tourn_') &&
                              (TeamService.isCachedTournamentWeeklyReward(
                                        cWeek,
                                      ) !=
                                      true ||
                                  TeamService.isCachedTournamentProofApproved(
                                        cWeek,
                                        allClaims: allClaims,
                                      ) !=
                                      true)) {
                            continue;
                          }
                          final String cNormGame =
                              TeamService.resolveClaimOrTournamentGame(
                            c,
                            team: team,
                            allowTeamGameFallback: false,
                          );
                          if (cNormGame != TeamService.normalizeGame(team.game)) {
                            continue;
                          }
                          if (!TeamService.claimStrictlyMatchesTeam(c, team)) {
                            continue;
                          }
                          final String status =
                              (c['status'] ?? 'pending').toString().trim().toLowerCase();
                          if (status == 'rejected' || status == 'deleted') continue;
                          memberTournClaims.add(c);
                          if (TeamService.isRedeemedOrSubmittedClaim(c)) {
                            final baseW = cWeek.contains('_r')
                                ? cWeek.split('_r').first.trim()
                                : cWeek;
                            if (baseW.isNotEmpty) redeemedTournKeys.add(baseW);
                            if (cWeek.isNotEmpty) redeemedTournKeys.add(cWeek);
                          }
                        }

                        // Check unclaimed tournament win first (only if not permanently locked)
                        for (final c in memberTournClaims) {
                          if (TeamService.isUnclaimedRewardClaim(c)) {
                            final cWeek = (c['week_key'] ?? '').toString().trim();
                            final baseW = TeamService.normalizeBaseTournamentWeekKey(cWeek);
                            final bool lockedForWk =
                                SupabaseService.isTournamentClaimLockedForUser(
                                  userId: cleanM,
                                  weekKey: baseW,
                                  gameName: normalizedTeamGameKey,
                                );
                            if (!lockedForWk &&
                                !redeemedTournKeys.contains(baseW) &&
                                !redeemedTournKeys.contains(cWeek)) {
                              return c;
                            }
                          }
                        }
                        // Otherwise return the latest submitted/delivered tournament win claim
                        for (final c in memberTournClaims) {
                          if (TeamService.isRedeemedOrSubmittedClaim(c)) {
                            return c;
                          }
                        }
                        // Fallback to permanent tournament claim lock ONLY if it strictly belongs to THIS team
                        final Map<String, dynamic>? permanentLock =
                            SupabaseService.getPermanentTournamentClaimLock(
                              userId: cleanM,
                              gameName: normalizedTeamGameKey,
                            );
                        if (permanentLock != null &&
                            TeamService.claimStrictlyMatchesTeam(permanentLock, team)) {
                          return <String, dynamic>{
                            'claim_code': permanentLock['claim_code'] ?? '#TRW-LOCKED',
                            'user_id': cleanM,
                            'team_id': permanentLock['team_id'] ?? team.id,
                            'team_name': permanentLock['team_name'] ?? '${team.name} [${team.tag}]',
                            'week_key': permanentLock['week_key'] ?? 'tourn_${team.id}',
                            'game_name': normalizedTeamGameKey,
                            'player_uid': permanentLock['player_uid'] ?? 'N/A',
                            'player_ign': permanentLock['player_ign'] ?? '',
                            'reward_label': permanentLock['reward_label'] ?? '$primaryRewardAmount • 1,500 PKR Scale',
                            'share_amount_pkr': permanentLock['share_amount_pkr'] ?? 375,
                            'status': permanentLock['status'] ?? 'delivered',
                            'delivered_at': permanentLock['delivered_at'],
                          };
                        }
                        return null;
                      }

                      bool isClaimDeliveredAndExpired24h(Map<String, dynamic>? claim) {
                        if (claim == null) return false;
                        final String status =
                            (claim['status'] ?? '').toString().trim().toLowerCase();
                        if (status != 'delivered') return false;
                        final DateTime? deliveredAt =
                            TeamService.parseDeliveredAtUtc(claim);
                        if (deliveredAt == null) return false;
                        return DateTime.now().toUtc().difference(deliveredAt) >=
                            const Duration(hours: 24);
                      }

                      final List<Map<String, dynamic>> rowsToRender =
                          memberBreakdown.isNotEmpty
                              ? memberBreakdown.take(TeamModel.maxMembers).toList()
                              : team.cappedMembers.map((uid) {
                                  final isMemberLeader = team.isLeader(uid);
                                  final fallbackHandle = isMemberLeader
                                      ? TeamModel.sanitizePublicHandle(
                                          team.leaderName,
                                          fallback: 'Leader',
                                        )
                                      : (team.memberNames[uid] ?? 'Gamer');
                                  return <String, dynamic>{
                                    'userId': uid,
                                    'handle': fallbackHandle,
                                    'role': isMemberLeader ? 'Leader' : 'Member',
                                    'weeklyCoins': team.memberWeeklyCoins[uid] ?? 0,
                                  };
                                }).toList();

                      // Tournament Win Reward state for current viewer (computed before Tab 0 so it can be shown persistently)
                      final Map<String, dynamic>? viewerTournamentClaim =
                          isViewerTeamMember ? findMemberTournamentClaim(viewerUid) : null;
                      final String specificTournWeekKey =
                          (viewerTournamentClaim?['week_key'] ?? '').toString().trim();
                      final bool isExplicitUnclaimedTournRow =
                          TeamService.isUnclaimedRewardClaim(viewerTournamentClaim);
                      final Map<String, dynamic>? rawPermanentTournLock =
                          isViewerTeamMember
                              ? SupabaseService.getPermanentTournamentClaimLock(
                                  userId: viewerUid,
                                  weekKey: specificTournWeekKey.isNotEmpty
                                      ? specificTournWeekKey
                                      : null,
                                  gameName: normalizedTeamGameKey,
                                )
                              : null;
                      final Map<String, dynamic>? viewerPermanentTournLock =
                          (rawPermanentTournLock != null &&
                                  TeamService.claimStrictlyMatchesTeam(
                                      rawPermanentTournLock, team))
                              ? rawPermanentTournLock
                              : null;
                      final bool hasViewerPermanentTournLock =
                          !isExplicitUnclaimedTournRow &&
                          viewerPermanentTournLock != null;
                      final bool hasViewerUnclaimedTournamentWin =
                          isExplicitUnclaimedTournRow ||
                          (!hasViewerPermanentTournLock &&
                              TeamService.isUnclaimedRewardClaim(viewerTournamentClaim));
                      final bool hasViewerClaimedTournamentWin =
                          !isExplicitUnclaimedTournRow &&
                          (hasViewerPermanentTournLock ||
                              TeamService.isRedeemedOrSubmittedClaim(viewerTournamentClaim));
                      final bool isViewerTournamentWinDelivered =
                          !isExplicitUnclaimedTournRow &&
                          ((viewerTournamentClaim?['status'] ?? '')
                                      .toString()
                                      .trim()
                                      .toLowerCase() ==
                                  'delivered' ||
                              (viewerPermanentTournLock?['status'] ?? '')
                                      .toString()
                                      .trim()
                                      .toLowerCase() ==
                                  'delivered');
                      final String viewerTournWeekKey =
                          (viewerTournamentClaim?['week_key'] ??
                                  viewerPermanentTournLock?['week_key'] ??
                                  'tourn_${team.id}')
                              .toString()
                              .trim();
                      final bool hasSessionClaimedTourn = isViewerTeamMember &&
                          TeamService.hasUserClaimedInSession(
                            userId: viewerUid,
                            gameKey: normalizedTeamGameKey,
                            weekKeys: [viewerTournWeekKey],
                          );
                      final bool effectiveViewerClaimedTournament =
                          hasViewerClaimedTournamentWin ||
                          hasSessionClaimedTourn ||
                          hasViewerPermanentTournLock;
                      final bool canViewerClaimTournamentWin = isViewerTeamMember &&
                          !effectiveViewerClaimedTournament &&
                          hasViewerUnclaimedTournamentWin;
                      final String totalPoolCurrencyLabel =
                          TeamService.matchesGameName(team.game, 'Free Fire')
                              ? '520 Free Fire Diamonds'
                              : '660 PUBG Mobile UC';
                      final String viewerTournamentDetailLabel =
                          ((viewerTournamentClaim?['reward_label'] ?? '').toString().trim().isNotEmpty)
                              ? (viewerTournamentClaim!['reward_label']).toString().trim()
                              : '$primaryRewardAmount • 1,500 PKR Scale';
                      final String viewerTournDeliveryProofUrl =
                          (viewerTournamentClaim?['proof_image_url'] ?? '').toString().trim();
                      final String viewerTournClaimCode =
                          (viewerTournamentClaim?['claim_code'] ?? '#RW').toString().trim();

                      Widget buildTournDeliveryProofPreview() {
                        if (viewerTournDeliveryProofUrl.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () {
                              showDialog(
                                context: context,
                                builder: (ctx) => Dialog(
                                  backgroundColor: Colors.transparent,
                                  insetPadding: const EdgeInsets.all(16),
                                  child: Container(
                                    padding: const EdgeInsets.all(14),
                                    decoration: BoxDecoration(
                                      color: isDark ? const Color(0xFF141824) : Colors.white,
                                      borderRadius: BorderRadius.circular(18),
                                      border: Border.all(
                                        color: const Color(0xFF10B981).withOpacity(0.45),
                                        width: 1.4,
                                      ),
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            const Icon(
                                              Icons.verified_rounded,
                                              color: Color(0xFF10B981),
                                              size: 20,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                'Delivery Proof • $viewerTournClaimCode',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: textPri,
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w900,
                                                ),
                                              ),
                                            ),
                                            IconButton(
                                              onPressed: () => Navigator.of(ctx).pop(),
                                              icon: Icon(
                                                Icons.close_rounded,
                                                color: textSec,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        ClipRRect(
                                          borderRadius: BorderRadius.circular(12),
                                          child: ConstrainedBox(
                                            constraints: BoxConstraints(
                                              maxHeight: MediaQuery.of(ctx).size.height * 0.65,
                                            ),
                                            child: InteractiveViewer(
                                              minScale: 1.0,
                                              maxScale: 4.0,
                                              child: Image.network(
                                                viewerTournDeliveryProofUrl,
                                                fit: BoxFit.contain,
                                                errorBuilder: (_, __, ___) => const SizedBox(
                                                  height: 160,
                                                  child: Center(
                                                    child: Text('Could not load proof image'),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                            child: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? const Color(0xFF00FF88).withOpacity(0.08)
                                    : const Color(0xFFECFDF5),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: greenBorder,
                                ),
                              ),
                              child: Row(
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Image.network(
                                      viewerTournDeliveryProofUrl,
                                      width: 52,
                                      height: 52,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Container(
                                        width: 52,
                                        height: 52,
                                        color: Colors.black12,
                                        child: Icon(
                                          Icons.verified_rounded,
                                          color: greenBadgeText,
                                          size: 22,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Admin Delivery Proof Screenshot',
                                          style: TextStyle(
                                            color: greenBadgeText,
                                            fontWeight: FontWeight.w900,
                                            fontSize: 11.5,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          'Tap to view full-screen delivery proof',
                                          style: TextStyle(
                                            color: textSec,
                                            fontWeight: FontWeight.w600,
                                            fontSize: 10.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Icon(
                                    Icons.open_in_full_rounded,
                                    size: 16,
                                    color: greenBadgeText,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }

                      if (isViewerTeamMember &&
                          team.wins > 0 &&
                          viewerTournamentClaim == null &&
                          !effectiveViewerClaimedTournament &&
                          !hasViewerPermanentTournLock) {
                        unawaited(_teamService.ensureTeamWinUnclaimedRewardForTeam(team));
                      }

                      // ========================================================
                      // LEFT SECTION (TAB 0): STRICTLY TEAM G-COINS
                      // ========================================================
                      if (_teamWalletRewardsTab == 0) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [

                            // Combined Weekly G-Coins & Source Summary Banner
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: cardSec,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: borderColor),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'TEAM WALLET G-COINS',
                                          style: TextStyle(
                                            color: textSec,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: 0.6,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          '${NumberFormat('#,###').format(weeklyCoins)} G-Coins',
                                          style: TextStyle(
                                            color: goldText,
                                            fontSize: 19,
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          'Contributed by $memberCount/${TeamModel.maxMembers} Members',
                                          style: TextStyle(
                                            color: textSec,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Container(height: 42, width: 1, color: borderColor),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'A-TO-Z COIN SOURCES',
                                          style: TextStyle(
                                            color: textSec,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: 0.6,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'Personal Wallet → Team',
                                          style: TextStyle(
                                            color: greenText,
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          'Ads, Check-In Streaks & Referrals',
                                          style: TextStyle(
                                            color: textPri,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (isViewerTeamMember) ...[
                              const SizedBox(height: 10),
                              ValueListenableBuilder<int>(
                                valueListenable:
                                    WalletRepository.instance.gCoinsBalance,
                                builder: (ctx, personalCoins, _) {
                                  return SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton.icon(
                                      onPressed: () =>
                                          _showContributeCoinsToTeamDialog(
                                        team,
                                        currentTeamCoins: weeklyCoins,
                                      ),
                                      icon: const Icon(
                                        Icons.add_circle_rounded,
                                        size: 18,
                                        color: Colors.black,
                                      ),
                                      label: Text(
                                        'Add G-Coins to Team Wallet (${NumberFormat('#,###').format(personalCoins)} G available)',
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          color: Colors.black,
                                          fontSize: 12.2,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: const Color(0xFF00FF88),
                                        foregroundColor: Colors.black,
                                        minimumSize:
                                            const Size(double.infinity, 44),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 11,
                                        ),
                                        elevation: 0,
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(11),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ],
                          ],
                        );
                      }

                      // ========================================================
                      // RIGHT SECTION (TAB 1): STRICTLY TEAM REWARDS (WEEKLY + TOURNAMENT)
                      // ========================================================
                      final Map<String, dynamic>? rawViewerClaim =
                          isViewerTeamMember ? findRawMemberClaim(viewerUid) : null;
                      final bool isViewerDeliveredExpired24h =
                          isClaimDeliveredAndExpired24h(rawViewerClaim);
                      final Map<String, dynamic>? viewerClaim =
                          isViewerDeliveredExpired24h ? null : rawViewerClaim;

                      // 1. Strictly evaluate CONCLUDED Weekly #1 Team Rewards ONLY
                      //    (completely decoupled from Tournament Rewards).
                      final Map<String, dynamic> qualifyingWeeklyWin =
                          TeamService.evaluateQualifyingWeeklyRewardWin(
                        team: team,
                        allClaims: allClaims,
                        userId: viewerUid,
                      );
                      final Map<String, dynamic>? qualifyingUnclaimedClaim =
                          qualifyingWeeklyWin['unclaimedClaim']
                              as Map<String, dynamic>?;
                      final String qualifyingWeekKey =
                          (qualifyingWeeklyWin['weekKey'] ?? '').toString().trim();
                      final String weeklyLatchKey =
                          'weekly|${team.id.trim().toLowerCase()}|$normalizedTeamGameKey';
                      final String weeklyWeekScopedKey = qualifyingWeekKey.isNotEmpty
                          ? '$weeklyLatchKey|${qualifyingWeekKey.toLowerCase()}'
                          : '';
                      final bool isLocallyClaimedWeekly =
                          _locallyClaimedRewardKeys.contains(weeklyLatchKey) ||
                              (weeklyWeekScopedKey.isNotEmpty &&
                                  _locallyClaimedRewardKeys
                                      .contains(weeklyWeekScopedKey));

                      final bool hasQualifyingUnclaimedReward = isViewerTeamMember &&
                          qualifyingWeeklyWin['hasUnclaimed'] == true &&
                          qualifyingUnclaimedClaim != null &&
                          !isLocallyClaimedWeekly;
                      final bool hasViewerClaimed = !hasQualifyingUnclaimedReward &&
                          (isLocallyClaimedWeekly ||
                              qualifyingWeeklyWin['hasClaimed'] == true ||
                              (viewerClaim != null &&
                                  TeamService.claimStrictlyMatchesTeam(
                                      viewerClaim, team) &&
                                  TeamService.isRedeemedOrSubmittedClaim(
                                      viewerClaim)));
                      final bool isViewerEligibleToRedeem = isViewerTeamMember &&
                          hasQualifyingUnclaimedReward &&
                          !hasViewerClaimed;
                      final bool effectiveTeamClaimUnlockedStrict =
                          isViewerEligibleToRedeem;
                      final bool isViewerClaimDelivered = hasViewerClaimed &&
                          (qualifyingWeeklyWin['isDelivered'] == true ||
                              (viewerClaim != null &&
                                  TeamService.claimStrictlyMatchesTeam(
                                      viewerClaim, team) &&
                                  (viewerClaim['status'] ?? '')
                                          .toString()
                                          .trim()
                                          .toLowerCase() ==
                                      'delivered'));
                      final bool isSectionUnlocked =
                          effectiveTeamClaimUnlockedStrict ||
                              isViewerEligibleToRedeem ||
                              hasViewerClaimed;
                      final bool shouldHideWeeklyRedeemCard =
                          (isViewerDeliveredExpired24h || isTeamDeliveredRoundExpired24h) &&
                              !effectiveTeamClaimUnlockedStrict &&
                              !isViewerEligibleToRedeem &&
                              !hasViewerClaimed;

                      // 2. Independently evaluate Admin-Approved Weekly Reward Tournament Wins
                      //    (strictly gated on Admin Proof Approval; decoupled from Weekly #1).
                      final Map<String, dynamic> approvedTournWin =
                          TeamService.evaluateApprovedTournamentRewardWin(
                        team: team,
                        allClaims: allClaims,
                        userId: viewerUid,
                      );
                      final Map<String, dynamic>? approvedTournUnclaimedClaim =
                          approvedTournWin['unclaimedClaim']
                              as Map<String, dynamic>?;
                      final String approvedTournWeekKey =
                          (approvedTournWin['weekKey'] ?? '').toString().trim();
                      final String approvedTournBaseKey = approvedTournWeekKey
                              .isNotEmpty
                          ? TeamService.normalizeBaseTournamentWeekKey(
                              approvedTournWeekKey,
                            ).toLowerCase()
                          : '';
                      final String tournLatchKey =
                          'tourn|${team.id.trim().toLowerCase()}|$normalizedTeamGameKey';
                      final String tournWeekScopedKey = approvedTournWeekKey.isNotEmpty
                          ? '$tournLatchKey|${approvedTournWeekKey.toLowerCase()}'
                          : '';
                      final String tournBaseScopedKey = approvedTournBaseKey.isNotEmpty
                          ? '$tournLatchKey|$approvedTournBaseKey'
                          : '';
                      final bool isLocallyClaimedTourn =
                          _locallyClaimedRewardKeys.contains(tournLatchKey) ||
                              (tournWeekScopedKey.isNotEmpty &&
                                  _locallyClaimedRewardKeys
                                      .contains(tournWeekScopedKey)) ||
                              (tournBaseScopedKey.isNotEmpty &&
                                  _locallyClaimedRewardKeys
                                      .contains(tournBaseScopedKey));
                      final bool canClaimApprovedTournament = isViewerTeamMember &&
                          approvedTournWin['hasUnclaimed'] == true &&
                          approvedTournUnclaimedClaim != null &&
                          !isLocallyClaimedTourn;
                      final bool hasClaimedApprovedTournament =
                          !canClaimApprovedTournament &&
                              (isLocallyClaimedTourn ||
                                  approvedTournWin['hasClaimed'] == true ||
                                  effectiveViewerClaimedTournament);
                      final bool isApprovedTournamentDelivered =
                          hasClaimedApprovedTournament &&
                              (approvedTournWin['isDelivered'] == true ||
                                  isViewerTournamentWinDelivered);

                      void markWeeklyClaimSubmitted() {
                        if (!mounted) return;
                        setState(() {
                          _locallyClaimedRewardKeys.add(weeklyLatchKey);
                          if (weeklyWeekScopedKey.isNotEmpty) {
                            _locallyClaimedRewardKeys.add(weeklyWeekScopedKey);
                          }
                        });
                      }

                      void markTournamentClaimSubmitted() {
                        if (!mounted) return;
                        setState(() {
                          _locallyClaimedRewardKeys.add(tournLatchKey);
                          if (tournWeekScopedKey.isNotEmpty) {
                            _locallyClaimedRewardKeys.add(tournWeekScopedKey);
                          }
                          if (tournBaseScopedKey.isNotEmpty) {
                            _locallyClaimedRewardKeys.add(tournBaseScopedKey);
                          }
                        });
                      }

                      final String statusBadgeLabel = hasViewerClaimed
                          ? (isViewerClaimDelivered ? 'Delivered' : 'Claimed (4 hrs)')
                          : (isViewerEligibleToRedeem
                              ? '#1 Unlocked'
                              : 'Weekly #1 Only');

                      final IconData statusBadgeIcon = hasViewerClaimed
                          ? Icons.check_circle_rounded
                          : (isViewerEligibleToRedeem
                              ? Icons.lock_open_rounded
                              : Icons.lock_outline_rounded);

                      final String conciseRewardSubtitle = hasViewerClaimed
                          ? (isViewerClaimDelivered
                              ? 'Your Weekly #1 reward share for ${team.name} has been delivered.'
                              : 'Your Weekly #1 reward claim is submitted (Top-up within 4 hrs). Other eligible team members can still claim their own share.')
                          : (isViewerEligibleToRedeem
                              ? 'Weekly #1 Rank confirmed for ${team.name}! Claim your $primaryRewardAmount ($pkrShareText) share now.'
                              : 'Unlocks ONLY when ${team.name} finishes Rank #1 at the end of a concluded weekly $displayGameLabel leaderboard cycle (independent of Tournament Rewards).');

                      final bool isPubgTeam =
                          TeamService.matchesGameName(team.game, 'PUBG Mobile');
                      final List<Map<String, dynamic>> teamRewardGridCards = [
                        {
                          'game': 'PUBG Mobile',
                          'title': 'PUBG Mobile UC',
                          'subtitle': 'Weekly #1 • 660 UC (1,500 PKR)',
                          'accent': const Color(0xFFFFB800),
                          'isTeamGame': isPubgTeam,
                          'isTournament': false,
                        },
                        {
                          'game': 'Free Fire',
                          'title': 'Free Fire Diamonds',
                          'subtitle': 'Weekly #1 • 520 Dia (1,500 PKR)',
                          'accent': const Color(0xFF38BDF8),
                          'isTeamGame': !isPubgTeam,
                          'isTournament': false,
                        },
                        {
                          'game': 'PUBG Mobile',
                          'title': 'PUBG Tournament',
                          'subtitle': '+25 Pts/Win • 660 UC Pool',
                          'accent': const Color(0xFFF59E0B),
                          'isTeamGame': isPubgTeam,
                          'isTournament': true,
                        },
                        {
                          'game': 'Free Fire',
                          'title': 'FF Tournament',
                          'subtitle': '+25 Pts/Win • 520 Dia Pool',
                          'accent': const Color(0xFF0EA5E9),
                          'isTeamGame': !isPubgTeam,
                          'isTournament': true,
                        },
                      ];

                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // 0. Unified 2x2 Grid Card for PUBG Mobile (UC) & Free Fire (Diamonds) matching Top-Up Balance
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: ThemeService.card,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: ThemeService.border,
                                width: 1.2,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(
                                        color: goldText.withOpacity(0.14),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: goldText.withOpacity(0.45),
                                        ),
                                      ),
                                      child: Icon(
                                        Icons.emoji_events_rounded,
                                        color: goldText,
                                        size: 18,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Game Rewards (UC & Diamonds)',
                                            style: TextStyle(
                                              color: textPri,
                                              fontSize: 14,
                                              fontWeight: FontWeight.w900,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            'PUBG Mobile • Free Fire • 1,500 PKR Scale',
                                            style: TextStyle(
                                              color: textSec,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: greenBadgeText.withOpacity(0.16),
                                        borderRadius: BorderRadius.circular(20),
                                        border: Border.all(
                                          color: greenBadgeText.withOpacity(0.6),
                                        ),
                                      ),
                                      child: Text(
                                        '1,500 PKR',
                                        style: TextStyle(
                                          color: greenBadgeText,
                                          fontSize: 10,
                                          fontWeight: FontWeight.w900,
                                          letterSpacing: 0.3,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'Weekly #1 & Weekly Reward Tournament claims for ${team.name} [${team.tag}] use the 1,500 PKR pool ($primaryRewardAmount per member). Regular / Daily tournaments award leaderboard points & G-Coins only.',
                                  style: TextStyle(
                                    color: textSec,
                                    fontSize: 11.3,
                                    fontWeight: FontWeight.w600,
                                    height: 1.35,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Column(
                                  children: [
                                    for (int rowIndex = 0;
                                        rowIndex < teamRewardGridCards.length;
                                        rowIndex += 2) ...[
                                      if (rowIndex > 0)
                                        const SizedBox(height: 10),
                                      IntrinsicHeight(
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            for (int col = 0;
                                                col < 2 &&
                                                    (rowIndex + col) <
                                                        teamRewardGridCards
                                                            .length;
                                                col++) ...[
                                              if (col > 0)
                                                const SizedBox(width: 10),
                                              Expanded(
                                                child: Builder(
                                                  builder: (context) {
                                                    final item =
                                                        teamRewardGridCards[
                                                            rowIndex + col];
                                                    final String gName =
                                                        item['game'] as String;
                                                    final String gTitle =
                                                        item['title'] as String;
                                                    final String gSub =
                                                        item['subtitle']
                                                            as String;
                                                    final Color gAccent =
                                                        item['accent'] as Color;
                                                    final bool isTeamGame =
                                                        item['isTeamGame'] ==
                                                            true;
                                                    final bool isTourn =
                                                        item['isTournament'] ==
                                                            true;

                                                    final bool cardCanClaim =
                                                        isTeamGame &&
                                                            isViewerTeamMember &&
                                                            (isTourn
                                                                ? (canClaimApprovedTournament &&
                                                                    approvedTournUnclaimedClaim !=
                                                                        null)
                                                                : (isViewerEligibleToRedeem &&
                                                                    !hasViewerClaimed &&
                                                                    qualifyingUnclaimedClaim !=
                                                                        null));
                                                    final bool cardClaimed =
                                                        isTeamGame &&
                                                            !cardCanClaim &&
                                                            (isTourn
                                                                ? hasClaimedApprovedTournament
                                                                : hasViewerClaimed);
                                                    final bool cardDelivered =
                                                        isTeamGame &&
                                                            cardClaimed &&
                                                            (isTourn
                                                                ? isApprovedTournamentDelivered
                                                                : isViewerClaimDelivered);
                                                    final bool shouldBlurCardPill =
                                                        cardClaimed || !cardCanClaim;

                                                    final Color pillTone =
                                                        (cardCanClaim ||
                                                                cardClaimed)
                                                            ? greenBadgeText
                                                            : goldText;

                                                    return Material(
                                                      color: Colors.transparent,
                                                      child: InkWell(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(14),
                                                        onTap: cardClaimed
                                                            ? null
                                                            : () {
                                                                if (cardCanClaim &&
                                                                    !isTourn &&
                                                                    qualifyingUnclaimedClaim !=
                                                                        null) {
                                                                  CoinWalletScreen
                                                                      .openWinnerTeamMemberClaimDialog(
                                                                    context:
                                                                        context,
                                                                    activeTeam:
                                                                        team,
                                                                    userId:
                                                                        viewerUid,
                                                                    specificUnclaimedClaim:
                                                                        qualifyingUnclaimedClaim,
                                                                    isTournamentReward:
                                                                        false,
                                                                    requestedGame:
                                                                        team.game,
                                                                    onClaimSubmitted:
                                                                        markWeeklyClaimSubmitted,
                                                                  );
                                                                } else if (cardCanClaim &&
                                                                    isTourn &&
                                                                    approvedTournUnclaimedClaim !=
                                                                        null) {
                                                                  CoinWalletScreen
                                                                      .openWinnerTeamMemberClaimDialog(
                                                                    context:
                                                                        context,
                                                                    activeTeam:
                                                                        team,
                                                                    userId:
                                                                        viewerUid,
                                                                    specificUnclaimedClaim:
                                                                        approvedTournUnclaimedClaim,
                                                                    isTournamentReward:
                                                                        true,
                                                                    tournamentWeekKey:
                                                                        approvedTournWeekKey,
                                                                    requestedGame:
                                                                        team.game,
                                                                    onClaimSubmitted:
                                                                        markTournamentClaimSubmitted,
                                                                  );
                                                                } else {
                                                                  final String msg = isTeamGame
                                                                      ? (isTourn
                                                                          ? '🏆 Win a qualifying Weekly Reward $displayGameLabel Tournament and have Admin approve your Win Proof to unlock $primaryRewardAmount ($pkrShareText) per member.'
                                                                          : '🏆 Finish Rank #1 in the concluded weekly $displayGameLabel leaderboard to unlock $primaryRewardAmount ($pkrShareText) per member.')
                                                                      : '🎮 ${team.name} [${team.tag}] competes in $displayGameLabel. Join a $gName team to compete for $gTitle rewards!';
                                                                  ScaffoldMessenger.of(
                                                                      context)
                                                                    ..hideCurrentSnackBar()
                                                                    ..showSnackBar(
                                                                      SnackBar(
                                                                        content:
                                                                            Text(
                                                                          msg,
                                                                          style:
                                                                              const TextStyle(
                                                                            color:
                                                                                Colors.white,
                                                                            fontWeight:
                                                                                FontWeight.w800,
                                                                            fontSize:
                                                                                12.2,
                                                                          ),
                                                                        ),
                                                                        backgroundColor:
                                                                            const Color(0xFF0F172A),
                                                                        behavior:
                                                                            SnackBarBehavior.floating,
                                                                      ),
                                                                    );
                                                                }
                                                              },
                                                        child: Container(
                                                          padding:
                                                              const EdgeInsets
                                                                  .symmetric(
                                                            horizontal: 10,
                                                            vertical: 10,
                                                          ),
                                                          decoration:
                                                              BoxDecoration(
                                                            color: ThemeService
                                                                .cardSecondary,
                                                            borderRadius:
                                                                BorderRadius
                                                                    .circular(
                                                                        14),
                                                            border: Border.all(
                                                              color: (cardCanClaim ||
                                                                      cardClaimed)
                                                                  ? greenBorder
                                                                  : gAccent
                                                                      .withOpacity(
                                                                          0.42),
                                                              width: 1.15,
                                                            ),
                                                          ),
                                                          child: Column(
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            mainAxisAlignment:
                                                                MainAxisAlignment
                                                                    .spaceBetween,
                                                            children: [
                                                              Row(
                                                                crossAxisAlignment:
                                                                    CrossAxisAlignment
                                                                        .start,
                                                                children: [
                                                                  Container(
                                                                    width: 32,
                                                                    height: 32,
                                                                    decoration:
                                                                        BoxDecoration(
                                                                      color: gAccent
                                                                          .withOpacity(
                                                                              0.14),
                                                                      borderRadius:
                                                                          BorderRadius.circular(
                                                                              9),
                                                                      border: Border
                                                                          .all(
                                                                        color: gAccent
                                                                            .withOpacity(0.55),
                                                                        width:
                                                                            1.15,
                                                                      ),
                                                                    ),
                                                                    child:
                                                                        Center(
                                                                      child: RewardCurrencyIcon
                                                                          .fromGameOrText(
                                                                        gName,
                                                                        size:
                                                                            17,
                                                                      ),
                                                                    ),
                                                                  ),
                                                                  const SizedBox(
                                                                      width: 8),
                                                                  Expanded(
                                                                    child:
                                                                        Column(
                                                                      crossAxisAlignment:
                                                                          CrossAxisAlignment
                                                                              .start,
                                                                      children: [
                                                                        Text(
                                                                          gTitle,
                                                                          maxLines:
                                                                              2,
                                                                          softWrap:
                                                                              true,
                                                                          style:
                                                                              TextStyle(
                                                                            color:
                                                                                textPri,
                                                                            fontSize:
                                                                                12.2,
                                                                            fontWeight:
                                                                                FontWeight.w900,
                                                                            height:
                                                                                1.2,
                                                                          ),
                                                                        ),
                                                                        const SizedBox(
                                                                            height:
                                                                                3),
                                                                        Text(
                                                                          gSub,
                                                                          maxLines:
                                                                              2,
                                                                          softWrap:
                                                                              true,
                                                                          style:
                                                                              TextStyle(
                                                                            color:
                                                                                textSec,
                                                                            fontSize:
                                                                                9.8,
                                                                            fontWeight:
                                                                                FontWeight.w600,
                                                                            height:
                                                                                1.25,
                                                                          ),
                                                                        ),
                                                                      ],
                                                                    ),
                                                                  ),
                                                                ],
                                                              ),
                                                              const SizedBox(
                                                                  height: 10),
                                                              IgnorePointer(
                                                                ignoring:
                                                                    shouldBlurCardPill,
                                                                child:
                                                                    ClipRRect(
                                                                  borderRadius:
                                                                      BorderRadius
                                                                          .circular(
                                                                              8),
                                                                  child:
                                                                      ImageFiltered(
                                                                    imageFilter:
                                                                        ImageFilter
                                                                            .blur(
                                                                      sigmaX: shouldBlurCardPill
                                                                          ? 1.8
                                                                          : 0.0,
                                                                      sigmaY: shouldBlurCardPill
                                                                          ? 1.8
                                                                          : 0.0,
                                                                    ),
                                                                    child:
                                                                        Opacity(
                                                                      opacity: shouldBlurCardPill
                                                                          ? 0.45
                                                                          : 1.0,
                                                                      child:
                                                                          Container(
                                                                        width: double
                                                                            .infinity,
                                                                        padding:
                                                                            const EdgeInsets.symmetric(
                                                                          horizontal:
                                                                              8,
                                                                          vertical:
                                                                              5,
                                                                        ),
                                                                        decoration:
                                                                            BoxDecoration(
                                                                          color: cardCanClaim
                                                                              ? const Color(0xFF00FF88)
                                                                              : pillTone.withOpacity(0.13),
                                                                          borderRadius:
                                                                              BorderRadius.circular(8),
                                                                          border:
                                                                              Border.all(
                                                                            color: cardCanClaim
                                                                                ? const Color(0xFF00FF88)
                                                                                : pillTone.withOpacity(0.42),
                                                                          ),
                                                                        ),
                                                                        child:
                                                                            Row(
                                                                          mainAxisAlignment:
                                                                              MainAxisAlignment.center,
                                                                          children: [
                                                                            Icon(
                                                                              cardClaimed
                                                                                  ? (cardDelivered ? Icons.verified_rounded : Icons.check_circle_rounded)
                                                                                  : (cardCanClaim ? Icons.redeem_rounded : (isTourn ? Icons.emoji_events_rounded : Icons.lock_outline_rounded)),
                                                                              size: 11.5,
                                                                              color: cardCanClaim ? Colors.black : pillTone,
                                                                            ),
                                                                            const SizedBox(width: 4),
                                                                            Flexible(
                                                                              child: Text(
                                                                                cardClaimed
                                                                                    ? (cardDelivered ? 'Delivered' : 'Claimed (4h)')
                                                                                    : (cardCanClaim ? 'Claim $primaryRewardAmount' : (isTeamGame ? (isTourn ? 'Win (+25 Pts)' : 'Locked') : '1,500 PKR Pool')),
                                                                                maxLines: 1,
                                                                                softWrap: true,
                                                                                style: TextStyle(
                                                                                  color: cardCanClaim ? Colors.black : pillTone,
                                                                                  fontSize: 10.2,
                                                                                  fontWeight: FontWeight.w900,
                                                                                ),
                                                                              ),
                                                                            ),
                                                                          ],
                                                                        ),
                                                                      ),
                                                                    ),
                                                                  ),
                                                                ),
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                      ),
                                                    );
                                                  },
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),

                          // 1. Weekly Winner Reward Card (1,500 PKR Pool in UC / Diamonds)
                          if (!shouldHideWeeklyRedeemCard) ...[
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: isSectionUnlocked
                                    ? (isDark
                                        ? const Color(0xFF00FF88).withOpacity(0.07)
                                        : const Color(0xFFECFDF5))
                                    : (isDark
                                        ? const Color(0xFFFFB800).withOpacity(0.07)
                                        : const Color(0xFFFFFBEB)),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: isSectionUnlocked ? greenBorder : goldBorder,
                                  width: 1.2,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      RewardCurrencyIcon.fromGameOrText(
                                        team.game,
                                        size: 18,
                                        showBadge: true,
                                        badgePadding: const EdgeInsets.all(7),
                                        badgeRadius: 9,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Weekly #1 Team Winner Reward',
                                              style: TextStyle(
                                                color: textPri,
                                                fontWeight: FontWeight.w900,
                                                fontSize: 13.5,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Row(
                                              children: [
                                                RewardCurrencyIcon.fromGameOrText(
                                                  team.game,
                                                  size: 13,
                                                ),
                                                const SizedBox(width: 5),
                                                Flexible(
                                                  child: Text(
                                                    '$primaryRewardAmount • $pkrShareText (1,500 Pool)',
                                                    style: TextStyle(
                                                      color: isSectionUnlocked
                                                          ? greenBadgeText
                                                          : goldText,
                                                      fontWeight: FontWeight.w800,
                                                      fontSize: 11.5,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isSectionUnlocked ? greenBg : goldBg,
                                          borderRadius: BorderRadius.circular(20),
                                          border: Border.all(
                                            color: isSectionUnlocked ? greenBorder : goldBorder,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              statusBadgeIcon,
                                              size: 12.5,
                                              color: isSectionUnlocked ? greenBadgeText : goldText,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              statusBadgeLabel,
                                              style: TextStyle(
                                                color: isSectionUnlocked ? greenBadgeText : goldText,
                                                fontWeight: FontWeight.w900,
                                                fontSize: 10.5,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    conciseRewardSubtitle,
                                    style: TextStyle(
                                      color: textSec,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      height: 1.35,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  ValueListenableBuilder<int>(
                                    valueListenable:
                                        WeeklyClaimTrackerService.revisionNotifier,
                                    builder: (ctx, _, __) {
                                      final int userWeekClaims =
                                          WeeklyClaimTrackerService
                                              .getUserWeeklyClaimCount(
                                        viewerUid,
                                        allClaims,
                                        weekKey: currentWeekKey,
                                      );
                                      final int teamWeekClaims =
                                          WeeklyClaimTrackerService
                                              .getTeamWeeklyClaimCount(
                                        team,
                                        allClaims,
                                        weekKey: currentWeekKey,
                                      );
                                      return Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: ThemeService.bg.withOpacity(0.55),
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(
                                            color: ThemeService.border,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.analytics_rounded,
                                              size: 13.5,
                                              color: greenBadgeText,
                                            ),
                                            const SizedBox(width: 6),
                                            Flexible(
                                              child: Text(
                                                'This Week ($currentWeekKey): You $userWeekClaims • Team $teamWeekClaims claimed',
                                                style: TextStyle(
                                                  color: textPri,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                  const SizedBox(height: 10),
                                  if (isViewerTeamMember &&
                                      isViewerEligibleToRedeem &&
                                      !hasViewerClaimed &&
                                      qualifyingUnclaimedClaim != null)
                                    SizedBox(
                                      width: double.infinity,
                                      child: ElevatedButton.icon(
                                        onPressed: () =>
                                            CoinWalletScreen.openWinnerTeamMemberClaimDialog(
                                          context: context,
                                          activeTeam: team,
                                          userId: viewerUid,
                                          specificUnclaimedClaim:
                                              qualifyingUnclaimedClaim,
                                          isTournamentReward: false,
                                          requestedGame: team.game,
                                          onClaimSubmitted:
                                              markWeeklyClaimSubmitted,
                                        ),
                                        icon: const Icon(
                                          Icons.redeem_rounded,
                                          size: 17,
                                          color: Colors.black,
                                        ),
                                        label: Text(
                                          'Claim $primaryRewardAmount ($pkrShareText)',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            color: Colors.black,
                                            fontWeight: FontWeight.w900,
                                            fontSize: 12.5,
                                          ),
                                        ),
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: const Color(0xFF00FF88),
                                          foregroundColor: Colors.black,
                                          iconColor: Colors.black,
                                          minimumSize: const Size(double.infinity, 42),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 10,
                                          ),
                                          elevation: 0,
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(10),
                                          ),
                                        ),
                                      ),
                                    )
                                  else if (isViewerTeamMember && hasViewerClaimed)
                                    IgnorePointer(
                                      ignoring: true,
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(10),
                                        child: ImageFiltered(
                                          imageFilter: ImageFilter.blur(sigmaX: 1.8, sigmaY: 1.8),
                                          child: Opacity(
                                            opacity: 0.45,
                                            child: SizedBox(
                                              width: double.infinity,
                                              child: ElevatedButton.icon(
                                                onPressed: null,
                                                icon: Icon(
                                                  isViewerClaimDelivered
                                                      ? Icons.verified_rounded
                                                      : Icons.check_circle_rounded,
                                                  size: 16,
                                                  color: greenBadgeText,
                                                ),
                                                label: Text(
                                                  isViewerClaimDelivered
                                                      ? 'Reward Claimed & Delivered'
                                                      : 'Claimed $primaryRewardAmount (Top-up within 4 hrs)',
                                                  textAlign: TextAlign.center,
                                                  style: TextStyle(
                                                    color: greenBadgeText,
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 12.0,
                                                  ),
                                                ),
                                                style: ElevatedButton.styleFrom(
                                                  disabledBackgroundColor: greenBg,
                                                  disabledForegroundColor: greenBadgeText,
                                                  minimumSize: const Size(double.infinity, 42),
                                                  padding: const EdgeInsets.symmetric(
                                                    horizontal: 14,
                                                    vertical: 10,
                                                  ),
                                                  elevation: 0,
                                                  shape: RoundedRectangleBorder(
                                                    borderRadius: BorderRadius.circular(10),
                                                    side: BorderSide(color: greenBorder),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    )
                                  else if (!effectiveTeamClaimUnlockedStrict &&
                                      !isViewerEligibleToRedeem)
                                    IgnorePointer(
                                      ignoring: true,
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(10),
                                        child: ImageFiltered(
                                          imageFilter: ImageFilter.blur(
                                            sigmaX: 1.8,
                                            sigmaY: 1.8,
                                          ),
                                          child: Opacity(
                                            opacity: 0.48,
                                            child: SizedBox(
                                              width: double.infinity,
                                              child: OutlinedButton.icon(
                                                onPressed: null,
                                                icon: Icon(
                                                  Icons.lock_outline_rounded,
                                                  size: 15,
                                                  color: goldText,
                                                ),
                                                label: Text(
                                                  'Concluded Weekly #1 Rank Required',
                                                  textAlign: TextAlign.center,
                                                  style: TextStyle(
                                                    color: goldText,
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 11.5,
                                                  ),
                                                ),
                                                style: OutlinedButton.styleFrom(
                                                  backgroundColor: goldBg,
                                                  disabledForegroundColor:
                                                      goldText,
                                                  minimumSize: const Size(
                                                      double.infinity, 40),
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                    horizontal: 12,
                                                    vertical: 10,
                                                  ),
                                                  side: BorderSide(
                                                    color: goldBorder,
                                                    width: 1.1,
                                                  ),
                                                  shape: RoundedRectangleBorder(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            10),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    )
                                  else
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: greenBg,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: greenBorder),
                                      ),
                                      child: Text(
                                        'Rank #1 Winner Reward Unlocked for ${team.name} Members',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          color: greenBadgeText,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 11.2,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],

                          // 2. Tournament Win Rewards Card (+25 Points/Win • 1,500 Scale UC/Diamonds • Admin Proof Approval Required)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: (canClaimApprovedTournament || hasClaimedApprovedTournament)
                                  ? (isDark
                                      ? const Color(0xFF00FF88).withOpacity(0.07)
                                      : const Color(0xFFECFDF5))
                                  : cardSec,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: (canClaimApprovedTournament || hasClaimedApprovedTournament)
                                    ? greenBorder
                                    : goldBorder.withOpacity(0.75),
                                width: 1.2,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(7),
                                      decoration: BoxDecoration(
                                        color: goldBg,
                                        borderRadius: BorderRadius.circular(9),
                                        border: Border.all(color: goldBorder.withOpacity(0.6)),
                                      ),
                                      child: Icon(
                                        Icons.emoji_events_rounded,
                                        size: 18,
                                        color: goldText,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Weekly Reward Tournament (1,500 PKR Pool)',
                                            style: TextStyle(
                                              color: textPri,
                                              fontWeight: FontWeight.w900,
                                              fontSize: 13.5,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            '$primaryRewardAmount / Member • Admin Proof Approval Required',
                                            style: TextStyle(
                                              color: (canClaimApprovedTournament ||
                                                      hasClaimedApprovedTournament)
                                                  ? greenBadgeText
                                                  : goldText,
                                              fontWeight: FontWeight.w800,
                                              fontSize: 11.2,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: goldBg,
                                        borderRadius: BorderRadius.circular(16),
                                        border: Border.all(color: goldBorder),
                                      ),
                                      child: Text(
                                        '${team.points} Pts • ${team.wins}W',
                                        style: TextStyle(
                                          color: goldText,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 10.5,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'Winning a Weekly Reward $displayGameLabel Tournament (8,000 G-Coins/squad) unlocks a 1,500 PKR $totalPoolCurrencyLabel pool ($primaryRewardAmount per member) ONLY after Admin approves your uploaded Win Proof.',
                                  style: TextStyle(
                                    color: textSec,
                                    fontSize: 11.3,
                                    fontWeight: FontWeight.w600,
                                    height: 1.35,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                if (canClaimApprovedTournament &&
                                    approvedTournUnclaimedClaim != null)
                                  SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton.icon(
                                      onPressed: () =>
                                          CoinWalletScreen.openWinnerTeamMemberClaimDialog(
                                        context: context,
                                        activeTeam: team,
                                        userId: viewerUid,
                                        specificUnclaimedClaim:
                                            approvedTournUnclaimedClaim,
                                        isTournamentReward: true,
                                        tournamentWeekKey: approvedTournWeekKey,
                                        requestedGame: team.game,
                                        onClaimSubmitted:
                                            markTournamentClaimSubmitted,
                                      ),
                                      icon: const Icon(
                                        Icons.redeem_rounded,
                                        size: 17,
                                        color: Colors.black,
                                      ),
                                      label: Text(
                                        'Claim Tournament Reward ($primaryRewardAmount)',
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          color: Colors.black,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 12.2,
                                        ),
                                      ),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: const Color(0xFF00FF88),
                                        foregroundColor: Colors.black,
                                        minimumSize:
                                            const Size(double.infinity, 42),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                        elevation: 0,
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                      ),
                                    ),
                                  )
                                else
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 9,
                                    ),
                                    decoration: BoxDecoration(
                                      color: hasClaimedApprovedTournament
                                          ? greenBg
                                          : goldBg,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: hasClaimedApprovedTournament
                                            ? greenBorder
                                            : goldBorder,
                                      ),
                                    ),
                                    child: Text(
                                      isViewerTeamMember &&
                                              hasClaimedApprovedTournament
                                          ? (isApprovedTournamentDelivered
                                              ? 'Weekly Reward Tournament Delivered ✅'
                                              : 'Claimed Weekly Tournament Reward (Top-up within 4 hrs)')
                                          : 'Locked until a Weekly Reward $displayGameLabel Tournament win is approved by Admin (proof under review stays locked)',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: hasClaimedApprovedTournament
                                            ? greenBadgeText
                                            : goldText,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 11.2,
                                      ),
                                    ),
                                  ),
                                if (isViewerTeamMember)
                                  buildTournDeliveryProofPreview(),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),

                          // Top-Up Balance ("Coming Soon" — Zong, Ufone, Telenor, JazzCash)
                          const TopUpBalanceComingSoonSection(compact: true),
                          const SizedBox(height: 12),

                          // 3. Per-Member Individual Reward Claim Status List (Visible to Team Members Only)
                          if (isViewerTeamMember) ...[
                            Padding(
                              padding: const EdgeInsets.only(left: 2, right: 6, bottom: 8),
                              child: Text(
                                'Per-User Member Reward Claim Status ($memberCount/${TeamModel.maxMembers})',
                                style: TextStyle(
                                  color: textPri,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            ...rowsToRender.map((m) {
                              final String mUid = (m['userId'] ?? '').toString().trim();
                              final String mLower = mUid.toLowerCase();
                              final String mUuidLower = mUid.isNotEmpty
                                  ? SupabaseService.toUuid(mUid).toLowerCase()
                                  : '';
                              final bool isCurrentUser = viewerUid.isNotEmpty &&
                                  (mUid == viewerUid ||
                                      mLower == viewerLower ||
                                      mUuidLower == viewerUuidLower);
                              final String handle = TeamModel.sanitizePublicHandle(
                                m['handle']?.toString(),
                                fallback: 'Gamer',
                              );
                              final String role = (m['role'] ?? 'Member').toString();
                              final int coins = (m['weeklyCoins'] as num?)?.toInt() ?? 0;
                              final Map<String, dynamic>? rawMemberClaim =
                                  findRawMemberClaim(mUid);
                              final bool isMemberClaimExpired24h =
                                  isClaimDeliveredAndExpired24h(rawMemberClaim);
                              final Map<String, dynamic>? memberClaim =
                                  isMemberClaimExpired24h ? null : rawMemberClaim;
                              final bool hasMemberUnclaimedReward =
                                  TeamService.isUnclaimedRewardClaim(memberClaim);
                              final bool hasMemberClaimed =
                                  TeamService.isRedeemedOrSubmittedClaim(memberClaim);
                              final bool isMemberEligibleToRedeem = !hasMemberClaimed &&
                                  (hasMemberUnclaimedReward || effectiveTeamClaimUnlocked);
                              final bool isMemberClaimDelivered =
                                  (memberClaim?['status'] ?? '').toString().toLowerCase() ==
                                      'delivered';
                              final bool hideMemberRewardShareSection =
                                  isMemberClaimExpired24h &&
                                      !isMemberEligibleToRedeem &&
                                      !hasMemberClaimed;

                              return _buildMemberContributionRow(
                                memberUid: mUid,
                                handle: handle,
                                role: role,
                                coins: coins,
                                totalTeamCoins: weeklyCoins,
                                textPri: textPri,
                                textSec: textSec,
                                cardSec: cardSec,
                                isTopRank: isTopRank,
                                isClaimUnlocked:
                                    effectiveTeamClaimUnlocked || isMemberEligibleToRedeem,
                                isViewerTeamMember: isViewerTeamMember,
                                isCurrentUser: isCurrentUser,
                                shareRewardLabel: shareRewardLabel,
                                hasMemberClaimed: hasMemberClaimed,
                                hasMemberUnclaimedReward: hasMemberUnclaimedReward,
                                isMemberClaimDelivered: isMemberClaimDelivered,
                                hideRewardShareSection: hideMemberRewardShareSection,
                                onTapClaim: isCurrentUser &&
                                        isMemberEligibleToRedeem &&
                                        !hasMemberClaimed
                                    ? () => CoinWalletScreen.openWinnerTeamMemberClaimDialog(
                                          context: context,
                                          activeTeam: team,
                                          userId: viewerUid,
                                          onClaimSubmitted: () {
                                            if (mounted) setState(() {});
                                          },
                                        )
                                    : null,
                              );
                            }),
                          ],
                        ],
                      );
                    },
                  ),

                const SizedBox(height: 10),
                // Compact Rules & Privacy Bar with Info Sheet Trigger
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => _showWeeklyRulesAndPrivacySheet(
                    context: context,
                    team: team,
                    displayGameLabel: displayGameLabel,
                    currencyLabel: currencyLabel,
                    rewardPool: rewardPool,
                    primaryRewardAmount: primaryRewardAmount,
                    equalShare: equalShare,
                    weekRangeLabel: weekRangeLabel,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: isDark
                          ? const Color(0xFF1877F2).withOpacity(0.1)
                          : const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isDark
                            ? const Color(0xFF1877F2).withOpacity(0.3)
                            : const Color(0xFFCBD5E1),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.verified_user_outlined,
                          color: isDark ? const Color(0xFF60A5FA) : const Color(0xFF1E293B),
                          size: 15,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Team Wallet coins stay safe across cycles & updates',
                            style: TextStyle(
                              color: textSec,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? const Color(0xFF1877F2).withOpacity(0.18)
                                : const Color(0xFFE0F2FE),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Rules',
                                style: TextStyle(
                                  color: isDark
                                      ? const Color(0xFF60A5FA)
                                      : const Color(0xFF1877F2),
                                  fontSize: 10.8,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              const SizedBox(width: 3),
                              Icon(
                                Icons.info_outline_rounded,
                                size: 13,
                                color: isDark
                                    ? const Color(0xFF60A5FA)
                                    : const Color(0xFF1877F2),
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
          ),
        );
      },
    );
  }

  Widget _buildMemberContributionRow({
    required String memberUid,
    required String handle,
    required String role,
    required int coins,
    required int totalTeamCoins,
    required Color textPri,
    required Color textSec,
    required Color cardSec,
    bool isTopRank = false,
    bool isClaimUnlocked = false,
    bool isViewerTeamMember = false,
    bool isCurrentUser = false,
    String shareRewardLabel = '',
    bool hasMemberClaimed = false,
    bool hasMemberUnclaimedReward = false,
    bool isMemberClaimDelivered = false,
    bool hideRewardShareSection = false,
    VoidCallback? onTapClaim,
  }) {
    final bool isDark = ThemeService.isDarkMode;
    final Color greenText = isDark ? const Color(0xFF00FF88) : const Color(0xFF047857);
    final Color greenBadgeText = isDark ? const Color(0xFF00FF88) : const Color(0xFF065F46);
    final Color greenBg =
        isDark ? const Color(0xFF00FF88).withOpacity(0.16) : const Color(0xFFD1FAE5);
    final Color greenBorder =
        isDark ? const Color(0xFF00FF88).withOpacity(0.6) : const Color(0xFF059669);
    final Color orangeText = isDark ? const Color(0xFFFF6B00) : const Color(0xFFC2410C);
    final Color orangeBg =
        isDark ? const Color(0xFFFF6B00).withOpacity(0.18) : const Color(0xFFFFEDD5);

    final isLeaderRole = role.toLowerCase() == 'leader' || role.toLowerCase() == 'owner';
    final double shareRatio =
        totalTeamCoins > 0 ? (coins / totalTeamCoins).clamp(0.0, 1.0) : 0.0;
    final cleanCheck = handle.trim().toLowerCase().replaceFirst(RegExp(r'^@+'), '');
    final bool isGenericHandle =
        cleanCheck.isEmpty || cleanCheck == 'gamer' || cleanCheck == 'player' || cleanCheck == 'leader';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cardSec,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isCurrentUser ? greenBorder : ThemeService.border,
          width: isCurrentUser ? 1.2 : 1.0,
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 14,
                backgroundColor: isLeaderRole ? orangeBg : greenBg,
                child: Text(
                  handle.replaceFirst(RegExp(r'^@+'), '').isNotEmpty
                      ? handle.replaceFirst(RegExp(r'^@+'), '')[0].toUpperCase()
                      : 'G',
                  style: TextStyle(
                    color: isLeaderRole ? orangeText : greenBadgeText,
                    fontWeight: FontWeight.w900,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: isGenericHandle && memberUid.isNotEmpty
                          ? FutureBuilder<Map<String, String>>(
                              future: _fetchUserProfile(memberUid),
                              builder: (context, profSnap) {
                                final resolvedName =
                                    (profSnap.data?['username'] ?? handle)
                                        .replaceFirst(RegExp(r'^@+'), '');
                                return Text(
                                  '@$resolvedName',
                                  style: TextStyle(
                                    color: textPri,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 13,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                );
                              },
                            )
                          : Text(
                              handle.startsWith('@') ? handle : '@$handle',
                              style: TextStyle(
                                color: textPri,
                                fontWeight: FontWeight.w900,
                                fontSize: 13,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: isLeaderRole
                            ? orangeBg
                            : (isDark ? Colors.white10 : const Color(0xFFE2E8F0)),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: isLeaderRole
                              ? orangeText.withOpacity(0.45)
                              : ThemeService.border,
                          width: 0.8,
                        ),
                      ),
                      child: Text(
                        isLeaderRole ? '👑 LEADER' : 'MEMBER',
                        style: TextStyle(
                          color: isLeaderRole
                              ? orangeText
                              : (isDark ? textSec : const Color(0xFF334155)),
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    if (isCurrentUser) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: greenBg,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: greenBorder, width: 0.8),
                        ),
                        child: Text(
                          'YOU',
                          style: TextStyle(
                            color: greenBadgeText,
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if ((hasMemberClaimed || hasMemberUnclaimedReward || isClaimUnlocked) &&
                  !hideRewardShareSection) ...[
                if (hasMemberClaimed)
                  IgnorePointer(
                    ignoring: true,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: ImageFiltered(
                        imageFilter: ImageFilter.blur(sigmaX: 1.2, sigmaY: 1.2),
                        child: Opacity(
                          opacity: 0.48,
                          child: Container(
                            margin: const EdgeInsets.only(right: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                            decoration: BoxDecoration(
                              color: greenBg,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: greenBorder,
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              isMemberClaimDelivered ? '✓ Delivered' : '✓ Claimed',
                              style: TextStyle(
                                color: greenBadgeText,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  InkWell(
                    onTap: isCurrentUser ? onTapClaim : null,
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      margin: const EdgeInsets.only(right: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: isCurrentUser
                            ? const Color(0xFF00FF88)
                            : (isDark
                                ? const Color(0xFFFFD700).withOpacity(0.16)
                                : const Color(0xFFFEF3C7)),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: isCurrentUser
                              ? greenBorder
                              : (isDark
                                  ? const Color(0xFFFFD700).withOpacity(0.55)
                                  : const Color(0xFFD97706)),
                          width: 0.8,
                        ),
                      ),
                      child: Text(
                        isCurrentUser ? '🎁 Redeem' : '🎁 Claim Ready',
                        style: TextStyle(
                          color: isCurrentUser
                              ? Colors.black
                              : (isDark
                                  ? const Color(0xFFFFD700)
                                  : const Color(0xFF92400E)),
                          fontSize: 9.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ),
              ],
              Text(
                '+${NumberFormat('#,###').format(coins)} Coins',
                style: TextStyle(
                  color: coins > 0 ? greenText : (isDark ? textSec : const Color(0xFF334155)),
                  fontWeight: FontWeight.w900,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: shareRatio,
              minHeight: 4.5,
              backgroundColor: isDark ? Colors.black26 : const Color(0xFFE2E8F0),
              valueColor: AlwaysStoppedAnimation<Color>(
                isLeaderRole ? orangeText : greenText,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        title,
        style: TextStyle(
            color: ThemeService.textPrimary,
            fontWeight: FontWeight.w900,
            fontSize: 13.5),
      ),
    );
  }

  Widget _buildRecordStat(String label, String value, Color color) {
    final bool isDark = ThemeService.isDarkMode;
    return Column(
      children: [
        Text(value,
            style: TextStyle(
                color: color, fontWeight: FontWeight.w900, fontSize: 18)),
        const SizedBox(height: 2),
        Text(label,
            style: TextStyle(
                color: isDark ? ThemeService.textSecondary : const Color(0xFF1E293B),
                fontSize: 10.5,
                fontWeight: FontWeight.w900)),
      ],
    );
  }

  Widget _buildDivider() {
    return Container(height: 24, width: 1, color: ThemeService.border);
  }

  void _showProofDialog(BuildContext context, String imageUrl) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Match Proof Screenshot 📸',
                    style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 14),
                  ),
                  IconButton(
                    icon: Icon(Icons.close,
                        color: ThemeService.textSecondary, size: 20),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            InteractiveViewer(
              child: ClipRRect(
                borderRadius:
                    const BorderRadius.vertical(bottom: Radius.circular(16)),
                child: CachedNetworkImage(
                  imageUrl: imageUrl,
                  fit: BoxFit.contain,
                  placeholder: (c, u) => const SizedBox(
                    height: 220,
                    child: Center(
                        child: CircularProgressIndicator(
                            color: Color(0xFF00FF88))),
                  ),
                  errorWidget: (c, u, e) => const SizedBox(
                    height: 180,
                    child: Center(
                      child: Icon(Icons.broken_image,
                          color: Colors.white30, size: 40),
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

  void _showLogoDialog(BuildContext context, String logoUrl, String teamName) {
    if (logoUrl.isEmpty) return;
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: ThemeService.card,
        insetPadding: const EdgeInsets.all(12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '$teamName • Team Logo',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close,
                        color: ThemeService.textSecondary, size: 20),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ClipRRect(
                borderRadius: const BorderRadius.only(
                  bottomLeft: Radius.circular(16),
                  bottomRight: Radius.circular(16),
                ),
                child: InteractiveViewer(
                  panEnabled: true,
                  boundaryMargin: const EdgeInsets.all(20),
                  minScale: 0.8,
                  maxScale: 4.0,
                  child: CachedNetworkImage(
                    imageUrl: logoUrl,
                    fit: BoxFit.contain,
                    placeholder: (_, __) => const Padding(
                      padding: EdgeInsets.all(48),
                      child: CircularProgressIndicator(
                          color: Color(0xFFFF6B00)),
                    ),
                    errorWidget: (_, __, ___) => const Padding(
                      padding: EdgeInsets.all(48),
                      child: Icon(Icons.broken_image_rounded,
                          color: Colors.red, size: 48),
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

  // 🌟 MATCH HISTORY (OUTSIDERS CANNOT VIEW OR TAP PRIVATE PROOF SCREENSHOTS)
  Widget _buildMatchHistorySection(
      TeamModel team, String currentUid, List<TeamModel> userTeams) {
    final targetUuid = SupabaseService.toUuid(widget.teamId).toLowerCase();
    final targetRawId = widget.teamId.toLowerCase();

    // Check all team IDs current user belongs to
    final Set<String> myTeamIds = {};
    for (final ut in userTeams) {
      myTeamIds.add(ut.id.toLowerCase());
      myTeamIds.add(SupabaseService.toUuid(ut.id).toLowerCase());
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader('Match & Tournament History 📜'),
        StreamBuilder<List<Map<String, dynamic>>>(
          stream: SupabaseService.client
              .from('active_matches')
              .stream(primaryKey: ['id']),
          builder: (context, snapshot) {
            final all = snapshot.data ?? [];
            final completedMatches = all.where((m) {
              final st = (m['status'] ?? '').toString().toLowerCase();
              if (st != 'completed') return false;
              final participants = m['participants'];
              final List<String> pList = [];
              if (participants is List) {
                pList.addAll(
                    participants.map((p) => p.toString().toLowerCase()));
              }
              pList.add((m['team1_id'] ?? '').toString().toLowerCase());
              pList.add((m['team2_id'] ?? '').toString().toLowerCase());
              pList.add((m['winner_team_id'] ?? '').toString().toLowerCase());
              return pList.contains(targetUuid) ||
                  pList.contains(targetRawId);
            }).toList();

            completedMatches.sort((a, b) {
              final aDate = a['ended_at'] ?? a['created_at'] ?? '';
              final bDate = b['ended_at'] ?? b['created_at'] ?? '';
              return bDate.toString().compareTo(aDate.toString());
            });

            if (completedMatches.isEmpty) {
              return Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
                decoration: BoxDecoration(
                  color: ThemeService.card,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Column(
                  children: [
                    Icon(Icons.history_rounded,
                        color: ThemeService.textSecondary.withOpacity(0.4), size: 36),
                    const SizedBox(height: 8),
                    Text(
                      'No Matches Played Yet',
                      style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 13),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Completed team battles and tournament matches will appear here',
                      style:
                          TextStyle(color: ThemeService.textSecondary, fontSize: 11),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              );
            }

            return Column(
              children: completedMatches.map((m) {
                final t1 = (m['team1_id'] ?? '').toString();
                final t2 = (m['team2_id'] ?? '').toString();
                final isT1 = t1.toLowerCase() == targetUuid ||
                    t1.toLowerCase() == targetRawId;
                final opId = isT1 ? t2 : t1;

                final winnerId =
                    (m['winner_team_id'] ?? '').toString().toLowerCase();
                final resultStr = (m['result'] ?? '').toString().toLowerCase();
                final isDraw = resultStr == 'draw';
                final isWon = !isDraw &&
                    (winnerId == targetUuid || winnerId == targetRawId);

                final proofUrl = m['proof_url']?.toString();
                final dateRaw = m['ended_at'] ?? m['created_at'];
                String formattedDate = '';
                if (dateRaw != null) {
                  final dt = LocalTimeUtils.tryParseLocal(dateRaw);
                  if (dt != null) {
                    formattedDate =
                        DateFormat('dd MMM yyyy, hh:mm a').format(dt);
                  } else {
                    formattedDate = dateRaw.toString();
                  }
                }

                // 🌟 Anti-Leak Check: Sirf match ke participants proof screenshot dekh sakte hain
                final bool canViewProof = team.isMember(currentUid) ||
                    team.isLeader(currentUid) ||
                    myTeamIds.contains(t1.toLowerCase()) ||
                    myTeamIds.contains(t2.toLowerCase());

                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: ThemeService.card,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: ThemeService.border),
                  ),
                  child: Row(
                    children: [
                      // Proof Container (Outsiders see Verified Shield, Participants see Screenshot)
                      GestureDetector(
                        onTap: (canViewProof && proofUrl != null && proofUrl.isNotEmpty)
                            ? () => _showProofDialog(context, proofUrl)
                            : null,
                        child: Container(
                          width: 52,
                          height: 52,
                          decoration: BoxDecoration(
                            color: ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(8),
                            border:
                                Border.all(color: ThemeService.border),
                          ),
                          child: (canViewProof && proofUrl != null && proofUrl.isNotEmpty)
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: CachedNetworkImage(
                                    imageUrl: proofUrl,
                                    fit: BoxFit.cover,
                                    placeholder: (_, __) => const Center(
                                      child: SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Color(0xFF00FF88)),
                                      ),
                                    ),
                                    errorWidget: (_, __, ___) => const Icon(
                                      Icons.image_not_supported_rounded,
                                      color: Colors.white30,
                                      size: 20,
                                    ),
                                  ),
                                )
                              : const Center(
                                  child: Icon(
                                    Icons.verified_user_rounded,
                                    color: Color(0xFF00FF88),
                                    size: 24,
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            FutureBuilder<Map<String, dynamic>>(
                              future: () async {
                                if (!isT1 && m['team1'] is Map) {
                                  final name =
                                      m['team1']['name']?.toString() ?? '';
                                  final tag =
                                      m['team1']['tag']?.toString() ?? '';
                                  if (name.isNotEmpty)
                                    return {'name': name, 'tag': tag};
                                } else if (isT1 && m['team2'] is Map) {
                                  final name =
                                      m['team2']['name']?.toString() ?? '';
                                  final tag =
                                      m['team2']['tag']?.toString() ?? '';
                                  if (name.isNotEmpty)
                                    return {'name': name, 'tag': tag};
                                }

                                try {
                                  final tUuid = SupabaseService.toUuid(opId);
                                  final sRes = await SupabaseService.client
                                      .from('teams')
                                      .select('name, tag')
                                      .eq('id', tUuid)
                                      .maybeSingle();
                                  if (sRes != null && sRes['name'] != null) {
                                    return {
                                      'name': sRes['name'].toString(),
                                      'tag': sRes['tag']?.toString() ?? '',
                                    };
                                  }
                                } catch (_) {}

                                try {
                                  final fTeam =
                                      await _teamService.getTeam(opId);
                                  if (fTeam != null) {
                                    return {
                                      'name': fTeam.name,
                                      'tag': fTeam.tag
                                    };
                                  }
                                } catch (_) {}

                                final fallbackName =
                                    m['opponent_name']?.toString() ??
                                        'Opponent';
                                return {'name': fallbackName, 'tag': ''};
                              }(),
                              builder: (context, opSnap) {
                                final opData = opSnap.data;
                                final opName = opData?['name'] ?? 'Opponent';
                                final opTag = opData?['tag'] ?? '';
                                final tagStr =
                                    opTag.isNotEmpty ? ' [$opTag]' : '';

                                final mTitle = (m['title'] ?? '').toString();
                                final isTournament = mTitle.contains('Tournament') || mTitle.contains('🏆') || m['id'].toString().contains('tourn');
                                if (isTournament) {
                                  return Text(
                                    mTitle.isNotEmpty ? mTitle : '🏆 Tournament Champion (+25 Pts)',
                                    style: const TextStyle(
                                      color: Color(0xFFFFD700),
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13.5,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  );
                                }

                                return Text(
                                  'vs $opName$tagStr',
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                );
                              },
                            ),
                            const SizedBox(height: 4),
                            if (formattedDate.isNotEmpty)
                              Text(
                                formattedDate,
                                style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontSize: 11,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                          color: isWon
                              ? const Color(0xFF00FF88).withOpacity(0.18)
                              : isDraw
                                  ? const Color(0xFFFFB800).withOpacity(0.18)
                                  : const Color(0xFFFF4655).withOpacity(0.18),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isWon
                                ? const Color(0xFF00FF88)
                                : isDraw
                                    ? const Color(0xFFFFB800)
                                    : const Color(0xFFFF4655),
                            width: 1.5,
                          ),
                        ),
                        child: Text(
                          isWon
                              ? 'WON 🏆'
                              : isDraw
                                  ? 'DRAW 🤝'
                                  : 'LOST ❌',
                          style: TextStyle(
                            color: isWon
                                ? const Color(0xFF00FF88)
                                : isDraw
                                    ? const Color(0xFFFFB800)
                                    : const Color(0xFFFF4655),
                            fontWeight: FontWeight.w900,
                            fontSize: 12.5,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            );
          },
        ),
      ],
    );
  }
}
