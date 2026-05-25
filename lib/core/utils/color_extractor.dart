import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

class _ColorCandidate {
  final Color color;
  final HSLColor hsl;
  final int population;

  _ColorCandidate({
    required this.color,
    required this.hsl,
    required this.population,
  });
}

class ColorExtractor {
  static Future<List<Color>> extractColorsFromImage(
    ui.Image image, {
    int dominantCount = 2,
  }) async {
    try {
      final List<Color> pixels = await _samplePixels(image);
      return _extractDominantColors(pixels, dominantCount);
    } catch (e) {
      debugPrint('[ColorExtractor] Error: $e');
      return _defaultColors();
    }
  }

  static Future<List<Color>> extractColorsFromImageProvider(
    ImageProvider imageProvider, {
    int dominantCount = 2,
  }) async {
    try {
      final ui.Image image = await _loadImage(imageProvider);
      final List<Color> pixels = await _samplePixels(image);
      return _extractDominantColors(pixels, dominantCount);
    } catch (e) {
      debugPrint('[ColorExtractor] Error: $e');
      return _defaultColors();
    }
  }

  static Future<ui.Image> _loadImage(ImageProvider provider) async {
    final ImageStream stream = provider.resolve(const ImageConfiguration());
    final Completer<ui.Image> completer = Completer<ui.Image>();
    late ImageStreamListener listener;
    Timer? timeout;

    listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) {
        timeout?.cancel();
        if (!completer.isCompleted) {
          completer.complete(info.image);
        }
        stream.removeListener(listener);
      },
      onError: (Object error, StackTrace? stackTrace) {
        timeout?.cancel();
        stream.removeListener(listener);
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );

    stream.addListener(listener);

    // Таймаут: если изображение не загрузилось за 5 секунд — отменяем.
    timeout = Timer(const Duration(seconds: 5), () {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.completeError(TimeoutException('Image load timed out'));
      }
    });

    return completer.future;
  }

  static Future<List<Color>> _samplePixels(ui.Image image) async {
    final ByteData? data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return <Color>[];

    final List<Color> pixels = <Color>[];
    final int width = image.width;
    final int height = image.height;

    // Сэмплируем каждый 8-й пиксель для производительности
    const int step = 8;

    for (int y = 0; y < height; y += step) {
      for (int x = 0; x < width; x += step) {
        final int offset = (y * width + x) * 4;
        final int r = data.getUint8(offset);
        final int g = data.getUint8(offset + 1);
        final int b = data.getUint8(offset + 2);
        final int a = data.getUint8(offset + 3);

        // Пропускаем прозрачные и почти прозрачные пиксели
        if (a < 128) continue;

        final Color color = Color.fromARGB(255, r, g, b);
        final HSLColor hsl = HSLColor.fromColor(color);

        // Фильтруем серые, слишком тёмные и слишком светлые
        if (hsl.saturation < 0.2) continue;
        if (hsl.lightness < 0.15 || hsl.lightness > 0.85) continue;

        pixels.add(color);
      }
    }

    return pixels;
  }

  static List<Color> _extractDominantColors(List<Color> pixels, int dominantCount) {
    if (pixels.isEmpty) return _defaultColors();

    // Ограничиваем dominantCount от 1 до 2
    final int count = dominantCount.clamp(1, 2);

    // K-means кластеризация для поиска 3 кластеров
    const int k = 3;
    const int maxIterations = 10;

    final List<_Cluster> clusters = _kMeansClustering(pixels, k, maxIterations);

    // Сортируем кластеры по размеру (популярности)
    clusters.sort((a, b) => b.pixels.length.compareTo(a.pixels.length));

    final List<_ColorCandidate> candidates = <_ColorCandidate>[];

    for (final _Cluster cluster in clusters) {
      if (cluster.pixels.isEmpty) continue;

      final Color color = cluster.centroid;
      final HSLColor hsl = HSLColor.fromColor(color);

      candidates.add(_ColorCandidate(
        color: color,
        hsl: hsl,
        population: cluster.pixels.length,
      ));
    }

    if (candidates.isEmpty) return _defaultColors();

    // Берём только запрошенное количество доминирующих цветов
    final List<Color> result = <Color>[];

    for (final _ColorCandidate candidate in candidates.take(count)) {
      final Color adjusted = _adjustColorForBackground(candidate.hsl);

      // Избегаем слишком похожих цветов
      if (result.isEmpty || !_isDuplicateColor(result, adjusted)) {
        result.add(adjusted);
      }
    }

    // Если получили меньше цветов чем нужно, добавляем вариации
    while (result.length < count && result.isNotEmpty) {
      final HSLColor base = HSLColor.fromColor(result.first);
      final Color variation = base
          .withLightness((base.lightness - 0.1).clamp(0.15, 0.5))
          .toColor();

      if (!_isDuplicateColor(result, variation)) {
        result.add(variation);
      } else {
        break;
      }
    }

    // Всегда добавляем третий цвет как тёмный вариант для плавного градиента
    if (result.isNotEmpty) {
      final HSLColor base = HSLColor.fromColor(result.first);
      final Color darkVariation = base
          .withLightness((base.lightness * 0.6).clamp(0.1, 0.3))
          .withSaturation((base.saturation * 0.8).clamp(0.2, 1.0))
          .toColor();
      result.add(darkVariation);
    }

    return result.isEmpty ? _defaultColors() : result;
  }

  static List<_Cluster> _kMeansClustering(List<Color> pixels, int k, int maxIterations) {
    if (pixels.length < k) {
      return pixels.map((c) => _Cluster(c, <Color>[c])).toList();
    }

    final math.Random random = math.Random();

    // Инициализация центроидов случайными пикселями
    final List<Color> centroids = <Color>[];
    final Set<int> usedIndices = <int>{};

    while (centroids.length < k) {
      final int index = random.nextInt(pixels.length);
      if (!usedIndices.contains(index)) {
        centroids.add(pixels[index]);
        usedIndices.add(index);
      }
    }

    // Итерации k-means
    for (int iteration = 0; iteration < maxIterations; iteration++) {
      // Назначаем пиксели к ближайшим центроидам
      final List<List<Color>> clusters = List.generate(k, (_) => <Color>[]);

      for (final Color pixel in pixels) {
        int nearestIndex = 0;
        double minDistance = double.infinity;

        for (int i = 0; i < k; i++) {
          final double distance = _colorDistance(pixel, centroids[i]);
          if (distance < minDistance) {
            minDistance = distance;
            nearestIndex = i;
          }
        }

        clusters[nearestIndex].add(pixel);
      }

      // Пересчитываем центроиды
      bool changed = false;
      for (int i = 0; i < k; i++) {
        if (clusters[i].isEmpty) continue;

        final Color newCentroid = _calculateCentroid(clusters[i]);
        if (_colorDistance(centroids[i], newCentroid) > 1.0) {
          centroids[i] = newCentroid;
          changed = true;
        }
      }

      // Если центроиды не изменились, останавливаемся
      if (!changed) break;
    }

    // Финальное назначение
    final List<List<Color>> finalClusters = List.generate(k, (_) => <Color>[]);

    for (final Color pixel in pixels) {
      int nearestIndex = 0;
      double minDistance = double.infinity;

      for (int i = 0; i < k; i++) {
        final double distance = _colorDistance(pixel, centroids[i]);
        if (distance < minDistance) {
          minDistance = distance;
          nearestIndex = i;
        }
      }

      finalClusters[nearestIndex].add(pixel);
    }

    return List.generate(
      k,
      (i) => _Cluster(centroids[i], finalClusters[i]),
    );
  }

  static double _colorDistance(Color a, Color b) {
    // Евклидово расстояние в RGB пространстве
    final int dr = a.red - b.red;
    final int dg = a.green - b.green;
    final int db = a.blue - b.blue;
    return math.sqrt(dr * dr + dg * dg + db * db);
  }

  static Color _calculateCentroid(List<Color> colors) {
    if (colors.isEmpty) return Colors.black;

    int totalR = 0;
    int totalG = 0;
    int totalB = 0;

    for (final Color color in colors) {
      totalR += color.red;
      totalG += color.green;
      totalB += color.blue;
    }

    final int count = colors.length;
    return Color.fromARGB(
      255,
      totalR ~/ count,
      totalG ~/ count,
      totalB ~/ count,
    );
  }

  static Color _adjustColorForBackground(HSLColor hsl) {
    // Целевая яркость для фона: 0.3-0.45
    double targetLightness = hsl.lightness;

    if (hsl.lightness > 0.5) {
      targetLightness = 0.3 + (hsl.lightness - 0.5) * 0.3;
    } else if (hsl.lightness < 0.25) {
      targetLightness = 0.25 + hsl.lightness * 0.4;
    }

    // Сохраняем насыщенность, слегка повышая
    final double targetSaturation = (hsl.saturation * 1.15).clamp(0.35, 1.0);

    return hsl
        .withLightness(targetLightness.clamp(0.25, 0.5))
        .withSaturation(targetSaturation)
        .toColor();
  }

  static bool _isDuplicateColor(List<Color> colors, Color newColor) {
    for (final Color existing in colors) {
      final double rDiff = (existing.red - newColor.red).abs() / 255.0;
      final double gDiff = (existing.green - newColor.green).abs() / 255.0;
      final double bDiff = (existing.blue - newColor.blue).abs() / 255.0;

      if (rDiff < 0.15 && gDiff < 0.15 && bDiff < 0.15) {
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

class _Cluster {
  final Color centroid;
  final List<Color> pixels;

  _Cluster(this.centroid, this.pixels);
}
