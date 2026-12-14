import '../../core/theme/typography.dart';
import 'package:flutter/material.dart';

enum InsightTone {
  mood(0xfffff1cf, 0xff462d1a, 0xfff2bb7f, 0xffdc8859, 0xff995234),
  weeks(0xffeee9ff, 0xff403462, 0xffb6a9dc, 0xff867ab2, 0xff554978),
  helps(0xffeaf5db, 0xff244b39, 0xffa0c7a0, 0xff68a288, 0xff32634e),
  phone(0xffe4f4ff, 0xff203e66, 0xff9ec9e7, 0xff669cc9, 0xff35668f),
  moments(0xff343553, 0xfffff9eb, 0xff7972a9, 0xff504c80, 0xff262842);

  const InsightTone(this.sky, this.ink, this.far, this.middle, this.near);
  final int sky, ink, far, middle, near;
}

/// Keep text outside the painted area so large type can grow vertically.
class InsightBanner extends StatelessWidget {
  const InsightBanner({
    required this.tone,
    required this.label,
    required this.title,
    super.key,
  });
  final InsightTone tone;
  final String label, title;

  @override
  Widget build(BuildContext context) {
    final ink = Color(tone.ink);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: ColoredBox(
          color: Color(tone.sky),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(19, 18, 19, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label.toUpperCase(),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.1,
                        color: ink,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      title,
                      style: TextStyle(
                        fontFamily: solaceDisplayFamily,
                        fontSize: 25,
                        height: 1.18,
                        color: ink,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 62,
                child: CustomPaint(painter: _Landscape(tone)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Landscape extends CustomPainter {
  const _Landscape(this.tone);
  final InsightTone tone;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xfffff4cc);
    final x = size.width * .77;
    final center = Offset(x, 29);
    if (tone == InsightTone.moments) {
      for (var j = 0; j < 26; j++) {
        final star = Offset((j * 137.0 + 7) % size.width, (j * j + 5.0) % 33);
        if ((star - center).distance > 24) {
          canvas.drawCircle(star, .7 + j % 3 * .42, paint);
        }
      }
      canvas.drawCircle(center, 17, paint);
      canvas.drawCircle(
        center + const Offset(7, -6),
        16,
        paint..color = Color(tone.sky),
      );
    } else {
      canvas.drawCircle(center, 24, paint);
      canvas.save();
      canvas.translate(x - 82, 12);
      canvas.drawPath(
        Path()
          ..moveTo(0, 0)
          ..quadraticBezierTo(6, 0, 9, 5)
          ..quadraticBezierTo(13, -1, 19, 0)
          ..moveTo(24, -7)
          ..quadraticBezierTo(28, -7, 31, -3)
          ..quadraticBezierTo(34, -8, 38, -7),
        Paint()
          ..color = Color(tone.ink)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
      canvas.restore();
    }
    canvas.save();
    canvas.scale(size.width / 360, 1);
    void hill(Path path, int color) => canvas.drawPath(
      path
        ..lineTo(360, 62)
        ..lineTo(0, 62)
        ..close(),
      paint..color = Color(color),
    );
    hill(
      Path()
        ..moveTo(0, 40)
        ..quadraticBezierTo(66, 2, 154, 38)
        ..quadraticBezierTo(242, 74, 360, 16),
      tone.far,
    );
    hill(
      Path()
        ..moveTo(0, 22)
        ..quadraticBezierTo(50, 15, 145, 45)
        ..quadraticBezierTo(240, 75, 360, 28),
      tone.middle,
    );
    hill(
      Path()
        ..moveTo(0, 36)
        ..quadraticBezierTo(87, 68, 206, 47)
        ..quadraticBezierTo(325, 26, 360, 42),
      tone.near,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Landscape oldDelegate) => oldDelegate.tone != tone;
}
