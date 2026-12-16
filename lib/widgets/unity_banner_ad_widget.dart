import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../config/unity_ads_config.dart';
import '../services/unity_ads_service.dart';

/// Displays a Unity Ads Android Banner (`BP_Banner_Android`) via a native
/// Android `PlatformView`, collapsing cleanly to zero height on unsupported
/// platforms or when the banner fails to load.
class UnityBannerAdWidget extends StatefulWidget {
  final String placementId;
  final int width;
  final int height;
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
    if (!UnityAdsConfig.isSupportedPlatform) return;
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

    return Center(
      child: SizedBox(
        width: widget.width.toDouble(),
        height: _isLoaded ? widget.height.toDouble() : 1,
        child: Opacity(
          opacity: _isLoaded ? 1.0 : 0.0,
          child: AndroidView(
            viewType: UnityAdsConfig.bannerViewType,
            creationParams: <String, dynamic>{
              'placementId': widget.placementId,
              'width': widget.width,
              'height': widget.height,
            },
            creationParamsCodec: const StandardMessageCodec(),
            onPlatformViewCreated: _onPlatformViewCreated,
          ),
        ),
      ),
    );
  }
}
