import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';

import '../../features/library/library_controller.dart';
import '../../features/library/models/track.dart';
import 'local_player_controller.dart';

enum PlaybackMode { idle, local, room }

/// Единый сервис для управления аудио воспроизведением
/// Управляет как локальным воспроизведением, так и синхронизированным (комнаты)
class AudioPlayerService {
  AudioPlayerService._();

  static final AudioPlayerService instance = AudioPlayerService._();

  late final AudioPlayer _player;
  late final LocalPlayerController _localPlayerController;
  LibraryController? _libraryController;
  DateTime? _lastPreviousPress;
  PlaybackMode _mode = PlaybackMode.idle;

  AudioPlayer get player => _player;
  LocalPlayerController get localPlayer => _localPlayerController;
  PlaybackMode get mode => _mode;

  void enterRoomMode() {
    _mode = PlaybackMode.room;
  }

  void leaveRoomMode() {
    if (_mode == PlaybackMode.room) {
      _mode = _localPlayerController.hasTrack ? PlaybackMode.local : PlaybackMode.idle;
    }
  }

  void setLibraryController(LibraryController controller) {
    _libraryController = controller;
  }

  Future<void> initialize() async {
    _player = AudioPlayer();
    _localPlayerController = LocalPlayerController();

    // Подписываемся на изменения состояния плеера
    _player.positionStream.listen((Duration position) {
      _localPlayerController.updatePosition(position);
    });

    _player.durationStream.listen((Duration? duration) {
      if (duration != null) {
        _localPlayerController.updateDuration(duration);
      }
    });

    _player.playingStream.listen((bool playing) {
      _localPlayerController.updatePlayingState(playing);
    });

    // Подписываемся на завершение трека для автоматического переключения
    _player.playerStateStream.listen((PlayerState state) {
      // Автопереход разрешён только для локального режима.
      // В комнатах окончание трека должен обрабатывать лидер/сервер, иначе локальная библиотека
      // может внезапно переключиться поверх синхронного прослушивания.
      if (state.processingState == ProcessingState.completed && _mode == PlaybackMode.local) {
        debugPrint('[AudioPlayerService] Local track completed, switching to next');
        skipToNext();
      }
    });
  }

  /// Воспроизвести локальный трек
  Future<void> playLocalTrack({
    required String trackId,
    required String filePath,
    required String title,
    required String artist,
    String? album,
    String? artworkPath,
  }) async {
    try {
      _mode = PlaybackMode.local;
      // Сначала устанавливаем информацию о треке
      _localPlayerController.setTrack(
        trackId: trackId,
        title: title,
        artist: artist,
        album: album,
        artworkPath: artworkPath,
      );

      final AudioSource source = AudioSource.uri(
        Uri.file(filePath),
        tag: MediaItem(
          id: trackId,
          title: title,
          artist: artist,
          album: album,
        ),
      );

      await _player.setAudioSource(source);
      await _player.play();
    } catch (e) {
      debugPrint('[AudioPlayerService] Error playing track: $e');
      rethrow;
    }
  }

  /// Воспроизвести трек из URL (для комнат)
  Future<void> playUrl(String url) async {
    try {
      _mode = PlaybackMode.room;
      await _player.setUrl(url);
      await _player.play();
    } catch (e) {
      debugPrint('[AudioPlayerService] Error playing URL: $e');
      rethrow;
    }
  }

  Future<void> pause() async {
    await _player.pause();
  }

  Future<void> play() async {
    await _player.play();
  }

  Future<void> seek(Duration position) async {
    await _player.seek(position);
  }

  Future<void> stop({bool clearLocalState = true}) async {
    await _player.stop();
    if (clearLocalState) {
      _localPlayerController.clear();
      _mode = PlaybackMode.idle;
    }
  }

  Future<void> skipToNext() async {
    if (_libraryController == null) {
      debugPrint('[AudioPlayerService] LibraryController not set');
      return;
    }

    for (int attempts = 0; attempts < _libraryController!.currentPlaylist.length; attempts++) {
      final Track? nextTrack = _libraryController!.getNextTrack();
      if (nextTrack == null) return;
      if (!await File(nextTrack.filePath).exists()) {
        debugPrint('[AudioPlayerService] Missing next track file: ${nextTrack.filePath}');
        continue;
      }
      await playLocalTrack(
        trackId: nextTrack.id,
        filePath: nextTrack.filePath,
        title: nextTrack.title,
        artist: nextTrack.artist,
        album: nextTrack.album,
        artworkPath: nextTrack.artworkPath,
      );
      return;
    }
  }

  Future<void> skipToPrevious() async {
    final Duration currentPosition = _player.position;
    final DateTime now = DateTime.now();

    // Если прошло больше 3 секунд И последнее нажатие было давно (>1 сек назад),
    // перематываем на начало текущего трека
    if (currentPosition.inSeconds > 3 &&
        (_lastPreviousPress == null || now.difference(_lastPreviousPress!).inMilliseconds > 1000)) {
      _lastPreviousPress = now;
      await _player.seek(Duration.zero);
      return;
    }

    // Иначе переключаемся на предыдущий трек
    _lastPreviousPress = now;

    if (_libraryController == null) {
      debugPrint('[AudioPlayerService] LibraryController not set');
      return;
    }

    for (int attempts = 0; attempts < _libraryController!.currentPlaylist.length; attempts++) {
      final Track? previousTrack = _libraryController!.getPreviousTrack();
      if (previousTrack == null) return;
      if (!await File(previousTrack.filePath).exists()) {
        debugPrint('[AudioPlayerService] Missing previous track file: ${previousTrack.filePath}');
        continue;
      }
      await playLocalTrack(
        trackId: previousTrack.id,
        filePath: previousTrack.filePath,
        title: previousTrack.title,
        artist: previousTrack.artist,
        album: previousTrack.album,
        artworkPath: previousTrack.artworkPath,
      );
      return;
    }
  }

  void dispose() {
    _player.dispose();
  }
}
