import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solace_mobile/core/theme/app_theme.dart';
import 'package:solace_mobile/data/repositories/in_memory_safety_event_repository.dart';
import 'package:solace_mobile/features/call/call_page.dart';
import 'package:solace_mobile/features/chat/chat_controller.dart';
import 'package:solace_mobile/features/chat/chat_page.dart';
import 'package:solace_mobile/features/safety/safety_controller.dart';
import 'package:solace_mobile/providers/safety/keyword_safety_screener.dart';
import 'package:solace_mobile/services/companion_websocket_service.dart';
import 'package:solace_mobile/services/pcm_audio_recorder_service.dart';
import 'package:solace_mobile/services/phone_transcriber.dart';
import 'package:solace_mobile/services/tts_playback_service.dart';

class _SpyWs extends CompanionWebSocketService {
  final List<String> textMessages = [];
  int audioStarts = 0;
  int audioChunks = 0;
  int audioEnds = 0;

  final _llmChunk = StreamController<Map<String, dynamic>>.broadcast();
  final _llmDone = StreamController<Map<String, dynamic>>.broadcast();

  @override
  CompanionConnectionStatus get status => CompanionConnectionStatus.connected;

  @override
  Stream<Map<String, dynamic>> get llmChunkStream => _llmChunk.stream;

  @override
  Stream<Map<String, dynamic>> get llmDoneStream => _llmDone.stream;

  void emitChunk(String delta) => _llmChunk.add({'delta': delta});
  void emitDone(String full) => _llmDone.add({'full_text': full});

  @override
  void dispose() {
    _llmChunk.close();
    _llmDone.close();
    super.dispose();
  }

  @override
  Future<void> sendTextMessage(
    String text, {
    String? turnId,
    bool simulateStream = true,
  }) async {
    textMessages.add(text);
  }

  @override
  Future<void> sendAudioStart({
    required String turnId,
    int sampleRate = 16000,
    int channels = 1,
    int frameMs = 100,
    String mode = 'voice_note',
  }) async {
    audioStarts++;
  }

  @override
  void sendAudioChunk(Uint8List chunk, {bool framed = false}) {
    audioChunks++;
  }

  @override
  Future<void> sendAudioEnd({
    required String turnId,
    int durationMs = 0,
    bool clientVadEndpoint = true,
  }) async {
    audioEnds++;
  }
}

class _FakePhoneTranscriber extends PhoneTranscriber {
  _FakePhoneTranscriber(this.words) : super(files: const WhisperModelFiles('none'));
  final String words;
  int calls = 0;

  @override
  Future<String?> transcribe(Uint8List pcm16) async {
    calls++;
    return words;
  }
}

void main() {
  late bool Function()? prevEmotion;

  setUp(() {
    prevEmotion = CompanionWebSocketService.emotionProvider;
  });

  tearDown(() {
    CompanionWebSocketService.emotionProvider = prevEmotion;
  });

  Future<(_SpyWs, PcmAudioRecorderService)> pumpChat(
    WidgetTester tester, {
    required bool emotionConsented,
    Future<PhoneTranscriber?> Function()? transcriberFor,
  }) async {
    CompanionWebSocketService.emotionProvider = () => emotionConsented;
    final ws = _SpyWs();
    final recorder = PcmAudioRecorderService(
      isMock: true,
      mockSpeechMs: 600000,
      mockSilenceMs: 20,
    );
    final tts = TtsPlaybackService(webSocketService: ws, isMock: true);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final chat = ChatController(preferences: prefs);
    await chat.load();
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
          transcriberFor: transcriberFor,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (ws, recorder);
  }

  testWidgets(
    'when Notice how I sound is off and no offline model is installed, mic prompts to download and sends zero audio',
    (tester) async {
      final (ws, _) = await pumpChat(
        tester,
        emotionConsented: false,
        transcriberFor: () async => null,
      );

      await tester.tap(find.byIcon(Icons.mic_rounded));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('offline-speech-required-sheet')),
        findsOneWidget,
      );
      expect(find.text('Download offline speech model'), findsOneWidget);
      expect(ws.audioStarts, 0);
      expect(ws.audioChunks, 0);
      expect(ws.audioEnds, 0);

      await tester.tap(find.byKey(const ValueKey('offline-speech-cancel')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('offline-speech-required-sheet')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'when Notice how I sound is off and offline model IS installed, voice message transcribes locally and sends only text',
    (tester) async {
      final transcriber = _FakePhoneTranscriber('Feeling calmer after tea.');
      final (ws, _) = await pumpChat(
        tester,
        emotionConsented: false,
        transcriberFor: () async => transcriber,
      );

      // Tap mic to start local-only recording (no audio chunks leave the phone), then send.
      final micCenter = tester.getCenter(find.byIcon(Icons.mic_rounded));
      final gesture = await tester.startGesture(micCenter);
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Lock').evaluate().isNotEmpty) {
        await tester.tap(find.text('Lock'));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(ws.audioStarts, 0);
      expect(ws.audioChunks, 0);

      // Tap send button in the locked recording bar.
      await tester.tap(find.byKey(const ValueKey('recording-send')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(transcriber.calls, 1);
      expect(ws.audioStarts, 0);
      expect(ws.audioChunks, 0);
      expect(ws.audioEnds, 0);
      expect(ws.textMessages, ['Feeling calmer after tea.']);
    },
  );

  testWidgets(
    'when Notice how I sound is off, tapping Call discloses server STT with emotion strictly off before continuing',
    (tester) async {
      await pumpChat(
        tester,
        emotionConsented: false,
        transcriberFor: () async => null,
      );

      await tester.tap(find.byKey(const ValueKey('chat-call')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('call-audio-notice-sheet')), findsOneWidget);
      expect(find.textContaining('emotion analysis is strictly turned off'), findsOneWidget);

      // Cancelling stays on Chat.
      await tester.tap(find.byKey(const ValueKey('call-audio-cancel')));
      await tester.pumpAndSettle();
      expect(find.byType(CallPage), findsNothing);

      // Continuing opens CallPage.
      await tester.tap(find.byKey(const ValueKey('chat-call')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('call-audio-continue')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CallPage), findsOneWidget);
    },
  );

  testWidgets(
    'when Notice how I sound is on, tapping Call proceeds directly without the offline notice sheet',
    (tester) async {
      await pumpChat(
        tester,
        emotionConsented: true,
        transcriberFor: () async => null,
      );

      await tester.tap(find.byKey(const ValueKey('chat-call')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('call-audio-notice-sheet')), findsNothing);
      expect(find.byType(CallPage), findsOneWidget);
    },
  );

  testWidgets(
    'sending a text message shows Sol typing indicator until the first reply chunk streams in',
    (tester) async {
      final (ws, _) = await pumpChat(
        tester,
        emotionConsented: true,
        transcriberFor: () async => null,
      );

      await tester.enterText(find.byType(TextField), 'Hello Sol');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(ws.textMessages, ['Hello Sol']);
      expect(find.byKey(const ValueKey('chat-typing-indicator')), findsOneWidget);
      expect(find.text('Sol is thinking…'), findsOneWidget);

      ws.emitChunk('Hi there');
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('chat-typing-indicator')), findsNothing);
      expect(find.textContaining('Hi there'), findsOneWidget);

      ws.emitDone('Hi there');
      await tester.pump();
      await tester.pump();
    },
  );
}
