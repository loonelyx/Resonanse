import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/audio/remembered_catalog_playback.dart';
import 'package:resonanse/core/utils/catalog_service.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';
import 'package:resonanse/features/library/models/track.dart';

CatalogTrack _catalogTrack({required String id, String? sourceUrl}) =>
    CatalogTrack(
      id: id,
      provider: 'soundcloud',
      title: 'Track',
      artist: 'Artist',
      storageState: 'remote',
      sourceUrl: sourceUrl,
    );

void main() {
  test('uses the persisted source URL on the first playback attempt', () async {
    CatalogTrack? suppliedTrack;
    var searchCalls = 0;
    final Track remembered = Track(
      id: 'soundcloud_1',
      catalogId: 'soundcloud_1',
      title: 'Track',
      artist: 'Artist',
      filePath: '',
      isLocal: false,
      sourceUrl: 'https://soundcloud.com/artist/track',
    );

    final CatalogPlayback playback = await resolveRememberedCatalogPlayback(
      track: remembered,
      play: (String catalogId, {CatalogTrack? track}) async {
        suppliedTrack = track;
        return CatalogPlayback(
          track: _catalogTrack(id: catalogId),
          url: 'https://media.example.test/track.mp3',
          mode: 'remote',
        );
      },
      search: (String query, {int limit = 20}) async {
        searchCalls += 1;
        return <CatalogTrack>[];
      },
    );

    expect(playback.track.id, 'soundcloud_1');
    expect(suppliedTrack?.sourceUrl, 'https://soundcloud.com/artist/track');
    expect(searchCalls, 0);
  });

  test(
    'recovers a legacy entry by exact catalog ID and retries once',
    () async {
      var playCalls = 0;
      String? searchQuery;
      final Track remembered = Track(
        id: 'soundcloud_2',
        catalogId: 'soundcloud_2',
        title: 'Legacy track',
        artist: 'Legacy artist',
        filePath: '',
        isLocal: false,
      );

      final CatalogPlayback playback = await resolveRememberedCatalogPlayback(
        track: remembered,
        play: (String catalogId, {CatalogTrack? track}) async {
          playCalls += 1;
          if (playCalls == 1) throw StateError('discovery expired');
          expect(track?.id, catalogId);
          expect(track?.sourceUrl, 'https://soundcloud.com/artist/legacy');
          return CatalogPlayback(
            track: track!,
            url: 'https://media.example.test/legacy.mp3',
            mode: 'remote',
          );
        },
        search: (String query, {int limit = 20}) async {
          searchQuery = query;
          expect(limit, 50);
          return <CatalogTrack>[
            _catalogTrack(id: 'soundcloud_other'),
            _catalogTrack(
              id: 'soundcloud_2',
              sourceUrl: 'https://soundcloud.com/artist/legacy',
            ),
          ];
        },
      );

      expect(playback.track.id, 'soundcloud_2');
      expect(playCalls, 2);
      expect(searchQuery, 'Legacy artist Legacy track');
    },
  );

  test('preserves the original error when exact recovery is unavailable', () {
    final StateError original = StateError('discovery expired');
    final Track remembered = Track(
      id: 'soundcloud_3',
      catalogId: 'soundcloud_3',
      title: 'Missing track',
      artist: 'Artist',
      filePath: '',
      isLocal: false,
    );

    expect(
      () => resolveRememberedCatalogPlayback(
        track: remembered,
        play: (String catalogId, {CatalogTrack? track}) async => throw original,
        search: (String query, {int limit = 20}) async => <CatalogTrack>[
          _catalogTrack(id: 'soundcloud_other'),
        ],
      ),
      throwsA(same(original)),
    );
  });
}
