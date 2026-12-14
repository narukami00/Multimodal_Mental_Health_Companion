/// Stable local-date key used for day-granular records.
///
/// Format is `yyyy-MM-dd` in local time, so a rest day declared at 23:50 and a
/// check-in at 00:10 land on different days, as the user would expect.
String dayKey(DateTime date) {
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

/// Strips the time component, keeping the local calendar date.
DateTime dateOnly(DateTime value) {
  return DateTime(value.year, value.month, value.day);
}

/// Whole calendar days from [from] to [to], read from their local dates. Unlike
/// `difference(...).inDays`, this does not shift when a daylight-saving change falls between them.
int calendarDaysBetween(DateTime from, DateTime to) {
  return DateTime.utc(to.year, to.month, to.day)
      .difference(DateTime.utc(from.year, from.month, from.day))
      .inDays;
}
