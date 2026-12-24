import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_image_decoder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmdownloader_app/features/album_detail/models.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_direct_store.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_download_engine.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_foreground_bridge.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_mobile_client.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_task_store.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/local_album_index.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/local_file_opener.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/local_library.dart';
import 'package:path/path.dart' as p;

class _Client extends JmMobileClient {
  _Client() : super(autoUpdateDomains: false);
  var sameTitles = false, failSecond = false;
  String prefix = '';
  var pages = 1, active = 0, peak = 0;
  bool firstPageGif = false;
  final empty = <String>{};
  final hits = <String, int>{};
  final details = <String>[];
  final entered = Completer<void>();
  Completer<void>? gate;
  @override
  Future<AlbumDetail> getAlbumDetail(String id, {CancelToken? cancelToken}) async => AlbumDetail.fromJson({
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
    CancelToken? cancelToken,
  }) async {
    details.add(id);
    return JmPhotoDetail(
      photoId: id,
      albumId: '100',
      title: id,
      images: [
        if (!empty.contains(id))
          for (var i = 1; i <= pages; i++) '$prefix$i.png',
      ],
      scrambleId: 999999,
      imageDomain: 'offline.invalid',
    );
  }

  CancelToken? lastToken;
  @override
  Future<({Uint8List bytes, String extension})> downloadPage(
    JmPhotoDetail photo, String name, {
    required String outputFormat, CancelToken? cancelToken,
  }) async {
    lastToken = cancelToken;
    final id = photo.photoId;
    hits.update('$id/$name', (n) => n + 1, ifAbsent: () => 1);
    active++;
    if (active > peak) peak = active;
    try {
      if (!entered.isCompleted) entered.complete();
      await gate?.future;
      await Future<void>.delayed(const Duration(milliseconds: 8));
      if (failSecond && name == '${prefix}2.png') {
        throw const FileSystemException('interrupted');
      }
      return JmImageDecoder.decodePage(
        firstPageGif && name == '${prefix}1.png'
            ? img.encodeGif(img.Image(width: 2, height: 2))
            : img.encodePng(img.Image(width: int.parse(id) - 80, height: 18)),
        filename: name, aid: int.parse(id), scrambleId: photo.scrambleId,
        outputFormat: outputFormat,
      );
    } finally {
      active--;
    }
  }
}

class _FailingCancelStore extends MemoryTaskStore {
  int failures = 0;
  @override
  Future<void> upsert(DownloadTask task) async {
    if (task.status == 'cancelled' && failures > 0) {
      failures--;
      throw const FileSystemException('simulated full disk');
    }
    await super.upsert(task);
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

  test('library deletion excludes active jobs and defers new work only for the reserved album', () async {
    client.gate = Completer<void>();
    final task = await engine.createDownload('100', ['101']);
    await client.entered.future;
    expect(await engine.withIdleAlbum('100', () async => fail('active')), isFalse);
    client.gate!.complete();
    await engine.waitForIdle();
    final entered = Completer<void>();
    final release = Completer<void>();
    final deletion = engine.withIdleAlbum('100', () async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    try {
      final same = await engine.createDownload('100', ['102']);
      final other = await engine.createDownload('200', ['103']);
      for (var i = 0; i < 150; i++) {
        if ((await engine.getDownload(other.taskId)).isTerminal) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect((await engine.getDownload(other.taskId)).status, 'completed');
      expect((await engine.getDownload(same.taskId)).status, 'queued');
    } finally {
      release.complete();
    }
    expect(await deletion, isTrue);
    await engine.waitForIdle();
    expect((await engine.getDownload(task.taskId)).status, 'completed');
    expect(client.hits['102/1.png'], 1);
  });

  test('a completed download updates the library independently of task history', () async {
    final library = LocalLibrary(directory: history);
    engine.dispose();
    engine = JmDownloadEngine(
      client: client,
      settingsStore: settings,
      defaultDownloadDir: downloads.path,
      taskStore: JsonFileTaskStore(directory: history),
      onDownloadCompleted: library.record,
    );
    final images = await run(['101']);
    await run(['102']);
    await run(['101'], output: 'zip');
    await engine.clearHistory();
    await library.idle;
    expect(library.warning, isEmpty);
    final folder = library.books.single.locations.single;
    expect(folder.chapters.map((c) => c.photoId), ['101', '102']);
    expect(folder.packages.single, endsWith('.zip'));
    final manifest = jsonDecode(File(p.join(
      images.outputDir, images.outputEntries.single, '.jm-pages.json',
    )).readAsStringSync());
    expect(manifest['album_id'], '100');
    expect(manifest['photo_id'], '101');
    final detail = await LocalAlbumIndex.load('100', '', [],
      indexedFolders: library.pathsFor('100'));
    expect(detail.readable.keys, ['101', '102']);
    library.dispose();
  });

  test('reader follows only the last successful page list', () async {
    client.pages = 3;
    final first = await run(['101']);
    final original = (await scan(first)).chapters.single.imageFiles;
    expect(original, hasLength(3));
    client.pages = 1;
    final updated = await run(['101']);
    expect(updated.status, 'completed');
    expect((await scan(updated)).chapters.single.imageFiles, hasLength(1));
    expect((await scan(first)).chapters.single.imageFiles, hasLength(1));
    expect(original.last.existsSync(), isTrue);
    client.prefix = 'new-';
    final revised = await run(['101']);
    expect(client.hits['101/new-1.png'], 1);
    expect(
      (await scan(revised)).chapters.single.imageFiles.single.path,
      isNot(original.first.path),
    );
    client.pages = 2;
    client.prefix = 'failed-';
    client.failSecond = true;
    expect((await run(['101'])).status, 'failed');
    expect((await scan(revised)).chapters.single.imageFiles, hasLength(1));
  });

  test(
    'actual catalog persists separately from a request for all chapters',
    () async {
      for (final format in ['images', 'zip', 'pdf']) {
        final task = await run([], output: format, merge: true);
        final persisted = (await JsonFileTaskStore(
          directory: history,
        ).loadAll()).singleWhere((t) => t.taskId == task.taskId);
        expect(persisted.photoIds, isEmpty);
        expect(persisted.resolvedPhotoIds, ['101', '102', '103']);
        expect(persisted.coversChapter('102'), isTrue);
        expect(persisted.coversChapter('104'), isFalse);
      }
    },
  );

  test(
    'a missing page never silently shifts the remaining page numbers',
    () async {
      client.pages = 3;
      final task = await run(['101']);
      final pages = (await scan(task)).chapters.single.imageFiles;
      pages[1].deleteSync();
      expect((await scan(task)).chapters, isEmpty);
      final repaired = await run(['101']);
      expect((await scan(repaired)).chapters.single.imageFiles, hasLength(3));
      expect(client.hits, {'101/1.png': 1, '101/2.png': 2, '101/3.png': 1});
    },
  );

  test(
    'local images survive history cleanup and take priority over exports',
    () async {
      final images = await run(['101']);
      final zip = await run([], output: 'zip', merge: true);
      final index = await LocalAlbumIndex.load('100', downloads.path, [
        zip,
        images,
      ]);
      expect(index.readable.keys, ['101']);
      expect(index.exported.keys, ['101', '102', '103']);
      await engine.clearHistory();
      final rebuilt = await LocalAlbumIndex.load('100', downloads.path, []);
      expect(rebuilt.readable['101']!.entries, images.outputEntries);
      expect(
        (await LocalAlbumIndex.load('10', downloads.path, [])).readable,
        isEmpty,
      );
      (await scan(images)).chapters.single.imageFiles.single.deleteSync();
      final missing = await LocalAlbumIndex.load('100', downloads.path, [
        images,
      ]);
      expect(missing.readable, isEmpty);
      expect(missing.missing, contains('101'));
    },
  );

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
  for (final format in ['jpg', 'png', 'webp']) {
    test('retry reuses a valid GIF checkpoint under $format preference', () async {
      final prefs = await settings.loadSettings();
      await settings.saveSettings(prefs.copyWith(imageFormat: format));
      client
        ..firstPageGif = true
        ..pages = 2
        ..failSecond = true;
      final first = await run(['101']);
      expect(first.status, 'failed');
      client.failSecond = false;
      await engine.retryDownload(first.taskId);
      await engine.waitForIdle();
      final retried = await engine.getDownload(first.taskId);
      expect(retried.status, 'completed');
      expect(client.hits['101/1.png'], 1);
      final files = (await scan(retried)).chapters.single.imageFiles;
      expect(p.basename(files.first.path), '00001.gif');
    });
  }

  test('a running job matches a directory alias but not another directory', () async {
    await downloads.create();
    final alias = Link(p.join(temp.path, 'alias'));
    await alias.create(downloads.path);
    final prefs = await settings.loadSettings();
    await settings.saveSettings(prefs.copyWith(downloadDir: alias.path));
    client.gate = Completer<void>();
    final first = await engine.createDownload('100', []);
    await client.entered.future;
    final same = await engine.createDownload('100', []);
    expect(same.taskId, first.taskId);
    await settings.saveSettings(prefs.copyWith(downloadDir: p.join(temp.path, 'other')));
    final different = await engine.createDownload('100', []);
    expect(different.taskId, isNot(first.taskId));
    client.gate!.complete();
    await engine.waitForIdle();
  });

  test('repeated selections reuse running and queued tasks, including retry', () async {
    client.gate = Completer<void>();
    final a = await engine.createDownload('100',['101','102'],output:'zip');
    await client.entered.future;
    final again = await engine.createDownload('JM100',['102','101','101'],output:'zip');
    expect(again.taskId, a.taskId);
    final b = await engine.createDownload('100',['101'],merge:true);
    final c = await engine.createDownload('100',['101'],merge:false);
    expect(c.taskId,b.taskId);
    expect((await engine.listDownloads()),hasLength(2));
    await engine.cancelDownload(b.taskId);
    final replacement = await engine.createDownload('100',['101']);
    expect((await engine.retryDownload(b.taskId)).taskId, replacement.taskId);
    client.gate!.complete();
    await engine.waitForIdle();
    expect(client.hits['102/1.png'],1);
    expect((await engine.getDownload(b.taskId)).status,'cancelled');
    expect((await run(['101'])).taskId,isNot(replacement.taskId));
  });

  test('cancelling aborts network, waiting to retry does not block other albums', () async {
    client.gate = Completer<void>();
    final a = await engine.createDownload('100',['101']);
    await client.entered.future;
    final token = client.lastToken!;
    await engine.cancelDownload(a.taskId);
    expect(token.isCancelled,isTrue);
    final retry = engine.retryDownload(a.taskId);
    await Future<void>.delayed(Duration.zero);
    final b = await engine.createDownload('200',['102']).timeout(const Duration(seconds:2));
    expect(b.albumId,'200');
    client.gate!.complete();
    await retry;
    await engine.waitForIdle();
    expect((await engine.getDownload(a.taskId)).status,'completed');
    expect((await engine.getDownload(b.taskId)).status,'completed');
  });

  test('cancellation not saved stays actionable and can be committed before restart', () async {
    final store = _FailingCancelStore()..failures=2;
    engine = JmDownloadEngine(client:client,settingsStore:settings,
        defaultDownloadDir:downloads.path,taskStore:store);
    client.gate=Completer<void>();
    final a=await engine.createDownload('100',['101']);
    await client.entered.future;
    await expectLater(engine.cancelDownload(a.taskId),throwsA(isA<JmDirectException>()));
    client.gate!.complete();
    await engine.waitForIdle();
    final pending = await engine.getDownload(a.taskId);
    expect(pending.status,'cancel_pending');
    expect(pending.error,contains('重启'));
    expect((await engine.cancelDownload(a.taskId)).status,'cancelled');
    await engine.shutdown();
    engine = JmDownloadEngine(client:client,settingsStore:settings,
        defaultDownloadDir:downloads.path,taskStore:store);
    await engine.waitForIdle();
    expect((await engine.getDownload(a.taskId)).status,'cancelled');
    expect(client.hits['101/1.png'],1);
  });

  test('a fatal write failure stops workers from draining the whole book', () async {
    client.pages = 12;
    client.failSecond = true;
    await settings.saveSettings((await settings.loadSettings()).copyWith(imageThreads:2));
    final result=await run(['101']);
    expect(result.status,'failed');
    expect(result.error,contains('interrupted'));
    expect(client.hits.length,lessThanOrEqualTo(3));
    expect(result.outputEntries,isEmpty);
  });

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
