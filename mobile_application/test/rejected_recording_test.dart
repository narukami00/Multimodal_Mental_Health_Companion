import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/emotion_result.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/data/contracts/provider_contracts.dart';
import 'package:solace_mobile/data/repositories/in_memory_session_repository.dart';
import 'package:solace_mobile/features/sessions/session_controller.dart';
import 'package:solace_mobile/services/journal_analysis_client.dart';
import 'package:solace_mobile/services/pending_recordings.dart';

class _NoAnalyzer implements EmotionAnalyzer {
  @override
  Future<List<EmotionResult>> analyze(SessionInput input) async => const [];
}

Uint8List _pcm() => Uint8List(32000);

void main() {
  late Directory dir;
  late PendingRecordings store;
  late SessionController sessions;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('rejected_rec_');
    store = PendingRecordings(directory: () async => dir);
    sessions = SessionController(
      repository: InMemorySessionRepository(),
      emotionAnalyzer: _NoAnalyzer(),
      pendingRecordings: store,
    );
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('a permanent 4xx rejection does not block the queue; the entry keeps its words and is marked not analysed', () async {
    final rejected = (await sessions.savePendingRecording(mode: CaptureMode.voice, pcm: _pcm(), text: 'Phone words.'))!;
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final next = (await sessions.savePendingRecording(mode: CaptureMode.voice, pcm: _pcm()))!;

    final seen = <String>[];
    final done = await sessions.processPending(analyze: (id, pcm, words, face) async {
      seen.add(id);
      if (id == rejected.id) throw const JournalAnalysisRejected(400);
      return const JournalAnalysis(transcript: 'server words');
    });

    expect(done, 1);
    expect(seen, [rejected.id, next.id]);
    final kept = sessions.sessions.firstWhere((s) => s.id == rejected.id);
    expect(kept.text, 'Phone words.');
    expect(kept.awaitingRecording, isFalse);
    expect(await store.read(rejected.id), isNull);
    final filled = sessions.sessions.firstWhere((s) => s.id == next.id);
    expect(filled.text, 'server words');
    expect(sessions.awaitingRecordings, isEmpty);
  });

  test('retryable failures stop the queue as before', () async {
    final a = (await sessions.savePendingRecording(mode: CaptureMode.voice, pcm: _pcm()))!;
    await Future<void>.delayed(const Duration(milliseconds: 2));
    await sessions.savePendingRecording(mode: CaptureMode.voice, pcm: _pcm());
    var calls = 0;
    final done = await sessions.processPending(analyze: (id, pcm, words, face) async {
      calls++;
      return null;
    });
    expect(done, 0);
    expect(calls, 1);
    expect(sessions.awaitingRecordings.map((s) => s.id), contains(a.id));
  });

  group('isPermanentRejection', () {
    test('client errors that will fail the same way again are permanent', () {
      for (final status in [400, 404, 413, 415, 422]) {
        expect(isPermanentRejection(status), isTrue, reason: '$status');
      }
    });

    test('auth, timeout, rate limit and server errors are retryable', () {
      for (final status in [401, 403, 408, 429, 500, 502, 503]) {
        expect(isPermanentRejection(status), isFalse, reason: '$status');
      }
    });
  });
}
