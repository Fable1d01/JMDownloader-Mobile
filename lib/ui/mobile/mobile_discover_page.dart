import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../features/search/models.dart';
import '../../features/search/search_controller.dart';
import '../../infrastructure/jm_direct/local_file_opener.dart';
import 'mobile_comic_reader_page.dart';
import 'mobile_preferences.dart';
import 'mobile_theme.dart';
import 'reading_progress_store.dart';
import 'widgets/jm_network_image.dart';
import 'widgets/mobile_album_grid.dart';
import 'widgets/mobile_status_view.dart';

/// 移动端「发现」Tab：M3 SearchBar + 类型 ChoiceChip + 空闲工作台（剪贴板识别、继续阅读、搜索历史）+ 无限滚动网格。
class MobileDiscoverPage extends StatefulWidget {
  const MobileDiscoverPage({
    super.key,
    required this.controller,
    this.preferences,
    this.readingProgressController,
    this.fileOpener = const LocalFileOpener(),
    required this.onOpenAlbum,
    this.onQuickDownload,
    this.onSearchStarted,
  });

  final SearchResultsController controller;
  final MobilePreferencesController? preferences;
  final ReadingProgressController? readingProgressController;
  final LocalFileOpener fileOpener;
  final void Function(String albumId, {String? heroTag}) onOpenAlbum;
  final ValueChanged<String>? onQuickDownload;
  final VoidCallback? onSearchStarted;

  @override
  State<MobileDiscoverPage> createState() => MobileDiscoverPageState();
}

class MobileDiscoverPageState extends State<MobileDiscoverPage>
    with WidgetsBindingObserver {
  final TextEditingController _queryController = TextEditingController();
  SearchType _type = SearchType.site;
  String _syncedQuery = '';
  SearchType _syncedType = SearchType.site;

  late bool _clipboardEnabled;
  int _clipboardCheck = 0;
  String? _detectedClipboardId;
  String? _dismissedClipboardId;
  String? _lastCheckedClipboardText;

  static final RegExp _idQuery = RegExp(
    r'^\s*(?:JM)?\s*\d+\s*$',
    caseSensitive: false,
  );
  static final RegExp _clipboardExactId = RegExp(
    r'^\s*(?:JM|jm|车号[：:\s]*)?(\d{5,8})\s*$',
  );
  static final RegExp _clipboardJmTag = RegExp(
    r'\bJM(\d{5,8})\b',
    caseSensitive: false,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _clipboardEnabled = widget.preferences?.clipboardDetectEnabled ?? true;
    widget.preferences?.addListener(_onPreferences);
    widget.controller.addListener(_onControllerChanged);
    _syncFromController();
    unawaited(_checkClipboard());
  }

  @override
  void didUpdateWidget(covariant MobileDiscoverPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.preferences != widget.preferences) {
      oldWidget.preferences?.removeListener(_onPreferences);
      widget.preferences?.addListener(_onPreferences);
      _onPreferences();
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _syncFromController();
    }
  }

  void _onPreferences() {
    final enabled = widget.preferences?.clipboardDetectEnabled ?? true;
    if (_clipboardEnabled == enabled) return;
    _clipboardEnabled = enabled;
    _lastCheckedClipboardText = null;
    unawaited(_checkClipboard());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_checkClipboard());
    }
  }

  @override
  void dispose() {
    widget.preferences?.removeListener(_onPreferences);
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_onControllerChanged);
    _queryController.dispose();
    super.dispose();
  }

  Future<void> _checkClipboard() async {
    final request = ++_clipboardCheck;
    if (!_clipboardEnabled) {
      if (_detectedClipboardId != null && mounted) {
        setState(() => _detectedClipboardId = null);
      }
      return;
    }
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted || request != _clipboardCheck || !_clipboardEnabled) {
        return;
      }
      final text = data?.text?.trim() ?? '';
      if (text.isEmpty ||
          text.length > 120 ||
          text == _lastCheckedClipboardText) {
        return;
      }
      _lastCheckedClipboardText = text;
      final match =
          _clipboardExactId.firstMatch(text) ??
          _clipboardJmTag.firstMatch(text);
      final albumId = match?.group(1);
      if (albumId != null &&
          albumId.isNotEmpty &&
          albumId != _dismissedClipboardId &&
          albumId != _detectedClipboardId) {
        setState(() => _detectedClipboardId = albumId);
      }
    } catch (_) {
      // 测试环境或平台无权限时静默忽略。
    }
  }

  void _onControllerChanged() {
    _syncFromController();
  }

  void _syncFromController() {
    final nextQuery = widget.controller.lastQuery;
    final nextType = widget.controller.lastType;
    if (nextQuery == _syncedQuery && nextType == _syncedType) {
      return;
    }
    if (nextQuery.isNotEmpty) widget.onSearchStarted?.call();
    _syncedQuery = nextQuery;
    _syncedType = nextType;
    if (nextQuery.isNotEmpty && _queryController.text.trim() != nextQuery) {
      _queryController.text = nextQuery;
    }
    if (_type != nextType && mounted) {
      setState(() => _type = nextType);
    }
  }

  void _onTypeChanged(SearchType type) {
    if (type == _type) return;
    setState(() => _type = type);
    final text = _queryController.text.trim();
    if (text.isEmpty || _idQuery.hasMatch(text)) {
      return;
    }
    if (widget.controller.status == SearchStatus.loading ||
        widget.controller.status == SearchStatus.loaded ||
        widget.controller.status == SearchStatus.failed) {
      widget.controller.search(text, type: type);
    }
  }

  bool exitSearch() {
    if (widget.controller.status == SearchStatus.idle &&
        _queryController.text.isEmpty) {
      return false;
    }
    FocusScope.of(context).unfocus();
    _queryController.clear();
    widget.controller.resetResults();
    return true;
  }

  void _submit([String? overrideText]) {
    FocusScope.of(context).unfocus();
    final text = (overrideText ?? _queryController.text).trim();
    if (overrideText != null) {
      _queryController.text = text;
    }
    if (text.isEmpty) {
      exitSearch();
      return;
    }
    if (_idQuery.hasMatch(text)) {
      final id = RegExp(r'\d+').allMatches(text).map((m) => m.group(0)).join();
      widget.controller.recordAlbumLookup(id);
      widget.onOpenAlbum(id);
      return;
    }
    widget.controller.search(text, type: _type);
  }

  void _applyHistoryEntry(SearchHistoryEntry entry) {
    FocusScope.of(context).unfocus();
    if (entry.isAlbumId) {
      _queryController.text = 'JM${entry.query}';
      widget.controller.recordAlbumLookup(entry.query);
      widget.onOpenAlbum(entry.query);
      return;
    }
    _queryController.text = entry.query;
    setState(() => _type = entry.type);
    widget.controller.search(entry.query, type: entry.type);
  }

  Future<void> _resumeProgress(ReadingProgress entry) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final scan = await LocalAlbumFiles.scan(
      entry.outputDir,
      entries: entry.outputEntries,
      imageFormat: entry.imageFormat,
    );
    if (!mounted) {
      return;
    }
    if (scan.chapters.isEmpty) {
      messenger.showSnackBar(
        SnackBar(
          content: const Text('本地文件不存在或已被删除'),
          action: SnackBarAction(
            label: '移除记录',
            onPressed: () =>
                widget.readingProgressController?.remove(entry.albumId),
          ),
        ),
      );
      return;
    }
    var index = entry.findChapter(scan.chapters);
    final matched = index >= 0;
    if (!matched) {
      if (entry.chapterId.isNotEmpty) {
        messenger.showSnackBar(
          const SnackBar(content: Text('上次阅读的章节已缺失，请重新下载')),
        );
        return;
      }
      final choice = await chooseLocalChapter(context, scan.chapters);
      if (!mounted || choice == null) return;
      index = choice;
    }
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => MobileComicReaderPage(
          title: entry.title.isEmpty ? 'JM${entry.albumId}' : entry.title,
          chapters: scan.chapters,
          outputDir: entry.outputDir,
          albumId: entry.albumId,
          coverUrl: entry.coverUrl,
          outputEntries: entry.outputEntries,
          imageFormat: entry.imageFormat,
          fileOpener: widget.fileOpener,
          initialChapterIndex: index,
          initialPageIndex: matched ? entry.pageIndex : 0,
          preferencesController: widget.preferences,
          progressController: widget.readingProgressController,
        ),
      ),
    );
  }

  Future<void> _confirmClearHistory(BuildContext dialogParentContext) async {
    final confirmed = await showDialog<bool>(
      context: dialogParentContext,
      builder: (context) => AlertDialog(
        title: const Text('清空搜索记录'),
        content: const Text('将删除全部关键词与 JM 号搜索记录，此操作不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed ?? false) {
      await widget.controller.clearHistory();
    }
  }

  void _openHistorySheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.65,
        child: ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final history = widget.controller.history;
            final textTheme = Theme.of(context).textTheme;
            final scheme = Theme.of(context).colorScheme;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
                  child: Row(
                    children: [
                      Text('搜索记录', style: textTheme.titleMedium),
                      if (history.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          '${history.length} 条',
                          style: textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (history.isNotEmpty)
                        TextButton(
                          onPressed: () => _confirmClearHistory(sheetContext),
                          child: const Text('清空'),
                        ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: history.isEmpty
                      ? const MobileStatusView(
                          icon: Icons.history_outlined,
                          message: '暂无搜索记录',
                        )
                      : ListView.separated(
                          itemCount: history.length,
                          separatorBuilder: (_, _) =>
                              const Divider(height: 1, indent: 56),
                          itemBuilder: (context, index) {
                            final entry = history[index];
                            return ListTile(
                              leading: Icon(_historyEntryIcon(entry)),
                              title: Text(
                                entry.displayQuery,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${entry.typeLabel} · ${formatSearchHistoryTime(entry.searchedAt)}',
                              ),
                              trailing: IconButton(
                                tooltip: '删除记录',
                                icon: const Icon(Icons.close),
                                onPressed: () =>
                                    widget.controller.removeHistoryEntry(entry),
                              ),
                              onTap: () {
                                Navigator.of(sheetContext).pop();
                                _applyHistoryEntry(entry);
                              },
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Theme.of(context).colorScheme.primary,
                    Theme.of(
                      context,
                    ).colorScheme.primary.withValues(alpha: .78),
                  ],
                ),
              ),
              child: Icon(
                Icons.auto_stories_rounded,
                color: Theme.of(context).colorScheme.onPrimary,
                size: 20,
              ),
            ),
            const SizedBox(width: 10),
            const Text('发现'),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '搜索记录',
            icon: const Icon(Icons.history),
            onPressed: _openHistorySheet,
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: SearchBar(
              controller: _queryController,
              hintText: '搜索关键词或 JM 号',
              leading: const Icon(Icons.search),
              elevation: const WidgetStatePropertyAll<double>(0),
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _submit(),
              trailing: [
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _queryController,
                  builder: (context, value, _) => value.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: '清空',
                          onPressed: exitSearch,
                          icon: const Icon(Icons.close),
                        ),
                ),
                IconButton.filled(
                  tooltip: '搜索',
                  onPressed: () => _submit(),
                  icon: Icon(
                    Icons.arrow_forward_rounded,
                    size: 21,
                    color: Theme.of(context).colorScheme.onPrimary,
                  ),
                ),
              ],
              onChanged: (value) {
                if (value.isEmpty) {
                  widget.controller.resetResults();
                } else {
                  widget.onSearchStarted?.call();
                }
              },
            ),
          ),
          SizedBox(
            height: MobileStyle.chipHeight(context),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: SearchType.values.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final type = SearchType.values[index];
                return ChoiceChip(
                  label: Text(type.label),
                  selected: type == _type,
                  onSelected: (_) => _onTypeChanged(type),
                );
              },
            ),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: ListenableBuilder(
              listenable: widget.readingProgressController == null
                  ? widget.controller
                  : Listenable.merge([
                      widget.controller,
                      widget.readingProgressController!,
                    ]),
              builder: (context, _) => _buildBody(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final controller = widget.controller;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    switch (controller.status) {
      case SearchStatus.idle:
        final history = controller.history;
        final recentReads =
            widget.readingProgressController?.recent.take(5).toList() ??
            const <ReadingProgress>[];
        final clipboardId = _detectedClipboardId;

        if (clipboardId == null && recentReads.isEmpty && history.isEmpty) {
          return const MobileStatusView(
            icon: Icons.travel_explore,
            message: '搜索作品',
            subtitle: '输入关键词，或用 JM 号直接打开作品',
          );
        }

        final recent = history.take(12).toList(growable: false);
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (clipboardId != null) ...[
              Card(
                color: scheme.primaryContainer,
                child: ListTile(
                  leading:
                      MediaQuery.sizeOf(context).width < 370 ||
                          MediaQuery.textScalerOf(context).scale(14) > 18
                      ? null
                      : Icon(
                          Icons.content_paste_go,
                          color: scheme.onPrimaryContainer,
                        ),
                  title: Text(
                    '检测到剪贴板 JM$clipboardId',
                    style: textTheme.titleSmall?.copyWith(
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  subtitle: Text(
                    '打开作品详情',
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onPrimaryContainer.withValues(alpha: 0.8),
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FilledButton(
                        onPressed: () {
                          final id = clipboardId;
                          setState(() {
                            _dismissedClipboardId = id;
                            _detectedClipboardId = null;
                          });
                          widget.controller.recordAlbumLookup(id);
                          widget.onOpenAlbum(id);
                        },
                        child: const Text('打开'),
                      ),
                      IconButton(
                        tooltip: '关闭提示',
                        onPressed: () {
                          setState(() {
                            _dismissedClipboardId = clipboardId;
                            _detectedClipboardId = null;
                          });
                        },
                        icon: Icon(
                          Icons.close,
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (recentReads.isNotEmpty) ...[
              Text('继续阅读', style: textTheme.titleMedium),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  final cardWidth =
                      constraints.maxWidth *
                      (recentReads.length == 1 ? 1 : .91);
                  final scale = MediaQuery.textScalerOf(context);
                  final height =
                      90 + 2.6 * scale.scale(16) + 1.5 * scale.scale(12);
                  return SizedBox(
                    height: height,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: recentReads.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (context, index) {
                        final entry = recentReads[index];
                        return SizedBox(
                          width: cardWidth.clamp(0, 420).toDouble(),
                          child: _ResumeCard(
                            entry: entry,
                            onTap: () => _resumeProgress(entry),
                          ),
                        );
                      },
                    ),
                  );
                },
              ),
              const SizedBox(height: 20),
            ],
            if (history.isNotEmpty) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '搜索记录',
                      style: textTheme.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: _openHistorySheet,
                    child: const Text('查看全部'),
                  ),
                  TextButton(
                    onPressed: () => _confirmClearHistory(context),
                    child: const Text('清空'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final entry in recent)
                    InputChip(
                      label: Text(entry.compactLabel),
                      onPressed: () => _applyHistoryEntry(entry),
                      onDeleted: () => controller.removeHistoryEntry(entry),
                    ),
                ],
              ),
            ],
          ],
        );
      case SearchStatus.loading:
        return const MobileAlbumSkeleton();
      case SearchStatus.failed:
        return MobileStatusView(
          icon: Icons.error_outline,
          message: controller.errorMessage,
          isError: true,
          action: controller.errorRetryable && controller.lastQuery.isNotEmpty
              ? FilledButton.tonal(
                  onPressed: () => _submit(),
                  child: const Text('重试'),
                )
              : null,
        );
      case SearchStatus.loaded:
        final page = controller.page!;
        if (page.results.isEmpty) {
          return const MobileStatusView(
            icon: Icons.search_off,
            message: '没有找到相关本子',
          );
        }
        return MobileAlbumGrid(
          items: page.results,
          hasMore: controller.hasMore,
          loadingMore: controller.loadingMore,
          loadMoreError: controller.loadMoreError,
          onLoadMore: controller.loadMore,
          onRefresh: () => controller.search(
            controller.lastQuery,
            type: controller.lastType,
            recordHistory: false,
          ),
          onOpenAlbum: (id) =>
              widget.onOpenAlbum(id, heroTag: 'discover_cover_$id'),
          onQuickDownload: widget.onQuickDownload,
          heroTagPrefix: 'discover',
          header: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Text(
              '共 ${page.total} 个结果 · 已加载 ${page.results.length} 项',
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        );
    }
  }
}

class _ResumeCard extends StatelessWidget {
  const _ResumeCard({required this.entry, required this.onTap});
  final ReadingProgress entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fraction = entry.totalPages > 0
        ? ((entry.pageIndex + 1) / entry.totalPages).clamp(0.0, 1.0)
        : null;
    return Card(
      child: Ink(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [scheme.primaryContainer, scheme.surfaceContainerLow],
            stops: const [0, .9],
          ),
        ),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Flexible(
                  flex: 3,
                  child: AspectRatio(
                    aspectRatio: .75,
                    child: JmNetworkImage(
                      url: entry.coverUrl,
                      fit: BoxFit.cover,
                      borderRadius: MobileStyle.cover,
                      placeholderIcon: Icons.menu_book_rounded,
                      semanticLabel: entry.title,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  flex: 6,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        entry.title.isEmpty
                            ? 'JM${entry.albumId}'
                            : entry.title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          height: 1.3,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        entry.summaryLabel,
                        style: theme.textTheme.bodySmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: fraction == null
                                ? const SizedBox.shrink()
                                : LinearProgressIndicator(
                                    value: fraction,
                                    minHeight: 5,
                                    semanticsLabel: '本章进度',
                                  ),
                          ),
                          const SizedBox(width: 10),
                          CircleAvatar(
                            radius: 15,
                            backgroundColor: scheme.primary,
                            child: Icon(
                              Icons.arrow_forward_rounded,
                              size: 18,
                              color: scheme.onPrimary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

IconData _historyEntryIcon(SearchHistoryEntry entry) {
  if (entry.isAlbumId) {
    return Icons.numbers;
  }
  return switch (entry.type) {
    SearchType.site => Icons.history,
    SearchType.work => Icons.menu_book_outlined,
    SearchType.author => Icons.person_outline,
    SearchType.tag => Icons.tag,
  };
}
