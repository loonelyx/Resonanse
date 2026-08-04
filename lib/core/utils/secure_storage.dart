import 'package:flutter/services.dart';

class SecureStorage {
  SecureStorage._();

  static const MethodChannel _channel = MethodChannel(
    'com.resonanse.app/secure_storage',
  );

  static Future<String?> read(String key) =>
      _channel.invokeMethod<String>('read', <String, String>{'key': key});

  static Future<void> write(String key, String value) async {
    await _channel.invokeMethod<bool>('write', <String, String>{
      'key': key,
      'value': value,
    });
  }

  static Future<void> delete(String key) async {
    await _channel.invokeMethod<bool>('delete', <String, String>{'key': key});
  }
}
