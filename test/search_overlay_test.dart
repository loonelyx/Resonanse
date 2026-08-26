import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';
import 'package:resonanse/shared/widgets/search_overlay.dart';

void main() {
  test('playback counts use compact Russian formatting', () {
    expect(formatPlaybackCount(999), '999');
    expect(formatPlaybackCount(1200), '1,2 тыс.');
    expect(formatPlaybackCount(1500000), '1,5 млн');
    expect(formatPlaybackCount(-1), '0');
  });

  test('track duration has no leading zero in minutes', () {
    expect(
      formatTrackDuration(const Duration(minutes: 2, seconds: 28)),
      '2:28',
    );
    expect(formatTrackDuration(const Duration(seconds: 7)), '0:07');
    expect(
      formatTrackDuration(const Duration(minutes: 62, seconds: 3)),
      '62:03',
    );
  });

  testWidgets('selected category indicator slides between filters', (
    WidgetTester tester,
  ) async {
    final TextEditingController controller = TextEditingController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchOverlay(
          animation: const AlwaysStoppedAnimation<double>(1),
          searchController: controller,
        ),
      ),
    );
    await tester.pump();

    final Finder indicator = find.byKey(
      const ValueKey<String>('search-category-indicator'),
    );
    final Finder categoryBar = find.byKey(
      const ValueKey<String>('search-category-bar'),
    );
    final Finder input = find.byKey(
      const ValueKey<String>('search-overlay-input'),
    );
    expect(searchCategoryBarHeight, 36);
    expect(tester.getSize(categoryBar).height, 36);
    expect(tester.getSize(input).height, searchFieldExpandedHeight);
    final double initialLeft = tester.getTopLeft(indicator).dx;

    await tester.tap(find.text('Комнаты'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final double middleLeft = tester.getTopLeft(indicator).dx;
    await tester.pump(const Duration(milliseconds: 65));
    final double finalLeft = tester.getTopLeft(indicator).dx;

    expect(middleLeft, greaterThan(initialLeft));
    expect(finalLeft, greaterThan(middleLeft));
  });

  testWidgets('search fades smoothly into the Android navigation area', (
    WidgetTester tester,
  ) async {
    final TextEditingController controller = TextEditingController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchOverlay(
          animation: const AlwaysStoppedAnimation<double>(1),
          searchController: controller,
        ),
      ),
    );
    await tester.pump();

    final Finder fade = find.byKey(
      const ValueKey<String>('search-bottom-navigation-fade'),
    );
    final DecoratedBox box = tester.widget<DecoratedBox>(fade);
    final LinearGradient gradient =
        (box.decoration as BoxDecoration).gradient! as LinearGradient;

    expect(gradient.begin, Alignment.topCenter);
    expect(gradient.end, Alignment.bottomCenter);
    expect(gradient.colors.first.a, 0);
    expect(gradient.colors.last.a, greaterThan(0.8));
    final Iterable<IgnorePointer> pointerLayers = tester
        .widgetList<IgnorePointer>(
          find.ancestor(of: fade, matching: find.byType(IgnorePointer)),
        );
    expect(pointerLayers.any((IgnorePointer layer) => layer.ignoring), isTrue);
  });

  testWidgets('saved query opens without keyboard until the field is tapped', (
    WidgetTester tester,
  ) async {
    final TextEditingController controller = TextEditingController(
      text: 'saved query',
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchOverlay(
          animation: const AlwaysStoppedAnimation<double>(1),
          searchController: controller,
          autofocus: false,
          initialQuery: 'saved query',
          initialTracks: const <CatalogTrack>[
            CatalogTrack(
              id: 'soundcloud_42',
              provider: 'soundcloud',
              title: 'Saved track',
              artist: 'Artist',
              storageState: 'remote',
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    final Finder input = find.byKey(
      const ValueKey<String>('search-overlay-input'),
    );
    expect(find.text('Saved track'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);

    await tester.tap(input);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('tap on empty results area closes the search overlay', (
    WidgetTester tester,
  ) async {
    final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
    final TextEditingController controller = TextEditingController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );
    navigatorKey.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => SearchOverlay(
          animation: const AlwaysStoppedAnimation<double>(1),
          searchController: controller,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder dismissArea = find.byKey(
      const ValueKey<String>('search-results-dismiss-area'),
    );
    final Rect area = tester.getRect(dismissArea);
    await tester.tapAt(Offset(area.left + 20, area.bottom - 20));
    await tester.pumpAndSettle();

    expect(find.byType(SearchOverlay), findsNothing);
  });

  testWidgets('taps in both app-bar corners close the search overlay', (
    WidgetTester tester,
  ) async {
    final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
    final TextEditingController controller = TextEditingController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );

    Future<void> openSearch() async {
      navigatorKey.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => SearchOverlay(
            animation: const AlwaysStoppedAnimation<double>(1),
            searchController: controller,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SearchOverlay), findsOneWidget);
    }

    await openSearch();
    await tester.tapAt(const Offset(20, 24));
    await tester.pumpAndSettle();
    expect(find.byType(SearchOverlay), findsNothing);

    await openSearch();
    final double screenWidth =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;
    await tester.tapAt(Offset(screenWidth - 20, 24));
    await tester.pumpAndSettle();
    expect(find.byType(SearchOverlay), findsNothing);
  });
}
