import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/audio_metadata_service.dart';

void main() {
  group('AudioMetadata', () {
    test('parses and normalizes Android metadata', () {
      final AudioMetadata metadata = AudioMetadata.fromPlatformValue(
        <Object?, Object?>{
          'title': '  Track title  ',
          'artist': 'Artist\u0000',
          'album': '  Album ',
          'durationMs': '123456',
          'picture': Uint8List.fromList(<int>[1, 2, 3]),
        },
      );

      expect(metadata.title, 'Track title');
      expect(metadata.artist, 'Artist');
      expect(metadata.album, 'Album');
      expect(metadata.durationMs, 123456);
      expect(metadata.picture, <int>[1, 2, 3]);
    });

    test('turns empty platform values into absent metadata', () {
      final AudioMetadata metadata = AudioMetadata.fromPlatformValue(
        <Object?, Object?>{
          'title': '   ',
          'artist': null,
          'durationMs': -1,
          'picture': <int>[],
        },
      );

      expect(metadata.title, isNull);
      expect(metadata.artist, isNull);
      expect(metadata.durationMs, isNull);
      expect(metadata.picture, isNull);
    });

    test('rejects a malformed platform response', () {
      expect(
        () => AudioMetadata.fromPlatformValue('invalid'),
        throwsFormatException,
      );
    });
  });
}
