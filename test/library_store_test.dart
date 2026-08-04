import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/library/library_store.dart';
import 'package:resonanse/features/library/models/track.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(sqfliteFfiInit);

  test('SQLite store round-trips and isolates account-scoped data', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'resonanse_library_store_test_',
    );
    final String databasePath = '${root.path}/library.sqlite3';
    final SqliteLibraryStore store = SqliteLibraryStore(
      factory: databaseFactoryFfi,
      databasePath: databasePath,
    );
    try {
      final Track first = Track(
        id: 'first',
        title: 'First',
        artist: 'Artist',
        filePath: '/music/first.mp3',
        album: 'Album',
        duration: const Duration(seconds: 42),
        artworkPath: '/art/first.jpg',
        isLiked: true,
        lastPlayed: DateTime.utc(2026, 8, 3),
        sourceFileSizeBytes: 123,
        sourceModifiedAtMs: 456,
      );
      final Track second = Track(
        id: 'second',
        title: 'Second',
        artist: 'Artist',
        filePath: '',
        artworkUrl: 'https://example.test/art.jpg',
        catalogId: 'soundcloud_2',
        isLocal: false,
        isStoredOnServer: true,
      );
      final Playlist playlist = Playlist(
        id: 'playlist',
        name: 'Ordered',
        trackIds: <String>['second', 'first'],
        createdAt: DateTime.utc(2026, 8, 2),
      );

      await store.replaceAccount(
        'account-a',
        <Track>[first, second],
        <Playlist>[playlist],
      );
      await store.replaceAccount('account-b', <Track>[
        Track(
          id: 'private-b',
          title: 'Only B',
          artist: 'Artist B',
          filePath: '/music/b.mp3',
        ),
      ], <Playlist>[]);

      final LibraryAccountData accountA = await store.loadAccount('account-a');
      expect(accountA.exists, isTrue);
      expect(accountA.tracks.map((Track track) => track.id), <String>[
        'first',
        'second',
      ]);
      expect(accountA.tracks.first.duration, const Duration(seconds: 42));
      expect(accountA.tracks.first.sourceFileSizeBytes, 123);
      expect(accountA.tracks.last.isStoredOnServer, isTrue);
      expect(accountA.playlists.single.trackIds, <String>['second', 'first']);
      expect(
        (await store.loadAccount('account-b')).tracks.single.id,
        'private-b',
      );

      first.isLiked = false;
      await store.upsertTrack('account-a', first);
      expect(
        (await store.loadAccount('account-a')).tracks.first.isLiked,
        isFalse,
      );

      await store.deleteAccount('account-a');
      expect((await store.loadAccount('account-a')).exists, isFalse);
      expect((await store.loadAccount('account-b')).exists, isTrue);

      await store.close();
      final database = await databaseFactoryFfi.openDatabase(databasePath);
      final List<Map<String, Object?>> schema = await database.query(
        'sqlite_master',
        columns: <String>['name'],
        where: "type IN ('table', 'index') AND name LIKE 'library_%'",
      );
      final Set<Object?> names = schema
          .map((Map<String, Object?> row) => row['name'])
          .toSet();
      expect(
        names,
        containsAll(<String>{
          'library_accounts',
          'library_tracks',
          'library_playlists',
          'library_playlist_tracks',
          'library_tracks_liked_idx',
          'library_tracks_last_played_idx',
          'library_tracks_catalog_idx',
        }),
      );
      for (final String table in <String>[
        'library_tracks',
        'library_playlists',
        'library_playlist_tracks',
      ]) {
        final List<Map<String, Object?>> rows = await database.rawQuery(
          'SELECT COUNT(*) AS count FROM $table WHERE account_id = ?',
          <Object?>['account-a'],
        );
        expect(
          rows.single['count'],
          0,
          reason: '$table must cascade on delete',
        );
      }
      await database.close();
    } finally {
      await store.close();
      await root.delete(recursive: true);
    }
  });
}
