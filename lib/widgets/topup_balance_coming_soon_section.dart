import 'dart:typed_data';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../constants/gamer_theme.dart';
import '../services/theme_service.dart';
import '../services/topup_provider_logo_service.dart';

class TopUpBalanceComingSoonSection extends StatefulWidget {
  final bool compact;

  const TopUpBalanceComingSoonSection({
    super.key,
    this.compact = false,
  });

  @override
  State<TopUpBalanceComingSoonSection> createState() =>
      _TopUpBalanceComingSoonSectionState();
}

class _TopUpBalanceComingSoonSectionState
    extends State<TopUpBalanceComingSoonSection> {
  @override
  void initState() {
    super.initState();
    TopUpProviderLogoService.instance.ensureLoaded();
  }

  void _showComingSoonTapNotice(BuildContext context, TopUpProviderInfo provider) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            '⏳ ${provider.name} Top-Up Balance is Coming Soon! Active rewards are currently PUBG Mobile (UC) & Free Fire (Diamonds) on the 1,500 PKR scale.',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w800,
              fontSize: 12.5,
            ),
          ),
          backgroundColor: const Color(0xFF0F172A),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: provider.brandColor.withOpacity(0.75)),
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    final Color amberBadgeColor =
        isDark ? const Color(0xFFFFB800) : const Color(0xFFB45309);

    return ValueListenableBuilder<Map<String, String>>(
      valueListenable: TopUpProviderLogoService.instance.logosNotifier,
      builder: (context, logosMap, _) {
        return Container(
          width: double.infinity,
          padding: EdgeInsets.all(widget.compact ? 12 : 16),
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: ThemeService.border,
              width: 1.2,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: amberBadgeColor.withOpacity(0.14),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: amberBadgeColor.withOpacity(0.45),
                      ),
                    ),
                    child: Icon(
                      Icons.phone_android_rounded,
                      color: amberBadgeColor,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Top-Up Balance',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: widget.compact ? 14 : 15.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Zong • Ufone • Telenor • JazzCash',
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: amberBadgeColor.withOpacity(0.16),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: amberBadgeColor.withOpacity(0.6),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.schedule_rounded,
                          size: 12,
                          color: amberBadgeColor,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'COMING SOON',
                          style: TextStyle(
                            color: amberBadgeColor,
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'Mobile network & wallet balance top-up for Pakistani providers is coming soon. Active claimable rewards are strictly PUBG Mobile (UC) and Free Fire (Diamonds) on the 1,500 PKR calculation.',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 14),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: TopUpProviderLogoService.providers.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: widget.compact ? 1.75 : 1.65,
                ),
                itemBuilder: (context, index) {
                  final provider = TopUpProviderLogoService.providers[index];
                  final String logoUrl = (logosMap[provider.key] ?? '').trim();
                  final Uint8List? memoryBytes =
                      TopUpProviderLogoService.instance.getMemoryBytes(provider.key);
                  return _buildProviderCard(
                    context: context,
                    provider: provider,
                    logoUrl: logoUrl,
                    memoryBytes: memoryBytes,
                    isDark: isDark,
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildProviderCard({
    required BuildContext context,
    required TopUpProviderInfo provider,
    required String logoUrl,
    required Uint8List? memoryBytes,
    required bool isDark,
  }) {
    final Color amberText =
        isDark ? const Color(0xFFFFB800) : const Color(0xFFB45309);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _showComingSoonTapNotice(context, provider),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
          decoration: BoxDecoration(
            color: ThemeService.cardSecondary,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: provider.brandColor.withOpacity(0.42),
              width: 1.15,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  TopUpProviderLogoBadge(
                    provider: provider,
                    logoUrl: logoUrl,
                    memoryBytes: memoryBytes,
                    size: 38,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          provider.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          provider.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: amberText.withOpacity(0.13),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: amberText.withOpacity(0.4),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.lock_clock_rounded,
                      size: 11.5,
                      color: amberText,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Coming Soon',
                      style: TextStyle(
                        color: amberText,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class TopUpProviderLogoBadge extends StatelessWidget {
  final TopUpProviderInfo provider;
  final String logoUrl;
  final Uint8List? memoryBytes;
  final double size;

  const TopUpProviderLogoBadge({
    super.key,
    required this.provider,
    required this.logoUrl,
    this.memoryBytes,
    this.size = 42,
  });

  @override
  Widget build(BuildContext context) {
    final bool hasMemoryBytes = memoryBytes != null && memoryBytes!.isNotEmpty;
    final bool hasNetworkUrl =
        logoUrl.isNotEmpty && !logoUrl.startsWith('data:image');

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: provider.brandColor.withOpacity(0.65),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: provider.brandColor.withOpacity(0.15),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8.5),
        child: hasMemoryBytes
            ? Image.memory(
                memoryBytes!,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => _buildFallbackLogo(),
              )
            : (hasNetworkUrl
                ? CachedNetworkImage(
                    imageUrl: logoUrl,
                    fit: BoxFit.contain,
                    placeholder: (_, __) => _buildFallbackLogo(),
                    errorWidget: (_, __, ___) => _buildFallbackLogo(),
                  )
                : _buildFallbackLogo()),
      ),
    );
  }

  Widget _buildFallbackLogo() {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            provider.brandColor,
            provider.secondaryColor,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          provider.shortMark,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w900,
            fontSize: 10,
            letterSpacing: 0.4,
          ),
        ),
      ),
    );
  }
}
