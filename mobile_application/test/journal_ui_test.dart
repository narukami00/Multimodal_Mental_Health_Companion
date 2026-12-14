import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/session_record.dart';
import 'package:solace_mobile/data/repositories/in_memory_safety_event_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_session_repository.dart';
import 'package:solace_mobile/features/checkin/text_check_in_page.dart';
import 'package:solace_mobile/features/journal/journal_ui.dart';
import 'package:solace_mobile/features/safety/safety_controller.dart';
import 'package:solace_mobile/features/sessions/session_controller.dart';
import 'package:solace_mobile/providers/mock/mock_providers.dart';
import 'package:solace_mobile/providers/safety/keyword_safety_screener.dart';

class _UnavailableStore extends InMemorySessionRepository {
  @override
  Future<void> save(SessionRecord session) async => throw StateError('unavailable');
}

void main() {
  group('encouragement while recording', () {
    test('is warm, changes as the recording goes on, and never hurries the person', () {
      final lines = {
        for (final s in [3, 20, 60, 120, 170]) encouragement(seconds: s, faceTrouble: false),
      };
      expect(lines, hasLength(5));
      for (final line in lines) {
        for (final word in ['hurry', 'quick', 'faster', 'too long', 'must', 'should']) {
          expect(line.toLowerCase(), isNot(contains(word)));
        }
      }
    });

    test('says what is wrong with the picture when the face cannot be seen, and how to fix it', () {
      final line = encouragement(seconds: 30, faceTrouble: true);
      expect(line, contains('face'));
      expect(line, contains('closer'));
    });
  });

  group('sentence starters', () {
    test('lead with the part of the day, and are always a handful', () {
      expect(sentenceStarters(8).first, 'Today I hope…');
      expect(sentenceStarters(14).first, 'So far today…');
      expect(sentenceStarters(21).first, 'Today, I…');
      expect(sentenceStarters(8), hasLength(6));
    });
  });

  group('the text page', () {
    Future<void> open(WidgetTester tester, {InMemorySessionRepository? store, Size size = const Size(1080, 2400)}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 3.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final sessions = SessionController(repository: store ?? InMemorySessionRepository(), emotionAnalyzer: const MockEmotionAnalyzer());
      await tester.pumpWidget(
        MaterialApp(
          home: TextCheckInPage(
            sessionController: sessions,
            safetyController: SafetyController(screener: const KeywordSafetyScreener(), repository: InMemorySafetyEventRepository()),
          ),
        ),
      );
      await tester.pump();
    }

    String field(WidgetTester tester) => tester.widget<TextField>(find.byType(TextField)).controller!.text;

    testWidgets('a failed save leaves words editable and reports the failure', (tester) async {
      await open(tester, store: _UnavailableStore());
      await tester.enterText(find.byType(TextField), 'On the way home');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('text-check-in-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not confirm the save'), findsOneWidget);
      expect(field(tester), 'On the way home');
      expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isFalse);
    });

    testWidgets('a sentence starter begins the entry', (tester) async {
      await open(tester);
      expect(field(tester), isEmpty);

      expect(find.text('Right now I feel…'),findsNothing);
      await tester.tap(find.text('Add a starter'));
      await tester.pumpAndSettle();
      final starter = find.byKey(const ValueKey('starter-Right now I feel…'));
      await tester.pump(const Duration(seconds: 1)); // let the page finish fading in before tapping on it
      await tester.ensureVisible(starter);
      await tester.pump();
      await tester.tap(starter);
      await tester.pump();

      expect(field(tester), 'Right now I feel… ');
    });

    testWidgets('a second starter continues the entry instead of replacing it', (tester) async {
      await open(tester);

      await tester.tap(find.text('Add a starter'));
      await tester.pumpAndSettle();
      final first=find.byKey(const ValueKey('starter-Right now I feel…'));
      await tester.ensureVisible(first);
      await tester.pump();
      await tester.tap(first);
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Right now I feel tired');
      await tester.pump();
      final second = find.byKey(const ValueKey('starter-Something that stayed with me…'));
      await tester.ensureVisible(second);
      await tester.pump();
      await tester.tap(second);
      await tester.pump();

      expect(field(tester), 'Right now I feel tired Something that stayed with me… ');
    });

    testWidgets('only meaningful input is marked unsaved and protected', (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField), '  ');
      await tester.pump();
      expect(find.text('Unsaved'),findsNothing);
      await tester.enterText(find.byType(TextField), 'quiet afternoon');
      await tester.pump();
      expect(find.text('Unsaved'),findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep writing'));
      await tester.pumpAndSettle();
      expect(field(tester),'quiet afternoon');
    });

    testWidgets('the box is on a short screen without scrolling', (tester) async {
      await open(tester, size: const Size(1080, 1800)); // 360 x 600

      expect(find.byType(TextField), findsOneWidget);
      expect(tester.getRect(find.byType(TextField)).bottom, lessThan(600));
    });

    testWidgets('fits when the text is enlarged', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await open(tester);

      expect(tester.takeException(), isNull);
    });
  });
}
