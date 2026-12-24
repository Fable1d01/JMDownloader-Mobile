import 'dart:io';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmdownloader_app/features/album_detail/models.dart';
import 'package:jmdownloader_app/features/download/download_controller.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/local_file_opener.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_comic_reader_page.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_downloads_page.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_theme.dart';
import 'package:jmdownloader_app/ui/mobile/reading_progress_store.dart';

import '../support/fake_download_api.dart';

class _RecordingFileOpener extends LocalFileOpener {
  _RecordingFileOpener();

  final List<({String path, String? mimeType})> openedFiles = [];
  final List<String> openedDirs = [];
  bool nextResult = true;

  @override
  Future<bool> openFile(String filePath, {String? mimeType}) async {
    openedFiles.add((path: filePath, mimeType: mimeType));
    return nextResult;
  }

  @override
  Future<bool> openDirectory(String dirPath) async {
    openedDirs.add(dirPath);
    return nextResult;
  }
}

class _SlowDeletion extends FakeDownloadApi {
  final operation = Completer<void>();
  @override
  Future<void> deleteDownload(String taskId) => operation.future;
}

void main() {
  testWidgets('history deletion stays hidden while pending; error restores the card', (tester) async {
    final api = _SlowDeletion()..history = const [DownloadTask(taskId:'delete-me', albumId:'1',
      photoIds:[], status:'completed', title:'fixture task', downloaded:1,total:1,error:'')];
    final controller = DownloadController(api:api);
    await controller.loadHistory();
    await tester.pumpWidget(MaterialApp(home:MobileDownloadsPage(controller:controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已完成 (1)'));
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('delete-me'));
    tester.widget<Dismissible>(card).onDismissed!(DismissDirection.endToStart);
    await tester.pump();
    await tester.pump(const Duration(seconds:5));
    expect(card, findsNothing);
    api.operation.completeError(const FileSystemException('fixture failure'));
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    expect(find.textContaining('删除记录失败'),findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('stopped tasks are separated and bulk retry excludes cancellations', (tester) async {
    DownloadTask task(String id, String status) => DownloadTask(
      taskId: id, albumId: id, photoIds: const [], status: status,
      downloaded: 0, total: 1, error: '', title: '任务$id',
    );
    final api = FakeDownloadApi()..history = [
      task('task-1', 'failed'), task('2', 'failed'), task('3', 'cancelled'), task('4', 'completed'),
    ];
    final controller = DownloadController(api: api);

    await controller.loadHistory();
    await tester.pumpWidget(MaterialApp(home: MobileDownloadsPage(controller: controller)));
    await tester.pumpAndSettle();
    expect(find.text('已完成 (1)'), findsOneWidget);
    await tester.tap(find.text('异常 (3)'));
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsNWidgets(2));
    expect(find.text('恢复'), findsOneWidget);
    await tester.tap(find.text('重试全部失败任务 (2)'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.retried, ['task-1', '2']);
    expect(controller.activeTasks, isNotEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets(
    'another batch starts on page one without losing the old chapter',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('jm-batch-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final chapter = Directory('${dir.path}/04_Other_P126')..createSync();
      final png = img.encodePng(img.Image(width: 20, height: 40));
      for (var i = 1; i <= 3; i++) {
        File('${chapter.path}/0000$i.png').writeAsBytesSync(png);
      }
      final progress = ReadingProgressController();
      progress.record(
        ReadingProgress(
          albumId: '123',
          title: 'Book',
          outputDir: dir.path,
          outputEntries: const ['02_First_P124'],
          chapterIndex: 0,
          chapterTitle: 'First',
          pageIndex: 2,
          totalPages: 3,
          updatedAt: DateTime.now(),
        ),
      );
      final api = FakeDownloadApi()
        ..history = [
          DownloadTask(
            taskId: 'later',
            albumId: '123',
            photoIds: const ['126'],
            status: 'completed',
            downloaded: 3,
            total: 3,
            error: '',
            title: 'Other batch',
            outputDir: dir.path,
            outputEntries: const ['04_Other_P126'],
          ),
        ];
      final controller = DownloadController(api: api);
      await controller.loadHistory();
      await tester.pumpWidget(
        MaterialApp(
          home: MobileDownloadsPage(
            controller: controller,
            readingProgressController: progress,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('已完成 (1)'));
      await tester.pumpAndSettle();
      expect(find.textContaining('读到 First'), findsNothing);
      await tester.tap(find.textContaining('Other batch').first);
      await tester.pumpAndSettle();
      final reader = tester.widget<MobileComicReaderPage>(
        find.byType(MobileComicReaderPage),
      );
      expect(reader.initialPageIndex, 0);
      expect(progress.progressForAlbum('123')!.pageFor('124'), 2);
      expect(progress.progressForAlbum('123')!.chapterId, '126');
      await tester.pumpWidget(const SizedBox.shrink());
      progress.dispose();
      controller.dispose();
    },
  );

  testWidgets(
    'MobileDownloadsPage opens images in reader, pdf/zip externally, and opens folder from menu',
      (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('jm_mobile_open_');
    try {
      final imagesDir =
          Directory('${tempDir.path}${Platform.pathSeparator}images_album')
            ..createSync();
      final ch1 = Directory('${imagesDir.path}${Platform.pathSeparator}01_第一话')
        ..createSync();
      final samplePng = img.encodePng(img.Image(width: 20, height: 30));
      File('${ch1.path}${Platform.pathSeparator}00001.png')
          .writeAsBytesSync(samplePng);

      final pdfDir =
          Directory('${tempDir.path}${Platform.pathSeparator}pdf_album')
            ..createSync();
      final pdfFile = File('${pdfDir.path}${Platform.pathSeparator}merged.pdf')
        ..writeAsBytesSync([37, 80, 68, 70]);

      File('${pdfDir.path}${Platform.pathSeparator}another-selection.pdf')
          .writeAsBytesSync([37, 80, 68, 70]);
      final zipDir =
          Directory('${tempDir.path}${Platform.pathSeparator}zip_album')
            ..createSync();
      File('${zipDir.path}${Platform.pathSeparator}01_ch1.zip')
          .writeAsBytesSync([80, 75]);
      File('${zipDir.path}${Platform.pathSeparator}02_ch2.zip')
          .writeAsBytesSync([80, 75]);

      final missingDir = '${tempDir.path}${Platform.pathSeparator}deleted_dir';

      final api = FakeDownloadApi()
        ..history = [
          DownloadTask(
            taskId: 't-img',
            albumId: '101',
            photoIds: const [],
            status: 'completed',
            downloaded: 1,
            total: 1,
            error: '',
            title: '图片本子',
            outputDir: imagesDir.path,
            outputFormat: 'images',
          ),
          DownloadTask(
            taskId: 't-pdf',
            albumId: '102',
            photoIds: const [],
            status: 'completed',
            downloaded: 1,
            total: 1,
            error: '',
            title: 'PDF本子',
            outputDir: pdfDir.path,
            outputEntries: const ['merged.pdf'],
            outputFormat: 'pdf',
            merge: true,
          ),
          DownloadTask(
            taskId: 't-zip',
            albumId: '103',
            photoIds: const [],
            status: 'completed',
            downloaded: 2,
            total: 2,
            error: '',
            title: 'ZIP分章本子',
            outputDir: zipDir.path,
            outputFormat: 'zip',
          ),
          DownloadTask(
            taskId: 't-missing',
            albumId: '104',
            photoIds: const [],
            status: 'completed',
            downloaded: 1,
            total: 1,
            error: '',
            title: '已删除本子',
            outputDir: missingDir,
            outputFormat: 'images',
          ),
        ];

      final controller = DownloadController(api: api);
      await controller.loadHistory();
      final opener = _RecordingFileOpener();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildMobileLightTheme(),
          home: MobileDownloadsPage(
            controller: controller,
            fileOpener: opener,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 切到「已完成」Tab。
      await tester.tap(find.text('已完成 (4)'));
      await tester.pumpAndSettle();

      // 1) 通过溢出菜单点击「在文件管理器中打开」。
      await tester.tap(find.byTooltip('更多操作').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('在文件管理器中打开'));
      await tester.pumpAndSettle();
      expect(opener.openedDirs, [imagesDir.path]);

      // 2) 点击已删除目录的本子，提示文件不存在。
      await tester.scrollUntilVisible(
        find.textContaining('已删除本子'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.textContaining('已删除本子'));
      await tester.pumpAndSettle();
      expect(find.text('本地文件不存在或已被删除'), findsOneWidget);

      // 3) 点击单文件 PDF 本子，直接调用外部打开。
      await tester.scrollUntilVisible(
        find.textContaining('PDF本子'),
        -200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.textContaining('PDF本子'));
      await tester.pumpAndSettle();
      expect(opener.openedFiles.single.path, pdfFile.path);
      expect(opener.openedFiles.single.mimeType, 'application/pdf');

      // 4) 点击多文件 ZIP 本子，弹出章节包选择 BottomSheet。
      await tester.tap(find.textContaining('ZIP分章本子'));
      await tester.pumpAndSettle();
      expect(find.text('02_ch2.zip'), findsOneWidget);
      await tester.tap(find.text('02_ch2.zip'));
      await tester.pumpAndSettle();
      expect(opener.openedFiles.last.path, endsWith('02_ch2.zip'));
      expect(opener.openedFiles.last.mimeType, 'application/zip');

      // 5) 点击图片本子，进入内置漫画阅读器。
      await tester.scrollUntilVisible(
        find.textContaining('图片本子'),
        -200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.textContaining('图片本子'));
      await tester.pumpAndSettle();
      expect(find.byType(MobileComicReaderPage), findsOneWidget);
      expect(find.text('1 / 1'), findsOneWidget);
    } finally {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  testWidgets(
      'MobileDownloadsPage shows active page counts/percentage and supports undo delete',
      (tester) async {
    final api = FakeDownloadApi()
      ..history = const [
        DownloadTask(
          taskId: 't-active',
          albumId: '201',
          photoIds: [],
          status: 'running',
          downloaded: 2,
          total: 5,
          error: '',
          title: '进行中本子',
        ),
        DownloadTask(
          taskId: 't-done',
          albumId: '202',
          photoIds: [],
          status: 'completed',
          downloaded: 10,
          total: 10,
          error: '',
          title: '已完成本子',
        ),
      ];
    final controller = DownloadController(api: api, pollInterval: const Duration(hours: 1));
    await controller.loadHistory();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMobileLightTheme(),
        home: MobileDownloadsPage(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    // 进行中页展示页数和百分比。
    expect(find.text('2/5 页 · 40%'), findsOneWidget);

    // 切到「已完成」测试撤销删除。
    await tester.tap(find.text('已完成 (1)'));
    await tester.pumpAndSettle();

    await tester.drag(find.byKey(const ValueKey('t-done')), const Offset(-500, 0));
    await tester.pumpAndSettle();

    expect(find.text('已删除记录'), findsOneWidget);
    expect(api.deleted, isEmpty);

    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已完成本子'), findsOneWidget);
    expect(api.deleted, isEmpty);

    // 再次删除并不撤销，等待 4 秒后触发真实删除。
    await tester.drag(find.byKey(const ValueKey('t-done')), const Offset(-500, 0));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4, milliseconds: 200));
    await tester.pumpAndSettle();
    expect(api.deleted, ['t-done']);
    controller.dispose();
  });
}
