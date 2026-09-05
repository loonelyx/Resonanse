import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

typedef ArtworkFileExists = Future<bool> Function(String path);

class _ArtworkPathState {
  int generation = 0;
  bool? result;
  Future<bool>? inFlight;
  final Set<VoidCallback> listeners = <VoidCallback>{};
}

/// Asynchronously checks artwork paths without blocking the Flutter UI isolate.
///
/// Results are shared between visible artwork widgets and bounded. Each path
/// owns a small state object so invalidating one path does not notify every
/// artwork on the screen, and stale filesystem completions cannot overwrite a
/// newer result for the same path.
class ArtworkFileAvailability {
  ArtworkFileAvailability({ArtworkFileExists? fileExists})
    : _fileExists = fileExists ?? _defaultFileExists;

  static final ArtworkFileAvailability instance = ArtworkFileAvailability();

  static const int _maxCachedResults = 512;

  final ArtworkFileExists _fileExists;
  final Map<String, _ArtworkPathState> _states = <String, _ArtworkPathState>{};
  String? _lastInvalidatedPath;

  String? get lastInvalidatedPath => _lastInvalidatedPath;

  @visibleForTesting
  int get cachedResultCount => _states.values
      .where((_ArtworkPathState state) => state.result != null)
      .length;

  @visibleForTesting
  int get inFlightCount => _states.values
      .where((_ArtworkPathState state) => state.inFlight != null)
      .length;

  @visibleForTesting
  int get stateCountForTesting => _states.length;

  Future<bool> exists(String path) {
    final _ArtworkPathState state = _states.putIfAbsent(
      path,
      _ArtworkPathState.new,
    );
    final bool? cached = state.result;
    if (cached != null) return Future<bool>.value(cached);

    final Future<bool>? pending = state.inFlight;
    if (pending != null) return pending;

    final int generation = state.generation;
    late final Future<bool> tracked;
    tracked = _read(path, state, generation).whenComplete(() {
      if (!identical(state.inFlight, tracked)) return;
      state.inFlight = null;
      _cleanupState(path, state);
      _enforceBound();
    });
    state.inFlight = tracked;
    return tracked;
  }

  /// Clears a path's cached result and notifies only widgets displaying it.
  void invalidate(String path) {
    if (path.isEmpty) return;
    final _ArtworkPathState state = _states.putIfAbsent(
      path,
      _ArtworkPathState.new,
    );
    state.result = null;
    state.generation += 1;
    // A Dart Future cannot be cancelled, but dropping this reference allows a
    // new check to start immediately. The old completion is guarded by the
    // generation captured in [_read].
    state.inFlight = null;
    _lastInvalidatedPath = path;
    for (final VoidCallback listener in List<VoidCallback>.of(
      state.listeners,
    )) {
      listener();
    }
    _cleanupState(path, state);
    _enforceBound();
  }

  void addPathListener(String path, VoidCallback listener) {
    final _ArtworkPathState state = _states.putIfAbsent(
      path,
      _ArtworkPathState.new,
    );
    state.listeners.add(listener);
  }

  void removePathListener(String path, VoidCallback listener) {
    final _ArtworkPathState? state = _states[path];
    if (state == null) return;
    state.listeners.remove(listener);
    _cleanupState(path, state);
    _enforceBound();
  }

  Future<bool> _read(
    String path,
    _ArtworkPathState state,
    int generation,
  ) async {
    bool result = false;
    try {
      result = await _fileExists(path);
    } catch (_) {
      // An inaccessible or malformed path is equivalent to a missing cover.
    }
    if (generation == state.generation) {
      state.result = result;
      _enforceBound();
    }
    return result;
  }

  void _cleanupState(String path, _ArtworkPathState state) {
    if (state.result == null &&
        state.inFlight == null &&
        state.listeners.isEmpty &&
        identical(_states[path], state)) {
      _states.remove(path);
    }
  }

  void _enforceBound() {
    if (_states.length <= _maxCachedResults) return;
    for (final MapEntry<String, _ArtworkPathState> entry
        in List<MapEntry<String, _ArtworkPathState>>.of(_states.entries)) {
      if (_states.length <= _maxCachedResults) return;
      final _ArtworkPathState state = entry.value;
      if (state.listeners.isEmpty && state.inFlight == null) {
        _states.remove(entry.key);
      }
    }
  }

  static Future<bool> _defaultFileExists(String path) => File(path).exists();
}
