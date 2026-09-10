import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'socks5_tunnel.dart';

/// Kinds of proxy the SoundCloud traffic can be routed through.
enum ProxyType {
  /// Plain HTTP proxy speaking `CONNECT` (the VPN app's local proxy, a home
  /// squid, …). Handled by dart:io's own proxy support.
  http('HTTP', 80),

  /// The same, but the connection *to the proxy* is TLS — a proxy exposed on
  /// the public internet with a certificate.
  https('HTTPS', 443),

  /// SOCKS5 with optional username/password; the target name is resolved on
  /// the proxy (`socks5h` semantics). Tunnelled by [Socks5Tunnel].
  socks5('SOCKS5', 1080);

  const ProxyType(this.label, this.defaultPort);

  final String label;
  final int defaultPort;

  static ProxyType? fromScheme(String scheme) {
    return switch (scheme.toLowerCase()) {
      'http' => ProxyType.http,
      'https' => ProxyType.https,
      'socks5' || 'socks5h' => ProxyType.socks5,
      _ => null,
    };
  }
}

/// A parsed, validated proxy address.
@immutable
class ProxyEndpoint {
  const ProxyEndpoint({
    required this.type,
    required this.host,
    required this.port,
    this.username,
    this.password,
  });

  final ProxyType type;
  final String host;
  final int port;
  final String? username;
  final String? password;

  bool get hasCredentials => username != null && username!.isNotEmpty;

  /// What dart:io's `HttpClient.findProxy` must return for this endpoint.
  /// HTTP(S) proxies are driven by the client itself (credentials included);
  /// a SOCKS5 tunnel is opened by our connection factory, so the client has
  /// to believe the connection is direct.
  String get findProxyDirective {
    if (type == ProxyType.socks5) return 'DIRECT';
    final String auth = hasCredentials ? '$username:${password ?? ''}@' : '';
    return 'PROXY $auth$host:$port';
  }

  /// Parses `scheme://[user:password@]host[:port]`; null when unusable.
  static ProxyEndpoint? parse(String raw) {
    final String value = raw.trim();
    if (value.isEmpty) return null;
    final Uri? uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
    final ProxyType? type = ProxyType.fromScheme(uri.scheme);
    if (type == null) return null;
    String? username;
    String? password;
    if (uri.userInfo.isNotEmpty) {
      final int colon = uri.userInfo.indexOf(':');
      if (colon <= 0) return null; // a user without a password is not usable
      username = Uri.decodeComponent(uri.userInfo.substring(0, colon));
      password = Uri.decodeComponent(uri.userInfo.substring(colon + 1));
    }
    return ProxyEndpoint(
      type: type,
      host: uri.host,
      port: uri.hasPort ? uri.port : type.defaultPort,
      username: username,
      password: password,
    );
  }
}

/// User-configured proxy for SoundCloud traffic, modelled after the competing
/// app's escape hatch: when the provider CDN is unreachable from the
/// listener's network — and no Resonanse server exists to relay — the user
/// points the app at a proxy they control. HTTP `CONNECT`, HTTPS `CONNECT` and
/// SOCKS5 (with credentials) are supported, see [ProxyType].
///
/// Scope: SoundCloud search/resolve, artwork, stream downloads and — through
/// [shouldProxyStreamUrl] — direct progressive playback. The Resonanse API
/// client and other services are deliberately never proxied.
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

  /// Proxy URL like `http://192.168.1.2:8080` or `socks5://user:pw@host:1080`.
  String get url => _url;

  /// The parsed address, or null while the URL is empty or invalid.
  ProxyEndpoint? get endpoint => ProxyEndpoint.parse(_url);

  bool get proxyCovers => _proxyCovers;
  bool get proxyTracks => _proxyTracks;

  /// True when the proxy is switched on AND a usable address is present.
  bool get isActive => _enabled && endpoint != null;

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
    return 'Адрес должен быть вида http://IP:ПОРТ или socks5://IP:ПОРТ';
  }
  if (ProxyType.fromScheme(uri.scheme) == null) {
    return 'Поддерживаются http://, https:// и socks5:// прокси';
  }
  // Uri drops a scheme's default port (`https://host:443` has no `port`), so
  // the explicit port is checked on the text itself: a proxy address without
  // one is almost always a typo, whatever the scheme.
  if (!RegExp(r':\d+/?$').hasMatch(value)) {
    return 'Укажите порт: ${uri.scheme}://IP:ПОРТ';
  }
  if (uri.userInfo.isNotEmpty && ProxyEndpoint.parse(value) == null) {
    return 'Логин и пароль указываются как логин:пароль@';
  }
  return null;
}

/// Normalises a validated proxy URL into the `host:port` form the
/// dart:io proxy directive expects.
String proxyHostPort(String raw) {
  final ProxyEndpoint? endpoint = ProxyEndpoint.parse(raw);
  if (endpoint == null) {
    final Uri uri = Uri.parse(raw.trim());
    return '${uri.host}:${uri.hasPort ? uri.port : 80}';
  }
  return '${endpoint.host}:${endpoint.port}';
}

/// Hosts whose media the proxy may carry for playback: SoundCloud's own API
/// and CDN. Anything else — above all the Resonanse server's managed copies
/// and signed relay URLs — keeps the player's direct transport.
bool _isSoundCloudHost(String host) {
  final String lower = host.toLowerCase();
  return lower == 'soundcloud.com' ||
      lower.endsWith('.soundcloud.com') ||
      lower == 'sndcdn.com' ||
      lower.endsWith('.sndcdn.com');
}

/// True when a playback URL should be streamed through the proxied Dart
/// client instead of being handed to the platform player directly.
///
/// Only direct SoundCloud *progressive* streams qualify: HLS playlists point at
/// further segment URLs the tunnel cannot rewrite, so they keep the player's
/// own transport, and local files or Resonanse-managed URLs are never proxied.
bool shouldProxyStreamUrl(Uri url) {
  if (url.scheme != 'https' || !_isSoundCloudHost(url.host)) return false;
  final String path = url.path.toLowerCase();
  if (path.endsWith('.m3u8') || path.contains('/playlist/')) return false;
  if (url.host.toLowerCase().contains('hls')) return false;
  return true;
}

/// Configures a dart:io [HttpClient] to send every request through
/// [endpoint].
///
/// * HTTP: dart:io's own `CONNECT` support via `findProxy` (credentials
///   included in the directive).
/// * HTTPS: the same, but the socket to the proxy is opened with TLS through
///   `connectionFactory`; the client then tunnels the target's TLS inside it.
/// * SOCKS5: `findProxy` says direct and `connectionFactory` returns a socket
///   already tunnelled to the target by [Socks5Tunnel] and upgraded to TLS.
///   Only `https` targets are meaningful there — every SoundCloud endpoint is
///   `https` — and a plain `http` target fails closed rather than leaking
///   outside the proxy.
///
/// [tlsContext] overrides the trust store for the TLS handshakes this function
/// itself performs (to an HTTPS proxy, or to the target inside a SOCKS5
/// tunnel); the default is the platform's. Tests use it for a local CA.
void applyProxyToHttpClient(
  HttpClient client,
  ProxyEndpoint endpoint, {
  SecurityContext? tlsContext,
}) {
  client.findProxy = (Uri _) => endpoint.findProxyDirective;
  switch (endpoint.type) {
    case ProxyType.http:
      break;
    case ProxyType.https:
      client.connectionFactory = (Uri url, String? proxyHost, int? proxyPort) {
        if (proxyHost != null && proxyPort != null) {
          return SecureSocket.startConnect(
            proxyHost,
            proxyPort,
            context: tlsContext,
          );
        }
        return url.scheme == 'https'
            ? SecureSocket.startConnect(url.host, url.port, context: tlsContext)
            : Socket.startConnect(url.host, url.port);
      };
    case ProxyType.socks5:
      client.connectionFactory = (Uri url, String? _, int? _) {
        if (url.scheme != 'https') {
          return Future<ConnectionTask<Socket>>.error(
            SocketException(
              'SOCKS5 proxy: only https targets are supported '
              '(${url.scheme}://${url.host})',
            ),
          );
        }
        Socks5Tunnel? tunnel;
        bool cancelled = false;
        final Future<SecureSocket> socket =
            Socks5Tunnel.connect(
              proxyHost: endpoint.host,
              proxyPort: endpoint.port,
              targetHost: url.host,
              targetPort: url.hasPort ? url.port : 443,
              username: endpoint.username,
              password: endpoint.password,
            ).then((Socks5Tunnel opened) {
              tunnel = opened;
              if (cancelled) {
                opened.destroy();
                throw const SocketException('Connection attempt cancelled');
              }
              return opened.secure(host: url.host, context: tlsContext);
            });
        return Future<ConnectionTask<Socket>>.value(
          ConnectionTask.fromSocket<Socket>(socket, () {
            cancelled = true;
            tunnel?.destroy();
          }),
        );
      };
  }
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
    final ProxyEndpoint? endpoint = _settings.endpoint;
    if (!proxied || !_settings.isActive || endpoint == null) {
      return http.Client();
    }
    final HttpClient inner = HttpClient();
    applyProxyToHttpClient(inner, endpoint);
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
  final ProxyEndpoint? endpoint = ProxyEndpoint.parse(proxyUrl);
  if (endpoint == null) {
    return const ProxyProbeResult(validFormat: true, reachable: false);
  }
  final HttpClient inner = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5);
  applyProxyToHttpClient(inner, endpoint);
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
