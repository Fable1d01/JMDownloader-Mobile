import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_image_decoder.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_image_limits.dart';
import 'package:jmdownloader_app/infrastructure/jm_direct/jm_mobile_client.dart';

void main() {
  test('album date metadata accepts dates and Unix seconds', () {
    expect(JmMobileClient.formatAlbumDate(1700000000),matches(RegExp(r'^2023-11-1[45]$')));
    expect(JmMobileClient.formatAlbumDate('2026-12-01'),'2026-12-01');
    expect(JmMobileClient.formatAlbumDate(0),isEmpty);
  });
  test('a normal animated GIF is preserved for every output setting', () async {
    final animation = img.Image(width: 4, height: 4);
    for (var i=1; i<40; i++) {
      animation.addFrame(img.Image(width:4,height:4)..setPixelRgb(0, 0, i, 0, 0));
    }
    final bytes = img.encodeGif(animation);
    for (final format in ['png','jpg','webp']) {
      final page = await JmImageDecoder.decodePage(bytes, scrambleId: 1, aid: 100, filename:'page.gif', outputFormat:format);
      expect(page.extension,'gif');
      expect(page.bytes, orderedEquals(bytes));
    }
    expect(() => JmImageLimits.checkDimensions(1280,8000,1), returnsNormally);
    expect(() => JmImageLimits.checkDimensions(12000,12000,1), throwsFormatException);
    expect(() => JmImageLimits.checkDimensions(1280,8000,40,gif:true), throwsFormatException);
  });
}
