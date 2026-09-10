// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:resonanse/core/network/proxied_stream_audio_source.dart';
import 'package:resonanse/core/network/proxy_settings_service.dart';

Future<List<int>> _collect(Stream<List<int>> stream) async {
  final List<int> bytes = <int>[];
  await for (final List<int> chunk in stream) {
    bytes.addAll(chunk);
  }
  return bytes;
}

void main() {
  final List<int> media = List<int>.generate(5000, (int index) => index % 251);
  final Uri stream = Uri.parse(
    'https://cf-media.sndcdn.com/abc123.128.mp3?Policy=x&Signature=y',
  );

  test(
    'a byte range goes out as a Range header and comes back with its offsets',
    () async {
      http.Request? seen;
      final MockClient client = MockClient((http.Request request) async {
        seen = request;
        final RegExp range = RegExp(r'bytes=(\d+)-(\d*)');
        final RegExpMatch match = range.firstMatch(request.headers['range']!)!;
        final int start = int.parse(match.group(1)!);
        final int end = match.group(2)!.isEmpty
            ? media.length - 1
            : int.parse(match.group(2)!);
        return http.Response.bytes(
          media.sublist(start, end + 1),
          206,
          headers: <String, String>{
            'content-type': 'audio/mpeg',
            'content-range': 'bytes $start-$end/${media.length}',
            'accept-ranges': 'bytes',
          },
        );
      });
      final ProxiedStreamAudioSource source = ProxiedStreamAudioSource(
        stream,
        clientFactory: () => client,
      );

      final StreamAudioResponse response = await source.request(100, 200);
      expect(seen!.headers['range'], 'bytes=100-199');
      expect(response.offset, 100);
      expect(response.sourceLength, 5000);
      expect(response.contentLength, 100);
      expect(response.contentType, 'audio/mpeg');
      expect(response.rangeRequestsSupported, isTrue);
      expect(await _collect(response.stream), media.sublist(100, 200));

      // An open-ended range (start only) is what the player sends after a seek.
      final StreamAudioResponse tail = await source.request(4900);
      expect(seen!.headers['range'], 'bytes=4900-');
      expect(tail.offset, 4900);
      expect(tail.contentLength, 100);
      expect(await _collect(tail.stream), media.sublist(4900));
    },
  );

  test(
    'an origin that ignores Range still yields exactly the requested bytes',
    () async {
      final MockClient client = MockClient((http.Request request) async {
        return http.Response.bytes(
          media,
          200,
          headers: <String, String>{'content-type': 'audio/mpeg'},
        );
      });
      final ProxiedStreamAudioSource source = ProxiedStreamAudioSource(
        stream,
        clientFactory: () => client,
      );

      final StreamAudioResponse response = await source.request(50, 80);
      expect(response.offset, 50);
      expect(response.sourceLength, 5000);
      expect(response.contentLength, 30);
      expect(response.rangeRequestsSupported, isFalse);
      expect(await _collect(response.stream), media.sublist(50, 80));
    },
  );

  test('an upstream error is surfaced, not played as silence', () async {
    final MockClient client = MockClient(
      (http.Request request) async => http.Response('forbidden', 403),
    );
    final ProxiedStreamAudioSource source = ProxiedStreamAudioSource(
      stream,
      clientFactory: () => client,
    );
    await expectLater(source.request(), throwsA(isA<HttpException>()));
  });

  test(
    'only direct SoundCloud progressive streams are routed through the proxy',
    () {
      expect(
        shouldProxyStreamUrl(
          Uri.parse('https://cf-media.sndcdn.com/abc.128.mp3?Policy=x'),
        ),
        isTrue,
      );
      expect(
        shouldProxyStreamUrl(
          Uri.parse('https://api-v2.soundcloud.com/media/123/stream'),
        ),
        isTrue,
      );
      // HLS playlists reference further segment URLs the tunnel cannot rewrite;
      // they keep the player's own transport.
      expect(
        shouldProxyStreamUrl(
          Uri.parse(
            'https://cf-hls-media.sndcdn.com/playlist/abc.128.mp3/playlist.m3u8?x=1',
          ),
        ),
        isFalse,
      );
      // Resonanse's own server (managed copies, signed relay) is never proxied.
      expect(
        shouldProxyStreamUrl(
          Uri.parse('https://api.resonanse.example/catalog/audio/1/sig/key'),
        ),
        isFalse,
      );
      expect(
        shouldProxyStreamUrl(
          Uri.parse('http://192.168.0.13:4444/media/t/x.mp3'),
        ),
        isFalse,
      );
      expect(
        shouldProxyStreamUrl(Uri.parse('file:///data/user/0/x/cache/a.mp3')),
        isFalse,
      );
    },
  );
}
