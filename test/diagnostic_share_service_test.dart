import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/diagnostic_share_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel = MethodChannel(
    'com.resonanse.app/diagnostic_share',
  );

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'delegates bounded non-empty report to the Android share sheet',
    () async {
      MethodCall? received;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            received = call;
            return true;
          });

      expect(await DiagnosticShareService.shareText(' safe report '), isTrue);
      expect(received?.method, 'shareText');
      expect(received?.arguments['text'], 'safe report');
      expect(received?.arguments['title'], 'Диагностический отчёт Resonanse');
    },
  );

  test('rejects empty and oversized text before a platform call', () async {
    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls += 1;
          return true;
        });

    expect(await DiagnosticShareService.shareText('  '), isFalse);
    expect(
      await DiagnosticShareService.shareText(
        'x' * (DiagnosticShareService.maxTextLength + 1),
      ),
      isFalse,
    );
    expect(calls, 0);
  });

  test(
    'missing platform implementation fails without exposing the report',
    () async {
      expect(await DiagnosticShareService.shareText('report'), isFalse);
    },
  );
}
