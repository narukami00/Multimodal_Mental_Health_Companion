import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/models/activity.dart';

/// Bespoke static vector badge icons for the 6 guided exercises.
///
/// Designed specifically to read cleanly at rest in list rows (replacing frozen
/// mid-frame snapshots of the looping [GuideGlyph] exercise animations).
class GuidedExerciseIcon extends StatelessWidget {
  const GuidedExerciseIcon({
    required this.guide,
    this.size = 40,
    super.key,
  });

  final ExerciseGuide guide;
  final double size;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox.square(
        key: ValueKey('guided-icon-${guide.name}'),
        dimension: size,
        child: CustomPaint(painter: _GuidedExerciseIconPainter(guide)),
      ),
    );
  }
}

class _GuidedExerciseIconPainter extends CustomPainter {
  const _GuidedExerciseIconPainter(this.guide);

  final ExerciseGuide guide;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final rect = Offset.zero & size;
    final radius = Radius.circular(s * 0.31);
    final bg = switch (guide) {
      ExerciseGuide.breathing => const Color(0xFFEEF5EE),
      ExerciseGuide.longExhale => const Color(0xFFEEF4FA),
      ExerciseGuide.boxBreathing => const Color(0xFFF2EFFB),
      ExerciseGuide.grounding => const Color(0xFFFFF4E2),
      ExerciseGuide.gratitude => const Color(0xFFFFF2E6),
      ExerciseGuide.reframe => const Color(0xFFEEF4F6),
    };
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, radius),
      Paint()..color = bg,
    );

    // Paint inside normalized 42x42 viewBox matching our vector design.
    canvas.save();
    canvas.scale(s / 42.0, s / 42.0);
    switch (guide) {
      case ExerciseGuide.breathing:
        _paintBreathing(canvas);
      case ExerciseGuide.longExhale:
        _paintLongExhale(canvas);
      case ExerciseGuide.boxBreathing:
        _paintBoxBreathing(canvas);
      case ExerciseGuide.grounding:
        _paintGrounding(canvas);
      case ExerciseGuide.gratitude:
        _paintGratitude(canvas);
      case ExerciseGuide.reframe:
        _paintReframe(canvas);
    }
    canvas.restore();
  }

  void _paintBreathing(Canvas canvas) {
    const center = Offset(21, 21);
    // Soft dashed outer breath halo
    final dashPaint = Paint()
      ..color = const Color(0x8C7AA984)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    const segments = 12;
    for (var i = 0; i < segments; i++) {
      final start = (i * 2 * math.pi) / segments;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: 12),
        start,
        (math.pi / segments) * 0.95,
        false,
        dashPaint,
      );
    }
    canvas.drawCircle(center, 8.2, Paint()..color = const Color(0x528DBB9A));
    canvas.drawCircle(
      center,
      8.2,
      Paint()
        ..color = const Color(0xFF538462)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8,
    );
    canvas.drawCircle(center, 3.6, Paint()..color = const Color(0xFF467554));
  }

  void _paintLongExhale(Canvas canvas) {
    final topWave = Path()
      ..moveTo(9, 17.5)
      ..cubicTo(13, 13, 18, 13, 22, 17.5)
      ..cubicTo(25.5, 21.4, 30, 21.4, 33, 17.5);
    final bottomWave = Path()
      ..moveTo(9, 24.5)
      ..cubicTo(13, 20.5, 18, 20.5, 22, 24.5)
      ..cubicTo(25.5, 28, 30, 28, 33, 24.5);

    canvas.drawPath(
      topWave,
      Paint()
        ..color = const Color(0xFF5E8DB8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawPath(
      bottomWave,
      Paint()
        ..color = const Color(0xFF8EB6DA)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(
      const Offset(33, 17.5),
      2.2,
      Paint()..color = const Color(0xFF47749E),
    );
  }

  void _paintBoxBreathing(Canvas canvas) {
    final rrect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(11.5, 11.5, 19, 19),
      const Radius.circular(5),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = const Color(0xFF7E72B8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.1,
    );
    const primary = Color(0xFF7E72B8);
    const secondary = Color(0xFFB4A9E2);
    canvas.drawCircle(const Offset(11.5, 11.5), 2.5, Paint()..color = primary);
    canvas.drawCircle(const Offset(30.5, 11.5), 2.5, Paint()..color = secondary);
    canvas.drawCircle(const Offset(30.5, 30.5), 2.5, Paint()..color = primary);
    canvas.drawCircle(const Offset(11.5, 30.5), 2.5, Paint()..color = secondary);
  }

  void _paintGrounding(Canvas canvas) {
    final arc = Path()
      ..moveTo(11, 26)
      ..cubicTo(13.5, 16.5, 28.5, 16.5, 31, 26);
    canvas.drawPath(
      arc,
      Paint()
        ..color = const Color(0x80E0A546)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round,
    );
    const stones = [
      (Offset(11, 26), 2.6, Color(0xFFD98A12)),
      (Offset(15.2, 19.5), 2.8, Color(0xFFE89D24)),
      (Offset(21, 17), 3.1, Color(0xFFF2AE30)),
      (Offset(26.8, 19.5), 2.8, Color(0xFFE89D24)),
      (Offset(31, 26), 2.6, Color(0xFFD98A12)),
    ];
    for (final (pt, r, color) in stones) {
      canvas.drawCircle(pt, r, Paint()..color = color);
    }
  }

  void _paintGratitude(Canvas canvas) {
    final star = Path()
      ..moveTo(21, 11)
      ..lineTo(23.2, 17.8)
      ..lineTo(30, 20)
      ..lineTo(23.2, 22.2)
      ..lineTo(21, 29)
      ..lineTo(18.8, 22.2)
      ..lineTo(12, 20)
      ..lineTo(18.8, 17.8)
      ..close();
    canvas.drawPath(star, Paint()..color = const Color(0xFFFF9838));
    canvas.drawCircle(
      const Offset(29.5, 13),
      2.1,
      Paint()..color = const Color(0xFFFFC554),
    );
    canvas.drawCircle(
      const Offset(13, 28.5),
      1.8,
      Paint()..color = const Color(0xFFFFC554),
    );
  }

  void _paintReframe(Canvas canvas) {
    const left = Offset(17.5, 21);
    const right = Offset(24.5, 21);
    canvas.drawCircle(left, 7.5, Paint()..color = const Color(0x597EA6C4));
    canvas.drawCircle(
      left,
      7.5,
      Paint()
        ..color = const Color(0xFF4D7899)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.9,
    );
    canvas.drawCircle(right, 7.5, Paint()..color = const Color(0x61F2B866));
    canvas.drawCircle(
      right,
      7.5,
      Paint()
        ..color = const Color(0xFFC98728)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.9,
    );
  }

  @override
  bool shouldRepaint(_GuidedExerciseIconPainter old) => old.guide != guide;
}
