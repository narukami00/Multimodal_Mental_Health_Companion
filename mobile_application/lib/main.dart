import 'core/constants/companion_server_config.dart';
import 'services/edge_pack.dart';
import 'dart:io' show Platform;
import 'services/history_database.dart';
import 'services/storage_maintenance.dart';
import 'features/forest/forest_controller.dart';
import 'core/constants/moods.dart';
import 'core/day_key.dart';
import 'domain/forest/forest_weather.dart';
import 'features/goals/goals_controller.dart';
import 'services/forest_widget_service.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/theme/app_theme.dart';
import 'core/theme/solace_palette.dart';
import 'data/contracts/onboarding_repository.dart';
import 'data/repositories/asset_activity_library_repository.dart';
import 'data/repositories/in_memory_profile_repository.dart';
import 'data/repositories/in_memory_safety_event_repository.dart';
import 'data/repositories/in_memory_suggestion_repository.dart';
import 'data/repositories/shared_preferences_break_annotation_repository.dart';
import 'data/repositories/shared_preferences_consent_repository.dart';
import 'data/repositories/shared_preferences_daily_features_repository.dart';
import 'data/repositories/shared_preferences_onboarding_repository.dart';
import 'data/repositories/shared_preferences_profile_repository.dart';
import 'data/repositories/shared_preferences_safety_event_repository.dart';
import 'data/repositories/shared_preferences_session_repository.dart';
import 'data/repositories/shared_preferences_suggestion_repository.dart';
import 'domain/rhythm/reminder_lapse_policy.dart';
import 'features/chat/chat_controller.dart';
import 'features/chat/chat_message_reader.dart';
import 'features/chat/chat_page.dart';
import 'features/checkin/check_in_mode_page.dart';
import 'features/checkin/quick_reply_importer.dart';
import 'features/journal/journal_capture_page.dart';
import 'core/models/session_input.dart';
import 'services/quick_reply_inbox.dart';
import 'core/models/consent.dart';
import 'features/call/call_page.dart';
import 'providers/local/local_emotion_analyzer.dart';
import 'services/journal_analysis_client.dart';
import 'services/pending_recordings.dart';
import 'services/secure_storage.dart';
import 'services/pairing_key_store.dart';
import 'core/models/safety_assessment.dart';
import 'features/safety/support_resources_page.dart';
import 'features/consent/consent_controller.dart';
import 'domain/personalization/personal_calibration.dart';
import 'features/footprint/in_app_feature_recorder.dart';
import 'features/footprint/break_prompt_controller.dart';
import 'features/footprint/life_pulse_controller.dart';
import 'features/footprint/phone_patterns_controller.dart';
import 'features/footprint/sol_usage_hint_controller.dart';
import 'features/footprint/usage_collection_runner.dart';
import 'features/footprint/usage_recorder.dart';
import 'features/onboarding/onboarding_gate.dart';
import 'features/profile/profile_controller.dart';
import 'features/profile/therapist_controller.dart';
import 'features/profile/habit_controller.dart';
import 'features/safety/safety_controller.dart';
import 'features/sessions/session_controller.dart';
import 'features/suggestions/suggestion_controller.dart';
import 'providers/safety/keyword_safety_screener.dart';
import 'services/check_in_reminder_service.dart';
import 'services/check_in_widget_service.dart';
import 'core/models/memory_moment.dart';
import 'data/repositories/shared_preferences_moment_repository.dart';
import 'domain/memory/moment_extractor.dart';
import 'domain/memory/server_moment_extractor.dart';
import 'features/memory/companion_memory_context.dart';
import 'features/memory/keep_moment.dart';
import 'features/memory/moments_controller.dart';
import 'services/companion_websocket_service.dart';
import 'services/usage_collector_service.dart';
import 'services/account_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final preferences = await SharedPreferences.getInstance();
  await EdgePack.instance.initialize();
  final secureCipher = AndroidKeystoreCipher();
  final hasKeystore = await secureCipher.isAvailable();
  final secureStore = hasKeystore
      ? await SecureKeyValueStore.createDefault(cipher: secureCipher)
      : null;
  PairingKeyStore.instance.secureStore = secureStore;
  HistoryDatabase? history;
  if (Platform.isAndroid) {
    try {
      if (secureStore == null) throw StateError('Device key unavailable');
      history = await HistoryDatabase.openPhone(secureStore, preferences);
    } catch (e) {
      debugPrint('Could not open history: ${e.runtimeType}');
      runApp(
        const MaterialApp(
          home: Scaffold(
            body: SafeArea(
              child: Center(
                child: Padding(
                  padding: EdgeInsets.all(28),
                  child: Text(
                    'Your journal and chats could not be opened. Unlock the phone and restart Solace. Keep your app data in place so it can be recovered.',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      return;
    }
  }
  ConsentController? emotionConsent;
  final journalClient = JournalAnalysisClient(
    emotionConsentGranted: () =>
        emotionConsent?.isGranted(ConsentKey.emotionEstimate) ?? false,
    faceConsentGranted: () =>
        emotionConsent?.isGranted(ConsentKey.faceFeatures) ?? false,
  );
  final sessionController = SessionController(
    repository: history == null
        ? SharedPreferencesSessionRepository(
            preferences,
            secureStore: secureStore,
          )
        : HistorySessions(history),
    emotionAnalyzer: LocalEmotionAnalyzer(
      client: journalClient,
      consentGranted: () =>
          emotionConsent?.isGranted(ConsentKey.emotionEstimate) ?? false,
    ),
    pendingRecordings: PendingRecordings(
      cipher: hasKeystore ? secureCipher : null,
    ),
  );
  await sessionController.load();
  try {
    await sessionController.reconcilePendingRecordings();
  } on Exception {
    debugPrint('Deferred recording cleanup.');
  }
  final safetyController = SafetyController(
    screener: const KeywordSafetyScreener(),
    repository: SharedPreferencesSafetyEventRepository(
      preferences,
      secureStore: secureStore,
    ),
  );
  await safetyController.load();
  final profileController = ProfileController(
    repository: SharedPreferencesProfileRepository(
      preferences,
      secureStore: secureStore,
    ),
  );
  await profileController.load();
  await profileController.ensureFirstRun();

  final therapistController = TherapistController(
    preferences: preferences,
    secureStore: secureStore,
  );
  await therapistController.load();

  final habitController = HabitController(preferences: preferences);
  await habitController.load();

  // Keep the daily reminder's run of single notifications topped up while the app is in use, and stop it once
  // someone has been away for the lapse period. "Away" means no check-in *and* no use of the app: someone who only
  // talks with Sol is still around. The run itself also expires on its own if the app is never opened again, so
  // nobody is nudged for weeks while away. The reminder only ever gets quieter, never louder.
  await CheckInReminderService.instance.initialize();
  Future<void> refreshReminder() async {
    final previousActive = await profileController.markActive(
      seedDays: sessionController.sessions.map((session) => session.createdAt),
    );
    final daysAway = ReminderLapsePolicy.daysSince(
      ReminderLapsePolicy.lastPresence(
        sessionController.lastCheckInAt,
        previousActive,
      ),
    );
    if (ReminderLapsePolicy.shouldPauseReminder(daysAway)) {
      if (profileController.profile.reminderEnabled) {
        await profileController.setReminderEnabled(false);
      }
      await CheckInReminderService.instance.cancel();
    } else if (profileController.profile.reminderEnabled) {
      final result = await CheckInReminderService.instance.scheduleDaily(
        minutesPastMidnight: profileController.profile.reminderMinutes,
        displayName: profileController.profile.displayName,
      );
      if (!result.isScheduled) {
        // Keep the stored preference honest rather than claiming a reminder that
        // is not actually registered with Android.
        await profileController.setReminderEnabled(false);
      }
    }
  }

  await refreshReminder();
  final suggestionController = SuggestionController(
    libraryRepository: AssetActivityLibraryRepository(),
    suggestionRepository: SharedPreferencesSuggestionRepository(preferences),
  );
  await suggestionController.load();
  // Phone-use goals, judged from the stored daily rows (yesterday and earlier), and the forest waters they earn.
  final goalsController = GoalsController(
    preferences: preferences,
    loadRows: SharedPreferencesDailyFeaturesRepository(preferences).loadAll,
    restDays: () => profileController.restDays,
  );
  await goalsController.load();
  final forestController = ForestController(
    store: SharedPreferencesForestStore(preferences),
    sessions: sessionController,
    suggestions: suggestionController,
    goals: goalsController,
  );
  await forestController.load();
  // Android composes the current tree over its own time-of-day landscape.
  void pushForestWidget() {
    final tree = forestController.visibleTree;
    unawaited(
      ForestWidgetService.instance.push(
        species: tree.species,
        stage: tree.stage,
        waterWaiting: forestController.waterWaiting,
      ),
    );
  }

  // The forest's weather follows the season and the climate of the country in the profile (no location is ever
  // read), and leans a little with how the last few days felt.
  forestController.weatherPicker = (at) => pickWeather(
    now: at,
    countryCode: profileController.profile.countryCode,
    recentMoodScores: [
      for (final s in sessionController.sessions)
        if (at.difference(s.createdAt) < const Duration(days: 3))
          ?Moods.score(s.effectiveMood),
    ],
  );
  forestController.addListener(pushForestWidget);
  pushForestWidget();
  // Loaded at startup so Home can ask whether a suggestion is due without
  // waiting on an asset read during a rebuild.
  await suggestionController.warmUp();

  // Owned here so the daily-features recorder and the shell read one chat
  // history. The shell leaves a controller it was handed alone.
  final chatController = ChatController(
    history: history,
    preferences: preferences,
    secureStore: secureStore,
  );
  await chatController.load();
  if (history != null) {
    unawaited(
      StorageMaintenance.start(history, profileController.profile.avatarPath),
    );
  }

  // Keeps the in-app part of each day's behavior row current, and drops rows
  // older than the retention the user chose. Reads only what the app already
  // holds; nothing here touches the device's usage data.
  final dailyFeatures = SharedPreferencesDailyFeaturesRepository(preferences);
  final featureRecorder = InAppFeatureRecorder(
    repository: dailyFeatures,
    sessions: () => sessionController.sessions,
    conversations: () => chatController.conversations,
    activityOn: history?.activityOn,
    profile: () => profileController.profile,
  );
  await featureRecorder.recordRecent();
  await featureRecorder.prune();
  sessionController.addListener(featureRecorder.scheduleToday);
  chatController.addListener(featureRecorder.scheduleToday);

  // Phone patterns: off until the person turns it on, and reading anything
  // requires both their consent and Android's usage access.
  final consentController = ConsentController(
    repository: SharedPreferencesConsentRepository(
      preferences,
      secureStore: secureStore,
    ),
  );
  await consentController.load();
  emotionConsent = consentController;
  final phonePatterns = PhonePatternsController(
    consent: consentController,
    collector: MethodChannelUsageCollector.instance,
    repository: dailyFeatures,
  );
  await phonePatterns.refresh();
  phonePatterns.goals = goalsController;
  // Rest days change what is judged, so a new rest day is looked at again.
  profileController.addListener(() => unawaited(goalsController.refresh()));

  // Catches up on device usage when the app opens, returns to the foreground, or
  // phone patterns is switched on. Reads nothing unless both the person's
  // consent and Android's usage access are in place.
  final usageRunner = UsageCollectionRunner(
    patterns: phonePatterns,
    recorder: UsageRecorder(
      collector: MethodChannelUsageCollector.instance,
      repository: dailyFeatures,
      profile: () => profileController.profile,
      isCollecting: () => phonePatterns.isCollecting,
      keepsAppNames: () => phonePatterns.keepsAppNames,
    ),
  )..start();
  // Not awaited: the first screen should not wait on a week of events.
  unawaited(usageRunner.run().then((_) => goalsController.refresh()));

  // Asks, once and gently, whether anything is going on when the person's days
  // look different from their own usual. It only ever asks about a shift across
  // more than one kind of pattern, never while safety support is active, and
  // never when they have turned it off.
  final breakPrompts = BreakPromptController(
    repository: SharedPreferencesBreakAnnotationRepository(preferences),
    rows: dailyFeatures.loadAll,
    sessions: () => sessionController.sessions,
    muted: () => profileController.profile.patternPromptsMuted,
    safetyActive: () => safetyController.hasActiveFlag,
  );
  phonePatterns.addListener(() => unawaited(breakPrompts.refresh()));
  sessionController.addListener(() => unawaited(breakPrompts.refresh()));
  profileController.addListener(() => unawaited(breakPrompts.refresh()));
  unawaited(breakPrompts.refresh());

  final lifePulse = LifePulseController(
    preferences: preferences,
    safetyActive: () => safetyController.hasActiveFlag,
    breakPromptActive: () => breakPrompts.current != null,
  );
  breakPrompts.addListener(() => unawaited(lifePulse.refresh()));
  safetyController.addListener(() => unawaited(lifePulse.refresh()));
  sessionController.addListener(() => unawaited(lifePulse.refresh()));
  unawaited(lifePulse.refresh());

  // Moments: good things the person wrote about, offered for keeping and kept
  // only on a yes. Looked at when an entry is saved or a message is sent, never
  // while safety support is active or when the person turned asking off.
  final moments = MomentsController(
    repository: SharedPreferencesMomentRepository(
      preferences,
      secureStore: secureStore,
    ),
    // Chat messages are read by the companion's model when it is connected;
    // everything else, and any miss, falls back to the offline reader.
    extractor: ServerMomentExtractor(
      requesterProvider: () => CompanionWebSocketService.liveMomentRequester,
    ),
  );
  await moments.load();
  final userFacts = UserFactsController(
    preferences: preferences,
    secureStore: secureStore,
    consentGranted: () =>
        consentController.isGranted(ConsentKey.profileSnippet),
    extractor: (turns, existing) {
      final run = CompanionWebSocketService.liveUserFactExtractor;
      return run == null ? Future.value(null) : run(turns, existing);
    },
  );
  await userFacts.load();
  // Lets a journal entry or a chat message offer "keep as a moment".
  KeepMoment.controller = moments;
  void offerMoment(MomentCandidate candidate) {
    if (profileController.profile.momentPromptsMuted) return;
    if (safetyController.hasActiveFlag) return;
    unawaited(moments.consider(candidate).catchError((Object _) => null));
  }

  sessionController.onSaved = (session) {
    final text = session.text;
    if (text == null || text.trim().isEmpty) return;
    offerMoment(
      MomentCandidate(
        text: text,
        source: text.length > 80 ? MomentSource.journal : MomentSource.checkIn,
        createdAt: session.createdAt,
        sourceRef: session.id,
        moodWord: session.effectiveMood,
      ),
    );
  };
  // Deleting a conversation deletes the moments that came from it.
  chatController.onConversationDeleted = (messageIds) => unawaited(
    moments.deleteForSources([for (final id in messageIds) 'chat:$id']),
  );
  // Deleting an entry deletes the moments that came from it.
  sessionController.onDeleted = (session) =>
      unawaited(moments.deleteForSource(session.id));
  // A batch delete makes one pass over the moments, not one per entry.
  sessionController.onDeletedMany = (sessions) =>
      unawaited(moments.deleteForSources([for (final s in sessions) s.id]));
  chatController.onUserMessage = (message) {
    // The last few lines before this message, so "that was a great idea" is
    // kept as what it was about instead of as a fragment.
    final all = chatController.activeConversation?.messages ?? const [];
    final cut = all.indexWhere((m) => m.id == message.id);
    final before = cut < 0 ? all : all.sublist(0, cut);
    final earlier = <MomentContextLine>[
      for (final m in before.skip(before.length > 4 ? before.length - 4 : 0))
        if (m.text.trim().isNotEmpty)
          MomentContextLine(fromPerson: m.isUser, text: m.text.trim()),
    ];
    offerMoment(
      MomentCandidate(
        text: message.text,
        source: MomentSource.chat,
        createdAt: message.timestamp,
        sourceRef: 'chat:${message.id}',
        context: earlier,
      ),
    );
  };

  final solUsageHints = SolUsageHintController(
    preferences: preferences,
    phonePatterns: phonePatterns,
    profileController: profileController,
    goalsController: goalsController,
  );
  await solUsageHints.refresh();

  final memory = CompanionMemoryContext(
    consent: consentController,
    profile: profileController,
    moments: moments,
    userFacts: userFacts,
    sessions: () => sessionController.sessions,
    themes: () =>
        {...breakPrompts.activeThemes(), ...lifePulse.activeThemes()}.toList(),
    personalization: () => PersonalPatternProfile.from(
      sessions: sessionController.sessions.where((s) => !s.isPrivate).toList(),
      conversations: chatController.conversations,
      breakAnnotations: breakPrompts.answered,
      suggestions: suggestionController.history,
      latestPulse: lifePulse.latestFreshSignal,
    ),
    usageHint: solUsageHints.hintForSession,
  );

  // Every connection to the companion carries exactly what the person agreed to
  // share, and the same object feeds the "What Sol remembers" preview.
  CompanionWebSocketService.memoryProvider = memory.payload;
  CompanionWebSocketService.countryProvider = () =>
      profileController.profile.countryCode;
  CompanionWebSocketService.profileConsentProvider = () =>
      consentController.isGranted(ConsentKey.profileSnippet);
  consentController.addListener(CompanionWebSocketService.notifyConsentChanged);
  CallPage.consent = consentController;
  CheckInModePage.consent = consentController;
  // New messages and requested historical readings share the same local engine.
  chatController.messageReader = ChatMessageReader(
    client: journalClient,
    consentGranted: () =>
        consentController.isGranted(ConsentKey.emotionEstimate),
  ).call;
  ChatPage.keptMoments = () => moments.confirmed;
  ChatPage.personalization = memory.personalization;
  chatController.onConversationIdle = (convId, turns) =>
      userFacts.extractFromConversation(conversationId: convId, turns: turns);

  final navigatorKey = GlobalKey<NavigatorState>();

  void openCheckInFromWidget(Uri? uri) {
    if (uri == null) return;
    if (uri.host == 'voice') {
      // The widget's microphone button goes straight to talking, the same page the check-in chooser opens.
      navigatorKey.currentState?.push(
        MaterialPageRoute<void>(
          builder: (_) => JournalCapturePage(
            mode: CaptureMode.voice,
            sessionController: sessionController,
            safetyController: safetyController,
            profileController: profileController,
            consentController: consentController,
          ),
        ),
      );
      return;
    }
    if (uri.host != 'checkin') return;
    navigatorKey.currentState?.push(
      MaterialPageRoute<void>(
        builder: (_) => CheckInModePage(
          sessionController: sessionController,
          safetyController: safetyController,
          profileController: profileController,
        ),
      ),
    );
  }

  // Keep the home-screen widget in step, but only when the line it shows
  // actually changes, so unrelated settings edits do not redraw it.
  String? lastWidgetPrompt;

  Future<void> refreshCheckInWidget() async {
    final now = DateTime.now();
    final prompt = CheckInWidgetService.promptFor(
      checkedInToday: CheckInWidgetService.checkedInToday(
        sessionController.sessions,
        now: now,
      ),
      restingToday: CheckInWidgetService.restingToday(
        profileController.restDays,
        now: now,
      ),
    );
    final signature = '${dayKey(now)}|$prompt';
    if (signature == lastWidgetPrompt) return;
    lastWidgetPrompt = signature;
    await CheckInWidgetService.instance.push(prompt, now: now);
  }

  sessionController.addListener(refreshCheckInWidget);
  profileController.addListener(refreshCheckInWidget);
  await refreshCheckInWidget();

  // Tapping the widget opens the check-in flow, whether the app was cold
  // started by the tap or is already running.
  HomeWidget.widgetClicked.listen(openCheckInFromWidget);
  final launchUri = await HomeWidget.initiallyLaunchedFromHomeWidget();
  if (launchUri != null) {
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => openCheckInFromWidget(launchUri),
    );
  }

  // Recover legacy recordings and interrupted local jobs without a network poll.
  Future<void> writeDownWaiting() async {
    if (!EdgePack.instance.ready || EdgePack.instance.busy) return;
    if (sessionController.awaitingRecordings.isEmpty) return;
    if (!consentController.isGranted(ConsentKey.emotionEstimate)) return;
    await sessionController.processPending(
      isEmotionConsentGranted: () =>
          consentController.isGranted(ConsentKey.emotionEstimate),
      isFaceConsentGranted: () =>
          consentController.isGranted(ConsentKey.faceFeatures),
      analyze: (id, pcm, words, faceVector) async {
        final faceOk =
            faceVector != null &&
            consentController.isGranted(ConsentKey.faceFeatures);
        final route = EdgePack.instance.generation;
        if (faceOk) {
          await journalClient.stageLocalFaceFeatures(id, faceVector);
        }
        if (route != EdgePack.instance.generation) return null;
        return journalClient.analyzeAudio(
          id,
          pcm,
          words: words,
          faceRead: faceOk,
        );
      },
      onSafety: (session, level) async {
        final signal = switch (level) {
          'urgent_support' => SafetyLevel.urgentSupport,
          'support_suggested' => SafetyLevel.supportSuggested,
          _ => null,
        };
        if (signal == null) return;
        final assessment = await safetyController.assessSignal(
          source: 'journal',
          assessment: SafetyAssessment(
            level: signal,
            matchedSignals: const ['local_safety_gate'],
          ),
        );
        navigatorKey.currentState?.push(
          MaterialPageRoute<void>(
            builder: (_) => SupportResourcesPage(
              safetyController: safetyController,
              profileController: profileController,
              assessment: assessment,
            ),
          ),
        );
      },
    );
  }

  // Check-ins typed outside the app (the reminder's reply box, the home-screen pop-up) wait in an inbox and
  // are saved here as ordinary text check-ins, with the same safety check as any other words.
  final quickReplies = QuickReplyImporter(
    drain: () => QuickReplyInbox.drain(preferences),
    safety: safetyController,
    sessions: sessionController,
    showSupport: (assessment) async {
      navigatorKey.currentState?.push(
        MaterialPageRoute<void>(
          builder: (_) => SupportResourcesPage(
            safetyController: safetyController,
            profileController: profileController,
            assessment: assessment,
          ),
        ),
      );
    },
  );

  EdgePack.instance.addListener(() {
    if (EdgePack.instance.ready && !EdgePack.instance.busy) {
      unawaited(writeDownWaiting());
    }
  });
  consentController.addListener(() => unawaited(writeDownWaiting()));
  unawaited(writeDownWaiting());
  unawaited(quickReplies.run());
  Timer.periodic(const Duration(minutes: 1), (_) {
    unawaited(quickReplies.run());
  });
  AppLifecycleListener(
    onInactive: () {
      chatController.notifyConversationIdle();
    },
    onResume: () {
      unawaited(refreshReminder());
      unawaited(refreshCheckInWidget());
      unawaited(writeDownWaiting());
      unawaited(quickReplies.run());
      unawaited(lifePulse.refresh());
      // A new morning: yesterday is now a finished day to look at.
      unawaited(usageRunner.run().then((_) => goalsController.refresh()));
    },
  );

  runApp(
    SolaceApp(
      onboardingRepository: SharedPreferencesOnboardingRepository(preferences),
      sessionController: sessionController,
      safetyController: safetyController,
      profileController: profileController,
      therapistController: therapistController,
      habitController: habitController,
      suggestionController: suggestionController,
      chatController: chatController,
      phonePatterns: phonePatterns,
      breakPrompts: breakPrompts,
      lifePulse: lifePulse,
      moments: moments,
      memory: memory,
      consentController: consentController,
      forest: forestController,
      navigatorKey: navigatorKey,
    ),
  );
  // Native auth configuration or a network outage never delays local startup.
  if (CompanionServerConfig.managedOrigin != null) {
    unawaited(AccountService.instance.initialize());
  }
}

class SolaceApp extends StatelessWidget {
  SolaceApp({
    required this.onboardingRepository,
    required this.sessionController,
    SafetyController? safetyController,
    ProfileController? profileController,
    SuggestionController? suggestionController,
    this.chatController,
    this.therapistController,
    this.habitController,
    this.phonePatterns,
    this.breakPrompts,
    this.lifePulse,
    this.moments,
    this.memory,
    this.consentController,
    this.scheduleReminder,
    this.forest,
    this.navigatorKey,
    super.key,
  }) : safetyController =
           safetyController ??
           SafetyController(
             screener: const KeywordSafetyScreener(),
             repository: InMemorySafetyEventRepository(),
           ),
       profileController =
           profileController ??
           ProfileController(repository: InMemoryProfileRepository()),
       suggestionController =
           suggestionController ??
           SuggestionController(
             libraryRepository: AssetActivityLibraryRepository(),
             suggestionRepository: InMemorySuggestionRepository(),
           );

  final OnboardingRepository onboardingRepository;
  final SessionController sessionController;
  final SafetyController safetyController;
  final ProfileController profileController;
  final SuggestionController suggestionController;

  /// Shared with whatever else needs the chat history. When null the shell
  /// creates its own, as it always did.
  final ChatController? chatController;

  /// The user's stored therapist contact. Null in tests that do not need it.
  final TherapistController? therapistController;

  /// The user's habit reminders. Null in tests that do not need it.
  final HabitController? habitController;

  /// The opt-in phone patterns control. Null in tests that do not need it.
  final PhonePatternsController? phonePatterns;

  /// The "anything going on?" question. Null in tests that do not need it.
  final BreakPromptController? breakPrompts;
  final LifePulseController? lifePulse;
  final MomentsController? moments;
  final CompanionMemoryContext? memory;

  /// Where onboarding records the voice and face choices (the app's own in a real run).
  final ConsentController? consentController;

  /// The growing tree on Today and its forest page.
  final ForestController? forest;

  /// Replaces the real reminder scheduling in onboarding (tests).
  final Future<bool> Function(int minutes)? scheduleReminder;

  /// Lets the home-screen widget push the check-in flow from outside the tree.
  final GlobalKey<NavigatorState>? navigatorKey;

  @override
  Widget build(BuildContext context) {
    // Rebuild the theme whenever the user switches palette.
    return AnimatedBuilder(
      animation: profileController,
      builder: (context, _) {
        final palette = SolaceColors.of(
          SolacePaletteId.fromId(profileController.profile.paletteId),
        );
        return MaterialApp(
          title: 'Solace',
          navigatorKey: navigatorKey,
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(palette: palette),
          home: OnboardingGate(
            repository: onboardingRepository,
            sessionController: sessionController,
            safetyController: safetyController,
            profileController: profileController,
            suggestionController: suggestionController,
            chatController: chatController,
            therapistController: therapistController,
            habitController: habitController,
            phonePatterns: phonePatterns,
            breakPrompts: breakPrompts,
            lifePulse: lifePulse,
            moments: moments,
            memory: memory,
            consent: consentController,
            forest: forest,
            scheduleReminder: scheduleReminder,
          ),
        );
      },
    );
  }
}

// Kept as an alias while early integrations migrate to the product name.
typedef MainApp = SolaceApp;
