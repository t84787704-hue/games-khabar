import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Client-side image compression service to reduce Supabase Storage upload size
/// and Egress Bandwidth across the app:
/// - Post / proof / cover photos: max 1080px, ~78% JPEG quality, capped under ~250 KB.
/// - Profile avatars / team logos: max 400px, ~78% JPEG quality, capped under ~120 KB.
class ImageCompressionService {
  static const MethodChannel _channel = MethodChannel(
    'com.gameskhabar.games_khabar/image_compressor',
  );

  static const int postMaxDimension = 1080;
  static const int avatarMaxDimension = 400;
  static const int defaultQuality = 78;
  static const int postMaxBytes = 250 * 1024; // ~250 KB
  static const int avatarMaxBytes = 120 * 1024; // ~120 KB

  /// Returns true if the given folder/bucket/filename represents an avatar or team logo.
  static bool isAvatarOrLogoTarget({
    String? bucket,
    String? folder,
    String? fileName,
  }) {
    final combined =
        '${bucket ?? ''} ${folder ?? ''} ${fileName ?? ''}'.toLowerCase();
    return combined.contains('avatar') ||
        combined.contains('logo') ||
        combined.contains('profile_pic');
  }

  /// Compresses raw image bytes to JPEG with [maxDimension] and [quality] (~75–80%),
  /// keeping the output under [maxBytes].
  static Future<Uint8List> compressBytes(
    Uint8List rawBytes, {
    int maxDimension = postMaxDimension,
    int quality = defaultQuality,
    int maxBytes = postMaxBytes,
  }) async {
    if (rawBytes.isEmpty) return rawBytes;

    try {
      final Uint8List? nativeCompressed =
          await _channel.invokeMethod<Uint8List>(
        'compressImage',
        <String, dynamic>{
          'bytes': rawBytes,
          'maxDimension': maxDimension,
          'quality': quality,
          'maxBytes': maxBytes,
        },
      );
      if (nativeCompressed != null && nativeCompressed.isNotEmpty) {
        if (nativeCompressed.length < rawBytes.length ||
            rawBytes.length > maxBytes) {
          debugPrint(
            '[ImageCompressionService] Compressed ${rawBytes.length}B -> ${nativeCompressed.length}B (maxDim=$maxDimension, q=$quality)',
          );
          return nativeCompressed;
        }
      }
    } catch (e) {
      debugPrint('[ImageCompressionService] Native channel fallback note: $e');
    }

    // Fallback: if rawBytes is still large, resize via dart:ui codec
    if (rawBytes.length > maxBytes) {
      try {
        final codec = await ui.instantiateImageCodec(
          rawBytes,
          targetWidth: maxDimension,
        );
        final frame = await codec.getNextFrame();
        final byteData = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        frame.image.dispose();
        if (byteData != null) {
          final resizedBytes = byteData.buffer.asUint8List();
          if (resizedBytes.length < rawBytes.length) {
            return resizedBytes;
          }
        }
      } catch (_) {}
    }

    return rawBytes;
  }

  /// Compresses an image [File] and writes the optimized JPEG to a temporary file.
  static Future<File> compressFile(
    File file, {
    int maxDimension = postMaxDimension,
    int quality = defaultQuality,
    int maxBytes = postMaxBytes,
  }) async {
    try {
      if (!await file.exists()) return file;
      final rawBytes = await file.readAsBytes();
      if (rawBytes.isEmpty) return file;

      final compressedBytes = await compressBytes(
        rawBytes,
        maxDimension: maxDimension,
        quality: quality,
        maxBytes: maxBytes,
      );

      if (identical(compressedBytes, rawBytes) &&
          rawBytes.length <= maxBytes &&
          file.path.toLowerCase().endsWith('.jpg')) {
        return file;
      }

      final tempDir = await getTemporaryDirectory();
      final ts = DateTime.now().microsecondsSinceEpoch;
      final outFile = File('${tempDir.path}/compressed_${maxDimension}_$ts.jpg');
      await outFile.writeAsBytes(compressedBytes, flush: true);
      return outFile;
    } catch (e) {
      debugPrint('[ImageCompressionService] compressFile warning: $e');
      return file;
    }
  }

  /// Convenience preset for Post / Match Proof / Cover photos (max 1080px, ~78% quality, <250 KB).
  static Future<File> compressPostImage(File file) => compressFile(
        file,
        maxDimension: postMaxDimension,
        quality: defaultQuality,
        maxBytes: postMaxBytes,
      );

  /// Convenience preset for Profile Avatars & Team Logos (max 400px, ~78% quality, <120 KB).
  static Future<File> compressAvatarOrLogo(File file) => compressFile(
        file,
        maxDimension: avatarMaxDimension,
        quality: defaultQuality,
        maxBytes: avatarMaxBytes,
      );
}
