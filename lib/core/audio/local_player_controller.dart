import 'package:flutter/foundation.dart';

typedef LocalPlaybackProgress = ({Duration position, Duration duration});

class LocalPlayerController extends ChangeNotifier {
  String? _currentTrackId;
  String? _currentTitle;
  String? _currentArtist;
  String? _currentAlbum;
  String? _currentArtworkPath;
  String? _currentFilePath;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isPlaying = false;
  bool _playWhenReady = false;
  bool _isLoading = false;
  final ValueNotifier<LocalPlaybackProgress> _playbackProgress =
      ValueNotifier<LocalPlaybackProgress>((
        position: Duration.zero,
        duration: Duration.zero,
      ));

  String? get currentTrackId => _currentTrackId;
  String? get currentTitle => _currentTitle;
  String? get currentArtist => _currentArtist;
  String? get currentAlbum => _currentAlbum;
  String? get currentArtworkPath => _currentArtworkPath;
  String? get currentFilePath => _currentFilePath;
  Duration get position => _position;
  Duration get duration => _duration;
  ValueListenable<LocalPlaybackProgress> get playbackProgress =>
      _playbackProgress;

  /// Actual state reported by the audio engine.
  bool get isPlaying => _isPlaying;

  /// Latest play/pause intent chosen by the user.
  bool get playWhenReady => _playWhenReady;
  bool get isLoading => _isLoading;
  bool get isAudiblyPlaying => _isPlaying && !_isLoading;
  bool get hasTrack => _currentTrackId != null;

  /// Stable playback intent for visuals and other state that must survive the
  /// brief engine pause while one audio source is replaced with another.
  bool get hasPlaybackIntent => hasTrack && _playWhenReady;

  void setTrack({
    required String trackId,
    required String title,
    required String artist,
    String? album,
    String? artworkPath,
    String? filePath,
    bool playWhenReady = false,
    bool isLoading = false,
  }) {
    _currentTrackId = trackId;
    _currentTitle = title;
    _currentArtist = artist;
    _currentAlbum = album;
    _currentArtworkPath = artworkPath;
    _currentFilePath = filePath;
    _position = Duration.zero;
    _duration = Duration.zero;
    _isPlaying = false;
    _playWhenReady = playWhenReady;
    _isLoading = isLoading;
    _publishPlaybackProgress();
    notifyListeners();
  }

  void updatePosition(Duration position) {
    if (_position == position) return;
    _position = position;
    _publishPlaybackProgress();
  }

  void updateDuration(Duration? duration) {
    final Duration nextDuration = duration ?? Duration.zero;
    if (_duration == nextDuration) return;
    _duration = nextDuration;
    _publishPlaybackProgress();
  }

  void updatePlayingState(bool isPlaying) {
    if (_isPlaying == isPlaying) return;
    _isPlaying = isPlaying;
    notifyListeners();
  }

  void updatePlaybackIntent(bool playWhenReady) {
    if (_playWhenReady == playWhenReady) return;
    _playWhenReady = playWhenReady;
    notifyListeners();
  }

  void updateLoadingState(bool isLoading) {
    if (_isLoading == isLoading) return;
    _isLoading = isLoading;
    notifyListeners();
  }

  void updateArtworkPath(String? artworkPath, {required String trackId}) {
    if (_currentTrackId != trackId || _currentArtworkPath == artworkPath) {
      return;
    }
    _currentArtworkPath = artworkPath;
    notifyListeners();
  }

  void clear() {
    _currentTrackId = null;
    _currentTitle = null;
    _currentArtist = null;
    _currentAlbum = null;
    _currentArtworkPath = null;
    _currentFilePath = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    _isPlaying = false;
    _playWhenReady = false;
    _isLoading = false;
    _publishPlaybackProgress();
    notifyListeners();
  }

  void _publishPlaybackProgress() {
    _playbackProgress.value = (position: _position, duration: _duration);
  }

  @override
  void dispose() {
    _playbackProgress.dispose();
    super.dispose();
  }
}
