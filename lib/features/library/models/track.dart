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
  });

  final String id;
  final String title;
  final String artist;
  final String filePath;
  final String? album;
  final Duration? duration;
  final String? artworkPath;
  bool isLiked;
  DateTime? lastPlayed;
  final bool isLocal;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'title': title,
      'artist': artist,
      'filePath': filePath,
      'album': album,
      'duration': duration?.inMilliseconds,
      'artworkPath': artworkPath,
      'isLiked': isLiked,
      'lastPlayed': lastPlayed?.toIso8601String(),
      'isLocal': isLocal,
    };
  }

  factory Track.fromJson(Map<String, dynamic> json) {
    return Track(
      id: json['id'] as String,
      title: json['title'] as String,
      artist: json['artist'] as String,
      filePath: json['filePath'] as String,
      album: json['album'] as String?,
      duration: json['duration'] != null ? Duration(milliseconds: json['duration'] as int) : null,
      artworkPath: json['artworkPath'] as String?,
      isLiked: json['isLiked'] as bool? ?? false,
      lastPlayed: json['lastPlayed'] != null ? DateTime.parse(json['lastPlayed'] as String) : null,
      isLocal: json['isLocal'] as bool? ?? true,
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
