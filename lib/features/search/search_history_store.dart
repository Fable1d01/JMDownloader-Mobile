import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'models.dart';

/// 搜索历史持久化存储接口。
abstract class SearchHistoryStore {
  Future<List<SearchHistoryEntry>> load();
  Future<void> save(List<SearchHistoryEntry> entries);
}

/// 内存搜索历史存储，用于测试或无文件持久化环境。
class MemorySearchHistoryStore implements SearchHistoryStore {
  MemorySearchHistoryStore({
    List<SearchHistoryEntry> initialEntries = const [],
  }) : _entries = List<SearchHistoryEntry>.unmodifiable(initialEntries);

  List<SearchHistoryEntry> _entries;

  @override
  Future<List<SearchHistoryEntry>> load() async => _entries;

  @override
  Future<void> save(List<SearchHistoryEntry> entries) async {
    _entries = List<SearchHistoryEntry>.unmodifiable(entries);
  }
}

/// 基于 JSON 文件的搜索历史持久化存储，采用串行队列与临时文件原子重命名。
class JsonFileSearchHistoryStore implements SearchHistoryStore {
  JsonFileSearchHistoryStore({required Directory directory})
      : _directory = directory.absolute;

  final Directory _directory;

  File get _file => File(p.join(_directory.path, 'search_history.json'));

  Future<void> _queue = Future<void>.value();

  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _queue.then((_) => action());
    _queue = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  @override
  Future<List<SearchHistoryEntry>> load() => _serial(() async {
        try {
          if (!await _file.exists()) {
            return const [];
          }
          final raw = await _file.readAsString();
          if (raw.trim().isEmpty) {
            return const [];
          }
          final decoded = jsonDecode(raw);
          if (decoded is! Map<String, Object?>) {
            return const [];
          }
          final rawEntries = decoded['entries'];
          if (rawEntries is! List) {
            return const [];
          }
          final entries = <SearchHistoryEntry>[];
          for (final item in rawEntries) {
            final parsed = SearchHistoryEntry.tryFromJson(item);
            if (parsed != null) {
              entries.add(parsed);
            }
          }
          return List<SearchHistoryEntry>.unmodifiable(entries);
        } catch (_) {
          return const [];
        }
      });

  @override
  Future<void> save(List<SearchHistoryEntry> entries) => _serial(() async {
        await _directory.create(recursive: true);
        final part = File('${_file.path}.part');
        final payload = <String, Object?>{
          'version': 1,
          'entries': entries.map((e) => e.toJson()).toList(growable: false),
        };
        await part.writeAsBytes(utf8.encode(jsonEncode(payload)), flush: true);
        await part.rename(_file.path);
      });
}
