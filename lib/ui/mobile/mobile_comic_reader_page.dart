import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../infrastructure/jm_direct/local_file_opener.dart';
import 'mobile_preferences.dart';
import 'reading_progress_store.dart';

/// Ask before opening an ambiguous legacy folder. Its old numeric index
/// may now point at another chapter.
Future<int?> chooseLocalChapter(
  BuildContext context,
  List<LocalComicChapter> chapters,
) => showModalBottomSheet<int>(
  context: context,
  builder: (sheet) => SafeArea(
    child: ListView.builder(
      shrinkWrap: true,
      itemCount: chapters.length + 1,
      itemBuilder: (_, i) {
        if (i == 0) return const ListTile(title: Text('无法确认原章节，请选择本地章节'));
        final chapter = chapters[i - 1];
        return ListTile(
          title: Text(chapter.title),
          subtitle: Text(
            chapter.imageFiles.first.parent.uri.pathSegments
                .where((part) => part.isNotEmpty)
                .last,
          ),
          onTap: () => Navigator.pop(sheet, i - 1),
        );
      },
    ),
  ),
);

/// 本地已下载图片章节的内置漫画阅读器：
/// 支持条漫/翻页双模式、降采样与相邻页预加载、缩放与滚动手势解耦、
/// 精确页码定位、沉浸模式、进度记忆以及阅读设置面板。
class MobileComicReaderPage extends StatefulWidget {
  const MobileComicReaderPage({
    super.key,
    required this.title,
    required this.chapters,
    required this.outputDir,
    this.albumId = '',
    this.coverUrl = '',
    this.outputEntries = const [],
    this.imageFormat = '',
    this.fileOpener = const LocalFileOpener(),
    this.initialChapterIndex = 0,
    this.initialPageIndex = 0,
    this.preferencesController,
    this.progressController,
  });

  final String title;
  final List<LocalComicChapter> chapters;
  final String outputDir;
  final String albumId;
  final String coverUrl;
  final List<String> outputEntries;
  final String imageFormat;
  final LocalFileOpener fileOpener;
  final int initialChapterIndex;
  final int initialPageIndex;
  final MobilePreferencesController? preferencesController;
  final ReadingProgressController? progressController;

  @override
  State<MobileComicReaderPage> createState() => _MobileComicReaderPageState();
}

class _MobileComicReaderPageState extends State<MobileComicReaderPage> {
  final ItemScrollController _itemScrollController = ItemScrollController();
  final ItemPositionsListener _itemPositionsListener =
      ItemPositionsListener.create();
  final TransformationController _verticalTransformController =
      TransformationController();
  PageController? _pageController;

  late int _chapterIndex = widget.initialChapterIndex.clamp(
    0,
    widget.chapters.isEmpty ? 0 : widget.chapters.length - 1,
  );
  late int _currentPage = _clampInitialPage();
  bool _showOverlay = true;
  bool _isZoomed = false;
  bool _acceptReaderTaps = true;
  bool _userScrolling = false;
  bool _pendingScroll = false;
  TapDownDetails? _doubleTapDetails;
  double? _sliderDragValue;

  late ReaderMode _mode =
      widget.preferencesController?.readerMode ?? ReaderMode.vertical;
  late bool _tapToTurn = widget.preferencesController?.readerTapToTurn ?? true;
  late bool _keepScreenOn =
      widget.preferencesController?.readerKeepScreenOn ?? false;
  late ReaderBackground _background =
      widget.preferencesController?.readerBackground ?? ReaderBackground.black;

  int _lastPrecachedChapter = -1;
  int _lastPrecachedPage = -1;

  LocalComicChapter get _chapter => widget.chapters[_chapterIndex];

  int _clampInitialPage() {
    if (widget.chapters.isEmpty) {
      return 1;
    }
    final count = widget.chapters[_chapterIndex].imageFiles.length;
    if (count <= 0) {
      return 1;
    }
    return (widget.initialPageIndex + 1).clamp(1, count);
  }

  @override
  void initState() {
    super.initState();
    _itemPositionsListener.itemPositions.addListener(_onItemPositionsChanged);
    _verticalTransformController.addListener(_onVerticalTransformChanged);
    _pageController = PageController(initialPage: _currentPage - 1);
    _applySystemUi();
    _syncWakelock();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _recordProgress();
        _precacheAround();
      }
    });
  }

  @override
  void dispose() {
    _itemPositionsListener.itemPositions.removeListener(
      _onItemPositionsChanged,
    );
    _verticalTransformController.removeListener(_onVerticalTransformChanged);
    _verticalTransformController.dispose();
    _pageController?.dispose();
    unawaited(widget.progressController?.flush());
    if (Platform.isAndroid) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    if (_keepScreenOn) {
      unawaited(_setWakelock(false));
    }
    super.dispose();
  }

  void _applySystemUi() {
    if (!Platform.isAndroid) {
      return;
    }
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        _showOverlay ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky,
      ),
    );
  }

  void _syncWakelock() {
    if (_keepScreenOn) {
      unawaited(_setWakelock(true));
    }
  }

  Future<void> _setWakelock(bool enable) async {
    try {
      await WakelockPlus.toggle(enable: enable);
    } catch (_) {
      // 测试或不支持平台忽略。
    }
  }

  void _onVerticalTransformChanged() {
    final scale = _verticalTransformController.value.getMaxScaleOnAxis();
    final zoomed = scale > 1.02;
    if (zoomed != _isZoomed && mounted) {
      setState(() => _isZoomed = zoomed);
    }
  }

  // Positions also change when an image decodes or the viewport resizes.
  // Consume only positions following user motion (including a fling). The
  // last update can arrive after the idle notification in the same frame.
  bool _onVerticalScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification) {
      _userScrolling = notification.direction != ScrollDirection.idle;
    } else if (notification is ScrollUpdateNotification &&
        (_userScrolling || notification.dragDetails != null) &&
        (notification.scrollDelta ?? 0) != 0) {
      _pendingScroll = true;
    }
    return false;
  }

  void _resetVerticalScroll() {
    _userScrolling = false;
    _pendingScroll = false;
  }

  void _onItemPositionsChanged() {
    if (!_pendingScroll ||
        _mode != ReaderMode.vertical ||
        _chapter.imageFiles.isEmpty) {
      return;
    }
    final positions = _itemPositionsListener.itemPositions.value;
    if (positions.isEmpty) {
      return;
    }
    _pendingScroll = false;
    ItemPosition? best;
    var bestDistance = double.infinity;
    var allAboveCenter = true;
    ItemPosition? earliest;
    for (final pos in positions) {
      if (earliest == null || pos.index < earliest.index) {
        earliest = pos;
      }
      if (pos.itemTrailingEdge >= 0.5) {
        allAboveCenter = false;
      }
      if (pos.itemLeadingEdge <= 0.5 && pos.itemTrailingEdge >= 0.5) {
        best = pos;
        break;
      }
      final center = (pos.itemLeadingEdge + pos.itemTrailingEdge) / 2;
      final dist = (center - 0.5).abs();
      if (dist < bestDistance) {
        bestDistance = dist;
        best = pos;
      }
    }
    if (allAboveCenter && earliest != null && earliest.index == 0) {
      best = earliest;
    }
    if (best == null) {
      return;
    }
    final nextPage = (best.index + 1).clamp(1, _chapter.imageFiles.length);
    if (nextPage != _currentPage) {
      setState(() => _currentPage = nextPage);
      _recordProgress();
      _precacheAround();
    }
  }

  void _recordProgress() {
    final controller = widget.progressController;
    final albumId = widget.albumId.trim();
    if (controller == null || albumId.isEmpty || widget.chapters.isEmpty) {
      return;
    }
    final images = _chapter.imageFiles;
    if (images.isEmpty) {
      return;
    }
    controller.record(
      ReadingProgress(
        albumId: albumId,
        title: widget.title,
        coverUrl: widget.coverUrl,
        outputDir: widget.outputDir,
        outputEntries: widget.outputEntries,
        imageFormat: widget.imageFormat,
        photoId: _chapter.photoId,
        chapterIndex: _chapterIndex,
        chapterTitle: _chapter.title,
        pageIndex: (_currentPage - 1).clamp(0, images.length - 1),
        totalPages: images.length,
        updatedAt: DateTime.now(),
      ),
    );
  }

  int _decodeTargetWidth(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return (width * dpr).round().clamp(360, 1440);
  }

  void _precacheAround() {
    if (!mounted || widget.chapters.isEmpty) {
      return;
    }
    final images = _chapter.imageFiles;
    if (images.isEmpty) {
      return;
    }
    if (_lastPrecachedChapter == _chapterIndex &&
        _lastPrecachedPage == _currentPage) {
      return;
    }
    _lastPrecachedChapter = _chapterIndex;
    _lastPrecachedPage = _currentPage;
    final targetWidth = _decodeTargetWidth(context);
    final currentIdx = _currentPage - 1;
    for (final offset in const [-1, 1, 2]) {
      final idx = currentIdx + offset;
      if (idx < 0 || idx >= images.length) {
        continue;
      }
      final provider = ResizeImage.resizeIfNeeded(
        targetWidth,
        null,
        FileImage(images[idx]),
      );
      unawaited(precacheImage(provider, context).catchError((Object _) {}));
    }
  }

  void _toggleOverlay() {
    setState(() => _showOverlay = !_showOverlay);
    _applySystemUi();
  }

  void _jumpToPage(int pageOneBased) {
    final images = _chapter.imageFiles;
    if (images.isEmpty) {
      return;
    }
    _resetVerticalScroll();
    final target = pageOneBased.clamp(1, images.length);
    setState(() => _currentPage = target);
    if (_mode == ReaderMode.vertical) {
      if (_itemScrollController.isAttached) {
        _itemScrollController.jumpTo(index: target - 1);
      }
    } else {
      final controller = _pageController;
      if (controller != null && controller.hasClients) {
        controller.jumpToPage(target - 1);
      }
    }
    _recordProgress();
    _precacheAround();
  }

  void _nextPage() {
    final images = _chapter.imageFiles;
    if (images.isEmpty) {
      return;
    }
    if (_currentPage < images.length) {
      if (_mode == ReaderMode.paged &&
          _pageController != null &&
          _pageController!.hasClients) {
        _pageController!.nextPage(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      } else {
        _jumpToPage(_currentPage + 1);
      }
    } else if (_chapterIndex < widget.chapters.length - 1) {
      _switchChapter(_chapterIndex + 1);
    }
  }

  void _previousPage() {
    if (_currentPage > 1) {
      if (_mode == ReaderMode.paged &&
          _pageController != null &&
          _pageController!.hasClients) {
        _pageController!.previousPage(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      } else {
        _jumpToPage(_currentPage - 1);
      }
    } else if (_chapterIndex > 0) {
      _switchChapter(_chapterIndex - 1);
    }
  }

  void _handleDoubleTap() {
    if (_mode != ReaderMode.vertical) {
      return;
    }
    if (_verticalTransformController.value != Matrix4.identity()) {
      _verticalTransformController.value = Matrix4.identity();
      return;
    }
    final pos = _doubleTapDetails?.localPosition ?? Offset.zero;
    const scale = 2.2;
    final matrix = Matrix4.identity()
      ..translateByDouble(-pos.dx * (scale - 1), -pos.dy * (scale - 1), 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
    _verticalTransformController.value = matrix;
  }

  @override
  void deactivate() {
    // The double-tap recognizer may release a pending single tap on teardown.
    _acceptReaderTaps = false;
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _acceptReaderTaps = true;
  }

  void _handleTapUp(TapUpDetails details, double viewportWidth) {
    if (!_acceptReaderTaps) return;
    if (_isZoomed || !_tapToTurn) {
      _toggleOverlay();
      return;
    }
    final x = details.localPosition.dx;
    if (x < viewportWidth * 0.3) {
      _previousPage();
    } else if (x > viewportWidth * 0.7) {
      _nextPage();
    } else {
      _toggleOverlay();
    }
  }

  void _switchChapter(int index) {
    if (index < 0 || index >= widget.chapters.length) {
      return;
    }
    final chapter = widget.chapters[index];
    final saved = widget.progressController
        ?.progressForAlbum(widget.albumId)
        ?.pageFor(chapter.photoId);
    final target = (saved ?? 0).clamp(0, chapter.imageFiles.length - 1);
    _resetVerticalScroll();
    _verticalTransformController.value = Matrix4.identity();
    _pageController?.dispose();
    _pageController = PageController(initialPage: target);
    setState(() {
      _isZoomed = false;
      _chapterIndex = index;
      _currentPage = target + 1;
      _sliderDragValue = null;
    });
    _recordProgress();
    _precacheAround();
  }

  void _setMode(ReaderMode mode) {
    if (_mode == mode) {
      return;
    }
    _verticalTransformController.value = Matrix4.identity();
    _resetVerticalScroll();
    final pageIdx = (_currentPage - 1).clamp(
      0,
      _chapter.imageFiles.isEmpty ? 0 : _chapter.imageFiles.length - 1,
    );
    _pageController?.dispose();
    _pageController = PageController(initialPage: pageIdx);
    setState(() {
      _mode = mode;
      _isZoomed = false;
    });
    widget.preferencesController?.setReaderMode(mode);
    if (mode == ReaderMode.vertical) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _itemScrollController.isAttached) {
          _itemScrollController.jumpTo(index: pageIdx);
        }
      });
    }
  }

  Future<void> _pickChapter() async {
    final selected = await showModalBottomSheet<int>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: widget.chapters.length,
          itemBuilder: (context, index) {
            final ch = widget.chapters[index];
            return ListTile(
              selected: index == _chapterIndex,
              leading: Text('${index + 1}'.padLeft(2, '0')),
              title: Text(ch.title),
              trailing: Text('${ch.imageFiles.length} 页'),
              onTap: () => Navigator.of(sheetContext).pop(index),
            );
          },
        ),
      ),
    );
    if (selected != null && mounted) {
      _switchChapter(selected);
    }
  }

  Future<void> _openSettingsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '阅读设置',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 16),
                    Text('阅读模式', style: Theme.of(context).textTheme.labelLarge),
                    const SizedBox(height: 8),
                    SegmentedButton<ReaderMode>(
                      segments: [
                        for (final mode in ReaderMode.values)
                          ButtonSegment(value: mode, label: Text(mode.label)),
                      ],
                      selected: {_mode},
                      onSelectionChanged: (s) {
                        _setMode(s.first);
                        setSheetState(() {});
                      },
                    ),
                    const SizedBox(height: 16),
                    Text('背景色调', style: Theme.of(context).textTheme.labelLarge),
                    const SizedBox(height: 8),
                    SegmentedButton<ReaderBackground>(
                      segments: [
                        for (final bg in ReaderBackground.values)
                          ButtonSegment(value: bg, label: Text(bg.label)),
                      ],
                      selected: {_background},
                      onSelectionChanged: (s) {
                        final next = s.first;
                        setState(() => _background = next);
                        widget.preferencesController?.setReaderBackground(next);
                        setSheetState(() {});
                      },
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('点击屏幕左右边缘翻页'),
                      value: _tapToTurn,
                      onChanged: (v) {
                        setState(() => _tapToTurn = v);
                        widget.preferencesController?.setReaderTapToTurn(v);
                        setSheetState(() {});
                      },
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('阅读时保持屏幕常亮'),
                      value: _keepScreenOn,
                      onChanged: (v) {
                        setState(() => _keepScreenOn = v);
                        widget.preferencesController?.setReaderKeepScreenOn(v);
                        unawaited(_setWakelock(v));
                        setSheetState(() {});
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _openInFileManager() async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await widget.fileOpener.openDirectory(widget.outputDir);
    if (!ok && mounted) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('无法直接打开目录：${widget.outputDir}'),
          action: SnackBarAction(
            label: '复制路径',
            onPressed: () =>
                Clipboard.setData(ClipboardData(text: widget.outputDir)),
          ),
        ),
      );
    }
  }

  Future<void> _openCurrentImageExternally() async {
    if (_chapter.imageFiles.isEmpty) {
      return;
    }
    final idx = (_currentPage - 1).clamp(0, _chapter.imageFiles.length - 1);
    final file = _chapter.imageFiles[idx];
    final messenger = ScaffoldMessenger.of(context);
    final ok = await widget.fileOpener.openFile(file.path);
    if (!ok && mounted) {
      messenger.showSnackBar(const SnackBar(content: Text('未找到可打开此图片的外部应用')));
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.audioVolumeDown) {
      _nextPage();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.audioVolumeUp) {
      _previousPage();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.chapters.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: const Center(child: Text('暂无可阅读的图片')),
      );
    }

    final images = _chapter.imageFiles;
    final hasPrev = _chapterIndex > 0;
    final hasNext = _chapterIndex < widget.chapters.length - 1;
    final targetWidth = _decodeTargetWidth(context);
    final viewportWidth = MediaQuery.sizeOf(context).width;
    const toolbar = Color(0xE6111E2D);
    final textScale = MediaQuery.textScalerOf(context);
    final buttonStyle = TextButton.styleFrom(
      foregroundColor: Colors.white,
      disabledForegroundColor: Colors.white54,
      padding: const EdgeInsets.symmetric(horizontal: 6),
    );
    final sliderValue = (_sliderDragValue ?? _currentPage.toDouble()).clamp(
      1.0,
      images.isEmpty ? 1.0 : images.length.toDouble(),
    );

    return Focus(
      autofocus: true,
      onKeyEvent: _onKeyEvent,
      child: Scaffold(
        backgroundColor: _background.color,
        body: Stack(
          children: [
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onDoubleTapDown: (details) => _doubleTapDetails = details,
              onDoubleTap: _handleDoubleTap,
              onTapUp: (details) => _handleTapUp(details, viewportWidth),
              child: _mode == ReaderMode.vertical
                  ? _buildVerticalReader(context, images, targetWidth)
                  : _buildPagedReader(context, images, targetWidth),
            ),
            if (_showOverlay)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: AppBar(
                  backgroundColor: toolbar,
                  systemOverlayStyle: SystemUiOverlayStyle.light,
                  toolbarHeight:
                      (textScale.scale(16) + textScale.scale(12)) * 1.45 + 18,
                  titleSpacing: 0,
                  foregroundColor: Colors.white,
                  title: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          color: Colors.white,
                        ),
                      ),
                      if (widget.chapters.length > 1)
                        Text(
                          _chapter.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.white70,
                          ),
                        ),
                    ],
                  ),
                  actions: [
                    if (widget.chapters.length > 1)
                      IconButton(
                        tooltip: '切换章节',
                        onPressed: _pickChapter,
                        icon: const Icon(Icons.list_alt_outlined),
                      ),
                    IconButton(
                      tooltip: '阅读设置',
                      onPressed: _openSettingsSheet,
                      icon: const Icon(Icons.tune),
                    ),
                    PopupMenuButton<String>(
                      tooltip: '更多操作',
                      onSelected: (action) {
                        if (action == 'image') {
                          _openCurrentImageExternally();
                        } else {
                          _openInFileManager();
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'image',
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.open_in_new),
                            title: Text('外部打开当前页'),
                          ),
                        ),
                        PopupMenuItem(
                          value: 'folder',
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.folder_open_outlined),
                            title: Text('在文件管理器中打开'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            if (_showOverlay)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  color: toolbar,
                  padding: EdgeInsets.fromLTRB(
                    12,
                    4,
                    12,
                    MediaQuery.paddingOf(context).bottom + 8,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (images.length > 1)
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            activeTrackColor: const Color(0xFF85D4FF),
                            inactiveTrackColor: Colors.white24,
                            thumbColor: const Color(0xFFBDE8FF),
                          ),
                          child: Slider(
                            value: sliderValue,
                            min: 1,
                            max: images.length.toDouble(),
                            divisions: images.length - 1,
                            label: '${sliderValue.round()}',
                            onChanged: (v) =>
                                setState(() => _sliderDragValue = v),
                            onChangeEnd: (v) {
                              setState(() => _sliderDragValue = null);
                              _jumpToPage(v.round());
                            },
                          ),
                        ),
                      Row(
                        children: [
                          if (widget.chapters.length > 1)
                            TextButton(
                              style: buttonStyle,
                              onPressed: hasPrev
                                  ? () => _switchChapter(_chapterIndex - 1)
                                  : null,
                              child: const Text('上一章'),
                            ),
                          Expanded(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '${sliderValue.round()} / ${images.length}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                          if (widget.chapters.length > 1)
                            TextButton(
                              style: buttonStyle,
                              onPressed: hasNext
                                  ? () => _switchChapter(_chapterIndex + 1)
                                  : null,
                              child: const Text('下一章'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildVerticalReader(
    BuildContext context,
    List<File> images,
    int targetWidth,
  ) {
    final initialIndex = (_currentPage - 1).clamp(
      0,
      images.isEmpty ? 0 : images.length - 1,
    );
    return InteractiveViewer(
      transformationController: _verticalTransformController,
      minScale: 1.0,
      maxScale: 3.0,
      panEnabled: _isZoomed,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onVerticalScroll,
        child: ScrollablePositionedList.builder(
          key: ValueKey('vertical-$_chapterIndex'),
          itemScrollController: _itemScrollController,
          itemPositionsListener: _itemPositionsListener,
          initialScrollIndex: initialIndex,
          physics: _isZoomed
              ? const NeverScrollableScrollPhysics()
              : const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(
            top: MediaQuery.paddingOf(context).top + 56,
            bottom: MediaQuery.paddingOf(context).bottom + 72,
          ),
          itemCount: images.length,
          itemBuilder: (context, index) => _ReaderImagePage(
            file: images[index],
            cacheWidth: targetWidth,
            fit: BoxFit.fitWidth,
          ),
        ),
      ),
    );
  }

  Widget _buildPagedReader(
    BuildContext context,
    List<File> images,
    int targetWidth,
  ) {
    return PageView.builder(
      key: ValueKey('paged-$_chapterIndex'),
      controller: _pageController,
      physics: _isZoomed ? const NeverScrollableScrollPhysics() : null,
      itemCount: images.length,
      onPageChanged: (index) {
        setState(() {
          _currentPage = index + 1;
          _isZoomed = false;
        });
        _recordProgress();
        _precacheAround();
      },
      itemBuilder: (context, index) {
        return _PagedZoomImage(
          file: images[index],
          cacheWidth: targetWidth,
          active: index == _currentPage - 1,
          onZoom: (zoomed) {
            if (mounted && index == _currentPage - 1 && zoomed != _isZoomed) {
              setState(() => _isZoomed = zoomed);
            }
          },
        );
      },
    );
  }
}

class _PagedZoomImage extends StatefulWidget {
  const _PagedZoomImage({
    required this.file,
    required this.cacheWidth,
    required this.active,
    required this.onZoom,
  });

  final bool active;
  final ValueChanged<bool> onZoom;

  final File file;
  final int cacheWidth;

  @override
  State<_PagedZoomImage> createState() => _PagedZoomImageState();
}

class _PagedZoomImageState extends State<_PagedZoomImage> {
  final TransformationController _controller = TransformationController();
  TapDownDetails? _doubleTapDetails;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_syncZoom);
  }

  bool _zoomed = false;

  void _syncZoom() {
    final zoomed = _controller.value.getMaxScaleOnAxis() > 1.02;
    if (zoomed == _zoomed) return;
    _zoomed = zoomed;
    if (widget.active) widget.onZoom(zoomed);
  }

  @override
  void didUpdateWidget(_PagedZoomImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      _controller.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_syncZoom);
    _controller.dispose();
    super.dispose();
  }

  void _onDoubleTap() {
    if (_controller.value != Matrix4.identity()) {
      _controller.value = Matrix4.identity();
      return;
    }
    final pos = _doubleTapDetails?.localPosition ?? Offset.zero;
    const scale = 2.2;
    _controller.value = Matrix4.identity()
      ..translateByDouble(-pos.dx * (scale - 1), -pos.dy * (scale - 1), 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTapDown: (d) => _doubleTapDetails = d,
      onDoubleTap: _onDoubleTap,
      child: InteractiveViewer(
        transformationController: _controller,
        minScale: 1.0,
        maxScale: 3.0,
        child: Center(
          child: _ReaderImagePage(
            file: widget.file,
            cacheWidth: widget.cacheWidth,
            fit: BoxFit.contain,
            bottomPadding: 0,
          ),
        ),
      ),
    );
  }
}

class _ReaderImagePage extends StatelessWidget {
  const _ReaderImagePage({
    required this.file,
    required this.cacheWidth,
    required this.fit,
    this.bottomPadding = 4,
  });

  final File file;
  final int cacheWidth;
  final BoxFit fit;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: bottomPadding),
      child: Image.file(
        file,
        fit: fit,
        cacheWidth: cacheWidth,
        // A zero-height strip can collapse the entire chapter on cold
        // start, pushing the target page outside the viewport before decode.
        frameBuilder: fit == BoxFit.fitWidth
            ? (context, child, frame, _) => frame == null
                  ? SizedBox(height: MediaQuery.sizeOf(context).height)
                  : child
            : null,
        gaplessPlayback: fit != BoxFit.fitWidth,
        errorBuilder: (_, _, _) => Container(
          height: 240,
          color: Colors.grey.shade900,
          alignment: Alignment.center,
          child: const Icon(
            Icons.broken_image_outlined,
            color: Colors.white54,
            size: 36,
          ),
        ),
      ),
    );
  }
}
