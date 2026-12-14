import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

/// Cold-start non-blocking Flutter intro overlay (<= 1.2s).
/// Runs concurrently with app initialization (DB, Keystore, notifications),
/// exits immediately once `appReady` is true if initialization took longer,
/// allows tap-to-skip, and skips motion when system animations are disabled.
class IkyIntroOverlay extends StatefulWidget {
  final bool appReady;
  final VoidCallback onFinished;
  final Duration duration;

  const IkyIntroOverlay({
    super.key,
    required this.appReady,
    required this.onFinished,
    this.duration = const Duration(milliseconds: 1050),
  });

  @override
  State<IkyIntroOverlay> createState() => _IkyIntroOverlayState();
}

class _IkyIntroOverlayState extends State<IkyIntroOverlay>
    with SingleTickerProviderStateMixin {
  static const double _holdTarget = 0.80;
  late final AnimationController _ctrl;
  bool _minPhaseDone = false;
  bool _exited = false;
  bool _started = false;
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration);
    _ctrl.addListener(_handleProgress);
    _ctrl.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        _finish();
      }
    });
  }

  void _handleProgress() {
    if (_exited) return;
    if (!_minPhaseDone && _ctrl.value >= _holdTarget) {
      _minPhaseDone = true;
      // Hold visibly at the branded mark if initialization isn't ready yet so we
      // NEVER fade to a blank screen while waiting for startup.
      if (!widget.appReady && _ctrl.isAnimating) {
        _ctrl.stop();
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_reduceMotion) {
      _minPhaseDone = true;
      _ctrl.value = 0.78;
      if (widget.appReady) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _finish());
      }
    } else {
      if (widget.appReady) {
        _ctrl.forward();
      } else {
        _ctrl.animateTo(_holdTarget);
      }
    }
  }

  @override
  void didUpdateWidget(covariant IkyIntroOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.appReady && widget.appReady) {
      if (_reduceMotion) {
        _finish();
      } else if (_minPhaseDone && !_ctrl.isAnimating) {
        _ctrl.forward();
      } else if (!_ctrl.isAnimating) {
        _ctrl.forward();
      }
    }
  }

  void _skipOnTap() {
    _minPhaseDone = true;
    if (widget.appReady) {
      _finish();
    } else {
      setState(() {
        _ctrl.value = 0.78;
      });
    }
  }

  void _finish() {
    if (_exited || !widget.appReady) return;
    _exited = true;
    if (mounted) widget.onFinished();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _skipOnTap,
      child: Scaffold(
        backgroundColor: pal.bg,
        body: RepaintBoundary(
          child: Center(
            child: AnimatedBuilder(
              animation: _ctrl,
              builder: (_, __) {
                final v = _ctrl.value;
                // 0.0 -> 0.45: mark draws & scales in (stem up + dot drop)
                final markT = Curves.easeOutBack.transform((v / 0.45).clamp(0.0, 1.0));
                final stemT = Curves.easeOutCubic.transform((v / 0.38).clamp(0.0, 1.0));
                final dotT = Curves.bounceOut.transform(((v - 0.14) / 0.38).clamp(0.0, 1.0));
                // 0.38 -> 0.78: soft glow pulse + wordmark fade-up
                final glowT = math.sin(((v - 0.36) / 0.42).clamp(0.0, 1.0) * math.pi);
                final textT = Curves.easeOutCubic.transform(((v - 0.35) / 0.35).clamp(0.0, 1.0));
                // 0.80 -> 1.0: smooth fade/scale out into Home
                final exitT = ((v - 0.82) / 0.18).clamp(0.0, 1.0);
                final opacity = (1.0 - exitT).clamp(0.0, 1.0);
                final exitScale = 1.0 + 0.06 * exitT;

                return Opacity(
                  opacity: opacity,
                  child: Transform.scale(
                    scale: exitScale,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Stack(
                          alignment: Alignment.center,
                          children: [
                            if (glowT > 0.01)
                              Transform.scale(
                                scale: 1.0 + 0.35 * glowT,
                                child: Container(
                                  width: 108,
                                  height: 108,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(32),
                                    border: Border.all(
                                      color: AppColors.pastelYellow
                                          .withValues(alpha: 0.48 * glowT),
                                      width: 2.5,
                                    ),
                                  ),
                                ),
                              ),
                            Transform.scale(
                              scale: 0.72 + 0.28 * markT,
                              child: SizedBox(
                                width: 92,
                                height: 92,
                                child: CustomPaint(
                                  painter: _IkyIntroMarkPainter(
                                    stemProgress: stemT,
                                    dotProgress: dotT,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        Opacity(
                          opacity: textT,
                          child: Transform.translate(
                            offset: Offset(0, (1 - textT) * 14),
                            child: Text(
                              'Iky',
                              style: TextStyle(
                                fontSize: 32,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.6,
                                color: pal.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _IkyIntroMarkPainter extends CustomPainter {
  final double stemProgress;
  final double dotProgress;

  _IkyIntroMarkPainter({
    required this.stemProgress,
    required this.dotProgress,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final bgRect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.width * 0.26),
    );
    canvas.drawRRect(bgRect, Paint()..color = const Color(0xFF141414));

    final cx = size.width * 0.5;
    if (stemProgress > 0.01) {
      final bottomY = size.height * 0.73;
      final topTargetY = size.height * 0.46;
      final curTopY = bottomY - (bottomY - topTargetY) * stemProgress;
      final stemPaint = Paint()
        ..color = const Color(0xFFF9F7F1)
        ..strokeWidth = size.width * 0.145
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(cx, bottomY), Offset(cx, curTopY), stemPaint);
    }

    if (dotProgress > 0.01) {
      final dotTargetY = size.height * 0.28;
      final dotStartY = size.height * 0.10;
      final curDotY = dotStartY + (dotTargetY - dotStartY) * dotProgress;
      final dotR = size.width * 0.088 * (0.4 + 0.6 * dotProgress);
      canvas.drawCircle(
        Offset(cx, curDotY),
        dotR,
        Paint()..color = AppColors.pastelYellow,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _IkyIntroMarkPainter old) =>
      old.stemProgress != stemProgress || old.dotProgress != dotProgress;
}
