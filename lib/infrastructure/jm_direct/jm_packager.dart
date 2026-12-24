import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;

import 'jm_mobile_client.dart';

/// 后台打包取消令牌，可在任意时刻通知打包 Isolate 中止并清理 `.part` 临时文件。
class JmPackageCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    for (final listener in List<void Function()>.from(_listeners)) {
      listener();
    }
  }

  void addListener(void Function() listener) {
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

/// 打包流程被用户或生命周期取消时抛出的异常。
class JmPackageCancelledException implements Exception {
  const JmPackageCancelledException();

  @override
  String toString() => '打包已取消';
}

/// 纯 Dart 流式 ZIP 与 PDF 打包器（在后台 Isolate 中执行，保持恒定低内存）。
abstract final class JmPackager {
  static final RegExp _illegalChars = RegExp(r'[<>:"/\\|?*\x00-\x1F]');
  static final RegExp _multiSpace = RegExp(r'\s+');

  /// 清理 Windows 与 Android 路径非法字符，并限制最大长度。
  static String sanitizeFileName(String raw, {String fallback = 'album'}) {
    var cleaned =
        raw.replaceAll(_illegalChars, '_').replaceAll(_multiSpace, ' ').trim();
    cleaned = cleaned.replaceAll(RegExp(r'^[\s.]+|[\s.]+$'), '');
    final name = StringBuffer();
    var bytes = 0;
    for (final rune in cleaned.runes) {
      final char = String.fromCharCode(rune);
      final charBytes = utf8.encode(char).length;
      // Leave space for the chapter ID, order, extension and .part on Android.
      if (name.length + char.length > 80 || bytes + charBytes > 195) break;
      name.write(char);
      bytes += charBytes;
    }
    cleaned = name.toString().trimRight();
    return cleaned.isEmpty ? fallback : cleaned;
  }

  /// 将给定文件列表在后台 Isolate 中流式打包为 Store 模式 ZIP（通过 `.part` 原子写入）。
  static Future<File> packageZip({
    required List<({String archivePath, File file})> entries,
    required File outputFile,
    void Function(int completed, int total)? onProgress,
    JmPackageCancelToken? cancelToken,
  }) async {
    if (entries.isEmpty) {
      throw const JmDirectException(
        '没有可打包的文件',
        code: 'empty_package',
        retryable: false,
      );
    }
    final rawEntries = <(String, String)>[
      for (final entry in entries) (entry.archivePath, entry.file.path),
    ];
    final outputPath = outputFile.path;
    await _runPackagingIsolate<(SendPort, List<(String, String)>, String)>(
      entryPoint: _zipWorker,
      buildArgs: (replyPort) => (replyPort, rawEntries, outputPath),
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    return outputFile;
  }

  /// 将有序图片文件在后台 Isolate 中流式写入无边距全屏页 PDF（通过 `.part` 原子写入）。
  static Future<File> packagePdf({
    required List<File> imageFiles,
    required File outputFile,
    void Function(int completed, int total)? onProgress,
    JmPackageCancelToken? cancelToken,
  }) async {
    if (imageFiles.isEmpty) {
      throw const JmDirectException(
        '没有可打包的图片',
        code: 'empty_package',
        retryable: false,
      );
    }
    final inputPaths = <String>[
      for (final file in imageFiles) file.path,
    ];
    final outputPath = outputFile.path;
    await _runPackagingIsolate<(SendPort, List<String>, String)>(
      entryPoint: _pdfWorker,
      buildArgs: (replyPort) => (replyPort, inputPaths, outputPath),
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    return outputFile;
  }

  static Future<void> _runPackagingIsolate<T>({
    required Future<void> Function(T args) entryPoint,
    required T Function(SendPort replyPort) buildArgs,
    void Function(int completed, int total)? onProgress,
    JmPackageCancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      throw const JmPackageCancelledException();
    }

    final replyPort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    final completer = Completer<void>();
    SendPort? workerControlPort;

    void forwardCancel() {
      workerControlPort?.send(true);
    }

    cancelToken?.addListener(forwardCancel);

    late final StreamSubscription<Object?> replySub;
    late final StreamSubscription<Object?> errorSub;
    late final StreamSubscription<Object?> exitSub;

    replySub = replyPort.listen((message) {
      if (message is List<Object?> && message.isNotEmpty) {
        switch (message[0]) {
          case 'ready':
            workerControlPort = message[1] as SendPort;
            if (cancelToken?.isCancelled ?? false) {
              workerControlPort?.send(true);
            }
          case 'progress':
            onProgress?.call(message[1] as int, message[2] as int);
          case 'done':
            if (!completer.isCompleted) {
              completer.complete();
            }
          case 'cancelled':
            if (!completer.isCompleted) {
              completer.completeError(const JmPackageCancelledException());
            }
          case 'jm_error':
            if (!completer.isCompleted) {
              completer.completeError(
                JmDirectException(
                  message[1] as String,
                  statusCode: message[2] as int,
                  code: message[3] as String,
                  retryable: message[4] as bool,
                ),
              );
            }
          case 'error':
            if (!completer.isCompleted) {
              completer.completeError(StateError(message[1] as String));
            }
        }
      }
    });

    errorSub = errorPort.listen((errorPair) {
      if (!completer.isCompleted) {
        if (errorPair is List<Object?> && errorPair.isNotEmpty) {
          completer.completeError(StateError(errorPair[0].toString()));
        } else {
          completer.completeError(StateError(errorPair.toString()));
        }
      }
    });

    exitSub = exitPort.listen((_) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('打包后台线程意外退出'));
      }
    });

    try {
      await Isolate.spawn<T>(
        entryPoint,
        buildArgs(replyPort.sendPort),
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
        errorsAreFatal: true,
      );
      await completer.future;
    } finally {
      cancelToken?.removeListener(forwardCancel);
      await replySub.cancel();
      await errorSub.cancel();
      await exitSub.cancel();
      replyPort.close();
      errorPort.close();
      exitPort.close();
    }
  }

  static Future<void> _zipWorker(
    (SendPort, List<(String, String)>, String) args,
  ) {
    final (replyPort, entries, outputPath) = args;
    return _runWorkerCore(
      replyPort,
      (isCancelled) =>
          _packageZipAsync(entries, outputPath, replyPort, isCancelled),
    );
  }

  static Future<void> _pdfWorker(
    (SendPort, List<String>, String) args,
  ) {
    final (replyPort, inputPaths, outputPath) = args;
    return _runWorkerCore(
      replyPort,
      (isCancelled) =>
          _packagePdfAsync(inputPaths, outputPath, replyPort, isCancelled),
    );
  }

  static Future<void> _runWorkerCore(
    SendPort replyPort,
    Future<void> Function(bool Function() isCancelled) body,
  ) async {
    final controlPort = ReceivePort();
    var cancelled = false;
    final sub = controlPort.listen((_) {
      cancelled = true;
    });
    replyPort.send(<Object?>['ready', controlPort.sendPort]);
    try {
      await body(() => cancelled);
      replyPort.send(const <Object?>['done']);
    } on JmPackageCancelledException {
      replyPort.send(const <Object?>['cancelled']);
    } on JmDirectException catch (error) {
      replyPort.send(<Object?>[
        'jm_error',
        error.message,
        error.statusCode,
        error.code,
        error.retryable,
      ]);
    } catch (error) {
      replyPort.send(<Object?>['error', error.toString()]);
    } finally {
      await sub.cancel();
      controlPort.close();
    }
  }

  static Future<void> _packageZipAsync(
    List<(String, String)> entries,
    String outputPath,
    SendPort replyPort,
    bool Function() isCancelled,
  ) async {
    final target = File(outputPath);
    target.parent.createSync(recursive: true);
    final partPath = '$outputPath.part';
    final partFile = File(partPath);
    if (partFile.existsSync()) {
      partFile.deleteSync();
    }

    var succeeded = false;
    try {
      final output = OutputFileStream(partPath);
      try {
        final encoder = ZipEncoder()
          ..startEncode(output, level: DeflateLevel.none);
        final total = entries.length;
        for (var i = 0; i < total; i++) {
          if (isCancelled()) {
            throw const JmPackageCancelledException();
          }
          final (archivePath, filePath) = entries[i];
          final normalizedPath = archivePath.replaceAll('\\', '/');
          final sourceFile = File(filePath);
          final stat = sourceFile.statSync();
          final input = InputFileStream(filePath);
          try {
            final archiveFile = ArchiveFile.stream(normalizedPath, input)
              // 必须显式指定 CompressionType.none，避免 archive 4.0.9 走内存 deflate 缓冲。
              ..compression = CompressionType.none
              ..lastModTime = stat.modified.millisecondsSinceEpoch ~/ 1000
              ..mode = stat.mode;
            encoder.add(archiveFile);
          } finally {
            input.closeSync();
          }
          replyPort.send(<Object?>['progress', i + 1, total]);
          // 让出微任务/事件循环，以便及时接收来自主 Isolate 的取消信号。
          await Future<void>.delayed(Duration.zero);
        }
        if (isCancelled()) {
          throw const JmPackageCancelledException();
        }
        encoder.endEncode();
        output.closeSync();
      } finally {
        if (output.isOpen) {
          output.closeSync();
        }
      }

      if (isCancelled()) {
        throw const JmPackageCancelledException();
      }
      partFile.renameSync(outputPath);
      succeeded = true;
    } finally {
      if (!succeeded && partFile.existsSync()) {
        try {
          partFile.deleteSync();
        } catch (_) {}
      }
    }
  }

  static Future<void> _packagePdfAsync(
    List<String> inputPaths,
    String outputPath,
    SendPort replyPort,
    bool Function() isCancelled,
  ) async {
    final target = File(outputPath);
    target.parent.createSync(recursive: true);
    final partFile = File('$outputPath.part');
    if (partFile.existsSync()) {
      partFile.deleteSync();
    }

    var succeeded = false;
    try {
      final raf = partFile.openSync(mode: FileMode.write);
      try {
        final writer = _PdfStreamWriter(raf);
        writer.writeAscii('%PDF-1.4\n');
        writer.writeBytes(
          Uint8List.fromList(const <int>[0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]),
        );

        final pageIds = <int>[];
        final zlib = ZLibCodec(level: 6);
        final total = inputPaths.length;

        for (var i = 0; i < total; i++) {
          if (isCancelled()) {
            throw const JmPackageCancelledException();
          }
          final path = inputPaths[i];
          final imgId = 3 + i * 3;
          final contentId = 4 + i * 3;
          final pageId = 5 + i * 3;
          pageIds.add(pageId);

          final rawBytes = File(path).readAsBytesSync();
          final jpegHeader = _tryParseJpegHeader(rawBytes);

          final int width;
          final int height;
          if (jpegHeader != null) {
            width = jpegHeader.width;
            height = jpegHeader.height;
            writer.beginObject(imgId);
            writer.writeAscii(
              '<< /Type /XObject /Subtype /Image '
              '/Width $width /Height $height '
              '/ColorSpace ${jpegHeader.colorSpace} /BitsPerComponent 8 '
              '/Filter /DCTDecode /Length ${rawBytes.length} >>\n'
              'stream\n',
            );
            writer.writeBytes(rawBytes);
            writer.writeAscii('\nendstream\n');
            writer.endObject();
          } else {
            final decoded = img.decodeImage(rawBytes, frame: 0);
            if (decoded == null) {
              throw JmDirectException(
                '无法解码图片：$path',
                code: 'invalid_image',
                retryable: false,
              );
            }
            width = decoded.width;
            height = decoded.height;
            final rgbBytes = _toRgbUint8List(decoded);
            final compressed = Uint8List.fromList(zlib.encode(rgbBytes));

            writer.beginObject(imgId);
            writer.writeAscii(
              '<< /Type /XObject /Subtype /Image '
              '/Width $width /Height $height '
              '/ColorSpace /DeviceRGB /BitsPerComponent 8 '
              '/Filter /FlateDecode /Length ${compressed.length} >>\n'
              'stream\n',
            );
            writer.writeBytes(compressed);
            writer.writeAscii('\nendstream\n');
            writer.endObject();
          }

          final contentPayload =
              ascii.encode('q\n$width 0 0 $height 0 0 cm\n/Im0 Do\nQ\n');
          writer.beginObject(contentId);
          writer.writeAscii(
            '<< /Length ${contentPayload.length} >>\nstream\n',
          );
          writer.writeBytes(Uint8List.fromList(contentPayload));
          writer.writeAscii('\nendstream\n');
          writer.endObject();

          writer.beginObject(pageId);
          writer.writeAscii(
            '<< /Type /Page /Parent 2 0 R '
            '/MediaBox [0 0 $width $height] '
            '/Resources << /XObject << /Im0 $imgId 0 R >> >> '
            '/Contents $contentId 0 R >>\n',
          );
          writer.endObject();

          replyPort.send(<Object?>['progress', i + 1, total]);
          await Future<void>.delayed(Duration.zero);
        }

        if (isCancelled()) {
          throw const JmPackageCancelledException();
        }

        final kids = pageIds.map((id) => '$id 0 R').join(' ');
        writer.beginObject(2);
        writer.writeAscii(
          '<< /Type /Pages /Kids [$kids] /Count ${pageIds.length} >>\n',
        );
        writer.endObject();

        writer.beginObject(1);
        writer.writeAscii('<< /Type /Catalog /Pages 2 0 R >>\n');
        writer.endObject();

        final totalObjects = 3 + total * 3;
        final xrefOffset = writer.offset;
        writer.writeAscii('xref\n0 $totalObjects\n');
        writer.writeAscii('0000000000 65535 f \n');
        for (var id = 1; id < totalObjects; id++) {
          final objOffset = writer.offsetOf(id);
          writer
              .writeAscii('${objOffset.toString().padLeft(10, '0')} 00000 n \n');
        }
        writer.writeAscii(
          'trailer\n'
          '<< /Size $totalObjects /Root 1 0 R >>\n'
          'startxref\n'
          '$xrefOffset\n'
          '%%EOF\n',
        );
        raf.flushSync();
      } finally {
        raf.closeSync();
      }

      if (isCancelled()) {
        throw const JmPackageCancelledException();
      }
      partFile.renameSync(outputPath);
      succeeded = true;
    } finally {
      if (!succeeded && partFile.existsSync()) {
        try {
          partFile.deleteSync();
        } catch (_) {}
      }
    }
  }

  static Uint8List _toRgbUint8List(img.Image decoded) {
    if (decoded.hasAlpha) {
      final canvas = img.Image(
        width: decoded.width,
        height: decoded.height,
        numChannels: 3,
      );
      img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
      img.compositeImage(canvas, decoded);
      return canvas.toUint8List();
    }
    // An indexed GIF reports its palette's channels, not its byte stride.
    if (!decoded.hasPalette &&
        decoded.numChannels == 3 &&
        decoded.format == img.Format.uint8) {
      return decoded.toUint8List();
    }
    return decoded
        .convert(format: img.Format.uint8, numChannels: 3)
        .toUint8List();
  }

  static _JpegHeader? _tryParseJpegHeader(Uint8List bytes) {
    if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
      return null;
    }
    var pos = 2;
    while (pos < bytes.length) {
      if (bytes[pos] != 0xFF) {
        pos++;
        continue;
      }
      while (pos < bytes.length && bytes[pos] == 0xFF) {
        pos++;
      }
      if (pos >= bytes.length) {
        break;
      }
      final marker = bytes[pos++];
      if (marker == 0x00 ||
          marker == 0xD8 ||
          marker == 0x01 ||
          (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }
      if (marker == 0xD9 || marker == 0xDA) {
        break;
      }
      if (pos + 2 > bytes.length) {
        break;
      }
      final segLen = (bytes[pos] << 8) | bytes[pos + 1];
      if (segLen < 2 || pos + segLen > bytes.length) {
        break;
      }
      if (marker == 0xC0 || marker == 0xC1 || marker == 0xC2) {
        if (segLen >= 8) {
          final precision = bytes[pos + 2];
          final height = (bytes[pos + 3] << 8) | bytes[pos + 4];
          final width = (bytes[pos + 5] << 8) | bytes[pos + 6];
          final components = bytes[pos + 7];
          if (precision == 8 &&
              width > 0 &&
              height > 0 &&
              (components == 1 || components == 3)) {
            return _JpegHeader(
              width: width,
              height: height,
              colorSpace: components == 1 ? '/DeviceGray' : '/DeviceRGB',
            );
          }
        }
        return null;
      }
      pos += segLen;
    }
    return null;
  }
}

class _JpegHeader {
  const _JpegHeader({
    required this.width,
    required this.height,
    required this.colorSpace,
  });

  final int width;
  final int height;
  final String colorSpace;
}

class _PdfStreamWriter {
  _PdfStreamWriter(this._raf);

  final RandomAccessFile _raf;
  final Map<int, int> _objectOffsets = <int, int>{};
  int _offset = 0;

  int get offset => _offset;

  int offsetOf(int objectId) => _objectOffsets[objectId]!;

  void writeAscii(String text) {
    final bytes = ascii.encode(text);
    _raf.writeFromSync(bytes);
    _offset += bytes.length;
  }

  void writeBytes(Uint8List bytes) {
    _raf.writeFromSync(bytes);
    _offset += bytes.length;
  }

  void beginObject(int id) {
    _objectOffsets[id] = _offset;
    writeAscii('$id 0 obj\n');
  }

  void endObject() {
    writeAscii('endobj\n');
  }
}
