import 'package:flutter/material.dart';
import '../utils/startup_trace.dart';
import 'iky_logo.dart';

/// Editorial, restrained cold-start intro (~1.50 s).
/// Pure matte obsidian (`#0E1014`) -> crisp 38 dp `Orb-i` mark settles cleanly
/// in place, glides subtly left while `"Iky"` reveals via horizontal clip mask
/// into a balanced centered lockup (`[Orb-i] Iky`), then dissolves straight into
/// the app. Zero neon fog, zero expanding rings, zero particle spam, zero bounce.
///
/// - Single [AnimationController], [RepaintBoundary]
/// - Concurrent with app initialization (never delays startup)
/// - Holds gracefully at resting lockup if `appReady` is still false
/// - Tap-to-skip once ready
/// - Honors reduced motion (`MediaQuery.disableAnimations`) -> 500 ms calm fade
class IkyIntroOverlay extends StatefulWidget {
  final bool appReady;
  final VoidCallback onFinished;
  final Duration duration;

  const IkyIntroOverlay({
    super.key,
    required this.appReady,
    required this.onFinished,
    this.duration = const Duration(milliseconds: 1500),
  });

  @override
  State<IkyIntroOverlay> createState() => _IkyIntroOverlayState();
}

class _IkyIntroOverlayState extends State<IkyIntroOverlay>
    with SingleTickerProviderStateMixin {
  static const double _holdTarget = 0.78; // ~1.17 s / 1.50 s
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
      if (v >= 0.08) _logMilestone('mark_in');
      if (v >= 0.30) _logMilestone('wordmark_in');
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
                : Curves.easeOutCubic.transform(
                    ((v - _holdTarget) / (1.0 - _holdTarget)).clamp(0.0, 1.0),
                  );
            final masterAlpha = (1.0 - exitT).clamp(0.0, 1.0);

            // 1. Mark appears crisply in place (0.00 -> 0.30).
            final markIn = _reduceMotion
                ? 1.0
                : Curves.easeOutQuart.transform((v / 0.30).clamp(0.0, 1.0));
            final markScale = _reduceMotion ? 1.0 : (0.86 + 0.14 * markIn);

            // 2. Lockup expansion: mark opens space smoothly while "Iky" glides out (0.24 -> 0.66).
            final lockupT = _reduceMotion
                ? 1.0
                : Curves.easeOutQuart
                    .transform(((v - 0.24) / 0.42).clamp(0.0, 1.0));
            final wordSlideX = _reduceMotion ? 0.0 : -10.0 * (1.0 - lockupT);

            // Subtle exit scale (0.985 -> 1.00? actually slight clean lift -4dp).
            final liftY = _reduceMotion ? 0.0 : -6.0 * exitT;

            return ColoredBox(
              color: const Color(0xFF0E1014).withValues(alpha: masterAlpha),
              child: Center(
                child: Transform.translate(
                  offset: Offset(0, liftY),
                  child: Opacity(
                    opacity: masterAlpha,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Opacity(
                          opacity: markIn.clamp(0.0, 1.0),
                          child: Transform.scale(
                            scale: markScale,
                            child: const IkyLogo(
                              size: 38,
                              showBackground: false,
                              showShadow: false,
                            ),
                          ),
                        ),
                        ClipRect(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            widthFactor: lockupT.clamp(0.0, 1.0),
                            child: Padding(
                              padding: const EdgeInsets.only(left: 10),
                              child: Transform.translate(
                                offset: Offset(wordSlideX, 0),
                                child: Opacity(
                                  opacity: lockupT.clamp(0.0, 1.0),
                                  child: const Text(
                                    'Iky',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(
                                      fontFamily: 'Poppins',
                                      fontSize: 27,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: -0.5,
                                      height: 1.0,
                                      color: Color(0xFFF3F5F9),
                                      decoration: TextDecoration.none,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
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
