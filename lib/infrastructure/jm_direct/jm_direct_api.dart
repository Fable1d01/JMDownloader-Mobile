import '../../features/album_detail/album_detail_controller.dart';
import '../../features/album_detail/models.dart';
import '../../features/download/download_controller.dart';
import '../../features/favorites/favorites_controller.dart';
import '../../features/favorites/models.dart';
import '../../features/search/models.dart';
import '../../features/search/search_controller.dart';
import '../../features/settings/models.dart';
import '../../features/settings/settings_controller.dart';
import 'jm_direct_store.dart';
import 'jm_mobile_client.dart';

/// 直连模式下的下载引擎抽象，将在 M3 由本地并发引擎 + 前台服务实现。
abstract class JmDownloadBackend implements DownloadApi {}

/// M1 阶段的占位下载后端：列表与清空返回空，发起任务给出明确提示。
class StubDownloadBackend implements JmDownloadBackend {
  const StubDownloadBackend();

  @override
  Future<DownloadTask> createDownload(
    String albumId,
    List<String> photoIds, {
    String output = 'images',
    bool? merge,
  }) async {
    throw const JmDirectException(
      '移动端下载引擎将在 M3 接入',
      code: 'download_not_ready',
      retryable: false,
    );
  }

  @override
  Future<DownloadTask> getDownload(String taskId) async {
    throw const JmDirectException(
      '移动端下载引擎将在 M3 接入',
      code: 'download_not_ready',
      retryable: false,
    );
  }

  @override
  Future<List<DownloadTask>> listDownloads() async => const <DownloadTask>[];

  @override
  Future<DownloadTask> cancelDownload(String taskId) async {
    throw const JmDirectException(
      '移动端下载引擎将在 M3 接入',
      code: 'download_not_ready',
      retryable: false,
    );
  }

  @override
  Future<DownloadTask> retryDownload(String taskId) async {
    throw const JmDirectException(
      '移动端下载引擎将在 M3 接入',
      code: 'download_not_ready',
      retryable: false,
    );
  }

  @override
  Future<void> deleteDownload(String taskId) async {}

  @override
  Future<List<String>> clearHistory() async => const <String>[];
}

/// 纯 Dart 直连适配器：同时实现全部 5 个核心业务 API 接口，
/// 与桌面端共享全部 Controller 与数据模型。
class JmDirectApi
    implements AlbumApi, AuthApi, DownloadApi, SearchApi, SettingsApi {
  JmDirectApi({
    required JmMobileClient client,
    JmDirectStore? store,
    JmDownloadBackend? downloadBackend,
  })  : _client = client,
        _store = store ?? MemoryDirectStore(),
        _downloadBackend = downloadBackend ?? const StubDownloadBackend();

  final JmMobileClient _client;
  final JmDirectStore _store;
  final JmDownloadBackend _downloadBackend;

  bool _sessionLoaded = false;
  AuthStatus _auth = AuthStatus.loggedOut;
  Future<void> _sessionOperation = Future<void>.value();

  Future<T> _inSessionOrder<T>(Future<T> Function() action) {
    final next = _sessionOperation.then((_) => action());
    _sessionOperation = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  static const int minMobileConcurrent = 1;
  static const int maxMobileConcurrent = 5;
  static const int minMobileThreads = minMobileImageThreads;
  static const int maxMobileThreads = maxMobileImageThreads;

  @override
  Future<AlbumDetail> getAlbumDetail(String albumId) =>
      _client.getAlbumDetail(albumId);

  Map<String, String> imageRequestHeaders([String? url]) =>
      _client.imageRequestHeaders(url);

  @override
  Future<SearchResultPage> search(
    String query, {
    int page = 1,
    SearchType type = SearchType.site,
  }) => _client.search(query, page: page, type: type);

  @override
  Future<AuthStatus> getAuthStatus() => _inSessionOrder(() async {
    if (!_sessionLoaded) {
      final session = await _store.loadSession();
      if (session.auth.loggedIn &&
          _client.restoreAuthCookies(session.origin, session.cookies)) {
        _auth = session.auth;
      }
      _sessionLoaded = true;
    }
    return _client.cookies.containsKey('AVS') ? _auth : AuthStatus.loggedOut;
  });

  @override
  Future<AuthStatus> login(String username, String password) =>
      _inSessionOrder(() async {
        final status = await _client.login(username, password);
        try {
          await _store.saveSession(
            JmDirectSession(
              auth: status,
              origin: _client.authOrigin,
              cookies: _client.authCookieSnapshot,
            ),
          );
        } catch (_) {
          _client.clearAuthCookies();
          _sessionLoaded = false;
          _auth = AuthStatus.loggedOut;
          rethrow;
        }
        _sessionLoaded = true;
        return _auth = status;
      });

  @override
  Future<AuthStatus> logout() => _inSessionOrder(() async {
    await _store.saveSession(JmDirectSession.empty);
    _sessionLoaded = true;
    return _auth = await _client.logout();
  });

  @override
  Future<FavoritesPage> getFavorites({
    int page = 1,
    String folderId = '0',
  }) async {
    if (!_sessionLoaded) {
      await getAuthStatus();
    }
    return _client.getFavorites(page: page, folderId: folderId);
  }

  @override
  Future<WorkerSettings> getSettings() => _store.loadSettings();

  @override
  Future<WorkerSettings> updateSettings({
    String? downloadDir,
    String? defaultOutputFormat,
    int? maxConcurrentDownloads,
    int? imageThreads,
    String? imageFormat,
    bool? defaultMerge,
  }) async {
    final current = await _store.loadSettings();
    final updated = current.copyWith(
      downloadDir: downloadDir,
      defaultOutputFormat: _normalizeOutputFormat(
        defaultOutputFormat ?? current.defaultOutputFormat,
      ),
      maxConcurrentDownloads: (maxConcurrentDownloads ??
              current.maxConcurrentDownloads)
          .clamp(minMobileConcurrent, maxMobileConcurrent),
      imageThreads:
          (imageThreads ?? current.imageThreads).clamp(minMobileThreads, maxMobileThreads),
      imageFormat: _normalizeImageFormat(imageFormat ?? current.imageFormat),
      defaultMerge: defaultMerge,
    );
    await _store.saveSettings(updated);
    return updated;
  }

  @override
  Future<DownloadTask> createDownload(
    String albumId,
    List<String> photoIds, {
    String output = 'images',
    bool? merge,
  }) =>
      _downloadBackend.createDownload(
        albumId,
        photoIds,
        output: output,
        merge: merge,
      );

  @override
  Future<DownloadTask> getDownload(String taskId) =>
      _downloadBackend.getDownload(taskId);

  @override
  Future<List<DownloadTask>> listDownloads() => _downloadBackend.listDownloads();

  @override
  Future<DownloadTask> cancelDownload(String taskId) =>
      _downloadBackend.cancelDownload(taskId);

  @override
  Future<DownloadTask> retryDownload(String taskId) =>
      _downloadBackend.retryDownload(taskId);

  @override
  Future<void> deleteDownload(String taskId) =>
      _downloadBackend.deleteDownload(taskId);

  @override
  Future<List<String>> clearHistory() => _downloadBackend.clearHistory();

  static String _normalizeOutputFormat(String value) {
    final lower = value.trim().toLowerCase();
    return switch (lower) {
      'pdf' || 'zip' => lower,
      _ => 'images',
    };
  }

  static String _normalizeImageFormat(String value) {
    final lower = value.trim().toLowerCase();
    return switch (lower) {
      'jpg' || 'jpeg' => 'jpg',
      'webp' => 'webp',
      _ => 'png',
    };
  }

  void close() {
    _client.close();
  }
}
