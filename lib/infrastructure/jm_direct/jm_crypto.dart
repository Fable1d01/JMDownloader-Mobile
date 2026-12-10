import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

import 'jm_constants.dart';

/// 禁漫移动端 API 的请求签名与 AES-256-ECB 响应加解密。
/// 与 `JMComic-Crawler-Python` 的 `JmCryptoTool` 保持逐字节一致。
abstract final class JmCrypto {
  static String md5Hex(String input) {
    return md5.convert(utf8.encode(input)).toString();
  }

  /// 计算请求头所需的 `token` 与 `tokenparam`。
  static ({String token, String tokenParam}) tokenAndTokenParam(
    Object ts, {
    String version = JmConstants.defaultAppVersion,
    String secret = JmConstants.appTokenSecret,
  }) {
    final tsStr = ts.toString();
    return (
      token: md5Hex('$tsStr$secret'),
      tokenParam: '$tsStr,$version',
    );
  }

  /// 去除响应文本开头的非 ASCII 字符（域名服务器响应偶发 BOM/脏前缀）。
  static String stripLeadingNonAscii(String text) {
    var start = 0;
    while (start < text.length && text.codeUnitAt(start) > 0x7F) {
      start++;
    }
    return start == 0 ? text : text.substring(start);
  }

  /// 解密移动端 API 返回的 Base64 + AES-256-ECB + PKCS7 文本。
  static String decodeRespData(
    String data,
    Object ts, {
    String secret = JmConstants.appDataSecret,
  }) {
    final cleaned = stripLeadingNonAscii(data).trim();
    final encrypted = base64.decode(cleaned);
    if (encrypted.isEmpty || encrypted.length % 16 != 0) {
      throw const FormatException('AES 密文长度必须是 16 字节的非零倍数');
    }

    final keyBytes = Uint8List.fromList(utf8.encode(md5Hex('$ts$secret')));
    final cipher = ECBBlockCipher(AESEngine())
      ..init(false, KeyParameter(keyBytes));

    final decrypted = Uint8List(encrypted.length);
    for (var offset = 0; offset < encrypted.length; offset += 16) {
      cipher.processBlock(encrypted, offset, decrypted, offset);
    }

    final padLength = decrypted.last;
    if (padLength < 1 || padLength > 16 || padLength > decrypted.length) {
      throw FormatException('无效的 PKCS7 填充长度: $padLength');
    }
    final unpadded = decrypted.sublist(0, decrypted.length - padLength);
    return utf8.decode(unpadded);
  }

  /// 反向加密明文（主要用于离线单元测试与本地 Mock Server）。
  static String encodeRespData(
    String plainText,
    Object ts, {
    String secret = JmConstants.appDataSecret,
  }) {
    final raw = utf8.encode(plainText);
    final padLength = 16 - (raw.length % 16);
    final padded = Uint8List(raw.length + padLength)
      ..setAll(0, raw)
      ..fillRange(raw.length, raw.length + padLength, padLength);

    final keyBytes = Uint8List.fromList(utf8.encode(md5Hex('$ts$secret')));
    final cipher = ECBBlockCipher(AESEngine())
      ..init(true, KeyParameter(keyBytes));

    final encrypted = Uint8List(padded.length);
    for (var offset = 0; offset < padded.length; offset += 16) {
      cipher.processBlock(padded, offset, encrypted, offset);
    }
    return base64.encode(encrypted);
  }
}
