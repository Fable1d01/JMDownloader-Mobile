import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_constants.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_crypto.dart';

void main() {
  // 以下黄金向量均由工作区 `JMComic-Crawler-Python` 的 JmCryptoTool 实跑生成。
  test('tokenAndTokenParam matches Python JmCryptoTool for both secrets', () {
    final t1 = JmCrypto.tokenAndTokenParam(1700566805);
    expect(t1.token, 'cce2cb071cd0cf371a2e34fd5ad66fd6');
    expect(t1.tokenParam, '1700566805,2.0.26');

    final t2 = JmCrypto.tokenAndTokenParam(
      1700566805,
      secret: JmConstants.appTokenSecret2,
    );
    expect(t2.token, '68afe23a1ff9e7a3f9c0a846bbf87e6f');
    expect(t2.tokenParam, '1700566805,2.0.26');
  });

  test('decodeRespData decrypts Python pycryptodome AES-256-ECB payload', () {
    const pyEncrypted =
        'TJCjuRlhIa56Yv3Qgpq/meMveNlBbmGA0m+Fpy8MtxoTR4KKgC1XgAbf4AG1httJspitMIOISRkvj/j1JiWIF/hIwThjpmfXG3GGR+PoIco=';

    final plain = JmCrypto.decodeRespData(pyEncrypted, 1700566805);
    final decoded = jsonDecode(plain) as Map<String, Object?>;

    expect(decoded['id'], 422866);
    expect(decoded['name'], '测试本子');
    expect(decoded['tags'], ['全彩', '中文']);
  });

  test('decodeRespData strips leading non-ASCII prefix like BOM', () {
    const pyEncrypted =
        'TJCjuRlhIa56Yv3Qgpq/meMveNlBbmGA0m+Fpy8MtxoTR4KKgC1XgAbf4AG1httJspitMIOISRkvj/j1JiWIF/hIwThjpmfXG3GGR+PoIco=';

    final plain = JmCrypto.decodeRespData('\uFEFF$pyEncrypted', 1700566805);
    expect(plain, contains('测试本子'));
  });

  test('encodeRespData round-trips with domain server secret', () {
    const payload = '{"Server":["www.cdnaspa.club","www.cdnplaystation6.cc"]}';
    final cipher = JmCrypto.encodeRespData(
      payload,
      '',
      secret: JmConstants.apiDomainServerSecret,
    );

    final plain = JmCrypto.decodeRespData(
      cipher,
      '',
      secret: JmConstants.apiDomainServerSecret,
    );
    expect(plain, payload);
  });
}
