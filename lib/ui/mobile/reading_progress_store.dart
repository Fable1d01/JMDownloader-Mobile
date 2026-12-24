import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../features/album_detail/models.dart';
import '../../infrastructure/jm_direct/local_file_opener.dart';

/// 单本漫画的本地阅读进度快照。
class ReadingProgress {
  const ReadingProgress({
    required this.albumId,
    required this.title,
    this.coverUrl = '',
    required this.outputDir,
    this.outputEntries = const [],
    this.imageFormat = '',
    this.photoId = '',
    this.pagesByPhoto = const {},
    required this.chapterIndex,
    required this.chapterTitle,
    required this.pageIndex,
    required this.totalPages,
    required this.updatedAt,
  });

  final String albumId;
  final String title;
  final String coverUrl;
  final String outputDir;
  final List<String> outputEntries;
  final String imageFormat;
  final String photoId;
  final Map<String, int> pagesByPhoto;
  final int chapterIndex;
  final String chapterTitle;
  final int pageIndex;
  final int totalPages;
  final DateTime updatedAt;

  // v1 progress used the index within that download, not the album catalog.
  String get chapterId {
    if (photoId.isNotEmpty) return photoId;
    if (chapterIndex < 0 || chapterIndex >= outputEntries.length) return '';
    return chapterIdFromEntry(outputEntries[chapterIndex]);
  }

  int? pageFor(String id) {
    if (id.isEmpty) return null;
    return id == chapterId ? pageIndex : pagesByPhoto[id];
  }

  ReadingProgress withPrevious(ReadingProgress? previous) {
    final pages = <String, int>{
      ...?previous?.pagesByPhoto,
      if (previous != null && previous.chapterId.isNotEmpty)
        previous.chapterId: previous.pageIndex,
      ...pagesByPhoto,
    };
    if (chapterId.isNotEmpty) {
      pages.remove(chapterId);
      pages[chapterId] = pageIndex;
    }
    return ReadingProgress(
      albumId: albumId,
      title: title,
      coverUrl: coverUrl.trim().isNotEmpty ? coverUrl : (previous?.coverUrl ?? ''),
      outputDir: outputDir,
      outputEntries: outputEntries,
      imageFormat: imageFormat,
      photoId: chapterId,
      pagesByPhoto: Map.unmodifiable(pages),
      chapterIndex: chapterIndex,
      chapterTitle: chapterTitle,
      pageIndex: pageIndex,
      totalPages: totalPages,
      updatedAt: updatedAt,
    );
  }

  bool appliesTo(DownloadTask task) => chapterId.isNotEmpty
      ? task.coversChapter(chapterId)
      : task.outputDir == outputDir &&
            listEquals(task.outputEntries, outputEntries);

  /// Only resume a known chapter. An index from another batch is meaningless.
  int findChapter(List<LocalComicChapter> chapters) {
    if (chapterId.isNotEmpty) {
      return chapters.indexWhere((chapter) => chapter.photoId == chapterId);
    }
    return uniqueLegacyChapter(chapters, chapterTitle);
  }

  int lastReadIn(List<LocalComicChapter> chapters) {
    final byId = {
      for (final (index, chapter) in chapters.indexed)
        if (chapter.photoId.isNotEmpty) chapter.photoId: index,
    };
    for (final id in pagesByPhoto.keys.toList().reversed) {
      final index = byId[id];
      if (index != null) return index;
    }
    return 0;
  }

  String get summaryLabel {
    final chapterPart = chapterTitle.trim().isEmpty
        ? '第 ${chapterIndex + 1} 话'
        : chapterTitle.trim();
    final pageLabel = totalPages > 0
        ? '${(pageIndex + 1).clamp(1, totalPages)}/$totalPages'
        : '${pageIndex + 1}';
    return '$chapterPart · $pageLabel';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'album_id': albumId,
    'title': title,
    if (coverUrl.isNotEmpty) 'cover_url': coverUrl,
    'output_dir': outputDir,
    if (outputEntries.isNotEmpty) 'output_entries': outputEntries,
    if (imageFormat.isNotEmpty) 'image_format': imageFormat,
    if (chapterId.isNotEmpty) 'photo_id': chapterId,
    if (pagesByPhoto.isNotEmpty) 'pages_by_photo': pagesByPhoto,
    'chapter_index': chapterIndex,
    'chapter_title': chapterTitle,
    'page_index': pageIndex,
    'total_pages': totalPages,
    'updated_at': updatedAt.toIso8601String(),
  };

  static ReadingProgress? tryFromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final albumId = raw['album_id'] as String? ?? '';
    final outputDir = raw['output_dir'] as String? ?? '';
    if (albumId.trim().isEmpty || outputDir.trim().isEmpty) {
      return null;
    }
    final updatedAt =
        DateTime.tryParse(raw['updated_at'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0);
    return ReadingProgress(
      albumId: albumId.trim(),
      title: raw['title'] as String? ?? '',
      coverUrl: raw['cover_url'] as String? ?? '',
      outputDir: outputDir,
      outputEntries: (raw['output_entries'] as List<Object?>? ?? const [])
          .whereType<String>()
          .toList(),
      imageFormat: raw['image_format'] as String? ?? '',
      photoId: raw['photo_id'] as String? ?? '',
      pagesByPhoto: Map.unmodifiable({
        if (raw['pages_by_photo'] is Map)
          for (final item in (raw['pages_by_photo'] as Map).entries)
            if (item.key is String && item.value is int && item.value >= 0)
              item.key as String: item.value as int,
      }),
      chapterIndex: (raw['chapter_index'] as num?)?.toInt() ?? 0,
      chapterTitle: raw['chapter_title'] as String? ?? '',
      pageIndex: (raw['page_index'] as num?)?.toInt() ?? 0,
      totalPages: (raw['total_pages'] as num?)?.toInt() ?? 0,
      updatedAt: updatedAt,
    );
  }
}

abstract class ReadingProgressStore {
  Future<List<ReadingProgress>> load();
  Future<void> save(List<ReadingProgress> entries);
}

class MemoryReadingProgressStore implements ReadingProgressStore {
  MemoryReadingProgressStore({List<ReadingProgress> initial = const []})
    : _entries = List<ReadingProgress>.unmodifiable(initial);

  List<ReadingProgress> _entries;

  @override
  Future<List<ReadingProgress>> load() async => _entries;

  @override
  Future<void> save(List<ReadingProgress> entries) async {
    _entries = List<ReadingProgress>.unmodifiable(entries);
  }
}

/// 基于 JSON 文件的阅读进度持久化存储（串行队列 + `.part` 原子重命名）。
class JsonFileReadingProgressStore implements ReadingProgressStore {
  JsonFileReadingProgressStore({required Directory directory})
    : _directory = directory.absolute;

  final Directory _directory;

  File get _file => File(p.join(_directory.path, 'reading_progress.json'));
  Future<void> _queue = Future<void>.value();

  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _queue.then((_) => action());
    _queue = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  @override
  Future<List<ReadingProgress>> load() => _serial(() async {
    try {
      if (!await _file.exists()) {
        return const <ReadingProgress>[];
      }
      final raw = await _file.readAsString();
      if (raw.trim().isEmpty) {
        return const <ReadingProgress>[];
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) {
        return const <ReadingProgress>[];
      }
      final rawEntries = decoded['entries'];
      if (rawEntries is! List) {
        return const <ReadingProgress>[];
      }
      final entries = <ReadingProgress>[];
      for (final item in rawEntries) {
        final parsed = ReadingProgress.tryFromJson(item);
        if (parsed != null) {
          entries.add(parsed);
        }
      }
      return List<ReadingProgress>.unmodifiable(entries);
    } catch (_) {
      return const <ReadingProgress>[];
    }
  });

  @override
  Future<void> save(List<ReadingProgress> entries) => _serial(() async {
    await _directory.create(recursive: true);
    final part = File('${_file.path}.part');
    final payload = <String, Object?>{
      'version': 2,
      'entries': entries.map((e) => e.toJson()).toList(growable: false),
    };
    await part.writeAsBytes(utf8.encode(jsonEncode(payload)), flush: true);
    await part.rename(_file.path);
  });
}

/// 管理最近阅读进度（最多保留 50 条，记录后 500ms 防抖落盘）。
class ReadingProgressController extends ChangeNotifier {
  ReadingProgressController({ReadingProgressStore? store})
    : _store = store ?? MemoryReadingProgressStore();

  static const int maxEntries = 50;

  final ReadingProgressStore _store;
  final List<ReadingProgress> _entries = <ReadingProgress>[];
  Timer? _debounce;
  bool _dirty = false;
  int _failures = 0;
  Future<void> _saving = Future.value();
  bool _disposed = false;

  List<ReadingProgress> get recent =>
      List<ReadingProgress>.unmodifiable(_entries);

  ReadingProgress? progressForAlbum(String albumId) {
    final normalized = albumId.trim();
    if (normalized.isEmpty) {
      return null;
    }
    for (final item in _entries) {
      if (item.albumId == normalized) {
        return item;
      }
    }
    return null;
  }

  Future<void> load() async {
    List<ReadingProgress> loaded = const <ReadingProgress>[];
    try {
      loaded = await _store.load();
    } catch (_) {
      loaded = const <ReadingProgress>[];
    }
    if (_disposed) {
      return;
    }
    final merged = <String, ReadingProgress>{};
    for (final entry in _entries) {
      merged[entry.albumId] = entry;
    }
    for (final entry in loaded) {
      final existing = merged[entry.albumId];
      if (existing == null || entry.updatedAt.isAfter(existing.updatedAt)) {
        merged[entry.albumId] = entry;
      }
    }
    _entries
      ..clear()
      ..addAll(merged.values);
    _entries.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    notifyListeners();
  }

  void record(ReadingProgress entry) {
    if (_disposed || entry.albumId.trim().isEmpty) {
      return;
    }
    entry = entry.withPrevious(progressForAlbum(entry.albumId));
    _entries.removeWhere((e) => e.albumId == entry.albumId);
    _entries.insert(0, entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    _dirty = true;
    notifyListeners();
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () {
      unawaited(flush());
    });
  }

  Future<void> flush() {
    _debounce?.cancel();
    _debounce = null;
    return _saving = _saving.then((_) async {
      if (!_dirty) return;
      _dirty = false;
      try {
        await _store.save(List<ReadingProgress>.unmodifiable(_entries));
        _failures = 0;
      } catch (_) {
        // Always retry the newest snapshot, including removals.
        _dirty = true;
        if (!_disposed && _debounce == null && _failures < 3) {
          _debounce = Timer(Duration(seconds: 1 << _failures++), flush);
        }
      }
    });
  }

  Future<void> remove(String albumId) => removeMany({albumId});

  Future<void> removeMany(Set<String> albumIds) async {
    if (albumIds.isEmpty) return;
    _entries.removeWhere((e) => albumIds.contains(e.albumId));
    _dirty = true;
    notifyListeners();
    await flush();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(flush());
    super.dispose();
  }
}
