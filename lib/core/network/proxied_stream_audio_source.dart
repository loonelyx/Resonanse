// StreamAudioSource has carried just_audio's @experimental marker since 2020;
// LockCachingAudioSource in the same package is built on it and the API has
// not changed across the 0.9/0.10 line. The version is pinned in pubspec.
// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';

/// Streams a direct SoundCloud progressive file to the player through the
/// user-configured proxy.
///
/// `AudioSource.uri` hands the URL to the platform player (ExoPlayer), whose
/// HTTP stack knows nothing about the proxy configured in this app, so
/// playback used to bypass it while search, resolve and covers went through.
/// just_audio's [StreamAudioSource] serves bytes to the player from Dart over
/// a loopback server; this implementation answers each byte-range request by
/// fetching the same range upstream with the (proxied) tracks client.
class ProxiedStreamAudioSource extends StreamAudioSource {
  ProxiedStreamAudioSource(
    this.uri, {
    required this.clientFactory,
    this.requestTimeout = const Duration(seconds: 20),
    super.tag,
  });

  final Uri uri;

  /// Produces the (proxied) client; called per request so a settings change
  /// applies to the next range without restarting playback.
  final http.Client Function() clientFactory;
  final Duration requestTimeout;

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final http.Request request = http.Request('GET', uri);
    request.headers['accept'] = '*/*';
    if (start != null || end != null) {
      final int from = start ?? 0;
      request.headers['range'] = end == null
          ? 'bytes=$from-'
          : 'bytes=$from-${end - 1}';
    }
    final http.StreamedResponse response = await clientFactory()
        .send(request)
        .timeout(requestTimeout);
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      // Drain so the connection can be reused, then fail the range: the
      // player reports it like any other broken stream.
      unawaited(response.stream.drain<void>().catchError((_) {}));
      throw HttpException(
        'Stream request failed (${response.statusCode})',
        uri: uri,
      );
    }

    final String contentType =
        response.headers['content-type']?.split(';').first.trim() ??
        'audio/mpeg';
    final int? contentLength = response.contentLength;
    final _ContentRange? contentRange = _ContentRange.parse(
      response.headers['content-range'],
    );

    if (response.statusCode == HttpStatus.partialContent &&
        contentRange != null) {
      return StreamAudioResponse(
        rangeRequestsSupported: true,
        sourceLength: contentRange.total,
        contentLength: contentLength ?? contentRange.length,
        offset: contentRange.start,
        stream: response.stream,
        contentType: contentType,
      );
    }

    // The origin answered with the whole file. Cut out the requested window
    // ourselves so the player still receives exactly the bytes it asked for.
    final int skip = start ?? 0;
    final int? take = end == null ? null : end - skip;
    final int? sourceLength = contentLength;
    int? windowLength;
    if (sourceLength != null) {
      final int available = (sourceLength - skip).clamp(0, sourceLength);
      windowLength = take == null
          ? available
          : (take < available ? take : available);
    } else if (take != null) {
      windowLength = take;
    }
    return StreamAudioResponse(
      rangeRequestsSupported: false,
      sourceLength: sourceLength,
      contentLength: windowLength,
      offset: skip,
      stream: _window(response.stream, skip: skip, take: take),
      contentType: contentType,
    );
  }

  static Stream<List<int>> _window(
    Stream<List<int>> source, {
    required int skip,
    int? take,
  }) async* {
    int toSkip = skip;
    int remaining = take ?? -1;
    await for (final List<int> chunk in source) {
      List<int> data = chunk;
      if (toSkip > 0) {
        if (data.length <= toSkip) {
          toSkip -= data.length;
          continue;
        }
        data = data.sublist(toSkip);
        toSkip = 0;
      }
      if (remaining >= 0) {
        if (data.length >= remaining) {
          if (remaining > 0) yield data.sublist(0, remaining);
          return;
        }
        remaining -= data.length;
      }
      yield data;
    }
  }
}

class _ContentRange {
  const _ContentRange({required this.start, required this.end, this.total});

  final int start;
  final int end;
  final int? total;

  int get length => end - start + 1;

  /// Parses `bytes <start>-<end>/<total|*>`.
  static _ContentRange? parse(String? header) {
    if (header == null) return null;
    final RegExpMatch? match = RegExp(
      r'bytes\s+(\d+)-(\d+)/(\d+|\*)',
    ).firstMatch(header.trim());
    if (match == null) return null;
    final String total = match.group(3)!;
    return _ContentRange(
      start: int.parse(match.group(1)!),
      end: int.parse(match.group(2)!),
      total: total == '*' ? null : int.parse(total),
    );
  }
}
