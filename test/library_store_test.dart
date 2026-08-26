import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/library/library_store.dart';
import 'package:resonanse/features/library/models/track.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// A [DatabaseFactory] whose [Database]s reject row-returning statements
/// through [Database.execute], mirroring the Android sqflite binding. The
/// Android handler refuses statements with a result set from `execute()`:
///
///     Queries can be performed using SQLiteDatabase query or rawQuery methods
///     only.
///
/// The ffi backend used by `flutter test` accepts them, so the real store
/// would not catch a regression against the Android binding.
class AndroidStyleDatabaseFactory implements DatabaseFactory {
  AndroidStyleDatabaseFactory(this._delegate);

  final DatabaseFactory _delegate;

  @override
  Future<Database> openDatabase(String path, {OpenDatabaseOptions? options}) {
    return _delegate.openDatabase(path, options: _guardOptions(options));
  }

  @override
  Future<String> getDatabasesPath() => _delegate.getDatabasesPath();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw NoSuchMethodError.withInvocation(this, invocation);

  OpenDatabaseOptions? _guardOptions(OpenDatabaseOptions? options) {
    if (options == null) return null;
    final OnDatabaseConfigureFn? original = options.onConfigure;
    if (original == null) return options;
    return OpenDatabaseOptions(
      version: options.version,
      onConfigure: (Database db) async {
        await original(_AndroidStyleDatabase(db));
      },
      onCreate: options.onCreate,
      onUpgrade: options.onUpgrade,
      onDowngrade: options.onDowngrade,
      onOpen: options.onOpen,
      readOnly: options.readOnly,
    );
  }
}

class _AndroidStyleDatabase implements Database {
  _AndroidStyleDatabase(this._delegate);

  final Database _delegate;

  static final RegExp _rowReturningStatement = RegExp(
    // PRAGMA journal_mode reports the resulting journal mode back to the
    // caller. The Android binding only accepts statements without a result
    // set here.
    r'^\s*PRAGMA\s+journal_mode\b',
    caseSensitive: false,
  );

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) {
    if (_rowReturningStatement.hasMatch(sql)) {
      throw Exception(
        'Queries can be performed using SQLiteDatabase query or rawQuery '
        'methods only.',
      );
    }
    return _delegate.execute(sql, arguments);
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) {
    return _delegate.rawQuery(sql, arguments);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw NoSuchMethodError.withInvocation(this, invocation);
}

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
        sourceUrl: 'https://soundcloud.com/artist/second',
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
      expect(
        accountA.tracks.last.sourceUrl,
        'https://soundcloud.com/artist/second',
      );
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

  test(
    'opens the database even when the platform binding rejects row-returning '
    'statements in onConfigure',
    () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'resonanse_library_store_android_',
      );
      final String databasePath = '${root.path}/library.sqlite3';
      final SqliteLibraryStore store = SqliteLibraryStore(
        factory: AndroidStyleDatabaseFactory(databaseFactoryFfi),
        databasePath: databasePath,
      );
      try {
        // Regression: PRAGMA journal_mode = WAL reports its resulting mode,
        // so the Android sqflite binding refuses it through execute() and the
        // whole store becomes unusable (every account call fails). Wrapping
        // the ffi database reproduces that restriction in the test harness.
        final Track track = Track(
          id: 'regression',
          title: 'Regression',
          artist: 'Artist',
          filePath: '/music/regression.mp3',
        );
        await store.upsertTrack('account-a', track);
        final LibraryAccountData account = await store.loadAccount('account-a');
        expect(account.exists, isTrue);
        expect(account.tracks.single.id, 'regression');
      } finally {
        await store.close();
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'migrates legacy catalog rows to retain canonical source URLs',
    () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'resonanse_library_store_migration_',
      );
      final String databasePath = '${root.path}/library.sqlite3';
      final Database legacy = await databaseFactoryFfi.openDatabase(
        databasePath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (Database db, int version) async {
            await db.execute('''
            CREATE TABLE library_accounts (
              account_id TEXT PRIMARY KEY,
              created_at_ms INTEGER NOT NULL
            )
          ''');
            await db.execute('''
            CREATE TABLE library_tracks (
              account_id TEXT NOT NULL,
              track_id TEXT NOT NULL,
              PRIMARY KEY (account_id, track_id)
            )
          ''');
          },
        ),
      );
      await legacy.close();

      final SqliteLibraryStore store = SqliteLibraryStore(
        factory: databaseFactoryFfi,
        databasePath: databasePath,
      );
      try {
        await store.ensureAccount('account-a');
        await store.close();

        final Database migrated = await databaseFactoryFfi.openDatabase(
          databasePath,
        );
        final List<Map<String, Object?>> columns = await migrated.rawQuery(
          'PRAGMA table_info(library_tracks)',
        );
        expect(
          columns.map((Map<String, Object?> row) => row['name']),
          contains('source_url'),
        );
        await migrated.close();
      } finally {
        await store.close();
        await root.delete(recursive: true);
      }
    },
  );
}
