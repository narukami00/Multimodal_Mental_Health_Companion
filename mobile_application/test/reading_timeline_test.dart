import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/reading_timeline.dart';
import 'package:solace_mobile/core/models/emotion_result.dart';
import 'package:solace_mobile/features/journal/reading_timeline_view.dart';

EmotionResult _reading({
  List<ReadingPart>? parts,
  List<FaceMoment>? faceMoments,
  int? recordedSeconds = 24,
}) {
  return EmotionResult(
    sessionId: 's1',
    modality: EmotionModality.voice,
    valence: 0.1,
    arousal: 0.2,
    classes: const {'neutral': 0.5, 'calm': 0.5},
    modelVersion: 'test',
    timestamp: DateTime(2026, 12, 2, 12),
    parts: parts,
    faceMoments: faceMoments,
    recordedSeconds: recordedSeconds,
  );
}

void main() {
  group('ReadingPart and FaceMoment', () {
    test('ReadingPart serializes and maps internal moods', () {
      const p = ReadingPart(
        index: 0,
        mood: 'upbeat',
        valence: 0.5,
        arousal: 0.4,
        words: 3,
      );
      expect(p.internalMood, 'Bright');
      final decoded = ReadingPart.fromMap(p.toMap())!;
      expect(decoded.index, 0);
      expect(decoded.mood, 'upbeat');
      expect(decoded.valence, 0.5);
      expect(decoded.arousal, 0.4);
      expect(decoded.words, 3);
      expect(
        const ReadingPart(index: 1, mood: 'calm').internalMood,
        'Steady',
      );
      expect(
        const ReadingPart(index: 2, mood: 'tense').internalMood,
        'Wobbly',
      );
      expect(
        const ReadingPart(index: 3, mood: 'low').internalMood,
        'Tender',
      );
      expect(
        const ReadingPart(index: 4, mood: 'neutral').internalMood,
        'Quiet',
      );
    });

    test('ReadingPart.listFrom sorts and requires at least two parts', () {
      expect(ReadingPart.listFrom([{'index': 0, 'mood': 'calm'}]), isNull);
      final list = ReadingPart.listFrom([
        {'index': 1, 'mood': 'tense', 'n_words': 2},
        {'index': 0, 'mood': 'calm', 'n_words': 3},
      ])!;
      expect(list.map((p) => p.index), [0, 1]);
      expect(list.first.words, 3);
    });

    test('FaceMoment round-trips and sorts by second', () {
      final list = FaceMoment.listFrom([
        const FaceMoment(second: 8, mood: 'tense or upset', light: -0.4).toMap(),
        const FaceMoment(second: 2, mood: 'calm or content', light: 0.5).toMap(),
      ])!;
      expect(list.map((m) => m.second), [2, 8]);
      expect(FaceMoment.listFrom(const []), isNull);
    });

    test('wordsByPart splits matching transcripts and rejects mismatches', () {
      const parts = [
        ReadingPart(index: 0, words: 2),
        ReadingPart(index: 1, words: 3),
      ];
      expect(
        wordsByPart('first two words come next', parts),
        ['first two', 'words come next'],
      );
      expect(wordsByPart('  ', parts), isNull);
      expect(wordsByPart('only three words', parts), isNull);
      expect(
        wordsByPart('a b', const [ReadingPart(index: 0), ReadingPart(index: 1)]),
        isNull,
      );
    });
  });

  group('ReadingTimelineView', () {
    test('shows only when 2+ parts or 2+ face moments exist', () {
      expect(ReadingTimelineView.shows(_reading()), isFalse);
      expect(
        ReadingTimelineView.shows(_reading(parts: const [ReadingPart(index: 0)])),
        isFalse,
      );
      expect(
        ReadingTimelineView.shows(
          _reading(faceMoments: const [FaceMoment(second: 2)]),
        ),
        isFalse,
      );
      expect(
        ReadingTimelineView.shows(
          _reading(
            parts: const [ReadingPart(index: 0), ReadingPart(index: 1)],
          ),
        ),
        isTrue,
      );
      expect(
        ReadingTimelineView.shows(
          _reading(
            faceMoments: const [FaceMoment(second: 2), FaceMoment(second: 6)],
          ),
        ),
        isTrue,
      );
    });

    testWidgets('renders voice and face tracks and toggles tapped part detail', (
      tester,
    ) async {
      final reading = _reading(
        parts: const [
          ReadingPart(index: 0, mood: 'calm', words: 3),
          ReadingPart(index: 1, mood: 'tense', words: 3),
        ],
        faceMoments: const [
          FaceMoment(second: 2, mood: 'calm or content', light: 0.4),
          FaceMoment(second: 14, mood: 'tense or upset', light: -0.5),
        ],
        recordedSeconds: 24,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: ReadingTimelineView(
                  reading: reading,
                  transcript: 'feeling steady early getting worried now',
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('reading-timeline')), findsOneWidget);
      expect(find.byKey(const ValueKey('timeline-voice')), findsOneWidget);
      expect(find.byKey(const ValueKey('timeline-face')), findsOneWidget);
      final summaryText = tester
          .widget<Text>(find.byKey(const ValueKey('timeline-summary')))
          .data!;
      expect(summaryText, contains('Voice:'));
      expect(summaryText, contains('Face:'));
      expect(find.byKey(const ValueKey('timeline-detail')), findsNothing);

      final voiceBar = find.descendant(
        of: find.byKey(const ValueKey('timeline-voice')),
        matching: find.byType(GestureDetector),
      );
      final leftTap = tester.getTopLeft(voiceBar) + const Offset(20, 8);
      await tester.tapAt(leftTap);
      await tester.pump();

      expect(find.byKey(const ValueKey('timeline-detail')), findsOneWidget);
      expect(find.text('"feeling steady early"'), findsOneWidget);

      await tester.tapAt(leftTap);
      await tester.pump();
      expect(find.byKey(const ValueKey('timeline-detail')), findsNothing);
    });

    testWidgets('supports face-only timeline when parts are absent', (
      tester,
    ) async {
      final reading = _reading(
        faceMoments: const [
          FaceMoment(second: 2, mood: 'calm or content', light: 0.4),
          FaceMoment(second: 6, mood: 'tired or low', light: -0.4),
        ],
        recordedSeconds: 10,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: ReadingTimelineView(reading: reading),
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('timeline-voice')), findsNothing);
      expect(find.byKey(const ValueKey('timeline-face')), findsOneWidget);

      final faceBar = find.descendant(
        of: find.byKey(const ValueKey('timeline-face')),
        matching: find.byType(GestureDetector),
      );
      await tester.tapAt(tester.getTopLeft(faceBar) + const Offset(15, 8));
      await tester.pump();
      expect(find.byKey(const ValueKey('timeline-detail')), findsOneWidget);
    });
  });
}
