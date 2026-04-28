import 'dart:io' show Platform;

const String _apiBaseUrlFromEnv = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: '',
);
const String _wsUrlFromEnv = String.fromEnvironment(
  'WS_URL',
  defaultValue: '',
);
const List<String> _defaultLanHosts = <String>[
  '192.168.0.13',
  '192.168.0.10',
];

List<String> _apiBaseUrlCandidates() {
  if (_apiBaseUrlFromEnv.isNotEmpty) {
    return <String>[_apiBaseUrlFromEnv];
  }
  if (Platform.isAndroid) {
    // Android emulator host loopback.
    return <String>['http://10.0.2.2:3000'];
  }
  return _defaultLanHosts.map((String host) => 'http://$host:3000').toList();
}

List<String> _wsUrlCandidates() {
  if (_wsUrlFromEnv.isNotEmpty) {
    return <String>[_wsUrlFromEnv];
  }
  if (Platform.isAndroid) {
    // Android emulator host loopback.
    return <String>['ws://10.0.2.2:8080'];
  }
  return _defaultLanHosts.map((String host) => 'ws://$host:8080').toList();
}

String _activeApiBaseUrl = _apiBaseUrlCandidates().first;
String _activeWsUrl = _wsUrlCandidates().first;

String get apiBaseUrl => _activeApiBaseUrl;
String get wsUrl => _activeWsUrl;

void pinBaseUrlsFromApi(String apiUrl) {
  _activeApiBaseUrl = apiUrl;
  final Uri parsed = Uri.parse(apiUrl);
  final String wsScheme = parsed.scheme == 'https' ? 'wss' : 'ws';
  final Uri wsUri = Uri(
    scheme: wsScheme,
    host: parsed.host,
    port: parsed.hasPort ? (parsed.port == 3000 ? 8080 : parsed.port) : 8080,
  );
  _activeWsUrl = wsUri.toString();
}

List<String> apiBaseUrlCandidates() => _apiBaseUrlCandidates();
List<String> wsUrlCandidates() => _wsUrlCandidates();

const String testTrackUrl =
    'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3';
String get uploadEndpoint => '$apiBaseUrl/upload';
