import 'package:flutter/foundation.dart';

class AlbumEpisode {
  const AlbumEpisode({
    required this.photoId,
    required this.sortOrder,
    required this.title,
  });

  final String photoId;
  final int sortOrder;
  final String title;

  factory AlbumEpisode.fromJson(Map<String, Object?> json) {
    return AlbumEpisode(
      photoId: json['photo_id'] as String? ?? '',
      sortOrder: json['sort_order'] as int? ?? 0,
      title: json['title'] as String? ?? '',
    );
  }
}

/// Legacy tasks encode the chapter ID in the output name, even for split archives.
String chapterIdFromEntry(String name) =>
    RegExp(r'_P([0-9]{1,20})(?:\.(?:zip|pdf))?$').firstMatch(name)?.group(1) ?? '';

class DownloadTask {
  const DownloadTask({
    required this.taskId,
    required this.albumId,
    required this.photoIds,
    required this.status,
    required this.downloaded,
    required this.total,
    required this.error,
    this.title = '',
    this.coverUrl = '',
    this.outputDir = '',
    this.outputFormat = 'images',
    this.downloadRoot = '',
    this.imageFormat = '',
    this.outputEntries = const [],
    this.resolvedPhotoIds = const [],
    this.merge = false,
    this.startedAt,
    this.finishedAt,
  });

  final String taskId;
  final String albumId;
  final List<String> photoIds;
  final String status;
  final int downloaded;
  final int total;
  final String error;
  final String title;
  final String coverUrl;
  final String outputDir;
  final String outputFormat;
  final String downloadRoot;
  final String imageFormat;

  /// Direct children of outputDir produced by this task, in reading order.
  final List<String> outputEntries;

  /// Actual catalog at download time. Empty photoIds still means "request all".
  final List<String> resolvedPhotoIds;

  bool coversChapter(String id) {
    if (resolvedPhotoIds.isNotEmpty) return resolvedPhotoIds.contains(id);
    if (photoIds.isNotEmpty) return photoIds.contains(id);
    if (!isTerminal) return true;
    return outputEntries.any((name) => chapterIdFromEntry(name) == id);
  }

  /// pdf/zip 任务是否将所有章节合并为单个文件。保留此字段，
  /// 以便重新下载时使用相同的打包方式。
  final bool merge;
  final double? startedAt;
  final double? finishedAt;

  bool get isTerminal =>
      status == 'completed' || status == 'failed' || status == 'cancelled';

  double? get progress => total > 0 ? (downloaded / total).clamp(0.0, 1.0) : null;

  factory DownloadTask.fromJson(Map<String, Object?> json) {
    return DownloadTask(
      taskId: json['task_id'] as String? ?? '',
      albumId: json['album_id'] as String? ?? '',
      photoIds: (json['photo_ids'] as List<Object?>? ?? const []).cast<String>(),
      status: json['status'] as String? ?? '',
      downloaded: json['downloaded'] as int? ?? 0,
      total: json['total'] as int? ?? 0,
      error: json['error'] as String? ?? '',
      title: json['title'] as String? ?? '',
      coverUrl: json['cover_url'] as String? ?? '',
      outputDir: json['output_dir'] as String? ?? '',
      outputFormat: json['output_format'] as String? ?? 'images',
      downloadRoot: json['download_root'] as String? ?? '',
      imageFormat: json['image_format'] as String? ?? '',
      resolvedPhotoIds: List<String>.unmodifiable(
        (json['resolved_photo_ids'] as List? ?? const []).cast<String>(),
      ),
      outputEntries: List<String>.from(json['output_entries'] as List? ?? const []),
      merge: json['merge'] as bool? ?? false,
      startedAt: (json['started_at'] as num?)?.toDouble(),
      finishedAt: (json['finished_at'] as num?)?.toDouble(),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is DownloadTask &&
        other.taskId == taskId &&
        other.albumId == albumId &&
        listEquals(other.photoIds, photoIds) &&
        other.status == status &&
        other.downloaded == downloaded &&
        other.total == total &&
        other.error == error &&
        other.title == title &&
        other.coverUrl == coverUrl &&
        other.outputDir == outputDir &&
        other.outputFormat == outputFormat &&
        other.downloadRoot == downloadRoot &&
        other.imageFormat == imageFormat &&
        listEquals(other.resolvedPhotoIds, resolvedPhotoIds) &&
        listEquals(other.outputEntries, outputEntries) &&
        other.merge == merge &&
        other.startedAt == startedAt &&
        other.finishedAt == finishedAt;
  }

  @override
  int get hashCode => Object.hash(
        taskId,
        albumId,
        Object.hashAll(photoIds),
        status,
        downloaded,
        total,
        error,
        title,
        coverUrl,
        outputDir,
        outputFormat,
        downloadRoot,
        imageFormat,
        Object.hashAll(resolvedPhotoIds),
        Object.hashAll(outputEntries),
        merge,
        startedAt,
        finishedAt,
      );
}

class AlbumDetail {
  const AlbumDetail({
    required this.albumId,
    required this.title,
    required this.url,
    required this.coverUrl,
    required this.authors,
    required this.tags,
    required this.description,
    required this.pubDate,
    required this.updateDate,
    required this.pageCount,
    required this.episodes,
  });

  final String albumId;
  final String title;
  final String url;
  final String coverUrl;
  final List<String> authors;
  final List<String> tags;
  final String description;
  final String pubDate;
  final String updateDate;
  final int pageCount;
  final List<AlbumEpisode> episodes;

  factory AlbumDetail.fromJson(Map<String, Object?> json) {
    final episodeJson = json['episodes'] as List<Object?>? ?? const [];
    return AlbumDetail(
      albumId: json['album_id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      url: json['url'] as String? ?? '',
      coverUrl: json['cover_url'] as String? ?? '',
      authors: (json['authors'] as List<Object?>? ?? const []).cast<String>(),
      tags: (json['tags'] as List<Object?>? ?? const []).cast<String>(),
      description: json['description'] as String? ?? '',
      pubDate: json['pub_date'] as String? ?? '',
      updateDate: json['update_date'] as String? ?? '',
      pageCount: json['page_count'] as int? ?? 0,
      episodes: episodeJson
          .cast<Map<String, Object?>>()
          .map(AlbumEpisode.fromJson)
          .toList(growable: false),
    );
  }
}
