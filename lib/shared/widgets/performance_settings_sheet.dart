import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/utils/performance_mode_service.dart';

/// Opens the lightweight-mode settings sheet ("Для слабых устройств").
/// The toggle takes effect immediately: shaders and every BackdropFilter
/// blur swap to solid dark fills while the sheet is still open.
Future<void> showPerformanceSettingsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: false,
    builder: (BuildContext sheetContext) {
      return const PerformanceSettingsSheet();
    },
  );
}

class PerformanceSettingsSheet extends StatelessWidget {
  const PerformanceSettingsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final PerformanceModeService service = context
        .watch<PerformanceModeService>();
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Настройки',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            SwitchListTile(
              value: service.lightModeEnabled,
              onChanged: (bool value) => service.setLightMode(value),
              title: const Text('Для слабых устройств'),
              subtitle: const Text(
                'Отключает анимированный фон и размытия, заменяя их тёмной '
                'заливкой. Экономит заряд и ускоряет работу на слабых '
                'телефонах.',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
