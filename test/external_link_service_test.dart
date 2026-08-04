import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/external_link_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel(
    'com.resonanse.app/external_links',
  );

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('only delegates HTTPS update links to the platform', () async {
    var platformCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          platformCalls += 1;
          expect(call.method, 'openHttpsUrl');
          expect(call.arguments['url'], 'https://example.com/update');
          return true;
        });

    expect(
      await ExternalLinkService.openHttpsUrl('https://example.com/update'),
      isTrue,
    );
    expect(
      await ExternalLinkService.openHttpsUrl('http://example.com'),
      isFalse,
    );
    expect(await ExternalLinkService.openHttpsUrl('not a URL'), isFalse);
    expect(platformCalls, 1);
  });

  test('reports a missing platform implementation without throwing', () async {
    expect(
      await ExternalLinkService.openHttpsUrl('https://example.com/update'),
      isFalse,
    );
  });
}
