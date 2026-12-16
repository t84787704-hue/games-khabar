import 'package:flutter/foundation.dart';

/// Centralized Unity Ads configuration for Android ("Gamers ID" / games-khabar).
///
/// All Unity Ads identifiers and development test-mode settings live here so
/// they can be maintained from a single source of truth without touching
/// individual screens or existing AdMob placements.
class UnityAdsConfig {
  UnityAdsConfig._();

  /// Unity Ads Android Game ID for Gamers ID.
  static const String androidGameId = '800535993';

  /// Unity Ads Placement IDs (Android).
  static const String rewardedPlacementId = 'BP_Rewarded_Android';
  static const String interstitialPlacementId = 'BP_Interstitial_Android';
  static const String bannerPlacementId = 'BP_Banner_Android';

  /// MethodChannel and Android PlatformView identifiers used to bridge
  /// Flutter and the native Unity Ads Android SDK (`com.unity3d.ads:unity-ads`).
  static const String methodChannelName =
      'com.gameskhabar.games_khabar/unity_ads';
  static const String bannerViewType =
      'com.gameskhabar.games_khabar/unity_banner_view';

  /// Standard banner dimensions (dp).
  static const int bannerWidth = 320;
  static const int bannerHeight = 50;

  /// Test-mode toggle for development builds.
  ///
  /// Defaults to `true` in debug/profile (`!kReleaseMode`) and `false` in
  /// release builds. Can also be overridden at build time via
  /// `--dart-define=UNITY_ADS_TEST_MODE=true|false` or at runtime via
  /// [UnityAdsService.initialize].
  static const bool _hasExplicitTestModeOverride =
      bool.hasEnvironment('UNITY_ADS_TEST_MODE');
  static const bool _explicitTestModeOverride =
      bool.fromEnvironment('UNITY_ADS_TEST_MODE', defaultValue: false);

  static bool get defaultTestMode => _hasExplicitTestModeOverride
      ? _explicitTestModeOverride
      : !kReleaseMode;

  /// Unity Ads integration in this app targets Android.
  static bool get isSupportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
}
