import 'package:flutter/material.dart';

/// Compact, optically balanced vector "Orb-i" mark matching the Android adaptive
/// icon geometry (viewBox 108x108): slender frosted stem + lavender-to-mint orb
/// on a matte midnight tile with a crisp hairline rim.
class IkyLogo extends StatelessWidget {
  final double size;
  final bool showBackground;
  final bool showShadow;

  const IkyLogo({
    super.key,
    this.size = 48,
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
    // Keep inline marks razor-sharp without outer blur halos.
    if (!showShadow || !showBackground || size <= 44) {
      return SizedBox.square(dimension: size, child: painted);
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * (26 / 108)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.24),
            blurRadius: size * 0.18,
            offset: Offset(0, size * 0.06),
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
            colors: [Color(0xFF101318), Color(0xFF161A22)],
          ).createShader(rect),
      );
      canvas.drawRRect(
        rr.deflate(0.75 * s),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2 * s
          ..color = const Color(0x24FFFFFF),
      );
    }

    // Slender frosted capsule stem — crisp geometric balance at 24-96 dp.
    final stemRect = Rect.fromLTWH(48 * s, 52.5 * s, 12 * s, 23.5 * s);
    canvas.drawRRect(
      RRect.fromRectAndRadius(stemRect, Radius.circular(6 * s)),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFF5F7FB), Color(0xFFCDD6E6)],
        ).createShader(stemRect),
    );

    // Floating gradient orb (lavender -> mint).
    final orbCenter = Offset(54 * s, 39 * s);
    final orbR = 9.2 * s;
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

    // Subtle specular dot (omitted below 20dp? scales cleanly).
    canvas.drawCircle(
      Offset(51.2 * s, 36.0 * s),
      2.4 * s,
      Paint()..color = Colors.white.withValues(alpha: 0.42),
    );
  }

  @override
  bool shouldRepaint(covariant _IkyOrbIPainter oldDelegate) =>
      oldDelegate.showBackground != showBackground;
}
