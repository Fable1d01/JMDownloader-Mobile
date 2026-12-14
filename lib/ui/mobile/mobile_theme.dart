import 'package:flutter/material.dart';

/// Reuse the same spacing and shapes across results, the shelf and offline files.
abstract final class MobileStyle {
  static const cover = BorderRadius.all(Radius.circular(12));
  static const panel = BorderRadius.all(Radius.circular(18));
  static const field = BorderRadius.all(Radius.circular(16));
  static const panelShape = RoundedRectangleBorder(borderRadius: panel);

  static double chipHeight(BuildContext context) =>
      48 + (MediaQuery.textScalerOf(context).scale(14) - 14).clamp(0, 42);
}

ColorScheme _blueScheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final seed = ColorScheme.fromSeed(
    seedColor: const Color(0xFF22ACFB),
    brightness: brightness,
  );
  final accent = dark ? const Color(0xFF83CDFF) : const Color(0xFF0068AB);
  final ink = dark ? const Color(0xFFE6F0F9) : const Color(0xFF13283D);
  final muted = dark ? const Color(0xFFABBDCF) : const Color(0xFF54697C);
  final tint = dark ? const Color(0xFF123E5C) : const Color(0xFFDDF1FF);
  final onTint = dark ? const Color(0xFFB5E2FF) : const Color(0xFF00548D);
  return seed.copyWith(
    primary: accent,
    onPrimary: dark ? const Color(0xFF002F4D) : Colors.white,
    primaryContainer: tint,
    onPrimaryContainer: onTint,
    secondaryContainer: tint,
    onSecondaryContainer: onTint,
    surface: dark ? const Color(0xFF0D151F) : const Color(0xFFF4F7FB),
    surfaceContainerLowest: dark ? const Color(0xFF09111B) : Colors.white,
    surfaceContainerLow: dark ? const Color(0xFF162330) : Colors.white,
    surfaceContainer: dark ? const Color(0xFF1C2C3C) : const Color(0xFFECF2F8),
    surfaceContainerHigh: dark
        ? const Color(0xFF223445)
        : const Color(0xFFE6EEF6),
    surfaceContainerHighest: dark
        ? const Color(0xFF2A3D50)
        : const Color(0xFFDCE8F3),
    onSurface: ink,
    onSurfaceVariant: muted,
    outlineVariant: dark ? const Color(0xFF314355) : const Color(0xFFD9E4EF),
    surfaceTint: accent,
  );
}

ThemeData buildMobileTheme({
  required Brightness brightness,
  ColorScheme? dynamicScheme,
}) {
  final scheme = dynamicScheme ?? _blueScheme(brightness);
  // Start with Material's platform typography, including system CJK fallback.
  final base = ThemeData(useMaterial3: true, colorScheme: scheme);
  final text = base.textTheme;
  final panel = scheme.surfaceContainerLow;
  final title = text.titleLarge!.copyWith(
    fontSize: 21,
    fontWeight: FontWeight.w700,
    letterSpacing: 0,
  );
  final buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(14),
  );
  final border = const OutlineInputBorder(
    borderRadius: MobileStyle.field,
    borderSide: BorderSide.none,
  );
  final selected = scheme.primary;
  final normal = scheme.onSurfaceVariant;
  return base.copyWith(
    scaffoldBackgroundColor: scheme.surface,
    textTheme: text.copyWith(
      titleLarge: title,
      titleMedium: text.titleMedium!.copyWith(fontWeight: FontWeight.w600),
      titleSmall: text.titleSmall!.copyWith(fontWeight: FontWeight.w600),
      bodySmall: text.bodySmall!.copyWith(color: normal, letterSpacing: 0),
    ),
    appBarTheme: AppBarTheme(
      centerTitle: false,
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: scheme.surface,
      titleTextStyle: title,
      surfaceTintColor: Colors.transparent,
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 72,
      elevation: 0,
      backgroundColor: panel,
      indicatorColor: scheme.primaryContainer,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected) ? selected : normal,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final active = states.contains(WidgetState.selected);
        return text.labelMedium!.copyWith(
          color: active ? selected : normal,
          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
        );
      }),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: panel,
      indicatorColor: scheme.primaryContainer,
      selectedIconTheme: IconThemeData(color: selected),
      selectedLabelTextStyle: text.labelLarge!.copyWith(color: selected),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: selected,
      unselectedLabelColor: normal,
      labelStyle: text.titleSmall!.copyWith(fontWeight: FontWeight.w700),
      unselectedLabelStyle: text.titleSmall,
      dividerColor: scheme.outlineVariant,
      dividerHeight: .5,
    ),
    cardTheme: CardThemeData(
      color: panel,
      margin: EdgeInsets.zero,
      shape: MobileStyle.panelShape,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
    ),
    chipTheme: ChipThemeData(
      showCheckmark: false,
      side: BorderSide.none,
      shape: const StadiumBorder(),
      backgroundColor: panel,
      selectedColor: scheme.primaryContainer,
      labelStyle: text.labelLarge!.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        color: WidgetStateColor.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? scheme.onPrimaryContainer
              : normal,
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: scheme.surfaceContainer,
      border: border,
      focusedBorder: border.copyWith(
        borderSide: BorderSide(color: selected, width: 1.5),
      ),
      hintStyle: text.bodyMedium!.copyWith(color: normal),
      prefixIconColor: normal,
    ),
    searchBarTheme: SearchBarThemeData(
      backgroundColor: WidgetStatePropertyAll(panel),
      shape: const WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: MobileStyle.field),
      ),
      hintStyle: WidgetStatePropertyAll(
        text.bodyMedium!.copyWith(color: normal),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.only(left: 16, right: 6),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(shape: buttonShape),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: buttonShape,
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        selectedBackgroundColor: scheme.primaryContainer,
        selectedForegroundColor: scheme.onPrimaryContainer,
        side: BorderSide(color: scheme.outlineVariant),
        shape: buttonShape,
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: panel,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: MobileStyle.field),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      linearTrackColor: scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(8),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: .7),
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
