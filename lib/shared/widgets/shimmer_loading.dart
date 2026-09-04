import 'package:flutter/material.dart';

import '../../core/utils/performance_mode_service.dart';

/// A single, reusable shimmer pass for skeleton layouts.
///
/// Keep one [ShimmerLoading] around a group of placeholders instead of
/// animating every shape independently. Apart from looking more coherent,
/// this makes the highlight travel through the whole composition as one
/// continuous light source.
class ShimmerLoading extends StatefulWidget {
  const ShimmerLoading({
    required this.child,
    this.enabled = true,
    this.duration = const Duration(milliseconds: 1450),
    super.key,
  });

  final Widget child;
  final bool enabled;
  final Duration duration;

  @override
  State<ShimmerLoading> createState() => _ShimmerLoadingState();
}

class _ShimmerLoadingState extends State<ShimmerLoading>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _effectsDisabled = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
    _syncAnimation();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _effectsDisabled = performanceEffectsDisabledDependency(context);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant ShimmerLoading oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
    }
    if (oldWidget.enabled != widget.enabled) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    if (widget.enabled && !_effectsDisabled) {
      _controller.repeat();
    } else {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || _effectsDisabled) return widget.child;

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        child: widget.child,
        builder: (BuildContext context, Widget? child) {
          final double travel = _controller.value * 3 - 1;
          return ShaderMask(
            blendMode: BlendMode.srcATop,
            shaderCallback: (Rect bounds) {
              return LinearGradient(
                begin: Alignment(travel - 1, -0.25),
                end: Alignment(travel + 1, 0.25),
                colors: <Color>[
                  Colors.white.withValues(alpha: 0.08),
                  Colors.white.withValues(alpha: 0.28),
                  Colors.white.withValues(alpha: 0.08),
                ],
                stops: const <double>[0.34, 0.5, 0.66],
              ).createShader(bounds);
            },
            child: child,
          );
        },
      ),
    );
  }
}

/// A neutral skeleton shape intended to be grouped under [ShimmerLoading].
class ShimmerBox extends StatelessWidget {
  const ShimmerBox({
    required this.height,
    this.width,
    this.borderRadius = 10,
    super.key,
  });

  final double height;
  final double? width;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: Colors.white.withValues(alpha: 0.035)),
      ),
    );
  }
}
