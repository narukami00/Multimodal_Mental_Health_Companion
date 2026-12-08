import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/services/model_pack_store.dart';
import 'package:solace_mobile/services/phone_transcriber.dart';
import 'package:solace_mobile/services/stt_model_store.dart';

/// A tiny stand-in for the companion server's model routes.
class _ModelServer {
  late HttpServer server;
  final files = <String, List<int>>{
    WhisperModelFiles.encoderName: List.filled(1000, 1),
    WhisperModelFiles.decoderName: List.filled(3000, 2),
    WhisperModelFiles.tokensName: List.filled(200, 3),
  };
  bool hasModel = true;
  int shortBy = 0; // serve this many bytes fewer than announced, to mimic a cut-off download

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      expect(request.headers.value('Authorization'), 'Bearer test-token');
      final path = request.uri.path;
      if (!hasModel) {
        request.response.statusCode = 404;
      } else if (path == '/v1/models/stt') {
        request.response.write(jsonEncode({
          'model': 'whisper-base.en',
          'files': [for (final e in files.entries) {'name': e.key, 'size': e.value.length}],
        }));
      } else {
        final bytes = files[path.split('/').last];
        if (bytes == null) {
          request.response.statusCode = 404;
        } else {
          request.response.add(bytes.sublist(0, bytes.length - shortBy));
        }
      }
      await request.response.close();
    });
  }

  Uri get base => Uri.parse('http://127.0.0.1:${server.port}');
}

void main() {
  late Directory dir;
  late _ModelServer server;
  late SttModelStore store;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('stt_store_');
    server = _ModelServer();
    await server.start();
    store = SttModelStore(directory: () async => Directory('${dir.path}/model'), tokenProvider: ({required forceRefresh}) async => 'test-token', serverBase: () async => server.base);
  });

  tearDown(() async {
    await server.server.close(force: true);
    dir.deleteSync(recursive: true);
  });

  test('a signed-out download fails closed with an actionable reason', () async {
    final signedOut = SttModelStore(
      directory: () async => Directory('${dir.path}/signed-out'),
      serverBase: () async => server.base,
      tokenProvider: ({required forceRefresh}) async => null,
    );
    expect(await signedOut.downloadResult(), ModelDownload.signInRequired);
    expect(await signedOut.installed(), isNull);
    expect(await store.download(), isTrue);
    final existing = SttModelStore(
      directory: () async => Directory('${dir.path}/model'),
      serverBase: () async => server.base,
      tokenProvider: ({required forceRefresh}) async => null,
    );
    expect(await existing.downloadResult(), ModelDownload.signInRequired);
    expect(await existing.installed(), isNotNull);
  });

  test('is not installed until it has been downloaded', () async {
    expect(await store.installed(), isNull);
  });

  test('downloads all three files, reports progress up to 100%, and is then installed', () async {
    final seen = <double>[];
    expect(await store.download(onProgress: seen.add), isTrue);
    final files = await store.installed();
    expect(files, isNotNull);
    expect(File(files!.encoder).lengthSync(), 1000);
    expect(File(files.decoder).lengthSync(), 3000);
    expect(File(files.tokens).lengthSync(), 200);
    expect(seen.last, 1.0);
    expect(seen.every((p) => p >= 0 && p <= 1), isTrue);
    expect(Directory('${dir.path}/model').listSync().where((e) => e.path.endsWith('.part')), isEmpty);
  });

  test('a server with no model leaves nothing behind', () async {
    server.hasModel = false;
    expect(await store.download(), isFalse);
    expect(await store.installed(), isNull);
  });

  test('a cut-off file is refused and nothing half-installed is kept', () async {
    server.shortBy = 1;
    expect(await store.download(), isFalse);
    expect(await store.installed(), isNull);
    expect(Directory('${dir.path}/model').existsSync(), isFalse);
  });

  group('why a download did not finish', () {
    test('a good download says installed, and the plain download() still answers true', () async {
      expect(await store.downloadResult(), ModelDownload.installed);
      expect(await store.download(), isTrue);
    });

    test('no server at all is "server away"', () async {
      final away = SttModelStore(directory: () async => Directory('${dir.path}/model'), serverBase: () async => null);
      expect(await away.downloadResult(), ModelDownload.serverAway);
      final unreachable = SttModelStore(
        directory: () async => Directory('${dir.path}/model'),
        tokenProvider: ({required forceRefresh}) async => 'test-token',
        serverBase: () async => Uri.parse('http://127.0.0.1:1'),
      );
      expect(await unreachable.downloadResult(), ModelDownload.serverAway); // nothing listens: could not connect
    });

    test('a server without the model is "not on the server"', () async {
      server.hasModel = false;
      expect(await store.downloadResult(), ModelDownload.notOnServer);
      expect(await store.installed(), isNull);
    });

    test('a file that arrives short is "interrupted" and nothing is kept', () async {
      server.shortBy = 1;
      expect(await store.downloadResult(), ModelDownload.interrupted);
      expect(Directory('${dir.path}/model').existsSync(), isFalse);
    });

    test('a full phone is "no space", not a mystery', () async {
      final full = SttModelStore(
        directory: () async => throw FileSystemException('write failed', '/data', const OSError('No space left on device', 28)),
        tokenProvider: ({required forceRefresh}) async => 'test-token', serverBase: () async => server.base,
      );
      expect(await full.downloadResult(), ModelDownload.noSpace);
    });

    test('the pack knows roughly how big it is, to say so', () {
      expect(SttModelStore().sizeMegabytes, 153);
      expect(FaceModelStore().sizeMegabytes, 19);
    });
  });

  test('no server means no download, and removing deletes the model', () async {
    final away = SttModelStore(directory: () async => Directory('${dir.path}/model'), serverBase: () async => null);
    expect(await away.download(), isFalse);

    expect(await store.download(), isTrue);
    await store.remove();
    expect(await store.installed(), isNull);
  });

  group('direct public model sources (Hugging Face style redirects)', () {
    test('downloads direct files across 302 redirects without server or auth and reports byte transfer', () async {
      final publicServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => publicServer.close(force: true));
      final payloads = <String, List<int>>{
        WhisperModelFiles.encoderName: List.filled(2048, 7),
        WhisperModelFiles.decoderName: List.filled(4096, 8),
        WhisperModelFiles.tokensName: List.filled(512, 9),
      };
      var sawAuthHeader = false;
      publicServer.listen((request) async {
        if (request.headers.value('Authorization') != null) {
          sawAuthHeader = true;
        }
        final path = request.uri.path;
        if (path.startsWith('/resolve/')) {
          final name = path.substring('/resolve/'.length);
          request.response.statusCode = 302;
          request.response.headers.set('location', '/cdn/$name');
        } else if (path.startsWith('/cdn/')) {
          final name = path.substring('/cdn/'.length);
          final data = payloads[name];
          if (data == null) {
            request.response.statusCode = 404;
          } else {
            request.response.headers.contentLength = data.length;
            request.response.add(data);
          }
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });

      final base = Uri.parse('http://127.0.0.1:${publicServer.port}');
      final directStore = SttModelStore(
        directory: () async => Directory('${dir.path}/direct-stt'),
        serverBase: () async => null,
        tokenProvider: ({required forceRefresh}) async => null,
        directFiles: {
          for (final e in payloads.entries)
            e.key: DirectModelFile(
              url: base.replace(path: '/resolve/${e.key}'),
              size: e.value.length,
            ),
        },
      );

      expect(directStore.usesOnlyDirectSources, isTrue);
      final transfers = <(int, int)>[];
      final res = await directStore.downloadResult(
        onTransfer: (done, total) => transfers.add((done, total)),
      );
      expect(res, ModelDownload.installed);
      expect(sawAuthHeader, isFalse);
      final totalBytes = 2048 + 4096 + 512;
      expect(transfers.first, (0, totalBytes));
      expect(transfers.last, (totalBytes, totalBytes));
      final installed = await directStore.installed();
      expect(installed, isNotNull);
      expect(File(installed!.decoder).lengthSync(), 4096);
    });

    test('hybrid pack fetches direct files publicly and remaining files from companion server', () async {
      final publicServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => publicServer.close(force: true));
      final yunet = List.filled(600, 4);
      final landmarker = List.filled(900, 5);
      final b0 = List.filled(1200, 6);
      publicServer.listen((request) async {
        expect(request.headers.value('Authorization'), isNull);
        final name = request.uri.pathSegments.last;
        final data = name == FaceModelStore.detectorName
            ? yunet
            : name == FaceModelStore.landmarkerName
            ? landmarker
            : null;
        if (data == null) {
          request.response.statusCode = 404;
        } else {
          request.response.add(data);
        }
        await request.response.close();
      });

      final faceServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => faceServer.close(force: true));
      faceServer.listen((request) async {
        expect(request.headers.value('Authorization'), 'Bearer test-token');
        if (request.uri.path == '/v1/models/face') {
          request.response.write(jsonEncode({
            'model': 'face-v1',
            'files': [
              {'name': FaceModelStore.encoderName, 'size': b0.length},
            ],
          }));
        } else if (request.uri.path == '/v1/models/face/${FaceModelStore.encoderName}') {
          request.response.add(b0);
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });

      final pubBase = Uri.parse('http://127.0.0.1:${publicServer.port}');
      final srvBase = Uri.parse('http://127.0.0.1:${faceServer.port}');
      final hybridFace = FaceModelStore(
        directory: () async => Directory('${dir.path}/hybrid-face'),
        serverBase: () async => srvBase,
        tokenProvider: ({required forceRefresh}) async => 'test-token',
        directFiles: {
          FaceModelStore.detectorName: DirectModelFile(
            url: pubBase.replace(path: '/${FaceModelStore.detectorName}'),
            size: yunet.length,
          ),
          FaceModelStore.landmarkerName: DirectModelFile(
            url: pubBase.replace(path: '/${FaceModelStore.landmarkerName}'),
            size: landmarker.length,
          ),
        },
      );

      expect(hybridFace.usesOnlyDirectSources, isFalse);
      final res = await hybridFace.downloadResult();
      expect(res, ModelDownload.installed);
      expect(await hybridFace.installedBytes(), yunet.length + landmarker.length + b0.length);
    });
  });
}
