import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

typedef TemporaryDirectoryProvider = Future<Directory> Function();

class AudioPickerCacheReport {
  const AudioPickerCacheReport({
    required this.removedEntries,
    required this.removedBytes,
    required this.remainingBytes,
    required this.failedEntries,
  });

  final int removedEntries;
  final int removedBytes;
  final int remainingBytes;
  final int failedEntries;
}

class AudioPickerCacheManager {
  AudioPickerCacheManager({
    TemporaryDirectoryProvider? temporaryDirectoryProvider,
    this.maxBytes = 100 * 1024 * 1024,
    this.maxAge = const Duration(hours: 24),
    DateTime Function()? clock,
  }) : _temporaryDirectoryProvider =
           temporaryDirectoryProvider ?? getTemporaryDirectory,
       _clock = clock ?? DateTime.now;

  static final AudioPickerCacheManager instance = AudioPickerCacheManager();

  final TemporaryDirectoryProvider _temporaryDirectoryProvider;
  final DateTime Function() _clock;
  final int maxBytes;
  final Duration maxAge;

  Future<AudioPickerCacheReport> reconcile({bool removeAll = false}) async {
    final Directory temporaryRoot = await _temporaryDirectoryProvider();
    final Directory pickerDirectory = Directory(
      '${temporaryRoot.path}${Platform.pathSeparator}audio_picker',
    );
    if (!await pickerDirectory.exists()) {
      return const AudioPickerCacheReport(
        removedEntries: 0,
        removedBytes: 0,
        remainingBytes: 0,
        failedEntries: 0,
      );
    }

    final DateTime cutoff = _clock().subtract(maxAge);
    final List<_PickerCacheEntry> retained = <_PickerCacheEntry>[];
    var removedEntries = 0;
    var removedBytes = 0;
    var failedEntries = 0;

    await for (final FileSystemEntity entity in pickerDirectory.list(
      followLinks: false,
    )) {
      try {
        if (entity is! File) {
          await entity.delete(recursive: entity is Directory);
          removedEntries += 1;
          continue;
        }
        final FileStat stat = await entity.stat();
        final bool shouldRemove =
            removeAll || stat.size <= 0 || stat.modified.isBefore(cutoff);
        if (shouldRemove) {
          await entity.delete();
          removedEntries += 1;
          removedBytes += stat.size;
        } else {
          retained.add(
            _PickerCacheEntry(
              file: entity,
              size: stat.size,
              modified: stat.modified,
            ),
          );
        }
      } catch (_) {
        failedEntries += 1;
      }
    }

    retained.sort(
      (_PickerCacheEntry left, _PickerCacheEntry right) =>
          left.modified.compareTo(right.modified),
    );
    var remainingBytes = retained.fold<int>(
      0,
      (int total, _PickerCacheEntry entry) => total + entry.size,
    );
    for (final _PickerCacheEntry entry in retained) {
      if (remainingBytes <= maxBytes) break;
      try {
        await entry.file.delete();
        remainingBytes -= entry.size;
        removedEntries += 1;
        removedBytes += entry.size;
      } catch (_) {
        failedEntries += 1;
      }
    }

    return AudioPickerCacheReport(
      removedEntries: removedEntries,
      removedBytes: removedBytes,
      remainingBytes: remainingBytes,
      failedEntries: failedEntries,
    );
  }
}

class _PickerCacheEntry {
  const _PickerCacheEntry({
    required this.file,
    required this.size,
    required this.modified,
  });

  final File file;
  final int size;
  final DateTime modified;
}

class PickedAudioFile {
  const PickedAudioFile({
    required this.path,
    required this.name,
    required this.size,
    required this.isTemporary,
  });

  final String path;
  final String name;
  final int size;
  final bool isTemporary;
}

class AudioFilePicker {
  AudioFilePicker._();

  static const MethodChannel _androidChannel = MethodChannel(
    'com.resonanse.app/audio_picker',
  );

  static const XTypeGroup _audioTypes = XTypeGroup(
    label: 'audio',
    extensions: <String>['mp3', 'wav', 'ogg', 'm4a', 'flac'],
  );

  /// Android uses a small native bridge that streams the selected content URI
  /// into the app cache. The standard file_selector Android implementation
  /// materializes the complete file in a byte array before returning it, which
  /// can exhaust the heap on older/low-memory phones.
  static Future<PickedAudioFile?> pick() async {
    if (Platform.isAndroid) {
      await AudioPickerCacheManager.instance.reconcile();
      final Map<dynamic, dynamic>? result = await _androidChannel
          .invokeMethod<Map<dynamic, dynamic>>('pickAudio');
      if (result == null) return null;

      final String path = result['path']?.toString() ?? '';
      final String name = result['name']?.toString() ?? '';
      final int? size = (result['size'] as num?)?.round();
      if (path.isEmpty || name.isEmpty || size == null || size < 0) {
        throw const FormatException(
          'Android audio picker returned invalid data',
        );
      }

      return PickedAudioFile(
        path: path,
        name: name,
        size: size,
        isTemporary: true,
      );
    }

    final XFile? file = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[_audioTypes],
    );
    if (file == null) return null;
    return PickedAudioFile(
      path: file.path,
      name: file.name,
      size: await file.length(),
      isTemporary: false,
    );
  }
}
