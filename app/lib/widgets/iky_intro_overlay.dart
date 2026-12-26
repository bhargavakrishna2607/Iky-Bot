import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../utils/startup_trace.dart';

/// Refined cold-start opening choreography (~1.75 s).
/// Calm, crisp, and fast: ambient midnight halo -> Orb-i settle & stem rise
/// -> tight wordmark reveal -> gentle dissolve into the app.
///
/// - Single [AnimationController] + single [CustomPainter] inside [RepaintBoundary]
/// - Runs concurrently with app initialization (never delays startup)
/// - Holds gracefully if `appReady` is still false
/// - Tap-to-skip once ready
/// - Honors reduced motion (`MediaQuery.disableAnimations`) -> 600 ms fade
class IkyIntroOverlay extends StatefulWidget {
  final bool appReady;
  final VoidCallback onFinished;
  final Duration duration;

  const IkyIntroOverlay({
    super.key,
    required this.appReady,
    required this.onFinished,
    this.duration = const Duration(milliseconds: 1750),
  });

  @override
  State<IkyIntroOverlay> createState() => _IkyIntroOverlayState();
}

class _IkyIntroOverlayState extends State<IkyIntroOverlay>
    with SingleTickerProviderStateMixin {
  static const double _holdTarget = 0.74; // ~1.30 s / 1.75 s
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
      if (v >= 0.10) _logMilestone('orb_drop');
      if (v >= 0.42) _logMilestone('wordmark_in');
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
            final exitT = _reduceMotion
                ? Curves.easeOut.transform(v)
                : Curves.easeInOutCubic.transform(
                    ((v - _holdTarget) / (1.0 - _holdTarget)).clamp(0.0, 1.0),
                  );
            final bgOpacity = (1.0 - exitT).clamp(0.0, 1.0);
            final wordIn = _reduceMotion
                ? 1.0
                : Curves.easeOutCubic
                    .transform(((v - 0.36) / 0.30).clamp(0.0, 1.0));
            final wordAlpha = (wordIn * bgOpacity).clamp(0.0, 1.0);
            final letterSpacing = _reduceMotion ? 0.3 : (3.4 - 3.1 * wordIn);
            final wordOffsetY = _reduceMotion ? 0.0 : (8.0 * (1.0 - wordIn));

            return Stack(
              fit: StackFit.expand,
              children: [
                CustomPaint(
                  painter: _IkyArrivesPainter(
                    progress: v,
                    exitT: exitT,
                    reduceMotion: _reduceMotion,
                  ),
                ),
                Align(
                  alignment: const Alignment(0, 0.22),
                  child: Transform.translate(
                    offset: Offset(0, wordOffsetY),
                    child: Opacity(
                      opacity: wordAlpha,
                      child: Text(
                        'Iky',
                        style: TextStyle(
                          fontSize: 32,
                          fontWeight: FontWeight.w600,
                          letterSpacing: letterSpacing,
                          color: const Color(0xFFF3F5F9),
                          decoration: TextDecoration.none,
                        ),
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
  final double exitT;
  final bool reduceMotion;

  const _IkyArrivesPainter({
    required this.progress,
    required this.exitT,
    required this.reduceMotion,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final v = progress.clamp(0.0, 1.0);
    final cx = size.width * 0.5;
    final cy = size.height * 0.44;
    final masterAlpha = (1.0 - exitT).clamp(0.0, 1.0);

    // Midnight background fading seamlessly into the app.
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF0E1014).withValues(alpha: masterAlpha),
    );

    if (reduceMotion) {
      _drawMark(
        canvas,
        cx: cx,
        baseCy: cy,
        orbY: cy - 28,
        orbR: 20,
        stemProgress: 1.0,
        orbAlpha: masterAlpha,
        stemAlpha: masterAlpha,
        glowAlpha: 0.20 * masterAlpha,
        shadowScale: 1.0,
      );
      return;
    }

    // Subtle ambient halo breathing once (no loud rings or drifting dots).
    final haloIn = Curves.easeOut.transform((v / 0.28).clamp(0.0, 1.0));
    final breath = math.sin(v * math.pi);
    final glowAlpha = (0.22 * haloIn * (0.85 + 0.15 * breath)) * masterAlpha;
    final ambientR = size.shortestSide * (0.36 + 0.03 * breath);
    canvas.drawCircle(
      Offset(cx, cy - 18),
      ambientR,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFF6FE3C8).withValues(alpha: glowAlpha),
            const Color(0xFFB49FF5).withValues(alpha: glowAlpha * 0.42),
            const Color(0x000E1014),
          ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(
          Rect.fromCircle(center: Offset(cx, cy - 18), radius: ambientR),
        ),
    );

    // Smooth, confident orb settle (0.06 -> 0.44) + subtle stem glide (0.14 -> 0.48).
    final settleT =
        Curves.easeOutCubic.transform(((v - 0.06) / 0.36).clamp(0.0, 1.0));
    final stemT =
        Curves.easeOutCubic.transform(((v - 0.14) / 0.34).clamp(0.0, 1.0));
    // Gentle resting breath while held (~0.42 -> 0.74).
    final restFloat = v > 0.42
        ? math.sin(((v - 0.42) / 0.32) * math.pi) * -3.5 * (1.0 - exitT)
        : 0.0;

    final glideY = exitT * -(size.height * 0.08);
    final orbY = (cy - 28) - (1.0 - settleT) * 56.0 + restFloat + glideY;
    final orbR = 20.0 * (0.86 + 0.14 * settleT);
    final shadowScale = (0.75 + 0.25 * stemT) * (1.0 + restFloat / 50.0);

    // Single delicate expanding hairline ring on settle.
    final ringT = ((v - 0.32) / 0.38).clamp(0.0, 1.0);
    if (ringT > 0.0 && ringT < 1.0) {
      canvas.drawCircle(
        Offset(cx, cy - 28),
        22.0 + ringT * 52.0,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4 * (1.0 - ringT)
          ..color = const Color(0xFF6FE3C8)
              .withValues(alpha: 0.34 * (1.0 - ringT) * masterAlpha),
      );
    }

    final orbAlpha =
        (Curves.easeOut.transform(((v - 0.04) / 0.20).clamp(0.0, 1.0)) *
                masterAlpha)
            .clamp(0.0, 1.0);
    final stemAlpha = (stemT * masterAlpha).clamp(0.0, 1.0);

    _drawMark(
      canvas,
      cx: cx,
      baseCy: cy,
      orbY: orbY,
      orbR: orbR,
      stemProgress: stemT,
      orbAlpha: orbAlpha,
      stemAlpha: stemAlpha,
      glowAlpha: glowAlpha,
      shadowScale: shadowScale.clamp(0.7, 1.15),
    );
  }

  void _drawMark(
    Canvas canvas, {
    required double cx,
    required double baseCy,
    required double orbY,
    required double orbR,
    required double stemProgress,
    required double orbAlpha,
    required double stemAlpha,
    required double glowAlpha,
    required double shadowScale,
  }) {
    // Soft ground glow under capsule stem.
    if (stemAlpha > 0.02) {
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(cx, baseCy + 56),
          width: 44 * shadowScale,
          height: 8 * shadowScale,
        ),
        Paint()..color = const Color(0xFF6FE3C8).withValues(alpha: 0.14 * stemAlpha),
      );
    }

    // Rising frosted capsule stem.
    if (stemProgress > 0.01 && stemAlpha > 0.01) {
      final h = 50.0 * stemProgress;
      final stemRect = Rect.fromLTWH(cx - 13.5, baseCy + 49 - h, 27, h);
      canvas.drawRRect(
        RRect.fromRectAndRadius(stemRect, const Radius.circular(13.5)),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              const Color(0xFFF4F6FA).withValues(alpha: stemAlpha),
              const Color(0xFFCED7E8).withValues(alpha: stemAlpha),
            ],
          ).createShader(stemRect),
      );
    }

    // Floating Orb-i sphere (lavender -> mint with restrained highlight).
    if (orbAlpha > 0.01) {
      canvas.drawCircle(
        Offset(cx, orbY),
        orbR * 1.85,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFF6FE3C8).withValues(alpha: glowAlpha * 0.85),
              const Color(0x006FE3C8),
            ],
          ).createShader(
            Rect.fromCircle(center: Offset(cx, orbY), radius: orbR * 1.85),
          ),
      );
      final orbRect = Rect.fromCircle(center: Offset(cx, orbY), radius: orbR);
      canvas.drawCircle(
        Offset(cx, orbY),
        orbR,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              const Color(0xFFB49FF5).withValues(alpha: orbAlpha),
              const Color(0xFF6FE3C8).withValues(alpha: orbAlpha),
            ],
          ).createShader(orbRect),
      );
      canvas.drawCircle(
        Offset(cx - orbR * 0.28, orbY - orbR * 0.30),
        orbR * 0.26,
        Paint()..color = Colors.white.withValues(alpha: 0.42 * orbAlpha),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _IkyArrivesPainter old) =>
      old.progress != progress ||
      old.exitT != exitT ||
      old.reduceMotion != reduceMotion;
}
