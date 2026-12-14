import '../constants/moods.dart';
import 'session_record.dart';

/// Explicit user-initiated handoff from a single journal entry into a new
/// conversation where Sol opens first.
///
/// Privacy invariant: [confirmedMood] is populated ONLY when the person
/// explicitly confirmed, corrected, or self-reported the mood on this entry
/// (`userConfirmedModel`, `userCorrected`, or `userReported`). Unconfirmed
/// model estimates (`modelEstimate`) and `noneFits` are never forwarded.
class JournalChatSeed {
  const JournalChatSeed({
    required this.sessionId,
    required this.journalText,
    required this.entryDate,
    this.confirmedMood,
  });

  final String sessionId;
  final String journalText;
  final DateTime entryDate;
  final String? confirmedMood;

  /// Builds a [JournalChatSeed] from [session], or returns null when the entry
  /// has no readable words yet (e.g. blank or still awaiting transcription).
  static JournalChatSeed? fromSession(SessionRecord session) {
    if (session.isPrivate) return null;
    if (session.awaitingRecording) return null;
    final cleanText = session.text?.trim() ?? '';
    if (cleanText.isEmpty) return null;

    final rawConfirmed = switch (session.moodProvenance) {
      MoodProvenance.userConfirmedModel ||
      MoodProvenance.userCorrected ||
      MoodProvenance.userReported => session.effectiveMood?.trim(),
      MoodProvenance.modelEstimate ||
      MoodProvenance.noneFits ||
      MoodProvenance.unknown => null,
    };
    final confirmed = (rawConfirmed != null && rawConfirmed.isNotEmpty)
        ? Moods.display(rawConfirmed).trim()
        : null;

    return JournalChatSeed(
      sessionId: session.id,
      journalText: cleanText.length > 1800 ? cleanText.substring(0, 1800) : cleanText,
      entryDate: session.createdAt,
      confirmedMood: (confirmed != null && confirmed.isNotEmpty) ? confirmed : null,
    );
  }
}
