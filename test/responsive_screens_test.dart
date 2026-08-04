import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/app/theme.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';
import 'package:resonanse/features/auth/account_onboarding_screen.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/library/library_screen.dart';
import 'package:resonanse/features/profile/profile_screen.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/shared/widgets/custom_navigation_bar.dart';
import 'package:resonanse/shared/widgets/full_player_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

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
          child: AccountOnboardingScreen(onAuthenticated: () {}),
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
    await pumpSetupScreen(tester, size: const Size(320, 568), textScale: 3);

    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Продолжить'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile information wraps at 3x Android text scale', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'registrationDate': DateTime(2026, 8, 3).millisecondsSinceEpoch,
    });
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final LibraryController library = LibraryController();
    final RoomController room = RoomController();
    addTearDown(library.dispose);
    addTearDown(room.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<LibraryController>.value(value: library),
          ChangeNotifierProvider<RoomController>.value(value: room),
        ],
        child: MaterialApp(
          theme: buildResonanseDarkTheme(),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(3),
              disableAnimations: true,
            ),
            child: const ProfilePage(
              userId: 'user',
              username: 'long_accessible_username',
              nickname: 'Очень длинное имя пользователя',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Информация'), findsOneWidget);
    expect(find.text('Дата регистрации'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('full player remains scrollable at 3x Android text scale', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final LibraryController library = LibraryController();
    final RoomController room = RoomController();
    final LocalPlayerController local = AudioPlayerService.instance.localPlayer;
    local
      ..clear()
      ..setTrack(
        trackId: 'accessible-track',
        title: 'Очень длинное название музыкального трека',
        artist: 'Очень длинное имя исполнителя',
        filePath: '/music/accessible.mp3',
      );
    addTearDown(library.dispose);
    addTearDown(room.dispose);
    addTearDown(local.clear);

    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<LibraryController>.value(value: library),
          ChangeNotifierProvider<RoomController>.value(value: room),
          ChangeNotifierProvider<LocalPlayerController>.value(value: local),
        ],
        child: MaterialApp(
          theme: buildResonanseDarkTheme(),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(3),
              disableAnimations: true,
            ),
            child: const FullPlayerScreen(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('full-player-scroll')),
      findsOneWidget,
    );
    expect(find.byTooltip('Воспроизвести'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('navigation destinations expose 48px semantic tap targets', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildResonanseDarkTheme(),
        home: Scaffold(
          bottomNavigationBar: CustomNavigationBar(
            selectedIndex: 0,
            onDestinationSelected: (_) {},
            destinations: const <CustomNavigationDestination>[
              CustomNavigationDestination(
                icon: Icon(Icons.meeting_room_outlined),
                selectedIcon: Icon(Icons.meeting_room),
                label: 'Комнаты',
              ),
              CustomNavigationDestination(
                icon: Icon(Icons.library_music_outlined),
                selectedIcon: Icon(Icons.library_music),
                label: 'Медиатека',
              ),
            ],
          ),
        ),
      ),
    );

    final Finder destinations = find.bySemanticsLabel(
      RegExp('Комнаты|Медиатека'),
    );
    expect(destinations, findsNWidgets(2));
    for (final Element element in destinations.evaluate()) {
      final Size size = tester.getSize(
        find.byElementPredicate(
          (Element candidate) => identical(candidate, element),
        ),
      );
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
    }
  });

  testWidgets('permanently denied audio permission links to Android settings', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var settingsCalls = 0;
    final LibraryController library = LibraryController(
      accountId: 'permission-ui-account',
      audioPermissionRequest: () async =>
          const AudioPermissionResult(granted: false, permanentlyDenied: true),
      appSettingsOpener: () async {
        settingsCalls += 1;
        return true;
      },
    );
    final RoomController room = RoomController();
    final LocalPlayerController local = AudioPlayerService.instance.localPlayer
      ..clear();
    addTearDown(library.dispose);
    addTearDown(room.dispose);
    addTearDown(local.clear);
    await library.initialize();
    await library.requestPermissions();

    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<LibraryController>.value(value: library),
          ChangeNotifierProvider<RoomController>.value(value: room),
          ChangeNotifierProvider<LocalPlayerController>.value(value: local),
        ],
        child: MaterialApp(
          theme: buildResonanseDarkTheme(),
          home: const Scaffold(body: LibraryScreen()),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Открыть настройки'), findsOneWidget);
    expect(find.text('Проверить снова'), findsOneWidget);
    await tester.ensureVisible(find.text('Открыть настройки'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Открыть настройки'));
    await tester.pump();
    expect(settingsCalls, 1);
    expect(tester.takeException(), isNull);
  });
}
