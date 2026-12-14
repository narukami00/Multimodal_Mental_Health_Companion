import '../../services/edge_pack.dart';
import 'package:flutter/foundation.dart';

import '../../core/models/emotion_result.dart';
import '../../core/models/session_input.dart';
import '../../core/models/session_record.dart';
import '../../data/contracts/provider_contracts.dart';
import '../../data/contracts/repository_contracts.dart';
import '../../services/journal_analysis_client.dart';
import '../../services/pending_recordings.dart';

class SessionController extends ChangeNotifier {
  SessionController({
    required SessionRepository repository,
    required EmotionAnalyzer emotionAnalyzer,
    PendingRecordings? pendingRecordings,
  }) : _repository = repository,
       _emotionAnalyzer = emotionAnalyzer,
       _pending = pendingRecordings;

  final SessionRepository _repository;
  final EmotionAnalyzer _emotionAnalyzer;
  final PendingRecordings? _pending;
  bool _processing = false;

  // Reserve before awaiting analysis. Two captures can share a clock tick,
  // and imported entries can have exactly the same creation time.
  int _lastId = 0;
  String _reserveSessionId() {
    final tick = DateTime.now().microsecondsSinceEpoch;
    _lastId = tick > _lastId ? tick : _lastId + 1;
    return _lastId.toString();
  }

  /// Called after an entry is saved, so other features can look at it. The
  /// callback must not throw into the save: failures there are theirs to catch.
  void Function(SessionRecord session)? onSaved;

  /// Called after an entry is deleted, so what was derived from it can be
  /// deleted too.
  void Function(SessionRecord session)? onDeleted;

  /// Called once after [deleteSessions] removes a batch, with every entry that went.
  void Function(List<SessionRecord> sessions)? onDeletedMany;

  List<SessionRecord> _sessions = const [];

  List<SessionRecord>? _snapshot;
  List<SessionRecord>? _snapshotSource;
  List<SessionRecord> get sessions {
    if (!identical(_snapshotSource, _sessions)) {
      _snapshotSource = _sessions;
      _snapshot = List.unmodifiable(_sessions);
    }
    return _snapshot!;
  }

  bool _loadedSafely = false;

  /// The most recent check-in time, or null when there are none.
  DateTime? get lastCheckInAt {
    DateTime? latest;
    for (final session in _sessions) {
      if (latest == null || session.createdAt.isAfter(latest)) {
        latest = session.createdAt;
      }
    }
    return latest;
  }

  Future<void> load() async {
    try {
      _sessions = await _repository.listSessions();
      _loadedSafely = true;
    } catch (e) {
      // The store could not be read or decrypted. Start empty rather than stop the app from opening; saves still
      // go through the repository, which reads the store first, so the unreadable data is not overwritten.
      debugPrint('[Sessions] Could not read saved entries: ${e.runtimeType}');
      _loadedSafely = false;
      _sessions = const [];
    }
    notifyListeners();
  }

  Future<SessionRecord> saveSession({
    required CaptureMode mode,
    bool isPrivate = false,
    String? text,
    String? mood,
    // When the words were really written, for a check-in typed outside the app and saved later.
    DateTime? at,
  }) async {
    const localOnly = true;
    final when = at ?? DateTime.now();
    final sessionId = _reserveSessionId();
    final input = SessionInput(sessionId: sessionId, mode: mode, text: text);
    // Only analyse content the user actually gave us. A one-word mood, or a
    // check-in with no text, carries nothing to analyse — inferring emotion
    // from an empty input would be inventing data.
    final hasText = text != null && text.trim().isNotEmpty;
    final emotionResults = hasText && !isPrivate
        ? await _emotionAnalyzer.analyze(input)
        : const <EmotionResult>[];
    final session = SessionRecord(
      localReadingOnly: localOnly,
      isPrivate: isPrivate,
      id: sessionId,
      createdAt: when,
      mode: mode,
      text: text,
      mood: mood,
      emotionResults: emotionResults,
    );

    await _repository.save(session);
    _sessions = [session, ..._sessions.where((item) => item.id != session.id)];
    notifyListeners();
    if (!isPrivate) onSaved?.call(session);
    return session;
  }

  /// Save local words and any available readings without running inference again.
  Future<SessionRecord> saveAnalyzed({
    required CaptureMode mode,
    required String text,
    required List<EmotionResult> Function(String sessionId) emotionResults,
    String? mood,
  }) async {
    final sessionId = _reserveSessionId();
    final session = SessionRecord(
      localReadingOnly: true,
      id: sessionId,
      createdAt: DateTime.now(),
      mode: mode,
      text: text,
      mood: mood,
      emotionResults: emotionResults(sessionId),
    );
    await _repository.save(session);
    _sessions = [session, ..._sessions.where((item) => item.id != session.id)];
    notifyListeners();
    onSaved?.call(session);
    return session;
  }

  /// Legacy voice and video recordings awaiting local recovery.
  List<SessionRecord> get awaitingRecordings => [
    for (final s in _sessions)
      if (!s.isPrivate && s.awaitingRecording) s,
  ];

  /// Stores a legacy recording for local recovery, as an entry that says it is waiting. Returns
  /// null (and saves nothing) when the phone cannot store the recording; the caller then keeps it in memory.
  Future<SessionRecord?> savePendingRecording({
    required CaptureMode mode,
    required Uint8List pcm,
    Float32List? faceVector,
    String? text,
  }) async {
    const localOnly = true;
    final store = _pending;
    if (store == null) return null;
    final sessionId = _reserveSessionId();
    if (!await store.save(sessionId, pcm)) return null;
    // [faceVector]: the 1,400 numbers the phone read from the face itself (never pictures), kept beside the audio.
    final keptFace =
        faceVector != null && await store.saveFace(sessionId, faceVector);
    // [text] is what the phone itself wrote down, when it could; keep it until recovery succeeds.
    final session = SessionRecord(
      localReadingOnly: localOnly,
      id: sessionId,
      createdAt: DateTime.now(),
      mode: mode,
      text: (text?.trim().isEmpty ?? true) ? null : text!.trim(),
      awaitingRecording: true,
      awaitingFace: keptFace,
    );
    await _repository.save(session);
    _sessions = [session, ..._sessions.where((item) => item.id != session.id)];
    notifyListeners();
    if (session.text != null) onSaved?.call(session);
    return session;
  }

  /// Recover older unfinished recordings locally without blocking later entries on failure.
  Future<int> processPending({
    required Future<JournalAnalysis?> Function(
      String id,
      Uint8List pcm,
      String? words,
      Float32List? faceVector,
    )
    analyze,
    void Function(SessionRecord session, String safety)? onSafety,
    bool Function()? isEmotionConsentGranted,
    bool Function()? isFaceConsentGranted,
  }) async {
    final store = _pending;
    if (store == null || _processing) return 0;
    if (isEmotionConsentGranted != null && !isEmotionConsentGranted()) return 0;
    _processing = true;
    var done = 0;
    try {
      final waiting = awaitingRecordings
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
      for (final entry in waiting) {
        if (isEmotionConsentGranted != null && !isEmotionConsentGranted()) {
          break;
        }
        final generation = EdgePack.instance.generation;
        final pcm = await store.read(entry.id);
        if (pcm == null) {
          // The recording is gone (cleared by the phone). Nothing can be written down; stop waiting for it.
          // The phone-written words, if any, are kept.
          await _replace(
            entry.copyWith(awaitingRecording: false, awaitingFace: false),
          );
          continue;
        }
        Float32List? face;
        if (entry.awaitingFace) {
          if (isFaceConsentGranted != null && !isFaceConsentGranted()) {
            await store.deleteFace(entry.id);
          } else {
            face = await store.readFace(entry.id);
          }
        }
        if (entry.isPrivate || generation != EdgePack.instance.generation) {
          continue;
        }
        JournalAnalysis? analysis;
        try {
          analysis = await analyze(entry.id, pcm, entry.text, face);
        } on Exception {
          continue; // Retain the only copy for another local recovery attempt.
        }
        if (generation != EdgePack.instance.generation ||
            (isEmotionConsentGranted != null && !isEmotionConsentGranted())) {
          break;
        }
        if (analysis == null ||
            (analysis.transcript.trim().isEmpty &&
                (entry.text?.trim().isEmpty ?? true))) {
          continue;
        }
        if (findById(entry.id)?.awaitingRecording != true) continue;
        if (face != null &&
            isFaceConsentGranted != null &&
            !isFaceConsentGranted()) {
          continue;
        }
        final updated = entry.copyWith(
          localReadingOnly: true,
          awaitingFace: false,
          awaitingRecording: false,
          text: entry.hasWords ? entry.text : analysis.transcript,
          emotionResults: analysis.toResults(
            sessionId: entry.id,
            at: entry.createdAt,
          ),
        );
        await _replace(updated);
        await store.delete(entry.id);
        done++;
        final safety = analysis.safety;
        if (safety != null) onSafety?.call(updated, safety);
        if (updated.text != null && entry.text == null) {
          onSaved?.call(updated); // others already saw the phone's words
        }
      }
    } finally {
      _processing = false;
    }
    return done;
  }

  /// Only orphan files are disposable. Active recordings may be the only copy.
  Future<int> reconcilePendingRecordings() async {
    final store = _pending;
    if (store == null) return 0;
    if (!_loadedSafely && _sessions.isEmpty) return 0;
    final activeIds = awaitingRecordings.map((s) => s.id).toSet();
    return store.reconcileOrphans(activeIds);
  }

  Future<void> _replace(SessionRecord updated) async {
    await _repository.save(updated);
    _sessions = [for (final s in _sessions) s.id == updated.id ? updated : s];
    notifyListeners();
  }

  /// Entries that have words but no model reading yet (made before there was one, or without models or
  /// the person's consent). Voice and video entries keep only their transcript, so they are read from that.
  List<SessionRecord> get unread => [
    for (final s in _sessions)
      if (!s.isPrivate && !s.awaitingRecording && !s.hasReading && s.hasWords)
        s,
  ];

  /// Reads a short piece of text (such as the note after a task) with the emotion model WITHOUT keeping
  /// it as an entry. Null when there is no reading: no text, no consent, no model, or nothing to say.
  Future<EmotionResult?> readNote(String text) async {
    final words = text.trim();
    if (words.isEmpty) return null;
    final results = await _emotionAnalyzer.analyze(
      SessionInput(
        sessionId: 'note-${DateTime.now().microsecondsSinceEpoch}',
        mode: CaptureMode.text,
        text: words,
      ),
    );
    return results.isEmpty ? null : results.first;
  }

  /// Reads one existing entry with the emotion model and keeps the reading with it. Returns the updated
  /// entry, or null when no reading could be made (nothing is changed then).
  Future<SessionRecord?> reanalyze(SessionRecord session) async {
    if (session.isPrivate ||
        session.awaitingRecording ||
        findById(session.id)?.isPrivate == true) {
      return null;
    }
    final text = session.text?.trim() ?? '';
    if (text.isEmpty) return null;
    final results = await _emotionAnalyzer.analyze(
      SessionInput(sessionId: session.id, mode: session.mode, text: text),
    );
    if (results.isEmpty) return null;
    final updated = session.copyWith(
      emotionResults: results,
      localReadingOnly: true,
    );
    await _repository.save(updated);
    _sessions = [for (final s in _sessions) s.id == updated.id ? updated : s];
    notifyListeners();
    return updated;
  }

  /// Records the person's optional confirmation or correction for the current
  /// model reading on [sessionId]. Returns the updated entry, or null if the
  /// entry or its model reading is missing.
  Future<SessionRecord?> reviewReading(
    String sessionId, {
    required MoodReviewStatus status,
    String? correctedMood,
  }) async {
    final index = _sessions.indexWhere((s) => s.id == sessionId);
    if (index < 0) return null;
    final session = _sessions[index];
    final reading = session.reading;
    if (reading == null) return null;
    final updated = session.copyWith(
      moodReview: MoodReview.fromReading(
        reading,
        status: status,
        correctedMood: correctedMood,
      ),
    );
    await _repository.save(updated);
    _sessions = [for (final s in _sessions) s.id == updated.id ? updated : s];
    notifyListeners();
    return updated;
  }

  /// Reads every unread entry, one after another. Returns how many were read.
  Future<int> reanalyzeUnread() async {
    var read = 0;
    for (final session in unread) {
      if (await reanalyze(session) != null) {
        read++;
      } else {
        break; // stop after repeated failures
      }
    }
    return read;
  }

  /// Deletes an entry for good. Nothing is kept of it, and [onDeleted] lets
  /// things made from it (such as a moment) go with it.
  Future<void> deleteSession(String id) async {
    final matches = _sessions.where((s) => s.id == id).toList();
    if (matches.isEmpty) return;
    await _repository.delete(id);
    await _pending?.delete(id);
    _sessions = [
      for (final s in _sessions)
        if (s.id != id) s,
    ];
    notifyListeners();
    onDeleted?.call(matches.first);
  }

  /// Deletes several entries for good with one repository write and one notification. Ids that are not
  /// there are ignored. [onDeletedMany] hears of the entries that went, once, for the batch.
  Future<void> deleteSessions(Iterable<String> ids) async {
    final wanted = ids.toSet();
    final matches = [
      for (final s in _sessions)
        if (wanted.contains(s.id)) s,
    ];
    if (matches.isEmpty) return;
    await _repository.deleteMany([for (final s in matches) s.id]);
    for (final s in matches) {
      await _pending?.delete(s.id);
    }
    _sessions = [
      for (final s in _sessions)
        if (!wanted.contains(s.id)) s,
    ];
    notifyListeners();
    onDeletedMany?.call(matches);
  }

  Future<void> seedInitialSessions() async {
    if (_sessions.isNotEmpty) return;
    final now = DateTime.now();
    final seeds = <SessionRecord>[
      _seedSession(
        createdAt: now.subtract(const Duration(hours: 2)),
        mode: CaptureMode.text,
        mood: 'steady',
        text:
            'Quiet morning, feeling steady after a cup of tea. A bit of work tension before the team sync, but took three slow breaths and settled in.',
        labels: const [
          EmotionLabel(label: 'steady', score: 0.88),
          EmotionLabel(label: 'calm', score: 0.75),
          EmotionLabel(label: 'reflective', score: 0.64),
        ],
      ),
      _seedSession(
        createdAt: now.subtract(const Duration(days: 1, hours: 3)),
        mode: CaptureMode.voice,
        mood: 'tender',
        text:
            'Took a short walk outside by the trees. The wind felt cool and grounding.',
        labels: const [
          EmotionLabel(label: 'tender', score: 0.82),
          EmotionLabel(label: 'calm', score: 0.78),
        ],
      ),
      _seedSession(
        createdAt: now.subtract(const Duration(days: 3, hours: 5)),
        mode: CaptureMode.video,
        mood: 'wobbly',
        text:
            'Felt a little overwhelmed with notifications today. Trying to remember to move at my own pace.',
        labels: const [
          EmotionLabel(label: 'tense', score: 0.72),
          EmotionLabel(label: 'hesitant', score: 0.55),
          EmotionLabel(label: 'steady', score: 0.42),
        ],
      ),
    ];

    for (final session in seeds) {
      await _repository.save(session);
    }
    _sessions = seeds;
    notifyListeners();
  }

  SessionRecord _seedSession({
    required DateTime createdAt,
    required CaptureMode mode,
    required String text,
    required String mood,
    required List<EmotionLabel> labels,
  }) {
    final id = 'seed-${createdAt.microsecondsSinceEpoch}';
    final modality = switch (mode) {
      CaptureMode.text => EmotionModality.text,
      CaptureMode.voice => EmotionModality.voice,
      CaptureMode.video => EmotionModality.face,
    };
    return SessionRecord(
      id: id,
      createdAt: createdAt,
      mode: mode,
      text: text,
      mood: mood,
      emotionResults: [
        EmotionResult(
          sessionId: id,
          modality: modality,
          timestamp: createdAt,
          labels: labels,
          confidence: labels.first.score,
          modelVersion: 'seed-v1',
        ),
      ],
    );
  }

  SessionRecord? findById(String id) {
    for (final session in _sessions) {
      if (session.id == id) return session;
    }
    return null;
  }

  /// Whether a check-in was recorded on this calendar day.
  ///
  /// Home needs this to stop asking someone to check in after they already
  /// have, and the suggestion slot keys off it too.
  bool hasCheckedInOn(DateTime day) {
    return _sessions.any(
      (session) =>
          session.createdAt.year == day.year &&
          session.createdAt.month == day.month &&
          session.createdAt.day == day.day,
    );
  }
}
