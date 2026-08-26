import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PerformanceModeService', () {
    test('defaults to effects enabled when no preference is stored', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final PerformanceModeService service = PerformanceModeService();
      await service.load();

      expect(service.lightModeEnabled, isFalse);
      expect(service.effectsDisabled, isFalse);
    });

    test('setLightMode persists and notifies listeners', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final PerformanceModeService service = PerformanceModeService();
      await service.load();
      int notifications = 0;
      service.addListener(() => notifications++);

      await service.setLightMode(true);

      expect(service.lightModeEnabled, isTrue);
      expect(service.effectsDisabled, isTrue);
      expect(notifications, 1);

      // A fresh instance reads the persisted value back.
      final PerformanceModeService reloaded = PerformanceModeService();
      await reloaded.load();
      expect(reloaded.lightModeEnabled, isTrue);
    });

    test('disabling the mode restores heavy effects', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'performance.light_mode': true,
      });
      final PerformanceModeService service = PerformanceModeService();
      await service.load();
      expect(service.effectsDisabled, isTrue);

      await service.setLightMode(false);

      expect(service.lightModeEnabled, isFalse);
      expect(service.effectsDisabled, isFalse);
    });

    test('computeEffectsDisabled treats a low-end device as light mode', () {
      expect(
        PerformanceModeService.computeEffectsDisabled(
          lightMode: false,
          deviceLowEnd: true,
        ),
        isTrue,
      );
      expect(
        PerformanceModeService.computeEffectsDisabled(
          lightMode: false,
          deviceLowEnd: false,
        ),
        isFalse,
      );
      expect(
        PerformanceModeService.computeEffectsDisabled(
          lightMode: true,
          deviceLowEnd: false,
        ),
        isTrue,
      );
    });
  });
}
