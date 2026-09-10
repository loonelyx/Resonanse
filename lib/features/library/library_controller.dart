import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/utils/audio_metadata_service.dart';
import '../../core/utils/artwork_cache_manager.dart';
import '../../core/utils/catalog_audio_cache.dart';
import '../../core/utils/debug_log.dart';
import '../../core/utils/error_log_service.dart';
import '../../core/utils/library_preferences_service.dart';
import 'library_store.dart';
import 'models/catalog_track.dart';
import 'models/track.dart';

typedef AudioPermissionRequest = Future<PermissionStatus> Function();
typedef AudioPermissionResultRequest = Future<AudioPermissionResult> Function();
typedef AppSettingsOpener = Future<bool> Function();
typedef AudioMetadataReader = Future<AudioMetadata> Function(String path);
typedef ScanPermissionRequest = Future<bool> Function();
typedef MusicPathsProvider = List<String> Function();
typedef DocumentsDirectoryProvider = Future<Directory> Function();
typedef ArtworkCacheClearer = Future<void> Function();
typedef CatalogAudioCacheClearer = Future<void> Function(String accountId);

/// Android auto-discovery deliberately stays inside folders where users
/// normally expect music. Other files can still be selected explicitly by the
/// system picker without recursively inspecting photos, alarms or ringtones.
@visibleForTesting
const List<String> androidDefaultMusicScanPaths = <String>[
  '/storage/emulated/0/Music',
  '/storage/emulated/0/Download',
  '/storage/emulated/0/Downloads',
];

@visibleForTesting
String crossPlatformBasename(String path) =>
    p.posix.basename(path.replaceAll('\\', '/'));

@visibleForTesting
String crossPlatformBasenameWithoutExtension(String path) =>
    p.posix.basenameWithoutExtension(path.replaceAll('\\', '/'));

typedef _LocalScanResult = ({
  Track? track,
  String? oldId,
  bool metadataError,
  bool fileError,
  bool reusedMetadata,
});

/// Executes asynchronous I/O with a hard concurrency ceiling and preserves
/// input order. Cancellation stops scheduling new work; already-started native
/// operations are drained before the result is returned.
@visibleForTesting
Future<List<R>> boundedConcurrentMap<T, R>(
  List<T> items, {
  required int maxConcurrent,
  required Future<R> Function(T item) operation,
  bool Function()? shouldContinue,
  void Function(int completed, int total)? onCompleted,
}) async {
  if (maxConcurrent < 1) {
    throw ArgumentError.value(
      maxConcurrent,
      'maxConcurrent',
      'must be positive',
    );
  }
  if (items.isEmpty) return <R>[];

  final Map<int, R> results = <int, R>{};
  var nextIndex = 0;
  var completed = 0;

  Future<void> worker() async {
    while (true) {
      if (shouldContinue?.call() == false) return;
      final int index = nextIndex;
      if (index >= items.length) return;
      nextIndex += 1;
      final R result = await operation(items[index]);
      results[index] = result;
      completed += 1;
      onCompleted?.call(completed, items.length);
    }
  }

  final int workers = items.length < maxConcurrent
      ? items.length
      : maxConcurrent;
  await Future.wait(List<Future<void>>.generate(workers, (_) => worker()));
  final List<int> indexes = results.keys.toList()..sort();
  return indexes
      .map((int index) => results[index] as R)
      .toList(growable: false);
}

/// `Permission.audio` maps to READ_MEDIA_AUDIO and only exists on Android 13+.
/// On older Android versions permission_handler reports it as denied without
/// showing a system prompt, so we must explicitly fall back to the legacy
/// READ_EXTERNAL_STORAGE permission.
class AudioPermissionResult {
  const AudioPermissionResult({
    required this.granted,
    required this.permanentlyDenied,
  });

  final bool granted;
  final bool permanentlyDenied;
}

@visibleForTesting
Future<AudioPermissionResult> requestAndroidAudioPermission({
  AudioPermissionRequest? requestModernAudio,
  AudioPermissionRequest? requestLegacyStorage,
}) async {
  final PermissionStatus audioStatus =
      await (requestModernAudio ?? Permission.audio.request)();
  if (audioStatus.isGranted || audioStatus.isLimited) {
    return const AudioPermissionResult(granted: true, permanentlyDenied: false);
  }

  final PermissionStatus storageStatus =
      await (requestLegacyStorage ?? Permission.storage.request)();
  final bool granted = storageStatus.isGranted || storageStatus.isLimited;
  return AudioPermissionResult(
    granted: granted,
    permanentlyDenied:
        !granted &&
        (audioStatus.isPermanentlyDenied || storageStatus.isPermanentlyDenied),
  );
}

@visibleForTesting
String normalizeLocalTrackPath(String path, {bool? caseInsensitive}) {
  String normalized = path.trim().replaceAll('\\', '/');
  while (normalized.contains('//')) {
    normalized = normalized.replaceAll('//', '/');
  }
  if (caseInsensitive ?? Platform.isWindows) {
    normalized = normalized.toLowerCase();
  }
  return normalized;
}

@visibleForTesting
String stableLocalTrackId(String path, {bool? caseInsensitive}) {
  final String normalized = normalizeLocalTrackPath(
    path,
    caseInsensitive: caseInsensitive,
  );
  final String encoded = base64Url.encode(utf8.encode(normalized));
  return 'local_v2_${encoded.replaceAll('=', '')}';
}

@visibleForTesting
void migratePlaylistTrackIds(
  List<Playlist> playlists,
  Map<String, String> aliases,
) {
  if (aliases.isEmpty) return;
  for (final Playlist playlist in playlists) {
    final Set<String> seen = <String>{};
    playlist.trackIds = playlist.trackIds
        .map((String id) => aliases[id] ?? id)
        .where(seen.add)
        .toList();
  }
}

@visibleForTesting
String libraryAccountStorageSegment(String accountId) {
  final String normalized = accountId.trim();
  if (normalized.isEmpty) {
    throw ArgumentError.value(accountId, 'accountId', 'must not be empty');
  }
  return base64Url.encode(utf8.encode(normalized)).replaceAll('=', '');
}

@visibleForTesting
String librarySnapshotKeyForAccount(String accountId) =>
    'library/account/${libraryAccountStorageSegment(accountId)}/snapshot_v1';

@visibleForTesting
String libraryBackupKeyForAccount(String accountId) =>
    'library/account/${libraryAccountStorageSegment(accountId)}/snapshot_v1_backup';

class LibraryController extends ChangeNotifier {
  LibraryController({
    String? accountId,
    AudioMetadataReader metadataReader = AudioMetadataService.readFile,
    ScanPermissionRequest? scanPermissionRequest,
    AudioPermissionResultRequest? audioPermissionRequest,
    AppSettingsOpener? appSettingsOpener,
    MusicPathsProvider? musicPathsProvider,
    DocumentsDirectoryProvider documentsDirectoryProvider =
        getApplicationDocumentsDirectory,
    ArtworkCacheClearer? artworkCacheClearer,
    CatalogAudioCacheClearer? catalogAudioCacheClearer,
    LibraryStore? libraryStore,
    LibraryPreferencesService? libraryPreferences,
    int metadataConcurrency = 4,
    int maxTraversalEntries = 25000,
    Duration maxTraversalDuration = const Duration(seconds: 30),
  }) : assert(metadataConcurrency > 0),
       assert(maxTraversalEntries > 0),
       assert(!maxTraversalDuration.isNegative),
       _metadataReader = metadataReader,
       _scanPermissionRequest = scanPermissionRequest,
       _audioPermissionRequest = audioPermissionRequest,
       _appSettingsOpener = appSettingsOpener ?? openAppSettings,
       _musicPathsProvider = musicPathsProvider,
       _documentsDirectoryProvider = documentsDirectoryProvider,
       _artworkCacheClearer =
           artworkCacheClearer ?? ArtworkCacheManager.instance.clearAll,
       _catalogAudioCacheClearer =
           catalogAudioCacheClearer ?? CatalogAudioCache.instance.clearAccount,
       _libraryStore = libraryStore ?? _defaultLibraryStore(),
       _libraryPreferences = libraryPreferences,
       _metadataConcurrency = metadataConcurrency,
       _maxTraversalEntries = maxTraversalEntries,
       _maxTraversalDuration = maxTraversalDuration,
       _accountId = _normalizeAccountId(accountId) {
    _libraryPreferences?.addListener(_onLibraryPreferencesChanged);
  }

  static const String _legacyLibrarySnapshotKey = 'library_snapshot_v1';
  static const String _legacyLibraryBackupKey = 'library_snapshot_v1_backup';
  static const String _legacyTracksKey = 'library_tracks';
  static const String _legacyPlaylistsKey = 'library_playlists';
  static const String _legacyClaimKey = 'library_legacy_claim_v1';

  final AudioMetadataReader _metadataReader;
  final ScanPermissionRequest? _scanPermissionRequest;
  final AudioPermissionResultRequest? _audioPermissionRequest;
  final AppSettingsOpener _appSettingsOpener;
  final MusicPathsProvider? _musicPathsProvider;
  final DocumentsDirectoryProvider _documentsDirectoryProvider;
  final ArtworkCacheClearer _artworkCacheClearer;
  final CatalogAudioCacheClearer _catalogAudioCacheClearer;
  final LibraryStore _libraryStore;
  final LibraryPreferencesService? _libraryPreferences;
  final int _metadataConcurrency;
  final int _maxTraversalEntries;
  final Duration _maxTraversalDuration;

  static String? _normalizeAccountId(String? accountId) {
    final String normalized = accountId?.trim() ?? '';
    return normalized.isEmpty ? null : normalized;
  }

  static LibraryStore _defaultLibraryStore() =>
      Platform.isAndroid ? SqliteLibraryStore() : MemoryLibraryStore();

  String? _accountId;
  int _accountGeneration = 0;
  List<Track> _tracks = <Track>[];
  List<Playlist> _playlists = <Playlist>[];
  String _searchQuery = '';
  bool _isInitialized = false;
  bool _isLoading = false;
  String? _lastError;
  String? _scanProgressMessage;
  int _scanRunId = 0;
  bool _isScanCancelled = false;
  bool _audioPermissionPermanentlyDenied = false;
  Future<void> _saveQueue = Future<void>.value();
  Future<void>? _initializationFuture;

  // Текущий плейлист и индекс трека
  List<Track> _currentPlaylist = const <Track>[];
  int _currentTrackIndex = -1;
  int _playlistRevision = 0;

  List<Track> get tracks => _tracks;
  List<Playlist> get playlists => _playlists;
  String? get accountId => _accountId;
  String get searchQuery => _searchQuery;
  bool get isInitialized => _isInitialized;
  bool get isLoading => _isLoading;
  String? get lastError => _lastError;
  String? get scanProgressMessage => _scanProgressMessage;
  bool get audioPermissionPermanentlyDenied =>
      _audioPermissionPermanentlyDenied;
  List<Track> get currentPlaylist => _currentPlaylist;
  int get currentTrackIndex => _currentTrackIndex;
  int get playlistRevision => _playlistRevision;

  Track? get currentTrack =>
      _currentTrackIndex >= 0 && _currentTrackIndex < _currentPlaylist.length
      ? _currentPlaylist[_currentTrackIndex]
      : null;

  Track? trackById(String? trackId) {
    if (trackId == null || trackId.isEmpty) return null;
    final Map<String, Track> index = _trackIndex;
    return index[trackId];
  }

  /// Lookup by the library's own track id, ignoring catalog aliases. Used by
  /// mutations that must not accidentally retarget a different row.
  Track? _trackByOwnId(String trackId) => _trackIndexByOwnId[trackId];

  // id -> Track for the whole library, built on demand.
  //
  // trackById used to scan every track on each call, and it is called from the
  // player's selector (i.e. on every RoomController notification) and once per
  // visible search row. A 800-track library therefore paid an O(n) walk per
  // lookup and O(n*m) for the queue mapping in the search overlay.
  //
  // Two maps: `_trackIndexByOwnId` is authoritative for library ids, while
  // `_trackIndex` also resolves catalog ids (the original lookup accepted
  // either). Catalog aliases are inserted only when they do not shadow a real
  // library id, preserving the old "id wins" precedence of the linear scan.
  Map<String, Track>? _trackIndexCache;
  Map<String, Track>? _trackIndexByOwnIdCache;

  Map<String, Track> get _trackIndexByOwnId => _trackIndexByOwnIdCache ??=
      <String, Track>{for (final Track track in _tracks) track.id: track};

  Map<String, Track> get _trackIndex {
    final Map<String, Track>? cached = _trackIndexCache;
    if (cached != null) return cached;
    final Map<String, Track> index = Map<String, Track>.of(_trackIndexByOwnId);
    for (final Track track in _tracks) {
      final String? catalogId = track.catalogId;
      if (catalogId == null || catalogId.isEmpty) continue;
      index.putIfAbsent(catalogId, () => track);
    }
    return _trackIndexCache = index;
  }

  /// Drops the id lookup maps. Must be called by every mutation of [_tracks]
  /// that adds, removes or replaces an element — including the ones that happen
  /// before an `await` and therefore before [notifyListeners].
  void _invalidateTrackIndex() {
    _trackIndexCache = null;
    _trackIndexByOwnIdCache = null;
  }

  bool get hasNext => _currentTrackIndex < _currentPlaylist.length - 1;
  bool get hasPrevious => _currentTrackIndex > 0;

  // Derived collections, memoised until the next notification.
  //
  // Each of these filters the whole track list and builds a de-duplication map;
  // `recentlyPlayed` also sorts. The library screen reads four of them on every
  // build, so a single frame walked the list four times and allocated four maps
  // — for values that cannot change without a notification.
  //
  // The cache is cleared in [notifyListeners], which makes it impossible to
  // forget: any mutation that the UI can observe already notifies, and a
  // mutation that does not notify is invisible to the UI regardless of caching.
  List<Track>? _likedTracksCache;
  List<Track>? _deviceTracksCache;
  List<Track>? _downloadedTracksCache;
  List<Track>? _recentlyPlayedCache;
  int? _uniqueLibraryTrackCountCache;
  final Map<String, List<Track>> _playlistTracksCache = <String, List<Track>>{};

  @override
  void notifyListeners() {
    _likedTracksCache = null;
    _deviceTracksCache = null;
    _downloadedTracksCache = null;
    _recentlyPlayedCache = null;
    _uniqueLibraryTrackCountCache = null;
    _playlistTracksCache.clear();
    super.notifyListeners();
  }

  void _onLibraryPreferencesChanged() {
    // "Недавно прослушанные" is a read-time filter over the preference, so a
    // toggle flip only needs to drop the memoised section and repaint.
    notifyListeners();
  }

  @override
  void dispose() {
    _libraryPreferences?.removeListener(_onLibraryPreferencesChanged);
    super.dispose();
  }

  List<Track> get likedTracks => _likedTracksCache ??= _uniqueTracks(
    _tracks.where((Track track) => track.isLiked),
  );

  /// Tracks discovered on the device. This deliberately ignores the search
  /// query so a preview section cannot disappear because another screen's
  /// filter is active.
  List<Track> get deviceTracks => _deviceTracksCache ??= _uniqueTracks(
    _tracks.where((Track track) => track.isLocal),
  );

  /// The number shown by the library is the unique union of its durable user
  /// collections. A liked local track is counted once, while a remote track
  /// that only appears in listening history is deliberately excluded.
  int get uniqueLibraryTrackCount => _uniqueLibraryTrackCountCache ??=
      _uniqueTracks(<Track>[...deviceTracks, ...likedTracks]).length;

  static String _trackIdentity(Track track) {
    final String? catalogId = track.catalogId?.trim();
    return catalogId == null || catalogId.isEmpty
        ? 'track:${track.id}'
        : 'catalog:$catalogId';
  }

  static List<Track> _uniqueTracks(Iterable<Track> tracks) {
    final Map<String, Track> unique = <String, Track>{};
    for (final Track track in tracks) {
      unique.putIfAbsent(_trackIdentity(track), () => track);
    }
    return unique.values.toList();
  }

  /// Server-catalog tracks explicitly cached for offline playback. Legacy
  /// snapshots have no cache marker and therefore safely produce an empty
  /// section until the download flow sets [Track.isDownloaded].
  List<Track> get downloadedTracks => _downloadedTracksCache ??= _tracks
      .where((Track track) => track.isDownloaded)
      .toList();

  Future<void> rememberCatalogTrack(
    CatalogTrack track, {
    String? artworkPath,
    bool markPlayed = true,
  }) async {
    await rememberCatalogTracks(
      <CatalogTrack>[track],
      artworkPaths: <String, String?>{track.id: artworkPath},
      markPlayed: markPlayed,
    );
  }

  /// Persists discovery results as a local ordered catalogue. They remain
  /// usable without the Resonanse backend and do not enter history unless the
  /// listener actually starts them.
  Future<List<Track>> rememberCatalogTracks(
    Iterable<CatalogTrack> tracks, {
    Map<String, String?> artworkPaths = const <String, String?>{},
    bool markPlayed = false,
  }) async {
    final String? targetAccountId = _accountId;
    await initialize();
    if (targetAccountId == null || targetAccountId != _accountId) {
      return const <Track>[];
    }
    final List<Track> remembered = <Track>[];
    final Set<String> seen = <String>{};
    for (final CatalogTrack track in tracks) {
      if (track.id.isEmpty || !seen.add(track.id)) continue;
      remembered.add(
        _upsertCatalogTrack(
          track,
          artworkPath: artworkPaths[track.id],
          markPlayed: markPlayed,
        ),
      );
    }
    if (remembered.isEmpty) return const <Track>[];
    // Only the tracks this call touched are written. Search paging calls this
    // once per page (and the background prefetch walks up to 40 pages), so
    // rewriting the whole account per page meant a full DELETE+INSERT of the
    // library — plus a JSON round-trip of every track — for a handful of rows.
    await _saveTracks(remembered);
    notifyListeners();
    return List<Track>.unmodifiable(remembered);
  }

  /// Persists a catalog track together with its app-private offline file.
  /// The file is never treated as a device scan result and therefore remains
  /// available when the user is offline or the public Music folder changes.
  Future<void> rememberDownloadedCatalogTrack(
    CatalogTrack track, {
    required String filePath,
    String? artworkPath,
  }) async {
    final String? targetAccountId = _accountId;
    await initialize();
    if (targetAccountId == null || targetAccountId != _accountId) return;
    final Track? existing = _trackByOwnId(track.id);
    final Track downloaded = Track(
      id: track.id,
      title: track.title,
      artist: track.artist,
      filePath: filePath,
      duration: track.duration,
      artworkPath: artworkPath ?? existing?.artworkPath,
      artworkUrl: track.artworkUrl ?? existing?.artworkUrl,
      isLocal: false,
      catalogId: track.id,
      sourceUrl: track.sourceUrl ?? existing?.sourceUrl,
      isStoredOnServer: track.isStored || (existing?.isStoredOnServer ?? false),
      isDownloaded: true,
      isLiked: existing?.isLiked ?? false,
      lastPlayed: existing?.lastPlayed,
    );
    _putTrack(downloaded);
    _replaceTrackInCurrentPlaylist(downloaded);
    await _saveTrack(downloaded);
    notifyListeners();
  }

  /// Adds or replaces a track by its own id and drops the lookup index.
  /// Every mutation of [_tracks] must go through this or
  /// [_invalidateTrackIndex], otherwise [trackById] serves a stale object.
  void _putTrack(Track track) {
    final int existingIndex = _tracks.indexWhere(
      (Track item) => item.id == track.id,
    );
    if (existingIndex >= 0) {
      _tracks[existingIndex] = track;
    } else {
      _tracks.add(track);
    }
    _invalidateTrackIndex();
  }

  /// Repairs a stale offline marker after Android removed the cached file.
  /// The catalog identity and user state stay intact so online playback can
  /// resolve the track again immediately.
  Future<void> clearMissingDownloadedCatalogTrack(String trackId) async {
    await initialize();
    final Track? existing = _trackByOwnId(trackId);
    if (existing == null || !existing.isDownloaded) return;
    final Track repaired = Track(
      id: existing.id,
      title: existing.title,
      artist: existing.artist,
      filePath: '',
      album: existing.album,
      duration: existing.duration,
      artworkPath: existing.artworkPath,
      artworkUrl: existing.artworkUrl,
      catalogId: existing.catalogId,
      sourceUrl: existing.sourceUrl,
      isLiked: existing.isLiked,
      lastPlayed: existing.lastPlayed,
      isLocal: existing.isLocal,
      isDownloaded: false,
      isStoredOnServer: existing.isStoredOnServer,
      sourceFileSizeBytes: existing.sourceFileSizeBytes,
      sourceModifiedAtMs: existing.sourceModifiedAtMs,
    );
    _putTrack(repaired);
    _replaceTrackInCurrentPlaylist(repaired);
    await _saveTrack(repaired);
    notifyListeners();
  }

  void _replaceTrackInCurrentPlaylist(Track updated) {
    if (!_currentPlaylist.any((Track track) => track.id == updated.id)) return;
    _currentPlaylist = List<Track>.unmodifiable(
      _currentPlaylist.map(
        (Track track) => track.id == updated.id ? updated : track,
      ),
    );
    _playlistRevision += 1;
  }

  Future<void> hydrateCatalogTracks(List<CatalogTrack> tracks) async {
    final String? targetAccountId = _accountId;
    await initialize();
    if (targetAccountId == null || targetAccountId != _accountId) return;
    // Server hydration is a merge, not an ownership snapshot. Direct
    // SoundCloud discoveries belong to the device library even when the
    // backend was offline and therefore does not know them yet.
    final List<Track> hydrated = <Track>[];
    for (final CatalogTrack track in tracks) {
      hydrated.add(_upsertCatalogTrack(track, markPlayed: false));
    }
    // A merge only changes the rows it touched, so it does not need a full
    // account rewrite either.
    await _saveTracks(hydrated);
    notifyListeners();
  }

  Track _upsertCatalogTrack(
    CatalogTrack track, {
    String? artworkPath,
    required bool markPlayed,
  }) {
    final Track? existing = _trackByOwnId(track.id);
    final Track remembered = Track(
      id: track.id,
      title: track.title,
      artist: track.artist,
      // Playback URLs are intentionally not persisted: SoundCloud streams and
      // signed server media links expire and must be resolved again by ID.
      filePath: existing?.isDownloaded == true ? existing!.filePath : '',
      duration: track.duration,
      artworkPath: artworkPath ?? existing?.artworkPath,
      artworkUrl: track.artworkUrl,
      isLocal: false,
      catalogId: track.id,
      sourceUrl: track.sourceUrl ?? existing?.sourceUrl,
      isStoredOnServer: track.isStored,
      isDownloaded: existing?.isDownloaded ?? false,
      isLiked: existing?.isLiked ?? false,
      lastPlayed: markPlayed ? DateTime.now() : existing?.lastPlayed,
    );
    _putTrack(remembered);
    _replaceTrackInCurrentPlaylist(remembered);
    return remembered;
  }

  List<Track> get recentlyPlayed {
    final List<Track>? cached = _recentlyPlayedCache;
    if (cached != null) return cached;
    final bool deviceTracksAllowed =
        _libraryPreferences?.deviceTracksInRecent ?? false;
    final List<Track> recent = _uniqueTracks(
      _tracks.where(
        (Track track) =>
            track.lastPlayed != null && (!track.isLocal || deviceTracksAllowed),
      ),
    );
    recent.sort((Track a, Track b) {
      final DateTime? aTime = a.lastPlayed;
      final DateTime? bTime = b.lastPlayed;
      if (aTime == null || bTime == null) return 0;
      return bTime.compareTo(aTime);
    });
    return _recentlyPlayedCache = recent.take(20).toList();
  }

  List<Track> tracksForPlaylist(Playlist playlist) {
    final List<Track>? cached = _playlistTracksCache[playlist.id];
    if (cached != null) return cached;
    final Map<String, Track> byId = _trackIndexByOwnId;
    final List<Track> resolved = playlist.trackIds
        .map((String id) => byId[id])
        .whereType<Track>()
        .toList(growable: false);
    return _playlistTracksCache[playlist.id] = resolved;
  }

  List<Track> get filteredTracks {
    if (_searchQuery.isEmpty) return _tracks;
    final String query = _searchQuery.toLowerCase();
    return _tracks.where((Track t) {
      return t.title.toLowerCase().contains(query) ||
          t.artist.toLowerCase().contains(query) ||
          (t.album?.toLowerCase().contains(query) ?? false);
    }).toList();
  }

  Future<void> initialize() async {
    if (_isInitialized) return;
    final int generation = _accountGeneration;
    final String? targetAccountId = _accountId;
    _initializationFuture ??= _loadFromStorage(
      accountId: targetAccountId,
      generation: generation,
    );
    await _initializationFuture;
  }

  /// Changes the in-memory and durable library namespace.
  ///
  /// A signed-out session intentionally has no persistent anonymous library:
  /// its state is empty until a concrete account becomes active. Device audio
  /// can be discovered independently by each account without sharing likes,
  /// history or playlists.
  Future<void> switchAccount(String? accountId) async {
    final String? normalized = _normalizeAccountId(accountId);
    if (_accountId == normalized) {
      await initialize();
      return;
    }

    _accountGeneration++;
    _scanRunId++;
    _isScanCancelled = true;
    _accountId = normalized;
    _initializationFuture = null;
    _resetInMemoryState();
    notifyListeners();
    await initialize();
  }

  Future<void> deleteAccountData(String accountId) async {
    final String? normalized = _normalizeAccountId(accountId);
    if (normalized == null) return;
    if (_accountId == normalized) await switchAccount(null);

    // Every queued save captures its original account and snapshot. Waiting
    // here prevents an older write from recreating rows after deletion.
    await _saveQueue;
    await _libraryStore.deleteAccount(normalized);
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.remove(librarySnapshotKeyForAccount(normalized));
    await prefs.remove(libraryBackupKeyForAccount(normalized));

    final String segment = libraryAccountStorageSegment(normalized);
    if (prefs.getString(_legacyClaimKey) == segment) {
      await prefs.remove(_legacyLibrarySnapshotKey);
      await prefs.remove(_legacyLibraryBackupKey);
      await prefs.remove(_legacyTracksKey);
      await prefs.remove(_legacyPlaylistsKey);
      await prefs.remove(_legacyClaimKey);
    }

    try {
      final Directory appDir = await _documentsDirectoryProvider();
      final Directory artworkDir = _accountArtworkDirectory(appDir, normalized);
      if (await artworkDir.exists()) await artworkDir.delete(recursive: true);
    } catch (error, stackTrace) {
      await ErrorLogService.record(
        'LibraryController.deleteAccountData',
        error,
        stackTrace,
      );
    }
    try {
      await _artworkCacheClearer();
    } catch (error, stackTrace) {
      await ErrorLogService.record(
        'LibraryController.deleteAccountArtworkCache',
        error,
        stackTrace,
      );
    }
    try {
      await _catalogAudioCacheClearer(normalized);
    } catch (error, stackTrace) {
      await ErrorLogService.record(
        'LibraryController.deleteAccountAudioCache',
        error,
        stackTrace,
      );
    }
  }

  void _resetInMemoryState() {
    _tracks = <Track>[];
    _invalidateTrackIndex();
    _playlists = <Playlist>[];
    _currentPlaylist = const <Track>[];
    _currentTrackIndex = -1;
    _playlistRevision += 1;
    _searchQuery = '';
    _isInitialized = false;
    _isLoading = false;
    _lastError = null;
    _scanProgressMessage = null;
    _audioPermissionPermanentlyDenied = false;
  }

  static Directory _accountArtworkDirectory(
    Directory appDirectory,
    String accountId,
  ) => Directory(
    '${appDirectory.path}${Platform.pathSeparator}artworks'
    '${Platform.pathSeparator}accounts'
    '${Platform.pathSeparator}${libraryAccountStorageSegment(accountId)}',
  );

  Future<bool> requestPermissions() async {
    if (_audioPermissionRequest != null || Platform.isAndroid) {
      // Android 13+ (API 33): READ_MEDIA_AUDIO
      // Android 6-12 (API 23-32): READ_EXTERNAL_STORAGE
      final AudioPermissionResult result =
          await (_audioPermissionRequest ?? requestAndroidAudioPermission)();
      _audioPermissionPermanentlyDenied = result.permanentlyDenied;
      return result.granted;
    }
    _audioPermissionPermanentlyDenied = false;
    return true;
  }

  Future<bool> openAudioPermissionSettings() async {
    if (!_audioPermissionPermanentlyDenied) return false;
    final bool opened = await _appSettingsOpener();
    if (!opened) {
      _lastError = 'Не удалось открыть настройки приложения';
      notifyListeners();
    }
    return opened;
  }

  static const int _maxAudioFilesPerScan = 5000;

  static const Set<String> _supportedExtensions = <String>{
    'mp3',
    'wav',
    'ogg',
    'm4a',
    'flac',
  };

  /// Возвращает платформенно-зависимые пути для сканирования музыки.
  /// Android — только ожидаемые пользователем Music/Downloads,
  /// без DCIM/Alarms/Notifications/Ringtones; iOS — документы/Downloads,
  /// десктоп — домашняя музыкальная папка.
  static List<String> _platformMusicPaths() {
    if (Platform.isAndroid) {
      return androidDefaultMusicScanPaths;
    }
    if (Platform.isIOS) {
      // iOS: песочница приложения, пользователь может импортировать через file_selector.
      // App Documents — единственное место, куда можно положить музыку без iTunes.
      return <String>[
        '${Platform.environment['HOME'] ?? ''}/Documents',
        '${Platform.environment['HOME'] ?? ''}/Downloads',
      ];
    }
    // Desktop: Windows / macOS / Linux
    final String home =
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '';
    return <String>[
      if (home.isNotEmpty) '$home/Music',
      if (home.isNotEmpty) '$home/Downloads',
      if (home.isNotEmpty) '$home/Desktop',
    ];
  }

  bool _isSupportedAudioFile(File file) {
    final int dotIndex = file.path.lastIndexOf('.');
    if (dotIndex < 0 || dotIndex == file.path.length - 1) return false;
    final String ext = file.path.substring(dotIndex + 1).toLowerCase();
    return _supportedExtensions.contains(ext);
  }

  void cancelScan() {
    if (!_isLoading) return;
    _isScanCancelled = true;
    _lastError = 'Сканирование остановлено';
    _scanProgressMessage = 'Останавливаем сканирование...';
    notifyListeners();
  }

  Future<void> scanLocalMusic() async {
    if (_isLoading) return;

    await initialize();
    final String? scanAccountId = _accountId;
    if (scanAccountId == null) {
      _lastError = 'Войдите в аккаунт, чтобы создать локальную библиотеку';
      notifyListeners();
      return;
    }

    final int scanId = ++_scanRunId;
    _isLoading = true;
    _isScanCancelled = false;
    _lastError = null;
    _scanProgressMessage = 'Подготовка к сканированию...';
    notifyListeners();

    try {
      late final bool hasPermission;
      if (_scanPermissionRequest != null) {
        _audioPermissionPermanentlyDenied = false;
        hasPermission = await _scanPermissionRequest();
      } else {
        hasPermission = await requestPermissions();
      }

      if (!hasPermission) {
        _lastError = _audioPermissionPermanentlyDenied
            ? 'Доступ к аудио запрещён в настройках Android'
            : 'Нет разрешения на чтение аудио';
        _scanProgressMessage = null;
        debugLog(() => '[LibraryController] Permission denied');
        return;
      }

      final Directory appDir = await _documentsDirectoryProvider();
      final Directory artworkDir = _accountArtworkDirectory(
        appDir,
        scanAccountId,
      );
      if (!await artworkDir.exists()) {
        await artworkDir.create(recursive: true);
      }

      final Map<String, Track> existingById = <String, Track>{
        for (final Track track in _tracks) track.id: track,
      };
      final Map<String, Track> existingByPath = <String, Track>{
        for (final Track track in _tracks)
          if (track.isLocal && track.filePath.trim().isNotEmpty)
            normalizeLocalTrackPath(track.filePath): track,
      };
      final Map<String, String> idAliases = <String, String>{};
      final Map<String, Track> uniqueTracks = <String, Track>{};
      final Map<String, File> candidateFiles = <String, File>{};
      int traversalErrors = 0;
      int metadataErrors = 0;
      int scannedFiles = 0;
      int traversedEntries = 0;
      int foundAudioFiles = 0;
      int reusedMetadataFiles = 0;
      bool reachedLimit = false;
      bool reachedTraversalEntryLimit = false;
      bool reachedTraversalTimeLimit = false;
      bool shouldStop = false;
      final Stopwatch progressClock = Stopwatch()..start();
      final Stopwatch traversalClock = Stopwatch()..start();
      var lastProgressNotificationMs = 0;
      var lastProgressNotificationCount = 0;

      final List<String> musicPaths =
          _musicPathsProvider?.call() ?? _platformMusicPaths();
      for (final String path in musicPaths) {
        if (_isScanCancelled || scanId != _scanRunId || shouldStop) break;
        _scanProgressMessage = 'Проверяем ${crossPlatformBasename(path)}...';
        notifyListeners();
        final Directory musicDir = Directory(path);
        try {
          if (!await musicDir.exists()) continue;
        } catch (e, stackTrace) {
          traversalErrors++;
          await ErrorLogService.record(
            'LibraryController.exists:$path',
            e,
            stackTrace,
          );
          continue;
        }

        Stream<FileSystemEntity> entities;
        try {
          entities = musicDir.list(recursive: true, followLinks: false);
        } catch (e, stackTrace) {
          traversalErrors++;
          await ErrorLogService.record(
            'LibraryController.list:$path',
            e,
            stackTrace,
          );
          continue;
        }

        await for (final FileSystemEntity entity in entities.handleError((
          Object error,
          StackTrace stackTrace,
        ) async {
          traversalErrors++;
          await ErrorLogService.record(
            'LibraryController.scanStream:$path',
            error,
            stackTrace,
          );
        })) {
          if (_isScanCancelled || scanId != _scanRunId) {
            shouldStop = true;
            break;
          }
          if (traversedEntries >= _maxTraversalEntries) {
            reachedTraversalEntryLimit = true;
            shouldStop = true;
            break;
          }
          if (traversalClock.elapsed >= _maxTraversalDuration) {
            reachedTraversalTimeLimit = true;
            shouldStop = true;
            break;
          }
          traversedEntries += 1;
          if (entity is! File || !_isSupportedAudioFile(entity)) continue;

          final String normalizedPath = normalizeLocalTrackPath(entity.path);
          if (candidateFiles.containsKey(normalizedPath)) continue;
          if (candidateFiles.length >= _maxAudioFilesPerScan) {
            reachedLimit = true;
            shouldStop = true;
            break;
          }
          candidateFiles[normalizedPath] = entity;
          scannedFiles = candidateFiles.length;
          final int elapsedMs = progressClock.elapsedMilliseconds;
          if (scannedFiles - lastProgressNotificationCount >= 100 &&
              elapsedMs - lastProgressNotificationMs >= 200) {
            lastProgressNotificationCount = scannedFiles;
            lastProgressNotificationMs = elapsedMs;
            _scanProgressMessage = 'Подготовлено $scannedFiles аудиофайлов...';
            notifyListeners();
          }
        }
      }

      Future<_LocalScanResult> processCandidate(File entity) async {
        try {
          final FileStat stat = await entity.stat();
          final int fileSize = stat.size;
          if (fileSize <= 0) {
            return (
              track: null,
              oldId: null,
              metadataError: false,
              fileError: false,
              reusedMetadata: false,
            );
          }

          final String fileName = _getFileNameWithoutExtension(entity.path);
          final String normalizedPath = normalizeLocalTrackPath(entity.path);
          final String id = stableLocalTrackId(entity.path);
          final Track? existing =
              existingById[id] ?? existingByPath[normalizedPath];
          final int modifiedAtMs = stat.modified.millisecondsSinceEpoch;
          final bool artworkStillExists =
              existing?.artworkPath == null ||
              await File(existing!.artworkPath!).exists();
          final bool canReuseMetadata =
              existing != null &&
              existing.sourceFileSizeBytes == fileSize &&
              existing.sourceModifiedAtMs == modifiedAtMs &&
              artworkStillExists;

          if (canReuseMetadata) {
            return (
              track: Track(
                id: id,
                title: existing.title,
                artist: existing.artist,
                album: existing.album,
                duration: existing.duration,
                filePath: entity.path,
                artworkPath: existing.artworkPath,
                artworkUrl: existing.artworkUrl,
                catalogId: existing.catalogId,
                isLiked: existing.isLiked,
                lastPlayed: existing.lastPlayed,
                isLocal: true,
                isDownloaded: existing.isDownloaded,
                isStoredOnServer: existing.isStoredOnServer,
                sourceFileSizeBytes: fileSize,
                sourceModifiedAtMs: modifiedAtMs,
              ),
              oldId: existing.id == id ? null : existing.id,
              metadataError: false,
              fileError: false,
              reusedMetadata: true,
            );
          }

          String title = existing?.title ?? fileName;
          String artist = existing?.artist ?? 'Неизвестный исполнитель';
          String? album = existing?.album;
          Duration? duration = existing?.duration;
          String? artworkPath;
          var metadataFailed = false;

          try {
            final AudioMetadata metadata = await _metadataReader(
              entity.path,
            ).timeout(const Duration(seconds: 8));
            title = metadata.title?.isNotEmpty == true
                ? metadata.title!
                : fileName;
            artist = metadata.artist?.isNotEmpty == true
                ? metadata.artist!
                : 'Неизвестный исполнитель';
            album = metadata.album;
            duration = metadata.durationMs == null
                ? null
                : Duration(milliseconds: metadata.durationMs!);

            final List<int>? picture = metadata.picture;
            if (picture != null && picture.isNotEmpty) {
              final File artworkFile = File('${artworkDir.path}/$id.jpg');
              if (!await artworkFile.exists()) {
                await artworkFile.writeAsBytes(picture, flush: false);
              }
              artworkPath = artworkFile.path;
            }
          } catch (e, stackTrace) {
            metadataFailed = true;
            await ErrorLogService.record(
              'LibraryController.metadata',
              e,
              stackTrace,
            );
            if (existing == null) {
              final List<String> parts = fileName.split(' - ');
              if (parts.length > 1) {
                artist = parts.first.trim();
                title = parts.sublist(1).join(' - ').trim();
              }
            }
          }

          return (
            track: Track(
              id: id,
              title: title,
              artist: artist,
              album: album,
              duration: duration,
              filePath: entity.path,
              artworkPath: artworkPath ?? existing?.artworkPath,
              artworkUrl: existing?.artworkUrl,
              catalogId: existing?.catalogId,
              isLiked: existing?.isLiked ?? false,
              lastPlayed: existing?.lastPlayed,
              isLocal: true,
              isDownloaded: existing?.isDownloaded ?? false,
              isStoredOnServer: existing?.isStoredOnServer ?? false,
              sourceFileSizeBytes: metadataFailed ? null : fileSize,
              sourceModifiedAtMs: metadataFailed ? null : modifiedAtMs,
            ),
            oldId: existing != null && existing.id != id ? existing.id : null,
            metadataError: metadataFailed,
            fileError: false,
            reusedMetadata: false,
          );
        } catch (e, stackTrace) {
          await ErrorLogService.record('LibraryController.file', e, stackTrace);
          return (
            track: null,
            oldId: null,
            metadataError: false,
            fileError: true,
            reusedMetadata: false,
          );
        }
      }

      lastProgressNotificationCount = 0;
      lastProgressNotificationMs = progressClock.elapsedMilliseconds;
      final List<_LocalScanResult>
      scanResults = await boundedConcurrentMap<File, _LocalScanResult>(
        candidateFiles.values.toList(growable: false),
        maxConcurrent: _metadataConcurrency,
        shouldContinue: () =>
            !_isScanCancelled &&
            scanId == _scanRunId &&
            scanAccountId == _accountId,
        operation: processCandidate,
        onCompleted: (int completed, int total) {
          final int elapsedMs = progressClock.elapsedMilliseconds;
          final bool countDue = completed - lastProgressNotificationCount >= 50;
          final bool timeDue = elapsedMs - lastProgressNotificationMs >= 200;
          if ((completed == total || (countDue && timeDue)) &&
              scanId == _scanRunId &&
              scanAccountId == _accountId) {
            lastProgressNotificationCount = completed;
            lastProgressNotificationMs = elapsedMs;
            _scanProgressMessage =
                'Обработано $completed из $total аудиофайлов';
            notifyListeners();
          }
        },
      );
      for (final _LocalScanResult result in scanResults) {
        if (result.fileError) traversalErrors += 1;
        if (result.metadataError) metadataErrors += 1;
        if (result.reusedMetadata) reusedMetadataFiles += 1;
        final Track? track = result.track;
        if (track == null) continue;
        foundAudioFiles += 1;
        uniqueTracks[normalizeLocalTrackPath(track.filePath)] = track;
        if (result.oldId != null) idAliases[result.oldId!] = track.id;
      }

      if (scanId != _scanRunId || scanAccountId != _accountId) return;
      if (_isScanCancelled) {
        // A cancelled scan is transactional from the controller's point of
        // view: native reads that had already started are drained, but their
        // partial result never replaces the last complete library snapshot.
        _lastError = 'Сканирование остановлено';
        _scanProgressMessage = null;
        return;
      }

      final bool completeScan =
          !reachedLimit &&
          !reachedTraversalEntryLimit &&
          !reachedTraversalTimeLimit &&
          traversalErrors == 0;
      final Map<String, Track> mergedTracks = <String, Track>{
        for (final Track track in uniqueTracks.values) track.id: track,
      };
      // A device scan only owns local discoveries. Server-catalog entries must
      // survive a successful scan just as they survive a partial one.
      for (final Track track in _tracks.where((Track item) => !item.isLocal)) {
        mergedTracks.putIfAbsent(track.id, () => track);
      }
      if (!completeScan) {
        // При частичном/ошибочном обходе сохраняем ранее известные записи:
        // отсутствие файла в таком проходе ещё не означает, что он удалён.
        for (final Track track in _tracks) {
          mergedTracks.putIfAbsent(track.id, () => track);
        }
      }
      _tracks = mergedTracks.values.toList()
        ..sort(
          (Track a, Track b) =>
              a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
      _invalidateTrackIndex();

      if (idAliases.isNotEmpty) {
        migratePlaylistTrackIds(_playlists, idAliases);
        final String? selectedId = currentTrack?.id;
        _currentPlaylist = List<Track>.unmodifiable(
          _currentPlaylist.map((Track track) {
            final String migratedId = idAliases[track.id] ?? track.id;
            return mergedTracks[migratedId] ?? track;
          }),
        );
        _playlistRevision += 1;
        if (selectedId != null) {
          final String migratedSelectedId = idAliases[selectedId] ?? selectedId;
          _currentTrackIndex = _currentPlaylist.indexWhere(
            (Track track) => track.id == migratedSelectedId,
          );
        }
      }

      if (completeScan) {
        await _deleteOrphanedArtwork(artworkDir);
      }

      if (reachedLimit) {
        _lastError =
            'Сканирование остановлено после $_maxAudioFilesPerScan аудиофайлов';
      } else if (reachedTraversalEntryLimit) {
        _lastError =
            'Сканирование остановлено после $_maxTraversalEntries элементов файловой системы';
      } else if (reachedTraversalTimeLimit) {
        _lastError =
            'Сканирование остановлено по лимиту времени. Уже найденные треки сохранены';
      } else if (_tracks.isEmpty) {
        _lastError = traversalErrors > 0
            ? 'Музыка не найдена. Некоторые папки были недоступны.'
            : 'Музыка не найдена';
      } else if (traversalErrors > 0) {
        _lastError = 'Сканирование завершено, но часть файлов была пропущена';
      } else if (metadataErrors > 0) {
        _lastError = 'Некоторые треки добавлены без метаданных';
      }

      _scanProgressMessage = _tracks.isEmpty
          ? null
          : 'Готово: найдено ${_tracks.length} треков';

      debugLog(
        () =>
            '[LibraryController] Scan complete: ${_tracks.length} tracks found, '
            'entries=$traversedEntries candidates=$scannedFiles '
            'audio=$foundAudioFiles reused=$reusedMetadataFiles '
            'traversalErrors=$traversalErrors metadataErrors=$metadataErrors '
            'audioLimit=$reachedLimit entryLimit=$reachedTraversalEntryLimit '
            'timeLimit=$reachedTraversalTimeLimit cancelled=$_isScanCancelled',
      );
      await _replaceStoredAccount();
    } catch (e, stackTrace) {
      _lastError = 'Ошибка сканирования музыки';
      _scanProgressMessage = null;
      debugLog(() => '[LibraryController] Error scanning music: $e');
      await ErrorLogService.record(
        'LibraryController.scanLocalMusic',
        e,
        stackTrace,
      );
    } finally {
      if (scanId == _scanRunId) {
        _isLoading = false;
        if (_scanProgressMessage != null &&
            !_scanProgressMessage!.startsWith('Готово')) {
          _scanProgressMessage = null;
        }
        notifyListeners();
      }
    }
  }

  void addTracks(List<Track> tracks) {
    _tracks.addAll(tracks);
    _invalidateTrackIndex();
    notifyListeners();
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    notifyListeners();
  }

  Future<void> toggleLike(String trackId) async {
    final Track? track = _trackByOwnId(trackId);
    if (track != null) {
      track.isLiked = !track.isLiked;
      if (_currentPlaylist.any((Track item) => item.id == trackId)) {
        _playlistRevision += 1;
      }
      await _saveTrack(track);
      notifyListeners();
    }
  }

  Future<void> markAsPlayed(String trackId) async {
    final Track? track = _trackByOwnId(trackId);
    if (track != null) {
      track.lastPlayed = DateTime.now();
      await _saveTrack(track);
      notifyListeners();
    }
  }

  /// Attaches an artwork file path to a track (e.g. a cover fetched during a
  /// playlist import). No-op for unknown ids so import flows never crash on
  /// a library that was swapped mid-run.
  ///
  /// A re-downloaded cover lands at the same deterministic cache path, so an
  /// unchanged path is not skipped: the file may only now exist on disk and
  /// the UI must repaint.
  Future<void> setTrackArtworkPath(String trackId, String artworkPath) async {
    final Track? existing = _trackByOwnId(trackId);
    if (existing == null) return;
    if (existing.artworkPath == artworkPath) {
      notifyListeners();
      return;
    }
    final Track updated = Track(
      id: existing.id,
      title: existing.title,
      artist: existing.artist,
      filePath: existing.filePath,
      album: existing.album,
      duration: existing.duration,
      artworkPath: artworkPath,
      artworkUrl: existing.artworkUrl,
      catalogId: existing.catalogId,
      sourceUrl: existing.sourceUrl,
      isLiked: existing.isLiked,
      lastPlayed: existing.lastPlayed,
      isLocal: existing.isLocal,
      isDownloaded: existing.isDownloaded,
      isStoredOnServer: existing.isStoredOnServer,
      sourceFileSizeBytes: existing.sourceFileSizeBytes,
      sourceModifiedAtMs: existing.sourceModifiedAtMs,
    );
    _putTrack(updated);
    _replaceTrackInCurrentPlaylist(updated);
    _recentlyPlayedCache = null;
    _downloadedTracksCache = null;
    await _saveTrack(updated);
    notifyListeners();
  }

  // Установить текущий плейлист и трек
  void setCurrentPlaylist(List<Track> playlist, String trackId) {
    _currentPlaylist = List<Track>.unmodifiable(playlist);
    _currentTrackIndex = playlist.indexWhere((Track t) => t.id == trackId);
    _playlistRevision += 1;
    notifyListeners();
  }

  // Получить следующий трек
  Track? getNextTrack() {
    if (_currentPlaylist.isEmpty) return null;

    // Если это последний трек, начинаем с начала
    if (_currentTrackIndex >= _currentPlaylist.length - 1) {
      _currentTrackIndex = 0;
    } else {
      _currentTrackIndex++;
    }

    notifyListeners();
    return currentTrack;
  }

  // Получить предыдущий трек
  Track? getPreviousTrack() {
    if (_currentPlaylist.isEmpty) return null;

    // Если это первый трек, переходим к последнему
    if (_currentTrackIndex <= 0) {
      _currentTrackIndex = _currentPlaylist.length - 1;
    } else {
      _currentTrackIndex--;
    }

    notifyListeners();
    return currentTrack;
  }

  // Очистить текущий плейлист
  void clearCurrentPlaylist() {
    _currentPlaylist = const <Track>[];
    _currentTrackIndex = -1;
    _playlistRevision += 1;
    notifyListeners();
  }

  Future<void> createPlaylist(String name) async {
    final Playlist playlist = Playlist(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      name: name,
      trackIds: <String>[],
    );
    _playlists.add(playlist);
    await _savePlaylist(playlist);
    notifyListeners();
  }

  Future<void> addToPlaylist(String playlistId, String trackId) async {
    final Playlist? playlist = _playlists.cast<Playlist?>().firstWhere(
      (Playlist? p) => p?.id == playlistId,
      orElse: () => null,
    );
    if (playlist != null && !playlist.trackIds.contains(trackId)) {
      playlist.trackIds.add(trackId);
      await _savePlaylist(playlist);
      notifyListeners();
    }
  }

  String _getFileNameWithoutExtension(String path) {
    return crossPlatformBasenameWithoutExtension(path);
  }

  Future<void> _deleteOrphanedArtwork(Directory artworkDir) async {
    final Set<String> referenced = _tracks
        .map((Track track) => track.artworkPath)
        .whereType<String>()
        .toSet();
    try {
      await for (final FileSystemEntity entity in artworkDir.list()) {
        if (entity is File && !referenced.contains(entity.path)) {
          await entity.delete();
        }
      }
    } catch (e, stackTrace) {
      await ErrorLogService.record(
        'LibraryController.cleanupArtwork',
        e,
        stackTrace,
      );
    }
  }

  Future<void> _loadFromStorage({
    required String? accountId,
    required int generation,
  }) async {
    List<Track> loadedTracks = <Track>[];
    List<Playlist> loadedPlaylists = <Playlist>[];
    bool loadedDurableState = false;
    try {
      if (accountId != null) {
        final LibraryAccountData stored = await _libraryStore.loadAccount(
          accountId,
        );
        if (stored.exists) {
          loadedDurableState = true;
          loadedTracks = stored.tracks;
          loadedPlaylists = stored.playlists;
        } else {
          final SharedPreferences prefs = await SharedPreferences.getInstance();
          final ({List<Track> tracks, List<Playlist> playlists})? legacy =
              await _readLegacyLibrary(prefs, accountId);
          if (legacy == null) {
            // The marker is intentional: corrupt or stale legacy keys must not
            // be reconsidered on every startup, and an empty account is still
            // a real durable library namespace.
            await _libraryStore.ensureAccount(accountId);
          } else {
            // Import is one transaction. Legacy keys are removed only after
            // the database confirms the complete replacement.
            await _libraryStore.replaceAccount(
              accountId,
              legacy.tracks,
              legacy.playlists,
            );
            loadedTracks = legacy.tracks;
            loadedPlaylists = legacy.playlists;
            loadedDurableState = true;
            await _removeMigratedLegacyLibrary(prefs, accountId);
          }
        }

        debugLog(
          () =>
              '[LibraryController] Loaded ${loadedTracks.length} tracks for the active account',
        );
        for (int i = 0; i < loadedTracks.length && i < 3; i++) {
          final Track track = loadedTracks[i];
          if (track.artworkPath != null &&
              !await File(track.artworkPath!).exists()) {
            debugLog(() => '[LibraryController] Stored artwork is missing');
          }
        }
      }
    } catch (e, stackTrace) {
      debugLog(() => '[LibraryController] Error loading from storage: $e');
      await ErrorLogService.record(
        'LibraryController._loadFromStorage',
        e,
        stackTrace,
      );
    } finally {
      if (generation == _accountGeneration && accountId == _accountId) {
        if (loadedDurableState) {
          _tracks = loadedTracks;
          _invalidateTrackIndex();
          _playlists = loadedPlaylists;
        }
        _isInitialized = true;
        notifyListeners();
      }
    }
  }

  Future<({List<Track> tracks, List<Playlist> playlists})?> _readLegacyLibrary(
    SharedPreferences prefs,
    String accountId,
  ) async {
    final String primaryKey = librarySnapshotKeyForAccount(accountId);
    final String backupKey = libraryBackupKeyForAccount(accountId);
    final List<({String label, String? value})> scopedCandidates =
        <({String label, String? value})>[
          (label: 'scoped_primary', value: prefs.getString(primaryKey)),
          (label: 'scoped_backup', value: prefs.getString(backupKey)),
        ];
    final ({List<Track> tracks, List<Playlist> playlists})? scoped =
        await _decodeFirstLegacySnapshot(scopedCandidates);
    if (scoped != null) return scoped;

    final bool hasGlobalLegacy =
        prefs.containsKey(_legacyLibrarySnapshotKey) ||
        prefs.containsKey(_legacyLibraryBackupKey) ||
        prefs.containsKey(_legacyTracksKey) ||
        prefs.containsKey(_legacyPlaylistsKey);
    if (!hasGlobalLegacy) return null;

    final String accountSegment = libraryAccountStorageSegment(accountId);
    final String? claimedBy = prefs.getString(_legacyClaimKey);
    if (claimedBy != null && claimedBy != accountSegment) return null;
    if (claimedBy == null) {
      await prefs.setString(_legacyClaimKey, accountSegment);
    }

    final ({List<Track> tracks, List<Playlist> playlists})? snapshot =
        await _decodeFirstLegacySnapshot(<({String label, String? value})>[
          (
            label: 'global_primary',
            value: prefs.getString(_legacyLibrarySnapshotKey),
          ),
          (
            label: 'global_backup',
            value: prefs.getString(_legacyLibraryBackupKey),
          ),
        ]);
    if (snapshot != null) return snapshot;

    if (prefs.containsKey(_legacyTracksKey) ||
        prefs.containsKey(_legacyPlaylistsKey)) {
      try {
        final Object tracks = jsonDecode(
          prefs.getString(_legacyTracksKey) ?? '[]',
        );
        final Object playlists = jsonDecode(
          prefs.getString(_legacyPlaylistsKey) ?? '[]',
        );
        if (tracks is! List || playlists is! List) {
          throw const FormatException('Legacy library data must be lists');
        }
        return _decodeLegacyLists(tracks, playlists);
      } catch (error, stackTrace) {
        await ErrorLogService.record(
          'LibraryController.snapshot.global_lists',
          error,
          stackTrace,
        );
      }
    }
    return null;
  }

  Future<({List<Track> tracks, List<Playlist> playlists})?>
  _decodeFirstLegacySnapshot(
    List<({String label, String? value})> candidates,
  ) async {
    for (final ({String label, String? value}) candidate in candidates) {
      final String? raw = candidate.value;
      if (raw == null) continue;
      try {
        final Object? parsed = jsonDecode(raw);
        if (parsed is! Map) {
          throw const FormatException('Library snapshot must be an object');
        }
        final Map<String, dynamic> decoded = Map<String, dynamic>.from(parsed);
        if (decoded['tracks'] is! List || decoded['playlists'] is! List) {
          throw const FormatException(
            'Library snapshot must contain tracks and playlists lists',
          );
        }
        return _decodeLegacyLists(
          decoded['tracks'] as List<dynamic>,
          decoded['playlists'] as List<dynamic>,
        );
      } catch (error, stackTrace) {
        await ErrorLogService.record(
          'LibraryController.snapshot.${candidate.label}',
          error,
          stackTrace,
        );
      }
    }
    return null;
  }

  static ({List<Track> tracks, List<Playlist> playlists}) _decodeLegacyLists(
    List<dynamic> decodedTracks,
    List<dynamic> decodedPlaylists,
  ) => (
    tracks: decodedTracks
        .map(
          (dynamic item) => Track.fromJson(
            Map<String, dynamic>.from(item as Map<dynamic, dynamic>),
          ),
        )
        .toList(),
    playlists: decodedPlaylists
        .map(
          (dynamic item) => Playlist.fromJson(
            Map<String, dynamic>.from(item as Map<dynamic, dynamic>),
          ),
        )
        .toList(),
  );

  Future<void> _removeMigratedLegacyLibrary(
    SharedPreferences prefs,
    String accountId,
  ) async {
    await prefs.remove(librarySnapshotKeyForAccount(accountId));
    await prefs.remove(libraryBackupKeyForAccount(accountId));
    final String accountSegment = libraryAccountStorageSegment(accountId);
    final String? claimedBy = prefs.getString(_legacyClaimKey);
    if (claimedBy == null || claimedBy == accountSegment) {
      await prefs.remove(_legacyLibrarySnapshotKey);
      await prefs.remove(_legacyLibraryBackupKey);
      await prefs.remove(_legacyTracksKey);
      await prefs.remove(_legacyPlaylistsKey);
      await prefs.remove(_legacyClaimKey);
    }
  }

  Future<void> _saveTrack(Track track) {
    final String? targetAccountId = _accountId;
    if (targetAccountId == null) return Future<void>.value();
    final Track captured = Track.fromJson(track.toJson());
    return _queueStoreWrite(
      'LibraryController.upsertTrack',
      () => _libraryStore.upsertTrack(targetAccountId, captured),
    );
  }

  /// Persists several tracks in one store transaction.
  ///
  /// Tracks are snapshotted before the queued write runs: the in-memory objects
  /// are mutable and may be replaced by a later upsert while this write waits.
  Future<void> _saveTracks(List<Track> tracks) {
    final String? targetAccountId = _accountId;
    if (targetAccountId == null || tracks.isEmpty) {
      return Future<void>.value();
    }
    final List<Track> captured = tracks
        .map((Track track) => Track.fromJson(track.toJson()))
        .toList(growable: false);
    return _queueStoreWrite(
      'LibraryController.upsertTracks',
      () => _libraryStore.upsertTracks(targetAccountId, captured),
    );
  }

  Future<void> _savePlaylist(Playlist playlist) {
    final String? targetAccountId = _accountId;
    if (targetAccountId == null) return Future<void>.value();
    final Playlist captured = Playlist.fromJson(playlist.toJson());
    return _queueStoreWrite(
      'LibraryController.upsertPlaylist',
      () => _libraryStore.upsertPlaylist(targetAccountId, captured),
    );
  }

  Future<void> _replaceStoredAccount() {
    final String? targetAccountId = _accountId;
    if (targetAccountId == null) return Future<void>.value();
    final List<Track> capturedTracks = _tracks
        .map((Track track) => Track.fromJson(track.toJson()))
        .toList();
    final List<Playlist> capturedPlaylists = _playlists
        .map((Playlist playlist) => Playlist.fromJson(playlist.toJson()))
        .toList();
    return _queueStoreWrite(
      'LibraryController.replaceAccount',
      () => _libraryStore.replaceAccount(
        targetAccountId,
        capturedTracks,
        capturedPlaylists,
      ),
    );
  }

  Future<void> _queueStoreWrite(
    String context,
    Future<void> Function() operation,
  ) {
    final Future<void> save = _saveQueue.then((_) async {
      try {
        await operation();
      } catch (error, stackTrace) {
        debugLog(() => '[LibraryController] Error saving library: $error');
        await ErrorLogService.record(context, error, stackTrace);
      }
    });
    _saveQueue = save.catchError((Object _) {});
    return save;
  }
}
