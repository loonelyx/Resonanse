import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:resonanse/core/utils/catalog_service.dart';
import 'package:resonanse/core/utils/resonanse_api_client.dart';
import 'package:resonanse/core/utils/soundcloud_client.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';

CatalogTrack _searchResult({String? sourceUrl}) => CatalogTrack(
  id: 'soundcloud_606',
  provider: 'soundcloud',
  providerTrackId: '606',
  sourceUrl: sourceUrl,
  title: 'Remote',
  artist: 'Artist',
  storageState: 'remote',
);

http.Response _playbackResponse({String mode = 'remote'}) => http.Response(
  jsonEncode(<String, dynamic>{
    'track': <String, dynamic>{
      'id': 'soundcloud_606',
      'provider': 'soundcloud',
      'title': 'Remote',
      'artist': 'Artist',
      'storageState': 'remote',
    },
    'playback': <String, dynamic>{
      'mode': mode,
      'url': 'https://cf-media.sndcdn.com/server-remote.mp3',
      'relayUrl':
          'https://api.resonanse.invalid/catalog/audio/1787900000/sig/soundcloud-relay-key',
    },
  }),
  200,
  headers: <String, String>{'content-type': 'application/json'},
);

Future<http.Response> _unreachableDirectSoundCloud(http.Request request) async {
  return http.Response('unreachable', 503);
}

Future<http.Response> _directSoundCloudTracksHandler(
  http.Request request,
) async {
  if (request.url.host == 'm.soundcloud.com') {
    return http.Response(
      '<script id="__NEXT_DATA__" type="application/json">'
      '{"runtimeConfig":{"clientId":"${'b' * 32}"}}'
      '</script>',
      200,
    );
  }
  if (request.url.path == '/tracks/606') {
    return http.Response(
      jsonEncode(<String, dynamic>{
        'kind': 'track',
        'id': '606',
        'title': 'Remote',
        'permalink_url': 'https://soundcloud.com/a/remote',
        'streamable': true,
        'duration': 180000,
        'full_duration': 180000,
        'media': <String, dynamic>{
          'transcodings': <Map<String, dynamic>>[
            <String, dynamic>{
              'url': 'https://api-v2.soundcloud.com/media/606/progressive',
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
      'url': 'https://cf-media.sndcdn.com/direct-606.mp3',
    }),
    200,
  );
}

void main() {
  test('room playback polling uses bounded exponential backoff', () {
    expect(
      CatalogService.roomPlaybackPollDelay(0),
      const Duration(milliseconds: 750),
    );
    expect(
      CatalogService.roomPlaybackPollDelay(1),
      const Duration(milliseconds: 1500),
    );
    expect(CatalogService.roomPlaybackPollDelay(2), const Duration(seconds: 3));
    expect(CatalogService.roomPlaybackPollDelay(3), const Duration(seconds: 6));
    expect(
      CatalogService.roomPlaybackPollDelay(20),
      const Duration(seconds: 12),
    );
  });

  group('CatalogService.play remote fallback', () {
    setUp(() {
      CatalogService.resetConnectionStateForTesting();
      ResonanseApiClient.debugPostJsonHandler = null;
    });

    tearDown(() {
      ResonanseApiClient.debugPostJsonHandler = null;
      CatalogService.resetConnectionStateForTesting();
      CatalogService.resetSoundCloudClientForTesting();
    });

    test(
      'uses the server remote stream when direct SoundCloud is unreachable',
      () async {
        // Server is connected and answers a proxied remote stream.
        ResonanseApiClient.debugPostJsonHandler =
            (
              String path,
              Map<String, dynamic> body, {
              Map<String, String>? headers,
              bool skipAuth = false,
              String method = 'POST',
            }) async => _playbackResponse(mode: 'remote');
        // The device itself cannot reach SoundCloud (the reported symptom).
        CatalogService.soundCloudClientForTesting = SoundCloudClient(
          httpClient: MockClient(_unreachableDirectSoundCloud),
        );

        final CatalogPlayback playback = await CatalogService.play(
          'soundcloud_606',
          track: _searchResult(sourceUrl: 'https://soundcloud.com/a/remote'),
          serverConnected: true,
        );

        expect(playback.mode, 'remote');
        // With the CDN unreachable, the player is handed the signed server
        // relay URL rather than a direct stream it cannot fetch.
        expect(
          playback.effectiveUrl,
          'https://api.resonanse.invalid/catalog/audio/1787900000/sig/soundcloud-relay-key',
        );
      },
    );

    test('prefers direct SoundCloud when both paths are healthy', () async {
      ResonanseApiClient.debugPostJsonHandler =
          (
            String path,
            Map<String, dynamic> body, {
            Map<String, String>? headers,
            bool skipAuth = false,
            String method = 'POST',
          }) async => _playbackResponse(mode: 'remote');
      CatalogService.soundCloudClientForTesting = SoundCloudClient(
        httpClient: MockClient(_directSoundCloudTracksHandler),
      );

      final CatalogPlayback playback = await CatalogService.play(
        'soundcloud_606',
        track: _searchResult(sourceUrl: 'https://soundcloud.com/a/remote'),
        serverConnected: true,
      );

      expect(playback.mode, 'soundcloud');
      expect(playback.url, 'https://cf-media.sndcdn.com/direct-606.mp3');
    });
  });
}
