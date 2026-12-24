import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/widgets/download_status.dart';
import '../../features/album_detail/album_detail_controller.dart';
import '../../features/album_detail/models.dart';
import '../../features/download/download_controller.dart';
import '../../features/search/search_controller.dart';
import '../../features/settings/settings_controller.dart';
import '../../infrastructure/jm_direct/local_album_index.dart';
import '../../infrastructure/jm_direct/local_file_opener.dart';
import '../../infrastructure/jm_direct/local_library.dart';
import 'mobile_comic_reader_page.dart';
import 'mobile_preferences.dart';
import 'mobile_theme.dart';
import 'reading_progress_store.dart';
import 'widgets/jm_network_image.dart';
import 'widgets/mobile_status_view.dart';

/// 移动端 Material 3 本子详情页：
/// SliverAppBar 折叠头 + Hero 封面 + 元信息/作者/标签 + 章节下载状态 + 直接阅读、长按多选与底部操作栏。
class MobileAlbumDetailPage extends StatefulWidget {
  const MobileAlbumDetailPage({
    super.key,
    required this.controller,
    required this.downloadController,
    this.settingsController,
    this.library,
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
  final LocalLibrary? library;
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
  final _chapterHeader = GlobalKey();
  bool _openingReader = false;

  LocalAlbumIndex _local = LocalAlbumIndex();
  List<DownloadTask> _completed = const [];
  String _indexedAlbum = '';
  String _indexedRoot = '';
  int _scanVersion = 0;

  Future<void> _refreshLocal({bool force = false}) async {
    final albumId = widget.controller.album?.albumId ?? '';
    final chosenRoot = widget.settingsController?.settings?.downloadDir.trim() ?? '';
    final root = chosenRoot.isEmpty ? (widget.library?.defaultRoot ?? '') : chosenRoot;
    final completed = widget.downloadController.historyTasks
        .where(
          (task) =>
              task.albumId == albumId &&
              task.status == 'completed' &&
              task.outputDir.isNotEmpty,
        )
        .toList();
    if (!force &&
        albumId == _indexedAlbum &&
        root == _indexedRoot &&
        listEquals(_completed, completed)) {
      return;
    }
    if (_indexedAlbum != albumId) _local = LocalAlbumIndex();
    _indexedAlbum = albumId;
    _indexedRoot = root;
    _completed = completed;
    final version = ++_scanVersion;
    if (albumId.isEmpty) return;
    final local = await LocalAlbumIndex.load(
      albumId,
      root,
      completed,
      indexedFolders: widget.library?.pathsFor(albumId) ?? const [],
    );
    if (mounted && version == _scanVersion) setState(() => _local = local);
  }

  static const int _collapsedTagLimit = 10;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () => _refreshLocal(force: true),
    );
    widget.controller.addListener(_onControllerChanged);
    widget.downloadController.addListener(_refreshLocal);
    widget.settingsController?.addListener(_refreshLocal);
    _refreshLocal();
  }

  @override
  void didUpdateWidget(MobileAlbumDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.downloadController != widget.downloadController ||
        oldWidget.settingsController != widget.settingsController) {
      oldWidget.controller.removeListener(_onControllerChanged);
      oldWidget.downloadController.removeListener(_refreshLocal);
      oldWidget.settingsController?.removeListener(_refreshLocal);
      widget.controller.addListener(_onControllerChanged);
      widget.downloadController.addListener(_refreshLocal);
      widget.settingsController?.addListener(_refreshLocal);
      _refreshLocal(force: true);
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _scrollController.dispose();
    widget.downloadController.removeListener(_refreshLocal);
    widget.settingsController?.removeListener(_refreshLocal);
    widget.controller.removeListener(_onControllerChanged);
    if (widget.ownsController) {
      widget.controller.dispose();
    }
    super.dispose();
  }

  void _onControllerChanged() {
    _refreshLocal();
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

  _EpisodeDownloadState _episodeState(
    List<DownloadTask> activeTasks,
    String photoId,
  ) {
    final active = activeTasks.where((task) => task.coversChapter(photoId));
    return _EpisodeDownloadState(
      activeTask: active.firstOrNull,
      local: _local.readable[photoId],
      exported: _local.exported[photoId],
      missing: _local.missing.contains(photoId),
    );
  }

  Future<void> _openDownloadSheet(
    AlbumDetail album, {
    List<String>? overridePhotoIds,
  }) async {
    // Empty photoIds is the engine's full-album request, never an empty selection.
    if (overridePhotoIds?.isEmpty ?? (_selectionMode && _selected.isEmpty)) {
      return;
    }
    final photoIds =
        overridePhotoIds ??
        (_selectionMode && _selected.isNotEmpty
            ? _selected.toList()
            : const <String>[]);
    final messenger = ScaffoldMessenger.of(context);

    final options = await showModalBottomSheet<_DownloadOptions>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _DownloadOptionsSheet(
        initialFormat: widget.settingsController?.settings?.defaultOutputFormat ?? widget.initialOutputFormat,
        initialMerge: widget.settingsController?.settings?.defaultMerge ?? widget.initialMerge,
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

    if (_selectionMode &&
        overridePhotoIds == null &&
        widget.downloadController.lastError.isEmpty) {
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
            ? SnackBarAction(label: '查看', onPressed: widget.onOpenDownloads!)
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
    final completed = state.local;

    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(
                episode.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(state.statusLabel ?? '第 ${episodeIndex + 1} 话'),
            ),
            const Divider(height: 1),
            if (completed != null)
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
    LocalReadingSource task,
  ) async {
    if (_openingReader) return;
    _openingReader = true;
    try {
      await _openReader(album, episode, task);
    } finally {
      _openingReader = false;
    }
  }

  Future<void> _openReader(
    AlbumDetail album,
    AlbumEpisode episode,
    LocalReadingSource task,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final scan = await LocalAlbumFiles.scan(
      task.outputDir,
      entries: task.entries,
      imageFormat: task.imageFormat,
    );
    if (!mounted) {
      return;
    }
    if (scan.chapters.isEmpty) {
      _refreshLocal(force: true);
      messenger.showSnackBar(const SnackBar(content: Text('本地文件不存在或已被删除')));
      return;
    }
    var chapterIndex = scan.chapters.indexWhere(
      (c) => c.photoId == episode.photoId,
    );
    if (chapterIndex < 0 && scan.chapters.every((c) => c.photoId.isEmpty)) {
      chapterIndex = uniqueLegacyChapter(scan.chapters, episode.title);
      if (chapterIndex < 0) {
        final choice = await chooseLocalChapter(context, scan.chapters);
        if (!mounted || choice == null) return;
        chapterIndex = choice;
      }
    }
    if (chapterIndex < 0) {
      _refreshLocal(force: true);
      messenger.showSnackBar(const SnackBar(content: Text('本章文件缺失，请重新下载本章')));
      return;
    }
    final progress = widget.readingProgressController?.progressForAlbum(
      album.albumId,
    );
    final page = progress?.findChapter(scan.chapters) == chapterIndex
        ? progress!.pageIndex
        : progress?.pageFor(scan.chapters[chapterIndex].photoId);
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => MobileComicReaderPage(
          title: album.title.isEmpty ? 'JM${album.albumId}' : album.title,
          chapters: scan.chapters,
          outputDir: task.outputDir,
          albumId: album.albumId,
          coverUrl: album.coverUrl,
          outputEntries: task.entries,
          imageFormat: task.imageFormat,
          fileOpener: widget.fileOpener,
          initialChapterIndex: chapterIndex,
          initialPageIndex: page ?? 0,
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

    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) {
          _exitSelectionMode();
        }
      },
      child: Scaffold(
        body: _buildScrollBody(context, controller, album),
        bottomNavigationBar: album == null
            ? null
            : ListenableBuilder(
                listenable: Listenable.merge([
                  widget.downloadController,
                  widget.readingProgressController,
                ]),
                builder: (context, _) => _actionBar(album),
              ),
      ),
    );
  }

  void _showChapters({bool select = false}) {
    if (select) setState(() => _selectionMode = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final header = _chapterHeader.currentContext;
      if (header != null) {
        Scrollable.ensureVisible(
          header,
          alignment: .18,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOut,
        );
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _openFolder(String path) async {
    if (await widget.fileOpener.openDirectory(path) || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('无法直接打开目录：$path'),
        action: SnackBarAction(
          label: '复制路径',
          onPressed: () => Clipboard.setData(ClipboardData(text: path)),
        ),
      ),
    );
  }

  Widget _actionBar(AlbumDetail album) {
    final active = widget.downloadController.activeTasks
        .where((t) => t.albumId == album.albumId)
        .toList();
    final progress = widget.readingProgressController?.progressForAlbum(
      album.albumId,
    );
    final available = album.episodes.where(
      (e) => _local.readable.containsKey(e.photoId),
    );
    final resume = available.where((e) {
      if (progress == null) return false;
      if (progress.chapterId.isNotEmpty) return e.photoId == progress.chapterId;
      return progress.chapterTitle.isNotEmpty &&
          progress.chapterTitle == e.title &&
          progress.outputDir == _local.readable[e.photoId]?.outputDir &&
          album.episodes.where((other) => other.title == e.title).length == 1;
    }).firstOrNull;
    final chapter = resume ?? available.firstOrNull;
    final remaining = [
      for (final e in album.episodes)
        if (!_local.readable.containsKey(e.photoId) &&
            !_local.exported.containsKey(e.photoId) &&
            !active.any((t) => t.coversChapter(e.photoId)))
          e.photoId,
    ];

    String secondary = '选择章节';
    VoidCallback? secondaryAction = album.episodes.isEmpty
        ? null
        : () => _showChapters(select: true);
    String primary = '下载全部';
    VoidCallback? primaryAction = () => _openDownloadSheet(album);
    IconData icon = Icons.download_rounded;
    if (_selectionMode) {
      secondary = '取消';
      secondaryAction = _exitSelectionMode;
      primary = '下载选中 (${_selected.length})';
      if (_selected.isEmpty) primaryAction = null;
    } else if (active.isNotEmpty) {
      secondary = '查看任务';
      secondaryAction = widget.onOpenDownloads;
      primary = active.length == 1
          ? _EpisodeDownloadState(
              activeTask: active.first,
              missing: false,
            ).statusLabel!
          : '下载中 (${active.length})';
      primaryAction = null;
      icon = Icons.downloading;
    } else if (chapter != null) {
      final source = _local.readable[chapter.photoId]!;
      if (remaining.isNotEmpty) {
        secondary = '下载剩余 (${remaining.length})';
        secondaryAction = () =>
            _openDownloadSheet(album, overridePhotoIds: remaining);
      } else if (resume != null) {
        secondary = '章节目录';
        secondaryAction = () => _showChapters();
      } else {
        secondary = '文件管理';
        secondaryAction = () => _openFolder(source.outputDir);
      }
      primary = resume == null ? '开始阅读' : '继续阅读';
      primaryAction = () => _readChapter(album, chapter, source);
      icon = Icons.menu_book_rounded;
    } else if (_local.exported.isNotEmpty) {
      if (remaining.isNotEmpty) {
        primary = '下载剩余 (${remaining.length})';
        primaryAction = () =>
            _openDownloadSheet(album, overridePhotoIds: remaining);
      } else {
        primary = '文件管理';
        primaryAction = () => _openFolder(_local.exportFolders.values.first);
        icon = Icons.folder_open_outlined;
      }
    }
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: Border(
        top: BorderSide(
          color: Theme.of(context).colorScheme.outlineVariant,
          width: .7,
        ),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 10),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: secondaryAction,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(secondary, textAlign: TextAlign.center),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                onPressed: primaryAction,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                icon: Icon(icon, size: 20),
                label: Text(primary, textAlign: TextAlign.center),
              ),
            ),
          ],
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
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text('已复制 $text')));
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
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          scheme.primaryContainer,
                          scheme.surfaceContainerLow,
                        ],
                      ),
                      borderRadius: MobileStyle.panel,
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
                                album.pageCount > 0
                                    ? 'JM${album.albumId} · 共 ${album.pageCount} 页'
                                    : 'JM${album.albumId} · ${album.episodes.length} 章',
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
                        key: _chapterHeader,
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
                final active = widget.downloadController.activeTasks
                    .where((t) => t.albumId == album.albumId)
                    .toList();
                return SliverList(
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final episode = album.episodes[index];
                    final selected = _selected.contains(episode.photoId);
                    final order =
                        (episode.sortOrder > 0 ? episode.sortOrder : index + 1)
                            .toString()
                            .padLeft(2, '0');
                    final epState = _episodeState(active, episode.photoId);
                    final subtitleText = epState.statusLabel;

                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Material(
                        color: selected
                            ? scheme.primaryContainer
                            : scheme.surfaceContainerLow,
                        borderRadius: MobileStyle.cover,
                        clipBehavior: Clip.antiAlias,
                        child: ListTile(
                          contentPadding: const EdgeInsets.only(
                            left: 12,
                            right: 4,
                          ),
                          selected: selected,
                          selectedColor: scheme.onPrimaryContainer,
                          leading: _selectionMode
                              ? Checkbox(
                                  value: selected,
                                  onChanged: (_) =>
                                      _togglePhoto(episode.photoId),
                                )
                              : CircleAvatar(
                                  radius: 17,
                                  backgroundColor: epState.local != null
                                      ? scheme.primaryContainer
                                      : scheme.surfaceContainer,
                                  child: Padding(
                                    padding: const EdgeInsets.all(4),
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        order,
                                        style: textTheme.labelMedium?.copyWith(
                                          color: epState.local != null
                                              ? scheme.onPrimaryContainer
                                              : scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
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
                                    color:
                                        epState.missing &&
                                            epState.local == null &&
                                            epState.exported == null &&
                                            epState.activeTask == null
                                        ? scheme.error
                                        : scheme.primary,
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
                              : epState.local != null ||
                                    epState.exported != null
                              ? IconButton(
                                  tooltip: '章节操作',
                                  icon: Icon(
                                    epState.local != null
                                        ? Icons.more_horiz
                                        : Icons.check_circle_outline,
                                    color: scheme.primary,
                                  ),
                                  onPressed: () => _openEpisodeActions(
                                    album,
                                    episode,
                                    index,
                                    epState,
                                  ),
                                )
                              : null,
                          onTap: _selectionMode
                              ? () => _togglePhoto(episode.photoId)
                              : epState.local != null
                              ? () =>
                                    _readChapter(album, episode, epState.local!)
                              : () => _openEpisodeActions(
                                  album,
                                  episode,
                                  index,
                                  epState,
                                ),
                          onLongPress: () =>
                              _enterSelectionWith(episode.photoId),
                        ),
                      ),
                    );
                  }, childCount: album.episodes.length),
                );
              },
            ),
          const SliverPadding(padding: EdgeInsets.only(bottom: 12)),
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
            child: Text(_tagsExpanded ? '收起' : '展开全部 (${album.tags.length})'),
          ),
      ],
    );
  }
}

class _EpisodeDownloadState {
  const _EpisodeDownloadState({
    this.activeTask,
    this.local,
    this.exported,
    required this.missing,
  });

  final DownloadTask? activeTask;
  final LocalReadingSource? local;
  final String? exported;
  final bool missing;

  String? get statusLabel {
    final active = activeTask;
    if (active != null) {
      if (active.status == 'cancel_pending') return '已停止 · 取消待保存';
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
    if (local != null) return '已下载 · 图片';
    if (exported != null) {
      return '已导出 · ${DownloadStatusView.formatLabelOf(exported!)}';
    }
    if (missing) return '文件缺失，请重新下载';
    return null;
  }
}

class _MobileCover extends StatelessWidget {
  const _MobileCover({required this.url, required this.title, this.heroTag});

  final String url;
  final String title;
  final Object? heroTag;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: (MediaQuery.sizeOf(context).width * .28).clamp(82.0, 112.0),
      child: AspectRatio(
        aspectRatio: 3 / 4,
        child: JmNetworkImage(
          url: url,
          fit: BoxFit.cover,
          borderRadius: MobileStyle.cover,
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
            Text(title, style: Theme.of(context).textTheme.titleMedium),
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
                onChanged: (v) => setState(() => _saveAsDefault = v ?? false),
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
