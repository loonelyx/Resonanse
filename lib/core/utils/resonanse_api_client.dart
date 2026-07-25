import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'api_config.dart';
import 'auth_service.dart';

class ResonanseApiClient {
  ResonanseApiClient._();

  static const String clientName = 'Resonanse';
  static const String protocolVersion = '1';
  static const int _kDevDefaultPort = 4444;
  static const Duration _requestTimeout = Duration(seconds: 15);

  static Future<void>? _resolveFuture;

  static Map<String, String> baseHeaders({Map<String, String>? extra, bool skipAuth = false}) {
    final Map<String, String> headers = <String, String>{
      'x-resonanse-client': clientName,
      'x-resonanse-protocol': protocolVersion,
      'x-resonanse-platform': Platform.operatingSystem,
      if (extra != null) ...extra,
    };

    if (!skipAuth) {
      final String? authHeader = AuthService.instance.authHeader;
      if (authHeader != null) {
        headers['Authorization'] = authHeader;
      }
    }

    return headers;
  }

  /// Делает приложение "без запар" для локальной разработки:
  /// - на Android Emulator пробуем 10.0.2.2
  /// - на реальном телефоне пробуем найти сервер в текущей LAN /24
  /// - результат кешируется в глобальных apiBaseUrl/wsUrl через pinBaseUrlsFromApi()
  ///
  /// В release-сборках это не используется: там API_BASE_URL задаётся через --dart-define.
  static Future<void> ensureResolved() {
    // Уже есть активный URL — всё ок.
    if (apiBaseUrl.isNotEmpty) {
      // На всякий случай допиним WS, если он ещё пустой.
      if (wsUrl.isEmpty) {
        pinBaseUrlsFromApi(apiBaseUrl);
      }
      return Future<void>.value();
    }

    // Делаем резолв один раз, даже если одновременно прилетело несколько запросов.
    _resolveFuture ??= _resolveDevBaseUrl();
    return _resolveFuture!;
  }

  /// Сбрасывает закешированный результат авто-резолва.
  /// Полезно при смене сети (Wi-Fi → мобильный интернет и обратно).
  static void resetResolved() {
    _resolveFuture = null;
  }

  static Future<void> _resolveDevBaseUrl() async {
    // Release builds must use the explicitly configured API_BASE_URL and must
    // never probe arbitrary hosts on the user's local network.
    if (kReleaseMode) return;

    try {
      // 1) Быстрые кандидаты (эмулятор/localhost и т.п.)
      final List<String> initialCandidates = <String>[
        ...apiBaseUrlCandidates(),
      ];

      final String? initial = await _firstReachableBaseUrl(initialCandidates);
      if (initial != null) {
        pinBaseUrlsFromApi(initial);
        return;
      }

      // 2) Если не нашли — пробуем поиск по LAN (реальный телефон / Wi‑Fi).
      final String? lan = await _discoverInLocalLan(port: _kDevDefaultPort);
      if (lan != null) {
        pinBaseUrlsFromApi(lan);
        return;
      }
    } finally {
      // Сбрасываем _resolveFuture, чтобы при следующей попытке
      // (например, после смены сети) можно было пересканировать.
      if (apiBaseUrl.isEmpty) {
        _resolveFuture = null;
      }
    }
  }

  static Future<String?> _firstReachableBaseUrl(List<String> candidates) async {
    final Set<String> uniq = <String>{};
    for (final String raw in candidates) {
      final String url = raw.trim();
      if (url.isEmpty) continue;
      if (!uniq.add(url)) continue;
      final bool ok = await _probeStatus(url);
      if (ok) return url;
    }
    return null;
  }

  static Future<bool> _probeStatus(String baseUrl) async {
    final Uri uri = Uri.parse('$baseUrl/status');
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 350);

    try {
      final HttpClientRequest request = await client.getUrl(uri).timeout(
            const Duration(milliseconds: 500),
          );
      baseHeaders().forEach(request.headers.set);
      final HttpClientResponse response = await request.close().timeout(
            const Duration(milliseconds: 700),
          );
      // Сервер отдаёт 200 на /status только если заголовки корректные.
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  static Future<String?> _discoverInLocalLan({required int port}) async {
    // Собираем /24 префиксы со всех IPv4 адресов устройства (обычно Wi‑Fi).
    final List<NetworkInterface> interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );

    final Set<String> prefixes = <String>{};
    for (final NetworkInterface iface in interfaces) {
      for (final InternetAddress addr in iface.addresses) {
        final List<String> parts = addr.address.split('.');
        if (parts.length != 4) continue;
        prefixes.add('${parts[0]}.${parts[1]}.${parts[2]}');
      }
    }
    if (prefixes.isEmpty) return null;

    // Сначала пробуем "частые" адреса, чтобы не сканировать всю подсеть.
    const List<int> commonHosts = <int>[
      1,
      2,
      10,
      20,
      50,
      100,
      101,
      102,
      200,
      254,
    ];

    for (final String prefix in prefixes) {
      final List<String> fast = <String>[
        for (final int host in commonHosts) 'http://$prefix.$host:$port',
      ];
      final String? hit = await _firstReachableBaseUrl(fast);
      if (hit != null) return hit;
    }

    // Если не нашли — делаем более широкий поиск, но ограничиваем параллелизм.
    for (final String prefix in prefixes) {
      final List<String> all = <String>[
        for (int host = 1; host <= 254; host += 1) 'http://$prefix.$host:$port',
      ];
      final String? hit = await _firstReachableBaseUrlWithPool(all, poolSize: 24);
      if (hit != null) return hit;
    }

    return null;
  }

  static Future<String?> _firstReachableBaseUrlWithPool(
    List<String> candidates, {
    required int poolSize,
  }) async {
    final List<String> uniq = <String>[];
    final Set<String> seen = <String>{};
    for (final String raw in candidates) {
      final String url = raw.trim();
      if (url.isEmpty) continue;
      if (seen.add(url)) uniq.add(url);
    }
    if (uniq.isEmpty) return null;

    final Completer<String?> completer = Completer<String?>();
    int index = 0;
    int active = 0;

    void schedule() {
      if (completer.isCompleted) return;

      while (active < poolSize && index < uniq.length && !completer.isCompleted) {
        final String url = uniq[index++];
        active += 1;
        _probeStatus(url).then((bool ok) {
          active -= 1;
          if (ok && !completer.isCompleted) {
            completer.complete(url);
            return;
          }
          if (index >= uniq.length && active == 0 && !completer.isCompleted) {
            completer.complete(null);
            return;
          }
          schedule();
        }).catchError((_) {
          active -= 1;
          if (index >= uniq.length && active == 0 && !completer.isCompleted) {
            completer.complete(null);
            return;
          }
          schedule();
        });
      }

      if (index >= uniq.length && active == 0 && !completer.isCompleted) {
        completer.complete(null);
      }
    }

    schedule();
    return completer.future;
  }

  static Future<http.Response> get(
    String path, {
    Map<String, String>? headers,
    bool skipAuth = false,
  }) async {
    await ensureResolved();
    Object? lastError;
    for (final String baseUrl in apiBaseUrlCandidates()) {
      try {
        final http.Response response = await http.get(
          Uri.parse('$baseUrl$path'),
          headers: baseHeaders(extra: headers, skipAuth: skipAuth),
        ).timeout(_requestTimeout);
        pinBaseUrlsFromApi(baseUrl);
        return response;
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ?? Exception('Не удалось подключиться к серверу');
  }

  static Future<http.Response> postJson(
    String path,
    Map<String, dynamic> body, {
    Map<String, String>? headers,
    bool skipAuth = false,
    String method = 'POST',
  }) async {
    await ensureResolved();
    final List<String> candidates = apiBaseUrlCandidates();
    if (candidates.isEmpty) throw Exception('Не настроен адрес сервера');

    // POST может менять состояние сервера, поэтому никогда не повторяем его
    // автоматически на другом обнаруженном адресе.
    final String baseUrl = candidates.first;
    final http.Request request = http.Request(method, Uri.parse('$baseUrl$path'))
      ..headers.addAll(baseHeaders(
        extra: <String, String>{
          'Content-Type': 'application/json',
          if (headers != null) ...headers,
        },
        skipAuth: skipAuth,
      ))
      ..body = jsonEncode(body);
    final http.StreamedResponse streamed = await request.send().timeout(_requestTimeout);
    final http.Response response = await http.Response.fromStream(streamed).timeout(_requestTimeout);
    pinBaseUrlsFromApi(baseUrl);
    return response;
  }

  static http.MultipartRequest multipartPost(
    String endpoint, {
    Map<String, String>? headers,
  }) {
    return http.MultipartRequest('POST', Uri.parse(endpoint))
      ..headers.addAll(baseHeaders(extra: headers));
  }
}
