import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../config/admob_config.dart';
import '../config/unity_ads_config.dart';
import '../services/ad_free_service.dart';
import '../services/dual_ad_manager.dart';
import '../services/theme_service.dart';
import '../services/unity_ads_service.dart';
import 'unity_banner_ad_widget.dart';

class _PooledNativeAdEntry {
  final NativeAd ad;
  final bool isDark;
  final bool usedBuiltInTemplate;
  final String adUnitId;

  _PooledNativeAdEntry({
    required this.ad,
    required this.isDark,
    required this.usedBuiltInTemplate,
    required this.adUnitId,
  });
}

/// Shared pre-warmed Native Ad pool for smooth continuous and slow feed scrolling
/// as well as slow internet connections. Keeps up to 3 ready-to-render NativeAds
/// buffered ahead of the viewport so feed slots render immediately on Frame 0
/// without waiting for stop-and-go scrolling.
class NativeAdPreloadPool {
  NativeAdPreloadPool._();
  static final NativeAdPreloadPool instance = NativeAdPreloadPool._();

  static const int _targetPoolSize = 3;
  static const List<int> _retryDelaysSeconds = <int>[4, 10, 20, 35];

  final List<_PooledNativeAdEntry> _readyPool = <_PooledNativeAdEntry>[];
  final ValueNotifier<int> readyVersionNotifier = ValueNotifier<int>(0);

  int _inFlightLoads = 0;
  int _retryAttempt = 0;
  Timer? _retryTimer;

  bool hasReadyAd({
    required bool isDark,
    String? adUnitId,
  }) {
    final String resolvedUnitId = adUnitId ?? AdMobConfig.nativeAdUnitId;
    return _readyPool.any(
      (e) => e.isDark == isDark && e.adUnitId == resolvedUnitId,
    );
  }

  static NativeTemplateStyle buildTemplateStyle(bool isDark) {
    final Color cardBg = isDark ? const Color(0xFF18191A) : Colors.white;
    final Color primaryText =
        isDark ? const Color(0xFFF1F5F9) : const Color(0xFF111827);
    final Color secondaryText =
        isDark ? const Color(0xFFCBD5E1) : const Color(0xFF374151);
    final Color tertiaryText =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF65676B);

    return NativeTemplateStyle(
      templateType: TemplateType.medium,
      mainBackgroundColor: cardBg,
      cornerRadius: 12.0,
      callToActionTextStyle: NativeTemplateTextStyle(
        textColor: Colors.white,
        backgroundColor: const Color(0xFF1877F2),
        style: NativeTemplateFontStyle.bold,
        size: 14.0,
      ),
      primaryTextStyle: NativeTemplateTextStyle(
        textColor: primaryText,
        backgroundColor: cardBg,
        style: NativeTemplateFontStyle.bold,
        size: 15.0,
      ),
      secondaryTextStyle: NativeTemplateTextStyle(
        textColor: secondaryText,
        backgroundColor: cardBg,
        style: NativeTemplateFontStyle.normal,
        size: 13.0,
      ),
      tertiaryTextStyle: NativeTemplateTextStyle(
        textColor: tertiaryText,
        backgroundColor: cardBg,
        style: NativeTemplateFontStyle.normal,
        size: 12.0,
      ),
    );
  }

  /// Warms up both AdMob Native Ad pool and Unity Banner cache for the current
  /// theme so feed ad slots are already loaded before the user scrolls to them.
  void warmUp({String? adUnitId}) {
    if (AdFreeService().isAdFree) return;
    if (UnityAdsConfig.isSupportedPlatform) {
      unawaited(UnityAdsService.instance.preloadBanner());
    }
    if (!AdMobConfig.isSupportedPlatform) return;
    final bool isDark = ThemeService.isDarkMode;
    final String resolvedUnitId = adUnitId ?? AdMobConfig.nativeAdUnitId;

    // Discard any stale-theme pooled ads cleanly.
    final stale = _readyPool.where((e) => e.isDark != isDark).toList();
    for (final s in stale) {
      _readyPool.remove(s);
      s.ad.dispose();
    }

    final int needed = _targetPoolSize - (_readyPool.length + _inFlightLoads);
    if (needed <= 0) return;

    // Stagger preloads slightly so slow networks don't saturate simultaneously.
    for (int i = 0; i < needed; i++) {
      if (i == 0) {
        unawaited(_loadOneForPool(
          isDark: isDark,
          adUnitId: resolvedUnitId,
          useBuiltInTemplate: false,
        ));
      } else {
        Future<void>.delayed(Duration(milliseconds: 700 * i), () {
          if (_readyPool.length + _inFlightLoads < _targetPoolSize) {
            unawaited(_loadOneForPool(
              isDark: ThemeService.isDarkMode,
              adUnitId: resolvedUnitId,
              useBuiltInTemplate: false,
            ));
          }
        });
      }
    }
  }

  /// Synchronously claims a ready preloaded NativeAd matching [isDark] and
  /// [adUnitId], immediately triggering background refill of the pool.
  _PooledNativeAdEntry? takeReady({
    required bool isDark,
    required String adUnitId,
  }) {
    final idx = _readyPool.indexWhere(
      (e) => e.isDark == isDark && e.adUnitId == adUnitId,
    );
    if (idx == -1) {
      if (!DualAdManager.instance.isAdMobInCooldown(AdFormatType.native)) {
        warmUp(adUnitId: adUnitId);
      }
      return null;
    }
    final claimed = _readyPool.removeAt(idx);
    warmUp(adUnitId: adUnitId);
    return claimed;
  }

  Future<void> _loadOneForPool({
    required bool isDark,
    required String adUnitId,
    required bool useBuiltInTemplate,
  }) async {
    if (!AdMobConfig.isSupportedPlatform || AdFreeService().isAdFree) return;
    if (_readyPool.length + _inFlightLoads >= _targetPoolSize) return;

    _inFlightLoads++;
    try {
      final bool sdkReady = await AdMobConfig.ensureInitialized();
      if (!sdkReady || AdFreeService().isAdFree) {
        _inFlightLoads = (_inFlightLoads - 1).clamp(0, 99);
        _schedulePoolRetry(adUnitId);
        return;
      }

      final NativeAdListener listener = NativeAdListener(
        onAdLoaded: (Ad loadedAd) {
          _inFlightLoads = (_inFlightLoads - 1).clamp(0, 99);
          _retryAttempt = 0;
          _retryTimer?.cancel();
          DualAdManager.instance.recordAdMobSuccess(
            AdFormatType.native,
            placementId: adUnitId,
            slot: 'feed_native_pool',
            event: 'preload_success',
          );
          if (AdFreeService().isAdFree ||
              ThemeService.isDarkMode != isDark ||
              _readyPool.length >= _targetPoolSize) {
            loadedAd.dispose();
            return;
          }
          _readyPool.add(
            _PooledNativeAdEntry(
              ad: loadedAd as NativeAd,
              isDark: isDark,
              usedBuiltInTemplate: useBuiltInTemplate,
              adUnitId: adUnitId,
            ),
          );
          readyVersionNotifier.value = readyVersionNotifier.value + 1;
        },
        onAdFailedToLoad: (Ad failedAd, LoadAdError error) {
          _inFlightLoads = (_inFlightLoads - 1).clamp(0, 99);
          failedAd.dispose();
          DualAdManager.instance.recordAdMobFailure(
            AdFormatType.native,
            placementId: adUnitId,
            errorCode: '${error.code}',
            message: error.message,
            slot: 'feed_native_pool',
            event: 'preload_failed',
          );
          if (!useBuiltInTemplate) {
            unawaited(_loadOneForPool(
              isDark: isDark,
              adUnitId: adUnitId,
              useBuiltInTemplate: true,
            ));
          } else {
            _schedulePoolRetry(adUnitId);
          }
        },
      );

      final NativeAd ad = useBuiltInTemplate
          ? NativeAd(
              adUnitId: adUnitId,
              request: const AdRequest(),
              nativeTemplateStyle: buildTemplateStyle(isDark),
              nativeAdOptions: NativeAdOptions(
                adChoicesPlacement: AdChoicesPlacement.topRightCorner,
                videoOptions: VideoOptions(startMuted: true),
              ),
              listener: listener,
            )
          : NativeAd(
              adUnitId: adUnitId,
              factoryId: 'listTile',
              customOptions: <String, Object>{'isDark': isDark},
              request: const AdRequest(),
              nativeAdOptions: NativeAdOptions(
                adChoicesPlacement: AdChoicesPlacement.topRightCorner,
                videoOptions: VideoOptions(startMuted: true),
              ),
              listener: listener,
            );

      await ad.load();
    } catch (e) {
      _inFlightLoads = (_inFlightLoads - 1).clamp(0, 99);
      DualAdManager.instance.recordAdMobFailure(
        AdFormatType.native,
        placementId: adUnitId,
        errorCode: 'PRELOAD_EXCEPTION',
        message: e.toString(),
        slot: 'feed_native_pool',
        event: 'preload_exception',
      );
      _schedulePoolRetry(adUnitId);
    }
  }

  void _schedulePoolRetry(String adUnitId) {
    if (AdFreeService().isAdFree) return;
    if (_retryAttempt >= _retryDelaysSeconds.length) return;
    final delaySec = _retryDelaysSeconds[_retryAttempt];
    _retryAttempt++;
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(seconds: delaySec), () {
      warmUp(adUnitId: adUnitId);
    });
  }
}

/// Dual-network Feed Ad Card:
/// - Prefers Google AdMob Native Advanced when verified/ready (via
///   [NativeAdPreloadPool] or direct load) with zero duplicate stacking.
/// - Immediately falls back to Unity Ads (`BP_Banner_Android`, preloaded via
///   [UnityAdsService]) inside an explicit non-zero height card container.
/// - NEVER renders the "Sponsored" header/card visibly until the ad is confirmed
///   loaded/ready (uses Offstage during load so the AndroidView mounts at full
///   320x50 size with 0dp layout footprint and zero flash/flicker).
/// - Collapses cleanly to zero height if both networks fail or Ad-Free is active,
///   logging the exact no-fill/error reason.
class NativeAdWidget extends StatefulWidget {
  final String? adUnitId;
  final EdgeInsetsGeometry? margin;
  final double? height;
  final bool matchFeedCardStyle;
  final bool usePreloadPool;
  final bool enableUnityBannerFallback;

  const NativeAdWidget({
    super.key,
    this.adUnitId,
    this.margin,
    this.height,
    this.matchFeedCardStyle = true,
    this.usePreloadPool = false,
    this.enableUnityBannerFallback = true,
  });

  @override
  State<NativeAdWidget> createState() => _NativeAdWidgetState();
}

class _NativeAdWidgetState extends State<NativeAdWidget>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  static const int _maxRetryAttempts = 5;
  static const List<int> _retryDelaysSeconds = <int>[3, 6, 12, 20, 30];
  static const Duration _admobFailoverTimeout = Duration(milliseconds: 3500);
  static const int _maxUnityBannerRetries = 1;

  NativeAd? _nativeAd;
  bool _isAdLoaded = false;
  bool _isLoading = false;
  bool _adFailedToLoad = false;
  bool _usingBuiltInTemplate = false;
  bool? _loadedForDarkTheme;
  int _retryAttempt = 0;
  Timer? _retryTimer;

  // Unity BP_Banner_Android fallback state (strictly mutually exclusive with
  // AdMob NativeAd so the two networks never stack in the same slot).
  bool _usingUnityFallback = false;
  bool _unityBannerLoaded = false;
  bool _unityFallbackFailed = false;
  int _unityRetryCount = 0;
  int _unityBannerInstanceId = 0;
  Timer? _admobFailoverTimer;
  Timer? _unityRetryTimer;

  // Keep AdMob NativeAd alive while loading/loaded, while letting Unity Banner
  // feed cards dispose cleanly on scroll-off and re-attach from the preloaded
  // native pool on scroll-back.
  @override
  bool get wantKeepAlive => !_usingUnityFallback && (_isAdLoaded || _isLoading);

  bool get _canFallbackToUnity =>
      widget.enableUnityBannerFallback && UnityAdsConfig.isSupportedPlatform;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ThemeService.themeModeNotifier.addListener(_onThemeChanged);
    AdFreeService.adFreeUntilNotifier.addListener(_onAdFreeChanged);
    if (widget.usePreloadPool) {
      NativeAdPreloadPool.instance.readyVersionNotifier
          .addListener(_onPoolAdReady);
    }

    if (AdFreeService().isAdFree) return;

    final bool isDark = ThemeService.isDarkMode;
    final String adUnitId = widget.adUnitId ?? AdMobConfig.nativeAdUnitId;

    // 1. Instant Frame-0 AdMob path when a preloaded NativeAd is ready.
    if (widget.usePreloadPool && AdMobConfig.isSupportedPlatform) {
      final pooled = NativeAdPreloadPool.instance.takeReady(
        isDark: isDark,
        adUnitId: adUnitId,
      );
      if (pooled != null) {
        _nativeAd = pooled.ad;
        _isAdLoaded = true;
        _adFailedToLoad = false;
        _usingBuiltInTemplate = pooled.usedBuiltInTemplate;
        _loadedForDarkTheme = pooled.isDark;
        DualAdManager.instance.recordAdMobSuccess(
          AdFormatType.native,
          placementId: adUnitId,
          slot: 'feed_card',
          event: 'show_from_pool',
        );
        return;
      }
    }

    // 2. Instant Unity BP_Banner_Android path when AdMob is not ready and
    //    either Unity already has a preloaded banner OR AdMob is in unfilled/
    //    unverified cooldown.
    if (_canFallbackToUnity &&
        DualAdManager.instance.shouldPreferUnityNow(
          AdFormatType.native,
          admobReady: false,
          unityReady: UnityAdsService.instance.hasPreloadedBanner(),
        )) {
      _usingUnityFallback = true;
      _unityBannerLoaded = false;
      _unityFallbackFailed = false;
      DualAdManager.instance.recordUnityEvent(
        AdFormatType.banner,
        placementId: UnityAdsConfig.bannerPlacementId,
        event: 'feed_card_instant_select',
        slot: 'feed_card',
        extra:
            'preloaded=${UnityAdsService.instance.hasPreloadedBanner()} admobCooldown=${DualAdManager.instance.isAdMobInCooldown(AdFormatType.native)}',
      );
      if (widget.usePreloadPool &&
          AdMobConfig.isSupportedPlatform &&
          !DualAdManager.instance.isAdMobInCooldown(AdFormatType.native)) {
        NativeAdPreloadPool.instance.warmUp(adUnitId: adUnitId);
      }
      return;
    }

    // 3. Otherwise load AdMob NativeAd with fast 3.5s failover to Unity Banner.
    _loadNativeAd();
  }

  void _activateUnityFallback(String reason) {
    if (!mounted || !_canFallbackToUnity || _isAdLoaded || _usingUnityFallback) {
      return;
    }
    _admobFailoverTimer?.cancel();
    _admobFailoverTimer = null;
    _disposeAd();
    DualAdManager.instance.recordUnityEvent(
      AdFormatType.banner,
      placementId: UnityAdsConfig.bannerPlacementId,
      event: 'feed_card_fallback_from_admob',
      slot: 'feed_card',
      extra: 'reason=$reason',
    );
    setState(() {
      _usingUnityFallback = true;
      _unityBannerLoaded = false;
      _unityFallbackFailed = false;
      _adFailedToLoad = false;
    });
    updateKeepAlive();
  }

  void _onPoolAdReady() {
    // Never replace an active Unity fallback card in place (prevents flicker or
    // double-network stacking in the same slot).
    if (!mounted ||
        _isAdLoaded ||
        _usingUnityFallback ||
        AdFreeService().isAdFree) {
      return;
    }
    final bool isDark = ThemeService.isDarkMode;
    final String adUnitId = widget.adUnitId ?? AdMobConfig.nativeAdUnitId;
    final pooled = NativeAdPreloadPool.instance.takeReady(
      isDark: isDark,
      adUnitId: adUnitId,
    );
    if (pooled == null) return;

    _admobFailoverTimer?.cancel();
    _retryTimer?.cancel();
    _nativeAd?.dispose();
    setState(() {
      _nativeAd = pooled.ad;
      _isAdLoaded = true;
      _isLoading = false;
      _adFailedToLoad = false;
      _usingBuiltInTemplate = pooled.usedBuiltInTemplate;
      _loadedForDarkTheme = pooled.isDark;
      _retryAttempt = 0;
    });
    updateKeepAlive();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        !_isAdLoaded &&
        !_isLoading &&
        !_usingUnityFallback &&
        !AdFreeService().isAdFree) {
      _retryAttempt = 0;
      _adFailedToLoad = false;
      _loadNativeAd();
    }
  }

  void _onThemeChanged() {
    if (!mounted) return;
    if (_usingUnityFallback) {
      setState(() {});
      return;
    }
    final currentDark = ThemeService.isDarkMode;
    if (_loadedForDarkTheme != null && _loadedForDarkTheme != currentDark) {
      _retryAttempt = 0;
      _disposeAd();
      _loadNativeAd();
    }
  }

  void _onAdFreeChanged() {
    if (!mounted) return;
    if (AdFreeService().isAdFree) {
      _admobFailoverTimer?.cancel();
      _unityRetryTimer?.cancel();
      _disposeAd();
      setState(() {
        _usingUnityFallback = false;
        _unityBannerLoaded = false;
      });
    } else if (_nativeAd == null && !_isLoading && !_usingUnityFallback) {
      _retryAttempt = 0;
      _adFailedToLoad = false;
      _loadNativeAd();
    }
  }

  Future<void> _loadNativeAd({bool useBuiltInTemplate = false}) async {
    if (!AdMobConfig.isSupportedPlatform ||
        AdFreeService().isAdFree ||
        _isLoading ||
        _isAdLoaded ||
        _usingUnityFallback) {
      if (!AdMobConfig.isSupportedPlatform && _canFallbackToUnity) {
        _activateUnityFallback('ADMOB_UNSUPPORTED');
      }
      return;
    }

    _isLoading = true;
    updateKeepAlive();

    if (_canFallbackToUnity) {
      _admobFailoverTimer?.cancel();
      _admobFailoverTimer = Timer(_admobFailoverTimeout, () {
        if (!mounted || _isAdLoaded || _usingUnityFallback) return;
        final String adUnitId = widget.adUnitId ?? AdMobConfig.nativeAdUnitId;
        DualAdManager.instance.recordAdMobFailure(
          AdFormatType.native,
          placementId: adUnitId,
          errorCode: 'TIMEOUT',
          message:
              'AdMob NativeAd timed out after 3.5s; switching to Unity Banner',
          slot: 'feed_card',
        );
        _activateUnityFallback('ADMOB_TIMEOUT');
      });
    }

    final bool sdkReady = await AdMobConfig.ensureInitialized();
    if (!sdkReady ||
        !mounted ||
        AdFreeService().isAdFree ||
        _isAdLoaded ||
        _usingUnityFallback) {
      _isLoading = false;
      updateKeepAlive();
      if (!sdkReady && mounted && !_isAdLoaded && !_usingUnityFallback) {
        if (_canFallbackToUnity) {
          _activateUnityFallback('ADMOB_SDK_NOT_READY');
        } else {
          _scheduleRetry(useBuiltInTemplate: true);
        }
      }
      return;
    }

    final bool isDark = ThemeService.isDarkMode;
    _loadedForDarkTheme = isDark;
    _usingBuiltInTemplate = useBuiltInTemplate;

    final String adUnitId = widget.adUnitId ?? AdMobConfig.nativeAdUnitId;
    final NativeAdListener listener = NativeAdListener(
      onAdLoaded: (Ad loadedAd) {
        _isLoading = false;
        _retryAttempt = 0;
        _retryTimer?.cancel();
        _admobFailoverTimer?.cancel();
        if (!mounted || _isAdLoaded || _usingUnityFallback) {
          loadedAd.dispose();
          return;
        }
        DualAdManager.instance.recordAdMobSuccess(
          AdFormatType.native,
          placementId: adUnitId,
          slot: 'feed_card',
          event: 'load_success',
        );
        setState(() {
          _nativeAd = loadedAd as NativeAd;
          _isAdLoaded = true;
          _adFailedToLoad = false;
        });
        updateKeepAlive();
      },
      onAdFailedToLoad: (Ad failedAd, LoadAdError error) {
        _isLoading = false;
        DualAdManager.instance.recordAdMobFailure(
          AdFormatType.native,
          placementId: adUnitId,
          errorCode: '${error.code}',
          message: error.message,
          slot: 'feed_card',
        );
        failedAd.dispose();
        if (!mounted || _isAdLoaded || _usingUnityFallback) return;

        // Immediately switch to Unity BP_Banner_Android instead of stalling
        // the feed card across multi-second AdMob retries.
        if (_canFallbackToUnity) {
          _activateUnityFallback('ADMOB_ERROR_${error.code}');
          return;
        }

        final bool willRetry = _retryAttempt < _maxRetryAttempts;
        setState(() {
          _nativeAd = null;
          _isAdLoaded = false;
          _adFailedToLoad = !willRetry;
        });
        updateKeepAlive();
        if (willRetry) {
          _scheduleRetry(useBuiltInTemplate: true);
        }
      },
    );

    try {
      final previous = _nativeAd;
      _nativeAd = null;
      previous?.dispose();

      final NativeAd ad = useBuiltInTemplate
          ? NativeAd(
              adUnitId: adUnitId,
              request: const AdRequest(),
              nativeTemplateStyle:
                  NativeAdPreloadPool.buildTemplateStyle(isDark),
              nativeAdOptions: NativeAdOptions(
                adChoicesPlacement: AdChoicesPlacement.topRightCorner,
                videoOptions: VideoOptions(startMuted: true),
              ),
              listener: listener,
            )
          : NativeAd(
              adUnitId: adUnitId,
              factoryId: 'listTile',
              customOptions: <String, Object>{'isDark': isDark},
              request: const AdRequest(),
              nativeAdOptions: NativeAdOptions(
                adChoicesPlacement: AdChoicesPlacement.topRightCorner,
                videoOptions: VideoOptions(startMuted: true),
              ),
              listener: listener,
            );
      _nativeAd = ad;
      await ad.load();
    } catch (e) {
      _isLoading = false;
      DualAdManager.instance.recordAdMobFailure(
        AdFormatType.native,
        placementId: adUnitId,
        errorCode: 'LOAD_EXCEPTION',
        message: e.toString(),
        slot: 'feed_card',
      );
      if (!mounted || _isAdLoaded || _usingUnityFallback) return;
      if (_canFallbackToUnity) {
        _activateUnityFallback('ADMOB_EXCEPTION');
        return;
      }
      final bool willRetry = _retryAttempt < _maxRetryAttempts;
      setState(() {
        _nativeAd = null;
        _isAdLoaded = false;
        _adFailedToLoad = !willRetry;
      });
      updateKeepAlive();
      if (willRetry) {
        _scheduleRetry(useBuiltInTemplate: true);
      }
    }
  }

  void _scheduleRetry({required bool useBuiltInTemplate}) {
    if (!mounted ||
        AdFreeService().isAdFree ||
        _isAdLoaded ||
        _usingUnityFallback) {
      return;
    }
    if (_retryAttempt >= _maxRetryAttempts) return;
    _retryAttempt++;
    final int delayIndex =
        (_retryAttempt - 1).clamp(0, _retryDelaysSeconds.length - 1);
    final int delaySeconds = _retryDelaysSeconds[delayIndex];
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(seconds: delaySeconds), () {
      if (!mounted ||
          AdFreeService().isAdFree ||
          _isAdLoaded ||
          _isLoading ||
          _usingUnityFallback) {
        return;
      }
      _loadNativeAd(useBuiltInTemplate: useBuiltInTemplate);
    });
  }

  void _handleUnityFeedBannerFailed(
    String placementId,
    String code,
    String message,
  ) {
    DualAdManager.instance.recordUnityEvent(
      AdFormatType.banner,
      placementId: placementId,
      event: 'feed_card_banner_no_fill_or_error',
      slot: 'feed_card',
      errorCode: code,
      message: message,
      extra: 'attempt=${_unityRetryCount + 1}',
    );
    if (!mounted) return;

    // Allow 1 silent retry (while staying hidden via Offstage — ZERO flash!)
    // in case Unity Ads was still warming up on cold start or hit transient load lag.
    if (_unityRetryCount < _maxUnityBannerRetries && !AdFreeService().isAdFree) {
      _unityRetryCount++;
      setState(() {
        _unityBannerLoaded = false;
      });
      _unityRetryTimer?.cancel();
      _unityRetryTimer = Timer(const Duration(seconds: 3), () {
        if (!mounted || _unityBannerLoaded || AdFreeService().isAdFree) return;
        setState(() {
          _unityBannerInstanceId++;
          _unityFallbackFailed = false;
        });
      });
      return;
    }

    setState(() {
      _unityBannerLoaded = false;
      _unityFallbackFailed = true;
    });
  }

  void _disposeAd() {
    _admobFailoverTimer?.cancel();
    _admobFailoverTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _unityRetryTimer?.cancel();
    _unityRetryTimer = null;
    _nativeAd?.dispose();
    _nativeAd = null;
    _isAdLoaded = false;
    _isLoading = false;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ThemeService.themeModeNotifier.removeListener(_onThemeChanged);
    AdFreeService.adFreeUntilNotifier.removeListener(_onAdFreeChanged);
    if (widget.usePreloadPool) {
      NativeAdPreloadPool.instance.readyVersionNotifier
          .removeListener(_onPoolAdReady);
    }
    _disposeAd();
    super.dispose();
  }

  Widget _buildUnityFeedFallbackCard() {
    if (_unityFallbackFailed) {
      return const SizedBox.shrink();
    }

    // Explicit non-zero Native-style card height (204dp):
    //   12dp top + 40dp icon/header + 10dp gap + 74dp framed media/banner +
    //   10dp gap + 44dp CTA button + 12dp bottom = 202dp (2dp guard).
    // Wrapped in Offstage(offstage: !_unityBannerLoaded) so:
    // - While loading: 0dp layout height, ZERO "Sponsored" flash or flicker,
    //   yet AndroidView mounts at full 320x50 pixels and attaches from preload.
    // - Once onLoaded fires: Offstage flips to false in 1 frame without
    //   recreating the AndroidView, revealing the complete Native-style card.
    // - If failed/no-fill: unmounts cleanly to SizedBox.shrink() with zero flash.
    const double explicitNativeCardHeight = 204.0;
    final bool showQaBadge = DualAdManager.instance.showAdNetworkDebugBadge;

    final Widget inner = Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. Native-style Icon + Header + Sponsored Tag row
          SizedBox(
            height: 40.0,
            child: MediaQuery.withNoTextScaling(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFFFF7A00), Color(0xFFFF9E2C)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.sports_esports_rounded,
                      color: Colors.white,
                      size: 21,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Featured Partner',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            height: 1.15,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0x261877F2),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'Ad',
                                style: TextStyle(
                                  color: Color(0xFF1877F2),
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  height: 1.15,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Sponsored',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  height: 1.15,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (showQaBadge)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0x22FF7A00),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: const Color(0x88FF7A00),
                          width: 0.75,
                        ),
                      ),
                      child: const Text(
                        'Unity',
                        style: TextStyle(
                          color: Color(0xFFFF7A00),
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10.0),

          // 2. Framed Media / Banner Area hosting live Unity BP_Banner_Android
          Container(
            width: double.infinity,
            height: 74.0,
            decoration: BoxDecoration(
              color: ThemeService.cardSecondary,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: ThemeService.border, width: 0.75),
            ),
            alignment: Alignment.center,
            clipBehavior: Clip.antiAlias,
            child: UnityBannerAdWidget(
              key: ValueKey<String>(
                'unity_feed_banner_${widget.key ?? 'slot'}_$_unityBannerInstanceId',
              ),
              placementId: UnityAdsConfig.bannerPlacementId,
              width: UnityAdsConfig.bannerWidth,
              height: UnityAdsConfig.bannerHeight,
              showTopDivider: false,
              respectBottomSafeArea: false,
              horizontalPadding: 8.0,
              verticalPadding: 6.0,
              reserveExplicitHeight: true,
              hideWhenKeyboardVisible: false,
              backgroundColor: Colors.transparent,
              onLoaded: (placementId) {
                _unityRetryTimer?.cancel();
                DualAdManager.instance.recordUnityEvent(
                  AdFormatType.banner,
                  placementId: placementId,
                  event: 'feed_card_banner_show',
                  slot: 'feed_card',
                );
                if (mounted && !_unityBannerLoaded) {
                  setState(() {
                    _unityBannerLoaded = true;
                    _unityFallbackFailed = false;
                  });
                }
              },
              onFailed: _handleUnityFeedBannerFailed,
            ),
          ),
          const SizedBox(height: 10.0),

          // 3. Native-style CTA Button (triggers real 1-hour Ad-Free rewarded video)
          SizedBox(
            height: 44.0,
            width: double.infinity,
            child: MediaQuery.withNoTextScaling(
              child: ElevatedButton.icon(
                onPressed: () {
                  AdFreeService().showRewardedAd(context);
                },
                icon: const Icon(
                  Icons.bolt_rounded,
                  size: 17,
                  color: Colors.white,
                ),
                label: const Text(
                  'Go Ad-Free for 1 Hour',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.15,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1877F2),
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    final Widget card = widget.matchFeedCardStyle
        ? Card(
            margin: widget.margin ??
                const EdgeInsets.symmetric(vertical: 4, horizontal: 0),
            elevation: 0,
            color: ThemeService.card,
            surfaceTintColor: Colors.transparent,
            shape: Border(
              top: BorderSide(color: ThemeService.border, width: 0.5),
              bottom: BorderSide(color: ThemeService.border, width: 0.5),
            ),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: double.infinity,
              height: explicitNativeCardHeight,
              child: inner,
            ),
          )
        : Container(
            margin: widget.margin ??
                const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            width: double.infinity,
            height: explicitNativeCardHeight,
            decoration: BoxDecoration(
              color: ThemeService.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: ThemeService.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: inner,
          );

    return Offstage(
      offstage: !_unityBannerLoaded,
      child: card,
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    if (!AdMobConfig.isSupportedPlatform &&
        !UnityAdsConfig.isSupportedPlatform) {
      return const SizedBox.shrink();
    }

    return ValueListenableBuilder<DateTime?>(
      valueListenable: AdFreeService.adFreeUntilNotifier,
      builder: (context, _, __) {
        if (AdFreeService().isAdFree) {
          return const SizedBox.shrink();
        }

        // Mutually exclusive Unity BP_Banner_Android fallback card
        if (_usingUnityFallback) {
          return _buildUnityFeedFallbackCard();
        }

        final bool canShowAd =
            !_adFailedToLoad && _isAdLoaded && _nativeAd != null;

        final double requestedHeight = widget.height ?? 330.0;
        final double adHeight = _usingBuiltInTemplate
            ? (requestedHeight < 340.0 ? 360.0 : requestedHeight)
            : requestedHeight;

        Widget content;
        if (!canShowAd) {
          content = const SizedBox.shrink();
        } else if (widget.matchFeedCardStyle) {
          content = Card(
            margin: widget.margin ??
                const EdgeInsets.symmetric(vertical: 4, horizontal: 0),
            elevation: 0,
            color: ThemeService.card,
            surfaceTintColor: Colors.transparent,
            shape: Border(
              top: BorderSide(color: ThemeService.border, width: 0.5),
              bottom: BorderSide(color: ThemeService.border, width: 0.5),
            ),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: double.infinity,
              height: adHeight,
              child: AdWidget(
                key: ValueKey<int>(_nativeAd!.hashCode),
                ad: _nativeAd!,
              ),
            ),
          );
        } else {
          content = Container(
            margin: widget.margin ??
                const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            width: double.infinity,
            height: adHeight,
            decoration: BoxDecoration(
              color: ThemeService.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: ThemeService.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: AdWidget(
              key: ValueKey<int>(_nativeAd!.hashCode),
              ad: _nativeAd!,
            ),
          );
        }

        return content;
      },
    );
  }
}
