import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Readiness never decides routing. A broken local pack must fail closed.
class EdgePack extends ChangeNotifier {
  static final instance = EdgePack();
  static const revision = 'e5233de977ee18fd391324b4851e81c2063d806b';
  static const repo = 'RRA1011/solace-edge-emotion-04';
  static const channel = MethodChannel('solace/edge04');
  // Routing is unconditional. Readiness only determines whether inference is available.
  bool busy = false;
  bool partial = false;
  double progress = 0;
  String? directory;
  String? error;
  Map<String, dynamic> manifest = {};
  int generation = 0;
  HttpClient? _client;
  bool _cancel = false;
  bool get supported => !kIsWeb && Platform.isAndroid;
  bool get ready => directory != null;

  Future<void> initialize() async {
    if (!supported) return;
    try {
      manifest =
          jsonDecode(await rootBundle.loadString('assets/edge04.json'))
              as Map<String, dynamic>;
      final dir = await _folder();
      try {
        await _importUsb(dir);
      } catch (_) {
        error = 'USB transfer incomplete. Check model files.';
      }
      if (await dir.exists()) await install('', verifyOnly: true);
    } catch (_) {
      error = 'Could not open offline files.';
    }
  }

  // Release builds cannot use adb run-as. Only import pinned assets, and
  // never load a model directly from shared storage.
  Future<void> _importUsb(Directory folder) async {
    final external = await getExternalStorageDirectory();
    if (external == null) return;
    final inbox = Directory('${external.path}/edge04-usb');
    if (!await inbox.exists()) return;
    final assets = manifest['assets'] as Map;
    for (final name in assets.keys) {
      final source = File('${inbox.path}/$name');
      final size = assets[name]['bytes'] as int;
      if (!await source.exists() || await source.length() != size) continue;
      await folder.create(recursive: true);
      final target = File('${folder.path}/$name');
      final part = await source.copy('${target.path}.usb');
      if (!await matches(part, size, assets[name]['sha256'] as String)) {
        await part.delete();
        continue;
      }
      await part.rename(target.path);
      await source.delete();
    }
  }

  Future<Directory> _folder() async {
    final root = await getApplicationSupportDirectory();
    return Directory('${root.path}/emotion-$revision');
  }

  static Future<bool> matches(File f, int size, String digest) async {
    if (!await f.exists() || await f.length() != size) return false;
    final path = f.path;
    if (Platform.isAndroid) {
      try {
        final bytes = await channel.invokeMethod<Uint8List>('sha256', {
          'path': path,
        });
        return bytes != null && Digest(bytes).toString() == digest;
      } on MissingPluginException {
        // Older platform builds still verify every byte using Dart.
      }
    }
    return Isolate.run(
      () async =>
          (await sha256.bind(File(path).openRead()).first).toString() == digest,
    );
  }

  Future<void> _close() async {
    try {
      await channel.invokeMethod<bool>('close');
    } catch (_) {}
  }

  Future<void> remove() async {
    if (busy) return;
    generation++;
    directory = null;
    busy = true;
    notifyListeners();
    try {
      await _close();
      final folder = await _folder();
      if (await folder.exists()) await folder.delete(recursive: true);
      directory = null;
      partial = false;
      error = null;
    } catch (_) {
      error = 'Could not remove offline models.';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  void cancel() {
    _cancel = true;
    _client?.close(force: true);
  }

  Future<void> install(String access, {bool verifyOnly = false}) async {
    if (busy || ready || manifest.isEmpty) return;
    busy = true;
    _cancel = false;
    progress = 0;
    error = null;
    notifyListeners();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 25);
    _client = client;
    try {
      final folder = await _folder();
      await folder.create(recursive: true);
      partial = true;
      final files = manifest['assets'] as Map;
      final total = files.values.fold<int>(
        0,
        (sum, f) => sum + (f['bytes'] as int),
      );
      int done = 0;
      for (final name in files.keys) {
        if (_cancel) return;
        final size = files[name]['bytes'] as int;
        final hash = files[name]['sha256'] as String;
        final target = File('${folder.path}/$name');
        if (!await matches(target, size, hash)) {
          if (verifyOnly) return;
          final part = File('${target.path}.part');
          var uri = Uri.https(
            'huggingface.co',
            '/$repo/resolve/$revision/$name',
          );
          for (int hop = 0; ; hop++) {
            if (hop > 6 || uri.scheme != 'https') throw const FormatException();
            final req = await client.getUrl(uri);
            req.followRedirects = false;
            if (uri.host == 'huggingface.co' &&
                uri.port == 443 &&
                access.isNotEmpty) {
              req.headers.set(
                HttpHeaders.authorizationHeader,
                'Bearer $access',
              );
            }
            final response = await req.close().timeout(
              const Duration(seconds: 45),
            );
            if (response.isRedirect) {
              uri = uri.resolve(response.headers.value('location')!);
              await response.drain<void>();
              continue;
            }
            if (response.statusCode != 200) {
              error = 'Check Hugging Face read access or install via USB.';
              return;
            }
            final sink = part.openWrite();
            int bytes = 0;
            try {
              await sink.addStream(
                response.timeout(const Duration(seconds: 45)).map((chunk) {
                  bytes += chunk.length;
                  if (bytes > size || _cancel) throw const FormatException();
                  final next = (done + bytes) / total;
                  if (next - progress > .002) {
                    progress = next;
                    notifyListeners();
                  }
                  return chunk;
                }),
              );
            } finally {
              await sink.close();
            }
            if (!await matches(part, size, hash)) {
              await part.delete();
              throw const FormatException();
            }
            await part.rename(target.path);
            break;
          }
        }
        done += size;
        progress = done / total;
        notifyListeners();
      }
      if (!_cancel && total > 0) {
        generation++;
        directory = folder.path;
        partial = false;
      }
    } catch (_) {
      if (!_cancel) {
        error = 'Could not verify the models. Check storage and connection.';
      }
    } finally {
      client.close(force: true);
      _client = null;
      busy = false;
      notifyListeners();
    }
  }
}
