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

http.Response _playbackResponse() => http.Response(
  jsonEncode(<String, dynamic>{
    'track': <String, dynamic>{
      'id': 'soundcloud_505',
      'provider': 'soundcloud',
      'title': 'Expired',
      'artist': 'Artist',
      'storageState': 'remote',
    },
    'playback': <String, dynamic>{
      'mode': 'remote',
      'url': 'https://cf-media.sndcdn.com/expired.mp3',
    },
  }),
  200,
  headers: <String, String>{'content-type': 'application/json'},
);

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
