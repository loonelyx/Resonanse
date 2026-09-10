import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';

import '../../features/library/library_controller.dart';
import '../../features/library/models/catalog_track.dart';
import '../../features/library/models/track.dart';
import '../network/proxied_stream_audio_source.dart';
import '../network/proxy_settings_service.dart' show shouldProxyStreamUrl;
import '../utils/catalog_service.dart';
import '../utils/debug_log.dart';
import '../utils/error_log_service.dart';
import '../utils/soundcloud_client.dart' show soundCloudHttpClientFactory;
import 'latest_operation_queue.dart';
import 'local_player_controller.dart';
import 'next_track_prefetch.dart';
import 'playback_future.dart';
import 'playback_queue_runner.dart';
import 'remembered_catalog_playback.dart';
import 'remembered_track_source.dart';

enum PlaybackMode { idle, local, room }

typedef _PlaybackStart = ({Future<void> confirmed});

class _PlaybackNavigationSuperseded implements Exception {
  const _PlaybackNavigationSuperseded();
}

/// Единый сервис для управления аудио воспроизведением
/// Управляет как локальным воспроизведением, так и синхронизированным (комнаты)
class AudioPlayerService {
  AudioPlayerService._();

  static final AudioPlayerService instance = AudioPlayerService._();

  late AudioPlayer _player;
  late LocalPlayerController _localPlayerController;
  LibraryController? _libraryController;
  DateTime? _lastPreviousPress;
  PlaybackMode _mode = PlaybackMode.idle;
  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];
  AudioSession? _audioSession;
  bool _initialized = false;
  Future<void>? _initializationFuture;
  bool _roomPlaybackSuppressed = false;
  bool _isHandlingLocalCompletion = false;
  bool _desiredLocalPlayback = false;
  int _playbackIntentRevision = 0;
  int _queueNavigationRevision = 0;
  final LatestOperationQueue _localOperations = LatestOperationQueue();
  Timer? _engineStateReconcileTimer;
  NextTrackPrefetch? _prefetch;
  String? _lastPrefetchTrackId;
  Duration? _lastPrefetchPosition;
  static const Duration _prefetchCheckInterval = Duration(seconds: 1);
  final ValueNotifier<bool> roomPlaybackSuppression = ValueNotifier<bool>(
    false,
  );

  AudioPlayer get player => _player;
  LocalPlayerController get localPlayer => _localPlayerController;

  /// Interval between position updates delivered to progress UI.
  ///
  /// just_audio's default `positionStream` interpolates at up to 60 events per
  /// second on short tracks. A 3 px progress bar and a mm:ss label cannot show
  /// that, but every event rebuilt the slider (and in the full player rebuilt
  /// its SliderTheme) on top of a blurred surface. Five updates a second keep
  /// the thumb moving smoothly enough for the eye and are the same cadence
  /// just_audio itself settles on for tracks longer than ~13 s.
  static const Duration uiPositionPeriod = Duration(milliseconds: 200);

  Stream<Duration>? _uiPositionStream;

  /// Throttled position stream shared by the mini player and the full player.
  /// Emits at most once per [uiPositionPeriod] while audio is playing.
  Stream<Duration> get uiPositionStream =>
      _uiPositionStream ??= _player.createPositionStream(
        minPeriod: uiPositionPeriod,
        maxPeriod: uiPositionPeriod,
      );
  PlaybackMode get mode => _mode;
  bool get roomPlaybackSuppressed => _roomPlaybackSuppressed;

  void _setRoomPlaybackSuppressed(bool value) {
    if (_roomPlaybackSuppressed == value) return;
    _roomPlaybackSuppressed = value;
    roomPlaybackSuppression.value = value;
  }

  Future<void> enterRoomMode() async {
    _queueNavigationRevision += 1;
    final int generation = _localOperations.supersede();
    _playbackIntentRevision += 1;
    _desiredLocalPlayback = false;
    _prefetch?.reset();
    _lastPrefetchTrackId = null;
    _lastPrefetchPosition = null;
    _localPlayerController.updatePlaybackIntent(false);
    _localPlayerController.updateLoadingState(false);
    _localPlayerController.updatePlayingState(false);
    _mode = PlaybackMode.room;
    _setRoomPlaybackSuppressed(false);
    await _localOperations.enqueue(generation, _player.stop);
  }

  Future<void> leaveRoomMode() async {
    if (_mode != PlaybackMode.room) return;

    _queueNavigationRevision += 1;
    final int generation = _localOperations.supersede();
    _playbackIntentRevision += 1;
    _desiredLocalPlayback = false;
    _setRoomPlaybackSuppressed(false);
    _mode = PlaybackMode.idle;
    _localPlayerController.updatePlaybackIntent(false);
    _localPlayerController.updatePlayingState(false);

    await _localOperations.enqueue(generation, () async {
      await _player.stop();
      final String? localFilePath = _localPlayerController.currentFilePath;
      if (_localPlayerController.hasTrack &&
          localFilePath != null &&
          await File(localFilePath).exists()) {
        _mode = PlaybackMode.local;
        _localPlayerController.updateLoadingState(true);
        try {
          await _player.setAudioSource(
            _localAudioSource(localFilePath),
            initialPosition: _localPlayerController.position,
          );
        } finally {
          if (_localOperations.isCurrent(generation)) {
            _localPlayerController.updateLoadingState(false);
          }
        }
      } else {
        if (_localPlayerController.hasTrack) {
          _localPlayerController.clear();
        }
        _mode = PlaybackMode.idle;
        await _audioSession?.setActive(false);
      }
    });
  }

  /// Serializes a room source change with enter/leave and local source restore.
  /// A load that finishes after the mode/generation changed is reported stale,
  /// and the newer queued operation remains the final player mutation.
  Future<bool> loadRoomAudioSource(AudioSource source) async {
    if (_mode != PlaybackMode.room) return false;

    final int generation = _localOperations.supersede();
    var loaded = false;
    await _localOperations.enqueue(generation, () async {
      if (_mode != PlaybackMode.room) return;
      await _player.setAudioSource(source);
      loaded =
          _mode == PlaybackMode.room && _localOperations.isCurrent(generation);
    });
    return loaded;
  }

  void allowRoomPlayback() {
    _setRoomPlaybackSuppressed(false);
  }

  Future<void> suppressRoomPlayback() async {
    if (_mode != PlaybackMode.room) return;
    _setRoomPlaybackSuppressed(true);
    await _player.pause();
  }

  void setLibraryController(LibraryController controller) {
    _libraryController = controller;
  }

  Future<void> initialize() {
    if (_initialized) return Future<void>.value();
    final Future<void>? pending = _initializationFuture;
    if (pending != null) return pending;
    late final Future<void> tracked;
    tracked = _initialize().whenComplete(() {
      if (identical(_initializationFuture, tracked)) {
        _initializationFuture = null;
      }
    });
    _initializationFuture = tracked;
    return tracked;
  }

  Future<void> _initialize() async {
    _player = AudioPlayer();
    _localPlayerController = LocalPlayerController();
    try {
      final AudioSession session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      _audioSession = session;
      _subscriptions.add(
        session.interruptionEventStream.listen((
          AudioInterruptionEvent event,
        ) async {
          if (event.begin) {
            if (_mode == PlaybackMode.room) _setRoomPlaybackSuppressed(true);
            if (_mode == PlaybackMode.local) _setLocalIntent(false);
            await _player.pause();
          } else if (event.type == AudioInterruptionType.pause &&
              _mode != PlaybackMode.idle) {
            // The app does not auto-resume after a phone call or another app's focus.
            // The user can explicitly press play again.
            _localPlayerController.updatePlayingState(false);
          }
        }),
      );
      _subscriptions.add(
        session.becomingNoisyEventStream.listen((_) async {
          if (_mode == PlaybackMode.room) _setRoomPlaybackSuppressed(true);
          if (_mode == PlaybackMode.local) _setLocalIntent(false);
          await _player.pause();
        }),
      );

      // Подписываемся на изменения состояния плеера
      _subscriptions.add(
        _player.positionStream.listen((Duration position) {
          if (_mode == PlaybackMode.local &&
              !_localPlayerController.isLoading) {
            _localPlayerController.updatePosition(position);
            if (_lastPrefetchPosition == null ||
                position < _lastPrefetchPosition! ||
                position - _lastPrefetchPosition! >= _prefetchCheckInterval) {
              _scheduleNextTrackPrefetch(position: position);
              _lastPrefetchPosition = position;
            }
          }
        }),
      );

      _subscriptions.add(
        _player.durationStream.listen((Duration? duration) {
          if (_mode == PlaybackMode.local &&
              !_localPlayerController.isLoading) {
            _localPlayerController.updateDuration(duration);
          }
        }),
      );

      _subscriptions.add(
        _player.playingStream.listen((bool playing) {
          if (_mode == PlaybackMode.local &&
              !_localPlayerController.isLoading) {
            _localPlayerController.updatePlayingState(playing);
            _reconcileLocalIntentWithEngine(playing);
          }
        }),
      );

      _subscriptions.add(
        _player.errorStream.listen((PlayerException error) {
          debugLog(() => '[AudioPlayerService] Player error: $error');
          if (_mode != PlaybackMode.local || _localPlayerController.isLoading) {
            return;
          }
          _setLocalIntent(false);
          _localPlayerController.updateLoadingState(false);
          _localPlayerController.updatePlayingState(false);
          if (!_isHandlingLocalCompletion) {
            _isHandlingLocalCompletion = true;
            unawaited(_handleLocalTrackCompletion(_localOperations.generation));
          }
        }),
      );

      // Подписываемся на завершение трека для автоматического переключения
      _subscriptions.add(
        _player.playerStateStream.listen((PlayerState state) {
          // Автопереход разрешён только для локального режима.
          // В комнатах окончание трека должен обрабатывать лидер/сервер, иначе локальная библиотека
          // может внезапно переключиться поверх синхронного прослушивания.
          if (state.processingState == ProcessingState.completed &&
              _mode == PlaybackMode.local &&
              !_isHandlingLocalCompletion) {
            _isHandlingLocalCompletion = true;
            _localPlayerController.updatePlayingState(false);
            debugLog(
              () =>
                  '[AudioPlayerService] Local track completed, switching to next',
            );
            unawaited(_handleLocalTrackCompletion(_localOperations.generation));
          }
        }),
      );
      _initialized = true;
    } catch (_) {
      for (final StreamSubscription<dynamic> subscription in _subscriptions) {
        try {
          await subscription.cancel();
        } catch (_) {
          // Preserve the original initialization error.
        }
      }
      _subscriptions.clear();
      try {
        await _player.dispose();
      } catch (_) {
        // Preserve the original initialization error.
      }
      _audioSession = null;
      _initialized = false;
      rethrow;
    }
  }

  Future<void> _handleLocalTrackCompletion(int completedGeneration) async {
    final int navigationRevision = ++_queueNavigationRevision;
    try {
      final bool advanced = await skipToNext(
        onlyIfGeneration: completedGeneration,
        navigationRevision: navigationRevision,
      );
      if (!advanced &&
          _localOperations.isCurrent(completedGeneration) &&
          _mode == PlaybackMode.local) {
        _setLocalIntent(false);
      }
    } catch (error, stackTrace) {
      debugLog(
        () => '[AudioPlayerService] Failed to advance completed queue: $error',
      );
      await ErrorLogService.record(
        'AudioPlayerService.handleLocalTrackCompletion',
        error,
        stackTrace,
      );
      if (_localOperations.isCurrent(completedGeneration) &&
          _mode == PlaybackMode.local) {
        _setLocalIntent(false);
      }
    } finally {
      _isHandlingLocalCompletion = false;
    }
  }

  // --- Next-track prefetch -------------------------------------------------

  /// Resolves the playback URL (and caches the artwork) of the upcoming queue
  /// track while the current one is still playing. Reliability over latency:
  /// the owner wants every transition to work regardless of VPN, so the
  /// whole resolve chain (with its offline timeout cost) must happen here,
  /// during playback, instead of after the current track ends.
  void _ensurePrefetchCoordinator() {
    final NextTrackPrefetch? existing = _prefetch;
    if (existing != null) return;
    _prefetch = NextTrackPrefetch(
      resolvePlayback: defaultNextTrackResolver(
        play: (String catalogId, {CatalogTrack? track}) =>
            CatalogService.play(catalogId, track: track),
        search: (String query, {int limit = 20}) =>
            CatalogService.search(query, limit: limit),
      ),
      prefetchArtwork: (CatalogTrack track) async {
        await CatalogService.cacheArtwork(track);
      },
    );
  }

  /// Prefetch trigger points: once playback is comfortably underway (a few
  /// seconds in) and periodically afterwards. Cheap no-ops when the next
  /// track is already resolved or a prefetch is running. Local (non-catalog)
  /// files need no prefetch: they play from disk.
  static const Duration _prefetchStartPosition = Duration(seconds: 5);

  void _scheduleNextTrackPrefetch({Duration? position}) {
    if (_mode != PlaybackMode.local || _libraryController == null) return;
    final Track? current = _libraryController!.currentTrack;
    if (current == null || current.catalogId == null) return;
    final List<Track> playlist = _libraryController!.currentPlaylist;
    final int index = _libraryController!.currentTrackIndex;
    if (playlist.isEmpty || index < 0 || index >= playlist.length - 1) {
      // Wrap-around prefetch (last track -> first) is skipped: the queue may
      // still change before the wrap, and an expired URL helps no one.
      return;
    }
    final Track next = playlist[index + 1];
    final Duration elapsed = position ?? _player.position;
    if (elapsed < _prefetchStartPosition) return;
    final String nextTrackId = next.catalogId ?? next.id;
    if (next.catalogId == null ||
        !shouldCheckNextTrackPrefetch(
          previousNextTrackId: _lastPrefetchTrackId,
          nextTrackId: nextTrackId,
          previousPosition: _lastPrefetchPosition,
          position: elapsed,
          interval: _prefetchCheckInterval,
        )) {
      return;
    }
    _lastPrefetchTrackId = nextTrackId;
    _lastPrefetchPosition = elapsed;
    _ensurePrefetchCoordinator();
    _prefetch!.schedule(next);
  }

  /// Consumes a fresh prefetch for [track] if one exists.
  CatalogPlayback? _takePrefetched(Track track) {
    final NextTrackPrefetch? prefetch = _prefetch;
    if (prefetch == null) return null;
    final String trackId = track.catalogId ?? track.id;
    return prefetch.take(trackId);
  }

  /// Воспроизвести локальный трек
  Future<void> playLocalTrack({
    required String trackId,
    required String filePath,
    required String title,
    required String artist,
    String? album,
    String? artworkPath,
  }) {
    final int navigationRevision = ++_queueNavigationRevision;
    return _playLocalTrack(
      trackId: trackId,
      filePath: filePath,
      title: title,
      artist: artist,
      album: album,
      artworkPath: artworkPath,
      navigationRevision: navigationRevision,
    );
  }

  Future<void> _playLocalTrack({
    required String trackId,
    required String filePath,
    required String title,
    required String artist,
    required int navigationRevision,
    String? album,
    String? artworkPath,
  }) async {
    if (navigationRevision != _queueNavigationRevision) return;
    final int generation = _localOperations.supersede();
    _playbackIntentRevision += 1;
    _mode = PlaybackMode.local;
    _desiredLocalPlayback = true;
    _localPlayerController.setTrack(
      trackId: trackId,
      title: title,
      artist: artist,
      album: album,
      artworkPath: artworkPath,
      filePath: filePath,
      playWhenReady: true,
      isLoading: true,
    );

    Future<void>? playbackStarted;
    await _localOperations.enqueue(
      generation,
      () async {
        if (_mode != PlaybackMode.local ||
            navigationRevision != _queueNavigationRevision) {
          return;
        }
        try {
          await _player.setAudioSource(_localAudioSource(filePath));
          if (!_localOperations.isCurrent(generation) ||
              _mode != PlaybackMode.local ||
              navigationRevision != _queueNavigationRevision) {
            return;
          }
          _localPlayerController.updateLoadingState(false);
          // just_audio may keep `playing == true` while replacing a source. Its
          // corresponding stream event can arrive while loading events are
          // intentionally ignored, so reconcile the snapshot once loading ends.
          _localPlayerController.updatePlayingState(_player.playing);
          playbackStarted = (await _applyLocalIntent(
            generation,
            confirmStart: true,
          ))?.confirmed;
        } catch (error) {
          if (_localOperations.isCurrent(generation)) {
            _setLocalIntent(false);
            _localPlayerController.updateLoadingState(false);
            _localPlayerController.updatePlayingState(false);
          }
          debugLog(() => '[AudioPlayerService] Error playing track: $error');
          rethrow;
        }
      },
      onTimeout: () async {
        // A timed-out native source load may still complete later. Stop the
        // engine before the next queued command can mutate the player.
        try {
          await _player.stop().timeout(const Duration(seconds: 3));
        } catch (_) {
          // The next generation still owns the final source state.
        }
      },
    );
    final Future<void>? confirmation = playbackStarted;
    if (confirmation != null) await confirmation;
  }

  /// Воспроизвести трек из URL (для комнат)
  Future<void> playUrl(String url) async {
    try {
      await enterRoomMode();
      try {
        await _player.setUrl(url).timeout(_networkLoadTimeout);
      } on TimeoutException {
        try {
          await _player.stop().timeout(const Duration(seconds: 3));
        } catch (_) {
          // The next room command replaces the source anyway.
        }
        throw TimeoutException(
          'Загрузка трека не завершилась — проверьте подключение',
          _networkLoadTimeout,
        );
      }
      await _audioSession?.setActive(true);
      _startPlayback();
    } catch (e) {
      debugLog(() => '[AudioPlayerService] Error playing remote audio');
      rethrow;
    }
  }

  /// Воспроизводит удалённый каталоговый трек в локальном режиме. В отличие
  /// от [playUrl], этот источник не переводит приложение в режим комнаты.
  Future<void> playCatalogTrack({
    required String trackId,
    required String url,
    required String title,
    required String artist,
    String? artworkUrl,
  }) {
    final int navigationRevision = ++_queueNavigationRevision;
    return _playCatalogTrack(
      trackId: trackId,
      url: url,
      title: title,
      artist: artist,
      artworkUrl: artworkUrl,
      navigationRevision: navigationRevision,
    );
  }

  Future<void> _playCatalogTrack({
    required String trackId,
    required String url,
    required String title,
    required String artist,
    required int navigationRevision,
    String? artworkUrl,
  }) async {
    if (navigationRevision != _queueNavigationRevision) return;
    final int generation = _localOperations.supersede();
    _playbackIntentRevision += 1;
    _mode = PlaybackMode.local;
    _desiredLocalPlayback = true;
    _localPlayerController.setTrack(
      trackId: trackId,
      title: title,
      artist: artist,
      artworkPath: artworkUrl,
      filePath: url,
      playWhenReady: true,
      isLoading: true,
    );
    Future<void>? playbackStarted;
    await _localOperations.enqueue(generation, () async {
      if (navigationRevision != _queueNavigationRevision) return;
      try {
        await _loadNetworkAudioSource(
          catalogAudioSource(
            url,
            tag: MediaItem(id: trackId, title: title, artist: artist),
          ),
        );
        if (!_localOperations.isCurrent(generation) ||
            _mode != PlaybackMode.local ||
            navigationRevision != _queueNavigationRevision) {
          return;
        }
        _localPlayerController.updateLoadingState(false);
        _localPlayerController.updatePlayingState(_player.playing);
        playbackStarted = (await _applyLocalIntent(
          generation,
          confirmStart: true,
        ))?.confirmed;
      } catch (_) {
        if (_localOperations.isCurrent(generation)) {
          _setLocalIntent(false);
          _localPlayerController.updateLoadingState(false);
          _localPlayerController.updatePlayingState(false);
        }
        rethrow;
      }
    }, onTimeout: _stopPlayerAfterOperationTimeout);
    final Future<void>? confirmation = playbackStarted;
    if (confirmation != null) await confirmation;
  }

  /// Resolves a fresh URL before every replay. Neither SoundCloud streams nor
  /// signed catalog media URLs are durable enough to keep in the library.
  Future<void> playRememberedTrack(Track track) {
    final int navigationRevision = ++_queueNavigationRevision;
    return _playRememberedTrack(track, navigationRevision);
  }

  Future<void> _playRememberedTrack(Track track, int navigationRevision) async {
    if (navigationRevision != _queueNavigationRevision) return;
    final bool usedCache = await playCachedRememberedTrack(
      track: track,
      playLocalFile: (String filePath) => _playLocalTrack(
        trackId: track.id,
        filePath: filePath,
        title: track.title,
        artist: track.artist,
        album: track.album,
        artworkPath: track.artworkPath,
        navigationRevision: navigationRevision,
      ),
      onMissingCache: () async {
        await _libraryController?.clearMissingDownloadedCatalogTrack(track.id);
      },
    );
    if (usedCache || navigationRevision != _queueNavigationRevision) return;

    // A prefetch made while the previous track was still playing removes the
    // whole resolve chain (and its offline timeout cost) from the critical
    // transition path. Falls through to the normal resolution when the
    // prefetched URL is missing or has expired.
    CatalogPlayback playback =
        _takePrefetched(track) ??
        await resolveRememberedCatalogPlayback(
          track: track,
          play: (String catalogId, {CatalogTrack? track}) =>
              CatalogService.play(catalogId, track: track),
          search: (String query, {int limit = 20}) =>
              CatalogService.search(query, limit: limit),
        );
    if (navigationRevision != _queueNavigationRevision) return;
    await _playCatalogTrack(
      trackId: playback.track.id,
      // The signed server relay URL (when the server proxied a remote stream)
      // plays through the Resonanse server; direct SoundCloud otherwise.
      url: playback.effectiveUrl,
      title: playback.track.title,
      artist: playback.track.artist,
      artworkUrl: track.artworkPath,
      navigationRevision: navigationRevision,
    );
    if (navigationRevision != _queueNavigationRevision) return;
    await _libraryController?.rememberCatalogTrack(
      playback.track,
      artworkPath: track.artworkPath,
    );
    unawaited(_refreshRememberedArtwork(playback));
  }

  Future<void> _refreshRememberedArtwork(CatalogPlayback playback) async {
    try {
      final String? artworkPath = await CatalogService.cacheArtwork(
        playback.track,
      );
      if (artworkPath == null) return;
      _localPlayerController.updateArtworkPath(
        artworkPath,
        trackId: playback.track.id,
      );
      await _libraryController?.rememberCatalogTrack(
        playback.track,
        artworkPath: artworkPath,
      );
    } catch (_) {
      // Playback and an already cached cover remain valid when the artwork CDN
      // is temporarily unavailable.
    }
  }

  Future<void> pause() async {
    if (_mode == PlaybackMode.local) {
      await setLocalPlaybackIntent(false);
      return;
    }
    await _player.pause();
  }

  Future<void> play({bool restartIfCompleted = true}) async {
    if (_mode == PlaybackMode.local) {
      await setLocalPlaybackIntent(true);
      return;
    }
    if (restartIfCompleted &&
        _player.processingState == ProcessingState.completed) {
      await _player.seek(Duration.zero);
    }
    await _audioSession?.setActive(true);
    final Future<bool> playbackStarted = _player.playing
        ? Future<bool>.value(true)
        : _player.playingStream
              .firstWhere((bool playing) => playing)
              .timeout(const Duration(seconds: 3), onTimeout: () => false);
    _startPlayback();
    if (!await playbackStarted) {
      throw StateError('Audio engine did not start room playback');
    }
  }

  Future<void> toggleLocalPlayback() {
    return setLocalPlaybackIntent(!_desiredLocalPlayback);
  }

  Future<void> _stopPlayerAfterOperationTimeout() async {
    try {
      await _player.stop().timeout(const Duration(seconds: 3));
    } catch (_) {
      // The generation check below still prevents a late native completion from
      // publishing the stale operation. A non-responsive engine cannot be
      // repaired synchronously here.
    }
    if (_localPlayerController.isLoading) {
      _localPlayerController.updateLoadingState(false);
      _localPlayerController.updatePlayingState(false);
    }
  }

  Future<void> setLocalPlaybackIntent(bool shouldPlay) {
    if (_mode != PlaybackMode.local || !_localPlayerController.hasTrack) {
      return Future<void>.value();
    }

    _queueNavigationRevision += 1;
    _setLocalIntent(shouldPlay);
    final int generation = _localOperations.generation;
    final int intentRevision = ++_playbackIntentRevision;
    return _localOperations.enqueue(generation, () async {
      if (intentRevision != _playbackIntentRevision) return;
      await _applyLocalIntent(generation);
    }, onTimeout: _stopPlayerAfterOperationTimeout);
  }

  void _setLocalIntent(bool shouldPlay) {
    _engineStateReconcileTimer?.cancel();
    _desiredLocalPlayback = shouldPlay;
    _localPlayerController.updatePlaybackIntent(shouldPlay);
  }

  void _reconcileLocalIntentWithEngine(bool playing) {
    _engineStateReconcileTimer?.cancel();
    if (playing || !_desiredLocalPlayback) return;

    final int generation = _localOperations.generation;
    final int intentRevision = _playbackIntentRevision;
    _engineStateReconcileTimer = Timer(const Duration(seconds: 1), () {
      if (_mode != PlaybackMode.local ||
          !_localOperations.isCurrent(generation) ||
          intentRevision != _playbackIntentRevision ||
          _localPlayerController.isLoading ||
          _player.playing ||
          _player.processingState == ProcessingState.loading ||
          _player.processingState == ProcessingState.buffering ||
          _player.processingState == ProcessingState.completed) {
        return;
      }

      // A delayed false event commonly belongs to a source replacement. Only
      // a stable engine pause is allowed to update the UI intent (for example,
      // when playback was paused from the Android media notification).
      _setLocalIntent(false);
    });
  }

  Future<_PlaybackStart?> _applyLocalIntent(
    int generation, {
    bool confirmStart = false,
  }) async {
    if (!_localOperations.isCurrent(generation) ||
        _mode != PlaybackMode.local ||
        _localPlayerController.isLoading) {
      return null;
    }

    if (!_desiredLocalPlayback) {
      await _player.pause();
      return null;
    }

    if (_player.processingState == ProcessingState.completed) {
      await _player.seek(Duration.zero);
    }
    await _audioSession?.setActive(true);
    if (!_localOperations.isCurrent(generation) ||
        !_desiredLocalPlayback ||
        _mode != PlaybackMode.local) {
      return null;
    }
    void handlePlaybackError() {
      if (_localOperations.isCurrent(generation) &&
          _mode == PlaybackMode.local) {
        _setLocalIntent(false);
        _localPlayerController.updateLoadingState(false);
        _localPlayerController.updatePlayingState(false);
        unawaited(_player.pause());
      }
    }

    if (confirmStart) {
      final Future<void> confirmation = startPlaybackWithConfirmation(
        _player.play,
        positionStream: _player.positionStream,
        errorStream: _player.errorStream,
        initialPosition: _player.position,
        isStillExpected: () =>
            _localOperations.isCurrent(generation) &&
            _mode == PlaybackMode.local &&
            _desiredLocalPlayback,
        onError: (Object error, StackTrace stackTrace) {
          debugLog(() => '[AudioPlayerService] Playback start error: $error');
          handlePlaybackError();
        },
      );
      return (confirmed: confirmation);
    }

    _startPlayback(onError: handlePlaybackError);
    return null;
  }

  void _startPlayback({VoidCallback? onError}) {
    detachPlaybackFuture(
      _player.play(),
      onError: (Object error, StackTrace stackTrace) {
        debugLog(() => '[AudioPlayerService] Playback error: $error');
        onError?.call();
      },
    );
  }

  Future<void> seek(Duration position) async {
    await _player.seek(position);
  }

  Future<void> stop({bool clearLocalState = true}) async {
    _queueNavigationRevision += 1;
    if (_mode == PlaybackMode.room) {
      await _player.stop();
      return;
    }

    final int generation = _localOperations.supersede();
    _playbackIntentRevision += 1;
    _desiredLocalPlayback = false;
    _prefetch?.reset();
    _lastPrefetchTrackId = null;
    _lastPrefetchPosition = null;
    _localPlayerController.updatePlaybackIntent(false);
    _localPlayerController.updatePlayingState(false);
    await _localOperations.enqueue(generation, () async {
      await _player.stop();
      await _audioSession?.setActive(false);
      if (clearLocalState) {
        _localPlayerController.clear();
        _setRoomPlaybackSuppressed(false);
        _mode = PlaybackMode.idle;
      }
    }, onTimeout: _stopPlayerAfterOperationTimeout);
  }

  /// Whether direct SoundCloud streams must go through the user's proxy.
  /// Wired by main.dart to the proxy settings; tests leave it off.
  static bool Function() catalogStreamProxied = () => false;

  /// Audio source for a catalog stream URL.
  ///
  /// With the proxy active for tracks, a direct SoundCloud progressive stream
  /// is served to the player through [ProxiedStreamAudioSource] so playback
  /// takes the same route as search and covers — the platform player's own
  /// HTTP stack knows nothing about the proxy. Everything else (managed server
  /// copies, signed relay URLs, HLS playlists) keeps the direct source.
  @visibleForTesting
  static AudioSource catalogAudioSource(String url, {required MediaItem tag}) {
    final Uri uri = Uri.parse(url);
    if (catalogStreamProxied() && shouldProxyStreamUrl(uri)) {
      return ProxiedStreamAudioSource(
        uri,
        clientFactory: soundCloudHttpClientFactory,
        tag: tag,
      );
    }
    return AudioSource.uri(uri, tag: tag);
  }

  AudioSource _localAudioSource(String filePath) {
    return AudioSource.uri(
      Uri.file(filePath),
      tag: MediaItem(
        id: _localPlayerController.currentTrackId ?? 'resonanse-local-track',
        title: _localPlayerController.currentTitle ?? 'Неизвестный трек',
        artist: _localPlayerController.currentArtist,
        album: _localPlayerController.currentAlbum,
      ),
    );
  }

  /// Loads a remote source with a hard deadline.
  ///
  /// A stalled network load (dead CDN link, VPN black hole, half-open socket)
  /// can keep `setAudioSource` pending forever — and the serialized queue then
  /// blocks every later command, including local files. On timeout the player
  /// is stopped so the abandoned load cannot silently start playing later, and
  /// a normal error surfaces exactly like any other failed track.
  static const Duration _networkLoadTimeout = Duration(seconds: 20);

  Future<void> _loadNetworkAudioSource(AudioSource source) async {
    try {
      await _player.setAudioSource(source).timeout(_networkLoadTimeout);
    } on TimeoutException {
      try {
        await _player.stop().timeout(const Duration(seconds: 3));
      } catch (_) {
        // A player that refuses to stop is still failed-and-forgotten; the
        // next queued command replaces the source anyway.
      }
      throw TimeoutException(
        'Загрузка трека не завершилась — проверьте подключение',
        _networkLoadTimeout,
      );
    }
  }

  Future<bool> skipToNext({
    int? onlyIfGeneration,
    int? navigationRevision,
  }) async {
    final int expectedGeneration =
        onlyIfGeneration ?? _localOperations.generation;
    if (!_localOperations.isCurrent(expectedGeneration)) {
      return false;
    }
    if (_libraryController == null) {
      debugLog(() => '[AudioPlayerService] LibraryController not set');
      return false;
    }

    final int activeNavigationRevision =
        navigationRevision ?? ++_queueNavigationRevision;
    if (activeNavigationRevision != _queueNavigationRevision) return false;
    return playNextAvailableQueueTrack<Track>(
      maxAttempts: _libraryController!.currentPlaylist.length,
      canContinue: () =>
          activeNavigationRevision == _queueNavigationRevision &&
          (onlyIfGeneration == null ||
              _localOperations.isCurrent(expectedGeneration)),
      nextTrack: _libraryController!.getNextTrack,
      playTrack: (Track nextTrack) async {
        if (nextTrack.catalogId != null) {
          await _playRememberedTrack(nextTrack, activeNavigationRevision);
        } else {
          if (!await File(nextTrack.filePath).exists()) {
            throw FileSystemException(
              'Missing next track file',
              nextTrack.filePath,
            );
          }
          await _playLocalTrack(
            trackId: nextTrack.id,
            filePath: nextTrack.filePath,
            title: nextTrack.title,
            artist: nextTrack.artist,
            album: nextTrack.album,
            artworkPath: nextTrack.artworkPath,
            navigationRevision: activeNavigationRevision,
          );
        }
        if (activeNavigationRevision != _queueNavigationRevision) {
          throw const _PlaybackNavigationSuperseded();
        }
        await _libraryController?.markAsPlayed(nextTrack.id);
      },
      onError: (Track nextTrack, Object error, StackTrace stackTrace) async {
        if (error is _PlaybackNavigationSuperseded) return false;
        debugLog(
          () =>
              '[AudioPlayerService] Skipping unavailable next track '
              '${nextTrack.id}: $error',
        );
        await ErrorLogService.record(
          'AudioPlayerService.skipToNext',
          error,
          stackTrace,
        );
        return activeNavigationRevision == _queueNavigationRevision;
      },
    );
  }

  Future<void> skipToPrevious() async {
    final Duration currentPosition = _player.position;
    final DateTime now = DateTime.now();
    final int navigationRevision = ++_queueNavigationRevision;

    // Если прошло больше 3 секунд И последнее нажатие было давно (>1 сек назад),
    // перематываем на начало текущего трека
    if (currentPosition.inSeconds > 3 &&
        (_lastPreviousPress == null ||
            now.difference(_lastPreviousPress!).inMilliseconds > 1000)) {
      _lastPreviousPress = now;
      await _player.seek(Duration.zero);
      return;
    }

    // Иначе переключаемся на предыдущий трек
    _lastPreviousPress = now;

    if (_libraryController == null) {
      debugLog(() => '[AudioPlayerService] LibraryController not set');
      return;
    }

    await playNextAvailableQueueTrack<Track>(
      maxAttempts: _libraryController!.currentPlaylist.length,
      canContinue: () => navigationRevision == _queueNavigationRevision,
      nextTrack: _libraryController!.getPreviousTrack,
      playTrack: (Track previousTrack) async {
        if (previousTrack.catalogId != null) {
          await _playRememberedTrack(previousTrack, navigationRevision);
        } else {
          if (!await File(previousTrack.filePath).exists()) {
            throw FileSystemException(
              'Missing previous track file',
              previousTrack.filePath,
            );
          }
          await _playLocalTrack(
            trackId: previousTrack.id,
            filePath: previousTrack.filePath,
            title: previousTrack.title,
            artist: previousTrack.artist,
            album: previousTrack.album,
            artworkPath: previousTrack.artworkPath,
            navigationRevision: navigationRevision,
          );
        }
        if (navigationRevision != _queueNavigationRevision) {
          throw const _PlaybackNavigationSuperseded();
        }
        await _libraryController?.markAsPlayed(previousTrack.id);
      },
      onError:
          (Track previousTrack, Object error, StackTrace stackTrace) async {
            if (error is _PlaybackNavigationSuperseded) return false;
            debugLog(
              () =>
                  '[AudioPlayerService] Skipping unavailable previous track '
                  '${previousTrack.id}: $error',
            );
            await ErrorLogService.record(
              'AudioPlayerService.skipToPrevious',
              error,
              stackTrace,
            );
            return navigationRevision == _queueNavigationRevision;
          },
    );
  }

  Future<void> dispose() async {
    final Future<void>? pending = _initializationFuture;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {
        return;
      }
    }
    if (!_initialized) return;
    _engineStateReconcileTimer?.cancel();
    for (final StreamSubscription<dynamic> subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _player.dispose();
    _audioSession = null;
    _initialized = false;
  }
}
