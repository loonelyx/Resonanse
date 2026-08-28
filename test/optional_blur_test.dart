import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';
import 'package:resonanse/shared/widgets/optional_blur.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<PerformanceModeService> _serviceWithMode(bool lightMode) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'performance.light_mode': lightMode,
  });
  final PerformanceModeService service = PerformanceModeService();
  await service.load();
  return service;
}

Widget _wrap(PerformanceModeService service, Widget child) {
  return MultiProvider(
    providers: <ChangeNotifierProvider<PerformanceModeService>>[
      ChangeNotifierProvider<PerformanceModeService>.value(value: service),
    ],
    child: MaterialApp(
      home: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('applies the backdrop blur when heavy effects are allowed', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(false);

    await tester.pumpWidget(
      _wrap(
        service,
        OptionalBlur(
          sigma: 9,
          child: Container(color: Colors.black.withValues(alpha: 0.3)),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('renders the bare child when light mode is on', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(true);

    await tester.pumpWidget(
      _wrap(
        service,
        OptionalBlur(
          sigma: 9,
          child: Container(color: Colors.black.withValues(alpha: 0.3)),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byType(OptionalBlur), findsOneWidget);
  });
}
