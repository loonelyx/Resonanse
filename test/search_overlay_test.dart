import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:resonanse/core/utils/catalog_service.dart';
import 'package:resonanse/core/utils/soundcloud_client.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';
import 'package:resonanse/shared/widgets/search_overlay.dart';

const String _clientId = 'abcdefghijklmnopqrstuvwxyz012345';

String _bootstrapHtml() =>
    '<script id="__NEXT_DATA__" type="application/json">'
    '${jsonEncode(<String, dynamic>{
      'runtimeConfig': <String, dynamic>{'clientId': _clientId},
    })}'
    '</script>';

Map<String, dynamic> _trackJson(int id) => <String, dynamic>{
  'id': id,
  'kind': 'track',
  'title': 'Result $id',
  'permalink_url': 'https://soundcloud.com/artist/track-$id',
  'streamable': true,
  'duration': 180000,
  'full_duration': 180000,
  'user': <String, dynamic>{'username': 'Artist'},
  'media': <String, dynamic>{
    'transcodings': <Map<String, dynamic>>[
      <String, dynamic>{
        'url': 'https://api-v2.soundcloud.com/media/$id/progressive',
        'format': <String, dynamic>{
          'protocol': 'progressive',
          'mime_type': 'audio/mpeg',
        },
      },
    ],
  },
};

/// A SoundCloud stand-in whose page responses can be scripted per offset.
MockClient _scriptedSoundCloud(int Function(int offset) statusForOffset) {
  return MockClient((http.Request request) async {
    if (request.url.host == 'm.soundcloud.com') {
      return http.Response(
        _bootstrapHtml(),
        200,
        headers: <String, String>{'content-type': 'text/html'},
      );
    }
    final int offset = int.parse(request.url.queryParameters['offset'] ?? '0');
    final int status = statusForOffset(offset);
    if (status != 200) return http.Response('nope', status);
    final int limit = int.parse(request.url.queryParameters['limit'] ?? '20');
    final bool last = offset >= 40; // two real pages, then the end
    return http.Response(
      jsonEncode(<String, dynamic>{
        'collection': last
            ? <Map<String, dynamic>>[]
            : List<Map<String, dynamic>>.generate(
                limit,
                (int index) => _trackJson(offset + index + 1),
              ),
        if (!last)
          'next_href':
              'https://api-v2.soundcloud.com/search/tracks?offset=${offset + limit}',
      }),
      200,
      headers: <String, String>{'content-type': 'application/json'},
    );
  });
}

void main() {
  tearDown(CatalogService.resetSoundCloudClientForTesting);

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
          initialFeed: const SearchFeedSnapshot(
            query: 'saved query',
            tracks: <CatalogTrack>[
              CatalogTrack(
                id: 'soundcloud_42',
                provider: 'soundcloud',
                title: 'Saved track',
                artist: 'Artist',
                storageState: 'remote',
              ),
            ],
            nextOffset: null,
            exhausted: true,
            loadedPages: 1,
          ),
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

  List<CatalogTrack> manyTracks(int count) => List<CatalogTrack>.generate(
    count,
    (int index) => CatalogTrack(
      id: 'soundcloud_$index',
      provider: 'soundcloud',
      title: 'Track number $index',
      artist: 'Artist $index',
      storageState: 'remote',
    ),
  );

  testWidgets('a restored feed reopens at the previous scroll position', (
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
          initialFeed: SearchFeedSnapshot(
            query: 'saved query',
            tracks: manyTracks(40),
            nextOffset: 40,
            exhausted: false,
            loadedPages: 2,
            scrollOffset: 640,
          ),
        ),
      ),
    );
    await tester.pump();

    final ListView results = tester.widget<ListView>(find.byType(ListView));
    expect(results.controller!.offset, 640);
    // The first rows are scrolled away; a row from further down is on screen.
    expect(find.text('Track number 0'), findsNothing);
    expect(find.textContaining('Track number 1'), findsWidgets);
  });

  testWidgets(
    'collapsing the overlay hands back the whole feed and its scroll',
    (WidgetTester tester) async {
      final TextEditingController controller = TextEditingController(
        text: 'saved query',
      );
      addTearDown(controller.dispose);
      SearchFeedSnapshot? reported;

      await tester.pumpWidget(
        MaterialApp(
          home: SearchOverlay(
            animation: const AlwaysStoppedAnimation<double>(1),
            searchController: controller,
            autofocus: false,
            initialFeed: SearchFeedSnapshot(
              query: 'saved query',
              tracks: manyTracks(40),
              nextOffset: 40,
              exhausted: false,
              loadedPages: 2,
            ),
            onFeedChanged: (SearchFeedSnapshot feed) => reported = feed,
          ),
        ),
      );
      await tester.pump();

      final ListView results = tester.widget<ListView>(find.byType(ListView));
      results.controller!.jumpTo(500);
      await tester.pump();

      // Closing the overlay (route popped, widget disposed) must report the
      // full feed — not just the first page — together with the scroll offset,
      // so the next open resumes exactly where the user left off.
      await tester.pumpWidget(const MaterialApp(home: SizedBox.expand()));
      await tester.pump();

      expect(reported, isNotNull);
      expect(reported!.query, 'saved query');
      expect(reported!.tracks, hasLength(40));
      expect(reported!.nextOffset, 40);
      expect(reported!.loadedPages, 2);
      expect(reported!.scrollOffset, closeTo(500, 0.5));
    },
  );

  testWidgets('a failed first page offers a retry instead of a dead end', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    int firstPageStatus = 500;
    CatalogService.soundCloudClientForTesting = SoundCloudClient(
      httpClient: _scriptedSoundCloud(
        (int offset) => offset == 0 ? firstPageStatus : 200,
      ),
    );
    final TextEditingController controller = TextEditingController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchOverlay(
          animation: const AlwaysStoppedAnimation<double>(1),
          searchController: controller,
          autofocus: false,
        ),
      ),
    );
    controller.text = 'resonanse';
    await tester.pump(const Duration(milliseconds: 400)); // debounce
    await tester.pump();

    final Finder retry = find.byKey(const ValueKey<String>('search-retry'));
    expect(find.textContaining('SoundCloud'), findsWidgets);
    expect(retry, findsOneWidget);

    firstPageStatus = 200;
    await tester.tap(retry);
    await tester.pump();
    await tester.pump();
    expect(find.text('Result 1'), findsOneWidget);
    expect(retry, findsNothing);
    // Let the two-page background prefetch settle before the test ends.
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a failed page keeps the feed open and retries on demand', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    int secondPageStatus = 500;
    CatalogService.soundCloudClientForTesting = SoundCloudClient(
      httpClient: _scriptedSoundCloud(
        (int offset) => offset == 20 ? secondPageStatus : 200,
      ),
    );
    final TextEditingController controller = TextEditingController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchOverlay(
          animation: const AlwaysStoppedAnimation<double>(1),
          searchController: controller,
          autofocus: false,
        ),
      ),
    );
    controller.text = 'resonanse';
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('Result 1'), findsOneWidget);

    // Scroll to the end: the next page fails.
    final ListView results = tester.widget<ListView>(find.byType(ListView));
    results.controller!.jumpTo(results.controller!.position.maxScrollExtent);
    await tester.pump();
    await tester.pump();

    final Finder retryTail = find.byKey(
      const ValueKey<String>('search-load-more-retry'),
    );
    expect(retryTail, findsOneWidget);
    expect(find.text('Result 20'), findsOneWidget);
    expect(find.text('Result 21'), findsNothing);

    // A single flaky page used to end pagination for good; now it retries.
    secondPageStatus = 200;
    await tester.tap(retryTail);
    await tester.pump();
    await tester.pump();
    results.controller!.jumpTo(results.controller!.position.maxScrollExtent);
    await tester.pump();
    // The second page is now part of the feed: its last row is on screen.
    expect(find.text('Result 40'), findsOneWidget);
    expect(retryTail, findsNothing);
    await tester.pump(const Duration(seconds: 1));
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
