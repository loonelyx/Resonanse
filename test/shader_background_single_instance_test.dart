import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/app/home_screen.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';
import 'package:resonanse/core/utils/backend_status_service.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/shared/widgets/shader_background.dart';

// _ShaderPainter is private to the widget file; matching the runtime type by
// name keeps the assertion precise without widening the API for tests.
Finder _loadedShaderPaint() => find.byWidgetPredicate(
  (Widget widget) =>
      widget is CustomPaint &&
      widget.painter?.runtimeType.toString() == '_ShaderPainter',
);

Future<void> _pumpUntilShaderLoaded(WidgetTester tester) async {
  for (int attempt = 0; attempt < 30; attempt++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (_loadedShaderPaint().evaluate().isNotEmpty) return;
  }
}

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  testWidgets(
    'HomeScreen shares the single app-level shader instead of drawing its own',
    (WidgetTester tester) async {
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
      final LocalPlayerController local =
          AudioPlayerService.instance.localPlayer;
      final ShaderBackgroundController shaderController =
          ShaderBackgroundController();

      addTearDown(backend.dispose);
      addTearDown(room.dispose);
      addTearDown(local.clear);
      addTearDown(shaderController.dispose);

      // Mirrors ResonanseApp: the shader lives in MaterialApp.builder beneath
      // the Navigator, so every route (Home, full player, search) shares it.
      await tester.pumpWidget(
        MultiProvider(
          providers: <ChangeNotifierProvider<dynamic>>[
            ChangeNotifierProvider<BackendStatusService>.value(value: backend),
            ChangeNotifierProvider<RoomController>.value(value: room),
            ChangeNotifierProvider<LibraryController>.value(value: library),
            ChangeNotifierProvider<LocalPlayerController>.value(value: local),
          ],
          child: ShaderBackgroundScope(
            controller: shaderController,
            child: MaterialApp(
              builder: (BuildContext context, Widget? child) {
                return Stack(
                  fit: StackFit.expand,
                  children: <Widget>[const DefaultShaderBackground(), ?child],
                );
              },
              home: const HomeScreen(),
            ),
          ),
        ),
      );
      await _pumpUntilShaderLoaded(tester);

      expect(find.byType(HomeScreen), findsOneWidget);
      // Exactly one shader widget under the whole tree — HomeScreen no longer
      // paints a second, opaque copy over the app-level one.
      expect(find.byType(ShaderBackground), findsOneWidget);
      // ...and that single instance has a loaded program behind it.
      expect(_loadedShaderPaint(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the app-level shader follows the palette published by Home', (
    WidgetTester tester,
  ) async {
    final ShaderBackgroundController shaderController =
        ShaderBackgroundController();
    addTearDown(shaderController.dispose);

    await tester.pumpWidget(
      ShaderBackgroundScope(
        controller: shaderController,
        child: const MaterialApp(home: DefaultShaderBackground()),
      ),
    );
    await tester.pump();

    ShaderBackground shader = tester.widget<ShaderBackground>(
      find.byType(ShaderBackground),
    );
    expect(shader.colorMix, 0);
    expect(shader.color1, DefaultShaderBackground.color1);

    shaderController.value = const ShaderBackgroundPalette(
      color1: Color(0xFF2040A0),
      color2: Color(0xFF102050),
      color3: Color(0xFF4060C0),
      colorMix: 1,
      secondaryInfluence: 0.5,
      tertiaryInfluence: 0.25,
    );
    await tester.pump();

    shader = tester.widget<ShaderBackground>(find.byType(ShaderBackground));
    expect(shader.color1, const Color(0xFF2040A0));
    expect(shader.color2, const Color(0xFF102050));
    expect(shader.color3, const Color(0xFF4060C0));
    expect(shader.colorMix, 1);
    expect(shader.secondaryInfluence, 0.5);
    expect(shader.tertiaryInfluence, 0.25);

    // Releasing the publisher (HomeScreen unmounting on logout) returns the
    // background to the neutral palette used by onboarding and auth routes.
    shaderController.reset();
    await tester.pump();
    shader = tester.widget<ShaderBackground>(find.byType(ShaderBackground));
    expect(shader.colorMix, 0);
    expect(shader.color1, DefaultShaderBackground.color1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without a scope the default background stays neutral', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: DefaultShaderBackground()));
    await tester.pump();

    final ShaderBackground shader = tester.widget<ShaderBackground>(
      find.byType(ShaderBackground),
    );
    expect(shader.colorMix, 0);
    expect(tester.takeException(), isNull);
  });
}
