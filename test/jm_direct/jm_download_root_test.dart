import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_download_root.dart';

void main() {
  test('only selects outputs below the chosen root', () async {
    final temp = await Directory.systemTemp.createTemp('jm-root-test');
    addTearDown(() => temp.delete(recursive: true));
    final root = await JmDownloadRoot.open('${temp.path}/selected');
    final page = await root.outputFile('${root.path}/album/page.png');
    expect(page.path, endsWith('page.png'));
    await expectLater(
      root.outputFile('${temp.path}/selected-other/page.png'),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(
      root.check(root.path),
      throwsA(isA<FileSystemException>()),
    );
  });
}
