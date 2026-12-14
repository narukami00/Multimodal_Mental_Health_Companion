import 'package:flutter/material.dart';

import '../../core/models/daily_features.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';
import '../../domain/footprint/phone_noticings.dart';
import '../footprint/phone_patterns_controller.dart';
import '../goals/goals_controller.dart';
import '../profile/phone_patterns_page.dart';
import '../profile/profile_controller.dart';

/// The real, data-backed part of Insights: what the person's own phone use has
/// been, in plain statements, or an honest account of why there is nothing yet.
///
/// Three states and no filler. Not turned on: a quiet invitation. Turned on but
/// still learning: how many days have been read. Enough days: statements about
/// what is usual. It never shows a number it does not have.
class PhonePatternsSection extends StatefulWidget {
  const PhonePatternsSection({
    required this.phonePatterns,
    required this.profileController,
    this.clock,
    super.key,
  });

  final PhonePatternsController phonePatterns;
  final ProfileController profileController;
  final DateTime Function()? clock;

  @override
  State<PhonePatternsSection> createState() => _PhonePatternsSectionState();
}

class _PhonePatternsSectionState extends State<PhonePatternsSection> {
  List<DailyFeatures> _rows = const [];

  PhonePatternsController get _patterns => widget.phonePatterns;

  @override
  void initState() {
    super.initState();
    _patterns.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    _patterns.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final rows = await _patterns.storedDays();
    if (mounted) setState(() => _rows = rows);
  }

  void _open() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PhonePatternsPage(
          phonePatterns: _patterns,
          profileController: widget.profileController,
        ),
      ),
    );
  }

  /// The plain sentence-case label for each kind of noticing.
  static String _label(NoticingKind kind) => switch (kind) {
    NoticingKind.screen => 'Screen time',
    NoticingKind.rhythm => 'Night',
    NoticingKind.apps => 'Most used',
  };

  @override
  Widget build(BuildContext context) {
    final on = _patterns.status == PhonePatternsStatus.on;
    final result = phoneNoticings(_rows, (widget.clock ?? DateTime.now)());

    final Widget body;
    if (!on && result.isEmpty) {
      body = _invitation(
        'Off, so nothing is read. Turn it on to see screen time and nights.',
      );
    } else if (result.isLearning) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _learning(context, result),
          TextButton(
            key: const ValueKey('phone-section-details'),
            onPressed: _open,
            child: const Text('Open full phone patterns'),
          ),
        ],
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          KitCard(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < result.noticings.length; i++) ...[
                  if (i > 0) const Divider(height: 1, color: kitLine),
                  _row(result.noticings[i]),
                ],
              ],
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('phone-section-details'),
              onPressed: _open,
              child: const Text('See the details'),
            ),
          ),
        ],
      );
    }

    return Column(
      key: const ValueKey('phone-patterns-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const KitLabel('PHONE PATTERNS'),
        body,
        if (on && _patterns.goals != null) _goalsLine(_patterns.goals!),
      ],
    );
  }

  /// How the goals are going: the last week as dots, and a way into the details.
  Widget _goalsLine(GoalsController goals) {
    return ListenableBuilder(
      listenable: goals,
      builder: (context, _) {
        final week = goals.lastWeek;
        final recent = goals.days.length <= 7
            ? goals.days
            : goals.days.sublist(goals.days.length - 7);
        final amber = SolaceColors.from(context).amber;
        final text = !goals.hasGoals
            ? 'Goals are checked each morning. Meeting one waters your tree.'
            : week.judged == 0
            ? 'Goals set. Yesterday\'s numbers arrive in the morning.'
            : 'You met a goal on ${week.met} of the last ${week.judged} ${week.judged == 1 ? 'day' : 'days'}.';
        return InkWell(
          key: const ValueKey('phone-section-goals'),
          borderRadius: BorderRadius.circular(16),
          onTap: _open,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      text,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.45,
                        color: kitSoft,
                      ),
                    ),
                  ),
                  if (recent.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    for (final d in recent)
                      Container(
                        width: 9,
                        height: 9,
                        margin: const EdgeInsets.only(left: 3),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: d.anyMet ? amber : Colors.transparent,
                          border: Border.all(
                            color: d.anyMet ? amber : kitMuted,
                            width: 1.2,
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _invitation(String text) => KitCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          text,
          key: const ValueKey('phone-section-off'),
          style: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            height: 1.5,
            color: kitSoft,
          ),
        ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const ValueKey('phone-section-open'),
            onPressed: _open,
            child: const Text('See what this shows'),
          ),
        ),
      ],
    ),
  );

  Widget _learning(BuildContext context, PhoneNoticings result) {
    final read = result.daysRead;
    return KitCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Still getting to know your usual.',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: kitInk,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '$read of ${result.daysNeeded} days read',
            key: const ValueKey('phone-section-learning'),
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.5,
              color: kitSoft,
            ),
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: (read / result.daysNeeded).clamp(0.0, 1.0),
              minHeight: 6,
              backgroundColor: kitLine,
              valueColor: AlwaysStoppedAnimation(
                SolaceColors.from(context).amber,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// One row of "a usual day": a label and its value, then a short muted line of
  /// the extra facts. No icon, no tint, no pill.
  Widget _row(PhoneNoticing n) {
    final facts = [n.caption, n.note].whereType<String>().join(' · ');
    return Semantics(
      container: true,
      label: '${n.meta}. ${n.text}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (n.value != null)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 2,
                    child: Text(
                      _label(n.kind),
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: kitMuted,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  // the value gets most of the row and sits flush right, so times like "1:50 AM – 7:08 AM" stay on
                  // one line and every value lines up
                  Expanded(
                    flex: 5,
                    child: Text(
                      n.value!,
                      textAlign: TextAlign.end,
                      style: const TextStyle(
                        fontSize: 16,
                        height: 1.25,
                        fontWeight: FontWeight.w800,
                        color: kitInk,
                      ),
                    ),
                  ),
                ],
              )
            else
              Text(
                n.text,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  height: 1.45,
                  color: kitInk,
                ),
              ),
            if (n.value != null && facts.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  facts,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                    color: kitMuted,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
