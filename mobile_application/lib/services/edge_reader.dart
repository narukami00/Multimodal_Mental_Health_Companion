import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import '../core/models/safety_assessment.dart';
import '../providers/safety/keyword_safety_screener.dart';
import 'edge_pack.dart';
import 'phone_transcriber.dart';

class EdgeReader {
  static final _pack = EdgePack.instance;
  static Future<void> _queue = Future.value();

  /// Reuse the masked fusion head. The pack has no V-only temperature fit,
  /// so use raw probabilities for a tentative display only, never for cues.
  static Future<Map<String, dynamic>?> faceEstimate(
    Float32List vector,
    bool Function() allowed,
  ) async {
    final epoch = _pack.generation;
    bool active() => _pack.ready && epoch == _pack.generation && allowed();
    if (!active() || vector.length != 1400 || vector.any((v) => !v.isFinite)) {
      return null;
    }
    try {
      final result = await EdgePack.channel.invokeListMethod<dynamic>('read', {
        'dir': _pack.directory,
        'text': '',
        'face': vector,
      });
      if (!active() || result == null || result.length != 1) return null;
      final full = (result.single as List).first as Float32List;
      if (full.length != 13 || full.any((x) => !x.isFinite || x < 0 || x > 1)) {
        return null;
      }
      final labels = _pack.manifest['labels'] as List;
      final out = <String, dynamic>{};
      var start = 0;
      for (int i = 0; i < 3; i++) {
        final end = const [7, 10, 13][i];
        final values = full.sublist(start, end);
        if ((values.reduce((a, b) => a + b) - 1).abs() > .001) return null;
        out[const ['l7', 'lv', 'la'][i]] = Map.fromIterables(
          labels[i] as List,
          values,
        );
        start = end;
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  // Serialize Whisper and ONNX across chat, journal and pending work.
  static Future<Map<String, dynamic>?> read({
    required bool Function() allowed,
    required bool Function() faceAllowed,
    String text = '',
    Uint8List? pcm,
    Float32List? face,
    List<Float32List?>? windowFaces,
  }) {
    final epoch = _pack.generation;
    bool active() =>
        _pack.ready &&
        epoch == _pack.generation &&
        allowed() &&
        ((face == null && windowFaces == null) || faceAllowed());
    final job = _queue.then<Map<String, dynamic>?>((_) async {
      if (!active()) return null;
      try {
        final dir = _pack.directory!;
        final chunks = <Uint8List>[];
        var lines = [text.trim()];
        if (pcm != null) {
          if (pcm.length.isOdd || pcm.length < 16000 || pcm.length > 19200000) {
            return null;
          }
          final n = (pcm.length / 384000).ceil();
          final samples = pcm.length ~/ 2;
          var start = 0;
          for (int i = 0; i < n; i++) {
            final end = start + 2 * (samples ~/ n + (i < samples % n ? 1 : 0));
            chunks.add(Uint8List.sublistView(pcm, start, end));
            start = end;
          }
          // A live call already has a transcript from its speech service.
          // For longer recordings Whisper still partitions words by window.
          lines = chunks.length == 1 && text.trim().isNotEmpty
              ? [text.trim()]
              : await PhoneTranscriber(
                  files: WhisperModelFiles(dir),
                  threads: 2,
                ).transcribeWindows(chunks.map(pcm16ToFloat).toList());
        }
        final transcript = lines.where((s) => s.isNotEmpty).join(' ');
        final saved = text.trim().isEmpty ? transcript : text.trim();
        if (saved.isEmpty && pcm == null) return {'transcript': ''};
        final parts = <Map<String, dynamic>>[];
        final sum = List<double>.filled(13, 0);
        double total = 0;
        String overall = '';
        final activity = chunks.map((x) => framePower(x, 512)).toList();
        final levels = activity.expand((x) => x).toList()..sort();
        final floor = math.max(.008 * .008, .22 * .22 * quantile(levels, .85));
        for (int i = 0; i < lines.length; i++) {
          if (!active()) return null;
          final bytes = pcm == null ? null : chunks[i];
          final q = bytes == null ? 1.0 : quality(bytes);
          if (bytes != null &&
              (isSilent(pcm16ToFloat(bytes)) ||
                  (lines[i].isEmpty && q < .05))) {
            continue;
          }
          final windowFace =
              windowFaces != null && windowFaces.length == chunks.length
              ? windowFaces[i]
              : face;
          final pattern = bytes == null
              ? 'T'
              : 'A${lines[i].isEmpty ? "" : "T"}${windowFace == null ? "" : "V"}';
          final result = await EdgePack.channel.invokeListMethod<dynamic>(
            'read',
            {'dir': dir, 'text': lines[i], 'pcm': bytes, 'face': windowFace},
          );
          if (result == null || result.isEmpty) return null;
          overall = 'ATV'
              .split('')
              .where((s) => overall.contains(s) || pattern.contains(s))
              .join();
          for (final item in result) {
            final p = combine(
              (item as List).cast<Float32List>(),
              pattern,
              q,
              (_pack.manifest['temperatures'][pattern] as List).cast<num>(),
            );
            final v = p[9] - p[7], a = p[12] - p[10];
            final peak = math.max(p[7], p[9]);
            final ratio = bytes == null
                ? 1.0
                : activity[i].where((x) => x >= floor).length /
                      activity[i].length;
            final weight = math.max(.02, ratio) * (.5 + .5 * peak);
            total += weight;
            for (int j = 0; j < 13; j++) {
              sum[j] += weight * p[j];
            }
            parts.add({
              'index': bytes == null ? parts.length : i,
              'valence': v,
              'arousal': a,
              'mood': mood(v, a, peak <= p[8]),
              if (bytes != null)
                'n_words': lines[i].isEmpty
                    ? 0
                    : lines[i].split(RegExp(r'\s+')).length,
            });
          }
        }
        if (!active()) return null;
        final level = const KeywordSafetyScreener().assess(saved).level;
        final base = <String, dynamic>{
          'transcript': saved,
          if (pcm != null) 'duration_s': pcm.length / 32000,
          if (level == SafetyLevel.urgentSupport) 'safety': 'urgent_support',
          if (level == SafetyLevel.supportSuggested)
            'safety': 'support_suggested',
        };
        if (total == 0) return base;
        final p = sum.map((x) => x / total).toList();
        final v = p[9] - p[7], a = p[12] - p[10];
        final labels = _pack.manifest['labels'] as List;
        final separate = face == null ? null : await faceEstimate(face, active);
        if (!active()) return null;
        base['emotion'] = {
          if (separate != null) 'face': separate,
          'model_version': 'edge04',
          'pattern': overall,
          'valence': v,
          'arousal': a,
          'mood': mood(v, a, math.max(p[7], p[9]) <= p[8]),
          'windows': parts,
          'estimate': {
            'l7': Map.fromIterables(labels[0] as List, p.take(7)),
            'lv': Map.fromIterables(labels[1] as List, p.sublist(7, 10)),
            'la': Map.fromIterables(labels[2] as List, p.skip(10)),
          },
        };
        return base;
      } catch (_) {
        return null;
      }
    });
    _queue = job.then<void>((_) {}, onError: (Object _) {});
    return job;
  }

  static String mood(double v, double a, bool neutral) => neutral
      ? 'neutral'
      : v >= 0
      ? (a >= 0 ? 'upbeat' : 'calm')
      : (a >= 0 ? 'tense' : 'low');

  static List<double> combine(
    List<Float32List> outputs,
    String pattern,
    double q,
    List<num> temps,
  ) {
    final w = pattern.startsWith('AT') ? (1 - q) / 4 : 0.0;
    final p = List<double>.generate(
      13,
      (j) => (1 - 2 * w) * outputs[0][j] + w * (outputs[1][j] + outputs[2][j]),
    );
    int start = 0;
    for (int i = 0; i < 3; i++) {
      final end = const [7, 10, 13][i];
      double total = 0;
      for (int j = start; j < end; j++) {
        p[j] = math.pow(p[j], 1 / temps[i]).toDouble();
        total += p[j];
      }
      if (!total.isFinite || total <= 0) throw const FormatException();
      for (int j = start; j < end; j++) {
        p[j] /= total;
      }
      start = end;
    }
    return p;
  }

  static List<double> framePower(Uint8List bytes, int size) {
    final data = ByteData.sublistView(bytes);
    return List.generate(bytes.length ~/ (2 * size), (i) {
      double power = 0;
      for (int j = 0; j < size; j++) {
        final x = data.getInt16(2 * (i * size + j), Endian.little) / 32768;
        power += x * x;
      }
      return power / size;
    });
  }

  static double quantile(List<double> sorted, double fraction) {
    if (sorted.isEmpty) return 0;
    final idx = (sorted.length - 1) * fraction;
    return sorted[idx.floor()] +
        (idx - idx.floor()) * (sorted[idx.ceil()] - sorted[idx.floor()]);
  }

  static double quality(Uint8List bytes) {
    final powers = framePower(bytes, 320)..sort();
    if (powers.length < 5) return 0;
    final ratio =
        (quantile(powers, .9) + 1e-10) / (quantile(powers, .1) + 1e-10);
    return ((10 * math.log(ratio) / math.ln10 - 4) / 16)
        .clamp(0.0, 1.0)
        .toDouble();
  }
}
