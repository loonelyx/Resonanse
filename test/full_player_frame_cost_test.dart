import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/shared/widgets/full_player_screen.dart';

/// Frame-cost invariants of the full player. Both are invisible on screen, so
/// only a test catches a regression:
///
/// * every glass panel shares one backdrop — otherwise the room view pays an
///   independent full-screen blur pass per panel, six of them, every frame;
/// * a chat message rebuilds only the chat section, not the player body (the
///   220–340 px artwork plus all of those blur panels).
Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  late RoomController room;
  late LibraryController library;
  late LocalPlayerController local;

  setUp(() {
    room = RoomController();
    library = LibraryController();
    local = AudioPlayerService.instance.localPlayer;
    local.clear();
  });

  tearDown(() {
    room.dispose();
    local.clear();
  });

  Future<void> pumpPlayer(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<RoomController>.value(value: room),
          ChangeNotifierProvider<LibraryController>.value(value: library),
          ChangeNotifierProvider<LocalPlayerController>.value(value: local),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: const Scaffold(
            body: Stack(
              children: <Widget>[
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: <Color>[Color(0xFFC84F7A), Color(0xFF432A88)],
                    ),
                  ),
                  child: SizedBox.expand(),
                ),
                FullPlayerScreen(),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  void enterRoom() {
    room
      ..activeRoomId = 'room_test'
      ..isConnected = true
      ..isPlaying = true
      ..isLocallyInSync = true
      ..currentTrackUrl = 'http://example.test/current.mp3'
      ..currentTrackTitle = 'Комнатный трек'
      ..currentTrackArtist = 'Автор'
      ..ownerId = 'owner'
      ..ownerNickname = 'Создатель'
      ..participants = <String>['owner']
      ..participantProfiles = const <RoomParticipant>[
        RoomParticipant(
          userId: 'owner',
          username: 'owner_name',
          nickname: 'Создатель',
        ),
      ];
  }

  testWidgets('player glass panels share one backdrop', (
    WidgetTester tester,
  ) async {
    enterRoom();
    await pumpPlayer(tester);

    final List<RenderBackdropFilter> filters = tester
        .renderObjectList<RenderBackdropFilter>(find.byType(BackdropFilter))
        .toList();
    // Full-screen scrim plus the panels currently laid out.
    expect(filters.length, greaterThanOrEqualTo(3));

    final List<RenderBackdropFilter> grouped = filters
        .where((RenderBackdropFilter filter) => filter.backdropKey != null)
        .toList();
    // Every panel is grouped; only the full-screen scrim stays on its own,
    // deliberately — it sits under the whole subtree with a stronger blur.
    expect(grouped.length, filters.length - 1);
    expect(
      grouped.every(
        (RenderBackdropFilter filter) =>
            filter.backdropKey == grouped.first.backdropKey,
      ),
      isTrue,
      reason: 'panels must resolve to one shared BackdropKey',
    );
  });

  testWidgets('a chat message does not rebuild the player body', (
    WidgetTester tester,
  ) async {
    enterRoom();
    await pumpPlayer(tester);

    final Finder scrollable = find
        .descendant(
          of: find.byKey(const ValueKey<String>('full-player-scroll')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('Чат'),
      280,
      scrollable: scrollable,
    );

    // A rebuild of the player body produces a fresh CustomScrollView instance
    // for the whole subtree — artwork and every blur panel included — so
    // instance identity is the observable signal.
    final CustomScrollView before = tester.widget<CustomScrollView>(
      find.byKey(const ValueKey<String>('full-player-scroll')),
    );

    await room.handleMessageForTesting('chat', <String, dynamic>{
      'userId': 'owner',
      'nickname': 'Создатель',
      'text': 'входящее сообщение',
      'timestamp': DateTime.now().toIso8601String(),
      'messageId': 1,
    });
    await tester.pump();

    expect(room.messages, hasLength(1));
    expect(find.text('входящее сообщение'), findsOneWidget);
    final CustomScrollView after = tester.widget<CustomScrollView>(
      find.byKey(const ValueKey<String>('full-player-scroll')),
    );
    expect(
      after,
      same(before),
      reason: 'artwork and blur panels must not rebuild for a chat message',
    );
  });
}
