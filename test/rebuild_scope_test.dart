import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/library/library_screen.dart';
import 'package:resonanse/features/library/library_store.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Chat traffic must not rebuild screens that only need the mini-player bit.
///
/// LibraryScreen and RoomsScreen used Consumer3/Consumer2 over RoomController
/// while reading a single boolean from it. RoomController calls notifyListeners
/// from around 38 places — every chat message, participant update and sync tick
/// included — so an active room's chat rebuilt the whole library (seven glass
/// panels plus every visible track row) per incoming message. `select` narrows
/// the dependency to the value actually used.
Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('a chat message does not rebuild the library subtree', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final LibraryController library = LibraryController();
    final RoomController room = RoomController();
    final LocalPlayerController local = LocalPlayerController();
    addTearDown(library.dispose);
    addTearDown(room.dispose);
    addTearDown(local.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<LibraryController>.value(value: library),
          ChangeNotifierProvider<RoomController>.value(value: room),
          ChangeNotifierProvider<LocalPlayerController>.value(value: local),
        ],
        child: const MaterialApp(home: Scaffold(body: LibraryScreen())),
      ),
    );
    await library.initialize();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));

    // A rebuild of LibraryScreen produces fresh widget instances for its
    // subtree, so instance identity is the observable signal. Nothing else in
    // the test touches the library, so identity may only change if a chat
    // notification reached this screen.
    final AnimatedSwitcher before = tester.widget<AnimatedSwitcher>(
      find.byType(AnimatedSwitcher),
    );

    await room.handleMessageForTesting('chat', <String, dynamic>{
      'userId': 'user_1',
      'text': 'привет',
      'timestamp': DateTime.now().toIso8601String(),
      'messageId': 1,
    });
    await tester.pump();

    final AnimatedSwitcher after = tester.widget<AnimatedSwitcher>(
      find.byType(AnimatedSwitcher),
    );

    expect(room.messages, hasLength(1));
    expect(after, same(before));
  });

  testWidgets(
    'a library notification that changes nothing visible rebuilds nothing',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      // An account is needed for rememberCatalogTrack to persist anything.
      final LibraryController library = LibraryController(
        accountId: 'rebuild-scope',
        libraryStore: MemoryLibraryStore(),
      );
      final RoomController room = RoomController();
      final LocalPlayerController local = LocalPlayerController();
      addTearDown(library.dispose);
      addTearDown(room.dispose);
      addTearDown(local.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: <ChangeNotifierProvider<dynamic>>[
            ChangeNotifierProvider<LibraryController>.value(value: library),
            ChangeNotifierProvider<RoomController>.value(value: room),
            ChangeNotifierProvider<LocalPlayerController>.value(value: local),
          ],
          child: const MaterialApp(home: Scaffold(body: LibraryScreen())),
        ),
      );
      await library.initialize();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      final AnimatedSwitcher before = tester.widget<AnimatedSwitcher>(
        find.byType(AnimatedSwitcher),
      );

      // LibraryController notifies for things this screen does not show
      // (artwork repairs of off-screen rows, play-count bookkeeping, scan
      // heartbeats). A Consumer rebuilt seven glass panels for each of them.
      library.notifyListeners();
      await tester.pump();
      expect(
        tester.widget<AnimatedSwitcher>(find.byType(AnimatedSwitcher)),
        same(before),
      );

      // A change that is visible — a new track in "Недавно слушали" — must
      // still rebuild the sections.
      await library.rememberCatalogTrack(
        const CatalogTrack(
          id: 'sc:rebuild-scope',
          provider: 'soundcloud',
          title: 'Rebuild scope',
          artist: 'Resonanse',
          storageState: 'remote',
          sourceUrl: 'https://soundcloud.com/resonanse/rebuild-scope',
        ),
        markPlayed: true,
      );
      expect(library.recentlyPlayed, hasLength(1));
      await tester.pump();
      expect(
        tester.widget<AnimatedSwitcher>(find.byType(AnimatedSwitcher)),
        isNot(same(before)),
      );
      expect(find.text('Rebuild scope'), findsWidgets);
    },
  );

  testWidgets('the library still reacts to its own controller', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final LibraryController library = LibraryController();
    final RoomController room = RoomController();
    final LocalPlayerController local = LocalPlayerController();
    addTearDown(library.dispose);
    addTearDown(room.dispose);
    addTearDown(local.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<LibraryController>.value(value: library),
          ChangeNotifierProvider<RoomController>.value(value: room),
          ChangeNotifierProvider<LocalPlayerController>.value(value: local),
        ],
        child: const MaterialApp(home: Scaffold(body: LibraryScreen())),
      ),
    );

    // Narrowing the room dependency must not cost the library its own updates:
    // the skeleton has to give way once the controller reports it is ready.
    expect(
      find.byKey(const ValueKey<String>('library-loading-skeleton')),
      findsOneWidget,
    );

    await library.initialize();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));

    expect(
      find.byKey(const ValueKey<String>('library-content-ready')),
      findsOneWidget,
    );
  });
}
