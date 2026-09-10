import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/audio/next_track_prefetch.dart';

void main() {
  test('next-track prefetch checks are throttled for the same queue entry', () {
    expect(
      shouldCheckNextTrackPrefetch(
        previousNextTrackId: null,
        nextTrackId: 'next',
        previousPosition: null,
        position: const Duration(seconds: 5),
      ),
      isTrue,
    );
    expect(
      shouldCheckNextTrackPrefetch(
        previousNextTrackId: 'next',
        nextTrackId: 'next',
        previousPosition: const Duration(seconds: 5),
        position: const Duration(seconds: 5, milliseconds: 400),
      ),
      isFalse,
    );
    expect(
      shouldCheckNextTrackPrefetch(
        previousNextTrackId: 'next',
        nextTrackId: 'next',
        previousPosition: const Duration(seconds: 5),
        position: const Duration(seconds: 10),
      ),
      isTrue,
    );
  });

  test('a backward seek resets the position throttle', () {
    expect(
      shouldCheckNextTrackPrefetch(
        previousNextTrackId: 'next',
        nextTrackId: 'next',
        previousPosition: const Duration(seconds: 20),
        position: const Duration(seconds: 3),
      ),
      isTrue,
    );
  });

  test('a changed next track bypasses the position throttle', () {
    expect(
      shouldCheckNextTrackPrefetch(
        previousNextTrackId: 'old-next',
        nextTrackId: 'new-next',
        previousPosition: const Duration(seconds: 5),
        position: const Duration(seconds: 5, milliseconds: 100),
      ),
      isTrue,
    );
  });
}
