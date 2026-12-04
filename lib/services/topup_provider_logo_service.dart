import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'image_compression_service.dart';
import 'supabase_service.dart';

class TopUpProviderInfo {
  final String key;
  final String name;
  final String subtitle;
  final String shortMark;
  final Color brandColor;
  final Color secondaryColor;

  const TopUpProviderInfo({
    required this.key,
    required this.name,
    required this.subtitle,
    required this.shortMark,
    required this.brandColor,
    required this.secondaryColor,
  });
}

class TopUpProviderLogoService {
  TopUpProviderLogoService._();
  static final TopUpProviderLogoService instance = TopUpProviderLogoService._();

  static const String _kPrefsLogosMapKey = 'topup_provider_logos_map_v1';
  static const String _kSupabaseAnnouncementId = 'topup_provider_logos';

  static const List<TopUpProviderInfo> providers = [
    TopUpProviderInfo(
      key: 'zong',
      name: 'Zong',
      subtitle: '4G Mobile Balance',
      shortMark: 'ZONG',
      brandColor: Color(0xFF8DC63F),
      secondaryColor: Color(0xFFEC008C),
    ),
    TopUpProviderInfo(
      key: 'ufone',
      name: 'Ufone',
      subtitle: '4G Mobile Balance',
      shortMark: 'UFONE',
      brandColor: Color(0xFFF37021),
      secondaryColor: Color(0xFF2E3192),
    ),
    TopUpProviderInfo(
      key: 'telenor',
      name: 'Telenor',
      subtitle: '4G Mobile Balance',
      shortMark: 'TELENOR',
      brandColor: Color(0xFF0099DA),
      secondaryColor: Color(0xFF005A8D),
    ),
    TopUpProviderInfo(
      key: 'jazzcash',
      name: 'JazzCash',
      subtitle: 'Mobile Wallet & Top-Up',
      shortMark: 'JAZZCASH',
      brandColor: Color(0xFFE31E24),
      secondaryColor: Color(0xFFFFB800),
    ),
  ];

  final ValueNotifier<Map<String, String>> logosNotifier =
      ValueNotifier<Map<String, String>>(<String, String>{});

  final Map<String, Uint8List> _memoryBytes = <String, Uint8List>{};
  bool _hasInitialized = false;
  bool _isFetching = false;

  Uint8List? getMemoryBytes(String providerKey) {
    final k = providerKey.trim().toLowerCase();
    final existing = _memoryBytes[k];
    if (existing != null) return existing;

    final String urlOrData = (logosNotifier.value[k] ?? '').trim();
    if (urlOrData.startsWith('data:image')) {
      final int commaIdx = urlOrData.indexOf(',');
      if (commaIdx > 0 && commaIdx + 1 < urlOrData.length) {
        try {
          final decoded = base64Decode(urlOrData.substring(commaIdx + 1));
          _memoryBytes[k] = decoded;
          return decoded;
        } catch (_) {}
      }
    }
    return null;
  }

  Future<void> ensureLoaded({bool forceRefresh = false}) async {
    if (_hasInitialized && !forceRefresh) return;
    if (_isFetching) return;
    _isFetching = true;

    try {
      final prefs = await SharedPreferences.getInstance();
      final Map<String, String> merged =
          Map<String, String>.from(logosNotifier.value);

      final String? localJson = prefs.getString(_kPrefsLogosMapKey);
      if (localJson != null && localJson.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(localJson);
          if (decoded is Map) {
            decoded.forEach((k, v) {
              final key = k.toString().trim().toLowerCase();
              final val = (v ?? '').toString().trim();
              if (key.isNotEmpty && val.isNotEmpty) {
                merged[key] = val;
              }
            });
          }
        } catch (_) {}
      }

      if (merged.isNotEmpty) {
        logosNotifier.value = Map<String, String>.from(merged);
      }

      // Fetch latest admin-configured logos from Supabase app_announcements
      try {
        final row = await SupabaseService.client
            .from('app_announcements')
            .select('id, message, updated_at')
            .eq('id', _kSupabaseAnnouncementId)
            .maybeSingle()
            .timeout(const Duration(seconds: 6));
        if (row != null) {
          final String rawMsg = (row['message'] ?? '').toString().trim();
          if (rawMsg.isNotEmpty) {
            final decoded = jsonDecode(rawMsg);
            if (decoded is Map) {
              final Map<String, String> remoteMap = <String, String>{};
              decoded.forEach((k, v) {
                final key = k.toString().trim().toLowerCase();
                final val = (v ?? '').toString().trim();
                if (key.isNotEmpty && val.isNotEmpty) {
                  remoteMap[key] = val;
                }
              });
              merged.addAll(remoteMap);
              await prefs.setString(_kPrefsLogosMapKey, jsonEncode(merged));
            }
          }
        }
      } catch (_) {}

      logosNotifier.value = Map<String, String>.from(merged);
      _hasInitialized = true;
    } finally {
      _isFetching = false;
    }
  }

  Future<String> uploadAndSaveProviderLogo({
    required String providerKey,
    required Uint8List rawBytes,
  }) async {
    final String cleanKey = providerKey.trim().toLowerCase();
    final Uint8List compressed = await ImageCompressionService.compressBytes(
      rawBytes,
      maxDimension: 320,
      quality: 80,
      maxBytes: 110 * 1024,
    );

    _memoryBytes[cleanKey] = compressed;

    String? uploadedPublicUrl;
    final int ts = DateTime.now().millisecondsSinceEpoch;
    final String storagePath = 'topup_logos/${cleanKey}_$ts.jpg';
    const List<String> candidateBuckets = [
      'reward-proofs',
      'avatars',
      'posts',
      'match_proofs',
    ];

    for (final bucket in candidateBuckets) {
      try {
        await SupabaseService.client.storage.from(bucket).uploadBinary(
              storagePath,
              compressed,
              fileOptions: const FileOptions(
                upsert: true,
                contentType: 'image/jpeg',
                cacheControl: '31536000',
              ),
            );
        final url = SupabaseService.client.storage
            .from(bucket)
            .getPublicUrl(storagePath)
            .trim();
        if (url.isNotEmpty) {
          uploadedPublicUrl = url;
          break;
        }
      } catch (_) {}
    }

    final String finalLogoValue = uploadedPublicUrl ??
        'data:image/jpeg;base64,${base64Encode(compressed)}';

    await saveProviderLogoUrl(
      providerKey: cleanKey,
      logoUrl: finalLogoValue,
      memoryBytes: compressed,
    );
    return finalLogoValue;
  }

  Future<void> saveProviderLogoUrl({
    required String providerKey,
    required String logoUrl,
    Uint8List? memoryBytes,
  }) async {
    final String cleanKey = providerKey.trim().toLowerCase();
    final String cleanUrl = logoUrl.trim();
    if (cleanKey.isEmpty) return;

    if (memoryBytes != null) {
      _memoryBytes[cleanKey] = memoryBytes;
    } else if (!cleanUrl.startsWith('data:image')) {
      _memoryBytes.remove(cleanKey);
    }

    final Map<String, String> nextMap =
        Map<String, String>.from(logosNotifier.value);
    if (cleanUrl.isEmpty) {
      nextMap.remove(cleanKey);
      _memoryBytes.remove(cleanKey);
    } else {
      nextMap[cleanKey] = cleanUrl;
    }
    logosNotifier.value = nextMap;

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPrefsLogosMapKey, jsonEncode(nextMap));
    } catch (_) {}

    try {
      await SupabaseService.client.from('app_announcements').upsert({
        'id': _kSupabaseAnnouncementId,
        'title': 'Top-Up Provider Logos',
        'message': jsonEncode(nextMap),
        'is_active': false,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    } catch (_) {}
  }

  Future<void> removeProviderLogo(String providerKey) async {
    await saveProviderLogoUrl(providerKey: providerKey, logoUrl: '');
  }
}
