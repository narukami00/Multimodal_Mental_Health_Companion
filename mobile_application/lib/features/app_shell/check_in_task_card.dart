import '../../core/theme/typography.dart';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../forest/forest_card_scene.dart';

bool get _isTestEnvironment {
  try {
    return !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
  } catch (_) {
    return false;
  }
}

/// The day's task, as offered inside the check-in card.
class TaskOffer {
  const TaskOffer({
    required this.eyebrow,
    required this.title,
    required this.description,
    this.acceptLabel = "I'll try it",
    this.declineLabel = 'Not now',
  });

  final String eyebrow;
  final String title;
  final String description;
  final String acceptLabel;
  final String declineLabel;
}

/// One card holding both the daily check-in and the day's task.
///
/// They belong together: the task is a follow-on from reflecting, not a separate
/// demand, and two stacked cards made it look like two things to do. When the
/// task is declined it wipes away and the card closes up to just the check-in,
/// so declining costs the user a card's worth of attention and nothing else.
class CheckInTaskCard extends StatefulWidget {
  const CheckInTaskCard({
    required this.headline,
    required this.subtitle,
    required this.ctaLabel,
    this.eyebrow,
    this.onCta,
    this.task,
    this.active = true,
    this.onTaskAccept,
    this.onTaskOpen,
    this.onTaskDecline,
    this.forest,
    this.journalFollowUp = false,
    super.key,
  });

  /// With it, the panel shows the growing tree instead of the spinning sun.
  final ForestCardData? forest;
  final bool journalFollowUp;

  final String? eyebrow;
  final String headline;
  final String subtitle;
  final String ctaLabel;
  final VoidCallback? onCta;

  final TaskOffer? task;
  final bool active;
  final AsyncCallback? onTaskAccept;
  final VoidCallback? onTaskOpen;

  /// Removing the task from the controller drives the collapse.
  final AsyncCallback? onTaskDecline;

  @override
  State<CheckInTaskCard> createState() => _CheckInTaskCardState();
}

class _CheckInTaskCardState extends State<CheckInTaskCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _reveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
    reverseDuration: const Duration(milliseconds: 260),
  );
  TaskOffer? _shown;
  bool _busy = false;
  bool _current = false;
  bool _reduce = false;
  bool _initial = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current = ModalRoute.isCurrentOf(context) ?? true;
    _reduce = MediaQuery.disableAnimationsOf(context);
    _sync();
    _initial = false;
  }

  @override
  void didUpdateWidget(CheckInTaskCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  // Only absence closes the panel. An offer and its accepted state can
  // legitimately share a title. Keep the old content just for the exit.
  void _sync() {
    final task = widget.task;
    if (task == null) {
      if (_reduce || !widget.active || !_current || _reveal.isDismissed) {
        _reveal.value = 0;
        _shown = null;
      } else if (_reveal.status != AnimationStatus.reverse) {
        _reveal.reverse();
      }
      return;
    }
    _shown = task;
    if (!widget.active || !_current) return;
    if (_initial || _reduce) {
      _reveal.value = 1;
    } else if (!_reveal.isCompleted &&
        _reveal.status != AnimationStatus.forward) {
      _reveal.forward();
    }
  }

  Future<void> _perform(AsyncCallback action) async {
    if (_busy || widget.task == null) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _reveal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final task = _shown;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        color: const Color(0xFFFFFDF8),
        border: Border.all(color: const Color(0x144A3728)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14120C04),
            blurRadius: 18,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(26),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildCheckIn(context),
            if (task != null)
              AnimatedBuilder(
                animation: _reveal,
                child: GestureDetector(
                  onTap: widget.onTaskOpen,
                  behavior: HitTestBehavior.opaque,
                  child: _buildTask(context, task),
                ),
                builder: (context, child) {
                  if (_reveal.isDismissed) return const SizedBox.shrink();
                  final t = Curves.easeInOutCubic.transform(_reveal.value);
                  final disabled =
                      _busy || widget.task == null || !_reveal.isCompleted;
                  return IgnorePointer(
                    ignoring: disabled,
                    child: ExcludeSemantics(
                      excluding: disabled,
                      child: ClipRect(
                        child: Align(
                          alignment: Alignment.topCenter,
                          heightFactor: t,
                          child: Opacity(
                            key: const ValueKey('task-reveal'),
                            opacity: t,
                            child: child,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCheckIn(BuildContext context) {
    return _CheckInPanel(
      eyebrow: widget.eyebrow,
      headline: widget.headline,
      subtitle: widget.subtitle,
      ctaLabel: widget.ctaLabel,
      onCta: widget.onCta,
      forest: widget.forest,
      journalFollowUp: widget.journalFollowUp,
    );
  }

  Widget _buildTask(BuildContext context, TaskOffer task) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 13, 18, 15),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Color(0x144A3728))),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFFF6E4), Color(0xFFFDECCE)],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            task.eyebrow.toUpperCase(),
            style: const TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.4,
              color: Color(0xFF8A5600),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            task.title,
            style: const TextStyle(
              fontSize: 15,
              height: 1.25,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
              color: Color(0xFF4A3728),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            task.description,
            style: const TextStyle(
              fontSize: 12,
              height: 1.4,
              color: Color(0xFF5F4E3A),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              _TaskButton(
                key: const ValueKey('task-accept'),
                label: task.acceptLabel,
                filled: true,
                onPressed: widget.onTaskAccept == null
                    ? null
                    : () => _perform(widget.onTaskAccept!),
              ),
              _TaskButton(
                key: const ValueKey('task-decline'),
                label: task.declineLabel,
                filled: false,
                onPressed: widget.onTaskDecline == null
                    ? null
                    : () => _perform(widget.onTaskDecline!),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TaskButton extends StatelessWidget {
  const _TaskButton({
    required this.label,
    required this.filled,
    required this.onPressed,
    super.key,
  });

  final String label;
  final bool filled;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => filled
      ? FilledButton(onPressed: onPressed, child: Text(label))
      : OutlinedButton(onPressed: onPressed, child: Text(label));
}

/// The check-in half: a saturated orange panel with a slowly sweeping gradient
/// and a rotating sun behind the words.
///
/// This is deliberately the loudest thing on the screen. It is the one action
/// the app wants someone to take, and with everything at equal weight nobody
/// knows where to start.
class _CheckInPanel extends StatefulWidget {
  const _CheckInPanel({
    required this.headline,
    required this.subtitle,
    required this.ctaLabel,
    this.eyebrow,
    this.onCta,
    this.forest,
    required this.journalFollowUp,
  });

  final ForestCardData? forest;
  final bool journalFollowUp;
  final String? eyebrow;
  final String headline;
  final String subtitle;
  final String ctaLabel;
  final VoidCallback? onCta;

  @override
  State<_CheckInPanel> createState() => _CheckInPanelState();
}

class _CheckInPanelState extends State<_CheckInPanel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 14),
  );

  @override
  void initState() {
    super.initState();
    _syncSweep();
  }

  @override
  void didUpdateWidget(_CheckInPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.forest == null) != (widget.forest == null)) _syncSweep();
  }

  /// The orange sweeps only on the original card; with the growing tree the card is still, so nothing runs for nothing.
  void _syncSweep() {
    if (widget.forest == null) {
      if (!_isTestEnvironment && !_sweep.isAnimating) _sweep.repeat();
    } else {
      _sweep.stop();
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  /// The check-in panel with the growing tree: the orange melts into the sky of the hour on the right, the tree stands
  /// level with the button, and the words sit on top. Tapping the tree side opens the forest; the button still checks in.
  Widget _forestPanel(ForestCardData f) {
    final p = f.palette;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: p.left,
          stops: const [0, .55, 1],
        ),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: ForestCardPainter(
                palette: p,
                species: f.species,
                stage: f.stage,
                waterWaiting: f.waterWaiting,
              ),
            ),
          ),
          Positioned.fill(
            child: Align(
              alignment: Alignment.centerRight,
              child: FractionallySizedBox(
                widthFactor: .42,
                heightFactor: 1,
                child: GestureDetector(
                  key: const ValueKey('forest-open'),
                  behavior: HitTestBehavior.opaque,
                  onTap: f.onOpen,
                ),
              ),
            ),
          ),
          // At least the card's usual height, taller when the question needs more lines, so nothing is ever cut off.
          ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: widget.journalFollowUp ? 220 : 244,
            ),
            child: IntrinsicHeight(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.eyebrow != null) ...[
                      Text(
                        widget.eyebrow!.toUpperCase(),
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.3,
                          color: p.text.withValues(alpha: .78),
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Spacer(),
                    ],
                    FractionallySizedBox(
                      widthFactor: .62,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        widget.headline.split(RegExp(r'\s+')).join(' '),
                        style: TextStyle(
                          fontSize: widget.journalFollowUp ? 26 : 23,
                          height: 1.18,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.7,
                          color: p.text,
                          shadows: [
                            Shadow(color: p.textShadow, blurRadius: 10),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Spacer(),
                    _HeroCheckInButton(
                      label: widget.ctaLabel,
                      onPressed: widget.onCta,
                      discColors: p.ctaDisc,
                      pillBottom: p.ctaPillBottom,
                      inkColor: p.ctaInk,
                      shadowColor: p.ctaShadow,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final forest = widget.forest;
    if (forest != null) return _forestPanel(forest);
    return AnimatedBuilder(
      animation: _sweep,
      builder: (context, _) {
        final t = _sweep.value;
        return Container(
          width: double.infinity,
          decoration: BoxDecoration(
            // The gradient rotates through a full turn, so the end of the cycle
            // is the same as the start. Sweeping the begin/end alignment instead
            // reached the end of its travel and snapped back, which read as a
            // visible pop every loop.
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: const [
                Color(0xFFFFC85A),
                Color(0xFFF5A01C),
                Color(0xFFFFB534),
                Color(0xFFF09A18),
              ],
              stops: const [0.0, 0.35, 0.7, 1.0],
              transform: GradientRotation(t * 2 * math.pi),
            ),
          ),
          child: Stack(
            children: [
              Positioned(
                right: -26,
                top: -32,
                child: _Sun(rotation: t * 2 * math.pi, size: 150),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
                child: Column(
                  // Left-aligned, reading left to right, rather than centred:
                  // a centred block reads as a poster, and this is a thing to do.
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.eyebrow != null) ...[
                      Text(
                        widget.eyebrow!.toUpperCase(),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.5,
                          color: const Color(
                            0xFF4A3213,
                          ).withValues(alpha: 0.78),
                        ),
                      ),
                      const SizedBox(height: 9),
                    ],
                    Text(
                      widget.headline,
                      style: const TextStyle(
                        fontFamily: solaceDisplayFamily,
                        // Larger than it was: this question is the focal point of
                        // the page, and at 20 it sat at the same weight as
                        // everything else around it.
                        fontSize: 23,
                        height: 1.18,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.7,
                        color: Color(0xFF3F2A0E),
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      widget.subtitle,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF3F2A0E).withValues(alpha: 0.82),
                      ),
                    ),
                    const SizedBox(height: 18),
                    // Inverted from the panel: a light pill on the orange,
                    // rather than an orange pill on a pale card. It reads as the
                    // one thing to press instead of blending into the page.
                    _HeroCheckInButton(
                      label: widget.ctaLabel,
                      onPressed: widget.onCta,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A slowly rotating sun, sitting behind the check-in copy.
class _Sun extends StatelessWidget {
  const _Sun({required this.rotation, required this.size});

  final double rotation;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Transform.rotate(
      angle: rotation,
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _SunPainter()),
      ),
    );
  }
}

class _SunPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final centre = Offset(size.width / 2, size.height / 2);
    final core = size.width * 0.22;

    canvas.drawCircle(
      centre,
      core,
      Paint()..color = const Color(0xFFFFF3D6).withValues(alpha: 0.34),
    );

    final ray = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = size.width * 0.028
      ..color = const Color(0xFFFFF3D6).withValues(alpha: 0.30);

    for (var i = 0; i < 12; i++) {
      final angle = (i / 12) * 2 * math.pi;
      final long = i.isEven;
      final from = core * (long ? 1.5 : 1.45);
      final to = core * (long ? 2.5 : 2.05);
      canvas.drawLine(
        Offset(
          centre.dx + from * math.cos(angle),
          centre.dy + from * math.sin(angle),
        ),
        Offset(
          centre.dx + to * math.cos(angle),
          centre.dy + to * math.sin(angle),
        ),
        ray,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SunPainter oldDelegate) => false;
}

/// The small orange disc at the head of the check-in button, carrying a tick.
///
/// It echoes the sun already painted on the panel, which gives the button a
/// shape of its own instead of being a label in a box. The tick is drawn rather
/// than set in an icon font, because the Material icon font is not present in
/// this build and every glyph from it renders as a tofu box.
class _TickDisc extends StatelessWidget {
  const _TickDisc({
    this.colors = const [Color(0xFFFFC24F), Color(0xFFEE8B0C)],
    this.shadowColor = const Color(0xFF704004),
  });

  final List<Color> colors;
  final Color shadowColor;

  static const _diameter = 36.0;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: _diameter,
      height: _diameter,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
        boxShadow: [
          BoxShadow(
            color: shadowColor.withValues(alpha: 0.32),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: CustomPaint(painter: _TickPainter()),
    );
  }
}

class _TickPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path()
      ..moveTo(size.width * 0.29, size.height * 0.52)
      ..lineTo(size.width * 0.44, size.height * 0.67)
      ..lineTo(size.width * 0.72, size.height * 0.36);

    canvas.drawPath(path, stroke);
  }

  @override
  bool shouldRepaint(covariant _TickPainter oldDelegate) => false;
}

/// The app's own orange, as a button.
///
/// Dark ink on a bright orange gradient. The brown fill this replaces was never
/// in the palette, and white on amber measures around 2:1, which is unreadable
/// on a low-end panel in daylight.
class _HeroCheckInButton extends StatelessWidget {
  const _HeroCheckInButton({
    required this.label,
    required this.onPressed,
    this.discColors = const [Color(0xFFFFC24F), Color(0xFFEE8B0C)],
    this.pillBottom = const Color(0xFFFFF4E2),
    this.inkColor = const Color(0xFF3F2A0E),
    this.shadowColor = const Color(0xFF704004),
  });

  final String label;
  final VoidCallback? onPressed;
  final List<Color> discColors;
  final Color pillBottom;
  final Color inkColor;
  final Color shadowColor;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(999);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.white, pillBottom],
        ),
        boxShadow: [
          BoxShadow(
            color: shadowColor.withValues(alpha: 0.20),
            blurRadius: 3,
            offset: const Offset(0, 2),
          ),
          BoxShadow(
            color: shadowColor.withValues(alpha: 0.34),
            blurRadius: 22,
            spreadRadius: -4,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          onTap: onPressed,
          borderRadius: radius,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.only(
                left: 7,
                right: 26,
                top: 5,
                bottom: 5,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _TickDisc(colors: discColors, shadowColor: shadowColor),
                  const SizedBox(width: 11),
                  Flexible(
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.1,
                        color: inkColor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
