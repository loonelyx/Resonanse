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
/// Pipeline per track, fully client-side (the same always-on direct
/// SoundCloud path the rest of the app uses):
///
/// 1. `YandexPlaylistClient` reads the playlist page and each track page
///    (title, artist, cover).
/// 2. The cleaned `"artist title"` pair — the SAME parser the search feed
///    uses — becomes the SoundCloud query, so re-upload noise is stripped
///    before matching.
/// 3. The best candidate is picked by comparing the parsed artist+title of
///    the query with each SoundCloud result's parsed metadata; a candidate
///    must match on both to qualify (title always, artist when known).
/// 4. Matches are reported as they arrive so the UI can show live progress;
///    covers are stored through the shared artwork cache by the caller.
class YandexPlaylistImporter {
  YandexPlaylistImporter({
    YandexPlaylistClient? playlistClient,
    this.queryLimit = 5,
    this.interTrackDelay = const Duration(milliseconds: 250),
    this.maxConsecutiveFailures = 25,
  }) : _playlistClient = playlistClient ?? YandexPlaylistClient();

  final YandexPlaylistClient _playlistClient;
  final int queryLimit;
  final Duration interTrackDelay;
  final int maxConsecutiveFailures;

  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
  }

  /// Runs the whole import. [onProgress] fires after every track;
  /// [onTrackMatched] after each successful match (artwork caching can hook
  /// here). Returns everything that matched plus the names that did not.
  Future<YandexImportResult> importPlaylist(
    String playlistUrl, {
    void Function(YandexImportProgress progress)? onProgress,
    void Function(YandexImportedTrack track)? onTrackMatched,
  }) async {
    _cancelled = false;
    final YandexPlaylist playlist = await _playlistClient.loadPlaylist(
      playlistUrl,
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

    for (final YandexPlaylistTrack track in playlist.tracks) {
      if (_cancelled) break;
      if (consecutiveFailures >= maxConsecutiveFailures) {
        debugPrint(
          '[YandexImport] aborting after $consecutiveFailures consecutive failures',
        );
        break;
      }

      final YandexPlaylistTrack info = await _playlistClient.resolveTrack(
        track,
      );
      final String displayTitle = info.title ?? '';
      final String displayArtist = info.artist ?? '';
      final String label = displayArtist.isEmpty || displayTitle.isEmpty
          ? '$displayArtist $displayTitle'.trim()
          : '$displayArtist — $displayTitle';
      if (displayTitle.isEmpty) {
        resolved += 1;
        notFound.add('Трек Яндекс Музыки #$track');
        report(label, failure: 'не удалось прочитать название');
        continue;
      }

      report(label);

      try {
        final CatalogTrack? match = await _findBestMatch(
          artist: displayArtist,
          title: displayTitle,
        );
        resolved += 1;
        if (match == null) {
          notFound.add(label);
          consecutiveFailures += 1;
          report(label, failure: 'не найдено на SoundCloud');
        } else {
          consecutiveFailures = 0;
          final YandexImportedTrack imported = YandexImportedTrack(
            yandex: info,
            catalog: match,
          );
          matched.add(imported);
          onTrackMatched?.call(imported);
          report(label);
        }
      } catch (error) {
        resolved += 1;
        notFound.add(label);
        consecutiveFailures += 1;
        report(label, failure: 'ошибка поиска: $error');
      }

      if (interTrackDelay > Duration.zero) {
        await Future<void>.delayed(interTrackDelay);
      }
    }

    return YandexImportResult(
      playlistTitle: playlist.title,
      matched: matched,
      notFound: notFound,
      cancelled: _cancelled,
    );
  }

  /// Searches SoundCloud for the cleaned `"artist title"` and picks the best
  /// candidate. A candidate qualifies when its parsed title is
  /// indistinguishable from the query's parsed title (and the parsed artist
  /// matches too, when both are known).
  Future<CatalogTrack?> _findBestMatch({
    required String artist,
    required String title,
  }) async {
    final ParsedTrackMetadata query = parseTrackMetadata(
      rawTitle: artist.isEmpty ? title : '$artist — $title',
      rawArtist: artist,
    );
    final String queryText = artist.isEmpty ? title : '$artist $title';
    final List<CatalogTrack> results = await CatalogService.search(
      queryText,
      limit: queryLimit,
    );
    if (results.isEmpty) return null;

    CatalogTrack? best;
    int bestScore = -1;
    for (final CatalogTrack candidate in results) {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: candidate.title,
        rawArtist: candidate.artist,
      );
      int score = 0;
      if (parsed.title.toLowerCase() == query.title.toLowerCase()) {
        score += 2;
      } else if (_normalizedContains(parsed.title, query.title)) {
        score += 1;
      } else {
        continue;
      }
      final String queryArtist = query.artist.toLowerCase();
      final String candidateArtist = parsed.artist.toLowerCase();
      if (queryArtist.isNotEmpty && candidateArtist.isNotEmpty) {
        if (candidateArtist == queryArtist) {
          score += 2;
        } else if (_normalizedContains(candidateArtist, queryArtist) ||
            _normalizedContains(queryArtist, candidateArtist)) {
          score += 1;
        } else {
          // Same title but a clearly different author: likely a re-upload of
          // another artist's track — not our recording.
          continue;
        }
      }
      // Prefer popular copies: playback count breaks title/artist ties.
      score += candidate.playbackCount == null
          ? 0
          : (candidate.playbackCount! > 1000000 ? 1 : 0);
      if (score > bestScore) {
        bestScore = score;
        best = candidate;
      }
    }
    return best;
  }

  /// Case/punctuation-insensitive containment on word-normalized strings.
  static bool _normalizedContains(String haystack, String needle) {
    String fold(String value) => value
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final String h = fold(haystack);
    final String n = fold(needle);
    if (h.isEmpty || n.isEmpty) return false;
    return h.contains(n) || n.contains(h);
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
