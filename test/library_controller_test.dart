import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:resonanse/core/utils/audio_metadata_service.dart';
import 'package:resonanse/core/utils/library_preferences_service.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/library/library_store.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';
import 'package:resonanse/features/library/models/track.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('boundedConcurrentMap', () {
    test('preserves input order while executing concurrently', () async {
      var active = 0;
      var peakActive = 0;

      final List<int> result = await boundedConcurrentMap<int, int>(
        <int>[1, 2, 3, 4, 5],
        maxConcurrent: 3,
        operation: (int item) async {
          active += 1;
          if (active > peakActive) peakActive = active;
          await Future<void>.delayed(Duration(milliseconds: (6 - item) * 2));
          active -= 1;
          return item * 10;
        },
      );

      expect(result, <int>[10, 20, 30, 40, 50]);
      expect(peakActive, 3);
    });

    test('cancellation stops scheduling and drains active work', () async {
      final Completer<void> bothStarted = Completer<void>();
      final Completer<void> release = Completer<void>();
      final List<int> started = <int>[];
      var keepGoing = true;

      final Future<List<int>> work = boundedConcurrentMap<int, int>(
        <int>[0, 1, 2, 3, 4],
        maxConcurrent: 2,
        shouldContinue: () => keepGoing,
        operation: (int item) async {
          started.add(item);
          if (started.length == 2) bothStarted.complete();
          await release.future;
          return item;
        },
      );

      await bothStarted.future;
      keepGoing = false;
      release.complete();

      expect(await work, <int>[0, 1]);
      expect(started, <int>[0, 1]);
    });
  });

  group('LibraryController', () {
    late LibraryController controller;
    late MemoryLibraryStore store;

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      store = MemoryLibraryStore();
      controller = LibraryController(
        accountId: 'test-account',
        libraryStore: store,
      );
    });

    test('initial state should be empty', () {
      expect(controller.tracks, isEmpty);
      expect(controller.playlists, isEmpty);
      expect(controller.isLoading, false);
      expect(controller.isInitialized, false);
      expect(controller.searchQuery, '');
    });

    test('local file fingerprint survives JSON round-trip', () {
      final Track restored = Track.fromJson(
        Track(
          id: 'fingerprinted',
          title: 'Track',
          artist: 'Artist',
          filePath: '/music/track.mp3',
          sourceFileSizeBytes: 12345,
          sourceModifiedAtMs: 987654321,
        ).toJson(),
      );

      expect(restored.sourceFileSizeBytes, 12345);
      expect(restored.sourceModifiedAtMs, 987654321);
    });

    test(
      'unchanged scan reuses metadata and changed file alone is reread',
      () async {
        final Directory root = await Directory.systemTemp.createTemp(
          'resonanse_scan_test_',
        );
        final Directory music = Directory('${root.path}/music')..createSync();
        final Directory documents = Directory('${root.path}/documents')
          ..createSync();
        final List<File> files = <File>[
          File('${music.path}/one.mp3')..writeAsBytesSync(<int>[1, 2, 3]),
          File('${music.path}/two.mp3')..writeAsBytesSync(<int>[4, 5, 6]),
          File('${music.path}/three.mp3')..writeAsBytesSync(<int>[7, 8, 9]),
        ];
        final Map<String, int> reads = <String, int>{};
        var activeReaders = 0;
        var peakReaders = 0;
        final LibraryController scanController = LibraryController(
          accountId: 'scan-account',
          scanPermissionRequest: () async => true,
          musicPathsProvider: () => <String>[music.path, music.path],
          documentsDirectoryProvider: () async => documents,
          metadataConcurrency: 3,
          metadataReader: (String path) async {
            reads.update(path, (int count) => count + 1, ifAbsent: () => 1);
            activeReaders += 1;
            if (activeReaders > peakReaders) peakReaders = activeReaders;
            await Future<void>.delayed(const Duration(milliseconds: 10));
            activeReaders -= 1;
            return AudioMetadata(
              title: File(path).uri.pathSegments.last,
              artist: 'Test artist',
              durationMs: 42000,
            );
          },
        );

        try {
          await scanController.scanLocalMusic();
          expect(scanController.tracks, hasLength(3));
          expect(reads.values.fold<int>(0, (int a, int b) => a + b), 3);
          expect(peakReaders, greaterThan(1));
          expect(
            scanController.tracks.every(
              (Track track) =>
                  track.sourceFileSizeBytes != null &&
                  track.sourceModifiedAtMs != null &&
                  track.duration == const Duration(seconds: 42),
            ),
            isTrue,
          );

          await scanController.scanLocalMusic();
          expect(reads.values.fold<int>(0, (int a, int b) => a + b), 3);

          final File changed = files[1];
          changed.writeAsBytesSync(<int>[4, 5, 6, 7]);
          changed.setLastModifiedSync(
            changed.lastModifiedSync().add(const Duration(seconds: 2)),
          );
          await scanController.scanLocalMusic();

          final MapEntry<String, int> changedReads = reads.entries.singleWhere(
            (MapEntry<String, int> entry) =>
                normalizeLocalTrackPath(entry.key) ==
                normalizeLocalTrackPath(changed.path),
          );
          expect(changedReads.value, 2);
          expect(reads.values.fold<int>(0, (int a, int b) => a + b), 4);
        } finally {
          scanController.dispose();
          await root.delete(recursive: true);
        }
      },
    );

    test('cancelled scan does not publish a partial library', () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'resonanse_cancel_scan_test_',
      );
      final Directory music = Directory('${root.path}/music')..createSync();
      final Directory documents = Directory('${root.path}/documents')
        ..createSync();
      for (var index = 0; index < 5; index++) {
        File('${music.path}/$index.mp3').writeAsBytesSync(<int>[index + 1]);
      }
      final Completer<void> bothStarted = Completer<void>();
      final Completer<void> release = Completer<void>();
      var started = 0;
      final LibraryController scanController = LibraryController(
        accountId: 'cancel-account',
        scanPermissionRequest: () async => true,
        musicPathsProvider: () => <String>[music.path],
        documentsDirectoryProvider: () async => documents,
        metadataConcurrency: 2,
        metadataReader: (String path) async {
          started += 1;
          if (started == 2) bothStarted.complete();
          await release.future;
          return const AudioMetadata(title: 'Partial');
        },
      );
      scanController.addTracks(<Track>[
        Track(
          id: 'original',
          title: 'Original',
          artist: 'Artist',
          filePath: '/known/original.mp3',
        ),
      ]);

      try {
        final Future<void> scan = scanController.scanLocalMusic();
        await bothStarted.future;
        scanController.cancelScan();
        release.complete();
        await scan;

        expect(started, 2);
        expect(scanController.tracks.map((Track track) => track.id), <String>[
          'original',
        ]);
        expect(scanController.lastError, 'Сканирование остановлено');
        expect(scanController.isLoading, isFalse);
      } finally {
        scanController.dispose();
        if (!release.isCompleted) release.complete();
        await root.delete(recursive: true);
      }
    });

    test('large scans keep progress notifications bounded', () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'resonanse_progress_scan_test_',
      );
      final Directory music = Directory('${root.path}/music')..createSync();
      final Directory documents = Directory('${root.path}/documents')
        ..createSync();
      for (var index = 0; index < 120; index++) {
        File('${music.path}/$index.mp3').writeAsBytesSync(<int>[index + 1]);
      }
      var notifications = 0;
      final LibraryController scanController = LibraryController(
        accountId: 'progress-account',
        scanPermissionRequest: () async => true,
        musicPathsProvider: () => <String>[music.path],
        documentsDirectoryProvider: () async => documents,
        metadataConcurrency: 4,
        metadataReader: (String path) async =>
            const AudioMetadata(title: 'Track'),
      )..addListener(() => notifications += 1);

      try {
        await scanController.scanLocalMusic();

        expect(scanController.tracks, hasLength(120));
        expect(notifications, lessThan(15));
      } finally {
        scanController.dispose();
        await root.delete(recursive: true);
      }
    });

    test(
      'filesystem entry budget stops traversal and preserves snapshot',
      () async {
        final Directory root = await Directory.systemTemp.createTemp(
          'resonanse_entry_budget_scan_test_',
        );
        final Directory music = Directory('${root.path}/music')..createSync();
        final Directory documents = Directory('${root.path}/documents')
          ..createSync();
        for (var index = 0; index < 20; index += 1) {
          File('${music.path}/entry_$index.txt').writeAsStringSync('not audio');
        }
        final LibraryController scanController =
            LibraryController(
              accountId: 'entry-budget-account',
              scanPermissionRequest: () async => true,
              musicPathsProvider: () => <String>[music.path],
              documentsDirectoryProvider: () async => documents,
              maxTraversalEntries: 3,
              metadataReader: (String path) async =>
                  const AudioMetadata(title: 'Unexpected'),
            )..addTracks(<Track>[
              Track(
                id: 'existing',
                title: 'Existing',
                artist: 'Artist',
                filePath: '/known/existing.mp3',
              ),
            ]);

        try {
          await scanController.scanLocalMusic();

          expect(scanController.tracks.map((Track track) => track.id), <String>[
            'existing',
          ]);
          expect(scanController.lastError, contains('3 элементов'));
        } finally {
          scanController.dispose();
          await root.delete(recursive: true);
        }
      },
    );

    test('filesystem time budget stops before metadata work', () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'resonanse_time_budget_scan_test_',
      );
      final Directory music = Directory('${root.path}/music')..createSync();
      final Directory documents = Directory('${root.path}/documents')
        ..createSync();
      File('${music.path}/track.mp3').writeAsBytesSync(<int>[1, 2, 3]);
      var metadataReads = 0;
      final LibraryController scanController = LibraryController(
        accountId: 'time-budget-account',
        scanPermissionRequest: () async => true,
        musicPathsProvider: () => <String>[music.path],
        documentsDirectoryProvider: () async => documents,
        maxTraversalDuration: Duration.zero,
        metadataReader: (String path) async {
          metadataReads += 1;
          return const AudioMetadata(title: 'Unexpected');
        },
      );

      try {
        await scanController.scanLocalMusic();

        expect(metadataReads, 0);
        expect(scanController.lastError, contains('лимиту времени'));
      } finally {
        scanController.dispose();
        await root.delete(recursive: true);
      }
    });

    test('default Android scan scope excludes privacy-sensitive folders', () {
      expect(androidDefaultMusicScanPaths, const <String>[
        '/storage/emulated/0/Music',
        '/storage/emulated/0/Download',
        '/storage/emulated/0/Downloads',
      ]);
      final String scanScope = androidDefaultMusicScanPaths.join('\n');
      expect(scanScope, isNot(contains('/DCIM')));
      expect(scanScope, isNot(contains('/Alarms')));
      expect(scanScope, isNot(contains('/Notifications')));
      expect(scanScope, isNot(contains('/Ringtones')));
    });

    test('basename parsing accepts Android and Windows path separators', () {
      expect(
        crossPlatformBasenameWithoutExtension(
          '/storage/emulated/0/Music/Artist - Song.mp3',
        ),
        'Artist - Song',
      );
      expect(
        crossPlatformBasenameWithoutExtension(
          r'C:\Users\listener\Music\Artist - Song.flac',
        ),
        'Artist - Song',
      );
      expect(crossPlatformBasename(r'C:\Users\listener\Music'), 'Music');
    });

    test('local track id depends on canonical path, not mutable metadata', () {
      final String first = stableLocalTrackId(
        r'C:\Music\Artist\Song.mp3',
        caseInsensitive: true,
      );
      final String afterTagEdit = stableLocalTrackId(
        'c:/music/artist/song.mp3',
        caseInsensitive: true,
      );

      expect(first, afterTagEdit);
      expect(first, startsWith('local_v2_'));
    });

    test('playlist references migrate and deduplicate old local ids', () {
      final Playlist playlist = Playlist(
        id: 'playlist',
        name: 'Favorites',
        trackIds: <String>['old-id', 'new-id', 'other-id'],
      );

      migratePlaylistTrackIds(
        <Playlist>[playlist],
        <String, String>{'old-id': 'new-id'},
      );

      expect(playlist.trackIds, <String>['new-id', 'other-id']);
    });

    test('initialize exposes when the saved library is ready', () async {
      final Future<void> initialization = controller.initialize();

      expect(controller.isInitialized, isFalse);
      await initialization;
      expect(controller.isInitialized, isTrue);
    });

    test('modern Android audio permission is sufficient', () async {
      var legacyRequests = 0;
      final AudioPermissionResult result = await requestAndroidAudioPermission(
        requestModernAudio: () async => PermissionStatus.granted,
        requestLegacyStorage: () async {
          legacyRequests++;
          return PermissionStatus.denied;
        },
      );

      expect(result.granted, isTrue);
      expect(result.permanentlyDenied, isFalse);
      expect(legacyRequests, 0);
    });

    test(
      'legacy Android storage permission is used before Android 13',
      () async {
        var legacyRequests = 0;
        final AudioPermissionResult result =
            await requestAndroidAudioPermission(
              requestModernAudio: () async => PermissionStatus.denied,
              requestLegacyStorage: () async {
                legacyRequests++;
                return PermissionStatus.granted;
              },
            );

        expect(result.granted, isTrue);
        expect(result.permanentlyDenied, isFalse);
        expect(legacyRequests, 1);
      },
    );

    test(
      'Android audio permission fails when both variants are denied',
      () async {
        final AudioPermissionResult result =
            await requestAndroidAudioPermission(
              requestModernAudio: () async => PermissionStatus.denied,
              requestLegacyStorage: () async => PermissionStatus.denied,
            );

        expect(result.granted, isFalse);
        expect(result.permanentlyDenied, isFalse);
      },
    );

    test(
      'Android permanent denial is distinguished from a normal denial',
      () async {
        final AudioPermissionResult result =
            await requestAndroidAudioPermission(
              requestModernAudio: () async =>
                  PermissionStatus.permanentlyDenied,
              requestLegacyStorage: () async => PermissionStatus.denied,
            );

        expect(result.granted, isFalse);
        expect(result.permanentlyDenied, isTrue);
      },
    );

    test('permanent denial exposes an app-settings recovery action', () async {
      var settingsCalls = 0;
      final LibraryController permissionController = LibraryController(
        accountId: 'permission-account',
        audioPermissionRequest: () async => const AudioPermissionResult(
          granted: false,
          permanentlyDenied: true,
        ),
        appSettingsOpener: () async {
          settingsCalls += 1;
          return true;
        },
      );
      addTearDown(permissionController.dispose);

      expect(await permissionController.requestPermissions(), isFalse);
      expect(permissionController.audioPermissionPermanentlyDenied, isTrue);
      expect(await permissionController.openAudioPermissionSettings(), isTrue);
      expect(settingsCalls, 1);
    });

    test('setSearchQuery should update search query', () {
      controller.setSearchQuery('test');
      expect(controller.searchQuery, 'test');
    });

    test('filteredTracks should return all tracks when query is empty', () {
      controller.addTracks([
        Track(
          id: '1',
          title: 'Song One',
          artist: 'Artist A',
          filePath: '/path/1.mp3',
        ),
        Track(
          id: '2',
          title: 'Song Two',
          artist: 'Artist B',
          filePath: '/path/2.mp3',
        ),
      ]);

      expect(controller.filteredTracks.length, 2);
    });

    test('filteredTracks should filter by title', () {
      controller.addTracks([
        Track(
          id: '1',
          title: 'Rock Song',
          artist: 'Artist A',
          filePath: '/path/1.mp3',
        ),
        Track(
          id: '2',
          title: 'Jazz Song',
          artist: 'Artist B',
          filePath: '/path/2.mp3',
        ),
      ]);

      controller.setSearchQuery('rock');
      expect(controller.filteredTracks.length, 1);
      expect(controller.filteredTracks.first.title, 'Rock Song');
    });

    test('filteredTracks should filter by artist', () {
      controller.addTracks([
        Track(
          id: '1',
          title: 'Song One',
          artist: 'Beatles',
          filePath: '/path/1.mp3',
        ),
        Track(
          id: '2',
          title: 'Song Two',
          artist: 'Queen',
          filePath: '/path/2.mp3',
        ),
      ]);

      controller.setSearchQuery('beatles');
      expect(controller.filteredTracks.length, 1);
      expect(controller.filteredTracks.first.artist, 'Beatles');
    });

    test('toggleLike should toggle track like status', () {
      final track = Track(
        id: '1',
        title: 'Test Song',
        artist: 'Test Artist',
        filePath: '/path/1.mp3',
      );
      controller.addTracks([track]);

      expect(track.isLiked, false);

      controller.toggleLike('1');
      expect(track.isLiked, true);

      controller.toggleLike('1');
      expect(track.isLiked, false);
    });

    test('likedTracks should return only liked tracks', () {
      final track1 = Track(
        id: '1',
        title: 'Song One',
        artist: 'Artist A',
        filePath: '/path/1.mp3',
      )..isLiked = true;

      final track2 = Track(
        id: '2',
        title: 'Song Two',
        artist: 'Artist B',
        filePath: '/path/2.mp3',
      );

      controller.tracks.addAll([track1, track2]);

      expect(controller.likedTracks.length, 1);
      expect(controller.likedTracks.first.id, '1');
    });

    test('library count is a unique union of device and liked tracks', () {
      controller.addTracks(<Track>[
        Track(
          id: 'local-liked',
          title: 'Local liked',
          artist: 'Artist',
          filePath: '/music/local-liked.mp3',
          isLiked: true,
        ),
        Track(
          id: 'soundcloud_recent',
          catalogId: 'soundcloud_recent',
          title: 'Recent only',
          artist: 'Artist',
          filePath: '',
          isLocal: false,
          lastPlayed: DateTime(2026),
        ),
        Track(
          id: 'soundcloud_favorite',
          catalogId: 'soundcloud_favorite',
          title: 'Remote favorite',
          artist: 'Artist',
          filePath: '',
          isLocal: false,
          isLiked: true,
        ),
      ]);

      expect(controller.uniqueLibraryTrackCount, 2);
    });

    test(
      'catalog favorite remains addressable after the queue is cleared',
      () async {
        await controller.rememberCatalogTrack(
          const CatalogTrack(
            id: 'soundcloud_99',
            provider: 'soundcloud',
            title: 'Catalog track',
            artist: 'Artist',
            storageState: 'remote',
            sourceUrl: 'https://soundcloud.com/artist/catalog-track',
          ),
        );
        expect(
          controller.trackById('soundcloud_99')?.sourceUrl,
          'https://soundcloud.com/artist/catalog-track',
        );
        controller.setCurrentPlaylist(controller.tracks, 'soundcloud_99');
        controller.clearCurrentPlaylist();

        final Track? remembered = controller.trackById('soundcloud_99');
        expect(remembered, isNotNull);
        await controller.toggleLike(remembered!.id);
        expect(controller.trackById('soundcloud_99')?.isLiked, isTrue);
      },
    );

    test('catalog search results are persisted in discovery order', () async {
      final List<Track> remembered = await controller
          .rememberCatalogTracks(const <CatalogTrack>[
            CatalogTrack(
              id: 'soundcloud_3',
              provider: 'soundcloud',
              title: 'Third',
              artist: 'Artist',
              storageState: 'remote',
            ),
            CatalogTrack(
              id: 'soundcloud_1',
              provider: 'soundcloud',
              title: 'First',
              artist: 'Artist',
              storageState: 'remote',
            ),
            CatalogTrack(
              id: 'soundcloud_2',
              provider: 'soundcloud',
              title: 'Second',
              artist: 'Artist',
              storageState: 'remote',
            ),
          ]);

      expect(remembered.map((Track track) => track.id), <String>[
        'soundcloud_3',
        'soundcloud_1',
        'soundcloud_2',
      ]);
      final LibraryAccountData stored = await store.loadAccount('test-account');
      expect(stored.tracks.map((Track track) => track.id), <String>[
        'soundcloud_3',
        'soundcloud_1',
        'soundcloud_2',
      ]);
      expect(
        remembered.every((Track track) => track.lastPlayed == null),
        isTrue,
      );
    });

    test('downloaded catalog file replaces the matching queue entry', () async {
      await controller.rememberCatalogTrack(
        const CatalogTrack(
          id: 'soundcloud_55',
          provider: 'soundcloud',
          title: 'Offline',
          artist: 'Artist',
          storageState: 'remote',
          sourceUrl: 'https://soundcloud.com/artist/offline',
        ),
        markPlayed: false,
      );
      controller.setCurrentPlaylist(controller.tracks, 'soundcloud_55');

      await controller.rememberDownloadedCatalogTrack(
        const CatalogTrack(
          id: 'soundcloud_55',
          provider: 'soundcloud',
          title: 'Offline',
          artist: 'Artist',
          storageState: 'remote',
          sourceUrl: 'https://soundcloud.com/artist/offline',
        ),
        filePath: '/private/cache/offline.mp3',
      );

      expect(controller.trackById('soundcloud_55')?.isDownloaded, isTrue);
      expect(controller.currentTrack?.isDownloaded, isTrue);
      expect(controller.currentTrack?.filePath, '/private/cache/offline.mp3');
    });

    test(
      'missing catalog cache marker is cleared without losing user state',
      () async {
        controller.addTracks(<Track>[
          Track(
            id: 'soundcloud_missing',
            catalogId: 'soundcloud_missing',
            title: 'Missing cache',
            artist: 'Artist',
            filePath: '/private/cache/missing.mp3',
            isLocal: false,
            isDownloaded: true,
            isLiked: true,
            sourceUrl: 'https://soundcloud.com/artist/missing',
          ),
        ]);
        controller.setCurrentPlaylist(controller.tracks, 'soundcloud_missing');

        await controller.clearMissingDownloadedCatalogTrack(
          'soundcloud_missing',
        );

        final Track repaired = controller.trackById('soundcloud_missing')!;
        expect(repaired.isDownloaded, isFalse);
        expect(repaired.filePath, isEmpty);
        expect(repaired.isLiked, isTrue);
        expect(repaired.sourceUrl, 'https://soundcloud.com/artist/missing');
        expect(controller.currentTrack?.isDownloaded, isFalse);
      },
    );

    test('downloadedTracks contains only explicitly cached server tracks', () {
      final Track serverCatalogTrack = Track(
        id: 'server',
        title: 'Server catalog',
        artist: 'Artist',
        filePath: '/cache/server.mp3',
        isLocal: false,
      );
      final Track cachedTrack = Track(
        id: 'cached',
        title: 'Cached track',
        artist: 'Artist',
        filePath: '/cache/cached.mp3',
        isLocal: false,
        isDownloaded: true,
      );
      controller.addTracks([serverCatalogTrack, cachedTrack]);

      expect(controller.downloadedTracks.map((Track t) => t.id), <String>[
        'cached',
      ]);
    });

    test(
      'server storage is not confused with an Android offline file',
      () async {
        await controller.rememberCatalogTrack(
          const CatalogTrack(
            id: 'soundcloud_42',
            provider: 'soundcloud',
            title: 'Server track',
            artist: 'Artist',
            storageState: 'stored',
            playbackUrl: 'https://example.test/temporary-url',
          ),
        );

        final Track remembered = controller.tracks.single;
        expect(remembered.catalogId, 'soundcloud_42');
        expect(remembered.isStoredOnServer, isTrue);
        expect(remembered.isDownloaded, isFalse);
        expect(remembered.filePath, isEmpty);
        expect(controller.downloadedTracks, isEmpty);
      },
    );

    test(
      'catalog hydration preserves local tracks and server play history',
      () async {
        final DateTime playedAt = DateTime.now().subtract(
          const Duration(minutes: 2),
        );
        controller.addTracks(<Track>[
          Track(
            id: 'local',
            title: 'Local',
            artist: 'Artist',
            filePath: '/music/local.mp3',
          ),
          Track(
            id: 'soundcloud_7',
            catalogId: 'soundcloud_7',
            title: 'Old title',
            artist: 'Artist',
            filePath: '',
            isLocal: false,
            lastPlayed: playedAt,
          ),
        ]);

        await controller.hydrateCatalogTracks(<CatalogTrack>[
          const CatalogTrack(
            id: 'soundcloud_7',
            provider: 'soundcloud',
            title: 'Fresh title',
            artist: 'Artist',
            storageState: 'stored',
          ),
        ]);

        expect(
          controller.tracks.map((Track track) => track.id),
          contains('local'),
        );
        final Track catalog = controller.tracks.firstWhere(
          (Track track) => track.id == 'soundcloud_7',
        );
        expect(catalog.title, 'Fresh title');
        expect(catalog.lastPlayed, playedAt);
      },
    );

    test('catalog hydration preserves a local-only favorite', () async {
      controller.addTracks(<Track>[
        Track(
          id: 'soundcloud_local_favorite',
          catalogId: 'soundcloud_local_favorite',
          title: 'Favorite',
          artist: 'Artist',
          filePath: '',
          isLocal: false,
          isLiked: true,
        ),
      ]);

      await controller.hydrateCatalogTracks(const <CatalogTrack>[]);

      expect(
        controller.trackById('soundcloud_local_favorite')?.isLiked,
        isTrue,
      );
    });

    test('catalog hydration preserves an unplayed direct discovery', () async {
      await controller.rememberCatalogTrack(
        const CatalogTrack(
          id: 'soundcloud_direct',
          provider: 'soundcloud',
          title: 'Direct discovery',
          artist: 'Artist',
          storageState: 'remote',
          sourceUrl: 'https://soundcloud.com/artist/direct',
        ),
        markPlayed: false,
      );

      await controller.hydrateCatalogTracks(const <CatalogTrack>[]);

      expect(controller.trackById('soundcloud_direct'), isNotNull);
    });

    test('corrupt primary snapshot falls back to the valid backup', () async {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final Track backedUp = Track(
        id: 'from_backup',
        title: 'Recovered track',
        artist: 'Artist',
        filePath: '/music/recovered.mp3',
      );
      await prefs.setString('library_snapshot_v1', '{broken json');
      await prefs.setString(
        'library_snapshot_v1_backup',
        '{"version":1,"tracks":[${jsonEncode(backedUp.toJson())}],"playlists":[]}',
      );

      await controller.initialize();

      expect(controller.trackById('from_backup')?.title, 'Recovered track');
      expect(prefs.containsKey('library_snapshot_v1'), isFalse);
      expect(prefs.containsKey('library_snapshot_v1_backup'), isFalse);
      final LibraryAccountData migrated = await store.loadAccount(
        'test-account',
      );
      expect(migrated.tracks.single.title, 'Recovered track');
    });

    test(
      'like and play update one track instead of replacing account',
      () async {
        await controller.initialize();
        controller.addTracks(<Track>[
          Track(
            id: 'incremental',
            title: 'Incremental',
            artist: 'Artist',
            filePath: '/music/incremental.mp3',
          ),
        ]);

        await controller.toggleLike('incremental');
        await controller.markAsPlayed('incremental');

        expect(store.trackUpserts, 2);
        expect(store.playlistUpserts, 0);
        expect(store.accountReplacements, 0);
        final LibraryAccountData saved = await store.loadAccount(
          'test-account',
        );
        expect(saved.tracks.single.isLiked, isTrue);
        expect(saved.tracks.single.lastPlayed, isNotNull);
      },
    );

    test('shared store persists data between controller instances', () async {
      await controller.initialize();
      controller.addTracks(<Track>[
        Track(
          id: 'persistent',
          title: 'Persistent',
          artist: 'Artist',
          filePath: '/music/persistent.mp3',
        ),
      ]);
      await controller.toggleLike('persistent');
      await controller.createPlaylist('Persistent playlist');

      final LibraryController restored = LibraryController(
        accountId: 'test-account',
        libraryStore: store,
      );
      await restored.initialize();

      expect(restored.trackById('persistent')?.isLiked, isTrue);
      expect(restored.playlists.single.name, 'Persistent playlist');
      restored.dispose();
    });

    test('account deletion waits for queued writes before deleting', () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'resonanse_delete_queue_test_',
      );
      final _BlockingTrackWriteStore blockingStore = _BlockingTrackWriteStore();
      final LibraryController queuedController = LibraryController(
        accountId: 'queued-account',
        libraryStore: blockingStore,
        documentsDirectoryProvider: () async => root,
        artworkCacheClearer: () async {},
      );
      try {
        await queuedController.initialize();
        queuedController.addTracks(<Track>[
          Track(
            id: 'queued-track',
            title: 'Queued',
            artist: 'Artist',
            filePath: '/music/queued.mp3',
          ),
        ]);
        final Future<void> write = queuedController.toggleLike('queued-track');
        await blockingStore.writeStarted.future;
        final Future<void> deletion = queuedController.deleteAccountData(
          'queued-account',
        );
        blockingStore.releaseWrite.complete();
        await Future.wait(<Future<void>>[write, deletion]);

        expect(
          (await blockingStore.loadAccount('queued-account')).exists,
          isFalse,
        );
        await queuedController.switchAccount('queued-account');
        expect(queuedController.tracks, isEmpty);
      } finally {
        if (!blockingStore.releaseWrite.isCompleted) {
          blockingStore.releaseWrite.complete();
        }
        queuedController.dispose();
        await root.delete(recursive: true);
      }
    });

    test('account switch isolates tracks, favorites and playlists', () async {
      await controller.switchAccount('account-a');
      controller.addTracks(<Track>[
        Track(
          id: 'a-track',
          title: 'Only A',
          artist: 'Artist A',
          filePath: '/music/a.mp3',
        ),
      ]);
      await controller.toggleLike('a-track');
      await controller.createPlaylist('A playlist');

      await controller.switchAccount(null);
      expect(controller.tracks, isEmpty);
      expect(controller.playlists, isEmpty);
      expect(controller.accountId, isNull);

      await controller.switchAccount('account-b');
      expect(controller.tracks, isEmpty);
      expect(controller.playlists, isEmpty);
      controller.addTracks(<Track>[
        Track(
          id: 'b-track',
          title: 'Only B',
          artist: 'Artist B',
          filePath: '/music/b.mp3',
        ),
      ]);
      await controller.toggleLike('b-track');

      await controller.switchAccount('account-a');
      expect(controller.tracks.map((Track track) => track.id), <String>[
        'a-track',
      ]);
      expect(controller.trackById('a-track')?.isLiked, isTrue);
      expect(controller.playlists.single.name, 'A playlist');

      await controller.switchAccount('account-b');
      expect(controller.tracks.map((Track track) => track.id), <String>[
        'b-track',
      ]);
      expect(controller.trackById('a-track'), isNull);
    });

    test('deleting an account wipes its durable library namespace', () async {
      const String deletedAccount = 'account-to-delete';
      var cacheClears = 0;
      final MemoryLibraryStore deletingStore = MemoryLibraryStore();
      final LibraryController deletingController = LibraryController(
        accountId: 'test-account',
        artworkCacheClearer: () async => cacheClears += 1,
        libraryStore: deletingStore,
      );
      await deletingController.switchAccount(deletedAccount);
      deletingController.addTracks(<Track>[
        Track(
          id: 'private-track',
          title: 'Private',
          artist: 'Artist',
          filePath: '/music/private.mp3',
        ),
      ]);
      await deletingController.toggleLike('private-track');
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      expect((await deletingStore.loadAccount(deletedAccount)).exists, isTrue);

      await deletingController.deleteAccountData(deletedAccount);

      expect(deletingController.accountId, isNull);
      expect(deletingController.tracks, isEmpty);
      expect(cacheClears, 1);
      expect(
        prefs.containsKey(librarySnapshotKeyForAccount(deletedAccount)),
        isFalse,
      );
      expect(
        prefs.containsKey(libraryBackupKeyForAccount(deletedAccount)),
        isFalse,
      );
      expect((await deletingStore.loadAccount(deletedAccount)).exists, isFalse);
      await deletingController.switchAccount(deletedAccount);
      expect(deletingController.tracks, isEmpty);
      deletingController.dispose();
    });

    test('markAsPlayed should update lastPlayed timestamp', () {
      final track = Track(
        id: '1',
        title: 'Test Song',
        artist: 'Test Artist',
        filePath: '/path/1.mp3',
      );
      controller.addTracks([track]);

      expect(track.lastPlayed, isNull);

      controller.markAsPlayed('1');
      expect(track.lastPlayed, isNotNull);
    });

    test('recentlyPlayed should return tracks sorted by lastPlayed', () {
      final now = DateTime.now();
      final track1 = Track(
        id: '1',
        title: 'Song One',
        artist: 'Artist A',
        filePath: '/path/1.mp3',
        isLocal: false,
      )..lastPlayed = now.subtract(const Duration(hours: 2));

      final track2 = Track(
        id: '2',
        title: 'Song Two',
        artist: 'Artist B',
        filePath: '/path/2.mp3',
        isLocal: false,
      )..lastPlayed = now.subtract(const Duration(hours: 1));

      final track3 = Track(
        id: '3',
        title: 'Song Three',
        artist: 'Artist C',
        filePath: '/path/3.mp3',
        isLocal: false,
      );

      controller.addTracks([track1, track2, track3]);

      final recent = controller.recentlyPlayed;
      expect(recent.length, 2);
      expect(recent.first.id, '2'); // Самый недавний
      expect(recent.last.id, '1');
    });

    test('recentlyPlayed excludes device tracks by default', () {
      final now = DateTime.now();
      final localTrack = Track(
        id: 'local1',
        title: 'Local Song',
        artist: 'Local Artist',
        filePath: '/local/path.mp3',
        isLocal: true,
      )..lastPlayed = now.subtract(const Duration(hours: 1));

      final serverTrack = Track(
        id: 'server1',
        title: 'Server Song',
        artist: 'Server Artist',
        filePath: '/server/path.mp3',
        isLocal: false,
      )..lastPlayed = now.subtract(const Duration(hours: 2));

      controller.addTracks([localTrack, serverTrack]);

      final List<Track> recent = controller.recentlyPlayed;
      expect(recent.map((Track t) => t.id), <String>['server1']);
    });

    test(
      'recentlyPlayed includes device tracks when the preference allows',
      () async {
        final LibraryPreferencesService preferences =
            LibraryPreferencesService();
        final LibraryController preferencesController = LibraryController(
          accountId: 'preferences-account',
          libraryStore: MemoryLibraryStore(),
          libraryPreferences: preferences,
        );
        addTearDown(preferencesController.dispose);

        final now = DateTime.now();
        final localTrack = Track(
          id: 'local1',
          title: 'Local Song',
          artist: 'Local Artist',
          filePath: '/local/path.mp3',
          isLocal: true,
        )..lastPlayed = now.subtract(const Duration(hours: 1));

        final serverTrack = Track(
          id: 'server1',
          title: 'Server Song',
          artist: 'Server Artist',
          filePath: '/server/path.mp3',
          isLocal: false,
        )..lastPlayed = now.subtract(const Duration(hours: 2));

        preferencesController.addTracks([localTrack, serverTrack]);
        expect(
          preferencesController.recentlyPlayed.map((Track t) => t.id),
          <String>['server1'],
        );

        await preferences.setDeviceTracksInRecent(true);

        expect(
          preferencesController.recentlyPlayed.map((Track t) => t.id),
          <String>['local1', 'server1'],
        );
      },
    );

    test(
      'setTrackArtworkPath repaints even when the path is unchanged',
      () async {
        final Track track = Track(
          id: 'cover1',
          title: 'Song',
          artist: 'Artist',
          filePath: '/path/1.mp3',
          artworkPath: '/cache/cover.jpg',
          catalogId: 'soundcloud/1',
          isLocal: false,
        );
        controller.addTracks([track]);

        var notifications = 0;
        controller.addListener(() => notifications += 1);

        await controller.setTrackArtworkPath('cover1', '/cache/cover.jpg');

        // A re-download lands at the same deterministic cache path. The file may
        // only now exist on disk, so the library must still repaint.
        expect(notifications, 1);
      },
    );

    test('setCurrentPlaylist should set playlist and track index', () {
      final int initialRevision = controller.playlistRevision;
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
        Track(id: '3', title: 'Song 3', artist: 'Artist', filePath: '/3.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '2');

      expect(controller.currentPlaylist.length, 3);
      expect(controller.currentTrackIndex, 1);
      expect(controller.currentTrack?.id, '2');
      expect(controller.playlistRevision, initialRevision + 1);
      tracks.clear();
      expect(controller.currentPlaylist, hasLength(3));
      expect(
        () => controller.currentPlaylist.add(
          Track(id: '4', title: 'Song 4', artist: 'Artist', filePath: '/4.mp3'),
        ),
        throwsUnsupportedError,
      );
    });

    test('getNextTrack should return next track in playlist', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
        Track(id: '3', title: 'Song 3', artist: 'Artist', filePath: '/3.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '1');

      final next = controller.getNextTrack();
      expect(next?.id, '2');
      expect(controller.currentTrackIndex, 1);
    });

    test('getNextTrack should loop to first track at end', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '2');

      final next = controller.getNextTrack();
      expect(next?.id, '1');
      expect(controller.currentTrackIndex, 0);
    });

    test('getPreviousTrack should return previous track in playlist', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
        Track(id: '3', title: 'Song 3', artist: 'Artist', filePath: '/3.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '2');

      final prev = controller.getPreviousTrack();
      expect(prev?.id, '1');
      expect(controller.currentTrackIndex, 0);
    });

    test('getPreviousTrack should loop to last track at beginning', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '1');

      final prev = controller.getPreviousTrack();
      expect(prev?.id, '2');
      expect(controller.currentTrackIndex, 1);
    });

    test('hasNext should return true when not at end', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '1');
      expect(controller.hasNext, true);
    });

    test('hasNext should return false when at end', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '2');
      expect(controller.hasNext, false);
    });

    test('hasPrevious should return true when not at beginning', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '2');
      expect(controller.hasPrevious, true);
    });

    test('hasPrevious should return false when at beginning', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '1');
      expect(controller.hasPrevious, false);
    });

    test('clearCurrentPlaylist should clear playlist', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '1');
      expect(controller.currentPlaylist.isNotEmpty, true);

      controller.clearCurrentPlaylist();
      expect(controller.currentPlaylist.isEmpty, true);
      expect(controller.currentTrackIndex, -1);
      expect(controller.currentTrack, isNull);
    });
  });
}

class _BlockingTrackWriteStore implements LibraryStore {
  final MemoryLibraryStore _delegate = MemoryLibraryStore();
  final Completer<void> writeStarted = Completer<void>();
  final Completer<void> releaseWrite = Completer<void>();

  @override
  Future<void> deleteAccount(String accountId) =>
      _delegate.deleteAccount(accountId);

  @override
  Future<void> ensureAccount(String accountId) =>
      _delegate.ensureAccount(accountId);

  @override
  Future<LibraryAccountData> loadAccount(String accountId) =>
      _delegate.loadAccount(accountId);

  @override
  Future<void> replaceAccount(
    String accountId,
    List<Track> tracks,
    List<Playlist> playlists,
  ) => _delegate.replaceAccount(accountId, tracks, playlists);

  @override
  Future<void> upsertPlaylist(String accountId, Playlist playlist) =>
      _delegate.upsertPlaylist(accountId, playlist);

  @override
  Future<void> upsertTrack(String accountId, Track track) async {
    if (!writeStarted.isCompleted) writeStarted.complete();
    await releaseWrite.future;
    await _delegate.upsertTrack(accountId, track);
  }

  @override
  Future<void> upsertTracks(String accountId, List<Track> tracks) async {
    if (!writeStarted.isCompleted) writeStarted.complete();
    await releaseWrite.future;
    await _delegate.upsertTracks(accountId, tracks);
  }
}
