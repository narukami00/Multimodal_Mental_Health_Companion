import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/activity.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/data/contracts/activity_library_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_session_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_suggestion_repository.dart';
import 'package:solace_mobile/features/insights/insights_page.dart';
import 'package:solace_mobile/features/sessions/session_controller.dart';
import 'package:solace_mobile/features/suggestions/suggestion_controller.dart';
import 'package:solace_mobile/providers/mock/mock_providers.dart';

class _Library implements ActivityLibraryRepository {
  @override
  Future<List<Activity>> load() async => const [];
}

SessionController _controller() => SessionController(
  repository: InMemorySessionRepository(),
  emotionAnalyzer: const MockEmotionAnalyzer(),
);

Future<void> _pump(
  WidgetTester tester,
  SessionController sessions, {
  DateTime Function()? clock,
}) async {
  final suggestions = SuggestionController(
    libraryRepository: _Library(),
    suggestionRepository: InMemorySuggestionRepository(),
  );
  await tester.pumpWidget(
    MaterialApp(
      home: InsightsPage(
        sessionController: sessions,
        suggestionController: suggestions,
        clock: clock ?? () => DateTime(2026, 10, 31, 20),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _openHelp(WidgetTester tester) async {
  final link = find.byKey(const ValueKey('insights-tab-helps'));
  await tester.ensureVisible(link);
  await tester.pumpAndSettle();
  await tester.tap(link);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('insights explanation opens, scrolls and closes', (tester) async {
    await _pump(tester, _controller());
    await tester.tap(find.byTooltip('How this is made'));
    await tester.pumpAndSettle();
    expect(find.text('How insights are built'), findsOneWidget);
    expect(find.text('On your phone'), findsOneWidget);
    expect(find.textContaining('Open an entry to correct one'), findsOneWidget);
    await tester.ensureVisible(find.text('What helped you'));
    expect(find.textContaining('Skip any'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Close'));
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('How insights are built'), findsNothing);
  });

  testWidgets('the heading follows the active trend scroll position', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 460);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pump(tester, _controller());
    double size() =>
        tester.widget<Text>(find.text('Insights')).style!.fontSize!;
    await tester.drag(
      find.byKey(const PageStorageKey('insights-scroll-mood')),
      const Offset(0, -220),
    );
    await tester.pumpAndSettle();
    expect(size(), 19);
    await tester.tap(find.byKey(const ValueKey('insights-tab-weeks')));
    await tester.pumpAndSettle();
    expect(size(), 30);
    await tester.tap(find.byKey(const ValueKey('insights-tab-mood')));
    await tester.pumpAndSettle();
    expect(size(), 19);
    expect(find.byTooltip('How this is made').hitTestable(), findsOneWidget);
  });

  testWidgets(
    'starts on Mood with an honest empty state, and nothing invented',
    (tester) async {
      await _pump(tester, _controller());

      expect(find.text('Insights'), findsOneWidget);
      expect(find.text('Mood words appear here'), findsOneWidget);
      // The old demo content is gone for good.
      expect(find.text('EMOTIONAL DRIFT'), findsNothing);
      expect(find.text('NOTICINGS'), findsNothing);
      expect(find.textContaining('stepping outside'), findsNothing);
    },
  );

  testWidgets(
    'offers Mood and Helps, and no Phone or Moments without their data',
    (tester) async {
      await _pump(tester, _controller());

      expect(find.text('Explore more'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const PageStorageKey('insights-scroll-mood')),
          matching: find.text('Explore more'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('insights-tab-weeks')), findsOneWidget);
      expect(find.byKey(const ValueKey('insights-tab-mood')), findsOneWidget);
      expect(find.byKey(const ValueKey('insights-tab-helps')), findsOneWidget);
      expect(find.byKey(const ValueKey('insights-tab-phone')), findsNothing);
      expect(find.byKey(const ValueKey('insights-tab-moments')), findsNothing);
    },
  );

  testWidgets('Helps explains what would fill it', (tester) async {
    await _pump(tester, _controller());

    await _openHelp(tester);
    expect(find.text('What helps'), findsOneWidget);
    expect(find.byKey(const ValueKey('helps-how')), findsOneWidget);
    expect(find.textContaining('three tries'), findsOneWidget);
    expect(find.text('Explore more'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Explore more'), findsOneWidget);
  });

  testWidgets(
    'both trends keep their scroll positions across switching and Back',
    (tester) async {
      final sessions = _controller();
      await sessions.load();
      await sessions.saveSession(
        mode: CaptureMode.text,
        text: 'a quiet morning',
        mood: 'Steady',
      );
      await _pump(tester, sessions, clock: DateTime.now);
      final link = find.byKey(const ValueKey('insights-tab-helps'));
      await tester.ensureVisible(link);
      await tester.pumpAndSettle();
      final y = tester.getTopLeft(link).dy;
      await tester.tap(find.byKey(const ValueKey('insights-tab-weeks')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const PageStorageKey('insights-scroll-weeks')),
        findsOneWidget,
      );
      expect(find.text('Explore more'), findsOneWidget);
      await _openHelp(tester);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(link.hitTestable(), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('insights-tab-mood')));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(link).dy, closeTo(y, 1));
    },
  );

  testWidgets('Today recap requests Weeks and optional links stay hidden', (
    tester,
  ) async {
    final request = ValueNotifier<String?>(null);
    addTearDown(request.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: InsightsPage(
          sessionController: _controller(),
          tabRequest: request,
        ),
      ),
    );
    expect(find.text('Explore more'), findsNothing);
    request.value = 'weeks';
    await tester.pumpAndSettle();
    expect(
      find.byKey(const PageStorageKey('insights-scroll-weeks')),
      findsOneWidget,
    );
    expect(find.text('Explore more'), findsNothing);
  });

  testWidgets('saved moments opens as a detail and returns to Weeks', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: InsightsPage(
          sessionController: _controller(),
          momentsTab: const Text('Moment content'),
        ),
      ),
    );
    await tester.tap(find.text('Weeks'));
    await tester.pumpAndSettle();
    final link = find.byKey(const ValueKey('insights-tab-moments'));
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    await tester.tap(link);
    await tester.pumpAndSettle();
    expect(find.text('Moment content'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const PageStorageKey('insights-scroll-weeks')),
      findsOneWidget,
    );
  });

  testWidgets(
    'a check-in with a mood word draws the strip and a plain summary',
    (tester) async {
      final sessions = _controller();
      await sessions.load();
      await sessions.saveSession(
        mode: CaptureMode.text,
        text: 'a quiet morning',
        mood: 'Steady',
      );
      await _pump(tester, sessions, clock: DateTime.now);

      expect(find.byKey(const ValueKey('mood-strip')), findsOneWidget);
      expect(
        find.text('You logged a mood on 1 of the last 30 days'),
        findsOneWidget,
      );
      expect(find.text('Calm most often · 1 day'), findsOneWidget);
    },
  );
}
