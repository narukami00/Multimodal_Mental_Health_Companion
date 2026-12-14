import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/emotion_result.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/core/models/session_record.dart';
import 'package:solace_mobile/core/theme/app_theme.dart';
import 'package:solace_mobile/data/repositories/in_memory_session_repository.dart';
import 'package:solace_mobile/features/insights/insights_page.dart';
import 'package:solace_mobile/features/insights/weeks_tab.dart';
import 'package:solace_mobile/features/sessions/session_controller.dart';
import 'package:solace_mobile/providers/mock/mock_providers.dart';

void main() {
  final now = DateTime(2026, 3, 18, 10);

  Future<SessionController> controller(List<SessionRecord> records) async {
    final repository = InMemorySessionRepository();
    for (final r in records) {
      await repository.save(r);
    }
    final sessions = SessionController(
      repository: repository,
      emotionAnalyzer: const MockEmotionAnalyzer(),
    );
    await sessions.load();
    return sessions;
  }

  SessionRecord entry(
    DateTime at,
    String mood, {
    String? text,
    CaptureMode mode = CaptureMode.text,
  }) => SessionRecord(
    id: at.toIso8601String(),
    createdAt: at,
    mode: mode,
    text: text,
    mood: mood,
  );

  SessionRecord correctedEntry(
    DateTime at, {
    required String engineReadingMood,
    required String correctedMood,
    String? text,
  }) {
    final reading = EmotionResult(
      sessionId: at.toIso8601String(),
      modality: EmotionModality.voice,
      timestamp: at,
      modelVersion: 'v1',
      classes: const {'neutral': 0.2, 'sadness': 0.8},
      mood: engineReadingMood,
      tier: 'hint',
      pattern: 'AT',
    );
    return SessionRecord(
      id: at.toIso8601String(),
      createdAt: at,
      mode: CaptureMode.voice,
      text: text,
      emotionResults: [reading],
      moodReview: MoodReview.fromReading(
        reading,
        status: MoodReviewStatus.corrected,
        correctedMood: correctedMood,
        reviewedAt: at.add(const Duration(minutes: 2)),
      ),
    );
  }

  Future<void> pumpTab(WidgetTester tester, SessionController sessions) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: WeeksTab(sessionController: sessions, clock: () => now),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('List keeps entries with no mood reading available', (
    tester,
  ) async {
    final journal = SessionRecord(
      id: 'no-mood',
      createdAt: now,
      mode: CaptureMode.text,
      text: 'A quiet moment.',
    );
    await pumpTab(tester, await controller([journal]));
    await tester.tap(find.byKey(const ValueKey('weeks-list')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('weeks-row-no-mood')),
        matching: find.text('No reading'),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'Chart is the default and List shares its selection across pages',
    (tester) async {
      final records = [
        for (var i = 0; i < 9; i++)
          entry(DateTime(2026, 3, 17, 8, i), 'Steady', text: 'Journal $i'),
      ];
      await pumpTab(tester, await controller(records));
      final graph = find.byKey(const ValueKey('weeks-mood-graph-canvas'));
      expect(graph, findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('weeks-list')));
      await tester.pumpAndSettle();
      expect(graph, findsNothing);
      expect(find.text('8–9 of 9'), findsOneWidget);
      await tester.tap(find.byTooltip('Earlier entries'));
      await tester.pumpAndSettle();
      final row = find.byKey(ValueKey('weeks-row-${records.first.id}'));
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(row).selected, isTrue);
      await tester.tap(find.byKey(const ValueKey('weeks-chart')));
      await tester.pumpAndSettle();
      expect(graph, findsOneWidget);
      expect(find.text('1/9'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('weeks-list')));
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(row).selected, isTrue);
    },
  );

  testWidgets('with no entries yet shows a calm empty state', (tester) async {
    await pumpTab(tester, await controller(const []));
    expect(find.text('Your mood graph grows here'), findsOneWidget);
  });

  testWidgets('shows current growing week right away with graphical cards', (
    tester,
  ) async {
    final sessions = await controller([
      entry(DateTime(2026, 3, 17, 9), 'Steady', text: 'Calm morning start.'),
      correctedEntry(
        DateTime(2026, 3, 17, 20),
        engineReadingMood: 'tense or upset',
        correctedMood: 'Tender',
        text: 'Mostly tired after a long day.',
      ),
    ]);
    await pumpTab(tester, sessions);

    expect(find.byKey(const ValueKey('weeks-hero-card')), findsOneWidget);
    expect(find.text('THIS WEEK'), findsOneWidget);
    expect(find.text('GROWING'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('weeks-mood-graph-canvas')),
      findsOneWidget,
    );

    // Inspector pre-selects the corrected entry and shows both engine & user mood
    expect(find.text('Engine read'), findsOneWidget);
    expect(find.text('You set'), findsOneWidget);
    expect(find.text('Corrections (1)'), findsOneWidget);

    // Multi-entry day switcher pills are visible for Tuesday's 2 entries
    expect(find.textContaining('2 entries'), findsOneWidget);

    // Graphical At-a-Glance cards are present
    expect(find.byKey(const ValueKey('weeks-emotion-mix')), findsOneWidget);
    expect(find.byKey(const ValueKey('weeks-things-tried')), findsOneWidget);
    expect(find.byKey(const ValueKey('weeks-phone-goals')), findsOneWidget);
    expect(find.byKey(const ValueKey('weeks-checkin-rhythm')), findsOneWidget);
  });

  testWidgets(
    'navigates between weeks, ranges, mood filter, and entry steppers',
    (tester) async {
      final sessions = await controller([
        entry(DateTime(2026, 3, 3, 9), 'Steady'),
        entry(DateTime(2026, 3, 4, 9), 'Bright'),
        entry(DateTime(2026, 3, 10, 9), 'Steady'),
        entry(DateTime(2026, 3, 10, 14), 'Steady'),
        entry(DateTime(2026, 3, 10, 19), 'Steady'),
      ]);
      await pumpTab(tester, sessions);

      // Defaults to newest week (9–15 Mar) with 3 entries
      expect(find.text('9–15 Mar'), findsOneWidget);
      expect(find.text('3/3'), findsOneWidget);

      // Step backward through entries using the inline ‹ stepper
      await tester.tap(find.byKey(const ValueKey('weeks-entry-prev')));
      await tester.pump();
      expect(find.text('2/3'), findsOneWidget);

      // Tap previous week arrow -> jumps to 2–8 Mar
      await tester.tap(find.byKey(const ValueKey('weeks-prev-period')));
      await tester.pump();
      expect(find.text('2–8 Mar'), findsOneWidget);

      // Switch to Growing (All) range
      await tester.tap(find.byKey(const ValueKey('weeks-range-all')));
      await tester.pump();
      expect(find.text('GROWING JOURNEY'), findsOneWidget);
      expect(find.text('2 weeks of entries'), findsOneWidget);

      // Tap mood rail to filter and clear filter
      expect(
        tester.getSize(find.byKey(const ValueKey('mood-rail-Bright'))).height,
        greaterThanOrEqualTo(44),
      );
      await tester.tap(find.byKey(const ValueKey('mood-rail-Bright')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('weeks-clear-mood-filter')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('weeks-clear-mood-filter')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('weeks-clear-mood-filter')),
        findsNothing,
      );
    },
  );

  testWidgets('is a tab on the Insights page', (tester) async {
    final sessions = await controller([
      entry(DateTime(2026, 3, 3, 9), 'Steady'),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: InsightsPage(sessionController: sessions, clock: () => now),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('insights-tab-weeks')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('weeks-hero-card')), findsOneWidget);
    expect(find.text('MOOD GRAPH'), findsOneWidget);
  });
}
