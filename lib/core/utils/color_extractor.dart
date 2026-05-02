import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:palette_generator/palette_generator.dart';

class _ColorCandidate {
  final Color color;
  final HSLColor hsl;
  final int priority;
  final int population;
  final String name;

  _ColorCandidate({
    required this.color,
    required this.hsl,
    required this.priority,
    required this.population,
    required this.name,
  });
}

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
    // Приоритет: vibrant > dominant > darkVibrant > muted
    // Фильтруем серые и слишком блёклые цвета
    final List<_ColorCandidate> candidates = <_ColorCandidate>[];

    void addCandidate(PaletteColor? paletteColor, int priority, String name) {
      if (paletteColor == null) return;

      final Color color = paletteColor.color;
      final HSLColor hsl = HSLColor.fromColor(color);

      // Фильтруем серые цвета (низкая насыщенность)
      if (hsl.saturation < 0.15) return;

      // Фильтруем слишком тёмные или слишком светлые
      if (hsl.lightness < 0.1 || hsl.lightness > 0.85) return;

      candidates.add(_ColorCandidate(
        color: color,
        hsl: hsl,
        priority: priority,
        population: paletteColor.population,
        name: name,
      ));
    }

    // Добавляем кандидатов с приоритетами
    addCandidate(palette.vibrantColor, 1, 'vibrant');
    addCandidate(palette.dominantColor, 2, 'dominant');
    addCandidate(palette.darkVibrantColor, 3, 'darkVibrant');
    addCandidate(palette.lightVibrantColor, 4, 'lightVibrant');
    addCandidate(palette.mutedColor, 5, 'muted');
    addCandidate(palette.darkMutedColor, 6, 'darkMuted');

    if (candidates.isEmpty) {
      return _defaultColors();
    }

    // Сортируем: сначала по приоритету, потом по популярности
    candidates.sort((a, b) {
      final int priorityCompare = a.priority.compareTo(b.priority);
      if (priorityCompare != 0) return priorityCompare;
      return b.population.compareTo(a.population);
    });

    final List<Color> colors = <Color>[];

    // Берём лучший цвет как основной
    final _ColorCandidate primary = candidates.first;
    colors.add(_adjustColorForBackground(primary.hsl));

    // Добавляем дополнительные цвета, избегая дубликатов
    for (final _ColorCandidate candidate in candidates.skip(1)) {
      if (colors.length >= 3) break;

      final Color adjusted = _adjustColorForBackground(candidate.hsl);
      if (!_isDuplicateColor(colors, adjusted)) {
        colors.add(adjusted);
      }
    }

    // Если нашли мало цветов, генерируем вариации основного
    while (colors.length < 3) {
      final HSLColor base = HSLColor.fromColor(colors.first);
      final double offset = (colors.length == 1) ? -0.15 : 0.15;
      final Color variation = base
          .withLightness((base.lightness + offset).clamp(0.1, 0.7))
          .withSaturation((base.saturation * 0.9).clamp(0.2, 1.0))
          .toColor();

      if (!_isDuplicateColor(colors, variation)) {
        colors.add(variation);
      } else {
        break;
      }
    }

    return colors;
  }

  static Color _adjustColorForBackground(HSLColor hsl) {
    // Мягкая коррекция для фона: целевая яркость 0.25-0.45
    double targetLightness = hsl.lightness;

    if (hsl.lightness > 0.5) {
      // Яркие цвета: плавно затемняем
      targetLightness = 0.25 + (hsl.lightness - 0.5) * 0.4;
    } else if (hsl.lightness < 0.2) {
      // Слишком тёмные: немного осветляем
      targetLightness = 0.2 + hsl.lightness * 0.5;
    }

    // Немного повышаем насыщенность для выразительности
    final double targetSaturation = (hsl.saturation * 1.1).clamp(0.3, 1.0);

    return hsl
        .withLightness(targetLightness.clamp(0.2, 0.5))
        .withSaturation(targetSaturation)
        .toColor();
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
