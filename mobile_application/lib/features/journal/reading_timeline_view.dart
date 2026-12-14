import 'package:flutter/material.dart';

import '../../core/constants/moods.dart';
import '../../core/models/emotion_result.dart';
import '../../core/models/reading_timeline.dart';
import '../insights/mood_tab.dart' show moodColors;

/// "How it moved": a journal recording read over time. A Voice track (the server's reading of each ~12 s stretch of
/// voice and words) and a Face track (the live face readings taken while recording), on one time axis. Tapping a stretch
/// shows when it was, how voice and face read then, and the words said in it.
class ReadingTimelineView extends StatefulWidget {
  const ReadingTimelineView({required this.reading, this.transcript, super.key});

  final EmotionResult reading;

  /// The entry's words, to show what was said in a stretch (when the server's word counts fit them).
  final String? transcript;

  /// Whether there is anything to show: two or more stretches, or two or more face readings.
  static bool shows(EmotionResult r) =>
      (r.parts?.length ?? 0) >= 2 || (r.faceMoments?.length ?? 0) >= 2;

  @override
  State<ReadingTimelineView> createState() => _ReadingTimelineViewState();
}

/// One coloured span on a track, in seconds.
class _Span {
  const _Span(this.start, this.end, this.mood);
  final double start;
  final double end;
  final String? mood; // internal mood
}

class _ReadingTimelineViewState extends State<ReadingTimelineView> {
  static const _ink = Color(0xFF3A3125);
  static const _soft = Color(0xFF8A7A61);
  static const _unknown = Color(0xFFE7DCC6);

  int? _picked; // index into the stretches (voice parts, or face spans when there are no parts)

  List<ReadingPart> get _parts => widget.reading.parts ?? const [];
  List<FaceMoment> get _moments => widget.reading.faceMoments ?? const [];

  double get _total {
    final known = widget.reading.recordedSeconds;
    if (known != null && known > 0) return known.toDouble();
    final byParts = _parts.length * 12.0;
    final byFace = _moments.isEmpty ? 0.0 : _moments.last.second + 2.0;
    final t = byParts > byFace ? byParts : byFace;
    return t > 0 ? t : 1;
  }

  List<_Span> get _voiceSpans {
    final n = _parts.length;
    if (n < 2) return const [];
    final total = _total;
    return [
      for (var i = 0; i < n; i++)
        _Span(i * total / n, (i + 1) * total / n, _parts[i].internalMood),
    ];
  }

  List<_Span> get _faceSpans {
    final total = _total;
    return [
      for (var k = 0; k < _moments.length; k++)
        _Span(
          _moments[k].second.toDouble().clamp(0, total),
          (k + 1 < _moments.length ? _moments[k + 1].second.toDouble() : total)
              .clamp(0, total),
          Moods.fromReadingMood(_moments[k].mood),
        ),
    ];
  }

  /// The stretches that can be picked: the voice stretches, or the face spans when the recording was too short to
  /// be read in stretches.
  List<_Span> get _pickable => _parts.length >= 2 ? _voiceSpans : _faceSpans;

  /// The face's most common mood inside [span] (or the reading just before it), or null.
  String? _faceMoodIn(_Span span) {
    final counts = <String, int>{};
    for (final m in _moments) {
      final mood = Moods.fromReadingMood(m.mood);
      if (mood == null) continue;
      if (m.second >= span.start && m.second < span.end) {
        counts[mood] = (counts[mood] ?? 0) + 1;
      }
    }
    if (counts.isEmpty) {
      for (final m in _moments.reversed) {
        if (m.second < span.start && span.start - m.second <= 3) {
          return Moods.fromReadingMood(m.mood);
        }
      }
      return null;
    }
    return counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }

  /// "Calm → Tense", "Calm throughout" or "mostly Calm" for a list of moods in order.
  static String? trend(List<String?> moods) {
    final known = moods.whereType<String>().toList();
    if (known.isEmpty) return null;
    final first = known.first, last = known.last;
    if (known.every((m) => m == first)) {
      return '${Moods.display(first)} throughout';
    }
    if (first != last) {
      return '${Moods.display(first)} → ${Moods.display(last)}';
    }
    final counts = <String, int>{};
    for (final m in known) {
      counts[m] = (counts[m] ?? 0) + 1;
    }
    final top = counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
    return 'mostly ${Moods.display(top)}';
  }

  static String clock(double seconds) {
    final s = seconds.round();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  void _pickAt(double dx, double width) {
    final spans = _pickable;
    if (spans.isEmpty || width <= 0) return;
    final t = (dx / width).clamp(0.0, 1.0) * _total;
    var index = spans.indexWhere((s) => t >= s.start && t < s.end);
    if (index < 0) {
      // before the first face reading, or exactly at the end: the closest span
      index = t < spans.first.start ? 0 : spans.length - 1;
    }
    setState(() => _picked = _picked == index ? null : index);
  }

  @override
  Widget build(BuildContext context) {
    final voice = _voiceSpans;
    final face = _faceSpans;
    final pickable = _pickable;
    final picked = _picked != null && _picked! < pickable.length
        ? pickable[_picked!]
        : null;
    final voiceTrend = trend([for (final p in _parts) p.internalMood]);
    final faceTrend = trend([
      for (final m in _moments) Moods.fromReadingMood(m.mood),
    ]);
    final summary = [
      if (voice.isNotEmpty && voiceTrend != null) 'Voice: $voiceTrend',
      if (face.isNotEmpty && faceTrend != null) 'Face: $faceTrend',
    ].join('  ·  ');

    return Container(
      key: const ValueKey('reading-timeline'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFDF6),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0x4DE2C185)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'HOW IT MOVED',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                    color: Color(0xFF9C8B72),
                  ),
                ),
              ),
              Text(
                clock(_total),
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: _soft,
                ),
              ),
            ],
          ),
          if (summary.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              summary,
              key: const ValueKey('timeline-summary'),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: _ink,
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (voice.isNotEmpty)
            _track(
              key: const ValueKey('timeline-voice'),
              label: 'Voice',
              spans: voice,
              picked: picked,
            ),
          if (voice.isNotEmpty && face.isNotEmpty) const SizedBox(height: 8),
          if (face.isNotEmpty)
            _track(
              key: const ValueKey('timeline-face'),
              label: 'Face',
              spans: face,
              picked: picked,
            ),
          Padding(
            padding: const EdgeInsets.only(left: 48, top: 4),
            child: Row(
              children: [
                const Text('0:00', style: _axisStyle),
                const Spacer(),
                Text(clock(_total), style: _axisStyle),
              ],
            ),
          ),
          const SizedBox(height: 8),
          picked == null
              ? const Text(
                  'Tap the bars to see each part.',
                  style: TextStyle(fontSize: 12.5, color: _soft),
                )
              : _detail(picked),
        ],
      ),
    );
  }

  static const _axisStyle = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w600,
    color: Color(0xFF9C8B72),
  );

  Widget _track({
    required Key key,
    required String label,
    required List<_Span> spans,
    required _Span? picked,
  }) {
    final total = _total;
    final moods = [for (final s in spans) Moods.display(s.mood)].join(', ');
    return Row(
      key: key,
      children: [
        SizedBox(
          width: 48,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: _soft,
            ),
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) => Semantics(
              label: '$label over time: $moods',
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => _pickAt(d.localPosition.dx, box.maxWidth),
                child: CustomPaint(
                  size: Size(box.maxWidth, 16),
                  painter: _TrackPainter(
                    spans: spans,
                    total: total,
                    picked: picked,
                    unknown: _unknown,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _detail(_Span span) {
    final partIndex = _parts.length >= 2 ? _picked : null;
    final voiceMood = partIndex == null ? null : _parts[partIndex].internalMood;
    final faceMood = _faceMoodIn(span);
    final words = partIndex == null
        ? null
        : wordsByPart(widget.transcript, _parts)?[partIndex];
    return Container(
      key: const ValueKey('timeline-detail'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF6E2),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '${clock(span.start)}–${clock(span.end)}',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: _ink,
                ),
              ),
              if (partIndex != null) _moodChip('Voice', voiceMood),
              if (_moments.isNotEmpty) _moodChip('Face', faceMood),
            ],
          ),
          if (words != null && words.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '"$words"',
              key: const ValueKey('timeline-words'),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                height: 1.4,
                fontStyle: FontStyle.italic,
                color: _ink,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _moodChip(String label, String? mood) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: moodColors[mood] ?? _unknown,
          ),
        ),
        const SizedBox(width: 5),
        Text(
          '$label ${mood == null ? '–' : Moods.display(mood)}',
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: _ink,
          ),
        ),
      ],
    );
  }
}

class _TrackPainter extends CustomPainter {
  _TrackPainter({
    required this.spans,
    required this.total,
    required this.picked,
    required this.unknown,
  });

  final List<_Span> spans;
  final double total;
  final _Span? picked;
  final Color unknown;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height / 2);
    final whole = RRect.fromRectAndRadius(Offset.zero & size, r);
    canvas.save();
    canvas.clipRRect(whole);
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = unknown.withValues(alpha: 0.45),
    );
    final p = picked;
    for (final s in spans) {
      final x0 = s.start / total * size.width;
      final x1 = s.end / total * size.width;
      if (x1 <= x0) continue;
      final dim = p != null && !(s.end > p.start && s.start < p.end);
      final color = moodColors[s.mood] ?? unknown;
      canvas.drawRect(
        Rect.fromLTRB(x0, 0, x1, size.height),
        Paint()..color = dim ? color.withValues(alpha: 0.35) : color,
      );
      // a thin gap between stretches
      canvas.drawRect(
        Rect.fromLTRB(x1 - 1, 0, x1, size.height),
        Paint()..color = const Color(0xFFFFFDF6),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TrackPainter old) =>
      old.spans != spans || old.picked != picked || old.total != total;
}
