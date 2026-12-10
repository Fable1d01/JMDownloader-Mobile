import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/features/search/models.dart';
import 'package:jmdownloader_app/features/search/search_controller.dart';
import 'package:jmdownloader_app/features/search/search_history_store.dart';
import 'package:path/path.dart' as p;

import 'support/fake_search_api.dart';

class _DeferredHistoryStore implements SearchHistoryStore {
  final Completer<List<SearchHistoryEntry>> loadCompleter =
      Completer<List<SearchHistoryEntry>>();
  final List<List<SearchHistoryEntry>> saves = [];

  @override
  Future<List<SearchHistoryEntry>> load() => loadCompleter.future;

  @override
  Future<void> save(List<SearchHistoryEntry> entries) async {
    saves.add(entries);
  }
}

void main() {
  group('JsonFileSearchHistoryStore', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('jm_search_history_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('returns empty list when history file does not exist', () async {
      final store = JsonFileSearchHistoryStore(directory: tempDir);
      expect(await store.load(), isEmpty);
    });

    test('saves and loads entries with atomic overwrite', () async {
      final store = JsonFileSearchHistoryStore(directory: tempDir);
      final t1 = DateTime.utc(2026, 6, 1, 12, 30);
      final t2 = DateTime.utc(2026, 6, 1, 12, 31);

      await store.save([
        SearchHistoryEntry(
          query: '全彩',
          type: SearchType.tag,
          searchedAt: t1,
        ),
        SearchHistoryEntry(
          query: '456',
          type: SearchType.site,
          searchedAt: t2,
          isAlbumId: true,
        ),
      ]);

      // 覆盖保存一次，确保原子重命名不会残留或损坏文件。
      await store.save([
        SearchHistoryEntry(
          query: '456',
          type: SearchType.site,
          searchedAt: t2,
          isAlbumId: true,
        ),
        SearchHistoryEntry(
          query: '全彩',
          type: SearchType.tag,
          searchedAt: t1,
        ),
      ]);

      final loaded = await store.load();
      expect(loaded, hasLength(2));
      expect(loaded[0].query, '456');
      expect(loaded[0].isAlbumId, isTrue);
      expect(loaded[0].searchedAt, t2);
      expect(loaded[1].query, '全彩');
      expect(loaded[1].type, SearchType.tag);
      expect(loaded[1].searchedAt, t1);
      expect(
        File(p.join(tempDir.path, 'search_history.json.part')).existsSync(),
        isFalse,
      );
    });

    test('returns empty list on corrupt JSON', () async {
      final file = File(p.join(tempDir.path, 'search_history.json'));
      await file.writeAsString('{broken json');

      final store = JsonFileSearchHistoryStore(directory: tempDir);
      expect(await store.load(), isEmpty);
    });

    test('falls back to site for unknown SearchType and skips malformed items',
        () async {
      final file = File(p.join(tempDir.path, 'search_history.json'));
      await file.writeAsString('''
{
  "version": 1,
  "entries": [
    {"query": "", "type": "site"},
    "invalid",
    {"query": "未知类型", "type": "future_type", "searched_at": "2026-05-01T10:00:00Z"},
    {"query": "作者名", "type": "author", "searched_at": "not-a-date"}
  ]
}
''');

      final store = JsonFileSearchHistoryStore(directory: tempDir);
      final loaded = await store.load();
      expect(loaded, hasLength(2));
      expect(loaded[0].query, '未知类型');
      expect(loaded[0].type, SearchType.site);
      expect(loaded[1].query, '作者名');
      expect(loaded[1].type, SearchType.author);
      expect(
        loaded[1].searchedAt,
        DateTime.fromMillisecondsSinceEpoch(0),
      );
    });
  });

  group('SearchResultsController history', () {
    test('records searches with type, deduplicates, promotes, and caps at 50',
        () async {
      var tick = 0;
      final store = MemorySearchHistoryStore();
      final controller = SearchResultsController(
        api: FakeSearchApi(),
        historyStore: store,
        clock: () => DateTime.utc(2026, 6, 1, 12, 0, tick++),
      );

      await controller.search('  ', type: SearchType.site);
      expect(controller.history, isEmpty);

      await controller.search('关键词A', type: SearchType.site);
      await controller.search('关键词A', type: SearchType.author);
      await controller.search('关键词A', type: SearchType.site);

      expect(controller.history, hasLength(2));
      expect(controller.history[0].query, '关键词A');
      expect(controller.history[0].type, SearchType.site);
      expect(controller.history[1].query, '关键词A');
      expect(controller.history[1].type, SearchType.author);

      // 分页不重复记录历史。
      await controller.goToPage(2);
      expect(controller.history, hasLength(2));

      // 超过 50 条后仅保留最新的 50 条。
      for (var i = 0; i < 55; i++) {
        await controller.search('词$i');
      }
      expect(
        controller.history,
        hasLength(SearchResultsController.maxHistoryItems),
      );
      expect(controller.history.first.query, '词54');
      expect((await store.load()).length, SearchResultsController.maxHistoryItems);
    });

    test('supports album lookup, single removal, and clearing', () async {
      final store = MemorySearchHistoryStore();
      final controller = SearchResultsController(
        api: FakeSearchApi(),
        historyStore: store,
        clock: () => DateTime.utc(2026, 6, 1, 10, 0),
      );

      controller.recordAlbumLookup('JM456');
      await controller.search('测试', type: SearchType.tag);
      expect(controller.history, hasLength(2));
      expect(controller.history[1].displayQuery, 'JM456');
      expect(controller.history[1].typeLabel, 'JM号');

      await controller.removeHistoryEntry(controller.history.first);
      expect(controller.history.map((e) => e.displayQuery), ['JM456']);

      await controller.clearHistory();
      expect(controller.history, isEmpty);
      expect(await store.load(), isEmpty);
    });

    test('loadHistory merges safely with searches made before load finishes',
        () async {
      final store = _DeferredHistoryStore();
      final controller = SearchResultsController(
        api: FakeSearchApi(),
        historyStore: store,
        clock: () => DateTime.utc(2026, 6, 1, 12, 0),
      );

      final loadFuture = controller.loadHistory();
      await controller.search('新词', type: SearchType.work);

      store.loadCompleter.complete([
        SearchHistoryEntry(
          query: '新词',
          type: SearchType.work,
          searchedAt: DateTime.utc(2026, 5, 1, 8, 0),
        ),
        SearchHistoryEntry(
          query: '旧词',
          type: SearchType.site,
          searchedAt: DateTime.utc(2026, 5, 1, 7, 0),
        ),
      ]);
      await loadFuture;

      expect(controller.history.map((e) => e.query), ['新词', '旧词']);
      expect(store.saves.last.map((e) => e.query), ['新词', '旧词']);
    });

    test('loadHistory respects clearHistory called while load is in flight',
        () async {
      final store = _DeferredHistoryStore();
      final controller = SearchResultsController(
        api: FakeSearchApi(),
        historyStore: store,
      );

      final loadFuture = controller.loadHistory();
      await controller.clearHistory();

      store.loadCompleter.complete([
        SearchHistoryEntry(
          query: '旧词',
          type: SearchType.site,
          searchedAt: DateTime.utc(2026, 5, 1, 7, 0),
        ),
      ]);
      await loadFuture;

      expect(controller.history, isEmpty);
      expect(store.saves.last, isEmpty);
    });
  });

  group('formatSearchHistoryTime', () {
    final now = DateTime(2026, 6, 10, 15, 30);

    test('formats today, yesterday, same year, and previous year', () {
      expect(
        formatSearchHistoryTime(DateTime(2026, 6, 10, 9, 5), now: now),
        '今天 09:05',
      );
      expect(
        formatSearchHistoryTime(DateTime(2026, 6, 9, 23, 59), now: now),
        '昨天 23:59',
      );
      expect(
        formatSearchHistoryTime(DateTime(2026, 3, 2, 8, 4), now: now),
        '03-02 08:04',
      );
      expect(
        formatSearchHistoryTime(DateTime(2025, 12, 31, 18, 0), now: now),
        '2025-12-31 18:00',
      );
    });
  });
}
