import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/day_key.dart';
import '../../core/models/daily_features.dart';
import '../../domain/footprint/day_rhythm.dart';
import '../footprint/break_prompt_card.dart';
import '../footprint/break_prompt_controller.dart';
import '../footprint/phone_patterns_controller.dart';
import '../../core/widgets/visual_kit.dart';
import '../profile/profile_controller.dart';
import '../profile/phone_patterns_page.dart';
import '../../core/theme/solace_palette.dart';
import 'insight_banner.dart';
import 'phone_patterns_section.dart';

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

/// A seven-day summary. Detailed patterns remain in PhonePatternsPage.
class PhoneTab extends StatefulWidget {
  const PhoneTab({
    required this.phonePatterns,
    required this.profileController,
    this.breakPrompts,
    this.clock,
    super.key,
  });

  final PhonePatternsController phonePatterns;
  final ProfileController profileController;
  final BreakPromptController? breakPrompts;
  final DateTime Function()? clock;

  @override
  State<PhoneTab> createState() => _PhoneTabState();
}

class _PhoneTabState extends State<PhoneTab> {
  List<DailyFeatures>? _rows;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    widget.phonePatterns.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    widget.phonePatterns.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final request = ++_request;
    final rows = await widget.phonePatterns.storedDays();
    if (mounted && request == _request) setState(() => _rows = rows);
  }

  @override
  Widget build(BuildContext context) {
    final now = (widget.clock ?? DateTime.now)();
    final rows = _rows;
    if (rows == null) return const Center(child: LinearProgressIndicator());
    final week = weekOfScreenTime(rows, now);
    final colors = SolaceColors.from(context);
    final named = widget.breakPrompts?.answered.take(3).toList() ?? const [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (week != null) ...[
          _ScreenWeek(days: week),
          const SizedBox(height: 14),
          FilledButton(
            key: const ValueKey('phone-section-details'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 50),
              backgroundColor: colors.amber,
              foregroundColor: const Color(0xff392915),
            ),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => PhonePatternsPage(
                  phonePatterns: widget.phonePatterns,
                  profileController: widget.profileController,
                ),
              ),
            ),
            child: const Text('Open full phone patterns'),
          ),
        ] else ...[
          const InsightBanner(
            tone: InsightTone.phone,
            label: 'Last 7 days',
            title: 'Your weekly screen time',
          ),
          PhonePatternsSection(
            phonePatterns: widget.phonePatterns,
            profileController: widget.profileController,
            clock: widget.clock,
          ),
        ],
        if (named.isNotEmpty) ...[
          const KitLabel('RECENT SHIFTS YOU NAMED'),
          KitCard(
            key: const ValueKey('named-shifts'),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < named.length; i++) ...[
                  if (i > 0) const Divider(height: 1, color: kitLine),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            named[i].theme == null
                                ? 'Nothing in particular'
                                : BreakPromptCard.themeLabel(named[i].theme!),
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              height: 1.4,
                              color: kitInk,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          '${named[i].decidedAt!.day} ${_months[named[i].decidedAt!.month - 1]}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: kitMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// One day of the week wave.
class WaveDay {
  const WaveDay({required this.day, required this.minutes});
  final DateTime day;
  final int? minutes;
}

/// The last seven days up to yesterday, oldest first, or null when fewer than
/// three of them have screen time (not enough to draw a wave honestly).
List<WaveDay>? weekOfScreenTime(List<DailyFeatures> rows, DateTime now) {
  final today = dateOnly(now);
  final byDay = {
    for (final row in rows)
      if (row.hasUsage && row.usageComplete && row.screenOnMinutes != null)
        row.dayKey: row.screenOnMinutes!,
  };
  final days = [
    for (var back = 7; back >= 1; back--)
      WaveDay(
        day: DateTime(today.year, today.month, today.day - back),
        minutes:
            byDay[dayKey(DateTime(today.year, today.month, today.day - back))],
      ),
  ];
  return days.where((d) => d.minutes != null).length >= 3 ? days : null;
}

class _ScreenWeek extends StatefulWidget {
  const _ScreenWeek({required this.days});
  final List<WaveDay> days;
  @override
  State<_ScreenWeek> createState() => _ScreenWeekState();
}

class _ScreenWeekState extends State<_ScreenWeek> {
  DateTime? _picked;
  static String _date(DateTime day) => '${day.day} ${_months[day.month - 1]}';
  static String _weekday(DateTime day) => _weekdays[day.weekday - 1];
  static String _reading(WaveDay day) =>
      day.minutes == null ? 'No reading' : durationLabel(day.minutes!);

  @override
  Widget build(BuildContext context) {
    final days = widget.days;
    final known = days.map((d) => d.minutes).whereType<int>().toList();
    final peak = math.max(1, known.reduce(math.max));
    final average = (known.reduce((a, b) => a + b) / known.length).round();
    final selected = days.firstWhere(
      (d) => d.day == _picked,
      orElse: () => days.lastWhere((d) => d.minutes != null),
    );
    final palette = SolaceColors.from(context);
    final width = math.max(
      44.0,
      MediaQuery.textScalerOf(context).scale(13) * 3.5,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InsightBanner(
          tone: InsightTone.phone,
          label:
              '${_date(days.first.day)} – ${_date(days.last.day)} · Daily average',
          title: '${durationLabel(average)} of screen time',
        ),
        Material(
          key: const ValueKey('week-wave'),
          color: palette.surface,
          borderRadius: BorderRadius.circular(22),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 10,
                  children: [
                    Text(
                      '${_weekday(selected.day)}, ${_date(selected.day)}',
                      style: TextStyle(
                        color: palette.ink,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      _reading(selected),
                      key: const ValueKey('phone-wave-reading'),
                      style: TextStyle(
                        color: palette.ink,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                LayoutBuilder(
                  builder: (context, box) => SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: math.max(box.maxWidth, width * 7),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          for (var i = 0; i < days.length; i++)
                            Expanded(
                              child: _bar(
                                days[i],
                                i,
                                days[i] == selected,
                                peak,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Average based on ${known.length} complete days. Tap a day for its total.',
                  style: TextStyle(color: palette.mutedInk, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _bar(WaveDay day, int index, bool selected, int peak) {
    final minutes = day.minutes;
    final color = selected ? const Color(0xff305f89) : const Color(0xffa4c5de);
    return Semantics(
      button: true,
      selected: selected,
      label: '${_weekday(day.day)} ${_date(day.day)}, ${_reading(day)}',
      child: InkWell(
        key: ValueKey('phone-wave-day-$index'),
        onTap: () => setState(() => _picked = day.day),
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              children: [
                SizedBox(
                  height: 112,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: minutes == null
                        ? const Text('–')
                        : Container(
                            width: 24,
                            height: math.max(2.0, 112.0 * minutes / peak),
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _weekday(day.day),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                    decoration: selected ? TextDecoration.underline : null,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
