import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';
import 'package:resonanse/shared/widgets/shimmer_loading.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<PerformanceModeService> _lightModeService(bool enabled) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'performance.light_mode': enabled,
  });
  final PerformanceModeService service = PerformanceModeService();
  await service.load();
  return service;
}

void main() {
  testWidgets('light mode disables shimmer animation', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _lightModeService(true);
    await tester.pumpWidget(
      ChangeNotifierProvider<PerformanceModeService>.value(
        value: service,
        child: const MaterialApp(
          home: Scaffold(body: ShimmerLoading(child: Text('content'))),
        ),
      ),
    );

    await tester.pump();

    expect(find.byType(ShaderMask), findsNothing);
  });
}
