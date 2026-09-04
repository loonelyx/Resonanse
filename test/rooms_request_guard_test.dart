import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/features/rooms/rooms_api.dart';
import 'package:resonanse/features/rooms/rooms_screen.dart';
import 'package:http/http.dart' as http;

void main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  testWidgets('rooms screen does not overlap list requests', (
    WidgetTester tester,
  ) async {
    final Completer<http.Response> release = Completer<http.Response>();
    var attempts = 0;
    final RoomsApi api = RoomsApi(
      getRequest: (String path) {
        attempts += 1;
        return release.future;
      },
    );
    final GlobalKey<RoomsScreenState> key = GlobalKey<RoomsScreenState>();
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
            body: RoomsScreen(
              key: key,
              onOpenFullPlayer: () async {},
              roomsApi: api,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    key.currentState!.setPageVisibility(true);
    key.currentState!.setPageVisibility(true);
    await tester.pump();

    expect(attempts, 1);
    release.complete(http.Response('{"rooms":[]}', 200));
    await tester.pumpAndSettle();
  });
}
