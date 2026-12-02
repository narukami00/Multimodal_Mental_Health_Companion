import 'package:flutter/material.dart';

import '../../core/models/activity.dart';
import '../exercises/guide_glyph.dart';
import 'insight_widgets.dart';

typedef _GuideStyle = ({
  String title,
  String subtitle,
  Color bg,
  Color border,
  Color accent,
});

_GuideStyle _styleFor(ExerciseGuide guide) => switch (guide) {
      ExerciseGuide.breathing => (
          title: '5 Breaths',
          subtitle: 'Slow & unhurried',
          bg: const Color(0xFFEEF7FA),
          border: const Color(0xFFD4EAF1),
          accent: const Color(0xFF2B6E84),
        ),
      ExerciseGuide.longExhale => (
          title: 'Long Exhale',
          subtitle: '4-in · 6-out pace',
          bg: const Color(0xFFEDF7F2),
          border: const Color(0xFFD1EBDF),
          accent: const Color(0xFF2C7258),
        ),
      ExerciseGuide.boxBreathing => (
          title: 'Box Breath',
          subtitle: '4-4-4-4 rhythm',
          bg: const Color(0xFFF1F1FA),
          border: const Color(0xFFDBDDF3),
          accent: const Color(0xFF4A4E8C),
        ),
      ExerciseGuide.grounding => (
          title: '5-4-3-2-1',
          subtitle: 'Anchor your senses',
          bg: const Color(0xFFF1F6EC),
          border: const Color(0xFFD9E7CC),
          accent: const Color(0xFF496F32),
        ),
      ExerciseGuide.gratitude => (
          title: '3 Good Things',
          subtitle: 'Note small wins',
          bg: const Color(0xFFFFF6E5),
          border: const Color(0xFFF3E0B8),
          accent: const Color(0xFF9C6615),
        ),
      ExerciseGuide.reframe => (
          title: 'Step Back',
          subtitle: 'View a thought fresh',
          bg: const Color(0xFFF8F0F6),
          border: const Color(0xFFEAD4E4),
          accent: const Color(0xFF7D436D),
        ),
    };

/// The guided exercises in a compact 2-column grid, so one can be started on purpose instead of
/// waiting for it to be suggested. Starting one is recorded like any other idea and asks how you feel after.
class GuidedExercisesCard extends StatelessWidget {
  const GuidedExercisesCard({
    required this.activities,
    required this.onStart,
    super.key,
  });

  final List<Activity> activities;
  final void Function(Activity activity) onStart;

  @override
  Widget build(BuildContext context) {
    return InsightCard(
      key: const ValueKey('guided-exercises'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Guided exercises',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: insightInk,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Private · nothing written is saved',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: insightSoft,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFE7F3F7),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(
                  '${activities.length} quick',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF2B6E84),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < activities.length; i += 2) ...[
            if (i > 0) const SizedBox(height: 10),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _GuideTile(
                      activity: activities[i],
                      onStart: () => onStart(activities[i]),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: i + 1 < activities.length
                        ? _GuideTile(
                            activity: activities[i + 1],
                            onStart: () => onStart(activities[i + 1]),
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _GuideTile extends StatelessWidget {
  const _GuideTile({required this.activity, required this.onStart});

  final Activity activity;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final guide = activity.guide!;
    final spec = _styleFor(guide);
    return Material(
      color: spec.bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: spec.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('guided-${activity.id}'),
        onTap: onStart,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Center(
                      child: GuideGlyph(
                        guide: guide,
                        size: 28,
                        animate: false,
                      ),
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      '${activity.durationMinutes} min',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: spec.accent,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                spec.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  color: insightInk,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                spec.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: insightSoft,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
