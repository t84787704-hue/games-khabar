import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../config/admob_config.dart';
import '../services/ad_free_service.dart';
import '../services/theme_service.dart';

/// Feed-native Google AdMob card that blends seamlessly with Gamers ID feed
/// posts and collapses cleanly to zero height while loading, on load failure,
/// or while Ad-Free is active.
///
/// Uses the custom Android `listTile` NativeAdFactory first and automatically
/// falls back to Google's built-in themed [NativeTemplateStyle] (`TemplateType.medium`)
/// with bounded retry backoff so Native Ads render reliably across all devices.
class NativeAdWidget extends StatefulWidget {
  final String? adUnitId;
  final EdgeInsetsGeometry? margin;
  final double? height;
  final bool matchFeedCardStyle;

  const NativeAdWidget({
    super.key,
    this.adUnitId,
    this.margin,
    this.height,
    this.matchFeedCardStyle = true,
  });

  @override
  State<NativeAdWidget> createState() => _NativeAdWidgetState();
}

class _NativeAdWidgetState extends State<NativeAdWidget>
    with AutomaticKeepAliveClientMixin {
  static const int _maxRetryAttempts = 2;

  NativeAd? _nativeAd;
  bool _isAdLoaded = false;
  bool _isLoading = false;
  bool _adFailedToLoad = false;
  bool _usingBuiltInTemplate = false;
  bool? _loadedForDarkTheme;
  int _retryAttempt = 0;
  Timer? _retryTimer;

  // Keep alive BOTH while loading and once loaded so ListView.builder never
  // disposes a feed Native Ad slot mid-load during scrolling.
  @override
  bool get wantKeepAlive => _isAdLoaded || _isLoading;

  @override
  void initState() {
    super.initState();
    ThemeService.themeModeNotifier.addListener(_onThemeChanged);
    AdFreeService.adFreeUntilNotifier.addListener(_onAdFreeChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _loadNativeAd();
      }
    });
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

  NativeTemplateStyle _buildTemplateStyle(bool isDark) {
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

  Future<void> _loadNativeAd({bool useBuiltInTemplate = false}) async {
    if (!AdMobConfig.isSupportedPlatform ||
        AdFreeService().isAdFree ||
        _isLoading) {
      return;
    }

    _isLoading = true;
    updateKeepAlive();

    final bool sdkReady = await AdMobConfig.ensureInitialized();
    if (!sdkReady || !mounted || AdFreeService().isAdFree) {
      _isLoading = false;
      updateKeepAlive();
      if (!sdkReady && mounted) {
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
        if (!mounted) {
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
        if (!mounted) return;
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
              nativeTemplateStyle: _buildTemplateStyle(isDark),
              nativeAdOptions: NativeAdOptions(
                adChoicesPlacement: AdChoicesPlacement.topRightCorner,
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
      if (!mounted) return;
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
    if (!mounted || AdFreeService().isAdFree) return;
    if (_retryAttempt >= _maxRetryAttempts) return;
    _retryAttempt++;
    final int delaySeconds = _retryAttempt == 1 ? 2 : 6;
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
    ThemeService.themeModeNotifier.removeListener(_onThemeChanged);
    AdFreeService.adFreeUntilNotifier.removeListener(_onAdFreeChanged);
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
              child: AdWidget(ad: _nativeAd!),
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
            child: AdWidget(ad: _nativeAd!),
          );
        }

        return AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          clipBehavior: Clip.hardEdge,
          child: content,
        );
      },
    );
  }
}
