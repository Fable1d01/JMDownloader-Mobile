import 'dart:typed_data';

/// A different CDN must not turn a resource limit into another large request.
class JmImageLimitException extends FormatException {
  const JmImageLimitException(super.message);
}

abstract final class JmImageLimits {
  static const downloadBytes = 16 * 1024 * 1024;
  static const storedBytes = 40 * 1024 * 1024;
  static const pixels = 8 * 1024 * 1024;
  static const frames = 32;

  static void checkDimensions(int width, int height, int frameCount) {
    if (width < 1 ||
        height < 1 ||
        width > 16384 ||
        height > 16384 ||
        frameCount < 1 ||
        frameCount > frames ||
        width * height > pixels ~/ frameCount) {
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
