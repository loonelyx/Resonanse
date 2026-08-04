import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/ui_color_utils.dart';

void main() {
  test('idle top bar remains neutral regardless of cached artwork', () {
    expect(
      UiColorUtils.topBarAccent(Colors.red, activation: 0),
      UiColorUtils.neutralTopBarAccent,
    );
  });

  test('active top bar keeps hue and remains readable over the shader', () {
    final HSLColor accent = HSLColor.fromColor(
      UiColorUtils.topBarAccent(const Color(0xFFFF0000), activation: 1),
    );

    expect(accent.hue, closeTo(0, 0.5));
    expect(accent.lightness, inInclusiveRange(0.55, 0.66));
    expect(accent.saturation, lessThanOrEqualTo(0.61));
  });

  test('white artwork follows the shader neutral tone', () {
    final HSLColor accent = HSLColor.fromColor(
      UiColorUtils.topBarAccent(Colors.white, activation: 1),
    );

    expect(accent.saturation, 0);
    expect(accent.lightness, closeTo(0.66, 0.01));
  });

  test('activation blends progressively from the idle accent', () {
    final Color idle = UiColorUtils.topBarAccent(Colors.blue, activation: 0);
    final Color middle = UiColorUtils.topBarAccent(
      Colors.blue,
      activation: 0.5,
    );
    final Color active = UiColorUtils.topBarAccent(Colors.blue, activation: 1);

    expect(middle, isNot(idle));
    expect(middle, isNot(active));
  });

  test('near-neutral artwork does not jump at low saturation', () {
    final Color below = UiColorUtils.topBarAccent(
      HSLColor.fromAHSL(1, 215, 0.079, 0.5).toColor(),
      activation: 1,
    );
    final Color above = UiColorUtils.topBarAccent(
      HSLColor.fromAHSL(1, 215, 0.081, 0.5).toColor(),
      activation: 1,
    );

    final double channelDistance =
        (below.r - above.r).abs() +
        (below.g - above.g).abs() +
        (below.b - above.b).abs();
    expect(channelDistance, lessThan(0.05));
  });
}
