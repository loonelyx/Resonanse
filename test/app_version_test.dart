import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/app_version.dart';

void main() {
  test('extracts Flutter build number', () {
    expect(AppVersion.buildNumberOf('1.2.3+42'), 42);
  });

  test('compares legacy semantic versions deterministically', () {
    expect(
      AppVersion.buildNumberOf('1.2.0'),
      greaterThan(AppVersion.buildNumberOf('1.1.9')),
    );
  });
}
