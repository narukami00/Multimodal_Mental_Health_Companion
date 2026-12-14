import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/constants/moods.dart';
import 'package:solace_mobile/core/models/emotion_result.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/core/models/session_record.dart';
import 'package:solace_mobile/features/journal/emotion_reading_card.dart';
import 'package:solace_mobile/services/journal_analysis_client.dart';

EmotionResult reading({String? mood = 'low or tired', String? tier = 'clear', String pattern = 'AT'}) => EmotionResult(
      sessionId: 's',
      modality: EmotionModality.voice,
      timestamp: DateTime(2026, 10, 12),
      modelVersion: 'test',
      valence: -0.6,
      arousal: -0.4,
      classes: const {'neutral': 0.2, 'happy': 0.05, 'sad': 0.45, 'angry': 0.1, 'fear': 0.1, 'disgust': 0.05, 'surprise': 0.05},
      valenceProbs: const {'negative': 0.7, 'neutral': 0.2, 'positive': 0.1},
      arousalProbs: const {'low': 0.6, 'mid': 0.3, 'high': 0.1},
      mood: mood,
      tier: tier,
      pattern: pattern,
    );

SessionRecord entry({List<EmotionResult> results = const [], String? mood}) => SessionRecord(
      id: '1',
      createdAt: DateTime(2026, 10, 12, 9),
      mode: CaptureMode.voice,
      text: 'words',
      mood: mood,
      emotionResults: results,
    );

void main() {
  group('the reading card', () {
    Future<void> toggle(WidgetTester tester, String label) async {
      final control = find.byKey(ValueKey(label));
      await tester.ensureVisible(control);
      await tester.tap(control);
      await tester.pumpAndSettle();
    }

    for (final pattern in ['AT', 'T']) {
      testWidgets('two closed disclosures guard estimates for $pattern', (tester) async {
        await tester.pumpWidget(MaterialApp(home: Scaffold(
          body: SingleChildScrollView(child: EmotionReadingCard(
            reading: reading(pattern: pattern), diary: true, onReview: (_) {},
          )),
        )));
        expect(find.text('How it came across'), findsOneWidget);
        expect(find.text('Estimated from ${EmotionReadingCard.basedOn(pattern)}.'), findsOneWidget);
        expect(find.text('Mostly heavy'), findsOneWidget);
        expect(find.text('Low'), findsOneWidget);
        expect(find.text('Does this fit?'), findsOneWidget);
        expect(find.text('Heavy 70%'), findsNothing);
        expect(find.text('Closest feelings'), findsNothing);
        expect(find.text('Sad'), findsNothing);

        await toggle(tester, 'estimates-toggle');
        expect(find.text('Heavy 70%'), findsOneWidget);
        expect(find.text('Even 20%'), findsOneWidget);
        expect(find.text('Low 60%'), findsOneWidget);
        expect(find.text('Heavy or light'), findsNothing);
        expect(find.text('Closest feelings'), findsOneWidget);
        expect(find.textContaining(pattern == 'T' ? 'especially unreliable' : 'may be inaccurate'), findsOneWidget);
        expect(find.text('Sad'), findsNothing);
        expect(find.text('45%'), findsNothing);

        await toggle(tester, 'feelings-toggle');
        expect(find.text('Sad'), findsOneWidget);
        expect(find.text('45%'), findsOneWidget);
        await toggle(tester, 'feelings-toggle');
        expect(find.text('Sad'), findsNothing);
        expect(find.text('Low 60%'), findsOneWidget);
        await toggle(tester, 'feelings-toggle');
        await toggle(tester, 'estimates-toggle');
        expect(find.text('Low 60%'), findsNothing);
        await toggle(tester, 'estimates-toggle');
        expect(find.text('Closest feelings'), findsOneWidget);
        expect(find.text('Sad'), findsNothing);
      });
    }

    testWidgets('partial readings omit unavailable estimates and empty controls', (tester) async {
      Future<void> show(Map<String, double>? tone) async {
        await tester.pumpWidget(MaterialApp(home: Scaffold(
          body: SingleChildScrollView(child: EmotionReadingCard(
            reading: EmotionResult(sessionId: 's', timestamp: DateTime(2026),
              modality: EmotionModality.text, modelVersion: 'test',
              valenceProbs: tone, pattern: 'T'),
          )),
        )));
      }
      await show(null);
      expect(find.text('View estimates'), findsNothing);
      await show({'positive': .5, 'negative': .5});
      expect(find.text('Mixed'), findsOneWidget);
      await toggle(tester, 'estimates-toggle');
      expect(find.text('Light 50%'), findsOneWidget);
      expect(find.text('Energy'), findsNothing);
      expect(find.text('Closest feelings'), findsNothing);
    });

    test('an unsure reading says nothing strong stood out; a hint says might', () {
      expect(EmotionReadingCard.headline(reading(mood: null, tier: null)), 'Nothing strong stood out: mostly even');
      expect(EmotionReadingCard.headline(reading(tier: 'hint')), 'This entry might have sounded a bit low or tired');
      expect(EmotionReadingCard.headline(reading(pattern: 'T')), 'This entry read as a bit low or tired');
    });

    test('names the signals that were used', () {
      expect(EmotionReadingCard.basedOn('ATV'), 'your voice, your words and your face');
      expect(EmotionReadingCard.basedOn('T'), 'your words');
    });
  });

  group('mood derived from user report and model', () {
    test('explicit user report takes precedence; unsure model reading preserves abstention', () {
      expect(entry(results: [reading(mood: 'tense or upset')], mood: 'bright').effectiveMood, 'Bright');
      expect(entry(results: [reading(mood: null, tier: null)], mood: 'bright').effectiveMood, 'Bright');
      expect(entry(results: [reading(mood: null, tier: null)]).effectiveMood, isNull);
      expect(entry(results: [reading(mood: 'low or tired')]).effectiveMood, 'Tender');
      expect(entry(mood: 'tender').effectiveMood, 'Tender'); // older entry: unchanged, still counted by insights
      expect(entry().effectiveMood, isNull);
    });

    test('correction and none-fits override model and survive reanalysis; old acceptance does not transfer', () {
      final firstReading = reading(mood: 'low or tired');
      final newerReading = EmotionResult(
        sessionId: 's',
        modality: EmotionModality.text,
        origin: EmotionOrigin.journal,
        timestamp: DateTime(2026, 4, 21, 10),
        modelVersion: 'demo-v1',
        confidence: 0.72,
        classes: const {'happy': 0.7, 'neutral': 0.3},
        mood: 'upbeat',
        tier: 'clear',
        pattern: 'T',
      );
      final corrected = entry(results: [firstReading], mood: 'quiet').copyWith(
        moodReview: MoodReview.fromReading(
          firstReading,
          status: MoodReviewStatus.corrected,
          correctedMood: 'Bright',
        ),
      );
      expect(corrected.effectiveMood, 'Bright');
      expect(corrected.moodProvenance, MoodProvenance.userCorrected);
      final reanalyzedCorrected = corrected.copyWith(emotionResults: [newerReading]);
      expect(reanalyzedCorrected.effectiveMood, 'Bright');
      expect(reanalyzedCorrected.moodProvenance, MoodProvenance.userCorrected);

      final noneFits = entry(results: [firstReading]).copyWith(
        moodReview: MoodReview.fromReading(firstReading, status: MoodReviewStatus.noneFits),
      );
      expect(noneFits.effectiveMood, isNull);
      expect(noneFits.moodProvenance, MoodProvenance.noneFits);

      final accepted = entry(results: [firstReading]).copyWith(
        moodReview: MoodReview.fromReading(firstReading, status: MoodReviewStatus.accepted),
      );
      expect(accepted.isCurrentReadingReviewed, isTrue);
      expect(accepted.moodProvenance, MoodProvenance.userConfirmedModel);
      final reanalyzedAccepted = accepted.copyWith(emotionResults: [newerReading]);
      expect(reanalyzedAccepted.isCurrentReadingReviewed, isFalse);
      expect(reanalyzedAccepted.moodProvenance, MoodProvenance.modelEstimate);
    });

    test('an entry whose result has no full reading (the old mock) counts as unread', () {
      final legacy = EmotionResult(sessionId: 's', modality: EmotionModality.text, timestamp: DateTime(2026), modelVersion: 'mock-v1', labels: const [EmotionLabel(label: 'steady', score: 0.68)]);
      expect(entry(results: [legacy]).reading, isNull);
    });

    test('people see plain words, never the internal ones', () {
      expect({for (final m in Moods.values) m: Moods.display(m)}, {'Steady': 'Calm', 'Bright': 'Upbeat', 'Tender': 'Low', 'Wobbly': 'Tense', 'Quiet': 'Even'});
    });

    test('an old entry is stored and read back unchanged, a new one keeps its full reading', () {
      final round = SessionRecord.fromMap(
        entry(results: [reading()], mood: 'quiet')
            .copyWith(
              moodReview: MoodReview.fromReading(
                reading(),
                status: MoodReviewStatus.corrected,
                correctedMood: 'Bright',
              ),
            )
            .toMap(),
      );
      expect(round.reading?.classes?['sad'], 0.45);
      expect(round.reading?.mood, 'low or tired');
      expect(round.mood, 'quiet');
      expect(round.moodReview?.status, MoodReviewStatus.corrected);
      expect(round.moodReview?.mood, 'Bright');
      expect(round.effectiveMood, 'Bright');
      final old = SessionRecord.fromMap({'id': 'x', 'createdAt': '2026-01-01T00:00:00', 'mode': 'text', 'text': 'hi', 'mood': 'steady', 'emotionResults': []});
      expect(old.effectiveMood, 'Steady');

      final oldNeutral = entry(
        results: [
          EmotionResult(
            sessionId: 's',
            modality: EmotionModality.voice,
            timestamp: DateTime(2026, 10, 12),
            modelVersion: 'test',
            classes: const {'neutral': 0.58, 'happy': 0.2, 'sad': 0.22},
            valenceProbs: const {'negative': 0.2, 'neutral': 0.58, 'positive': 0.22},
            arousalProbs: const {'low': 0.3, 'mid': 0.5, 'high': 0.2},
            mood: null,
            tier: null,
            pattern: 'AT',
          ),
        ],
      );
      expect(oldNeutral.effectiveMood, 'Quiet');
    });
    testWidgets('reading card offers Does this fit? Yes / Not quite / Skip and None fits', (tester) async {
      ({MoodReviewStatus status, String? correctedMood})? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: EmotionReadingCard(
                reading: reading(),
                provenance: MoodProvenance.modelEstimate,
                onReview: (choice) => picked = choice,
              ),
            ),
          ),
        ),
      );
      expect(find.text('Does this fit?'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('reading-fit-not-quite')));
      await tester.tap(find.byKey(const ValueKey('reading-fit-not-quite')));
      await tester.pump();
      expect(find.text('How did you feel then?'), findsOneWidget);
      expect(find.byKey(const ValueKey('reading-fit-none')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('reading-mood-steady')));
      await tester.tap(find.byKey(const ValueKey('reading-mood-steady')));
      await tester.pump();
      expect(picked?.status, MoodReviewStatus.corrected);
      expect(picked?.correctedMood, 'Steady');
    });
  });

  group('the server answer', () {
    test('becomes a full reading', () {
      final a = JournalAnalysis.fromJson({
        'transcript': ' I feel tired. ',
        'safety': null,
        'duration_s': 4.2,
        'emotion': {
          'pattern': 'ATV',
          'mood': 'low or tired',
          'tier': 'hint',
          'valence': -0.5,
          'arousal': -0.3,
          'model_version': 'emotion-v0',
          'estimate': {
            'l7': {'sad': 0.5, 'neutral': 0.3, 'happy': 0.2},
            'lv': {'negative': 0.6, 'neutral': 0.3, 'positive': 0.1},
            'la': {'low': 0.5, 'mid': 0.3, 'high': 0.2},
          },
        },
      });
      expect(a.transcript, 'I feel tired.');
      final r = a.toResults(sessionId: 'abc').single;
      expect(r.pattern, 'ATV');
      expect(r.modality, EmotionModality.voice);
      expect(r.labels!.first.label, 'sad');
      expect(r.classes!['neutral'], 0.3);
      expect(r.confidence, 0.6);
    });

    test('without a model answer there is no reading (never an invented one)', () {
      expect(const JournalAnalysis(transcript: 'x').toResults(sessionId: 'a'), isEmpty);
      expect(JournalAnalysis.fromJson({'transcript': 'x', 'emotion': {'pattern': 'T'}}).toResults(sessionId: 'a'), isEmpty);
    });
  });
}
