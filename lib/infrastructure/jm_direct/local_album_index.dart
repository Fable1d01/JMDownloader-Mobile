import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../../features/album_detail/models.dart';
import 'local_file_opener.dart';

typedef LocalReadingSource = ({
  String outputDir,
  List<String> entries,
  String imageFormat,
});

/// A short-lived snapshot for the detail page. History records alone do not
/// establish that a chapter is still on disk.
class LocalAlbumIndex {
  final readable = <String, LocalReadingSource>{};
  final exported = <String, String>{};
  final exportFolders = <String, String>{};
  final missing = <String>{};

  static Future<LocalAlbumIndex> load(
    String albumId,
    String downloadRoot,
    List<DownloadTask> completed, {
    List<String> indexedFolders = const [],
  }) async {
    LocalAlbumIndex collect() {
      final result = LocalAlbumIndex();
      final folders = {for (final task in completed) task.outputDir, ...indexedFolders};
      if (RegExp(r'^[0-9]{1,20}$').hasMatch(albumId) &&
          downloadRoot.isNotEmpty) {
        try {
          // Deleting history leaves files in place. Only consider direct
          // children bearing this exact album ID, including former titles.
          for (final entry in Directory(
            downloadRoot,
          ).listSync(followLinks: false)) {
            if (entry is Directory &&
                p.basename(entry.path).endsWith('_JM$albumId')) {
              folders.add(entry.path);
            }
          }
        } on FileSystemException {
          // Previously used roots can still be available.
        }
      }
      final scans = <String, LocalAlbumScanResult>{};
      for (final folder in folders) {
        scans[folder] = LocalAlbumFiles.scanSync(folder, const [], '');
      }
      final chapterNames = {
        for (final entry in scans.entries)
          entry.key: {for (final c in entry.value.chapters) c.folderName},
      };
      final packageNames = {
        for (final entry in scans.entries)
          entry.key: {
            for (final file in entry.value.packageFiles) p.basename(file.path),
          },
      };
      for (final task in completed) {
        final source = (
          outputDir: task.outputDir,
          entries: task.outputEntries,
          imageFormat: task.imageFormat,
        );
        if (task.outputFormat == 'images') {
          final available = chapterNames[task.outputDir]!;
          if (task.outputEntries.isEmpty) {
            // Older explicit selections have no folder list. The reader
            // asks for a choice if their local titles cannot be identified.
            final chapters = scans[task.outputDir]!.chapters;
            for (final id in task.photoIds) {
              if (chapters.any((c) => c.photoId.isEmpty || c.photoId == id)) {
                result.readable.putIfAbsent(id, () => source);
              } else {
                result.missing.add(id);
              }
            }
          }
          for (final name in task.outputEntries) {
            final id = chapterIdFromEntry(name);
            if (id.isEmpty) continue;
            if (available.contains(name)) {
              result.readable.putIfAbsent(id, () => source);
            } else {
              result.missing.add(id);
            }
          }
        } else {
          final packages = packageNames[task.outputDir]!;
          for (final name in task.outputEntries) {
            final ids = task.merge
                ? (task.resolvedPhotoIds.isEmpty
                      ? task.photoIds
                      : task.resolvedPhotoIds)
                : [chapterIdFromEntry(name)];
            for (final id in ids.where((id) => id.isNotEmpty)) {
              if (packages.contains(name)) {
                result.exportFolders.putIfAbsent(id, () => task.outputDir);
                result.exported.putIfAbsent(id, () => task.outputFormat);
              } else {
                result.missing.add(id);
              }
            }
          }
        }
      }
      for (final entry in scans.entries) {
        final chapters = entry.value.chapters.where(
          (c) => c.photoId.isNotEmpty,
        );
        final source = (
          outputDir: entry.key,
          entries: [for (final chapter in chapters) chapter.folderName],
          imageFormat: '',
        );
        for (final chapter in chapters) {
          result.readable.putIfAbsent(chapter.photoId, () => source);
        }
      }
      return result;
    }

    return Platform.isAndroid ? Isolate.run(collect) : collect();
  }
}
