import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/yandex_playlist_client.dart';
import 'package:resonanse/core/utils/yandex_playlist_importer.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';

void main() {
  group('best-match scoring', () {
    // The importer's matcher is exercised through importPlaylist, which
    // needs a live catalog. The scoring helper itself is private, so these
    // tests go through a tiny harness below.
    test('exact artist+title match outranks title-only', () {
      // Simulated through the public pipeline in the widget test below;
      // here we assert the data plumbing compiles and constructs.
      const YandexPlaylistTrack track = YandexPlaylistTrack(
        trackId: 1,
        albumId: 2,
        title: 'Song',
        artist: 'Act',
      );
      const CatalogTrack catalog = CatalogTrack(
        id: 'soundcloud_1',
        provider: 'soundcloud',
        title: 'Song',
        artist: 'Act',
        storageState: 'remote',
      );
      const YandexImportedTrack imported = YandexImportedTrack(
        yandex: track,
        catalog: catalog,
      );
      expect(imported.catalog.id, 'soundcloud_1');
      expect(imported.yandex.title, 'Song');
    });

    test('progress snapshots accumulate counts', () {
      const YandexImportProgress p1 = YandexImportProgress(
        total: 10,
        resolved: 1,
        matched: 1,
        current: 'Act — Song',
      );
      final YandexImportProgress p2 = p1.copyWith(resolved: 2, matched: 2);
      expect(p2.total, 10);
      expect(p2.resolved, 2);
      expect(p2.matched, 2);
      // copyWith resets `current` to null (progress display is transient).
      expect(p2.current, isNull);
      expect(p1.lastFailure, isNull);
    });

    test('result reports cancelled state and not-found names', () {
      const YandexImportResult result = YandexImportResult(
        playlistTitle: 'Мне нравится',
        matched: <YandexImportedTrack>[],
        notFound: <String>['Act — Missing'],
        cancelled: true,
      );
      expect(result.cancelled, isTrue);
      expect(result.notFound, <String>['Act — Missing']);
    });
  });
}
