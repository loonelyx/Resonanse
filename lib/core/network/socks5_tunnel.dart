import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A SOCKS5 CONNECT tunnel (RFC 1928) with optional username/password
/// authentication (RFC 1929), written against `dart:io` sockets only.
///
/// dart:io's `HttpClient` speaks HTTP CONNECT proxies natively but has no idea
/// about SOCKS. The tunnel is opened here and handed to the client through
/// `HttpClient.connectionFactory`; for `https` targets [secure] upgrades it to
/// TLS towards the real host, exactly the way the client itself upgrades a
/// CONNECT tunnel — so certificate validation is unchanged and the proxy sees
/// only ciphertext.
///
/// The target host is sent to the proxy by *name* (address type 0x03): DNS is
/// resolved on the proxy side, which is the point on a network where the CDN
/// is blocked or poisoned.
class Socks5Tunnel {
  Socks5Tunnel._(this.socket, this._incoming);

  /// The socket to the proxy. Its stream is already subscribed by the
  /// handshake; read the target's bytes from [incoming] or hand the socket to
  /// [secure].
  final Socket socket;
  final StreamController<Uint8List> _incoming;

  /// Bytes arriving from the target through the tunnel.
  Stream<Uint8List> get incoming => _incoming.stream;

  static Future<Socks5Tunnel> connect({
    required String proxyHost,
    required int proxyPort,
    required String targetHost,
    required int targetPort,
    String? username,
    String? password,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final Socket socket = await Socket.connect(
      proxyHost,
      proxyPort,
      timeout: timeout,
    );
    socket.setOption(SocketOption.tcpNoDelay, true);
    final _Socks5Handshake handshake = _Socks5Handshake(socket);
    try {
      await handshake
          .run(
            targetHost: targetHost,
            targetPort: targetPort,
            username: username,
            password: password,
          )
          .timeout(timeout);
    } catch (error) {
      socket.destroy();
      rethrow;
    }
    return Socks5Tunnel._(socket, handshake.releaseIncoming());
  }

  /// Starts TLS towards [host] over the tunnel.
  ///
  /// `SecureSocket.secure` takes over the socket's existing raw subscription —
  /// the same handover `HttpClient` performs after an HTTP CONNECT — so the
  /// handshake having read from the socket is not an obstacle. After this the
  /// plain [socket] and [incoming] must not be used.
  Future<SecureSocket> secure({
    required String host,
    SecurityContext? context,
    bool Function(X509Certificate certificate)? onBadCertificate,
  }) {
    return SecureSocket.secure(
      socket,
      host: host,
      context: context,
      onBadCertificate: onBadCertificate,
    );
  }

  void destroy() {
    socket.destroy();
  }
}

class _Socks5Handshake {
  _Socks5Handshake(this._socket) {
    _socket.listen(_onData, onError: _onError, onDone: _onDone);
  }

  final Socket _socket;
  final List<int> _buffer = <int>[];
  Completer<Uint8List>? _waiter;
  int _wanted = 0;
  StreamController<Uint8List>? _forward;
  bool _done = false;

  void _onData(Uint8List chunk) {
    final StreamController<Uint8List>? forward = _forward;
    if (forward != null) {
      forward.add(chunk);
      return;
    }
    _buffer.addAll(chunk);
    _deliver();
  }

  void _onError(Object error, StackTrace stackTrace) {
    final Completer<Uint8List>? waiter = _waiter;
    _waiter = null;
    waiter?.completeError(error, stackTrace);
    _forward?.addError(error, stackTrace);
  }

  void _onDone() {
    _done = true;
    final Completer<Uint8List>? waiter = _waiter;
    _waiter = null;
    waiter?.completeError(
      const SocketException(
        'SOCKS5 proxy closed the connection during the handshake',
      ),
    );
    _forward?.close();
  }

  Future<Uint8List> _read(int count) {
    assert(_waiter == null, 'one pending read at a time');
    if (_done) {
      return Future<Uint8List>.error(
        const SocketException(
          'SOCKS5 proxy closed the connection during the handshake',
        ),
      );
    }
    _wanted = count;
    final Completer<Uint8List> waiter = Completer<Uint8List>();
    _waiter = waiter;
    // May complete (and clear _waiter) synchronously when the bytes are
    // already buffered.
    _deliver();
    return waiter.future;
  }

  void _deliver() {
    final Completer<Uint8List>? waiter = _waiter;
    if (waiter == null || _buffer.length < _wanted) return;
    final Uint8List bytes = Uint8List.fromList(_buffer.sublist(0, _wanted));
    _buffer.removeRange(0, _wanted);
    _waiter = null;
    waiter.complete(bytes);
  }

  Future<void> run({
    required String targetHost,
    required int targetPort,
    String? username,
    String? password,
  }) async {
    final bool withCredentials = username != null && username.isNotEmpty;
    // Greeting: version 5, then the authentication methods we can do.
    _socket.add(<int>[
      0x05,
      withCredentials ? 0x02 : 0x01,
      0x00, // no authentication
      if (withCredentials) 0x02, // username/password
    ]);
    final Uint8List choice = await _read(2);
    if (choice[0] != 0x05) {
      throw const SocketException(
        'SOCKS5 proxy answered with an unexpected protocol version',
      );
    }
    switch (choice[1]) {
      case 0x00:
        break;
      case 0x02:
        if (!withCredentials) {
          throw const SocketException(
            'SOCKS5 proxy requires a username and password',
          );
        }
        final List<int> user = utf8.encode(username);
        final List<int> pass = utf8.encode(password ?? '');
        if (user.length > 255 || pass.length > 255) {
          throw const SocketException(
            'SOCKS5 username or password is longer than 255 bytes',
          );
        }
        _socket.add(<int>[0x01, user.length, ...user, pass.length, ...pass]);
        final Uint8List verdict = await _read(2);
        if (verdict[1] != 0x00) {
          throw const SocketException(
            'SOCKS5 proxy rejected the username or password',
          );
        }
      default:
        throw const SocketException(
          'SOCKS5 proxy accepts no authentication method this app supports',
        );
    }

    // CONNECT request: VER CMD RSV ATYP DST.ADDR DST.PORT.
    final List<int> request = <int>[0x05, 0x01, 0x00];
    final InternetAddress? address = InternetAddress.tryParse(targetHost);
    if (address == null) {
      final List<int> name = utf8.encode(targetHost);
      if (name.isEmpty || name.length > 255) {
        throw SocketException('SOCKS5: host name too long: $targetHost');
      }
      request
        ..add(0x03)
        ..add(name.length)
        ..addAll(name);
    } else if (address.type == InternetAddressType.IPv4) {
      request
        ..add(0x01)
        ..addAll(address.rawAddress);
    } else {
      request
        ..add(0x04)
        ..addAll(address.rawAddress);
    }
    request
      ..add((targetPort >> 8) & 0xff)
      ..add(targetPort & 0xff);
    _socket.add(request);

    final Uint8List head = await _read(4);
    if (head[0] != 0x05) {
      throw const SocketException(
        'SOCKS5 proxy answered with an unexpected protocol version',
      );
    }
    if (head[1] != 0x00) {
      throw SocketException(
        'SOCKS5 proxy refused the connection: ${_replyText(head[1])}',
      );
    }
    // Bound address in the reply is irrelevant for CONNECT; consume it.
    switch (head[3]) {
      case 0x01:
        await _read(4 + 2);
      case 0x03:
        final int length = (await _read(1))[0];
        await _read(length + 2);
      case 0x04:
        await _read(16 + 2);
      default:
        throw const SocketException(
          'SOCKS5 proxy answered with an unknown address type',
        );
    }
  }

  /// Everything that arrives after the handshake goes to the returned
  /// controller, starting with bytes that may already have been buffered.
  StreamController<Uint8List> releaseIncoming() {
    final StreamController<Uint8List> controller =
        StreamController<Uint8List>();
    _forward = controller;
    if (_buffer.isNotEmpty) {
      controller.add(Uint8List.fromList(_buffer));
      _buffer.clear();
    }
    if (_done) controller.close();
    return controller;
  }

  static String _replyText(int code) {
    return switch (code) {
      0x01 => 'general failure',
      0x02 => 'connection not allowed by ruleset',
      0x03 => 'network unreachable',
      0x04 => 'host unreachable',
      0x05 => 'connection refused',
      0x06 => 'TTL expired',
      0x07 => 'command not supported',
      0x08 => 'address type not supported',
      _ => 'reply code $code',
    };
  }
}
