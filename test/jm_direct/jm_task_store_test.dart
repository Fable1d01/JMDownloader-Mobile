import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/features/album_detail/models.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_task_store.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory data;
  late JsonFileTaskStore store;
  File file(String name) => File(p.join(data.path, name));
  Map<String, Object?> legacy(String id, [int downloaded = 1]) => {
    'task_id': id,
    'album_id': '100',
    'photo_ids': <String>[],
    'status': 'completed',
    'downloaded': downloaded,
    'total': 20,
    'output_dir': 'Book_JM100',
    'merge': true,
  };
  DownloadTask task(String id, [int done = 1]) =>
      DownloadTask.fromJson(legacy(id, done));
  Future<List<String>> ids() async => (await JsonFileTaskStore(
    directory: data,
  ).loadAll()).map((t) => t.taskId).toList();

  setUp(() {
    data = Directory.systemTemp.createTempSync('jm-task-store-');
    store = JsonFileTaskStore(directory: data);
  });
  tearDown(() => data.deleteSync(recursive: true));

  for (final mainExists in [false, true]) {
    test(
      'recovers legacy staging file with ${mainExists ? 'damaged' : 'missing'} canonical file',
      () async {
        if (mainExists) file('tasks.json').writeAsBytesSync([123, 0xe4, 0xb8]);
        file(
          'tasks.json.part',
        ).writeAsStringSync(jsonEncode([legacy('B'), legacy('A')]));
        expect(await ids(), ['B', 'A']);
        await store.upsert(task('C'));
        await store.delete('B');
        expect(await ids(), ['C', 'A']);
        expect(file('tasks.json.part').existsSync(), isTrue);
      },
    );
  }

  test('an unreadable history blocks both imports and later writes', () async {
    for (final name in ['tasks.json', 'tasks.json.part']) {
      file(name).writeAsStringSync('[{}]');
    }
    await expectLater(store.loadAll(), throwsFormatException);
    await expectLater(store.upsert(task('C')), throwsFormatException);
    expect(file('tasks.json').readAsStringSync(), '[{}]');
    expect(file('tasks.v2.jsonl').existsSync(), isFalse);
  });

  test(
    'progress updates only append each changed task in a 1000-task history',
    () async {
      file('tasks.json').writeAsStringSync(
        jsonEncode([for (var i = 0; i < 1000; i++) legacy('T$i')]),
      );
      final initial = await store.loadAll();
      final journal = file('tasks.v2.jsonl');
      final before = journal.lengthSync();
      for (var i = 1; i <= 10; i++) {
        await store.upsert(task('T500', i));
      }
      final written = journal.lengthSync() - before;
      expect(written, inInclusiveRange(1, 6000));
      expect(written * 10, lessThan(before));
      final after = await JsonFileTaskStore(directory: data).loadAll();
      expect(after.map((t) => t.taskId), initial.map((t) => t.taskId));
      expect(after[500].downloaded, 10);
    },
  );

  test(
    'partial trailing UTF-8 is discarded but a committed corrupt line blocks writes',
    () async {
      await store.upsert(task('A'));
      final journal = file('tasks.v2.jsonl');
      final before = journal.lengthSync();
      journal.writeAsBytesSync([123, 0xe4, 0xb8], mode: FileMode.append);
      expect(await ids(), ['A']);
      expect(journal.lengthSync(), before);
      await store.upsert(task('B'));
      journal.writeAsStringSync('broken\n', mode: FileMode.append);
      final corrupt = journal.readAsBytesSync();
      await expectLater(store.upsert(task('C')), throwsFormatException);
      expect(journal.readAsBytesSync(), corrupt);
    },
  );

  test(
    'concurrent stores and compaction preserve updates and batch deletions',
    () async {
      final other = JsonFileTaskStore(directory: data);
      await Future.wait([store.upsert(task('A')), other.upsert(task('B'))]);
      for (var i = 0; i < 140; i++) {
        await store.upsert(task('A', i));
      }
      final records = await other.loadAll();
      expect(records.map((t) => t.taskId), ['B', 'A']);
      expect(records.last.downloaded, 139);
      expect(file('tasks.v2.jsonl').readAsLinesSync().length, lessThan(45));
      await other.deleteMany(['B', 'A']);
      expect(await ids(), isEmpty);
    },
  );
}
