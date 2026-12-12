import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/features/album_detail/album_detail_controller.dart';
import 'package:jmdownloader_app/features/album_detail/models.dart';
import 'package:jmdownloader_app/features/favorites/favorites_controller.dart';
import 'package:jmdownloader_app/features/favorites/models.dart';
import 'package:jmdownloader_app/features/search/models.dart';
import 'package:jmdownloader_app/features/search/search_controller.dart';

class _ControlledSearchApi implements SearchApi {
  final Map<String, Completer<SearchResultPage>> completers = {};

  @override
  Future<SearchResultPage> search(
    String query, {
    int page = 1,
    SearchType type = SearchType.site,
  }) {
    final c = Completer<SearchResultPage>();
    completers[query] = c;
    return c.future;
  }
}

class _ControlledAlbumApi implements AlbumApi {
  final Map<String, Completer<AlbumDetail>> completers = {};

  @override
  Future<AlbumDetail> getAlbumDetail(String albumId) {
    final c = Completer<AlbumDetail>();
    completers[albumId] = c;
    return c.future;
  }
}

class _ControlledAuthApi implements AuthApi {
  final Map<String, Completer<FavoritesPage>> completers = {};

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
    final c = Completer<FavoritesPage>();
    completers[folderId] = c;
    return c.future;
  }
}

AlbumDetail _album(String id, String title) => AlbumDetail(
      albumId: id,
      title: title,
      url: '',
      coverUrl: '',
      authors: const [],
      tags: const [],
      description: '',
      pubDate: '',
      updateDate: '',
      pageCount: 1,
      episodes: const [],
    );

void main() {
  test('clearing a search invalidates late pages without erasing history', () async {
    final api = _ControlledSearchApi();
    final controller = SearchResultsController(api: api);
    final first = controller.search('old');
    controller.resetResults();
    api.completers['old']!.completeError(Exception('late error'));
    await first;
    expect(controller.status, SearchStatus.idle);
    final next = controller.search('new');
    api.completers['new']!.complete(const SearchResultPage(
      query: 'new', page: 1, total: 2, pageCount: 2, results: []));
    await next;
    final more = controller.loadMore();
    controller.resetResults();
    api.completers['new']!.complete(const SearchResultPage(
      query: 'new', page: 2, total: 2, pageCount: 2, results: []));
    await more;
    expect(controller.status, SearchStatus.idle);
    expect(controller.page, isNull);
    expect(controller.lastQuery, isEmpty);
    expect(controller.loadingMore, isFalse);
    expect(controller.history, hasLength(2));
  });

  test('SearchResultsController discards stale responses', () async {
    final api = _ControlledSearchApi();
    final controller = SearchResultsController(api: api);

    final first = controller.search('old');
    final second = controller.search('new');

    api.completers['new']!.complete(
      const SearchResultPage(
        query: 'new',
        page: 1,
        total: 1,
        pageCount: 1,
        results: [
          SearchResultItem(
            albumId: '2',
            title: '新结果',
            coverUrl: '',
            tags: [],
          ),
        ],
      ),
    );
    await second;

    api.completers['old']!.complete(
      const SearchResultPage(
        query: 'old',
        page: 1,
        total: 1,
        pageCount: 1,
        results: [
          SearchResultItem(
            albumId: '1',
            title: '旧结果',
            coverUrl: '',
            tags: [],
          ),
        ],
      ),
    );
    await first;

    expect(controller.page?.query, 'new');
    expect(controller.page?.results.single.title, '新结果');
  });

  test('AlbumDetailController clears previous album and discards stale fetches',
      () async {
    final api = _ControlledAlbumApi();
    final controller = AlbumDetailController(api: api);

    final first = controller.fetch('100');
    final second = controller.fetch('200');

    api.completers['200']!.complete(_album('200', '新本子'));
    await second;
    expect(controller.album?.albumId, '200');

    api.completers['100']!.complete(_album('100', '旧本子'));
    await first;
    expect(controller.album?.albumId, '200');
    expect(controller.album?.title, '新本子');
  });

  test('FavoritesController discards stale folder responses', () async {
    final api = _ControlledAuthApi();
    final controller = FavoritesController(api: api);

    final first = controller.selectFolder('1');
    final second = controller.selectFolder('2');

    api.completers['2']!.complete(
      const FavoritesPage(
        page: 1,
        total: 1,
        pageCount: 1,
        folders: [FavoriteFolder(folderId: '2', name: '二号夹')],
        results: [
          SearchResultItem(
            albumId: '22',
            title: '收藏2',
            coverUrl: '',
            tags: [],
          ),
        ],
      ),
    );
    await second;

    api.completers['1']!.complete(
      const FavoritesPage(
        page: 1,
        total: 1,
        pageCount: 1,
        folders: [FavoriteFolder(folderId: '1', name: '一号夹')],
        results: [
          SearchResultItem(
            albumId: '11',
            title: '收藏1',
            coverUrl: '',
            tags: [],
          ),
        ],
      ),
    );
    await first;

    expect(controller.page?.results.single.albumId, '22');
  });
}
