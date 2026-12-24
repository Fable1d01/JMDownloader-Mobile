import 'package:flutter/material.dart';
import 'package:jmdownloader_app/features/favorites/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/features/album_detail/album_detail_controller.dart';
import 'package:jmdownloader_app/features/album_detail/models.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_direct_store.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_app.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_preferences.dart';

import '../support/fake_auth_api.dart';
import '../support/fake_download_api.dart';
import '../support/fake_search_api.dart';
import '../support/fake_settings_api.dart';

class _StubAlbumApi implements AlbumApi {
  @override
  Future<AlbumDetail> getAlbumDetail(String albumId) async {
    return const AlbumDetail(
      albumId: '123',
      title: '测试标题',
      url: 'https://18comic.vip/album/123/',
      coverUrl: '',
      authors: ['作者A'],
      tags: ['标签A'],
      description: '简介',
      pubDate: '',
      updateDate: '',
      pageCount: 10,
      episodes: [AlbumEpisode(photoId: '123', sortOrder: 1, title: '第一话')],
    );
  }
}

void main() {
  test('library preferences survive a restart and accept older files', () {
    final defaults = MobilePreferencesData.fromJson({'version': 1});
    expect(defaults.libraryGrid, isFalse);
    expect(defaults.librarySort, LibrarySort.updated);
    const prefs = MobilePreferencesData(libraryGrid: true, librarySort: LibrarySort.read);
    final saved = MobilePreferencesData.fromJson(prefs.toJson());
    expect(saved.libraryGrid, isTrue);
    expect(saved.librarySort, LibrarySort.read);
  });

  testWidgets('detail task action always opens the active queue', (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = FakeDownloadApi()..history = const [
      DownloadTask(taskId: 't1', albumId: '123', photoIds: [],
        status: 'running', downloaded: 2, total: 5, error: ''),
    ];
    await tester.pumpWidget(MobileJmApp(
      albumApi: _StubAlbumApi(), authApi: FakeAuthApi(), downloadApi: api,
      searchApi: FakeSearchApi(), settingsApi: FakeSettingsApi(),
      preferencesController: MobilePreferencesController(),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('异常 (0)'));
    await tester.pumpAndSettle();
    expect(find.text('暂无异常任务'), findsOneWidget);
    await tester.tap(find.text('发现').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(SearchBar), 'JM123');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('下载中 40%'), findsWidgets);
    await tester.tap(find.text('查看任务'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byTooltip('取消'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'MobileJmApp renders 5-tab NavigationBar on phone, queue badge, lazy auth, and theme switch',
      (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final authApi = FakeAuthApi()..current = const AuthStatus(loggedIn: true, username: 'fixture-user');
    final downloadApi = FakeDownloadApi()
      ..history = const [
        DownloadTask(
          taskId: 't1',
          albumId: '123',
          photoIds: [],
          status: 'running',
          downloaded: 2,
          total: 5,
          error: '',
        ),
      ];
    final preferences = MobilePreferencesController();

    await tester.pumpWidget(
      MobileJmApp(
        albumApi: _StubAlbumApi(),
        authApi: authApi,
        downloadApi: downloadApi,
        searchApi: FakeSearchApi(),
        settingsApi: FakeSettingsApi(),
        preferencesController: preferences,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.text('发现'), findsNWidgets(2)); // AppBar + NavigationBar
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('下载'), findsOneWidget);
    expect(find.text('书库'), findsOneWidget);
    expect(find.text('我的'), findsOneWidget);
    // 下载 Tab 角标显示活动任务数 1。
    expect(find.text('1'), findsOneWidget);

    // 切到收藏前不会请求认证状态。
    expect(authApi.favoriteRequests, isEmpty);

    await tester.tap(find.text('书库'));
    await tester.pumpAndSettle();
    expect(find.text('本地书库'), findsOneWidget);
    await tester.tap(find.byTooltip('多选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 0 部'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('本地书库'), findsOneWidget);
    expect(authApi.favoriteRequests, isEmpty);

    // 切换到「我的」Tab 并滚动到外观区域切换为深色模式。
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();

    expect(find.text('fixture-user'), findsOneWidget);
    expect(authApi.favoriteRequests, isEmpty);
    await tester.scrollUntilVisible(
      find.text('深色'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(find.text('深色'));
    await tester.pumpAndSettle();
    expect(find.text('主题模式'), findsOneWidget);
    await tester.tap(find.text('深色'));
    await tester.pump();
    expect(preferences.themeMode, ThemeMode.dark);
  });

  testWidgets('MobileJmApp renders NavigationRail on wide screens (>= 600px)',
      (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MobileJmApp(
        albumApi: _StubAlbumApi(),
        authApi: FakeAuthApi(),
        downloadApi: FakeDownloadApi(),
        searchApi: FakeSearchApi(),
        settingsApi: FakeSettingsApi(),
        preferencesController: MobilePreferencesController(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.text('书库'), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
  });

  testWidgets(
      'MobileProfilePage auto-saves settings changes and shows v1.0.8 without Material 3 text',
      (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final settingsApi = FakeSettingsApi();

    await tester.pumpWidget(
      MobileJmApp(
        albumApi: _StubAlbumApi(),
        authApi: FakeAuthApi(),
        downloadApi: FakeDownloadApi(),
        searchApi: FakeSearchApi(),
        settingsApi: settingsApi,
        preferencesController: MobilePreferencesController(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.textContaining('同时下载任务数'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(find.textContaining('同时下载任务数'));
    await tester.pumpAndSettle();

    expect(find.textContaining('每个任务同时处理'), findsNothing);
    expect(find.textContaining('同时下载任务数'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
    expect(find.text('保存设置'), findsNothing);

    // 切换输出格式为 PDF，触发防抖自动保存。
    await tester.scrollUntilVisible(
      find.text('保存位置'),
      -200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(find.text('PDF'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PDF'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(settingsApi.updates, hasLength(1));
    expect(settingsApi.updates.single.defaultOutputFormat, 'pdf');
    expect(
      settingsApi.updates.single.imageThreads,
      defaultMobileSettings.imageThreads,
    );
    await tester.scrollUntilVisible(
      find.text('下载设置'),
      -200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('已自动保存'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('开源许可'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(find.text('开源许可'));
    await tester.pumpAndSettle();
    expect(find.text('Android v1.0.8'), findsOneWidget);
    expect(find.textContaining('原生 Material 3'), findsNothing);

    await tester.tap(find.text('开源许可'));
    await tester.pumpAndSettle();
    expect(find.text('1.0.8'), findsOneWidget);
    expect(find.text('0.1.0'), findsNothing);
  });

  testWidgets('MobileShell requires double-back on home tab to exit',
      (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MobileJmApp(
        albumApi: _StubAlbumApi(),
        authApi: FakeAuthApi(),
        downloadApi: FakeDownloadApi(),
        searchApi: FakeSearchApi(),
        settingsApi: FakeSettingsApi(),
        preferencesController: MobilePreferencesController(),
      ),
    );
    await tester.pumpAndSettle();

    // 切到「我的」Tab 后按返回键，回到「发现」Tab。
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SearchBar), findsOneWidget);

    await tester.enterText(find.byType(SearchBar), '作品');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('搜索结果'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('搜索结果'), findsNothing);
    expect(find.text('再按一次退出应用'), findsNothing);
    expect(tester.widget<SearchBar>(find.byType(SearchBar)).controller!.text, isEmpty);

    // 在「发现」Tab 第一次按返回键提示「再按一次退出应用」。
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('再按一次退出应用'), findsOneWidget);

    // 等待 2 秒窗口过期，确保不遗留定时器。
    await tester.pump(const Duration(seconds: 3));
  });
}
