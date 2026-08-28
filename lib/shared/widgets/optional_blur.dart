import 'dart:ui';

import 'package:flutter/material.dart';

import '../../core/utils/performance_mode_service.dart';

/// BackdropFilter drop-in that collapses to a plain [child] while the
/// weak-devices mode is active. Keeps call sites free of performance-mode
/// plumbing: the widget subscribes to [PerformanceModeService] itself.
class OptionalBlur extends StatelessWidget {
  const OptionalBlur({
    required this.sigma,
    required this.child,
    this.tileMode = TileMode.clamp,
    super.key,
  });

  final double sigma;
  final TileMode tileMode;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (performanceEffectsDisabled(context)) {
      return child;
    }
    return BackdropFilter(
      filter: ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: tileMode,
      ),
      child: child,
    );
  }
}
