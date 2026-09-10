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

    test('accepts https and SOCKS5 proxies too', () {
      expect(validateProxyUrl('https://proxy.example.com:443'), isNull);
      expect(validateProxyUrl('socks5://1.2.3.4:1080'), isNull);
      expect(validateProxyUrl('socks5h://1.2.3.4:1080'), isNull);
      expect(validateProxyUrl('SOCKS5://1.2.3.4:1080'), isNull);
    });

    test('rejects schemes nothing here can speak', () {
      expect(validateProxyUrl('ftp://1.2.3.4:21'), isNotNull);
      expect(validateProxyUrl('socks4://1.2.3.4:1080'), isNotNull);
      expect(validateProxyUrl('ss://abc@1.2.3.4:8388'), isNotNull);
    });

    test('rejects missing port and garbage', () {
      expect(validateProxyUrl('http://1.2.3.4'), isNotNull);
      expect(validateProxyUrl('socks5://1.2.3.4'), isNotNull);
      expect(validateProxyUrl('not a url'), isNotNull);
      expect(validateProxyUrl('192.168.1.2:8080'), isNotNull);
    });

    test('accepts user:password credentials for http and SOCKS5', () {
      expect(validateProxyUrl('http://user:pass@1.2.3.4:8080'), isNull);
      expect(validateProxyUrl('socks5://user:pass@1.2.3.4:1080'), isNull);
      // A lone user name without a password is not a usable credential.
      expect(validateProxyUrl('socks5://user@1.2.3.4:1080'), isNotNull);
    });
  });

  group('ProxyEndpoint', () {
    test('parses type, host, port and credentials', () {
      final ProxyEndpoint http = ProxyEndpoint.parse('http://10.0.0.2:3128')!;
      expect(http.type, ProxyType.http);
      expect(http.host, '10.0.0.2');
      expect(http.port, 3128);
      expect(http.username, isNull);
      expect(http.hasCredentials, isFalse);

      final ProxyEndpoint socks = ProxyEndpoint.parse(
        'socks5://me:s%40cret@proxy.home:1080',
      )!;
      expect(socks.type, ProxyType.socks5);
      expect(socks.host, 'proxy.home');
      expect(socks.port, 1080);
      expect(socks.username, 'me');
      expect(socks.password, 's@cret');
      expect(socks.hasCredentials, isTrue);

      expect(
        ProxyEndpoint.parse('https://relay.example:8443')!.type,
        ProxyType.https,
      );
      expect(
        ProxyEndpoint.parse('socks5h://1.2.3.4:1080')!.type,
        ProxyType.socks5,
      );
      expect(ProxyEndpoint.parse(''), isNull);
      expect(ProxyEndpoint.parse('ftp://1.2.3.4:21'), isNull);
    });

    test(
      'http(s) proxies use the dart:io PROXY directive, SOCKS5 goes direct',
      () {
        // HTTP CONNECT proxies are handled by HttpClient itself, credentials
        // included; a SOCKS5 tunnel is opened by our connection factory, so the
        // client must believe the connection is direct.
        expect(
          ProxyEndpoint.parse('http://10.0.0.2:3128')!.findProxyDirective,
          'PROXY 10.0.0.2:3128',
        );
        expect(
          ProxyEndpoint.parse('http://me:pw@10.0.0.2:3128')!.findProxyDirective,
          'PROXY me:pw@10.0.0.2:3128',
        );
        expect(
          ProxyEndpoint.parse('https://relay.example:8443')!.findProxyDirective,
          'PROXY relay.example:8443',
        );
        expect(
          ProxyEndpoint.parse('socks5://1.2.3.4:1080')!.findProxyDirective,
          'DIRECT',
        );
      },
    );

    test('describes itself for the settings badge', () {
      expect(ProxyEndpoint.parse('http://1.2.3.4:8080')!.type.label, 'HTTP');
      expect(ProxyEndpoint.parse('https://1.2.3.4:8080')!.type.label, 'HTTPS');
      expect(
        ProxyEndpoint.parse('socks5://1.2.3.4:1080')!.type.label,
        'SOCKS5',
      );
    });
  });

  group('proxyHostPort', () {
    test('formats host and explicit port', () {
      expect(proxyHostPort('http://192.168.1.2:8080'), '192.168.1.2:8080');
    });

    test('defaults to the scheme port when omitted', () {
      expect(proxyHostPort('http://proxy.home'), 'proxy.home:80');
      expect(proxyHostPort('https://proxy.home'), 'proxy.home:443');
      expect(proxyHostPort('socks5://proxy.home'), 'proxy.home:1080');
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
