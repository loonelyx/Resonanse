import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:metadata_god/metadata_god.dart';

import '../core/audio/audio_player_service.dart';

class SplashScreen extends StatefulWidget {
  final VoidCallback onInitializationComplete;

  const SplashScreen({
    required this.onInitializationComplete,
    super.key,
  });

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;
  bool _isInitialized = false;

  @override
  void initState() {
    super.initState();

    // Настройка пульсирующей анимации
    _pulseController = AnimationController(
      duration: const Duration(milliseconds: 1500),
      vsync: this,
    );

    _pulseAnimation = Tween<double>(
      begin: 0.85,
      end: 1.15,
    ).animate(
      CurvedAnimation(
        parent: _pulseController,
        curve: Curves.easeInOut,
      ),
    );

    _pulseController.repeat(reverse: true);

    // Запуск инициализации
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      // Edge-to-Edge: мягкий вариант без принудительных флагов
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

      // Прозрачные системные панели
      SystemChrome.setSystemUIOverlayStyle(
        const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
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

      // Прогрев шейдера (загрузка background.frag)
      await _warmupShader();

      // Минимальная задержка для показа splash screen (500ms)
      await Future.delayed(const Duration(milliseconds: 500));

      if (mounted) {
        setState(() {
          _isInitialized = true;
        });
      }

      // Уведомляем о завершении инициализации после начала fade out
      widget.onInitializationComplete();
    } catch (e) {
      debugPrint('Initialization error: $e');
      // Даже при ошибке продолжаем загрузку
      if (mounted) {
        setState(() {
          _isInitialized = true;
        });
      }
      widget.onInitializationComplete();
    }
  }

  Future<void> _warmupShader() async {
    try {
      // Предзагрузка шейдера для ShaderBackground
      await FragmentProgram.fromAsset('shaders/background.frag');
    } catch (e) {
      debugPrint('Shader warmup error: $e');
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: _isInitialized ? 0.0 : 1.0,
      duration: const Duration(milliseconds: 500),
      curve: Curves.easeInOut,
      child: Container(
        color: Colors.black,
        child: Center(
          child: AnimatedBuilder(
            animation: _pulseAnimation,
            builder: (context, child) {
              return Transform.scale(
                scale: _pulseAnimation.value,
                child: child,
              );
            },
            child: Image.asset(
              'assets/icon/icon.png',
              width: 120,
              height: 120,
            ),
          ),
        ),
      ),
    );
  }

  Color _getLogoColor() {
    // Placeholder цвет, будет заменен на точные цвета позже
    return const Color(0xFFFFFFFF);
  }
}
