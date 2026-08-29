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
    this.grouped = false,
    super.key,
  });

  final double sigma;
  final TileMode tileMode;

  /// Share the backdrop input with the nearest enclosing [BackdropGroup].
  ///
  /// Only safe for panels that do not overlap another grouped filter: filters
  /// sharing a backdrop key paint as if a single filter were applied inside the
  /// overlapping region.
  final bool grouped;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (performanceEffectsDisabled(context)) {
      return child;
    }
    final ImageFilter filter = ImageFilter.blur(
      sigmaX: sigma,
      sigmaY: sigma,
      tileMode: tileMode,
    );
    if (grouped) {
      return BackdropFilter.grouped(filter: filter, child: child);
    }
    return BackdropFilter(filter: filter, child: child);
  }
}
