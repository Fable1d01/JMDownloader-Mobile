import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/features/settings/settings_controller.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_crypto.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_direct_api.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_direct_store.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_mobile_client.dart';

import '../support/fake_download_api.dart';

class _TestDownloadBackend extends FakeDownloadApi
    implements JmDownloadBackend {}

class _ClearFailureStore extends JsonFileDirectStore {
  _ClearFailureStore(Directory dir) : super(directory: dir);
  bool failClear = false;

  @override
  Future<void> saveSession(JmDirectSession session) {
    if (!session.auth.loggedIn && failClear) throw StateError('storage unavailable');
    return super.saveSession(session);
  }
}

void main() {
  test('file settings fail closed and can be retried without losing edits', () async {
    final temp = await Directory.systemTemp.createTemp('settings-retry-');
    addTearDown(() => temp.delete(recursive: true));
    final store = JsonFileDirectStore(directory: temp, defaultDownloadDir: 'first-run');
    final api = JmDirectApi(
      client: JmMobileClient(autoUpdateDomains: false),
      store: store,
      downloadBackend: _TestDownloadBackend(),
    );
    addTearDown(api.close);
    final controller = SettingsController(api: api);
    addTearDown(controller.dispose);
    final file = File('${temp.path}/settings.json');
    await controller.load();
    expect(controller.settings!.downloadDir, 'first-run');
    expect(await file.exists(), isFalse);
    for (final invalid in ['', '{broken', '[]']) {
      await file.writeAsString(invalid);
      await controller.load();
      expect(controller.status, SettingsStatus.failed);
      expect(await controller.save(imageFormat: 'png'), isFalse);
      await expectLater(api.updateSettings(imageFormat: 'png'), throwsFormatException);
      expect(await file.readAsString(), invalid);
    }
    await file.delete();
    final wrongType = await Directory(file.path).create();
    await controller.load();
    expect(controller.status, SettingsStatus.failed);
    await wrongType.delete();
    await file.writeAsString('{"download_dir":"retained","image_format":"jpg"}');
    expect(await controller.save(imageFormat: 'png'), isFalse);
    await controller.load();
    expect(controller.status, SettingsStatus.loaded);
    expect(controller.settings!.downloadDir, 'retained');
    expect(await controller.save(imageFormat: 'png'), isTrue);
    final saved = await store.loadSettings();
    expect(saved.downloadDir, 'retained');
    expect(saved.imageFormat, 'png');
  });

  test('JmDirectApi persists login session across instances and clamps settings',
      () async {
    const fixedTs = 1700566805;
    final tempDir = Directory.systemTemp.createTempSync('jm_direct_store_');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);

    server.listen((request) async {
      final path = request.uri.path;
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
      if (path == '/login') {
        replyJson({'username': 'alice', 's': 'persisted-avs-1'});
        return;
      }
      if (path == '/favorite') {
        final cookie = request.headers.value('cookie') ?? '';
        if (!cookie.contains('AVS=persisted-avs-1')) {
          request.response
            ..statusCode = 403
            ..write('missing cookie')
            ..close();
          return;
        }
        replyJson({
          'total': 1,
          'folder_list': const [],
          'list': [
            {'id': '777', 'name': '持久化收藏'},
          ],
        });
        return;
      }
      request.response
        ..statusCode = 404
        ..close();
    });

    JmMobileClient makeClient() => JmMobileClient(
          scheme: 'http',
          autoUpdateDomains: false,
          apiDomains: ['127.0.0.1:${server.port}'],
          imageDomains: ['127.0.0.1:${server.port}'],
          nowSeconds: () => fixedTs,
        );

    final store1 = JsonFileDirectStore(directory: tempDir);
    final api1 = JmDirectApi(
      client: makeClient(),
      store: store1,
      downloadBackend: _TestDownloadBackend(),
    );

    try {
      final auth = await api1.login('alice', 'secret');
      expect(auth.loggedIn, isTrue);
      expect(auth.username, 'alice');

      final updated = await api1.updateSettings(
        downloadDir: '/storage/emulated/0/Download/JM',
        defaultOutputFormat: 'PDF',
        maxConcurrentDownloads: 99,
        imageThreads: 0,
        imageFormat: 'jpeg',
        defaultMerge: true,
      );
      expect(updated.downloadDir, '/storage/emulated/0/Download/JM');
      expect(updated.defaultOutputFormat, 'pdf');
      expect(updated.maxConcurrentDownloads, JmDirectApi.maxMobileConcurrent);
      expect(updated.imageThreads, JmDirectApi.minMobileThreads);
      expect(updated.imageFormat, 'jpg');
      expect(updated.defaultMerge, isTrue);
    } finally {
      api1.close();
    }

    // 模拟冷启动：新建 store/client/api 实例，应自动恢复会话并拉取收藏。
    final store2 = _ClearFailureStore(tempDir);
    final api2 = JmDirectApi(
      client: makeClient(),
      store: store2,
      downloadBackend: _TestDownloadBackend(),
    );
    try {
      final restoredAuth = await api2.getAuthStatus();
      expect(restoredAuth.loggedIn, isTrue);
      expect(restoredAuth.username, 'alice');

      final favs = await api2.getFavorites();
      expect(favs.results.single.albumId, '777');
      expect(favs.results.single.title, '持久化收藏');

      final restoredSettings = await api2.getSettings();
      expect(restoredSettings.defaultOutputFormat, 'pdf');
      expect(restoredSettings.maxConcurrentDownloads, 5);
      expect(restoredSettings.imageFormat, 'jpg');
      store2.failClear = true;
      await expectLater(api2.logout(), throwsStateError);
      expect((await api2.getAuthStatus()).loggedIn, isTrue);
      expect((await store2.loadSession()).auth.loggedIn, isTrue);
      store2.failClear = false;
      expect((await api2.logout()).loggedIn, isFalse);
      expect((await store2.loadSession()).auth.loggedIn, isFalse);
    } finally {
      api2.close();
      await server.close(force: true);
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });
}
