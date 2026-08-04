import 'dart:ui';

import 'package:flutter/material.dart';

/// Контейнер с эффектом блюра (Dual Kawase алгоритм через BackdropFilter)
class BlurredContainer extends StatelessWidget {
  const BlurredContainer({
    required this.child,
    this.sigma = 10.0,
    this.opacity = 0.3,
    this.borderRadius,
    this.border,
    this.padding,
    super.key,
  });

  final Widget child;
  final double sigma;
  final double opacity;
  final BorderRadius? borderRadius;
  final Border? border;
  final EdgeInsetsGeometry? padding;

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

    return ClipRRect(
      borderRadius: borderRadius ?? BorderRadius.zero,
      child: sigma <= 0
          ? content
          : BackdropFilter(
              filter: ImageFilter.blur(
                sigmaX: sigma,
                sigmaY: sigma,
                tileMode: TileMode.clamp,
              ),
              child: content,
            ),
    );
  }
}
