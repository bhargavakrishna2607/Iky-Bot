import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../utils/startup_trace.dart';

/// Calm, crisp "Iky arrives and floats" cold-start opening choreography (2.0 s).
/// - Single [AnimationController] + single [CustomPainter] inside [RepaintBoundary]
/// - Runs concurrently with app initialization (never delays startup)
/// - Holds gracefully at the floating phase if `appReady` is still false
/// - Tap-to-skip when ready
/// - Honors "Remove animations" (`MediaQuery.disableAnimations`) -> 600 ms fade
class IkyIntroOverlay extends StatefulWidget {
  final bool appReady;
  final VoidCallback onFinished;
  final Duration duration;

  const IkyIntroOverlay({
    super.key,
    required this.appReady,
    required this.onFinished,
    this.duration = const Duration(milliseconds: 2000),
  });

  @override
  State<IkyIntroOverlay> createState() => _IkyIntroOverlayState();
}

class _IkyIntroOverlayState extends State<IkyIntroOverlay>
    with SingleTickerProviderStateMixin {
  static const double _holdTarget = 0.786; // 2.2 s / 2.8 s
  static const Duration _reducedDuration = Duration(milliseconds: 600);

  late final AnimationController _ctrl;
  final Stopwatch _sw = Stopwatch();
  final Set<String> _loggedMilestones = {};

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
        _logMilestone('done');
        _finish();
      }
    });
  }

  void _logMilestone(String name) {
    if (_loggedMilestones.add(name)) {
      StartupTrace.instance.mark(
        'intro_$name',
        detail: 't=${_sw.elapsedMilliseconds}ms v=${_ctrl.value.toStringAsFixed(2)}',
      );
    }
  }

  void _handleProgress() {
    if (_exited) return;
    final v = _ctrl.value;
    if (!_reduceMotion) {
      if (v >= 0.107) _logMilestone('orb_drop');
      if (v >= 0.393) _logMilestone('float_start');
      if (v >= 0.500) _logMilestone('wordmark_in');
      if (v >= _holdTarget) _logMilestone('exit_start');
    }
    if (!_minPhaseDone && v >= _holdTarget) {
      _minPhaseDone = true;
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
    _sw.start();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _logMilestone(_reduceMotion ? 'start_reduced_fade' : 'start');
    if (_reduceMotion) {
      _ctrl.duration = _reducedDuration;
      _minPhaseDone = true;
      _ctrl.forward();
    } else if (widget.appReady) {
      _ctrl.forward();
    } else {
      _ctrl.animateTo(_holdTarget);
    }
  }

  @override
  void didUpdateWidget(covariant IkyIntroOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.appReady && widget.appReady) {
      if (_ctrl.status == AnimationStatus.completed) {
        _finish();
      } else if (!_ctrl.isAnimating) {
        _ctrl.forward();
      }
    }
  }

  void _skipOnTap() {
    _minPhaseDone = true;
    if (widget.appReady) {
      _logMilestone('skipped');
      _finish();
    } else {
      _ctrl.value = _holdTarget;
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
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _skipOnTap,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (_, __) {
            final v = _ctrl.value;
            // Background fades out only during exit (2.2-2.8s), or over 600ms if reduced motion.
            final bgOpacity = _reduceMotion
                ? (1.0 - Curves.easeOut.transform(v)).clamp(0.0, 1.0)
                : (1.0 - Curves.easeInOutCubic.transform(((v - 0.786) / 0.214).clamp(0.0, 1.0)))
                    .clamp(0.0, 1.0);
            // Wordmark reveal: 1.4-2.0s (0.500 -> 0.714), fades out with exit.
            final wordIn = _reduceMotion
                ? 1.0
                : Curves.easeOutCubic.transform(((v - 0.500) / 0.214).clamp(0.0, 1.0));
            final wordAlpha = (wordIn * bgOpacity).clamp(0.0, 1.0);
            final letterSpacing = _reduceMotion ? 0.5 : (6.0 - 5.5 * wordIn);

            return Stack(
              fit: StackFit.expand,
              children: [
                CustomPaint(
                  painter: _IkyArrivesPainter(
                    progress: v,
                    reduceMotion: _reduceMotion,
                  ),
                ),
                Align(
                  alignment: const Alignment(0, 0.24),
                  child: Opacity(
                    opacity: wordAlpha,
                    child: Text(
                      'Iky',
                      style: TextStyle(
                        fontSize: 34,
                        fontWeight: FontWeight.w700,
                        letterSpacing: letterSpacing,
                        color: const Color(0xFFF4F6FA),
                        decoration: TextDecoration.none,
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _IkyArrivesPainter extends CustomPainter {
  final double progress;
  final bool reduceMotion;

  const _IkyArrivesPainter({
    required this.progress,
    required this.reduceMotion,
  });

  static const _particles = <Offset>[
    Offset(-78, -56),
    Offset(86, -42),
    Offset(-64, 18),
    Offset(74, 30),
    Offset(18, -96),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final v = progress.clamp(0.0, 1.0);
    final cx = size.width * 0.5;
    final cy = size.height * 0.45;

    final exitT = reduceMotion
        ? Curves.easeOut.transform(v)
        : Curves.easeInOutCubic.transform(((v - 0.786) / 0.214).clamp(0.0, 1.0));
    final masterAlpha = (1.0 - exitT).clamp(0.0, 1.0);

    // Background midnight fill (cross-fades cleanly to Home)
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF0E1014).withValues(alpha: masterAlpha),
    );

    if (reduceMotion) {
      // Static calm Orb-i mark fading out over 600ms
      _drawOrbAndStem(
        canvas,
        cx: cx,
        orbY: cy - 30,
        orbRx: 21,
        orbRy: 21,
        stemProgress: 1.0,
        alpha: masterAlpha,
        glowAlpha: 0.25 * masterAlpha,
        shadowScale: 1.0,
      );
      return;
    }

    // 0.0-0.5s (0.000-0.178): ambient midnight glow fades in
    final glowIn = Curves.easeOut.transform((v / 0.178).clamp(0.0, 1.0));
    final breath = math.sin((v * 2.0 / 2.2) * 2 * math.pi);
    final glowAlpha = (0.28 * glowIn * (0.88 + 0.12 * breath)) * masterAlpha;

    final ambientR = size.shortestSide * (0.42 + 0.04 * breath);
    canvas.drawCircle(
      Offset(cx, cy - 22),
      ambientR,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFF7ADBC9).withValues(alpha: glowAlpha),
            const Color(0xFFB49FF5).withValues(alpha: glowAlpha * 0.45),
            const Color(0x000E1014),
          ],
          stops: const [0.0, 0.42, 1.0],
        ).createShader(
          Rect.fromCircle(center: Offset(cx, cy - 22), radius: ambientR),
        ),
    );

    // 0.3-1.1s (0.107-0.393): orb descends from above with ease-out + tiny squash
    final dropT = Curves.easeOutCubic.transform(((v - 0.107) / 0.22).clamp(0.0, 1.0));
    final landT = ((v - 0.32) / 0.073).clamp(0.0, 1.0);
    final squash = math.sin(landT * math.pi) * 0.14;
    final stemT = Curves.easeOutCubic.transform(((v - 0.16) / 0.23).clamp(0.0, 1.0));

    // 1.1-2.2s (0.393-0.786): gentle +/-6dp float scaled to the 2.0s intro
    final floatBlend = Curves.easeInOut.transform(((v - 0.393) / 0.10).clamp(0.0, 1.0));
    final bobOffset = floatBlend * (6.0 * math.sin(((v - 0.393) * 2.0 / 2.2) * 2 * math.pi));
    final shadowScale = 1.0 - (bobOffset / 44.0);

    // 2.2-2.8s (0.786-1.000): orb glides upward toward Home orb position while fading
    final orbFlyY = exitT * -(size.height * 0.16);
    final orbY = (cy - 30) - (1.0 - dropT) * 140.0 + bobOffset + orbFlyY;

    // Ripple ring expanding on arrival (0.31-0.60)
    final rippleT = ((v - 0.31) / 0.29).clamp(0.0, 1.0);
    if (rippleT > 0.0 && rippleT < 1.0) {
      final rr = 22.0 + rippleT * 78.0;
      canvas.drawCircle(
        Offset(cx, cy - 30),
        rr,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2 * (1.0 - rippleT)
          ..color = const Color(0xFF6FE3C8).withValues(alpha: 0.55 * (1.0 - rippleT) * masterAlpha),
      );
    }

    // Drifting light particles during float (1.1-2.2s)
    if (floatBlend > 0.01) {
      for (int i = 0; i < _particles.length; i++) {
        final p = _particles[i];
        final driftY = math.sin((v * 5.0) + i * 1.4) * 8.0;
        final driftX = math.cos((v * 3.8) + i * 1.1) * 5.0;
        final pAlpha = (0.35 + 0.25 * math.sin(v * 8.0 + i)) * floatBlend * masterAlpha;
        canvas.drawCircle(
          Offset(cx + p.dx + driftX, cy + p.dy + driftY),
          2.2 + (i % 2) * 0.8,
          Paint()..color = (i.isEven ? const Color(0xFF6FE3C8) : const Color(0xFFB49FF5)).withValues(alpha: pAlpha),
        );
      }
    }

    final orbAlpha = v < 0.107 ? 0.0 : (dropT.clamp(0.0, 1.0) * (1.0 - exitT * 0.85));
    _drawOrbAndStem(
      canvas,
      cx: cx,
      orbY: orbY,
      orbRx: 21.5 * (1.0 + squash),
      orbRy: 21.5 * (1.0 - squash * 0.85),
      stemProgress: stemT,
      alpha: orbAlpha.clamp(0.0, 1.0),
      stemAlpha: (stemT * masterAlpha).clamp(0.0, 1.0),
      glowAlpha: glowAlpha,
      shadowScale: shadowScale.clamp(0.75, 1.25),
      baseCy: cy,
    );
  }

  void _drawOrbAndStem(
    Canvas canvas, {
    required double cx,
    required double orbY,
    required double orbRx,
    required double orbRy,
    required double stemProgress,
    required double alpha,
    double? stemAlpha,
    required double glowAlpha,
    required double shadowScale,
    double? baseCy,
  }) {
    final cy = baseCy ?? (orbY + 30);
    final sAlpha = stemAlpha ?? alpha;

    // Soft ground shadow beneath stem scaling with bob height
    if (sAlpha > 0.02) {
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(cx, cy + 59),
          width: 46 * shadowScale,
          height: 10 * shadowScale,
        ),
        Paint()..color = const Color(0xFF6FE3C8).withValues(alpha: 0.18 * sAlpha),
      );
    }

    // Rising frosted capsule stem
    if (stemProgress > 0.01 && sAlpha > 0.01) {
      final h = 54.0 * stemProgress;
      final stemRect = Rect.fromLTWH(cx - 14.5, cy + 52 - h, 29, h);
      final stemPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0xFFF4F6FA).withValues(alpha: sAlpha),
            const Color(0xFFCED7E8).withValues(alpha: sAlpha),
          ],
        ).createShader(stemRect);
      canvas.drawRRect(
        RRect.fromRectAndRadius(stemRect, const Radius.circular(14.5)),
        stemPaint,
      );
    }

    // Floating gradient orb (lavender -> mint)
    if (alpha > 0.01) {
      final orbRect = Rect.fromCenter(
        center: Offset(cx, orbY),
        width: orbRx * 2,
        height: orbRy * 2,
      );
      // Soft halo around orb
      canvas.drawCircle(
        Offset(cx, orbY),
        orbRx * 1.9,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFF6FE3C8).withValues(alpha: glowAlpha * 0.9),
              const Color(0x006FE3C8),
            ],
          ).createShader(
            Rect.fromCircle(center: Offset(cx, orbY), radius: orbRx * 1.9),
          ),
      );
      canvas.drawOval(
        orbRect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              const Color(0xFFB49FF5).withValues(alpha: alpha),
              const Color(0xFF6FE3C8).withValues(alpha: alpha),
            ],
          ).createShader(orbRect),
      );
      // Specular highlight
      canvas.drawCircle(
        Offset(cx - orbRx * 0.30, orbY - orbRy * 0.32),
        orbRx * 0.28,
        Paint()..color = Colors.white.withValues(alpha: 0.45 * alpha),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _IkyArrivesPainter old) =>
      old.progress != progress || old.reduceMotion != reduceMotion;
}
