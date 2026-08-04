import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/audio_file_picker.dart';

void main() {
  group('AudioPickerCacheManager', () {
    late Directory root;
    late Directory pickerDirectory;
    final DateTime now = DateTime.utc(2026, 8, 3, 12);

    AudioPickerCacheManager manager({
      int maxBytes = 100,
      Duration maxAge = const Duration(hours: 24),
    }) => AudioPickerCacheManager(
      temporaryDirectoryProvider: () async => root,
      maxBytes: maxBytes,
      maxAge: maxAge,
      clock: () => now,
    );

    setUp(() async {
      root = await Directory.systemTemp.createTemp(
        'resonanse_picker_cache_test_',
      );
      pickerDirectory = Directory(
        '${root.path}${Platform.pathSeparator}audio_picker',
      )..createSync();
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    test('startup cleanup removes only the owned picker directory', () async {
      final File orphan = File('${pickerDirectory.path}/upload_orphan.mp3')
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final File outside = File('${root.path}/user_cache.txt')
        ..writeAsBytesSync(<int>[4, 5, 6]);

      final AudioPickerCacheReport report = await manager().reconcile(
        removeAll: true,
      );

      expect(await orphan.exists(), isFalse);
      expect(await outside.exists(), isTrue);
      expect(report.removedEntries, 1);
      expect(report.removedBytes, 3);
      expect(report.remainingBytes, 0);
    });

    test(
      'reconcile removes empty and expired files but keeps fresh data',
      () async {
        final File empty = File('${pickerDirectory.path}/empty.tmp')
          ..writeAsBytesSync(<int>[]);
        final File expired = File('${pickerDirectory.path}/expired.mp3')
          ..writeAsBytesSync(<int>[1, 2]);
        final File fresh = File('${pickerDirectory.path}/fresh.mp3')
          ..writeAsBytesSync(<int>[3, 4, 5]);
        empty.setLastModifiedSync(now);
        expired.setLastModifiedSync(now.subtract(const Duration(days: 2)));
        fresh.setLastModifiedSync(now);

        final AudioPickerCacheReport report = await manager().reconcile();

        expect(await empty.exists(), isFalse);
        expect(await expired.exists(), isFalse);
        expect(await fresh.exists(), isTrue);
        expect(report.removedEntries, 2);
        expect(report.remainingBytes, 3);
      },
    );

    test('quota evicts the oldest fresh orphan first', () async {
      final File oldest = File('${pickerDirectory.path}/oldest.mp3')
        ..writeAsBytesSync(<int>[1, 2, 3, 4, 5, 6]);
      final File newest = File('${pickerDirectory.path}/newest.mp3')
        ..writeAsBytesSync(<int>[7, 8, 9, 10, 11, 12]);
      oldest.setLastModifiedSync(now.subtract(const Duration(hours: 2)));
      newest.setLastModifiedSync(now.subtract(const Duration(hours: 1)));

      final AudioPickerCacheReport report = await manager(
        maxBytes: 8,
      ).reconcile();

      expect(await oldest.exists(), isFalse);
      expect(await newest.exists(), isTrue);
      expect(report.remainingBytes, 6);
    });
  });
}
