import 'package:flutter/material.dart';

import '../../core/models/activity.dart';
import '../../core/widgets/visual_kit.dart';
import '../exercises/guided_exercise_icon.dart';

class _GuideGroup {
  const _GuideGroup(this.label, this.guides);
  final String label;
  final List<ExerciseGuide> guides;
}

const _groups = [
  _GuideGroup('Breathe', [
    ExerciseGuide.breathing,
    ExerciseGuide.longExhale,
    ExerciseGuide.boxBreathing,
  ]),
  _GuideGroup('Ground and reflect', [
    ExerciseGuide.grounding,
    ExerciseGuide.gratitude,
    ExerciseGuide.reframe,
  ]),
];

({String name, String description}) _textFor(ExerciseGuide guide) =>
    switch (guide) {
      ExerciseGuide.breathing => (
        name: '5 Breaths',
        description: 'Slow and unhurried',
      ),
      ExerciseGuide.longExhale => (
        name: 'Long Exhale',
        description: '4-in, 6-out pace',
      ),
      ExerciseGuide.boxBreathing => (
        name: 'Box Breath',
        description: '4-4-4-4 rhythm',
      ),
      ExerciseGuide.grounding => (
        name: '5-4-3-2-1',
        description: 'Anchor your senses',
      ),
      ExerciseGuide.gratitude => (
        name: '3 Good Things',
        description: 'Note small wins',
      ),
      ExerciseGuide.reframe => (
        name: 'Step Back',
        description: 'View a thought fresh',
      ),
    };

/// The guided exercises as one calm list, so one can be started on purpose instead of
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
    final groups = [
      for (final group in _groups)
        (
          label: group.label,
          activities: [
            for (final a in activities)
              if (a.guide != null && group.guides.contains(a.guide)) a,
          ],
        ),
    ].where((g) => g.activities.isNotEmpty).toList();

    return KitCard(
      key: const ValueKey('guided-exercises'),
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Guided exercises',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              color: kitInk,
            ),
          ),
          const SizedBox(height: 2),
          const Text(
            'Private. Nothing written is saved.',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: kitSoft,
            ),
          ),
          for (final group in groups) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 16, 0, 4),
              child: Text(
                group.label,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: kitMuted,
                ),
              ),
            ),
            for (var i = 0; i < group.activities.length; i++) ...[
              if (i > 0) const Divider(height: 1, thickness: 1, color: kitLine),
              _GuideRow(
                activity: group.activities[i],
                onStart: () => onStart(group.activities[i]),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _GuideRow extends StatelessWidget {
  const _GuideRow({required this.activity, required this.onStart});

  final Activity activity;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final guide = activity.guide!;
    final text = _textFor(guide);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey('guided-${activity.id}'),
        onTap: onStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                GuidedExerciseIcon(guide: guide, size: 40),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        text.name,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: kitInk,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        text.description,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: kitSoft,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  '${activity.durationMinutes} min',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: kitMuted,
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
