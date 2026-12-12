import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmdownloader_app/features/album_detail/models.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_crypto.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_direct_store.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_download_engine.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_foreground_bridge.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_mobile_client.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_task_store.dart';

const String _srcWebpB64 =
    'UklGRjoAAABXRUJQVlA4TC0AAAAvJAAcALmM6H/sIqL/AUVt20A9X+NPugSmIG0DFu1PTJri4W9MwAH+ZN37bw8A';

/// aid=422866 + 00002.webp -> num=14 的 Python 黄金 RGB SHA-256。
const String _expectedNum14RgbSha256 =
    'e47cf1d044384b52f206219c35187b535c4d0b6dc7140978f5a89ad97398d137';

class _RecordingForegroundBridge implements JmForegroundServiceBridge {
  final List<({int active, int downloaded, int total, String title, String phase})>
      progress = [];
  final List<DownloadTask> finished = [];
  int idleCalls = 0;

  @override
  Future<void> onProgress({
    required int activeCount,
    required int downloaded,
    required int total,
    required String currentTitle,
    String phase = 'downloading',
  }) async {
    progress.add((
      active: activeCount,
      downloaded: downloaded,
      total: total,
      title: currentTitle,
      phase: phase,
    ));
  }

  @override
  Future<void> onTaskFinished(DownloadTask task) async {
    finished.add(task);
  }

  @override
  Future<void> onIdle() async {
    idleCalls++;
  }
}

void main() {
  test('JmDownloadEngine downloads images, packages zip/pdf, resumes checkpoints, and persists history',
      () async {
    const fixedTs = 1700566805;
    final tempDir = Directory.systemTemp.createTempSync('jm_engine_test_');
    final dataDir = Directory('${tempDir.path}${Platform.pathSeparator}data');
    final downloadRoot =
        Directory('${tempDir.path}${Platform.pathSeparator}downloads');

    final imageHits = <String, int>{};
    var failuresRemaining = 0;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) {
      final path = request.uri.path;
      final id = request.uri.queryParameters['id'];

      void replyJson(Object data) {
        final encoded = JmCrypto.encodeRespData(jsonEncode(data), fixedTs);
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'code': 200, 'data': encoded}))
          ..close();
      }

      if (path == '/setting') {
        replyJson({'jm3_version': '2.0.26'});
        return;
      }

      if (path == '/album') {
        replyJson({
          'id': 'catalog-alias',
          'name': '引擎测试本子',
          'author': ['作者甲'],
          'tags': ['全彩'],
          'description': '',
          'images': const [],
          'series': [
            {'id': '422866', 'name': '第一话', 'sort': '1'},
            {'id': '422867', 'name': '第二话', 'sort': '2'},
          ],
        });
        return;
      }

      if (path == '/chapter') {
        replyJson({
          'id': id,
          'name': id == '422866' ? '第一话' : '第二话',
          'series_id': '422866',
          'images': ['00001.webp', '00002.webp'],
        });
        return;
      }

      if (path == '/chapter_view_template') {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.html
          ..write('<script>var scramble_id = 220980;</script>')
          ..close();
        return;
      }

      if (path.startsWith('/media/photos/')) {
        imageHits[path] = (imageHits[path] ?? 0) + 1;
        if (failuresRemaining > 0 && path.endsWith('/00002.webp')) {
          failuresRemaining--;
          request.response
            ..statusCode = 500
            ..write('transient error')
            ..close();
          return;
        }
        request.response
          ..statusCode = 200
          ..add(base64.decode(_srcWebpB64))
          ..close();
        return;
      }

      request.response
        ..statusCode = 404
        ..close();
    });

    JmMobileClient makeClient() => JmMobileClient(
          scheme: 'http',
          autoUpdateDomains: false,
          apiDomains: ['127.0.0.1:${server.port}'],
          imageDomains: ['127.0.0.1:${server.port}'],
          nowSeconds: () => fixedTs,
        );

    final settingsStore = JsonFileDirectStore(
      directory: dataDir,
      defaultDownloadDir: downloadRoot.path,
    );
    final taskStore = JsonFileTaskStore(directory: dataDir);
    final bridge = _RecordingForegroundBridge();
    final engine = JmDownloadEngine(
      client: makeClient(),
      settingsStore: settingsStore,
      taskStore: taskStore,
      defaultDownloadDir: downloadRoot.path,
      foregroundBridge: bridge,
    );

    try {
      expect(defaultMobileSettings.imageFormat, 'jpg');

      // 1) 图片模式下载全本（2 章 x 2 页 = 4 张），并校验第 2 张图逐像素匹配 Python。
      await settingsStore.saveSettings(
        defaultMobileSettings.copyWith(
          downloadDir: downloadRoot.path,
          imageFormat: 'png',
        ),
      );
      final imgTask = await engine.createDownload('422866', const [], output: 'images');
      await engine.waitForIdle();

      final completedImg = await engine.getDownload(imgTask.taskId);
      expect(completedImg.status, 'completed');
      expect(completedImg.outputDir, endsWith('引擎测试本子_JM422866'));
      expect(completedImg.downloaded, 4);
      expect(completedImg.total, 4);
      expect(bridge.finished.last.taskId, imgTask.taskId);
      expect(bridge.idleCalls, greaterThanOrEqualTo(1));

      final page2File = File(
        '${completedImg.outputDir}${Platform.pathSeparator}01_第一话_P422866${Platform.pathSeparator}00002.png',
      );
      expect(page2File.existsSync(), isTrue);
      final decodedPng = img.decodePng(page2File.readAsBytesSync())!;
      final rgbSha =
          sha256.convert(decodedPng.convert(numChannels: 3).toUint8List()).toString();
      expect(rgbSha, _expectedNum14RgbSha256);

      // 2) ZIP 合并模式：输出单个 zip 并清理 .work 临时目录。
      final zipMerged = await engine.createDownload(
        '422866',
        const [],
        output: 'zip',
        merge: true,
      );
      await engine.waitForIdle();
      final completedZipMerged = await engine.getDownload(zipMerged.taskId);
      expect(completedZipMerged.status, 'completed');
      final mergedZipFile = File(
        '${completedZipMerged.outputDir}${Platform.pathSeparator}引擎测试本子_JM422866.zip',
      );
      expect(mergedZipFile.existsSync(), isTrue);
      expect(
        Directory('${completedZipMerged.outputDir}${Platform.pathSeparator}.work')
            .existsSync(),
        isFalse,
      );
      final archive = ZipDecoder().decodeBytes(mergedZipFile.readAsBytesSync());
      expect(archive.files.length, 4);
      expect(bridge.progress.any((p) => p.phase == 'packaging_zip'), isTrue);

      // 3) ZIP 分章模式：输出 2 个独立 zip。
      final zipSplit = await engine.createDownload(
        '422866',
        const [],
        output: 'zip',
        merge: false,
      );
      await engine.waitForIdle();
      final completedZipSplit = await engine.getDownload(zipSplit.taskId);
      expect(completedZipSplit.status, 'completed');
      expect(
        File('${completedZipSplit.outputDir}${Platform.pathSeparator}01_第一话_P422866.zip')
            .existsSync(),
        isTrue,
      );
      expect(
        File('${completedZipSplit.outputDir}${Platform.pathSeparator}02_第二话_P422867.zip')
            .existsSync(),
        isTrue,
      );

      // 4) PDF 模式 + webp 原图设置：应自动转码后成功生成有效 PDF。
      await settingsStore.saveSettings(
        defaultMobileSettings.copyWith(
          downloadDir: downloadRoot.path,
          imageFormat: 'webp',
        ),
      );
      final pdfTask = await engine.createDownload(
        '422866',
        const ['422866'],
        output: 'pdf',
        merge: true,
      );
      await engine.waitForIdle();
      final completedPdf = await engine.getDownload(pdfTask.taskId);
      expect(completedPdf.status, 'completed');
      final pdfFile = File(
        '${completedPdf.outputDir}${Platform.pathSeparator}JM422866-P422866.pdf',
      );
      expect(pdfFile.existsSync(), isTrue);
      expect(String.fromCharCodes(pdfFile.readAsBytesSync().take(5)), '%PDF-');
      expect(bridge.progress.any((p) => p.phase == 'packaging_pdf'), isTrue);

      // 5) 断点续传：清掉图片输出目录并注入第 2 张失败 -> 失败后 retry 应跳过第 1 张。
      await settingsStore.saveSettings(
        defaultMobileSettings.copyWith(
          downloadDir: downloadRoot.path,
          imageFormat: 'png',
          imageThreads: 1,
        ),
      );
      final albumOutDir = Directory(completedImg.outputDir);
      if (albumOutDir.existsSync()) {
        albumOutDir.deleteSync(recursive: true);
      }
      imageHits.clear();
      failuresRemaining = 2;

      final resumeTask = await engine.createDownload(
        '422866',
        const ['422866'],
        output: 'images',
      );
      await engine.waitForIdle();
      final failedResume = await engine.getDownload(resumeTask.taskId);
      expect(failedResume.status, 'failed');
      expect(imageHits['/media/photos/422866/00001.webp'], 1);

      await engine.retryDownload(resumeTask.taskId);
      await engine.waitForIdle();
      final retriedResume = await engine.getDownload(resumeTask.taskId);
      expect(retriedResume.status, 'completed');
      // 第一张图已落盘，retry 时不得重复请求网络！
      expect(imageHits['/media/photos/422866/00001.webp'], 1);
      expect(imageHits['/media/photos/422866/00002.webp'], 3);

      failuresRemaining = 1;
      final parallel = await Future.wait([
        engine.createDownload('422866', const [], output: 'zip', merge: true),
        engine.createDownload('422866', const [], output: 'pdf', merge: true),
      ]);
      await engine.waitForIdle();
      for (final pending in parallel) {
        expect((await engine.getDownload(pending.taskId)).status, 'completed');
      }
      expect(failuresRemaining, 0);
      expect(ZipDecoder().decodeBytes(mergedZipFile.readAsBytesSync()).files, hasLength(4));
      final fullPdf = File('${albumOutDir.path}${Platform.pathSeparator}引擎测试本子_JM422866.pdf');
      expect(String.fromCharCodes(fullPdf.readAsBytesSync().take(5)), '%PDF-');
      expect(albumOutDir.listSync().where((f) =>
          f.path.split(Platform.pathSeparator).last.startsWith('.work-')), isEmpty);

      // 6) 冷启动历史恢复与 clearHistory。
      final engine2 = JmDownloadEngine(
        client: makeClient(),
        settingsStore: settingsStore,
        taskStore: JsonFileTaskStore(directory: dataDir),
        defaultDownloadDir: downloadRoot.path,
      );
      final persisted = await engine2.listDownloads();
      expect(persisted.length, 7);
      final removed = await engine2.clearHistory();
      expect(removed.length, 7);
      expect(await engine2.listDownloads(), isEmpty);
      engine2.dispose();
    } finally {
      engine.dispose();
      await server.close(force: true);
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });
}
