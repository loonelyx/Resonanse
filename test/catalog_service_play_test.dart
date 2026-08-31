import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:resonanse/core/utils/catalog_service.dart';
import 'package:resonanse/core/utils/resonanse_api_client.dart';
import 'package:resonanse/core/utils/soundcloud_client.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';

CatalogTrack _searchResult({String? sourceUrl}) => CatalogTrack(
  id: 'soundcloud_505',
  provider: 'soundcloud',
  providerTrackId: '505',
  sourceUrl: sourceUrl,
  title: 'Expired',
  artist: 'Artist',
  storageState: 'remote',
);

http.Response _playbackResponse({
  String storageState = 'stored',
  String mode = 'managed',
}) => http.Response(
  jsonEncode(<String, dynamic>{
    'track': <String, dynamic>{
      'id': 'soundcloud_505',
      'provider': 'soundcloud',
      'title': 'Expired',
      'artist': 'Artist',
      'storageState': storageState,
    },
    'playback': <String, dynamic>{
      'mode': mode,
      'url': 'https://cf-media.sndcdn.com/expired.mp3',
    },
  }),
  200,
  headers: <String, String>{'content-type': 'application/json'},
);


Future<http.Response> _directSoundCloudHandler(http.Request request) async {
  if (request.url.host == 'm.soundcloud.com') {
    return http.Response(
      '<script id="__NEXT_DATA__" type="application/json">'
      '{"runtimeConfig":{"clientId":"${'a' * 32}"}}'
      '</script>',
      200,
    );
  }
  if (request.url.path == '/tracks/505') {
    return http.Response(
      jsonEncode(<String, dynamic>{
        'kind': 'track',
        'id': '505',
        'title': 'Expired',
        'permalink_url': 'https://soundcloud.com/a/expired',
        'streamable': true,
        'duration': 180000,
        'full_duration': 180000,
        'publisher_metadata': <String, dynamic>{'artist': 'Artist'},
        'media': <String, dynamic>{
          'transcodings': <Map<String, dynamic>>[
            <String, dynamic>{
              'url': 'https://api-v2.soundcloud.com/media/505/progressive',
              'preset': 'mp3_0_1',
              'format': <String, dynamic>{
                'protocol': 'progressive',
                'mime_type': 'audio/mpeg',
              },
            },
          ],
        },
      }),
      200,
    );
  }
  return http.Response(
    jsonEncode(<String, dynamic>{
      'url': 'https://cf-media.sndcdn.com/direct.mp3',
    }),
    200,
  );
}

void main() {
  group('CatalogService.play', () {
    final List<Map<String, dynamic>> sentBodies = <Map<String, dynamic>>[];

    setUp(() {
      sentBodies.clear();
      CatalogService.resetConnectionStateForTesting();
      CatalogService.soundCloudClientForTesting = SoundCloudClient(
        httpClient: MockClient(
          (http.Request request) async => http.Response('unavailable', 503),
        ),
      );
      ResonanseApiClient.debugPostJsonHandler =
          (
            String path,
            Map<String, dynamic> body, {
            Map<String, String>? headers,
            bool skipAuth = false,
            String method = 'POST',
          }) async {
            sentBodies.add(body);
            return _playbackResponse();
          };
    });

    tearDown(() {
      ResonanseApiClient.debugPostJsonHandler = null;
      CatalogService.resetConnectionStateForTesting();
      CatalogService.resetSoundCloudClientForTesting();
    });

    test(
      'sends the permalink so an expired discovery can be re-resolved',
      () async {
        await CatalogService.play(
          'soundcloud_505',
          track: _searchResult(sourceUrl: 'https://soundcloud.com/a/expired'),
          serverConnected: true,
        );

        expect(
          sentBodies.single['sourceUrl'],
          'https://soundcloud.com/a/expired',
        );
      },
    );

    test('omits a permalink outside the SoundCloud allowlist', () async {
      await CatalogService.play(
        'soundcloud_505',
        track: _searchResult(sourceUrl: 'https://evil.example.com/a/track'),
        serverConnected: true,
      );

      expect(sentBodies.single.containsKey('sourceUrl'), isFalse);
    });

    test('omits the permalink when the track carries none', () async {
      await CatalogService.play(
        'soundcloud_505',
        track: _searchResult(),
        serverConnected: true,
      );

      expect(sentBodies.single.containsKey('sourceUrl'), isFalse);
    });

    test(
      'plays the managed server copy when the catalog holds the track',
      () async {
        final CatalogPlayback playback = await CatalogService.play(
          'soundcloud_505',
          track: _searchResult(sourceUrl: 'https://soundcloud.com/a/kept'),
          serverConnected: true,
        );
        expect(playback.mode, 'managed');
        expect(playback.url, 'https://cf-media.sndcdn.com/expired.mp3');
      },
    );

    test(
      'falls back to direct SoundCloud when the server lacks the track',
      () async {
        ResonanseApiClient.debugPostJsonHandler =
            (
              String path,
              Map<String, dynamic> body, {
              Map<String, String>? headers,
              bool skipAuth = false,
              String method = 'POST',
            }) async {
              sentBodies.add(body);
              // Server is reachable but only proxies a remote stream.
              return _playbackResponse(storageState: 'remote', mode: 'remote');
            };
        CatalogService.soundCloudClientForTesting = SoundCloudClient(
          httpClient: MockClient(_directSoundCloudHandler),
        );

        final CatalogPlayback playback = await CatalogService.play(
          'soundcloud_505',
          track: _searchResult(sourceUrl: 'https://soundcloud.com/a/direct'),
          serverConnected: true,
        );

        // The direct stream won over the server's proxied remote answer.
        expect(playback.mode, 'soundcloud');
        expect(playback.url, 'https://cf-media.sndcdn.com/direct.mp3');
      },
    );

    test('offline server copies flush after the backend reconnects', () async {
      CatalogService.updateServerConnection(false);
      await CatalogService.syncToServer(
        _searchResult(sourceUrl: 'https://soundcloud.com/a/offline'),
      );

      expect(CatalogService.pendingServerCopyCount, 1);
      expect(sentBodies, isEmpty);

      CatalogService.updateServerConnection(true);
      for (
        var attempt = 0;
        attempt < 20 && CatalogService.pendingServerCopyCount > 0;
        attempt += 1
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      expect(CatalogService.pendingServerCopyCount, 0);
      expect(sentBodies.single['url'], 'https://soundcloud.com/a/offline');
    });
  });
}
