import 'package:flutter/material.dart';
import 'admob_banner_bar.dart';

/// Backwards-compatible wrapper around [AdMobBannerBar] so any existing
/// references use the centralized AdMob adaptive banner config and collapse
/// cleanly on load failure without empty gaps.
class GamingAdBanner extends StatelessWidget {
  const GamingAdBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return const AdMobBannerBar(
      showTopDivider: false,
      respectBottomSafeArea: false,
    );
  }
}
