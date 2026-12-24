import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

import 'jm_constants.dart';
import 'jm_crypto.dart';
import 'jm_image_limits.dart';

/// 禁漫混淆图片切割数计算与垂直分块还原。
/// 与 `JMComic-Crawler-Python` 的 `JmImageTool` 逐像素一致。
abstract final class JmImageDecoder {
  /// 从文件名或完整 URL 提取不含扩展名的纯文件名（如 `00001.webp` -> `00001`）。
  static String filenameWithoutExtension(String filenameOrUrl) {
    final withoutQuery = filenameOrUrl.split('?').first;
    final lastSlash = withoutQuery.lastIndexOf('/');
    final name =
        lastSlash >= 0 ? withoutQuery.substring(lastSlash + 1) : withoutQuery;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  /// 计算图片的垂直切割块数；返回 0 表示无需反混淆。
  static int getNum({
    required int scrambleId,
    required int aid,
    required String filenameWithoutExt,
  }) {
    if (aid < scrambleId) {
      return 0;
    }
    if (aid < JmConstants.scramble268850) {
      return 10;
    }
    final x = aid < JmConstants.scramble421926 ? 10 : 8;
    final hash = JmCrypto.md5Hex('$aid$filenameWithoutExt');
    final num = hash.codeUnitAt(hash.length - 1) % x;
    return num * 2 + 2;
  }

  /// 将已解码的 [src] 按 [num] 块从底向上重新拼接为正常顺序的 RGB 图像。
  static img.Image decodeImage(img.Image src, int num) {
    final w = src.width;
    final h = src.height;
    if (num <= 0) {
      return src.clone();
    }

    final dst = img.Image(width: w, height: h, numChannels: 3);
    final over = h % num;
    for (var i = 0; i < num; i++) {
      var move = h ~/ num;
      final ySrc = h - (move * (i + 1)) - over;
      var yDst = move * i;

      if (i == 0) {
        move += over;
      } else {
        yDst += over;
      }

      for (var dy = 0; dy < move; dy++) {
        final sy = ySrc + dy;
        final ty = yDst + dy;
        for (var x = 0; x < w; x++) {
          final p = src.getPixel(x, sy);
          dst.setPixelRgb(x, ty, p.r, p.g, p.b);
        }
      }
    }
    return dst;
  }

  static String _format(Uint8List b) {
    if (b.length >= 12) {
      final h = ByteData.sublistView(b);
      if (h.getUint32(0) == 0x89504e47 && h.getUint32(4) == 0x0d0a1a0a) {
        return 'png';
      }
      if (b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff) return 'jpg';
      if (h.getUint32(0) == 0x52494646 && h.getUint32(8) == 0x57454250) {
        return 'webp';
      }
      if (h.getUint32(0) == 0x47494638 &&
          (b[4] == 0x37 || b[4] == 0x39) &&
          b[5] == 0x61) {
        return 'gif';
      }
    }
    throw const FormatException('不支持的图片格式');
  }

  /// Validate encoded dimensions before asking the native codec for pixels.
  static Future<({Uint8List bytes, String extension})> decodePage(
    Uint8List rawBytes, {
    required int scrambleId,
    required int aid,
    required String filename,
    String outputFormat = 'png',
    int jpgQuality = 92,
    bool checkpoint = false,
  }) async {
    final byteLimit = checkpoint
        ? JmImageLimits.storedBytes
        : JmImageLimits.downloadBytes;
    if (rawBytes.length > byteLimit) throw const FormatException('图片文件超过大小限制');
    final sourceFormat = _format(rawBytes);
    final stem = filenameWithoutExtension(filename);
    final isGif = sourceFormat == 'gif';
    final num = isGif ? 0 : getNum(
      scrambleId: scrambleId,
      aid: aid,
      filenameWithoutExt: stem,
    );
    final original = isGif || checkpoint || (num == 0 && outputFormat == 'webp');
    final buffer = await ui.ImmutableBuffer.fromUint8List(rawBytes);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    late Uint8List rgba;
    late int width;
    late int height;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      width = descriptor.width;
      height = descriptor.height;
      JmImageLimits.checkDimensions(width, height, 1);
      codec = await descriptor.instantiateCodec();
      JmImageLimits.checkDimensions(width, height, codec.frameCount, gif: isGif);
      final frameCount = original ? codec.frameCount : 1;
      for (var i = 0; i < frameCount; i++) {
        final frame = await codec.getNextFrame();
        try {
          JmImageLimits.checkDimensions(
            frame.image.width,
            frame.image.height,
            codec.frameCount,
            gif: isGif,
          );
          if (!original) {
            width = frame.image.width;
            height = frame.image.height;
            final pixels = await frame.image.toByteData(
              format: ui.ImageByteFormat.rawStraightRgba,
            );
            if (pixels == null) throw const FormatException('无法读取图片像素');
            rgba = Uint8List.sublistView(pixels);
          }
        } finally {
          frame.image.dispose();
        }
      }
    } on FormatException {
      rethrow;
    } on Exception {
      throw const FormatException('图片内容损坏或不受支持');
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
    if (original) return (bytes: rawBytes, extension: sourceFormat);
    final extension = outputFormat == 'jpg' || outputFormat == 'jpeg'
        ? 'jpg'
        : 'png';
    final bytes = await _encodeInIsolate(
      rgba,
      width,
      height,
      num,
      extension,
      jpgQuality,
    );
    return (bytes: bytes, extension: extension);
  }

  static Future<Uint8List> _encodeInIsolate(
    Uint8List rgba,
    int width,
    int height,
    int num,
    String extension,
    int quality,
  ) => Isolate.run(() {
    final src = img.Image.fromBytes(
      width: width,
      height: height,
      bytes: rgba.buffer,
      bytesOffset: rgba.offsetInBytes,
      numChannels: 4,
    );
    final restored = num == 0 ? src : decodeImage(src, num);
    return extension == 'jpg'
        ? img.encodeJpg(restored, quality: quality)
        : img.encodePng(restored);
  });

  /// 在独立 Isolate 中执行反混淆与编码，避免阻塞移动端 UI 线程。
  static Future<Uint8List> decodeBytesInIsolate(
    Uint8List rawBytes, {
    required int scrambleId,
    required int aid,
    required String filename,
    String outputFormat = 'png',
    int jpgQuality = 92,
  }) async {
    return (await decodePage(
      rawBytes,
      scrambleId: scrambleId,
      aid: aid,
      filename: filename,
      outputFormat: outputFormat,
      jpgQuality: jpgQuality,
    )).bytes;
  }
}
