import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../config/admob_config.dart';
import '../services/ad_free_service.dart';
import '../services/theme_service.dart';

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

  /// Warms up the pool for the current theme so feed Native Ads are already
  /// loaded before the user scrolls to them.
  void warmUp({String? adUnitId}) {
    if (!AdMobConfig.isSupportedPlatform || AdFreeService().isAdFree) return;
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
      warmUp(adUnitId: adUnitId);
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
          debugPrint(
            '[NativeAdPreloadPool] Preload failed (template=$useBuiltInTemplate): $error',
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
      debugPrint('[NativeAdPreloadPool] Preload exception: $e');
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

/// Feed-native Google AdMob card that blends seamlessly with Gamers ID feed
/// posts and collapses cleanly to zero height while loading, on load failure,
/// or while Ad-Free is active.
///
/// Uses [NativeAdPreloadPool] when [usePreloadPool] is true so feed Native Ads
/// display immediately during continuous or slow scrolling, and falls back to
/// resilient direct loading with 5-attempt slow-network backoff otherwise.
class NativeAdWidget extends StatefulWidget {
  final String? adUnitId;
  final EdgeInsetsGeometry? margin;
  final double? height;
  final bool matchFeedCardStyle;
  final bool usePreloadPool;

  const NativeAdWidget({
    super.key,
    this.adUnitId,
    this.margin,
    this.height,
    this.matchFeedCardStyle = true,
    this.usePreloadPool = false,
  });

  @override
  State<NativeAdWidget> createState() => _NativeAdWidgetState();
}

class _NativeAdWidgetState extends State<NativeAdWidget>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  static const int _maxRetryAttempts = 5;
  static const List<int> _retryDelaysSeconds = <int>[3, 6, 12, 20, 30];

  NativeAd? _nativeAd;
  bool _isAdLoaded = false;
  bool _isLoading = false;
  bool _adFailedToLoad = false;
  bool _usingBuiltInTemplate = false;
  bool? _loadedForDarkTheme;
  int _retryAttempt = 0;
  Timer? _retryTimer;

  // Keep alive BOTH while loading and once loaded so ListView.builder never
  // disposes a feed Native Ad slot mid-load during continuous scrolling.
  @override
  bool get wantKeepAlive => _isAdLoaded || _isLoading;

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

    // Attempt synchronous claim from preload pool so feed ads appear immediately
    // on Frame 0 during continuous or slow scrolling.
    if (widget.usePreloadPool &&
        AdMobConfig.isSupportedPlatform &&
        !AdFreeService().isAdFree) {
      final bool isDark = ThemeService.isDarkMode;
      final String adUnitId = widget.adUnitId ?? AdMobConfig.nativeAdUnitId;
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
        return;
      }
    }

    // Start loading immediately (no extra post-frame delay) so slow connections
    // and continuous scrolling begin fetching as soon as the slot enters cacheExtent.
    _loadNativeAd();
  }

  void _onPoolAdReady() {
    if (!mounted || _isAdLoaded || AdFreeService().isAdFree) return;
    final bool isDark = ThemeService.isDarkMode;
    final String adUnitId = widget.adUnitId ?? AdMobConfig.nativeAdUnitId;
    final pooled = NativeAdPreloadPool.instance.takeReady(
      isDark: isDark,
      adUnitId: adUnitId,
    );
    if (pooled == null) return;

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
        !AdFreeService().isAdFree) {
      _retryAttempt = 0;
      _adFailedToLoad = false;
      _loadNativeAd();
    }
  }

  void _onThemeChanged() {
    if (!mounted) return;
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
      _disposeAd();
      setState(() {});
    } else if (_nativeAd == null && !_isLoading) {
      _retryAttempt = 0;
      _adFailedToLoad = false;
      _loadNativeAd();
    }
  }

  Future<void> _loadNativeAd({bool useBuiltInTemplate = false}) async {
    if (!AdMobConfig.isSupportedPlatform ||
        AdFreeService().isAdFree ||
        _isLoading ||
        _isAdLoaded) {
      return;
    }

    _isLoading = true;
    updateKeepAlive();

    final bool sdkReady = await AdMobConfig.ensureInitialized();
    if (!sdkReady || !mounted || AdFreeService().isAdFree || _isAdLoaded) {
      _isLoading = false;
      updateKeepAlive();
      if (!sdkReady && mounted && !_isAdLoaded) {
        _scheduleRetry(useBuiltInTemplate: true);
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
        if (!mounted || _isAdLoaded) {
          loadedAd.dispose();
          return;
        }
        setState(() {
          _nativeAd = loadedAd as NativeAd;
          _isAdLoaded = true;
          _adFailedToLoad = false;
        });
        updateKeepAlive();
      },
      onAdFailedToLoad: (Ad failedAd, LoadAdError error) {
        _isLoading = false;
        debugPrint(
          '[NativeAdWidget] Native Ad failed to load (attempt ${_retryAttempt + 1}, template=$useBuiltInTemplate): $error',
        );
        failedAd.dispose();
        if (!mounted || _isAdLoaded) return;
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
      debugPrint(
        '[NativeAdWidget] Native Ad exception (template=$useBuiltInTemplate): $e',
      );
      if (!mounted || _isAdLoaded) return;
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
    if (!mounted || AdFreeService().isAdFree || _isAdLoaded) return;
    if (_retryAttempt >= _maxRetryAttempts) return;
    _retryAttempt++;
    final int delayIndex =
        (_retryAttempt - 1).clamp(0, _retryDelaysSeconds.length - 1);
    final int delaySeconds = _retryDelaysSeconds[delayIndex];
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(seconds: delaySeconds), () {
      if (!mounted || AdFreeService().isAdFree || _isAdLoaded || _isLoading) {
        return;
      }
      _loadNativeAd(useBuiltInTemplate: useBuiltInTemplate);
    });
  }

  void _disposeAd() {
    _retryTimer?.cancel();
    _retryTimer = null;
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

  @override
  Widget build(BuildContext context) {
    super.build(context);

    if (!AdMobConfig.isSupportedPlatform) {
      return const SizedBox.shrink();
    }

    return ValueListenableBuilder<DateTime?>(
      valueListenable: AdFreeService.adFreeUntilNotifier,
      builder: (context, _, __) {
        final bool canShowAd = !AdFreeService().isAdFree &&
            !_adFailedToLoad &&
            _isAdLoaded &&
            _nativeAd != null;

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
