import 'dart:typed_data';
import 'dart:io';
import 'package:solace_mobile/services/storage_maintenance.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/core/models/session_record.dart';
import 'package:solace_mobile/services/edge_reader.dart';
import 'package:solace_mobile/services/edge_pack.dart';
import 'package:solace_mobile/services/journal_analysis_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final pack = EdgePack.instance;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late JournalAnalysisClient client;
  var consent = true;
  setUp(() {
    consent = true;
    pack.directory = 'fake';
    pack.manifest = {
      'temperatures': {
        'T': [1, 1, 1],
      },
      'labels': [
        ['neutral', 'happy', 'sad', 'angry', 'fear', 'disgust', 'surprise'],
        ['negative', 'neutral', 'positive'],
        ['low', 'mid', 'high'],
      ],
    };
    client = JournalAnalysisClient(
      emotionConsentGranted: () => consent,
      faceConsentGranted: () => true,
    );
  });
  tearDown(() {
    pack.directory = null;
    pack.manifest = {};
    messenger.setMockMethodCallHandler(EdgePack.channel, null);
  });

  test(
    'storage counts the pack and existing separate models independently of readiness',
    () async {
      final dir = await Directory.systemTemp.createTemp('edge-storage');
      addTearDown(() => dir.delete(recursive: true));
      for (final path in [
        'models/face/file',
        'emotion-${EdgePack.revision}/file',
        'pending_recordings/clip',
      ]) {
        final file = File('${dir.path}/$path');
        await file.create(recursive: true);
        await file.writeAsBytes([1, 2, 3]);
      }
      expect(await StorageMaintenance.modelBytes(dir), 6);
    },
  );

  test(
    'face-only reading stays local and checks consent after inference',
    () async {
      final v = Float32List.fromList([0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0]);
      var calls = 0;
      messenger.setMockMethodCallHandler(EdgePack.channel, (call) async {
        calls++;
        expect(call.arguments['text'], '');
        expect(call.arguments['pcm'], isNull);
        expect(call.arguments['face'], hasLength(1400));
        if (calls == 2) consent = false;
        return [
          [v, v, v],
        ];
      });
      final vector = Float32List(1400);
      final face = await client.readFaceVector('video', vector);
      expect(face?.classes?['happy'], 1);
      expect(await client.readFaceVector('video', vector), isNull);
      expect(await client.readFaceVector('video', vector), isNull);
      expect(calls, 2);
    },
  );

  test(
    'invalid face output and missing pack do not fall back to server',
    () async {
      messenger.setMockMethodCallHandler(
        EdgePack.channel,
        (call) async => [
          [Float32List(13)],
        ],
      );
      expect(await client.readFaceVector('video', Float32List(1400)), isNull);
      pack.directory = null;
      expect(await client.readFaceVector('video', Float32List(1400)), isNull);
    },
  );

  test(
    'typed analysis maps native output to an ordinary saved reading',
    () async {
      final v = Float32List.fromList([
        0,
        1,
        0,
        0,
        0,
        0,
        0,
        .1,
        .1,
        .8,
        .6,
        .3,
        .1,
      ]);
      messenger.setMockMethodCallHandler(EdgePack.channel, (call) async {
        expect(call.method, 'read');
        expect(call.arguments['text'], 'I felt good today');
        return [
          [v, v, v],
        ];
      });
      final a = await client.analyzeText('id', 'I felt good today');
      final reading = a!.toResults(sessionId: 'id').single;
      expect(reading.modelVersion, 'solace-edge04-T');
      expect(reading.valence, closeTo(.7, 1e-5));
      expect(reading.arousal, closeTo(-.5, 1e-5));
    },
  );

  test('missing or failed pack, face and audio never use HTTP', () async {
    messenger.setMockMethodCallHandler(
      EdgePack.channel,
      (_) async => throw PlatformException(code: 'edge'),
    );
    expect(await client.analyzeText('a', 'some words'), isNull);
    pack.directory = null;
    expect(await client.analyzeText('b', 'some words'), isNull);
    expect(await client.analyzeAudio('b', Uint8List(32000)), isNull);
    expect(await client.readFaceVector('b', Float32List(1400)), isNull);
  });

  test('revocation during local inference discards the reading', () async {
    final v = Float32List.fromList([1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0]);
    messenger.setMockMethodCallHandler(EdgePack.channel, (_) async {
      consent = false;
      return [
        [v, v, v],
      ];
    });
    expect(await client.analyzeText('id', 'a message'), isNull);
    expect(consent, isFalse);
  });

  test('quality weighting only blends when audio and text are present', () {
    final full = Float32List.fromList([1, 0, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0, 0]);
    final single = Float32List.fromList([
      0,
      1,
      0,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
      0,
      1,
      0,
    ]);
    List<double> mix(String pattern, double q) =>
        EdgeReader.combine([full, single, single], pattern, q, [1, 1, 1]);
    expect(mix('AT', 0)[0], .5);
    expect(mix('ATV', 1)[0], 1);
    expect(mix('A', 0)[0], 1);
    expect(EdgeReader.quality(Uint8List(32000)), 0);
  });

  test(
    'offline provenance survives serialization and old entries retain their route',
    () {
      final record = SessionRecord(
        id: 'old',
        createdAt: DateTime.utc(2026),
        mode: CaptureMode.voice,
        awaitingRecording: true,
        localReadingOnly: true,
      );
      expect(
        SessionRecord.fromMap(
          record.copyWith(text: 'text').toMap(),
        ).localReadingOnly,
        isTrue,
      );
      expect(
        SessionRecord.fromMap(
          record.toMap()..remove('localReadingOnly'),
        ).localReadingOnly,
        isFalse,
      );
    },
  );

  test('rejects equal length corruption', () async {
    final folder = await Directory.systemTemp.createTemp();
    addTearDown(() => folder.delete(recursive: true));
    final file = await File('${folder.path}/tiny').writeAsString('abc');
    const hash =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    expect(await EdgePack.matches(file, 3, hash), isTrue);
    expect(await EdgePack.matches(file, 4, hash), isFalse);
    await file.writeAsString('def');
    expect(await EdgePack.matches(file, 3, hash), isFalse);
  });
}
