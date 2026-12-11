import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/game_model.dart';
import '../widgets/game_card.dart';
import 'tournaments_screen.dart';
import '../services/network_resilience_service.dart';
import '../services/theme_service.dart';
import '../services/supabase_service.dart';

class GamesScreen extends StatefulWidget {
  const GamesScreen({super.key});

  @override
  State<GamesScreen> createState() => _GamesScreenState();
}

class _GamesScreenState extends State<GamesScreen> {
  final List<GameModel> games = const [
    GameModel(
      title: 'Free Fire',
      imageUrl: 'https://cdn.wildflamestudio.com/common/web_event/official2.ff.garena.all/20269/53c120cc950c9ead6beb2f5f6d8aadff.jpg',
      playedCount: '5.9M',
    ),
    GameModel(
      title: 'PUBG Mobile',
      imageUrl: 'https://encrypted-tbn0.gstatic.com/images?q=tbn:ANd9GcQ-BQE_ofOS2fsnUVUfY1sVMcGi0_v4MvjecvwhU1mAcQR-zTlZtlDU48OP&s=10',
      playedCount: '3.9M',
    ),
    GameModel(
      title: 'Call Of Duty',
      imageUrl: 'https://i.pinimg.com/736x/2c/68/00/2c68004e2013ffe544dd18688a4527d5.jpg',
      playedCount: '1.8M',
    ),
    GameModel(
      title: 'Clash Royale',
      imageUrl: 'https://e.snmc.io/lk/f/x/88886e931ef24bc6ddad648cdcf565c8/5296160',
      playedCount: '1.2M',
    ),
    GameModel(
      title: 'Candy Crush',
      imageUrl: 'https://m.media-amazon.com/images/S/compressed.photo.goodreads.com/books/1425327952i/25054190.jpg',
      playedCount: '10M+',
    ),
    GameModel(
      title: 'Garena Free Fire Max',
      imageUrl: 'https://i.pinimg.com/736x/9c/d7/47/9cd74769ab0b1ca1b7a7a4a06e33f402.jpg',
      playedCount: '2.1M',
    ),
    GameModel(
      title: 'Clash of Clans',
      imageUrl: 'https://m.media-amazon.com/images/M/MV5BYWY0OTUyOGYtYjM5NC00ODAyLTkwYzYtNWVlMzI4ZDkxMjA4XkEyXkFqcGc@._V1_.jpg',
      playedCount: '2.8M',
    ),
    GameModel(
      title: 'Minecraft',
      imageUrl: 'https://thumbs.dreamstime.com/b/minecraft-logo-online-game-dirt-block-illustrations-concept-design-isolated-186775550.jpg',
      playedCount: '6.2M',
    ),
    GameModel(
      title: 'eFootball',
      imageUrl: 'https://i.ytimg.com/vi/5mLrLB1boAc/maxresdefault.jpg',
      playedCount: '1.5M',
    ),
    GameModel(
      title: 'Asphalt 9',
      imageUrl: 'https://www.cybersmile.org/wp-content/uploads/2022/09/Cybersmile-x-Asphalt-9-NFT-Fundraising-campaign-announcement.png',
      playedCount: '900K',
    ),
    GameModel(
      title: 'Brawl Stars',
      imageUrl: 'https://cdna.artstation.com/p/assets/images/images/016/603/776/large/nebojsa-bosnjak-brawl-stars-logo.jpg?1552776881',
      playedCount: '3.1M',
    ),
    GameModel(
      title: 'Stumble Guys',
      imageUrl: 'https://live-assets2.web.stumbleguys.com/cms/STG_Reward_Rush_Weekend_1920x1080_57ad1ab000.png',
      playedCount: '1.9M',
    ),
    GameModel(
      title: 'Ludo',
      imageUrl: 'https://static0.gamerantimages.com/wordpress/wp-content/uploads/2025/03/mixcollage-05-mar-2025-09-03-am-8578.jpg',
      playedCount: '10M+',
    ),
    GameModel(
      title: '8 Ball Pool',
      imageUrl: 'https://static0.gamerantimages.com/wordpress/wp-content/uploads/2025/03/mixcollage-05-mar-2025-09-05-am-9226.jpg?w=1200&h=1200&fit=crop',
      playedCount: '8.5M',
    ),
  ];

  static const String _countsCachePrefsKey = 'cached_games_tournament_counts_v1';
  static Map<String, int>? _cachedTournamentCounts;
  static DateTime? _lastTournamentCountsFetch;

  Map<String, int> _tournamentCounts = {};
  bool _isLoading = true;
  Timer? _refreshTimer;
  StreamSubscription? _tournamentsSub;

  @override
  void initState() {
    super.initState();
    if (_cachedTournamentCounts != null) {
      _tournamentCounts = Map<String, int>.from(_cachedTournamentCounts!);
      _isLoading = false;
    } else {
      _loadCachedCountsFromDisk();
    }
    NetworkResilienceService.instance.retryAllNotifier.addListener(_onGlobalRetry);
    _subscribeTournaments();
  }

  void _onGlobalRetry() {
    if (mounted) _fetchAvailableTournaments();
  }

  Future<void> _loadCachedCountsFromDisk() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_countsCachePrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final loaded = <String, int>{};
          decoded.forEach((k, v) {
            final n = (v as num?)?.toInt() ?? 0;
            if (n > 0) loaded[k.toString()] = n;
          });
          if (loaded.isNotEmpty && mounted && _tournamentCounts.isEmpty) {
            _cachedTournamentCounts = Map<String, int>.from(loaded);
            setState(() {
              _tournamentCounts = loaded;
              _isLoading = false;
            });
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _saveCachedCountsToDisk(Map<String, int> counts) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_countsCachePrefsKey, jsonEncode(counts));
    } catch (_) {}
  }

  @override
  void dispose() {
    NetworkResilienceService.instance.retryAllNotifier.removeListener(_onGlobalRetry);
    _tournamentsSub?.cancel();
    _refreshTimer?.cancel();
    super.dispose();
  }

  void _subscribeTournaments() {
    if (_lastTournamentCountsFetch == null ||
        DateTime.now().difference(_lastTournamentCountsFetch!).inSeconds > 90 ||
        _cachedTournamentCounts == null) {
      _fetchAvailableTournaments();
    }

    try {
      _tournamentsSub?.cancel();
      _tournamentsSub = SupabaseService.client
          .from('tournaments')
          .stream(primaryKey: ['id'])
          .listen((data) {
        _processTournamentData(data, fromStream: true);
      }, onError: (err) {
        debugPrint('Tournament stream notice: $err');
      });
    } catch (e) {
      debugPrint('Realtime stream setup exception: $e');
    }
  }

  Future<void> _fetchAvailableTournaments() async {
    try {
      final dynamic res = await NetworkResilienceService.instance.runWithRetry(
        () async {
          try {
            return await SupabaseService.client
                .from('tournaments')
                .select('id, status, game_name, game')
                .limit(100);
          } catch (e) {
            final err = e.toString().toLowerCase();
            if (err.contains('42703') || err.contains('column') || err.contains('does not exist')) {
              return await SupabaseService.client
                  .from('tournaments')
                  .select()
                  .limit(100);
            }
            rethrow;
          }
        },
        timeout: const Duration(seconds: 10),
        maxAttempts: 3,
      );

      _lastTournamentCountsFetch = DateTime.now();
      _processTournamentData(res);
    } catch (e) {
      debugPrint('Error loading tournament availability: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _processTournamentData(dynamic items, {bool fromStream = false}) {
    final Map<String, int> counts = {};

    if (items is List) {
      for (final item in items) {
        if (item is Map) {
          final status = (item['status'] ?? 'upcoming').toString().trim().toLowerCase();
          // Tournament is active / available if not completed and not cancelled
          if (status != 'completed' && status != 'cancelled') {
            final rawGame = (item['game_name'] ?? item['game'] ?? item['gameName'] ?? '').toString().trim();
            if (rawGame.isNotEmpty) {
              final normKey = _normalizeGameKey(rawGame);
              counts[normKey] = (counts[normKey] ?? 0) + 1;
            }
          }
        }
      }
    }

    // Do not wipe known tournament badges on a transient empty realtime snapshot
    if (fromStream && counts.isEmpty && _tournamentCounts.isNotEmpty) {
      return;
    }

    _cachedTournamentCounts = Map<String, int>.from(counts);
    unawaited(_saveCachedCountsToDisk(counts));
    if (mounted) {
      setState(() {
        _tournamentCounts = counts;
        _isLoading = false;
      });
    }
  }

  String _normalizeGameKey(String raw) {
    final clean = raw.trim().toLowerCase();
    // 1. Strict separation: Check Free Fire MAX first
    if (clean.contains('max') && (clean.contains('free') || clean.contains('fire') || clean.contains('ff') || clean.contains('garena'))) {
      return 'free_fire_max';
    }
    // 2. Standard Free Fire (strictly WITHOUT max)
    if (!clean.contains('max') && (clean.contains('free fire') || clean.contains('freefire') || clean == 'ff' || clean.startsWith('ff '))) {
      return 'free_fire';
    }
    // 3. PUBG Mobile
    if (clean.contains('pubg') || clean.contains('bgmi') || clean.contains('battleground')) {
      return 'pubg_mobile';
    }
    // 4. Call Of Duty
    if (clean.contains('call of duty') || clean == 'cod' || clean == 'codm' || clean.startsWith('cod ')) {
      return 'call_of_duty';
    }
    // 5. Clash Royale
    if (clean.contains('clash royale') || clean == 'cr') {
      return 'clash_royale';
    }
    // 6. Clash of Clans
    if (clean.contains('clash of clans') || clean == 'coc') {
      return 'clash_of_clans';
    }
    // 7. Candy Crush
    if (clean.contains('candy crush')) {
      return 'candy_crush';
    }
    // 8. Minecraft
    if (clean.contains('minecraft') || clean == 'mc') {
      return 'minecraft';
    }
    // 9. eFootball
    if (clean.contains('efootball') || clean.contains('pes')) {
      return 'efootball';
    }
    // 10. Asphalt 9
    if (clean.contains('asphalt')) {
      return 'asphalt_9';
    }
    // 11. Brawl Stars
    if (clean.contains('brawl')) {
      return 'brawl_stars';
    }
    // 12. Stumble Guys
    if (clean.contains('stumble')) {
      return 'stumble_guys';
    }
    // 13. Ludo
    if (clean.contains('ludo')) {
      return 'ludo';
    }
    // 14. 8 Ball Pool
    if (clean.contains('8 ball') || clean.contains('8ball')) {
      return '8_ball_pool';
    }
    return clean;
  }

  bool _isTournamentAvailable(String title) {
    return _getTournamentCount(title) > 0;
  }

  int _getTournamentCount(String title) {
    final key = _normalizeGameKey(title);
    return _tournamentCounts[key] ?? 0;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return Scaffold(
          backgroundColor: ThemeService.bg,
          appBar: AppBar(
            title: Text(
              'All Games',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: ThemeService.textPrimary,
              ),
            ),
            backgroundColor: ThemeService.appBarBg,
            elevation: 0,
            iconTheme: IconThemeData(color: ThemeService.textPrimary),
          ),
          body: RefreshIndicator(
            onRefresh: _fetchAvailableTournaments,
            color: const Color(0xFF00FF88),
            backgroundColor: ThemeService.card,
            child: GridView.builder(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: 0.77,
              ),
              itemCount: games.length,
              itemBuilder: (context, index) {
                final game = games[index];
                final isAvailable = _isTournamentAvailable(game.title);
                final count = _getTournamentCount(game.title);

                return GameCard(
                  game: game,
                  isTournamentAvailable: isAvailable,
                  tournamentCount: count,
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => TournamentsScreen(
                          gameName: game.title.trim(),
                        ),
                      ),
                    ).then((_) => _fetchAvailableTournaments());
                  },
                );
              },
            ),
          ),
        );
      },
    );
  }
}