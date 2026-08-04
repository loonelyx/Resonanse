import 'package:flutter/material.dart';

class UiColorUtils {
  UiColorUtils._();

  /// Shared idle tone for the status orb and every top-bar action.
  /// It stays visible on the neutral background without turning the orb white.
  static const Color neutralTopBarAccent = Color(0xFF414148);

  /// Keeps the artwork hue, but lifts the tone enough for controls to remain
  /// readable over the darkened, blurred shader in the app bar.
  static Color topBarAccent(Color source, {required double activation}) {
    final double progress = activation.clamp(0.0, 1.0);
    final double eased = progress * progress * (3 - 2 * progress);
    return Color.lerp(neutralTopBarAccent, _activeAccent(source), eased)!;
  }

  static Color _activeAccent(Color source) {
    final HSLColor hsl = HSLColor.fromColor(source);
    final double chromaProgress = ((hsl.saturation - 0.02) / 0.26).clamp(
      0.0,
      1.0,
    );
    final double easedChroma =
        chromaProgress * chromaProgress * (3 - 2 * chromaProgress);
    final double saturation =
        (hsl.saturation * 0.72).clamp(0.0, 0.60) * easedChroma;
    final double lightness = (0.55 + hsl.lightness * 0.11).clamp(0.55, 0.66);

    return HSLColor.fromAHSL(1, hsl.hue, saturation, lightness).toColor();
  }
}
