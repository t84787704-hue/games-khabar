import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../config/admob_config.dart';
import '../services/ad_free_service.dart';
import '../services/theme_service.dart';
import 'multi_network_banner_bar.dart';

/// Bottom banner bar pinned cleanly at the bottom of main screens (above the
/// bottom navigation bar when present).
///
/// By default ([useMediationWaterfall] = `true`), delegates to
/// [MultiNetworkBannerBar] using the centralized eCPM-ordered priority list in
/// `BannerMediationConfig` (AdMob -> Unity `BP_Banner_Android` -> future slots)
/// so existing banner slots automatically support multi-network fallback with
/// only one active banner and clean zero-height collapse on no-fill.
class AdMobBannerBar extends StatefulWidget {
  final String? adUnitId;
  final bool showTopDivider;
  final bool respectBottomSafeArea;
  final double horizontalPadding;
  final double verticalPadding;
  final bool useMediationWaterfall;

  const AdMobBannerBar({
    super.key,
    this.adUnitId,
    this.showTopDivider = true,
    this.respectBottomSafeArea = false,
    this.horizontalPadding = 12.0,
    this.verticalPadding = 6.0,
    this.useMediationWaterfall = true,
  });

  @override
  State<AdMobBannerBar> createState() => _AdMobBannerBarState();
}

class _AdMobBannerBarState extends State<AdMobBannerBar>
    with WidgetsBindingObserver {
  static const int _maxRetryAttempts = 5;
  static const List<int> _retryDelaysSeconds = <int>[3, 6, 12, 20, 30];
  static const double _tabletWidthThreshold = 600.0;

  BannerAd? _bannerAd;
  AdSize? _adSize;
  bool _isLoaded = false;
  bool _isLoading = false;
  bool _loadScheduled = false;
  int? _loadedWidth;
  int _retryAttempt = 0;
  Timer? _retryTimer;
  bool _standaloneListenersAttached = false;

  @override
  void initState() {
    super.initState();
    if (!widget.useMediationWaterfall) {
      _attachStandaloneListeners();
    }
  }

  void _attachStandaloneListeners() {
    if (_standaloneListenersAttached) return;
    _standaloneListenersAttached = true;
    WidgetsBinding.instance.addObserver(this);
    AdFreeService.adFreeUntilNotifier.addListener(_onAdFreeChanged);
  }

  void _detachStandaloneListeners() {
    if (!_standaloneListenersAttached) return;
    _standaloneListenersAttached = false;
    WidgetsBinding.instance.removeObserver(this);
    AdFreeService.adFreeUntilNotifier.removeListener(_onAdFreeChanged);
  }

  @override
  void didUpdateWidget(covariant AdMobBannerBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.useMediationWaterfall != widget.useMediationWaterfall) {
      if (widget.useMediationWaterfall) {
        _detachStandaloneListeners();
        _disposeBanner();
      } else {
        _attachStandaloneListeners();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        !_isLoaded &&
        !_isLoading &&
        !AdFreeService().isAdFree) {
      final width = _loadedWidth ?? MediaQuery.sizeOf(context).width.floor();
      if (width > 0) {
        _retryAttempt = 0;
        _retryTimer?.cancel();
        _maybeLoadBanner(width);
      }
    }
  }

  void _onAdFreeChanged() {
    if (!mounted) return;
    if (AdFreeService().isAdFree) {
      _retryTimer?.cancel();
      _disposeBanner();
      setState(() {});
    } else if (_bannerAd == null && !_isLoading) {
      _retryAttempt = 0;
      final width = _loadedWidth ?? MediaQuery.sizeOf(context).width.floor();
      _maybeLoadBanner(width);
    }
  }

  void _scheduleLoadForWidth(int availableWidth) {
    if (!AdMobConfig.isSupportedPlatform || AdFreeService().isAdFree) return;
    if (availableWidth <= 0 || _isLoading || _loadScheduled) return;
    if (_bannerAd != null &&
        _loadedWidth != null &&
        (_loadedWidth! - availableWidth).abs() < 24) {
      return;
    }
    if (_retryTimer != null && _retryTimer!.isActive) return;

    _loadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadScheduled = false;
      if (!mounted) return;
      _maybeLoadBanner(availableWidth);
    });
  }

  Future<void> _maybeLoadBanner(
    int availableWidth, {
    bool useStandardBannerFallback = false,
  }) async {
    if (!AdMobConfig.isSupportedPlatform || AdFreeService().isAdFree) {
      return;
    }
    if (availableWidth <= 0 || _isLoading) return;

    _isLoading = true;
    _loadedWidth = availableWidth;

    try {
      final bool sdkReady = await AdMobConfig.ensureInitialized();
      if (!sdkReady || !mounted || AdFreeService().isAdFree) {
        _isLoading = false;
        _loadedWidth = null;
        if (!sdkReady && mounted) {
          _scheduleRetry(availableWidth, useStandardBannerFallback: true);
        }
        return;
      }

      final int paddedWidth =
          (availableWidth - (widget.horizontalPadding * 2).round())
              .clamp(0, availableWidth);
      final bool isPhoneViewport = availableWidth < _tabletWidthThreshold;

      // On portrait phones, request the standard mobile 320x50 AdSize.banner
      // when it fits inside the padded width. Requesting full-width anchored
      // adaptive banners (~412-480dp) causes AdMob to serve 468x60 full-banner
      // creatives that clip horizontally and cause the "Test Ad" badge to
      // overlap banner text.
      AdSize resolvedSize = AdSize.banner;
      if (!useStandardBannerFallback &&
          (!isPhoneViewport || paddedWidth < AdSize.banner.width) &&
          paddedWidth > 0) {
        try {
          final int adaptiveRequestWidth = isPhoneViewport
              ? paddedWidth
              : paddedWidth.clamp(AdSize.banner.width, 728);
          final AnchoredAdaptiveBannerAdSize? adaptiveSize =
              await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(
            adaptiveRequestWidth,
          );
          if (adaptiveSize != null &&
              adaptiveSize.width > 0 &&
              adaptiveSize.height > 0 &&
              adaptiveSize.width <= paddedWidth) {
            resolvedSize = adaptiveSize;
          }
        } catch (e) {
          debugPrint('[AdMobBannerBar] Adaptive size lookup fallback: $e');
          resolvedSize = AdSize.banner;
        }
      }

      if (!mounted || AdFreeService().isAdFree) {
        _isLoading = false;
        return;
      }

      final previousAd = _bannerAd;
      _bannerAd = null;
      _isLoaded = false;
      previousAd?.dispose();

      final String resolvedUnitId = widget.adUnitId ??
          (useStandardBannerFallback && _retryAttempt == 2
              ? AdMobConfig.fallbackBannerAdUnitId
              : AdMobConfig.bannerAdUnitId);

      final ad = BannerAd(
        adUnitId: resolvedUnitId,
        size: resolvedSize,
        request: const AdRequest(),
        listener: BannerAdListener(
          onAdLoaded: (Ad loadedAd) async {
            _isLoading = false;
            _retryAttempt = 0;
            _retryTimer?.cancel();
            if (!mounted) {
              loadedAd.dispose();
              return;
            }
            final BannerAd loadedBanner = loadedAd as BannerAd;
            AdSize finalSize = resolvedSize;
            try {
              final AdSize? platformSize =
                  await loadedBanner.getPlatformAdSize();
              if (platformSize != null &&
                  platformSize.width > 0 &&
                  platformSize.height > 0 &&
                  platformSize.width <= paddedWidth &&
                  platformSize.height <= 120) {
                finalSize = platformSize;
              }
            } catch (_) {}

            if (!mounted) {
              loadedBanner.dispose();
              return;
            }
            setState(() {
              _bannerAd = loadedBanner;
              _adSize = finalSize;
              _isLoaded = true;
            });
          },
          onAdFailedToLoad: (Ad failedAd, LoadAdError error) {
            debugPrint(
              '[AdMobBannerBar] Banner failed to load (attempt ${_retryAttempt + 1}, unit=$resolvedUnitId, size=${resolvedSize.width}x${resolvedSize.height}): $error',
            );
            _isLoading = false;
            failedAd.dispose();
            if (!mounted) return;
            setState(() {
              _bannerAd = null;
              _adSize = null;
              _isLoaded = false;
            });
            _scheduleRetry(
              availableWidth,
              useStandardBannerFallback: true,
            );
          },
        ),
      );

      await ad.load();
    } catch (e) {
      _isLoading = false;
      debugPrint('[AdMobBannerBar] Banner load exception: $e');
      if (mounted) {
        setState(() {
          _bannerAd = null;
          _adSize = null;
          _isLoaded = false;
        });
        _scheduleRetry(availableWidth, useStandardBannerFallback: true);
      }
    }
  }

  void _scheduleRetry(
    int availableWidth, {
    required bool useStandardBannerFallback,
  }) {
    if (!mounted || AdFreeService().isAdFree) return;
    if (_retryAttempt >= _maxRetryAttempts) {
      return;
    }
    _retryAttempt++;
    final int delayIndex =
        (_retryAttempt - 1).clamp(0, _retryDelaysSeconds.length - 1);
    final int delaySeconds = _retryDelaysSeconds[delayIndex];
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(seconds: delaySeconds), () {
      if (!mounted || AdFreeService().isAdFree || _isLoaded || _isLoading) {
        return;
      }
      _maybeLoadBanner(
        availableWidth,
        useStandardBannerFallback: useStandardBannerFallback,
      );
    });
  }

  void _disposeBanner() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _bannerAd?.dispose();
    _bannerAd = null;
    _adSize = null;
    _isLoaded = false;
    _isLoading = false;
  }

  @override
  void dispose() {
    _detachStandaloneListeners();
    _disposeBanner();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.useMediationWaterfall) {
      return MultiNetworkBannerBar(
        admobUnitIdOverride: widget.adUnitId,
        showTopDivider: widget.showTopDivider,
        respectBottomSafeArea: widget.respectBottomSafeArea,
        horizontalPadding: widget.horizontalPadding,
        verticalPadding: widget.verticalPadding,
      );
    }

    if (!AdMobConfig.isSupportedPlatform) {
      return const SizedBox.shrink();
    }

    final bool keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final double rawMaxWidth = constraints.maxWidth.isFinite &&
                constraints.maxWidth > 0
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final int availableWidth = rawMaxWidth.floor();

        final bool needsInitialLoad = !_isLoaded && _retryAttempt == 0;
        final bool needsWidthReload = _isLoaded &&
            _loadedWidth != null &&
            (_loadedWidth! - availableWidth).abs() >= 24;

        if (!AdFreeService().isAdFree &&
            !_isLoading &&
            availableWidth > 0 &&
            (needsInitialLoad || needsWidthReload)) {
          _scheduleLoadForWidth(availableWidth);
        }

        return ValueListenableBuilder<DateTime?>(
          valueListenable: AdFreeService.adFreeUntilNotifier,
          builder: (context, _, __) {
            if (AdFreeService().isAdFree ||
                !_isLoaded ||
                _bannerAd == null ||
                _adSize == null) {
              return const SizedBox.shrink();
            }

            final double contentMaxWidth =
                (rawMaxWidth - (widget.horizontalPadding * 2))
                    .clamp(0.0, rawMaxWidth);
            final double bannerWidth = _adSize!.width.toDouble() <= contentMaxWidth
                ? _adSize!.width.toDouble()
                : contentMaxWidth;
            final double bannerHeight =
                _adSize!.height.toDouble().clamp(50.0, 120.0);
            final double topBorderWidth = widget.showTopDivider ? 0.75 : 0.0;

            final double containerHeight =
                bannerHeight + (widget.verticalPadding * 2) + topBorderWidth;

            final Widget bannerContent = Container(
              width: double.infinity,
              height: containerHeight,
              padding: EdgeInsets.symmetric(
                horizontal: widget.horizontalPadding,
                vertical: widget.verticalPadding,
              ),
              decoration: BoxDecoration(
                color: ThemeService.bottomNavBg,
                border: widget.showTopDivider
                    ? Border(
                        top: BorderSide(
                          color: ThemeService.bottomNavBorder,
                          width: topBorderWidth,
                        ),
                      )
                    : null,
              ),
              alignment: Alignment.center,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: MediaQuery.withNoTextScaling(
                  child: SizedBox(
                    width: bannerWidth,
                    height: bannerHeight,
                    child: AdWidget(
                      key: ValueKey<int>(_bannerAd!.hashCode),
                      ad: _bannerAd!,
                    ),
                  ),
                ),
              ),
            );

            final Widget wrapped = widget.respectBottomSafeArea
                ? SafeArea(
                    top: false,
                    child: bannerContent,
                  )
                : bannerContent;

            // Keep AdWidget mounted via Offstage when keyboard opens so it
            // collapses cleanly to zero height without throwing PlatformView
            // re-attachment errors when the keyboard closes.
            return Offstage(
              offstage: keyboardVisible,
              child: wrapped,
            );
          },
        );
      },
    );
  }
}
