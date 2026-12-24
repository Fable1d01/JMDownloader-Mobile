import 'dart:async';

import 'package:flutter/material.dart';

import '../../features/album_detail/album_detail_controller.dart';
import '../../features/download/download_controller.dart';
import '../../features/favorites/favorites_controller.dart';
import '../../features/search/search_controller.dart';
import '../../features/settings/settings_controller.dart';
import '../../infrastructure/jm_direct/local_library.dart';
import 'mobile_album_detail_page.dart';
import 'mobile_library_page.dart';
import 'mobile_discover_page.dart';
import 'mobile_downloads_page.dart';
import 'mobile_favorites_page.dart';
import 'mobile_preferences.dart';
import 'mobile_profile_page.dart';
import 'reading_progress_store.dart';

/// 移动端 Material 3 主壳：
/// 窄屏 5 Tab 底部 NavigationBar / 宽屏 NavigationRail + IndexedStack + 页面级详情路由 + 双击返回退出。
class MobileShell extends StatefulWidget {
  const MobileShell({
    super.key,
    required this.albumApi,
    required this.downloadController,
    required this.favoritesController,
    required this.searchController,
    required this.settingsController,
    required this.preferencesController,
    this.readingProgressController,
    this.library,
  });

  final AlbumApi albumApi;
  final LocalLibrary? library;
  final DownloadController downloadController;
  final FavoritesController favoritesController;
  final SearchResultsController searchController;
  final SettingsController settingsController;
  final MobilePreferencesController preferencesController;
  final ReadingProgressController? readingProgressController;

  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> {
  late final LocalLibrary _library = widget.library ?? LocalLibrary();
  final _downloadTabs = GlobalKey();
  final _discoverKey = GlobalKey<MobileDiscoverPageState>();
  final _libraryKey = GlobalKey<MobileLibraryPageState>();
  int _selectedIndex = 0;
  bool _allowExit = false;
  Timer? _exitResetTimer;

  @override
  void dispose() {
    if (widget.library == null) {
      unawaited(_library.idle.whenComplete(_library.dispose));
    }
    _exitResetTimer?.cancel();
    super.dispose();
  }

  void _openAlbum(String albumId, {String? heroTag}) {
    final pageController = AlbumDetailController(api: widget.albumApi);
    pageController.fetch(albumId);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (routeContext) => MobileAlbumDetailPage(
          controller: pageController,
          library: _library,
          ownsController: true,
          heroTag: heroTag,
          downloadController: widget.downloadController,
          settingsController: widget.settingsController,
          readingProgressController: widget.readingProgressController,
          preferencesController: widget.preferencesController,
          initialOutputFormat:
              widget.settingsController.settings?.defaultOutputFormat ??
              'images',
          initialMerge:
              widget.settingsController.settings?.defaultMerge ?? false,
          onSearch: (query, type) {
            Navigator.of(routeContext).pop();
            setState(() => _selectedIndex = 0);
            widget.searchController.search(query, type: type);
          },
          onOpenDownloads: () {
            Navigator.of(routeContext).pop();
            _showQueue();
          },
        ),
      ),
    );
  }

  Future<void> _quickDownload(String albumId) async {
    final messenger = ScaffoldMessenger.of(context);
    final settings = widget.settingsController.settings;
    await widget.downloadController.startDownload(
      albumId,
      output: settings?.defaultOutputFormat ?? 'images',
      merge: settings?.defaultMerge ?? false,
    );
    if (!mounted) {
      return;
    }
    final error = widget.downloadController.lastError;
    final hasError = error.isNotEmpty;
    messenger.showSnackBar(
      SnackBar(
        content: Text(hasError ? '创建下载任务失败：$error' : '已加入下载：JM$albumId'),
        action: hasError
            ? null
            : SnackBarAction(
                label: '查看',
                onPressed: _showQueue,
              ),
      ),
    );
  }

  void _showQueue() {
    if (!mounted) return;
    final tabs = _downloadTabs.currentContext;
    if (tabs != null) DefaultTabController.of(tabs).index = 0;
    setState(() => _selectedIndex = 2);
  }

  void _cancelExit() {
    if (!_allowExit) return;
    _exitResetTimer?.cancel();
    setState(() => _allowExit = false);
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
  }

  void _handleRootPop(bool didPop) {
    if (didPop) {
      return;
    }
    if (_selectedIndex == 3 &&
        (_libraryKey.currentState?.exitSelection() ?? false)) {
      return;
    }
    if (_selectedIndex != 0) {
      setState(() => _selectedIndex = 0);
      return;
    }
    if (_discoverKey.currentState?.exitSearch() ?? false) return;
    if (!_allowExit) {
      _exitResetTimer?.cancel();
      setState(() => _allowExit = true);
      _exitResetTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) {
          setState(() => _allowExit = false);
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 2),
          content: Text('再按一次退出应用'),
        ),
      );
    }
  }

  Widget _buildDownloadBadgeIcon({required bool selected}) {
    return ListenableBuilder(
      listenable: widget.downloadController,
      builder: (context, _) {
        final count = widget.downloadController.activeTasks.length;
        return Badge.count(
          count: count,
          isLabelVisible: count > 0,
          child: Icon(selected ? Icons.download : Icons.download_outlined),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 600;

    final stackBody = IndexedStack(
      index: _selectedIndex,
      children: [
        MobileDiscoverPage(
          key: _discoverKey,
          onSearchStarted: _cancelExit,
          controller: widget.searchController,
          preferences: widget.preferencesController,
          readingProgressController: widget.readingProgressController,
          onOpenAlbum: _openAlbum,
          onQuickDownload: _quickDownload,
        ),
        MobileFavoritesPage(
          controller: widget.favoritesController,
          onOpenAlbum: _openAlbum,
          onQuickDownload: _quickDownload,
          isActive: _selectedIndex == 1,
        ),
        MobileDownloadsPage(
          tabBarKey: _downloadTabs,
          controller: widget.downloadController,
          readingProgressController: widget.readingProgressController,
          preferencesController: widget.preferencesController,
        ),
        MobileLibraryPage(
          key: _libraryKey,
          library: _library,
          downloads: widget.downloadController,
          settings: widget.settingsController,
          progress: widget.readingProgressController,
          preferences: widget.preferencesController,
          isActive: _selectedIndex == 3,
        ),
        MobileProfilePage(
          defaultRoot: _library.defaultRoot,
          favoritesController: widget.favoritesController,
          settingsController: widget.settingsController,
          preferencesController: widget.preferencesController,
          onGoToLogin: () => setState(() => _selectedIndex = 1),
          isActive: _selectedIndex == 4,
        ),
      ],
    );

    return PopScope(
      canPop: _selectedIndex == 0 && _allowExit,
      onPopInvokedWithResult: (didPop, _) => _handleRootPop(didPop),
      child: Scaffold(
        body: isWide
            ? Row(
                children: [
                  NavigationRail(
                    selectedIndex: _selectedIndex,
                    onDestinationSelected: (index) =>
                        setState(() => _selectedIndex = index),
                    labelType: NavigationRailLabelType.all,
                    destinations: [
                      const NavigationRailDestination(
                        icon: Icon(Icons.search_outlined),
                        selectedIcon: Icon(Icons.search),
                        label: Text('发现'),
                      ),
                      const NavigationRailDestination(
                        icon: Icon(Icons.favorite_border),
                        selectedIcon: Icon(Icons.favorite),
                        label: Text('收藏'),
                      ),
                      NavigationRailDestination(
                        icon: _buildDownloadBadgeIcon(selected: false),
                        selectedIcon: _buildDownloadBadgeIcon(selected: true),
                        label: const Text('下载'),
                      ),
                      const NavigationRailDestination(
                        icon: Icon(Icons.local_library_outlined),
                        selectedIcon: Icon(Icons.local_library),
                        label: Text('书库'),
                      ),
                      const NavigationRailDestination(
                        icon: Icon(Icons.person_outline),
                        selectedIcon: Icon(Icons.person),
                        label: Text('我的'),
                      ),
                    ],
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: stackBody),
                ],
              )
            : stackBody,
        bottomNavigationBar: isWide
            ? null
            : NavigationBar(
                selectedIndex: _selectedIndex,
                onDestinationSelected: (index) =>
                    setState(() => _selectedIndex = index),
                destinations: [
                  const NavigationDestination(
                    icon: Icon(Icons.search_outlined),
                    selectedIcon: Icon(Icons.search),
                    label: '发现',
                  ),
                  const NavigationDestination(
                    icon: Icon(Icons.favorite_border),
                    selectedIcon: Icon(Icons.favorite),
                    label: '收藏',
                  ),
                  NavigationDestination(
                    icon: _buildDownloadBadgeIcon(selected: false),
                    selectedIcon: _buildDownloadBadgeIcon(selected: true),
                    label: '下载',
                  ),
                  const NavigationDestination(
                    icon: Icon(Icons.local_library_outlined),
                    selectedIcon: Icon(Icons.local_library),
                    label: '书库',
                  ),
                  const NavigationDestination(
                    icon: Icon(Icons.person_outline),
                    selectedIcon: Icon(Icons.person),
                    label: '我的',
                  ),
                ],
              ),
      ),
    );
  }
}
