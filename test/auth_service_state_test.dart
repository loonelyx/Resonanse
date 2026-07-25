import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:resonanse/core/utils/auth_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('com.resonanse.app/secure_storage');
  final Map<String, String> secureValues = <String, String>{};

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    secureValues.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      switch (call.method) {
        case 'read':
          return secureValues[call.arguments['key'] as String];
        case 'write':
          secureValues[call.arguments['key'] as String] = call.arguments['value'] as String;
          return true;
        case 'delete':
          secureValues.remove(call.arguments['key'] as String);
          return true;
        default:
          return null;
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('clears a restored half-authenticated state', () async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString('auth_user_id', 'user_123');
    await AuthService.instance.load();

    expect(AuthService.instance.isAuthenticated, isFalse);
    expect(AuthService.instance.token, isNull);
    expect(AuthService.instance.userId, isNull);
  });
}
