import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/emotion_result.dart';
import 'package:solace_mobile/core/models/reading_timeline.dart';
import 'package:solace_mobile/features/journal/emotion_reading_card.dart';
import 'package:solace_mobile/services/companion_auth.dart';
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

  test('toResults keeps timeline parts, faceMoments, and recordedSeconds across save/load', () {
    final analysis = JournalAnalysis.fromJson({
      'transcript': 'first half second half',
      'duration_s': 24.4,
      'emotion': {
        ...journalEmotion(),
        'windows': [
          {
            'index': 0,
            'mood': 'calm',
            'valence': 0.3,
            'arousal': -0.2,
            'speech_ratio': 0.8,
            'n_words': 2,
          },
          {
            'index': 1,
            'mood': 'tense',
            'valence': -0.4,
            'arousal': 0.5,
            'speech_ratio': 0.9,
            'n_words': 2,
          },
        ],
      },
    });
    final moments = [
      const FaceMoment(second: 2, mood: 'calm or content', light: 0.4),
      const FaceMoment(second: 14, mood: 'tense or upset', light: -0.5),
    ];
    final result = analysis.toResults(sessionId: 's1', faceMoments: moments).single;
    expect(result.recordedSeconds, 24);
    expect(result.parts?.length, 2);
    expect(result.parts?.first.words, 2);
    expect(result.faceMoments?.length, 2);

    final roundTrip = EmotionResult.fromMap(result.toMap());
    expect(roundTrip.recordedSeconds, 24);
    expect(roundTrip.parts?.map((p) => p.mood), ['calm', 'tense']);
    expect(roundTrip.faceMoments?.map((m) => m.second), [2, 14]);
  });

  test('JournalAnalysisClient.readFaceVector and analyzeAudio(faceRead: true) send proper headers', () async {
    final requests = <({String path, Map<String, String> query, Map<String, String> headers, int bytes})>[];
    var faceConsent = true;
    final client = JournalAnalysisClient(
      transport: ({required method, required uri, required headers, required body, required timeout}) async {
        if (uri.path == '/v1/sessions') {
          return (
            status: 200,
            body: jsonEncode({
              'session_id': 'issued-fr',
              'expires_at': DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000,
            }),
          );
        }
        requests.add((
          path: uri.path,
          query: uri.queryParameters,
          headers: headers,
          bytes: body.length,
        ));
        if (uri.path == '/v1/journal/face_read') {
          return (
            status: 200,
            body: jsonEncode({
              'face_now': {
                'lv': {'negative': 0.1, 'neutral': 0.2, 'positive': 0.7},
                'la': {'low': 0.1, 'mid': 0.2, 'high': 0.7},
                'l7': {'happy': 0.7},
                'mood': 'excited or upbeat',
              },
            }),
          );
        }
        return (
          status: 200,
          body: jsonEncode({'transcript': 'ok', 'safety': null, 'emotion': journalEmotion()}),
        );
      },
      tokenProvider: ({required forceRefresh}) async => 'tok',
      transportPolicy: CompanionTransportPolicy(trustedPrivateHosts: {'x'}),
      userId: () => 'u1',
      baseUri: () async => Uri.parse('http://x:8000'),
      emotionConsentGranted: () => true,
      faceConsentGranted: () => faceConsent,
    );

    final vec = Float32List(1400);
    final hint = await client.readFaceVector('local-1', vec);
    expect(hint, isNotNull);
    expect(hint!.mood, 'excited or upbeat');
    expect(requests.last.path, '/v1/journal/face_read');
    expect(requests.last.bytes, 5600);
    expect(requests.last.headers['X-Solace-Consent-Face'], '1');

    // Wrong vector size or revoked consent makes no HTTP call.
    expect(await client.readFaceVector('local-1', Float32List(10)), isNull);
    faceConsent = false;
    expect(await client.readFaceVector('local-1', vec), isNull);
    expect(requests.length, 1);

    faceConsent = true;
    await client.analyzeAudio('local-1', Uint8List.fromList([1, 2, 3, 4]), face: false, faceRead: true);
    expect(requests.last.path, '/v1/journal/audio');
    expect(requests.last.query['face'], '0');
    expect(requests.last.headers['X-Solace-Consent-Face'], '1');
  });

  test('JournalAnalysisClient fails closed when constructed without consent callbacks', () async {
    var networkCalls = 0;
    final unconsented = JournalAnalysisClient(
      transport: ({required method, required uri, required headers, required body, required timeout}) async {
        networkCalls++;
        return (status: 200, body: '{}');
      },
      tokenProvider: ({required forceRefresh}) async => 'tok',
      transportPolicy: CompanionTransportPolicy(trustedPrivateHosts: {'x'}),
      userId: () => 'u1',
      baseUri: () async => Uri.parse('http://x:8000'),
    );

    expect(await unconsented.analyzeText('s1', 'hello'), isNull);
    expect(await unconsented.analyzeAudio('s1', Uint8List(32000), face: true), isNull);
    expect(await unconsented.readFrame('s1', Uint8List(200)), isNull);
    expect(await unconsented.sendFaceFeatures('s1', Float32List(1400)), isFalse);
    expect(await unconsented.readFaceVector('s1', Float32List(1400)), isNull);
    expect(await unconsented.playgroundFrame(Uint8List(200)), isNull);
    expect(networkCalls, 0);
  });
}
