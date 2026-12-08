import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/constants/moods.dart';
import '../../core/models/daily_features.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';
import '../../domain/export/image_pdf.dart';
import '../../domain/export/therapist_summary.dart';
import '../../domain/goals/goals.dart';
import '../../services/data_ownership.dart';
import '../footprint/phone_patterns_controller.dart';
import '../insights/mood_tab.dart' show moodColors;
import '../sessions/session_controller.dart';
import '../suggestions/suggestion_controller.dart';
import 'profile_controller.dart';

const _ink = Color(0xFF33291E);
const _soft = Color(0xFF6A5E4E);
const _muted = Color(0xFF9C8E7A);
const _rule = Color(0xFFE9DFCE);
const _panel = Color(0xFFFAF6EE);
const _panelBorder = Color(0xFFEDE4D4);
const _amber = Color(0xFFFFB534);
const _amberDeep = Color(0xFFD68410);
const _coral = Color(0xFFE8814A);
const _indigo = Color(0xFF646EC2);
const _sage = Color(0xFF47824B);
const _night = Color(0xFF6678B8);

const _categoryPalette = [
  Color(0xFFFFB534),
  Color(0xFF646EC2),
  Color(0xFF47824B),
  Color(0xFFE07A5F),
  Color(0xFFA799D1),
];

/// The page size each summary sheet is laid out for (A4 in points) and how sharply it is drawn for the PDF.
const summaryPageSize = Size(595, 842);
const _pdfScale = 2.0;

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

String _date(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';
String _shortDate(DateTime d) => '${d.day} ${_months[d.month - 1]}';
String _minutes(int m) => describeGoalValue(GoalMeasure.screenTime, m);

String _shortMinutes(int m) {
  final clamped = math.max(1, m);
  final h = clamped ~/ 60;
  final min = clamped % 60;
  if (h == 0) return '${min}m';
  if (min == 0) return '${h}h';
  return '${h}h ${min}m';
}

String _clock12(int minuteOfDay) {
  final h24 = (minuteOfDay ~/ 60) % 24;
  final m = minuteOfDay % 60;
  final period = h24 >= 12 ? 'PM' : 'AM';
  final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
  return '$h12:${m.toString().padLeft(2, '0')} $period';
}

int _sinceSix(int minuteOfDay) => (minuteOfDay - 18 * 60 + 1440) % 1440;

Color _moodColorForDisplay(String displayName) {
  final internal = Moods.values.firstWhere(
    (m) => Moods.display(m) == displayName,
    orElse: () => 'Quiet',
  );
  return moodColors[internal] ?? const Color(0xFFB4ADD6);
}

/// Draws Page 1 of the summary onto [canvas]. Kept as a top-level entry point
/// for callers and tests.
void paintTherapistSummary(
  Canvas canvas,
  Size size,
  TherapistSummary s, {
  DateTime? madeOn,
}) => paintTherapistSummaryPage(
  canvas,
  size,
  s,
  pageIndex: 0,
  madeOn: madeOn,
);

/// Draws one A4 page ([pageIndex] = 0 for Emotional Rhythm & What Helped,
/// 1 for Phone Rhythm, Sleep Estimates & Goals). Pure drawing.
void paintTherapistSummaryPage(
  Canvas canvas,
  Size size,
  TherapistSummary s, {
  required int pageIndex,
  DateTime? madeOn,
}) {
  if (pageIndex == 0) {
    _paintPage1(canvas, size, s, madeOn: madeOn);
  } else {
    _paintPage2(canvas, size, s, madeOn: madeOn);
  }
}

class _CanvasText {
  const _CanvasText(this.canvas, this.defaultMaxWidth);
  final Canvas canvas;
  final double defaultMaxWidth;

  double draw(
    String value, {
    required double x,
    required double y,
    double? maxWidth,
    double fontSize = 11,
    FontWeight weight = FontWeight.w500,
    Color color = _soft,
    double height = 1.32,
    double letterSpacing = 0,
    TextAlign align = TextAlign.left,
    int? maxLines,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: value,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: weight,
          color: color,
          height: height,
          letterSpacing: letterSpacing,
        ),
      ),
      textAlign: align,
      textDirection: TextDirection.ltr,
      maxLines: maxLines,
      ellipsis: maxLines != null ? '…' : null,
    )..layout(maxWidth: maxWidth ?? defaultMaxWidth);
    final dx = switch (align) {
      TextAlign.right => x + (maxWidth ?? defaultMaxWidth) - painter.width,
      TextAlign.center =>
        x + ((maxWidth ?? defaultMaxWidth) - painter.width) / 2,
      _ => x,
    };
    painter.paint(canvas, Offset(dx, y));
    return painter.height;
  }
}

void _drawTopRibbon(Canvas canvas, Size size) {
  final rect = Rect.fromLTWH(0, 0, size.width, 6);
  canvas.drawRect(
    rect,
    Paint()
      ..shader = const LinearGradient(
        colors: [_amber, _coral],
      ).createShader(rect),
  );
}

void _drawFooter(
  Canvas canvas,
  Size size,
  _CanvasText txt,
  DateTime madeOn,
  int pageNumber,
  int pageCount,
) {
  const margin = 36.0;
  final width = size.width - margin * 2;
  final footerY = size.height - 40;
  canvas.drawLine(
    Offset(margin, footerY - 8),
    Offset(size.width - margin, footerY - 8),
    Paint()
      ..color = _rule
      ..strokeWidth = 0.8,
  );
  txt.draw(
    'Mood labels reflect self-chosen words or on-device estimates. Phone & sleep figures are estimates. '
    'Solace is a personal reflection tool, not a medical or clinical provider.   '
    'Generated ${_date(madeOn)} · Page $pageNumber/$pageCount',
    x: margin,
    y: footerY,
    maxWidth: width,
    fontSize: 7.8,
    color: _muted,
    height: 1.35,
  );
}

void _drawSectionTitle(
  Canvas canvas,
  _CanvasText txt,
  String title, {
  required double x,
  required double y,
  required double width,
  String? trailing,
}) {
  txt.draw(
    title,
    x: x,
    y: y,
    maxWidth: width,
    fontSize: 9,
    weight: FontWeight.w800,
    color: _muted,
    letterSpacing: 1.5,
  );
  if (trailing != null && trailing.isNotEmpty) {
    txt.draw(
      trailing,
      x: x,
      y: y,
      maxWidth: width,
      fontSize: 8.8,
      weight: FontWeight.w700,
      color: _soft,
      align: TextAlign.right,
    );
  }
}

void _drawCard(
  Canvas canvas,
  Rect rect, {
  Color fill = Colors.white,
  Color border = _panelBorder,
  double radius = 12,
}) {
  final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
  canvas.drawRRect(rrect, Paint()..color = fill);
  canvas.drawRRect(
    rrect,
    Paint()
      ..color = border
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9,
  );
}

void _drawKpiTile(
  Canvas canvas,
  _CanvasText txt,
  Rect rect, {
  required String value,
  required String label,
  required String caption,
  required Color accent,
  required Color tint,
}) {
  _drawCard(canvas, rect, fill: tint, border: accent.withValues(alpha: 0.18), radius: 11);
  txt.draw(
    label.toUpperCase(),
    x: rect.left + 11,
    y: rect.top + 9,
    maxWidth: rect.width - 22,
    fontSize: 7.6,
    weight: FontWeight.w800,
    color: _soft,
    letterSpacing: 1.0,
    maxLines: 1,
  );
  txt.draw(
    value,
    x: rect.left + 11,
    y: rect.top + 22,
    maxWidth: rect.width - 22,
    fontSize: 17,
    weight: FontWeight.w800,
    color: accent,
    height: 1.1,
    maxLines: 1,
  );
  txt.draw(
    caption,
    x: rect.left + 11,
    y: rect.top + 45,
    maxWidth: rect.width - 22,
    fontSize: 8.5,
    weight: FontWeight.w600,
    color: _soft,
    maxLines: 1,
  );
}

void _drawPageBadge(Canvas canvas, _CanvasText txt, Rect rect, String label) {
  _drawCard(canvas, rect, fill: Colors.white, border: _rule, radius: 999);
  txt.draw(
    label,
    x: rect.left,
    y: rect.top + 4.5,
    maxWidth: rect.width,
    fontSize: 8.5,
    weight: FontWeight.w800,
    color: _soft,
    align: TextAlign.center,
  );
}

// ============================================================================
// PAGE 1 — Emotional Rhythm, Mood Trajectory, Themes & What Helped
// ============================================================================

void _paintPage1(
  Canvas canvas,
  Size size,
  TherapistSummary s, {
  DateTime? madeOn,
}) {
  const margin = 36.0;
  final width = size.width - margin * 2;
  final txt = _CanvasText(canvas, width);
  final created = madeOn ?? DateTime.now();

  canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
  _drawTopRibbon(canvas, size);

  // Header panel.
  final headerRect = Rect.fromLTWH(margin, 20, width, 86);
  _drawCard(canvas, headerRect, fill: _panel, border: _panelBorder, radius: 14);
  txt.draw(
    'SOLACE  ·  PERSONAL SUMMARY',
    x: margin + 16,
    y: 31,
    fontSize: 8.5,
    weight: FontWeight.w800,
    color: _amberDeep,
    letterSpacing: 1.8,
  );
  txt.draw(
    'Last ${s.days} days at a glance',
    x: margin + 16,
    y: 46,
    maxWidth: width - 120,
    fontSize: 21,
    weight: FontWeight.w800,
    color: _ink,
    height: 1.12,
  );
  txt.draw(
    '${_date(s.from)} – ${_date(s.to)}${s.name == null ? '' : '   ·   ${s.name}'}',
    x: margin + 16,
    y: 74,
    maxWidth: width - 32,
    fontSize: 10.5,
    weight: FontWeight.w700,
    color: _soft,
  );
  txt.draw(
    'Prepared from my own check-ins and phone patterns. Describes rhythm; does not diagnose.',
    x: margin + 16,
    y: 90,
    maxWidth: width - 32,
    fontSize: 8.4,
    color: _muted,
  );
  _drawPageBadge(
    canvas,
    txt,
    Rect.fromLTWH(size.width - margin - 82, 31, 68, 20),
    'Page 1 of ${s.pageCount}',
  );

  // 4 KPI tiles.
  const kpiGap = 9.0;
  final kpiW = (width - kpiGap * 3) / 4;
  const kpiY = 118.0;
  const kpiH = 66.0;
  final topMood = s.moods.isEmpty ? '—' : s.moods.first.key;
  final topMoodColor = s.moods.isEmpty
      ? _soft
      : _moodColorForDisplay(topMood);

  _drawKpiTile(
    canvas,
    txt,
    Rect.fromLTWH(margin, kpiY, kpiW, kpiH),
    label: 'Check-in days',
    value: '${s.activeDays}/${s.days}',
    caption: '${s.entries} ${s.entries == 1 ? 'entry' : 'entries'} total',
    accent: _amberDeep,
    tint: const Color(0xFFFFF7E8),
  );
  _drawKpiTile(
    canvas,
    txt,
    Rect.fromLTWH(margin + (kpiW + kpiGap), kpiY, kpiW, kpiH),
    label: 'Usual mood',
    value: topMood,
    caption: s.moods.isEmpty
        ? 'no mood labels yet'
        : '${s.moods.first.value}× in period',
    accent: topMoodColor,
    tint: topMoodColor.withValues(alpha: 0.11),
  );
  _drawKpiTile(
    canvas,
    txt,
    Rect.fromLTWH(margin + (kpiW + kpiGap) * 2, kpiY, kpiW, kpiH),
    label: 'Voice & video',
    value: '${s.voiceOrVideo}',
    caption: s.entries == 0 ? 'entries recorded' : 'of ${s.entries} entries',
    accent: _indigo,
    tint: const Color(0xFFF0F1FA),
  );
  _drawKpiTile(
    canvas,
    txt,
    Rect.fromLTWH(margin + (kpiW + kpiGap) * 3, kpiY, kpiW, kpiH),
    label: 'Ideas lifted',
    value: s.ideasTried == 0 ? '0' : '${s.ideasLifted}/${s.ideasTried}',
    caption: s.ideasTried == 0 ? 'none tried yet' : 'felt lighter after',
    accent: _sage,
    tint: const Color(0xFFEEF6EE),
  );

  // Mood trajectory chart.
  const moodSectionY = 198.0;
  _drawSectionTitle(
    canvas,
    txt,
    'MOOD TRAJECTORY',
    x: margin,
    y: moodSectionY,
    width: width,
    trailing: s.dailyMoods.isEmpty
        ? null
        : '${s.dailyMoods.length} ${s.dailyMoods.length == 1 ? 'day' : 'days'} plotted',
  );
  _drawMoodTrajectoryChart(
    canvas,
    txt,
    Rect.fromLTWH(margin, moodSectionY + 16, width, 174),
    s,
  );

  // Mood distribution + provenance.
  const mixSectionY = 404.0;
  final totalMoodReads = s.moods.fold<int>(0, (sum, e) => sum + e.value);
  _drawSectionTitle(
    canvas,
    txt,
    'MOOD MIX',
    x: margin,
    y: mixSectionY,
    width: width,
    trailing: totalMoodReads == 0 ? null : '$totalMoodReads mood reads',
  );
  _drawMoodMixCard(
    canvas,
    txt,
    Rect.fromLTWH(margin, mixSectionY + 16, width, 98),
    s,
    totalMoodReads,
  );

  // Bottom 2-column split: Recurring Themes (left) & Activities That Helped (right).
  const splitY = 534.0;
  const colGap = 14.0;
  final colW = (width - colGap) / 2;
  const colH = 238.0;

  _drawSectionTitle(
    canvas,
    txt,
    'RECURRING THEMES',
    x: margin,
    y: splitY,
    width: colW,
    trailing: s.themes.isEmpty ? null : 'from check-ins',
  );
  _drawThemesCard(
    canvas,
    txt,
    Rect.fromLTWH(margin, splitY + 16, colW, colH),
    s.themes,
  );

  final rightX = margin + colW + colGap;
  _drawSectionTitle(
    canvas,
    txt,
    'WHAT HELPED',
    x: rightX,
    y: splitY,
    width: colW,
    trailing: s.ideasTried == 0 ? null : '${s.ideasTried} tried',
  );
  _drawActivitiesCard(
    canvas,
    txt,
    Rect.fromLTWH(rightX, splitY + 16, colW, colH),
    s.activities,
    s.ideasTried,
    s.ideasLifted,
  );

  _drawFooter(canvas, size, txt, created, 1, s.pageCount);
}

void _drawMoodTrajectoryChart(
  Canvas canvas,
  _CanvasText txt,
  Rect card,
  TherapistSummary s,
) {
  _drawCard(canvas, card, fill: Colors.white, border: _panelBorder, radius: 12);
  if (s.dailyMoods.isEmpty) {
    txt.draw(
      'No mood entries recorded in this period.',
      x: card.left + 16,
      y: card.top + card.height / 2 - 8,
      maxWidth: card.width - 32,
      fontSize: 11,
      color: _muted,
      align: TextAlign.center,
    );
    return;
  }

  const labels = ['Upbeat', 'Calm', 'Even', 'Low', 'Tense'];
  const labelW = 44.0;
  final plot = Rect.fromLTRB(
    card.left + 14 + labelW,
    card.top + 18,
    card.right - 18,
    card.bottom - 26,
  );

  double yForScore(double score) {
    final t = ((score - 1.0) / 4.0).clamp(0.0, 1.0);
    return plot.bottom - t * plot.height;
  }

  // Horizontal grid lines + y-axis mood labels.
  final gridPaint = Paint()
    ..color = const Color(0xFFF0E8DA)
    ..strokeWidth = 0.8;
  for (var i = 0; i < 5; i++) {
    final score = 5.0 - i;
    final gy = yForScore(score);
    canvas.drawLine(Offset(plot.left, gy), Offset(plot.right, gy), gridPaint);
    txt.draw(
      labels[i],
      x: card.left + 12,
      y: gy - 5.5,
      maxWidth: labelW - 4,
      fontSize: 8.2,
      weight: FontWeight.w700,
      color: _muted,
      align: TextAlign.right,
    );
  }

  final totalSpan = math.max(1, s.to.difference(s.from).inDays);
  double xForDay(DateTime d) {
    final offset = d.difference(s.from).inDays.clamp(0, totalSpan);
    return plot.left + (offset / totalSpan) * plot.width;
  }

  // Build segments (break lines across gaps > 5 days so quiet stretches stay honest).
  final pts = [
    for (final p in s.dailyMoods)
      (point: p, offset: Offset(xForDay(p.day), yForScore(p.score))),
  ];

  final segments = <List<({DailyMoodPoint point, Offset offset})>>[];
  for (final item in pts) {
    if (segments.isEmpty) {
      segments.add([item]);
    } else {
      final prevDay = segments.last.last.point.day;
      final gap = item.point.day.difference(prevDay).inDays;
      if (gap > 5) {
        segments.add([item]);
      } else {
        segments.last.add(item);
      }
    }
  }

  for (final seg in segments) {
    if (seg.length >= 2) {
      final linePath = Path()..moveTo(seg.first.offset.dx, seg.first.offset.dy);
      for (var i = 0; i < seg.length - 1; i++) {
        final p0 = seg[i].offset;
        final p1 = seg[i + 1].offset;
        final midX = (p0.dx + p1.dx) / 2;
        linePath.cubicTo(midX, p0.dy, midX, p1.dy, p1.dx, p1.dy);
      }

      // Soft translucent fill under curve.
      final fillPath = Path.from(linePath)
        ..lineTo(seg.last.offset.dx, plot.bottom)
        ..lineTo(seg.first.offset.dx, plot.bottom)
        ..close();
      canvas.drawPath(
        fillPath,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              _amber.withValues(alpha: 0.22),
              _amber.withValues(alpha: 0.01),
            ],
          ).createShader(plot),
      );

      canvas.drawPath(
        linePath,
        Paint()
          ..color = const Color(0xFFD98E2B)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  // Day points with crisp white halo + mood fill.
  final haloPaint = Paint()..color = Colors.white;
  final radius = pts.length > 24 ? 3.2 : 4.2;
  for (final item in pts) {
    final c = moodColors[item.point.dominantMood] ?? _amber;
    canvas.drawCircle(item.offset, radius + 1.4, haloPaint);
    canvas.drawCircle(item.offset, radius, Paint()..color = c);
  }

  // X-axis date ticks (start, mid, end).
  final midDay = s.from.add(Duration(days: totalSpan ~/ 2));
  txt.draw(
    _shortDate(s.from),
    x: plot.left,
    y: plot.bottom + 7,
    maxWidth: 64,
    fontSize: 8.2,
    weight: FontWeight.w700,
    color: _muted,
  );
  if (totalSpan >= 4) {
    txt.draw(
      _shortDate(midDay),
      x: plot.left,
      y: plot.bottom + 7,
      maxWidth: plot.width,
      fontSize: 8.2,
      weight: FontWeight.w700,
      color: _muted,
      align: TextAlign.center,
    );
  }
  txt.draw(
    _shortDate(s.to),
    x: plot.left,
    y: plot.bottom + 7,
    maxWidth: plot.width,
    fontSize: 8.2,
    weight: FontWeight.w700,
    color: _muted,
    align: TextAlign.right,
  );
}

void _drawMoodMixCard(
  Canvas canvas,
  _CanvasText txt,
  Rect card,
  TherapistSummary s,
  int totalReads,
) {
  _drawCard(canvas, card, fill: Colors.white, border: _panelBorder, radius: 12);
  if (s.moods.isEmpty || totalReads == 0) {
    txt.draw(
      'No mood words in this period.',
      x: card.left + 16,
      y: card.top + 38,
      maxWidth: card.width - 32,
      fontSize: 10.5,
      color: _muted,
      align: TextAlign.center,
    );
    return;
  }

  // Stacked proportion bar.
  final barRect = Rect.fromLTWH(card.left + 16, card.top + 16, card.width - 32, 13);
  canvas.save();
  canvas.clipRRect(RRect.fromRectAndRadius(barRect, const Radius.circular(999)));
  var cursor = barRect.left;
  for (var i = 0; i < s.moods.length; i++) {
    final entry = s.moods[i];
    final segW = (entry.value / totalReads) * barRect.width;
    final color = _moodColorForDisplay(entry.key);
    canvas.drawRect(
      Rect.fromLTWH(cursor, barRect.top, math.max(2, segW - 1.5), barRect.height),
      Paint()..color = color,
    );
    cursor += segW;
  }
  canvas.restore();

  // Mood pills row.
  final pillY = card.top + 40;
  final slotW = (card.width - 32) / math.min(5, s.moods.length);
  for (var i = 0; i < math.min(5, s.moods.length); i++) {
    final entry = s.moods[i];
    final pct = ((entry.value / totalReads) * 100).round();
    final x = card.left + 16 + i * slotW;
    final color = _moodColorForDisplay(entry.key);
    canvas.drawCircle(Offset(x + 4.5, pillY + 6.5), 4.2, Paint()..color = color);
    txt.draw(
      '${entry.key}  ${entry.value} ($pct%)',
      x: x + 12,
      y: pillY,
      maxWidth: slotW - 14,
      fontSize: 9.5,
      weight: FontWeight.w700,
      color: _ink,
      maxLines: 1,
    );
  }

  // Transparent provenance footer line.
  final parts = <String>[
    if (s.selfReportedMoods > 0) '${s.selfReportedMoods} self-chosen',
    if (s.confirmedModelMoods > 0) '${s.confirmedModelMoods} confirmed',
    if (s.modelEstimatedMoods > 0) '${s.modelEstimatedMoods} estimated',
  ];
  canvas.drawLine(
    Offset(card.left + 16, card.bottom - 29),
    Offset(card.right - 16, card.bottom - 29),
    Paint()
      ..color = const Color(0xFFF2EBDD)
      ..strokeWidth = 0.8,
  );
  txt.draw(
    parts.isEmpty
        ? 'Based on mood words recorded during check-ins.'
        : 'Source breakdown: ${parts.join('  ·  ')}',
    x: card.left + 16,
    y: card.bottom - 21,
    maxWidth: card.width - 32,
    fontSize: 8.6,
    weight: FontWeight.w600,
    color: _soft,
  );
}

void _drawThemesCard(
  Canvas canvas,
  _CanvasText txt,
  Rect card,
  List<ThemeCount> themes,
) {
  _drawCard(canvas, card, fill: Colors.white, border: _panelBorder, radius: 12);
  if (themes.isEmpty) {
    txt.draw(
      'No recurring topic themes spotted in check-ins during this period.',
      x: card.left + 16,
      y: card.top + 96,
      maxWidth: card.width - 32,
      fontSize: 10,
      color: _muted,
      align: TextAlign.center,
    );
    return;
  }

  final maxCount = themes.first.count <= 0 ? 1 : themes.first.count;
  var y = card.top + 16;
  for (var i = 0; i < themes.length; i++) {
    final t = themes[i];
    final color = _categoryPalette[i % _categoryPalette.length];
    txt.draw(
      t.label,
      x: card.left + 14,
      y: y,
      maxWidth: card.width - 80,
      fontSize: 10.2,
      weight: FontWeight.w800,
      color: _ink,
      maxLines: 1,
    );
    txt.draw(
      '${t.count} ${t.count == 1 ? 'entry' : 'entries'}',
      x: card.left + 14,
      y: y,
      maxWidth: card.width - 28,
      fontSize: 9.2,
      weight: FontWeight.w700,
      color: _soft,
      align: TextAlign.right,
    );
    final trackRect = Rect.fromLTWH(card.left + 14, y + 16, card.width - 28, 7);
    canvas.drawRRect(
      RRect.fromRectAndRadius(trackRect, const Radius.circular(999)),
      Paint()..color = const Color(0xFFF3ECDD),
    );
    final fillW = math.max(10.0, trackRect.width * (t.count / maxCount));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(trackRect.left, trackRect.top, fillW, trackRect.height),
        const Radius.circular(999),
      ),
      Paint()..color = color,
    );
    y += 35;
  }
}

void _drawActivitiesCard(
  Canvas canvas,
  _CanvasText txt,
  Rect card,
  List<ActivityOutcome> activities,
  int totalTried,
  int totalLifted,
) {
  _drawCard(canvas, card, fill: Colors.white, border: _panelBorder, radius: 12);
  if (activities.isEmpty) {
    txt.draw(
      'No guided ideas completed in this period.',
      x: card.left + 16,
      y: card.top + 96,
      maxWidth: card.width - 32,
      fontSize: 10,
      color: _muted,
      align: TextAlign.center,
    );
    return;
  }

  var y = card.top + 16;
  for (var i = 0; i < activities.length; i++) {
    final a = activities[i];
    if (i > 0) {
      canvas.drawLine(
        Offset(card.left + 14, y - 6),
        Offset(card.right - 14, y - 6),
        Paint()
          ..color = const Color(0xFFF3ECDD)
          ..strokeWidth = 0.8,
      );
    }
    txt.draw(
      a.title,
      x: card.left + 14,
      y: y,
      maxWidth: card.width - 96,
      fontSize: 10.2,
      weight: FontWeight.w800,
      color: _ink,
      maxLines: 1,
    );
    final stat = a.rated > 0
        ? 'lifted ${a.lifted}/${a.rated}'
        : 'tried ${a.tried}×';
    txt.draw(
      stat,
      x: card.left + 14,
      y: y,
      maxWidth: card.width - 28,
      fontSize: 9.2,
      weight: FontWeight.w800,
      color: a.lifted > 0 ? _sage : _soft,
      align: TextAlign.right,
    );

    // Mini outcome dots (up to 6 dots).
    final dotCount = math.min(6, a.tried);
    final filledDots = math.min(dotCount, a.lifted);
    for (var d = 0; d < dotCount; d++) {
      final cx = card.left + 18 + d * 12.0;
      final cy = y + 21;
      if (d < filledDots) {
        canvas.drawCircle(Offset(cx, cy), 3.6, Paint()..color = _sage);
      } else {
        canvas.drawCircle(
          Offset(cx, cy),
          3.2,
          Paint()
            ..color = const Color(0xFFD5C9B4)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );
      }
    }
    y += 42;
  }

  if (totalTried > 0) {
    txt.draw(
      totalLifted > 0
          ? 'Felt lighter after $totalLifted of $totalTried completed ideas.'
          : '$totalTried completed ${totalTried == 1 ? 'idea' : 'ideas'} in this period.',
      x: card.left + 14,
      y: card.bottom - 22,
      maxWidth: card.width - 28,
      fontSize: 8.5,
      weight: FontWeight.w600,
      color: _soft,
    );
  }
}

// ============================================================================
// PAGE 2 — Phone Rhythm, Sleep Estimate Window, Categories, Goals & Words
// ============================================================================

void _paintPage2(
  Canvas canvas,
  Size size,
  TherapistSummary s, {
  DateTime? madeOn,
}) {
  const margin = 36.0;
  final width = size.width - margin * 2;
  final txt = _CanvasText(canvas, width);
  final created = madeOn ?? DateTime.now();

  canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
  _drawTopRibbon(canvas, size);

  // Compact header bar.
  final headerRect = Rect.fromLTWH(margin, 20, width, 54);
  _drawCard(canvas, headerRect, fill: _panel, border: _panelBorder, radius: 12);
  txt.draw(
    'SOLACE  ·  PHONE RHYTHM, SLEEP & CONTEXT',
    x: margin + 16,
    y: 30,
    fontSize: 8.4,
    weight: FontWeight.w800,
    color: _indigo,
    letterSpacing: 1.6,
  );
  txt.draw(
    '${_date(s.from)} – ${_date(s.to)}${s.name == null ? '' : '   ·   ${s.name}'}',
    x: margin + 16,
    y: 47,
    maxWidth: width - 110,
    fontSize: 12.5,
    weight: FontWeight.w800,
    color: _ink,
  );
  _drawPageBadge(
    canvas,
    txt,
    Rect.fromLTWH(size.width - margin - 82, 37, 68, 20),
    'Page 2 of ${s.pageCount}',
  );

  var y = 88.0;
  final phone = s.phone;

  if (phone != null) {
    // 4 compact phone KPI pills.
    const gap = 9.0;
    final kpiW = (width - gap * 3) / 4;
    const kpiH = 60.0;
    _drawKpiTile(
      canvas,
      txt,
      Rect.fromLTWH(margin, y, kpiW, kpiH),
      label: 'Typical screen',
      value: phone.typicalScreenMinutes == null
          ? '—'
          : _shortMinutes(phone.typicalScreenMinutes!),
      caption: 'median / day',
      accent: _amberDeep,
      tint: const Color(0xFFFFF7E8),
    );
    _drawKpiTile(
      canvas,
      txt,
      Rect.fromLTWH(margin + (kpiW + gap), y, kpiW, kpiH),
      label: 'Pickups',
      value: phone.typicalPickups == null ? '—' : '${phone.typicalPickups}',
      caption: 'unlocks / day',
      accent: _indigo,
      tint: const Color(0xFFF0F1FA),
    );
    _drawKpiTile(
      canvas,
      txt,
      Rect.fromLTWH(margin + (kpiW + gap) * 2, y, kpiW, kpiH),
      label: 'Late-night',
      value: phone.typicalLateNightMinutes == null
          ? '—'
          : _shortMinutes(phone.typicalLateNightMinutes!),
      caption: 'in sleep window',
      accent: _night,
      tint: const Color(0xFFEEF2FA),
    );
    _drawKpiTile(
      canvas,
      txt,
      Rect.fromLTWH(margin + (kpiW + gap) * 3, y, kpiW, kpiH),
      label: 'First pickup',
      value: phone.typicalFirstPickupMinute == null
          ? '—'
          : _clock12(phone.typicalFirstPickupMinute!),
      caption: '${phone.daysRead} days read',
      accent: _sage,
      tint: const Color(0xFFEEF6EE),
    );
    y += kpiH + 14;

    // Daily screen time column chart.
    _drawSectionTitle(
      canvas,
      txt,
      'DAILY SCREEN TIME',
      x: margin,
      y: y,
      width: width,
      trailing: phone.typicalScreenMinutes == null
          ? null
          : 'Usual ${_minutes(phone.typicalScreenMinutes!)}',
    );
    _drawScreenTimeChart(
      canvas,
      txt,
      Rect.fromLTWH(margin, y + 15, width, 126),
      phone,
    );
    y += 154;

    // Sleep estimate timeline strip (when sleep nights exist).
    if (phone.dailySleep.isNotEmpty) {
      final sleepTrailing =
          phone.typicalSleepMinutes != null &&
              phone.typicalSleepStartMinute != null &&
              phone.typicalSleepEndMinute != null
          ? 'Usual ~${_shortMinutes(phone.typicalSleepMinutes!)} · Down ${_clock12(phone.typicalSleepStartMinute!)} · Up ${_clock12(phone.typicalSleepEndMinute!)}'
          : 'Phone-down estimate';
      _drawSectionTitle(
        canvas,
        txt,
        'SLEEP ESTIMATE WINDOW',
        x: margin,
        y: y,
        width: width,
        trailing: sleepTrailing,
      );
      _drawSleepStripCard(
        canvas,
        txt,
        Rect.fromLTWH(margin, y + 15, width, 118),
        phone,
      );
      y += 146;
    }

    // Two-column split: Where time went (left) + Personal goals (right).
    const colGap = 14.0;
    final colW = (width - colGap) / 2;
    final hasWords = s.words.isNotEmpty;
    final splitH = hasWords ? 148.0 : 186.0;

    _drawSectionTitle(
      canvas,
      txt,
      'WHERE PHONE TIME WENT',
      x: margin,
      y: y,
      width: colW,
    );
    _drawCategoriesCard(
      canvas,
      txt,
      Rect.fromLTWH(margin, y + 15, colW, splitH),
      phone,
    );

    final rightX = margin + colW + colGap;
    _drawSectionTitle(
      canvas,
      txt,
      'PERSONAL GOALS',
      x: rightX,
      y: y,
      width: colW,
    );
    _drawGoalsCard(
      canvas,
      txt,
      Rect.fromLTWH(rightX, y + 15, colW, splitH),
      s.goals,
    );
    y += splitH + 28;
  } else if (s.goals.isNotEmpty) {
    _drawSectionTitle(
      canvas,
      txt,
      'PERSONAL GOALS',
      x: margin,
      y: y,
      width: width,
    );
    _drawGoalsCard(
      canvas,
      txt,
      Rect.fromLTWH(margin, y + 15, width, 148),
      s.goals,
    );
    y += 176;
  }

  // Optional journal excerpts (only if user opted in).
  if (s.words.isNotEmpty && y < size.height - 115) {
    _drawSectionTitle(
      canvas,
      txt,
      'IN MY OWN WORDS',
      x: margin,
      y: y,
      width: width,
      trailing: 'Selected recent check-ins',
    );
    y += 16;
    for (final w in s.words) {
      final avail = (size.height - 56) - y;
      if (avail < 44) break;
      final excerptHeight = _measureHeight(
        w.text,
        maxWidth: width - 28,
        fontSize: 9.5,
        height: 1.32,
        maxLines: 3,
      );
      final boxH = excerptHeight + 26;
      if (y + boxH > size.height - 54) break;

      final box = Rect.fromLTWH(margin, y, width, boxH);
      _drawCard(canvas, box, fill: _panel, border: _panelBorder, radius: 9);
      final accent = w.mood != null
          ? (moodColors[w.mood!] ?? _amber)
          : _amber;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(box.left, box.top + 6, 3.5, box.height - 12),
          const Radius.circular(4),
        ),
        Paint()..color = accent,
      );
      final moodLabel = w.mood != null ? '  ·  ${Moods.display(w.mood!)}' : '';
      txt.draw(
        '${_date(w.day)}$moodLabel',
        x: box.left + 12,
        y: box.top + 7,
        maxWidth: width - 24,
        fontSize: 8.2,
        weight: FontWeight.w800,
        color: _soft,
      );
      txt.draw(
        w.text,
        x: box.left + 12,
        y: box.top + 20,
        maxWidth: width - 24,
        fontSize: 9.5,
        color: _ink,
        height: 1.32,
        maxLines: 3,
      );
      y += boxH + 7;
    }
  }

  _drawFooter(canvas, size, txt, created, 2, s.pageCount);
}

void _drawScreenTimeChart(
  Canvas canvas,
  _CanvasText txt,
  Rect card,
  PhoneOverview phone,
) {
  _drawCard(canvas, card, fill: Colors.white, border: _panelBorder, radius: 12);
  final days = phone.dailyScreen;
  final known = [for (final d in days) ?d.minutes];
  if (days.isEmpty || known.isEmpty) {
    txt.draw(
      'No completed days of screen time yet.',
      x: card.left + 16,
      y: card.top + 54,
      maxWidth: card.width - 32,
      fontSize: 10,
      color: _muted,
      align: TextAlign.center,
    );
    return;
  }

  final peak = known.reduce(math.max);
  final maxScale = math.max(60, ((peak / 60).ceil() * 60));
  final plot = Rect.fromLTRB(
    card.left + 38,
    card.top + 16,
    card.right - 16,
    card.bottom - 24,
  );

  // Subtle horizontal gridlines (top and mid).
  final gridPaint = Paint()
    ..color = const Color(0xFFF0E8DA)
    ..strokeWidth = 0.8;
  for (final frac in const [0.0, 0.5, 1.0]) {
    final gy = plot.bottom - frac * plot.height;
    canvas.drawLine(Offset(plot.left, gy), Offset(plot.right, gy), gridPaint);
    final hrs = ((maxScale * frac) / 60).round();
    txt.draw(
      '${hrs}h',
      x: card.left + 6,
      y: gy - 5,
      maxWidth: 26,
      fontSize: 8,
      weight: FontWeight.w700,
      color: _muted,
      align: TextAlign.right,
    );
  }

  // Median dashed reference line.
  final med = phone.typicalScreenMinutes;
  if (med != null && med > 0 && med <= maxScale) {
    final my = plot.bottom - (med / maxScale) * plot.height;
    final dashPaint = Paint()
      ..color = _indigo.withValues(alpha: 0.45)
      ..strokeWidth = 1.0;
    for (var x = plot.left; x < plot.right; x += 7) {
      canvas.drawLine(
        Offset(x, my),
        Offset(math.min(x + 4, plot.right), my),
        dashPaint,
      );
    }
  }

  // Vertical bars.
  final slotW = plot.width / days.length;
  final barW = math.min(14.0, math.max(4.5, slotW * 0.58));
  for (var i = 0; i < days.length; i++) {
    final d = days[i];
    final cx = plot.left + slotW * (i + 0.5);
    if (d.minutes == null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(cx - barW / 2, plot.bottom - 3, barW, 3),
          const Radius.circular(2),
        ),
        Paint()..color = const Color(0xFFEDE6D7),
      );
      continue;
    }
    final h = math.max(5.0, (d.minutes! / maxScale) * plot.height);
    final barRect = Rect.fromLTWH(cx - barW / 2, plot.bottom - h, barW, h);
    final isPeak = d.minutes == peak;
    canvas.drawRRect(
      RRect.fromRectAndRadius(barRect, const Radius.circular(4)),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isPeak
              ? const [Color(0xFFFFA834), _coral]
              : const [Color(0xFFFFCE6A), _amber],
        ).createShader(barRect),
    );
  }

  // Date ticks.
  txt.draw(
    _shortDate(days.first.day),
    x: plot.left,
    y: plot.bottom + 6,
    maxWidth: 64,
    fontSize: 8,
    weight: FontWeight.w700,
    color: _muted,
  );
  if (days.length >= 4) {
    txt.draw(
      _shortDate(days[days.length ~/ 2].day),
      x: plot.left,
      y: plot.bottom + 6,
      maxWidth: plot.width,
      fontSize: 8,
      weight: FontWeight.w700,
      color: _muted,
      align: TextAlign.center,
    );
  }
  txt.draw(
    _shortDate(days.last.day),
    x: plot.left,
    y: plot.bottom + 6,
    maxWidth: plot.width,
    fontSize: 8,
    weight: FontWeight.w700,
    color: _muted,
    align: TextAlign.right,
  );
}

void _drawSleepStripCard(
  Canvas canvas,
  _CanvasText txt,
  Rect card,
  PhoneOverview phone,
) {
  _drawCard(
    canvas,
    card,
    fill: const Color(0xFFF7F8FD),
    border: const Color(0xFFE1E5F5),
    radius: 12,
  );
  final nights = phone.dailySleep;
  if (nights.isEmpty) return;

  const spanMinutes = 18 * 60; // 6 PM to 12 PM
  final plot = Rect.fromLTRB(
    card.left + 44,
    card.top + 14,
    card.right - 16,
    card.bottom - 24,
  );

  // Vertical clock gridlines: 6 PM, 10 PM, 2 AM, 6 AM, 10 AM, 12 PM.
  final ticks = [
    (0, '6 PM'),
    (4 * 60, '10 PM'),
    (8 * 60, '2 AM'),
    (12 * 60, '6 AM'),
    (16 * 60, '10 AM'),
    (18 * 60, '12 PM'),
  ];
  final gridPaint = Paint()
    ..color = const Color(0xFFE3E7F5)
    ..strokeWidth = 0.8;
  for (final (offsetMin, label) in ticks) {
    final gx = plot.left + (offsetMin / spanMinutes) * plot.width;
    canvas.drawLine(Offset(gx, plot.top), Offset(gx, plot.bottom), gridPaint);
    txt.draw(
      label,
      x: gx - 20,
      y: plot.bottom + 5,
      maxWidth: 40,
      fontSize: 7.8,
      weight: FontWeight.w700,
      color: _muted,
      align: TextAlign.center,
    );
  }

  // Usual bedtime / wake vertical dashed guides.
  final usualStart = phone.typicalSleepStartMinute;
  final usualEnd = phone.typicalSleepEndMinute;
  final guidePaint = Paint()
    ..color = _night.withValues(alpha: 0.4)
    ..strokeWidth = 1.0;
  for (final m in [usualStart, usualEnd]) {
    if (m == null) continue;
    final x =
        plot.left +
        (_sinceSix(m).clamp(0, spanMinutes) / spanMinutes) * plot.width;
    for (var gy = plot.top; gy < plot.bottom; gy += 5) {
      canvas.drawLine(
        Offset(x, gy),
        Offset(x, math.min(gy + 3, plot.bottom)),
        guidePaint,
      );
    }
  }

  // Plot up to 10 most recent nights as clean horizontal range bars.
  final shown = nights.length <= 10
      ? nights
      : nights.sublist(nights.length - 10);
  final rowH = plot.height / shown.length;
  final barH = math.min(6.5, math.max(3.5, rowH * 0.56));

  for (var i = 0; i < shown.length; i++) {
    final n = shown[i];
    final cy = plot.top + rowH * (i + 0.5);
    final sMin = _sinceSix(n.startMinute).clamp(0, spanMinutes);
    final eMin = _sinceSix(n.endMinute).clamp(sMin + 20, spanMinutes);
    final x1 = plot.left + (sMin / spanMinutes) * plot.width;
    final x2 = plot.left + (eMin / spanMinutes) * plot.width;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(x1, cy - barH / 2, math.max(x1 + 6, x2), cy + barH / 2),
        const Radius.circular(999),
      ),
      Paint()
        ..color = i == shown.length - 1
            ? const Color(0xFF4F5FA8)
            : _night.withValues(alpha: 0.72),
    );
    if (i == 0 || i == shown.length - 1 || (shown.length >= 6 && i == shown.length ~/ 2)) {
      txt.draw(
        _shortDate(n.day),
        x: card.left + 6,
        y: cy - 4.5,
        maxWidth: 34,
        fontSize: 7.5,
        weight: FontWeight.w700,
        color: _muted,
        align: TextAlign.right,
      );
    }
  }
}

void _drawCategoriesCard(
  Canvas canvas,
  _CanvasText txt,
  Rect card,
  PhoneOverview phone,
) {
  _drawCard(canvas, card, fill: Colors.white, border: _panelBorder, radius: 12);
  final cats = phone.categories;
  if (cats.isEmpty) {
    txt.draw(
      'Category breakdown unavailable for this period.',
      x: card.left + 14,
      y: card.top + 56,
      maxWidth: card.width - 28,
      fontSize: 9.5,
      color: _muted,
      align: TextAlign.center,
    );
    return;
  }

  final total = cats.fold<int>(0, (sum, e) => sum + e.value);
  // Stacked bar.
  final barRect = Rect.fromLTWH(card.left + 14, card.top + 14, card.width - 28, 9);
  canvas.save();
  canvas.clipRRect(RRect.fromRectAndRadius(barRect, const Radius.circular(999)));
  var cursor = barRect.left;
  for (var i = 0; i < cats.length; i++) {
    final segW = total > 0 ? (cats[i].value / total) * barRect.width : 0.0;
    canvas.drawRect(
      Rect.fromLTWH(cursor, barRect.top, math.max(2, segW - 1.5), barRect.height),
      Paint()..color = _categoryPalette[i % _categoryPalette.length],
    );
    cursor += segW;
  }
  canvas.restore();

  var y = card.top + 32;
  final showCount = phone.topApps.isNotEmpty ? 3 : math.min(5, cats.length);
  for (var i = 0; i < math.min(showCount, cats.length); i++) {
    final c = cats[i];
    final pct = total > 0 ? ((c.value / total) * 100).round() : 0;
    final color = _categoryPalette[i % _categoryPalette.length];
    final name = c.key.isEmpty
        ? c.key
        : '${c.key[0].toUpperCase()}${c.key.substring(1)}';
    canvas.drawCircle(Offset(card.left + 18, y + 5.5), 3.6, Paint()..color = color);
    txt.draw(
      name,
      x: card.left + 27,
      y: y,
      maxWidth: card.width - 100,
      fontSize: 9.6,
      weight: FontWeight.w700,
      color: _ink,
      maxLines: 1,
    );
    txt.draw(
      '$pct%',
      x: card.left + 14,
      y: y,
      maxWidth: card.width - 28,
      fontSize: 9.4,
      weight: FontWeight.w800,
      color: _soft,
      align: TextAlign.right,
    );
    y += 20;
  }

  if (phone.topApps.isNotEmpty) {
    canvas.drawLine(
      Offset(card.left + 14, y + 2),
      Offset(card.right - 14, y + 2),
      Paint()
        ..color = const Color(0xFFF2EBDD)
        ..strokeWidth = 0.8,
    );
    final summaryLine = phone.topApps
        .take(3)
        .map((a) => '${a.name} (${_shortMinutes(a.dailyAverageMinutes.round())}/d)')
        .join(' · ');
    txt.draw(
      'Top apps: $summaryLine',
      x: card.left + 14,
      y: y + 8,
      maxWidth: card.width - 28,
      fontSize: 8.4,
      weight: FontWeight.w600,
      color: _soft,
      maxLines: 2,
    );
  }
}

void _drawGoalsCard(
  Canvas canvas,
  _CanvasText txt,
  Rect card,
  List<GoalOverview> goals,
) {
  _drawCard(canvas, card, fill: Colors.white, border: _panelBorder, radius: 12);
  if (goals.isEmpty) {
    txt.draw(
      'No personal phone goals active in this period.',
      x: card.left + 14,
      y: card.top + 56,
      maxWidth: card.width - 28,
      fontSize: 9.5,
      color: _muted,
      align: TextAlign.center,
    );
    return;
  }

  var y = card.top + 14;
  for (var i = 0; i < math.min(4, goals.length); i++) {
    final g = goals[i];
    final ratio = g.judged > 0 ? (g.met / g.judged).clamp(0.0, 1.0) : 0.0;
    txt.draw(
      '${g.title} · ${g.target.toLowerCase()}',
      x: card.left + 14,
      y: y,
      maxWidth: card.width - 74,
      fontSize: 9.4,
      weight: FontWeight.w800,
      color: _ink,
      maxLines: 1,
    );
    txt.draw(
      g.judged == 0 ? 'pending' : '${g.met}/${g.judged}d',
      x: card.left + 14,
      y: y,
      maxWidth: card.width - 28,
      fontSize: 9,
      weight: FontWeight.w800,
      color: ratio >= 0.6 ? _sage : _soft,
      align: TextAlign.right,
    );
    final track = Rect.fromLTWH(card.left + 14, y + 15, card.width - 28, 6.5);
    canvas.drawRRect(
      RRect.fromRectAndRadius(track, const Radius.circular(999)),
      Paint()..color = const Color(0xFFF3ECDD),
    );
    if (g.judged > 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            track.left,
            track.top,
            math.max(8.0, track.width * ratio),
            track.height,
          ),
          const Radius.circular(999),
        ),
        Paint()..color = ratio >= 0.6 ? _sage : _amber,
      );
    }
    y += 32;
  }
}

double _measureHeight(
  String value, {
  required double maxWidth,
  required double fontSize,
  double height = 1.32,
  int? maxLines,
}) {
  final painter = TextPainter(
    text: TextSpan(
      text: value,
      style: TextStyle(fontSize: fontSize, height: height),
    ),
    textDirection: TextDirection.ltr,
    maxLines: maxLines,
    ellipsis: maxLines != null ? '…' : null,
  )..layout(maxWidth: maxWidth);
  return painter.height;
}

/// Renders all pages of [summary] to a sharp multi-page PDF.
Future<Uint8List> renderSummaryPdf(
  TherapistSummary summary, {
  DateTime? madeOn,
}) async {
  final w = (summaryPageSize.width * _pdfScale).round();
  final h = (summaryPageSize.height * _pdfScale).round();
  final pages = <PdfImagePage>[];

  for (var pageIndex = 0; pageIndex < summary.pageCount; pageIndex++) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(_pdfScale);
    paintTherapistSummaryPage(
      canvas,
      summaryPageSize,
      summary,
      pageIndex: pageIndex,
      madeOn: madeOn,
    );
    final image = await recorder.endRecording().toImage(w, h);
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
    final rgb = Uint8List(w * h * 3);
    final src = rgba.buffer.asUint8List();
    for (var i = 0, j = 0; i < src.length; i += 4, j += 3) {
      rgb[j] = src[i];
      rgb[j + 1] = src[i + 1];
      rgb[j + 2] = src[i + 2];
    }
    pages.add(PdfImagePage(rgb: rgb, width: w, height: h));
  }

  return multiPageImagePdf(pages);
}

class _SummaryPagePainter extends CustomPainter {
  const _SummaryPagePainter(this.summary, {required this.pageIndex});

  final TherapistSummary summary;
  final int pageIndex;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / summaryPageSize.width);
    paintTherapistSummaryPage(
      canvas,
      summaryPageSize,
      summary,
      pageIndex: pageIndex,
    );
  }

  @override
  bool shouldRepaint(_SummaryPagePainter old) => true;
}

/// "Summary for my therapist": pick a period, choose optional details (own words
/// and top app names stay off by default), preview the pages, and save as a PDF.
class TherapistSummaryPage extends StatefulWidget {
  const TherapistSummaryPage({
    required this.sessionController,
    required this.suggestionController,
    required this.profileController,
    this.phonePatterns,
    this.files,
    this.clock,
    super.key,
  });

  final SessionController sessionController;
  final SuggestionController suggestionController;
  final ProfileController profileController;
  final PhonePatternsController? phonePatterns;

  /// Injectable (tests); the app uses the system file picker.
  final BackupFiles? files;
  final DateTime Function()? clock;

  @override
  State<TherapistSummaryPage> createState() => _TherapistSummaryPageState();
}

class _TherapistSummaryPageState extends State<TherapistSummaryPage> {
  int _days = 30;
  bool _words = false;
  bool _topApps = false;
  bool _saving = false;
  List<DailyFeatures> _rows = const [];

  DateTime get _now => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    widget.phonePatterns?.storedDays().then((rows) {
      if (mounted) setState(() => _rows = rows);
    });
  }

  TherapistSummary get _summary => buildTherapistSummary(
    sessions: widget.sessionController.sessions,
    ideas: widget.suggestionController.history,
    activityLibrary: widget.suggestionController.library,
    phoneRows: _rows,
    goals: widget.phonePatterns?.goals?.goals ?? const [],
    goalDays: widget.phonePatterns?.goals?.days ?? const [],
    now: _now,
    days: _days,
    name: widget.profileController.profile.displayName,
    includeWords: _words,
    includeTopApps: _topApps && (widget.phonePatterns?.keepsAppNames ?? false),
  );

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final pdf = await renderSummaryPdf(_summary, madeOn: _now);
      final d = _now;
      String two(int n) => n.toString().padLeft(2, '0');
      final name = 'solace-summary-${d.year}-${two(d.month)}-${two(d.day)}.pdf';
      final saved = await (widget.files ?? DataOwnership.instance.files).save(
        name,
        pdf,
      );
      if (!mounted) return;
      if (saved) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Your summary is saved.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _pageCard(TherapistSummary summary, int pageIndex) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: kitLine),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 14,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: AspectRatio(
          aspectRatio: summaryPageSize.width / summaryPageSize.height,
          child: CustomPaint(
            key: ValueKey(pageIndex == 0 ? 'summary-page' : 'summary-page-2'),
            painter: _SummaryPagePainter(summary, pageIndex: pageIndex),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    final summary = _summary;
    final hasAppNames = widget.phonePatterns?.keepsAppNames ?? false;

    return Scaffold(
      backgroundColor: colors.background,
      body: ListView(
        padding: EdgeInsets.zero,
        children: [
          PageHero(
            scene: HeroScene.privacy,
            title: 'Summary for my therapist',
            subtitle: summary.pageCount == 2
                ? 'Two visual pages, made from your own entries and patterns.'
                : 'A visual summary made from your own entries.',
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const KitLabel('HOW FAR BACK'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final d in const [7, 14, 30, 90])
                      ChoiceChip(
                        key: ValueKey('summary-days-$d'),
                        label: Text('$d days'),
                        selected: _days == d,
                        onSelected: (_) => setState(() => _days = d),
                      ),
                  ],
                ),
                const KitLabel('OPTIONAL DETAILS'),
                KitCard(
                  padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
                  child: Column(
                    children: [
                      SwitchListTile(
                        key: const ValueKey('summary-words'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'Short pieces of my own entries',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        subtitle: const Text(
                          'Off by default. Otherwise only graphs, counts, and mood words.',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            height: 1.35,
                          ),
                        ),
                        value: _words,
                        onChanged: (v) => setState(() => _words = v),
                      ),
                      if (hasAppNames) ...[
                        const Divider(height: 1, color: kitLine),
                        SwitchListTile(
                          key: const ValueKey('summary-top-apps'),
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Most-used app names',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          subtitle: const Text(
                            'Off by default. Category totals are still shown.',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              height: 1.35,
                            ),
                          ),
                          value: _topApps,
                          onChanged: (v) => setState(() => _topApps = v),
                        ),
                      ],
                    ],
                  ),
                ),
                KitLabel(
                  summary.pageCount == 2
                      ? 'PREVIEW · PAGE 1 OF 2'
                      : 'PREVIEW',
                ),
                _pageCard(summary, 0),
                if (summary.hasSecondPage) ...[
                  const SizedBox(height: 14),
                  const KitLabel('PREVIEW · PAGE 2 OF 2'),
                  _pageCard(summary, 1),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const ValueKey('summary-save'),
                  onPressed: _saving ? null : _save,
                  icon: const Icon(Icons.picture_as_pdf_rounded),
                  label: Text(
                    _saving
                        ? 'Saving…'
                        : summary.pageCount == 2
                        ? 'Save 2-page PDF'
                        : 'Save as PDF',
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 12, 4, 0),
                  child: Text(
                    'Saved where you choose, to share or not.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      height: 1.5,
                      color: kitMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
