import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:solace_mobile/services/edge_pack.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/consent.dart';
import 'package:solace_mobile/core/models/face_now.dart';
import 'package:solace_mobile/data/repositories/in_memory_consent_repository.dart';
import 'package:solace_mobile/features/camera/face_playground_page.dart';
import 'package:solace_mobile/features/consent/consent_controller.dart';
import 'package:solace_mobile/services/local_face_session.dart';
import 'package:solace_mobile/services/video_frame_service.dart';

/// Answers each playground frame with the next reading, or with null when the playground is "unavailable".
class _FakePlayground extends LocalFaceSession {
  _FakePlayground({this.reply, this.unavailable = false}) : super(() => true);
  final FaceNow? reply;
  final bool unavailable;
  int frames = 0;
  int resets = 0;
  @override
  Future<bool> start() async => true;
  @override
  Future<({bool usable, FaceNow? face})?> process(Uint8List jpeg) async {
    frames++;
    return unavailable ? null : (usable: reply != null, face: reply);
  }

  @override
  Future<void> close() async {
    resets++;
  }
}

class _FakeCamera implements FrameSource {
  final _frames = StreamController<Uint8List>.broadcast();
  int starts = 0;
  int stops = 0;
  bool opens = true;

  /// A real (1 x 1 pixel) image, so the page can show each frame as a preview.
  static final _png = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
    ),
  );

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
    _FakePlayground? client,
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

  testWidgets('offline playground and call camera never open a server route', (
    tester,
  ) async {
    final pack = EdgePack.instance;
    pack.directory = 'fake';
    const channel = MethodChannel(
      'com.sysmentalhealth.solace_mobile/face_models',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var decoded = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'decode') {
        decoded++;
        return null;
      }
      return true;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      pack.directory = null;
    });
    final camera = _FakeCamera();
    await pumpPage(tester, camera: camera);
    await tester.pump();
    camera.frame();
    await tester.pump();
    expect(decoded, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    final call = VideoFrameService(source: camera, consentGranted: () => true);
    final starting = call.start();
    await tester.pump();
    expect(await starting, isTrue);
    camera.frame();
    await tester.pump();
    expect(decoded, 2);
    await tester.runAsync(() => call.stop());
    call.dispose();
    await tester.pump();
  });

  testWidgets(
    'without consent it says so and offers the existing consent sheet',
    (tester) async {
      final camera = _FakeCamera();
      await pumpPage(
        tester,
        client: _FakePlayground(),
        camera: camera,
        grant: false,
      );

      expect(find.byKey(const ValueKey('playground-consent')), findsOneWidget);
      expect(
        find.text('Face reading is off. Turn it on to try this.'),
        findsOneWidget,
      );
      expect(camera.starts, 0, reason: 'the camera stays shut without consent');

      await tester.tap(find.byKey(const ValueKey('playground-allow')));
      await tester.pumpAndSettle();
      expect(find.text('Let Sol read your face?'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('face-allow')));
      await tester.pumpAndSettle();
      expect(consent.isGranted(ConsentKey.faceFeatures), isTrue);
      expect(camera.starts, 1);
      expect(find.byKey(const ValueKey('playground-consent')), findsNothing);
    },
  );

  testWidgets('a frame becomes a friendly readout with the top two feelings', (
    tester,
  ) async {
    final camera = _FakeCamera();
    final client = _FakePlayground(reply: sadish());
    await pumpPage(tester, client: client, camera: camera);
    expect(camera.starts, 1);

    camera.frame();
    await tester.pump(const Duration(milliseconds: 50));

    expect(client.frames, 1);
    expect(find.byKey(const ValueKey('playground-readout')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('playground-word'))).data,
      'Low',
    );
    expect(find.text('Face: a bit tired?'), findsOneWidget);
    expect(find.byKey(const ValueKey('playground-chip-sad')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('playground-chip-neutral')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('playground-chip-happy')), findsNothing);
    expect(find.text('Sad 62%'), findsOneWidget);
    expect(find.text('Just for fun. Nothing is saved.'), findsOneWidget);
  });

  testWidgets('a playground that is resting shows a short, friendly line', (
    tester,
  ) async {
    final camera = _FakeCamera();
    await pumpPage(
      tester,
      client: _FakePlayground(unavailable: true),
      camera: camera,
    );
    camera.frame();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.text(
        'Face reading unavailable. Check the on-device models in Permissions & privacy.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('playground-readout')), findsNothing);
  });

  testWidgets('a camera that will not open says so', (tester) async {
    final camera = _FakeCamera()..opens = false;
    await pumpPage(tester, client: _FakePlayground(), camera: camera);
    expect(find.text('The camera could not be opened.'), findsOneWidget);
  });

  testWidgets(
    'leaving the page stops the camera and closes the local face session',
    (tester) async {
      final camera = _FakeCamera();
      final client = _FakePlayground(reply: sadish());
      await pumpPage(tester, client: client, camera: camera);
      expect(client.resets, 0);

      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump(const Duration(milliseconds: 50));

      expect(camera.stops, greaterThanOrEqualTo(1));
      expect(client.resets, 1);
    },
  );

  testWidgets(
    'leaving the page without consent sends no playground reset call',
    (tester) async {
      final camera = _FakeCamera();
      final client = _FakePlayground(reply: sadish());
      await pumpPage(tester, client: client, camera: camera, grant: false);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump(const Duration(milliseconds: 50));

      expect(camera.starts, 0);
      expect(client.frames, 0);
      expect(client.resets, 0);
    },
  );
}
