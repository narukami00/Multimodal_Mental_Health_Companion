import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/day_key.dart';
import 'package:solace_mobile/core/models/session_record.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/domain/insights/weekly_recap.dart';
import 'package:solace_mobile/domain/rhythm/reminder_lapse_policy.dart';

// 8 March 2026 is the US spring-forward day: in zones that change clocks, the local day is 23 hours long.
// These cases use late-evening and just-after-midnight times, which a 24-hour difference gets wrong.
void main() {
  group('calendarDaysBetween', () {
    test('counts calendar days regardless of the time of day', () {
      expect(calendarDaysBetween(DateTime(2026, 3, 7, 23, 30), DateTime(2026, 3, 9, 0, 30)), 2);
      expect(calendarDaysBetween(DateTime(2026, 3, 7, 0, 5), DateTime(2026, 3, 7, 23, 55)), 0);
    });

    test('spans the clock change in March and November without losing a day', () {
      expect(calendarDaysBetween(DateTime(2026, 3, 1, 23), DateTime(2026, 3, 9, 0, 30)), 8);
      expect(calendarDaysBetween(DateTime(2026, 10, 31, 23, 30), DateTime(2026, 11, 2, 0, 10)), 2);
    });

    test('is negative when the second date is earlier', () {
      expect(calendarDaysBetween(DateTime(2026, 3, 9, 1), DateTime(2026, 3, 7, 23)), -2);
    });
  });

  test('a spring-forward week keeps each late-evening entry on its own day', () {
    final now = DateTime(2026, 3, 18, 10);
    SessionRecord entry(DateTime at) => SessionRecord(
          id: at.toIso8601String(),
          createdAt: at,
          mode: CaptureMode.text,
          mood: 'Steady',
        );
    final recaps = weeklyRecaps(
      [
        entry(DateTime(2026, 3, 7, 23, 30)), // Saturday, before the change
        entry(DateTime(2026, 3, 8, 23, 30)), // Sunday, after the change
      ],
      const [],
      now,
    );
    final week = recaps.firstWhere((r) => r.weekStart == DateTime(2026, 3, 2));
    expect(week.dayHasEntry, [false, false, false, false, false, true, true]);
  });

  test('reminder lapse counts whole calendar days across the clock change', () {
    expect(ReminderLapsePolicy.daysSince(DateTime(2026, 3, 1, 23, 30), now: DateTime(2026, 3, 15, 0, 30)), 14);
    expect(ReminderLapsePolicy.shouldPauseReminder(ReminderLapsePolicy.daysSince(DateTime(2026, 3, 1, 23, 30), now: DateTime(2026, 3, 15, 0, 30))), isTrue);
    expect(ReminderLapsePolicy.daysSince(DateTime(2026, 3, 1, 23, 30), now: DateTime(2026, 3, 14, 23, 50)), 13);
  });
}
