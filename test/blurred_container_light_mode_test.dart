import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';
import 'package:resonanse/shared/widgets/blurred_container.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<PerformanceModeService> _serviceWithMode(bool lightMode) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'performance.light_mode': lightMode,
  });
  final PerformanceModeService service = PerformanceModeService();
  await service.load();
  return service;
}

Widget _wrap(PerformanceModeService service) {
  return MultiProvider(
    providers: <ChangeNotifierProvider<PerformanceModeService>>[
      ChangeNotifierProvider<PerformanceModeService>.value(value: service),
    ],
    child: const MaterialApp(
      home: Scaffold(
        body: Center(
          child: BlurredContainer(
            sigma: 10,
            child: SizedBox(width: 100, height: 50),
          ),
        ),
      ),
    ),
  );
}

Finder _backdropFilter() => find.byType(BackdropFilter);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('works without a PerformanceModeService provider', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: BlurredContainer(
              sigma: 10,
              child: SizedBox(width: 100, height: 50),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Without the service in scope the full-effects appearance is kept.
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('keeps the backdrop blur when light mode is off', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(false);

    await tester.pumpWidget(_wrap(service));
    await tester.pump();

    expect(_backdropFilter(), findsOneWidget);
  });

  testWidgets('drops the backdrop filter in light mode', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(true);

    await tester.pumpWidget(_wrap(service));
    await tester.pump();

    expect(_backdropFilter(), findsNothing);
    // The container still renders its content with the solid fill.
    expect(find.byType(SizedBox), findsWidgets);
  });

  testWidgets('reacts to the toggle at runtime', (WidgetTester tester) async {
    final PerformanceModeService service = await _serviceWithMode(false);
    await tester.pumpWidget(_wrap(service));
    await tester.pump();
    expect(_backdropFilter(), findsOneWidget);

    await service.setLightMode(true);
    await tester.pump();

    expect(_backdropFilter(), findsNothing);
  });
}
