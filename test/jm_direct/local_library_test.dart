import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/features/album_detail/models.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/local_library.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/local_file_opener.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp, root, support;
  late LocalLibrary library;
  late File cache;
  File file(String relative, [String text = 'page']) {
    final f = File(p.joinAll([root.path, ...relative.split('/')]));
    f.parent.createSync(recursive: true);
    return f..writeAsStringSync(text);
  }

  LocalLibrary open() => LocalLibrary(directory: support);
  setUp(() {
    temp = Directory.systemTemp.createTempSync('jm-shelf-');
    root = Directory(p.join(temp.path, 'downloads'))..createSync();
    support = Directory(p.join(temp.path, 'app'));
    cache = File(p.join(support.path, 'library-v1.json'));
    library = open();
  });
  tearDown(() async {
    await library.idle;
    library.dispose();
    temp.deleteSync(recursive: true);
  });

  test(
    'batch isolates busy and changed folders and persists only successful removals',
    () async {
      final changed = file('Changed_JM100/1.png');
      final busy = file('Busy_JM101/1.png');
      final ok = file('Ok_JM102/1.png');
      final guarded = LocalLibrary(
        directory: support,
        withIdleAlbum: (id, remove) async {
          if (id == '101') return false;
          await remove();
          return true;
        },
      );
      addTearDown(guarded.dispose);
      await guarded.refresh(root.path, []);
      final plans = await Future.wait(
        guarded.books.map(
          (book) => guarded.previewDelete(book.locations.single),
        ),
      );
      await expectLater(
        guarded.deleteBatch([plans.first, plans.first]),
        throwsA(isA<LibraryDeleteException>()),
      );
      expect(ok.existsSync(), isTrue);
      file('Changed_JM100/2.png');
      final failed = await guarded.deleteBatch(plans);
      expect(
        failed.keys.map((f) => f.albumId),
        unorderedEquals(['100', '101']),
      );
      expect(ok.existsSync(), isFalse);
      expect(changed.existsSync() && busy.existsSync(), isTrue);
      await library.restore();
      expect(
        library.books.map((b) => b.albumId),
        unorderedEquals(['100', '101']),
      );
    },
  );

  test(
    'history-free rebuild indexes ordered old pages and committed files only',
    () async {
      const name = 'Test_JM100';
      file('$name/100_New_P102/1.png');
      file('$name/100_New_P102/2.png');
      file('$name/100_New_P102/3.png');
      file(
        '$name/100_New_P102/.jm-pages.json',
        jsonEncode({
          'version': 1,
          'format': 'png',
          'pages': ['2.png', '1.png'],
        }),
      );
      file('$name/09_Old_P101/10.jpg');
      file('$name/09_Old_P101/2.jpg');
      file('$name/09_Old_P101/.hidden.png');
      file('$name/09_Old_P101/3.jpg.part');
      file('$name/.work-draft/chapter/1.png');
      file('$name/.temp.zip');
      file('$name/a.pdf');
      file('$name/b.zip');
      file('not-an-album/01/1.png');
      file('Other_JM1000/001.png');
      file('Empty_JM777/.work/a.png');
      file('Draft_JM888/01_Draft_P8/.jm-original.json', '[]');
      file('Draft_JM888/01_Draft_P8/1.png');
      await library.refresh(root.path, []);
      expect(library.warning, isEmpty);
      expect(library.books, hasLength(2));
      final book = library.books.singleWhere((b) => b.albumId == '100');
      expect(book.matches('tEsT'), isTrue);
      expect(book.matches('JM1000'), isFalse);
      final folder = book.locations.single;
      expect(folder.chapters.map((e) => e.photoId), ['101', '102']);
      expect(folder.chapters.first.legacyFiles, ['2.jpg', '10.jpg']);
      expect(folder.chapters.last.legacyFiles, isNull);
      expect(folder.chapters.last.firstPage, '2.png');
      expect(folder.pages, 4);
      expect(folder.packages, ['a.pdf', 'b.zip']);
      expect(cache.readAsStringSync(), contains('.jm-pages.json'));
      final restored = open();
      await restored.restore();
      expect(
        restored.books
            .singleWhere((b) => b.albumId == '100')
            .locations
            .single
            .pages,
        4,
      );
      expect(restored.pathsFor('100'), [folder.path]);
      restored.dispose();
      expect(
        File(p.join(folder.path, '09_Old_P101', '.jm-pages.json')).existsSync(),
        isFalse,
      );
    },
  );

  test(
    'an incomplete or misplaced manifest never exposes staged or stale files',
    () async {
      const name = 'Incomplete_JM9';
      file('$name/01_Test_P1/1.png');
      file('$name/01_Test_P1/.jm-original.json', '[]');
      for (final (i, data) in [
        '{"version":1,"pages":["1.png","absent.png"]}',
        '{"version":1,"pages":["../1.png"]}',
        '{"version":1,"pages":["1.png","1.png"]}',
        '{"version":1,"album_id":"10","photo_id":"5","pages":["1.png"]}',
        '{"version":1,"photo_id":"8","pages":["1.png"]}',
        'bad',
      ].indexed) {
        file('$name/0${i + 2}_Test_P${i + 2}/1.png');
        file('$name/0${i + 2}_Test_P${i + 2}/.jm-pages.json', data);
      }
      file('$name/08_Good_P8/a.png');
      await library.refresh(root.path, []);
      final folder = library.books.single.locations.single;
      expect(folder.incomplete, 7);
      expect(folder.chapters.single.photoId, '8');
      final fresh = await LocalAlbumFiles.scan(folder.path);
      expect(
        fresh.chapters.single.imageFiles.single.uri.pathSegments.last,
        'a.png',
      );
    },
  );

  test(
    'two locations share an album, manual refresh removes deleted pages and folders',
    () async {
      final old = file('Old_JM42/01_One_P1/1.png');
      final second = Directory(p.join(temp.path, 'second'))..createSync();
      final path = p.join(second.path, 'New_JM42');
      Directory(path).createSync();
      final pdf = File(p.join(path, 'book.pdf'))..writeAsStringSync('pdf');
      final task = DownloadTask(
        taskId: 't',
        albumId: '42',
        photoIds: const [],
        title: 'New title',
        outputDir: path,
        outputFormat: 'pdf',
        status: 'completed',
        downloaded: 1,
        total: 1,
        error: '',
      );
      await Future.wait([library.refresh(root.path, []), library.record(task)]);
      expect(library.books.single.locations, hasLength(2));
      expect(library.books.single.matches('new title'), isTrue);
      await library.refresh(root.path, []);
      expect(library.books.single.locations, hasLength(2));
      old.deleteSync();
      await library.refresh(root.path, []);
      expect(library.books.single.locations.single.packages, ['book.pdf']);
      pdf.deleteSync();
      await library.refresh(root.path, [task]);
      expect(library.books, isEmpty);
      expect(File('${cache.path}.part').existsSync(), isFalse);
    },
  );

  test(
    'an invalid cache is disposable and a write failure leaves a readable index',
    () async {
      cache.parent.createSync();
      cache.writeAsStringSync('{bad');
      final original = file('Book_JM3/1.png');
      await library.restore();
      expect(library.warning, isNotEmpty);
      await library.refresh(root.path, []);
      expect(library.warning, isEmpty);
      expect(library.books.single.albumId, '3');
      Directory('${cache.path}.part').createSync();
      await library.refresh(root.path, []);
      expect(library.warning, contains('未能保存'));
      expect(library.books.single.albumId, '3');
      expect(original.readAsStringSync(), 'page');
    },
  );

  test(
    'deletes one physical copy, including alternate images and exports, without recursive removal',
    () async {
      final current = file('Edition_JM42/01_Chapter_P11/00001.jpg');
      final previous = file('Edition_JM42/01_Chapter_P11/00001.png');
      final manifest = file(
        'Edition_JM42/01_Chapter_P11/.jm-pages.json',
        '{"version":1,"pages":["00001.jpg"],"format":"jpg"}',
      );
      final seed = file('Edition_JM42/01_Chapter_P11/.jm-original.json', '[]');
      final loose = file('Edition_JM42/cover.png');
      final pdf = file('Edition_JM42/book.PDF');
      final zip = file('Edition_JM42/book.zip');
      final untouched = [
        file('Edition_JM42/notes.txt'),
        file('Edition_JM42/01_Chapter_P11/comment.md'),
        file('Edition_JM42/01_Chapter_P11/deeper/extra.png'),
        file('Edition_JM42/.work-staging/01_Page/1.jpg'),
        file('Edition_JM42/.hidden.jpg'),
        file('Other_JM42/1.jpg'),
        file('Edition_JM420/1.jpg'),
      ];
      await library.refresh(root.path, []);
      final folder = library.books
          .singleWhere((b) => b.albumId == '42')
          .locations
          .singleWhere((f) => f.title == 'Edition');
      final plan = await library.previewDelete(folder);
      expect(plan.images, 3);
      expect(plan.exports, 2);
      expect(plan.bytes, greaterThan(0));
      await library.deleteLocalFiles(plan);
      for (final f in [current, previous, manifest, seed, loose, pdf, zip]) {
        expect(f.existsSync(), isFalse, reason: f.path);
      }
      for (final f in untouched) {
        expect(f.readAsStringSync(), 'page');
      }
      expect(library.pathsFor('42'), [untouched[5].parent.path]);
      final restored = open();
      await restored.restore();
      expect(restored.pathsFor('42'), [untouched[5].parent.path]);
      await restored.refresh(root.path, []);
      expect(restored.pathsFor('42'), [untouched[5].parent.path]);
      expect(restored.pathsFor('420'), hasLength(1));
      restored.dispose();
    },
  );

  test(
    'rechecks the confirmed snapshot and allows retry after a stale plan',
    () async {
      final image = file('Book_JM27/01_One_P2/1.jpg');
      await library.refresh(root.path, []);
      final folder = library.books.single.locations.single;
      final stale = await library.previewDelete(folder);
      final added = file('Book_JM27/later.pdf');
      await expectLater(
        library.deleteLocalFiles(stale),
        throwsA(isA<LibraryDeleteException>()),
      );
      expect(image.existsSync(), isTrue);
      expect(added.existsSync(), isTrue);
      final modified = await library.previewDelete(folder);
      image.writeAsStringSync('a different file');
      await expectLater(
        library.deleteLocalFiles(modified),
        throwsA(isA<LibraryDeleteException>()),
      );
      expect(added.existsSync(), isTrue);
      final fresh = await library.previewDelete(folder);
      await library.deleteLocalFiles(fresh);
      expect(Directory(folder.path).existsSync(), isFalse);
      expect(library.books, isEmpty);
      await expectLater(
        library.deleteLocalFiles(fresh),
        throwsA(isA<LibraryDeleteException>()),
      );
      await library.refresh(root.path, []);
      expect(library.books, isEmpty);
    },
  );

  test(
    'refuses a chapter replaced by a directory link, including after preview',
    () async {
      final page = file('Book_JM7/01_Test_P9/1.png');
      final pdf = file('Book_JM7/one.pdf');
      final outside = file('safe/1.png');
      await library.refresh(root.path, []);
      final folder = library.books.single.locations.single;
      final plan = await library.previewDelete(folder);
      final chapter = page.parent.path;
      page.parent.renameSync(p.join(temp.path, 'original'));
      final link = Link(chapter)..createSync(outside.parent.path);
      try {
        await expectLater(
          library.deleteLocalFiles(plan),
          throwsA(isA<LibraryDeleteException>()),
        );
        expect(outside.readAsStringSync(), 'page');
        expect(pdf.existsSync(), isTrue);
      } finally {
        link.deleteSync();
      }
    },
  );

  test(
    'a restored cache alone cannot grant deletion outside configured roots',
    () async {
      final page = file('Imported_JM11/1.png');
      await library.refresh(root.path, []);
      final imported = open();
      await imported.restore();
      final another = Directory(p.join(temp.path, 'second'))..createSync();
      await imported.refresh(another.path, []);
      final folder = imported.books.single.locations.single;
      await expectLater(
        imported.previewDelete(folder),
        throwsA(isA<LibraryDeleteException>()),
      );
      expect(page.existsSync(), isTrue);
      imported.dispose();
    },
  );

  test(
    'a busy album cannot be removed and a failed request does not poison the queue',
    () async {
      final pdf = file('Book_JM7/export.pdf');
      var blocked = true;
      final guarded = LocalLibrary(
        directory: support,
        withIdleAlbum: (id, op) async {
          expect(id, '7');
          if (blocked) return false;
          await op();
          return true;
        },
      );
      await guarded.refresh(root.path, []);
      final plan = await guarded.previewDelete(
        guarded.books.single.locations.single,
      );
      await expectLater(
        guarded.deleteLocalFiles(plan),
        throwsA(isA<LibraryDeleteException>()),
      );
      expect(pdf.existsSync(), isTrue);
      blocked = false;
      await guarded.deleteLocalFiles(plan);
      expect(pdf.existsSync(), isFalse);
      expect(guarded.books, isEmpty);
      guarded.dispose();
    },
  );
}
