import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app/constants.dart';
import '../../core/utils/performance_mode_service.dart';

/// How the toast is presented.
enum ResonanseToastType { info, error }

/// Shows a brief glass-styled notification above every layer of the app.
///
/// The old `ScaffoldMessenger` snackbars rendered inside the home `Scaffold`,
/// which sits *under* the positioned mini-player and the full-screen player
/// route — notifications appeared trapped below them. This toast lives in the
/// root [Overlay]: above every route (including the full player), every
/// positioned layer and every dialog, sliding in from the top with the app's
/// glass language (backdrop blur, hairline border, large radius).
///
/// Falls back to a classic snackbar when no overlay exists (pure unit tests).
void showResonanseToast(
  BuildContext context,
  String message, {
  ResonanseToastType type = ResonanseToastType.info,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        action: actionLabel == null
            ? null
            : SnackBarAction(label: actionLabel, onPressed: onAction ?? () {}),
      ),
    );
    return;
  }
  _ToastPresenter.show(
    overlay,
    message,
    type,
    actionLabel: actionLabel,
    onAction: onAction,
  );
}

/// Serializes toast presentation so overlapping calls stack instead of
/// painting on top of each other.
class _ToastPresenter {
  static final List<_ToastHandle> _active = <_ToastHandle>[];

  static void show(
    OverlayState overlay,
    String message,
    ResonanseToastType type, {
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final int slot = _active.length;
    final _ToastHandle handle = _ToastHandle(
      overlay,
      message,
      type,
      slot,
      actionLabel: actionLabel,
      onAction: onAction,
      onDismissed: () =>
          _active.removeWhere((_ToastHandle h) => h.slot == slot),
    );
    _active.add(handle);
    handle.show();
  }
}

class _ToastHandle {
  _ToastHandle(
    this._overlay,
    this.message,
    this.type,
    this.slot, {
    this.actionLabel,
    this.onAction,
    this.onDismissed,
  });

  final OverlayState _overlay;
  final String message;
  final ResonanseToastType type;
  final int slot;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback? onDismissed;

  late final OverlayEntry _entry = OverlayEntry(
    builder: (BuildContext context) => _ToastCard(handle: this),
  );
  bool _removed = false;
  Timer? _safetyTimer;

  void show() {
    _overlay.insert(_entry);
    // A toast that somehow never finishes its exit animation must not hold a
    // slot forever.
    _safetyTimer = Timer(const Duration(seconds: 8), remove);
  }

  void remove() {
    if (_removed) return;
    _removed = true;
    _safetyTimer?.cancel();
    _safetyTimer = null;
    onDismissed?.call();
    _entry.remove();
  }
}

class _ToastCard extends StatefulWidget {
  const _ToastCard({required this.handle});

  final _ToastHandle handle;

  @override
  State<_ToastCard> createState() => _ToastCardState();
}

class _ToastCardState extends State<_ToastCard>
    with SingleTickerProviderStateMixin {
  static const Duration _enterDuration = Duration(milliseconds: 340);
  static const Duration _exitDuration = Duration(milliseconds: 260);
  static const Duration _holdDuration = Duration(milliseconds: 3200);

  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: 0,
  );
  Timer? _holdTimer;

  @override
  void initState() {
    super.initState();
    _controller.duration = _enterDuration;
    _controller.forward();
    _holdTimer = Timer(_holdDuration, () async {
      if (!mounted) return;
      _controller.duration = _exitDuration;
      await _controller.reverse();
      widget.handle.remove();
    });
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    widget.handle.remove();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final MediaQueryData media = MediaQuery.of(context);
    final double topInset = media.padding.top + 14 + widget.handle.slot * 78.0;

    final Animatable<Offset> slide = Tween<Offset>(
      begin: const Offset(0, -1.35),
      end: Offset.zero,
    ).chain(CurveTween(curve: Curves.easeOutCubic));

    final Animatable<double> fade = Tween<double>(
      begin: 0,
      end: 1,
    ).chain(CurveTween(curve: Curves.easeOut));

    final Animatable<double> scale = Tween<double>(
      begin: 0.96,
      end: 1,
    ).chain(CurveTween(curve: Curves.easeOutBack));

    return Positioned(
      left: 0,
      right: 0,
      top: topInset,
      child: SlideTransition(
        // Transition widgets keep the animation in the paint phase: the previous
        // AnimatedBuilder rebuilt the subtree every frame, and the explicit
        // Opacity added a composited layer for the whole toast on top of that.
        // SlideTransition is FractionalTranslation driven by the animation, so
        // the movement is identical.
        position: slide.animate(_controller),
        child: FadeTransition(
          opacity: fade.animate(_controller),
          child: ScaleTransition(
            scale: scale.animate(_controller),
            child: _buildPanel(context),
          ),
        ),
      ),
    );
  }

  Widget _buildPanel(BuildContext context) {
    final bool blurAllowed = !performanceEffectsDisabled(context);
    final bool hasAction = widget.handle.actionLabel != null;
    final IconData icon = widget.handle.type == ResonanseToastType.error
        ? Icons.error_outline_rounded
        : Icons.info_outline_rounded;

    final Widget panel = Container(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      constraints: const BoxConstraints(maxWidth: 440),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
          width: UIConstants.borderWidth,
        ),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 24,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 19, color: Colors.white.withValues(alpha: 0.85)),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              widget.handle.message,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.94),
                fontSize: 13.5,
                height: 1.35,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (hasAction) ...<Widget>[
            const SizedBox(width: 12),
            TextButton(
              // Tapping the action performs it and dismisses the toast.
              onPressed: () {
                widget.handle.onAction?.call();
                widget.handle.remove();
              },
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: Colors.white,
                textStyle: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              child: Text(widget.handle.actionLabel!),
            ),
          ],
        ],
      ),
    );

    return Center(
      child: blurAllowed
          ? ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 9, sigmaY: 9),
                child: panel,
              ),
            )
          : panel,
    );
  }
}
