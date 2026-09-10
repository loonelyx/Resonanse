import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

/// Linear RGB triple in 0..1, the shader's `vec3`.
@immutable
class Rgb {
  const Rgb(this.r, this.g, this.b);

  final double r;
  final double g;
  final double b;

  Rgb scale(double factor) => Rgb(r * factor, g * factor, b * factor);

  @override
  bool operator ==(Object other) =>
      other is Rgb && other.r == r && other.g == g && other.b == b;

  @override
  int get hashCode => Object.hash(r, g, b);

  @override
  String toString() => 'Rgb($r, $g, $b)';
}

double _mix(double a, double b, double t) => a + (b - a) * t;

Rgb _mixRgb(Rgb a, Rgb b, double t) =>
    Rgb(_mix(a.r, b.r, t), _mix(a.g, b.g, t), _mix(a.b, b.b, t));

/// GLSL `smoothstep(edge0, edge1, x)`.
double glslSmoothstep(double edge0, double edge1, double x) {
  final double t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

double _luminance(Rgb color) =>
    0.2126 * color.r + 0.7152 * color.g + 0.0722 * color.b;

/// Dart port of `toneArtworkColor` from shaders/background.frag.
///
/// The function depends only on uniforms, yet the GPU evaluated it three times
/// per pixel (~150 of the ~2000 operations per fragment, 6 `pow` among them).
/// Evaluating it here once per palette change and passing the results as
/// uniforms is the same arithmetic in the same order; the shader is unchanged
/// in what it draws.
///
/// Keeps the artwork hue intact while fitting its brightness into a dark UI.
/// Neutral covers are handled separately so a genuinely white cover remains a
/// visible light field instead of being discarded or blowing out the screen.
Rgb toneArtworkColor(Rgb source, double role) {
  final double sourceLuma = _luminance(source);
  final double maximum = math.max(source.r, math.max(source.g, source.b));
  final double minimum = math.min(source.r, math.min(source.g, source.b));
  final double chroma = maximum - minimum;

  // White artwork remains visible, but no longer washes the entire app into
  // a flat mid-grey surface.
  final double neutralLevel =
      _mix(0.018, 0.24, math.pow(sourceLuma, 0.78).toDouble()) * role;
  final Rgb neutral = Rgb(neutralLevel, neutralLevel, neutralLevel);

  final Rgb hue = maximum > 0.001
      ? Rgb(source.r / maximum, source.g / maximum, source.b / maximum)
      : const Rgb(0, 0, 0);
  // Fit colours into one coherent dark-UI value range without rotating the
  // hue. Dark burgundy and olive details stay readable; bright blue artwork
  // still retains its light and dark shades.
  final double targetValue =
      0.09 + 0.39 * math.pow(sourceLuma, 0.55).toDouble();
  final Rgb chromatic = hue.scale(targetValue * role);
  final Rgb capped = Rgb(
    math.min(chromatic.r, 0.68),
    math.min(chromatic.g, 0.68),
    math.min(chromatic.b, 0.68),
  );

  return _mixRgb(neutral, capped, glslSmoothstep(0.035, 0.16, chroma));
}

/// The palette-derived uniforms of background.frag, computed once per palette
/// change instead of once per pixel.
@immutable
class ShaderUniforms {
  const ShaderUniforms({
    required this.colorBase,
    required this.colorMid,
    required this.colorAccent,
    required this.colorActivation,
    required this.glowColor,
    required this.waveHighlight,
  });

  factory ShaderUniforms.fromPalette({
    required Color color1,
    required Color color2,
    required Color color3,
    required double colorMix,
    required double secondaryInfluence,
  }) {
    // Цветная палитра из обложки. Все три цвета остаются реальными цветами
    // изображения; здесь меняется только их пригодная для фона яркость.
    final Rgb colorBase = toneArtworkColor(_rgbOf(color1), 0.92);
    final Rgb colorMid = toneArtworkColor(_rgbOf(color2), 1.0);
    final Rgb colorAccent = toneArtworkColor(_rgbOf(color3), 1.02);
    // Интерполяция между монохромом и цветом.
    final double colorActivation = glslSmoothstep(0, 1, colorMix);
    // Центральное свечение: mix(vec3(0.05), colorBase * 0.72, activation).
    final Rgb glowColor = _mixRgb(
      const Rgb(0.05, 0.05, 0.05),
      colorBase.scale(0.72),
      colorActivation,
    );
    // Акценты на волнах: mix(vec3(0), colorMid * 0.52 * secondary, activation).
    final Rgb waveHighlight = colorMid.scale(
      0.52 * secondaryInfluence * colorActivation,
    );
    return ShaderUniforms(
      colorBase: colorBase,
      colorMid: colorMid,
      colorAccent: colorAccent,
      colorActivation: colorActivation,
      glowColor: glowColor,
      waveHighlight: waveHighlight,
    );
  }

  static Rgb _rgbOf(Color color) => Rgb(color.r, color.g, color.b);

  final Rgb colorBase;
  final Rgb colorMid;
  final Rgb colorAccent;
  final double colorActivation;
  final Rgb glowColor;
  final Rgb waveHighlight;

  /// `sin(t · 2.2) · 0.4 + 0.4` with `t = uTime · 0.15` — the only
  /// uniform-only term that depends on time, so it is refreshed per frame.
  static double pulseFor(double timeSeconds) =>
      math.sin(timeSeconds * 0.15 * 2.2) * 0.4 + 0.4;
}

/// The animation clock behind `uTime`.
///
/// `uTime` used to grow for as long as the app ran. With `mediump` on the GLES
/// backend that quantised the waves to ~0.125 s steps after four minutes; even
/// at fp32 the grain hash loses precision after many hours. The clock now
/// restarts whenever the background returns to neutral (colorMix ≈ 0, where
/// the waves are invisible so the reset is too) and, as insurance for a
/// screen left playing for a very long time, wraps once past [wrapAfter].
class ShaderAnimationClock {
  ShaderAnimationClock({this.wrapAfter = defaultWrapAfter})
    : assert(wrapAfter > Duration.zero);

  /// Six hours of continuous visible animation before the one-frame wrap.
  static const Duration defaultWrapAfter = Duration(hours: 6);

  final Duration wrapAfter;
  Duration _elapsed = Duration.zero;

  Duration get elapsed => _elapsed;

  /// `uTime` in seconds.
  double get seconds =>
      _elapsed.inMicroseconds / Duration.microsecondsPerSecond;

  void advance(Duration period) {
    _elapsed += period;
    if (_elapsed >= wrapAfter) {
      _elapsed = Duration(
        microseconds: _elapsed.inMicroseconds % wrapAfter.inMicroseconds,
      );
    }
  }

  /// The background is neutral: nothing is moving, so restarting is invisible.
  void markNeutral() {
    _elapsed = Duration.zero;
  }
}
