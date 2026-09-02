import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/yandex_playlist_importer.dart';

// Live benchmark: reads the owner's real playlist, resolves the first 60
// tracks and matches them against SoundCloud with the 3-pass strategy.
// Measures wall time and reports the per-track outcome.
void main() {
  test(
    'live: import first 60 tracks of the real playlist',
    () async {
      final YandexPlaylistImporter importer = YandexPlaylistImporter();
      final List<String> matchedNames = <String>[];
      final List<String> misses = <String>[];

      final DateTime started = DateTime.now();
      final YandexImportResult result = await importer.importPlaylist(
        'https://music.yandex.ru/playlists/lk.d8325db5-aea9-4020-b0aa-12c3a33d0286',
        onProgress: (YandexImportProgress p) {
          if (p.resolved % 10 == 0) {
            // ignore: avoid_print
            print('progress: ${p.resolved}/${p.total} matched=${p.matched}');
          }
        },
        onTrackMatched: (YandexImportedTrack t) {
          matchedNames.add('${t.yandex.artist} — ${t.yandex.title}');
        },
      );
      final Duration elapsed = DateTime.now().difference(started);

      misses.addAll(result.notFound);
      // ignore: avoid_print
      print(
        '=== elapsed: ${elapsed.inSeconds}s for ${result.matched.length + result.notFound.length} tracks ===',
      );
      // ignore: avoid_print
      print(
        'matched: ${result.matched.length}, notFound: ${result.notFound.length}',
      );
      for (final String miss in result.notFound) {
        // ignore: avoid_print
        print('  MISS: $miss');
      }
      expect(result.matched.length, greaterThan(30));
    },
    timeout: const Timeout(Duration(minutes: 5)),
    onPlatform: <String, dynamic>{
      'windows': Skip('run manually against the live playlist'),
    },
  );
}
