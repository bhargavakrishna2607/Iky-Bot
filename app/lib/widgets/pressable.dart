import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Tactile pressable wrapper that scales down subtly on press, triggers a light
/// haptic tap, and renders a rounded InkWell ripple.
class Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final BorderRadius borderRadius;
  final double pressedScale;
  final bool enableHaptic;

  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
    this.pressedScale = 0.96,
    this.enableHaptic = true,
  });

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final disableAnims =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return AnimatedScale(
      scale: (!disableAnims && _pressed) ? widget.pressedScale : 1.0,
      duration: disableAnims
          ? Duration.zero
          : Duration(milliseconds: _pressed ? 85 : 210),
      curve: _pressed ? Curves.easeOutCubic : Curves.easeOutBack,
      child: Material(
        color: Colors.transparent,
        borderRadius: widget.borderRadius,
        child: InkWell(
          borderRadius: widget.borderRadius,
          splashColor: Colors.black.withValues(alpha: 0.06),
          highlightColor: Colors.black.withValues(alpha: 0.03),
          onTapDown: widget.onTap == null && widget.onLongPress == null
              ? null
              : (_) => _setPressed(true),
          onTapUp: (_) => _setPressed(false),
          onTapCancel: () => _setPressed(false),
          onTap: widget.onTap == null
              ? null
              : () {
                  if (widget.enableHaptic) {
                    HapticFeedback.lightImpact();
                  }
                  widget.onTap!();
                },
          onLongPress: widget.onLongPress,
          child: widget.child,
        ),
      ),
    );
  }
}
