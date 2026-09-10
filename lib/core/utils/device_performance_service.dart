import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

/// Decides when the window should ask for the panel's fastest refresh rate.
///
/// Pure state machine over an injected clock: the fastest mode is requested
/// while the user is touching the screen and for [idleTimeout] afterwards;
/// then the window goes back to 60 Hz. Playback with the phone lying on the
/// table does not need 120 Hz — the background refreshes at 30 Hz and the UI
/// animations were designed for 60 — but it does pay twice the rasterisation
/// for it on a 120 Hz panel.
class RefreshRateInteractionPolicy {
  RefreshRateInteractionPolicy({this.idleTimeout = const Duration(seconds: 4)});

  final Duration idleTimeout;
  bool _interactive = false;
  Duration? _lastInteraction;

  /// True while the fastest mode is (to be) requested.
  bool get interactive => _interactive;

  /// Records a touch at [now]. Returns true when the platform must be
  /// switched to the fastest mode; repeated touches while already interactive
  /// only refresh the timeout.
  bool noteInteraction(Duration now) {
    _lastInteraction = now;
    if (_interactive) return false;
    _interactive = true;
    return true;
  }

  /// Evaluates the idle timeout at [now]. Returns true when the platform must
  /// be switched back to the idle mode.
  bool noteIdleCheck(Duration now) {
    final Duration? last = _lastInteraction;
    if (!_interactive || last == null) return false;
    if (now - last < idleTimeout) return false;
    _interactive = false;
    return true;
  }

  /// Delay until the idle timeout would expire, or null when already idle.
  Duration? nextIdleCheckDelay(Duration now) {
    final Duration? last = _lastInteraction;
    if (!_interactive || last == null) return null;
    final Duration remaining = idleTimeout - (now - last);
    return remaining.isNegative ? Duration.zero : remaining;
  }
}

class DevicePerformanceService {
  DevicePerformanceService._();

  static const MethodChannel _channel = MethodChannel(
    'com.resonanse.app/performance',
  );

  static bool _isLowEndDevice = false;
  static int? _androidMemoryClassMb;
  static double? _refreshRateHz;
  static List<double> _availableRefreshRates = const <double>[];

  /// Android `PowerManager` thermal status: 0 NONE, 1 LIGHT, 2 MODERATE,
  /// 3 SEVERE, 4 CRITICAL, 5 EMERGENCY, 6 SHUTDOWN. Stays 0 where the
  /// platform does not report one (API < 29, other platforms).
  static final ValueNotifier<int> thermalStatus = ValueNotifier<int>(0);

  static bool get isLowEndDevice => _isLowEndDevice;
  static int? get androidMemoryClassMb => _androidMemoryClassMb;

  /// Byte budget for Flutter's decoded-image cache given the Android memory
  /// class (`ActivityManager.memoryClass`, MB per app heap).
  ///
  /// The framework default of 100 MiB was never configured, so a 256 MB-class
  /// mid-range phone could spend nearly half its heap on decoded covers before
  /// the cache evicted anything, and paid for it in GC pauses and jank. An
  /// unknown class keeps the framework default.
  static int imageCacheBudgetBytes(int? memoryClassMb) {
    const int mib = 1024 * 1024;
    if (memoryClassMb == null) return 100 * mib;
    if (memoryClassMb <= 192) return 24 * mib;
    if (memoryClassMb <= 256) return 40 * mib;
    if (memoryClassMb <= 384) return 64 * mib;
    return 100 * mib;
  }

  /// Applies [imageCacheBudgetBytes] to the live [ImageCache].
  static void applyImageCacheBudget({required int? memoryClassMb}) {
    PaintingBinding.instance.imageCache.maximumSizeBytes =
        imageCacheBudgetBytes(memoryClassMb);
  }

  /// Refresh rate the window is running at (or has just asked for), in Hz,
  /// once the platform has answered. Follows the interaction-driven policy:
  /// the fastest mode while the user touches the screen, 60 Hz when idle.
  /// Null on non-Android platforms or when the query failed.
  static double? get refreshRateHz => _refreshRateHz;

  /// Every refresh rate the panel offers at its current resolution.
  static List<double> get availableRefreshRates => _availableRefreshRates;

  /// True when the display runs above 60 Hz right now. At launch the native
  /// side has already asked for the fastest mode, so this reports the result
  /// rather than a capability.
  static bool get isHighRefreshRate => (_refreshRateHz ?? 60) > 65;

  static Future<void> initialize() async {
    if (!Platform.isAndroid) return;
    // The native side pushes thermal status changes over the same channel.
    _channel.setMethodCallHandler(_handleNativeCall);
    try {
      final Map<dynamic, dynamic>? profile = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('getProfile');
      final bool isLowRamDevice = profile?['isLowRamDevice'] == true;
      _androidMemoryClassMb = (profile?['memoryClassMb'] as num?)?.round();
      _isLowEndDevice =
          isLowRamDevice ||
          (_androidMemoryClassMb != null && _androidMemoryClassMb! <= 192);
      _refreshRateHz = (profile?['refreshRate'] as num?)?.toDouble();
      _availableRefreshRates =
          (profile?['availableRefreshRates'] as List<dynamic>?)
              ?.map((dynamic rate) => (rate as num).toDouble())
              .toList(growable: false) ??
          const <double>[];
      final num? initialThermalStatus = profile?['thermalStatus'] as num?;
      if (initialThermalStatus != null) {
        thermalStatus.value = initialThermalStatus.toInt();
      }
      // Launch counts as an interaction: the window starts on the fastest
      // mode (as before) and drops to 60 Hz if nobody touches the screen.
      noteUserInteraction();
      applyImageCacheBudget(memoryClassMb: _androidMemoryClassMb);
      debugPrint(
        '[Performance] lowEnd=$_isLowEndDevice '
        'memoryClassMb=$_androidMemoryClassMb '
        'refreshRate=$_refreshRateHz '
        'available=$_availableRefreshRates',
      );
    } on PlatformException catch (error) {
      debugPrint('[Performance] Android profile unavailable: $error');
    }
  }

  static Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'thermalStatus':
        final Object? status = call.arguments;
        if (status is num) thermalStatus.value = status.toInt();
        return null;
      case 'refreshRate':
        // The refresh-rate policy changed the window's mode; the raster
        // budget in PerformanceModeService follows the rate now in effect.
        final Object? rate = call.arguments;
        if (rate is num && rate > 0) _refreshRateHz = rate.toDouble();
        return null;
    }
    throw MissingPluginException('Unknown performance callback ${call.method}');
  }

  static final RefreshRateInteractionPolicy _refreshRatePolicy =
      RefreshRateInteractionPolicy();
  static final Stopwatch _interactionClock = Stopwatch()..start();
  static Timer? _idleTimer;

  /// Call on every pointer event reaching the app. Cheap by design: the
  /// platform is only told when the interactive state actually flips, and
  /// the idle timer is armed once rather than reset per event.
  static void noteUserInteraction() {
    if (!Platform.isAndroid) return;
    final Duration now = _interactionClock.elapsed;
    if (_refreshRatePolicy.noteInteraction(now)) {
      _applyRefreshRatePolicy(interactive: true);
    }
    _idleTimer ??= Timer(_refreshRatePolicy.idleTimeout, _checkIdle);
  }

  static void _checkIdle() {
    _idleTimer = null;
    final Duration now = _interactionClock.elapsed;
    if (_refreshRatePolicy.noteIdleCheck(now)) {
      _applyRefreshRatePolicy(interactive: false);
      return;
    }
    final Duration? remaining = _refreshRatePolicy.nextIdleCheckDelay(now);
    if (remaining != null) _idleTimer = Timer(remaining, _checkIdle);
  }

  static void _applyRefreshRatePolicy({required bool interactive}) {
    unawaited(
      _channel
          .invokeMethod<void>('setRefreshRatePolicy', <String, Object>{
            'interactive': interactive,
          })
          .catchError((Object error) {
            // An older native side without this method simply keeps its own
            // default; the policy is an optimisation, not a requirement.
            assert(() {
              debugPrint(
                '[Performance] refresh-rate policy unavailable: $error',
              );
              return true;
            }());
          }),
    );
  }

  static Future<Map<String, dynamic>> diagnostics() async {
    if (!Platform.isAndroid) {
      return <String, dynamic>{'platform': Platform.operatingSystem};
    }
    try {
      final Map<dynamic, dynamic>? raw = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('getDiagnostics');
      return raw?.map(
            (dynamic key, dynamic value) => MapEntry(key.toString(), value),
          ) ??
          <String, dynamic>{};
    } on PlatformException {
      return <String, dynamic>{};
    }
  }
}
