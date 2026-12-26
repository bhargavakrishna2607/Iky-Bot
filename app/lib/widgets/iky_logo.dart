import 'package:flutter/material.dart';

/// Vector-painted Iky "Orb-i" logo reusing the exact Android adaptive icon
/// geometry (viewBox 108x108): floating lavender-to-mint orb over a frosted
/// capsule stem on a midnight rounded square with a crisp hairline rim.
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
    // Keep small inline marks (header/sheet badges) razor sharp without muddy blur.
    if (!showShadow || !showBackground || size <= 40) {
      return SizedBox.square(dimension: size, child: painted);
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * (26 / 108)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: size * 0.22,
            offset: Offset(0, size * 0.08),
          ),
          BoxShadow(
            color: const Color(0xFF6FE3C8).withValues(alpha: 0.06),
            blurRadius: size * 0.26,
            spreadRadius: -size * 0.08,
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
      canvas.drawRRect(
        rr,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF101318), Color(0xFF171B24)],
          ).createShader(rect),
      );
      // Subtle top-lit glass rim so the icon separates crisply on #0E1014 dark surfaces.
      canvas.drawRRect(
        rr.deflate(0.75 * s),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4 * s
          ..shader = const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0x36FFFFFF), Color(0x186FE3C8)],
          ).createShader(rect),
      );
    }

    // Subtle radial halo behind the floating orb.
    final haloCenter = Offset(54 * s, 35 * s);
    final haloRadius = 27 * s;
    canvas.drawCircle(
      haloCenter,
      haloRadius,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x3D8FE8D4), Color(0x008FE8D4)],
        ).createShader(Rect.fromCircle(center: haloCenter, radius: haloRadius)),
    );

    // Soft ground shadow beneath stem.
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(54 * s, 84.5 * s),
        width: 24 * s,
        height: 5.5 * s,
      ),
      Paint()..color = const Color(0x266FE3C8),
    );

    // Frosted capsule stem (optically balanced with orb diameter).
    final stemRect = Rect.fromLTWH(46 * s, 51.5 * s, 16 * s, 29 * s);
    canvas.drawRRect(
      RRect.fromRectAndRadius(stemRect, Radius.circular(8 * s)),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFF5F7FB), Color(0xFFCCD6E7)],
        ).createShader(stemRect),
    );

    // Floating gradient orb (lavender -> mint).
    final orbCenter = Offset(54 * s, 34.5 * s);
    final orbR = 11.0 * s;
    final orbRect = Rect.fromCircle(center: orbCenter, radius: orbR);
    canvas.drawCircle(
      orbCenter,
      orbR,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFB49FF5), Color(0xFF6FE3C8)],
        ).createShader(orbRect),
    );

    // Subtle specular highlight.
    canvas.drawCircle(
      Offset(50.8 * s, 31.0 * s),
      3.0 * s,
      Paint()..color = Colors.white.withValues(alpha: 0.44),
    );
  }

  @override
  bool shouldRepaint(covariant _IkyOrbIPainter oldDelegate) =>
      oldDelegate.showBackground != showBackground;
}
