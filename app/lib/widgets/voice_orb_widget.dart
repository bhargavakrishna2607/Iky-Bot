import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/app_colors.dart';
import 'pressable.dart';

typedef IkyOrb = VoiceOrbWidget;

class VoiceOrbWidget extends StatefulWidget {
  final bool isListening;
  final bool isSpeaking;
  final double size;
  final bool showLabel;
  final bool showIdleOrb;
  final double soundLevel;
  final String? heroTag;
  final VoidCallback? onTap;
  final VoidCallback? onStop;

  const VoiceOrbWidget({
    super.key,
    required this.isListening,
    required this.isSpeaking,
    this.size = 44,
    this.showLabel = true,
    this.showIdleOrb = false,
    this.soundLevel = 0.0,
    this.heroTag,
    this.onTap,
    this.onStop,
  });

  @override
  State<VoiceOrbWidget> createState() => _VoiceOrbWidgetState();
}

class _VoiceOrbWidgetState extends State<VoiceOrbWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTickerState();
  }

  @override
  void didUpdateWidget(covariant VoiceOrbWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTickerState();
  }

  void _syncTickerState() {
    final disableAnims =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final active = widget.isListening || widget.isSpeaking;
    final shouldTick = !disableAnims && (active || widget.showIdleOrb);
    if (shouldTick && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!shouldTick && _controller.isAnimating) {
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
    final active = widget.isListening || widget.isSpeaking;
    if (!active && widget.showLabel && !widget.showIdleOrb) {
      return const SizedBox.shrink();
    }

    final pal = IkyPalette.of(context);
    final Color primary = widget.isListening
        ? AppColors.danger
        : AppColors.pastelTeal;
    final Color accent = widget.isListening
        ? AppColors.pastelCoral
        : AppColors.pastelPurple;

    final String label = widget.isListening
        ? 'Listening...'
        : widget.isSpeaking
            ? 'Iky is speaking...'
            : 'Tap to talk';

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          final breath = 0.96 + 0.04 * math.sin(t * 2 * math.pi);
          final pulse = 0.92 + 0.14 * math.sin(t * 2 * math.pi);
          final ripple1 = 1.0 + 0.40 * t;
          final ripple2 = 1.0 + 0.40 * ((t + 0.5) % 1.0);

          final orbVisual = SizedBox(
            width: widget.size * 1.48,
            height: widget.size * 1.48,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (active) ...[
                  Transform.scale(
                    scale: ripple1,
                    child: Container(
                      width: widget.size,
                      height: widget.size,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: primary.withValues(alpha: (1 - t) * 0.24),
                      ),
                    ),
                  ),
                  Transform.scale(
                    scale: ripple2,
                    child: Container(
                      width: widget.size,
                      height: widget.size,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: accent.withValues(
                          alpha: (1 - ((t + 0.5) % 1.0)) * 0.22,
                        ),
                      ),
                    ),
                  ),
                ] else
                  Transform.scale(
                    scale: breath + 0.08,
                    child: Container(
                      width: widget.size * 1.16,
                      height: widget.size * 1.16,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: [
                            AppColors.pastelTeal.withValues(alpha: 0.24),
                            AppColors.pastelPurple.withValues(alpha: 0.14),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                Transform.scale(
                  scale: active ? pulse : breath,
                  child: Container(
                    width: widget.size * 0.94,
                    height: widget.size * 0.94,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [primary, accent],
                      ),
                      border: Border.all(
                        color: primary.withValues(alpha: 0.45),
                        width: 1.5,
                      ),
                    ),
                    child: Center(
                      child: widget.isSpeaking
                          ? _buildWaveform(t, widget.size * 0.42)
                          : Icon(
                              widget.isListening
                                  ? Icons.mic_rounded
                                  : Icons.graphic_eq_rounded,
                              color: AppColors.blackPill,
                              size: widget.size * 0.46,
                            ),
                    ),
                  ),
                ),
              ],
            ),
          );

          final orbWidget = widget.heroTag != null
              ? Hero(
                  tag: widget.heroTag!,
                  child: Material(
                    type: MaterialType.transparency,
                    child: orbVisual,
                  ),
                )
              : orbVisual;
          final interactiveOrb = widget.onTap != null
              ? Pressable(
                  onTap: widget.onTap,
                  borderRadius: BorderRadius.circular(widget.size),
                  child: orbWidget,
                )
              : orbVisual;

          if (!widget.showLabel) return interactiveOrb;

          return AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: pal.card,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: (active ? primary : AppColors.pastelTeal)
                    .withValues(alpha: 0.55),
              ),
            ),
            child: Row(
              children: [
                interactiveOrb,
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: pal.textPrimary,
                    ),
                  ),
                ),
                if (active && widget.onStop != null)
                  Pressable(
                    onTap: widget.onStop,
                    borderRadius: BorderRadius.circular(20),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                        color: pal.pillBg,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        'Stop',
                        style: TextStyle(
                          color: pal.pillFg,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildWaveform(double t, double maxH) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: List.generate(4, (i) {
        final wave =
            0.35 + 0.65 * math.sin((t * 2 + i * 0.35) * math.pi).abs();
        return Container(
          width: 3,
          height: math.max(4, maxH * wave),
          margin: const EdgeInsets.symmetric(horizontal: 1.5),
          decoration: BoxDecoration(
            color: AppColors.blackPill,
            borderRadius: BorderRadius.circular(2),
          ),
        );
      }),
    );
  }
}
