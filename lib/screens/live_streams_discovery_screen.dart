// ============================================================================
// LIVE STREAMS DISCOVERY SCREEN & FEED BANNER
// File: lib/screens/live_streams_discovery_screen.dart
//
// Provides:
//   1. `LiveStreamsFeedBanner`: Compact TikTok / YouTube Live horizontal
//      discovery bar with a Verified-only "Go Live" action and active live
//      stream cards.
//   2. `LiveStreamsDiscoveryScreen`: Full discovery screen filtering active
//      live streams by game category with live viewer counters, host avatars,
//      stream titles, and Verified-only "Go Live" / public "Watch Live" actions.
// ============================================================================

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../models/live_stream_model.dart';
import '../services/live_stream_service.dart';
import '../services/theme_service.dart';
import '../widgets/gamer_avatar.dart';
import 'live_stream_room_screen.dart';
import 'verification_screen.dart';

/// Shared helper to gate "Go Live" behind Verified (Blue Tick) status.
/// Non-verified users see a clear explanation modal with a direct button to
/// open `VerificationScreen`, while still being able to watch any live stream.
Future<void> openVerifiedGoLiveStudio(BuildContext context) async {
  final liveService = LiveStreamService();
  final verified = await liveService.checkCanCurrentUserGoLive();
  if (!context.mounted) return;

  if (verified) {
    liveService.clearActiveStreamState();
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const LiveStreamRoomScreen(isHost: true),
      ),
    );
    await liveService.fetchActiveLiveStreams();
    return;
  }

  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: const Color(0xFF161B26),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: const Color(0xFF1877F2).withOpacity(0.6),
          width: 1.2,
        ),
      ),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: const Color(0xFF1877F2).withOpacity(0.16),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.verified_rounded,
              color: Color(0xFF1877F2),
              size: 22,
            ),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Verified Blue Tick Required',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w900,
                fontSize: 16.5,
              ),
            ),
          ),
        ],
      ),
      content: const Text(
        'Only Verified (Blue Tick) accounts can host a live stream. You can still watch and chat in any active live stream!',
        style: TextStyle(
          color: Colors.white70,
          fontSize: 13.5,
          height: 1.4,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text(
            'Close',
            style: TextStyle(
              color: Colors.white70,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF1877F2),
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          onPressed: () {
            Navigator.pop(ctx);
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const VerificationScreen(),
              ),
            );
          },
          icon: const Icon(Icons.verified_rounded, size: 16),
          label: const Text(
            'Get Blue Tick',
            style: TextStyle(fontWeight: FontWeight.w900),
          ),
        ),
      ],
    ),
  );
}

class LiveStreamsFeedBanner extends StatefulWidget {
  const LiveStreamsFeedBanner({super.key});

  @override
  State<LiveStreamsFeedBanner> createState() => _LiveStreamsFeedBannerState();
}

class _LiveStreamsFeedBannerState extends State<LiveStreamsFeedBanner> {
  final LiveStreamService _liveService = LiveStreamService();
  late final Stream<List<LiveStreamModel>> _activeStreamsStream;

  @override
  void initState() {
    super.initState();
    _liveService.ensureRealtimeSubscriptionStarted();
    _activeStreamsStream = _liveService.watchActiveLiveStreams();
  }

  void _openGoLive(BuildContext context) {
    openVerifiedGoLiveStudio(context);
  }

  Future<void> _openWatchLive(
    BuildContext context,
    LiveStreamModel stream,
  ) async {
    if (!stream.isLive ||
        stream.status.trim().toLowerCase() != 'live' ||
        _liveService.isStreamEnded(stream.id)) {
      _liveService.markStreamEndedLocally(stream.id);
      return;
    }
    final currentUid = _liveService.currentUserId;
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
    await _liveService.fetchActiveLiveStreams();
  }

  void _openDiscoveryScreen(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const LiveStreamsDiscoveryScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = ThemeService.isDarkMode;

    return StreamBuilder<List<LiveStreamModel>>(
      stream: _activeStreamsStream,
      initialData: _liveService.sanitizeAndDeduplicateLiveStreams(
        _liveService.activeStreamsNotifier.value,
      ),
      builder: (context, snapshot) {
        final rawStreams =
            snapshot.data ?? _liveService.activeStreamsNotifier.value;
        final streams =
            _liveService.sanitizeAndDeduplicateLiveStreams(rawStreams);

        return Container(
          margin: const EdgeInsets.fromLTRB(8, 8, 8, 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: streams.isNotEmpty
                  ? const Color(0xFFFF2D55).withOpacity(0.45)
                  : ThemeService.border,
              width: 1.1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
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
                          size: 13,
                        ),
                        SizedBox(width: 4),
                        Text(
                          'LIVE',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.6,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      streams.isEmpty
                          ? 'Live Gaming Streams'
                          : '${streams.length} Active Live ${streams.length == 1 ? 'Stream' : 'Streams'}',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 13.5,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: () => _openDiscoveryScreen(context),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      'Explore All',
                      style: TextStyle(
                        color: Color(0xFF1877F2),
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFF2D55),
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: const Size(0, 32),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                    onPressed: () => _openGoLive(context),
                    icon: const Icon(Icons.videocam_rounded, size: 15),
                    label: const Text(
                      'Go Live',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ],
              ),
              if (streams.isNotEmpty) ...[
                const SizedBox(height: 10),
                SizedBox(
                  height: 92,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: streams.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 10),
                    itemBuilder: (context, index) {
                      final stream = streams[index];
                      return _buildCompactStreamCard(context, stream, isDark);
                    },
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildCompactStreamCard(
    BuildContext context,
    LiveStreamModel stream,
    bool isDark,
  ) {
    return GestureDetector(
      onTap: () => _openWatchLive(context, stream),
      child: Container(
        width: 215,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: ThemeService.cardSecondary,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: const Color(0xFFFF2D55).withOpacity(0.45),
          ),
        ),
        child: Row(
          children: [
            Stack(
              clipBehavior: Clip.none,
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
                    radius: 22,
                  ),
                ),
                Positioned(
                  bottom: -3,
                  left: 6,
                  right: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 1.5),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF2D55),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text(
                      'LIVE',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 8,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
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
                            fontWeight: FontWeight.w900,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                      const SizedBox(width: 3),
                      const Icon(
                        Icons.verified_rounded,
                        color: Color(0xFF1877F2),
                        size: 13,
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    stream.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      const Icon(
                        Icons.remove_red_eye_rounded,
                        size: 12,
                        color: Color(0xFFFF2D55),
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '${stream.viewerCount} watching',
                        style: const TextStyle(
                          color: Color(0xFFFF2D55),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class LiveStreamsDiscoveryScreen extends StatefulWidget {
  const LiveStreamsDiscoveryScreen({super.key});

  @override
  State<LiveStreamsDiscoveryScreen> createState() =>
      _LiveStreamsDiscoveryScreenState();
}

class _LiveStreamsDiscoveryScreenState
    extends State<LiveStreamsDiscoveryScreen> {
  String _selectedFilter = 'All';
  late final Stream<List<LiveStreamModel>> _activeStreamsStream;

  @override
  void initState() {
    super.initState();
    final liveService = LiveStreamService();
    liveService.ensureRealtimeSubscriptionStarted();
    _activeStreamsStream = liveService.watchActiveLiveStreams();
  }

  List<String> get _filters => [
        'All',
        ...LiveStreamService.streamGameCategories,
      ];

  void _openGoLive() {
    openVerifiedGoLiveStudio(context);
  }

  Future<void> _openWatchLive(LiveStreamModel stream) async {
    final liveService = LiveStreamService();
    if (!stream.isLive ||
        stream.status.trim().toLowerCase() != 'live' ||
        liveService.isStreamEnded(stream.id)) {
      liveService.markStreamEndedLocally(stream.id);
      if (mounted) setState(() {});
      return;
    }
    final currentUid = liveService.currentUserId;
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
    await liveService.fetchActiveLiveStreams();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return Scaffold(
          backgroundColor: ThemeService.bg,
          appBar: AppBar(
            backgroundColor: ThemeService.appBarBg,
            elevation: ThemeService.isDarkMode ? 0 : 1,
            title: Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF2D55),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.sensors_rounded,
                          color: Colors.white, size: 14),
                      SizedBox(width: 4),
                      Text(
                        'LIVE',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  'Live Streams',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 18,
                  ),
                ),
              ],
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFF2D55),
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                  ),
                  onPressed: _openGoLive,
                  icon: const Icon(Icons.videocam_rounded, size: 16),
                  label: const Text(
                    'Go Live',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ],
          ),
          body: Column(
            children: [
              // High-Contrast Game Category Filter Bar
              Container(
                height: 50,
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: _filters.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, idx) {
                    final cat = _filters[idx];
                    final isSelected = cat == _selectedFilter;
                    return GestureDetector(
                      onTap: () => setState(() => _selectedFilter = cat),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? const Color(0xFFFF2D55)
                              : ThemeService.card,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: isSelected
                                ? const Color(0xFFFF2D55)
                                : ThemeService.border,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          cat,
                          style: TextStyle(
                            color: isSelected
                                ? Colors.white
                                : ThemeService.textPrimary,
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),

              Expanded(
                child: StreamBuilder<List<LiveStreamModel>>(
                  stream: _activeStreamsStream,
                  initialData:
                      LiveStreamService().sanitizeAndDeduplicateLiveStreams(
                    LiveStreamService().activeStreamsNotifier.value,
                  ),
                  builder: (context, snapshot) {
                    final rawStreams = snapshot.data ??
                        LiveStreamService().activeStreamsNotifier.value;
                    final allStreams = LiveStreamService()
                        .sanitizeAndDeduplicateLiveStreams(rawStreams);
                    final filtered = _selectedFilter == 'All'
                        ? allStreams
                        : allStreams
                            .where((s) =>
                                s.gameName.toLowerCase() ==
                                _selectedFilter.toLowerCase())
                            .toList();

                    return RefreshIndicator(
                      color: const Color(0xFFFF2D55),
                      onRefresh: () =>
                          LiveStreamService().fetchActiveLiveStreams(),
                      child: filtered.isEmpty
                          ? ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              children: [
                                SizedBox(
                                  height:
                                      MediaQuery.of(context).size.height * 0.65,
                                  child: _buildEmptyLiveState(),
                                ),
                              ],
                            )
                          : GridView.builder(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.all(12),
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                mainAxisSpacing: 12,
                                crossAxisSpacing: 12,
                                childAspectRatio: 0.72,
                              ),
                              itemCount: filtered.length,
                              itemBuilder: (context, index) {
                                final stream = filtered[index];
                                return _buildVerticalLiveStreamCard(stream);
                              },
                            ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildVerticalLiveStreamCard(LiveStreamModel stream) {
    final thumb = stream.thumbnailUrl.isNotEmpty
        ? stream.thumbnailUrl
        : stream.hostAvatar;

    return GestureDetector(
      onTap: () => _openWatchLive(stream),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Background cover or gradient
            if (thumb.isNotEmpty && thumb.startsWith('https://'))
              CachedNetworkImage(
                imageUrl: thumb,
                fit: BoxFit.cover,
                errorWidget: (_, __, ___) => _buildFallbackCardBackground(),
              )
            else
              _buildFallbackCardBackground(),

            // Gradient overlay
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withOpacity(0.55),
                    Colors.transparent,
                    Colors.black.withOpacity(0.88),
                  ],
                  stops: const [0.0, 0.45, 1.0],
                ),
              ),
            ),

            // Top Row: LIVE badge + Viewer Count
            Positioned(
              top: 10,
              left: 10,
              right: 10,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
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
                          size: 11,
                        ),
                        SizedBox(width: 3),
                        Text(
                          'LIVE',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.remove_red_eye_rounded,
                          color: Colors.white,
                          size: 11,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          '${stream.viewerCount}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // Bottom Info: Host Avatar, Name (with Blue Tick), Stream Title & Single Selected Game Badge
            Positioned(
              left: 10,
              right: 10,
              bottom: 10,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF00FF88).withOpacity(0.2),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: const Color(0xFF00FF88).withOpacity(0.6),
                        width: 0.7,
                      ),
                    ),
                    child: Text(
                      stream.gameName,
                      style: const TextStyle(
                        color: Color(0xFF00FF88),
                        fontSize: 9.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    stream.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      fontSize: 12.5,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      GamerAvatar(
                        photoUrl: stream.hostAvatar,
                        displayName: stream.hostName,
                        radius: 12,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          stream.hostName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 3),
                      const Icon(
                        Icons.verified_rounded,
                        color: Color(0xFF1877F2),
                        size: 13,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFallbackCardBackground() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF1E293B),
            Color(0xFF0F172A),
          ],
        ),
      ),
      child: const Center(
        child: Icon(
          Icons.live_tv_rounded,
          color: Colors.white24,
          size: 46,
        ),
      ),
    );
  }

  Widget _buildEmptyLiveState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: const Color(0xFFFF2D55).withOpacity(0.14),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.sensors_rounded,
                color: Color(0xFFFF2D55),
                size: 44,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'No One Is Live Right Now',
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 17,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Verified (Blue Tick) gamers can start a live gaming broadcast and notify their Squad & Allies! Everyone can watch live streams.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 13,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 18),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFFF2D55),
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: _openGoLive,
              icon: const Icon(Icons.videocam_rounded, size: 18),
              label: const Text(
                'Start Live Stream',
                style: TextStyle(fontWeight: FontWeight.w900),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
