import 'dart:async';
import 'dart:io';

import '../infrastructure/jm_direct/jm_mobile_client.dart';

/// 把底层异常转换为面向用户的简短中文文案。
String describeError(Object error) {
  if (error is JmDirectException) {
    final msg = error.message.trim();
    if (msg.isNotEmpty) {
      return msg;
    }
    return '请求禁漫服务失败 (${error.statusCode})';
  }
  if (error is TimeoutException) {
    return '请求超时，请检查网络或代理';
  }
  if (error is SocketException) {
    return '无法连接禁漫服务，请检查网络后重试';
  }
  final text = error.toString();
  const prefix = 'Exception: ';
  if (text.startsWith(prefix)) {
    return text.substring(prefix.length);
  }
  return text;
}

/// 判断一次失败是否适合直接提供「重试」按钮。
bool isRetryableError(Object error) =>
    error is! JmDirectException || error.retryable;
