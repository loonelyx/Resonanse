import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';

void main() {
  test('new track resets stale playback state', () {
    final LocalPlayerController controller = LocalPlayerController();
    controller.updatePosition(const Duration(minutes: 2));
    controller.updateDuration(const Duration(minutes: 4));
    controller.updatePlayingState(true);

    controller.setTrack(
      trackId: 'next',
      title: 'Next',
      artist: 'Artist',
    );

    expect(controller.position, Duration.zero);
    expect(controller.duration, Duration.zero);
    expect(controller.isPlaying, isFalse);
  });

  test('null duration clears previous duration', () {
    final LocalPlayerController controller = LocalPlayerController();
    controller.updateDuration(const Duration(minutes: 4));
    controller.updateDuration(null);
    expect(controller.duration, Duration.zero);
  });
}
