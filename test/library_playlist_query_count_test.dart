import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/library/library_store.dart';
import 'package:resonanse/features/library/models/track.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _CountingDatabaseFactory implements DatabaseFactory {
  _CountingDatabase? lastDatabase;

  _CountingDatabaseFactory(this._delegate);

  final DatabaseFactory _delegate;

  @override
  Future<Database> openDatabase(
    String path, {
    OpenDatabaseOptions? options,
  }) async {
    final _CountingDatabase database = _CountingDatabase(
      await _delegate.openDatabase(path, options: options),
    );
    lastDatabase = database;
    return database;
  }

  @override
  Future<String> getDatabasesPath() => _delegate.getDatabasesPath();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw NoSuchMethodError.withInvocation(this, invocation);
}

class _CountingDatabase implements Database {
  _CountingDatabase(this._delegate);

  final Database _delegate;
  int playlistTrackQueryCount = 0;

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) {
    if (table == 'library_playlist_tracks') playlistTrackQueryCount += 1;
    return _delegate.query(
      table,
      distinct: distinct,
      columns: columns,
      where: where,
      whereArgs: whereArgs,
      groupBy: groupBy,
      having: having,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    );
  }

  @override
  Future<T> transaction<T>(
    Future<T> Function(Transaction txn) action, {
    bool? exclusive,
  }) => _delegate.transaction(action, exclusive: exclusive);

  @override
  Future<void> close() => _delegate.close();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      Function.apply(_delegate.noSuchMethod, <Object?>[invocation]);
}

void main() {
  setUpAll(sqfliteFfiInit);

  test('loads playlist track links with one query for all playlists', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'resonanse_playlist_query_test_',
    );
    final _CountingDatabaseFactory factory = _CountingDatabaseFactory(
      databaseFactoryFfi,
    );
    final SqliteLibraryStore store = SqliteLibraryStore(
      factory: factory,
      databasePath: '${root.path}/library.sqlite3',
    );
    try {
      await store.replaceAccount('account-a', <Track>[], <Playlist>[
        Playlist(id: 'playlist-a', name: 'A', trackIds: <String>['a1']),
        Playlist(id: 'playlist-b', name: 'B', trackIds: <String>['b1']),
        Playlist(id: 'playlist-c', name: 'C', trackIds: <String>['c1']),
      ]);

      final LibraryAccountData loaded = await store.loadAccount('account-a');

      expect(loaded.playlists.map((Playlist playlist) => playlist.trackIds), [
        <String>['a1'],
        <String>['b1'],
        <String>['c1'],
      ]);
      expect(factory.lastDatabase?.playlistTrackQueryCount, 1);
    } finally {
      await store.close();
      await root.delete(recursive: true);
    }
  });
}
