import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';
import 'package:resonanse/shared/widgets/performance_settings_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(PerformanceModeService service) {
  return MultiProvider(
    providers: <ChangeNotifierProvider<PerformanceModeService>>[
      ChangeNotifierProvider<PerformanceModeService>.value(value: service),
    ],
    child: MaterialApp(
      home: Builder(
        builder: (BuildContext context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => showPerformanceSettingsSheet(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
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

Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sheet shows the weak-devices toggle bound to the service', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(false);

    await tester.pumpWidget(_wrap(service));
    await _openSheet(tester);

    expect(find.text('Для слабых устройств'), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
  });

  testWidgets('toggling updates the service immediately', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(false);

    await tester.pumpWidget(_wrap(service));
    await _openSheet(tester);

    await tester.tap(find.byType(SwitchListTile));
    await tester.pump();

    expect(service.lightModeEnabled, isTrue);
    expect(service.effectsDisabled, isTrue);
  });

  testWidgets('sheet reflects an already-enabled light mode', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(true);

    await tester.pumpWidget(_wrap(service));
    await _openSheet(tester);

    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
  });
}
