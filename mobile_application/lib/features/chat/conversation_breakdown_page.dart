import 'package:flutter/material.dart';

import '../../core/theme/typography.dart';
import '../../core/constants/moods.dart';
import '../../core/models/chat_conversation_record.dart';
import '../../core/models/face_now.dart';
import '../../core/models/memory_moment.dart';
import '../../core/models/safety_assessment.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/page_back_button.dart';
import '../../domain/chat/conversation_breakdown.dart';
import '../../domain/insights/review_statistics.dart';
import '../checkin/check_in_mode_page.dart';
import '../camera/face_hint.dart';
import '../consent/emotion_consent_sheets.dart';
import '../insights/mood_tab.dart' show moodColors;
import '../journal/emotion_reading_card.dart' show EmotionReadingCard;
import '../journal/reading_status.dart' show explainNoReading;
import '../profile/profile_controller.dart';
import '../safety/safety_controller.dart';
import '../safety/support_resources_page.dart';
import 'chat_controller.dart';
import 'shift_review_list.dart';

/// How one conversation felt, drawn only from the readings kept on the person's own messages: the
/// overall mood, how it moved, which moments shifted it, what came up again and again, and what was
/// kept. Every sentence is hedged: these are guesses from words and voice, not a verdict.
class ConversationBreakdownPage extends StatelessWidget {
  const ConversationBreakdownPage({
    required this.chatController,
    required this.conversationId,
    required this.safetyController,
    this.profileController,
    this.keptMoments,
    super.key,
  });

  final ChatController chatController;
  final String conversationId;
  final SafetyController safetyController;
  final ProfileController? profileController;

  /// The moments the person chose to keep (confirmed). Those that came from this conversation are shown.
  final List<MemoryMoment> Function()? keptMoments;

  static const _soft = Color(0xFF8A7A61);

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return Scaffold(
      backgroundColor: colors.subtleSurface,
      appBar: AppBar(
        leadingWidth: 60,
        leading: const Padding(
          padding: EdgeInsets.only(left: 16),
          child: PageBackButton(),
        ),
        backgroundColor: colors.subtleSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: colors.ink,
        title: const Text(
          'How this felt',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        actions: [
          IconButton(
            tooltip: 'Support',
            key: const ValueKey('breakdown-support'),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SupportResourcesPage(
                  safetyController: safetyController,
                  profileController: profileController,
                  assessment: const SafetyAssessment.clear(),
                ),
              ),
            ),
            icon: const Icon(Icons.health_and_safety_outlined),
            color: colors.ink,
          ),
        ],
      ),
      body: AnimatedBuilder(
        animation: chatController,
        builder: (context, _) {
          final conv = chatController.conversationById(conversationId);
          if (conv == null) {
            return const Center(
              child: Text('This conversation is no longer here.'),
            );
          }
          final breakdown = ConversationBreakdown.from(conv);
          return Center(
            child: ListView(
              key: const ValueKey('breakdown-list'),
              // Same 22px inset as the main pages, so cards line up app-wide.
              padding: const EdgeInsets.fromLTRB(22, 4, 22, 32),
              children: [
                Text(
                  conv.title,
                  style: TextStyle(
                    fontFamily: solaceDisplayFamily,
                    fontSize: 27,
                    fontWeight: FontWeight.w500,
                    color: colors.ink,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${conv.dateStr} · ${breakdown.userMessages} ${breakdown.userMessages == 1 ? 'message' : 'messages'} from you',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: colors.mutedInk,
                  ),
                ),
                const SizedBox(height: 14),
                if (breakdown.unreadMessages > 0)
                  _UnreadBanner(
                    chatController: chatController,
                    conversationId: conversationId,
                    count: breakdown.unreadMessages,
                  ),
                if (!breakdown.hasReadings)
                  const _Card(
                    key: ValueKey('breakdown-empty'),
                    child: Text(
                      'Mood and energy appear after the first reading.',
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.5,
                        fontWeight: FontWeight.w600,
                        color: _soft,
                      ),
                    ),
                  )
                else ...[
                  _Overview(breakdown: breakdown),
                  if (breakdown.points.length > 1)
                    _TrendCard(breakdown: breakdown),
                  if (conv.hasSummary || breakdown.keywords.isNotEmpty)
                    _TalkedAboutCard(conversation: conv, breakdown: breakdown),
                  if (breakdown.shifts.isNotEmpty) ...[
                    _ShiftsCard(
                      shifts: breakdown.shifts,
                      reviews: conv.shiftReviews,
                      onSaveReview: (review) =>
                          chatController.saveShiftReview(conv.id, review),
                    ),
                  ],
                  if (breakdown.notes.isNotEmpty || breakdown.shifts.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Material(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(20),
                        clipBehavior: Clip.antiAlias,
                        child: ExpansionTile(
                          key: const PageStorageKey('breakdown-details'),
                          shape: const Border(),
                          collapsedShape: const Border(),
                          title: const Text(
                            'More details',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          childrenPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                          ),
                          children: [
                            if (breakdown.notes.isNotEmpty)
                              _NoticingCard(notes: breakdown.notes),
                            if (breakdown.shifts.isNotEmpty)
                              _TrajectoryAgreementCard(conversation: conv),
                          ],
                        ),
                      ),
                    ),

                  if (breakdown.points.any(
                    (p) => p.reading.faceClasses != null,
                  ))
                    _LooksCard(
                      points: [
                        for (final p in breakdown.points)
                          if (p.reading.faceClasses != null) p,
                      ],
                    ),
                ],
                _KeptCard(
                  conversation: conv,
                  kept: keptMoments?.call() ?? const [],
                ),
                const SizedBox(height: 6),
                const Text(
                  'These estimates can be wrong. Only you know how you felt.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.4,
                    fontWeight: FontWeight.w600,
                    color: _soft,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.title, super.key});

  final Widget child;
  final String? title;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      width: double.infinity,
      decoration: BoxDecoration(
        color: SolaceColors.from(context).surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: SolaceColors.from(context).border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null) ...[
            Text(
              title!,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: SolaceColors.from(context).ink,
              ),
            ),
            const SizedBox(height: 10),
          ],
          child,
        ],
      ),
    );
  }
}

class _UnreadBanner extends StatefulWidget {
  const _UnreadBanner({
    required this.chatController,
    required this.conversationId,
    required this.count,
  });

  final ChatController chatController;
  final String conversationId;
  final int count;

  @override
  State<_UnreadBanner> createState() => _UnreadBannerState();
}

class _UnreadBannerState extends State<_UnreadBanner> {
  bool _busy = false;
  int _done = 0;

  Future<void> _read() async {
    final consent = CheckInModePage.consent;
    if (consent != null && !await askEmotionConsent(context, consent)) return;
    if (!mounted) return;
    setState(() {
      _busy = true;
      _done = 0;
    });
    final total = widget.count;
    final read = await widget.chatController.readUnreadMessages(
      widget.conversationId,
      onProgress: (done, _) {
        if (mounted) setState(() => _done = done);
      },
    );
    final why = read == 0
        ? await explainNoReading()
        : null; // what is actually in the way, not a guess
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            read == total
                ? 'Read $read ${read == 1 ? 'message' : 'messages'}.'
                : read == 0
                ? why!
                : 'Read $read of $total. The remaining messages can be retried later.',
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('breakdown-unread'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF6E2),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFF6E4C8)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _busy
                  ? 'Reading… $_done of ${widget.count}'
                  : '${widget.count} ${widget.count == 1 ? 'message hasn\'t' : 'messages haven\'t'} been read yet.',
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                color: Color(0xFF3A3125),
              ),
            ),
          ),
          TextButton(
            key: const ValueKey('breakdown-read'),
            onPressed: _busy ? null : _read,
            child: const Text('Read them'),
          ),
        ],
      ),
    );
  }
}

Color _colorOf(String word) =>
    moodColors[Moods.values.firstWhere(
      (m) => Moods.display(m) == word,
      orElse: () => 'Quiet',
    )] ??
    const Color(0xFFFFB534);

class _Overview extends StatelessWidget {
  const _Overview({required this.breakdown});

  final ConversationBreakdown breakdown;

  @override
  Widget build(BuildContext context) {
    final word = breakdown.dominantWord!;
    final total = breakdown.points.length;
    final counts = breakdown.moodCounts;
    final share = (counts[word] ?? 0) / total;
    final lead = share >= 0.6 ? 'Mostly' : 'Leaning';
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: _colorOf(word),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '$lead ${word.toLowerCase()}',
                  key: const ValueKey('breakdown-dominant'),
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF3A3125),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Based on $total of ${breakdown.userMessages} messages',
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: Color(0xFF8A7A61),
            ),
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Row(
              children: [
                for (final w in ConversationBreakdown.moodOrder)
                  if ((counts[w] ?? 0) > 0)
                    Expanded(
                      flex: counts[w]!,
                      child: Container(height: 12, color: _colorOf(w)),
                    ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              for (final w in ConversationBreakdown.moodOrder)
                if ((counts[w] ?? 0) > 0)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: _colorOf(w),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '$w ${counts[w]}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF8A7A61),
                        ),
                      ),
                    ],
                  ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TrendCard extends StatefulWidget {
  const _TrendCard({required this.breakdown});

  final ConversationBreakdown breakdown;

  @override
  State<_TrendCard> createState() => _TrendCardState();
}

class _TrendCardState extends State<_TrendCard> {
  static const _maxPoints = 40;
  int? _selected;

  List<ReadMessage> get _points {
    final all = widget.breakdown.points;
    return all.length > _maxPoints ? all.sublist(all.length - _maxPoints) : all;
  }

  @override
  Widget build(BuildContext context) {
    final points = _points;
    final index = (_selected ?? points.length - 1).clamp(0, points.length - 1);
    final p = points[index];
    return _Card(
      title: 'Mood and energy',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Wrap(
            spacing: 14,
            runSpacing: 2,
            children: [
              Text(
                'Lighter ↑  ·  Heavier ↓',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF8A7A61),
                ),
              ),
              Text(
                '— mood   ┄ energy',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF8A7A61),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, box) => GestureDetector(
              key: const ValueKey('breakdown-chart'),
              onTapDown: (d) {
                if (points.length < 2) return;
                final x =
                    (d.localPosition.dx - _TrendPainter.pad) /
                    (box.maxWidth - 2 * _TrendPainter.pad);
                setState(
                  () => _selected = (x * (points.length - 1)).round().clamp(
                    0,
                    points.length - 1,
                  ),
                );
              },
              child: CustomPaint(
                size: Size(box.maxWidth, 150),
                painter: _TrendPainter(points: points, selected: index),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: _colorOf(p.word),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 7),
              Text(
                p.word,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF3A3125),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Reading ${widget.breakdown.points.length - points.length + index + 1} of ${widget.breakdown.points.length}',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF8A7A61),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '“${_snippet(p.message.spokenText)}”',
            key: const ValueKey('breakdown-selected'),
            style: const TextStyle(
              fontSize: 13,
              height: 1.4,
              fontWeight: FontWeight.w600,
              color: Color(0xFF483523),
            ),
          ),
        ],
      ),
    );
  }
}

String _snippet(String text, [int max = 110]) {
  final t = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t.length <= max ? t : '${t.substring(0, max - 1).trimRight()}…';
}

class _TrendPainter extends CustomPainter {
  _TrendPainter({required this.points, required this.selected});

  final List<ReadMessage> points;
  final int selected;
  static const pad = 14.0;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height - 2 * pad;
    double xAt(int i) => points.length == 1
        ? size.width / 2
        : pad + i * (size.width - 2 * pad) / (points.length - 1);
    double yAt(double v) => pad + (1 - (v + 1) / 2) * h;

    final grid = Paint()
      ..color = const Color(0x33B4965A)
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(pad, yAt(0)),
      Offset(size.width - pad, yAt(0)),
      grid,
    );
    final faint = Paint()
      ..color = const Color(0x14B4965A)
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(pad, yAt(0.5)),
      Offset(size.width - pad, yAt(0.5)),
      faint,
    );
    canvas.drawLine(
      Offset(pad, yAt(-0.5)),
      Offset(size.width - pad, yAt(-0.5)),
      faint,
    );

    // energy: a thin dashed line
    final energy = Paint()
      ..color = const Color(0xFF9DB4C8)
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    for (var i = 1; i < points.length; i++) {
      final a = Offset(xAt(i - 1), yAt(points[i - 1].energy));
      final b = Offset(xAt(i), yAt(points[i].energy));
      final dx = b.dx - a.dx, dy = b.dy - a.dy;
      final len = (b - a).distance;
      if (len == 0) continue;
      const dash = 5.0, gap = 4.0;
      for (var d = 0.0; d < len; d += dash + gap) {
        final t0 = d / len, t1 = (d + dash).clamp(0, len) / len;
        canvas.drawLine(
          Offset(a.dx + dx * t0, a.dy + dy * t0),
          Offset(a.dx + dx * t1, a.dy + dy * t1),
          energy,
        );
      }
    }

    // mood: a solid line with a dot per message
    final line = Paint()
      ..color = const Color(0xFF8A6A32)
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final path = Path();
    for (var i = 0; i < points.length; i++) {
      final o = Offset(xAt(i), yAt(points[i].score));
      i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
    }
    canvas.drawPath(path, line);
    for (var i = 0; i < points.length; i++) {
      final o = Offset(xAt(i), yAt(points[i].score));
      final isSel = i == selected;
      canvas.drawCircle(o, isSel ? 8 : 5, Paint()..color = Colors.white);
      canvas.drawCircle(
        o,
        isSel ? 6 : 3.6,
        Paint()..color = _colorOf(points[i].word),
      );
      if (isSel) {
        canvas.drawCircle(
          o,
          9,
          Paint()
            ..color = const Color(0xFF3A3125)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TrendPainter old) =>
      old.points != points || old.selected != selected;
}

class _ShiftsCard extends StatelessWidget {
  const _ShiftsCard({
    required this.shifts,
    required this.reviews,
    required this.onSaveReview,
  });

  final List<MoodShift> shifts;
  final List<TrajectoryShiftReview> reviews;
  final ValueChanged<TrajectoryShiftReview> onSaveReview;

  @override
  Widget build(BuildContext context) {
    return _Card(
      key: const ValueKey('breakdown-shifts'),
      title: 'Moments that moved',
      child: ShiftsReviewList(
        shifts: shifts,
        reviews: reviews,
        onSaveReview: onSaveReview,
      ),
    );
  }
}

class _TrajectoryAgreementCard extends StatelessWidget {
  const _TrajectoryAgreementCard({required this.conversation});

  final ChatConversationRecord conversation;

  @override
  Widget build(BuildContext context) {
    final stats = ReviewStatistics.compute(
      sessions: const [],
      conversations: [conversation],
    ).trajectory;
    final total = stats.shiftsTotal;
    final fit = stats.shiftAgreed;
    final reviewed = stats.shiftReviewed;
    final otherReviewed = (reviewed - fit).clamp(0, total);
    final skipped = stats.shiftSkipped;
    final pending = stats.shiftUnanswered;
    return _Card(
      key: const ValueKey('breakdown-agreement-stats'),
      title: 'Your review coverage',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (total > 0) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: SizedBox(
                height: 8,
                child: Row(
                  children: [
                    if (fit > 0)
                      Expanded(
                        flex: fit,
                        child: Container(color: const Color(0xFF2E9E66)),
                      ),
                    if (otherReviewed > 0)
                      Expanded(
                        flex: otherReviewed,
                        child: Container(color: const Color(0xFFE09F3E)),
                      ),
                    if (skipped > 0)
                      Expanded(
                        flex: skipped,
                        child: Container(color: const Color(0xFFD6CEC2)),
                      ),
                    if (pending > 0)
                      Expanded(
                        flex: pending,
                        child: Container(color: const Color(0xFFEFE8DC)),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          Row(
            children: [
              _CoverageStat(label: 'Detected', value: total),
              const SizedBox(width: 8),
              _CoverageStat(label: 'Reviewed', value: reviewed),
              const SizedBox(width: 8),
              _CoverageStat(
                label: 'Fit',
                value: fit,
                accent: const Color(0xFF2E9E66),
              ),
              const SizedBox(width: 8),
              _CoverageStat(label: 'Pending', value: pending + skipped),
            ],
          ),
          if (stats.reasonProposedTotal > 0) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: const Color(0xFFFDF8F0),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFE8DEC8)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.auto_awesome_outlined,
                    size: 14,
                    color: Color(0xFF8A7A61),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Context guesses: ${stats.reasonAgreed}/${stats.reasonReviewed} fit (${stats.reasonProposedTotal} shown)',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF3A3125),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          const Text(
            'These counts reflect your feedback.',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.35,
              fontWeight: FontWeight.w600,
              color: Color(0xFF8A7A61),
            ),
          ),
        ],
      ),
    );
  }
}

class _CoverageStat extends StatelessWidget {
  const _CoverageStat({required this.label, required this.value, this.accent});

  final String label;
  final int value;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: const Color(0xFFFBF6EE),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFEBE2D2)),
        ),
        child: Column(
          children: [
            Text(
              '$value',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: accent ?? const Color(0xFF3A3125),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF8A7A61),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// How the person's face read, message by message, when the camera was on. Each read message shows a visible face row
/// (its mood word and a small bar) with the caveat that faces are hard to read; the rough numbers stay behind a tap.
/// Every line is hedged.
class _LooksCard extends StatefulWidget {
  const _LooksCard({required this.points});

  final List<ReadMessage> points;

  @override
  State<_LooksCard> createState() => _LooksCardState();
}

class _LooksCardState extends State<_LooksCard> {
  bool _open = false;

  static (String, double) _top(Map<String, double> classes) {
    final best = classes.entries.reduce((a, b) => a.value >= b.value ? a : b);
    return (EmotionReadingCard.plainFeeling(best.key), best.value);
  }

  @override
  Widget build(BuildContext context) {
    const soft = Color(0xFF8A7A61);
    const ink = Color(0xFF3A3125);
    return _Card(
      key: const ValueKey('breakdown-looks'),
      title: 'How you looked',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The face row is visible straight away: it was read, so it is shown, with the caveat beside it.
          for (final p in widget.points)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(
                key: ValueKey('looks-${p.message.id}'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'While you said “${_snippet(p.message.spokenText, 80)}”',
                    style: const TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF6E6252),
                    ),
                  ),
                  const SizedBox(height: 5),
                  FaceMoodRow(
                    face: FaceNow.fromParts(
                      valence: p.reading.faceValenceProbs,
                      arousal: p.reading.faceArousalProbs,
                      classes: p.reading.faceClasses,
                      mood: p.reading.faceMood,
                    ),
                  ),
                ],
              ),
            ),
          const Text(
            'Faces are hard to read and often wrong. Take this lightly.',
            key: ValueKey('looks-warning'),
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              fontWeight: FontWeight.w700,
              color: Color(0xFFB4651F),
            ),
          ),
          const SizedBox(height: 4),
          InkWell(
            key: const ValueKey('looks-toggle'),
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _open
                          ? 'Hide the rough numbers'
                          : 'Show the rough numbers',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: ink,
                      ),
                    ),
                  ),
                  Icon(
                    _open
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 20,
                    color: soft,
                  ),
                ],
              ),
            ),
          ),
          if (_open) ...[
            const SizedBox(height: 6),
            for (final p in widget.points)
              Builder(
                builder: (context) {
                  final (word, share) = _top(p.reading.faceClasses!);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      'Your face looked roughly ${word.toLowerCase()} (${(share * 100).round()}%)',
                      key: ValueKey('looks-numbers-${p.message.id}'),
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: ink,
                      ),
                    ),
                  );
                },
              ),
            const Text(
              'Only you know how you felt.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: soft,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TalkedAboutCard extends StatelessWidget {
  const _TalkedAboutCard({required this.conversation, required this.breakdown});

  final ChatConversationRecord conversation;
  final ConversationBreakdown breakdown;

  @override
  Widget build(BuildContext context) {
    return _Card(
      title: 'What came up',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (conversation.hasSummary)
            Text(
              conversation.summary!.trim(),
              key: const ValueKey('breakdown-summary'),
              style: const TextStyle(
                fontSize: 13.5,
                height: 1.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF483523),
              ),
            ),
          if (breakdown.keywords.isNotEmpty) ...[
            if (conversation.hasSummary) const SizedBox(height: 10),
            Wrap(
              key: const ValueKey('breakdown-keywords'),
              spacing: 7,
              runSpacing: 6,
              children: [
                for (final k in breakdown.keywords)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF1D1),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      k,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF6E4A22),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _NoticingCard extends StatelessWidget {
  const _NoticingCard({required this.notes});

  final List<String> notes;

  @override
  Widget build(BuildContext context) {
    return _Card(
      title: 'Worth noticing',
      child: Column(
        key: const ValueKey('breakdown-notes'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final n in notes)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 6, right: 9),
                    child: Icon(
                      Icons.circle,
                      size: 6,
                      color: Color(0xFFD9A441),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      n,
                      style: const TextStyle(
                        fontSize: 13.5,
                        height: 1.45,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF483523),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _KeptCard extends StatelessWidget {
  const _KeptCard({required this.conversation, required this.kept});

  final ChatConversationRecord conversation;
  final List<MemoryMoment> kept;

  @override
  Widget build(BuildContext context) {
    final ids = {for (final m in conversation.messages) 'chat:${m.id}'};
    final mine = [
      for (final m in kept)
        if (m.isConfirmed && m.sourceRef != null && ids.contains(m.sourceRef))
          m,
    ];
    return _Card(
      title: 'Kept from this conversation',
      child: mine.isEmpty
          ? const Text(
              'No saved moments yet.',
              key: ValueKey('breakdown-kept-empty'),
              style: TextStyle(
                fontSize: 13,
                height: 1.45,
                fontWeight: FontWeight.w600,
                color: Color(0xFF8A7A61),
              ),
            )
          : Column(
              key: const ValueKey('breakdown-kept'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final m in mine)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.bookmark_rounded,
                          size: 16,
                          color: Color(0xFFD9A441),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            m.text,
                            style: const TextStyle(
                              fontSize: 13.5,
                              height: 1.4,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF483523),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}
