import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../utils/startup_trace.dart';

/// Seamless, pixel-matched cold-start opening animation (~1.80 s at 1x speed).
///
/// Matches the native splash icon's exact initial size (72 dp tall, 0 px
/// transparent margin) and centered position so there is zero jump or flicker
/// at launch handoff.
///
/// Timeline (1800 ms):
/// - 0–300 ms   (0.000–0.167): icon stays centered at 72 dp; gradient dot does a soft bounce.
/// - 300–900 ms (0.167–0.500): icon scales smoothly to 58 dp and slides left while
///                             "Iky" (56 sp, Poppins SemiBold) reveals from behind it
///                             (fade + slide, easeOutCubic), locking at a crisp 10 dp gap.
/// - 900–1400 ms (0.500–0.778): calm hold centered as one balanced group.
/// - 1400–1800 ms (0.778–1.000): smooth crossfade directly into the Home screen underneath.
class IkyIntroOverlay extends StatefulWidget {
  final bool appReady;
  final VoidCallback onFinished;
  final Duration duration;

  const IkyIntroOverlay({
    super.key,
    required this.appReady,
    required this.onFinished,
    this.duration = const Duration(milliseconds: 1800),
  });

  // Shared optical constants matching native splash (zero transparent padding).
  static const double startIconHeight = 72.0;
  static const double finalIconHeight = 58.0;
  static const double iconAspectWidth = 0.34; // width = height * 0.34 (24.5dp -> 19.7dp)
  static const double wordmarkFontSize = 56.0;
  static const double iconToTextGap = 10.0;

  @override
  State<IkyIntroOverlay> createState() => _IkyIntroOverlayState();
}

class _IkyIntroOverlayState extends State<IkyIntroOverlay>
    with SingleTickerProviderStateMixin {
  static const double _bounceEnd = 300.0 / 1800.0; // 0.1667
  static const double _revealEnd = 900.0 / 1800.0; // 0.5000
  static const double _holdEnd = 1400.0 / 1800.0;  // 0.7778
  static const Duration _reducedDuration = Duration(milliseconds: 500);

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
        detail:
            't=${_sw.elapsedMilliseconds}ms v=${_ctrl.value.toStringAsFixed(2)}',
      );
    }
  }

  void _handleProgress() {
    if (_exited) return;
    final v = _ctrl.value;
    if (!_reduceMotion) {
      if (v >= 0.02) _logMilestone('dot_bounce');
      if (v >= _bounceEnd) _logMilestone('reveal_start');
      if (v >= _revealEnd) _logMilestone('hold_start');
      if (v >= _holdEnd) _logMilestone('fade_start');
    }
    if (!_minPhaseDone && v >= _holdEnd) {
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
      _ctrl.animateTo(_holdEnd);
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
      _ctrl.value = _holdEnd;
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

            // Phase 4 (1400–1800 ms): smooth crossfade directly into Home underneath.
            final fadeT = _reduceMotion
                ? Curves.easeOut.transform(v)
                : Curves.easeOutCubic.transform(
                    ((v - _holdEnd) / (1.0 - _holdEnd)).clamp(0.0, 1.0),
                  );
            final overlayOpacity = (1.0 - fadeT).clamp(0.0, 1.0);

            // Phase 1 (0–300 ms): soft vertical dot bounce while icon stays centered at 72 dp.
            double dotBounceNorm = 0.0;
            if (!_reduceMotion && v < _bounceEnd) {
              final bt = (v / _bounceEnd).clamp(0.0, 1.0);
              // Single soft damped lift (-0.11 of icon height ~ -8dp) returning smoothly to 0.
              dotBounceNorm = -math.sin(bt * math.pi) * 0.11;
            }

            // Phase 2 (300–900 ms): smooth scale (72 -> 58 dp) + slide left while "Iky" reveals.
            final revealT = _reduceMotion
                ? 1.0
                : Curves.easeOutCubic.transform(
                    ((v - _bounceEnd) / (_revealEnd - _bounceEnd))
                        .clamp(0.0, 1.0),
                  );

            final iconHeight = IkyIntroOverlay.startIconHeight +
                (IkyIntroOverlay.finalIconHeight -
                        IkyIntroOverlay.startIconHeight) *
                    revealT;
            final iconWidth = iconHeight * IkyIntroOverlay.iconAspectWidth;

            // Text slides smoothly out from behind the icon with exact 10 dp final gap.
            final textSlideX = _reduceMotion ? 0.0 : -14.0 * (1.0 - revealT);
            final gapWidth = IkyIntroOverlay.iconToTextGap * revealT;

            return Opacity(
              opacity: overlayOpacity,
              child: ColoredBox(
                color: const Color(0xFF0E1014),
                child: Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Zero-padding tight "i" mark (exact 72dp at t=0 -> 58dp final).
                      SizedBox(
                        width: iconWidth,
                        height: iconHeight,
                        child: CustomPaint(
                          painter: _TightOrbIPainter(
                            dotOffsetYFraction: dotBounceNorm,
                          ),
                        ),
                      ),
                      // Smooth horizontal reveal of "Iky" right from behind the icon.
                      ClipRect(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          widthFactor: revealT.clamp(0.0, 1.0),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              SizedBox(width: gapWidth),
                              Transform.translate(
                                offset: Offset(textSlideX, 0),
                                child: Opacity(
                                  opacity: revealT.clamp(0.0, 1.0),
                                  child: const Text(
                                    'Iky',
                                    maxLines: 1,
                                    softWrap: false,
                                    textHeightBehavior: TextHeightBehavior(
                                      applyHeightToFirstAscent: false,
                                      applyHeightToLastDescent: false,
                                    ),
                                    style: TextStyle(
                                      fontFamily: 'Poppins',
                                      fontSize:
                                          IkyIntroOverlay.wordmarkFontSize,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: -1.0,
                                      height: 1.0,
                                      color: Color(0xFFF3F5F9),
                                      decoration: TextDecoration.none,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Tightly cropped "Orb-i" glyph painter with ZERO transparent padding so the
/// visible ink fills 100% of its layout box (`width = height * 0.34`).
class _TightOrbIPainter extends CustomPainter {
  final double dotOffsetYFraction;

  const _TightOrbIPainter({this.dotOffsetYFraction = 0.0});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final dotR = w * 0.5;
    final stemTop = w + h * 0.12;
    final stemRect = Rect.fromLTWH(0, stemTop, w, h - stemTop);

    // White frosted rounded stem (edge-to-edge vertically & horizontally).
    canvas.drawRRect(
      RRect.fromRectAndRadius(stemRect, Radius.circular(dotR)),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFF4F6FA), Color(0xFFCED7E8)],
        ).createShader(stemRect),
    );

    // Gradient orb dot (lavender -> mint) with soft vertical bounce offset.
    final dotCenter = Offset(dotR, dotR + dotOffsetYFraction * h);
    final dotRect = Rect.fromCircle(center: dotCenter, radius: dotR);
    canvas.drawCircle(
      dotCenter,
      dotR,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFB49FF5), Color(0xFF6FE3C8)],
        ).createShader(dotRect),
    );

    // Subtle specular highlight matching the brand mark.
    canvas.drawCircle(
      Offset(dotCenter.dx - dotR * 0.30, dotCenter.dy - dotR * 0.30),
      dotR * 0.25,
      Paint()..color = Colors.white.withValues(alpha: 0.42),
    );
  }

  @override
  bool shouldRepaint(covariant _TightOrbIPainter old) =>
      old.dotOffsetYFraction != dotOffsetYFraction;
}
