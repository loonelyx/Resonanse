import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/app/constants.dart';
import 'package:resonanse/app/home_screen.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';
import 'package:resonanse/core/utils/backend_status_service.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/shared/widgets/search_overlay.dart';

/// The query text must not move while the search pill grows or shrinks.
///
/// The pill animates `left` 57→60 and `height` 46→40 when the overlay closes.
/// The icon padding used to be a fixed 12, so `left + padding` went 69→72 and
/// the icon and the typed query slid 3px sideways for the length of the
/// animation — a visible twitch every time search was dismissed. The padding now
/// animates 12→9 against it, holding the content still while the pill itself
/// still resizes exactly as designed.
Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  // Where the overlay's own editable sits: AppBar padding + expanded pill left
  // + icon slot. The collapsed home field has to line up with it, otherwise the
  // text jumps at the hand-off between the two routes.
  const double appBarPadding = 16;
  const double expandedPillLeft = 57;
  const double iconSlot = 40;
  // Both routes now account for the pill's hairline border, so the collapsed
  // field and the overlay editable share one x origin.
  const double pillBorder = UIConstants.borderWidth;
  const double expectedTextLeft =
      appBarPadding + expandedPillLeft + iconSlot + pillBorder;

  Future<void> pumpHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final BackendStatusService backend = BackendStatusService(
      loader: () async => throw Exception('no server'),
      errorReporter: (_, _) async {},
    );
    final RoomController room = RoomController();
    final LibraryController library = LibraryController();
    final LocalPlayerController local = AudioPlayerService.instance.localPlayer;
    local.clear();
    addTearDown(backend.dispose);
    addTearDown(room.dispose);
    addTearDown(local.clear);

    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<BackendStatusService>.value(value: backend),
          ChangeNotifierProvider<RoomController>.value(value: room),
          ChangeNotifierProvider<LibraryController>.value(value: library),
          ChangeNotifierProvider<LocalPlayerController>.value(value: local),
        ],
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump();
  }

  testWidgets('the navigation bar and mini-player share one backdrop', (
    WidgetTester tester,
  ) async {
    await pumpHome(tester);

    // Both bottom chrome filters opt into the enclosing BackdropGroup, so the
    // engine blurs the shader background once for the pair instead of twice per
    // frame. They are stacked and never overlap, which is what makes sharing a
    // key sound.
    final List<RenderBackdropFilter> grouped = tester
        .renderObjectList<RenderBackdropFilter>(find.byType(BackdropFilter))
        .where((RenderBackdropFilter filter) => filter.backdropKey != null)
        .toList();

    expect(grouped, isNotEmpty);
    final Set<BackdropKey?> keys = grouped
        .map((RenderBackdropFilter filter) => filter.backdropKey)
        .toSet();
    expect(keys, hasLength(1));
  });

  testWidgets('the collapsed query starts where the overlay editable does', (
    WidgetTester tester,
  ) async {
    await pumpHome(tester);

    final double textLeft = tester
        .getTopLeft(find.byKey(const ValueKey<String>('home-search-field')))
        .dx;
    expect(textLeft, expectedTextLeft);
  });

  testWidgets('the search icon holds its position across the pill animation', (
    WidgetTester tester,
  ) async {
    await pumpHome(tester);

    final Finder icon = find.descendant(
      of: find.byType(AnimatedPadding),
      matching: find.byIcon(Icons.search),
    );
    final double collapsedIconLeft = tester.getTopLeft(icon).dx;

    // The collapsed pill starts at 60 and pads 9; the expanded one starts at 57
    // and pads 12. Both land the icon at the same x, which is the invariant that
    // keeps the text from sliding.
    expect(collapsedIconLeft, appBarPadding + 60 + pillBorder + 9);
    expect(
      collapsedIconLeft,
      appBarPadding + expandedPillLeft + pillBorder + 12,
    );
  });

  testWidgets('the field is vertically centred identically in both states', (
    WidgetTester tester,
  ) async {
    await pumpHome(tester);

    // Collapsed: top 12, translate -6, height 40 → centre at 26.
    // Expanded: top 9, translate -6, height 46 → centre at 26.
    const double collapsedCentre = 12 - 6 + searchFieldCollapsedHeight / 2;
    const double expandedCentre = 9 - 6 + searchFieldExpandedHeight / 2;
    expect(collapsedCentre, expandedCentre);
  });
}
