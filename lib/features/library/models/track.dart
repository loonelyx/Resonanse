class Track {
  Track({
    required this.id,
    required this.title,
    required this.artist,
    required this.filePath,
    this.album,
    this.duration,
    this.artworkPath,
    this.isLiked = false,
    this.lastPlayed,
    this.isLocal = true,
    this.isDownloaded = false,
    this.artworkUrl,
    this.catalogId,
    this.sourceUrl,
    this.isStoredOnServer = false,
    this.sourceFileSizeBytes,
    this.sourceModifiedAtMs,
  });

  final String id;
  final String title;
  final String artist;
  final String filePath;
  final String? album;
  final Duration? duration;
  final String? artworkPath;
  final String? artworkUrl;
  final String? catalogId;

  /// Canonical catalog page used to recover playback after server discovery
  /// entries expire. This is not a temporary media URL.
  final String? sourceUrl;
  bool isLiked;
  DateTime? lastPlayed;
  final bool isLocal;

  /// True when a server-catalog track has been explicitly cached offline.
  /// It is separate from [isLocal]: a local file may simply be discovered on
  /// the device, while a cached server track still lives in app storage.
  final bool isDownloaded;

  /// True when the shared server catalog already owns a persistent copy.
  /// This is deliberately independent from [isDownloaded], which only means
  /// that an offline file exists on this Android device.
  final bool isStoredOnServer;

  /// Local scan fingerprint. Old snapshots omit it and are refreshed once.
  final int? sourceFileSizeBytes;
  final int? sourceModifiedAtMs;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'title': title,
      'artist': artist,
      'filePath': filePath,
      'album': album,
      'duration': duration?.inMilliseconds,
      'artworkPath': artworkPath,
      'artworkUrl': artworkUrl,
      'catalogId': catalogId,
      'sourceUrl': sourceUrl,
      'isLiked': isLiked,
      'lastPlayed': lastPlayed?.toIso8601String(),
      'isLocal': isLocal,
      'isDownloaded': isDownloaded,
      'isStoredOnServer': isStoredOnServer,
      'sourceFileSizeBytes': sourceFileSizeBytes,
      'sourceModifiedAtMs': sourceModifiedAtMs,
    };
  }

  factory Track.fromJson(Map<String, dynamic> json) {
    return Track(
      id: json['id'] as String,
      title: json['title'] as String,
      artist: json['artist'] as String,
      filePath: json['filePath'] as String,
      album: json['album'] as String?,
      duration: json['duration'] != null
          ? Duration(milliseconds: json['duration'] as int)
          : null,
      artworkPath: json['artworkPath'] as String?,
      artworkUrl: json['artworkUrl'] as String?,
      catalogId: json['catalogId'] as String?,
      sourceUrl: json['sourceUrl'] as String?,
      isLiked: json['isLiked'] as bool? ?? false,
      lastPlayed: json['lastPlayed'] != null
          ? DateTime.parse(json['lastPlayed'] as String)
          : null,
      isLocal: json['isLocal'] as bool? ?? true,
      isDownloaded: json['isDownloaded'] as bool? ?? false,
      isStoredOnServer: json['isStoredOnServer'] as bool? ?? false,
      sourceFileSizeBytes: (json['sourceFileSizeBytes'] as num?)?.toInt(),
      sourceModifiedAtMs: (json['sourceModifiedAtMs'] as num?)?.toInt(),
    );
  }
}

class Playlist {
  Playlist({
    required this.id,
    required this.name,
    required this.trackIds,
    this.coverPath,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  final String id;
  String name;
  List<String> trackIds;
  String? coverPath;
  final DateTime createdAt;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'trackIds': trackIds,
      'coverPath': coverPath,
      'createdAt': createdAt.toIso8601String(),
    };
  }

  factory Playlist.fromJson(Map<String, dynamic> json) {
    return Playlist(
      id: json['id'] as String,
      name: json['name'] as String,
      trackIds: (json['trackIds'] as List<dynamic>).cast<String>(),
      coverPath: json['coverPath'] as String?,
      createdAt: DateTime.parse(json['createdAt'] as String),
    );
  }
}
