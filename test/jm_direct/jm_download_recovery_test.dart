import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmdownloader_app/features/album_detail/models.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_direct_store.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_download_engine.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_foreground_bridge.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_mobile_client.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_task_store.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/local_file_opener.dart';
import 'package:path/path.dart' as p;

class _Client extends JmMobileClient {
  _Client() : super(autoUpdateDomains: false);
  var sameTitles = false, failSecond = false;
  var pages = 1, active = 0, peak = 0;
  final empty = <String>{};
  final hits = <String, int>{};
  final details = <String>[];
  final entered = Completer<void>();
  Completer<void>? gate;
  @override
  Future<AlbumDetail> getAlbumDetail(String id) async => AlbumDetail.fromJson({
    'album_id': id,
    'title': 'Book',
    'episodes': [
      for (final i in [2, 1, 3])
        {
          'photo_id': '10$i',
          'sort_order': sameTitles ? 1 : i,
          'title': sameTitles ? 'Same' : 'Chapter$i',
        },
    ],
  });
  @override
  Future<JmPhotoDetail> getPhotoDetail(
    String id, {
    bool fetchScrambleId = true,
  }) async {
    details.add(id);
    return JmPhotoDetail(
      photoId: id,
      albumId: '100',
      title: id,
      images: [
        if (!empty.contains(id))
          for (var i = 1; i <= pages; i++) '$i.png',
      ],
      scrambleId: 999999,
      imageDomain: 'offline.invalid',
    );
  }

  @override
  Future<Uint8List> downloadImageBytes(
    String id,
    String name, {
    String? preferredDomain,
  }) async {
    hits.update('$id/$name', (n) => n + 1, ifAbsent: () => 1);
    active++;
    if (active > peak) peak = active;
    try {
      if (!entered.isCompleted) entered.complete();
      await gate?.future;
      await Future<void>.delayed(const Duration(milliseconds: 8));
      if (failSecond && name == '2.png') {
        throw const FileSystemException('interrupted');
      }
      return img.encodePng(img.Image(width: int.parse(id) - 80, height: 18));
    } finally {
      active--;
    }
  }
}

class _Bridge extends NoopForegroundServiceBridge {
  final finished = <DownloadTask>[];
  final packaging = Completer<void>();
  Completer<void>? packGate;
  @override
  Future<void> onTaskFinished(DownloadTask task) async => finished.add(task);
  @override
  Future<void> onProgress({
    required int activeCount,
    required int downloaded,
    required int total,
    required String currentTitle,
    String phase = 'downloading',
  }) async {
    if (phase.startsWith('packaging')) {
      if (!packaging.isCompleted) packaging.complete();
      await packGate?.future;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp, downloads, history;
  late _Client client;
  late _Bridge bridge;
  late MemoryDirectStore settings;
  late JmDownloadEngine engine;
  JmDownloadEngine open() => JmDownloadEngine(
    client: client,
    settingsStore: settings,
    defaultDownloadDir: downloads.path,
    taskStore: JsonFileTaskStore(directory: history),
    foregroundBridge: bridge,
  );
  Future<DownloadTask> run(
    List<String> ids, {
    String output = 'images',
    bool merge = false,
  }) async {
    final t = await engine.createDownload(
      '100',
      ids,
      output: output,
      merge: merge,
    );
    await engine.waitForIdle();
    return engine.getDownload(t.taskId);
  }

  Future<LocalAlbumScanResult> scan(DownloadTask t) => LocalAlbumFiles.scan(
    t.outputDir,
    entries: t.outputEntries,
    imageFormat: t.imageFormat,
  );
  setUp(() {
    temp = Directory.systemTemp.createTempSync('jm-engine-recovery-');
    downloads = Directory(p.join(temp.path, 'downloads'));
    history = Directory(p.join(temp.path, 'history'));
    client = _Client();
    bridge = _Bridge();
    settings = MemoryDirectStore(
      initialSettings: defaultMobileSettings.copyWith(
        downloadDir: downloads.path,
        imageThreads: 1,
      ),
    );
    engine = open();
  });
  tearDown(() async {
    engine.dispose();
    final gate = client.gate;
    if (gate != null && !gate.isCompleted) gate.complete();
    final packGate = bridge.packGate;
    if (packGate != null && !packGate.isCompleted) packGate.complete();
    await engine.waitForIdle();
    client.close();
    temp.deleteSync(recursive: true);
  });

  for (final ext in ['zip', 'pdf']) {
    test(
      '$ext selections coexist and exported pages are in catalog reading order',
      () async {
        final first = await run(['101'], output: ext, merge: true);
        final original = (await scan(first)).packageFiles.single;
        final before = original.readAsBytesSync();
        final second = await run(['102'], output: ext, merge: true);
        expect(
          (await scan(second)).packageFiles.single.path,
          isNot(original.path),
        );
        final reversed = await run(
          ['103', '101', '101'],
          output: ext,
          merge: true,
        );
        expect(reversed.status, 'completed');
        final combined = (await scan(reversed)).packageFiles.single;
        final same = await run(['101', '103'], output: ext, merge: true);
        expect((await scan(same)).packageFiles.single.path, combined.path);
        final full = await run([], output: ext, merge: true);
        expect(
          p.basename((await scan(full)).packageFiles.single.path),
          'Book_JM100.$ext',
        );
        expect(original.readAsBytesSync(), before);
        expect(
          (await LocalAlbumFiles.scan(first.outputDir)).packageFiles,
          hasLength(4),
        );
        if (ext == 'zip') {
          final zip = ZipDecoder().decodeBytes(combined.readAsBytesSync());
          expect(zip.files.map((e) => e.name), [
            '01_Chapter1_P101/00001.jpg',
            '03_Chapter3_P103/00001.jpg',
          ]);
        } else {
          final doc = latin1.decode(combined.readAsBytesSync());
          final widths = RegExp(
            r'/Subtype /Image\s*/Width (\d+)',
          ).allMatches(doc).map((m) => m[1]);
          expect(widths, ['21', '23']);
        }
      },
    );
  }
  test('unknown selection fails before requesting any chapters', () async {
    final t = await run(['101', '999']);
    expect(t.status, 'failed');
    expect(t.error, contains('999'));
    expect(client.details, isEmpty);
  });
  test(
    'distinct chapters with identical titles and order cannot reuse one another',
    () async {
      client.sameTitles = true;
      final a = await run(['101']), b = await run(['102']);
      expect(a.outputEntries, isNot(b.outputEntries));
      for (final (task, width) in [(a, 21), (b, 22)]) {
        final chapter = (await scan(task)).chapters.single;
        expect(chapter.title, 'Same');
        expect(
          img.decodeImage(chapter.imageFiles.single.readAsBytesSync())!.width,
          width,
        );
      }
      final all = await run([]);
      expect(all.outputEntries, [
        '01_Same_P102',
        '01_Same_P101',
        '01_Same_P103',
      ]);
      expect(client.hits['101/1.png'], 1);
      expect(client.hits['102/1.png'], 1);
    },
  );
  test(
    'an empty chapter aborts every mode before publishing any output',
    () async {
      client.empty.add('102');
      for (final mode in ['images', 'pdf', 'zip']) {
        for (final merge in (mode == 'images' ? [false] : [false, true])) {
          final t = await run([], output: mode, merge: merge);
          expect(t.status, 'failed');
          expect(t.error, contains('102'));
          expect(t.outputEntries, isEmpty);
        }
      }
      expect(client.hits, isEmpty);
      expect(downloads.existsSync(), isFalse);
    },
  );
  test(
    'retry after restart retains root and format and a valid checkpoint',
    () async {
      client.pages = 2;
      client.failSecond = true;
      final first = await run(['101']);
      expect(first.status, 'failed');
      final newRoot = Directory(p.join(temp.path, 'elsewhere'));
      await settings.saveSettings(
        (await settings.loadSettings()).copyWith(
          imageFormat: 'png',
          downloadDir: newRoot.path,
        ),
      );
      engine.dispose();
      await engine.waitForIdle();
      engine = open();
      client.failSecond = false;
      await engine.retryDownload(first.taskId);
      await engine.waitForIdle();
      final result = await engine.getDownload(first.taskId);
      expect(result.status, 'completed');
      expect(result.imageFormat, 'jpg');
      expect(result.downloadRoot, downloads.path);
      expect(client.hits['101/1.png'], 1);
      expect(newRoot.existsSync(), isFalse);
      final pages = (await scan(result)).chapters.single.imageFiles;
      expect(pages.map((f) => p.basename(f.path)), ['00001.jpg', '00002.jpg']);
      pages.first.copySync(p.setExtension(pages.first.path, '.png'));
      expect(
        (await scan(
          result,
        )).chapters.single.imageFiles.map((f) => p.basename(f.path)),
        ['00001.jpg', '00002.jpg'],
      );
      final fresh = await run(['101']);
      expect(fresh.imageFormat, 'png');
      expect(fresh.downloadRoot, newRoot.path);
    },
  );
  test('queued tasks retain their creation settings across shutdown', () async {
    client.gate = Completer<void>();
    await settings.saveSettings(
      (await settings.loadSettings()).copyWith(maxConcurrentDownloads: 1),
    );
    final active = await engine.createDownload('100', ['101']);
    await client.entered.future;
    final queued = await engine.createDownload(
      '100',
      ['102'],
      output: 'zip',
      merge: true,
    );
    expect((await engine.getDownload(queued.taskId)).status, 'queued');
    await settings.saveSettings(
      (await settings.loadSettings()).copyWith(
        imageFormat: 'png',
        downloadDir: p.join(temp.path, 'new-location'),
      ),
    );
    final stopped = engine.shutdown();
    client.gate!.complete();
    await stopped;
    engine = open();
    await engine.waitForIdle();
    final first = await engine.getDownload(active.taskId);
    final second = await engine.getDownload(queued.taskId);
    expect([first.status, second.status], ['completed', 'completed']);
    expect(second.downloadRoot, downloads.path);
    expect(second.imageFormat, 'jpg');
    final file = (await scan(second)).packageFiles.single;
    expect(
      ZipDecoder().decodeBytes(file.readAsBytesSync()).files.single.name,
      endsWith('.jpg'),
    );
  });

  test(
    'legacy retry derives its root and format while retaining existing downloads',
    () async {
      final album = Directory(p.join(downloads.path, 'Old title_JM100'));
      final old = File(p.join(album.path, '01_Chapter1', '00001.png'));
      old.parent.createSync(recursive: true);
      old.writeAsBytesSync(img.encodePng(img.Image(width: 90, height: 10)));
      await JsonFileTaskStore(directory: history).upsert(
        DownloadTask(
          taskId: 'legacy',
          albumId: '100',
          photoIds: ['101'],
          status: 'failed',
          downloaded: 1,
          total: 2,
          error: '',
          outputDir: album.path,
        ),
      );
      await engine.retryDownload('legacy');
      await engine.waitForIdle();
      final result = await engine.getDownload('legacy');
      expect(result.status, 'completed');
      expect(result.imageFormat, 'png');
      expect(result.downloadRoot, downloads.path);
      expect(result.outputDir, album.path);
      expect(old.existsSync(), isTrue);
      expect(
        img
            .decodePng(
              (await scan(
                result,
              )).chapters.single.imageFiles.single.readAsBytesSync(),
            )!
            .width,
        21,
      );
    },
  );
  for (final stage in ['transfer', 'packaging']) {
    test(
      'disposing during $stage leaves a recoverable task without a cancellation notice',
      () async {
        final gate = Completer<void>();
        if (stage == 'transfer') {
          client.gate = gate;
        } else {
          bridge.packGate = gate;
        }
        final task = await engine.createDownload(
          '100',
          ['101'],
          output: 'zip',
          merge: true,
        );
        await (stage == 'transfer'
            ? client.entered.future
            : bridge.packaging.future);
        engine.dispose();
        gate.complete();
        await engine.waitForIdle();
        final saved = (await JsonFileTaskStore(
          directory: history,
        ).loadAll()).single;
        expect(saved.isTerminal, isFalse);
        expect(bridge.finished, isEmpty);
        engine = open();
        await engine.waitForIdle();
        final resumed = await engine.getDownload(task.taskId);
        expect(resumed.status, 'completed');
        expect((await scan(resumed)).packageFiles, hasLength(1));
        if (stage == 'packaging') expect(client.hits['101/1.png'], 1);
      },
    );
  }
  test(
    'explicit cancellation remains terminal across disposal and restart',
    () async {
      client.gate = Completer<void>();
      final task = await engine.createDownload('100', ['101']);
      await client.entered.future;
      expect((await engine.cancelDownload(task.taskId)).status, 'cancelled');
      engine.dispose();
      client.gate!.complete();
      await engine.waitForIdle();
      engine = open();
      await engine.waitForIdle();
      expect((await engine.getDownload(task.taskId)).status, 'cancelled');
      expect(client.hits['101/1.png'], 1);
      expect(bridge.finished.map((t) => t.status), ['cancelled']);
    },
  );
  test(
    'delete and clear release only each archival task’s own temporary pages',
    () async {
      final done = await run(['102'], output: 'zip', merge: true);
      final finalFile = (await scan(done)).packageFiles.single;
      client.pages = 2;
      client.failSecond = true;
      final a = await run(['101'], output: 'zip'),
          b = await run(['101'], output: 'pdf');
      expect([a.status, b.status], ['failed', 'failed']);
      final album = Directory(a.outputDir);
      List<Directory> work() => album
          .listSync()
          .whereType<Directory>()
          .where((d) => p.basename(d.path).startsWith('.work-'))
          .toList();
      expect(work(), hasLength(2));
      final sentinel = File(p.join(album.path, '.personal', 'keep.jpg'));
      sentinel.parent.createSync();
      sentinel.writeAsStringSync('keep');
      await engine.deleteDownload(a.taskId);
      expect(work(), hasLength(1));
      expect((await engine.getDownload(b.taskId)).status, 'failed');
      expect(
        await engine.clearHistory(),
        unorderedEquals([b.taskId, done.taskId]),
      );
      expect(work(), isEmpty);
      expect(sentinel.readAsStringSync(), 'keep');
      expect(finalFile.existsSync(), isTrue);
      expect(await JsonFileTaskStore(directory: history).loadAll(), isEmpty);
    },
  );
  test(
    'cleanup failure preserves a record with a mismatched download root',
    () async {
      downloads.createSync(recursive: true);
      final elsewhere = Directory(p.join(temp.path, 'elsewhere', 'Book_JM100'))
        ..createSync(recursive: true);
      final t = DownloadTask(
        taskId: 'wrong-root',
        albumId: '100',
        photoIds: [],
        status: 'failed',
        downloaded: 0,
        total: 0,
        error: '',
        outputFormat: 'zip',
        outputDir: elsewhere.path,
        downloadRoot: downloads.path,
      );
      await JsonFileTaskStore(directory: history).upsert(t);
      await expectLater(
        engine.deleteDownload(t.taskId),
        throwsA(isA<FileSystemException>()),
      );
      expect(await engine.getDownload(t.taskId), t);
      expect(elsewhere.existsSync(), isTrue);
    },
  );
  test(
    'mobile settings and concurrent albums share the same two-image limit',
    () async {
      await settings.saveSettings(
        (await settings.loadSettings()).copyWith(imageThreads: 16),
      );
      expect((await settings.loadSettings()).imageThreads, 2);
      final persisted = JsonFileDirectStore(directory: history);
      history.createSync(recursive: true);
      File(
        p.join(history.path, 'settings.json'),
      ).writeAsStringSync('{"image_threads":16}');
      expect((await persisted.loadSettings()).imageThreads, 2);
      client.pages = 6;
      await Future.wait([
        engine.createDownload('100', []),
        engine.createDownload('200', []),
      ]);
      await engine.waitForIdle();
      expect((await engine.listDownloads()).map((t) => t.status), [
        'completed',
        'completed',
      ]);
      expect(client.peak, 2);
    },
  );
}
