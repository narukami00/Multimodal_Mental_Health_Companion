import 'package:flutter/material.dart';

import '../../core/theme/typography.dart';
import '../../core/models/session_input.dart';
import '../../core/widgets/detail_disclosure.dart';
import '../../core/theme/solace_palette.dart';
import '../../domain/insights/journal_breakdown.dart';
import 'insight_widgets.dart';

/// Counts entries separately from calendar days.
class JournalBreakdownCard extends StatelessWidget {
  const JournalBreakdownCard({
    required this.breakdown,
    required this.colorForWord,
    required this.modeIcon,
    required this.modeName,
    super.key,
  });

  final JournalBreakdown breakdown;
  final Color Function(String word) colorForWord;
  final IconData Function(CaptureMode mode) modeIcon;
  final String Function(CaptureMode mode) modeName;

  @override
  Widget build(BuildContext context) {
    final b = breakdown;
    if (b.isEmpty) {
      return const InsightCard(
        key: ValueKey('journal-breakdown'),
        child: InsightBody('No journal entries in the last 30 days yet.'),
      );
    }
    final colors = SolaceColors.from(context);
    final formatColors = [
      colors.bannerInk,
      const Color(0xff43826f),
      colors.amber,
    ];
    final unclassified = b.total - b.privateCount - b.read - b.unread;
    final summary = [
      if (b.read > 0) '${b.read} with moods',
      if (b.unread > 0) '${b.unread} not read yet',
      if (b.privateCount > 0) '${b.privateCount} private',
      if (unclassified > 0) '$unclassified without a clear mood',
    ].join(' · ');
    final overall = [
      if (b.leaning != null) 'Overall: ${b.leaning}',
      if (b.energyWord != null) '${b.energyWord} energy',
    ].join(', ');
    return InsightCard(
      key: const ValueKey('journal-breakdown'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${b.total} ${b.total == 1 ? 'entry' : 'entries'} in ${b.activeDays} ${b.activeDays == 1 ? 'day' : 'days'}',
            style: TextStyle(
              fontFamily: solaceDisplayFamily,
              fontSize: 25,
              color: colors.ink,
            ),
          ),
          Text('Last ${b.days} days', style: TextStyle(color: colors.mutedInk)),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Row(
              children: [
                for (final mode in CaptureMode.values)
                  if ((b.byMode[mode] ?? 0) > 0)
                    Expanded(
                      flex: b.byMode[mode]!,
                      child: Container(
                        height: 10,
                        color: formatColors[mode.index],
                      ),
                    ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 14,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            children: [
              for (final mode in CaptureMode.values)
                Row(
                  key: ValueKey('journal-mode-${mode.name}'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      modeIcon(mode),
                      color: formatColors[mode.index],
                      size: 17,
                    ),
                    const SizedBox(width: 4),
                    Text('${modeName(mode)} ${b.byMode[mode] ?? 0}'),
                  ],
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: InsightBody(summary),
          ),
          if (b.read > 0)
            DetailDisclosure(
              title: 'Mood counts',
              child: Column(
                key: const ValueKey('journal-mood-bar'),
                children: [
                  for (final word in JournalBreakdown.wordOrder)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        children: [
                          Icon(
                            Icons.circle,
                            size: 11,
                            color: colorForWord(word),
                          ),
                          const SizedBox(width: 10),
                          Expanded(child: Text(word)),
                          Text('${b.moodCounts[word] ?? 0}'),
                        ],
                      ),
                    ),
                  if (overall.isNotEmpty)
                    Text(overall, key: const ValueKey('journal-overall')),
                  const InsightBody(
                    'Each entry counts once, even on days with several entries.',
                  ),
                ],
              ),
            ),
          if (b.leanByMode.values.any((word) => word != null))
            DetailDisclosure(
              title: 'Most common mood by format',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final mode in CaptureMode.values)
                    if (b.leanByMode[mode] != null)
                      Text(
                        '${modeName(mode)} · ${b.leanByMode[mode]}',
                        style: const TextStyle(height: 1.8),
                      ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
