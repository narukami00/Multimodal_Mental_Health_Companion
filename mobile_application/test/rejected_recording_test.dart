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

  test(
    'a local failure preserves audio and words without blocking later recordings',
    () async {
      final rejected = (await sessions.savePendingRecording(
        mode: CaptureMode.voice,
        pcm: _pcm(),
        text: 'Phone words.',
      ))!;
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final next = (await sessions.savePendingRecording(
        mode: CaptureMode.voice,
        pcm: _pcm(),
      ))!;

      final seen = <String>[];
      final done = await sessions.processPending(
        analyze: (id, pcm, words, face) async {
          seen.add(id);
          if (id == rejected.id) return null;
          return const JournalAnalysis(transcript: 'local words');
        },
      );

      expect(done, 1);
      expect(seen, [rejected.id, next.id]);
      final kept = sessions.sessions.firstWhere((s) => s.id == rejected.id);
      expect(kept.text, 'Phone words.');
      expect(kept.awaitingRecording, isTrue);
      expect(await store.read(rejected.id), isNotNull);
      final filled = sessions.sessions.firstWhere((s) => s.id == next.id);
      expect(filled.text, 'local words');
      expect(sessions.awaitingRecordings, hasLength(1));
    },
  );

  test(
    'reconciliation preserves an old recording linked to an entry',
    () async {
      final entry = (await sessions.savePendingRecording(
        mode: CaptureMode.voice,
        pcm: _pcm(),
      ))!;
      final file = dir.listSync(recursive: true).whereType<File>().single;
      await file.setLastModified(
        DateTime.now().subtract(const Duration(days: 60)),
      );
      await sessions.reconcilePendingRecordings();
      expect(await store.read(entry.id), orderedEquals(_pcm()));
    },
  );

  test('local failures preserve every queued recording', () async {
    final a = (await sessions.savePendingRecording(
      mode: CaptureMode.voice,
      pcm: _pcm(),
    ))!;
    await Future<void>.delayed(const Duration(milliseconds: 2));
    await sessions.savePendingRecording(mode: CaptureMode.voice, pcm: _pcm());
    var calls = 0;
    final done = await sessions.processPending(
      analyze: (id, pcm, words, face) async {
        calls++;
        return null;
      },
    );
    expect(done, 0);
    expect(calls, 2);
    expect(sessions.awaitingRecordings.map((s) => s.id), contains(a.id));
  });
}
