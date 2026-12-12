import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../../features/album_detail/models.dart';

/// 下载任务持久化存储接口，用于支持杀进程恢复与历史记录保存。
abstract class JmTaskStore {
  Future<List<DownloadTask>> loadAll();
  Future<void> upsert(DownloadTask task);
  Future<void> delete(String taskId);
  Future<void> deleteMany(Iterable<String> taskIds);
}

class MemoryTaskStore implements JmTaskStore {
  final List<DownloadTask> _tasks = <DownloadTask>[];

  @override
  Future<List<DownloadTask>> loadAll() async => List.unmodifiable(_tasks);

  @override
  Future<void> upsert(DownloadTask task) async {
    final index = _tasks.indexWhere((t) => t.taskId == task.taskId);
    if (index >= 0) {
      _tasks[index] = task;
    } else {
      _tasks.insert(0, task);
    }
  }

  @override
  Future<void> delete(String taskId) async {
    _tasks.removeWhere((t) => t.taskId == taskId);
  }

  @override
  Future<void> deleteMany(Iterable<String> taskIds) async {
    final removed = taskIds.toSet();
    _tasks.removeWhere((t) => removed.contains(t.taskId));
  }
}

/// A flushed newline commits one mutation. Compaction replaces the journal
/// atomically, so an interrupted write never removes the last good snapshot.
class JsonFileTaskStore implements JmTaskStore {
  JsonFileTaskStore({required Directory directory})
    : _directory = directory.absolute;

  final Directory _directory;
  File get _journal => File(p.join(_directory.path, 'tasks.v2.jsonl'));
  static final _writers = <String, Future<void>>{};
  int _validLength = -1;
  int _updatesUntilSnapshot = 0;

  Future<T> _serial<T>(Future<T> Function() action) {
    final key = p.normalize(_directory.path);
    final next = (_writers[key] ?? Future<void>.value()).then((_) => action());
    final done = next.then<void>((_) {}, onError: (Object _) {});
    _writers[key] = done;
    done.then((_) {
      if (identical(_writers[key], done)) _writers.remove(key);
    });
    return next;
  }

  @override
  Future<List<DownloadTask>> loadAll() => _serial(_readHistory);

  @override
  Future<void> upsert(DownloadTask task) =>
      _append({'put': _serializeTask(task)});

  @override
  Future<void> delete(String taskId) => deleteMany([taskId]);

  @override
  Future<void> deleteMany(Iterable<String> taskIds) {
    final ids = taskIds.toSet().toList();
    return ids.isEmpty ? Future<void>.value() : _append({'delete': ids});
  }

  Future<void> _append(Map<String, Object?> change) => _serial(() async {
    final stat = await _journal.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size != _validLength ||
        _updatesUntilSnapshot <= 0) {
      final tasks = await _readHistory();
      if (_updatesUntilSnapshot <= 0) await _snapshot(tasks);
    }
    final bytes = utf8.encode('${jsonEncode(change)}\n');
    final oldLength = _validLength;
    _validLength = -1;
    await _journal.writeAsBytes(bytes, mode: FileMode.append, flush: true);
    _validLength = oldLength + bytes.length;
    _updatesUntilSnapshot--;
  });

  Future<List<DownloadTask>> _readHistory() async {
    if (!await _journal.exists()) {
      // Until the first snapshot rename commits, the legacy files are the
      // source of truth. Keep them intact after migration for recovery.
      final tasks = await _readLegacy();
      await _snapshot(tasks);
      return tasks;
    }
    final bytes = await _journal.readAsBytes();
    final end = bytes.lastIndexOf(10) + 1;
    if (end == 0) throw const FormatException('下载历史缺少完整快照');
    final lines = const LineSplitter().convert(
      utf8.decode(bytes.sublist(0, end)),
    );
    final header = jsonDecode(lines.first);
    if (header is! Map || header['version'] != 2) {
      throw const FormatException('无法识别下载历史版本');
    }
    final snapshot = _parseTasks(header['tasks']);
    // A Dart map retains insertion order when an existing key is updated.
    final byId = {for (final task in snapshot.reversed) task.taskId: task};
    for (final line in lines.skip(1)) {
      final change = jsonDecode(line);
      if (change is Map && change.containsKey('put')) {
        final task = _parseTask(change['put']);
        byId[task.taskId] = task;
      } else if (change is Map && change['delete'] is List) {
        for (final id in (change['delete'] as List).cast<String>()) {
          byId.remove(id);
        }
      } else {
        throw const FormatException('下载历史含有无效记录');
      }
    }
    if (end < bytes.length) {
      // Only an unterminated tail can be discarded, after validating its prefix.
      final file = await _journal.open(mode: FileMode.append);
      try {
        await file.truncate(end);
        await file.flush();
      } finally {
        await file.close();
      }
    }
    _validLength = end;
    _updatesUntilSnapshot =
        _snapshotInterval(snapshot.length) - (lines.length - 1);
    return byId.values.toList().reversed.toList();
  }

  Future<List<DownloadTask>> _readLegacy() async {
    var found = false;
    for (final name in ['tasks.json', 'tasks.json.part']) {
      final file = File(p.join(_directory.path, name));
      if (!await file.exists()) continue;
      found = true;
      try {
        return _parseTasks(jsonDecode(utf8.decode(await file.readAsBytes())));
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    if (found) throw const FormatException('无法恢复下载历史，请保留原文件');
    return [];
  }

  static DownloadTask _parseTask(Object? record) {
    if (record is! Map<String, Object?> ||
        record['task_id'] is! String ||
        (record['task_id'] as String).isEmpty ||
        record['album_id'] is! String ||
        (record['album_id'] as String).isEmpty ||
        record['status'] is! String ||
        (record['status'] as String).isEmpty ||
        (record['photo_ids'] is List &&
            !(record['photo_ids'] as List).every((id) => id is String))) {
      throw const FormatException('下载任务记录不完整');
    }
    return DownloadTask.fromJson(record);
  }

  static List<DownloadTask> _parseTasks(Object? records) {
    if (records is! List) throw const FormatException('下载历史格式错误');
    final tasks = records.map(_parseTask).toList();
    if (tasks.map((t) => t.taskId).toSet().length != tasks.length) {
      throw const FormatException('下载历史中有重复任务');
    }
    return tasks;
  }

  static int _snapshotInterval(int count) => max(128, count * 2);

  Future<void> _snapshot(List<DownloadTask> tasks) async {
    await _directory.create(recursive: true);
    final part = File('${_journal.path}.part');
    final bytes = utf8.encode(
      '${jsonEncode({'version': 2, 'tasks': tasks.map(_serializeTask).toList()})}\n',
    );
    await part.writeAsBytes(bytes, flush: true);
    await part.rename(_journal.path);
    _validLength = bytes.length;
    _updatesUntilSnapshot = _snapshotInterval(tasks.length);
  }

  static Map<String, Object?> _serializeTask(DownloadTask task) {
    return <String, Object?>{
      'task_id': task.taskId,
      'album_id': task.albumId,
      'photo_ids': task.photoIds,
      'status': task.status,
      'downloaded': task.downloaded,
      'total': task.total,
      'error': task.error,
      'title': task.title,
      if (task.coverUrl.isNotEmpty) 'cover_url': task.coverUrl,
      'output_dir': task.outputDir,
      'output_format': task.outputFormat,
      'download_root': task.downloadRoot,
      'image_format': task.imageFormat,
      if (task.resolvedPhotoIds.isNotEmpty)
        'resolved_photo_ids': task.resolvedPhotoIds,
      if (task.outputEntries.isNotEmpty) 'output_entries': task.outputEntries,
      'merge': task.merge,
      'started_at': task.startedAt,
      'finished_at': task.finishedAt,
    };
  }
}
