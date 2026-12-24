import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_mobile_client.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_packager.dart';

void main() {
  test('sanitizeFileName removes illegal path characters and enforces fallback',
      () {
    expect(
      JmPackager.sanitizeFileName('  [作者] 测试:本子*名?/\\|<>"  '),
      '[作者] 测试_本子_名_______',
    );
    expect(JmPackager.sanitizeFileName('...   ...'), 'album');
    expect(JmPackager.sanitizeFileName('a' * 120).length, 80);
  });

  test('PDF expands opaque GIF palette indices into RGB bytes', () async {
    final temp = await Directory.systemTemp.createTemp('pdf-indexed-gif-');
    addTearDown(() => temp.delete(recursive: true));
    // One pixel with index 1, whose palette color is white.
    final gif = File('${temp.path}/page.gif');
    await gif.writeAsBytes([
      ...ascii.encode('GIF89a'), 1, 0, 1, 0, 128, 0, 0,
      0, 0, 0, 255, 255, 255,
      44, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 76, 1, 0, 59,
    ]);
    final pdf = File('${temp.path}/page.pdf');
    await JmPackager.packagePdf(imageFiles: [gif], outputFile: pdf);
    final bytes = await pdf.readAsBytes();
    final stream = RegExp(r'/DeviceRGB /BitsPerComponent 8 '
        r'/Filter /FlateDecode /Length (\d+) >>\nstream\n')
        .firstMatch(latin1.decode(bytes))!;
    final end = stream.end + int.parse(stream.group(1)!);
    expect(zlib.decode(bytes.sublist(stream.end, end)), [255, 255, 255]);
  });

  test('packageZip and packagePdf build valid archive and PDF files', () async {
    final tempDir = Directory.systemTemp.createTempSync('jm_packager_test_');
    try {
      final image1 = img.Image(width: 24, height: 32);
      final image2 = img.Image(width: 20, height: 30);

      final f1 = File('${tempDir.path}${Platform.pathSeparator}00001.png')
        ..writeAsBytesSync(img.encodePng(image1));
      final f2 = File('${tempDir.path}${Platform.pathSeparator}00002.jpg')
        ..writeAsBytesSync(img.encodeJpg(image2));

      final zipOut = File('${tempDir.path}${Platform.pathSeparator}out.zip');
      await JmPackager.packageZip(
        entries: [
          (archivePath: '01_ch1/00001.png', file: f1),
          (archivePath: '01_ch1/00002.jpg', file: f2),
        ],
        outputFile: zipOut,
      );
      expect(zipOut.existsSync(), isTrue);
      final decodedZip = ZipDecoder().decodeBytes(zipOut.readAsBytesSync());
      expect(
        decodedZip.files.map((e) => e.name),
        ['01_ch1/00001.png', '01_ch1/00002.jpg'],
      );

      final pdfOut = File('${tempDir.path}${Platform.pathSeparator}out.pdf');
      await JmPackager.packagePdf(
        imageFiles: [f1, f2],
        outputFile: pdfOut,
      );
      expect(pdfOut.existsSync(), isTrue);
      final pdfBytes = pdfOut.readAsBytesSync();
      expect(String.fromCharCodes(pdfBytes.take(5)), '%PDF-');
      expect(pdfBytes.length, greaterThan(200));
    } finally {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  test(
      'packageZip and packagePdf stream 120 mixed JPEG/RGBA-PNG pages with valid xref and store compression',
      () async {
    final tempDir = Directory.systemTemp.createTempSync('jm_packager_120_');
    try {
      final jpgSrc = img.Image(width: 48, height: 64);
      img.fill(jpgSrc, color: img.ColorRgb8(200, 120, 40));
      final jpgBytes = img.encodeJpg(jpgSrc, quality: 90);

      final rgbaPngSrc = img.Image(width: 40, height: 60, numChannels: 4);
      img.fill(rgbaPngSrc, color: img.ColorRgba8(10, 80, 220, 128));
      final pngBytes = img.encodePng(rgbaPngSrc);

      final jpgFile = File('${tempDir.path}${Platform.pathSeparator}sample.jpg')
        ..writeAsBytesSync(jpgBytes);
      final pngFile = File('${tempDir.path}${Platform.pathSeparator}sample.png')
        ..writeAsBytesSync(pngBytes);

      const totalPages = 120;
      final imageFiles = <File>[];
      final zipEntries = <({String archivePath, File file})>[];
      for (var i = 0; i < totalPages; i++) {
        final isJpg = i % 3 != 0;
        final file = isJpg ? jpgFile : pngFile;
        final ext = isJpg ? 'jpg' : 'png';
        imageFiles.add(file);
        zipEntries.add(
          (
            archivePath:
                '01_chapter/${(i + 1).toString().padLeft(5, '0')}.$ext',
            file: file,
          ),
        );
      }

      final pdfOut = File('${tempDir.path}${Platform.pathSeparator}large.pdf');
      final pdfProgress = <(int, int)>[];
      await JmPackager.packagePdf(
        imageFiles: imageFiles,
        outputFile: pdfOut,
        onProgress: (completed, total) => pdfProgress.add((completed, total)),
      );
      expect(pdfOut.existsSync(), isTrue);
      expect(File('${pdfOut.path}.part').existsSync(), isFalse);
      expect(
        pdfProgress,
        [for (var i = 1; i <= totalPages; i++) (i, totalPages)],
      );

      final pdfBytes = pdfOut.readAsBytesSync();
      final pdfText = latin1.decode(pdfBytes);
      expect(pdfText.startsWith('%PDF-1.4\n'), isTrue);
      expect(pdfText.trimRight().endsWith('%%EOF'), isTrue);
      expect(pdfText.contains('/Count $totalPages'), isTrue);
      expect(pdfText.contains('/Filter /DCTDecode'), isTrue);
      expect(pdfText.contains('/Filter /FlateDecode'), isTrue);

      // 解析 startxref 与 xref 表，校验全部对象的字节偏移精准指向 `$id 0 obj`。
      final startXrefMatch =
          RegExp(r'startxref\s+(\d+)\s+%%EOF').firstMatch(pdfText);
      expect(startXrefMatch, isNotNull);
      final xrefOffset = int.parse(startXrefMatch!.group(1)!);
      final xrefSection = pdfText.substring(xrefOffset);
      final xrefLines = xrefSection.split('\n');
      expect(xrefLines[0], 'xref');
      final headerParts = xrefLines[1].trim().split(' ');
      final totalObjects = int.parse(headerParts[1]);
      expect(totalObjects, 3 + totalPages * 3);
      expect(xrefLines[2], '0000000000 65535 f ');

      for (var id = 1; id < totalObjects; id++) {
        final line = xrefLines[2 + id];
        expect(line.length, 19); // 不含 '\n' 的 19 字节
        final objOffset = int.parse(line.substring(0, 10));
        final expectedHeader = '$id 0 obj\n';
        final actualHeader = ascii.decode(
          pdfBytes.sublist(objOffset, objOffset + expectedHeader.length),
        );
        expect(actualHeader, expectedHeader, reason: 'Object $id offset mismatch');
      }

      final zipOut = File('${tempDir.path}${Platform.pathSeparator}large.zip');
      final zipProgress = <(int, int)>[];
      await JmPackager.packageZip(
        entries: zipEntries,
        outputFile: zipOut,
        onProgress: (completed, total) => zipProgress.add((completed, total)),
      );
      expect(zipOut.existsSync(), isTrue);
      expect(File('${zipOut.path}.part').existsSync(), isFalse);
      expect(
        zipProgress,
        [for (var i = 1; i <= totalPages; i++) (i, totalPages)],
      );

      final decodedZip = ZipDecoder().decodeBytes(zipOut.readAsBytesSync());
      expect(decodedZip.files.length, totalPages);
      for (var i = 0; i < totalPages; i++) {
        final entry = decodedZip.files[i];
        final expectedBytes = i % 3 != 0 ? jpgBytes : pngBytes;
        expect(entry.name, zipEntries[i].archivePath);
        expect(entry.compression, CompressionType.none);
        expect(entry.content, expectedBytes);
      }
    } finally {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  test('packageZip preserves special characters in archivePath verbatim',
      () async {
    final tempDir = Directory.systemTemp.createTempSync('jm_packager_chars_');
    try {
      final sampleBytes = img.encodeJpg(img.Image(width: 8, height: 8));
      final f1 = File('${tempDir.path}${Platform.pathSeparator}00001.jpg')
        ..writeAsBytesSync(sampleBytes);
      const specialPath = '01_[白杨汉化组] 测试 100% #1 本子/00001.jpg';
      final zipOut = File('${tempDir.path}${Platform.pathSeparator}chars.zip');
      await JmPackager.packageZip(
        entries: [(archivePath: specialPath, file: f1)],
        outputFile: zipOut,
      );

      final decodedZip = ZipDecoder().decodeBytes(zipOut.readAsBytesSync());
      expect(decodedZip.files.single.name, specialPath);
      expect(decodedZip.files.single.content, sampleBytes);
    } finally {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  test('packageZip and packagePdf reject empty inputs with empty_package',
      () async {
    final tempDir = Directory.systemTemp.createTempSync('jm_packager_empty_');
    try {
      await expectLater(
        () => JmPackager.packageZip(
          entries: const [],
          outputFile: File('${tempDir.path}${Platform.pathSeparator}empty.zip'),
        ),
        throwsA(
          isA<JmDirectException>()
              .having((e) => e.code, 'code', 'empty_package'),
        ),
      );
      await expectLater(
        () => JmPackager.packagePdf(
          imageFiles: const [],
          outputFile: File('${tempDir.path}${Platform.pathSeparator}empty.pdf'),
        ),
        throwsA(
          isA<JmDirectException>()
              .having((e) => e.code, 'code', 'empty_package'),
        ),
      );
    } finally {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  test('packagePdf supports cancellation mid-packaging and cleans .part',
      () async {
    final tempDir = Directory.systemTemp.createTempSync('jm_packager_cancel_');
    try {
      final jpgBytes = img.encodeJpg(img.Image(width: 16, height: 16));
      final sampleFile = File('${tempDir.path}${Platform.pathSeparator}p.jpg')
        ..writeAsBytesSync(jpgBytes);
      final imageFiles = List<File>.filled(40, sampleFile);
      final pdfOut = File('${tempDir.path}${Platform.pathSeparator}cancel.pdf');
      final cancelToken = JmPackageCancelToken();

      await expectLater(
        () => JmPackager.packagePdf(
          imageFiles: imageFiles,
          outputFile: pdfOut,
          cancelToken: cancelToken,
          onProgress: (completed, total) {
            if (completed >= 3) {
              cancelToken.cancel();
            }
          },
        ),
        throwsA(isA<JmPackageCancelledException>()),
      );
      expect(pdfOut.existsSync(), isFalse);
      expect(File('${pdfOut.path}.part').existsSync(), isFalse);
    } finally {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });
}
