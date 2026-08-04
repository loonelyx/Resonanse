import 'package:flutter/services.dart';

typedef DiagnosticShareInvoker =
    Future<bool> Function(String text, String title);

class DiagnosticShareService {
  DiagnosticShareService._();

  static const int maxTextLength = 128 * 1024;
  static const MethodChannel _channel = MethodChannel(
    'com.resonanse.app/diagnostic_share',
  );

  static Future<bool> shareText(
    String text, {
    String title = 'Диагностический отчёт Resonanse',
  }) async {
    final String cleaned = text.trim();
    if (cleaned.isEmpty || cleaned.length > maxTextLength) return false;
    try {
      return await _channel.invokeMethod<bool>('shareText', <String, String>{
            'text': cleaned,
            'title': title,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
