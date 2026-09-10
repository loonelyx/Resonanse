import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/utils/device_performance_service.dart';
import '../../core/utils/performance_mode_service.dart';

/// Everything the background shader needs from the artwork palette, already
/// interpolated by whoever owns the crossfade (HomeScreen).
@immutable
class ShaderBackgroundPalette {
  const ShaderBackgroundPalette({
    required this.color1,
    required this.color2,
    required this.color3,
    required this.colorMix,
    this.secondaryInfluence = 0,
    this.tertiaryInfluence = 0,
  });

  /// The monochrome palette shown before playback provides artwork colours.
  static const ShaderBackgroundPalette neutral = ShaderBackgroundPalette(
    color1: DefaultShaderBackground.color1,
    color2: DefaultShaderBackground.color2,
    color3: DefaultShaderBackground.color3,
    colorMix: 0,
  );

  final Color color1;
  final Color color2;
  final Color color3;
  final double colorMix; // 0.0 = monochrome, 1.0 = full color
  final double secondaryInfluence;
  final double tertiaryInfluence;

  @override
  bool operator ==(Object other) {
    return other is ShaderBackgroundPalette &&
        other.color1 == color1 &&
        other.color2 == color2 &&
        other.color3 == color3 &&
        other.colorMix == colorMix &&
        other.secondaryInfluence == secondaryInfluence &&
        other.tertiaryInfluence == tertiaryInfluence;
  }

  @override
  int get hashCode => Object.hash(
    color1,
    color2,
    color3,
    colorMix,
    secondaryInfluence,
    tertiaryInfluence,
  );
}

/// Publishes the palette from the screen that owns the artwork colours to the
/// single app-level [ShaderBackground].
///
/// There used to be two full-screen shaders on the home route: the neutral one
/// under every route and an opaque coloured one painted by HomeScreen over it.
/// Impeller has no raster cache and does not cull fully covered draws, so the
/// hidden layer still ran a ~2000-op fragment program per pixel on every frame.
/// One instance driven through this controller halves that for free and
/// removes the seam between onboarding and Home.
class ShaderBackgroundController extends ValueNotifier<ShaderBackgroundPalette> {
  ShaderBackgroundController() : super(ShaderBackgroundPalette.neutral);

  /// Returns to the neutral palette. Called when the publisher goes away
  /// (logout), so auth and onboarding routes see the same base as before.
  void reset() => value = ShaderBackgroundPalette.neutral;
}

/// Makes the [ShaderBackgroundController] reachable from the app-level
/// background and from HomeScreen without either depending on the other.
///
/// Deliberately a plain [InheritedWidget]: nobody needs to rebuild when the
/// palette changes. The background subscribes to the controller directly and
/// the publisher only writes to it.
class ShaderBackgroundScope extends InheritedWidget {
  const ShaderBackgroundScope({
    required this.controller,
    required super.child,
    super.key,
  });

  final ShaderBackgroundController controller;

  /// The controller in scope, or null outside the app shell (widget tests,
  /// previews). Does not register a dependency.
  static ShaderBackgroundController? maybeOf(BuildContext context) {
    return context
        .getInheritedWidgetOfExactType<ShaderBackgroundScope>()
        ?.controller;
  }

  @override
  bool updateShouldNotify(ShaderBackgroundScope oldWidget) =>
      controller != oldWidget.controller;
}

/// The one full-screen shader of the application, drawn beneath the Navigator.
///
/// Without a [ShaderBackgroundScope] it shows the neutral palette, so startup,
/// authentication and utility routes use the exact same visual base as the
/// main application. Inside the app shell it follows the palette HomeScreen
/// publishes through the scope's controller.
class DefaultShaderBackground extends StatelessWidget {
  const DefaultShaderBackground({super.key});

  static const Color color1 = Color(0xFF141414);
  static const Color color2 = Color(0xFF0A0A0A);
  static const Color color3 = Color(0xFF1A1A1A);

  @override
  Widget build(BuildContext context) {
    final ShaderBackgroundController? controller = ShaderBackgroundScope.maybeOf(
      context,
    );
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // Solid base for the frames before the program has loaded.
        const ColoredBox(color: color1),
        if (controller == null)
          const ShaderBackground(
            color1: color1,
            color2: color2,
            color3: color3,
            colorMix: 0,
          )
        else
          ValueListenableBuilder<ShaderBackgroundPalette>(
            valueListenable: controller,
            builder:
                (
                  BuildContext context,
                  ShaderBackgroundPalette palette,
                  Widget? child,
                ) {
                  return ShaderBackground(
                    color1: palette.color1,
                    color2: palette.color2,
                    color3: palette.color3,
                    colorMix: palette.colorMix,
                    secondaryInfluence: palette.secondaryInfluence,
                    tertiaryInfluence: palette.tertiaryInfluence,
                    lowPerformanceMode: DevicePerformanceService.isLowEndDevice,
                  );
                },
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
  // Driving the painter through a Listenable instead of setState keeps the
  // per-frame work in the paint phase. setState rebuilt this element — and the
  // CustomPaint plus its child — 60 times a second purely to change one float,
  // which on a weak device is the difference between a smooth background and a
  // janky one.
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    // MediaQuery.disableAnimationsOf was read inside the ticker callback — a
    // dependency lookup up to 60 times a second for a value that changes with
    // the platform accessibility setting. It is cached here and refreshed in
    // didChangeDependencies, which is exactly when it can change.
    _ticker = createTicker((Duration elapsed) {
      if (_animationsDisabled) return;
      final Duration minimumFrameInterval = _minimumFrameInterval;
      if (elapsed - _lastRenderedFrame < minimumFrameInterval) return;
      _lastRenderedFrame = elapsed;
      _elapsed = _animationOffset + elapsed;
      _frame.value++;
    });
  }

  bool _animationsDisabled = false;

  /// Minimum gap between rendered background frames.
  ///
  /// The background is a slow ambient gradient: at 120 Hz it would repaint a
  /// full-screen fragment shader with multi-octave FBM noise twice as often as
  /// at 60, for an animation nobody can perceive the difference in — while
  /// stealing the GPU budget that scrolling and gestures need to stay at the
  /// panel's real rate. So the shader is capped near 60 fps regardless of the
  /// display, and near 30 on low-end hardware. The UI itself is untouched and
  /// still runs at the full refresh rate.
  Duration get _minimumFrameInterval => widget.lowPerformanceMode
      ? const Duration(milliseconds: 33)
      : const Duration(milliseconds: 16);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _effectsDisabled = performanceEffectsDisabledDependency(context);
    _animationsDisabled = MediaQuery.disableAnimationsOf(context);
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
        !_effectsDisabled && widget.colorMix > 0.001 && !_animationsDisabled;
    if (shouldAnimate && !_ticker.isActive) {
      _lastRenderedFrame = Duration.zero;
      _ticker.start();
    } else if (!shouldAnimate && _ticker.isActive) {
      _animationOffset = _elapsed;
      _ticker.stop();
      _lastRenderedFrame = Duration.zero;
      // A stopped ticker still needs one repaint so the final frame reflects
      // the colours the parent settled on.
      _frame.value++;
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
    _frame.dispose();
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

    // RepaintBoundary keeps the full-screen shader on its own layer, so its
    // repaints never dirty the UI painted above it.
    return RepaintBoundary(
      child: CustomPaint(
        painter: _ShaderPainter(
          repaint: _frame,
          shader: _shader!,
          elapsed: () => _elapsed,
          color1: widget.color1,
          color2: widget.color2,
          color3: widget.color3,
          colorMix: widget.colorMix,
          secondaryInfluence: widget.secondaryInfluence,
          tertiaryInfluence: widget.tertiaryInfluence,
          quality: widget.lowPerformanceMode ? 0 : 1,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _ShaderPainter extends CustomPainter {
  _ShaderPainter({
    required Listenable repaint,
    required this.shader,
    required this.elapsed,
    required this.color1,
    required this.color2,
    required this.color3,
    required this.colorMix,
    required this.secondaryInfluence,
    required this.tertiaryInfluence,
    required this.quality,
  }) : super(repaint: repaint);

  final ui.FragmentShader shader;
  // Read at paint time rather than captured: the ticker advances the clock
  // without rebuilding this delegate.
  final Duration Function() elapsed;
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
    shader.setFloat(2, elapsed().inMilliseconds / 1000.0); // uTime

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

    // One Paint per painter instead of one per frame: a Paint is a mutable
    // handle, and the only field this painter sets is the shader.
    final Paint paint = _paint..shader = shader;
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint);
  }

  final Paint _paint = Paint();

  @override
  bool shouldRepaint(_ShaderPainter oldDelegate) {
    // Time is not compared here: the ticker's Listenable already schedules
    // those repaints. This only covers a genuinely new delegate.
    return oldDelegate.color1 != color1 ||
        oldDelegate.color2 != color2 ||
        oldDelegate.color3 != color3 ||
        oldDelegate.colorMix != colorMix ||
        oldDelegate.secondaryInfluence != secondaryInfluence ||
        oldDelegate.tertiaryInfluence != tertiaryInfluence ||
        oldDelegate.quality != quality;
  }
}
