/// Pure scheduling maths for the daily reminder.
///
/// Kept free of Flutter and plugins so the "next reminder" label can be
/// computed and verified without a platform.
abstract final class ReminderSchedule {
  /// The next time the reminder will fire at [minutesPastMidnight].
  ///
  /// Today when that time is still ahead, otherwise tomorrow.
  static DateTime nextOccurrence(int minutesPastMidnight, {DateTime? now}) {
    final current = now ?? DateTime.now();
    final today = DateTime(
      current.year,
      current.month,
      current.day,
      (minutesPastMidnight ~/ 60) % 24,
      minutesPastMidnight % 60,
    );
    if (today.isAfter(current)) return today;
    return today.add(const Duration(days: 1));
  }

  /// The reminder times to register now: one a day from the next occurrence, for [days] calendar days counted from
  /// today. Registered as single notifications rather than one repeating alarm, so if the app is not opened again
  /// they simply run out and the reminder goes quiet on its own after the lapse period. Every launch extends the run.
  static List<DateTime> upcomingRun(int minutesPastMidnight, {int days = 14, DateTime? now}) {
    final current = now ?? DateTime.now();
    final hour = (minutesPastMidnight ~/ 60) % 24;
    final minute = minutesPastMidnight % 60;
    final run = <DateTime>[];
    for (var offset = 0; offset < days; offset++) {
      // Built from the calendar date, not by adding 24 hours, so a daylight-saving change cannot drift the time.
      final at = DateTime(current.year, current.month, current.day + offset, hour, minute);
      if (at.isAfter(current)) run.add(at);
    }
    return run;
  }

  /// Whether the reminder fires later today rather than tomorrow.
  static bool isToday(int minutesPastMidnight, {DateTime? now}) {
    final current = now ?? DateTime.now();
    final next = nextOccurrence(minutesPastMidnight, now: current);
    return next.day == current.day && next.month == current.month;
  }
}
