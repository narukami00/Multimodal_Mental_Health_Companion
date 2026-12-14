import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/emotion_result.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/core/models/session_record.dart';
import 'package:solace_mobile/core/theme/solace_palette.dart';
import 'package:solace_mobile/features/journal/journal_landscape.dart';
import 'package:solace_mobile/features/journal/session_detail_page.dart';

void main() {
  test('scene changes on local hour boundaries and wraps at midnight', () {
    const bands = {
      0: JournalScene.deepNight,
      5: JournalScene.dawn,
      7: JournalScene.morning,
      11: JournalScene.midday,
      14: JournalScene.afternoon,
      17: JournalScene.sunset,
      19: JournalScene.evening,
      22: JournalScene.deepNight,
    };
    var previous = JournalScene.deepNight;
    for (final band in bands.entries) {
      final start = DateTime(2026, 12, 13, band.key);
      expect(
        JournalScene.at(start.subtract(const Duration(minutes: 1))),
        previous,
      );
      expect(JournalScene.at(start), band.value);
      expect(JournalScene.at(start.toUtc()), band.value);
      previous = band.value;
    }
  });

  for (final palette in [SolaceColors.warmCream, SolaceColors.softTwilight]) {
    testWidgets(
      'words precede both estimates, twilight ${palette.isTwilight}',
      (tester) async {
        final recorded = DateTime(2026, 12, 13, 1, 15);
        final entry = SessionRecord(
          id: 'entry',
          createdAt: recorded,
          mode: CaptureMode.text,
          text: 'Listening to the birds.',
          emotionResults: [
            EmotionResult(
              sessionId: 'entry',
              modality: EmotionModality.text,
              timestamp: recorded.add(const Duration(hours: 12)),
              modelVersion: 'test',
              origin: EmotionOrigin.journal,
              pattern: 'T',
              classes: const {'neutral': 1.0},
              valenceProbs: const {
                'negative': .08,
                'neutral': .30,
                'positive': .62,
              },
              arousalProbs: const {'low': .56, 'mid': .33, 'high': .11},
            ),
          ],
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: [palette]),
            home: SessionDetailPage(session: entry, onChatAbout: (_) {}),
          ),
        );
        expect(
          tester.widget<JournalLandscape>(find.byType(JournalLandscape)).scene,
          JournalScene.deepNight,
        );
        expect(find.byKey(const ValueKey('mood-split')), findsNothing);
        expect(find.text('Closest feelings'), findsNothing);
        final estimates = find.byKey(const ValueKey('estimates-toggle'));
        await tester.ensureVisible(estimates);
        await tester.pumpAndSettle();
        await tester.tap(estimates);
        await tester.pumpAndSettle();
        expect(find.text('Closest feelings'), findsOneWidget);
        expect(find.text('Neutral'), findsNothing);
        double y(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dy;
        expect(y('journal-words'), lessThan(y('mood-split')));
        expect(y('mood-split'), lessThan(y('energy-split')));
        expect(y('energy-split'), lessThan(y('chat-about-entry')));
        expect(find.text('Light 62%'), findsOneWidget);
        expect(find.text('Low 56%'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('pending video on a narrow screen omits words and chat', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(1.5),
          ),
          child: SessionDetailPage(
            session: SessionRecord(
              id: 'video',
              mode: CaptureMode.video,
              createdAt: DateTime(2026, 12, 13, 18),
              awaitingRecording: true,
            ),
            onChatAbout: (_) {},
          ),
        ),
      ),
    );
    expect(
      tester.widget<JournalLandscape>(find.byType(JournalLandscape)).scene,
      JournalScene.sunset,
    );
    expect(find.byKey(const ValueKey('entry-waiting')), findsOneWidget);
    expect(find.byKey(const ValueKey('journal-words')), findsNothing);
    expect(find.byKey(const ValueKey('chat-about-entry')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
