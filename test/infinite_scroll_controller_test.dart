import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/features/favorites/favorites_controller.dart';
import 'package:jmdownloader_app/features/favorites/models.dart';
import 'package:jmdownloader_app/features/search/models.dart';
import 'package:jmdownloader_app/features/search/search_controller.dart';

class _MockSearchApi implements SearchApi {
  final Map<(String, int), Completer<SearchResultPage>> pending = {};
  int calls = 0;

  @override
  Future<SearchResultPage> search(
    String query, {
    int page = 1,
    SearchType type = SearchType.site,
  }) {
    calls++;
    final completer = Completer<SearchResultPage>();
    pending[(query, page)] = completer;
    return completer.future;
  }
}

class _MockAuthApi implements AuthApi {
  final Map<(String, int), Completer<FavoritesPage>> pending = {};

  @override
  Future<AuthStatus> getAuthStatus() async =>
      const AuthStatus(loggedIn: true, username: 'alice');

  @override
  Future<AuthStatus> login(String username, String password) async =>
      AuthStatus(loggedIn: true, username: username);

  @override
  Future<AuthStatus> logout() async => AuthStatus.loggedOut;

  @override
  Future<FavoritesPage> getFavorites({
    int page = 1,
    String folderId = '0',
  }) {
    final completer = Completer<FavoritesPage>();
    pending[(folderId, page)] = completer;
    return completer.future;
  }
}

SearchResultItem _item(String id) => SearchResultItem(
      albumId: id,
      title: '本子-$id',
      coverUrl: '',
      tags: const [],
    );

void main() {
  test('SearchResultsController.loadMore appends deduplicated pages and stops at end',
      () async {
    final api = _MockSearchApi();
    final controller = SearchResultsController(api: api);

    final f1 = controller.search('全彩');
    api.pending[('全彩', 1)]!.complete(
      SearchResultPage(
        query: '全彩',
        page: 1,
        total: 3,
        pageCount: 2,
        results: [_item('1'), _item('2')],
      ),
    );
    await f1;
    expect(controller.hasMore, isTrue);

    final f2 = controller.loadMore();
    expect(controller.loadingMore, isTrue);
    api.pending[('全彩', 2)]!.complete(
      SearchResultPage(
        query: '全彩',
        page: 2,
        total: 3,
        pageCount: 2,
        // '2' 与第一页重叠，应当去重。
        results: [_item('2'), _item('3')],
      ),
    );
    await f2;

    expect(controller.loadingMore, isFalse);
    expect(controller.hasMore, isFalse);
    expect(controller.page!.results.map((e) => e.albumId), ['1', '2', '3']);

    // 已到末页后再次 loadMore 不再发请求。
    final callsBefore = api.calls;
    await controller.loadMore();
    expect(api.calls, callsBefore);
  });

  test('SearchResultsController.loadMore keeps existing items on error and discards stale loads',
      () async {
    final api = _MockSearchApi();
    final controller = SearchResultsController(api: api);

    final f1 = controller.search('q1');
    api.pending[('q1', 1)]!.complete(
      SearchResultPage(
        query: 'q1',
        page: 1,
        total: 4,
        pageCount: 2,
        results: [_item('1')],
      ),
    );
    await f1;

    // 下一页失败时保留已有数据，并记录 loadMoreError。
    final failLoad = controller.loadMore();
    api.pending[('q1', 2)]!.completeError(Exception('分页超时'));
    await failLoad;

    expect(controller.status, SearchStatus.loaded);
    expect(controller.page!.results.map((e) => e.albumId), ['1']);
    expect(controller.loadMoreError, '分页超时');

    // loadMore 进行中发起了新搜索，旧 loadMore 响应必须被丢弃。
    final staleMore = controller.loadMore();
    final freshSearch = controller.search('q2');

    api.pending[('q2', 1)]!.complete(
      SearchResultPage(
        query: 'q2',
        page: 1,
        total: 1,
        pageCount: 1,
        results: [_item('99')],
      ),
    );
    await freshSearch;

    api.pending[('q1', 2)]!.complete(
      SearchResultPage(
        query: 'q1',
        page: 2,
        total: 4,
        pageCount: 2,
        results: [_item('2')],
      ),
    );
    await staleMore;

    expect(controller.page!.query, 'q2');
    expect(controller.page!.results.map((e) => e.albumId), ['99']);
  });

  test('FavoritesController.loadMore appends pages, keeps folders, and drops stale responses',
      () async {
    final api = _MockAuthApi();
    final controller = FavoritesController(api: api);

    final f1 = controller.loadFavorites(folderId: '0');
    api.pending[('0', 1)]!.complete(
      FavoritesPage(
        page: 1,
        total: 3,
        pageCount: 2,
        folders: const [
          FavoriteFolder(folderId: '0', name: '全部'),
          FavoriteFolder(folderId: '5', name: '收藏夹A'),
        ],
        results: [_item('10')],
      ),
    );
    await f1;

    final f2 = controller.loadMore();
    api.pending[('0', 2)]!.complete(
      FavoritesPage(
        page: 2,
        total: 3,
        pageCount: 2,
        folders: const [],
        results: [_item('10'), _item('20')],
      ),
    );
    await f2;

    expect(controller.page!.results.map((e) => e.albumId), ['10', '20']);
    expect(controller.page!.folders.length, 2);

    // 切文件夹后，上一夹的 loadMore 响应应被丢弃。
    final f3 = controller.loadFavorites(folderId: '5');
    api.pending[('5', 1)]!.complete(
      FavoritesPage(
        page: 1,
        total: 2,
        pageCount: 2,
        folders: const [FavoriteFolder(folderId: '5', name: '收藏夹A')],
        results: [_item('50')],
      ),
    );
    await f3;

    final staleMore = controller.loadMore();
    final switchFolder = controller.selectFolder('0');
    api.pending[('0', 1)]!.complete(
      FavoritesPage(
        page: 1,
        total: 1,
        pageCount: 1,
        folders: const [FavoriteFolder(folderId: '0', name: '全部')],
        results: [_item('77')],
      ),
    );
    await switchFolder;

    api.pending[('5', 2)]!.complete(
      FavoritesPage(
        page: 2,
        total: 2,
        pageCount: 2,
        folders: const [],
        results: [_item('51')],
      ),
    );
    await staleMore;

    expect(controller.folderId, '0');
    expect(controller.page!.results.map((e) => e.albumId), ['77']);
  });
}
