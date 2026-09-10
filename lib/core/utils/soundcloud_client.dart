import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../features/library/models/catalog_track.dart';

class SoundCloudStream {
  const SoundCloudStream({
    required this.track,
    required this.url,
    required this.protocol,
    this.codec,
  });

  final CatalogTrack track;
  final String url;
  final String protocol;
  final String? codec;
}

/// One page of paginated SoundCloud search results.
class SoundCloudSearchPage {
  const SoundCloudSearchPage({required this.tracks, this.nextOffset});

  final List<CatalogTrack> tracks;

  /// Offset for the next page, or null when SoundCloud reports no more results.
  final int? nextOffset;
}

class _BoundedHttpResponse {
  const _BoundedHttpResponse({
    required this.statusCode,
    required this.bodyBytes,
  });

  final int statusCode;
  final Uint8List bodyBytes;
}

/// Injectable factory for the HTTP client used by SoundCloud search/resolve.
/// Production code points it at the proxy-aware factory (see main.dart);
/// tests inject fakes.
http.Client Function() soundCloudHttpClientFactory = http.Client.new;

class SoundCloudClient {
  SoundCloudClient({
    http.Client? httpClient,
    this.webBase = 'https://soundcloud.com',
    this.mobileWebBase = 'https://m.soundcloud.com',
    this.webApiBase = 'https://api-v2.soundcloud.com',
    DateTime Function() now = DateTime.now,
  }) : _httpClient = httpClient ?? soundCloudHttpClientFactory(),
       _now = now;

  /// How long a failed credential bootstrap is remembered.
  ///
  /// Without credentials every search, page and playback attempt re-downloaded
  /// two HTML pages and waited out their timeouts to fail the same way — on a
  /// network where SoundCloud is blocked that made each keystroke cost tens of
  /// seconds and hid the server fallback behind them. Within the cooldown the
  /// cached failure is returned at once; afterwards the bootstrap is retried.
  static const Duration bootstrapFailureCooldown = Duration(seconds: 15);

  static const int _maxResponseBytes = 2 * 1024 * 1024;
  static final RegExp _artworkSizeSuffix = RegExp(
    r'-(?:mini|tiny|small|badge|large|crop|t\d+x\d+|original)(\.(?:jpe?g|png|webp))$',
    caseSensitive: false,
  );

  /// SoundCloud search responses normally contain a 100x100 `large` image.
  /// That is enough for a list tile, but becomes visibly pixelated when the
  /// player stretches it across the screen.
  static String? highResolutionArtworkUrl(String? value) {
    final String source = value?.trim() ?? '';
    final Uri? uri = Uri.tryParse(source);
    if (source.isEmpty || uri == null || !_isSoundCloudImageHost(uri.host)) {
      return source.isEmpty ? null : source;
    }
    final String upgradedPath = _replaceArtworkVariant(uri.path, 't500x500');
    return uri.replace(path: upgradedPath).toString();
  }

  /// Keeps artwork on SoundCloud's own CDN. A former wsrv.nl fallback disclosed
  /// the upstream URL and device IP to an unrelated fourth party.
  static String? resilientArtworkUrl(String? value) {
    return highResolutionArtworkUrl(value);
  }

  /// Prefer SoundCloud's reliable 500px transform for the full player and fall
  /// back to the source thumbnail. The `original` variant frequently stalls
  /// on the CDN and must not delay artwork restoration.
  static List<Uri> artworkDownloadUris(String? value) {
    final String source = value?.trim() ?? '';
    final Uri? uri = Uri.tryParse(source);
    if (source.isEmpty || uri == null || uri.scheme != 'https') {
      return const <Uri>[];
    }
    if (!_isSoundCloudImageHost(uri.host)) return <Uri>[uri];

    final List<Uri> result = <Uri>[];
    for (final String variant in <String>['t500x500']) {
      final Uri candidate = uri.replace(
        path: _replaceArtworkVariant(uri.path, variant),
      );
      if (!result.contains(candidate)) result.add(candidate);
    }
    if (!result.contains(uri)) result.add(uri);
    return result;
  }

  static bool _isSoundCloudImageHost(String host) {
    final String normalized = host.toLowerCase();
    return normalized == 'sndcdn.com' || normalized.endsWith('.sndcdn.com');
  }

  static String _replaceArtworkVariant(String path, String variant) {
    if (!_artworkSizeSuffix.hasMatch(path)) return path;
    return path.replaceFirstMapped(
      _artworkSizeSuffix,
      (Match match) => '-$variant${match.group(1)}',
    );
  }

  static const Duration _requestTimeout = Duration(seconds: 15);
  static const Duration _webClientTtl = Duration(hours: 3);
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
      'AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/128.0.0.0 Safari/537.36';

  final http.Client _httpClient;
  final DateTime Function() _now;
  final String webBase;
  final String mobileWebBase;
  final String webApiBase;

  String? _webClientId;
  DateTime? _webClientExpiresAt;
  Future<String>? _webClientRequest;
  Object? _bootstrapFailure;
  StackTrace? _bootstrapFailureStackTrace;
  DateTime? _bootstrapFailureExpiresAt;

  Future<List<CatalogTrack>> search(String rawQuery, {int limit = 20}) async {
    return (await searchPage(rawQuery, limit: limit)).tracks;
  }

  /// One page of SoundCloud search results. `offset` comes from the previous
  /// page's [SoundCloudSearchPage.nextOffset]; a null cursor means the results
  /// are exhausted. Transient transport failures (mobile spotty links, VPN
  /// handshakes) are retried once before surfacing.
  Future<SoundCloudSearchPage> searchPage(
    String rawQuery, {
    int limit = 20,
    int offset = 0,
  }) async {
    final String query = _cleanText(rawQuery);
    if (query.length < 2 || query.length > 120) {
      throw const FormatException(
        'Поисковый запрос должен содержать от 2 до 120 символов',
      );
    }
    final int safeLimit = limit.clamp(1, 50).toInt();
    final int safeOffset = offset < 0 ? 0 : offset;
    Object? lastError;
    for (int attempt = 0; attempt < 2; attempt += 1) {
      try {
        final Map<String, dynamic> payload = await _webJson((String clientId) {
          return Uri.parse('$webApiBase/search/tracks').replace(
            queryParameters: <String, String>{
              'q': query,
              'client_id': clientId,
              'limit': '$safeLimit',
              'offset': '$safeOffset',
              'linked_partitioning': '1',
              'app_locale': 'en',
            },
          );
        });
        final Object? rawCollection = payload['collection'];
        final List<dynamic> collection = rawCollection is List<dynamic>
            ? rawCollection
            : <dynamic>[];
        final List<CatalogTrack> tracks = collection
            .map(_asStringMap)
            .whereType<Map<String, dynamic>>()
            .map(_normalizeTrack)
            .whereType<CatalogTrack>()
            .toList(growable: false);
        return SoundCloudSearchPage(
          tracks: tracks,
          nextOffset: _nextOffsetFrom(payload['next_href']),
        );
      } on FormatException {
        rethrow;
      } catch (error) {
        lastError = error;
        // Only genuine transport failures get a second chance here. Stale
        // credentials are already retried inside _webJson, and deterministic
        // answers (oversized payload, rate limit) must not be repeated.
        if (attempt == 0 && _isTransientNetworkError(error)) {
          _invalidateWebClient();
          await Future<void>.delayed(const Duration(milliseconds: 400));
          continue;
        }
        rethrow;
      }
    }
    throw lastError ?? Exception('SoundCloud сейчас недоступен');
  }

  /// Transport-level failures worth one retry on flaky links (mobile data
  /// handovers, VPN tunnels). Deterministic API answers never qualify.
  static bool _isTransientNetworkError(Object error) {
    if (error is TimeoutException || error is http.ClientException) return true;
    if (!kIsWeb) {
      final String text = '$error';
      return text.contains('SocketException') ||
          text.contains('Connection closed') ||
          text.contains('Connection reset') ||
          text.contains('Failed host lookup');
    }
    return false;
  }

  /// Extracts the `offset` cursor from a SoundCloud `next_href`. Refuses
  /// relative or non-HTTPS cursors: pagination must never loop back or leak
  /// through an unexpected origin.
  @visibleForTesting
  static int? debugNextOffsetFrom(Object? nextHref) =>
      _nextOffsetFrom(nextHref);

  static int? _nextOffsetFrom(Object? nextHref) {
    if (nextHref is! String || nextHref.isEmpty) return null;
    final Uri? uri = Uri.tryParse(nextHref);
    if (uri == null || !uri.hasScheme || uri.scheme != 'https') return null;
    final String rawOffset = uri.queryParameters['offset'] ?? '';
    final int? parsed = int.tryParse(rawOffset);
    return parsed == null || parsed <= 0 ? null : parsed;
  }

  Future<CatalogTrack> resolveUrl(String rawUrl) async {
    final Uri permalink = _soundCloudPermalink(rawUrl);
    final Map<String, dynamic> payload = await _webJson((String clientId) {
      return Uri.parse('$webApiBase/resolve').replace(
        queryParameters: <String, String>{
          'url': permalink.toString(),
          'client_id': clientId,
        },
      );
    });
    if (_isPreviewOnly(payload)) {
      throw Exception('SoundCloud предоставляет только превью этого трека');
    }
    final CatalogTrack? track = _normalizeTrack(payload);
    if (track == null) {
      throw const FormatException(
        'Ссылка не ведёт на публичный трек SoundCloud',
      );
    }
    return track;
  }

  Future<SoundCloudStream> playback(
    String catalogId, {
    CatalogTrack? fallbackTrack,
  }) async {
    final String providerTrackId = _providerTrackId(
      catalogId,
      fallbackTrack?.providerTrackId,
    );
    Object? lastError;
    for (int attempt = 0; attempt < 2; attempt += 1) {
      try {
        final Map<String, dynamic> payload = await _webJson(
          (String clientId) => Uri.parse(
            '$webApiBase/tracks/${Uri.encodeComponent(providerTrackId)}',
          ).replace(queryParameters: <String, String>{'client_id': clientId}),
          retryCredentials: false,
        );
        if (_isPreviewOnly(payload)) {
          throw Exception('SoundCloud предоставляет только превью этого трека');
        }
        final Map<String, dynamic>? transcoding = _selectTranscoding(payload);
        if (payload['streamable'] == false || transcoding == null) {
          throw Exception('Трек SoundCloud недоступен для воспроизведения');
        }
        final Uri transcodingUrl = Uri.parse(transcoding['url'] as String);
        final String authorization = _cleanText(payload['track_authorization']);
        final Map<String, dynamic> resolved = await _webJson(
          (String clientId) => transcodingUrl.replace(
            queryParameters: <String, String>{
              ...transcodingUrl.queryParameters,
              'client_id': clientId,
              if (authorization.isNotEmpty)
                'track_authorization': authorization,
            },
          ),
          retryCredentials: false,
        );
        final String mediaUrl = _cleanText(resolved['url']);
        if (!_isAllowedMediaUrl(mediaUrl)) {
          throw Exception('SoundCloud вернул недопустимый аудиопоток');
        }
        final CatalogTrack freshTrack =
            _normalizeTrack(
              payload,
              storageState: fallbackTrack?.storageState ?? 'remote',
            ) ??
            fallbackTrack ??
            (throw const FormatException('SoundCloud не вернул данные трека'));
        final Map<String, dynamic>? format = _asStringMap(
          transcoding['format'],
        );
        final String mime = _cleanText(format?['mime_type']).toLowerCase();
        return SoundCloudStream(
          track: freshTrack,
          url: mediaUrl,
          protocol: _cleanText(transcoding['protocol'], 'unknown'),
          codec: mime.contains('mpeg')
              ? 'mp3'
              : (mime.contains('mp4') ? 'aac' : null),
        );
      } catch (error) {
        lastError = error;
        if (attempt > 0) rethrow;
        _invalidateWebClient();
      }
    }
    throw lastError ?? Exception('SoundCloud сейчас недоступен');
  }

  Future<Map<String, dynamic>> _webJson(
    Uri Function(String clientId) buildUrl, {
    bool retryCredentials = true,
  }) async {
    final int attempts = retryCredentials ? 2 : 1;
    for (int attempt = 0; attempt < attempts; attempt += 1) {
      final String clientId = await _webClient();
      final Uri url = buildUrl(clientId);
      if (!_isAllowedApiUrl(url)) {
        throw const FormatException('Недопустимый адрес SoundCloud API');
      }
      final _BoundedHttpResponse response = await _boundedGet(
        url,
        headers: _headers('application/json'),
        allowedContentTypes: const <String>{'application/json', 'text/json'},
      );
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final Object? decoded = jsonDecode(utf8.decode(response.bodyBytes));
        final Map<String, dynamic>? payload = _asStringMap(decoded);
        if (payload == null) {
          throw const FormatException('SoundCloud вернул повреждённый ответ');
        }
        return payload;
      }
      if (attempt == 0 &&
          retryCredentials &&
          (response.statusCode == 401 || response.statusCode == 403)) {
        _invalidateWebClient();
        continue;
      }
      throw Exception(
        response.statusCode == 429
            ? 'SoundCloud временно ограничил частоту запросов'
            : 'SoundCloud сейчас недоступен (${response.statusCode})',
      );
    }
    throw Exception('SoundCloud сейчас недоступен');
  }

  Future<String> _webClient() {
    final DateTime now = _now();
    if (_webClientId != null &&
        _webClientExpiresAt != null &&
        now.isBefore(_webClientExpiresAt!)) {
      return Future<String>.value(_webClientId);
    }
    final Object? recentFailure = _bootstrapFailure;
    if (recentFailure != null &&
        _bootstrapFailureExpiresAt != null &&
        now.isBefore(_bootstrapFailureExpiresAt!)) {
      return Future<String>.error(
        recentFailure,
        _bootstrapFailureStackTrace ?? StackTrace.current,
      );
    }
    return _webClientRequest ??= _bootstrapWebClient()
        .then((String clientId) {
          _bootstrapFailure = null;
          _bootstrapFailureStackTrace = null;
          _bootstrapFailureExpiresAt = null;
          return clientId;
        })
        .onError<Object>((Object error, StackTrace stackTrace) {
          _bootstrapFailure = error;
          _bootstrapFailureStackTrace = stackTrace;
          _bootstrapFailureExpiresAt = _now().add(bootstrapFailureCooldown);
          throw error;
        })
        .whenComplete(() {
          _webClientRequest = null;
        });
  }

  Future<String> _bootstrapWebClient() async {
    Object? lastError;
    final List<Uri> pages = <Uri>[
      Uri.parse('$mobileWebBase/search/sounds?q=resonanse'),
      Uri.parse('$webBase/search/sounds?q=resonanse'),
    ];
    for (final Uri page in pages) {
      try {
        final _BoundedHttpResponse response = await _boundedGet(
          page,
          headers: _headers('text/html,application/xhtml+xml'),
          allowedContentTypes: const <String>{
            'text/html',
            'application/xhtml+xml',
          },
        );
        if (response.statusCode < 200 || response.statusCode >= 300) continue;
        final String html = utf8.decode(response.bodyBytes);
        final String? hydrated = _clientIdFromHydration(html);
        if (hydrated != null) return _rememberWebClient(hydrated);
        final String? nextData = _clientIdFromNextData(html);
        if (nextData != null) return _rememberWebClient(nextData);
      } catch (error) {
        lastError = error;
      }
    }
    throw Exception(
      lastError == null
          ? 'SoundCloud сейчас недоступен'
          : 'Не удалось подключиться к SoundCloud',
    );
  }

  Future<_BoundedHttpResponse> _boundedGet(
    Uri uri, {
    required Map<String, String> headers,
    required Set<String> allowedContentTypes,
  }) async {
    Object? lastError;
    for (int attempt = 0; attempt < 2; attempt += 1) {
      try {
        return await _boundedGetOnce(
          uri,
          headers: headers,
          allowedContentTypes: allowedContentTypes,
        );
      } catch (error) {
        // Only transport-level failures are worth a retry. Content/type errors
        // and HTTP status codes are deterministic answers, not flaky links.
        if (!_isTransientNetworkError(error) || attempt > 0) rethrow;
        lastError = error;
        await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
      }
    }
    throw lastError ?? Exception('SoundCloud сейчас недоступен');
  }

  Future<_BoundedHttpResponse> _boundedGetOnce(
    Uri uri, {
    required Map<String, String> headers,
    required Set<String> allowedContentTypes,
  }) async {
    final http.Request request = http.Request('GET', uri)
      ..headers.addAll(headers);
    final http.StreamedResponse response = await _httpClient
        .send(request)
        .timeout(_requestTimeout);
    final int? contentLength = response.contentLength;
    if (contentLength != null && contentLength > _maxResponseBytes) {
      throw Exception('Ответ SoundCloud слишком большой');
    }

    final String? rawContentType = response.headers['content-type'];
    if (response.statusCode >= 200 &&
        response.statusCode < 300 &&
        rawContentType != null) {
      final String contentType = rawContentType
          .split(';')
          .first
          .trim()
          .toLowerCase();
      if (!allowedContentTypes.contains(contentType)) {
        throw const FormatException('SoundCloud вернул неожиданный тип ответа');
      }
    }

    // One deadline for the whole body (they are at most 2 MB) rather than
    // Stream.timeout per chunk, which never delivers `done` under the
    // widget-test clock and made search flows untestable end to end.
    Future<Uint8List> collect() async {
      final BytesBuilder body = BytesBuilder(copy: false);
      await for (final List<int> chunk in response.stream) {
        if (body.length + chunk.length > _maxResponseBytes) {
          throw Exception('Ответ SoundCloud слишком большой');
        }
        body.add(chunk);
      }
      return body.takeBytes();
    }

    return _BoundedHttpResponse(
      statusCode: response.statusCode,
      bodyBytes: await collect().timeout(_requestTimeout),
    );
  }

  String _rememberWebClient(String clientId) {
    final String cleaned = clientId.trim();
    if (!RegExp(r'^[A-Za-z0-9_-]{20,128}$').hasMatch(cleaned)) {
      throw const FormatException('SoundCloud вернул некорректный client id');
    }
    _webClientId = cleaned;
    _webClientExpiresAt = _now().add(_webClientTtl);
    return cleaned;
  }

  /// Drops the cached credential so the next call bootstraps a fresh one. A
  /// remembered bootstrap *failure* is left in place: it only exists when the
  /// bootstrap itself just failed, and invalidating a credential that never
  /// existed must not trigger another round of HTML downloads.
  void _invalidateWebClient() {
    _webClientId = null;
    _webClientExpiresAt = null;
  }

  CatalogTrack? _normalizeTrack(
    Map<String, dynamic> track, {
    String storageState = 'remote',
  }) {
    final String providerTrackId = _cleanText(track['id']);
    final String title = _cleanText(track['title']);
    final String permalinkUrl = _cleanText(track['permalink_url']);
    if (track['kind'] != null && track['kind'] != 'track') return null;
    if (providerTrackId.isEmpty ||
        title.isEmpty ||
        !_isSoundCloudPermalink(permalinkUrl) ||
        track['streamable'] == false ||
        _isPreviewOnly(track)) {
      return null;
    }
    if (track['media'] != null && _selectTranscoding(track) == null) {
      return null;
    }
    final Map<String, dynamic>? publisher = _asStringMap(
      track['publisher_metadata'],
    );
    final Map<String, dynamic>? user = _asStringMap(track['user']);
    final int? durationMs = _nonNegativeInt(
      track['full_duration'] ?? track['duration'],
    );
    return CatalogTrack(
      id: 'soundcloud_$providerTrackId',
      provider: 'soundcloud',
      providerTrackId: providerTrackId,
      sourceUrl: permalinkUrl,
      title: title,
      artist: _cleanText(
        track['metadata_artist'] ?? publisher?['artist'] ?? user?['username'],
        'Неизвестный исполнитель',
      ),
      artworkUrl: resilientArtworkUrl(
        _nullableText(track['artwork_url'] ?? user?['avatar_url']),
      ),
      duration: durationMs == null ? null : Duration(milliseconds: durationMs),
      playbackCount: _nonNegativeInt(track['playback_count']),
      storageState: storageState,
    );
  }

  Map<String, dynamic>? _selectTranscoding(Map<String, dynamic> track) {
    final Map<String, dynamic>? media = _asStringMap(track['media']);
    final Object? raw = media?['transcodings'];
    if (raw is! List<dynamic>) return null;
    final List<Map<String, dynamic>> usable = raw
        .map(_asStringMap)
        .whereType<Map<String, dynamic>>()
        .where((Map<String, dynamic> item) {
          final Map<String, dynamic>? format = _asStringMap(item['format']);
          final String protocol = _cleanText(format?['protocol']).toLowerCase();
          return _isAllowedTranscodingUrl(_cleanText(item['url'])) &&
              item['snipped'] != true &&
              protocol != 'cbc-encrypted-hls' &&
              protocol != 'ctr-encrypted-hls';
        })
        .toList(growable: false);
    final List<bool Function(Map<String, dynamic>)> preferences =
        <bool Function(Map<String, dynamic>)>[
          (Map<String, dynamic> item) {
            final Map<String, dynamic>? format = _asStringMap(item['format']);
            return format?['protocol'] == 'progressive' &&
                _cleanText(format?['mime_type']).startsWith('audio/mpeg');
          },
          (Map<String, dynamic> item) {
            final Map<String, dynamic>? format = _asStringMap(item['format']);
            return format?['protocol'] == 'hls' &&
                _cleanText(item['preset']).startsWith('aac_160');
          },
          (Map<String, dynamic> item) {
            final Map<String, dynamic>? format = _asStringMap(item['format']);
            return format?['protocol'] == 'hls' &&
                _cleanText(format?['mime_type']).startsWith('audio/mpeg');
          },
          (Map<String, dynamic> item) {
            final Map<String, dynamic>? format = _asStringMap(item['format']);
            return format?['protocol'] == 'hls';
          },
        ];
    for (final bool Function(Map<String, dynamic>) matches in preferences) {
      for (final Map<String, dynamic> item in usable) {
        if (matches(item)) {
          return <String, dynamic>{
            ...item,
            'protocol': _asStringMap(item['format'])?['protocol'] ?? 'unknown',
          };
        }
      }
    }
    return null;
  }

  bool _isPreviewOnly(Map<String, dynamic> track) {
    if (track['policy'] == 'SNIP') return true;
    final int duration = _nonNegativeInt(track['duration']) ?? 0;
    final int fullDuration = _nonNegativeInt(track['full_duration']) ?? 0;
    if (fullDuration > duration && duration > 0 && duration <= 30000) {
      return true;
    }
    final Map<String, dynamic>? media = _asStringMap(track['media']);
    final Object? raw = media?['transcodings'];
    if (raw is! List<dynamic> || raw.isEmpty) return false;
    return raw
        .map(_asStringMap)
        .whereType<Map<String, dynamic>>()
        .every((Map<String, dynamic> item) => item['snipped'] == true);
  }

  String? _clientIdFromNextData(String html) {
    const String marker = '<script id="__NEXT_DATA__" type="application/json">';
    final int start = html.indexOf(marker);
    if (start < 0) return null;
    final int jsonStart = start + marker.length;
    final int end = html.indexOf('</script>', jsonStart);
    if (end < 0) return null;
    try {
      final Map<String, dynamic>? payload = _asStringMap(
        jsonDecode(html.substring(jsonStart, end)),
      );
      final Map<String, dynamic>? runtime = _asStringMap(
        payload?['runtimeConfig'],
      );
      return _nullableText(runtime?['clientId']);
    } catch (_) {
      return null;
    }
  }

  String? _clientIdFromHydration(String html) {
    const String marker = 'window.__sc_hydration';
    final int start = html.indexOf(marker);
    if (start < 0) return null;
    final int equals = html.indexOf('=', start + marker.length);
    final int end = html.indexOf('</script>', equals + 1);
    if (equals < 0 || end < 0) return null;
    String raw = html.substring(equals + 1, end).trim();
    if (raw.endsWith(';')) raw = raw.substring(0, raw.length - 1).trim();
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! List<dynamic>) return null;
      for (final dynamic item in decoded) {
        final Map<String, dynamic>? entry = _asStringMap(item);
        if (entry?['hydratable'] != 'apiClient') continue;
        final Map<String, dynamic>? data = _asStringMap(entry?['data']);
        final String? id = _nullableText(data?['id']);
        if (id != null) return id;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Map<String, String> _headers(String accept) => <String, String>{
    'accept': accept,
    'accept-language': 'en-US,en;q=0.9',
    'user-agent': _userAgent,
  };

  static Map<String, dynamic>? _asStringMap(Object? value) {
    if (value is! Map<dynamic, dynamic>) return null;
    return value.map(
      (dynamic key, dynamic item) =>
          MapEntry<String, dynamic>(key.toString(), item),
    );
  }

  static String _cleanText(Object? value, [String fallback = '']) {
    final String cleaned = (value?.toString() ?? '')
        .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? fallback : cleaned;
  }

  static String? _nullableText(Object? value) {
    final String cleaned = _cleanText(value);
    return cleaned.isEmpty ? null : cleaned;
  }

  static int? _nonNegativeInt(Object? value) {
    final num? parsed = value is num ? value : num.tryParse('$value');
    if (parsed == null || !parsed.isFinite) return null;
    final int rounded = parsed.round();
    return rounded < 0 ? 0 : rounded;
  }

  static String _providerTrackId(String catalogId, String? explicitId) {
    final String candidate = _cleanText(explicitId).isNotEmpty
        ? _cleanText(explicitId)
        : catalogId.replaceFirst(RegExp(r'^soundcloud_'), '');
    if (!RegExp(r'^\d+$').hasMatch(candidate)) {
      throw const FormatException('Некорректный SoundCloud track id');
    }
    return candidate;
  }

  static Uri _soundCloudPermalink(String value) {
    final Uri? uri = Uri.tryParse(value.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        !_soundCloudHosts.contains(uri.host.toLowerCase())) {
      throw const FormatException('Введите корректную HTTPS-ссылку SoundCloud');
    }
    return uri.replace(fragment: '');
  }

  static bool _isSoundCloudPermalink(String value) {
    try {
      _soundCloudPermalink(value);
      return true;
    } catch (_) {
      return false;
    }
  }

  bool _isAllowedApiUrl(Uri uri) =>
      uri.scheme == 'https' &&
      uri.userInfo.isEmpty &&
      uri.host.toLowerCase() == Uri.parse(webApiBase).host.toLowerCase();

  static bool _isAllowedTranscodingUrl(String value) {
    final Uri? uri = Uri.tryParse(value);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.userInfo.isEmpty &&
        uri.host.toLowerCase() == 'api-v2.soundcloud.com';
  }

  static bool _isAllowedMediaUrl(String value) {
    final Uri? uri = Uri.tryParse(value);
    if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
      return false;
    }
    final String host = uri.host.toLowerCase();
    return host == 'sndcdn.com' ||
        host.endsWith('.sndcdn.com') ||
        host == 'playback.media-streaming.soundcloud.cloud';
  }

  static const Set<String> _soundCloudHosts = <String>{
    'soundcloud.com',
    'www.soundcloud.com',
    'm.soundcloud.com',
    'on.soundcloud.com',
  };
}
