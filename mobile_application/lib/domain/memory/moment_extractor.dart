import '../../core/day_key.dart';
import '../../core/models/memory_moment.dart';

/// One earlier line of a conversation, given alongside a message so a reply
/// like "that was a great idea" can be understood as being about something.
class MomentContextLine {
  const MomentContextLine({required this.fromPerson, required this.text});

  final bool fromPerson;
  final String text;
}

/// What an extractor is given: one entry the person wrote or said.
class MomentCandidate {
  const MomentCandidate({
    required this.text,
    required this.source,
    required this.createdAt,
    this.sourceRef,
    this.moodWord,
    this.emotionClass,
    this.emotionConfidence,
    this.context = const [],
  });

  final String text;

  /// The few lines before this message in the same conversation, oldest first.
  /// Empty for a journal entry or check-in, which stand on their own.
  final List<MomentContextLine> context;
  final MomentSource source;
  final DateTime createdAt;
  final String? sourceRef;

  /// The mood word they chose with it, if any (self-reported).
  final String? moodWord;

  /// What a model read from the text, if one has (model-inferred).
  final String? emotionClass;
  final double? emotionConfidence;
}

/// A moment worth asking about. Nothing is kept until the person agrees.
class MomentProposal {
  const MomentProposal({
    required this.text,
    required this.tone,
    required this.source,
    required this.occurredOn,
    this.sourceRef,
    this.moodWord,
    this.emotionClass,
    this.emotionConfidence,
  });

  final String text;
  final MomentTone tone;
  final MomentSource source;
  final String occurredOn;
  final String? sourceRef;
  final String? moodWord;
  final String? emotionClass;
  final double? emotionConfidence;
}

/// Finds a moment in an entry. The seam where a smarter reader (a model on the
/// companion server) replaces the rule-based one without touching anything else.
///
/// Contract: only ever returns something the person *said*, shortened but not
/// reworded or added to; returns null rather than guess; and never returns
/// anything [momentIsSensitive] flags.
abstract interface class MomentExtractor {
  Future<MomentProposal?> extract(MomentCandidate candidate);
}

/// True when a line says nothing that could be understood on its own.
///
/// "That was a great idea." points at something it does not name, so read back in
/// a later conversation it would mean nothing. A line is vague when, once filler
/// words, praise words and empty nouns like "idea" or "thing" are taken away,
/// nothing is left. Mirrors the companion server's `is_vague`.
bool momentIsVague(String text) {
  for (final m in RegExp(r"[a-z0-9']+").allMatches(text.toLowerCase())) {
    final word = m.group(0)!;
    if (!_stopWords.contains(word) && !_vagueWords.contains(word)) return false;
  }
  return true;
}

final _stopWords = <String>{
  ...'yeah yes yep yup sure indeed well oh wow haha ok okay '
          'a an the and or but so to of in on at for with from by as if than then '
          'i me my we us our you your he she they them their it its this that these those there here '
          'is am are was were be been being do does did done have has had having will would can could '
          'should may might must just really very too quite pretty also still even only not no yes '
          'what which who when where how why about into out up down over again more most some any all '
          // Contractions say as little as the words they shorten.
          "i'm i've i'd i'll it's that's there's here's he's she's we're we've we'd they're they've they'd you're you've you'd "
          "don't didn't isn't wasn't can't won't couldn't wouldn't"
      .split(' '),
};

final _vagueWords = <String>{
  ...'good great nice lovely wonderful amazing awesome happy glad fun enjoy enjoyed enjoying '
          'proud relieved calm better lighter love loved like liked fine okay ok perfect '
          'idea ideas thing things day days time times stuff something anything everything one '
          'sound sounds sounded seem seems '
          // Filler and thanks (added December 2026, as on the server): none of these says what happened.
          'lot lots bit much loads honestly actually literally totally super kinda thank thanks thankyou '
          'suggest suggesting suggested suggestion try trying tried made make makes whole '
          'today tonight yesterday morning evening night week weekend went go going way how'
      .split(' '),
};

/// True when [line] asks rather than tells ("Any ideas for winding down before bed?"). Mirrors the server's
/// `is_question`.
bool momentIsQuestion(String line) {
  final trimmed = line.trim();
  return trimmed.endsWith('?') || _questionStart.hasMatch(trimmed.toLowerCase());
}

final _questionStart = RegExp(
  r'^(?:any (?:ideas?|tips?|advice|suggestions?)|how (?:do|can|should|would|to)|what (?:should|can|do|would)|'
  r'can you|could you|would you|will you|should i|is it|are there|do you|does it|why)\b',
);

/// Topics Sol never offers to remember on its own: crisis and self-harm, loss,
/// health, money trouble, and harm done to them. Matched on whole words so
/// "therapist" is not caught by "rape". A person can still choose to add a
/// moment themselves.
bool momentIsSensitive(String text) {
  final lower = text.toLowerCase();
  return _sensitive.any((pattern) => pattern.hasMatch(lower));
}

final _sensitive = [
  for (final word in const [
    r'suicid\w*',
    r'kill (?:myself|me)',
    r'end it all',
    r'want to die',
    r'self[- ]?harm\w*',
    r'hurt(?:ing)? myself',
    r'overdos\w*',
    r'died',
    r'dead',
    r'death',
    r'funeral',
    r'grave\w*',
    r'burial',
    r'janaza',
    r'passed away',
    r'grie[fv]\w*',
    r'miscarriage',
    r'diagnos\w*',
    r'cancer',
    r'hospital\w*',
    r'medication',
    r'panic attack\w*',
    r'abus\w*',
    r'assault\w*',
    r'rape\w*',
    r'debt',
    r'evict\w*',
    r'bankrupt\w*',
    r'laid off',
    r'fired',
  ])
    RegExp('\\b$word\\b'),
];

/// A deterministic, offline reader: finds one sentence where the person says
/// something good happened, in their own words.
///
/// It is cautious on purpose. It wants a first-person, past-tense account and a
/// warm word, skips questions and anything negated, and when unsure returns
/// nothing, because a missed moment costs little and a wrong one costs trust.
class RuleBasedMomentExtractor implements MomentExtractor {
  const RuleBasedMomentExtractor();

  @override
  Future<MomentProposal?> extract(MomentCandidate candidate) async {
    if (momentIsSensitive(candidate.text)) return null;

    final best = bestSentence(candidate.text);
    if (best == null) return null;

    return MomentProposal(
      text: _tidy(best),
      tone: MomentTone.warm,
      source: candidate.source,
      occurredOn: dayKey(candidate.createdAt),
      sourceRef: candidate.sourceRef,
      moodWord: candidate.moodWord,
      emotionClass: candidate.emotionClass,
      emotionConfidence: candidate.emotionConfidence,
    );
  }

  /// The one sentence that most reads like a good thing that happened to them, or null when none does. Also used
  /// to suggest what to keep when the person chooses to keep a long entry.
  static String? bestSentence(String text) {
    String? best;
    var bestScore = 0;
    for (final sentence in _sentences(text)) {
      final score = _score(sentence);
      if (score > bestScore) {
        best = sentence;
        bestScore = score;
      }
    }
    if (best == null || bestScore < 2) return null;
    if (momentIsVague(best)) return null;
    if (momentIsQuestion(best)) return null;
    return best;
  }

  static List<String> _sentences(String text) => [
    for (final part in text.split(RegExp(r'(?<=[.!])\s+|\n+')))
      if (part.trim().length >= 18 && part.trim().length <= 220) part.trim(),
  ];

  static int _score(String sentence) {
    final lower = sentence.toLowerCase();
    if (lower.endsWith('?')) return 0;
    if (_negated.hasMatch(lower)) return 0;
    if (!_firstPerson.hasMatch(lower)) return 0;
    var score = 0;
    if (_event.hasMatch(lower)) score += 1;
    if (_warm.hasMatch(lower)) score += 1;
    // Needs both an event and a warm word, so "I felt good" alone, with nothing
    // that happened, does not become a moment.
    return score == 2 ? 2 : 0;
  }

  static String _tidy(String sentence) {
    var text = sentence.trim();
    if (text.length > MemoryMoment.maxLength) {
      final cut = text.lastIndexOf(' ', MemoryMoment.maxLength - 1);
      text = '${text.substring(0, cut > 40 ? cut : MemoryMoment.maxLength - 1)}…';
    }
    return text;
  }

  static final _firstPerson = RegExp(r"\b(i|we|my|i'm|i've|me)\b");
  static final _event = RegExp(
    r'\b(went|had|got|met|saw|called|walked|cooked|made|visited|finished|'
    r'managed|started|played|read|wrote|painted|cleaned|baked|talked|spoke|'
    r'laughed|hung out|caught up|stepped outside|sat outside|took|did|tried|'
    r'ran|danced|sang|helped|shared|celebrated|passed)\b',
  );
  static final _warm = RegExp(
    r'\b(happy|glad|good|great|nice|lovely|enjoyed|enjoy|proud|fun|relieved|'
    r'relief|grateful|thankful|laughed|smiled|smile|calm|peaceful|better|'
    r'lighter|warm|wonderful|amazing|loved|cheerful|content|hopeful|calmer|'
    r'happier|relaxed|brighter)\b',
  );
  static final _negated = RegExp(
    r"\b(not|n't|never|no|nothing|without|didn't|wasn't|couldn't|wouldn't)\b"
    r"[^.!?]{0,20}\b(happy|glad|good|great|nice|enjoy\w*|proud|fun|relieved|"
    r"better|calm|lighter|wonderful|amazing)\b",
  );
}
