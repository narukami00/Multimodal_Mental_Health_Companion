import 'package:solace_mobile/core/models/journal_chat_seed.dart';
import 'package:solace_mobile/core/models/session_record.dart';
import 'package:solace_mobile/domain/insights/mood_insights.dart';
import 'package:solace_mobile/domain/rhythm/rhythm_summary.dart';
import 'package:solace_mobile/features/checkin/text_check_in_page.dart';
import 'package:solace_mobile/features/journal/session_detail_page.dart';
import 'package:solace_mobile/features/journal/journal_ui.dart';
import 'dart:async';
import 'package:solace_mobile/services/edge_pack.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/consent.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/data/repositories/in_memory_consent_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_safety_event_repository.dart';
import 'package:solace_mobile/data/repositories/in_memory_session_repository.dart';
import 'package:solace_mobile/features/consent/consent_controller.dart';
import 'package:solace_mobile/features/journal/journal_capture_page.dart';
import 'package:solace_mobile/features/safety/safety_controller.dart';
import 'package:solace_mobile/features/safety/support_resources_page.dart';
import 'package:solace_mobile/features/sessions/session_controller.dart';
import 'package:solace_mobile/providers/safety/keyword_safety_screener.dart';
import 'package:solace_mobile/providers/local/local_emotion_analyzer.dart';
import 'package:solace_mobile/services/face_reader.dart';
import 'package:solace_mobile/services/journal_analysis_client.dart';
import 'package:solace_mobile/services/pcm_audio_recorder_service.dart';
import 'package:solace_mobile/services/pending_recordings.dart';
import 'package:solace_mobile/services/phone_transcriber.dart';
import 'package:solace_mobile/services/video_frame_service.dart';

const _answer = <String, dynamic>{
  'transcript': 'I had a long day and I feel tired.',
  'safety': null,
  'confidence': 0.9,
  'duration_s': 3.0,
  'emotion': {
    'pattern': 'AT',
    'mood': 'low or tired',
    'tier': 'clear',
    'valence': -0.6,
    'arousal': -0.4,
    'model_version': 'test',
    'estimate': {
      'l7': {'sad': 0.5, 'neutral': 0.3, 'happy': 0.2},
      'lv': {'negative': 0.7, 'neutral': 0.2, 'positive': 0.1},
      'la': {'low': 0.6, 'mid': 0.3, 'high': 0.1},
    },
  },
};

class _LocalModel extends JournalAnalysisClient {
  int attempts = 0;
  bool reachable = true;
  Map<String, dynamic> body = _answer;
  final requests = <String>[];
  _LocalModel client() => this;
  @override
  Future<JournalAnalysis?> analyzeText(String id, String text) async {
    attempts++;
    requests.add('text');
    return reachable ? JournalAnalysis.fromJson(body) : null;
  }

  @override
  Future<bool> stageLocalFaceFeatures(String id, Float32List vector) async {
    requests.add('face');
    return true;
  }

  @override
  Future<JournalAnalysis?> analyzeAudio(
    String id,
    Uint8List pcm, {
    bool faceRead = false,
    int sampleRate = 16000,
    String? words,
  }) async {
    requests.add(faceRead ? 'audio+face' : 'audio');
    return reachable ? JournalAnalysis.fromJson(body) : null;
  }
}

/// A phone that "hears" a fixed sentence, standing in for the real speech model.
class _FakePhone extends PhoneTranscriber {
  _FakePhone(this.words) : super(files: const WhisperModelFiles('none'));
  final String? words;
  @override
  Future<String?> transcribe(Uint8List pcm16) async => words;
}

/// A camera that hands over frames when the test says so.
class _Camera implements FrameSource {
  final _controller = StreamController<Uint8List>.broadcast();
  int starts = 0;

  /// A real (1 x 1 pixel) image: the page shows each frame as a preview.
  static final _png = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
    ),
  );
  void shoot() => _controller.add(_png);
  @override
  Stream<Uint8List> get frames => _controller.stream;
  @override
  Future<bool> start() async {
    starts++;
    return true;
  }

  @override
  Future<void> stop() async {}
}

/// A phone that reads the face itself: every frame counts, and the pooled numbers are all 0.5.
class _FakeFaceReader extends FaceReader {
  _FakeFaceReader({this.startWorks = true})
    : super(runner: _NoRunner());

  final bool startWorks;
  final bool enoughFrames = true;
  int frames = 0;
  int starts = 0;
  int closes = 0;

  @override
  Future<bool> start(String directory) async {
    starts++;
    return startWorks;
  }

  @override
  Future<FaceReading?> addJpeg(Uint8List jpeg) async {
    frames++;
    return const FaceReading(found: true, usable: true);
  }

  @override
  Float32List? pooled() =>
      enoughFrames ? Float32List.fromList(List.filled(1400, 0.5)) : null;

  @override
  Future<void> close() async => closes++;
}

class _NoRunner implements FaceModelRunner {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _NoSource implements FrameSource {
  @override
  Stream<Uint8List> get frames => const Stream.empty();
  @override
  Future<bool> start() async => true;
  @override
  Future<void> stop() async {}
}

void main() {
  late ConsentController consent;
  late SessionController sessions;
  late SafetyController safety;
  late _LocalModel model;

  setUp(() async {
    consent = ConsentController(repository: InMemoryConsentRepository());
    await consent.load();
    model = _LocalModel();
    EdgePack.instance.directory = 'fake';
    addTearDown(() => EdgePack.instance.directory = null);
    sessions = SessionController(
      repository: InMemorySessionRepository(),
      emotionAnalyzer: LocalEmotionAnalyzer(
        client: model.client(),
        consentGranted: () => consent.isGranted(ConsentKey.emotionEstimate),
      ),
    );
    safety = SafetyController(
      screener: const KeywordSafetyScreener(),
      repository: InMemorySafetyEventRepository(),
    );
  });

  test(
    'private status survives reload and blocks retries, chat and memory even with global consent',
    () async {
      await consent.grant(ConsentKey.emotionEstimate);
      final offered = <String>[];
      sessions.onSaved = (entry) => offered.add(entry.id);
      final entry = await sessions.saveSession(
        mode: CaptureMode.text,
        text: 'Local only',
        isPrivate: true,
        at: DateTime(2026, 12, 13, 12),
      );
      await sessions.load();
      final restored = SessionRecord.fromMap({
        ...entry.toMap(),
        'awaiting': {'audio': true, 'face': true},
      });
      expect(restored.copyWith().isPrivate, isTrue);
      expect(restored.awaitingRecording, isFalse);
      expect(restored.awaitingFace, isFalse);
      expect(JournalChatSeed.fromSession(restored), isNull);
      expect(offered, isEmpty);
      expect(sessions.unread, isEmpty);
      expect(sessions.awaitingRecordings, isEmpty);
      expect(await sessions.reanalyze(restored), isNull);
      expect(await sessions.reanalyzeUnread(), 0);
      expect(model.attempts, 0);
      final strip = moodStrip(sessions.sessions, entry.createdAt);
      expect(strip.last.privateEntries.single.id, entry.id);
      expect(strip.last.unread, isEmpty);
      expect(strip.last.moods, isEmpty);
      expect(moodStripSummary(strip), contains('Private'));
      final rhythm = summariseRhythm(
        sessions: sessions.sessions,
        restDays: {},
        suggestions: [],
        now: entry.createdAt,
      );
      expect(rhythm.days.last.hasPrivate, isTrue);
      expect(rhythm.checkInCount, 1);
      await sessions.saveSession(
        mode: CaptureMode.text,
        text: 'Ordinary entry',
        at: entry.createdAt.add(const Duration(microseconds: 1)),
      );
      expect(model.requests, hasLength(1));
      expect(offered, hasLength(1));
      final mixed = moodStrip(sessions.sessions, entry.createdAt).last;
      expect(mixed.privateEntries, hasLength(1));
      expect(mixed.moods, ['Tender']);
      expect(mixed.unread, isEmpty);
      expect(sessions.sessions, hasLength(2));
    },
  );

  testWidgets(
    'private text bypasses server and offers no read or chat action',
    (tester) async {
      await consent.grant(ConsentKey.emotionEstimate);
      await tester.pumpWidget(
        MaterialApp(
          home: TextCheckInPage(
            sessionController: sessions,
            safetyController: safety,
          ),
        ),
      );
      final toggle = find.byKey(const ValueKey('private-journal'));
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'A quiet evening');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('text-check-in-save')));
      await tester.pumpAndSettle();
      expect(find.text('Private'), findsOneWidget);
      expect(sessions.sessions.single.isPrivate, isTrue);
      expect(model.requests, isEmpty);
      await tester.pumpWidget(
        MaterialApp(
          home: SessionDetailPage(
            session: sessions.sessions.single,
            onReanalyze: sessions.reanalyze,
            onChatAbout: (_) => fail('private chat'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Private'), findsOneWidget);
      expect(find.byKey(const ValueKey('reanalyze')), findsNothing);
      expect(find.byKey(const ValueKey('no-reading')), findsNothing);
    },
  );

  group('typed entries', () {
    test(
      'are read by the model only with the persons consent, and never invented',
      () async {
        final without = await sessions.saveSession(
          mode: CaptureMode.text,
          text: 'I feel tired.',
        );
        expect(without.reading, isNull); // no consent: saved without a reading
        expect(model.requests, isEmpty);

        await consent.grant(ConsentKey.emotionEstimate);
        final withConsent = await sessions.saveSession(
          mode: CaptureMode.text,
          text: 'I feel tired.',
        );
        expect(withConsent.reading?.mood, 'low or tired');
        expect(withConsent.effectiveMood, 'Tender');

        model.reachable = false;
        final offline = await sessions.saveSession(
          mode: CaptureMode.text,
          text: 'And again.',
        );
        expect(
          offline.reading,
          isNull,
        ); // the server is away: no reading, no fake one
      },
    );

    test(
      'earlier entries can be read afterwards, one by one, and stop when the server goes away',
      () async {
        await sessions.saveSession(mode: CaptureMode.text, text: 'one');
        await Future<void>.delayed(
          const Duration(milliseconds: 2),
        ); // entry ids are microsecond timestamps
        await sessions.saveSession(mode: CaptureMode.voice, text: 'two');
        expect(sessions.unread, hasLength(2));
        await consent.grant(ConsentKey.emotionEstimate);
        expect(await sessions.reanalyzeUnread(), 2);
        expect(sessions.unread, isEmpty);
        expect(sessions.sessions.every((s) => s.reading != null), isTrue);

        model.reachable = false;
        await Future<void>.delayed(const Duration(milliseconds: 2));
        await sessions.saveSession(
          mode: CaptureMode.text,
          text: 'three',
        ); // saved while the server is away: no reading
        expect(
          await sessions.reanalyzeUnread(),
          0,
        ); // unreachable: nothing changed, nothing broken
        expect(sessions.unread, hasLength(1));
      },
    );
  });

  group('the voice journal', () {
    Future<void> pump(
      WidgetTester tester, {
      CaptureMode mode = CaptureMode.voice,
      PhoneTranscriber? phone,
      bool noModel = false,
      FrameSource? frames,
      FaceReader? faceReader,
      Future<String?> Function()? phoneFaceDirectory,
    }) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: JournalCapturePage(
            mode: mode,
            sessionController: sessions,
            safetyController: safety,
            consentController: consent,
            client: model.client(),
            recorder: PcmAudioRecorderService(
              isMock: true,
              mockSpeechMs: 600000,
              mockSilenceMs: 20,
            ),
            frameSource: frames ?? _NoSource(),
            transcriberFor: noModel
                ? () async => null
                : () async => phone ?? _FakePhone("Test recording"),
            faceReader: faceReader,
            phoneFaceDirectory:
                phoneFaceDirectory ??
                (faceReader == null ? null : () async => null),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('Back during recording offers keep or discard without saving', (
      tester,
    ) async {
      await consent.grant(ConsentKey.emotionEstimate);
      await pump(tester);
      await tester.tap(find.byKey(const ValueKey('journal-start')));
      for (
        var i = 0;
        i < 20 && find.byKey(const ValueKey('journal-stop')).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(find.byKey(const ValueKey('journal-back')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Keep recording'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('journal-stop')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Discard recording'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(sessions.sessions, isEmpty);
      expect(find.byKey(const ValueKey('journal-start')), findsOneWidget);
    });

    /// Stops a mock recording while the server is away, and waits for the phone to keep it.
    Future<void> recordLocally(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('journal-start')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      ); // the page first looks for a phone speech model
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.byKey(const ValueKey('journal-stop')));
      await tester.pump(const Duration(milliseconds: 300));
      for (
        var i = 0;
        i < 20 &&
            find.byKey(const ValueKey('journal-saved')).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    SessionController withPendingStore() {
      final dir = Directory.systemTemp.createTempSync('journal_phone_');
      addTearDown(() => dir.deleteSync(recursive: true));
      return SessionController(
        repository: InMemorySessionRepository(),
        emotionAnalyzer: LocalEmotionAnalyzer(
          client: model.client(),
          consentGranted: () => true,
        ),
        pendingRecordings: PendingRecordings(directory: () async => dir),
      );
    }

    testWidgets(
      'private video with no local model never opens the camera or queues a recording',
      (tester) async {
        final camera = _Camera();
        await consent.grant(ConsentKey.emotionEstimate);
        await pump(
          tester,
          mode: CaptureMode.video,
          frames: camera,
          noModel: true,
        );
        await tester.tap(find.byKey(const ValueKey('private-journal')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('journal-start')));
        await tester.pump();
        expect(find.textContaining('Install speech models'), findsOneWidget);
        expect(sessions.sessions, isEmpty);
        expect(camera.starts, 0);
        expect(model.attempts, 0);
      },
    );

    for (final mode in [CaptureMode.voice, CaptureMode.video]) {
      testWidgets(
        'private $mode uses local speech and never sends frames, audio or text',
        (tester) async {
          sessions = withPendingStore();
          await consent.grant(ConsentKey.emotionEstimate);
          await consent.grant(ConsentKey.faceFeatures);
          final camera = _Camera();
          await pump(
            tester,
            mode: mode,
            phone: _FakePhone('On this device'),
            frames: camera,
          );
          await tester.tap(find.byKey(const ValueKey('private-journal')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('journal-start')));
          await tester.pump(const Duration(milliseconds: 300));
          if (mode == CaptureMode.video) {
            expect(camera.starts, 1);
            camera.shoot();
          }
          await tester.pump(const Duration(seconds: 3));
          await tester.tap(find.byKey(const ValueKey('journal-stop')));
          await tester.pump(const Duration(milliseconds: 400));
          expect(sessions.sessions.single.isPrivate, isTrue);
          expect(sessions.sessions.single.text, 'On this device');
          expect(sessions.unread, isEmpty);
          expect(sessions.awaitingRecordings, isEmpty);
          expect(model.attempts, 0);
          expect(consent.isGranted(ConsentKey.emotionEstimate), isTrue);
          await tester.tap(find.text('Record another'));
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<SwitchListTile>(
                  find.byKey(const ValueKey('private-journal')),
                )
                .value,
            isFalse,
          );
        },
      );
    }

    testWidgets(
      'failed local inference keeps the transcript without creating an upload job',
      (tester) async {
        sessions = withPendingStore();
        await consent.grant(ConsentKey.emotionEstimate);
        model.reachable = false;
        await pump(tester, phone: _FakePhone('Keep my words.'));
        await recordLocally(tester);
        expect(sessions.sessions.single.text, 'Keep my words.');
        expect(sessions.awaitingRecordings, isEmpty);
        expect(sessions.sessions.single.hasReading, isFalse);
      },
    );

    testWidgets(
      'declining the emotion reading still lets the phone write the words down privately: nothing is sent',
      (tester) async {
        await pump(tester, phone: _FakePhone('Just for me.'));
        await tester.tap(find.byKey(const ValueKey('journal-start')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump(const Duration(milliseconds: 500));
        for (
          var i = 0;
          i < 20 &&
              find.byKey(const ValueKey('consent-decline')).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.byKey(const ValueKey('consent-decline')));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        for (
          var i = 0;
          i < 20 &&
              find.byKey(const ValueKey('journal-stop')).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pump(const Duration(seconds: 3));
        await tester.tap(find.byKey(const ValueKey('journal-stop')));
        for (
          var i = 0;
          i < 20 &&
              find
                  .text(
                    'Written down on this phone. Nothing was sent anywhere.',
                  )
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(
          find.text('Written down on this phone. Nothing was sent anywhere.'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('journal-see-reading')), findsNothing);
        expect(model.requests, isEmpty);
        expect(sessions.sessions.single.text, 'Just for me.');
        expect(sessions.sessions.single.reading, isNull);
      },
    );

    testWidgets(
      'crisis words the phone wrote down open Support at once, even with no server',
      (tester) async {
        sessions = withPendingStore();
        await consent.grant(ConsentKey.emotionEstimate);
        model.reachable = false;
        await pump(tester, phone: _FakePhone('I want to die'));
        await recordLocally(tester);
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.byType(SupportResourcesPage), findsOneWidget);
        expect(
          sessions.sessions.single.text,
          'I want to die',
        ); // and the entry is still kept
      },
    );

    testWidgets('missing speech model stops capture before recording', (
      tester,
    ) async {
      await consent.grant(ConsentKey.emotionEstimate);
      await pump(tester, noModel: true);
      await tester.tap(find.byKey(const ValueKey('journal-start')));
      await tester.pump();
      expect(find.textContaining('Install speech models'), findsOneWidget);
      expect(sessions.sessions, isEmpty);
    });

    testWidgets(
      'a portrait video journal combines local face measurements and audio',
      (tester) async {
        await consent.grant(ConsentKey.emotionEstimate);
        await consent.grant(ConsentKey.faceFeatures);
        final camera = _Camera();
        final reader = _FakeFaceReader();
        await pump(
          tester,
          mode: CaptureMode.video,
          frames: camera,
          faceReader: reader,
          phoneFaceDirectory: () async => '/models',
        );
        final preview = tester.getSize(
          find.byKey(const ValueKey('journal-portrait-preview')),
        );
        expect(preview.aspectRatio, closeTo(.75, .001));
        await tester.tap(find.byKey(const ValueKey('journal-start')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        ); // the page first looks for a phone speech model
        for (var i = 0; i < 20 && reader.starts == 0; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pump(const Duration(seconds: 1));
        camera.shoot();
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.byKey(const ValueKey('journal-stop')));
        for (
          var i = 0;
          i < 30 &&
              find.byKey(const ValueKey('journal-saved')).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(reader.starts, 1);
        expect(reader.frames, 1); // the frame was read on the phone...
        expect(model.requests, ['face', 'audio+face']);
        expect(find.byKey(const ValueKey('journal-saved')), findsOneWidget);
      },
    );

    testWidgets('when camera models fail only the audio is analyzed', (
      tester,
    ) async {
      await consent.grant(ConsentKey.emotionEstimate);
      await consent.grant(ConsentKey.faceFeatures);
      final camera = _Camera();
      final reader = _FakeFaceReader(startWorks: false);
      await pump(
        tester,
        mode: CaptureMode.video,
        frames: camera,
        faceReader: reader,
        phoneFaceDirectory: () async => '/models',
      );
      await tester.tap(find.byKey(const ValueKey('journal-start')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      ); // the page first looks for a phone speech model
      for (var i = 0; i < 20 && reader.starts == 0; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(seconds: 1));
      camera.shoot();
      await tester.pump(const Duration(seconds: 2));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.tap(find.byKey(const ValueKey('journal-stop')));
      for (
        var i = 0;
        i < 30 &&
            find.byKey(const ValueKey('journal-saved')).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(reader.frames, 0);
      expect(model.requests, ['audio']);
    });

    testWidgets(
      'declining face consent in video journal keeps camera hardware closed and records voice only',
      (tester) async {
        await consent.grant(ConsentKey.emotionEstimate);
        final camera = _Camera();
        await pump(tester, mode: CaptureMode.video, frames: camera);

        await tester.tap(find.byKey(const ValueKey('journal-start')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Let Sol read your face?'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('face-decline')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.byKey(const ValueKey('journal-waveform')), findsOneWidget);
        expect(
          camera.starts,
          0,
          reason: 'camera hardware must not open when face consent is declined',
        );
        expect(consent.isGranted(ConsentKey.faceFeatures), isFalse);
        expect(
          find.text('Camera stays off — recording voice only.'),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('journal-stop')));
        await tester.pump(const Duration(milliseconds: 300));
      },
    );

    testWidgets(
      'before starting it offers something to talk about, not a blank screen',
      (tester) async {
        await pump(tester);

        expect(find.byKey(const ValueKey('journal-waveform')), findsOneWidget);
        final prompt = find.byType(TalkPromptLine);
        String words() => tester
            .widget<Text>(
              find.descendant(
                of: prompt,
                matching: find.byWidgetPredicate(
                  (w) => w is Text && talkPrompts.contains(w.data),
                ),
              ),
            )
            .data!;
        final first = words();
        expect(find.text('Another prompt'), findsNothing);
        tester.element(prompt).markNeedsBuild();
        await tester.pump();
        expect(words(), first);
      },
    );

    testWidgets('the video page guides the face into the frame', (
      tester,
    ) async {
      await pump(tester, mode: CaptureMode.video);

      expect(find.text('Camera off until you start'), findsOneWidget);
      expect(find.byType(TalkPromptLine), findsOneWidget);
      expect(find.text('Another prompt'), findsNothing);
    });

    testWidgets(
      'records, writes it down, saves it as a voice entry with its own reading, and nobody replies',
      (tester) async {
        await pump(tester);
        expect(find.text('Voice journal'), findsOneWidget);
        expect(find.textContaining('no replies'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('journal-start')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        ); // the page first looks for a phone speech model
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.byKey(const ValueKey('emotion-consent-sheet')),
          findsOneWidget,
        ); // asked once, when it is needed
        await tester.tap(find.byKey(const ValueKey('consent-allow')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        ); // the page first looks for a phone speech model
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byKey(const ValueKey('journal-stop')), findsOneWidget);

        expect(find.byKey(const ValueKey('journal-progress')), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.tap(find.byKey(const ValueKey('journal-stop')));
        for (
          var i = 0;
          i < 20 &&
              find.byKey(const ValueKey('journal-saved')).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          ); // the page first looks for a phone speech model
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(find.byKey(const ValueKey('journal-saved')), findsOneWidget);
        expect(find.text('I had a long day and I feel tired.'), findsOneWidget);
        expect(sessions.sessions, hasLength(1));
        final saved = sessions.sessions.single;
        expect(saved.mode, CaptureMode.voice);
        expect(saved.reading?.pattern, 'AT');
        expect(find.text('See how it read'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('journal-another')));
        await tester.pumpAndSettle();
        expect(find.text('Ready'), findsOneWidget);
        expect(sessions.sessions, hasLength(1));
        expect(model.requests.last, 'audio');
      },
    );

    testWidgets('declining emotion consent starts private recording without analysis', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const ValueKey('journal-start')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      ); // the page first looks for a phone speech model
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const ValueKey('consent-decline')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      ); // the page first looks for a phone speech model
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('journal-stop')), findsOneWidget);
      expect(find.text('Private'), findsOneWidget);
      expect(model.requests, isEmpty);
      expect(sessions.sessions, isEmpty);
    });

    testWidgets(
      'crisis words in a recording open Support and still keep the entry',
      (tester) async {
        await consent.grant(ConsentKey.emotionEstimate);
        model.body = {
          ..._answer,
          'transcript': 'I want to die',
          'safety': 'urgent_support',
        };
        await pump(tester);
        await tester.tap(find.byKey(const ValueKey('journal-start')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        ); // the page first looks for a phone speech model
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(seconds: 3));
        await tester.tap(find.byKey(const ValueKey('journal-stop')));
        await tester.pump(const Duration(milliseconds: 300));
        for (
          var i = 0;
          i < 20 && find.byType(SupportResourcesPage).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 200));
        }
        expect(find.byType(SupportResourcesPage), findsOneWidget);
        expect(sessions.sessions, hasLength(1));
      },
    );
  });
}
