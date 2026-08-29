import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';
import 'package:resonanse/shared/widgets/blurred_container.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A grouped [BlurredContainer] must share one backdrop with its siblings.
///
/// Each ungrouped `BackdropFilter` samples and blurs the backdrop on its own, so
/// a screen of glass panels pays one full blur pass per panel per frame. Panels
/// that share a `BackdropKey` are blurred once by the engine, which is the whole
/// point of opting in — and a regression here is invisible on screen, since the
/// result looks identical either way.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  RenderBackdropFilter renderFilter(WidgetTester tester) =>
      tester.renderObject<RenderBackdropFilter>(find.byType(BackdropFilter));

  testWidgets('a grouped container adopts the enclosing group key', (
    WidgetTester tester,
  ) async {
    final BackdropKey key = BackdropKey();

    await tester.pumpWidget(
      MaterialApp(
        home: BackdropGroup(
          backdropKey: key,
          child: const BlurredContainer(
            grouped: true,
            sigma: 10,
            child: SizedBox.square(dimension: 40),
          ),
        ),
      ),
    );

    expect(renderFilter(tester).backdropKey, key);
  });

  testWidgets('siblings in one group share a single backdrop key', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: BackdropGroup(
          child: Column(
            children: const <Widget>[
              BlurredContainer(
                grouped: true,
                sigma: 10,
                child: SizedBox.square(dimension: 40),
              ),
              BlurredContainer(
                grouped: true,
                sigma: 10,
                child: SizedBox.square(dimension: 40),
              ),
            ],
          ),
        ),
      ),
    );

    final List<RenderBackdropFilter> renders = tester
        .renderObjectList<RenderBackdropFilter>(find.byType(BackdropFilter))
        .toList();
    expect(renders, hasLength(2));
    expect(renders.first.backdropKey, isNotNull);
    expect(renders.first.backdropKey, renders.last.backdropKey);
  });

  testWidgets('an ungrouped container keeps its own backdrop', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: BackdropGroup(
          child: const BlurredContainer(
            sigma: 10,
            child: SizedBox.square(dimension: 40),
          ),
        ),
      ),
    );

    expect(renderFilter(tester).backdropKey, isNull);
  });

  // Grouping must not resurrect the blur when the user has turned effects off:
  // collapsing to a plain fill is the whole point of the low-performance mode.
  testWidgets('a grouped container still collapses in light mode', (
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
        child: MaterialApp(
          home: BackdropGroup(
            child: const BlurredContainer(
              grouped: true,
              sigma: 10,
              child: SizedBox.square(dimension: 40),
            ),
          ),
        ),
      ),
    );

    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('sigma zero paints no filter at all', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: BlurredContainer(sigma: 0, child: SizedBox.square(dimension: 40)),
      ),
    );

    expect(find.byType(BackdropFilter), findsNothing);
  });

  // The design is fixed: grouping may change how often the blur runs, never how
  // strong it looks.
  testWidgets('grouping does not change the requested sigma', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: BackdropGroup(
          child: Column(
            children: const <Widget>[
              BlurredContainer(
                sigma: 18,
                child: SizedBox.square(dimension: 40),
              ),
              BlurredContainer(
                grouped: true,
                sigma: 18,
                child: SizedBox.square(dimension: 40),
              ),
            ],
          ),
        ),
      ),
    );

    final List<BackdropFilter> filters = tester
        .widgetList<BackdropFilter>(find.byType(BackdropFilter))
        .toList();
    expect(filters, hasLength(2));
    expect(filters.first.filter.toString(), contains('18.0, 18.0'));
    expect(filters.last.filter.toString(), filters.first.filter.toString());
  });
}
