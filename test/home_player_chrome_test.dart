import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/app/home_screen.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';
import 'package:resonanse/core/utils/backend_status_service.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/shared/widgets/app_status_orb.dart';
import 'package:resonanse/shared/widgets/custom_navigation_bar.dart';
import 'package:resonanse/shared/widgets/full_player_screen.dart';
import 'package:resonanse/shared/widgets/mini_player.dart';

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  testWidgets('bottom chrome slides away for player and status overlays', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final BackendStatusService backend = BackendStatusService(
      loader: () async => BackendStatus(
        ok: true,
        protocolVersion: 1,
        minSupportedProtocolVersion: 1,
        latestAppBuild: '1.0.0+6',
        minimumAppBuild: '1.0.0+1',
        serverTime: DateTime.now().millisecondsSinceEpoch,
      ),
      errorReporter: (_, _) async {},
    );
    await backend.check();
    final RoomController room = RoomController();
    final LibraryController library = LibraryController();
    final LocalPlayerController local = AudioPlayerService.instance.localPlayer;
    local.setTrack(
      trackId: 'chrome-test',
      title: 'Тестовый трек',
      artist: 'Исполнитель',
      filePath: '/music/chrome-test.mp3',
    );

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

    final Finder navigation = find.byType(CustomNavigationBar);
    final Finder miniPlayer = find.byType(MiniPlayer);
    expect(
      find.byKey(const ValueKey<String>('mini-player-elevation')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('mini-player-bottom-shade')),
      findsOneWidget,
    );
    final double initialNavigationTop = tester.getTopLeft(navigation).dy;
    final double initialMiniPlayerTop = tester.getTopLeft(miniPlayer).dy;

    await tester.tap(find.text('Тестовый трек').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 230));

    expect(find.byType(FullPlayerScreen), findsOneWidget);
    expect(
      tester
          .widget<IgnorePointer>(
            find.byKey(const ValueKey<String>('home-page-content-visibility')),
          )
          .ignoring,
      isTrue,
    );
    expect(tester.getTopLeft(navigation).dy, greaterThan(initialNavigationTop));
    expect(tester.getTopLeft(miniPlayer).dy, greaterThan(initialMiniPlayerTop));

    Navigator.of(tester.element(find.byType(FullPlayerScreen))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));

    expect(find.byType(FullPlayerScreen), findsOneWidget);
    expect(tester.getTopLeft(navigation).dy, lessThan(800));

    await tester.pump(fullPlayerExitDuration);
    expect(find.byType(FullPlayerScreen), findsNothing);
    expect(
      tester.getTopLeft(navigation).dy,
      closeTo(initialNavigationTop, 0.5),
    );
    expect(
      tester.getTopLeft(miniPlayer).dy,
      closeTo(initialMiniPlayerTop, 0.5),
    );

    await tester.tap(find.byType(AppStatusOrb));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 230));

    expect(find.text('Центр состояния'), findsOneWidget);
    expect(tester.getTopLeft(navigation).dy, greaterThan(initialNavigationTop));
    expect(tester.getTopLeft(miniPlayer).dy, greaterThan(initialMiniPlayerTop));

    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pump();
    await tester.pump(fullPlayerExitDuration);

    expect(find.text('Центр состояния'), findsNothing);
    expect(
      tester.getTopLeft(navigation).dy,
      closeTo(initialNavigationTop, 0.5),
    );
    expect(
      tester.getTopLeft(miniPlayer).dy,
      closeTo(initialMiniPlayerTop, 0.5),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('search can reopen the keyboard without moving the empty state', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.reset);

    final BackendStatusService backend = BackendStatusService(
      loader: () async => BackendStatus(
        ok: true,
        protocolVersion: 1,
        minSupportedProtocolVersion: 1,
        latestAppBuild: '1.0.0+6',
        minimumAppBuild: '1.0.0+1',
        serverTime: DateTime.now().millisecondsSinceEpoch,
      ),
      errorReporter: (_, _) async {},
    );
    await backend.check();
    final RoomController room = RoomController();
    final LibraryController library = LibraryController();
    final LocalPlayerController local = AudioPlayerService.instance.localPlayer;
    local.setTrack(
      trackId: 'keyboard-stability-test',
      title: 'Тестовый трек',
      artist: 'Исполнитель',
      filePath: '/music/keyboard-stability-test.mp3',
    );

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

    final Finder emptyState = find.byKey(
      const ValueKey<String>('rooms-empty-state-center'),
    );
    final Finder searchField = find.byKey(
      const ValueKey<String>('home-search-field'),
    );
    final Finder miniPlayer = find.byType(MiniPlayer);
    final double initialEmptyStateY = tester.getCenter(emptyState).dy;
    final double initialMiniPlayerY = tester.getCenter(miniPlayer).dy;
    final Offset searchFieldCenter = tester.getCenter(searchField);

    await tester.tapAt(searchFieldCenter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final Finder overlayInput = find.byKey(
      const ValueKey<String>('search-overlay-input'),
    );
    expect(overlayInput, findsOneWidget);
    expect(find.text('Треки'), findsOneWidget);
    final Finder searchPlaceholder = find.text('Введите хотя бы два символа');
    expect(searchPlaceholder, findsOneWidget);
    final Offset initialSearchPlaceholderCenter = tester.getCenter(
      searchPlaceholder,
    );
    expect(initialSearchPlaceholderCenter.dx, closeTo(180, 0.5));
    expect(initialSearchPlaceholderCenter.dy, closeTo(360, 0.5));
    expect(tester.testTextInput.isVisible, isTrue);
    expect(
      tester.widget<TextField>(overlayInput).textAlignVertical,
      TextAlignVertical.center,
    );

    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pump();
    expect(tester.getCenter(emptyState).dy, closeTo(initialEmptyStateY, 0.01));
    expect(tester.getCenter(miniPlayer).dy, closeTo(initialMiniPlayerY, 0.01));
    expect(
      tester.getCenter(searchPlaceholder),
      offsetMoreOrLessEquals(initialSearchPlaceholderCenter, epsilon: 0.01),
    );

    // Android may report a transiently different navigation inset during the
    // keyboard animation. The page empty state must ignore that change.
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    await tester.pump();
    expect(tester.getCenter(emptyState).dy, closeTo(initialEmptyStateY, 0.01));
    expect(
      tester.getCenter(searchPlaceholder),
      offsetMoreOrLessEquals(initialSearchPlaceholderCenter, epsilon: 0.01),
    );

    tester.testTextInput.hide();
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.widget<TextField>(overlayInput).showCursor, isFalse);

    await tester.tap(overlayInput);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);

    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pump();
    expect(tester.widget<TextField>(overlayInput).showCursor, isTrue);
    await tester.enterText(overlayInput, 'what for');
    expect(find.text('what for'), findsOneWidget);
    final Finder editableText = find.descendant(
      of: overlayInput,
      matching: find.byType(EditableText),
    );
    expect(
      tester.getCenter(editableText).dy,
      closeTo(tester.getCenter(overlayInput).dy, 1),
    );
    expect(tester.takeException(), isNull);
  });

  // An unreachable backend must not be announced in the search field and must
  // not re-align it. The hint used to become 'Сервер недоступен', centered and
  // bolded — which also moved the user's own typed query to the middle of the
  // field, so collapsing the search overlay visibly shifted the text sideways.
  testWidgets('an unreachable backend leaves the search field untouched', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final BackendStatusService backend = BackendStatusService(
      loader: () async => throw Exception('server unavailable'),
      errorReporter: (_, _) async {},
    );
    await backend.check();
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

    final TextField search = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('home-search-field')),
    );
    expect(search.decoration?.hintText, 'Поиск...');
    expect(search.textAlign, TextAlign.start);
    expect(search.decoration?.hintStyle?.fontWeight, FontWeight.w400);
    expect(search.decoration?.contentPadding, EdgeInsets.zero);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
    expect(find.textContaining('Не удалось загрузить комнаты'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('rooms-empty-state-logo')),
      findsOneWidget,
    );
    final Image emptyStateLogo = tester.widget<Image>(
      find.byKey(const ValueKey<String>('rooms-empty-state-logo')),
    );
    expect(emptyStateLogo.color, isNotNull);
    expect(emptyStateLogo.colorBlendMode, BlendMode.modulate);
    expect(
      tester.getCenter(
        find.byKey(const ValueKey<String>('rooms-empty-state-center')),
      ),
      const Offset(180, 352),
    );
    const String emptyStateMessage =
        'Список комнат пуст.\nПроверьте подключение к интернету\nили отключите VPN';
    AnimatedOpacity messageOpacity = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey<String>('rooms-empty-state-message-opacity')),
    );
    expect(messageOpacity.opacity, 0);

    await tester.tap(
      find.byKey(const ValueKey<String>('rooms-empty-state-logo')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    messageOpacity = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey<String>('rooms-empty-state-message-opacity')),
    );
    expect(messageOpacity.opacity, 1);
    expect(find.text(emptyStateMessage), findsOneWidget);

    await tester.pump(const Duration(seconds: 7));
    messageOpacity = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey<String>('rooms-empty-state-message-opacity')),
    );
    expect(messageOpacity.opacity, 1);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    messageOpacity = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey<String>('rooms-empty-state-message-opacity')),
    );
    expect(messageOpacity.opacity, 0);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('rooms-empty-state-logo')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
