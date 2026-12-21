import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../config/admob_config.dart';
import '../config/banner_mediation_config.dart';
import '../services/ad_free_service.dart';
import '../services/dual_ad_manager.dart';
import '../services/theme_service.dart';
import '../services/unity_ads_service.dart';
import 'unity_banner_ad_widget.dart';

/// Slot layout & lifecycle context passed to every registered banner network
/// adapter so all networks share identical padding, clipping, and collapse rules.
class BannerNetworkSlotContext {
  final BannerNetworkEntry entry;
  final bool showTopDivider;
  final bool respectBottomSafeArea;
  final double horizontalPadding;
  final double verticalPadding;
  final VoidCallback onLoaded;
  final void Function(String reason) onFailed;

  const BannerNetworkSlotContext({
    required this.entry,
    required this.showTopDivider,
    required this.respectBottomSafeArea,
    required this.horizontalPadding,
    required this.verticalPadding,
    required this.onLoaded,
    required this.onFailed,
  });
}

/// Builder signature for plugging a banner ad network into the mediation bar.
typedef BannerNetworkWidgetBuilder = Widget Function(
  BuildContext context,
  BannerNetworkSlotContext slot,
);

/// Registry mapping [BannerNetworkEntry.networkKey] -> banner widget adapter.
///
/// Ships with `admob` and `unity` registered. Future networks (`network_3`,
/// `network_4`) can be registered here without modifying any screen layouts.
class BannerNetworkRegistry {
  BannerNetworkRegistry._();

  static final Map<String, BannerNetworkWidgetBuilder> _adapters =
      <String, BannerNetworkWidgetBuilder>{
    BannerNetworkKeys.admob: _buildAdMobSlot,
    BannerNetworkKeys.unity: _buildUnitySlot,
  };

  /// Registers or overrides a banner adapter for [networkKey].
  static void register(
    String networkKey,
    BannerNetworkWidgetBuilder builder,
  ) {
    _adapters[networkKey] = builder;
  }

  /// Returns true when an adapter widget builder exists for [networkKey].
  static bool hasAdapter(String networkKey) => _adapters.containsKey(networkKey);

  static BannerNetworkWidgetBuilder? adapterFor(String networkKey) =>
      _adapters[networkKey];

  static Widget _buildAdMobSlot(
    BuildContext context,
    BannerNetworkSlotContext slot,
  ) {
    return _AdMobWaterfallBannerSlot(slot: slot);
  }

  static Widget _buildUnitySlot(
    BuildContext context,
    BannerNetworkSlotContext slot,
  ) {
    return UnityBannerAdWidget(
      placementId: slot.entry.placementId,
      width: slot.entry.bannerWidth,
      height: slot.entry.bannerHeight,
      showTopDivider: slot.showTopDivider,
      respectBottomSafeArea: slot.respectBottomSafeArea,
      horizontalPadding: slot.horizontalPadding,
      verticalPadding: slot.verticalPadding,
      onLoaded: (_) => slot.onLoaded(),
      onFailed: (_, code, message) => slot.onFailed('$code: $message'),
    );
  }
}

/// Multi-network eCPM waterfall banner bar.
///
/// - Resolves enabled networks from [BannerMediationConfig.getPrioritizedNetworks]
///   ordered from highest expected eCPM to lowest.
/// - Tries only ONE active network at a time so banners or labels never stack
///   or overlap.
/// - On load failure, no-fill, or timeout, advances cleanly to the next
///   available network in priority order.
/// - Collapses cleanly to zero height (`SizedBox.shrink()`) when no network
///   fills, during Ad-Free mode, or while the keyboard is open, and retries
///   with bounded backoff.
class MultiNetworkBannerBar extends StatefulWidget {
  final String? admobUnitIdOverride;
  final bool showTopDivider;
  final bool respectBottomSafeArea;
  final double horizontalPadding;
  final double verticalPadding;

  const MultiNetworkBannerBar({
    super.key,
    this.admobUnitIdOverride,
    this.showTopDivider = true,
    this.respectBottomSafeArea = false,
    this.horizontalPadding = 12.0,
    this.verticalPadding = 6.0,
  });

  @override
  State<MultiNetworkBannerBar> createState() => _MultiNetworkBannerBarState();
}

class _MultiNetworkBannerBarState extends State<MultiNetworkBannerBar>
    with WidgetsBindingObserver {
  static const int _maxWaterfallCycles = 4;
  static const List<int> _cycleBackoffSeconds = <int>[15, 30, 60, 90];

  List<BannerNetworkEntry> _waterfall = const <BannerNetworkEntry>[];
  int _activeIndex = 0;
  int _cycleGeneration = 0;
  int _completedCycles = 0;
  bool _hasActiveFill = false;
  bool _waterfallExhausted = false;

  Timer? _attemptTimeoutTimer;
  Timer? _retryCycleTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AdFreeService.adFreeUntilNotifier.addListener(_onAdFreeChanged);
    _startWaterfallCycle(resetBackoff: true);
  }

  @override
  void didUpdateWidget(covariant MultiNetworkBannerBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.admobUnitIdOverride != widget.admobUnitIdOverride) {
      _startWaterfallCycle(resetBackoff: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        !_hasActiveFill &&
        _waterfallExhausted &&
        !AdFreeService().isAdFree) {
      _startWaterfallCycle(resetBackoff: true);
    }
  }

  void _onAdFreeChanged() {
    if (!mounted) return;
    if (AdFreeService().isAdFree) {
      _cancelTimers();
      setState(() {
        _hasActiveFill = false;
        _waterfallExhausted = true;
      });
    } else if (!_hasActiveFill) {
      _startWaterfallCycle(resetBackoff: true);
    }
  }

  void _cancelTimers() {
    _attemptTimeoutTimer?.cancel();
    _attemptTimeoutTimer = null;
    _retryCycleTimer?.cancel();
    _retryCycleTimer = null;
  }

  void _startWaterfallCycle({required bool resetBackoff}) {
    _cancelTimers();
    if (resetBackoff) {
      _completedCycles = 0;
    }

    final prioritized = BannerMediationConfig.getPrioritizedNetworks(
      admobUnitIdOverride: widget.admobUnitIdOverride,
    ).where((entry) => BannerNetworkRegistry.hasAdapter(entry.networkKey)).toList();

    // When AdMob is currently in unfilled/unverified cooldown and Unity Ads is
    // available, promote Unity to index 0 for zero-delay display while keeping
    // AdMob in the list as fallback. Once cooldown expires, AdMob returns to #1.
    if (prioritized.length > 1 &&
        prioritized.first.networkKey == BannerNetworkKeys.admob &&
        DualAdManager.instance.isAdMobInCooldown(AdFormatType.banner)) {
      final unityIdx = prioritized
          .indexWhere((e) => e.networkKey == BannerNetworkKeys.unity);
      if (unityIdx > 0) {
        final unityEntry = prioritized.removeAt(unityIdx);
        prioritized.insert(0, unityEntry);
        DualAdManager.logEvent(
          network: 'UnityAds',
          placementId: unityEntry.placementId,
          event: 'banner_instant_select_admob_cooldown',
          slot: 'bottom_banner',
          extra: 'preloaded=${UnityAdsService.instance.hasPreloadedBanner()}',
        );
      }
    }

    _waterfall = prioritized;
    _activeIndex = 0;
    _cycleGeneration++;
    _hasActiveFill = false;
    _waterfallExhausted = prioritized.isEmpty || AdFreeService().isAdFree;

    if (!_waterfallExhausted) {
      _armAttemptTimeout(_cycleGeneration, _activeIndex);
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _armAttemptTimeout(int expectedGen, int expectedIndex) {
    _attemptTimeoutTimer?.cancel();
    _attemptTimeoutTimer = Timer(
      BannerMediationConfig.perNetworkLoadTimeout,
      () {
        if (!mounted) return;
        if (_cycleGeneration != expectedGen ||
            _activeIndex != expectedIndex ||
            _hasActiveFill ||
            _waterfallExhausted) {
          return;
        }
        final entry = _waterfall[expectedIndex];
        if (entry.networkKey == BannerNetworkKeys.admob) {
          DualAdManager.instance.recordAdMobFailure(
            AdFormatType.banner,
            placementId: entry.placementId,
            errorCode: 'TIMEOUT',
            message: 'Banner load timed out; falling back to Unity Ads',
            slot: 'bottom_banner',
          );
        } else {
          DualAdManager.logEvent(
            network: entry.displayName,
            placementId: entry.placementId,
            event: 'load_timeout',
            slot: 'bottom_banner',
            errorCode: 'TIMEOUT',
          );
        }
        _advanceWaterfall(expectedGen, expectedIndex);
      },
    );
  }

  void _handleNetworkLoaded(int expectedGen, int expectedIndex) {
    if (!mounted) return;
    if (_cycleGeneration != expectedGen || _activeIndex != expectedIndex) {
      return;
    }
    _attemptTimeoutTimer?.cancel();
    _attemptTimeoutTimer = null;
    _retryCycleTimer?.cancel();
    _retryCycleTimer = null;
    _completedCycles = 0;

    if (!_hasActiveFill) {
      final entry = _waterfall[expectedIndex];
      if (entry.networkKey == BannerNetworkKeys.admob) {
        DualAdManager.instance.recordAdMobSuccess(
          AdFormatType.banner,
          placementId: entry.placementId,
          slot: 'bottom_banner',
          event: 'banner_show',
        );
      } else {
        DualAdManager.instance.recordUnityEvent(
          AdFormatType.banner,
          placementId: entry.placementId,
          event: 'banner_show',
          slot: 'bottom_banner',
          extra: 'eCPM=${entry.expectedEcpm.toStringAsFixed(2)}',
        );
      }
      setState(() {
        _hasActiveFill = true;
        _waterfallExhausted = false;
      });
    }
  }

  void _handleNetworkFailed(
    int expectedGen,
    int expectedIndex,
    String reason,
  ) {
    if (!mounted) return;
    if (_cycleGeneration != expectedGen || _activeIndex != expectedIndex) {
      return;
    }
    final entry = _waterfall[expectedIndex];
    if (entry.networkKey == BannerNetworkKeys.admob) {
      final codeMatch = RegExp(r'AdMob error (\d+)').firstMatch(reason);
      final errorCode = codeMatch?.group(1) ?? 'BANNER_FAILED';
      DualAdManager.instance.recordAdMobFailure(
        AdFormatType.banner,
        placementId: entry.placementId,
        errorCode: errorCode,
        message: reason,
        slot: 'bottom_banner',
      );
    } else {
      DualAdManager.instance.recordUnityEvent(
        AdFormatType.banner,
        placementId: entry.placementId,
        event: 'banner_failed',
        slot: 'bottom_banner',
        errorCode: 'BANNER_FAILED',
        message: reason,
      );
    }
    _advanceWaterfall(expectedGen, expectedIndex);
  }

  void _advanceWaterfall(int expectedGen, int expectedIndex) {
    if (!mounted) return;
    if (_cycleGeneration != expectedGen || _activeIndex != expectedIndex) {
      return;
    }
    _attemptTimeoutTimer?.cancel();
    _attemptTimeoutTimer = null;

    final int nextIndex = expectedIndex + 1;
    if (nextIndex < _waterfall.length) {
      setState(() {
        _activeIndex = nextIndex;
        _hasActiveFill = false;
        _waterfallExhausted = false;
      });
      _armAttemptTimeout(expectedGen, nextIndex);
      return;
    }

    // All configured networks in this waterfall cycle failed / had no fill:
    // collapse cleanly to zero height and schedule bounded retry cycle.
    setState(() {
      _hasActiveFill = false;
      _waterfallExhausted = true;
    });
    _scheduleNextCycle();
  }

  void _scheduleNextCycle() {
    if (!mounted || AdFreeService().isAdFree) return;
    if (_completedCycles >= _maxWaterfallCycles) return;

    final int delayIndex =
        _completedCycles.clamp(0, _cycleBackoffSeconds.length - 1);
    final int delaySeconds = _cycleBackoffSeconds[delayIndex];
    _completedCycles++;

    _retryCycleTimer?.cancel();
    _retryCycleTimer = Timer(Duration(seconds: delaySeconds), () {
      if (!mounted || AdFreeService().isAdFree || _hasActiveFill) return;
      _startWaterfallCycle(resetBackoff: false);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AdFreeService.adFreeUntilNotifier.removeListener(_onAdFreeChanged);
    _cancelTimers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<DateTime?>(
      valueListenable: AdFreeService.adFreeUntilNotifier,
      builder: (context, _, __) {
        if (AdFreeService().isAdFree ||
            _waterfallExhausted ||
            _waterfall.isEmpty ||
            _activeIndex < 0 ||
            _activeIndex >= _waterfall.length) {
          return const SizedBox.shrink();
        }

        final entry = _waterfall[_activeIndex];
        final adapter = BannerNetworkRegistry.adapterFor(entry.networkKey);
        if (adapter == null) {
          return const SizedBox.shrink();
        }

        final int gen = _cycleGeneration;
        final int idx = _activeIndex;

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            KeyedSubtree(
              key: ValueKey<String>(
                'banner_waterfall_${entry.networkKey}_${idx}_$gen',
              ),
              child: adapter(
                context,
                BannerNetworkSlotContext(
                  entry: entry,
                  showTopDivider: widget.showTopDivider,
                  respectBottomSafeArea: widget.respectBottomSafeArea,
                  horizontalPadding: widget.horizontalPadding,
                  verticalPadding: widget.verticalPadding,
                  onLoaded: () => _handleNetworkLoaded(gen, idx),
                  onFailed: (reason) => _handleNetworkFailed(gen, idx, reason),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Single-attempt AdMob banner adapter used inside [MultiNetworkBannerBar].
///
/// Uses mobile-safe `320x50` sizing on portrait phones (preventing oversized
/// `468x60` test banners from clipping or causing badge/text overlap), padded
/// container spacing, `ClipRRect`, and `MediaQuery.withNoTextScaling`.
class _AdMobWaterfallBannerSlot extends StatefulWidget {
  final BannerNetworkSlotContext slot;

  const _AdMobWaterfallBannerSlot({required this.slot});

  @override
  State<_AdMobWaterfallBannerSlot> createState() =>
      _AdMobWaterfallBannerSlotState();
}

class _AdMobWaterfallBannerSlotState extends State<_AdMobWaterfallBannerSlot> {
  static const double _tabletWidthThreshold = 600.0;

  BannerAd? _bannerAd;
  AdSize? _adSize;
  bool _isLoaded = false;
  bool _isLoading = false;
  bool _loadScheduled = false;
  bool _failedReported = false;
  int? _loadedWidth;

  void _scheduleLoad(int availableWidth) {
    if (!AdMobConfig.isSupportedPlatform || AdFreeService().isAdFree) return;
    if (availableWidth <= 0 || _isLoading || _loadScheduled || _failedReported) {
      return;
    }
    if (_bannerAd != null &&
        _loadedWidth != null &&
        (_loadedWidth! - availableWidth).abs() < 24) {
      return;
    }

    _loadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadScheduled = false;
      if (!mounted) return;
      _loadBanner(availableWidth);
    });
  }

  Future<void> _loadBanner(int availableWidth) async {
    if (!AdMobConfig.isSupportedPlatform || AdFreeService().isAdFree) {
      _reportFailed('UNSUPPORTED_OR_AD_FREE');
      return;
    }
    if (availableWidth <= 0 || _isLoading) return;

    _isLoading = true;
    _loadedWidth = availableWidth;

    try {
      final bool sdkReady = await AdMobConfig.ensureInitialized();
      if (!sdkReady || !mounted || AdFreeService().isAdFree) {
        _isLoading = false;
        if (!sdkReady) {
          _reportFailed('ADMOB_SDK_NOT_READY');
        }
        return;
      }

      final int paddedWidth =
          (availableWidth - (widget.slot.horizontalPadding * 2).round())
              .clamp(0, availableWidth);
      final bool isPhoneViewport = availableWidth < _tabletWidthThreshold;

      AdSize resolvedSize = AdSize.banner;
      if ((!isPhoneViewport || paddedWidth < AdSize.banner.width) &&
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
        } catch (_) {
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

      final ad = BannerAd(
        adUnitId: widget.slot.entry.placementId,
        size: resolvedSize,
        request: const AdRequest(),
        listener: BannerAdListener(
          onAdLoaded: (Ad loadedAd) async {
            _isLoading = false;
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
            widget.slot.onLoaded();
          },
          onAdFailedToLoad: (Ad failedAd, LoadAdError error) {
            _isLoading = false;
            failedAd.dispose();
            if (!mounted) return;
            setState(() {
              _bannerAd = null;
              _adSize = null;
              _isLoaded = false;
            });
            _reportFailed('AdMob error ${error.code}: ${error.message}');
          },
        ),
      );

      await ad.load();
    } catch (e) {
      _isLoading = false;
      if (!mounted) return;
      setState(() {
        _bannerAd = null;
        _adSize = null;
        _isLoaded = false;
      });
      _reportFailed('AdMob exception: $e');
    }
  }

  void _reportFailed(String reason) {
    if (_failedReported) return;
    _failedReported = true;
    widget.slot.onFailed(reason);
  }

  @override
  void dispose() {
    _bannerAd?.dispose();
    _bannerAd = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!AdMobConfig.isSupportedPlatform || AdFreeService().isAdFree) {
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

        final bool needsInitialLoad =
            !_isLoaded && !_isLoading && !_failedReported;
        final bool needsWidthReload = _isLoaded &&
            _loadedWidth != null &&
            (_loadedWidth! - availableWidth).abs() >= 24;

        if (availableWidth > 0 && (needsInitialLoad || needsWidthReload)) {
          _scheduleLoad(availableWidth);
        }

        if (!_isLoaded || _bannerAd == null || _adSize == null) {
          return const SizedBox.shrink();
        }

        final double contentMaxWidth =
            (rawMaxWidth - (widget.slot.horizontalPadding * 2))
                .clamp(0.0, rawMaxWidth);
        final double bannerWidth = _adSize!.width.toDouble() <= contentMaxWidth
            ? _adSize!.width.toDouble()
            : contentMaxWidth;
        final double bannerHeight =
            _adSize!.height.toDouble().clamp(50.0, 120.0);
        final double topBorderWidth = widget.slot.showTopDivider ? 0.75 : 0.0;

        final double containerHeight =
            bannerHeight + (widget.slot.verticalPadding * 2) + topBorderWidth;

        final Widget bannerContent = Container(
          width: double.infinity,
          height: containerHeight,
          padding: EdgeInsets.symmetric(
            horizontal: widget.slot.horizontalPadding,
            vertical: widget.slot.verticalPadding,
          ),
          decoration: BoxDecoration(
            color: ThemeService.bottomNavBg,
            border: widget.slot.showTopDivider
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

        final Widget wrapped = widget.slot.respectBottomSafeArea
            ? SafeArea(top: false, child: bannerContent)
            : bannerContent;

        return Offstage(
          offstage: keyboardVisible,
          child: wrapped,
        );
      },
    );
  }
}
