import 'package:flutter/foundation.dart';

import '../../app/error_text.dart';
import '../search/models.dart';
import 'models.dart';

abstract class AuthApi {
  Future<AuthStatus> getAuthStatus();
  Future<AuthStatus> login(String username, String password);
  Future<AuthStatus> logout();
  Future<FavoritesPage> getFavorites({int page, String folderId});
}

enum FavoritesStatus {
  idle,
  loading,
  loaded,
  failed,
}

/// 管理登录会话与收藏列表。登录态由 worker 或直连存储持有并持久化，
/// 这里只缓存快照；收藏分页/无限滚动/收藏夹切换都会重新请求后端。
class FavoritesController extends ChangeNotifier {
  FavoritesController({required AuthApi api}) : _api = api;

  final AuthApi _api;

  AuthStatus auth = AuthStatus.loggedOut;
  bool authLoaded = false;
  bool loggingIn = false;
  bool loggingOut = false;
  String logoutError = '';
  int _authSeq = 0;
  Future<void>? _authPending;
  String loginError = '';

  FavoritesStatus status = FavoritesStatus.idle;
  FavoritesPage? page;
  String errorMessage = '';
  bool errorRetryable = true;
  bool loadingMore = false;
  String loadMoreError = '';
  String _folderId = '0';
  int _favoritesSeq = 0;

  String get folderId => _folderId;
  bool get hasMore => page != null && page!.page < page!.pageCount;

  /// 启动时询问后端是否已有持久化的登录会话。
  Future<void> loadAuthStatus({bool withFavorites = true}) async {
    if (!authLoaded) {
      await (_authPending ??= _restoreAuth().whenComplete(() => _authPending = null));
    }
    if (withFavorites && authLoaded && auth.loggedIn && status == FavoritesStatus.idle) {
      await loadFavorites();
    }
  }

  Future<void> _restoreAuth() async {
    final seq = ++_authSeq;
    try {
      final result = await _api.getAuthStatus();
      if (seq != _authSeq) return;
      auth = result;
    } catch (_) {
      if (seq != _authSeq) return;
      auth = AuthStatus.loggedOut;
    }
    authLoaded = true;
    notifyListeners();
  }

  /// 登录成功返回 true 并立即拉取收藏第一页；失败时把原因留在
  /// [loginError] 供登录表单展示。
  Future<bool> login(String username, String password) async {
    if (loggingIn || loggingOut) return false;
    _authSeq++;
    logoutError = '';
    loggingIn = true;
    loginError = '';
    notifyListeners();
    try {
      auth = await _api.login(username, password);
      authLoaded = true;
      loggingIn = false;
      notifyListeners();
      await loadFavorites();
      return true;
    } catch (error) {
      loggingIn = false;
      loginError = describeError(error);
      notifyListeners();
      return false;
    }
  }

  Future<void> logout() async {
    if (loggingOut || loggingIn) return;
    _authSeq++;
    _favoritesSeq++;
    loggingOut = true;
    loadingMore = false;
    logoutError = '';
    notifyListeners();
    try {
      auth = await _api.logout();
      authLoaded = true;
    } catch (error) {
      logoutError = '退出失败，请重新退出。${describeError(error)}';
      loggingOut = false;
      notifyListeners();
      return;
    }
    loggingOut = false;
    status = FavoritesStatus.idle;
    page = null;
    _folderId = '0';
    errorMessage = '';
    errorRetryable = true;
    loadingMore = false;
    loadMoreError = '';
    notifyListeners();
  }

  Future<void> loadFavorites({int page = 1, String? folderId}) async {
    final seq = ++_favoritesSeq;
    _folderId = folderId ?? _folderId;
    status = FavoritesStatus.loading;
    errorMessage = '';
    errorRetryable = true;
    loadingMore = false;
    loadMoreError = '';
    notifyListeners();
    try {
      final result = await _api.getFavorites(page: page, folderId: _folderId);
      if (seq != _favoritesSeq) {
        return;
      }
      this.page = result;
      status = FavoritesStatus.loaded;
    } catch (error) {
      if (seq != _favoritesSeq) {
        return;
      }
      status = FavoritesStatus.failed;
      errorMessage = describeError(error);
      errorRetryable = isRetryableError(error);
    }
    notifyListeners();
  }

  /// 追加加载下一页收藏并合并；供移动端无限滚动使用。
  Future<void> loadMore() async {
    final current = page;
    if (current == null ||
        loadingMore ||
        status != FavoritesStatus.loaded ||
        !hasMore) {
      return;
    }

    final seq = _favoritesSeq;
    loadingMore = true;
    loadMoreError = '';
    notifyListeners();

    try {
      final next = await _api.getFavorites(
        page: current.page + 1,
        folderId: _folderId,
      );
      if (seq != _favoritesSeq) {
        return;
      }
      final seenIds = current.results.map((e) => e.albumId).toSet();
      final merged = <SearchResultItem>[
        ...current.results,
        for (final item in next.results)
          if (seenIds.add(item.albumId)) item,
      ];
      page = FavoritesPage(
        page: next.page,
        total: next.total,
        pageCount: next.pageCount,
        folders: next.folders.isNotEmpty ? next.folders : current.folders,
        results: merged,
      );
    } catch (error) {
      if (seq != _favoritesSeq) {
        return;
      }
      loadMoreError = describeError(error);
    } finally {
      if (seq == _favoritesSeq) {
        loadingMore = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _authSeq++;
    _favoritesSeq++;
    super.dispose();
  }

  Future<void> goToPage(int page) => loadFavorites(page: page);

  Future<void> selectFolder(String folderId) =>
      loadFavorites(folderId: folderId);
}
