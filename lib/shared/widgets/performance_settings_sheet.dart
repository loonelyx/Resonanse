import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/utils/device_performance_service.dart';
import '../../core/utils/performance_mode_service.dart';
import 'blurred_container.dart';

/// Opens the lightweight-mode settings sheet ("Для слабых устройств").
///
/// Presented in the same glass language as the status center sheet (see
/// `AppStatusOrb` details): shared blur sigma, dense fallback fill on weak
/// devices, top radius 26, hairline border and drag handle — so the two
/// bottom sheets read as one family. The toggle takes effect immediately:
/// shaders and every BackdropFilter blur swap to solid dark fills while the
/// sheet is still open.
Future<void> showPerformanceSettingsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (BuildContext sheetContext) {
      return const PerformanceSettingsSheet();
    },
  );
}

class PerformanceSettingsSheet extends StatelessWidget {
  const PerformanceSettingsSheet({super.key});

  static const BorderRadius sheetBorderRadius = BorderRadius.vertical(
    top: Radius.circular(26),
  );

  @override
  Widget build(BuildContext context) {
    final PerformanceModeService service = context
        .watch<PerformanceModeService>();
    final bool lowPerformanceGlass = DevicePerformanceService.isLowEndDevice;

    return BlurredContainer(
      sigma: lowPerformanceGlass ? 2 : UIConstants.blurSigma,
      opacity: lowPerformanceGlass ? 0.66 : 0.44,
      borderRadius: sheetBorderRadius,
      border: Border.all(
        color: Colors.white.withValues(alpha: 0.12),
        width: UIConstants.borderWidth,
      ),
      child: Container(
        decoration: const BoxDecoration(
          color: Color(0x1A25252D),
          borderRadius: sheetBorderRadius,
        ),
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      'Настройки',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: service.lightModeEnabled,
                onChanged: (bool value) => service.setLightMode(value),
                title: const Text(
                  'Для слабых устройств',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Отключает анимированный фон и размытия, заменяя их тёмной '
                  'заливкой. Экономит заряд и ускоряет работу на слабых '
                  'телефонах.',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
