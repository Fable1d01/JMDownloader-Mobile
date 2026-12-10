import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../features/favorites/models.dart';
import '../../features/settings/models.dart';

/// 移动端本地持久化的登录会话快照（用户名与会话 Cookie）。
class JmDirectSession {
  const JmDirectSession({
    required this.auth,
    required this.origin,
    required this.cookies,
  });

  static const empty = JmDirectSession(
    auth: AuthStatus.loggedOut,
    origin: '',
    cookies: <String>[],
  );

  final AuthStatus auth;
  final String origin;
  final List<String> cookies;

  Map<String, Object?> toJson() => <String, Object?>{
    'logged_in': auth.loggedIn,
    'username': auth.username,
    'origin': origin,
    'cookies': cookies,
  };

  factory JmDirectSession.fromJson(Map<String, Object?> json) {
    final origin = json['origin'];
    final cookies = json['cookies'];
    if (origin is! String || cookies is! List) return empty;
    return JmDirectSession(
      origin: origin,
      auth: AuthStatus(
        loggedIn: json['logged_in'] as bool? ?? false,
        username: json['username'] as String? ?? '',
      ),
      cookies: cookies.whereType<String>().toList(),
    );
  }
}

/// 移动端直连层本地存储接口，便于在单测中使用内存实现，在真机使用文件存储。
abstract class JmDirectStore {
  Future<JmDirectSession> loadSession();
  Future<void> saveSession(JmDirectSession session);
  Future<WorkerSettings> loadSettings();
  Future<void> saveSettings(WorkerSettings settings);
}

const minMobileImageThreads = 1;
const maxMobileImageThreads = 2;

WorkerSettings _mobileSettings(WorkerSettings settings) => settings.copyWith(
    imageThreads: settings.imageThreads.clamp(minMobileImageThreads, maxMobileImageThreads));

const WorkerSettings defaultMobileSettings = WorkerSettings(
  downloadDir: '',
  defaultOutputFormat: 'images',
  maxConcurrentDownloads: 2,
  imageThreads: maxMobileImageThreads,
  imageFormat: 'jpg',
  defaultMerge: false,
);

/// 内存直连存储，用于测试或无持久化需求场景。
class MemoryDirectStore implements JmDirectStore {
  MemoryDirectStore({
    JmDirectSession? initialSession,
    WorkerSettings? initialSettings,
  })  : _session = initialSession ?? JmDirectSession.empty,
        _settings = _mobileSettings(initialSettings ?? defaultMobileSettings);

  JmDirectSession _session;
  WorkerSettings _settings;

  @override
  Future<JmDirectSession> loadSession() async => _session;

  @override
  Future<void> saveSession(JmDirectSession session) async {
    _session = session;
  }

  @override
  Future<WorkerSettings> loadSettings() async => _settings;

  @override
  Future<void> saveSettings(WorkerSettings settings) async {
    _settings = _mobileSettings(settings);
  }
}

/// 设置存入普通文件。Android 会话由系统 Keystore 保护。
class JsonFileDirectStore implements JmDirectStore {
  JsonFileDirectStore({
    required Directory directory,
    this.defaultDownloadDir = '',
    MethodChannel? sessionChannel,
  }) : _directory = directory,
       _sessionChannel =
           sessionChannel ??
           (Platform.isAndroid
               ? const MethodChannel('com.jmdownloader.app/secure_session')
               : null);

  final Directory _directory;
  final MethodChannel? _sessionChannel;
  final String defaultDownloadDir;

  File get _sessionFile =>
      File('${_directory.path}${Platform.pathSeparator}session.json');
  File get _settingsFile =>
      File('${_directory.path}${Platform.pathSeparator}settings.json');

  Future<void> prepare() async {
    // 旧会话没有可信来源，升级后必须重新登录。
    if (_sessionChannel != null && await _sessionFile.exists()) {
      await _sessionFile.delete();
    }
  }

  @override
  Future<JmDirectSession> loadSession() async {
    final channel = _sessionChannel;
    if (channel != null) {
      await prepare();
      final raw = await channel.invokeMethod<String>('read');
      if (raw == null) return JmDirectSession.empty;
      return JmDirectSession.fromJson(jsonDecode(raw) as Map<String, Object?>);
    }
    try {
      if (!await _sessionFile.exists()) {
        return JmDirectSession.empty;
      }
      final raw = await _sessionFile.readAsString();
      if (raw.trim().isEmpty) {
        return JmDirectSession.empty;
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, Object?>) {
        return JmDirectSession.fromJson(decoded);
      }
    } catch (_) {
      // 文件损坏时退回未登录态。
    }
    return JmDirectSession.empty;
  }

  @override
  Future<void> saveSession(JmDirectSession session) async {
    final channel = _sessionChannel;
    if (channel != null) {
      await prepare();
      if (session.auth.loggedIn) {
        await channel.invokeMethod<void>('write', jsonEncode(session.toJson()));
      } else {
        await channel.invokeMethod<void>('clear');
      }
      return;
    }
    await _directory.create(recursive: true);
    await _sessionFile.writeAsString(jsonEncode(session.toJson()));
  }

  @override
  Future<WorkerSettings> loadSettings() async {
    final fallback =
        defaultMobileSettings.copyWith(downloadDir: defaultDownloadDir);
    try {
      if (!await _settingsFile.exists()) {
        return fallback;
      }
      final raw = await _settingsFile.readAsString();
      if (raw.trim().isEmpty) {
        return fallback;
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, Object?>) {
        return _mobileSettings(WorkerSettings.fromJson(decoded));
      }
    } catch (_) {
      // 文件损坏时退回默认移动端设置。
    }
    return fallback;
  }

  @override
  Future<void> saveSettings(WorkerSettings settings) async {
    await _directory.create(recursive: true);
    final payload = <String, Object?>{
      'download_dir': settings.downloadDir,
      'default_output_format': settings.defaultOutputFormat,
      'max_concurrent_downloads': settings.maxConcurrentDownloads,
      'image_threads': settings.imageThreads.clamp(minMobileImageThreads, maxMobileImageThreads),
      'image_format': settings.imageFormat,
      'default_merge': settings.defaultMerge,
    };
    await _settingsFile.writeAsString(jsonEncode(payload));
  }
}
