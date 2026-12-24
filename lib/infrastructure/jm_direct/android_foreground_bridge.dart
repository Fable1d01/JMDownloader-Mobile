import 'package:flutter/services.dart';

import '../../features/album_detail/models.dart';
import 'jm_foreground_bridge.dart';

/// Android 原生前台服务与通知桥接：通过 MethodChannel 调用 Kotlin `DownloadForegroundService`
/// 与 `MediaScannerConnection`。非 Android 或测试环境缺省渠道时静默忽略。
class AndroidForegroundServiceBridge implements JmForegroundServiceBridge {
  AndroidForegroundServiceBridge({
    MethodChannel channel = const MethodChannel(defaultChannelName),
  }) : _channel = channel;

  static const String defaultChannelName = 'com.jmdownloader.app/android_platform';

  final MethodChannel _channel;
  bool _permissionRequested = false;
  int _progressGeneration = 0;

  @override
  Future<void> onProgress({
    required int activeCount,
    required int downloaded,
    required int total,
    required String currentTitle,
    String phase = 'downloading',
  }) async {
    final generation = ++_progressGeneration;
    if (!_permissionRequested) {
      _permissionRequested = true;
      await _safeInvoke<Object?>('requestNotificationPermission');
    }
    if (generation != _progressGeneration) return;
    final args = <String, Object?>{
      'activeCount': activeCount,
      'downloaded': downloaded,
      'total': total,
      'title': currentTitle,
    };
    if (phase != 'downloading') {
      args['phase'] = phase;
    }
    await _safeInvoke<void>('updateProgress', args);
  }

  @override
  Future<void> onTaskFinished(DownloadTask task) async {
    final title = task.title.isEmpty ? 'JM${task.albumId}' : task.title;
    await _safeInvoke<void>(
      'notifyTaskFinished',
      <String, Object?>{
        'title': title,
        'status': task.status,
        'error': task.error,
      },
    );
    if (task.status == 'completed' && task.outputDir.isNotEmpty) {
      await _safeInvoke<void>(
        'scanFile',
        <String, Object?>{'path': task.outputDir},
      );
    }
  }

  @override
  Future<void> onIdle() async {
    ++_progressGeneration;
    await _safeInvoke<void>('stopForeground');
  }

  Future<T?> _safeInvoke<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }
}
