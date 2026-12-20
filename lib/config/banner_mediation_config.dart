import 'admob_config.dart';
import 'unity_ads_config.dart';

/// Standard network keys for the multi-network banner mediation waterfall.
///
/// Up to 4 banner ad networks are supported out of the box:
/// - [admob]: Google AdMob (active)
/// - [unity]: Unity Ads Android (`800535993` / `BP_Banner_Android`, active)
/// - [network3]: Reserved placeholder slot for a 3rd ad network
/// - [network4]: Reserved placeholder slot for a 4th ad network
class BannerNetworkKeys {
  BannerNetworkKeys._();

  static const String admob = 'admob';
  static const String unity = 'unity';
  static const String network3 = 'network_3';
  static const String network4 = 'network_4';
}

/// Configuration entry for a single banner ad network in the eCPM waterfall.
class BannerNetworkEntry {
  /// Unique network key (see [BannerNetworkKeys]).
  final String networkKey;

  /// Human-readable label for diagnostics/logging.
  final String displayName;

  /// Master enable/disable toggle for this network.
  final bool enabled;

  /// Expected eCPM weight (higher value = tried earlier in the waterfall).
  final double expectedEcpm;

  /// Network App ID or Game ID (e.g., Unity Game ID `800535993`).
  final String appOrGameId;

  /// Primary Banner Ad Unit ID or Placement ID.
  final String placementId;

  /// Optional secondary/fallback placement or ad unit ID for the same network.
  final String? fallbackPlacementId;

  /// Target banner width in dp.
  final int bannerWidth;

  /// Target banner height in dp.
  final int bannerHeight;

  const BannerNetworkEntry({
    required this.networkKey,
    required this.displayName,
    required this.enabled,
    required this.expectedEcpm,
    required this.appOrGameId,
    required this.placementId,
    this.fallbackPlacementId,
    this.bannerWidth = 320,
    this.bannerHeight = 50,
  });

  bool get hasValidPlacement => placementId.trim().isNotEmpty;

  BannerNetworkEntry copyWith({
    String? networkKey,
    String? displayName,
    bool? enabled,
    double? expectedEcpm,
    String? appOrGameId,
    String? placementId,
    String? fallbackPlacementId,
    int? bannerWidth,
    int? bannerHeight,
  }) {
    return BannerNetworkEntry(
      networkKey: networkKey ?? this.networkKey,
      displayName: displayName ?? this.displayName,
      enabled: enabled ?? this.enabled,
      expectedEcpm: expectedEcpm ?? this.expectedEcpm,
      appOrGameId: appOrGameId ?? this.appOrGameId,
      placementId: placementId ?? this.placementId,
      fallbackPlacementId: fallbackPlacementId ?? this.fallbackPlacementId,
      bannerWidth: bannerWidth ?? this.bannerWidth,
      bannerHeight: bannerHeight ?? this.bannerHeight,
    );
  }
}

/// Single centralized banner priority/fallback configuration for Gamers ID.
///
/// Networks are automatically sorted by [BannerNetworkEntry.expectedEcpm] in
/// descending order (highest expected eCPM tried first).
///
/// To add a 3rd or 4th ad network later without touching any screen layout:
/// 1. Fill in its `appOrGameId`, `placementId`, `expectedEcpm`, and set
///    `enabled: true` in [configuredNetworks].
/// 2. Register its widget adapter in `BannerNetworkRegistry.register(...)`.
class BannerMediationConfig {
  BannerMediationConfig._();

  /// Maximum number of banner networks in the mediation waterfall.
  static const int maxNetworks = 4;

  /// Per-network load timeout before falling back to the next network.
  static const Duration perNetworkLoadTimeout = Duration(seconds: 12);

  /// All 4 banner network slots (2 active + 2 reserved placeholders).
  /// Adjust [expectedEcpm] values here to reorder waterfall priority anytime.
  static List<BannerNetworkEntry> get configuredNetworks =>
      <BannerNetworkEntry>[
        BannerNetworkEntry(
          networkKey: BannerNetworkKeys.admob,
          displayName: 'Google AdMob',
          enabled: true,
          expectedEcpm: 1.80,
          appOrGameId: AdMobConfig.appId,
          placementId: AdMobConfig.bannerAdUnitId,
          fallbackPlacementId: AdMobConfig.fallbackBannerAdUnitId,
          bannerWidth: 320,
          bannerHeight: 50,
        ),
        const BannerNetworkEntry(
          networkKey: BannerNetworkKeys.unity,
          displayName: 'Unity Ads',
          enabled: true,
          expectedEcpm: 1.40,
          appOrGameId: UnityAdsConfig.androidGameId, // 800535993
          placementId: UnityAdsConfig.bannerPlacementId, // BP_Banner_Android
          bannerWidth: UnityAdsConfig.bannerWidth,
          bannerHeight: UnityAdsConfig.bannerHeight,
        ),
        // Placeholder Slot #3 — enable and register adapter when adding a 3rd network
        // (e.g., AppLovin MAX, Meta Audience Network, ironSource, etc.).
        const BannerNetworkEntry(
          networkKey: BannerNetworkKeys.network3,
          displayName: 'Ad Network 3 (Placeholder)',
          enabled: false,
          expectedEcpm: 1.10,
          appOrGameId: '',
          placementId: '',
          bannerWidth: 320,
          bannerHeight: 50,
        ),
        // Placeholder Slot #4 — enable and register adapter when adding a 4th network.
        const BannerNetworkEntry(
          networkKey: BannerNetworkKeys.network4,
          displayName: 'Ad Network 4 (Placeholder)',
          enabled: false,
          expectedEcpm: 0.80,
          appOrGameId: '',
          placementId: '',
          bannerWidth: 320,
          bannerHeight: 50,
        ),
      ];

  /// Returns whether a network key is supported on the current runtime platform.
  static bool isNetworkSupportedOnPlatform(String networkKey) {
    switch (networkKey) {
      case BannerNetworkKeys.admob:
        return AdMobConfig.isSupportedPlatform;
      case BannerNetworkKeys.unity:
        return UnityAdsConfig.isSupportedPlatform;
      default:
        return AdMobConfig.isSupportedPlatform ||
            UnityAdsConfig.isSupportedPlatform;
    }
  }

  /// Returns all enabled, platform-supported networks with valid placement IDs
  /// ordered strictly from highest expected eCPM to lowest (capped at 4).
  static List<BannerNetworkEntry> getPrioritizedNetworks({
    String? admobUnitIdOverride,
  }) {
    final List<BannerNetworkEntry> eligible = <BannerNetworkEntry>[];
    for (final rawEntry in configuredNetworks.take(maxNetworks)) {
      final entry = (rawEntry.networkKey == BannerNetworkKeys.admob &&
              admobUnitIdOverride != null &&
              admobUnitIdOverride.trim().isNotEmpty)
          ? rawEntry.copyWith(placementId: admobUnitIdOverride.trim())
          : rawEntry;

      if (!entry.enabled) continue;
      if (!entry.hasValidPlacement) continue;
      if (!isNetworkSupportedOnPlatform(entry.networkKey)) continue;
      eligible.add(entry);
    }

    eligible.sort((a, b) => b.expectedEcpm.compareTo(a.expectedEcpm));
    return List<BannerNetworkEntry>.unmodifiable(eligible);
  }
}
