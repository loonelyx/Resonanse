import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/audio/next_track_prefetch.dart';
import 'package:resonanse/core/utils/catalog_service.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';
import 'package:resonanse/features/library/models/track.dart';

Track _track(String id, {String? catalogId}) => Track(
  id: id,
  catalogId: catalogId,
  title: 'Track $id',
  artist: 'Artist',
  filePath: '/none',
);

CatalogPlayback _playback(String url) => CatalogPlayback(
  track: CatalogTrack(
    id: 'soundcloud_x',
    provider: 'soundcloud',
    title: 'T',
    artist: 'A',
    storageState: 'remote',
  ),
  url: url,
  mode: 'remote',
  relayUrl: url,
);

void main() {
  group('NextTrackPrefetch', () {
    test('prefetches and hands back the next track playback', () async {
      final List<String> requested = <String>[];
      final prefetch = NextTrackPrefetch(
        resolvePlayback: (Track track) async {
          requested.add(track.id);
          return _playback('https://api.resonanse.invalid/relay/next');
        },
        prefetchArtwork: (_) async {},
        clock: () => DateTime(2026, 9, 3, 12),
      );

      prefetch.schedule(_track('next-1'));
      await prefetch.flush();

      expect(requested, <String>['next-1']);
      final CatalogPlayback? taken = prefetch.take('next-1');
      expect(taken, isNotNull);
      expect(taken!.effectiveUrl, 'https://api.resonanse.invalid/relay/next');
      // Consumed: a second take must not return it.
      expect(prefetch.take('next-1'), isNull);
    });

    test('a stale prefetch is discarded', () async {
      DateTime now = DateTime(2026, 9, 3, 12);
      final prefetch = NextTrackPrefetch(
        resolvePlayback: (_) async => _playback('https://x/relay'),
        prefetchArtwork: (_) async {},
        clock: () => now,
        maxAge: const Duration(minutes: 10),
      );

      prefetch.schedule(_track('next-1'));
      await prefetch.flush();
      expect(prefetch.take('next-1'), isNotNull);

      prefetch.schedule(_track('next-1'));
      await prefetch.flush();
      now = now.add(const Duration(minutes: 11));
      expect(prefetch.take('next-1'), isNull);
    });

    test('resolve failures are swallowed and reset clears state', () async {
      final prefetch = NextTrackPrefetch(
        resolvePlayback: (_) async => throw Exception('offline'),
        prefetchArtwork: (_) async {},
        clock: () => DateTime(2026, 9, 3, 12),
      );

      prefetch.schedule(_track('next-1'));
      await prefetch.flush();
      expect(prefetch.take('next-1'), isNull);

      final warm = NextTrackPrefetch(
        resolvePlayback: (_) async => _playback('https://x/relay'),
        prefetchArtwork: (_) async {},
        clock: () => DateTime(2026, 9, 3, 12),
      );
      warm.schedule(_track('next-1'));
      await warm.flush();
      expect(warm.take('next-1'), isNotNull);
      warm.reset();
      expect(warm.take('next-1'), isNull);
    });

    test(
      'does not re-resolve while a prefetch for the same track runs',
      () async {
        final List<String> requested = <String>[];
        final prefetch = NextTrackPrefetch(
          resolvePlayback: (Track track) async {
            requested.add(track.id);
            await Future<void>.delayed(const Duration(milliseconds: 20));
            return _playback('https://x/relay');
          },
          prefetchArtwork: (_) async {},
          clock: () => DateTime(2026, 9, 3, 12),
        );

        prefetch.schedule(_track('next-1'));
        prefetch.schedule(_track('next-1'));
        prefetch.schedule(_track('next-1'));
        await prefetch.flush();

        expect(requested, <String>['next-1']);
      },
    );

    test(
      'reset discards a late result and does not duplicate an in-flight track',
      () async {
        final Completer<void> release = Completer<void>();
        var resolveCalls = 0;
        final NextTrackPrefetch prefetch = NextTrackPrefetch(
          resolvePlayback: (_) async {
            resolveCalls += 1;
            await release.future;
            return _playback('https://x/late');
          },
          prefetchArtwork: (_) async {},
          clock: () => DateTime(2026, 9, 3, 12),
        );

        prefetch.schedule(_track('next-1'));
        await Future<void>.delayed(Duration.zero);
        prefetch.reset();
        prefetch.schedule(_track('next-1'));
        release.complete();
        await prefetch.flush();

        expect(resolveCalls, 1);
        expect(prefetch.take('next-1'), isNull);
      },
    );
    test(
      'an artwork prefetch failure never breaks the audio prefetch',
      () async {
        final NextTrackPrefetch prefetch = NextTrackPrefetch(
          resolvePlayback: (_) async => _playback('https://x/relay'),
          prefetchArtwork: (_) async => throw Exception('artwork cdn down'),
          clock: () => DateTime(2026, 9, 3, 12),
        );

        prefetch.schedule(_track('next-1'));
        await prefetch.flush();
        expect(prefetch.take('next-1'), isNotNull);
      },
    );
  });
}
