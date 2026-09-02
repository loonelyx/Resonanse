import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// One entry of a Yandex Music playlist: a track reference plus (once
/// resolved) its display name, artist and cover URL.
class YandexPlaylistTrack {
  const YandexPlaylistTrack({
    required this.trackId,
    required this.albumId,
    this.title,
    this.artist,
    this.coverUrl,
  });

  final int trackId;
  final int albumId;
  final String? title;
  final String? artist;
  final String? coverUrl;

  YandexPlaylistTrack copyWith({
    String? title,
    String? artist,
    String? coverUrl,
  }) {
    return YandexPlaylistTrack(
      trackId: trackId,
      albumId: albumId,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      coverUrl: coverUrl ?? this.coverUrl,
    );
  }
}

/// A parsed Yandex Music playlist: owner uid, title and the track references
/// the public page exposes.
class YandexPlaylist {
  const YandexPlaylist({required this.title, required this.tracks});

  final String title;
  final List<YandexPlaylistTrack> tracks;
}

/// Reads PUBLIC Yandex Music playlist pages the way a logged-out browser
/// does and extracts the track list — no account, no scraping of private
/// data, only what Yandex itself renders on the share page.
///
/// How it works (verified against the real share-link format
/// `music.yandex.ru/playlists/lk.<uuid>`):
///
/// 1. The playlist HTML embeds the track references
///    `{"originalIndex":…,"id":<trackId>,"albumId":<albumId>}` inside the
///    Next.js flight payload (`self.__next_f.push` chunks). Titles are not
///    included there — only ids.
/// 2. Each public track page `music.yandex.ru/album/<albumId>/track/<trackId>`
///    serves `og:title` (track name), `og:description` ("Artist • Трек •
///    Year") and cover URLs (`avatars.yandex.net/get-music-content/…/%%`)
///    without authentication. `%%` is the size placeholder.
///
/// All requests are HTTPS, bounded in size and run with a desktop browser
/// user agent; failures on individual tracks never abort the whole import.
class YandexPlaylistClient {
  YandexPlaylistClient({
    http.Client? httpClient,
    this.requestTimeout = const Duration(seconds: 15),
    this.maxPlaylistBytes = 4 * 1024 * 1024,
    this.maxTrackPageBytes = 2 * 1024 * 1024,
  }) : _httpClient = httpClient ?? http.Client();

  final http.Client _httpClient;
  final Duration requestTimeout;
  final int maxPlaylistBytes;
  final int maxTrackPageBytes;

  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
      'AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/128.0.0.0 Safari/537.36';

  /// Parses `music.yandex.ru/playlists/...` links. Returns null for anything
  /// that is not a Yandex Music playlist URL.
  static String? playlistPathFromUrl(String rawUrl) {
    final Uri? uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
      return null;
    }
    final String host = uri.host.toLowerCase();
    if (host != 'music.yandex.ru' && host != 'music.yandex.com') return null;
    final List<String> segments = uri.pathSegments;
    // /playlists/<owner> or /users/<uid>/playlists/<kind>
    if (segments.length >= 2 && segments[0] == 'playlists') {
      return segments.sublist(0, 2).join('/');
    }
    if (segments.length == 4 &&
        segments[0] == 'users' &&
        segments[2] == 'playlists') {
      return segments.join('/');
    }
    return null;
  }

  /// Fetches and parses a public playlist page.
  Future<YandexPlaylist> loadPlaylist(String rawUrl) async {
    final String? path = playlistPathFromUrl(rawUrl);
    if (path == null) {
      throw const FormatException(
        'Ссылка не ведёт на публичный плейлист Яндекс Музыки',
      );
    }
    final String html = await _fetchBounded(
      Uri.parse('https://music.yandex.ru/$path'),
      maxPlaylistBytes,
    );
    return parsePlaylistHtml(html);
  }

  /// Extracts the playlist title and track references from the flight
  /// payload of a playlist page.
  @visibleForTesting
  static YandexPlaylist parsePlaylistHtml(String html) {
    final String payload = _flightPayload(html);

    // Playlist title: "title":"Мне нравится" near "kind"
    final RegExpMatch? titleMatch = RegExp(
      r'"kind":\d+,"title":"((?:[^"\\]|\\.)+)"',
    ).firstMatch(payload);
    String title = titleMatch != null
        ? _decodeJsonString(titleMatch.group(1)!)
        : '';
    if (title.isEmpty) title = 'Плейлист Яндекс Музыки';

    // Track references. Album ids are optional in the pattern (older
    // snapshots omit them); tracks without an album cannot be resolved to a
    // public page and are skipped.
    final List<YandexPlaylistTrack> tracks = <YandexPlaylistTrack>[];
    final Set<String> seen = <String>{};
    for (final RegExpMatch match in RegExp(
      r'\{"originalIndex":\d+,"originalShuffleIndex":\d+,(?:"timestamp":"[^"]*",)?"id":(\d+),"albumId":(\d+)\}',
    ).allMatches(payload)) {
      final int trackId = int.parse(match.group(1)!);
      final int albumId = int.parse(match.group(2)!);
      final String key = '$trackId:$albumId';
      if (trackId <= 0 || albumId <= 0 || !seen.add(key)) continue;
      tracks.add(YandexPlaylistTrack(trackId: trackId, albumId: albumId));
    }
    if (tracks.isEmpty) {
      throw const FormatException(
        'Не удалось прочитать треки плейлиста — возможно, он приватный',
      );
    }
    return YandexPlaylist(title: title, tracks: tracks);
  }

  /// Resolves the display name, artist and cover of one track from its
  /// public page. Returns the enriched copy, or the input unchanged when the
  /// page is unavailable.
  Future<YandexPlaylistTrack> resolveTrack(YandexPlaylistTrack track) async {
    if (track.title != null && track.artist != null) return track;
    try {
      final String html = await _fetchBounded(
        Uri.parse(
          'https://music.yandex.ru/album/${track.albumId}/track/${track.trackId}',
        ),
        maxTrackPageBytes,
      );
      return parseTrackHtml(html, track);
    } catch (_) {
      return track;
    }
  }

  /// Extracts og:title / og:description / cover from a track page.
  @visibleForTesting
  static YandexPlaylistTrack parseTrackHtml(
    String html,
    YandexPlaylistTrack track,
  ) {
    final RegExpMatch? titleMatch = RegExp(
      r'<meta[^>]*property="og:title"[^>]*content="([^"]*)"',
    ).firstMatch(html);
    final RegExpMatch? altTitleMatch = titleMatch == null
        ? RegExp(r'property="og:title" content="([^"]*)"').firstMatch(html)
        : null;
    final RegExpMatch? descMatch = RegExp(
      r'<meta[^>]*property="og:description"[^>]*content="([^"]*)"',
    ).firstMatch(html);

    String? title;
    if (titleMatch != null) {
      title = _decodeHtmlEntities(titleMatch.group(1)!);
    } else if (altTitleMatch != null) {
      title = _decodeHtmlEntities(altTitleMatch.group(1)!);
    }

    // "Хаски • Трек • 2025" -> "Хаски". Yandex prefixes some descriptions
    // with a type word ("Трек • …") when no artist is listed — those are not
    // artist names and must not become one.
    String? artist;
    if (descMatch != null) {
      final String desc = _decodeHtmlEntities(descMatch.group(1)!);
      final int bullet = desc.indexOf('•');
      if (bullet > 0) {
        final String candidate = desc.substring(0, bullet).trim();
        const Set<String> typeWords = <String>{
          'Трек',
          'Плейлист',
          'Альбом',
          'Подкаст',
          'Книга',
        };
        if (candidate.isNotEmpty && !typeWords.contains(candidate)) {
          artist = candidate;
        }
      }
    }

    // Cover: first get-music-content avatar, %% replaced with a size.
    String? coverUrl;
    final RegExpMatch? coverMatch = RegExp(
      r'(avatars\.yandex\.net/get-music-content/[^"\\\s]+?)/%%',
    ).firstMatch(html);
    if (coverMatch != null) {
      coverUrl = 'https://${coverMatch.group(1)}/800x800';
    }

    if (title == null || title.isEmpty) return track;
    return track.copyWith(
      title: title,
      artist: artist == null || artist.isEmpty
          ? 'Неизвестный исполнитель'
          : artist,
      coverUrl: coverUrl,
    );
  }

  Future<String> _fetchBounded(Uri uri, int maxBytes) async {
    final http.Request request = http.Request('GET', uri)
      ..headers['user-agent'] = _userAgent
      ..headers['accept'] = 'text/html,application/xhtml+xml'
      ..headers['accept-language'] = 'ru,en;q=0.9';
    final http.StreamedResponse response = await _httpClient
        .send(request)
        .timeout(requestTimeout);
    if (response.statusCode != 200) {
      throw http.ClientException(
        'Yandex Music вернул ${response.statusCode}',
        uri,
      );
    }
    final BytesBuilder body = BytesBuilder(copy: false);
    await for (final List<int> chunk in response.stream.timeout(
      requestTimeout,
    )) {
      if (body.length + chunk.length > maxBytes) {
        throw http.ClientException('Ответ Яндекс Музыки слишком большой', uri);
      }
      body.add(chunk);
    }
    return utf8.decode(body.takeBytes(), allowMalformed: true);
  }

  /// Joins the Next.js flight payload chunks embedded in a page.
  static String _flightPayload(String html) {
    final StringBuffer payload = StringBuffer();
    final RegExp pushMarker = RegExp(r'self\.__next_f\.push\(');
    for (final Match m in pushMarker.allMatches(html)) {
      final int start = m.end;
      // body shape: [1,"…escaped json string…"]
      final Match? openMatch = RegExp(r'\[1,"').matchAsPrefix(html, start);
      if (openMatch == null) continue;
      int i = openMatch.end;
      while (i < html.length) {
        final String c = html[i];
        if (c == '\\' && i + 1 < html.length) {
          payload.write(html[i]);
          payload.write(html[i + 1]);
          i += 2;
          continue;
        }
        if (c == '"') break;
        payload.write(c);
        i += 1;
      }
    }
    // The joined chunks are one big JSON-escaped string.
    final String raw = payload.toString();
    try {
      return jsonDecode('"$raw"') as String? ?? raw;
    } catch (_) {
      return raw;
    }
  }

  static String _decodeJsonString(String value) {
    try {
      return jsonDecode('"$value"') as String? ?? value;
    } catch (_) {
      return value;
    }
  }

  static String _decodeHtmlEntities(String value) {
    return value
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .trim();
  }
}
