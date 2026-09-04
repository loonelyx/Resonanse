import 'dart:io';

import 'package:flutter/material.dart';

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
    super.key,
  });

  /// Square artwork, both dimensions in logical pixels.
  ArtworkImage.square({
    required String path,
    required double dimension,
    Widget? fallback,
    Key? key,
  }) : this(
         path: path,
         size: Size(dimension, dimension),
         fallback: fallback,
         key: key,
       );

  final String path;

  /// Logical size of the box this artwork fills. Used only to pick the decode
  /// resolution; layout stays the caller's responsibility.
  final Size size;
  final Widget? fallback;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    // A failed load is cached by the image cache keyed by path: creating the
    // Image at all would pin the placeholder forever, even after the cover
    // file has been re-downloaded to the same path. Render the fallback
    // instead; the widget rebuilds (and finds the file) once the library
    // notifies about the recovered artwork path.
    if (!File(path).existsSync()) {
      return fallback ?? const SizedBox.shrink();
    }
    final double ratio = MediaQuery.devicePixelRatioOf(context);
    // A degenerate constraint (an unbounded or zero-sized box) must not produce
    // cacheWidth: 0, which throws. Fall back to full-resolution decoding.
    final int? cacheWidth = size.width.isFinite && size.width > 0
        ? (size.width * ratio).round()
        : null;
    final int? cacheHeight = size.height.isFinite && size.height > 0
        ? (size.height * ratio).round()
        : null;

    return Image.file(
      File(path),
      gaplessPlayback: true,
      fit: fit,
      cacheWidth: cacheWidth,
      cacheHeight: cacheHeight,
      // The decode happens off the raster thread, so a fade would show a blank
      // box first. Artwork is small enough at these sizes to appear at once.
      errorBuilder: (BuildContext context, Object error, StackTrace? stack) =>
          fallback ?? const SizedBox.shrink(),
    );
  }
}
