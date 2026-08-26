import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../features/library/models/catalog_track.dart';
import 'artwork_cache_manager.dart';
import 'resonanse_api_client.dart';
import 'soundcloud_client.dart';

const bool directSoundCloudEnabled = bool.fromEnvironment(
  'RESONANSE_ENABLE_DIRECT_SOUNDCLOUD',
  defaultValue: false,
);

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

class CatalogService {
  CatalogService._();

  static final SoundCloudClient _soundCloud = SoundCloudClient();

  static Future<List<CatalogTrack>> search(
    String query, {
    int limit = 20,
  }) async {
    final String cleaned = query.trim();
    if (cleaned.length < 2) return <CatalogTrack>[];
    if (_isSoundCloudUrl(cleaned)) {
      return <CatalogTrack>[await resolveUrl(cleaned)];
    }
    try {
      return await _searchFromServer(cleaned, limit: limit);
    } catch (_) {
      if (!directSoundCloudEnabled) rethrow;
      return _soundCloud.search(cleaned, limit: limit);
    }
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
    try {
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
    } catch (_) {
      if (!directSoundCloudEnabled) rethrow;
      return _soundCloud.resolveUrl(cleaned);
    }
  }

  static Future<CatalogPlayback> play(
    String catalogId, {
    CatalogTrack? track,
    bool serverConnected = false,
  }) async {
    if (serverConnected || !directSoundCloudEnabled) {
      try {
        return await _playFromServer(catalogId, sourceUrl: track?.sourceUrl);
      } catch (_) {
        if (!directSoundCloudEnabled) rethrow;
      }
    }
    try {
      final SoundCloudStream stream = await _soundCloud.playback(
        catalogId,
        fallbackTrack: track,
      );
      if (serverConnected) {
        unawaited(_queueServerCopy(stream.track));
      }
      return CatalogPlayback(
        track: stream.track,
        url: stream.url,
        mode: 'soundcloud',
      );
    } catch (directError) {
      if (serverConnected) {
        try {
          return await _playFromServer(catalogId, sourceUrl: track?.sourceUrl);
        } catch (_) {
          // The direct SoundCloud error is more useful than a secondary server
          // miss when the server has not seen this discovery yet.
        }
      }
      rethrow;
    }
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

  static Future<void> _queueServerCopy(CatalogTrack track) async {
    final String sourceUrl = track.sourceUrl?.trim() ?? '';
    if (sourceUrl.isEmpty) return;
    try {
      await importUrl(sourceUrl);
    } catch (_) {
      // Playback is intentionally independent from catalog ingestion. A later
      // online play can retry without interrupting the listener.
    }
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

  static Future<List<CatalogTrack>> _searchFromServer(
    String query, {
    required int limit,
  }) async {
    final Uri endpoint = Uri(
      path: '/catalog/search',
      queryParameters: <String, String>{
        'q': query,
        'limit': '${limit.clamp(1, 50)}',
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
    return rawTracks
        .whereType<Map<String, dynamic>>()
        .map(CatalogTrack.fromJson)
        .where((CatalogTrack track) => track.id.isNotEmpty)
        .toList(growable: false);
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
        final http.Client client = http.Client();
        try {
          bytes = await _downloadArtwork(client, uri);
        } finally {
          client.close();
        }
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
