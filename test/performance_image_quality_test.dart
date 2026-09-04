import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';

void main() {
  test('low-end mode selects cheap image filtering', () {
    expect(imageFilterQualityForEffectsDisabled(true), FilterQuality.low);
    expect(imageFilterQualityForEffectsDisabled(false), FilterQuality.high);
  });
}
