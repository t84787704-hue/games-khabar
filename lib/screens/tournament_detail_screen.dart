import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/ad_free_service.dart';
import '../services/coin_wallet_service.dart';
import '../services/wallet_repository.dart';
import '../services/image_compression_service.dart';
import '../services/supabase_service.dart';
import '../services/team_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/theme_service.dart';
import '../models/team_model.dart';
import 'coin_wallet_screen.dart';
import 'team_profile_screen.dart';
import '../services/app_share_service.dart';
import '../services/tournament_ad_gate_service.dart';
import '../services/tournament_entry_payment_service.dart';
import '../services/tournament_host_service.dart';
import '../services/tournament_payout_service.dart';
import '../utils/local_time_utils.dart';
import '../widgets/tournament_ad_gate_widgets.dart';
import '../widgets/tournament_entry_payment_sheet.dart';
import '../widgets/tournament_host_badge.dart';
import '../widgets/tournament_payout_banner.dart';
import '../widgets/tournament_prize_distribution_widgets.dart';
import '../widgets/win_proof_standards.dart';

class TournamentDetailScreen extends StatefulWidget {
  final String? tournamentId;
  final Map<String, dynamic>? initialData;
  final Map<String, dynamic>? tournament;
  final bool isRegistered;
  final String? selectedGameName;

  const TournamentDetailScreen({
    super.key,
    this.tournamentId,
    this.initialData,
    this.tournament,
    this.isRegistered = false,
    this.selectedGameName,
  });

  static final Set<String> _optimisticSoloRegistrationKeys = <String>{};
  static final Set<String> _optimisticSquadRegistrationKeys = <String>{};
  static final Map<String, String> _optimisticOriginalTournamentIds =
      <String, String>{};

  static String _normalizeRegKeyPart(String? raw) =>
      (raw ?? '').trim().toLowerCase();

  static void recordOptimisticRegistration({
    required String tournamentId,
    required String userId,
    String? teamId,
    required bool isSinglePlayerSlot,
  }) {
    final cleanTId = tournamentId.trim();
    final tKey = _normalizeRegKeyPart(cleanTId);
    final uKey = _normalizeRegKeyPart(userId);
    final teamKey = _normalizeRegKeyPart(teamId);
    if (tKey.isEmpty) return;
    _optimisticOriginalTournamentIds[tKey] = cleanTId;
    if (isSinglePlayerSlot) {
      if (uKey.isNotEmpty) {
        _optimisticSoloRegistrationKeys.add('$tKey|u:$uKey');
        _optimisticSquadRegistrationKeys.add('$tKey|u:$uKey');
      }
    } else {
      if (uKey.isNotEmpty) {
        _optimisticSquadRegistrationKeys.add('$tKey|u:$uKey');
      }
      if (teamKey.isNotEmpty) {
        _optimisticSquadRegistrationKeys.add('$tKey|t:$teamKey');
      }
    }
  }

  static bool hasOptimisticRegistration({
    required String tournamentId,
    required String userId,
    Iterable<String> teamIds = const <String>[],
    required bool isSinglePlayerSlot,
  }) {
    final tKey = _normalizeRegKeyPart(tournamentId);
    final uKey = _normalizeRegKeyPart(userId);
    if (tKey.isEmpty) return false;
    if (isSinglePlayerSlot) {
      return uKey.isNotEmpty &&
          _optimisticSoloRegistrationKeys.contains('$tKey|u:$uKey');
    }
    if (uKey.isNotEmpty &&
        _optimisticSquadRegistrationKeys.contains('$tKey|u:$uKey')) {
      return true;
    }
    for (final tid in teamIds) {
      final teamKey = _normalizeRegKeyPart(tid);
      if (teamKey.isNotEmpty &&
          _optimisticSquadRegistrationKeys.contains('$tKey|t:$teamKey')) {
        return true;
      }
    }
    return false;
  }

  static Set<String> optimisticTournamentIdsFor({
    required String userId,
    Iterable<String> teamIds = const <String>[],
    required bool isSinglePlayerSlot,
  }) {
    final uKey = _normalizeRegKeyPart(userId);
    final normalizedTeams = teamIds
        .map(_normalizeRegKeyPart)
        .where((id) => id.isNotEmpty)
        .toSet();
    final result = <String>{};
    final source = isSinglePlayerSlot
        ? _optimisticSoloRegistrationKeys
        : _optimisticSquadRegistrationKeys;
    for (final entry in source) {
      final idx = entry.indexOf('|');
      if (idx <= 0) continue;
      final tKey = entry.substring(0, idx);
      final subject = entry.substring(idx + 1);
      final resolvedId = _optimisticOriginalTournamentIds[tKey] ?? tKey;
      if (uKey.isNotEmpty && subject == 'u:$uKey') {
        result.add(resolvedId);
      } else if (!isSinglePlayerSlot && subject.startsWith('t:')) {
        final teamKey = subject.substring(2);
        if (normalizedTeams.contains(teamKey)) {
          result.add(resolvedId);
        }
      }
    }
    return result;
  }

  static void clearOptimisticRegistrations() {
    _optimisticSoloRegistrationKeys.clear();
    _optimisticSquadRegistrationKeys.clear();
    _optimisticOriginalTournamentIds.clear();
  }

  @override
  State<TournamentDetailScreen> createState() => _TournamentDetailScreenState();
}

class _TournamentDetailScreenState extends State<TournamentDetailScreen>
    with WidgetsBindingObserver {
  // Timeline windows (minutes)
  static const int kRoomShareLeadMinutes = 15; // 10–15 minutes before match start
  static const int kEntryLockLeadMinutes = 3; // 2–3 minutes before custom room start
  static const int kWinProofUnlockAfterStartMinutes = 0; // No time restriction on win proof upload

  Map<String, dynamic>? _tournament;
  List<Map<String, dynamic>> _registrations = [];
  bool _isLoading = true;
  bool _isTournamentUnavailable = false;
  bool _isUploadingProof = false;
  bool _isRegistering = false;
  bool _isUserRegistered = false;
  bool _isResolvingRegistration = false;
  String? _myTeamId;
  String? _myTeamName;
  List<String> _myAllTeamIds = [];
  List<String> _registeredTeamIds = [];
  List<String> _registeredTeamNames = [];
  String? _winnerTeamId;
  String? _winnerTeamName;
  String? _winnerTeamTag;
  List<String> _winnerMemberIds = [];
  String? _winnerLeaderId;
  bool _hasAutoShownResultDialog = false;
  Timer? _clockTickTimer;
  String? _copiedCredentialKey;
  Timer? _copyFeedbackTimer;
  HostProfileInfo? _hostProfileInfo;

  bool _isFullTournamentRecord(Map<String, dynamic>? data) {
    if (data == null) return false;
    final hasId = data['id'] != null && data['id'].toString().trim().isNotEmpty;
    final hasGameOrFormat = data['game_name'] != null ||
        data['game'] != null ||
        data['game_mode'] != null ||
        data['match_format'] != null ||
        data['format'] != null;
    final hasTimestampOrStatus = data['match_time'] != null ||
        data['created_at'] != null ||
        data['max_slots'] != null ||
        data['max_teams'] != null;
    return hasId && hasGameOrFormat && hasTimestampOrStatus;
  }

  DateTime? _parseMatchTimeUtc(dynamic rawMatchTime) {
    final str = rawMatchTime?.toString().trim();
    if (str == null || str.isEmpty) return null;
    return DateTime.tryParse(str)?.toUtc();
  }

  String get currentUid =>
      SupabaseService.client.auth.currentUser?.id ??
      GamerAuthService().currentUid ??
      '';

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
    if (str.isEmpty || str == 'free' || str == '0' || str.contains('free')) {
      return 0;
    }
    final digits = RegExp(r'\d+').firstMatch(str)?.group(0);
    return digits != null ? (int.tryParse(digits) ?? 0) : 0;
  }

  String _formatEntryFeeLabel(dynamic rawFee) {
    final feeCoins = _parseEntryFeeCoins(rawFee);
    if (feeCoins <= 0) {
      return 'Free Entry (PKR 0)';
    }
    return 'PKR ${NumberFormat('#,###').format(feeCoins)}';
  }

  bool _isWithinEntryLock(DateTime? matchTime) {
    if (matchTime == null) return false;
    final lockCutoffUtc = matchTime
        .toUtc()
        .subtract(const Duration(minutes: kEntryLockLeadMinutes));
    final nowUtc = DateTime.now().toUtc();
    return nowUtc.isAfter(lockCutoffUtc) ||
        nowUtc.isAtSameMomentAs(lockCutoffUtc);
  }

  bool _isWithinRoomShareWindow(DateTime? matchTime, String rawStatus) {
    final lower = rawStatus.trim().toLowerCase();
    if (lower == 'live' ||
        lower == 'active' ||
        lower == 'ongoing' ||
        lower == 'in_progress' ||
        lower == 'completed') {
      return true;
    }
    if (matchTime == null) return true;
    final shareCutoffUtc = matchTime
        .toUtc()
        .subtract(const Duration(minutes: kRoomShareLeadMinutes));
    final nowUtc = DateTime.now().toUtc();
    return nowUtc.isAfter(shareCutoffUtc) ||
        nowUtc.isAtSameMomentAs(shareCutoffUtc);
  }

  bool _hasMatchStarted(DateTime? matchTime, String rawStatus) {
    final lower = rawStatus.trim().toLowerCase();
    if (lower == 'live' ||
        lower == 'active' ||
        lower == 'ongoing' ||
        lower == 'in_progress' ||
        lower == 'completed') {
      return true;
    }
    if (matchTime == null) return false;
    final nowUtc = DateTime.now().toUtc();
    final matchUtc = matchTime.toUtc();
    return nowUtc.isAfter(matchUtc) || nowUtc.isAtSameMomentAs(matchUtc);
  }

  /// Win Proof submission is available at any time without any 20-minute timer restriction.
  bool _isWinProofUnlocked(DateTime? matchTime, String rawStatus) {
    final lower = rawStatus.trim().toLowerCase();
    if (lower == 'cancelled') {
      return false;
    }
    return true;
  }

  int _minutesUntilWinProofUnlock(DateTime? matchTime) {
    return 0;
  }

  String get effectiveTournamentId {
    if (widget.tournamentId != null && widget.tournamentId!.isNotEmpty) {
      return widget.tournamentId!;
    }
    final tMap = widget.tournament ?? widget.initialData;
    if (tMap != null && tMap['id'] != null) {
      return tMap['id'].toString();
    }
    return '';
  }

  Map<String, dynamic> _sanitizeInitialTournamentMap(Map<String, dynamic> raw) {
    final copy = Map<String, dynamic>.from(raw);
    final url = _extractProofImageUrl(copy);
    if (url.isEmpty) {
      copy['is_proof_submitted'] = false;
      copy.remove('proof_team_name');
      copy.remove('proof_team_id');
    }
    return copy;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    TournamentEntryPaymentService.revisionNotifier
        .addListener(_onEntryPaymentRevisionChanged);
    final initData = widget.tournament ?? widget.initialData;
    final initSinglePlayer = TeamService.isSinglePlayerSlotFormat(
      TeamService.resolveTournamentFormat(initData),
    );
    _isUserRegistered = widget.isRegistered ||
        TournamentDetailScreen.hasOptimisticRegistration(
          tournamentId: effectiveTournamentId,
          userId: currentUid,
          teamIds: _myAllTeamIds,
          isSinglePlayerSlot: initSinglePlayer,
        ) ||
        TournamentEntryPaymentService.instance.isEntryApprovedForTournament(
          tournamentId: effectiveTournamentId,
          userId: currentUid,
          teamIds: _myAllTeamIds,
          isSinglePlayerSlot: initSinglePlayer,
        );
    _isResolvingRegistration = !_isUserRegistered && currentUid.trim().isNotEmpty;
    if (_isFullTournamentRecord(initData)) {
      _tournament = _sanitizeInitialTournamentMap(initData!);
      _isLoading = false;
    } else {
      _tournament = null;
      _isLoading = true;
    }
    _loadTournamentData();
    _clockTickTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  void _onEntryPaymentRevisionChanged() {
    if (!mounted) return;
    final tId = effectiveTournamentId.trim();
    if (tId.isEmpty) return;
    final isSinglePlayer = TeamService.isSinglePlayerSlotFormat(
      TeamService.resolveTournamentFormat(
        _tournament ?? widget.tournament ?? widget.initialData,
      ),
    );
    final teamIdSet = <String>{
      ..._myAllTeamIds,
      if (_myTeamId != null && _myTeamId!.isNotEmpty) _myTeamId!,
    };
    final bool nowApproved =
        TournamentEntryPaymentService.instance.isEntryApprovedForTournament(
      tournamentId: tId,
      userId: currentUid,
      teamIds: teamIdSet,
      isSinglePlayerSlot: isSinglePlayer,
    );
    if (nowApproved && !_isUserRegistered) {
      setState(() {
        _isUserRegistered = true;
        _isResolvingRegistration = false;
      });
      unawaited(_loadTournamentData());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(_loadTournamentData());
    }
  }

  @override
  void didUpdateWidget(covariant TournamentDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldId = (oldWidget.tournamentId ??
            oldWidget.tournament?['id'] ??
            oldWidget.initialData?['id'] ??
            '')
        .toString()
        .trim();
    final newId = effectiveTournamentId.trim();
    if (oldId != newId) {
      _copyFeedbackTimer?.cancel();
      final initData = widget.tournament ?? widget.initialData;
      final initSinglePlayer = TeamService.isSinglePlayerSlotFormat(
        TeamService.resolveTournamentFormat(initData),
      );
      setState(() {
        _copiedCredentialKey = null;
        _hostProfileInfo = null;
        _isUserRegistered = widget.isRegistered ||
            TournamentDetailScreen.hasOptimisticRegistration(
              tournamentId: newId,
              userId: currentUid,
              teamIds: _myAllTeamIds,
              isSinglePlayerSlot: initSinglePlayer,
            ) ||
            TournamentEntryPaymentService.instance.isEntryApprovedForTournament(
              tournamentId: newId,
              userId: currentUid,
              teamIds: _myAllTeamIds,
              isSinglePlayerSlot: initSinglePlayer,
            );
        _isResolvingRegistration =
            !_isUserRegistered && currentUid.trim().isNotEmpty;
        _registrations = [];
        _winnerTeamId = null;
        _winnerTeamName = null;
        _winnerTeamTag = null;
        _winnerLeaderId = null;
        _winnerMemberIds = [];
        _hasAutoShownResultDialog = false;
        _isTournamentUnavailable = false;
        if (_isFullTournamentRecord(initData)) {
          _tournament = _sanitizeInitialTournamentMap(initData!);
          _isLoading = false;
        } else {
          _tournament = null;
          _isLoading = true;
        }
      });
      _loadTournamentData();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    TournamentEntryPaymentService.revisionNotifier
        .removeListener(_onEntryPaymentRevisionChanged);
    _clockTickTimer?.cancel();
    _copyFeedbackTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyRoomCredential({
    required String fieldKey,
    required String label,
    required String value,
  }) async {
    final cleanValue = value.trim();
    if (cleanValue.isEmpty) return;

    await HapticFeedback.lightImpact();
    await Clipboard.setData(ClipboardData(text: cleanValue));

    if (!mounted) return;
    _copyFeedbackTimer?.cancel();
    setState(() {
      _copiedCredentialKey = fieldKey;
    });
    _copyFeedbackTimer = Timer(const Duration(seconds: 2), () {
      if (mounted && _copiedCredentialKey == fieldKey) {
        setState(() {
          _copiedCredentialKey = null;
        });
      }
    });

    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text('$label copied: $cleanValue'),
        backgroundColor: ThemeService.isDarkMode
            ? const Color(0xFF00A855)
            : const Color(0xFF059669),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Widget _buildCredentialCopyRow({
    required String fieldKey,
    required String label,
    required String value,
    required bool canCopy,
    required bool isDark,
    required Color accentGreen,
    required Color textPri,
    required Color textSec,
  }) {
    final bool isCopied = canCopy && _copiedCredentialKey == fieldKey;
    final Color surfaceColor = isDark
        ? Colors.black.withOpacity(0.28)
        : Colors.white.withOpacity(0.86);
    final Color borderColor = isCopied
        ? accentGreen
        : canCopy
            ? accentGreen.withOpacity(isDark ? 0.35 : 0.30)
            : textSec.withOpacity(0.20);

    return Material(
      color: surfaceColor,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: canCopy
            ? () => _copyRoomCredential(
                  fieldKey: fieldKey,
                  label: label,
                  value: value,
                )
            : null,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: double.infinity,
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: borderColor,
              width: isCopied ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: accentGreen.withOpacity(isDark ? 0.16 : 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    color: isDark ? accentGreen : const Color(0xFF065F46),
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  value,
                  softWrap: true,
                  style: TextStyle(
                    color: canCopy ? accentGreen : textSec,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w900,
                    fontFamily: 'monospace',
                    fontFeatures: const [ui.FontFeature.tabularFigures()],
                    letterSpacing: 0.5,
                    height: 1.25,
                  ),
                ),
              ),
              if (canCopy) ...[
                const SizedBox(width: 8),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: isCopied
                        ? accentGreen
                        : accentGreen.withOpacity(isDark ? 0.18 : 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: accentGreen.withOpacity(isCopied ? 1.0 : 0.35),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isCopied ? Icons.check_rounded : Icons.copy_rounded,
                        size: 14,
                        color: isCopied
                            ? (isDark ? Colors.black : Colors.white)
                            : accentGreen,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        isCopied ? 'Copied' : 'Copy',
                        style: TextStyle(
                          color: isCopied
                              ? (isDark ? Colors.black : Colors.white)
                              : accentGreen,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _resolveMyTeam() async {
    _myTeamId = null;
    _myTeamName = null;
    _myAllTeamIds = [];
    final uid = currentUid.trim();
    if (uid.isEmpty) return;
    final uidUuid = SupabaseService.toUuid(uid);

    void trackTeamId(String? rawId) {
      final clean = (rawId ?? '').trim();
      if (clean.isEmpty) return;
      if (!_myAllTeamIds.any((existing) => _idsMatch(existing, clean))) {
        _myAllTeamIds.add(clean);
      }
    }

    try {
      final leaderTeamRows = await SupabaseService.client
          .from('teams')
          .select('id, name')
          .or('leader_id.eq.$uid,leader_id.eq.$uidUuid');

      if (leaderTeamRows is List && leaderTeamRows.isNotEmpty) {
        for (final row in leaderTeamRows) {
          final tid = row['id']?.toString();
          trackTeamId(tid);
          if (_myTeamId == null || _myTeamId!.isEmpty) {
            _myTeamId = tid;
            _myTeamName = row['name']?.toString();
          }
        }
      }

      try {
        final capRows = await SupabaseService.client
            .from('teams')
            .select('id, name')
            .or('captain_id.eq.$uid,captain_id.eq.$uidUuid');
        if (capRows is List && capRows.isNotEmpty) {
          for (final row in capRows) {
            final tid = row['id']?.toString();
            trackTeamId(tid);
            if (_myTeamId == null || _myTeamId!.isEmpty) {
              _myTeamId = tid;
              _myTeamName = row['name']?.toString();
            }
          }
        }
      } catch (_) {}

      try {
        final memberRows = await SupabaseService.client
            .from('team_members')
            .select('team_id, teams(name)')
            .or('user_id.eq.$uid,user_id.eq.$uidUuid');
        if (memberRows is List && memberRows.isNotEmpty) {
          for (final row in memberRows) {
            final tid = row['team_id']?.toString();
            trackTeamId(tid);
            if (_myTeamId == null || _myTeamId!.isEmpty) {
              _myTeamId = tid;
              _myTeamName =
                  (row['teams'] as Map?)?['name']?.toString() ?? _myTeamName;
            }
          }
        }
      } catch (_) {}

      try {
        final myTeams = await TeamService().getUserTeams(uid);
        for (final t in myTeams) {
          trackTeamId(t.id);
          if (_myTeamId == null || _myTeamId!.isEmpty) {
            _myTeamId = t.id;
            _myTeamName = t.name;
          }
        }
      } catch (_) {}
    } catch (e) {
      debugPrint('[TournamentDetail] _resolveMyTeam error: $e');
    }
  }

  Future<void> _loadTournamentData() async {
    try {
      await _resolveMyTeam();
      final String syncUid = currentUid.trim();
      if (syncUid.isNotEmpty) {
        try {
          await TournamentEntryPaymentService.instance.fetchUserEntryPayments(
            userId: syncUid,
            teamIds: <String>{
              ..._myAllTeamIds,
              if (_myTeamId != null && _myTeamId!.isNotEmpty) _myTeamId!,
            },
          );
        } catch (_) {}
      }

      String tId = effectiveTournamentId;
      Map<String, dynamic>? res;

      if (tId.isNotEmpty) {
        try {
          res = await SupabaseService.client
              .from('tournaments')
              .select()
              .eq('id', tId)
              .maybeSingle();
        } catch (_) {}
      }

      final rawTitle = (_tournament?['title'] ??
              _tournament?['name'] ??
              widget.tournament?['title'] ??
              widget.initialData?['title'] ??
              '')
          .toString();
      final cleanTitle = rawTitle
          .replaceAll(
            RegExp(
              r'🏆\s*Tournament\s*Champion!\s*\([^)]*\)\s*',
              caseSensitive: false,
            ),
            '',
          )
          .trim();
      final searchTitle = cleanTitle.isNotEmpty ? cleanTitle : rawTitle;

      if (res == null && tId.isEmpty && searchTitle.isNotEmpty) {
        try {
          res = await SupabaseService.client
              .from('tournaments')
              .select()
              .ilike('title', searchTitle)
              .order('created_at', ascending: false)
              .limit(1)
              .maybeSingle();
        } catch (_) {}
      }

      if (res != null) {
        final String priorBanner = TeamService.parseTournamentCustomBanner(
          _tournament ?? widget.tournament ?? widget.initialData,
        );
        _tournament = Map<String, dynamic>.from(res);
        final bool freshHasRules =
            (_tournament!['rules'] ?? '').toString().trim().isNotEmpty;
        if (!freshHasRules &&
            TeamService.parseTournamentCustomBanner(_tournament).isEmpty &&
            priorBanner.isNotEmpty) {
          _tournament!['custom_banner_text'] = priorBanner;
        }
        _isTournamentUnavailable = false;
        tId = _tournament!['id']?.toString() ?? tId;
        final int detailRequiredAds =
            TournamentAdGateService.resolveRequiredAdsToJoin(_tournament);
        if (detailRequiredAds > 0 && tId.isNotEmpty) {
          unawaited(
            TournamentAdGateService.fetchUserProgress(
              tournamentId: tId,
              requiredAds: detailRequiredAds,
              forceRefresh: true,
            ),
          );
        }
      } else if (!_isFullTournamentRecord(_tournament)) {
        // The requested tournament record does not exist in Supabase (deleted or expired)
        _tournament = null;
        _isTournamentUnavailable = true;
        if (mounted) {
          setState(() {
            _isLoading = false;
            _isResolvingRegistration = false;
          });
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: const Text(
                  'This tournament has already ended or is no longer available.',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                backgroundColor: const Color(0xFFFF4655),
                behavior: SnackBarBehavior.floating,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            );
        }
        return;
      }

      if (tId.isEmpty && res == null && _tournament == null) {
        if (mounted) {
          setState(() {
            _isTournamentUnavailable = true;
            _isLoading = false;
          });
        }
        return;
      }

      // Resolve tournament creator profile & role for "Hosted by: <name> · HOST"
      final String createdByUid =
          (_tournament?['created_by'] ?? '').toString().trim();
      if (createdByUid.isNotEmpty) {
        try {
          _hostProfileInfo = await TournamentHostService.instance
              .fetchHostInfoForUser(createdByUid, forceRefresh: true);
        } catch (_) {
          _hostProfileInfo = null;
        }
      } else {
        _hostProfileInfo = null;
      }

      // Load registrations with team info (bounded to max 50 slots)
      bool loadedRegistrationsOk = false;
      try {
        List<dynamic>? regRes;
        if (tId.isNotEmpty) {
          try {
            regRes = await SupabaseService.client
                .from('tournament_registrations')
                .select('*, teams(id, name, tag, logo_url, leader_id)')
                .eq('tournament_id', tId)
                .order('slot_number', ascending: true)
                .limit(50);
          } catch (_) {
            regRes = await SupabaseService.client
                .from('tournament_registrations')
                .select()
                .eq('tournament_id', tId)
                .limit(50);
          }
        }

        final String loadedFormat =
            TeamService.resolveTournamentFormat(_tournament);
        final bool isSinglePlayerSlotFormat =
            TeamService.isSinglePlayerSlotFormat(loadedFormat);

        if (regRes is List) {
          loadedRegistrationsOk = true;
          final List<Map<String, dynamic>> enriched = [];
          for (final r in regRes) {
            final regMap = Map<String, dynamic>.from(r);
            if (!isSinglePlayerSlotFormat &&
                regMap['teams'] == null &&
                regMap['team_id'] != null) {
              final tid = regMap['team_id'].toString();
              try {
                final tUuid = SupabaseService.toUuid(tid);
                final tRow = await SupabaseService.client
                    .from('teams')
                    .select('id, name, tag, logo_url, leader_id')
                    .or('id.eq.$tUuid,id.eq.$tid')
                    .maybeSingle();
                if (tRow != null) {
                  regMap['teams'] = tRow;
                }
              } catch (_) {}
            } else if (isSinglePlayerSlotFormat ||
                (regMap['team_id'] ?? '').toString().trim().isEmpty) {
              final pUid =
                  (regMap['leader_id'] ?? regMap['user_id'] ?? '').toString().trim();
              if (pUid.isNotEmpty) {
                try {
                  final pRow = await SupabaseService.client
                      .from('profiles')
                      .select('name, username, full_name')
                      .eq('id', pUid)
                      .maybeSingle();
                  if (pRow != null) {
                    final pName = (pRow['name'] ??
                            pRow['full_name'] ??
                            pRow['username'] ??
                            '')
                        .toString()
                        .trim();
                    if (pName.isNotEmpty) {
                      regMap['player_name'] = pName;
                    }
                  }
                } catch (_) {}
              }
            }
            enriched.add(regMap);
          }
          _registrations = enriched;
        }
      } catch (e) {
        debugPrint('[TournamentDetail] Error loading registrations: $e');
      }

      // Check if current user or user's team is registered, and sync any team-level proof submission
      final uid = currentUid;
      final String activeFormat =
          TeamService.resolveTournamentFormat(_tournament);
      final bool isSinglePlayerRegMode =
          TeamService.isSinglePlayerSlotFormat(activeFormat);
      _registeredTeamIds = [];
      _registeredTeamNames = [];
      bool serverRegistered = false;
      if (_registrations.isNotEmpty) {
        for (final r in _registrations) {
          final rLeader = (r['leader_id'] ?? r['user_id'] ?? '').toString().trim();
          final rTeam = (r['team_id'] ?? '').toString().trim();
          final Map? tMap = r['teams'] as Map?;
          final rTeamLeader = (tMap?['leader_id'] ?? '').toString().trim();
          bool isMemberOfRegTeam = false;
          if (!isSinglePlayerRegMode && rTeam.isNotEmpty) {
            if (_myAllTeamIds.any((id) => _idsMatch(id, rTeam))) {
              isMemberOfRegTeam = true;
            } else {
              final cachedRegTeam = TeamService().getCachedTeam(rTeam);
              if (cachedRegTeam != null &&
                  uid.isNotEmpty &&
                  (_idsMatch(cachedRegTeam.leaderId, uid) ||
                      cachedRegTeam.members.any((m) => _idsMatch(m, uid)))) {
                isMemberOfRegTeam = true;
              }
            }
          }
          // For 1vs1 Duel and Solo, NEVER match by team_id so 4-player squad teammates are never auto-locked.
          final bool isMyReg = isSinglePlayerRegMode
              ? (uid.isNotEmpty && _idsMatch(rLeader, uid))
              : ((uid.isNotEmpty &&
                      (_idsMatch(rLeader, uid) || _idsMatch(rTeamLeader, uid))) ||
                  (_myTeamId != null &&
                      _myTeamId!.isNotEmpty &&
                      _idsMatch(rTeam, _myTeamId)) ||
                  isMemberOfRegTeam);
          if (isMyReg) {
            serverRegistered = true;
            if (!isSinglePlayerRegMode) {
              if (rTeam.isNotEmpty) {
                if (!_registeredTeamIds.any((id) => _idsMatch(id, rTeam))) {
                  _registeredTeamIds.add(rTeam);
                }
                _myTeamId = rTeam;
              }
              final regTeamName =
                  (tMap?['name'] ?? r['team_name'] ?? '').toString().trim();
              if (regTeamName.isNotEmpty) {
                if (!_registeredTeamNames.any(
                  (n) => n.toLowerCase() == regTeamName.toLowerCase(),
                )) {
                  _registeredTeamNames.add(regTeamName);
                }
                _myTeamName = regTeamName;
              }
            }
          }

          // Sync existing proof from tournament_registrations ONLY when a real non-empty proof_url exists
          final regProofUrl = _extractProofImageUrl(r);
          final regProofStatus =
              (r['proof_status'] ?? '').toString().trim().toLowerCase();
          if (_tournament != null &&
              regProofUrl.isNotEmpty &&
              _isActiveProofStatus(regProofStatus, regProofUrl)) {
            final curTStatus = (_tournament!['status'] ?? '')
                .toString()
                .trim()
                .toLowerCase();
            final curWinnerTid =
                (_tournament!['winner_team_id'] ?? '').toString().trim();
            final curTProofUrl = _extractProofImageUrl(_tournament);
            final curTProofStatus = (_tournament!['proof_status'] ?? '')
                .toString()
                .trim()
                .toLowerCase();
            final bool isRegApproved =
                regProofStatus == 'approved' || regProofStatus == 'accepted';
            final bool isTournamentProofRejected =
                curTProofStatus == 'rejected' || curTProofStatus == 'declined';
            if (!isTournamentProofRejected &&
                (curTStatus != 'completed' || isRegApproved) &&
                curWinnerTid.isEmpty &&
                !_isActiveProofStatus(curTProofStatus, curTProofUrl)) {
              _tournament!['proof_url'] = regProofUrl;
              _tournament!['proof_status'] =
                  regProofStatus.isEmpty ? 'under_review' : regProofStatus;
              if (rTeam.isNotEmpty) {
                _tournament!['proof_team_id'] = rTeam;
              }
              final regTeamName = ((r['teams'] as Map?)?['name'] ??
                      r['team_name'] ??
                      '')
                  .toString()
                  .trim();
              if (regTeamName.isNotEmpty) {
                _tournament!['proof_team_name'] = regTeamName;
              }
            }
          }
        }
      }
      final Set<String> allMyTeamIdSet = <String>{
        ..._myAllTeamIds,
        if (_myTeamId != null && _myTeamId!.isNotEmpty) _myTeamId!,
      };
      final bool hasOptimisticReg =
          TournamentDetailScreen.hasOptimisticRegistration(
        tournamentId: tId,
        userId: uid,
        teamIds: allMyTeamIdSet,
        isSinglePlayerSlot: isSinglePlayerRegMode,
      );
      bool hasApprovedEntryPayment =
          TournamentEntryPaymentService.instance.isEntryApprovedForTournament(
        tournamentId: tId,
        userId: uid,
        teamIds: allMyTeamIdSet,
        isSinglePlayerSlot: isSinglePlayerRegMode,
      );
      if (!serverRegistered && !hasApprovedEntryPayment && uid.isNotEmpty && tId.isNotEmpty) {
        hasApprovedEntryPayment = await TournamentEntryPaymentService.instance
            .checkApprovedEntryOnServer(
          tournamentId: tId,
          userId: uid,
          teamIds: allMyTeamIdSet,
          isSinglePlayerSlot: isSinglePlayerRegMode,
        );
      }
      if ((serverRegistered || hasApprovedEntryPayment) &&
          uid.isNotEmpty &&
          tId.isNotEmpty) {
        TournamentDetailScreen.recordOptimisticRegistration(
          tournamentId: tId,
          userId: uid,
          teamId: _myTeamId,
          isSinglePlayerSlot: isSinglePlayerRegMode,
        );
      }
      _isUserRegistered = loadedRegistrationsOk
          ? (serverRegistered || hasOptimisticReg || hasApprovedEntryPayment)
          : (_isUserRegistered || hasOptimisticReg || hasApprovedEntryPayment);
      _isResolvingRegistration = false;

      // Also sync win proof submission from reward_claims ('tourn_proof_<tId>') if tournament row didn't have proof_url yet
      if (_tournament != null && tId.isNotEmpty) {
        final curTProofUrl = _extractProofImageUrl(_tournament);
        final curTProofStatus = (_tournament!['proof_status'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        if (curTProofUrl.isEmpty &&
            curTProofStatus != 'rejected' &&
            curTProofStatus != 'declined') {
          final proofFromClaims = await _fetchWinProofFromRewardClaims(tId);
          if (proofFromClaims != null &&
              _extractProofImageUrl(proofFromClaims).isNotEmpty) {
            _tournament!.addAll(proofFromClaims);
            _tournament!['is_proof_submitted'] = true;
          }
        }
        final String resolvedProofUrl = _extractProofImageUrl(_tournament);
        final bool detectedProof = (resolvedProofUrl.isNotEmpty &&
                curTProofStatus != 'rejected' &&
                curTProofStatus != 'declined') ||
            _registrations.any((r) {
              final rStatus = (r['proof_status'] ?? '')
                  .toString()
                  .trim()
                  .toLowerCase();
              final rUrl = _extractProofImageUrl(r);
              return rUrl.isNotEmpty && _isActiveProofStatus(rStatus, rUrl);
            });
        _tournament!['is_proof_submitted'] = detectedProof;
        if (!detectedProof && resolvedProofUrl.isEmpty) {
          _tournament!.remove('proof_team_name');
          _tournament!.remove('proof_team_id');
        }
      }

      // Check Entry Lock (2–3 minutes before custom room start) & Minimum 2 Teams Rule
      if (_tournament != null && tId.isNotEmpty) {
        final rawStatusPre = (_tournament?['status'] ?? 'upcoming')
            .toString()
            .trim()
            .toLowerCase();
        final matchTimeUtc = _parseMatchTimeUtc(_tournament?['match_time']);
        final bool isEntryWindowClosed = _isWithinEntryLock(matchTimeUtc);
        final int dbJoinedCount = int.tryParse((_tournament?['current_teams'] ??
                    _tournament?['joined_teams_count'] ??
                    0)
                .toString()) ??
            0;
        final int joinedCount = _registrations.length > dbJoinedCount
            ? _registrations.length
            : dbJoinedCount;
        final String roomIdPre =
            (_tournament?['room_id'] ?? '').toString().trim();

        // If a tournament was mistakenly marked 'cancelled' before the 2-3m entry lock cutoff,
        // or already has >= 2 teams or an active room ID, restore it so testing/matches never stay locked.
        if (rawStatusPre == 'cancelled' &&
            ((matchTimeUtc != null && !isEntryWindowClosed) ||
                joinedCount >= 2 ||
                roomIdPre.isNotEmpty)) {
          final restoredStatus = _hasMatchStarted(matchTimeUtc, 'upcoming')
              ? 'live'
              : 'upcoming';
          _tournament!['status'] = restoredStatus;
          try {
            await SupabaseService.client
                .from('tournaments')
                .update({'status': restoredStatus})
                .eq('id', tId);
          } catch (_) {}
        } else if (rawStatusPre != 'completed' &&
            rawStatusPre != 'live' &&
            rawStatusPre != 'active' &&
            rawStatusPre != 'ongoing' &&
            rawStatusPre != 'in_progress' &&
            roomIdPre.isEmpty &&
            isEntryWindowClosed &&
            joinedCount < 2) {
          if (rawStatusPre != 'cancelled') {
            _tournament!['status'] = 'cancelled';
            try {
              await SupabaseService.client
                  .from('tournaments')
                  .update({'status': 'cancelled'})
                  .eq('id', tId);
            } catch (_) {}
          }

          final isWeeklyRewardPre =
              TeamService.isWeeklyRewardTournament(_tournament);
          final entryFeeCoins =
              TeamService.parseTournamentEntryFeeTotal(_tournament);
          final entryFeePerPlayer =
              TeamService.parseTournamentEntryFeePerPlayer(_tournament);
          if (isWeeklyRewardPre && entryFeeCoins > 0 && _registrations.isNotEmpty) {
            try {
              final prefs = await SharedPreferences.getInstance();
              final int refundEach = entryFeePerPlayer > 0
                  ? entryFeePerPlayer
                  : TeamService.weeklyRewardEntryFeePerPlayer;
              for (final r in _registrations) {
                final regTeamId = (r['team_id'] ?? '').toString().trim();
                final regUid =
                    (r['leader_id'] ?? r['user_id'] ?? '').toString().trim();
                final List<String> membersToRefund = regTeamId.isNotEmpty
                    ? await TeamService().resolveSquadMemberIds(regTeamId)
                    : (regUid.isNotEmpty ? [regUid] : const []);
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
                        'Auto-refunded $refundEach G-Coins: fewer than 2 squads joined "${_tournament?['title'] ?? 'Weekly Reward Tournament'}" before entry lock (2–3m rule).',
                    roomId: tId,
                  );
                }
              }
            } catch (e) {
              debugPrint('[TournamentDetail] Auto-refund error: $e');
            }
          }
        }
      }

      // Check winning team info ONLY when the tournament row itself is genuinely completed/approved
      final rawStatus =
          (_tournament?['status'] ?? 'upcoming').toString().trim().toLowerCase();
      final proofStatus =
          (_tournament?['proof_status'] ?? '').toString().trim().toLowerCase();
      final bool isApproved = rawStatus == 'completed' ||
          proofStatus == 'approved' ||
          proofStatus == 'accepted';

      _winnerTeamId = null;
      _winnerTeamName = null;
      _winnerTeamTag = null;
      _winnerLeaderId = null;
      _winnerMemberIds = [];

      if (isApproved) {
        final String explicitWinnerTid =
            (_tournament?['winner_team_id'] ?? '').toString().trim();
        final String explicitWinnerTName =
            (_tournament?['winner_team_name'] ?? '').toString().trim();
        final String explicitWinnerUid =
            (_tournament?['winner_user_id'] ?? '').toString().trim();

        if (explicitWinnerUid.isNotEmpty) {
          _winnerLeaderId = explicitWinnerUid;
        }

        String? winnerTeamId;
        if (explicitWinnerTid.isNotEmpty) {
          winnerTeamId = explicitWinnerTid;
        } else if (explicitWinnerTName.isEmpty) {
          winnerTeamId = (_tournament?['proof_team_id'] ??
                  _tournament?['submitted_team_id'])
              ?.toString()
              .trim();
        }

        if (explicitWinnerTName.isNotEmpty) {
          _winnerTeamName = explicitWinnerTName;
        } else if (_tournament?['proof_team_name'] != null &&
            _tournament!['proof_team_name'].toString().trim().isNotEmpty) {
          _winnerTeamName = _tournament!['proof_team_name'].toString().trim();
        }

        if ((winnerTeamId == null || winnerTeamId.isEmpty) &&
            _winnerTeamName != null &&
            _winnerTeamName!.isNotEmpty) {
          // Check registrations first for a matching team name
          for (final r in _registrations) {
            final tMap = r['teams'] as Map?;
            final rName =
                (tMap?['name'] ?? r['team_name'] ?? '').toString().trim();
            if (rName.isNotEmpty &&
                rName.toLowerCase() == _winnerTeamName!.toLowerCase()) {
              winnerTeamId =
                  (r['team_id'] ?? tMap?['id'] ?? '').toString().trim();
              _winnerTeamTag = tMap?['tag']?.toString() ?? _winnerTeamTag;
              _winnerLeaderId =
                  (tMap?['leader_id'] ?? r['leader_id'] ?? '').toString().trim();
              break;
            }
          }
          if (winnerTeamId == null || winnerTeamId.isEmpty) {
            try {
              final foundTeam = await SupabaseService.client
                  .from('teams')
                  .select('id, name, tag, leader_id')
                  .ilike('name', _winnerTeamName!)
                  .limit(1)
                  .maybeSingle();
              if (foundTeam != null) {
                winnerTeamId = foundTeam['id']?.toString();
                _winnerTeamName =
                    foundTeam['name']?.toString() ?? _winnerTeamName;
                _winnerTeamTag = foundTeam['tag']?.toString();
                _winnerLeaderId = foundTeam['leader_id']?.toString();
              }
            } catch (_) {}
          }
        }

        _winnerTeamId =
            (winnerTeamId != null && winnerTeamId.isNotEmpty) ? winnerTeamId : null;

        if (winnerTeamId != null && winnerTeamId.isNotEmpty) {
          try {
            final tUuid = SupabaseService.toUuid(winnerTeamId);
            final tRes = await SupabaseService.client
                .from('teams')
                .select('name, tag, leader_id')
                .or('id.eq.$tUuid,id.eq.$winnerTeamId')
                .limit(1)
                .maybeSingle();

            if (tRes != null) {
              _winnerTeamName = tRes['name']?.toString() ?? _winnerTeamName;
              _winnerTeamTag = tRes['tag']?.toString() ?? _winnerTeamTag;
              _winnerLeaderId =
                  tRes['leader_id']?.toString() ?? _winnerLeaderId;
            }

            final memberRows = await SupabaseService.client
                .from('team_members')
                .select('user_id')
                .or('team_id.eq.$tUuid,team_id.eq.$winnerTeamId');

            if (_winnerLeaderId != null && _winnerLeaderId!.isNotEmpty) {
              _winnerMemberIds.add(_winnerLeaderId!);
            }
            for (final m in memberRows) {
              final uid = (m['user_id'] ?? '').toString().trim();
              if (uid.isNotEmpty && !_winnerMemberIds.contains(uid)) {
                _winnerMemberIds.add(uid);
              }
            }

            final cachedWinTeam = TeamService().getCachedTeam(winnerTeamId);
            if (cachedWinTeam != null) {
              if ((_winnerLeaderId == null || _winnerLeaderId!.isEmpty) &&
                  cachedWinTeam.leaderId.isNotEmpty) {
                _winnerLeaderId = cachedWinTeam.leaderId;
              }
              if (_winnerLeaderId != null &&
                  _winnerLeaderId!.isNotEmpty &&
                  !_winnerMemberIds.contains(_winnerLeaderId!)) {
                _winnerMemberIds.add(_winnerLeaderId!);
              }
              for (final mUid in cachedWinTeam.members) {
                final cleanM = mUid.trim();
                if (cleanM.isNotEmpty && !_winnerMemberIds.contains(cleanM)) {
                  _winnerMemberIds.add(cleanM);
                }
              }
            }
          } catch (e) {
            debugPrint('[TournamentDetail] Error loading winner team info: $e');
          }

          if (_winnerMemberIds.isNotEmpty &&
              tId.isNotEmpty &&
              TeamService.isWeeklyRewardTournament(_tournament)) {
            final String tournTitle = (_tournament?['title'] ??
                    _tournament?['name'] ??
                    'Weekly Reward Tournament')
                .toString()
                .trim();
            final String tournGame = (_tournament?['game_name'] ??
                    _tournament?['game'] ??
                    'Free Fire')
                .toString()
                .trim();
            unawaited(
              TeamService()
                  .ensurePersistentUnclaimedTournamentRewardRecords(
                    tournamentId: tId,
                    tournamentTitle: tournTitle,
                    teamId: SupabaseService.toUuid(winnerTeamId),
                    teamName: _winnerTeamName ?? 'Winning Team',
                    teamTag: _winnerTeamTag ?? '',
                    gameName: tournGame,
                    memberIds: _winnerMemberIds,
                    tournamentRow: _tournament,
                  )
                  .catchError((_) {}),
            );
          }

          if (res != null && rawStatus == 'completed') {
            try {
              TeamService().syncAllTeamsTournamentWins(force: true);
            } catch (_) {}
          }
        }
      }

      if (mounted) {
        setState(() {
          _isLoading = false;
          _isResolvingRegistration = false;
        });
        final String resolvedWinnerName = (_winnerTeamName ??
                _tournament?['winner_team_name']?.toString() ??
                _tournament?['proof_team_name']?.toString() ??
                '')
            .trim();
        if (isApproved &&
            resolvedWinnerName.isNotEmpty &&
            !_hasAutoShownResultDialog) {
          _hasAutoShownResultDialog = true;
          final bool isWinnerMember = _isCurrentUserInWinningTeam(true);
          final bool isLoserMember =
              !isWinnerMember && _isCurrentUserInLosingTeam(true);
          final int resolvedPrize =
              TeamService.isWeeklyRewardTournament(_tournament)
                  ? TeamService.weeklyRewardPoolPkr
                  : TeamService.parseRegularTournamentGCoinsReward(_tournament);
          final String losingName =
              _resolveLosingTeamName(resolvedWinnerName);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (isWinnerMember) {
              _showChampionsCeremonyDialog(resolvedWinnerName, resolvedPrize);
            } else if (isLoserMember) {
              _showYouLostResultDialog(losingName, resolvedWinnerName);
            }
          });
        }
      }
    } catch (e) {
      debugPrint('[TournamentDetail] Error: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isResolvingRegistration = false;
        });
      }
    }
  }

  Future<void> _registerForTournament() async {
    if (_tournament == null || _isRegistering) return;

    final tId = effectiveTournamentId.trim();
    if (tId.isEmpty) return;

    final format = TeamService.resolveTournamentFormat(_tournament);
    final bool isDuel1v1 = TeamService.isDuel1v1Format(format);
    final bool isSinglePlayerSlot =
        TeamService.isSinglePlayerSlotFormat(format);
    final isSoloMatch = isSinglePlayerSlot ||
        format.toLowerCase().contains('single');

    final maxTeams = TeamService.resolveMaxSlotsForTournament(
      _tournament,
      formatOverride: format,
    );
    final currentTeams = _registrations.isNotEmpty
        ? _registrations.length
        : (int.tryParse((_tournament?['current_teams'] ??
                        _tournament?['joined_teams_count'] ??
                        0)
                    .toString()) ??
                0);

    final matchTimeStr = _tournament?['match_time']?.toString();
    final matchTime =
        matchTimeStr != null ? DateTime.tryParse(matchTimeStr)?.toLocal() : null;
    final rawStatus =
        (_tournament?['status'] ?? 'upcoming').toString().trim().toLowerCase();
    final bool isProofSubmitted =
        TeamService.hasTournamentWinProofUploaded(_tournament) ||
            _registrations.any((r) {
              final rStatus =
                  (r['proof_status'] ?? '').toString().trim().toLowerCase();
              final rUrl = _extractProofImageUrl(r);
              return _isActiveProofStatus(rStatus, rUrl);
            });

    if (isProofSubmitted || rawStatus == 'completed') {
      if (mounted) {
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

    if (maxTeams > 0 && currentTeams >= maxTeams) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Slots Full! Registration is locked.'),
          backgroundColor: Color(0xFFFF8A00),
        ),
      );
      return;
    }

    final isWeeklyReward = TeamService.isWeeklyRewardTournament(_tournament);
    final entryFeeCoins = TeamService.parseTournamentEntryFeeTotal(_tournament);
    final entryFeePerPlayer =
        TeamService.parseTournamentEntryFeePerPlayer(_tournament);
    final bool isSoloOnlyFormat = isSinglePlayerSlot;
    final effectiveSoloMatch = isWeeklyReward ? isSoloOnlyFormat : isSoloMatch;

    if (_isWithinEntryLock(matchTime) || rawStatus == 'cancelled') {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            currentTeams < 2
                ? (entryFeeCoins > 0
                    ? 'Tournament cancelled (< 2 ${isSinglePlayerSlot ? 'players' : 'teams'} joined 2–3m before start). Entry fees auto-refunded.'
                    : 'Tournament cancelled (< 2 ${isSinglePlayerSlot ? 'players' : 'teams'} joined 2–3m before start).')
                : 'Entry Locked! Registrations close 2–3 minutes before custom room start.',
          ),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
      await _loadTournamentData();
      return;
    }

    final uid = currentUid;
    if (uid.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please log in first to register!'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final bool hasOptimisticReg =
        TournamentDetailScreen.hasOptimisticRegistration(
      tournamentId: tId,
      userId: uid,
      teamIds: <String>{
        ..._myAllTeamIds,
        if (_myTeamId != null && _myTeamId!.isNotEmpty) _myTeamId!,
      },
      isSinglePlayerSlot: effectiveSoloMatch,
    );
    final bool alreadyInServerRegs = _registrations.any((r) {
      final rLeader = (r['leader_id'] ?? r['user_id'] ?? '').toString().trim();
      final rTeam = (r['team_id'] ?? '').toString().trim();
      if (effectiveSoloMatch) {
        return _idsMatch(rLeader, uid);
      }
      return _idsMatch(rLeader, uid) ||
          (_myTeamId != null &&
              _myTeamId!.isNotEmpty &&
              _idsMatch(rTeam, _myTeamId)) ||
          _myAllTeamIds.any((id) => _idsMatch(id, rTeam));
    });
    if (_isUserRegistered || hasOptimisticReg || alreadyInServerRegs) {
      if (mounted) {
        setState(() => _isUserRegistered = true);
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

    // Paid Reward Tournament -> Manual PKR Entry Payment & Admin Verification flow
    // (Does NOT register the user or increment tournament slots until Admin accepts)
    final Set<String> allMyTeamIdsForPay = <String>{
      ..._myAllTeamIds,
      if (_myTeamId != null && _myTeamId!.isNotEmpty) _myTeamId!,
    };
    if (TournamentEntryPaymentService.instance.isPendingVerification(
      tournamentId: tId,
      userId: uid,
      teamIds: allMyTeamIdsForPay,
      isSinglePlayerSlot: effectiveSoloMatch,
    )) {
      if (mounted && _tournament != null) {
        final existingReq =
            TournamentEntryPaymentService.instance.getRequestForTournament(
          tournamentId: tId,
          userId: uid,
          teamIds: allMyTeamIdsForPay,
          isSinglePlayerSlot: effectiveSoloMatch,
        );
        await TournamentEntryPaymentSheet.showPendingStatusDialog(
          context,
          tournament: _tournament!,
          request: existingReq,
        );
      }
      return;
    }

    if (TournamentEntryPaymentService.requiresEntryFeePaymentFlow(
          _tournament,
        ) &&
        _tournament != null) {
      String payTeamId = '';
      String payTeamName = '';
      if (!effectiveSoloMatch) {
        try {
          final matchedTeam = await TeamService().resolveUserTeamForTournament(
            userId: uid,
            tournament: _tournament!,
            preferredTeamId: _myTeamId,
          );
          if (matchedTeam != null && matchedTeam.id.trim().isNotEmpty) {
            _myTeamId = matchedTeam.id.trim();
            _myTeamName = matchedTeam.name;
          }
        } catch (_) {}
        if (_myTeamId == null || _myTeamId!.isEmpty) {
          await _resolveMyTeam();
        }
        if (_myTeamId == null || _myTeamId!.isEmpty) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Colors.white),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'You need an active Squad/Team to join! Create or join a team in the "Teams" tab first.',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                backgroundColor: Color(0xFFFF8A00),
                duration: Duration(seconds: 5),
              ),
            );
          }
          return;
        }
        payTeamId = _myTeamId!.trim();
        payTeamName = (_myTeamName ?? '').trim();
      }

      if (!mounted) return;
      final existingReq =
          TournamentEntryPaymentService.instance.getRequestForTournament(
        tournamentId: tId,
        userId: uid,
        teamIds: <String>{
          ...allMyTeamIdsForPay,
          if (payTeamId.isNotEmpty) payTeamId,
        },
        isSinglePlayerSlot: effectiveSoloMatch,
      );
      final int feePkr =
          TournamentEntryPaymentService.resolveRequiredEntryFeePkr(_tournament);
      final String userName =
          (GamerAuthService().currentGamer?.username ??
                  GamerAuthService().currentUser?.userMetadata?['full_name'] ??
                  GamerAuthService().currentUser?.userMetadata?['username'] ??
                  SupabaseService.client.auth.currentUser
                      ?.userMetadata?['full_name'] ??
                  'Player')
              .toString()
              .trim();

      final submitted = await TournamentEntryPaymentSheet.show(
        context,
        tournament: _tournament!,
        userId: uid,
        userName: userName.isNotEmpty ? userName : 'Player',
        teamId: payTeamId,
        teamName: payTeamName,
        amountPkr: feePkr,
        previousRejectedRequest:
            (existingReq != null && existingReq.isRejected)
                ? existingReq
                : null,
      );
      if (submitted != null && mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              '⏳ Payment proof submitted! Status: Pending Verification.',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            backgroundColor: Color(0xFFD97706),
            duration: Duration(seconds: 4),
          ),
        );
      }
      return;
    }

    final int requiredAdsToJoin =
        TournamentAdGateService.resolveRequiredAdsToJoin(_tournament);
    if (!isWeeklyReward && requiredAdsToJoin > 0) {
      final adProgress = await TournamentAdGateService.fetchUserProgress(
        tournamentId: tId,
        requiredAds: requiredAdsToJoin,
        forceRefresh: true,
      );
      if (!adProgress.isUnlocked) {
        if (!mounted) return;
        final bool unlockedAndConfirmed = await TournamentAdGateJoinSheet.show(
          context: context,
          tournamentId: tId,
          tournamentTitle:
              (_tournament?['title'] ?? _tournament?['name'] ?? 'Tournament')
                  .toString(),
          requiredAds: requiredAdsToJoin,
          isSoloMatch: effectiveSoloMatch,
        );
        if (!unlockedAndConfirmed || !mounted) return;
        final verifiedProgress = await TournamentAdGateService.fetchUserProgress(
          tournamentId: tId,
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

    setState(() => _isRegistering = true);
    List<String> deductedMemberIds = const [];
    Map<String, int> deductedAmounts = const {};

    try {
      // Live Supabase pre-flight guard before coin deduction or registration insert
      final bool liveProofSubmitted =
          await TeamService.hasAnyProofSubmittedForTournament(
        tId,
        tournament: _tournament,
      );
      if (liveProofSubmitted) {
        if (mounted) {
          setState(() {
            _tournament?['is_proof_submitted'] = true;
            _isRegistering = false;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Match completed — proof submitted. New team registrations are closed.',
              ),
              backgroundColor: Color(0xFFFF8A00),
            ),
          );
          await _loadTournamentData();
        }
        return;
      }
      if (!effectiveSoloMatch) {
        try {
          if (_tournament != null) {
            final matchedTeam = await TeamService().resolveUserTeamForTournament(
              userId: uid,
              tournament: _tournament!,
              preferredTeamId: _myTeamId,
            );
            if (matchedTeam != null && matchedTeam.id.trim().isNotEmpty) {
              _myTeamId = matchedTeam.id.trim();
              _myTeamName = matchedTeam.name;
            }
          }
        } catch (_) {}
        if (_myTeamId == null || _myTeamId!.isEmpty) {
          await _resolveMyTeam();
        }
        if (_myTeamId == null || _myTeamId!.isEmpty) {
          if (mounted) {
            setState(() => _isRegistering = false);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Colors.white),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'You need an active Squad/Team to join! Create or join a team in the "Teams" tab first.',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                backgroundColor: Color(0xFFFF8A00),
                duration: Duration(seconds: 5),
              ),
            );
          }
          return;
        }
      }

      if (isWeeklyReward && entryFeeCoins > 0) {
        final deductRes =
            await TeamService().validateAndDeductTournamentEntryFees(
          tournament: _tournament!,
          teamId: effectiveSoloMatch ? '' : (_myTeamId ?? ''),
          actingUserId: uid,
        );
        if (deductRes['ok'] != true) {
          if (mounted) {
            setState(() => _isRegistering = false);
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
                    Icon(Icons.monetization_on_rounded,
                        color: Color(0xFFFF4655)),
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

      final nextSlot = currentTeams + 1;
      bool alreadyRegisteredSquad = false;
      if (effectiveSoloMatch) {
        await SupabaseService.client.from('tournament_registrations').insert({
          'tournament_id': tId,
          'leader_id': uid,
          'slot_number': nextSlot,
        });
      } else {
        final squadRes = await TeamService().registerSquadForTournament(
          tournament: _tournament ?? <String, dynamic>{'id': tId},
          actingUserId: uid,
          teamId: (_myTeamId ?? '').trim(),
          nextSlotNumber: nextSlot,
        );
        alreadyRegisteredSquad = squadRes['already_registered'] == true;
        final resolvedTeamId = (squadRes['team_id'] ?? '').toString().trim();
        if (resolvedTeamId.isNotEmpty) {
          _myTeamId = resolvedTeamId;
        }
      }

      if (!alreadyRegisteredSquad) {
        try {
          await SupabaseService.client
              .rpc('increment_tournament_teams', params: {'t_id': tId});
        } catch (_) {
          try {
            await SupabaseService.client.from('tournaments').update({
              'current_teams': nextSlot,
              'joined_teams_count': nextSlot,
            }).eq('id', tId);
          } catch (_) {}
        }
      }

      // Defensive guard so registration never prematurely marks an upcoming tournament completed
      try {
        if (rawStatus != 'completed') {
          final fresh = await SupabaseService.client
              .from('tournaments')
              .select('status, winner_team_id, proof_url')
              .eq('id', tId)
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
              await SupabaseService.client.from('tournaments').update({
                'status': rawStatus.isNotEmpty ? rawStatus : 'upcoming',
              }).eq('id', tId);
            }
          }
        }
      } catch (_) {}

      final String resolvedTeamIdForCache = (_myTeamId ?? '').trim();
      if (resolvedTeamIdForCache.isNotEmpty &&
          !_myAllTeamIds.any((id) => _idsMatch(id, resolvedTeamIdForCache))) {
        _myAllTeamIds.add(resolvedTeamIdForCache);
      }
      TournamentDetailScreen.recordOptimisticRegistration(
        tournamentId: tId,
        userId: uid,
        teamId: effectiveSoloMatch ? null : resolvedTeamIdForCache,
        isSinglePlayerSlot: effectiveSoloMatch,
      );

      if (!mounted) return;
      setState(() {
        _isUserRegistered = true;
        _isRegistering = false;
        if (!alreadyRegisteredSquad && _tournament != null) {
          _tournament!['current_teams'] = nextSlot;
          _tournament!['joined_teams_count'] = nextSlot;
        }
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isWeeklyReward
                ? (isDuel1v1
                    ? '1vs1 Duel Registered for Reward Tournament!${entryFeePerPlayer > 0 ? ' (Entry: PKR ${TeamService.formatCoinCount(entryFeePerPlayer)})' : ''} 🎉'
                    : (effectiveSoloMatch
                        ? 'Solo Registered for Reward Tournament!${entryFeePerPlayer > 0 ? ' (Entry: PKR ${TeamService.formatCoinCount(entryFeePerPlayer)})' : ''} 🎉'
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

      await _loadTournamentData();
    } catch (e) {
      debugPrint('[TournamentDetail] Registration error: $e');
      if ((deductedAmounts.isNotEmpty || deductedMemberIds.isNotEmpty) &&
          _tournament != null) {
        await TeamService().refundTournamentEntryFees(
          tournament: _tournament!,
          memberIds: deductedMemberIds,
          deductedAmounts: deductedAmounts,
          teamId: effectiveSoloMatch ? null : _myTeamId,
          reason: 'Auto-refund: registration failed',
        );
      }
      final errLower = e.toString().toLowerCase();
      final bool isDuplicateRegError = errLower.contains('23505') ||
          errLower.contains('duplicate key') ||
          errLower.contains('already registered');
      if (isDuplicateRegError) {
        TournamentDetailScreen.recordOptimisticRegistration(
          tournamentId: tId,
          userId: uid,
          teamId: effectiveSoloMatch ? null : _myTeamId,
          isSinglePlayerSlot: effectiveSoloMatch,
        );
        if (!mounted) return;
        setState(() {
          _isUserRegistered = true;
          _isRegistering = false;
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
        return;
      }
      if (!mounted) return;
      setState(() => _isRegistering = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            (deductedAmounts.isNotEmpty || deductedMemberIds.isNotEmpty)
                ? (effectiveSoloMatch
                    ? 'Registration failed and entry fee was auto-refunded to Personal Wallet: $e'
                    : 'Registration failed and ${TeamService.formatCoinCount(entryFeeCoins)} G-Coins were auto-refunded to Team Wallet: $e')
                : 'Registration Error: $e',
          ),
          backgroundColor: const Color(0xFFFF4655),
        ),
      );
    }
  }

  void _showChampionsCeremonyDialog(String teamName, int prize) {
    if (!_isCurrentUserInWinningTeam(true)) {
      if (_isCurrentUserInLosingTeam(true)) {
        _showYouLostResultDialog(_resolveLosingTeamName(teamName), teamName);
      }
      return;
    }
    final bool isDark = ThemeService.isDarkMode;
    final String cleanTeamName =
        teamName.trim().isNotEmpty ? teamName.trim() : 'Champions';

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: const Color(0xFFFFD700).withOpacity(isDark ? 0.75 : 0.9),
            width: 1.6,
          ),
        ),
        contentPadding: const EdgeInsets.fromLTRB(24, 24, 24, 22),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: const Color(0xFFFFD700).withOpacity(0.14),
                shape: BoxShape.circle,
                border: Border.all(
                  color: const Color(0xFFFFD700),
                  width: 2,
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFFFFD700).withOpacity(0.22),
                    blurRadius: 16,
                    spreadRadius: 1,
                  ),
                ],
              ),
              child: const Text('👑', style: TextStyle(fontSize: 46)),
            ),
            const SizedBox(height: 16),
            Text(
              'CHAMPIONS CEREMONY',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: isDark
                    ? const Color(0xFFFFD700)
                    : const Color(0xFFB45309),
                fontWeight: FontWeight.w900,
                fontSize: 13,
                letterSpacing: 1.4,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Congratulations!',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontWeight: FontWeight.w900,
                fontSize: 21,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: const Color(0xFFFFD700)
                    .withOpacity(isDark ? 0.12 : 0.14),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: const Color(0xFFFFD700).withOpacity(0.45),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text('🏆', style: TextStyle(fontSize: 18)),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      cleanTeamName,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 18,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 44,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFFD700),
                  foregroundColor: Colors.black,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: () => Navigator.pop(ctx),
                child: const Text(
                  'Close',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showYouLostResultDialog(String losingTeamName, String winningTeamName) {
    // Non-participants must never see a "YOU LOST" popup for a tournament they did not join.
    if (!_isCurrentUserInLosingTeam(true)) return;
    final String displayLosingTeam =
        losingTeamName.trim().isNotEmpty ? losingTeamName.trim() : 'Your Team';
    final String displayWinningTeam = winningTeamName.trim().isNotEmpty
        ? winningTeamName.trim()
        : 'Winning Team';

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: Color(0xFFFF4655), width: 1.5),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xFFFF4655).withOpacity(0.15),
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFFFF4655), width: 2),
              ),
              child: const Text('💔', style: TextStyle(fontSize: 44)),
            ),
            const SizedBox(height: 16),
            const Text(
              'YOU LOST',
              style: TextStyle(
                color: Color(0xFFFF4655),
                fontWeight: FontWeight.w900,
                fontSize: 19,
                letterSpacing: 1.4,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Team: $displayLosingTeam',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontWeight: FontWeight.w900,
                fontSize: 16,
              ),
            ),
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFFF4655).withOpacity(0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFFFF4655).withOpacity(0.45),
                ),
              ),
              child: Column(
                children: [
                  Text(
                    '$displayLosingTeam did not win this tournament match.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFFFF4655),
                      fontWeight: FontWeight.w800,
                      fontSize: 12.5,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Match Winner: $displayWinningTeam 🏆',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Better luck next time! Keep practicing with $displayLosingTeam and join the next tournament to fight for the championship.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 12,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFF4655),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 24, vertical: 11),
                ),
                onPressed: () => Navigator.pop(ctx),
                child: const Text(
                  'Close',
                  style: TextStyle(fontWeight: FontWeight.w900),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _resolveLosingTeamName(String winnerDisplay) {
    final String winLower = winnerDisplay.trim().toLowerCase();
    for (final regName in _registeredTeamNames) {
      final clean = regName.trim();
      if (clean.isNotEmpty && clean.toLowerCase() != winLower) {
        return clean;
      }
    }
    final String myName = (_myTeamName ?? '').trim();
    if (myName.isNotEmpty && myName.toLowerCase() != winLower) {
      return myName;
    }

    final String uid = currentUid.trim();
    final String myTid = (_myTeamId ?? '').trim();
    for (final r in _registrations) {
      final String rLeader =
          (r['leader_id'] ?? r['user_id'] ?? '').toString().trim();
      final String rTid = (r['team_id'] ?? '').toString().trim();
      final Map? tMap = r['teams'] as Map?;
      final String rName =
          (tMap?['name'] ?? r['team_name'] ?? '').toString().trim();
      final bool isMine = (uid.isNotEmpty && _idsMatch(rLeader, uid)) ||
          (myTid.isNotEmpty && _idsMatch(rTid, myTid)) ||
          _myAllTeamIds.any((id) => _idsMatch(id, rTid));
      if (isMine && rName.isNotEmpty && rName.toLowerCase() != winLower) {
        return rName;
      }
    }

    if (myTid.isNotEmpty) {
      final cachedTeam = TeamService().getCachedTeam(myTid);
      if (cachedTeam != null &&
          cachedTeam.name.trim().isNotEmpty &&
          cachedTeam.name.trim().toLowerCase() != winLower) {
        return cachedTeam.name.trim();
      }
    }

    final String gamerName =
        (GamerAuthService().currentGamer?.username ?? '').trim();
    if (gamerName.isNotEmpty) {
      return '$gamerName\'s Team';
    }
    return 'Your Team';
  }

  /// Verifies whether the current user (or a team they actually belong to)
  /// joined/registered for THIS specific tournament.
  bool _isCurrentUserParticipant() {
    final String uid = currentUid.trim();
    if (uid.isEmpty) return false;
    if (_isUserRegistered ||
        _registeredTeamIds.isNotEmpty ||
        _registeredTeamNames.isNotEmpty) {
      return true;
    }

    final String myTid = (_myTeamId ?? '').trim();
    for (final r in _registrations) {
      final String rLeader =
          (r['leader_id'] ?? r['user_id'] ?? '').toString().trim();
      final String rTeamId = (r['team_id'] ?? '').toString().trim();
      final Map? tMap = r['teams'] as Map?;
      final String rTeamLeader = (tMap?['leader_id'] ?? '').toString().trim();

      if (_idsMatch(rLeader, uid) || _idsMatch(rTeamLeader, uid)) {
        return true;
      }
      if (myTid.isNotEmpty && _idsMatch(rTeamId, myTid)) {
        return true;
      }
      if (rTeamId.isNotEmpty &&
          _myAllTeamIds.any((id) => _idsMatch(id, rTeamId))) {
        return true;
      }
      if (rTeamId.isNotEmpty) {
        final cachedTeam = TeamService().getCachedTeam(rTeamId);
        if (cachedTeam != null &&
            (_idsMatch(cachedTeam.leaderId, uid) ||
                cachedTeam.members.any((m) => _idsMatch(m, uid)))) {
          return true;
        }
      }
    }
    return false;
  }

  bool _isCurrentUserInLosingTeam(bool isTournamentCompleted) {
    if (!isTournamentCompleted) return false;
    if (_isCurrentUserInWinningTeam(isTournamentCompleted)) return false;
    // Strictly require actual participation in THIS tournament; belonging to
    // some unrelated team in the app must NEVER mark the user as defeated here.
    return _isCurrentUserParticipant();
  }

  bool _isActiveProofStatus(String status, String url) {
    final s = status.trim().toLowerCase();
    final u = url.trim();
    if (s == 'rejected' || s == 'declined') return false;
    return u.isNotEmpty;
  }

  bool _idsMatch(String? a, String? b) {
    final cleanA = (a ?? '').trim();
    final cleanB = (b ?? '').trim();
    if (cleanA.isEmpty || cleanB.isEmpty) return false;
    if (cleanA.toLowerCase() == cleanB.toLowerCase()) return true;
    return SupabaseService.toUuid(cleanA).toLowerCase() ==
        SupabaseService.toUuid(cleanB).toLowerCase();
  }

  bool _doesProofBelongToMyTeam(Map<String, dynamic>? tournamentData) {
    if (tournamentData == null) return false;
    final myTid = (_myTeamId ?? '').trim();
    final myTName = (_myTeamName ?? '').trim().toLowerCase();
    final rawStatus =
        (tournamentData['status'] ?? '').toString().trim().toLowerCase();
    final rawProofStatus =
        (tournamentData['proof_status'] ?? '').toString().trim().toLowerCase();
    final bool isCompletedOrApproved = rawStatus == 'completed' ||
        rawProofStatus == 'approved' ||
        rawProofStatus == 'accepted';

    final proofTid = (isCompletedOrApproved
            ? (tournamentData['winner_team_id'] ??
                tournamentData['proof_team_id'] ??
                tournamentData['submitted_team_id'])
            : (tournamentData['proof_team_id'] ??
                tournamentData['submitted_team_id'] ??
                tournamentData['winner_team_id']))
        ?.toString()
        .trim() ??
        '';
    final proofTName = (isCompletedOrApproved
            ? (tournamentData['winner_team_name'] ??
                tournamentData['proof_team_name'])
            : (tournamentData['proof_team_name'] ??
                tournamentData['winner_team_name']))
        ?.toString()
        .trim()
        .toLowerCase() ??
        '';

    if (myTid.isNotEmpty && proofTid.isNotEmpty) {
      return _idsMatch(myTid, proofTid);
    }
    if (myTName.isNotEmpty && proofTName.isNotEmpty) {
      return myTName == proofTName;
    }
    if (currentUid.isNotEmpty &&
        _winnerMemberIds.any((m) => _idsMatch(m, currentUid))) {
      return true;
    }
    return false;
  }

  bool _isCurrentUserInWinningTeam(bool isTournamentCompleted) {
    if (!isTournamentCompleted) return false;
    final uid = currentUid.trim();
    if (uid.isEmpty) return false;

    final String explicitWinTid =
        (_winnerTeamId ?? _tournament?['winner_team_id'] ?? '')
            .toString()
            .trim();
    final String explicitWinTName =
        (_winnerTeamName ?? _tournament?['winner_team_name'] ?? '')
            .toString()
            .trim()
            .toLowerCase();

    final String winTid = explicitWinTid.isNotEmpty
        ? explicitWinTid
        : (explicitWinTName.isEmpty
            ? (_tournament?['proof_team_id'] ??
                    _tournament?['submitted_team_id'] ??
                    '')
                .toString()
                .trim()
            : '');
    final String winTName = explicitWinTName.isNotEmpty
        ? explicitWinTName
        : (_tournament?['proof_team_name'] ?? '')
            .toString()
            .trim()
            .toLowerCase();

    if (winTid.isEmpty &&
        winTName.isEmpty &&
        (_winnerLeaderId == null || _winnerLeaderId!.trim().isEmpty) &&
        _winnerMemberIds.isEmpty) {
      return false;
    }

    final bool isSinglePlayerMode = TeamService.isSinglePlayerSlotFormat(
      TeamService.resolveTournamentFormat(_tournament),
    );

    // STRICT PARTICIPANT TEAM CHECK:
    // When this user registered a specific squad in THIS tournament (e.g., `mtk`),
    // they are a winner ONLY if one of their registered squads in THIS tournament
    // matches the declared winning squad (e.g., `2team`). Otherwise they LOST.
    if (!isSinglePlayerMode &&
        (_registeredTeamIds.isNotEmpty || _registeredTeamNames.isNotEmpty)) {
      final bool matchedRegById = winTid.isNotEmpty &&
          _registeredTeamIds.any((tid) => _idsMatch(tid, winTid));
      final bool matchedRegByName = winTName.isNotEmpty &&
          _registeredTeamNames
              .any((name) => name.trim().toLowerCase() == winTName);
      if (matchedRegById || matchedRegByName) {
        return true;
      }
      return false;
    }

    // 1. Direct check against resolved winning team leader or active members list
    if (_winnerLeaderId != null && _idsMatch(_winnerLeaderId, uid)) {
      return true;
    }
    if (_winnerMemberIds.any((m) => _idsMatch(m, uid))) {
      return true;
    }

    // 2. Check cached winning team roster in TeamService
    if (winTid.isNotEmpty) {
      final cachedWinTeam = TeamService().getCachedTeam(winTid);
      if (cachedWinTeam != null) {
        if (_idsMatch(cachedWinTeam.leaderId, uid) ||
            cachedWinTeam.members.any((m) => _idsMatch(m, uid))) {
          return true;
        }
      }
      if (_myAllTeamIds.any((id) => _idsMatch(id, winTid))) {
        return true;
      }
    }

    // 3. Check if the user's active team matches the winning team (and reject if the user belongs to a different losing team)
    final String myTid = (_myTeamId ?? '').trim();
    final String myTName = (_myTeamName ?? '').trim().toLowerCase();

    if (winTid.isNotEmpty && myTid.isNotEmpty) {
      return _idsMatch(myTid, winTid);
    }
    if (winTName.isNotEmpty && myTName.isNotEmpty) {
      return myTName == winTName;
    }

    // 4. Fallback only when team membership rows were not yet loaded: check registrations for the winning team
    for (final r in _registrations) {
      final rLeader = (r['leader_id'] ?? r['user_id'] ?? '').toString().trim();
      if (!_idsMatch(rLeader, uid)) continue;
      final rTid = (r['team_id'] ?? '').toString().trim();
      final rTName = ((r['teams'] as Map?)?['name'] ?? r['team_name'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      if (winTid.isNotEmpty && rTid.isNotEmpty && _idsMatch(rTid, winTid)) {
        return true;
      }
      if (winTid.isEmpty &&
          winTName.isNotEmpty &&
          rTName.isNotEmpty &&
          rTName == winTName) {
        return true;
      }
    }

    return false;
  }

  Future<Map<String, dynamic>?> _fetchExistingProofState({
    required String tournamentId,
    required String teamId,
  }) async {
    if (tournamentId.isEmpty) return null;

    // 1. Check the tournaments row for tournament_id first
    try {
      final latestTournament = await SupabaseService.client
          .from('tournaments')
          .select()
          .eq('id', tournamentId)
          .maybeSingle();
      if (latestTournament != null) {
        final tProofUrl = _extractProofImageUrl(latestTournament);
        final tProofStatus = (latestTournament['proof_status'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        final tStatus =
            (latestTournament['status'] ?? '').toString().trim().toLowerCase();

        // If admin rejected the previous proof, explicitly allow a new upload
        if (tProofStatus == 'rejected' || tProofStatus == 'declined') {
          return null;
        }

        final bool isCompletedOrActiveProof = tStatus == 'completed' ||
            tProofStatus == 'approved' ||
            tProofStatus == 'accepted' ||
            tProofStatus == 'delivered' ||
            _isActiveProofStatus(tProofStatus, tProofUrl);
        if (isCompletedOrActiveProof) {
          final map = Map<String, dynamic>.from(latestTournament);
          if (tProofUrl.isNotEmpty) {
            map['proof_url'] = tProofUrl;
          }
          return map;
        }
      }
    } catch (_) {}

    // 2. Check tournament_registrations across the tournament_id
    try {
      final regRows = await SupabaseService.client
          .from('tournament_registrations')
          .select()
          .eq('tournament_id', tournamentId)
          .limit(50);
      for (final r in regRows) {
        final regRow = Map<String, dynamic>.from(r);
        final regProofUrl = _extractProofImageUrl(regRow);
        final regProofStatus =
            (regRow['proof_status'] ?? '').toString().trim().toLowerCase();
        if (regProofStatus == 'rejected' || regProofStatus == 'declined') {
          continue;
        }
        if (regProofUrl.isNotEmpty &&
            _isActiveProofStatus(regProofStatus, regProofUrl)) {
          final regTid = (regRow['team_id'] ?? '').toString().trim();
          final regTeamName = (regRow['team_name'] ?? '').toString().trim();
          return {
            'proof_url': regProofUrl,
            'proof_status':
                regProofStatus.isEmpty ? 'under_review' : regProofStatus,
            if (regTid.isNotEmpty) 'proof_team_id': regTid,
            if (regTeamName.isNotEmpty) 'proof_team_name': regTeamName,
          };
        }
      }
    } catch (_) {}

    // 3. Check reward_claims for 'tourn_proof_<tournamentId>' backup record
    final proofFromClaims = await _fetchWinProofFromRewardClaims(tournamentId);
    if (proofFromClaims != null) {
      return proofFromClaims;
    }

    return null;
  }

  String _extractProofImageUrl(Map<String, dynamic>? row) {
    return SupabaseService.extractProofImageUrlFromRow(row);
  }

  Future<Map<String, dynamic>?> _fetchWinProofFromRewardClaims(
    String tournamentId,
  ) async {
    final cleanTid = tournamentId.trim();
    if (cleanTid.isEmpty) return null;
    final targetWk = 'tourn_proof_$cleanTid'.toLowerCase();
    final List<Map<String, dynamic>> rows = [];
    try {
      final dbRows = await SupabaseService.client
          .from('reward_claims')
          .select()
          .eq('week_key', 'tourn_proof_$cleanTid')
          .order('created_at', ascending: false)
          .limit(5);
      for (final r in dbRows) {
        rows.add(Map<String, dynamic>.from(r));
      }
    } catch (_) {}
    for (final c in SupabaseService.cachedRewardClaims) {
      final wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
      if (wk == targetWk) {
        rows.add(Map<String, dynamic>.from(c));
      }
    }
    for (final r in rows) {
      final st = (r['status'] ?? '').toString().trim().toLowerCase();
      if (st == 'rejected' || st == 'declined' || st == 'deleted') {
        return null;
      }
      final imgUrl = _extractProofImageUrl(r);
      if (imgUrl.isEmpty) continue;
      final bool isApproved =
          st == 'delivered' || st == 'approved' || st == 'accepted' || st == 'completed';
      return {
        'proof_url': imgUrl,
        'proof_status': isApproved ? 'approved' : 'under_review',
        'is_proof_submitted': true,
        if ((r['team_id'] ?? '').toString().trim().isNotEmpty)
          'proof_team_id': r['team_id'].toString().trim(),
        if ((r['team_name'] ?? '').toString().trim().isNotEmpty)
          'proof_team_name': r['team_name'].toString().trim(),
      };
    }
    return null;
  }

  void _openProofImagePreview(String imageUrl, String teamLabel) {
    final cleanUrl = imageUrl.trim();
    if (cleanUrl.isEmpty) return;

    showDialog(
      context: context,
      barrierColor: Colors.black.withOpacity(0.92),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: EdgeInsets.zero,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.5,
                child: Center(
                  child: CachedNetworkImage(
                    imageUrl: cleanUrl,
                    fit: BoxFit.contain,
                    placeholder: (_, __) => const Center(
                      child: CircularProgressIndicator(
                        color: Color(0xFF00FF88),
                      ),
                    ),
                    errorWidget: (_, __, ___) => const Icon(
                      Icons.broken_image_outlined,
                      color: Colors.white54,
                      size: 56,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: MediaQuery.of(ctx).padding.top + 12,
              left: 16,
              right: 120,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.65),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white24),
                ),
                child: Text(
                  teamLabel.isNotEmpty
                      ? 'Win Proof • $teamLabel'
                      : 'Winning Match Proof',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            Positioned(
              top: MediaQuery.of(ctx).padding.top + 12,
              right: 16,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Material(
                    color: Colors.black.withOpacity(0.65),
                    shape: const CircleBorder(
                      side: BorderSide(color: Colors.white24),
                    ),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () {
                        final tTitle = (_tournament?['title'] ??
                                widget.tournament?['title'] ??
                                widget.initialData?['title'] ??
                                'Tournament')
                            .toString();
                        final tGame = (_tournament?['game'] ??
                                _tournament?['game_name'] ??
                                widget.tournament?['game'] ??
                                widget.tournament?['game_name'] ??
                                widget.initialData?['game'] ??
                                widget.selectedGameName ??
                                '')
                            .toString();
                        AppShareService.shareWinProof(
                          tournamentTitle: tTitle,
                          game: tGame,
                          teamName: teamLabel,
                          proofImageUrl: cleanUrl,
                        );
                      },
                      child: const Padding(
                        padding: EdgeInsets.all(10),
                        child: Icon(
                          Icons.share_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Material(
                    color: Colors.black.withOpacity(0.65),
                    shape: const CircleBorder(
                      side: BorderSide(color: Colors.white24),
                    ),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => Navigator.of(ctx).pop(),
                      child: const Padding(
                        padding: EdgeInsets.all(10),
                        child: Icon(
                          Icons.close_rounded,
                          color: Colors.white,
                          size: 22,
                        ),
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
  }

  Future<void> _pickAndUploadProof() async {

    final tId = effectiveTournamentId;
    String teamId = _myTeamId ?? '';
    String teamName = _myTeamName ?? 'Gamer Squad';
    if (teamId.isEmpty && currentUid.isNotEmpty) {
      await _resolveMyTeam();
      teamId = _myTeamId ?? '';
      teamName = _myTeamName ?? teamName;
    }

    if (teamId.isEmpty && _registrations.isNotEmpty && currentUid.isNotEmpty) {
      for (final r in _registrations) {
        final rLeader = (r['leader_id'] ?? r['user_id'] ?? '').toString();
        final tMap = r['teams'] as Map?;
        final rTid = (r['team_id'] ?? '').toString().trim();
        if (rTid.isEmpty) continue;
        bool belongsToCurrentUser = _idsMatch(rLeader, currentUid) ||
            (tMap != null && _idsMatch(tMap['leader_id']?.toString(), currentUid));
        if (!belongsToCurrentUser && tMap?['members'] is List) {
          belongsToCurrentUser = (tMap!['members'] as List)
              .any((m) => _idsMatch(m?.toString(), currentUid));
        }
        if (!belongsToCurrentUser) {
          final cachedT = TeamService().getCachedTeam(rTid);
          if (cachedT != null) {
            belongsToCurrentUser = _idsMatch(cachedT.leaderId, currentUid) ||
                cachedT.members.any((m) => _idsMatch(m, currentUid));
          }
        }
        if (belongsToCurrentUser) {
          teamId = rTid;
          teamName = (tMap?['name'] ?? r['team_name'] ?? teamName).toString();
          break;
        }
      }
    }

    // Check existing proof submissions for current tournament_id and team_id before opening picker
    final existingBeforePick = await _fetchExistingProofState(
      tournamentId: tId,
      teamId: teamId,
    );
    if (existingBeforePick != null) {
      if (mounted) {
        setState(() {
          if (_tournament != null) {
            _tournament!.addAll(existingBeforePick);
          }
        });
        final existingStatus = (existingBeforePick['proof_status'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        final isApprovedAlready = existingStatus == 'approved' ||
            existingStatus == 'accepted' ||
            (existingBeforePick['status'] ?? '').toString().toLowerCase() ==
                'completed';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isApprovedAlready
                  ? 'Proof Submitted by Team has already been approved!'
                  : 'Proof Submitted by Team! Another team member already uploaded the win proof (pending review).',
            ),
            backgroundColor: const Color(0xFFFF8A00),
          ),
        );
      }
      return;
    }

    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 78,
      maxWidth: 1080,
      maxHeight: 1080,
    );
    if (picked == null) return;

    setState(() => _isUploadingProof = true);

    try {
      // Re-verify right before uploading in case a teammate submitted while the gallery picker was open
      final existingAfterPick = await _fetchExistingProofState(
        tournamentId: tId,
        teamId: teamId,
      );
      if (existingAfterPick != null) {
        if (mounted) {
          setState(() {
            if (_tournament != null) {
              _tournament!.addAll(existingAfterPick);
            }
            _isUploadingProof = false;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Proof Submitted by Team! A teammate just submitted the win proof — no duplicate upload needed.',
              ),
              backgroundColor: Color(0xFFFF8A00),
            ),
          );
        }
        return;
      }

      final file = await ImageCompressionService.compressPostImage(
        File(picked.path),
      );
      final bytes = await file.readAsBytes();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      // Deterministic file name per tournament_id with upsert: true so only 1 proof image file exists per tournament
      final fileName = 'tournament_$tId.jpg';

      String? uploadedUrl;
      for (final bucketName in <String>[
        'reward-proofs',
        SupabaseService.bucketMatchProofs,
        SupabaseService.bucketPosts,
        'match_proofs',
      ]) {
        try {
          final storagePath =
              bucketName == 'reward-proofs' ? 'win_proofs/$fileName' : fileName;
          await SupabaseService.client.storage.from(bucketName).uploadBinary(
                storagePath,
                bytes,
                fileOptions: const FileOptions(
                  upsert: true,
                  contentType: 'image/jpeg',
                  cacheControl: '3600',
                ),
              );
          final candidateUrl = SupabaseService.client.storage
              .from(bucketName)
              .getPublicUrl(storagePath)
              .trim();
          if (candidateUrl.isNotEmpty) {
            uploadedUrl = candidateUrl.contains('?')
                ? '$candidateUrl&v=$timestamp'
                : '$candidateUrl?v=$timestamp';
            break;
          }
        } catch (_) {}
      }

      if (uploadedUrl == null || uploadedUrl.isEmpty) {
        uploadedUrl = await SupabaseService.uploadFile(
          file: file,
          bucket: SupabaseService.bucketMatchProofs,
          customFileName: fileName,
        );
      }

      if (uploadedUrl == null || uploadedUrl.isEmpty) {
        throw 'Image upload failed. Please try again.';
      }

      final nowIso = DateTime.now().toUtc().toIso8601String();
      try {
        await SupabaseService.client.from('tournaments').update({
          'proof_url': uploadedUrl,
          'proof_status': 'under_review',
          if (teamId.isNotEmpty) 'proof_team_id': teamId,
          'proof_team_name': teamName,
          'submitted_at': nowIso,
        }).eq('id', tId);
      } catch (_) {
        try {
          await SupabaseService.client.from('tournaments').update({
            'proof_url': uploadedUrl,
            'proof_status': 'under_review',
            if (teamId.isNotEmpty) 'proof_team_id': teamId,
            'proof_team_name': teamName,
          }).eq('id', tId);
        } catch (_) {
          try {
            await SupabaseService.client.from('tournaments').update({
              'proof_url': uploadedUrl,
              'proof_status': 'under_review',
            }).eq('id', tId);
          } catch (_) {
            try {
              await SupabaseService.client.from('tournaments').update({
                'proof_url': uploadedUrl,
              }).eq('id', tId);
            } catch (_) {}
          }
        }
      }

      // Clear any previous rejection reason best-effort
      try {
        await SupabaseService.client.from('tournaments').update({
          'rejection_reason': null,
          'proof_reject_reason': null,
        }).eq('id', tId);
      } catch (_) {}

      // Also sync proof submission on tournament_registrations for (tournament_id, team_id) best-effort
      if (teamId.isNotEmpty) {
        try {
          await SupabaseService.client
              .from('tournament_registrations')
              .update({
                'proof_url': uploadedUrl,
                'proof_status': 'under_review',
              })
              .eq('tournament_id', tId)
              .eq('team_id', teamId);
        } catch (_) {
          try {
            await SupabaseService.client
                .from('tournament_registrations')
                .update({
                  'proof_url': uploadedUrl,
                })
                .eq('tournament_id', tId)
                .eq('team_id', teamId);
          } catch (_) {}
        }
      }

      // Persist exactly ONE win proof submission row in reward_claims ('tourn_proof_<tId>')
      // so Admin Review ("Under Review Items") always receives strictly 1 review request and 1 image per tournament_id.
      try {
        final String cleanShortTid =
            tId.replaceAll(RegExp(r'[^0-9A-Za-z]'), '').toUpperCase();
        final String proofClaimCode =
            '#PRF-${cleanShortTid.length >= 8 ? cleanShortTid.substring(0, 8) : cleanShortTid.padRight(8, '0')}';
        final String resolvedTournNorm = TeamService.resolveClaimOrTournamentGame(
          _tournament,
          team: teamId.isNotEmpty ? TeamService().getCachedTeam(teamId) : null,
          userTeams: currentUid.isNotEmpty
              ? TeamService().getCachedUserTeams(currentUid)
              : null,
          fallback: (_tournament?['game'] ??
                  _tournament?['game_mode'] ??
                  _tournament?['game_name'] ??
                  _tournament?['tournament_game'] ??
                  _tournament?['title'] ??
                  'Free Fire')
              .toString(),
        );
        final String tournGame = TeamService.normalizeGameKey(
          resolvedTournNorm.isNotEmpty ? resolvedTournNorm : 'Free Fire',
        );
        final String tournTitle =
            (_tournament?['title'] ?? 'Tournament Match').toString().trim();
        final String submitterIgn =
            (GamerAuthService().currentGamer?.username ??
                    GamerAuthService().currentUser?.userMetadata?['username'] ??
                    teamName)
                .toString()
                .trim();

        // Remove any prior 'tourn_proof_<tId>' rows before saving so there is never more than 1 review row per tournament_id
        final String targetProofWkLower = 'tourn_proof_$tId'.toLowerCase();
        SupabaseService.cachedRewardClaims.removeWhere(
          (c) =>
              (c['week_key'] ?? '').toString().trim().toLowerCase() ==
              targetProofWkLower,
        );
        final String? authUid = await SupabaseService.ensureAuthenticatedUserId();
        final Map<String, dynamic> proofClaimPayload = {
          'claim_code': proofClaimCode,
          'user_id': authUid ??
              (currentUid.isNotEmpty
                  ? currentUid
                  : (teamId.isNotEmpty ? teamId : 'winner_team')),
          if (teamId.isNotEmpty) 'team_id': teamId,
          'team_name': teamName,
          'week_key': 'tourn_proof_$tId',
          'game_name': tournGame,
          'player_uid': 'WIN_PROOF',
          'player_ign': submitterIgn,
          'reward_label': tournTitle,
          'share_amount_pkr': 0,
          'status': 'unclaimed',
          'proof_image_url': uploadedUrl,
          'admin_note': 'WIN_PROOF|$uploadedUrl',
          'created_at': nowIso,
        };
        List<dynamic> savedProofRows = const [];
        if (authUid != null && authUid.isNotEmpty) {
          try {
            await SupabaseService.client
                .from('reward_claims')
                .delete()
                .eq('week_key', 'tourn_proof_$tId')
                .eq('user_id', authUid);
          } catch (_) {}

          try {
            savedProofRows = await SupabaseService.client
                .from('reward_claims')
                .update(proofClaimPayload)
                .eq('week_key', 'tourn_proof_$tId')
                .eq('user_id', authUid)
                .select();
          } catch (_) {
            try {
              final fallbackUpdate = Map<String, dynamic>.from(proofClaimPayload)
                ..remove('team_id');
              savedProofRows = await SupabaseService.client
                  .from('reward_claims')
                  .update(fallbackUpdate)
                  .eq('week_key', 'tourn_proof_$tId')
                  .eq('user_id', authUid)
                  .select();
            } catch (_) {}
          }
          if (savedProofRows.isEmpty) {
            try {
              savedProofRows = await SupabaseService.client
                  .from('reward_claims')
                  .insert(proofClaimPayload)
                  .select();
            } catch (_) {
              try {
                final fallbackInsert = Map<String, dynamic>.from(proofClaimPayload)
                  ..remove('team_id');
                savedProofRows = await SupabaseService.client
                    .from('reward_claims')
                    .insert(fallbackInsert)
                    .select();
              } catch (_) {}
            }
          }
        }
        if (savedProofRows.isNotEmpty) {
          SupabaseService.upsertCachedRewardClaim(
            Map<String, dynamic>.from(savedProofRows.first),
          );
        } else {
          SupabaseService.upsertCachedRewardClaim(proofClaimPayload);
        }
      } catch (_) {}

      final bool isRewardTournament =
          TeamService.isWeeklyRewardTournament(_tournament);

      // Update local tournament object & SupabaseService.cachedTournaments immediately
      // so User Profile & Rewards instantly reflect the uploaded Win Proof.
      final Map<String, dynamic> updatedTournSnapshot = {
        if (_tournament != null) ..._tournament!,
        'id': tId,
        'proof_url': uploadedUrl,
        'proof_status': 'under_review',
        if (teamId.isNotEmpty) 'proof_team_id': teamId,
        'proof_team_name': teamName,
        'rejection_reason': null,
        'proof_reject_reason': null,
      };
      bool updatedCachedTourn = false;
      for (int i = 0; i < SupabaseService.cachedTournaments.length; i++) {
        if ((SupabaseService.cachedTournaments[i]['id'] ?? '')
                .toString()
                .trim()
                .toLowerCase() ==
            tId.trim().toLowerCase()) {
          SupabaseService.cachedTournaments[i] = updatedTournSnapshot;
          updatedCachedTourn = true;
          break;
        }
      }
      if (!updatedCachedTourn) {
        SupabaseService.cachedTournaments.insert(0, updatedTournSnapshot);
      }

      // Keep Redeem / Claim Reward strictly locked while Win Proof is under_review.
      // Admin approval in Under Review (awardTournamentWinner) unlocks the reward claims.
      if (mounted) {
        setState(() {
          if (_tournament != null) {
            _tournament!['proof_url'] = uploadedUrl;
            _tournament!['proof_status'] = 'under_review';
            if (teamId.isNotEmpty) {
              _tournament!['proof_team_id'] = teamId;
            }
            _tournament!['proof_team_name'] = teamName;
            _tournament!['rejection_reason'] = null;
            _tournament!['proof_reject_reason'] = null;
          }
          _isUploadingProof = false;
        });

        final bool isSoloTournamentMatch =
            TeamService.isSoloTournament(_tournament);

        // Send "won" notification strictly to the winning team and "lost" notification
        // strictly to all other participating teams in this tournament.
        if (teamId.isNotEmpty) {
          final String notifTitle =
              (_tournament?['title'] ?? 'Tournament Match').toString().trim();
          final String notifGame = (_tournament?['game'] ??
                  _tournament?['game_name'] ??
                  _tournament?['tournament_game'] ??
                  'Free Fire')
              .toString()
              .trim();
          unawaited(
            TeamService()
                .notifyTournamentWinAndLoss(
                  tournamentId: tId,
                  winningTeamId: teamId,
                  winningTeamName: teamName,
                  tournamentTitle: notifTitle,
                  gameName: notifGame,
                  isApproved: false,
                  isWeeklyReward: isRewardTournament,
                  isSoloMatch: isSoloTournamentMatch,
                  knownRegistrations: _registrations,
                )
                .catchError((_) {}),
          );
        }

        // Show "Your proof has been uploaded" confirmation FIRST, then play the
        // Rewarded Video Ad while locking back navigation until the user closes
        // the completed video ad via the top 'X' button.
        await AdFreeService().showPostWinProofVideoAd(
          context,
          source: 'tournament_win_proof',
          confirmationSubtitle: isRewardTournament
              ? 'Now under admin review — Direct Payout will unlock once approved.'
              : (isSoloTournamentMatch
                  ? 'Now under admin review — Admin will verify your Solo match result.'
                  : 'Now under admin review (+25 Leaderboard Points on approval).'),
        );
      }
    } catch (e) {
      debugPrint('[TournamentDetail] Error uploading proof: $e');
      if (mounted) {
        setState(() => _isUploadingProof = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to upload proof: $e'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PostWinProofPopGuard(
      child: ValueListenableBuilder<ThemeMode>(
        valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        final isDark = ThemeService.isDarkMode;
        final bg = ThemeService.bg;
        final appBarBg = ThemeService.appBarBg;
        final cardBg = ThemeService.card;
        final cardSec = ThemeService.cardSecondary;
        final borderCol = ThemeService.border;
        final textPri = ThemeService.textPrimary;
        final textSec = ThemeService.textSecondary;
        final accentGreen =
            isDark ? const Color(0xFF00FF88) : const Color(0xFF00A855);
        final accentSky =
            isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);

        final title = (_tournament?['title'] ?? 'Tournament').toString();
        final game =
            (_tournament?['game'] ?? _tournament?['game_name'] ?? 'Free Fire')
                .toString()
                .toUpperCase();
        final mode = TeamService.resolveTournamentFormat(_tournament);
        final bool isDuel1v1 = TeamService.isDuel1v1Format(mode);
        final bool isSinglePlayerSlot =
            TeamService.isSinglePlayerSlotFormat(mode);
        final isSoloMatch =
            isSinglePlayerSlot || mode.toLowerCase().contains('single');
        final slotMeaning = _getFormatSlotMeaning(mode);
        final mapName =
            (_tournament?['map_name'] ?? _tournament?['map'] ?? 'Bermuda')
                .toString();
        final bool isWeeklyReward =
            TeamService.isWeeklyRewardTournament(_tournament);
        final int regularGCoinsReward =
            TeamService.parseRegularTournamentGCoinsReward(_tournament);
        final int prizePool = isWeeklyReward
            ? TeamService.weeklyRewardPoolPkr
            : regularGCoinsReward;
        final String prizePoolText =
            TeamService.getTournamentRewardDisplayLabel(
          _tournament,
          formatOverride: mode,
        );
        final int entryFeeCoins =
            TeamService.parseTournamentEntryFeeTotal(_tournament);
        final int entryFeePerPlayer =
            TeamService.parseTournamentEntryFeePerPlayer(_tournament);
        final String entryFeeText =
            TeamService.getTournamentEntryFeeDisplayLabel(_tournament);
        final String topRightCoinBadgeText = isWeeklyReward
            ? 'Prize & Refunds'
            : TeamService.getTournamentRewardDisplayLabel(
                _tournament,
                compact: true,
                formatOverride: mode,
              );

        final rawStatus =
            (_tournament?['status'] ?? 'upcoming').toString().toLowerCase();
        final rawProofStatus =
            (_tournament?['proof_status'] ?? '').toString().toLowerCase();
        final proofUrl = _extractProofImageUrl(_tournament);
        final bool isProofRejected =
            rawProofStatus == 'rejected' || rawProofStatus == 'declined';
        final String proofRejectionReason = (_tournament?['rejection_reason'] ??
                _tournament?['proof_reject_reason'] ??
                '')
            .toString()
            .trim();
        final bool hasProofUploaded = !isProofRejected &&
            proofUrl.isNotEmpty &&
            _isActiveProofStatus(rawProofStatus, proofUrl);
        final bool isProofFromMyTeam =
            hasProofUploaded && _doesProofBelongToMyTeam(_tournament);
        final String proofSubmittingTeamName = hasProofUploaded
            ? ((_tournament?['proof_team_name'] ?? _winnerTeamName ?? '')
                .toString()
                .trim())
            : '';

        final bool isProofApproved = (rawProofStatus == 'approved' ||
                rawProofStatus == 'accepted') &&
            (proofUrl.isNotEmpty || rawStatus == 'completed');
        final bool isCompletedWithWinner = rawStatus == 'completed';
        final bool isTournamentCompleted =
            isProofApproved || isCompletedWithWinner;
        final bool isProofSubmitted = hasProofUploaded ||
            _registrations.any((r) {
              final rStatus =
                  (r['proof_status'] ?? '').toString().trim().toLowerCase();
              final rUrl = _extractProofImageUrl(r);
              return rUrl.isNotEmpty && _isActiveProofStatus(rStatus, rUrl);
            });
        final bool isCompletedByProof =
            isTournamentCompleted || isProofSubmitted;

        final hasValidWinner = isTournamentCompleted &&
            ((_winnerTeamName != null && _winnerTeamName!.isNotEmpty) ||
                (_tournament?['winner_team_name'] != null &&
                    _tournament?['winner_team_name'].toString().isNotEmpty ==
                        true) ||
                (_tournament?['proof_team_name'] != null &&
                    _tournament?['proof_team_name'].toString().isNotEmpty ==
                        true));

        final winnerDisplay = _winnerTeamName ??
            _tournament?['winner_team_name']?.toString() ??
            _tournament?['proof_team_name']?.toString() ??
            'Champions';
        final tagDisplay =
            _winnerTeamTag != null && _winnerTeamTag!.isNotEmpty
                ? ' [$_winnerTeamTag]'
                : '';

        final roomId = (_tournament?['room_id'] ?? '').toString().trim();
        final roomPass = (_tournament?['room_password'] ??
                _tournament?['room_pass'] ??
                '')
            .toString()
            .trim();
        final matchTimeStr = _tournament?['match_time']?.toString();
        final DateTime? matchTime = LocalTimeUtils.tryParseLocal(matchTimeStr);
        final String formattedDate = matchTime != null
            ? DateFormat('dd MMM, hh:mm a').format(matchTime)
            : 'Scheduled';

        final maxTeams = TeamService.resolveMaxSlotsForTournament(
          _tournament,
          formatOverride: mode,
        );
        final dbCurrentTeams = int.tryParse((_tournament?['current_teams'] ??
                    _tournament?['joined_teams_count'] ??
                    0)
                .toString()) ??
            0;
        final currentTeams = _registrations.length > dbCurrentTeams
            ? _registrations.length
            : dbCurrentTeams;
        final maxSlotsHelperText = _getMaxSlotsHelperText(mode, maxTeams);

        final bool isSlotsFull = maxTeams > 0 && currentTeams >= maxTeams;
        final bool isEntryWindowClosed = _isWithinEntryLock(matchTime);
        final bool isRoomActiveOrPublished = roomId.isNotEmpty ||
            rawStatus == 'live' ||
            rawStatus == 'active' ||
            rawStatus == 'ongoing' ||
            rawStatus == 'in_progress';
        final bool isCancelledUnder2 = !isCompletedByProof &&
            !isRoomActiveOrPublished &&
            ((isEntryWindowClosed &&
                    (rawStatus == 'cancelled' || currentTeams < 2)) ||
                (matchTime == null && rawStatus == 'cancelled'));
        final bool isEntryLockedProceeding = !isCompletedByProof &&
            !isCancelledUnder2 &&
            (isSlotsFull || isEntryWindowClosed);
        final bool isRegistrationOpen = !isCompletedByProof &&
            !isCancelledUnder2 &&
            !isEntryLockedProceeding &&
            !isSlotsFull;

        final bool isMatchActiveOrStarted =
            !isCancelledUnder2 && _hasMatchStarted(matchTime, rawStatus);
        final bool isWinProofWindowUnlocked = !isCancelledUnder2;
        final int minsUntilWinProofUnlock = 0;
        final String formattedProofUnlockTime = 'Anytime';

        final bool canUploadWinProof = isWinProofWindowUnlocked &&
            !isTournamentCompleted &&
            !hasProofUploaded;

        // Check if current user is part of winning team or an actual losing participant
        final bool isUserInWinningTeam =
            _isCurrentUserInWinningTeam(isTournamentCompleted);
        final bool isUserInLosingTeam =
            _isCurrentUserInLosingTeam(isTournamentCompleted);
        final String losingTeamDisplay = isUserInLosingTeam
            ? _resolveLosingTeamName(winnerDisplay)
            : '';

        return Scaffold(
          backgroundColor: bg,
          appBar: AppBar(
            backgroundColor: appBarBg,
            elevation: 0,
            leading: IconButton(
              icon: Icon(
                Icons.arrow_back_ios_new_rounded,
                color: textPri,
                size: 20,
              ),
              onPressed: () => Navigator.pop(context),
            ),
            title: Text(
              title,
              style: TextStyle(
                color: textPri,
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
            actions: [
              if (!_isTournamentUnavailable && _tournament != null)
                IconButton(
                  icon: const Icon(Icons.share_rounded, size: 20),
                  color: accentGreen,
                  tooltip: 'Share Tournament',
                  onPressed: () {
                    AppShareService.shareTournament(
                      title: title,
                      game: game,
                      prize: prizePoolText,
                      fee: entryFeeText,
                      map: mapName,
                    );
                  },
                ),
            ],
          ),
          body: _isLoading
              ? Center(child: CircularProgressIndicator(color: accentGreen))
              : (_isTournamentUnavailable || _tournament == null)
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(24),
                          decoration: BoxDecoration(
                            color: cardBg,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: const Color(0xFFFF4655).withOpacity(0.45),
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color:
                                      const Color(0xFFFF4655).withOpacity(0.14),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.event_busy_rounded,
                                  color: Color(0xFFFF4655),
                                  size: 44,
                                ),
                              ),
                              const SizedBox(height: 16),
                              Text(
                                'Tournament Ended or Unavailable',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: textPri,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 17,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'This tournament has already ended or is no longer available.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: textSec,
                                  fontSize: 13,
                                  height: 1.4,
                                ),
                              ),
                              const SizedBox(height: 20),
                              SizedBox(
                                width: double.infinity,
                                height: 44,
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: accentGreen,
                                    foregroundColor: Colors.black,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  onPressed: () => Navigator.pop(context),
                                  icon: const Icon(
                                    Icons.arrow_back_rounded,
                                    size: 18,
                                  ),
                                  label: const Text(
                                    'Go Back',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w900,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : RefreshIndicator(
                      color: accentGreen,
                      onRefresh: _loadTournamentData,
                      child: SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // 1. Dynamic Top Banner (Non-clipping responsive layout)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(18),
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [
                                Color(0xFF00B4D8),
                                Color(0xFF0077B6),
                                Color(0xFF1B4965),
                              ],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                            borderRadius: BorderRadius.circular(16),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFF0077B6)
                                    .withOpacity(isDark ? 0.3 : 0.2),
                                blurRadius: 10,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Stack(
                            children: [
                              Positioned(
                                right: -10,
                                bottom: -10,
                                child: Icon(
                                  Icons.sports_esports_rounded,
                                  size: 86,
                                  color: Colors.white.withOpacity(0.11),
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.black.withOpacity(0.35),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                          border: Border.all(
                                            color: const Color(0xFFFFD700)
                                                .withOpacity(0.6),
                                          ),
                                        ),
                                        child: Text(
                                          '🏆 $game TOURNAMENT',
                                          style: const TextStyle(
                                            color: Color(0xFFFFD700),
                                            fontWeight: FontWeight.w900,
                                            fontSize: 11,
                                            letterSpacing: 0.8,
                                          ),
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.black.withOpacity(0.28),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                          border: Border.all(
                                            color:
                                                Colors.white.withOpacity(0.25),
                                          ),
                                        ),
                                        child: Text(
                                          entryFeeCoins <= 0
                                              ? 'FREE ENTRY'
                                              : 'ENTRY: PKR ${TeamService.formatCoinCount(isSinglePlayerSlot ? entryFeePerPlayer : entryFeeCoins)}',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.w800,
                                            fontSize: 10.5,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    title,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w900,
                                      fontSize: 20,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Map: $mapName • Mode: $mode ($slotMeaning)',
                                    style: const TextStyle(
                                      color: Color(0xFFCAF0F8),
                                      fontWeight: FontWeight.w600,
                                      fontSize: 12.5,
                                      height: 1.35,
                                    ),
                                  ),
                                  if ((TeamService.parseTournamentCustomBanner(
                                              _tournament)
                                          .isNotEmpty ||
                                      (_tournament == null &&
                                          TeamService.parseTournamentCustomBanner(
                                                  widget.tournament ??
                                                      widget.initialData)
                                              .isNotEmpty))) ...[
                                    const SizedBox(height: 10),
                                    Builder(
                                      builder: (context) {
                                        final String heroBannerText =
                                            TeamService
                                                    .parseTournamentCustomBanner(
                                                  _tournament,
                                                ).isNotEmpty
                                                ? TeamService
                                                    .parseTournamentCustomBanner(
                                                    _tournament,
                                                  )
                                                : TeamService
                                                    .parseTournamentCustomBanner(
                                                    widget.tournament ??
                                                        widget.initialData,
                                                  );
                                        final bool isBannerRtl =
                                            TeamService.containsRtlScript(
                                          heroBannerText,
                                        );
                                        return Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.black.withOpacity(0.32),
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            border: Border.all(
                                              color: const Color(0xFFFFD700)
                                                  .withOpacity(0.65),
                                            ),
                                          ),
                                          child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              const Icon(
                                                Icons.campaign_rounded,
                                                color: Color(0xFFFFD700),
                                                size: 16,
                                              ),
                                              const SizedBox(width: 7),
                                              Expanded(
                                                child: Directionality(
                                                  textDirection: isBannerRtl
                                                      ? ui.TextDirection.rtl
                                                      : ui.TextDirection.ltr,
                                                  child: Text(
                                                    heroBannerText,
                                                    textAlign: isBannerRtl
                                                        ? TextAlign.right
                                                        : TextAlign.left,
                                                    style: TextStyle(
                                                      color: const Color(
                                                          0xFFFFF8DC),
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      fontSize: isBannerRtl
                                                          ? 12.2
                                                          : 11.8,
                                                      height: isBannerRtl
                                                          ? 1.45
                                                          : 1.32,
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
                                  if (_hostProfileInfo != null &&
                                      _hostProfileInfo!.isTournamentHost) ...[
                                    const SizedBox(height: 8),
                                    TournamentHostedByLabel(
                                      hostName: _hostProfileInfo!.displayName,
                                      onGradientBanner: true,
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                        // Prominent Custom Tournament Banner Card (both Reward & Regular/Daily)
                        Builder(
                          builder: (context) {
                            final String savedBannerText =
                                TeamService.parseTournamentCustomBanner(
                                          _tournament,
                                        ).isNotEmpty
                                    ? TeamService.parseTournamentCustomBanner(
                                        _tournament,
                                      )
                                    : TeamService.parseTournamentCustomBanner(
                                        widget.tournament ?? widget.initialData,
                                      );
                            if (savedBannerText.isEmpty) {
                              return const SizedBox.shrink();
                            }
                            final bool isBannerRtl =
                                TeamService.containsRtlScript(savedBannerText);
                            final Color bannerAccent = isWeeklyReward
                                ? (isDark
                                    ? const Color(0xFFFFC107)
                                    : const Color(0xFFB45309))
                                : (isDark
                                    ? const Color(0xFF00FF88)
                                    : const Color(0xFF047857));
                            return Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(13),
                                decoration: BoxDecoration(
                                  color: bannerAccent.withOpacity(
                                    isDark ? 0.14 : 0.10,
                                  ),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: bannerAccent.withOpacity(0.55),
                                    width: 1.2,
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(6),
                                      decoration: BoxDecoration(
                                        color: bannerAccent.withOpacity(0.18),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Icon(
                                        Icons.campaign_rounded,
                                        color: bannerAccent,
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
                                            'TOURNAMENT NOTICE & NOTES',
                                            style: TextStyle(
                                              color: bannerAccent,
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w900,
                                              letterSpacing: 0.6,
                                            ),
                                          ),
                                          const SizedBox(height: 5),
                                          Directionality(
                                            textDirection: isBannerRtl
                                                ? ui.TextDirection.rtl
                                                : ui.TextDirection.ltr,
                                            child: Text(
                                              savedBannerText,
                                              textAlign: isBannerRtl
                                                  ? TextAlign.right
                                                  : TextAlign.left,
                                              style: TextStyle(
                                                color: textPri,
                                                fontSize:
                                                    isBannerRtl ? 13.2 : 12.8,
                                                fontWeight: FontWeight.w800,
                                                height:
                                                    isBannerRtl ? 1.5 : 1.38,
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
                        ),
                        const SizedBox(height: 14),

                        // 2. Info Card (Status chip, Prize Pool G-Coins badge, 4-Grid, Rules, and Registration CTA)
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: cardBg,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: borderCol),
                            boxShadow: isDark
                                ? null
                                : [
                                    BoxShadow(
                                      color: Colors.black.withOpacity(0.04),
                                      blurRadius: 8,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                alignment: WrapAlignment.spaceBetween,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: (isTournamentCompleted
                                              ? accentGreen
                                              : isCancelledUnder2
                                                  ? const Color(0xFFFF4655)
                                                  : const Color(0xFFFFD700))
                                          .withOpacity(0.15),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: isTournamentCompleted
                                            ? accentGreen
                                            : isCancelledUnder2
                                                ? const Color(0xFFFF4655)
                                                : const Color(0xFFFFD700)
                                                    .withOpacity(0.5),
                                      ),
                                    ),
                                    child: Text(
                                      isTournamentCompleted
                                          ? 'COMPLETED'
                                          : isCancelledUnder2
                                              ? (entryFeeCoins > 0
                                                  ? 'CANCELLED (REFUNDED)'
                                                  : 'MATCH CANCELLED')
                                              : isSlotsFull
                                                  ? 'SLOTS FULL'
                                                  : isEntryLockedProceeding
                                                      ? 'ENTRY LOCKED'
                                                      : (rawStatus.isNotEmpty
                                                          ? rawStatus
                                                              .toUpperCase()
                                                          : 'UPCOMING'),
                                      style: TextStyle(
                                        color: isTournamentCompleted
                                            ? accentGreen
                                            : isCancelledUnder2
                                                ? const Color(0xFFFF4655)
                                                : (isDark
                                                    ? const Color(0xFFFFD700)
                                                    : const Color(0xFFB45309)),
                                        fontWeight: FontWeight.bold,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: (isWeeklyReward
                                              ? const Color(0xFFFFD700)
                                              : const Color(0xFF38BDF8))
                                          .withOpacity(0.14),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: (isWeeklyReward
                                                ? const Color(0xFFFFD700)
                                                : const Color(0xFF38BDF8))
                                            .withOpacity(0.45),
                                      ),
                                    ),
                                    child: Text(
                                      isWeeklyReward
                                          ? '🏆 REWARD TOURNAMENT'
                                          : 'REGULAR / DAILY',
                                      style: TextStyle(
                                        color: isWeeklyReward
                                            ? (isDark
                                                ? const Color(0xFFFFD700)
                                                : const Color(0xFFB45309))
                                            : accentSky,
                                        fontWeight: FontWeight.w900,
                                        fontSize: 10.5,
                                      ),
                                    ),
                                  ),
                                  if (topRightCoinBadgeText.isNotEmpty)
                                    GestureDetector(
                                      onTap: isWeeklyReward && _tournament != null
                                          ? () => TournamentPrizeBreakdownModal
                                              .show(
                                                context,
                                                tournament: _tournament!,
                                                formatOverride: mode,
                                              )
                                          : null,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: (isWeeklyReward
                                                  ? const Color(0xFFFFD700)
                                                  : accentGreen)
                                              .withOpacity(0.12),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                            color: (isWeeklyReward
                                                    ? const Color(0xFFFFD700)
                                                    : accentGreen)
                                                .withOpacity(0.55),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              isWeeklyReward
                                                  ? Icons
                                                      .pie_chart_outline_rounded
                                                  : Icons.emoji_events_rounded,
                                              size: 13.5,
                                              color: isWeeklyReward
                                                  ? (isDark
                                                      ? const Color(0xFFFFD700)
                                                      : const Color(0xFFB45309))
                                                  : accentGreen,
                                            ),
                                            const SizedBox(width: 5),
                                            Flexible(
                                              child: Text(
                                                topRightCoinBadgeText,
                                                style: TextStyle(
                                                  color: isWeeklyReward
                                                      ? (isDark
                                                          ? const Color(
                                                              0xFFFFD700)
                                                          : const Color(
                                                              0xFFB45309))
                                                      : accentGreen,
                                                  fontWeight: FontWeight.w900,
                                                  fontSize: 12.5,
                                                ),
                                              ),
                                            ),
                                            if (isWeeklyReward) ...[
                                              const SizedBox(width: 3),
                                              Icon(
                                                Icons.chevron_right_rounded,
                                                size: 15,
                                                color: isDark
                                                    ? const Color(0xFFFFD700)
                                                    : const Color(0xFFB45309),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Text(
                                title,
                                style: TextStyle(
                                  color: textPri,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 18,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Icon(
                                      isTournamentCompleted
                                          ? Icons.check_circle_rounded
                                          : isCancelledUnder2
                                              ? Icons.cancel_rounded
                                              : isEntryLockedProceeding
                                                  ? Icons.lock_clock_rounded
                                                  : (rawStatus == 'upcoming'
                                                      ? Icons.schedule_rounded
                                                      : Icons
                                                          .play_circle_filled_rounded),
                                      color: isTournamentCompleted
                                          ? accentGreen
                                          : isCancelledUnder2
                                              ? const Color(0xFFFF4655)
                                              : isEntryLockedProceeding
                                                  ? const Color(0xFFFF8A00)
                                                  : accentSky,
                                      size: 15,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      isTournamentCompleted
                                          ? 'Tournament Status: Successfully Completed'
                                          : isCancelledUnder2
                                              ? (entryFeeCoins > 0
                                                  ? 'Tournament Status: Cancelled (< 2 Teams • Entry Fee Auto-Refunded)'
                                                  : 'Tournament Status: Cancelled (< 2 Teams)')
                                              : canUploadWinProof
                                                  ? 'Tournament Status: Open • Submit Winning Screenshot Anytime'
                                                  : isMatchActiveOrStarted
                                                      ? 'Tournament Status: Match Live • Submit Winning Screenshot Anytime'
                                                      : isSlotsFull
                                                          ? 'Tournament Status: Slots Full ($maxTeams / $maxTeams) • Entries Locked & Match Proceeding'
                                                          : isEntryLockedProceeding
                                                              ? 'Tournament Status: Entry Locked (2–3m Before Start • Match Proceeding)'
                                                              : (rawStatus == 'upcoming'
                                                                  ? 'Tournament Status: Upcoming & Open for Registration'
                                                                  : 'Tournament Status: Active & In Progress'),
                                      style: TextStyle(
                                        color: isTournamentCompleted
                                            ? accentGreen
                                            : isCancelledUnder2
                                                ? const Color(0xFFFF4655)
                                                : isEntryLockedProceeding
                                                    ? const Color(0xFFFF8A00)
                                                    : accentSky,
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        height: 1.3,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 14),

                              // 4-Grid Mode, Map, Entry Fee, Slots (Non-truncating wrapped layout)
                              IntrinsicHeight(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child: _buildGridItem(
                                        icon: Icons.sports_esports_outlined,
                                        label: 'Mode',
                                        value: mode,
                                        subValue: slotMeaning,
                                        isDark: isDark,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Builder(
                                        builder: (context) {
                                          final String rewardSub = isWeeklyReward
                                              ? (isSinglePlayerSlot
                                                  ? 'Win: Direct Payout'
                                                  : 'Win: Direct Payout • +25 Pts')
                                              : TeamService
                                                  .getTournamentRewardDisplayLabel(
                                                  _tournament,
                                                  compact: true,
                                                  formatOverride: mode,
                                                );
                                          return _buildGridItem(
                                            icon: Icons.map_outlined,
                                            label: rewardSub.isNotEmpty
                                                ? 'Map & Win Reward'
                                                : 'Map',
                                            value: mapName,
                                            subValue: rewardSub.isNotEmpty
                                                ? rewardSub
                                                : 'Solo Match',
                                            isDark: isDark,
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 8),
                              IntrinsicHeight(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child: _buildGridItem(
                                        icon: Icons.monetization_on_outlined,
                                        label: 'Entry Fee',
                                        value: entryFeeText,
                                        subValue: isWeeklyReward
                                            ? (entryFeeCoins <= 0
                                                ? 'Free Entry'
                                                : 'PKR ${TeamService.formatCoinCount(entryFeePerPlayer)} / player')
                                            : 'Free Entry',
                                        isDark: isDark,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: _buildGridItem(
                                        icon: Icons.group_outlined,
                                        label: 'Slots (Min 2 • Max $maxTeams)',
                                        value: '$currentTeams / $maxTeams',
                                        subValue: maxSlotsHelperText,
                                        isDark: isDark,
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                              // Position-Wise Reward & Fee Refund Distribution Table (visible before joining)
                              Builder(
                                builder: (context) {
                                  final prizeDist = TeamService
                                      .parseTournamentPrizeDistribution(
                                    _tournament,
                                  );
                                  if (prizeDist == null ||
                                      !prizeDist.hasConfiguredPayouts) {
                                    return const SizedBox.shrink();
                                  }
                                  return Padding(
                                    padding: const EdgeInsets.only(top: 12),
                                    child: TournamentPrizeDistributionCard(
                                      distribution: prizeDist,
                                      maxSlots: maxTeams,
                                      joinedSlots: currentTeams,
                                      feePerSlot: isSinglePlayerSlot
                                          ? entryFeePerPlayer
                                          : entryFeeCoins,
                                      isSinglePlayer: isSinglePlayerSlot,
                                      isDark: isDark,
                                      cleanPlayerModal: true,
                                      onViewAllRanks: _tournament != null
                                          ? () => TournamentPrizeBreakdownModal
                                                  .show(
                                                context,
                                                tournament: _tournament!,
                                                formatOverride: mode,
                                              )
                                          : null,
                                    ),
                                  );
                                },
                              ),

                              // Dynamic Tournament Rules Banner (hidden once completed)
                              if (!isTournamentCompleted) ...[
                                const SizedBox(height: 12),
                                Builder(
                                  builder: (context) {
                                    final String displayRules =
                                        TeamService.resolveTournamentDisplayRules(
                                      _tournament,
                                      formatOverride: mode,
                                    );
                                    final bool isRtl =
                                        TeamService.containsRtlScript(
                                            displayRules);
                                    return Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(14),
                                      decoration: BoxDecoration(
                                        color: accentGreen.withOpacity(0.08),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: accentGreen.withOpacity(0.35),
                                        ),
                                      ),
                                      child: Directionality(
                                        textDirection: isRtl
                                            ? ui.TextDirection.rtl
                                            : ui.TextDirection.ltr,
                                        child: Text(
                                          displayRules,
                                          textAlign: isRtl
                                              ? TextAlign.right
                                              : TextAlign.left,
                                          style: TextStyle(
                                            color: textPri,
                                            fontSize: isRtl ? 13 : 12,
                                            fontWeight: FontWeight.w600,
                                            height: isRtl ? 1.65 : 1.45,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ],

                              // Registration Closed Banner (when win proof is submitted) OR Primary Registration CTA
                              if (isProofSubmitted) ...[
                                const SizedBox(height: 14),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 12,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFFF8A00)
                                        .withOpacity(isDark ? 0.14 : 0.10),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: const Color(0xFFFF8A00)
                                          .withOpacity(0.45),
                                      width: 1.2,
                                    ),
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Padding(
                                        padding: EdgeInsets.only(top: 1),
                                        child: Icon(
                                          Icons.lock_outline_rounded,
                                          color: Color(0xFFFF8A00),
                                          size: 19,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Match completed — proof submitted. New team registrations are closed.',
                                              softWrap: true,
                                              style: TextStyle(
                                                color: isDark
                                                    ? const Color(0xFFFFB74D)
                                                    : const Color(0xFF9A3412),
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w800,
                                                height: 1.35,
                                              ),
                                            ),
                                            if (_isUserRegistered) ...[
                                              const SizedBox(height: 4),
                                              Text(
                                                isSoloMatch
                                                    ? '✓ You participated in this match'
                                                    : '✓ Your squad participated in this tournament',
                                                style: TextStyle(
                                                  color: accentGreen,
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ] else if (!isTournamentCompleted) ...[
                                Builder(
                                  builder: (context) {
                                    final int requiredAdsToJoin =
                                        TournamentAdGateService
                                            .resolveRequiredAdsToJoin(
                                      _tournament,
                                    );
                                    final String detailTId =
                                        effectiveTournamentId;
                                    return ValueListenableBuilder<int>(
                                      valueListenable: TournamentEntryPaymentService
                                          .revisionNotifier,
                                      builder: (context, _, __) {
                                        final Set<String> payTeamIds = <String>{
                                          ..._myAllTeamIds,
                                          if (_myTeamId != null &&
                                              _myTeamId!.isNotEmpty)
                                            _myTeamId!,
                                        };
                                        final bool isApprovedEntryLive =
                                            TournamentEntryPaymentService
                                                .instance
                                                .isEntryApprovedForTournament(
                                          tournamentId: detailTId,
                                          userId: currentUid,
                                          teamIds: payTeamIds,
                                          isSinglePlayerSlot:
                                              isSinglePlayerSlot,
                                        );
                                        final bool effectiveIsRegistered =
                                            _isUserRegistered ||
                                                isApprovedEntryLive;
                                        final bool isCheckingRegStatus =
                                            !effectiveIsRegistered &&
                                                _isResolvingRegistration;
                                        final bool isPendingEntryVerification =
                                            !effectiveIsRegistered &&
                                                !isCheckingRegStatus &&
                                                TournamentEntryPaymentService
                                                    .instance
                                                    .isPendingVerification(
                                                  tournamentId: detailTId,
                                                  userId: currentUid,
                                                  teamIds: payTeamIds,
                                                  isSinglePlayerSlot:
                                                      isSinglePlayerSlot,
                                                );
                                        final Color pendingAmber = isDark
                                            ? const Color(0xFFFFB020)
                                            : const Color(0xFFD97706);

                                        return ValueListenableBuilder<int>(
                                          valueListenable:
                                              TournamentAdGateService
                                                  .revisionNotifier,
                                          builder: (context, _, __) {
                                            final adGateProgress =
                                                requiredAdsToJoin > 0
                                                    ? TournamentAdGateService
                                                        .getCachedProgress(
                                                        tournamentId: detailTId,
                                                        requiredAds:
                                                            requiredAdsToJoin,
                                                      )
                                                    : null;
                                            final bool isAdGatePending =
                                                !isWeeklyReward &&
                                                    requiredAdsToJoin > 0 &&
                                                    !effectiveIsRegistered &&
                                                    !isCheckingRegStatus &&
                                                    isRegistrationOpen &&
                                                    adGateProgress != null &&
                                                    !adGateProgress.isUnlocked;

                                            return Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                if (!isWeeklyReward &&
                                                    requiredAdsToJoin > 0 &&
                                                    !effectiveIsRegistered &&
                                                    !isCheckingRegStatus &&
                                                    !isCancelledUnder2) ...[
                                                  const SizedBox(height: 12),
                                                  TournamentAdGateCardProgress(
                                                    tournamentId: detailTId,
                                                    requiredAds:
                                                        requiredAdsToJoin,
                                                    compact: false,
                                                    onTapWatch: (isRegistrationOpen &&
                                                            !_isRegistering)
                                                        ? _registerForTournament
                                                        : null,
                                                  ),
                                                ],
                                                const SizedBox(height: 14),
                                                SizedBox(
                                                  width: double.infinity,
                                                  child: ElevatedButton.icon(
                                                    style: ElevatedButton
                                                        .styleFrom(
                                                      minimumSize: const Size(
                                                        double.infinity,
                                                        48,
                                                      ),
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                        horizontal: 14,
                                                        vertical: 12,
                                                      ),
                                                      backgroundColor:
                                                          effectiveIsRegistered
                                                              ? accentGreen
                                                                  .withOpacity(
                                                                      0.16)
                                                              : isCheckingRegStatus
                                                                  ? cardSec
                                                                  : isPendingEntryVerification
                                                                      ? pendingAmber
                                                                          .withOpacity(
                                                                              0.16)
                                                                      : isCancelledUnder2
                                                                          ? const Color(
                                                                                  0xFFFF4655)
                                                                              .withOpacity(
                                                                                  0.15)
                                                                          : isRegistrationOpen
                                                                              ? (isAdGatePending
                                                                                  ? const Color(0xFF38BDF8)
                                                                                  : const Color(0xFF00FF88))
                                                                              : cardSec,
                                                      foregroundColor:
                                                          effectiveIsRegistered
                                                              ? accentGreen
                                                              : isCheckingRegStatus
                                                                  ? textSec
                                                                  : isPendingEntryVerification
                                                                      ? pendingAmber
                                                                      : isCancelledUnder2
                                                                          ? const Color(
                                                                              0xFFFF4655)
                                                                          : isRegistrationOpen
                                                                              ? Colors
                                                                                  .black
                                                                              : textSec,
                                                      elevation:
                                                          isRegistrationOpen &&
                                                                  !effectiveIsRegistered &&
                                                                  !isCheckingRegStatus &&
                                                                  !isPendingEntryVerification
                                                              ? 2
                                                              : 0,
                                                      shape:
                                                          RoundedRectangleBorder(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(12),
                                                        side: effectiveIsRegistered
                                                            ? BorderSide(
                                                                color:
                                                                    accentGreen,
                                                                width: 1.3,
                                                              )
                                                            : isPendingEntryVerification
                                                                ? BorderSide(
                                                                    color:
                                                                        pendingAmber,
                                                                    width: 1.3,
                                                                  )
                                                                : isCancelledUnder2
                                                                    ? const BorderSide(
                                                                        color: Color(
                                                                            0xFFFF4655),
                                                                        width:
                                                                            1.2,
                                                                      )
                                                                    : BorderSide
                                                                        .none,
                                                      ),
                                                    ),
                                                    onPressed:
                                                        isCheckingRegStatus
                                                            ? null
                                                            : isPendingEntryVerification
                                                                ? () {
                                                                    if (_tournament ==
                                                                        null) {
                                                                      return;
                                                                    }
                                                                    final req = TournamentEntryPaymentService
                                                                        .instance
                                                                        .getRequestForTournament(
                                                                      tournamentId:
                                                                          detailTId,
                                                                      userId:
                                                                          currentUid,
                                                                      teamIds:
                                                                          payTeamIds,
                                                                      isSinglePlayerSlot:
                                                                          isSinglePlayerSlot,
                                                                    );
                                                                    TournamentEntryPaymentSheet
                                                                        .showPendingStatusDialog(
                                                                      context,
                                                                      tournament:
                                                                          _tournament!,
                                                                      request:
                                                                          req,
                                                                    );
                                                                  }
                                                                : (effectiveIsRegistered ||
                                                                        !isRegistrationOpen ||
                                                                        _isRegistering)
                                                                    ? null
                                                                    : _registerForTournament,
                                                    icon: (_isRegistering ||
                                                            isCheckingRegStatus)
                                                        ? SizedBox(
                                                            width: 18,
                                                            height: 18,
                                                            child:
                                                                CircularProgressIndicator(
                                                              color: isCheckingRegStatus
                                                                  ? accentGreen
                                                                  : Colors
                                                                      .black,
                                                              strokeWidth: 2.2,
                                                            ),
                                                          )
                                                        : Icon(
                                                            effectiveIsRegistered
                                                                ? Icons
                                                                    .verified_rounded
                                                                : isPendingEntryVerification
                                                                    ? Icons
                                                                        .hourglass_top_rounded
                                                                    : isCancelledUnder2
                                                                        ? Icons
                                                                            .cancel_outlined
                                                                        : isAdGatePending
                                                                            ? Icons.ondemand_video_rounded
                                                                            : isRegistrationOpen
                                                                                ? Icons.group_add_rounded
                                                                                : Icons.lock_outline_rounded,
                                                            size: 19,
                                                          ),
                                                    label: Text(
                                                      _isRegistering
                                                          ? (isSoloMatch
                                                              ? 'Registering...'
                                                              : 'Registering Squad...')
                                                          : effectiveIsRegistered
                                                              ? (isDuel1v1
                                                                  ? '✓ You Are Registered for This 1vs1 Duel'
                                                                  : (isSoloMatch
                                                                      ? '✓ You Are Registered for This Match'
                                                                      : '✓ Squad Registered for This Tournament'))
                                                              : isCheckingRegStatus
                                                                  ? 'Checking Registration...'
                                                                  : isPendingEntryVerification
                                                                      ? '⏳ Pending Verification'
                                                                      : isCancelledUnder2
                                                                          ? (entryFeeCoins > 0
                                                                              ? 'Cancelled (< 2 ${isSinglePlayerSlot ? 'Players' : 'Teams'} • Entry Fee Refunded)'
                                                                              : 'Cancelled (< 2 ${isSinglePlayerSlot ? 'Players' : 'Teams'})')
                                                                          : isSlotsFull
                                                                              ? 'Slots Full ($currentTeams / $maxTeams)'
                                                                              : isEntryWindowClosed
                                                                                  ? 'Entry Locked (2–3m Before Start)'
                                                                                  : isAdGatePending
                                                                                      ? 'Watch Ads to Unlock Join (${adGateProgress.clampedWatched}/$requiredAdsToJoin)'
                                                                                      : (isWeeklyReward
                                                                                          ? (isSinglePlayerSlot
                                                                                              ? (entryFeePerPlayer > 0 ? 'Join PKR ${TeamService.formatCoinCount(entryFeePerPlayer)}' : 'Join Reward Tournament (Free Entry)')
                                                                                              : (entryFeeCoins > 0 ? 'Join PKR ${TeamService.formatCoinCount(entryFeeCoins)}' : 'Join Reward Tournament (Free Entry)'))
                                                                                          : (isDuel1v1
                                                                                              ? 'Join 1vs1 Duel (Free Entry)'
                                                                                              : (isSoloMatch ? 'Register / Join Match (Free Entry)' : 'Register / Join Squad (Free Entry)'))),
                                                      textAlign:
                                                          TextAlign.center,
                                                      softWrap: true,
                                                      maxLines: 3,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.w900,
                                                        fontSize: 13,
                                                        height: 1.25,
                                                        color: effectiveIsRegistered
                                                            ? accentGreen
                                                            : isCheckingRegStatus
                                                                ? textSec
                                                                : isPendingEntryVerification
                                                                    ? pendingAmber
                                                                    : isCancelledUnder2
                                                                        ? const Color(
                                                                            0xFFFF4655)
                                                                        : isRegistrationOpen
                                                                            ? Colors
                                                                                .black
                                                                            : textSec,
                                                      ),
                                                    ),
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
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),

                        // Room Credentials Card (Room ID & Password) — preserved when proof is submitted
                        if (!isTournamentCompleted || isProofSubmitted) ...[
                          Builder(
                            builder: (context) {
                              final bool showCredentials = roomId.isNotEmpty &&
                                  (_isWithinRoomShareWindow(
                                          matchTime, rawStatus) ||
                                      _isUserRegistered);
                              return Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: roomId.isNotEmpty
                                      ? const Color(0xFF00FF88)
                                          .withOpacity(0.12)
                                      : const Color(0xFFFF8A00)
                                          .withOpacity(0.10),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: roomId.isNotEmpty
                                        ? const Color(0xFF00FF88)
                                            .withOpacity(0.4)
                                        : const Color(0xFFFF8A00)
                                            .withOpacity(0.3),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        Icon(
                                          roomId.isNotEmpty
                                              ? Icons.vpn_key_rounded
                                              : Icons.lock_clock_rounded,
                                          size: 19,
                                          color: roomId.isNotEmpty
                                              ? accentGreen
                                              : const Color(0xFFFF8A00),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            'Match Time: $formattedDate',
                                            softWrap: true,
                                            style: TextStyle(
                                              color: textPri,
                                              fontWeight: FontWeight.w800,
                                              fontSize: 13,
                                              height: 1.3,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (showCredentials) ...[
                                      const SizedBox(height: 10),
                                      _buildCredentialCopyRow(
                                        fieldKey: 'room_id',
                                        label: 'Room ID',
                                        value: roomId,
                                        canCopy: true,
                                        isDark: isDark,
                                        accentGreen: accentGreen,
                                        textPri: textPri,
                                        textSec: textSec,
                                      ),
                                      const SizedBox(height: 8),
                                      _buildCredentialCopyRow(
                                        fieldKey: 'room_pass',
                                        label: 'Pass',
                                        value: roomPass.isNotEmpty
                                            ? roomPass
                                            : 'Not announced yet',
                                        canCopy: roomPass.isNotEmpty,
                                        isDark: isDark,
                                        accentGreen: accentGreen,
                                        textPri: textPri,
                                        textSec: textSec,
                                      ),
                                    ] else ...[
                                      const SizedBox(height: 8),
                                      Text(
                                        roomId.isEmpty
                                            ? 'Room ID & Password: Not announced yet — shared 10–15m before match start for registered squads (entry locks 2–3m before start).'
                                            : 'Room ID & Password are shared 10–15m before match start for registered squads (entry locks 2–3m before start).',
                                        softWrap: true,
                                        style: TextStyle(
                                          color: textSec,
                                          fontSize: 12,
                                          fontStyle: FontStyle.italic,
                                          height: 1.38,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            },
                          ),
                          const SizedBox(height: 14),
                        ],

                        // 3. Match Result & Win Proof (Strictly Gated when UPCOMING / Not Started)
                        if (isTournamentCompleted && hasValidWinner) ...[
                          // Case 1: Approved & Winner Decided
                          // - Winning Team sees Champion Ceremony
                          // - Participating Losing Team sees "You Lost" banner
                          // - Non-Participants see neutral "Tournament Completed / Joining Closed" summary
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: cardBg,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: isUserInWinningTeam
                                    ? borderCol
                                    : isUserInLosingTeam
                                        ? const Color(0xFFFF4655)
                                            .withOpacity(0.45)
                                        : borderCol,
                              ),
                              boxShadow: isDark
                                  ? null
                                  : [
                                      BoxShadow(
                                        color: Colors.black.withOpacity(0.04),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        'Match Result & Win Proof',
                                        style: TextStyle(
                                          color: textPri,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 15,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: (isUserInWinningTeam
                                                ? accentGreen
                                                : isUserInLosingTeam
                                                    ? const Color(0xFFFF4655)
                                                    : textSec)
                                            .withOpacity(0.16),
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: isUserInWinningTeam
                                              ? accentGreen
                                              : isUserInLosingTeam
                                                  ? const Color(0xFFFF4655)
                                                  : textSec.withOpacity(0.6),
                                        ),
                                      ),
                                      child: Text(
                                        isUserInWinningTeam
                                            ? 'PROOF APPROVED'
                                            : isUserInLosingTeam
                                                ? 'YOU LOST'
                                                : 'MATCH ENDED',
                                        style: TextStyle(
                                          color: isUserInWinningTeam
                                              ? accentGreen
                                              : isUserInLosingTeam
                                                  ? const Color(0xFFFF4655)
                                                  : textSec,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 10,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                if (isUserInWinningTeam) ...[
                                  // WINNING TEAM BANNER: Champion Ceremony
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(14),
                                    decoration: BoxDecoration(
                                      color: cardSec,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: const Color(0xFFFFD700)
                                            .withOpacity(0.5),
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            const Text(
                                              '🏆 ',
                                              style: TextStyle(fontSize: 18),
                                            ),
                                            Text(
                                              'Tournament Completed',
                                              style: TextStyle(
                                                color: isDark
                                                    ? const Color(0xFFFFD700)
                                                    : const Color(0xFFB45309),
                                                fontWeight: FontWeight.bold,
                                                fontSize: 14,
                                              ),
                                            ),
                                            const Spacer(),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 3,
                                              ),
                                              decoration: BoxDecoration(
                                                color: accentGreen
                                                    .withOpacity(0.2),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                                border: Border.all(
                                                    color: accentGreen),
                                              ),
                                              child: Text(
                                                'WIN',
                                                style: TextStyle(
                                                  color: accentGreen,
                                                  fontWeight: FontWeight.w900,
                                                  fontSize: 11,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                'Champion: $winnerDisplay$tagDisplay',
                                                style: TextStyle(
                                                  color: textPri,
                                                  fontWeight: FontWeight.w900,
                                                  fontSize: 14.5,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          isSinglePlayerSlot
                                              ? (isWeeklyReward
                                                  ? '• Solo Winner Verified • Direct Payout Approved'
                                                  : (regularGCoinsReward > 0
                                                      ? '• Solo Winner Verified • +$regularGCoinsReward G-Coins (Regular / Daily Match)'
                                                      : '• Solo Winner Verified (Regular / Daily Match)'))
                                              : (isWeeklyReward
                                                  ? '• +25 Points Added to Team Profile & Leaderboard • Direct Payout Approved'
                                                  : (regularGCoinsReward > 0
                                                      ? '• +25 Points Added to Team Profile & Leaderboard • +$regularGCoinsReward G-Coins (Regular / Daily Match)'
                                                      : '• +25 Points Added to Team Profile & Leaderboard (Regular / Daily Match)')),
                                          style: TextStyle(
                                            color: accentGreen,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                        Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            color:
                                                accentGreen.withOpacity(0.10),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                              color:
                                                  accentGreen.withOpacity(0.35),
                                            ),
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(
                                                Icons.verified_rounded,
                                                color: accentGreen,
                                                size: 17,
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  !isWeeklyReward
                                                      ? (isSinglePlayerSlot
                                                          ? 'Victory Verified ✓ • Approved by Admin'
                                                          : 'Victory Verified ✓ • Approved by Admin (+25 Leaderboard Points)')
                                                      : ((currentUid.isNotEmpty &&
                                                              _isCurrentUserInWinningTeam(
                                                                  true) &&
                                                              SupabaseService
                                                                  .isTournamentClaimLockedForUser(
                                                                userId:
                                                                    currentUid,
                                                                tournamentId:
                                                                    effectiveTournamentId,
                                                              ))
                                                          ? ((SupabaseService.getPermanentTournamentClaimLock(
                                                                        userId:
                                                                            currentUid,
                                                                        tournamentId:
                                                                            effectiveTournamentId,
                                                                      )?['status'] ??
                                                                      '')
                                                                  .toString()
                                                                  .toLowerCase() ==
                                                              'delivered'
                                                              ? 'Weekly Reward Delivered ✓ • Approved by Admin'
                                                              : 'Weekly Reward Claimed ✓ • Approved by Admin')
                                                          : 'Proof Submitted by Team • Approved by Admin'),
                                                  style: TextStyle(
                                                    color: accentGreen,
                                                    fontWeight: FontWeight.w800,
                                                    fontSize: 12,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        Builder(
                                          builder: (context) {
                                            if (currentUid.isEmpty) {
                                              return const SizedBox.shrink();
                                            }
                                            final settlement = TeamService
                                                .parseTournamentResultSettlement(
                                              _tournament,
                                            );
                                            if (settlement != null &&
                                                settlement.isSettled) {
                                              final myPlacement = settlement
                                                  .findPlacementForUser(
                                                userId: currentUid,
                                                teamIds: <String>[
                                                  ..._registeredTeamIds,
                                                  if ((_myTeamId ?? '')
                                                      .trim()
                                                      .isNotEmpty)
                                                    _myTeamId!.trim(),
                                                ],
                                              );
                                              if (myPlacement != null &&
                                                  myPlacement.proofVerified &&
                                                  myPlacement.totalPayoutPkr >
                                                      0) {
                                                final Color badgeAccent =
                                                    myPlacement.isTopWinner
                                                        ? (isDark
                                                            ? const Color(
                                                                0xFFFFD700)
                                                            : const Color(
                                                                0xFFB45309))
                                                        : accentGreen;
                                                return Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    const SizedBox(height: 12),
                                                    Container(
                                                      width: double.infinity,
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                        horizontal: 11,
                                                        vertical: 8,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        color: badgeAccent
                                                            .withOpacity(0.12),
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(9),
                                                        border: Border.all(
                                                          color: badgeAccent
                                                              .withOpacity(0.5),
                                                        ),
                                                      ),
                                                      child: Row(
                                                        children: [
                                                          Icon(
                                                            myPlacement
                                                                    .isTopWinner
                                                                ? Icons
                                                                    .emoji_events_rounded
                                                                : Icons
                                                                    .replay_circle_filled_rounded,
                                                            color: badgeAccent,
                                                            size: 17,
                                                          ),
                                                          const SizedBox(
                                                              width: 8),
                                                          Expanded(
                                                            child: Text(
                                                              'Verified Placement: ${myPlacement.displayBadge} • PKR ${TeamService.formatCoinCount(myPlacement.totalPayoutPkr)} Unlocked',
                                                              style: TextStyle(
                                                                color:
                                                                    badgeAccent,
                                                                fontSize: 11.8,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w900,
                                                              ),
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                    const SizedBox(height: 8),
                                                    TournamentPayoutBanner(
                                                      tournamentId:
                                                          effectiveTournamentId,
                                                      showFallbackIfApprovedWinner:
                                                          true,
                                                      fallbackTournamentTitle:
                                                          title,
                                                      fallbackGameName: game,
                                                      fallbackTeamId:
                                                          myPlacement.teamId,
                                                      fallbackTeamName:
                                                          '${myPlacement.displayBadge} • ${myPlacement.teamName}',
                                                      fallbackPrizePoolPkr:
                                                          myPlacement
                                                              .totalPayoutPkr,
                                                      fallbackMemberCount:
                                                          myPlacement
                                                              .memberIds.length
                                                              .clamp(1, 20),
                                                    ),
                                                  ],
                                                );
                                              }
                                              if (_isCurrentUserParticipant()) {
                                                return Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                          top: 10),
                                                  child: Container(
                                                    width: double.infinity,
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 11,
                                                      vertical: 8,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: cardSec,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              9),
                                                      border: Border.all(
                                                          color: borderCol),
                                                    ),
                                                    child: Text(
                                                      'Match Settled • Your placement was outside the reward/refund ranks. Payout submission is unlocked only for verified winners and refundees.',
                                                      style: TextStyle(
                                                        color: textSec,
                                                        fontSize: 11.2,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                    ),
                                                  ),
                                                );
                                              }
                                              return const SizedBox.shrink();
                                            }

                                            // Legacy completed tournaments without [SETTLEMENT:...]
                                            if (!_isCurrentUserInWinningTeam(
                                                true)) {
                                              return const SizedBox.shrink();
                                            }
                                            return Padding(
                                              padding: const EdgeInsets.only(
                                                  top: 12),
                                              child: TournamentPayoutBanner(
                                                tournamentId:
                                                    effectiveTournamentId,
                                                showFallbackIfApprovedWinner:
                                                    true,
                                                fallbackTournamentTitle: title,
                                                fallbackGameName: game,
                                                fallbackTeamId: (_tournament?[
                                                            'winner_team_id'] ??
                                                        _tournament?[
                                                            'submitted_team_id'] ??
                                                        '')
                                                    .toString(),
                                                fallbackTeamName:
                                                    '$winnerDisplay$tagDisplay',
                                                fallbackPrizePoolPkr:
                                                    TournamentPayoutService
                                                        .parsePrizePoolPkr(
                                                  _tournament?['prize_pool'],
                                                  fallback: prizePool,
                                                ),
                                                fallbackMemberCount:
                                                    (_winnerMemberIds.isNotEmpty
                                                            ? _winnerMemberIds
                                                                .length
                                                            : (isSinglePlayerSlot
                                                                ? 1
                                                                : 4))
                                                        .clamp(1, 20),
                                              ),
                                            );
                                          },
                                        ),
                                        if (proofUrl.isNotEmpty) ...[
                                          const SizedBox(height: 12),
                                          GestureDetector(
                                            onTap: () => _openProofImagePreview(
                                              proofUrl,
                                              winnerDisplay,
                                            ),
                                            child: Stack(
                                              alignment: Alignment.bottomRight,
                                              children: [
                                                ClipRRect(
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                  child: CachedNetworkImage(
                                                    imageUrl: proofUrl,
                                                    height: 130,
                                                    width: double.infinity,
                                                    fit: BoxFit.cover,
                                                    memCacheWidth: 720,
                                                    maxWidthDiskCache: 720,
                                                    placeholder: (_, __) =>
                                                        Container(
                                                      height: 130,
                                                      color: isDark
                                                          ? Colors.black26
                                                          : Colors.black12,
                                                      child: Center(
                                                        child:
                                                            CircularProgressIndicator(
                                                          color: accentGreen,
                                                          strokeWidth: 2,
                                                        ),
                                                      ),
                                                    ),
                                                    errorWidget: (_, __, ___) =>
                                                        const SizedBox.shrink(),
                                                  ),
                                                ),
                                                Positioned(
                                                  right: 8,
                                                  bottom: 8,
                                                  child: Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 8,
                                                      vertical: 4,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: Colors.black
                                                          .withOpacity(0.7),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              6),
                                                    ),
                                                    child: const Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        Icon(
                                                          Icons.zoom_in_rounded,
                                                          color: Colors.white,
                                                          size: 14,
                                                        ),
                                                        SizedBox(width: 4),
                                                        Text(
                                                          'View Proof',
                                                          style: TextStyle(
                                                            color: Colors.white,
                                                            fontSize: 10.5,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                        const SizedBox(height: 12),
                                        SizedBox(
                                          width: double.infinity,
                                          child: ElevatedButton.icon(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor:
                                                  const Color(0xFFFFD700),
                                              foregroundColor: Colors.black,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                vertical: 11,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                              ),
                                              elevation: 2,
                                            ),
                                            icon: const Text(
                                              '✨',
                                              style: TextStyle(fontSize: 14),
                                            ),
                                            label: const Text(
                                              'View Champions Ceremony 👑',
                                              style: TextStyle(
                                                fontWeight: FontWeight.w900,
                                                fontSize: 12.5,
                                              ),
                                            ),
                                            onPressed: () =>
                                                _showChampionsCeremonyDialog(
                                              winnerDisplay,
                                              prizePool,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ] else if (TeamService
                                        .parseTournamentResultSettlement(
                                      _tournament,
                                    )
                                        ?.findPlacementForUser(
                                      userId: currentUid,
                                      teamIds: <String>[
                                        ..._registeredTeamIds,
                                        if ((_myTeamId ?? '').trim().isNotEmpty)
                                          _myTeamId!.trim(),
                                      ],
                                    ) !=
                                    null) ...[
                                  // VERIFIED SETTLED PLACEMENT (#2, #3, OR FEE REFUND)
                                  Builder(
                                    builder: (context) {
                                      final placement = TeamService
                                          .parseTournamentResultSettlement(
                                        _tournament,
                                      )!
                                          .findPlacementForUser(
                                        userId: currentUid,
                                        teamIds: <String>[
                                          ..._registeredTeamIds,
                                          if ((_myTeamId ?? '')
                                              .trim()
                                              .isNotEmpty)
                                            _myTeamId!.trim(),
                                        ],
                                      )!;
                                      final Color accent = placement.isTopWinner
                                          ? (isDark
                                              ? const Color(0xFFFFD700)
                                              : const Color(0xFFB45309))
                                          : accentGreen;
                                      return Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.all(14),
                                        decoration: BoxDecoration(
                                          color: cardSec,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border: Border.all(
                                            color: accent.withOpacity(0.55),
                                            width: 1.3,
                                          ),
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Icon(
                                                  placement.isTopWinner
                                                      ? Icons
                                                          .emoji_events_rounded
                                                      : Icons
                                                          .replay_circle_filled_rounded,
                                                  color: accent,
                                                  size: 20,
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: Text(
                                                    '${placement.displayBadge} • Verified',
                                                    style: TextStyle(
                                                      color: accent,
                                                      fontWeight:
                                                          FontWeight.w900,
                                                      fontSize: 14,
                                                    ),
                                                  ),
                                                ),
                                                Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 8,
                                                    vertical: 3,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: accent
                                                        .withOpacity(0.16),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            6),
                                                    border: Border.all(
                                                        color: accent),
                                                  ),
                                                  child: Text(
                                                    'PKR ${TeamService.formatCoinCount(placement.totalPayoutPkr)}',
                                                    style: TextStyle(
                                                      color: accent,
                                                      fontWeight:
                                                          FontWeight.w900,
                                                      fontSize: 11,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 6),
                                            Text(
                                              'Match Winner: $winnerDisplay$tagDisplay 🏆',
                                              style: TextStyle(
                                                color: textSec,
                                                fontSize: 11.8,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              placement.isTopWinner
                                                  ? 'Admin verified your placement! Submit your payout details below to receive PKR ${TeamService.formatCoinCount(placement.totalPayoutPkr)}.'
                                                  : 'Admin verified your rank for an Entry-Fee Refund! Submit your payout details below to receive PKR ${TeamService.formatCoinCount(placement.totalPayoutPkr)}.',
                                              style: TextStyle(
                                                color: textPri,
                                                fontSize: 11.8,
                                                fontWeight: FontWeight.w600,
                                                height: 1.35,
                                              ),
                                            ),
                                            const SizedBox(height: 12),
                                            TournamentPayoutBanner(
                                              tournamentId:
                                                  effectiveTournamentId,
                                              showFallbackIfApprovedWinner:
                                                  true,
                                              fallbackTournamentTitle: title,
                                              fallbackGameName: game,
                                              fallbackTeamId: placement.teamId,
                                              fallbackTeamName:
                                                  '${placement.displayBadge} • ${placement.teamName}',
                                              fallbackPrizePoolPkr:
                                                  placement.totalPayoutPkr,
                                              fallbackMemberCount: placement
                                                  .memberIds.length
                                                  .clamp(1, 20),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                ] else if (isUserInLosingTeam) ...[
                                  // LOSING TEAM BANNER: Dedicated "You Lost" Banner (Strictly for actual losing participants)
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(14),
                                    decoration: BoxDecoration(
                                      color: cardSec,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: const Color(0xFFFF4655)
                                            .withOpacity(0.55),
                                        width: 1.3,
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            const Text(
                                              '💔 ',
                                              style: TextStyle(fontSize: 18),
                                            ),
                                            const Expanded(
                                              child: Text(
                                                'You Lost • Tournament Completed',
                                                style: TextStyle(
                                                  color: Color(0xFFFF4655),
                                                  fontWeight: FontWeight.w900,
                                                  fontSize: 14,
                                                ),
                                              ),
                                            ),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 3,
                                              ),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFFFF4655)
                                                    .withOpacity(0.18),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                                border: Border.all(
                                                  color:
                                                      const Color(0xFFFF4655),
                                                ),
                                              ),
                                              child: const Text(
                                                'YOU LOST',
                                                style: TextStyle(
                                                  color: Color(0xFFFF4655),
                                                  fontWeight: FontWeight.w900,
                                                  fontSize: 10.5,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Text(
                                          'Your Team: $losingTeamDisplay — Defeated',
                                          style: TextStyle(
                                            color: textPri,
                                            fontWeight: FontWeight.w900,
                                            fontSize: 14.5,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'Match Winner: $winnerDisplay$tagDisplay 🏆',
                                          style: TextStyle(
                                            color: textSec,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                        Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 9,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFFF4655)
                                                .withOpacity(0.10),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                              color: const Color(0xFFFF4655)
                                                  .withOpacity(0.35),
                                            ),
                                          ),
                                          child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              const Padding(
                                                padding:
                                                    EdgeInsets.only(top: 1),
                                                child: Icon(
                                                  Icons
                                                      .sentiment_dissatisfied_rounded,
                                                  color: Color(0xFFFF4655),
                                                  size: 17,
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  '$losingTeamDisplay lost this tournament match. Better luck next time! Keep practicing with your squad and join the next tournament to compete for victory.',
                                                  style: TextStyle(
                                                    color: isDark
                                                        ? const Color(
                                                            0xFFFF8A93)
                                                        : const Color(
                                                            0xFFB91C1C),
                                                    fontWeight: FontWeight.w700,
                                                    fontSize: 11.8,
                                                    height: 1.35,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        if (proofUrl.isNotEmpty) ...[
                                          const SizedBox(height: 12),
                                          GestureDetector(
                                            onTap: () => _openProofImagePreview(
                                              proofUrl,
                                              winnerDisplay,
                                            ),
                                            child: Stack(
                                              alignment: Alignment.bottomRight,
                                              children: [
                                                ClipRRect(
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                  child: CachedNetworkImage(
                                                    imageUrl: proofUrl,
                                                    height: 130,
                                                    width: double.infinity,
                                                    fit: BoxFit.cover,
                                                    memCacheWidth: 720,
                                                    maxWidthDiskCache: 720,
                                                    placeholder: (_, __) =>
                                                        Container(
                                                      height: 130,
                                                      color: isDark
                                                          ? Colors.black26
                                                          : Colors.black12,
                                                      child: const Center(
                                                        child:
                                                            CircularProgressIndicator(
                                                          color:
                                                              Color(0xFFFF4655),
                                                          strokeWidth: 2,
                                                        ),
                                                      ),
                                                    ),
                                                    errorWidget: (_, __, ___) =>
                                                        const SizedBox.shrink(),
                                                  ),
                                                ),
                                                Positioned(
                                                  right: 8,
                                                  bottom: 8,
                                                  child: Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 8,
                                                      vertical: 4,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: Colors.black
                                                          .withOpacity(0.7),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              6),
                                                    ),
                                                    child: const Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        Icon(
                                                          Icons.zoom_in_rounded,
                                                          color: Colors.white,
                                                          size: 14,
                                                        ),
                                                        SizedBox(width: 4),
                                                        Text(
                                                          'View Verified Match Proof',
                                                          style: TextStyle(
                                                            color: Colors.white,
                                                            fontSize: 10.5,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                        const SizedBox(height: 12),
                                        SizedBox(
                                          width: double.infinity,
                                          child: ElevatedButton.icon(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor:
                                                  const Color(0xFFFF4655),
                                              foregroundColor: Colors.white,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                vertical: 11,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                              ),
                                              elevation: 1,
                                            ),
                                            icon: const Icon(
                                              Icons.assessment_rounded,
                                              size: 16,
                                            ),
                                            label: const Text(
                                              'View Result',
                                              style: TextStyle(
                                                fontWeight: FontWeight.w900,
                                                fontSize: 13,
                                              ),
                                            ),
                                            onPressed: () =>
                                                _showYouLostResultDialog(
                                              losingTeamDisplay,
                                              winnerDisplay,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ] else ...[
                                  // NON-PARTICIPANT BANNER: Neutral completed summary (never marks non-participants as lost)
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(14),
                                    decoration: BoxDecoration(
                                      color: cardSec,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: borderCol,
                                        width: 1.2,
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Icon(
                                              Icons.emoji_events_rounded,
                                              color: const Color(0xFFFFD700),
                                              size: 20,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                'Tournament Completed',
                                                style: TextStyle(
                                                  color: textPri,
                                                  fontWeight: FontWeight.w900,
                                                  fontSize: 14,
                                                ),
                                              ),
                                            ),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 3,
                                              ),
                                              decoration: BoxDecoration(
                                                color:
                                                    textSec.withOpacity(0.14),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                                border: Border.all(
                                                  color: textSec
                                                      .withOpacity(0.45),
                                                ),
                                              ),
                                              child: Text(
                                                'JOINING CLOSED',
                                                style: TextStyle(
                                                  color: textSec,
                                                  fontWeight: FontWeight.w800,
                                                  fontSize: 10,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Text(
                                          'Match Winner: $winnerDisplay$tagDisplay 🏆',
                                          style: TextStyle(
                                            color: textPri,
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'This tournament has ended and registration is closed.',
                                          style: TextStyle(
                                            color: textSec,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                        ] else if (hasProofUploaded && proofUrl.isNotEmpty) ...[
                          // Case 2: Proof Submitted by Team & Under Admin Review (No duplicate uploads allowed)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: cardBg,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: borderCol),
                              boxShadow: isDark
                                  ? null
                                  : [
                                      BoxShadow(
                                        color: Colors.black.withOpacity(0.04),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        'Match Result & Win Proof',
                                        style: TextStyle(
                                          color: textPri,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 15,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFF8A00)
                                            .withOpacity(0.15),
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: const Color(0xFFFF8A00),
                                        ),
                                      ),
                                      child: const Text(
                                        'PENDING REVIEW',
                                        style: TextStyle(
                                          color: Color(0xFFFF8A00),
                                          fontWeight: FontWeight.bold,
                                          fontSize: 10,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: cardSec,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: const Color(0xFFFF8A00)
                                          .withOpacity(0.5),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.all(8),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFFF8A00)
                                                  .withOpacity(0.14),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: const Icon(
                                              Icons.fact_check_rounded,
                                              color: Color(0xFFFF8A00),
                                              size: 20,
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  isProofFromMyTeam ||
                                                          proofSubmittingTeamName
                                                              .isEmpty
                                                      ? 'Proof Submitted • Pending Review'
                                                      : 'Proof Submitted by Team ($proofSubmittingTeamName)',
                                                  style: const TextStyle(
                                                    color: Color(0xFFFF8A00),
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 13.5,
                                                  ),
                                                ),
                                                if (proofSubmittingTeamName
                                                    .isNotEmpty) ...[
                                                  const SizedBox(height: 3),
                                                  Text(
                                                    'Submitted by Team: $proofSubmittingTeamName',
                                                    style: TextStyle(
                                                      color: textPri,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                ],
                                                const SizedBox(height: 3),
                                                Text(
                                                  'Only one proof submission is needed per winning team. Admin is reviewing this screenshot — other team members do not need to submit duplicate proofs.',
                                                  style: TextStyle(
                                                    color: textSec,
                                                    fontSize: 11.5,
                                                    height: 1.35,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (proofUrl.isNotEmpty) ...[
                                        const SizedBox(height: 12),
                                        GestureDetector(
                                          onTap: () => _openProofImagePreview(
                                            proofUrl,
                                            proofSubmittingTeamName,
                                          ),
                                          child: Stack(
                                            alignment: Alignment.bottomRight,
                                            children: [
                                              ClipRRect(
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                                child: CachedNetworkImage(
                                                  imageUrl: proofUrl,
                                                  height: 130,
                                                  width: double.infinity,
                                                  fit: BoxFit.cover,
                                                  memCacheWidth: 720,
                                                  maxWidthDiskCache: 720,
                                                  placeholder: (_, __) =>
                                                      Container(
                                                    height: 130,
                                                    color: isDark
                                                        ? Colors.black26
                                                        : Colors.black12,
                                                    child: const Center(
                                                      child:
                                                          CircularProgressIndicator(
                                                        color:
                                                            Color(0xFFFF8A00),
                                                        strokeWidth: 2,
                                                      ),
                                                    ),
                                                  ),
                                                  errorWidget: (_, __, ___) =>
                                                      const SizedBox.shrink(),
                                                ),
                                              ),
                                              Positioned(
                                                right: 8,
                                                bottom: 8,
                                                child: Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 8,
                                                    vertical: 4,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: Colors.black
                                                        .withOpacity(0.7),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            6),
                                                  ),
                                                  child: const Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Icon(
                                                        Icons.zoom_in_rounded,
                                                        color: Colors.white,
                                                        size: 14,
                                                      ),
                                                      SizedBox(width: 4),
                                                      Text(
                                                        'Tap to Preview',
                                                        style: TextStyle(
                                                          color: Colors.white,
                                                          fontSize: 10.5,
                                                          fontWeight:
                                                              FontWeight.bold,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                        ] else if (canUploadWinProof) ...[
                          // Case 3: Match has started / is active -> Win Proof Upload is unlocked (or previous proof was rejected)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: cardBg,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: borderCol),
                              boxShadow: isDark
                                  ? null
                                  : [
                                      BoxShadow(
                                        color: Colors.black.withOpacity(0.04),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        'Match Result & Win Proof',
                                        style: TextStyle(
                                          color: textPri,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 15,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: (isProofRejected
                                                ? const Color(0xFFFF4655)
                                                : const Color(0xFF00B4D8))
                                            .withOpacity(0.15),
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: isProofRejected
                                              ? const Color(0xFFFF4655)
                                              : const Color(0xFF00B4D8),
                                        ),
                                      ),
                                      child: Text(
                                        isProofRejected
                                            ? 'PROOF REJECTED'
                                            : 'AWAITING PROOF',
                                        style: TextStyle(
                                          color: isProofRejected
                                              ? const Color(0xFFFF4655)
                                              : const Color(0xFF00B4D8),
                                          fontWeight: FontWeight.bold,
                                          fontSize: 10,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                if (isProofRejected) ...[
                                  Container(
                                    width: double.infinity,
                                    margin: const EdgeInsets.only(bottom: 12),
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFF4655)
                                          .withOpacity(0.12),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: const Color(0xFFFF4655)
                                            .withOpacity(0.45),
                                      ),
                                    ),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Icon(
                                          Icons.error_outline_rounded,
                                          color: Color(0xFFFF4655),
                                          size: 20,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              const Text(
                                                'Previous Win Proof Rejected',
                                                style: TextStyle(
                                                  color: Color(0xFFFF4655),
                                                  fontWeight: FontWeight.w800,
                                                  fontSize: 12.5,
                                                ),
                                              ),
                                              if (proofRejectionReason
                                                  .isNotEmpty) ...[
                                                const SizedBox(height: 5),
                                                Container(
                                                  width: double.infinity,
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 9,
                                                    vertical: 6,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color:
                                                        const Color(0xFFFF4655)
                                                            .withOpacity(0.16),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                      7,
                                                    ),
                                                    border: Border.all(
                                                      color: const Color(
                                                              0xFFFF4655)
                                                          .withOpacity(0.35),
                                                    ),
                                                  ),
                                                  child: Text(
                                                    'Reason: $proofRejectionReason',
                                                    style: const TextStyle(
                                                      color: Color(0xFFFF4655),
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      fontSize: 12,
                                                      height: 1.3,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                              const SizedBox(height: 5),
                                              Text(
                                                isSinglePlayerSlot
                                                    ? 'Please follow the checklist below and upload a clear winning screenshot.'
                                                    : 'Your team may now follow the checklist below and submit a new winning screenshot.',
                                                style: TextStyle(
                                                  color: textSec,
                                                  fontSize: 11.5,
                                                  height: 1.35,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: cardSec,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: isDark
                                          ? const Color(0xFF38BDF8)
                                              .withOpacity(0.3)
                                          : const Color(0xFF0284C7)
                                              .withOpacity(0.2),
                                    ),
                                  ),
                                  child: Column(
                                    children: [
                                      Icon(
                                        Icons.cloud_upload_outlined,
                                        color: accentSky,
                                        size: 36,
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        isProofRejected
                                            ? 'Re-Submit Winning Match Screenshot'
                                            : 'Submit Winning Match Screenshot',
                                        style: TextStyle(
                                          color: textPri,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13.5,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        isSinglePlayerSlot
                                            ? 'Upload your clear final match result screenshot to verify your win and claim rewards.'
                                            : 'Only one proof submission is needed per winning team. Once any member of your team uploads the winning screenshot, all teammates will see the submitted status.',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          color: textSec,
                                          fontSize: 11.5,
                                          height: 1.35,
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      WinProofGuidelinesCard(
                                        matchFormat: mode,
                                      ),
                                      const SizedBox(height: 12),
                                      SizedBox(
                                        width: double.infinity,
                                        child: ElevatedButton.icon(
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor:
                                                const Color(0xFF00B4D8),
                                            foregroundColor: Colors.white,
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 12,
                                            ),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            elevation: 2,
                                          ),
                                          icon: _isUploadingProof
                                              ? const SizedBox(
                                                  width: 16,
                                                  height: 16,
                                                  child:
                                                      CircularProgressIndicator(
                                                    color: Colors.white,
                                                    strokeWidth: 2,
                                                  ),
                                                )
                                              : const Icon(
                                                  Icons
                                                      .add_photo_alternate_rounded,
                                                  size: 18,
                                                ),
                                          label: Text(
                                            _isUploadingProof
                                                ? 'Uploading Proof...'
                                                : (isProofRejected
                                                    ? 'Re-Upload Win Proof 📸'
                                                    : 'Upload Win Proof 📸'),
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 13,
                                            ),
                                          ),
                                          onPressed: _isUploadingProof
                                              ? null
                                              : _pickAndUploadProof,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                        ] else ...[
                          // Case 4: UPCOMING or Cancelled -> Locked State (No "PENDING PROOF" or active upload button!)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: cardBg,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: borderCol),
                              boxShadow: isDark
                                  ? null
                                  : [
                                      BoxShadow(
                                        color: Colors.black.withOpacity(0.04),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        'Match Result & Win Proof',
                                        style: TextStyle(
                                          color: textPri,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 15,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: (isCancelledUnder2
                                                ? const Color(0xFFFF4655)
                                                : const Color(0xFFFFD700))
                                            .withOpacity(0.14),
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: (isCancelledUnder2
                                                  ? const Color(0xFFFF4655)
                                                  : const Color(0xFFFFD700))
                                              .withOpacity(0.5),
                                        ),
                                      ),
                                      child: Text(
                                        isCancelledUnder2
                                            ? 'MATCH CANCELLED'
                                            : isMatchActiveOrStarted
                                                ? 'LIVE • UNLOCKS IN ${minsUntilWinProofUnlock}M'
                                                : 'LOCKED • UPCOMING',
                                        style: TextStyle(
                                          color: isCancelledUnder2
                                              ? const Color(0xFFFF4655)
                                              : (isDark
                                                  ? const Color(0xFFFFD700)
                                                  : const Color(0xFFB45309)),
                                          fontWeight: FontWeight.bold,
                                          fontSize: 10,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: cardSec,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: borderCol),
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.all(10),
                                        decoration: BoxDecoration(
                                          color: (isCancelledUnder2
                                                  ? const Color(0xFFFF4655)
                                                  : const Color(0xFFFF8A00))
                                              .withOpacity(0.12),
                                          shape: BoxShape.circle,
                                        ),
                                        child: Icon(
                                          isCancelledUnder2
                                              ? Icons.cancel_outlined
                                              : Icons.lock_clock_rounded,
                                          color: isCancelledUnder2
                                              ? const Color(0xFFFF4655)
                                              : const Color(0xFFFF8A00),
                                          size: 22,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              isCancelledUnder2
                                                  ? 'Tournament Cancelled (< 2 Squads Joined)'
                                                  : isMatchActiveOrStarted
                                                      ? 'Match In Progress • Win Proof Unlocks in $minsUntilWinProofUnlock min'
                                                      : 'Win Proof Unlocks 20 Minutes After Match Start',
                                              style: TextStyle(
                                                color: textPri,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 13.5,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              isCancelledUnder2
                                                  ? (entryFeeCoins > 0
                                                      ? 'This tournament did not reach the minimum 2 squads requirement before entry lock. Your entry fee has been auto-refunded to your G-Coins Wallet.'
                                                      : 'This tournament did not reach the minimum 2 squads requirement before entry lock.')
                                                  : isMatchActiveOrStarted
                                                      ? 'The match has started ($formattedDate). Win Proof submission will unlock automatically at $formattedProofUnlockTime (20 minutes after match start) without waiting for a game-server signal.'
                                                      : 'Scheduled for $formattedDate. Room ID & Password are shared 10–15m before start, entries lock 2–3m before start, and Win Proof submission unlocks automatically 20 minutes after match start ($formattedProofUnlockTime).',
                                              style: TextStyle(
                                                color: textSec,
                                                fontSize: 11.5,
                                                height: 1.35,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                        ],

                        // 4. Registered Squads
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: cardBg,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: borderCol),
                            boxShadow: isDark
                                ? null
                                : [
                                    BoxShadow(
                                      color: Colors.black.withOpacity(0.04),
                                      blurRadius: 8,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          isDuel1v1
                                              ? 'Registered Competitors (1v1)'
                                              : (isSinglePlayerSlot
                                                  ? 'Registered Players'
                                                  : 'Registered Squads'),
                                          style: TextStyle(
                                            color: textPri,
                                            fontWeight: FontWeight.w900,
                                            fontSize: 15,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          'Min 2 required to start • Max $maxTeams ($maxSlotsHelperText)',
                                          style: TextStyle(
                                            color: textSec,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: accentGreen.withOpacity(0.12),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: accentGreen.withOpacity(0.4),
                                      ),
                                    ),
                                    child: Text(
                                      '$currentTeams / $maxTeams',
                                      style: TextStyle(
                                        color: accentGreen,
                                        fontWeight: FontWeight.w900,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              if (_registrations.isEmpty) ...[
                                if (isTournamentCompleted &&
                                    _winnerTeamName != null &&
                                    _winnerTeamName!.isNotEmpty) ...[
                                  _buildSquadItem(
                                    index: 1,
                                    name: _winnerTeamName!,
                                    slotNumber: 1,
                                    isWinner: true,
                                    teamId: _tournament?['winner_team_id']
                                            ?.toString() ??
                                        '',
                                    isDark: isDark,
                                  ),
                                ] else ...[
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 18,
                                      horizontal: 12,
                                    ),
                                    decoration: BoxDecoration(
                                      color: cardSec,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: borderCol),
                                    ),
                                    child: Column(
                                      children: [
                                        Icon(
                                          isSinglePlayerSlot
                                              ? Icons.person_outline_rounded
                                              : Icons.groups_outlined,
                                          color: textSec,
                                          size: 32,
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          isSinglePlayerSlot
                                              ? 'No registered players yet (0 / $maxTeams)'
                                              : 'No registered squads yet (0 / $maxTeams)',
                                          style: TextStyle(
                                            color: textPri,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 13,
                                          ),
                                          textAlign: TextAlign.center,
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          isRegistrationOpen
                                              ? (isSinglePlayerSlot
                                                  ? 'Be the first competitor to claim Slot #1! At least 2 players are needed before the 2–3 minute entry lock.'
                                                  : 'Be the first squad to claim Slot #1! At least 2 squads are needed before the 2–3 minute entry lock.')
                                              : 'Registration is closed for this tournament.',
                                          style: TextStyle(
                                            color: textSec,
                                            fontSize: 11.5,
                                          ),
                                          textAlign: TextAlign.center,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ] else ...[
                                ..._registrations.asMap().entries.map((entry) {
                                  final idx = entry.key + 1;
                                  final reg = entry.value;
                                  final teamObj =
                                      reg['teams'] as Map<String, dynamic>?;
                                  final teamName = isSinglePlayerSlot
                                      ? ((reg['player_name'] ?? '')
                                              .toString()
                                              .trim()
                                              .isNotEmpty
                                          ? reg['player_name'].toString().trim()
                                          : (teamObj?['name']?.toString() ??
                                              reg['team_name']?.toString() ??
                                              'Player #$idx'))
                                      : (teamObj?['name']?.toString() ??
                                          reg['team_name']?.toString() ??
                                          'Squad #$idx');
                                  final slotNum = reg['slot_number'] ?? idx;
                                  final teamId =
                                      reg['team_id']?.toString() ?? '';
                                  final isWinner = isTournamentCompleted &&
                                      ((teamId.isNotEmpty &&
                                              (_idsMatch(
                                                      teamId,
                                                      _tournament?[
                                                              'winner_team_id']
                                                          ?.toString()) ||
                                                  _idsMatch(
                                                      teamId,
                                                      _tournament?[
                                                              'proof_team_id']
                                                          ?.toString()))) ||
                                          (_winnerTeamName != null &&
                                              teamName.toLowerCase().trim() ==
                                                  _winnerTeamName!
                                                      .toLowerCase()
                                                      .trim()));
                                  final regLeader =
                                      (reg['leader_id'] ?? reg['user_id'] ?? '')
                                          .toString()
                                          .trim();
                                  final bool isMyRegisteredSquad =
                                      isSinglePlayerSlot
                                          ? (currentUid.isNotEmpty &&
                                              _idsMatch(regLeader, currentUid))
                                          : ((currentUid.isNotEmpty &&
                                                  _idsMatch(
                                                      regLeader, currentUid)) ||
                                              ((_myTeamId ?? '').isNotEmpty &&
                                                  _idsMatch(
                                                      teamId, _myTeamId)));
                                  final isLostSquad = isTournamentCompleted &&
                                      hasValidWinner &&
                                      !isWinner &&
                                      isUserInLosingTeam &&
                                      isMyRegisteredSquad;

                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: _buildSquadItem(
                                      index: idx,
                                      name: teamName,
                                      slotNumber: slotNum,
                                      isWinner: isWinner,
                                      isLoser: isLostSquad,
                                      teamId: teamId,
                                      isDark: isDark,
                                    ),
                                  );
                                }),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                      ],
                    ),
                  ),
                ),
        );
      },
    ),
    );
  }

  Widget _buildGridItem({
    required IconData icon,
    IconData? fallbackIcon,
    required String label,
    required String value,
    String? subValue,
    required bool isDark,
  }) {
    final effectiveIcon = fallbackIcon ?? icon;
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: ThemeService.cardSecondary,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: ThemeService.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  effectiveIcon,
                  size: 14,
                  color: isDark
                      ? const Color(0xFF38BDF8)
                      : const Color(0xFF0284C7),
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    height: 1.25,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            value,
            style: TextStyle(
              color: ThemeService.textPrimary,
              fontWeight: FontWeight.w900,
              fontSize: 13.5,
              height: 1.2,
            ),
          ),
          if (subValue != null && subValue.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              subValue,
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 10.5,
                fontWeight: FontWeight.w500,
                height: 1.25,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSquadItem({
    required int index,
    required String name,
    required dynamic slotNumber,
    bool isWinner = false,
    bool isLoser = false,
    String? teamId,
    required bool isDark,
  }) {
    final cardColor = isWinner
        ? (isDark
            ? const Color(0xFFFFD700).withOpacity(0.12)
            : const Color(0xFFFFF9C4))
        : isLoser
            ? const Color(0xFFFF4655).withOpacity(isDark ? 0.08 : 0.06)
            : ThemeService.cardSecondary;
    final borderColor = isWinner
        ? const Color(0xFFFFD700)
        : isLoser
            ? const Color(0xFFFF4655).withOpacity(0.45)
            : ThemeService.border;
    final nameColor = isWinner
        ? (isDark ? const Color(0xFFFFD700) : const Color(0xFFB45309))
        : ThemeService.textPrimary;

    return InkWell(
      onTap: teamId != null && teamId.isNotEmpty
          ? () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => TeamProfileScreen(teamId: teamId),
                ),
              )
          : null,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: borderColor),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFF00FF88).withOpacity(0.15),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                '#$index',
                style: TextStyle(
                  color: isDark
                      ? const Color(0xFF00FF88)
                      : const Color(0xFF00A855),
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      name,
                      style: TextStyle(
                        color: nameColor,
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (isWinner) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFD700).withOpacity(0.2),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: const Text(
                        'WINNER',
                        style: TextStyle(
                          color: Color(0xFFFFD700),
                          fontSize: 9.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ] else if (isLoser) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF4655).withOpacity(0.18),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: const Text(
                        'YOU LOST',
                        style: TextStyle(
                          color: Color(0xFFFF4655),
                          fontSize: 9.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Text(
              'Slot: #$slotNumber',
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 11.5,
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              Icons.shield_outlined,
              size: 16,
              color: ThemeService.textSecondary.withOpacity(0.5),
            ),
          ],
        ),
      ),
    );
  }
}
