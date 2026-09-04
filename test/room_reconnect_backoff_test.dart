import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/rooms/room_controller.dart';

void main() {
  test('reconnect delay includes bounded jitter', () {
    expect(
      reconnectDelaySecondsForTesting(attempt: 1, jitter: 0.0),
      const Duration(milliseconds: 800),
    );
    expect(
      reconnectDelaySecondsForTesting(attempt: 1, jitter: 1.0),
      const Duration(milliseconds: 1200),
    );
    expect(
      reconnectDelaySecondsForTesting(attempt: 99, jitter: 0.5),
      const Duration(seconds: 6),
    );
  });
}
