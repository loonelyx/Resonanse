import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/app/theme.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/utils/error_log_service.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/profile/profile_screen.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();
  const MethodChannel shareChannel = MethodChannel(
    'com.resonanse.app/diagnostic_share',
  );

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(shareChannel, null);
  });

  testWidgets('diagnostic report is previewed and redacted before sharing', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'registrationDate': DateTime(2026, 8, 3).millisecondsSinceEpoch,
      'error_log_entries': <String>[
        ErrorLogEntry(
          timestamp: DateTime.utc(2026, 8, 3),
          source: 'network',
          message: 'Bearer private.token at /storage/emulated/0/Music/song.mp3',
        ).serialize(),
      ],
    });
    var shareCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(shareChannel, (MethodCall call) async {
          shareCalls += 1;
          expect(call.arguments['text'], isNot(contains('private.token')));
          expect(call.arguments['text'], isNot(contains('/storage/emulated')));
          return true;
        });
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
          home: const Scaffold(
            body: ProfilePage(
              userId: 'user',
              username: 'listener',
              nickname: 'Слушатель',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.ensureVisible(find.text('Просмотреть отчёт'));
    await tester.tap(find.text('Просмотреть отчёт'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('diagnostic-report-preview')),
      findsOneWidget,
    );
    expect(find.textContaining('Перед отправкой'), findsOneWidget);
    expect(find.textContaining('private.token'), findsNothing);
    expect(find.textContaining('/storage/emulated'), findsNothing);
    expect(shareCalls, 0);

    await tester.tap(find.text('Поделиться'));
    await tester.pumpAndSettle();

    expect(shareCalls, 1);
    expect(find.text('Открыто системное меню отправки'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
