import 'dart:io';

import 'package:path/path.dart' as p;

/// The chosen root may be an alias. Its resolved descendants must not be links.
class JmDownloadRoot {
  JmDownloadRoot._(this.path);

  final String path;

  static Future<JmDownloadRoot> open(String selectedPath) async {
    final root = Directory(selectedPath).absolute;
    await root.create(recursive: true);
    return JmDownloadRoot._(p.normalize(await root.resolveSymbolicLinks()));
  }

  Future<void> check(String candidate) async {
    final parts = p.split(p.relative(candidate, from: path));
    if (!p.isAbsolute(candidate) ||
        p.split(candidate).contains('..') ||
        !p.isWithin(path, candidate) ||
        !p.equals(await Directory(path).resolveSymbolicLinks(), path)) {
      throw const FileSystemException('下载路径超出所选目录');
    }
    var current = path;
    for (final part in parts) {
      current = p.join(current, part);
      final type = await FileSystemEntity.type(current, followLinks: false);
      if (type == FileSystemEntityType.link) {
        throw const FileSystemException('下载路径不能经过符号链接');
      }
      if (type != FileSystemEntityType.notFound &&
          !p.isWithin(path, await File(current).resolveSymbolicLinks())) {
        throw const FileSystemException('下载路径超出所选目录');
      }
    }
  }

  Future<File> outputFile(String target) async {
    await check(target);
    await check('$target.part');
    return File(target);
  }
}
