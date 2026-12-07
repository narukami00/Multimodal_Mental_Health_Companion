import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/consent.dart';
import 'package:solace_mobile/core/models/face_now.dart';
import 'package:solace_mobile/data/repositories/in_memory_consent_repository.dart';
import 'package:solace_mobile/features/camera/face_playground_page.dart';
import 'package:solace_mobile/features/consent/consent_controller.dart';
import 'package:solace_mobile/services/journal_analysis_client.dart';
import 'package:solace_mobile/services/video_frame_service.dart';

/// Answers each playground frame with the next reading, or with null when the playground is "unavailable".
class _FakePlayground extends JournalAnalysisClient {
  _FakePlayground({this.reply, this.unavailable = false});

  final FaceNow? reply;
  final bool unavailable;
  int frames = 0;
  int resets = 0;

  @override
  Future<PlaygroundFrame?> playgroundFrame(Uint8List jpeg) async {
    frames++;
    if (unavailable) return null;
    return PlaygroundFrame(face: reply, accepted: reply != null);
  }

  @override
  Future<bool> resetPlayground() async {
    resets++;
    return true;
  }
}

/// A camera the test feeds frames into.
class _FakeCamera implements FrameSource {
  final _frames = StreamController<Uint8List>.broadcast();
  int starts = 0;
  int stops = 0;
  bool opens = true;

  /// A real (1 x 1 pixel) image, so the page can show each frame as a preview.
  static final _png = Uint8List.fromList(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='));

  void frame() => _frames.add(_png);

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Future<bool> start() async {
    starts++;
    return opens;
  }

  @override
  Future<void> stop() async {
    stops++;
  }
}

FaceNow sadish() => FaceNow.fromJson({
  'lv': {'negative': 0.7, 'neutral': 0.2, 'positive': 0.1},
  'la': {'low': 0.6, 'mid': 0.3, 'high': 0.1},
  'l7': {'sad': 0.62, 'neutral': 0.28, 'happy': 0.1},
  'mood': 'tired or low',
})!;

void main() {
  late ConsentController consent;

  Future<void> pumpPage(
    WidgetTester tester, {
    required _FakePlayground client,
    required _FakeCamera camera,
    bool grant = true,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    consent = ConsentController(repository: InMemoryConsentRepository());
    await consent.load();
    if (grant) {
      await consent.grant(ConsentKey.emotionEstimate);
      await consent.grant(ConsentKey.faceFeatures);
    }
    await tester.pumpWidget(
      MaterialApp(
        home: FacePlaygroundPage(
          consentController: consent,
          client: client,
          frameSource: camera,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('without consent it says so and offers the existing consent sheet', (tester) async {
    final camera = _FakeCamera();
    await pumpPage(tester, client: _FakePlayground(), camera: camera, grant: false);

    expect(find.byKey(const ValueKey('playground-consent')), findsOneWidget);
    expect(find.text('Face reading is off. Turn it on to try this.'), findsOneWidget);
    expect(camera.starts, 0, reason: 'the camera stays shut without consent');

    await tester.tap(find.byKey(const ValueKey('playground-allow')));
    await tester.pumpAndSettle();
    expect(find.text('Let Sol read your face?'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('face-allow')));
    await tester.pumpAndSettle();
    expect(consent.isGranted(ConsentKey.faceFeatures), isTrue);
    expect(camera.starts, 1);
    expect(find.byKey(const ValueKey('playground-consent')), findsNothing);
  });

  testWidgets('a frame becomes a friendly readout with the top two feelings', (tester) async {
    final camera = _FakeCamera();
    final client = _FakePlayground(reply: sadish());
    await pumpPage(tester, client: client, camera: camera);
    expect(camera.starts, 1);

    camera.frame();
    await tester.pump(const Duration(milliseconds: 50));

    expect(client.frames, 1);
    expect(find.byKey(const ValueKey('playground-readout')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('playground-word'))).data, 'Low');
    expect(find.text('Face: a bit tired?'), findsOneWidget);
    expect(find.byKey(const ValueKey('playground-chip-sad')), findsOneWidget);
    expect(find.byKey(const ValueKey('playground-chip-neutral')), findsOneWidget);
    expect(find.byKey(const ValueKey('playground-chip-happy')), findsNothing);
    expect(find.text('Sad 62%'), findsOneWidget);
    expect(find.text('Just for fun. Nothing is saved.'), findsOneWidget);
  });

  testWidgets('a playground that is resting shows a short, friendly line', (tester) async {
    final camera = _FakeCamera();
    await pumpPage(tester, client: _FakePlayground(unavailable: true), camera: camera);
    camera.frame();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.text('The face playground is resting right now. Try again in a little while.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('playground-readout')), findsNothing);
  });

  testWidgets('a camera that will not open says so', (tester) async {
    final camera = _FakeCamera()..opens = false;
    await pumpPage(tester, client: _FakePlayground(), camera: camera);
    expect(find.text('The camera could not be opened.'), findsOneWidget);
  });

  testWidgets('leaving the page stops the camera and clears the playground on the server', (tester) async {
    final camera = _FakeCamera();
    final client = _FakePlayground(reply: sadish());
    await pumpPage(tester, client: client, camera: camera);
    expect(client.resets, 0);

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump(const Duration(milliseconds: 50));

    expect(camera.stops, greaterThanOrEqualTo(1));
    expect(client.resets, 1);
  });

  testWidgets('leaving the page without consent sends no playground reset call', (tester) async {
    final camera = _FakeCamera();
    final client = _FakePlayground(reply: sadish());
    await pumpPage(tester, client: client, camera: camera, grant: false);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump(const Duration(milliseconds: 50));

    expect(camera.starts, 0);
    expect(client.frames, 0);
    expect(client.resets, 0);
  });
}
