import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/features/album_detail/models.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/android_foreground_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an idle queue cannot restart the service after permission returns', () async {
    const channel = MethodChannel('fixture/foreground');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final permission = Completer<bool>();
    final started = Completer<void>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'requestNotificationPermission') {
        started.complete();
        return permission.future;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final bridge = AndroidForegroundServiceBridge(channel: channel);
    final reporting = bridge.onProgress(activeCount:1, downloaded:0,total:1,currentTitle:'fixture');
    await started.future;
    await bridge.onIdle();
    permission.complete(true);
    await reporting;
    expect(calls, ['requestNotificationPermission','stopForeground']);
  });

  test('AndroidForegroundServiceBridge forwards progress, finish, scanFile, and idle calls',
      () async {
    const channel = MethodChannel(AndroidForegroundServiceBridge.defaultChannelName);
    final calls = <MethodCall>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'requestNotificationPermission') {
        return true;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final bridge = AndroidForegroundServiceBridge(channel: channel);

    // 首次汇报进度前应先申请通知权限，后续进度不再重复申请。
    await bridge.onProgress(
      activeCount: 1,
      downloaded: 3,
      total: 10,
      currentTitle: '测试本子',
    );
    await bridge.onProgress(
      activeCount: 1,
      downloaded: 4,
      total: 10,
      currentTitle: '测试本子',
    );
    await bridge.onProgress(
      activeCount: 1,
      downloaded: 5,
      total: 10,
      currentTitle: '测试本子',
      phase: 'packaging_pdf',
    );

    expect(
      calls.map((c) => c.method),
      [
        'requestNotificationPermission',
        'updateProgress',
        'updateProgress',
        'updateProgress',
      ],
    );
    expect(calls[1].arguments, {
      'activeCount': 1,
      'downloaded': 3,
      'total': 10,
      'title': '测试本子',
    });
    expect(calls[3].arguments, {
      'activeCount': 1,
      'downloaded': 5,
      'total': 10,
      'title': '测试本子',
      'phase': 'packaging_pdf',
    });

    // 任务完成时发送完成通知并触发媒体扫描。
    await bridge.onTaskFinished(
      const DownloadTask(
        taskId: 't1',
        albumId: '123',
        photoIds: [],
        status: 'completed',
        downloaded: 10,
        total: 10,
        error: '',
        title: '测试本子',
        outputDir: '/storage/emulated/0/JMDownloader/test',
      ),
    );
    await bridge.onIdle();

    expect(
      calls.skip(4).map((c) => c.method),
      ['notifyTaskFinished', 'scanFile', 'stopForeground'],
    );
    expect(calls[5].arguments, {
      'path': '/storage/emulated/0/JMDownloader/test',
    });
  });
}
