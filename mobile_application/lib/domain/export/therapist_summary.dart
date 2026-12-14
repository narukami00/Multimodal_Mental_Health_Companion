import '../../core/constants/moods.dart';
import '../../core/day_key.dart';
import '../../core/models/activity.dart';
import '../../core/models/daily_features.dart';
import '../../core/models/session_input.dart';
import '../../core/models/session_record.dart';
import '../../core/models/suggestion_record.dart';
import '../footprint/top_apps_summary.dart';
import '../goals/goals.dart';
import '../recommendations/event_tagging.dart';

/// A structured overview the person can choose to hand to a therapist, made only
/// from what they have entered or allowed on their phone. It describes and
/// visualizes patterns; it never diagnoses, scores or advises. What leaves the
/// phone is up to them: it is only a file they save.
///
/// The person's own words and top app names are left out unless switched on.
class TherapistSummary {
  const TherapistSummary({
    required this.name,
    required this.from,
    required this.to,
    required this.days,
    required this.entries,
    required this.activeDays,
    required this.voiceOrVideo,
    required this.moods,
    this.selfReportedMoods = 0,
    this.confirmedModelMoods = 0,
    this.modelEstimatedMoods = 0,
    this.dailyMoods = const [],
    this.themes = const [],
    required this.ideasTried,
    required this.ideasLifted,
    this.activities = const [],
    required this.phone,
    required this.goals,
    required this.words,
  });

  final String? name;

  /// The first and last day covered (date only), and how many days that is.
  final DateTime from;
  final DateTime to;
  final int days;

  final int entries;
  final int activeDays;
  final int voiceOrVideo;

  /// How often each mood word came up, in the person's plain words (Upbeat, Calm, Even, Low, Tense), most first.
  final List<MapEntry<String, int>> moods;
  final int selfReportedMoods;
  final int confirmedModelMoods;
  final int modelEstimatedMoods;

  /// Chronological daily mood points across active days in the period (score 1..5).
  final List<DailyMoodPoint> dailyMoods;

  /// Recurring themes spotted in check-in text (e.g. Work, Sleep, Relationships).
  final List<ThemeCount> themes;

  final int ideasTried;

  /// Of the ideas where they said how they felt before and after, how many they felt lighter after.
  final int ideasLifted;

  /// Specific activities tried during the period and how often they lifted mood.
  final List<ActivityOutcome> activities;

  final PhoneOverview? phone;
  final List<GoalOverview> goals;

  /// Short pieces of their own entries, newest first; empty unless they chose to include them.
  final List<WordsExcerpt> words;

  /// Whether the report has content for Page 2 (phone rhythm, goals, or excerpts).
  bool get hasSecondPage =>
      phone != null || goals.isNotEmpty || words.isNotEmpty;

  int get pageCount => hasSecondPage ? 2 : 1;
}

class DailyMoodPoint {
  const DailyMoodPoint({
    required this.day,
    required this.score,
    required this.dominantMood,
    required this.entryCount,
  });

  final DateTime day;

  /// Mean mood score for that day on the 1..5 scale (1=Tense .. 5=Upbeat).
  final double score;

  /// Internal mood name (`Bright`, `Steady`, `Quiet`, `Tender`, `Wobbly`) closest to [score].
  final String dominantMood;
  final int entryCount;
}

class ThemeCount {
  const ThemeCount({required this.label, required this.count});

  final String label;
  final int count;
}

class ActivityOutcome {
  const ActivityOutcome({
    required this.title,
    required this.tried,
    required this.lifted,
    required this.rated,
  });

  final String title;
  final int tried;
  final int lifted;

  /// How many completions had both before & after mood recorded.
  final int rated;
}

class DailyScreenPoint {
  const DailyScreenPoint({required this.day, required this.minutes});

  final DateTime day;
  final int? minutes;
}

class DailySleepPoint {
  const DailySleepPoint({
    required this.day,
    required this.startMinute,
    required this.endMinute,
    required this.durationMinutes,
  });

  final DateTime day;
  final int startMinute;
  final int endMinute;
  final int durationMinutes;
}

class PhoneOverview {
  const PhoneOverview({
    required this.daysRead,
    this.typicalScreenMinutes,
    this.typicalPickups,
    this.typicalLateNightMinutes,
    this.typicalFirstPickupMinute,
    this.typicalSleepMinutes,
    this.typicalSleepStartMinute,
    this.typicalSleepEndMinute,
    this.dailyScreen = const [],
    this.dailySleep = const [],
    this.categories = const [],
    this.topApps = const [],
  });

  final int daysRead;

  /// The typical (median) day over the period.
  final int? typicalScreenMinutes;
  final int? typicalPickups;
  final int? typicalLateNightMinutes;
  final int? typicalFirstPickupMinute;
  final int? typicalSleepMinutes;
  final int? typicalSleepStartMinute;
  final int? typicalSleepEndMinute;

  /// Recent daily screen-on points (up to 30 days) for the bar chart.
  final List<DailyScreenPoint> dailyScreen;

  /// Recent daily sleep-window estimates (up to 14 nights) for the sleep strip.
  final List<DailySleepPoint> dailySleep;

  /// Total foreground minutes by category across the period, busiest first.
  final List<MapEntry<String, int>> categories;

  /// Optional top apps (populated only when explicitly opted in on the summary page).
  final List<TopAppSummary> topApps;
}

class GoalOverview {
  const GoalOverview({
    required this.title,
    required this.target,
    required this.met,
    required this.judged,
  });

  final String title;

  /// "At most 3 h".
  final String target;
  final int met;
  final int judged;
}

class WordsExcerpt {
  const WordsExcerpt(this.day, this.text, {this.mood});

  final DateTime day;
  final String text;

  /// Internal mood word if recorded on that entry.
  final String? mood;
}

/// How many characters of one entry are kept when words are included.
const excerptLength = 220;

/// Builds the summary for the [days] days ending on [now] (today included).
TherapistSummary buildTherapistSummary({
  required List<SessionRecord> sessions,
  required List<SuggestionRecord> ideas,
  required List<DailyFeatures> phoneRows,
  required List<Goal> goals,
  required List<GoalDay> goalDays,
  required DateTime now,
  int days = 30,
  String? name,
  bool includeWords = false,
  bool includeTopApps = false,
  List<Activity> activityLibrary = const [],
  int maxExcerpts = 5,
}) {
  final to = dateOnly(now);
  final from = DateTime(to.year, to.month, to.day - (days - 1));
  bool inRange(DateTime at) =>
      !dateOnly(at).isBefore(from) && !dateOnly(at).isAfter(to);

  final mine = [
    for (final s in sessions)
      if (!s.isPrivate && inRange(s.createdAt)) s,
  ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  final moodCounts = <String, int>{};
  final dayScores = <String, List<double>>{};
  final dayDates = <String, DateTime>{};
  final themeCounts = <String, int>{};
  const tagger = EventTaggingService();
  var selfReportedMoods = 0;
  var confirmedModelMoods = 0;
  var modelEstimatedMoods = 0;

  for (final s in mine) {
    final text = s.text?.trim();
    if (text != null && text.isNotEmpty) {
      final seenInEntry = <String>{};
      for (final tag in tagger.extractKnownTags(text)) {
        if (seenInEntry.add(tag.canonicalLabel)) {
          themeCounts[tag.canonicalLabel] =
              (themeCounts[tag.canonicalLabel] ?? 0) + 1;
        }
      }
    }

    final mood = s.effectiveMood;
    final rank = _chartRank(mood);
    if (mood == null || rank == null) continue;
    final word = Moods.display(mood);
    moodCounts[word] = (moodCounts[word] ?? 0) + 1;
    final key = dayKey(s.createdAt);
    dayDates[key] = dateOnly(s.createdAt);
    (dayScores[key] ??= <double>[]).add(rank);
    switch (s.moodProvenance) {
      case MoodProvenance.userReported:
      case MoodProvenance.userCorrected:
        selfReportedMoods++;
      case MoodProvenance.userConfirmedModel:
        confirmedModelMoods++;
      case MoodProvenance.modelEstimate:
        modelEstimatedMoods++;
      case MoodProvenance.noneFits:
      case MoodProvenance.unknown:
        break;
    }
  }

  final moods = moodCounts.entries.toList()
    ..sort((a, b) {
      final byCount = b.value.compareTo(a.value);
      return byCount != 0 ? byCount : a.key.compareTo(b.key);
    });

  final sortedDayKeys = dayScores.keys.toList()..sort();
  final dailyMoods = <DailyMoodPoint>[
    for (final key in sortedDayKeys)
      () {
        final scores = dayScores[key]!;
        final avg = scores.reduce((a, b) => a + b) / scores.length;
        return DailyMoodPoint(
          day: dayDates[key]!,
          score: avg,
          dominantMood: _moodForScore(avg),
          entryCount: scores.length,
        );
      }(),
  ];

  final themes = [
    for (final e in themeCounts.entries)
      ThemeCount(
        label: e.key.isEmpty
            ? e.key
            : '${e.key[0].toUpperCase()}${e.key.substring(1)}',
        count: e.value,
      ),
  ]..sort((a, b) {
      final byCount = b.count.compareTo(a.count);
      return byCount != 0 ? byCount : a.label.compareTo(b.label);
    });

  final titleById = {for (final a in activityLibrary) a.id: a.title};
  final tried = [
    for (final r in ideas)
      if (r.done == true && inRange(r.completedAt ?? r.acceptedAt ?? r.shownAt))
        r,
  ];
  var lifted = 0;
  final activityStats = <String, ({int tried, int lifted, int rated})>{};
  for (final r in tried) {
    final before = Moods.score(r.moodBefore);
    final after = Moods.score(r.moodAfter);
    final isRated = before != null && after != null;
    final didLift = isRated && after > before;
    if (didLift) lifted++;
    final label = titleById[r.activityId] ?? _prettifyActivityId(r.activityId);
    final prev = activityStats[label] ?? (tried: 0, lifted: 0, rated: 0);
    activityStats[label] = (
      tried: prev.tried + 1,
      lifted: prev.lifted + (didLift ? 1 : 0),
      rated: prev.rated + (isRated ? 1 : 0),
    );
  }
  final activities = [
    for (final e in activityStats.entries)
      ActivityOutcome(
        title: e.key,
        tried: e.value.tried,
        lifted: e.value.lifted,
        rated: e.value.rated,
      ),
  ]..sort((a, b) {
      final byLifted = b.lifted.compareTo(a.lifted);
      if (byLifted != 0) return byLifted;
      final byTried = b.tried.compareTo(a.tried);
      return byTried != 0 ? byTried : a.title.compareTo(b.title);
    });

  return TherapistSummary(
    name: (name?.trim().isEmpty ?? true) ? null : name!.trim(),
    from: from,
    to: to,
    days: days,
    entries: mine.length,
    activeDays: {for (final s in mine) dayKey(s.createdAt)}.length,
    voiceOrVideo: mine.where((s) => s.mode != CaptureMode.text).length,
    moods: moods,
    selfReportedMoods: selfReportedMoods,
    confirmedModelMoods: confirmedModelMoods,
    modelEstimatedMoods: modelEstimatedMoods,
    dailyMoods: dailyMoods,
    themes: themes.take(6).toList(),
    ideasTried: tried.length,
    ideasLifted: lifted,
    activities: activities.take(5).toList(),
    phone: _phone(
      phoneRows,
      from,
      to,
      now: now,
      days: days,
      includeTopApps: includeTopApps,
    ),
    goals: _goals(goals, goalDays, from, to),
    words: includeWords
        ? [
            for (final s in mine)
              if ((s.text ?? '').trim().isNotEmpty)
                WordsExcerpt(
                  dateOnly(s.createdAt),
                  _excerpt(s.text!),
                  mood: s.effectiveMood,
                ),
          ].take(maxExcerpts).toList()
        : const [],
  );
}

double? _chartRank(String? mood) => switch (mood?.trim().toLowerCase()) {
  'bright' => 5.0,
  'steady' => 4.0,
  'quiet' => 3.0,
  'tender' => 2.0,
  'wobbly' => 1.0,
  _ => null,
};

String _moodForScore(double score) {
  final rounded = score.round().clamp(1, 5);
  return switch (rounded) {
    5 => 'Bright',
    4 => 'Steady',
    3 => 'Quiet',
    2 => 'Tender',
    _ => 'Wobbly',
  };
}

String _prettifyActivityId(String id) {
  final clean = id.replaceAll(RegExp(r'[_-]+'), ' ').trim();
  if (clean.isEmpty) return 'Activity';
  return '${clean[0].toUpperCase()}${clean.substring(1)}';
}

String _excerpt(String text) {
  final one = text.trim().replaceAll(RegExp(r'\s+'), ' ');
  return one.length <= excerptLength
      ? one
      : '${one.substring(0, excerptLength).trimRight()}…';
}

int? _median(Iterable<int?> values) {
  final v = [for (final x in values) ?x]..sort();
  return v.isEmpty ? null : v[v.length ~/ 2];
}

int _sinceSix(int minuteOfDay) => (minuteOfDay - 18 * 60 + 1440) % 1440;

PhoneOverview? _phone(
  List<DailyFeatures> rows,
  DateTime from,
  DateTime to, {
  required DateTime now,
  required int days,
  required bool includeTopApps,
}) {
  final fromKey = dayKey(from);
  final toKey = dayKey(to);
  final read = [
    for (final r in rows)
      if (r.hasUsage &&
          r.usageComplete &&
          r.dayKey.compareTo(fromKey) >= 0 &&
          r.dayKey.compareTo(toKey) <= 0)
        r,
  ]..sort((a, b) => a.dayKey.compareTo(b.dayKey));
  if (read.isEmpty) return null;

  final byDay = {for (final r in read) r.dayKey: r};

  // Screen-time chart series: show up to the last 30 days inside the window.
  final chartDays = days > 30 ? 30 : days;
  final chartEnd = read.last.date;
  final dailyScreen = <DailyScreenPoint>[
    for (var back = chartDays - 1; back >= 0; back--)
      () {
        final d = DateTime(chartEnd.year, chartEnd.month, chartEnd.day - back);
        final key = dayKey(d);
        return DailyScreenPoint(day: d, minutes: byDay[key]?.screenOnMinutes);
      }(),
  ];

  // Sleep window estimates (up to last 14 nights with complete estimates).
  final allSleep = <DailySleepPoint>[
    for (final r in read)
      if (r.estimatedSleepMinutes != null &&
          r.estimatedSleepStartMinute != null &&
          r.estimatedSleepEndMinute != null)
        DailySleepPoint(
          day: r.date,
          startMinute: r.estimatedSleepStartMinute!,
          endMinute: r.estimatedSleepEndMinute!,
          durationMinutes: r.estimatedSleepMinutes!,
        ),
  ];
  final recentSleep = allSleep.length <= 14
      ? allSleep
      : allSleep.sublist(allSleep.length - 14);

  final sleepStarts = [
    for (final s in allSleep) _sinceSix(s.startMinute),
  ]..sort();
  final sleepEnds = [for (final s in allSleep) _sinceSix(s.endMinute)]..sort();
  final medStart = sleepStarts.isEmpty
      ? null
      : (sleepStarts[sleepStarts.length ~/ 2] + 18 * 60) % 1440;
  final medEnd = sleepEnds.isEmpty
      ? null
      : (sleepEnds[sleepEnds.length ~/ 2] + 18 * 60) % 1440;

  // Category totals across the period.
  final catTotals = <String, int>{};
  for (final r in read) {
    r.categoryMinutes?.forEach((cat, mins) {
      if (mins > 0) catTotals[cat] = (catTotals[cat] ?? 0) + mins;
    });
  }
  final categories = catTotals.entries.toList()
    ..sort((a, b) {
      final byMins = b.value.compareTo(a.value);
      return byMins != 0 ? byMins : a.key.compareTo(b.key);
    });

  final topApps = includeTopApps
      ? summarizeTopApps(rows, now, windowDays: days, limit: 5).apps
      : const <TopAppSummary>[];

  return PhoneOverview(
    daysRead: read.length,
    typicalScreenMinutes: _median(read.map((r) => r.screenOnMinutes)),
    typicalPickups: _median(read.map((r) => r.unlockCount)),
    typicalLateNightMinutes: _median(
      read.map((r) => r.screenMinutesInSleepWindow),
    ),
    typicalFirstPickupMinute: _median(read.map((r) => r.firstPickupMinute)),
    typicalSleepMinutes: _median(allSleep.map((s) => s.durationMinutes)),
    typicalSleepStartMinute: medStart,
    typicalSleepEndMinute: medEnd,
    dailyScreen: dailyScreen,
    dailySleep: recentSleep,
    categories: categories.take(5).toList(),
    topApps: topApps,
  );
}

List<GoalOverview> _goals(
  List<Goal> goals,
  List<GoalDay> goalDays,
  DateTime from,
  DateTime to,
) {
  final fromKey = dayKey(from);
  final toKey = dayKey(to);
  return [
    for (final g in goals)
      () {
        var met = 0;
        var judged = 0;
        for (final d in goalDays) {
          if (d.day.compareTo(fromKey) < 0 || d.day.compareTo(toKey) > 0) {
            continue;
          }
          final outcome = d.results[g.id]?.outcome;
          if (outcome == GoalOutcome.met) {
            met++;
            judged++;
          } else if (outcome == GoalOutcome.notThisTime) {
            judged++;
          }
        }
        return GoalOverview(
          title: g.measure.title,
          target:
              '${g.measure.stem} ${describeGoalValue(g.measure, g.target)}${g.weekdaysOnly ? ' (weekdays)' : ''}',
          met: met,
          judged: judged,
        );
      }(),
  ];
}
