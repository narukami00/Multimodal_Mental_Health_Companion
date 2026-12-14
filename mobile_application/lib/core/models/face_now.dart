import '../constants/moods.dart';

/// One face reading, as the companion server sends it: the valence (heavy, even, light), the arousal (low, mid, high),
/// the seven face classes and a plain face mood word. Numbers only: no picture is ever part of it.
///
/// The face is the least reliable signal, so everything shown from this is hedged by the widgets that show it.
class FaceNow {
  const FaceNow({
    this.valence,
    this.arousal,
    this.classes,
    this.mood,
    this.usableFrames,
  });

  /// negative / neutral / positive.
  final Map<String, double>? valence;

  /// low / mid / high.
  final Map<String, double>? arousal;

  /// neutral, happy, sad, angry, fear, disgust, surprise.
  final Map<String, double>? classes;

  /// One of the server's face mood words, or null when the reading abstained.
  final String? mood;

  /// How many frames in the last reading had a usable face, when the server says.
  final int? usableFrames;

  /// Reads `{lv, la, l7, mood?, usable_frames?}`. Null when there are no numbers at all. A missing mood is worked out from
  /// the valence and arousal, so an older reading still gets a word.
  static FaceNow? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final lv = probs(raw['lv']);
    final la = probs(raw['la']);
    final l7 = probs(raw['l7']);
    if (lv == null && l7 == null) return null;
    final serverMood = raw['mood'] is String ? raw['mood'] as String : null;
    final usable = raw['usable_frames'];
    return FaceNow(
      valence: lv,
      arousal: la,
      classes: l7,
      mood: serverMood ?? deriveMood(lv, la, l7),
      usableFrames: usable is num ? usable.toInt() : null,
    );
  }

  /// The face mood word for a result that kept the numbers but not the word.
  static FaceNow fromParts({
    Map<String, double>? valence,
    Map<String, double>? arousal,
    Map<String, double>? classes,
    String? mood,
  }) {
    return FaceNow(
      valence: valence,
      arousal: arousal,
      classes: classes,
      mood: mood ?? deriveMood(valence, arousal, classes),
    );
  }

  /// The face mood word from the valence and arousal, as the server words it. Without valence numbers, the top face
  /// class stands in for it. Null when there is nothing to go on.
  static String? deriveMood(
    Map<String, double>? lv,
    Map<String, double>? la, [
    Map<String, double>? classes,
  ]) {
    if (lv == null || lv.isEmpty) {
      if (classes == null || classes.isEmpty) return null;
      final best = classes.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
      return switch (best) {
        'happy' || 'surprise' => 'excited or upbeat',
        'sad' => 'tired or low',
        'angry' || 'fear' || 'disgust' => 'tense or upset',
        'neutral' => 'neutral',
        _ => null,
      };
    }
    final neg = lv['negative'] ?? 0;
    final neu = lv['neutral'] ?? 0;
    final pos = lv['positive'] ?? 0;
    if (neu >= neg && neu >= pos) return 'neutral';
    final high = (la?['high'] ?? 0) >= (la?['low'] ?? 0);
    if (neg > pos) return high ? 'tense or upset' : 'tired or low';
    return high ? 'excited or upbeat' : 'calm or content';
  }

  /// The internal mood word (Bright, Steady, Quiet, Tender, Wobbly) the face mood maps to, or null.
  String? get internalMood => Moods.fromReadingMood(mood);

  /// The short hedged line shown on the live hint: "Face: a bit tired?". Never a verdict.
  String get hintText => switch (mood) {
        'tired or low' => 'Face: a bit tired?',
        'tense or upset' => 'Face: a bit tense?',
        'excited or upbeat' => 'Face: looks upbeat?',
        'calm or content' => 'Face: looks calm?',
        'neutral' => 'Face: looks even?',
        _ => 'Face: hard to tell?',
      };

  /// The plain word for the result row ("Low", "Tense", "Upbeat", "Calm", "Even"), or a dash when unknown.
  String get word {
    final internal = internalMood;
    return internal == null ? 'Hard to tell' : Moods.display(internal);
  }

  /// Three parts, heavy, even and light, summing to one (an even split when the valence is missing).
  List<double> get heavyEvenLight {
    final lv = valence;
    if (lv == null) return const [1 / 3, 1 / 3, 1 / 3];
    final parts = [
      lv['negative'] ?? 0,
      lv['neutral'] ?? 0,
      lv['positive'] ?? 0,
    ];
    final total = parts.fold<double>(0, (a, b) => a + b);
    if (total <= 0) return const [1 / 3, 1 / 3, 1 / 3];
    return [for (final p in parts) p / total];
  }

  /// The top [count] face classes in order, as (class name, share).
  List<MapEntry<String, double>> top(int count) {
    final sorted = (classes ?? const <String, double>{}).entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return sorted.take(count).toList();
  }

  static Map<String, double>? probs(Object? raw) {
    if (raw is! Map) return null;
    final out = <String, double>{};
    raw.forEach((key, value) {
      if (key is String && value is num) out[key] = value.toDouble();
    });
    return out.isEmpty ? null : out;
  }
}
