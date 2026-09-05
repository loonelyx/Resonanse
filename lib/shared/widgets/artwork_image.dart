import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/utils/artwork_file_availability.dart';

/// Album artwork loaded from disk at the resolution it is actually displayed at.
///
/// A bare [Image.file] decodes the file at its intrinsic size: an embedded cover
/// can be 3000x3000, which costs ~36 MB in the raster cache even when it is
/// painted into a 50x50 thumbnail. Passing `cacheWidth`/`cacheHeight` makes the
/// decoder produce exactly the pixels needed for the logical size times the
/// device pixel ratio, so a list of thumbnails no longer evicts the cache — or
/// the app — on a low-memory device.
///
/// Visually identical to [Image.file] with `BoxFit.cover`: only the decode
/// resolution changes, and it is still at or above the physical pixel count of
/// the box the image fills.
class ArtworkImage extends StatelessWidget {
  const ArtworkImage({
    required this.path,
    required this.size,
    this.fallback,
    this.fit = BoxFit.cover,
    this.availability,
    super.key,
  });

  /// Square artwork, both dimensions in logical pixels.
  ArtworkImage.square({
    required String path,
    required double dimension,
    Widget? fallback,
    ArtworkFileAvailability? availability,
    Key? key,
  }) : this(
         path: path,
         size: Size(dimension, dimension),
         fallback: fallback,
         availability: availability,
         key: key,
       );

  final String path;

  /// Logical size of the box this artwork fills. Used only to pick the decode
  /// resolution; layout stays the caller's responsibility.
  final Size size;
  final Widget? fallback;
  final BoxFit fit;
  final ArtworkFileAvailability? availability;

  @override
  Widget build(BuildContext context) {
    return _ArtworkImageLoader(widget: this);
  }
}

class _ArtworkImageLoader extends StatefulWidget {
  const _ArtworkImageLoader({required this.widget});

  final ArtworkImage widget;

  @override
  State<_ArtworkImageLoader> createState() => _ArtworkImageLoaderState();
}

class _ArtworkImageLoaderState extends State<_ArtworkImageLoader> {
  ArtworkFileAvailability? _availability;
  String? _listenedPath;
  bool? _exists;
  int _checkGeneration = 0;

  ArtworkImage get _artwork => widget.widget;

  @override
  void initState() {
    super.initState();
    _attachAvailability();
    _checkAvailability();
  }

  @override
  void didUpdateWidget(covariant _ArtworkImageLoader oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ArtworkImage oldArtwork = oldWidget.widget;
    final ArtworkFileAvailability oldAvailability =
        oldArtwork.availability ?? ArtworkFileAvailability.instance;
    final ArtworkFileAvailability newAvailability =
        _artwork.availability ?? ArtworkFileAvailability.instance;
    if (!identical(oldAvailability, newAvailability) ||
        oldArtwork.path != _artwork.path) {
      _detachAvailability();
      _attachAvailability();
      _exists = null;
      _checkAvailability();
    }
  }

  void _attachAvailability() {
    final ArtworkFileAvailability availability =
        _artwork.availability ?? ArtworkFileAvailability.instance;
    _availability = availability;
    _listenedPath = _artwork.path;
    availability.addPathListener(_listenedPath!, _onAvailabilityChanged);
  }

  void _detachAvailability() {
    final ArtworkFileAvailability? availability = _availability;
    final String? listenedPath = _listenedPath;
    if (availability != null && listenedPath != null) {
      availability.removePathListener(listenedPath, _onAvailabilityChanged);
    }
    _availability = null;
    _listenedPath = null;
  }

  void _onAvailabilityChanged() {
    if (mounted) _checkAvailability();
  }

  void _checkAvailability() {
    final ArtworkFileAvailability? availability = _availability;
    if (availability == null) return;
    final String path = _artwork.path;
    final int generation = ++_checkGeneration;
    availability.exists(path).then((bool exists) {
      if (!mounted || generation != _checkGeneration || path != _artwork.path) {
        return;
      }
      setState(() => _exists = exists);
    });
  }

  @override
  void dispose() {
    _detachAvailability();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Do not construct Image.file until the asynchronous availability check
    // succeeds. This avoids pinning a failed FileImage in Flutter's image cache
    // while keeping all filesystem work off the UI build path.
    if (_exists != true) {
      return _artwork.fallback ?? const SizedBox.shrink();
    }
    final double ratio = MediaQuery.devicePixelRatioOf(context);
    // A degenerate constraint (an unbounded or zero-sized box) must not produce
    // cacheWidth: 0, which throws. Fall back to full-resolution decoding.
    final int? cacheWidth =
        _artwork.size.width.isFinite && _artwork.size.width > 0
        ? (_artwork.size.width * ratio).round()
        : null;
    final int? cacheHeight =
        _artwork.size.height.isFinite && _artwork.size.height > 0
        ? (_artwork.size.height * ratio).round()
        : null;

    return Image.file(
      File(_artwork.path),
      gaplessPlayback: true,
      fit: _artwork.fit,
      cacheWidth: cacheWidth,
      cacheHeight: cacheHeight,
      // The decode happens off the raster thread, so a fade would show a blank
      // box first. Artwork is small enough at these sizes to appear at once.
      errorBuilder: (BuildContext context, Object error, StackTrace? stack) =>
          _artwork.fallback ?? const SizedBox.shrink(),
    );
  }
}
