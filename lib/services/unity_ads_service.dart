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

/// Singleton service managing Unity Ads SDK initialization, loading, showing,
/// error handling, and disposal on Android via a dedicated native MethodChannel.
class UnityAdsService {
  UnityAdsService._internal() {
    _channel.setMethodCallHandler(_handleNativeCallback);
  }

  static final UnityAdsService instance = UnityAdsService._internal();
  factory UnityAdsService() => instance;

  final MethodChannel _channel =
      const MethodChannel(UnityAdsConfig.methodChannelName);

  bool _isInitialized = false;
  bool _testMode = UnityAdsConfig.defaultTestMode;
  Future<bool>? _initFuture;

  final Map<String, bool> _loadedPlacements = <String, bool>{};
  final Map<String, UnityAdLoadCallbacks> _loadCallbacks =
      <String, UnityAdLoadCallbacks>{};
  final Map<String, UnityAdShowCallbacks> _showCallbacks =
      <String, UnityAdShowCallbacks>{};
  final Map<String, Completer<bool>> _loadCompleters =
      <String, Completer<bool>>{};
  final Map<String, Completer<bool>> _showCompleters =
      <String, Completer<bool>>{};
  final Map<int, UnityBannerAdCallbacks> _bannerCallbacks =
      <int, UnityBannerAdCallbacks>{};

  bool get isInitialized => _isInitialized;
  bool get isTestMode => _testMode;

  bool isPlacementLoaded(String placementId) =>
      _loadedPlacements[placementId] == true;

  bool get isRewardedLoaded =>
      isPlacementLoaded(UnityAdsConfig.rewardedPlacementId);

  bool get isInterstitialLoaded =>
      isPlacementLoaded(UnityAdsConfig.interstitialPlacementId);

  /// Safely initializes the Unity Ads Android SDK once with the configured
  /// Game ID (`800535993`) and development test-mode toggle.
  Future<bool> initialize({
    bool? testMode,
    VoidCallback? onComplete,
    void Function(String errorCode, String message)? onFailed,
  }) async {
    if (!UnityAdsConfig.isSupportedPlatform) {
      return false;
    }

    final bool resolvedTestMode = testMode ?? UnityAdsConfig.defaultTestMode;
    if (_isInitialized) {
      onComplete?.call();
      return true;
    }

    if (_initFuture != null) {
      final ok = await _initFuture!;
      if (ok) {
        onComplete?.call();
      } else {
        onFailed?.call('INIT_FAILED', 'Unity Ads initialization did not succeed');
      }
      return ok;
    }

    _testMode = resolvedTestMode;
    final completer = Completer<bool>();
    _initFuture = completer.future;

    try {
      final result = await _channel
          .invokeMapMethod<String, dynamic>('initialize', <String, dynamic>{
        'gameId': UnityAdsConfig.androidGameId,
        'testMode': _testMode,
      });

      final bool success = result?['success'] == true;
      _isInitialized = success;
      if (success) {
        onComplete?.call();
      } else {
        final code = (result?['errorCode'] ?? 'INIT_FAILED').toString();
        final message =
            (result?['message'] ?? 'Unity Ads initialization failed').toString();
        debugPrint('[UnityAdsService] Init failed ($code): $message');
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
      debugPrint('[UnityAdsService] Init exception: $e');
      onFailed?.call('EXCEPTION', e.toString());
      if (!completer.isCompleted) {
        completer.complete(false);
      }
      _initFuture = null;
      return false;
    }
  }

  /// Loads a Unity Rewarded ad (`BP_Rewarded_Android`).
  Future<bool> loadRewardedAd({
    String placementId = UnityAdsConfig.rewardedPlacementId,
    UnityAdLoadCallbacks? callbacks,
  }) {
    return loadPlacement(placementId: placementId, callbacks: callbacks);
  }

  /// Shows a Unity Rewarded ad (`BP_Rewarded_Android`).
  /// Returns `true` when the user completes the rewarded video.
  Future<bool> showRewardedAd({
    String placementId = UnityAdsConfig.rewardedPlacementId,
    UnityAdShowCallbacks? callbacks,
    bool autoLoadIfNeeded = true,
  }) {
    return showPlacement(
      placementId: placementId,
      callbacks: callbacks,
      autoLoadIfNeeded: autoLoadIfNeeded,
    );
  }

  /// Loads a Unity Interstitial ad (`BP_Interstitial_Android`).
  Future<bool> loadInterstitialAd({
    String placementId = UnityAdsConfig.interstitialPlacementId,
    UnityAdLoadCallbacks? callbacks,
  }) {
    return loadPlacement(placementId: placementId, callbacks: callbacks);
  }

  /// Shows a Unity Interstitial ad (`BP_Interstitial_Android`).
  Future<bool> showInterstitialAd({
    String placementId = UnityAdsConfig.interstitialPlacementId,
    UnityAdShowCallbacks? callbacks,
    bool autoLoadIfNeeded = true,
  }) {
    return showPlacement(
      placementId: placementId,
      callbacks: callbacks,
      autoLoadIfNeeded: autoLoadIfNeeded,
    );
  }

  /// Generic placement loader with safe auto-initialization and error callbacks.
  Future<bool> loadPlacement({
    required String placementId,
    UnityAdLoadCallbacks? callbacks,
  }) async {
    if (!UnityAdsConfig.isSupportedPlatform) {
      callbacks?.onFailed?.call(
        placementId,
        'UNSUPPORTED_PLATFORM',
        'Unity Ads is only enabled on Android.',
      );
      return false;
    }

    if (!_isInitialized) {
      final ok = await initialize(testMode: _testMode);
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
      return existingCompleter.future;
    }

    final completer = Completer<bool>();
    _loadCompleters[placementId] = completer;

    try {
      await _channel.invokeMethod<void>('loadAd', <String, dynamic>{
        'placementId': placementId,
      });
    } catch (e) {
      _loadedPlacements[placementId] = false;
      _loadCallbacks.remove(placementId)?.onFailed?.call(
            placementId,
            'LOAD_EXCEPTION',
            e.toString(),
          );
      _loadCompleters.remove(placementId);
      if (!completer.isCompleted) {
        completer.complete(false);
      }
      return false;
    }

    return completer.future.timeout(
      const Duration(seconds: 25),
      onTimeout: () {
        _loadedPlacements[placementId] = false;
        _loadCallbacks.remove(placementId)?.onFailed?.call(
              placementId,
              'TIMEOUT',
              'Timed out waiting for Unity Ad placement $placementId to load.',
            );
        _loadCompleters.remove(placementId);
        return false;
      },
    );
  }

  /// Generic full-screen placement presenter with load/show/error/close callbacks.
  Future<bool> showPlacement({
    required String placementId,
    UnityAdShowCallbacks? callbacks,
    bool autoLoadIfNeeded = true,
  }) async {
    if (!UnityAdsConfig.isSupportedPlatform) {
      callbacks?.onFailed?.call(
        placementId,
        'UNSUPPORTED_PLATFORM',
        'Unity Ads is only enabled on Android.',
      );
      return false;
    }

    if (!_isInitialized) {
      final ok = await initialize(testMode: _testMode);
      if (!ok) {
        callbacks?.onFailed?.call(
          placementId,
          'NOT_INITIALIZED',
          'Unity Ads SDK is not initialized.',
        );
        return false;
      }
    }

    if (!isPlacementLoaded(placementId)) {
      if (!autoLoadIfNeeded) {
        callbacks?.onFailed?.call(
          placementId,
          'NOT_READY',
          'Unity Ad placement $placementId is not loaded.',
        );
        return false;
      }
      final loaded = await loadPlacement(placementId: placementId);
      if (!loaded) {
        callbacks?.onFailed?.call(
          placementId,
          'LOAD_FAILED',
          'Failed to load Unity Ad placement $placementId before showing.',
        );
        return false;
      }
    }

    if (callbacks != null) {
      _showCallbacks[placementId] = callbacks;
    }

    final completer = Completer<bool>();
    _showCompleters[placementId] = completer;

    try {
      await _channel.invokeMethod<void>('showAd', <String, dynamic>{
        'placementId': placementId,
      });
    } catch (e) {
      _loadedPlacements[placementId] = false;
      _showCallbacks.remove(placementId)?.onFailed?.call(
            placementId,
            'SHOW_EXCEPTION',
            e.toString(),
          );
      _showCompleters.remove(placementId);
      if (!completer.isCompleted) {
        completer.complete(false);
      }
      return false;
    }

    return completer.future;
  }

  /// Registers banner lifecycle callbacks for an active native BannerView ID.
  void registerBannerCallbacks(int viewId, UnityBannerAdCallbacks callbacks) {
    _bannerCallbacks[viewId] = callbacks;
  }

  /// Unregisters banner callbacks and requests native BannerView disposal.
  Future<void> disposeBanner(
    int viewId, {
    String placementId = UnityAdsConfig.bannerPlacementId,
  }) async {
    final cb = _bannerCallbacks.remove(viewId);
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
    _loadedPlacements.remove(placementId);
    _loadCallbacks.remove(placementId);
    _showCallbacks.remove(placementId);
    final loadC = _loadCompleters.remove(placementId);
    if (loadC != null && !loadC.isCompleted) {
      loadC.complete(false);
    }
    final showC = _showCompleters.remove(placementId);
    if (showC != null && !showC.isCompleted) {
      showC.complete(false);
    }
  }

  void disposeRewardedAd() =>
      disposePlacement(UnityAdsConfig.rewardedPlacementId);

  void disposeInterstitialAd() =>
      disposePlacement(UnityAdsConfig.interstitialPlacementId);

  /// Disposes all tracked placement callbacks and active native banner views.
  Future<void> disposeAll() async {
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
        _loadCallbacks.remove(placementId)?.onLoaded?.call(placementId);
        final c = _loadCompleters.remove(placementId);
        if (c != null && !c.isCompleted) c.complete(true);
        break;

      case 'onAdLoadFailed':
        _loadedPlacements[placementId] = false;
        debugPrint(
          '[UnityAdsService] Load failed for $placementId ($errorCode): $message',
        );
        _loadCallbacks
            .remove(placementId)
            ?.onFailed
            ?.call(placementId, errorCode, message);
        final c = _loadCompleters.remove(placementId);
        if (c != null && !c.isCompleted) c.complete(false);
        break;

      case 'onAdShowStart':
        _loadedPlacements[placementId] = false;
        _showCallbacks[placementId]?.onShown?.call(placementId);
        break;

      case 'onAdShowClick':
        _showCallbacks[placementId]?.onClicked?.call(placementId);
        break;

      case 'onAdShowComplete':
        final state = (args['state'] ?? '').toString().toUpperCase();
        final completed = state == 'COMPLETED';
        final cb = _showCallbacks.remove(placementId);
        if (completed) {
          cb?.onCompleted?.call(placementId);
        } else {
          cb?.onSkipped?.call(placementId);
        }
        cb?.onClosed?.call(placementId);
        final c = _showCompleters.remove(placementId);
        if (c != null && !c.isCompleted) c.complete(completed);
        break;

      case 'onAdShowFailure':
        _loadedPlacements[placementId] = false;
        debugPrint(
          '[UnityAdsService] Show failed for $placementId ($errorCode): $message',
        );
        final cb = _showCallbacks.remove(placementId);
        cb?.onFailed?.call(placementId, errorCode, message);
        cb?.onClosed?.call(placementId);
        final c = _showCompleters.remove(placementId);
        if (c != null && !c.isCompleted) c.complete(false);
        break;

      case 'onBannerLoaded':
        final viewId = (args['viewId'] as num?)?.toInt();
        if (viewId != null) {
          _bannerCallbacks[viewId]?.onLoaded?.call(placementId);
        }
        break;

      case 'onBannerFailed':
        final viewId = (args['viewId'] as num?)?.toInt();
        debugPrint(
          '[UnityAdsService] Banner failed for $placementId ($errorCode): $message',
        );
        if (viewId != null) {
          _bannerCallbacks[viewId]
              ?.onFailed
              ?.call(placementId, errorCode, message);
        }
        break;

      case 'onBannerClicked':
        final viewId = (args['viewId'] as num?)?.toInt();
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
