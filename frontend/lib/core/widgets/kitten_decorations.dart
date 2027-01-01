import 'dart:ui' show PathMetric;
import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

/// Draws a soft dashed rounded-rectangle stitching border inside a card or pill.
class DashedBorderBox extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final Color color;
  final double strokeWidth;
  final double dashWidth;
  final double dashSpace;
  final EdgeInsetsGeometry padding;

  const DashedBorderBox({
    super.key,
    required this.child,
    this.borderRadius = 20,
    this.color = AppColors.border,
    this.strokeWidth = 1.2,
    this.dashWidth = 5,
    this.dashSpace = 4,
    this.padding = const EdgeInsets.all(0),
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _DashedRectPainter(
        borderRadius: borderRadius,
        color: color,
        strokeWidth: strokeWidth,
        dashWidth: dashWidth,
        dashSpace: dashSpace,
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

class _DashedRectPainter extends CustomPainter {
  final double borderRadius;
  final Color color;
  final double strokeWidth;
  final double dashWidth;
  final double dashSpace;

  _DashedRectPainter({
    required this.borderRadius,
    required this.color,
    required this.strokeWidth,
    required this.dashWidth,
    required this.dashSpace,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;

    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(borderRadius),
    );
    final path = Path()..addRRect(rrect);

    for (final PathMetric metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        final next = (distance + dashWidth).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += dashWidth + dashSpace;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRectPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.borderRadius != borderRadius ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}

/// Custom-painted cute pink ribbon bow matching the stationery theme.
class PinkBowWidget extends StatelessWidget {
  final double width;
  final double height;

  const PinkBowWidget({super.key, this.width = 48, this.height = 28});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(width, height),
      painter: _PinkBowPainter(),
    );
  }
}

class _PinkBowPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final fill = Paint()
      ..color = const Color(0xFFF497AD)
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = const Color(0xFF8C4256)
      ..strokeWidth = 1.6
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    // Left loop
    final leftLoop = Path()
      ..moveTo(w * 0.48, h * 0.45)
      ..cubicTo(w * 0.20, h * 0.02, w * 0.02, h * 0.20, w * 0.06, h * 0.50)
      ..cubicTo(w * 0.08, h * 0.78, w * 0.28, h * 0.72, w * 0.48, h * 0.52)
      ..close();
    // Right loop
    final rightLoop = Path()
      ..moveTo(w * 0.52, h * 0.45)
      ..cubicTo(w * 0.80, h * 0.02, w * 0.98, h * 0.20, w * 0.94, h * 0.50)
      ..cubicTo(w * 0.92, h * 0.78, w * 0.72, h * 0.72, w * 0.52, h * 0.52)
      ..close();

    // Left tail
    final leftTail = Path()
      ..moveTo(w * 0.44, h * 0.54)
      ..lineTo(w * 0.24, h * 0.95)
      ..lineTo(w * 0.36, h * 0.88)
      ..lineTo(w * 0.47, h * 0.58)
      ..close();

    // Right tail
    final rightTail = Path()
      ..moveTo(w * 0.56, h * 0.54)
      ..lineTo(w * 0.76, h * 0.95)
      ..lineTo(w * 0.64, h * 0.88)
      ..lineTo(w * 0.53, h * 0.58)
      ..close();

    for (final p in [leftTail, rightTail, leftLoop, rightLoop]) {
      canvas.drawPath(p, fill);
      canvas.drawPath(p, stroke);
    }

    // Center knot
    final knot = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(w * 0.5, h * 0.48), width: w * 0.16, height: h * 0.32),
      const Radius.circular(6),
    );
    canvas.drawRRect(knot, fill);
    canvas.drawRRect(knot, stroke);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Soft cloud-scallop clipper for the bottom edge of the sleeping-kitten banner.
class CloudWaveClipper extends CustomClipper<Path> {
  @override
  Path getClip(Size size) {
    final path = Path()..lineTo(0, size.height - 10);
    const bumps = 8;
    final bumpW = size.width / bumps;
    for (var i = 0; i < bumps; i++) {
      final startX = i * bumpW;
      path.quadraticBezierTo(
        startX + bumpW / 2,
        size.height + 4,
        startX + bumpW,
        size.height - 10,
      );
    }
    path.lineTo(size.width, 0);
    path.close();
    return path;
  }

  @override
  bool shouldReclip(covariant CustomClipper<Path> oldClipper) => false;
}
