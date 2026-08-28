import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/utils/performance_mode_service.dart';

/// The neutral background shown before playback provides artwork colors.
/// Keeping it here makes startup, authentication and utility routes use the
/// exact same visual base as the main application.
class DefaultShaderBackground extends StatelessWidget {
  const DefaultShaderBackground({super.key});

  static const Color color1 = Color(0xFF141414);
  static const Color color2 = Color(0xFF0A0A0A);
  static const Color color3 = Color(0xFF1A1A1A);

  @override
  Widget build(BuildContext context) {
    return const Stack(
      fit: StackFit.expand,
      children: <Widget>[
        ColoredBox(color: color1),
        ShaderBackground(
          color1: color1,
          color2: color2,
          color3: color3,
          colorMix: 0,
        ),
      ],
    );
  }
}

/// Solid fill that replaces both the animated shader and its palette colors
/// in light mode. Neutral by design: predictable contrast on weak devices,
/// no per-track recoloring work.
const Color kShaderFallbackColor = Color(0xFF141414);

/// Отрисовывает фрагментный шейдер фона.
/// Цвета передаются уже интерполированными — родитель управляет всей плавностью,
/// чтобы логотип и фон никогда не расходились.
class ShaderBackground extends StatefulWidget {
  const ShaderBackground({
    required this.color1,
    required this.color2,
    required this.color3,
    required this.colorMix,
    this.secondaryInfluence = 0,
    this.tertiaryInfluence = 0,
    this.lowPerformanceMode = false,
    super.key,
  });

  final Color color1;
  final Color color2;
  final Color color3;
  final double colorMix; // 0.0 = monochrome, 1.0 = full color
  final double secondaryInfluence;
  final double tertiaryInfluence;
  final bool lowPerformanceMode;

  @override
  State<ShaderBackground> createState() => _ShaderBackgroundState();
}

class _ShaderBackgroundState extends State<ShaderBackground>
    with SingleTickerProviderStateMixin {
  ui.FragmentShader? _shader;
  bool _shaderLoadStarted = false;
  bool _effectsDisabled = false;
  late final Ticker _ticker;
  Duration _elapsed = Duration.zero;
  Duration _animationOffset = Duration.zero;
  Duration _lastRenderedFrame = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((Duration elapsed) {
      if (MediaQuery.disableAnimationsOf(context)) return;
      final Duration minimumFrameInterval = widget.lowPerformanceMode
          ? const Duration(milliseconds: 33)
          : Duration.zero;
      if (elapsed - _lastRenderedFrame < minimumFrameInterval) return;
      _lastRenderedFrame = elapsed;
      setState(() => _elapsed = _animationOffset + elapsed);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _effectsDisabled = performanceEffectsDisabled(context);
    if (!_effectsDisabled && !_shaderLoadStarted) {
      _loadShader();
    }
    _syncTicker();
  }

  @override
  void didUpdateWidget(ShaderBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  void _syncTicker() {
    final bool shouldAnimate =
        !_effectsDisabled &&
        widget.colorMix > 0.001 &&
        !MediaQuery.disableAnimationsOf(context);
    if (shouldAnimate && !_ticker.isActive) {
      _lastRenderedFrame = Duration.zero;
      _ticker.start();
    } else if (!shouldAnimate && _ticker.isActive) {
      _animationOffset = _elapsed;
      _ticker.stop();
      _lastRenderedFrame = Duration.zero;
    }
  }

  Future<void> _loadShader() async {
    _shaderLoadStarted = true;
    try {
      final ui.FragmentProgram program = await ui.FragmentProgram.fromAsset(
        'shaders/background.frag',
      );
      if (!mounted) return;
      setState(() {
        _shader = program.fragmentShader();
      });
    } catch (error) {
      // A missing or unsupported shader program must not take the app down:
      // the background simply stays a solid fill.
      assert(() {
        debugPrint('[ShaderBackground] program unavailable: $error');
        return true;
      }());
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_effectsDisabled) {
      return const ColoredBox(color: kShaderFallbackColor);
    }
    if (_shader == null) {
      return const SizedBox.expand();
    }

    return CustomPaint(
      painter: _ShaderPainter(
        shader: _shader!,
        time: _elapsed.inMilliseconds / 1000.0,
        color1: widget.color1,
        color2: widget.color2,
        color3: widget.color3,
        colorMix: widget.colorMix,
        secondaryInfluence: widget.secondaryInfluence,
        tertiaryInfluence: widget.tertiaryInfluence,
        quality: widget.lowPerformanceMode ? 0 : 1,
      ),
      child: const SizedBox.expand(),
    );
  }
}

class _ShaderPainter extends CustomPainter {
  _ShaderPainter({
    required this.shader,
    required this.time,
    required this.color1,
    required this.color2,
    required this.color3,
    required this.colorMix,
    required this.secondaryInfluence,
    required this.tertiaryInfluence,
    required this.quality,
  });

  final ui.FragmentShader shader;
  final double time;
  final Color color1;
  final Color color2;
  final Color color3;
  final double colorMix;
  final double secondaryInfluence;
  final double tertiaryInfluence;
  final double quality;

  @override
  void paint(Canvas canvas, Size size) {
    // Uniforms in GLSL order:
    // uniform vec2 uSize;        -> index 0
    // uniform float uTime;       -> index 1
    // uniform vec3 uColor1;      -> index 2
    // uniform vec3 uColor2;      -> index 3
    // uniform vec3 uColor3;      -> index 4
    // uniform float uColorMix;
    // uniform float uQuality;
    // uniform float uSecondaryInfluence;
    // uniform float uTertiaryInfluence;

    shader.setFloat(0, size.width); // uSize.x
    shader.setFloat(1, size.height); // uSize.y
    shader.setFloat(2, time); // uTime

    shader.setFloat(3, color1.r); // uColor1.r
    shader.setFloat(4, color1.g); // uColor1.g
    shader.setFloat(5, color1.b); // uColor1.b

    shader.setFloat(6, color2.r); // uColor2.r
    shader.setFloat(7, color2.g); // uColor2.g
    shader.setFloat(8, color2.b); // uColor2.b

    shader.setFloat(9, color3.r); // uColor3.r
    shader.setFloat(10, color3.g); // uColor3.g
    shader.setFloat(11, color3.b); // uColor3.b

    shader.setFloat(12, colorMix); // uColorMix
    shader.setFloat(13, quality); // uQuality
    shader.setFloat(14, secondaryInfluence); // uSecondaryInfluence
    shader.setFloat(15, tertiaryInfluence); // uTertiaryInfluence

    final Paint paint = Paint()..shader = shader;
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint);
  }

  @override
  bool shouldRepaint(_ShaderPainter oldDelegate) {
    return oldDelegate.time != time ||
        oldDelegate.color1 != color1 ||
        oldDelegate.color2 != color2 ||
        oldDelegate.color3 != color3 ||
        oldDelegate.colorMix != colorMix ||
        oldDelegate.secondaryInfluence != secondaryInfluence ||
        oldDelegate.tertiaryInfluence != tertiaryInfluence ||
        oldDelegate.quality != quality;
  }
}
