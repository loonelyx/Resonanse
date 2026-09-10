import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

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

  /// Refresh rate the window is actually running at, in Hz, once the platform
  /// has answered. Null on non-Android platforms or when the query failed.
  static double? get refreshRateHz => _refreshRateHz;

  /// Every refresh rate the panel offers at its current resolution.
  static List<double> get availableRefreshRates => _availableRefreshRates;

  /// True when the display runs above 60 Hz. The native side has already asked
  /// the compositor for the fastest mode by this point, so this reports the
  /// result rather than a capability.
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
    if (call.method == 'thermalStatus') {
      final Object? status = call.arguments;
      if (status is num) thermalStatus.value = status.toInt();
      return null;
    }
    throw MissingPluginException('Unknown performance callback ${call.method}');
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
