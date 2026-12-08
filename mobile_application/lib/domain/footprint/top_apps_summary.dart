import 'dart:math' as math;

import '../../core/day_key.dart';
import '../../core/models/daily_features.dart';

/// Aggregated foreground time for one app over a recent window.
class TopAppSummary {
  const TopAppSummary({
    required this.name,
    required this.totalMinutes,
    required this.dailyAverageMinutes,
    required this.shareOfScreenTime,
    required this.daysPresent,
  });

  final String name;
  final int totalMinutes;
  final double dailyAverageMinutes;

  /// Share of total screen time across the days with app names (0..1).
  final double shareOfScreenTime;

  /// How many days in the window this app appeared in `topApps`.
  final int daysPresent;
}

/// Summary of the most-used apps across finished days in a recent window.
class TopAppsWindowSummary {
  const TopAppsWindowSummary({
    required this.windowDays,
    required this.daysWithAppNames,
    required this.totalScreenMinutes,
    required this.apps,
    required this.otherMinutes,
  });

  final int windowDays;
  final int daysWithAppNames;
  final int totalScreenMinutes;
  final List<TopAppSummary> apps;
  final int otherMinutes;

  bool get isEmpty => apps.isEmpty || daysWithAppNames == 0;
}

/// System/launcher/self labels that older stored days may contain before
/// `usage_day_reducer` skipped ignored packages for `topApps`.
const _ignoredAppLabels = <String>{
  'one ui home',
  'pixel launcher',
  'system ui',
  'system launcher',
  'miui launcher',
  'quickstep',
  'launcher',
  'launcher3',
  'home screen',
  'solace',
  'com.sec.android.app.launcher',
  'com.google.android.apps.nexuslauncher',
  'com.android.systemui',
  'com.android.launcher3',
  'com.sysmentalhealth.solace_mobile',
};

bool isIgnoredTopAppName(String name) =>
    _ignoredAppLabels.contains(name.trim().toLowerCase());

/// Counts total completed days in [rows] (before today) that have `topApps`
/// recorded. Used to gate the 14-day monitoring threshold.
int countDaysWithAppNames(List<DailyFeatures> rows, DateTime now) {
  final todayKey = dayKey(dateOnly(now));
  var count = 0;
  for (final row in rows) {
    if (row.hasUsage &&
        row.usageComplete &&
        row.dayKey.compareTo(todayKey) < 0 &&
        row.topApps != null &&
        row.topApps!.any(
          (app) => app.minutes > 0 && !isIgnoredTopAppName(app.name),
        )) {
      count++;
    }
  }
  return count;
}

/// Summarizes the top [limit] most-used apps across the last [windowDays]
/// completed days before [now].
///
/// Averages divide by the number of days that actually have `topApps` recorded
/// in the window, so turning the toggle on mid-week never dilutes averages.
TopAppsWindowSummary summarizeTopApps(
  List<DailyFeatures> rows,
  DateTime now, {
  int windowDays = 7,
  int limit = 5,
}) {
  final today = dateOnly(now);
  final todayKey = dayKey(today);
  final startKey = dayKey(
    DateTime(today.year, today.month, today.day - windowDays),
  );

  final eligible = <DailyFeatures>[
    for (final row in rows)
      if (row.hasUsage &&
          row.usageComplete &&
          row.dayKey.compareTo(startKey) >= 0 &&
          row.dayKey.compareTo(todayKey) < 0 &&
          row.topApps != null &&
          row.topApps!.any(
            (a) => a.minutes > 0 && !isIgnoredTopAppName(a.name),
          ))
        row,
  ];

  if (eligible.isEmpty) {
    return TopAppsWindowSummary(
      windowDays: windowDays,
      daysWithAppNames: 0,
      totalScreenMinutes: 0,
      apps: const [],
      otherMinutes: 0,
    );
  }

  final minutesByApp = <String, int>{};
  final daysByApp = <String, int>{};
  var reportedScreenMinutes = 0;
  var sumOfAllTopAppMinutes = 0;

  for (final row in eligible) {
    if (row.screenOnMinutes != null && row.screenOnMinutes! > 0) {
      reportedScreenMinutes += row.screenOnMinutes!;
    }
    final seenThisDay = <String>{};
    for (final app in row.topApps!) {
      final name = app.name.trim();
      if (name.isEmpty || app.minutes <= 0 || isIgnoredTopAppName(name)) {
        continue;
      }
      minutesByApp[name] = (minutesByApp[name] ?? 0) + app.minutes;
      sumOfAllTopAppMinutes += app.minutes;
      if (seenThisDay.add(name)) {
        daysByApp[name] = (daysByApp[name] ?? 0) + 1;
      }
    }
  }

  if (minutesByApp.isEmpty) {
    return TopAppsWindowSummary(
      windowDays: windowDays,
      daysWithAppNames: 0,
      totalScreenMinutes: 0,
      apps: const [],
      otherMinutes: 0,
    );
  }

  final totalScreen = math.max(reportedScreenMinutes, sumOfAllTopAppMinutes);
  final ranked = minutesByApp.entries.toList()
    ..sort((a, b) {
      final byMinutes = b.value.compareTo(a.value);
      return byMinutes != 0 ? byMinutes : a.key.compareTo(b.key);
    });

  final dayCount = eligible.length;
  final topEntries = ranked.take(limit).toList();
  final apps = <TopAppSummary>[
    for (final entry in topEntries)
      TopAppSummary(
        name: entry.key,
        totalMinutes: entry.value,
        dailyAverageMinutes: entry.value / dayCount,
        shareOfScreenTime: totalScreen > 0
            ? (entry.value / totalScreen).clamp(0.0, 1.0)
            : 0.0,
        daysPresent: daysByApp[entry.key] ?? 1,
      ),
  ];

  final topTotal = topEntries.fold<int>(0, (sum, e) => sum + e.value);
  final otherMinutes = math.max(0, totalScreen - topTotal);

  return TopAppsWindowSummary(
    windowDays: windowDays,
    daysWithAppNames: dayCount,
    totalScreenMinutes: totalScreen,
    apps: apps,
    otherMinutes: otherMinutes,
  );
}
