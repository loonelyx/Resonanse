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

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('shimmer only applies its animated mask while enabled', (
    WidgetTester tester,
  ) async {
    bool enabled = true;
    late StateSetter setState;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (BuildContext context, StateSetter localSetState) {
            setState = localSetState;
            return Scaffold(
              body: ShimmerLoading(
                enabled: enabled,
                child: const ShimmerBox(
                  key: ValueKey<String>('test-placeholder'),
                  width: 180,
                  height: 48,
                ),
              ),
            );
          },
        ),
      ),
    );

    expect(find.byType(ShaderMask), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('test-placeholder')),
      findsOneWidget,
    );

    setState(() => enabled = false);
    await tester.pump();

    expect(find.byType(ShaderMask), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('test-placeholder')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('library skeleton crossfades into loaded content', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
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

    expect(
      find.byKey(const ValueKey<String>('library-loading-skeleton')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('library-content-ready')),
      findsNothing,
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
