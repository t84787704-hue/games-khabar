// ============================================================================
// LIVE STREAM ROOM SCREEN (HOST BROADCAST & VIEWER WATCH LIVE)
// File: lib/screens/live_stream_room_screen.dart
//
// Full-screen vertical TikTok / YouTube Live streaming room powered by
// LiveKit Flutter SDK (`livekit_client`) + Supabase Realtime:
//   - Host Mode ("Go Live"):
//       * Verified (Blue Tick) account gate before hosting
//       * Live front/back camera preview before & during broadcast
//       * Reliable Front <-> Back camera switch with native texture rebind
//       * High-contrast game category selector & stream title setup
//       * Clear "PREVIEW MODE • NOT LIVE" status badge before going live
//       * Accurate viewer counter (0 in preview, counts only real viewers)
//       * "Go Live" & "End Stream" controls with automatic cleanup
//   - Viewer Mode ("Watch Live"):
//       * Low-latency real-time WebRTC video & audio playback in full-screen
//         vertical layout
//       * Shows only the single game category selected by the streamer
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
import 'package:flutter_webrtc/flutter_webrtc.dart' as webrtc;
import 'package:permission_handler/permission_handler.dart';
import '../models/live_stream_model.dart';
import '../services/live_stream_service.dart';
import '../services/live_webrtc_relay.dart';
import '../widgets/gamer_avatar.dart';
import 'gamer_profile_screen.dart';
import 'verification_screen.dart';

class LiveStreamRoomScreen extends StatefulWidget {
  /// When [isHost] is true, opens in broadcaster ("Go Live") mode.
  /// When [isHost] is false, connects to [initialStream] as a viewer ("Watch Live").
  final bool isHost;
  final LiveStreamModel? initialStream;
  final String? streamId;
  final String? fallbackHostId;
  final String? fallbackHostName;
  final String? fallbackHostAvatar;

  const LiveStreamRoomScreen({
    super.key,
    required this.isHost,
    this.initialStream,
    this.streamId,
    this.fallbackHostId,
    this.fallbackHostName,
    this.fallbackHostAvatar,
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
  String _resolvedHostId = '';
  String _resolvedHostName = '';
  String _resolvedHostUsername = '';
  String _resolvedHostAvatar = '';

  // LiveKit WebRTC state
  Room? _room;
  EventsListener<RoomEvent>? _roomListener;
  LocalVideoTrack? _localVideoTrack;
  LocalAudioTrack? _localAudioTrack;
  VideoTrack? _remoteHostVideoTrack;
  CameraPosition _cameraPosition = CameraPosition.front;
  int _cameraRenderKeyVersion = 0;
  int _remoteVideoRenderKeyVersion = 0;
  bool _isConnectingLiveKit = false;
  bool _isLiveKitConnected = false;
  bool _isReconnectingLiveKit = false;
  bool _hasLiveKitConnectionFailed = false;
  int _viewerAutoRetryCount = 0;
  DateTime? _viewerJoinedAt;
  String? _liveKitStatusMessage;
  Timer? _liveKitWatchdogTimer;

  // Direct WebRTC relay fallback (used automatically when LiveKit token server
  // is unavailable, e.g., HTTP 404, so live video & audio still stream cleanly).
  LiveWebRtcRelayEngine? _webRtcRelay;
  bool _isUsingWebRtcRelay = false;

  static const int _maxViewerConnectRetries = 2;
  static const int _maxWatchdogAutoRetries = 3;

  bool _isMicMuted = false;
  bool _isCameraOff = false;
  bool _wasCameraActiveBeforeLifecyclePause = false;
  bool _isHandlingLifecycleCamera = false;
  bool _isSwitchingCamera = false;
  bool _isPreparingPreview = false;
  bool _isStartingOrJoining = false;
  bool _isBroadcastLive = false;
  bool _isStreamEnded = false;
  bool _hasCleanedUp = false;
  bool _viewerCountIncremented = false;
  bool _isCheckingVerification = false;
  bool _isHostVerified = true;
  bool _hasShownMicOffPrompt = false;
  bool _isShowingMicOffPrompt = false;
  String? _connectionError;

  // Realtime subscriptions
  StreamSubscription<LiveStreamModel?>? _streamStateSub;
  StreamSubscription<List<StreamMessageModel>>? _messagesSub;
  List<StreamMessageModel> _messages = <StreamMessageModel>[];
  final Set<String> _animatedReactionMessageIds = <String>{};
  final Set<String> _toastedMessageIds = <String>{};
  final Map<String, String> _messageUiKeyById = <String, String>{};
  bool _hasCompletedInitialFetchSeed = false;
  bool _hasCompletedInitialRealtimeSeed = false;
  bool _isSendingChat = false;

  // Single upward-floating & auto-hiding live chat messages overlay state
  final List<StreamMessageModel> _floatingChatBubbles = <StreamMessageModel>[];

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
    _resolvedHostId =
        (_activeStream?.hostId ?? widget.fallbackHostId ?? '').trim();
    _resolvedHostName =
        (_activeStream?.hostName ?? widget.fallbackHostName ?? '').trim();
    _resolvedHostAvatar =
        (_activeStream?.hostAvatar ?? widget.fallbackHostAvatar ?? '').trim();
    if (_activeStream != null && _activeStream!.gameName.trim().isNotEmpty) {
      _selectedGame = _activeStream!.gameName.trim();
    }
    _titleController.text =
        '${_liveService.currentUsername} Live • $_selectedGame';

    if (widget.isHost) {
      if (widget.initialStream == null) {
        _activeStream = null;
        _liveService.clearActiveStreamState();
      } else if (_activeStream != null) {
        _liveService.activeStreamId = _activeStream!.id;
      }
      _isMicMuted = false;
      _verifyHostAndInitPreview();
    } else {
      if (_activeStream != null) {
        _liveService.activeStreamId = _activeStream!.id;
      }
      // Viewers join with mic off by default and get prompted once via the dark Microphone Enable Card
      _isMicMuted = true;
      _initViewerSession();
    }
  }

  Future<void> _verifyHostAndInitPreview() async {
    setState(() {
      _isCheckingVerification = true;
      _connectionError = null;
    });

    final verified = await _liveService.checkCanCurrentUserGoLive();
    if (!mounted) return;

    if (!verified) {
      setState(() {
        _isCheckingVerification = false;
        _isHostVerified = false;
      });
      return;
    }

    // Ensure any lingering 'live' row from an earlier crashed session is retired
    // BEFORE the host can tap "GO LIVE NOW" (awaited so it can never race with startLiveStream).
    if (!_isBroadcastLive && _activeStream == null) {
      await _liveService.cleanupStaleHostStreams();
    }
    if (!mounted) return;

    setState(() {
      _isCheckingVerification = false;
      _isHostVerified = true;
    });

    await _initHostCameraPreview();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_isStreamEnded || _hasCleanedUp) return;

    if (state == AppLifecycleState.detached) {
      if (widget.isHost && _isBroadcastLive) {
        _cleanupAndEndIfNeeded();
      }
      return;
    }

    if (!widget.isHost) return;

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      if (!_isCameraOff && _localVideoTrack != null) {
        _wasCameraActiveBeforeLifecyclePause = true;
        unawaited(_pauseCameraForLifecycle());
      }
    } else if (state == AppLifecycleState.resumed) {
      if (!_isCameraOff || _wasCameraActiveBeforeLifecyclePause) {
        _wasCameraActiveBeforeLifecyclePause = false;
        unawaited(_resumeCameraFromLifecycle());
      }
    }
  }

  Future<void> _pauseCameraForLifecycle() async {
    try {
      await _localVideoTrack?.mute(stopOnMute: false);
    } catch (_) {}
  }

  Future<void> _resumeCameraFromLifecycle() async {
    if (_isHandlingLifecycleCamera || !mounted || _isStreamEnded) return;
    _isHandlingLifecycleCamera = true;
    try {
      await _ensureLocalCameraTrack();
      if (mounted) {
        setState(() {
          _isCameraOff = false;
          _connectionError = null;
          _cameraRenderKeyVersion++;
        });
      }
    } catch (_) {
    } finally {
      _isHandlingLifecycleCamera = false;
    }
  }

  /// Ensures `_localVideoTrack` is active, unmuted, and capturing from `_cameraPosition`
  /// directly through LiveKit's local camera track without relying on any Edge Function.
  Future<LocalVideoTrack?> _ensureLocalCameraTrack({
    bool forceRecreate = false,
    bool publishIfConnected = true,
  }) async {
    final camGranted = await _requestCameraPermission();
    if (!camGranted) return null;

    LocalVideoTrack? track = _localVideoTrack;

    if (forceRecreate && track != null) {
      try {
        await track.stop();
      } catch (_) {}
      try {
        await track.dispose();
      } catch (_) {}
      track = null;
      _localVideoTrack = null;
    }

    if (track != null) {
      try {
        await track.enable();
      } catch (_) {}
      try {
        await track.unmute(stopOnMute: false);
        _localVideoTrack = track;
        return track;
      } catch (_) {
        // Track was stopped or released by the OS; recreate below.
        try {
          await track.stop();
        } catch (_) {}
        try {
          await track.dispose();
        } catch (_) {}
        track = null;
        _localVideoTrack = null;
      }
    }

    final freshTrack = await LocalVideoTrack.createCameraTrack(
      CameraCaptureOptions(
        cameraPosition: _cameraPosition,
        params: VideoParametersPresets.h540_169,
      ),
    );
    try {
      await freshTrack.enable();
    } catch (_) {}
    try {
      await freshTrack.unmute(stopOnMute: false);
    } catch (_) {}

    _localVideoTrack = freshTrack;

    if (publishIfConnected &&
        _room?.localParticipant != null &&
        _room!.localParticipant!.videoTrackPublications.isEmpty &&
        !_isCameraOff) {
      try {
        await _room?.localParticipant?.publishVideoTrack(
          freshTrack,
          publishOptions: const VideoPublishOptions(simulcast: false),
        );
      } catch (_) {}
    }

    return freshTrack;
  }

  Future<bool> _requestCameraPermission() async {
    try {
      final status = await Permission.camera.request();
      return status.isGranted;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _requestMicPermission() async {
    try {
      final status = await Permission.microphone.request();
      return status.isGranted;
    } catch (_) {
      return false;
    }
  }

  /// Initializes the local front/back camera preview for the Host before going live.
  /// If microphone permission is not yet granted or mic is muted, still opens the
  /// camera preview with `_isMicMuted = true` and shows the dark Microphone Enable Card popup.
  Future<void> _initHostCameraPreview() async {
    setState(() {
      _isPreparingPreview = true;
      _connectionError = null;
    });

    final camGranted = await _requestCameraPermission();
    bool micGranted = false;
    try {
      final micStatus = await Permission.microphone.status;
      micGranted = micStatus.isGranted;
    } catch (_) {}

    if (!camGranted) {
      if (!mounted) return;
      setState(() {
        _isPreparingPreview = false;
        _isMicMuted = !micGranted;
        _connectionError = 'Camera permission is required to Go Live.';
      });
      if (!micGranted || _isMicMuted) {
        _maybeShowMicOffPromptDialog();
      }
      return;
    }

    try {
      final videoTrack = await LocalVideoTrack.createCameraTrack(
        CameraCaptureOptions(
          cameraPosition: _cameraPosition,
          params: VideoParametersPresets.h540_169,
        ),
      );

      LocalAudioTrack? audioTrack = _localAudioTrack;
      if (micGranted && !_isMicMuted && audioTrack == null) {
        try {
          audioTrack = await LocalAudioTrack.create(
            const AudioCaptureOptions(
              noiseSuppression: true,
              echoCancellation: true,
              autoGainControl: true,
            ),
          );
          await audioTrack.enable();
          await audioTrack.unmute();
        } catch (_) {
          audioTrack = null;
        }
      }

      if (!mounted) {
        await videoTrack.stop();
        await audioTrack?.stop();
        return;
      }

      final bool micCurrentlyOff =
          !micGranted || audioTrack == null || _isMicMuted;

      setState(() {
        _localVideoTrack = videoTrack;
        _localAudioTrack = audioTrack;
        _isMicMuted = micCurrentlyOff;
        _cameraRenderKeyVersion++;
        _isPreparingPreview = false;
      });

      if (micCurrentlyOff) {
        _maybeShowMicOffPromptDialog();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isPreparingPreview = false;
        _connectionError = 'Unable to start camera preview: $e';
      });
    }
  }

  /// Called when the Host taps "Go Live".
  /// 1. Verifies Blue Tick badge.
  /// 2. Ensures the local LiveKit camera track is active directly on-device.
  /// 3. Creates `public.live_streams` row (`status = 'live'`, `viewer_count = 0`) & sends follower push notifications.
  /// 4. Isolates any backend/network errors so the active camera track is never paused or interrupted.
  Future<void> _startHostBroadcast() async {
    if (_isStartingOrJoining || _isBroadcastLive) return;
    HapticFeedback.mediumImpact();

    setState(() {
      _isStartingOrJoining = true;
      _connectionError = null;
      // Allow the Mic-Off prompt to check once when starting the live broadcast if the host muted in preview
      if (_isMicMuted) {
        _hasShownMicOffPrompt = false;
      }
    });

    try {
      final verified = await _liveService.checkCanCurrentUserGoLive();
      if (!verified) {
        if (!mounted) return;
        setState(() {
          _isStartingOrJoining = false;
          _isHostVerified = false;
        });
        return;
      }

      // Ensure local camera track is running directly via LiveKit before going live
      if (!_isCameraOff) {
        try {
          await _ensureLocalCameraTrack();
        } catch (camErr) {
          debugPrint('[LiveStreamRoomScreen] Camera track init warning: $camErr');
        }
      }

      final streamTitle = _titleController.text.trim().isNotEmpty
          ? _titleController.text.trim()
          : '${_liveService.currentUsername} Live • $_selectedGame';

      // Create database row & notify followers/allies (viewer_count starts at 0)
      final createdStream = await _liveService.startLiveStream(
        title: streamTitle,
        gameName: _selectedGame,
      );

      _activeStream = createdStream;
      _liveService.activeStreamId = createdStream.id;
      _bindRealtimeStreams(createdStream.id);

      try {
        await Hardware.instance.setSpeakerphoneOn(true);
      } catch (_) {}

      // Keep local camera track active and rendering after database creation
      if (!_isCameraOff && _localVideoTrack == null) {
        try {
          await _ensureLocalCameraTrack();
        } catch (_) {}
      }

      if (!mounted) return;

      // Start host LiveKit room connection immediately so the LiveKit room and
      // camera video publication are active as viewers arrive, with a brief
      // bounded grace wait so local preview never stalls on slow networks.
      final hostConnectFuture = _connectHostToLiveKitRoom(createdStream);
      try {
        await Future.any<void>([
          hostConnectFuture,
          Future<void>.delayed(const Duration(milliseconds: 1800)),
        ]);
      } catch (_) {}

      if (!mounted) return;

      setState(() {
        _isBroadcastLive = true;
        _isStartingOrJoining = false;
        _connectionError = null;
        _cameraRenderKeyVersion++;
      });

      _startLiveKitWatchdog();

      _startElapsedTimer();
      _maybeShowMicOffPromptDialog();
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] Host broadcast start error: $e');
      if (!mounted) return;
      final bool wentLive = _activeStream != null;
      setState(() {
        _isStartingOrJoining = false;
        _isBroadcastLive = wentLive;
        // Isolate backend errors so an active camera track is never interrupted or shown as Camera Paused
        if (_localVideoTrack == null) {
          _connectionError = e.toString().replaceFirst('Exception: ', '');
        } else {
          _connectionError = null;
        }
      });
      if (!wentLive) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e.toString().replaceFirst('Exception: ', ''),
            ),
            backgroundColor: Colors.redAccent,
          ),
        );
      } else {
        _startElapsedTimer();
        _maybeShowMicOffPromptDialog();
      }
    }
  }

  /// Initializes the Viewer session ("Watch Live"):
  /// 1. Subscribes to `public.live_streams` and `public.stream_messages`.
  /// 2. Increments `viewer_count`.
  /// 3. Prompts the viewer once if their microphone is off/muted so they can
  ///    either turn their mic on or dismiss to keep it off.
  Future<void> _initViewerSession() async {
    setState(() {
      _isStartingOrJoining = true;
      _connectionError = null;
      _viewerJoinedAt = DateTime.now();
      _hasLiveKitConnectionFailed = false;
      _isReconnectingLiveKit = false;
      _viewerAutoRetryCount = 0;
      _liveKitStatusMessage = 'Connecting to live stream...';
    });

    try {
      LiveStreamModel? stream = _activeStream;
      final targetId = (stream?.id ?? widget.streamId ?? '').trim();

      // Always try to hydrate the latest canonical row from DB so the viewer
      // uses the host's exact `room_name` and live `status` (even from notifications
      // or cached discovery cards).
      if (targetId.isNotEmpty) {
        try {
          final hydrated = await _liveService
              .fetchStreamById(targetId)
              .timeout(const Duration(seconds: 4));
          if (hydrated != null) {
            stream = hydrated;
          }
        } catch (_) {}
      }

      if (stream == null && targetId.isNotEmpty) {
        final streams = await _liveService.fetchActiveLiveStreams();
        for (final s in streams) {
          if (s.id == targetId) {
            stream = s;
            break;
          }
        }
      }

      if (stream == null ||
          !stream.isLive ||
          stream.status.trim().toLowerCase() != 'live' ||
          _liveService.isStreamEnded(stream.id)) {
        // Hydrate ended stream record & host profile from live_streams / users / profiles
        // so the "Live Stream Ended" screen shows the real broadcaster's name, username, and avatar.
        await _hydrateEndedHostProfile(stream: stream, streamId: targetId);
        if (targetId.isNotEmpty) {
          _liveService.markStreamEndedLocally(targetId);
        }
        if (!mounted) return;
        setState(() {
          _isStartingOrJoining = false;
          _isStreamEnded = true;
        });
        return;
      }

      _activeStream = stream;
      _resolvedHostId = stream.hostId.trim().isNotEmpty
          ? stream.hostId.trim()
          : _resolvedHostId;
      _resolvedHostName = stream.hostName.trim().isNotEmpty
          ? stream.hostName.trim()
          : _resolvedHostName;
      _resolvedHostAvatar = stream.hostAvatar.trim().isNotEmpty
          ? stream.hostAvatar.trim()
          : _resolvedHostAvatar;
      _liveService.activeStreamId = stream.id;
      _selectedGame = stream.gameName;
      _bindRealtimeStreams(stream.id);
      _startElapsedTimer();

      // Increment viewer counter & send join chat notice (only viewers increment viewer_count)
      _viewerCountIncremented = true;
      unawaited(_liveService.adjustViewerCount(stream.id, 1));
      unawaited(_liveService.sendViewerJoinedNotice(stream.id));

      try {
        await Hardware.instance.setSpeakerphoneOn(true);
      } catch (_) {}

      if (!mounted) return;

      // Render the live room & chat right away with a clean connecting video
      // state while LiveKit finishes token fetch, room join, and track subscribe.
      setState(() {
        _isStartingOrJoining = false;
        _connectionError = null;
        _hasLiveKitConnectionFailed = false;
        _liveKitStatusMessage = 'Connecting to live stream...';
      });

      unawaited(_connectViewerToLiveKitRoom(stream, isInitialJoin: true));
      _startLiveKitWatchdog();

      // Show one-time dark Microphone Enable Card popup for viewer if their mic is off or permission is not granted
      _maybeShowMicOffPromptDialog();
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] Viewer join error: $e');
      if (!mounted) return;
      setState(() {
        _isStartingOrJoining = false;
        _connectionError = null;
      });
    }
  }

  void _startLiveKitWatchdog() {
    _liveKitWatchdogTimer?.cancel();
    _liveKitWatchdogTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) {
        if (!mounted || _hasCleanedUp || _isStreamEnded || _isConnectingLiveKit) {
          return;
        }
        final stream = _activeStream;
        if (stream == null) return;

        if (_isUsingWebRtcRelay) {
          return;
        }

        final bool roomConnected =
            _room != null && _room!.connectionState.name == 'connected';

        if (widget.isHost) {
          if (!_isBroadcastLive) return;
          if (!roomConnected) {
            unawaited(_connectHostToLiveKitRoom(stream));
          } else if (!_isCameraOff &&
              (_room!.localParticipant?.videoTrackPublications.isEmpty ?? true)) {
            unawaited(_publishOrEnableLocalVideoOnRoom(_room!));
          }
        } else {
          if (roomConnected) {
            if (_remoteHostVideoTrack == null) {
              unawaited(_subscribeAndRefreshRemoteHostVideo(_room!));
            }
            return;
          }

          // After exhausting automatic startup/reconnect retries (or on a confirmed
          // missing-endpoint / auth failure), hold cleanly on the Retry Video state
          // instead of flickering every few seconds.
          if (_hasLiveKitConnectionFailed &&
              (_liveService.lastTokenWasNotFound ||
                  _liveService.lastTokenWasAuthError ||
                  _viewerAutoRetryCount >= _maxWatchdogAutoRetries)) {
            return;
          }

          unawaited(
            _connectViewerToLiveKitRoom(
              stream,
              isReconnecting: true,
            ),
          );
        }
      },
    );
  }

  Future<void> _retryViewerVideoConnection() async {
    if (!mounted || widget.isHost || _hasCleanedUp || _isStreamEnded) return;
    final active = _activeStream;
    if (active == null) return;
    LiveStreamModel stream = active;
    HapticFeedback.selectionClick();

    setState(() {
      _hasLiveKitConnectionFailed = false;
      _isReconnectingLiveKit = true;
      _viewerAutoRetryCount = 0;
      _liveKitStatusMessage = 'Reconnecting to live video...';
    });

    // Re-sync latest stream row in case the host refreshed room_name or ended
    try {
      final latest = await _liveService
          .fetchStreamById(stream.id)
          .timeout(const Duration(seconds: 4));
      if (!mounted || _hasCleanedUp || _isStreamEnded) return;
      if (latest != null) {
        if (!latest.isLive || latest.status.trim().toLowerCase() != 'live') {
          _liveService.markStreamEndedLocally(latest.id);
          setState(() {
            _activeStream = latest;
            _isReconnectingLiveKit = false;
            _isStreamEnded = true;
          });
          return;
        }
        stream = latest;
        _activeStream = latest;
      }
    } catch (_) {}

    if (_isUsingWebRtcRelay && _webRtcRelay != null) {
      await _webRtcRelay!.retryViewer();
      return;
    }

    final bool roomConnected =
        _room != null && _room!.connectionState.name == 'connected';
    if (roomConnected && _room != null) {
      await _subscribeAndRefreshRemoteHostVideo(_room!);
      if (_remoteHostVideoTrack != null) {
        if (mounted) {
          setState(() {
            _isReconnectingLiveKit = false;
            _hasLiveKitConnectionFailed = false;
            _liveKitStatusMessage = null;
          });
        }
        return;
      }
    }
    await _connectViewerToLiveKitRoom(stream, isManualRetry: true);
  }

  /// Starts direct WebRTC broadcast relay via Supabase Realtime when LiveKit
  /// token endpoint is unavailable so viewers always receive real live video.
  Future<void> _startHostWebRtcRelay(LiveStreamModel stream) async {
    if (!mounted || _hasCleanedUp || _isStreamEnded) return;
    debugPrint(
      '[LiveStreamRoomScreen] Switching Host to direct WebRTC relay for stream=${stream.id}',
    );

    // Release LiveKit preview camera/mic tracks BEFORE opening WebRTC camera
    // so Android Camera2 does not reject with CAMERA_IN_USE.
    final oldPreviewVideo = _localVideoTrack;
    _localVideoTrack = null;
    if (oldPreviewVideo != null) {
      try {
        await oldPreviewVideo.stop();
        await oldPreviewVideo.dispose();
      } catch (_) {}
    }
    final oldPreviewAudio = _localAudioTrack;
    _localAudioTrack = null;
    if (oldPreviewAudio != null) {
      try {
        await oldPreviewAudio.stop();
        await oldPreviewAudio.dispose();
      } catch (_) {}
    }
    await Future.delayed(const Duration(milliseconds: 140));
    if (!mounted || _hasCleanedUp || _isStreamEnded) return;

    await _webRtcRelay?.dispose();
    final relay = LiveWebRtcRelayEngine(
      streamId: stream.id,
      localUserId: _liveService.currentUserId,
      isHost: true,
      onStateChanged: () {
        if (!mounted || _hasCleanedUp) return;
        setState(() {
          _isLiveKitConnected = _webRtcRelay?.isConnected ?? false;
          _isReconnectingLiveKit = false;
          _hasLiveKitConnectionFailed = _webRtcRelay?.hasFailed ?? false;
          _liveKitStatusMessage = _webRtcRelay?.statusMessage;
          _cameraRenderKeyVersion++;
        });
      },
    );
    _webRtcRelay = relay;
    _isUsingWebRtcRelay = true;

    final started = await relay.startHost(
      frontCamera: _cameraPosition == CameraPosition.front,
      cameraEnabled: !_isCameraOff,
      micEnabled: !_isMicMuted,
    );
    if (!mounted || _hasCleanedUp) return;
    setState(() {
      _isLiveKitConnected = started;
      _isReconnectingLiveKit = false;
      _hasLiveKitConnectionFailed = !started;
      _liveKitStatusMessage = started ? null : 'Could not start live video';
      _cameraRenderKeyVersion++;
    });
  }

  /// Starts direct WebRTC viewer relay via Supabase Realtime so viewers play
  /// the broadcaster's live video stream cleanly even without LiveKit Edge Fn.
  Future<void> _startViewerWebRtcRelay(LiveStreamModel stream) async {
    if (!mounted || _hasCleanedUp || _isStreamEnded) return;
    debugPrint(
      '[LiveStreamRoomScreen] Switching Viewer to direct WebRTC relay for stream=${stream.id}',
    );

    await _webRtcRelay?.dispose();
    final relay = LiveWebRtcRelayEngine(
      streamId: stream.id,
      localUserId: _liveService.currentUserId,
      isHost: false,
      onStateChanged: () {
        if (!mounted || _hasCleanedUp) return;
        final currentRelay = _webRtcRelay;
        if (currentRelay == null) return;
        setState(() {
          _isLiveKitConnected = currentRelay.isConnected;
          _isReconnectingLiveKit =
              !currentRelay.hasRemoteVideo && !currentRelay.hasFailed;
          _hasLiveKitConnectionFailed = currentRelay.hasFailed;
          _liveKitStatusMessage = currentRelay.statusMessage;
          _remoteVideoRenderKeyVersion++;
        });
      },
      onHostEnded: () {
        if (!mounted || _hasCleanedUp || _isStreamEnded) return;
        _liveService.markStreamEndedLocally(stream.id);
        setState(() {
          _isStreamEnded = true;
        });
      },
    );
    _webRtcRelay = relay;
    _isUsingWebRtcRelay = true;

    if (mounted) {
      setState(() {
        _isLiveKitConnected = false;
        _isReconnectingLiveKit = true;
        _hasLiveKitConnectionFailed = false;
        _liveKitStatusMessage = 'Connecting to live stream...';
      });
    }
    await relay.startViewer();
  }

  /// Connects the host to the LiveKit room and publishes the active local camera
  /// video track and microphone audio track so viewers receive live video/audio.
  Future<void> _connectHostToLiveKitRoom(
    LiveStreamModel stream, {
    int attempt = 0,
  }) async {
    if (!mounted || _hasCleanedUp || _isStreamEnded || _isConnectingLiveKit) {
      return;
    }
    _isConnectingLiveKit = true;
    try {
      final creds = await _liveService.fetchStreamToken(
        roomName: stream.effectiveRoomName,
        streamId: stream.id,
        isHost: true,
        syncCanonicalRoom: attempt > 0,
      );
      if (creds == null) {
        final reason = _liveService.lastTokenError;
        debugPrint(
          '[LiveStreamRoomScreen] Host LiveKit token unavailable (attempt ${attempt + 1}): $reason — activating direct WebRTC relay',
        );
        await _startHostWebRtcRelay(stream);
        return;
      }

      if (!mounted || _hasCleanedUp || _isStreamEnded) return;

      // Sync canonical room_name returned by the token service back to DB if needed
      if (creds.roomName.trim().isNotEmpty &&
          creds.roomName.trim() != stream.effectiveRoomName) {
        unawaited(
          _liveService.syncStreamRoomName(stream.id, creds.roomName.trim()),
        );
        if (_activeStream?.id == stream.id) {
          _activeStream =
              _activeStream!.copyWith(roomName: creds.roomName.trim());
        }
      }

      final previousRoom = _room;
      if (previousRoom != null) {
        try {
          await previousRoom.disconnect();
          await previousRoom.dispose();
        } catch (_) {}
        _room = null;
      }

      final room = Room(
        roomOptions: RoomOptions(
          adaptiveStream: false,
          dynacast: false,
          defaultCameraCaptureOptions: CameraCaptureOptions(
            cameraPosition: _cameraPosition,
            params: VideoParametersPresets.h540_169,
          ),
          defaultVideoPublishOptions: const VideoPublishOptions(
            simulcast: false,
          ),
        ),
      );
      _attachRoomListeners(room);

      await room
          .connect(
            creds.wsUrl,
            creds.token,
            connectOptions: const ConnectOptions(autoSubscribe: true),
          )
          .timeout(const Duration(seconds: 15));

      if (!mounted || _hasCleanedUp || _isStreamEnded) {
        try {
          await room.disconnect();
          await room.dispose();
        } catch (_) {}
        return;
      }

      _room = room;
      if (mounted) {
        setState(() {
          _isLiveKitConnected = true;
          _isReconnectingLiveKit = false;
          _hasLiveKitConnectionFailed = false;
          _liveKitStatusMessage = null;
        });
      }

      if (!_isCameraOff) {
        await _publishOrEnableLocalVideoOnRoom(room);
      }
      if (!_isMicMuted) {
        await _publishOrEnableLocalAudioOnRoom(room);
      }
      debugPrint(
        '[LiveStreamRoomScreen] Host connected to LiveKit room=${creds.roomName} videoPublished=${room.localParticipant?.videoTrackPublications.length ?? 0}',
      );
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] Host LiveKit connect error: $e');
      if (attempt == 0 && mounted && !_hasCleanedUp && !_isStreamEnded) {
        await _startHostWebRtcRelay(stream);
        return;
      }
    } finally {
      _isConnectingLiveKit = false;
    }
  }

  /// Ensures the host's local camera track is cleanly published to [room]
  /// without Android Camera2 hardware-lock (`CAMERA_IN_USE`) conflicts.
  Future<void> _publishOrEnableLocalVideoOnRoom(Room room) async {
    final localParticipant = room.localParticipant;
    if (localParticipant == null || _isCameraOff) return;

    final captureOptions = CameraCaptureOptions(
      cameraPosition: _cameraPosition,
      params: VideoParametersPresets.h540_169,
    );

    try {
      // 1. Reuse existing active local video publication if already published to this room
      if (localParticipant.videoTrackPublications.isNotEmpty) {
        for (final pub in List<LocalTrackPublication>.from(
          localParticipant.videoTrackPublications,
        )) {
          final track = pub.track;
          if (track is LocalVideoTrack) {
            try {
              await track.unmute(stopOnMute: false);
              _localVideoTrack = track;
              if (mounted) {
                setState(() => _cameraRenderKeyVersion++);
              }
              return;
            } catch (_) {
              try {
                await localParticipant.removePublishedTrack(pub.sid);
              } catch (_) {}
            }
          }
        }
      }

      // 2. Release any pre-live preview LocalVideoTrack BEFORE asking LiveKit to
      //    open & publish the camera, so Android Camera2 never rejects with CAMERA_IN_USE.
      final previewTrack = _localVideoTrack;
      if (previewTrack != null) {
        _localVideoTrack = null;
        try {
          await previewTrack.stop();
        } catch (_) {}
        try {
          await previewTrack.dispose();
        } catch (_) {}
        await Future.delayed(const Duration(milliseconds: 120));
      }

      // 3. Preferred LiveKit path: let LocalParticipant create + publish the camera track directly
      await localParticipant.setCameraEnabled(
        true,
        cameraCaptureOptions: captureOptions,
      );

      for (final pub in localParticipant.videoTrackPublications) {
        if (pub.track is LocalVideoTrack) {
          _localVideoTrack = pub.track as LocalVideoTrack;
          try {
            await _localVideoTrack!.unmute(stopOnMute: false);
          } catch (_) {}
          if (mounted) {
            setState(() => _cameraRenderKeyVersion++);
          }
          return;
        }
      }

      // 4. Fallback if setCameraEnabled did not attach a publication: create & publish directly
      final freshTrack = await LocalVideoTrack.createCameraTrack(captureOptions);
      try {
        await freshTrack.enable();
      } catch (_) {}
      try {
        await freshTrack.unmute(stopOnMute: false);
      } catch (_) {}
      _localVideoTrack = freshTrack;
      await localParticipant.publishVideoTrack(
        freshTrack,
        publishOptions: const VideoPublishOptions(simulcast: false),
      );
      if (mounted) {
        setState(() => _cameraRenderKeyVersion++);
      }
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] Host video publish retry: $e');
      try {
        final stale = _localVideoTrack;
        if (stale != null) {
          _localVideoTrack = null;
          try {
            await stale.stop();
            await stale.dispose();
          } catch (_) {}
          await Future.delayed(const Duration(milliseconds: 150));
        }
        final freshTrack =
            await LocalVideoTrack.createCameraTrack(captureOptions);
        _localVideoTrack = freshTrack;
        await localParticipant.publishVideoTrack(
          freshTrack,
          publishOptions: const VideoPublishOptions(simulcast: false),
        );
        if (mounted) {
          setState(() => _cameraRenderKeyVersion++);
        }
      } catch (fallbackErr) {
        debugPrint(
          '[LiveStreamRoomScreen] Host video fallback publish error: $fallbackErr',
        );
        // Keep local camera preview visible even if SFU publish is retrying
        if (_localVideoTrack == null && !_isCameraOff) {
          try {
            await _ensureLocalCameraTrack(publishIfConnected: false);
            if (mounted) {
              setState(() => _cameraRenderKeyVersion++);
            }
          } catch (_) {}
        }
      }
    }
  }

  /// Connects a viewer to the LiveKit room and subscribes to the host's video/audio tracks.
  /// Shows clean connecting / starting-up / reconnecting states during initial startup
  /// or retries instead of flashing premature HTTP errors, and settles cleanly onto a
  /// working Retry Video state only if connection genuinely fails.
  Future<void> _connectViewerToLiveKitRoom(
    LiveStreamModel stream, {
    int attempt = 0,
    bool isManualRetry = false,
    bool isInitialJoin = false,
    bool isReconnecting = false,
  }) async {
    if (!mounted || _hasCleanedUp || _isStreamEnded || _isConnectingLiveKit) {
      return;
    }
    _isConnectingLiveKit = true;

    final String connectingLabel = attempt == 0
        ? ((isManualRetry || isReconnecting)
            ? 'Reconnecting to live video...'
            : 'Connecting to live stream...')
        : (attempt == 1
            ? 'Stream is starting up...'
            : 'Reconnecting to live video...');

    if (mounted) {
      setState(() {
        _hasLiveKitConnectionFailed = false;
        _isReconnectingLiveKit = isManualRetry || isReconnecting || attempt > 0;
        _liveKitStatusMessage = connectingLabel;
      });
    }

    try {
      final creds = await _liveService.fetchStreamToken(
        roomName: stream.effectiveRoomName,
        streamId: stream.id,
        isHost: false,
        syncCanonicalRoom: isManualRetry || attempt > 0,
      );

      if (creds == null) {
        final reason = _liveService.lastTokenError;
        final statusCode = _liveService.lastTokenStatusCode;
        debugPrint(
          '[LiveStreamRoomScreen] Viewer LiveKit token unavailable (attempt ${attempt + 1}, status=$statusCode): $reason',
        );

        // If backend explicitly confirmed stream ended (HTTP 410), transition cleanly.
        if (_liveService.lastTokenWasStreamEnded && mounted) {
          _liveService.markStreamEndedLocally(stream.id);
          setState(() {
            _isLiveKitConnected = false;
            _isReconnectingLiveKit = false;
            _hasLiveKitConnectionFailed = false;
            _isStreamEnded = true;
          });
          return;
        }

        // Seamless automatic fallback to direct WebRTC relay so viewers play live
        // video instead of seeing "Live video stream is unavailable right now".
        await _startViewerWebRtcRelay(_activeStream ?? stream);
        return;
      }

      if (!mounted || _hasCleanedUp || _isStreamEnded) return;

      final previousRoom = _room;
      if (previousRoom != null) {
        try {
          await previousRoom.disconnect();
          await previousRoom.dispose();
        } catch (_) {}
        _room = null;
      }

      // Disable adaptiveStream on viewer so LiveKit SFU immediately pushes video
      // frames without waiting for VideoTrackRenderer viewport metrics.
      final room = Room(
        roomOptions: const RoomOptions(
          adaptiveStream: false,
          dynacast: false,
        ),
      );
      _attachRoomListeners(room);

      await room
          .connect(
            creds.wsUrl,
            creds.token,
            connectOptions: const ConnectOptions(autoSubscribe: true),
          )
          .timeout(const Duration(seconds: 15));

      if (!mounted || _hasCleanedUp || _isStreamEnded) {
        try {
          await room.disconnect();
          await room.dispose();
        } catch (_) {}
        return;
      }

      _room = room;
      _viewerAutoRetryCount = 0;
      if (mounted) {
        setState(() {
          _isLiveKitConnected = true;
          _isReconnectingLiveKit = false;
          _hasLiveKitConnectionFailed = false;
        });
      }
      await _subscribeAndRefreshRemoteHostVideo(room);
      if (mounted && _remoteHostVideoTrack == null) {
        final bool withinStartupGrace = _viewerJoinedAt != null &&
            DateTime.now().difference(_viewerJoinedAt!).inSeconds < 12;
        setState(() {
          _liveKitStatusMessage = withinStartupGrace
              ? 'Stream is starting up...'
              : 'Waiting for broadcaster video...';
        });
      }
      debugPrint(
        '[LiveStreamRoomScreen] Viewer connected to LiveKit room=${creds.roomName} remoteParticipants=${room.remoteParticipants.length} hasVideo=${_remoteHostVideoTrack != null}',
      );
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] Viewer LiveKit connect error: $e — falling back to direct WebRTC relay');
      if (mounted && !_hasCleanedUp && !_isStreamEnded) {
        await _startViewerWebRtcRelay(_activeStream ?? stream);
        return;
      }
    } finally {
      _isConnectingLiveKit = false;
    }
  }

  /// Ensures all remote video publications in [room] are subscribed and binds the
  /// host's live VideoTrack to `_remoteHostVideoTrack`.
  Future<void> _subscribeAndRefreshRemoteHostVideo(Room room) async {
    for (final participant in room.remoteParticipants.values) {
      for (final pub in participant.videoTrackPublications) {
        if (!pub.subscribed) {
          try {
            await pub.subscribe();
          } catch (_) {}
        }
      }
      for (final pub in participant.audioTrackPublications) {
        if (!pub.subscribed) {
          try {
            await pub.subscribe();
          } catch (_) {}
        }
      }
    }
    _refreshRemoteHostVideoTrack(room);
  }

  void _attachRoomListeners(Room room) {
    _roomListener?.dispose();
    final listener = room.createListener();
    _roomListener = listener;

    listener
      ..on<LocalTrackPublishedEvent>((event) {
        if (widget.isHost && event.publication.track is LocalVideoTrack && mounted) {
          setState(() {
            _localVideoTrack = event.publication.track as LocalVideoTrack;
            _cameraRenderKeyVersion++;
          });
        }
      })
      ..on<TrackPublishedEvent>((event) {
        if (!widget.isHost && event.publication.kind == TrackType.VIDEO) {
          unawaited(() async {
            try {
              if (!event.publication.subscribed) {
                await event.publication.subscribe();
              }
            } catch (_) {}
            if (mounted) _refreshRemoteHostVideoTrack(room);
          }());
        }
      })
      ..on<TrackSubscribedEvent>((event) {
        if (event.track is VideoTrack && mounted) {
          _refreshRemoteHostVideoTrack(room);
        }
      })
      ..on<TrackStreamStateUpdatedEvent>((_) {
        if (!widget.isHost && mounted) {
          _refreshRemoteHostVideoTrack(room);
        }
      })
      ..on<TrackSubscriptionExceptionEvent>((event) {
        debugPrint(
          '[LiveStreamRoomScreen] TrackSubscriptionException: ${event.reason}',
        );
        if (!widget.isHost && mounted) {
          unawaited(_subscribeAndRefreshRemoteHostVideo(room));
        }
      })
      ..on<TrackUnsubscribedEvent>((_) {
        if (mounted) {
          _refreshRemoteHostVideoTrack(room);
        }
      })
      ..on<TrackUnpublishedEvent>((_) {
        if (mounted) {
          _refreshRemoteHostVideoTrack(room);
        }
      })
      ..on<TrackMutedEvent>((event) {
        if (event.publication.kind == TrackType.VIDEO && mounted) {
          _refreshRemoteHostVideoTrack(room);
        }
      })
      ..on<TrackUnmutedEvent>((event) {
        if (event.publication.kind == TrackType.VIDEO && mounted) {
          _refreshRemoteHostVideoTrack(room);
        }
      })
      ..on<ParticipantConnectedEvent>((_) {
        if (!widget.isHost && mounted) {
          unawaited(_subscribeAndRefreshRemoteHostVideo(room));
        }
      })
      ..on<ParticipantDisconnectedEvent>((event) {
        final hostId = (_activeStream?.hostId ?? '').trim().toLowerCase();
        if (!widget.isHost &&
            hostId.isNotEmpty &&
            event.participant.identity.trim().toLowerCase() == hostId &&
            mounted) {
          setState(() {
            _remoteHostVideoTrack = null;
            _liveKitStatusMessage = 'Waiting for broadcaster video...';
          });
        } else if (!widget.isHost && mounted) {
          _refreshRemoteHostVideoTrack(room);
        }
      })
      ..on<RoomReconnectingEvent>((_) {
        if (!mounted) return;
        setState(() {
          _isLiveKitConnected = false;
          _isReconnectingLiveKit = true;
          _hasLiveKitConnectionFailed = false;
          _liveKitStatusMessage = 'Reconnecting to live video...';
        });
      })
      ..on<RoomReconnectedEvent>((_) {
        if (!mounted) return;
        _viewerAutoRetryCount = 0;
        setState(() {
          _isLiveKitConnected = true;
          _isReconnectingLiveKit = false;
          _hasLiveKitConnectionFailed = false;
          _liveKitStatusMessage = null;
        });
        if (widget.isHost) {
          if (!_isCameraOff) {
            unawaited(_publishOrEnableLocalVideoOnRoom(room));
          }
          if (!_isMicMuted) {
            unawaited(_publishOrEnableLocalAudioOnRoom(room));
          }
        } else {
          unawaited(_subscribeAndRefreshRemoteHostVideo(room));
        }
      })
      ..on<RoomDisconnectedEvent>((_) {
        if (!mounted) return;
        setState(() {
          _isLiveKitConnected = false;
          if (!widget.isHost) {
            _remoteHostVideoTrack = null;
            if (_activeStream?.isLive == false) {
              _isReconnectingLiveKit = false;
              _isStreamEnded = true;
            } else {
              _isReconnectingLiveKit = true;
              _hasLiveKitConnectionFailed = false;
              _liveKitStatusMessage = 'Reconnecting to live video...';
            }
          }
        });
      });
  }

  void _refreshRemoteHostVideoTrack(Room room) {
    final hostIdLower = (_activeStream?.hostId ?? '').trim().toLowerCase();
    VideoTrack? preferredHostTrack;
    VideoTrack? fallbackTrack;

    for (final participant in room.remoteParticipants.values) {
      final isHostParticipant = hostIdLower.isNotEmpty &&
          participant.identity.trim().toLowerCase() == hostIdLower;
      for (final pub in participant.videoTrackPublications) {
        final track = pub.track;
        if (track is VideoTrack && !pub.muted) {
          if (isHostParticipant) {
            preferredHostTrack = track;
            break;
          }
          fallbackTrack ??= track;
        }
      }
      if (preferredHostTrack != null) break;
    }

    final VideoTrack? resolved = preferredHostTrack ?? fallbackTrack;
    if (mounted &&
        (_remoteHostVideoTrack != resolved ||
            (resolved != null && _liveKitStatusMessage != null))) {
      setState(() {
        _remoteHostVideoTrack = resolved;
        if (resolved != null) {
          _liveKitStatusMessage = null;
          _isReconnectingLiveKit = false;
          _hasLiveKitConnectionFailed = false;
        } else if (_isLiveKitConnected && !_isStreamEnded) {
          _liveKitStatusMessage = 'Waiting for broadcaster video...';
        }
        _remoteVideoRenderKeyVersion++;
      });
    }
  }

  void _bindRealtimeStreams(String streamId) {
    final cleanStreamId = streamId.trim();
    if (cleanStreamId.isEmpty) return;

    _streamStateSub?.cancel();
    _streamStateSub =
        _liveService.watchSingleLiveStream(cleanStreamId).listen((updated) {
      if (!mounted) return;
      if (updated == null ||
          !updated.isLive ||
          updated.status.trim().toLowerCase() != 'live') {
        _liveService.markStreamEndedLocally(cleanStreamId);
        setState(() {
          if (updated != null) _activeStream = updated;
          if (!widget.isHost) {
            _isStreamEnded = true;
          }
        });
        return;
      }
      final previousRoomName = _activeStream?.effectiveRoomName ?? '';
      final updatedRoomName = updated.effectiveRoomName;
      setState(() {
        _activeStream = updated;
      });
      if (!widget.isHost &&
          updatedRoomName.isNotEmpty &&
          updatedRoomName != previousRoomName &&
          !_isConnectingLiveKit) {
        _viewerAutoRetryCount = 0;
        _hasLiveKitConnectionFailed = false;
        unawaited(
          _connectViewerToLiveKitRoom(updated, isReconnecting: true),
        );
      }
    });

    _hasCompletedInitialFetchSeed = false;
    _hasCompletedInitialRealtimeSeed = false;
    unawaited(_loadInitialMessagesForStream(cleanStreamId));

    _messagesSub?.cancel();
    _messagesSub = _liveService.watchStreamMessages(cleanStreamId).listen(
      (incoming) {
        if (!mounted) return;
        _processIncomingStreamMessages(
          incoming,
          isRealtimeSnapshot: true,
        );
      },
      onError: (Object err) {
        debugPrint('[LiveStreamRoomScreen] watchStreamMessages error: $err');
      },
    );
  }

  Future<void> _loadInitialMessagesForStream(String streamId) async {
    final fetched = await _liveService.fetchRecentStreamMessages(streamId);
    if (!mounted) return;
    _processIncomingStreamMessages(
      fetched,
      isRealtimeSnapshot: false,
    );
  }

  bool _isSameRecentLocalMessage(
    StreamMessageModel a,
    StreamMessageModel b,
  ) {
    final senderA = a.senderId.trim().toLowerCase();
    final senderB = b.senderId.trim().toLowerCase();
    if (senderA.isEmpty || senderB.isEmpty || senderA != senderB) {
      return false;
    }
    if (a.message.trim() != b.message.trim()) {
      return false;
    }
    if (a.messageType.trim() != b.messageType.trim()) {
      return false;
    }
    return (a.createdAt.toUtc().difference(b.createdAt.toUtc()).inSeconds)
            .abs() <=
        20;
  }

  bool _isSyntheticMessageId(String id) {
    return id.startsWith('temp_') || id.startsWith('msg_');
  }

  void _processIncomingStreamMessages(
    List<StreamMessageModel> incoming, {
    required bool isRealtimeSnapshot,
  }) {
    if (!mounted) return;

    final bool isInitialSnapshotForSource = isRealtimeSnapshot
        ? !_hasCompletedInitialRealtimeSeed
        : !_hasCompletedInitialFetchSeed;
    if (isRealtimeSnapshot) {
      _hasCompletedInitialRealtimeSeed = true;
    } else {
      _hasCompletedInitialFetchSeed = true;
    }

    // 1. Spawn floating heart animations for any new reaction messages
    for (final msg in incoming) {
      if (msg.isReaction && _animatedReactionMessageIds.add(msg.id)) {
        if (!isInitialSnapshotForSource) {
          _spawnFloatingHeart();
        }
      }
    }

    // 2. Deduplicate visible chat/join messages against already-displayed local/optimistic messages
    final incomingVisible =
        incoming.where((m) => !m.isReaction).toList(growable: false);

    final Map<String, StreamMessageModel> mergedById =
        <String, StreamMessageModel>{
      for (final existing in _messages)
        if (!existing.isReaction) existing.id: existing,
    };

    final List<StreamMessageModel> newlyArrivedToFloat = <StreamMessageModel>[];
    for (final msg in incomingVisible) {
      if (isInitialSnapshotForSource) {
        // Seed initial history IDs so historical messages before joining do not pop up as new bubbles
        _toastedMessageIds.add(msg.id);
        mergedById[msg.id] = msg;
        continue;
      }

      bool matchedExistingLocal = _toastedMessageIds.contains(msg.id);
      String? inheritedUiKey;

      // Reconcile any optimistic ('temp_...') or fallback ('msg_...') local entry with the persisted DB row
      final List<String> keysToReplace = <String>[];
      mergedById.forEach((key, existingVal) {
        if (key == msg.id) return;
        if (_isSameRecentLocalMessage(existingVal, msg)) {
          if (_isSyntheticMessageId(key) ||
              _toastedMessageIds.contains(key)) {
            matchedExistingLocal = true;
            inheritedUiKey ??= _messageUiKeyById[key] ?? key;
            keysToReplace.add(key);
          }
        }
      });

      for (final oldKey in keysToReplace) {
        mergedById.remove(oldKey);
      }

      // Also check active floating bubbles in case a bubble is currently animating with a temp ID
      for (int i = 0; i < _floatingChatBubbles.length; i++) {
        final activeBubble = _floatingChatBubbles[i];
        if (activeBubble.id == msg.id ||
            (_isSyntheticMessageId(activeBubble.id) &&
                _isSameRecentLocalMessage(activeBubble, msg))) {
          matchedExistingLocal = true;
          final existingUiKey =
              _messageUiKeyById[activeBubble.id] ?? activeBubble.id;
          _messageUiKeyById[msg.id] = existingUiKey;
          break;
        }
      }

      if (inheritedUiKey != null) {
        _messageUiKeyById[msg.id] = inheritedUiKey!;
      }

      mergedById[msg.id] = msg;
      _toastedMessageIds.add(msg.id);

      if (!matchedExistingLocal) {
        newlyArrivedToFloat.add(msg);
      }
    }

    final mergedList = mergedById.values.toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    setState(() {
      _messages = mergedList;
    });

    // 3. Spawn upward-floating auto-fading chat bubble once per genuinely new message
    for (final msg in newlyArrivedToFloat) {
      _spawnFloatingChatBubble(msg);
    }
  }

  void _appendLocalStreamMessage(
    StreamMessageModel msg, {
    required bool triggerFloatingBubble,
    String? replacesTempId,
  }) {
    if (!mounted) return;
    _toastedMessageIds.add(msg.id);

    if (replacesTempId != null && replacesTempId.isNotEmpty) {
      final prevUiKey = _messageUiKeyById[replacesTempId] ?? replacesTempId;
      _messageUiKeyById[msg.id] = prevUiKey;
    } else {
      _messageUiKeyById.putIfAbsent(msg.id, () => msg.id);
    }

    final Map<String, StreamMessageModel> mergedById =
        <String, StreamMessageModel>{
      for (final existing in _messages)
        if (!existing.isReaction) existing.id: existing,
    };

    // Replace any matching optimistic/temp entry
    mergedById.removeWhere((key, existingVal) {
      if (key == msg.id) return false;
      if (replacesTempId != null && key == replacesTempId) return true;
      return _isSyntheticMessageId(key) &&
          _isSameRecentLocalMessage(existingVal, msg);
    });

    mergedById[msg.id] = msg;

    final updatedList = mergedById.values.toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    setState(() {
      _messages = updatedList;
    });

    if (triggerFloatingBubble) {
      _spawnFloatingChatBubble(msg);
    }
  }

  void _spawnFloatingChatBubble(StreamMessageModel msg) {
    if (!mounted || msg.isReaction) return;
    final String uiKey = _messageUiKeyById[msg.id] ?? msg.id;
    _messageUiKeyById[msg.id] = uiKey;

    // Prevent duplicate floating items for the same message ID, UI key, or identical recent local message
    final bool alreadyFloating = _floatingChatBubbles.any((b) {
      final bUiKey = _messageUiKeyById[b.id] ?? b.id;
      if (b.id == msg.id || bUiKey == uiKey) return true;
      if ((_isSyntheticMessageId(b.id) || _isSyntheticMessageId(msg.id)) &&
          _isSameRecentLocalMessage(b, msg)) {
        return true;
      }
      return false;
    });
    if (alreadyFloating) return;

    setState(() {
      _floatingChatBubbles.add(msg);
      if (_floatingChatBubbles.length > 4) {
        _floatingChatBubbles.removeAt(0);
      }
    });

    Future.delayed(const Duration(milliseconds: 3800), () {
      if (!mounted) return;
      setState(() {
        _floatingChatBubbles.removeWhere((b) {
          final bUiKey = _messageUiKeyById[b.id] ?? b.id;
          return b.id == msg.id || bUiKey == uiKey;
        });
      });
    });
  }

  void _scrollToLatestChatMessage() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_chatScrollController.hasClients) {
        _chatScrollController.animateTo(
          _chatScrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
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

  /// Reliably flips between Front and Back camera for the Host both in
  /// pre-broadcast Preview mode and during an active Live broadcast.
  Future<void> _flipCamera() async {
    if (_isSwitchingCamera || _isPreparingPreview) return;
    HapticFeedback.selectionClick();

    final nextPos = _cameraPosition == CameraPosition.front
        ? CameraPosition.back
        : CameraPosition.front;

    setState(() {
      _isSwitchingCamera = true;
      _connectionError = null;
    });

    try {
      if (_isUsingWebRtcRelay && _webRtcRelay != null) {
        await _webRtcRelay!.switchCamera();
        if (!mounted) return;
        setState(() {
          _cameraPosition = nextPos;
          _isCameraOff = false;
          _cameraRenderKeyVersion++;
          _isSwitchingCamera = false;
        });
        return;
      }

      final oldTrack = _localVideoTrack;

      if (oldTrack != null && _isBroadcastLive && _room != null) {
        // When already live in a connected room, try restartTrack first so existing publication stays bound,
        // and fallback to recreating + republishing the track if the device requires a fresh camera session.
        bool switchedInPlace = false;
        try {
          await oldTrack.restartTrack(
            CameraCaptureOptions(
              cameraPosition: nextPos,
              params: VideoParametersPresets.h540_169,
            ),
          );
          switchedInPlace = true;
        } catch (_) {
          try {
            await oldTrack.setCameraPosition(nextPos);
            switchedInPlace = true;
          } catch (_) {
            switchedInPlace = false;
          }
        }

        if (!switchedInPlace) {
          final localParticipant = _room?.localParticipant;
          if (localParticipant != null) {
            for (final pub in List<LocalTrackPublication>.from(
              localParticipant.videoTrackPublications,
            )) {
              try {
                await localParticipant.removePublishedTrack(pub.sid);
              } catch (_) {}
            }
          }
          try {
            await oldTrack.stop();
            await oldTrack.dispose();
          } catch (_) {}

          final newTrack = await LocalVideoTrack.createCameraTrack(
            CameraCaptureOptions(
              cameraPosition: nextPos,
              params: VideoParametersPresets.h540_169,
            ),
          );
          _localVideoTrack = newTrack;
          if (!_isCameraOff) {
            try {
              await _room?.localParticipant?.publishVideoTrack(
                newTrack,
                publishOptions: const VideoPublishOptions(simulcast: false),
              );
            } catch (_) {}
          }
        }
      } else {
        // In Go Live Studio Preview mode (before broadcast starts):
        // Stop & dispose the current camera track and open a fresh camera track
        // for `nextPos` so Android devices cleanly release the front camera and open the back camera.
        if (oldTrack != null) {
          try {
            await oldTrack.stop();
          } catch (_) {}
          try {
            await oldTrack.dispose();
          } catch (_) {}
        }

        final newTrack = await LocalVideoTrack.createCameraTrack(
          CameraCaptureOptions(
            cameraPosition: nextPos,
            params: VideoParametersPresets.h540_169,
          ),
        );
        _localVideoTrack = newTrack;
      }

      if (!mounted) return;
      setState(() {
        _cameraPosition = nextPos;
        _isCameraOff = false;
        _cameraRenderKeyVersion++;
        _isSwitchingCamera = false;
      });
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] flipCamera error: $e');
      if (!mounted) return;
      setState(() {
        _isSwitchingCamera = false;
        _connectionError = 'Could not switch camera: $e';
      });
    }
  }

  /// Checks if the user's microphone is off/muted (or mic permission is not granted)
  /// when starting or joining a live stream, and shows the dark Microphone Enable Card
  /// popup once per stage without repeating in an infinite loop.
  Future<void> _maybeShowMicOffPromptDialog() async {
    await _showMicrophoneEnableCardPopup(isAutoPrompt: true);
  }

  /// Displays a clean dark modal card styled as a microphone permission/enable prompt
  /// with a mic icon, clear explanation that microphone access is needed for live audio,
  /// a "Skip" button, and an "Enable microphone" button.
  Future<void> _showMicrophoneEnableCardPopup({
    required bool isAutoPrompt,
  }) async {
    if (!mounted || _isShowingMicOffPrompt || _isStreamEnded) {
      return;
    }
    if (isAutoPrompt && _hasShownMicOffPrompt) {
      return;
    }

    bool micPermissionGranted = false;
    try {
      final status = await Permission.microphone.status;
      micPermissionGranted = status.isGranted;
    } catch (_) {}

    final bool isMicOffOrUnpermitted =
        _isMicMuted || !micPermissionGranted || _localAudioTrack == null;
    if (isAutoPrompt && !isMicOffOrUnpermitted) {
      return;
    }

    if (isAutoPrompt) {
      _hasShownMicOffPrompt = true;
    }
    _isShowingMicOffPrompt = true;

    Future<void> presentDialog() async {
      if (!mounted || _isStreamEnded) {
        _isShowingMicOffPrompt = false;
        return;
      }

      final bool? shouldEnable = await showDialog<bool>(
        context: context,
        barrierDismissible: true,
        barrierColor: Colors.black.withOpacity(0.76),
        builder: (ctx) => Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 26),
          child: Container(
            padding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
            decoration: BoxDecoration(
              color: const Color(0xFF141923),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: Colors.white.withOpacity(0.14),
                width: 1.2,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.65),
                  blurRadius: 28,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Circular Mic Icon Badge
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        const Color(0xFF00FF88).withOpacity(0.24),
                        const Color(0xFF1877F2).withOpacity(0.22),
                      ],
                    ),
                    border: Border.all(
                      color: const Color(0xFF00FF88).withOpacity(0.65),
                      width: 1.4,
                    ),
                  ),
                  child: const Icon(
                    Icons.mic_rounded,
                    color: Color(0xFF00FF88),
                    size: 32,
                  ),
                ),
                const SizedBox(height: 18),
                const Text(
                  'Enable your microphone',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.2,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  widget.isHost
                      ? 'Microphone access is needed so viewers can hear your live voice and gaming audio clearly during the stream.'
                      : 'Microphone access is needed to capture your live voice audio in this stream. You can mute or unmute anytime.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 13.5,
                    height: 1.45,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 22),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF00FF88),
                      foregroundColor: const Color(0xFF0B0E14),
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: () => Navigator.of(ctx).pop(true),
                    icon: const Icon(Icons.mic_rounded, size: 20),
                    label: const Text(
                      'Enable microphone',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 14.5,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  height: 42,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white70,
                      backgroundColor: Colors.white.withOpacity(0.06),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: () => Navigator.of(ctx).pop(false),
                    child: const Text(
                      'Skip',
                      style: TextStyle(
                        color: Colors.white70,
                        fontWeight: FontWeight.w800,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      _isShowingMicOffPrompt = false;

      if (shouldEnable == true && mounted && !_isStreamEnded) {
        await _turnMicrophoneOn();
      }
    }

    if (isAutoPrompt) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(presentDialog());
      });
    } else {
      await presentDialog();
    }
  }

  /// Cleanly stops, unpublishes, and disposes any stale or stuck local audio
  /// tracks so creating/publishing a fresh microphone track never fails with
  /// `[TrackCreateException] could not restart track`.
  Future<void> _disposeStaleLocalAudio([LocalParticipant? localParticipant]) async {
    if (localParticipant != null) {
      final existingPubs = List<LocalTrackPublication>.from(
        localParticipant.audioTrackPublications,
      );
      for (final pub in existingPubs) {
        final track = pub.track;
        try {
          if (pub.sid.isNotEmpty) {
            await localParticipant.removePublishedTrack(pub.sid);
          }
        } catch (_) {}
        if (track != null) {
          try {
            await track.stop();
          } catch (_) {}
          try {
            await track.dispose();
          } catch (_) {}
        }
      }
    }

    final oldTrack = _localAudioTrack;
    _localAudioTrack = null;
    if (oldTrack != null) {
      try {
        await oldTrack.stop();
      } catch (_) {}
      try {
        await oldTrack.dispose();
      } catch (_) {}
    }
  }

  /// Ensures the local audio track is created, enabled, unmuted, and published
  /// to the connected LiveKit [room] without duplicate publication conflicts
  /// or `[TrackCreateException] could not restart track`.
  Future<void> _publishOrEnableLocalAudioOnRoom(Room room) async {
    final localParticipant = room.localParticipant;
    if (localParticipant == null) return;

    const captureOptions = AudioCaptureOptions(
      noiseSuppression: true,
      echoCancellation: true,
      autoGainControl: true,
    );

    // 1. If localParticipant already has an active audio publication, try a non-restarting unmute first.
    if (localParticipant.audioTrackPublications.isNotEmpty) {
      bool unmutedExisting = false;
      for (final pub in List<LocalTrackPublication>.from(
        localParticipant.audioTrackPublications,
      )) {
        final track = pub.track;
        if (track is LocalAudioTrack) {
          try {
            await track.unmute(stopOnMute: false);
            _localAudioTrack = track;
            unmutedExisting = true;
          } catch (_) {
            unmutedExisting = false;
            break;
          }
        }
      }
      if (unmutedExisting && _localAudioTrack != null) {
        return;
      }
      // Existing publication track is stale or stopped — clean it up before creating a fresh track.
      await _disposeStaleLocalAudio(localParticipant);
    }

    // 2. Always dispose any leftover stale _localAudioTrack before creating a fresh one
    //    so WebRTC audio capture is never locked by a stopped track.
    if (_localAudioTrack != null) {
      await _disposeStaleLocalAudio(localParticipant);
    }

    // 3. Create a fresh LocalAudioTrack and publish it to the room.
    try {
      final freshTrack = await LocalAudioTrack.create(captureOptions);
      _localAudioTrack = freshTrack;
      try {
        await freshTrack.unmute(stopOnMute: false);
      } catch (_) {}
      await localParticipant.publishAudioTrack(freshTrack);
      return;
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] Fresh LocalAudioTrack publish retry: $e');
      await _disposeStaleLocalAudio(localParticipant);
    }

    // 4. Final fallback after full cleanup: try creating a fresh track once more after brief hardware release delay.
    try {
      await Future.delayed(const Duration(milliseconds: 150));
      final retryTrack = await LocalAudioTrack.create(captureOptions);
      _localAudioTrack = retryTrack;
      await localParticipant.publishAudioTrack(retryTrack);
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] Fallback audio track publish warning: $e');
    }
  }

  /// Requests Android RECORD_AUDIO permission if missing, creates/unmutes local
  /// audio capture, enables LiveKit microphone publishing, and updates `_isMicMuted`.
  Future<bool> _turnMicrophoneOn() async {
    HapticFeedback.selectionClick();

    bool granted = false;
    try {
      final currentStatus = await Permission.microphone.status;
      if (currentStatus.isGranted) {
        granted = true;
      } else {
        final req = await Permission.microphone.request();
        granted = req.isGranted;
        if (!granted && req.isPermanentlyDenied && mounted) {
          setState(() {
            _isMicMuted = true;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text(
                'Microphone permission is disabled. Enable it in App Settings to capture live audio.',
              ),
              backgroundColor: Colors.redAccent,
              action: SnackBarAction(
                label: 'Settings',
                textColor: Colors.white,
                onPressed: openAppSettings,
              ),
            ),
          );
          return false;
        }
      }
    } catch (_) {}

    if (!granted) {
      if (mounted) {
        setState(() {
          _isMicMuted = true;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Microphone permission is required to enable live voice audio.',
            ),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return false;
    }

    try {
      try {
        await Hardware.instance.setSpeakerphoneOn(true);
      } catch (_) {}

      if (_room?.localParticipant != null) {
        await _publishOrEnableLocalAudioOnRoom(_room!);
      } else {
        await _disposeStaleLocalAudio(null);
        try {
          _localAudioTrack = await LocalAudioTrack.create(
            const AudioCaptureOptions(
              noiseSuppression: true,
              echoCancellation: true,
              autoGainControl: true,
            ),
          );
          await _localAudioTrack?.unmute(stopOnMute: false);
        } catch (trackErr) {
          debugPrint('[LiveStreamRoomScreen] Preview audio track create warning: $trackErr');
          await _disposeStaleLocalAudio(null);
        }
      }

      if (mounted) {
        setState(() {
          _isMicMuted = false;
        });
      }
      return true;
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] _turnMicrophoneOn error: $e');
      await _disposeStaleLocalAudio(_room?.localParticipant);
      if (mounted) {
        setState(() {
          _isMicMuted = false;
        });
      }
      return true;
    }
  }

  /// Toggles microphone mute/unmute for both Host and Viewers.
  /// When the mic is off/muted or permission is missing, shows the dark
  /// Microphone Enable Card popup with "Skip" and "Enable microphone".
  Future<void> _toggleMicMute() async {
    HapticFeedback.selectionClick();

    bool micPermissionGranted = false;
    try {
      final status = await Permission.microphone.status;
      micPermissionGranted = status.isGranted;
    } catch (_) {}

    if (_isUsingWebRtcRelay && _webRtcRelay != null) {
      final bool nextMuted = !_isMicMuted;
      _webRtcRelay!.setMicEnabled(!nextMuted);
      if (mounted) {
        setState(() => _isMicMuted = nextMuted);
      }
      return;
    }

    if (_isMicMuted || !micPermissionGranted || _localAudioTrack == null) {
      await _showMicrophoneEnableCardPopup(isAutoPrompt: false);
      return;
    }

    try {
      await _localAudioTrack?.mute(stopOnMute: false);
      final localParticipant = _room?.localParticipant;
      if (localParticipant != null) {
        for (final pub in localParticipant.audioTrackPublications) {
          try {
            await pub.track?.mute(stopOnMute: false);
          } catch (_) {}
        }
      }
    } catch (_) {
      await _disposeStaleLocalAudio(_room?.localParticipant);
    }
    if (mounted) {
      setState(() => _isMicMuted = true);
    }
  }

  /// Toggles Host camera video on/off directly through the active camera track.
  Future<void> _toggleCamera() async {
    HapticFeedback.selectionClick();
    final nextOff = !_isCameraOff;
    if (_isUsingWebRtcRelay && _webRtcRelay != null) {
      _webRtcRelay!.setCameraEnabled(!nextOff);
      if (mounted) {
        setState(() {
          _isCameraOff = nextOff;
          if (!nextOff) {
            _connectionError = null;
            _cameraRenderKeyVersion++;
          }
        });
      }
      return;
    }
    try {
      if (nextOff) {
        try {
          await _localVideoTrack?.mute(stopOnMute: false);
        } catch (_) {}
        final localParticipant = _room?.localParticipant;
        if (localParticipant != null) {
          for (final pub in localParticipant.videoTrackPublications) {
            try {
              await pub.track?.mute(stopOnMute: false);
            } catch (_) {}
          }
        }
      } else {
        _isCameraOff = false;
        if (_room != null) {
          await _publishOrEnableLocalVideoOnRoom(_room!);
        } else {
          await _ensureLocalCameraTrack(publishIfConnected: false);
        }
      }
    } catch (_) {}
    if (mounted) {
      setState(() {
        _isCameraOff = nextOff;
        if (!nextOff) {
          _connectionError = null;
          _cameraRenderKeyVersion++;
        }
      });
    }
  }

  void _handleSelectGameCategory(String game) {
    if (_selectedGame == game) return;
    HapticFeedback.selectionClick();
    final previousDefaultTitle =
        '${_liveService.currentUsername} Live • $_selectedGame';
    final currentTitle = _titleController.text.trim();

    setState(() {
      _selectedGame = game;
      if (currentTitle.isEmpty || currentTitle == previousDefaultTitle) {
        _titleController.text =
            '${_liveService.currentUsername} Live • $_selectedGame';
      }
    });
  }

  Future<void> _handleSendChat() async {
    final text = _chatController.text.trim();
    if (text.isEmpty || _isSendingChat) return;

    final streamId = (_activeStream?.id ?? widget.streamId ?? '').trim();
    if (streamId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Live stream chat will be ready as soon as the stream connects.',
          ),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    // Clear the input field immediately and show a single upward-floating auto-hiding chat bubble
    _chatController.clear();
    HapticFeedback.lightImpact();

    final tempId = 'temp_${DateTime.now().microsecondsSinceEpoch}';
    final optimisticMsg = StreamMessageModel(
      id: tempId,
      streamId: streamId,
      senderId: _liveService.currentUserId,
      senderName: _liveService.currentUsername,
      senderAvatar: _liveService.currentUserAvatar,
      message: text,
      messageType: 'chat',
      createdAt: DateTime.now().toUtc(),
    );

    setState(() {
      _isSendingChat = true;
    });
    _appendLocalStreamMessage(
      optimisticMsg,
      triggerFloatingBubble: true,
    );

    try {
      final createdMsg = await _liveService.sendStreamMessage(
        streamId: streamId,
        message: text,
        messageType: 'chat',
      );
      if (!mounted) return;
      setState(() {
        _isSendingChat = false;
      });
      // Reconcile optimistic temp ID with persisted ID without spawning a 2nd bubble
      _appendLocalStreamMessage(
        createdMsg,
        triggerFloatingBubble: false,
        replacesTempId: tempId,
      );
    } catch (e) {
      if (!mounted) return;
      // Remove optimistic message and floating bubble, and restore text so user doesn't lose their message
      setState(() {
        _isSendingChat = false;
        _messages = _messages.where((m) => m.id != tempId).toList();
        _floatingChatBubbles.removeWhere((b) => b.id == tempId);
      });
      if (_chatController.text.trim().isEmpty) {
        _chatController.text = text;
        _chatController.selection = TextSelection.fromPosition(
          TextPosition(offset: _chatController.text.length),
        );
      }
      final errMsg = e.toString().replaceFirst('Exception: ', '');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not send message: $errMsg'),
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

    _liveKitWatchdogTimer?.cancel();
    _liveKitWatchdogTimer = null;
    _durationTimer?.cancel();
    _streamStateSub?.cancel();
    _messagesSub?.cancel();

    final streamId =
        (_activeStream?.id ?? widget.streamId ?? _liveService.activeStreamId ?? '')
            .trim();
    _activeStream = null;
    _isBroadcastLive = false;
    _isStreamEnded = true;
    _liveService.clearActiveStreamState(streamId);

    if (widget.isHost) {
      _liveService.markStreamEndedLocally(
        streamId,
        hostId: _liveService.currentUserId,
      );
      await _liveService.endLiveStream(streamId);
    } else if (!widget.isHost &&
        _viewerCountIncremented &&
        streamId.isNotEmpty) {
      _viewerCountIncremented = false;
      unawaited(_liveService.adjustViewerCount(streamId, -1));
    }

    try {
      await _localVideoTrack?.stop();
      await _localVideoTrack?.dispose();
      _localVideoTrack = null;
    } catch (_) {}
    try {
      await _localAudioTrack?.stop();
      await _localAudioTrack?.dispose();
      _localAudioTrack = null;
    } catch (_) {}
    try {
      await _webRtcRelay?.dispose();
      _webRtcRelay = null;
      _isUsingWebRtcRelay = false;
    } catch (_) {}
    try {
      _roomListener?.dispose();
      await _room?.disconnect();
      await _room?.dispose();
      _room = null;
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
            // 1. Full-Screen Vertical Video Layer (only when stream has not ended for viewer)
            if (!(_isStreamEnded && !widget.isHost)) ...[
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
            ],

            // 3. If Host is NOT Verified (Blue Tick), show Verified-Only Broadcast Gate
            if (widget.isHost && !_isCheckingVerification && !_isHostVerified)
              _buildVerifiedRequiredOverlay()
            // 4. If Stream Ended (Viewer Mode), show clean solid-background "Live Stream Ended" screen
            else if (_isStreamEnded && !widget.isHost)
              _buildStreamEndedOverlay()
            else ...[
              // 5. Top Bar: Host Profile Info, Preview/LIVE Status Badge, Viewer Counter & Close/End Button
              SafeArea(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: _buildTopHeaderBar(),
                ),
              ),

              // 6. Floating Heart Reactions Layer (Bottom-Right)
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

              // 7. Pre-Broadcast Host Setup Sheet OR Live Chat & Controls Bottom Overlay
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
      if (_isCheckingVerification || _isPreparingPreview) {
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

      if (_isUsingWebRtcRelay &&
          _webRtcRelay != null &&
          _webRtcRelay!.hasLocalVideo &&
          !_isCameraOff) {
        return SizedBox.expand(
          child: webrtc.RTCVideoView(
            _webRtcRelay!.localRenderer,
            key: ValueKey(
              'host_rtc_${_cameraPosition.name}_$_cameraRenderKeyVersion',
            ),
            mirror: _cameraPosition == CameraPosition.front,
            objectFit: webrtc.RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
          ),
        );
      }

      if (_localVideoTrack != null && !_isCameraOff) {
        return SizedBox.expand(
          child: VideoTrackRenderer(
            _localVideoTrack!,
            key: ValueKey(
              'host_cam_${_cameraPosition.name}_${_localVideoTrack.hashCode}_$_cameraRenderKeyVersion',
            ),
          ),
        );
      }

      return _buildCameraPlaceholder(
        title: _isCameraOff ? 'Camera Paused' : 'Camera Preview Ready',
        subtitle: _connectionError ??
            'Your live audio and video broadcast room is active.',
      );
    }

    // Viewer mode: render live host video from direct WebRTC relay OR LiveKit track
    if (_isUsingWebRtcRelay &&
        _webRtcRelay != null &&
        _webRtcRelay!.hasRemoteVideo) {
      return SizedBox.expand(
        child: webrtc.RTCVideoView(
          _webRtcRelay!.remoteRenderer,
          key: ValueKey('remote_rtc_$_remoteVideoRenderKeyVersion'),
          objectFit: webrtc.RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
        ),
      );
    }

    if (_remoteHostVideoTrack != null) {
      return SizedBox.expand(
        child: VideoTrackRenderer(
          _remoteHostVideoTrack!,
          key: ValueKey(
            'remote_host_${_remoteHostVideoTrack.hashCode}_$_remoteVideoRenderKeyVersion',
          ),
        ),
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
              'Connecting to ${_displayHostNameForViewer()}\'s live stream...',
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
      title: '${_displayHostNameForViewer()} is Live',
      subtitle: _activeStream?.title ?? 'Watching live gaming broadcast',
      showViewerVideoStatus: true,
    );
  }

  String _displayHostNameForViewer() {
    final activeName = (_activeStream?.hostName ?? '').trim();
    if (activeName.isNotEmpty &&
        activeName.toLowerCase() != 'gamer' &&
        activeName.toLowerCase() != 'host') {
      return activeName;
    }
    if (_resolvedHostName.trim().isNotEmpty &&
        _resolvedHostName.trim().toLowerCase() != 'gamer') {
      return _resolvedHostName.trim();
    }
    return activeName.isNotEmpty ? activeName : 'Host';
  }

  Widget _buildCameraPlaceholder({
    required String title,
    required String subtitle,
    bool showViewerVideoStatus = false,
  }) {
    final hostName = widget.isHost
        ? _liveService.currentUsername
        : _displayHostNameForViewer();
    final hostAvatar = widget.isHost
        ? _liveService.currentUserAvatar
        : ((_activeStream?.hostAvatar ?? '').trim().isNotEmpty
            ? _activeStream!.hostAvatar.trim()
            : _resolvedHostAvatar);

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
              if (showViewerVideoStatus) ...[
                const SizedBox(height: 16),
                Builder(
                  builder: (_) {
                    final bool hasAnyRemoteVideo = _remoteHostVideoTrack != null ||
                        (_isUsingWebRtcRelay &&
                            (_webRtcRelay?.hasRemoteVideo ?? false));
                    final bool showSpinner = _isConnectingLiveKit ||
                        _isReconnectingLiveKit ||
                        (_isLiveKitConnected && !hasAnyRemoteVideo);
                    final bool showFailureState =
                        _hasLiveKitConnectionFailed && !showSpinner;
                    final bool canShowRetryButton = showFailureState ||
                        ((_isLiveKitConnected || _isUsingWebRtcRelay) &&
                            !hasAnyRemoteVideo &&
                            !_isConnectingLiveKit &&
                            (_viewerJoinedAt == null ||
                                DateTime.now()
                                        .difference(_viewerJoinedAt!)
                                        .inSeconds >=
                                    8));
                    final String statusLabel = _liveKitStatusMessage ??
                        (_isLiveKitConnected
                            ? 'Waiting for broadcaster video...'
                            : 'Connecting to live stream...');

                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: showFailureState
                                  ? const Color(0xFFFF2D55).withOpacity(0.45)
                                  : Colors.white.withOpacity(0.15),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (showSpinner) ...[
                                const SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Color(0xFFFF2D55),
                                  ),
                                ),
                                const SizedBox(width: 8),
                              ] else if (showFailureState) ...[
                                const Icon(
                                  Icons.wifi_off_rounded,
                                  size: 14,
                                  color: Color(0xFFFF6B81),
                                ),
                                const SizedBox(width: 7),
                              ],
                              Flexible(
                                child: Text(
                                  statusLabel,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (canShowRetryButton) ...[
                          const SizedBox(height: 10),
                          TextButton.icon(
                            onPressed: _retryViewerVideoConnection,
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.white,
                              backgroundColor:
                                  const Color(0xFFFF2D55).withOpacity(0.22),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(18),
                                side: BorderSide(
                                  color:
                                      const Color(0xFFFF2D55).withOpacity(0.6),
                                ),
                              ),
                            ),
                            icon: const Icon(Icons.refresh_rounded, size: 16),
                            label: const Text(
                              'Retry Video',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopHeaderBar() {
    final bool isPreviewMode = widget.isHost && !_isBroadcastLive;
    final hostName = widget.isHost
        ? _liveService.currentUsername
        : _displayHostNameForViewer();
    final hostAvatar = widget.isHost
        ? _liveService.currentUserAvatar
        : ((_activeStream?.hostAvatar ?? '').trim().isNotEmpty
            ? _activeStream!.hostAvatar.trim()
            : _resolvedHostAvatar);
    final hostId = widget.isHost
        ? _liveService.currentUserId
        : ((_activeStream?.hostId ?? '').trim().isNotEmpty
            ? _activeStream!.hostId.trim()
            : _resolvedHostId);
    // Only count actual viewers (0 in preview mode and 0 initially when host goes live)
    final int viewerCount =
        isPreviewMode ? 0 : (_activeStream?.viewerCount ?? 0);
    final int likesCount = _activeStream?.likesCount ?? 0;
    // Viewers only see the single game selected by the streamer
    final String gameName = widget.isHost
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
              // Host Profile Pill + Selected Game Tag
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
                      color: Colors.black.withOpacity(0.55),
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
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      hostName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w900,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  const Icon(
                                    Icons.verified_rounded,
                                    color: Color(0xFF1877F2),
                                    size: 14,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 1),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF00FF88)
                                          .withOpacity(0.18),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: const Color(0xFF00FF88)
                                            .withOpacity(0.65),
                                        width: 0.7,
                                      ),
                                    ),
                                    child: Text(
                                      gameName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Color(0xFF00FF88),
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  ),
                                  if (!isPreviewMode) ...[
                                    const SizedBox(width: 6),
                                    Text(
                                      '♥ $likesCount',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ],
                                ],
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

              // Distinct PREVIEW ONLY vs LIVE Badge
              if (isPreviewMode)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B).withOpacity(0.92),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: const Color(0xFFFFB800),
                      width: 1.1,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: Color(0xFFFFB800),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      const Text(
                        'PREVIEW • NOT LIVE',
                        style: TextStyle(
                          color: Color(0xFFFFD54F),
                          fontWeight: FontWeight.w900,
                          fontSize: 10,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ],
                  ),
                )
              else ...[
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
                        'LIVE • ${_formatElapsed(_elapsed)}',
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

                // Live Viewer Counter Pill (Hidden in Preview Mode; counts only actual viewers when Live)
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
              ],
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
          if (!isPreviewMode &&
              _activeStream != null &&
              _activeStream!.title.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black.withOpacity(0.45),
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
  /// Stream title input, high-contrast game selector chips (visible only to streamer
  /// during setup), camera flip button (Front/Back), mic mute/unmute, and "GO LIVE NOW" button.
  Widget _buildHostPreLiveSetupOverlay() {
    final isBackCam = _cameraPosition == CameraPosition.back;

    return Theme(
      data: ThemeData.dark(),
      child: Container(
        margin: const EdgeInsets.all(14),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFF12161F).withOpacity(0.95),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: const Color(0xFFFF2D55).withOpacity(0.55),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.65),
              blurRadius: 20,
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Preview Banner Info Pill
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFFFFB800).withOpacity(0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFFFFB800).withOpacity(0.45),
                  width: 0.9,
                ),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.visibility_outlined,
                    color: Color(0xFFFFD54F),
                    size: 15,
                  ),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Camera Preview Mode • You are not live yet (0 viewers until you tap GO LIVE NOW)',
                      style: TextStyle(
                        color: Color(0xFFFFE082),
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),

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
                // Camera Flip Button (Front <-> Back) with clear active camera label
                InkWell(
                  onTap: _isSwitchingCamera ? null : _flipCamera,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: const Color(0xFF00FF88).withOpacity(0.55),
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_isSwitchingCamera)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.8,
                              color: Color(0xFF00FF88),
                            ),
                          )
                        else
                          const Icon(
                            Icons.cameraswitch_rounded,
                            color: Color(0xFF00FF88),
                            size: 17,
                          ),
                        const SizedBox(width: 5),
                        Text(
                          isBackCam ? 'Back Cam' : 'Front Cam',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: _isMicMuted ? 'Enable Microphone' : 'Mute Microphone',
                  onPressed: _toggleMicMute,
                  style: IconButton.styleFrom(
                    backgroundColor: _isMicMuted
                        ? const Color(0xFFFF2D55).withOpacity(0.25)
                        : const Color(0xFF00FF88).withOpacity(0.20),
                    side: BorderSide(
                      color: _isMicMuted
                          ? const Color(0xFFFF2D55)
                          : const Color(0xFF00FF88),
                      width: 1.1,
                    ),
                  ),
                  icon: Icon(
                    _isMicMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                    color: _isMicMuted
                        ? const Color(0xFFFF2D55)
                        : const Color(0xFF00FF88),
                    size: 20,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Stream Title Input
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
                labelStyle:
                    const TextStyle(color: Colors.white70, fontSize: 12),
                hintText: 'e.g. Custom Room 1v1 • Join Fast!',
                hintStyle: const TextStyle(color: Colors.white38, fontSize: 13),
                filled: true,
                fillColor: const Color(0xFF1E293B),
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
            const SizedBox(height: 12),

            // Game Category Selector Header (Clarifies purpose for Streamer vs Viewer)
            Row(
              children: [
                const Icon(
                  Icons.sports_esports_rounded,
                  color: Color(0xFF00FF88),
                  size: 15,
                ),
                const SizedBox(width: 6),
                const Expanded(
                  child: Text(
                    'Select Stream Game (Viewers will see this game tag)',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFF00FF88).withOpacity(0.18),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: const Color(0xFF00FF88).withOpacity(0.6),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    _selectedGame,
                    style: const TextStyle(
                      color: Color(0xFF00FF88),
                      fontSize: 10.5,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // High-Contrast Custom Game Selection Chips (Never white-on-white in Light/Day mode)
            SizedBox(
              height: 36,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: LiveStreamService.streamGameCategories.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, idx) {
                  final game = LiveStreamService.streamGameCategories[idx];
                  final selected = game == _selectedGame;
                  return GestureDetector(
                    onTap: () => _handleSelectGameCategory(game),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: selected
                            ? const Color(0xFF00FF88)
                            : const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: selected
                              ? const Color(0xFF00FF88)
                              : const Color(0xFF475569),
                          width: selected ? 1.4 : 1.0,
                        ),
                        boxShadow: selected
                            ? [
                                BoxShadow(
                                  color:
                                      const Color(0xFF00FF88).withOpacity(0.35),
                                  blurRadius: 8,
                                ),
                              ]
                            : null,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (selected) ...[
                            const Icon(
                              Icons.check_circle_rounded,
                              color: Color(0xFF0B0E14),
                              size: 14,
                            ),
                            const SizedBox(width: 5),
                          ],
                          Text(
                            game,
                            style: TextStyle(
                              color: selected
                                  ? const Color(0xFF0B0E14)
                                  : Colors.white,
                              fontSize: 12,
                              fontWeight:
                                  selected ? FontWeight.w900 : FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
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
                  _isStartingOrJoining
                      ? 'Starting Broadcast...'
                      : 'GO LIVE NOW',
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
      ),
    );
  }

  /// Single upward-floating auto-fading live chat message overlay,
  /// message input box, host camera/mic controls, and floating heart button.
  Widget _buildLiveBottomChatAndControlsOverlay() {
    final hostId = _activeStream?.hostId ?? '';

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. Single Upward-Floating & Auto-Hiding Live Chat Message Bubbles
          // (Removed the duplicate static 200px ListView that left a 2nd copy stuck behind on screen)
          if (_floatingChatBubbles.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: _floatingChatBubbles.map((msg) {
                  final uiKey = _messageUiKeyById[msg.id] ?? msg.id;
                  return _AnimatedFloatingChatBubbleWidget(
                    key: ValueKey('float_chat_$uiKey'),
                    message: msg,
                    isHostSender:
                        hostId.isNotEmpty && msg.senderId == hostId,
                  );
                }).toList(),
              ),
            ),

          // 3. Bottom Input Bar + Host Controls + Floating Heart Trigger
          Row(
            children: [
              Expanded(
                child: Container(
                  height: 44,
                  padding: const EdgeInsets.only(left: 14, right: 6),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.62),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: Colors.white30, width: 0.9),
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
                      IconButton(
                        onPressed: _handleSendChat,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 34,
                        ),
                        icon: const Icon(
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
                  tooltip: _cameraPosition == CameraPosition.back
                      ? 'Switch to Front Camera'
                      : 'Switch to Back Camera',
                  onTap: _flipCamera,
                ),
              ],
              const SizedBox(width: 6),
              _buildCircleControlBtn(
                icon: _isMicMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                tooltip: _isMicMuted ? 'Enable Microphone' : 'Mute Microphone',
                activeColor: _isMicMuted
                    ? const Color(0xFFFF2D55)
                    : const Color(0xFF00FF88).withOpacity(0.22),
                borderColor: _isMicMuted
                    ? const Color(0xFFFF2D55)
                    : const Color(0xFF00FF88),
                iconColor:
                    _isMicMuted ? Colors.white : const Color(0xFF00FF88),
                onTap: _toggleMicMute,
              ),
              if (widget.isHost) ...[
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
    Color borderColor = Colors.white24,
    Color iconColor = Colors.white,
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
            border: Border.all(color: borderColor, width: 1.1),
          ),
          child: Icon(icon, color: iconColor, size: 20),
        ),
      ),
    );
  }

  /// Shown if a non-verified user navigates to `LiveStreamRoomScreen(isHost: true)`.
  Widget _buildVerifiedRequiredOverlay() {
    return Container(
      color: const Color(0xFF0B0E14).withOpacity(0.95),
      padding: const EdgeInsets.symmetric(horizontal: 26),
      child: Center(
        child: Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: const Color(0xFF161B26),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: const Color(0xFF1877F2).withOpacity(0.6),
              width: 1.3,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF1877F2).withOpacity(0.16),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.verified_rounded,
                  color: Color(0xFF1877F2),
                  size: 44,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Verified Blue Tick Required',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 19,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Hosting a Live Stream is exclusively available for Verified (Blue Tick) gamers. You can still watch and chat in any active live stream!',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white70,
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
                    backgroundColor: const Color(0xFF1877F2),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: () {
                    Navigator.of(context).pushReplacement(
                      MaterialPageRoute(
                        builder: (_) => const VerificationScreen(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.verified_rounded, size: 18),
                  label: const Text(
                    'Get Blue Tick Verification',
                    style: TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text(
                  'Back to Live Streams',
                  style: TextStyle(
                    color: Colors.white70,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _hydrateEndedHostProfile({
    LiveStreamModel? stream,
    String? streamId,
  }) async {
    try {
      LiveStreamModel? resolvedStream = stream ?? _activeStream;
      final cleanStreamId = (streamId ?? resolvedStream?.id ?? widget.streamId ?? '').trim();
      if (resolvedStream == null && cleanStreamId.isNotEmpty) {
        resolvedStream = await _liveService.fetchStreamById(cleanStreamId);
      }

      String hostId = (resolvedStream?.hostId ?? '').trim();
      if (hostId.isEmpty) hostId = _resolvedHostId.trim();
      if (hostId.isEmpty) hostId = (widget.fallbackHostId ?? '').trim();

      String hostName = (resolvedStream?.hostName ?? '').trim();
      if (hostName.isEmpty || hostName.toLowerCase() == 'host') {
        hostName = _resolvedHostName.trim();
      }
      if (hostName.isEmpty || hostName.toLowerCase() == 'host') {
        hostName = (widget.fallbackHostName ?? '').trim();
      }

      String hostAvatar = (resolvedStream?.hostAvatar ?? '').trim();
      if (hostAvatar.isEmpty) hostAvatar = _resolvedHostAvatar.trim();
      if (hostAvatar.isEmpty) hostAvatar = (widget.fallbackHostAvatar ?? '').trim();

      String hostUsername = _resolvedHostUsername.trim();

      if (hostId.isNotEmpty) {
        final profile = await _liveService.fetchHostProfileById(hostId);
        if (profile != null) {
          final pId = (profile['id'] ?? '').trim();
          final pDisplay = (profile['display_name'] ?? '').trim();
          final pUsername = (profile['username'] ?? '').trim();
          final pAvatar = (profile['avatar_url'] ?? '').trim();
          if (pId.isNotEmpty) hostId = pId;
          if (pDisplay.isNotEmpty && pDisplay.toLowerCase() != 'host') {
            hostName = pDisplay;
          } else if ((hostName.isEmpty || hostName.toLowerCase() == 'host') &&
              pUsername.isNotEmpty) {
            hostName = pUsername;
          }
          if (pUsername.isNotEmpty) hostUsername = pUsername;
          if (pAvatar.isNotEmpty) hostAvatar = pAvatar;
        }
      }

      if (!mounted) return;
      setState(() {
        if (resolvedStream != null) {
          _activeStream = resolvedStream;
        }
        if (hostId.isNotEmpty) _resolvedHostId = hostId;
        if (hostName.isNotEmpty && hostName.toLowerCase() != 'host') {
          _resolvedHostName = hostName;
        }
        if (hostUsername.isNotEmpty) _resolvedHostUsername = hostUsername;
        if (hostAvatar.isNotEmpty) _resolvedHostAvatar = hostAvatar;
      });
    } catch (e) {
      debugPrint('[LiveStreamRoomScreen] _hydrateEndedHostProfile note: $e');
    }
  }

  /// Displayed to viewers automatically when the host ends the stream or disconnects.
  /// Uses a 100% solid opaque background so underlying live screen text never bleeds through.
  Widget _buildStreamEndedOverlay() {
    final rawStreamHostId = (_activeStream?.hostId ?? '').trim();
    final hostId = rawStreamHostId.isNotEmpty
        ? rawStreamHostId
        : (_resolvedHostId.isNotEmpty
            ? _resolvedHostId
            : (widget.fallbackHostId ?? '').trim());

    final rawStreamName = (_activeStream?.hostName ?? '').trim();
    final hostName =
        (rawStreamName.isNotEmpty && rawStreamName.toLowerCase() != 'host')
            ? rawStreamName
            : (_resolvedHostName.isNotEmpty
                ? _resolvedHostName
                : ((widget.fallbackHostName ?? '').trim().isNotEmpty
                    ? widget.fallbackHostName!.trim()
                    : (_resolvedHostUsername.isNotEmpty
                        ? _resolvedHostUsername
                        : 'Streamer')));

    final hostUsername = _resolvedHostUsername.trim();
    final showUsernameTag = hostUsername.isNotEmpty &&
        hostUsername.toLowerCase() != hostName.toLowerCase();

    final rawStreamAvatar = (_activeStream?.hostAvatar ?? '').trim();
    final hostAvatar = rawStreamAvatar.isNotEmpty
        ? rawStreamAvatar
        : (_resolvedHostAvatar.isNotEmpty
            ? _resolvedHostAvatar
            : (widget.fallbackHostAvatar ?? '').trim());

    void openHostProfile() {
      if (hostId.isEmpty) return;
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => GamerProfileScreen(userId: hostId),
        ),
      );
    }

    return SizedBox.expand(
      child: Material(
        color: const Color(0xFF0B0E14),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
              child: Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxWidth: 360),
                padding: const EdgeInsets.fromLTRB(24, 28, 24, 26),
                decoration: BoxDecoration(
                  color: const Color(0xFF151923),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: Colors.white.withOpacity(0.10),
                    width: 1.2,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.55),
                      blurRadius: 28,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GestureDetector(
                      onTap: hostId.isNotEmpty ? openHostProfile : null,
                      child: Container(
                        padding: const EdgeInsets.all(3.5),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: const Color(0xFFFF2D55).withOpacity(0.75),
                            width: 2.2,
                          ),
                        ),
                        child: GamerAvatar(
                          photoUrl: hostAvatar,
                          displayName: hostName,
                          radius: 40,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    GestureDetector(
                      onTap: hostId.isNotEmpty ? openHostProfile : null,
                      child: Column(
                        children: [
                          Text(
                            hostName,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (showUsernameTag) ...[
                            const SizedBox(height: 2),
                            Text(
                              '@$hostUsername',
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFF8FA0B8),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF2D55).withOpacity(0.16),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: const Color(0xFFFF2D55).withOpacity(0.45),
                        ),
                      ),
                      child: const Text(
                        'BROADCAST ENDED',
                        style: TextStyle(
                          color: Color(0xFFFF4D6D),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.7,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Live Stream Ended',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '$hostName has ended the live broadcast. Thanks for watching!',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Color(0xFFB8C2D1),
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 22),
                    if (hostId.isNotEmpty) ...[
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withOpacity(0.22),
                              width: 1.2,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: openHostProfile,
                          icon: const Icon(Icons.person_outline_rounded, size: 19),
                          label: const Text(
                            'View Profile',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF1877F2),
                          foregroundColor: Colors.white,
                          elevation: 0,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: () async {
                          final streamId =
                              _activeStream?.id ?? widget.initialStream?.id ?? '';
                          if (streamId.isNotEmpty) {
                            _liveService.markStreamEndedLocally(streamId);
                          }
                          _liveService.clearActiveStreamState(
                            streamId.isNotEmpty ? streamId : null,
                          );
                          await _cleanupAndEndIfNeeded();
                          if (!mounted) return;
                          Navigator.of(context).pop();
                        },
                        icon: const Icon(Icons.arrow_back_rounded, size: 19),
                        label: const Text(
                          'Back to Live',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.2,
                          ),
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

/// Upward-floating and auto-fading live chat message bubble widget.
class _AnimatedFloatingChatBubbleWidget extends StatefulWidget {
  final StreamMessageModel message;
  final bool isHostSender;

  const _AnimatedFloatingChatBubbleWidget({
    super.key,
    required this.message,
    required this.isHostSender,
  });

  @override
  State<_AnimatedFloatingChatBubbleWidget> createState() =>
      _AnimatedFloatingChatBubbleWidgetState();
}

class _AnimatedFloatingChatBubbleWidgetState
    extends State<_AnimatedFloatingChatBubbleWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3600),
    )..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final msg = widget.message;
    final isHost = widget.isHostSender;

    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final t = _controller.value;
          // Slides/floats smoothly upward as it enters and drifts up before fading out
          final double dy = t < 0.14
              ? (16.0 * (1.0 - (t / 0.14)))
              : (-26.0 * ((t - 0.14) / 0.86));
          final double opacity = t < 0.10
              ? (t / 0.10).clamp(0.0, 1.0)
              : (t < 0.74
                  ? 1.0
                  : (1.0 - ((t - 0.74) / 0.26)).clamp(0.0, 1.0));
          final double scale =
              t < 0.12 ? (0.92 + 0.08 * (t / 0.12)) : 1.0;

          return Transform.translate(
            offset: Offset(0, dy),
            child: Transform.scale(
              scale: scale,
              alignment: Alignment.centerLeft,
              child: Opacity(
                opacity: opacity,
                child: child,
              ),
            ),
          );
        },
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.82,
          ),
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 8,
          ),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                const Color(0xFF161B26).withOpacity(0.95),
                const Color(0xFF0F172A).withOpacity(0.92),
              ],
            ),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: isHost
                  ? const Color(0xFFFF2D55)
                  : const Color(0xFF00FF88).withOpacity(0.85),
              width: 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color:
                    (isHost ? const Color(0xFFFF2D55) : const Color(0xFF00FF88))
                        .withOpacity(0.28),
                blurRadius: 12,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GamerAvatar(
                photoUrl: msg.senderAvatar,
                displayName: msg.senderName,
                radius: 12,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: RichText(
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  text: TextSpan(
                    children: [
                      if (isHost)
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
                          color: isHost
                              ? const Color(0xFFFF2D55)
                              : const Color(0xFF00FF88),
                          fontWeight: FontWeight.w900,
                          fontSize: 12.5,
                        ),
                      ),
                      TextSpan(
                        text: msg.message,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
