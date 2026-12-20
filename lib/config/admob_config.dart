import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

/// Central production configuration for all Google AdMob Ad Unit IDs in Gamers ID.
class AdMobConfig {
  AdMobConfig._();

  /// Production mode flag (always false for release builds; no test IDs bundled).
  static const bool useTestAds = false;

  /// Production AdMob App ID (matches `com.google.android.gms.ads.APPLICATION_ID`
  /// in `android/app/src/main/AndroidManifest.xml`).
  static const String appId = 'ca-app-pub-8064482911105039~4142561921';

  // ── Production Google AdMob Ad Unit IDs (Gamers ID) ─────────────────────────
  static const String _prodBannerId =
      'ca-app-pub-8064482911105039/9986293210';
  static const String _prodRewardedId =
      'ca-app-pub-8064482911105039/1958128159'; // Rewarded Video (25 Coins)
  static const String _prodNativeId =
      'ca-app-pub-8064482911105039/8368958816'; // Native Advanced
  // No production Interstitial Ad Unit ID configured.
  static const String _prodInterstitialId = '';

  /// Returns true only on mobile platforms supported by `google_mobile_ads`.
  static bool get isSupportedPlatform {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  /// Primary Banner Ad Unit ID for main screens.
  static String get bannerAdUnitId => _prodBannerId;

  /// Fallback Banner Ad Unit ID (uses production Banner Ad Unit ID).
  static String get fallbackBannerAdUnitId => _prodBannerId;

  /// Native Advanced Ad Unit ID for social feed cards.
  static String get nativeAdUnitId => _prodNativeId;

  /// Rewarded Video Ad Unit ID (25 Coins + post Win Proof upload).
  static String get rewardedAdUnitId => _prodRewardedId;

  /// Interstitial Ad Unit ID (empty when no interstitial unit is configured).
  static String get interstitialAdUnitId => _prodInterstitialId;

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
      if (kReleaseMode) {
        // Guarantee no test device IDs are configured in release builds.
        try {
          await MobileAds.instance.updateRequestConfiguration(
            RequestConfiguration(testDeviceIds: const <String>[]),
          );
        } catch (e) {
          debugPrint('[AdMobConfig] updateRequestConfiguration skipped: $e');
        }
      }
      await MobileAds.instance
          .initialize()
          .timeout(const Duration(seconds: 15));
      _isInitialized = true;
      debugPrint('[AdMobConfig] MobileAds initialized (production)');
      return true;
    } on TimeoutException {
      // GMA core SDK can still serve AdMob ads even if an optional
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
