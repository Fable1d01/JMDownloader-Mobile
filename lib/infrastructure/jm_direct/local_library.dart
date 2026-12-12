import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../features/album_detail/models.dart';
import 'jm_chapter_manifest.dart';
import 'local_file_opener.dart';

part 'library_deletion.dart';

final _albumName = RegExp(r'^(.+)_JM([0-9]{1,20})$');

bool _safeName(String name) =>
    name.isNotEmpty &&
    name != '..' &&
    !name.startsWith('.') &&
    !name.contains('/') &&
    !name.contains('\\') &&
    !name.contains('\x00');

/// Modern chapters own an atomic, ordered .jm-pages.json. For older folders
/// preserve an ordered list here without modifying the user's image directory.
class LibraryChapter {
  const LibraryChapter(
    this.folder,
    this.title,
    this.photoId,
    this.count,
    this.firstPage,
    this.legacyFiles,
  );

  final String folder, title, photoId, firstPage;
  final int count;
  final List<String>? legacyFiles;

  factory LibraryChapter.fromChapter(LocalComicChapter c) => LibraryChapter(
    c.folderName,
    c.title,
    c.photoId,
    c.imageFiles.length,
    p.basename(c.imageFiles.first.path),
    c.hasManifest ? null : [for (final f in c.imageFiles) p.basename(f.path)],
  );

  Map<String, Object?> toJson() => {
    'folder': folder,
    'title': title,
    'photo_id': photoId,
    'count': count,
    'first': firstPage,
    if (legacyFiles == null)
      'manifest': JmChapterManifest.fileName
    else
      'files': legacyFiles,
  };

  factory LibraryChapter.fromJson(Map<String, dynamic> json) {
    final folder = json['folder'] as String;
    final first = json['first'] as String;
    final count = json['count'] as int;
    final files = (json['files'] as List?)?.cast<String>().toList();
    if ((folder.isNotEmpty && !_safeName(folder)) ||
        !_safeName(first) ||
        count < 1 ||
        (files != null && (files.length != count || !files.every(_safeName)))) {
      throw const FormatException();
    }
    return LibraryChapter(
      folder,
      json['title'] as String,
      json['photo_id'] as String,
      count,
      first,
      files,
    );
  }
}

/// One physical edition. Retain separate chapter lists for renamed titles or
/// different download roots, so a reader session always has a single base path.
class LibraryFolder {
  const LibraryFolder(
    this.path,
    this.albumId,
    this.title,
    this.updated,
    this.chapters,
    this.packages,
    this.incomplete,
  );
  final String path, albumId, title;
  final int updated, incomplete;
  final List<LibraryChapter> chapters;
  final List<String> packages;

  int get pages => chapters.fold(0, (total, c) => total + c.count);
  String? get thumbnail {
    if (chapters.isEmpty) return null;
    final c = chapters.first;
    return p.join(path, c.folder, c.firstPage);
  }

  Map<String, Object?> toJson() => {
    'path': path,
    'album_id': albumId,
    'title': title,
    'updated': updated,
    'chapters': chapters,
    'packages': packages,
    'incomplete': incomplete,
  };

  factory LibraryFolder.fromJson(Map<String, dynamic> json) {
    final path = json['path'] as String;
    final id = json['album_id'] as String;
    if (!_validFolder(path, id)) throw const FormatException();
    return LibraryFolder(
      path,
      id,
      json['title'] as String,
      json['updated'] as int,
      [for (final c in json['chapters'] as List) LibraryChapter.fromJson(c)],
      (json['packages'] as List).cast<String>().toList(),
      json['incomplete'] as int,
    );
  }
}

bool _validFolder(String path, String id) =>
    p.isAbsolute(path) &&
    !p.split(path).contains('..') &&
    _albumName.firstMatch(p.basename(path))?[2] == id;

class LibraryBook {
  LibraryBook(this.locations);
  final List<LibraryFolder> locations;
  String get albumId => locations.first.albumId;
  String get title => locations.first.title;
  String? get thumbnail =>
      locations.map((f) => f.thumbnail).nonNulls.firstOrNull;
  bool matches(String query) {
    final key = query.trim().toLowerCase();
    return 'jm$albumId'.contains(key) ||
        locations.any((f) => f.title.toLowerCase().contains(key));
  }
}

/// Measure only when sorting by size. Count the same local files as the
/// deletion preview, including multiple copies, without retaining its inventory.
Future<Map<String, int>> measureLibraryBytes(List<LibraryBook> books) async {
  Map<String, int> measure() {
    final result = <String, int>{};
    for (final book in books) {
      try {
        var bytes = 0;
        for (final folder in book.locations) {
          for (final file in _preview(folder.path).files.values) {
            bytes += file.size;
          }
        }
        result[book.albumId] = bytes;
      } on FileSystemException {
        continue;
      } on LibraryDeleteException {
        continue;
      }
    }
    return result;
  }
  return Platform.isAndroid ? Isolate.run(measure) : measure();
}

typedef _Snapshot = ({
  List<LibraryFolder> folders,
  Set<String> verifiedRoots,
  int inaccessible,
});

LibraryFolder? _inspect(String path, String? title) {
  final match = _albumName.firstMatch(p.basename(path));
  if (match == null) return null;
  final scan = LocalAlbumFiles.scanSync(path, const [], '');
  // A never-finished download may already have a seed and some images.
  // Exclude it until a complete chapter or an export actually exists.
  if (scan.isEmpty) return null;
  var updated = Directory(path).statSync().modified.millisecondsSinceEpoch;
  for (final entry in [
    for (final c in scan.chapters)
      c.hasManifest
          ? File(p.join(path, c.folderName, JmChapterManifest.fileName))
          : c.imageFiles.last,
    ...scan.packageFiles,
  ]) {
    final time = entry.statSync().modified.millisecondsSinceEpoch;
    if (time > updated) updated = time;
  }
  return LibraryFolder(
    path,
    match[2]!,
    title == null || title.trim().isEmpty ? match[1]! : title,
    updated,
    [for (final c in scan.chapters) LibraryChapter.fromChapter(c)],
    [for (final f in scan.packageFiles) p.basename(f.path)],
    scan.incompleteChapters,
  );
}

_Snapshot _scanRoots(
  Set<String> roots,
  Set<String> knownRoots,
  Map<String, String> titles,
) {
  final folders = <LibraryFolder>[];
  final visited = <String>{};
  final verifiedRoots = <String>{};
  var inaccessible = 0;
  for (final root in roots) {
    if (root.trim().isEmpty || !p.isAbsolute(root)) continue;
    try {
      final dir = Directory(root);
      if (!dir.existsSync()) continue;
      final real = dir.resolveSymbolicLinksSync();
      if (knownRoots.contains(root)) verifiedRoots.add(real);
      if (!visited.add(real)) continue;
      for (final entity in Directory(real).listSync(followLinks: false)) {
        if (entity is! Directory || p.basename(entity.path).startsWith('.')) {
          continue;
        }
        final folder = _inspect(entity.path, titles[entity.path]);
        if (folder != null) folders.add(folder);
      }
    } on FileSystemException {
      inaccessible++;
    }
  }
  return (
    folders: folders,
    verifiedRoots: verifiedRoots,
    inaccessible: inaccessible,
  );
}

// Keep isolate closures outside the notifier and its pending futures.
Future<List<LibraryFolder>> _readCache(String path) =>
    Isolate.run(() => _read(path));

Future<void> _saveCache(String path, List<LibraryFolder> folders) =>
    Isolate.run(() => _save(path, folders));

Future<_Snapshot> _buildIndex(
  Set<String> roots,
  Set<String> knownRoots,
  Map<String, String> titles,
) => Isolate.run(() => _scanRoots(roots, knownRoots, titles));

Future<LibraryFolder?> _updateFolder(String path, String title) =>
    Isolate.run(() => _inspect(path, title));

List<LibraryFolder> _read(String path) {
  final file = File(path);
  if (!file.existsSync()) return [];
  final data = jsonDecode(file.readAsStringSync());
  if (data is! Map || data['version'] != 1) throw const FormatException();
  return [
    for (final entry in data['folders'] as List) LibraryFolder.fromJson(entry),
  ];
}

void _save(String path, List<LibraryFolder> folders) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  final part = File('$path.part');
  part.writeAsStringSync(
    jsonEncode({'version': 1, 'folders': folders}),
    flush: true,
  );
  part.renameSync(path);
}

/// Serialized, rebuildable cache. Never use cached filenames to launch files.
/// On opening an album the UI checks the current manifest and files again.
class LocalLibrary extends ChangeNotifier {
  LocalLibrary({
    Directory? directory,
    this.defaultRoot = '',
    this.withIdleAlbum,
  }) : _path = directory == null
           ? null
           : p.join(directory.path, 'library-v1.json');

  final String? _path;
  final String defaultRoot;
  final Future<bool> Function(String, Future<void> Function())? withIdleAlbum;
  // Cached paths are discovery hints only. A destructive operation needs a
  // download root independently confirmed by settings or the download engine.
  final _verifiedRoots = <String>{};
  List<LibraryFolder> _folders = const [];
  List<LibraryBook> books = const [];
  String warning = '';
  bool busy = false;
  bool _loaded = false;
  Future<void> _pending = Future.value();
  Future<void> get idle => _pending;

  List<String> pathsFor(String id) => [
    for (final f in _folders)
      if (f.albumId == id) f.path,
  ];

  void _replace(List<LibraryFolder> folders) {
    folders.sort((a, b) {
      final time = b.updated.compareTo(a.updated);
      return time != 0 ? time : a.path.compareTo(b.path);
    });
    _folders = folders;
    final groups = <String, List<LibraryFolder>>{};
    for (final f in folders) {
      (groups[f.albumId] ??= []).add(f);
    }
    books = List.unmodifiable(groups.values.map(LibraryBook.new));
  }

  Future<void> _enqueue(
    Future<void> Function() action, {
    bool propagate = false,
  }) {
    final next = _pending.then((_) async {
      busy = true;
      notifyListeners();
      try {
        final path = _path;
        if (!_loaded) {
          _loaded = true;
          if (path != null) {
            try {
              _replace(await _readCache(path));
              notifyListeners();
            } catch (_) {
              warning = '书库索引无法读取，请刷新重建';
            }
          }
        }
        await action();
      } catch (_) {
        if (propagate) rethrow;
        warning = '书库更新失败，请检查下载目录后重试';
      } finally {
        busy = false;
        notifyListeners();
      }
    });
    _pending = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> restore() => _enqueue(() async {});

  Future<void> _commit(List<LibraryFolder> folders) async {
    _replace(folders);
    final path = _path;
    if (path == null) return;
    try {
      await _saveCache(path, folders);
    } on FileSystemException {
      warning = '索引未能保存，可继续阅读。请检查剩余空间后刷新';
    }
  }

  Future<void> refresh(String root, List<DownloadTask> history) =>
      _enqueue(() async {
        final knownRoots = {root, defaultRoot, ..._verifiedRoots};
        final titles = {for (final f in _folders) f.path: f.title};
        for (final task in history.reversed) {
          if (task.status != 'completed' ||
              !_validFolder(task.outputDir, task.albumId)) {
            continue;
          }
          knownRoots.add(p.dirname(task.outputDir));
          if (task.title.isNotEmpty) titles[task.outputDir] = task.title;
        }
        final roots = {
          ...knownRoots,
          for (final f in _folders) p.dirname(f.path),
        };
        final snapshot = _path == null && !Platform.isAndroid
            ? _scanRoots(roots, knownRoots, titles)
            : await _buildIndex(roots, knownRoots, titles);
        _verifiedRoots
          ..clear()
          ..addAll(snapshot.verifiedRoots);
        warning = snapshot.inaccessible == 0 ? '' : '部分下载目录无法读取，请检查访问权限';
        await _commit(snapshot.folders);
      });

  Future<void> record(DownloadTask task) => _enqueue(() async {
    if (task.status != 'completed' ||
        !_validFolder(task.outputDir, task.albumId)) {
      return;
    }
    final path = task.outputDir;
    final title = task.title;
    final folder = await _updateFolder(path, title);
    if (folder != null) _verifiedRoots.add(p.dirname(path));
    await _commit([
      ?folder,
      for (final old in _folders)
        if (!p.equals(old.path, path)) old,
    ]);
  });
}
