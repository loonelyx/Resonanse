import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/library/library_screen.dart';

void main() {
  test('waveform indicator uses one animation driver for all bars', () {
    // The implementation exposes the invariant through the test hook rather
    // than relying on private State internals.
    expect(waveformAnimationControllerCountForTesting, 1);
  });
}
