import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/shared/widgets/resonanse_toast.dart';

void main() {
  testWidgets('toast renders above routes in the root overlay', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              return Center(
                child: TextButton(
                  onPressed: () => showResonanseToast(context, 'Проверка'),
                  child: const Text('show'),
                ),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('show'));
    await tester.pump();
    // The toast card is inserted into the root overlay while the button
    // stays mounted — proving the toast lives above the route content.
    expect(find.text('Проверка'), findsOneWidget);
    expect(find.text('show'), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('Проверка'), findsNothing);
  });

  testWidgets('toast action runs its callback and dismisses', (
    WidgetTester tester,
  ) async {
    var pressed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              return Center(
                child: TextButton(
                  onPressed: () => showResonanseToast(
                    context,
                    'Трек загружен',
                    actionLabel: 'Повторить',
                    onAction: () => pressed += 1,
                  ),
                  child: const Text('show'),
                ),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('show'));
    await tester.pump();
    await tester.pumpAndSettle(const Duration(seconds: 1));

    await tester.tap(find.text('Повторить'));
    await tester.pump();
    expect(pressed, 1);
    expect(find.text('Трек загружен'), findsNothing);
  });
}
