import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/color_extractor.dart';

bool _containsColorCloseTo(
  List<Color> colors,
  Color expected, {
  int delta = 3,
}) {
  return colors.any((Color color) {
    return ((color.r - expected.r).abs() * 255 <= delta) &&
        ((color.g - expected.g).abs() * 255 <= delta) &&
        ((color.b - expected.b).abs() * 255 <= delta);
  });
}

/// The chroma `shaders/background.frag` measures in `toneArtworkColor`. Below
/// its `smoothstep(0.035, 0.16, chroma)` lower edge a colour is drawn through
/// the neutral branch, so the background renders as flat grey no matter which
/// hue the extractor reported.
double _shaderChroma(Color color) {
  final double maximum = math.max(color.r, math.max(color.g, color.b));
  final double minimum = math.min(color.r, math.min(color.g, color.b));
  return maximum - minimum;
}

const double _shaderNeutralChroma = 0.035;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ColorExtractor', () {
    test('returns the neutral shader palette for an empty image', () {
      expect(
        ColorExtractor.extractDominantColorsForTesting(<Color>[]),
        ColorExtractor.defaultColors(),
      );
    });

    test('preserves dominant artwork colors without saturation boosting', () {
      final List<Color> palette =
          ColorExtractor.extractDominantColorsForTesting(<Color>[
            ...List<Color>.filled(70, const Color(0xFFB21F36)),
            ...List<Color>.filled(30, const Color(0xFF183A8F)),
          ]);

      expect(palette.first, const Color(0xFFB21F36));
      expect(
        _containsColorCloseTo(<Color>[palette[1]], const Color(0xFF183A8F)),
        isTrue,
      );
    });

    test('orders secondary and tertiary colors by covered area', () {
      final List<Color> palette =
          ColorExtractor.extractDominantColorsForTesting(<Color>[
            ...List<Color>.filled(70, const Color(0xFFB21F36)),
            ...List<Color>.filled(25, const Color(0xFF183A8F)),
            ...List<Color>.filled(5, const Color(0xFF35A65C)),
          ]);

      expect(palette[0], const Color(0xFFB21F36));
      expect(palette[1], const Color(0xFF183A8F));
      expect(palette[2], const Color(0xFF35A65C));
    });

    test('keeps distinct shades from one dominant hue family', () {
      final ArtworkPalette palette =
          ColorExtractor.extractPaletteForTesting(<Color>[
            ...List<Color>.filled(36, const Color(0xFF14264D)),
            ...List<Color>.filled(34, const Color(0xFF34558F)),
            ...List<Color>.filled(30, const Color(0xFF89A9D8)),
          ]);

      expect(palette.shares[1], greaterThan(0));
      final List<HSLColor> shades = palette.colors
          .map(HSLColor.fromColor)
          .toList(growable: false);
      final double minimumLightness = shades
          .map((HSLColor color) => color.lightness)
          .reduce((double a, double b) => a < b ? a : b);
      final double maximumLightness = shades
          .map((HSLColor color) => color.lightness)
          .reduce((double a, double b) => a > b ? a : b);
      expect(maximumLightness - minimumLightness, greaterThan(0.12));
    });

    test('keeps a meaningful cover accent visible in the shader', () {
      final ArtworkPalette palette =
          ColorExtractor.extractPaletteForTesting(<Color>[
            ...List<Color>.filled(80, Colors.white),
            ...List<Color>.filled(20, const Color(0xFF9B4FC5)),
          ]);

      expect(palette.secondaryInfluence, greaterThan(0.4));
    });

    test('merges a broad color family before ranking a flat accent', () {
      final List<Color> palette =
          ColorExtractor.extractDominantColorsForTesting(<Color>[
            ...List<Color>.filled(18, const Color(0xFF253A59)),
            ...List<Color>.filled(18, const Color(0xFF293E5E)),
            ...List<Color>.filled(17, const Color(0xFF2D4263)),
            ...List<Color>.filled(17, const Color(0xFF314668)),
            ...List<Color>.filled(30, const Color(0xFFD34432)),
          ]);

      final HSLColor dominant = HSLColor.fromColor(palette.first);
      expect(dominant.hue, inInclusiveRange(205, 225));
      expect(
        _containsColorCloseTo(
          palette.skip(1).toList(),
          const Color(0xFFD34432),
        ),
        isTrue,
      );
    });

    test(
      'combines photographic shadows and highlights before ranking accents',
      () {
        final ArtworkPalette palette =
            ColorExtractor.extractPaletteForTesting(<Color>[
              ...List<Color>.filled(20, const Color(0xFF3A351B)),
              ...List<Color>.filled(20, const Color(0xFF6B6335)),
              ...List<Color>.filled(20, const Color(0xFFA09655)),
              ...List<Color>.filled(25, const Color(0xFF741B3D)),
              ...List<Color>.filled(15, const Color(0xFF0D1017)),
            ]);

        final HSLColor dominant = HSLColor.fromColor(palette.dominant);
        expect(dominant.hue, inInclusiveRange(45, 75));
        expect(palette.shares.first, closeTo(0.60, 0.01));
        expect(
          palette.colors
              .skip(1)
              .map(HSLColor.fromColor)
              .any((HSLColor color) => color.hue >= 320 || color.hue <= 5),
          isTrue,
        );
      },
    );

    test('keeps a genuinely white background and its coloured accent', () {
      final List<Color> palette =
          ColorExtractor.extractDominantColorsForTesting(<Color>[
            ...List<Color>.filled(80, Colors.white),
            ...List<Color>.filled(20, Colors.red),
          ]);

      expect(palette.first, Colors.white);
      expect(_containsColorCloseTo(palette, Colors.red), isTrue);
    });

    test(
      'preserves white and colour through the real image sampling path',
      () async {
        final ui.PictureRecorder recorder = ui.PictureRecorder();
        final Canvas canvas = Canvas(recorder);
        canvas.drawRect(
          const Rect.fromLTWH(0, 0, 80, 100),
          Paint()..color = Colors.white,
        );
        canvas.drawRect(
          const Rect.fromLTWH(80, 0, 20, 100),
          Paint()..color = Colors.red,
        );
        final ui.Image image = await recorder.endRecording().toImage(100, 100);
        addTearDown(image.dispose);

        final List<Color> palette = await ColorExtractor.extractColorsFromImage(
          image,
        );

        expect(palette.first, Colors.white);
        expect(_containsColorCloseTo(palette, Colors.red), isTrue);
      },
    );

    test('keeps black, white and colour when all are meaningful', () {
      final List<Color> palette =
          ColorExtractor.extractDominantColorsForTesting(<Color>[
            ...List<Color>.filled(60, Colors.black),
            ...List<Color>.filled(25, const Color(0xFFD92525)),
            ...List<Color>.filled(15, Colors.white),
          ]);

      expect(palette.first, Colors.black);
      expect(_containsColorCloseTo(palette, const Color(0xFFD92525)), isTrue);
      expect(_containsColorCloseTo(palette, Colors.white), isTrue);
    });

    test('tiny cover marks do not replace the real background', () {
      final List<Color> palette =
          ColorExtractor.extractDominantColorsForTesting(<Color>[
            ...List<Color>.filled(98, const Color(0xFF242424)),
            ...List<Color>.filled(2, Colors.white),
          ]);

      expect(palette.first, const Color(0xFF242424));
      expect(_containsColorCloseTo(palette, Colors.white), isFalse);
    });

    test('keeps a photographic cover chromatic instead of collapsing to grey', () {
      // Regression for covers whose regions sit on opposite sides of the
      // neutral axis: a dark pink drape, black shadow and a skin midtone. Every
      // pair is within a small Oklab radius, so distance-only family merging
      // chained them together, the averaged centroid cancelled its own a/b and
      // the shader drew a flat grey field.
      final ArtworkPalette palette =
          ColorExtractor.extractPaletteForTesting(<Color>[
            ...List<Color>.filled(34, const Color(0xFF7A2B45)),
            ...List<Color>.filled(30, const Color(0xFF141014)),
            ...List<Color>.filled(22, const Color(0xFF6E4A3C)),
            ...List<Color>.filled(14, const Color(0xFF2A3348)),
          ]);

      expect(
        _shaderChroma(palette.dominant),
        greaterThan(_shaderNeutralChroma),
        reason: 'the shader would route a lower chroma into its neutral branch',
      );
      expect(palette.secondaryInfluence, greaterThan(0));
    });

    test('does not build the background on a near-neutral photo backdrop', () {
      // A bright neutral backdrop can cover more area than the subject while
      // carrying no colour. Basing the field on it discards the only colour the
      // cover has, so a comparably large chromatic region takes the base.
      final ArtworkPalette palette =
          ColorExtractor.extractPaletteForTesting(<Color>[
            ...List<Color>.filled(45, const Color(0xFFE8E7E9)),
            ...List<Color>.filled(40, const Color(0xFFC2416B)),
            ...List<Color>.filled(15, const Color(0xFF1B1B1D)),
          ]);

      expect(
        _shaderChroma(palette.dominant),
        greaterThan(_shaderNeutralChroma),
      );
      expect(
        HSLColor.fromColor(palette.dominant).hue,
        inInclusiveRange(320, 360),
      );
    });

    test('fills every shader slot with a distinct colour when one exists', () {
      // Slot padding repeats the dominant when a cover collapses into a single
      // family, which zeroes both influences and leaves the field single-toned.
      final ArtworkPalette palette =
          ColorExtractor.extractPaletteForTesting(<Color>[
            ...List<Color>.filled(40, const Color(0xFF8C2F4A)),
            ...List<Color>.filled(32, const Color(0xFF25566B)),
            ...List<Color>.filled(28, const Color(0xFF8F7A2C)),
          ]);

      expect(palette.secondaryInfluence, greaterThan(0));
      expect(palette.tertiaryInfluence, greaterThan(0));
      final Set<int> hues = palette.colors
          .map((Color color) => (HSLColor.fromColor(color).hue / 30).floor())
          .toSet();
      expect(hues.length, 3);
    });

    test('neutral grey remains neutral and is not artificially coloured', () {
      final List<Color> palette =
          ColorExtractor.extractDominantColorsForTesting(
            List<Color>.filled(100, const Color(0xFF8A8A8A)),
          );

      for (final Color color in palette) {
        expect((color.r - color.g).abs(), lessThan(0.01));
        expect((color.g - color.b).abs(), lessThan(0.01));
      }
    });
  });
}
