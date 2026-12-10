import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_image_decoder.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_image_limits.dart';

/// 37x113 素数高度合成图，由 Python Pillow 生成并经 JmImageTool.decode_and_save 验证。
const String _srcPngB64 =
    'iVBORw0KGgoAAAANSUhEUgAAACUAAABxCAIAAADd4/21AAABPklEQVR4nO2aQQ7DIAwEKZtqD9X+/7v9QRvAbG1UyWeGmTg3Hu3V2GSbC8+O5pvrz2thMbncU3m/H//70oJjotb/p1E51PLro3I40A9OHuv6aUIOhfz6hBzO8YOTx2ieEvnR3xM2Hv09kYmnSB73+ClFT5p5Vj/6e+L7qEBPrcREfr++IodifvT3xOCiXZl7ajEmkvv1RTnU8OMwRgX89JueNPPg5NHfEzYeJxkq4Cd3T5p5cPJo5mF+NMwLlMM9v7DlRLp9oZkHJ4/+nlgaDfB2yOGGn07cF5p5cPIYc7RS+vHGHYN7wukHJ48n+zHyXCXz48gdY3rC6Qcnj8X9lKwnBu/4w/dSPcqvl+fxDD99kMvip1gGd/bsE36VedzJU4H3Utqa99rnR39PHMvjfp4KvJfSjrbY6kd/z0S8N/0LWb+xVCSPAAAAAElFTkSuQmCC';

const String _srcWebpB64 =
    'UklGRjoAAABXRUJQVlA4TC0AAAAvJAAcALmM6H/sIqL/AUVt20A9X+NPugSmIG0DFu1PTJri4W9MwAH+ZN37bw8A';

/// Python `JmImageTool.decode_and_save` 对同一 37x113 图输出的 RGB 像素 SHA-256。
const Map<int, String> _pythonRgbSha256 = <int, String>{
  0: '290ae7ce9f93ec76eb84fa61bce321b53f99bf9cf1972eabaf5e22ec0f81a5ed',
  4: '02ed02d3eaed1a986886b12dbd556c16b8c3c6495ab7d732b53322529f0a68fc',
  10: '58a3ff0726c7fad5faeef7264fdd2aa82f443bac0cfd925d09361b326e4b2f1c',
  14: 'e47cf1d044384b52f206219c35187b535c4d0b6dc7140978f5a89ad97398d137',
  16: '065bb3aebf236031343b4f4fabc2fcd04cacaf65467688d6a4c51c7f71c98042',
};

String _rgbSha256(img.Image image) {
  final rgb = image.convert(numChannels: 3);
  final bytes = rgb.toUint8List();
  return sha256.convert(bytes).toString();
}

void main() {
  test('stream budgets hold with and without a declared length', () async {
    Stream<List<int>> chunks() => Stream.fromIterable([
      [1, 2],
      [3, 4],
    ]);
    expect(await JmImageLimits.read(chunks(), limit: 4), [1, 2, 3, 4]);
    await expectLater(
      JmImageLimits.read(chunks(), limit: 3),
      throwsFormatException,
    );
    await expectLater(
      JmImageLimits.read(chunks(), limit: 4, declaredLength: 5),
      throwsFormatException,
    );
    expect(() => JmImageLimits.checkDimensions(2048, 4096, 1), returnsNormally);
    expect(
      () => JmImageLimits.checkDimensions(2048, 4096, 2),
      throwsFormatException,
    );
    expect(
      () => JmImageLimits.checkDimensions(1, 1, JmImageLimits.frames + 1),
      throwsFormatException,
    );
  });

  test(
    'original mode verifies the actual image and chooses its extension',
    () async {
      final png = img.encodePng(img.Image(width: 12, height: 10));
      final original = await JmImageDecoder.decodePage(
        png,
        scrambleId: 10,
        aid: 1,
        filename: 'page.webp',
        outputFormat: 'webp',
      );
      expect(original.extension, 'png');
      expect(original.bytes, png);
      final restored = await JmImageDecoder.decodePage(
        base64.decode(_srcWebpB64),
        scrambleId: 1,
        aid: 422866,
        filename: 'page.webp',
        outputFormat: 'webp',
      );
      expect(restored.extension, 'png');
      expect(img.decodePng(restored.bytes), isNotNull);
      await expectLater(
        JmImageDecoder.decodePage(
          Uint8List.fromList(utf8.encode('plain text')),
          scrambleId: 10,
          aid: 1,
          filename: 'page.webp',
          outputFormat: 'webp',
        ),
        throwsFormatException,
      );
    },
  );

  test('getNum matches Python JmImageTool across all aid boundary regimes', () {
    final cases = <(int, int, String, int)>[
      (220980, 200000, '00001', 0),
      (220980, 250000, '00001', 10),
      (220980, 350235, '00001', 10),
      (220980, 422866, '00001', 10),
      (220980, 422866, '00002', 14),
      (220980, 422866, '00007', 2),
      (220980, 512345, '00015', 4),
    ];

    for (final (scrambleId, aid, stem, expected) in cases) {
      expect(
        JmImageDecoder.getNum(
          scrambleId: scrambleId,
          aid: aid,
          filenameWithoutExt: stem,
        ),
        expected,
        reason: 'scrambleId=$scrambleId, aid=$aid, stem=$stem',
      );
    }
  });

  test('filenameWithoutExtension handles plain names and URLs with query', () {
    expect(JmImageDecoder.filenameWithoutExtension('00001.webp'), '00001');
    expect(
      JmImageDecoder.filenameWithoutExtension(
        'https://cdn-msp.example/media/photos/422866/00002.webp?v=123',
      ),
      '00002',
    );
  });

  test('decodeImage matches Python JmImageTool pixel-for-pixel from PNG', () {
    final src = img.decodePng(Uint8List.fromList(base64.decode(_srcPngB64)))!;
    for (final entry in _pythonRgbSha256.entries) {
      final restored = JmImageDecoder.decodeImage(src, entry.key);
      expect(
        _rgbSha256(restored),
        entry.value,
        reason: 'Mismatch for num=${entry.key}',
      );
    }
  });

  test('decodeBytesInIsolate matches Python pixel-for-pixel from WebP',
      () async {
    final rawWebp = Uint8List.fromList(base64.decode(_srcWebpB64));

    // aid=422866 + '00002.webp' -> num=14
    final pngBytes = await JmImageDecoder.decodeBytesInIsolate(
      rawWebp,
      scrambleId: 220980,
      aid: 422866,
      filename: '00002.webp',
      outputFormat: 'png',
    );
    final restored = img.decodePng(pngBytes)!;
    expect(_rgbSha256(restored), _pythonRgbSha256[14]);
  });
}
