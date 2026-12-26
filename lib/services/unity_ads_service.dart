import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../config/unity_ads_config.dart';

/// Callbacks for Unity Ads load lifecycle events.
class UnityAdLoadCallbacks {
  final void Function(String placementId)? onLoaded;
  final void Function(String placementId, String errorCode, String message)?
      onFailed;

  const UnityAdLoadCallbacks({
    this.onLoaded,
    this.onFailed,
  });
}

/// Callbacks for Unity Ads full-screen show lifecycle events
/// (Rewarded and Interstitial).
class UnityAdShowCallbacks {
  final void Function(String placementId)? onShown;
  final void Function(String placementId)? onClicked;
  final void Function(String placementId)? onCompleted;
  final void Function(String placementId)? onSkipped;
  final void Function(String placementId, String errorCode, String message)?
      onFailed;
  final void Function(String placementId)? onClosed;

  const UnityAdShowCallbacks({
    this.onShown,
    this.onClicked,
    this.onCompleted,
    this.onSkipped,
    this.onFailed,
    this.onClosed,
  });
}

/// Detailed result from attempting to show a Unity full-screen placement
/// (Rewarded or Interstitial), distinguishing verified completion (`COMPLETED`),
/// early dismiss (`SKIPPED`), and load/show failure.
class UnityAdShowResult {
  final String placementId;
  final bool shown;
  final bool completed;
  final bool skipped;
  final String? errorCode;
  final String? message;

  const UnityAdShowResult({
    required this.placementId,
    required this.shown,
    required this.completed,
    required this.skipped,
    this.errorCode,
    this.message,
  });

  bool get failed => !shown;
}

/// Callbacks for Unity Ads Banner lifecycle events.
class UnityBannerAdCallbacks {
  final void Function(String placementId)? onLoaded;
  final void Function(String placementId, String errorCode, String message)?
      onFailed;
  final void Function(String placementId)? onClicked;
  final void Function(String placementId)? onLeftApplication;
  final void Function(String placementId)? onDisposed;

  const UnityBannerAdCallbacks({
    this.onLoaded,
    this.onFailed,
    this.onClicked,
    this.onLeftApplication,
    this.onDisposed,
  });
}

/// Singleton service managing Unity Ads SDK initialization, background
/// preloading (Rewarded, Interstitial, and Banner), showing, error handling,
/// diagnostics, and disposal on Android via a dedicated native MethodChannel.
class UnityAdsService {
  UnityAdsService._internal() {
    _channel.setMethodCallHandler(_handleNativeCallback);
  }

  static final UnityAdsService instance = UnityAdsService._internal();
  factory UnityAdsService() => instance;

  static const List<int> _retryDelaysSeconds = <int>[4, 10, 20, 40];
  static const Duration _bannerNoFillCooldown = Duration(seconds: 20);

  final MethodChannel _channel =
      const MethodChannel(UnityAdsConfig.methodChannelName);

  bool _isInitialized = false;
  bool _testMode = UnityAdsConfig.defaultTestMode;
  Future<bool>? _initFuture;

  final Map<String, bool> _loadedPlacements = <String, bool>{};
  final Map<String, bool> _shownInProgress = <String, bool>{};
  final Map<String, int> _retryAttempts = <String, int>{};
  final Map<String, Timer?> _retryTimers = <String, Timer?>{};
  final Map<String, int> _preloadedBannerCounts = <String, int>{};
  final Map<String, DateTime> _bannerNoFillUntil = <String, DateTime>{};
  final Map<String, UnityAdLoadCallbacks> _loadCallbacks =
      <String, UnityAdLoadCallbacks>{};
  final Map<String, UnityAdShowCallbacks> _showCallbacks =
      <String, UnityAdShowCallbacks>{};
  final Map<String, Completer<bool>> _loadCompleters =
      <String, Completer<bool>>{};
  final Map<String, Completer<UnityAdShowResult>> _showCompleters =
      <String, Completer<UnityAdShowResult>>{};
  final Map<int, UnityBannerAdCallbacks> _bannerCallbacks =
      <int, UnityBannerAdCallbacks>{};
  final Map<int, ({String method, String placementId, String errorCode, String message})>
      _pendingBannerEvents =
      <int, ({String method, String placementId, String errorCode, String message})>{};

  /// Notifies listeners whenever a Unity placement or banner preload changes
  /// readiness so dual-network selectors can react immediately.
  final ValueNotifier<int> readinessVersionNotifier = ValueNotifier<int>(0);

  bool get isInitialized => _isInitialized;
  bool get isTestMode => _testMode;

  bool isPlacementLoaded(String placementId) =>
      _loadedPlacements[placementId] == true;

  bool get isRewardedLoaded =>
      isPlacementLoaded(UnityAdsConfig.rewardedPlacementId);

  bool get isInterstitialLoaded =>
      isPlacementLoaded(UnityAdsConfig.interstitialPlacementId);

  int preloadedBannerCount([
    String placementId = UnityAdsConfig.bannerPlacementId,
  ]) =>
      _preloadedBannerCounts[placementId] ?? 0;

  bool hasPreloadedBanner([
    String placementId = UnityAdsConfig.bannerPlacementId,
  ]) =>
      preloadedBannerCount(placementId) > 0;

  /// Returns true while [placementId] is inside a NO_FILL cooldown window
  /// so tab switches and preload retries do not flood Unity Ads requests.
  bool isBannerInNoFillCooldown([
    String placementId = UnityAdsConfig.bannerPlacementId,
  ]) {
    final until = _bannerNoFillUntil[placementId];
    if (until == null) return false;
    if (DateTime.now().isAfter(until)) {
      _bannerNoFillUntil.remove(placementId);
      return false;
    }
    return true;
  }

  bool _isNoFillError(String errorCode, String message) {
    final combined = '${errorCode.toUpperCase()} ${message.toUpperCase()}';
    return combined.contains('NO_FILL') ||
        combined.contains('NO FILL') ||
        combined.contains('NOFILL');
  }

  void _recordBannerNoFillIfApplicable(
    String placementId,
    String errorCode,
    String message,
  ) {
    if (_isNoFillError(errorCode, message)) {
      _bannerNoFillUntil[placementId] =
          DateTime.now().add(_bannerNoFillCooldown);
    }
  }

  void _logDiag(
    String event, {
    String? placementId,
    String? errorCode,
    String? message,
    String? extra,
  }) {
    final parts = <String>[
      'network=UnityAds',
      'event=$event',
      if (placementId != null && placementId.isNotEmpty)
        'placementId=$placementId',
      if (errorCode != null && errorCode.isNotEmpty) 'errorCode=$errorCode',
      if (message != null && message.isNotEmpty) 'message=$message',
      if (extra != null && extra.isNotEmpty) extra,
    ];
    debugPrint('[AdDiag] ${parts.join(' | ')}');
  }

  void _bumpReadiness() {
    readinessVersionNotifier.value = readinessVersionNotifier.value + 1;
  }

  /// Safely initializes the Unity Ads Android SDK once with the configured
  /// Game ID (`800535993`) and automatically preloads Rewarded, Interstitial,
  /// and Banner placements in the background for zero-delay UX.
  Future<bool> initialize({
    bool? testMode,
    bool autoPreload = true,
    VoidCallback? onComplete,
    void Function(String errorCode, String message)? onFailed,
  }) async {
    if (!UnityAdsConfig.isSupportedPlatform) {
      return false;
    }

    final bool resolvedTestMode = testMode ?? UnityAdsConfig.defaultTestMode;
    if (_isInitialized) {
      if (autoPreload) {
        unawaited(preloadAll());
      }
      onComplete?.call();
      return true;
    }

    if (_initFuture != null) {
      final ok = await _initFuture!;
      if (ok) {
        if (autoPreload) {
          unawaited(preloadAll());
        }
        onComplete?.call();
      } else {
        onFailed?.call('INIT_FAILED', 'Unity Ads initialization did not succeed');
      }
      return ok;
    }

    _testMode = resolvedTestMode;
    final completer = Completer<bool>();
    _initFuture = completer.future;

    _logDiag(
      'init_start',
      extra: 'gameId=${UnityAdsConfig.androidGameId} testMode=$_testMode',
    );

    try {
      final result = await _channel
          .invokeMapMethod<String, dynamic>('initialize', <String, dynamic>{
        'gameId': UnityAdsConfig.androidGameId,
        'testMode': _testMode,
      }).timeout(const Duration(seconds: 15));

      final bool success = result?['success'] == true;
      _isInitialized = success;
      if (success) {
        _logDiag(
          'init_success',
          extra: 'gameId=${UnityAdsConfig.androidGameId} testMode=$_testMode',
        );
        if (autoPreload) {
          unawaited(preloadAll());
        }
        onComplete?.call();
      } else {
        final code = (result?['errorCode'] ?? 'INIT_FAILED').toString();
        final message =
            (result?['message'] ?? 'Unity Ads initialization failed').toString();
        _logDiag('init_failed', errorCode: code, message: message);
        onFailed?.call(code, message);
      }
      if (!completer.isCompleted) {
        completer.complete(success);
      }
      if (!success) {
        _initFuture = null;
      }
      return success;
    } catch (e) {
      _logDiag('init_exception', errorCode: 'EXCEPTION', message: e.toString());
      onFailed?.call('EXCEPTION', e.toString());
      if (!completer.isCompleted) {
        completer.complete(false);
      }
      _initFuture = null;
      return false;
    }
  }

  /// Warms up Rewarded (`BP_Rewarded_Android`), Interstitial
  /// (`BP_Interstitial_Android`), and Banner (`BP_Banner_Android`) in the
  /// background so ads are ready before the user reaches any trigger.
  Future<void> preloadAll() async {
    if (!UnityAdsConfig.isSupportedPlatform) return;
    if (!_isInitialized) {
      final ok = await initialize(autoPreload: false);
      if (!ok) return;
    }

    // Start banner preload immediately so feed & bottom bars fill on entry.
    unawaited(preloadBanner());

    // Preload Rewarded and Interstitial right away (slightly staggered so
    // slow 4G links don't choke all 3 sockets at once).
    if (!isRewardedLoaded &&
        _loadCompleters[UnityAdsConfig.rewardedPlacementId] == null) {
      unawaited(loadRewardedAd());
    }
    Future<void>.delayed(const Duration(milliseconds: 450), () {
      if (_isInitialized &&
          !isInterstitialLoaded &&
          _loadCompleters[UnityAdsConfig.interstitialPlacementId] == null) {
        unawaited(loadInterstitialAd());
      }
    });
  }

  /// Requests native preloading of a Unity Banner (`BP_Banner_Android`) into
  /// the Android-side cache pool for zero-delay display.
  Future<void> preloadBanner({
    String placementId = UnityAdsConfig.bannerPlacementId,
    int width = UnityAdsConfig.bannerWidth,
    int height = UnityAdsConfig.bannerHeight,
  }) async {
    if (!UnityAdsConfig.isSupportedPlatform) return;
    if (isBannerInNoFillCooldown(placementId)) {
      _logDiag(
        'banner_preload_skipped_cooldown',
        placementId: placementId,
      );
      return;
    }
    if (!_isInitialized) {
      final ok = await initialize(autoPreload: false);
      if (!ok) return;
    }
    try {
      _logDiag(
        'banner_preload_request',
        placementId: placementId,
        extra: 'size=${width}x$height',
      );
      await _channel.invokeMethod<void>('preloadBanner', <String, dynamic>{
        'placementId': placementId,
        'width': width,
        'height': height,
      });
    } catch (e) {
      _logDiag(
        'banner_preload_exception',
        placementId: placementId,
        errorCode: 'EXCEPTION',
        message: e.toString(),
      );
    }
  }

  /// Loads a Unity Rewarded ad (`BP_Rewarded_Android`).
  Future<bool> loadRewardedAd({
    String placementId = UnityAdsConfig.rewardedPlacementId,
    UnityAdLoadCallbacks? callbacks,
    Duration timeout = const Duration(seconds: 20),
  }) {
    return loadPlacement(
      placementId: placementId,
      callbacks: callbacks,
      timeout: timeout,
    );
  }

  /// Shows a Unity Rewarded ad (`BP_Rewarded_Android`).
  /// Returns `true` ONLY when the user finishes the video (`COMPLETED`).
  Future<bool> showRewardedAd({
    String placementId = UnityAdsConfig.rewardedPlacementId,
    UnityAdShowCallbacks? callbacks,
    bool autoLoadIfNeeded = true,
    Duration loadTimeout = const Duration(seconds: 8),
  }) async {
    final result = await showPlacementDetailed(
      placementId: placementId,
      callbacks: callbacks,
      autoLoadIfNeeded: autoLoadIfNeeded,
      loadTimeout: loadTimeout,
    );
    return result.completed;
  }

  /// Shows a Unity Rewarded ad (`BP_Rewarded_Android`) with detailed outcome.
  Future<UnityAdShowResult> showRewardedAdDetailed({
    String placementId = UnityAdsConfig.rewardedPlacementId,
    UnityAdShowCallbacks? callbacks,
    bool autoLoadIfNeeded = true,
    Duration loadTimeout = const Duration(seconds: 8),
  }) {
    return showPlacementDetailed(
      placementId: placementId,
      callbacks: callbacks,
      autoLoadIfNeeded: autoLoadIfNeeded,
      loadTimeout: loadTimeout,
    );
  }

  /// Loads a Unity Interstitial ad (`BP_Interstitial_Android`).
  Future<bool> loadInterstitialAd({
    String placementId = UnityAdsConfig.interstitialPlacementId,
    UnityAdLoadCallbacks? callbacks,
    Duration timeout = const Duration(seconds: 20),
  }) {
    return loadPlacement(
      placementId: placementId,
      callbacks: callbacks,
      timeout: timeout,
    );
  }

  /// Shows a Unity Interstitial ad (`BP_Interstitial_Android`).
  /// Returns `true` whenever the interstitial successfully displayed and closed
  /// (whether completed or skipped after the skippable countdown).
  Future<bool> showInterstitialAd({
    String placementId = UnityAdsConfig.interstitialPlacementId,
    UnityAdShowCallbacks? callbacks,
    bool autoLoadIfNeeded = true,
    Duration loadTimeout = const Duration(seconds: 6),
  }) async {
    final result = await showPlacementDetailed(
      placementId: placementId,
      callbacks: callbacks,
      autoLoadIfNeeded: autoLoadIfNeeded,
      loadTimeout: loadTimeout,
    );
    return result.shown;
  }

  /// Shows a Unity Interstitial ad (`BP_Interstitial_Android`) with detailed outcome.
  Future<UnityAdShowResult> showInterstitialAdDetailed({
    String placementId = UnityAdsConfig.interstitialPlacementId,
    UnityAdShowCallbacks? callbacks,
    bool autoLoadIfNeeded = true,
    Duration loadTimeout = const Duration(seconds: 6),
  }) {
    return showPlacementDetailed(
      placementId: placementId,
      callbacks: callbacks,
      autoLoadIfNeeded: autoLoadIfNeeded,
      loadTimeout: loadTimeout,
    );
  }

  /// Generic placement loader with safe auto-initialization and error callbacks.
  Future<bool> loadPlacement({
    required String placementId,
    UnityAdLoadCallbacks? callbacks,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (!UnityAdsConfig.isSupportedPlatform) {
      callbacks?.onFailed?.call(
        placementId,
        'UNSUPPORTED_PLATFORM',
        'Unity Ads is only enabled on Android.',
      );
      return false;
    }

    if (isPlacementLoaded(placementId)) {
      callbacks?.onLoaded?.call(placementId);
      return true;
    }

    if (!_isInitialized) {
      final ok = await initialize(testMode: _testMode, autoPreload: false);
      if (!ok) {
        callbacks?.onFailed?.call(
          placementId,
          'NOT_INITIALIZED',
          'Unity Ads SDK is not initialized.',
        );
        return false;
      }
    }

    if (callbacks != null) {
      _loadCallbacks[placementId] = callbacks;
    }

    final existingCompleter = _loadCompleters[placementId];
    if (existingCompleter != null && !existingCompleter.isCompleted) {
      return existingCompleter.future.timeout(
        timeout,
        onTimeout: () => isPlacementLoaded(placementId),
      );
    }

    _retryTimers[placementId]?.cancel();
    _retryTimers.remove(placementId);

    final completer = Completer<bool>();
    _loadCompleters[placementId] = completer;
    _logDiag('load_start', placementId: placementId);

    try {
      await _channel.invokeMethod<void>('loadAd', <String, dynamic>{
        'placementId': placementId,
      });
    } catch (e) {
      _loadedPlacements[placementId] = false;
      _logDiag(
        'load_exception',
        placementId: placementId,
        errorCode: 'LOAD_EXCEPTION',
        message: e.toString(),
      );
      _loadCallbacks.remove(placementId)?.onFailed?.call(
            placementId,
            'LOAD_EXCEPTION',
            e.toString(),
          );
      _loadCompleters.remove(placementId);
      if (!completer.isCompleted) {
        completer.complete(false);
      }
      _scheduleRetryPreload(placementId);
      return false;
    }

    return completer.future.timeout(
      timeout,
      onTimeout: () {
        if (isPlacementLoaded(placementId)) return true;
        _logDiag(
          'load_timeout',
          placementId: placementId,
          errorCode: 'TIMEOUT',
          message:
              'Timed out after ${timeout.inSeconds}s waiting for Unity Ad placement $placementId.',
        );
        _loadCallbacks.remove(placementId)?.onFailed?.call(
              placementId,
              'TIMEOUT',
              'Timed out waiting for Unity Ad placement $placementId to load.',
            );
        // Keep background load completion listening if native finishes slightly late;
        // remove active completer only if it matches this call.
        if (identical(_loadCompleters[placementId], completer)) {
          _loadCompleters.remove(placementId);
        }
        return false;
      },
    );
  }

  /// Backwards-compatible full-screen placement presenter.
  Future<bool> showPlacement({
    required String placementId,
    UnityAdShowCallbacks? callbacks,
    bool autoLoadIfNeeded = true,
    Duration loadTimeout = const Duration(seconds: 8),
  }) async {
    final result = await showPlacementDetailed(
      placementId: placementId,
      callbacks: callbacks,
      autoLoadIfNeeded: autoLoadIfNeeded,
      loadTimeout: loadTimeout,
    );
    return result.completed;
  }

  /// Detailed full-screen placement presenter with non-blocking timeout guards
  /// and automatic background refill after close.
  Future<UnityAdShowResult> showPlacementDetailed({
    required String placementId,
    UnityAdShowCallbacks? callbacks,
    bool autoLoadIfNeeded = true,
    Duration loadTimeout = const Duration(seconds: 8),
  }) async {
    if (!UnityAdsConfig.isSupportedPlatform) {
      callbacks?.onFailed?.call(
        placementId,
        'UNSUPPORTED_PLATFORM',
        'Unity Ads is only enabled on Android.',
      );
      return UnityAdShowResult(
        placementId: placementId,
        shown: false,
        completed: false,
        skipped: false,
        errorCode: 'UNSUPPORTED_PLATFORM',
        message: 'Unity Ads is only enabled on Android.',
      );
    }

    if (!_isInitialized) {
      final ok = await initialize(testMode: _testMode, autoPreload: false);
      if (!ok) {
        callbacks?.onFailed?.call(
          placementId,
          'NOT_INITIALIZED',
          'Unity Ads SDK is not initialized.',
        );
        return UnityAdShowResult(
          placementId: placementId,
          shown: false,
          completed: false,
          skipped: false,
          errorCode: 'NOT_INITIALIZED',
          message: 'Unity Ads SDK is not initialized.',
        );
      }
    }

    if (!isPlacementLoaded(placementId)) {
      if (!autoLoadIfNeeded) {
        _logDiag(
          'show_skipped_not_ready',
          placementId: placementId,
          errorCode: 'NOT_READY',
        );
        callbacks?.onFailed?.call(
          placementId,
          'NOT_READY',
          'Unity Ad placement $placementId is not loaded.',
        );
        // Kick off background load for next trigger without blocking now.
        unawaited(loadPlacement(placementId: placementId));
        return UnityAdShowResult(
          placementId: placementId,
          shown: false,
          completed: false,
          skipped: false,
          errorCode: 'NOT_READY',
          message: 'Unity Ad placement $placementId is not loaded.',
        );
      }
      final loaded = await loadPlacement(
        placementId: placementId,
        timeout: loadTimeout,
      );
      if (!loaded) {
        callbacks?.onFailed?.call(
          placementId,
          'LOAD_FAILED',
          'Failed to load Unity Ad placement $placementId before showing.',
        );
        return UnityAdShowResult(
          placementId: placementId,
          shown: false,
          completed: false,
          skipped: false,
          errorCode: 'LOAD_FAILED',
          message:
              'Failed to load Unity Ad placement $placementId before showing.',
        );
      }
    }

    if (callbacks != null) {
      _showCallbacks[placementId] = callbacks;
    }

    final completer = Completer<UnityAdShowResult>();
    _showCompleters[placementId] = completer;
    _shownInProgress[placementId] = false;
    _logDiag('show_request', placementId: placementId);

    try {
      await _channel.invokeMethod<void>('showAd', <String, dynamic>{
        'placementId': placementId,
      });
    } catch (e) {
      _loadedPlacements[placementId] = false;
      _shownInProgress.remove(placementId);
      _logDiag(
        'show_exception',
        placementId: placementId,
        errorCode: 'SHOW_EXCEPTION',
        message: e.toString(),
      );
      _showCallbacks.remove(placementId)?.onFailed?.call(
            placementId,
            'SHOW_EXCEPTION',
            e.toString(),
          );
      _showCompleters.remove(placementId);
      final failResult = UnityAdShowResult(
        placementId: placementId,
        shown: false,
        completed: false,
        skipped: false,
        errorCode: 'SHOW_EXCEPTION',
        message: e.toString(),
      );
      if (!completer.isCompleted) {
        completer.complete(failResult);
      }
      _scheduleRefillAfterShow(placementId);
      return failResult;
    }

    return completer.future.timeout(
      const Duration(seconds: 120),
      onTimeout: () {
        final wasShown = _shownInProgress.remove(placementId) == true;
        _loadedPlacements[placementId] = false;
        _showCallbacks.remove(placementId)?.onClosed?.call(placementId);
        if (identical(_showCompleters[placementId], completer)) {
          _showCompleters.remove(placementId);
        }
        _logDiag(
          'show_timeout',
          placementId: placementId,
          errorCode: 'SHOW_TIMEOUT',
          extra: 'wasShown=$wasShown',
        );
        _scheduleRefillAfterShow(placementId);
        return UnityAdShowResult(
          placementId: placementId,
          shown: wasShown,
          completed: false,
          skipped: wasShown,
          errorCode: 'SHOW_TIMEOUT',
          message: 'Unity Ad show timed out waiting for completion callback.',
        );
      },
    );
  }

  void _scheduleRefillAfterShow(String placementId) {
    if (!UnityAdsConfig.isSupportedPlatform || !_isInitialized) return;
    _retryAttempts[placementId] = 0;
    _retryTimers[placementId]?.cancel();
    _retryTimers[placementId] = Timer(const Duration(milliseconds: 1500), () {
      if (!isPlacementLoaded(placementId) &&
          _loadCompleters[placementId] == null) {
        unawaited(loadPlacement(placementId: placementId));
      }
    });
  }

  void _scheduleRetryPreload(String placementId) {
    if (!UnityAdsConfig.isSupportedPlatform || !_isInitialized) return;
    if (isPlacementLoaded(placementId)) return;
    final attempt = _retryAttempts[placementId] ?? 0;
    if (attempt >= _retryDelaysSeconds.length) return;
    final delaySec = _retryDelaysSeconds[attempt];
    _retryAttempts[placementId] = attempt + 1;
    _retryTimers[placementId]?.cancel();
    _retryTimers[placementId] = Timer(Duration(seconds: delaySec), () {
      if (!isPlacementLoaded(placementId) &&
          _loadCompleters[placementId] == null) {
        unawaited(loadPlacement(placementId: placementId));
      }
    });
  }

  void _scheduleBannerPreloadRetry(String placementId) {
    if (!UnityAdsConfig.isSupportedPlatform || !_isInitialized) return;
    if (hasPreloadedBanner(placementId)) return;
    final key = 'banner:$placementId';
    final attempt = _retryAttempts[key] ?? 0;
    if (attempt >= _retryDelaysSeconds.length) return;
    int delaySec = _retryDelaysSeconds[attempt];
    final noFillUntil = _bannerNoFillUntil[placementId];
    if (noFillUntil != null) {
      final remainingSec =
          noFillUntil.difference(DateTime.now()).inSeconds + 1;
      if (remainingSec > delaySec) {
        delaySec = remainingSec;
      }
    }
    _retryAttempts[key] = attempt + 1;
    _retryTimers[key]?.cancel();
    _retryTimers[key] = Timer(Duration(seconds: delaySec), () {
      if (!hasPreloadedBanner(placementId)) {
        unawaited(preloadBanner(placementId: placementId));
      }
    });
  }

  /// Registers banner lifecycle callbacks for an active native BannerView ID
  /// and immediately replays any early native event that arrived before Dart
  /// finished wiring `onPlatformViewCreated`.
  void registerBannerCallbacks(int viewId, UnityBannerAdCallbacks callbacks) {
    _bannerCallbacks[viewId] = callbacks;
    final pending = _pendingBannerEvents.remove(viewId);
    if (pending != null) {
      if (pending.method == 'onBannerLoaded') {
        callbacks.onLoaded?.call(pending.placementId);
      } else if (pending.method == 'onBannerFailed') {
        callbacks.onFailed?.call(
          pending.placementId,
          pending.errorCode,
          pending.message,
        );
      }
    }
  }

  /// Explicitly tells Android `UnityAdsManager` that Dart has registered its
  /// banner callbacks for [viewId] and is ready to attach/load the BannerView.
  Future<void> attachBannerView(int viewId) async {
    if (!UnityAdsConfig.isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('attachBannerView', <String, dynamic>{
        'viewId': viewId,
      });
    } catch (e) {
      debugPrint('[UnityAdsService] attachBannerView warning: $e');
    }
  }

  /// Unregisters banner callbacks and requests native BannerView disposal.
  Future<void> disposeBanner(
    int viewId, {
    String placementId = UnityAdsConfig.bannerPlacementId,
  }) async {
    final cb = _bannerCallbacks.remove(viewId);
    _pendingBannerEvents.remove(viewId);
    if (UnityAdsConfig.isSupportedPlatform) {
      try {
        await _channel.invokeMethod<void>('disposeBanner', <String, dynamic>{
          'viewId': viewId,
        });
      } catch (e) {
        debugPrint('[UnityAdsService] disposeBanner warning: $e');
      }
    }
    cb?.onDisposed?.call(placementId);
  }

  /// Clears cached load/show state and listeners for a specific placement.
  void disposePlacement(String placementId) {
    _retryTimers.remove(placementId)?.cancel();
    _retryAttempts.remove(placementId);
    _loadedPlacements.remove(placementId);
    _shownInProgress.remove(placementId);
    _loadCallbacks.remove(placementId);
    _showCallbacks.remove(placementId);
    final loadC = _loadCompleters.remove(placementId);
    if (loadC != null && !loadC.isCompleted) {
      loadC.complete(false);
    }
    final showC = _showCompleters.remove(placementId);
    if (showC != null && !showC.isCompleted) {
      showC.complete(
        UnityAdShowResult(
          placementId: placementId,
          shown: false,
          completed: false,
          skipped: false,
          errorCode: 'DISPOSED',
          message: 'Placement disposed before completion.',
        ),
      );
    }
  }

  void disposeRewardedAd() =>
      disposePlacement(UnityAdsConfig.rewardedPlacementId);

  void disposeInterstitialAd() =>
      disposePlacement(UnityAdsConfig.interstitialPlacementId);

  /// Disposes all tracked placement callbacks and active native banner views.
  Future<void> disposeAll() async {
    for (final timer in _retryTimers.values) {
      timer?.cancel();
    }
    _retryTimers.clear();
    final bannerIds = _bannerCallbacks.keys.toList(growable: false);
    for (final id in bannerIds) {
      await disposeBanner(id);
    }
    final placements = <String>{
      ..._loadedPlacements.keys,
      ..._loadCallbacks.keys,
      ..._showCallbacks.keys,
      ..._loadCompleters.keys,
      ..._showCompleters.keys,
    };
    for (final placement in placements) {
      disposePlacement(placement);
    }
  }

  Future<dynamic> _handleNativeCallback(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, dynamic>.from(call.arguments as Map)
        : const <String, dynamic>{};
    final placementId = (args['placementId'] ?? '').toString();
    final errorCode = (args['errorCode'] ?? 'UNKNOWN').toString();
    final message = (args['message'] ?? '').toString();

    switch (call.method) {
      case 'onAdLoaded':
        _loadedPlacements[placementId] = true;
        _retryAttempts[placementId] = 0;
        _retryTimers.remove(placementId)?.cancel();
        _logDiag('load_success', placementId: placementId);
        _loadCallbacks.remove(placementId)?.onLoaded?.call(placementId);
        final c = _loadCompleters.remove(placementId);
        if (c != null && !c.isCompleted) c.complete(true);
        _bumpReadiness();
        break;

      case 'onAdLoadFailed':
        _loadedPlacements[placementId] = false;
        _logDiag(
          'load_failed',
          placementId: placementId,
          errorCode: errorCode,
          message: message,
        );
        _loadCallbacks
            .remove(placementId)
            ?.onFailed
            ?.call(placementId, errorCode, message);
        final c = _loadCompleters.remove(placementId);
        if (c != null && !c.isCompleted) c.complete(false);
        _scheduleRetryPreload(placementId);
        break;

      case 'onAdShowStart':
        _loadedPlacements[placementId] = false;
        _shownInProgress[placementId] = true;
        _logDiag('show_start', placementId: placementId);
        _showCallbacks[placementId]?.onShown?.call(placementId);
        break;

      case 'onAdShowClick':
        _logDiag('show_click', placementId: placementId);
        _showCallbacks[placementId]?.onClicked?.call(placementId);
        break;

      case 'onAdShowComplete':
        final state = (args['state'] ?? '').toString().toUpperCase();
        final completed = state == 'COMPLETED';
        final skipped = !completed;
        _shownInProgress.remove(placementId);
        _loadedPlacements[placementId] = false;
        _logDiag(
          'show_complete',
          placementId: placementId,
          extra: 'state=$state',
        );
        final cb = _showCallbacks.remove(placementId);
        if (completed) {
          cb?.onCompleted?.call(placementId);
        } else {
          cb?.onSkipped?.call(placementId);
        }
        cb?.onClosed?.call(placementId);
        final c = _showCompleters.remove(placementId);
        if (c != null && !c.isCompleted) {
          c.complete(
            UnityAdShowResult(
              placementId: placementId,
              shown: true,
              completed: completed,
              skipped: skipped,
            ),
          );
        }
        _scheduleRefillAfterShow(placementId);
        break;

      case 'onAdShowFailure':
        _loadedPlacements[placementId] = false;
        _shownInProgress.remove(placementId);
        _logDiag(
          'show_failed',
          placementId: placementId,
          errorCode: errorCode,
          message: message,
        );
        final cb = _showCallbacks.remove(placementId);
        cb?.onFailed?.call(placementId, errorCode, message);
        cb?.onClosed?.call(placementId);
        final c = _showCompleters.remove(placementId);
        if (c != null && !c.isCompleted) {
          c.complete(
            UnityAdShowResult(
              placementId: placementId,
              shown: false,
              completed: false,
              skipped: false,
              errorCode: errorCode,
              message: message,
            ),
          );
        }
        _scheduleRefillAfterShow(placementId);
        break;

      case 'onBannerPreloaded':
        final cachedCount = (args['cachedCount'] as num?)?.toInt() ?? 1;
        _preloadedBannerCounts[placementId] = cachedCount;
        _bannerNoFillUntil.remove(placementId);
        _retryAttempts.remove('banner:$placementId');
        _retryTimers.remove('banner:$placementId')?.cancel();
        _logDiag(
          'banner_preloaded',
          placementId: placementId,
          extra: 'cachedCount=$cachedCount',
        );
        _bumpReadiness();
        break;

      case 'onBannerCacheCountChanged':
        final cachedCount = (args['cachedCount'] as num?)?.toInt() ?? 0;
        _preloadedBannerCounts[placementId] = cachedCount;
        break;

      case 'onBannerPreloadFailed':
        final cachedCount = (args['cachedCount'] as num?)?.toInt() ?? 0;
        _preloadedBannerCounts[placementId] = cachedCount;
        _recordBannerNoFillIfApplicable(placementId, errorCode, message);
        _logDiag(
          'banner_preload_failed',
          placementId: placementId,
          errorCode: errorCode,
          message: message,
        );
        _scheduleBannerPreloadRetry(placementId);
        break;

      case 'onBannerLoaded':
        final viewId = (args['viewId'] as num?)?.toInt();
        final fromCache = args['fromCache'] == true;
        _bannerNoFillUntil.remove(placementId);
        _logDiag(
          'banner_show',
          placementId: placementId,
          extra: 'viewId=$viewId fromCache=$fromCache',
        );
        if (viewId != null) {
          final cb = _bannerCallbacks[viewId];
          if (cb != null) {
            cb.onLoaded?.call(placementId);
          } else {
            _pendingBannerEvents[viewId] = (
              method: 'onBannerLoaded',
              placementId: placementId,
              errorCode: '',
              message: '',
            );
          }
        }
        break;

      case 'onBannerFailed':
        final viewId = (args['viewId'] as num?)?.toInt();
        _recordBannerNoFillIfApplicable(placementId, errorCode, message);
        _logDiag(
          'banner_failed',
          placementId: placementId,
          errorCode: errorCode,
          message: message,
          extra: 'viewId=$viewId',
        );
        if (viewId != null) {
          final cb = _bannerCallbacks[viewId];
          if (cb != null) {
            cb.onFailed?.call(placementId, errorCode, message);
          } else {
            _pendingBannerEvents[viewId] = (
              method: 'onBannerFailed',
              placementId: placementId,
              errorCode: errorCode,
              message: message,
            );
          }
        }
        break;

      case 'onBannerClicked':
        final viewId = (args['viewId'] as num?)?.toInt();
        _logDiag(
          'banner_clicked',
          placementId: placementId,
          extra: 'viewId=$viewId',
        );
        if (viewId != null) {
          _bannerCallbacks[viewId]?.onClicked?.call(placementId);
        }
        break;

      case 'onBannerLeftApplication':
        final viewId = (args['viewId'] as num?)?.toInt();
        if (viewId != null) {
          _bannerCallbacks[viewId]?.onLeftApplication?.call(placementId);
        }
        break;
    }
  }
}
