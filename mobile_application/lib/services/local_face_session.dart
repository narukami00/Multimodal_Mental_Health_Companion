import 'dart:typed_data';
import '../core/models/face_now.dart';
import 'edge_pack.dart';
import 'edge_reader.dart';
import 'face_reader.dart';

/// One live camera session. Retain only a short rolling window of measurements.
class LocalFaceSession {
  LocalFaceSession(this.allowed);
  final bool Function() allowed;
  final _reader = FaceReader();
  final _epoch = EdgePack.instance.generation;
  bool _closed = false;
  bool _busy = false;
  bool get active =>
      !_closed &&
      EdgePack.instance.generation == _epoch &&
      EdgePack.instance.ready &&
      allowed();

  Future<bool> start() async =>
      active && await _reader.start(EdgePack.instance.directory!) && active;

  Future<({bool usable, FaceNow? face})?> process(Uint8List jpeg) async {
    if (_busy || !active) return null;
    _busy = true;
    try {
      _reader.keepRecent();
      final frame = await _reader.addJpeg(jpeg);
      if (!active || frame == null) return null;
      if (!frame.usable) return (usable: false, face: null);
      final vector = _reader.pooledRecent();
      if (vector == null) return (usable: true, face: null);
      final face = FaceNow.fromJson(
        await EdgeReader.faceEstimate(vector, () => active),
      );
      return active && face != null ? (usable: true, face: face) : null;
    } catch (_) {
      return null;
    } finally {
      _busy = false;
    }
  }

  Future<void> close() async {
    _closed = true;
    _reader.reset();
    await _reader.close();
  }
}
