import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device_performance_service.dart';

/// True when shaders and blurs must be replaced with solid fills. Safe to
/// call from widget previews and tests without a [PerformanceModeProvider]:
/// a missing provider keeps the full-effects appearance.
///
/// Uses `select` rather than `watch` on purpose: the flag is read by every
/// blurred surface on screen, and `watch` rebuilt all of them on any
/// [PerformanceModeService] notification. `select` rebuilds them only when the
/// boolean itself flips. `select` is build-only — from
/// `didChangeDependencies` use [performanceEffectsDisabledDependency].
bool performanceEffectsDisabled(BuildContext context) {
  try {
    return context.select<PerformanceModeService, bool>(
      (PerformanceModeService service) => service.effectsDisabled,
    );
  } on ProviderNotFoundException {
    return false;
  }
}

/// [performanceEffectsDisabled] for callers outside `build` — a `State` that
/// keeps the flag in a field and reads it in `didChangeDependencies`. Registers
/// a plain dependency, which `select`'s build-phase assertion forbids there.
bool performanceEffectsDisabledDependency(BuildContext context) {
  try {
    return Provider.of<PerformanceModeService>(context).effectsDisabled;
  } on ProviderNotFoundException {
    return false;
  }
}

FilterQuality imageFilterQualityForEffectsDisabled(bool effectsDisabled) =>
    effectsDisabled ? FilterQuality.low : FilterQuality.high;

/// The shader quality rung in effect, rebuilding the caller only when the rung
/// itself changes. Without a [PerformanceModeService] in scope (tests,
/// previews) the default rung applies.
ShaderQualityLevel shaderQualityLevelOf(BuildContext context) {
  try {
    return context.select<PerformanceModeService, ShaderQualityLevel>(
      (PerformanceModeService service) => service.shaderQuality,
    );
  } on ProviderNotFoundException {
    return ShaderQualityLevel.ladder[ShaderQualityLevel.defaultIndex];
  }
}

/// [PerformanceModeService] for callers that only write to it (the shader
/// reporting whether it animates); registers no dependency.
PerformanceModeService? performanceModeServiceOf(BuildContext context) {
  try {
    return Provider.of<PerformanceModeService>(context, listen: false);
  } on ProviderNotFoundException {
    return null;
  }
}

/// One rung of the background shader's quality ladder.
///
/// Every rung renders the same design; they differ only in how much GPU work
/// the same picture costs: the resolution of the offscreen wave-field texture,
/// whether a palette crossfade refreshes it at 60 Hz or stays at the idle
/// 30 Hz, and the shader's own `uQuality` detail switch.
@immutable
class ShaderQualityLevel {
  const ShaderQualityLevel({
    required this.resolutionScale,
    required this.crossfadeAtSixtyHz,
    required this.quality,
  });

  /// Offscreen texture size relative to the screen (1 = original single pass).
  final double resolutionScale;

  /// Refresh the texture at ~60 Hz while the palette crossfades; otherwise
  /// crossfades run at the idle ~30 Hz as well.
  final bool crossfadeAtSixtyHz;

  /// `uQuality` uniform: 1 keeps all FBM octaves, organic noise and grain,
  /// 0 is the cheap variant previously reserved for low-RAM devices.
  final double quality;

  /// From the most expensive to the cheapest rendering of the same design.
  static const List<ShaderQualityLevel> ladder = <ShaderQualityLevel>[
    ShaderQualityLevel(
      resolutionScale: 1,
      crossfadeAtSixtyHz: true,
      quality: 1,
    ),
    ShaderQualityLevel(
      resolutionScale: 1 / 2,
      crossfadeAtSixtyHz: true,
      quality: 1,
    ),
    ShaderQualityLevel(
      resolutionScale: 1 / 3,
      crossfadeAtSixtyHz: true,
      quality: 1,
    ),
    ShaderQualityLevel(
      resolutionScale: 1 / 4,
      crossfadeAtSixtyHz: true,
      quality: 1,
    ),
    ShaderQualityLevel(
      resolutionScale: 1 / 4,
      crossfadeAtSixtyHz: false,
      quality: 1,
    ),
    ShaderQualityLevel(
      resolutionScale: 1 / 4,
      crossfadeAtSixtyHz: false,
      quality: 0,
    ),
  ];

  /// The rung every device starts on: the 1/3 texture is visually identical
  /// to the full pass at a ninth of the fragment work. The rungs above it
  /// exist for manual experiments and are never climbed automatically.
  static const int defaultIndex = 2;

  @override
  bool operator ==(Object other) {
    return other is ShaderQualityLevel &&
        other.resolutionScale == resolutionScale &&
        other.crossfadeAtSixtyHz == crossfadeAtSixtyHz &&
        other.quality == quality;
  }

  @override
  int get hashCode => Object.hash(resolutionScale, crossfadeAtSixtyHz, quality);

  @override
  String toString() =>
      'ShaderQualityLevel(scale: $resolutionScale, '
      'crossfade60: $crossfadeAtSixtyHz, quality: $quality)';
}

/// Collects raster durations and yields the p90 of every full window.
class FrameRasterWindow {
  FrameRasterWindow({this.size = 90}) : assert(size > 0);

  /// Frames per window. 90 frames is 1.5 s at 60 Hz — long enough that one
  /// route transition or image upload cannot fill the top decile by itself.
  final int size;
  final List<double> _samples = <double>[];

  /// Adds one frame's raster time; returns the window's p90 when it is full
  /// (nearest-rank), or null while it is still filling.
  double? add(double rasterMs) {
    _samples.add(rasterMs);
    if (_samples.length < size) return null;
    _samples.sort();
    final int rank = math.max(1, (0.9 * _samples.length).ceil());
    final double p90 = _samples[rank - 1];
    _samples.clear();
    return p90;
  }
}

/// Pure decision logic behind the adaptive shader quality.
///
/// The old heuristic (memoryClass ≤ 192 MB) never saw the GPUs that actually
/// struggle — Adreno 610, Mali-G52 and friends ship with 256 MB+ classes. This
/// policy instead watches the measured raster time: a window whose p90 is over
/// the panel's budget steps one rung down, sustained headroom steps back up,
/// and Android's thermal status can impose a floor on top of the learned rung.
class ShaderQualityPolicy {
  ShaderQualityPolicy({
    int level = ShaderQualityLevel.defaultIndex,
    this.ceiling = ShaderQualityLevel.defaultIndex,
    this.cooldownWindows = 2,
    this.goodWindowsToRecover = 20,
  }) : _level = clampLevel(level);

  /// Highest rung automatic recovery may reach.
  final int ceiling;

  /// Windows to wait after a downgrade before judging the next one: the new
  /// rung needs a moment to show up in the timings.
  final int cooldownWindows;

  /// Consecutive windows with real headroom (p90 under half the budget) it
  /// takes to climb one rung. Slow on purpose — oscillating would be worse
  /// than staying one rung too low.
  final int goodWindowsToRecover;

  int _level;
  int _thermalFloor = 0;
  int _cooldown = 0;
  int _goodStreak = 0;

  /// The learned rung, without the thermal floor.
  int get level => _level;

  /// The rung to render with right now.
  int get effectiveLevel => math.max(_level, _thermalFloor);

  /// Restores a persisted rung. Resets the recovery streak so a restored low
  /// rung is not climbed on the strength of frames it never rendered.
  void setLevel(int level) {
    _level = clampLevel(level);
    _goodStreak = 0;
    _cooldown = 0;
  }

  static int clampLevel(int level) =>
      level.clamp(0, ShaderQualityLevel.ladder.length - 1);

  /// Raster-time budget per frame for a panel running at [refreshRateHz].
  ///
  /// Roughly two thirds of the frame interval, leaving the rest for the UI
  /// thread and compositor handoff: 60 Hz → 11 ms, 90 Hz → 8 ms, 120 Hz →
  /// 6 ms. An unknown panel is treated as 60 Hz.
  static double rasterBudgetMs(double? refreshRateHz) {
    final double hz = refreshRateHz ?? 60;
    if (hz <= 65) return 11;
    if (hz <= 95) return 8;
    return 6;
  }

  /// Feeds one window's p90 raster time. Returns true when [level] changed.
  bool observeWindow({required double p90RasterMs, required double budgetMs}) {
    if (p90RasterMs > budgetMs) {
      _goodStreak = 0;
      if (_cooldown > 0) {
        _cooldown--;
        return false;
      }
      if (_level >= ShaderQualityLevel.ladder.length - 1) return false;
      _level++;
      _cooldown = cooldownWindows;
      return true;
    }
    _cooldown = math.max(0, _cooldown - 1);
    if (p90RasterMs >= budgetMs * 0.5) {
      _goodStreak = 0;
      return false;
    }
    if (_level <= ceiling) return false;
    _goodStreak++;
    if (_goodStreak < goodWindowsToRecover) return false;
    _goodStreak = 0;
    _level--;
    return true;
  }

  /// Applies an Android `PowerManager` thermal status (0 = NONE … 6 =
  /// SHUTDOWN). Returns true when [effectiveLevel] changed.
  bool observeThermalStatus(int status) {
    final int before = effectiveLevel;
    if (status >= 3) {
      // SEVERE and worse: the device is already throttling — cheapest rung.
      _thermalFloor = ShaderQualityLevel.ladder.length - 1;
    } else if (status == 2) {
      // MODERATE: shed at least one rung of work before it gets worse.
      _thermalFloor = clampLevel(ShaderQualityLevel.defaultIndex + 1);
    } else {
      _thermalFloor = 0;
    }
    return effectiveLevel != before;
  }
}

/// Single switch behind every heavy visual effect
/// shader background and all BackdropFilter blurs. Opting in manually — or
/// running on an auto-detected low-end device — replaces them with cheap
/// solid fills so weak hardware stays usable.
///
/// Also owns the adaptive quality rung of the shader (see
/// [ShaderQualityPolicy]): measured frame timings and the thermal status move
/// the rung, the learned rung is persisted, and the manual light mode stays
/// the override above all of it.
class PerformanceModeService extends ChangeNotifier {
  PerformanceModeService();

  static const String _prefKey = 'performance.light_mode';
  static const String _shaderLevelKey = 'performance.shader_quality_level';

  bool _lightMode = false;
  final ShaderQualityPolicy _policy = ShaderQualityPolicy();
  final FrameRasterWindow _rasterWindow = FrameRasterWindow();
  bool _shaderAnimating = false;
  bool _timingsAttached = false;

  /// User preference only; does not include the automatic low-end detection.
  bool get lightModeEnabled => _lightMode;

  /// True when shaders and blurs must be replaced with solid fills.
  bool get effectsDisabled => computeEffectsDisabled(
    lightMode: _lightMode,
    deviceLowEnd: DevicePerformanceService.isLowEndDevice,
  );

  /// The rung the background shader renders with right now.
  ShaderQualityLevel get shaderQuality =>
      ShaderQualityLevel.ladder[_policy.effectiveLevel];

  static bool computeEffectsDisabled({
    required bool lightMode,
    required bool deviceLowEnd,
  }) {
    return lightMode || deviceLowEnd;
  }

  Future<void> load() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    _lightMode = prefs.getBool(_prefKey) ?? false;
    final int? storedLevel = prefs.getInt(_shaderLevelKey);
    if (storedLevel != null &&
        storedLevel >= 0 &&
        storedLevel < ShaderQualityLevel.ladder.length) {
      _policy.setLevel(storedLevel);
    }
    _policy.observeThermalStatus(DevicePerformanceService.thermalStatus.value);
    notifyListeners();
  }

  Future<void> setLightMode(bool value) async {
    if (value == _lightMode) return;
    _lightMode = value;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefKey, value);
  }

  /// Starts feeding measured frame timings and the thermal status into the
  /// quality policy. Idempotent; call once after [load].
  void startAdaptiveShaderQuality() {
    if (_timingsAttached) return;
    _timingsAttached = true;
    SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
    DevicePerformanceService.thermalStatus.addListener(_onThermalStatus);
  }

  /// Told by the shader widget whether the background is currently animating.
  /// Only frames rendered while it animates say anything about its cost; a
  /// static neutral background would otherwise look like endless headroom.
  void setShaderAnimating(bool animating) {
    _shaderAnimating = animating;
  }

  void _onFrameTimings(List<FrameTiming> timings) {
    if (!_shaderAnimating) return;
    final double budget = ShaderQualityPolicy.rasterBudgetMs(
      DevicePerformanceService.refreshRateHz,
    );
    for (final FrameTiming timing in timings) {
      final double? p90 = _rasterWindow.add(
        timing.rasterDuration.inMicroseconds / 1000,
      );
      if (p90 != null) observeRasterWindow(p90RasterMs: p90, budgetMs: budget);
    }
  }

  void _onThermalStatus() {
    if (_policy.observeThermalStatus(
      DevicePerformanceService.thermalStatus.value,
    )) {
      notifyListeners();
    }
  }

  /// One full raster window for the policy. Public so the persistence path
  /// can be exercised without real frame timings.
  void observeRasterWindow({
    required double p90RasterMs,
    required double budgetMs,
  }) {
    final int before = _policy.effectiveLevel;
    if (!_policy.observeWindow(p90RasterMs: p90RasterMs, budgetMs: budgetMs)) {
      return;
    }
    unawaited(_persistShaderLevel(_policy.level));
    if (_policy.effectiveLevel != before) notifyListeners();
  }

  Future<void> _persistShaderLevel(int level) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_shaderLevelKey, level);
  }

  @override
  void dispose() {
    if (_timingsAttached) {
      SchedulerBinding.instance.removeTimingsCallback(_onFrameTimings);
      DevicePerformanceService.thermalStatus.removeListener(_onThermalStatus);
    }
    super.dispose();
  }
}
