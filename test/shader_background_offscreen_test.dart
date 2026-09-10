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

Widget _host({required double resolutionScale}) {
  return MaterialApp(
    home: SizedBox.expand(
      child: ShaderBackground(
        color1: const Color(0xFF2040A0),
        color2: const Color(0xFF102050),
        color3: const Color(0xFF4060C0),
        colorMix: 1,
        resolutionScale: resolutionScale,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('offscreen texture size is the logical size scaled and rounded up', () {
    expect(
      ShaderBackground.offscreenTextureSize(const Size(1080, 2400), 1 / 3),
      const Size(360, 800),
    );
    // Rounding up never leaves an uncovered strip at the right/bottom edge.
    expect(
      ShaderBackground.offscreenTextureSize(const Size(1079, 2399), 1 / 3),
      const Size(360, 800),
    );
    expect(
      ShaderBackground.offscreenTextureSize(const Size(360, 720), 1 / 2),
      const Size(180, 360),
    );
    // A degenerate layout still yields a valid 1x1 texture.
    expect(
      ShaderBackground.offscreenTextureSize(Size.zero, 1 / 3),
      const Size(1, 1),
    );
    expect(
      ShaderBackground.offscreenTextureSize(const Size(360, 720), 1),
      const Size(360, 720),
    );
  });

  testWidgets('the field is rendered into a texture of size / scale', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    ShaderBackground.debugPaintCount = 0;
    ShaderBackground.debugLastOffscreenTextureSize = null;

    await tester.pumpWidget(_host(resolutionScale: 1 / 3));
    await _pumpUntilShaderPainted(tester);

    expect(_loadedShaderPaint(), findsOneWidget);
    expect(ShaderBackground.debugPaintCount, greaterThan(0));
    expect(
      ShaderBackground.debugLastOffscreenTextureSize,
      const Size(120, 240),
    );
    expect(tester.takeException(), isNull);

    // Stop the animation before the test ends so no timer outlives it.
    await tester.pumpWidget(const MaterialApp(home: SizedBox.expand()));
    await tester.pump();
  });

  testWidgets('a scale of 1 keeps the direct single-pass path', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    ShaderBackground.debugPaintCount = 0;
    ShaderBackground.debugLastOffscreenTextureSize = null;

    await tester.pumpWidget(_host(resolutionScale: 1));
    await _pumpUntilShaderPainted(tester);

    expect(ShaderBackground.debugPaintCount, greaterThan(0));
    expect(ShaderBackground.debugLastOffscreenTextureSize, isNull);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const MaterialApp(home: SizedBox.expand()));
    await tester.pump();
  });
}
