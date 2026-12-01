// ============================================================================
// LIVE STREAM ROOM SCREEN (HOST BROADCAST & VIEWER WATCH LIVE)
// File: lib/screens/live_stream_room_screen.dart
//
// Full-screen vertical TikTok / YouTube Live streaming room powered by
// LiveKit Flutter SDK (`livekit_client`) + Supabase Realtime:
//   - Host Mode ("Go Live"):
//       * Live front/back camera preview before & during broadcast
//       * Stream title & game category input before going live
//       * Camera flip (front/back), microphone mute/unmute, camera toggle
//       * "Go Live" & "End Stream" controls with automatic cleanup
//   - Viewer Mode ("Watch Live"):
//       * Low-latency real-time WebRTC video & audio playback in full-screen
//         vertical layout
//       * Live viewer counter, LIVE badge, host profile header
//       * Transparent scrolling live chat overlay (`public.stream_messages`)
//       * Floating animated heart reactions
//       * Automatic transition to "Live Stream Ended" screen when host ends
//         or disconnects
// ============================================================================

import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';
import '../models/live_stream_model.dart';
import '../services/live_stream_service.dart';
import '../widgets/gamer_avatar.dart';
import 'gamer_profile_screen.dart';

class LiveStreamRoomScreen extends StatefulWidget {
  /// When [isHost] is true, opens in broadcaster ("Go Live") mode.
  /// When [isHost] is false, connects to [initialStream] as a viewer ("Watch Live").
  final bool isHost;
  final LiveStreamModel? initialStream;
  final String? streamId;

  const LiveStreamRoomScreen({
    super.key,
    required this.isHost,
    this.initialStream,
    this.streamId,
  });

  @override
  State<LiveStreamRoomScreen> createState() => _LiveStreamRoomScreenState();
}

class _FloatingHeart {
  final int id;
  final Color color;
  final double horizontalOffset;
  final double size;

  const _FloatingHeart({
    required this.id,
    required this.color,
    required this.horizontalOffset,
    required this.size,
  });
}

class _LiveStreamRoomScreenState extends State<LiveStreamRoomScreen>
    with WidgetsBindingObserver {
  final LiveStreamService _liveService = LiveStreamService();
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _chatController = TextEditingController();
  final ScrollController _chatScrollController = ScrollController();

  String _selectedGame = LiveStreamService.streamGameCategories.first;
  LiveStreamModel? _activeStream;

  // LiveKit WebRTC state
  Room? _room;
  EventsListener<RoomEvent>? _roomListener;
  LocalVideoTrack? _localVideoTrack;
  LocalAudioTrack? _localAudioTrack;
  VideoTrack? _remoteHostVideoTrack;
  CameraPosition _cameraPosition = CameraPosition.front;

  bool _isMicMuted = false;
  bool _isCameraOff = false;
  bool _isPreparingPreview = false;
  bool _isStartingOrJoining = false;
  bool _isBroadcastLive = false;
  bool _isStreamEnded = false;
  bool _hasCleanedUp = false;
  bool _viewerCountIncremented = false;
  String? _connectionError;

  // Realtime subscriptions
  StreamSubscription<LiveStreamModel?>? _streamStateSub;
  StreamSubscription<List<StreamMessageModel>>? _messagesSub;
  List<StreamMessageModel> _messages = <StreamMessageModel>[];
  final Set<String> _animatedReactionMessageIds = <String>{};

  // Floating hearts overlay state
  final List<_FloatingHeart> _floatingHearts = <_FloatingHeart>[];
  int _heartSeed = 0;
  final math.Random _random = math.Random();

  // Stream duration timer
  Timer? _durationTimer;
  Duration _elapsed = Duration.zero;

  static const List<Color> _heartPalette = <Color>[
    Color(0xFFFF2D55),
    Color(0xFF00FF88),
    Color(0xFF1877F2),
    Color(0xFFFFB800),
    Color(0xFFE040FB),
    Color(0xFFFF5252),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _activeStream = widget.initialStream;
    _titleController.text =
        '${_liveService.currentUsername} Live • $_selectedGame';

    if (widget.isHost) {
      _initHostCameraPreview();
    } else {
      _initViewerSession();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.isHost && _isBroadcastLive) {
      if (state == AppLifecycleState.detached) {
        _cleanupAndEndIfNeeded();
      }
    }
  }

  Future<bool> _requestCameraAndMicPermissions() async {
    try {
      final statuses = await [
        Permission.camera,
        Permission.microphone,
      ].request();
      final camGranted = statuses[Permission.camera]?.isGranted ?? false;
      final micGranted = statuses[Permission.microphone]?.isGranted ?? false;
      return camGranted && micGranted;
    } catch (_) {
      return false;
    }
  }

  /// Initializes the local front/back camera preview for the Host before going live.
  Future<void> _initHostCameraPreview() async {
    setState(() {
      _isPreparingPreview = true;
      _connectionError = null;
    });

    final granted = await _requestCameraAndMicPermissions();
    if (!granted) {
      if (!mounted) return;
      setState(() {
        _isPreparingPreview = false;
        _connectionError =
            'Camera and Microphone permissions are required to Go Live.';
      });
      return;
    }

    try {
      final videoTrack = await LocalVideoTrack.createCameraTrack(
        CameraCaptureOptions(
          cameraPosition: _cameraPosition,
          params: VideoParametersPresets.h720_169,
        ),
      );
      final audioTrack = await LocalAudioTrack.create(
        const AudioCaptureOptions(
          noiseSuppression: true,
          echoCancellation: true,
          autoGainControl: true,
        ),
      );

      if (!mounted) {
        await videoTrack.stop();
        await audioTrack.stop();
        return;
      }

      setState(() {
        _localVideoTrack = videoTrack;
        _localAudioTrack = audioTrack;
        _isPreparingPreview = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isPreparingPreview = false;
        _connectionError = 'Unable to start camera preview: $e';
      });
    }
  }

  /// Called when the Host taps "Go Live".
  /// 1. Creates `public.live_streams` row (`status = 'live'`) & sends follower push notifications.
  /// 2. Calls `create-stream-token` Edge Function for a broadcaster LiveKit token.
  /// 3. Connects to the LiveKit Room over `wss://` and publishes camera + mic tracks.
  Future<void> _startHostBroadcast() async {
    if (_isStartingOrJoining || _isBroadcastLive) return;
    HapticFeedback.mediumImpact();

    setState(() {
      _isStartingOrJoining = true;
      _connectionError = null;
    });

    try {
      if (_localVideoTrack == null || _localAudioTrack == null) {
        await _initHostCameraPreview();
      }

      final streamTitle = _titleController.text.trim().isNotEmpty
          ? _titleController.text.trim()
          : '${_liveService.currentUsername} Live • $_selectedGame';

      // 1. Create database row & notify followers/allies
      final createdStream = await _liveService.startLiveStream(
        title: streamTitle,
        gameName: _selectedGame,
      );

      _activeStream = createdStream;
      _bindRealtimeStreams(createdStream.id);

      // 2. Request signed LiveKit JWT token from Supabase Edge Function
      final creds = await _liveService.fetchStreamToken(
        roomName: createdStream.roomName,
        streamId: createdStream.id,
        isHost: true,
      );

      // 3. Connect to LiveKit Room over WSS and publish local tracks
      final room = Room(
        roomOptions: const RoomOptions(
          adaptiveStream: true,
          dynacast: true,
          defaultCameraCaptureOptions: CameraCaptureOptions(
            params: VideoParametersPresets.h720_169,
          ),
        ),
      );

      _attachRoomListeners(room);

      await room.connect(
        creds.wsUrl,
        creds.token,
        connectOptions: const ConnectOptions(
          autoSubscribe: true,
        ),
      );

      if (_localVideoTrack != null && !_isCameraOff) {
        await room.localParticipant?.publishVideoTrack(_localVideoTrack!);
      } else {
        await room.localParticipant?.setCameraEnabled(true);
      }

      if (_localAudioTrack != null && !_isMicMuted) {
        await room.localParticipant?.publishAudioTrack(_localAudioTrack!);
      } else {
        await room.localParticipant?.setMicrophoneEnabled(!_isMicMuted);
      }

      _startElapsedTimer();

      if (!mounted) return;
      setState(() {
        _room = room;
        _isBroadcastLive = true;
        _isStartingOrJoining = false;
      });
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] Host broadcast start error: $e');
      // If LiveKit room connection fails after DB row creation, still keep
      // local camera preview active or surface clear guidance while cleaning up if needed.
      if (!mounted) return;
      setState(() {
        _isStartingOrJoining = false;
        _isBroadcastLive = _activeStream != null;
        _connectionError = e.toString().replaceFirst('Exception: ', '');
      });
      if (_activeStream != null) {
        _startElapsedTimer();
      }
    }
  }

  /// Initializes the Viewer session ("Watch Live"):
  /// 1. Subscribes to `public.live_streams` and `public.stream_messages`.
  /// 2. Increments `viewer_count`.
  /// 3. Fetches a viewer LiveKit token from `create-stream-token` and subscribes
  ///    to the host's real-time video & audio tracks.
  Future<void> _initViewerSession() async {
    setState(() {
      _isStartingOrJoining = true;
      _connectionError = null;
    });

    try {
      LiveStreamModel? stream = _activeStream;
      final targetId = (stream?.id ?? widget.streamId ?? '').trim();

      if (stream == null && targetId.isNotEmpty) {
        final streams = await _liveService.fetchActiveLiveStreams();
        for (final s in streams) {
          if (s.id == targetId) {
            stream = s;
            break;
          }
        }
      }

      if (stream == null || !stream.isLive) {
        if (!mounted) return;
        setState(() {
          _isStartingOrJoining = false;
          _isStreamEnded = true;
        });
        return;
      }

      _activeStream = stream;
      _bindRealtimeStreams(stream.id);
      _startElapsedTimer();

      // Increment viewer counter & send join chat notice
      _viewerCountIncremented = true;
      unawaited(_liveService.adjustViewerCount(stream.id, 1));
      unawaited(_liveService.sendViewerJoinedNotice(stream.id));

      // Fetch viewer token from Supabase Edge Function
      final creds = await _liveService.fetchStreamToken(
        roomName: stream.roomName,
        streamId: stream.id,
        isHost: false,
      );

      final room = Room(
        roomOptions: const RoomOptions(
          adaptiveStream: true,
          dynacast: true,
        ),
      );

      _attachRoomListeners(room);

      await room.connect(
        creds.wsUrl,
        creds.token,
        connectOptions: const ConnectOptions(
          autoSubscribe: true,
        ),
      );

      _refreshRemoteHostVideoTrack(room);

      if (!mounted) return;
      setState(() {
        _room = room;
        _isStartingOrJoining = false;
      });
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] Viewer join error: $e');
      if (!mounted) return;
      setState(() {
        _isStartingOrJoining = false;
        _connectionError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _attachRoomListeners(Room room) {
    _roomListener?.dispose();
    final listener = room.createListener();
    _roomListener = listener;

    listener
      ..on<TrackSubscribedEvent>((event) {
        if (event.track is VideoTrack && mounted) {
          setState(() {
            _remoteHostVideoTrack = event.track as VideoTrack;
          });
        }
      })
      ..on<TrackUnsubscribedEvent>((event) {
        if (mounted) {
          _refreshRemoteHostVideoTrack(room);
        }
      })
      ..on<ParticipantDisconnectedEvent>((event) {
        final hostId = _activeStream?.hostId ?? '';
        if (!widget.isHost &&
            hostId.isNotEmpty &&
            event.participant.identity == hostId &&
            mounted) {
          setState(() {
            _isStreamEnded = true;
          });
        }
      })
      ..on<RoomDisconnectedEvent>((_) {
        if (!widget.isHost && mounted && (_activeStream?.isLive == false)) {
          setState(() {
            _isStreamEnded = true;
          });
        }
      });
  }

  void _refreshRemoteHostVideoTrack(Room room) {
    VideoTrack? found;
    for (final participant in room.remoteParticipants.values) {
      for (final pub in participant.videoTrackPublications) {
        final track = pub.track;
        if (track != null) {
          found = track;
          break;
        }
      }
      if (found != null) break;
    }
    if (mounted) {
      setState(() {
        _remoteHostVideoTrack = found;
      });
    }
  }

  void _bindRealtimeStreams(String streamId) {
    _streamStateSub?.cancel();
    _streamStateSub =
        _liveService.watchSingleLiveStream(streamId).listen((updated) {
      if (!mounted) return;
      if (updated == null || !updated.isLive) {
        setState(() {
          if (updated != null) _activeStream = updated;
          if (!widget.isHost) {
            _isStreamEnded = true;
          }
        });
        return;
      }
      setState(() {
        _activeStream = updated;
      });
    });

    _messagesSub?.cancel();
    _messagesSub =
        _liveService.watchStreamMessages(streamId).listen((incoming) {
      if (!mounted) return;

      // Spawn floating heart animation for any new reaction messages
      for (final msg in incoming) {
        if (msg.isReaction && _animatedReactionMessageIds.add(msg.id)) {
          _spawnFloatingHeart();
        }
      }

      final visibleMessages =
          incoming.where((m) => !m.isReaction).toList(growable: false);

      setState(() {
        _messages = visibleMessages;
      });

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_chatScrollController.hasClients) {
          _chatScrollController.animateTo(
            _chatScrollController.position.maxScrollExtent,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
          );
        }
      });
    });
  }

  void _startElapsedTimer() {
    _durationTimer?.cancel();
    _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final started = _activeStream?.startedAt ?? DateTime.now().toUtc();
      final diff = DateTime.now().toUtc().difference(started.toUtc());
      setState(() {
        _elapsed = diff.isNegative ? Duration.zero : diff;
      });
    });
  }

  /// Flips between Front and Back camera for the Host.
  Future<void> _flipCamera() async {
    final track = _localVideoTrack;
    if (track == null) return;
    HapticFeedback.selectionClick();
    final nextPos = _cameraPosition == CameraPosition.front
        ? CameraPosition.back
        : CameraPosition.front;
    try {
      await track.setCameraPosition(nextPos);
      if (mounted) {
        setState(() => _cameraPosition = nextPos);
      }
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] flipCamera error: $e');
    }
  }

  /// Toggles Host microphone mute/unmute.
  Future<void> _toggleMicMute() async {
    HapticFeedback.selectionClick();
    final nextMuted = !_isMicMuted;
    try {
      if (nextMuted) {
        await _localAudioTrack?.mute();
      } else {
        await _localAudioTrack?.unmute();
      }
      await _room?.localParticipant?.setMicrophoneEnabled(!nextMuted);
    } catch (_) {}
    if (mounted) {
      setState(() => _isMicMuted = nextMuted);
    }
  }

  /// Toggles Host camera video on/off.
  Future<void> _toggleCamera() async {
    HapticFeedback.selectionClick();
    final nextOff = !_isCameraOff;
    try {
      if (nextOff) {
        await _localVideoTrack?.mute();
      } else {
        await _localVideoTrack?.unmute();
      }
      await _room?.localParticipant?.setCameraEnabled(!nextOff);
    } catch (_) {}
    if (mounted) {
      setState(() => _isCameraOff = nextOff);
    }
  }

  Future<void> _handleSendChat() async {
    final text = _chatController.text.trim();
    final streamId = _activeStream?.id ?? '';
    if (text.isEmpty || streamId.isEmpty) return;

    _chatController.clear();
    HapticFeedback.lightImpact();

    try {
      await _liveService.sendStreamMessage(
        streamId: streamId,
        message: text,
        messageType: 'chat',
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not send message: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  void _handleHeartTap() {
    HapticFeedback.lightImpact();
    _spawnFloatingHeart();
    final streamId = _activeStream?.id ?? '';
    if (streamId.isNotEmpty) {
      unawaited(_liveService.sendHeartReaction(streamId));
    }
  }

  void _spawnFloatingHeart() {
    if (!mounted) return;
    final id = ++_heartSeed;
    final heart = _FloatingHeart(
      id: id,
      color: _heartPalette[_random.nextInt(_heartPalette.length)],
      horizontalOffset: (_random.nextDouble() * 64) - 32,
      size: 24 + (_random.nextDouble() * 14),
    );
    setState(() {
      _floatingHearts.add(heart);
    });
    Future.delayed(const Duration(milliseconds: 2200), () {
      if (!mounted) return;
      setState(() {
        _floatingHearts.removeWhere((h) => h.id == id);
      });
    });
  }

  Future<void> _confirmEndOrLeaveStream() async {
    if (widget.isHost && _isBroadcastLive) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF161A22),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: Color(0xFFFF2D55), width: 1),
          ),
          title: const Row(
            children: [
              Icon(Icons.sensors_off_rounded, color: Color(0xFFFF2D55)),
              SizedBox(width: 8),
              Text(
                'End Live Stream?',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: 17,
                ),
              ),
            ],
          ),
          content: const Text(
            'Ending your live stream will disconnect all viewers and mark this broadcast as ended.',
            style: TextStyle(color: Colors.white70, fontSize: 13.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text(
                'Keep Streaming',
                style: TextStyle(color: Colors.white70),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFFF2D55),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text(
                'End Stream',
                style: TextStyle(fontWeight: FontWeight.w900),
              ),
            ),
          ],
        ),
      );
      if (confirm != true) return;
    }

    await _cleanupAndEndIfNeeded();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _cleanupAndEndIfNeeded() async {
    if (_hasCleanedUp) return;
    _hasCleanedUp = true;

    _durationTimer?.cancel();
    _streamStateSub?.cancel();
    _messagesSub?.cancel();

    final streamId = _activeStream?.id ?? '';
    if (widget.isHost && streamId.isNotEmpty) {
      await _liveService.endLiveStream(streamId);
    } else if (!widget.isHost && _viewerCountIncremented && streamId.isNotEmpty) {
      _viewerCountIncremented = false;
      unawaited(_liveService.adjustViewerCount(streamId, -1));
    }

    try {
      await _localVideoTrack?.stop();
      await _localVideoTrack?.dispose();
    } catch (_) {}
    try {
      await _localAudioTrack?.stop();
      await _localAudioTrack?.dispose();
    } catch (_) {}
    try {
      _roomListener?.dispose();
      await _room?.disconnect();
      await _room?.dispose();
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _titleController.dispose();
    _chatController.dispose();
    _chatScrollController.dispose();
    unawaited(_cleanupAndEndIfNeeded());
    super.dispose();
  }

  String _formatElapsed(Duration d) {
    final hours = d.inHours;
    final mins = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:$mins:$secs';
    }
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !(widget.isHost && _isBroadcastLive),
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop) {
          await _confirmEndOrLeaveStream();
        } else {
          await _cleanupAndEndIfNeeded();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        resizeToAvoidBottomInset: true,
        body: Stack(
          fit: StackFit.expand,
          children: [
            // 1. Full-Screen Vertical Video Layer (Host Local Camera or Viewer Remote Video)
            _buildFullScreenVideoSurface(),

            // 2. Subtle top & bottom gradient scrims for TikTok / YouTube Live readability
            IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withOpacity(0.68),
                      Colors.transparent,
                      Colors.transparent,
                      Colors.black.withOpacity(0.82),
                    ],
                    stops: const [0.0, 0.22, 0.55, 1.0],
                  ),
                ),
              ),
            ),

            // 3. If Stream Ended (Viewer Mode), show clean "Live Stream Ended" screen
            if (_isStreamEnded && !widget.isHost)
              _buildStreamEndedOverlay()
            else ...[
              // 4. Top Bar: Host Profile Info, LIVE Badge, Viewer Counter & Close/End Button
              SafeArea(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: _buildTopHeaderBar(),
                ),
              ),

              // 5. Floating Heart Reactions Layer (Bottom-Right)
              Positioned(
                right: 16,
                bottom: 90,
                width: 90,
                height: 280,
                child: IgnorePointer(
                  child: Stack(
                    alignment: Alignment.bottomCenter,
                    children: _floatingHearts
                        .map((heart) => _AnimatedFloatingHeartWidget(
                              key: ValueKey('heart_${heart.id}'),
                              heart: heart,
                            ))
                        .toList(),
                  ),
                ),
              ),

              // 6. Pre-Broadcast Host Setup Sheet OR Live Chat & Controls Bottom Overlay
              SafeArea(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: widget.isHost && !_isBroadcastLive
                      ? _buildHostPreLiveSetupOverlay()
                      : _buildLiveBottomChatAndControlsOverlay(),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFullScreenVideoSurface() {
    if (widget.isHost) {
      if (_isPreparingPreview) {
        return const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: Color(0xFFFF2D55)),
              SizedBox(height: 14),
              Text(
                'Initializing camera & microphone...',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        );
      }

      if (_localVideoTrack != null && !_isCameraOff) {
        return VideoTrackRenderer(
          _localVideoTrack!,
          fit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
        );
      }

      return _buildCameraPlaceholder(
        title: _isCameraOff ? 'Camera Paused' : 'Camera Preview Ready',
        subtitle: _connectionError ??
            'Your live audio and video broadcast room is active.',
      );
    }

    // Viewer mode
    if (_remoteHostVideoTrack != null) {
      return VideoTrackRenderer(
        _remoteHostVideoTrack!,
        fit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
      );
    }

    if (_isStartingOrJoining) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: Color(0xFFFF2D55)),
            const SizedBox(height: 14),
            Text(
              'Connecting to ${_activeStream?.hostName ?? 'Host'}\'s live stream...',
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    return _buildCameraPlaceholder(
      title: '${_activeStream?.hostName ?? 'Host'} is Live',
      subtitle: _activeStream?.title ?? 'Watching live gaming broadcast',
    );
  }

  Widget _buildCameraPlaceholder({
    required String title,
    required String subtitle,
  }) {
    final hostName = widget.isHost
        ? _liveService.currentUsername
        : (_activeStream?.hostName ?? 'Gamer');
    final hostAvatar = widget.isHost
        ? _liveService.currentUserAvatar
        : (_activeStream?.hostAvatar ?? '');

    return Container(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -0.2),
          radius: 1.1,
          colors: [
            Color(0xFF1F2937),
            Color(0xFF0B0E14),
          ],
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: const Color(0xFFFF2D55),
                    width: 2.5,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFFFF2D55).withOpacity(0.45),
                      blurRadius: 24,
                    ),
                  ],
                ),
                child: GamerAvatar(
                  photoUrl: hostAvatar,
                  displayName: hostName,
                  radius: 44,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 13,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopHeaderBar() {
    final hostName = widget.isHost
        ? _liveService.currentUsername
        : (_activeStream?.hostName ?? 'Gamer');
    final hostAvatar = widget.isHost
        ? _liveService.currentUserAvatar
        : (_activeStream?.hostAvatar ?? '');
    final hostId = widget.isHost
        ? _liveService.currentUserId
        : (_activeStream?.hostId ?? '');
    final viewerCount = _activeStream?.viewerCount ?? (widget.isHost ? 1 : 1);
    final likesCount = _activeStream?.likesCount ?? 0;
    final gameName = widget.isHost
        ? _selectedGame
        : (_activeStream?.gameName ?? 'Free Fire');

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // Host Profile Pill
              Expanded(
                child: GestureDetector(
                  onTap: hostId.isNotEmpty
                      ? () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) =>
                                  GamerProfileScreen(userId: hostId),
                            ),
                          );
                        }
                      : null,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.50),
                      borderRadius: BorderRadius.circular(30),
                      border: Border.all(color: Colors.white24, width: 0.8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GamerAvatar(
                          photoUrl: hostAvatar,
                          displayName: hostName,
                          radius: 16,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                hostName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                '$gameName • ♥ $likesCount',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),

              // Pulsing LIVE Badge + Elapsed Duration
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFFFF2D55), Color(0xFFD50032)],
                  ),
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFFFF2D55).withOpacity(0.45),
                      blurRadius: 8,
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      widget.isHost && !_isBroadcastLive
                          ? 'PREVIEW'
                          : 'LIVE • ${_formatElapsed(_elapsed)}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                        fontSize: 10.5,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),

              // Live Viewer Counter Pill
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.55),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white24, width: 0.8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.remove_red_eye_rounded,
                      color: Colors.white,
                      size: 13.5,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '$viewerCount',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),

              // Close / End Stream Button
              if (widget.isHost && _isBroadcastLive)
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFF2D55),
                    foregroundColor: Colors.white,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    minimumSize: const Size(0, 34),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                  ),
                  onPressed: _confirmEndOrLeaveStream,
                  child: const Text(
                    'End',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 11.5,
                    ),
                  ),
                )
              else
                IconButton(
                  onPressed: _confirmEndOrLeaveStream,
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black54,
                  ),
                  icon: const Icon(
                    Icons.close_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
            ],
          ),
          if (_activeStream != null && _activeStream!.title.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black.withOpacity(0.42),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                _activeStream!.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Pre-broadcast setup overlay for Host ("Go Live"):
  /// Stream title input, game selector chips, camera flip, mic mute/unmute, and "Go Live" button.
  Widget _buildHostPreLiveSetupOverlay() {
    return Container(
      margin: const EdgeInsets.all(14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF12161F).withOpacity(0.92),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: const Color(0xFFFF2D55).withOpacity(0.55),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.6),
            blurRadius: 20,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF2D55).withOpacity(0.18),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.sensors_rounded,
                  color: Color(0xFFFF2D55),
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Go Live Studio',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      'Your Squad & Allies will receive a live alert',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              // Camera Flip & Mic Controls in Preview
              IconButton(
                tooltip: 'Flip Camera',
                onPressed: _flipCamera,
                style: IconButton.styleFrom(
                  backgroundColor: Colors.white12,
                ),
                icon: const Icon(
                  Icons.cameraswitch_rounded,
                  color: Colors.white,
                  size: 20,
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: _isMicMuted ? 'Unmute Mic' : 'Mute Mic',
                onPressed: _toggleMicMute,
                style: IconButton.styleFrom(
                  backgroundColor: _isMicMuted
                      ? const Color(0xFFFF2D55).withOpacity(0.25)
                      : Colors.white12,
                ),
                icon: Icon(
                  _isMicMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                  color: _isMicMuted ? const Color(0xFFFF2D55) : Colors.white,
                  size: 20,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _titleController,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
            maxLength: 80,
            decoration: InputDecoration(
              counterText: '',
              labelText: 'Live Stream Title',
              labelStyle: const TextStyle(color: Colors.white70, fontSize: 12),
              hintText: 'e.g. Custom Room 1v1 • Join Fast!',
              hintStyle: const TextStyle(color: Colors.white38, fontSize: 13),
              filled: true,
              fillColor: Colors.white.withOpacity(0.07),
              prefixIcon: const Icon(
                Icons.edit_note_rounded,
                color: Color(0xFF00FF88),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: Colors.white24),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: Colors.white24),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: Color(0xFF00FF88)),
              ),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 34,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: LiveStreamService.streamGameCategories.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, idx) {
                final game = LiveStreamService.streamGameCategories[idx];
                final selected = game == _selectedGame;
                return ChoiceChip(
                  label: Text(game),
                  selected: selected,
                  selectedColor: const Color(0xFF00FF88),
                  backgroundColor: Colors.white10,
                  labelStyle: TextStyle(
                    color: selected ? Colors.black : Colors.white,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                  ),
                  onSelected: (_) {
                    setState(() {
                      _selectedGame = game;
                    });
                  },
                );
              },
            ),
          ),
          if (_connectionError != null) ...[
            const SizedBox(height: 10),
            Text(
              _connectionError!,
              style: const TextStyle(
                color: Color(0xFFFF6B6B),
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFFF2D55),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                elevation: 4,
              ),
              onPressed: _isStartingOrJoining ? null : _startHostBroadcast,
              icon: _isStartingOrJoining
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.sensors_rounded, size: 22),
              label: Text(
                _isStartingOrJoining ? 'Starting Broadcast...' : 'GO LIVE NOW',
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 14.5,
                  letterSpacing: 0.6,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Transparent scrolling live chat overlay, message input box, host camera/mic
  /// controls, and floating heart reaction button.
  Widget _buildLiveBottomChatAndControlsOverlay() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Scrolling Transparent Live Chat Overlay
          SizedBox(
            height: 210,
            width: MediaQuery.of(context).size.width * 0.78,
            child: _messages.isEmpty
                ? Align(
                    alignment: Alignment.bottomLeft,
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.45),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Text(
                        '👋 Welcome to live chat! Say hello and keep it respectful.',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  )
                : ShaderMask(
                    shaderCallback: (rect) {
                      return const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black,
                          Colors.black,
                        ],
                        stops: [0.0, 0.18, 1.0],
                      ).createShader(rect);
                    },
                    blendMode: BlendMode.dstIn,
                    child: ListView.builder(
                      controller: _chatScrollController,
                      padding: const EdgeInsets.only(top: 18, bottom: 6),
                      itemCount: _messages.length,
                      itemBuilder: (context, index) {
                        final msg = _messages[index];
                        final isHostSender =
                            msg.senderId == (_activeStream?.hostId ?? '');
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.48),
                                borderRadius: BorderRadius.circular(14),
                                border: isHostSender
                                    ? Border.all(
                                        color: const Color(0xFFFF2D55)
                                            .withOpacity(0.6),
                                        width: 0.9,
                                      )
                                    : null,
                              ),
                              child: RichText(
                                text: TextSpan(
                                  children: [
                                    if (isHostSender)
                                      const WidgetSpan(
                                        alignment: PlaceholderAlignment.middle,
                                        child: Padding(
                                          padding: EdgeInsets.only(right: 4),
                                          child: Icon(
                                            Icons.sensors_rounded,
                                            color: Color(0xFFFF2D55),
                                            size: 13,
                                          ),
                                        ),
                                      ),
                                    TextSpan(
                                      text: '${msg.senderName}: ',
                                      style: TextStyle(
                                        color: isHostSender
                                            ? const Color(0xFFFF2D55)
                                            : const Color(0xFF00FF88),
                                        fontWeight: FontWeight.w900,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                    TextSpan(
                                      text: msg.message,
                                      style: TextStyle(
                                        color: msg.isJoinNotice
                                            ? Colors.white70
                                            : Colors.white,
                                        fontStyle: msg.isJoinNotice
                                            ? FontStyle.italic
                                            : FontStyle.normal,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
          const SizedBox(height: 6),

          // Bottom Input Bar + Host Controls + Floating Heart Trigger
          Row(
            children: [
              Expanded(
                child: Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.55),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: Colors.white24, width: 0.9),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _chatController,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                          ),
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _handleSendChat(),
                          decoration: const InputDecoration(
                            hintText: 'Say something...',
                            hintStyle: TextStyle(
                              color: Colors.white60,
                              fontSize: 13,
                            ),
                            border: InputBorder.none,
                            isDense: true,
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: _handleSendChat,
                        child: const Icon(
                          Icons.send_rounded,
                          color: Color(0xFF00FF88),
                          size: 20,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              if (widget.isHost) ...[
                const SizedBox(width: 8),
                _buildCircleControlBtn(
                  icon: Icons.cameraswitch_rounded,
                  tooltip: 'Flip Camera',
                  onTap: _flipCamera,
                ),
                const SizedBox(width: 6),
                _buildCircleControlBtn(
                  icon: _isMicMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                  tooltip: _isMicMuted ? 'Unmute Mic' : 'Mute Mic',
                  activeColor:
                      _isMicMuted ? const Color(0xFFFF2D55) : Colors.black54,
                  onTap: _toggleMicMute,
                ),
                const SizedBox(width: 6),
                _buildCircleControlBtn(
                  icon: _isCameraOff
                      ? Icons.videocam_off_rounded
                      : Icons.videocam_rounded,
                  tooltip: _isCameraOff ? 'Turn Camera On' : 'Turn Camera Off',
                  activeColor:
                      _isCameraOff ? const Color(0xFFFF2D55) : Colors.black54,
                  onTap: _toggleCamera,
                ),
              ],

              const SizedBox(width: 8),
              // Floating Heart / Like Button
              GestureDetector(
                onTap: _handleHeartTap,
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFFFF2D55), Color(0xFFFF5252)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFFFF2D55).withOpacity(0.45),
                        blurRadius: 10,
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.favorite_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCircleControlBtn({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color activeColor = Colors.black54,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Tooltip(
        message: tooltip,
        child: Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: activeColor,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white24, width: 0.9),
          ),
          child: Icon(icon, color: Colors.white, size: 20),
        ),
      ),
    );
  }

  /// Displayed to viewers automatically when the host ends the stream or disconnects.
  Widget _buildStreamEndedOverlay() {
    final hostName = _activeStream?.hostName ?? 'Host';
    final hostAvatar = _activeStream?.hostAvatar ?? '';

    return Container(
      color: Colors.black.withOpacity(0.88),
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GamerAvatar(
              photoUrl: hostAvatar,
              displayName: hostName,
              radius: 42,
            ),
            const SizedBox(height: 18),
            const Text(
              'Live Stream Ended',
              style: TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '$hostName has ended the live broadcast. Thanks for watching!',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: 200,
              height: 44,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1877F2),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text(
                  'Back to Live Streams',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AnimatedFloatingHeartWidget extends StatefulWidget {
  final _FloatingHeart heart;

  const _AnimatedFloatingHeartWidget({
    super.key,
    required this.heart,
  });

  @override
  State<_AnimatedFloatingHeartWidget> createState() =>
      _AnimatedFloatingHeartWidgetState();
}

class _AnimatedFloatingHeartWidgetState
    extends State<_AnimatedFloatingHeartWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2100),
    )..forward();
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
      builder: (context, child) {
        final t = _controller.value;
        final double dy = -230 * Curves.easeOut.transform(t);
        final double dx = widget.heart.horizontalOffset * math.sin(t * math.pi);
        final double opacity =
            t < 0.7 ? 1.0 : (1.0 - ((t - 0.7) / 0.3)).clamp(0.0, 1.0);
        final double scale =
            t < 0.2 ? (0.5 + (t / 0.2) * 0.6) : (1.1 - (t * 0.2));

        return Transform.translate(
          offset: Offset(dx, dy),
          child: Transform.scale(
            scale: scale,
            child: Opacity(
              opacity: opacity,
              child: child,
            ),
          ),
        );
      },
      child: Icon(
        Icons.favorite_rounded,
        color: widget.heart.color,
        size: widget.heart.size,
      ),
    );
  }
}
