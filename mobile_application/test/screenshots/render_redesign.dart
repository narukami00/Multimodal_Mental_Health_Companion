import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/activity.dart';
import 'package:solace_mobile/core/models/app_description.dart';
import 'package:solace_mobile/core/models/consent.dart';
import 'package:solace_mobile/core/models/daily_features.dart';
import 'package:solace_mobile/core/models/usage_event.dart';
import 'package:solace_mobile/core/theme/app_theme.dart';
import 'package:solace_mobile/core/theme/solace_palette.dart';
import 'package:solace_mobile/data/contracts/activity_library_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_consent_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_daily_features_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_moment_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_profile_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_safety_event_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_session_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_suggestion_repository.dart';
import 'package:solace_mobile/features/consent/consent_controller.dart';
import 'package:solace_mobile/features/footprint/phone_patterns_controller.dart';
import 'package:solace_mobile/features/insights/guided_exercises_card.dart';
import 'package:solace_mobile/features/insights/moments_tab.dart';
import 'package:solace_mobile/features/insights/phone_tab.dart';
import 'package:solace_mobile/features/memory/moments_controller.dart';
import 'package:solace_mobile/features/profile/profile_controller.dart';
import 'package:solace_mobile/features/profile/profile_page.dart';
import 'package:solace_mobile/features/safety/safety_controller.dart';
import 'package:solace_mobile/features/sessions/session_controller.dart';
import 'package:solace_mobile/features/suggestions/suggestion_controller.dart';
import 'package:solace_mobile/providers/mock/mock_providers.dart';
import 'package:solace_mobile/providers/safety/keyword_safety_screener.dart';
import 'package:solace_mobile/features/account/account_page.dart';
import 'package:solace_mobile/services/account_service.dart';
import 'package:solace_mobile/services/usage_collector_service.dart';

import '../support/account_fakes.dart';

/// Renders the redesigned screens (You tab, Insights > Phone, Moments, guided exercises) to PNG for review.
/// Not a test (no _test suffix). Run: flutter test test/screenshots/render_redesign.dart --update-goldens
/// The files land in test/screenshots/goldens/redesign_*.png (gitignored).
const _w = 390.0;

Future<void> _loadFonts() async {
  final loader = FontLoader('Nunito');
  for (final path in ['C:/Windows/Fonts/segoeui.ttf', 'C:/Windows/Fonts/segoeuib.ttf']) {
    final file = File(path);
    if (file.existsSync()) loader.addFont(Future.value(ByteData.view(file.readAsBytesSync().buffer)));
  }
  await loader.load();
}

class _Library implements ActivityLibraryRepository {
  const _Library(this.activities);
  final List<Activity> activities;
  @override
  Future<List<Activity>> load() async => activities;
}

class _Collector implements UsageCollectorService {
  @override
  Future<bool> hasAccess() async => true;
  @override
  Future<bool> openAccessSettings() async => true;
  @override
  Future<List<UsageEvent>> events({required DateTime from, required DateTime to}) async => const [];
  @override
  Future<Map<String, AppDescription>> describeApps(List<String> packages) async => const {};
}

Activity _guide(String id, String title, String description, int minutes, ExerciseGuide guide) => Activity(
      id: id,
      title: title,
      description: description,
      type: ActivityType.mindfulness,
      effort: ActivityEffort.low,
      durationMinutes: minutes,
      contexts: const [],
      targetStates: const [],
      guide: guide,
      review: ActivityReviewMetadata(
        status: ActivityReviewStatus.approved,
        evidenceTier: ActivityEvidenceTier.lifestyle,
        reviewerRole: 'test',
        reviewedAt: DateTime(2026, 1, 1),
      ),
    );

Future<void> _shoot(WidgetTester tester, String name, Widget child, {double height = 844, bool scroll = true}) async {
  tester.view.physicalSize = Size(_w * 3, height * 3);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  const palette = SolaceColors.softTwilight; // the palette on the owner's phone
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(palette: palette),
      home: RepaintBoundary(
        key: const ValueKey('shot'),
        child: scroll
            ? Scaffold(
                backgroundColor: palette.background,
                body: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(20, 24, 20, 40), child: child),
              )
            : child,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 1200));
  await expectLater(find.byKey(const ValueKey('shot')), matchesGoldenFile('goldens/redesign_$name.png'));
}

void main() {
  setUpAll(_loadFonts);

  testWidgets('guided exercises', (tester) async {
    await _shoot(
      tester,
      'guided',
      GuidedExercisesCard(
        activities: [
          _guide('b5', '5 Breaths', 'Slow and unhurried', 3, ExerciseGuide.breathing),
          _guide('le', 'Long Exhale', '4-in, 6-out pace', 3, ExerciseGuide.longExhale),
          _guide('bb', 'Box Breath', '4-4-4-4 rhythm', 3, ExerciseGuide.boxBreathing),
          _guide('g5', '5-4-3-2-1', 'Anchor your senses', 3, ExerciseGuide.grounding),
          _guide('tg', '3 Good Things', 'Note small wins', 5, ExerciseGuide.gratitude),
          _guide('sb', 'Step Back', 'View a thought fresh', 6, ExerciseGuide.reframe),
        ],
        onStart: (_) {},
      ),
    );
  });

  testWidgets('moments', (tester) async {
    final moments = MomentsController(repository: InMemoryMomentRepository());
    await tester.runAsync(() async {
      await moments.load();
      await moments.addManual('Finished the report draft today and felt relieved. The evening walk by the lake helped a lot.');
      await moments.addManual('My joy comes from working hard and finally seeing it pay off.');
      await moments.addManual('Going for a walk! That was a great idea.');
    });
    await _shoot(tester, 'moments', MomentsInsightsTab(moments: moments, onManage: () {}, onTalk: () {}), height: 1300);
  });

  testWidgets('phone', (tester) async {
    final now = DateTime(2026, 10, 31, 9);
    final consent = ConsentController(repository: InMemoryConsentRepository());
    final repository = InMemoryDailyFeaturesRepository();
    final patterns = PhonePatternsController(consent: consent, collector: _Collector(), repository: repository);
    final profile = ProfileController(repository: InMemoryProfileRepository());
    await tester.runAsync(() async {
      await consent.load();
      await consent.grant(ConsentKey.usageFootprint);
      await profile.load();
      for (var back = 1; back <= 14; back++) {
        final day = DateTime(2026, 10, 31 - back);
        await repository.upsert(DailyFeatures(
          dayKey: '${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}',
          sources: const {'usage', 'usageFinal'},
          screenOnMinutes: 420 + (back * 37) % 260,
          categoryMinutes: const {'social': 240, 'video': 60},
          estimatedSleepStartMinute: 1 * 60 + 50,
          estimatedSleepEndMinute: 7 * 60 + 8,
          estimatedSleepMinutes: 318,
        ));
      }
      await patterns.refresh();
    });
    await _shoot(tester, 'phone', PhoneTab(phonePatterns: patterns, profileController: profile, clock: () => now),
        height: 1700);
  });

  for (final signedIn in [false, true]) {
    testWidgets('account ${signedIn ? 'signed in' : 'signed out'}', (tester) async {
      final backend = FakeAccountBackend();
      final account = AccountService(backend: backend, ownership: MemoryAccountOwnership());
      final profile = ProfileController(repository: InMemoryProfileRepository());
      await tester.runAsync(() async {
        await profile.load();
        await account.initialize();
        if (signedIn) await account.signIn('a@example.org', 'secret1');
      });
      await _shoot(tester, 'account_${signedIn ? 'in' : 'out'}', AccountPage(profile: profile, service: account),
          height: 1150, scroll: false);
    });
  }

  testWidgets('you tab', (tester) async {
    final profile = ProfileController(repository: InMemoryProfileRepository());
    final sessions = SessionController(repository: InMemorySessionRepository(), emotionAnalyzer: const MockEmotionAnalyzer());
    final suggestions = SuggestionController(
      libraryRepository: const _Library([]),
      suggestionRepository: InMemorySuggestionRepository(),
    );
    await tester.runAsync(() async {
      await profile.load();
      await profile.saveIdentity(displayName: 'Maya', avatarPath: null);
      await sessions.load();
      await suggestions.load();
    });
    await _shoot(
      tester,
      'you',
      ProfilePage(
        profileController: profile,
        safetyController: SafetyController(
          screener: const KeywordSafetyScreener(),
          repository: InMemorySafetyEventRepository(),
        ),
        suggestionController: suggestions,
        sessionController: sessions,
      ),
      height: 2300,
      scroll: false,
    );
  });
}
