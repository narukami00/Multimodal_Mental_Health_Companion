import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/theme/typography.dart';
import '../../core/theme/solace_palette.dart';

bool get _isTestEnvironment {
  try {
    return !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
  } catch (_) {
    return false;
  }
}

/// Whether the journaling pages should hold still: the person asked their phone for less motion, or this is
/// a test (a loop never settles).
bool journalMotionOff(BuildContext context) =>
    _isTestEnvironment ||
    (MediaQuery.maybeOf(context)?.disableAnimations ?? false);

const journalInk = Color(0xFF3A3125);
const journalSoft = Color(0xFF8A7A61);

/// The warm colours behind a journaling page. Each way of journaling has its own mood, but they belong together.
enum JournalTint {
  text(Color(0xFFFFB534), Color(0xFFFF7F50), [
    Color(0xFFFDF8EC),
    Color(0xFFFBF3E4),
    Color(0xFFFBEFE3),
  ]),
  voice(Color(0xFFFF9A6A), Color(0xFFF08FA0), [
    Color(0xFFFFF6EE),
    Color(0xFFFFEDE2),
    Color(0xFFFCE5E3),
  ]),
  video(Color(0xFFFFB86B), Color(0xFFB79AD6), [
    Color(0xFFFFF7EA),
    Color(0xFFFDF0E6),
    Color(0xFFF4EAF2),
  ]);

  const JournalTint(this.glowA, this.glowB, this.base);

  final Color glowA;
  final Color glowB;
  final List<Color> base;
}

/// A soft gradient with two slow, drifting glows and a few specks of light. It only moves when motion is on.
class JournalBackdrop extends StatefulWidget {
  const JournalBackdrop({required this.tint, required this.child, super.key});

  final JournalTint tint;
  final Widget child;

  @override
  State<JournalBackdrop> createState() => _JournalBackdropState();
}

class _JournalBackdropState extends State<JournalBackdrop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 28),
  );
  bool _running = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final off = journalMotionOff(context);
    if (!off && !_running) {
      _loop.repeat();
      _running = true;
    } else if (off && _running) {
      _loop.stop();
      _running = false;
    }
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    final tint = widget.tint;
    final baseColors = colors.isTwilight
        ? const [Color(0xFFEEEBF8), Color(0xFFE8E3F6), Color(0xFFEBE5F7)]
        : tint.base;
    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: baseColors,
            ),
          ),
        ),
        RepaintBoundary(
          child: AnimatedBuilder(
            animation: _loop,
            builder: (context, _) =>
                CustomPaint(painter: _BackdropPainter(tint, _loop.value)),
          ),
        ),
        widget.child,
      ],
    );
  }
}

class _BackdropPainter extends CustomPainter {
  _BackdropPainter(this.tint, this.t);

  final JournalTint tint;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    double s(double x) => math.sin(x * 2 * math.pi);
    void glow(Offset c, double r, Color color) {
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = RadialGradient(
            colors: [color, color.withValues(alpha: 0)],
          ).createShader(Rect.fromCircle(center: c, radius: r)),
      );
    }

    glow(
      Offset(w * (0.95 + 0.05 * s(t)), h * (0.02 + 0.03 * s(t + 0.25))),
      190,
      tint.glowA.withValues(alpha: 0.32),
    );
    glow(
      Offset(w * (0.04 + 0.05 * s(t + 0.5)), h * (0.98 + 0.03 * s(t + 0.75))),
      210,
      tint.glowB.withValues(alpha: 0.26),
    );
    glow(
      Offset(w * (0.55 + 0.08 * s(t + 0.1)), h * (0.42 + 0.05 * s(t + 0.6))),
      150,
      tint.glowA.withValues(alpha: 0.10),
    );

    // A few specks of light, rising very slowly.
    final r = math.Random(5);
    for (var i = 0; i < 14; i++) {
      final x = r.nextDouble() * w;
      final p = (t * 0.8 + r.nextDouble()) % 1.0;
      final y = h * (1.02 - p * 1.04);
      canvas.drawCircle(
        Offset(x + 8 * s(p + i * 0.13), y),
        1.4 + r.nextDouble() * 1.2,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.6 * math.sin(p * math.pi)),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _BackdropPainter old) =>
      old.t != t || old.tint != tint;
}

/// Sentence starters for the text page: tapping one begins the entry, which is often the hardest part.
List<String> sentenceStarters(int hour) {
  final lead = hour < 12
      ? 'Today I hope…'
      : hour < 18
      ? 'So far today…'
      : 'Today, I…';
  return [
    lead,
    'Right now I feel…',
    'Something that stayed with me…',
    "I'm grateful for…",
    'What I need most is…',
    'One small win…',
  ];
}

/// What the voice and video pages gently suggest talking about before the person begins.
const talkPrompts = [
  "What's one thing that stayed with you today?",
  'What are you carrying right now?',
  'What made you smile, even a little?',
  'What would make tomorrow feel lighter?',
  'What do you want to let go of?',
  'Who or what are you glad you have?',
];

/// A short encouraging line for a recording that is going on. Never urgent: it never hurries the person up
/// and never says how long is long enough.
String encouragement({required int seconds, required bool faceTrouble}) {
  if (faceTrouble) {
    return "Can't see your face clearly. Move a little closer to the light.";
  }
  if (seconds < 12) return "I'm listening. Take your time.";
  if (seconds < 45) return "You're doing really well.";
  if (seconds < 100) return 'Say as much or as little as you like.';
  if (seconds < 150) return 'Whenever you feel done, tap stop.';
  return "That's a lot to hold. Wrap up whenever you're ready.";
}

/// Pick once when the recording prompt appears and keep it stable on rebuild.
class TalkPromptLine extends StatefulWidget {
  const TalkPromptLine({super.key});
  @override
  State<TalkPromptLine> createState() => _TalkPromptLineState();
}

class _TalkPromptLineState extends State<TalkPromptLine> {
  final _prompt = talkPrompts[math.Random().nextInt(talkPrompts.length)];

  @override
  Widget build(BuildContext context) => Text(
    _prompt,
    textAlign: TextAlign.center,
    style: TextStyle(
      fontFamily: solaceDisplayFamily,
      fontSize: 21,
      height: 1.3,
      color: SolaceColors.from(context).ink,
    ),
  );
}

/// The voice stage: a warm orb that breathes while idle and swells and ripples with the voice while recording.
class VoiceOrb extends StatefulWidget {
  const VoiceOrb({required this.recording, required this.level, super.key});

  final bool recording;

  /// 0 to 1, how loud the voice is right now.
  final double level;

  @override
  State<VoiceOrb> createState() => _VoiceOrbState();
}

class _VoiceOrbState extends State<VoiceOrb>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 6),
  );
  bool _running = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final off = journalMotionOff(context);
    if (!off && !_running) {
      _loop.repeat();
      _running = true;
    } else if (off && _running) {
      _loop.stop();
      _running = false;
    }
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 216,
      height: 216,
      child: Stack(
        alignment: Alignment.center,
        children: [
          RepaintBoundary(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(
                end: journalMotionOff(context) ? 0.0 : widget.level,
              ),
              duration: const Duration(milliseconds: 140),
              builder: (context, level, _) => AnimatedBuilder(
                animation: _loop,
                builder: (context, _) => CustomPaint(
                  size: const Size(216, 216),
                  painter: _OrbPainter(
                    recording: widget.recording,
                    level: level,
                    t: _loop.value,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OrbPainter extends CustomPainter {
  _OrbPainter({required this.recording, required this.level, required this.t});

  final bool recording;
  final double level;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    double s(double x) => math.sin(x * 2 * math.pi);
    final core = 62 + (recording ? 16 * level : 4 * s(t));
    final hot = recording ? const Color(0xFFFF8A5C) : const Color(0xFFFFC16B);
    const warm = Color(0xFFFFB534);

    // Ripples going outwards, faster and stronger when recording.
    final rings = recording ? 4 : 3;
    for (var i = 0; i < rings; i++) {
      final p = (t * (recording ? 1.0 : 0.5) + i / rings) % 1.0;
      final r = core + 8 + p * 29;
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = hot.withValues(alpha: (recording ? 0.34 : 0.22) * (1 - p)),
      );
    }

    // The glow.
    canvas.drawCircle(
      c,
      core * 1.9,
      Paint()
        ..shader = RadialGradient(
          colors: [hot.withValues(alpha: 0.42), hot.withValues(alpha: 0)],
        ).createShader(Rect.fromCircle(center: c, radius: core * 1.9)),
    );

    // The orb.
    canvas.drawCircle(
      c,
      core,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.3, -0.35),
          colors: [const Color(0xFFFFE7B8), hot, warm],
        ).createShader(Rect.fromCircle(center: c, radius: core)),
    );
    canvas.drawCircle(
      c + Offset(-core * 0.3, -core * 0.38),
      core * 0.22,
      Paint()..color = Colors.white.withValues(alpha: 0.28),
    );

    // Sparks orbiting slowly.
    for (var i = 0; i < 6; i++) {
      final a = (i / 6 + t * (recording ? 0.6 : 0.25)) * 2 * math.pi;
      final r = core + 34 + 6 * s(t * 2 + i * 0.3);
      canvas.drawCircle(
        c + Offset(math.cos(a) * r, math.sin(a) * r),
        2.2,
        Paint()..color = Colors.white.withValues(alpha: 0.7),
      );
    }
    const heights = [6, 12, 8, 17, 10, 22, 14, 9, 16, 10, 5];
    final bar = Paint()
      ..color = journalInk
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < heights.length; i++) {
      final x = c.dx + (i - 5) * 8;
      final h =
          heights[i] *
          (recording ? 0.65 + level * (.8 + .45 * s(t * 3 + i * .17)) : 1.0);
      canvas.drawLine(Offset(x, c.dy - h), Offset(x, c.dy + h), bar);
    }
  }

  @override
  bool shouldRepaint(covariant _OrbPainter old) =>
      old.t != t || old.level != level || old.recording != recording;
}

/// Three dots that rise and fall in turn, for a short wait.
class SoftDots extends StatefulWidget {
  const SoftDots({super.key});

  @override
  State<SoftDots> createState() => _SoftDotsState();
}

class _SoftDotsState extends State<SoftDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );
  bool _running = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!journalMotionOff(context) && !_running) {
      _loop.repeat();
      _running = true;
    }
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _loop,
      builder: (context, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5),
              child: Transform.translate(
                offset: Offset(
                  0,
                  -7 *
                      math.max(
                        0,
                        math.sin((_loop.value - i * 0.16) * 2 * math.pi),
                      ),
                ),
                child: Container(
                  width: 11,
                  height: 11,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Color(0xFFFFB534),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A choice for this entry only. Never writes to the global consent store.
class PrivateJournalSwitch extends StatelessWidget {
  const PrivateJournalSwitch({
    required this.value,
    required this.onChanged,
    this.video = false,
    super.key,
  });
  final bool value;
  final bool video;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return SwitchListTile.adaptive(
      key: const ValueKey('private-journal'),
      contentPadding: EdgeInsets.zero,
      secondary: Icon(
        value ? Icons.lock_rounded : Icons.lock_outline_rounded,
        color: colors.ink,
        size: 20,
      ),
      title: Text(
        'Private journal',
        style: TextStyle(
          color: colors.ink,
          fontSize: 15,
          fontWeight: FontWeight.w700,
        ),
      ),
      subtitle: value
          ? Text(
              video
                  ? 'Camera preview only. Local transcript, no analysis or backup.'
                  : 'Only on this device. No emotion analysis or backup.',
              style: TextStyle(color: colors.mutedInk, fontSize: 12),
            )
          : null,
      value: value,
      onChanged: onChanged,
    );
  }
}
