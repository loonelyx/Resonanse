import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:resonanse/core/utils/catalog_service.dart';
import 'package:resonanse/core/utils/soundcloud_client.dart';

const String _clientId = 'abcdefghijklmnopqrstuvwxyz123456';

String _bootstrapHtml() {
  return '<script id="__NEXT_DATA__" type="application/json">'
      '${jsonEncode(<String, dynamic>{
        'runtimeConfig': <String, dynamic>{'clientId': _clientId},
      })}'
      '</script>';
}

Map<String, dynamic> _trackJson({
  String id = '42',
  String title = 'Test Track',
  Object? policy,
}) {
  return <String, dynamic>{
    'kind': 'track',
    'id': id,
    'title': title,
    'permalink_url': 'https://soundcloud.com/test-artist/test-track',
    'streamable': true,
    'policy': ?policy,
    'duration': 180000,
    'full_duration': 180000,
    'playback_count': 1234567,
    'track_authorization': 'authorization-token',
    'publisher_metadata': <String, dynamic>{'artist': 'Test Artist'},
    'artwork_url': 'https://i1.sndcdn.com/artworks-test-large.jpg',
    'media': <String, dynamic>{
      'transcodings': <Map<String, dynamic>>[
        <String, dynamic>{
          'url': 'https://api-v2.soundcloud.com/media/42/hls',
          'preset': 'aac_160k',
          'format': <String, dynamic>{
            'protocol': 'hls',
            'mime_type': 'audio/mp4; codecs="mp4a.40.2"',
          },
        },
        <String, dynamic>{
          'url': 'https://api-v2.soundcloud.com/media/42/progressive',
          'preset': 'mp3_0_1',
          'format': <String, dynamic>{
            'protocol': 'progressive',
            'mime_type': 'audio/mpeg',
          },
        },
      ],
    },
  };
}

void main() {
  test(
    'direct SoundCloud access is always enabled, with or without a server',
    () {
      expect(directSoundCloudEnabled, isTrue);
    },
  );

  test('search works through the public SoundCloud web client', () async {
    final MockClient httpClient = MockClient((http.Request request) async {
      if (request.url.host == 'm.soundcloud.com') {
        return http.Response(_bootstrapHtml(), 200);
      }
      expect(request.url.host, 'api-v2.soundcloud.com');
      expect(request.url.path, '/search/tracks');
      expect(request.url.queryParameters['q'], 'resonanse');
      expect(request.url.queryParameters['client_id'], _clientId);
      return http.Response(
        jsonEncode(<String, dynamic>{
          'collection': <Map<String, dynamic>>[_trackJson()],
        }),
        200,
      );
    });

    final SoundCloudClient client = SoundCloudClient(httpClient: httpClient);
    final tracks = await client.search('resonanse');

    expect(tracks, hasLength(1));
    expect(tracks.single.id, 'soundcloud_42');
    expect(tracks.single.providerTrackId, '42');
    expect(
      tracks.single.sourceUrl,
      'https://soundcloud.com/test-artist/test-track',
    );
    expect(tracks.single.artist, 'Test Artist');
    final Uri artworkUri = Uri.parse(tracks.single.artworkUrl!);
    expect(artworkUri.host, 'i1.sndcdn.com');
    expect(artworkUri.path, '/artworks-test-t500x500.jpg');
    expect(tracks.single.playbackCount, 1234567);
    expect(tracks.single.duration, const Duration(minutes: 3));
  });

  test(
    'a failed credential bootstrap is not repeated on every attempt',
    () async {
      int bootstrapRequests = 0;
      DateTime now = DateTime(2026, 9, 10, 12);
      final MockClient httpClient = MockClient((http.Request request) async {
        if (request.url.host == 'm.soundcloud.com' ||
            request.url.host == 'soundcloud.com') {
          bootstrapRequests += 1;
          return http.Response('blocked', 503);
        }
        fail('the API must not be called without credentials');
      });
      final SoundCloudClient client = SoundCloudClient(
        httpClient: httpClient,
        now: () => now,
      );

      await expectLater(client.search('resonanse'), throwsA(isA<Exception>()));
      final int afterFirstAttempt = bootstrapRequests;
      expect(afterFirstAttempt, greaterThan(0));

      // Every keystroke used to re-download two HTML pages (and wait out their
      // timeouts) just to fail the same way. Within the cooldown the answer is
      // the cached failure, immediately.
      await expectLater(
        client.search('resonanse 2'),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        client.playback('soundcloud_42'),
        throwsA(isA<Exception>()),
      );
      expect(bootstrapRequests, afterFirstAttempt);

      // Once the cooldown is over the bootstrap is tried again.
      now = now.add(
        SoundCloudClient.bootstrapFailureCooldown + const Duration(seconds: 1),
      );
      await expectLater(client.search('resonanse'), throwsA(isA<Exception>()));
      expect(bootstrapRequests, greaterThan(afterFirstAttempt));
    },
  );

  test('artwork URLs prefer original quality with safe fallbacks', () {
    expect(
      SoundCloudClient.highResolutionArtworkUrl(
        'https://i1.sndcdn.com/artworks-test-large.jpg',
      ),
      'https://i1.sndcdn.com/artworks-test-t500x500.jpg',
    );
    expect(
      SoundCloudClient.artworkDownloadUris(
        'https://i1.sndcdn.com/artworks-test-large.jpg',
      ).map((Uri uri) => uri.host),
      <String>['i1.sndcdn.com', 'i1.sndcdn.com'],
    );
  });

  test(
    'playback prefers progressive MP3 and resolves a fresh stream',
    () async {
      final MockClient httpClient = MockClient((http.Request request) async {
        if (request.url.host == 'm.soundcloud.com') {
          return http.Response(_bootstrapHtml(), 200);
        }
        if (request.url.path == '/tracks/42') {
          expect(request.url.queryParameters['client_id'], _clientId);
          return http.Response(jsonEncode(_trackJson()), 200);
        }
        expect(request.url.path, '/media/42/progressive');
        expect(request.url.queryParameters['client_id'], _clientId);
        expect(
          request.url.queryParameters['track_authorization'],
          'authorization-token',
        );
        return http.Response(
          jsonEncode(<String, dynamic>{
            'url': 'https://cf-media.sndcdn.com/test-track.mp3',
          }),
          200,
        );
      });

      final SoundCloudStream stream = await SoundCloudClient(
        httpClient: httpClient,
      ).playback('soundcloud_42');

      expect(stream.url, 'https://cf-media.sndcdn.com/test-track.mp3');
      expect(stream.protocol, 'progressive');
      expect(stream.codec, 'mp3');
      expect(stream.track.id, 'soundcloud_42');
    },
  );

  test('playback rejects preview-only tracks', () async {
    final MockClient httpClient = MockClient((http.Request request) async {
      if (request.url.host == 'm.soundcloud.com') {
        return http.Response(_bootstrapHtml(), 200);
      }
      return http.Response(jsonEncode(_trackJson(policy: 'SNIP')), 200);
    });

    expect(
      () => SoundCloudClient(httpClient: httpClient).playback('soundcloud_42'),
      throwsA(
        isA<Exception>().having(
          (Exception error) => error.toString(),
          'message',
          contains('превью'),
        ),
      ),
    );
  });

  test('playback rejects media URLs outside SoundCloud CDN', () async {
    final MockClient httpClient = MockClient((http.Request request) async {
      if (request.url.host == 'm.soundcloud.com') {
        return http.Response(_bootstrapHtml(), 200);
      }
      if (request.url.path == '/tracks/42') {
        return http.Response(jsonEncode(_trackJson()), 200);
      }
      return http.Response(
        jsonEncode(<String, dynamic>{
          'url': 'https://untrusted.example/test-track.mp3',
        }),
        200,
      );
    });

    expect(
      () => SoundCloudClient(httpClient: httpClient).playback('soundcloud_42'),
      throwsA(
        isA<Exception>().having(
          (Exception error) => error.toString(),
          'message',
          contains('недопустимый аудиопоток'),
        ),
      ),
    );
  });

  test('oversized SoundCloud response is rejected while streaming', () async {
    var emittedChunks = 0;
    final MockClient httpClient = MockClient.streaming((
      http.BaseRequest request,
      http.ByteStream bodyStream,
    ) async {
      if (request.url.host == 'm.soundcloud.com') {
        return http.StreamedResponse(
          Stream<List<int>>.value(utf8.encode(_bootstrapHtml())),
          200,
          headers: const <String, String>{'content-type': 'text/html'},
        );
      }
      final Stream<List<int>> oversized =
          Stream<List<int>>.fromIterable(
            List<List<int>>.generate(
              5,
              (_) => List<int>.filled(600 * 1024, 65),
            ),
          ).map((List<int> chunk) {
            emittedChunks += 1;
            return chunk;
          });
      return http.StreamedResponse(
        oversized,
        200,
        headers: const <String, String>{'content-type': 'application/json'},
      );
    });

    await expectLater(
      () => SoundCloudClient(httpClient: httpClient).search('resonanse'),
      throwsA(
        isA<Exception>().having(
          (Exception error) => error.toString(),
          'message',
          contains('слишком большой'),
        ),
      ),
    );
    expect(emittedChunks, lessThan(5));
  });

  test('SoundCloud API rejects an unexpected content type', () async {
    final MockClient httpClient = MockClient((http.Request request) async {
      if (request.url.host == 'm.soundcloud.com') {
        return http.Response(
          _bootstrapHtml(),
          200,
          headers: const <String, String>{'content-type': 'text/html'},
        );
      }
      return http.Response(
        jsonEncode(<String, dynamic>{'collection': <Object>[]}),
        200,
        headers: const <String, String>{'content-type': 'text/plain'},
      );
    });

    expect(
      () => SoundCloudClient(httpClient: httpClient).search('resonanse'),
      throwsA(isA<FormatException>()),
    );
  });

  test(
    'search pages through SoundCloud results with a next_href cursor',
    () async {
      final List<Map<String, dynamic>> pages = <Map<String, dynamic>>[
        <String, dynamic>{
          'collection': <Map<String, dynamic>>[_trackJson(id: '1')],
          'next_href':
              'https://api-v2.soundcloud.com/search/tracks?q=x&offset=20&linked_partitioning=1',
        },
        <String, dynamic>{
          'collection': <Map<String, dynamic>>[_trackJson(id: '2')],
          'next_href': null,
        },
      ];
      final List<int> offsets = <int>[];
      final MockClient httpClient = MockClient((http.Request request) async {
        if (request.url.host == 'm.soundcloud.com') {
          return http.Response(_bootstrapHtml(), 200);
        }
        offsets.add(int.parse(request.url.queryParameters['offset'] ?? '0'));
        final int index = offsets.length == 1 ? 0 : 1;
        return http.Response(jsonEncode(pages[index]), 200);
      });

      final SoundCloudClient client = SoundCloudClient(httpClient: httpClient);
      final SoundCloudSearchPage first = await client.searchPage('resonanse');
      expect(first.tracks, hasLength(1));
      expect(first.nextOffset, 20);

      final SoundCloudSearchPage second = await client.searchPage(
        'resonanse',
        offset: first.nextOffset!,
      );
      expect(second.tracks.single.id, 'soundcloud_2');
      expect(second.nextOffset, isNull);
      expect(offsets, <int>[0, 20]);
    },
  );

  test('search rejects a non-HTTPS next_href cursor', () async {
    expect(
      SoundCloudClient.debugNextOffsetFrom(
        'http://api-v2.soundcloud.com/search/tracks?offset=20',
      ),
      isNull,
    );
    expect(
      SoundCloudClient.debugNextOffsetFrom('/search/tracks?offset=20'),
      isNull,
    );
    expect(
      SoundCloudClient.debugNextOffsetFrom(
        'https://api-v2.soundcloud.com/search/tracks?offset=0',
      ),
      isNull,
    );
    expect(
      SoundCloudClient.debugNextOffsetFrom(
        'https://api-v2.soundcloud.com/search/tracks?offset=40',
      ),
      40,
    );
  });
}
