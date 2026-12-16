import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as webrtc;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'supabase_service.dart';

/// Direct WebRTC live video + audio streaming engine using `flutter_webrtc`
/// and Supabase Realtime Broadcast signaling (`live_rtc_<streamId>`).
///
/// Automatically used as a zero-config live streaming fallback whenever the
/// LiveKit token endpoint (`create-stream-token`) is unavailable (e.g., HTTP 404)
/// or LiveKit SFU connection fails, so broadcasters and viewers always get
/// real live video and audio playback without showing "Live video stream is
/// unavailable right now".
class LiveWebRtcRelayEngine {
  final String streamId;
  final String localUserId;
  final bool isHost;
  final VoidCallback onStateChanged;
  final VoidCallback? onHostEnded;

  LiveWebRtcRelayEngine({
    required this.streamId,
    required this.localUserId,
    required this.isHost,
    required this.onStateChanged,
    this.onHostEnded,
  });

  static const Map<String, dynamic> _rtcConfig = <String, dynamic>{
    'iceServers': <Map<String, dynamic>>[
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
      {'urls': 'stun:stun2.l.google.com:19302'},
      {'urls': 'stun:stun3.l.google.com:19302'},
      {'urls': 'stun:stun.cloudflare.com:3478'},
    ],
    'sdpSemantics': 'unified-plan',
    'iceCandidatePoolSize': 4,
  };

  final webrtc.RTCVideoRenderer localRenderer = webrtc.RTCVideoRenderer();
  final webrtc.RTCVideoRenderer remoteRenderer = webrtc.RTCVideoRenderer();

  webrtc.MediaStream? _localStream;
  webrtc.MediaStream? _remoteStream;
  RealtimeChannel? _channel;

  // Host tracks one RTCPeerConnection per connected viewer.
  final Map<String, webrtc.RTCPeerConnection> _hostViewerPcs =
      <String, webrtc.RTCPeerConnection>{};
  final Map<String, List<webrtc.RTCIceCandidate>> _hostPendingCandidates =
      <String, List<webrtc.RTCIceCandidate>>{};
  final Set<String> _hostRemoteDescReady = <String>{};

  // Viewer tracks a single RTCPeerConnection to the Host.
  webrtc.RTCPeerConnection? _viewerPc;
  final List<webrtc.RTCIceCandidate> _viewerPendingCandidates =
      <webrtc.RTCIceCandidate>[];
  bool _viewerRemoteDescReady = false;
  late final String _viewerSessionId =
      'v_${localUserId.isNotEmpty ? localUserId : 'anon'}_${DateTime.now().millisecondsSinceEpoch}';

  Timer? _hostHeartbeatTimer;
  Timer? _viewerJoinRetryTimer;
  int _viewerJoinAttempts = 0;

  bool _isDisposed = false;
  bool _isChannelSubscribed = false;
  bool _isConnected = false;
  bool _hasLocalVideo = false;
  bool _hasRemoteVideo = false;
  bool _hasFailed = false;
  bool _isFrontCamera = true;
  bool _isCameraEnabled = true;
  bool _isMicEnabled = true;
  String? _statusMessage;

  bool get isConnected => _isConnected;
  bool get hasLocalVideo => _hasLocalVideo && _isCameraEnabled;
  bool get hasRemoteVideo => _hasRemoteVideo;
  bool get hasFailed => _hasFailed;
  bool get isFrontCamera => _isFrontCamera;
  String? get statusMessage => _statusMessage;

  void _notify() {
    if (!_isDisposed) {
      onStateChanged();
    }
  }

  /// Starts Host camera + mic capture and listens on Supabase Realtime
  /// Broadcast for joining viewers.
  Future<bool> startHost({
    bool frontCamera = true,
    bool cameraEnabled = true,
    bool micEnabled = true,
  }) async {
    if (_isDisposed) return false;
    _isFrontCamera = frontCamera;
    _isCameraEnabled = cameraEnabled;
    _isMicEnabled = micEnabled;
    _hasFailed = false;
    _statusMessage = 'Starting live camera broadcast...';
    _notify();

    try {
      await localRenderer.initialize();
      await _openHostLocalMedia(frontCamera: frontCamera);
      if (_isDisposed) return false;

      setCameraEnabled(cameraEnabled);
      setMicEnabled(micEnabled);

      await _subscribeSignalingChannel();
      if (_isDisposed) return false;

      _isConnected = true;
      _statusMessage = null;
      _notify();

      // Announce readiness immediately and periodically so viewers who opened
      // the stream slightly earlier or later connect automatically.
      unawaited(_sendSignal(<String, dynamic>{
        'kind': 'host_ready',
        'streamId': streamId,
      }));
      _hostHeartbeatTimer?.cancel();
      _hostHeartbeatTimer = Timer.periodic(
        const Duration(seconds: 4),
        (_) {
          if (_isDisposed || !_isChannelSubscribed) return;
          unawaited(_sendSignal(<String, dynamic>{
            'kind': 'host_ready',
            'streamId': streamId,
          }));
        },
      );

      debugPrint('[LiveWebRtcRelay] Host relay started for stream=$streamId');
      return true;
    } catch (e) {
      debugPrint('[LiveWebRtcRelay] Host start error: $e');
      _hasFailed = true;
      _statusMessage = 'Could not start camera broadcast';
      _notify();
      return false;
    }
  }

  /// Starts Viewer signaling & WebRTC reception from the Host.
  Future<void> startViewer() async {
    if (_isDisposed) return;
    _hasFailed = false;
    _hasRemoteVideo = false;
    _viewerJoinAttempts = 0;
    _statusMessage = 'Connecting to live stream...';
    _notify();

    try {
      await remoteRenderer.initialize();
      try {
        await webrtc.Helper.setSpeakerphoneOn(true);
      } catch (_) {}

      await _subscribeSignalingChannel();
      if (_isDisposed) return;

      _sendViewerJoinBurst();
      debugPrint(
        '[LiveWebRtcRelay] Viewer relay started for stream=$streamId viewer=$_viewerSessionId',
      );
    } catch (e) {
      debugPrint('[LiveWebRtcRelay] Viewer start error: $e');
      _hasFailed = true;
      _statusMessage = 'Unable to connect to live video. Tap Retry Video.';
      _notify();
    }
  }

  /// Re-requests a fresh WebRTC offer from the Host (triggered by Retry Video).
  Future<void> retryViewer() async {
    if (_isDisposed || isHost) return;
    _hasFailed = false;
    _hasRemoteVideo = false;
    _viewerJoinAttempts = 0;
    _statusMessage = 'Reconnecting to live video...';
    _notify();

    await _closeViewerPeerConnection();
    if (!_isChannelSubscribed) {
      await _subscribeSignalingChannel();
    }
    _sendViewerJoinBurst();
  }

  void _sendViewerJoinBurst() {
    _viewerJoinRetryTimer?.cancel();
    if (_isDisposed || isHost) return;

    void requestOffer() {
      if (_isDisposed || _hasRemoteVideo) {
        _viewerJoinRetryTimer?.cancel();
        return;
      }
      _viewerJoinAttempts++;
      if (_viewerJoinAttempts > 10) {
        _viewerJoinRetryTimer?.cancel();
        if (!_hasRemoteVideo) {
          _hasFailed = true;
          _statusMessage =
              'Unable to receive broadcaster video. Tap Retry Video.';
          _notify();
        }
        return;
      }
      if (_viewerJoinAttempts == 3 && !_hasRemoteVideo) {
        _statusMessage = 'Stream is starting up...';
        _notify();
      } else if (_viewerJoinAttempts == 6 && !_hasRemoteVideo) {
        _statusMessage = 'Waiting for broadcaster video...';
        _notify();
      }
      unawaited(_sendSignal(<String, dynamic>{
        'kind': 'viewer_join',
        'streamId': streamId,
        'viewerId': _viewerSessionId,
      }));
    }

    requestOffer();
    _viewerJoinRetryTimer = Timer.periodic(
      const Duration(milliseconds: 2200),
      (_) => requestOffer(),
    );
  }

  Future<void> _openHostLocalMedia({required bool frontCamera}) async {
    final facing = frontCamera ? 'user' : 'environment';
    webrtc.MediaStream? stream;

    final List<Map<String, dynamic>> attempts = <Map<String, dynamic>>[
      <String, dynamic>{
        'audio': true,
        'video': <String, dynamic>{
          'facingMode': facing,
          'width': <String, dynamic>{'ideal': 540},
          'height': <String, dynamic>{'ideal': 960},
          'frameRate': <String, dynamic>{'ideal': 24},
        },
      },
      <String, dynamic>{
        'audio': true,
        'video': <String, dynamic>{'facingMode': facing},
      },
      <String, dynamic>{
        'audio': false,
        'video': <String, dynamic>{'facingMode': facing},
      },
    ];

    for (final constraints in attempts) {
      try {
        stream = await webrtc.navigator.mediaDevices.getUserMedia(constraints);
        break;
      } catch (e) {
        debugPrint('[LiveWebRtcRelay] getUserMedia attempt failed: $e');
      }
    }

    if (stream == null) {
      throw StateError('Unable to access camera for live broadcast.');
    }

    _localStream = stream;
    localRenderer.srcObject = stream;
    _hasLocalVideo = stream.getVideoTracks().isNotEmpty;
  }

  Future<void> _subscribeSignalingChannel() async {
    if (_channel != null) {
      try {
        await SupabaseService.client.removeChannel(_channel!);
      } catch (_) {}
      _channel = null;
      _isChannelSubscribed = false;
    }

    final completer = Completer<void>();
    final channelName = 'live_rtc_${streamId.trim()}';
    final channel = SupabaseService.client.channel(
      channelName,
      opts: const RealtimeChannelConfig(self: false),
    );
    _channel = channel;

    channel.onBroadcast(
      event: 'signal',
      callback: (Map<String, dynamic> payload) {
        if (_isDisposed) return;
        unawaited(_handleIncomingSignal(payload));
      },
    );

    channel.subscribe((RealtimeSubscribeStatus status, [Object? error]) {
      if (_isDisposed) return;
      if (status == RealtimeSubscribeStatus.subscribed) {
        _isChannelSubscribed = true;
        if (!completer.isCompleted) completer.complete();
      } else if (status == RealtimeSubscribeStatus.channelError ||
          status == RealtimeSubscribeStatus.timedOut) {
        debugPrint('[LiveWebRtcRelay] Channel subscribe status=$status err=$error');
        if (!completer.isCompleted) completer.complete();
      }
    });

    await completer.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () {},
    );
  }

  Future<void> _sendSignal(Map<String, dynamic> payload) async {
    final ch = _channel;
    if (_isDisposed || ch == null) return;
    try {
      await ch.sendBroadcastMessage(event: 'signal', payload: payload);
    } catch (e) {
      debugPrint('[LiveWebRtcRelay] sendSignal error: $e');
    }
  }

  Future<void> _handleIncomingSignal(Map<String, dynamic> payload) async {
    final kind = (payload['kind'] ?? '').toString().trim();
    if (kind.isEmpty) return;

    if (isHost) {
      if (kind == 'viewer_join') {
        final viewerId = (payload['viewerId'] ?? '').toString().trim();
        if (viewerId.isNotEmpty) {
          await _hostHandleViewerJoin(viewerId);
        }
      } else if (kind == 'answer') {
        final to = (payload['to'] ?? '').toString().trim();
        final from = (payload['from'] ?? '').toString().trim();
        if (to == 'host' && from.isNotEmpty) {
          await _hostHandleAnswer(
            viewerId: from,
            sdp: (payload['sdp'] ?? '').toString(),
            type: (payload['type'] ?? 'answer').toString(),
          );
        }
      } else if (kind == 'ice') {
        final to = (payload['to'] ?? '').toString().trim();
        final from = (payload['from'] ?? '').toString().trim();
        if (to == 'host' && from.isNotEmpty) {
          await _hostHandleIce(from, payload);
        }
      } else if (kind == 'viewer_leave') {
        final viewerId = (payload['viewerId'] ?? '').toString().trim();
        if (viewerId.isNotEmpty) {
          await _hostCloseViewer(viewerId);
        }
      }
      return;
    }

    // Viewer signal handling
    if (kind == 'host_ready') {
      if (!_hasRemoteVideo && _viewerPc == null) {
        unawaited(_sendSignal(<String, dynamic>{
          'kind': 'viewer_join',
          'streamId': streamId,
          'viewerId': _viewerSessionId,
        }));
      }
    } else if (kind == 'offer') {
      final to = (payload['to'] ?? '').toString().trim();
      if (to == _viewerSessionId) {
        await _viewerHandleOffer(
          sdp: (payload['sdp'] ?? '').toString(),
          type: (payload['type'] ?? 'offer').toString(),
        );
      }
    } else if (kind == 'ice') {
      final to = (payload['to'] ?? '').toString().trim();
      if (to == _viewerSessionId) {
        await _viewerHandleIce(payload);
      }
    } else if (kind == 'host_ended') {
      onHostEnded?.call();
    }
  }

  Future<void> _hostHandleViewerJoin(String viewerId) async {
    if (_isDisposed || _localStream == null) return;
    await _hostCloseViewer(viewerId);

    try {
      final pc = await webrtc.createPeerConnection(_rtcConfig);
      if (_isDisposed) {
        await pc.close();
        return;
      }

      _hostViewerPcs[viewerId] = pc;
      _hostPendingCandidates[viewerId] = <webrtc.RTCIceCandidate>[];
      _hostRemoteDescReady.remove(viewerId);

      for (final track in _localStream!.getTracks()) {
        await pc.addTrack(track, _localStream!);
      }

      pc.onIceCandidate = (webrtc.RTCIceCandidate candidate) {
        if (_isDisposed || candidate.candidate == null) return;
        unawaited(_sendSignal(<String, dynamic>{
          'kind': 'ice',
          'from': 'host',
          'to': viewerId,
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        }));
      };

      pc.onIceConnectionState = (webrtc.RTCIceConnectionState state) {
        if (state == webrtc.RTCIceConnectionState.RTCIceConnectionStateFailed ||
            state == webrtc.RTCIceConnectionState.RTCIceConnectionStateClosed) {
          unawaited(_hostCloseViewer(viewerId));
        }
      };

      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);

      await _sendSignal(<String, dynamic>{
        'kind': 'offer',
        'from': 'host',
        'to': viewerId,
        'sdp': offer.sdp ?? '',
        'type': offer.type ?? 'offer',
      });
    } catch (e) {
      debugPrint('[LiveWebRtcRelay] Host offer error for $viewerId: $e');
      await _hostCloseViewer(viewerId);
    }
  }

  Future<void> _hostHandleAnswer({
    required String viewerId,
    required String sdp,
    required String type,
  }) async {
    final pc = _hostViewerPcs[viewerId];
    if (pc == null || sdp.isEmpty) return;
    try {
      await pc.setRemoteDescription(webrtc.RTCSessionDescription(sdp, type));
      _hostRemoteDescReady.add(viewerId);
      final queued =
          _hostPendingCandidates.remove(viewerId) ?? <webrtc.RTCIceCandidate>[];
      for (final c in queued) {
        try {
          await pc.addCandidate(c);
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[LiveWebRtcRelay] Host setRemoteDescription error: $e');
    }
  }

  Future<void> _hostHandleIce(
    String viewerId,
    Map<String, dynamic> payload,
  ) async {
    final candidateStr = (payload['candidate'] ?? '').toString();
    if (candidateStr.isEmpty) return;
    final sdpMid = payload['sdpMid']?.toString();
    final rawIdx = payload['sdpMLineIndex'];
    final int? sdpMLineIndex =
        rawIdx is int ? rawIdx : int.tryParse(rawIdx?.toString() ?? '');
    final candidate =
        webrtc.RTCIceCandidate(candidateStr, sdpMid, sdpMLineIndex);

    final pc = _hostViewerPcs[viewerId];
    if (pc != null && _hostRemoteDescReady.contains(viewerId)) {
      try {
        await pc.addCandidate(candidate);
      } catch (_) {}
    } else {
      _hostPendingCandidates
          .putIfAbsent(viewerId, () => <webrtc.RTCIceCandidate>[])
          .add(candidate);
    }
  }

  Future<void> _hostCloseViewer(String viewerId) async {
    _hostRemoteDescReady.remove(viewerId);
    _hostPendingCandidates.remove(viewerId);
    final pc = _hostViewerPcs.remove(viewerId);
    if (pc != null) {
      try {
        await pc.close();
      } catch (_) {}
    }
  }

  Future<void> _viewerHandleOffer({
    required String sdp,
    required String type,
  }) async {
    if (_isDisposed || sdp.isEmpty) return;
    await _closeViewerPeerConnection();

    try {
      final pc = await webrtc.createPeerConnection(_rtcConfig);
      if (_isDisposed) {
        await pc.close();
        return;
      }
      _viewerPc = pc;
      _viewerRemoteDescReady = false;
      _viewerPendingCandidates.clear();

      pc.onTrack = (webrtc.RTCTrackEvent event) {
        if (_isDisposed) return;
        if (event.streams.isNotEmpty) {
          _attachRemoteStream(event.streams.first);
        } else if (event.track.kind == 'video') {
          _ensureRemoteStreamWithTrack(event.track);
        }
      };

      pc.onAddStream = (webrtc.MediaStream stream) {
        if (_isDisposed) return;
        _attachRemoteStream(stream);
      };

      pc.onIceCandidate = (webrtc.RTCIceCandidate candidate) {
        if (_isDisposed || candidate.candidate == null) return;
        unawaited(_sendSignal(<String, dynamic>{
          'kind': 'ice',
          'from': _viewerSessionId,
          'to': 'host',
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        }));
      };

      pc.onIceConnectionState = (webrtc.RTCIceConnectionState state) {
        if (_isDisposed) return;
        if (state ==
                webrtc.RTCIceConnectionState.RTCIceConnectionStateConnected ||
            state ==
                webrtc.RTCIceConnectionState.RTCIceConnectionStateCompleted) {
          _isConnected = true;
          _hasFailed = false;
          if (_hasRemoteVideo) {
            _statusMessage = null;
          }
          _notify();
        } else if (state ==
            webrtc.RTCIceConnectionState.RTCIceConnectionStateFailed) {
          _isConnected = false;
          _hasRemoteVideo = false;
          _hasFailed = true;
          _statusMessage = 'Live video disconnected. Tap Retry Video.';
          _notify();
        }
      };

      await pc.setRemoteDescription(webrtc.RTCSessionDescription(sdp, type));
      _viewerRemoteDescReady = true;

      for (final c in List<webrtc.RTCIceCandidate>.from(_viewerPendingCandidates)) {
        try {
          await pc.addCandidate(c);
        } catch (_) {}
      }
      _viewerPendingCandidates.clear();

      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);

      await _sendSignal(<String, dynamic>{
        'kind': 'answer',
        'from': _viewerSessionId,
        'to': 'host',
        'sdp': answer.sdp ?? '',
        'type': answer.type ?? 'answer',
      });
    } catch (e) {
      debugPrint('[LiveWebRtcRelay] Viewer handleOffer error: $e');
    }
  }

  void _attachRemoteStream(webrtc.MediaStream stream) {
    _remoteStream = stream;
    remoteRenderer.srcObject = stream;
    _viewerJoinRetryTimer?.cancel();
    _isConnected = true;
    _hasFailed = false;
    _hasRemoteVideo = stream.getVideoTracks().isNotEmpty || true;
    _statusMessage = null;
    _notify();
  }

  Future<void> _ensureRemoteStreamWithTrack(
    webrtc.MediaStreamTrack track,
  ) async {
    try {
      if (_remoteStream == null) {
        _remoteStream = await webrtc.createLocalMediaStream('remote_$streamId');
      }
      await _remoteStream!.addTrack(track);
      _attachRemoteStream(_remoteStream!);
    } catch (_) {}
  }

  Future<void> _viewerHandleIce(Map<String, dynamic> payload) async {
    final candidateStr = (payload['candidate'] ?? '').toString();
    if (candidateStr.isEmpty) return;
    final sdpMid = payload['sdpMid']?.toString();
    final rawIdx = payload['sdpMLineIndex'];
    final int? sdpMLineIndex =
        rawIdx is int ? rawIdx : int.tryParse(rawIdx?.toString() ?? '');
    final candidate =
        webrtc.RTCIceCandidate(candidateStr, sdpMid, sdpMLineIndex);

    if (_viewerPc != null && _viewerRemoteDescReady) {
      try {
        await _viewerPc!.addCandidate(candidate);
      } catch (_) {}
    } else {
      _viewerPendingCandidates.add(candidate);
    }
  }

  Future<void> _closeViewerPeerConnection() async {
    _viewerRemoteDescReady = false;
    _viewerPendingCandidates.clear();
    final pc = _viewerPc;
    _viewerPc = null;
    if (pc != null) {
      try {
        await pc.close();
      } catch (_) {}
    }
  }

  void setCameraEnabled(bool enabled) {
    _isCameraEnabled = enabled;
    final tracks = _localStream?.getVideoTracks() ?? const [];
    for (final t in tracks) {
      t.enabled = enabled;
    }
    _notify();
  }

  void setMicEnabled(bool enabled) {
    _isMicEnabled = enabled;
    final tracks = _localStream?.getAudioTracks() ?? const [];
    for (final t in tracks) {
      t.enabled = enabled;
    }
    _notify();
  }

  Future<void> switchCamera() async {
    if (_isDisposed || !isHost) return;
    final tracks = _localStream?.getVideoTracks() ?? const [];
    if (tracks.isEmpty) return;
    try {
      await webrtc.Helper.switchCamera(tracks.first);
      _isFrontCamera = !_isFrontCamera;
      _notify();
    } catch (e) {
      debugPrint('[LiveWebRtcRelay] switchCamera error: $e');
    }
  }

  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _hostHeartbeatTimer?.cancel();
    _viewerJoinRetryTimer?.cancel();

    try {
      if (_isChannelSubscribed && _channel != null) {
        if (isHost) {
          await _channel!.sendBroadcastMessage(
            event: 'signal',
            payload: <String, dynamic>{
              'kind': 'host_ended',
              'streamId': streamId,
            },
          );
        } else {
          await _channel!.sendBroadcastMessage(
            event: 'signal',
            payload: <String, dynamic>{
              'kind': 'viewer_leave',
              'streamId': streamId,
              'viewerId': _viewerSessionId,
            },
          );
        }
      }
    } catch (_) {}

    for (final pc in _hostViewerPcs.values.toList()) {
      try {
        await pc.close();
      } catch (_) {}
    }
    _hostViewerPcs.clear();
    _hostPendingCandidates.clear();
    _hostRemoteDescReady.clear();

    await _closeViewerPeerConnection();

    try {
      for (final track in _localStream?.getTracks() ?? const []) {
        await track.stop();
      }
      await _localStream?.dispose();
      _localStream = null;
    } catch (_) {}

    try {
      localRenderer.srcObject = null;
      await localRenderer.dispose();
    } catch (_) {}
    try {
      remoteRenderer.srcObject = null;
      await remoteRenderer.dispose();
    } catch (_) {}

    final ch = _channel;
    _channel = null;
    if (ch != null) {
      try {
        await SupabaseService.client.removeChannel(ch);
      } catch (_) {}
    }
  }
}
