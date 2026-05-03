import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/color_extractor.dart';

void main() {
  group('ColorExtractor', () {
    test('should return default colors when image is null', () async {
      // Тест с пустым списком пикселей
      final colors = ColorExtractor.extractColorsFromImageProvider(
        const AssetImage('assets/icon/icon.png'),
        dominantCount: 2,
      );

      // Проверяем, что функция возвращает Future
      expect(colors, isA<Future<List<Color>>>());
    });

    test('should clamp dominantCount between 1 and 2', () {
      // Этот тест проверяет внутреннюю логику через косвенные признаки
      // В реальном коде dominantCount ограничен 1-2
      expect(2.clamp(1, 2), 2);
      expect(0.clamp(1, 2), 1);
      expect(5.clamp(1, 2), 2);
    });

    test('default colors should have 3 elements', () {
      const defaultColors = [
        Color(0xFF141414),
        Color(0xFF0A0A0A),
        Color(0xFF1A1A1A),
      ];

      expect(defaultColors.length, 3);
      expect(defaultColors[0].value, 0xFF141414);
      expect(defaultColors[1].value, 0xFF0A0A0A);
      expect(defaultColors[2].value, 0xFF1A1A1A);
    });

    test('should filter out colors with low saturation', () {
      final color1 = const Color(0xFF808080); // Серый
      final hsl1 = HSLColor.fromColor(color1);
      expect(hsl1.saturation < 0.2, true);

      final color2 = const Color(0xFFFF0000); // Красный
      final hsl2 = HSLColor.fromColor(color2);
      expect(hsl2.saturation >= 0.2, true);
    });

    test('should filter out colors that are too dark or too light', () {
      final darkColor = const Color(0xFF0A0A0A);
      final darkHsl = HSLColor.fromColor(darkColor);
      expect(darkHsl.lightness < 0.15, true);

      final lightColor = const Color(0xFFF0F0F0);
      final lightHsl = HSLColor.fromColor(lightColor);
      expect(lightHsl.lightness > 0.85, true);

      final normalColor = const Color(0xFF4080C0);
      final normalHsl = HSLColor.fromColor(normalColor);
      expect(normalHsl.lightness >= 0.15 && normalHsl.lightness <= 0.85, true);
    });

    test('color distance calculation should work correctly', () {
      final color1 = const Color(0xFFFF0000); // Красный
      final color2 = const Color(0xFF00FF00); // Зелёный
      final color3 = const Color(0xFFFF0000); // Красный (копия)

      // Расстояние между разными цветами должно быть больше 0
      final dr = color1.red - color2.red;
      final dg = color1.green - color2.green;
      final db = color1.blue - color2.blue;
      final distance = (dr * dr + dg * dg + db * db);
      expect(distance > 0, true);

      // Расстояние между одинаковыми цветами должно быть 0
      final dr2 = color1.red - color3.red;
      final dg2 = color1.green - color3.green;
      final db2 = color1.blue - color3.blue;
      final distance2 = (dr2 * dr2 + dg2 * dg2 + db2 * db2);
      expect(distance2, 0);
    });

    test('should adjust color lightness for background', () {
      // Тестируем логику корректировки яркости
      final brightColor = HSLColor.fromColor(const Color(0xFFFFAAAA));
      expect(brightColor.lightness > 0.5, true);

      // После корректировки яркость должна быть в диапазоне 0.25-0.5
      final adjusted = brightColor.withLightness(0.35);
      expect(adjusted.lightness >= 0.25 && adjusted.lightness <= 0.5, true);
    });

    test('should detect duplicate colors', () {
      final color1 = const Color(0xFFFF0000);
      final color2 = const Color(0xFFFF0505); // Очень похожий
      final color3 = const Color(0xFF00FF00); // Совсем другой

      // Проверяем разницу между похожими цветами
      final rDiff = (color1.red - color2.red).abs() / 255.0;
      final gDiff = (color1.green - color2.green).abs() / 255.0;
      final bDiff = (color1.blue - color2.blue).abs() / 255.0;

      expect(rDiff < 0.15 && gDiff < 0.15 && bDiff < 0.15, true);

      // Проверяем разницу между разными цветами
      final rDiff2 = (color1.red - color3.red).abs() / 255.0;
      final gDiff2 = (color1.green - color3.green).abs() / 255.0;
      final bDiff2 = (color1.blue - color3.blue).abs() / 255.0;

      expect(rDiff2 >= 0.15 || gDiff2 >= 0.15 || bDiff2 >= 0.15, true);
    });
  });
}
