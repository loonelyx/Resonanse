import 'dart:convert';
import 'dart:io';

import 'package:metadata_god/metadata_god.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/utils/error_log_service.dart';
import 'models/track.dart';

class LibraryController extends ChangeNotifier {
  static const String _librarySnapshotKey = 'library_snapshot_v1';
  static const String _libraryBackupKey = 'library_snapshot_v1_backup';
  List<Track> _tracks = <Track>[];
  List<Playlist> _playlists = <Playlist>[];
  String _searchQuery = '';
  bool _isLoading = false;
  String? _lastError;
  String? _scanProgressMessage;
  int _scanRunId = 0;
  bool _isScanCancelled = false;
  Future<void> _saveQueue = Future<void>.value();

  // Текущий плейлист и индекс трека
  List<Track> _currentPlaylist = <Track>[];
  int _currentTrackIndex = -1;

  List<Track> get tracks => _tracks;
  List<Playlist> get playlists => _playlists;
  String get searchQuery => _searchQuery;
  bool get isLoading => _isLoading;
  String? get lastError => _lastError;
  String? get scanProgressMessage => _scanProgressMessage;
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
      // Android 13+ (API 33): READ_MEDIA_AUDIO
      // Android 10-12 (API 29-32): READ_EXTERNAL_STORAGE
      final PermissionStatus audioStatus = await Permission.audio.request();
      if (!audioStatus.isGranted && !audioStatus.isLimited) {
        return false;
      }
      return audioStatus.isGranted || audioStatus.isLimited;
    }
    return true;
  }

  static const int _maxAudioFilesPerScan = 5000;
  static const int _progressNotifyEveryFiles = 25;

  static const Set<String> _supportedExtensions = <String>{
    'mp3',
    'wav',
    'ogg',
    'm4a',
    'flac',
  };

  /// Возвращает платформенно-зависимые пути для сканирования музыки.
  /// Android — стандартные директории, iOS — документы/Downloads,
  /// десктоп — домашняя музыкальная папка.
  static List<String> _platformMusicPaths() {
    if (Platform.isAndroid) {
      return <String>[
        '/storage/emulated/0/Music',
        '/storage/emulated/0/Download',
        '/storage/emulated/0/Downloads',
        '/storage/emulated/0/DCIM',
        '/storage/emulated/0/Alarms',
        '/storage/emulated/0/Notifications',
        '/storage/emulated/0/Ringtones',
      ];
    }
    if (Platform.isIOS) {
      // iOS: песочница приложения, пользователь может импортировать через file_selector.
      // App Documents — единственное место, куда можно положить музыку без iTunes.
      return <String>[
        '${Platform.environment['HOME'] ?? ''}/Documents',
        '${Platform.environment['HOME'] ?? ''}/Downloads',
      ];
    }
    // Desktop: Windows / macOS / Linux
    final String home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '';
    return <String>[
      if (home.isNotEmpty) '$home/Music',
      if (home.isNotEmpty) '$home/Downloads',
      if (home.isNotEmpty) '$home/Desktop',
    ];
  }

  String _stableTrackId(String path, int size, DateTime modified) {
    final String raw = '$path|$size|${modified.millisecondsSinceEpoch}';
    return base64Url.encode(utf8.encode(raw)).replaceAll('=', '');
  }

  bool _isSupportedAudioFile(File file) {
    final int dotIndex = file.path.lastIndexOf('.');
    if (dotIndex < 0 || dotIndex == file.path.length - 1) return false;
    final String ext = file.path.substring(dotIndex + 1).toLowerCase();
    return _supportedExtensions.contains(ext);
  }

  void cancelScan() {
    if (!_isLoading) return;
    _isScanCancelled = true;
    _lastError = 'Сканирование остановлено';
    _scanProgressMessage = 'Останавливаем сканирование...';
    notifyListeners();
  }

  Future<void> scanLocalMusic() async {
    if (_isLoading) return;

    final int scanId = ++_scanRunId;
    _isLoading = true;
    _isScanCancelled = false;
    _lastError = null;
    _scanProgressMessage = 'Подготовка к сканированию...';
    notifyListeners();

    try {
      final bool hasPermission = await requestPermissions();

      if (!hasPermission) {
        _lastError = 'Нет разрешения на чтение аудио';
        _scanProgressMessage = null;
        debugPrint('[LibraryController] Permission denied');
        return;
      }

      final Directory appDir = await getApplicationDocumentsDirectory();
      final Directory artworkDir = Directory('${appDir.path}/artworks');
      if (!await artworkDir.exists()) {
        await artworkDir.create(recursive: true);
      }

      final Map<String, Track> existingById = <String, Track>{
        for (final Track track in _tracks) track.id: track,
      };
      final Map<String, Track> uniqueTracks = <String, Track>{};
      int traversalErrors = 0;
      int metadataErrors = 0;
      int scannedFiles = 0;
      int foundAudioFiles = 0;
      bool reachedLimit = false;
      bool shouldStop = false;

      final List<String> musicPaths = _platformMusicPaths();
      for (final String path in musicPaths) {
        if (_isScanCancelled || scanId != _scanRunId || shouldStop) break;
        _scanProgressMessage = 'Проверяем ${path.split('/').last}...';
        notifyListeners();
        final Directory musicDir = Directory(path);
        try {
          if (!await musicDir.exists()) continue;
        } catch (e, stackTrace) {
          traversalErrors++;
          await ErrorLogService.record('LibraryController.exists:$path', e, stackTrace);
          continue;
        }

        Stream<FileSystemEntity> entities;
        try {
          entities = musicDir.list(recursive: true, followLinks: false);
        } catch (e, stackTrace) {
          traversalErrors++;
          await ErrorLogService.record('LibraryController.list:$path', e, stackTrace);
          continue;
        }

        await for (final FileSystemEntity entity in entities.handleError((Object error, StackTrace stackTrace) async {
          traversalErrors++;
          await ErrorLogService.record('LibraryController.scanStream:$path', error, stackTrace);
        })) {
          if (_isScanCancelled || scanId != _scanRunId) {
            shouldStop = true;
            break;
          }
          if (entity is! File || !_isSupportedAudioFile(entity)) continue;

          scannedFiles++;
          if (scannedFiles % _progressNotifyEveryFiles == 0) {
            _scanProgressMessage = 'Найдено $foundAudioFiles треков • проверено $scannedFiles файлов';
            notifyListeners();
          }

          if (scannedFiles > _maxAudioFilesPerScan) {
            reachedLimit = true;
            shouldStop = true;
            break;
          }

          try {
            final FileStat stat = await entity.stat();
            final int fileSize = stat.size;
            if (fileSize <= 0) continue;

            final String fileName = _getFileNameWithoutExtension(entity.path);
            final String id = _stableTrackId(entity.path, fileSize, stat.modified);
            final String uniqueKey = '${entity.path.toLowerCase()}-$fileSize';

            if (uniqueTracks.containsKey(uniqueKey)) continue;
            foundAudioFiles++;

            String title = fileName;
            String artist = 'Неизвестный исполнитель';
            String? album;
            String? artworkPath;

            try {
              final Metadata metadata = await MetadataGod.readMetadata(
                file: entity.path,
              ).timeout(const Duration(seconds: 8));
              title = metadata.title?.isNotEmpty == true ? metadata.title! : fileName;
              artist = metadata.artist?.isNotEmpty == true
                  ? metadata.artist!
                  : 'Неизвестный исполнитель';
              album = metadata.album;

              final Picture? picture = metadata.picture;
              if (picture != null && picture.data.isNotEmpty) {
                final File artworkFile = File('${artworkDir.path}/$id.jpg');
                if (!await artworkFile.exists()) {
                  await artworkFile.writeAsBytes(picture.data, flush: false);
                }
                artworkPath = artworkFile.path;
              }
            } catch (e, stackTrace) {
              metadataErrors++;
              await ErrorLogService.record('LibraryController.metadata', e, stackTrace);
              final List<String> parts = fileName.split(' - ');
              if (parts.length > 1) {
                artist = parts.first.trim();
                title = parts.sublist(1).join(' - ').trim();
              }
            }

            final Track? existing = existingById[id];
            uniqueTracks[uniqueKey] = Track(
              id: id,
              title: title,
              artist: artist,
              album: album,
              filePath: entity.path,
              artworkPath: artworkPath ?? existing?.artworkPath,
              isLiked: existing?.isLiked ?? false,
              lastPlayed: existing?.lastPlayed,
            );
          } catch (e, stackTrace) {
            traversalErrors++;
            await ErrorLogService.record('LibraryController.file', e, stackTrace);
          }
        }
      }

      final bool completeScan =
          !_isScanCancelled && !reachedLimit && traversalErrors == 0;
      final Map<String, Track> mergedTracks = <String, Track>{
        for (final Track track in uniqueTracks.values) track.id: track,
      };
      if (!completeScan) {
        // При частичном/ошибочном обходе сохраняем ранее известные записи:
        // отсутствие файла в таком проходе ещё не означает, что он удалён.
        for (final Track track in _tracks) {
          mergedTracks.putIfAbsent(track.id, () => track);
        }
      }
      _tracks = mergedTracks.values.toList()
        ..sort((Track a, Track b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));

      if (completeScan) {
        await _deleteOrphanedArtwork(artworkDir);
      }

      if (_isScanCancelled) {
        _lastError = 'Сканирование остановлено';
      } else if (reachedLimit) {
        _lastError = 'Сканирование остановлено после $_maxAudioFilesPerScan аудиофайлов';
      } else if (_tracks.isEmpty) {
        _lastError = traversalErrors > 0
            ? 'Музыка не найдена. Некоторые папки были недоступны.'
            : 'Музыка не найдена';
      } else if (traversalErrors > 0) {
        _lastError = 'Сканирование завершено, но часть файлов была пропущена';
      } else if (metadataErrors > 0) {
        _lastError = 'Некоторые треки добавлены без метаданных';
      }

      _scanProgressMessage = _tracks.isEmpty
          ? null
          : 'Готово: найдено ${_tracks.length} треков';

      debugPrint('[LibraryController] Scan complete: ${_tracks.length} tracks found, traversalErrors=$traversalErrors, metadataErrors=$metadataErrors, reachedLimit=$reachedLimit, cancelled=$_isScanCancelled');
      await _saveToStorage();
    } catch (e, stackTrace) {
      _lastError = 'Ошибка сканирования музыки';
      _scanProgressMessage = null;
      debugPrint('[LibraryController] Error scanning music: $e');
      await ErrorLogService.record('LibraryController.scanLocalMusic', e, stackTrace);
    } finally {
      if (scanId == _scanRunId) {
        _isLoading = false;
        if (_scanProgressMessage != null && !_scanProgressMessage!.startsWith('Готово')) {
          _scanProgressMessage = null;
        }
        notifyListeners();
      }
    }
  }

  void addTracks(List<Track> tracks) {
    _tracks.addAll(tracks);
    notifyListeners();
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    notifyListeners();
  }

  Future<void> toggleLike(String trackId) async {
    final Track? track = _tracks.cast<Track?>().firstWhere(
          (Track? t) => t?.id == trackId,
          orElse: () => null,
        );
    if (track != null) {
      track.isLiked = !track.isLiked;
      await _saveToStorage();
      notifyListeners();
    }
  }

  Future<void> markAsPlayed(String trackId) async {
    final Track? track = _tracks.cast<Track?>().firstWhere(
          (Track? t) => t?.id == trackId,
          orElse: () => null,
        );
    if (track != null) {
      track.lastPlayed = DateTime.now();
      await _saveToStorage();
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

  Future<void> _deleteOrphanedArtwork(Directory artworkDir) async {
    final Set<String> referenced = _tracks
        .map((Track track) => track.artworkPath)
        .whereType<String>()
        .toSet();
    try {
      await for (final FileSystemEntity entity in artworkDir.list()) {
        if (entity is File && !referenced.contains(entity.path)) {
          await entity.delete();
        }
      }
    } catch (e, stackTrace) {
      await ErrorLogService.record('LibraryController.cleanupArtwork', e, stackTrace);
    }
  }

  Future<void> _loadFromStorage() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      String? tracksJson = prefs.getString('library_tracks');
      String? playlistsJson = prefs.getString('library_playlists');
      final String? snapshot = prefs.getString(_librarySnapshotKey) ??
          prefs.getString(_libraryBackupKey);
      if (snapshot != null) {
        final Map<String, dynamic> decoded =
            Map<String, dynamic>.from(jsonDecode(snapshot) as Map<dynamic, dynamic>);
        tracksJson = jsonEncode(decoded['tracks'] ?? <dynamic>[]);
        playlistsJson = jsonEncode(decoded['playlists'] ?? <dynamic>[]);
      }

      if (tracksJson != null) {
        final List<dynamic> decoded = jsonDecode(tracksJson) as List<dynamic>;
        _tracks = decoded.map((dynamic e) => Track.fromJson(e as Map<String, dynamic>)).toList();
        debugPrint('[LibraryController] Loaded ${_tracks.length} tracks from storage');

        // Проверяем первые 3 трека на наличие обложек (асинхронно)
        for (int i = 0; i < _tracks.length && i < 3; i++) {
          final Track track = _tracks[i];
          if (track.artworkPath != null) {
            final bool exists = await File(track.artworkPath!).exists();
            if (!exists) debugPrint('[LibraryController] Stored artwork is missing');
          }
        }
      }

      if (playlistsJson != null) {
        final List<dynamic> decoded = jsonDecode(playlistsJson) as List<dynamic>;
        _playlists = decoded.map((dynamic e) => Playlist.fromJson(e as Map<String, dynamic>)).toList();
      }

      notifyListeners();
    } catch (e, stackTrace) {
      debugPrint('[LibraryController] Error loading from storage: $e');
      await ErrorLogService.record('LibraryController._loadFromStorage', e, stackTrace);
    }
  }

  Future<void> _saveToStorage() {
    final Future<void> save = _saveQueue.then((_) => _persistSnapshot());
    _saveQueue = save.catchError((Object _) {});
    return save;
  }

  Future<void> _persistSnapshot() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String snapshot = jsonEncode(<String, dynamic>{
        'version': 1,
        'tracks': _tracks.map((Track t) => t.toJson()).toList(),
        'playlists': _playlists.map((Playlist p) => p.toJson()).toList(),
      });
      final String? previous = prefs.getString(_librarySnapshotKey);
      if (previous != null) {
        await prefs.setString(_libraryBackupKey, previous);
      }
      await prefs.setString(_librarySnapshotKey, snapshot);
      // Удаляем legacy-ключи только после успешной записи snapshot.
      await prefs.remove('library_tracks');
      await prefs.remove('library_playlists');
    } catch (e, stackTrace) {
      debugPrint('[LibraryController] Error saving to storage: $e');
      await ErrorLogService.record('LibraryController._saveToStorage', e, stackTrace);
    }
  }
}
