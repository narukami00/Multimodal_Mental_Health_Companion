import 'package:flutter/material.dart';

import '../../core/models/memory_moment.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';
import '../../domain/memory/moment_entry.dart';
import '../memory/moments_controller.dart';
import 'insight_widgets.dart';
import 'moments_sky_card.dart';

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// Where a first moment can begin, for someone staring at an empty box.
const momentStarters = [
  'A small win today:',
  'Someone who made me smile:',
  'Somewhere that felt calm:',
  "Something I'm looking forward to:",
];

/// The good things the person chose to keep, in their own words, newest first, under a sky where each is a star.
///
/// Only warm, confirmed moments appear here. Hard ones are kept private to Sol's
/// tone and never listed in analytics, and a moment that was set aside or is
/// still waiting for a yes is not shown at all.
class MomentsInsightsTab extends StatelessWidget {
  const MomentsInsightsTab({
    required this.moments,
    this.onManage,
    this.onTalk,
    super.key,
  });

  final MomentsController moments;

  /// Opens "What Sol remembers", where moments are changed and deleted.
  final VoidCallback? onManage;

  /// Opens a chat, to talk about a moment. The button is hidden without it.
  final VoidCallback? onTalk;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: moments,
      builder: (context, _) {
        final list = [...moments.forInsights]
          ..sort((a, b) => b.occurredOn.compareTo(a.occurredOn));
        final sky = MomentsSkyCard(
          count: list.length,
          onAdd: () => showAddMomentSheet(context, moments),
          onTalk: onTalk,
        );

        if (list.isEmpty) {
          return Column(
            key: const ValueKey('moments-empty'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              sky,
              const SizedBox(height: 14),
              const InsightEmpty(
                icon: Icons.auto_awesome_rounded,
                title: 'Good moments gather here',
                body:
                    'Solace asks before keeping a good moment. Kept ones show here, '
                    'in your words. You can add one yourself.',
              ),
              const KitLabel('NEED A PLACE TO START?'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final starter in momentStarters)
                    ActionChip(
                      key: ValueKey('moment-starter-$starter'),
                      label: Text(
                        starter,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: insightSoft,
                        ),
                      ),
                      backgroundColor: Colors.white,
                      side: const BorderSide(color: Color(0x33FFB534)),
                      onPressed: () => showAddMomentSheet(
                        context,
                        moments,
                        prefill: '$starter ',
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              _HowSolUsesThese(onManage: onManage),
            ],
          );
        }

        final children = <Widget>[sky];
        for (final group in _groupByMonth(list)) {
          if (group.heading != null) {
            children.add(KitLabel(group.heading!.toUpperCase()));
          } else {
            children.add(const SizedBox(height: 14));
          }
          final rows = group.rows;
          children.add(
            KitCard(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 6),
              child: Column(
                children: [
                  for (var i = 0; i < rows.length; i++)
                    _MomentRow(
                      moment: rows[i].moment,
                      date: rows[i].date,
                      isLast: i == rows.length - 1,
                      onTap: onManage,
                    ),
                ],
              ),
            ),
          );
        }
        children
          ..add(const SizedBox(height: 18))
          ..add(_HowSolUsesThese(onManage: onManage));
        return Column(
          key: const ValueKey('moments-list'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        );
      },
    );
  }
}

typedef _Row = ({MemoryMoment moment, DateTime? date});

class _MonthGroup {
  _MonthGroup(this.heading);

  final String? heading;
  final rows = <_Row>[];
}

/// Splits the newest-first list into consecutive months. A moment with no readable date joins the group above it.
List<_MonthGroup> _groupByMonth(List<MemoryMoment> list) {
  final groups = <_MonthGroup>[];
  for (final m in list) {
    final date = DateTime.tryParse(m.occurredOn);
    final heading = date == null
        ? null
        : '${_months[date.month - 1]} ${date.year}';
    if (groups.isEmpty || (heading != null && heading != groups.last.heading)) {
      groups.add(_MonthGroup(heading));
    }
    groups.last.rows.add((moment: m, date: date));
  }
  return groups;
}

/// A plain account of what Sol does with moments, because it is otherwise a mystery.
class _HowSolUsesThese extends StatelessWidget {
  const _HowSolUsesThese({this.onManage});

  final VoidCallback? onManage;

  @override
  Widget build(BuildContext context) {
    final palette = SolaceColors.from(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Only you see this list. With your OK, Sol may mention a kept moment '
            'when it fits, never unprompted.',
            key: const ValueKey('moments-how'),
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              fontWeight: FontWeight.w600,
              color: palette.mutedInk,
            ),
          ),
          if (onManage != null)
            TextButton(
              key: const ValueKey('manage-moments'),
              onPressed: onManage,
              style: TextButton.styleFrom(
                foregroundColor: palette.ink,
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 48),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                'Manage what Sol remembers',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One moment on a month's timeline: an amber dot on a thin line, the words as a quote, and the date under them.
class _MomentRow extends StatelessWidget {
  const _MomentRow({
    required this.moment,
    required this.date,
    required this.isLast,
    this.onTap,
  });

  final MemoryMoment moment;
  final DateTime? date;
  final bool isLast;
  final VoidCallback? onTap;

  static const _pad = 14.0;
  static const _dot = 7.0;

  @override
  Widget build(BuildContext context) {
    final palette = SolaceColors.from(context);
    final mood = moment.moodWord;
    // The dot is centred on the first line of the quote, whatever the text scale.
    final firstLine = MediaQuery.textScalerOf(context).scale(15) * 1.45;
    final dotTop = _pad + firstLine / 2 - _dot / 2;
    final meta = [
      if (date != null) '${date!.day} ${_months[date!.month - 1].substring(0, 3)}',
      if (mood != null) 'you checked in as $mood',
    ].join('  ·  ');

    final row = Container(
      key: ValueKey('moment-card-${moment.id}'),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 16,
              child: Column(
                children: [
                  SizedBox(height: dotTop),
                  Container(
                    width: _dot,
                    height: _dot,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: palette.amber,
                    ),
                  ),
                  Expanded(
                    child: isLast
                        ? const SizedBox.shrink()
                        : Container(
                            width: 1.5,
                            color: palette.amber.withValues(alpha: 0.35),
                          ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: _pad),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      moment.text,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.45,
                        color: palette.ink,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        meta,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: palette.mutedInk,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (onTap == null) return row;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: row,
    );
  }
}

/// A sheet for writing a moment of your own: one sentence, in your own words, kept at once. With an [entry] (one of
/// their journal entries or chat messages) it offers the person's own best sentence from it to keep, to trim or
/// change first, and keeps the moment tied to that entry together with how the model read it.
Future<void> showAddMomentSheet(
  BuildContext context,
  MomentsController moments, {
  String? prefill,
  MomentEntry? entry,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFFFFFDF7),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
    ),
    builder: (sheetContext) =>
        _AddMomentSheet(moments: moments, prefill: prefill, entry: entry),
  );
}

class _AddMomentSheet extends StatefulWidget {
  const _AddMomentSheet({required this.moments, this.prefill, this.entry});

  final MomentsController moments;
  final String? prefill;
  final MomentEntry? entry;

  @override
  State<_AddMomentSheet> createState() => _AddMomentSheetState();
}

class _AddMomentSheetState extends State<_AddMomentSheet> {
  late final _controller = TextEditingController(
    text: widget.entry != null
        ? suggestMomentText(widget.entry!.text)
        : widget.prefill ?? '',
  );
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _controller.selection = TextSelection.collapsed(
      offset: _controller.text.length,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _keep() async {
    if (_saving || _controller.text.trim().isEmpty) return;
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final entry = widget.entry;
    if (entry == null) {
      await widget.moments.addManual(_controller.text);
    } else {
      await widget.moments.keepFromEntry(
        text: _controller.text,
        source: entry.source,
        sourceRef: entry.sourceRef,
        at: entry.at,
        moodWord: entry.moodWord,
        reading: entry.reading,
        edited: _controller.text.trim() != entry.text.trim(),
      );
    }
    navigator.pop();
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Kept. A new star.'),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _controller.text.trim().isNotEmpty && !_saving;
    return Padding(
      key: const ValueKey('moment-sheet'),
      padding: EdgeInsets.fromLTRB(
        22,
        16,
        22,
        22 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 42,
                height: 4.5,
                decoration: BoxDecoration(
                  color: const Color(0x293B2F26),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              widget.entry == null ? 'Add a moment' : 'Keep this as a moment',
              style: const TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w800,
                color: insightInk,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              widget.entry == null
                  ? 'Something good, in one sentence.'
                  : 'Trim it to what you want to keep. Only you decide.',
              style: const TextStyle(
                fontSize: 13,
                height: 1.45,
                fontWeight: FontWeight.w600,
                color: insightSoft,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('moment-field'),
              controller: _controller,
              autofocus: true,
              minLines: 2,
              maxLines: 4,
              maxLength: MemoryMoment.maxLength,
              textCapitalization: TextCapitalization.sentences,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: insightInk,
              ),
              decoration: InputDecoration(
                hintText: 'Today I…',
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: const BorderSide(color: Color(0x33FFB534)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: const BorderSide(color: Color(0x33FFB534)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: const BorderSide(
                    color: Color(0xFFFFB534),
                    width: 2,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('moment-keep'),
                onPressed: enabled ? _keep : null,
                child: const Text(
                  'Keep this moment',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
