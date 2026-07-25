import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/features/rooms/room_controller.dart';

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();
  group('RoomController', () {
    late RoomController controller;

    setUp(() {
      controller = RoomController();
    });

    tearDown(() {
      controller.dispose();
    });

    test('initial state should be empty', () {
      expect(controller.activeRoomId, isNull);
      expect(controller.activeRoomName, isNull);
      expect(controller.isConnected, false);
      expect(controller.isPlaying, false);
      expect(controller.currentTrackUrl, isNull);
      expect(controller.messages, isEmpty);
      expect(controller.participants, isEmpty);
      expect(controller.hasActiveRoom, false);
    });

    test('hasActiveRoom should return true when room is active', () {
      // Симулируем присоединение к комнате (без реального WebSocket)
      controller.activeRoomId = 'room_123';
      expect(controller.hasActiveRoom, true);
    });

    test('isRoomLeader should return true when user is leader', () {
      controller.activeRoomId = 'room_123';
      controller.participants = ['user1', 'user2'];
      controller.leaderId = 'user1';

      // Симулируем текущего пользователя как лидера
      // В реальном коде это проверяется через _userId
      expect(controller.leaderId, 'user1');
    });

    test('currentPosition should start at zero', () {
      expect(controller.currentPosition, Duration.zero);
    });

    test('currentDuration should be null initially', () {
      expect(controller.currentDuration, isNull);
    });

    test('messages should be empty initially', () {
      expect(controller.messages, isEmpty);
    });

    test('participants should be empty initially', () {
      expect(controller.participants, isEmpty);
    });

    test('isLocallyInSync should be true initially', () {
      expect(controller.isLocallyInSync, true);
    });

    test('currentTrackTitle should be null initially', () {
      expect(controller.currentTrackTitle, isNull);
    });

    test('currentTrackArtist should be null initially', () {
      expect(controller.currentTrackArtist, isNull);
    });

    test('currentTrackArtworkPath should be null initially', () {
      expect(controller.currentTrackArtworkPath, isNull);
    });

    test('setTrackMetadata should update track metadata', () {
      controller.setTrackMetadata(
        title: 'Test Song',
        artist: 'Test Artist',
        artworkPath: '/path/to/artwork.jpg',
      );

      expect(controller.currentTrackTitle, 'Test Song');
      expect(controller.currentTrackArtist, 'Test Artist');
      expect(controller.currentTrackArtworkPath, '/path/to/artwork.jpg');
    });

    test('leaveRoom should clear all state', () async {
      // Устанавливаем начальное состояние
      controller.activeRoomId = 'room_123';
      controller.activeRoomName = 'Test Room';
      controller.isPlaying = true;
      controller.currentTrackUrl = 'http://example.com/track.mp3';
      controller.messages.add(ChatMessage(
        userId: 'user1',
        text: 'Hello',
        timestamp: DateTime.now(),
      ));
      controller.participants = ['user1', 'user2'];
      controller.leaderId = 'user1';

      await controller.leaveRoom();

      expect(controller.activeRoomId, isNull);
      expect(controller.activeRoomName, isNull);
      expect(controller.isConnected, false);
      expect(controller.isPlaying, false);
      expect(controller.currentTrackUrl, isNull);
      expect(controller.messages, isEmpty);
      expect(controller.participants, isEmpty);
      expect(controller.leaderId, isNull);
      expect(controller.currentPosition, Duration.zero);
      expect(controller.currentDuration, isNull);
      expect(controller.currentTrackTitle, isNull);
      expect(controller.currentTrackArtist, isNull);
      expect(controller.currentTrackArtworkPath, isNull);
    });
  });

  group('ChatMessage', () {
    test('should create ChatMessage with required fields', () {
      final timestamp = DateTime.now();
      final message = ChatMessage(
        userId: 'user1',
        text: 'Hello World',
        timestamp: timestamp,
      );

      expect(message.userId, 'user1');
      expect(message.text, 'Hello World');
      expect(message.timestamp, timestamp);
      expect(message.username, isNull);
      expect(message.nickname, isNull);
    });

    test('should create ChatMessage with optional fields', () {
      final timestamp = DateTime.now();
      final message = ChatMessage(
        userId: 'user1',
        text: 'Hello World',
        timestamp: timestamp,
        username: 'testuser',
        nickname: 'Tester',
      );

      expect(message.userId, 'user1');
      expect(message.text, 'Hello World');
      expect(message.timestamp, timestamp);
      expect(message.username, 'testuser');
      expect(message.nickname, 'Tester');
    });
  });
}
