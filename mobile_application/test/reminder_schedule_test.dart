import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/domain/rhythm/reminder_schedule.dart';

void main() {
  group('ReminderSchedule.nextOccurrence', () {
    // 7:35 AM, the time from the bug report.
    const morning = 7 * 60 + 35;

    test('fires later today when the time is still ahead', () {
      final now = DateTime(2026, 9, 26, 6, 0);
      final next = ReminderSchedule.nextOccurrence(morning, now: now);

      expect(next, DateTime(2026, 9, 26, 7, 35));
      expect(ReminderSchedule.isToday(morning, now: now), isTrue);
    });

    test('rolls to tomorrow once the time has passed', () {
      final now = DateTime(2026, 9, 26, 9, 0);
      final next = ReminderSchedule.nextOccurrence(morning, now: now);

      // The whole point of the fix: 7:35 means 7:35, not "whenever".
      expect(next, DateTime(2026, 9, 27, 7, 35));
      expect(ReminderSchedule.isToday(morning, now: now), isFalse);
    });

    test('rolls over at the exact moment rather than repeating', () {
      final now = DateTime(2026, 9, 26, 7, 35);
      final next = ReminderSchedule.nextOccurrence(morning, now: now);

      expect(next, DateTime(2026, 9, 27, 7, 35));
    });

    test('handles an evening time across the day boundary', () {
      const evening = 20 * 60 + 30;
      final now = DateTime(2026, 9, 26, 23, 0);
      final next = ReminderSchedule.nextOccurrence(evening, now: now);

      expect(next, DateTime(2026, 9, 27, 20, 30));
    });

    test('handles midnight without wrapping to the wrong day', () {
      final now = DateTime(2026, 9, 26, 12, 0);
      final next = ReminderSchedule.nextOccurrence(0, now: now);

      expect(next, DateTime(2026, 9, 27, 0, 0));
    });

    test('next occurrence is always in the future', () {
      const times = [0, 1, 7 * 60 + 35, 12 * 60, 20 * 60 + 30, 23 * 60 + 59];
      final now = DateTime(2026, 9, 26, 13, 17);

      for (final minutes in times) {
        expect(
          ReminderSchedule.nextOccurrence(minutes, now: now).isAfter(now),
          isTrue,
          reason: 'minutes=$minutes must schedule ahead of now',
        );
      }
    });
  });

  group('ReminderSchedule.upcomingRun', () {
    const evening = 21 * 60;

    test('covers the next fourteen days and no further', () {
      final now = DateTime(2026, 12, 1, 9, 0);
      final run = ReminderSchedule.upcomingRun(evening, days: 14, now: now);

      expect(run, hasLength(14));
      expect(run.first, DateTime(2026, 12, 1, 21, 0));
      expect(run.last, DateTime(2026, 12, 14, 21, 0));
    });

    test('starts tomorrow when the time has passed, and still ends inside the window', () {
      final now = DateTime(2026, 12, 1, 22, 0);
      final run = ReminderSchedule.upcomingRun(evening, days: 14, now: now);

      expect(run.first, DateTime(2026, 12, 2, 21, 0));
      expect(run, hasLength(13));
      expect(run.last, DateTime(2026, 12, 14, 21, 0));
    });

    test('keeps the wall-clock time across a month boundary', () {
      final now = DateTime(2026, 1, 25, 8, 0);
      final run = ReminderSchedule.upcomingRun(7 * 60 + 35, days: 14, now: now);

      expect(run.every((at) => at.hour == 7 && at.minute == 35), isTrue);
      expect(run.last, DateTime(2026, 2, 7, 7, 35));
    });
  });
}
