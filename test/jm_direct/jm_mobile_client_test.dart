import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmdownloader_app/features/search/search_controller.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_constants.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_crypto.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_mobile_client.dart';

const String _srcWebpB64 =
    'UklGRjoAAABXRUJQVlA4TC0AAAAvJAAcALmM6H/sIqL/AUVt20A9X+NPugSmIG0DFu1PTJri4W9MwAH+ZN37bw8A';

/// aid=422866 + 00002.webp -> num=14 的 Python 黄金 RGB SHA-256。
const String _expectedNum14RgbSha256 =
    'e47cf1d044384b52f206219c35187b535c4d0b6dc7140978f5a89ad97398d137';

String _domainList(List<String> hosts) => JmCrypto.encodeRespData(
  jsonEncode({'Server': hosts}),
  '',
  secret: JmConstants.apiDomainServerSecret,
);

void main() {
  test('invalid JSON and encrypted data rotate, business errors do not', () async {
    final dio = Dio();
    final hosts = <String>[];
    var business = false;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      hosts.add(options.uri.host);
      final body = business ? '{"code":404,"errorMsg":"gone"}' : switch (options.uri.host) {
        'a.test' => '{"code":',
        'b.test' => '{"code":200,"data":"not valid!"}',
        _ => '{"code":200,"data":{"name":"valid"}}',
      };
      handler.resolve(Response<String>(requestOptions:options,statusCode:200,data:body));
    }));
    final client = JmMobileClient(dio:dio,apiDomains:['a.test','b.test','c.test'],
        autoUpdateDomains:false);
    addTearDown(client.close);
    expect(await client.requestJson('/album'),{'name':'valid'});
    expect(hosts,['a.test','b.test','c.test']);
    hosts.clear();
    business=true;
    await expectLater(client.requestJson('/album'), throwsA(isA<JmDirectException>()
        .having((e)=>e.statusCode,'code',404)));
    expect(hosts,['a.test']);
  });

  test('bad image bodies rotate before accepting bytes, size violations stop', () async {
    final dio = Dio();
    final hosts = <String>[];
    var oversized = false;
    final png = img.encodePng(img.Image(width:16,height:16));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      hosts.add(options.uri.host);
      final body = switch (options.uri.host) {
        'a.test' => utf8.encode('<html>not a page</html>'),
        'b.test' => png.sublist(0, 16),
        _ => png,
      };
      handler.resolve(Response<ResponseBody>(requestOptions:options,statusCode:200,
          data:ResponseBody.fromBytes(body,200),
          headers: Headers.fromMap({if (oversized) 'content-length':['20000000']})));
    }));
    final client=JmMobileClient(dio:dio,imageDomains:['a.test','b.test','c.test']);
    addTearDown(client.close);
    expect(await client.downloadImageBytes('1','1.png'),png);
    expect(hosts,['a.test','b.test','c.test']);
    hosts.clear();
    oversized = true;
    await expectLater(client.downloadImageBytes('1','1.png'),throwsFormatException);
    expect(hosts,['a.test']);
  });

  test('cancel while streaming stops immediately without another host', () async {
    final server=await HttpServer.bind(InternetAddress.loopbackIPv4,0);
    final token=CancelToken();
    var hits=0;
    server.listen((r) async {
      hits++;
      r.response.add([0,1,2]);
      await r.response.flush();
      await Future<void>.delayed(const Duration(milliseconds:80));
      token.cancel();
    });
    final client=JmMobileClient(scheme:'http',imageDomains:[
      '127.0.0.1:${server.port}', 'localhost:${server.port}']);
    try {
      await expectLater(client.downloadImageBytes('1','1.png',cancelToken:token)
          .timeout(const Duration(seconds:3)),throwsA(isA<DioException>()
              .having(CancelToken.isCancel,'cancelled',true)));
      expect(hits,1);
    } finally {
      client.close();
      await server.close(force:true);
    }
  });

  test(
    'discovery rotates public reads while account requests stay pinned',
    () async {
      final requests = <RequestOptions>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            final discovery = JmConstants.domainServerUrls.contains(
              options.uri.toString(),
            );
            final body = discovery
                ? _domainList([
                    ' FRESH.EXAMPLE.COM ',
                    'fresh.example.com',
                    '127.0.0.1',
                    'localhost',
                    'machine.local',
                    'https://bad.example.com',
                    'bad.example.com:443',
                    'bad.example.com/path',
                    'u@bad.example.com',
                  ])
                : jsonEncode({
                    'code': 200,
                    'data': options.uri.path == '/album'
                        ? {'name': 'fixture'}
                        : {},
                  });
            handler.resolve(
              Response<String>(
                requestOptions: options,
                statusCode: options.uri.path == '/login' ? 503 : 200,
                data: body,
              ),
            );
          },
        ),
      );
      final client = JmMobileClient(dio: dio, apiDomains: ['auth.test']);
      addTearDown(client.close);
      expect(
        client.restoreAuthCookies(client.authOrigin, ['AVS=fixture; Path=/']),
        isTrue,
      );
      expect((await client.getAlbumDetail('42')).title, 'fixture');
      expect(client.apiDomains, ['fresh.example.com', 'auth.test']);
      await client.getFavorites();
      await expectLater(
        client.login('test-user', 'test-password'),
        throwsA(isA<JmDirectException>()),
      );
      final public = requests.where((r) => r.uri.host == 'fresh.example.com');
      expect(public.map((r) => r.uri.path), ['/setting', '/album']);
      expect(public.every((r) => r.method == 'GET' && r.data == null), isTrue);
      expect(public.every((r) => r.headers['Cookie'] == null), isTrue);
      final favorite = requests.singleWhere((r) => r.uri.path == '/favorite');
      expect(favorite.uri.host, 'auth.test');
      expect(favorite.headers['Cookie'], contains('AVS=fixture'));
      final login = requests.where((r) => r.uri.path == '/login').single;
      expect(login.uri.host, 'auth.test');
      expect(requests.every((r) => !r.followRedirects), isTrue);
    },
  );

  test(
    'retry refreshes failed lines at startup and after initialization',
    () async {
      var catalogHits = 0;
      var advertised = 'old.example.com';
      var reachable = '';
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (JmConstants.domainServerUrls.contains(options.uri.toString())) {
              catalogHits++;
              handler.resolve(
                Response<String>(
                  requestOptions: options,
                  statusCode: 200,
                  data: _domainList([advertised]),
                ),
              );
              return;
            }
            if (options.uri.host == 'auth.test') {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.connectionError,
                  error: const SocketException('Failed host lookup'),
                ),
              );
              return;
            }
            if (options.uri.host != reachable) {
              handler.resolve(
                Response<String>(
                  requestOptions: options,
                  statusCode: 404,
                  data: 'Retired',
                ),
              );
              return;
            }
            handler.resolve(
              Response<String>(
                requestOptions: options,
                statusCode: 200,
                data: jsonEncode({
                  'code': 200,
                  'data': {'name': 'fixture'},
                }),
              ),
            );
          },
        ),
      );
      final client = JmMobileClient(dio: dio, apiDomains: ['auth.test']);
      addTearDown(client.close);
      final failures = throwsA(
        isA<JmDirectException>().having(
          (e) => e.message,
          'message',
          allOf(contains('HTTP 404'), contains('DNS 解析失败')),
        ),
      );
      await expectLater(
        Future.wait([client.ensureInitialized(), client.ensureInitialized()]),
        failures,
      );
      expect(catalogHits, 1);
      advertised = reachable = 'new.example.com';
      expect((await client.getAlbumDetail('42')).title, 'fixture');
      expect(catalogHits, 2);
      advertised = reachable = 'newer.example.com';
      await expectLater(client.getAlbumDetail('42'), failures);
      expect((await client.getAlbumDetail('42')).title, 'fixture');
      expect(catalogHits, 3);
    },
  );

  test(
    'unavailable domain feeds leave the built-in public fallback usable',
    () async {
      final requests = <RequestOptions>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            final discovery = JmConstants.domainServerUrls.contains(
              options.uri.toString(),
            );
            handler.resolve(
              Response<String>(
                requestOptions: options,
                statusCode: discovery ? 302 : 200,
                data: discovery
                    ? _domainList(['unpublished.example.com'])
                    : jsonEncode({
                        'code': 200,
                        'data': {'name': 'fallback'},
                      }),
              ),
            );
          },
        ),
      );
      final client = JmMobileClient(dio: dio, apiDomains: ['fallback.test']);
      addTearDown(client.close);
      expect((await client.getAlbumDetail('42')).title, 'fallback');
      expect(client.apiDomains, ['fallback.test']);
      expect(requests.map((r) => r.uri.toString()), [
        ...JmConstants.domainServerUrls,
        'https://fallback.test/setting',
        'https://fallback.test/album?id=42',
      ]);
      expect(requests.every((r) => !r.followRedirects), isTrue);
    },
  );

  test('JmMobileClient initializes, fails over domain, fetches album/photo and decodes image',
      () async {
    const fixedTs = 1700566805;
    final seenRequests = <String>[];
    String? scrambleTokenHeader;
    String? albumCookieHeader;

    // 坏服务器：始终返回 500，用于验证多域名自动容灾。
    final badServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    badServer.listen((request) {
      request.response.statusCode = 500;
      request.response.write('internal error');
      request.response.close();
    });

    // 好服务器：模拟完整的加密移动端 API 与图片 CDN。
    final goodServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    goodServer.listen((request) {
      final path = request.uri.path;
      seenRequests.add(path);

      if (path == '/setting') {
        request.response.headers.add('set-cookie', 'setting=session123; Path=/');
        final data = JmCrypto.encodeRespData(
          jsonEncode({'jm3_version': '2.0.30'}),
          fixedTs,
        );
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'code': 200, 'data': data}))
          ..close();
        return;
      }

      if (path == '/album') {
        albumCookieHeader = request.headers.value('cookie');
        final data = JmCrypto.encodeRespData(
          jsonEncode({
            'id': 422866,
            'name': 'M0 测试本子',
            'author': ['作者甲'],
            'tags': ['全彩', '中文'],
            'description': '测试简介',
            'images': ['00001.webp', '00002.webp'],
            'series': [
              {'id': '422866', 'name': '第一话', 'sort': '1'},
            ],
          }),
          fixedTs,
        );
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'code': 200, 'data': data}))
          ..close();
        return;
      }

      if (path == '/chapter') {
        final data = JmCrypto.encodeRespData(
          jsonEncode({
            'id': 422866,
            'name': '第一话',
            'series_id': '422866',
            'images': ['00001.webp', '00002.webp'],
          }),
          fixedTs,
        );
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'code': 200, 'data': data}))
          ..close();
        return;
      }

      if (path == '/chapter_view_template') {
        scrambleTokenHeader = request.headers.value('token');
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.html
          ..write('<script>var scramble_id = 220980;</script>')
          ..close();
        return;
      }

      if (path == '/media/photos/422866/00002.webp') {
        request.response
          ..statusCode = 200
          ..add(base64.decode(_srcWebpB64))
          ..close();
        return;
      }

      request.response
        ..statusCode = 404
        ..close();
    });

    final client = JmMobileClient(
      scheme: 'http',
      autoUpdateDomains: false,
      apiDomains: [
        '127.0.0.1:${badServer.port}',
        '127.0.0.1:${goodServer.port}',
      ],
      imageDomains: [
        '127.0.0.1:${badServer.port}',
        '127.0.0.1:${goodServer.port}',
      ],
      nowSeconds: () => fixedTs,
    );

    try {
      final album = await client.getAlbumDetail('JM422866');
      expect(client.appVersion, '2.0.30');
      expect(client.cookies, isEmpty);
      expect(albumCookieHeader, contains('setting=session123'));
      expect(album.albumId, '422866');
      expect(album.title, 'M0 测试本子');
      expect(album.authors, ['作者甲']);
      expect(album.tags, ['全彩', '中文']);
      expect(album.episodes.single.photoId, '422866');

      final photo = await client.getPhotoDetail('422866');
      expect(photo.scrambleId, 220980);
      expect(
        scrambleTokenHeader,
        JmCrypto.tokenAndTokenParam(
          fixedTs,
          version: '2.0.30',
          secret: JmConstants.appTokenSecret2,
        ).token,
      );

      // 第二次请求 scramble_id 应命中缓存，不再请求网络。
      final scrambleHitsBefore =
          seenRequests.where((p) => p == '/chapter_view_template').length;
      expect(await client.getScrambleId('422866'), 220980);
      expect(
        seenRequests.where((p) => p == '/chapter_view_template').length,
        scrambleHitsBefore,
      );

      // 下载并反混淆第 2 张图（00002.webp -> num=14），与 Python 输出逐像素一致。
      final pngBytes = await client.downloadAndDecodeImage(photo, 1);
      final restored = img.decodePng(Uint8List.fromList(pngBytes))!;
      final rgbSha =
          sha256.convert(restored.convert(numChannels: 3).toUint8List()).toString();
      expect(rgbSha, _expectedNum14RgbSha256);
    } finally {
      client.close();
      await badServer.close(force: true);
      await goodServer.close(force: true);
    }
  });

  test('JmMobileClient handles search, redirect_aid, login, favorites, and logout',
      () async {
    const fixedTs = 1700566805;
    final searchParamsLog = <Map<String, String>>[];
    final favCookiesLog = <String?>[];

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = request.uri.path;
      final params = request.uri.queryParameters;

      void replyJson(Object data) {
        final encoded = JmCrypto.encodeRespData(jsonEncode(data), fixedTs);
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'code': 200, 'data': encoded}))
          ..close();
      }

      if (path == '/setting') {
        replyJson({'jm3_version': '2.0.26'});
        return;
      }

      if (path == '/search') {
        searchParamsLog.add(params);
        if (params['search_query'] == '422866') {
          replyJson({
            'search_query': '422866',
            'total': 1,
            'redirect_aid': '422866',
            'content': const [],
          });
          return;
        }
        replyJson({
          'search_query': params['search_query'],
          'total': 161,
          'content': [
            {
              'id': '101',
              'name': '搜索结果A',
              'tags': ['全彩'],
            },
          ],
        });
        return;
      }

      if (path == '/album') {
        replyJson({
          'id': 422866,
          'name': '重定向本子',
          'author': ['作者甲'],
          'tags': ['单行本'],
          'description': '',
          'images': ['00001.webp'],
          'series': const [],
        });
        return;
      }

      if (path == '/login') {
        final body = await utf8.decoder.bind(request).join();
        final form = Uri.splitQueryString(body);
        if (form['username'] == 'alice' && form['password'] == 'secret') {
          replyJson({'username': 'alice', 's': 'avs-token-999'});
        } else {
          replyJson({'message': '密码错误'});
        }
        return;
      }

      if (path == '/favorite') {
        favCookiesLog.add(request.headers.value('cookie'));
        replyJson({
          'total': 21,
          'folder_list': [
            {'FID': '12', 'name': '常看'},
          ],
          'list': [
            {'id': '888', 'name': '收藏本子'},
          ],
        });
        return;
      }

      request.response
        ..statusCode = 404
        ..close();
    });

    final client = JmMobileClient(
      scheme: 'http',
      autoUpdateDomains: false,
      apiDomains: ['127.0.0.1:${server.port}'],
      imageDomains: ['127.0.0.1:${server.port}'],
      nowSeconds: () => fixedTs,
    );

    try {
      // 未登录时请求收藏应立即被拒绝。
      await expectLater(
        () => client.getFavorites(),
        throwsA(
          isA<JmDirectException>().having((e) => e.code, 'code', 'not_logged_in'),
        ),
      );

      // 按作者/标签搜索映射为 main_tag=2 / 3。
      final page = await client.search('作者名', page: 2, type: SearchType.author);
      expect(searchParamsLog.last['main_tag'], '2');
      expect(searchParamsLog.last['page'], '2');
      expect(page.total, 161);
      expect(page.pageCount, 3);
      expect(page.results.single.albumId, '101');
      expect(page.results.single.tags, ['全彩']);

      await client.search('纯爱', type: SearchType.tag);
      expect(searchParamsLog.last['main_tag'], '3');

      // 车号重定向返回单条包装结果。
      final redirected = await client.search('422866');
      expect(redirected.total, 1);
      expect(redirected.pageCount, 1);
      expect(redirected.results.single.title, '重定向本子');

      // 登录保存 AVS 并能拉取收藏夹与列表。
      final auth = await client.login('alice', 'secret');
      expect(auth.loggedIn, isTrue);
      expect(auth.username, 'alice');
      expect(client.cookies['AVS'], 'avs-token-999');

      final favs = await client.getFavorites(page: 1, folderId: '12');
      expect(favCookiesLog.single, contains('AVS=avs-token-999'));
      expect(favs.pageCount, 2);
      expect(favs.folders.map((f) => '${f.folderId}:${f.name}'), [
        '0:全部',
        '12:常看',
      ]);
      expect(favs.results.single.albumId, '888');

      // 退出登录清除 AVS，之后再拉取收藏被拒绝。
      final afterLogout = await client.logout();
      expect(afterLogout.loggedIn, isFalse);
      await expectLater(
        () => client.getFavorites(),
        throwsA(
          isA<JmDirectException>().having((e) => e.code, 'code', 'not_logged_in'),
        ),
      );
    } finally {
      client.close();
      await server.close(force: true);
    }
  });
}
