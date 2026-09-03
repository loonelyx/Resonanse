import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:resonanse/core/network/proxy_settings_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });
  group('validateProxyUrl', () {
    test('accepts http URLs with host and port', () {
      expect(validateProxyUrl('http://192.168.1.2:8080'), isNull);
      expect(validateProxyUrl('http://proxy.home:3128'), isNull);
      expect(validateProxyUrl('  http://10.0.2.2:8888  '), isNull);
    });

    test('accepts an empty value as "disabled"', () {
      expect(validateProxyUrl(''), isNull);
      expect(validateProxyUrl('   '), isNull);
    });

    test('rejects non-http schemes', () {
      expect(validateProxyUrl('socks5://1.2.3.4:1080'), isNotNull);
      expect(validateProxyUrl('https://proxy.example.com'), isNotNull);
    });

    test('rejects missing port and garbage', () {
      expect(validateProxyUrl('http://1.2.3.4'), isNotNull);
      expect(validateProxyUrl('not a url'), isNotNull);
      expect(validateProxyUrl('192.168.1.2:8080'), isNotNull);
    });

    test('rejects credentials embedded in the URL', () {
      expect(validateProxyUrl('http://user:pass@1.2.3.4:8080'), isNotNull);
    });
  });

  group('proxyHostPort', () {
    test('formats host and explicit port', () {
      expect(proxyHostPort('http://192.168.1.2:8080'), '192.168.1.2:8080');
    });

    test('defaults to port 80 when omitted', () {
      expect(proxyHostPort('http://proxy.home'), 'proxy.home:80');
    });
  });

  group('ProxySettingsService', () {
    test('starts disabled and inactive', () {
      final ProxySettingsService service = ProxySettingsService();
      expect(service.enabled, isFalse);
      expect(service.isActive, isFalse);
      expect(service.coversProxied, isFalse);
      expect(service.tracksProxied, isFalse);
    });

    test('isActive requires both the switch and an address', () {
      final ProxySettingsService service = ProxySettingsService();
      service.setEnabled(true);
      expect(service.isActive, isFalse); // no URL yet

      service.setUrl('http://1.2.3.4:8080');
      expect(service.isActive, isTrue);
      expect(service.coversProxied, isTrue); // default toggles on
      expect(service.tracksProxied, isTrue);

      service.setProxyTracks(false);
      expect(service.tracksProxied, isFalse);
      expect(service.coversProxied, isTrue); // independent
    });
  });
}
