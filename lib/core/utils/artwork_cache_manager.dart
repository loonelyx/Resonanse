import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'artwork_file_availability.dart';

typedef ArtworkDirectoryProvider = Future<Directory> Function();

enum ArtworkCacheKind { room, catalog }

class ArtworkCacheReport {
  const ArtworkCacheReport({
    required this.beforeBytes,
    required this.afterBytes,
    required this.removedFiles,
    required this.failedFiles,
  });

  final int beforeBytes;
  final int afterBytes;
  final int removedFiles;
  final int failedFiles;
}

class _ArtworkCacheEntry {
  const _ArtworkCacheEntry({
    required this.file,
    required this.kind,
    required this.size,
    required this.modified,
  });

  final File file;
  final ArtworkCacheKind kind;
  final int size;
  final DateTime modified;
}

/// Owns only disposable artwork written by Resonanse.
///
/// Local-library artwork is account-scoped durable state and remains managed
/// by `LibraryController`. This manager is deliberately limited to ephemeral
/// room artwork and downloaded catalog artwork, so quota maintenance can never
/// remove user music or server-downloaded audio.
class ArtworkCacheManager {
  ArtworkCacheManager({
    ArtworkDirectoryProvider documentsDirectoryProvider =
        getApplicationDocumentsDirectory,
    ArtworkDirectoryProvider supportDirectoryProvider =
        getApplicationSupportDirectory,
    this.roomMaxBytes = 16 * 1024 * 1024,
    this.catalogMaxBytes = 64 * 1024 * 1024,
    this.totalMaxBytes = 72 * 1024 * 1024,
    this.roomMaxAge = const Duration(days: 7),
    this.catalogMaxAge = const Duration(days: 30),
    ArtworkFileAvailability? fileAvailability,
    DateTime Function()? clock,
  }) : assert(roomMaxBytes > 0),
       assert(catalogMaxBytes > 0),
       assert(totalMaxBytes > 0),
       _documentsDirectoryProvider = documentsDirectoryProvider,
       _supportDirectoryProvider = supportDirectoryProvider,
       _fileAvailability = fileAvailability ?? ArtworkFileAvailability.instance,
       _clock = clock ?? DateTime.now;

  static final ArtworkCacheManager instance = ArtworkCacheManager();

  final ArtworkDirectoryProvider _documentsDirectoryProvider;
  final ArtworkDirectoryProvider _supportDirectoryProvider;
  final ArtworkFileAvailability _fileAvailability;
  final DateTime Function() _clock;
  final int roomMaxBytes;
  final int catalogMaxBytes;
  final int totalMaxBytes;
  final Duration roomMaxAge;
  final Duration catalogMaxAge;

  Future<void> _operationQueue = Future<void>.value();
  String? _activeRoomArtworkPath;
  String? _activeCatalogArtworkPath;
  int _temporarySequence = 0;
  DateTime? _lastReconcileAt;
  final Map<String, DateTime> _catalogTouchedAt = <String, DateTime>{};
  int _catalogTouchCount = 0;

  @visibleForTesting
  int get catalogTouchCountForTesting => _catalogTouchCount;

  Future<String> storeRoomArtwork(List<int> bytes) {
    return _serialized<String>(() async {
      if (bytes.isEmpty || bytes.length > roomMaxBytes) {
        throw ArgumentError.value(
          bytes.length,
          'bytes',
          'room artwork exceeds its cache budget',
        );
      }
      final Directory directory = await _roomDirectory(create: true);
      final String filename =
          'room_${_clock().microsecondsSinceEpoch}_${_temporarySequence++}.jpg';
      final File target = File(_join(directory.path, filename));
      await _atomicWrite(target, bytes);
      _activeRoomArtworkPath = target.path;
      _fileAvailability.invalidate(target.path);
      await _reconcileUnlocked();
      return target.path;
    });
  }

  Future<String?> findCatalogArtwork(String cacheKey) {
    return _serialized<String?>(() async {
      final Directory directory = await _catalogDirectory(create: false);
      if (!await directory.exists()) return null;
      final List<File> candidates = <File>[
        File(_join(directory.path, _catalogFilename(cacheKey))),
        File(_join(directory.path, _legacyCatalogFilename(cacheKey))),
      ];
      for (final File candidate in candidates) {
        if (!await candidate.exists()) continue;
        final FileStat stat = await candidate.stat();
        if (stat.size <= 0 || stat.size > catalogMaxBytes) {
          await candidate.delete();
          continue;
        }
        await _touch(candidate);
        _activeCatalogArtworkPath = candidate.path;
        return candidate.path;
      }
      return null;
    });
  }

  Future<String?> storeCatalogArtwork(String cacheKey, List<int> bytes) {
    return _serialized<String?>(() async {
      if (bytes.isEmpty || bytes.length > catalogMaxBytes) return null;
      final Directory directory = await _catalogDirectory(create: true);
      final File target = File(
        _join(directory.path, _catalogFilename(cacheKey)),
      );
      if (!await target.exists()) {
        await _atomicWrite(target, bytes);
      } else {
        await _touch(target);
      }
      _activeCatalogArtworkPath = target.path;
      _fileAvailability.invalidate(target.path);
      await _reconcileThrottled();
      return target.path;
    });
  }

  Future<ArtworkCacheReport> reconcile({
    Set<String> protectedPaths = const {},
  }) {
    return _serialized<ArtworkCacheReport>(
      () => _reconcileThrottled(protectedPaths: protectedPaths, force: true),
    );
  }

  /// Full cache walks stat() every file in both roots. A search screen that
  /// stores a burst of artworks must not pay that per cover: reconciliation
  /// runs at most once per [_reconcileInterval]; the explicit [reconcile] at
  /// app start and one deferred walk after a burst keep quotas honest.
  Future<ArtworkCacheReport> _reconcileThrottled({
    Set<String> protectedPaths = const {},
    bool force = false,
  }) {
    final DateTime now = _clock();
    final DateTime? last = _lastReconcileAt;
    if (!force && last != null && now.difference(last) < _reconcileInterval) {
      _reconcileTimer ??= Timer(_reconcileInterval, _runDeferredReconcile);
      return Future<ArtworkCacheReport>.value(_emptyReport);
    }
    _lastReconcileAt = now;
    return _reconcileUnlocked(protectedPaths: protectedPaths);
  }

  void _runDeferredReconcile() {
    _reconcileTimer = null;
    unawaited(
      _serialized<ArtworkCacheReport>(() async {
        _lastReconcileAt = _clock();
        return _reconcileUnlocked();
      }),
    );
  }

  static const ArtworkCacheReport _emptyReport = ArtworkCacheReport(
    beforeBytes: 0,
    afterBytes: 0,
    removedFiles: 0,
    failedFiles: 0,
  );

  static const Duration _reconcileInterval = Duration(seconds: 30);
  static const Duration _catalogTouchInterval = Duration(seconds: 30);
  Timer? _reconcileTimer;

  /// Account deletion clears volatile artwork that may reveal listening state.
  /// Account-scoped local-library artwork is removed separately by its owner.
  Future<void> clearAll() {
    return _serialized<void>(() async {
      _activeRoomArtworkPath = null;
      _activeCatalogArtworkPath = null;
      for (final Directory directory in <Directory>[
        await _roomDirectory(create: false),
        await _catalogDirectory(create: false),
      ]) {
        if (!await directory.exists()) continue;
        await for (final FileSystemEntity entity in directory.list(
          recursive: false,
          followLinks: false,
        )) {
          if (entity is File) await entity.delete();
        }
        if (await directory.list().isEmpty) await directory.delete();
      }
    });
  }

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final Completer<T> result = Completer<T>();
    _operationQueue = _operationQueue.then((_) async {
      try {
        result.complete(await operation());
      } catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      }
    });
    return result.future;
  }

  Future<ArtworkCacheReport> _reconcileUnlocked({
    Set<String> protectedPaths = const {},
  }) async {
    final DateTime now = _clock();
    final Set<String> protected = <String>{
      ...protectedPaths.map(_canonicalPath),
      if (_activeRoomArtworkPath != null)
        _canonicalPath(_activeRoomArtworkPath!),
      if (_activeCatalogArtworkPath != null)
        _canonicalPath(_activeCatalogArtworkPath!),
    };
    final List<_ArtworkCacheEntry> entries = <_ArtworkCacheEntry>[];
    var removedFiles = 0;
    var failedFiles = 0;
    var beforeBytes = 0;

    Future<void> collect(
      Directory directory,
      ArtworkCacheKind kind,
      Duration maxAge,
    ) async {
      if (!await directory.exists()) return;
      await for (final FileSystemEntity entity in directory.list(
        recursive: false,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        try {
          final FileStat stat = await entity.stat();
          beforeBytes += stat.size;
          final bool isProtected = protected.contains(
            _canonicalPath(entity.path),
          );
          final bool isTemporary = entity.path.contains('.tmp-');
          final bool expired = now.difference(stat.modified) > maxAge;
          if (!isProtected && (stat.size <= 0 || isTemporary || expired)) {
            await entity.delete();
            removedFiles += 1;
            continue;
          }
          entries.add(
            _ArtworkCacheEntry(
              file: entity,
              kind: kind,
              size: stat.size,
              modified: stat.modified,
            ),
          );
        } catch (_) {
          failedFiles += 1;
        }
      }
    }

    await collect(
      await _roomDirectory(create: false),
      ArtworkCacheKind.room,
      roomMaxAge,
    );
    await collect(
      await _catalogDirectory(create: false),
      ArtworkCacheKind.catalog,
      catalogMaxAge,
    );

    Future<void> evictToBudget(
      Iterable<_ArtworkCacheEntry> candidates,
      int maxBytes,
    ) async {
      // `entries` is a List, so the previous `candidates.where(entries.contains)`
      // was a linear scan per candidate — quadratic in the number of cached
      // covers, three times, all before the first frame. An identity set makes
      // the membership test constant-time.
      final Set<_ArtworkCacheEntry> live = Set<_ArtworkCacheEntry>.identity()
        ..addAll(entries);
      final List<_ArtworkCacheEntry> present =
          candidates.where(live.contains).toList()..sort(
            (_ArtworkCacheEntry a, _ArtworkCacheEntry b) =>
                a.modified.compareTo(b.modified),
          );
      var bytes = present.fold<int>(
        0,
        (int total, _ArtworkCacheEntry entry) => total + entry.size,
      );
      for (final _ArtworkCacheEntry entry in present) {
        if (bytes <= maxBytes) break;
        if (protected.contains(_canonicalPath(entry.file.path))) continue;
        try {
          await entry.file.delete();
          entries.remove(entry);
          bytes -= entry.size;
          removedFiles += 1;
        } catch (_) {
          failedFiles += 1;
        }
      }
    }

    await evictToBudget(
      entries.where(
        (_ArtworkCacheEntry entry) => entry.kind == ArtworkCacheKind.room,
      ),
      roomMaxBytes,
    );
    await evictToBudget(
      entries.where(
        (_ArtworkCacheEntry entry) => entry.kind == ArtworkCacheKind.catalog,
      ),
      catalogMaxBytes,
    );
    await evictToBudget(entries, totalMaxBytes);

    final int afterBytes = entries.fold<int>(
      0,
      (int total, _ArtworkCacheEntry entry) => total + entry.size,
    );
    return ArtworkCacheReport(
      beforeBytes: beforeBytes,
      afterBytes: afterBytes,
      removedFiles: removedFiles,
      failedFiles: failedFiles,
    );
  }

  Future<Directory> _roomDirectory({required bool create}) async {
    final Directory root = await _documentsDirectoryProvider();
    final Directory result = Directory(_join(root.path, 'room_artworks'));
    if (create) await result.create(recursive: true);
    return result;
  }

  Future<Directory> _catalogDirectory({required bool create}) async {
    final Directory root = await _supportDirectoryProvider();
    final Directory result = Directory(_join(root.path, 'catalog_artwork'));
    if (create) await result.create(recursive: true);
    return result;
  }

  Future<void> _atomicWrite(File target, List<int> bytes) async {
    final File temporary = File(
      '${target.path}.tmp-${_clock().microsecondsSinceEpoch}-${_temporarySequence++}',
    );
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      try {
        await temporary.rename(target.path);
      } on FileSystemException {
        if (!await target.exists()) rethrow;
        await temporary.delete();
      }
    } catch (_) {
      if (await temporary.exists()) await temporary.delete();
      rethrow;
    }
  }

  Future<void> _touch(File file) async {
    final String key = file.absolute.path.toLowerCase();
    final DateTime now = _clock();
    final DateTime? previous = _catalogTouchedAt[key];
    if (previous != null && now.difference(previous) < _catalogTouchInterval) {
      return;
    }
    _catalogTouchedAt[key] = now;
    _catalogTouchCount += 1;
    try {
      await file.setLastModified(now);
    } on FileSystemException {
      // A readable cache hit remains usable on filesystems without mtime write.
    }
  }

  String _catalogFilename(String cacheKey) {
    final String encoded = base64Url
        .encode(utf8.encode(cacheKey.trim()))
        .replaceAll('=', '');
    return '${encoded.isEmpty ? 'unknown' : encoded}.jpg';
  }

  String _legacyCatalogFilename(String cacheKey) {
    final String cleaned = cacheKey.replaceAll(RegExp('[^a-zA-Z0-9_-]'), '_');
    return '${cleaned.isEmpty ? 'unknown' : cleaned}.jpg';
  }

  String _canonicalPath(String path) {
    final String absolute = File(path).absolute.path.replaceAll('\\', '/');
    return Platform.isWindows ? absolute.toLowerCase() : absolute;
  }

  String _join(String parent, String child) =>
      '$parent${Platform.pathSeparator}$child';
}
