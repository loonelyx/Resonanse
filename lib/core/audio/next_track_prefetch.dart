import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../features/library/models/catalog_track.dart';
import '../../features/library/models/track.dart';
import '../utils/catalog_service.dart';
import 'remembered_catalog_playback.dart';

/// Result of a background prefetch for one upcoming queue track.
@visibleForTesting
class PrefetchedPlayback {
  const PrefetchedPlayback({
    required this.trackId,
    required this.playback,
    required this.resolvedAt,
  });

  final String trackId;
  final CatalogPlayback playback;
  final DateTime resolvedAt;
}

/// Position events arrive several times per second. The lookup itself is cheap
/// when a result is already pending, but repeatedly walking failure backoff maps
/// and the playlist is still needless work on every audio tick.
bool shouldCheckNextTrackPrefetch({
  required String? previousNextTrackId,
  required String? nextTrackId,
  required Duration? previousPosition,
  required Duration position,
  Duration interval = const Duration(seconds: 1),
}) {
  if (nextTrackId == null || nextTrackId != previousNextTrackId) return true;
  if (previousPosition == null) return true;
  // A seek/restart moves the position backwards. Treat it as a new trigger;
  // otherwise the old high-water mark suppresses checks until playback catches
  // up to the pre-seek position.
  if (position < previousPosition) return true;
  return position - previousPosition >= interval;
}

/// Typedefs for injectable dependencies.
typedef NextTrackResolver = Future<CatalogPlayback> Function(Track track);
typedef ArtworkPrefetcher = Future<void> Function(CatalogTrack track);
typedef Clock = DateTime Function();

/// Prefetches the next queue track while the current one is still playing.
///
/// The owner's priority is reliability over latency: every queued catalog
/// track must start no matter the network, and artwork must be on disk before
/// it is shown. While a track plays, this coordinator resolves the playback
/// URL of the next queue entry through the server relay path (which also
/// warms the server-side caches and queues the stored copy) and persists its
/// artwork, so the actual transition plays a warm source instead of paying
/// the full direct-SoundCloud timeout chain on a VPN-less network.
///
/// SoundCloud stream URLs are short-lived, so a prefetched result older than
/// [maxAge] is discarded and re-resolved at transition time.
class NextTrackPrefetch {
  NextTrackPrefetch({
    required NextTrackResolver resolvePlayback,
    required ArtworkPrefetcher prefetchArtwork,
    Clock? clock,
    this.maxAge = const Duration(minutes: 10),
    this.failureRetryBackoff = const Duration(seconds: 30),
  }) : _resolvePlayback = resolvePlayback,
       _prefetchArtwork = prefetchArtwork,
       _clock = clock ?? DateTime.now;

  final NextTrackResolver _resolvePlayback;
  final ArtworkPrefetcher _prefetchArtwork;
  final Clock _clock;
  final Duration maxAge;
  final Duration failureRetryBackoff;

  PrefetchedPlayback? _pending;
  String? _inFlightTrackId;
  Future<void>? _inFlight;
  int _epoch = 0;
  static const int _maxFailedBackoffEntries = 256;

  final Map<String, DateTime> _failedUntil = <String, DateTime>{};

  @visibleForTesting
  int get failedBackoffCountForTesting => _failedUntil.length;

  /// The most recent prefetched playback for [trackId], or null when nothing
  /// was prefetched, it expired, or it belongs to another track.
  @visibleForTesting
  PrefetchedPlayback? peek(String trackId) {
    final PrefetchedPlayback? pending = _pending;
    if (pending == null || pending.trackId != trackId) return null;
    if (_clock().difference(pending.resolvedAt) > maxAge) return null;
    return pending;
  }

  /// Consumes the prefetched playback for [trackId], if still fresh.
  CatalogPlayback? take(String trackId) {
    final PrefetchedPlayback? fresh = peek(trackId);
    if (fresh == null) return null;
    _pending = null;
    return fresh.playback;
  }

  /// Starts a background prefetch for [nextTrack] unless one is already
  /// running for it. Failures are swallowed: prefetch is best-effort and the
  /// normal transition path remains the fallback.
  void schedule(Track? nextTrack) {
    if (nextTrack == null) return;
    final DateTime now = _clock();
    _failedUntil.removeWhere((_, DateTime retryAt) => !now.isBefore(retryAt));
    final String trackId = nextTrack.catalogId ?? nextTrack.id;
    if (_inFlightTrackId == trackId) return;
    if (peek(trackId) != null) return;
    final DateTime? failedUntil = _failedUntil[trackId];
    if (failedUntil != null && _clock().isBefore(failedUntil)) return;
    _inFlightTrackId = trackId;
    final int epoch = _epoch;
    _inFlight = _run(nextTrack, trackId, epoch).whenComplete(() {
      if (_inFlightTrackId == trackId) {
        _inFlightTrackId = null;
      }
    });
  }

  Future<void> _run(Track track, String trackId, int epoch) async {
    try {
      final CatalogPlayback playback = await _resolvePlayback(track);
      if (epoch != _epoch) return;
      if ((playback.effectiveUrl).isEmpty) return;
      _pending = PrefetchedPlayback(
        trackId: trackId,
        playback: playback,
        resolvedAt: _clock(),
      );
      // Artwork is durable (disk cache keyed by catalog id), unlike stream
      // URLs, so caching it is useful even if the audio part goes stale.
      unawaited(_prefetchArtwork(playback.track).catchError((Object _) {}));
    } catch (_) {
      _failedUntil[trackId] = _clock().add(failureRetryBackoff);
      if (_failedUntil.length > _maxFailedBackoffEntries) {
        final String oldestKey = _failedUntil.entries
            .reduce(
              (MapEntry<String, DateTime> a, MapEntry<String, DateTime> b) =>
                  a.value.isBefore(b.value) ? a : b,
            )
            .key;
        _failedUntil.remove(oldestKey);
      }
      // A failed prefetch must never surface: the transition falls back to
      // the normal resolution path.
    }
  }

  /// Waits for any in-flight prefetch (used by tests and shutdown).
  @visibleForTesting
  Future<void> flush() async {
    final Future<void>? pending = _inFlight;
    if (pending != null) await pending;
  }

  /// Drops any prefetched state (queue changed drastically, mode switch).
  void reset() {
    _epoch += 1;
    _pending = null;
    _failedUntil.clear();
    // Keep the in-flight track marker until its old operation settles. This
    // prevents reset()+schedule() from launching a duplicate resolve while
    // the previous network request is still active.
  }
}

/// Builds the default resolver around the production play chain: cached
/// offline file first, then the full relay-aware play resolution.
NextTrackResolver defaultNextTrackResolver({
  required Future<CatalogPlayback> Function(
    String catalogId, {
    CatalogTrack? track,
  })
  play,
  required Future<List<CatalogTrack>> Function(String query, {int limit})
  search,
}) {
  return (Track track) async {
    return resolveRememberedCatalogPlayback(
      track: track,
      play: play,
      search: search,
    );
  };
}
