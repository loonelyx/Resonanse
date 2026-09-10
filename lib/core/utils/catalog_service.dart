import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../features/library/models/catalog_track.dart';
import 'api_config.dart';
import 'artwork_cache_manager.dart';
import 'catalog_audio_cache.dart';
import 'debug_log.dart';
import 'resonanse_api_client.dart';
import 'soundcloud_client.dart';

/// Direct SoundCloud access is ALWAYS on. The owner's model: the client talks
/// to SoundCloud itself whether or not a Resonanse server exists. When a
/// server IS connected it additionally receives copies of played/downloaded
/// tracks (best-effort server-copy flush); without one, nothing is saved
/// anywhere and playback/search/downloads keep working standalone.
const bool directSoundCloudEnabled = true;

/// Injectable factory for the HTTP client used by artwork downloads;
/// production wires it to the proxy-aware factory, tests inject fakes.
http.Client Function() artworkHttpClientFactory = http.Client.new;

/// Server-side artwork relay helpers. When a Resonanse server is connected,
/// covers are fetched through `/catalog/artwork` so listeners on networks
/// where SoundCloud's CDN is unreachable still see artwork; the direct CDN
/// URL stays the fallback.
class CatalogArtworkUris {
  /// Relay URL for [artworkUrl], or null when the direct CDN path is the only
  /// option (no server, or a non-SoundCloud image host the relay refuses).
  static String? relayUrl(String? artworkUrl) {
    final String source = artworkUrl?.trim() ?? '';
    if (source.isEmpty || !CatalogService.isServerConnected) return null;
    final Uri? base = Uri.tryParse(apiBaseUrl);
    final Uri? uri = Uri.tryParse(source);
    if (base == null || base.host.isEmpty) return null;
    if (uri == null || uri.scheme != 'https') return null;
    final String host = uri.host.toLowerCase();
    final bool soundCloudCdn =
        host == 'sndcdn.com' || host.endsWith('.sndcdn.com');
    if (!soundCloudCdn) return null;
    final String prefix = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    return base
        .replace(
          path: '$prefix/catalog/artwork',
          queryParameters: <String, String>{'url': source},
        )
        .toString();
  }

  /// Relay path (relative, for the authenticated API client) for [artworkUrl],
  /// or null when the direct CDN path is the only option.
  static String? relayPath(String? artworkUrl) {
    final String source = artworkUrl?.trim() ?? '';
    if (source.isEmpty || !CatalogService.isServerConnected) return null;
    final Uri? uri = Uri.tryParse(source);
    if (uri == null || uri.scheme != 'https') return null;
    final String host = uri.host.toLowerCase();
    final bool soundCloudCdn =
        host == 'sndcdn.com' || host.endsWith('.sndcdn.com');
    if (!soundCloudCdn) return null;
    return Uri(
      path: '/catalog/artwork',
      queryParameters: <String, String>{'url': source},
    ).toString();
  }

  /// Ordered candidates: the relay (server network) first, then SoundCloud's
  /// own CDN (client network). Empty when the track carries no artwork.
  static List<Uri> downloadCandidates(String? artworkUrl) {
    final List<Uri> direct = SoundCloudClient.artworkDownloadUris(artworkUrl);
    final String? relay = relayUrl(artworkUrl);
    if (relay == null) return direct;
    final Uri? relayUri = Uri.tryParse(relay);
    if (relayUri == null) return direct;
    return <Uri>[relayUri, ...direct];
  }
}

class CatalogPlayback {
  const CatalogPlayback({
    required this.track,
    required this.url,
    required this.mode,
    this.relayUrl,
  });

  final CatalogTrack track;
  final String url;
  final String mode;

  /// Signed server relay URL for a remote stream. Present only when a server
  /// answered with a proxied remote stream; playing through it keeps audio
  /// working on networks where SoundCloud's CDN is unreachable.
  final String? relayUrl;

  /// The URL the player should use: the signed relay when present, otherwise
  /// the direct stream URL.
  String get effectiveUrl =>
      (relayUrl?.trim().isNotEmpty ?? false) ? relayUrl!.trim() : url;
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
  /// Rebuilt through the injectable factory so a user-configured proxy
  /// applies to covers without an app restart.
  static http.Client get _artworkHttpClient => artworkHttpClientFactory();

  static bool _serverConnected = false;
  static final Map<String, CatalogTrack> _pendingServerCopies =
      <String, CatalogTrack>{};
  static Future<void>? _serverCopyFlush;
  static DateTime? _nextServerCopyFlushAt;
  static DateTime Function() _serverCopyClock = DateTime.now;
  static const Duration _serverCopyRetryBackoff = Duration(seconds: 10);
  static const int _maxPendingServerCopies = 512;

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
    // A mere proxied remote stream is remembered but not preferred: the
    // always-on direct path wins while the device can reach SoundCloud, and
    // the server stream becomes the fallback when it cannot. Without a server
    // at all, playback/search/downloads keep working standalone.
    if (isServerConnected) {
      CatalogPlayback? serverRemote;
      try {
        final CatalogPlayback serverPlayback = await _playFromServer(
          catalogId,
          sourceUrl: track?.sourceUrl,
        );
        if (serverPlayback.track.isStored || serverPlayback.mode == 'managed') {
          return serverPlayback;
        }
        // The server answered without a stored copy (a proxied remote
        // stream): keep the owner's preferred direct path first.
        serverRemote = serverPlayback;
      } catch (_) {
        // Track not in the server catalog (or server hiccup): direct next.
      }

      try {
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
      } catch (directError) {
        if (serverRemote != null) return serverRemote;
        rethrow;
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
  /// cache. Direct download stays the owner's preferred path; when the device
  /// cannot reach SoundCloud but a server is connected, the download is
  /// relayed through the server instead of failing outright.
  static Future<String> downloadToCache({
    required CatalogTrack track,
    required String accountId,
  }) async {
    if (!directSoundCloudEnabled) {
      throw StateError('Прямой каталог отключён для этой сборки');
    }
    Object? directError;
    SoundCloudStream? stream;
    try {
      stream = await _soundCloud.playback(track.id, fallbackTrack: track);
    } catch (error) {
      directError = error;
    }

    if (stream != null) {
      try {
        return await _downloadStreamToCache(
          stream: stream,
          track: track,
          accountId: accountId,
        );
      } catch (error) {
        directError = error;
        stream = null;
      }
    }

    // Server-relayed download: the server resolves the stream with its own
    // network and hands back a signed relay URL the cache can download.
    if (isServerConnected) {
      try {
        return await _downloadViaServer(track: track, accountId: accountId);
      } catch (_) {
        // Fall through to the original direct error for honest reporting.
      }
    }
    if (directError != null) {
      Error.throwWithStackTrace(directError, StackTrace.current);
    }
    throw const FormatException(
      'Не удалось загрузить трек: SoundCloud и сервер недоступны',
    );
  }

  static Future<String> _downloadStreamToCache({
    required SoundCloudStream stream,
    required CatalogTrack track,
    required String accountId,
  }) async {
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

  static Future<String> _downloadViaServer({
    required CatalogTrack track,
    required String accountId,
  }) async {
    final response = await ResonanseApiClient.postJson(
      '/catalog/tracks/${Uri.encodeComponent(track.id)}/play',
      <String, dynamic>{
        if (_isSoundCloudUrl(track.sourceUrl?.trim() ?? ''))
          'sourceUrl': track.sourceUrl?.trim(),
      },
    );
    final Map<String, dynamic> payload = _decode(response.body);
    if (response.statusCode != 200) throw Exception(_error(payload));
    final Map<String, dynamic>? playback =
        payload['playback'] as Map<String, dynamic>?;
    final String relayUrl = playback?['relayUrl']?.toString() ?? '';
    final String directUrl = playback?['url']?.toString() ?? '';
    // Prefer the signed relay URL: this path only runs when direct failed.
    final String downloadUrl = relayUrl.isNotEmpty
        ? relayUrl
        : (directUrl.isNotEmpty ? directUrl : '');
    if (downloadUrl.isEmpty) {
      throw const FormatException('Сервер не вернул поток трека');
    }
    return CatalogAudioCache.instance.download(
      accountId: accountId,
      catalogId: track.id,
      url: downloadUrl,
    );
  }

  static Future<void> syncToServer(CatalogTrack track) {
    _scheduleServerCopy(track);
    return isServerConnected ? _flushServerCopies() : Future<void>.value();
  }

  static Future<void> syncAllToServer(Iterable<CatalogTrack> tracks) {
    for (final CatalogTrack track in tracks) {
      _scheduleServerCopy(track);
    }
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
      relayUrl: playback?['relayUrl']?.toString(),
    );
  }

  /// Returns only a server-managed URL that is safe to broadcast to a room.
  /// A direct SoundCloud stream is intentionally never returned here because
  /// room WebSockets accept managed media URLs only.
  /// Poll delay grows exponentially but stays capped so a two-minute wait does
  /// not create a request storm against the catalog endpoint.
  @visibleForTesting
  static Duration roomPlaybackPollDelay(int pollAttempt) {
    final int attempt = pollAttempt.clamp(0, 4);
    return Duration(milliseconds: 750 * (1 << attempt));
  }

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
    var pollAttempt = 0;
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
      final Duration delay = roomPlaybackPollDelay(pollAttempt);
      pollAttempt += 1;
      final Duration remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) continue;
      await Future<void>.delayed(delay < remaining ? delay : remaining);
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
    while (_pendingServerCopies.length > _maxPendingServerCopies) {
      _pendingServerCopies.remove(_pendingServerCopies.keys.first);
    }
    if (isServerConnected) unawaited(_flushServerCopies());
  }

  static Future<void> _flushServerCopies() {
    if (!isServerConnected || _pendingServerCopies.isEmpty) {
      return Future<void>.value();
    }
    final DateTime? nextAllowed = _nextServerCopyFlushAt;
    if (nextAllowed != null && _serverCopyClock().isBefore(nextAllowed)) {
      return Future<void>.value();
    }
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
        _nextServerCopyFlushAt = _serverCopyClock().add(
          _serverCopyRetryBackoff,
        );
      }
    }
  }

  @visibleForTesting
  static void setServerCopyClockForTesting(DateTime Function() clock) {
    _serverCopyClock = clock;
  }

  @visibleForTesting
  static Future<void> flushServerCopiesForTesting() => _flushServerCopies();

  @visibleForTesting
  static int get pendingServerCopyCount => _pendingServerCopies.length;

  @visibleForTesting
  static int get maxPendingServerCopiesForTesting => _maxPendingServerCopies;

  @visibleForTesting
  static void resetConnectionStateForTesting() {
    _serverConnected = false;
    _pendingServerCopies.clear();
    _serverCopyFlush = null;
    _nextServerCopyFlushAt = null;
    _serverCopyClock = DateTime.now;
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

  /// Where covers come from, in order: the disk cache, then SoundCloud's CDN
  /// through the (possibly proxied) artwork client, then the server relay.
  ///
  /// Direct first mirrors the playback model — the device talks to SoundCloud
  /// while it can, the server steps in when it cannot — and keeps every cover
  /// off the server's egress on normal networks. A *transient* direct failure
  /// (DNS, timeout, reset: the CDN is unreachable here) flips the order to
  /// relay-first for [directArtworkBackoff], so a blocked network does not pay
  /// the CDN timeout on every cover before the relay is tried.
  static Future<String?> cacheArtwork(CatalogTrack track) async {
    final List<Uri> candidates = SoundCloudClient.artworkDownloadUris(
      track.artworkUrl,
    );
    if (candidates.isEmpty && !isServerConnected) return null;
    try {
      final ArtworkCacheManager cache = _artworkCache;
      final String? existing = await cache.findCatalogArtwork(track.id);
      if (existing != null) return existing;

      final bool relayAvailable =
          isServerConnected &&
          CatalogArtworkUris.relayPath(track.artworkUrl) != null;
      final bool cdnBackedOff = _directArtworkBackedOff;
      Uint8List? bytes;
      if (relayAvailable && cdnBackedOff) {
        bytes = await _downloadArtworkViaServer(track.artworkUrl);
      }
      if (bytes == null && !(cdnBackedOff && relayAvailable)) {
        for (final Uri uri in candidates) {
          bytes = await _downloadArtwork(_artworkHttpClient, uri);
          if (bytes != null) break;
        }
      }
      if (bytes == null && relayAvailable && !cdnBackedOff) {
        bytes = await _downloadArtworkViaServer(track.artworkUrl);
      }
      if (bytes == null || bytes.isEmpty) return null;
      return cache.storeCatalogArtwork(track.id, bytes);
    } catch (_) {
      return null;
    }
  }

  /// How long, after a transient direct failure, covers are requested from the
  /// server relay before the CDN is tried again.
  static const Duration directArtworkBackoff = Duration(seconds: 60);

  static DateTime? _directArtworkBackoffUntil;
  static DateTime Function() _artworkClock = DateTime.now;
  static ArtworkCacheManager? _artworkCacheOverride;

  static ArtworkCacheManager get _artworkCache =>
      _artworkCacheOverride ?? ArtworkCacheManager.instance;

  static bool get _directArtworkBackedOff {
    final DateTime? until = _directArtworkBackoffUntil;
    return until != null && _artworkClock().isBefore(until);
  }

  @visibleForTesting
  static set artworkCacheForTesting(ArtworkCacheManager? cache) {
    _artworkCacheOverride = cache;
  }

  @visibleForTesting
  static void setArtworkClockForTesting(DateTime Function() clock) {
    _artworkClock = clock;
  }

  @visibleForTesting
  static void resetArtworkTransportForTesting() {
    _directArtworkBackoffUntil = null;
    _artworkClock = DateTime.now;
  }

  /// Replaces the authenticated relay download in tests.
  @visibleForTesting
  static Future<Uint8List?> Function(String? artworkUrl)?
  debugArtworkRelayHandler;

  /// Fetches an artwork through the server relay using the authenticated API
  /// client (client/protocol headers + Bearer), something Image.network and
  /// the plain http client cannot provide.
  static Future<Uint8List?> _downloadArtworkViaServer(
    String? artworkUrl,
  ) async {
    final Future<Uint8List?> Function(String?)? testHandler =
        debugArtworkRelayHandler;
    if (testHandler != null) return testHandler(artworkUrl);
    final String? relay = CatalogArtworkUris.relayPath(artworkUrl);
    if (relay == null) return null;
    try {
      final http.Response response = await ResonanseApiClient.get(relay);
      if (response.statusCode != 200) return null;
      final Uint8List bytes = response.bodyBytes;
      if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) return null;
      return bytes;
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
        final bool transient =
            error is TimeoutException ||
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
    // Two transport failures in a row: the CDN is not reachable from here
    // right now. Send the next covers to the relay first.
    _directArtworkBackoffUntil = _artworkClock().add(directArtworkBackoff);
    debugLog(() => '[CatalogService] artwork download failed: $lastError');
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

    // One deadline for the whole body rather than Stream.timeout per chunk:
    // covers are small, and Stream.timeout never delivers `done` under the
    // widget-test clock, which made the artwork path untestable end to end.
    Future<Uint8List?> collect() async {
      final BytesBuilder body = BytesBuilder(copy: false);
      await for (final List<int> chunk in response.stream) {
        if (body.length + chunk.length > maxArtworkBytes) return null;
        body.add(chunk);
      }
      return body.takeBytes();
    }

    final Uint8List? bytes = await collect().timeout(
      const Duration(seconds: 20),
    );
    return bytes == null || bytes.isEmpty ? null : bytes;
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
