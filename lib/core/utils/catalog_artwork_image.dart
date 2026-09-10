import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../features/library/models/catalog_track.dart';
import 'catalog_service.dart';

/// Cover of a catalog track, loaded through [CatalogService.cacheArtwork].
///
/// The search thumbnail used to fetch every cover twice: once with a network
/// image provider for the screen and once more to persist it on disk. This
/// provider goes through the single cached path — disk, then the CDN through
/// the artwork client (proxied when configured), then the server relay — and
/// decodes whatever landed on disk. Flutter's ImageCache still dedupes rows by
/// key, and a failed load is evicted so the next rebuild simply retries.
class CatalogArtworkImage extends ImageProvider<CatalogArtworkImage> {
  CatalogArtworkImage(this.track, {this.scale = 1.0});

  final CatalogTrack track;
  final double scale;

  String get _identity => '${track.id}|${track.artworkUrl ?? ''}';

  @override
  Future<CatalogArtworkImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<CatalogArtworkImage>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    CatalogArtworkImage key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _load(decode),
      scale: key.scale,
      debugLabel: 'CatalogArtworkImage(${track.id})',
    );
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final String? path = await CatalogService.cacheArtwork(track);
    if (path == null) {
      throw StateError('Artwork unavailable for ${track.id}');
    }
    final Uint8List bytes = await File(path).readAsBytes();
    if (bytes.isEmpty) {
      throw StateError('Empty artwork file for ${track.id}');
    }
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  bool operator ==(Object other) {
    return other is CatalogArtworkImage &&
        other._identity == _identity &&
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash(_identity, scale);

  @override
  String toString() =>
      '${objectRuntimeType(this, 'CatalogArtworkImage')}(${track.id}, scale: $scale)';
}
