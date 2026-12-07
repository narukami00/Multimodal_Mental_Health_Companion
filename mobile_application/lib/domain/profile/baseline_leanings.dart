import '../../core/models/activity.dart';
import '../../core/models/user_profile.dart';
import 'quiz_bank.dart';

/// What the baseline check suggests trying first.
///
/// Each one is a small tilt in which ideas come up early, not a label: it is never used as the reason for a
/// suggestion, and the person's own responses to ideas outweigh it as they build up (see the recommendation engine).
/// The mapping follows the usual first steps for each pattern: calming and breathing exercises for worry, small active
/// and pleasant activities for low mood (behavioural activation), expressive activities for people who tend to keep
/// feelings in, and reappraisal practice for people who rarely reframe.
enum BaselineLeaning {
  /// GAD-7 at or above the moderate threshold.
  calmWorry('Calming and breathing ideas come up a little sooner.'),

  /// PHQ-9 at or above the moderate threshold.
  liftMood('Small, easy ideas that get you moving or outside come up a little sooner.'),

  /// High ERQ-S suppression: tends to keep feelings in.
  expressFeelings('Creative ideas that let feelings out come up a little sooner.'),

  /// Low ERQ-S reappraisal: rarely reframes a situation.
  reframeThoughts('Ideas for looking at a situation another way come up a little sooner.');

  const BaselineLeaning(this.description);

  /// One plain line for the "How Solace decides" page. It says what changes, never what was measured.
  final String description;

  /// Whether [activity] is the kind of idea this leaning brings forward.
  bool favours(Activity activity) {
    return switch (this) {
      BaselineLeaning.calmWorry =>
        activity.type == ActivityType.mindfulness || _calmingGuides.contains(activity.guide),
      BaselineLeaning.liftMood =>
        activity.effort == ActivityEffort.low && _activeTypes.contains(activity.type),
      BaselineLeaning.expressFeelings => activity.type == ActivityType.creative,
      BaselineLeaning.reframeThoughts =>
        activity.guide == ExerciseGuide.reframe || activity.guide == ExerciseGuide.gratitude,
    };
  }

  static const _calmingGuides = {
    ExerciseGuide.breathing,
    ExerciseGuide.longExhale,
    ExerciseGuide.boxBreathing,
    ExerciseGuide.grounding,
  };
  static const _activeTypes = {ActivityType.movement, ActivityType.nature, ActivityType.social};
}

/// The leanings a profile's baseline answers give, in a stable order. Empty when nothing was answered or skipped.
abstract final class BaselineLeanings {
  /// GAD-7 and PHQ-9: the conventional "moderate" cut-off (10), as in [prefersGentleStart].
  static const moderateThreshold = 10;

  /// ERQ-S answers run 0-6 ("Strongly disagree" to "Strongly agree"). Population means sit near 3.7 for reappraisal
  /// and 2.4 for suppression on this scale, with a spread of about 1.1, so roughly one spread past the mean is used.
  static const highSuppressionMean = 4.0;
  static const lowReappraisalMean = 2.5;

  static const _reappraisalItems = ['erq_s_1', 'erq_s_2', 'erq_s_3'];
  static const _suppressionItems = ['erq_s_4', 'erq_s_5', 'erq_s_6'];

  static Set<BaselineLeaning> of(UserProfile profile) {
    final leanings = <BaselineLeaning>{};
    final anxiety = scoreFor(profile, QuizBlock.gad7);
    final mood = scoreFor(profile, QuizBlock.phq9);
    if (anxiety != null && anxiety >= moderateThreshold) leanings.add(BaselineLeaning.calmWorry);
    if (mood != null && mood >= moderateThreshold) leanings.add(BaselineLeaning.liftMood);
    final suppression = _mean(profile.erqSAnswers, _suppressionItems);
    if (suppression != null && suppression >= highSuppressionMean) leanings.add(BaselineLeaning.expressFeelings);
    final reappraisal = _mean(profile.erqSAnswers, _reappraisalItems);
    if (reappraisal != null && reappraisal <= lowReappraisalMean) leanings.add(BaselineLeaning.reframeThoughts);
    return leanings;
  }

  /// Whether any of [leanings] brings [activity] forward.
  static bool favours(Set<BaselineLeaning> leanings, Activity activity) =>
      leanings.any((leaning) => leaning.favours(activity));

  static double? _mean(Map<String, int> answers, List<String> items) {
    if (items.any((id) => !answers.containsKey(id))) return null;
    return items.map((id) => answers[id]!).reduce((a, b) => a + b) / items.length;
  }
}
