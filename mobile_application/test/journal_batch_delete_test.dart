import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/core/models/session_record.dart';
import 'package:solace_mobile/core/theme/app_theme.dart';
import 'package:solace_mobile/data/contracts/repository_contracts.dart';
import 'package:solace_mobile/data/repositories/in_memory_session_repository.dart';
import 'package:solace_mobile/data/repositories/shared_preferences_session_repository.dart';
import 'package:solace_mobile/features/journal/journal_page.dart';
import 'package:solace_mobile/features/sessions/session_controller.dart';
import 'package:solace_mobile/providers/mock/mock_providers.dart';

SessionRecord _session(String id, DateTime createdAt) => SessionRecord(
  id: id,
  createdAt: createdAt,
  mode: CaptureMode.text,
  text: 'entry $id',
  mood: 'Steady',
);

/// Counts the writes the controller asks for, so a batch can be shown to be one write.
class _CountingRepository implements SessionRepository {
  final _inner = InMemorySessionRepository();
  int deleteCalls = 0;
  int deleteManyCalls = 0;

  @override
  Future<SessionRecord?> findById(String id) => _inner.findById(id);

  @override
  Future<List<SessionRecord>> listSessions() => _inner.listSessions();

  @override
  Future<void> save(SessionRecord session) => _inner.save(session);

  @override
  Future<void> delete(String id) {
    deleteCalls++;
    return _inner.delete(id);
  }

  @override
  Future<void> deleteMany(Iterable<String> ids) {
    deleteManyCalls++;
    return _inner.deleteMany(ids);
  }
}

void main() {
  group('repositories', () {
    test('in memory: deleteMany removes exactly the listed entries', () async {
      final repository = InMemorySessionRepository();
      final base = DateTime(2026, 10, 20, 9);
      for (final id in ['a', 'b', 'c', 'd']) {
        await repository.save(_session(id, base));
      }

      await repository.deleteMany(['a', 'c', 'nope']);

      expect((await repository.listSessions()).map((s) => s.id), ['b', 'd']);
    });

    test('shared preferences: deleteMany removes exactly the listed entries and survives a restart', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repository = SharedPreferencesSessionRepository(prefs);
      final base = DateTime(2026, 10, 20, 9);
      for (final id in ['a', 'b', 'c', 'd']) {
        await repository.save(_session(id, base.add(Duration(minutes: id.codeUnitAt(0)))));
      }

      await repository.deleteMany(['a', 'c', 'nope']);

      final reopened = SharedPreferencesSessionRepository(prefs);
      expect((await reopened.listSessions()).map((s) => s.id), ['d', 'b']);
      expect(await reopened.findById('a'), isNull);
      expect(await reopened.findById('c'), isNull);
    });
  });

  group('controller batch delete', () {
    test('removes the chosen entries with one write and one notification', () async {
      final repository = _CountingRepository();
      final controller = SessionController(
        repository: repository,
        emotionAnalyzer: const MockEmotionAnalyzer(),
      );
      final base = DateTime(2026, 10, 20, 9);
      for (final id in ['a', 'b', 'c']) {
        await repository.save(_session(id, base.add(Duration(minutes: id.codeUnitAt(0)))));
      }
      await controller.load();
      var notified = 0;
      controller.addListener(() => notified++);
      List<SessionRecord>? gone;
      controller.onDeletedMany = (s) => gone = s;

      await controller.deleteSessions(['a', 'c', 'missing']);

      expect(controller.sessions.map((s) => s.id), ['b']);
      expect(repository.deleteManyCalls, 1);
      expect(repository.deleteCalls, 0);
      expect(notified, 1);
      expect(gone?.map((s) => s.id), ['a', 'c']);
    });

    test('an empty or unknown selection writes nothing', () async {
      final repository = _CountingRepository();
      final controller = SessionController(
        repository: repository,
        emotionAnalyzer: const MockEmotionAnalyzer(),
      );
      await repository.save(_session('a', DateTime(2026, 10, 20, 9)));
      await controller.load();
      var called = false;
      controller.onDeletedMany = (_) => called = true;

      await controller.deleteSessions(const []);
      await controller.deleteSessions(['nope']);

      expect(repository.deleteManyCalls, 0);
      expect(called, isFalse);
      expect(controller.sessions, hasLength(1));
    });
  });

  group('journal selection mode', () {
    late _CountingRepository repository;
    late SessionController sessions;

    setUp(() async {
      repository = _CountingRepository();
      sessions = SessionController(
        repository: repository,
        emotionAnalyzer: const MockEmotionAnalyzer(),
      );
      for (final word in ['alpha', 'bravo', 'charlie', 'delta']) {
        await sessions.saveSession(mode: CaptureMode.text, text: '$word entry');
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
    });

    Future<void> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(body: JournalPage(sessionController: sessions)),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('deep scroll keeps selection and search controls reachable', (
      tester,
    ) async {
      for (var i = 1; i <= 24; i++) {
        await repository.save(
          _session('older-$i', DateTime.now().subtract(Duration(days: i))),
        );
      }
      await sessions.load();
      await pump(tester);
      await tester.longPress(find.text('delta entry'));
      await tester.pumpAndSettle();
      await tester.drag(
        find.byType(CustomScrollView).first,
        const Offset(0, -700),
      );
      await tester.pumpAndSettle();
      expect(find.text('Select all').hitTestable(), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('journal-select-all')));
      await tester.pumpAndSettle();
      expect(find.text('28 selected'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('journal-selection-close')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Filter entries').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('Search entries'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('journal-search-field')).hitTestable(),
        findsOneWidget,
      );
    });

    /// Entries that announce themselves as selected to assistive technology.
    Finder selectedMarkers() => find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.selected == true,
        );

    testWidgets('a long press enters selection with that entry selected', (tester) async {
      await pump(tester);

      await tester.longPress(find.text('alpha entry'));
      await tester.pumpAndSettle();

      expect(find.text('1 selected'), findsOneWidget);
      expect(find.byKey(const ValueKey('journal-selection-header')), findsOneWidget);
      expect(selectedMarkers(), findsOneWidget);
    });

    testWidgets('in selection mode a tap toggles an entry instead of opening it', (tester) async {
      await pump(tester);
      await tester.longPress(find.text('alpha entry'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('bravo entry'));
      await tester.pumpAndSettle();
      expect(find.text('2 selected'), findsOneWidget);

      await tester.tap(find.text('bravo entry'));
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      expect(find.byKey(const ValueKey('journal-selection-header')), findsOneWidget);
    });

    testWidgets('select all takes every visible entry', (tester) async {
      await pump(tester);
      await tester.longPress(find.text('alpha entry'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('journal-select-all')));
      await tester.pumpAndSettle();

      expect(find.text('4 selected'), findsOneWidget);
      expect(selectedMarkers(), findsNWidgets(4));
    });

    testWidgets('batch delete asks once and removes exactly the chosen entries in one write', (tester) async {
      await pump(tester);
      await tester.longPress(find.text('alpha entry'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('charlie entry'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('journal-selection-delete')));
      await tester.pumpAndSettle();
      expect(find.text('Delete 2 entries?'), findsOneWidget);
      expect(find.text('This cannot be undone.'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('journal-delete-confirm')));
      await tester.pumpAndSettle();

      expect(find.text('alpha entry'), findsNothing);
      expect(find.text('charlie entry'), findsNothing);
      expect(find.text('bravo entry'), findsOneWidget);
      expect(find.text('delta entry'), findsOneWidget);
      expect(repository.deleteManyCalls, 1);
      expect(repository.deleteCalls, 0);
      expect(sessions.sessions, hasLength(2));
      expect(find.byKey(const ValueKey('journal-selection-header')), findsNothing);
    });

    testWidgets('cancelling the confirmation deletes nothing and keeps the selection', (tester) async {
      await pump(tester);
      await tester.longPress(find.text('alpha entry'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('journal-selection-delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('alpha entry'), findsOneWidget);
      expect(find.text('1 selected'), findsOneWidget);
      expect(repository.deleteManyCalls, 0);
    });

    testWidgets('system back leaves selection mode before leaving the page', (tester) async {
      await pump(tester);
      await tester.longPress(find.text('alpha entry'));
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('journal-selection-header')), findsNothing);
      expect(find.text('alpha entry'), findsOneWidget);
      expect(selectedMarkers(), findsNothing);
      expect(repository.deleteManyCalls, 0);
    });
  });
}
