import 'package:flutter/material.dart';

/// Vector-painted Iky "Orb-i" logo reusing the exact Android adaptive icon
/// geometry (viewBox 108x108): floating lavender-to-mint orb over a soft
/// frosted capsule stem on a midnight rounded square.
class IkyLogo extends StatelessWidget {
  final double size;
  final bool showBackground;
  final bool showShadow;

  const IkyLogo({
    super.key,
    this.size = 76,
    this.showBackground = true,
    this.showShadow = true,
  });

  @override
  Widget build(BuildContext context) {
    final painted = RepaintBoundary(
      child: CustomPaint(
        size: Size.square(size),
        painter: _IkyOrbIPainter(showBackground: showBackground),
      ),
    );
    if (!showShadow || !showBackground) {
      return SizedBox.square(dimension: size, child: painted);
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * (26 / 108)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.26),
            blurRadius: size * 0.24,
            offset: Offset(0, size * 0.09),
          ),
          BoxShadow(
            color: const Color(0xFF6FE3C8).withValues(alpha: 0.08),
            blurRadius: size * 0.28,
            spreadRadius: -size * 0.06,
          ),
        ],
      ),
      child: painted,
    );
  }
}

class _IkyOrbIPainter extends CustomPainter {
  final bool showBackground;

  const _IkyOrbIPainter({required this.showBackground});

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 108.0;
    final rect = Offset.zero & size;

    if (showBackground) {
      final rr = RRect.fromRectAndRadius(rect, Radius.circular(26 * s));
      final bgPaint = Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF0E1014), Color(0xFF181C26)],
        ).createShader(rect);
      canvas.drawRRect(rr, bgPaint);
      // Hairline glass rim so the midnight mark stays crisp on #0E1014 dark surfaces.
      canvas.drawRRect(
        rr.deflate(0.75 * s),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5 * s
          ..color = const Color(0x28FFFFFF),
      );
    }

    // Subtle radial halo behind the floating orb
    final haloCenter = Offset(54 * s, 35 * s);
    final haloRadius = 28 * s;
    final haloPaint = Paint()
      ..shader = const RadialGradient(
        colors: [Color(0x478FE8D4), Color(0x008FE8D4)],
      ).createShader(Rect.fromCircle(center: haloCenter, radius: haloRadius));
    canvas.drawCircle(haloCenter, haloRadius, haloPaint);

    // Soft ground shadow beneath stem
    final shadowPaint = Paint()..color = const Color(0x296FE3C8);
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(54 * s, 84.5 * s),
        width: 26 * s,
        height: 6 * s,
      ),
      shadowPaint,
    );

    // Frosted capsule stem
    final stemRect = Rect.fromLTWH(46 * s, 51 * s, 16 * s, 30 * s);
    final stemPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFF4F6FA), Color(0xFFCED7E8)],
      ).createShader(stemRect);
    canvas.drawRRect(
      RRect.fromRectAndRadius(stemRect, Radius.circular(8 * s)),
      stemPaint,
    );

    // Floating gradient orb (lavender -> mint)
    final orbCenter = Offset(54 * s, 34 * s);
    final orbR = 11.5 * s;
    final orbRect = Rect.fromCircle(center: orbCenter, radius: orbR);
    final orbPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFFB49FF5), Color(0xFF6FE3C8)],
      ).createShader(orbRect);
    canvas.drawCircle(orbCenter, orbR, orbPaint);

    // Subtle specular highlight
    canvas.drawCircle(
      Offset(50.5 * s, 30.2 * s),
      3.2 * s,
      Paint()..color = Colors.white.withValues(alpha: 0.45),
    );
  }

  @override
  bool shouldRepaint(covariant _IkyOrbIPainter oldDelegate) =>
      oldDelegate.showBackground != showBackground;
}
