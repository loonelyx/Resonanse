import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/network/proxy_settings_service.dart';

// Self-signed EC certificate for `localhost` / 127.0.0.1, test fixture only.
const String _testCertificate = '''
-----BEGIN CERTIFICATE-----
MIIBmjCCAT+gAwIBAgIUPydP8v7e9B/F4vfk3lwWJPycOWcwCgYIKoZIzj0EAwIw
FDESMBAGA1UEAwwJbG9jYWxob3N0MB4XDTI2MDkxMDE4NDE0MVoXDTM2MDkwNzE4
NDE0MVowFDESMBAGA1UEAwwJbG9jYWxob3N0MFkwEwYHKoZIzj0CAQYIKoZIzj0D
AQcDQgAEOHzN3RsPr8IehcpmWZRmYyrjv/x/lCRAU03Xz20OK7xZHk88vlJn9Oyv
fLdei6wDfWLYOWUvy5hZSPVl5hcorKNvMG0wHQYDVR0OBBYEFJ3CPWI+UsdKMw+H
EAf/XUKYmpK7MB8GA1UdIwQYMBaAFJ3CPWI+UsdKMw+HEAf/XUKYmpK7MA8GA1Ud
EwEB/wQFMAMBAf8wGgYDVR0RBBMwEYIJbG9jYWxob3N0hwR/AAABMAoGCCqGSM49
BAMCA0kAMEYCIQDFyedDAT+T8ek7WuO/ICEZiBsEEqiBBo6UXgRyp2fppwIhALht
AOPCrO8S5Tvhztt++r4R9vICqeHUTGGWTW9WZQZc
-----END CERTIFICATE-----
''';

const String _testPrivateKey = '''
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgMFMwr8GDs7/ajqn6
ztm0Wg8zI1TPXfQn9vh59y3afmChRANCAAQ4fM3dGw+vwh6FymZZlGZjKuO//H+U
JEBTTdfPbQ4rvFkeTzy+Umf07K98t16LrAN9Ytg5ZS/LmFlI9WXmFyis
-----END PRIVATE KEY-----
''';

SecurityContext _serverContext() {
  return SecurityContext()
    ..useCertificateChainBytes(utf8.encode(_testCertificate))
    ..usePrivateKeyBytes(utf8.encode(_testPrivateKey));
}

/// Client trust store that knows the test certificate, so the handshakes the
/// proxy code performs itself verify a real chain instead of being bypassed.
SecurityContext _clientContext() {
  return SecurityContext(withTrustedRoots: false)
    ..setTrustedCertificatesBytes(utf8.encode(_testCertificate));
}

/// TLS "origin" answering every request with `pong`.
Future<SecureServerSocket> _startTlsOrigin(List<String> requests) async {
  final SecureServerSocket server = await SecureServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
    _serverContext(),
  );
  server.listen((SecureSocket client) {
    client.listen((Uint8List data) {
      final String text = utf8.decode(data, allowMalformed: true);
      if (!text.contains('\r\n\r\n')) return;
      requests.add(text);
      client.add(
        utf8.encode(
          'HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n'
          'Content-Length: 4\r\nConnection: close\r\n\r\npong',
        ),
      );
      client.close();
    }, onError: (_) {});
  });
  return server;
}

/// Once a tunnel is established, forwards bytes both ways. The client socket's
/// single subscription is re-targeted (a Socket can only be listened to once).
void _tunnel(
  Socket client,
  StreamSubscription<Uint8List> clientSubscription,
  Socket upstream,
) {
  clientSubscription
    ..onData(upstream.add)
    ..onDone(upstream.destroy)
    ..onError((Object _) => upstream.destroy());
  upstream.listen(
    client.add,
    onDone: client.destroy,
    onError: (Object _) => client.destroy(),
  );
}

/// A SOCKS5 proxy (no auth) that really connects to the requested target.
Future<ServerSocket> _startSocks5Proxy(List<String> targets) async {
  final ServerSocket server = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  server.listen((Socket client) {
    final List<int> buffer = <int>[];
    int stage = 0;
    late StreamSubscription<Uint8List> subscription;
    subscription = client.listen((Uint8List chunk) async {
      buffer.addAll(chunk);
      if (stage == 0 && buffer.length >= 2 && buffer.length >= 2 + buffer[1]) {
        buffer.removeRange(0, 2 + buffer[1]);
        client.add(<int>[0x05, 0x00]);
        stage = 1;
      }
      if (stage == 1 && buffer.length >= 5) {
        final int type = buffer[3];
        String host;
        int consumed;
        if (type == 0x01) {
          host = buffer.sublist(4, 8).join('.');
          consumed = 8;
        } else if (type == 0x03) {
          final int length = buffer[4];
          if (buffer.length < 5 + length + 2) return;
          host = String.fromCharCodes(buffer.sublist(5, 5 + length));
          consumed = 5 + length;
        } else {
          return;
        }
        if (buffer.length < consumed + 2) return;
        final int port = (buffer[consumed] << 8) | buffer[consumed + 1];
        buffer.removeRange(0, consumed + 2);
        stage = 2;
        targets.add('$host:$port');
        subscription.pause();
        final Socket upstream = await Socket.connect(host, port);
        _tunnel(client, subscription, upstream);
        if (buffer.isNotEmpty) upstream.add(Uint8List.fromList(buffer));
        client.add(<int>[0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0]);
        subscription.resume();
      }
    });
  });
  return server;
}

/// An HTTPS CONNECT proxy: TLS towards the client, then a plain tunnel.
Future<SecureServerSocket> _startHttpsConnectProxy(List<String> targets) async {
  final SecureServerSocket server = await SecureServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
    _serverContext(),
  );
  server.listen((SecureSocket client) {
    final List<int> buffer = <int>[];
    bool tunnelled = false;
    late StreamSubscription<Uint8List> subscription;
    subscription = client.listen((Uint8List chunk) async {
      if (tunnelled) return;
      buffer.addAll(chunk);
      final String text = utf8.decode(buffer, allowMalformed: true);
      final int end = text.indexOf('\r\n\r\n');
      if (end < 0) return;
      tunnelled = true;
      final RegExpMatch? line = RegExp(
        r'^CONNECT\s+([^\s:]+):(\d+)',
      ).firstMatch(text);
      if (line == null) {
        client.add(utf8.encode('HTTP/1.1 400 Bad Request\r\n\r\n'));
        client.close();
        return;
      }
      targets.add('${line.group(1)}:${line.group(2)}');
      subscription.pause();
      final Socket upstream = await Socket.connect(
        line.group(1)!,
        int.parse(line.group(2)!),
      );
      _tunnel(client, subscription, upstream);
      client.add(utf8.encode('HTTP/1.1 200 Connection Established\r\n\r\n'));
      subscription.resume();
    });
  });
  return server;
}

void main() {
  test(
    'SOCKS5: HttpClient reaches an https origin through the tunnel',
    () async {
      final List<String> requests = <String>[];
      final List<String> targets = <String>[];
      final SecureServerSocket origin = await _startTlsOrigin(requests);
      final ServerSocket proxy = await _startSocks5Proxy(targets);
      addTearDown(origin.close);
      addTearDown(proxy.close);

      final HttpClient client = HttpClient();
      applyProxyToHttpClient(
        client,
        ProxyEndpoint.parse('socks5://127.0.0.1:${proxy.port}')!,
        tlsContext: _clientContext(),
      );
      addTearDown(client.close);

      final HttpClientRequest request = await client.getUrl(
        Uri.parse('https://localhost:${origin.port}/ping'),
      );
      final HttpClientResponse response = await request.close();
      expect(response.statusCode, 200);
      expect(await response.transform(utf8.decoder).join(), 'pong');
      // The proxy was asked for the target by name — DNS stays on the proxy.
      expect(targets, <String>['localhost:${origin.port}']);
      expect(requests.single, startsWith('GET /ping HTTP/1.1'));
    },
  );

  test(
    'SOCKS5: plain http targets fail closed instead of going direct',
    () async {
      final HttpClient client = HttpClient();
      applyProxyToHttpClient(
        client,
        ProxyEndpoint.parse('socks5://127.0.0.1:1')!,
      );
      addTearDown(client.close);
      await expectLater(
        client.getUrl(Uri.parse('http://example.com/')),
        throwsA(isA<SocketException>()),
      );
    },
  );

  test(
    'HTTPS proxy: CONNECT over TLS to the proxy, TLS to the origin inside',
    () async {
      final List<String> requests = <String>[];
      final List<String> targets = <String>[];
      final SecureServerSocket origin = await _startTlsOrigin(requests);
      final SecureServerSocket proxy = await _startHttpsConnectProxy(targets);
      addTearDown(origin.close);
      addTearDown(proxy.close);

      final HttpClient client = HttpClient(context: _clientContext())
        ..badCertificateCallback = (X509Certificate _, String _, int _) =>
            false;
      applyProxyToHttpClient(
        client,
        ProxyEndpoint.parse('https://localhost:${proxy.port}')!,
        tlsContext: _clientContext(),
      );
      addTearDown(client.close);

      final HttpClientRequest request = await client.getUrl(
        Uri.parse('https://localhost:${origin.port}/ping'),
      );
      final HttpClientResponse response = await request.close();
      expect(response.statusCode, 200);
      expect(await response.transform(utf8.decoder).join(), 'pong');
      expect(targets, <String>['localhost:${origin.port}']);
    },
  );
}
