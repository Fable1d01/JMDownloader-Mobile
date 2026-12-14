import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/infrastructure/github_app_update.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_update_dialog.dart';
import 'package:package_info_plus/package_info_plus.dart';

const _repo = 'Fable1d01/JMDownloader-Mobile';
const _asset = 'JMDownloader-Mobile-1.0.10.apk';
const _download = 'https://github.com/$_repo/releases/download/v1.0.10/$_asset';
const _content = [1, 2, 3, 4];

Map<String, dynamic> _latest({Map<String, dynamic>? asset}) => {
  'tag_name': 'v1.0.10',
  'draft': false,
  'prerelease': false,
  'body': '更新说明示例',
  'assets': [
    {'name': 'source.zip'},
    {
      'name': _asset,
      'state': 'uploaded',
      'browser_download_url': _download,
      'size': 4,
      'digest': 'sha256:${sha256.convert(_content)}',
      ...?asset,
    },
  ],
};

AppRelease _newer() => AppRelease.parse('1.0.7', _latest());

class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);
  final ResponseBody Function(RequestOptions) reply;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    expect(options.followRedirects, isFalse);
    return reply(options);
  }

  @override
  void close({bool force = false}) {}
}

class _Stub extends GithubAppUpdate {
  int downloads = 0;
  int verified = 0;
  int installs = 0;
  bool permission = false;
  bool fail = false;
  bool cancelFirst = false;
  @override
  Future<AppRelease> check(CancelToken token) async => _newer();
  @override
  Future<void> download(
    AppRelease release,
    CancelToken token,
    void Function(int) progress,
  ) async {
    downloads++;
    progress(2);
    if (cancelFirst && downloads == 1) await token.whenCancel;
  }

  @override
  Future<void> verify(AppRelease release) async {
    verified++;
    if (fail) throw const UpdateFailure('校验失败');
  }

  @override
  Future<bool> install(AppRelease release) async {
    installs++;
    return permission;
  }

  @override
  Future<void> openPermissionSettings() async {
    permission = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'check queries the release API, compares numeric versions and selects the exact APK',
    () async {
      PackageInfo.setMockInitialValues(
        appName: 'JMDownloader',
        packageName: 'com.jmdownloader.app',
        version: '1.0.7',
        buildNumber: '8',
        buildSignature: '',
      );
      final client = Dio()
        ..httpClientAdapter = _Adapter((o) {
          expect(
            o.uri.toString(),
            'https://api.github.com/repos/$_repo/releases/latest',
          );
          return ResponseBody.fromString(jsonEncode(_latest()), 200);
        });
      final updater = GithubAppUpdate(client: client);
      addTearDown(updater.close);
      final result = await updater.check(CancelToken());
      expect(result.uri.toString(), _download);
      expect(result.available, isTrue);
      expect(result.size, 4);
      expect(result.notes, '更新说明示例');
    },
  );

  test('equal and older releases never expose a download', () {
    for (final current in ['1.0.10', '1.0.11', '1.1.0', '2.0.0']) {
      expect(AppRelease.parse(current, _latest()).available, isFalse);
    }
  });

  test('rejects drafts, prereleases and malformed versions', () {
    for (final bad in [
      {'draft': true},
      {'prerelease': true},
      {'tag_name': '1.0.10-beta'},
      {'tag_name': 'v1.2'},
    ]) {
      expect(
        () => AppRelease.parse('1.0.7', {..._latest(), ...bad}),
        throwsA(isA<UpdateFailure>()),
      );
    }
  });

  test(
    'rejects unsigned metadata, unexpected origins, wrong filenames and sizes',
    () {
      for (final bad in [
        {'browser_download_url': 'https://example.org/$_asset'},
        {'name': 'old.apk'},
        {'state': 'new'},
        {'digest': null},
        {'digest': 'sha256:1234'},
        {'size': -1},
        {'size': 999999999},
      ]) {
        expect(
          () => AppRelease.parse('1.0.7', _latest(asset: bad)),
          throwsA(isA<UpdateFailure>()),
        );
      }
    },
  );

  test(
    'download honors trusted redirects, counts bytes and detects corruption',
    () async {
      final dir = await Directory.systemTemp.createTemp('jm-update-test-');
      var redirect = 'https://release-assets.githubusercontent.com/example';
      var bytes = _content;
      final client = Dio()
        ..httpClientAdapter = _Adapter((o) {
          if (o.uri.toString() == _download) {
            return ResponseBody.fromString(
              '',
              302,
              headers: {
                'location': [redirect],
              },
            );
          }
          expect(o.uri.host, 'release-assets.githubusercontent.com');
          return ResponseBody.fromBytes(bytes, 200);
        });
      final updater = GithubAppUpdate(client: client, cache: () async => dir);
      addTearDown(updater.close);
      final release = _newer();
      final progress = <int>[];
      Future<void> download() =>
          updater.download(release, CancelToken(), progress.add);
      await download();
      expect(progress.last, 4);
      await updater.verify(release);
      bytes = [1, 2, 3, 5];
      await download();
      await expectLater(updater.verify(release), throwsA(isA<UpdateFailure>()));
      for (final wrong in [
        [1],
        [1, 2, 3, 4, 5],
      ]) {
        bytes = wrong;
        await expectLater(download(), throwsA(isA<UpdateFailure>()));
      }
      for (final invalid in [
        'https://github.com.evil.example/path',
        'http://github.com/path',
        'https://github.com:8080/path',
      ]) {
        redirect = invalid;
        await expectLater(download(), throwsA(isA<UpdateFailure>()));
      }
    },
  );

  testWidgets(
    'waits for explicit consent, handles cancel and retries permission without re-downloading',
    (tester) async {
      final updater = _Stub()..cancelFirst = true;
      await tester.pumpWidget(
        MaterialApp(home: MobileUpdateDialog(updater: updater)),
      );
      await tester.pumpAndSettle();
      expect(find.text('更新说明示例'), findsOneWidget);
      expect(updater.downloads, 0);
      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tap('下载并安装');
      expect(find.textContaining('50%'), findsOneWidget);
      await tap('取消下载');
      expect(updater.installs, 0);
      await tap('下载并安装');
      expect(find.text('需要安装权限'), findsOneWidget);
      await tap('去设置');
      await tap('继续安装');
      expect(find.text('已打开系统安装器'), findsOneWidget);
      expect(updater.downloads, 2);
      expect(updater.verified, 2);
    },
  );

  testWidgets(
    'a failed integrity check blocks the installer and offers a fresh retry',
    (tester) async {
      final updater = _Stub()..fail = true;
      await tester.pumpWidget(
        MaterialApp(home: MobileUpdateDialog(updater: updater)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载并安装'));
      await tester.pumpAndSettle();
      expect(find.text('校验失败'), findsOneWidget);
      expect(updater.installs, 0);
      updater.fail = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(updater.downloads, 2);
      expect(updater.installs, 1);
    },
  );
}
