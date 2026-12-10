import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_mobile_client.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/local_file_opener.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_comic_reader_page.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_preferences.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_theme.dart';
import 'package:jmdownloader_app/ui/mobile/reading_progress_store.dart';

void main() {
  test('JsonFileMobilePreferencesStore persists and restores preferences',
      () async {
    final dir = Directory.systemTemp.createTempSync('jm_prefs_');
    addTearDown(() => dir.deleteSync(recursive: true));

    final store = JsonFileMobilePreferencesStore(directory: dir);
    final controller = MobilePreferencesController(store: store);
    await controller.load();
    expect(controller.themeMode, ThemeMode.system);

    controller.setThemeMode(ThemeMode.dark);
    controller.setUseDynamicColor(false);
    controller.setReaderMode(ReaderMode.paged);
    controller.setReaderBackground(ReaderBackground.paper);
    controller.setReaderTapToTurn(false);
    controller.setReaderKeepScreenOn(true);
    controller.setClipboardDetectEnabled(false);

    await controller.flush();

    final reloaded = MobilePreferencesController(
      store: JsonFileMobilePreferencesStore(directory: dir),
    );
    await reloaded.load();
    expect(reloaded.themeMode, ThemeMode.dark);
    expect(reloaded.useDynamicColor, isFalse);
    expect(reloaded.readerMode, ReaderMode.paged);
    expect(reloaded.readerBackground, ReaderBackground.paper);
    expect(reloaded.readerTapToTurn, isFalse);
    expect(reloaded.readerKeepScreenOn, isTrue);
    expect(reloaded.clipboardDetectEnabled, isFalse);
  });

  test('JsonFileReadingProgressStore persists and restores reading progress',
      () async {
    final dir = Directory.systemTemp.createTempSync('jm_progress_');
    addTearDown(() => dir.deleteSync(recursive: true));

    final store = JsonFileReadingProgressStore(directory: dir);
    final controller = ReadingProgressController(store: store);
    await controller.load();

    controller.record(
      ReadingProgress(
        albumId: '422866',
        title: '测试漫画',
        coverUrl: 'https://example.com/422866.jpg',
        outputDir: '/tmp/422866',
        chapterIndex: 1,
        chapterTitle: '第二话',
        pageIndex: 14,
        totalPages: 40,
        updatedAt: DateTime.utc(2026, 12, 9, 10, 0),
      ),
    );
    await controller.flush();

    final reloaded = ReadingProgressController(
      store: JsonFileReadingProgressStore(directory: dir),
    );
    await reloaded.load();
    final restored = reloaded.progressForAlbum('422866');
    expect(restored, isNotNull);
    expect(restored!.chapterIndex, 1);
    expect(restored.pageIndex, 14);
    expect(restored.summaryLabel, '第二话 · 15/40');
  });

  test('JmMobileClient.imageRequestHeaders includes image headers and session Cookie',
      () {
    final client = JmMobileClient(
      dio: Dio(),
      apiDomains: const ['auth.test'],
    );
    addTearDown(client.close);

    final anonHeaders = client.imageRequestHeaders(
      'https://cdn.example/media/albums/100_3x4.jpg',
    );
    expect(anonHeaders['Referer'], 'https://auth.test');
    expect(anonHeaders['X-Requested-With'], 'com.JMComic3.app');
    expect(anonHeaders.containsKey('Cookie'), isFalse);

    client.restoreAuthCookies(client.authOrigin, const ['AVS=secret123; Path=/']);
    final authedHeaders = client.imageRequestHeaders(
      'https://cdn.example/media/albums/100_3x4.jpg',
    );
    expect(authedHeaders['Cookie'], contains('AVS=secret123'));
  });

  testWidgets(
      'MobileComicReaderPage supports paged mode switch, slider jump, and records progress',
      (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('jm_reader_opt_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final samplePng = img.encodePng(img.Image(width: 20, height: 30));
    final pages = <File>[
      for (var i = 1; i <= 3; i++)
        File('${tempDir.path}${Platform.pathSeparator}0000$i.png')
          ..writeAsBytesSync(samplePng),
    ];

    final prefs = MobilePreferencesController();
    final progress = ReadingProgressController();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMobileLightTheme(),
        home: MobileComicReaderPage(
          title: '多页测试漫画',
          albumId: '999',
          outputDir: tempDir.path,
          chapters: [
            LocalComicChapter(title: '第一话', imageFiles: pages),
          ],
          preferencesController: prefs,
          progressController: progress,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('1 / 3'), findsOneWidget);
    expect(progress.progressForAlbum('999')?.pageIndex, 0);

    // 打开阅读设置面板并切换到翻页模式。
    await tester.tap(find.byTooltip('阅读设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('翻页'));
    await tester.pumpAndSettle();
    expect(prefs.readerMode, ReaderMode.paged);

    // 关闭设置面板。
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // 在翻页模式下通过 PageView 向右滑到第 2 页。
    await tester.drag(find.byType(PageView), const Offset(-550, 0));
    await tester.pumpAndSettle();

    expect(find.text('2 / 3'), findsOneWidget);
    expect(progress.progressForAlbum('999')?.pageIndex, 1);

    // 等待防抖定时器完成，避免测试结束有挂起 timer。
    await tester.pump(const Duration(milliseconds: 600));
  });
}
