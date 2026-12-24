import 'dart:io';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:jmdownloader_app/ui/mobile/mobile_comic_reader_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/features/album_detail/album_detail_controller.dart';
import 'package:jmdownloader_app/features/album_detail/models.dart';
import 'package:jmdownloader_app/features/download/download_controller.dart';
import 'package:jmdownloader_app/features/search/models.dart';
import 'package:jmdownloader_app/features/search/search_controller.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_album_detail_page.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_discover_page.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_preferences.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_theme.dart';
import 'package:jmdownloader_app/ui/mobile/reading_progress_store.dart';
import 'package:jmdownloader_app/ui/mobile/widgets/mobile_album_grid.dart';

import '../support/fake_download_api.dart';
import '../support/fake_search_api.dart';

class _FakeAlbumApi implements AlbumApi {
  @override
  Future<AlbumDetail> getAlbumDetail(String albumId) async {
    return const AlbumDetail(
      albumId: '123',
      title: '测试本子',
      url: 'https://18comic.vip/album/123/',
      coverUrl: '',
      authors: ['作者A'],
      tags: ['标签A', '标签B'],
      description: '一段简介内容',
      pubDate: '2025-01-01',
      updateDate: '2025-02-02',
      pageCount: 30,
      episodes: [
        AlbumEpisode(photoId: '123', sortOrder: 1, title: '第一话'),
        AlbumEpisode(photoId: '124', sortOrder: 2, title: '第二话'),
      ],
    );
  }
}

class _DelayedSearch extends FakeSearchApi {
  final responses = <SearchType, Completer<SearchResultPage>>{};
  @override
  Future<SearchResultPage> search(String query, {int page = 1, SearchType type = SearchType.site}) =>
      (responses[type] = Completer<SearchResultPage>()).future;
}

void main() {
  testWidgets('switching type replaces a pending search; stale results are ignored', (tester) async {
    final api = _DelayedSearch();
    final controller = SearchResultsController(api: api);
    await tester.pumpWidget(MaterialApp(home: MobileDiscoverPage(
      controller: controller, onOpenAlbum: (_, {heroTag}) {},
    )));
    await tester.enterText(find.byType(SearchBar), 'fixture');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.tap(find.widgetWithText(ChoiceChip, '作者'));
    await tester.pump();
    expect(api.responses.keys, containsAll([SearchType.site, SearchType.author]));
    SearchResultPage response(String title) => SearchResultPage(
      query: 'fixture', page: 1, total: 1, pageCount: 1,
      results: [SearchResultItem(albumId:'1', title:title, coverUrl:'', tags:const [])],
    );
    api.responses[SearchType.author]!.complete(response('author result'));
    await tester.pump();
    api.responses[SearchType.site]!.complete(response('stale result'));
    await tester.pumpAndSettle();
    expect(find.text('author result'), findsOneWidget);
    expect(find.text('stale result'), findsNothing);
  });

  testWidgets('disabling clipboard detection dismisses the visible banner immediately', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text':'JM123456'};
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final prefs = MobilePreferencesController();
    await tester.pumpWidget(MaterialApp(home: MobileDiscoverPage(
      controller: SearchResultsController(api: FakeSearchApi()),
      preferences: prefs, onOpenAlbum: (_, {heroTag}) {},
    )));
    await tester.pumpAndSettle();
    expect(find.textContaining('检测到剪贴板'), findsOneWidget);
    prefs.setClipboardDetectEnabled(false);
    await tester.pump();
    expect(find.textContaining('检测到剪贴板'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await prefs.flush();
    prefs.dispose();
  });

  testWidgets('history lookups expose clear without typing or clearing history',
      (tester) async {
    final controller = SearchResultsController(api: FakeSearchApi());
    controller.recordAlbumLookup('123456');
    await tester.pumpWidget(MaterialApp(
      home: MobileDiscoverPage(
        controller: controller,
        onOpenAlbum: (_, {heroTag}) {},
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('JM123456'));
    await tester.pumpAndSettle();
    final clear = find.descendant(
      of: find.byType(SearchBar),
      matching: find.byTooltip('清空'),
    );
    expect(clear, findsOneWidget);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(clear, findsNothing);
    expect(tester.widget<SearchBar>(find.byType(SearchBar)).controller!.text, isEmpty);
    expect(controller.history.single.query, '123456');
    await tester.enterText(find.byType(SearchBar), 'sample');
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(controller.status, SearchStatus.loaded);
  });

  for (final both in [false, true]) {
    testWidgets('full book uses local chapter IDs, second present = $both', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(460, 940);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final dir = Directory.systemTemp.createTempSync('jm-id-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final entries = ['01_第一话_P123', if (both) '02_第一话_P124'];
      for (final name in entries) {
        final chapter = Directory('${dir.path}/$name')..createSync();
        File(
          '${chapter.path}/00001.png',
        ).writeAsBytesSync(img.encodePng(img.Image(width: 16, height: 32)));
      }
      final progress = ReadingProgressController();
      addTearDown(progress.dispose);
      final details = AlbumDetailController(api: _FakeAlbumApi());
      final api = FakeDownloadApi()
        ..history = [
          DownloadTask(
            taskId: 'all',
            albumId: '123',
            photoIds: const [],
            status: 'completed',
            downloaded: entries.length,
            total: entries.length,
            error: '',
            outputDir: dir.path,
            outputEntries: entries,
          ),
        ];
      final downloads = DownloadController(api: api);
      await downloads.loadHistory();
      await details.fetch('123');
      await tester.pumpWidget(
        MaterialApp(
          home: MobileAlbumDetailPage(
            controller: details,
            downloadController: downloads,
            readingProgressController: progress,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已下载 · 图片'), findsNWidgets(entries.length));
      expect(find.text('开始阅读'), findsOneWidget);
      if (!both) {
        await tester.tap(find.text('下载剩余 (1)'));
        await tester.pumpAndSettle();
        expect(find.text('下载选中 1 章'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('第二话'));
      await tester.pumpAndSettle();
      if (!both) {
        expect(find.text('阅读本章'), findsNothing);
        return;
      }
      expect(find.text('阅读本章'), findsNothing);
      final reader = tester.widget<MobileComicReaderPage>(
        find.byType(MobileComicReaderPage),
      );
      expect(reader.initialChapterIndex, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('继续阅读'), findsOneWidget);
      await tester.tap(find.text('继续阅读'));
      await tester.pumpAndSettle();
      expect(tester.widget<MobileComicReaderPage>(
        find.byType(MobileComicReaderPage),
      ).initialChapterIndex, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets(
    'MobileDiscoverPage submits search, records history, and loads more on scroll',
      (tester) async {
    final searchApi = FakeSearchApi()
      ..responder = (query, page) => SearchResultPage(
            query: query,
            page: page,
            total: 12,
            pageCount: 2,
            results: [
              for (var i = 1; i <= 6; i++)
                SearchResultItem(
                  albumId: '${page}_$i',
                  title: '作品 $page-$i',
                  coverUrl: '',
                  tags: const ['全彩'],
                ),
            ],
          );
    final controller = SearchResultsController(api: searchApi);
    final preferences = MobilePreferencesController();
    String? openedId;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMobileLightTheme(),
        home: MobileDiscoverPage(
          controller: controller,
          preferences: preferences,
          onOpenAlbum: (id, {heroTag}) => openedId = id,
        ),
      ),
    );

    await tester.enterText(find.byType(SearchBar), '全彩');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(controller.history.map((e) => e.query), ['全彩']);
    expect(find.text('作品 1-1'), findsOneWidget);

    // 滚动到底部触发无限滚动 loadMore()，再把底部提示滚动到视野内。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1500));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('已加载全部 12 项'),
      300,
      scrollable: find.byType(Scrollable).last,
    );

    expect(searchApi.queries.map((q) => q.page), [1, 2]);
    expect(find.text('已加载全部 12 项'), findsOneWidget);

    await tester.tap(find.text('作品 2-6'));
    await tester.pump();
    expect(openedId, '2_6');
    await tester.tap(find.byTooltip('清空'));
    await tester.pumpAndSettle();
    expect(controller.status, SearchStatus.idle);
    expect(find.text('作品 2-6'), findsNothing);
    expect(controller.history.single.query, '全彩');
  });

  testWidgets(
      'MobileAlbumGrid auto-loads next page when first page does not fill viewport',
      (tester) async {
    final searchApi = FakeSearchApi()
      ..responder = (query, page) => SearchResultPage(
            query: query,
            page: page,
            total: 4,
            pageCount: 2,
            results: [
              for (var i = 1; i <= 2; i++)
                SearchResultItem(
                  albumId: '${page}_$i',
                  title: '短列表 $page-$i',
                  coverUrl: '',
                  tags: const [],
                ),
            ],
          );
    final controller = SearchResultsController(api: searchApi);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMobileLightTheme(),
        home: MobileDiscoverPage(
          controller: controller,
          preferences: MobilePreferencesController(),
          onOpenAlbum: (_, {heroTag}) {},
        ),
      ),
    );

    await tester.enterText(find.byType(SearchBar), '测试');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(searchApi.queries.map((q) => q.page), [1, 2]);
    expect(find.text('短列表 2-2'), findsOneWidget);
    expect(find.text('已加载全部 4 项'), findsOneWidget);
  });

  testWidgets(
      'MobileAlbumGrid adapts height without overflow under 1.5x text scaling',
      (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMobileLightTheme(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 740),
            textScaler: TextScaler.linear(1.5),
          ),
          child: Scaffold(
            body: MobileAlbumGrid(
              items: const [
                SearchResultItem(
                  albumId: '100',
                  title: '一个非常非常长可能会换行的本子标题测试文本',
                  coverUrl: '',
                  tags: [],
                ),
                SearchResultItem(
                  albumId: '101',
                  title: '第二个也很长的标题文本用于验证大字体缩放不溢出',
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
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('JM100'), findsOneWidget);
  });

  testWidgets(
      'MobileAlbumDetailPage supports tag search, chapter status/tap sheet, long-press multiselect, and download sheet',
      (tester) async {
    final detailController = AlbumDetailController(api: _FakeAlbumApi());
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final book = Directory.systemTemp.createTempSync('jm-legacy-book-');
    addTearDown(() => book.deleteSync(recursive: true));
    final folder = Directory('${book.path}/02_第二话')..createSync();
    File('${folder.path}/00001.png').writeAsBytesSync(
      img.encodePng(img.Image(width: 16, height: 32)),
    );
    final downloadApi = FakeDownloadApi()
      ..history = [
        DownloadTask(
          taskId: 'done-124',
          albumId: '123',
          photoIds: const ['124'],
          status: 'completed',
          downloaded: 10,
          total: 10,
          error: '',
          outputDir: book.path,
          outputFormat: 'images',
        ),
      ];
    final downloadController = DownloadController(api: downloadApi);
    await downloadController.loadHistory();
    final searchCalls = <({String query, SearchType type})>[];
    await detailController.fetch('123');

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMobileLightTheme(),
        home: MobileAlbumDetailPage(
          controller: detailController,
          downloadController: downloadController,
          onSearch: (q, t) => searchCalls.add((query: q, type: t)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 不再显示调试副标题 photo 123456，而是展示已下载状态。
    expect(find.text('photo 123'), findsNothing);
    expect(find.text('已下载 · 图片'), findsOneWidget);

    // 点击标签跳转到标签搜索。
    await tester.tap(find.text('标签A'));
    await tester.pump();
    expect(searchCalls.single, (query: '标签A', type: SearchType.tag));

    // 普通点击未下载的第一话弹出单章操作菜单。
    await tester.tap(find.text('第一话'));
    await tester.pumpAndSettle();
    expect(find.text('下载本章'), findsOneWidget);
    expect(find.text('进入多选模式'), findsOneWidget);
    await tester.tap(find.text('进入多选模式'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 项'), findsOneWidget);
    expect(find.text('下载选中 (1)'), findsOneWidget);

    await tester.tap(find.text('第一话'));
    await tester.pumpAndSettle();
    expect(find.text('下载全部'), findsNothing);
    expect(find.text('下载选中 (0)'), findsOneWidget);
    await tester.tap(find.text('下载选中 (0)'));
    await tester.pumpAndSettle();
    expect(find.text('下载全本'), findsNothing);
    expect(downloadApi.created, isEmpty);
    await tester.tap(find.text('第一话'));
    await tester.pumpAndSettle();
    // 点击底栏弹出下载选项 BottomSheet，切换 PDF + 合并后提交下载。
    await tester.tap(find.text('下载选中 (1)'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('PDF'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合并为单个文件'));
    await tester.pump();
    await tester.tap(find.text('开始下载'));
    await tester.pumpAndSettle();

    expect(downloadApi.created.single.albumId, '123');
    expect(downloadApi.created.single.photoIds, ['123']);
    expect(downloadApi.created.single.output, 'pdf');
    expect(downloadApi.created.single.merge, isTrue);
  });

  testWidgets(
      'MobileDiscoverPage opens search history sheet from AppBar after loading results',
      (tester) async {
    final searchApi = FakeSearchApi();
    final controller = SearchResultsController(api: searchApi);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMobileLightTheme(),
        home: MobileDiscoverPage(
          controller: controller,
          preferences: MobilePreferencesController(),
          onOpenAlbum: (_, {heroTag}) {},
        ),
      ),
    );

    // 先做一次作者搜索，再切回综合搜索「单行本」，停留在已加载状态。
    await tester.tap(find.widgetWithText(ChoiceChip, '作者'));
    await tester.pump();
    await tester.enterText(find.byType(SearchBar), '画师X');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(SearchBar), '单行本');
    await tester.tap(find.widgetWithText(ChoiceChip, '综合'));
    await tester.pumpAndSettle();
    if (searchApi.queries.last.query != '单行本') {
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
    }

    // 从 AppBar 打开搜索记录底部弹窗。
    await tester.tap(find.byTooltip('搜索记录'));
    await tester.pumpAndSettle();

    final sheet = find.byType(BottomSheet);
    expect(
      find.descendant(of: sheet, matching: find.text('搜索记录')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('画师X')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('单行本')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.textContaining('作者 ·')),
      findsOneWidget,
    );

    // 点击历史中的「画师X」会恢复作者类型并重新搜索。
    await tester.tap(find.descendant(of: sheet, matching: find.text('画师X')));
    await tester.pumpAndSettle();
    expect(searchApi.queries.last.query, '画师X');
    expect(searchApi.queries.last.type, SearchType.author);

    // 再次打开弹窗删除单条并清空全部。
    await tester.tap(find.byTooltip('搜索记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除记录').first);
    await tester.pumpAndSettle();
    expect(controller.history.map((e) => e.query), ['单行本']);

    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '清空'));
    await tester.pumpAndSettle();

    expect(controller.history, isEmpty);
    expect(find.text('暂无搜索记录'), findsOneWidget);
  });
}
