import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solace_mobile/core/models/chat_conversation_record.dart';
import 'package:solace_mobile/core/models/chat_message_record.dart';
import 'package:solace_mobile/core/models/emotion_result.dart';
import 'package:solace_mobile/core/models/journal_chat_seed.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/core/models/session_record.dart';
import 'package:solace_mobile/core/theme/app_theme.dart';
import 'package:solace_mobile/data/repositories/in_memory_onboarding_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_safety_event_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_session_repository.dart';
import 'package:solace_mobile/features/chat/chat_controller.dart';
import 'package:solace_mobile/features/chat/chat_page.dart';
import 'package:solace_mobile/features/journal/session_detail_page.dart';
import 'package:solace_mobile/features/safety/safety_controller.dart';
import 'package:solace_mobile/features/safety/support_resources_page.dart';
import 'package:solace_mobile/features/sessions/session_controller.dart';
import 'package:solace_mobile/main.dart';
import 'package:solace_mobile/providers/mock/mock_providers.dart';
import 'package:solace_mobile/providers/safety/keyword_safety_screener.dart';
import 'package:solace_mobile/services/companion_websocket_service.dart';
import 'package:solace_mobile/services/pcm_audio_recorder_service.dart';
import 'package:solace_mobile/services/tts_playback_service.dart';

class _JournalSpyWs extends CompanionWebSocketService {
  _JournalSpyWs({
    CompanionConnectionStatus initialStatus =
        CompanionConnectionStatus.connected,
    this.errorMsg,
  }) : _status = initialStatus;

  CompanionConnectionStatus _status;
  String? errorMsg;

  final List<({String text, String? confirmedMood})> journalOpens = [];
  final List<String> textMessages = [];
  int connectCalls = 0;

  final _statusCtrl = StreamController<CompanionConnectionStatus>.broadcast();
  final _llmStart = StreamController<Map<String, dynamic>>.broadcast();
  final _llmChunk = StreamController<Map<String, dynamic>>.broadcast();
  final _llmDone = StreamController<Map<String, dynamic>>.broadcast();

  @override
  CompanionConnectionStatus get status => _status;

  @override
  String? get lastErrorMessage => errorMsg;

  @override
  Stream<CompanionConnectionStatus> get statusStream => _statusCtrl.stream;

  @override
  Stream<Map<String, dynamic>> get llmStartStream => _llmStart.stream;

  @override
  Stream<Map<String, dynamic>> get llmChunkStream => _llmChunk.stream;

  @override
  Stream<Map<String, dynamic>> get llmDoneStream => _llmDone.stream;

  void setStatus(CompanionConnectionStatus next, {String? error}) {
    _status = next;
    errorMsg = error;
    _statusCtrl.add(next);
  }

  void emitSolReply(String text) {
    _llmStart.add({'turn_id': 'jopen_1', 'utterance_id': 'utt_1'});
    _llmChunk.add({
      'delta': text,
      'turn_id': 'jopen_1',
      'utterance_id': 'utt_1',
    });
    _llmDone.add({
      'full_text': text,
      'turn_id': 'jopen_1',
      'utterance_id': 'utt_1',
    });
  }

  void emitSolStartOnly() {
    _llmStart.add({'turn_id': 'jopen_err', 'utterance_id': 'utt_err'});
  }

  void emitSolError() {
    _llmDone.add({
      'error': true,
      'turn_id': 'jopen_err',
      'utterance_id': 'utt_err',
    });
  }

  @override
  Future<void> connect({
    String? customHost,
    int? customPort,
    String? sessionId,
    String? threadId,
    bool allowFallback = false,
  }) async {
    connectCalls++;
    setStatus(CompanionConnectionStatus.connecting);
  }

  @override
  Future<void> sendJournalOpen({
    required String text,
    String? confirmedMood,
    String? turnId,
  }) async {
    journalOpens.add((text: text, confirmedMood: confirmedMood));
  }

  @override
  Future<void> sendTextMessage(
    String text, {
    String? toneHint,
    String? turnId,
    bool simulateStream = true,
  }) async {
    textMessages.add(text);
  }

  @override
  void dispose() {
    _statusCtrl.close();
    _llmStart.close();
    _llmChunk.close();
    _llmDone.close();
    super.dispose();
  }
}

EmotionResult _sampleReading(DateTime ts) => EmotionResult(
  sessionId: 's1',
  modality: EmotionModality.text,
  mood: 'tense or upset',
  confidence: 0.88,
  timestamp: ts,
  modelVersion: 'v1',
  classes: const {'fear': 0.88, 'neutral': 0.12},
);

void main() {
  group('JournalChatSeed.fromSession mood & privacy rules', () {
    final now = DateTime(2026, 4, 15, 19, 30);

    test('includes confirmed model reading mood', () {
      final reading = _sampleReading(now);
      final record = SessionRecord(
        id: 's1',
        createdAt: now,
        mode: CaptureMode.text,
        text: 'Long day, chest felt tight before the call.',
        emotionResults: [reading],
        moodReview: MoodReview.fromReading(
          reading,
          status: MoodReviewStatus.accepted,
          reviewedAt: now,
        ),
      );

      final seed = JournalChatSeed.fromSession(record);
      expect(seed, isNotNull);
      expect(seed!.confirmedMood, 'Tense');
      expect(seed.journalText, 'Long day, chest felt tight before the call.');
    });

    test('includes user-corrected mood', () {
      final reading = _sampleReading(now);
      final record = SessionRecord(
        id: 's1',
        createdAt: now,
        mode: CaptureMode.text,
        text: 'Actually felt calmer afterward.',
        emotionResults: [reading],
        moodReview: MoodReview.fromReading(
          reading,
          status: MoodReviewStatus.corrected,
          correctedMood: 'Steady',
          reviewedAt: now,
        ),
      );

      final seed = JournalChatSeed.fromSession(record);
      expect(seed, isNotNull);
      expect(seed!.confirmedMood, 'Calm');
    });

    test('includes self-reported mood when no model reading exists', () {
      final record = SessionRecord(
        id: 's2',
        createdAt: now,
        mode: CaptureMode.text,
        text: 'Quiet evening walk.',
        mood: 'Quiet',
      );

      final seed = JournalChatSeed.fromSession(record);
      expect(seed, isNotNull);
      expect(seed!.confirmedMood, 'Even');
    });

    test('excludes unconfirmed modelEstimate mood', () {
      final reading = _sampleReading(now);
      final record = SessionRecord(
        id: 's3',
        createdAt: now,
        mode: CaptureMode.text,
        text: 'Unreviewed note.',
        emotionResults: [reading],
      );

      final seed = JournalChatSeed.fromSession(record);
      expect(seed, isNotNull);
      expect(record.moodProvenance, MoodProvenance.modelEstimate);
      expect(seed!.confirmedMood, isNull);
    });

    test('excludes mood when user selected noneFits', () {
      final reading = _sampleReading(now);
      final record = SessionRecord(
        id: 's4',
        createdAt: now,
        mode: CaptureMode.text,
        text: 'Hard to name what I felt.',
        emotionResults: [reading],
        moodReview: MoodReview.fromReading(
          reading,
          status: MoodReviewStatus.noneFits,
          reviewedAt: now,
        ),
      );

      final seed = JournalChatSeed.fromSession(record);
      expect(seed, isNotNull);
      expect(record.moodProvenance, MoodProvenance.noneFits);
      expect(seed!.confirmedMood, isNull);
    });

    test('returns null when entry is blank or awaiting recording', () {
      final blank = SessionRecord(
        id: 's5',
        createdAt: now,
        mode: CaptureMode.text,
        text: '   ',
      );
      final awaiting = SessionRecord(
        id: 's6',
        createdAt: now,
        mode: CaptureMode.voice,
        text: 'Pending',
        awaitingRecording: true,
      );

      expect(JournalChatSeed.fromSession(blank), isNull);
      expect(JournalChatSeed.fromSession(awaiting), isNull);
    });
  });

  group('SessionDetailPage Chat about it action', () {
    testWidgets(
      'shows Chat about it button for text entry and invokes callback',
      (tester) async {
        final controller = SessionController(
          repository: InMemorySessionRepository(),
          emotionAnalyzer: const MockEmotionAnalyzer(),
        );
        final saved = await controller.saveSession(
          mode: CaptureMode.text,
          text: 'Slept poorly and kept overthinking tomorrow.',
          mood: 'Wobbly',
        );

        SessionRecord? tapped;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: SessionDetailPage(
              session: saved,
              onChatAbout: (s) => tapped = s,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final chatBtn = find.byKey(const ValueKey('chat-about-entry'));
        expect(chatBtn, findsOneWidget);
        expect(find.text('Chat about it'), findsOneWidget);

        await tester.ensureVisible(chatBtn);
        await tester.pumpAndSettle();
        await tester.tap(chatBtn);
        await tester.pumpAndSettle();
        expect(tapped?.id, saved.id);
      },
    );

    testWidgets('hides Chat about it button when entry has no text', (
      tester,
    ) async {
      final emptyRecord = SessionRecord(
        id: 'empty_1',
        createdAt: DateTime(2026, 4, 15, 10, 0),
        mode: CaptureMode.voice,
        awaitingRecording: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: SessionDetailPage(session: emptyRecord, onChatAbout: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('chat-about-entry')), findsNothing);
    });

    testWidgets(
      'shows Continue last chat when a linked conversation exists and offers Continue or Start a new chat',
      (tester) async {
        final controller = SessionController(
          repository: InMemorySessionRepository(),
          emotionAnalyzer: const MockEmotionAnalyzer(),
        );
        final saved = await controller.saveSession(
          mode: CaptureMode.text,
          text: 'Replaying that awkward meeting all evening.',
          mood: 'Wobbly',
        );
        final existing = ChatConversationRecord(
          id: 'conv_latest',
          title: 'Replaying that awkward meeting...',
          createdAt: DateTime.now().subtract(const Duration(minutes: 10)),
          updatedAt: DateTime.now().subtract(const Duration(minutes: 5)),
          journalSessionId: saved.id,
          messages: [
            ChatMessageRecord(
              id: 'm1',
              isUser: false,
              text:
                  'That meeting clearly stuck with you. What moment keeps replaying?',
              timestamp: DateTime.now().subtract(const Duration(minutes: 5)),
            ),
          ],
        );

        String? continuedId;
        SessionRecord? startedNew;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: SessionDetailPage(
              session: saved,
              existingChat: existing,
              onContinueChat: (id) => continuedId = id,
              onChatAbout: (s) => startedNew = s,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Continue last chat'), findsOneWidget);
        await tester.ensureVisible(
          find.byKey(const ValueKey('chat-about-entry')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chat-about-entry')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('journal-chat-choice-sheet')),
          findsOneWidget,
        );
        expect(find.text('You already talked about this'), findsOneWidget);

        // Choose "Continue last chat"
        await tester.tap(find.byKey(const ValueKey('journal-chat-continue')));
        await tester.pumpAndSettle();
        expect(continuedId, 'conv_latest');
        expect(startedNew, isNull);

        // Re-open sheet and choose "Start a new chat"
        await tester.ensureVisible(
          find.byKey(const ValueKey('chat-about-entry')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chat-about-entry')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('journal-chat-start-new')));
        await tester.pumpAndSettle();
        expect(startedNew?.id, saved.id);
      },
    );
  });

  group('ChatController journal-linked persistence and latest lookup', () {
    test(
      'persists Sol-opened journal chat, prunes empty draft, and returns latest of multiple chats',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final chat = ChatController(preferences: prefs);
        await chat.load();

        // 1. Offline bounce (zero messages) is pruned and not returned.
        chat.startNewConversation(
          journalSessionId: 'journal_1',
          initialTitle: 'Offline bounce note',
        );
        chat.pruneEmptyConversations();
        expect(chat.latestConversationForJournal('journal_1'), isNull);

        // 2. First Sol-opened journal chat (only Sol spoke so far) survives prune & reload.
        final first = chat.startNewConversation(
          journalSessionId: 'journal_1',
          initialTitle: 'Heavy evening after work',
        );
        await chat.addMessage(
          ChatMessageRecord(
            id: 'sol_1',
            isUser: false,
            text: 'Sounds like work took a lot out of you today.',
            timestamp: DateTime.now(),
          ),
        );
        chat.pruneEmptyConversations();
        expect(chat.latestConversationForJournal('journal_1')?.id, first.id);

        // Reload from prefs to verify journalSessionId & Sol-only chat persist.
        final reloaded = ChatController(preferences: prefs);
        await reloaded.load();
        expect(
          reloaded.latestConversationForJournal('journal_1')?.id,
          first.id,
        );

        // 3. Second chat started from same journal becomes the latest one.
        await Future<void>.delayed(const Duration(milliseconds: 5));
        final second = reloaded.startNewConversation(
          journalSessionId: 'journal_1',
          initialTitle: 'Heavy evening after work',
        );
        await reloaded.addMessage(
          ChatMessageRecord(
            id: 'sol_2',
            isUser: false,
            text: 'Coming back to that evening—what feels different now?',
            timestamp: DateTime.now(),
          ),
        );
        expect(
          reloaded.latestConversationForJournal('journal_1')?.id,
          second.id,
        );
        expect(reloaded.conversations.length, 2);

        // Deleting the latest falls back to the earlier chat from the same journal.
        await reloaded.deleteConversation(second.id);
        expect(
          reloaded.latestConversationForJournal('journal_1')?.id,
          first.id,
        );
      },
    );
  });

  group('ChatPage Sol-initiated journal opener', () {
    Future<(_JournalSpyWs, ChatController)> pumpSeededChat(
      WidgetTester tester, {
      required JournalChatSeed seed,
      CompanionConnectionStatus initialStatus =
          CompanionConnectionStatus.connected,
      String? errorMsg,
    }) async {
      final ws = _JournalSpyWs(
        initialStatus: initialStatus,
        errorMsg: errorMsg,
      );
      final recorder = PcmAudioRecorderService(isMock: true);
      final tts = TtsPlaybackService(webSocketService: ws, isMock: true);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final chat = ChatController(preferences: prefs);
      await chat.load();
      chat.startNewConversation();
      final safety = SafetyController(
        screener: const KeywordSafetyScreener(),
        repository: InMemorySafetyEventRepository(),
      );

      tester.view.physicalSize = const Size(1440, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tts.dispose();
        recorder.dispose();
        ws.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: ChatPage(
            safetyController: safety,
            chatController: chat,
            webSocketService: ws,
            audioRecorderService: recorder,
            ttsPlaybackService: tts,
            autoConnect: false,
            journalSeed: seed,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      return (ws, chat);
    }

    testWidgets(
      'connected flow dispatches journal.open once and renders Sol opening without a fake user bubble',
      (tester) async {
        final seed = JournalChatSeed(
          sessionId: 's1',
          journalText:
              'Felt drained after trying to keep everyone happy today.',
          entryDate: DateTime.now(),
          confirmedMood: 'Tender',
        );

        final (ws, chat) = await pumpSeededChat(tester, seed: seed);

        expect(
          find.byKey(const ValueKey('journal-seed-banner')),
          findsOneWidget,
        );
        expect(find.text('Tender'), findsOneWidget);
        expect(ws.journalOpens.length, 1);
        expect(ws.journalOpens.first.text, seed.journalText);
        expect(ws.journalOpens.first.confirmedMood, 'Tender');

        ws.emitSolReply(
          'Carrying everyone else all day sounds exhausting. Which moment felt heaviest?',
        );
        await tester.pumpAndSettle();

        expect(
          find.text(
            'Carrying everyone else all day sounds exhausting. Which moment felt heaviest?',
          ),
          findsOneWidget,
        );
        final stored = chat.activeConversation!.messages;
        expect(stored.length, 1);
        expect(stored.first.isUser, isFalse);

        // Reconnecting later must NOT replay journal.open once Sol has replied.
        ws.setStatus(CompanionConnectionStatus.disconnected);
        await tester.pump();
        ws.setStatus(CompanionConnectionStatus.connected);
        await tester.pump();
        expect(ws.journalOpens.length, 1);
      },
    );

    testWidgets(
      'offline or auth error shows recovery card and Try again dispatches once reconnected',
      (tester) async {
        final seed = JournalChatSeed(
          sessionId: 's2',
          journalText: 'Could not focus on my project today.',
          entryDate: DateTime.now(),
        );

        final (ws, _) = await pumpSeededChat(
          tester,
          seed: seed,
          initialStatus: CompanionConnectionStatus.error,
          errorMsg: 'Pairing key expired. Scan the QR code again.',
        );

        expect(
          find.byKey(const ValueKey('journal-seed-banner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('journal-opener-error-card')),
          findsOneWidget,
        );
        expect(
          find.text('Pairing key expired. Scan the QR code again.'),
          findsOneWidget,
        );
        // Should not stack a duplicate offline banner above the recovery card.
        expect(find.byKey(const ValueKey('chat-offline-banner')), findsNothing);
        expect(ws.journalOpens, isEmpty);

        await tester.tap(find.byKey(const ValueKey('journal-opener-retry')));
        await tester.pump();
        expect(ws.connectCalls, 1);

        ws.setStatus(CompanionConnectionStatus.connected);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(ws.journalOpens.length, 1);
        expect(ws.journalOpens.first.confirmedMood, isNull);
        expect(
          find.byKey(const ValueKey('journal-opener-error-card')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'crisis journal text triggers SupportResourcesPage and sends zero journal.open messages',
      (tester) async {
        final seed = JournalChatSeed(
          sessionId: 's3',
          journalText: 'I want to kill myself tonight.',
          entryDate: DateTime.now(),
        );

        final (ws, _) = await pumpSeededChat(tester, seed: seed);
        await tester.pumpAndSettle();

        expect(ws.journalOpens, isEmpty);
        // SupportResourcesPage is pushed over ChatPage.
        expect(find.byType(SupportResourcesPage), findsOneWidget);
      },
    );

    testWidgets(
      'manual message typed while offline suppresses duplicate journal.open on reconnect',
      (tester) async {
        final seed = JournalChatSeed(
          sessionId: 's4',
          journalText: 'Tough morning before class.',
          entryDate: DateTime.now(),
        );

        final (ws, _) = await pumpSeededChat(
          tester,
          seed: seed,
          initialStatus: CompanionConnectionStatus.disconnected,
        );
        expect(ws.journalOpens, isEmpty);

        await tester.enterText(
          find.byType(TextField),
          'I want to start here instead',
        );
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await tester.pumpAndSettle();

        ws.setStatus(CompanionConnectionStatus.connected);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(ws.journalOpens, isEmpty);
      },
    );

    testWidgets(
      'LLM stream error on journal.open shows recovery card and Try again re-dispatches cleanly',
      (tester) async {
        final seed = JournalChatSeed(
          sessionId: 's5',
          journalText: 'Stressful deadline this week.',
          entryDate: DateTime.now(),
        );

        final (ws, _) = await pumpSeededChat(tester, seed: seed);
        expect(ws.journalOpens.length, 1);

        ws.emitSolStartOnly();
        await tester.pump();
        ws.emitSolError();
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('journal-opener-error-card')),
          findsOneWidget,
        );
        expect(find.text("Sol couldn't open this entry"), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('journal-opener-retry')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(ws.journalOpens.length, 2);
      },
    );

    testWidgets(
      'disconnect right after llm_start cleans up empty streaming bubble and retries on reconnect',
      (tester) async {
        final seed = JournalChatSeed(
          sessionId: 's6',
          journalText: 'Long commute home tonight.',
          entryDate: DateTime.now(),
        );

        final (ws, _) = await pumpSeededChat(tester, seed: seed);
        expect(ws.journalOpens.length, 1);

        ws.emitSolStartOnly();
        await tester.pump();
        ws.setStatus(CompanionConnectionStatus.disconnected);
        await tester.pumpAndSettle();

        // Empty zombie streaming bubble removed -> recovery card shown cleanly.
        expect(
          find.byKey(const ValueKey('journal-opener-error-card')),
          findsOneWidget,
        );

        ws.setStatus(CompanionConnectionStatus.connected);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(ws.journalOpens.length, 2);
      },
    );
  });

  group('AppShell double-back to exit', () {
    testWidgets(
      'back on non-Home tab returns to Home; first back on Home warns, second exits',
      (tester) async {
        final sessionController = SessionController(
          repository: InMemorySessionRepository(),
          emotionAnalyzer: const MockEmotionAnalyzer(),
        );
        final onboardingRepository = InMemoryOnboardingRepository();
        await onboardingRepository.complete();

        var systemPopCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'SystemNavigator.pop') {
                systemPopCalls++;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        await tester.pumpWidget(
          SolaceApp(
            onboardingRepository: onboardingRepository,
            sessionController: sessionController,
          ),
        );
        await tester.pumpAndSettle();

        // Switch to Journal tab.
        await tester.tap(find.bySemanticsLabel('Journal'));
        await tester.pumpAndSettle();

        // Back from Journal should return to Home, not show exit toast or pop app.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Press back again to exit'), findsNothing);
        expect(systemPopCalls, 0);

        // First back on Home shows the SnackBar and does not exit.
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('Press back again to exit'), findsOneWidget);
        expect(systemPopCalls, 0);

        // Second back within 2 seconds exits via SystemNavigator.pop.
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(systemPopCalls, 1);
      },
    );
  });
}
