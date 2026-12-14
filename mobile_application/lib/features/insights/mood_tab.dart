import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/constants/moods.dart';
import '../../core/widgets/detail_disclosure.dart';
import '../../core/theme/solace_palette.dart';

import '../../core/day_key.dart';
import '../../core/models/daily_features.dart';
import '../../core/models/session_input.dart';
import '../../core/models/session_record.dart';
import '../../domain/insights/journal_breakdown.dart';
import '../../domain/insights/mood_insights.dart';
import '../footprint/phone_patterns_controller.dart';
import '../journal/session_detail_page.dart';
import '../sessions/session_controller.dart';
import 'insight_widgets.dart';
import 'journal_breakdown_card.dart';

/// The colour of each mood word. Colour is never the only carrier: every dot
/// has a tooltip with its word, and the legend names them.
const moodColors = {
  'Bright': Color(0xFFFFB534),
  'Steady': Color(0xFF8DBB9A),
  'Quiet': Color(0xFFB4ADD6),
  'Tender': Color(0xFFEBA3A8),
  'Wobbly': Color(0xFFE98B6B),
};

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Mood over time, from how each journal entry read (older entries: the word picked at the time).
class MoodTab extends StatefulWidget {
  const MoodTab({
    required this.sessionController,
    this.phonePatterns,
    this.clock,
    super.key,
  });

  final SessionController sessionController;

  /// Optional: lets the nights-and-moods card use sensed nights.
  final PhonePatternsController? phonePatterns;
  final DateTime Function()? clock;

  @override
  State<MoodTab> createState() => _MoodTabState();
}

class _MoodTabState extends State<MoodTab> {
  List<DailyFeatures> _rows = const [];

  @override
  void initState() {
    super.initState();
    widget.phonePatterns?.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    widget.phonePatterns?.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final patterns = widget.phonePatterns;
    if (patterns == null) return;
    final rows = await patterns.storedDays();
    if (mounted) setState(() => _rows = rows);
  }

  void _openDay(MoodDay day) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      backgroundColor: SolaceColors.from(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (sheetContext) => _DaySheet(
        day: day,
        onOpen: (session) {
          Navigator.of(sheetContext).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => SessionDetailPage(
                session: session,
                onDelete: (s) => widget.sessionController.deleteSession(s.id),
                onReanalyze: widget.sessionController.reanalyze,
                onReview: widget.sessionController.reviewReading,
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.sessionController,
      builder: (context, _) {
        final now = (widget.clock ?? DateTime.now)();
        final sessions = widget.sessionController.sessions;
        final strip = moodStrip(sessions, now);
        final summary = moodStripSummary(strip);
        final breakdown = JournalBreakdown.from(sessions, now);
        final dates = MaterialLocalizations.of(context);
        final topLine =
            '${dates.formatShortMonthDay(strip.first.day)} – ${dates.formatShortMonthDay(strip.last.day)} · ${breakdown.activeDays} ${breakdown.activeDays == 1 ? 'day' : 'days'} with entries';
        final nights = nightsAndMoods(_rows, sessions);
        final throughDay = moodThroughTheDay(sessions);

        if (breakdown.isEmpty) {
          return const InsightEmpty(
            icon: Icons.wb_twilight_rounded,
            title: 'Mood words appear here',
            body:
                'Each check-in with a mood word adds a dot. Patterns show up '
                'after a few days.',
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InsightCard(
              key: const ValueKey('mood-strip'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Last 30 days',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                  ),
                  InsightBody(topLine),
                  const SizedBox(height: 12),
                  _MoodGrid(
                    strip: strip,
                    today: dateOnly(now),
                    onTapDay: _openDay,
                  ),
                  const SizedBox(height: 14),
                  if (summary != null) InsightBody(summary, strong: true),
                  const SizedBox(height: 8),
                  const DetailDisclosure(
                    title: 'What the dots mean',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _Legend(),
                        SizedBox(height: 8),
                        InsightBody(
                          'Split dots show multiple moods. Empty rings have no entry. The dark outline marks today.',
                        ),
                      ],
                    ),
                  ),
                  const InsightBody('Tap a date to see your entries.'),
                ],
              ),
            ),
            const InsightLabel('YOUR JOURNALS'),
            JournalBreakdownCard(
              breakdown: breakdown,
              colorForWord: _colorForWord,
              modeIcon: _modeIcon,
              modeName: _modeName,
            ),
            if (throughDay != null) ...[
              const InsightLabel('THROUGH THE DAY'),
              _ThroughTheDay(data: throughDay),
            ],
            if (nights != null) ...[
              const InsightLabel('NIGHTS AND MOODS'),
              NightsComparison(data: nights),
            ],
          ],
        );
      },
    );
  }
}

class NightsComparison extends StatelessWidget {
  const NightsComparison({required this.data, super.key});
  final NightsAndMoods data;
  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    Widget measure(String title, int low, int n, Color color) {
      final fraction = n == 0 ? 0.0 : low / n;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 12,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  '$low of $n',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 18,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 7),
            LinearProgressIndicator(
              value: fraction,
              color: color,
              backgroundColor: colors.border,
              minHeight: 10,
              borderRadius: BorderRadius.circular(8),
            ),
            const SizedBox(height: 4),
            InsightBody('${(fraction * 100).round()}% of the following days'),
          ],
        ),
      );
    }

    return InsightCard(
      key: const ValueKey('nights-and-moods'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InsightBody(
            '${data.laterNights + data.usualNights} nights with a mood recorded the next day',
          ),
          const SizedBox(height: 10),
          const Text(
            'How often was your mood below neutral the next day?',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          measure(
            'After later nights',
            data.laterNightsLow,
            data.laterNights,
            colors.bannerInk,
          ),
          measure(
            'After other nights',
            data.usualNightsLow,
            data.usualNights,
            const Color(0xff397968),
          ),
          const InsightBody(
            'Later means your phone went quiet at least ${NightsAndMoods.lateThresholdMinutes} minutes later than usual. These counts can’t tell us what caused your mood.',
          ),
          const SizedBox(height: 12),
          const DetailDisclosure(
            title: 'How this is counted',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InsightBody(
                  'Usual is your median phone quiet time. Other nights include earlier nights and those less than ${NightsAndMoods.lateThresholdMinutes} minutes late. Phone activity only estimates sleep.',
                ),
                SizedBox(height: 12),
                InsightBody(
                  'Low and Tense score below Even. With several moods in a day we use the middle score, averaging the middle two for an even count. This doesn’t measure a change from yesterday.',
                ),
                SizedBox(height: 12),
                InsightBody(
                  'Only complete nights with a next-day mood count. We need 14 pairs, with at least four in each group.',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Weeks as rows, Monday to Sunday, today last. Empty days are quiet rings.
class _MoodGrid extends StatelessWidget {
  const _MoodGrid({
    required this.strip,
    required this.today,
    required this.onTapDay,
  });

  final List<MoodDay> strip;
  final DateTime today;
  final ValueChanged<MoodDay> onTapDay;

  @override
  Widget build(BuildContext context) {
    final first = strip.first.day;
    final lead = first.weekday - 1;
    final cells = <MoodDay?>[for (var i = 0; i < lead; i++) null, ...strip];
    while (cells.length % 7 != 0) {
      cells.add(null);
    }
    final rows = cells.length ~/ 7;

    return Column(
      children: [
        Row(
          children: [
            for (final d in _weekdays)
              Expanded(
                child: Center(
                  child: Text(
                    d.substring(0, 1),
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: insightMuted,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        for (var r = 0; r < rows; r++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                for (var c = 0; c < 7; c++)
                  Expanded(
                    child: Center(child: _dot(cells[r * 7 + c], r * 7 + c)),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _dot(MoodDay? day, int index) {
    if (day == null) return const SizedBox(width: 26, height: 26);
    final isToday = day.day == today;
    final words = day.entries.isEmpty ? <String>[] : day.moods;
    final names = {for (final w in words) Moods.display(w)}.join(', ');
    final unread = day.unread.length;
    final unsure = day.unsure.length;
    final hasPrivate = day.privateEntries.isNotEmpty;
    final tappable = hasPrivate || words.isNotEmpty || unread > 0 || unsure > 0;
    final count = words.length + unread + unsure + day.privateEntries.length;
    final label = [
      '${_weekdays[day.day.weekday - 1]} ${day.day.day} ${_months[day.day.month - 1]}',
      if (isToday) 'Today',
      count == 0 ? 'No check-in' : '$count ${count == 1 ? 'entry' : 'entries'}',
      if (names.isNotEmpty) names,
      if (unread > 0) '$unread not read yet',
      if (unsure > 0) '$unsure unsure',
      if (hasPrivate) '${day.privateEntries.length} private',
    ].join(' · ');
    return Semantics(
      label: label,
      button: tappable,
      child: GestureDetector(
        key: ValueKey('mood-day-${dayKey(day.day)}'),
        behavior: HitTestBehavior.opaque,
        onTap: tappable ? () => onTapDay(day) : null,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: Duration(milliseconds: 300 + index * 12),
              curve: Curves.easeOutBack,
              builder: (context, t, child) =>
                  Transform.scale(scale: t.clamp(0.0, 1.2), child: child),
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none,
                children: [
                  if (!hasPrivate || words.isNotEmpty || unread + unsure > 0)
                    CustomPaint(
                      size: const Size(31, 31),
                      painter: _DayDotPainter(
                        colors: [
                          for (final w in words)
                            moodColors[w] ?? const Color(0xFFB4ADD6),
                        ],
                        isToday: isToday,
                        unread: unread > 0,
                        unsure: unsure > 0,
                      ),
                    ),
                  if (words.isEmpty && unsure > 0 && unread == 0)
                    const Icon(
                      Icons.question_mark_rounded,
                      size: 16,
                      color: insightInk,
                    ),
                  if (words.isNotEmpty)
                    ExcludeSemantics(
                      child: Text(
                        '${day.day.day}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          color: insightInk,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  if (hasPrivate)
                    if (words.isEmpty && unread + unsure == 0)
                      const Icon(
                        Icons.lock_rounded,
                        size: 18,
                        color: insightInk,
                      )
                    else
                      const Positioned(
                        right: -4,
                        bottom: -3,
                        child: CircleAvatar(
                          radius: 7,
                          backgroundColor: Colors.white,
                          child: Icon(
                            Icons.lock_rounded,
                            size: 11,
                            color: insightInk,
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

/// One circle per day, cut into a slice per entry in the order they were made (clockwise from the top),
/// so a day with a low, an even and a calm entry shows all three colours instead of only the last.
class _DayDotPainter extends CustomPainter {
  const _DayDotPainter({
    required this.colors,
    required this.isToday,
    this.unread = false,
    this.unsure = false,
  });

  final List<Color> colors;
  final bool isToday;

  /// The day has an entry that has not been read yet (waiting for the server).
  final bool unread;

  /// The day has an entry that was read without a clear mood word.
  final bool unsure;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final c = rect.center;
    final r = size.width / 2;
    if (colors.isEmpty && unread) {
      // Written, not read yet: a soft blue-grey ring around a small solid centre, so it is clearly not an empty day.
      canvas.drawCircle(
        c,
        r - 0.8,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = isToday ? 2 : 1.6
          ..color = isToday ? insightInk : unreadDotColor,
      );
      canvas.drawCircle(c, r * 0.42, Paint()..color = unreadDotColor);
      return;
    }
    if (colors.isEmpty && unsure) {
      // Read, but unsure / none fits: a solid muted lavender-grey circle (distinct from unread ring).
      canvas.drawCircle(c, r, Paint()..color = const Color(0xFFB4ADD6));
      if (isToday) {
        canvas.drawCircle(
          c,
          r - 0.8,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = insightInk,
        );
      }
      return;
    }
    if (colors.isEmpty) {
      canvas.drawCircle(
        c,
        r - 0.6,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = isToday ? 2 : 1.2
          ..color = isToday ? insightInk : const Color(0x1F3B2F26),
      );
      return;
    }
    if (colors.length == 1) {
      canvas.drawCircle(c, r, Paint()..color = colors.first);
    } else {
      final sweep = 2 * math.pi / colors.length;
      for (var i = 0; i < colors.length; i++) {
        canvas.drawArc(
          rect,
          -math.pi / 2 + i * sweep,
          sweep,
          true,
          Paint()..color = colors[i],
        );
      }
      final gap = Paint()
        ..color = Colors.white
        ..strokeWidth = 1.4;
      for (var i = 0; i < colors.length; i++) {
        final a = -math.pi / 2 + i * sweep;
        canvas.drawLine(c, c + Offset(r * math.cos(a), r * math.sin(a)), gap);
      }
    }
    if (isToday) {
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = insightInk,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DayDotPainter old) =>
      old.colors.join() != colors.join() ||
      old.isToday != isToday ||
      old.unread != unread ||
      old.unsure != unsure;
}

class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 14,
    runSpacing: 6,
    children: [
      for (final entry in moodColors.entries)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: entry.value,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
            Text(
              Moods.display(entry.key),
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: insightSoft,
              ),
            ),
          ],
        ),
      const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.lock_rounded, size: 12, color: insightInk),
          SizedBox(width: 5),
          Text(
            'Private',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: insightSoft,
            ),
          ),
        ],
      ),
      const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.question_mark_rounded, size: 13, color: insightInk),
          SizedBox(width: 5),
          Text(
            'Unsure',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: insightSoft,
            ),
          ),
        ],
      ),
      Row(
        key: const ValueKey('legend-unread'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: unreadDotColor, width: 1.6),
            ),
            child: const Center(
              child: SizedBox(
                width: 3,
                height: 3,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: unreadDotColor,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 5),
          const Text(
            'Not read yet',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: insightSoft,
            ),
          ),
        ],
      ),
    ],
  );
}

/// The soft blue-grey of a day with an entry that has not been read yet.
const unreadDotColor = Color(0xFF8E9BBE);

/// How the mood words were spread over the four parts of the day. Each part is
/// one stacked bar of the words chosen then, so it shows how many check-ins there
/// were as well as what they said. Descriptive only.
class _ThroughTheDay extends StatelessWidget {
  const _ThroughTheDay({required this.data});

  final MoodThroughTheDay data;

  static const _icons = {
    DayPart.morning: Icons.wb_twilight_rounded,
    DayPart.afternoon: Icons.wb_sunny_rounded,
    DayPart.evening: Icons.wb_cloudy_rounded,
    DayPart.night: Icons.nightlight_round,
  };

  @override
  Widget build(BuildContext context) {
    final most = data.parts.map((p) => p.total).reduce((a, b) => a > b ? a : b);
    return InsightCard(
      key: const ValueKey('through-the-day'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final part in data.parts)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  Icon(_icons[part.part], size: 17, color: insightMuted),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 72,
                    child: Text(
                      part.part.label,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: insightInk,
                      ),
                    ),
                  ),
                  Expanded(child: _bar(part, most)),
                  SizedBox(
                    width: 28,
                    child: Text(
                      '${part.total}',
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: insightSoft,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (data.noticing != null) ...[
            const SizedBox(height: 2),
            InsightBody(data.noticing!, strong: true),
          ],
        ],
      ),
    );
  }

  /// Segments are in proportion to the check-ins, and the whole bar to the
  /// busiest part, so a part with few check-ins looks like it has few.
  Widget _bar(DayPartMood part, int most) {
    if (part.total == 0) {
      return Container(
        height: 10,
        decoration: BoxDecoration(
          color: const Color(0xFFF4EEDF),
          borderRadius: BorderRadius.circular(99),
        ),
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: part.total / most),
      duration: const Duration(milliseconds: 700),
      curve: Curves.easeOutCubic,
      builder: (context, width, _) => Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: width.clamp(0.05, 1.0),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: SizedBox(
              height: 10,
              child: Row(
                children: [
                  for (final word in moodColors.keys)
                    if ((part.counts[word] ?? 0) > 0)
                      Expanded(
                        flex: part.counts[word]!,
                        child: Container(color: moodColors[word]),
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

IconData _modeIcon(CaptureMode mode) => switch (mode) {
  CaptureMode.text => Icons.edit_outlined,
  CaptureMode.voice => Icons.graphic_eq_rounded,
  CaptureMode.video => Icons.videocam_outlined,
};

String _modeName(CaptureMode mode) => switch (mode) {
  CaptureMode.text => 'Text',
  CaptureMode.voice => 'Voice',
  CaptureMode.video => 'Video',
};

Color _colorForWord(String word) =>
    moodColors[Moods.values.firstWhere(
      (m) => Moods.display(m) == word,
      orElse: () => 'Quiet',
    )] ??
    const Color(0xFFB4ADD6);

/// Every entry of one day: when, which kind, how it read, and the first words. Tap one to open it.
class _DaySheet extends StatelessWidget {
  const _DaySheet({required this.day, required this.onOpen});

  final MoodDay day;
  final ValueChanged<SessionRecord> onOpen;

  @override
  Widget build(BuildContext context) {
    final title =
        '${_weekdays[day.day.weekday - 1]} ${day.day.day} ${_months[day.day.month - 1]}';
    final all = [
      ...day.entries,
      ...day.unsure,
      ...day.unread,
      ...day.privateEntries,
    ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        child: Column(
          key: const ValueKey('mood-day-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w800,
                color: insightInk,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '${all.length} ${all.length == 1 ? 'entry' : 'entries'}',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: insightMuted,
              ),
            ),
            const SizedBox(height: 14),
            for (final e in all) _DayEntryRow(entry: e, onTap: () => onOpen(e)),
          ],
        ),
      ),
    );
  }
}

class _DayEntryRow extends StatelessWidget {
  const _DayEntryRow({required this.entry, required this.onTap});

  final SessionRecord entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final mood = entry.effectiveMood;
    final color =
        (mood == null ? null : moodColors[mood]) ?? const Color(0xFFB4ADD6);
    final time = MaterialLocalizations.of(
      context,
    ).formatTimeOfDay(TimeOfDay.fromDateTime(entry.createdAt));
    final status = entry.isPrivate
        ? 'Private'
        : mood != null
        ? Moods.display(mood)
        : entry.reading == null
        ? 'Not read yet'
        : entry.moodReview?.status == MoodReviewStatus.noneFits &&
              entry.isCurrentReadingReviewed
        ? 'None fits'
        : 'Unsure';
    final text = entry.isPrivate || mood == null
        ? ''
        : entry.text?.trim() ?? '';
    return ListTile(
      key: ValueKey('mood-day-entry-${entry.id}'),
      onTap: onTap,
      contentPadding: EdgeInsets.zero,
      trailing: const Icon(Icons.chevron_right_rounded),
      title: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        children: [
          Text(
            '${_modeName(entry.mode)} · $time',
            style: const TextStyle(fontSize: 14),
          ),
          Icon(
            entry.isPrivate ? Icons.lock_outline : Icons.circle,
            size: entry.isPrivate ? 16 : 10,
            color: entry.isPrivate ? insightInk : color,
          ),
          Text(status),
        ],
      ),
      subtitle: text.isEmpty
          ? null
          : Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}
