import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/emotion_result.dart';
import 'package:solace_mobile/features/journal/emotion_reading_card.dart';
import 'package:solace_mobile/services/journal_analysis_client.dart';

Map<String, dynamic> journalEmotion({bool withFace = true}) => {
  'pattern': 'ATV',
  'mood': 'low or tired',
  'tier': 'clear',
  'model_version': 'v9',
  'estimate': {
    'lv': {'negative': 0.6, 'neutral': 0.3, 'positive': 0.1},
    'la': {'low': 0.5, 'mid': 0.3, 'high': 0.2},
    'l7': {'sad': 0.5, 'neutral': 0.3, 'angry': 0.2},
  },
  if (withFace)
    'face': {
      'lv': {'negative': 0.7, 'neutral': 0.2, 'positive': 0.1},
      'la': {'low': 0.6, 'mid': 0.3, 'high': 0.1},
      'l7': {'sad': 0.6, 'neutral': 0.3, 'happy': 0.1},
    },
};

void main() {
  test('toResults reads the face block of a journal reading', () {
    final analysis = JournalAnalysis.fromJson({
      'transcript': 'a quiet day',
      'emotion': journalEmotion(),
    });
    final result = analysis.toResults(sessionId: 's1').single;

    expect(result.faceClasses, {'sad': 0.6, 'neutral': 0.3, 'happy': 0.1});
    expect(result.faceValenceProbs, {'negative': 0.7, 'neutral': 0.2, 'positive': 0.1});
    expect(result.faceArousalProbs, {'low': 0.6, 'mid': 0.3, 'high': 0.1});
    expect(result.faceMood, 'tired or low', reason: 'worked out from the face numbers when the server sent no word');
    // The voice-and-words reading itself is unchanged.
    expect(result.classes, {'sad': 0.5, 'neutral': 0.3, 'angry': 0.2});
    expect(result.mood, 'low or tired');
  });

  test('a reading without the camera has no face at all', () {
    final result = JournalAnalysis.fromJson({
      'transcript': 'typed',
      'emotion': journalEmotion(withFace: false),
    }).toResults(sessionId: 's1').single;
    expect(result.faceClasses, isNull);
    expect(result.faceValenceProbs, isNull);
    expect(result.faceMood, isNull);
  });

  test('the face fields survive a save and a load', () {
    final result = JournalAnalysis.fromJson({
      'transcript': 'x',
      'emotion': journalEmotion(),
    }).toResults(sessionId: 's1').single;
    final again = EmotionResult.fromMap(result.toMap());
    expect(again.faceValenceProbs, result.faceValenceProbs);
    expect(again.faceArousalProbs, result.faceArousalProbs);
    expect(again.faceMood, result.faceMood);
  });

  testWidgets('the reading card shows a visible Face row with the caveat', (tester) async {
    final result = JournalAnalysis.fromJson({
      'transcript': 'x',
      'emotion': journalEmotion(),
    }).toResults(sessionId: 's1').single;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [EmotionReadingCard(reading: result)],
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('face-row')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('face-row-word'))).data, 'Low');
    expect(find.byKey(const ValueKey('reading-face-caveat')), findsOneWidget);
  });

  testWidgets('the reading card has no Face row without a face', (tester) async {
    final result = JournalAnalysis.fromJson({
      'transcript': 'x',
      'emotion': journalEmotion(withFace: false),
    }).toResults(sessionId: 's1').single;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(children: [EmotionReadingCard(reading: result)]),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('face-row')), findsNothing);
  });
}
