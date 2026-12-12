import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'jm_download_root.dart';

/// The original source at each position owns its short, numbered filename.
/// Revised pages get a distinct stem so a failed refresh cannot replace a
/// previous edition, and a retry can still reuse verified checkpoints.
class JmChapterManifest {
  JmChapterManifest._(this.directory, this.stems);

  final Directory directory;
  final List<String> stems;
  static const fileName = '.jm-pages.json';
  static const seedFileName = '.jm-original.json';

  static Future<JmChapterManifest> prepare(
    JmDownloadRoot root,
    Directory directory,
    List<String> images,
  ) async {
    final seed = await root.outputFile(p.join(directory.path, seedFileName));
    final sources = [
      for (final image in images)
        sha256.convert(utf8.encode(image)).toString().substring(0, 24),
    ];
    List<dynamic> original = const [];
    if (await seed.exists()) {
      try {
        final data = jsonDecode(await seed.readAsString());
        if (data is List) original = data;
      } on FormatException {
        // No reliable source association. Use source-specific filenames.
      }
    } else if (!await directory.exists() ||
        await directory.list(followLinks: false).isEmpty) {
      await directory.create(recursive: true);
      await _write(seed, sources);
      original = sources;
    }
    final stems = <String>[];
    for (final (index, source) in sources.indexed) {
      final number = (index + 1).toString().padLeft(5, '0');
      stems.add(
        index < original.length && original[index] == source
            ? number
            : '$number-$source',
      );
    }
    return JmChapterManifest._(directory, stems);
  }

  Future<void> publish(
    JmDownloadRoot root,
    String format,
    List<String> files, {
    required String albumId,
    required String photoId,
  }) async {
    final file = await root.outputFile(p.join(directory.path, fileName));
    await _write(file, {
      'version': 1,
      'album_id': albumId,
      'photo_id': photoId,
      'format': format,
      'pages': files,
    });
  }

  static Future<void> _write(File file, Object data) async {
    final part = File('${file.path}.part');
    await part.writeAsString(jsonEncode(data), flush: true);
    await part.rename(file.path);
  }

  /// null denotes a legacy folder. Never fall back to enumerating old images
  /// when a published manifest is damaged or a listed page is missing.
  static List<File>? read(
    Directory directory,
    List<File> files,
    String preferred,
  ) {
    final index = File(p.join(directory.path, fileName));
    final type = FileSystemEntity.typeSync(index.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      // A seed without a commit is an interrupted first download.
      return File(p.join(directory.path, seedFileName)).existsSync() ? const [] : null;
    }
    if (type != FileSystemEntityType.file) return const [];
    try {
      final data = jsonDecode(index.readAsStringSync());
      if (data is! Map || data['version'] != 1 || data['pages'] is! List) {
        return const [];
      }
      // Old v1 manifests did not have IDs. New ones must belong to this folder.
      final album = data['album_id'];
      final photo = data['photo_id'];
      if ((album != null &&
              (album is! String ||
                  !p.basename(directory.parent.path).endsWith('_JM$album'))) ||
          (photo != null &&
              (photo is! String ||
                  !p.basename(directory.path).endsWith('_P$photo')))) {
        return const [];
      }
      final byName = {for (final file in files) p.basename(file.path): file};
      final result = <File>[];
      final seen = <String>{};
      for (final name in data['pages'] as List) {
        if (name is! String || !seen.add(name) || !byName.containsKey(name)) {
          return const [];
        }
        // Only another encoding of the very same page may be substituted.
        final alternate = preferred.isNotEmpty && preferred != data['format']
            ? byName[p.setExtension(name, '.$preferred')]
            : null;
        result.add(alternate ?? byName[name]!);
      }
      return List.unmodifiable(result);
    } on FormatException {
      return const [];
    } on FileSystemException {
      return const [];
    }
  }
}
