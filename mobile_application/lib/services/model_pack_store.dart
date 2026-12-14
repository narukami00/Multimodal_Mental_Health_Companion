import '../core/constants/companion_server_config.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'companion_auth.dart';
import 'pairing_key_store.dart';

/// How a model download ended.
enum ModelDownload {
  installed,

  /// Protected downloads need an online account; installed packs still work locally.
  signInRequired,

  /// A network route must protect account credentials before downloading.
  secureConnectionRequired,

  /// The companion server could not be reached (or is in trouble).
  serverAway,

  /// The server is there, but does not have this model set up.
  notOnServer,

  /// The download broke off or arrived wrong; nothing was kept.
  interrupted,

  /// The phone has no room for it.
  noSpace,
}

/// A public HTTPS file (e.g. Hugging Face or MediaPipe) with its expected exact byte size.
class DirectModelFile {
  const DirectModelFile({required this.url, required this.size});

  final Uri url;
  final int size;
}

/// An on-device model pack (the speech model, the camera models): where it lives, whether it is all there, how to
/// get it and how to remove it.
///
/// A pack is not part of the app. With the person's OK the app downloads it ONCE — either from verified public
/// sources (such as Hugging Face / MediaPipe) or from the companion server — streaming straight to files so it never
/// sits in memory, and verifying every file is the exact expected size before the pack counts as installed. Nothing
/// half-installed is ever left behind.
class ModelPackStore extends ChangeNotifier {
  ModelPackStore({
    required this.pack,
    required this.files,
    required this.folderName,
    this.sizeMegabytes,
    this.directFiles,
    Future<Directory> Function()? directory,
    Future<Uri?> Function()? serverBase,
    CompanionTokenProvider? tokenProvider,
    CompanionTransportPolicy? transportPolicy,
  }) : _directory = directory ?? (() => _defaultDirectory(folderName)),
       _serverBase = serverBase,
       _usesAccount = tokenProvider == null,
       _tokenProvider = tokenProvider ?? companionIdToken,
       _transportPolicy = transportPolicy ?? CompanionTransportPolicy();

  /// About how much room the pack takes, for telling the person (null when not known).
  final int? sizeMegabytes;

  /// Optional per-file direct download URLs (e.g. Hugging Face). Files present here are fetched directly without
  /// companion-server auth; any remaining files in [files] are fetched from the companion server.
  final Map<String, DirectModelFile>? directFiles;

  /// True when every file in this pack comes from a direct public URL (no companion server or sign-in needed).
  bool get usesOnlyDirectSources =>
      directFiles != null && files.every(directFiles!.containsKey);

  /// The name the server knows the pack by (`/v1/models/<pack>`).
  final String pack;

  /// The files the pack is made of.
  final List<String> files;

  /// The folder inside the app's private storage.
  final String folderName;

  final bool _usesAccount;
  final CompanionTokenProvider _tokenProvider;
  final CompanionTransportPolicy _transportPolicy;
  final Future<Directory> Function() _directory;
  final Future<Uri?> Function()? _serverBase;

  static const _readyMarker = 'ready.json';

  static Future<Directory> _defaultDirectory(String folder) async {
    final base = await getApplicationSupportDirectory();
    return Directory(
      '${base.path}${Platform.pathSeparator}models${Platform.pathSeparator}$folder',
    );
  }

  /// The folder holding the pack when it is fully installed, else null.
  Future<String?> installedDirectory() async {
    try {
      final dir = await _directory();
      if (!await File(
        '${dir.path}${Platform.pathSeparator}$_readyMarker',
      ).exists()) {
        return null;
      }
      for (final name in files) {
        if (!await File('${dir.path}${Platform.pathSeparator}$name').exists()) {
          return null;
        }
      }
      return dir.path;
    } catch (_) {
      return null; // no app folder to look in (for example in a test): not installed
    }
  }

  Future<bool> isInstalled() async => await installedDirectory() != null;

  /// Bytes the installed pack takes on the phone, or null when it is not installed.
  Future<int?> installedBytes() async {
    final path = await installedDirectory();
    if (path == null) return null;
    var total = 0;
    for (final name in files) {
      total += await File('$path${Platform.pathSeparator}$name').length();
    }
    return total;
  }

  /// Downloads the pack. [onProgress] gets 0..1 and [onTransfer] gets `(downloadedBytes, totalBytes)`.
  /// Returns true when it is installed; false (and nothing half-installed is left behind) otherwise.
  Future<bool> download({
    void Function(double progress)? onProgress,
    void Function(int downloadedBytes, int totalBytes)? onTransfer,
  }) async =>
      await downloadResult(onProgress: onProgress, onTransfer: onTransfer) ==
      ModelDownload.installed;

  /// Like [download], but says how it ended, so the person can be told what is actually wrong.
  Future<ModelDownload> downloadResult({
    void Function(double progress)? onProgress,
    void Function(int downloadedBytes, int totalBytes)? onTransfer,
  }) async {
    final direct = directFiles ?? const <String, DirectModelFile>{};
    final serverNeeded = [
      for (final name in files)
        if (!direct.containsKey(name)) name,
    ];
    Uri? base;
    if (serverNeeded.isNotEmpty) {
      base = await _serverBase?.call();
      if (base == null) return ModelDownload.serverAway;
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    var startedTransfer = false;
    try {
      final dir = await _directory();
      final wanted = <({String name, int size, Uri? directUrl})>[];
      Map<String, dynamic> manifest = <String, dynamic>{'pack': pack};

      if (serverNeeded.isNotEmpty) {
        final manifestReply = await _get(
          client,
          base!.replace(path: '/v1/models/$pack'),
        );
        if (manifestReply.statusCode != 200) {
          await manifestReply.drain<void>();
          if (manifestReply.statusCode == 401 ||
              manifestReply.statusCode == 403) {
            return ModelDownload.signInRequired;
          }
          return manifestReply.statusCode == 404
              ? ModelDownload.notOnServer
              : ModelDownload.serverAway;
        }
        manifest =
            jsonDecode(await manifestReply.transform(utf8.decoder).join())
                as Map<String, dynamic>;
        final listed = <String, int>{
          for (final f in (manifest['files'] as List).whereType<Map>())
            f['name'] as String: (f['size'] as num).toInt(),
        };
        if (!serverNeeded.every(listed.containsKey)) {
          return ModelDownload.notOnServer;
        }
        for (final name in files) {
          final directFile = direct[name];
          if (directFile != null) {
            wanted.add((
              name: name,
              size: directFile.size,
              directUrl: directFile.url,
            ));
          } else {
            wanted.add((name: name, size: listed[name]!, directUrl: null));
          }
        }
      } else {
        for (final name in files) {
          final directFile = direct[name]!;
          wanted.add((
            name: name,
            size: directFile.size,
            directUrl: directFile.url,
          ));
        }
        manifest = {
          'pack': pack,
          'source': 'official',
          'files': [
            for (final f in wanted) {'name': f.name, 'size': f.size},
          ],
        };
      }

      final total = wanted.fold<int>(0, (n, f) => n + f.size);
      var done = 0;
      onTransfer?.call(0, total);
      onProgress?.call(0);

      await remove();
      await dir.create(recursive: true);

      final stopwatch = Stopwatch()..start();
      var lastEmitMs = -1000;
      void emitProgress({bool force = false}) {
        final nowMs = stopwatch.elapsedMilliseconds;
        if (!force && nowMs - lastEmitMs < 75) return;
        lastEmitMs = nowMs;
        final clamped = total == 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
        onTransfer?.call(done, total);
        onProgress?.call(clamped);
      }

      for (final f in wanted) {
        final part = File('${dir.path}${Platform.pathSeparator}${f.name}.part');
        final HttpClientResponse reply;
        if (f.directUrl != null) {
          reply = await _getDirect(client, f.directUrl!);
        } else {
          reply = await _get(
            client,
            base!.replace(path: '/v1/models/$pack/${f.name}'),
          );
        }
        if (reply.statusCode != 200) {
          await reply.drain<void>();
          await remove();
          if (f.directUrl == null &&
              (reply.statusCode == 401 || reply.statusCode == 403)) {
            return ModelDownload.signInRequired;
          }
          if (reply.statusCode == 404) return ModelDownload.notOnServer;
          return startedTransfer
              ? ModelDownload.interrupted
              : ModelDownload.serverAway;
        }
        startedTransfer = true;
        final sink = part.openWrite();
        try {
          await for (final chunk in reply) {
            sink.add(chunk);
            done += chunk.length;
            emitProgress();
          }
        } finally {
          await sink.close();
        }
        final expectedSize = f.size > 0 ? f.size : reply.contentLength;
        if (expectedSize > 0 && await part.length() != expectedSize) {
          await remove();
          return ModelDownload.interrupted;
        }
        await part.rename('${dir.path}${Platform.pathSeparator}${f.name}');
        emitProgress(force: true);
      }

      await File(
        '${dir.path}${Platform.pathSeparator}$_readyMarker',
      ).writeAsString(jsonEncode(manifest));
      onTransfer?.call(total, total);
      onProgress?.call(1);
      final ok = await isInstalled();
      notifyListeners();
      return ok ? ModelDownload.installed : ModelDownload.interrupted;
    } catch (e) {
      debugPrint('[ModelPack:$pack] download failed: ${e.runtimeType}: $e');
      if (startedTransfer) await remove();
      if (e is CompanionSecureConnectionRequired) {
        return ModelDownload.secureConnectionRequired;
      }
      if (e is CompanionSignInRequired) return ModelDownload.signInRequired;
      if (_isOutOfSpace(e)) return ModelDownload.noSpace;
      return startedTransfer
          ? ModelDownload.interrupted
          : ModelDownload.serverAway;
    } finally {
      client.close(force: true);
    }
  }

  Future<HttpClientResponse> _getDirect(HttpClient client, Uri uri) async {
    _transportPolicy.requireSecure(uri);
    final request = await client
        .getUrl(uri)
        .timeout(const Duration(seconds: 15));
    request.followRedirects = true;
    request.maxRedirects = 6;
    return request.close().timeout(const Duration(seconds: 30));
  }

  Future<HttpClientResponse> _get(HttpClient client, Uri uri) async {
    _transportPolicy.requireSecure(uri);
    final pairedKey = await PairingKeyStore.instance.keyForOrigin(uri);
    if (pairedKey == null &&
        _usesAccount &&
        !CompanionServerConfig.permitsAccount(uri)) {
      throw const CompanionSignInRequired();
    }
    for (var attempt = 0; attempt < 2; attempt++) {
      final token =
          pairedKey ?? await _tokenProvider(forceRefresh: attempt == 1);
      if (token == null || token.isEmpty) throw const CompanionSignInRequired();
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 10));
      request.followRedirects = false;
      request.headers.set('Authorization', 'Bearer $token');
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (response.statusCode != 401 || attempt == 1) return response;
      await response.drain<void>();
    }
    throw StateError('Unreachable authentication retry');
  }

  /// A full phone: "no space left on device" (28 on Android and Linux) or "disk full" (112 on Windows).
  static bool _isOutOfSpace(Object e) {
    if (e is! FileSystemException) return false;
    final code = e.osError?.errorCode;
    return code == 28 || code == 112;
  }

  /// Deletes the pack (and any half-finished download) from the phone.
  Future<void> remove() async {
    try {
      final dir = await _directory();
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
    notifyListeners();
  }
}
