import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/activity.dart';
import 'package:solace_mobile/core/models/suggestion_record.dart';
import 'package:solace_mobile/core/models/user_profile.dart';
import 'package:solace_mobile/data/repositories/asset_activity_library_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_profile_repository.dart';
import 'package:solace_mobile/domain/profile/baseline_leanings.dart';
import 'package:solace_mobile/domain/recommendations/recommendation_engine.dart';
import 'package:solace_mobile/features/profile/profile_controller.dart';
import 'package:solace_mobile/features/suggestions/suggestion_context.dart';

Map<String, int> _same(String prefix, int count, int value) => {
  for (var i = 1; i <= count; i++) '${prefix}_$i': value,
};

/// ERQ-S answers on its 0-6 scale: items 1-3 reappraisal, 4-6 suppression.
Map<String, int> _erq({required int reappraisal, required int suppression}) => {
  for (var i = 1; i <= 3; i++) 'erq_s_$i': reappraisal,
  for (var i = 4; i <= 6; i++) 'erq_s_$i': suppression,
};

const _typical = UserProfile();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BaselineLeanings.of', () {
    test('gives nothing before the check is answered', () {
      expect(BaselineLeanings.of(_typical), isEmpty);
    });

    test('worry and low mood at the moderate threshold each bring their kind forward', () {
      final worried = UserProfile(gad7Answers: _same('gad7', 7, 2)); // 14
      final low = UserProfile(phq9Answers: _same('phq9', 9, 1)); // 9: just under
      final lower = UserProfile(phq9Answers: {..._same('phq9', 9, 1), 'phq9_1': 2}); // 10

      expect(BaselineLeanings.of(worried), {BaselineLeaning.calmWorry});
      expect(BaselineLeanings.of(low), isEmpty);
      expect(BaselineLeanings.of(lower), {BaselineLeaning.liftMood});
    });

    test('reads the two emotion-regulation habits separately', () {
      final keepsItIn = UserProfile(erqSAnswers: _erq(reappraisal: 4, suppression: 5));
      final rarelyReframes = UserProfile(erqSAnswers: _erq(reappraisal: 1, suppression: 2));
      final usual = UserProfile(erqSAnswers: _erq(reappraisal: 4, suppression: 2));

      expect(BaselineLeanings.of(keepsItIn), {BaselineLeaning.expressFeelings});
      expect(BaselineLeanings.of(rarelyReframes), {BaselineLeaning.reframeThoughts});
      expect(BaselineLeanings.of(usual), isEmpty);
    });
  });

  group('the getting-to-know-you period counts days the app was used', () {
    test('counts earlier active days, not calendar days since install', () {
      final now = DateTime(2026, 12, 20, 9);
      final profile = UserProfile(
        firstRunAt: DateTime(2026, 12, 1),
        // Two days of use, then twelve days away, then today.
        activeDays: const ['2026-12-01', '2026-12-02', '2026-12-20'],
      );

      expect(profileAgeInDays(profile, now: now), 2);
      expect(profileAgeInDays(UserProfile(firstRunAt: DateTime(2026, 12, 1)), now: now), 19);
    });

    test('an update seeds the active days from earlier check-ins, so nobody restarts the tour', () async {
      final controller = ProfileController(repository: InMemoryProfileRepository());
      await controller.load();
      final now = DateTime(2026, 12, 20, 9);
      await controller.markActive(
        now: now,
        seedDays: [DateTime(2026, 12, 3, 8), DateTime(2026, 12, 3, 21), DateTime(2026, 12, 5)],
      );

      expect(controller.profile.activeDays, ['2026-12-03', '2026-12-05', '2026-12-20']);

      await controller.markActive(now: now.add(const Duration(hours: 3)), seedDays: [DateTime(2026, 11, 1)]);
      // Same day again, and the seed is only used once.
      expect(controller.profile.activeDays, ['2026-12-03', '2026-12-05', '2026-12-20']);
    });
  });

  group('a fortnight of the starter tour on the real library', () {
    late List<Activity> library;

    setUpAll(() async {
      library = await AssetActivityLibraryRepository().load();
    });

    List<Activity> tour(UserProfile profile) {
      const engine = RecommendationEngine();
      var history = <SuggestionRecord>[];
      final picks = <Activity>[];
      for (var day = 0; day < 14; day++) {
        final now = DateTime(2026, 9, 1, 10).add(Duration(days: day));
        final pick = engine.choose(
          activities: library,
          profile: profile,
          context: RecommendationContext(profileAgeDays: day, leanings: BaselineLeanings.of(profile)),
          history: history,
          now: now,
        )!;
        picks.add(pick.activity);
        history = [
          ...history,
          SuggestionRecord(id: 'd$day', activityId: pick.activity.id, shownAt: now, contextTags: const [], proactive: true),
        ];
      }
      return picks;
    }

    test('brings each leaning\'s ideas forward and still wanders across kinds', () {
      final profiles = {
        BaselineLeaning.calmWorry: UserProfile(gad7Answers: _same('gad7', 7, 2)),
        BaselineLeaning.liftMood: UserProfile(phq9Answers: _same('phq9', 9, 2)),
        BaselineLeaning.expressFeelings: UserProfile(erqSAnswers: _erq(reappraisal: 4, suppression: 5)),
        BaselineLeaning.reframeThoughts: UserProfile(erqSAnswers: _erq(reappraisal: 1, suppression: 2)),
      };
      final plain = tour(_typical);
      final results = <String, Object>{};

      for (final entry in profiles.entries) {
        final leaning = entry.key;
        final withQuiz = tour(entry.value);
        final before = plain.where(leaning.favours).length;
        final after = withQuiz.where(leaning.favours).length;
        final firstBefore = plain.indexWhere(leaning.favours);
        final firstAfter = withQuiz.indexWhere(leaning.favours);
        results[leaning.name] = {
          'favoured_of_14_without_quiz': before,
          'favoured_of_14_with_quiz': after,
          'first_day_without_quiz': firstBefore + 1,
          'first_day_with_quiz': firstAfter + 1,
          'kinds_seen_with_quiz': withQuiz.map((a) => a.type).toSet().length,
        };

        expect(after, greaterThanOrEqualTo(before), reason: '$leaning');
        // Still a tour: no kind twice in a row, and at least five kinds in the fortnight.
        for (var i = 1; i < withQuiz.length; i++) {
          expect(withQuiz[i].type, isNot(withQuiz[i - 1].type), reason: '$leaning day ${i + 1}');
        }
        expect(withQuiz.map((a) => a.type).toSet().length, greaterThanOrEqualTo(5), reason: '$leaning');
      }
      // Kept as a record for the improvement log.
      // ignore: avoid_print
      print('LEANING_TOUR ${jsonEncode(results)}');
      final rows = results.values.cast<Map<String, Object>>();
      expect(
        rows.map((r) => r['favoured_of_14_with_quiz']! as int).reduce((a, b) => a + b),
        greaterThan(rows.map((r) => r['favoured_of_14_without_quiz']! as int).reduce((a, b) => a + b)),
      );
    });
  });
}
