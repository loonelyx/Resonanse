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

/// Single switch behind every heavy visual effect
/// shader background and all BackdropFilter blurs. Opting in manually — or
/// running on an auto-detected low-end device — replaces them with cheap
/// solid fills so weak hardware stays usable.
class PerformanceModeService extends ChangeNotifier {
  PerformanceModeService();

  static const String _prefKey = 'performance.light_mode';

  bool _lightMode = false;

  /// User preference only; does not include the automatic low-end detection.
  bool get lightModeEnabled => _lightMode;

  /// True when shaders and blurs must be replaced with solid fills.
  bool get effectsDisabled => computeEffectsDisabled(
    lightMode: _lightMode,
    deviceLowEnd: DevicePerformanceService.isLowEndDevice,
  );

  static bool computeEffectsDisabled({
    required bool lightMode,
    required bool deviceLowEnd,
  }) {
    return lightMode || deviceLowEnd;
  }

  Future<void> load() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    _lightMode = prefs.getBool(_prefKey) ?? false;
    notifyListeners();
  }

  Future<void> setLightMode(bool value) async {
    if (value == _lightMode) return;
    _lightMode = value;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefKey, value);
  }
}
