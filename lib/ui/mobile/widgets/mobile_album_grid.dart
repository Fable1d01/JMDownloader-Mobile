import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../features/search/models.dart';
import '../mobile_theme.dart';
import 'jm_network_image.dart';

class _GridLayout {
  _GridLayout(BuildContext context, double width) {
    final scaler = MediaQuery.textScalerOf(context);
    final text = Theme.of(context).textTheme;
    final available = (width - 32).clamp(160.0, double.infinity);
    final columns = (available / 210).ceil().clamp(2, 6);
    coverHeight = ((available - 12 * (columns - 1)) / columns) * 4 / 3;
    final footer =
        scaler.scale(text.bodyMedium?.fontSize ?? 14) * 2.5 +
        scaler.scale(text.bodySmall?.fontSize ?? 12) * 1.4 +
        22;
    delegate = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      mainAxisExtent: coverHeight + footer,
      crossAxisSpacing: 12,
      mainAxisSpacing: 12,
    );
  }
  late final double coverHeight;
  late final SliverGridDelegateWithFixedCrossAxisCount delegate;
}

/// A static placeholder uses the exact dimensions of the final covers.
/// Avoid running an animation in an offstage tab.
class MobileAlbumSkeleton extends StatelessWidget {
  const MobileAlbumSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: '正在加载作品',
      liveRegion: true,
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final layout = _GridLayout(context, constraints.maxWidth);
            return GridView.builder(
              padding: EdgeInsets.fromLTRB(
                16,
                16 + MediaQuery.textScalerOf(context).scale(12) * 1.4,
                16,
                12,
              ),
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: layout.delegate,
              itemCount: layout.delegate.crossAxisCount * 4,
              itemBuilder: (_, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    height: layout.coverHeight,
                    decoration: BoxDecoration(
                      borderRadius: MobileStyle.cover,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          scheme.surfaceContainerHigh,
                          scheme.surfaceContainerHighest,
                        ],
                      ),
                    ),
                  ),
                  for (final length in [.85, .48])
                    FractionallySizedBox(
                      widthFactor: length,
                      child: Container(
                        height: 10,
                        margin: const EdgeInsets.only(top: 10),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest,
                          borderRadius: MobileStyle.cover,
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 移动端无限滚动本子网格：支持下拉刷新、触底及不满屏自动加载下一页、自适应列数与字体缩放、长按快捷操作。
class MobileAlbumGrid extends StatefulWidget {
  const MobileAlbumGrid({
    super.key,
    required this.items,
    required this.hasMore,
    required this.loadingMore,
    required this.loadMoreError,
    required this.onLoadMore,
    required this.onRefresh,
    required this.onOpenAlbum,
    this.onQuickDownload,
    this.header,
    this.heroTagPrefix,
  });

  final List<SearchResultItem> items;
  final bool hasMore;
  final bool loadingMore;
  final String loadMoreError;
  final Future<void> Function() onLoadMore;
  final Future<void> Function() onRefresh;
  final ValueChanged<String> onOpenAlbum;
  final ValueChanged<String>? onQuickDownload;
  final Widget? header;
  final String? heroTagPrefix;

  @override
  State<MobileAlbumGrid> createState() => _MobileAlbumGridState();
}

class _MobileAlbumGridState extends State<MobileAlbumGrid> {
  final ScrollController _scrollController = ScrollController();
  int? _lastRequestedItemCount;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _scheduleCheckMore();
  }

  @override
  void didUpdateWidget(covariant MobileAlbumGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      _lastRequestedItemCount = null;
    }
    if (oldWidget.items.length != widget.items.length ||
        oldWidget.hasMore != widget.hasMore ||
        oldWidget.loadingMore != widget.loadingMore ||
        oldWidget.loadMoreError != widget.loadMoreError) {
      _scheduleCheckMore();
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _scheduleCheckMore() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _maybeLoadMore();
      }
    });
  }

  void _onScroll() {
    _maybeLoadMore();
  }

  void _maybeLoadMore() {
    if (!_scrollController.hasClients ||
        widget.items.isEmpty ||
        !widget.hasMore ||
        widget.loadingMore ||
        widget.loadMoreError.isNotEmpty) {
      return;
    }
    final pos = _scrollController.position;
    final shouldLoad =
        pos.maxScrollExtent <= 0 || pos.pixels >= pos.maxScrollExtent - 360;
    if (!shouldLoad) {
      return;
    }
    if (_lastRequestedItemCount == widget.items.length) {
      return;
    }
    _lastRequestedItemCount = widget.items.length;
    widget.onLoadMore();
  }

  Future<void> _handleRefresh() async {
    _lastRequestedItemCount = null;
    await widget.onRefresh();
  }

  Future<void> _showItemActions(SearchResultItem item) async {
    final messenger = ScaffoldMessenger.of(context);
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text('JM${item.albumId}'),
              ),
              const Divider(height: 1),
              if (widget.onQuickDownload != null)
                ListTile(
                  leading: const Icon(Icons.download_outlined),
                  title: const Text('快速下载全部'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    widget.onQuickDownload!(item.albumId);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.copy_outlined),
                title: const Text('复制 JM 号'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  Clipboard.setData(ClipboardData(text: 'JM${item.albumId}'));
                  messenger.showSnackBar(
                    SnackBar(content: Text('已复制 JM${item.albumId}')),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = _GridLayout(context, constraints.maxWidth);
        return RefreshIndicator(
          onRefresh: _handleRefresh,
          child: CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              if (widget.header != null)
                SliverToBoxAdapter(child: widget.header!),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                sliver: SliverGrid(
                  gridDelegate: layout.delegate,
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final item = widget.items[index];
                    final heroTag = widget.heroTagPrefix != null
                        ? '${widget.heroTagPrefix}_cover_${item.albumId}'
                        : null;
                    return _MobileAlbumCard(
                      item: item,
                      coverHeight: layout.coverHeight,
                      heroTag: heroTag,
                      onTap: () => widget.onOpenAlbum(item.albumId),
                      onLongPress: () => _showItemActions(item),
                    );
                  }, childCount: widget.items.length),
                ),
              ),
              SliverToBoxAdapter(child: _buildFooter(context)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFooter(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    if (widget.loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
        ),
      );
    }

    if (widget.loadMoreError.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.loadMoreError,
              textAlign: TextAlign.center,
              style: textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () {
                _lastRequestedItemCount = null;
                widget.onLoadMore();
              },
              child: const Text('重试加载'),
            ),
          ],
        ),
      );
    }

    if (!widget.hasMore && widget.items.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Center(
          child: Text(
            '已加载全部 ${widget.items.length} 项',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return const SizedBox(height: 24);
  }
}

class _MobileAlbumCard extends StatelessWidget {
  const _MobileAlbumCard({
    required this.item,
    required this.coverHeight,
    required this.onTap,
    required this.onLongPress,
    this.heroTag,
  });

  final SearchResultItem item;
  final double coverHeight;
  final Object? heroTag;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Material(
      color: Colors.transparent,
      borderRadius: MobileStyle.cover,
      child: InkWell(
        borderRadius: MobileStyle.cover,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: coverHeight,
              child: JmNetworkImage(
                url: item.coverUrl,
                borderRadius: MobileStyle.cover,
                fit: BoxFit.cover,
                heroTag: heroTag,
                semanticLabel: item.title,
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(2, 8, 2, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'JM${item.albumId}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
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
}
