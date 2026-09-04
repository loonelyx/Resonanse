import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/shared/widgets/mini_player.dart';

void main() {
  group('miniPlayerProgress', () {
    test('returns the normalized playback position', () {
      expect(
        miniPlayerProgress(
          const Duration(seconds: 30),
          const Duration(minutes: 2),
        ),
        0.25,
      );
    });

    test('clamps stale positions after a track or duration change', () {
      expect(
        miniPlayerProgress(
          const Duration(minutes: 3),
          const Duration(minutes: 2),
        ),
        1.0,
      );
      expect(
        miniPlayerProgress(
          const Duration(seconds: -1),
          const Duration(minutes: 2),
        ),
        0.0,
      );
    });

    test('returns zero until a valid duration is known', () {
      expect(miniPlayerProgress(const Duration(seconds: 5), null), 0.0);
      expect(
        miniPlayerProgress(const Duration(seconds: 5), Duration.zero),
        0.0,
      );
    });

    test('progress animation is disabled to avoid per-tick tween churn', () {
      expect(miniPlayerProgressAnimationDuration, Duration.zero);
    });
  });
}
