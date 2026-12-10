import 'dart:io';

/// Keep each API origin (including its port) isolated even for domain cookies.
class JmCookieJar {
  JmCookieJar(this.authOrigin, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final String authOrigin;
  final DateTime Function() _now;
  final _entries = <(String, String, String), Cookie>{};

  void capture(Uri uri, Iterable<String> values) {
    for (final value in values) {
      try {
        final cookie = Cookie.fromSetCookieValue(value);
        final domain = cookie.domain?.toLowerCase().replaceFirst(
          RegExp(r'^\.'),
          '',
        );
        if (domain != null &&
            uri.host != domain &&
            !uri.host.endsWith('.$domain')) {
          continue;
        }
        if (cookie.secure && uri.scheme != 'https') continue;
        if (cookie.name == 'AVS' && uri.origin != authOrigin) continue;
        final slash = uri.path.lastIndexOf('/');
        final path = (cookie.path ?? '').startsWith('/')
            ? cookie.path!
            : slash > 0
            ? uri.path.substring(0, slash)
            : '/';
        cookie.path = path;
        final key = (uri.origin, path, cookie.name);
        if (cookie.maxAge != null) {
          final seconds = cookie.maxAge!.clamp(0, 34560000);
          cookie.expires = _now().toUtc().add(Duration(seconds: seconds));
          cookie.maxAge = null;
        }
        if (cookie.value.isEmpty || _expired(cookie)) {
          _entries.remove(key);
        } else {
          _entries[key] = cookie;
        }
      } on FormatException {
        continue;
      } on ArgumentError {
        continue;
      }
    }
  }

  bool _expired(Cookie cookie) =>
      cookie.expires != null && !cookie.expires!.isAfter(_now());

  List<Cookie> forRequest(Uri uri) {
    _entries.removeWhere((_, c) => _expired(c));
    final cookies = <Cookie>[];
    for (final entry in _entries.entries) {
      final (origin, path, _) = entry.key;
      if (origin == uri.origin &&
          (uri.path == path ||
              uri.path.startsWith(path.endsWith('/') ? path : '$path/'))) {
        cookies.add(entry.value);
      }
    }
    return cookies..sort((a, b) => b.path!.length.compareTo(a.path!.length));
  }

  void setLoginToken(String value) {
    final existing = forRequest(
      Uri.parse('$authOrigin/favorite'),
    ).where((c) => c.name == 'AVS').firstOrNull;
    final cookie = Cookie('AVS', value)
      ..path = existing?.path ?? '/'
      ..expires = existing?.expires
      ..secure = Uri.parse(authOrigin).scheme == 'https'
      ..httpOnly = true;
    _entries.removeWhere((key, _) => key.$3 == 'AVS');
    _entries[(authOrigin, cookie.path!, cookie.name)] = cookie;
  }

  List<String> authSnapshot() {
    _entries.removeWhere((_, c) => _expired(c));
    return [
      for (final entry in _entries.entries)
        if (entry.key.$1 == authOrigin) entry.value.toString(),
    ];
  }

  void clear() => _entries.clear();
}
