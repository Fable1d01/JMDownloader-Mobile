import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/local_file_opener.dart';

void main() {
  test('LocalAlbumFiles.scan sorts chapters/images, skips .work, and lists pdf/zip',
      () async {
    final tempDir = Directory.systemTemp.createTempSync('jm_scan_test_');
    try {
      final ch1 = Directory('${tempDir.path}${Platform.pathSeparator}01_第一话')
        ..createSync();
      final ch2 = Directory('${tempDir.path}${Platform.pathSeparator}02_第二话')
        ..createSync();
      final work = Directory('${tempDir.path}${Platform.pathSeparator}.work')
        ..createSync();

      File('${ch1.path}${Platform.pathSeparator}00002.png').writeAsBytesSync([1]);
      File('${ch1.path}${Platform.pathSeparator}00001.png').writeAsBytesSync([1]);
      File('${ch2.path}${Platform.pathSeparator}00001.jpg').writeAsBytesSync([1]);
      File('${work.path}${Platform.pathSeparator}99999.png').writeAsBytesSync([1]);

      File('${tempDir.path}${Platform.pathSeparator}b.zip').writeAsBytesSync([1]);
      File('${tempDir.path}${Platform.pathSeparator}a.pdf').writeAsBytesSync([1]);

      final result = await LocalAlbumFiles.scan(tempDir.path);

      expect(result.chapters.map((c) => c.title), ['第一话', '第二话']);
      expect(
        result.chapters[0].imageFiles.map((f) => f.uri.pathSegments.last),
        ['00001.png', '00002.png'],
      );
      expect(
        result.chapters[1].imageFiles.map((f) => f.uri.pathSegments.last),
        ['00001.jpg'],
      );
      expect(
        result.packageFiles.map((f) => f.uri.pathSegments.last),
        ['a.pdf', 'b.zip'],
      );
    } finally {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  test('LocalAlbumFiles.scan returns empty for missing directory', () async {
    final result = await LocalAlbumFiles.scan(
      '${Directory.systemTemp.path}${Platform.pathSeparator}nonexistent_jm_dir_xyz',
    );
    expect(result.isEmpty, isTrue);
  });
}
