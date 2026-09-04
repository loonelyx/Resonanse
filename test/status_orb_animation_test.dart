import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/utils/backend_status_service.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/shared/widgets/app_status_orb.dart';

void main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();
  testWidgets('status orb pulse does not layer implicit animations', (
    WidgetTester tester,
  ) async {
    final BackendStatusService backend = BackendStatusService();
    final RoomController room = RoomController();
    addTearDown(backend.dispose);
    addTearDown(room.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<BackendStatusService>.value(value: backend),
          ChangeNotifierProvider<RoomController>.value(value: room),
        ],
        child: const MaterialApp(home: Scaffold(body: AppStatusOrb())),
      ),
    );

    expect(find.byType(AnimatedContainer), findsNothing);
  });
}
