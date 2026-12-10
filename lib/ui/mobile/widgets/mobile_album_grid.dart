import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../features/search/models.dart';
import 'jm_network_image.dart';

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
    final textScaler = MediaQuery.textScalerOf(context);
    final textTheme = Theme.of(context).textTheme;
    final titleFontSize = textTheme.bodyMedium?.fontSize ?? 14;
    final metaFontSize = textTheme.bodySmall?.fontSize ?? 12;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final availableWidth = (maxWidth - 32).clamp(160.0, double.infinity);
        final crossAxisCount = (availableWidth / 210).ceil().clamp(2, 6);
        final cardWidth =
            (availableWidth - 12 * (crossAxisCount - 1)) / crossAxisCount;
        final coverHeight = cardWidth * 4 / 3;
        final footerHeight =
            textScaler.scale(titleFontSize) * 1.25 * 2 +
            textScaler.scale(metaFontSize) * 1.25 +
            26;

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
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: crossAxisCount,
                    mainAxisExtent: coverHeight + footerHeight,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final item = widget.items[index];
                      final heroTag = widget.heroTagPrefix != null
                          ? '${widget.heroTagPrefix}_cover_${item.albumId}'
                          : null;
                      return _MobileAlbumCard(
                        item: item,
                        coverHeight: coverHeight,
                        heroTag: heroTag,
                        onTap: () => widget.onOpenAlbum(item.albumId),
                        onLongPress: () => _showItemActions(item),
                      );
                    },
                    childCount: widget.items.length,
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: _buildFooter(context),
              ),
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
            style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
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

    return Card.filled(
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: coverHeight,
              child: JmNetworkImage(
                url: item.coverUrl,
                fit: BoxFit.cover,
                heroTag: heroTag,
                semanticLabel: item.title,
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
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
                    const Spacer(),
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
