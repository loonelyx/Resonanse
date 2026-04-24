import 'package:flutter/material.dart';

/// Colors sampled from the app icon (dark background + muted gray mark).
abstract final class ResonanseColors {
  /// Icon / adaptive background
  static const Color background = Color(0xFF141414);

  /// Pixel “R” and secondary UI (borders, inactive affordances)
  static const Color iconForeground = Color(0xFF4D4D4D);

  /// Primary readable text on dark surfaces (not in the icon; required for UI)
  static const Color onBackground = Color(0xFFE0E0E0);

  static const Color onForeground = Color(0xFFE0E0E0);
}

ThemeData buildResonanseDarkTheme() {
  final ColorScheme scheme = ColorScheme.fromSeed(
    seedColor: ResonanseColors.iconForeground,
    brightness: Brightness.dark,
  ).copyWith(
    surface: ResonanseColors.background,
    onSurface: ResonanseColors.onBackground,
    primary: ResonanseColors.iconForeground,
    onPrimary: ResonanseColors.onForeground,
    secondary: ResonanseColors.iconForeground,
    onSecondary: ResonanseColors.onForeground,
    outline: ResonanseColors.iconForeground,
    onSurfaceVariant: Color.lerp(
      ResonanseColors.iconForeground,
      ResonanseColors.onBackground,
      0.45,
    )!,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    fontFamily: 'Inter',
    textTheme: ThemeData(brightness: Brightness.dark).textTheme.copyWith(
      bodyLarge: const TextStyle(fontWeight: FontWeight.w500),
      bodyMedium: const TextStyle(fontWeight: FontWeight.w500),
      bodySmall: const TextStyle(fontWeight: FontWeight.w500),
      labelLarge: const TextStyle(fontWeight: FontWeight.w600),
      labelMedium: const TextStyle(fontWeight: FontWeight.w600),
      titleMedium: const TextStyle(fontWeight: FontWeight.w600),
      titleLarge: const TextStyle(fontWeight: FontWeight.w700),
    ),
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
    ),
    cardTheme: CardThemeData(
      color: Color.lerp(scheme.surface, ResonanseColors.iconForeground, 0.12),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outline.withValues(alpha: 0.35)),
      ),
    ),
    dividerTheme: DividerThemeData(color: scheme.outline.withValues(alpha: 0.35)),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Color.lerp(scheme.surface, ResonanseColors.iconForeground, 0.08),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: scheme.outline.withValues(alpha: 0.5)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: scheme.outline.withValues(alpha: 0.5)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: scheme.primary, width: 1.5),
      ),
      hintStyle: TextStyle(color: scheme.onSurfaceVariant),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        disabledBackgroundColor: scheme.primary.withValues(alpha: 0.35),
        disabledForegroundColor: scheme.onPrimary.withValues(alpha: 0.55),
      ),
    ),
  );
}
