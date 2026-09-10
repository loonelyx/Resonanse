import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/shared/widgets/shader_background.dart';

Finder _loadedShaderPaint() => find.byWidgetPredicate(
  (Widget widget) =>
      widget is CustomPaint &&
      widget.painter?.runtimeType.toString() == '_ShaderPainter',
);

Future<void> _pumpUntilShaderPainted(WidgetTester tester) async {
  for (int attempt = 0; attempt < 30; attempt++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (_loadedShaderPaint().evaluate().isNotEmpty &&
        ShaderBackground.debugPaintCount > 0) {
      return;
    }
  }
}

Widget _host({
  required double colorMix,
  Color color1 = const Color(0xFF2040A0),
}) {
  return MaterialApp(
    home: SizedBox.expand(
      child: ShaderBackground(
        color1: color1,
        color2: const Color(0xFF102050),
        color3: const Color(0xFF4060C0),
        colorMix: colorMix,
      ),
    ),
  );
}

/// Pumps one second of fake time as 60 display frames and returns how many of
/// them repainted the shader.
Future<int> _paintsDuringOneSecond(WidgetTester tester) async {
  ShaderBackground.debugPaintCount = 0;
  for (int frame = 0; frame < 60; frame++) {
    await tester.pump(const Duration(microseconds: 16667));
  }
  return ShaderBackground.debugPaintCount;
}

Future<void> _tearDownHost(WidgetTester tester) async {
  await tester.pumpWidget(const MaterialApp(home: SizedBox.expand()));
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'an idle animating background repaints at ~30 Hz, not per vsync',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      ShaderBackground.debugPaintCount = 0;

      await tester.pumpWidget(_host(colorMix: 1));
      await _pumpUntilShaderPainted(tester);
      expect(_loadedShaderPaint(), findsOneWidget);

      final int paints = await _paintsDuringOneSecond(tester);
      // The display offered 60 frames; the texture must have been refreshed on
      // roughly every other one. The upper bound is the point of the test — a
      // vsync-driven ticker repaints all 60.
      expect(paints, lessThanOrEqualTo(31));
      expect(paints, greaterThanOrEqualTo(25));
      expect(tester.takeException(), isNull);

      await _tearDownHost(tester);
    },
  );

  testWidgets('a neutral background schedules no repaints at all', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    ShaderBackground.debugPaintCount = 0;

    await tester.pumpWidget(_host(colorMix: 0));
    await _pumpUntilShaderPainted(tester);

    final int paints = await _paintsDuringOneSecond(tester);
    expect(paints, 0);
    expect(tester.takeException(), isNull);

    await _tearDownHost(tester);
  });

  testWidgets('stopping the animation leaves no timer behind', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(colorMix: 1));
    await _pumpUntilShaderPainted(tester);

    await tester.pumpWidget(_host(colorMix: 0));
    // pumpAndSettle would hang forever if a periodic timer were still armed.
    await tester.pumpAndSettle();

    final int paints = await _paintsDuringOneSecond(tester);
    expect(paints, 0);
    expect(tester.takeException(), isNull);

    await _tearDownHost(tester);
  });
}
