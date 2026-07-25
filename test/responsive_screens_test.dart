import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/app/app.dart';

void main() {
  Future<void> pumpSetupScreen(
    WidgetTester tester, {
    required Size size,
    required double textScale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: UsernameSetupScreen(onCompleted: (_) {}),
        ),
      ),
    );
  }

  testWidgets('profile setup remains usable on a small screen', (
    WidgetTester tester,
  ) async {
    await pumpSetupScreen(tester, size: const Size(320, 568), textScale: 1);

    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Продолжить'));
    expect(find.text('Продолжить'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile setup supports large accessibility text', (
    WidgetTester tester,
  ) async {
    await pumpSetupScreen(tester, size: const Size(320, 568), textScale: 2);

    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Продолжить'));
    expect(tester.takeException(), isNull);
  });
}
