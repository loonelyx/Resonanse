import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:palette_generator/palette_generator.dart';

class ColorExtractor {
  static Future<List<Color>> extractColorsFromImage(ui.Image image) async {
    try {
      final PaletteGenerator paletteGenerator = await PaletteGenerator.fromImage(
        image,
        maximumColorCount: 32,
      );

      return _processColors(paletteGenerator);
    } catch (e) {
      return _defaultColors();
    }
  }

  static Future<List<Color>> extractColorsFromImageProvider(
    ImageProvider imageProvider,
  ) async {
    try {
      final PaletteGenerator paletteGenerator = await PaletteGenerator.fromImageProvider(
        imageProvider,
        maximumColorCount: 32,
      );

      return _processColors(paletteGenerator);
    } catch (e) {
      return _defaultColors();
    }
  }

  static List<Color> _processColors(PaletteGenerator palette) {
    final List<Color> colors = <Color>[];

    // Собираем все доступные цвета с приоритетом
    final Map<String, PaletteColor?> colorMap = <String, PaletteColor?>{
      'vibrant': palette.vibrantColor,
      'darkVibrant': palette.darkVibrantColor,
      'lightVibrant': palette.lightVibrantColor,
      'muted': palette.mutedColor,
      'darkMuted': palette.darkMutedColor,
      'lightMuted': palette.lightMutedColor,
      'dominant': palette.dominantColor,
    };

    // Добавляем цвета с учетом их насыщенности и яркости
    for (final MapEntry<String, PaletteColor?> entry in colorMap.entries) {
      if (entry.value != null) {
        final Color color = entry.value!.color;
        final HSLColor hsl = HSLColor.fromColor(color);

        // Затемняем слишком яркие цвета для фона
        final Color adjustedColor = hsl.lightness > 0.5
            ? hsl.withLightness(hsl.lightness * 0.4).toColor()
            : hsl.lightness < 0.15
                ? hsl.withLightness(hsl.lightness * 1.5).toColor()
                : color;

        // Избегаем дубликатов
        if (!_isDuplicateColor(colors, adjustedColor)) {
          colors.add(adjustedColor);
        }
      }
    }

    // Если нашли мало цветов, добавляем вариации
    if (colors.length < 3 && colors.isNotEmpty) {
      final Color base = colors.first;
      final HSLColor hsl = HSLColor.fromColor(base);

      if (colors.length < 2) {
        colors.add(hsl.withLightness((hsl.lightness * 0.6).clamp(0.0, 1.0)).toColor());
      }
      if (colors.length < 3) {
        colors.add(hsl.withLightness((hsl.lightness * 1.4).clamp(0.0, 1.0)).toColor());
      }
    }

    if (colors.isEmpty) {
      return _defaultColors();
    }

    return colors.take(3).toList();
  }

  static bool _isDuplicateColor(List<Color> colors, Color newColor) {
    for (final Color existing in colors) {
      final double rDiff = (existing.red - newColor.red).abs() / 255.0;
      final double gDiff = (existing.green - newColor.green).abs() / 255.0;
      final double bDiff = (existing.blue - newColor.blue).abs() / 255.0;

      if (rDiff < 0.1 && gDiff < 0.1 && bDiff < 0.1) {
        return true;
      }
    }
    return false;
  }

  static List<Color> _defaultColors() {
    return <Color>[
      const Color(0xFF141414),
      const Color(0xFF0A0A0A),
      const Color(0xFF1A1A1A),
    ];
  }
}
