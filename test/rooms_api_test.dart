import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/features/rooms/rooms_api.dart';
import 'package:resonanse/features/rooms/rooms_screen.dart';

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  test('listRooms distinguishes an empty list from malformed JSON', () async {
    final RoomsApi emptyApi = RoomsApi(
      getRequest: (_) async => http.Response('{"rooms":[]}', 200),
    );
    final RoomsApi malformedApi = RoomsApi(
      getRequest: (_) async => http.Response('{"rooms":{}}', 200),
    );

    expect(await emptyApi.listRooms(), isEmpty);
    await expectLater(
      malformedApi.listRooms(),
      throwsA(
        isA<RoomsApiException>().having(
          (RoomsApiException error) => error.kind,
          'kind',
          RoomsApiErrorKind.malformedResponse,
        ),
      ),
    );
  });

  test('listRooms exposes authentication and transport failures', () async {
    final RoomsApi unauthorizedApi = RoomsApi(
      getRequest: (_) async => http.Response('{"error":"unauthorized"}', 401),
    );
    final RoomsApi offlineApi = RoomsApi(
      getRequest: (_) async => throw Exception('offline'),
    );

    await expectLater(
      unauthorizedApi.listRooms(),
      throwsA(
        isA<RoomsApiException>()
            .having(
              (RoomsApiException error) => error.kind,
              'kind',
              RoomsApiErrorKind.unauthorized,
            )
            .having(
              (RoomsApiException error) => error.statusCode,
              'statusCode',
              401,
            ),
      ),
    );
    await expectLater(
      offlineApi.listRooms(),
      throwsA(
        isA<RoomsApiException>().having(
          (RoomsApiException error) => error.kind,
          'kind',
          RoomsApiErrorKind.unavailable,
        ),
      ),
    );
  });

  test('createRoom maps owner conflict to a typed actionable error', () async {
    final RoomsApi api = RoomsApi(
      postRequest: (_, _) async => http.Response(
        '{"error":"owner_has_active_room","roomId":"room_existing"}',
        409,
      ),
    );

    await expectLater(
      api.createRoom(name: 'Room', isPrivate: false),
      throwsA(
        isA<RoomsApiException>()
            .having(
              (RoomsApiException error) => error.kind,
              'kind',
              RoomsApiErrorKind.conflict,
            )
            .having(
              (RoomsApiException error) => error.userMessage,
              'userMessage',
              contains('room_existing'),
            ),
      ),
    );
  });

  testWidgets('rooms screen renders error and retry separately from empty', (
    WidgetTester tester,
  ) async {
    var attempts = 0;
    final RoomsApi api = RoomsApi(
      getRequest: (_) async {
        attempts += 1;
        return attempts == 1
            ? http.Response('{"rooms":{}}', 200)
            : http.Response('{"rooms":[]}', 200);
      },
    );
    final RoomController room = RoomController();
    final LocalPlayerController local = AudioPlayerService.instance.localPlayer;
    addTearDown(() async {
      await room.shutdown();
      room.dispose();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<RoomController>.value(value: room),
          ChangeNotifierProvider<LocalPlayerController>.value(value: local),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: RoomsScreen(onOpenFullPlayer: () async {}, roomsApi: api),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('rooms-error-state')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('rooms-empty-state-center')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey<String>('rooms-retry-button')));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(
      find.byKey(const ValueKey<String>('rooms-error-state')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('rooms-empty-state-center')),
      findsOneWidget,
    );
  });
}
