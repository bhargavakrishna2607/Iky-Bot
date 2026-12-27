import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

/// Shared page route using smooth horizontal slide + fade (or instant cut when
/// system "remove animations" is enabled).
class IkyRoute {
  IkyRoute._();

  static Route<T> push<T>(BuildContext context, Widget page) {
    final reduce =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final bgColor = Theme.of(context).scaffoldBackgroundColor;
    return PageRouteBuilder<T>(
      opaque: true,
      transitionDuration:
          reduce ? Duration.zero : const Duration(milliseconds: 400),
      reverseTransitionDuration:
          reduce ? Duration.zero : const Duration(milliseconds: 300),
      pageBuilder: (_, __, ___) => page,
      transitionsBuilder: (_, animation, secondaryAnimation, child) {
        if (reduce) return child;
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        final opaqueChild = ColoredBox(color: bgColor, child: child);
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0.035, 0),
              end: Offset.zero,
            ).animate(curved),
            child: opaqueChild,
          ),
        );
      },
    );
  }
}

/// Smooth vertical edge fade without expensive `ShaderMask` saveLayer passes.
class EdgeFadeOverlay extends StatelessWidget {
  final Widget child;
  final Color bgColor;
  final double height;
  final bool fadeBottom;

  const EdgeFadeOverlay({
    super.key,
    required this.child,
    required this.bgColor,
    this.height = 10,
    this.fadeBottom = true,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        child,
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: height,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [bgColor, bgColor.withValues(alpha: 0.0)],
                ),
              ),
            ),
          ),
        ),
        if (fadeBottom)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: height,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [bgColor, bgColor.withValues(alpha: 0.0)],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// First-build-only staggered reveal that respects `disableAnimations` and does
/// not replay on subsequent parent rebuilds.
class StaggeredOnce extends StatefulWidget {
  final Widget child;
  final int index;

  const StaggeredOnce({
    super.key,
    required this.child,
    required this.index,
  });

  @override
  State<StaggeredOnce> createState() => _StaggeredOnceState();
}

class _StaggeredOnceState extends State<StaggeredOnce>
    with SingleTickerProviderStateMixin {
  AnimationController? _ctrl;
  Animation<double>? _opacity;
  Animation<Offset>? _slide;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final disable = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (disable) return;
    final delayMs = math.min(widget.index, 6) * 28;
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
    );
    final curved = CurvedAnimation(
      parent: _ctrl!,
      curve: Curves.easeOutCubic,
    );
    _opacity = curved;
    _slide = Tween<Offset>(
      begin: const Offset(0, 0.04),
      end: Offset.zero,
    ).animate(curved);
    if (delayMs == 0) {
      _ctrl!.forward();
    } else {
      Future.delayed(Duration(milliseconds: delayMs), () {
        if (mounted) _ctrl?.forward();
      });
    }
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final opacity = _opacity;
    final slide = _slide;
    if (opacity == null || slide == null) return widget.child;
    return RepaintBoundary(
      child: FadeTransition(
        opacity: opacity,
        child: SlideTransition(
          position: slide,
          child: widget.child,
        ),
      ),
    );
  }
}

/// Custom-painted animated to-do checkmark circle with an optional mini burst
/// when transitioned to completed.
class AnimatedTodoCheck extends StatefulWidget {
  final bool checked;
  final Color activeColor;
  final Color borderColor;

  const AnimatedTodoCheck({
    super.key,
    required this.checked,
    required this.activeColor,
    required this.borderColor,
  });

  @override
  State<AnimatedTodoCheck> createState() => _AnimatedTodoCheckState();
}

class _AnimatedTodoCheckState extends State<AnimatedTodoCheck>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 340),
      value: widget.checked ? 1.0 : 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant AnimatedTodoCheck oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.checked == widget.checked) return;
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduce) {
      _ctrl.value = widget.checked ? 1.0 : 0.0;
    } else if (widget.checked) {
      _ctrl.forward(from: 0.0);
    } else {
      _ctrl.reverse();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        width: 26,
        height: 26,
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (_, __) => CustomPaint(
            painter: _TodoCheckPainter(
              progress: _ctrl.value,
              activeColor: widget.activeColor,
              borderColor: widget.borderColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _TodoCheckPainter extends CustomPainter {
  final double progress;
  final Color activeColor;
  final Color borderColor;

  _TodoCheckPainter({
    required this.progress,
    required this.activeColor,
    required this.borderColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = 10.5;

    if (progress > 0.01 && progress < 0.99) {
      final burstR = radius + 6 * progress;
      final dotPaint = Paint()..style = PaintingStyle.fill;
      const colors = [
        AppColors.pastelYellow,
        AppColors.pastelTeal,
        AppColors.pastelCoral,
      ];
      for (int i = 0; i < 6; i++) {
        final angle = i * math.pi / 3;
        dotPaint.color = colors[i % colors.length]
            .withValues(alpha: (1.0 - progress).clamp(0.0, 1.0));
        canvas.drawCircle(
          center + Offset(math.cos(angle), math.sin(angle)) * burstR,
          1.8 * (1.0 - progress * 0.5),
          dotPaint,
        );
      }
    }

    if (progress > 0.01) {
      final fillPaint = Paint()
        ..color = activeColor.withValues(alpha: progress.clamp(0.0, 1.0));
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: center, width: 22, height: 22),
          const Radius.circular(7),
        ),
        fillPaint,
      );
    }

    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..color = Color.lerp(borderColor, activeColor, progress) ?? borderColor;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: center, width: 22, height: 22),
        const Radius.circular(7),
      ),
      borderPaint,
    );

    if (progress > 0.15) {
      final checkT = ((progress - 0.15) / 0.85).clamp(0.0, 1.0);
      final p1 = Offset(center.dx - 5, center.dy + 0.5);
      final p2 = Offset(center.dx - 1.5, center.dy + 4.2);
      final p3 = Offset(center.dx + 5.5, center.dy - 3.8);
      final path = Path()..moveTo(p1.dx, p1.dy);
      if (checkT < 0.45) {
        final f = checkT / 0.45;
        path.lineTo(p1.dx + (p2.dx - p1.dx) * f, p1.dy + (p2.dy - p1.dy) * f);
      } else {
        final f = (checkT - 0.45) / 0.55;
        path.lineTo(p2.dx, p2.dy);
        path.lineTo(p2.dx + (p3.dx - p2.dx) * f, p2.dy + (p3.dy - p2.dy) * f);
      }
      final checkPaint = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      canvas.drawPath(path, checkPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _TodoCheckPainter old) =>
      old.progress != progress ||
      old.activeColor != activeColor ||
      old.borderColor != borderColor;
}

/// Reusable collapsible large header matching Iky's cream / charcoal styling.
SliverAppBar ikyLargeSliverAppBar({
  required IkyPalette pal,
  required String title,
  List<Widget>? actions,
  Widget? leading,
  bool pinned = true,
}) {
  return SliverAppBar(
    backgroundColor: pal.bg,
    surfaceTintColor: Colors.transparent,
    foregroundColor: pal.textPrimary,
    elevation: 0,
    scrolledUnderElevation: 0,
    pinned: pinned,
    leading: leading,
    actions: actions,
    toolbarHeight: 62,
    collapsedHeight: 62,
    expandedHeight: 118,
    flexibleSpace: LayoutBuilder(
      builder: (ctx, constraints) {
        final hasBack = leading != null ||
            (ModalRoute.of(ctx)?.impliesAppBarDismissal ?? false);
        final topPad = MediaQuery.paddingOf(ctx).top;
        final minH = 62.0 + topPad;
        final maxH = 118.0 + topPad;
        final collapseT =
            ((maxH - constraints.maxHeight) / (maxH - minH)).clamp(0.0, 1.0);
        final startPad = hasBack ? 20.0 + (36.0 * collapseT) : 20.0;
        return FlexibleSpaceBar(
          titlePadding: EdgeInsetsDirectional.only(
            start: startPad,
            bottom: 14,
            end: 20,
          ),
          expandedTitleScale: 1.38,
          title: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 20,
              height: 1.18,
              fontWeight: FontWeight.w700,
              color: pal.textPrimary,
              letterSpacing: -0.4,
            ),
          ),
        );
      },
    ),
  );
}
