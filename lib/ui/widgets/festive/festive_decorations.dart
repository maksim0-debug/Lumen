import 'dart:math';
import 'package:flutter/material.dart';

/// Placement presets for static winter frost filigree corners.
enum FrostCornerLayout {
  /// Top-left and bottom-right corners (ideal for compact cards).
  diagonal,

  /// Top-left and top-right corners (ideal for sheets and headers).
  topCorners,
}

/// Static 0-FPS translucent winter frost filigree overlay for cards and sheets.
///
/// Draws delicate frost tendrils and miniature ice crystals in the selected
/// corners once without any animation controllers or blur shaders.
class FestiveFrostCornersOverlay extends StatelessWidget {
  final FrostCornerLayout layout;
  final double cornerExtent;
  final Color frostColor;
  final Color accentColor;

  const FestiveFrostCornersOverlay({
    super.key,
    this.layout = FrostCornerLayout.diagonal,
    this.cornerExtent = 26.0,
    this.frostColor = const Color(0xFFB3E5FC),
    this.accentColor = const Color(0xFFFFE082),
  });

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(
        painter: _FrostCornersPainter(
          layout: layout,
          cornerExtent: cornerExtent,
          frostColor: frostColor,
          accentColor: accentColor,
        ),
      ),
    );
  }
}

class _FrostCornersPainter extends CustomPainter {
  final FrostCornerLayout layout;
  final double cornerExtent;
  final Color frostColor;
  final Color accentColor;

  const _FrostCornersPainter({
    required this.layout,
    required this.cornerExtent,
    required this.frostColor,
    required this.accentColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 12 || size.height <= 12) return;

    final maxExtent = min(size.width * 0.34, size.height * 0.85);
    final extent = min(cornerExtent, maxExtent);
    if (extent < 12) return;

    // Top-left frosted glass corner
    _drawFrostCorner(
      canvas: canvas,
      extent: extent,
      rotationOffset: 0.0,
    );

    if (layout == FrostCornerLayout.diagonal) {
      // Bottom-right corner (180° rotated with subtle angle variation)
      canvas.save();
      canvas.translate(size.width, size.height);
      canvas.rotate(pi);
      _drawFrostCorner(
        canvas: canvas,
        extent: extent,
        rotationOffset: pi / 12,
      );
      canvas.restore();
    } else {
      // Top-right corner (mirrored horizontally)
      canvas.save();
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
      _drawFrostCorner(
        canvas: canvas,
        extent: extent,
        rotationOffset: pi / 12,
      );
      canvas.restore();
    }
  }

  void _drawFrostCorner({
    required Canvas canvas,
    required double extent,
    required double rotationOffset,
  }) {
    // 1. Soft radial frosted-glass mist hugging the rounded corner.
    final mistRadius = extent * 1.45;
    final mistRect = Rect.fromCircle(center: Offset.zero, radius: mistRadius);
    final mistPaint = Paint()
      ..shader = RadialGradient(
        colors: [
          frostColor.withValues(alpha: 0.22),
          frostColor.withValues(alpha: 0.08),
          frostColor.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.52, 1.0],
      ).createShader(mistRect);
    canvas.drawCircle(Offset.zero, mistRadius, mistPaint);

    // 2. Crisp miniature 6-pointed snowflake tucked cleanly inside the corner.
    final flakeRadius = (extent * 0.20).clamp(4.0, 6.4);
    final flakeCenter = Offset(
      (extent * 0.44).clamp(9.5, 16.0),
      (extent * 0.44).clamp(9.5, 16.0),
    );
    _drawSnowflake(
      canvas: canvas,
      center: flakeCenter,
      radius: flakeRadius,
      rotation: rotationOffset,
      alpha: 0.44,
    );

    // 3. Delicate secondary ice sparkle along the upper frost fade.
    final miniCenter = Offset(extent * 0.88, extent * 0.27);
    _drawIceStar(
      canvas: canvas,
      center: miniCenter,
      radius: (extent * 0.085).clamp(1.6, 2.8),
      color: frostColor.withValues(alpha: 0.34),
    );

    // 4. Tiny translucent frost dust & warm golden glint specks.
    final frostDotPaint = Paint()
      ..color = frostColor.withValues(alpha: 0.30)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(
      Offset(extent * 0.29, extent * 0.84),
      1.05,
      frostDotPaint,
    );
    canvas.drawCircle(
      Offset(extent * 0.68, extent * 0.56),
      0.85,
      frostDotPaint,
    );
    canvas.drawCircle(
      Offset(extent * 1.06, extent * 0.36),
      0.75,
      frostDotPaint..color = frostColor.withValues(alpha: 0.20),
    );

    final goldGlintPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.32)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(
      Offset(extent * 0.72, extent * 0.22),
      0.95,
      goldGlintPaint,
    );
  }

  void _drawSnowflake({
    required Canvas canvas,
    required Offset center,
    required double radius,
    required double rotation,
    required double alpha,
  }) {
    final branchPaint = Paint()
      ..color = frostColor.withValues(alpha: alpha)
      ..strokeWidth = 0.9
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final barbPaint = Paint()
      ..color = frostColor.withValues(alpha: alpha * 0.82)
      ..strokeWidth = 0.7
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    for (int i = 0; i < 6; i++) {
      final angle = rotation + i * (pi / 3);
      final cosA = cos(angle);
      final sinA = sin(angle);
      final tip = Offset(center.dx + cosA * radius, center.dy + sinA * radius);
      canvas.drawLine(center, tip, branchPaint);

      // Pair of crisp V-shaped crystal barbs at 60% along each spoke.
      final mid = Offset(
        center.dx + cosA * radius * 0.58,
        center.dy + sinA * radius * 0.58,
      );
      final barbLen = radius * 0.34;
      for (final side in const [-1.0, 1.0]) {
        final barbAngle = angle + side * (pi / 4);
        canvas.drawLine(
          mid,
          Offset(
            mid.dx + cos(barbAngle) * barbLen,
            mid.dy + sin(barbAngle) * barbLen,
          ),
          barbPaint,
        );
      }
    }

    // Tiny icy core dot
    canvas.drawCircle(
      center,
      0.9,
      Paint()
        ..color = Colors.white.withValues(alpha: (alpha * 1.15).clamp(0.0, 1.0))
        ..style = PaintingStyle.fill,
    );
  }

  void _drawIceStar({
    required Canvas canvas,
    required Offset center,
    required double radius,
    required Color color,
  }) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 0.75
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    canvas.drawLine(
      Offset(center.dx - radius, center.dy),
      Offset(center.dx + radius, center.dy),
      paint,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy - radius),
      Offset(center.dx, center.dy + radius),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _FrostCornersPainter old) =>
      old.layout != layout ||
      old.cornerExtent != cornerExtent ||
      old.frostColor != frostColor ||
      old.accentColor != accentColor;
}

/// Static 0-FPS starry winter night sky rendered inside `AppBar.flexibleSpace`
/// so the header and the draped `FestiveGarlandBar` form one seamless winter scene.
class FestiveAppBarStarryBackground extends StatelessWidget {
  const FestiveAppBarStarryBackground({super.key});

  @override
  Widget build(BuildContext context) {
    return const IgnorePointer(
      key: ValueKey('festive_appbar_starry_bg'),
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _AppBarStarryPainter(),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _StarSpec {
  final double x;
  final double y;
  final double radius;
  final double alpha;
  final bool isGold;
  final bool isSparkle;

  const _StarSpec(
    this.x,
    this.y,
    this.radius,
    this.alpha, {
    this.isGold = false,
    this.isSparkle = false,
  });
}

class _AppBarStarryPainter extends CustomPainter {
  const _AppBarStarryPainter();

  // 14 subtle stars balanced across the bar so the title remains crisp.
  static const List<_StarSpec> _stars = [
    _StarSpec(0.05, 0.30, 1.3, 0.34, isGold: true, isSparkle: true),
    _StarSpec(0.11, 0.68, 0.9, 0.22),
    _StarSpec(0.16, 0.24, 1.1, 0.26),
    _StarSpec(0.22, 0.78, 0.85, 0.18, isGold: true),
    _StarSpec(0.28, 0.20, 1.0, 0.20),
    _StarSpec(0.36, 0.82, 0.85, 0.16),
    _StarSpec(0.45, 0.16, 0.9, 0.18),
    _StarSpec(0.56, 0.18, 0.95, 0.18, isGold: true),
    _StarSpec(0.64, 0.80, 0.85, 0.16),
    _StarSpec(0.71, 0.24, 1.05, 0.24),
    _StarSpec(0.78, 0.72, 0.9, 0.20),
    _StarSpec(0.84, 0.22, 1.25, 0.30, isGold: true, isSparkle: true),
    _StarSpec(0.90, 0.66, 0.95, 0.22),
    _StarSpec(0.95, 0.34, 1.0, 0.24),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    // Gentle midnight-sky gradient tying the status bar into the garland below.
    final bgRect = Offset.zero & size;
    final bgPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(0xFF07121E),
          Color(0xFF0B1724),
        ],
      ).createShader(bgRect);
    canvas.drawRect(bgRect, bgPaint);

    final dotPaint = Paint()..style = PaintingStyle.fill;
    final sparklePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8
      ..strokeCap = StrokeCap.round;

    for (final star in _stars) {
      final cx = star.x * size.width;
      final cy = star.y * size.height;
      final baseColor =
          star.isGold ? const Color(0xFFFFE082) : const Color(0xFFEAF6FF);

      dotPaint.color = baseColor.withValues(alpha: star.alpha);
      canvas.drawCircle(Offset(cx, cy), star.radius, dotPaint);

      if (star.isSparkle) {
        final arm = star.radius * 2.5;
        sparklePaint.color = baseColor.withValues(alpha: star.alpha * 0.72);
        canvas.drawLine(
          Offset(cx - arm, cy),
          Offset(cx + arm, cy),
          sparklePaint,
        );
        canvas.drawLine(
          Offset(cx, cy - arm),
          Offset(cx, cy + arm),
          sparklePaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _AppBarStarryPainter oldDelegate) => false;
}
