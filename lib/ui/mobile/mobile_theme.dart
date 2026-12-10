import 'package:flutter/material.dart';

import '../../app/theme/tokens.dart';

/// 移动端标准 Material 3 主题。不设置自定义字体，沿用系统 UI/CJK 字体回退链。
ThemeData buildMobileTheme({
  required Brightness brightness,
  ColorScheme? dynamicScheme,
}) {
  final scheme = dynamicScheme ??
      ColorScheme.fromSeed(
        seedColor: JmColors.riso,
        brightness: brightness,
      );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    appBarTheme: const AppBarTheme(
      centerTitle: false,
      scrolledUnderElevation: 2,
    ),
    cardTheme: const CardThemeData(
      elevation: 0,
      clipBehavior: Clip.antiAlias,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      showDragHandle: true,
    ),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
    ),
  );
}

ThemeData buildMobileLightTheme({ColorScheme? dynamicScheme}) {
  return buildMobileTheme(
    brightness: Brightness.light,
    dynamicScheme: dynamicScheme,
  );
}

ThemeData buildMobileDarkTheme({ColorScheme? dynamicScheme}) {
  return buildMobileTheme(
    brightness: Brightness.dark,
    dynamicScheme: dynamicScheme,
  );
}
