import 'dart:async';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:resonanse/core/utils/artwork_cache_manager.dart';
import 'package:resonanse/core/utils/catalog_artwork_image.dart';
import 'package:resonanse/core/utils/catalog_service.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';

CatalogTrack _track(String id) => CatalogTrack(
  id: 'soundcloud_$id',
  provider: 'soundcloud',
  providerTrackId: id,
  title: 'Track $id',
  artist: 'Artist',
  storageState: 'remote',
  artworkUrl: 'https://i1.sndcdn.com/artworks-$id-t500x500.jpg',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late DateTime now;
  late int directCalls;
  late int relayCalls;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('resonanse_catalog_artwork_');
    final Directory documents = Directory('${root.path}/documents')
      ..createSync();
    final Directory support = Directory('${root.path}/support')..createSync();
    now = DateTime.utc(2026, 9, 10, 12);
    directCalls = 0;
    relayCalls = 0;
    CatalogService.resetConnectionStateForTesting();
    CatalogService.artworkCacheForTesting = ArtworkCacheManager(
      documentsDirectoryProvider: () async => documents,
      supportDirectoryProvider: () async => support,
    );
    CatalogService.setArtworkClockForTesting(() => now);
    CatalogService.debugArtworkRelayHandler = (String? url) async {
      relayCalls += 1;
      return MockClient.pngResponse().bodyBytes;
    };
  });

  tearDown(() async {
    CatalogService.artworkCacheForTesting = null;
    CatalogService.debugArtworkRelayHandler = null;
    CatalogService.resetArtworkTransportForTesting();
    CatalogService.resetConnectionStateForTesting();
    artworkHttpClientFactory = http.Client.new;
    if (await root.exists()) await root.delete(recursive: true);
  });

  void directCdn(Future<http.Response> Function(http.Request) handler) {
    artworkHttpClientFactory = () => MockClient((http.Request request) {
      directCalls += 1;
      return handler(request);
    });
  }

  test(
    'covers come from the CDN first; the relay is a fallback, not a default',
    () async {
      CatalogService.updateServerConnection(true);
      directCdn((http.Request request) async => MockClient.pngResponse());

      final String? path = await CatalogService.cacheArtwork(_track('1'));
      expect(path, isNotNull);
      expect(File(path!).existsSync(), isTrue);
      expect(directCalls, 1);
      expect(relayCalls, 0);

      // Second ask for the same cover: disk, no network at all.
      expect(await CatalogService.cacheArtwork(_track('1')), path);
      expect(directCalls, 1);
      expect(relayCalls, 0);
    },
  );

  test(
    'when the CDN is unreachable the relay takes over for a while',
    () async {
      CatalogService.updateServerConnection(true);
      directCdn((http.Request request) async {
        throw const SocketException('Failed host lookup: i1.sndcdn.com');
      });

      // First cover: direct attempts fail, the relay delivers.
      expect(await CatalogService.cacheArtwork(_track('2')), isNotNull);
      expect(directCalls, greaterThan(0));
      expect(relayCalls, 1);

      // Next cover within the backoff: relay first, the dead CDN is not poked.
      final int directBefore = directCalls;
      expect(await CatalogService.cacheArtwork(_track('3')), isNotNull);
      expect(relayCalls, 2);
      expect(directCalls, directBefore);

      // After the backoff the CDN gets another chance.
      now = now.add(
        CatalogService.directArtworkBackoff + const Duration(seconds: 1),
      );
      directCdn((http.Request request) async => MockClient.pngResponse());
      expect(await CatalogService.cacheArtwork(_track('4')), isNotNull);
      expect(directCalls, directBefore + 1);
      expect(relayCalls, 2);
    },
  );

  test('without a server a dead CDN yields null, never an exception', () async {
    directCdn((http.Request request) async => http.Response('gone', 404));
    expect(await CatalogService.cacheArtwork(_track('5')), isNull);
    expect(relayCalls, 0);
  });

  test('CatalogArtworkImage decodes through the same single fetch', () async {
    directCdn((http.Request request) async => MockClient.pngResponse());
    final CatalogArtworkImage provider = CatalogArtworkImage(_track('6'));
    // Same track, same key: Flutter's ImageCache dedupes the two rows.
    expect(provider, CatalogArtworkImage(_track('6')));
    expect(provider, isNot(CatalogArtworkImage(_track('7'))));

    final ImageStreamCompleter completer = provider.loadImage(
      provider,
      PaintingBinding.instance.instantiateImageCodecWithSize,
    );
    final Completer<ImageInfo> first = Completer<ImageInfo>();
    completer.addListener(
      ImageStreamListener(
        (ImageInfo info, bool _) {
          if (!first.isCompleted) first.complete(info);
        },
        onError: (Object error, StackTrace? stack) {
          if (!first.isCompleted) first.completeError(error, stack);
        },
      ),
    );
    final ImageInfo info = await first.future;
    expect(info.image.width, greaterThan(0));
    info.dispose();
    // One CDN request for display AND disk: the thumbnail used to download the
    // cover twice (once for the screen, once for the cache).
    expect(directCalls, 1);
    expect(await CatalogService.cacheArtwork(_track('6')), isNotNull);
    expect(directCalls, 1);
  });
}
