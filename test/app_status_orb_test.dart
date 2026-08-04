import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/utils/backend_status_service.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/shared/widgets/app_status_orb.dart';
import 'package:resonanse/shared/widgets/blurred_container.dart';

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  test('connection failures have priority over latency and room state', () {
    expect(
      resolveAppStatusOrbKind(
        initialCheck: false,
        checking: false,
        connected: false,
        hasRoom: true,
        roomConnected: false,
        roomInSync: false,
        playbackSuppressed: false,
        latencyMs: 900,
      ),
      AppStatusOrbKind.offline,
    );
  });

  test('room synchronization problems are visible on a healthy server', () {
    expect(
      resolveAppStatusOrbKind(
        initialCheck: false,
        checking: false,
        connected: true,
        hasRoom: true,
        roomConnected: true,
        roomInSync: false,
        playbackSuppressed: false,
        latencyMs: 40,
      ),
      AppStatusOrbKind.syncing,
    );
  });

  test('high latency degrades an otherwise healthy connection', () {
    expect(
      resolveAppStatusOrbKind(
        initialCheck: false,
        checking: false,
        connected: true,
        hasRoom: false,
        roomConnected: false,
        roomInSync: true,
        playbackSuppressed: false,
        latencyMs: 500,
      ),
      AppStatusOrbKind.slow,
    );
  });

  test('healthy server and room resolve to stable', () {
    expect(
      resolveAppStatusOrbKind(
        initialCheck: false,
        checking: true,
        connected: true,
        hasRoom: true,
        roomConnected: true,
        roomInSync: true,
        playbackSuppressed: false,
        latencyMs: 86,
      ),
      AppStatusOrbKind.stable,
    );
  });

  testWidgets('opens live status details on a narrow Android-sized screen', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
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
        activeUsers: 7,
        activeRooms: 2,
        roomParticipants: 4,
        roomListeners: 3,
      ),
      errorReporter: (_, _) async {},
    );
    await backend.check();
    final RoomController room = RoomController();
    final List<bool> detailsVisibility = <bool>[];
    addTearDown(backend.dispose);
    addTearDown(room.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<BackendStatusService>.value(value: backend),
          ChangeNotifierProvider<RoomController>.value(value: room),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: AppStatusOrb(
                onDetailsVisibilityChanged: detailsVisibility.add,
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(AppStatusOrb));
    await tester.pumpAndSettle();

    expect(detailsVisibility, <bool>[true]);
    expect(find.text('Центр состояния'), findsOneWidget);
    expect(find.text('Текущая версия актуальна'), findsOneWidget);
    expect(find.text('Соединение стабильно'), findsWidgets);
    expect(find.text('7'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);

    final Finder versionValue = find.text('Текущая версия актуальна');
    final Finder connectionValue = find.text('Соединение стабильно').last;
    final Finder pingValue = find.byWidgetPredicate(
      (Widget widget) =>
          widget is Text &&
          (widget.data == 'Нет данных' ||
              RegExp(r'^\d+ мс$').hasMatch(widget.data ?? '')),
      description: 'right-aligned ping value',
    );
    final double expectedRight = tester.getTopRight(versionValue).dx;
    expect(tester.getTopRight(connectionValue).dx, closeTo(expectedRight, 0.5));
    expect(tester.getTopRight(pingValue).dx, closeTo(expectedRight, 0.5));

    final Finder glass = find.byType(BlurredContainer);
    final Finder backdrop = find.byType(BackdropFilter);
    expect(glass, findsOneWidget);
    expect(tester.widget<BlurredContainer>(glass).opacity, lessThan(0.7));
    expect(backdrop, findsOneWidget);
    expect(
      find.ancestor(of: backdrop, matching: find.byType(ClipRRect)),
      findsOneWidget,
    );

    final Size glassSize = tester.getSize(glass);
    final Size backdropSize = tester.getSize(backdrop);
    expect(glassSize.width, 360);
    expect(glassSize.height, lessThanOrEqualTo(680));
    expect(backdropSize, glassSize);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pumpAndSettle();
    expect(detailsVisibility, <bool>[true, false]);
  });
}
