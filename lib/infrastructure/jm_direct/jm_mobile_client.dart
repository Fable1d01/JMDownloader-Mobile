import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../features/album_detail/models.dart';
import '../../features/favorites/models.dart';
import '../../features/search/models.dart';
import 'jm_constants.dart';
import 'jm_cookie_jar.dart';
import 'jm_crypto.dart';
import 'jm_image_decoder.dart';
import 'jm_image_limits.dart';

/// 章节详情（移动端 `/chapter` + `/chapter_view_template` 组合结果）。
class JmPhotoDetail {
  const JmPhotoDetail({
    required this.photoId,
    required this.albumId,
    required this.title,
    required this.images,
    required this.scrambleId,
    required this.imageDomain,
  });

  final String photoId;
  final String albumId;
  final String title;
  final List<String> images;
  final int scrambleId;
  final String imageDomain;

  /// 构建第 [index] 张图片的完整下载地址。
  String imageUrl(int index, {String? domain, String scheme = 'https'}) {
    final imgName = images[index];
    final targetDomain = domain ?? imageDomain;
    return '$scheme://$targetDomain/media/photos/$photoId/$imgName';
  }
}

/// 禁漫移动端直连协议异常。
class JmDirectException implements Exception {
  const JmDirectException(
    this.message, {
    this.statusCode = 0,
    this.code = 'jm_direct_error',
    this.retryable = true,
  });

  final String message;
  final int statusCode;
  final String code;
  final bool retryable;

  @override
  String toString() => 'JmDirectException($code/$statusCode): $message';
}

/// 纯 Dart 实现的禁漫移动端 API 客户端（域名更新、会话初始化、
/// 本子详情、章节详情、搜索、登录收藏、图片下载与反混淆）。
class JmMobileClient {
  JmMobileClient({
    Dio? dio,
    List<String>? apiDomains,
    List<String>? imageDomains,
    this.scheme = 'https',
    this.autoUpdateDomains = true,
    this.connectTimeout = const Duration(seconds: 10),
    this.receiveTimeout = const Duration(seconds: 30),
    int Function()? nowSeconds,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: connectTimeout,
               receiveTimeout: receiveTimeout,
               validateStatus: (_) => true,
             ),
           ),
       _apiDomains = List<String>.from(
         apiDomains ?? JmConstants.defaultApiDomains,
       ),
       _fallbackApiDomains = List.unmodifiable(
         apiDomains ?? JmConstants.defaultApiDomains,
       ),
       _authDomain = apiDomains?.first ?? JmConstants.authDomain,
       _imageDomains = List<String>.from(
         imageDomains ?? JmConstants.defaultImageDomains,
       ),
       _nowSeconds = nowSeconds ?? _defaultNowSeconds;

  static int _defaultNowSeconds() =>
      DateTime.now().millisecondsSinceEpoch ~/ 1000;

  final Dio _dio;
  final String scheme;
  final bool autoUpdateDomains;
  final Duration connectTimeout;
  final Duration receiveTimeout;
  final int Function() _nowSeconds;

  List<String> _apiDomains;
  final List<String> _fallbackApiDomains;
  final String _authDomain;
  String get authOrigin => '$scheme://$_authDomain';
  final List<String> _imageDomains;
  late final _jar = JmCookieJar(authOrigin);
  int _cookieEpoch = 0;
  bool _loggedIn = false;
  final Map<String, int> _scrambleCache = <String, int>{};

  String _appVersion = JmConstants.defaultAppVersion;
  Future<void>? _initializing;
  bool _initialized = false;
  bool _authSettingReady = false;

  static final RegExp _scramblePattern = RegExp(r'var scramble_id = (\d+);');
  static final RegExp _hostname = RegExp(
    r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$',
  );
  static const _nonPublicTlds = {
    'localhost',
    'local',
    'internal',
    'arpa',
    'onion',
    'test',
    'invalid',
  };
  static const _publicPaths = {
    JmConstants.apiSetting,
    JmConstants.apiAlbum,
    JmConstants.apiChapter,
    JmConstants.apiScramble,
    JmConstants.apiSearch,
  };

  String get appVersion => _appVersion;
  List<String> get apiDomains => List<String>.unmodifiable(_apiDomains);
  Map<String, String> get cookies => {
    for (final cookie in _jar.forRequest(Uri.parse('$authOrigin/favorite')))
      cookie.name: cookie.value,
  };
  List<String> get authCookieSnapshot => _jar.authSnapshot();

  /// Public covers may redirect. Never attach API cookies to the image loader,
  /// even for an initially same-origin or user-supplied URL.
  Map<String, String> imageRequestHeaders([String? url]) =>
      JmConstants.imageHeaders(_apiDomains.first);

  /// 恢复已持久化的会话 Cookie（例如重启后恢复登录态）。
  bool restoreAuthCookies(String origin, List<String> saved) {
    clearAuthCookies();
    if (origin != authOrigin) return false;
    _jar.capture(Uri.parse('$authOrigin/'), saved);
    return _loggedIn = cookies.containsKey('AVS');
  }

  /// 清除登录态相关 Cookie，回到匿名会话。
  void clearAuthCookies() {
    _cookieEpoch++;
    _jar.clear();
    _loggedIn = false;
    _authSettingReady = false;
  }

  /// 拉取官方最新移动端 API 域名列表。失败时静默保留内置域名。
  Future<List<String>> fetchLatestApiDomains() async {
    for (final url in JmConstants.domainServerUrls) {
      try {
        final resp = await _dio.get<String>(
          url,
          options: Options(
            responseType: ResponseType.plain,
            followRedirects: false,
          ),
        );
        final raw = resp.data;
        if (resp.statusCode != 200 || raw == null || raw.isEmpty) {
          continue;
        }
        final decoded = JmCrypto.decodeRespData(
          raw,
          '',
          secret: JmConstants.apiDomainServerSecret,
        );
        final jsonMap = jsonDecode(decoded) as Map<String, Object?>;
        final servers = (jsonMap['Server'] as List<Object?>? ?? const [])
            .whereType<String>()
            .map((e) => e.trim().toLowerCase())
            .where(
              (host) =>
                  host.length <= 253 &&
                  _hostname.hasMatch(host) &&
                  !_nonPublicTlds.contains(host.split('.').last),
            )
            .toSet();
        if (servers.isNotEmpty) {
          _apiDomains = {...servers.take(8), ..._fallbackApiDomains}.toList();
          return apiDomains;
        }
      } catch (_) {
        continue;
      }
    }
    return const <String>[];
  }

  /// 初始化客户端：按需更新域名并调用 `/setting` 获取会话 Cookie 与最新版本号。
  Future<void> ensureInitialized() {
    if (_initialized) return Future<void>.value();
    return _initializing ??= _initialize().whenComplete(() {
      _initializing = null;
    });
  }

  Future<void> _initialize() async {
    if (autoUpdateDomains) await fetchLatestApiDomains();
    final data = await requestJson(JmConstants.apiSetting);
    if (data is Map<String, Object?>) {
      final serverVer = data['jm3_version']?.toString().trim() ?? '';
      if (serverVer.isNotEmpty &&
          _compareVersions(serverVer, _appVersion) > 0) {
        _appVersion = serverVer;
      }
    }
    _initialized = true;
  }

  /// 拉取本子详情（`/album?id=<albumId>`）。
  Future<void> _ready(CancelToken? cancelToken) async {
    if (cancelToken == null) return ensureInitialized();
    if (cancelToken.isCancelled) throw cancelToken.cancelError!;
    // Initialisation is shared with searches and other albums.
    if (!_initialized) {
      await Future.any<void>([
        ensureInitialized(),
        cancelToken.whenCancel.then<void>((error) => throw error),
      ]);
    }
  }

  static String formatAlbumDate(Object? value) {
    final raw = value?.toString().trim() ?? '';
    final seconds = int.tryParse(raw);
    if (seconds == null) return raw;
    if (seconds <= 0 || seconds > 253402300799) return '';
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true).toLocal();
    return "${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";
  }

  Future<AlbumDetail> getAlbumDetail(String rawAlbumId, {CancelToken? cancelToken}) async {
    await _ready(cancelToken);
    final albumId = _normalizeId(rawAlbumId);
    if (albumId.isEmpty) {
      throw const JmDirectException(
        '请输入有效的 JM ID',
        code: 'invalid_album_id',
        retryable: false,
      );
    }

    final decoded = await requestJson(
      JmConstants.apiAlbum,
      cancelToken: cancelToken,
      queryParameters: <String, Object?>{'id': albumId},
    );
    if (decoded is! Map<String, Object?> || decoded['name'] == null) {
      throw JmDirectException(
        '找不到对应的本子：JM$albumId',
        statusCode: 404,
        code: 'album_not_found',
        retryable: false,
      );
    }

    final title = decoded['name']?.toString().trim() ?? '';
    final authors = _stringList(decoded['author']);
    final tags = _stringList(decoded['tags']);
    final description = decoded['description']?.toString() ?? '';
    final images = _stringList(decoded['images']);
    final rawSeries = decoded['series'] as List<Object?>? ?? const [];

    final episodes = <AlbumEpisode>[];
    if (rawSeries.isNotEmpty) {
      for (var i = 0; i < rawSeries.length; i++) {
        final item = rawSeries[i];
        if (item is Map<String, Object?>) {
          final chapterTitle = item['name']?.toString().trim() ?? '';
          episodes.add(
            AlbumEpisode(
              photoId: item['id']?.toString() ?? '',
              sortOrder:
                  int.tryParse(item['sort']?.toString() ?? '') ?? (i + 1),
              title: chapterTitle.isEmpty ? '第 ${i + 1} 话' : chapterTitle,
            ),
          );
        }
      }
    } else {
      episodes.add(
        AlbumEpisode(
          photoId: albumId,
          sortOrder: 1,
          title: title.isEmpty ? '第 1 话' : title,
        ),
      );
    }

    final coverDomain = _imageDomains.first;
    return AlbumDetail(
      albumId: albumId,
      title: title,
      url: 'https://18comic.vip/album/$albumId/',
      coverUrl: '$scheme://$coverDomain/media/albums/${albumId}_3x4.jpg',
      authors: authors,
      tags: tags,
      description: description,
      pubDate: formatAlbumDate(decoded['addtime']),
      updateDate: '',
      // The API's image list is chapter-scoped, not a multi-chapter total.
      pageCount: episodes.length == 1 ? images.length : 0,
      episodes: episodes,
    );
  }

  /// 搜索本子（`/search`），支持综合/作品名/作者/标签四类，并自动处理车号重定向。
  Future<SearchResultPage> search(
    String query, {
    int page = 1,
    SearchType type = SearchType.site,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      throw const JmDirectException(
        '请输入搜索关键词',
        statusCode: 400,
        code: 'invalid_search_query',
        retryable: false,
      );
    }
    await ensureInitialized();
    final safePage = page < 1 ? 1 : page;
    final mainTag = switch (type) {
      SearchType.site => 0,
      SearchType.work => 1,
      SearchType.author => 2,
      SearchType.tag => 3,
    };

    final decoded = await requestJson(
      JmConstants.apiSearch,
      queryParameters: <String, Object?>{
        'main_tag': mainTag,
        'search_query': trimmed,
        'page': safePage,
        'o': 'mr',
        't': 'a',
      },
    );
    if (decoded is! Map<String, Object?>) {
      throw const JmDirectException('搜索返回格式异常');
    }

    final redirectAid = decoded['redirect_aid']?.toString().trim() ?? '';
    if (redirectAid.isNotEmpty) {
      final album = await getAlbumDetail(redirectAid);
      return SearchResultPage(
        query: trimmed,
        page: 1,
        total: 1,
        pageCount: 1,
        results: <SearchResultItem>[
          SearchResultItem(
            albumId: album.albumId,
            title: album.title,
            coverUrl: album.coverUrl,
            tags: album.tags,
          ),
        ],
      );
    }

    final rawContent = decoded['content'] as List<Object?>? ?? const [];
    final items = _parseCardItems(rawContent);
    final total = _parseInt(decoded['total'], fallback: items.length);
    const pageSize = 80;
    final pageCount = total > 0 ? ((total + pageSize - 1) ~/ pageSize) : 1;

    return SearchResultPage(
      query: trimmed,
      page: safePage,
      total: total,
      pageCount: pageCount < 1 ? 1 : pageCount,
      results: items,
    );
  }

  /// 登录禁漫账号（POST `/login`），成功后把 `AVS` 写入会话 Cookie。
  Future<AuthStatus> login(String username, String password) async {
    final user = username.trim();
    if (user.isEmpty || password.isEmpty) {
      throw const JmDirectException(
        '请输入用户名和密码',
        statusCode: 400,
        code: 'invalid_credentials',
        retryable: false,
      );
    }
    await ensureInitialized();
    if (!_authSettingReady) {
      await requestJson(JmConstants.apiSetting, authOnly: true);
    }
    final decoded = await requestJson(
      JmConstants.apiLogin,
      formData: <String, Object?>{'username': user, 'password': password},
      isPost: true,
    );
    if (decoded is! Map<String, Object?>) {
      throw const JmDirectException(
        '登录失败，服务器返回异常',
        statusCode: 401,
        code: 'login_failed',
        retryable: false,
      );
    }
    final sessionToken = decoded['s']?.toString().trim() ?? '';
    if (sessionToken.isEmpty) {
      final msg = decoded['message']?.toString().trim() ?? '用户名或密码错误';
      throw JmDirectException(
        msg,
        statusCode: 401,
        code: 'login_failed',
        retryable: false,
      );
    }
    _cookieEpoch++;
    _jar.setLoginToken(sessionToken);
    _loggedIn = true;
    final resolvedName = decoded['username']?.toString().trim() ?? '';
    return AuthStatus(
      loggedIn: true,
      username: resolvedName.isEmpty ? user : resolvedName,
    );
  }

  /// 退出登录，移除本地 `AVS` 会话 Cookie。
  Future<AuthStatus> logout() async {
    clearAuthCookies();
    return AuthStatus.loggedOut;
  }

  /// 拉取当前登录账号的收藏列表与收藏夹（GET `/favorite`）。
  Future<FavoritesPage> getFavorites({
    int page = 1,
    String folderId = '0',
  }) async {
    if (!_loggedIn || !cookies.containsKey('AVS')) {
      throw const JmDirectException(
        '请先登录账号',
        statusCode: 401,
        code: 'not_logged_in',
        retryable: false,
      );
    }
    await ensureInitialized();
    final safePage = page < 1 ? 1 : page;
    final decoded = await requestJson(
      JmConstants.apiFavorite,
      queryParameters: <String, Object?>{
        'page': safePage,
        'folder_id': folderId,
        'o': 'mr',
      },
    );
    if (decoded is! Map<String, Object?>) {
      throw const JmDirectException('获取收藏列表失败');
    }

    final rawList = decoded['list'] as List<Object?>? ?? const [];
    final items = _parseCardItems(rawList);
    final total = _parseInt(decoded['total'], fallback: items.length);
    const pageSize = 20;
    final pageCount = total > 0 ? ((total + pageSize - 1) ~/ pageSize) : 1;

    final rawFolders = decoded['folder_list'] as List<Object?>? ?? const [];
    final folders = <FavoriteFolder>[
      const FavoriteFolder(folderId: '0', name: '全部'),
    ];
    for (final raw in rawFolders) {
      if (raw is Map<String, Object?>) {
        final fid = (raw['FID'] ?? raw['0'] ?? '').toString().trim();
        final name = (raw['name'] ?? raw['2'] ?? '').toString().trim();
        if (fid.isNotEmpty && fid != '0') {
          folders.add(FavoriteFolder(folderId: fid, name: name));
        }
      }
    }

    return FavoritesPage(
      page: safePage,
      total: total,
      pageCount: pageCount < 1 ? 1 : pageCount,
      folders: folders,
      results: items,
    );
  }

  List<SearchResultItem> _parseCardItems(List<Object?> rawItems) {
    final coverDomain = _imageDomains.first;
    final results = <SearchResultItem>[];
    for (final raw in rawItems) {
      if (raw is! Map<String, Object?>) {
        continue;
      }
      final id = raw['id']?.toString().trim() ?? '';
      if (id.isEmpty) {
        continue;
      }
      final title = raw['name']?.toString().trim() ?? '';
      final rawTags = raw['tags'];
      final tags = rawTags is List<Object?>
          ? rawTags.map((e) => e.toString()).toList(growable: false)
          : const <String>[];
      results.add(
        SearchResultItem(
          albumId: id,
          title: title,
          coverUrl: '$scheme://$coverDomain/media/albums/${id}_3x4.jpg',
          tags: tags,
        ),
      );
    }
    return results;
  }

  static int _parseInt(Object? value, {int fallback = 0}) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse(value?.toString() ?? '') ?? fallback;
  }

  /// 拉取章节详情（`/chapter?id=<photoId>`）并按需解析 `scramble_id`。
  Future<JmPhotoDetail> getPhotoDetail(
    String rawPhotoId, {
    bool fetchScrambleId = true,
    CancelToken? cancelToken,
  }) async {
    await _ready(cancelToken);
    final photoId = _normalizeId(rawPhotoId);
    if (photoId.isEmpty) {
      throw const JmDirectException(
        '无效的章节 ID',
        code: 'invalid_photo_id',
        retryable: false,
      );
    }

    final decoded = await requestJson(
      JmConstants.apiChapter,
      cancelToken: cancelToken,
      queryParameters: <String, Object?>{'id': photoId},
    );
    if (decoded is! Map<String, Object?> || decoded['name'] == null) {
      throw JmDirectException(
        '找不到对应的章节：$photoId',
        statusCode: 404,
        code: 'photo_not_found',
        retryable: false,
      );
    }

    final seriesId = decoded['series_id']?.toString() ?? '0';
    final albumId = (seriesId.isEmpty || seriesId == '0') ? photoId : seriesId;
    final scrambleId = fetchScrambleId
        ? await getScrambleId(photoId, albumId: albumId, cancelToken: cancelToken)
        : JmConstants.scramble220980;

    return JmPhotoDetail(
      photoId: photoId,
      albumId: albumId,
      title: decoded['name']?.toString().trim() ?? '',
      images: _stringList(decoded['images']),
      scrambleId: scrambleId,
      imageDomain: _imageDomains.first,
    );
  }

  /// 获取图片分割阈值 `scramble_id`（带内存缓存）。
  Future<int> getScrambleId(String rawPhotoId, {String? albumId, CancelToken? cancelToken}) async {
    final photoId = _normalizeId(rawPhotoId);
    final cachedByPhoto = _scrambleCache[photoId];
    if (cachedByPhoto != null) {
      return cachedByPhoto;
    }
    if (albumId != null && _scrambleCache.containsKey(albumId)) {
      return _scrambleCache[albumId]!;
    }

    final text = await _requestRaw(
      JmConstants.apiScramble,
      queryParameters: <String, Object?>{
        'id': photoId,
        'mode': 'vertical',
        'page': '0',
        'app_img_shunt': '1',
        'express': 'off',
        'v': _nowSeconds().toString(),
      },
      useContentSecret: true,
      cancelToken: cancelToken,
      parse: (text) => text,
    );

    final match = _scramblePattern.firstMatch(text);
    final parsed = match != null
        ? int.tryParse(match.group(1)!) ?? JmConstants.scramble220980
        : JmConstants.scramble220980;

    _scrambleCache[photoId] = parsed;
    if (albumId != null) {
      _scrambleCache[albumId] = parsed;
    }
    return parsed;
  }

  Future<Uint8List> downloadImageBytes(
    String photoId, String imageName, {String? preferredDomain, CancelToken? cancelToken}
  ) => _downloadImage(photoId, imageName, preferredDomain, cancelToken, (bytes) async {
    await JmImageDecoder.decodePage(bytes, scrambleId: 0, aid: 0,
        filename: '', checkpoint: true);
    return bytes;
  });

  Future<({Uint8List bytes, String extension})> downloadPage(
    JmPhotoDetail photo, String imageName, {
    required String outputFormat, CancelToken? cancelToken,
  }) => _downloadImage(photo.photoId, imageName, photo.imageDomain, cancelToken,
    (bytes) => JmImageDecoder.decodePage(
      bytes, scrambleId: photo.scrambleId, aid: int.parse(photo.photoId),
      filename: imageName, outputFormat: outputFormat,
    ),
  );

  /// A 200 response is not a successful page until its contents decode.
  Future<T> _downloadImage<T>(
    String photoId, String imageName, String? preferredDomain,
    CancelToken? cancelToken, Future<T> Function(Uint8List) decode,
  ) async {
    final domains = {
      if (preferredDomain != null && preferredDomain.isNotEmpty) preferredDomain,
      ..._imageDomains,
    };
    var reason = '没有图片线路';
    var retryable = false;
    for (final domain in domains) {
      if (cancelToken?.isCancelled == true) throw cancelToken!.cancelError!;
      try {
        final resp = await _dio.get<ResponseBody>(
          '$scheme://$domain/media/photos/$photoId/$imageName',
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            headers: JmConstants.imageHeaders(_apiDomains.first),
          ),
        );
        final body = resp.data;
        final status = resp.statusCode ?? 0;
        if (status != 200 || body == null) {
          if (body != null) await body.stream.listen(null).cancel();
          reason = 'HTTP $status';
          retryable |= status == 0 || status == 200 || status == 408 ||
              status == 429 || status >= 500;
          continue;
        }
        final bytes = await JmImageLimits.read(body.stream,
            declaredLength: int.tryParse(resp.headers.value('content-length') ?? ''));
        if (cancelToken?.isCancelled == true) throw cancelToken!.cancelError!;
        return await decode(bytes);
      } on JmImageLimitException {
        rethrow;
      } on FormatException {
        reason = '图片内容无效';
        retryable = true;
      } on DioException catch (error) {
        if (CancelToken.isCancel(error)) rethrow;
        reason = _failureReason(error);
        retryable = true;
      } on IOException {
        reason = '连接中断';
        retryable = true;
      }
    }
    throw JmDirectException('图片下载失败：$reason',
        code: 'image_download_failed', retryable: retryable);
  }

  Future<Uint8List> downloadAndDecodeImage(
    JmPhotoDetail photo, int index, {String outputFormat = 'png'}
  ) async => (await downloadPage(
    photo, photo.images[index], outputFormat: outputFormat,
  )).bytes;

  /// 发送移动端 API 请求并解密 `data` 字段返回 JSON 对象。
  Future<Object?> requestJson(
    String path, {
    Map<String, Object?>? queryParameters,
    Map<String, Object?>? formData,
    bool isPost = false,
    bool authOnly = false,
    CancelToken? cancelToken,
  }) async {
    final ts = _nowSeconds();
    return _requestRaw<Object?>(
      path,
      queryParameters: queryParameters,
      formData: formData,
      isPost: isPost,
      authOnly: authOnly,
      timestamp: ts,
      cancelToken: cancelToken,
      parse: (body) => _decodeEnvelope(body, ts),
    );
  }

  static Object? _decodeEnvelope(String body, int ts) {
    final envelope = jsonDecode(body);
    if (envelope is! Map<String, Object?> || !envelope.containsKey('code')) {
      throw const FormatException('无效的 API 响应');
    }
    final code = envelope['code'];
    if (code != 200) {
      final errMsg = envelope['errorMsg']?.toString() ?? 'API 返回错误 ($code)';
      throw JmDirectException(
        errMsg,
        statusCode: code is int ? code : 500,
        code: 'api_error',
      );
    }

    if (!envelope.containsKey('data')) throw const FormatException('缺少 API 数据');
    final encoded = envelope['data'];
    if (encoded is! String || encoded.isEmpty) {
      return encoded;
    }
    final plainJson = JmCrypto.decodeRespData(encoded, ts);
    return jsonDecode(plainJson);
  }

  Future<T> _requestRaw<T>(
    String path, {
    Map<String, Object?>? queryParameters,
    Map<String, Object?>? formData,
    bool isPost = false,
    bool authOnly = false,
    bool useContentSecret = false,
    int? timestamp,
    CancelToken? cancelToken,
    required T Function(String) parse,
  }) async {
    final ts = timestamp ?? _nowSeconds();
    final secret = useContentSecret
        ? JmConstants.appTokenSecret2
        : JmConstants.appTokenSecret;
    final signed = JmCrypto.tokenAndTokenParam(
      ts,
      version: _appVersion,
      secret: secret,
    );

    final headers = <String, String>{
      ...JmConstants.appHeadersTemplate,
      'token': signed.token,
      'tokenparam': signed.tokenParam,
    };
    final epoch = _cookieEpoch;
    final failures = <String, int>{};
    final authenticated =
        authOnly || isPost || formData != null || !_publicPaths.contains(path);
    final destinations = authenticated
        ? [_authDomain]
        : List<String>.of(_apiDomains);
    for (final domain in destinations) {
      if (cancelToken?.isCancelled == true) throw cancelToken!.cancelError!;
      final uri = Uri.parse('$scheme://$domain').replace(path: path);
      final url = uri.toString();
      final outgoing = epoch == _cookieEpoch ? _jar.forRequest(uri) : const [];
      final scopedHeaders = {
        ...headers,
        if (outgoing.isNotEmpty)
          'Cookie': outgoing.map((c) => '${c.name}=${c.value}').join('; '),
      };
      try {
        final Response<String> resp = isPost
            ? await _dio.post<String>(
                url,
                cancelToken: cancelToken,
                queryParameters: queryParameters,
                data: formData,
                options: Options(
                  headers: scopedHeaders,
                  followRedirects: false,
                  contentType: Headers.formUrlEncodedContentType,
                  responseType: ResponseType.plain,
                ),
              )
            : await _dio.get<String>(
                url,
                cancelToken: cancelToken,
                queryParameters: queryParameters,
                options: Options(
                  headers: scopedHeaders,
                  followRedirects: false,
                  responseType: ResponseType.plain,
                ),
              );

        final statusCode = resp.statusCode ?? 0;
        if (statusCode < 200 ||
            statusCode >= 500 ||
            statusCode == 403 ||
            (path == JmConstants.apiSetting && statusCode >= 400) ||
            (statusCode >= 300 && statusCode < 400)) {
          throw JmDirectException('HTTP $statusCode', statusCode: statusCode);
        }

        final text = resp.data ?? '';
        if (statusCode >= 400 && !text.trimLeft().startsWith('{')) {
          throw JmDirectException('HTTP $statusCode', statusCode: statusCode);
        }
        final decoded = parse(text);
        if (epoch == _cookieEpoch && statusCode >= 200 && statusCode < 300) {
          _jar.capture(uri, resp.headers['set-cookie'] ?? const []);
          if (domain == _authDomain && path == JmConstants.apiSetting) {
            _authSettingReady = true;
          }
        }
        return decoded;
      } catch (error) {
        if (error is DioException && CancelToken.isCancel(error)) rethrow;
        if (error is JmDirectException && error.code == 'api_error') rethrow;
        final reason = _failureReason(error);
        if (authenticated) {
          throw JmDirectException(
            '认证主机请求失败（$reason）',
            statusCode: error is JmDirectException ? error.statusCode : 0,
          );
        }
        failures.update(reason, (count) => count + 1, ifAbsent: () => 1);
      }
    }

    // 下次从详情页重试时重新拉取线路，包括本次初始化成功后才失效的情况。
    _initialized = false;
    final summary = failures.entries
        .map((e) => '${e.value} 条${e.key}')
        .join('，');
    throw JmDirectException('${destinations.length} 条 API 线路均请求失败（$summary）');
  }

  static String _failureReason(Object error) {
    if (error is JmDirectException) return error.message;
    if (error is FormatException) return '响应内容损坏';
    if (error is! DioException) return '请求异常';
    final cause = error.error;
    if (cause is SocketException &&
        cause.message.toLowerCase().contains('host lookup')) {
      return 'DNS 解析失败';
    }
    if (cause is HandshakeException) return 'TLS 握手失败';
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.transformTimeout => '请求超时',
      DioExceptionType.badCertificate => '证书校验失败',
      DioExceptionType.badResponse => 'HTTP ${error.response?.statusCode}',
      DioExceptionType.connectionError => '连接失败',
      DioExceptionType.cancel => '请求已取消',
      DioExceptionType.unknown => '请求异常',
    };
  }

  static String _normalizeId(String input) {
    return RegExp(r'\d+').allMatches(input).map((m) => m.group(0) ?? '').join();
  }

  static List<String> _stringList(Object? value) {
    if (value is! List<Object?>) {
      return const <String>[];
    }
    return value.map((e) => e.toString()).toList(growable: false);
  }

  static int _compareVersions(String a, String b) {
    final pa = a.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final pb = b.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final len = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < len; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) {
        return va.compareTo(vb);
      }
    }
    return 0;
  }

  void close() {
    _dio.close(force: true);
  }
}
