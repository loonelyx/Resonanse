import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// User-configured HTTP proxy for SoundCloud traffic, modelled after the
/// competing app's escape hatch: when the provider CDN is unreachable from
/// the listener's network — and no Resonanse server exists to relay — the
/// user points the app at a proxy they control (the VPN app's local HTTP
/// proxy, a home proxy, anything that speaks HTTP CONNECT).
///
/// Scope: SoundCloud search/resolve, artwork and stream downloads only. The
/// Resonanse API client and other services are deliberately never proxied.
class ProxySettingsService extends ChangeNotifier {
  ProxySettingsService();

  static const String _enabledKey = 'proxy.enabled';
  static const String _urlKey = 'proxy.url';
  static const String _proxyCoversKey = 'proxy.covers';
  static const String _proxyTracksKey = 'proxy.tracks';

  bool _enabled = false;
  String _url = '';
  bool _proxyCovers = true;
  bool _proxyTracks = true;

  bool get enabled => _enabled;

  /// Proxy URL like `http://192.168.1.2:8080`.
  String get url => _url;

  bool get proxyCovers => _proxyCovers;
  bool get proxyTracks => _proxyTracks;

  /// True when the proxy is switched on AND an address is present.
  bool get isActive => _enabled && _url.trim().isNotEmpty;

  bool get coversProxied => isActive && _proxyCovers;
  bool get tracksProxied => isActive && _proxyTracks;

  Future<void> load() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool(_enabledKey) ?? false;
    _url = prefs.getString(_urlKey) ?? '';
    _proxyCovers = prefs.getBool(_proxyCoversKey) ?? true;
    _proxyTracks = prefs.getBool(_proxyTracksKey) ?? true;
    notifyListeners();
  }

  Future<void> setEnabled(bool value) async {
    if (value == _enabled) return;
    _enabled = value;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, value);
  }

  Future<void> setUrl(String value) async {
    final String cleaned = value.trim();
    if (cleaned == _url) return;
    _url = cleaned;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_urlKey, cleaned);
  }

  Future<void> setProxyCovers(bool value) async {
    if (value == _proxyCovers) return;
    _proxyCovers = value;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_proxyCoversKey, value);
  }

  Future<void> setProxyTracks(bool value) async {
    if (value == _proxyTracks) return;
    _proxyTracks = value;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_proxyTracksKey, value);
  }
}

/// Validates a user-entered proxy URL. Returns null when acceptable,
/// otherwise a human-readable problem (mirrors the reference app's
/// `invalid_format` feedback).
String? validateProxyUrl(String raw) {
  final String value = raw.trim();
  if (value.isEmpty) return null; // empty = proxy disabled
  final Uri? uri = Uri.tryParse(value);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return 'Адрес должен быть вида http://IP:ПОРТ';
  }
  if (uri.scheme != 'http') {
    // dart:io HttpClient speaks HTTP CONNECT; SOCKS is not supported.
    return 'Поддерживается только http:// прокси';
  }
  if (!uri.hasPort || uri.port <= 0) {
    return 'Укажите порт: http://IP:ПОРТ';
  }
  if (uri.userInfo.isNotEmpty) {
    return 'Логин и пароль в адресе не поддерживаются';
  }
  return null;
}

/// Normalises a validated proxy URL into the `host:port` form the
/// dart:io proxy directive expects.
String proxyHostPort(String raw) {
  final Uri uri = Uri.parse(raw.trim());
  return '${uri.host}:${uri.hasPort ? uri.port : 80}';
}

/// Builds the HTTP clients used by SoundCloud-bound traffic. A change of
/// settings must produce a NEW client: existing connections on the old
/// client keep their (unproxied) path until they finish, which is the
/// desired graceful behaviour.
class ProxyAwareHttpClientFactory {
  ProxyAwareHttpClientFactory(this._settings) {
    _settings.addListener(_onSettingsChanged);
  }

  final ProxySettingsService _settings;

  http.Client? _coversClient;
  http.Client? _tracksClient;

  void _onSettingsChanged() {
    // Drop cached clients so the next request picks up new proxy settings.
    _coversClient?.close();
    _tracksClient?.close();
    _coversClient = null;
    _tracksClient = null;
  }

  /// Client for artwork downloads (covers).
  http.Client coversClient() {
    return _coversClient ??= _build(_settings.coversProxied);
  }

  /// Client for search/resolve/stream downloads (tracks).
  http.Client tracksClient() {
    return _tracksClient ??= _build(_settings.tracksProxied);
  }

  http.Client _build(bool proxied) {
    if (!proxied || !_settings.isActive) return http.Client();
    final HttpClient inner = HttpClient()
      ..findProxy = (Uri _) => 'PROXY ${proxyHostPort(_settings.url)}';
    return IOClient(inner);
  }

  void dispose() {
    _settings.removeListener(_onSettingsChanged);
    _coversClient?.close();
    _tracksClient?.close();
  }
}

/// Quick connectivity probe used by the settings sheet ("Проверить") before
/// the user commits the proxy: opens a proxied connection to a known
/// SoundCloud endpoint and reports the outcome.
Future<ProxyProbeResult> probeProxy(String proxyUrl) async {
  final String? validationError = validateProxyUrl(proxyUrl);
  if (validationError != null) {
    return ProxyProbeResult(validFormat: false, error: validationError);
  }
  if (proxyUrl.trim().isEmpty) {
    return const ProxyProbeResult(validFormat: true, reachable: false);
  }
  final HttpClient inner = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..findProxy = (Uri _) => 'PROXY ${proxyHostPort(proxyUrl)}';
  final http.Client client = IOClient(inner);
  try {
    // m.soundcloud.com is the same host the client bootstraps its API
    // credentials from, so reaching it proves the whole SoundCloud path.
    final http.Response response = await client
        .get(Uri.parse('https://m.soundcloud.com/_remote-state'))
        .timeout(const Duration(seconds: 8));
    // Any HTTP answer (including 4xx/5xx) proves the tunnel works; only a
    // transport failure means the proxy is unusable.
    return ProxyProbeResult(
      validFormat: true,
      reachable: true,
      httpStatus: response.statusCode,
    );
  } catch (error) {
    return ProxyProbeResult(
      validFormat: true,
      reachable: false,
      error: '$error'.split('\n').first,
    );
  } finally {
    client.close();
  }
}

class ProxyProbeResult {
  const ProxyProbeResult({
    required this.validFormat,
    this.reachable = false,
    this.httpStatus,
    this.error,
  });

  final bool validFormat;
  final bool reachable;
  final int? httpStatus;
  final String? error;
}
