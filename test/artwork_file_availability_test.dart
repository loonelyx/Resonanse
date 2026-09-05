import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/artwork_file_availability.dart';

void main() {
  test(
    'invalidate causes a same-path missing result to be checked again',
    () async {
      var exists = false;
      var checks = 0;
      final ArtworkFileAvailability availability = ArtworkFileAvailability(
        fileExists: (_) async {
          checks += 1;
          return exists;
        },
      );

      expect(await availability.exists('/cover.jpg'), isFalse);
      expect(checks, 1);

      exists = true;
      availability.invalidate('/cover.jpg');
      expect(await availability.exists('/cover.jpg'), isTrue);
      expect(checks, 2);
    },
  );

  test(
    'concurrent checks for one path share one filesystem operation',
    () async {
      final Completer<bool> release = Completer<bool>();
      var checks = 0;
      final ArtworkFileAvailability availability = ArtworkFileAvailability(
        fileExists: (_) {
          checks += 1;
          return release.future;
        },
      );

      final Future<bool> first = availability.exists('/cover.jpg');
      final Future<bool> second = availability.exists('/cover.jpg');
      expect(checks, 1);

      release.complete(true);
      expect(await Future.wait(<Future<bool>>[first, second]), <bool>[
        true,
        true,
      ]);
    },
  );

  test(
    'invalidating an in-flight path prevents its stale result from caching',
    () async {
      final Completer<bool> firstRead = Completer<bool>();
      final Completer<bool> secondRead = Completer<bool>();
      var reads = 0;
      final ArtworkFileAvailability availability = ArtworkFileAvailability(
        fileExists: (_) {
          reads += 1;
          return reads == 1 ? firstRead.future : secondRead.future;
        },
      );

      final Future<bool> stale = availability.exists('/cover.jpg');
      availability.invalidate('/cover.jpg');
      final Future<bool> fresh = availability.exists('/cover.jpg');

      firstRead.complete(false);
      secondRead.complete(true);
      expect(await stale, isFalse);
      expect(await fresh, isTrue);
      expect(await availability.exists('/cover.jpg'), isTrue);
      expect(reads, 2);
    },
  );

  test('availability cache stays bounded for many unique paths', () async {
    final ArtworkFileAvailability availability = ArtworkFileAvailability(
      fileExists: (_) async => true,
    );
    await Future.wait(<Future<bool>>[
      for (var index = 0; index < 600; index += 1)
        availability.exists('/cover-$index.jpg'),
    ]);

    expect(availability.cachedResultCount, lessThanOrEqualTo(512));
  });

  test('availability state stays bounded after many invalidations', () async {
    final ArtworkFileAvailability availability = ArtworkFileAvailability(
      fileExists: (_) async => false,
    );
    for (var index = 0; index < 600; index += 1) {
      final String path = '/invalidated-$index.jpg';
      await availability.exists(path);
      availability.invalidate(path);
    }

    expect(availability.stateCountForTesting, lessThanOrEqualTo(512));
  });
}
