import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app/constants.dart';
import '../../core/utils/device_performance_service.dart';

/// Shared modal surface for short confirmations and informational dialogs.
/// The opaque inner layer keeps navigation chrome from bleeding through while
/// the backdrop blur preserves the app's glass language.
class GlassDialog extends StatelessWidget {
  const GlassDialog({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final double sigma = DevicePerformanceService.isLowEndDevice ? 3 : 9;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(UIConstants.borderRadiusLarge),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 430),
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(
                UIConstants.borderRadiusLarge,
              ),
              border: Border.all(
                color: Colors.white.withValues(
                  alpha: UIConstants.borderOpacity,
                ),
                width: UIConstants.borderWidth,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}
