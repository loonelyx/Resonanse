import 'dart:io';

import 'package:flutter/foundation.dart';

class AudioUploadFormat {
  const AudioUploadFormat._(this.extension, this.mimeType);

  static const AudioUploadFormat mp3 = AudioUploadFormat._('mp3', 'audio/mpeg');
  static const AudioUploadFormat wav = AudioUploadFormat._('wav', 'audio/wav');
  static const AudioUploadFormat ogg = AudioUploadFormat._('ogg', 'audio/ogg');
  static const AudioUploadFormat m4a = AudioUploadFormat._('m4a', 'audio/mp4');
  static const AudioUploadFormat flac = AudioUploadFormat._(
    'flac',
    'audio/flac',
  );

  final String extension;
  final String mimeType;

  static Future<AudioUploadFormat?> detect(File file) async {
    final RandomAccessFile handle = await file.open();
    try {
      return detectHeader(await handle.read(16));
    } finally {
      await handle.close();
    }
  }

  /// Uses the same signatures as the server. Android document providers are
  /// allowed to return a display name without an extension, so the bytes are
  /// the only reliable source of truth for upload metadata.
  @visibleForTesting
  static AudioUploadFormat? detectHeader(Uint8List header) {
    if (header.length < 4) return null;
    if (_asciiAt(header, 0, 'ID3') ||
        (header[0] == 0xff && (header[1] & 0xe0) == 0xe0)) {
      return mp3;
    }
    if (header.length >= 12 &&
        _asciiAt(header, 0, 'RIFF') &&
        _asciiAt(header, 8, 'WAVE')) {
      return wav;
    }
    if (_asciiAt(header, 0, 'OggS')) return ogg;
    if (_asciiAt(header, 0, 'fLaC')) return flac;
    if (header.length >= 12 && _asciiAt(header, 4, 'ftyp')) return m4a;
    return null;
  }

  String normalizeFilename(String originalName) {
    var baseName = originalName.trim().replaceAll(
      RegExp(r'[^\p{L}\p{N}._ -]', unicode: true),
      '_',
    );
    baseName = baseName.replaceFirst(RegExp(r'\.[^.]+$'), '').trim();
    if (baseName.isEmpty || baseName == '.' || baseName == '..') {
      baseName = 'track';
    }
    if (baseName.length > 100) baseName = baseName.substring(0, 100).trim();
    return '$baseName.$extension';
  }

  static bool _asciiAt(Uint8List bytes, int offset, String signature) {
    if (offset + signature.length > bytes.length) return false;
    for (var index = 0; index < signature.length; index++) {
      if (bytes[offset + index] != signature.codeUnitAt(index)) return false;
    }
    return true;
  }
}
