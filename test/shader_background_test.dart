import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/shared/widgets/shader_background.dart';

Widget _host({required double colorMix, required bool lowPerformanceMode}) {
  return MaterialApp(
    home: SizedBox.expand(
      child: ShaderBackground(
        color1: Colors.white,
        color2: Colors.red,
        color3: Colors.black,
        colorMix: colorMix,
        lowPerformanceMode: lowPerformanceMode,
      ),
    ),
  );
}

void main() {
  testWidgets('shader renders and switches between idle and active quality', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(_host(colorMix: 0, lowPerformanceMode: false));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(_host(colorMix: 1, lowPerformanceMode: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(_host(colorMix: 0, lowPerformanceMode: true));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
