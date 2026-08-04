import 'package:flutter/material.dart';

/// Colors sampled from the app icon (dark background + muted gray mark).
abstract final class ResonanseColors {
  /// Icon / adaptive background
  static const Color background = Color(0xFF141414);

  /// Pixel “R” and secondary UI (borders, inactive affordances)
  static const Color iconForeground = Color(0xFF4D4D4D);

  /// Primary readable text on dark surfaces (not in the icon; required for UI)
  static const Color onBackground = Color(0xFFE0E0E0);

  // Primary surfaces are medium grey. Dark ink gives normal-size button text
  // an AA contrast ratio; light-on-grey was only about 3.2:1.
  static const Color onForeground = Color(0xFF050505);

  /// M3 accent colors
  static const Color primaryAccent = Color(0xFF7B7B7B);
  static const Color secondaryAccent = Color(0xFF5A5A5A);
  static const Color surfaceContainer = Color(0xFF1D1D1D);
  static const Color surfaceContainerHigh = Color(0xFF2A2A2A);
}

ThemeData buildResonanseDarkTheme() {
  final ColorScheme scheme =
      ColorScheme.fromSeed(
        seedColor: ResonanseColors.primaryAccent,
        brightness: Brightness.dark,
      ).copyWith(
        surface: ResonanseColors.background,
        onSurface: ResonanseColors.onBackground,
        surfaceContainerLowest: ResonanseColors.background,
        surfaceContainerLow: Color(0xFF1A1A1A),
        surfaceContainer: ResonanseColors.surfaceContainer,
        surfaceContainerHigh: ResonanseColors.surfaceContainerHigh,
        surfaceContainerHighest: Color(0xFF353535),
        primary: ResonanseColors.primaryAccent,
        onPrimary: ResonanseColors.onForeground,
        secondary: ResonanseColors.secondaryAccent,
        onSecondary: ResonanseColors.onForeground,
        outline: ResonanseColors.iconForeground,
        outlineVariant: Color(0xFF353535),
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
    // Every full-screen route sits above the shared neutral shader installed
    // by ResonanseApp. Component surfaces keep their opaque theme colors.
    scaffoldBackgroundColor: Colors.transparent,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surfaceContainer,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainer,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainer,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.outlineVariant, width: 1),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.outlineVariant, width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.primary, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.error, width: 1),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.error, width: 2),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      hintStyle: TextStyle(color: scheme.onSurfaceVariant),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        disabledBackgroundColor: scheme.primary.withValues(alpha: 0.35),
        disabledForegroundColor: scheme.onPrimary.withValues(alpha: 0.55),
        minimumSize: const Size(0, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: scheme.surfaceContainerHigh,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        minimumSize: const Size(0, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    iconButtonTheme: const IconButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll<Size>(Size.square(48)),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
    ),
    textButtonTheme: const TextButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll<Size>(Size(48, 48)),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
    ),
    outlinedButtonTheme: const OutlinedButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll<Size>(Size(48, 48)),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith<Color>((
          Set<WidgetState> states,
        ) {
          if (states.contains(WidgetState.selected)) {
            return scheme.surfaceContainerHigh;
          }
          return scheme.surfaceContainer;
        }),
        foregroundColor: WidgetStateProperty.resolveWith<Color>((
          Set<WidgetState> states,
        ) {
          if (states.contains(WidgetState.selected)) {
            return scheme.onSurface;
          }
          return scheme.onSurfaceVariant;
        }),
        side: WidgetStateProperty.resolveWith<BorderSide>((
          Set<WidgetState> states,
        ) {
          if (states.contains(WidgetState.selected)) {
            return BorderSide(color: scheme.outlineVariant, width: 1);
          }
          return BorderSide.none;
        }),
        shape: WidgetStateProperty.all(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith<Color>((
        Set<WidgetState> states,
      ) {
        if (states.contains(WidgetState.selected)) {
          return scheme.primary;
        }
        return scheme.outline;
      }),
      trackColor: WidgetStateProperty.resolveWith<Color>((
        Set<WidgetState> states,
      ) {
        if (states.contains(WidgetState.selected)) {
          return scheme.primary.withValues(alpha: 0.5);
        }
        return scheme.surfaceContainerHigh;
      }),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Color(0xE61B1B1B),
      surfaceTintColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      indicatorColor: Colors.white.withValues(alpha: 0.15),
      labelTextStyle: WidgetStateProperty.all(
        const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
      ),
      iconTheme: WidgetStateProperty.resolveWith<IconThemeData>((
        Set<WidgetState> states,
      ) {
        if (states.contains(WidgetState.selected)) {
          return IconThemeData(color: scheme.onSurface);
        }
        return IconThemeData(color: scheme.onSurfaceVariant);
      }),
    ),
  );
}
