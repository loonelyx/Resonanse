import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/utils/device_performance_service.dart';
import '../../core/utils/performance_mode_service.dart';
import 'shader_palette_math.dart';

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
class ShaderBackgroundController
    extends ValueNotifier<ShaderBackgroundPalette> {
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
    final ShaderBackgroundController? controller =
        ShaderBackgroundScope.maybeOf(context);
    // The adaptive rung (resolution, crossfade rate, detail) comes from
    // PerformanceModeService; this rebuilds only when the rung changes.
    final ShaderQualityLevel quality = shaderQualityLevelOf(context);
    final bool lowPerformanceMode =
        DevicePerformanceService.isLowEndDevice || quality.quality < 0.5;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // Solid base for the frames before the program has loaded.
        const ColoredBox(color: color1),
        if (controller == null)
          ShaderBackground(
            color1: color1,
            color2: color2,
            color3: color3,
            colorMix: 0,
            lowPerformanceMode: lowPerformanceMode,
            resolutionScale: quality.resolutionScale,
            crossfadeAtSixtyHz: quality.crossfadeAtSixtyHz,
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
                    lowPerformanceMode: lowPerformanceMode,
                    resolutionScale: quality.resolutionScale,
                    crossfadeAtSixtyHz: quality.crossfadeAtSixtyHz,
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

/// Fraction of the screen resolution the wave field is rendered at before the
/// full-resolution finishing pass upsamples it (see [ShaderBackground]).
///
/// 1/3 divides the fragment work of the ~2000-operation field by nine. The
/// field is a slow blurred gradient, so the bilinear upsample is not visible;
/// grain, vignette and tone still run per screen pixel in background_post.frag.
const double kDefaultShaderResolutionScale = 1 / 3;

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
    this.resolutionScale = kDefaultShaderResolutionScale,
    this.crossfadeAtSixtyHz = true,
    super.key,
  });

  final Color color1;
  final Color color2;
  final Color color3;
  final double colorMix; // 0.0 = monochrome, 1.0 = full color
  final double secondaryInfluence;
  final double tertiaryInfluence;

  /// Cheap shader variant (`uQuality` = 0): two FBM octaves, no organic noise,
  /// no grain. Also keeps palette crossfades at the idle refresh rate.
  final bool lowPerformanceMode;

  /// Resolution of the offscreen wave-field texture relative to the widget.
  /// `1` renders the original single full-resolution pass directly.
  final double resolutionScale;

  /// Refresh the texture at ~60 Hz while the palette crossfades. When false
  /// (or in [lowPerformanceMode]) crossfades run at the idle ~30 Hz too.
  final bool crossfadeAtSixtyHz;

  /// Number of shader paints so far. Only maintained in debug/test builds.
  @visibleForTesting
  static int debugPaintCount = 0;

  /// Size of the last offscreen texture, or null when the last paint used the
  /// direct single-pass path. Only maintained in debug/test builds.
  @visibleForTesting
  static Size? debugLastOffscreenTextureSize;

  /// Pixel size of the offscreen texture for a widget of [size] at [scale].
  ///
  /// Rounded up so the upsampled texture always covers the last column/row,
  /// and never smaller than one pixel for degenerate layouts.
  static Size offscreenTextureSize(Size size, double scale) {
    final double clamped = scale.clamp(0.05, 1.0);
    return Size(
      math.max(1, (size.width * clamped).ceil()).toDouble(),
      math.max(1, (size.height * clamped).ceil()).toDouble(),
    );
  }

  @override
  State<ShaderBackground> createState() => _ShaderBackgroundState();
}

/// GPU resources of the most recent offscreen frame.
///
/// Owned by the widget state rather than the painter: a new painter delegate
/// is created on every palette change, and Impeller must be allowed to finish
/// rasterising the frame that references the texture before it is released.
/// Disposing the previous frame's picture/image when the next one is recorded
/// is the same discipline the framework uses for its own snapshot rasters.
class _OffscreenFrame {
  ui.Picture? picture;
  ui.Image? image;

  /// Set when the offscreen path threw; the painter then stays on the direct
  /// single-pass path for the rest of this widget's life.
  bool unavailable = false;

  // One Paint per pass instead of one per frame: a Paint is a mutable handle
  // and the only field these set is the shader.
  final Paint fieldPaint = Paint();
  final Paint postPaint = Paint();

  void release() {
    image?.dispose();
    image = null;
    picture?.dispose();
    picture = null;
  }
}

class _ShaderBackgroundState extends State<ShaderBackground>
    with WidgetsBindingObserver {
  ui.FragmentShader? _shader;
  ui.FragmentShader? _postShader;
  final _OffscreenFrame _offscreen = _OffscreenFrame();
  bool _shaderLoadStarted = false;
  bool _effectsDisabled = false;
  bool _animationsDisabled = false;
  bool _appPaused = false;

  /// Refresh timer for the animated background. Deliberately a [Timer] and
  /// not a [Ticker]: a ticker asks for a frame on every vsync, and Impeller
  /// then rasterises the whole scene — this shader plus every blur above it —
  /// 60 or 120 times a second even when this widget skips its own repaint. A
  /// timer schedules a frame only when the texture actually changes; between
  /// ticks nothing asks for a frame, so a static scene is not drawn at all.
  Timer? _timer;

  /// Animation clock, advanced by the nominal timer period on every tick.
  ///
  /// Accumulating nominal periods (rather than reading a wall clock) keeps the
  /// motion deterministic and free of catch-up jumps: when the event loop is
  /// late the background simply moves a little slower, which nobody notices.
  /// Restarts from zero whenever the background has been neutral (see
  /// [ShaderAnimationClock]) so `uTime` never grows without bound.
  final ShaderAnimationClock _clock = ShaderAnimationClock();

  /// Set when the animation stopped because the palette went neutral; the
  /// clock is restarted when the next crossfade begins, i.e. while the waves
  /// are still invisible.
  bool _stoppedAtNeutral = false;

  /// Animation-clock time until which palette values were still moving.
  Duration _paletteMovingUntil = Duration.zero;

  // Driving the painter through a Listenable instead of setState keeps the
  // per-frame work in the paint phase. setState rebuilt this element — and the
  // CustomPaint plus its child — 60 times a second purely to change one float,
  // which on a weak device is the difference between a smooth background and a
  // janky one.
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);

  /// Texture refresh period while the palette is settled: ~30 Hz.
  ///
  /// The waves move at t = uTime · 0.15; 30 updates per second of that motion
  /// are indistinguishable from 60, while every blur above the background is
  /// re-rasterised half as often too.
  static const Duration _idlePeriod = Duration(milliseconds: 33);

  /// Texture refresh period while a palette crossfade is in progress: ~60 Hz,
  /// so the colour transition itself stays as smooth as before. Low-end
  /// hardware and the lower quality rungs keep ~30 Hz here as well.
  Duration get _crossfadePeriod =>
      widget.lowPerformanceMode || !widget.crossfadeAtSixtyHz
      ? _idlePeriod
      : const Duration(milliseconds: 16);

  /// How long after the last palette change the faster rate is kept. Palette
  /// updates arrive every frame during a crossfade, so this only needs to
  /// bridge the gap between two of them.
  static const Duration _crossfadeHold = Duration(milliseconds: 120);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // No vsync arrives while the app is hidden, so a ticker used to stop for
    // free. The timer has to be told: 30 wake-ups a second in the background
    // buy nothing.
    final bool paused =
        state != AppLifecycleState.resumed &&
        state != AppLifecycleState.inactive;
    if (paused == _appPaused) return;
    _appPaused = paused;
    _syncTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _effectsDisabled = performanceEffectsDisabledDependency(context);
    _performanceService = performanceModeServiceOf(context);
    // MediaQuery.disableAnimationsOf is cached here and refreshed in
    // didChangeDependencies, which is exactly when it can change.
    _animationsDisabled = MediaQuery.disableAnimationsOf(context);
    if (!_effectsDisabled && !_shaderLoadStarted) {
      _loadShader();
    }
    _syncTimer();
  }

  /// Receives whether the background is animating, so frame timings are only
  /// judged while this shader is actually part of the frame's cost.
  PerformanceModeService? _performanceService;

  @override
  void didUpdateWidget(ShaderBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.color1 != widget.color1 ||
        oldWidget.color2 != widget.color2 ||
        oldWidget.color3 != widget.color3 ||
        oldWidget.colorMix != widget.colorMix ||
        oldWidget.secondaryInfluence != widget.secondaryInfluence ||
        oldWidget.tertiaryInfluence != widget.tertiaryInfluence) {
      _paletteMovingUntil = _clock.elapsed + _crossfadeHold;
    }
    _syncTimer();
  }

  bool get _shouldAnimate =>
      !_effectsDisabled &&
      !_animationsDisabled &&
      !_appPaused &&
      _shader != null &&
      widget.colorMix > 0.001;

  void _syncTimer() {
    if (_shouldAnimate) {
      if (_timer == null && _stoppedAtNeutral) {
        // The last visible frame was the neutral field; the crossfade about
        // to start begins from t = 0 without anyone seeing the jump.
        _stoppedAtNeutral = false;
        _clock.markNeutral();
        _paletteMovingUntil = _crossfadeHold;
      }
      _scheduleTick();
    } else if (_timer != null) {
      _timer!.cancel();
      _timer = null;
      _stoppedAtNeutral = widget.colorMix <= 0.001;
      // A stopped animation still needs one repaint so the final frame
      // reflects the colours the parent settled on.
      _frame.value++;
    }
    _performanceService?.setShaderAnimating(_timer != null);
  }

  void _scheduleTick() {
    if (_timer != null) return;
    final Duration period = _clock.elapsed < _paletteMovingUntil
        ? _crossfadePeriod
        : _idlePeriod;
    _timer = Timer(period, () {
      _timer = null;
      if (!mounted || !_shouldAnimate) return;
      _clock.advance(period);
      _frame.value++;
      _scheduleTick();
    });
  }

  Future<void> _loadShader() async {
    _shaderLoadStarted = true;
    ui.FragmentShader? postShader;
    try {
      // The finishing pass is optional: without it the field program simply
      // runs the original single full-resolution pass (uInlinePost = 1).
      final ui.FragmentProgram postProgram = await ui.FragmentProgram.fromAsset(
        'shaders/background_post.frag',
      );
      postShader = postProgram.fragmentShader();
    } catch (error) {
      assert(() {
        debugPrint('[ShaderBackground] post program unavailable: $error');
        return true;
      }());
    }
    try {
      final ui.FragmentProgram program = await ui.FragmentProgram.fromAsset(
        'shaders/background.frag',
      );
      if (!mounted) {
        postShader?.dispose();
        return;
      }
      setState(() {
        _shader = program.fragmentShader();
        _postShader = postShader;
      });
      _syncTimer();
    } catch (error) {
      postShader?.dispose();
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
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _timer = null;
    _performanceService?.setShaderAnimating(false);
    _frame.dispose();
    _offscreen.release();
    _shader?.dispose();
    _postShader?.dispose();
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
          postShader: _postShader,
          offscreen: _offscreen,
          elapsed: () => _clock.elapsed,
          color1: widget.color1,
          color2: widget.color2,
          color3: widget.color3,
          colorMix: widget.colorMix,
          secondaryInfluence: widget.secondaryInfluence,
          tertiaryInfluence: widget.tertiaryInfluence,
          quality: widget.lowPerformanceMode ? 0 : 1,
          resolutionScale: widget.resolutionScale,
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
    required this.postShader,
    required this.offscreen,
    required this.elapsed,
    required this.color1,
    required this.color2,
    required this.color3,
    required this.colorMix,
    required this.secondaryInfluence,
    required this.tertiaryInfluence,
    required this.quality,
    required this.resolutionScale,
  }) : super(repaint: repaint);

  /// The wave field (background.frag).
  final ui.FragmentShader shader;

  /// Grain, vignette and tone at screen resolution (background_post.frag).
  /// Null when the program is unavailable; the field then finishes inline.
  final ui.FragmentShader? postShader;
  final _OffscreenFrame offscreen;

  // Read at paint time rather than captured: the refresh timer advances the
  // clock without rebuilding this delegate.
  final Duration Function() elapsed;
  final Color color1;
  final Color color2;
  final Color color3;
  final double colorMix;
  final double secondaryInfluence;
  final double tertiaryInfluence;
  final double quality;
  final double resolutionScale;

  @override
  void paint(Canvas canvas, Size size) {
    assert(() {
      ShaderBackground.debugPaintCount++;
      return true;
    }());
    final double time = elapsed().inMilliseconds / 1000.0;
    final bool useOffscreen =
        postShader != null && resolutionScale < 0.999 && !offscreen.unavailable;
    if (!useOffscreen) {
      _paintDirect(canvas, size, time);
      return;
    }

    final Size texture = ShaderBackground.offscreenTextureSize(
      size,
      resolutionScale,
    );
    try {
      // 1. The field at reduced resolution, into a GPU-resident texture. No
      //    CPU readback: toImageSync rasterises on the raster thread.
      _setFieldUniforms(texture, time, inlinePost: false);
      // The previous frame's picture/image have been handed to the engine by
      // now; releasing them here bounds GPU memory to one texture per frame.
      offscreen.release();
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Rect textureRect = Offset.zero & texture;
      Canvas(
        recorder,
        textureRect,
      ).drawRect(textureRect, offscreen.fieldPaint..shader = shader);
      final ui.Picture picture = recorder.endRecording();
      final ui.Image image = picture.toImageSync(
        texture.width.toInt(),
        texture.height.toInt(),
      );
      offscreen.picture = picture;
      offscreen.image = image;

      // 2. Bilinear upsample plus grain/vignette/tone per screen pixel.
      final ui.FragmentShader post = postShader!;
      post.setFloat(0, size.width); // uSize.x
      post.setFloat(1, size.height); // uSize.y
      post.setFloat(2, time); // uTime
      post.setFloat(3, quality); // uQuality
      post.setImageSampler(0, image, filterQuality: FilterQuality.low);
      canvas.drawRect(Offset.zero & size, offscreen.postPaint..shader = post);
      assert(() {
        ShaderBackground.debugLastOffscreenTextureSize = texture;
        return true;
      }());
    } catch (error) {
      // An offscreen surface the platform cannot provide must not cost the
      // background: fall back to the original single pass for good.
      offscreen.unavailable = true;
      offscreen.release();
      assert(() {
        debugPrint('[ShaderBackground] offscreen pass unavailable: $error');
        return true;
      }());
      _paintDirect(canvas, size, time);
    }
  }

  /// The original rendering: one full-resolution pass that also applies
  /// grain, vignette and tone (uInlinePost = 1).
  void _paintDirect(Canvas canvas, Size size, double time) {
    _setFieldUniforms(size, time, inlinePost: true);
    canvas.drawRect(Offset.zero & size, offscreen.fieldPaint..shader = shader);
    assert(() {
      ShaderBackground.debugLastOffscreenTextureSize = null;
      return true;
    }());
  }

  /// Palette-only terms, evaluated once per palette change (this delegate is
  /// rebuilt whenever the colours move) instead of once per pixel.
  late final ShaderUniforms _uniforms = ShaderUniforms.fromPalette(
    color1: color1,
    color2: color2,
    color3: color3,
    colorMix: colorMix,
    secondaryInfluence: secondaryInfluence,
  );

  void _setFieldUniforms(Size size, double time, {required bool inlinePost}) {
    // Float uniforms in GLSL declaration order (shaders/background.frag):
    //  0,1   uSize
    //  2     uTime
    //  3-5   uColorBase
    //  6-8   uColorMid
    //  9-11  uColorAccent
    //  12    uColorActivation
    //  13    uQuality
    //  14    uSecondaryInfluence
    //  15    uTertiaryInfluence
    //  16    uInlinePost
    //  17    uPulse
    //  18-20 uGlowColor
    //  21-23 uWaveHighlight
    final ShaderUniforms uniforms = _uniforms;
    shader.setFloat(0, size.width);
    shader.setFloat(1, size.height);
    shader.setFloat(2, time);

    _setRgb(3, uniforms.colorBase);
    _setRgb(6, uniforms.colorMid);
    _setRgb(9, uniforms.colorAccent);

    shader.setFloat(12, uniforms.colorActivation);
    shader.setFloat(13, quality);
    shader.setFloat(14, secondaryInfluence);
    shader.setFloat(15, tertiaryInfluence);
    shader.setFloat(16, inlinePost ? 1 : 0);
    shader.setFloat(17, ShaderUniforms.pulseFor(time));
    _setRgb(18, uniforms.glowColor);
    _setRgb(21, uniforms.waveHighlight);
  }

  void _setRgb(int index, Rgb value) {
    shader.setFloat(index, value.r);
    shader.setFloat(index + 1, value.g);
    shader.setFloat(index + 2, value.b);
  }

  @override
  bool shouldRepaint(_ShaderPainter oldDelegate) {
    // Time is not compared here: the refresh timer's Listenable already
    // schedules those repaints. This only covers a genuinely new delegate.
    return oldDelegate.color1 != color1 ||
        oldDelegate.color2 != color2 ||
        oldDelegate.color3 != color3 ||
        oldDelegate.colorMix != colorMix ||
        oldDelegate.secondaryInfluence != secondaryInfluence ||
        oldDelegate.tertiaryInfluence != tertiaryInfluence ||
        oldDelegate.quality != quality ||
        oldDelegate.resolutionScale != resolutionScale ||
        oldDelegate.postShader != postShader;
  }
}
