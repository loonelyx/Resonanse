import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../features/library/models/catalog_track.dart';
import '../../features/library/models/track.dart';
import 'artwork_cache_manager.dart';
import 'artwork_file_availability.dart';
import 'catalog_service.dart';
import 'debug_log.dart';

typedef LibraryTracksReader = Future<List<Track>> Function();
typedef MissingArtworkSaver = Future<void> Function(Track track, String path);

/// Re-downloads artwork for tracks whose covers failed to load earlier.
///
/// A cover that failed once used to stay missing forever: the list row kept
/// the placeholder even after connectivity returned (VPN enabled, proxy
/// configured or the CDN block lifted). This coordinator re-attempts those
/// covers in the background, then feeds the resolved file path back into the
/// library so the UI repaints through the normal notifyListeners flow.
///
/// Triggers:
/// - [scheduleOnConnectivityRestored]: the app regains backend connectivity
///   (a working network is the cheapest signal that retries might succeed);
/// - [schedule]: manual reload (a UI affordance).
///
/// The pass is rate-limited and idempotent: tracks already holding a readable
/// disk cover are skipped, failures are retried on the next trigger.
class ArtworkReloadService {
  ArtworkReloadService({
    required LibraryTracksReader readTracks,
    required MissingArtworkSaver saveArtwork,
    ArtworkCacheManager? cacheManager,
    ArtworkFileAvailability? fileAvailability,
    Future<String?> Function(CatalogTrack track)? fetchArtwork,
    this.maxConcurrent = 4,
  }) : _readTracks = readTracks,
       _saveArtwork = saveArtwork,
       _cacheManager = cacheManager ?? ArtworkCacheManager.instance,
       _fileAvailability = fileAvailability ?? ArtworkFileAvailability.instance,
       _fetchArtwork = fetchArtwork ?? CatalogService.cacheArtwork;

  final LibraryTracksReader _readTracks;
  final MissingArtworkSaver _saveArtwork;
  final ArtworkCacheManager _cacheManager;
  final ArtworkFileAvailability _fileAvailability;
  final Future<String?> Function(CatalogTrack track) _fetchArtwork;
  final int maxConcurrent;

  /// Guards the debounce window and the in-flight pass. Set synchronously by
  /// [schedule] so a burst of connectivity events collapses into one pass.
  bool _pending = false;
  bool _running = false;
  DateTime _lastCompletedAt = DateTime.fromMillisecondsSinceEpoch(0);
  Duration _minInterval = const Duration(minutes: 5);
  Future<void> _pass = Future<void>.value();

  /// True while a reload pass is in flight (UI may show a spinner).
  @visibleForTesting
  bool get isRunning => _running;

  /// Debounce: connectivity flaps must not spawn a reload storm.
  @visibleForTesting
  void setMinimumIntervalForTesting(Duration value) => _minInterval = value;

  void scheduleOnConnectivityRestored() {
    schedule(reason: 'connectivity-restored');
  }

  void schedule({String reason = 'manual'}) {
    if (_pending) return;
    final DateTime now = DateTime.now();
    if (reason != 'manual' && now.difference(_lastCompletedAt) < _minInterval) {
      return;
    }
    _pending = true;
    _running = true;
    // The scheduled pass is published into _pass so a caller (and the test
    // hook) can actually await it. Chaining without publishing left
    // drainForTesting() awaiting an already-completed future, which made the
    // observable state depend on how many microtasks a pass happened to take.
    final Future<void> next = _pass
        .then((_) => _run())
        .whenComplete(() => _pending = false);
    _pass = next.then<void>((_) {}, onError: (Object _) {});
    unawaited(_pass);
  }

  /// Runs a pass directly and returns when it settles. Tests must never
  /// observe a half-finished pass.
  @visibleForTesting
  Future<void> runForTesting() {
    final Future<void> next = _pass.then((_) => _run());
    _pass = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// Awaits any in-flight scheduled pass (tests only).
  @visibleForTesting
  Future<void> drainForTesting() => _pass;

  Future<void> _run() async {
    _running = true;
    try {
      final List<Track> tracks = await _readTracks();
      final List<Track> candidates = <Track>[];
      for (final Track track in tracks) {
        final String? catalogId = track.catalogId?.trim();
        if (catalogId == null || catalogId.isEmpty) continue;
        candidates.add(track);
      }
      final List<Track> missing = await _selectMissing(candidates);
      if (missing.isEmpty) return;
      debugLog(
        () => '[ArtworkReload] retrying ${missing.length} missing cover(s)',
      );
      await _runWithConcurrency(missing);
    } catch (error) {
      debugLog(() => '[ArtworkReload] pass failed: $error');
    } finally {
      _running = false;
      _lastCompletedAt = DateTime.now();
    }
  }

  /// Splits the library into tracks that still need a cover.
  ///
  /// The check used to be `File(path).existsSync()` in a loop over the whole
  /// library — the only synchronous filesystem call left in the app, on the UI
  /// isolate, triggered exactly when the network came back. It goes through the
  /// same async availability cache the artwork widgets use, so a path already
  /// known to exist costs nothing and the rest are stat'ed off the UI thread.
  Future<List<Track>> _selectMissing(List<Track> candidates) async {
    final List<Track> missing = <Track>[];
    // Bounded fan-out: a 5000-track library must not open 5000 concurrent stats.
    const int probeBatch = 32;
    for (int start = 0; start < candidates.length; start += probeBatch) {
      final int end = math.min(start + probeBatch, candidates.length);
      final List<Track> batch = candidates.sublist(start, end);
      final List<bool> readable = await Future.wait(
        batch.map(_hasReadableArtwork),
      );
      for (int i = 0; i < batch.length; i += 1) {
        if (!readable[i]) missing.add(batch[i]);
      }
    }
    return missing;
  }

  Future<bool> _hasReadableArtwork(Track track) async {
    final String? path = track.artworkPath?.trim();
    if (path == null || path.isEmpty) return false;
    // The library row may lack the path while the disk cache already holds
    // the cover (downloaded through the search thumbnail, for example).
    return _fileAvailability.exists(path);
  }

  Future<void> _runWithConcurrency(List<Track> tracks) async {
    int index = 0;
    Future<void> worker() async {
      while (index < tracks.length) {
        final Track track = tracks[index++];
        try {
          final String? cached = await _cacheManager.findCatalogArtwork(
            track.catalogId!,
          );
          if (cached != null) {
            await _saveRecoveredArtwork(track, cached);
            continue;
          }
          final String? fetched = await _fetchArtwork(_asCatalogTrack(track));
          if (fetched != null) {
            await _saveRecoveredArtwork(track, fetched);
          }
        } catch (_) {
          // One failed cover must never abort the pass.
        }
      }
    }

    final int workers = maxConcurrent.clamp(1, tracks.length);
    await Future.wait(<Future<void>>[
      for (int i = 0; i < workers; i += 1) worker(),
    ]);
  }

  Future<void> _saveRecoveredArtwork(Track track, String path) async {
    await _saveArtwork(track, path);
    // The path is often deterministic and unchanged. Invalidate its previous
    // missing result so mounted ArtworkImage widgets perform one fresh check.
    _fileAvailability.invalidate(path);
  }

  CatalogTrack _asCatalogTrack(Track track) {
    return CatalogTrack(
      id: track.catalogId!,
      provider: 'soundcloud',
      title: track.title,
      artist: track.artist,
      storageState: track.isStoredOnServer ? 'stored' : 'remote',
      sourceUrl: track.sourceUrl,
      artworkUrl: track.artworkUrl,
      duration: track.duration,
    );
  }
}
