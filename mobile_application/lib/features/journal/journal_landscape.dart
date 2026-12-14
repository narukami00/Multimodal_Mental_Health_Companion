import 'package:flutter/material.dart';

/// Fixed local clock bands keep a saved entry independent of today's weather,
/// location, and the time the journal is reopened.
enum JournalScene {
  dawn(89, 65, 23, [
    0xb3acd9,
    0xffceb2,
    0xfff2bd,
    0xdf9f99,
    0xaa8295,
    0x655e78,
  ]),
  morning(136, 38, 23, [
    0x92cde0,
    0xfff2ce,
    0xffce62,
    0xacc8b4,
    0x76a29a,
    0x386966,
  ]),
  midday(194, 26, 17, [
    0x68bbdc,
    0xe2f5ee,
    0xfff4bf,
    0x8fbec2,
    0x55979a,
    0x296666,
  ]),
  afternoon(233, 36, 23, [
    0xa5ced8,
    0xffe3a8,
    0xffda77,
    0xc1b982,
    0x899b70,
    0x506854,
  ]),
  sunset(248, 54, 32, [
    0xf7c6af,
    0xffe2af,
    0xffb534,
    0xf5b18a,
    0xbb8876,
    0x6c7163,
  ]),
  evening(280, 35, 15, [
    0x443f82,
    0xffa483,
    0xfff1cd,
    0x9c7193,
    0x5d527f,
    0x343553,
  ]),
  deepNight(108, 32, 15, [
    0x101837,
    0x485587,
    0xfff3d4,
    0x434e77,
    0x273559,
    0x131f3b,
  ]);

  const JournalScene(this.x, this.y, this.radius, this._rgb);
  final double x, y, radius;
  final List<int> _rgb;
  Color color(int index) => Color(0xff000000 | _rgb[index]);

  static JournalScene at(DateTime recorded) =>
      switch (recorded.toLocal().hour) {
        < 5 => deepNight,
        < 7 => dawn,
        < 11 => morning,
        < 14 => midday,
        < 17 => afternoon,
        < 19 => sunset,
        < 22 => evening,
        _ => deepNight,
      };
}

class JournalLandscape extends StatelessWidget {
  const JournalLandscape({required this.scene, super.key});
  final JournalScene scene;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 370 / 99,
    child: CustomPaint(painter: _Hills(scene)),
  );
}

class _Hills extends CustomPainter {
  const _Hills(this.scene);
  final JournalScene scene;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 370, size.height / 99);
    canvas.clipPath(
      Path()
        ..moveTo(0, 0)
        ..lineTo(370, 0)
        ..lineTo(370, 81)
        ..quadraticBezierTo(130, 112, 0, 75)
        ..close(),
    );
    const bounds = Rect.fromLTWH(0, 0, 370, 99);
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [scene.color(0), scene.color(1)],
          stops: const [0, .88],
        ).createShader(bounds),
    );
    final night =
        scene == JournalScene.evening || scene == JournalScene.deepNight;
    final center = Offset(scene.x, scene.y);
    final light = scene.color(2);
    final paint = Paint()..color = light.withValues(alpha: .12);
    canvas.drawCircle(center, night ? 23 : 41, paint);
    paint.color = light;
    if (night) {
      final count = scene == JournalScene.deepNight ? 39 : 12;
      for (var j = 0; j < count; j++) {
        final star = Offset(
          ((j * 137 + 25) % 370).toDouble(),
          ((j * j * 13 + 7 * j + 11) % 56 + 4).toDouble(),
        );
        if ((star - center).distance < 26) continue;
        paint.color = light.withValues(alpha: .5 + j % 3 * .2);
        if (j % 7 == 0) {
          canvas.save();
          canvas.translate(star.dx, star.dy);
          canvas.drawPath(
            Path()
              ..moveTo(0, -4)
              ..lineTo(1, -1)
              ..lineTo(3, 0)
              ..lineTo(1, 1)
              ..lineTo(0, 4)
              ..lineTo(-1, 1)
              ..lineTo(-3, 0)
              ..lineTo(-1, -1)
              ..close(),
            paint,
          );
          canvas.restore();
        } else {
          canvas.drawCircle(star, .45 + j % 4 * .22, paint);
        }
      }
      canvas.drawPath(
        Path.combine(
          PathOperation.difference,
          Path()
            ..addOval(Rect.fromCircle(center: center, radius: scene.radius)),
          Path()..addOval(
            Rect.fromCircle(center: center + const Offset(7, -6), radius: 14),
          ),
        ),
        paint..color = light,
      );
    } else {
      canvas.drawCircle(center, scene.radius, paint);
      canvas.save();
      if (scene == JournalScene.morning) canvas.translate(182, 0);
      canvas.drawPath(
        Path()
          ..moveTo(12, 37)
          ..quadraticBezierTo(24, 29, 36, 31)
          ..quadraticBezierTo(50, 13, 68, 28)
          ..quadraticBezierTo(82, 25, 96, 37)
          ..close()
          ..moveTo(102, 17)
          ..quadraticBezierTo(119, 6, 133, 14)
          ..lineTo(155, 17)
          ..close(),
        paint..color = const Color(0x89ffffff),
      );
      canvas.restore();
      canvas.save();
      canvas.translate(scene.x < 150 ? 95 : -22, 4);
      canvas.drawPath(
        Path()
          ..moveTo(121, 28)
          ..quadraticBezierTo(127, 28, 130, 33)
          ..quadraticBezierTo(133, 27, 140, 27)
          ..moveTo(149, 18)
          ..quadraticBezierTo(153, 18, 156, 22)
          ..quadraticBezierTo(158, 17, 163, 17),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = const Color(0xff544d48),
      );
      canvas.restore();
    }

    void hill(Path path, int color) {
      canvas.drawPath(
        path
          ..lineTo(370, 99)
          ..lineTo(0, 99)
          ..close(),
        paint..color = scene.color(color),
      );
    }

    hill(
      Path()
        ..moveTo(0, 64)
        ..quadraticBezierTo(70, 20, 156, 61)
        ..quadraticBezierTo(242, 102, 370, 39),
      3,
    );
    hill(
      Path()
        ..moveTo(0, 45)
        ..quadraticBezierTo(65, 48, 119, 75)
        ..quadraticBezierTo(173, 102, 290, 68)
        ..quadraticBezierTo(407, 34, 370, 54),
      4,
    );
    if (night) {
      for (final window in const [
        Offset(267, 74),
        Offset(273, 72),
        Offset(291, 70),
        Offset(302, 66),
        Offset(306, 67),
        Offset(43, 61),
        Offset(52, 63),
      ]) {
        canvas.drawCircle(window, 1.35, paint..color = const Color(0xffffda93));
      }
    }
    hill(
      Path()
        ..moveTo(0, 59)
        ..quadraticBezierTo(68, 74, 138, 87)
        ..quadraticBezierTo(208, 100, 370, 67),
      5,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Hills oldDelegate) => oldDelegate.scene != scene;
}
