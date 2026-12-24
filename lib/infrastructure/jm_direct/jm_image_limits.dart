import 'dart:typed_data';

/// A different CDN must not turn a resource limit into another large request.
class JmImageLimitException extends FormatException {
  const JmImageLimitException(super.message);
}

abstract final class JmImageLimits {
  static const downloadBytes = 16 * 1024 * 1024;
  static const storedBytes = 40 * 1024 * 1024;
  // Fits 1280 × 8000 strips; a single 12 Mi-pixel RGBA buffer is at most 48 MiB.
  static const pixels = 12 * 1024 * 1024;
  static const animationPixels = 8 * 1024 * 1024;
  // GIF frames are validated sequentially and the compressed original is stored.
  static const gifFrames = 512;
  static const gifWorkPixels = 64 * 1024 * 1024;
  static const frames = 32;

  static void checkDimensions(int width, int height, int frameCount, {bool gif = false}) {
    final workBudget = frameCount == 1 ? pixels : gif ? gifWorkPixels : animationPixels;
    if (width < 1 ||
        height < 1 ||
        width > 16384 ||
        height > 16384 ||
        frameCount < 1 ||
        frameCount > (gif ? gifFrames : frames) ||
        width * height > pixels ||
        width * height > workBudget ~/ frameCount) {
      throw const JmImageLimitException('图片尺寸或帧数超过限制');
    }
  }

  static Future<Uint8List> read(
    Stream<List<int>> stream, {
    int? declaredLength,
    int limit = downloadBytes,
  }) async {
    if (declaredLength != null && declaredLength > limit) {
      await stream.listen(null).cancel();
      throw const JmImageLimitException('图片文件超过大小限制');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      if (chunk.length > limit - bytes.length) {
        throw const JmImageLimitException('图片文件超过大小限制');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}
