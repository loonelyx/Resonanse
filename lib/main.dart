import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'app/app.dart';
import 'app/splash_screen.dart';
import 'core/audio/audio_player_service.dart';
import 'core/audio/local_player_controller.dart';
import 'features/library/library_controller.dart';
import 'features/rooms/room_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  runApp(const AppInitializer());
}

class AppInitializer extends StatefulWidget {
  const AppInitializer({super.key});

  @override
  State<AppInitializer> createState() => _AppInitializerState();
}

class _AppInitializerState extends State<AppInitializer> {
  bool _isInitialized = false;

  void _onInitializationComplete() {
    if (mounted) {
      setState(() {
        _isInitialized = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isInitialized) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        home: SplashScreen(onInitializationComplete: _onInitializationComplete),
      );
    }

    return MultiProvider(
      providers: <ChangeNotifierProvider<dynamic>>[
        ChangeNotifierProvider<RoomController>(create: (_) => RoomController()),
        ChangeNotifierProvider<LibraryController>(
          create: (_) {
            final LibraryController controller = LibraryController()..initialize();
            AudioPlayerService.instance.setLibraryController(controller);
            return controller;
          },
        ),
        ChangeNotifierProvider<LocalPlayerController>.value(
          value: AudioPlayerService.instance.localPlayer,
        ),
      ],
      child: const ResonanseApp(),
    );
  }
}
