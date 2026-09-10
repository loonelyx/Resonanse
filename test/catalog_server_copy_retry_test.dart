import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:resonanse/core/utils/catalog_service.dart';
import 'package:resonanse/core/utils/resonanse_api_client.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';

CatalogTrack _pendingTrack() => const CatalogTrack(
  id: 'soundcloud_retry',
  provider: 'soundcloud',
  title: 'Retry',
  artist: 'Artist',
  storageState: 'remote',
  sourceUrl: 'https://soundcloud.com/a/retry',
);

void main() {
  group('CatalogService server-copy retry', () {
    setUp(() {
      CatalogService.resetConnectionStateForTesting();
      ResonanseApiClient.debugPostJsonHandler =
          (
            String path,
            Map<String, dynamic> body, {
            Map<String, String>? headers,
            bool skipAuth = false,
            String method = 'POST',
          }) async => throw StateError('backend unavailable');
    });

    tearDown(() {
      ResonanseApiClient.debugPostJsonHandler = null;
      CatalogService.resetConnectionStateForTesting();
    });

    test('pending server copies remain bounded', () async {
      for (
        var index = 0;
        index < CatalogService.maxPendingServerCopiesForTesting + 25;
        index += 1
      ) {
        await CatalogService.syncToServer(
          CatalogTrack(
            id: 'track-$index',
            provider: 'soundcloud',
            providerTrackId: '$index',
            title: 'Track $index',
            artist: 'Artist',
            storageState: 'remote',
            sourceUrl: 'https://soundcloud.com/a/$index',
          ),
        );
      }
      expect(
        CatalogService.pendingServerCopyCount,
        CatalogService.maxPendingServerCopiesForTesting,
      );
    });
    test('failed server-copy flush is backed off', () async {
      var now = DateTime(2026, 9, 4, 12);
      CatalogService.setServerCopyClockForTesting(() => now);
      var requests = 0;
      ResonanseApiClient.debugPostJsonHandler =
          (
            String path,
            Map<String, dynamic> body, {
            Map<String, String>? headers,
            bool skipAuth = false,
            String method = 'POST',
          }) async {
            requests += 1;
            throw StateError('backend unavailable');
          };

      CatalogService.updateServerConnection(false);
      await CatalogService.syncToServer(_pendingTrack());
      expect(CatalogService.pendingServerCopyCount, 1);

      CatalogService.updateServerConnection(true);
      await CatalogService.flushServerCopiesForTesting();
      expect(requests, 1);

      // A second trigger immediately after the failure must not start another
      // HTTP request or create a retry storm.
      CatalogService.updateServerConnection(true);
      await CatalogService.flushServerCopiesForTesting();
      expect(requests, 1);
      expect(CatalogService.pendingServerCopyCount, 1);

      now = now.add(const Duration(seconds: 10));
      await CatalogService.flushServerCopiesForTesting();
      expect(requests, 2);
    });

    test('a successful retry clears the pending copy', () async {
      var requests = 0;
      ResonanseApiClient.debugPostJsonHandler =
          (
            String path,
            Map<String, dynamic> body, {
            Map<String, String>? headers,
            bool skipAuth = false,
            String method = 'POST',
          }) async {
            requests += 1;
            return http.Response(
              '{"track":{"id":"soundcloud_retry","provider":"soundcloud",'
              '"title":"Retry","artist":"Artist","storageState":"remote"}}',
              202,
            );
          };

      CatalogService.updateServerConnection(false);
      await CatalogService.syncToServer(_pendingTrack());
      CatalogService.updateServerConnection(true);
      await CatalogService.flushServerCopiesForTesting();

      expect(requests, 1);
      expect(CatalogService.pendingServerCopyCount, 0);
    });
  });
}
