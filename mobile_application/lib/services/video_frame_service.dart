import 'dart:async';
import 'package:flutter/foundation.dart';
import '../core/models/face_now.dart';
import 'local_face_session.dart';

abstract class FrameSource {
  Stream<Uint8List> get frames;

  /// Opens the camera. False when it could not be opened (no permission, in use).
  Future<bool> start();

  /// Closes the camera. Must be safe to call twice.
  Future<void> stop();
}

enum VideoStreamState { off, connecting, streaming, error }

/// Calls use the companion for speech. Camera frames never enter that transport.
class VideoFrameService extends ChangeNotifier {
  VideoFrameService({
    required this.source,
    required this.consentGranted,
    this.onLocalFace,
    this.minGap = const Duration(milliseconds: 350),
  });

  final FrameSource source;
  final bool Function() consentGranted;
  final void Function(FaceNow?)? onLocalFace;
  final Duration minGap;
  final preview = ValueNotifier<Uint8List?>(null);
  LocalFaceSession? _local;
  StreamSubscription<Uint8List>? _frames;
  bool _disposed = false;
  bool _reading = false;
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);
  VideoStreamState _state = VideoStreamState.off;
  VideoStreamState get state => _state;
  bool? lastUsable;
  bool get streaming => state == VideoStreamState.streaming;

  Future<bool> start() async {
    if (_disposed || !consentGranted()) return false;
    if (_local != null) return streaming;
    final local = _local = LocalFaceSession(consentGranted);
    _setState(VideoStreamState.connecting);
    try {
      if (await local.start() && await source.start()) {
        if (local.active && !_disposed && _local == local) {
          _frames = source.frames.listen(
            _onFrame,
            onError: (_) => unawaited(stop()),
          );
          _setState(VideoStreamState.streaming);
          return true;
        }
        if (_local == null) await source.stop();
      }
    } catch (_) {
      // No network fallback.
    }
    if (_local == local) {
      await stop();
      _setState(VideoStreamState.error);
    }
    return false;
  }

  Future<void> stop() async {
    final local = _local;
    _local = null;
    final sub = _frames;
    _frames = null;
    lastUsable = null;
    preview.value = null;
    _setState(VideoStreamState.off);
    if (local != null) unawaited(local.close());
    final cameraStop = _local == null ? source.stop() : null;
    await sub?.cancel();
    await cameraStop;
  }

  void _onFrame(Uint8List jpeg) {
    final local = _local;
    if (_disposed || local == null || !streaming) return;
    if (!local.active) {
      unawaited(stop());
      return;
    }
    preview.value = jpeg;
    final now = DateTime.now();
    if (_reading || now.difference(_last) < minGap) return;
    _reading = true;
    _last = now;
    unawaited(
      local
          .process(jpeg)
          .then((result) {
            if (_disposed || !local.active || _local != local) return;
            lastUsable = result?.usable;
            onLocalFace?.call(result?.face);
            notifyListeners();
          })
          .whenComplete(() => _reading = false),
    );
  }

  void _setState(VideoStreamState next) {
    if (_disposed || _state == next) return;
    _state = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }
}
