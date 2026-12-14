import 'package:flutter/material.dart';

import '../../core/models/activity.dart';
import '../../core/models/suggestion_record.dart';
import '../../domain/insights/what_helped.dart';
import '../suggestions/suggestion_controller.dart';
import '../art/activity_art.dart';
import 'guided_exercises_card.dart';
import 'ideas_invitation_card.dart';
import 'insight_widgets.dart';
import 'insight_banner.dart';

IconData _icon(ActivityType type) => switch (type) {
  ActivityType.movement => Icons.directions_walk_rounded,
  ActivityType.social => Icons.people_alt_rounded,
  ActivityType.creative => Icons.brush_rounded,
  ActivityType.nature => Icons.park_rounded,
  ActivityType.mindfulness => Icons.spa_rounded,
  ActivityType.learning => Icons.menu_book_rounded,
  ActivityType.productivity => Icons.check_circle_outline_rounded,
};

/// What the Helps tab's "Want to try something?" card can do, supplied by the app shell (which owns the
/// controllers the idea page needs).
class IdeaActions {
  const IdeaActions({
    required this.ask,
    required this.resume,
    required this.finish,
    required this.interrupt,
    this.startGuided,
  });

  /// Start a guided exercise straight away (written down as started, like any idea they say yes to). Without it
  /// there is no "Guided exercises" card.
  final void Function(Activity activity)? startGuided;

  /// Open the page that asks how they are and offers an idea.
  final VoidCallback ask;

  /// Open the idea they are in the middle of.
  final void Function(SuggestionRecord record) resume;

  /// They are done with it: write the time, then ask how they feel.
  final void Function(SuggestionRecord record) finish;

  /// Something came up: it ends with no verdict.
  final void Function(SuggestionRecord record) interrupt;
}

/// What seemed to help, from how the person said they felt after trying things.
class HelpsTab extends StatelessWidget {
  const HelpsTab({
    required this.suggestionController,
    this.ideaActions,
    this.moodScores = const [],
    this.clock,
    super.key,
  });

  final SuggestionController suggestionController;

  /// Without it there is no "Want to try something?" card.
  final IdeaActions? ideaActions;

  /// Recent daily mood scores, oldest first, which tint the card's scene.
  final List<double> moodScores;
  final DateTime Function()? clock;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: suggestionController,
      builder: (context, _) {
        final kinds = whatHelped(
          suggestionController.history,
          suggestionController.library,
          includeAllOutcomes: true,
        );
        final progress = helpsProgress(
          suggestionController.history,
          suggestionController.library,
        );
        final invitation = _invitation();
        final guided = _guided();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InsightBanner(
              tone: InsightTone.helps,
              label: 'Before and after',
              title: kinds.isEmpty
                  ? 'How did you feel after an activity?'
                  : kinds.first.lighter == 0
                  ? 'Your mood after activities'
                  : kinds.first.text,
            ),
            if (kinds.isEmpty)
              const InsightCard(
                key: ValueKey('helps-how'),
                child: InsightBody(
                  'Choose a mood before and after an activity. After three tries of the same kind, you can compare how you felt.',
                ),
              ),
            for (final kind in kinds) ...[
              _KindCard(kind: kind),
              const SizedBox(height: 10),
            ],
            if (kinds.isNotEmpty)
              const ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('How this is counted'),
                childrenPadding: EdgeInsets.only(bottom: 14),
                children: [
                  InsightBody(
                    'Only completed activities with both mood words count. Each group appears after three comparisons. A change in mood can have many causes.',
                  ),
                ],
              ),
            if (invitation != null) ...[const SizedBox(height: 14), invitation],
            if (guided != null) ...[const SizedBox(height: 14), guided],
            const InsightLabel('YOUR PROGRESS'),
            _ProgressGrid(progress: progress),
          ],
        );
      },
    );
  }

  /// The guided exercises, each one a tap away. Hidden while an idea is under way (one thing at a time), and when the
  /// shell offers no way to start one.
  Widget? _guided() {
    final start = ideaActions?.startGuided;
    if (start == null) return null;
    if (suggestionController.doingNow(now: (clock ?? DateTime.now)()) != null) {
      return null;
    }
    final guided = [
      for (final a in suggestionController.library)
        if (a.guide != null) a,
    ];
    if (guided.isEmpty) return null;
    return GuidedExercisesCard(activities: guided, onStart: start);
  }

  /// The invitation card. With an idea under way it shows that instead, and offers no way to ask for another.
  Widget? _invitation() {
    final actions = ideaActions;
    if (actions == null) return null;
    final now = (clock ?? DateTime.now)();
    final doing = suggestionController.doingNow(now: now);
    final doingActivity = doing == null
        ? null
        : suggestionController.activityFor(doing.activityId);
    final tries = suggestionController.history
        .where((record) => record.done == true)
        .length;
    final scene = IdeaScene.from(
      now: now,
      moodScores: moodScores,
      tries: tries,
    );
    if (doing != null && doingActivity != null) {
      return IdeasInvitationCard(
        scene: scene,
        onStart: () => actions.resume(doing),
        doingTitle: doingActivity.title,
        onResume: () => actions.resume(doing),
        onDone: () => actions.finish(doing),
        onInterrupt: () => actions.interrupt(doing),
      );
    }
    return IdeasInvitationCard(scene: scene, onStart: actions.ask);
  }
}

class _KindCard extends StatelessWidget {
  const _KindCard({required this.kind});
  final HelpedKind kind;

  @override
  Widget build(BuildContext context) {
    final outcomes = [
      ('Lighter', kind.lighter, const Color(0xFFFFB534)),
      ('About the same', kind.same, const Color(0xFFD9CBB0)),
      ('Heavier', kind.heavier, const Color(0xFFB4ADD6)),
    ];
    return InsightCard(
      key: ValueKey('helped-${kind.type.name}'),
      child: Column(
        children: [
          Row(
            children: [
              Icon(_icon(kind.type), size: 20, color: insightMuted),
              const SizedBox(width: 10),
              Expanded(
                child: InsightBody(
                  _ProgressGrid._label(kind.type),
                  strong: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Row(
              children: [
                for (final part in outcomes)
                  if (part.$2 > 0)
                    Expanded(
                      flex: part.$2,
                      child: Container(height: 12, color: part.$3),
                    ),
              ],
            ),
          ),
          for (final part in outcomes)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  Expanded(child: Text(part.$1)),
                  Text(
                    '${part.$2} of ${kind.tries}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Every kind of activity with a 3-segment progress bar: filled once per try with both before and after
/// mood words, up to the three tries needed to surface what helped.
class _ProgressGrid extends StatelessWidget {
  const _ProgressGrid({required this.progress});

  final Map<ActivityType, int> progress;

  @override
  Widget build(BuildContext context) {
    final readyCount = ActivityType.values
        .where((t) => (progress[t] ?? 0) >= 3)
        .length;
    return InsightCard(
      key: const ValueKey('helps-progress'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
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
                      'Three mood comparisons',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                        color: insightInk,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Per activity group',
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
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: readyCount > 0
                      ? const Color(0xFFFFF3D6)
                      : const Color(0xFFF5EFE2),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(
                  '$readyCount/${ActivityType.values.length} ready',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: readyCount > 0
                        ? const Color(0xFF9C6615)
                        : insightSoft,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Divider(height: 1, color: insightLine),
          const SizedBox(height: 6),
          for (var idx = 0; idx < ActivityType.values.length; idx++) ...[
            if (idx > 0) const Divider(height: 1, color: insightLine),
            _ProgressRow(
              type: ActivityType.values[idx],
              label: _label(ActivityType.values[idx]),
              count: progress[ActivityType.values[idx]] ?? 0,
            ),
          ],
        ],
      ),
    );
  }

  static String _label(ActivityType type) => switch (type) {
    ActivityType.movement => 'Move',
    ActivityType.social => 'Connect',
    ActivityType.creative => 'Create',
    ActivityType.nature => 'Outside',
    ActivityType.mindfulness => 'Pause',
    ActivityType.learning => 'Learn',
    ActivityType.productivity => 'Small task',
  };
}

class _ProgressRow extends StatelessWidget {
  const _ProgressRow({
    required this.type,
    required this.label,
    required this.count,
  });

  final ActivityType type;
  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    final ready = count >= 3;
    final clamped = count.clamp(0, 3);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          SizedBox(
            width: 36,
            height: 36,
            child: ActivityArt(
              type: type,
              animate: false,
              progress: 0.3,
              circle: true,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: insightInk,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  key: ValueKey('progress-${type.name}'),
                  children: [
                    for (var i = 0; i < 3; i++) ...[
                      if (i > 0) const SizedBox(width: 4),
                      Expanded(
                        child: Container(
                          height: 6,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(99),
                            color: i < clamped
                                ? (ready
                                      ? const Color(0xFF4B9E68)
                                      : const Color(0xFFFFB534))
                                : const Color(0xFFEDE4CF),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (ready)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: const Color(0xFFE6F4EB),
                borderRadius: BorderRadius.circular(99),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_rounded, size: 13, color: Color(0xFF2E7D4F)),
                  SizedBox(width: 3),
                  Text(
                    'Ready',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF2E7D4F),
                    ),
                  ),
                ],
              ),
            )
          else
            SizedBox(
              width: 44,
              child: Text(
                '$clamped/3',
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: clamped > 0 ? const Color(0xFFB57A12) : insightMuted,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
