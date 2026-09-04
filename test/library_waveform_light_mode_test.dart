import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/library/library_screen.dart';

void main() {
  test('light mode disables the library waveform ticker', () {
    expect(waveformAnimationEnabledForTesting(true), isFalse);
    expect(waveformAnimationEnabledForTesting(false), isTrue);
  });
}
