import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app/constants.dart';
import '../../core/utils/performance_mode_service.dart';

/// Shared modal surface for short confirmations and informational dialogs.
/// The opaque inner layer keeps navigation chrome from bleeding through while
/// the backdrop blur preserves the app's glass language.
class GlassDialog extends StatelessWidget {
  const GlassDialog({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bool blurAllowed = !performanceEffectsDisabled(context);
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(UIConstants.borderRadiusLarge),
        child: blurAllowed
            ? BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 9, sigmaY: 9),
                child: _panel(context),
              )
            : _panel(context),
      ),
    );
  }

  Widget _panel(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 430),
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(UIConstants.borderRadiusLarge),
        border: Border.all(
          color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
          width: UIConstants.borderWidth,
        ),
      ),
      child: child,
    );
  }
}
