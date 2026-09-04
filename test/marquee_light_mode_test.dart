import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';
import 'package:resonanse/features/profile/widgets/marquee_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('light mode disables marquee scrolling', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'performance.light_mode': true,
    });
    final PerformanceModeService service = PerformanceModeService();
    await service.load();

    await tester.pumpWidget(
      ChangeNotifierProvider<PerformanceModeService>.value(
        value: service,
        child: const MaterialApp(
          home: Scaffold(
            body: MarqueeText(
              text: 'A very long artist name that normally scrolls forever',
              style: TextStyle(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(
      find.text('A very long artist name that normally scrolls forever'),
      findsOneWidget,
    );
  });
}
