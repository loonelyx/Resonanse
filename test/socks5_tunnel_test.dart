import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/network/socks5_tunnel.dart';

/// Minimal SOCKS5 server for the tests: performs the greeting, optional
/// username/password sub-negotiation and the CONNECT request, records what it
/// was asked for, then echoes everything the client sends.
class _FakeSocks5Server {
  _FakeSocks5Server({this.username, this.password, this.replyCode = 0});

  final String? username;
  final String? password;
  final int replyCode;
  late ServerSocket _server;
  String? requestedHost;
  int? requestedPort;
  bool authenticated = false;

  int get port => _server.port;

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> close() => _server.close();

  Future<void> _handle(Socket client) async {
    final _ByteReader reader = _ByteReader(client);
    try {
      final List<int> greeting = await reader.take(2);
      expect(greeting[0], 0x05);
      final List<int> methods = await reader.take(greeting[1]);
      if (username != null) {
        expect(methods, contains(0x02));
        client.add(<int>[0x05, 0x02]);
        final List<int> header = await reader.take(2); // version, ulen
        final String user = String.fromCharCodes(await reader.take(header[1]));
        final int plen = (await reader.take(1))[0];
        final String pass = String.fromCharCodes(await reader.take(plen));
        authenticated = user == username && pass == password;
        client.add(<int>[0x01, authenticated ? 0x00 : 0x01]);
        if (!authenticated) {
          await client.close();
          return;
        }
      } else {
        expect(methods, contains(0x00));
        client.add(<int>[0x05, 0x00]);
      }
      final List<int> request = await reader.take(4);
      expect(request[0], 0x05);
      expect(request[1], 0x01); // CONNECT
      switch (request[3]) {
        case 0x01:
          requestedHost = (await reader.take(4)).join('.');
        case 0x03:
          final int length = (await reader.take(1))[0];
          requestedHost = String.fromCharCodes(await reader.take(length));
        case 0x04:
          await reader.take(16);
          requestedHost = 'ipv6';
      }
      final List<int> portBytes = await reader.take(2);
      requestedPort = (portBytes[0] << 8) | portBytes[1];
      // Reply with a bound IPv4 address of 0.0.0.0:0.
      client.add(<int>[0x05, replyCode, 0x00, 0x01, 0, 0, 0, 0, 0, 0]);
      if (replyCode != 0) {
        await client.close();
        return;
      }
      // Tunnel established: echo.
      await for (final Uint8List chunk in reader.rest()) {
        client.add(chunk);
      }
    } catch (_) {
      client.destroy();
    }
  }
}

class _ByteReader {
  _ByteReader(Socket socket) {
    _subscription = socket.listen(
      (Uint8List chunk) {
        if (_passThrough != null) {
          _passThrough!.add(chunk);
          return;
        }
        _buffer.addAll(chunk);
        _flush();
      },
      onDone: () => _passThrough?.close(),
      onError: (Object error) => _passThrough?.addError(error),
    );
  }

  late final StreamSubscription<Uint8List> _subscription;
  final List<int> _buffer = <int>[];
  Completer<List<int>>? _waiter;
  int _wanted = 0;
  StreamController<Uint8List>? _passThrough;

  Future<List<int>> take(int count) {
    _wanted = count;
    final Completer<List<int>> waiter = Completer<List<int>>();
    _waiter = waiter;
    _flush();
    return waiter.future;
  }

  void _flush() {
    final Completer<List<int>>? waiter = _waiter;
    if (waiter == null || _buffer.length < _wanted) return;
    final List<int> bytes = _buffer.sublist(0, _wanted);
    _buffer.removeRange(0, _wanted);
    _waiter = null;
    waiter.complete(bytes);
  }

  Stream<Uint8List> rest() {
    _passThrough = StreamController<Uint8List>();
    if (_buffer.isNotEmpty) {
      _passThrough!.add(Uint8List.fromList(_buffer));
      _buffer.clear();
    }
    _subscription.resume();
    return _passThrough!.stream;
  }
}

Future<List<int>> _roundTrip(Socks5Tunnel tunnel, List<int> payload) async {
  final Completer<List<int>> echoed = Completer<List<int>>();
  final List<int> received = <int>[];
  tunnel.incoming.listen((Uint8List chunk) {
    received.addAll(chunk);
    if (received.length >= payload.length && !echoed.isCompleted) {
      echoed.complete(received);
    }
  });
  tunnel.socket.add(payload);
  return echoed.future.timeout(const Duration(seconds: 5));
}

void main() {
  test(
    'opens a CONNECT tunnel by domain name without authentication',
    () async {
      final _FakeSocks5Server server = _FakeSocks5Server();
      await server.start();
      addTearDown(server.close);

      final Socks5Tunnel tunnel = await Socks5Tunnel.connect(
        proxyHost: '127.0.0.1',
        proxyPort: server.port,
        targetHost: 'api-v2.soundcloud.com',
        targetPort: 443,
      );
      addTearDown(tunnel.destroy);

      // The proxy is asked for the *name*, so DNS happens on the proxy side —
      // the whole point of using it on a network where the CDN is blocked.
      expect(server.requestedHost, 'api-v2.soundcloud.com');
      expect(server.requestedPort, 443);
      expect(await _roundTrip(tunnel, <int>[1, 2, 3, 4]), <int>[1, 2, 3, 4]);
    },
  );

  test('negotiates username/password when the proxy requires it', () async {
    final _FakeSocks5Server server = _FakeSocks5Server(
      username: 'me',
      password: 's@cret',
    );
    await server.start();
    addTearDown(server.close);

    final Socks5Tunnel tunnel = await Socks5Tunnel.connect(
      proxyHost: '127.0.0.1',
      proxyPort: server.port,
      targetHost: '93.184.216.34',
      targetPort: 443,
      username: 'me',
      password: 's@cret',
    );
    addTearDown(tunnel.destroy);

    expect(server.authenticated, isTrue);
    expect(server.requestedHost, '93.184.216.34');
    expect(await _roundTrip(tunnel, <int>[9, 8, 7]), <int>[9, 8, 7]);
  });

  test('a refused CONNECT surfaces as a SocketException', () async {
    final _FakeSocks5Server server = _FakeSocks5Server(replyCode: 0x05);
    await server.start();
    addTearDown(server.close);

    await expectLater(
      Socks5Tunnel.connect(
        proxyHost: '127.0.0.1',
        proxyPort: server.port,
        targetHost: 'cf-media.sndcdn.com',
        targetPort: 443,
      ),
      throwsA(
        isA<SocketException>().having(
          (SocketException error) => error.message,
          'message',
          contains('connection refused'),
        ),
      ),
    );
  });

  test(
    'wrong credentials fail closed instead of falling back to direct',
    () async {
      final _FakeSocks5Server server = _FakeSocks5Server(
        username: 'me',
        password: 'right',
      );
      await server.start();
      addTearDown(server.close);

      await expectLater(
        Socks5Tunnel.connect(
          proxyHost: '127.0.0.1',
          proxyPort: server.port,
          targetHost: 'cf-media.sndcdn.com',
          targetPort: 443,
          username: 'me',
          password: 'wrong',
        ),
        throwsA(isA<SocketException>()),
      );
    },
  );
}
