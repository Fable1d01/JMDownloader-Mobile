import 'dart:io';

import 'package:flutter/services.dart';

import 'android_foreground_bridge.dart';

class LocalComicChapter {
  const LocalComicChapter({
    required this.title,
    required this.imageFiles,
  });

  final String title;
  final List<File> imageFiles;
}

class LocalAlbumScanResult {
  const LocalAlbumScanResult({
    required this.chapters,
    required this.packageFiles,
  });

  static const empty = LocalAlbumScanResult(
    chapters: <LocalComicChapter>[],
    packageFiles: <File>[],
  );

  final List<LocalComicChapter> chapters;
  final List<File> packageFiles;

  bool get isEmpty => chapters.isEmpty && packageFiles.isEmpty;
}

/// 扫描本地已下载本子目录中的图片章节与 PDF/ZIP 包文件。
abstract final class LocalAlbumFiles {
  static const Set<String> _imageExtensions = <String>{
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
  };

  static const Set<String> _packageExtensions = <String>{'.pdf', '.zip'};

  static Future<LocalAlbumScanResult> scan(String outputDir, {
    List<String> entries = const [],
    String imageFormat = '',
  }) async {
    final trimmed = outputDir.trim();
    if (trimmed.isEmpty) {
      return LocalAlbumScanResult.empty;
    }
    final root = Directory(trimmed);
    if (!root.existsSync()) {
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
          ? left.compareTo(right)
          : positions[left]!.compareTo(positions[right]!);
    }

    for (final entity in entities) {
      final name = _baseName(entity.path);
      if (positions.isNotEmpty && !positions.containsKey(name)) continue;
      if (entity is Directory) {
        if (name == '.work' || name.startsWith('.')) {
          continue;
        }
        subDirs.add(entity);
      } else if (entity is File) {
        final ext = _extension(name);
        if (_imageExtensions.contains(ext)) {
          rootImages.add(entity);
        } else if (_packageExtensions.contains(ext)) {
          packageFiles.add(entity);
        }
      }
    }

    subDirs.sort(compareEntries);
    packageFiles.sort(compareEntries);

    final chapters = <LocalComicChapter>[];
    for (final dir in subDirs) {
      final files = dir
          .listSync(followLinks: false)
          .whereType<File>()
          .where((e) => _imageExtensions.contains(_extension(e.path)))
          .toList();
      if (files.isEmpty) {
        continue;
      }
      chapters.add(
        LocalComicChapter(
          title: _formatChapterTitle(_baseName(dir.path)),
          imageFiles: _orderedPages(files, imageFormat),
        ),
      );
    }

    if (rootImages.isNotEmpty) {
      chapters.insert(
        0,
        LocalComicChapter(
          title: chapters.isEmpty ? '全本' : '默认章节',
          imageFiles: _orderedPages(rootImages, imageFormat),
        ),
      );
    }

    return LocalAlbumScanResult(
      chapters: List<LocalComicChapter>.unmodifiable(chapters),
      packageFiles: List<File>.unmodifiable(packageFiles),
    );
  }

  static List<File> _orderedPages(List<File> files, String preferred) {
    files.sort((a, b) => _baseName(a.path).compareTo(_baseName(b.path)));
    final pages = <String, File>{};
    final pageName = RegExp(r'^(\d{5})\.[a-z]+$', caseSensitive: false);
    for (final file in files) {
      final name = _baseName(file.path);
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
