import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

class UpdateFailure implements Exception {
  const UpdateFailure(this.message);
  final String message;
}

const _repository = 'Fable1d01/JMDownloader-Mobile';

Future<String> _hashFile(String path) => Isolate.run(
  () async => (await sha256.bind(File(path).openRead()).first).toString(),
);

int compareAppVersions(String left, String right) {
  List<int> parts(String value) {
    if (!RegExp(r'^\d{1,9}\.\d{1,9}\.\d{1,9}$').hasMatch(value)) {
      throw const UpdateFailure('版本号格式不受支持，无法安全比较版本。');
    }
    return value.split('.').map(int.parse).toList();
  }

  final a = parts(left);
  final b = parts(right);
  for (var i = 0; i < a.length; i++) {
    final result = a[i].compareTo(b[i]);
    if (result != 0) return result;
  }
  return 0;
}

class AppRelease {
  const AppRelease._(
    this.current,
    this.version,
    this.notes,
    this.size,
    this.sha,
    this.uri,
  );
  final String current;
  final String version;
  final String notes;
  final int size;
  final String sha;
  final Uri? uri;
  bool get available => uri != null;

  factory AppRelease.parse(String current, Map<String, dynamic> json) {
    final tag = json['tag_name'];
    if (json['draft'] != false ||
        json['prerelease'] != false ||
        tag is! String) {
      throw const UpdateFailure('暂时没有可用的正式版。');
    }
    final version = tag.replaceFirst(RegExp('^v'), '');
    if (compareAppVersions(version, current) <= 0) {
      return AppRelease._(current, version, '', 0, '', null);
    }
    final name = 'JMDownloader-Mobile-$version.apk';
    final uri = Uri.https(
      'github.com',
      '/$_repository/releases/download/$tag/$name',
    );
    final assets = json['assets'];
    final matches = assets is List
        ? assets
              .whereType<Map>()
              .where(
                (a) =>
                    a['name'] == name &&
                    a['state'] == 'uploaded' &&
                    a['browser_download_url'] == uri.toString(),
              )
              .toList()
        : const [];
    if (matches.length != 1) {
      throw const UpdateFailure('未找到匹配的 Android 安装包，请稍后重试。');
    }
    final size = matches.single['size'];
    final digest = matches.single['digest'];
    if (size is! int ||
        size <= 0 ||
        size > 512 * 1024 * 1024 ||
        digest is! String ||
        !RegExp(r'^sha256:[0-9a-fA-F]{64}$').hasMatch(digest)) {
      throw const UpdateFailure('安装包大小或 SHA-256 信息异常，已停止更新。');
    }
    final notes = json['body'];
    return AppRelease._(
      current,
      version,
      notes is String ? notes.trim() : '',
      size,
      digest.substring(7).toLowerCase(),
      uri,
    );
  }
}

class GithubAppUpdate {
  GithubAppUpdate({Dio? client, Future<Directory> Function()? cache})
    : _client = client ?? Dio(),
      _cache = cache ?? getTemporaryDirectory {
    _client.options.connectTimeout = const Duration(seconds: 12);
    _client.options.receiveTimeout = const Duration(seconds: 30);
    _client.options.followRedirects = false;
    _client.options.headers['User-Agent'] = 'JMDownloader-Mobile';
  }
  final Dio _client;
  final Future<Directory> Function() _cache;
  static const _channel = MethodChannel('com.jmdownloader.app/update');

  Future<AppRelease> check(CancelToken token) async {
    final installed = await PackageInfo.fromPlatform();
    final response = await _client.get<String>(
      'https://api.github.com/repos/$_repository/releases/latest',
      options: Options(
        responseType: ResponseType.plain,
        headers: {'Accept': 'application/vnd.github+json'},
      ),
      cancelToken: token,
    );
    final json = jsonDecode(response.data ?? '');
    if (json is! Map<String, dynamic>) throw const FormatException();
    return AppRelease.parse(installed.version, json);
  }

  // Follow only GitHub's release redirects. Signed URLs must not enter logs.
  Future<ResponseBody> _open(Uri uri, CancelToken token) async {
    for (var hop = 0; hop < 4; hop++) {
      final res = await _client.getUri<ResponseBody>(
        uri,
        options: Options(
          responseType: ResponseType.stream,
          validateStatus: (s) =>
              const {200, 301, 302, 303, 307, 308}.contains(s),
        ),
        cancelToken: token,
      );
      if (res.statusCode == 200) return res.data!;
      await res.data!.stream.listen(null).cancel();
      final location = res.headers.value('location');
      if (location == null) break;
      uri = uri.resolve(location);
      if (uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          uri.port != 443 ||
          !const {
            'github.com',
            'release-assets.githubusercontent.com',
            'objects.githubusercontent.com',
          }.contains(uri.host)) {
        break;
      }
    }
    throw const UpdateFailure('安装包下载地址异常，已停止更新。');
  }

  Future<File> _apk() async => File('${(await _cache()).path}/jm-update.apk');

  Future<void> download(
    AppRelease release,
    CancelToken token,
    void Function(int) progress,
  ) async {
    final file = await _apk();
    final response = await _open(release.uri!, token);
    var received = 0;
    final sink = await file.open(mode: FileMode.write);
    try {
      await for (final chunk in response.stream) {
        if (token.isCancelled) throw token.cancelError!;
        received += chunk.length;
        if (received > release.size) {
          throw const UpdateFailure('下载大小异常，请重新下载。');
        }
        await sink.writeFrom(chunk);
        progress(received);
      }
    } finally {
      await sink.close();
    }
    if (token.isCancelled) throw token.cancelError!;
    if (received != release.size) throw const UpdateFailure('安装包下载不完整，请重新下载。');
  }

  Future<void> verify(AppRelease release) async {
    final apk = await _apk();
    if (await apk.length() != release.size ||
        await _hashFile(apk.path) != release.sha) {
      throw const UpdateFailure('安装包 SHA-256 校验失败，已阻止安装。请重新下载。');
    }
  }

  Future<bool> install(AppRelease release) async {
    final result = await _channel.invokeMethod<String>(
      'install',
      release.version,
    );
    if (result == 'permission') return false;
    if (result != 'opened') throw const UpdateFailure('无法启动系统安装器。');
    return true;
  }

  Future<void> openPermissionSettings() =>
      _channel.invokeMethod<void>('settings');
  void close() => _client.close(force: true);
}
