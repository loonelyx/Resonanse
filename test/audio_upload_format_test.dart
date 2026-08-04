import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/audio_upload_format.dart';

void main() {
  group('AudioUploadFormat', () {
    test('detects every signature accepted by the server', () {
      expect(
        AudioUploadFormat.detectHeader(
          Uint8List.fromList(<int>[0x49, 0x44, 0x33, 0x04]),
        ),
        same(AudioUploadFormat.mp3),
      );
      expect(
        AudioUploadFormat.detectHeader(
          Uint8List.fromList(<int>[0xff, 0xfb, 0x90, 0x64]),
        ),
        same(AudioUploadFormat.mp3),
      );
      expect(
        AudioUploadFormat.detectHeader(
          Uint8List.fromList('RIFF0000WAVE'.codeUnits),
        ),
        same(AudioUploadFormat.wav),
      );
      expect(
        AudioUploadFormat.detectHeader(Uint8List.fromList('OggS'.codeUnits)),
        same(AudioUploadFormat.ogg),
      );
      expect(
        AudioUploadFormat.detectHeader(Uint8List.fromList('fLaC'.codeUnits)),
        same(AudioUploadFormat.flac),
      );
      expect(
        AudioUploadFormat.detectHeader(
          Uint8List.fromList(<int>[0, 0, 0, 12, ...'ftypM4A '.codeUnits]),
        ),
        same(AudioUploadFormat.m4a),
      );
    });

    test('does not trust an unsupported byte sequence', () {
      expect(
        AudioUploadFormat.detectHeader(
          Uint8List.fromList('not audio'.codeUnits),
        ),
        isNull,
      );
    });

    test('restores the detected extension when Android omits it', () {
      expect(
        AudioUploadFormat.mp3.normalizeFilename('Мой трек'),
        'Мой трек.mp3',
      );
      expect(
        AudioUploadFormat.mp3.normalizeFilename('wrong-name.bin'),
        'wrong-name.mp3',
      );
    });
  });
}
