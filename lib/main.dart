import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:metadata_god/metadata_god.dart';
import 'package:provider/provider.dart';

import 'app/app.dart';
import 'core/audio/audio_player_service.dart';
import 'core/audio/local_player_controller.dart';
import 'core/utils/auth_service.dart';
import 'core/utils/backend_status_service.dart';
import 'core/utils/error_log_service.dart';
import 'features/library/library_controller.dart';
import 'features/rooms/room_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  ErrorLogService.installGlobalHandlers();

  // Edge-to-Edge: мягкий вариант без принудительных флагов
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  // Прозрачные системные панели
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarContrastEnforced: false,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  // Инициализация metadata_god (Rust bridge)
  MetadataGod.initialize();

  // Инициализация JustAudio Background
  await JustAudioBackground.init(
    androidNotificationChannelId: 'com.resonanse.audio.channel',
    androidNotificationChannelName: 'Resonanse Playback',
    androidNotificationOngoing: true,
  );

  // Инициализация аудио сервиса
  await AudioPlayerService.instance.initialize();

  // Загружаем сохранённый токен аутентификации
  await AuthService.instance.load();

  runApp(
    MultiProvider(
      providers: <ChangeNotifierProvider<dynamic>>[
        ChangeNotifierProvider<BackendStatusService>(
          create: (_) => BackendStatusService()..check(),
        ),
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
    ),
  );
}
