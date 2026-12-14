import 'package:flutter/material.dart';

import '../../core/day_key.dart';
import '../../core/models/session_record.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';
import '../../data/contracts/activity_library_repository.dart';
import '../../domain/rhythm/rhythm_summary.dart';
import '../journal/session_detail_page.dart';
import '../profile/profile_controller.dart';
import '../sessions/session_controller.dart';
import '../suggestions/suggestion_controller.dart';

/// The full four-week rhythm view: check-ins, rest days, weekday pace, and an
/// optional usual-pace reference. Quiet days stay neutral and unjudged.
class RhythmDetailPage extends StatefulWidget {
  const RhythmDetailPage({
    required this.sessionController,
    required this.profileController,
    required this.suggestionController,
    this.libraryRepository,
    super.key,
  });

  final SessionController sessionController;
  final ProfileController profileController;
  final SuggestionController suggestionController;

  /// Kept optional for backwards compatibility with callers/tests.
  final ActivityLibraryRepository? libraryRepository;

  @override
  State<RhythmDetailPage> createState() => _RhythmDetailPageState();
}

class _RhythmDetailPageState extends State<RhythmDetailPage> {
  static const _checkInOrange = Color(0xFFFF9B3D);
  static const _checkInAmber = Color(0xFFFFB83D);
  static const _restLavenderBg = Color(0xFFECEAF8);
  static const _restLavenderInk = Color(0xFF6B65A8);
  static const _sage = Color(0xFF4F8A52);
  static const _quietCell = Color(0xFFF3ECE0);
  static const _quietDot = Color(0xFFD2C6B2);

  bool _showUsual = false;

  RhythmSummary get _summary => summariseRhythm(
    sessions: widget.sessionController.sessions,
    restDays: widget.profileController.restDays,
    suggestions: widget.suggestionController.history,
  );

  List<SessionRecord> _sessionsOn(DateTime date) {
    final key = dayKey(date);
    return widget.sessionController.sessions
        .where((session) => dayKey(session.createdAt) == key)
        .toList();
  }

  Future<void> _openDay(RhythmDay day) async {
    final sessions = _sessionsOn(day.date);
    if (sessions.isNotEmpty) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SessionDetailPage(
            session: sessions.firstWhere((s) => s.isPrivate, orElse: () => sessions.first),
          ),
        ),
      );
      return;
    }

    if (!mounted) return;
    final label = MaterialLocalizations.of(context).formatMediumDate(day.date);
    final state = day.isRestDay
        ? 'rested'
        : day.hasSuggestionOutcome
        ? 'tried an idea'
        : 'quiet day';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('$label · $state'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _toggleRestToday() async {
    final today = dateOnly(DateTime.now());
    final resting = widget.profileController.restDays.contains(dayKey(today));

    if (resting) {
      await widget.profileController.removeRestDay(today);
    } else {
      await widget.profileController.declareRestDay(today);
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            resting ? 'Rest day removed.' : 'Rest noted. That counts.',
          ),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);

    return Scaffold(
      backgroundColor: colors.background,
      body: AnimatedBuilder(
        animation: Listenable.merge([
          widget.sessionController,
          widget.profileController,
          widget.suggestionController,
        ]),
        builder: (context, _) {
          final summary = _summary;
          final restingToday = widget.profileController.restDays.contains(
            dayKey(dateOnly(DateTime.now())),
          );

          return HeroPageList(
            padding: EdgeInsets.zero,
            children: [
              PageHero(
                scene: HeroScene.rhythm,
                title: 'Your rhythm',
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (summary.isEmpty)
                      const KitCard(
                        child: Text(
                          'A check-in or rest day starts your rhythm.',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            height: 1.45,
                            color: kitSoft,
                          ),
                        ),
                      )
                    else
                      _buildOverviewStrip(summary),
                    const SizedBox(height: 14),
                    _buildCalendarCard(summary),
                    if (!summary.isEmpty) ...[
                      const SizedBox(height: 14),
                      _buildWeekdaysCard(summary),
                    ],
                    const SizedBox(height: 14),
                    _buildUsualCard(summary),
                    const SizedBox(height: 16),
                    _buildRestTodayButton(restingToday),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildOverviewStrip(RhythmSummary summary) {
    final attended = summary.days.where((d) => d.attended).length;
    return KitCard(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 16),
      child: IntrinsicHeight(
        child: Row(
          children: [
            _MetricCell(
              value: '${summary.checkInCount}',
              label: summary.checkInCount == 1 ? 'Check-in' : 'Check-ins',
              dotColor: _checkInOrange,
            ),
            const VerticalDivider(width: 1, thickness: 1, color: kitLine),
            _MetricCell(
              value: '${summary.restCount}',
              label: summary.restCount == 1 ? 'Rest day' : 'Rest days',
              dotColor: _restLavenderInk,
            ),
            const VerticalDivider(width: 1, thickness: 1, color: kitLine),
            _MetricCell(
              value: '$attended',
              label: 'Days shown up',
              dotColor: _sage,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCalendarCard(RhythmSummary summary) {
    const perRow = 7;
    final rows = <List<RhythmDay>>[
      for (var start = 0; start < summary.days.length; start += perRow)
        summary.days.sublist(
          start,
          (start + perRow).clamp(0, summary.days.length),
        ),
    ];

    return KitCard(
      key: const ValueKey('rhythm-grid'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '4-WEEK CALENDAR',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
              color: kitMuted,
            ),
          ),
          const SizedBox(height: 12),
          if (rows.isNotEmpty)
            Row(
              children: [
                const SizedBox(width: 52),
                for (final day in rows.first)
                  Expanded(
                    child: Center(
                      child: Text(
                        'MTWTFSS'[day.date.weekday - 1],
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: kitMuted,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          const SizedBox(height: 6),
          for (final row in rows) ...[
            if (row != rows.first) const SizedBox(height: 8),
            Row(
              children: [
                SizedBox(
                  width: 52,
                  child: Text(
                    _shortDate(row.first.date),
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: kitMuted,
                    ),
                  ),
                ),
                for (final day in row)
                  Expanded(
                    child: Center(
                      child: GestureDetector(
                        onTap: () => _openDay(day),
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: _DayTile(day: day),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          const Divider(height: 1, thickness: 1, color: kitLine),
          const SizedBox(height: 10),
          const Wrap(
            spacing: 14,
            runSpacing: 6,
            children: [
              _LegendPill(color: _checkInOrange, label: 'Checked in'),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.lock_rounded, size: 14, color: _checkInOrange),
                  SizedBox(width: 4),
                  Text('Private', style: TextStyle(fontSize: 12)),
                ],
              ),
              _LegendPill(
                color: _restLavenderBg,
                border: _restLavenderInk,
                label: 'Rested',
              ),
              _LegendPill(color: _quietDot, label: 'Quiet'),
            ],
          ),
        ],
      ),
    );
  }

  static const _monthNames = [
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

  static String _shortDate(DateTime d) =>
      '${_monthNames[d.month - 1]} ${d.day}';

  Widget _buildWeekdaysCard(RhythmSummary summary) {
    final counts = List<double>.filled(7, 0);
    for (final d in summary.days) {
      if (d.attended) counts[d.date.weekday - 1] += 1;
    }
    final today = DateTime.now().weekday - 1;
    return KitCard(
      key: const ValueKey('rhythm-weekdays'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'WEEKDAY PACE',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
              color: kitMuted,
            ),
          ),
          const SizedBox(height: 12),
          MiniBars(
            values: [for (final c in counts) c],
            labels: const ['M', 'T', 'W', 'T', 'F', 'S', 'S'],
            height: 74,
            color: _checkInAmber,
            highlight: today,
          ),
        ],
      ),
    );
  }

  Widget _buildUsualCard(RhythmSummary summary) {
    final usual = summary.usual;

    return KitCard(
      key: const ValueKey('rhythm-usual'),
      onTap: () => setState(() => _showUsual = !_showUsual),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IconTile(
                icon: Icons.insights_outlined,
                color: _checkInOrange,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _showUsual ? 'Hide my usual' : 'Show my usual',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: kitInk,
                  ),
                ),
              ),
              Icon(
                _showUsual
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                color: kitMuted,
              ),
            ],
          ),
          if (_showUsual) ...[
            const SizedBox(height: 14),
            if (usual == null)
              Text(
                'Too early to call this a pattern. ${summary.checkInCount} check-ins so far.',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  height: 1.45,
                  color: kitSoft,
                ),
              )
            else
              Row(
                children: [
                  RingGauge(
                    value: usual.daysPerWeek.toDouble(),
                    max: 7,
                    centre: '${usual.daysPerWeek}',
                    caption: 'days / week',
                    size: 92,
                    color: _checkInOrange,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      'Around ${usual.daysPerWeek} days a week. Just a reference.',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.45,
                        color: kitSoft,
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildRestTodayButton(bool restingToday) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: OutlinedButton.icon(
        key: const ValueKey('rest-today'),
        style: OutlinedButton.styleFrom(
          foregroundColor: restingToday ? _restLavenderInk : kitInk,
          backgroundColor: restingToday
              ? _restLavenderBg
              : const Color(0xFFFFFDF8),
          side: BorderSide(
            color: restingToday
                ? _restLavenderInk.withValues(alpha: 0.45)
                : const Color(0xFFE3D7C3),
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
        onPressed: _toggleRestToday,
        icon: Icon(
          restingToday ? Icons.check_circle_outline : Icons.bedtime_outlined,
          size: 19,
        ),
        label: Text(
          restingToday ? 'Resting today · undo' : 'Rest today',
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
        ),
      ),
    );
  }
}

class _MetricCell extends StatelessWidget {
  const _MetricCell({
    required this.value,
    required this.label,
    required this.dotColor,
  });

  final String value;
  final String label;
  final Color dotColor;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.4,
                    color: kitInk,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: kitSoft,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DayTile extends StatelessWidget {
  const _DayTile({required this.day});

  final RhythmDay day;

  @override
  Widget build(BuildContext context) {
    final checkedIn = day.hasCheckIn;
    final rested = day.isRestDay && !checkedIn;
    final triedIdea = day.hasSuggestionOutcome && !checkedIn && !rested;

    BoxDecoration decoration;
    Widget child;

    if (checkedIn) {
      decoration = BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFFB83D), Color(0xFFFF8B3D)],
        ),
        borderRadius: BorderRadius.circular(10),
        boxShadow: const [
          BoxShadow(
            color: Color(0x30FF8B3D),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ],
      );
      child = day.hasPrivate
          ? const Icon(
              Icons.lock_rounded,
              size: 15,
              color: Colors.white,
              semanticLabel: 'Private journal',
            )
          : const Icon(Icons.check_rounded, size: 15, color: Colors.white);
    } else if (rested) {
      decoration = BoxDecoration(
        color: _RhythmDetailPageState._restLavenderBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _RhythmDetailPageState._restLavenderInk.withValues(alpha: 0.3),
        ),
      );
      child = const Icon(
        Icons.bedtime_rounded,
        size: 13,
        color: _RhythmDetailPageState._restLavenderInk,
      );
    } else if (triedIdea) {
      decoration = BoxDecoration(
        color: const Color(0xFFFFF3DC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0x66FFB534)),
      );
      child = const Icon(
        Icons.auto_awesome_rounded,
        size: 12,
        color: Color(0xFFD98A12),
      );
    } else {
      decoration = BoxDecoration(
        color: _RhythmDetailPageState._quietCell,
        borderRadius: BorderRadius.circular(10),
      );
      child = Container(
        width: 5,
        height: 5,
        decoration: const BoxDecoration(
          color: _RhythmDetailPageState._quietDot,
          shape: BoxShape.circle,
        ),
      );
    }

    return Container(
      width: 30,
      height: 30,
      padding: day.isToday ? const EdgeInsets.all(2) : EdgeInsets.zero,
      decoration: day.isToday
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFFF7F50), width: 1.6),
            )
          : null,
      child: Container(
        alignment: Alignment.center,
        decoration: decoration,
        child: child,
      ),
    );
  }
}

class _LegendPill extends StatelessWidget {
  const _LegendPill({required this.color, required this.label, this.border});

  final Color color;
  final Color? border;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3.5),
            border: border == null
                ? null
                : Border.all(color: border!.withValues(alpha: 0.55)),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: kitSoft,
          ),
        ),
      ],
    );
  }
}
