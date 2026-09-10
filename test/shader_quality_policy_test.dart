import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('raster budget', () {
    test('follows the panel refresh rate', () {
      expect(ShaderQualityPolicy.rasterBudgetMs(60), 11);
      expect(ShaderQualityPolicy.rasterBudgetMs(60.000004), 11);
      expect(ShaderQualityPolicy.rasterBudgetMs(90), 8);
      expect(ShaderQualityPolicy.rasterBudgetMs(120), 6);
      expect(ShaderQualityPolicy.rasterBudgetMs(144), 6);
      // Unknown panel: assume the common 60 Hz case.
      expect(ShaderQualityPolicy.rasterBudgetMs(null), 11);
    });
  });

  group('ladder', () {
    test('only ever gets cheaper from the top rung down', () {
      final List<ShaderQualityLevel> ladder = ShaderQualityLevel.ladder;
      expect(ladder.length, greaterThanOrEqualTo(4));
      for (int i = 1; i < ladder.length; i++) {
        expect(
          ladder[i].resolutionScale,
          lessThanOrEqualTo(ladder[i - 1].resolutionScale),
        );
        expect(ladder[i].quality, lessThanOrEqualTo(ladder[i - 1].quality));
        expect(
          ladder[i].crossfadeAtSixtyHz ? 1 : 0,
          lessThanOrEqualTo(ladder[i - 1].crossfadeAtSixtyHz ? 1 : 0),
        );
      }
      // The default rung is the visually neutral 1/3 texture with full detail.
      final ShaderQualityLevel byDefault =
          ladder[ShaderQualityLevel.defaultIndex];
      expect(byDefault.resolutionScale, closeTo(1 / 3, 1e-9));
      expect(byDefault.quality, 1);
      expect(byDefault.crossfadeAtSixtyHz, isTrue);
      // The floor drops to the cheap noise (uQuality = 0) at 1/4 resolution.
      expect(ladder.last.quality, 0);
      expect(ladder.last.resolutionScale, closeTo(1 / 4, 1e-9));
      expect(ladder.last.crossfadeAtSixtyHz, isFalse);
    });
  });

  group('adaptive policy', () {
    test('steps down one rung per over-budget window, with a cooldown', () {
      final ShaderQualityPolicy policy = ShaderQualityPolicy(
        cooldownWindows: 2,
      );
      expect(policy.level, ShaderQualityLevel.defaultIndex);

      expect(policy.observeWindow(p90RasterMs: 14, budgetMs: 11), isTrue);
      expect(policy.level, ShaderQualityLevel.defaultIndex + 1);

      // Still over budget, but the previous step needs time to take effect.
      expect(policy.observeWindow(p90RasterMs: 14, budgetMs: 11), isFalse);
      expect(policy.observeWindow(p90RasterMs: 14, budgetMs: 11), isFalse);
      expect(policy.level, ShaderQualityLevel.defaultIndex + 1);

      expect(policy.observeWindow(p90RasterMs: 14, budgetMs: 11), isTrue);
      expect(policy.level, ShaderQualityLevel.defaultIndex + 2);
    });

    test('never steps below the floor rung', () {
      final ShaderQualityPolicy policy = ShaderQualityPolicy(
        cooldownWindows: 0,
      );
      for (int i = 0; i < 20; i++) {
        policy.observeWindow(p90RasterMs: 30, budgetMs: 6);
      }
      expect(policy.level, ShaderQualityLevel.ladder.length - 1);
      expect(policy.observeWindow(p90RasterMs: 30, budgetMs: 6), isFalse);
    });

    test(
      'recovers slowly after sustained headroom, never above the ceiling',
      () {
        final ShaderQualityPolicy policy = ShaderQualityPolicy(
          level: ShaderQualityLevel.defaultIndex + 2,
          cooldownWindows: 0,
          goodWindowsToRecover: 3,
        );
        // Under budget but without real headroom: no change.
        expect(policy.observeWindow(p90RasterMs: 9, budgetMs: 11), isFalse);
        expect(policy.observeWindow(p90RasterMs: 9, budgetMs: 11), isFalse);
        expect(policy.observeWindow(p90RasterMs: 9, budgetMs: 11), isFalse);
        expect(policy.level, ShaderQualityLevel.defaultIndex + 2);

        // Comfortably under half the budget for three windows: one rung up.
        expect(policy.observeWindow(p90RasterMs: 4, budgetMs: 11), isFalse);
        expect(policy.observeWindow(p90RasterMs: 4, budgetMs: 11), isFalse);
        expect(policy.observeWindow(p90RasterMs: 4, budgetMs: 11), isTrue);
        expect(policy.level, ShaderQualityLevel.defaultIndex + 1);

        // A single bad window resets the streak.
        expect(policy.observeWindow(p90RasterMs: 4, budgetMs: 11), isFalse);
        expect(policy.observeWindow(p90RasterMs: 12, budgetMs: 11), isTrue);
        expect(policy.level, ShaderQualityLevel.defaultIndex + 2);

        for (int i = 0; i < 30; i++) {
          policy.observeWindow(p90RasterMs: 2, budgetMs: 11);
        }
        // Auto-recovery stops at the default rung: the rungs above it cost more
        // GPU for no visible gain and are never climbed on their own.
        expect(policy.level, ShaderQualityLevel.defaultIndex);
      },
    );

    test(
      'thermal status imposes a floor without forgetting the learned level',
      () {
        final ShaderQualityPolicy policy = ShaderQualityPolicy();
        expect(policy.effectiveLevel, ShaderQualityLevel.defaultIndex);

        // PowerManager.THERMAL_STATUS_MODERATE: at least one rung down.
        expect(policy.observeThermalStatus(2), isTrue);
        expect(
          policy.effectiveLevel,
          greaterThanOrEqualTo(ShaderQualityLevel.defaultIndex + 1),
        );
        expect(policy.level, ShaderQualityLevel.defaultIndex);

        // THERMAL_STATUS_SEVERE and above: the cheapest rung.
        expect(policy.observeThermalStatus(3), isTrue);
        expect(policy.effectiveLevel, ShaderQualityLevel.ladder.length - 1);
        expect(policy.observeThermalStatus(5), isFalse);
        expect(policy.effectiveLevel, ShaderQualityLevel.ladder.length - 1);

        // Back to NONE/LIGHT: the learned level is what applies again.
        expect(policy.observeThermalStatus(1), isTrue);
        expect(policy.effectiveLevel, ShaderQualityLevel.defaultIndex);
        expect(policy.observeThermalStatus(0), isFalse);
      },
    );
  });

  group('raster window', () {
    test('reports the p90 once the window is full and then starts over', () {
      final FrameRasterWindow window = FrameRasterWindow(size: 10);
      for (int i = 1; i <= 9; i++) {
        expect(window.add(i.toDouble()), isNull);
      }
      // Values 1..9 plus 100: the 90th percentile is the 9th of 10 sorted.
      expect(window.add(100), 9);
      expect(window.add(50), isNull);
    });
  });

  group('service', () {
    test('restores the persisted level and persists later changes', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'performance.shader_quality_level': ShaderQualityLevel.defaultIndex + 2,
      });
      final PerformanceModeService service = PerformanceModeService();
      addTearDown(service.dispose);
      await service.load();
      expect(
        service.shaderQuality,
        ShaderQualityLevel.ladder[ShaderQualityLevel.defaultIndex + 2],
      );

      int notifications = 0;
      service.addListener(() => notifications++);
      service.observeRasterWindow(p90RasterMs: 20, budgetMs: 11);
      expect(
        service.shaderQuality,
        ShaderQualityLevel.ladder[ShaderQualityLevel.defaultIndex + 3],
      );
      expect(notifications, 1);
      // Persistence is asynchronous; let it flush.
      await Future<void>.delayed(Duration.zero);
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getInt('performance.shader_quality_level'),
        ShaderQualityLevel.defaultIndex + 3,
      );
    });

    test(
      'an out-of-range persisted level falls back to the default rung',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'performance.shader_quality_level': 99,
        });
        final PerformanceModeService service = PerformanceModeService();
        addTearDown(service.dispose);
        await service.load();
        expect(
          service.shaderQuality,
          ShaderQualityLevel.ladder[ShaderQualityLevel.defaultIndex],
        );
      },
    );

    test(
      'light mode stays the manual override regardless of the rung',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'performance.light_mode': true,
          'performance.shader_quality_level': 0,
        });
        final PerformanceModeService service = PerformanceModeService();
        addTearDown(service.dispose);
        await service.load();
        expect(service.effectsDisabled, isTrue);
        expect(service.shaderQuality, ShaderQualityLevel.ladder[0]);
      },
    );
  });
}
