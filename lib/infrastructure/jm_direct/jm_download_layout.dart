import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../features/album_detail/models.dart';
import 'jm_download_root.dart';
import 'jm_packager.dart';

abstract final class JmDownloadLayout {
  static String rootFor(DownloadTask task, String fallback) {
    if (task.downloadRoot.isNotEmpty) return task.downloadRoot;
    if (task.outputDir.isNotEmpty) {
      _checkAlbumName(task);
      return p.dirname(task.outputDir);
    }
    return Directory(fallback).absolute.path;
  }

  static void _checkAlbumName(DownloadTask task) {
    if (!RegExp(r'^[0-9]{1,20}$').hasMatch(task.albumId) ||
        !p.isAbsolute(task.outputDir) ||
        p.split(task.outputDir).contains('..') ||
        !p.basename(task.outputDir).endsWith('_JM${task.albumId}')) {
      throw const FileSystemException('历史任务的下载目录无效');
    }
  }

  static Future<Directory> albumDirectory(
    JmDownloadRoot root,
    DownloadTask task,
    String albumTitle,
  ) async {
    final String path;
    if (task.outputDir.isNotEmpty) {
      _checkAlbumName(task);
      path = task.outputDir;
      if (!p.equals(p.dirname(path), root.path)) {
        throw const FileSystemException('历史任务的下载目录与下载位置不一致');
      }
    } else {
      final id = 'JM${task.albumId}';
      path = p.join(
        root.path,
        '${JmPackager.sanitizeFileName(albumTitle, fallback: id)}_$id',
      );
    }
    await root.check(path);
    return Directory(path);
  }

  static Directory workDirectory(Directory albumDir, DownloadTask task) =>
      task.outputFormat == 'images'
      ? albumDir
      : Directory(
          p.join(
            albumDir.path,
            '.work-${sha256.convert(utf8.encode(task.taskId))}',
          ),
        );

  static Future<void> discardWork(DownloadTask task) async {
    if (task.outputDir.isEmpty ||
        !const {'zip', 'pdf'}.contains(task.outputFormat)) {
      return;
    }
    final base = rootFor(task, '');
    if (!await Directory(base).exists()) return;
    final root = await JmDownloadRoot.open(base);
    final album = await albumDirectory(root, task, task.title);
    final work = workDirectory(album, task);
    await root.check(work.path);
    if (await work.exists()) await work.delete(recursive: true);
  }

  static String chapterStem(AlbumEpisode episode) {
    final order = episode.sortOrder.toString().padLeft(2, '0');
    final title = episode.title.trim().isEmpty ? '第$order话' : episode.title;
    return '${order}_${JmPackager.sanitizeFileName(title, fallback: 'chapter')}';
  }

  static String chapterName(AlbumEpisode episode) =>
      '${chapterStem(episode)}_P${episode.photoId}';

  static String mergedName(
    DownloadTask task,
    String albumName,
    List<AlbumEpisode> episodes,
  ) {
    if (task.photoIds.isEmpty) return '$albumName.${task.outputFormat}';
    final ids = episodes.map((ep) => ep.photoId).toList()..sort();
    final selection = ids.length == 1
        ? 'P${ids.single}'
        : '${ids.length}chap-${sha256.convert(utf8.encode(ids.join(','))).toString().substring(0, 24)}';
    return 'JM${task.albumId}-$selection.${task.outputFormat}';
  }

  // Old task records did not store an image format. Use the existing chapters
  // only as a format hint. A legacy folder name alone cannot identify a page.
  static Future<String> legacyFormat(
    JmDownloadRoot root,
    Directory work,
    List<AlbumEpisode> episodes,
    String fallback,
  ) async {
    await root.check(work.path);
    if (!await work.exists()) return fallback;
    final formats = <String>{};
    for (final episode in episodes) {
      for (final name in {chapterStem(episode), chapterName(episode)}) {
        final chapter = Directory(p.join(work.path, name));
        await root.check(chapter.path);
        if (!await chapter.exists()) continue;
        await for (final page in chapter.list(followLinks: false)) {
          if (page is! File) continue;
          final match = RegExp(
            r'^\d{5}\.(jpg|png|gif|webp)$',
          ).firstMatch(p.basename(page.path));
          if (match == null) continue;
          final ext = match[1]!;
          formats.add(ext == 'gif' ? 'webp' : ext);
          if (formats.length > 1) return fallback;
        }
      }
    }
    return formats.isEmpty ? fallback : formats.single;
  }
}
