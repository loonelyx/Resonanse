import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

@immutable
class ArtworkPalette {
  const ArtworkPalette({required this.colors, required this.shares})
    : assert(colors.length == 3),
      assert(shares.length == 3);

  final List<Color> colors;
  final List<double> shares;

  Color get dominant => colors[0];

  double get secondaryInfluence => _relativeInfluence(1);
  double get tertiaryInfluence => _relativeInfluence(2);

  double _relativeInfluence(int index) {
    final double dominantShare = shares[0];
    if (dominantShare <= 0 || shares[index] <= 0) return 0;
    final double ratio = (shares[index] / dominantShare).clamp(0.0, 1.0);
    // Pixel coverage is deliberately not mapped linearly to screen coverage.
    // A 10-20% artwork accent is visually meaningful and must remain visible
    // in the fluid field, while a truly tiny mark still receives little room.
    return math.pow(ratio, 0.55).toDouble();
  }
}

class ColorExtractor {
  static const int _shaderColorSlots = 3;
  static const double _minimumClusterShare = 0.025;

  static ArtworkPalette defaultPalette() =>
      ArtworkPalette(colors: defaultColors(), shares: const <double>[1, 0, 0]);

  static Future<ArtworkPalette> extractPaletteFromImage(
    ui.Image image, {
    int dominantCount = _shaderColorSlots,
  }) async {
    try {
      final _PaletteRequest? request = await _readImageBytes(image);
      if (request == null) return defaultPalette();
      return await _extractPaletteAsync(request, dominantCount) ??
          defaultPalette();
    } catch (error) {
      debugPrint('[ColorExtractor] Error: $error');
      return defaultPalette();
    }
  }

  static Future<List<Color>> extractColorsFromImage(
    ui.Image image, {
    int dominantCount = _shaderColorSlots,
  }) async => (await extractPaletteFromImage(
    image,
    dominantCount: dominantCount,
  )).colors;

  static Future<List<Color>> extractColorsFromImageProvider(
    ImageProvider imageProvider, {
    int dominantCount = _shaderColorSlots,
  }) async {
    return await tryExtractColorsFromImageProvider(
          imageProvider,
          dominantCount: dominantCount,
        ) ??
        defaultColors();
  }

  /// Extracts a palette without hiding an image/decoding failure behind the
  /// neutral fallback. The player uses this to keep the top bar neutral when
  /// an artwork palette is not real data.
  static Future<List<Color>?> tryExtractColorsFromImageProvider(
    ImageProvider imageProvider, {
    int dominantCount = _shaderColorSlots,
  }) async => (await tryExtractPaletteFromImageProvider(
    imageProvider,
    dominantCount: dominantCount,
  ))?.colors;

  /// [cacheKey] enables memoization of the result. Pass a value that identifies
  /// the *bytes* — an artwork file path is fine, since covers are written to
  /// content-addressed paths. Without it every return to a previously played
  /// track re-runs the whole clustering pipeline.
  static Future<ArtworkPalette?> tryExtractPaletteFromImageProvider(
    ImageProvider imageProvider, {
    int dominantCount = _shaderColorSlots,
    String? cacheKey,
  }) async {
    final String? memoKey = cacheKey == null
        ? null
        : '$cacheKey#$dominantCount';
    if (memoKey != null) {
      final ArtworkPalette? cached = _lookupPalette(memoKey);
      if (cached != null) return cached;
    }
    try {
      final ui.Image image = await _loadImage(imageProvider);
      final _PaletteRequest? request;
      try {
        request = await _readImageBytes(image);
      } finally {
        // The listener owns this handle; the bytes have been copied out, so
        // release the GPU/host image now instead of when the GC gets to it.
        image.dispose();
      }
      if (request == null) return null;
      final ArtworkPalette? palette = await _extractPaletteAsync(
        request,
        dominantCount,
        nullWhenEmpty: true,
      );
      if (palette != null && memoKey != null) _storePalette(memoKey, palette);
      return palette;
    } catch (error) {
      debugPrint('[ColorExtractor] Error: $error');
      return null;
    }
  }

  // Small LRU of computed palettes. Only successful extractions are cached: a
  // failure is usually a missing file that may come back later.
  static const int _paletteCacheCapacity = 32;
  static final Map<String, ArtworkPalette> _paletteCache =
      <String, ArtworkPalette>{};

  static ArtworkPalette? _lookupPalette(String key) {
    final ArtworkPalette? cached = _paletteCache.remove(key);
    if (cached == null) return null;
    // Re-inserting moves the key to the back of the insertion order, which is
    // what makes eviction from the front an LRU rather than a FIFO.
    _paletteCache[key] = cached;
    return cached;
  }

  static void _storePalette(String key, ArtworkPalette palette) {
    _paletteCache.remove(key);
    _paletteCache[key] = palette;
    while (_paletteCache.length > _paletteCacheCapacity) {
      _paletteCache.remove(_paletteCache.keys.first);
    }
  }

  @visibleForTesting
  static void clearPaletteCache() => _paletteCache.clear();

  @visibleForTesting
  static int get paletteCacheSize => _paletteCache.length;

  static Future<ui.Image> _loadImage(ImageProvider provider) async {
    final ImageStream stream = provider.resolve(const ImageConfiguration());
    final Completer<ui.Image> completer = Completer<ui.Image>();
    late ImageStreamListener listener;
    Timer? timeout;

    listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) {
        timeout?.cancel();
        // Each ImageInfo handed to a listener is the listener's to dispose.
        // The first frame's image is passed on (and disposed by the caller
        // once its bytes are read); any further frame is released here.
        if (completer.isCompleted) {
          info.dispose();
        } else {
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
    timeout = Timer(const Duration(seconds: 5), () {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.completeError(TimeoutException('Image load timed out'));
      }
    });
    return completer.future;
  }

  static Future<List<Color>> _samplePixels(ui.Image image) async {
    final _PaletteRequest? request = await _readImageBytes(image);
    if (request == null) return <Color>[];
    return _decodePixels(request);
  }

  @visibleForTesting
  static Future<List<Color>> samplePixelsForTesting(ui.Image image) =>
      _samplePixels(image);

  /// Reads the raw RGBA bytes off the image. `toByteData` is the only part that
  /// must stay on this isolate (it touches the engine's image handle); the
  /// histogram and k-means run on the bytes alone and are therefore portable.
  static Future<_PaletteRequest?> _readImageBytes(ui.Image image) async {
    final ByteData? data = await image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    if (data == null) return null;
    final int width = image.width;
    final int height = image.height;
    final int step = math
        .sqrt((width * height) / _maxSampledPixels)
        .ceil()
        .clamp(1, 32);
    return _PaletteRequest(
      // A view over the engine's buffer cannot cross an isolate boundary, so the
      // bytes are copied once here. At the artwork's decode cap (160x160) that
      // is ~100 KB.
      bytes: Uint8List.fromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      ),
      width: width,
      height: height,
      step: step,
    );
  }

  static const int _maxSampledPixels = 6400;

  static List<Color> _decodePixels(_PaletteRequest request) {
    final Uint8List bytes = request.bytes;
    final int width = request.width;
    final int height = request.height;
    final int step = request.step;
    final List<Color> pixels = <Color>[];
    for (int y = 0; y < height; y += step) {
      for (int x = 0; x < width; x += step) {
        final int offset = (y * width + x) * 4;
        if (offset + 3 >= bytes.length) continue;
        if (bytes[offset + 3] < 128) continue;
        pixels.add(
          Color.fromARGB(
            255,
            bytes[offset],
            bytes[offset + 1],
            bytes[offset + 2],
          ),
        );
      }
    }
    return pixels;
  }

  /// Runs histogram + k-means + family merging on a background isolate.
  ///
  /// The whole pipeline used to be synchronous on the UI isolate: up to 6400
  /// pixels binned, clustered over 12 k-means iterations, then a `while (true)`
  /// pairwise merge over the clusters. That is the visible jank when a track
  /// changes. `compute` moves all of it off the UI isolate; only the RGBA byte
  /// copy stays behind.
  static Future<ArtworkPalette?> _extractPaletteAsync(
    _PaletteRequest request,
    int dominantCount, {
    bool nullWhenEmpty = false,
  }) async {
    final _PaletteResult result = await compute(
      _computePalette,
      _PaletteJob(request: request, dominantCount: dominantCount),
      debugLabel: 'ColorExtractor.palette',
    );
    if (result.empty && nullWhenEmpty) return null;
    return result.palette;
  }

  @visibleForTesting
  static List<Color> extractDominantColorsForTesting(
    List<Color> opaquePixels, {
    int dominantCount = _shaderColorSlots,
  }) => _extractPalette(opaquePixels, dominantCount).colors;

  @visibleForTesting
  static ArtworkPalette extractPaletteForTesting(
    List<Color> opaquePixels, {
    int dominantCount = _shaderColorSlots,
  }) => _extractPalette(opaquePixels, dominantCount);

  static ArtworkPalette _extractPalette(List<Color> pixels, int dominantCount) {
    final List<_WeightedColor> histogram = _buildHistogram(pixels);
    if (histogram.isEmpty) return defaultPalette();

    final int requestedColors = dominantCount.clamp(1, _shaderColorSlots);
    final int clusterCount = math.min(
      histogram.length,
      math.max(requestedColors * 4, 8),
    );
    final List<_PaletteCluster> rawClusters = _clusterColors(
      histogram,
      clusterCount,
    );
    if (rawClusters.isEmpty) return defaultPalette();
    final List<_PaletteCluster> families = _mergeColorFamilies(rawClusters);
    if (families.isEmpty) return defaultPalette();

    final int totalWeight = rawClusters.fold<int>(
      0,
      (int sum, _PaletteCluster cluster) => sum + cluster.weight,
    );
    final List<_PaletteCluster> meaningfulFamilies =
        families
            .where(
              (_PaletteCluster cluster) =>
                  cluster.weight / totalWeight >= _minimumClusterShare,
            )
            .toList()
          ..sort(
            (_PaletteCluster a, _PaletteCluster b) =>
                b.weight.compareTo(a.weight),
          );
    final List<_PaletteCluster> candidates = meaningfulFamilies.isEmpty
        ? <_PaletteCluster>[families.first]
        : meaningfulFamilies;

    // Families determine the true dominant region, but must not replace the
    // actual display palette. Keeping the raw clusters as secondary candidates
    // preserves light/dark shades on monochromatic covers and coloured details
    // on photographic artwork.
    final _PaletteCluster base = _selectBackgroundBase(candidates);
    final List<_PaletteCluster> orderedCandidates = <_PaletteCluster>[
      base,
      ...candidates.where(
        (_PaletteCluster cluster) => !identical(cluster, base),
      ),
    ];
    final List<_PaletteCluster> selected = _selectDisplayClusters(
      dominant: base,
      families: orderedCandidates,
      rawClusters: rawClusters,
      requestedColors: requestedColors,
      totalWeight: totalWeight,
    );

    final List<Color> result = selected
        .map((_PaletteCluster cluster) => cluster.lab.toColor())
        .toList();
    final List<double> shares = selected
        .map((_PaletteCluster cluster) => cluster.weight / totalWeight)
        .toList();
    while (result.length < _shaderColorSlots) {
      result.add(result[result.length % selected.length]);
      shares.add(0);
    }
    return ArtworkPalette(
      colors: result.take(_shaderColorSlots).toList(growable: false),
      shares: shares.take(_shaderColorSlots).toList(growable: false),
    );
  }

  static const double _displayDuplicateDistance = 0.035;
  static const double _baseChromaticCoverageRatio = 0.5;

  /// A near-neutral region often covers more of a photograph than its subject
  /// while carrying no colour at all. The shader routes low-chroma input into
  /// its neutral branch, so making such a cluster the background base throws
  /// away the only colour the cover has and renders a flat grey field. When a
  /// chromatic cluster covers a comparable area it describes the artwork far
  /// better and becomes the base. A neutral that genuinely dominates still
  /// wins: a white or black cover has to stay white or black.
  static _PaletteCluster _selectBackgroundBase(
    List<_PaletteCluster> candidates,
  ) {
    final _PaletteCluster largest = candidates.first;
    if (largest.lab.chroma >= _neutralChromaThreshold) return largest;

    // Candidates are ordered by coverage, so the first chromatic entry is also
    // the largest chromatic one.
    for (final _PaletteCluster candidate in candidates.skip(1)) {
      if (candidate.lab.chroma < _neutralChromaThreshold) continue;
      if (candidate.weight >= largest.weight * _baseChromaticCoverageRatio) {
        return candidate;
      }
      break;
    }
    return largest;
  }

  static List<_PaletteCluster> _selectDisplayClusters({
    required _PaletteCluster dominant,
    required List<_PaletteCluster> families,
    required List<_PaletteCluster> rawClusters,
    required int requestedColors,
    required int totalWeight,
  }) {
    final List<_PaletteCluster> selected = <_PaletteCluster>[dominant];
    if (requestedColors <= 1) return selected;

    // Prefer genuinely different colour families first. Only a cover that has
    // fewer meaningful families (for example, an all-blue portrait) needs raw
    // light/dark clusters to fill the remaining shader slots.
    for (final _PaletteCluster family in families.skip(1)) {
      if (selected.length >= requestedColors) return selected;
      if (selected.every(
        (_PaletteCluster item) =>
            item.lab.distanceTo(family.lab) >= _displayDuplicateDistance,
      )) {
        selected.add(family);
      }
    }
    if (selected.length >= requestedColors) return selected;

    final List<_PaletteCluster> pool = <_PaletteCluster>[];
    void addCandidate(_PaletteCluster candidate) {
      if (candidate.weight / totalWeight < _minimumClusterShare ||
          selected.any(
            (_PaletteCluster item) =>
                item.lab.distanceTo(candidate.lab) < _displayDuplicateDistance,
          ) ||
          pool.any(
            (_PaletteCluster item) =>
                item.lab.distanceTo(candidate.lab) < _displayDuplicateDistance,
          )) {
        return;
      }
      pool.add(candidate);
    }

    for (final _PaletteCluster cluster in rawClusters) {
      addCandidate(cluster);
    }

    while (selected.length < requestedColors && pool.isNotEmpty) {
      var bestIndex = 0;
      var bestScore = -1.0;
      for (int index = 0; index < pool.length; index++) {
        final _PaletteCluster candidate = pool[index];
        final double minimumDistance = selected
            .map((_PaletteCluster item) => item.lab.distanceTo(candidate.lab))
            .reduce(math.min);
        final double diversity = (minimumDistance / 0.32).clamp(0.0, 1.0);
        final double coverage = candidate.weight / totalWeight;
        final double score =
            coverage * (0.85 + diversity * 0.35) + diversity * 0.11;
        if (score > bestScore) {
          bestScore = score;
          bestIndex = index;
        }
      }

      final _PaletteCluster chosen = pool.removeAt(bestIndex);
      selected.add(chosen);
      pool.removeWhere(
        (_PaletteCluster item) =>
            item.lab.distanceTo(chosen.lab) < _displayDuplicateDistance,
      );
    }
    return selected;
  }

  static const double _nearClusterDistance = 0.05;
  static const double _neutralChromaThreshold = 0.035;
  static const double _chromaRetentionRatio = 0.72;
  static const double _familyHueDistance = 24;
  static const double _familyLightnessDistance = 0.38;
  static const double _familyChromaDistance = 0.12;

  /// Photographic covers contain the same surface at several lightness levels.
  /// Merge those clusters by hue family before ranking by coverage, otherwise
  /// a flat accent can outrank a larger textured area split across shadows and
  /// highlights.
  static List<_PaletteCluster> _mergeColorFamilies(
    List<_PaletteCluster> clusters,
  ) {
    final List<_PaletteCluster> merged = List<_PaletteCluster>.of(clusters);
    while (true) {
      int firstIndex = -1;
      int secondIndex = -1;
      double bestDistance = double.infinity;
      for (int first = 0; first < merged.length; first++) {
        for (int second = first + 1; second < merged.length; second++) {
          if (!_belongToSameFamily(merged[first].lab, merged[second].lab)) {
            continue;
          }
          if (_cancelsChroma(merged[first], merged[second])) continue;
          final double distance = merged[first].lab.distanceTo(
            merged[second].lab,
          );
          if (distance < bestDistance) {
            bestDistance = distance;
            firstIndex = first;
            secondIndex = second;
          }
        }
      }
      if (firstIndex < 0) break;
      merged[firstIndex] = _mergeClusters(
        merged[firstIndex],
        merged[secondIndex],
      );
      merged.removeAt(secondIndex);
    }
    merged.sort(
      (_PaletteCluster a, _PaletteCluster b) => b.weight.compareTo(a.weight),
    );
    return merged;
  }

  /// Averaging in Oklab is a straight line through the colour solid, so two
  /// saturated clusters can land on a far less saturated midpoint. Merging
  /// them would report a washed-out colour that is in the artwork nowhere, and
  /// repeated merges chain that drift into grey.
  static bool _cancelsChroma(_PaletteCluster first, _PaletteCluster second) {
    final _PaletteCluster candidate = _mergeClusters(first, second);
    final double weaker = math.min(first.lab.chroma, second.lab.chroma);
    return candidate.lab.chroma < weaker * _chromaRetentionRatio;
  }

  static bool _belongToSameFamily(_Oklab first, _Oklab second) {
    final bool firstNeutral = first.chroma < _neutralChromaThreshold;
    final bool secondNeutral = second.chroma < _neutralChromaThreshold;
    if (firstNeutral || secondNeutral) {
      return firstNeutral &&
          secondNeutral &&
          (first.lightness - second.lightness).abs() <= 0.16;
    }

    // Two chromatic clusters must share a hue before anything else is checked.
    // Euclidean proximity alone is not a family: near the neutral axis a small
    // radius spans the whole hue wheel, so a photograph merges neighbour to
    // neighbour until the averaged centroid cancels its own chroma and the
    // artwork collapses into flat grey.
    if (first.hueDistanceTo(second) > _familyHueDistance) return false;

    if (first.distanceTo(second) <= _nearClusterDistance) return true;

    return (first.lightness - second.lightness).abs() <=
            _familyLightnessDistance &&
        (first.chroma - second.chroma).abs() <= _familyChromaDistance;
  }

  static _PaletteCluster _mergeClusters(
    _PaletteCluster first,
    _PaletteCluster second,
  ) {
    final int weight = first.weight + second.weight;
    final double ratio = second.weight / weight;
    return _PaletteCluster(
      _Oklab(
        first.lab.lightness +
            (second.lab.lightness - first.lab.lightness) * ratio,
        first.lab.a + (second.lab.a - first.lab.a) * ratio,
        first.lab.b + (second.lab.b - first.lab.b) * ratio,
      ),
      weight,
    );
  }

  static List<_WeightedColor> _buildHistogram(List<Color> pixels) {
    final Map<int, _HistogramBin> bins = <int, _HistogramBin>{};
    for (final Color color in pixels) {
      if (color.a < 0.5) continue;
      final int red = (color.r * 255).round();
      final int green = (color.g * 255).round();
      final int blue = (color.b * 255).round();
      final int key = ((red >> 3) << 10) | ((green >> 3) << 5) | (blue >> 3);
      bins.putIfAbsent(key, _HistogramBin.new).add(red, green, blue);
    }

    final List<_WeightedColor> colors =
        bins.values.map((_HistogramBin bin) => bin.toWeightedColor()).toList()
          ..sort(
            (_WeightedColor a, _WeightedColor b) =>
                b.weight.compareTo(a.weight),
          );
    return colors;
  }

  static List<_PaletteCluster> _clusterColors(
    List<_WeightedColor> colors,
    int clusterCount,
  ) {
    final List<_Oklab> centroids = <_Oklab>[colors.first.lab];
    while (centroids.length < clusterCount) {
      _WeightedColor? best;
      double bestScore = -1;
      for (final _WeightedColor color in colors) {
        final double nearestSquared = centroids
            .map((_Oklab centroid) => color.lab.distanceSquaredTo(centroid))
            .reduce(math.min);
        final double score = nearestSquared * math.sqrt(color.weight);
        if (score > bestScore) {
          bestScore = score;
          best = color;
        }
      }
      if (best == null || bestScore < 0.000001) break;
      centroids.add(best.lab);
    }

    for (int iteration = 0; iteration < 12; iteration++) {
      final List<_LabAccumulator> accumulators = List<_LabAccumulator>.generate(
        centroids.length,
        (_) => _LabAccumulator(),
      );
      for (final _WeightedColor color in colors) {
        final int nearest = _nearestCentroid(color.lab, centroids);
        accumulators[nearest].add(color.lab, color.weight);
      }

      var changed = false;
      for (int index = 0; index < centroids.length; index++) {
        if (accumulators[index].weight == 0) continue;
        final _Oklab updated = accumulators[index].average;
        if (updated.distanceSquaredTo(centroids[index]) > 0.000001) {
          centroids[index] = updated;
          changed = true;
        }
      }
      if (!changed) break;
    }

    final List<_LabAccumulator> finalAccumulators =
        List<_LabAccumulator>.generate(
          centroids.length,
          (_) => _LabAccumulator(),
        );
    for (final _WeightedColor color in colors) {
      final int nearest = _nearestCentroid(color.lab, centroids);
      finalAccumulators[nearest].add(color.lab, color.weight);
    }

    final List<_PaletteCluster> result =
        <_PaletteCluster>[
          for (final _LabAccumulator accumulator in finalAccumulators)
            if (accumulator.weight > 0)
              _PaletteCluster(accumulator.average, accumulator.weight),
        ]..sort(
          (_PaletteCluster a, _PaletteCluster b) =>
              b.weight.compareTo(a.weight),
        );
    return result;
  }

  static int _nearestCentroid(_Oklab color, List<_Oklab> centroids) {
    var nearest = 0;
    var nearestDistance = double.infinity;
    for (int index = 0; index < centroids.length; index++) {
      final double distance = color.distanceSquaredTo(centroids[index]);
      if (distance < nearestDistance) {
        nearestDistance = distance;
        nearest = index;
      }
    }
    return nearest;
  }

  static List<Color> defaultColors() => const <Color>[
    Color(0xFF141414),
    Color(0xFF0A0A0A),
    Color(0xFF1A1A1A),
  ];
}

/// Raw pixel payload handed to the palette isolate.
@immutable
class _PaletteRequest {
  const _PaletteRequest({
    required this.bytes,
    required this.width,
    required this.height,
    required this.step,
  });

  final Uint8List bytes;
  final int width;
  final int height;
  final int step;
}

@immutable
class _PaletteJob {
  const _PaletteJob({required this.request, required this.dominantCount});

  final _PaletteRequest request;
  final int dominantCount;
}

/// `empty` distinguishes "the image had no opaque pixels" from "the palette is
/// the neutral fallback", which the player needs in order to keep its top bar
/// neutral rather than pretending it read a real cover.
@immutable
class _PaletteResult {
  const _PaletteResult({required this.palette, required this.empty});

  final ArtworkPalette palette;
  final bool empty;
}

/// Isolate entry point. Must stay a top-level function.
_PaletteResult _computePalette(_PaletteJob job) {
  final List<Color> pixels = ColorExtractor._decodePixels(job.request);
  if (pixels.isEmpty) {
    return _PaletteResult(
      palette: ColorExtractor.defaultPalette(),
      empty: true,
    );
  }
  return _PaletteResult(
    palette: ColorExtractor._extractPalette(pixels, job.dominantCount),
    empty: false,
  );
}

class _HistogramBin {
  int weight = 0;
  int red = 0;
  int green = 0;
  int blue = 0;

  void add(int r, int g, int b) {
    weight += 1;
    red += r;
    green += g;
    blue += b;
  }

  _WeightedColor toWeightedColor() {
    final Color color = Color.fromARGB(
      255,
      (red / weight).round(),
      (green / weight).round(),
      (blue / weight).round(),
    );
    return _WeightedColor(_Oklab.fromColor(color), weight);
  }
}

class _WeightedColor {
  const _WeightedColor(this.lab, this.weight);

  final _Oklab lab;
  final int weight;
}

class _PaletteCluster {
  const _PaletteCluster(this.lab, this.weight);

  final _Oklab lab;
  final int weight;
}

class _LabAccumulator {
  double lightness = 0;
  double a = 0;
  double b = 0;
  int weight = 0;

  void add(_Oklab color, int colorWeight) {
    lightness += color.lightness * colorWeight;
    a += color.a * colorWeight;
    b += color.b * colorWeight;
    weight += colorWeight;
  }

  _Oklab get average => _Oklab(lightness / weight, a / weight, b / weight);
}

class _Oklab {
  const _Oklab(this.lightness, this.a, this.b);

  final double lightness;
  final double a;
  final double b;

  double get chroma => math.sqrt(a * a + b * b);

  double get hueDegrees {
    final double degrees = math.atan2(b, a) * 180 / math.pi;
    return degrees < 0 ? degrees + 360 : degrees;
  }

  double hueDistanceTo(_Oklab other) {
    final double difference = (hueDegrees - other.hueDegrees).abs();
    return math.min(difference, 360 - difference);
  }

  factory _Oklab.fromColor(Color color) {
    final double red = _srgbToLinear(color.r);
    final double green = _srgbToLinear(color.g);
    final double blue = _srgbToLinear(color.b);
    final double l =
        0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue;
    final double m =
        0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue;
    final double s =
        0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue;
    final double lRoot = math.pow(l, 1 / 3).toDouble();
    final double mRoot = math.pow(m, 1 / 3).toDouble();
    final double sRoot = math.pow(s, 1 / 3).toDouble();
    return _Oklab(
      0.2104542553 * lRoot + 0.7936177850 * mRoot - 0.0040720468 * sRoot,
      1.9779984951 * lRoot - 2.4285922050 * mRoot + 0.4505937099 * sRoot,
      0.0259040371 * lRoot + 0.7827717662 * mRoot - 0.8086757660 * sRoot,
    );
  }

  double distanceSquaredTo(_Oklab other) {
    final double dl = lightness - other.lightness;
    final double da = a - other.a;
    final double db = b - other.b;
    return dl * dl + da * da + db * db;
  }

  double distanceTo(_Oklab other) => math.sqrt(distanceSquaredTo(other));

  Color toColor() {
    final double lRoot = lightness + 0.3963377774 * a + 0.2158037573 * b;
    final double mRoot = lightness - 0.1055613458 * a - 0.0638541728 * b;
    final double sRoot = lightness - 0.0894841775 * a - 1.2914855480 * b;
    final double l = lRoot * lRoot * lRoot;
    final double m = mRoot * mRoot * mRoot;
    final double s = sRoot * sRoot * sRoot;
    final double red = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s;
    final double green =
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s;
    final double blue = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s;
    return Color.fromARGB(
      255,
      (_linearToSrgb(red).clamp(0.0, 1.0) * 255).round(),
      (_linearToSrgb(green).clamp(0.0, 1.0) * 255).round(),
      (_linearToSrgb(blue).clamp(0.0, 1.0) * 255).round(),
    );
  }

  static double _srgbToLinear(double channel) => channel <= 0.04045
      ? channel / 12.92
      : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();

  static double _linearToSrgb(double channel) => channel <= 0.0031308
      ? 12.92 * channel
      : 1.055 * math.pow(channel, 1 / 2.4).toDouble() - 0.055;
}
