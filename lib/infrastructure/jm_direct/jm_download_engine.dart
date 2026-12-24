import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken;
import 'package:path/path.dart' as p;

import '../../app/error_text.dart';
import '../../features/album_detail/models.dart';
import 'jm_chapter_manifest.dart';
import 'jm_direct_api.dart';
import 'jm_direct_store.dart';
import 'jm_download_layout.dart';
import 'jm_download_root.dart';
import 'jm_foreground_bridge.dart';
import 'jm_image_decoder.dart';
import 'jm_image_limits.dart';
import 'jm_mobile_client.dart';
import 'jm_packager.dart';
import 'jm_task_store.dart';

class _TaskStoppedException implements Exception {
  const _TaskStoppedException();
}

class _ImageJob {
  _ImageJob({
    required this.chapterFolder,
    required this.photo,
    required this.imageName,
    required this.pathStem,
  });

  final String chapterFolder;
  final JmPhotoDetail photo;
  final String imageName;
  final String pathStem;
  late File targetFile;
  String get archivePath => '$chapterFolder/${p.basename(targetFile.path)}';
}

/// 纯 Dart 并发下载引擎：多任务队列、章节内有界并发拉图、Isolate 反混淆、
/// 单图断点续传、ZIP/PDF 打包与前台服务进度桥接。
class JmDownloadEngine implements JmDownloadBackend {
  JmDownloadEngine({
    required JmMobileClient client,
    required JmDirectStore settingsStore,
    JmTaskStore? taskStore,
    this.onDownloadCompleted,
    required String defaultDownloadDir,
    JmForegroundServiceBridge foregroundBridge =
        const NoopForegroundServiceBridge(),
  })  : _client = client,
        _settingsStore = settingsStore,
        _taskStore = taskStore ?? MemoryTaskStore(),
        _defaultDownloadDir = defaultDownloadDir,
        _foregroundBridge = foregroundBridge;

  /// The library is a derived cache. Its availability cannot change a committed task.
  final Future<void> Function(DownloadTask task)? onDownloadCompleted;
  final JmMobileClient _client;
  final JmDirectStore _settingsStore;
  final JmTaskStore _taskStore;
  final String _defaultDownloadDir;
  final JmForegroundServiceBridge _foregroundBridge;

  final List<DownloadTask> _tasks = <DownloadTask>[];
  final Queue<String> _pendingQueue = Queue<String>();
  final Set<String> _runningIds = <String>{};
  final Set<String> _runningAlbums = {};
  final Queue<Completer<void>> _imageWaiters = Queue();
  int _activeImages = 0;
  final Set<String> _cancelRequested = <String>{};
  final Map<String, Future<void>> _runningFutures = <String, Future<void>>{};
  final Map<String, JmPackageCancelToken> _cancelTokens =
      <String, JmPackageCancelToken>{};

  Future<void> _commands = Future<void>.value();
  Future<void>? _loadFuture;
  bool _disposed = false;
  int _seq = 0;

  Future<T> _command<T>(Future<T> Function() action) {
    if (_disposed) return Future.error(StateError('下载引擎已关闭'));
    final next = _commands.then((_) => action());
    _commands = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> _ensureLoaded() {
    return _loadFuture ??= () async {
      final loaded = await _taskStore.loadAll();
      if (_disposed) {
        return;
      }
      _tasks
        ..clear()
        ..addAll(loaded);

      // 将上次异常中止的 queued / running 任务恢复为 queued 并重新入队。
      for (var i = _tasks.length - 1; i >= 0; i--) {
        final task = _tasks[i];
        if (!task.isTerminal) {
          final reset = _copyTask(
            task,
            status: 'queued',
            error: '',
            finishedAt: null,
          );
          _tasks[i] = reset;
          _pendingQueue.add(reset.taskId);
        }
      }
      unawaited(_pumpQueue());
    }();
  }

  /// 等待当前所有排队及执行中的任务全部落盘结束（主要用于测试）。
  Future<void> waitForIdle() async {
    await _commands;
    if (_disposed && _loadFuture == null) return;
    await _ensureLoaded();
    while (_runningFutures.isNotEmpty || _pendingQueue.isNotEmpty) {
      if (_runningFutures.isEmpty) {
        await _pumpQueue();
        if (_runningFutures.isEmpty) {
          break;
        }
      }
      await Future.wait(List<Future<void>>.from(_runningFutures.values));
    }
  }

  // Android can expose the same app directory as /data/user/0 and /data/data.
  // Running jobs store the resolved path, queued jobs may still use the alias.
  static Future<String> _rootIdentity(String path) async {
    if (path.isEmpty) return path;
    try {
      return await Directory(path).resolveSymbolicLinks();
    } on FileSystemException {
      // A queued job may not have created its download directory yet.
      return path;
    }
  }

  Future<DownloadTask?> _activeMatch(DownloadTask candidate) async {
    final ids = candidate.photoIds.toSet();
    String? root;
    for (var i = 0; i < _tasks.length; i++) {
      final other = _tasks[i];
      if (other.isTerminal ||
          other.status == 'cancel_pending' ||
          other.albumId != candidate.albumId ||
          other.imageFormat != candidate.imageFormat ||
          other.outputFormat != candidate.outputFormat ||
          (candidate.outputFormat != 'images' && other.merge != candidate.merge) ||
          ids.length != other.photoIds.length ||
          !ids.containsAll(other.photoIds)) {
        continue;
      }
      if (!p.equals(other.downloadRoot, candidate.downloadRoot)) {
        root ??= await _rootIdentity(candidate.downloadRoot);
        if (!p.equals(root, await _rootIdentity(other.downloadRoot))) continue;
      }
      // Commands are serialized, but the worker may finish during path lookup.
      final current = _tasks[i];
      if (!current.isTerminal && current.status != 'cancel_pending') {
        return current;
      }
    }
    return null;
  }

  @override
  Future<DownloadTask> createDownload(
    String albumId,
    List<String> photoIds, {
    String output = 'images',
    bool? merge,
  }) => _command(() async {
    await _ensureLoaded();
    final normalizedAlbum = _normalizeId(albumId);
    if (normalizedAlbum.isEmpty || normalizedAlbum.length > 20) {
      throw const JmDirectException(
        '请输入有效的 JM ID',
        statusCode: 400,
        code: 'invalid_album_id',
        retryable: false,
      );
    }

    final settings = await _settingsStore.loadSettings();
    final normalizedOutput = _normalizeOutput(output);
    final resolvedMerge = merge ?? settings.defaultMerge;
    final taskId =
        'task-${DateTime.now().microsecondsSinceEpoch}-${++_seq}';

    final task = DownloadTask(
      taskId: taskId,
      albumId: normalizedAlbum,
      photoIds: List<String>.unmodifiable(photoIds.map((id) => id.trim()).toSet()),
      status: 'queued',
      downloaded: 0,
      total: 0,
      error: '',
      outputFormat: normalizedOutput,
      downloadRoot: Directory(settings.downloadDir.trim().isEmpty
          ? _defaultDownloadDir : settings.downloadDir.trim()).absolute.path,
      imageFormat: settings.imageFormat,
      merge: resolvedMerge,
    );

    final active = await _activeMatch(task);
    if (active != null) return active;
    await _taskStore.upsert(task);
    _tasks.insert(0, task);
    _pendingQueue.add(taskId);
    unawaited(_pumpQueue());
    return task;
  });

  @override
  Future<DownloadTask> getDownload(String taskId) async {
    await _ensureLoaded();
    final idx = _tasks.indexWhere((t) => t.taskId == taskId);
    if (idx < 0) {
      throw JmDirectException(
        '找不到下载任务：$taskId',
        statusCode: 404,
        code: 'task_not_found',
        retryable: false,
      );
    }
    return _tasks[idx];
  }

  @override
  Future<List<DownloadTask>> listDownloads() async {
    await _ensureLoaded();
    return List<DownloadTask>.unmodifiable(_tasks);
  }

  @override
  Future<DownloadTask> cancelDownload(String taskId) => _command(() async {
    await _ensureLoaded();
    final idx = _tasks.indexWhere((t) => t.taskId == taskId);
    if (idx < 0) {
      throw JmDirectException(
        '找不到下载任务：$taskId',
        statusCode: 404,
        code: 'task_not_found',
        retryable: false,
      );
    }
    final current = _tasks[idx];
    if (current.isTerminal) {
      return current;
    }

    _pendingQueue.remove(taskId);
    if (_runningIds.contains(taskId)) {
      _cancelRequested.add(taskId);
      _cancelTokens[taskId]?.cancel();
    }
    final cancelled = _copyTask(current, status: 'cancelled', finishedAt: _nowSeconds());
    // Do not advertise a durable cancellation before the journal acknowledges it.
    // Keep a failed write actionable even after the network workers have exited.
    final pending = _copyTask(current, status: 'cancel_pending', error: '正在保存取消状态');
    _tasks[idx] = pending;
    try {
      try {
        await _taskStore.upsert(cancelled);
      } on FileSystemException {
        await _taskStore.upsert(cancelled);
      }
    } catch (_) {
      const message = '任务已停止，取消状态未保存。重启后可能续传，请再次点击取消。';
      _tasks[idx] = _copyTask(pending, error: message);
      throw const JmDirectException(message, code: 'cancel_not_saved');
    }
    _tasks[idx] = cancelled;
    if (!_disposed) await _foregroundBridge.onTaskFinished(cancelled);
    await _notifyIdleIfNeeded();
    return cancelled;
  });

  @override
  Future<DownloadTask> retryDownload(String taskId) async {
    // A draining worker must not hold the command queue for unrelated albums.
    await _commands;
    if (_tasks.any((t) => t.taskId == taskId && t.isTerminal)) {
      await _runningFutures[taskId];
    }
    return _command(() => _retryStopped(taskId));
  }

  Future<DownloadTask> _retryStopped(String taskId) async {
    await _ensureLoaded();
    final idx = _tasks.indexWhere((t) => t.taskId == taskId);
    if (idx < 0) {
      throw JmDirectException(
        '找不到下载任务：$taskId',
        statusCode: 404,
        code: 'task_not_found',
        retryable: false,
      );
    }
    final current = _tasks[idx];
    if (current.status != 'failed' && current.status != 'cancelled') {
      throw const JmDirectException(
        '只有失败或已取消的任务可以重试',
        statusCode: 409,
        code: 'invalid_task_state',
        retryable: false,
      );
    }

    final active = await _activeMatch(current);
    if (active != null) return active;
    if (_runningIds.contains(taskId)) {
      throw const JmDirectException('任务尚未停止，请稍后重试');
    }
    final requeued = _copyTask(
      current,
      status: 'queued',
      error: '',
      finishedAt: null,
    );
    await _taskStore.upsert(requeued);
    _tasks[idx] = requeued;
    _pendingQueue.add(taskId);
    unawaited(_pumpQueue());
    return requeued;
  }

  /// Reserve just this album using the scheduler's existing exclusion set.
  /// Downloads submitted during the operation queue normally and start later.
  Future<bool> withIdleAlbum(
    String albumId,
    Future<void> Function() operation,
  ) async {
    final reserved = await _command(() async {
      await _ensureLoaded();
      if (_disposed ||
          _tasks.any((task) => task.albumId == albumId && !task.isTerminal)) {
        return false;
      }
      return _runningAlbums.add(albumId);
    });
    if (!reserved) return false;
    try {
      await operation();
      return true;
    } finally {
      _runningAlbums.remove(albumId);
      unawaited(_pumpQueue());
    }
  }

  @override
  Future<void> deleteDownload(String taskId) => _command(() async {
    await _ensureLoaded();
    final idx = _tasks.indexWhere((t) => t.taskId == taskId);
    if (idx < 0) {
      return;
    }
    if (!_tasks[idx].isTerminal) {
      throw const JmDirectException(
        '不能删除进行中的下载任务',
        statusCode: 409,
        code: 'task_active',
        retryable: false,
      );
    }
    await _runningFutures[taskId];
    await JmDownloadLayout.discardWork(_tasks[idx]);
    await _taskStore.delete(taskId);
    _tasks.removeAt(idx);
  });

  @override
  Future<List<String>> clearHistory() => _command(() async {
    await _ensureLoaded();
    final removable = _tasks.where((t) => t.isTerminal).toList();
    if (removable.isEmpty) return const <String>[];
    for (final task in removable) {
      await _runningFutures[task.taskId];
      await JmDownloadLayout.discardWork(task);
    }
    final removedIds = removable.map((task) => task.taskId).toSet();
    await _taskStore.deleteMany(removedIds);
    _tasks.removeWhere((t) => removedIds.contains(t.taskId));
    return removedIds.toList();
  });

  Future<void> _pumpQueue() async {
    if (_disposed || _pendingQueue.isEmpty) {
      return;
    }
    // A read failure must reach the task's normal failure path, not escape
    // an unawaited queue pump and leave jobs permanently queued. The task
    // itself reads settings before performing any downloads.
    final maxConcurrent = await _settingsStore.loadSettings().then<int>(
      (settings) => settings.maxConcurrentDownloads.clamp(
        JmDirectApi.minMobileConcurrent,
        JmDirectApi.maxMobileConcurrent,
      ),
      onError: (Object _) => JmDirectApi.minMobileConcurrent,
    );

    var remaining = _pendingQueue.length;
    while (remaining-- > 0 &&
        !_disposed &&
        _runningIds.length < maxConcurrent &&
        _pendingQueue.isNotEmpty) {
      final taskId = _pendingQueue.removeFirst();
      final idx = _tasks.indexWhere((t) => t.taskId == taskId);
      if (idx < 0 || _tasks[idx].isTerminal || _runningIds.contains(taskId)) {
        continue;
      }
      final albumId = _tasks[idx].albumId;
      if (!_runningAlbums.add(albumId)) {
        _pendingQueue.addLast(taskId);
        continue;
      }
      _runningIds.add(taskId);
      final future = _runTask(taskId, albumId);
      _runningFutures[taskId] = future;
    }
  }

  // One Dio token per operation: completed pages must not stay attached
  // to a single long-lived cancellation future for an entire book.
  Future<T> _request<T>(
    String taskId, Future<T> Function(CancelToken) request,
  ) async {
    _checkCancelled(taskId);
    final owner = _cancelTokens[taskId]!;
    final token = CancelToken();
    void cancel() => token.cancel();
    owner.addListener(cancel);
    try {
      return await request(token);
    } finally {
      owner.removeListener(cancel);
    }
  }

  Future<void> _runTask(String taskId, String albumId) async {
    final cancelToken = JmPackageCancelToken();
    _cancelTokens[taskId] = cancelToken;
    try {
      _checkCancelled(taskId);
      final settings = await _settingsStore.loadSettings();
      var task = await _updateTask(
        taskId,
        (t) => _copyTask(
          t,
          status: 'running',
          error: '',
          startedAt: t.startedAt ?? _nowSeconds(),
          finishedAt: null,
        ),
      );
      if (task == null) {
        return;
      }
      await _reportProgress(task);

      if (!RegExp(r'^[0-9]{1,20}$').hasMatch(albumId)) {
        throw const JmDirectException('无效的本地相册 ID', retryable: false);
      }
      final album = await _request(taskId,
          (token) => _client.getAlbumDetail(albumId, cancelToken: token));
      _checkCancelled(taskId);

      task = await _updateTask(
        taskId,
        (t) => _copyTask(t, title: album.title, coverUrl: album.coverUrl),
      );
      if (task == null) {
        return;
      }

      final targetEpisodes = _resolveEpisodes(album, task.photoIds);
      final photos = <({AlbumEpisode episode, JmPhotoDetail photo})>[];
      var totalImages = 0;
      for (final episode in targetEpisodes) {
        _checkCancelled(taskId);
        final photo = await _request(taskId,
            (token) => _client.getPhotoDetail(episode.photoId, cancelToken: token));
        _checkCancelled(taskId);
        if (photo.images.isEmpty) {
          throw JmDirectException('章节 ${episode.photoId} 没有返回任何页面，请稍后重试',
              code: 'empty_chapter', retryable: true);
        }
        totalImages += photo.images.length;
        if (totalImages > 20000) {
          throw const JmDirectException(
            '单次下载超过 20000 页，请分章下载',
            retryable: false,
          );
        }
        photos.add((episode: episode, photo: photo));
      }

      final configuredDir = settings.downloadDir.trim();
      final baseDir = JmDownloadLayout.rootFor(
        task, configuredDir.isEmpty ? _defaultDownloadDir : configuredDir,
      );
      final root = await JmDownloadRoot.open(baseDir);
      final albumDir = await JmDownloadLayout.albumDirectory(
        root, task, album.title,
      );
      final albumSlug = p.basename(albumDir.path);
      final workRoot = JmDownloadLayout.workDirectory(albumDir, task);
      final format = task.imageFormat.isNotEmpty
          ? task.imageFormat
          : await JmDownloadLayout.legacyFormat(
              root, workRoot, targetEpisodes, settings.imageFormat,
            );
      final effectiveImageFormat =
          task.outputFormat == 'pdf' && format == 'webp' ? 'jpg' : format;
      final mergedName = JmDownloadLayout.mergedName(task, albumSlug, targetEpisodes);
      _checkCancelled(taskId);

      task = await _updateTask(
        taskId,
        (t) => _copyTask(
          t,
          outputDir: albumDir.path,
          downloadRoot: root.path,
          imageFormat: format,
          downloaded: 0,
          total: totalImages,
        ),
      );
      if (task == null) {
        return;
      }
      await _reportProgress(task);

      final jobs = <_ImageJob>[];
      final manifests = <String, JmChapterManifest>{};
      final chapterGroups = <String, List<_ImageJob>>{};
      for (final entry in photos) {
        final chapterFolder = JmDownloadLayout.chapterName(entry.episode);
        final chapterDir = Directory(
          '${workRoot.path}${Platform.pathSeparator}$chapterFolder',
        );

        final manifest = task.outputFormat == 'images'
            ? await JmChapterManifest.prepare(root, chapterDir, entry.photo.images)
            : null;
        if (manifest != null) manifests[chapterFolder] = manifest;
        _checkCancelled(taskId);
        final list = chapterGroups.putIfAbsent(
          chapterFolder,
          () => <_ImageJob>[],
        );
        for (var i = 0; i < entry.photo.images.length; i++) {
          final imageName = entry.photo.images[i];
          final pageStem = manifest?.stems[i] ?? (i + 1).toString().padLeft(5, '0');
          final job = _ImageJob(
            chapterFolder: chapterFolder,
            photo: entry.photo,
            imageName: imageName,
            pathStem: p.join(chapterDir.path, pageStem),
          );
          jobs.add(job);
          list.add(job);
        }
      }

      if (jobs.isNotEmpty) {
        final imageConcurrency = settings.imageThreads.clamp(
          JmDirectApi.minMobileThreads,
          JmDirectApi.maxMobileThreads,
        );
        var nextJobIndex = 0;
        var completedCount = 0;
        DateTime? lastProgressSync;

        Object? firstFailure;
        StackTrace? failureTrace;

        Future<void> consume() async {
          while (true) {
            _checkCancelled(taskId);
            if (nextJobIndex >= jobs.length) {
              return;
            }
            final job = jobs[nextJobIndex++];
            await _processImage(taskId, root, job, effectiveImageFormat);

            completedCount++;
            final now = DateTime.now();
            final shouldSync = completedCount == 1 ||
                completedCount == jobs.length ||
                lastProgressSync == null ||
                now.difference(lastProgressSync!) >=
                    const Duration(milliseconds: 500);
            if (shouldSync) {
              lastProgressSync = now;
            }
            final updated = await _updateTask(
              taskId,
              (t) => _copyTask(t, downloaded: completedCount),
              persist: shouldSync,
            );
            if (shouldSync && updated != null) {
              await _reportProgress(updated);
            }
          }
        }

        Future<void> worker() async {
          try {
            await consume();
          } catch (error, trace) {
            if (firstFailure == null) {
              firstFailure = error;
              failureTrace = trace;
              // Abort other in-flight requests, but preserve the real failure.
              cancelToken.cancel();
            }
          }
        }

        final workerCount =
            imageConcurrency < jobs.length ? imageConcurrency : jobs.length;
        await Future.wait(
          List<Future<void>>.generate(workerCount, (_) => worker()),
        );
        if (firstFailure != null) {
          Error.throwWithStackTrace(firstFailure!, failureTrace!);
        }
      }

      _checkCancelled(taskId);
      // Only replace the previous reading order after every page succeeded.
      for (final entry in manifests.entries) {
        _checkCancelled(taskId);
        await entry.value.publish(
          root,
          effectiveImageFormat,
          [for (final job in chapterGroups[entry.key]!) p.basename(job.targetFile.path)],
          albumId: albumId,
          photoId: chapterIdFromEntry(entry.key),
        );
      }
      if (task.outputFormat == 'zip' || task.outputFormat == 'pdf') {
        await albumDir.create(recursive: true);
        final packagingPhase =
            task.outputFormat == 'pdf' ? 'packaging_pdf' : 'packaging_zip';
        final totalToPackage = jobs.length;
        final packingTask = await _updateTask(
          taskId,
          (t) => _copyTask(
            t,
            status: 'packaging',
            downloaded: 0,
            total: totalToPackage,
          ),
        );
        if (packingTask != null) {
          await _reportProgress(packingTask, phase: packagingPhase);
        }

        DateTime? lastPackSync;
        var packagingAborted = false;
        var packProgressChain = Future<void>.value();

        void handlePackProgress(int packed, int total) {
          if (_disposed || _cancelRequested.contains(taskId)) return;
          final now = DateTime.now();
          final shouldSync = packed == 1 ||
              packed >= total ||
              lastPackSync == null ||
              now.difference(lastPackSync!) >=
                  const Duration(milliseconds: 500);
          if (shouldSync) {
            lastPackSync = now;
          }
          // 先同步更新内存快照，确保 UI 1 秒轮询始终拿到最新页数。
          final idx = _tasks.indexWhere((t) => t.taskId == taskId);
          if (idx >= 0) {
            _tasks[idx] = _copyTask(
              _tasks[idx],
              downloaded: packed,
              total: total,
            );
          }
          if (!shouldSync) {
            return;
          }
          packProgressChain = packProgressChain.then((_) async {
            if (packagingAborted || _disposed || _cancelRequested.contains(taskId)) {
              return;
            }
            final updated = await _updateTask(
              taskId,
              (t) => _copyTask(t, downloaded: packed, total: total),
            );
            if (updated != null &&
                !packagingAborted &&
                !_disposed &&
                !_cancelRequested.contains(taskId)) {
              await _reportProgress(updated, phase: packagingPhase);
            }
          });
        }

        try {
          if (task.merge) {
            if (task.outputFormat == 'zip') {
              await JmPackager.packageZip(
                entries: [
                  for (final j in jobs)
                    (archivePath: j.archivePath, file: j.targetFile),
                ],
                outputFile: await root.outputFile(
                  p.join(albumDir.path, mergedName),
                ),
                onProgress: handlePackProgress,
                cancelToken: cancelToken,
              );
            } else {
              await JmPackager.packagePdf(
                imageFiles: [for (final j in jobs) j.targetFile],
                outputFile: await root.outputFile(
                  p.join(albumDir.path, mergedName),
                ),
                onProgress: handlePackProgress,
                cancelToken: cancelToken,
              );
            }
          } else {
            var packagedBeforeChapter = 0;
            for (final entry in chapterGroups.entries) {
              _checkCancelled(taskId);
              final chapterFolder = entry.key;
              final chapterJobs = entry.value;
              if (chapterJobs.isEmpty) {
                continue;
              }
              final chapterOffset = packagedBeforeChapter;
              void chapterProgress(int chapterPacked, int _) {
                handlePackProgress(
                  chapterOffset + chapterPacked,
                  totalToPackage,
                );
              }

              if (task.outputFormat == 'zip') {
                await JmPackager.packageZip(
                  entries: [
                    for (final j in chapterJobs)
                      (
                        archivePath: j.targetFile.uri.pathSegments.last,
                        file: j.targetFile,
                      ),
                  ],
                  outputFile: await root.outputFile(
                    '${albumDir.path}${Platform.pathSeparator}$chapterFolder.zip',
                  ),
                  onProgress: chapterProgress,
                  cancelToken: cancelToken,
                );
              } else {
                await JmPackager.packagePdf(
                  imageFiles: [for (final j in chapterJobs) j.targetFile],
                  outputFile: await root.outputFile(
                    '${albumDir.path}${Platform.pathSeparator}$chapterFolder.pdf',
                  ),
                  onProgress: chapterProgress,
                  cancelToken: cancelToken,
                );
              }
              packagedBeforeChapter += chapterJobs.length;
            }
          }
        } on JmPackageCancelledException {
          packagingAborted = true;
          throw const _TaskStoppedException();
        } catch (_) {
          packagingAborted = true;
          rethrow;
        } finally {
          await packProgressChain;
        }

        _checkCancelled(taskId);
        if (await workRoot.exists()) {
          await root.check(workRoot.path);
          await workRoot.delete(recursive: true);
        }
      }

      _checkCancelled(taskId);
      final outputEntries = task.outputFormat == 'images'
          ? chapterGroups.keys.toList()
          : task.merge
              ? [mergedName]
              : [for (final name in chapterGroups.keys) '$name.${task.outputFormat}'];
      final finished = await _updateTask(
        taskId,
        (t) => _copyTask(
          t,
          status: 'completed',
          outputEntries: List.unmodifiable(outputEntries),
          resolvedPhotoIds: List.unmodifiable(targetEpisodes.map((e) => e.photoId)),
          downloaded: totalImages,
          total: totalImages,
          finishedAt: _nowSeconds(),
        ),
      );
      if (!_disposed && finished != null) {
        await _foregroundBridge.onTaskFinished(finished);
        final index = onDownloadCompleted;
        if (index != null) {
          // The library serializes updates with full scans. Release the download
          // slot immediately, even if a large refresh is still running.
          unawaited(Future.sync(() => index(finished)).catchError((Object _) {}));
        }
      }
    } on _TaskStoppedException {
      // The cancel command owns persistence. Suspended tasks stay runnable.
      return;
    } catch (error) {
      if (_disposed || _cancelRequested.contains(taskId)) return;
      final failed = await _updateTask(
        taskId,
        (t) => _copyTask(
          t,
          status: 'failed',
          error: describeError(error),
          finishedAt: _nowSeconds(),
        ),
      );
      if (!_disposed && failed != null) {
        await _foregroundBridge.onTaskFinished(failed);
      }
    } finally {
      _runningAlbums.remove(albumId);
      _runningIds.remove(taskId);
      _cancelRequested.remove(taskId);
      _cancelTokens.remove(taskId);
      try {
        await _pumpQueue();
        await _notifyIdleIfNeeded();
      } finally {
        _runningFutures.remove(taskId);
      }
    }
  }

  void _checkCancelled(String taskId) {
    if (_disposed || _cancelRequested.contains(taskId) ||
        _cancelTokens[taskId]?.isCancelled == true) {
      throw const _TaskStoppedException();
    }
  }

  Future<DownloadTask?> _updateTask(
    String taskId,
    DownloadTask Function(DownloadTask current) transform, {
    bool persist = true,
  }) async {
    final idx = _tasks.indexWhere((t) => t.taskId == taskId);
    if (_disposed || idx < 0 ||
        _tasks[idx].isTerminal || _cancelRequested.contains(taskId)) {
      return null;
    }
    final previous = _tasks[idx];
    final next = transform(previous);
    _tasks[idx] = next;
    if (persist) {
      try {
        await _taskStore.upsert(next);
      } catch (_) {
        final current = _tasks.indexWhere((t) => t.taskId == taskId);
        if (current >= 0 && identical(_tasks[current], next)) {
          _tasks[current] = previous;
        }
        rethrow;
      }
    }
    return next;
  }

  Future<void> _reportProgress(
    DownloadTask current, {
    String phase = 'downloading',
  }) async {
    if (_disposed || _cancelRequested.contains(current.taskId)) return;
    await _foregroundBridge.onProgress(
      activeCount: _tasks.where((t) => !t.isTerminal && t.status != 'cancel_pending').length,
      downloaded: current.downloaded,
      total: current.total,
      currentTitle:
          current.title.isEmpty ? 'JM${current.albumId}' : current.title,
      phase: phase,
    );
  }

  Future<void> _notifyIdleIfNeeded() async {
    if (!_disposed && _tasks.every((t) => t.isTerminal || t.status == 'cancel_pending')) {
      await _foregroundBridge.onIdle();
    }
  }

  static List<AlbumEpisode> _resolveEpisodes(
    AlbumDetail album,
    List<String> requestedIds,
  ) {
    final catalog = album.episodes.isEmpty
        ? [AlbumEpisode(photoId: album.albumId, sortOrder: 1, title: album.title)]
        : album.episodes;
    final selected = requestedIds.map((id) => id.trim()).toSet();
    final seen = <String>{};
    final ordered = <({AlbumEpisode episode, int index})>[];
    for (final (index, episode) in catalog.indexed) {
      final id = episode.photoId.trim();
      if (!RegExp(r'^\d{1,20}$').hasMatch(id)) {
        throw const JmDirectException('相册目录包含无效章节 ID');
      }
      if (!seen.add(id) || (selected.isNotEmpty && !selected.contains(id))) {
        continue;
      }
      ordered.add((
        episode: AlbumEpisode(
          photoId: id,
          title: episode.title,
          sortOrder: episode.sortOrder > 0 ? episode.sortOrder : index + 1,
        ),
        index: index,
      ));
    }
    final missing = selected.difference(seen);
    if (missing.isNotEmpty) {
      throw JmDirectException('章节 ${missing.join(', ')} 不在本相册目录中',
          code: 'unknown_chapter', retryable: false);
    }
    ordered.sort((a, b) {
      final comparison = a.episode.sortOrder.compareTo(b.episode.sortOrder);
      return comparison != 0 ? comparison : a.index.compareTo(b.index);
    });
    return [for (final entry in ordered) entry.episode];
  }

  Future<void> _processImage(
    String taskId,
    JmDownloadRoot root,
    _ImageJob job,
    String format,
  ) async {
    // Limit simultaneous full-size buffers across all albums, including checkpoints.
    if (_activeImages >= maxMobileImageThreads) {
      final waiter = Completer<void>();
      final owner = _cancelTokens[taskId]!;
      void cancelWait() {
        if (_imageWaiters.remove(waiter)) {
          waiter.completeError(const _TaskStoppedException());
        }
      }
      _imageWaiters.addLast(waiter);
      owner.addListener(cancelWait);
      try {
        await waiter.future;
      } finally {
        owner.removeListener(cancelWait);
      }
    } else {
      _activeImages++;
    }
    try {
      _checkCancelled(taskId);
      final extensions = format == 'webp'
          ? const ['webp', 'jpg', 'png', 'gif']
          : [format == 'jpg' ? 'jpg' : 'png', 'gif'];
      for (final ext in extensions) {
        final file = File('${job.pathStem}.$ext');
        await root.check(file.path);
        if (!await file.exists()) continue;
        try {
          final bytes = await JmImageLimits.read(
            file.openRead(),
            declaredLength: await file.length(),
            limit: JmImageLimits.storedBytes,
          );
          final verified = await JmImageDecoder.decodePage(
            bytes,
            scrambleId: 0,
            aid: 0,
            filename: '',
            checkpoint: true,
          );
          if (verified.extension == ext) {
            job.targetFile = file;
            return;
          }
          if (format == 'webp') {
            final corrected = await root.outputFile(
              '${job.pathStem}.${verified.extension}',
            );
            if (!await corrected.exists()) {
              job.targetFile = await file.rename(corrected.path);
              return;
            }
          }
        } on FormatException {
          // An incomplete checkpoint is downloaded again.
        }
      }
      Future<({List<int> bytes, String extension})> fetch() => _request(taskId,
          (token) => _client.downloadPage(job.photo, job.imageName,
              outputFormat: format, cancelToken: token));
      late final ({List<int> bytes, String extension}) page;
      try {
        page = await fetch();
      } on JmDirectException catch (error) {
        if (!error.retryable || error.code != 'image_download_failed') rethrow;
        _checkCancelled(taskId);
        final retry = Completer<void>();
        final timer = Timer(const Duration(milliseconds: 350), retry.complete);
        final owner = _cancelTokens[taskId]!;
        void wake() {
          if (!retry.isCompleted) retry.complete();
        }
        owner.addListener(wake);
        try {
          await retry.future;
        } finally {
          timer.cancel();
          owner.removeListener(wake);
        }
        page = await fetch();
      }
      _checkCancelled(taskId);
      final target = await root.outputFile('${job.pathStem}.${page.extension}');
      await target.parent.create(recursive: true);
      final part = File('${target.path}.part');
      try {
        await part.writeAsBytes(page.bytes, flush: true);
        await root.outputFile(target.path);
        _checkCancelled(taskId);
        job.targetFile = await part.rename(target.path);
      } catch (_) {
        try {
          await part.delete();
        } on FileSystemException {
          // Keep the original write or cancellation error.
        }
        rethrow;
      }
    } finally {
      if (_imageWaiters.isEmpty) {
        _activeImages--;
      } else {
        _imageWaiters.removeFirst().complete();
      }
    }
  }

  static String _normalizeOutput(String raw) {
    final lower = raw.trim().toLowerCase();
    return switch (lower) {
      'pdf' || 'zip' => lower,
      _ => 'images',
    };
  }

  static String _normalizeId(String input) {
    return RegExp(r'\d+')
        .allMatches(input)
        .map((m) => m.group(0) ?? '')
        .join();
  }

  static double _nowSeconds() =>
      DateTime.now().millisecondsSinceEpoch / 1000.0;

  static DownloadTask _copyTask(
    DownloadTask t, {
    String? status,
    int? downloaded,
    int? total,
    String? error,
    String? title,
    String? coverUrl,
    String? outputDir,
    String? downloadRoot,
    String? imageFormat,
    List<String>? outputEntries,
    List<String>? resolvedPhotoIds,
    double? startedAt,
    Object? finishedAt = _omit,
  }) {
    return DownloadTask(
      taskId: t.taskId,
      albumId: t.albumId,
      photoIds: t.photoIds,
      status: status ?? t.status,
      downloaded: downloaded ?? t.downloaded,
      total: total ?? t.total,
      error: error ?? t.error,
      title: title ?? t.title,
      coverUrl: coverUrl ?? t.coverUrl,
      outputDir: outputDir ?? t.outputDir,
      outputFormat: t.outputFormat,
      downloadRoot: downloadRoot ?? t.downloadRoot,
      imageFormat: imageFormat ?? t.imageFormat,
      outputEntries: outputEntries ?? t.outputEntries,
      resolvedPhotoIds: resolvedPhotoIds ?? t.resolvedPhotoIds,
      merge: t.merge,
      startedAt: startedAt ?? t.startedAt,
      finishedAt: identical(finishedAt, _omit)
          ? t.finishedAt
          : finishedAt as double?,
    );
  }

  static const Object _omit = Object();

  Future<void> shutdown() async {
    final wasActive = _runningIds.isNotEmpty;
    dispose();
    try {
      await waitForIdle();
    } finally {
      if (wasActive) await _foregroundBridge.onIdle();
    }
  }

  void dispose() {
    _disposed = true;
    for (final id in _runningIds) {
      _cancelTokens[id]?.cancel();
    }
    _pendingQueue.clear();
  }
}
