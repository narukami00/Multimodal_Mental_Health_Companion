// How a journal recording read over time: the server's reading of each stretch of a long recording (about 12 s of
// voice and words each), and the live face readings taken while it was recorded. Numbers and mood words only.

/// One stretch of a long recording, as the server read voice and words in it.
class ReadingPart {
  const ReadingPart({
    required this.index,
    this.mood,
    this.valence,
    this.arousal,
    this.words,
  });

  final int index;

  /// 'upbeat', 'calm', 'tense', 'low' or 'neutral'.
  final String? mood;

  /// positive minus negative, and high minus low, each from -1 to 1.
  final double? valence;
  final double? arousal;

  /// How many of the transcript's words were said in this stretch (the server splits the words the same way).
  final int? words;

  /// The internal mood (Bright, Steady, Wobbly, Tender, Quiet) for this stretch, or null.
  String? get internalMood => switch (mood) {
        'upbeat' => 'Bright',
        'calm' => 'Steady',
        'tense' => 'Wobbly',
        'low' => 'Tender',
        'neutral' => 'Quiet',
        _ => null,
      };

  Map<String, Object?> toMap() => {
        'i': index,
        if (mood != null) 'mood': mood,
        if (valence != null) 'v': valence,
        if (arousal != null) 'a': arousal,
        if (words != null) 'w': words,
      };

  static ReadingPart? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final index = raw['i'] ?? raw['index'];
    if (index is! num) return null;
    final words = raw['w'] ?? raw['n_words'];
    return ReadingPart(
      index: index.toInt(),
      mood: raw['mood'] is String ? raw['mood'] as String : null,
      valence: ((raw['v'] ?? raw['valence']) as num?)?.toDouble(),
      arousal: ((raw['a'] ?? raw['arousal']) as num?)?.toDouble(),
      words: words is num ? words.toInt() : null,
    );
  }

  /// Two or more stretches in order, or null (one stretch says nothing about change).
  static List<ReadingPart>? listFrom(Object? raw) {
    if (raw is! List) return null;
    final parts = <ReadingPart>[];
    for (final item in raw) {
      final part = ReadingPart.fromMap(item);
      if (part != null) parts.add(part);
    }
    parts.sort((a, b) => a.index.compareTo(b.index));
    return parts.length < 2 ? null : parts;
  }
}

/// One live face reading taken while recording, [second] seconds in.
class FaceMoment {
  const FaceMoment({required this.second, this.mood, this.light});

  final int second;

  /// The server's face mood word ('tired or low', 'tense or upset', 'excited or upbeat', 'calm or content', 'neutral').
  final String? mood;

  /// positive minus negative, from -1 (heavy) to 1 (light).
  final double? light;

  Map<String, Object?> toMap() => {
        's': second,
        if (mood != null) 'mood': mood,
        if (light != null) 'l': light,
      };

  static FaceMoment? fromMap(Object? raw) {
    if (raw is! Map || raw['s'] is! num) return null;
    return FaceMoment(
      second: (raw['s'] as num).toInt(),
      mood: raw['mood'] is String ? raw['mood'] as String : null,
      light: (raw['l'] as num?)?.toDouble(),
    );
  }

  static List<FaceMoment>? listFrom(Object? raw) {
    if (raw is! List) return null;
    final moments = <FaceMoment>[];
    for (final item in raw) {
      final moment = FaceMoment.fromMap(item);
      if (moment != null) moments.add(moment);
    }
    moments.sort((a, b) => a.second.compareTo(b.second));
    return moments.isEmpty ? null : moments;
  }
}

/// Splits [transcript] into the stretches' words, in order, by the word counts the server used. Null when the counts
/// do not fit the transcript (an older entry, or words edited since).
List<String>? wordsByPart(String? transcript, List<ReadingPart> parts) {
  final text = (transcript ?? '').trim();
  if (text.isEmpty) return null;
  final words = text.split(RegExp(r'\s+'));
  if (parts.any((p) => p.words == null)) return null;
  final total = parts.fold<int>(0, (sum, p) => sum + p.words!);
  if (total != words.length) return null;
  final out = <String>[];
  var at = 0;
  for (final part in parts) {
    out.add(words.sublist(at, at + part.words!).join(' '));
    at += part.words!;
  }
  return out;
}
