import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

class ShaderBackground extends StatefulWidget {
  const ShaderBackground({
    this.color1 = const Color(0xFF141414),
    this.color2 = const Color(0xFF0A0A0A),
    this.color3 = const Color(0xFF1A1A1A),
    this.colorMix = 0.0,
    super.key,
  });

  final Color color1;
  final Color color2;
  final Color color3;
  final double colorMix; // 0.0 = monochrome, 1.0 = full color

  @override
  State<ShaderBackground> createState() => _ShaderBackgroundState();
}

class _ShaderBackgroundState extends State<ShaderBackground>
    with SingleTickerProviderStateMixin {
  ui.FragmentShader? _shader;
  late Ticker _ticker;
  Duration _elapsed = Duration.zero;

  // Для плавной интерполяции цветов
  Color _currentColor1 = const Color(0xFF141414);
  Color _currentColor2 = const Color(0xFF0A0A0A);
  Color _currentColor3 = const Color(0xFF1A1A1A);
  double _currentColorMix = 0.0;

  @override
  void initState() {
    super.initState();
    _currentColor1 = widget.color1;
    _currentColor2 = widget.color2;
    _currentColor3 = widget.color3;
    _currentColorMix = widget.colorMix;
    _loadShader();
    _ticker = createTicker((Duration elapsed) {
      setState(() {
        _elapsed = elapsed;
        _updateColors();
      });
    });
    _ticker.start();
  }

  void _updateColors() {
    // Плавная интерполяция к целевым цветам (очень медленно)
    const double lerpSpeed = 0.008; // Очень медленная интерполяция

    _currentColor1 = Color.lerp(_currentColor1, widget.color1, lerpSpeed) ?? widget.color1;
    _currentColor2 = Color.lerp(_currentColor2, widget.color2, lerpSpeed) ?? widget.color2;
    _currentColor3 = Color.lerp(_currentColor3, widget.color3, lerpSpeed) ?? widget.color3;
    _currentColorMix += (widget.colorMix - _currentColorMix) * lerpSpeed;
  }

  Future<void> _loadShader() async {
    final ui.FragmentProgram program = await ui.FragmentProgram.fromAsset(
      'shaders/background.frag',
    );
    setState(() {
      _shader = program.fragmentShader();
    });
  }

  @override
  void dispose() {
    _ticker.dispose();
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_shader == null) {
      return const SizedBox.expand();
    }

    return CustomPaint(
      painter: _ShaderPainter(
        shader: _shader!,
        time: _elapsed.inMilliseconds / 1000.0,
        color1: _currentColor1,
        color2: _currentColor2,
        color3: _currentColor3,
        colorMix: _currentColorMix,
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
  });

  final ui.FragmentShader shader;
  final double time;
  final Color color1;
  final Color color2;
  final Color color3;
  final double colorMix;

  @override
  void paint(Canvas canvas, Size size) {
    // Uniforms in GLSL order:
    // uniform vec2 uSize;        -> index 0
    // uniform float uTime;       -> index 1
    // uniform vec3 uColor1;      -> index 2
    // uniform vec3 uColor2;      -> index 3
    // uniform vec3 uColor3;      -> index 4
    // uniform float uColorMix;   -> index 5

    shader.setFloat(0, size.width);   // uSize.x
    shader.setFloat(1, size.height);  // uSize.y
    shader.setFloat(2, time);         // uTime

    shader.setFloat(3, color1.red / 255.0);    // uColor1.r
    shader.setFloat(4, color1.green / 255.0);  // uColor1.g
    shader.setFloat(5, color1.blue / 255.0);   // uColor1.b

    shader.setFloat(6, color2.red / 255.0);    // uColor2.r
    shader.setFloat(7, color2.green / 255.0);  // uColor2.g
    shader.setFloat(8, color2.blue / 255.0);   // uColor2.b

    shader.setFloat(9, color3.red / 255.0);    // uColor3.r
    shader.setFloat(10, color3.green / 255.0); // uColor3.g
    shader.setFloat(11, color3.blue / 255.0);  // uColor3.b

    shader.setFloat(12, colorMix);             // uColorMix

    final Paint paint = Paint()..shader = shader;
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, size.height),
      paint,
    );
  }

  @override
  bool shouldRepaint(_ShaderPainter oldDelegate) {
    return oldDelegate.time != time ||
        oldDelegate.color1 != color1 ||
        oldDelegate.color2 != color2 ||
        oldDelegate.color3 != color3 ||
        oldDelegate.colorMix != colorMix;
  }
}
