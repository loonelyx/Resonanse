import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../features/library/models/catalog_track.dart';
import 'artwork_cache_manager.dart';
import 'catalog_audio_cache.dart';
import 'resonanse_api_client.dart';
import 'soundcloud_client.dart';

/// Direct SoundCloud access is ALWAYS on. The owner's model: the client talks
/// to SoundCloud itself whether or not a Resonanse server exists. When a
/// server IS connected it additionally receives copies of played/downloaded
/// tracks (best-effort server-copy flush); without one, nothing is saved
/// anywhere and playback/search/downloads keep working standalone.
const bool directSoundCloudEnabled = true;

class CatalogPlayback {
  const CatalogPlayback({
    required this.track,
    required this.url,
    required this.mode,
  });

  final CatalogTrack track;
  final String url;
  final String mode;
}

/// One page of catalog search results plus the cursor for the next page.
class CatalogSearchPage {
  const CatalogSearchPage({required this.tracks, this.nextOffset});

  final List<CatalogTrack> tracks;

  /// Offset of the next results page, or null when results are exhausted.
  final int? nextOffset;
}

class CatalogService {
  CatalogService._();

  static SoundCloudClient _soundCloud = SoundCloudClient();

  /// Shared keep-alive client for artwork downloads. A fresh client per
  /// artwork paid a full TCP+TLS handshake on every cover — slow on mobile
  /// data and fragile behind VPNs, where extra handshakes multiply failures.
  static final http.Client _artworkHttpClient = http.Client();
  static bool _serverConnected = false;
  static final Map<String, CatalogTrack> _pendingServerCopies =
      <String, CatalogTrack>{};
  static Future<void>? _serverCopyFlush;

  static bool get isServerConnected => _serverConnected;

  static void updateServerConnection(bool connected) {
    _serverConnected = connected;
    if (connected) unawaited(_flushServerCopies());
  }

  /// Convenience wrapper: first page of results only. Used by flows that
  /// resolve one specific track, not by the search UI (which pages through).
  static Future<List<CatalogTrack>> search(
    String query, {
    int limit = 20,
  }) async {
    return (await searchPage(query, limit: limit)).tracks;
  }

  /// One page of search results. Returns the page SoundCloud (direct or via
  /// the Resonanse server) produced for [offset], together with the cursor for
  /// the next page when more results exist.
  static Future<CatalogSearchPage> searchPage(
    String query, {
    int limit = 20,
    int offset = 0,
  }) async {
    final String cleaned = query.trim();
    if (cleaned.length < 2) {
      return const CatalogSearchPage(tracks: <CatalogTrack>[]);
    }
    if (_isSoundCloudUrl(cleaned)) {
      final CatalogTrack resolved = await resolveUrl(cleaned);
      return CatalogSearchPage(tracks: <CatalogTrack>[resolved]);
    }

    if (directSoundCloudEnabled) {
      try {
        final SoundCloudSearchPage direct = await _soundCloud.searchPage(
          cleaned,
          limit: limit,
          offset: offset,
        );
        if (direct.tracks.isNotEmpty || !isServerConnected) {
          return CatalogSearchPage(
            tracks: direct.tracks,
            nextOffset: direct.nextOffset,
          );
        }
      } catch (directError, directStackTrace) {
        if (!isServerConnected) {
          Error.throwWithStackTrace(directError, directStackTrace);
        }
      }
    }
    return _searchPageFromServer(cleaned, limit: limit, offset: offset);
  }

  static Future<CatalogTrack> importUrl(String url) async {
    final String cleaned = url.trim();
    if (!_isSoundCloudUrl(cleaned)) {
      throw const FormatException('Введите корректную HTTPS-ссылку SoundCloud');
    }
    final response = await ResonanseApiClient.postJson(
      '/catalog/import-url',
      <String, dynamic>{'url': cleaned},
    );
    final Map<String, dynamic> payload = _decode(response.body);
    if (response.statusCode != 200 && response.statusCode != 202) {
      throw Exception(_error(payload));
    }
    final Map<String, dynamic>? trackJson =
        payload['track'] as Map<String, dynamic>?;
    if (trackJson == null) {
      throw const FormatException('Сервер не вернул данные трека');
    }
    return CatalogTrack.fromJson(trackJson);
  }

  static Future<CatalogTrack> resolveUrl(String url) async {
    final String cleaned = url.trim();
    if (!_isSoundCloudUrl(cleaned)) {
      throw const FormatException('Введите корректную HTTPS-ссылку SoundCloud');
    }

    if (directSoundCloudEnabled) {
      try {
        return await _soundCloud.resolveUrl(cleaned);
      } catch (directError, directStackTrace) {
        if (!isServerConnected) {
          Error.throwWithStackTrace(directError, directStackTrace);
        }
      }
    }
    final http.Response response = await ResonanseApiClient.postJson(
      '/catalog/resolve-url',
      <String, dynamic>{'url': cleaned},
    );
    final Map<String, dynamic> payload = _decode(response.body);
    if (response.statusCode != 200) throw Exception(_error(payload));
    final Map<String, dynamic>? trackJson =
        payload['track'] as Map<String, dynamic>?;
    if (trackJson == null) {
      throw const FormatException('Сервер не вернул данные трека');
    }
    return CatalogTrack.fromJson(trackJson);
  }

  static Future<CatalogPlayback> play(
    String catalogId, {
    CatalogTrack? track,
    bool? serverConnected,
  }) async {
    if (serverConnected != null) updateServerConnection(serverConnected);
    // Owner's playback order: a connected server is consulted FIRST — if its
    // catalog actually holds this track, the managed server copy is played.
    // Anything else (server absent, track unknown there, or a mere remote
    // proxy) falls back to the always-on direct SoundCloud path, which also
    // schedules a best-effort copy into the server catalog for next time.
    if (isServerConnected) {
      try {
        final CatalogPlayback serverPlayback = await _playFromServer(
          catalogId,
          sourceUrl: track?.sourceUrl,
        );
        if (serverPlayback.track.isStored || serverPlayback.mode == 'managed') {
          return serverPlayback;
        }
        // The server answered without a stored copy (a proxied remote
        // stream): keep the owner's preferred direct path instead.
      } catch (_) {
        // Track not in the server catalog (or server hiccup): direct next.
      }
    }

    final SoundCloudStream stream = await _soundCloud.playback(
      catalogId,
      fallbackTrack: track,
    );
    _scheduleServerCopy(stream.track);
    return CatalogPlayback(
      track: stream.track,
      url: stream.url,
      mode: 'soundcloud',
    );
  }

  /// Downloads a progressive SoundCloud stream into the app-private account
  /// cache. This intentionally bypasses the server: a listener can prepare an
  /// offline copy even while the backend is unavailable.
  static Future<String> downloadToCache({
    required CatalogTrack track,
    required String accountId,
  }) async {
    if (!directSoundCloudEnabled) {
      throw StateError('Прямой каталог отключён для этой сборки');
    }
    final SoundCloudStream stream = await _soundCloud.playback(
      track.id,
      fallbackTrack: track,
    );
    if (stream.protocol.toLowerCase() != 'progressive' ||
        stream.codec?.toLowerCase() != 'mp3') {
      throw const FormatException(
        'Для офлайн-кэша SoundCloud не предоставил progressive MP3',
      );
    }
    final String path = await CatalogAudioCache.instance.download(
      accountId: accountId,
      catalogId: track.id,
      url: stream.url,
    );
    _scheduleServerCopy(stream.track);
    return path;
  }

  static Future<void> syncToServer(CatalogTrack track) {
    _scheduleServerCopy(track);
    return isServerConnected ? _flushServerCopies() : Future<void>.value();
  }

  /// [sourceUrl] lets the server re-resolve a search result whose short-lived
  /// discovery entry has already expired, instead of answering "сначала найдите
  /// трек через поиск" for a track the listener can still see on screen.
  static Future<CatalogPlayback> _playFromServer(
    String catalogId, {
    String? sourceUrl,
  }) async {
    final String permalink = sourceUrl?.trim() ?? '';
    final response = await ResonanseApiClient.postJson(
      '/catalog/tracks/${Uri.encodeComponent(catalogId)}/play',
      <String, dynamic>{
        if (_isSoundCloudUrl(permalink)) 'sourceUrl': permalink,
      },
    );
    final Map<String, dynamic> payload = _decode(response.body);
    if (response.statusCode != 200) throw Exception(_error(payload));
    final Map<String, dynamic>? trackJson =
        payload['track'] as Map<String, dynamic>?;
    final Map<String, dynamic>? playback =
        payload['playback'] as Map<String, dynamic>?;
    final String url = playback?['url']?.toString() ?? '';
    if (trackJson == null || url.isEmpty) {
      throw const FormatException('Сервер не вернул поток трека');
    }
    return CatalogPlayback(
      track: CatalogTrack.fromJson(trackJson),
      url: url,
      mode: playback?['mode']?.toString() ?? 'remote',
    );
  }

  /// Returns only a server-managed URL that is safe to broadcast to a room.
  /// A direct SoundCloud stream is intentionally never returned here because
  /// room WebSockets accept managed media URLs only.
  static Future<CatalogPlayback> prepareRoomPlayback(
    String catalogId, {
    Duration timeout = const Duration(minutes: 2),
  }) async {
    final String cleanedId = catalogId.trim();
    if (cleanedId.isEmpty) {
      throw const FormatException('Не указан трек для комнаты');
    }

    await _queueRoomCopy(cleanedId);
    final DateTime deadline = DateTime.now().add(timeout);
    while (true) {
      final CatalogTrack track = await _loadTrack(cleanedId);
      final String playbackUrl = track.playbackUrl?.trim() ?? '';
      if (track.isStored && playbackUrl.isNotEmpty) {
        return CatalogPlayback(track: track, url: playbackUrl, mode: 'managed');
      }
      if (DateTime.now().isAfter(deadline)) {
        throw TimeoutException(
          'Сервер не успел подготовить трек для комнаты',
          timeout,
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 750));
    }
  }

  static Future<void> _queueRoomCopy(String catalogId) async {
    final String encodedId = Uri.encodeComponent(catalogId);
    http.Response response = await ResonanseApiClient.postJson(
      '/catalog/tracks/$encodedId/ingest',
      const <String, dynamic>{},
    );
    Map<String, dynamic> payload = _decode(response.body);

    if (response.statusCode == 404) {
      // A track found while the backend was offline may only exist in the
      // local library. Resolve it once more to recover its canonical URL and
      // register it in the server catalog.
      if (!directSoundCloudEnabled) throw Exception(_error(payload));
      final SoundCloudStream stream = await _soundCloud.playback(catalogId);
      final String sourceUrl = stream.track.sourceUrl?.trim() ?? '';
      if (sourceUrl.isEmpty) throw Exception(_error(payload));
      await importUrl(sourceUrl);
      return;
    }
    if (response.statusCode != 200 && response.statusCode != 202) {
      throw Exception(_error(payload));
    }
  }

  static Future<CatalogTrack> _loadTrack(String catalogId) async {
    final http.Response response = await ResonanseApiClient.get(
      '/catalog/tracks/${Uri.encodeComponent(catalogId)}',
    );
    final Map<String, dynamic> payload = _decode(response.body);
    if (response.statusCode != 200) throw Exception(_error(payload));
    final Map<String, dynamic>? trackJson =
        payload['track'] as Map<String, dynamic>?;
    if (trackJson == null) {
      throw const FormatException('Сервер не вернул данные трека');
    }
    final Map<String, dynamic>? ingestion =
        trackJson['ingestion'] as Map<String, dynamic>?;
    if (ingestion?['status'] == 'failed') {
      throw Exception(
        ingestion?['error']?.toString() ??
            'Сервер не смог подготовить трек для комнаты',
      );
    }
    return CatalogTrack.fromJson(trackJson);
  }

  static void _scheduleServerCopy(CatalogTrack track) {
    final String sourceUrl = track.sourceUrl?.trim() ?? '';
    if (sourceUrl.isEmpty) return;
    _pendingServerCopies[track.id] = track;
    if (isServerConnected) unawaited(_flushServerCopies());
  }

  static Future<void> _flushServerCopies() {
    final Future<void>? pending = _serverCopyFlush;
    if (pending != null) return pending;
    late final Future<void> tracked;
    tracked = _runServerCopyFlush().whenComplete(() {
      if (identical(_serverCopyFlush, tracked)) _serverCopyFlush = null;
    });
    _serverCopyFlush = tracked;
    return tracked;
  }

  static Future<void> _runServerCopyFlush() async {
    if (!isServerConnected || _pendingServerCopies.isEmpty) return;
    final List<CatalogTrack> snapshot = _pendingServerCopies.values.toList();
    for (final CatalogTrack track in snapshot) {
      if (!isServerConnected) return;
      final String sourceUrl = track.sourceUrl?.trim() ?? '';
      if (sourceUrl.isEmpty) {
        _pendingServerCopies.remove(track.id);
        continue;
      }
      try {
        await importUrl(sourceUrl);
        if (identical(_pendingServerCopies[track.id], track)) {
          _pendingServerCopies.remove(track.id);
        }
      } catch (_) {
        // Keep the item for the next successful backend heartbeat. Local
        // playback/download never waits for this best-effort server copy.
      }
    }
  }

  @visibleForTesting
  static int get pendingServerCopyCount => _pendingServerCopies.length;

  @visibleForTesting
  static void resetConnectionStateForTesting() {
    _serverConnected = false;
    _pendingServerCopies.clear();
    _serverCopyFlush = null;
  }

  @visibleForTesting
  static set soundCloudClientForTesting(SoundCloudClient client) {
    _soundCloud = client;
  }

  @visibleForTesting
  static void resetSoundCloudClientForTesting() {
    _soundCloud = SoundCloudClient();
  }

  static Future<List<CatalogTrack>> library() async {
    final response = await ResonanseApiClient.get('/catalog/library');
    final Map<String, dynamic> payload = _decode(response.body);
    if (response.statusCode != 200) throw Exception(_error(payload));
    final List<dynamic> raw =
        payload['tracks'] as List<dynamic>? ?? <dynamic>[];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(CatalogTrack.fromJson)
        .where((CatalogTrack track) => track.id.isNotEmpty)
        .toList(growable: false);
  }

  static Future<CatalogSearchPage> _searchPageFromServer(
    String query, {
    required int limit,
    required int offset,
  }) async {
    final Uri endpoint = Uri(
      path: '/catalog/search',
      queryParameters: <String, String>{
        'q': query,
        'limit': '${limit.clamp(1, 50)}',
        if (offset > 0) 'offset': '$offset',
      },
    );
    final http.Response response = await ResonanseApiClient.get(
      endpoint.toString(),
    );
    final Map<String, dynamic> payload = _decode(response.body);
    if (response.statusCode != 200) throw Exception(_error(payload));
    final Object? rawTracks = payload['tracks'];
    if (rawTracks is! List) {
      throw const FormatException('Сервер не вернул список треков');
    }
    final List<CatalogTrack> tracks = rawTracks
        .whereType<Map<String, dynamic>>()
        .map(CatalogTrack.fromJson)
        .where((CatalogTrack track) => track.id.isNotEmpty)
        .toList(growable: false);
    final Object? rawNextOffset = payload['nextOffset'];
    final int? nextOffset = rawNextOffset is num && rawNextOffset > 0
        ? rawNextOffset.toInt()
        : null;
    return CatalogSearchPage(tracks: tracks, nextOffset: nextOffset);
  }

  static Future<String?> cacheArtwork(CatalogTrack track) async {
    final List<Uri> candidates = SoundCloudClient.artworkDownloadUris(
      track.artworkUrl,
    );
    if (candidates.isEmpty) return null;
    try {
      final ArtworkCacheManager cache = ArtworkCacheManager.instance;
      final String? existing = await cache.findCatalogArtwork(track.id);
      if (existing != null) return existing;

      Uint8List? bytes;
      for (final Uri uri in candidates) {
        bytes = await _downloadArtwork(_artworkHttpClient, uri);
        if (bytes != null) break;
      }
      if (bytes == null || bytes.isEmpty) return null;
      return cache.storeCatalogArtwork(track.id, bytes);
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> _downloadArtwork(
    http.Client client,
    Uri uri,
  ) async {
    const int maxArtworkBytes = 8 * 1024 * 1024;
    Object? lastError;
    for (int attempt = 0; attempt < 2; attempt += 1) {
      try {
        return await _downloadArtworkOnce(client, uri, maxArtworkBytes);
      } catch (error) {
        final bool transient = error is TimeoutException ||
            error is http.ClientException ||
            '$error'.contains('SocketException') ||
            '$error'.contains('Connection closed') ||
            '$error'.contains('Connection reset');
        if (!transient) return null;
        lastError = error;
        // A transient transport hiccup (mobile data, VPN handover) deserves
        // one retry on the shared keep-alive connection.
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
      }
    }
    debugPrint('[CatalogService] artwork download failed: $lastError');
    return null;
  }

  static Future<Uint8List?> _downloadArtworkOnce(
    http.Client client,
    Uri uri,
    int maxArtworkBytes,
  ) async {
    final http.Request request = http.Request('GET', uri)
      ..headers['accept'] = 'image/jpeg,image/png,image/webp';
    final http.StreamedResponse response = await client
        .send(request)
        .timeout(const Duration(seconds: 12));
    final int? contentLength = response.contentLength;
    final String? contentType = response.headers['content-type'];
    if (response.statusCode != 200 ||
        (contentLength != null && contentLength > maxArtworkBytes) ||
        (contentType != null &&
            !contentType.toLowerCase().startsWith('image/'))) {
      // Drain the body so the keep-alive connection can be reused instead of
      // being torn down after every non-200 candidate.
      await response.stream.drain<void>().catchError((Object _) {});
      return null;
    }

    final BytesBuilder body = BytesBuilder(copy: false);
    await for (final List<int> chunk in response.stream.timeout(
      const Duration(seconds: 12),
    )) {
      if (body.length + chunk.length > maxArtworkBytes) return null;
      body.add(chunk);
    }
    final Uint8List bytes = body.takeBytes();
    return bytes.isEmpty ? null : bytes;
  }

  static Map<String, dynamic> _decode(String body) {
    try {
      return jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  static bool _isSoundCloudUrl(String value) {
    final Uri? uri = Uri.tryParse(value);
    if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
      return false;
    }
    final String host = uri.host.toLowerCase();
    return <String>{
      'soundcloud.com',
      'www.soundcloud.com',
      'm.soundcloud.com',
      'on.soundcloud.com',
    }.contains(host);
  }

  static String _error(Map<String, dynamic> payload) =>
      payload['error']?.toString() ?? 'Ошибка музыкального каталога';
}
