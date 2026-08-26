import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';
import 'package:resonanse/shared/widgets/shader_background.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(PerformanceModeService service, Widget child) {
  return MultiProvider(
    providers: <ChangeNotifierProvider<PerformanceModeService>>[
      ChangeNotifierProvider<PerformanceModeService>.value(value: service),
    ],
    child: MaterialApp(home: Scaffold(body: child)),
  );
}

Future<PerformanceModeService> _serviceWithMode(bool lightMode) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'performance.light_mode': lightMode,
  });
  final PerformanceModeService service = PerformanceModeService();
  await service.load();
  return service;
}

const Color _darkFillColor = Color(0xFF141414);

Finder _darkFill() => find.byWidgetPredicate(
      (Widget widget) => widget is ColoredBox && widget.color == _darkFillColor,
    );

// _ShaderPainter is private to the widget file; matching the runtime type by
// name keeps the assertion precise without widening the API for tests.
Finder _shaderPaint() => find.byWidgetPredicate(
      (Widget widget) =>
          widget is CustomPaint &&
          widget.painter?.runtimeType.toString() == '_ShaderPainter',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('renders a solid dark fill instead of the shader in light mode',
      (WidgetTester tester) async {
    final PerformanceModeService service = await _serviceWithMode(true);

    await tester.pumpWidget(
      _wrap(
        service,
        const ShaderBackground(
          color1: Color(0xFF111111),
          color2: Color(0xFF222222),
          color3: Color(0xFF333333),
          colorMix: 1,
        ),
      ),
    );
    await tester.pump();

    expect(_shaderPaint(), findsNothing);
    expect(_darkFill(), findsOneWidget);
  });

  testWidgets('keeps the shader path when light mode is off',
      (WidgetTester tester) async {
    final PerformanceModeService service = await _serviceWithMode(false);

    await tester.pumpWidget(
      _wrap(
        service,
        const ShaderBackground(
          color1: Color(0xFF111111),
          color2: Color(0xFF222222),
          color3: Color(0xFF333333),
          colorMix: 0,
        ),
      ),
    );
    await tester.pump();

    // The shader program itself cannot load inside widget tests, so the
    // widget shows its empty placeholder — the point is that it does NOT
    // collapse to the solid fill.
    expect(_darkFill(), findsNothing);
  });

  testWidgets('switching the toggle swaps fill and paint live',
      (WidgetTester tester) async {
    final PerformanceModeService service = await _serviceWithMode(false);
    await tester.pumpWidget(
      _wrap(
        service,
        const ShaderBackground(
          color1: Color(0xFF111111),
          color2: Color(0xFF222222),
          color3: Color(0xFF333333),
          colorMix: 0,
        ),
      ),
    );
    await tester.pump();
    expect(_darkFill(), findsNothing);

    await service.setLightMode(true);
    await tester.pump();

    expect(_shaderPaint(), findsNothing);
    expect(_darkFill(), findsOneWidget);
  });

  testWidgets('DefaultShaderBackground uses the same dark fill in light mode',
      (WidgetTester tester) async {
    final PerformanceModeService service = await _serviceWithMode(true);

    await tester.pumpWidget(_wrap(service, const DefaultShaderBackground()));
    await tester.pump();

    expect(_shaderPaint(), findsNothing);
    expect(_darkFill(), findsWidgets);
  });
}
