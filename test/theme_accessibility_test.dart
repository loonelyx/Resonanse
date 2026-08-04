import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/app/theme.dart';

double _relativeLuminance(Color color) => color.computeLuminance();

double _contrastRatio(Color first, Color second) {
  final double light = _relativeLuminance(first);
  final double dark = _relativeLuminance(second);
  final double lighter = light > dark ? light : dark;
  final double darker = light > dark ? dark : light;
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  test('primary button text meets WCAG AA normal-text contrast', () {
    final ColorScheme colors = buildResonanseDarkTheme().colorScheme;

    expect(
      _contrastRatio(colors.primary, colors.onPrimary),
      greaterThanOrEqualTo(4.5),
    );
  });

  testWidgets('themed icon buttons keep a 48x48 Android tap target', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildResonanseDarkTheme(),
        home: Scaffold(
          body: Center(
            child: IconButton(
              tooltip: 'Действие',
              onPressed: () {},
              icon: const Icon(Icons.add),
            ),
          ),
        ),
      ),
    );

    final Size size = tester.getSize(find.byTooltip('Действие'));
    expect(size.width, greaterThanOrEqualTo(48));
    expect(size.height, greaterThanOrEqualTo(48));
  });
}
