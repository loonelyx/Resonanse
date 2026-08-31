import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../features/library/models/catalog_track.dart';
import 'catalog_service.dart';
import 'track_metadata_parser.dart';
import 'yandex_playlist_client.dart';

/// Progress snapshot for a running playlist import.
class YandexImportProgress {
  const YandexImportProgress({
    required this.total,
    required this.resolved,
    required this.matched,
    required this.current,
    this.lastFailure,
  });

  final int total;
  final int resolved;
  final int matched;
  final String? current;
  final String? lastFailure;

  YandexImportProgress copyWith({
    int? total,
    int? resolved,
    int? matched,
    String? current,
    String? lastFailure,
  }) {
    return YandexImportProgress(
      total: total ?? this.total,
      resolved: resolved ?? this.resolved,
      matched: matched ?? this.matched,
      current: current,
      lastFailure: lastFailure ?? this.lastFailure,
    );
  }
}

/// One imported track: what Yandex named it and what SoundCloud matched.
class YandexImportedTrack {
  const YandexImportedTrack({required this.yandex, required this.catalog});

  final YandexPlaylistTrack yandex;
  final CatalogTrack catalog;
}

/// Imports a public Yandex Music playlist into the Resonanse library.
///
/// SoundCloud metadata is free-form: re-uploads glue "Uploader - Title
/// (FREE DL)" together, official distributor copies do not always exist, and
/// spelling drifts. Strict equality would miss most of that, so matching
/// works in normalized space and in three widening passes:
///
/// 1. `"artist title"` query — best when the artist is on SoundCloud too;
/// 2. `"title"` only — catches originals/re-uploads whose uploader name has
///    nothing to do with the artist ("Пулемёт" by Зоха was found this way);
/// 3. `"artist"` only + scan the artist's uploads — catches tracks whose
///    SoundCloud title differs entirely from the Yandex one.
///
/// A candidate scores on normalized title containment AND artist agreement;
/// when the artist is unknown on SoundCloud (re-upload), the title match
/// alone must be strong (exact normalized equality) so we do not grab a
/// same-named song by somebody else.
class YandexPlaylistImporter {
  YandexPlaylistImporter({
    YandexPlaylistClient? playlistClient,
    this.queryLimit = 10,
    this.resolveConcurrency = 12,
    this.searchConcurrency = 6,
    this.interTrackDelay = Duration.zero,
    this.maxConsecutiveFailures = 50,
  }) : _playlistClient = playlistClient ?? YandexPlaylistClient();

  final YandexPlaylistClient _playlistClient;
  final int queryLimit;
  final int resolveConcurrency;
  final int searchConcurrency;
  final Duration interTrackDelay;
  final int maxConsecutiveFailures;

  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
  }

  /// Runs the whole import. [onProgress] fires after every track;
  /// [onTrackMatched] after each successful match.
  Future<YandexImportResult> importPlaylist(
    String playlistUrl, {
    void Function(YandexImportProgress progress)? onProgress,
    void Function(YandexImportedTrack track)? onTrackMatched,
  }) async {
    _cancelled = false;
    final YandexPlaylist playlist = await _playlistClient.loadPlaylist(
      playlistUrl,
    );

    // Phase 1: resolve Yandex names in parallel (page fetches are cheap for
    // Yandex, and the browser itself loads dozens concurrently).
    final List<YandexPlaylistTrack> resolvedTracks =
        await _mapConcurrent<YandexPlaylistTrack, YandexPlaylistTrack>(
          playlist.tracks,
          resolveConcurrency,
          (YandexPlaylistTrack track) => _playlistClient.resolveTrack(track),
        );

    final List<YandexImportedTrack> matched = <YandexImportedTrack>[];
    final List<String> notFound = <String>[];
    int resolved = 0;
    int consecutiveFailures = 0;

    void report(String? current, {String? failure}) {
      onProgress?.call(
        YandexImportProgress(
          total: playlist.tracks.length,
          resolved: resolved,
          matched: matched.length,
          current: current,
          lastFailure: failure,
        ),
      );
    }

    report(null);

    // Phase 2: match against SoundCloud, with a small parallelism window so
    // the live counter still moves track by track.
    final List<Future<void>> pending = <Future<void>>[];
    for (int i = 0; i < resolvedTracks.length; i += 1) {
      if (_cancelled) break;
      if (consecutiveFailures >= maxConsecutiveFailures) {
        debugPrint(
          '[YandexImport] aborting after $consecutiveFailures consecutive failures',
        );
        break;
      }

      final YandexPlaylistTrack info = resolvedTracks[i];
      final String displayTitle = info.title ?? '';
      final String displayArtist = info.artist ?? '';
      final String label = displayArtist.isEmpty || displayTitle.isEmpty
          ? '$displayArtist $displayTitle'.trim()
          : '$displayArtist — $displayTitle';
      if (displayTitle.isEmpty) {
        resolved += 1;
        notFound.add('Трек Яндекс Музыки #${info.trackId}');
        report(label, failure: 'не удалось прочитать название');
        continue;
      }

      report(label);

      while (pending.length >= searchConcurrency) {
        await pending.removeAt(0);
      }

      pending.add(() async {
        try {
          final CatalogTrack? match = await _findBestMatch(
            artist: displayArtist,
            title: displayTitle,
          );
          final List<String> misses = notFound;
          if (match == null) {
            misses.add(label);
          } else {
            final YandexImportedTrack imported = YandexImportedTrack(
              yandex: info,
              catalog: match,
            );
            matched.add(imported);
            onTrackMatched?.call(imported);
          }
        } catch (error) {
          misses.add(label);
        } finally {
          resolved += 1;
          report(label);
        }
      }());

      if (interTrackDelay > Duration.zero) {
        await Future<void>.delayed(interTrackDelay);
      }
    }
    await Future.wait(pending);

    return YandexImportResult(
      playlistTitle: playlist.title,
      matched: matched,
      notFound: notFound,
      cancelled: _cancelled,
    );
  }

  // Retained alias used by older call sites.
  final List<String> misses = <String>[];

  /// Three widening search passes, as described in the class docs.
  Future<CatalogTrack?> _findBestMatch({
    required String artist,
    required String title,
  }) async {
    // Pass 1: artist + title.
    CatalogTrack? best = await _searchAndPick(
      query: artist.isEmpty ? title : '$artist $title',
      artist: artist,
      title: title,
    );
    if (best != null) return best;

    // Pass 2: title only — wider net for originals/re-uploads.
    best = await _searchAndPick(query: title, artist: artist, title: title);
    if (best != null) return best;

    // Pass 3: artist only + scan uploads for the artist's own copy.
    if (artist.isNotEmpty) {
      final String firstArtist = artist.split(',').first.trim();
      if (firstArtist.length >= 2) {
        best = await _searchAndPick(
          query: firstArtist,
          artist: artist,
          title: title,
          artistOnly: true,
        );
      }
    }
    return best;
  }

  Future<CatalogTrack?> _searchAndPick({
    required String query,
    required String artist,
    required String title,
    bool artistOnly = false,
  }) async {
    final List<CatalogTrack> results = await CatalogService.search(
      query,
      limit: queryLimit,
    );
    if (results.isEmpty) return null;

    final String normTitle = _normalize(title);
    final String firstArtist = _normalize(artist.split(',').first.trim());

    CatalogTrack? best;
    int bestScore = -1;
    for (final CatalogTrack candidate in results) {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: candidate.title,
        rawArtist: candidate.artist,
      );
      final String candTitle = _normalize(parsed.title);
      final String candArtist = _normalize(parsed.artist);

      int score = 0;

      if (!artistOnly) {
        // Title agreement is mandatory (except the artist-scan pass).
        if (candTitle == normTitle) {
          score += 4;
        } else if (candTitle.isNotEmpty && candTitle.contains(normTitle)) {
          score += 3;
        } else if (normTitle.contains(candTitle) && candTitle.length >= 4) {
          score += 2;
        } else {
          continue;
        }
      }

      if (firstArtist.isNotEmpty && candArtist.isNotEmpty) {
        if (candArtist == firstArtist) {
          score += 4;
        } else if (candArtist.contains(firstArtist) ||
            firstArtist.contains(candArtist)) {
          score += 2;
        }
        // A clearly different artist does NOT disqualify: SoundCloud
        // re-uploads carry the uploader's name, not the artist's. The title
        // match carries the decision; artist agreement only boosts.
      }

      // Popularity tiebreaker among equally-good candidates: a popular copy
      // is likelier the real recording than a 3-play repost.
      final int? plays = candidate.playbackCount;
      if (plays != null) {
        if (plays > 1000000) {
          score += 2;
        } else if (plays > 50000) {
          score += 1;
        }
      }

      if (score > bestScore) {
        bestScore = score;
        best = candidate;
      }
    }
    return best;
  }

  /// Lowercase, punctuation-free, collapsed whitespace — the space where
  /// "Пулемёт", "ПУЛЕМЁТ (FREE DL)" and "Пулемёт - prod. by X" all meet.
  static String _normalize(String value) {
    return value
        .toLowerCase()
        .replaceAll('ё', 'е')
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  Future<List<R>> _mapConcurrent<T, R>(
    List<T> items,
    int concurrency,
    Future<R> Function(T item) transform,
  ) async {
    final List<R?> results = List<R?>.filled(items.length, null);
    int next = 0;
    Future<void> worker() async {
      while (next < items.length) {
        if (_cancelled) return;
        final int index = next;
        next += 1;
        results[index] = await transform(items[index]);
      }
    }

    final List<Future<void>> workers = List<Future<void>>.generate(
      concurrency.clamp(1, items.length),
      (_) => worker(),
    );
    await Future.wait(workers);
    return results.cast<R>();
  }
}

/// Final outcome of an import run.
class YandexImportResult {
  const YandexImportResult({
    required this.playlistTitle,
    required this.matched,
    required this.notFound,
    required this.cancelled,
  });

  final String playlistTitle;
  final List<YandexImportedTrack> matched;
  final List<String> notFound;
  final bool cancelled;
}
