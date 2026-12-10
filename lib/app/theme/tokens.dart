import 'package:flutter/material.dart';

/// 色板：取自漫画印刷物——纸、墨、网点，加一支孔版荧光粉作为唯一强调色。
abstract final class JmColors {
  static const Color paper = Color(0xFFEDEFF2);
  static const Color sheet = Color(0xFFFFFFFF);
  static const Color sumi = Color(0xFF1E2433);
  static const Color tone = Color(0xFF9AA1AE);
  static const Color riso = Color(0xFFF2399B);
  static const Color alert = Color(0xFFD7263D);

  /// 浅网点底，用于进度条轨道、占位底色。
  static const Color toneLight = Color(0xFFDCE0E6);
}

abstract final class JmSpace {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
}

abstract final class JmRadius {
  static const double sm = 4;
  static const BorderRadius all = BorderRadius.all(Radius.circular(sm));
}

abstract final class JmStroke {
  static const double ink = 2;
}

/// 无模糊的硬投影，模拟套印错位。
List<BoxShadow> jmHardShadow(double offset, {Color color = JmColors.riso}) {
  return [
    BoxShadow(color: color, offset: Offset(offset, offset), blurRadius: 0),
  ];
}
