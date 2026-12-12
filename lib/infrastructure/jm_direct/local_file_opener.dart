import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';

import '../../features/album_detail/models.dart';
import 'android_foreground_bridge.dart';
import 'jm_chapter_manifest.dart';

class LocalComicChapter {
  const LocalComicChapter({
    required this.title,
    required this.imageFiles,
    this.photoId = '',
    this.folderName = '',
    this.hasManifest = false,
  });

  final String title;
  final List<File> imageFiles;
  final String photoId;
  final String folderName;
  final bool hasManifest;
}

/// Old folders lack an ID. Never guess between similarly named chapters.
int uniqueLegacyChapter(List<LocalComicChapter> chapters, String title) {
  if (title.trim().isEmpty) return -1;
  final matches = [
    for (final (index, chapter) in chapters.indexed)
      if (chapter.photoId.isEmpty && chapter.title == title.trim()) index,
  ];
  return matches.length == 1 ? matches.single : -1;
}

class LocalAlbumScanResult {
  const LocalAlbumScanResult({
    required this.chapters,
    required this.packageFiles,
    this.incompleteChapters = 0,
  });

  static const empty = LocalAlbumScanResult(
    chapters: <LocalComicChapter>[],
    packageFiles: <File>[],
  );

  final List<LocalComicChapter> chapters;
  final List<File> packageFiles;
  final int incompleteChapters;

  bool get isEmpty => chapters.isEmpty && packageFiles.isEmpty;
}

/// 扫描本地已下载本子目录中的图片章节与 PDF/ZIP 包文件。
abstract final class LocalAlbumFiles {
  static const Set<String> imageExtensions = <String>{
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
  };

  static const Set<String> packageExtensions = <String>{'.pdf', '.zip'};

  static Future<LocalAlbumScanResult> scan(String outputDir, {
    List<String> entries = const [],
    String imageFormat = '',
  }) async {
    LocalAlbumScanResult run() => scanSync(outputDir, entries, imageFormat);
    return Platform.isAndroid ? Isolate.run(run) : run();
  }

  static LocalAlbumScanResult scanSync(
    String outputDir, List<String> entries, String imageFormat,
  ) {
    try {
      return _scan(outputDir, entries, imageFormat);
    } on FileSystemException {
      return LocalAlbumScanResult.empty;
    }
  }

  static LocalAlbumScanResult _scan(
    String outputDir, List<String> entries, String imageFormat,
  ) {
    final trimmed = outputDir.trim();
    if (trimmed.isEmpty) {
      return LocalAlbumScanResult.empty;
    }
    final root = Directory(trimmed);
    if (FileSystemEntity.typeSync(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return LocalAlbumScanResult.empty;
    }

    final entities = root.listSync(followLinks: false);
    final subDirs = <Directory>[];
    final rootImages = <File>[];
    final packageFiles = <File>[];

    final positions = {for (final (index, name) in entries.indexed) name: index};
    int compareEntries(FileSystemEntity a, FileSystemEntity b) {
      final left = _baseName(a.path);
      final right = _baseName(b.path);
      return positions.isEmpty
          ? _compareNames(left, right)
          : positions[left]!.compareTo(positions[right]!);
    }

    for (final entity in entities) {
      final name = _baseName(entity.path);
      if (name.startsWith('.')) continue;
      if (positions.isNotEmpty && !positions.containsKey(name)) continue;
      if (entity is Directory) {
        subDirs.add(entity);
      } else if (entity is File) {
        final ext = _extension(name);
        if (imageExtensions.contains(ext)) {
          rootImages.add(entity);
        } else if (packageExtensions.contains(ext)) {
          packageFiles.add(entity);
        }
      }
    }

    subDirs.sort(compareEntries);
    packageFiles.sort(compareEntries);

    final chapters = <LocalComicChapter>[];
    var incomplete = 0;
    for (final dir in subDirs) {
      List<File> files;
      try {
        files = dir.listSync(followLinks: false).whereType<File>().where(
          (file) => !_baseName(file.path).startsWith('.') &&
              imageExtensions.contains(_extension(file.path)),
        ).toList();
      } on FileSystemException {
        incomplete++;
        continue;
      }
      final manifest = JmChapterManifest.read(dir, files, imageFormat);
      final pages = manifest ?? _orderedPages(files, imageFormat);
      if (pages.isEmpty) {
        if (manifest != null || files.isNotEmpty) incomplete++;
        continue;
      }
      chapters.add(
        LocalComicChapter(
          photoId: chapterIdFromEntry(_baseName(dir.path)),
          folderName: _baseName(dir.path),
          title: _formatChapterTitle(_baseName(dir.path)),
          imageFiles: pages,
          hasManifest: manifest != null,
        ),
      );
    }

    final loose = _orderedPages(rootImages, imageFormat);
    if (loose.isNotEmpty) {
      chapters.insert(
        0,
        LocalComicChapter(
          title: chapters.isEmpty ? '全本' : '默认章节',
          imageFiles: loose,
        ),
      );
    }

    return LocalAlbumScanResult(
      chapters: List<LocalComicChapter>.unmodifiable(chapters),
      packageFiles: List<File>.unmodifiable(packageFiles),
      incompleteChapters: incomplete,
    );
  }

  // Older downloads used unpadded page numbers. Chapters can exceed 99.
  static final _number = RegExp(r'^\d+');
  static int _compareNames(String a, String b) {
    final left = _number.stringMatch(a);
    final right = _number.stringMatch(b);
    if (left == null && right != null) return 1;
    if (right == null && left != null) return -1;
    if (left != null && right != null) {
      final cmp = (int.tryParse(left) ?? -1).compareTo(int.tryParse(right) ?? -1);
      if (cmp != 0) return cmp;
    }
    return a.compareTo(b);
  }

  static List<File> _orderedPages(List<File> files, String preferred) {
    files.sort((a, b) => _compareNames(_baseName(a.path), _baseName(b.path)));
    final pages = <String, File>{};
    // A refresh of a legacy folder may have staged revised pages before
    // failing. They are visible only through a committed manifest.
    final revised = RegExp(r'^\d{5}-[0-9a-f]{24}\.[a-z]+$');
    final pageName = RegExp(r'^(\d{5})\.[a-z]+$', caseSensitive: false);
    for (final file in files) {
      final name = _baseName(file.path);
      if (revised.hasMatch(name)) continue;
      final match = pageName.firstMatch(name);
      final key = match?[1] ?? name;
      if (!pages.containsKey(key) || _extension(name) == '.$preferred') {
        pages[key] = file;
      }
    }
    return List.unmodifiable(pages.values);
  }

  static String _formatChapterTitle(String folderName) {
    final match = RegExp(r'^\d+_(.+)$').firstMatch(folderName);
    if (match != null) {
      return match.group(1)!.replaceFirst(RegExp(r'_P\d+$'), '').trim();
    }
    return folderName;
  }

  static String _baseName(String path) {
    final normalized = path.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx >= 0 ? normalized.substring(idx + 1) : normalized;
  }

  static String _extension(String path) {
    final name = _baseName(path).toLowerCase();
    final dot = name.lastIndexOf('.');
    return dot >= 0 ? name.substring(dot) : '';
  }
}

/// 跨平台打开本地下载文件或目录（Android 走 FileProvider / DocumentsUI，桌面走系统默认命令）。
class LocalFileOpener {
  const LocalFileOpener({
    MethodChannel channel = const MethodChannel(
      AndroidForegroundServiceBridge.defaultChannelName,
    ),
  }) : _channel = channel;

  final MethodChannel _channel;

  Future<bool> openFile(String filePath, {String? mimeType}) async {
    try {
      if (Platform.isAndroid) {
        final ok = await _channel.invokeMethod<bool>(
          'openFile',
          <String, Object?>{'path': filePath, 'mimeType': mimeType},
        );
        return ok ?? false;
      }
      if (Platform.isWindows) {
        final result = await Process.run('cmd', ['/c', 'start', '', filePath]);
        return result.exitCode == 0;
      }
      if (Platform.isMacOS) {
        final result = await Process.run('open', [filePath]);
        return result.exitCode == 0;
      }
      final result = await Process.run('xdg-open', [filePath]);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openDirectory(String dirPath) async {
    try {
      if (Platform.isAndroid) {
        final ok = await _channel.invokeMethod<bool>(
          'openDirectory',
          <String, Object?>{'path': dirPath},
        );
        return ok ?? false;
      }
      if (Platform.isWindows) {
        // Windows explorer.exe 成功拉起窗口时常返回非 0 退出码，能启动进程即视为成功。
        await Process.run('explorer', [dirPath]);
        return true;
      }
      if (Platform.isMacOS) {
        final result = await Process.run('open', [dirPath]);
        return result.exitCode == 0;
      }
      final result = await Process.run('xdg-open', [dirPath]);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}
