import 'dart:convert';
import 'dart:io';

import 'package:metadata_god/metadata_god.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models/track.dart';

class LibraryController extends ChangeNotifier {
  List<Track> _tracks = <Track>[];
  List<Playlist> _playlists = <Playlist>[];
  String _searchQuery = '';
  bool _isLoading = false;

  // Текущий плейлист и индекс трека
  List<Track> _currentPlaylist = <Track>[];
  int _currentTrackIndex = -1;

  List<Track> get tracks => _tracks;
  List<Playlist> get playlists => _playlists;
  String get searchQuery => _searchQuery;
  bool get isLoading => _isLoading;
  List<Track> get currentPlaylist => _currentPlaylist;
  int get currentTrackIndex => _currentTrackIndex;

  Track? get currentTrack => _currentTrackIndex >= 0 && _currentTrackIndex < _currentPlaylist.length
      ? _currentPlaylist[_currentTrackIndex]
      : null;

  bool get hasNext => _currentTrackIndex < _currentPlaylist.length - 1;
  bool get hasPrevious => _currentTrackIndex > 0;

  List<Track> get likedTracks => _tracks.where((Track t) => t.isLiked).toList();
  List<Track> get recentlyPlayed {
    final List<Track> recent = _tracks.where((Track t) => t.lastPlayed != null).toList();
    recent.sort((Track a, Track b) {
      final DateTime? aTime = a.lastPlayed;
      final DateTime? bTime = b.lastPlayed;
      if (aTime == null || bTime == null) return 0;
      return bTime.compareTo(aTime);
    });
    return recent.take(20).toList();
  }

  List<Track> get filteredTracks {
    if (_searchQuery.isEmpty) return _tracks;
    final String query = _searchQuery.toLowerCase();
    return _tracks.where((Track t) {
      return t.title.toLowerCase().contains(query) ||
          t.artist.toLowerCase().contains(query) ||
          (t.album?.toLowerCase().contains(query) ?? false);
    }).toList();
  }

  Future<void> initialize() async {
    await _loadFromStorage();
  }

  Future<bool> requestPermissions() async {
    if (Platform.isAndroid) {
      final PermissionStatus status = await Permission.audio.request();
      return status.isGranted;
    }
    return true;
  }

  Future<void> scanLocalMusic() async {
    _isLoading = true;
    notifyListeners();

    try {
      final bool hasPermission = await requestPermissions();

      if (!hasPermission) {
        debugPrint('[LibraryController] Permission denied');
        _isLoading = false;
        notifyListeners();
        return;
      }

      // Получаем директорию для сохранения обложек
      final Directory appDir = await getApplicationDocumentsDirectory();
      final Directory artworkDir = Directory('${appDir.path}/artworks');
      if (!artworkDir.existsSync()) {
        artworkDir.createSync(recursive: true);
      }

      // Сканируем папки в порядке приоритета (Music > Download > Downloads > DCIM)
      final List<String> musicPaths = <String>[
        '/storage/emulated/0/Music',
        '/storage/emulated/0/Download',
        '/storage/emulated/0/Downloads',
        '/storage/emulated/0/DCIM',
      ];

      // Временный Map для отслеживания уникальных треков по содержимому
      final Map<String, Track> uniqueTracks = <String, Track>{};

      for (final String path in musicPaths) {
        final Directory musicDir = Directory(path);

        if (!musicDir.existsSync()) continue;

        final List<FileSystemEntity> files = musicDir.listSync(recursive: true);

        for (final FileSystemEntity entity in files) {
          if (entity is File) {
            final String ext = entity.path.split('.').last.toLowerCase();
            if (<String>['mp3', 'wav', 'ogg', 'm4a', 'flac'].contains(ext)) {
              try {
                // Создаём уникальный ключ на основе размера файла и имени
                final int fileSize = entity.lengthSync();
                final String fileName = _getFileNameWithoutExtension(entity.path);
                final String uniqueKey = '$fileName-$fileSize';

                // Если трек с таким ключом уже есть, пропускаем (приоритет у первой найденной папки)
                if (uniqueTracks.containsKey(uniqueKey)) {
                  continue;
                }

                final String id = entity.path.hashCode.toString();

                // Извлекаем метаданные
                String title = fileName;
                String artist = 'Неизвестный исполнитель';
                String? album;
                String? artworkPath;

                try {
                  final Metadata metadata = await MetadataGod.readMetadata(file: entity.path);

                  title = metadata.title?.isNotEmpty == true ? metadata.title! : fileName;
                  artist = metadata.artist?.isNotEmpty == true
                      ? metadata.artist!
                      : 'Неизвестный исполнитель';
                  album = metadata.album;

                  // Извлекаем обложку
                  final Picture? picture = metadata.picture;
                  if (picture != null && picture.data.isNotEmpty) {
                    final String artworkFileName = '$id.jpg';
                    final File artworkFile = File('${artworkDir.path}/$artworkFileName');
                    await artworkFile.writeAsBytes(picture.data);
                    artworkPath = artworkFile.path;
                    debugPrint('[LibraryController] Saved artwork for $title: $artworkPath (${picture.data.length} bytes)');
                  } else {
                    debugPrint('[LibraryController] No artwork found for $title');
                  }
                } catch (e) {
                  debugPrint('[LibraryController] Error reading metadata: $e');
                  // Если не удалось прочитать метаданные, используем парсинг имени файла
                  final List<String> parts = fileName.split(' - ');
                  if (parts.length > 1) {
                    artist = parts[0];
                    title = parts[1];
                  }
                }

                final Track track = Track(
                  id: id,
                  title: title,
                  artist: artist,
                  album: album,
                  filePath: entity.path,
                  artworkPath: artworkPath,
                );

                uniqueTracks[uniqueKey] = track;
              } catch (e) {
                debugPrint('[LibraryController] Error processing file: $e');
              }
            }
          }
        }
      }

      // Заменяем список треков на уникальные
      _tracks = uniqueTracks.values.toList();
      debugPrint('[LibraryController] Scan complete: ${_tracks.length} tracks found');
      await _saveToStorage();
    } catch (e) {
      debugPrint('[LibraryController] Error scanning music: $e');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    notifyListeners();
  }

  void toggleLike(String trackId) {
    final Track? track = _tracks.cast<Track?>().firstWhere(
          (Track? t) => t?.id == trackId,
          orElse: () => null,
        );
    if (track != null) {
      track.isLiked = !track.isLiked;
      _saveToStorage();
      notifyListeners();
    }
  }

  void markAsPlayed(String trackId) {
    final Track? track = _tracks.cast<Track?>().firstWhere(
          (Track? t) => t?.id == trackId,
          orElse: () => null,
        );
    if (track != null) {
      track.lastPlayed = DateTime.now();
      _saveToStorage();
      notifyListeners();
    }
  }

  // Установить текущий плейлист и трек
  void setCurrentPlaylist(List<Track> playlist, String trackId) {
    _currentPlaylist = playlist;
    _currentTrackIndex = playlist.indexWhere((Track t) => t.id == trackId);
    notifyListeners();
  }

  // Получить следующий трек
  Track? getNextTrack() {
    if (_currentPlaylist.isEmpty) return null;

    // Если это последний трек, начинаем с начала
    if (_currentTrackIndex >= _currentPlaylist.length - 1) {
      _currentTrackIndex = 0;
    } else {
      _currentTrackIndex++;
    }

    notifyListeners();
    return currentTrack;
  }

  // Получить предыдущий трек
  Track? getPreviousTrack() {
    if (_currentPlaylist.isEmpty) return null;

    // Если это первый трек, переходим к последнему
    if (_currentTrackIndex <= 0) {
      _currentTrackIndex = _currentPlaylist.length - 1;
    } else {
      _currentTrackIndex--;
    }

    notifyListeners();
    return currentTrack;
  }

  // Очистить текущий плейлист
  void clearCurrentPlaylist() {
    _currentPlaylist = <Track>[];
    _currentTrackIndex = -1;
    notifyListeners();
  }

  Future<void> createPlaylist(String name) async {
    final Playlist playlist = Playlist(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      name: name,
      trackIds: <String>[],
    );
    _playlists.add(playlist);
    await _saveToStorage();
    notifyListeners();
  }

  Future<void> addToPlaylist(String playlistId, String trackId) async {
    final Playlist? playlist = _playlists.cast<Playlist?>().firstWhere(
          (Playlist? p) => p?.id == playlistId,
          orElse: () => null,
        );
    if (playlist != null && !playlist.trackIds.contains(trackId)) {
      playlist.trackIds.add(trackId);
      await _saveToStorage();
      notifyListeners();
    }
  }

  String _getFileNameWithoutExtension(String path) {
    final String fileName = path.split('/').last;
    return fileName.substring(0, fileName.lastIndexOf('.'));
  }

  Future<void> _loadFromStorage() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String? tracksJson = prefs.getString('library_tracks');
      final String? playlistsJson = prefs.getString('library_playlists');

      if (tracksJson != null) {
        final List<dynamic> decoded = jsonDecode(tracksJson) as List<dynamic>;
        _tracks = decoded.map((dynamic e) => Track.fromJson(e as Map<String, dynamic>)).toList();
        debugPrint('[LibraryController] Loaded ${_tracks.length} tracks from storage');

        // Проверяем первые 3 трека на наличие обложек
        for (int i = 0; i < _tracks.length && i < 3; i++) {
          final Track track = _tracks[i];
          debugPrint('[LibraryController] Track: ${track.title}, artworkPath: ${track.artworkPath}');
          if (track.artworkPath != null) {
            final bool exists = File(track.artworkPath!).existsSync();
            debugPrint('[LibraryController] Artwork file exists: $exists');
          }
        }
      }

      if (playlistsJson != null) {
        final List<dynamic> decoded = jsonDecode(playlistsJson) as List<dynamic>;
        _playlists = decoded.map((dynamic e) => Playlist.fromJson(e as Map<String, dynamic>)).toList();
      }

      notifyListeners();
    } catch (e) {
      debugPrint('[LibraryController] Error loading from storage: $e');
    }
  }

  Future<void> _saveToStorage() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString('library_tracks', jsonEncode(_tracks.map((Track t) => t.toJson()).toList()));
      await prefs.setString('library_playlists', jsonEncode(_playlists.map((Playlist p) => p.toJson()).toList()));
    } catch (e) {
      debugPrint('[LibraryController] Error saving to storage: $e');
    }
  }
}
