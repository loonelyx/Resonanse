import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/audio/playback_queue_runner.dart';

void main() {
  test(
    'skips broken entries and starts the next queue item in order',
    () async {
      final List<String> queue = <String>['broken-a', 'broken-b', 'working-c'];
      var index = 0;
      final List<String> attempted = <String>[];
      final List<String> failures = <String>[];

      final bool started = await playNextAvailableQueueTrack<String>(
        maxAttempts: queue.length,
        canContinue: () => true,
        nextTrack: () => queue[index++],
        playTrack: (String track) async {
          attempted.add(track);
          if (track.startsWith('broken')) throw StateError(track);
        },
        onError: (String track, Object error, StackTrace stackTrace) async {
          failures.add(track);
          return true;
        },
      );

      expect(started, isTrue);
      expect(attempted, queue);
      expect(failures, <String>['broken-a', 'broken-b']);
    },
  );

  test(
    'stops immediately when a newer playback action takes ownership',
    () async {
      final List<String> queue = <String>['broken', 'must-not-run'];
      var index = 0;
      var ownsPlayback = true;
      final List<String> attempted = <String>[];

      final bool started = await playNextAvailableQueueTrack<String>(
        maxAttempts: queue.length,
        canContinue: () => ownsPlayback,
        nextTrack: () => queue[index++],
        playTrack: (String track) async {
          attempted.add(track);
          throw StateError(track);
        },
        onError: (String track, Object error, StackTrace stackTrace) async {
          ownsPlayback = false;
          return false;
        },
      );

      expect(started, isFalse);
      expect(attempted, <String>['broken']);
    },
  );
}
