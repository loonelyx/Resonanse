import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/rooms/room_summary.dart';

void main() {
  test('parses a private room without requiring a media URL', () {
    final RoomSummary room = RoomSummary.fromJson(<String, dynamic>{
      'id': 'room_private',
      'name': 'Private room',
      'participantsCount': 2,
      'maxParticipants': 4,
      'isPrivate': true,
      'hasCurrentTrack': true,
      'nowPlaying': 'Artist - Song',
    });

    expect(room.isPrivate, isTrue);
    expect(room.trackLabel, 'Artist - Song');
    expect(room.participantsCount, 2);
  });

  test('uses the safe default when no public track metadata is available', () {
    final RoomSummary room = RoomSummary.fromJson(<String, dynamic>{
      'id': 'room_empty',
      'name': 'Empty room',
      'isPrivate': false,
    });

    expect(room.trackLabel, 'Ничего не играет');
  });
}
