import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/constants/moods.dart';
import '../../core/theme/solace_palette.dart';
import '../../domain/insights/weeks_graph.dart';
import 'mood_tab.dart' show moodColors;

const _plum = Color(0xFF62518A);
const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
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

/// Interactive Mood Graph for the redesigned Weeks tab.
///
/// Features:
/// - Sticky Y-axis 5-mood rail (tap any mood label to focus/filter that lane)
/// - Touch-and-drag scrubbing with subtle haptic ticks
/// - Coarse-to-fine hit testing (direct dot/cluster hits + full day-column fallback)
/// - Multi-entry handling: staggered same-mood pairs, count-badged 3+ clusters,
///   subtle vertical daily span bars, smooth daily-median ribbon, and daily anchor
///   dots in 4-Week / Growing (All) views
/// - Horizontally scrollable Growing (All) timeline behind the sticky Y-axis rail
class WeeksMoodGraph extends StatefulWidget {
  const WeeksMoodGraph({
    required this.scope,
    required this.selectedEntryId,
    required this.showCorrections,
    required this.focusedMood,
    required this.onSelectEntry,
    required this.onToggleMoodFilter,
    super.key,
  });

  final WeeksGraphScope scope;
  final String? selectedEntryId;
  final bool showCorrections;
  final String? focusedMood;
  final ValueChanged<String> onSelectEntry;
  final ValueChanged<String?> onToggleMoodFilter;

  @override
  State<WeeksMoodGraph> createState() => _WeeksMoodGraphState();
}

class _WeeksMoodGraphState extends State<WeeksMoodGraph> {
  final ScrollController _scrollController = ScrollController();
  bool _isScrubbing = false;

  static const double _chartHeight = 244.0;
  static const double _padT = 22.0;
  static const double _padB = 46.0;
  static const double _padR = 10.0;

  @override
  void didUpdateWidget(covariant WeeksMoodGraph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scope.range == WeeksGraphRange.all &&
        oldWidget.scope.range != WeeksGraphRange.all) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      });
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  _GraphLayout _computeLayout(double plotWidth, {required double padL}) {
    final scope = widget.scope;
    const plotH = _chartHeight - _padT - _padB;
    double rowY(int row) => _padT + (row / 4.0) * plotH;
    double rowYDouble(double row) => _padT + (row / 4.0) * plotH;

    final selectedEntry = _selectedEntry();
    final selectedDayKey = selectedEntry?.dayKeyStr;

    final byDayKey = <String, List<GraphEntry>>{};
    for (final e in scope.plottableEntries) {
      byDayKey.putIfAbsent(e.dayKeyStr, () => []).add(e);
    }

    final drawWidth = math.max(100.0, plotWidth - padL - _padR);

    if (scope.range == WeeksGraphRange.week) {
      final week = scope.weeks.first;
      final colW = drawWidth / 7.0;
      double dayX(int d) => padL + colW * (d + 0.5);

      final anchors = <_DayAnchor>[];
      final nodes = <_PlottedNode>[];
      final arcs = <_CorrectionArc>[];

      for (var d = 0; d < 7; d++) {
        final dayDate = DateTime(
          week.weekStart.year,
          week.weekStart.month,
          week.weekStart.day + d,
        );
        final dk = _dayKeyFor(dayDate);
        final dayEntries = byDayKey[dk];
        if (dayEntries == null || dayEntries.isEmpty) continue;

        final rows = [for (final e in dayEntries) e.effectiveRow!.toDouble()];
        final med = medianOf(rows);
        final minR = rows.reduce(math.min);
        final maxR = rows.reduce(math.max);
        final cx = dayX(d);

        anchors.add(
          _DayAnchor(
            dayKey: dk,
            x: cx,
            yMed: rowYDouble(med),
            yMin: rowYDouble(minR),
            yMax: rowYDouble(maxR),
            moodKey: moodLaneOrder[med.round().clamp(0, 4)],
            entries: dayEntries,
            hasCorrected: dayEntries.any((e) => e.isCorrected),
            isSelected: dk == selectedDayKey,
          ),
        );

        final byMood = <String, List<GraphEntry>>{};
        for (final e in dayEntries) {
          byMood.putIfAbsent(e.effectiveMood!, () => []).add(e);
        }

        final distinctMoods = byMood.length;
        final corrOnDay = [
          for (final e in dayEntries)
            if (e.hasCorrectionArc) e,
        ];

        for (final kv in byMood.entries) {
          final moodKey = kv.key;
          final group = kv.value;
          final yEff = rowY(moodRowIndex(moodKey)!);

          if (group.length >= 3) {
            final hasSel = group.any(
              (g) => g.session.id == widget.selectedEntryId,
            );
            final hasCorr = group.any((g) => g.isCorrected);
            nodes.add(
              _PlottedNode(
                x: cx,
                y: yEff,
                moodKey: moodKey,
                entries: group,
                isCluster: true,
                isSelected: hasSel,
                hasCorrected: hasCorr,
              ),
            );
            for (var gi = 0; gi < group.length; gi++) {
              final g = group[gi];
              if (g.hasCorrectionArc) {
                arcs.add(
                  _CorrectionArc(
                    entry: g,
                    x: cx,
                    yEng: rowY(g.engineRow!),
                    yEff: yEff,
                    bow: 13.0 + gi * 4.0,
                    isSelected: g.session.id == widget.selectedEntryId,
                    fromCluster: true,
                  ),
                );
              }
            }
          } else if (group.length == 2) {
            for (var gi = 0; gi < 2; gi++) {
              final g = group[gi];
              final nx = cx + (gi == 0 ? -5.8 : 5.8);
              nodes.add(
                _PlottedNode(
                  x: nx,
                  y: yEff,
                  moodKey: moodKey,
                  entries: [g],
                  isCluster: false,
                  isSelected: g.session.id == widget.selectedEntryId,
                  hasCorrected: g.isCorrected,
                ),
              );
              if (g.hasCorrectionArc) {
                arcs.add(
                  _CorrectionArc(
                    entry: g,
                    x: nx,
                    yEng: rowY(g.engineRow!),
                    yEff: yEff,
                    bow: gi == 0 ? -11.0 : 11.0,
                    isSelected: g.session.id == widget.selectedEntryId,
                    fromCluster: false,
                  ),
                );
              }
            }
          } else {
            final g = group.first;
            final spread = distinctMoods <= 1
                ? 0.0
                : ((dayEntries.indexOf(g) /
                              math.max(1, dayEntries.length - 1)) -
                          0.5) *
                      math.min(14.0, colW * 0.34);
            final nx = cx + spread;
            nodes.add(
              _PlottedNode(
                x: nx,
                y: yEff,
                moodKey: moodKey,
                entries: [g],
                isCluster: false,
                isSelected: g.session.id == widget.selectedEntryId,
                hasCorrected: g.isCorrected,
              ),
            );
            if (g.hasCorrectionArc) {
              final cIdx = corrOnDay.indexOf(g);
              final bow = corrOnDay.length > 1
                  ? (cIdx.isEven ? -11.5 : 11.5)
                  : 11.0;
              arcs.add(
                _CorrectionArc(
                  entry: g,
                  x: nx,
                  yEng: rowY(g.engineRow!),
                  yEff: yEff,
                  bow: bow,
                  isSelected: g.session.id == widget.selectedEntryId,
                  fromCluster: false,
                ),
              );
            }
          }
        }
      }

      return _GraphLayout(
        isWeekMode: true,
        plotWidth: plotWidth,
        padL: padL,
        drawWidth: drawWidth,
        anchors: anchors,
        nodes: nodes,
        arcs: arcs,
        selectedDayKey: selectedDayKey,
      );
    }

    // 4 Weeks / Growing (All): one clean median anchor dot per active day.
    final numWeeks = scope.weeks.length;
    final totalSlots = numWeeks * 7;
    double slotX(int slot) => padL + ((slot + 0.5) / totalSlots) * drawWidth;

    final anchors = <_DayAnchor>[];
    final arcs = <_CorrectionArc>[];

    for (var wi = 0; wi < numWeeks; wi++) {
      final w = scope.weeks[wi];
      for (var d = 0; d < 7; d++) {
        final dayDate = DateTime(
          w.weekStart.year,
          w.weekStart.month,
          w.weekStart.day + d,
        );
        final dk = _dayKeyFor(dayDate);
        final dayEntries = byDayKey[dk];
        if (dayEntries == null || dayEntries.isEmpty) continue;

        final rows = [for (final e in dayEntries) e.effectiveRow!.toDouble()];
        final med = medianOf(rows);
        final minR = rows.reduce(math.min);
        final maxR = rows.reduce(math.max);
        final cx = slotX(wi * 7 + d);

        anchors.add(
          _DayAnchor(
            dayKey: dk,
            x: cx,
            yMed: rowYDouble(med),
            yMin: rowYDouble(minR),
            yMax: rowYDouble(maxR),
            moodKey: moodLaneOrder[med.round().clamp(0, 4)],
            entries: dayEntries,
            hasCorrected: dayEntries.any((e) => e.isCorrected),
            isSelected: dk == selectedDayKey,
          ),
        );

        if (dk == selectedDayKey &&
            selectedEntry != null &&
            selectedEntry.hasCorrectionArc) {
          arcs.add(
            _CorrectionArc(
              entry: selectedEntry,
              x: cx,
              yEng: rowY(selectedEntry.engineRow!),
              yEff: rowY(selectedEntry.effectiveRow!),
              bow: 11.0,
              isSelected: true,
              fromCluster: false,
            ),
          );
        }
      }
    }

    return _GraphLayout(
      isWeekMode: false,
      plotWidth: plotWidth,
      padL: padL,
      drawWidth: drawWidth,
      anchors: anchors,
      nodes: const [],
      arcs: arcs,
      selectedDayKey: selectedDayKey,
    );
  }

  GraphEntry? _selectedEntry() {
    if (widget.scope.entries.isEmpty) return null;
    for (final e in widget.scope.entries) {
      if (e.session.id == widget.selectedEntryId) return e;
    }
    return widget.scope.plottableEntries.isNotEmpty
        ? widget.scope.plottableEntries.last
        : widget.scope.entries.last;
  }

  String _dayKeyFor(DateTime d) {
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year}-$m-$day';
  }

  void _handlePointer(
    Offset localPos,
    _GraphLayout layout, {
    required bool isDrag,
  }) {
    final targetId = _hitTest(localPos, layout, isDrag: isDrag);
    if (targetId == null) return;
    if (targetId != widget.selectedEntryId) {
      HapticFeedback.selectionClick();
      widget.onSelectEntry(targetId);
    }
  }

  String? _hitTest(Offset pos, _GraphLayout layout, {required bool isDrag}) {
    final filter = widget.focusedMood;
    if (layout.anchors.isEmpty) return null;

    // 1. Direct dot/cluster hit in Week mode (only on tap so dragging scrubs smoothly by X).
    if (layout.isWeekMode && !isDrag) {
      _PlottedNode? bestNode;
      var bestDist = 20.0;
      for (final n in layout.nodes) {
        if (filter != null && n.moodKey != filter) continue;
        final dist = (Offset(n.x, n.y) - pos).distance;
        if (dist < bestDist) {
          bestDist = dist;
          bestNode = n;
        }
      }
      if (bestNode != null) {
        if (bestNode.isCluster) {
          final ids = [for (final e in bestNode.entries) e.session.id];
          final cur = ids.indexOf(widget.selectedEntryId ?? '');
          if (cur >= 0) return ids[(cur + 1) % ids.length];
          for (final e in bestNode.entries) {
            if (e.isCorrected) return e.session.id;
          }
          return ids.first;
        }
        return bestNode.entries.first.session.id;
      }
    }

    // 2. Coarse-to-fine: snap to nearest active day column by X.
    final candidates = filter == null
        ? layout.anchors
        : [
            for (final a in layout.anchors)
              if (a.entries.any((e) => e.effectiveMood == filter)) a,
          ];
    final pool = candidates.isNotEmpty ? candidates : layout.anchors;

    _DayAnchor? closest;
    var bestDx = double.infinity;
    for (final a in pool) {
      final dx = (a.x - pos.dx).abs();
      if (dx < bestDx) {
        bestDx = dx;
        closest = a;
      }
    }
    if (closest == null) return null;

    // If staying on the same day while dragging, don't randomly bounce between entries.
    if (isDrag && closest.dayKey == layout.selectedDayKey) {
      return widget.selectedEntryId;
    }

    final matching = filter == null
        ? closest.entries
        : [
            for (final e in closest.entries)
              if (e.effectiveMood == filter) e,
          ];
    final dayPool = matching.isNotEmpty ? matching : closest.entries;

    // Prefer corrected entry first when focusing a new day so edits stand out.
    for (final e in dayPool) {
      if (e.isCorrected) return e.session.id;
    }
    return dayPool.first.session.id;
  }

  @override
  Widget build(BuildContext context) {
    final palette = SolaceColors.from(context);
    final isTwilight =
        palette.background == SolaceColors.softTwilight.background;
    final scope = widget.scope;

    return Column(
      children: [
        if (scope.plottableEntries.isEmpty)
          SizedBox(
            height: 150,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: Text(
                  'Waiting for mood readings to plot on the graph.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: palette.mutedInk,
                  ),
                ),
              ),
            ),
          )
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final availW = math.max(180.0, constraints.maxWidth);
              final scrollable =
                  scope.range == WeeksGraphRange.all && scope.weeks.length > 4;
              // Keep the first column clear of the 58px interactive mood rail.
              const padL = 60.0;
              final plotW = scrollable
                  ? math.max(availW, padL + scope.weeks.length * 76.0)
                  : availW;
              final layout = _computeLayout(plotW, padL: padL);

              final plotCanvas = GestureDetector(
                key: const ValueKey('weeks-mood-graph-canvas'),
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) =>
                    _handlePointer(d.localPosition, layout, isDrag: false),
                // In non-scrolling modes, immediate horizontal drag scrubs cleanly.
                onHorizontalDragStart: scrollable
                    ? null
                    : (d) {
                        setState(() => _isScrubbing = true);
                        _handlePointer(d.localPosition, layout, isDrag: true);
                      },
                onHorizontalDragUpdate: scrollable
                    ? null
                    : (d) =>
                          _handlePointer(d.localPosition, layout, isDrag: true),
                onHorizontalDragCancel: scrollable
                    ? null
                    : () => setState(() => _isScrubbing = false),
                onHorizontalDragEnd: scrollable
                    ? null
                    : (_) => setState(() => _isScrubbing = false),
                // In scrollable Growing (All) mode, long-press-drag scrubs without fighting scroll.
                onLongPressStart: !scrollable
                    ? null
                    : (d) {
                        setState(() => _isScrubbing = true);
                        _handlePointer(d.localPosition, layout, isDrag: true);
                      },
                onLongPressMoveUpdate: !scrollable
                    ? null
                    : (d) =>
                          _handlePointer(d.localPosition, layout, isDrag: true),
                onLongPressEnd: !scrollable
                    ? null
                    : (_) => setState(() => _isScrubbing = false),
                child: SizedBox(
                  width: plotW,
                  height: _chartHeight,
                  child: CustomPaint(
                    painter: _MoodGraphPainter(
                      scope: scope,
                      layout: layout,
                      selectedEntryId: widget.selectedEntryId,
                      showCorrections: widget.showCorrections,
                      focusedMood: widget.focusedMood,
                      isScrubbing: _isScrubbing,
                      ink: palette.ink,
                      softInk: palette.mutedInk,
                      surface: palette.surface,
                      isTwilight: isTwilight,
                    ),
                  ),
                ),
              );

              return SizedBox(
                height: _chartHeight,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Full-width plot canvas (glides smoothly beneath the frosted mood labels)
                    Positioned.fill(
                      child: scrollable
                          ? SingleChildScrollView(
                              controller: _scrollController,
                              scrollDirection: Axis.horizontal,
                              physics: const BouncingScrollPhysics(),
                              child: plotCanvas,
                            )
                          : plotCanvas,
                    ),
                    // Floating translucent glassmorphic Y-axis mood pills on the left edge
                    Positioned(
                      top: 0,
                      bottom: 0,
                      left: 0,
                      child: _GlassMoodRail(
                        height: _chartHeight,
                        padT: _padT,
                        padB: _padB,
                        focusedMood: widget.focusedMood,
                        onToggleMood: widget.onToggleMoodFilter,
                        ink: palette.ink,
                        muted: palette.mutedInk,
                        surface: palette.surface,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        const SizedBox(height: 4),
        _GraphLegend(
          isWeekMode: scope.range == WeeksGraphRange.week,
          scrollable:
              scope.range == WeeksGraphRange.all && scope.weeks.length > 4,
          muted: palette.mutedInk,
          lineColor: palette.ink.withValues(alpha: 0.08),
        ),
      ],
    );
  }
}

class _GlassMoodRail extends StatelessWidget {
  const _GlassMoodRail({
    required this.height,
    required this.padT,
    required this.padB,
    required this.focusedMood,
    required this.onToggleMood,
    required this.ink,
    required this.muted,
    required this.surface,
  });

  final double height;
  final double padT;
  final double padB;
  final String? focusedMood;
  final ValueChanged<String?> onToggleMood;
  final Color ink;
  final Color muted;
  final Color surface;

  @override
  Widget build(BuildContext context) {
    final plotH = height - padT - padB;
    return SizedBox(
      width: 58,
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var row = 0; row < moodLaneOrder.length; row++)
            () {
              final moodKey = moodLaneOrder[row];
              final color = moodColors[moodKey] ?? const Color(0xFFB4ADD6);
              final y = padT + (row / 4.0) * plotH;
              final isFocused = focusedMood == moodKey;
              final isDimmed = focusedMood != null && !isFocused;

              return Positioned(
                top: (y - 22).clamp(0.0, height - 44),
                left: 0,
                width: 58,
                height: 44,
                child: Semantics(
                  button: true,
                  selected: isFocused,
                  child: GestureDetector(
                    key: ValueKey('mood-rail-$moodKey'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      onToggleMood(isFocused ? null : moodKey);
                    },
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 160),
                        opacity: isDimmed ? 0.36 : 1.0,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(99),
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 7, sigmaY: 7),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6.5,
                                vertical: 3.5,
                              ),
                              decoration: BoxDecoration(
                                color: isFocused
                                    ? Color.lerp(
                                        surface,
                                        color,
                                        0.28,
                                      )!.withValues(alpha: 0.86)
                                    : surface.withValues(alpha: 0.56),
                                borderRadius: BorderRadius.circular(99),
                                border: Border.all(
                                  color: isFocused
                                      ? color.withValues(alpha: 0.72)
                                      : Colors.white.withValues(alpha: 0.72),
                                  width: isFocused ? 1.1 : 0.85,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: ink.withValues(alpha: 0.06),
                                    blurRadius: 6,
                                    offset: const Offset(0, 1.5),
                                  ),
                                ],
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6.5,
                                    height: 6.5,
                                    decoration: BoxDecoration(
                                      color: color,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      Moods.display(moodKey),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 9.8,
                                        fontWeight: FontWeight.w800,
                                        height: 1.05,
                                        color: isFocused
                                            ? ink
                                            : ink.withValues(alpha: 0.74),
                                      ),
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
                ),
              );
            }(),
        ],
      ),
    );
  }
}

class _GraphLegend extends StatelessWidget {
  const _GraphLegend({
    required this.isWeekMode,
    required this.scrollable,
    required this.muted,
    required this.lineColor,
  });

  final bool isWeekMode;
  final bool scrollable;
  final Color muted;
  final Color lineColor;

  @override
  Widget build(BuildContext context) {
    final textStyle = TextStyle(
      fontSize: 10.3,
      fontWeight: FontWeight.w700,
      color: muted,
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 7, 4, 2),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: lineColor)),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 5,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (isWeekMode) ...[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8.5,
                  height: 8.5,
                  decoration: const BoxDecoration(
                    color: Color(0xFF8DBB9A),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 5),
                Text('Entry', style: textStyle),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 13,
                  height: 13,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    color: Color(0xFF8DBB9A),
                    shape: BoxShape.circle,
                  ),
                  child: const Text(
                    '3',
                    style: TextStyle(
                      fontSize: 8.5,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                      height: 1,
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                Flexible(child: Text('Same mood', style: textStyle)),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: const Color(0xFFEBA3A8),
                    shape: BoxShape.circle,
                    border: Border.all(color: _plum, width: 1.7),
                  ),
                ),
                const SizedBox(width: 5),
                Flexible(child: Text('Engine → Edit', style: textStyle)),
              ],
            ),
          ] else ...[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8.5,
                  height: 8.5,
                  decoration: const BoxDecoration(
                    color: Color(0xFF8DBB9A),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 5),
                Text('Day median', style: textStyle),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 13,
                  height: 13,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFF8DBB9A).withValues(alpha: 0.28),
                    shape: BoxShape.circle,
                  ),
                  child: Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(
                      color: Color(0xFF8DBB9A),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                Text('2+ entries', style: textStyle),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: const Color(0xFFEBA3A8),
                    shape: BoxShape.circle,
                    border: Border.all(color: _plum, width: 1.7),
                  ),
                ),
                const SizedBox(width: 5),
                Text('Has edit', style: textStyle),
              ],
            ),
            if (scrollable) Text('· Scroll to pan', style: textStyle),
          ],
        ],
      ),
    );
  }
}

class _DayAnchor {
  const _DayAnchor({
    required this.dayKey,
    required this.x,
    required this.yMed,
    required this.yMin,
    required this.yMax,
    required this.moodKey,
    required this.entries,
    required this.hasCorrected,
    required this.isSelected,
  });

  final String dayKey;
  final double x;
  final double yMed;
  final double yMin;
  final double yMax;
  final String moodKey;
  final List<GraphEntry> entries;
  final bool hasCorrected;
  final bool isSelected;
}

class _PlottedNode {
  const _PlottedNode({
    required this.x,
    required this.y,
    required this.moodKey,
    required this.entries,
    required this.isCluster,
    required this.isSelected,
    required this.hasCorrected,
  });

  final double x;
  final double y;
  final String moodKey;
  final List<GraphEntry> entries;
  final bool isCluster;
  final bool isSelected;
  final bool hasCorrected;
}

class _CorrectionArc {
  const _CorrectionArc({
    required this.entry,
    required this.x,
    required this.yEng,
    required this.yEff,
    required this.bow,
    required this.isSelected,
    required this.fromCluster,
  });

  final GraphEntry entry;
  final double x;
  final double yEng;
  final double yEff;
  final double bow;
  final bool isSelected;
  final bool fromCluster;
}

class _GraphLayout {
  const _GraphLayout({
    required this.isWeekMode,
    required this.plotWidth,
    required this.padL,
    required this.drawWidth,
    required this.anchors,
    required this.nodes,
    required this.arcs,
    required this.selectedDayKey,
  });

  final bool isWeekMode;
  final double plotWidth;
  final double padL;
  final double drawWidth;
  final List<_DayAnchor> anchors;
  final List<_PlottedNode> nodes;
  final List<_CorrectionArc> arcs;
  final String? selectedDayKey;
}

class _MoodGraphPainter extends CustomPainter {
  const _MoodGraphPainter({
    required this.scope,
    required this.layout,
    required this.selectedEntryId,
    required this.showCorrections,
    required this.focusedMood,
    required this.isScrubbing,
    required this.ink,
    required this.softInk,
    required this.surface,
    required this.isTwilight,
  });

  final WeeksGraphScope scope;
  final _GraphLayout layout;
  final String? selectedEntryId;
  final bool showCorrections;
  final String? focusedMood;
  final bool isScrubbing;
  final Color ink;
  final Color softInk;
  final Color surface;
  final bool isTwilight;

  static const _padT = _WeeksMoodGraphState._padT;
  static const _padB = _WeeksMoodGraphState._padB;

  @override
  void paint(Canvas canvas, Size size) {
    final plotH = size.height - _padT - _padB;
    double rowY(int row) => _padT + (row / 4.0) * plotH;
    final padL = layout.padL;
    final drawW = layout.drawWidth;

    // 1. Vertical columns / alternating week bands
    if (layout.isWeekMode) {
      final week = scope.weeks.first;
      final colW = drawW / 7.0;
      for (var d = 0; d < 7; d++) {
        final cx = padL + colW * (d + 0.5);
        final dayDate = DateTime(
          week.weekStart.year,
          week.weekStart.month,
          week.weekStart.day + d,
        );
        final dk =
            '${dayDate.year}-${dayDate.month.toString().padLeft(2, '0')}-${dayDate.day.toString().padLeft(2, '0')}';
        final isSel = dk == layout.selectedDayKey;
        final isToday = week.todayWeekdayIndex == d;

        if (isSel) {
          final rect = RRect.fromRectAndRadius(
            Rect.fromLTWH(
              cx - colW * 0.44,
              _padT - 10,
              colW * 0.88,
              plotH + 20,
            ),
            const Radius.circular(11),
          );
          canvas.drawRRect(
            rect,
            Paint()
              ..color = _plum.withValues(alpha: isScrubbing ? 0.14 : 0.095),
          );
          canvas.drawRRect(
            rect,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.0
              ..color = _plum.withValues(alpha: isScrubbing ? 0.34 : 0.20),
          );
        } else if (isToday) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(
                cx - colW * 0.42,
                _padT - 10,
                colW * 0.84,
                plotH + 20,
              ),
              const Radius.circular(11),
            ),
            Paint()..color = const Color(0xFFFFB534).withValues(alpha: 0.09),
          );
        }

        canvas.drawLine(
          Offset(cx, _padT),
          Offset(cx, _padT + plotH),
          Paint()
            ..color = ink.withValues(alpha: 0.045)
            ..strokeWidth = 1,
        );
      }
    } else {
      final numWeeks = scope.weeks.length;
      final bandW = drawW / numWeeks;
      for (var wi = 0; wi < numWeeks; wi++) {
        final bx = padL + wi * bandW;
        if (wi.isOdd) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(bx, _padT - 8, bandW, plotH + 16),
              const Radius.circular(6),
            ),
            Paint()..color = _plum.withValues(alpha: 0.038),
          );
        }
        if (wi > 0) {
          _drawDashedLine(
            canvas,
            Offset(bx, _padT - 6),
            Offset(bx, _padT + plotH + 8),
            Paint()
              ..color = ink.withValues(alpha: 0.08)
              ..strokeWidth = 1,
            dash: 3,
            gap: 3,
          );
        }
      }
      // Subtle vertical scrub hairline over selected day anchor
      for (final a in layout.anchors) {
        if (a.isSelected) {
          canvas.drawLine(
            Offset(a.x, _padT - 8),
            Offset(a.x, _padT + plotH + 8),
            Paint()
              ..color = _plum.withValues(alpha: isScrubbing ? 0.42 : 0.24)
              ..strokeWidth = isScrubbing ? 1.8 : 1.2,
          );
          break;
        }
      }
    }

    // 2. Horizontal dashed pastel mood guide lines
    for (var row = 0; row < moodLaneOrder.length; row++) {
      final moodKey = moodLaneOrder[row];
      final color = moodColors[moodKey] ?? const Color(0xFFB4ADD6);
      final y = rowY(row);
      final isFocused = focusedMood == moodKey;
      _drawDashedLine(
        canvas,
        Offset(4, y),
        Offset(padL + drawW, y),
        Paint()
          ..color = color.withValues(alpha: isFocused ? 0.55 : 0.25)
          ..strokeWidth = isFocused ? 1.5 : 1.0,
        dash: 3.5,
        gap: 3.5,
      );
    }

    // 3. Smooth daily-median trajectory curve + soft gradient fill
    if (layout.anchors.length >= 2) {
      final linePath = Path()
        ..moveTo(layout.anchors.first.x, layout.anchors.first.yMed);
      for (var i = 0; i < layout.anchors.length - 1; i++) {
        final p0 = layout.anchors[i];
        final p1 = layout.anchors[i + 1];
        final mx = (p0.x + p1.x) / 2.0;
        linePath.cubicTo(mx, p0.yMed, mx, p1.yMed, p1.x, p1.yMed);
      }
      final baseY = _padT + plotH + 8;
      final areaPath = Path.from(linePath)
        ..lineTo(layout.anchors.last.x, baseY)
        ..lineTo(layout.anchors.first.x, baseY)
        ..close();

      final curveAlpha = focusedMood != null ? 0.25 : 1.0;
      canvas.drawPath(
        areaPath,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              _plum.withValues(alpha: 0.14 * curveAlpha),
              const Color(0xFFFFB534).withValues(alpha: 0.05 * curveAlpha),
              const Color(0xFFFFB534).withValues(alpha: 0.0),
            ],
          ).createShader(Rect.fromLTWH(padL, _padT, drawW, plotH + 8)),
      );
      canvas.drawPath(
        linePath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = layout.isWeekMode ? 2.3 : 2.1
          ..strokeCap = StrokeCap.round
          ..shader = LinearGradient(
            colors: [
              const Color(0xFF9A8AC4).withValues(alpha: 0.72 * curveAlpha),
              _plum.withValues(alpha: 0.75 * curveAlpha),
              const Color(0xFFD99430).withValues(alpha: 0.78 * curveAlpha),
            ],
          ).createShader(Rect.fromLTWH(padL, 0, drawW, size.height)),
      );
    }

    // 4. Subtle vertical daily span whiskers behind multi-mood days
    for (final a in layout.anchors) {
      if (a.yMax - a.yMin > 3.5) {
        final whiskerDim =
            focusedMood != null &&
            !a.entries.any((e) => e.effectiveMood == focusedMood);
        final color = a.isSelected
            ? _plum
            : (moodColors[a.moodKey] ?? const Color(0xFFB8A89A));
        canvas.drawLine(
          Offset(a.x, a.yMin),
          Offset(a.x, a.yMax),
          Paint()
            ..color = color.withValues(
              alpha: whiskerDim ? 0.10 : (a.isSelected ? 0.34 : 0.28),
            )
            ..strokeWidth = layout.isWeekMode ? 4.4 : 2.8
            ..strokeCap = StrokeCap.round,
        );
      }
    }

    // 5. Correction arcs & dashed ghost rings
    if (showCorrections) {
      final orderedArcs = [...layout.arcs]
        ..sort((a, b) => (a.isSelected ? 1 : 0) - (b.isSelected ? 1 : 0));
      for (final arc in orderedArcs) {
        if (arc.fromCluster &&
            !arc.isSelected &&
            arc.entry.dayKeyStr != layout.selectedDayKey) {
          continue;
        }
        final isDim =
            focusedMood != null && arc.entry.effectiveMood != focusedMood;
        final alpha = isDim ? 0.14 : (arc.isSelected ? 1.0 : 0.42);
        _drawCorrectionArc(canvas, arc, alpha);
      }
    }

    // 6. Plot dots / clusters / daily anchors
    if (layout.isWeekMode) {
      final orderedNodes = [...layout.nodes]
        ..sort((a, b) => (a.isSelected ? 1 : 0) - (b.isSelected ? 1 : 0));
      for (final n in orderedNodes) {
        final isDim = focusedMood != null && n.moodKey != focusedMood;
        _drawWeekNode(canvas, n, isDim ? 0.18 : 1.0);
      }
      _drawWeekXLabels(canvas, size, plotH);
    } else {
      final orderedAnchors = [...layout.anchors]
        ..sort((a, b) => (a.isSelected ? 1 : 0) - (b.isSelected ? 1 : 0));
      for (final a in orderedAnchors) {
        final isDim =
            focusedMood != null &&
            !a.entries.any((e) => e.effectiveMood == focusedMood);
        _drawDenseAnchor(canvas, a, isDim ? 0.18 : 1.0);
      }
      _drawMultiWeekXLabels(canvas, size, plotH);
    }
  }

  void _drawCorrectionArc(Canvas canvas, _CorrectionArc arc, double alpha) {
    final engColor =
        moodColors[arc.entry.engineMood] ?? const Color(0xFFB4ADD6);
    final dir = arc.yEff > arc.yEng ? 1.0 : -1.0;
    final startY = arc.yEng + dir * 5.8;
    final endY = arc.yEff - dir * (arc.fromCluster ? 11.2 : 9.4);
    final p0 = Offset(arc.x, startY);
    final ctrl = Offset(arc.x + arc.bow, (startY + endY) / 2.0);
    final p2 = Offset(arc.x, endY);

    // Dotted quadratic curve
    final path = Path()
      ..moveTo(p0.dx, p0.dy)
      ..quadraticBezierTo(ctrl.dx, ctrl.dy, p2.dx, p2.dy);
    final strokePaint = Paint()
      ..color = _plum.withValues(alpha: 0.90 * alpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = arc.isSelected ? 1.8 : 1.3
      ..strokeCap = StrokeCap.round;

    for (final metric in path.computeMetrics()) {
      var d = 0.0;
      const dash = 2.6;
      const gap = 2.4;
      while (d < metric.length) {
        final end = math.min(d + dash, metric.length);
        canvas.drawPath(metric.extractPath(d, end), strokePaint);
        d += dash + gap;
      }
    }

    // Crisp solid arrowhead at p2 along tangent (ctrl -> p2)
    final tangent = p2 - ctrl;
    final angle = math.atan2(tangent.dy, tangent.dx);
    const headLen = 5.2;
    const spread = 0.55;
    final left = Offset(
      p2.dx - headLen * math.cos(angle - spread),
      p2.dy - headLen * math.sin(angle - spread),
    );
    final right = Offset(
      p2.dx - headLen * math.cos(angle + spread),
      p2.dy - headLen * math.sin(angle + spread),
    );
    canvas.drawPath(
      Path()
        ..moveTo(left.dx, left.dy)
        ..lineTo(p2.dx, p2.dy)
        ..lineTo(right.dx, right.dy),
      strokePaint,
    );

    // Dashed ghost ring at engine's original mood row
    final ghostR = arc.isSelected ? 5.5 : 4.7;
    final center = Offset(arc.x, arc.yEng);
    canvas.drawCircle(
      center,
      ghostR,
      Paint()..color = engColor.withValues(alpha: 0.22 * alpha),
    );
    const segments = 8;
    final segPaint = Paint()
      ..color = engColor.withValues(alpha: 0.95 * alpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = arc.isSelected ? 1.7 : 1.35
      ..strokeCap = StrokeCap.round;
    final rect = Rect.fromCircle(center: center, radius: ghostR);
    for (var i = 0; i < segments; i++) {
      final startA = (i / segments) * 2 * math.pi;
      canvas.drawArc(
        rect,
        startA,
        (0.55 / segments) * 2 * math.pi,
        false,
        segPaint,
      );
    }
  }

  void _drawWeekNode(Canvas canvas, _PlottedNode n, double alpha) {
    final color = (moodColors[n.moodKey] ?? const Color(0xFFB4ADD6)).withValues(
      alpha: alpha,
    );
    final center = Offset(n.x, n.y);
    final isCorr = n.hasCorrected && showCorrections;

    if (n.isCluster) {
      const r = 9.6;
      if (n.isSelected) {
        canvas.drawCircle(
          center,
          r + 4.8,
          Paint()..color = color.withValues(alpha: 0.24 * alpha),
        );
        canvas.drawCircle(
          center,
          r + 2.6,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6
            ..color = ink.withValues(alpha: alpha),
        );
      }
      canvas.drawCircle(
        center,
        r + 1.5,
        Paint()..color = surface.withValues(alpha: alpha),
      );
      canvas.drawCircle(center, r, Paint()..color = color);
      if (isCorr) {
        canvas.drawCircle(
          center,
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0
            ..color = _plum.withValues(alpha: alpha),
        );
      }

      // Count numeral centered in badge
      final tp = TextPainter(
        text: TextSpan(
          text: '${n.entries.length}',
          style: TextStyle(
            fontSize: 10.2,
            fontWeight: FontWeight.w900,
            color: Colors.white.withValues(alpha: alpha),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));

      if (isCorr) {
        final pip = center + const Offset(7.2, -7.2);
        canvas.drawCircle(
          pip,
          3.8,
          Paint()..color = surface.withValues(alpha: alpha),
        );
        canvas.drawCircle(
          pip,
          2.8,
          Paint()..color = _plum.withValues(alpha: alpha),
        );
      }
      return;
    }

    const r = 6.9;
    final entry = n.entries.first;
    if (n.isSelected) {
      canvas.drawCircle(
        center,
        r + 5.0,
        Paint()..color = color.withValues(alpha: 0.25 * alpha),
      );
      canvas.drawCircle(
        center,
        r + 2.6,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = ink.withValues(alpha: alpha),
      );
    }
    canvas.drawCircle(
      center,
      r + 1.5,
      Paint()..color = surface.withValues(alpha: alpha),
    );
    canvas.drawCircle(center, r, Paint()..color = color);

    if (isCorr) {
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0
          ..color = _plum.withValues(alpha: alpha),
      );
      final pip = center + const Offset(5.2, -5.2);
      canvas.drawCircle(
        pip,
        3.5,
        Paint()..color = surface.withValues(alpha: alpha),
      );
      canvas.drawCircle(
        pip,
        2.5,
        Paint()..color = _plum.withValues(alpha: alpha),
      );
    } else if (entry.isConfirmed) {
      final check = Path()
        ..moveTo(center.dx - 2.4, center.dy + 0.2)
        ..lineTo(center.dx - 0.7, center.dy + 1.9)
        ..lineTo(center.dx + 2.5, center.dy - 1.5);
      canvas.drawPath(
        check,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = Colors.white.withValues(alpha: alpha),
      );
    }
  }

  void _drawDenseAnchor(Canvas canvas, _DayAnchor a, double alpha) {
    final color = (moodColors[a.moodKey] ?? const Color(0xFFB4ADD6)).withValues(
      alpha: alpha,
    );
    final center = Offset(a.x, a.yMed);
    final r = scope.range == WeeksGraphRange.fourWeeks ? 5.2 : 4.8;

    if (a.entries.length >= 2) {
      canvas.drawCircle(
        center,
        r + 3.4,
        Paint()..color = color.withValues(alpha: 0.24 * alpha),
      );
    }
    if (a.isSelected) {
      canvas.drawCircle(
        center,
        r + 4.4,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = ink.withValues(alpha: alpha),
      );
    }
    canvas.drawCircle(
      center,
      r + 1.3,
      Paint()..color = surface.withValues(alpha: alpha),
    );
    canvas.drawCircle(center, r, Paint()..color = color);
    if (a.hasCorrected && showCorrections) {
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..color = _plum.withValues(alpha: alpha),
      );
    }
  }

  void _drawWeekXLabels(Canvas canvas, Size size, double plotH) {
    final week = scope.weeks.first;
    final colW = layout.drawWidth / 7.0;
    final byDayCount = List<int>.filled(7, 0);
    for (final e in week.entries) {
      byDayCount[e.weekdayIndex]++;
    }

    for (var d = 0; d < 7; d++) {
      final cx = layout.padL + colW * (d + 0.5);
      final dayDate = DateTime(
        week.weekStart.year,
        week.weekStart.month,
        week.weekStart.day + d,
      );
      final dk =
          '${dayDate.year}-${dayDate.month.toString().padLeft(2, '0')}-${dayDate.day.toString().padLeft(2, '0')}';
      final isSel = dk == layout.selectedDayKey;
      final isToday = week.todayWeekdayIndex == d;
      final count = byDayCount[d];

      _paintCenteredText(
        canvas,
        _weekdays[d],
        Offset(cx, _padT + plotH + 22),
        TextStyle(
          fontSize: 10.2,
          fontWeight: FontWeight.w800,
          color: (isSel || isToday)
              ? _plum
              : (count > 0 ? ink : softInk.withValues(alpha: 0.65)),
        ),
      );
      _paintCenteredText(
        canvas,
        count > 1 ? '${dayDate.day}·$count' : '${dayDate.day}',
        Offset(cx, _padT + plotH + 35),
        TextStyle(
          fontSize: 9.2,
          fontWeight: FontWeight.w700,
          color: (isSel || isToday) ? _plum : softInk.withValues(alpha: 0.72),
        ),
      );
    }
  }

  void _drawMultiWeekXLabels(Canvas canvas, Size size, double plotH) {
    final numWeeks = scope.weeks.length;
    final bandW = layout.drawWidth / numWeeks;
    for (var wi = 0; wi < numWeeks; wi++) {
      final w = scope.weeks[wi];
      final cx = layout.padL + (wi + 0.5) * bandW;
      final label = '${w.weekStart.day} ${_months[w.weekStart.month - 1]}';
      _paintCenteredText(
        canvas,
        label,
        Offset(cx, _padT + plotH + 22),
        TextStyle(
          fontSize: numWeeks > 4 ? 9.4 : 10.0,
          fontWeight: FontWeight.w800,
          color: w.isCurrent ? _plum : ink,
        ),
      );
      _paintCenteredText(
        canvas,
        w.isCurrent ? 'Now' : 'W${scope.startWeekIndex + wi + 1}',
        Offset(cx, _padT + plotH + 35),
        TextStyle(
          fontSize: 9.0,
          fontWeight: FontWeight.w700,
          color: w.isCurrent ? _plum : softInk.withValues(alpha: 0.72),
        ),
      );
    }
  }

  void _paintCenteredText(
    Canvas canvas,
    String text,
    Offset center,
    TextStyle style,
  ) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
  }

  void _drawDashedLine(
    Canvas canvas,
    Offset start,
    Offset end,
    Paint paint, {
    required double dash,
    required double gap,
  }) {
    final diff = end - start;
    final total = diff.distance;
    if (total <= 0) return;
    final dir = diff / total;
    var dist = 0.0;
    while (dist < total) {
      final next = math.min(dist + dash, total);
      canvas.drawLine(start + dir * dist, start + dir * next, paint);
      dist += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _MoodGraphPainter old) =>
      old.scope != scope ||
      old.selectedEntryId != selectedEntryId ||
      old.layout.selectedDayKey != layout.selectedDayKey ||
      old.showCorrections != showCorrections ||
      old.focusedMood != focusedMood ||
      old.isScrubbing != isScrubbing ||
      old.ink != ink;
}
