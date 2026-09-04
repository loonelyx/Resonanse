import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/artwork_cache_manager.dart';

void main() {
  test('catalog cache touches each file at most once per interval', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'resonanse-cache-touch-test_',
    );
    final Directory documents = Directory('${root.path}/documents')
      ..createSync();
    final Directory support = Directory('${root.path}/support')..createSync();
    var now = DateTime.utc(2026, 9, 4, 12);
    final ArtworkCacheManager manager = ArtworkCacheManager(
      documentsDirectoryProvider: () async => documents,
      supportDirectoryProvider: () async => support,
      clock: () => now,
    );

    try {
      final String path = (await manager.storeCatalogArtwork(
        'soundcloud/touch',
        <int>[1, 2, 3],
      ))!;
      final File file = File(path);
      file.setLastModifiedSync(now.subtract(const Duration(minutes: 5)));

      expect(await manager.findCatalogArtwork('soundcloud/touch'), path);
      expect(manager.catalogTouchCountForTesting, 1);
      expect(file.lastModifiedSync().toUtc(), now);

      now = now.add(const Duration(seconds: 1));
      expect(await manager.findCatalogArtwork('soundcloud/touch'), path);
      expect(manager.catalogTouchCountForTesting, 1);

      now = now.add(const Duration(seconds: 30));
      expect(await manager.findCatalogArtwork('soundcloud/touch'), path);
      expect(manager.catalogTouchCountForTesting, 2);
      expect(file.lastModifiedSync().toUtc(), now);
    } finally {
      try {
        await root.delete(recursive: true);
      } on FileSystemException {
        // Windows may keep decoded/cache handles briefly.
      }
    }
  });
}
