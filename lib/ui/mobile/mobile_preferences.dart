import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

/// 内置漫画阅读器的阅读方向模式。
enum ReaderMode {
  vertical('vertical', '条漫'),
  paged('paged', '翻页');

  const ReaderMode(this.wire, this.label);

  final String wire;
  final String label;

  static ReaderMode fromWire(String? wire) {
    return wire == ReaderMode.paged.wire
        ? ReaderMode.paged
        : ReaderMode.vertical;
  }
}

/// 内置漫画阅读器的背景色调。
enum ReaderBackground {
  black('black', '纯黑', Color(0xFF000000), Colors.white),
  darkGray('dark_gray', '深灰', Color(0xFF1A1C1E), Colors.white),
  paper('paper', '暖白', Color(0xFFF6F2EA), Color(0xFF1F1B16));

  const ReaderBackground(this.wire, this.label, this.color, this.foreground);

  final String wire;
  final String label;
  final Color color;
  final Color foreground;

  static ReaderBackground fromWire(String? wire) {
    for (final value in ReaderBackground.values) {
      if (value.wire == wire) {
        return value;
      }
    }
    return ReaderBackground.black;
  }
}

enum LibrarySort {
  updated('最近下载'),
  read('最近阅读'),
  title('作品名称'),
  size('占用空间');

  const LibrarySort(this.label);
  final String label;
}

/// 移动端界面与阅读偏好的不可变快照。
class MobilePreferencesData {
  const MobilePreferencesData({
    this.libraryGrid = false,
    this.librarySort = LibrarySort.updated,
    this.themeMode = ThemeMode.system,
    this.useDynamicColor = false,
    this.readerMode = ReaderMode.vertical,
    this.readerTapToTurn = true,
    this.readerKeepScreenOn = false,
    this.readerBackground = ReaderBackground.black,
    this.clipboardDetectEnabled = true,
  });

  final bool libraryGrid;
  final LibrarySort librarySort;
  final ThemeMode themeMode;
  final bool useDynamicColor;
  final ReaderMode readerMode;
  final bool readerTapToTurn;
  final bool readerKeepScreenOn;
  final ReaderBackground readerBackground;
  final bool clipboardDetectEnabled;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': 1,
    'library_grid': libraryGrid,
    'library_sort': librarySort.name,
    'theme_mode': themeMode.name,
    'use_dynamic_color': useDynamicColor,
    'reader_mode': readerMode.wire,
    'reader_tap_to_turn': readerTapToTurn,
    'reader_keep_screen_on': readerKeepScreenOn,
    'reader_background': readerBackground.wire,
    'clipboard_detect_enabled': clipboardDetectEnabled,
  };

  factory MobilePreferencesData.fromJson(Map<String, Object?> json) {
    final rawTheme = json['theme_mode'] as String?;
    final themeMode = switch (rawTheme) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    return MobilePreferencesData(
      libraryGrid: json['library_grid'] == true,
      librarySort:
          LibrarySort.values
              .where((sort) => sort.name == json['library_sort'])
              .firstOrNull ??
          LibrarySort.updated,
      themeMode: themeMode,
      useDynamicColor: json['use_dynamic_color'] as bool? ?? false,
      readerMode: ReaderMode.fromWire(json['reader_mode'] as String?),
      readerTapToTurn: json['reader_tap_to_turn'] as bool? ?? true,
      readerKeepScreenOn: json['reader_keep_screen_on'] as bool? ?? false,
      readerBackground: ReaderBackground.fromWire(
        json['reader_background'] as String?,
      ),
      clipboardDetectEnabled: json['clipboard_detect_enabled'] as bool? ?? true,
    );
  }
}

abstract class MobilePreferencesStore {
  Future<MobilePreferencesData> load();
  Future<void> save(MobilePreferencesData data);
}

class MemoryMobilePreferencesStore implements MobilePreferencesStore {
  MemoryMobilePreferencesStore({
    MobilePreferencesData initial = const MobilePreferencesData(),
  }) : _data = initial;

  MobilePreferencesData _data;

  @override
  Future<MobilePreferencesData> load() async => _data;

  @override
  Future<void> save(MobilePreferencesData data) async {
    _data = data;
  }
}

/// 基于 JSON 文件的偏好持久化存储（串行队列 + `.part` 原子重命名）。
class JsonFileMobilePreferencesStore implements MobilePreferencesStore {
  JsonFileMobilePreferencesStore({required Directory directory})
    : _directory = directory.absolute;

  final Directory _directory;

  File get _file => File(p.join(_directory.path, 'mobile_preferences.json'));
  Future<void> _queue = Future<void>.value();

  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _queue.then((_) => action());
    _queue = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  @override
  Future<MobilePreferencesData> load() => _serial(() async {
    try {
      if (!await _file.exists()) {
        return const MobilePreferencesData();
      }
      final raw = await _file.readAsString();
      if (raw.trim().isEmpty) {
        return const MobilePreferencesData();
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, Object?>) {
        return MobilePreferencesData.fromJson(decoded);
      }
    } catch (_) {
      // 文件损坏时退回默认偏好。
    }
    return const MobilePreferencesData();
  });

  @override
  Future<void> save(MobilePreferencesData data) => _serial(() async {
    await _directory.create(recursive: true);
    final part = File('${_file.path}.part');
    await part.writeAsBytes(
      utf8.encode(jsonEncode(data.toJson())),
      flush: true,
    );
    await part.rename(_file.path);
  });
}

/// 移动端本地界面与阅读偏好控制器。
class MobilePreferencesController extends ChangeNotifier {
  MobilePreferencesController({MobilePreferencesStore? store})
    : _store = store ?? MemoryMobilePreferencesStore();

  final MobilePreferencesStore _store;

  bool libraryGrid = false;
  LibrarySort librarySort = LibrarySort.updated;
  ThemeMode themeMode = ThemeMode.system;
  bool useDynamicColor = false;
  ReaderMode readerMode = ReaderMode.vertical;
  bool readerTapToTurn = true;
  bool readerKeepScreenOn = false;
  ReaderBackground readerBackground = ReaderBackground.black;
  bool clipboardDetectEnabled = true;

  bool _loaded = false;
  bool get loaded => _loaded;
  Future<void> _pendingPersist = Future<void>.value();

  Future<void> flush() => _pendingPersist;

  MobilePreferencesData snapshot() => MobilePreferencesData(
    libraryGrid: libraryGrid,
    librarySort: librarySort,
    themeMode: themeMode,
    useDynamicColor: useDynamicColor,
    readerMode: readerMode,
    readerTapToTurn: readerTapToTurn,
    readerKeepScreenOn: readerKeepScreenOn,
    readerBackground: readerBackground,
    clipboardDetectEnabled: clipboardDetectEnabled,
  );

  Future<void> load() async {
    try {
      final data = await _store.load();
      libraryGrid = data.libraryGrid;
      librarySort = data.librarySort;
      themeMode = data.themeMode;
      useDynamicColor = data.useDynamicColor;
      readerMode = data.readerMode;
      readerTapToTurn = data.readerTapToTurn;
      readerKeepScreenOn = data.readerKeepScreenOn;
      readerBackground = data.readerBackground;
      clipboardDetectEnabled = data.clipboardDetectEnabled;
    } catch (_) {
      // 读取失败保留默认值。
    } finally {
      _loaded = true;
      notifyListeners();
    }
  }

  void _persist() {
    final snap = snapshot();
    _pendingPersist = _pendingPersist
        .then((_) => _store.save(snap))
        .then<void>((_) {}, onError: (Object _) {});
  }

  void setLibraryView({required bool grid, required LibrarySort sort}) {
    libraryGrid = grid;
    librarySort = sort;
    notifyListeners();
    _persist();
  }

  void setThemeMode(ThemeMode mode) {
    if (themeMode == mode) {
      return;
    }
    themeMode = mode;
    notifyListeners();
    _persist();
  }

  void setUseDynamicColor(bool value) {
    if (useDynamicColor == value) {
      return;
    }
    useDynamicColor = value;
    notifyListeners();
    _persist();
  }

  void setReaderMode(ReaderMode mode) {
    if (readerMode == mode) {
      return;
    }
    readerMode = mode;
    notifyListeners();
    _persist();
  }

  void setReaderTapToTurn(bool value) {
    if (readerTapToTurn == value) {
      return;
    }
    readerTapToTurn = value;
    notifyListeners();
    _persist();
  }

  void setReaderKeepScreenOn(bool value) {
    if (readerKeepScreenOn == value) {
      return;
    }
    readerKeepScreenOn = value;
    notifyListeners();
    _persist();
  }

  void setReaderBackground(ReaderBackground background) {
    if (readerBackground == background) {
      return;
    }
    readerBackground = background;
    notifyListeners();
    _persist();
  }

  void setClipboardDetectEnabled(bool value) {
    if (clipboardDetectEnabled == value) {
      return;
    }
    clipboardDetectEnabled = value;
    notifyListeners();
    _persist();
  }
}
