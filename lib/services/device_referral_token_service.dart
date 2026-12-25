// ===============================================================================
// DEVICE REFERRAL TOKEN SERVICE — Secure Install/Device Token & SHA-256 Hashing
// File: lib/services/device_referral_token_service.dart
//
// Generates and persists an install/device token in hardware-backed Android
// Keystore encrypted local storage on first launch (via native MethodChannel),
// with a cryptographically random SharedPreferences fallback on other platforms.
// Never sends raw device identifiers to the server — always transmits a salted
// SHA-256 hex digest (`device_hash`) to `public.claim_referral_bonus`.
// ===============================================================================

import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DeviceReferralTokenService {
  DeviceReferralTokenService._internal();
  static final DeviceReferralTokenService instance =
      DeviceReferralTokenService._internal();

  static const MethodChannel _channel =
      MethodChannel('com.gameskhabar.games_khabar/secure_device');
  static const String _fallbackTokenPrefKey =
      'gamers_id_install_device_token_v1';
  static const String _hashDomainSalt = 'gamers_id_referral_device_v1:';

  String? _cachedDeviceHash;
  Future<String>? _inFlightHashFuture;

  static final RegExp _sha256HexRegex = RegExp(r'^[a-f0-9]{64}$');
  static final RegExp _rpcAllowedHashRegex = RegExp(r'^[a-f0-9_-]+$');

  /// Returns true when [value] matches the SQL RPC requirement
  /// (`length >= 16` and `^[a-f0-9_-]+$`).
  static bool isValidRpcDeviceHash(String value) {
    final normalized = value.trim().toLowerCase();
    return normalized.length >= 16 && _rpcAllowedHashRegex.hasMatch(normalized);
  }

  /// Returns true when [value] is a normalized 64-char lowercase SHA-256 hex digest.
  static bool isNormalizedSha256Hex(String value) {
    return _sha256HexRegex.hasMatch(value);
  }

  /// Ensures any candidate string is returned as a normalized 64-character
  /// lowercase SHA-256 hex digest matching `^[a-f0-9]{64}$`.
  static String ensureSha256Hex(String value) {
    final normalized = value.trim().toLowerCase();
    if (_sha256HexRegex.hasMatch(normalized)) {
      return normalized;
    }
    return sha256
        .convert(utf8.encode('$_hashDomainSalt$normalized'))
        .toString()
        .toLowerCase();
  }

  /// Generates and persists the secure install/device token on first launch
  /// and caches its SHA-256 `device_hash` in memory.
  Future<String> ensureInitialized() => getDeviceHash();

  /// Returns a stable 64-character lowercase SHA-256 hex digest representing
  /// this device/install, safe to send to `public.claim_referral_bonus`.
  Future<String> getDeviceHash() async {
    final existing = _cachedDeviceHash;
    if (existing != null && isNormalizedSha256Hex(existing)) {
      return existing;
    }
    if (_inFlightHashFuture != null) {
      return _inFlightHashFuture!;
    }

    final future = _computeAndCacheDeviceHash();
    _inFlightHashFuture = future;
    try {
      return await future;
    } finally {
      _inFlightHashFuture = null;
    }
  }

  Future<String> _computeAndCacheDeviceHash() async {
    String rawSeed = '';

    // 1. Prefer Android Keystore AES-256-GCM encrypted secure storage
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final dynamic nativeResult =
            await _channel.invokeMethod('getOrCreateDeviceToken');
        if (nativeResult is Map) {
          final androidId = (nativeResult['androidId'] ?? '').toString().trim();
          final installToken =
              (nativeResult['installToken'] ?? '').toString().trim();
          // Use app-signing-key-scoped ANDROID_ID when present so uninstall/reinstall
          // on the same device still maps to the same device_hash, falling back
          // to the Keystore-encrypted random install token otherwise.
          if (androidId.length >= 8) {
            rawSeed = 'android:$androidId';
          } else if (installToken.length >= 16) {
            rawSeed = 'install:$installToken';
          }
        }
      } catch (e) {
        debugPrint('[DeviceReferralTokenService] native secure channel note: $e');
      }
    }

    // 2. Fallback to persisted cryptographically random token in SharedPreferences
    if (rawSeed.isEmpty) {
      final token = await _getOrCreateFallbackToken();
      rawSeed = 'install:$token';
    }

    final digest = sha256.convert(utf8.encode('$_hashDomainSalt$rawSeed'));
    final hexHash = ensureSha256Hex(digest.toString());
    _cachedDeviceHash = hexHash;
    return hexHash;
  }

  Future<String> _getOrCreateFallbackToken() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = (prefs.getString(_fallbackTokenPrefKey) ?? '').trim();
      if (saved.length >= 32) {
        return saved;
      }
      final generated = _generateSecureRandomHex(32);
      await prefs.setString(_fallbackTokenPrefKey, generated);
      return generated;
    } catch (_) {
      return _generateSecureRandomHex(32);
    }
  }

  String _generateSecureRandomHex(int byteLength) {
    final rng = Random.secure();
    final buffer = StringBuffer();
    for (int i = 0; i < byteLength; i++) {
      buffer.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}
