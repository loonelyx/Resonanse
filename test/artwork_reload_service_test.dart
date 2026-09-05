import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/artwork_cache_manager.dart';
import 'package:resonanse/core/utils/artwork_file_availability.dart';
import 'package:resonanse/core/utils/artwork_reload_service.dart';
import 'package:resonanse/features/library/models/track.dart';

Track _catalogTrack({
  required String id,
  String? artworkPath,
  String artworkUrl = 'https://i1.sndcdn.com/artworks-0001-large.jpg',
}) {
  return Track(
    id: id,
    title: 'Song $id',
    artist: 'Artist',
    filePath: '',
    artworkPath: artworkPath,
    artworkUrl: artworkUrl,
    catalogId: id,
    isLocal: false,
  );
}

void main() {
  late Directory temp;
  late ArtworkCacheManager cacheManager;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('resonanse-artwork-reload-');
    final Directory documents = Directory('${temp.path}/documents')
      ..createSync();
    final Directory support = Directory('${temp.path}/support')..createSync();
    cacheManager = ArtworkCacheManager(
      documentsDirectoryProvider: () async => documents,
      supportDirectoryProvider: () async => support,
      clock: () => DateTime.now(),
    );
  });

  tearDown(() async {
    try {
      await temp.delete(recursive: true);
    } on FileSystemException {
      // Windows may keep handles briefly; the OS reclaims the temp dir.
    }
  });

  group('ArtworkReloadService', () {
    test('refetches covers for tracks whose file is missing', () async {
      final File cached = File('${temp.path}/documents/recovered.jpg');
      await cached.writeAsBytes(<int>[1, 2, 3]);
      final Set<String> fetched = <String>{};
      final List<Track> saved = <Track>[];
      final ArtworkReloadService service = ArtworkReloadService(
        readTracks: () async => <Track>[
          _catalogTrack(id: 'sc-1', artworkPath: cached.path),
          _catalogTrack(id: 'sc-2', artworkPath: '${temp.path}/gone.jpg'),
          _catalogTrack(id: 'sc-3'),
        ],
        saveArtwork: (Track track, String path) async => saved.add(track),
        cacheManager: cacheManager,
        fetchArtwork: (track) async {
          fetched.add(track.id);
          return '${temp.path}/fetched-${track.id}.jpg';
        },
      );

      await service.runForTesting();

      // The readable cover is skipped; missing and absent paths are retried.
      expect(fetched, unorderedEquals(<String>['sc-2', 'sc-3']));
      expect(
        saved.map((Track track) => track.id),
        unorderedEquals(<String>['sc-2', 'sc-3']),
      );
    });

    test('uses a disk cache hit before hitting the network', () async {
      await cacheManager.storeCatalogArtwork('sc-9', <int>[9, 9, 9]);
      var networkCalls = 0;
      final List<Track> saved = <Track>[];
      final ArtworkReloadService service = ArtworkReloadService(
        readTracks: () async => <Track>[_catalogTrack(id: 'sc-9')],
        saveArtwork: (Track track, String path) async => saved.add(track),
        cacheManager: cacheManager,
        fetchArtwork: (track) async {
          networkCalls += 1;
          return null;
        },
      );

      await service.runForTesting();

      expect(networkCalls, 0);
      expect(saved, hasLength(1));
    });

    test('a failing cover never aborts the remaining retries', () async {
      final List<String> fetched = <String>[];
      final List<Track> saved = <Track>[];
      final ArtworkReloadService service = ArtworkReloadService(
        readTracks: () async => <Track>[
          for (int i = 1; i <= 3; i++) _catalogTrack(id: 'sc-$i'),
        ],
        saveArtwork: (Track track, String path) async => saved.add(track),
        cacheManager: cacheManager,
        fetchArtwork: (track) async {
          fetched.add(track.id);
          if (track.id == 'sc-2') throw const SocketException('no network');
          return '${temp.path}/ok-${track.id}.jpg';
        },
      );

      await service.runForTesting();

      expect(fetched, hasLength(3));
      expect(
        saved.map((Track t) => t.id),
        unorderedEquals(<String>['sc-1', 'sc-3']),
      );
    });

    test('ignores local-only tracks without a catalog id', () async {
      final Track local = Track(
        id: 'local-1',
        title: 'Local',
        artist: 'Artist',
        filePath: '/music/local.mp3',
        isLocal: true,
      );
      var calls = 0;
      final ArtworkReloadService service = ArtworkReloadService(
        readTracks: () async => <Track>[local],
        saveArtwork: (Track track, String path) async {},
        cacheManager: cacheManager,
        fetchArtwork: (track) async {
          calls += 1;
          return null;
        },
      );

      await service.runForTesting();

      expect(calls, 0);
    });

    test('schedule is debounced while a pass is already running', () async {
      final Completer<void> gate = Completer<void>();
      var runs = 0;
      final ArtworkReloadService service = ArtworkReloadService(
        readTracks: () async {
          runs += 1;
          await gate.future;
          return const <Track>[];
        },
        saveArtwork: (Track track, String path) async {},
        cacheManager: cacheManager,
        fetchArtwork: (_) async => null,
      );

      service.scheduleOnConnectivityRestored();
      service.scheduleOnConnectivityRestored();
      service.scheduleOnConnectivityRestored();

      expect(service.isRunning, isTrue);
      gate.complete();
      await service.drainForTesting();
      expect(runs, 1);
    });

    test(
      'auto passes respect the minimum interval; manual passes do not',
      () async {
        var runs = 0;
        final ArtworkReloadService service = ArtworkReloadService(
          readTracks: () async {
            runs += 1;
            return const <Track>[];
          },
          saveArtwork: (Track track, String path) async {},
          cacheManager: cacheManager,
          fetchArtwork: (_) async => null,
        );
        service.setMinimumIntervalForTesting(Duration.zero);

        await service.runForTesting();
        service.scheduleOnConnectivityRestored();
        await service.drainForTesting();
        expect(runs, 2);

        // A non-zero interval blocks the next automatic pass…
        service.setMinimumIntervalForTesting(const Duration(minutes: 5));
        service.scheduleOnConnectivityRestored();
        await service.drainForTesting();
        expect(runs, 2);

        // …but a manual pass always goes through.
        service.schedule(reason: 'manual');
        await service.drainForTesting();
        expect(runs, 3);
      },
    );

    test('notifies same-path artwork availability after a recovery', () async {
      final String recoveredPath = '${temp.path}/same-path.jpg';
      var available = false;
      final ArtworkFileAvailability availability = ArtworkFileAvailability(
        fileExists: (_) async => available,
      );
      await availability.exists(recoveredPath);

      final ArtworkReloadService service = ArtworkReloadService(
        readTracks: () async => <Track>[
          _catalogTrack(id: 'same-path', artworkPath: recoveredPath),
        ],
        saveArtwork: (Track track, String path) async {},
        cacheManager: cacheManager,
        fileAvailability: availability,
        fetchArtwork: (_) async {
          available = true;
          return recoveredPath;
        },
      );

      await service.runForTesting();

      expect(availability.lastInvalidatedPath, recoveredPath);
      expect(await availability.exists(recoveredPath), isTrue);
    });
  });
}
