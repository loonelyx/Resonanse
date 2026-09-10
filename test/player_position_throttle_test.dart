import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/app/home_screen.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';
import 'package:resonanse/core/utils/backend_status_service.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/shared/widgets/full_player_screen.dart';

Finder _positionBuilder(String keyPrefix) => find.byWidgetPredicate(
  (Widget widget) =>
      widget is StreamBuilder<Duration> &&
      widget.key is ValueKey<String> &&
      (widget.key! as ValueKey<String>).value.startsWith(keyPrefix),
);

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  test('the UI position stream is throttled to 4–5 updates per second', () {
    expect(
      AudioPlayerService.uiPositionPeriod,
      greaterThanOrEqualTo(const Duration(milliseconds: 200)),
    );
    expect(
      AudioPlayerService.uiPositionPeriod,
      lessThanOrEqualTo(const Duration(milliseconds: 250)),
    );
    // One shared stream for every progress widget, distinct from just_audio's
    // default positionStream (which interpolates at up to 60 Hz).
    final Stream<Duration> stream =
        AudioPlayerService.instance.uiPositionStream;
    expect(
      identical(stream, AudioPlayerService.instance.uiPositionStream),
      isTrue,
    );
    expect(
      identical(stream, AudioPlayerService.instance.player.positionStream),
      isFalse,
    );
  });

  testWidgets('mini player and full player progress use the throttled stream', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final BackendStatusService backend = BackendStatusService(
      loader: () async => BackendStatus(
        ok: true,
        protocolVersion: 1,
        minSupportedProtocolVersion: 1,
        latestAppBuild: '1.0.0+6',
        minimumAppBuild: '1.0.0+1',
        serverTime: DateTime.now().millisecondsSinceEpoch,
      ),
      errorReporter: (_, _) async {},
    );
    await backend.check();
    final RoomController room = RoomController();
    final LibraryController library = LibraryController();
    final LocalPlayerController local = AudioPlayerService.instance.localPlayer;
    local.setTrack(
      trackId: 'throttle-test',
      title: 'Тестовый трек',
      artist: 'Исполнитель',
      filePath: '/music/throttle-test.mp3',
    );
    addTearDown(backend.dispose);
    addTearDown(room.dispose);
    addTearDown(local.clear);

    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<BackendStatusService>.value(value: backend),
          ChangeNotifierProvider<RoomController>.value(value: room),
          ChangeNotifierProvider<LibraryController>.value(value: library),
          ChangeNotifierProvider<LocalPlayerController>.value(value: local),
        ],
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump();

    final Stream<Duration> throttled =
        AudioPlayerService.instance.uiPositionStream;
    final StreamBuilder<Duration> miniProgress = tester
        .widget<StreamBuilder<Duration>>(_positionBuilder('position:'));
    expect(identical(miniProgress.stream, throttled), isTrue);

    await tester.tap(find.text('Тестовый трек').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(FullPlayerScreen), findsOneWidget);

    final StreamBuilder<Duration> fullProgress = tester
        .widget<StreamBuilder<Duration>>(_positionBuilder('progress:'));
    expect(identical(fullProgress.stream, throttled), isTrue);
    // The slider theme is built once per progress widget, not once per tick:
    // SliderTheme is a plain ancestor of the Slider, not inside the builder.
    expect(
      find.ancestor(
        of: find.byType(Slider),
        matching: find.byType(StreamBuilder<Duration>),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    Navigator.of(tester.element(find.byType(FullPlayerScreen))).pop();
    await tester.pump();
    await tester.pump(fullPlayerExitDuration);
  });
}
