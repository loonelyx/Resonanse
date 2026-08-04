class CatalogTrack {
  const CatalogTrack({
    required this.id,
    required this.provider,
    required this.title,
    required this.artist,
    required this.storageState,
    this.providerTrackId,
    this.sourceUrl,
    this.artworkUrl,
    this.duration,
    this.playbackUrl,
    this.format,
    this.bitrate,
    this.playbackCount,
  });

  final String id;
  final String provider;
  final String title;
  final String artist;
  final String storageState;
  final String? providerTrackId;
  final String? sourceUrl;
  final String? artworkUrl;
  final Duration? duration;
  final String? playbackUrl;
  final String? format;
  final int? bitrate;
  final int? playbackCount;

  bool get isStored => storageState == 'stored';

  factory CatalogTrack.fromJson(Map<String, dynamic> json) {
    final int? durationMs = (json['durationMs'] as num?)?.round();
    return CatalogTrack(
      id: json['id']?.toString() ?? '',
      provider: json['provider']?.toString() ?? 'soundcloud',
      providerTrackId: json['providerTrackId']?.toString(),
      sourceUrl: json['sourceUrl']?.toString(),
      title: json['title']?.toString() ?? 'Неизвестный трек',
      artist: json['artist']?.toString() ?? 'Неизвестный исполнитель',
      artworkUrl: json['artworkUrl']?.toString(),
      duration: durationMs == null ? null : Duration(milliseconds: durationMs),
      storageState: json['storageState']?.toString() ?? 'remote',
      playbackUrl: json['playbackUrl']?.toString(),
      format: json['format']?.toString(),
      bitrate: (json['bitrate'] as num?)?.round(),
      playbackCount: (json['playbackCount'] as num?)?.round(),
    );
  }

  CatalogTrack copyWith({
    String? storageState,
    String? playbackUrl,
    String? format,
    int? bitrate,
    int? playbackCount,
  }) {
    return CatalogTrack(
      id: id,
      provider: provider,
      providerTrackId: providerTrackId,
      sourceUrl: sourceUrl,
      title: title,
      artist: artist,
      storageState: storageState ?? this.storageState,
      artworkUrl: artworkUrl,
      duration: duration,
      playbackUrl: playbackUrl ?? this.playbackUrl,
      format: format ?? this.format,
      bitrate: bitrate ?? this.bitrate,
      playbackCount: playbackCount ?? this.playbackCount,
    );
  }
}
