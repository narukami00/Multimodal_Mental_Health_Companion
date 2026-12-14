import 'dart:math' as math;

import '../../core/day_key.dart';
import '../../core/models/daily_features.dart';
import '../goals/goals.dart';
import 'top_apps_summary.dart';

/// Which kind of lightweight usage hint was selected for Sol.
enum SolHintKind { screenTimeGoal, recentSleep }

/// A single, ephemeral usage hint that may be attached to Sol's chat context
/// when the person explicitly turned on "Give Sol occasional usage hints".
class SolUsageHint {
  const SolUsageHint({required this.kind, required this.text});

  final SolHintKind kind;
  final String text;
}

/// Device-local cooldown and same-day roll cache so Sol never asks repeatedly
/// or rolls multiple times in one day on reconnects.
class SolUsageHintState {
  const SolUsageHintState({
    this.lastHintDay,
    this.lastScreenTimeHintDay,
    this.lastSleepHintDay,
    this.lastRolledDay,
    this.activeHintDay,
    this.activeHintKind,
    this.activeHintText,
  });

  final String? lastHintDay;
  final String? lastScreenTimeHintDay;
  final String? lastSleepHintDay;
  final String? lastRolledDay;
  final String? activeHintDay;
  final SolHintKind? activeHintKind;
  final String? activeHintText;

  static const empty = SolUsageHintState();

  SolUsageHintState copyWith({
    String? lastHintDay,
    String? lastScreenTimeHintDay,
    String? lastSleepHintDay,
    String? lastRolledDay,
    String? activeHintDay,
    SolHintKind? activeHintKind,
    String? activeHintText,
    bool clearActive = false,
  }) => SolUsageHintState(
    lastHintDay: lastHintDay ?? this.lastHintDay,
    lastScreenTimeHintDay: lastScreenTimeHintDay ?? this.lastScreenTimeHintDay,
    lastSleepHintDay: lastSleepHintDay ?? this.lastSleepHintDay,
    lastRolledDay: lastRolledDay ?? this.lastRolledDay,
    activeHintDay: clearActive ? null : (activeHintDay ?? this.activeHintDay),
    activeHintKind: clearActive ? null : (activeHintKind ?? this.activeHintKind),
    activeHintText: clearActive ? null : (activeHintText ?? this.activeHintText),
  );

  Map<String, Object?> toMap() => {
    if (lastHintDay != null) 'lastHintDay': lastHintDay,
    if (lastScreenTimeHintDay != null)
      'lastScreenTimeHintDay': lastScreenTimeHintDay,
    if (lastSleepHintDay != null) 'lastSleepHintDay': lastSleepHintDay,
    if (lastRolledDay != null) 'lastRolledDay': lastRolledDay,
    if (activeHintDay != null) 'activeHintDay': activeHintDay,
    if (activeHintKind != null) 'activeHintKind': activeHintKind!.name,
    if (activeHintText != null) 'activeHintText': activeHintText,
  };

  static SolUsageHintState fromMap(Object? raw) {
    if (raw is! Map) return empty;
    String? str(String key) => raw[key] is String ? raw[key] as String : null;
    final kindRaw = str('activeHintKind');
    final kind = SolHintKind.values
        .where((k) => k.name == kindRaw)
        .firstOrNull;
    return SolUsageHintState(
      lastHintDay: str('lastHintDay'),
      lastScreenTimeHintDay: str('lastScreenTimeHintDay'),
      lastSleepHintDay: str('lastSleepHintDay'),
      lastRolledDay: str('lastRolledDay'),
      activeHintDay: str('activeHintDay'),
      activeHintKind: kind,
      activeHintText: str('activeHintText'),
    );
  }
}

/// Output of evaluating today's Sol usage hint policy.
class SolUsageHintDecision {
  const SolUsageHintDecision({
    required this.hint,
    required this.nextState,
    required this.stateChanged,
  });

  final SolUsageHint? hint;
  final SolUsageHintState nextState;
  final bool stateChanged;
}

/// Minimum completed days with `topApps` before screen-time-goal hints can fire.
const solHintMinAppNameDays = 14;

/// Cooldowns in calendar days so hints stay genuinely occasional.
const solHintGlobalCooldownDays = 2;
const solHintScreenTimeCooldownDays = 7;
const solHintSleepCooldownDays = 3;

/// Pure policy deciding whether to attach at most one light usage hint to Sol's
/// session context today.
///
/// - Never fires unless [hintsEnabled] is true.
/// - Screen-time goal + top app hint fires only when [keepsAppNames] is also
///   true, there is an active `GoalMeasure.screenTime` goal, at least 14 days
///   of `topApps` have been collected, the screen-time goal has been missed
///   recently, a top app stands out, and a 50/50 roll succeeds.
/// - Sleep hint uses ONLY the single most recent night's sleep estimate
///   (today's morning row, or yesterday's only if still early morning before
///   today is collected) and rolls ~50% on noticeably short/late nights or
///   ~25% on ordinary nights.
SolUsageHintDecision evaluateSolUsageHint({
  required bool hintsEnabled,
  required bool keepsAppNames,
  required List<DailyFeatures> rows,
  required List<Goal> goals,
  required Set<String> restDays,
  required DateTime now,
  required SolUsageHintState state,
  required double Function() nextRoll,
}) {
  if (!hintsEnabled) {
    return SolUsageHintDecision(
      hint: null,
      nextState: state,
      stateChanged: false,
    );
  }

  final today = dateOnly(now);
  final todayKey = dayKey(today);

  // If we already rolled today, honor today's decision without re-rolling.
  if (state.lastRolledDay == todayKey) {
    if (state.activeHintDay == todayKey &&
        state.activeHintKind != null &&
        state.activeHintText != null &&
        state.activeHintText!.isNotEmpty) {
      // If the user turned off topAppNames after a screen-time-app hint was
      // cached earlier today, fail closed immediately.
      if (state.activeHintKind == SolHintKind.screenTimeGoal &&
          !keepsAppNames) {
        return SolUsageHintDecision(
          hint: null,
          nextState: state.copyWith(clearActive: true),
          stateChanged: true,
        );
      }
      return SolUsageHintDecision(
        hint: SolUsageHint(
          kind: state.activeHintKind!,
          text: state.activeHintText!,
        ),
        nextState: state,
        stateChanged: false,
      );
    }
    return SolUsageHintDecision(
      hint: null,
      nextState: state,
      stateChanged: false,
    );
  }

  // Respect global spacing between any two hints.
  if (_withinCooldown(state.lastHintDay, today, solHintGlobalCooldownDays)) {
    return SolUsageHintDecision(
      hint: null,
      nextState: state.copyWith(lastRolledDay: todayKey, clearActive: true),
      stateChanged: true,
    );
  }

  // Candidate 1: Missed screen-time goal + dominant app (after 14 days).
  if (keepsAppNames &&
      !_withinCooldown(
        state.lastScreenTimeHintDay,
        today,
        solHintScreenTimeCooldownDays,
      )) {
    final candidate = _screenTimeGoalCandidate(
      rows: rows,
      goals: goals,
      restDays: restDays,
      now: now,
    );
    if (candidate != null) {
      final passed = nextRoll() < 0.50;
      if (passed) {
        return SolUsageHintDecision(
          hint: candidate,
          nextState: state.copyWith(
            lastHintDay: todayKey,
            lastScreenTimeHintDay: todayKey,
            lastRolledDay: todayKey,
            activeHintDay: todayKey,
            activeHintKind: candidate.kind,
            activeHintText: candidate.text,
          ),
          stateChanged: true,
        );
      }
      // Failed the 50/50 roll for today — stay quiet for today.
      return SolUsageHintDecision(
        hint: null,
        nextState: state.copyWith(lastRolledDay: todayKey, clearActive: true),
        stateChanged: true,
      );
    }
  }

  // Candidate 2: Most recent single night's sleep estimate.
  if (!_withinCooldown(
    state.lastSleepHintDay,
    today,
    solHintSleepCooldownDays,
  )) {
    final sleepCandidate = _recentSleepCandidate(rows: rows, now: now);
    if (sleepCandidate != null) {
      final threshold = sleepCandidate.notable ? 0.50 : 0.25;
      final passed = nextRoll() < threshold;
      if (passed) {
        return SolUsageHintDecision(
          hint: sleepCandidate.hint,
          nextState: state.copyWith(
            lastHintDay: todayKey,
            lastSleepHintDay: todayKey,
            lastRolledDay: todayKey,
            activeHintDay: todayKey,
            activeHintKind: sleepCandidate.hint.kind,
            activeHintText: sleepCandidate.hint.text,
          ),
          stateChanged: true,
        );
      }
      return SolUsageHintDecision(
        hint: null,
        nextState: state.copyWith(lastRolledDay: todayKey, clearActive: true),
        stateChanged: true,
      );
    }
  }

  // No candidate was eligible right now; do not lock out today in case data
  // (e.g. morning catch-up) lands a moment later.
  return SolUsageHintDecision(
    hint: null,
    nextState: state,
    stateChanged: false,
  );
}

SolUsageHint? _screenTimeGoalCandidate({
  required List<DailyFeatures> rows,
  required List<Goal> goals,
  required Set<String> restDays,
  required DateTime now,
}) {
  final screenGoal = goals
      .where((g) => g.measure == GoalMeasure.screenTime)
      .firstOrNull;
  if (screenGoal == null) return null;

  if (countDaysWithAppNames(rows, now) < solHintMinAppNameDays) return null;

  final today = dateOnly(now);
  final yesterdayKey = dayKey(DateTime(today.year, today.month, today.day - 1));
  final byDay = {for (final r in rows) r.dayKey: r};
  final judgedDays = judgeGoals(
    goals: [screenGoal],
    rowsByDay: byDay,
    restDays: restDays,
    lastDay: yesterdayKey,
  );
  if (judgedDays.isEmpty) return null;

  // Yesterday must be a missed screen-time goal day.
  final yesterdayResult = judgedDays.last.results[screenGoal.id];
  if (yesterdayResult?.outcome != GoalOutcome.notThisTime) return null;

  // Look at the last 7 judged days for this screen-time goal.
  final judgedResults = <GoalResult>[
    for (final d in judgedDays)
      if (d.results[screenGoal.id]?.outcome == GoalOutcome.met ||
          d.results[screenGoal.id]?.outcome == GoalOutcome.notThisTime)
        d.results[screenGoal.id]!,
  ];
  final recentWindow = judgedResults.length <= 7
      ? judgedResults
      : judgedResults.sublist(judgedResults.length - 7);
  final missedCount = recentWindow
      .where((r) => r.outcome == GoalOutcome.notThisTime)
      .length;
  // Require a recurring pattern of misses (at least 4 of the last 7 judged
  // days, or all days if fewer than 4 judged days exist yet with at least 3).
  if (recentWindow.length < 3 || missedCount < math.min(4, recentWindow.length)) {
    return null;
  }

  final topSummary = summarizeTopApps(rows, now, windowDays: 14, limit: 1);
  if (topSummary.isEmpty) return null;
  final topApp = topSummary.apps.first;
  if (topApp.dailyAverageMinutes < 30 && topApp.shareOfScreenTime < 0.20) {
    return null;
  }

  final recentValues = [
    for (final r in recentWindow)
      if (r.value != null) r.value!,
  ];
  final recentAvg = recentValues.isEmpty
      ? screenGoal.target
      : (recentValues.reduce((a, b) => a + b) / recentValues.length).round();

  final targetStr = _shortDuration(screenGoal.target);
  final recentStr = _shortDuration(recentAvg);
  final appAvgStr = _shortDuration(topApp.dailyAverageMinutes.round());

  return SolUsageHint(
    kind: SolHintKind.screenTimeGoal,
    text:
        'Screen-time goal (at most $targetStr) has been missed lately '
        '(averaging $recentStr/day); ${topApp.name} has been their top app '
        '(~$appAvgStr/day over 2 weeks). If it fits naturally, lightly mention '
        'stepping away or getting some fresh air—never lecture.',
  );
}

({SolUsageHint hint, bool notable})? _recentSleepCandidate({
  required List<DailyFeatures> rows,
  required DateTime now,
}) {
  final today = dateOnly(now);
  final todayKey = dayKey(today);
  final yesterdayKey = dayKey(DateTime(today.year, today.month, today.day - 1));
  final byDay = {for (final r in rows) r.dayKey: r};

  // Prefer today's row (last night ended this morning). Only fall back to
  // yesterday's night if it is still early morning before today's catch-up.
  DailyFeatures? recent = byDay[todayKey];
  if (!_hasCompleteSleep(recent) && now.hour < 10) {
    recent = byDay[yesterdayKey];
  }
  if (!_hasCompleteSleep(recent)) return null;

  final sleepMinutes = recent!.estimatedSleepMinutes!;
  final startMinute = recent.estimatedSleepStartMinute!;
  final endMinute = recent.estimatedSleepEndMinute!;

  // Compare with recent median sleep duration / bedtime if at least 4 prior
  // nights exist, so notably short or late nights get a higher chance (~50%).
  final priorDurations = <int>[];
  final priorOnsets = <int>[];
  for (final r in rows) {
    if (r.dayKey == recent.dayKey || !_hasCompleteSleep(r)) continue;
    final parsed = DateTime.tryParse(r.dayKey);
    if (parsed == null || today.difference(dateOnly(parsed)).inDays > 14) {
      continue;
    }
    priorDurations.add(r.estimatedSleepMinutes!);
    priorOnsets.add(_sinceSix(r.estimatedSleepStartMinute!));
  }

  var notable = sleepMinutes < 360; // Under 6 hours estimated.
  if (!notable && priorDurations.length >= 4) {
    priorDurations.sort();
    priorOnsets.sort();
    final medianDuration = priorDurations[priorDurations.length ~/ 2];
    final medianOnset = priorOnsets[priorOnsets.length ~/ 2];
    final onset = _sinceSix(startMinute);
    if (medianDuration - sleepMinutes >= 60 || onset - medianOnset >= 60) {
      notable = true;
    }
  }

  final downStr = _clock12(startMinute);
  final upStr = _clock12(endMinute);
  final durStr = _shortDuration(sleepMinutes);

  return (
    hint: SolUsageHint(
      kind: SolHintKind.recentSleep,
      text:
          'Last night phone-down estimate was roughly $downStr to $upStr '
          '(~$durStr; a phone-down estimate, not exact sleep). If it fits '
          'naturally, casually check how rested they feel without stating it as fact.',
    ),
    notable: notable,
  );
}

bool _hasCompleteSleep(DailyFeatures? row) =>
    row != null &&
    row.estimatedSleepMinutes != null &&
    row.estimatedSleepStartMinute != null &&
    row.estimatedSleepEndMinute != null;

int _sinceSix(int minuteOfDay) => (minuteOfDay - 18 * 60 + 1440) % 1440;

bool _withinCooldown(String? lastDayKey, DateTime today, int cooldownDays) {
  if (lastDayKey == null) return false;
  final parsed = DateTime.tryParse(lastDayKey);
  if (parsed == null) return false;
  final elapsed = today.difference(dateOnly(parsed)).inDays;
  return elapsed >= 0 && elapsed < cooldownDays;
}

String _shortDuration(int minutes) {
  final clamped = math.max(1, minutes);
  final h = clamped ~/ 60;
  final m = clamped % 60;
  if (h == 0) return '${m}m';
  if (m == 0) return '${h}h';
  return '${h}h ${m}m';
}

String _clock12(int minuteOfDay) {
  final h24 = (minuteOfDay ~/ 60) % 24;
  final m = minuteOfDay % 60;
  final period = h24 >= 12 ? 'PM' : 'AM';
  final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
  return '$h12:${m.toString().padLeft(2, '0')} $period';
}
