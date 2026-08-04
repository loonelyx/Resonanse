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
      filePath: '/music/next.mp3',
    );

    expect(controller.position, Duration.zero);
    expect(controller.duration, Duration.zero);
    expect(controller.isPlaying, isFalse);
    expect(controller.playWhenReady, isFalse);
    expect(controller.isLoading, isFalse);
    expect(controller.currentFilePath, '/music/next.mp3');
  });

  test('playback intent reacts independently from delayed engine state', () {
    final LocalPlayerController controller = LocalPlayerController();
    controller.setTrack(
      trackId: 'track',
      title: 'Track',
      artist: 'Artist',
      playWhenReady: true,
      isLoading: true,
    );

    expect(controller.playWhenReady, isTrue);
    expect(controller.isPlaying, isFalse);
    expect(controller.isAudiblyPlaying, isFalse);
    expect(controller.hasPlaybackIntent, isTrue);

    controller.updatePlaybackIntent(false);
    controller.updateLoadingState(false);
    expect(controller.playWhenReady, isFalse);
    expect(controller.hasPlaybackIntent, isFalse);
  });

  test('null duration clears previous duration', () {
    final LocalPlayerController controller = LocalPlayerController();
    controller.updateDuration(const Duration(minutes: 4));
    controller.updateDuration(null);
    expect(controller.duration, Duration.zero);
  });

  test('position ticks bypass broad player and library rebuilds', () {
    final LocalPlayerController controller = LocalPlayerController();
    var broadNotifications = 0;
    var progressNotifications = 0;
    controller.addListener(() => broadNotifications += 1);
    controller.playbackProgress.addListener(() => progressNotifications += 1);

    for (var second = 1; second <= 5; second += 1) {
      controller.updatePosition(Duration(seconds: second));
    }
    controller.updateDuration(const Duration(minutes: 3));

    expect(broadNotifications, 0);
    expect(progressNotifications, 6);
    expect(controller.position, const Duration(seconds: 5));
    expect(controller.duration, const Duration(minutes: 3));

    controller.updatePlayingState(true);
    expect(broadNotifications, 1);
    controller.dispose();
  });

  test('clear removes the restorable local source path', () {
    final LocalPlayerController controller = LocalPlayerController();
    controller.setTrack(
      trackId: 'track',
      title: 'Track',
      artist: 'Artist',
      filePath: '/music/track.mp3',
    );
    controller.clear();
    expect(controller.currentFilePath, isNull);
    expect(controller.hasTrack, isFalse);
  });
}
