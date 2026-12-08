import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/day_key.dart';
import 'package:solace_mobile/core/models/daily_features.dart';
import 'package:solace_mobile/domain/footprint/sol_usage_hint_policy.dart';
import 'package:solace_mobile/domain/footprint/top_apps_summary.dart';
import 'package:solace_mobile/domain/goals/goals.dart';

DailyFeatures _dayRow(
  DateTime day, {
  int screenOn = 260,
  List<AppUsage>? topApps,
  int? sleepMinutes,
  int? sleepStart,
  int? sleepEnd,
}) => DailyFeatures(
  dayKey: dayKey(day),
  sources: const {'usage', 'usageFinal'},
  screenOnMinutes: screenOn,
  topApps: topApps,
  estimatedSleepMinutes: sleepMinutes,
  estimatedSleepStartMinute: sleepStart,
  estimatedSleepEndMinute: sleepEnd,
);

void main() {
  final now = DateTime(2026, 12, 8, 9, 30);

  group('summarizeTopApps', () {
    test('aggregates within window and averages by days with app names', () {
      final rows = [
        // 3 days with app names inside last 7 days
        _dayRow(
          DateTime(2026, 12, 7),
          screenOn: 240,
          topApps: const [
            AppUsage(name: 'YouTube', minutes: 120),
            AppUsage(name: 'Instagram', minutes: 60),
          ],
        ),
        _dayRow(
          DateTime(2026, 12, 6),
          screenOn: 200,
          topApps: const [
            AppUsage(name: 'YouTube', minutes: 90),
            AppUsage(name: 'Reddit', minutes: 50),
          ],
        ),
        // Day without app names should not dilute the daily average.
        _dayRow(DateTime(2026, 12, 5), screenOn: 300),
        // Outside 7-day window, inside 14-day window.
        _dayRow(
          DateTime(2026, 11, 28),
          screenOn: 180,
          topApps: const [AppUsage(name: 'Instagram', minutes: 150)],
        ),
      ];

      final week = summarizeTopApps(rows, now, windowDays: 7);
      expect(week.daysWithAppNames, 2);
      expect(week.apps.first.name, 'YouTube');
      expect(week.apps.first.totalMinutes, 210);
      expect(week.apps.first.dailyAverageMinutes, 105);
      expect(week.totalScreenMinutes, 440);
      expect(week.otherMinutes, 440 - (210 + 60 + 50));

      final twoWeeks = summarizeTopApps(rows, now, windowDays: 14);
      expect(twoWeeks.daysWithAppNames, 3);
      expect(twoWeeks.apps.map((a) => a.name).toList(), [
        'Instagram',
        'YouTube',
        'Reddit',
      ]);
    });

    test('filters out phone launchers, system UI, and Solace itself', () {
      final rows = [
        _dayRow(
          DateTime(2026, 12, 7),
          screenOn: 300,
          topApps: const [
            AppUsage(name: 'One UI Home', minutes: 140),
            AppUsage(name: 'Solace', minutes: 70),
            AppUsage(name: 'System UI', minutes: 20),
            AppUsage(name: 'Reddit', minutes: 55),
            AppUsage(name: 'YouTube', minutes: 45),
          ],
        ),
      ];

      final week = summarizeTopApps(rows, now, windowDays: 7);
      expect(week.apps.map((a) => a.name).toList(), ['Reddit', 'YouTube']);
    });
  });

  group('evaluateSolUsageHint', () {
    List<DailyFeatures> fourteenMissedDays() => [
      for (var back = 14; back >= 1; back--)
        _dayRow(
          DateTime(2026, 12, 8 - back),
          screenOn: 280,
          topApps: const [
            AppUsage(name: 'YouTube', minutes: 130),
            AppUsage(name: 'Chrome', minutes: 40),
          ],
        ),
    ];

    const screenGoal = Goal(
      id: 'g-screen',
      measure: GoalMeasure.screenTime,
      target: 180,
      createdDay: '2026-11-20',
    );

    const pickupGoal = Goal(
      id: 'g-pickups',
      measure: GoalMeasure.pickups,
      target: 40,
      createdDay: '2026-11-20',
    );

    test('never fires when hintsEnabled is false', () {
      final decision = evaluateSolUsageHint(
        hintsEnabled: false,
        keepsAppNames: true,
        rows: fourteenMissedDays(),
        goals: const [screenGoal],
        restDays: const {},
        now: now,
        state: SolUsageHintState.empty,
        nextRoll: () => 0.0,
      );
      expect(decision.hint, isNull);
    });

    test('waits for 14 days of app names before screen-time hint fires', () {
      final thirteenDays = fourteenMissedDays().sublist(1);
      final decision = evaluateSolUsageHint(
        hintsEnabled: true,
        keepsAppNames: true,
        rows: thirteenDays,
        goals: const [screenGoal],
        restDays: const {},
        now: now,
        state: SolUsageHintState.empty,
        nextRoll: () => 0.1,
      );
      expect(decision.hint, isNull);
    });

    test('ignores non-screen-time goals like pickups', () {
      final decision = evaluateSolUsageHint(
        hintsEnabled: true,
        keepsAppNames: true,
        rows: fourteenMissedDays(),
        goals: const [pickupGoal],
        restDays: const {},
        now: now,
        state: SolUsageHintState.empty,
        nextRoll: () => 0.1,
      );
      expect(decision.hint, isNull);
    });

    test('fires screen-time + top-app hint on 50/50 pass and enforces cooldown', () {
      final rows = fourteenMissedDays();
      final hit = evaluateSolUsageHint(
        hintsEnabled: true,
        keepsAppNames: true,
        rows: rows,
        goals: const [screenGoal],
        restDays: const {},
        now: now,
        state: SolUsageHintState.empty,
        nextRoll: () => 0.25,
      );
      expect(hit.hint?.kind, SolHintKind.screenTimeGoal);
      expect(hit.hint?.text, contains('YouTube'));
      expect(hit.stateChanged, isTrue);

      // Same-day reconnect reuses today's hint without re-rolling.
      var rolledAgain = false;
      final sameDay = evaluateSolUsageHint(
        hintsEnabled: true,
        keepsAppNames: true,
        rows: rows,
        goals: const [screenGoal],
        restDays: const {},
        now: now.add(const Duration(hours: 2)),
        state: hit.nextState,
        nextRoll: () {
          rolledAgain = true;
          return 0.99;
        },
      );
      expect(rolledAgain, isFalse);
      expect(sameDay.hint?.text, hit.hint?.text);

      // Turning off app names immediately clears a cached screen-time hint.
      final revoked = evaluateSolUsageHint(
        hintsEnabled: true,
        keepsAppNames: false,
        rows: rows,
        goals: const [screenGoal],
        restDays: const {},
        now: now.add(const Duration(hours: 3)),
        state: hit.nextState,
        nextRoll: () => 0.0,
      );
      expect(revoked.hint, isNull);

      // Three days later: still inside 7-day screen-time cooldown.
      final cooldown = evaluateSolUsageHint(
        hintsEnabled: true,
        keepsAppNames: true,
        rows: rows,
        goals: const [screenGoal],
        restDays: const {},
        now: now.add(const Duration(days: 3)),
        state: hit.nextState,
        nextRoll: () => 0.0,
      );
      expect(cooldown.hint, isNull);
    });

    test('stays quiet when 50/50 roll misses', () {
      final miss = evaluateSolUsageHint(
        hintsEnabled: true,
        keepsAppNames: true,
        rows: fourteenMissedDays(),
        goals: const [screenGoal],
        restDays: const {},
        now: now,
        state: SolUsageHintState.empty,
        nextRoll: () => 0.75,
      );
      expect(miss.hint, isNull);
      expect(miss.nextState.lastRolledDay, '2026-12-08');
    });

    test('sends most recent sleep estimate even when topAppNames is off', () {
      final rows = [
        _dayRow(
          DateTime(2026, 12, 8),
          sleepMinutes: 290, // 4h 50m -> notable (< 6h -> 50% threshold)
          sleepStart: 90, // 1:30 AM
          sleepEnd: 380, // 6:20 AM
        ),
      ];

      final hit = evaluateSolUsageHint(
        hintsEnabled: true,
        keepsAppNames: false,
        rows: rows,
        goals: const [],
        restDays: const {},
        now: now,
        state: SolUsageHintState.empty,
        nextRoll: () => 0.40,
      );
      expect(hit.hint?.kind, SolHintKind.recentSleep);
      expect(hit.hint?.text, contains('1:30 AM'));
      expect(hit.hint?.text, contains('6:20 AM'));
      expect(hit.hint?.text, contains('estimate'));
    });

    test('uses lower 25% threshold on an ordinary sleep night', () {
      final rows = [
        _dayRow(
          DateTime(2026, 12, 8),
          sleepMinutes: 460, // 7h 40m -> ordinary
          sleepStart: 23 * 60,
          sleepEnd: 6 * 60 + 40,
        ),
      ];

      final miss = evaluateSolUsageHint(
        hintsEnabled: true,
        keepsAppNames: false,
        rows: rows,
        goals: const [],
        restDays: const {},
        now: now,
        state: SolUsageHintState.empty,
        nextRoll: () => 0.35,
      );
      expect(miss.hint, isNull);

      final hit = evaluateSolUsageHint(
        hintsEnabled: true,
        keepsAppNames: false,
        rows: rows,
        goals: const [],
        restDays: const {},
        now: now,
        state: SolUsageHintState.empty,
        nextRoll: () => 0.10,
      );
      expect(hit.hint?.kind, SolHintKind.recentSleep);
    });
  });
}
