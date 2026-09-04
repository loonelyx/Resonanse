import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/audio/next_track_prefetch.dart';
import 'package:resonanse/features/library/models/track.dart';

Track _track(String id) =>
    Track(id: id, title: 'Track $id', artist: 'Artist', filePath: '/none');

void main() {
  test('expired failure backoff is evicted before scheduling', () async {
    DateTime now = DateTime(2026, 9, 4, 12);
    var resolveCalls = 0;
    final NextTrackPrefetch prefetch = NextTrackPrefetch(
      resolvePlayback: (_) async {
        resolveCalls += 1;
        throw StateError('offline');
      },
      prefetchArtwork: (_) async {},
      clock: () => now,
      failureRetryBackoff: const Duration(seconds: 30),
    );

    prefetch.schedule(_track('track-1'));
    await prefetch.flush();
    expect(resolveCalls, 1);
    expect(prefetch.failedBackoffCountForTesting, 1);

    now = now.add(const Duration(seconds: 31));
    prefetch.schedule(_track('track-1'));
    await prefetch.flush();

    expect(resolveCalls, 2);
    expect(prefetch.failedBackoffCountForTesting, 1);
  });
}
