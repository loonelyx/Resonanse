import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/library/library_screen.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/shared/widgets/shimmer_loading.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A skeleton may only promise what the loaded screen is guaranteed to show.
///
/// The old placeholders drew three track rows per section, three playlist cards
/// and four room cards. None of those counts were known while loading: an empty
/// "Избранное" made three fake tracks dissolve into "Нет избранных треков", so
/// the skeleton was actively lying about content that never existed. The shimmer
/// itself is intentionally kept — only the invented structure is gone.
Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> pumpLibrary(WidgetTester tester) async {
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
  }

  testWidgets('the library skeleton keeps its shimmer', (
    WidgetTester tester,
  ) async {
    await pumpLibrary(tester);

    expect(
      find.byKey(const ValueKey<String>('library-loading-skeleton')),
      findsOneWidget,
    );
    // The shimmer is the part the owner wants kept.
    expect(find.byType(ShimmerLoading), findsWidgets);
    expect(find.byType(ShaderMask), findsWidgets);
  });

  testWidgets('the library skeleton does not invent per-section rows', (
    WidgetTester tester,
  ) async {
    await pumpLibrary(tester);

    // Five structural sections + summary strip (two bars) + import button.
    // A row-per-track skeleton produced far more shapes than this; the exact
    // budget matters less than the guarantee that it cannot scale with content
    // the loader has not seen yet.
    final int boxes = tester
        .widgetList<ShimmerBox>(find.byType(ShimmerBox))
        .length;
    expect(boxes, lessThanOrEqualTo(14));

    // A 48x48 square was the artwork slot of a fabricated track row.
    final Iterable<ShimmerBox> artworkShaped = tester
        .widgetList<ShimmerBox>(find.byType(ShimmerBox))
        .where((ShimmerBox box) => box.width == 48 && box.height == 48);
    expect(artworkShaped, isEmpty);
  });

  testWidgets('the skeleton gives way to the real content', (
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

    expect(
      find.byKey(const ValueKey<String>('library-loading-skeleton')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('library-content-ready')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
