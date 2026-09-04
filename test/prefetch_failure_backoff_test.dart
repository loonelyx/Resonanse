import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/audio/next_track_prefetch.dart';
import 'package:resonanse/features/library/models/track.dart';

Track _track(String id) =>
    Track(id: id, title: 'Track $id', artist: 'Artist', filePath: '/none');

void main() {
  test('failed prefetch is cooled down before retrying', () async {
    var now = DateTime(2026, 9, 4, 12);
    var requests = 0;
    final NextTrackPrefetch prefetch = NextTrackPrefetch(
      resolvePlayback: (_) async {
        requests += 1;
        throw StateError('offline');
      },
      prefetchArtwork: (_) async {},
      clock: () => now,
      failureRetryBackoff: const Duration(seconds: 30),
    );

    prefetch.schedule(_track('next'));
    await prefetch.flush();
    prefetch.schedule(_track('next'));
    await prefetch.flush();
    expect(requests, 1);

    now = now.add(const Duration(seconds: 30));
    prefetch.schedule(_track('next'));
    await prefetch.flush();
    expect(requests, 2);
  });
}
