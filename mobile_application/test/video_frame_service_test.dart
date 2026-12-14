import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/services/video_frame_service.dart';
import 'package:solace_mobile/services/edge_pack.dart';

class _FakeSource implements FrameSource {
  _FakeSource();

  final bool opens = true;
  final controller = StreamController<Uint8List>.broadcast();
  bool started = false;
  int stops = 0;

  @override
  Stream<Uint8List> get frames => controller.stream;

  @override
  Future<bool> start() async => started = opens;

  @override
  Future<void> stop() async {
    started = false;
    stops++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(
    'com.sysmentalhealth.solace_mobile/face_models',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _FakeSource source;
  late VideoFrameService service;
  bool allowed = false;
  setUp(() {
    source = _FakeSource();
    allowed = true;
    service = VideoFrameService(source: source, consentGranted: () => allowed);
    EdgePack.instance.directory = 'fake';
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'decode' ? null : true,
    );
  });
  tearDown(() async {
    await service.stop();
    service.dispose();
    await source.controller.close();
    EdgePack.instance.directory = null;
    messenger.setMockMethodCallHandler(channel, null);
  });
  test('no camera without consent or a local model', () async {
    allowed = false;
    expect(await service.start(), isFalse);
    allowed = true;
    EdgePack.instance.directory = null;
    expect(await service.start(), isFalse);
    expect(source.started, isFalse);
  });
  test('revoking permission clears the preview and stops capture', () async {
    expect(await service.start(), isTrue);
    source.controller.add(Uint8List(10));
    await Future<void>.delayed(Duration.zero);
    expect(service.preview.value, isNotNull);
    allowed = false;
    source.controller.add(Uint8List(10));
    await Future<void>.delayed(Duration.zero);
    expect(service.preview.value, isNull);
    expect(service.streaming, isFalse);
    expect(source.started, isFalse);
  });
}
