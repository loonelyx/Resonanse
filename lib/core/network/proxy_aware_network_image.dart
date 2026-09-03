import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;

import '../utils/catalog_service.dart' show artworkHttpClientFactory;

/// A [NetworkImage]-compatible image provider whose HTTP fetch goes through
/// the artwork client factory — and therefore through the user-configured
/// proxy when one is active.
///
/// `Image.network` uses the default HTTP transport, which cannot be proxied
/// without a process-wide `HttpOverrides`. This provider keeps the standard
/// Flutter image-cache semantics (dedupe by URL, in-memory LRU) and only
/// replaces the transport.
class ProxyAwareNetworkImage extends ImageProvider<NetworkImage> {
  ProxyAwareNetworkImage(this.url, {this.scale = 1.0});

  final String url;
  final double scale;

  @override
  Future<NetworkImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<NetworkImage>(NetworkImage(url, scale: scale));
  }

  @override
  ImageStreamCompleter loadImage(
    NetworkImage key,
    ImageDecoderCallback decode,
  ) {
    final Uri uri = Uri.parse(key.url);
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, uri, decode),
      scale: key.scale,
    );
  }

  Future<ui.Codec> _loadAsync(
    NetworkImage key,
    Uri uri,
    ImageDecoderCallback decode,
  ) async {
    final http.Client client = artworkHttpClientFactory();
    try {
      final http.Response response = await client
          .get(
            uri,
            headers: const <String, String>{
              'accept': 'image/jpeg,image/png,image/webp',
            },
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
        throw NetworkImageLoadException(
          statusCode: response.statusCode,
          uri: uri,
        );
      }
      return decode(await ui.ImmutableBuffer.fromUint8List(response.bodyBytes));
    } finally {
      client.close();
    }
  }
}
