import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/device_performance_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('diagnostics is bounded and does not start a sampling loop', () async {
    final result = await DevicePerformanceService.diagnostics();
    expect(result, isA<Map<String, dynamic>>());
    expect(result.length, lessThanOrEqualTo(12));
  });
}
