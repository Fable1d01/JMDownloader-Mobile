import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/widgets/download_status.dart';
import '../../features/album_detail/models.dart';
import '../../features/download/download_controller.dart';
import '../../infrastructure/jm_direct/local_file_opener.dart';
import 'mobile_comic_reader_page.dart';
import 'mobile_preferences.dart';
import 'mobile_theme.dart';
import 'reading_progress_store.dart';
import 'widgets/jm_network_image.dart';
import 'widgets/mobile_confirm_dialog.dart';
import 'widgets/mobile_status_view.dart';

/// 已取消的任务可手动恢复，但不参与批量重试。
class MobileDownloadsPage extends StatelessWidget {
  const MobileDownloadsPage({
    super.key,
    required this.controller,
    this.tabBarKey,
    this.fileOpener = const LocalFileOpener(),
    this.readingProgressController,
    this.preferencesController,
  });

  final Key? tabBarKey;
  final DownloadController controller;
  final LocalFileOpener fileOpener;
  final ReadingProgressController? readingProgressController;
  final MobilePreferencesController? preferencesController;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('下载'),
          actions: [
            ListenableBuilder(
              listenable: controller,
              builder: (context, _) {
                if (controller.historyTasks.isEmpty) {
                  return const SizedBox.shrink();
                }
                return IconButton(
                  tooltip: '清空历史',
                  onPressed: () => _confirmClear(context),
                  icon: const Icon(Icons.delete_sweep_outlined),
                );
              },
            ),
          ],
          bottom: TabBar(
            key: tabBarKey,
            labelPadding: const EdgeInsets.symmetric(horizontal: 4),
            tabs: [
              ListenableBuilder(
                listenable: controller,
                builder: (context, _) =>
                    Tab(text: '进行中 (${controller.activeTasks.length})'),
              ),
              ListenableBuilder(
                listenable: controller,
                builder: (context, _) =>
                    Tab(text: '已完成 (${controller.completedTasks.length})'),
              ),
              ListenableBuilder(
                listenable: controller,
                builder: (context, _) =>
                    Tab(text: '异常 (${controller.stoppedTasks.length})'),
              ),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _ActiveList(controller: controller),
            for (final stopped in [false, true])
              _HistoryList(
                stopped: stopped,
                controller: controller,
                fileOpener: fileOpener,
                readingProgressController: readingProgressController,
                preferencesController: preferencesController,
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmClear(BuildContext context) async {
    final confirmed = await showMobileConfirmDialog(
      context,
      title: '清空历史',
      content: '将删除全部已完成、已取消和失败的记录，已下载文件不受影响。',
      confirmLabel: '清空',
      destructive: true,
    );
    if (confirmed) {
      await controller.clearHistory();
    }
  }
}

class _ActiveList extends StatefulWidget {
  const _ActiveList({required this.controller});

  final DownloadController controller;

  @override
  State<_ActiveList> createState() => _ActiveListState();
}

class _ActiveListState extends State<_ActiveList> {
  late List<String> _activeIds = _extractIds();

  List<String> _extractIds() => widget.controller.activeTasks
      .map((t) => t.taskId)
      .toList(growable: false);

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant _ActiveList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onChanged);
      widget.controller.addListener(_onChanged);
      _activeIds = _extractIds();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    final nextIds = _extractIds();
    if (!listEquals(_activeIds, nextIds) && mounted) {
      setState(() => _activeIds = nextIds);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_activeIds.isEmpty) {
      return const MobileStatusView(
        icon: Icons.inbox_outlined,
        message: '暂无进行中的任务',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: _activeIds.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) => _ActiveTaskCard(
        key: ValueKey(_activeIds[index]),
        taskId: _activeIds[index],
        controller: widget.controller,
      ),
    );
  }
}

class _ActiveTaskCard extends StatefulWidget {
  const _ActiveTaskCard({
    super.key,
    required this.taskId,
    required this.controller,
  });

  final String taskId;
  final DownloadController controller;

  @override
  State<_ActiveTaskCard> createState() => _ActiveTaskCardState();
}

class _ActiveTaskCardState extends State<_ActiveTaskCard> {
  DownloadTask? _task;

  DownloadTask? _findTask() {
    for (final t in widget.controller.activeTasks) {
      if (t.taskId == widget.taskId) {
        return t;
      }
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _task = _findTask();
    widget.controller.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant _ActiveTaskCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.taskId != widget.taskId) {
      oldWidget.controller.removeListener(_onChanged);
      widget.controller.addListener(_onChanged);
      _task = _findTask();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    final next = _findTask();
    if (next != _task && mounted) {
      setState(() => _task = next);
    }
  }

  @override
  Widget build(BuildContext context) {
    final task = _task;
    if (task == null) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final statusView = DownloadStatusView.of(task);
    final progress = task.progress;
    final percentText = progress != null
        ? '${(progress * 100).round()}%'
        : '准备中';
    final pageCountText = task.total > 0
        ? '${task.downloaded}/${task.total} 页 · $percentText'
        : '';
    final stateLabel = switch (task.status) {
      'running' when task.total > 0 => '下载中',
      'packaging' => '打包中',
      _ => statusView.label,
    };
    final mergeSuffix = task.merge && task.outputFormat != 'images'
        ? ' (合并)'
        : '';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 48,
              height: 64,
              child: JmNetworkImage(
                url: task.coverUrl,
                borderRadius: MobileStyle.cover,
                placeholderIcon: statusView.icon,
                semanticLabel: DownloadStatusView.taskDisplayTitle(task),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    DownloadStatusView.taskDisplayTitle(task),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  Semantics(
                    label: '下载进度',
                    value: percentText,
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 6,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 10,
                    runSpacing: 3,
                    children: [
                      Text(
                        '$stateLabel · ${statusView.formatLabel}$mergeSuffix',
                        style: theme.textTheme.bodySmall,
                      ),
                      if (pageCountText.isNotEmpty)
                        Text(
                          pageCountText,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                  if (task.error.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      task.error,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: task.status == 'cancel_pending' ? '重新保存取消状态' : '取消',
              onPressed: () => _runAction(
                context,
                widget.controller,
                () => widget.controller.cancel(task.taskId),
                '取消失败',
              ),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryList extends StatefulWidget {
  final bool stopped;
  const _HistoryList({
    required this.stopped,
    required this.controller,
    required this.fileOpener,
    this.readingProgressController,
    this.preferencesController,
  });

  final DownloadController controller;
  final LocalFileOpener fileOpener;
  final ReadingProgressController? readingProgressController;
  final MobilePreferencesController? preferencesController;

  @override
  State<_HistoryList> createState() => _HistoryListState();
}

class _HistoryListState extends State<_HistoryList>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  bool _retrying = false;

  Future<void> _retry(List<DownloadTask> tasks) async {
    if (_retrying || tasks.isEmpty) return;
    final controller = widget.controller;
    setState(() => _retrying = true);
    var queued = 0;
    var error = '';
    for (final task in tasks) {
      if (!mounted) return;
      if (await controller.retry(task.taskId)) {
        queued++;
      } else {
        error = controller.lastError;
      }
    }
    if (!mounted) return;
    setState(() => _retrying = false);
    final failed = tasks.length - queued;
    final message = failed == 0
        ? '已提交重试 $queued 项'
        : '已提交 $queued 项，$failed 项重试失败：$error';
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  final Set<String> _pendingDeleteIds = <String>{};
  final Map<String, Timer> _deleteTimers = <String, Timer>{};

  @override
  void dispose() {
    for (final entry in _deleteTimers.entries) {
      entry.value.cancel();
      unawaited(widget.controller.deleteTask(entry.key).then<void>((_) {}));
    }
    _deleteTimers.clear();
    _pendingDeleteIds.clear();
    super.dispose();
  }

  void _scheduleDelete(DownloadTask task) {
    final taskId = task.taskId;
    if (_pendingDeleteIds.contains(taskId)) return;
    setState(() => _pendingDeleteIds.add(taskId));

    _deleteTimers[taskId] = Timer(const Duration(seconds: 4), () async {
      _deleteTimers.remove(taskId);
      final error = await widget.controller.deleteTask(taskId);
      if (!mounted) return;
      setState(() => _pendingDeleteIds.remove(taskId));
      if (error.isNotEmpty) {
        final messenger = ScaffoldMessenger.of(context);
        messenger.removeCurrentSnackBar();
        messenger.showSnackBar(SnackBar(content: Text('删除记录失败：$error')));
      }
    });

    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 4),
        content: const Text('已删除记录'),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            final timer = _deleteTimers.remove(taskId);
            if (timer == null) return;
            timer.cancel();
            if (mounted) {
              setState(() => _pendingDeleteIds.remove(taskId));
            } else {
              _pendingDeleteIds.remove(taskId);
            }
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final listenable = widget.readingProgressController == null
        ? widget.controller
        : Listenable.merge([
            widget.controller,
            widget.readingProgressController!,
          ]);

    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) {
        final tasks =
            (widget.stopped
                    ? widget.controller.stoppedTasks
                    : widget.controller.completedTasks)
                .where((t) => !_pendingDeleteIds.contains(t.taskId))
                .toList(growable: false);
        if (tasks.isEmpty) {
          return MobileStatusView(
            icon: Icons.history_outlined,
            message: widget.stopped ? '暂无异常任务' : '暂无已完成的任务',
          );
        }
        final scheme = Theme.of(context).colorScheme;
        final textTheme = Theme.of(context).textTheme;

        final failures = tasks.where((t) => t.status == 'failed').toList();
        final showBatch = failures.length > 1;
        return ListView.separated(
          key: PageStorageKey(widget.stopped ? 'stopped' : 'completed'),
          padding: const EdgeInsets.all(16),
          itemCount: tasks.length + (showBatch ? 1 : 0),
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            if (showBatch && index == 0) {
              return Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonalIcon(
                  onPressed: _retrying ? null : () => _retry(failures),
                  icon: const Icon(Icons.refresh),
                  label: Text('重试全部失败任务 (${failures.length})'),
                ),
              );
            }
            final task = tasks[showBatch ? index - 1 : index];
            final statusView = DownloadStatusView.of(task);
            final canOpen =
                task.status == 'completed' && task.outputDir.isNotEmpty;
            final hasDir = task.outputDir.isNotEmpty;
            final progress = widget.readingProgressController?.progressForAlbum(
              task.albumId,
            );

            return Dismissible(
              key: ValueKey(task.taskId),
              direction: _retrying
                  ? DismissDirection.none
                  : DismissDirection.endToStart,
              background: Container(
                alignment: Alignment.centerRight,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: MobileStyle.panel,
                ),
                child: Icon(
                  Icons.delete_outline,
                  color: scheme.onErrorContainer,
                ),
              ),
              onDismissed: (_) => _scheduleDelete(task),
              child: Card(
                color: task.status == 'failed'
                    ? Color.alphaBlend(
                        scheme.error.withValues(alpha: .055),
                        scheme.surfaceContainerLow,
                      )
                    : null,
                child: InkWell(
                  onTap: canOpen
                      ? () => _openCompletedTask(context, task)
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 48,
                          height: 64,
                          child: JmNetworkImage(
                            url: task.coverUrl,
                            borderRadius: MobileStyle.cover,
                            placeholderIcon: statusView.icon,
                            semanticLabel: DownloadStatusView.taskDisplayTitle(
                              task,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                DownloadStatusView.taskDisplayTitle(task),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.titleSmall,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${statusView.label} · ${statusView.formatLabel}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.bodySmall?.copyWith(
                                  fontWeight: task.status == 'failed'
                                      ? FontWeight.w600
                                      : null,
                                  color: task.status == 'failed'
                                      ? scheme.error
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                              if (canOpen &&
                                  progress != null &&
                                  progress.appliesTo(task) &&
                                  task.outputFormat == 'images') ...[
                                const SizedBox(height: 2),
                                Text(
                                  '读到 ${progress.summaryLabel}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.bodySmall?.copyWith(
                                    color: scheme.primary,
                                  ),
                                ),
                              ],
                              if (task.error.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  task.error,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.bodySmall?.copyWith(
                                    color: scheme.error,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (widget.stopped)
                          TextButton(
                            style: TextButton.styleFrom(
                              backgroundColor: scheme.primaryContainer,
                              foregroundColor: scheme.onPrimaryContainer,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              minimumSize: const Size(48, 36),
                            ),
                            onPressed: _retrying ? null : () => _retry([task]),
                            child: Text(task.status == 'failed' ? '重试' : '恢复'),
                          ),
                        PopupMenuButton<String>(
                          enabled: !_retrying,
                          tooltip: '更多操作',
                          onSelected: (action) {
                            switch (action) {
                              case 'folder':
                                _openFolder(context, task.outputDir);
                              case 'redownload':
                                _runAction(
                                  context,
                                  widget.controller,
                                  () => widget.controller.redownload(task),
                                  '重新下载失败',
                                  successText: '已重新加入下载',
                                );
                              case 'delete':
                                _scheduleDelete(task);
                            }
                          },
                          itemBuilder: (_) => [
                            if (hasDir)
                              const PopupMenuItem(
                                value: 'folder',
                                child: ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.folder_open_outlined),
                                  title: Text('在文件管理器中打开'),
                                ),
                              ),
                            if (!widget.stopped)
                              const PopupMenuItem(
                                value: 'redownload',
                                child: ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.refresh),
                                  title: Text('重新下载'),
                                ),
                              ),
                            const PopupMenuItem(
                              value: 'delete',
                              child: ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(Icons.delete_outline),
                                title: Text('删除记录'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _openFolder(BuildContext context, String outputDir) async {
    final messenger = ScaffoldMessenger.of(context);
    if (!Directory(outputDir).existsSync()) {
      messenger.showSnackBar(const SnackBar(content: Text('下载目录不存在')));
      return;
    }
    final ok = await widget.fileOpener.openDirectory(outputDir);
    if (!ok && context.mounted) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('无法直接打开目录：$outputDir'),
          action: SnackBarAction(
            label: '复制路径',
            onPressed: () => Clipboard.setData(ClipboardData(text: outputDir)),
          ),
        ),
      );
    }
  }

  Future<void> _openCompletedTask(
    BuildContext context,
    DownloadTask task,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final scan = await LocalAlbumFiles.scan(
      task.outputDir,
      entries: task.outputEntries,
      imageFormat: task.imageFormat,
    );
    if (!context.mounted) {
      return;
    }

    Future<void> openReader() async {
      final saved = widget.readingProgressController?.progressForAlbum(
        task.albumId,
      );
      final sameBatch = saved?.appliesTo(task) ?? false;
      var index = sameBatch ? saved!.findChapter(scan.chapters) : -1;
      final resume = index >= 0;
      if (index < 0 && sameBatch) {
        final choice = await chooseLocalChapter(context, scan.chapters);
        if (!context.mounted || choice == null) return;
        index = choice;
      }
      if (index < 0) index = saved?.lastReadIn(scan.chapters) ?? 0;
      final page = resume
          ? saved!.pageIndex
          : saved?.pageFor(scan.chapters[index].photoId) ?? 0;
      await navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => MobileComicReaderPage(
            title: task.title.isEmpty ? 'JM${task.albumId}' : task.title,
            chapters: scan.chapters,
            outputDir: task.outputDir,
            albumId: task.albumId,
            coverUrl: task.coverUrl,
            outputEntries: task.outputEntries,
            imageFormat: task.imageFormat,
            fileOpener: widget.fileOpener,
            initialChapterIndex: index,
            initialPageIndex: page,
            preferencesController: widget.preferencesController,
            progressController: widget.readingProgressController,
          ),
        ),
      );
    }

    if (task.outputFormat == 'images' ||
        (scan.packageFiles.isEmpty && scan.chapters.isNotEmpty)) {
      if (scan.chapters.isEmpty) {
        messenger.showSnackBar(const SnackBar(content: Text('本地文件不存在或已被删除')));
        return;
      }
      await openReader();
      return;
    }

    final expectedExt = task.outputFormat == 'pdf' ? '.pdf' : '.zip';
    final matched = scan.packageFiles
        .where((f) => f.path.toLowerCase().endsWith(expectedExt))
        .toList(growable: false);
    final files = matched.isNotEmpty ? matched : scan.packageFiles;

    if (files.isEmpty) {
      if (scan.chapters.isNotEmpty) {
        await openReader();
        return;
      }
      messenger.showSnackBar(const SnackBar(content: Text('本地文件不存在或已被删除')));
      return;
    }

    if (files.length == 1) {
      await _launchExternalFile(context, files.single, task.outputDir);
      return;
    }

    final selected = await showModalBottomSheet<File>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: files.length,
          itemBuilder: (context, index) {
            final file = files[index];
            final name = file.uri.pathSegments.last;
            return ListTile(
              leading: Icon(
                name.toLowerCase().endsWith('.pdf')
                    ? Icons.picture_as_pdf_outlined
                    : Icons.folder_zip_outlined,
              ),
              title: Text(name),
              onTap: () => Navigator.of(sheetContext).pop(file),
            );
          },
        ),
      ),
    );
    if (selected != null && context.mounted) {
      await _launchExternalFile(context, selected, task.outputDir);
    }
  }

  Future<void> _launchExternalFile(
    BuildContext context,
    File file,
    String outputDir,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final lower = file.path.toLowerCase();
    final mime = lower.endsWith('.pdf')
        ? 'application/pdf'
        : lower.endsWith('.zip')
        ? 'application/zip'
        : null;
    final ok = await widget.fileOpener.openFile(file.path, mimeType: mime);
    if (!ok && context.mounted) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('无法打开文件：${file.uri.pathSegments.last}'),
          action: SnackBarAction(
            label: '复制路径',
            onPressed: () => Clipboard.setData(ClipboardData(text: outputDir)),
          ),
        ),
      );
    }
  }
}

Future<void> _runAction(
  BuildContext context,
  DownloadController controller,
  Future<void> Function() action,
  String failurePrefix, {
  String? successText,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  await action();
  final error = controller.lastError;
  if (error.isNotEmpty) {
    messenger.showSnackBar(SnackBar(content: Text('$failurePrefix：$error')));
  } else if (successText != null) {
    messenger.showSnackBar(SnackBar(content: Text(successText)));
  }
}
