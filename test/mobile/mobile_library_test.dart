import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmdownloader_app/features/download/download_controller.dart';
import 'package:jmdownloader_app/features/settings/settings_controller.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/local_file_opener.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/local_library.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_comic_reader_page.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_library_page.dart';
import 'package:jmdownloader_app/ui/mobile/reading_progress_store.dart';
import 'package:path/path.dart' as p;
import '../support/fake_download_api.dart';
import '../support/fake_settings_api.dart';

class _Opener extends LocalFileOpener {
  final files = <String>[];
  @override
  Future<bool> openFile(String filePath, {String? mimeType}) async {
    files.add('${p.basename(filePath)} $mimeType');
    return true;
  }
}

void main() {
  late Directory temp, album, chapter;
  late LocalLibrary library;
  late ReadingProgressController progress;
  late _Opener opener;
  late FakeDownloadApi downloadApi;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('jm-library-widget-');
    album = Directory(p.join(temp.path, 'Test_JM0012'))..createSync();
    chapter = Directory(p.join(album.path, '01_First_P11'))..createSync();
    final image = img.encodePng(img.Image(width: 40, height: 60));
    for (final n in [1, 2, 3]) {
      File(p.join(chapter.path, '$n.png')).writeAsBytesSync(image);
    }
    File(p.join(chapter.path, '.jm-pages.json')).writeAsStringSync(
      jsonEncode({
        'version': 1,
        'format': 'png',
        'pages': ['2.png', '1.png'],
      }),
    );
    File(p.join(album.path, 'export.pdf')).writeAsStringSync('pdf');
    progress = ReadingProgressController();
    opener = _Opener();
  });
  tearDown(() {
    library.dispose();
    progress.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<void> show(WidgetTester tester, {int count = 1}) async {
    library = LocalLibrary();
    tester.view.physicalSize = const Size(390, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = FakeSettingsApi();
    api.current = api.current.copyWith(downloadDir: temp.path);
    final settings = SettingsController(api: api);
    await settings.load();
    downloadApi = FakeDownloadApi();
    final downloads = DownloadController(api: downloadApi);
    addTearDown(settings.dispose);
    addTearDown(downloads.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MobileLibraryPage(
          library: library,
          progress: progress,
          isActive: true,
          settings: settings,
          downloads: downloads,
          opener: opener,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(library.warning, isEmpty);
    expect(
      library.books,
      hasLength(count),
      reason: settings.settings?.downloadDir,
    );
    expect(find.byTooltip('作品操作'), findsNWidgets(count));
  }

  testWidgets(
    'search, ordered file list and offline resume use the same committed pages',
    (tester) async {
      progress.record(
        ReadingProgress(
          albumId: '0012',
          title: 'Test',
          outputDir: album.path,
          photoId: '11',
          chapterIndex: 0,
          chapterTitle: 'First',
          pageIndex: 1,
          totalPages: 2,
          updatedAt: DateTime.now(),
        ),
      );
      await show(tester);
      await tester.enterText(find.byType(TextField), 'missing');
      await tester.pumpAndSettle();
      expect(find.text('没有匹配的作品'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'jm0012');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('章节目录'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('章节文件清单'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('2.png')).dy,
        lessThan(tester.getTopLeft(find.text('1.png')).dy),
      );
      expect(find.text('3.png'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('继续阅读'));
      await tester.pumpAndSettle();
      final reader = tester.widget<MobileComicReaderPage>(
        find.byType(MobileComicReaderPage),
      );
      expect(reader.initialPageIndex, 1);
      expect(reader.chapters.single.photoId, '11');
      expect(reader.chapters.single.imageFiles.map((f) => p.basename(f.path)), [
        '2.png',
        '1.png',
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
  );

  testWidgets(
    'package opening is explicit and removed albums cannot launch stale entries',
    (tester) async {
      await show(tester);
      await tester.tap(find.text('Test'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('export.pdf'));
      await tester.pumpAndSettle();
      expect(opener.files, ['export.pdf application/pdf']);
      album.deleteSync(recursive: true);
      await tester.tap(find.text('Test'));
      await tester.pumpAndSettle();
      expect(find.text('暂无本地作品'), findsOneWidget);
      expect(find.byType(MobileComicReaderPage), findsNothing);
      expect(opener.files, hasLength(1));
    },
  );

  void savePosition({String? path}) {
    progress.record(
      ReadingProgress(
        albumId: '0012',
        title: 'Test',
        outputDir: path ?? album.path,
        photoId: '11',
        chapterIndex: 0,
        chapterTitle: 'First',
        pageIndex: 1,
        totalPages: 2,
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> openDelete(WidgetTester tester) async {
    await tester.tap(find.byTooltip('作品操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除本地作品'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'cancelling preserves files, confirming deletes local data and progress only',
    (tester) async {
      savePosition();
      await show(tester);
      await openDelete(tester);
      expect(find.textContaining(album.path), findsOneWidget);
      expect(find.textContaining('3 张图片'), findsOneWidget);
      expect(find.textContaining('1 个 PDF 或 ZIP'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(album.existsSync(), isTrue);
      expect(progress.progressForAlbum('0012')!.pageIndex, 1);
      await openDelete(tester);
      await tester.tap(find.text('永久删除'));
      await tester.pumpAndSettle();
      expect(album.existsSync(), isFalse);
      expect(progress.progressForAlbum('0012'), isNull);
      expect(downloadApi.deleted, isEmpty);
      expect(downloadApi.cleared, isFalse);
      expect(find.text('暂无本地作品'), findsOneWidget);
      await tester.tap(find.byTooltip('重新扫描书库'));
      await tester.pumpAndSettle();
      expect(find.text('暂无本地作品'), findsOneWidget);
    },
  );

  testWidgets(
    'choosing another copy leaves the first folder and its read position intact',
    (tester) async {
      final other = Directory(p.join(temp.path, 'Other_JM0012'))..createSync();
      File(p.join(other.path, 'archive.zip')).writeAsStringSync('zip');
      savePosition();
      await show(tester);
      await openDelete(tester);
      expect(find.text('选择要删除的目录'), findsOneWidget);
      await tester.tap(find.text(other.path));
      await tester.pumpAndSettle();
      expect(find.textContaining(other.path), findsOneWidget);
      await tester.tap(find.text('永久删除'));
      await tester.pumpAndSettle();
      expect(other.existsSync(), isFalse);
      expect(Directory(chapter.path).existsSync(), isTrue);
      expect(library.pathsFor('0012'), [album.path]);
      expect(progress.progressForAlbum('0012')!.pageIndex, 1);
    },
  );

  testWidgets('a file added with the dialog open cancels the deletion', (
    tester,
  ) async {
    savePosition();
    await show(tester);
    await openDelete(tester);
    final added = File(p.join(album.path, 'another.zip'))
      ..writeAsStringSync('new');
    await tester.tap(find.text('永久删除'));
    await tester.pumpAndSettle();
    expect(find.textContaining('作品文件已变化'), findsOneWidget);
    expect(added.readAsStringSync(), 'new');
    expect(chapter.existsSync(), isTrue);
    expect(progress.progressForAlbum('0012')!.pageIndex, 1);
  });
  testWidgets('progress saved through a storage alias is also removed', (
    tester,
  ) async {
    final alias = Link(p.join(temp.path, 'alias'))..createSync(album.path);
    try {
      savePosition(path: alias.path);
      await show(tester);
      await openDelete(tester);
      await tester.tap(find.text('永久删除'));
      await tester.pumpAndSettle();
      expect(album.existsSync(), isFalse);
      expect(progress.progressForAlbum('0012'), isNull);
    } finally {
      alias.deleteSync();
    }
  });

  Directory addBook(String name) {
    final dir = Directory(p.join(temp.path, name))..createSync();
    File(p.join(dir.path, 'archive.zip')).writeAsStringSync('zip');
    return dir;
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  testWidgets('grid, filters and sorting preserve direct resume', (tester) async {
    addBook('Another_JM0023');
    savePosition();
    await show(tester, count: 2);
    await tester.tap(find.byTooltip('网格视图'));
    await tester.pumpAndSettle();
    expect(find.byType(SliverGrid), findsOneWidget);
    await tester.tap(find.byTooltip('书库排序'));
    await tester.pumpAndSettle();
    await tap(tester, '作品名称');
    expect(tester.getTopLeft(find.text('Another')).dx, lessThan(tester.getTopLeft(find.text('Test')).dx));
    await tester.tap(find.byTooltip('书库排序'));
    await tester.pumpAndSettle();
    await tap(tester, '最近阅读');
    expect(tester.getTopLeft(find.text('Test')).dx, lessThan(tester.getTopLeft(find.text('Another')).dx));
    await tester.tap(find.byTooltip('书库排序'));
    await tester.pumpAndSettle();
    await tap(tester, '占用空间');
    expect(find.textContaining('KB'), findsNWidgets(2));
    await tester.tap(find.byTooltip('阅读筛选'));
    await tester.pumpAndSettle();
    await tap(tester, '已读');
    expect(find.text('Another'), findsNothing);
    await tap(tester, 'Test');
    expect(tester.widget<MobileComicReaderPage>(find.byType(MobileComicReaderPage)).initialPageIndex, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    'select all is limited to visible results, cancel preserves selection',
    (tester) async {
      final extra = addBook('TestTwo_JM0023');
      final keep = addBook('Unrelated_JM0034');
      savePosition();
      await show(tester, count: 3);
      await tester.longPress(find.text('Unrelated'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 部'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Test');
      await tester.pumpAndSettle();
      expect(find.text('已选 0 部'), findsOneWidget);
      await tap(tester, '全选');
      await tap(tester, '取消全选');
      expect(find.text('已选 0 部'), findsOneWidget);
      await tap(tester, '全选');
      await tap(tester, '删除所选（2）');
      expect(find.textContaining('2 个目录中的 3 张图片、2 个 PDF'), findsOneWidget);
      expect(find.textContaining(keep.path), findsNothing);
      await tap(tester, '取消');
      expect(find.text('已选 2 部'), findsOneWidget);
      expect(extra.existsSync(), isTrue);
      expect(progress.progressForAlbum('0012'), isNotNull);
      await tap(tester, '删除所选（2）');
      await tap(tester, '永久删除');
      expect(album.existsSync() || extra.existsSync(), isFalse);
      expect(keep.existsSync(), isTrue);
      expect(progress.progressForAlbum('0012'), isNull);
      expect(downloadApi.deleted, isEmpty);
      expect(find.text('本地书库'), findsOneWidget);
      // The controller's initial save queue was created in setUp outside
      // the widget clock. Let the pending progress write complete.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(find.textContaining('已删除本地文件'), findsOneWidget);
      await tester.tap(find.byTooltip('清除搜索'));
      await tester.pumpAndSettle();
      expect(find.text('Unrelated'), findsOneWidget);
    },
  );

  testWidgets('unchecking a copy preserves its files and saved position', (
    tester,
  ) async {
    final copy = addBook('Copy_JM0012');
    savePosition();
    await show(tester);
    await tester.tap(find.byTooltip('多选'));
    await tester.pumpAndSettle();
    await tap(tester, '全选');
    expect(find.text('删除所选（1 部 · 2 个目录）'), findsOneWidget);
    await tap(tester, album.path);
    await tap(tester, '删除所选（1）');
    expect(find.textContaining(copy.path), findsWidgets);
    await tap(tester, '永久删除');
    expect(copy.existsSync(), isFalse);
    expect(chapter.existsSync(), isTrue);
    expect(progress.progressForAlbum('0012')!.pageIndex, 1);
  });

  testWidgets(
    'partial failure keeps changed book checked and preserves its progress',
    (tester) async {
      final extra = addBook('Extra_JM0023');
      savePosition();
      await show(tester, count: 2);
      await tester.tap(find.byTooltip('多选'));
      await tester.pumpAndSettle();
      await tap(tester, '全选');
      await tap(tester, '删除所选（2）');
      File(p.join(album.path, 'new.zip')).writeAsStringSync('new');
      await tap(tester, '永久删除');
      expect(find.textContaining('失败 1 个'), findsOneWidget);
      expect(find.text('已选 1 部'), findsOneWidget);
      expect(extra.existsSync(), isFalse);
      expect(chapter.existsSync(), isTrue);
      expect(progress.progressForAlbum('0012'), isNotNull);
    },
  );
}
