import '../../features/album_detail/models.dart';

/// 下载引擎向平台前台服务与通知栏汇报进度的抽象桥接接口。
/// 非 Android 平台与单测使用 [NoopForegroundServiceBridge]；Android 端使用前台服务通知桥接。
abstract class JmForegroundServiceBridge {
  Future<void> onProgress({
    required int activeCount,
    required int downloaded,
    required int total,
    required String currentTitle,
    String phase = 'downloading',
  });

  Future<void> onTaskFinished(DownloadTask task);

  Future<void> onIdle();
}

class NoopForegroundServiceBridge implements JmForegroundServiceBridge {
  const NoopForegroundServiceBridge();

  @override
  Future<void> onProgress({
    required int activeCount,
    required int downloaded,
    required int total,
    required String currentTitle,
    String phase = 'downloading',
  }) async {}

  @override
  Future<void> onTaskFinished(DownloadTask task) async {}

  @override
  Future<void> onIdle() async {}
}
