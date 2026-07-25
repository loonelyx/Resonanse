import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/error_log_service.dart';

void main() {
  test('redacts credentials, signed media URLs and local paths', () {
    final String redacted = ErrorLogService.redact(
      'Bearer secret.token '
      'https://api.example.com/media/abc/file.mp3?ticket=secret '
      r'C:\Users\Max\Music\track.mp3 '
      '/storage/emulated/0/Music/track.mp3',
    );

    expect(redacted, isNot(contains('secret.token')));
    expect(redacted, isNot(contains('/media/abc')));
    expect(redacted, isNot(contains('ticket=secret')));
    expect(redacted, isNot(contains(r'C:\Users\Max')));
    expect(redacted, isNot(contains('/storage/emulated')));
    expect(redacted, contains('[REDACTED]'));
  });
}
