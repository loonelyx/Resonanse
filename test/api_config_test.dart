import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/api_config.dart';
import 'package:resonanse/core/utils/resonanse_api_client.dart';

void main() {
  tearDown(resetPinnedBaseUrls);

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

  test('a discovered server becomes the first HTTP candidate', () {
    pinBaseUrlsFromApi('http://192.168.1.42:4444');
    expect(apiBaseUrl, 'http://192.168.1.42:4444');
    expect(apiBaseUrlCandidates().first, 'http://192.168.1.42:4444');
    expect(wsUrl, 'ws://192.168.1.42:4444');
  });

  test('reset clears a runtime-discovered server', () {
    pinBaseUrlsFromApi('http://192.168.1.42:4444');
    resetPinnedBaseUrls();
    expect(apiBaseUrl, isEmpty);
    expect(wsUrl, isEmpty);
  });

  test('broad LAN discovery is explicit opt-in and ignores VPN/public IPs', () {
    expect(devLanDiscoveryEnabled, isFalse);
    expect(isEligibleLanDiscoveryInterface('wlan0'), isTrue);
    expect(isEligibleLanDiscoveryInterface('eth0'), isTrue);
    expect(isEligibleLanDiscoveryInterface('tun0'), isFalse);
    expect(isEligibleLanDiscoveryInterface('rmnet_data0'), isFalse);
    expect(isPrivateLanDiscoveryAddress('192.168.1.20'), isTrue);
    expect(isPrivateLanDiscoveryAddress('10.20.30.40'), isTrue);
    expect(isPrivateLanDiscoveryAddress('172.31.2.4'), isTrue);
    expect(isPrivateLanDiscoveryAddress('172.32.2.4'), isFalse);
    expect(isPrivateLanDiscoveryAddress('8.8.8.8'), isFalse);
  });

  test('failed LAN scans respect the cooldown window', () {
    final DateTime attempt = DateTime.utc(2026, 8, 3, 12);
    expect(
      lanDiscoveryCooldownElapsed(
        lastAttempt: attempt,
        now: attempt.add(const Duration(seconds: 119)),
      ),
      isFalse,
    );
    expect(
      lanDiscoveryCooldownElapsed(
        lastAttempt: attempt,
        now: attempt.add(const Duration(minutes: 2)),
      ),
      isTrue,
    );
  });
}
