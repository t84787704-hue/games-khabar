import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../services/theme_service.dart';
import '../../services/topup_provider_logo_service.dart';
import '../../widgets/topup_balance_coming_soon_section.dart';

class AdminTopUpLogosTab extends StatefulWidget {
  final ScrollController? scrollController;

  const AdminTopUpLogosTab({
    super.key,
    this.scrollController,
  });

  static Future<void> showAsModalSheet(BuildContext context) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: ThemeService.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.88,
        minChildSize: 0.55,
        maxChildSize: 0.95,
        builder: (_, scrollCtrl) => Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 10, 10),
              decoration: BoxDecoration(
                color: ThemeService.card,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(22),
                ),
                border: Border(
                  bottom: BorderSide(color: ThemeService.border),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.phone_android_rounded,
                    color: Color(0xFF00FF88),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Top-Up Providers Logo Manager',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 15,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.close_rounded,
                      color: ThemeService.textSecondary,
                    ),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            Expanded(
              child: AdminTopUpLogosTab(scrollController: scrollCtrl),
            ),
          ],
        ),
      ),
    );
  }

  @override
  State<AdminTopUpLogosTab> createState() => _AdminTopUpLogosTabState();
}

class _AdminTopUpLogosTabState extends State<AdminTopUpLogosTab> {
  final ImagePicker _picker = ImagePicker();
  final Set<String> _uploadingProviders = <String>{};
  bool _isRefreshing = false;

  @override
  void initState() {
    super.initState();
    TopUpProviderLogoService.instance.ensureLoaded(forceRefresh: true);
  }

  Future<void> _refreshLogos() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    try {
      await TopUpProviderLogoService.instance.ensureLoaded(forceRefresh: true);
    } finally {
      if (mounted) setState(() => _isRefreshing = false);
    }
  }

  Future<void> _pickAndUploadLogo(TopUpProviderInfo provider) async {
    if (_uploadingProviders.contains(provider.key)) return;
    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 600,
        maxHeight: 600,
        imageQuality: 85,
      );
      if (picked == null) return;

      setState(() => _uploadingProviders.add(provider.key));
      final Uint8List rawBytes = await picked.readAsBytes();
      await TopUpProviderLogoService.instance.uploadAndSaveProviderLogo(
        providerKey: provider.key,
        rawBytes: rawBytes,
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('✅ ${provider.name} logo uploaded and saved!'),
          backgroundColor: const Color(0xFF00FF88),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to upload ${provider.name} logo: $e'),
          backgroundColor: const Color(0xFFFF4655),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _uploadingProviders.remove(provider.key));
      }
    }
  }

  Future<void> _promptLogoUrlDialog(
    TopUpProviderInfo provider,
    String currentUrl,
  ) async {
    final String initialText =
        currentUrl.startsWith('data:image') ? '' : currentUrl;
    final controller = TextEditingController(text: initialText);

    final String? enteredUrl = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: provider.brandColor.withOpacity(0.6)),
        ),
        title: Row(
          children: [
            Icon(Icons.link_rounded, color: provider.brandColor, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${provider.name} Logo Image URL',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ],
        ),
        content: TextField(
          controller: controller,
          style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
          decoration: InputDecoration(
            labelText: 'Paste Direct Logo Image URL',
            hintText: 'https://example.com/${provider.key}-logo.png',
            filled: true,
            fillColor: ThemeService.cardSecondary,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: Text(
              'Cancel',
              style: TextStyle(color: ThemeService.textSecondary),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF00FF88),
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text(
              'Save Logo URL',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );

    if (enteredUrl == null) return;
    await TopUpProviderLogoService.instance.saveProviderLogoUrl(
      providerKey: provider.key,
      logoUrl: enteredUrl,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          enteredUrl.isEmpty
              ? '${provider.name} logo reset to default badge.'
              : '✅ ${provider.name} logo URL saved!',
        ),
        backgroundColor: const Color(0xFF00FF88),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Map<String, String>>(
      valueListenable: TopUpProviderLogoService.instance.logosNotifier,
      builder: (context, logosMap, _) {
        return SingleChildScrollView(
          controller: widget.scrollController,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: ThemeService.card,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF00FF88).withOpacity(0.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.add_photo_alternate_rounded,
                        color: Color(0xFF00FF88),
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Pakistani Top-Up Providers Logos',
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontWeight: FontWeight.w900,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Upload or select custom logos for Zong, Ufone, Telenor, and JazzCash. Logos appear immediately on the Top-Up Balance (Coming Soon) cards in the Rewards section.',
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 11.8,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Refresh Logos',
                      onPressed: _refreshLogos,
                      icon: _isRefreshing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Color(0xFF00FF88),
                              ),
                            )
                          : const Icon(
                              Icons.refresh_rounded,
                              color: Color(0xFF00FF88),
                            ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              ...TopUpProviderLogoService.providers.map((provider) {
                final String currentLogo =
                    (logosMap[provider.key] ?? '').trim();
                final Uint8List? memoryBytes = TopUpProviderLogoService.instance
                    .getMemoryBytes(provider.key);
                final bool isUploading =
                    _uploadingProviders.contains(provider.key);
                final bool hasCustomLogo =
                    currentLogo.isNotEmpty || memoryBytes != null;

                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: ThemeService.card,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: provider.brandColor.withOpacity(0.5),
                        width: 1.2,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            TopUpProviderLogoBadge(
                              provider: provider,
                              logoUrl: currentLogo,
                              memoryBytes: memoryBytes,
                              size: 50,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        provider.name,
                                        style: TextStyle(
                                          color: ThemeService.textPrimary,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 15,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: hasCustomLogo
                                              ? const Color(0xFF00FF88)
                                                  .withOpacity(0.16)
                                              : ThemeService.cardSecondary,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                            color: hasCustomLogo
                                                ? const Color(0xFF00FF88)
                                                    .withOpacity(0.5)
                                                : ThemeService.border,
                                          ),
                                        ),
                                        child: Text(
                                          hasCustomLogo
                                              ? 'Custom Logo Active ✓'
                                              : 'Default Placeholder',
                                          style: TextStyle(
                                            color: hasCustomLogo
                                                ? const Color(0xFF00FF88)
                                                : ThemeService.textSecondary,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '${provider.subtitle} • Coming Soon Card',
                                    style: TextStyle(
                                      color: ThemeService.textSecondary,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (hasCustomLogo)
                              IconButton(
                                tooltip: 'Reset Logo',
                                onPressed: isUploading
                                    ? null
                                    : () => TopUpProviderLogoService.instance
                                        .removeProviderLogo(provider.key),
                                icon: const Icon(
                                  Icons.delete_outline_rounded,
                                  color: Color(0xFFFF4655),
                                  size: 20,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: ElevatedButton.icon(
                                onPressed: isUploading
                                    ? null
                                    : () => _pickAndUploadLogo(provider),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF00FF88),
                                  foregroundColor: Colors.black,
                                  elevation: 0,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 10,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                icon: isUploading
                                    ? const SizedBox(
                                        width: 15,
                                        height: 15,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.black,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.upload_file_rounded,
                                        size: 17,
                                      ),
                                label: Text(
                                  isUploading
                                      ? 'Uploading...'
                                      : (hasCustomLogo
                                          ? 'Change Logo Image'
                                          : 'Upload Logo Image'),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w900,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 2,
                              child: OutlinedButton.icon(
                                onPressed: isUploading
                                    ? null
                                    : () => _promptLogoUrlDialog(
                                          provider,
                                          currentLogo,
                                        ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFF38BDF8),
                                  side: const BorderSide(
                                    color: Color(0xFF38BDF8),
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 10,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                icon: const Icon(Icons.link_rounded, size: 16),
                                label: const Text(
                                  'Paste URL',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              }),
              const SizedBox(height: 8),
              Text(
                '👀 Live User Rewards Section Preview:',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontWeight: FontWeight.w900,
                  fontSize: 14,
                ),
              ),
              const SizedBox(height: 8),
              const TopUpBalanceComingSoonSection(),
            ],
          ),
        );
      },
    );
  }
}
