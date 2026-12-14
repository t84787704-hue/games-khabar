import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../config/admob_config.dart';
import '../services/ad_free_service.dart';
import '../services/theme_service.dart';

/// Feed-native Google AdMob card that blends seamlessly with Gamers ID feed
/// posts and collapses cleanly to zero height while loading, on load failure,
/// or while Ad-Free is active.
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
  NativeAd? _nativeAd;
  bool _isAdLoaded = false;
  bool _isLoading = false;
  bool _adFailedToLoad = false;
  bool? _loadedForDarkTheme;

  @override
  bool get wantKeepAlive => _isAdLoaded;

  @override
  void initState() {
    super.initState();
    ThemeService.themeModeNotifier.addListener(_onThemeChanged);
    AdFreeService.adFreeUntilNotifier.addListener(_onAdFreeChanged);
    _loadNativeAd();
  }

  void _onThemeChanged() {
    if (!mounted) return;
    final currentDark = ThemeService.isDarkMode;
    if (_loadedForDarkTheme != null && _loadedForDarkTheme != currentDark) {
      _disposeAd();
      _loadNativeAd();
    }
  }

  void _onAdFreeChanged() {
    if (!mounted) return;
    if (AdFreeService().isAdFree) {
      _disposeAd();
      setState(() {});
    } else if (_nativeAd == null && !_adFailedToLoad) {
      _loadNativeAd();
    }
  }

  Future<void> _loadNativeAd() async {
    if (!AdMobConfig.isSupportedPlatform ||
        AdFreeService().isAdFree ||
        _isLoading) {
      return;
    }

    _isLoading = true;
    final bool sdkReady = await AdMobConfig.ensureInitialized();
    if (!sdkReady || !mounted || AdFreeService().isAdFree) {
      _isLoading = false;
      return;
    }

    final bool isDark = ThemeService.isDarkMode;
    _loadedForDarkTheme = isDark;

    try {
      final ad = NativeAd(
        adUnitId: widget.adUnitId ?? AdMobConfig.nativeAdUnitId,
        factoryId: 'listTile',
        customOptions: <String, Object>{'isDark': isDark},
        request: const AdRequest(),
        nativeAdOptions: NativeAdOptions(
          adChoicesPlacement: AdChoicesPlacement.topRightCorner,
        ),
        listener: NativeAdListener(
          onAdLoaded: (Ad loadedAd) {
            _isLoading = false;
            if (!mounted) {
              loadedAd.dispose();
              return;
            }
            setState(() {
              _isAdLoaded = true;
              _adFailedToLoad = false;
            });
            updateKeepAlive();
          },
          onAdFailedToLoad: (Ad failedAd, LoadAdError error) {
            _isLoading = false;
            debugPrint('[NativeAdWidget] Native Ad failed to load: $error');
            failedAd.dispose();
            if (!mounted) return;
            setState(() {
              _nativeAd = null;
              _isAdLoaded = false;
              _adFailedToLoad = true;
            });
            updateKeepAlive();
          },
        ),
      );
      _nativeAd = ad;
      await ad.load();
    } catch (e) {
      _isLoading = false;
      debugPrint('[NativeAdWidget] Native Ad exception: $e');
      if (mounted) {
        setState(() {
          _nativeAd = null;
          _isAdLoaded = false;
          _adFailedToLoad = true;
        });
      }
    }
  }

  void _disposeAd() {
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

    if (!AdMobConfig.isSupportedPlatform ||
        AdFreeService().isAdFree ||
        _adFailedToLoad ||
        !_isAdLoaded ||
        _nativeAd == null) {
      return const SizedBox.shrink();
    }

    final double adHeight = widget.height ?? 320.0;

    if (widget.matchFeedCardStyle) {
      return Card(
        margin: widget.margin ?? const EdgeInsets.symmetric(vertical: 4, horizontal: 0),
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
    }

    return Container(
      margin: widget.margin ?? const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      height: adHeight,
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ThemeService.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: AdWidget(ad: _nativeAd!),
    );
  }
}
