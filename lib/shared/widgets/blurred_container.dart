import 'dart:ui';

import 'package:flutter/material.dart';

import '../../core/utils/performance_mode_service.dart';

/// Контейнер с эффектом блюра (Dual Kawase алгоритм через BackdropFilter).
/// В облегчённом режиме блюр заменяется плотной тёмной заливкой («запечённый
/// блюр»): панель остаётся читаемой, слои не просвечивают друг сквозь друга.
class BlurredContainer extends StatelessWidget {
  const BlurredContainer({
    required this.child,
    this.sigma = 10.0,
    this.opacity = 0.3,
    this.borderRadius,
    this.border,
    this.padding,
    this.grouped = false,
    super.key,
  });

  final Widget child;
  final double sigma;
  final double opacity;
  final BorderRadius? borderRadius;
  final Border? border;
  final EdgeInsetsGeometry? padding;

  /// Share the backdrop input with the nearest enclosing [BackdropGroup].
  ///
  /// Each [BackdropFilter] normally samples and blurs the backdrop on its own,
  /// so a list of ten glass cards costs ten full blur passes per frame. Cards
  /// that share a backdrop key are blurred once by the engine, with a visually
  /// identical result.
  ///
  /// Only set this for siblings that do NOT overlap each other — list rows,
  /// separate sections. Overlapping filters sharing one key render as if only
  /// one of them applied.
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    final Widget content = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: opacity),
        borderRadius: borderRadius,
        border: border,
      ),
      child: child,
    );

    final bool blurAllowed = sigma > 0 && !performanceEffectsDisabled(context);
    if (!blurAllowed) {
      // Baked-blur fallback: without the backdrop pass, a 0.14-alpha panel
      // would let underlying content bleed through and stack unreadably.
      // A dense dark fill approximates what this panel looked like blurred,
      // at zero GPU cost — the weak-device mode stays usable and calm.
      final double bakedOpacity = opacity >= 0.6
          ? opacity
          : (0.62 + opacity * 0.2).clamp(0.62, 0.9);
      return ClipRRect(
        borderRadius: borderRadius ?? BorderRadius.zero,
        child: ColoredBox(
          color: Colors.black.withValues(alpha: bakedOpacity),
          child: content,
        ),
      );
    }

    final ImageFilter filter = ImageFilter.blur(
      sigmaX: sigma,
      sigmaY: sigma,
      tileMode: TileMode.clamp,
    );
    return ClipRRect(
      borderRadius: borderRadius ?? BorderRadius.zero,
      child: grouped
          ? BackdropFilter.grouped(filter: filter, child: content)
          : BackdropFilter(filter: filter, child: content),
    );
  }
}
