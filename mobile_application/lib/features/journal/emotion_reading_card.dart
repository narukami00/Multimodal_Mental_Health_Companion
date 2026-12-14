import 'package:flutter/material.dart';

import '../../domain/personalization/personal_calibration.dart';

import '../../core/constants/moods.dart';
import '../../core/models/emotion_result.dart';
import '../../core/models/face_now.dart';
import '../../core/models/session_record.dart';
import '../../core/theme/solace_palette.dart';
import '../camera/face_hint.dart';

/// The emotional breakdown of one journal entry, drawn from what the model
/// actually returned: how heavy or light it read, how much energy, which
/// feelings it was closest to, and which signals it used. Plain words only
/// (never "valence"), always hedged: it is a weak guess, and only the person
/// knows how they felt.
class EmotionReadingCard extends StatelessWidget {
  const EmotionReadingCard({
    required this.reading,
    this.diary = false,
    this.review,
    this.provenance,
    this.userPickedMood,
    this.personalization,
    this.onReview,
    super.key,
  });

  final PersonalPatternProfile? personalization;

  final bool diary;
  final EmotionResult reading;
  final MoodReview? review;
  final MoodProvenance? provenance;
  final String? userPickedMood;
  final ValueChanged<({MoodReviewStatus status, String? correctedMood})>?
  onReview;

  static const _heavy = Color(0xFFD9825B);
  static const _even = Color(0xFFFFB534);
  static const _light = Color(0xFF8FB083);

  /// The one-line headline, hedged by how sure the model was.
  static String headline(EmotionResult r) {
    final feeling = switch (r.mood) {
      'low or tired' => 'a bit low or tired',
      'tense or upset' => 'a bit tense or upset',
      'upbeat' => 'upbeat',
      'calm or content' => 'calm',
      _ => null,
    };
    final verb = (r.pattern ?? '').contains('A') ? 'sounded' : 'read as';
    if (feeling == null || r.tier == null) {
      return 'Nothing strong stood out: mostly even';
    }
    return r.tier == 'clear'
        ? 'This entry $verb $feeling'
        : 'This entry might have $verb $feeling';
  }

  /// "your voice, your words and your face" from the signals the model used.
  static String basedOn(String? pattern) {
    final p = pattern ?? '';
    final parts = [
      if (p.contains('A')) 'your voice',
      if (p.contains('T')) 'your words',
      if (p.contains('V')) 'your face',
    ];
    if (parts.isEmpty) return 'what was available';
    if (parts.length == 1) return parts.first;
    return '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
  }

  /// A class name in plain words ('fear' becomes 'Afraid').
  static String plainFeeling(String cls) => _plain(cls);

  static String _plain(String cls) => switch (cls) {
    'neutral' => 'Neutral',
    'happy' => 'Happy',
    'sad' => 'Sad',
    'angry' => 'Angry',
    'fear' => 'Afraid',
    'disgust' => 'Disgusted',
    'surprise' => 'Surprised',
    _ => cls,
  };

  @override
  Widget build(BuildContext context) {
    final palette = diary ? SolaceColors.from(context) : null;
    final r = reading;
    final colors = palette ?? SolaceColors.warmCream;
    final tone = [
      (
        'Heavy',
        r.valenceProbs?['negative'] ?? 0.0,
        diary ? const Color(0xff98afbf) : _heavy,
      ),
      (
        'Even',
        r.valenceProbs?['neutral'] ?? 0.0,
        diary ? const Color(0xffcfc4b2) : _even,
      ),
      (
        'Light',
        r.valenceProbs?['positive'] ?? 0.0,
        diary ? const Color(0xffffac39) : _light,
      ),
    ];
    final energy = [
      ('Low', r.arousalProbs?['low'] ?? 0.0, const Color(0xFF9DB4C8)),
      (
        'Medium',
        r.arousalProbs?['mid'] ?? 0.0,
        diary ? const Color(0xffcfc4b2) : _even,
      ),
      (
        'High',
        r.arousalProbs?['high'] ?? 0.0,
        diary ? const Color(0xffffac39) : _heavy,
      ),
    ];
    final splits = [
      if (tone.any((p) => p.$2 > 0))
        _Split(
          palette: colors,
          keyName: 'mood-split',
          title: 'Tone',
          parts: tone,
        ),
      if (energy.any((p) => p.$2 > 0))
        _Split(
          palette: colors,
          keyName: 'energy-split',
          title: 'Energy',
          parts: energy,
        ),
    ];
    final hasFace =
        r.faceClasses != null ||
        r.faceValenceProbs != null ||
        r.faceMood != null;
    final expressions =
        r.faceClasses?.entries.toList() ?? <MapEntry<String, double>>[];
    expressions.sort((a, b) => b.value.compareTo(a.value));
    final feelings =
        r.classes?.entries.toList() ?? <MapEntry<String, double>>[];
    feelings.sort((a, b) => b.value.compareTo(a.value));
    return Container(
      key: const ValueKey('emotion-reading'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
      decoration: BoxDecoration(
        color: palette?.panelSurface ?? const Color(0xFFFFFDF6),
        borderRadius: BorderRadius.circular(24),
        border: diary ? null : Border.all(color: const Color(0x4DE2C185)),
        boxShadow: diary
            ? null
            : const [
                BoxShadow(
                  color: Color(0x1F96641E),
                  blurRadius: 24,
                  offset: Offset(0, 12),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'How it came across',
            key: const ValueKey('reading-headline'),
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: colors.ink,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Estimated from ${basedOn(r.pattern)}.',
            style: TextStyle(fontSize: 14, color: colors.mutedInk),
          ),
          if (splits.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(headline(r)),
            )
          else ...[
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, bounds) {
                final stack =
                    bounds.maxWidth <
                    MediaQuery.textScalerOf(context).scale(240);
                return Flex(
                  mainAxisSize: stack ? MainAxisSize.min : MainAxisSize.max,
                  direction: stack ? Axis.vertical : Axis.horizontal,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final split in splits) ...[
                      if (split != splits.first)
                        if (stack)
                          const SizedBox(height: 12)
                        else
                          Container(
                            width: 1,
                            height: 84,
                            margin: const EdgeInsets.symmetric(horizontal: 14),
                            color: colors.border,
                          ),
                      if (stack)
                        split.summary(colors)
                      else
                        Expanded(child: split.summary(colors)),
                    ],
                  ],
                );
              },
            ),
          ],
          if (splits.isNotEmpty || feelings.isNotEmpty || hasFace) ...[
            const SizedBox(height: 14),
            Divider(height: 1, color: colors.border),
            _Disclosure(
              key: ValueKey((r.sessionId, r.timestamp)),
              toggle: 'estimates-toggle',
              title: 'View estimates',
              colors: colors,
              children: [
                for (final split in splits) ...[
                  const SizedBox(height: 8),
                  split,
                  const SizedBox(height: 12),
                ],
                if (feelings.isNotEmpty || hasFace)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      color: colors.chipSurface,
                      borderRadius: BorderRadius.circular(15),
                    ),
                    child: _Disclosure(
                      toggle: 'feelings-toggle',
                      title: 'Closest feelings',
                      colors: colors,
                      warning: r.pattern == 'T'
                          ? 'These are rough guesses. Words alone can be especially unreliable.'
                          : 'These are rough guesses and may be inaccurate.',
                      children: [
                        for (final e in feelings.take(4)) ...[
                          Wrap(
                            spacing: 10,
                            alignment: WrapAlignment.spaceBetween,
                            children: [
                              Text(_plain(e.key)),
                              Text('${(e.value * 100).round()}%'),
                            ],
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: e.value.clamp(0.0, 1.0),
                              color: colors.bannerInk,
                              backgroundColor: colors.border,
                              minHeight: 7,
                            ),
                          ),
                          const SizedBox(height: 14),
                        ],
                        if (hasFace) ...[
                          FaceMoodRow(
                            face: FaceNow.fromParts(
                              valence: r.faceValenceProbs,
                              arousal: r.faceArousalProbs,
                              classes: r.faceClasses,
                              mood: r.faceMood,
                            ),
                          ),
                          if (expressions.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                expressions
                                    .take(3)
                                    .map(
                                      (e) =>
                                          '${_plain(e.key)} ${(e.value * 100).round()}%',
                                    )
                                    .join('  ·  '),
                                key: const ValueKey(
                                  'face-expression-estimates',
                                ),
                                style: TextStyle(
                                  color: colors.mutedInk,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          const SizedBox(height: 4),
                          Text(
                            'Faces are hard to read and often wrong. Take this lightly.',
                            key: const ValueKey('reading-face-caveat'),
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              fontWeight: FontWeight.w600,
                              color: colors.mutedInk,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ],
          if (provenance != null || onReview != null) ...[
            const SizedBox(height: 14),
            _ReadingReviewSection(
              reading: r,
              review: review,
              provenance: provenance,
              userPickedMood: userPickedMood,
              personalization: personalization,
              onReview: onReview,
            ),
          ],
        ],
      ),
    );
  }
}

class _ReadingReviewSection extends StatefulWidget {
  const _ReadingReviewSection({
    required this.reading,
    this.review,
    this.provenance,
    this.userPickedMood,
    this.personalization,
    this.onReview,
  });

  final EmotionResult reading;
  final MoodReview? review;
  final MoodProvenance? provenance;
  final String? userPickedMood;
  final PersonalPatternProfile? personalization;
  final ValueChanged<({MoodReviewStatus status, String? correctedMood})>?
  onReview;

  @override
  State<_ReadingReviewSection> createState() => _ReadingReviewSectionState();
}

class _ReadingReviewSectionState extends State<_ReadingReviewSection> {
  bool _pickingCorrection = false;

  String _provenanceLabel() {
    final r = widget.review;
    final matchesCurrent = r != null && r.matchesReading(widget.reading);
    if (r != null && r.status == MoodReviewStatus.corrected) {
      final word = Moods.display(r.mood);
      return 'You corrected this to ${word.isEmpty ? 'your own word' : word}';
    }
    if (r != null && r.status == MoodReviewStatus.noneFits) {
      return 'You marked that none of these fit';
    }
    if (r != null && r.status == MoodReviewStatus.accepted && matchesCurrent) {
      return 'You confirmed this reading';
    }
    if (r != null && r.status == MoodReviewStatus.accepted && !matchesCurrent) {
      return 'Newer estimate, not yet confirmed';
    }
    if (r != null && r.status == MoodReviewStatus.skipped && matchesCurrent) {
      return 'Review skipped — model estimate';
    }
    final picked = Moods.normalize(widget.userPickedMood);
    if (picked != null) {
      return 'Your check-in mood: ${Moods.display(picked)}';
    }
    return switch (widget.provenance) {
      MoodProvenance.userCorrected => 'Your correction',
      MoodProvenance.userReported => 'Your check-in mood',
      MoodProvenance.userConfirmedModel => 'You confirmed this reading',
      MoodProvenance.noneFits => 'None of the mood words fit',
      MoodProvenance.modelEstimate => 'Model estimate (not yet reviewed)',
      _ => 'Model estimate',
    };
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.review;
    final matchesCurrent = r != null && r.matchesReading(widget.reading);
    final alreadyReviewed =
        matchesCurrent ||
        r?.status == MoodReviewStatus.corrected ||
        r?.status == MoodReviewStatus.noneFits;
    final isConfirmedOrCorrected =
        alreadyReviewed && r?.status != MoodReviewStatus.skipped;
    final calibration = widget.personalization?.calibrationFor(widget.reading);
    final orderedMoods =
        widget.personalization?.rankedMoodChoices(widget.reading) ??
        Moods.values;

    const sage = Color(0xFF3F9A7C);
    const ink = Color(0xFF3A3125);
    const soft = Color(0xFF7B6A55);

    return AnimatedContainer(
      key: const ValueKey('reading-review-section'),
      duration: const Duration(milliseconds: 180),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isConfirmedOrCorrected
            ? const Color(0xFFF3FAF6)
            : const Color(0xFFFFF8E8),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isConfirmedOrCorrected
              ? sage.withValues(alpha: 0.28)
              : const Color(0x45C7A977),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isConfirmedOrCorrected
                    ? Icons.check_rounded
                    : Icons.tune_rounded,
                size: 19,
                color: isConfirmedOrCorrected ? sage : const Color(0xFF9C6615),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  _provenanceLabel(),
                  key: const ValueKey('reading-provenance'),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: isConfirmedOrCorrected
                        ? const Color(0xFF235342)
                        : ink,
                  ),
                ),
              ),
              if (widget.onReview != null &&
                  alreadyReviewed &&
                  !_pickingCorrection)
                TextButton(
                  key: const ValueKey('reading-fit-change'),
                  onPressed: () => setState(() => _pickingCorrection = true),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    backgroundColor: Colors.white.withValues(alpha: 0.85),
                    foregroundColor: soft,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                  child: const Text(
                    'Change',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
            ],
          ),
          if (widget.onReview != null &&
              (!alreadyReviewed || _pickingCorrection)) ...[
            const SizedBox(height: 12),
            if (!_pickingCorrection) ...[
              if (calibration != null)
                Container(
                  key: const ValueKey('reading-personal-hint'),
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.78),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0x45C7A977)),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.auto_awesome_rounded,
                        size: 15,
                        color: Color(0xFF9C6615),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Based on your ${calibration.correctedCount} past reviews, you usually call this ${Moods.display(calibration.preferredMood).toLowerCase()}.',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            height: 1.35,
                            color: ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const Text(
                'Does this fit?',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  color: ink,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: const Color(0xFFF3EAD6),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        key: const ValueKey('reading-fit-yes'),
                        borderRadius: BorderRadius.circular(11),
                        onTap: () => widget.onReview!((
                          status: MoodReviewStatus.accepted,
                          correctedMood: null,
                        )),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(11),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x1278501E),
                                blurRadius: 4,
                                offset: Offset(0, 1),
                              ),
                            ],
                          ),
                          child: const Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.check_rounded, size: 15, color: sage),
                              SizedBox(width: 4),
                              Text(
                                'Yes',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF235342),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: InkWell(
                        key: const ValueKey('reading-fit-not-quite'),
                        borderRadius: BorderRadius.circular(11),
                        onTap: () => setState(() => _pickingCorrection = true),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: const Text(
                            'Not quite',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: ink,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    InkWell(
                      key: const ValueKey('reading-fit-skip'),
                      borderRadius: BorderRadius.circular(11),
                      onTap: () => widget.onReview!((
                        status: MoodReviewStatus.skipped,
                        correctedMood: null,
                      )),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 9,
                        ),
                        child: Text(
                          'Skip',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: soft,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ] else ...[
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'How did you feel then?',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: ink,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _pickingCorrection = false),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      'Cancel',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: soft,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final word in orderedMoods)
                    InkWell(
                      key: ValueKey('reading-mood-${word.toLowerCase()}'),
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        setState(() => _pickingCorrection = false);
                        widget.onReview!((
                          status: MoodReviewStatus.corrected,
                          correctedMood: word,
                        ));
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: calibration?.preferredMood == word
                              ? const Color(0xFFEDF7F2)
                              : Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: calibration?.preferredMood == word
                                ? const Color(0x663F9A7C)
                                : const Color(0x52C7A977),
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x0D78501E),
                              blurRadius: 4,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                        child: Text(
                          Moods.display(word),
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: ink,
                          ),
                        ),
                      ),
                    ),
                  InkWell(
                    key: const ValueKey('reading-fit-none'),
                    borderRadius: BorderRadius.circular(12),
                    onTap: () {
                      setState(() => _pickingCorrection = false);
                      widget.onReview!((
                        status: MoodReviewStatus.noneFits,
                        correctedMood: null,
                      ));
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF6EFE0),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0x38C7A977)),
                      ),
                      child: const Text(
                        'None fits',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: soft,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _Disclosure extends StatefulWidget {
  const _Disclosure({
    super.key,
    required this.toggle,
    required this.title,
    required this.colors,
    required this.children,
    this.warning,
  });
  final String toggle;
  final String title;
  final String? warning;
  final SolaceColors colors;
  final List<Widget> children;

  @override
  State<_Disclosure> createState() => _DisclosureState();
}

class _DisclosureState extends State<_Disclosure> {
  bool open = false;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: open,
          child: InkWell(
            key: ValueKey(widget.toggle),
            onTap: () => setState(() => open = !open),
            borderRadius: BorderRadius.circular(12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            style: TextStyle(
                              color: widget.colors.ink,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (widget.warning != null) ...[
                            const SizedBox(height: 3),
                            Text(
                              widget.warning!,
                              key: const ValueKey('feelings-warning'),
                              style: TextStyle(
                                color: widget.colors.mutedInk,
                                height: 1.4,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    AnimatedRotation(
                      turns: open ? .5 : 0,
                      duration: duration,
                      child: Icon(
                        Icons.expand_more_rounded,
                        color: widget.colors.ink,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: duration,
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: open ? widget.children : const <Widget>[],
          ),
        ),
      ],
    );
  }
}

/// Compact disclosure used in the chat popover.
class FeelingsSection extends StatefulWidget {
  const FeelingsSection({
    required this.classes,
    required this.fromVoice,
    super.key,
  });

  final Map<String, double> classes;
  final bool fromVoice;

  @override
  State<FeelingsSection> createState() => _FeelingsSectionState();
}

class _FeelingsSectionState extends State<FeelingsSection> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final entries = widget.classes.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    const soft = Color(0xFF8A7A61);
    final warning = widget.fromVoice
        ? 'A rough guess. Spread across feelings is normal.'
        : 'From words alone, these are very unreliable and can be plain wrong.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          key: const ValueKey('feelings-toggle'),
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _open = !_open),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _open
                        ? 'Closest feelings'
                        : widget.fromVoice
                        ? 'Show closest feelings (a rough guess)'
                        : 'Show specific feelings anyway (unreliable)',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF3A3125),
                    ),
                  ),
                ),
                Icon(
                  _open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  size: 20,
                  color: soft,
                ),
              ],
            ),
          ),
        ),
        if (!_open && !widget.fromVoice)
          const Text(
            'Unreliable from words alone, so hidden until you ask.',
            key: ValueKey('feelings-withheld'),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: soft,
              height: 1.4,
            ),
          ),
        if (_open) ...[
          const SizedBox(height: 6),
          Text(
            warning,
            key: const ValueKey('feelings-warning'),
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Color(0xFFB4651F),
              height: 1.4,
            ),
          ),
          const SizedBox(height: 8),
          for (final e in entries.take(4))
            _Bar(label: EmotionReadingCard._plain(e.key), value: e.value),
        ],
      ],
    );
  }
}

class _Split extends StatelessWidget {
  const _Split({
    required this.keyName,
    this.palette,
    required this.title,
    required this.parts,
  });

  final SolaceColors? palette;
  final String keyName;
  final String title;
  final List<(String, double, Color)> parts;

  Widget summary(SolaceColors colors) {
    final sorted = [...parts]..sort((a, b) => b.$2.compareTo(a.$2));
    final top = sorted.first;
    final label = top.$2 == sorted[1].$2
        ? 'Mixed'
        : title == 'Tone' && top.$2 > .5
        ? 'Mostly ${top.$1.toLowerCase()}'
        : top.$1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 58,
          height: 32,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colors.amber.withValues(alpha: .45),
                ),
              ),
              Icon(
                title == 'Tone'
                    ? Icons.waves_rounded
                    : Icons.monitor_heart_outlined,
                size: 30,
                color: colors.bannerInk,
              ),
            ],
          ),
        ),
        const SizedBox(height: 5),
        Text(title, style: TextStyle(color: colors.mutedInk, fontSize: 14)),
        Text(
          label,
          style: TextStyle(
            color: colors.ink,
            fontWeight: FontWeight.w800,
            fontSize: 18,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = parts.fold<double>(0, (a, p) => a + p.$2);
    return Column(
      key: ValueKey(keyName),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            color: palette?.ink ?? const Color(0xFF3A3125),
          ),
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Row(
            children: [
              for (final p in parts)
                if (p.$2 > 0.001)
                  Expanded(
                    flex: (p.$2 / (total == 0 ? 1 : total) * 1000)
                        .round()
                        .clamp(1, 1000),
                    child: Container(height: 10, color: p.$3),
                  ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 14,
          children: [
            for (final p in parts)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: p.$3,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '${p.$1} ${(p.$2 * 100).round()}%',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: palette?.mutedInk ?? const Color(0xFF8A7A61),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ],
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.label, required this.value});

  final String label;
  final double value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        children: [
          SizedBox(
            width: 82,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF3A3125),
              ),
            ),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: LinearProgressIndicator(
                value: value.clamp(0.0, 1.0),
                minHeight: 9,
                backgroundColor: const Color(0xFFF3EBDA),
                color: const Color(0xFFFFB534),
              ),
            ),
          ),
          SizedBox(
            width: 40,
            child: Text(
              '${(value * 100).round()}%',
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: Color(0xFF8A7A61),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shown when an entry has no model reading: local models were unavailable, the emotion model was off, or the
/// person had not agreed. Says so plainly instead of showing a made-up reading.
class NoReadingCard extends StatelessWidget {
  const NoReadingCard({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('no-reading'),
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFDF6),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFFF2ECDD)),
      ),
      child: const Text(
        'Saved as written. For a reading, check your on-device models and consent in Permissions & privacy.',
        style: TextStyle(
          fontSize: 13.5,
          height: 1.5,
          fontWeight: FontWeight.w600,
          color: Color(0xFF8A7A61),
        ),
      ),
    );
  }
}
