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
import 'reading_progress_store.dart';
import 'widgets/mobile_confirm_dialog.dart';
import 'widgets/mobile_status_view.dart';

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
    if (_selected.isEmpty) return;
    _selected.retainAll(
      widget.library.books
          .where((book) => book.matches(_search.text))
          .expand((book) => book.locations)
          .map((folder) => folder.path),
    );
  }

  @override
  void initState() {
    super.initState();
    widget.library.addListener(_trimSelection);
    _search.addListener(_trimSelection);
    widget.settings.addListener(_checkRoot);
    _checkRoot();
  }

  @override
  void didUpdateWidget(MobileLibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.library != widget.library) {
      oldWidget.library.removeListener(_trimSelection);
      widget.library.addListener(_trimSelection);
      _clearSelection();
    }
    if (!widget.isActive) _clearSelection();
    if (oldWidget.settings != widget.settings) {
      oldWidget.settings.removeListener(_checkRoot);
      widget.settings.addListener(_checkRoot);
    }
    _checkRoot();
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
        final books = library.books
            .where((b) => b.matches(_search.text))
            .toList();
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
              if (library.busy || _preparing) const LinearProgressIndicator(),
              if (library.warning.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.warning_amber_rounded),
                  title: Text(library.warning),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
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
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(28),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: books.isEmpty
                    ? MobileStatusView(
                        icon: Icons.local_library_outlined,
                        message: library.busy
                            ? '正在整理书库'
                            : _search.text.isEmpty
                            ? '暂无本地作品'
                            : '没有匹配的作品',
                        subtitle: _search.text.isEmpty && !library.busy
                            ? '下载完成后自动入库。已有作品可点右上角重新扫描。'
                            : null,
                      )
                    : RefreshIndicator(
                        onRefresh: () => locked ? Future.value() : _refresh(),
                        child: ListView.builder(
                          key: const PageStorageKey('local-library'),
                          physics: const AlwaysScrollableScrollPhysics(),
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          itemCount: books.length + 1,
                          itemBuilder: (context, i) {
                            if (i == 0) {
                              return Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  0,
                                  20,
                                  8,
                                ),
                                child: Text(
                                  '共 ${books.length} 部 · 最近更新',
                                  style: Theme.of(context).textTheme.labelLarge,
                                ),
                              );
                            }
                            final book = books[i - 1];
                            final selected = book.locations
                                .where((f) => _selected.contains(f.path))
                                .length;
                            final tile = _BookTile(
                              book: book,
                              selecting: _selecting,
                              selected: selected == 0
                                  ? false
                                  : selected == book.locations.length
                                  ? true
                                  : null,
                              onLongPress: _selecting || locked
                                  ? null
                                  : () => _toggle(book.locations),
                              progress: widget.progress?.progressForAlbum(
                                book.albumId,
                              ),
                              onTap: _selecting
                                  ? () => _toggle(book.locations)
                                  : () => _open(book),
                              onDelete: locked
                                  ? null
                                  : () => _delete(book: book),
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
                                    onChanged: locked
                                        ? null
                                        : (_) => _toggle([folder]),
                                  ),
                              ],
                            );
                          },
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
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
      final size = bytes < 1024 * 1024
          ? '${(bytes / 1024).ceil()} KB'
          : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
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

  Future<void> _open(LibraryBook book) async {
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
      final selected = await showModalBottomSheet<Object>(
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
              itemCount: 1 + scan.chapters.length + scan.packageFiles.length,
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
                              onPressed: () =>
                                  Navigator.pop(sheet, resume < 0 ? 0 : resume),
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
                final file = scan.packageFiles[index - scan.chapters.length];
                final pdf = p.extension(file.path).toLowerCase() == '.pdf';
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

class _BookTile extends StatelessWidget {
  const _BookTile({
    required this.book,
    required this.progress,
    required this.onTap,
    required this.onDelete,
    required this.selecting,
    required this.selected,
    required this.onLongPress,
  });
  final LibraryBook book;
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
    const placeholder = Center(child: Icon(Icons.auto_stories_outlined));
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: ColoredBox(
                color: theme.colorScheme.surfaceContainerHighest,
                child: SizedBox(
                  width: 64,
                  height: 88,
                  child: cover == null
                      ? placeholder
                      : Image.file(
                          File(cover),
                          fit: BoxFit.cover,
                          cacheWidth: 192,
                          errorBuilder: (_, _, _) => placeholder,
                        ),
                ),
              ),
            ),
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
                  Text(info.join(' · '), style: theme.textTheme.bodySmall),
                  if (progress != null)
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
              IconButton(
                tooltip: '删除本地作品',
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline),
              ),
          ],
        ),
      ),
    );
  }
}
