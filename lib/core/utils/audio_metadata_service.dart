import 'dart:io';

import 'package:flutter/services.dart';

class AudioMetadata {
  const AudioMetadata({
    this.title,
    this.artist,
    this.album,
    this.durationMs,
    this.picture,
  });

  final String? title;
  final String? artist;
  final String? album;
  final int? durationMs;
  final Uint8List? picture;

  factory AudioMetadata.fromPlatformValue(Object? value) {
    if (value is! Map<Object?, Object?>) {
      throw const FormatException('Android не вернул метаданные аудиофайла');
    }

    Uint8List? picture;
    final Object? rawPicture = value['picture'];
    if (rawPicture is Uint8List && rawPicture.isNotEmpty) {
      picture = rawPicture;
    } else if (rawPicture is List) {
      final List<int> bytes = rawPicture.whereType<int>().toList(
        growable: false,
      );
      if (bytes.isNotEmpty) picture = Uint8List.fromList(bytes);
    }

    final int? durationMs = switch (value['durationMs']) {
      final int duration when duration >= 0 => duration,
      final num duration when duration >= 0 => duration.round(),
      final String duration => int.tryParse(duration),
      _ => null,
    };

    return AudioMetadata(
      title: _cleanText(value['title']),
      artist: _cleanText(value['artist']),
      album: _cleanText(value['album']),
      durationMs: durationMs,
      picture: picture,
    );
  }

  static String? _cleanText(Object? value) {
    final String cleaned =
        value?.toString().replaceAll('\u0000', '').trim() ?? '';
    return cleaned.isEmpty ? null : cleaned;
  }
}

class AudioMetadataService {
  AudioMetadataService._();

  static const MethodChannel _channel = MethodChannel(
    'com.resonanse.app/audio_metadata',
  );

  static Future<AudioMetadata> readFile(String path) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError(
        'Чтение метаданных пока реализовано только для Android',
      );
    }
    final String cleanedPath = path.trim();
    if (cleanedPath.isEmpty) {
      throw const FormatException('Путь к аудиофайлу не указан');
    }
    final Object? response = await _channel.invokeMethod<Object?>(
      'readFile',
      <String, Object?>{'path': cleanedPath},
    );
    return AudioMetadata.fromPlatformValue(response);
  }
}
