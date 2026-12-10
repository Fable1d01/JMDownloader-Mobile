import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_cookie_jar.dart';

void main() {
  test(
    'cookies stay with their issuing origin, path and expiry after restore',
    () {
      var now = DateTime.utc(2026);
      const origin = 'https://auth.test';
      final home = Uri.parse('$origin/login');
      final fav = Uri.parse('$origin/favorite/items');
      final mirror = Uri.parse('https://public.test/favorite');
      final jar = JmCookieJar(origin, now: () => now);
      jar.capture(home, [
        'panel=one; Path=/favorite; Max-Age=2; Secure',
        'foreign=two; Domain=public.test',
        'wide=three; Path=/',
      ]);
      jar.capture(mirror, ['AVS=anonymous', 'other=four']);
      jar.setLoginToken('test-session');
      final restored = JmCookieJar(origin, now: () => now)
        ..capture(home, jar.authSnapshot());
      List<String> names(JmCookieJar j, Uri u) =>
          j.forRequest(u).map((c) => c.name).toList();
      expect(names(jar, mirror), ['other']);
      expect(names(restored, fav), containsAll(['panel', 'AVS', 'wide']));
      expect(
        names(restored, Uri.parse('$origin/favorite-other')),
        isNot(contains('panel')),
      );
      expect(
        names(restored, Uri.parse('https://auth.test:8443/favorite')),
        isEmpty,
      );
      expect(names(restored, Uri.parse('http://auth.test/favorite')), isEmpty);
      expect(names(restored, fav), isNot(contains('foreign')));
      now = now.add(const Duration(seconds: 3));
      expect(names(restored, fav), isNot(contains('panel')));
      restored.capture(home, ['AVS=; Path=/; Max-Age=0']);
      expect(names(restored, fav), isNot(contains('AVS')));
    },
  );
}
