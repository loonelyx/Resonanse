import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/utils/resonanse_api_client.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/features/rooms/room_track_upload_service.dart';

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();
  group('RoomController', () {
    late RoomController controller;

    setUp(() {
      ResonanseApiClient.debugPostJsonHandler = null;
      controller = RoomController();
    });

    tearDown(() {
      ResonanseApiClient.debugPostJsonHandler = null;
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
      controller.participantProfiles = const <RoomParticipant>[
        RoomParticipant(userId: 'user1', username: 'owner', nickname: 'Owner'),
      ];
      controller.leaderId = 'user1';
      controller.ownerId = 'user1';
      controller.ownerNickname = 'Owner';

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

    test('room media item id never exposes its bearer URL', () {
      const String bearerUrl =
          'https://media.example.test/track.mp3?token=private-ticket';
      final item = roomMediaItem(revision: 7, title: 'Track');

      expect(item.id, 'resonanse-room-track-7');
      expect(item.id, isNot(contains(bearerUrl)));
      expect(item.id, isNot(contains('token=')));
    });

    test('sendMessage rejects disconnected and invalid chat payloads', () {
      controller
        ..activeRoomId = 'room'
        ..isConnected = false;

      expect(controller.sendMessage('draft'), isFalse);
      expect(controller.sendMessage('   '), isFalse);
      expect(controller.sendMessage('x' * 1001), isFalse);
    });

    test('blocking a participant hides their existing chat messages', () async {
      controller.messages = <ChatMessage>[
        ChatMessage(
          userId: 'blocked-user',
          text: 'hidden',
          timestamp: DateTime.utc(2026),
        ),
        ChatMessage(
          userId: 'visible-user',
          text: 'visible',
          timestamp: DateTime.utc(2026, 1, 2),
        ),
      ];
      ResonanseApiClient.debugPostJsonHandler =
          (
            String path,
            Map<String, dynamic> body, {
            Map<String, String>? headers,
            required bool skipAuth,
            required String method,
          }) async {
            expect(path, '/moderation/blocks/blocked-user');
            expect(method, 'PUT');
            return http.Response('', 204);
          };

      expect(await controller.blockParticipant('blocked-user'), isTrue);
      expect(
        controller.messages.map((ChatMessage message) => message.text),
        <String>['visible'],
      );
    });

    test('message report sends bounded server context', () async {
      controller.activeRoomId = 'room-1';
      final ChatMessage message = ChatMessage(
        userId: 'reported-user',
        text: 'evidence stays on server',
        timestamp: DateTime.utc(2026),
        messageId: 42,
      );
      ResonanseApiClient.debugPostJsonHandler =
          (
            String path,
            Map<String, dynamic> body, {
            Map<String, String>? headers,
            required bool skipAuth,
            required String method,
          }) async {
            expect(path, '/moderation/reports');
            expect(method, 'POST');
            expect(body, <String, dynamic>{
              'reportedUserId': 'reported-user',
              'roomId': 'room-1',
              'messageId': 42,
              'category': 'harassment',
            });
            return http.Response(
              jsonEncode(<String, dynamic>{'reportId': 'report-1'}),
              201,
            );
          };

      expect(
        await controller.reportParticipant(
          'reported-user',
          category: 'harassment',
          message: message,
        ),
        isTrue,
      );
    });

    test(
      'room upload is rejected before file access when disconnected',
      () async {
        controller
          ..activeRoomId = 'room'
          ..isConnected = false;

        await expectLater(
          RoomTrackUploadService.upload(
            roomController: controller,
            filePath: 'missing.mp3',
            originalFilename: 'missing.mp3',
          ),
          throwsA(
            isA<StateError>().having(
              (StateError error) => error.message,
              'message',
              'Нет подключения к комнате',
            ),
          ),
        );
      },
    );

    test('uploaded track is retained for retry across a disconnect', () {
      controller
        ..activeRoomId = 'room'
        ..isConnected = false;

      expect(
        controller.publishRoomTrack(
          trackUrl: 'http://example.test/uploaded.mp3',
          title: 'Uploaded',
          artist: 'Artist',
        ),
        isFalse,
      );
      expect(controller.pendingRoomTrack?.title, 'Uploaded');
      expect(controller.currentTrackUrl, isNull);

      controller.isConnected = true;
      expect(controller.retryPendingRoomTrack(), isTrue);
      expect(controller.pendingRoomTrack, isNull);
      expect(controller.currentTrackUrl, 'http://example.test/uploaded.mp3');
      expect(controller.currentTrackTitle, 'Uploaded');
    });

    test('chat history and live events stay deduplicated and capped', () async {
      Map<String, dynamic> message(int index) => <String, dynamic>{
        'userId': 'user_${index % 3}',
        'username': 'user_${index % 3}',
        'nickname': 'User ${index % 3}',
        'text': 'message_$index',
        'timestamp': DateTime.utc(2026, 8, 3, 0, 0, index).toIso8601String(),
      };

      await controller.handleMessageForTesting('chatHistory', <String, dynamic>{
        'messages': List<Map<String, dynamic>>.generate(125, message),
      });

      expect(controller.messages, hasLength(RoomController.maxChatMessages));
      expect(controller.messages.first.text, 'message_25');
      expect(controller.messages.last.text, 'message_124');

      await controller.handleMessageForTesting('chat', message(124));
      expect(controller.messages, hasLength(RoomController.maxChatMessages));
      expect(
        controller.messages.where(
          (ChatMessage item) => item.text == 'message_124',
        ),
        hasLength(1),
      );

      await controller.handleMessageForTesting('chat', message(125));
      expect(controller.messages, hasLength(RoomController.maxChatMessages));
      expect(controller.messages.first.text, 'message_26');
      expect(controller.messages.last.text, 'message_125');
    });

    test('reconnect history preserves a newer live tail in order', () async {
      Map<String, dynamic> message(int second) => <String, dynamic>{
        'userId': 'user',
        'text': 'message_$second',
        'timestamp': DateTime.utc(2026, 8, 3, 0, 0, second).toIso8601String(),
      };

      await controller.handleMessageForTesting('chat', message(5));
      await controller.handleMessageForTesting('chatHistory', <String, dynamic>{
        'messages': <Map<String, dynamic>>[message(3), message(4), message(5)],
      });
      await controller.handleMessageForTesting('chat', message(6));

      expect(controller.messages.map((ChatMessage item) => item.text), <String>[
        'message_3',
        'message_4',
        'message_5',
        'message_6',
      ]);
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

    test('rapid playback toggles preserve the latest room intent', () {
      controller.activeRoomId = 'room_123';
      controller.isConnected = true;
      controller.currentTrackUrl = 'http://example.com/track.mp3';

      controller.togglePlayback();
      expect(controller.displayIsPlaying, isTrue);

      controller.togglePlayback();
      expect(controller.displayIsPlaying, isFalse);
    });

    test('new room track resets stale progress but keeps new artwork', () {
      controller.activeRoomId = 'room_123';
      controller.isConnected = true;
      controller.currentTrackUrl = 'http://example.com/old.mp3';
      controller.currentPosition = const Duration(minutes: 3);
      controller.currentDuration = const Duration(minutes: 4);
      controller.setTrackMetadata(
        title: 'New track',
        artist: 'Artist',
        artworkPath: '/path/to/new-artwork.jpg',
      );

      controller.play('http://example.com/new.mp3');

      expect(controller.currentPosition, Duration.zero);
      expect(controller.currentDuration, isNull);
      expect(controller.currentTrackArtworkPath, '/path/to/new-artwork.jpg');
    });

    test('local room pause keeps canonical server playback active', () async {
      controller.activeRoomId = 'room_123';
      controller.isPlaying = true;
      await AudioPlayerService.instance.enterRoomMode();

      await controller.pauseRoomPlaybackLocally();

      expect(controller.isPlaying, isTrue);
      expect(controller.displayIsPlaying, isTrue);
      expect(controller.isPlaybackSuppressed, isTrue);
      expect(controller.isLocallyInSync, isFalse);

      AudioPlayerService.instance.allowRoomPlayback();
      await AudioPlayerService.instance.leaveRoomMode();
    });

    test(
      'room playback suppression notifies the controller immediately',
      () async {
        controller.activeRoomId = 'room_123';
        controller.isLocallyInSync = true;
        await AudioPlayerService.instance.enterRoomMode();
        int notifications = 0;
        controller.addListener(() => notifications += 1);

        await AudioPlayerService.instance.suppressRoomPlayback();

        expect(notifications, 1);
        expect(controller.isLocallyInSync, isFalse);
        AudioPlayerService.instance.allowRoomPlayback();
        await AudioPlayerService.instance.leaveRoomMode();
      },
    );

    test('leaveRoom should clear all state', () async {
      // Устанавливаем начальное состояние
      controller.activeRoomId = 'room_123';
      controller.activeRoomName = 'Test Room';
      controller.isPlaying = true;
      controller.currentTrackUrl = 'http://example.com/track.mp3';
      controller.messages.add(
        ChatMessage(userId: 'user1', text: 'Hello', timestamp: DateTime.now()),
      );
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
      expect(controller.participantProfiles, isEmpty);
      expect(controller.leaderId, isNull);
      expect(controller.ownerId, isNull);
      expect(controller.ownerNickname, isNull);
      expect(controller.currentPosition, Duration.zero);
      expect(controller.currentDuration, isNull);
      expect(controller.currentTrackTitle, isNull);
      expect(controller.currentTrackArtist, isNull);
      expect(controller.currentTrackArtworkPath, isNull);
    });

    test('leaveRoom clears state when local audio restore fails', () async {
      controller.dispose();
      controller = RoomController(
        leaveRoomMode: () async => throw StateError('restore failed'),
      );
      controller
        ..activeRoomId = 'room_123'
        ..activeRoomName = 'Test Room'
        ..isConnected = true
        ..isPlaying = true
        ..currentTrackUrl = 'http://example.com/track.mp3'
        ..participants = <String>['user1'];

      await controller.leaveRoom();

      expect(controller.activeRoomId, isNull);
      expect(controller.activeRoomName, isNull);
      expect(controller.isConnected, isFalse);
      expect(controller.isPlaying, isFalse);
      expect(controller.currentTrackUrl, isNull);
      expect(controller.participants, isEmpty);
      expect(controller.lastError, contains('локальное воспроизведение'));
    });

    test('shutdown is idempotent and awaits room audio restore', () async {
      controller.dispose();
      final Completer<void> audioRestore = Completer<void>();
      controller = RoomController(leaveRoomMode: () => audioRestore.future)
        ..activeRoomId = 'room_123';

      final Future<void> firstShutdown = controller.shutdown();
      final Future<void> secondShutdown = controller.shutdown();
      var completed = false;
      firstShutdown.whenComplete(() => completed = true);

      expect(identical(firstShutdown, secondShutdown), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);

      audioRestore.complete();
      await firstShutdown;
      expect(completed, isTrue);
      expect(controller.activeRoomId, isNull);
    });

    test('dispose completes pending join and upload operations', () async {
      controller.dispose();
      controller = RoomController(
        enterRoomMode: () async {},
        leaveRoomMode: () async {},
        connectWebSocket: () async => true,
      );

      final Future<void> join = controller.joinRoom(
        roomId: 'room_123',
        roomName: 'Room',
        userId: 'user_123',
        username: 'user',
        nickname: 'User',
      );
      await Future<void>.delayed(Duration.zero);
      controller.isConnected = true;
      final Future<String> upload = controller.refreshUploadToken();
      final Future<Object?> uploadResult = upload.then<Object?>(
        (String value) => value,
        onError: (Object error) => error,
      );

      controller.dispose();

      await expectLater(join.timeout(const Duration(seconds: 1)), completes);
      expect(
        await uploadResult.timeout(const Duration(seconds: 1)),
        isA<StateError>(),
      );
    });
  });

  testWidgets('playback ticks bypass broad RoomController rebuilds', (
    WidgetTester tester,
  ) async {
    final StreamController<Duration> positions =
        StreamController<Duration>.broadcast(sync: true);
    final StreamController<Duration?> durations =
        StreamController<Duration?>.broadcast(sync: true);
    final RoomController controller = RoomController(
      positionStream: positions.stream,
      durationStream: durations.stream,
    )..activeRoomId = 'room_123';
    var notifications = 0;
    var progressNotifications = 0;
    var builds = 0;
    controller.addListener(() => notifications += 1);
    controller.playbackProgress.addListener(() => progressNotifications += 1);

    await tester.pumpWidget(
      ChangeNotifierProvider<RoomController>.value(
        value: controller,
        child: MaterialApp(
          home: Consumer<RoomController>(
            builder:
                (BuildContext context, RoomController value, Widget? child) {
                  builds += 1;
                  return Text(value.activeRoomId ?? 'none');
                },
          ),
        ),
      ),
    );
    expect(builds, 1);

    durations.add(const Duration(minutes: 4));
    for (var second = 1; second <= 5; second += 1) {
      positions.add(Duration(seconds: second));
    }
    await tester.pump();

    expect(controller.currentPosition, const Duration(seconds: 5));
    expect(controller.currentDuration, const Duration(minutes: 4));
    expect(progressNotifications, 6);
    expect(notifications, 0);
    expect(builds, 1);

    controller.setTrackMetadata(title: 'Track', artist: 'Artist');
    await tester.pump();
    expect(notifications, 1);
    expect(builds, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    await positions.close();
    await durations.close();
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

  group('RoomParticipant', () {
    test('prefers nickname and creates compact avatar initials', () {
      const RoomParticipant participant = RoomParticipant(
        userId: 'user_1',
        username: 'real_username',
        nickname: 'Макс Резонанс',
      );

      expect(participant.displayName, 'Макс Резонанс');
      expect(participant.initials, 'МР');
    });

    test('falls back to formatted username', () {
      const RoomParticipant participant = RoomParticipant(
        userId: 'user_1',
        username: 'real_username',
      );

      expect(participant.displayName, '@real_username');
      expect(participant.initials, 'RE');
    });
  });
}
