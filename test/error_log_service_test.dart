import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/error_log_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  test('export redacts legacy stored entries again', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'error_log_entries': <String>[
        ErrorLogEntry(
          timestamp: DateTime.utc(2026, 8, 3),
          source: 'legacy Bearer old.token',
          message:
              'failed at https://api.example.com/media/id/file?ticket=secret',
          stackTrace: r'C:\Users\Max\private\trace.dart',
        ).serialize(),
      ],
    });

    final String report = await ErrorLogService.exportText();

    expect(report, isNot(contains('old.token')));
    expect(report, isNot(contains('ticket=secret')));
    expect(report, isNot(contains(r'C:\Users\Max')));
    expect(report, contains('[REDACTED]'));
  });
}
