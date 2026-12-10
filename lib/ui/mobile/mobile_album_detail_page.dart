import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/widgets/download_status.dart';
import '../../features/album_detail/album_detail_controller.dart';
import '../../features/album_detail/models.dart';
import '../../features/download/download_controller.dart';
import '../../features/search/search_controller.dart';
import '../../features/settings/settings_controller.dart';
import '../../infrastructure/jm_direct/local_file_opener.dart';
import 'mobile_comic_reader_page.dart';
import 'mobile_preferences.dart';
import 'reading_progress_store.dart';
import 'widgets/jm_network_image.dart';
import 'widgets/mobile_status_view.dart';

/// 移动端 Material 3 本子详情页：
/// SliverAppBar 折叠头 + Hero 封面 + 元信息/作者/标签 + 章节下载状态 + 单章弹窗 & 长按多选 + 滚动收起 FAB。
class MobileAlbumDetailPage extends StatefulWidget {
  const MobileAlbumDetailPage({
    super.key,
    required this.controller,
    required this.downloadController,
    this.settingsController,
    this.initialOutputFormat = 'images',
    this.initialMerge = false,
    this.onSearch,
    this.onOpenDownloads,
    this.ownsController = false,
    this.heroTag,
    this.readingProgressController,
    this.preferencesController,
    this.fileOpener = const LocalFileOpener(),
  });

  final AlbumDetailController controller;
  final DownloadController downloadController;
  final SettingsController? settingsController;
  final String initialOutputFormat;
  final bool initialMerge;
  final void Function(String query, SearchType type)? onSearch;
  final VoidCallback? onOpenDownloads;
  final bool ownsController;
  final Object? heroTag;
  final ReadingProgressController? readingProgressController;
  final MobilePreferencesController? preferencesController;
  final LocalFileOpener fileOpener;

  @override
  State<MobileAlbumDetailPage> createState() => _MobileAlbumDetailPageState();
}

class _MobileAlbumDetailPageState extends State<MobileAlbumDetailPage> {
  final ScrollController _scrollController = ScrollController();
  final Set<String> _selected = <String>{};
  String _selectionAlbumId = '';
  bool _selectionMode = false;
  bool _tagsExpanded = false;
  bool _descExpanded = false;
  bool _fabExtended = true;

  static const int _collapsedTagLimit = 10;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    widget.controller.removeListener(_onControllerChanged);
    if (widget.ownsController) {
      widget.controller.dispose();
    }
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final nextExtended = _scrollController.offset <= 160;
    if (nextExtended != _fabExtended && mounted) {
      setState(() => _fabExtended = nextExtended);
    }
  }

  void _onControllerChanged() {
    final loadedId = widget.controller.album?.albumId ?? '';
    if (loadedId != _selectionAlbumId) {
      _selectionAlbumId = loadedId;
      _selected.clear();
      _selectionMode = false;
      _tagsExpanded = false;
      _descExpanded = false;
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _exitSelectionMode() {
    setState(() {
      _selectionMode = false;
      _selected.clear();
    });
  }

  void _enterSelectionWith(String photoId) {
    setState(() {
      _selectionMode = true;
      _selected.add(photoId);
    });
  }

  void _togglePhoto(String photoId) {
    setState(() {
      if (!_selected.remove(photoId)) {
        _selected.add(photoId);
      }
    });
  }

  void _selectAll(AlbumDetail album) {
    setState(() {
      _selectionMode = true;
      _selected
        ..clear()
        ..addAll(album.episodes.map((e) => e.photoId));
    });
  }

  void _invertSelection(AlbumDetail album) {
    setState(() {
      _selectionMode = true;
      for (final ep in album.episodes) {
        if (!_selected.remove(ep.photoId)) {
          _selected.add(ep.photoId);
        }
      }
    });
  }

  _EpisodeDownloadState _episodeState(String albumId, String photoId) {
    DownloadTask? completedTask;
    DownloadTask? activeTask;
    for (final task in widget.downloadController.tasks) {
      if (task.albumId != albumId) {
        continue;
      }
      final matches =
          task.photoIds.isEmpty || task.photoIds.contains(photoId);
      if (!matches) {
        continue;
      }
      if (!task.isTerminal && activeTask == null) {
        activeTask = task;
      } else if (task.status == 'completed' &&
          task.outputDir.isNotEmpty &&
          completedTask == null) {
        completedTask = task;
      }
    }
    return _EpisodeDownloadState(
      activeTask: activeTask,
      completedTask: completedTask,
    );
  }

  Future<void> _openDownloadSheet(
    AlbumDetail album, {
    List<String>? overridePhotoIds,
  }) async {
    final photoIds = overridePhotoIds ??
        (_selectionMode && _selected.isNotEmpty
            ? _selected.toList()
            : const <String>[]);
    final messenger = ScaffoldMessenger.of(context);

    final options = await showModalBottomSheet<_DownloadOptions>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _DownloadOptionsSheet(
        initialFormat: widget.initialOutputFormat,
        initialMerge: widget.initialMerge,
        allowSaveDefault: widget.settingsController != null,
        selectedCount: photoIds.length,
      ),
    );
    if (options == null || !mounted) {
      return;
    }

    if (options.saveAsDefault && widget.settingsController != null) {
      await widget.settingsController!.save(
        defaultOutputFormat: options.format,
        defaultMerge: options.merge,
      );
    }

    await widget.downloadController.startDownload(
      album.albumId,
      photoIds: photoIds,
      output: options.format,
      merge: options.merge,
    );
    if (!mounted) {
      return;
    }

    if (_selectionMode && overridePhotoIds == null) {
      _exitSelectionMode();
    }

    final error = widget.downloadController.lastError;
    final hasError = error.isNotEmpty;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          hasError ? '创建下载任务失败：$error' : '已加入下载：JM${album.albumId}',
        ),
        action: !hasError && widget.onOpenDownloads != null
            ? SnackBarAction(
                label: '查看',
                onPressed: widget.onOpenDownloads!,
              )
            : null,
      ),
    );
  }

  Future<void> _openEpisodeActions(
    AlbumDetail album,
    AlbumEpisode episode,
    int episodeIndex,
    _EpisodeDownloadState state,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final completed = state.completedTask;
    final canReadLocal =
        completed != null && completed.outputFormat == 'images';

    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                episode.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                state.statusLabel ?? '第 ${episodeIndex + 1} 话',
              ),
            ),
            const Divider(height: 1),
            if (canReadLocal)
              ListTile(
                leading: const Icon(Icons.menu_book_outlined),
                title: const Text('阅读本章'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _readChapter(album, episode, completed);
                },
              ),
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('下载本章'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _openDownloadSheet(album, overridePhotoIds: [episode.photoId]);
              },
            ),
            ListTile(
              leading: const Icon(Icons.checklist_outlined),
              title: const Text('进入多选模式'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _enterSelectionWith(episode.photoId);
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy_outlined),
              title: const Text('复制章节 ID'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                Clipboard.setData(ClipboardData(text: episode.photoId));
                messenger.showSnackBar(
                  SnackBar(content: Text('已复制章节 ID：${episode.photoId}')),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _readChapter(
    AlbumDetail album,
    AlbumEpisode episode,
    DownloadTask task,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final scan = await LocalAlbumFiles.scan(
      task.outputDir,
      entries: task.outputEntries,
      imageFormat: task.imageFormat,
    );
    if (!mounted) {
      return;
    }
    if (scan.chapters.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('本地文件不存在或已被删除')),
      );
      return;
    }
    var chapterIndex = 0;
    if (scan.chapters.length > 1) {
      final matched = scan.chapters.indexWhere(
        (c) =>
            c.title == episode.title ||
            c.title.contains(episode.photoId) ||
            episode.title.contains(c.title),
      );
      if (matched >= 0) {
        chapterIndex = matched;
      }
    }
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => MobileComicReaderPage(
          title: album.title.isEmpty ? 'JM${album.albumId}' : album.title,
          chapters: scan.chapters,
          outputDir: task.outputDir,
          albumId: album.albumId,
          coverUrl: album.coverUrl,
          outputEntries: task.outputEntries,
          imageFormat: task.imageFormat,
          fileOpener: widget.fileOpener,
          initialChapterIndex: chapterIndex,
          preferencesController: widget.preferencesController,
          progressController: widget.readingProgressController,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final album = controller.album;
    final hasSelection = _selectionMode && _selected.isNotEmpty;

    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) {
          _exitSelectionMode();
        }
      },
      child: Scaffold(
        body: _buildScrollBody(context, controller, album),
        floatingActionButton: album == null
            ? null
            : FloatingActionButton.extended(
                isExtended: hasSelection || _fabExtended,
                onPressed: () => _openDownloadSheet(album),
                icon: const Icon(Icons.download),
                label: Text(
                  hasSelection ? '下载选中 (${_selected.length})' : '下载全部',
                ),
              ),
      ),
    );
  }

  Widget _buildScrollBody(
    BuildContext context,
    AlbumDetailController controller,
    AlbumDetail? album,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return CustomScrollView(
      controller: _scrollController,
      slivers: [
        if (_selectionMode && album != null)
          SliverAppBar(
            pinned: true,
            leading: IconButton(
              tooltip: '退出选择',
              onPressed: _exitSelectionMode,
              icon: const Icon(Icons.close),
            ),
            title: Text('已选 ${_selected.length} 项'),
            actions: [
              TextButton(
                onPressed: () => _selectAll(album),
                child: const Text('全选'),
              ),
              TextButton(
                onPressed: () => _invertSelection(album),
                child: const Text('反选'),
              ),
            ],
          )
        else
          SliverAppBar(
            pinned: true,
            title: Text(
              album?.title ?? '本子详情',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              if (album != null)
                PopupMenuButton<String>(
                  onSelected: (action) {
                    final text = action == 'id'
                        ? 'JM${album.albumId}'
                        : album.url;
                    Clipboard.setData(ClipboardData(text: text));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('已复制 $text')),
                    );
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'id', child: Text('复制 JM 号')),
                    PopupMenuItem(value: 'url', child: Text('复制链接')),
                  ],
                ),
            ],
          ),
        if (controller.status == AlbumDetailStatus.loading)
          const SliverFillRemaining(
            child: Center(child: CircularProgressIndicator()),
          )
        else if (controller.status == AlbumDetailStatus.failed)
          SliverFillRemaining(
            child: MobileStatusView(
              icon: Icons.error_outline,
              message: controller.errorMessage,
              isError: true,
              action: controller.errorRetryable
                  ? FilledButton.tonal(
                      onPressed: controller.retry,
                      child: const Text('重试'),
                    )
                  : null,
            ),
          )
        else if (album != null) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _MobileCover(
                          url: album.coverUrl,
                          title: album.title,
                          heroTag: widget.heroTag,
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                album.title,
                                style: textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'JM${album.albumId} · 共 ${album.pageCount} 页',
                                style: textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              if (album.updateDate.isNotEmpty ||
                                  album.pubDate.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  album.updateDate.isNotEmpty
                                      ? '更新于 ${album.updateDate}'
                                      : '发布于 ${album.pubDate}',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (album.authors.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('作者', style: textTheme.labelMedium),
                        for (final author in album.authors)
                          ActionChip(
                            label: Text(author),
                            onPressed: widget.onSearch == null
                                ? null
                                : () => widget.onSearch!(
                                      author,
                                      SearchType.author,
                                    ),
                          ),
                      ],
                    ),
                  ],
                  if (album.tags.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _buildTagsWrap(album),
                  ],
                  if (album.description.trim().isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      album.description.trim(),
                      maxLines: _descExpanded ? null : 3,
                      overflow: _descExpanded
                          ? TextOverflow.visible
                          : TextOverflow.ellipsis,
                      style: textTheme.bodyMedium,
                    ),
                    if (album.description.trim().length > 100)
                      TextButton(
                        onPressed: () =>
                            setState(() => _descExpanded = !_descExpanded),
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(0, 32),
                        ),
                        child: Text(_descExpanded ? '收起简介' : '展开简介'),
                      ),
                  ],
                  const SizedBox(height: 12),
                  const Divider(),
                  Row(
                    children: [
                      Text(
                        '章节 (${album.episodes.length})',
                        style: textTheme.titleMedium,
                      ),
                      const Spacer(),
                      if (album.episodes.isNotEmpty)
                        TextButton(
                          onPressed: () {
                            if (_selectionMode) {
                              _exitSelectionMode();
                            } else {
                              setState(() => _selectionMode = true);
                            }
                          },
                          child: Text(_selectionMode ? '完成' : '选择'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (album.episodes.isEmpty)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: MobileStatusView(
                  icon: Icons.menu_book_outlined,
                  message: '暂无章节信息',
                ),
              ),
            )
          else
            ListenableBuilder(
              listenable: widget.downloadController,
              builder: (context, _) {
                return SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final episode = album.episodes[index];
                      final selected = _selected.contains(episode.photoId);
                      final order = (episode.sortOrder > 0
                              ? episode.sortOrder
                              : index + 1)
                          .toString()
                          .padLeft(2, '0');
                      final epState =
                          _episodeState(album.albumId, episode.photoId);
                      final subtitleText = epState.statusLabel;

                      return ListTile(
                        selected: selected,
                        leading: _selectionMode
                            ? Checkbox(
                                value: selected,
                                onChanged: (_) => _togglePhoto(episode.photoId),
                              )
                            : CircleAvatar(
                                radius: 16,
                                child: Text(
                                  order,
                                  style: textTheme.labelSmall,
                                ),
                              ),
                        title: Text(
                          episode.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: subtitleText == null
                            ? null
                            : Text(
                                subtitleText,
                                style: textTheme.bodySmall?.copyWith(
                                  color: scheme.primary,
                                ),
                              ),
                        trailing: _selectionMode
                            ? null
                            : epState.activeTask != null
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : epState.completedTask != null
                                    ? Icon(
                                        Icons.check_circle_outline,
                                        color: scheme.primary,
                                        size: 20,
                                      )
                                    : null,
                        onTap: _selectionMode
                            ? () => _togglePhoto(episode.photoId)
                            : () => _openEpisodeActions(
                                  album,
                                  episode,
                                  index,
                                  epState,
                                ),
                        onLongPress: () => _enterSelectionWith(episode.photoId),
                      );
                    },
                    childCount: album.episodes.length,
                  ),
                );
              },
            ),
          const SliverPadding(padding: EdgeInsets.only(bottom: 88)),
        ],
      ],
    );
  }

  Widget _buildTagsWrap(AlbumDetail album) {
    final visibleTags = _tagsExpanded || album.tags.length <= _collapsedTagLimit
        ? album.tags
        : album.tags.take(_collapsedTagLimit).toList(growable: false);
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('标签', style: Theme.of(context).textTheme.labelMedium),
        for (final tag in visibleTags)
          ActionChip(
            label: Text(tag),
            onPressed: widget.onSearch == null
                ? null
                : () => widget.onSearch!(tag, SearchType.tag),
          ),
        if (album.tags.length > _collapsedTagLimit)
          TextButton(
            onPressed: () => setState(() => _tagsExpanded = !_tagsExpanded),
            child: Text(
              _tagsExpanded ? '收起' : '展开全部 (${album.tags.length})',
            ),
          ),
      ],
    );
  }
}

class _EpisodeDownloadState {
  const _EpisodeDownloadState({
    this.activeTask,
    this.completedTask,
  });

  final DownloadTask? activeTask;
  final DownloadTask? completedTask;

  String? get statusLabel {
    final active = activeTask;
    if (active != null) {
      if (active.status == 'running' &&
          active.total > 0 &&
          active.progress != null) {
        return '下载中 ${(active.progress! * 100).round()}%';
      }
      if (active.status == 'packaging') {
        return '打包中';
      }
      return '排队中';
    }
    final completed = completedTask;
    if (completed != null) {
      return '已下载 · ${DownloadStatusView.formatLabelOf(completed.outputFormat)}';
    }
    return null;
  }
}

class _MobileCover extends StatelessWidget {
  const _MobileCover({
    required this.url,
    required this.title,
    this.heroTag,
  });

  final String url;
  final String title;
  final Object? heroTag;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 112,
      child: AspectRatio(
        aspectRatio: 3 / 4,
        child: JmNetworkImage(
          url: url,
          fit: BoxFit.cover,
          borderRadius: BorderRadius.circular(12),
          heroTag: heroTag,
          semanticLabel: title,
        ),
      ),
    );
  }
}

class _DownloadOptions {
  const _DownloadOptions({
    required this.format,
    required this.merge,
    required this.saveAsDefault,
  });

  final String format;
  final bool merge;
  final bool saveAsDefault;
}

class _DownloadOptionsSheet extends StatefulWidget {
  const _DownloadOptionsSheet({
    required this.initialFormat,
    required this.initialMerge,
    required this.allowSaveDefault,
    required this.selectedCount,
  });

  final String initialFormat;
  final bool initialMerge;
  final bool allowSaveDefault;
  final int selectedCount;

  @override
  State<_DownloadOptionsSheet> createState() => _DownloadOptionsSheetState();
}

class _DownloadOptionsSheetState extends State<_DownloadOptionsSheet> {
  late String _format = widget.initialFormat;
  late bool _merge = widget.initialMerge;
  bool _saveAsDefault = false;

  @override
  Widget build(BuildContext context) {
    final title = widget.selectedCount > 0
        ? '下载选中 ${widget.selectedCount} 章'
        : '下载全本';

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 16),
            Text('输出格式', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'images', label: Text('图片')),
                ButtonSegment(value: 'pdf', label: Text('PDF')),
                ButtonSegment(value: 'zip', label: Text('ZIP')),
              ],
              selected: {_format},
              onSelectionChanged: (s) => setState(() => _format = s.first),
            ),
            if (_format != 'images') ...[
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('合并为单个文件'),
                value: _merge,
                onChanged: (v) => setState(() => _merge = v),
              ),
            ],
            if (widget.allowSaveDefault)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('设为默认格式'),
                value: _saveAsDefault,
                onChanged: (v) =>
                    setState(() => _saveAsDefault = v ?? false),
              ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(context).pop(
                  _DownloadOptions(
                    format: _format,
                    merge: _merge,
                    saveAsDefault: _saveAsDefault,
                  ),
                );
              },
              icon: const Icon(Icons.download),
              label: const Text('开始下载'),
            ),
          ],
        ),
      ),
    );
  }
}
