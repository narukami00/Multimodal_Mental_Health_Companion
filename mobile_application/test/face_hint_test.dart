import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/face_now.dart';
import 'package:solace_mobile/features/camera/face_hint.dart';

FaceNow tired() => FaceNow.fromJson({
  'lv': {'negative': 0.7, 'neutral': 0.2, 'positive': 0.1},
  'la': {'low': 0.6, 'mid': 0.3, 'high': 0.1},
  'l7': {'neutral': 0.4, 'sad': 0.5, 'happy': 0.1},
  'mood': 'tired or low',
  'usable_frames': 3,
})!;

FaceNow upbeat() => FaceNow.fromJson({
  'lv': {'negative': 0.05, 'neutral': 0.15, 'positive': 0.8},
  'la': {'low': 0.1, 'mid': 0.2, 'high': 0.7},
  'l7': {'happy': 0.8, 'neutral': 0.2},
  'mood': 'excited or upbeat',
})!;

Future<void> pumpHint(
  WidgetTester tester, {
  required FaceNow? face,
  bool consented = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: FaceHint(face: face, consented: consented),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('FaceNow', () {
    test('reads the server shape and maps the mood to the app vocabulary', () {
      final face = tired();
      expect(face.mood, 'tired or low');
      expect(face.internalMood, 'Tender');
      expect(face.word, 'Low');
      expect(face.hintText, 'Face: a bit tired?');
      expect(face.usableFrames, 3);
      expect(upbeat().internalMood, 'Bright');
    });

    test('works out a missing mood from the valence and arousal', () {
      final face = FaceNow.fromJson({
        'lv': {'negative': 0.8, 'neutral': 0.1, 'positive': 0.1},
        'la': {'low': 0.2, 'mid': 0.2, 'high': 0.6},
      })!;
      expect(face.mood, 'tense or upset');
      expect(face.internalMood, 'Wobbly');
    });

    test('falls back to the top face class when there are no valence numbers', () {
      final face = FaceNow.fromParts(classes: const {'sad': 0.6, 'neutral': 0.4});
      expect(face.mood, 'tired or low');
      expect(face.word, 'Low');
    });

    test('is null without numbers', () {
      expect(FaceNow.fromJson(null), isNull);
      expect(FaceNow.fromJson({'usable_frames': 0}), isNull);
    });

    test('the heavy, even, light bar sums to one', () {
      final parts = tired().heavyEvenLight;
      expect(parts.reduce((a, b) => a + b), closeTo(1, 1e-9));
      expect(parts.first, closeTo(0.7, 1e-9));
    });
  });

  group('FaceHint', () {
    testWidgets('is never shown without face consent', (tester) async {
      await pumpHint(tester, face: tired(), consented: false);
      expect(find.byKey(const ValueKey('face-hint')), findsNothing);
      expect(find.textContaining('Face:'), findsNothing);
    });

    testWidgets('shows a hedged mood line with the colour dot and bar', (tester) async {
      await pumpHint(tester, face: tired());
      expect(find.text('Face: a bit tired?'), findsOneWidget);
      expect(find.byType(FaceBar), findsOneWidget);
    });

    testWidgets('shows nothing before the first reading', (tester) async {
      await pumpHint(tester, face: null);
      expect(find.byKey(const ValueKey('face-hint')), findsNothing);
    });

    testWidgets('a tap hides it for the rest of the session', (tester) async {
      await pumpHint(tester, face: tired());
      await tester.tap(find.byKey(const ValueKey('face-hint')));
      await tester.pump();
      expect(find.byKey(const ValueKey('face-hint')), findsNothing);
    });

    testWidgets('fades out when no new reading arrives for about six seconds', (tester) async {
      await pumpHint(tester, face: tired());
      AnimatedOpacity fade() => tester.widget<AnimatedOpacity>(
        find.byKey(const ValueKey('face-hint-fade')),
      );
      expect(fade().opacity, 1);

      await tester.pump(const Duration(seconds: 5));
      expect(fade().opacity, 1);

      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 500));
      expect(fade().opacity, 0);
    });

    testWidgets('a new reading brings it back and changes the words', (tester) async {
      final first = tired();
      await pumpHint(tester, face: first);
      await tester.pump(const Duration(seconds: 7));
      expect(tester.widget<AnimatedOpacity>(find.byKey(const ValueKey('face-hint-fade'))).opacity, 0);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(child: FaceHint(face: upbeat(), consented: true)),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Face: looks upbeat?'), findsOneWidget);
      expect(tester.widget<AnimatedOpacity>(find.byKey(const ValueKey('face-hint-fade'))).opacity, 1);
    });
  });

  testWidgets('the result row shows the mood word and bar', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: FaceMoodRow(face: tired()))),
    );
    expect(find.byKey(const ValueKey('face-row')), findsOneWidget);
    expect(find.text('Low'), findsOneWidget);
    expect(find.text('Face'), findsOneWidget);
  });
}
