import 'package:flutter/foundation.dart';

const String _apiBaseUrlFromEnv = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: '',
);
const String _wsUrlFromEnv = String.fromEnvironment('WS_URL', defaultValue: '');

// Dev-режим: дефолтный порт локального сервера (HTTP+WS в одном порту).
// Можно переопределить через --dart-define=API_BASE_URL / WS_URL.
const int _kDevDefaultPort = 4444;

/// Проверяет транспорт до начала сетевого запроса. В release учётные данные и
/// пароли комнат разрешено передавать только по TLS.
void validateConfiguredUrls({
  required String apiUrl,
  required String wsUrl,
  required bool releaseMode,
}) {
  if (!releaseMode) return;

  final Uri? apiUri = Uri.tryParse(apiUrl);
  if (apiUri == null || apiUri.scheme != 'https' || apiUri.host.isEmpty) {
    throw StateError(
      'API_BASE_URL must be a valid https URL in release builds',
    );
  }

  final Uri? wsUri = Uri.tryParse(wsUrl);
  if (wsUri == null || wsUri.scheme != 'wss' || wsUri.host.isEmpty) {
    throw StateError('WS_URL must be a valid wss URL in release builds');
  }
}

void _validateEnvironmentUrls() {
  final String derivedWsUrl = _wsUrlFromEnv.isNotEmpty
      ? _wsUrlFromEnv
      : (_apiBaseUrlFromEnv.isEmpty
            ? ''
            : _deriveWebSocketUrl(_apiBaseUrlFromEnv));
  validateConfiguredUrls(
    apiUrl: _apiBaseUrlFromEnv,
    wsUrl: derivedWsUrl,
    releaseMode: kReleaseMode,
  );
}

String _deriveWebSocketUrl(String apiUrl) {
  final Uri? parsed = Uri.tryParse(apiUrl);
  if (parsed == null || parsed.host.isEmpty) return '';
  final String scheme = parsed.scheme == 'https' ? 'wss' : 'ws';
  return parsed.replace(scheme: scheme).toString();
}

/// Runtime API configuration.
///
/// В release-сборках не должно быть IP VPS или object storage.
/// Передавай только публичный домен reverse proxy/CDN/WAF:
///
/// flutter build apk --dart-define=API_BASE_URL=https://api.example.com \
///   --dart-define=WS_URL=wss://api.example.com/ws
///
/// Полностью скрыть домен от владельца устройства невозможно: endpoint виден
/// в сетевом трафике. Поэтому VPS должен быть закрыт firewall'ом и принимать
/// трафик только от reverse proxy/WAF.
List<String> _apiBaseUrlCandidates() {
  if (kReleaseMode) _validateEnvironmentUrls();
  if (_apiBaseUrlFromEnv.isEmpty) {
    // В проде обязателен явный домен (через reverse proxy).
    if (kReleaseMode) {
      throw StateError(
        'API_BASE_URL is not configured. Build with --dart-define=API_BASE_URL=https://your-api-domain',
      );
    }

    // В debug/profile разрешаем авто-поиск (см. ResonanseApiClient.ensureResolved()).
    // Здесь возвращаем только базовые "типовые" варианты. LAN-поиск делаем отдельно,
    // потому что он асинхронный.
    return <String>[
      'http://10.0.2.2:$_kDevDefaultPort', // Android Emulator -> host machine
      'http://10.0.3.2:$_kDevDefaultPort', // Genymotion
      'http://127.0.0.1:$_kDevDefaultPort',
      'http://localhost:$_kDevDefaultPort',
    ];
  }
  return <String>[_apiBaseUrlFromEnv];
}

List<String> _wsUrlCandidates() {
  if (kReleaseMode) _validateEnvironmentUrls();
  if (_wsUrlFromEnv.isNotEmpty) {
    return <String>[_wsUrlFromEnv];
  }

  if (_apiBaseUrlFromEnv.isEmpty) {
    if (kReleaseMode) {
      throw StateError(
        'WS_URL is not configured. Build with --dart-define=WS_URL=wss://your-api-domain',
      );
    }
    // В debug/profile WS будет выведен из найденного API_BASE_URL после резолва.
    return <String>[];
  }

  final Uri apiUri = Uri.parse(_apiBaseUrlFromEnv);
  final String scheme = apiUri.scheme == 'https' ? 'wss' : 'ws';
  return <String>[apiUri.replace(scheme: scheme).toString()];
}

String _activeApiBaseUrl = _apiBaseUrlFromEnv;
String _activeWsUrl = _wsUrlFromEnv.isNotEmpty
    ? _wsUrlFromEnv
    : (_apiBaseUrlFromEnv.isNotEmpty
          ? Uri.parse(_apiBaseUrlFromEnv)
                .replace(
                  scheme: Uri.parse(_apiBaseUrlFromEnv).scheme == 'https'
                      ? 'wss'
                      : 'ws',
                )
                .toString()
          : '');

String get apiBaseUrl => _activeApiBaseUrl;
String get wsUrl => _activeWsUrl;

void pinBaseUrlsFromApi(String apiUrl) {
  final Uri parsed = Uri.parse(apiUrl);
  final String wsScheme = parsed.scheme == 'https' ? 'wss' : 'ws';
  final String derivedWsUrl = parsed.replace(scheme: wsScheme).toString();
  final String configuredWsUrl = _wsUrlFromEnv.isNotEmpty
      ? _wsUrlFromEnv
      : derivedWsUrl;
  validateConfiguredUrls(
    apiUrl: apiUrl,
    wsUrl: configuredWsUrl,
    releaseMode: kReleaseMode,
  );
  _activeApiBaseUrl = apiUrl;
  _activeWsUrl = configuredWsUrl;
}

void resetPinnedBaseUrls() {
  _activeApiBaseUrl = _apiBaseUrlFromEnv;
  _activeWsUrl = _wsUrlFromEnv.isNotEmpty
      ? _wsUrlFromEnv
      : (_apiBaseUrlFromEnv.isEmpty
            ? ''
            : _deriveWebSocketUrl(_apiBaseUrlFromEnv));
}

List<String> apiBaseUrlCandidates() {
  final List<String> configured = _apiBaseUrlCandidates();
  if (_activeApiBaseUrl.isEmpty) return configured;
  return <String>{_activeApiBaseUrl, ...configured}.toList();
}

List<String> wsUrlCandidates() => _wsUrlCandidates();

String get uploadEndpoint => '$apiBaseUrl/upload';
