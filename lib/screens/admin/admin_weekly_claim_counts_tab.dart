// ===============================================================================
// ADMIN WEEKLY REWARD CLAIM COUNTS TAB
// File: lib/screens/admin/admin_weekly_claim_counts_tab.dart
//
// Dedicated Admin Panel tab showing weekly reward claim counts and history per
// user, team/squad (including per-member claim counts), game, and reward type.
// ===============================================================================

import 'dart:async';
import 'package:flutter/material.dart';
import '../../services/supabase_service.dart';
import '../../services/team_service.dart';
import '../../services/theme_service.dart';
import '../../services/weekly_claim_tracker_service.dart';
import '../../utils/local_time_utils.dart';

class AdminWeeklyClaimCountsTab extends StatefulWidget {
  const AdminWeeklyClaimCountsTab({super.key});

  @override
  State<AdminWeeklyClaimCountsTab> createState() =>
      _AdminWeeklyClaimCountsTabState();
}

class _AdminWeeklyClaimCountsTabState extends State<AdminWeeklyClaimCountsTab> {
  final TextEditingController _searchController = TextEditingController();
  late Stream<List<Map<String, dynamic>>> _claimsStream;
  List<Map<String, dynamic>> _lastValidClaims = [];

  String _selectedWeekKey = TeamService.getWeekCycleKey().toUpperCase();
  String _selectedGame = 'All';
  String _selectedRewardType = 'All'; // 'All' | 'weekly_rank1' | 'tournament'
  String _searchQuery = '';
  int _selectedViewIndex = 0; // 0 = By User, 1 = By Team/Squad, 2 = History
  bool _isRefreshing = false;
  final Set<String> _expandedKeys = <String>{};

  @override
  void initState() {
    super.initState();
    _lastValidClaims =
        List<Map<String, dynamic>>.from(SupabaseService.cachedRewardClaims);
    _claimsStream = SupabaseService.getRealtimeRewardClaims();
    unawaited(WeeklyClaimTrackerService.ensureLoaded());
    unawaited(_refreshNow());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refreshNow() async {
    if (_isRefreshing) return;
    if (mounted) setState(() => _isRefreshing = true);
    try {
      await WeeklyClaimTrackerService.ensureLoaded();
      final fresh = await SupabaseService.fetchRewardClaims(
        limit: 200,
        forceRefresh: true,
      );
      if (mounted && (fresh.isNotEmpty || _lastValidClaims.isEmpty)) {
        setState(() {
          _lastValidClaims = List<Map<String, dynamic>>.from(fresh);
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _isRefreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return ValueListenableBuilder<int>(
          valueListenable: WeeklyClaimTrackerService.revisionNotifier,
          builder: (context, _, __) {
            return StreamBuilder<List<Map<String, dynamic>>>(
              stream: _claimsStream,
              initialData: _lastValidClaims,
              builder: (context, snapshot) {
                final List<Map<String, dynamic>> liveClaims =
                    (snapshot.data != null && snapshot.data!.isNotEmpty)
                        ? snapshot.data!
                        : _lastValidClaims;
                if (snapshot.data != null && snapshot.data!.isNotEmpty) {
                  _lastValidClaims = snapshot.data!;
                }

                final WeeklyClaimReport report =
                    WeeklyClaimTrackerService.buildReport(
                  liveClaims,
                  selectedWeekKey: _selectedWeekKey,
                  gameFilter: _selectedGame,
                  rewardTypeFilter: _selectedRewardType,
                  searchQuery: _searchQuery,
                );

                return RefreshIndicator(
                  color: const Color(0xFF00FF88),
                  onRefresh: _refreshNow,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 96),
                    children: [
                      _buildHeaderCard(report),
                      const SizedBox(height: 12),
                      _buildKpiRow(report),
                      const SizedBox(height: 12),
                      _buildFiltersCard(report),
                      const SizedBox(height: 12),
                      _buildViewSwitcher(report),
                      const SizedBox(height: 12),
                      if (_selectedViewIndex == 0)
                        ..._buildUsersList(report)
                      else if (_selectedViewIndex == 1)
                        ..._buildTeamsList(report)
                      else
                        ..._buildHistoryList(report),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildHeaderCard(WeeklyClaimReport report) {
    final String currentWeekKey = TeamService.getWeekCycleKey().toUpperCase();
    final List<String> weekOptions = ['ALL', ...report.availableWeekKeys];

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF00FF88).withOpacity(0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF00FF88).withOpacity(0.16),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.analytics_rounded,
                  color: Color(0xFF00FF88),
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Weekly Reward Claim Tracker',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      report.weekRangeLabel,
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Refresh Weekly Claims',
                onPressed: _isRefreshing ? null : _refreshNow,
                icon: _isRefreshing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF00FF88),
                        ),
                      )
                    : const Icon(
                        Icons.refresh_rounded,
                        color: Color(0xFF00FF88),
                        size: 20,
                      ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 32,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: weekOptions.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, idx) {
                final wk = weekOptions[idx];
                final bool selected =
                    _selectedWeekKey.toUpperCase() == wk.toUpperCase();
                final String label = wk == 'ALL'
                    ? 'All Weeks'
                    : (wk == currentWeekKey ? 'This Week ($wk)' : wk);
                return GestureDetector(
                  onTap: () => setState(() => _selectedWeekKey = wk),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: selected
                          ? const Color(0xFF00FF88)
                          : ThemeService.bg,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: selected
                            ? const Color(0xFF00FF88)
                            : ThemeService.border,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      label,
                      style: TextStyle(
                        color:
                            selected ? Colors.black : ThemeService.textPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKpiRow(WeeklyClaimReport report) {
    Widget statTile(String label, String value, Color accent, IconData icon) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: accent.withOpacity(0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 14, color: accent),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                value,
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Row(
      children: [
        statTile(
          'Claims',
          '${report.totalClaims}',
          const Color(0xFF00FF88),
          Icons.card_giftcard_rounded,
        ),
        const SizedBox(width: 8),
        statTile(
          'Users',
          '${report.uniqueUsers}',
          const Color(0xFF38BDF8),
          Icons.person_rounded,
        ),
        const SizedBox(width: 8),
        statTile(
          'Teams',
          '${report.uniqueTeams}',
          const Color(0xFFFFB800),
          Icons.groups_rounded,
        ),
        const SizedBox(width: 8),
        statTile(
          'Done/Pend',
          '${report.deliveredCount}/${report.pendingCount}',
          const Color(0xFFA78BFA),
          Icons.verified_rounded,
        ),
      ],
    );
  }

  Widget _buildFiltersCard(WeeklyClaimReport report) {
    final List<Map<String, String>> rewardTypeChips = const [
      {'id': 'All', 'label': 'All Types'},
      {'id': 'weekly_rank1', 'label': 'Weekly #1 Team'},
      {'id': 'tournament', 'label': 'Tournament Reward'},
    ];

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ThemeService.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _searchController,
            onChanged: (v) => setState(() => _searchQuery = v),
            style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'Search user, IGN, UID, team/squad, or claim code...',
              hintStyle:
                  TextStyle(color: ThemeService.textSecondary, fontSize: 12),
              prefixIcon: Icon(
                Icons.search_rounded,
                color: ThemeService.textSecondary,
                size: 19,
              ),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: Icon(
                        Icons.close_rounded,
                        color: ThemeService.textSecondary,
                        size: 18,
                      ),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
              filled: true,
              fillColor: ThemeService.bg,
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: ThemeService.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: ThemeService.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: Color(0xFF00FF88)),
              ),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 30,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: report.availableGames.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (context, idx) {
                final g = report.availableGames[idx];
                final bool selected =
                    _selectedGame.toLowerCase() == g.toLowerCase();
                return GestureDetector(
                  onTap: () => setState(() => _selectedGame = g),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: selected
                          ? const Color(0xFF38BDF8).withOpacity(0.2)
                          : ThemeService.bg,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: selected
                            ? const Color(0xFF38BDF8)
                            : ThemeService.border,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      g,
                      style: TextStyle(
                        color: selected
                            ? const Color(0xFF38BDF8)
                            : ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 30,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: rewardTypeChips.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (context, idx) {
                final chip = rewardTypeChips[idx];
                final bool selected = _selectedRewardType == chip['id'];
                return GestureDetector(
                  onTap: () => setState(() => _selectedRewardType = chip['id']!),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: selected
                          ? const Color(0xFFFFB800).withOpacity(0.2)
                          : ThemeService.bg,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: selected
                            ? const Color(0xFFFFB800)
                            : ThemeService.border,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      chip['label']!,
                      style: TextStyle(
                        color: selected
                            ? const Color(0xFFFFB800)
                            : ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildViewSwitcher(WeeklyClaimReport report) {
    final tabs = [
      'By User (${report.userSummaries.length})',
      'By Team (${report.teamSummaries.length})',
      'History (${report.history.length})',
    ];
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ThemeService.border),
      ),
      child: Row(
        children: [
          for (int i = 0; i < tabs.length; i++)
            Expanded(
              child: GestureDetector(
                onTap: () => setState(() => _selectedViewIndex = i),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  decoration: BoxDecoration(
                    color: _selectedViewIndex == i
                        ? const Color(0xFF00FF88)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    tabs[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _selectedViewIndex == i
                          ? Colors.black
                          : ThemeService.textSecondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _buildUsersList(WeeklyClaimReport report) {
    if (report.userSummaries.isEmpty) {
      return [_buildEmptyState('No weekly reward claims recorded for this filter.')];
    }
    return report.userSummaries.map((u) {
      final String expandKey = 'user_${u.userKey}';
      final bool expanded = _expandedKeys.contains(expandKey);
      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: ThemeService.border),
        ),
        child: Column(
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => setState(() {
                if (expanded) {
                  _expandedKeys.remove(expandKey);
                } else {
                  _expandedKeys.add(expandKey);
                }
              }),
              child: Padding(
                padding: const EdgeInsets.all(13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          radius: 18,
                          backgroundColor:
                              const Color(0xFF38BDF8).withOpacity(0.18),
                          child: Text(
                            u.displayName.isNotEmpty
                                ? u.displayName[0].toUpperCase()
                                : '?',
                            style: const TextStyle(
                              color: Color(0xFF38BDF8),
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                u.displayName,
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w900,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (u.playerUid.isNotEmpty || u.teams.isNotEmpty)
                                Text(
                                  [
                                    if (u.playerUid.isNotEmpty)
                                      'UID: ${u.playerUid}',
                                    if (u.teams.isNotEmpty)
                                      u.teams.join(', '),
                                  ].join(' • '),
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 11,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF00FF88).withOpacity(0.16),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: const Color(0xFF00FF88).withOpacity(0.6),
                            ),
                          ),
                          child: Text(
                            '${u.totalCount} ${u.totalCount == 1 ? 'claim' : 'claims'}',
                            style: const TextStyle(
                              color: Color(0xFF00FF88),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          expanded
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          color: ThemeService.textSecondary,
                          size: 20,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (u.weeklyRank1Count > 0)
                          _miniBadge(
                            'Weekly #1: ${u.weeklyRank1Count}',
                            const Color(0xFFFFB800),
                          ),
                        if (u.tournamentCount > 0)
                          _miniBadge(
                            'Tournament: ${u.tournamentCount}',
                            const Color(0xFF38BDF8),
                          ),
                        _miniBadge(
                          'Delivered: ${u.deliveredCount}',
                          const Color(0xFF00FF88),
                        ),
                        if (u.pendingCount > 0)
                          _miniBadge(
                            'Pending: ${u.pendingCount}',
                            const Color(0xFFF59E0B),
                          ),
                        for (final g in u.games)
                          _miniBadge(g, ThemeService.textSecondary),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (expanded) ...[
              Divider(height: 1, color: ThemeService.border),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                child: Column(
                  children: u.claims
                      .map((c) => _buildCompactClaimRow(c, showUser: false))
                      .toList(),
                ),
              ),
            ],
          ],
        ),
      );
    }).toList();
  }

  List<Widget> _buildTeamsList(WeeklyClaimReport report) {
    if (report.teamSummaries.isEmpty) {
      return [_buildEmptyState('No team/squad reward claims for this filter.')];
    }
    return report.teamSummaries.map((t) {
      final String expandKey = 'team_${t.teamKey}';
      final bool expanded = _expandedKeys.contains(expandKey);
      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: ThemeService.border),
        ),
        child: Column(
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => setState(() {
                if (expanded) {
                  _expandedKeys.remove(expandKey);
                } else {
                  _expandedKeys.add(expandKey);
                }
              }),
              child: Padding(
                padding: const EdgeInsets.all(13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFB800).withOpacity(0.16),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(
                            Icons.groups_rounded,
                            color: Color(0xFFFFB800),
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t.teamName,
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w900,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                '${t.gameLabel} • ${t.memberCounts.length} claiming ${t.memberCounts.length == 1 ? 'member' : 'members'}',
                                style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFB800).withOpacity(0.16),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: const Color(0xFFFFB800).withOpacity(0.6),
                            ),
                          ),
                          child: Text(
                            '${t.totalCount} ${t.totalCount == 1 ? 'claim' : 'claims'}',
                            style: const TextStyle(
                              color: Color(0xFFFFB800),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          expanded
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          color: ThemeService.textSecondary,
                          size: 20,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (t.weeklyRank1Count > 0)
                          _miniBadge(
                            'Weekly #1: ${t.weeklyRank1Count}',
                            const Color(0xFFFFB800),
                          ),
                        if (t.tournamentCount > 0)
                          _miniBadge(
                            'Tournament: ${t.tournamentCount}',
                            const Color(0xFF38BDF8),
                          ),
                        _miniBadge(
                          'Delivered: ${t.deliveredCount}',
                          const Color(0xFF00FF88),
                        ),
                        if (t.pendingCount > 0)
                          _miniBadge(
                            'Pending: ${t.pendingCount}',
                            const Color(0xFFF59E0B),
                          ),
                      ],
                    ),
                    if (t.memberCounts.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: t.memberCounts
                            .map(
                              (m) => _miniBadge(
                                '${m.displayName}: ${m.count}x',
                                const Color(0xFFA78BFA),
                              ),
                            )
                            .toList(),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (expanded) ...[
              Divider(height: 1, color: ThemeService.border),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                child: Column(
                  children: t.claims
                      .map((c) => _buildCompactClaimRow(c, showTeam: false))
                      .toList(),
                ),
              ),
            ],
          ],
        ),
      );
    }).toList();
  }

  List<Widget> _buildHistoryList(WeeklyClaimReport report) {
    if (report.history.isEmpty) {
      return [_buildEmptyState('No weekly reward claim history for this filter.')];
    }
    return report.history
        .map(
          (c) => Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: ThemeService.card,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: ThemeService.border),
            ),
            child: _buildCompactClaimRow(c, showUser: true, showTeam: true),
          ),
        )
        .toList();
  }

  Widget _buildCompactClaimRow(
    WeeklyClaimRecord c, {
    bool showUser = true,
    bool showTeam = true,
  }) {
    final Color statusColor = c.isDelivered
        ? const Color(0xFF00FF88)
        : const Color(0xFFF59E0B);
    final String timeStr = c.claimedAtUtc != null
        ? LocalTimeUtils.formatLocal(c.claimedAtUtc!, 'dd MMM, hh:mm a')
        : c.claimedWeekKey;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  [
                    if (showUser) c.userDisplayName,
                    if (showTeam) c.teamName,
                    if (c.claimCode.isNotEmpty) c.claimCode,
                  ].join(' • '),
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontSize: 12.2,
                    fontWeight: FontWeight.w800,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: statusColor.withOpacity(0.5)),
                ),
                child: Text(
                  c.isDelivered ? 'Delivered' : 'Pending',
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _miniBadge(c.gameLabel, const Color(0xFF38BDF8)),
              _miniBadge(
                c.isTournament ? 'Tournament' : 'Weekly #1',
                c.isTournament
                    ? const Color(0xFFA78BFA)
                    : const Color(0xFFFFB800),
              ),
              if (c.rewardLabel.isNotEmpty)
                _miniBadge(c.rewardLabel, ThemeService.textSecondary),
              if (c.playerUid.isNotEmpty)
                _miniBadge('UID: ${c.playerUid}', ThemeService.textSecondary),
              _miniBadge(timeStr, ThemeService.textSecondary),
            ],
          ),
        ],
      ),
    );
  }

  Widget _miniBadge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.32)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10.2,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _buildEmptyState(String msg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 28),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ThemeService.border),
      ),
      child: Column(
        children: [
          Icon(
            Icons.analytics_outlined,
            color: ThemeService.textSecondary.withOpacity(0.6),
            size: 36,
          ),
          const SizedBox(height: 10),
          Text(
            msg,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
