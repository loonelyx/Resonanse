import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/api_config.dart';

void main() {
  group('validateConfiguredUrls', () {
    test('accepts TLS endpoints in release', () {
      expect(
        () => validateConfiguredUrls(
          apiUrl: 'https://api.example.com',
          wsUrl: 'wss://api.example.com/ws',
          releaseMode: true,
        ),
        returnsNormally,
      );
    });

    test('rejects cleartext HTTP in release', () {
      expect(
        () => validateConfiguredUrls(
          apiUrl: 'http://api.example.com',
          wsUrl: 'wss://api.example.com/ws',
          releaseMode: true,
        ),
        throwsStateError,
      );
    });

    test('rejects cleartext WebSocket in release', () {
      expect(
        () => validateConfiguredUrls(
          apiUrl: 'https://api.example.com',
          wsUrl: 'ws://api.example.com/ws',
          releaseMode: true,
        ),
        throwsStateError,
      );
    });

    test('allows local cleartext endpoints outside release', () {
      expect(
        () => validateConfiguredUrls(
          apiUrl: 'http://127.0.0.1:4444',
          wsUrl: 'ws://127.0.0.1:4444',
          releaseMode: false,
        ),
        returnsNormally,
      );
    });
  });
}
