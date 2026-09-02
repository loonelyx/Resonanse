import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/yandex_playlist_client.dart';

/// Builds a realistic Next.js push script the way Yandex serves it:
/// the payload inside is a JSON string with \" escapes (single level).
String pushScript(String jsonPayload) {
  final String escaped = jsonPayload
      .replaceAll('\\', '\\\\')
      .replaceAll('"', '\\"');
  return '<script>self.__next_f.push([1,"$escaped"])</script>';
}

void main() {
  group('playlistPathFromUrl', () {
    test('accepts lk share links', () {
      expect(
        YandexPlaylistClient.playlistPathFromUrl(
          'https://music.yandex.ru/playlists/lk.d8325db5-aea9-4020-b0aa-12c3a33d0286?ref_id=X&utm_source=tg',
        ),
        'playlists/lk.d8325db5-aea9-4020-b0aa-12c3a33d0286',
      );
    });

    test('accepts user playlist links', () {
      expect(
        YandexPlaylistClient.playlistPathFromUrl(
          'https://music.yandex.ru/users/12345/playlists/1000',
        ),
        'users/12345/playlists/1000',
      );
    });

    test('rejects other hosts and non-playlist paths', () {
      expect(
        YandexPlaylistClient.playlistPathFromUrl('https://vk.com/music'),
        isNull,
      );
      expect(
        YandexPlaylistClient.playlistPathFromUrl(
          'https://music.yandex.ru/album/123',
        ),
        isNull,
      );
      expect(
        YandexPlaylistClient.playlistPathFromUrl(
          'http://music.yandex.ru/playlists/lk.x',
        ),
        isNull,
      );
    });
  });

  group('parsePlaylistHtml', () {
    test('extracts title and track references from flight payload', () {
      final String html = [
        pushScript('{"kind":3,"title":"Мне нравится","uid":1}'),
        pushScript(
          '{"tracks":['
          '{"originalIndex":0,"originalShuffleIndex":0,'
          '"timestamp":"2026-08-31T09:09:44+00:00",'
          '"id":145550520,"albumId":39392314},'
          '{"originalIndex":1,"originalShuffleIndex":1,'
          '"timestamp":"2026-08-30T16:52:40+00:00",'
          '"id":72962770,"albumId":12614029}]}',
        ),
      ].join('\n');
      final YandexPlaylist playlist = YandexPlaylistClient.parsePlaylistHtml(
        html,
      );
      expect(playlist.title, 'Мне нравится');
      expect(playlist.tracks, hasLength(2));
      expect(playlist.tracks.first.trackId, 145550520);
      expect(playlist.tracks.first.albumId, 39392314);
      expect(playlist.tracks.last.trackId, 72962770);
    });

    test('matches references without a timestamp field', () {
      final String html = pushScript(
        '{"tracks":[{"originalIndex":0,"originalShuffleIndex":0,'
        '"id":42,"albumId":7}]}',
      );
      final YandexPlaylist playlist = YandexPlaylistClient.parsePlaylistHtml(
        html,
      );
      expect(playlist.tracks, hasLength(1));
      expect(playlist.tracks.single.trackId, 42);
    });

    test('deduplicates repeated references', () {
      final String html = pushScript(
        '{"tracks":['
        '{"originalIndex":0,"originalShuffleIndex":0,"id":42,"albumId":7},'
        '{"originalIndex":1,"originalShuffleIndex":1,"id":42,"albumId":7}]}',
      );
      final YandexPlaylist playlist = YandexPlaylistClient.parsePlaylistHtml(
        html,
      );
      expect(playlist.tracks, hasLength(1));
    });

    test('falls back to a neutral title when missing', () {
      final String html = pushScript(
        '{"tracks":[{"originalIndex":0,"originalShuffleIndex":0,"id":42,"albumId":7}]}',
      );
      final YandexPlaylist playlist = YandexPlaylistClient.parsePlaylistHtml(
        html,
      );
      expect(playlist.title, 'Плейлист Яндекс Музыки');
    });

    test('throws on a page without track data', () {
      expect(
        () => YandexPlaylistClient.parsePlaylistHtml('<html></html>'),
        throwsFormatException,
      );
    });
  });

  group('parseTrackHtml', () {
    test('extracts og title, artist from description and cover', () {
      const String html = '''
        <html><head>
        <meta property="og:title" content="Ветром Снегом Зноем"/>
        <meta property="og:description" content="Хаски • Трек • 2025"/>
        <script>avatars.yandex.net/get-music-content/14854709/dd63395a.a.39392314-1/%%</script>
        </head></html>
      ''';
      const YandexPlaylistTrack input = YandexPlaylistTrack(
        trackId: 145550520,
        albumId: 39392314,
      );
      final YandexPlaylistTrack parsed = YandexPlaylistClient.parseTrackHtml(
        html,
        input,
      );
      expect(parsed.title, 'Ветром Снегом Зноем');
      expect(parsed.artist, 'Хаски');
      expect(
        parsed.coverUrl,
        'https://avatars.yandex.net/get-music-content/14854709/dd63395a.a.39392314-1/800x800',
      );
    });

    test('decodes html entities in the title', () {
      const String html =
          '<meta property="og:title" content="Rock &amp; Roll &quot;Live&quot;"/>';
      const YandexPlaylistTrack input = YandexPlaylistTrack(
        trackId: 1,
        albumId: 2,
      );
      final YandexPlaylistTrack parsed = YandexPlaylistClient.parseTrackHtml(
        html,
        input,
      );
      expect(parsed.title, 'Rock & Roll "Live"');
    });

    test('keeps the input when no og:title is present', () {
      const YandexPlaylistTrack input = YandexPlaylistTrack(
        trackId: 1,
        albumId: 2,
      );
      final YandexPlaylistTrack parsed = YandexPlaylistClient.parseTrackHtml(
        '<html></html>',
        input,
      );
      expect(parsed.title, isNull);
      expect(parsed.trackId, input.trackId);
    });

    test('unknown artist falls back to a neutral label', () {
      const String html =
          '<meta property="og:title" content="Track"/><meta property="og:description" content="Трек • 2025"/>';
      const YandexPlaylistTrack input = YandexPlaylistTrack(
        trackId: 1,
        albumId: 2,
      );
      final YandexPlaylistTrack parsed = YandexPlaylistClient.parseTrackHtml(
        html,
        input,
      );
      expect(parsed.artist, 'Неизвестный исполнитель');
    });
  });
}
