import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/shared/widgets/artwork_image.dart';

/// A 4x4 PNG. Small enough to keep the test fast, large enough that a decode
/// target below its intrinsic size is observable.
final Uint8List _pngBytes = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x04,
  0x08, 0x06, 0x00, 0x00, 0x00, 0xA9, 0xF1, 0x9E,
  0x7E, 0x00, 0x00, 0x00, 0x17, 0x49, 0x44, 0x41,
  0x54, 0x28, 0x91, 0x63, 0xFC, 0xCF, 0x80, 0x1B,
  0xFC, 0xFF, 0xFF, 0x3F, 0x03, 0x0C, 0x30, 0x32,
  0x30, 0x00, 0x00, 0x3E, 0x1D, 0x06, 0xE1, 0x51,
  0x2C, 0xC7, 0x21, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

void main() {
  late Directory temp;
  late String artworkPath;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('resonanse-artwork-');
    artworkPath = '${temp.path}${Platform.pathSeparator}cover.png';
    await File(artworkPath).writeAsBytes(_pngBytes);
  });

  tearDown(() async {
    // Windows keeps the decoded file handle open for a moment after the test
    // tears down its image cache; a failed cleanup of a temp dir must not fail
    // the run.
    try {
      await temp.delete(recursive: true);
    } on FileSystemException {
      // Left for the OS to reclaim.
    }
  });

  testWidgets('decodes artwork at the displayed size, not the file size', (
    WidgetTester tester,
  ) async {
    // The regression this guards: a bare Image.file decodes an embedded cover at
    // its intrinsic resolution (often 3000x3000) even inside a 50x50 thumbnail,
    // which is what blew the raster cache on low-memory devices.
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox.square(
            dimension: 50,
            child: ArtworkImage.square(path: artworkPath, dimension: 50),
          ),
        ),
      ),
    );

    final Image image = tester.widget<Image>(find.byType(Image));
    expect(image.fit, BoxFit.cover);
    final ResizeImage provider = image.image as ResizeImage;
    // 50 logical pixels at devicePixelRatio 2.
    expect(provider.width, 100);
    expect(provider.height, 100);
  });

  testWidgets('falls back to a full-resolution decode for a degenerate size', (
    WidgetTester tester,
  ) async {
    // cacheWidth: 0 throws, so a zero-sized box must not produce one.
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: ArtworkImage(
            path: artworkPath,
            size: Size.zero,
            fallback: const SizedBox.shrink(),
          ),
        ),
      ),
    );

    final Image image = tester.widget<Image>(find.byType(Image));
    expect(image.image, isA<FileImage>());
  });

  testWidgets('a missing artwork file renders the fallback without an Image', (
    WidgetTester tester,
  ) async {
    final String missingPath = '${temp.path}${Platform.pathSeparator}gone.png';

    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox.square(
            dimension: 50,
            child: ArtworkImage.square(
              path: missingPath,
              dimension: 50,
              fallback: const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );

    // The image cache keeps failed loads keyed by path: once a FileImage for a
    // missing file is created, the placeholder survives the file's return.
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('artwork appears once the file exists again', (
    WidgetTester tester,
  ) async {
    final String revivingPath =
        '${temp.path}${Platform.pathSeparator}reviving.png';

    Widget host() => MaterialApp(
      home: Center(
        child: SizedBox.square(
          dimension: 50,
          child: ArtworkImage.square(path: revivingPath, dimension: 50),
        ),
      ),
    );

    await tester.pumpWidget(host());
    expect(find.byType(Image), findsNothing);

    // Sync IO: real async file writes hang inside the fake-async test zone.
    File(revivingPath).writeAsBytesSync(_pngBytes);
    await tester.pumpWidget(host());

    expect(find.byType(Image), findsOneWidget);
  });
}
