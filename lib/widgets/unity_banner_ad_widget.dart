import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../config/unity_ads_config.dart';
import '../services/ad_free_service.dart';
import '../services/theme_service.dart';
import '../services/unity_ads_service.dart';

/// Displays a Unity Ads Android Banner (`BP_Banner_Android`) via a native
/// Android `PlatformView`, with clean padding, clipping/overflow protection,
/// text-scaling isolation, and zero-height collapse when unloaded, Ad-Free,
/// keyboard-open, or failed.
class UnityBannerAdWidget extends StatefulWidget {
  final String placementId;
  final int width;
  final int height;
  final bool showTopDivider;
  final bool respectBottomSafeArea;
  final double horizontalPadding;
  final double verticalPadding;
  final void Function(String placementId)? onLoaded;
  final void Function(String placementId, String errorCode, String message)?
      onFailed;
  final void Function(String placementId)? onClicked;
  final void Function(String placementId)? onLeftApplication;
  final VoidCallback? onDisposed;

  const UnityBannerAdWidget({
    super.key,
    this.placementId = UnityAdsConfig.bannerPlacementId,
    this.width = UnityAdsConfig.bannerWidth,
    this.height = UnityAdsConfig.bannerHeight,
    this.showTopDivider = false,
    this.respectBottomSafeArea = false,
    this.horizontalPadding = 12.0,
    this.verticalPadding = 6.0,
    this.onLoaded,
    this.onFailed,
    this.onClicked,
    this.onLeftApplication,
    this.onDisposed,
  });

  @override
  State<UnityBannerAdWidget> createState() => _UnityBannerAdWidgetState();
}

class _UnityBannerAdWidgetState extends State<UnityBannerAdWidget> {
  int? _platformViewId;
  bool _sdkReady = false;
  bool _isLoaded = false;
  bool _hasFailed = false;

  @override
  void initState() {
    super.initState();
    _ensureSdkReady();
  }

  Future<void> _ensureSdkReady() async {
    if (!UnityAdsConfig.isSupportedPlatform || AdFreeService().isAdFree) return;
    final ok = await UnityAdsService.instance.initialize();
    if (!mounted) return;
    if (ok) {
      setState(() => _sdkReady = true);
    } else {
      setState(() => _hasFailed = true);
      widget.onFailed?.call(
        widget.placementId,
        'INIT_FAILED',
        'Unity Ads SDK failed to initialize for banner.',
      );
    }
  }

  void _onPlatformViewCreated(int viewId) {
    _platformViewId = viewId;
    UnityAdsService.instance.registerBannerCallbacks(
      viewId,
      UnityBannerAdCallbacks(
        onLoaded: (placementId) {
          if (!mounted) return;
          setState(() {
            _isLoaded = true;
            _hasFailed = false;
          });
          widget.onLoaded?.call(placementId);
        },
        onFailed: (placementId, errorCode, message) {
          if (!mounted) return;
          setState(() {
            _isLoaded = false;
            _hasFailed = true;
          });
          widget.onFailed?.call(placementId, errorCode, message);
        },
        onClicked: (placementId) {
          widget.onClicked?.call(placementId);
        },
        onLeftApplication: (placementId) {
          widget.onLeftApplication?.call(placementId);
        },
        onDisposed: (_) {
          widget.onDisposed?.call();
        },
      ),
    );
  }

  @override
  void dispose() {
    final viewId = _platformViewId;
    _platformViewId = null;
    if (viewId != null) {
      UnityAdsService.instance.disposeBanner(
        viewId,
        placementId: widget.placementId,
      );
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!UnityAdsConfig.isSupportedPlatform || !_sdkReady || _hasFailed) {
      return const SizedBox.shrink();
    }

    final bool keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;

    return ValueListenableBuilder<DateTime?>(
      valueListenable: AdFreeService.adFreeUntilNotifier,
      builder: (context, _, __) {
        if (AdFreeService().isAdFree) {
          return const SizedBox.shrink();
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final double rawMaxWidth = constraints.maxWidth.isFinite &&
                    constraints.maxWidth > 0
                ? constraints.maxWidth
                : MediaQuery.sizeOf(context).width;
            final double contentMaxWidth =
                (rawMaxWidth - (widget.horizontalPadding * 2))
                    .clamp(0.0, rawMaxWidth);
            final double bannerWidth = widget.width.toDouble() <= contentMaxWidth
                ? widget.width.toDouble()
                : contentMaxWidth;
            final double bannerHeight = widget.height.toDouble().clamp(50.0, 120.0);

            final Widget platformView = MediaQuery.withNoTextScaling(
              child: SizedBox(
                width: bannerWidth,
                height: bannerHeight,
                child: AndroidView(
                  viewType: UnityAdsConfig.bannerViewType,
                  creationParams: <String, dynamic>{
                    'placementId': widget.placementId,
                    'width': bannerWidth.floor().clamp(1, widget.width),
                    'height': bannerHeight.floor().clamp(50, widget.height),
                  },
                  creationParamsCodec: const StandardMessageCodec(),
                  onPlatformViewCreated: _onPlatformViewCreated,
                ),
              ),
            );

            final double topBorderWidth = widget.showTopDivider ? 0.75 : 0.0;
            final double containerHeight = _isLoaded
                ? (bannerHeight + (widget.verticalPadding * 2) + topBorderWidth)
                : 0.0;

            // Keep AndroidView in one stable tree position so it is never
            // recreated when transitioning from loading -> loaded, while
            // collapsing to exact zero height until the banner is ready.
            final Widget bannerContent = Container(
              width: double.infinity,
              height: containerHeight,
              padding: _isLoaded
                  ? EdgeInsets.symmetric(
                      horizontal: widget.horizontalPadding,
                      vertical: widget.verticalPadding,
                    )
                  : EdgeInsets.zero,
              decoration: _isLoaded
                  ? BoxDecoration(
                      color: ThemeService.bottomNavBg,
                      border: widget.showTopDivider
                          ? Border(
                              top: BorderSide(
                                color: ThemeService.bottomNavBorder,
                                width: topBorderWidth,
                              ),
                            )
                          : null,
                    )
                  : null,
              alignment: Alignment.center,
              child: SizedBox(
                width: _isLoaded ? bannerWidth : double.infinity,
                height: _isLoaded ? bannerHeight : 0.0,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(_isLoaded ? 6 : 0),
                  child: OverflowBox(
                    alignment: Alignment.center,
                    minWidth: 0,
                    maxWidth: bannerWidth,
                    minHeight: 0,
                    maxHeight: bannerHeight,
                    child: IgnorePointer(
                      ignoring: !_isLoaded,
                      child: Opacity(
                        opacity: _isLoaded ? 1.0 : 0.0,
                        child: platformView,
                      ),
                    ),
                  ),
                ),
              ),
            );

            final Widget wrapped = widget.respectBottomSafeArea
                ? SafeArea(top: false, bottom: _isLoaded, child: bannerContent)
                : bannerContent;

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
