import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/features/favorites/models.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_direct_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Android store removes unbound legacy data and only uses the vault',
    () async {
      final dir = await Directory.systemTemp.createTemp('jm-vault-test');
      addTearDown(() => dir.delete(recursive: true));
      final old = File('${dir.path}/session.json');
      await old.writeAsString(
        '{"logged_in":true,"cookies":{"AVS":"old-fixture"}}',
      );
      const channel = MethodChannel('test/jm-vault');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? value;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'write':
            value = call.arguments as String;
            return null;
          case 'read':
            return value;
          case 'clear':
            value = null;
            return null;
          default:
            throw StateError(call.method);
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final store = JsonFileDirectStore(
        directory: dir,
        sessionChannel: channel,
      );
      await store.prepare();
      expect(await old.exists(), isFalse);
      expect((await store.loadSession()).auth.loggedIn, isFalse);
      await store.saveSession(
        const JmDirectSession(
          auth: AuthStatus(loggedIn: true, username: 'tester'),
          origin: 'https://auth.test',
          cookies: ['AVS=fixture; Path=/; Secure'],
        ),
      );
      expect((await store.loadSession()).auth.username, 'tester');
      expect(await old.exists(), isFalse);
      await store.saveSession(JmDirectSession.empty);
      expect((await store.loadSession()).auth.loggedIn, isFalse);
    },
  );
}
