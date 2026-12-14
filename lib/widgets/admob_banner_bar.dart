import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../config/admob_config.dart';
import '../services/ad_free_service.dart';
import '../services/theme_service.dart';

/// Compact anchored adaptive Google AdMob Banner pinned cleanly at the bottom
/// of main screens (above the bottom navigation bar when present).
///
/// - Uses [AdMobConfig.bannerAdUnitId] (official Google Test Adaptive Banner ID).
/// - Collapses cleanly to zero height if loading fails, before load completes,
///   while the software keyboard is open, or while Ad-Free is active.
class AdMobBannerBar extends StatefulWidget {
  final String? adUnitId;
  final bool showTopDivider;
  final bool respectBottomSafeArea;

  const AdMobBannerBar({
    super.key,
    this.adUnitId,
    this.showTopDivider = true,
    this.respectBottomSafeArea = false,
  });

  @override
  State<AdMobBannerBar> createState() => _AdMobBannerBarState();
}

class _AdMobBannerBarState extends State<AdMobBannerBar> {
  BannerAd? _bannerAd;
  AdSize? _adSize;
  bool _isLoaded = false;
  bool _isLoading = false;
  int? _loadedWidth;

  @override
  void initState() {
    super.initState();
    AdFreeService.adFreeUntilNotifier.addListener(_onAdFreeChanged);
  }

  void _onAdFreeChanged() {
    if (!mounted) return;
    if (AdFreeService().isAdFree) {
      _disposeBanner();
      setState(() {});
    } else if (_bannerAd == null && !_isLoading) {
      _maybeLoadAdaptiveBanner();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _maybeLoadAdaptiveBanner();
  }

  Future<void> _maybeLoadAdaptiveBanner() async {
    if (!AdMobConfig.isSupportedPlatform || AdFreeService().isAdFree) {
      return;
    }

    final int availableWidth = MediaQuery.sizeOf(context).width.truncate();
    if (availableWidth <= 0) return;

    if (_isLoading) return;
    if (_bannerAd != null &&
        _loadedWidth != null &&
        (_loadedWidth! - availableWidth).abs() < 24) {
      return;
    }

    _isLoading = true;
    _loadedWidth = availableWidth;

    try {
      final bool sdkReady = await AdMobConfig.ensureInitialized();
      if (!sdkReady || !mounted || AdFreeService().isAdFree) {
        _isLoading = false;
        _loadedWidth = null;
        return;
      }

      final AnchoredAdaptiveBannerAdSize? adaptiveSize =
          await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(
        availableWidth,
      );
      final AdSize resolvedSize = adaptiveSize ?? AdSize.banner;

      if (!mounted || AdFreeService().isAdFree) {
        _isLoading = false;
        return;
      }

      final previousAd = _bannerAd;
      _bannerAd = null;
      _isLoaded = false;
      previousAd?.dispose();

      final ad = BannerAd(
        adUnitId: widget.adUnitId ?? AdMobConfig.bannerAdUnitId,
        size: resolvedSize,
        request: const AdRequest(),
        listener: BannerAdListener(
          onAdLoaded: (Ad loadedAd) {
            _isLoading = false;
            if (!mounted) {
              loadedAd.dispose();
              return;
            }
            setState(() {
              _bannerAd = loadedAd as BannerAd;
              _adSize = resolvedSize;
              _isLoaded = true;
            });
          },
          onAdFailedToLoad: (Ad failedAd, LoadAdError error) {
            debugPrint('[AdMobBannerBar] Banner failed to load: $error');
            _isLoading = false;
            _loadedWidth = null;
            failedAd.dispose();
            if (!mounted) return;
            setState(() {
              _bannerAd = null;
              _adSize = null;
              _isLoaded = false;
            });
          },
        ),
      );

      await ad.load();
    } catch (e) {
      _isLoading = false;
      _loadedWidth = null;
      debugPrint('[AdMobBannerBar] Adaptive banner load exception: $e');
      if (mounted) {
        setState(() {
          _bannerAd = null;
          _adSize = null;
          _isLoaded = false;
        });
      }
    }
  }

  void _disposeBanner() {
    _bannerAd?.dispose();
    _bannerAd = null;
    _adSize = null;
    _isLoaded = false;
    _isLoading = false;
  }

  @override
  void dispose() {
    AdFreeService.adFreeUntilNotifier.removeListener(_onAdFreeChanged);
    _disposeBanner();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!AdMobConfig.isSupportedPlatform) {
      return const SizedBox.shrink();
    }

    // Hide cleanly when keyboard is open so inputs are never crowded or overlapped.
    final bool keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (keyboardVisible) {
      return const SizedBox.shrink();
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

        final Widget bannerContent = Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: ThemeService.bottomNavBg,
            border: widget.showTopDivider
                ? Border(
                    top: BorderSide(
                      color: ThemeService.bottomNavBorder,
                      width: 0.75,
                    ),
                  )
                : null,
          ),
          alignment: Alignment.center,
          child: SizedBox(
            width: _adSize!.width.toDouble(),
            height: _adSize!.height.toDouble(),
            child: AdWidget(ad: _bannerAd!),
          ),
        );

        if (widget.respectBottomSafeArea) {
          return SafeArea(
            top: false,
            child: bannerContent,
          );
        }
        return bannerContent;
      },
    );
  }
}
