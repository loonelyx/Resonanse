import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Counts how many times its child subtree is rebuilt.
class _RebuildCounter extends StatefulWidget {
  const _RebuildCounter({required this.child, super.key});

  final Widget child;

  @override
  State<_RebuildCounter> createState() => _RebuildCounterState();
}

class _RebuildCounterState extends State<_RebuildCounter> {
  int builds = 0;

  @override
  Widget build(BuildContext context) {
    builds++;
    return widget.child;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ShaderBackground's own per-frame behaviour needs a real FragmentProgram, so
  // it is exercised on device rather than here: in a widget test the asset
  // never loads and the ticker would keep the test alive forever. What is
  // covered here is the flag every blurred surface reads, which used to rebuild
  // all of them on any service notification.
  const Key probeKey = Key('effects-probe');
  const Color effectsOn = Color(0xFFFFFFFF);
  const Color effectsOff = Color(0xFF000000);

  Color probeColor(WidgetTester tester) =>
      tester.widget<ColoredBox>(find.byKey(probeKey)).color;

  testWidgets('a notification that does not flip the flag rebuilds nothing', (
    WidgetTester tester,
  ) async {
    // setLightMode persists through shared_preferences; without the mock the
    // platform channel never answers and the test hangs.
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final PerformanceModeService service = PerformanceModeService();
    addTearDown(service.dispose);
    final GlobalKey<_RebuildCounterState> counterKey =
        GlobalKey<_RebuildCounterState>();

    await tester.pumpWidget(
      ChangeNotifierProvider<PerformanceModeService>.value(
        value: service,
        child: MaterialApp(
          home: _RebuildCounter(
            key: counterKey,
            child: Builder(
              builder: (BuildContext context) {
                return ColoredBox(
                  key: probeKey,
                  color: performanceEffectsDisabled(context)
                      ? effectsOff
                      : effectsOn,
                );
              },
            ),
          ),
        ),
      ),
    );
    final int buildsAfterMount = counterKey.currentState!.builds;
    expect(probeColor(tester), effectsOn);

    // A notification that leaves effectsDisabled untouched must not rebuild.
    service.notifyListeners();
    await tester.pump();
    expect(counterKey.currentState!.builds, buildsAfterMount);
    expect(probeColor(tester), effectsOn);

    // Flipping it must still take effect.
    await service.setLightMode(true);
    await tester.pump();
    expect(probeColor(tester), effectsOff);
  });

  testWidgets('the flag is readable without a provider in place', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) {
            expect(performanceEffectsDisabled(context), isFalse);
            expect(performanceEffectsDisabledDependency(context), isFalse);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
  });
}
