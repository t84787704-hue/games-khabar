import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:minio_new/minio.dart';
import 'image_compression_service.dart';

class R2StorageService {
  static final R2StorageService _instance = R2StorageService._internal();
  factory R2StorageService() => _instance;
  R2StorageService._internal();

  static const String _accountId = '1cffac649ca0a4c545cf39588d0183d5';
  static const String _accessKey = 'f95ff7a33b51c33530b9e852b621d97d';
  static const String _secretKey = 'c0628471d57c7fb82be1e24b77b44b8e45c3f22e7253cc56945dc8c6f495b194';
  static const String _bucketName = 'gamersid-post';

  // ✅ Pura accurate Public URL:
  static const String _publicBaseUrl = 'https://pub-7a0250f08fb949a49663fef70e7070d7.r2.dev';

  late final Minio _minioClient = Minio(
    endPoint: '$_accountId.r2.cloudflarestorage.com',
    accessKey: _accessKey,
    secretKey: _secretKey,
    region: 'auto',
    useSSL: true,
  );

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

      final fileName = 'posts/${userId}_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final fileLength = compressedBytes.length;

      debugPrint('[R2 Storage] Uploading compressed $fileName ($fileLength bytes)...');

      try {
        await _minioClient.putObject(
          _bucketName,
          fileName,
          Stream<Uint8List>.value(compressedBytes),
          size: fileLength,
          metadata: {
            'content-type': 'image/jpeg',
          },
        );
      } catch (putErr) {
        debugPrint(
          '[R2 Storage] putObject fallback notice ($putErr), trying presigned PUT...',
        );
        final presignedUrl = await _minioClient.presignedPutObject(
          _bucketName,
          fileName,
          expires: 900,
        );
        final response = await http.put(
          Uri.parse(presignedUrl),
          headers: const {
            'Content-Type': 'image/jpeg',
          },
          body: compressedBytes,
        );
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw Exception(
            'R2 presigned PUT failed with HTTP ${response.statusCode}: ${response.body}',
          );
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

    // 1. Direct binary HTTP PUT to Cloudflare R2 via presigned URL so exact Uint8List bytes
    // are sent without string conversion and with Content-Type: audio/mp4.
    try {
      final presignedUrl = await _minioClient.presignedPutObject(
        _bucketName,
        objectKey,
        expires: 900,
      );
      final response = await http.put(
        Uri.parse(presignedUrl),
        headers: const {
          'Content-Type': 'audio/mp4',
        },
        body: rawBytes,
      );
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final publicUrl = '$_publicBaseUrl/$objectKey';
        debugPrint('[R2 Storage] Voice binary PUT success! Public URL: $publicUrl');
        return publicUrl;
      }
      debugPrint(
        '[R2 Storage] Presigned PUT status ${response.statusCode}, trying putObject...',
      );
    } catch (presignErr) {
      debugPrint(
        '[R2 Storage] Presigned PUT fallback notice ($presignErr), trying putObject...',
      );
    }

    // 2. Fallback to Minio putObject with Stream<Uint8List>.value(rawBytes) and Content-Type: audio/mp4
    await _minioClient.putObject(
      _bucketName,
      objectKey,
      Stream<Uint8List>.value(rawBytes),
      size: rawBytes.length,
      metadata: {
        'content-type': 'audio/mp4',
      },
    );

    final publicUrl = '$_publicBaseUrl/$objectKey';
    debugPrint('[R2 Storage] Voice upload success! Public URL: $publicUrl');
    return publicUrl;
  }
}
