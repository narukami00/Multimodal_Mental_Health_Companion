import 'package:flutter/material.dart';

import '../../core/theme/typography.dart';
import '../../core/models/activity.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';
import '../../core/widgets/detail_disclosure.dart';
import '../../domain/capacity/capacity_estimator.dart';
import '../../domain/profile/behavioral_profile.dart';
import '../../domain/profile/decision_demo.dart';
import '../../domain/recommendations/recommendation_engine.dart';

/// Whether phone patterns are being read, for the page to describe truthfully.
enum PhoneSignal { off, needsAccess, on }

/// The optional parts that are switched on, so "How Solace decides" can say what
/// is true for this person right now.
class DecisionSignals {
  const DecisionSignals({
    this.phonePatterns = PhoneSignal.off,
    this.keptMoments = 0,
    this.snippetShared = false,
    this.momentsShared = false,
  });

  final PhoneSignal phonePatterns;
  final int keptMoments;
  final bool snippetShared;
  final bool momentsShared;
}

/// The behavioral profile: what the user chose, what they have been doing,
/// and how the app's suggestions currently reflect it.
///
/// Deliberately not clinical and not a scorecard. Every number on this page is
/// the same one the recommendation engine uses, so the page can say honestly
/// why the app is doing what it does — and small samples stay small: shares
/// come with counts, and types with no verdicts say so.
class ProfileInsightsPage extends StatelessWidget {
  const ProfileInsightsPage({
    required this.profile,
    this.signals = const DecisionSignals(),
    super.key,
  });

  final BehavioralProfile profile;

  /// Which optional parts are switched on, so the page can say what is true for
  /// this person right now rather than what could be.
  final DecisionSignals signals;

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        top: false,
        child: HeroPageList(
          padding: EdgeInsets.zero,
          children: [
            const PageHero(
              scene: HeroScene.decisions,
              title: 'How Solace decides',
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 36),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Example suggestion',
                    style: TextStyle(color: colors.mutedInk),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'A few minutes outside',
                    style: TextStyle(
                      fontFamily: solaceDisplayFamily,
                      fontSize: 26,
                      color: colors.ink,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'If you often choose time outdoors and have less energy today, Solace might suggest a short, gentle walk.',
                    style: TextStyle(
                      height: 1.5,
                      fontSize: 16,
                      color: colors.ink,
                    ),
                  ),
                  const SizedBox(height: 18),
                  const DetailDisclosure(
                    title: 'Try a different day',
                    child: _TryIt(),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'How ideas take shape',
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                      color: colors.ink,
                    ),
                  ),
                  const SizedBox(height: 12),
                  DetailDisclosure(
                    title: 'Your preferences',
                    child: _Preferences(profile: profile),
                  ),
                  DetailDisclosure(
                    title: 'Your recent choices',
                    child: _doing(),
                  ),
                  DetailDisclosure(
                    title: 'Familiar and new ideas',
                    child: _engine(),
                  ),
                  DetailDisclosure(title: 'Ideas on hold', child: _hidden()),
                  DetailDisclosure(
                    title: 'Time, sleep and mood',
                    child: _shapes(),
                  ),
                  DetailDisclosure(
                    title: 'After an activity',
                    child: Text(
                      'Feeling lighter gives that kind of activity a small boost. Feeling heavier lowers its priority slightly. Skipping or leaving feedback blank has no effect.',
                      style: TextStyle(color: colors.mutedInk, height: 1.5),
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    'Privacy and sharing',
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                      color: colors.ink,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Your choices and phone patterns stay on this device. You decide what Sol remembers.',
                    style: TextStyle(color: colors.mutedInk, height: 1.5),
                  ),
                  const SizedBox(height: 14),
                  DetailDisclosure(title: 'Phone patterns', child: _phone()),
                  DetailDisclosure(
                    title: 'What Sol can see',
                    child: _moments(),
                  ),
                  DetailDisclosure(title: 'What stays out', child: _never()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _doing() {
    final m = profile.momentum;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (profile.totalAnswered > 0)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${profile.totalAccepted} accepted of '
                '${profile.totalAnswered} answered, and how each kind '
                'has gone:',
                style: const TextStyle(
                  fontSize: 13,
                  height: 1.4,
                  fontWeight: FontWeight.w700,
                  color: kitSoft,
                ),
              ),
              const SizedBox(height: 14),
              for (final entry in profile.typeAcceptance.entries)
                _TypeRow(
                  type: entry.key,
                  typeName: _typeLabel(entry.key),
                  acceptance: entry.value,
                ),
            ],
          )
        else
          const _InfoRow(
            icon: Icons.hourglass_empty_rounded,
            color: kitAmber,
            text: 'No ideas answered yet. Accept or turn down a few.',
          ),
        const SizedBox(height: 10),
        Text(
          '${m.checkInsLast14Days} check-ins · ${m.restDaysLast14Days} rest days in the last 14 days',
        ),
      ],
    );
  }

  Widget _engine() {
    final engine = profile.engineState;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (engine.daysLeftOfStarterTour > 0) ...[
          _Meter(
            value:
                1 -
                engine.daysLeftOfStarterTour /
                    RecommendationEngine.starterTourDays,
            color: _green,
          ),
          const SizedBox(height: 8),
          _InfoRow(
            icon: Icons.route_rounded,
            color: _green,
            text:
                'Starter tour: short, easy ideas while Solace learns. '
                '${engine.daysLeftOfStarterTour} '
                '${engine.daysLeftOfStarterTour == 1 ? 'day' : 'days'} left.',
          ),
        ] else ...[
          _Meter(
            value: engine.exploreShare,
            marker: engine.exploreTargetShare,
            color: _blue,
          ),
          const SizedBox(height: 8),
          _InfoRow(
            icon: Icons.explore_outlined,
            color: _blue,
            text:
                'Recently ${(engine.exploreShare * 100).round()}% new to you; '
                'target about ${(engine.exploreTargetShare * 100).round()}%.',
          ),
        ],
        const SizedBox(height: 12),
        if (engine.typesClearingGate.isNotEmpty) ...[
          const _InfoRow(
            icon: Icons.verified_outlined,
            color: kitAmber,
            text: 'Ready to offer from experience:',
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final name in engine.typesClearingGate)
                Text('• ${_typeLabelFromName(name)}'),
            ],
          ),
        ] else
          const _InfoRow(
            icon: Icons.verified_outlined,
            color: kitMuted,
            text: 'No type has enough history yet. Still exploring.',
          ),
        if (engine.effortCapped) ...[
          const SizedBox(height: 12),
          const _InfoRow(
            icon: Icons.speed_rounded,
            color: kitCoral,
            text: 'A recent "too hard" keeps ideas gentle for two weeks.',
          ),
        ],
      ],
    );
  }

  Widget _hidden() {
    if (profile.engineState.hiddenCount == 0) {
      return const _InfoRow(
        icon: Icons.visibility_outlined,
        color: _green,
        text: 'Nothing hidden. The whole library can be offered.',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (profile.neverSuggestedTypes.isNotEmpty)
          _InfoRow(
            icon: Icons.visibility_off_outlined,
            color: kitCoral,
            text:
                'Asked not to see: '
                '${profile.neverSuggestedTypes.join(', ')}. '
                'Stays out until your baseline changes.',
          ),
        if (profile.shelvedActivities.isNotEmpty) ...[
          if (profile.neverSuggestedTypes.isNotEmpty)
            const SizedBox(height: 12),
          const _InfoRow(
            icon: Icons.inventory_2_outlined,
            color: kitMuted,
            text: 'Turned down three times, now shelved:',
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final activity in profile.shelvedActivities)
                Text('• ${activity.title}'),
            ],
          ),
        ],
      ],
    );
  }

  Widget _shapes() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _InfoRow(
          icon: Icons.schedule_rounded,
          color: _blue,
          text:
              'Time of day and your sleep hours. Late or just after waking, '
              'ideas get smaller and gentler.',
        ),
        const SizedBox(height: 12),
        const _InfoRow(
          icon: Icons.mood_outlined,
          color: kitAmber,
          text:
              'Your latest mood word and recent days. A lower stretch means '
              'shorter ideas first.',
        ),
        const SizedBox(height: 12),
        const _InfoRow(
          icon: Icons.sentiment_neutral_rounded,
          color: _blue,
          text:
              'If you allow readings, an estimated mood can contribute to recent trends. Your own mood or correction takes priority.',
        ),
        if (signals.phonePatterns == PhoneSignal.on) ...[
          const SizedBox(height: 12),
          const _InfoRow(
            icon: Icons.phone_android_rounded,
            color: _green,
            text:
                'A short night from phone use can count too. It only makes '
                'ideas gentler.',
          ),
        ],
        const SizedBox(height: 12),
        const _InfoRow(
          icon: Icons.info_outline_rounded,
          color: kitMuted,
          text:
              'A rough reading and a nudge, never a diagnosis. With only the '
              'clock to go on, Solace says so.',
        ),
      ],
    );
  }

  Widget _phone() {
    final text = switch (signals.phonePatterns) {
      PhoneSignal.off => 'Off. Solace reads nothing from your phone.',
      PhoneSignal.needsAccess =>
        'Allowed, but Android usage access is off. Nothing is read.',
      PhoneSignal.on =>
        'On. Reads screen time, active hours, estimated night and app kinds. Stays on this phone.',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          text,
          style: const TextStyle(
            fontSize: 15,
            height: 1.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 14),
        const _InfoRow(
          icon: Icons.person_outline_rounded,
          color: _blue,
          text:
              'Compared only with your own last few weeks, never with '
              'anyone else.',
        ),
        const SizedBox(height: 10),
        const _InfoRow(
          icon: Icons.chat_bubble_outline_rounded,
          color: kitAmber,
          text:
              'If several patterns shift, Solace may ask once if anything is '
              'going on. Weekly at most; can be turned off.',
        ),
        const SizedBox(height: 10),
        const _InfoRow(
          icon: Icons.apps_rounded,
          color: _green,
          text:
              'Only app-kind totals are kept, not app names, unless you choose.',
        ),
      ],
    );
  }

  Widget _moments() {
    final kept = signals.keptMoments;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _InfoRow(
          icon: Icons.favorite_border_rounded,
          color: kitCoral,
          text:
              'Solace may ask to remember something good. Only your yes keeps '
              'it; hard topics are never offered.',
        ),
        const SizedBox(height: 12),
        _InfoRow(
          icon: Icons.bookmark_border_rounded,
          color: kept == 0 ? kitMuted : kitAmber,
          text: kept == 0
              ? 'No moments are kept right now.'
              : '$kept ${kept == 1 ? 'moment is' : 'moments are'} kept, in '
                    'your own words.',
        ),
        const SizedBox(height: 12),
        _InfoRow(
          icon: signals.snippetShared
              ? Icons.send_rounded
              : Icons.do_not_disturb_on_outlined,
          color: signals.snippetShared ? _blue : kitMuted,
          text: signals.snippetShared
              ? 'Sol is told a short note about how you like things.'
              : 'Sol is told nothing beyond the conversation.',
        ),
        const SizedBox(height: 12),
        _InfoRow(
          icon: signals.momentsShared
              ? Icons.send_rounded
              : Icons.do_not_disturb_on_outlined,
          color: signals.momentsShared ? _blue : kitMuted,
          text: signals.momentsShared
              ? 'Sol is told your few most recent kept moments.'
              : 'Sol is not told your moments.',
        ),
        const SizedBox(height: 12),
        const _InfoRow(
          icon: Icons.manage_search_rounded,
          color: kitMuted,
          text:
              'What Sol remembers shows what would be sent, and where to change '
              'or delete it.',
        ),
      ],
    );
  }

  Widget _never() {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _InfoRow(
          icon: Icons.apps_outage_rounded,
          color: kitCoral,
          text: 'Messages from other apps and your location.',
        ),
        SizedBox(height: 12),
        _InfoRow(
          icon: Icons.mic_off_outlined,
          color: kitCoral,
          text:
              'Microphone or camera, except during a voice or video check-in, '
              'voice message or call.',
        ),
        SizedBox(height: 12),
        _InfoRow(
          icon: Icons.quiz_outlined,
          color: kitCoral,
          text:
              'Your questionnaire answers and scores stay on this device. They are never sent to Sol.',
        ),
        SizedBox(height: 12),
        _InfoRow(
          icon: Icons.groups_outlined,
          color: kitCoral,
          text: 'Anything that compares you with other people.',
        ),
      ],
    );
  }
}

const _green = Color(0xFF4F9D76);
const _blue = Color(0xFF6E73C8);

/// One point in an expanded explanation.
class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.icon, required this.color, required this.text});

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 21),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 15,
              height: 1.5,
              color: SolaceColors.from(context).mutedInk,
            ),
          ),
        ),
      ],
    );
  }
}

/// A slim filled bar, with an optional tick for a target.
class _Meter extends StatelessWidget {
  const _Meter({required this.value, required this.color, this.marker});

  final double value;
  final double? marker;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        return SizedBox(
          height: 14,
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              Container(
                height: 8,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              AnimatedContainer(
                duration: const Duration(milliseconds: 500),
                curve: Curves.easeOutCubic,
                height: 8,
                width: w * value.clamp(0.0, 1.0),
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              if (marker != null)
                Positioned(
                  left: (w * marker!.clamp(0.0, 1.0) - 1.5).clamp(0.0, w - 3),
                  child: Container(
                    width: 3,
                    height: 14,
                    decoration: BoxDecoration(
                      color: kitInk,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// The interactive demo: change a pretend situation, watch the rules respond.
/// Built from the engine's own constants; it shows the rules, not a forecast.
class _TryIt extends StatefulWidget {
  const _TryIt();

  @override
  State<_TryIt> createState() => _TryItState();
}

class _TryItState extends State<_TryIt> {
  CapacityLevel _capacity = CapacityLevel.high;
  bool _tooHard = false;
  bool _noMovement = false;

  @override
  Widget build(BuildContext context) {
    final demo = DecisionDemo(
      capacity: _capacity,
      recentTooHard: _tooHard,
      avoidedMovement: _noMovement,
    );
    final max = demo.maxMinutes;
    final colors = SolaceColors.from(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(child: Text('Energy')),
            DropdownButton<CapacityLevel>(
              key: const ValueKey('demo-level'),
              value: _capacity,
              items: const [
                DropdownMenuItem(value: CapacityLevel.low, child: Text('Low')),
                DropdownMenuItem(
                  value: CapacityLevel.medium,
                  child: Text('Medium'),
                ),
                DropdownMenuItem(
                  value: CapacityLevel.high,
                  child: Text('Plenty'),
                ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _capacity = value);
              },
            ),
          ],
        ),
        CheckboxListTile(
          key: const ValueKey('demo-hard'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('Marked an idea too hard'),
          value: _tooHard,
          onChanged: (value) => setState(() => _tooHard = value ?? false),
        ),
        CheckboxListTile(
          key: const ValueKey('demo-nomove'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('Hide movement'),
          value: _noMovement,
          onChanged: (value) => setState(() => _noMovement = value ?? false),
        ),
        const SizedBox(height: 12),
        Semantics(
          liveRegion: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DefaultTextStyle(
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                  color: colors.bannerInk,
                ),
                child: Wrap(
                  spacing: 12,
                  children: [
                    Text(
                      max == null ? 'Any length' : 'Up to $max min',
                      key: const ValueKey('demo-length'),
                    ),
                    Text(
                      demo.gentleEffortOnly
                          ? 'Gentle effort only'
                          : 'Any effort',
                      key: const ValueKey('demo-effort'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                demo.leansGentleKinds
                    ? 'A small boost for ${demo.leaned.map(_typeLabel).join(', ')}.'
                    : 'No activity type gets a boost.',
                key: const ValueKey('demo-kinds-note'),
              ),
              Text(
                demo.kindsInPlay.contains(ActivityType.movement)
                    ? 'Movement is available.'
                    : 'Movement is excluded.',
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Text(
          'Example only. Your settings stay the same.',
          style: TextStyle(color: colors.mutedInk),
        ),
      ],
    );
  }
}

IconData _typeIcon(ActivityType type) => switch (type) {
  ActivityType.movement => Icons.directions_walk_rounded,
  ActivityType.social => Icons.people_outline_rounded,
  ActivityType.creative => Icons.brush_outlined,
  ActivityType.nature => Icons.park_outlined,
  ActivityType.mindfulness => Icons.self_improvement_rounded,
  ActivityType.learning => Icons.menu_book_outlined,
  ActivityType.productivity => Icons.checklist_rounded,
};

class _Preferences extends StatelessWidget {
  const _Preferences({required this.profile});

  final BehavioralProfile profile;

  @override
  Widget build(BuildContext context) {
    final preferences = profile.preferences;
    final rows = <(String, IconData, Color, List<String>)>[
      (
        'You like',
        Icons.favorite_border_rounded,
        kitCoral,
        preferences.preferredActivities,
      ),
      ('Within', Icons.timelapse_rounded, _blue, preferences.constraints),
      (
        'Tone',
        Icons.chat_bubble_outline_rounded,
        _green,
        preferences.interactionPreferences,
      ),
      (
        'Never suggest',
        Icons.block_rounded,
        kitMuted,
        preferences.neverSuggest,
      ),
    ];
    if (!rows.any((row) => row.$4.isNotEmpty)) {
      return const _InfoRow(
        icon: Icons.tune_rounded,
        color: kitMuted,
        text: 'No preferences recorded yet.',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (label, icon, color, values) in rows)
          if (values.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, color: color, size: 21),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$label:',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: kitInk,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [for (final value in values) Text(value)],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        for (final leaning in profile.baseline.leanings)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _InfoRow(
              icon: Icons.checklist_rounded,
              color: _blue,
              text: 'From your short check: ${leaning.description}',
            ),
          ),
        if (!profile.preferences.completed)
          const _InfoRow(
            icon: Icons.pending_outlined,
            color: kitAmber,
            text: 'Not finished yet. Editorial picks are used until then.',
          ),
      ],
    );
  }
}

class _TypeRow extends StatelessWidget {
  const _TypeRow({
    required this.type,
    required this.typeName,
    required this.acceptance,
  });

  final ActivityType type;
  final String typeName;
  final TypeAcceptance acceptance;

  @override
  Widget build(BuildContext context) {
    final decided = acceptance.completed + acceptance.declined > 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Icon(_typeIcon(type), color: kitAmber, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  typeName,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: kitInk,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  acceptance.subtitle,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: kitSoft,
                  ),
                ),
                if (decided) ...[
                  const SizedBox(height: 6),
                  _Meter(value: acceptance.completionShare, color: kitAmber),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _typeLabel(ActivityType type) => switch (type) {
  ActivityType.movement => 'Movement',
  ActivityType.social => 'Social',
  ActivityType.creative => 'Creative',
  ActivityType.nature => 'Nature',
  ActivityType.mindfulness => 'Mindfulness',
  ActivityType.learning => 'Learning',
  ActivityType.productivity => 'Productivity',
};

String _typeLabelFromName(String name) {
  for (final type in ActivityType.values) {
    if (type.name == name) return _typeLabel(type);
  }
  return name;
}
