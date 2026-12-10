import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmdownloader_app/ui/mobile/mobile_theme.dart';

void main() {
  test('mobile light and dark themes keep system typography contract', () {
    final source = File('lib/ui/mobile/mobile_theme.dart').readAsStringSync();
    expect(RegExp(r'\bfontFamily\s*:').allMatches(source), isEmpty);
    expect(RegExp(r'\bfontFamilyFallback\s*:').allMatches(source), isEmpty);

    final light = buildMobileLightTheme();
    final dark = buildMobileDarkTheme();
    final baseLight = ThemeData(useMaterial3: true, brightness: Brightness.light);
    final baseDark = ThemeData(useMaterial3: true, brightness: Brightness.dark);

    expect(light.brightness, Brightness.light);
    expect(dark.brightness, Brightness.dark);
    expect(light.useMaterial3, isTrue);
    expect(dark.useMaterial3, isTrue);
    expect(
      light.textTheme.bodyMedium?.fontFamily,
      baseLight.textTheme.bodyMedium?.fontFamily,
    );
    expect(
      dark.textTheme.bodyMedium?.fontFamily,
      baseDark.textTheme.bodyMedium?.fontFamily,
    );
  });
}
