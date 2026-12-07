import '../../core/constants/moods.dart';
import '../../core/day_key.dart';
import '../../core/models/session_record.dart';
import '../../core/models/suggestion_record.dart';
import '../goals/goals.dart';
import 'weekly_recap.dart' show mondayOf;

/// Canonical Y-axis mood ordering from top (brightest) to bottom (tensest).
const moodLaneOrder = <String>[
  'Bright',
  'Steady',
  'Quiet',
  'Tender',
  'Wobbly',
];

/// Time horizon shown in the Weeks tab's growing mood graph.
enum WeeksGraphRange { week, fourWeeks, all }

/// Per-day status for the Phone Goals ring gauge.
enum GraphGoalStatus { met, notMet, unjudged }

/// Four broad parts of the day used in the check-in rhythm strip.
enum GraphDayPart { morning, afternoon, evening, night }

extension GraphDayPartLabel on GraphDayPart {
  String get label => switch (this) {
    GraphDayPart.morning => 'Morning',
    GraphDayPart.afternoon => 'Afternoon',
    GraphDayPart.evening => 'Evening',
    GraphDayPart.night => 'Night',
  };
}

/// Maps a local clock hour (0..23) to its part of the day.
GraphDayPart dayPartForHour(int hour) {
  if (hour >= 5 && hour < 12) return GraphDayPart.morning;
  if (hour >= 12 && hour < 17) return GraphDayPart.afternoon;
  if (hour >= 17 && hour < 22) return GraphDayPart.evening;
  return GraphDayPart.night;
}

/// Returns the Y-axis row index (0 = Bright/Upbeat .. 4 = Wobbly/Tense), or null.
int? moodRowIndex(String? mood) {
  if (mood == null) return null;
  final normalized = Moods.normalize(mood);
  if (normalized == null) return null;
  final idx = moodLaneOrder.indexOf(normalized);
  return idx >= 0 ? idx : null;
}

/// Extracts the emotion engine's own mood estimate independent of any user edit.
String? engineMoodFor(SessionRecord session) {
  final fromReview = Moods.fromReadingMood(session.moodReview?.readingMood);
  if (fromReview != null) return fromReview;
  final reading = session.reading;
  if (reading == null) return null;
  return Moods.fromReadingWithFallback(
    readingMood: reading.mood,
    valenceProbs: reading.valenceProbs,
    arousalProbs: reading.arousalProbs,
    arousal: reading.arousal,
  );
}

/// One journal entry projected onto the Weeks mood graph.
class GraphEntry {
  const GraphEntry({
    required this.session,
    required this.weekStart,
    required this.weekdayIndex,
    required this.dayKeyStr,
    required this.effectiveMood,
    required this.engineMood,
    required this.provenance,
    required this.dayPart,
  });

  final SessionRecord session;
  final DateTime weekStart;

  /// 0 = Monday .. 6 = Sunday.
  final int weekdayIndex;
  final String dayKeyStr;

  /// Canonical mood word in [moodLaneOrder] (user correction > self-report > engine estimate).
  final String? effectiveMood;

  /// Canonical mood word read by the emotion engine, kept separate from user edits.
  final String? engineMood;

  final MoodProvenance provenance;
  final GraphDayPart dayPart;

  int? get effectiveRow => moodRowIndex(effectiveMood);
  int? get engineRow => moodRowIndex(engineMood);

  bool get isPlottable => effectiveRow != null;
  bool get isCorrected => provenance == MoodProvenance.userCorrected;
  bool get isConfirmed => provenance == MoodProvenance.userConfirmedModel;

  /// True when the entry has both a plottable effective mood and a different engine mood.
  bool get hasCorrectionArc =>
      isCorrected &&
      effectiveRow != null &&
      engineRow != null &&
      engineRow != effectiveRow;
}

/// One point in a week's miniature sparkline shelf preview.
class WeekSparkPoint {
  const WeekSparkPoint({
    required this.weekdayIndex,
    required this.medianRow,
    required this.moodKey,
    required this.hasCorrected,
  });

  final int weekdayIndex;
  final double medianRow;
  final String moodKey;
  final bool hasCorrected;
}

/// One Monday–Sunday week (including the current in-progress week when it has entries).
class GraphWeek {
  const GraphWeek({
    required this.weekStart,
    required this.isCurrent,
    required this.todayWeekdayIndex,
    required this.entries,
    required this.tasksDone,
    required this.taskTitles,
    required this.goalDays,
  });

  final DateTime weekStart;
  final bool isCurrent;
  final int? todayWeekdayIndex;
  final List<GraphEntry> entries;
  final int tasksDone;
  final List<String> taskTitles;

  /// Always length 7 (Mon..Sun).
  final List<GraphGoalStatus> goalDays;

  DateTime get weekEnd =>
      DateTime(weekStart.year, weekStart.month, weekStart.day + 6);

  int get activeDays => {for (final e in entries) e.weekdayIndex}.length;

  int get correctedCount => entries.where((e) => e.isCorrected).length;

  int get goalDaysJudged =>
      goalDays.where((s) => s != GraphGoalStatus.unjudged).length;

  int get goalDaysMet =>
      goalDays.where((s) => s == GraphGoalStatus.met).length;

  String? get topMood {
    final counts = <String, int>{};
    for (final e in entries) {
      final m = e.effectiveMood;
      if (m != null) counts[m] = (counts[m] ?? 0) + 1;
    }
    return _topKey(counts);
  }

  List<WeekSparkPoint> get sparklinePoints {
    final byDay = <int, List<GraphEntry>>{};
    for (final e in entries) {
      if (!e.isPlottable) continue;
      byDay.putIfAbsent(e.weekdayIndex, () => []).add(e);
    }
    final days = byDay.keys.toList()..sort();
    return [
      for (final d in days)
        () {
          final list = byDay[d]!;
          final rows = [for (final e in list) e.effectiveRow!.toDouble()];
          final med = medianOf(rows);
          final rounded = med.round().clamp(0, moodLaneOrder.length - 1);
          return WeekSparkPoint(
            weekdayIndex: d,
            medianRow: med,
            moodKey: moodLaneOrder[rounded],
            hasCorrected: list.any((e) => e.isCorrected),
          );
        }(),
    ];
  }
}

/// Aggregated slice of weeks currently displayed in the Weeks tab.
class WeeksGraphScope {
  const WeeksGraphScope({
    required this.range,
    required this.weeks,
    required this.startWeekIndex,
    required this.endWeekIndex,
    required this.entries,
    required this.plottableEntries,
    required this.moodCounts,
    required this.topMood,
    required this.topMoodCount,
    required this.correctedCount,
    required this.activeDays,
    required this.tasksDone,
    required this.recentTaskTitles,
    required this.goalDaysJudged,
    required this.goalDaysMet,
    required this.singleWeekGoalDays,
    required this.weekdayCounts,
    required this.dayPartCounts,
    required this.isGrowing,
    required this.canStepPrev,
    required this.canStepNext,
  });

  final WeeksGraphRange range;
  final List<GraphWeek> weeks;
  final int startWeekIndex;
  final int endWeekIndex;
  final List<GraphEntry> entries;
  final List<GraphEntry> plottableEntries;
  final Map<String, int> moodCounts;
  final String? topMood;
  final int topMoodCount;
  final int correctedCount;
  final int activeDays;
  final int tasksDone;
  final List<String> recentTaskTitles;
  final int goalDaysJudged;
  final int goalDaysMet;
  final List<GraphGoalStatus> singleWeekGoalDays;
  final List<int> weekdayCounts;
  final Map<GraphDayPart, int> dayPartCounts;
  final bool isGrowing;
  final bool canStepPrev;
  final bool canStepNext;
}

/// Median of a non-empty list of numbers.
double medianOf(List<double> values) {
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  if (sorted.length.isOdd) return sorted[mid];
  return (sorted[mid - 1] + sorted[mid]) / 2.0;
}

/// Builds every week that has at least one journal entry (oldest first),
/// including the current in-progress week so the mood graph grows live.
List<GraphWeek> buildGraphWeeks({
  required List<SessionRecord> sessions,
  required List<SuggestionRecord> history,
  required DateTime now,
  List<GoalDay> goalDays = const [],
  String? Function(String activityId)? activityTitleFor,
}) {
  final today = dateOnly(now);
  final thisMonday = mondayOf(today);

  final sessionsByWeek = <DateTime, List<SessionRecord>>{};
  for (final s in sessions) {
    final monday = mondayOf(s.createdAt);
    if (monday.isAfter(thisMonday)) continue;
    sessionsByWeek.putIfAbsent(monday, () => []).add(s);
  }
  if (sessionsByWeek.isEmpty) return const [];

  final tasksCountByWeek = <DateTime, int>{};
  final taskTitlesByWeek = <DateTime, List<String>>{};
  for (final r in history) {
    if (r.done != true) continue;
    final at = r.completedAt ?? r.acceptedAt ?? r.shownAt;
    final monday = mondayOf(at);
    if (monday.isAfter(thisMonday)) continue;
    tasksCountByWeek[monday] = (tasksCountByWeek[monday] ?? 0) + 1;
    final title = activityTitleFor?.call(r.activityId)?.trim();
    if (title != null && title.isNotEmpty) {
      final list = taskTitlesByWeek.putIfAbsent(monday, () => []);
      if (!list.contains(title)) list.add(title);
    }
  }

  final goalByDayKey = <String, GoalDay>{for (final g in goalDays) g.day: g};

  final mondays = sessionsByWeek.keys.toList()..sort();
  return [
    for (final monday in mondays)
      () {
        final raw = [...sessionsByWeek[monday]!]
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
        final isCurrent = monday == thisMonday;
        final entries = <GraphEntry>[
          for (final s in raw)
            GraphEntry(
              session: s,
              weekStart: monday,
              weekdayIndex: calendarDaysBetween(
                monday,
                s.createdAt,
              ).clamp(0, 6),
              dayKeyStr: dayKey(s.createdAt),
              effectiveMood: Moods.normalize(s.effectiveMood),
              engineMood: engineMoodFor(s),
              provenance: s.moodProvenance,
              dayPart: dayPartForHour(s.createdAt.hour),
            ),
        ];

        final weekGoals = List<GraphGoalStatus>.generate(7, (i) {
          final d = DateTime(monday.year, monday.month, monday.day + i);
          final g = goalByDayKey[dayKey(d)];
          if (g == null || !g.judged) return GraphGoalStatus.unjudged;
          return g.anyMet ? GraphGoalStatus.met : GraphGoalStatus.notMet;
        });

        return GraphWeek(
          weekStart: monday,
          isCurrent: isCurrent,
          todayWeekdayIndex: isCurrent
              ? calendarDaysBetween(monday, today).clamp(0, 6)
              : null,
          entries: entries,
          tasksDone: tasksCountByWeek[monday] ?? 0,
          taskTitles: taskTitlesByWeek[monday] ?? const [],
          goalDays: weekGoals,
        );
      }(),
  ];
}

/// Computes the active scope (Week, 4 Weeks, or Growing All) and all graphical card metrics.
WeeksGraphScope buildGraphScope({
  required List<GraphWeek> allWeeks,
  required WeeksGraphRange range,
  required int selectedWeekIndex,
  required DateTime now,
}) {
  assert(allWeeks.isNotEmpty);
  final clampedIdx = selectedWeekIndex.clamp(0, allWeeks.length - 1);

  final int start;
  final int end;
  switch (range) {
    case WeeksGraphRange.week:
      start = clampedIdx;
      end = clampedIdx;
    case WeeksGraphRange.fourWeeks:
      end = clampedIdx;
      start = (end - 3).clamp(0, end);
    case WeeksGraphRange.all:
      start = 0;
      end = allWeeks.length - 1;
  }

  final weeks = allWeeks.sublist(start, end + 1);
  final entries = <GraphEntry>[for (final w in weeks) ...w.entries];
  final plottable = <GraphEntry>[for (final e in entries) if (e.isPlottable) e];

  final moodCounts = <String, int>{for (final m in moodLaneOrder) m: 0};
  final weekdayCounts = List<int>.filled(7, 0);
  final dayPartCounts = <GraphDayPart, int>{
    for (final p in GraphDayPart.values) p: 0,
  };
  final activeDayKeys = <String>{};
  var correctedCount = 0;

  for (final e in entries) {
    activeDayKeys.add(e.dayKeyStr);
    weekdayCounts[e.weekdayIndex]++;
    dayPartCounts[e.dayPart] = (dayPartCounts[e.dayPart] ?? 0) + 1;
    if (e.isCorrected) correctedCount++;
    final m = e.effectiveMood;
    if (m != null && moodCounts.containsKey(m)) {
      moodCounts[m] = moodCounts[m]! + 1;
    }
  }

  final nonZeroMoods = <String, int>{
    for (final kv in moodCounts.entries)
      if (kv.value > 0) kv.key: kv.value,
  };
  final topMood = _topKey(nonZeroMoods);
  final topMoodCount = topMood == null ? 0 : (moodCounts[topMood] ?? 0);

  var tasksDone = 0;
  final recentTaskTitles = <String>[];
  var goalJudged = 0;
  var goalMet = 0;
  for (final w in weeks.reversed) {
    tasksDone += w.tasksDone;
    goalJudged += w.goalDaysJudged;
    goalMet += w.goalDaysMet;
    for (final t in w.taskTitles) {
      if (!recentTaskTitles.contains(t) && recentTaskTitles.length < 4) {
        recentTaskTitles.add(t);
      }
    }
  }

  return WeeksGraphScope(
    range: range,
    weeks: weeks,
    startWeekIndex: start,
    endWeekIndex: end,
    entries: entries,
    plottableEntries: plottable,
    moodCounts: moodCounts,
    topMood: topMood,
    topMoodCount: topMoodCount,
    correctedCount: correctedCount,
    activeDays: activeDayKeys.length,
    tasksDone: tasksDone,
    recentTaskTitles: recentTaskTitles,
    goalDaysJudged: goalJudged,
    goalDaysMet: goalMet,
    singleWeekGoalDays: weeks.length == 1
        ? weeks.first.goalDays
        : const <GraphGoalStatus>[],
    weekdayCounts: weekdayCounts,
    dayPartCounts: dayPartCounts,
    isGrowing: range == WeeksGraphRange.all || weeks.last.isCurrent,
    canStepPrev: range != WeeksGraphRange.all && start > 0,
    canStepNext: range != WeeksGraphRange.all && end < allWeeks.length - 1,
  );
}

String? _topKey(Map<String, int> counts) {
  if (counts.isEmpty) return null;
  final ranked = counts.entries.toList()
    ..sort((a, b) {
      final byCount = b.value.compareTo(a.value);
      if (byCount != 0) return byCount;
      // Preserve canonical mood order on tie.
      return moodLaneOrder
          .indexOf(a.key)
          .compareTo(moodLaneOrder.indexOf(b.key));
    });
  return ranked.first.key;
}
