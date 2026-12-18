import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/settings_provider.dart';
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
    final smoothActive =
        context.read<SettingsProvider?>()?.isSmoothModeActive ?? false;
    final active = widget.isListening || widget.isSpeaking;
    final shouldTick = !disableAnims && (active || (widget.showIdleOrb && !smoothActive));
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
    final smoothActive = context.select<SettingsProvider?, bool>(
      (s) => s?.isSmoothModeActive ?? false,
    );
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

    final canvasDim = widget.size * 1.48;
    final orbVisual = RepaintBoundary(
      child: SizedBox(
        width: canvasDim,
        height: canvasDim,
        child: CustomPaint(
          painter: _VoiceOrbPainter(
            animation: _controller,
            active: active,
            isListening: widget.isListening,
            isSpeaking: widget.isSpeaking,
            simplified: smoothActive,
            soundLevel: widget.soundLevel,
            orbSize: widget.size,
            primary: primary,
            accent: accent,
          ),
          child: Center(
            child: widget.isSpeaking
                ? AnimatedBuilder(
                    animation: _controller,
                    builder: (_, __) =>
                        _buildWaveform(_controller.value, widget.size * 0.42),
                  )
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
        : orbWidget;

    if (!widget.showLabel) return interactiveOrb;

    return Container(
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

class _VoiceOrbPainter extends CustomPainter {
  final Animation<double> animation;
  final bool active;
  final bool isListening;
  final bool isSpeaking;
  final bool simplified;
  final double soundLevel;
  final double orbSize;
  final Color primary;
  final Color accent;

  _VoiceOrbPainter({
    required this.animation,
    required this.active,
    required this.isListening,
    required this.isSpeaking,
    required this.simplified,
    required this.soundLevel,
    required this.orbSize,
    required this.primary,
    required this.accent,
  }) : super(repaint: animation);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final t = animation.value;
    final breath = simplified ? 1.0 : 0.96 + 0.04 * math.sin(t * 2 * math.pi);
    final levelBoost = (soundLevel.clamp(0.0, 1.0) * 0.14);
    final pulse = simplified
        ? 1.0
        : (0.92 + 0.14 * math.sin(t * 2 * math.pi) + levelBoost);

    if (active && !simplified) {
      final r1 = (orbSize * 0.5) * (1.0 + 0.40 * t + levelBoost);
      final r2 = (orbSize * 0.5) * (1.0 + 0.40 * ((t + 0.5) % 1.0));
      canvas.drawCircle(
        center,
        r1,
        Paint()..color = primary.withValues(alpha: (1 - t) * 0.24),
      );
      canvas.drawCircle(
        center,
        r2,
        Paint()
          ..color = accent.withValues(alpha: (1 - ((t + 0.5) % 1.0)) * 0.22),
      );
    } else if (!simplified) {
      final haloRadius = (orbSize * 0.58) * (breath + 0.04);
      final rect = Rect.fromCircle(center: center, radius: haloRadius);
      canvas.drawCircle(
        center,
        haloRadius,
        Paint()
          ..shader = RadialGradient(
            colors: [
              AppColors.pastelTeal.withValues(alpha: 0.24),
              AppColors.pastelPurple.withValues(alpha: 0.12),
              Colors.transparent,
            ],
          ).createShader(rect),
      );
    }

    final coreRadius = (orbSize * 0.47) * (active ? pulse : breath);
    final coreRect = Rect.fromCircle(center: center, radius: coreRadius);
    canvas.drawCircle(
      center,
      coreRadius,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [primary, accent],
        ).createShader(coreRect),
    );
    canvas.drawCircle(
      center,
      coreRadius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = primary.withValues(alpha: 0.45),
    );
  }

  @override
  bool shouldRepaint(covariant _VoiceOrbPainter old) {
    return old.active != active ||
        old.simplified != simplified ||
        old.soundLevel != soundLevel ||
        old.orbSize != orbSize ||
        old.primary != primary ||
        old.accent != accent;
  }
}
