import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/shared/widgets/shader_palette_math.dart';

void main() {
  group('toneArtworkColor (Dart port of background.frag)', () {
    test('a neutral white cover becomes the visible light neutral field', () {
      final Rgb toned = toneArtworkColor(const Rgb(1, 1, 1), 1.0);
      // chroma = 0 → pure neutral branch: mix(0.018, 0.24, pow(1, 0.78)).
      expect(toned.r, closeTo(0.24, 1e-9));
      expect(toned.g, closeTo(0.24, 1e-9));
      expect(toned.b, closeTo(0.24, 1e-9));
    });

    test('black stays the darkest neutral level scaled by the role', () {
      final Rgb toned = toneArtworkColor(const Rgb(0, 0, 0), 0.92);
      expect(toned.r, closeTo(0.018 * 0.92, 1e-9));
      expect(toned.g, closeTo(0.018 * 0.92, 1e-9));
      expect(toned.b, closeTo(0.018 * 0.92, 1e-9));
    });

    test('a saturated cover keeps its hue and gets the fitted value', () {
      final Rgb toned = toneArtworkColor(const Rgb(1, 0, 0), 1.0);
      // chroma = 1 → fully chromatic: hue (1,0,0) · (0.09 + 0.39·luma^0.55).
      expect(toned.r, closeTo(0.2564, 1e-3));
      expect(toned.g, 0);
      expect(toned.b, 0);
    });

    test('bright saturated colours are capped at 0.68 per channel', () {
      final Rgb toned = toneArtworkColor(const Rgb(1, 1, 0), 1.02);
      expect(toned.r, lessThanOrEqualTo(0.68));
      expect(toned.g, lessThanOrEqualTo(0.68));
      expect(toned.b, 0);
    });

    test('low-chroma colours blend between the neutral and chromatic paths', () {
      const Rgb source = Rgb(0.5, 0.5, 0.6);
      final Rgb toned = toneArtworkColor(source, 1.0);
      final Rgb neutral = toneArtworkColor(const Rgb(0.52, 0.52, 0.52), 1.0);
      // The blue channel must sit strictly between "all neutral" and "all
      // chromatic", i.e. the smoothstep(0.035, 0.16, chroma) weight is partial.
      expect(toned.b, greaterThan(neutral.b - 1e-6));
      expect(toned.b, greaterThan(toned.r));
    });
  });

  group('ShaderUniforms', () {
    test('a neutral palette produces zero activation and the mono glow', () {
      final ShaderUniforms uniforms = ShaderUniforms.fromPalette(
        color1: const Color(0xFF141414),
        color2: const Color(0xFF0A0A0A),
        color3: const Color(0xFF1A1A1A),
        colorMix: 0,
        secondaryInfluence: 0,
      );
      expect(uniforms.colorActivation, 0);
      // mix(vec3(0.05), colorBase * 0.72, 0) = 0.05
      expect(uniforms.glowColor.r, closeTo(0.05, 1e-12));
      expect(uniforms.glowColor.g, closeTo(0.05, 1e-12));
      expect(uniforms.glowColor.b, closeTo(0.05, 1e-12));
      expect(uniforms.waveHighlight, const Rgb(0, 0, 0));
    });

    test('a full palette activates the artwork glow and wave highlight', () {
      final ShaderUniforms uniforms = ShaderUniforms.fromPalette(
        color1: const Color(0xFF2040A0),
        color2: const Color(0xFF802020),
        color3: const Color(0xFF4060C0),
        colorMix: 1,
        secondaryInfluence: 0.5,
      );
      expect(uniforms.colorActivation, 1);
      final Rgb base = toneArtworkColor(
        const Rgb(0x20 / 255, 0x40 / 255, 0xA0 / 255),
        0.92,
      );
      expect(uniforms.colorBase, base);
      expect(uniforms.glowColor.r, closeTo(base.r * 0.72, 1e-12));
      expect(uniforms.glowColor.b, closeTo(base.b * 0.72, 1e-12));
      final Rgb mid = toneArtworkColor(
        const Rgb(0x80 / 255, 0x20 / 255, 0x20 / 255),
        1.0,
      );
      expect(uniforms.waveHighlight.r, closeTo(mid.r * 0.52 * 0.5, 1e-12));
    });

    test('colour activation is the GLSL smoothstep of the mix', () {
      final ShaderUniforms half = ShaderUniforms.fromPalette(
        color1: Colors.white,
        color2: Colors.white,
        color3: Colors.white,
        colorMix: 0.5,
        secondaryInfluence: 1,
      );
      expect(half.colorActivation, closeTo(0.5, 1e-12));
      final ShaderUniforms quarter = ShaderUniforms.fromPalette(
        color1: Colors.white,
        color2: Colors.white,
        color3: Colors.white,
        colorMix: 0.25,
        secondaryInfluence: 1,
      );
      // 0.25² · (3 − 0.5) = 0.15625
      expect(quarter.colorActivation, closeTo(0.15625, 1e-12));
    });

    test('pulse follows sin(t · 2.2) · 0.4 + 0.4 with t = uTime · 0.15', () {
      expect(ShaderUniforms.pulseFor(0), closeTo(0.4, 1e-12));
      // uTime such that t·2.2 = π/2 → sin = 1 → 0.8.
      final double quarterPeriod = (3.141592653589793 / 2) / 2.2 / 0.15;
      expect(ShaderUniforms.pulseFor(quarterPeriod), closeTo(0.8, 1e-9));
    });
  });

  group('ShaderAnimationClock', () {
    test('accumulates nominal ticks', () {
      final ShaderAnimationClock clock = ShaderAnimationClock();
      clock.advance(const Duration(milliseconds: 33));
      clock.advance(const Duration(milliseconds: 33));
      expect(clock.elapsed, const Duration(milliseconds: 66));
      expect(clock.seconds, closeTo(0.066, 1e-12));
    });

    test('restarts from zero when the background returns to neutral', () {
      final ShaderAnimationClock clock = ShaderAnimationClock();
      clock.advance(const Duration(seconds: 90));
      clock.markNeutral();
      expect(clock.elapsed, Duration.zero);
      clock.advance(const Duration(milliseconds: 16));
      expect(clock.elapsed, const Duration(milliseconds: 16));
    });

    test('wraps after the cap so uTime never grows without bound', () {
      final ShaderAnimationClock clock = ShaderAnimationClock(
        wrapAfter: const Duration(seconds: 10),
      );
      for (int i = 0; i < 4; i++) {
        clock.advance(const Duration(seconds: 3));
      }
      // 12 s of animation → 2 s after one wrap.
      expect(clock.elapsed, const Duration(seconds: 2));
      expect(ShaderAnimationClock.defaultWrapAfter, const Duration(hours: 6));
    });
  });
}
