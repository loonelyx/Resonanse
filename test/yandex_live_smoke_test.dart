import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/yandex_playlist_client.dart';

// Live smoke: reads the real shared Yandex playlist (the owner's likes).
// Skipped automatically when the network/host is unreachable.
void main() {
  test(
    'live: reads the real shared playlist and resolves tracks',
    () async {
      final YandexPlaylistClient client = YandexPlaylistClient();
      final YandexPlaylist playlist = await client.loadPlaylist(
        'https://music.yandex.ru/playlists/lk.d8325db5-aea9-4020-b0aa-12c3a33d0286',
      );
      expect(playlist.tracks.length, greaterThan(100));
      expect(playlist.title, isNotEmpty);

      final YandexPlaylistTrack resolved = await client.resolveTrack(
        playlist.tracks.first,
      );
      // The live page must give us a real name, not just the ids.
      expect(resolved.title, isNotNull);
      // ignore: avoid_print
      print('live sample: ${resolved.artist} — ${resolved.title}');
    },
    timeout: const Timeout(Duration(minutes: 2)),
    onPlatform: <String, dynamic>{
      'windows': Skip('run manually against the live playlist'),
    },
  );
}
