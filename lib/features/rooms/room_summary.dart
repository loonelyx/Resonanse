class RoomSummary {
  RoomSummary({
    required this.id,
    required this.name,
    required this.participantsCount,
    required this.maxParticipants,
    required this.isPrivate,
    required this.trackLabel,
  });

  final String id;
  final String name;
  final int participantsCount;
  final int maxParticipants;
  final bool isPrivate;
  final String trackLabel;

  RoomSummary copyWith({
    String? id,
    String? name,
    int? participantsCount,
    int? maxParticipants,
    bool? isPrivate,
    String? trackLabel,
  }) {
    return RoomSummary(
      id: id ?? this.id,
      name: name ?? this.name,
      participantsCount: participantsCount ?? this.participantsCount,
      maxParticipants: maxParticipants ?? this.maxParticipants,
      isPrivate: isPrivate ?? this.isPrivate,
      trackLabel: trackLabel ?? this.trackLabel,
    );
  }

  static String _coerceTrackText(dynamic value) =>
      value?.toString().trim() ?? '';

  static int _nonNegativeInt(dynamic value, int fallback) {
    if (value == null) return fallback;
    if (value is! num || !value.isFinite || value < 0) {
      throw const FormatException('Invalid room participant count');
    }
    return value.toInt();
  }

  static RoomSummary fromJson(dynamic raw) {
    if (raw is String) {
      final String id = raw.trim();
      if (id.isEmpty) throw const FormatException('Empty room id');
      return RoomSummary(
        id: id,
        name: id,
        participantsCount: 0,
        maxParticipants: 4,
        isPrivate: false,
        trackLabel: 'Ничего не играет',
      );
    }
    if (raw is! Map) {
      throw const FormatException('Room entry must be an object');
    }

    final Map<String, dynamic> data = Map<String, dynamic>.from(raw);
    final String id = data['id']?.toString().trim() ?? '';
    if (id.isEmpty) throw const FormatException('Empty room id');
    final String rawName = data['name']?.toString().trim() ?? '';
    final String name = rawName.isEmpty ? id : rawName;
    final dynamic privacy = data['isPrivate'];
    if (privacy != null && privacy is! bool) {
      throw const FormatException('Invalid room privacy flag');
    }

    final String artist = _coerceTrackText(data['artist']);
    final String trackTitle = _coerceTrackText(data['trackTitle']);
    final String combinedArtistTitle =
        artist.isNotEmpty && trackTitle.isNotEmpty
        ? '$artist - $trackTitle'
        : '';
    final String resolvedTrack =
        <String>[
          _coerceTrackText(data['nowPlaying']),
          _coerceTrackText(data['currentTrack']),
          _coerceTrackText(data['currentTrackTitle']),
          combinedArtistTitle,
          _coerceTrackText(data['lastTrack']),
          _coerceTrackText(data['lastPlayedTrack']),
          _coerceTrackText(data['track']),
        ].firstWhere(
          (String value) => value.isNotEmpty,
          orElse: () => 'Ничего не играет',
        );

    return RoomSummary(
      id: id,
      name: name,
      participantsCount: _nonNegativeInt(data['participantsCount'], 0),
      maxParticipants: _nonNegativeInt(data['maxParticipants'], 4),
      isPrivate: privacy as bool? ?? false,
      trackLabel: resolvedTrack,
    );
  }
}
