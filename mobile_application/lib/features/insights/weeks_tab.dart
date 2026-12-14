import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/constants/moods.dart';
import '../../core/models/session_input.dart';
import '../../core/models/session_record.dart';
import '../../core/theme/solace_palette.dart';
import '../../domain/insights/weekly_recap.dart';
import '../../domain/insights/weeks_graph.dart';
import '../goals/goals_controller.dart';
import '../journal/session_detail_page.dart';
import '../sessions/session_controller.dart';
import '../suggestions/suggestion_controller.dart';
import 'insight_widgets.dart';
import 'mood_tab.dart' show moodColors;
import 'weeks_mood_graph.dart';

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];
const _weekdaysShort = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _weekdaysPlural = [
  'Mondays',
  'Tuesdays',
  'Wednesdays',
  'Thursdays',
  'Fridays',
  'Saturdays',
  'Sundays',
];

const _plum = Color(0xFF62518A);
const _plumSoft = Color(0xFFECE5FA);
const _plumWash = Color(0xFFF8F3FF);
const _sage = Color(0xFF8DBB9A);
const _sageDeep = Color(0xFF477450);

/// Growing mood graph & visual weekly reflections under Insights → Weeks.
class WeeksTab extends StatefulWidget {
  const WeeksTab({
    required this.sessionController,
    this.suggestionController,
    this.goals,
    this.clock,
    super.key,
  });

  final SessionController sessionController;
  final SuggestionController? suggestionController;

  /// The person's phone goals, so a week can visualize how they went.
  final GoalsController? goals;
  final DateTime Function()? clock;

  static String rangeLabel(WeekRecap week) =>
      _formatDateSpan(week.weekStart, week.weekEnd);

  @override
  State<WeeksTab> createState() => _WeeksTabState();
}

String _formatDateSpan(DateTime a, DateTime b) => a.month == b.month
    ? '${a.day}–${b.day} ${_months[b.month - 1]}'
    : '${a.day} ${_months[a.month - 1]} – ${b.day} ${_months[b.month - 1]}';

String _shortStart(DateTime d) => '${d.day} ${_months[d.month - 1]}';

class _WeeksTabState extends State<WeeksTab> {
  WeeksGraphRange _range = WeeksGraphRange.week;
  int? _selectedWeekIndex;
  String? _selectedEntryId;
  bool _listView = false;
  bool _showCorrections = true;
  String? _focusedMood;

  String? _pickDefaultEntryId(WeeksGraphScope scope) {
    final pool = scope.plottableEntries.isNotEmpty
        ? scope.plottableEntries
        : scope.entries;
    if (pool.isEmpty) return null;
    // Prefer the newest corrected entry so edits are immediately discoverable.
    for (final e in pool.reversed) {
      if (e.isCorrected) return e.session.id;
    }
    return pool.last.session.id;
  }

  void _setRange(WeeksGraphRange next, List<GraphWeek> allWeeks, DateTime now) {
    if (_range == next) return;
    HapticFeedback.selectionClick();
    final weekIdx = (_selectedWeekIndex ?? (allWeeks.length - 1)).clamp(
      0,
      allWeeks.length - 1,
    );
    final nextScope = buildGraphScope(
      allWeeks: allWeeks,
      range: next,
      selectedWeekIndex: weekIdx,
      now: now,
    );
    setState(() {
      _range = next;
      if (_selectedEntryId == null ||
          !nextScope.entries.any((e) => e.session.id == _selectedEntryId)) {
        _selectedEntryId = _pickDefaultEntryId(nextScope);
      }
    });
  }

  void _stepWeek(int delta, List<GraphWeek> allWeeks, DateTime now) {
    final cur = (_selectedWeekIndex ?? (allWeeks.length - 1)).clamp(
      0,
      allWeeks.length - 1,
    );
    final next = (cur + delta).clamp(0, allWeeks.length - 1);
    if (next == cur) return;
    HapticFeedback.selectionClick();
    final nextScope = buildGraphScope(
      allWeeks: allWeeks,
      range: _range,
      selectedWeekIndex: next,
      now: now,
    );
    setState(() {
      _selectedWeekIndex = next;
      _selectedEntryId = _pickDefaultEntryId(nextScope);
    });
  }

  void _jumpToWeek(int weekIndex, List<GraphWeek> allWeeks, DateTime now) {
    HapticFeedback.selectionClick();
    final idx = weekIndex.clamp(0, allWeeks.length - 1);
    final nextScope = buildGraphScope(
      allWeeks: allWeeks,
      range: WeeksGraphRange.week,
      selectedWeekIndex: idx,
      now: now,
    );
    setState(() {
      _range = WeeksGraphRange.week;
      _selectedWeekIndex = idx;
      _selectedEntryId = _pickDefaultEntryId(nextScope);
    });
  }

  void _toggleMoodFilter(String? mood, WeeksGraphScope scope) {
    setState(() {
      _focusedMood = (_focusedMood == mood) ? null : mood;
      if (_focusedMood != null) {
        final current = scope.entries
            .where((e) => e.session.id == _selectedEntryId)
            .firstOrNull;
        if (current?.effectiveMood != _focusedMood) {
          final match = scope.entries
              .where((e) => e.effectiveMood == _focusedMood)
              .lastOrNull;
          if (match != null) _selectedEntryId = match.session.id;
        }
      }
    });
  }

  void _openSession(SessionRecord session) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SessionDetailPage(
          session: session,
          onDelete: (s) => widget.sessionController.deleteSession(s.id),
          onReanalyze: widget.sessionController.reanalyze,
          onReview: widget.sessionController.reviewReading,
        ),
      ),
    );
  }

  String _eyebrowFor(WeeksGraphScope scope, DateTime now) {
    switch (scope.range) {
      case WeeksGraphRange.all:
        return 'GROWING JOURNEY';
      case WeeksGraphRange.fourWeeks:
        return '${scope.weeks.length}-WEEK WINDOW';
      case WeeksGraphRange.week:
        final w = scope.weeks.first;
        if (w.isCurrent) return 'THIS WEEK';
        final thisMonday = mondayOf(now);
        final diffWeeks = (thisMonday.difference(w.weekStart).inDays / 7)
            .round();
        if (diffWeeks == 1) return 'LAST WEEK';
        if (diffWeeks > 1) return '$diffWeeks WEEKS AGO';
        return 'WEEK';
    }
  }

  String _titleFor(WeeksGraphScope scope) {
    switch (scope.range) {
      case WeeksGraphRange.week:
        final w = scope.weeks.first;
        return _formatDateSpan(w.weekStart, w.weekEnd);
      case WeeksGraphRange.fourWeeks:
        return _formatDateSpan(
          scope.weeks.first.weekStart,
          scope.weeks.last.weekEnd,
        );
      case WeeksGraphRange.all:
        final n = scope.weeks.length;
        return '$n ${n == 1 ? 'week' : 'weeks'} of entries';
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.sessionController,
        if (widget.suggestionController != null) widget.suggestionController!,
        if (widget.goals != null) widget.goals!,
      ]),
      builder: (context, _) {
        final now = (widget.clock ?? DateTime.now)();
        final palette = SolaceColors.from(context);
        final isTwilight =
            palette.background == SolaceColors.softTwilight.background;
        final barTrack = isTwilight
            ? const Color(0xFFECE7F7)
            : const Color(0xFFF4EEDF);

        final allWeeks = buildGraphWeeks(
          sessions: widget.sessionController.sessions,
          history: widget.suggestionController?.history ?? const [],
          now: now,
          goalDays: widget.goals?.days ?? const [],
          activityTitleFor: (id) =>
              widget.suggestionController?.activityFor(id)?.title,
        );

        if (allWeeks.isEmpty) {
          return const InsightEmpty(
            icon: Icons.calendar_view_week_rounded,
            title: 'Your mood graph grows here',
            body:
                'Each journal entry adds a dot to your week. Patterns and '
                'your mood edits show up right away.',
          );
        }

        final weekIdx = (_selectedWeekIndex ?? (allWeeks.length - 1)).clamp(
          0,
          allWeeks.length - 1,
        );
        final scope = buildGraphScope(
          allWeeks: allWeeks,
          range: _range,
          selectedWeekIndex: weekIdx,
          now: now,
        );

        final activeEntryId =
            (_selectedEntryId != null &&
                scope.entries.any((e) => e.session.id == _selectedEntryId))
            ? _selectedEntryId
            : _pickDefaultEntryId(scope);

        final activeEntry = scope.entries
            .where((e) => e.session.id == activeEntryId)
            .firstOrNull;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // =================================================================
            // FLAT TOP CONTROLS (directly on Solace canvas — zero nested boxes)
            // =================================================================
            _RangeSwitcher(
              selected: _range,
              surface: palette.surface,
              ink: palette.ink,
              muted: palette.mutedInk,
              onChanged: (r) => _setRange(r, allWeeks, now),
            ),
            const SizedBox(height: 12),
            _PeriodNavigator(
              eyebrow: _eyebrowFor(scope, now),
              title: _titleFor(scope),
              subtitle:
                  '${scope.entries.length} ${scope.entries.length == 1 ? 'journal' : 'journals'} · '
                  '${scope.activeDays} active ${scope.activeDays == 1 ? 'day' : 'days'}',
              isGrowing: scope.range != WeeksGraphRange.all && scope.isGrowing,
              canPrev: scope.canStepPrev,
              canNext: scope.canStepNext,
              surface: palette.surface,
              ink: palette.ink,
              muted: palette.mutedInk,
              onPrev: () => _stepWeek(-1, allWeeks, now),
              onNext: () => _stepWeek(1, allWeeks, now),
            ),
            const SizedBox(height: 12),

            // =================================================================
            // CARD 1: FULL-WIDTH MOOD GRAPH (single clean card, frosted Y-axis)
            // =================================================================
            InsightCard(
              key: const ValueKey('weeks-hero-card'),
              padding: const EdgeInsets.fromLTRB(12, 13, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        Text(
                          _listView ? 'JOURNAL ENTRIES' : 'MOOD GRAPH',
                          style: TextStyle(
                            fontSize: 10.8,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.0,
                            color: palette.mutedInk,
                          ),
                        ),
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            if (_focusedMood != null)
                              _FilterChipPill(
                                label: Moods.display(_focusedMood),
                                dotColor:
                                    moodColors[_focusedMood] ??
                                    const Color(0xFFB4ADD6),
                                surface: palette.surface,
                                onTap: () => _toggleMoodFilter(null, scope),
                              ),
                            if (!_listView)
                              _CorrectionsTogglePill(
                                count: scope.correctedCount,
                                enabled: _showCorrections,
                                surface: palette.surface,
                                muted: palette.mutedInk,
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  setState(
                                    () => _showCorrections = !_showCorrections,
                                  );
                                },
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      for (final list in [false, true])
                        Expanded(
                          child: Semantics(
                            selected: _listView == list,
                            child: TextButton.icon(
                              key: ValueKey(
                                list ? 'weeks-list' : 'weeks-chart',
                              ),
                              onPressed: () => setState(() => _listView = list),
                              style: TextButton.styleFrom(
                                foregroundColor: palette.ink,
                                backgroundColor: _listView == list
                                    ? palette.chipSurface
                                    : Colors.transparent,
                                minimumSize: const Size(0, 48),
                              ),
                              icon: Icon(
                                list
                                    ? Icons.list_rounded
                                    : Icons.show_chart_rounded,
                                size: 18,
                              ),
                              label: Text(list ? 'List' : 'Chart'),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_listView)
                    _WeeksEntries(
                      key: ValueKey((_range, weekIdx, _focusedMood)),
                      entries: scope.entries,
                      selectedId: activeEntryId,
                      focusedMood: _focusedMood,
                      onSelect: (entry) => setState(() {
                        _selectedEntryId = entry.session.id;
                        if (_focusedMood != entry.effectiveMood) {
                          _focusedMood = null;
                        }
                      }),
                    )
                  else
                    WeeksMoodGraph(
                      scope: scope,
                      selectedEntryId: activeEntryId,
                      showCorrections: _showCorrections,
                      focusedMood: _focusedMood,
                      onSelectEntry: (id) =>
                          setState(() => _selectedEntryId = id),
                      onToggleMoodFilter: (mood) =>
                          _toggleMoodFilter(mood, scope),
                    ),
                ],
              ),
            ),

            // =================================================================
            // CARD 2: ENTRY INSPECTOR (clean sibling card directly underneath)
            // =================================================================
            if (activeEntry != null) ...[
              const SizedBox(height: 12),
              _EntryInspector(
                scope: scope,
                entry: activeEntry,
                surface: palette.surface,
                ink: palette.ink,
                muted: palette.mutedInk,
                barTrack: barTrack,
                onSelectEntry: (id) {
                  HapticFeedback.selectionClick();
                  setState(() => _selectedEntryId = id);
                },
                onOpen: () => _openSession(activeEntry.session),
              ),
            ],

            // =================================================================
            // AT A GLANCE: GRAPHICAL METRIC CARDS
            // =================================================================
            const InsightLabel('AT A GLANCE'),
            _EmotionMixCard(
              scope: scope,
              focusedMood: _focusedMood,
              ink: palette.ink,
              muted: palette.mutedInk,
              barTrack: barTrack,
              onTapMood: (m) => _toggleMoodFilter(m, scope),
            ),
            const SizedBox(height: 12),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _ThingsTriedCard(
                      scope: scope,
                      ink: palette.ink,
                      muted: palette.mutedInk,
                      barTrack: barTrack,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _PhoneGoalsCard(
                      scope: scope,
                      ink: palette.ink,
                      muted: palette.mutedInk,
                      barTrack: barTrack,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _CheckinRhythmCard(
              scope: scope,
              ink: palette.ink,
              muted: palette.mutedInk,
              barTrack: barTrack,
            ),

            // =================================================================
            // YOUR GROWING WEEKS: MINI SPARKLINE SHELF
            // =================================================================
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 22, 2, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'YOUR GROWING WEEKS',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.3,
                        color: palette.mutedInk,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${allWeeks.length} ${allWeeks.length == 1 ? 'week' : 'weeks'}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: palette.mutedInk,
                    ),
                  ),
                ],
              ),
            ),
            _WeekSparklineShelf(
              allWeeks: allWeeks,
              activeWeekIndex: _range == WeeksGraphRange.week ? weekIdx : null,
              surface: palette.surface,
              ink: palette.ink,
              muted: palette.mutedInk,
              onSelectWeek: (idx) => _jumpToWeek(idx, allWeeks, now),
            ),
          ],
        );
      },
    );
  }
}

// =============================================================================
// HEADER CONTROLS (Range Switcher, Period Stepper, Filter & Correction Pills)
// =============================================================================

/// A bounded slice keeps long histories usable inside the tab's outer scroll view.
class _WeeksEntries extends StatefulWidget {
  const _WeeksEntries({
    required this.entries,
    required this.selectedId,
    required this.focusedMood,
    required this.onSelect,
    super.key,
  });
  final List<GraphEntry> entries;
  final String? selectedId;
  final String? focusedMood;
  final ValueChanged<GraphEntry> onSelect;

  @override
  State<_WeeksEntries> createState() => _WeeksEntriesState();
}

class _WeeksEntriesState extends State<_WeeksEntries> {
  static const _size = 7;
  int _page = 0;

  void _followSelection() {
    final index = widget.entries.indexWhere(
      (e) => e.session.id == widget.selectedId,
    );
    _page = index < 0 ? 0 : index ~/ _size;
  }

  @override
  void initState() {
    super.initState();
    _followSelection();
  }

  @override
  void didUpdateWidget(_WeeksEntries oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedId != widget.selectedId ||
        oldWidget.entries.length != widget.entries.length) {
      _followSelection();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    final labels = MaterialLocalizations.of(context);
    final start = _page * _size;
    final count = widget.entries.length;
    return Column(
      children: [
        if (count > _size)
          Row(
            children: [
              IconButton(
                tooltip: 'Earlier entries',
                onPressed: start > 0 ? () => setState(() => _page--) : null,
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Expanded(
                child: Text(
                  '${start + 1}–${math.min(start + _size, count)} of $count',
                  textAlign: TextAlign.center,
                ),
              ),
              IconButton(
                tooltip: 'Later entries',
                onPressed: start + _size < count
                    ? () => setState(() => _page++)
                    : null,
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
        for (final entry in widget.entries.skip(start).take(_size))
          Builder(
            builder: (context) {
              final date = entry.session.createdAt;
              final selected = entry.session.id == widget.selectedId;
              final mood = entry.effectiveMood;
              final focused = mood != null && mood == widget.focusedMood;
              final time = labels.formatTimeOfDay(
                TimeOfDay.fromDateTime(date),
                alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(
                  context,
                ),
              );
              return Material(
                color: selected ? colors.chipSurface : Colors.transparent,
                borderRadius: BorderRadius.circular(14),
                child: ListTile(
                  key: ValueKey('weeks-row-${entry.session.id}'),
                  selected: selected,
                  selectedColor: colors.ink,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                  minLeadingWidth: 12,
                  leading: CircleAvatar(
                    radius: 6,
                    backgroundColor: moodColors[mood] ?? colors.mutedInk,
                  ),
                  title: Text(
                    entry.session.isPrivate
                        ? 'Private'
                        : mood == null
                        ? 'No reading'
                        : Moods.display(mood),
                    style: TextStyle(
                      color: colors.ink,
                      fontWeight: focused ? FontWeight.w900 : FontWeight.w700,
                    ),
                  ),
                  subtitle: Text(
                    '${labels.formatMediumDate(date)} · $time · ${_modeName(entry.session.mode)}${entry.isCorrected ? " · Edited" : ""}',
                    style: TextStyle(color: colors.mutedInk),
                  ),
                  trailing: selected ? const Icon(Icons.check_rounded) : null,
                  onTap: () => widget.onSelect(entry),
                ),
              );
            },
          ),
      ],
    );
  }
}

class _RangeSwitcher extends StatelessWidget {
  const _RangeSwitcher({
    required this.selected,
    required this.surface,
    required this.ink,
    required this.muted,
    required this.onChanged,
  });

  final WeeksGraphRange selected;
  final Color surface;
  final Color ink;
  final Color muted;
  final ValueChanged<WeeksGraphRange> onChanged;

  @override
  Widget build(BuildContext context) {
    const options = [
      (WeeksGraphRange.week, 'Week'),
      (WeeksGraphRange.fourWeeks, '4 Weeks'),
      (WeeksGraphRange.all, 'Growing (All)'),
    ];
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: ink.withValues(alpha: 0.055),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          for (final (range, label) in options)
            Expanded(
              child: GestureDetector(
                key: ValueKey('weeks-range-${range.name}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(range),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(vertical: 7.5),
                  decoration: BoxDecoration(
                    color: selected == range ? surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    boxShadow: selected == range
                        ? [
                            BoxShadow(
                              color: ink.withValues(alpha: 0.10),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : null,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: selected == range ? _plum : muted,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PeriodNavigator extends StatelessWidget {
  const _PeriodNavigator({
    required this.eyebrow,
    required this.title,
    required this.subtitle,
    required this.isGrowing,
    required this.canPrev,
    required this.canNext,
    required this.surface,
    required this.ink,
    required this.muted,
    required this.onPrev,
    required this.onNext,
  });

  final String eyebrow;
  final String title;
  final String subtitle;
  final bool isGrowing;
  final bool canPrev;
  final bool canNext;
  final Color surface;
  final Color ink;
  final Color muted;
  final VoidCallback onPrev;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _StepperIconButton(
          key: const ValueKey('weeks-prev-period'),
          icon: Icons.chevron_left_rounded,
          enabled: canPrev,
          surface: surface,
          ink: ink,
          onTap: onPrev,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            children: [
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                runSpacing: 4,
                children: [
                  Text(
                    eyebrow,
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.0,
                      color: _plum,
                    ),
                  ),
                  if (isGrowing)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: _sage,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: const Text(
                        'GROWING',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w800,
                  color: ink,
                  height: 1.2,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: muted,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        _StepperIconButton(
          key: const ValueKey('weeks-next-period'),
          icon: Icons.chevron_right_rounded,
          enabled: canNext,
          surface: surface,
          ink: ink,
          onTap: onNext,
        ),
      ],
    );
  }
}

class _StepperIconButton extends StatelessWidget {
  const _StepperIconButton({
    required this.icon,
    required this.enabled,
    required this.surface,
    required this.ink,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final bool enabled;
  final Color surface;
  final Color ink;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1.0 : 0.34,
      child: Material(
        color: surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(11),
          side: BorderSide(color: ink.withValues(alpha: 0.09)),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: enabled ? onTap : null,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(icon, size: 20, color: ink),
          ),
        ),
      ),
    );
  }
}

class _CorrectionsTogglePill extends StatelessWidget {
  const _CorrectionsTogglePill({
    required this.count,
    required this.enabled,
    required this.surface,
    required this.muted,
    required this.onTap,
  });

  final int count;
  final bool enabled;
  final Color surface;
  final Color muted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const ValueKey('weeks-toggle-corrections'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
        decoration: BoxDecoration(
          color: enabled ? surface : Colors.transparent,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: enabled
                ? _plum.withValues(alpha: 0.28)
                : muted.withValues(alpha: 0.25),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: enabled ? _plum : muted.withValues(alpha: 0.5),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                'Corrections ($count)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: enabled ? _plum : muted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FilterChipPill extends StatelessWidget {
  const _FilterChipPill({
    required this.label,
    required this.dotColor,
    required this.surface,
    required this.onTap,
  });

  final String label;
  final Color dotColor;
  final Color surface;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const ValueKey('weeks-clear-mood-filter'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4.5),
        decoration: BoxDecoration(
          color: dotColor.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: dotColor.withValues(alpha: 0.55)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: insightInk,
                ),
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.close_rounded, size: 13, color: insightInk),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// INLINE ENTRY INSPECTOR (Day Multi-Entry Pill Switcher + Sequential Steppers)
// =============================================================================

class _EntryInspector extends StatelessWidget {
  const _EntryInspector({
    required this.scope,
    required this.entry,
    required this.surface,
    required this.ink,
    required this.muted,
    required this.barTrack,
    required this.onSelectEntry,
    required this.onOpen,
  });

  final WeeksGraphScope scope;
  final GraphEntry entry;
  final Color surface;
  final Color ink;
  final Color muted;
  final Color barTrack;
  final ValueChanged<String> onSelectEntry;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final allEntries = scope.entries;
    final currentIndex = allEntries.indexWhere(
      (e) => e.session.id == entry.session.id,
    );
    final dayEntries = [
      for (final e in allEntries)
        if (e.dayKeyStr == entry.dayKeyStr) e,
    ];

    final localizations = MaterialLocalizations.of(context);
    String formatTime(DateTime dt) =>
        localizations.formatTimeOfDay(TimeOfDay.fromDateTime(dt));

    final dayTitle =
        '${_weekdaysShort[entry.weekdayIndex]} ${entry.session.createdAt.day} '
        '${_months[entry.session.createdAt.month - 1]}';
    final effColor =
        (entry.effectiveMood == null
            ? null
            : moodColors[entry.effectiveMood]) ??
        const Color(0xFFB4ADD6);
    final engColor =
        (entry.engineMood == null ? null : moodColors[entry.engineMood]) ??
        const Color(0xFFB4ADD6);
    final pattern = entry.session.reading?.pattern;
    final text = entry.session.text?.trim() ?? '';

    return InsightCard(
      key: const ValueKey('weeks-entry-inspector'),
      padding: const EdgeInsets.fromLTRB(15, 13, 15, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top header: Day label + sequential ‹ N/M › entry stepper
          Row(
            children: [
              Expanded(
                child: Text(
                  dayEntries.length > 1
                      ? '$dayTitle · ${dayEntries.length} entries'
                      : '$dayTitle · ${formatTime(entry.session.createdAt)}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: dayEntries.length > 1 ? _plum : muted,
                  ),
                ),
              ),
              if (allEntries.length > 1)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _MiniStepArrow(
                      key: const ValueKey('weeks-entry-prev'),
                      icon: Icons.chevron_left_rounded,
                      enabled: currentIndex > 0,
                      ink: ink,
                      barTrack: barTrack,
                      onTap: () => onSelectEntry(
                        allEntries[currentIndex - 1].session.id,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        '${currentIndex + 1}/${allEntries.length}',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: muted,
                        ),
                      ),
                    ),
                    _MiniStepArrow(
                      key: const ValueKey('weeks-entry-next'),
                      icon: Icons.chevron_right_rounded,
                      enabled: currentIndex < allEntries.length - 1,
                      ink: ink,
                      barTrack: barTrack,
                      onTap: () => onSelectEntry(
                        allEntries[currentIndex + 1].session.id,
                      ),
                    ),
                  ],
                ),
            ],
          ),

          // Multi-entry pill switcher whenever a day has 2+ entries
          if (dayEntries.length > 1) ...[
            const SizedBox(height: 8),
            _DayEntryPillStrip(
              dayEntries: dayEntries,
              selectedEntryId: entry.session.id,
              formatTime: formatTime,
              ink: ink,
              muted: muted,
              barTrack: barTrack,
              onSelectEntry: onSelectEntry,
            ),
            const SizedBox(height: 9),
            Divider(height: 1, color: ink.withValues(alpha: 0.08)),
          ],

          const SizedBox(height: 8),

          // Mode + time + Open › action
          Row(
            children: [
              Expanded(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    Icon(
                      _modeIcon(entry.session.mode),
                      size: 15,
                      color: effColor,
                    ),
                    if (dayEntries.length > 1)
                      Text(
                        formatTime(entry.session.createdAt),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: ink,
                        ),
                      ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: barTrack,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        pattern != null && pattern.isNotEmpty
                            ? '${_modeName(entry.session.mode)} ($pattern)'
                            : _modeName(entry.session.mode),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                key: const ValueKey('weeks-open-entry'),
                behavior: HitTestBehavior.opaque,
                onTap: onOpen,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Open',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: _plum,
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, size: 16, color: _plum),
                    ],
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 8),

          // Mood provenance row (Engine estimate -> User correction)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (entry.isCorrected && entry.effectiveMood != null) ...[
                if (entry.engineMood != null) ...[
                  Text(
                    'Engine read',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: muted,
                    ),
                  ),
                  _MoodBadge(
                    label: Moods.display(entry.engineMood),
                    color: engColor,
                    borderColor: engColor.withValues(alpha: 0.75),
                    ink: ink,
                  ),
                  const Icon(
                    Icons.arrow_forward_rounded,
                    size: 13,
                    color: _plum,
                  ),
                ] else ...[
                  Text(
                    'Engine unsure →',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: muted,
                    ),
                  ),
                ],
                const Text(
                  'You set',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: _plum,
                  ),
                ),
                _MoodBadge(
                  label: Moods.display(entry.effectiveMood),
                  color: effColor,
                  borderColor: _plum,
                  borderWidth: 1.5,
                  ink: ink,
                ),
              ] else if (entry.effectiveMood != null) ...[
                _MoodBadge(
                  label: Moods.display(entry.effectiveMood),
                  color: effColor,
                  ink: ink,
                ),
                Text(
                  switch (entry.provenance) {
                    MoodProvenance.userConfirmedModel => '✓ Confirmed by you',
                    MoodProvenance.userReported => 'Picked by you',
                    MoodProvenance.modelEstimate =>
                      entry.session.reading?.tier != null
                          ? 'Engine reading (${entry.session.reading!.tier})'
                          : 'Engine reading',
                    _ => '',
                  },
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: entry.isConfirmed ? _sageDeep : muted,
                  ),
                ),
              ] else ...[
                _MoodBadge(
                  label: entry.session.isPrivate
                      ? 'Private'
                      : entry.session.reading == null
                      ? 'Not read yet'
                      : (entry.provenance == MoodProvenance.noneFits
                            ? 'None fits'
                            : 'Unsure'),
                  color: const Color(0xFF8E9BBE),
                  ink: ink,
                ),
              ],
            ],
          ),

          if (text.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '“$text”',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.2,
                height: 1.42,
                fontWeight: FontWeight.w600,
                color: muted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DayEntryPillStrip extends StatefulWidget {
  const _DayEntryPillStrip({
    required this.dayEntries,
    required this.selectedEntryId,
    required this.formatTime,
    required this.ink,
    required this.muted,
    required this.barTrack,
    required this.onSelectEntry,
  });

  final List<GraphEntry> dayEntries;
  final String selectedEntryId;
  final String Function(DateTime) formatTime;
  final Color ink;
  final Color muted;
  final Color barTrack;
  final ValueChanged<String> onSelectEntry;

  @override
  State<_DayEntryPillStrip> createState() => _DayEntryPillStripState();
}

class _DayEntryPillStripState extends State<_DayEntryPillStrip> {
  final _scrollController = ScrollController();
  final _stripKey = GlobalKey();
  final _keys = <String, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    _scrollActiveIntoView(animate: false);
  }

  @override
  void didUpdateWidget(covariant _DayEntryPillStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedEntryId != widget.selectedEntryId) {
      _scrollActiveIntoView(animate: true);
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollActiveIntoView({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final pillBox =
          _keys[widget.selectedEntryId]?.currentContext?.findRenderObject()
              as RenderBox?;
      final stripBox =
          _stripKey.currentContext?.findRenderObject() as RenderBox?;
      if (pillBox == null || stripBox == null) return;
      final pillLeft = pillBox
          .localToGlobal(Offset.zero, ancestor: stripBox)
          .dx;
      final pillCenter = pillLeft + pillBox.size.width / 2;
      final desired =
          (_scrollController.offset + pillCenter - stripBox.size.width / 2)
              .clamp(0.0, _scrollController.position.maxScrollExtent);
      if (animate) {
        _scrollController.animateTo(
          desired,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      } else {
        _scrollController.jumpTo(desired);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: _stripKey,
      height: 34,
      child: SingleChildScrollView(
        controller: _scrollController,
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        child: Row(
          children: [
            for (var i = 0; i < widget.dayEntries.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              () {
                final de = widget.dayEntries[i];
                final id = de.session.id;
                final key = _keys.putIfAbsent(id, GlobalKey.new);
                final isAct = id == widget.selectedEntryId;
                final dotC =
                    (de.effectiveMood == null
                        ? null
                        : moodColors[de.effectiveMood]) ??
                    const Color(0xFFB4ADD6);
                final labelMood = de.session.isPrivate
                    ? 'Private'
                    : de.effectiveMood != null
                    ? Moods.display(de.effectiveMood)
                    : 'Unread';
                return GestureDetector(
                  key: ValueKey('weeks-day-pill-$id'),
                  onTap: () => widget.onSelectEntry(id),
                  child: Container(
                    key: key,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isAct
                          ? _plumWash
                          : widget.barTrack.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(99),
                      border: Border.all(
                        color: isAct
                            ? _plum
                            : widget.ink.withValues(alpha: 0.08),
                        width: isAct ? 1.4 : 1.0,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7.5,
                          height: 7.5,
                          decoration: BoxDecoration(
                            color: dotC,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          '${widget.formatTime(de.session.createdAt)} · $labelMood',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: isAct ? widget.ink : widget.muted,
                          ),
                        ),
                        if (de.isCorrected) ...[
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.edit_rounded,
                            size: 11,
                            color: _plum,
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              }(),
            ],
          ],
        ),
      ),
    );
  }
}

class _MiniStepArrow extends StatelessWidget {
  const _MiniStepArrow({
    required this.icon,
    required this.enabled,
    required this.ink,
    required this.barTrack,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final bool enabled;
  final Color ink;
  final Color barTrack;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1.0 : 0.30,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: barTrack,
            borderRadius: BorderRadius.circular(7),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: 16, color: ink),
        ),
      ),
    );
  }
}

class _MoodBadge extends StatelessWidget {
  const _MoodBadge({
    required this.label,
    required this.color,
    required this.ink,
    this.borderColor,
    this.borderWidth = 1.0,
  });

  final String label;
  final Color color;
  final Color ink;
  final Color? borderColor;
  final double borderWidth;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.19),
        borderRadius: BorderRadius.circular(99),
        border: borderColor != null
            ? Border.all(color: borderColor!, width: borderWidth)
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7.5,
            height: 7.5,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.2,
              fontWeight: FontWeight.w800,
              color: ink,
            ),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// GRAPHICAL METRIC CARD 1: MOST FREQUENT MOOD & EMOTION MIX
// =============================================================================

class _EmotionMixCard extends StatelessWidget {
  const _EmotionMixCard({
    required this.scope,
    required this.focusedMood,
    required this.ink,
    required this.muted,
    required this.barTrack,
    required this.onTapMood,
  });

  final WeeksGraphScope scope;
  final String? focusedMood;
  final Color ink;
  final Color muted;
  final Color barTrack;
  final ValueChanged<String> onTapMood;

  @override
  Widget build(BuildContext context) {
    final totalMooded = scope.plottableEntries.length;
    final topMood = scope.topMood;
    final maxCount = math.max(1, scope.topMoodCount);

    return InsightCard(
      key: const ValueKey('weeks-emotion-mix'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'MOST FREQUENT MOOD',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                        color: muted,
                      ),
                    ),
                    const SizedBox(height: 5),
                    if (topMood != null)
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          Container(
                            width: 13,
                            height: 13,
                            decoration: BoxDecoration(
                              color:
                                  moodColors[topMood] ??
                                  const Color(0xFFB4ADD6),
                              shape: BoxShape.circle,
                            ),
                          ),
                          Text(
                            Moods.display(topMood),
                            style: TextStyle(
                              fontSize: 18.5,
                              fontWeight: FontWeight.w800,
                              color: ink,
                            ),
                          ),
                          Text(
                            '${scope.topMoodCount} of $totalMooded',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: muted,
                            ),
                          ),
                        ],
                      )
                    else
                      Text(
                        'No mood readings yet',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          color: muted,
                        ),
                      ),
                  ],
                ),
              ),
              if (scope.correctedCount > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8.5,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _plumSoft,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    '${scope.correctedCount} ${scope.correctedCount == 1 ? 'edit' : 'edits'}',
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: _plum,
                    ),
                  ),
                ),
            ],
          ),

          if (totalMooded > 0) ...[
            const SizedBox(height: 12),
            // Stacked proportional pill ribbon
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: Container(
                height: 11,
                color: barTrack,
                child: Row(
                  children: [
                    for (final m in moodLaneOrder)
                      if ((scope.moodCounts[m] ?? 0) > 0)
                        Expanded(
                          flex: scope.moodCounts[m]!,
                          child: Container(
                            margin: const EdgeInsets.only(right: 1.5),
                            color: moodColors[m] ?? const Color(0xFFB4ADD6),
                          ),
                        ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // Tappable 5-mood bars (tap any row to focus that mood on the graph!)
            for (final m in moodLaneOrder)
              () {
                final count = scope.moodCounts[m] ?? 0;
                final frac = count == 0
                    ? 0.0
                    : (count / maxCount).clamp(0.08, 1.0);
                final isFocused = focusedMood == m;
                final color = moodColors[m] ?? const Color(0xFFB4ADD6);
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: count > 0 ? () => onTapMood(m) : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3.5),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 52,
                          child: Text(
                            Moods.display(m),
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: isFocused
                                  ? _plum
                                  : (m == topMood && count > 0 ? ink : muted),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Container(
                            height: 9,
                            decoration: BoxDecoration(
                              color: barTrack,
                              borderRadius: BorderRadius.circular(99),
                            ),
                            alignment: Alignment.centerLeft,
                            child: frac > 0
                                ? FractionallySizedBox(
                                    widthFactor: frac,
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: color,
                                        borderRadius: BorderRadius.circular(99),
                                        border: isFocused
                                            ? Border.all(
                                                color: _plum,
                                                width: 1.2,
                                              )
                                            : null,
                                      ),
                                    ),
                                  )
                                : null,
                          ),
                        ),
                        SizedBox(
                          width: 24,
                          child: Text(
                            '$count',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: count > 0
                                  ? ink
                                  : muted.withValues(alpha: 0.6),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }(),
          ],
        ],
      ),
    );
  }
}

// =============================================================================
// GRAPHICAL METRIC CARD 2: THINGS TRIED (Tactile Pebble Cluster)
// =============================================================================

class _ThingsTriedCard extends StatelessWidget {
  const _ThingsTriedCard({
    required this.scope,
    required this.ink,
    required this.muted,
    required this.barTrack,
  });

  final WeeksGraphScope scope;
  final Color ink;
  final Color muted;
  final Color barTrack;

  static const _pebbleColors = [
    Color(0xFF8DBB9A),
    Color(0xFFFFB534),
    Color(0xFF9EB7E5),
    Color(0xFFB4ADD6),
    Color(0xFFEBA3A8),
  ];

  @override
  Widget build(BuildContext context) {
    final total = scope.tasksDone;
    final shown = math.min(10, math.max(5, total));
    final overflow = total > 10 ? total - 10 : 0;

    return InsightCard(
      key: const ValueKey('weeks-things-tried'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'THINGS TRIED',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.9,
                  color: muted,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    '$total',
                    style: TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.w800,
                      color: ink,
                      height: 1.05,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      total == 1 ? 'small step' : 'small steps',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.2,
                        fontWeight: FontWeight.w700,
                        color: muted,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (var i = 0; i < shown; i++)
                    Container(
                      width: 21,
                      height: 21,
                      decoration: BoxDecoration(
                        color: i < total
                            ? _pebbleColors[i % _pebbleColors.length]
                            : barTrack,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: i < total
                          ? const Icon(
                              Icons.check_rounded,
                              size: 13,
                              color: Colors.white,
                            )
                          : null,
                    ),
                  if (overflow > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: _plumSoft,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        '+$overflow',
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: _plum,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Container(
              padding: const EdgeInsets.only(top: 8),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: ink.withValues(alpha: 0.08)),
                ),
              ),
              child: Text(
                scope.recentTaskTitles.isNotEmpty
                    ? scope.recentTaskTitles.take(3).join(' · ')
                    : (total > 0
                          ? 'Completed activities'
                          : 'Try an idea in Helps'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.6,
                  fontWeight: FontWeight.w700,
                  height: 1.35,
                  color: muted,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// GRAPHICAL METRIC CARD 3: PHONE GOALS MET (Segmented Circular Arc Gauge)
// =============================================================================

class _PhoneGoalsCard extends StatelessWidget {
  const _PhoneGoalsCard({
    required this.scope,
    required this.ink,
    required this.muted,
    required this.barTrack,
  });

  final WeeksGraphScope scope;
  final Color ink;
  final Color muted;
  final Color barTrack;

  @override
  Widget build(BuildContext context) {
    final judged = scope.goalDaysJudged;
    final met = scope.goalDaysMet;
    final pct = judged > 0 ? ((met / judged) * 100).round() : 0;

    return InsightCard(
      key: const ValueKey('weeks-phone-goals'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            'PHONE GOALS',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.9,
              color: muted,
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: SizedBox(
              width: 86,
              height: 86,
              child: CustomPaint(
                painter: _GoalRingPainter(
                  singleWeekDays: scope.singleWeekGoalDays,
                  judged: judged,
                  met: met,
                  trackColor: barTrack,
                ),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            judged > 0 ? '$met/$judged' : '—',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: ink,
                              height: 1.1,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            judged > 0 ? '$pct% MET' : 'NO GOALS',
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              color: muted,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.only(top: 8),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: ink.withValues(alpha: 0.08)),
                ),
              ),
              child: Text(
                judged == 0
                    ? 'Set goals in Phone tab'
                    : (scope.singleWeekGoalDays.isNotEmpty
                          ? 'Each arc is a day'
                          : '$met goal ${met == 1 ? 'day' : 'days'} met'),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.6,
                  fontWeight: FontWeight.w700,
                  color: muted,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GoalRingPainter extends CustomPainter {
  const _GoalRingPainter({
    required this.singleWeekDays,
    required this.judged,
    required this.met,
    required this.trackColor,
  });

  final List<GraphGoalStatus> singleWeekDays;
  final int judged;
  final int met;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.width / 2 - 6;
    final rect = Rect.fromCircle(center: center, radius: radius);

    if (singleWeekDays.length == 7 && judged > 0) {
      const gapRad = 8.0 * math.pi / 180.0;
      const sweep = (2 * math.pi - 7 * gapRad) / 7.0;
      for (var i = 0; i < 7; i++) {
        final start = -math.pi / 2 + i * (sweep + gapRad) + gapRad / 2;
        final status = singleWeekDays[i];
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7.2
          ..strokeCap = StrokeCap.round
          ..color = switch (status) {
            GraphGoalStatus.met => const Color(0xFFFFB534),
            GraphGoalStatus.notMet => const Color(0xFFE5DAC8),
            GraphGoalStatus.unjudged => trackColor,
          };
        canvas.drawArc(rect, start, sweep, false, paint);
      }
      return;
    }

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7.2
        ..color = trackColor,
    );
    if (judged > 0 && met > 0) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        2 * math.pi * (met / judged).clamp(0.0, 1.0),
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7.2
          ..strokeCap = StrokeCap.round
          ..color = const Color(0xFFFFB534),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _GoalRingPainter old) =>
      old.judged != judged ||
      old.met != met ||
      old.singleWeekDays != singleWeekDays;
}

// =============================================================================
// GRAPHICAL METRIC CARD 4: WHEN YOU CHECK IN MOST (Weekday + DayPart Strip)
// =============================================================================

class _CheckinRhythmCard extends StatelessWidget {
  const _CheckinRhythmCard({
    required this.scope,
    required this.ink,
    required this.muted,
    required this.barTrack,
  });

  final WeeksGraphScope scope;
  final Color ink;
  final Color muted;
  final Color barTrack;

  @override
  Widget build(BuildContext context) {
    final counts = scope.weekdayCounts;
    final maxW = counts.reduce(math.max);
    final peakIndices = [
      for (var i = 0; i < 7; i++)
        if (counts[i] == maxW && maxW > 0) i,
    ];
    final peakText = peakIndices.isEmpty
        ? '—'
        : (peakIndices.length <= 2
              ? [for (final i in peakIndices) _weekdaysPlural[i]].join(' & ')
              : '${_weekdaysPlural[peakIndices.first]} & a few others');

    final parts = GraphDayPart.values;
    final total = math.max(1, scope.entries.length);
    var topPart = parts.first;
    var topPartCount = -1;
    for (final p in parts) {
      final c = scope.dayPartCounts[p] ?? 0;
      if (c > topPartCount) {
        topPartCount = c;
        topPart = p;
      }
    }

    return InsightCard(
      key: const ValueKey('weeks-checkin-rhythm'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'WHEN YOU CHECK IN MOST',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.0,
              color: muted,
            ),
          ),
          const SizedBox(height: 4),
          RichText(
            text: TextSpan(
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: ink,
                height: 1.3,
              ),
              children: [
                const TextSpan(text: 'Most often on '),
                TextSpan(
                  text: peakText,
                  style: const TextStyle(color: _plum),
                ),
                TextSpan(text: ' · ${topPart.label}s'),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < 7; i++)
                Expanded(
                  child: Column(
                    children: [
                      Text(
                        counts[i] > 0 ? '${counts[i]}' : '',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: (counts[i] == maxW && maxW > 0)
                              ? _plum
                              : muted,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Container(
                        width: 24,
                        height: 54,
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: barTrack,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        alignment: Alignment.bottomCenter,
                        child: counts[i] > 0
                            ? FractionallySizedBox(
                                heightFactor: (counts[i] / math.max(1, maxW))
                                    .clamp(0.24, 1.0),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: counts[i] == maxW
                                        ? _plum
                                        : const Color(0xFFC4B7E2),
                                    borderRadius: BorderRadius.circular(7),
                                  ),
                                ),
                              )
                            : null,
                      ),
                      const SizedBox(height: 5),
                      Text(
                        _weekdaysShort[i].substring(0, 2),
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: (counts[i] == maxW && maxW > 0) ? ink : muted,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              for (var i = 0; i < parts.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: () {
                    final p = parts[i];
                    final c = scope.dayPartCounts[p] ?? 0;
                    final pct = ((c / total) * 100).round();
                    final isTop = p == topPart && c > 0;
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: isTop ? _plumWash : barTrack,
                        borderRadius: BorderRadius.circular(11),
                        border: isTop
                            ? Border.all(color: _plum.withValues(alpha: 0.24))
                            : null,
                      ),
                      child: Column(
                        children: [
                          Text(
                            p.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: isTop ? _plum : muted,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '$pct%',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: ink,
                            ),
                          ),
                        ],
                      ),
                    );
                  }(),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// YOUR GROWING WEEKS: MINI SPARKLINE SHELF (Newest First)
// =============================================================================

class _WeekSparklineShelf extends StatelessWidget {
  const _WeekSparklineShelf({
    required this.allWeeks,
    required this.activeWeekIndex,
    required this.surface,
    required this.ink,
    required this.muted,
    required this.onSelectWeek,
  });

  final List<GraphWeek> allWeeks;
  final int? activeWeekIndex;
  final Color surface;
  final Color ink;
  final Color muted;
  final ValueChanged<int> onSelectWeek;

  @override
  Widget build(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 2.2);
    return SizedBox(
      height: 106 + (textScale - 1.0) * 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        itemCount: allWeeks.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, revIdx) {
          final realIdx = allWeeks.length - 1 - revIdx;
          final w = allWeeks[realIdx];
          final isActive = activeWeekIndex == realIdx;
          final topKey = w.topMood;
          final topColor =
              (topKey == null ? null : moodColors[topKey]) ??
              const Color(0xFFB4ADD6);

          return GestureDetector(
            key: ValueKey(
              'week-shelf-${w.weekStart.toIso8601String().substring(0, 10)}',
            ),
            onTap: () => onSelectWeek(realIdx),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: 132,
              padding: const EdgeInsets.fromLTRB(11, 10, 11, 9),
              decoration: BoxDecoration(
                color: isActive ? _plumWash : surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: isActive ? _plum : ink.withValues(alpha: 0.09),
                  width: isActive ? 1.6 : 1.0,
                ),
                boxShadow: [
                  BoxShadow(
                    color: (isActive ? _plum : const Color(0xFFB0782A))
                        .withValues(alpha: isActive ? 0.14 : 0.08),
                    blurRadius: 12,
                    spreadRadius: -6,
                    offset: const Offset(0, 5),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _shortStart(w.weekStart),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: isActive ? _plum : ink,
                          ),
                        ),
                      ),
                      if (w.isCurrent)
                        const Text(
                          'NOW',
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            color: _sageDeep,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: CustomPaint(
                      size: Size.infinite,
                      painter: _MiniSparklinePainter(
                        points: w.sparklinePoints,
                        ink: ink,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Container(
                        width: 7.5,
                        height: 7.5,
                        decoration: BoxDecoration(
                          color: topColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          topKey != null ? Moods.display(topKey) : 'Checked in',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            color: muted,
                          ),
                        ),
                      ),
                      Text(
                        '${w.entries.length}',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _MiniSparklinePainter extends CustomPainter {
  const _MiniSparklinePainter({required this.points, required this.ink});

  final List<WeekSparkPoint> points;
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final midY = size.height / 2;
    canvas.drawLine(
      Offset(2, midY),
      Offset(size.width - 2, midY),
      Paint()
        ..color = ink.withValues(alpha: 0.08)
        ..strokeWidth = 1,
    );
    if (points.isEmpty) return;

    const padX = 5.0;
    const padY = 4.0;
    final w = math.max(1.0, size.width - padX * 2);
    final h = math.max(1.0, size.height - padY * 2);

    final offsets = [
      for (final p in points)
        Offset(
          padX + (p.weekdayIndex / 6.0) * w,
          padY + (p.medianRow / 4.0) * h,
        ),
    ];

    if (offsets.length >= 2) {
      final path = Path()..moveTo(offsets.first.dx, offsets.first.dy);
      for (var i = 0; i < offsets.length - 1; i++) {
        final mx = (offsets[i].dx + offsets[i + 1].dx) / 2;
        path.cubicTo(
          mx,
          offsets[i].dy,
          mx,
          offsets[i + 1].dy,
          offsets[i + 1].dx,
          offsets[i + 1].dy,
        );
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round
          ..color = const Color(0xFF9A8AC4),
      );
    }

    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      final c = offsets[i];
      final color = moodColors[p.moodKey] ?? const Color(0xFFB4ADD6);
      canvas.drawCircle(c, 3.6, Paint()..color = Colors.white);
      canvas.drawCircle(c, 2.8, Paint()..color = color);
      if (p.hasCorrected) {
        canvas.drawCircle(
          c,
          3.0,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..color = _plum,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MiniSparklinePainter old) =>
      old.points != points;
}

IconData _modeIcon(CaptureMode mode) => switch (mode) {
  CaptureMode.text => Icons.edit_outlined,
  CaptureMode.voice => Icons.graphic_eq_rounded,
  CaptureMode.video => Icons.videocam_outlined,
};

String _modeName(CaptureMode mode) => switch (mode) {
  CaptureMode.text => 'Text',
  CaptureMode.voice => 'Voice',
  CaptureMode.video => 'Video',
};
