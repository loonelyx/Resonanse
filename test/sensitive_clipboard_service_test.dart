import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/sensitive_clipboard_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel(
    'com.resonanse.app/sensitive_clipboard',
  );

  tearDown(() {
    SensitiveClipboardService.debugCopyHandler = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'copies a valid recovery key with the bounded native lifetime',
    () async {
      MethodCall? observedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            observedCall = call;
            return true;
          });
      final String key = 'a' * 43;

      expect(await SensitiveClipboardService.copyRecoveryKey(key), isTrue);
      expect(observedCall?.method, 'copyRecoveryKey');
      expect(observedCall?.arguments, <String, Object>{
        'text': key,
        'clearAfterSeconds': 60,
      });
    },
  );

  test(
    'rejects malformed values before touching the platform clipboard',
    () async {
      var calls = 0;
      SensitiveClipboardService.debugCopyHandler =
          (String text, Duration clearAfter) async {
            calls += 1;
            return true;
          };

      expect(
        await SensitiveClipboardService.copyRecoveryKey('not-a-recovery-key'),
        isFalse,
      );
      expect(calls, 0);
    },
  );

  test('fails closed when the Android bridge is unavailable', () async {
    expect(await SensitiveClipboardService.copyRecoveryKey('b' * 43), isFalse);
  });
}
