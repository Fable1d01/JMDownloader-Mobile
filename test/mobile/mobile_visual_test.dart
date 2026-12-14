import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/features/album_detail/album_detail_controller.dart';
import 'package:jmdownloader_app/features/album_detail/models.dart';
import 'package:jmdownloader_app/features/search/models.dart';
import 'package:jmdownloader_app/features/search/search_history_store.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_app.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_preferences.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_theme.dart';
import 'package:jmdownloader_app/ui/mobile/reading_progress_store.dart';
import 'package:jmdownloader_app/ui/mobile/widgets/mobile_album_grid.dart';
import '../support/fake_auth_api.dart';
import '../support/fake_download_api.dart';
import '../support/fake_search_api.dart';
import '../support/fake_settings_api.dart';

class _Album implements AlbumApi {
  @override
  Future<AlbumDetail> getAlbumDetail(String albumId) async => AlbumDetail(
    albumId: albumId,
    title: '一部很长很长的作品名称，用于验证换行与布局',
    url: '',
    coverUrl: '',
    authors: const ['作者'],
    tags: const ['旅途'],
    description: '',
    pubDate: '',
    updateDate: '',
    pageCount: 55,
    episodes: const [AlbumEpisode(photoId: '42', sortOrder: 1, title: '第一章')],
  );
}

void main() {
  test(
    'fresh profiles use blue, while saved device colors take precedence',
    () async {
      final prefs = MobilePreferencesController();
      await prefs.load();
      expect(prefs.useDynamicColor, isFalse);
      final prior = MobilePreferencesData.fromJson({'use_dynamic_color': true});
      expect(prior.useDynamicColor, isTrue);
      final dynamic = ColorScheme.fromSeed(seedColor: Colors.orange);
      expect(
        buildMobileLightTheme(dynamicScheme: dynamic).colorScheme,
        dynamic,
      );
      for (final theme in [buildMobileLightTheme(), buildMobileDarkTheme()]) {
        final c = theme.colorScheme;
        expect(c.primary.b, greaterThan(c.primary.r));
        void check(Color a, Color b) {
          final luminance = [a.computeLuminance(), b.computeLuminance()]
            ..sort();
          expect(
            (luminance.last + .05) / (luminance.first + .05),
            greaterThanOrEqualTo(4.5),
          );
        }

        check(c.primary, c.onPrimary);
        check(c.primary, c.surface);
        check(c.onPrimaryContainer, c.primaryContainer);
        check(c.onSurfaceVariant, c.surfaceContainerLow);
      }
      prefs.dispose();
    },
  );

  testWidgets('loading covers and results have identical dimensions', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final loading = ValueNotifier(true);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildMobileLightTheme(),
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: loading,
            builder: (_, busy, _) => busy
                ? const MobileAlbumSkeleton()
                : MobileAlbumGrid(
                    items: const [
                      SearchResultItem(
                        albumId: '42',
                        title: '山海来信',
                        coverUrl: '',
                        tags: [],
                      ),
                    ],
                    hasMore: false,
                    loadingMore: false,
                    loadMoreError: '',
                    onLoadMore: () async {},
                    onRefresh: () async {},
                    onOpenAlbum: (_) {},
                  ),
          ),
        ),
      ),
    );
    final dim = tester.widget<GridView>(find.byType(GridView)).gridDelegate;
    loading.value = false;
    await tester.pumpAndSettle();
    final results = tester
        .widget<SliverGrid>(find.byType(SliverGrid))
        .gridDelegate;
    expect(results.shouldRelayout(dim), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '320dp phone at 150% text supports all tabs and chapter actions',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final prefs = MobilePreferencesController();
      final reads = ReadingProgressController();
      final search = MemorySearchHistoryStore(
        initialEntries: [
          SearchHistoryEntry(
            query: '12345',
            type: SearchType.site,
            isAlbumId: true,
            searchedAt: DateTime(2026),
          ),
        ],
      );
      final downloads = FakeDownloadApi()
        ..history = const [
          DownloadTask(
            taskId: '1',
            albumId: '43',
            photoIds: [],
            status: 'running',
            downloaded: 1444,
            total: 2000,
            error: '',
          ),
          DownloadTask(
            taskId: '2',
            albumId: '44',
            photoIds: [],
            status: 'failed',
            downloaded: 0,
            total: 20,
            error: '请检查网络后重试',
          ),
        ];
      reads.record(
        ReadingProgress(
          albumId: '42',
          title: '很长的标题用于测试窄屏和系统放大字体',
          outputDir: '',
          chapterIndex: 0,
          chapterTitle: '第一话',
          pageIndex: 4,
          totalPages: 22,
          updatedAt: DateTime(2026),
        ),
      );
      final settings = FakeSettingsApi();
      settings.current = settings.current.copyWith(downloadDir: '');
      await tester.pumpWidget(
        MobileJmApp(
          albumApi: _Album(),
          authApi: FakeAuthApi(),
          downloadApi: downloads,
          searchApi: FakeSearchApi(),
          settingsApi: settings,
          preferencesController: prefs,
          readingProgressController: reads,
          searchHistoryStore: search,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('继续阅读'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('JM12345'));
      await tester.tap(find.text('JM12345'));
      await tester.pumpAndSettle();
      expect(find.text('下载全部'), findsOneWidget);
      await tester.tap(find.text('选择章节'));
      await tester.pumpAndSettle();
      expect(find.text('下载选中 (0)'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      prefs.setThemeMode(ThemeMode.dark);
      for (final tab in ['收藏', '下载', '异常 (1)', '书库', '我的']) {
        await tester.tap(find.text(tab).last);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: tab);
      }
      await tester.scrollUntilVisible(
        find.text('系统动态取色'),
        320,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      reads.dispose();
      prefs.dispose();
    },
  );
}
