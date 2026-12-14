import 'dart:typed_data';
import '../core/models/emotion_result.dart';
import '../core/models/face_now.dart';
import '../core/models/reading_timeline.dart';
import 'edge_pack.dart';
import 'edge_reader.dart';

/// The answer to one face-playground frame.
class PlaygroundFrame {
  const PlaygroundFrame({this.face, this.accepted = false});

  final FaceNow? face;
  final bool accepted;
}

/// The result of on-device inference for one journal entry: the words (typed, or
/// transcribed from a recording) and, when its emotion model is available, a
/// reading of how the entry sounded. [toResults] is empty when there is no
/// reading: an entry is then saved without an analysis, never with an invented one.
class JournalAnalysis {
  const JournalAnalysis({
    required this.transcript,
    this.safety,
    this.confidence,
    this.durationSeconds,
    this.emotion,
  });

  final String transcript;

  /// 'urgent_support', 'support_suggested' or null: the local crisis-language check on the words.
  final String? safety;
  final double? confidence;
  final double? durationSeconds;
  final Map<String, dynamic>? emotion;

  factory JournalAnalysis.fromJson(Map<String, dynamic> json) {
    return JournalAnalysis(
      transcript: (json['transcript'] as String? ?? '').trim(),
      safety: json['safety'] as String?,
      confidence: (json['confidence'] as num?)?.toDouble(),
      durationSeconds: (json['duration_s'] as num?)?.toDouble(),
      emotion: json['emotion'] is Map
          ? Map<String, dynamic>.from(json['emotion'] as Map)
          : null,
    );
  }

  /// The model's reading as an [EmotionResult] (none when the model gave no reading).
  /// [faceMoments]: the live face readings the app took while recording, kept with the reading.
  List<EmotionResult> toResults({
    required String sessionId,
    DateTime? at,
    List<FaceMoment>? faceMoments,
  }) {
    final em = emotion;
    final estimate = em?['estimate'];
    if (em == null || estimate is! Map) return const [];
    final classes = _probs(estimate['l7']);
    if (classes == null) return const [];
    final valenceProbs = _probs(estimate['lv']);
    final pattern = em['pattern'] as String? ?? '';
    // The face is read from the same `emotion` map: {lv, la, l7} when the camera was used for this entry.
    final face = FaceNow.fromJson(em['face']);
    final top = classes.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return [
      EmotionResult(
        sessionId: sessionId,
        modality: pattern.contains('A')
            ? EmotionModality.voice
            : pattern.contains('V')
            ? EmotionModality.face
            : EmotionModality.text,
        timestamp: at ?? DateTime.now(),
        valence: (em['valence'] as num?)?.toDouble(),
        arousal: (em['arousal'] as num?)?.toDouble(),
        labels: [
          for (final e in top.take(3))
            EmotionLabel(label: e.key, score: e.value),
        ],
        confidence: valenceProbs == null || valenceProbs.isEmpty
            ? null
            : valenceProbs.values.reduce((a, b) => a > b ? a : b),
        modelVersion: 'solace-${em['model_version'] ?? 'emotion'}-$pattern',
        classes: classes,
        valenceProbs: valenceProbs,
        arousalProbs: _probs(estimate['la']),
        mood: em['mood'] as String?,
        tier: em['tier'] as String?,
        pattern: pattern.isEmpty ? null : pattern,
        faceClasses: face?.classes,
        faceValenceProbs: face?.valence,
        faceArousalProbs: face?.arousal,
        faceMood: face?.mood,
        parts: ReadingPart.listFrom(em['windows']),
        faceMoments: faceMoments == null || faceMoments.isEmpty
            ? null
            : List.unmodifiable(faceMoments),
        recordedSeconds: durationSeconds?.round(),
      ),
    ];
  }

  static Map<String, double>? _probs(Object? raw) {
    if (raw is! Map) return null;
    final out = <String, double>{};
    raw.forEach((key, value) {
      if (key is String && value is num) out[key] = value.toDouble();
    });
    return out.isEmpty ? null : out;
  }
}

/// Local inference only. This class has no HTTP, discovery or authentication dependency.
class JournalAnalysisClient {
  JournalAnalysisClient({
    bool Function()? emotionConsentGranted,
    bool Function()? faceConsentGranted,
  }) : _emotionConsentGranted = emotionConsentGranted,
       _faceConsentGranted = faceConsentGranted;

  final bool Function()? _emotionConsentGranted;
  final bool Function()? _faceConsentGranted;
  bool get _faceAllowed =>
      (_emotionConsentGranted?.call() ?? false) &&
      (_faceConsentGranted?.call() ?? false);
  Future<JournalAnalysis?> _local(
    String id,
    String text, {
    Uint8List? pcm,
    bool useFace = false,
  }) async {
    final vector = _faces.remove(id);
    final windows = _windows.remove(id);
    final json = await EdgeReader.read(
      allowed: () => _emotionConsentGranted?.call() ?? false,
      faceAllowed: () => _faceConsentGranted?.call() ?? false,
      text: text,
      pcm: pcm,
      windowFaces: useFace && (_faceConsentGranted?.call() ?? false)
          ? windows
          : null,
      face: useFace && (_faceConsentGranted?.call() ?? false) ? vector : null,
    );
    return json == null ? null : JournalAnalysis.fromJson(json);
  }

  final _windows = <String, List<Float32List?>>{};
  void setLocalWindows(String id, List<Float32List?> windows) {
    if (_faceAllowed && _faces.containsKey(id)) _windows[id] = windows;
  }

  final _faces = <String, Float32List>{};

  Future<JournalAnalysis?> analyzeText(String sessionId, String text) =>
      _local(sessionId, text);

  Future<JournalAnalysis?> analyzeAudio(
    String sessionId,
    Uint8List pcm, {
    bool faceRead = false,
    int sampleRate = 16000,
    String? words,
  }) {
    if (sampleRate != 16000) return Future.value(null);
    return _local(sessionId, words ?? '', pcm: pcm, useFace: faceRead);
  }

  // Only measurements are staged, and only for this recording.
  Future<bool> stageLocalFaceFeatures(String id, Float32List vector) async {
    if (!_faceAllowed || !EdgePack.instance.ready || vector.length != 1400) {
      return false;
    }
    if (_faces.length >= 4) {
      _windows.remove(_faces.keys.first);
      _faces.remove(_faces.keys.first);
    }
    _faces[id] = Float32List.fromList(vector);
    return true;
  }

  Future<FaceNow?> readFaceVector(String sessionId, Float32List vector) async =>
      FaceNow.fromJson(
        await EdgeReader.faceEstimate(vector, () => _faceAllowed),
      );
}
