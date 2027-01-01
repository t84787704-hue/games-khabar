// ===============================================================================
// CLEAN TOURNAMENT MANAGEMENT TAB — Single View with Floating/Bottom Create Button
// ===============================================================================

import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../../models/tournament_prize_distribution.dart';
import '../../services/supabase_service.dart';
import '../../services/team_service.dart';
import '../../services/theme_service.dart';
import '../../services/tournament_ad_gate_service.dart';
import '../../services/tournament_entry_payment_service.dart';
import '../../services/tournament_host_service.dart';
import '../../widgets/tournament_prize_distribution_widgets.dart';
import 'admin_result_settlement_screen.dart';
import '../tournament_bracket_screen.dart';
import '../tournaments_screen.dart';

class AdminTournamentsTab extends StatefulWidget {
  const AdminTournamentsTab({super.key});

  @override
  State<AdminTournamentsTab> createState() => AdminTournamentsTabState();
}

class AdminTournamentsTabState extends State<AdminTournamentsTab> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String _gameFilter = 'All';
  String _sourceFilter = 'All'; // 'All' | 'Official' | 'Hosted'
  List<Map<String, dynamic>> _cachedTournaments = [];
  final Map<String, Map<String, dynamic>> _savedOverridesById = {};
  final Map<String, HostProfileInfo> _hostInfoByUserId = {};
  final Set<String> _requestedHostInfoIds = {};
  bool _isLoadingFallback = false;
  String? _streamErrorNote;

  String get _currentAdminUid =>
      SupabaseService.client.auth.currentUser?.id.trim() ?? '';

  final List<String> _gameList = [
    'Free Fire',
    'PUBG Mobile',
    'Call Of Duty',
    'Clash Royale',
    'Candy Crush',
    'Garena Free Fire Max',
    'Clash of Clans',
    'Minecraft',
    'eFootball',
    'Asphalt 9',
    'Brawl Stars',
    'Stumble Guys',
    'Ludo',
    '8 Ball Pool',
  ];

  final Map<String, List<String>> _gameMaps = {
    'Free Fire': ['Bermuda', 'Purgatory', 'Kalahari', 'Alpine', 'NeXTerra'],
    'Garena Free Fire Max': ['Bermuda', 'Purgatory', 'Kalahari', 'Alpine', 'NeXTerra'],
    'PUBG Mobile': ['Erangel', 'Miramar', 'Sanhok', 'Vikendi', 'Livik', 'Nusa'],
    'Call Of Duty': ['Isolated', 'Blackout', 'Alcatraz', 'Rebirth Island'],
    'Clash Royale': ['Arena 1', 'Arena 5', 'Arena 9', 'Legendary Arena'],
    'Candy Crush': ['Level 1-50', 'Level 51-100', 'Level 101-200', 'Level 201+'],
    'Clash of Clans': ['Home Village', 'Builder Base', 'Clan Capital'],
    'Minecraft': ['Survival World', 'Creative World', 'Skyblock'],
    'eFootball': ['Camp Nou', 'Old Trafford', 'Allianz Stadium', 'San Siro'],
    'Asphalt 9': ['San Francisco', 'Shanghai', 'Cairo', 'Himalayas'],
    'Brawl Stars': ['Gem Grab', 'Brawl Ball', 'Heist', 'Showdown'],
    'Stumble Guys': ['Lost Temple', 'Super Slide', 'Over and Under', 'Rush Hour'],
    'Ludo': ['Classic Board', 'Quick Ludo'],
    '8 Ball Pool': ['London', 'Sydney', 'Moscow', 'Las Vegas'],
  };

  @override
  void initState() {
    super.initState();
    _loadTournamentsFallback();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _isTransientNetworkError(Object error) {
    final lower = error.toString().toLowerCase();
    return lower.contains('connection reset by peer') ||
        lower.contains('socketexception') ||
        lower.contains('clientexception') ||
        lower.contains('connection closed') ||
        lower.contains('connection terminated') ||
        lower.contains('handshakeexception') ||
        lower.contains('timed out') ||
        lower.contains('timeoutexception') ||
        lower.contains('broken pipe');
  }

  String _formatTournamentErrorMessage(Object error) {
    if (_isTransientNetworkError(error)) {
      return 'Network connection was interrupted (Connection reset). Please tap Retry to save again.';
    }
    return 'Could not save tournament: $error';
  }

  Future<T> _runWithNetworkRetry<T>(
    Future<T> Function() action, {
    int maxAttempts = 3,
  }) async {
    Object? lastError;
    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        return await action();
      } catch (e) {
        lastError = e;
        if (!_isTransientNetworkError(e) || attempt >= maxAttempts) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 450 * attempt));
      }
    }
    throw lastError ?? Exception('Request failed');
  }

  Set<String> _extractCreatorIds(Iterable<Map<String, dynamic>> items) {
    final ids = <String>{};
    for (final t in items) {
      for (final key in const ['host_id', 'hosted_by', 'created_by']) {
        final raw = (t[key] ?? '').toString().trim();
        if (raw.isNotEmpty && raw.toLowerCase() != 'null') {
          ids.add(raw);
        }
      }
    }
    return ids;
  }

  void _scheduleHostInfoHydration(List<Map<String, dynamic>> items) {
    final missing = _extractCreatorIds(items)
        .where(
          (id) =>
              !_hostInfoByUserId.containsKey(id) &&
              !_requestedHostInfoIds.contains(id),
        )
        .toList();
    if (missing.isEmpty) return;
    _requestedHostInfoIds.addAll(missing);
    Future.microtask(() async {
      try {
        final fetched = await TournamentHostService.instance
            .fetchHostInfoByUserIds(missing);
        if (mounted && fetched.isNotEmpty) {
          setState(() {
            _hostInfoByUserId.addAll(fetched);
          });
        }
      } catch (_) {}
    });
  }

  HostProfileInfo? _resolveHostProfile(Map<String, dynamic> item) {
    for (final key in const ['host_id', 'hosted_by', 'created_by']) {
      final raw = (item[key] ?? '').toString().trim();
      if (raw.isNotEmpty && _hostInfoByUserId.containsKey(raw)) {
        return _hostInfoByUserId[raw];
      }
    }
    return null;
  }

  /// Determines whether a tournament is a community `Hosted` tournament (true)
  /// or a `Gamers ID Official` tournament (false), with safe fallbacks when
  /// columns are null or missing on legacy rows.
  bool _isHostedTournament(Map<String, dynamic> item) {
    if (item['is_official'] == true) return false;

    for (final key in const [
      'created_by_role',
      'creator_role',
      'host_type',
      'source_type',
    ]) {
      final val = (item[key] ?? '').toString().trim().toLowerCase();
      if (val.isEmpty || val == 'null') continue;
      if (val == TournamentHostService.roleAdmin ||
          val == 'super_admin' ||
          val == 'superadmin' ||
          val == 'owner' ||
          val == 'official' ||
          val == 'gamers_id_official') {
        return false;
      }
      if (val == TournamentHostService.roleTournamentHost ||
          val == 'host' ||
          val == 'hosted' ||
          val == 'community') {
        return true;
      }
    }

    final HostProfileInfo? hostInfo = _resolveHostProfile(item);
    if (hostInfo != null) {
      if (hostInfo.isTournamentHost) return true;
      if (hostInfo.isAdmin) return false;
    }

    final String createdBy = (item['created_by'] ?? '').toString().trim();
    final String hostId = (item['host_id'] ?? '').toString().trim();
    final String hostedBy = (item['hosted_by'] ?? '').toString().trim();

    if (_currentAdminUid.isNotEmpty &&
        (createdBy == _currentAdminUid ||
            (hostId.isNotEmpty && hostId == _currentAdminUid))) {
      return false;
    }

    if (hostedBy.isNotEmpty && hostedBy.toLowerCase() != 'null') {
      return true;
    }

    if (hostId.isNotEmpty && hostId.toLowerCase() != 'null') {
      if (createdBy.isEmpty || hostId != createdBy || hostInfo == null) {
        return true;
      }
    }

    return false;
  }

  ({String displayName, String hostId}) _resolveHostMeta(
    Map<String, dynamic> item,
  ) {
    final HostProfileInfo? hostInfo = _resolveHostProfile(item);
    String name = (hostInfo?.displayName ?? '').trim();
    if (name.isEmpty) {
      for (final key in const [
        'host_name',
        'host_username',
        'creator_name',
        'created_by_name',
      ]) {
        final v = (item[key] ?? '').toString().trim();
        if (v.isNotEmpty && v.toLowerCase() != 'null') {
          name = v;
          break;
        }
      }
    }
    String hostId = '';
    for (final key in const ['host_id', 'hosted_by', 'created_by']) {
      final v = (item[key] ?? '').toString().trim();
      if (v.isNotEmpty && v.toLowerCase() != 'null') {
        hostId = v;
        break;
      }
    }
    return (
      displayName: name.isNotEmpty ? name : 'Tournament Host',
      hostId: hostId,
    );
  }

  Future<void> _loadTournamentsFallback() async {
    if (_isLoadingFallback) return;
    _isLoadingFallback = true;
    try {
      final rows = await _runWithNetworkRetry(
        () => SupabaseService.client
            .from('tournaments')
            .select()
            .order('created_at', ascending: false),
      );
      final parsedRows = List<Map<String, dynamic>>.from(
        rows.map((e) => Map<String, dynamic>.from(e)),
      );
      _requestedHostInfoIds.clear();
      if (mounted) {
        setState(() {
          _cachedTournaments = parsedRows;
          _streamErrorNote = null;
        });
      }
      final ids = _extractCreatorIds(parsedRows);
      if (ids.isNotEmpty) {
        _requestedHostInfoIds.addAll(ids);
        final fetched = await TournamentHostService.instance
            .fetchHostInfoByUserIds(ids, forceRefresh: true);
        if (mounted && fetched.isNotEmpty) {
          setState(() {
            _hostInfoByUserId.addAll(fetched);
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _streamErrorNote = _formatTournamentErrorMessage(e);
        });
      }
    } finally {
      _isLoadingFallback = false;
    }
  }

  Future<void> _confirmDeleteTournament(String id, String title) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Color(0xFFFF4655)),
            const SizedBox(width: 8),
            Text('Delete Tournament?', style: TextStyle(color: ThemeService.textPrimary, fontSize: 16, fontWeight: FontWeight.bold)),
          ],
        ),
        content: Text(
          'Are you sure you want to delete "$title"? This action cannot be undone.',
          style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: ThemeService.textSecondary)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            child: const Text('Delete', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final existingTourn = _cachedTournaments.firstWhere(
        (t) => t['id']?.toString() == id,
        orElse: () => <String, dynamic>{},
      );
      final String proofUrl = (existingTourn['proof_url'] ??
              existingTourn['win_proof_url'] ??
              existingTourn['proof_image_url'] ??
              '')
          .toString()
          .trim();
      if (proofUrl.isNotEmpty) {
        try {
          await SupabaseService.deleteProofImageFromStorage(proofUrl);
        } catch (_) {}
      }

      await _runWithNetworkRetry(
        () => SupabaseService.client.from('tournaments').delete().eq('id', id),
      );
      TournamentsScreen.invalidateCache();
      if (mounted) {
        setState(() {
          _cachedTournaments.removeWhere((t) => t['id']?.toString() == id);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Tournament deleted successfully! 🗑️'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_formatTournamentErrorMessage(e)),
            backgroundColor: const Color(0xFFFF4655),
            action: SnackBarAction(
              label: 'Retry',
              textColor: Colors.white,
              onPressed: () => _confirmDeleteTournament(id, title),
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openCreateEditTournamentModal(
          initialGame: _gameFilter != 'All' ? _gameFilter : null,
        ),
        backgroundColor: const Color(0xFF00FF88),
        foregroundColor: const Color(0xFF0B0F14),
        icon: const Icon(Icons.add_rounded, size: 20, color: Color(0xFF0B0F14)),
        label: const Text(
          'Create Tournament',
          style: TextStyle(
            color: Color(0xFF0B0F14),
            fontWeight: FontWeight.w900,
            fontSize: 13,
          ),
        ),
      ),
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            color: ThemeService.bg,
            child: Column(
              children: [
                TextField(
                  controller: _searchController,
                  onChanged: (val) => setState(() => _searchQuery = val.trim().toLowerCase()),
                  style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'Search tournaments by title...',
                    hintStyle: TextStyle(color: ThemeService.textSecondary, fontSize: 12.5),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      color: isDark ? const Color(0xFF00FF88) : const Color(0xFF047857),
                      size: 18,
                    ),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 16),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _searchQuery = '');
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: ThemeService.card,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: ThemeService.border)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: ThemeService.border)),
                  ),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final g in ['All', ..._gameList]) ...[
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(g),
                            selected: _gameFilter == g,
                            onSelected: (selected) {
                              if (selected) setState(() => _gameFilter = g);
                            },
                            selectedColor: const Color(0xFF00FF88),
                            backgroundColor: ThemeService.card,
                            labelStyle: TextStyle(
                              color: _gameFilter == g ? const Color(0xFF0B0F14) : ThemeService.textPrimary,
                              fontWeight: FontWeight.bold,
                              fontSize: 11.5,
                            ),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: StreamBuilder<List<Map<String, dynamic>>>(
              stream: SupabaseService.client
                  .from('tournaments')
                  .stream(primaryKey: ['id'])
                  .order('created_at', ascending: false),
              builder: (context, snapshot) {
                if (snapshot.hasData && snapshot.data != null) {
                  _cachedTournaments = snapshot.data!;
                } else if (snapshot.hasError && _cachedTournaments.isEmpty && !_isLoadingFallback) {
                  Future.microtask(_loadTournamentsFallback);
                }

                if ((snapshot.connectionState == ConnectionState.waiting &&
                        !snapshot.hasData &&
                        _cachedTournaments.isEmpty) ||
                    (_isLoadingFallback && _cachedTournaments.isEmpty)) {
                  return const Center(
                    child: CircularProgressIndicator(color: Color(0xFF00FF88)),
                  );
                }

                final rawList = snapshot.data ?? _cachedTournaments;
                final list = rawList.map((row) {
                  final rowId = (row['id'] ?? '').toString().trim();
                  final override =
                      rowId.isNotEmpty ? _savedOverridesById[rowId] : null;
                  if (override == null) return row;
                  final rowUpdated =
                      DateTime.tryParse((row['updated_at'] ?? '').toString());
                  final overrideUpdated = DateTime.tryParse(
                    (override['updated_at'] ?? '').toString(),
                  );
                  if (overrideUpdated != null &&
                      (rowUpdated == null ||
                          rowUpdated.isBefore(overrideUpdated))) {
                    return <String, dynamic>{...row, ...override};
                  }
                  return row;
                }).toList();

                _scheduleHostInfoHydration(list);

                final baseFiltered = list.where((item) {
                  final game = (item['game_name'] ?? '').toString();
                  final title = (item['title'] ?? '').toString().toLowerCase();

                  if (_gameFilter != 'All' &&
                      !game.toLowerCase().contains(_gameFilter.toLowerCase())) {
                    return false;
                  }
                  if (_searchQuery.isNotEmpty && !title.contains(_searchQuery)) {
                    return false;
                  }
                  return true;
                }).toList();

                int officialCount = 0;
                int hostedCount = 0;
                for (final item in baseFiltered) {
                  if (_isHostedTournament(item)) {
                    hostedCount++;
                  } else {
                    officialCount++;
                  }
                }

                final filtered = baseFiltered.where((item) {
                  if (_sourceFilter == 'Official') {
                    return !_isHostedTournament(item);
                  }
                  if (_sourceFilter == 'Hosted') {
                    return _isHostedTournament(item);
                  }
                  return true;
                }).toList();

                return Column(
                  children: [
                    _buildSourceFilterBar(
                      isDark: isDark,
                      allCount: baseFiltered.length,
                      officialCount: officialCount,
                      hostedCount: hostedCount,
                    ),
                    Expanded(
                      child: filtered.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(32),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(20),
                                      decoration: BoxDecoration(
                                        color: ThemeService.card,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: ThemeService.border,
                                        ),
                                      ),
                                      child: Icon(
                                        _sourceFilter == 'Hosted'
                                            ? Icons.shield_outlined
                                            : Icons.emoji_events_outlined,
                                        color: _sourceFilter == 'Hosted'
                                            ? const Color(0xFFA855F7)
                                            : (isDark
                                                ? const Color(0xFFFFD700)
                                                : const Color(0xFFD97706)),
                                        size: 48,
                                      ),
                                    ),
                                    const SizedBox(height: 16),
                                    Text(
                                      _streamErrorNote != null
                                          ? 'Connection Interrupted'
                                          : (_sourceFilter == 'Official'
                                              ? 'No Official Tournaments Found'
                                              : _sourceFilter == 'Hosted'
                                                  ? 'No Hosted Tournaments Found'
                                                  : 'No Tournaments Found'),
                                      style: TextStyle(
                                        color: ThemeService.textPrimary,
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      _streamErrorNote ??
                                          (_sourceFilter == 'Hosted'
                                              ? 'Community-hosted tournaments matching your filters will appear here.'
                                              : 'Tap the "Create Tournament" button below to launch a new match!'),
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: ThemeService.textSecondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                    if (_streamErrorNote != null) ...[
                                      const SizedBox(height: 12),
                                      ElevatedButton.icon(
                                        onPressed: _loadTournamentsFallback,
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor:
                                              const Color(0xFF00FF88),
                                          foregroundColor: Colors.black,
                                        ),
                                        icon: const Icon(
                                          Icons.refresh_rounded,
                                          size: 16,
                                          color: Colors.black,
                                        ),
                                        label: const Text(
                                          'Retry Connection',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            )
                          : RefreshIndicator(
                              color: const Color(0xFF00FF88),
                              onRefresh: _loadTournamentsFallback,
                              child: ListView.separated(
                                padding:
                                    const EdgeInsets.fromLTRB(16, 8, 16, 80),
                                itemCount: filtered.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(height: 12),
                                itemBuilder: (context, index) {
                                  return _buildTournamentCard(filtered[index]);
                                },
                              ),
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSourceFilterBar({
    required bool isDark,
    required int allCount,
    required int officialCount,
    required int hostedCount,
  }) {
    final Color officialAccent =
        isDark ? const Color(0xFF00FF88) : const Color(0xFF047857);
    const Color hostedAccent = Color(0xFFA855F7);

    Widget buildSegment({
      required String keyValue,
      required String label,
      required int count,
      required Color accent,
      IconData? icon,
    }) {
      final bool selected = _sourceFilter == keyValue;
      return Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: () {
            if (_sourceFilter != keyValue) {
              setState(() => _sourceFilter = keyValue);
            }
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            decoration: BoxDecoration(
              color: selected ? ThemeService.card : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
              border: selected
                  ? Border.all(color: accent.withOpacity(0.5))
                  : null,
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: Colors.black.withOpacity(isDark ? 0.25 : 0.06),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: 13.5,
                    color: selected ? accent : accent.withOpacity(0.75),
                  ),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(
                    '$label ($count)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected
                          ? ThemeService.textPrimary
                          : ThemeService.textSecondary,
                      fontSize: 11.5,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: ThemeService.cardSecondary,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: ThemeService.border),
        ),
        child: Row(
          children: [
            buildSegment(
              keyValue: 'All',
              label: 'All',
              count: allCount,
              accent: officialAccent,
            ),
            buildSegment(
              keyValue: 'Official',
              label: 'Official',
              count: officialCount,
              accent: officialAccent,
              icon: Icons.verified_rounded,
            ),
            buildSegment(
              keyValue: 'Hosted',
              label: 'Hosted',
              count: hostedCount,
              accent: hostedAccent,
              icon: Icons.shield_rounded,
            ),
          ],
        ),
      ),
    );
  }

  String _getFormatSlotMeaning(String format) {
    if (TeamService.isDuel1v1Format(format)) {
      return '1 Slot = 1 Player (1v1 Duel)';
    }
    final lower = format.trim().toLowerCase();
    if (lower == 'solo') {
      return '1 Slot = 1 Player';
    } else if (lower == 'duo') {
      return '1 Slot = 1 Team (2 players)';
    } else if (lower.contains('single')) {
      return '1 Slot = 1 Team/Entry in a single match room';
    } else {
      return '1 Slot = 1 Team (4 players)';
    }
  }

  String _getMaxSlotsHelperText(String format, int maxSlots) {
    if (TeamService.isDuel1v1Format(format)) {
      return 'Locked: 2 Competitors • 1v1 (1 Player/Slot)';
    }
    final safeSlots = maxSlots > 0 ? maxSlots : 1;
    final lower = format.trim().toLowerCase();
    if (lower == 'solo') {
      return '$safeSlots ${safeSlots == 1 ? 'Player' : 'Players'} • 1 Slot = 1 Player';
    } else if (lower == 'duo') {
      return '$safeSlots ${safeSlots == 1 ? 'Team' : 'Teams'} • up to ${safeSlots * 2} players';
    } else if (lower.contains('single')) {
      return '$safeSlots ${safeSlots == 1 ? 'Team/Entry' : 'Teams/Entries'} • 1 Slot = 1 Team/Entry in a single match room';
    } else {
      return '$safeSlots ${safeSlots == 1 ? 'Team' : 'Teams'} • up to ${safeSlots * 4} players';
    }
  }

  Widget _buildTournamentCard(Map<String, dynamic> data) {
    final bool isDark = ThemeService.isDarkMode;
    final Color greenText = isDark ? const Color(0xFF00FF88) : const Color(0xFF065F46);
    final Color greenBg =
        isDark ? const Color(0xFF00FF88).withOpacity(0.12) : const Color(0xFFD1FAE5);
    final Color greenBorder =
        isDark ? const Color(0xFF00FF88).withOpacity(0.3) : const Color(0xFF059669);
    final Color goldText = isDark ? const Color(0xFFFFD700) : const Color(0xFFB45309);
    final Color blueText = isDark ? const Color(0xFF38BDF8) : const Color(0xFF0369A1);

    final id = data['id']?.toString() ?? '';
    final title = (data['title'] ?? data['name'] ?? 'Untitled Tournament').toString();
    final game = (data['game_name'] ?? data['game'] ?? 'BGMI').toString();
    final format = TeamService.resolveTournamentFormat(data);
    final prizePool = data['prize_pool'] ?? data['prize'] ?? '1000';
    final entryFee = data['entry_fee'] ?? 'Free';
    final int maxSlots = TeamService.resolveMaxSlotsForTournament(
      data,
      formatOverride: format,
    );
    final int joinedSlots = int.tryParse((data['joined_teams_count'] ?? data['teams_joined'] ?? data['current_teams'] ?? 0).toString()) ?? 0;
    final status = (data['status'] ?? 'upcoming').toString().toLowerCase();
    final roomId = (data['room_id'] ?? '').toString();
    final roomPass = (data['room_password'] ?? '').toString();

    DateTime? matchDateTime;
    DateTime? matchTimeUtc;
    if (data['match_time'] != null) {
      final parsed = DateTime.tryParse(data['match_time'].toString());
      matchTimeUtc = parsed?.toUtc();
      matchDateTime = parsed?.toLocal();
    }

    final formattedDate = matchDateTime != null
        ? DateFormat('dd MMM yyyy, hh:mm a').format(matchDateTime)
        : (data['date_str']?.toString() ?? 'TBA');

    final String entryFeeStr = entryFee.toString().trim().toLowerCase();
    final int entryFeeCoins = (entryFeeStr.isEmpty ||
            entryFeeStr == 'free' ||
            entryFeeStr == '0' ||
            entryFeeStr.contains('free'))
        ? 0
        : (int.tryParse(
                RegExp(r'\d+').firstMatch(entryFeeStr)?.group(0) ?? '0') ??
            0);

    final bool isFull = joinedSlots >= maxSlots && maxSlots > 0;
    final bool isWithin15Mins = matchTimeUtc != null &&
        !DateTime.now()
            .toUtc()
            .isBefore(matchTimeUtc.subtract(const Duration(minutes: 3)));
    final bool isEntryLocked = isFull || isWithin15Mins;
    final bool isCancelledUnder2 = (status != 'completed' &&
            isWithin15Mins &&
            roomId.isEmpty &&
            joinedSlots < 2 &&
            (status == 'cancelled' || joinedSlots < 2)) ||
        (matchTimeUtc == null && status == 'cancelled');

    Color statusColor = blueText;
    String statusText = 'UPCOMING';
    if (status == 'completed') {
      statusColor = greenText;
      statusText = 'COMPLETED ✓';
    } else if (isCancelledUnder2) {
      statusColor = const Color(0xFFFF4655);
      statusText =
          entryFeeCoins > 0 ? 'CANCELLED (REFUNDED)' : 'CANCELLED (< 2 TEAMS)';
    } else if (status == 'live') {
      statusColor = const Color(0xFFFF4655);
      statusText = 'LIVE 🔴';
    } else if (isFull) {
      statusColor = const Color(0xFFFF8A00);
      statusText = 'SLOTS FULL 🔒';
    } else if (isWithin15Mins && joinedSlots >= 2) {
      statusColor = const Color(0xFFFF8A00);
      statusText = 'ENTRY LOCKED 🔒';
    }

    final String slotCapacityHelper = _getMaxSlotsHelperText(format, maxSlots);

    final bool isWeeklyReward = TeamService.isWeeklyRewardTournament(data);
    final int effectiveEntryFeeCoins =
        TeamService.parseTournamentEntryFeeTotal(data);
    final bool isSoloOrSinglePlayer =
        TeamService.isSoloTournament(data, formatOverride: format);
    final String rawRewardDisplayLabel =
        TeamService.getTournamentRewardDisplayLabel(
      data,
      compact: true,
      formatOverride: format,
    );
    final String rewardDisplayLabel = (isSoloOrSinglePlayer &&
            rawRewardDisplayLabel.toLowerCase().contains('leaderboard'))
        ? ''
        : rawRewardDisplayLabel;
    final String feeDisplayLabel =
        TeamService.getTournamentEntryFeeDisplayLabel(data, compact: true);
    final int requiredAdsToJoin =
        TournamentAdGateService.resolveRequiredAdsToJoin(data);
    final bool isHosted = _isHostedTournament(data);
    final hostMeta = isHosted ? _resolveHostMeta(data) : null;
    final String shortHostId = (hostMeta != null && hostMeta.hostId.length > 10)
        ? '${hostMeta.hostId.substring(0, 8)}…'
        : (hostMeta?.hostId ?? '');

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: status == 'live' || isCancelledUnder2
              ? const Color(0xFFFF4655).withOpacity(0.5)
              : isWeeklyReward
                  ? const Color(0xFFFFB800).withOpacity(0.55)
                  : isHosted
                      ? const Color(0xFFA855F7).withOpacity(0.45)
                      : ThemeService.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 115),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: greenBg,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: greenBorder),
                  ),
                  child: Text(
                    game,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: greenText,
                      fontWeight: FontWeight.w900,
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: isWeeklyReward
                          ? const Color(0xFFFFB800).withOpacity(0.16)
                          : ThemeService.cardSecondary,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: isWeeklyReward
                            ? const Color(0xFFFFB800).withOpacity(0.55)
                            : ThemeService.border,
                      ),
                    ),
                    child: Text(
                      isWeeklyReward
                          ? 'REWARD TOURNAMENT • $format'
                          : 'REGULAR / DAILY • $format',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isWeeklyReward ? goldText : ThemeService.textSecondary,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: statusColor.withOpacity(0.45)),
                ),
                child: Text(
                  statusText,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!isHosted)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8.5,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF00FF88).withOpacity(0.12)
                        : const Color(0xFFECFDF5),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: isDark
                          ? const Color(0xFF00FF88).withOpacity(0.4)
                          : const Color(0xFF6EE7B7),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.verified_rounded,
                        size: 12.5,
                        color: isDark
                            ? const Color(0xFF00FF88)
                            : const Color(0xFF047857),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Gamers ID Official',
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFF00FF88)
                              : const Color(0xFF047857),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                )
              else ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8.5,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF7C3AED).withOpacity(0.18)
                        : const Color(0xFFF3E8FF),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: isDark
                          ? const Color(0xFFA855F7).withOpacity(0.5)
                          : const Color(0xFFC084FC),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.shield_rounded,
                        size: 12.5,
                        color: Color(0xFFA855F7),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Hosted',
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFFE9D5FF)
                              : const Color(0xFF6B21A8),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                ),
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: (hostMeta?.hostId.isNotEmpty ?? false)
                      ? () {
                          Clipboard.setData(
                            ClipboardData(text: hostMeta!.hostId),
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Host ID copied: ${hostMeta.hostId}',
                              ),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        }
                      : null,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 240),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8.5,
                        vertical: 3.5,
                      ),
                      decoration: BoxDecoration(
                        color: ThemeService.cardSecondary,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: ThemeService.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.person_rounded,
                            size: 12,
                            color: ThemeService.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              shortHostId.isNotEmpty
                                  ? '${hostMeta!.displayName} • $shortHostId'
                                  : hostMeta!.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (shortHostId.isNotEmpty) ...[
                            const SizedBox(width: 4),
                            Icon(
                              Icons.copy_rounded,
                              size: 11,
                              color: ThemeService.textSecondary,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Text(title, style: TextStyle(color: ThemeService.textPrimary, fontSize: 15, fontWeight: FontWeight.w900)),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(Icons.calendar_today_rounded, size: 13, color: ThemeService.textSecondary),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  '$formattedDate • ${isEntryLocked ? "Entry Locked" : "Room 10–15m • Locks 2–3m before • Win Proof +20m"}',
                  style: TextStyle(color: ThemeService.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (rewardDisplayLabel.isNotEmpty) ...[
            Row(
              children: [
                Text(
                  isWeeklyReward ? '💎 Reward: ' : '🏆 Reward: ',
                  style: TextStyle(color: ThemeService.textSecondary, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                Expanded(
                  child: Text(
                    rewardDisplayLabel,
                    style: TextStyle(
                      color: isWeeklyReward ? goldText : greenText,
                      fontWeight: FontWeight.w900,
                      fontSize: 11.5,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text('Slots: $joinedSlots/$maxSlots', style: TextStyle(color: blueText, fontWeight: FontWeight.w900, fontSize: 12)),
              ],
            ),
            const SizedBox(height: 4),
          ],
          Row(
            children: [
              Text('🎟️ Entry: ', style: TextStyle(color: ThemeService.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w600)),
              Expanded(
                child: Text(
                  feeDisplayLabel,
                  style: TextStyle(
                    color: isWeeklyReward ? goldText : ThemeService.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 11.5,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (rewardDisplayLabel.isEmpty) ...[
                const SizedBox(width: 8),
                Text('Slots: $joinedSlots/$maxSlots', style: TextStyle(color: blueText, fontWeight: FontWeight.w900, fontSize: 12)),
              ],
            ],
          ),
          if (!isWeeklyReward && requiredAdsToJoin > 0) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: const Color(0xFF38BDF8).withOpacity(0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: const Color(0xFF38BDF8).withOpacity(0.42),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.ondemand_video_rounded,
                    size: 14,
                    color: blueText,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'Ad-Gate Active: Watch $requiredAdsToJoin ${requiredAdsToJoin == 1 ? 'Ad' : 'Ads'} to Join',
                      style: TextStyle(
                        color: blueText,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 4),
          Text(
            '$slotCapacityHelper • Min 2 slots required${effectiveEntryFeeCoins > 0 ? " (auto-refund if <2)" : ""}',
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (TeamService.parseTournamentCustomBanner(data).isNotEmpty) ...[
            const SizedBox(height: 8),
            Builder(
              builder: (context) {
                final String customBannerText =
                    TeamService.parseTournamentCustomBanner(data);
                final bool isBannerRtl =
                    TeamService.containsRtlScript(customBannerText);
                final Color bannerAccent = isDark
                    ? const Color(0xFFFFC107)
                    : const Color(0xFFB45309);
                return Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: bannerAccent.withOpacity(isDark ? 0.14 : 0.10),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: bannerAccent.withOpacity(0.55)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.campaign_rounded, size: 15, color: bannerAccent),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Directionality(
                          textDirection: isBannerRtl
                              ? ui.TextDirection.rtl
                              : ui.TextDirection.ltr,
                          child: Text(
                            customBannerText,
                            textAlign:
                                isBannerRtl ? TextAlign.right : TextAlign.left,
                            style: TextStyle(
                              color: isDark
                                  ? const Color(0xFFFFE082)
                                  : const Color(0xFF78350F),
                              fontSize: isBannerRtl ? 11.8 : 11.4,
                              fontWeight: FontWeight.w800,
                              height: isBannerRtl ? 1.45 : 1.3,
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
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: greenBg.withOpacity(isDark ? 0.65 : 0.75),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: greenBorder.withOpacity(0.6)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.emoji_events_rounded, size: 14, color: greenText),
                const SizedBox(width: 6),
                Expanded(
                  child: Builder(
                    builder: (context) {
                      final String displayRules =
                          TeamService.resolveTournamentDisplayRules(data);
                      final bool isRtl =
                          TeamService.containsRtlScript(displayRules);
                      return Directionality(
                        textDirection: isRtl
                            ? ui.TextDirection.rtl
                            : ui.TextDirection.ltr,
                        child: Text(
                          displayRules,
                          textAlign:
                              isRtl ? TextAlign.right : TextAlign.left,
                          style: TextStyle(
                            color: isDark
                                ? Colors.white
                                : const Color(0xFF000000),
                            fontSize: isRtl ? 11.5 : 11,
                            fontWeight: FontWeight.w600,
                            height: isRtl ? 1.5 : 1.35,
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
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: ThemeService.cardSecondary,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: ThemeService.border),
            ),
            child: Row(
              children: [
                Icon(Icons.vpn_key_rounded, size: 14, color: isDark ? const Color(0xFFFF8A00) : const Color(0xFFC2410C)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    roomId.isNotEmpty ? 'Room ID: $roomId | Pass: $roomPass' : 'Room ID & Pass: Not Published Yet',
                    style: TextStyle(
                      color: roomId.isNotEmpty ? ThemeService.textPrimary : ThemeService.textSecondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                InkWell(
                  onTap: () => _openRoomCredentialModal(id, roomId, roomPass),
                  child: Text('Set Room ⚙️', style: TextStyle(color: greenText, fontWeight: FontWeight.w900, fontSize: 11.5)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Divider(color: ThemeService.border, height: 1),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Builder(
                builder: (_) {
                  final bool isSettled =
                      TeamService.parseTournamentResultSettlement(data)
                              ?.isSettled ==
                          true;
                  return TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      backgroundColor: (isSettled ? greenText : goldText)
                          .withOpacity(0.14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: BorderSide(
                          color: (isSettled ? greenText : goldText)
                              .withOpacity(0.45),
                        ),
                      ),
                    ),
                    icon: Icon(
                      isSettled
                          ? Icons.verified_rounded
                          : Icons.fact_check_rounded,
                      size: 16,
                      color: isSettled ? greenText : goldText,
                    ),
                    label: Text(
                      isSettled ? 'Settled ✓' : 'Settle Results',
                      style: TextStyle(
                        color: isSettled ? greenText : goldText,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    onPressed: () async {
                      final settled = await Navigator.push<bool>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => AdminResultSettlementScreen(
                            tournamentData: data,
                          ),
                        ),
                      );
                      if (settled == true && mounted) {
                        _loadTournamentsFallback();
                      }
                    },
                  );
                },
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: Icon(Icons.account_tree_rounded, color: goldText, size: 20),
                    tooltip: 'Manage Tournament Bracket',
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => TournamentBracketScreen(
                            tournamentId: id,
                            tournamentTitle: title,
                          ),
                        ),
                      );
                    },
                  ),
                  IconButton(
                    icon: Icon(Icons.edit_note_rounded, color: blueText, size: 20),
                    tooltip: 'Edit Tournament',
                    onPressed: () => _openCreateEditTournamentModal(existingData: data),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFFFF4655), size: 20),
                    tooltip: 'Delete Tournament',
                    onPressed: () => _confirmDeleteTournament(id, title),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _openCreateEditTournamentModal({Map<String, dynamic>? existingData, String? initialGame}) {
    final isEdit = existingData != null;
    bool isWeeklyRewardMode = isEdit
        ? TeamService.isWeeklyRewardTournament(existingData)
        : false; // Default: Regular / Daily Tournament

    final int existingGCoinsReward = isEdit && !isWeeklyRewardMode
        ? TeamService.parseRegularTournamentGCoinsReward(existingData)
        : 0;
    int requiredAdsToJoin = isEdit && !isWeeklyRewardMode
        ? TournamentAdGateService.resolveRequiredAdsToJoin(existingData)
        : 0;
    final int existingWeeklyFeePerPlayer = isEdit && isWeeklyRewardMode
        ? TeamService.parseTournamentEntryFeePerPlayer(existingData)
            .clamp(0, 100000)
        : 30;
    final String existingCustomBanner = isEdit
        ? TeamService.parseTournamentCustomBanner(existingData)
        : '';

    final titleController = TextEditingController(text: existingData?['title'] ?? '');
    final regularGCoinsController = TextEditingController(
      text: existingGCoinsReward > 0 ? '$existingGCoinsReward' : '0',
    );
    final weeklyEntryFeeController = TextEditingController(
      text: '$existingWeeklyFeePerPlayer',
    );
    final customBannerController = TextEditingController(
      text: existingCustomBanner,
    );
    bool customBannerDirty = false;
    bool didHydrateCustomBanner = false;
    bool didFetchGlobalPayAccounts = false;
    List<TournamentPaymentAccountConfig> persistentGlobalAccounts =
        TournamentEntryPaymentService.instance.cachedGlobalAccounts;
    final TournamentPaymentAccountConfig? existingPayAccount = isEdit
        ? TournamentEntryPaymentService.parsePaymentAccountFromTournament(
            existingData,
          )
        : null;
    String selectedPayMethod = existingPayAccount != null &&
            TournamentEntryPaymentService.paymentMethodOptions
                .contains(existingPayAccount.displayMethod)
        ? existingPayAccount.displayMethod
        : TournamentEntryPaymentService.paymentMethodOptions.first;
    final payAccountTitleController = TextEditingController(
      text: existingPayAccount?.accountTitle ?? '',
    );
    final payAccountNumberController = TextEditingController(
      text: existingPayAccount?.accountNumber ?? '',
    );
    String selectedFormat =
        (existingData?['match_format'] ?? existingData?['format'] ?? 'Squad 4v4')
            .toString()
            .trim();
    if (TeamService.isDuel1v1Format(selectedFormat)) {
      selectedFormat = TeamService.formatDuel1v1;
    } else if (!TeamService.tournamentFormatOptions.contains(selectedFormat)) {
      selectedFormat = 'Squad 4v4';
    }
    final int initialSlotsVal = existingData != null
        ? TeamService.resolveMaxSlotsForTournament(
            existingData,
            formatOverride: selectedFormat,
          )
        : TeamService.defaultMaxSlotsForFormat(selectedFormat);
    final int initialSlotMultiplier =
        TeamService.isSinglePlayerSlotFormat(selectedFormat)
            ? 1
            : (selectedFormat.trim().toLowerCase() == 'duo' ? 2 : 4);
    TournamentPrizeDistribution? configuredPrizeDistribution = isEdit
        ? TeamService.parseTournamentPrizeDistribution(existingData)
        : TournamentPrizeDistribution.smartDefault(
            maxSlots: initialSlotsVal,
            feePerSlot: existingWeeklyFeePerPlayer * initialSlotMultiplier,
          );
    final bool initialPrizeDistEnabled =
        isEdit ? (configuredPrizeDistribution != null || isWeeklyRewardMode) : true;
    final prizeEditorKey = GlobalKey<TournamentPrizeDistributionEditorState>();
    final slotsController = TextEditingController(text: '$initialSlotsVal');
    final rulesController = TextEditingController(
      text: TeamService.resolveTournamentDisplayRules(
        existingData,
        formatOverride: selectedFormat,
      ),
    );
    final roomIdController = TextEditingController(text: existingData?['room_id'] ?? '');
    final roomPassController = TextEditingController(text: existingData?['room_password'] ?? '');

    String selectedGame;
    if (existingData?['game_name'] != null && _gameList.contains(existingData!['game_name'])) {
      selectedGame = existingData['game_name'];
    } else if (initialGame != null && _gameList.contains(initialGame)) {
      selectedGame = initialGame;
    } else if (_gameFilter != 'All' && _gameList.contains(_gameFilter)) {
      selectedGame = _gameFilter;
    } else {
      selectedGame = _gameList[0];
    }

    String selectedMap = existingData?['map_name'] ?? (_gameMaps[selectedGame]?.first ?? 'Default');
    if (!(_gameMaps[selectedGame] ?? []).contains(selectedMap)) {
      selectedMap = _gameMaps[selectedGame]?.first ?? 'Default';
    }

    DateTime selectedDateTime = DateTime.now().add(const Duration(days: 1));

    if (existingData?['match_time'] != null) {
      final parsed = DateTime.tryParse(existingData!['match_time'].toString());
      if (parsed != null) {
        selectedDateTime = parsed.toLocal();
      }
    }

    bool isSaving = false;
    String? inlineSaveError;
    String? entryFeeNotice;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          if (!didFetchGlobalPayAccounts) {
            didFetchGlobalPayAccounts = true;
            TournamentEntryPaymentService.instance
                .fetchGlobalPaymentAccounts(forceRefresh: true)
                .then((accounts) {
              if (!ctx.mounted) return;
              setModalState(() {
                persistentGlobalAccounts = accounts;
              });
            }).catchError((_) {});
          }
          if (isEdit && !didHydrateCustomBanner) {
            didHydrateCustomBanner = true;
            final String editId = (existingData['id'] ?? '').toString().trim();
            if (editId.isNotEmpty) {
              SupabaseService.client
                  .from('tournaments')
                  .select()
                  .eq('id', editId)
                  .maybeSingle()
                  .then((fresh) {
                if (fresh == null || !ctx.mounted) return;
                final freshMap = Map<String, dynamic>.from(fresh);
                if (!customBannerDirty) {
                  final freshBanner = TeamService.parseTournamentCustomBanner(
                    freshMap,
                  );
                  if ((freshMap.containsKey('custom_banner_text') ||
                          freshBanner.isNotEmpty) &&
                      freshBanner != customBannerController.text.trim()) {
                    customBannerController.value = TextEditingValue(
                      text: freshBanner,
                      selection: TextSelection.collapsed(
                        offset: freshBanner.length,
                      ),
                    );
                  }
                }
                final freshPayAccount = TournamentEntryPaymentService
                    .parsePaymentAccountFromTournament(freshMap);
                if (freshPayAccount != null &&
                    freshPayAccount.isConfigured &&
                    payAccountNumberController.text.trim().isEmpty &&
                    payAccountTitleController.text.trim().isEmpty) {
                  setModalState(() {
                    if (TournamentEntryPaymentService.paymentMethodOptions
                        .contains(freshPayAccount.displayMethod)) {
                      selectedPayMethod = freshPayAccount.displayMethod;
                    }
                    payAccountTitleController.text =
                        freshPayAccount.accountTitle;
                    payAccountNumberController.text =
                        freshPayAccount.accountNumber;
                  });
                }
                if (configuredPrizeDistribution == null ||
                    configuredPrizeDistribution!.activeTopWinners.isEmpty) {
                  final freshDist =
                      TeamService.parseTournamentPrizeDistribution(freshMap);
                  if (freshDist != null &&
                      freshDist.activeTopWinners.isNotEmpty) {
                    configuredPrizeDistribution = freshDist;
                    prizeEditorKey.currentState?.hydrateFromSaved(freshDist);
                  }
                }
              }).catchError((_) {});
            }
          }
          final List<String> availableGames = _gameList;
          if (!availableGames.contains(selectedGame)) {
            selectedGame = availableGames.first;
            selectedMap = _gameMaps[selectedGame]?.first ?? 'Default';
          }
          if (TeamService.isDuel1v1Format(selectedFormat)) {
            selectedFormat = TeamService.formatDuel1v1;
          } else if (!TeamService.tournamentFormatOptions
              .contains(selectedFormat)) {
            selectedFormat = 'Squad 4v4';
          }

          final bool isDuel1v1Selected =
              TeamService.isDuel1v1Format(selectedFormat);
          final bool isSoloSelected =
              selectedFormat.trim().toLowerCase() == 'solo';
          final int parsedMaxSlots = isDuel1v1Selected
              ? 2
              : (int.tryParse(slotsController.text.trim()) ??
                  TeamService.defaultMaxSlotsForFormat(selectedFormat));
          final String dynamicSlotsHelper =
              _getMaxSlotsHelperText(selectedFormat, parsedMaxSlots);
          final String formatSlotRule = _getFormatSlotMeaning(selectedFormat);
          final int parsedRegularCoins =
              (int.tryParse(regularGCoinsController.text.trim()) ?? 0)
                  .clamp(0, 1000000);
          final int parsedWeeklyFeePerPlayer =
              (int.tryParse(weeklyEntryFeeController.text.trim()) ?? 0)
                  .clamp(0, 100000);
          final int weeklyFeeSlotMultiplier =
              TeamService.isSinglePlayerSlotFormat(selectedFormat)
                  ? 1
                  : (selectedFormat.trim().toLowerCase() == 'duo' ? 2 : 4);
          final int parsedWeeklyFeePerTeam =
              parsedWeeklyFeePerPlayer * weeklyFeeSlotMultiplier;

          Future<void> performSave() async {
            if (isSaving) return;
            final title = titleController.text.trim();
            if (title.isEmpty) {
              setModalState(() => inlineSaveError = 'Please enter a tournament title!');
              ScaffoldMessenger.of(this.context).showSnackBar(
                const SnackBar(
                  content: Text('Please enter a tournament title!'),
                  backgroundColor: Color(0xFFFF4655),
                ),
              );
              return;
            }

            setModalState(() {
              isSaving = true;
              inlineSaveError = null;
            });

            final DateTime matchTimeUtc = selectedDateTime.toUtc();
            final DateTime lockCutoffUtc =
                matchTimeUtc.subtract(const Duration(minutes: 3));
            final bool isBeforeEntryLock =
                DateTime.now().toUtc().isBefore(lockCutoffUtc);
            final String existingStatus = (existingData?['status'] ?? 'upcoming')
                .toString()
                .trim()
                .toLowerCase();
            final String resolvedStatus = (!isEdit ||
                    existingStatus.isEmpty ||
                    (existingStatus != 'completed' && isBeforeEntryLock))
                ? 'upcoming'
                : existingStatus;
            final int clampedMaxSlots =
                TeamService.isDuel1v1Format(selectedFormat)
                    ? 2
                    : (int.tryParse(slotsController.text.trim()) ??
                            TeamService.defaultMaxSlotsForFormat(selectedFormat))
                        .clamp(2, 100);
            final int regularGCoinsVal = isWeeklyRewardMode
                ? 0
                : (int.tryParse(regularGCoinsController.text.trim()) ?? 0)
                    .clamp(0, 1000000);
            final int effectiveRequiredAds = isWeeklyRewardMode
                ? 0
                : requiredAdsToJoin.clamp(
                    TournamentAdGateService.minConfigurableAds,
                    TournamentAdGateService.maxConfigurableAds,
                  );
            final String effectiveFormat = selectedFormat;
            final int effectiveWeeklyPerPlayer =
                (int.tryParse(weeklyEntryFeeController.text.trim()) ?? 0)
                    .clamp(0, 100000);
            final int effectiveWeeklyPerTeam =
                effectiveWeeklyPerPlayer * weeklyFeeSlotMultiplier;
            final String customBannerVal = customBannerController.text.trim();
            final String payTitleVal = payAccountTitleController.text.trim();
            final String payNumVal = payAccountNumberController.text.trim();
            final bool hasPerTournamentPay =
                isWeeklyRewardMode && payNumVal.isNotEmpty;
            final String paymentAccountToken = hasPerTournamentPay
                ? TournamentPaymentAccountConfig(
                    method: selectedPayMethod,
                    accountTitle: payTitleVal,
                    accountNumber: payNumVal,
                  ).toBase64UrlToken()
                : '';
            final TournamentPrizeDistribution? effectivePrizeDistribution =
                isWeeklyRewardMode
                    ? (prizeEditorKey.currentState?.currentDistribution ??
                        configuredPrizeDistribution)
                    : null;
            final String encodedRules = TeamService.encodeRulesWithTournamentMode(
              rawRules: rulesController.text.trim(),
              isWeeklyReward: isWeeklyRewardMode,
              regularGCoinsReward: regularGCoinsVal,
              requiredAdsToJoin: effectiveRequiredAds,
              matchFormat: effectiveFormat,
              customBannerText: '',
              weeklyEntryFeePerPlayer:
                  isWeeklyRewardMode ? effectiveWeeklyPerPlayer : null,
              weeklyEntryFeePerTeam:
                  isWeeklyRewardMode ? effectiveWeeklyPerTeam : null,
              prizeDistribution: effectivePrizeDistribution,
              paymentAccountToken: paymentAccountToken,
            );
            final String? customBannerColumnVal =
                customBannerVal.isEmpty ? null : customBannerVal;
            final String? payMethodColVal =
                hasPerTournamentPay ? selectedPayMethod : null;
            final String? payTitleColVal =
                hasPerTournamentPay && payTitleVal.isNotEmpty
                    ? payTitleVal
                    : null;
            final String? payNumberColVal =
                hasPerTournamentPay ? payNumVal : null;
            final payload = <String, dynamic>{
              'title': title,
              'game_name': selectedGame,
              'match_format': effectiveFormat,
              'tournament_type': isWeeklyRewardMode
                  ? TeamService.tournamentModeWeeklyReward
                  : TeamService.tournamentModeRegular,
              'is_weekly_reward': isWeeklyRewardMode,
              'prize_pool': isWeeklyRewardMode
                  ? 'Direct Payout'
                  : (regularGCoinsVal > 0 ? '$regularGCoinsVal G-Coins' : '0'),
              'entry_fee': isWeeklyRewardMode
                  ? '$effectiveWeeklyPerTeam'
                  : 'Free',
              'entry_fee_per_player': isWeeklyRewardMode
                  ? effectiveWeeklyPerPlayer
                  : 0,
              'entry_fee_per_team': isWeeklyRewardMode
                  ? effectiveWeeklyPerTeam
                  : 0,
              'reward_g_coins': regularGCoinsVal,
              'required_ads_to_join': effectiveRequiredAds,
              'custom_banner_text': customBannerColumnVal,
              'payment_method': payMethodColVal,
              'payment_account_title': payTitleColVal,
              'payment_account_number': payNumberColVal,
              if (effectivePrizeDistribution != null)
                'prize_distribution': effectivePrizeDistribution.toJson(),
              'max_slots': clampedMaxSlots,
              'max_teams': clampedMaxSlots,
              'map_name': selectedMap,
              'room_id': roomIdController.text.trim(),
              'room_password': roomPassController.text.trim(),
              'match_time': matchTimeUtc.toIso8601String(),
              'rules': encodedRules,
              'status': resolvedStatus,
              'updated_at': DateTime.now().toUtc().toIso8601String(),
            };

            try {
              if (!isEdit) {
                final creatorUid =
                    SupabaseService.client.auth.currentUser?.id.trim() ?? '';
                if (creatorUid.isNotEmpty) {
                  payload['created_by'] = creatorUid;
                }
                payload['created_at'] = DateTime.now().toUtc().toIso8601String();
                payload['joined_teams_count'] = 0;
              }
              final savedRow = await _runWithNetworkRetry(
                () => TeamService.insertOrUpdateTournamentSafely(
                  payload: payload,
                  existingId: isEdit ? existingData['id']?.toString() : null,
                ),
              );

              final String savedId = (savedRow?['id'] ??
                      (isEdit ? existingData['id'] : null) ??
                      '')
                  .toString()
                  .trim();
              if (savedId.isNotEmpty) {
                TeamService.cacheSavedPrizeDistribution(
                  savedId,
                  effectivePrizeDistribution,
                );
                final mergedSaved = <String, dynamic>{
                  if (isEdit) ...existingData,
                  ...payload,
                  if (savedRow != null) ...savedRow,
                  'id': savedId,
                  'rules': encodedRules,
                  'custom_banner_text': customBannerColumnVal,
                  'payment_method': payMethodColVal,
                  'payment_account_title': payTitleColVal,
                  'payment_account_number': payNumberColVal,
                  if (effectivePrizeDistribution != null)
                    'prize_distribution': effectivePrizeDistribution.toJson(),
                };
                _savedOverridesById[savedId] = mergedSaved;
                final idx = _cachedTournaments.indexWhere(
                  (t) => (t['id'] ?? '').toString().trim() == savedId,
                );
                if (idx >= 0) {
                  _cachedTournaments[idx] = mergedSaved;
                } else {
                  _cachedTournaments.insert(0, mergedSaved);
                }
                final globalIdx = SupabaseService.cachedTournaments.indexWhere(
                  (t) => (t['id'] ?? '').toString().trim() == savedId,
                );
                if (globalIdx >= 0) {
                  SupabaseService.cachedTournaments[globalIdx] = mergedSaved;
                } else {
                  SupabaseService.cachedTournaments.insert(0, mergedSaved);
                }
              }

              TournamentsScreen.invalidateCache();
              await _loadTournamentsFallback();
              if (ctx.mounted) {
                Navigator.pop(ctx);
              }
              if (mounted) {
                ScaffoldMessenger.of(this.context).showSnackBar(
                  SnackBar(
                    content: Text(
                      isEdit
                          ? 'Tournament Updated! 🚀'
                          : (isWeeklyRewardMode
                              ? 'Reward Tournament Published! 🏆'
                              : 'Regular / Daily Tournament Published (Free Entry)! 🏆'),
                      style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w900),
                    ),
                    backgroundColor: const Color(0xFF00FF88),
                  ),
                );
              }
            } catch (e) {
              debugPrint('=== TOURNAMENT SAVE ERROR: $e ===');
              final friendlyErr = _formatTournamentErrorMessage(e);
              if (ctx.mounted) {
                setModalState(() {
                  isSaving = false;
                  inlineSaveError = friendlyErr;
                });
              }
              if (mounted) {
                ScaffoldMessenger.of(this.context).showSnackBar(
                  SnackBar(
                    content: Text(friendlyErr),
                    backgroundColor: const Color(0xFFFF4655),
                    duration: const Duration(seconds: 6),
                    action: SnackBarAction(
                      label: 'Retry',
                      textColor: Colors.white,
                      onPressed: () {
                        if (ctx.mounted) {
                          performSave();
                        }
                      },
                    ),
                  ),
                );
              }
            } finally {
              if (ctx.mounted && isSaving) {
                setModalState(() => isSaving = false);
              }
            }
          }

          final bool isDarkModal = ThemeService.isDarkMode;
          final Color regularAccent =
              isDarkModal ? const Color(0xFF00FF88) : const Color(0xFF047857);
          final Color weeklyAccent =
              isDarkModal ? const Color(0xFFFFB800) : const Color(0xFFB45309);

          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 20),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        isEdit ? 'Edit Tournament ⚙️' : 'Create Tournament 🏆',
                        style: TextStyle(color: ThemeService.textPrimary, fontSize: 18, fontWeight: FontWeight.w900),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: isSaving ? null : () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Tournament Mode',
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => setModalState(() {
                            isWeeklyRewardMode = false;
                            inlineSaveError = null;
                          }),
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: !isWeeklyRewardMode
                                  ? regularAccent.withOpacity(0.14)
                                  : ThemeService.cardSecondary,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: !isWeeklyRewardMode
                                    ? regularAccent
                                    : ThemeService.border,
                                width: !isWeeklyRewardMode ? 1.6 : 1,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      !isWeeklyRewardMode
                                          ? Icons.radio_button_checked_rounded
                                          : Icons.radio_button_off_rounded,
                                      size: 16,
                                      color: !isWeeklyRewardMode
                                          ? regularAccent
                                          : ThemeService.textSecondary,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        'Regular / Daily',
                                        style: TextStyle(
                                          color: ThemeService.textPrimary,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 12.2,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  (isSoloSelected || isDuel1v1Selected)
                                      ? 'Free (PKR 0) • Optional G-Coins'
                                      : 'Free (PKR 0) • +25 Pts / G-Coins',
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 10.2,
                                    fontWeight: FontWeight.w600,
                                    height: 1.25,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => setModalState(() {
                            isWeeklyRewardMode = true;
                            inlineSaveError = null;
                          }),
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: isWeeklyRewardMode
                                  ? weeklyAccent.withOpacity(0.16)
                                  : ThemeService.cardSecondary,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isWeeklyRewardMode
                                    ? weeklyAccent
                                    : ThemeService.border,
                                width: isWeeklyRewardMode ? 1.6 : 1,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      isWeeklyRewardMode
                                          ? Icons.radio_button_checked_rounded
                                          : Icons.radio_button_off_rounded,
                                      size: 16,
                                      color: isWeeklyRewardMode
                                          ? weeklyAccent
                                          : ThemeService.textSecondary,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        'Reward Tournament',
                                        style: TextStyle(
                                          color: ThemeService.textPrimary,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 12.2,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'All Games & Formats • Direct Payout • Custom PKR Fee',
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 10.2,
                                    fontWeight: FontWeight.w600,
                                    height: 1.25,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: titleController,
                    style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: isWeeklyRewardMode
                          ? 'Reward Tournament Title'
                          : 'Regular / Daily Tournament Title',
                      filled: true,
                      fillColor: ThemeService.cardSecondary,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          key: ValueKey('game_dropdown_${isWeeklyRewardMode}_$selectedGame'),
                          value: selectedGame,
                          isExpanded: true,
                          dropdownColor: ThemeService.card,
                          decoration: InputDecoration(
                            labelText: 'Game',
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          items: availableGames
                              .map((g) => DropdownMenuItem(value: g, child: Text(g, overflow: TextOverflow.ellipsis)))
                              .toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setModalState(() {
                                selectedGame = val;
                                selectedMap = _gameMaps[selectedGame]?.first ?? 'Default';
                              });
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          key: ValueKey('format_dropdown_${isWeeklyRewardMode}_$selectedFormat'),
                          value: selectedFormat,
                          isExpanded: true,
                          dropdownColor: ThemeService.card,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Format',
                            helperText: formatSlotRule,
                            helperMaxLines: 2,
                            helperStyle: TextStyle(
                              color: regularAccent,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                            ),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          selectedItemBuilder: (ctx) {
                            return TeamService.tournamentFormatOptions.map((f) {
                              return Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  f,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              );
                            }).toList();
                          },
                          items: const [
                            DropdownMenuItem(
                              value: 'Solo',
                              child: Text(
                                'Solo (1 Player/Slot)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: '1vs1 Duel',
                              child: Text(
                                '1vs1 Duel (1v1 / 2 Slots)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: 'Duo',
                              child: Text(
                                'Duo (2 Players/Slot)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: 'Squad 4v4',
                              child: Text(
                                'Squad 4v4 (4 Players/Slot)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: 'Single Match',
                              child: Text(
                                'Single Match (1 Team/Slot)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                          onChanged: (val) {
                            if (val == null) return;
                            setModalState(() {
                              final bool wasDuel1v1 =
                                  TeamService.isDuel1v1Format(selectedFormat);
                              selectedFormat = val;
                              if (TeamService.isDuel1v1Format(val)) {
                                slotsController.text = '2';
                                final currentRules =
                                    rulesController.text.trim();
                                if (currentRules.isEmpty ||
                                    TeamService.isAutoFormatConversionRules(
                                      currentRules,
                                    )) {
                                  rulesController.text =
                                      TeamService.defaultDuel1v1Rules;
                                }
                              } else {
                                if (!isEdit || wasDuel1v1) {
                                  slotsController.text =
                                      '${TeamService.defaultMaxSlotsForFormat(val)}';
                                }
                                if (rulesController.text.trim() ==
                                    TeamService.defaultDuel1v1Rules) {
                                  rulesController.text =
                                      TeamService.defaultTournamentRules;
                                }
                              }
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: customBannerController,
                    maxLines: 2,
                    minLines: 1,
                    onChanged: (_) {
                      customBannerDirty = true;
                    },
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Custom Tournament Banner Text (Optional)',
                      hintText:
                          'e.g., Direct Payout to Winner • Verified by Admin',
                      prefixIcon: Icon(
                        Icons.campaign_rounded,
                        color: isWeeklyRewardMode ? weeklyAccent : regularAccent,
                        size: 18,
                      ),
                      helperText:
                          'Shown inside the tournament card & banner for players.',
                      helperStyle: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                      filled: true,
                      fillColor: ThemeService.cardSecondary,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (isWeeklyRewardMode) ...[
                    TextField(
                      controller: weeklyEntryFeeController,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setModalState(() {
                        entryFeeNotice = null;
                      }),
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Entry Fee (PKR / Player)',
                        hintText: '30',
                        prefixIcon: Icon(
                          Icons.payments_rounded,
                          color: weeklyAccent,
                          size: 18,
                        ),
                        suffixText: 'PKR',
                        suffixStyle: TextStyle(
                          color: weeklyAccent,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                        helperText:
                            '${(isSoloSelected || isDuel1v1Selected) ? 'Entry Total' : 'Squad Total'}: PKR ${TeamService.formatCoinCount(parsedWeeklyFeePerTeam)} (PKR ${TeamService.formatCoinCount(parsedWeeklyFeePerPlayer)}/player)',
                        helperMaxLines: 2,
                        helperStyle: TextStyle(
                          color: weeklyAccent,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                        filled: true,
                        fillColor: ThemeService.cardSecondary,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TournamentPrizeDistributionEditor(
                      key: prizeEditorKey,
                      initialDistribution: configuredPrizeDistribution,
                      initialEnabled: initialPrizeDistEnabled,
                      maxSlots: parsedMaxSlots,
                      feePerSlot: (isSoloSelected || isDuel1v1Selected)
                          ? parsedWeeklyFeePerPlayer
                          : parsedWeeklyFeePerTeam,
                      isSinglePlayer: isSoloSelected || isDuel1v1Selected,
                      autoSyncUntilEdited: !isEdit,
                      onChanged: (dist) {
                        configuredPrizeDistribution = dist;
                      },
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: ThemeService.cardSecondary,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: ThemeService.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.account_balance_wallet_outlined,
                                color: weeklyAccent,
                                size: 16,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Entry Payment Account (Optional Override)',
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              if (payAccountNumberController.text
                                      .trim()
                                      .isNotEmpty ||
                                  payAccountTitleController.text
                                      .trim()
                                      .isNotEmpty)
                                TextButton(
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed: () {
                                    setModalState(() {
                                      payAccountTitleController.clear();
                                      payAccountNumberController.clear();
                                    });
                                  },
                                  child: const Text(
                                    'Clear Override',
                                    style: TextStyle(
                                      color: Color(0xFFFF4655),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Optional & non-destructive: Leave blank to automatically use your persistent Admin Payment Accounts (deleting this tournament will never remove them).',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 10.5,
                            ),
                          ),
                          if (persistentGlobalAccounts.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFF00FF88).withOpacity(0.10),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: const Color(0xFF00FF88).withOpacity(0.35),
                                ),
                              ),
                              child: Text(
                                'Saved Global Active: ${persistentGlobalAccounts.map((a) => '${a.displayMethod} (${a.accountNumber})').join(' • ')}',
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontSize: 10.8,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          DropdownButtonFormField<String>(
                            value: selectedPayMethod,
                            dropdownColor: ThemeService.card,
                            decoration: InputDecoration(
                              labelText: 'Payment Method',
                              filled: true,
                              fillColor: ThemeService.card,
                              isDense: true,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            items: TournamentEntryPaymentService
                                .paymentMethodOptions
                                .map(
                                  (m) => DropdownMenuItem<String>(
                                    value: m,
                                    child: Text(
                                      m,
                                      style: TextStyle(
                                        color: ThemeService.textPrimary,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (val) {
                              if (val != null) {
                                setModalState(() => selectedPayMethod = val);
                              }
                            },
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: payAccountTitleController,
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 12.5,
                                  ),
                                  decoration: InputDecoration(
                                    labelText: 'Account Title',
                                    hintText: 'Holder Name',
                                    filled: true,
                                    fillColor: ThemeService.card,
                                    isDense: true,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  controller: payAccountNumberController,
                                  keyboardType: TextInputType.phone,
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 12.5,
                                  ),
                                  decoration: InputDecoration(
                                    labelText: 'Account Number',
                                    hintText: '03XX-XXXXXXX',
                                    filled: true,
                                    fillColor: ThemeService.card,
                                    isDense: true,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ] else ...[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: regularGCoinsController,
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setModalState(() {}),
                            style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'Optional G-Coins Reward',
                              helperText: (isSoloSelected || isDuel1v1Selected)
                                  ? (parsedRegularCoins > 0
                                      ? '+$parsedRegularCoins G-Coins (No PKR/UC/Diamonds)'
                                      : 'Optional G-Coins (No Team Leaderboard Pts in Solo)')
                                  : (parsedRegularCoins > 0
                                      ? '+$parsedRegularCoins G-Coins + 25 Pts (No PKR/UC/Diamonds)'
                                      : '+25 Leaderboard Pts Only (No PKR/UC/Diamonds)'),
                              helperMaxLines: 2,
                              helperStyle: TextStyle(
                                color: regularAccent,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                              ),
                              filled: true,
                              fillColor: ThemeService.cardSecondary,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(10),
                              onTap: () {
                                setModalState(() {
                                  entryFeeNotice =
                                      'Regular / Daily tournaments are locked to Free Entry (PKR 0). Switch to Reward Tournament mode above to set a PKR entry fee.';
                                });
                                ScaffoldMessenger.of(this.context).hideCurrentSnackBar();
                                ScaffoldMessenger.of(this.context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Entry Fee is fixed to Free (PKR 0) in Regular / Daily mode. Switch to Reward Tournament mode to configure entry fee.',
                                      style: TextStyle(fontWeight: FontWeight.w700),
                                    ),
                                    behavior: SnackBarBehavior.floating,
                                    duration: Duration(seconds: 3),
                                  ),
                                );
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                                decoration: BoxDecoration(
                                  color: ThemeService.cardSecondary,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: entryFeeNotice != null
                                        ? regularAccent
                                        : ThemeService.border,
                                    width: entryFeeNotice != null ? 1.4 : 1.0,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            'Entry Fee',
                                            style: TextStyle(
                                              color: ThemeService.textSecondary,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        Icon(
                                          Icons.lock_outline_rounded,
                                          size: 13,
                                          color: ThemeService.textSecondary,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Free (PKR 0)',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: regularAccent,
                                        fontSize: 12.8,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Locked in Regular mode',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: ThemeService.textSecondary,
                                        fontSize: 9.8,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (entryFeeNotice != null) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: regularAccent.withOpacity(0.10),
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(color: regularAccent.withOpacity(0.45)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.info_outline_rounded, size: 15, color: regularAccent),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                entryFeeNotice!,
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontSize: 10.8,
                                  fontWeight: FontWeight.w700,
                                  height: 1.3,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: requiredAdsToJoin > 0
                            ? const Color(0xFF38BDF8).withOpacity(0.10)
                            : ThemeService.cardSecondary,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: requiredAdsToJoin > 0
                              ? const Color(0xFF38BDF8).withOpacity(0.50)
                              : ThemeService.border,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.ondemand_video_rounded,
                                size: 16,
                                color: requiredAdsToJoin > 0
                                    ? (isDarkModal
                                        ? const Color(0xFF38BDF8)
                                        : const Color(0xFF0369A1))
                                    : ThemeService.textSecondary,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Optional Ad-Gate (Required Ads to Join)',
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: requiredAdsToJoin > 0
                                      ? const Color(0xFF38BDF8).withOpacity(0.18)
                                      : ThemeService.card,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: requiredAdsToJoin > 0
                                        ? const Color(0xFF38BDF8).withOpacity(0.45)
                                        : ThemeService.border,
                                  ),
                                ),
                                child: Text(
                                  requiredAdsToJoin == 0
                                      ? 'Off (0)'
                                      : '$requiredAdsToJoin ${requiredAdsToJoin == 1 ? 'Ad' : 'Ads'}',
                                  style: TextStyle(
                                    color: requiredAdsToJoin > 0
                                        ? (isDarkModal
                                            ? const Color(0xFF38BDF8)
                                            : const Color(0xFF0369A1))
                                        : ThemeService.textSecondary,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            requiredAdsToJoin == 0
                                ? 'Players can join this Free tournament directly without watching ads.'
                                : 'Players must complete $requiredAdsToJoin rewarded ${requiredAdsToJoin == 1 ? 'ad' : 'ads'} before joining this Free tournament.',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 10.8,
                              fontWeight: FontWeight.w600,
                              height: 1.3,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final count
                                        in TournamentAdGateService.adminPresetCounts)
                                      InkWell(
                                        borderRadius: BorderRadius.circular(8),
                                        onTap: () => setModalState(() {
                                          requiredAdsToJoin = count;
                                        }),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 6,
                                          ),
                                          decoration: BoxDecoration(
                                            color: requiredAdsToJoin == count
                                                ? const Color(0xFF38BDF8)
                                                    .withOpacity(0.22)
                                                : ThemeService.card,
                                            borderRadius: BorderRadius.circular(8),
                                            border: Border.all(
                                              color: requiredAdsToJoin == count
                                                  ? const Color(0xFF38BDF8)
                                                  : ThemeService.border,
                                              width: requiredAdsToJoin == count
                                                  ? 1.4
                                                  : 1.0,
                                            ),
                                          ),
                                          child: Text(
                                            count == 0 ? '0 (Off)' : '$count',
                                            style: TextStyle(
                                              color: requiredAdsToJoin == count
                                                  ? (isDarkModal
                                                      ? const Color(0xFF38BDF8)
                                                      : const Color(0xFF0369A1))
                                                  : ThemeService.textPrimary,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              IconButton(
                                tooltip: 'Decrease required ads',
                                onPressed: requiredAdsToJoin >
                                        TournamentAdGateService.minConfigurableAds
                                    ? () => setModalState(() {
                                          requiredAdsToJoin--;
                                        })
                                    : null,
                                icon: const Icon(Icons.remove_circle_outline_rounded),
                                iconSize: 20,
                                color: ThemeService.textPrimary,
                              ),
                              IconButton(
                                tooltip: 'Increase required ads',
                                onPressed: requiredAdsToJoin <
                                        TournamentAdGateService.maxConfigurableAds
                                    ? () => setModalState(() {
                                          requiredAdsToJoin++;
                                        })
                                    : null,
                                icon: const Icon(Icons.add_circle_outline_rounded),
                                iconSize: 20,
                                color: const Color(0xFF38BDF8),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: slotsController,
                          readOnly: isDuel1v1Selected,
                          keyboardType: TextInputType.number,
                          onChanged: (_) {
                            if (isDuel1v1Selected) return;
                            setModalState(() {});
                          },
                          style: TextStyle(
                            color: isDuel1v1Selected
                                ? ThemeService.textSecondary
                                : ThemeService.textPrimary,
                            fontSize: 13,
                            fontWeight: isDuel1v1Selected
                                ? FontWeight.w800
                                : FontWeight.w500,
                          ),
                          decoration: InputDecoration(
                            labelText: isDuel1v1Selected
                                ? 'Max Slots (Locked)'
                                : 'Max Slots',
                            suffixIcon: isDuel1v1Selected
                                ? Icon(
                                    Icons.lock_outline_rounded,
                                    size: 16,
                                    color: regularAccent,
                                  )
                                : null,
                            helperText: dynamicSlotsHelper,
                            helperMaxLines: 2,
                            helperStyle: TextStyle(
                              color: isDuel1v1Selected
                                  ? regularAccent
                                  : (ThemeService.isDarkMode
                                      ? const Color(0xFFFFD700)
                                      : const Color(0xFFB45309)),
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                            ),
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          key: ValueKey('map_dropdown_${selectedGame}_$selectedMap'),
                          value: selectedMap,
                          isExpanded: true,
                          dropdownColor: ThemeService.card,
                          decoration: InputDecoration(
                            labelText: 'Map Name',
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          items: (_gameMaps[selectedGame] ?? ['Default']).map((m) => DropdownMenuItem(value: m, child: Text(m, overflow: TextOverflow.ellipsis))).toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setModalState(() => selectedMap = val);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  if (isSoloSelected) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Solo Slots:',
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        for (final preset in const [48, 50, 16, 8, 4, 2])
                          InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => setModalState(() {
                              slotsController.text = '$preset';
                            }),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: parsedMaxSlots == preset
                                    ? regularAccent.withOpacity(0.18)
                                    : ThemeService.cardSecondary,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: parsedMaxSlots == preset
                                      ? regularAccent
                                      : ThemeService.border,
                                ),
                              ),
                              child: Text(
                                preset == 48 || preset == 50
                                    ? '$preset'
                                    : '$preset (Test)',
                                style: TextStyle(
                                  color: parsedMaxSlots == preset
                                      ? regularAccent
                                      : ThemeService.textPrimary,
                                  fontSize: 10.8,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: roomIdController,
                          style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                          decoration: InputDecoration(
                            labelText: 'Room ID',
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: roomPassController,
                          style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                          decoration: InputDecoration(
                            labelText: 'Room Password',
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  InkWell(
                    onTap: () async {
                      final pickedDate = await showDatePicker(
                        context: ctx,
                        initialDate: selectedDateTime,
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (pickedDate != null) {
                        final pickedTime = await showTimePicker(
                          context: ctx,
                          initialTime: TimeOfDay.fromDateTime(selectedDateTime),
                        );
                        if (pickedTime != null) {
                          setModalState(() {
                            selectedDateTime = DateTime(
                              pickedDate.year,
                              pickedDate.month,
                              pickedDate.day,
                              pickedTime.hour,
                              pickedTime.minute,
                            );
                          });
                        }
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: ThemeService.cardSecondary,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: ThemeService.border),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.access_time_filled_rounded,
                            color: ThemeService.isDarkMode
                                ? const Color(0xFF00FF88)
                                : const Color(0xFF047857),
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Match Time: ${DateFormat('dd MMM yyyy, hh:mm a').format(selectedDateTime)} (Entry locks 15m before)',
                              style: TextStyle(color: ThemeService.textPrimary, fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: ThemeService.cardSecondary,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: ThemeService.isDarkMode
                            ? const Color(0xFF00FF88).withOpacity(0.35)
                            : const Color(0xFF059669).withOpacity(0.45),
                      ),
                    ),
                    child: Builder(
                      builder: (context) {
                        final String previewRules =
                            TeamService.resolveTournamentDisplayRules(
                          null,
                          rawRulesOverride: rulesController.text.trim(),
                          formatOverride: selectedFormat,
                        );
                        final bool isRtl =
                            TeamService.containsRtlScript(previewRules);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '🏆 Tournament Rules Preview ($formatSlotRule • $dynamicSlotsHelper)',
                              style: TextStyle(
                                color: ThemeService.isDarkMode
                                    ? const Color(0xFF00FF88)
                                    : const Color(0xFF047857),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Directionality(
                              textDirection: isRtl
                                  ? ui.TextDirection.rtl
                                  : ui.TextDirection.ltr,
                              child: Text(
                                previewRules,
                                textAlign:
                                    isRtl ? TextAlign.right : TextAlign.left,
                                style: TextStyle(
                                  color: ThemeService.isDarkMode
                                      ? Colors.white
                                      : const Color(0xFF000000),
                                  fontSize: isRtl ? 11.5 : 11,
                                  height: isRtl ? 1.55 : 1.38,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  if (inlineSaveError != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF4655).withOpacity(0.12),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFFF4655).withOpacity(0.6)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.wifi_off_rounded, color: Color(0xFFFF4655), size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              inlineSaveError!,
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: isSaving ? null : performSave,
                            child: const Text(
                              'Retry',
                              style: TextStyle(
                                color: Color(0xFFFF4655),
                                fontWeight: FontWeight.w900,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: ElevatedButton.icon(
                      onPressed: isSaving ? null : performSave,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF00FF88),
                        foregroundColor: const Color(0xFF0B0F14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      icon: isSaving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Color(0xFF0B0F14),
                              ),
                            )
                          : const Icon(Icons.rocket_launch_rounded, size: 17, color: Color(0xFF0B0F14)),
                      label: Text(
                        isSaving
                            ? 'Saving...'
                            : (isEdit ? 'Save Changes' : 'Publish Tournament 🚀'),
                        style: const TextStyle(
                          color: Color(0xFF0B0F14),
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
        },
      ),
    );
  }

  void _openRoomCredentialModal(String id, String currentRoomId, String currentPass) {
    final idController = TextEditingController(text: currentRoomId);
    final passController = TextEditingController(text: currentPass);
    bool isSavingRoom = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: ThemeService.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            'Update Room Credentials 🔐',
            style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold, fontSize: 16),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: idController,
                style: TextStyle(color: ThemeService.textPrimary),
                decoration: const InputDecoration(labelText: 'Custom Room ID'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: passController,
                style: TextStyle(color: ThemeService.textPrimary),
                decoration: const InputDecoration(labelText: 'Room Password'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: isSavingRoom ? null : () => Navigator.pop(ctx),
              child: Text('Cancel', style: TextStyle(color: ThemeService.textSecondary)),
            ),
            ElevatedButton(
              onPressed: isSavingRoom
                  ? null
                  : () async {
                      setDialogState(() => isSavingRoom = true);
                      try {
                        await _runWithNetworkRetry(
                          () => SupabaseService.client.from('tournaments').update({
                            'room_id': idController.text.trim(),
                            'room_password': passController.text.trim(),
                          }).eq('id', id),
                        );
                        await _loadTournamentsFallback();
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Room ID & Password published! 🔐',
                                style: TextStyle(color: Colors.black, fontWeight: FontWeight.w800),
                              ),
                              backgroundColor: Color(0xFF00FF88),
                            ),
                          );
                        }
                      } catch (e) {
                        if (ctx.mounted) {
                          setDialogState(() => isSavingRoom = false);
                        }
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            SnackBar(
                              content: Text(_formatTournamentErrorMessage(e)),
                              backgroundColor: const Color(0xFFFF4655),
                            ),
                          );
                        }
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF00FF88),
                foregroundColor: Colors.black,
              ),
              child: Text(
                isSavingRoom ? 'Saving...' : 'Save & Publish',
                style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w900),
              ),
            ),
          ],
        ),
      ),
    );
  }
}