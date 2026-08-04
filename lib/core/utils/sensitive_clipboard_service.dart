import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef SensitiveClipboardCopyHandler =
    Future<bool> Function(String text, Duration clearAfter);

/// Android-only clipboard bridge for recovery credentials.
///
/// The native side marks the clip as sensitive and clears it only if the same
/// value is still present, so a newer clipboard value is never overwritten.
class SensitiveClipboardService {
  SensitiveClipboardService._();

  static const MethodChannel _channel = MethodChannel(
    'com.resonanse.app/sensitive_clipboard',
  );
  static const Duration recoveryKeyLifetime = Duration(seconds: 60);

  @visibleForTesting
  static SensitiveClipboardCopyHandler? debugCopyHandler;

  static Future<bool> copyRecoveryKey(String rawKey) async {
    final String key = rawKey.trim();
    if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(key)) return false;

    final SensitiveClipboardCopyHandler? handler = debugCopyHandler;
    if (handler != null) return handler(key, recoveryKeyLifetime);

    try {
      return await _channel.invokeMethod<bool>(
            'copyRecoveryKey',
            <String, Object>{
              'text': key,
              'clearAfterSeconds': recoveryKeyLifetime.inSeconds,
            },
          ) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
