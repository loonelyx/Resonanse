import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'models/track.dart';

class LibraryAccountData {
  const LibraryAccountData({
    required this.exists,
    required this.tracks,
    required this.playlists,
  });

  final bool exists;
  final List<Track> tracks;
  final List<Playlist> playlists;
}

abstract interface class LibraryStore {
  Future<LibraryAccountData> loadAccount(String accountId);

  Future<void> ensureAccount(String accountId);

  Future<void> replaceAccount(
    String accountId,
    List<Track> tracks,
    List<Playlist> playlists,
  );

  Future<void> upsertTrack(String accountId, Track track);

  /// Batch form of [upsertTrack]: one transaction for the whole list.
  ///
  /// Search paging remembers a page of catalog tracks at a time. Doing that
  /// through `replaceAccount` rewrote every row of the library (DELETE all +
  /// INSERT each) for a handful of new entries; per-track [upsertTrack] would
  /// instead pay one transaction per track.
  Future<void> upsertTracks(String accountId, List<Track> tracks);

  Future<void> upsertPlaylist(String accountId, Playlist playlist);

  Future<void> deleteAccount(String accountId);
}

class SqliteLibraryStore implements LibraryStore {
  SqliteLibraryStore({DatabaseFactory? factory, String? databasePath})
    : _databaseFactory = factory ?? databaseFactory,
      _databasePath = databasePath;

  static const int schemaVersion = 2;

  final DatabaseFactory _databaseFactory;
  final String? _databasePath;
  Future<Database>? _databaseFuture;

  Future<Database> get _database => _databaseFuture ??= _open();

  Future<Database> _open() async {
    final String path =
        _databasePath ??
        p.join(
          await _databaseFactory.getDatabasesPath(),
          'resonanse_library.db',
        );
    return _databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onConfigure: (Database db) async {
          await db.execute('PRAGMA foreign_keys = ON');
          // journal_mode returns the resulting mode, and the Android binding
          // refuses a statement with a result set through execute().
          await db.rawQuery('PRAGMA journal_mode = WAL');
        },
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
              position INTEGER NOT NULL,
              title TEXT NOT NULL,
              artist TEXT NOT NULL,
              file_path TEXT NOT NULL,
              album TEXT,
              duration_ms INTEGER,
              artwork_path TEXT,
              artwork_url TEXT,
              catalog_id TEXT,
              source_url TEXT,
              is_liked INTEGER NOT NULL,
              last_played_ms INTEGER,
              is_local INTEGER NOT NULL,
              is_downloaded INTEGER NOT NULL,
              is_stored_on_server INTEGER NOT NULL,
              source_file_size_bytes INTEGER,
              source_modified_at_ms INTEGER,
              PRIMARY KEY (account_id, track_id),
              FOREIGN KEY (account_id) REFERENCES library_accounts(account_id)
                ON DELETE CASCADE
            )
          ''');
          await db.execute('''
            CREATE TABLE library_playlists (
              account_id TEXT NOT NULL,
              playlist_id TEXT NOT NULL,
              position INTEGER NOT NULL,
              name TEXT NOT NULL,
              cover_path TEXT,
              created_at_ms INTEGER NOT NULL,
              PRIMARY KEY (account_id, playlist_id),
              FOREIGN KEY (account_id) REFERENCES library_accounts(account_id)
                ON DELETE CASCADE
            )
          ''');
          await db.execute('''
            CREATE TABLE library_playlist_tracks (
              account_id TEXT NOT NULL,
              playlist_id TEXT NOT NULL,
              track_id TEXT NOT NULL,
              position INTEGER NOT NULL,
              PRIMARY KEY (account_id, playlist_id, track_id),
              FOREIGN KEY (account_id, playlist_id)
                REFERENCES library_playlists(account_id, playlist_id)
                ON DELETE CASCADE
            )
          ''');
          await db.execute('''
            CREATE INDEX library_tracks_liked_idx
            ON library_tracks(account_id, is_liked)
          ''');
          await db.execute('''
            CREATE INDEX library_tracks_last_played_idx
            ON library_tracks(account_id, last_played_ms DESC)
          ''');
          await db.execute('''
            CREATE INDEX library_tracks_catalog_idx
            ON library_tracks(account_id, catalog_id)
          ''');
        },
        onUpgrade: (Database db, int oldVersion, int newVersion) async {
          if (oldVersion < 2) {
            await db.execute(
              'ALTER TABLE library_tracks ADD COLUMN source_url TEXT',
            );
          }
        },
      ),
    );
  }

  @override
  Future<LibraryAccountData> loadAccount(String accountId) async {
    final Database db = await _database;
    final List<Map<String, Object?>> accountRows = await db.query(
      'library_accounts',
      columns: <String>['account_id'],
      where: 'account_id = ?',
      whereArgs: <Object?>[accountId],
      limit: 1,
    );
    if (accountRows.isEmpty) {
      return const LibraryAccountData(
        exists: false,
        tracks: <Track>[],
        playlists: <Playlist>[],
      );
    }
    final List<Map<String, Object?>> trackRows = await db.query(
      'library_tracks',
      where: 'account_id = ?',
      whereArgs: <Object?>[accountId],
      orderBy: 'position ASC',
    );
    final List<Map<String, Object?>> playlistRows = await db.query(
      'library_playlists',
      where: 'account_id = ?',
      whereArgs: <Object?>[accountId],
      orderBy: 'position ASC',
    );
    final List<Map<String, Object?>> playlistTrackRows = await db.query(
      'library_playlist_tracks',
      columns: <String>['playlist_id', 'track_id'],
      where: 'account_id = ?',
      whereArgs: <Object?>[accountId],
      orderBy: 'playlist_id ASC, position ASC',
    );
    final Map<String, List<String>> trackIdsByPlaylist =
        <String, List<String>>{};
    for (final Map<String, Object?> row in playlistTrackRows) {
      final String playlistId = row['playlist_id']! as String;
      (trackIdsByPlaylist[playlistId] ??= <String>[]).add(
        row['track_id']! as String,
      );
    }
    final List<Playlist> playlists = <Playlist>[];
    for (final Map<String, Object?> row in playlistRows) {
      final String playlistId = row['playlist_id']! as String;
      playlists.add(
        Playlist(
          id: playlistId,
          name: row['name']! as String,
          trackIds: trackIdsByPlaylist[playlistId] ?? const <String>[],
          coverPath: row['cover_path'] as String?,
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            row['created_at_ms']! as int,
          ),
        ),
      );
    }
    return LibraryAccountData(
      exists: true,
      tracks: trackRows.map(_trackFromRow).toList(),
      playlists: playlists,
    );
  }

  @override
  Future<void> ensureAccount(String accountId) async {
    final Database db = await _database;
    await _ensureAccount(db, accountId);
  }

  @override
  Future<void> replaceAccount(
    String accountId,
    List<Track> tracks,
    List<Playlist> playlists,
  ) async {
    final Database db = await _database;
    await db.transaction((Transaction transaction) async {
      await _ensureAccount(transaction, accountId);
      await transaction.delete(
        'library_tracks',
        where: 'account_id = ?',
        whereArgs: <Object?>[accountId],
      );
      await transaction.delete(
        'library_playlists',
        where: 'account_id = ?',
        whereArgs: <Object?>[accountId],
      );
      for (var index = 0; index < tracks.length; index += 1) {
        await transaction.insert(
          'library_tracks',
          _trackRow(accountId, tracks[index], index),
        );
      }
      for (var index = 0; index < playlists.length; index += 1) {
        await _insertPlaylist(transaction, accountId, playlists[index], index);
      }
    });
  }

  @override
  Future<void> upsertTrack(String accountId, Track track) async {
    final Database db = await _database;
    await db.transaction((Transaction transaction) async {
      await _ensureAccount(transaction, accountId);
      await _upsertTrackIn(transaction, accountId, track);
    });
  }

  @override
  Future<void> upsertTracks(String accountId, List<Track> tracks) async {
    if (tracks.isEmpty) return;
    final Database db = await _database;
    await db.transaction((Transaction transaction) async {
      await _ensureAccount(transaction, accountId);
      // Positions are appended after the current maximum, so the whole batch
      // needs one MAX(position) query rather than one per track.
      final List<Map<String, Object?>> maximum = await transaction.rawQuery(
        'SELECT COALESCE(MAX(position), -1) + 1 AS next_position '
        'FROM library_tracks WHERE account_id = ?',
        <Object?>[accountId],
      );
      var nextPosition = maximum.single['next_position']! as int;
      final List<Map<String, Object?>> existingRows = await transaction.query(
        'library_tracks',
        columns: <String>['track_id', 'position'],
        where: 'account_id = ?',
        whereArgs: <Object?>[accountId],
      );
      final Map<String, int> positionsById = <String, int>{
        for (final Map<String, Object?> row in existingRows)
          row['track_id']! as String: row['position']! as int,
      };
      for (final Track track in tracks) {
        final int position = positionsById[track.id] ?? nextPosition++;
        positionsById[track.id] = position;
        await transaction.insert(
          'library_tracks',
          _trackRow(accountId, track, position),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  static Future<void> _upsertTrackIn(
    DatabaseExecutor db,
    String accountId,
    Track track,
  ) async {
    final int position = await _existingOrNextPosition(
      db,
      table: 'library_tracks',
      accountId: accountId,
      idColumn: 'track_id',
      id: track.id,
    );
    await db.insert(
      'library_tracks',
      _trackRow(accountId, track, position),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<void> upsertPlaylist(String accountId, Playlist playlist) async {
    final Database db = await _database;
    await db.transaction((Transaction transaction) async {
      await _ensureAccount(transaction, accountId);
      final int position = await _existingOrNextPosition(
        transaction,
        table: 'library_playlists',
        accountId: accountId,
        idColumn: 'playlist_id',
        id: playlist.id,
      );
      await transaction.delete(
        'library_playlists',
        where: 'account_id = ? AND playlist_id = ?',
        whereArgs: <Object?>[accountId, playlist.id],
      );
      await _insertPlaylist(transaction, accountId, playlist, position);
    });
  }

  @override
  Future<void> deleteAccount(String accountId) async {
    final Database db = await _database;
    await db.delete(
      'library_accounts',
      where: 'account_id = ?',
      whereArgs: <Object?>[accountId],
    );
  }

  Future<void> close() async {
    final Future<Database>? database = _databaseFuture;
    _databaseFuture = null;
    if (database != null) await (await database).close();
  }

  static Future<void> _ensureAccount(
    DatabaseExecutor db,
    String accountId,
  ) async {
    await db.insert('library_accounts', <String, Object?>{
      'account_id': accountId,
      'created_at_ms': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  static Future<int> _existingOrNextPosition(
    DatabaseExecutor db, {
    required String table,
    required String accountId,
    required String idColumn,
    required String id,
  }) async {
    final List<Map<String, Object?>> existing = await db.query(
      table,
      columns: <String>['position'],
      where: 'account_id = ? AND $idColumn = ?',
      whereArgs: <Object?>[accountId, id],
      limit: 1,
    );
    if (existing.isNotEmpty) return existing.single['position']! as int;
    final List<Map<String, Object?>> maximum = await db.rawQuery(
      'SELECT COALESCE(MAX(position), -1) + 1 AS next_position '
      'FROM $table WHERE account_id = ?',
      <Object?>[accountId],
    );
    return maximum.single['next_position']! as int;
  }

  static Future<void> _insertPlaylist(
    DatabaseExecutor db,
    String accountId,
    Playlist playlist,
    int position,
  ) async {
    await db.insert('library_playlists', <String, Object?>{
      'account_id': accountId,
      'playlist_id': playlist.id,
      'position': position,
      'name': playlist.name,
      'cover_path': playlist.coverPath,
      'created_at_ms': playlist.createdAt.millisecondsSinceEpoch,
    });
    for (var index = 0; index < playlist.trackIds.length; index += 1) {
      await db.insert('library_playlist_tracks', <String, Object?>{
        'account_id': accountId,
        'playlist_id': playlist.id,
        'track_id': playlist.trackIds[index],
        'position': index,
      });
    }
  }

  static Map<String, Object?> _trackRow(
    String accountId,
    Track track,
    int position,
  ) => <String, Object?>{
    'account_id': accountId,
    'track_id': track.id,
    'position': position,
    'title': track.title,
    'artist': track.artist,
    'file_path': track.filePath,
    'album': track.album,
    'duration_ms': track.duration?.inMilliseconds,
    'artwork_path': track.artworkPath,
    'artwork_url': track.artworkUrl,
    'catalog_id': track.catalogId,
    'source_url': track.sourceUrl,
    'is_liked': track.isLiked ? 1 : 0,
    'last_played_ms': track.lastPlayed?.millisecondsSinceEpoch,
    'is_local': track.isLocal ? 1 : 0,
    'is_downloaded': track.isDownloaded ? 1 : 0,
    'is_stored_on_server': track.isStoredOnServer ? 1 : 0,
    'source_file_size_bytes': track.sourceFileSizeBytes,
    'source_modified_at_ms': track.sourceModifiedAtMs,
  };

  static Track _trackFromRow(Map<String, Object?> row) => Track(
    id: row['track_id']! as String,
    title: row['title']! as String,
    artist: row['artist']! as String,
    filePath: row['file_path']! as String,
    album: row['album'] as String?,
    duration: row['duration_ms'] == null
        ? null
        : Duration(milliseconds: row['duration_ms']! as int),
    artworkPath: row['artwork_path'] as String?,
    artworkUrl: row['artwork_url'] as String?,
    catalogId: row['catalog_id'] as String?,
    sourceUrl: row['source_url'] as String?,
    isLiked: row['is_liked'] == 1,
    lastPlayed: row['last_played_ms'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(row['last_played_ms']! as int),
    isLocal: row['is_local'] == 1,
    isDownloaded: row['is_downloaded'] == 1,
    isStoredOnServer: row['is_stored_on_server'] == 1,
    sourceFileSizeBytes: row['source_file_size_bytes'] as int?,
    sourceModifiedAtMs: row['source_modified_at_ms'] as int?,
  );
}

class MemoryLibraryStore implements LibraryStore {
  final Map<String, LibraryAccountData> _accounts =
      <String, LibraryAccountData>{};

  int accountReplacements = 0;
  int trackUpserts = 0;
  int playlistUpserts = 0;

  @override
  Future<LibraryAccountData> loadAccount(String accountId) async {
    final LibraryAccountData? data = _accounts[accountId];
    if (data == null) {
      return const LibraryAccountData(
        exists: false,
        tracks: <Track>[],
        playlists: <Playlist>[],
      );
    }
    return _cloneData(data);
  }

  @override
  Future<void> ensureAccount(String accountId) async {
    _accounts.putIfAbsent(
      accountId,
      () => const LibraryAccountData(
        exists: true,
        tracks: <Track>[],
        playlists: <Playlist>[],
      ),
    );
  }

  @override
  Future<void> replaceAccount(
    String accountId,
    List<Track> tracks,
    List<Playlist> playlists,
  ) async {
    accountReplacements += 1;
    _accounts[accountId] = _cloneData(
      LibraryAccountData(exists: true, tracks: tracks, playlists: playlists),
    );
  }

  @override
  Future<void> upsertTrack(String accountId, Track track) async {
    trackUpserts += 1;
    _writeTracks(accountId, <Track>[track]);
  }

  @override
  Future<void> upsertTracks(String accountId, List<Track> tracks) async {
    if (tracks.isEmpty) return;
    trackUpserts += tracks.length;
    _writeTracks(accountId, tracks);
  }

  // Writes clones of the given tracks into the stored list in place.
  //
  // The previous implementation went through loadAccount(), which deep-clones
  // (JSON round-trips) the entire library — so a single like on the
  // iOS/desktop path re-serialized every track the account owns. Only the
  // written tracks are cloned now; the untouched ones keep their existing
  // stored instances, which are already private to this store.
  void _writeTracks(String accountId, List<Track> tracks) {
    final LibraryAccountData? current = _accounts[accountId];
    final List<Track> stored = current == null
        ? <Track>[]
        : current.tracks.toList();
    final Map<String, int> indexById = <String, int>{
      for (var index = 0; index < stored.length; index += 1)
        stored[index].id: index,
    };
    for (final Track track in tracks) {
      final Track clone = _cloneTrack(track);
      final int? index = indexById[track.id];
      if (index == null) {
        indexById[track.id] = stored.length;
        stored.add(clone);
      } else {
        stored[index] = clone;
      }
    }
    _accounts[accountId] = LibraryAccountData(
      exists: true,
      tracks: stored,
      playlists: current?.playlists ?? const <Playlist>[],
    );
  }

  @override
  Future<void> upsertPlaylist(String accountId, Playlist playlist) async {
    playlistUpserts += 1;
    final LibraryAccountData? current = _accounts[accountId];
    final List<Playlist> playlists = current == null
        ? <Playlist>[]
        : current.playlists.toList();
    final int index = playlists.indexWhere(
      (Playlist item) => item.id == playlist.id,
    );
    final Playlist clone = _clonePlaylist(playlist);
    if (index < 0) {
      playlists.add(clone);
    } else {
      playlists[index] = clone;
    }
    _accounts[accountId] = LibraryAccountData(
      exists: true,
      tracks: current?.tracks ?? const <Track>[],
      playlists: playlists,
    );
  }

  @override
  Future<void> deleteAccount(String accountId) async {
    _accounts.remove(accountId);
  }

  static LibraryAccountData _cloneData(LibraryAccountData data) =>
      LibraryAccountData(
        exists: data.exists,
        tracks: data.tracks.map(_cloneTrack).toList(),
        playlists: data.playlists.map(_clonePlaylist).toList(),
      );

  static Track _cloneTrack(Track track) => Track.fromJson(track.toJson());

  static Playlist _clonePlaylist(Playlist playlist) =>
      Playlist.fromJson(playlist.toJson());
}
