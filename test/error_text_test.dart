import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/app/error_text.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_mobile_client.dart';

void main() {
  test('describeError maps SocketException and TimeoutException', () {
    expect(
      describeError(const SocketException('Connection refused')),
      contains('无法连接禁漫服务'),
    );
    expect(
      isRetryableError(const SocketException('Connection refused')),
      isTrue,
    );
    expect(describeError(TimeoutException('timed out')), '请求超时，请检查网络或代理');
  });

  test('describeError strips leading Exception prefix', () {
    expect(describeError(Exception('boom')), 'boom');
  });

  test('describeError maps JmDirectException message and retryable flag', () {
    const nonRetryable = JmDirectException(
      '找不到对应的本子：JM999',
      statusCode: 404,
      code: 'album_not_found',
      retryable: false,
    );
    expect(describeError(nonRetryable), '找不到对应的本子：JM999');
    expect(isRetryableError(nonRetryable), isFalse);

    const retryable = JmDirectException(
      '请求禁漫服务超时',
      statusCode: 504,
      retryable: true,
    );
    expect(describeError(retryable), '请求禁漫服务超时');
    expect(isRetryableError(retryable), isTrue);
  });
}
