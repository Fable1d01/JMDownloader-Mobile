part of 'local_library.dart';

class LibraryDeleteException implements Exception {
  const LibraryDeleteException(this.message);
  final String message;
  @override
  String toString() => message;
}

typedef _Stamp = ({int size, int modified});

typedef _Inventory = ({Map<String, _Stamp> files, int images, int exports});

/// Keep the original in-memory folder reference, even when the list of
/// candidates is collected on a background isolate.
class LibraryDeletePlan {
  const LibraryDeletePlan._(this.folder, this._inventory);
  final LibraryFolder folder;
  final _Inventory _inventory;
  int get images => _inventory.images;
  int get exports => _inventory.exports;
  int get bytes => _inventory.files.values.fold(0, (sum, f) => sum + f.size);
}

const _changed = LibraryDeleteException('作品文件已变化，请刷新书库后重新确认');
const _unsafe = LibraryDeleteException('目录或文件路径异常，已停止删除');

void _checkDirectory(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
          FileSystemEntityType.directory ||
      !p.equals(Directory(path).resolveSymbolicLinksSync(), path)) {
    throw _unsafe;
  }
}

_Stamp _stamp(File file) {
  if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw _changed;
  }
  final stat = file.statSync();
  if (stat.type != FileSystemEntityType.file) throw _changed;
  return (size: stat.size, modified: stat.modified.microsecondsSinceEpoch);
}

_Inventory _preview(String path) {
  final album = Directory(path);
  final files = <String, _Stamp>{};
  var images = 0, exports = 0;

  // Use the same two-level layout as the reader. Keep unrelated documents,
  // hidden workspaces, nested directories and partial download files intact.
  void collect(Directory directory, {required bool chapter}) {
    _checkDirectory(directory.path);
    final metadata = <File>[];
    for (final entry in directory.listSync(followLinks: false)) {
      if (entry is Link) throw _unsafe;
      final name = p.basename(entry.path);
      if (chapter &&
          entry is File &&
          (name == JmChapterManifest.fileName ||
              name == JmChapterManifest.seedFileName)) {
        metadata.add(entry);
        continue;
      }
      if (!_safeName(name)) continue;
      if (entry is Directory && !chapter) {
        if (_albumName.hasMatch(name)) throw _unsafe;
        collect(entry, chapter: true);
      } else if (entry is File) {
        final ext = p.extension(name).toLowerCase();
        if (LocalAlbumFiles.imageExtensions.contains(ext)) {
          images++;
        } else if (!chapter &&
            LocalAlbumFiles.packageExtensions.contains(ext)) {
          exports++;
        } else {
          continue;
        }
        files[entry.path] = _stamp(entry);
      }
    }
    for (final file in metadata) {
      files[file.path] = _stamp(file);
    }
  }

  collect(album, chapter: false);
  if (images + exports == 0) throw _changed;
  return (files: files, images: images, exports: exports);
}

void _removeFiles(String album, _Inventory inventory) {
  final fresh = _preview(album);
  if (!mapEquals(fresh.files, inventory.files)) throw _changed;
  final parents = <String>{};
  // Only use names from the second live scan, never paths from cached JSON.
  for (final entry in fresh.files.entries) {
    final file = File(entry.key);
    final parent = file.parent.path;
    parents.add(parent);
    _checkDirectory(parent);
    if (_stamp(file) != entry.value) throw _changed;
    file.deleteSync();
  }
  for (final path in [...parents.where((d) => d != album), album]) {
    _checkDirectory(path);
    final directory = Directory(path);
    if (directory.listSync(followLinks: false).isEmpty) directory.deleteSync();
  }
}

Future<_Inventory> _previewAsync(String path) =>
    Isolate.run(() => _preview(path));

Future<void> _removeAsync(String path, _Inventory inventory) =>
    Isolate.run(() => _removeFiles(path, inventory));

extension LibraryDeletion on LocalLibrary {
  void _checkFolder(LibraryFolder folder) {
    if (!_folders.contains(folder)) throw _changed;
    final path = folder.path;
    if (!_validFolder(path, folder.albumId) ||
        p.normalize(path) != path ||
        !_safeName(p.basename(path))) {
      throw _unsafe;
    }
    if (!_verifiedRoots.contains(p.dirname(path))) {
      throw const LibraryDeleteException('请先将此作品的上级目录设为下载目录并重新扫描');
    }
  }

  Future<LibraryDeletePlan> previewDelete(LibraryFolder folder) async {
    _checkFolder(folder);
    final inventory = _path == null && !Platform.isAndroid
        ? _preview(folder.path)
        : await _previewAsync(folder.path);
    return LibraryDeletePlan._(folder, inventory);
  }

  Future<void> deleteLocalFiles(LibraryDeletePlan plan) async {
    final failures = await deleteBatch([plan]);
    if (failures.isNotEmpty) throw failures.values.single;
  }

  /// Revalidate each confirmed folder independently. Keep failed entries in
  /// the index and persist successful removals together, even on a later error.
  Future<Map<LibraryFolder, LibraryDeleteException>> deleteBatch(
    Iterable<LibraryDeletePlan> plans,
  ) async {
    final batch = List.of(plans);
    if (batch.map((p) => p.folder.path).toSet().length != batch.length) {
      throw _unsafe;
    }
    final failures = <LibraryFolder, LibraryDeleteException>{};
    final removed = <LibraryFolder>{};
    await _enqueue(() async {
      try {
        for (final plan in batch) {
          try {
            await _deleteOne(plan);
            removed.add(plan.folder);
          } on LibraryDeleteException catch (error) {
            failures[plan.folder] = error;
          }
        }
      } finally {
        if (removed.isNotEmpty) {
          await _commit(_folders.where((f) => !removed.contains(f)).toList());
        }
      }
    }, propagate: true);
    return failures;
  }

  Future<void> _deleteOne(LibraryDeletePlan plan) async {
    final folder = plan.folder;
    _checkFolder(folder);
    Future<void> remove() async {
      try {
        if (_path == null && !Platform.isAndroid) {
          _removeFiles(folder.path, plan._inventory);
        } else {
          await _removeAsync(folder.path, plan._inventory);
        }
      } on FileSystemException {
        throw const LibraryDeleteException('删除未完成，请检查目录权限并刷新书库');
      }
    }

    final guard = withIdleAlbum;
    if (guard == null) {
      await remove();
    } else if (!await guard(folder.albumId, remove)) {
      throw const LibraryDeleteException('该作品正在下载或排队，请等待任务结束后重试');
    }
  }
}
