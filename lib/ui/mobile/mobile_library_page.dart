import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../features/download/download_controller.dart';
import '../../features/settings/settings_controller.dart';
import '../../infrastructure/jm_direct/local_file_opener.dart';
import '../../infrastructure/jm_direct/local_library.dart';
import 'mobile_comic_reader_page.dart';
import 'mobile_preferences.dart';
import 'mobile_theme.dart';
import 'reading_progress_store.dart';
import 'widgets/mobile_confirm_dialog.dart';
import 'widgets/mobile_status_view.dart';

enum _ReadFilter {
  all('全部'),
  unread('未读'),
  reading('阅读中'),
  finished('已读');

  const _ReadFilter(this.label);
  final String label;
}

// Count each local chapter once, even when multiple folders hold a copy.
double _fraction(LibraryBook book, ReadingProgress? progress) {
  if (progress == null) return 0;
  final lengths = <String, int>{};
  var read = 0;
  var total = 0;
  for (final folder in book.locations) {
    for (final chapter in folder.chapters) {
      if (chapter.photoId.isEmpty) {
        total += chapter.count;
        if (progress.chapterId.isEmpty &&
            progress.outputDir == folder.path &&
            progress.chapterTitle == chapter.title &&
            folder.chapters.where((c) => c.title == chapter.title).length ==
                1) {
          read += (progress.pageIndex + 1).clamp(0, chapter.count);
        }
      } else if ((lengths[chapter.photoId] ?? 0) < chapter.count) {
        lengths[chapter.photoId] = chapter.count;
      }
    }
  }
  for (final entry in lengths.entries) {
    total += entry.value;
    read += ((progress.pageFor(entry.key) ?? -1) + 1).clamp(0, entry.value);
  }
  return total == 0 ? 0 : read / total;
}

class MobileLibraryPage extends StatefulWidget {
  const MobileLibraryPage({
    super.key,
    required this.library,
    required this.settings,
    required this.downloads,
    required this.isActive,
    this.progress,
    this.preferences,
    this.opener = const LocalFileOpener(),
  });
  final LocalLibrary library;
  final SettingsController settings;
  final DownloadController downloads;
  final bool isActive;
  final ReadingProgressController? progress;
  final MobilePreferencesController? preferences;
  final LocalFileOpener opener;

  @override
  State<MobileLibraryPage> createState() => MobileLibraryPageState();
}

class MobileLibraryPageState extends State<MobileLibraryPage> {
  final _search = TextEditingController();
  String? _lastRoot;
  bool _opening = false;
  bool _deleting = false;
  bool _preparing = false;
  bool _selecting = false;
  final _selected = <String>{};

  late bool _grid = widget.preferences?.libraryGrid ?? false;
  late LibrarySort _sort =
      widget.preferences?.librarySort ?? LibrarySort.updated;
  _ReadFilter _filter = _ReadFilter.all;
  List<LibraryBook>? _measured;
  Map<String, int> _sizes = const {};
  bool _measuring = false;

  void _setView({bool? grid, LibrarySort? sort}) {
    setState(() {
      _grid = grid ?? _grid;
      _sort = sort ?? _sort;
    });
    widget.preferences?.setLibraryView(grid: _grid, sort: _sort);
    _checkSizes();
  }

  void _checkSizes() {
    final books = widget.library.books;
    if (_sort != LibrarySort.size ||
        !widget.isActive ||
        widget.library.busy ||
        _measured == books) {
      return;
    }
    _measured = books;
    _measuring = true;
    measureLibraryBytes(books).then((sizes) {
      if (!mounted || _measured != books) return;
      setState(() {
        _measuring = false;
        _sizes = sizes;
      });
    });
  }

  ReadingProgress? _progress(LibraryBook book) =>
      widget.progress?.progressForAlbum(book.albumId);

  bool _matches(LibraryBook book) {
    if (!book.matches(_search.text)) return false;
    if (_filter == _ReadFilter.all) return true;
    final value = _fraction(book, _progress(book));
    return switch (_filter) {
      _ReadFilter.unread => value == 0,
      _ReadFilter.reading => value > 0 && value < 1,
      _ReadFilter.finished => value == 1,
      _ReadFilter.all => true,
    };
  }

  int _compare(LibraryBook a, LibraryBook b) {
    final order = switch (_sort) {
      LibrarySort.updated => 0,
      LibrarySort.read =>
        (_progress(b)?.updatedAt.millisecondsSinceEpoch ?? 0).compareTo(
          _progress(a)?.updatedAt.millisecondsSinceEpoch ?? 0,
        ),
      LibrarySort.title => a.title.toLowerCase().compareTo(
        b.title.toLowerCase(),
      ),
      LibrarySort.size => (_sizes[b.albumId] ?? -1).compareTo(
        _sizes[a.albumId] ?? -1,
      ),
    };
    if (order != 0) return order;
    final date = b.locations.first.updated.compareTo(a.locations.first.updated);
    return date != 0 ? date : a.albumId.compareTo(b.albumId);
  }

  void _clearSelection() {
    _selecting = false;
    _selected.clear();
  }

  bool exitSelection() {
    if (!_selecting) return false;
    if (!_deleting) setState(_clearSelection);
    return true;
  }

  void _toggle(Iterable<LibraryFolder> folders) {
    if (_deleting || _opening || widget.library.busy) return;
    FocusScope.of(context).unfocus();
    final paths = folders.map((folder) => folder.path);
    setState(() {
      _selecting = true;
      if (paths.every(_selected.contains)) {
        _selected.removeAll(paths);
      } else {
        _selected.addAll(paths);
      }
    });
  }

  void _trimSelection() {
    _checkSizes();
    if (_selected.isEmpty) return;
    _selected.retainAll(
      widget.library.books
          .where(_matches)
          .expand((book) => book.locations)
          .map((folder) => folder.path),
    );
  }

  @override
  void initState() {
    super.initState();
    widget.library.addListener(_trimSelection);
    widget.progress?.addListener(_trimSelection);
    _search.addListener(_trimSelection);
    widget.settings.addListener(_checkRoot);
    _checkRoot();
    _checkSizes();
  }

  @override
  void didUpdateWidget(MobileLibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.library != widget.library) {
      oldWidget.library.removeListener(_trimSelection);
      widget.library.addListener(_trimSelection);
      _clearSelection();
    }
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress?.removeListener(_trimSelection);
      widget.progress?.addListener(_trimSelection);
    }
    if (!widget.isActive) _clearSelection();
    if (oldWidget.settings != widget.settings) {
      oldWidget.settings.removeListener(_checkRoot);
      widget.settings.addListener(_checkRoot);
    }
    _checkRoot();
    _checkSizes();
  }

  void _checkRoot() {
    if (widget.isActive && _lastRoot != _root) {
      _clearSelection();
      unawaited(_refresh());
    }
  }

  String get _root => widget.settings.settings?.downloadDir ?? '';

  Future<void> _refresh() {
    _lastRoot = _root;
    return widget.library.refresh(_root, widget.downloads.historyTasks);
  }

  @override
  void dispose() {
    widget.settings.removeListener(_checkRoot);
    widget.library.removeListener(_trimSelection);
    widget.progress?.removeListener(_trimSelection);
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isActive) return const SizedBox.shrink();
    final library = widget.library;
    return ListenableBuilder(
      listenable: Listenable.merge([library, widget.progress, _search]),
      builder: (context, _) {
        final books = library.books.where(_matches).toList()..sort(_compare);
        final grid = _grid && !_selecting;
        final emptyLibrary = _search.text.isEmpty && _filter == _ReadFilter.all;
        final locked = library.busy || _deleting;
        final folders = books.expand((b) => b.locations);
        final targets = _selecting
            ? folders.where((f) => _selected.contains(f.path)).toList()
            : <LibraryFolder>[];
        final count = targets.map((f) => f.albumId).toSet().length;
        final all = targets.isNotEmpty && targets.length == folders.length;
        return Scaffold(
          appBar: _selecting
              ? AppBar(
                  leading: IconButton(
                    tooltip: '退出多选',
                    icon: const Icon(Icons.close),
                    onPressed: _deleting ? null : exitSelection,
                  ),
                  title: Text('已选 $count 部'),
                  actions: [
                    TextButton(
                      onPressed: locked || books.isEmpty
                          ? null
                          : () => _toggle(folders),
                      child: Text(all ? '取消全选' : '全选'),
                    ),
                  ],
                )
              : AppBar(
                  title: const Text('本地书库'),
                  actions: [
                    IconButton(
                      tooltip: _grid ? '列表视图' : '网格视图',
                      onPressed: () => _setView(grid: !_grid),
                      icon: Icon(
                        _grid
                            ? Icons.view_list_outlined
                            : Icons.grid_view_rounded,
                      ),
                    ),
                    IconButton(
                      tooltip: '多选',
                      onPressed: locked ? null : () => _toggle([]),
                      icon: const Icon(Icons.checklist_rounded),
                    ),
                    IconButton(
                      tooltip: '重新扫描书库',
                      onPressed: locked ? null : _refresh,
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                ),
          bottomNavigationBar: !_selecting
              ? null
              : SafeArea(
                  top: false,
                  minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                      foregroundColor: Theme.of(context).colorScheme.onError,
                    ),
                    onPressed: locked || targets.isEmpty
                        ? null
                        : () => _delete(selected: targets),
                    icon: const Icon(Icons.delete_outline),
                    label: Text(
                      targets.length == count
                          ? '删除所选（$count）'
                          : '删除所选（$count 部 · ${targets.length} 个目录）',
                    ),
                  ),
                ),
          body: Column(
            children: [
              if (library.busy ||
                  _preparing ||
                  (_measuring && _sort == LibrarySort.size))
                const LinearProgressIndicator(),
              if (library.warning.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.warning_amber_rounded),
                  title: Text(library.warning),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: TextField(
                  controller: _search,
                  enabled: !_deleting,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除搜索',
                            onPressed: _search.clear,
                            icon: const Icon(Icons.close),
                          ),
                    hintText: '搜索作品名或 JM 号',
                    filled: true,
                    fillColor: Theme.of(
                      context,
                    ).colorScheme.surfaceContainerLow,
                    border: const OutlineInputBorder(
                      borderRadius: MobileStyle.field,
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '共 ${books.length} 部',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ),
                    PopupMenuButton<_ReadFilter>(
                      tooltip: '阅读筛选',
                      initialValue: _filter,
                      enabled: !_deleting,
                      onSelected: (filter) => setState(() {
                        _filter = filter;
                        _trimSelection();
                      }),
                      itemBuilder: (_) => [
                        for (final item in _ReadFilter.values)
                          PopupMenuItem(value: item, child: Text(item.label)),
                      ],
                      child: _ViewOption(
                        icon: Icons.filter_list,
                        label: _filter.label,
                      ),
                    ),
                    PopupMenuButton<LibrarySort>(
                      tooltip: '书库排序',
                      initialValue: _sort,
                      onSelected: (sort) => _setView(sort: sort),
                      itemBuilder: (_) => [
                        for (final item in LibrarySort.values)
                          PopupMenuItem(value: item, child: Text(item.label)),
                      ],
                      child: _ViewOption(icon: Icons.sort, label: _sort.label),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: books.isEmpty
                    ? MobileStatusView(
                        icon: Icons.local_library_outlined,
                        message: library.busy
                            ? '正在整理书库'
                            : emptyLibrary
                            ? '暂无本地作品'
                            : '没有匹配的作品',
                        subtitle: emptyLibrary && !library.busy
                            ? '下载完成后自动入库。已有作品可点右上角重新扫描。'
                            : null,
                      )
                    : RefreshIndicator(
                        onRefresh: () => locked ? Future.value() : _refresh(),
                        child: CustomScrollView(
                          key: PageStorageKey(
                            'local-library-$grid-${_filter.name}-${_sort.name}',
                          ),
                          physics: const AlwaysScrollableScrollPhysics(),
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          slivers: [_bookSliver(books, grid, locked)],
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _bookSliver(List<LibraryBook> books, bool grid, bool locked) {
    final delegate = SliverChildBuilderDelegate((context, i) {
      final book = books[i];
      final selected = book.locations
          .where((f) => _selected.contains(f.path))
          .length;
      final tile = _BookTile(
        book: book,
        grid: grid,
        size: _sort == LibrarySort.size
            ? _formatBytes(_sizes[book.albumId])
            : null,
        onDirectory: () => _open(book, directory: true),
        selecting: _selecting,
        selected: selected == 0
            ? false
            : selected == book.locations.length
            ? true
            : null,
        onLongPress: _selecting || locked
            ? null
            : () => _toggle(book.locations),
        progress: widget.progress?.progressForAlbum(book.albumId),
        onTap: _selecting ? () => _toggle(book.locations) : () => _open(book),
        onDelete: locked ? null : () => _delete(book: book),
      );
      if (!_selecting || book.locations.length < 2) {
        return tile;
      }
      return Column(
        children: [
          tile,
          for (final folder in book.locations)
            CheckboxListTile(
              dense: true,
              title: Text(folder.path),
              value: _selected.contains(folder.path),
              onChanged: locked ? null : (_) => _toggle([folder]),
            ),
        ],
      );
    }, childCount: books.length);
    if (!grid) return SliverList(delegate: delegate);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 190,
          mainAxisExtent: 258 + MediaQuery.textScalerOf(context).scale(14) * 3,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
        ),
        delegate: delegate,
      ),
    );
  }

  String _formatBytes(int? bytes) {
    if (bytes == null) return '大小未知';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).ceil()} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<LibraryFolder?> _pickFolder(
    LibraryBook book, {
    bool deleting = false,
  }) async {
    if (book.locations.length == 1) return book.locations.single;
    return showModalBottomSheet<LibraryFolder>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(title: Text(deleting ? '选择要删除的目录' : '选择本地目录')),
            for (final location in book.locations)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(location.title),
                subtitle: Text(location.path),
                onTap: () => Navigator.pop(sheet, location),
              ),
          ],
        ),
      ),
    );
  }

  bool _sameDirectory(String saved, String selected) {
    if (p.equals(saved, selected)) return true;
    if (!p.isAbsolute(saved)) return false;
    try {
      return p.equals(Directory(saved).resolveSymbolicLinksSync(), selected);
    } on FileSystemException {
      return false;
    }
  }

  bool _hasDownload(String id) =>
      widget.downloads.activeTasks.any((task) => task.albumId == id);

  Future<void> _delete({
    LibraryBook? book,
    List<LibraryFolder>? selected,
  }) async {
    if (_opening || _deleting) return;
    final library = widget.library;
    final progress = widget.progress;
    final messenger = ScaffoldMessenger.of(context);
    void message(String text) {
      if (!mounted) return;
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text(text)));
    }

    setState(() => _deleting = true);
    try {
      FocusScope.of(context).unfocus();
      final batch = selected != null;
      final folders = selected ?? [?await _pickFolder(book!, deleting: true)];
      if (folders.isEmpty || !mounted || !widget.isActive) return;
      setState(() => _preparing = true);
      final plans = <LibraryDeletePlan>[];
      var images = 0, exports = 0, bytes = 0;
      for (final folder in folders) {
        if (_hasDownload(folder.albumId)) {
          message('JM${folder.albumId} 正在下载或排队，请等待任务结束或取消勾选');
          return;
        }
        try {
          final plan = await library.previewDelete(folder);
          plans.add(plan);
          images += plan.images;
          exports += plan.exports;
          bytes += plan.bytes;
        } on LibraryDeleteException catch (error) {
          throw LibraryDeleteException(
            'JM${folder.albumId} · ${error.message}',
          );
        }
        if (!mounted || !widget.isActive || (batch && !_selecting)) return;
      }
      setState(() => _preparing = false);
      final size = _formatBytes(bytes);
      final count = folders.map((f) => f.albumId).toSet().length;
      final details = folders
          .map((f) => '《${f.title}》 · JM${f.albumId}\n${f.path}')
          .join('\n\n');
      final confirmed = await showMobileConfirmDialog(
        context,
        title: batch ? '删除所选的 $count 部作品？' : '删除本地作品？',
        content:
            '将永久删除 ${folders.length} 个目录中的 $images 张图片、$exports 个 PDF 或 ZIP 文件及章节清单（约 $size）。\n\n'
            '仅移除所选目录的阅读进度，保留下载历史和其他副本。此操作无法撤销。\n\n$details',
        confirmLabel: '永久删除',
        destructive: true,
      );
      if (!confirmed ||
          !mounted ||
          !widget.isActive ||
          (batch && !_selecting)) {
        return;
      }

      // Resolve storage aliases before deletion, then protect newer progress.
      final saved = <LibraryFolder, ReadingProgress>{};
      for (final folder in folders) {
        if (_hasDownload(folder.albumId)) {
          message('JM${folder.albumId} 正在下载或排队，未执行删除');
          return;
        }
        final entry = progress?.progressForAlbum(folder.albumId);
        if (entry != null && _sameDirectory(entry.outputDir, folder.path)) {
          saved[folder] = entry;
        }
      }
      final failures = await library.deleteBatch(plans);
      if (mounted && batch && failures.isEmpty) setState(_clearSelection);
      await progress?.removeMany({
        for (final entry in saved.entries)
          if (!failures.containsKey(entry.key) &&
              identical(
                progress.progressForAlbum(entry.key.albumId),
                entry.value,
              ))
            entry.key.albumId,
      });
      if (!mounted) return;
      if (failures.isEmpty) {
        message(
          batch ? '已删除本地文件（$count 部 · ${folders.length} 个目录）' : '已删除所选目录中的本地作品',
        );
      } else {
        final first = failures.entries.first;
        final summary = batch
            ? '成功 ${plans.length - failures.length} 个目录，失败 ${failures.length} 个。'
            : '';
        message('${summary}JM${first.key.albumId} · ${first.value.message}');
        await _refresh();
      }
    } on LibraryDeleteException catch (error) {
      message(error.message);
      if (mounted) await _refresh();
    } on FileSystemException {
      message('无法读取作品文件，请检查目录权限');
      if (mounted) await _refresh();
    } finally {
      if (mounted) {
        setState(() {
          _preparing = false;
          _deleting = false;
        });
      }
    }
  }

  Future<void> _open(LibraryBook book, {bool directory = false}) async {
    if (_opening || _deleting) return;
    _opening = true;
    try {
      FocusScope.of(context).unfocus();
      final folder = await _pickFolder(book);
      if (folder == null || !mounted) return;
      final scan = await LocalAlbumFiles.scan(folder.path);
      if (!mounted) return;
      if (scan.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              scan.incompleteChapters > 0 ? '章节文件不完整，请重新下载' : '文件已移动或删除，正在更新书库',
            ),
          ),
        );
        await _refresh();
        return;
      }
      if (scan.incompleteChapters != folder.incomplete ||
          scan.chapters.length != folder.chapters.length ||
          scan.packageFiles.length != folder.packages.length) {
        unawaited(_refresh());
      }
      final progress = widget.progress?.progressForAlbum(folder.albumId);
      final resume = progress?.findChapter(scan.chapters) ?? -1;
      final direct =
          !directory &&
          resume >= 0 &&
          (progress!.chapterId.isNotEmpty ||
              p.equals(progress.outputDir, folder.path));
      final selected = direct
          ? resume
          : await showModalBottomSheet<Object>(
              context: context,
              isScrollControlled: true,
              showDragHandle: true,
              builder: (sheet) => SafeArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(sheet).height * .74,
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount:
                        1 + scan.chapters.length + scan.packageFiles.length,
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                folder.title,
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                              Text(
                                'JM${folder.albumId} · ${scan.chapters.length} 章 · ${scan.packageFiles.length} 个导出文件',
                              ),
                              if (scan.incompleteChapters > 0)
                                Text('已跳过 ${scan.incompleteChapters} 个不完整章节'),
                              if (scan.chapters.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: FilledButton.icon(
                                    icon: const Icon(Icons.menu_book_outlined),
                                    onPressed: () => Navigator.pop(
                                      sheet,
                                      resume < 0 ? 0 : resume,
                                    ),
                                    label: Text(
                                      resume < 0
                                          ? '开始阅读'
                                          : '继续阅读 · ${progress!.summaryLabel}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        );
                      }
                      final index = i - 1;
                      if (index < scan.chapters.length) {
                        final chapter = scan.chapters[index];
                        return ListTile(
                          selected: index == resume,
                          title: Text(chapter.title),
                          subtitle: Text('${chapter.imageFiles.length} 页'),
                          trailing: IconButton(
                            tooltip: '章节文件清单',
                            icon: const Icon(Icons.list_alt_outlined),
                            onPressed: () => _showPages(chapter),
                          ),
                          onTap: () => Navigator.pop(sheet, index),
                        );
                      }
                      final file =
                          scan.packageFiles[index - scan.chapters.length];
                      final pdf =
                          p.extension(file.path).toLowerCase() == '.pdf';
                      return ListTile(
                        leading: Icon(
                          pdf
                              ? Icons.picture_as_pdf_outlined
                              : Icons.folder_zip_outlined,
                        ),
                        title: Text(p.basename(file.path)),
                        trailing: const Icon(Icons.open_in_new),
                        onTap: () => Navigator.pop(sheet, file),
                      );
                    },
                  ),
                ),
              ),
            );
      if (!mounted || selected == null) return;
      if (selected is File) {
        final pdf = p.extension(selected.path).toLowerCase() == '.pdf';
        final ok = await widget.opener.openFile(
          selected.path,
          mimeType: pdf ? 'application/pdf' : 'application/zip',
        );
        if (!ok && mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('无法打开文件，请检查文件和外部阅读应用')));
        }
        return;
      }
      final index = selected as int;
      final page = index == resume
          ? progress!.pageIndex
          : progress?.pageFor(scan.chapters[index].photoId) ?? 0;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MobileComicReaderPage(
            title: folder.title,
            albumId: folder.albumId,
            chapters: scan.chapters,
            outputDir: folder.path,
            initialChapterIndex: index,
            initialPageIndex: page,
            fileOpener: widget.opener,
            preferencesController: widget.preferences,
            progressController: widget.progress,
          ),
        ),
      );
    } finally {
      _opening = false;
    }
  }

  void _showPages(LocalComicChapter chapter) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: ListView.builder(
          itemCount: chapter.imageFiles.length + 1,
          itemBuilder: (_, i) => i == 0
              ? ListTile(
                  title: Text('${chapter.title} · 文件清单'),
                  subtitle: SelectableText(
                    chapter.imageFiles.first.parent.path,
                  ),
                )
              : ListTile(
                  dense: true,
                  leading: Text('$i'),
                  title: Text(p.basename(chapter.imageFiles[i - 1].path)),
                ),
        ),
      ),
    );
  }
}

class _ViewOption extends StatelessWidget {
  const _ViewOption({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: SizedBox(
      height: 48,
      child: Row(
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 4),
          Text(label, style: Theme.of(context).textTheme.labelLarge),
        ],
      ),
    ),
  );
}

class _BookTile extends StatelessWidget {
  const _BookTile({
    required this.grid,
    required this.onDirectory,
    required this.size,
    required this.book,
    required this.progress,
    required this.onTap,
    required this.onDelete,
    required this.selecting,
    required this.selected,
    required this.onLongPress,
  });
  final LibraryBook book;
  final bool grid;
  final String? size;
  final VoidCallback onDirectory;
  final ReadingProgress? progress;
  final VoidCallback onTap;
  final VoidCallback? onDelete;
  final bool selecting;
  final bool? selected;
  final VoidCallback? onLongPress;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cover = book.thumbnail;
    final folder = book.locations.first;
    final info = [
      ?size,
      'JM${book.albumId}',
      if (book.locations.length > 1)
        '${book.locations.length} 个目录'
      else ...[
        if (folder.chapters.isNotEmpty)
          '${folder.chapters.length} 章 · ${folder.pages} 页',
        if (folder.packages.isNotEmpty) '${folder.packages.length} 个导出文件',
        if (folder.incomplete > 0) '${folder.incomplete} 章不完整',
      ],
    ];
    final scheme = theme.colorScheme;
    final placeholder = Center(
      child: Icon(Icons.auto_stories_rounded, color: scheme.onPrimaryContainer),
    );
    final fraction = _fraction(book, progress);
    final coverImage = ClipRRect(
      borderRadius: MobileStyle.cover,
      child: ColoredBox(
        color: scheme.primaryContainer,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (cover == null)
              placeholder
            else
              Image.file(
                File(cover),
                fit: BoxFit.cover,
                cacheWidth: grid ? 420 : 192,
                errorBuilder: (_, _, _) => placeholder,
              ),
            if (grid && fraction > 0)
              Positioned(
                right: 7,
                bottom: 10,
                child: DecoratedBox(
                  decoration: const BoxDecoration(
                    color: Color(0xCC0D1B2B),
                    borderRadius: MobileStyle.cover,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    child: Text(
                      '${(fraction * 100).floor()}%',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            if (fraction > 0)
              Align(
                alignment: Alignment.bottomCenter,
                child: LinearProgressIndicator(
                  value: fraction,
                  minHeight: 4,
                  backgroundColor: scheme.surfaceContainerHighest,
                  color: scheme.primary,
                  semanticsLabel: '本地阅读进度',
                ),
              ),
          ],
        ),
      ),
    );
    final compact =
        !grid &&
        (MediaQuery.sizeOf(context).width < 370 ||
            MediaQuery.textScalerOf(context).scale(14) > 18);
    final actions = Flex(
      direction: compact ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: '章节目录',
          onPressed: onDirectory,
          icon: Icon(
            Icons.format_list_bulleted_rounded,
            size: 21,
            color: scheme.onSurfaceVariant,
          ),
        ),
        PopupMenuButton<String>(
          tooltip: '作品操作',
          icon: Icon(
            Icons.more_horiz_rounded,
            size: 21,
            color: scheme.onSurfaceVariant,
          ),
          enabled: onDelete != null,
          onSelected: (_) => onDelete?.call(),
          itemBuilder: (_) => [
            PopupMenuItem(
              value: 'delete',
              child: Text(
                '删除本地作品',
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          ],
        ),
      ],
    );
    if (grid) {
      return InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: MobileStyle.cover,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: coverImage),
            const SizedBox(height: 6),
            Text(
              book.title,
              style: theme.textTheme.titleSmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              size ??
                  (fraction > 0
                      ? progress!.summaryLabel
                      : info.skip(1).join(' · ')),
              style: theme.textTheme.bodySmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Align(alignment: Alignment.centerRight, child: actions),
          ],
        ),
      );
    }
    return Card(
      color: selected == true && selecting
          ? scheme.primaryContainer
          : scheme.surfaceContainerLow,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
          child: Row(
            children: [
              SizedBox(width: 64, height: 88, child: coverImage),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book.title,
                      style: theme.textTheme.titleMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      info.join(' · '),
                      style: theme.textTheme.bodySmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (progress != null && fraction > 0)
                      Text(
                        '读到 ${progress!.summaryLabel}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                  ],
                ),
              ),
              if (selecting)
                Checkbox(
                  tristate: true,
                  value: selected,
                  onChanged: (_) => onTap(),
                )
              else
                actions,
            ],
          ),
        ),
      ),
    );
  }
}
