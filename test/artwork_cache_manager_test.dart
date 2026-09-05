import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/artwork_cache_manager.dart';
import 'package:resonanse/core/utils/artwork_file_availability.dart';

void main() {
  group('ArtworkCacheManager', () {
    late Directory root;
    late Directory documents;
    late Directory support;
    late DateTime now;

    ArtworkCacheManager createManager({
      int roomMaxBytes = 16,
      int catalogMaxBytes = 32,
      int totalMaxBytes = 40,
      Duration roomMaxAge = const Duration(days: 7),
      Duration catalogMaxAge = const Duration(days: 30),
      ArtworkFileAvailability? fileAvailability,
    }) {
      return ArtworkCacheManager(
        documentsDirectoryProvider: () async => documents,
        supportDirectoryProvider: () async => support,
        roomMaxBytes: roomMaxBytes,
        catalogMaxBytes: catalogMaxBytes,
        totalMaxBytes: totalMaxBytes,
        roomMaxAge: roomMaxAge,
        catalogMaxAge: catalogMaxAge,
        fileAvailability: fileAvailability,
        clock: () => now,
      );
    }

    setUp(() async {
      root = await Directory.systemTemp.createTemp(
        'resonanse_artwork_cache_test_',
      );
      documents = Directory('${root.path}/documents')..createSync();
      support = Directory('${root.path}/support')..createSync();
      now = DateTime.utc(2026, 8, 3, 12);
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    test(
      'catalog hit is reused and touched instead of downloaded again',
      () async {
        final ArtworkCacheManager manager = createManager();
        final String stored = (await manager.storeCatalogArtwork(
          'soundcloud/42',
          <int>[1, 2, 3],
        ))!;
        final File file = File(stored);
        file.setLastModifiedSync(now.subtract(const Duration(days: 5)));

        final String? reused = await manager.findCatalogArtwork(
          'soundcloud/42',
        );

        expect(reused, stored);
        expect(file.readAsBytesSync(), <int>[1, 2, 3]);
        expect(file.lastModifiedSync().toUtc(), now);
      },
    );

    test('catalog writes invalidate same-path availability', () async {
      final ArtworkFileAvailability availability = ArtworkFileAvailability(
        fileExists: (_) async => false,
      );
      final ArtworkCacheManager manager = createManager(
        fileAvailability: availability,
      );

      final String path = (await manager.storeCatalogArtwork(
        'soundcloud/recovered',
        <int>[1, 2, 3],
      ))!;

      expect(availability.lastInvalidatedPath, path);
    });

    test(
      'room quota evicts the previous artwork and protects current',
      () async {
        final ArtworkCacheManager manager = createManager(roomMaxBytes: 8);
        final String previous = await manager.storeRoomArtwork(<int>[
          1,
          2,
          3,
          4,
          5,
          6,
        ]);
        now = now.add(const Duration(minutes: 1));

        final String current = await manager.storeRoomArtwork(<int>[
          7,
          8,
          9,
          10,
          11,
          12,
        ]);

        expect(await File(previous).exists(), isFalse);
        expect(await File(current).exists(), isTrue);
      },
    );

    test(
      'TTL removes stale and partial files but preserves explicit pin',
      () async {
        final ArtworkCacheManager manager = createManager();
        final Directory roomDirectory = Directory(
          '${documents.path}${Platform.pathSeparator}room_artworks',
        )..createSync();
        final File stale = File('${roomDirectory.path}/stale.jpg')
          ..writeAsBytesSync(<int>[1, 2]);
        final File pinned = File('${roomDirectory.path}/pinned.jpg')
          ..writeAsBytesSync(<int>[3, 4]);
        final File partial = File('${roomDirectory.path}/cover.jpg.tmp-1')
          ..writeAsBytesSync(<int>[5, 6]);
        final DateTime old = now.subtract(const Duration(days: 8));
        stale.setLastModifiedSync(old);
        pinned.setLastModifiedSync(old);

        final ArtworkCacheReport report = await manager.reconcile(
          protectedPaths: <String>{pinned.path},
        );

        expect(await stale.exists(), isFalse);
        expect(await partial.exists(), isFalse);
        expect(await pinned.exists(), isTrue);
        expect(report.removedFiles, 2);
        expect(report.failedFiles, 0);
      },
    );

    test('combined quota evicts the oldest cache across both roots', () async {
      final ArtworkCacheManager manager = createManager(
        roomMaxBytes: 20,
        catalogMaxBytes: 20,
        totalMaxBytes: 10,
      );
      final Directory roomDirectory = Directory(
        '${documents.path}${Platform.pathSeparator}room_artworks',
      )..createSync();
      final Directory catalogDirectory = Directory(
        '${support.path}${Platform.pathSeparator}catalog_artwork',
      )..createSync();
      final File oldest = File('${roomDirectory.path}/oldest.jpg')
        ..writeAsBytesSync(<int>[1, 2, 3, 4, 5, 6]);
      final File newest = File('${catalogDirectory.path}/newest.jpg')
        ..writeAsBytesSync(<int>[7, 8, 9, 10, 11, 12]);
      oldest.setLastModifiedSync(now.subtract(const Duration(days: 2)));
      newest.setLastModifiedSync(now.subtract(const Duration(days: 1)));

      final ArtworkCacheReport report = await manager.reconcile(
        protectedPaths: <String>{newest.path},
      );

      expect(await oldest.exists(), isFalse);
      expect(await newest.exists(), isTrue);
      expect(report.afterBytes, 6);
    });

    test(
      'account wipe clears owned caches and leaves outside files intact',
      () async {
        final ArtworkCacheManager manager = createManager();
        final String room = await manager.storeRoomArtwork(<int>[1, 2, 3]);
        final String catalog = (await manager.storeCatalogArtwork(
          'catalog',
          <int>[4, 5, 6],
        ))!;
        final File outside = File('${root.path}/user-music.mp3')
          ..writeAsBytesSync(<int>[7, 8, 9]);

        await manager.clearAll();

        expect(await File(room).exists(), isFalse);
        expect(await File(catalog).exists(), isFalse);
        expect(await outside.exists(), isTrue);
      },
    );
  });
}
