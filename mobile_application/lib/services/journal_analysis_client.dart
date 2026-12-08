import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/companion_server_config.dart';
import '../core/models/emotion_result.dart';
import '../core/models/face_now.dart';
import '../core/models/reading_timeline.dart';
import 'account_service.dart';
import 'companion_auth.dart';
import 'companion_http.dart';

/// The server refused a recording for good (a 4xx other than auth, timeout or rate limit). Retrying cannot help.
class JournalAnalysisRejected implements Exception {
  const JournalAnalysisRejected(this.status);

  final int status;

  @override
  String toString() => 'JournalAnalysisRejected($status)';
}

/// True for the HTTP statuses that will fail the same way again.
bool isPermanentRejection(int status) =>
    status >= 400 && status < 500 && status != 401 && status != 403 && status != 408 && status != 429;

/// The answer to one video-journal frame: whether a usable face was seen, and the live face reading if the server made one.
class FrameReading {
  const FrameReading({this.usable, this.face});

  /// True/false when the server said; null when it did not say.
  final bool? usable;

  /// The live face reading (`face_now`), or null when the server has none for this frame.
  final FaceNow? face;
}

/// The answer to one face-playground frame.
class PlaygroundFrame {
  const PlaygroundFrame({this.face, this.accepted = false});

  final FaceNow? face;
  final bool accepted;
}

/// What the companion server made of one journal entry: the words (typed, or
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

  /// 'urgent_support', 'support_suggested' or null: the server's crisis-language check on the words.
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

/// One HTTP exchange; replaceable so tests need no network.
typedef JournalTransport = CompanionHttpTransport;

/// Talks to the companion server's journal endpoints (`/v1/journal/*`). Every
/// method returns null on ANY problem (server unreachable, slow, refusing): the
/// caller then saves the entry without an analysis.
class JournalAnalysisClient {
  JournalAnalysisClient({
    JournalTransport? transport,
    Future<Uri?> Function()? baseUri,
    CompanionTokenProvider? tokenProvider,
    CompanionTransportPolicy? transportPolicy,
    String? Function()? userId,
    bool Function()? emotionConsentGranted,
    bool Function()? faceConsentGranted,
  }) : _transport = transport ?? _httpTransport,
       _baseUri = baseUri ?? _discoverBase,
       _http = CompanionHttp(
         transport: transport,
         tokenProvider: tokenProvider,
         transportPolicy: transportPolicy,
       ),
       _userId = userId ?? (() => AccountService.instance.identity?.uid),
       _emotionConsentGranted = emotionConsentGranted,
       _faceConsentGranted = faceConsentGranted;

  final JournalTransport _transport;
  final CompanionHttp _http;
  final String? Function() _userId;
  final bool Function()? _emotionConsentGranted;
  final bool Function()? _faceConsentGranted;
  final _sessions = <String, Future<({String id, DateTime expiresAt})>>{};
  String? _sessionOwner;

  Future<String> _serverSession(Uri base, String localId) async {
    final uid = _userId();
    if (uid == null) throw const CompanionSignInRequired();
    if (_sessionOwner != uid) {
      _sessions.clear();
      _sessionOwner = uid;
    }
    final key = '$base|$localId';
    try {
      var session = await (_sessions[key] ??= _http.createSession(
        base,
        'journal',
      ));
      if (_userId() != uid) throw const CompanionSignInRequired();
      if (session.expiresAt.isBefore(
        DateTime.now().add(const Duration(seconds: 5)),
      )) {
        _sessions[key] = _http.createSession(base, 'journal');
        session = await _sessions[key]!;
      }
      if (_userId() != uid) throw const CompanionSignInRequired();
      return session.id;
    } catch (_) {
      _sessions.remove(key);
      rethrow;
    }
  }

  final Future<Uri?> Function() _baseUri;

  /// The face numbers a phone read ITSELF for a recording (1,400 float32 values, never pictures). The server then uses
  /// them for this recording's emotion reading instead of camera frames. True when the server accepted them.
  Future<bool> sendFaceFeatures(String sessionId, Float32List vector) async {
    if (!(_emotionConsentGranted?.call() ?? false) ||
        !(_faceConsentGranted?.call() ?? false)) {
      return false;
    }
    final base = await _baseUri();
    if (base == null || vector.length != 1400) return false;
    try {
      final issuedSession = await _serverSession(base, sessionId);
      final reply = await _http.request(
        method: 'POST',
        uri: base.replace(
          path: '/v1/journal/face_features',
          queryParameters: {'session_id': issuedSession},
        ),
        headers: _consentHeaders(face: true),
        body: vector.buffer.asUint8List(
          vector.offsetInBytes,
          vector.lengthInBytes,
        ),
        timeout: const Duration(seconds: 8),
      );
      if (reply.status != 200) return false;
      return (jsonDecode(reply.body) as Map<String, dynamic>)['accepted'] ==
          true;
    } catch (_) {
      return false;
    }
  }

  /// Whether the server can make emotion readings right now, from its own health report: "ready", "off" (this server does not
  /// use emotion reading), "unavailable" (switched on but not answering), or "unknown" (an older server that does not say).
  /// Null when no server can be reached at all.
  Future<String?> emotionState() async {
    final base = await _baseUri();
    if (base == null) return null;
    try {
      final reply = await _transport(
        method: 'GET',
        uri: base.replace(path: '/healthz'),
        headers: const {},
        body: const [],
        timeout: const Duration(seconds: 3),
      );
      if (reply.status != 200) return null;
      final emotion =
          (jsonDecode(reply.body) as Map<String, dynamic>)['emotion'];
      return emotion is Map && emotion['state'] is String
          ? emotion['state'] as String
          : 'unknown';
    } catch (_) {
      return null;
    }
  }

  /// The address of the first companion server that answers, or null when none does.
  Future<Uri?> serverBase() => _baseUri();

  /// Text typed by the person: the words are analysed as they are.
  Future<JournalAnalysis?> analyzeText(String sessionId, String text) {
    return _send(
      '/v1/journal/text',
      sessionId,
      const {},
      utf8.encode(jsonEncode({'session_id': sessionId, 'text': text})),
      contentType: 'application/json',
      timeout: const Duration(seconds: 25),
    );
  }

  /// A whole recording (16 kHz mono int16 PCM). [face] says the person also agreed to
  /// the camera being read, so the frames sent with [sendFrame] may be used. [faceRead]: the phone read the face itself
  /// and sent the numbers with [sendFaceFeatures], so the face's own reading may come back (no frames are used).
  Future<JournalAnalysis?> analyzeAudio(
    String sessionId,
    Uint8List pcm, {
    bool face = false,
    bool faceRead = false,
    int sampleRate = 16000,
    String? words,
    bool rejectPermanently = false,
  }) {
    // [words] are what the phone's own speech model already wrote down: the server then uses them as they are
    // instead of transcribing again, and only reads the recording for emotion.
    final given = words?.trim() ?? '';
    return _send(
      '/v1/journal/audio',
      sessionId,
      {
        'session_id': sessionId,
        'sample_rate': '$sampleRate',
        'face': face ? '1' : '0',
        if (given.isNotEmpty) 'words': given,
      },
      pcm,
      contentType: 'application/octet-stream',
      timeout: const Duration(seconds: 120),
      faceConsent: face || faceRead,
      rejectPermanently: rejectPermanently,
    );
  }

  /// One upright JPEG taken while recording a video journal. True/false: a usable face was
  /// (not) found; null: unknown or not accepted.
  Future<bool?> sendFrame(String sessionId, Uint8List jpeg) async {
    return (await readFrame(sessionId, jpeg))?.usable;
  }

  /// Like [sendFrame], and also the live face reading the server made from this frame (`face_now`), when it has one.
  /// Null when the frame was not accepted at all.
  Future<FrameReading?> readFrame(String sessionId, Uint8List jpeg) async {
    if (!(_emotionConsentGranted?.call() ?? false) ||
        !(_faceConsentGranted?.call() ?? false)) {
      return null;
    }
    final base = await _baseUri();
    if (base == null) return null;
    try {
      final issuedSession = await _serverSession(base, sessionId);
      final reply = await _http.request(
        method: 'POST',
        uri: base.replace(
          path: '/v1/journal/frame',
          queryParameters: {'session_id': issuedSession},
        ),
        headers: _consentHeaders(contentType: 'image/jpeg', face: true),
        body: jpeg,
        timeout: const Duration(seconds: 4),
      );
      if (reply.status != 200) return null;
      final body = jsonDecode(reply.body) as Map<String, dynamic>;
      final usable = body['usable'];
      return FrameReading(
        usable: usable is num ? usable != 0 : null,
        face: FaceNow.fromJson(body['face_now']),
      );
    } catch (_) {
      return null;
    }
  }

  /// The live face hint for a phone that reads the face ITSELF: the numbers pooled from its last few frames (never
  /// pictures) go to `/v1/journal/face_read`; nothing is kept on the server. Null on any problem.
  Future<FaceNow?> readFaceVector(String sessionId, Float32List vector) async {
    if (!(_emotionConsentGranted?.call() ?? false) ||
        !(_faceConsentGranted?.call() ?? false)) {
      return null;
    }
    if (vector.length != 1400) return null;
    final base = await _baseUri();
    if (base == null) return null;
    try {
      final issuedSession = await _serverSession(base, sessionId);
      final reply = await _http.request(
        method: 'POST',
        uri: base.replace(
          path: '/v1/journal/face_read',
          queryParameters: {'session_id': issuedSession},
        ),
        headers: _consentHeaders(face: true),
        body: vector.buffer.asUint8List(
          vector.offsetInBytes,
          vector.lengthInBytes,
        ),
        timeout: const Duration(seconds: 4),
      );
      if (reply.status != 200) return null;
      return FaceNow.fromJson(
        (jsonDecode(reply.body) as Map<String, dynamic>)['face_now'],
      );
    } catch (_) {
      return null;
    }
  }

  final String _playgroundDeviceSession =
      'dev_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';

  /// One JPEG for the face playground (`/v1/playground/frame`): nothing is stored on the server. Null when the
  /// playground cannot be used right now (no server, no sign-in, the camera reading is off there, or a failure).
  Future<PlaygroundFrame?> playgroundFrame(Uint8List jpeg) async {
    if (!(_emotionConsentGranted?.call() ?? false) ||
        !(_faceConsentGranted?.call() ?? false)) {
      return null;
    }
    final base = await _baseUri();
    if (base == null) return null;
    try {
      final reply = await _http.request(
        method: 'POST',
        uri: base.replace(path: '/v1/playground/frame'),
        headers: {
          ..._consentHeaders(contentType: 'image/jpeg', face: true),
          'X-Solace-Device-Session': _playgroundDeviceSession,
        },
        body: jpeg,
        timeout: const Duration(seconds: 4),
      );
      if (reply.status != 200) return null;
      final body = jsonDecode(reply.body) as Map<String, dynamic>;
      return PlaygroundFrame(
        face: FaceNow.fromJson(body['face_now']),
        accepted: body['accepted'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// Clears the playground's short memory on the server when the person leaves it. Best effort.
  Future<bool> resetPlayground() async {
    final base = await _baseUri();
    if (base == null) return false;
    try {
      final reply = await _http.request(
        method: 'POST',
        uri: base.replace(path: '/v1/playground/reset'),
        headers: {
          ..._consentHeaders(),
          'X-Solace-Device-Session': _playgroundDeviceSession,
        },
        body: const [],
        timeout: const Duration(seconds: 3),
      );
      return reply.status == 200;
    } catch (_) {
      return false;
    }
  }

  Map<String, String> _consentHeaders({
    String contentType = 'application/octet-stream',
    bool face = false,
  }) {
    final emotionAllowed = _emotionConsentGranted?.call() ?? false;
    final faceAllowed =
        emotionAllowed && face && (_faceConsentGranted?.call() ?? false);
    return {
      'Content-Type': contentType,
      'X-Solace-Consent-Emotion': emotionAllowed ? '1' : '0',
      'X-Solace-Consent-Face': faceAllowed ? '1' : '0',
    };
  }

  Future<JournalAnalysis?> _send(
    String path,
    String localSessionId,
    Map<String, String> query,
    List<int> body, {
    required String contentType,
    required Duration timeout,
    bool? faceConsent,
    bool rejectPermanently = false,
  }) async {
    if (!(_emotionConsentGranted?.call() ?? false)) return null;
    final base = await _baseUri();
    if (base == null) return null;
    try {
      final issuedSession = await _serverSession(base, localSessionId);
      final payload = contentType == 'application/json'
          ? utf8.encode(
              jsonEncode({
                ...jsonDecode(utf8.decode(body)) as Map<String, dynamic>,
                'session_id': issuedSession,
              }),
            )
          : body;
      final wireQuery = {
        ...query,
        if (contentType != 'application/json') 'session_id': issuedSession,
      };
      final faceRequested = faceConsent ?? query['face'] == '1';
      final reply = await _http.request(
        method: 'POST',
        uri: base.replace(
          path: path,
          queryParameters: wireQuery.isEmpty ? null : wireQuery,
        ),
        headers: _consentHeaders(contentType: contentType, face: faceRequested),
        body: payload,
        timeout: timeout,
      );
      if (reply.status != 200) {
        if (rejectPermanently && isPermanentRejection(reply.status)) {
          throw JournalAnalysisRejected(reply.status);
        }
        return null;
      }
      return JournalAnalysis.fromJson(
        jsonDecode(reply.body) as Map<String, dynamic>,
      );
    } on JournalAnalysisRejected {
      rethrow;
    } catch (e) {
      debugPrint('[Journal] analysis unavailable: ${e.runtimeType}');
      return null;
    }
  }

  static Future<({int status, String body})> _httpTransport({
    required String method,
    required Uri uri,
    required Map<String, String> headers,
    required List<int> body,
    required Duration timeout,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final request = await client.openUrl(method, uri).timeout(timeout);
      headers.forEach(request.headers.set);
      request.contentLength = body.length;
      request.add(body);
      final response = await request.close().timeout(timeout);
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      return (status: response.statusCode, body: text);
    } finally {
      client.close(force: true);
    }
  }

  static Uri? _cachedBase;
  static DateTime _cachedAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// The configured companion endpoint, or USB/local loopback when none is saved.
  static Future<Uri?> _discoverBase() async {
    var port = CompanionServerConfig.defaultPort;
    var saved = <String>[];
    try {
      final prefs = await SharedPreferences.getInstance();
      port = prefs.getInt(CompanionServerConfig.prefKeyPort) ?? port;
      final host = prefs.getString(CompanionServerConfig.prefKeyHost);
      if (host != null && host.isNotEmpty) saved = [host];
    } catch (_) {}
    // A configured server must never silently downgrade or switch ownership.
    final hosts = saved.isNotEmpty
        ? saved
        : [CompanionServerConfig.defaultLocalhost];
    for (final host in hosts) {
      try {
        final uri = companionHttpBase(host, port);
        CompanionTransportPolicy().requireSecure(uri);
        if (_cachedBase == uri &&
            DateTime.now().difference(_cachedAt) < const Duration(minutes: 2)) {
          return uri;
        }
        final reply = await _httpTransport(
          method: 'GET',
          uri: uri.replace(path: '/healthz'),
          headers: const {},
          body: const [],
          timeout: const Duration(milliseconds: 1500),
        );
        if (reply.status == 200) {
          _cachedBase = uri;
          _cachedAt = DateTime.now();
          return uri;
        }
      } catch (_) {}
    }
    return null;
  }
}
