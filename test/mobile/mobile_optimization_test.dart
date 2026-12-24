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

class _FlakyStore extends MemoryReadingProgressStore {
  int attempts = 0;
  @override
  Future<void> save(List<ReadingProgress> entries) async {
    if (++attempts == 1) throw const FileSystemException('temporary error');
    await super.save(entries);
  }
}

void main() {
  test(
    'a failed progress save can be retried without another page turn',
    () async {
      final store = _FlakyStore();
      final controller = ReadingProgressController(store: store);
      addTearDown(controller.dispose);
      controller.record(
        ReadingProgress(
          albumId: '42',
          title: 'Book',
          outputDir: '/tmp',
          chapterIndex: 0,
          chapterTitle: 'One',
          pageIndex: 3,
          totalPages: 8,
          updatedAt: DateTime.now(),
        ),
      );
      await controller.flush();
      await controller.flush();
      expect((await store.load()).single.pageIndex, 3);
    },
  );

  test(
    'v1 progress migrates by folder ID and survives reading another batch',
    () async {
      final dir = Directory.systemTemp.createTempSync('jm-progress-ids-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = JsonFileReadingProgressStore(directory: dir);
      final original = ReadingProgress.tryFromJson({
        'album_id': '123',
        'cover_url': 'https://example.test/cover.png',
        'output_dir': dir.path,
        'chapter_index': 1,
        'chapter_title': 'Same',
        'output_entries': ['01_Same_P100', '02_Same_P101'],
        'page_index': 7,
        'total_pages': 10,
      })!;
      expect(original.chapterId, '101');
      expect(original.pageFor('102'), isNull);
      final controller = ReadingProgressController(store: store);
      addTearDown(controller.dispose);
      controller.record(original);
      controller.record(
        ReadingProgress(
          albumId: '123',
          title: 'Book',
          outputDir: dir.path,
          photoId: '102',
          chapterIndex: 0,
          chapterTitle: 'Same',
          pageIndex: 1,
          totalPages: 4,
          updatedAt: DateTime.now(),
        ),
      );
      await controller.flush();
      final restored = (await store.load()).single;
      expect(restored.chapterId, '102');
      expect(restored.coverUrl, 'https://example.test/cover.png');
      expect(restored.pageFor('101'), 7);
      expect(restored.pageFor('102'), 1);
      expect(restored.pageFor('100'), isNull);
      const batch = [
        LocalComicChapter(title: 'Same', photoId: '101', imageFiles: []),
        LocalComicChapter(title: 'Same', photoId: '100', imageFiles: []),
      ];
      expect(restored.findChapter(batch), -1);
      expect(restored.lastReadIn(batch.reversed.toList()), 1);
      expect(original.findChapter(batch), 0);
    },
  );

  test(
    'JsonFileMobilePreferencesStore persists and restores preferences',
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

  test('JmMobileClient.public covers never receive API cookies, even before redirects',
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
    expect(authedHeaders, isNot(contains('Cookie')));
    for (final target in <String?>[client.authOrigin, '${client.authOrigin}:8443/path', null, 'file:///local']) {
      expect(client.imageRequestHeaders(target), isNot(contains('Cookie')));
    }
    expect(client.cookies['AVS'], 'secret123');
  });

  testWidgets('zooming a paged image disables page swipes and edge taps', (tester) async {
    tester.view.physicalSize = const Size(400, 880);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('jm-zoom-fixture-');
    addTearDown(() => dir.deleteSync(recursive:true));
    final file = File('${dir.path}/image.png')..writeAsBytesSync(img.encodePng(img.Image(width:200,height:200)));
    final prefs = MobilePreferencesController()..setReaderMode(ReaderMode.paged);
    final progress = ReadingProgressController();
    await tester.pumpWidget(MaterialApp(home:MobileComicReaderPage(
      title:'fixture', albumId:'1', outputDir:dir.path, preferencesController:prefs,
      progressController:progress, chapters:[LocalComicChapter(title:'chapter',photoId:'2',imageFiles:[file,file])],
    )));
    await tester.pumpAndSettle();
    final viewer = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer).first);
    viewer.transformationController!.value = Matrix4.diagonal3Values(2,2,1);
    await tester.pump();
    expect(tester.widget<PageView>(find.byType(PageView)).physics, isA<NeverScrollableScrollPhysics>());
    await tester.tapAt(const Offset(395,420));
    await tester.pump(const Duration(milliseconds:350));
    await tester.pumpAndSettle();
    expect(progress.progressForAlbum('1')!.pageIndex,0);
    viewer.transformationController!.value = Matrix4.identity();
    await tester.pump();
    expect(tester.widget<PageView>(find.byType(PageView)).physics, isNot(isA<NeverScrollableScrollPhysics>()));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds:1));
    progress.dispose();
    await prefs.flush();
    prefs.dispose();
  });

  testWidgets(
    'vertical resume retains the requested page until the reader scrolls',
    (tester) async {
      tester.view.physicalSize = const Size(400, 880);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final dir = Directory.systemTemp.createTempSync('jm-resume-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final png = img.encodePng(img.Image(width: 400, height: 160));
      final files = [
        for (var i = 1; i <= 61; i++)
          File('${dir.path}/$i.png')..writeAsBytesSync(png),
      ];
      final progress = ReadingProgressController();
      await tester.pumpWidget(
        MaterialApp(
          home: MobileComicReaderPage(
            title: 'Book',
            albumId: '100',
            outputDir: dir.path,
            initialPageIndex: 55,
            chapters: [
              LocalComicChapter(title: 'A', photoId: '101', imageFiles: files),
            ],
            progressController: progress,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(progress.progressForAlbum('100')?.pageIndex, 55);
      expect(find.text('56 / 61'), findsOneWidget);
      // Cold image frames must reserve a visible slot for the target itself.
      final target = ResizeImage.resizeIfNeeded(400, null, FileImage(files[55]));
      final page = find.byWidgetPredicate((w) => w is Image && w.image == target);
      final rect = tester.getRect(page);
      expect(rect.bottom, greaterThan(80));
      expect(rect.top, lessThan(800));

      await tester.dragFrom(const Offset(200, 780), const Offset(0, -660));
      await tester.pumpAndSettle();
      final afterScroll = progress.progressForAlbum('100')!.pageIndex;
      expect(afterScroll, greaterThan(55));
      expect(find.text('${afterScroll + 1} / 61'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      progress.dispose();
    },
  );

  testWidgets(
    'short decoded pages cannot displace an explicit jump, chapter or mode change',
    (tester) async {
      tester.view.physicalSize = const Size(400, 880);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final dir = Directory.systemTemp.createTempSync('jm-resume-short-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final png = img.encodePng(img.Image(width: 400, height: 160));
      final file = File('${dir.path}/short.png')..writeAsBytesSync(png);
      final target = File('${dir.path}/target.png')..writeAsBytesSync(png);
      final files = List.filled(61, file)..[55] = target;
      final progress = ReadingProgressController();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final context = tester.element(find.byType(Scaffold));
      final image = ResizeImage.resizeIfNeeded(400, null, FileImage(target));
      await tester.runAsync(() async {
        await precacheImage(image, context);
        await precacheImage(
          ResizeImage.resizeIfNeeded(400, null, FileImage(file)), context,
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          home: MobileComicReaderPage(
            title: 'Book',
            albumId: '100',
            outputDir: dir.path,
            initialPageIndex: 55,
            chapters: [
              for (final id in ['101', '102'])
                LocalComicChapter(title: id, photoId: id, imageFiles: files),
            ],
            progressController: progress,
          ),
        ),
      );
      await tester.pumpAndSettle();
      void check(int page) {
        expect(find.text('$page / 61'), findsOneWidget);
        expect(progress.progressForAlbum('100')?.pageIndex, page - 1);
      }
      check(56);
      final visible = tester.getRect(
        find.byWidgetPredicate((w) => w is Image && w.image == image),
      );
      expect(visible.height, 160);
      expect(visible.top, closeTo(0, 1));
      tester.view.physicalSize = const Size(400, 780);
      await tester.pumpAndSettle();
      check(56);
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChangeEnd!(61);
      await tester.pumpAndSettle();
      check(61);
      await tester.tap(find.text('下一章'));
      await tester.pumpAndSettle();
      check(1);
      await tester.tap(find.text('上一章'));
      await tester.pumpAndSettle();
      check(61);
      await tester.tap(find.byTooltip('阅读设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('翻页'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ReaderMode.vertical.label));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      check(61);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      progress.dispose();
    },
  );

  testWidgets('switching chapters restores each page independently', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('jm-switch-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final png = img.encodePng(img.Image(width: 24, height: 32));
    final files = [
      for (var i = 1; i <= 3; i++)
        File('${dir.path}/$i.png')..writeAsBytesSync(png),
    ];
    final prefs = MobilePreferencesController()
      ..setReaderMode(ReaderMode.paged);
    final progress = ReadingProgressController();
    await tester.pumpWidget(
      MaterialApp(
        home: MobileComicReaderPage(
          title: 'Book',
          albumId: '100',
          outputDir: dir.path,
          initialPageIndex: 1,
          chapters: [
            for (final id in ['101', '102'])
              LocalComicChapter(title: 'Same', photoId: id, imageFiles: files),
          ],
          preferencesController: prefs,
          progressController: progress,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一章'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.tap(find.text('上一章'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    expect(progress.progressForAlbum('100')!.pageFor('102'), 0);
    await tester.pumpWidget(const SizedBox.shrink());
    progress.dispose();
    prefs.dispose();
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
