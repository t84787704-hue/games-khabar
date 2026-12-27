// ===============================================================================
// CLEAN TOURNAMENT MANAGEMENT TAB — Single View with Floating/Bottom Create Button
// ===============================================================================

import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../services/supabase_service.dart';
import '../services/team_service.dart';
import '../services/theme_service.dart';
import 'tournament_bracket_screen.dart';

class AdminTournamentsTab extends StatefulWidget {
  const AdminTournamentsTab({super.key});

  @override
  State<AdminTournamentsTab> createState() => AdminTournamentsTabState();
}

class AdminTournamentsTabState extends State<AdminTournamentsTab> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String _gameFilter = 'All';

  // 👇 14 گیمز کی مکمل لسٹ
  final List<String> _gameList = [
    'Free Fire',
    'PUBG Mobile',
    'Call Of Duty',
    'Clash Royale',
    'BGMI',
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

  // 👇 ہر گیم کے لیے مخصوص نقشے (Maps)
  final Map<String, List<String>> _gameMaps = {
    'Free Fire': ['Bermuda', 'Purgatory', 'Kalahari', 'Alpine', 'NeXTerra'],
    'Garena Free Fire Max': ['Bermuda', 'Purgatory', 'Kalahari', 'Alpine', 'NeXTerra'],
    'PUBG Mobile': ['Erangel', 'Miramar', 'Sanhok', 'Vikendi', 'Livik', 'Nusa'],
    'BGMI': ['Erangel', 'Miramar', 'Sanhok', 'Vikendi', 'Livik', 'Nusa'],
    'Call Of Duty': ['Isolated', 'Blackout', 'Alcatraz', 'Rebirth Island'],
    'Clash Royale': ['Arena 1', 'Arena 5', 'Arena 9', 'Legendary Arena'],
    'Clash of Clans': ['Home Village', 'Builder Base', 'Clan Capital'],
    'Minecraft': ['Survival World', 'Creative World', 'Skyblock'],
    'eFootball': ['Camp Nou', 'Old Trafford', 'Allianz Stadium', 'San Siro'],
    'Asphalt 9': ['San Francisco', 'Shanghai', 'Cairo', 'Himalayas'],
    'Brawl Stars': ['Gem Grab', 'Brawl Ball', 'Heist', 'Showdown'],
    'Stumble Guys': ['Lost Temple', 'Super Slide', 'Over and Under', 'Rush Hour'],
    'Ludo': ['Classic Board', 'Quick Ludo'],
    '8 Ball Pool': ['London', 'Sydney', 'Moscow', 'Las Vegas'],
  };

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
      return 'Locked: 2 Competitors • 1v1 (1 Player/Slot)';
    }
    final slots = maxSlots > 0 ? maxSlots : 0;
    final lower = format.trim().toLowerCase();
    if (lower.contains('solo')) {
      final label = slots == 1 ? 'Player' : 'Players';
      return '$slots $label • up to $slots ${label.toLowerCase()} (1 Slot = 1 Player)';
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

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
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
      await SupabaseService.client.from('tournaments').delete().eq('id', id);
      if (mounted) {
        setState(() {}); // Refresh list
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
            content: Text('Error deleting tournament: $e'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openCreateEditTournamentModal(
          initialGame: _gameFilter != 'All' ? _gameFilter : null,
        ),
        backgroundColor: const Color(0xFF00FF88),
        foregroundColor: const Color(0xFF0B0F14),
        icon: const Icon(Icons.add_rounded, size: 20),
        label: const Text(
          'Create Tournament',
          style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
        ),
      ),
      body: Column(
        children: [
          // Search & Game Filter Header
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
                    prefixIcon: const Icon(Icons.search_rounded, color: Color(0xFF00FF88), size: 18),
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
          // Tournaments List (Stable FutureBuilder)
          Expanded(
            child: FutureBuilder<List<Map<String, dynamic>>>(
              future: SupabaseService.client
                  .from('tournaments')
                  .select('*')
                  .order('created_at', ascending: false),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator(color: Color(0xFF00FF88)));
                }

                if (snapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text('Error loading: ${snapshot.error}', style: const TextStyle(color: Colors.red)),
                    ),
                  );
                }

                final list = snapshot.data ?? [];
                var filtered = list.where((item) {
                  final game = (item['game_name'] ?? item['game'] ?? '').toString().toLowerCase();
                  final title = (item['title'] ?? item['name'] ?? '').toString().toLowerCase();

                  if (_gameFilter != 'All' && !game.contains(_gameFilter.toLowerCase())) {
                    return false;
                  }
                  if (_searchQuery.isNotEmpty && !title.contains(_searchQuery)) {
                    return false;
                  }
                  return true;
                }).toList();

                if (filtered.isEmpty) {
                  return Center(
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
                              border: Border.all(color: ThemeService.border),
                            ),
                            child: const Icon(Icons.emoji_events_outlined, color: Color(0xFFFFD700), size: 48),
                          ),
                          const SizedBox(height: 16),
                          Text('No Tournaments Found', style: TextStyle(color: ThemeService.textPrimary, fontSize: 16, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 6),
                          Text('Tap the "Create Tournament" button below to launch a new match!', textAlign: TextAlign.center, style: TextStyle(color: ThemeService.textSecondary, fontSize: 12)),
                        ],
                      ),
                    ),
                  );
                }

                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 80),
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    return _buildTournamentCard(filtered[index]);
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTournamentCard(Map<String, dynamic> data) {
    final id = data['id']?.toString() ?? '';
    final title = (data['title'] ?? data['name'] ?? 'Untitled Tournament').toString();
    final game = (data['game_name'] ?? data['game'] ?? 'BGMI').toString();
    final format = (data['match_format'] ?? data['format'] ?? 'Squad 4v4').toString();
    final prizePool = data['prize_pool'] ?? data['prize'] ?? '1000';
    final entryFee = data['entry_fee'] ?? 'Free';
    final maxSlots = TeamService.resolveMaxSlotsForTournament(
      data,
      formatOverride: format,
    );
    final joinedSlots = int.tryParse((data['joined_teams_count'] ?? data['current_teams'] ?? data['teams_joined'] ?? 0).toString()) ?? 0;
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

    final bool isSlotsFull = maxSlots > 0 && joinedSlots >= maxSlots;
    final bool isEntryWindowClosed = matchTimeUtc != null &&
        !DateTime.now()
            .toUtc()
            .isBefore(matchTimeUtc.subtract(const Duration(minutes: 3)));
    final bool isCancelledUnder2 = (status != 'completed' &&
            isEntryWindowClosed &&
            roomId.isEmpty &&
            joinedSlots < 2 &&
            (status == 'cancelled' || joinedSlots < 2)) ||
        (matchTimeUtc == null && status == 'cancelled');

    Color statusColor = const Color(0xFF38BDF8);
    String statusText = 'UPCOMING';
    if (status == 'completed') {
      statusColor = const Color(0xFF00FF88);
      statusText = 'COMPLETED ✓';
    } else if (isCancelledUnder2) {
      statusColor = const Color(0xFFFF4655);
      statusText =
          entryFeeCoins > 0 ? 'CANCELLED (REFUNDED)' : 'CANCELLED (< 2 TEAMS)';
    } else if (status == 'live') {
      statusColor = const Color(0xFFFF4655);
      statusText = 'LIVE 🔴';
    } else if (isSlotsFull) {
      statusColor = const Color(0xFFFF8A00);
      statusText = 'SLOTS FULL 🔒';
    } else if (isEntryWindowClosed) {
      statusColor = const Color(0xFFFF8A00);
      statusText = 'ENTRY LOCKED 🔒';
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: status == 'live' ? const Color(0xFFFF4655).withOpacity(0.5) : ThemeService.border),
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
                    color: const Color(0xFF00FF88).withOpacity(0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: const Color(0xFF00FF88).withOpacity(0.3)),
                  ),
                  child: Text(
                    game,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFF00FF88),
                      fontWeight: FontWeight.bold,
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
                      color: ThemeService.cardSecondary,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '$format • ${_getFormatSlotMeaning(format)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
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
                  border: Border.all(color: statusColor.withOpacity(0.4)),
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
          const SizedBox(height: 10),
          Text(title, style: TextStyle(color: ThemeService.textPrimary, fontSize: 15, fontWeight: FontWeight.w900)),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(Icons.calendar_today_rounded, size: 13, color: ThemeService.textSecondary),
              const SizedBox(width: 5),
              Text(formattedDate, style: TextStyle(color: ThemeService.textSecondary, fontSize: 11.5)),
              const SizedBox(width: 8),
              const Icon(Icons.lock_clock_rounded, size: 13, color: Color(0xFFFF8A00)),
              const SizedBox(width: 4),
              const Expanded(
                child: Text(
                  'Room 10–15m • Locks 2–3m before • Win Proof +20m',
                  style: TextStyle(color: Color(0xFFFF8A00), fontSize: 11, fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Builder(
            builder: (context) {
              final String rewardLabel =
                  TeamService.getTournamentRewardDisplayLabel(
                data,
                compact: true,
                formatOverride: format,
              );
              return Row(
                children: [
                  if (rewardLabel.isNotEmpty) ...[
                    Text(
                      TeamService.isWeeklyRewardTournament(data)
                          ? '💎 Weekly: '
                          : '🏆 Regular: ',
                      style: const TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                    Flexible(
                      child: Text(
                        rewardLabel,
                        style: TextStyle(
                          color: TeamService.isWeeklyRewardTournament(data)
                              ? const Color(0xFFFFD700)
                              : const Color(0xFF00FF88),
                          fontWeight: FontWeight.bold,
                          fontSize: 11.5,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  const Text('🎟️ Fee: ', style: TextStyle(color: Colors.grey, fontSize: 12)),
                  Text(
                    TeamService.getTournamentEntryFeeDisplayLabel(data, compact: true),
                    style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold, fontSize: 11.5),
                  ),
                  const Spacer(),
                  Text('Slots: $joinedSlots/$maxSlots (${_getMaxSlotsHelperText(format, maxSlots)})', style: const TextStyle(color: Color(0xFF38BDF8), fontWeight: FontWeight.bold, fontSize: 11.5)),
                ],
              );
            },
          ),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0xFF00FF88).withOpacity(0.08),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF00FF88).withOpacity(0.25)),
            ),
            child: Row(
              children: [
                const Icon(Icons.emoji_events_rounded, size: 14, color: Color(0xFF00FF88)),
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
                            color: ThemeService.textPrimary,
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
                const Icon(Icons.vpn_key_rounded, size: 14, color: Color(0xFFFF8A00)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    roomId.isNotEmpty ? 'Room ID: $roomId | Pass: $roomPass' : 'Room ID & Pass: Not Published Yet',
                    style: TextStyle(
                      color: roomId.isNotEmpty ? ThemeService.textPrimary : ThemeService.textSecondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                InkWell(
                  onTap: () => _openRoomCredentialModal(id, roomId, roomPass),
                  child: const Text('Set Room ⚙️', style: TextStyle(color: Color(0xFF00FF88), fontWeight: FontWeight.bold, fontSize: 11.5)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Divider(color: ThemeService.border, height: 1),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              IconButton(
                icon: const Icon(Icons.account_tree_rounded, color: Color(0xFFFFD700), size: 20),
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
                icon: const Icon(Icons.edit_note_rounded, color: Color(0xFF38BDF8), size: 20),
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
    );
  }

  void _openCreateEditTournamentModal({Map<String, dynamic>? existingData, String? initialGame}) {
    final isEdit = existingData != null;
    bool isWeeklyRewardMode = isEdit
        ? TeamService.isWeeklyRewardTournament(existingData)
        : false;
    final int existingGCoinsReward = isEdit && !isWeeklyRewardMode
        ? TeamService.parseRegularTournamentGCoinsReward(existingData)
        : 0;
    final int existingWeeklyFeePerPlayer = isEdit && isWeeklyRewardMode
        ? ((int.tryParse((existingData['entry_fee_per_player'] ?? '').toString()) ??
                TeamService.weeklyRewardEntryFeePerPlayer)
            .clamp(0, 100000))
        : TeamService.weeklyRewardEntryFeePerPlayer;

    final titleController = TextEditingController(text: existingData?['title'] ?? '');
    final regularGCoinsController = TextEditingController(
      text: existingGCoinsReward > 0 ? '$existingGCoinsReward' : '0',
    );
    final weeklyEntryFeeController = TextEditingController(
      text: '$existingWeeklyFeePerPlayer',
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
    } else if (existingData?['game'] != null && _gameList.contains(existingData!['game'])) {
      selectedGame = existingData['game'];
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

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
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
          final parsedSlots = isDuel1v1Selected
              ? 2
              : (int.tryParse(slotsController.text.trim()) ?? 0);
          final slotMeaningText = _getFormatSlotMeaning(selectedFormat);
          final maxSlotsHelperText =
              _getMaxSlotsHelperText(selectedFormat, parsedSlots);
          final int parsedRegularCoins =
              (int.tryParse(regularGCoinsController.text.trim()) ?? 0)
                  .clamp(0, 1000000);
          final int parsedWeeklyFeePerPlayer =
              (int.tryParse(weeklyEntryFeeController.text.trim()) ??
                      TeamService.weeklyRewardEntryFeePerPlayer)
                  .clamp(0, 100000);
          final int weeklyFeeSlotMultiplier =
              TeamService.isSinglePlayerSlotFormat(selectedFormat)
                  ? 1
                  : (selectedFormat.trim().toLowerCase() == 'duo' ? 2 : 4);
          final int parsedWeeklyFeePerTeam =
              parsedWeeklyFeePerPlayer * weeklyFeeSlotMultiplier;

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
                      IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: ChoiceChip(
                          label: const Text('Regular / Daily (Free)', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                          selected: !isWeeklyRewardMode,
                          selectedColor: const Color(0xFF00FF88).withOpacity(0.25),
                          onSelected: (_) => setModalState(() => isWeeklyRewardMode = false),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ChoiceChip(
                          label: const Text('Weekly Reward (1,500 PKR)', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                          selected: isWeeklyRewardMode,
                          selectedColor: const Color(0xFFFFB800).withOpacity(0.25),
                          onSelected: (_) => setModalState(() {
                            isWeeklyRewardMode = true;
                          }),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: titleController,
                    style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: isWeeklyRewardMode
                          ? 'Weekly Reward Tournament Title'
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
                            helperText: slotMeaningText,
                            helperMaxLines: 2,
                            helperStyle: const TextStyle(
                              color: Color(0xFF00FF88),
                              fontSize: 11,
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
                  if (isWeeklyRewardMode) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFB800).withOpacity(0.12),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFFFB800).withOpacity(0.5)),
                      ),
                      child: Text(
                        'Weekly Reward Pool: ${TeamService.matchesGameName(selectedGame, 'PUBG Mobile') ? '1,500 PKR (660 UC)' : (TeamService.matchesGameName(selectedGame, 'Free Fire') ? '1,500 PKR (520 Diamonds)' : '1,500 PKR ($selectedGame Reward)')} • Entry: $parsedWeeklyFeePerTeam G-Coins ($parsedWeeklyFeePerPlayer/player)',
                        style: const TextStyle(color: Color(0xFFFFB800), fontWeight: FontWeight.w800, fontSize: 11.5),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: weeklyEntryFeeController,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setModalState(() {}),
                      style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Entry Fee (G-Coins / Player)',
                        helperText: 'Squad Total: $parsedWeeklyFeePerTeam G-Coins ($parsedWeeklyFeePerPlayer/player)',
                        helperStyle: const TextStyle(
                          color: Color(0xFFFFB800),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                        filled: true,
                        fillColor: ThemeService.cardSecondary,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ] else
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
                                      : '+25 Pts Only (No PKR/UC/Diamonds)'),
                              helperMaxLines: 2,
                              helperStyle: const TextStyle(
                                color: Color(0xFF00FF88),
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
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () {
                              ScaffoldMessenger.of(ctx).hideCurrentSnackBar();
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Entry Fee is locked to Free (0 G-Coins) in Regular / Daily mode. Switch to Weekly Reward mode to configure entry fee.',
                                  ),
                                  behavior: SnackBarBehavior.floating,
                                  duration: Duration(seconds: 3),
                                ),
                              );
                            },
                            child: InputDecorator(
                              decoration: InputDecoration(
                                labelText: 'Entry Fee',
                                suffixIcon: Icon(
                                  Icons.lock_outline_rounded,
                                  size: 16,
                                  color: ThemeService.textSecondary,
                                ),
                                filled: true,
                                fillColor: ThemeService.cardSecondary,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              child: const Text(
                                'Free (0 G-Coins)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: Color(0xFF00FF88), fontWeight: FontWeight.w900, fontSize: 13),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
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
                                ? const Icon(
                                    Icons.lock_outline_rounded,
                                    size: 16,
                                    color: Color(0xFF00FF88),
                                  )
                                : null,
                            helperText: maxSlotsHelperText,
                            helperMaxLines: 2,
                            helperStyle: TextStyle(
                              color: isDuel1v1Selected
                                  ? const Color(0xFF00FF88)
                                  : const Color(0xFF38BDF8),
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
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
                                color: parsedSlots == preset
                                    ? const Color(0xFF00FF88).withOpacity(0.18)
                                    : ThemeService.cardSecondary,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: parsedSlots == preset
                                      ? const Color(0xFF00FF88)
                                      : ThemeService.border,
                                ),
                              ),
                              child: Text(
                                preset == 48 || preset == 50
                                    ? '$preset'
                                    : '$preset (Test)',
                                style: TextStyle(
                                  color: parsedSlots == preset
                                      ? const Color(0xFF00FF88)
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
                          const Icon(Icons.access_time_filled_rounded, color: Color(0xFF00FF88), size: 18),
                          const SizedBox(width: 8),
                          Text(
                            'Match Time: ${DateFormat('dd MMM yyyy, hh:mm a').format(selectedDateTime)}',
                            style: TextStyle(color: ThemeService.textPrimary, fontSize: 12.5, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF00FF88).withOpacity(0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF00FF88).withOpacity(0.3)),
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
                            Row(
                              children: [
                                const Icon(Icons.shield_rounded, color: Color(0xFF00FF88), size: 16),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Tournament Rules Preview ($selectedFormat • $maxSlotsHelperText)',
                                    style: const TextStyle(
                                      color: Color(0xFF00FF88),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                              ],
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
                                  color: ThemeService.textPrimary,
                                  fontSize: isRtl ? 12 : 11.5,
                                  height: isRtl ? 1.55 : 1.4,
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: ElevatedButton(
                      onPressed: () async {
                        final title = titleController.text.trim();
                        if (title.isEmpty) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            const SnackBar(content: Text('Please enter a tournament title!'), backgroundColor: Color(0xFFFF4655)),
                          );
                          return;
                        }

                        final maxSlotsVal =
                            TeamService.isDuel1v1Format(selectedFormat)
                                ? 2
                                : (int.tryParse(slotsController.text.trim()) ??
                                        TeamService.defaultMaxSlotsForFormat(
                                          selectedFormat,
                                        ))
                                    .clamp(2, 100);
                        final matchTimeUtc = selectedDateTime.toUtc();
                        final int regularGCoinsVal = isWeeklyRewardMode
                            ? 0
                            : (int.tryParse(regularGCoinsController.text.trim()) ?? 0)
                                .clamp(0, 1000000);
                        final String effectiveFormat = selectedFormat;
                        final String encodedRules =
                            TeamService.encodeRulesWithTournamentMode(
                          rawRules: rulesController.text.trim(),
                          isWeeklyReward: isWeeklyRewardMode,
                          regularGCoinsReward: regularGCoinsVal,
                          matchFormat: effectiveFormat,
                        );
                        final int effectiveWeeklyPerPlayer =
                            (int.tryParse(weeklyEntryFeeController.text.trim()) ??
                                    TeamService.weeklyRewardEntryFeePerPlayer)
                                .clamp(0, 100000);
                        final int effectiveWeeklyPerTeam =
                            effectiveWeeklyPerPlayer * weeklyFeeSlotMultiplier;
                        // 🔒 SECURE PAYLOAD: Sending both 'game_name' and 'game' + tournament mode
                        final payload = <String, dynamic>{
                          'title': title,
                          'game_name': selectedGame,
                          'game': selectedGame,
                          'match_format': effectiveFormat,
                          'tournament_type': isWeeklyRewardMode
                              ? TeamService.tournamentModeWeeklyReward
                              : TeamService.tournamentModeRegular,
                          'is_weekly_reward': isWeeklyRewardMode,
                          'prize_pool': isWeeklyRewardMode
                              ? '${TeamService.weeklyRewardPoolPkr}'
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
                          'max_slots': maxSlotsVal,
                          'max_teams': maxSlotsVal,
                          'map_name': selectedMap,
                          'room_id': roomIdController.text.trim(),
                          'room_password': roomPassController.text.trim(),
                          'match_time': matchTimeUtc.toIso8601String(),
                          'rules': encodedRules,
                          'status': 'upcoming',
                          'updated_at': DateTime.now().toUtc().toIso8601String(),
                        };

                        try {
                          if (!isEdit) {
                            final creatorUid =
                                SupabaseService.client.auth.currentUser?.id.trim() ??
                                    '';
                            if (creatorUid.isNotEmpty) {
                              payload['created_by'] = creatorUid;
                            }
                            payload['created_at'] = DateTime.now().toUtc().toIso8601String();
                            payload['joined_teams_count'] = 0;
                          }
                          await TeamService.insertOrUpdateTournamentSafely(
                            payload: payload,
                            existingId: isEdit ? existingData['id']?.toString() : null,
                          );

                          Navigator.pop(ctx);
                          setState(() {}); // Refresh local UI state
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(isEdit ? 'Tournament Updated! 🚀' : 'Tournament Published Successfully! 🏆'),
                              backgroundColor: const Color(0xFF00FF88),
                            ),
                          );
                        } catch (e) {
                          print('=== TOURNAMENT SAVE ERROR: $e ===');
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(
                              content: Text('Error saving: $e'),
                              backgroundColor: const Color(0xFFFF4655),
                              duration: const Duration(seconds: 5),
                            ),
                          );
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF00FF88),
                        foregroundColor: const Color(0xFF0B0F14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      child: Text(isEdit ? 'Save Changes' : 'Publish Tournament 🚀', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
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

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Update Room Credentials 🔐', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: idController, decoration: const InputDecoration(labelText: 'Custom Room ID')),
            const SizedBox(height: 8),
            TextField(controller: passController, decoration: const InputDecoration(labelText: 'Room Password')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              await SupabaseService.client.from('tournaments').update({
                'room_id': idController.text.trim(),
                'room_password': passController.text.trim(),
              }).eq('id', id);
              if (mounted) {
                Navigator.pop(ctx);
                setState(() {}); // Refresh list
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF00FF88), foregroundColor: Colors.black),
            child: const Text('Save & Publish'),
          ),
        ],
      ),
    );
  }
}
