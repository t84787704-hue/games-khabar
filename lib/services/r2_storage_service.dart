import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'image_compression_service.dart';
import 'supabase_service.dart';

class R2StorageService {
  static final R2StorageService _instance = R2StorageService._internal();
  factory R2StorageService() => _instance;
  R2StorageService._internal();

  static const String _accountId = '1cffac649ca0a4c545cf39588d0183d5';
  static const String _accessKey = 'f95ff7a33b51c33530b9e852b621d97d';
  static const String _secretKey =
      'c0628471d57c7fb82be1e24b77b44b8e45c3f22e7253cc56945dc8c6f495b194';
  static const String _bucketName = 'gamersid-post';
  static const String _region = 'auto';
  static const String _service = 's3';
  static const String _host = '$_accountId.r2.cloudflarestorage.com';

  // Direct Cloudflare R2 public base URL
  static const String _publicBaseUrl =
      'https://pub-7a0250f08fb949a49663fef70e7070d7.r2.dev';

  static List<int> _hmacSha256(List<int> key, String message) {
    return Hmac(sha256, key).convert(utf8.encode(message)).bytes;
  }

  static String _hmacSha256Hex(List<int> key, String message) {
    return Hmac(sha256, key).convert(utf8.encode(message)).toString();
  }

  static String _sha256HexBytes(List<int> bytes) {
    return sha256.convert(bytes).toString();
  }

  static String _sha256HexString(String text) {
    return sha256.convert(utf8.encode(text)).toString();
  }

  static List<int> _deriveSigningKey(String dateStamp) {
    final kSecret = utf8.encode('AWS4$_secretKey');
    final kDate = _hmacSha256(kSecret, dateStamp);
    final kRegion = _hmacSha256(kDate, _region);
    final kService = _hmacSha256(kRegion, _service);
    return _hmacSha256(kService, 'aws4_request');
  }

  static String _formatAmzDate(DateTime utcNow) {
    String two(int n) => n.toString().padLeft(2, '0');
    final y = utcNow.year.toString().padLeft(4, '0');
    final m = two(utcNow.month);
    final d = two(utcNow.day);
    final hh = two(utcNow.hour);
    final mm = two(utcNow.minute);
    final ss = two(utcNow.second);
    return '$y$m${d}T$hh$mm${ss}Z';
  }

  static String _formatDateStamp(DateTime utcNow) {
    String two(int n) => n.toString().padLeft(2, '0');
    final y = utcNow.year.toString().padLeft(4, '0');
    final m = two(utcNow.month);
    final d = two(utcNow.day);
    return '$y$m$d';
  }

  static String _encodeRfc3986(String input, {bool encodeSlash = true}) {
    final sb = StringBuffer();
    final bytes = utf8.encode(input);
    for (final b in bytes) {
      final isUnreserved = (b >= 0x41 && b <= 0x5A) || // A-Z
          (b >= 0x61 && b <= 0x7A) || // a-z
          (b >= 0x30 && b <= 0x39) || // 0-9
          b == 0x2D || // -
          b == 0x5F || // _
          b == 0x2E || // .
          b == 0x7E; // ~
      if (isUnreserved || (!encodeSlash && b == 0x2F)) {
        sb.writeCharCode(b);
      } else {
        sb.write('%');
        sb.write(b.toRadixString(16).toUpperCase().padLeft(2, '0'));
      }
    }
    return sb.toString();
  }

  /// Performs a direct AWS Signature V4 signed PUT to Cloudflare R2 without using
  /// `minio_new` (which has broken case-sensitive header sorting and double-slash URI bugs).
  Future<void> _putObjectDirectSigV4({
    required String objectKey,
    required Uint8List bytes,
    required String contentType,
    String? cacheControl,
  }) async {
    final cleanKey =
        objectKey.startsWith('/') ? objectKey.substring(1) : objectKey;
    final canonicalUri =
        '/$_bucketName/${_encodeRfc3986(cleanKey, encodeSlash: false)}';

    final nowUtc = DateTime.now().toUtc();
    final amzDate = _formatAmzDate(nowUtc);
    final dateStamp = _formatDateStamp(nowUtc);
    final payloadHash = _sha256HexBytes(bytes);

    // Build headers in strict lowercase ASCII alphabetical order for AWS SigV4
    final signedHeaderMap = <String, String>{
      if (cacheControl != null && cacheControl.trim().isNotEmpty)
        'cache-control': cacheControl.trim(),
      'content-type': contentType,
      'host': _host,
      'x-amz-content-sha256': payloadHash,
      'x-amz-date': amzDate,
    };

    final sortedHeaderKeys = signedHeaderMap.keys.toList()..sort();
    final canonicalHeaders = sortedHeaderKeys
        .map((k) => '$k:${signedHeaderMap[k]!.trim()}\n')
        .join();
    final signedHeaders = sortedHeaderKeys.join(';');

    final canonicalRequest = [
      'PUT',
      canonicalUri,
      '', // empty canonical query string
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join('\n');

    final credentialScope = '$dateStamp/$_region/$_service/aws4_request';
    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      credentialScope,
      _sha256HexString(canonicalRequest),
    ].join('\n');

    final signingKey = _deriveSigningKey(dateStamp);
    final signature = _hmacSha256Hex(signingKey, stringToSign);
    final authorization =
        'AWS4-HMAC-SHA256 Credential=$_accessKey/$credentialScope, '
        'SignedHeaders=$signedHeaders, Signature=$signature';

    final uri = Uri.parse('https://$_host$canonicalUri');
    final response = await http.put(
      uri,
      headers: {
        ...signedHeaderMap,
        'Authorization': authorization,
      },
      body: bytes,
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'R2 direct SigV4 PUT failed (${response.statusCode}): ${response.body}',
      );
    }
  }

  /// Generates a clean AWS Signature V4 presigned PUT URL (signing only `host`)
  /// and uploads raw bytes with `http.put`.
  Future<void> _putObjectPresignedSigV4({
    required String objectKey,
    required Uint8List bytes,
    required String contentType,
    int expiresSeconds = 900,
  }) async {
    final cleanKey =
        objectKey.startsWith('/') ? objectKey.substring(1) : objectKey;
    final canonicalUri =
        '/$_bucketName/${_encodeRfc3986(cleanKey, encodeSlash: false)}';

    final nowUtc = DateTime.now().toUtc();
    final amzDate = _formatAmzDate(nowUtc);
    final dateStamp = _formatDateStamp(nowUtc);
    final credentialScope = '$dateStamp/$_region/$_service/aws4_request';

    final queryParams = <String, String>{
      'X-Amz-Algorithm': 'AWS4-HMAC-SHA256',
      'X-Amz-Credential': '$_accessKey/$credentialScope',
      'X-Amz-Date': amzDate,
      'X-Amz-Expires': expiresSeconds.toString(),
      'X-Amz-SignedHeaders': 'host',
    };

    final sortedQueryKeys = queryParams.keys.toList()..sort();
    final canonicalQueryString = sortedQueryKeys
        .map((k) => '${_encodeRfc3986(k)}=${_encodeRfc3986(queryParams[k]!)}')
        .join('&');

    final canonicalHeaders = 'host:$_host\n';
    const signedHeaders = 'host';
    const payloadHash = 'UNSIGNED-PAYLOAD';

    final canonicalRequest = [
      'PUT',
      canonicalUri,
      canonicalQueryString,
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join('\n');

    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      credentialScope,
      _sha256HexString(canonicalRequest),
    ].join('\n');

    final signingKey = _deriveSigningKey(dateStamp);
    final signature = _hmacSha256Hex(signingKey, stringToSign);

    final presignedUrl =
        'https://$_host$canonicalUri?$canonicalQueryString&X-Amz-Signature=$signature';

    final response = await http.put(
      Uri.parse(presignedUrl),
      headers: {
        'Content-Type': contentType,
      },
      body: bytes,
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'R2 presigned SigV4 PUT failed (${response.statusCode}): ${response.body}',
      );
    }
  }

  /// Image upload karke Cloudflare R2 ka direct public link dega (client-side compressed to max 1080px, ~78% JPEG)
  Future<String> uploadImage({
    required File file,
    required String userId,
    int maxDimension = ImageCompressionService.postMaxDimension,
    int quality = ImageCompressionService.defaultQuality,
  }) async {
    try {
      final rawBytes = await file.readAsBytes();
      final compressedBytes = await ImageCompressionService.compressBytes(
        rawBytes,
        maxDimension: maxDimension,
        quality: quality,
        maxBytes: maxDimension <= ImageCompressionService.avatarMaxDimension
            ? ImageCompressionService.avatarMaxBytes
            : ImageCompressionService.postMaxBytes,
      );

      final cleanUser = userId.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
      final safeUser = cleanUser.isNotEmpty ? cleanUser : 'gamer';
      final fileName =
          'posts/${safeUser}_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final fileLength = compressedBytes.length;

      debugPrint(
        '[R2 Storage] Uploading compressed $fileName ($fileLength bytes)...',
      );

      try {
        await _putObjectDirectSigV4(
          objectKey: fileName,
          bytes: compressedBytes,
          contentType: 'image/jpeg',
          cacheControl: 'public, max-age=31536000, immutable',
        );
      } catch (directErr) {
        debugPrint(
          '[R2 Storage] Direct SigV4 PUT fallback notice ($directErr), trying presigned SigV4 PUT...',
        );
        try {
          await _putObjectPresignedSigV4(
            objectKey: fileName,
            bytes: compressedBytes,
            contentType: 'image/jpeg',
          );
        } catch (presignedErr) {
          debugPrint(
            '[R2 Storage] Presigned SigV4 PUT failed ($presignedErr), trying Supabase Storage fallback...',
          );
          final fallbackUrl = await SupabaseService.uploadFile(
            file: file,
            bucket: 'post-images',
            folder: 'posts',
            maxDimension: maxDimension,
            quality: quality,
          );
          if (fallbackUrl != null && fallbackUrl.trim().isNotEmpty) {
            return fallbackUrl.trim();
          }
          rethrow;
        }
      }

      final publicUrl = '$_publicBaseUrl/$fileName';
      debugPrint('[R2 Storage] Upload Success! Public URL: $publicUrl');
      return publicUrl;
    } catch (e) {
      debugPrint('[R2 Storage Error]: $e');
      throw Exception('Image upload failed: $e');
    }
  }

  /// Uploads a recorded .m4a voice message to Cloudflare R2 as raw binary bytes
  /// (Uint8List via readAsBytes()) without any string conversion, using Content-Type: audio/mp4.
  Future<String> uploadVoiceAudio({
    required File file,
    required String userId,
    Uint8List? preReadBytes,
    String? customFileName,
  }) async {
    if (!await file.exists()) {
      throw Exception('Voice recording file does not exist: ${file.path}');
    }
    final int fileLength = await file.length();
    if (fileLength <= 0) {
      throw Exception('Voice recording file is empty (0 bytes): ${file.path}');
    }

    final Uint8List rawBytes =
        (preReadBytes != null && preReadBytes.isNotEmpty)
            ? preReadBytes
            : await file.readAsBytes();
    if (rawBytes.isEmpty) {
      throw Exception('Voice recording bytes are empty (0 bytes).');
    }

    final cleanUser = userId.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final rawName = (customFileName != null && customFileName.trim().isNotEmpty)
        ? customFileName.trim()
        : 'voice_${timestamp}_${rawBytes.length}.m4a';
    final normalizedName = rawName.toLowerCase().endsWith('.m4a')
        ? rawName
        : '${rawName.split('.').first}.m4a';
    final objectKey = cleanUser.isNotEmpty
        ? 'voice-messages/$cleanUser/$normalizedName'
        : 'voice-messages/$normalizedName';

    debugPrint(
      '[R2 Storage] Uploading voice audio $objectKey (${rawBytes.length} bytes, Content-Type: audio/mp4)...',
    );

    try {
      await _putObjectDirectSigV4(
        objectKey: objectKey,
        bytes: rawBytes,
        contentType: 'audio/mp4',
      );
    } catch (directErr) {
      debugPrint(
        '[R2 Storage] Direct voice PUT fallback notice ($directErr), trying presigned SigV4 PUT...',
      );
      await _putObjectPresignedSigV4(
        objectKey: objectKey,
        bytes: rawBytes,
        contentType: 'audio/mp4',
      );
    }

    final publicUrl = '$_publicBaseUrl/$objectKey';
    debugPrint('[R2 Storage] Voice upload success! Public URL: $publicUrl');
    return publicUrl;
  }
}
