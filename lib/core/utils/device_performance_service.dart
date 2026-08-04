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

  static bool get isLowEndDevice => _isLowEndDevice;
  static int? get androidMemoryClassMb => _androidMemoryClassMb;

  static Future<void> initialize() async {
    if (!Platform.isAndroid) return;
    try {
      final Map<dynamic, dynamic>? profile = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('getProfile');
      final bool isLowRamDevice = profile?['isLowRamDevice'] == true;
      _androidMemoryClassMb = (profile?['memoryClassMb'] as num?)?.round();
      _isLowEndDevice =
          isLowRamDevice ||
          (_androidMemoryClassMb != null && _androidMemoryClassMb! <= 192);
      debugPrint(
        '[Performance] lowEnd=$_isLowEndDevice '
        'memoryClassMb=$_androidMemoryClassMb',
      );
    } on PlatformException catch (error) {
      debugPrint('[Performance] Android profile unavailable: $error');
    }
  }
}
