import 'package:flutter/foundation.dart';

class LocalPlayerController extends ChangeNotifier {
  String? _currentTrackId;
  String? _currentTitle;
  String? _currentArtist;
  String? _currentAlbum;
  String? _currentArtworkPath;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isPlaying = false;

  String? get currentTrackId => _currentTrackId;
  String? get currentTitle => _currentTitle;
  String? get currentArtist => _currentArtist;
  String? get currentAlbum => _currentAlbum;
  String? get currentArtworkPath => _currentArtworkPath;
  Duration get position => _position;
  Duration get duration => _duration;
  bool get isPlaying => _isPlaying;
  bool get hasTrack => _currentTrackId != null;

  void setTrack({
    required String trackId,
    required String title,
    required String artist,
    String? album,
    String? artworkPath,
  }) {
    _currentTrackId = trackId;
    _currentTitle = title;
    _currentArtist = artist;
    _currentAlbum = album;
    _currentArtworkPath = artworkPath;
    _position = Duration.zero;
    _duration = Duration.zero;
    _isPlaying = false;
    notifyListeners();
  }

  void updatePosition(Duration position) {
    _position = position;
    notifyListeners();
  }

  void updateDuration(Duration? duration) {
    _duration = duration ?? Duration.zero;
    notifyListeners();
  }

  void updatePlayingState(bool isPlaying) {
    _isPlaying = isPlaying;
    notifyListeners();
  }

  void clear() {
    _currentTrackId = null;
    _currentTitle = null;
    _currentArtist = null;
    _currentAlbum = null;
    _currentArtworkPath = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    _isPlaying = false;
    notifyListeners();
  }
}
