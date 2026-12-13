import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../theme/app_colors.dart';

class SkeletonCard extends StatelessWidget {
  final double height;
  final double width;
  final double borderRadius;

  const SkeletonCard({
    super.key,
    this.height = 90,
    this.width = double.infinity,
    this.borderRadius = 20,
  });

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final disableAnims =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final box = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: pal.cardSubtle,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: pal.border.withValues(alpha: 0.5)),
      ),
    );
    if (disableAnims) return box;
    return RepaintBoundary(
      child: box
          .animate(onPlay: (c) => c.repeat())
          .shimmer(
            duration: 1200.ms,
            color: Colors.white.withValues(alpha: pal.isDark ? 0.12 : 0.55),
          ),
    );
  }
}
