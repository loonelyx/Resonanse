import 'dart:ui';

import 'package:flutter/material.dart';

import '../../core/utils/performance_mode_service.dart';

/// BackdropFilter drop-in that degrades gracefully on the weak-devices mode.
///
/// With blur available it behaves like [BackdropFilter]. With effects
/// disabled it does NOT leave the child floating on a transparent panel —
/// the glass look would collapse into overlapping unreadable layers — but
/// swaps the missing blur for a dense baked fill (the colour a dark blurred
/// backdrop averages to), keeping the panel legible at zero GPU cost.
/// Keeps call sites free of performance-mode plumbing: the widget subscribes
/// to [PerformanceModeService] itself.
class OptionalBlur extends StatelessWidget {
  const OptionalBlur({
    required this.sigma,
    required this.child,
    this.tileMode = TileMode.clamp,
    this.grouped = false,
    this.fallbackColor,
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

  /// Opaque-ish fill used when effects are disabled. Defaults to the app's
  /// baked-glass colour; panels that already paint their own dark fill can
  /// pass [Colors.transparent] to keep it.
  final Color? fallbackColor;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (performanceEffectsDisabled(context)) {
      return ColoredBox(
        color: fallbackColor ?? _kBakedGlassColor,
        child: child,
      );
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

/// What a heavily blurred dark backdrop averages to: the "baked blur" the
/// light mode paints instead of running one. Matches GlassDialog's 0.72
/// black panel, so disabled-effects panels and modal dialogs agree.
const Color _kBakedGlassColor = Color(0xB8000000);

