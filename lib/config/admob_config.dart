import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

/// Central configuration for all Google AdMob Ad Unit IDs in Gamers ID.
///
/// Currently configured with official Google AdMob Test/Dummy Ad Unit IDs
/// (`useTestAds = true`) for safe development and QA testing.
///
/// To switch to production ads later:
/// 1. Replace the `_prod*` unit IDs below with your real AdMob Ad Unit IDs.
/// 2. Replace `com.google.android.gms.ads.APPLICATION_ID` in
///    `android/app/src/main/AndroidManifest.xml` with your real AdMob App ID.
/// 3. Set `useTestAds = false`.
class AdMobConfig {
  AdMobConfig._();

  /// Toggle between official Google AdMob Test Ad Unit IDs and production IDs.
  static const bool useTestAds = true;

  // ── Official Google AdMob Test Ad Unit IDs (Android) ────────────────────────
  /// Universal Android Test Banner ID (works cleanly with both Anchored Adaptive
  /// Banners and standard 320x50 Banners across all Android SDK versions).
  static const String _testAndroidBannerId =
      'ca-app-pub-3940256099942544/6300978111';
  static const String _testAndroidAdaptiveBannerFallbackId =
      'ca-app-pub-3940256099942544/9214589741';
  static const String _testAndroidNativeId =
      'ca-app-pub-3940256099942544/2247696110'; // Native Advanced
  static const String _testAndroidRewardedId =
      'ca-app-pub-3940256099942544/5224354917'; // Rewarded Video
  static const String _testAndroidInterstitialId =
      'ca-app-pub-3940256099942544/1033173712'; // Interstitial

  // ── Official Google AdMob Test Ad Unit IDs (iOS) ────────────────────────────
  static const String _testIosBannerId =
      'ca-app-pub-3940256099942544/2934735716';
  static const String _testIosAdaptiveBannerFallbackId =
      'ca-app-pub-3940256099942544/2435281174';
  static const String _testIosNativeId =
      'ca-app-pub-3940256099942544/3986624511'; // Native Advanced
  static const String _testIosRewardedId =
      'ca-app-pub-3940256099942544/1712485313'; // Rewarded Video
  static const String _testIosInterstitialId =
      'ca-app-pub-3940256099942544/4411468910'; // Interstitial

  // ── Production Ad Unit ID Placeholders (Replace before release) ─────────────
  static const String _prodAndroidBannerId = _testAndroidBannerId;
  static const String _prodAndroidNativeId = _testAndroidNativeId;
  static const String _prodAndroidRewardedId = _testAndroidRewardedId;
  static const String _prodAndroidInterstitialId = _testAndroidInterstitialId;

  static const String _prodIosBannerId = _testIosBannerId;
  static const String _prodIosNativeId = _testIosNativeId;
  static const String _prodIosRewardedId = _testIosRewardedId;
  static const String _prodIosInterstitialId = _testIosInterstitialId;

  /// Returns true only on mobile platforms supported by `google_mobile_ads`.
  static bool get isSupportedPlatform {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  static bool get _isIos =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// Primary Banner Ad Unit ID for main screens.
  static String get bannerAdUnitId {
    if (_isIos) {
      return useTestAds ? _testIosBannerId : _prodIosBannerId;
    }
    return useTestAds ? _testAndroidBannerId : _prodAndroidBannerId;
  }

  /// Secondary test Banner Ad Unit ID used as fallback during test-mode retries.
  static String get fallbackBannerAdUnitId {
    if (!useTestAds) return bannerAdUnitId;
    return _isIos
        ? _testIosAdaptiveBannerFallbackId
        : _testAndroidAdaptiveBannerFallbackId;
  }

  /// Native Advanced Ad Unit ID for social feed cards.
  static String get nativeAdUnitId {
    if (_isIos) {
      return useTestAds ? _testIosNativeId : _prodIosNativeId;
    }
    return useTestAds ? _testAndroidNativeId : _prodAndroidNativeId;
  }

  /// Rewarded Video Ad Unit ID (Sponsored Ad + post Win Proof upload).
  static String get rewardedAdUnitId {
    if (_isIos) {
      return useTestAds ? _testIosRewardedId : _prodIosRewardedId;
    }
    return useTestAds ? _testAndroidRewardedId : _prodAndroidRewardedId;
  }

  /// Interstitial Ad Unit ID.
  static String get interstitialAdUnitId {
    if (_isIos) {
      return useTestAds ? _testIosInterstitialId : _prodIosInterstitialId;
    }
    return useTestAds ? _testAndroidInterstitialId : _prodAndroidInterstitialId;
  }

  static Future<bool>? _initFuture;
  static bool _isInitialized = false;

  /// Ensures `MobileAds.instance.initialize()` runs once and can be safely
  /// awaited by Banner, Native, and Rewarded Video ad loaders without ever
  /// hanging indefinitely on slow mediation adapters.
  static Future<bool> ensureInitialized() {
    if (!isSupportedPlatform) return Future<bool>.value(false);
    if (_isInitialized) return Future<bool>.value(true);
    return _initFuture ??= _runInit();
  }

  static Future<bool> _runInit() async {
    try {
      await MobileAds.instance
          .initialize()
          .timeout(const Duration(seconds: 15));
      _isInitialized = true;
      debugPrint('[AdMobConfig] MobileAds initialized (useTestAds=$useTestAds)');
      return true;
    } on TimeoutException {
      // GMA core SDK can still serve test/AdMob ads even if an optional
      // adapter takes longer to report initialization status on slow networks.
      _isInitialized = true;
      debugPrint(
        '[AdMobConfig] MobileAds initialize timed out after 15s; proceeding with ad requests.',
      );
      return true;
    } catch (e) {
      debugPrint('[AdMobConfig] MobileAds initialize error: $e');
      _initFuture = null;
      return false;
    }
  }
}
